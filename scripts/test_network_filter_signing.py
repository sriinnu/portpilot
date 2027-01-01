"""Synthetic profile and signed-entitlement checks. No access to real signing assets."""

import datetime
import hashlib
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

import network_filter_signing as signing

TEAM = "TESTTEAM01"
CERT = b"fixture"
FINGERPRINT = hashlib.sha1(CERT).hexdigest().upper()


def profile(bundle):
    now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
    entitlements = {
        signing.TEAM: TEAM, signing.APP_ID: f"{TEAM}.{bundle}",
        signing.NETWORK: [signing.FILTER], signing.GROUPS: [f"{TEAM}.{signing.PROVIDER}"],
    }
    if bundle == signing.HOST:
        entitlements[signing.INSTALL] = True
    return {
        "UUID": "00000000-0000-0000-0000-" + ("1" if bundle == signing.HOST else "2") * 12,
        "Platform": ["OSX"], "TeamIdentifier": [TEAM], "DeveloperCertificates": [CERT],
        "ProvisionsAllDevices": True, "Entitlements": entitlements,
        "CreationDate": now - datetime.timedelta(days=1), "ExpirationDate": now + datetime.timedelta(days=1),
    }


class SigningTests(unittest.TestCase):
    def test_exact_profiles_and_signed_rights(self):
        for bundle in (signing.HOST, signing.PROVIDER):
            p = profile(bundle)
            signing.check_profile(p, TEAM, FINGERPRINT, bundle)
            signing.check_entitlements(p["Entitlements"], TEAM, bundle, signed=True)

    def test_profile_wildcard_group_is_not_a_signed_permission(self):
        for bundle in (signing.HOST, signing.PROVIDER):
            p = profile(bundle)
            p["Entitlements"][signing.GROUPS] = [f"{TEAM}.*"]
            signing.check_profile(p, TEAM, FINGERPRINT, bundle)
            with self.assertRaisesRegex(ValueError, "signed application groups"):
                signing.check_entitlements(p["Entitlements"], TEAM, bundle, signed=True)

    def test_network_build_rejects_standard_app_identity_and_debug_signing(self):
        for bundle in (signing.HOST, signing.PROVIDER):
            e = profile(bundle)["Entitlements"]
            for key, value in [(signing.APP_ID, f"{TEAM}.com.portpilot.app"),
                               ("com.apple.security.get-task-allow", True)]:
                with self.subTest(bundle=bundle, key=key), self.assertRaises(ValueError):
                    signing.check_entitlements({**e, key: value}, TEAM, bundle, signed=True)

    def test_rejects_expired_development_foreign_or_unrelated_profiles(self):
        p = profile(signing.PROVIDER)
        for key, bad in [
            ("ExpirationDate", p["CreationDate"]), ("CreationDate", p["ExpirationDate"]),
            ("DeveloperCertificates", [b"wrong"]), ("Platform", ["iOS"]),
            ("ProvisionsAllDevices", False), ("TeamIdentifier", ["OTHERTEAM2"]), ("UUID", ""),
        ]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                signing.check_profile({**p, key: bad}, TEAM, FINGERPRINT, signing.PROVIDER)
        with self.assertRaises(ValueError):
            signing.check_profile(p, TEAM, FINGERPRINT, signing.HOST)

    def test_host_requires_exact_id_group_capabilities_and_no_debugging(self):
        for key, bad in [
            (signing.TEAM, "OTHERTEAM2"), (signing.APP_ID, TEAM + ".*"),
            (signing.NETWORK, ["content-filter-provider"]), (signing.INSTALL, False),
            (signing.GROUPS, ["OTHERTEAM2.*"]), ("com.apple.security.get-task-allow", True),
        ]:
            p = profile(signing.HOST)
            p["Entitlements"][key] = bad
            with self.subTest(key=key), self.assertRaises(ValueError):
                signing.check_profile(p, TEAM, FINGERPRINT, signing.HOST)

    def test_provider_signature_must_not_inherit_extra_authority(self):
        e = profile(signing.PROVIDER)["Entitlements"]
        for key, bad in [
            (signing.INSTALL, True), (signing.GROUPS, [TEAM + ".*"]),
            (signing.NETWORK, [signing.FILTER, "packet-tunnel-provider-systemextension"]),
        ]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                signing.check_entitlements({**e, key: bad}, TEAM, signing.PROVIDER, signed=True)

    def test_selection_requires_both_profiles_on_one_certificate(self):
        listing = f' 1) {FINGERPRINT} "Developer ID Application: Fixture ({TEAM})"'.encode()
        host, provider = profile(signing.HOST), profile(signing.PROVIDER)
        synthetic = {"host": host, "provider": provider}
        with tempfile.TemporaryDirectory() as home, patch.object(Path, "home", return_value=Path(home)), \
                patch.dict(signing.os.environ, {}, clear=True), patch.object(signing, "run", return_value=listing), \
                patch.object(signing, "decode", side_effect=lambda p: synthetic[p.stem]):
            root = Path(home) / "Library/MobileDevice/Provisioning Profiles"
            root.mkdir(parents=True)
            (root / "host.provisionprofile").touch()
            with patch("sys.stderr"), self.assertRaises(ValueError):
                signing.select()
            (root / "provider.provisionprofile").touch()
            self.assertEqual(signing.select(), (TEAM, FINGERPRINT, host["UUID"], provider["UUID"]))
            provider["DeveloperCertificates"] = [b"different"]
            with patch("sys.stderr"), self.assertRaises(ValueError):
                signing.select()


class EmbeddedBundleTests(unittest.TestCase):
    """Run the entire verifier against two fixture plists and simulated tool responses."""

    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.app = Path(root.name) / "PortPilot.app"
        self.provider = self.app / "Contents/Library/SystemExtensions" / (signing.PROVIDER + ".systemextension")
        self.profiles = {self.app: profile(signing.HOST), self.provider: profile(signing.PROVIDER)}
        self.archs = {self.app: b"arm64 x86_64", self.provider: b"arm64 x86_64"}
        self.runtime_missing = None
        self.overrides = {}
        self.checked = set()
        self.verified = set()
        self.info = {
            "CFBundleIdentifier": signing.PROVIDER, "CFBundleExecutable": signing.PROVIDER,
            "CFBundlePackageType": "SYSX",
            "NetworkExtension": {
                "NEMachServiceName": f"{TEAM}.{signing.PROVIDER}.control",
                "NEProviderClasses": {"com.apple.networkextension.filter-data": "PortPilotFilter.FilterProvider"},
            },
        }
        (self.provider / "Contents").mkdir(parents=True)
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": signing.HOST, "CFBundleExecutable": "PortPilot",
            "CFBundleName": "PortPilot",
            "CFBundlePackageType": "APPL", "NSSystemExtensionUsageDescription": "Fixture",
        }))

    def tool(self, binary, action, *args, stderr=False):
        path = args[-1]
        if binary == "/usr/bin/lipo":
            return self.archs[path.parents[2]]
        if binary == "/usr/bin/security":
            return plistlib.dumps(self.profiles[path.parents[1]])
        self.assertEqual(binary, "/usr/bin/codesign")
        if action == "--verify":
            self.assertIn("--strict", args)
            self.assertIn("--all-architectures", args)
            self.assertIn(FINGERPRINT, args[-2])
            self.verified.add(path)
            return b""
        key = path, args[args.index("--arch") + 1]
        if action == "-dv":
            self.assertTrue(stderr)
            return b"flags=0x0(none)" if self.runtime_missing == key else b"flags=0x10000(runtime)"
        self.assertEqual(action, "-d")
        self.checked.add(key)
        return plistlib.dumps({**self.profiles[path]["Entitlements"], **self.overrides.get(key, {})})

    def verify(self):
        (self.provider / "Contents/Info.plist").write_bytes(plistlib.dumps(self.info))
        with patch.object(signing, "run", side_effect=self.tool), patch("builtins.print"):
            signing.verify(self.app, TEAM, FINGERPRINT, profile(signing.HOST)["UUID"], profile(signing.PROVIDER)["UUID"])

    def test_verifies_both_bundles_and_every_slice(self):
        self.verify()
        self.assertEqual(self.verified, {self.app, self.provider})
        self.assertEqual(self.checked, {(path, arch) for path in self.profiles for arch in ("arm64", "x86_64")})

    def test_refuses_conflicting_host_names(self):
        plist = self.app / "Contents/Info.plist"
        original = plistlib.loads(plist.read_bytes())
        for key in ("CFBundleName", "CFBundleDisplayName"):
            with self.subTest(key=key):
                plist.write_bytes(plistlib.dumps({**original, key: "PortPilot Network"}))
                with self.assertRaisesRegex(ValueError, "display name"):
                    self.verify()
        plist.write_bytes(plistlib.dumps(original))
        renamed = self.app.rename(self.app.with_name("PortPilot Network.app"))
        with self.assertRaisesRegex(ValueError, "display name"):
            signing.bundle_architectures(renamed / "Contents", signing.HOST, TEAM)

    def test_refuses_missing_host_architecture_or_runtime_on_secondary_slice(self):
        self.archs[self.provider] = b"arm64"
        with self.assertRaisesRegex(ValueError, "lacks a host architecture"):
            self.verify()
        self.archs[self.provider] = self.archs[self.app]
        self.runtime_missing = self.app, "x86_64"
        with self.assertRaisesRegex(ValueError, "missing hardened runtime"):
            self.verify()

    def test_refuses_different_entitlements_on_secondary_provider_slice(self):
        self.overrides[self.provider, "x86_64"] = {signing.INSTALL: True}
        with self.assertRaisesRegex(ValueError, "installation authority"):
            self.verify()

    def test_refuses_misregistered_provider_or_unexpected_embedded_profile(self):
        extension = self.info["NetworkExtension"]
        for field in ("NEMachServiceName", "NEProviderClasses"):
            with self.subTest(field=field), patch.dict(extension, {field: "wrong" if field == "NEMachServiceName" else {}}):
                with self.assertRaises(ValueError):
                    self.verify()
        self.profiles[self.provider]["UUID"] = self.profiles[self.app]["UUID"]
        with self.assertRaisesRegex(ValueError, "unexpected embedded"):
            self.verify()


if __name__ == "__main__":
    unittest.main()
