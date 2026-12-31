"""Local Developer ID checks for the optional macOS filter. Never print profile contents."""

import datetime
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

HOST = "com.sriinnu.portpilot.network"
PROVIDER = HOST + ".filter"
NETWORK = "com.apple.developer.networking.networkextension"
FILTER = "content-filter-provider-systemextension"
INSTALL = "com.apple.developer.system-extension.install"
GROUPS = "com.apple.security.application-groups"
TEAM = "com.apple.developer.team-identifier"
APP_ID = "com.apple.application-identifier"


def run(*args, stderr=False):
    result = subprocess.run(args, capture_output=True)
    if result.returncode:
        raise ValueError(f"{Path(args[0]).name} {args[1]} failed")
    return result.stderr if stderr else result.stdout


def decode(path):
    return plistlib.loads(run("/usr/bin/security", "cms", "-D", "-i", path))


def check_entitlements(e, team, bundle, *, signed):
    if e.get(TEAM) != team or e.get(APP_ID) != f"{team}.{bundle}":
        raise ValueError("wrong team or application identifier")
    if e.get("com.apple.security.get-task-allow") or e.get("get-task-allow"):
        raise ValueError("debug entitlement enabled")
    group = f"{team}.{PROVIDER}"
    groups = e.get(GROUPS, [])
    kinds = e.get(NETWORK, [])
    if not isinstance(kinds, list) or FILTER not in kinds or (signed and kinds != [FILTER]):
        raise ValueError(f"expected {FILTER}")
    if not isinstance(groups, list) or (group not in groups and f"{team}.*" not in groups):
        raise ValueError("missing shared application group")
    if signed and groups != [group]:
        raise ValueError("unexpected signed application groups")
    if bundle == HOST and e.get(INSTALL) is not True:
        raise ValueError(f"missing {INSTALL}")
    if signed and bundle == PROVIDER and e.get(INSTALL):
        raise ValueError("provider must not have installation authority")


def check_profile(profile, team, certificate, bundle):
    if ("OSX" not in profile.get("Platform", []) or profile.get("ProvisionsAllDevices") is not True
            or team not in profile.get("TeamIdentifier", [])):
        raise ValueError("expected a macOS Developer ID profile for this team")
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    if not profile["CreationDate"] <= now < profile["ExpirationDate"]:
        raise ValueError("profile is expired or not yet valid")
    # Match the fingerprint format used by security find-identity.
    if not any(hashlib.sha1(der).hexdigest().upper() == certificate
               for der in profile.get("DeveloperCertificates", [])):
        raise ValueError("profile does not include this Developer ID certificate")
    check_entitlements(profile["Entitlements"], team, bundle, signed=False)
    if not re.fullmatch(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", profile["UUID"]):
        raise ValueError("invalid profile UUID")


def select():
    listing = run("/usr/bin/security", "find-identity", "-v", "-p", "codesigning").decode()
    identities = re.findall(r'([A-F0-9]{40}) "Developer ID Application: .*? \(([A-Z0-9]{10})\)"', listing)
    requested_team = os.getenv("DEVELOPMENT_TEAM")
    teams = {team for _, team in identities if not requested_team or team == requested_team}
    if len(teams) != 1:
        raise ValueError("expected one team with a valid Developer ID Application identity. Set DEVELOPMENT_TEAM to select it.")
    team = teams.pop()
    profiles = []
    for location in ("Developer/Xcode/UserData", "MobileDevice"):
        root = Path.home() / "Library" / location / "Provisioning Profiles"
        for path in root.glob("*.provisionprofile"):
            try:
                profiles.append(decode(path))
            except (ValueError, plistlib.InvalidFileException):
                print("Skipping unreadable profile.", file=sys.stderr)
    choices = []
    failures = {HOST: set(), PROVIDER: set()}
    eligible = set()
    for certificate, issuer in set(identities):
        if issuer != team:
            continue
        selected = []
        for bundle, setting in [(HOST, "PORTPILOT_HOST_PROFILE"), (PROVIDER, "PORTPILOT_FILTER_PROFILE")]:
            requested = os.getenv(setting)
            valid = []
            for p in profiles:
                if requested and requested not in (p.get("Name"), p.get("UUID")):
                    continue
                if p.get("Entitlements", {}).get(APP_ID) != f"{team}.{bundle}":
                    continue
                try:
                    check_profile(p, team, certificate, bundle)
                    valid.append((p["ExpirationDate"], p["UUID"]))
                except (KeyError, ValueError) as error:
                    failures[bundle].add(str(error))
            if valid:
                eligible.add(bundle)
                selected.append(max(valid)[1])
        if len(selected) == 2:
            choices.append((team, certificate, *selected))
    if not choices:
        for bundle, errors in failures.items():
            if bundle in eligible:
                continue
            detail = ", ".join(sorted(errors)) or "check the exact ID and installed profile"
            print(f"{bundle} — {detail}", file=sys.stderr)
        raise ValueError("no compatible host and provider pair for a single Developer ID identity")
    if len(choices) > 1:
        raise ValueError("multiple eligible signing identities. Select profiles for a single certificate.")
    return choices[0]


def bundle_architectures(contents, bundle, team):
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    executable = PROVIDER if bundle == PROVIDER else "PortPilot"
    package_type = "SYSX" if bundle == PROVIDER else "APPL"
    if (info["CFBundleIdentifier"] != bundle or info["CFBundleExecutable"] != executable
            or info["CFBundlePackageType"] != package_type):
        raise ValueError(f"unexpected bundle metadata for {bundle}")
    if bundle == PROVIDER:
        extension = info["NetworkExtension"]
        if extension["NEMachServiceName"] != f"{team}.{PROVIDER}.control":
            raise ValueError("Mach service name does not match signed peer expectations")
        if extension["NEProviderClasses"].get("com.apple.networkextension.filter-data") != "PortPilotFilter.FilterProvider":
            raise ValueError("unexpected filter data provider class")
    elif (contents.parent.name != "PortPilot.app" or info.get("CFBundleName") != "PortPilot"
          or info.get("CFBundleDisplayName", "PortPilot") != "PortPilot"):
        raise ValueError("expected PortPilot.app with the display name PortPilot")
    elif not info.get("NSSystemExtensionUsageDescription", "").strip():
        raise ValueError("missing system extension usage description")
    architectures = set(run("/usr/bin/lipo", "-archs", contents / "MacOS" / executable).decode().split())
    if not architectures:
        raise ValueError(f"no executable architectures for {bundle}")
    return architectures


def verify(app, team, certificate, host_profile, filter_profile):
    provider = app / "Contents/Library/SystemExtensions" / (PROVIDER + ".systemextension")
    provider_archs = bundle_architectures(provider / "Contents", PROVIDER, team)
    host_archs = bundle_architectures(app / "Contents", HOST, team)
    if not host_archs.issubset(provider_archs):
        raise ValueError("embedded provider lacks a host architecture")
    for path, bundle, uuid in [(provider, PROVIDER, filter_profile), (app, HOST, host_profile)]:
        contents = path / "Contents"
        requirement = (f'anchor apple generic and identifier "{bundle}" and '
                       f'certificate leaf[subject.OU] = "{team}" and certificate leaf = H"{certificate}"')
        run("/usr/bin/codesign", "--verify", "--strict", "--all-architectures", "-R=" + requirement, path)
        profile = decode(contents / "embedded.provisionprofile")
        if profile["UUID"] != uuid:
            raise ValueError("unexpected embedded provisioning profile")
        check_profile(profile, team, certificate, bundle)
        # A universal binary has independent code directories and entitlements per slice.
        architectures = provider_archs if bundle == PROVIDER else host_archs
        for arch in sorted(architectures):
            details = run("/usr/bin/codesign", "-dv", "--arch", arch, path, stderr=True)
            if not re.search(rb"flags=\S*\([^)]*\bruntime\b", details):
                raise ValueError(f"missing hardened runtime for {bundle} ({arch})")
            signed = plistlib.loads(run("/usr/bin/codesign", "-d", "--arch", arch, "--entitlements", "-", "--xml", path))
            check_entitlements(signed, team, bundle, signed=True)
        print(f"Verified signature, profile and entitlements for {bundle} ({', '.join(sorted(architectures))}).")


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["select"]:
            print(*select())
        elif len(sys.argv) == 7 and sys.argv[1] == "verify":
            verify(Path(sys.argv[2]), *sys.argv[3:])
        else:
            raise ValueError("use scripts/check-network-filter.sh --signed")
    except (OSError, KeyError, ValueError, plistlib.InvalidFileException) as error:
        sys.exit(f"Filter signing stopped — {error}")
