#!/bin/bash
# Compile and inspect the optional app variant without installing or activating it.
set -euo pipefail
umask 077

cd "$(dirname "$0")/.."
configuration=Debug
signing=(CODE_SIGNING_ALLOWED=NO)
if [[ $# == 1 && "$1" == --signed ]]; then
    # Resolve both profiles before building. Never retry a failed signing run unsigned.
    selection=$(/usr/bin/python3 scripts/network_filter_signing.py select)
    read -r team certificate host_profile filter_profile <<<"$selection"
    configuration=Release
    signing=(CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES CODE_SIGN_STYLE=Manual
        "CODE_SIGN_IDENTITY=$certificate" "DEVELOPMENT_TEAM=$team"
        "PORTPILOT_HOST_PROFILE=$host_profile" "PORTPILOT_FILTER_PROFILE=$filter_profile"
        OTHER_CODE_SIGN_FLAGS=--timestamp=none)
elif [[ $# != 0 ]]; then
    echo "Usage: $0 [--signed]" >&2
    exit 2
fi

cache="$PWD/build/dd/SourcePackages"
if [[ ! -d "$cache/checkouts/swift-argument-parser" ]]; then
    echo "Missing local ArgumentParser checkout at $cache/checkouts/swift-argument-parser" >&2
    exit 1
fi

export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0
mkdir -p build
work=$(mktemp -d "$PWD/build/filter-check.XXXXXX")
echo "Checking $work"
cp -R Sources NetworkFilter project.yml project-network.yml "$work/"
(cd "$work" && xcodegen generate --no-env --spec project-network.yml)
project="$work/PortPilotNetwork.xcodeproj"
resolved=project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$project/$resolved"
cp "PortPilot.xcodeproj/$resolved/Package.resolved" "$project/$resolved/"

xcodebuild -project "$project" -scheme PortPilot -configuration "$configuration" -destination 'platform=macOS' \
    -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile -skipPackageUpdates \
    -clonedSourcePackagesDirPath "$cache" -derivedDataPath "$work/dd" "${signing[@]}" build \
    > "$work/xcodebuild.txt" 2>&1 || {
    echo "Build failed. See $work/xcodebuild.txt" >&2
    exit 1
}

host="$work/dd/Build/Products/$configuration/PortPilot.app/Contents"
provider="$host/Library/SystemExtensions/com.sriinnu.portpilot.network.filter.systemextension/Contents"
test -x "$host/MacOS/PortPilot"
test "$(plutil -extract CFBundleName raw "$host/Info.plist")" = PortPilot
test "$(plutil -extract CFBundleIdentifier raw "$host/Info.plist")" = com.sriinnu.portpilot.network
test -x "$provider/MacOS/com.sriinnu.portpilot.network.filter"
test "$(plutil -extract CFBundleIdentifier raw "$provider/Info.plist")" = com.sriinnu.portpilot.network.filter
test "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.developer.system-extension.install' "$work/NetworkFilter/Host.entitlements")" = true
for file in Host Provider; do
    key='Print :com.apple.developer.networking.networkextension:0'
    test "$(/usr/libexec/PlistBuddy -c "$key" "$work/NetworkFilter/$file.entitlements")" = content-filter-provider-systemextension
done
key='Print :NetworkExtension:NEProviderClasses:com.apple.networkextension.filter-data'
test "$(/usr/libexec/PlistBuddy -c "$key" "$provider/Info.plist")" = PortPilotFilter.FilterProvider
if [[ $configuration == Release ]]; then
    /usr/bin/python3 scripts/network_filter_signing.py verify "${host%/Contents}" \
        "$team" "$certificate" "$host_profile" "$filter_profile"
    echo "Verified local Developer ID test build: ${host%/Contents}"
    echo "No timestamp service, notarization, installation or activation."
else
    echo "App and filter built. Verified embedded bundle and requested entitlements. No signing or activation."
fi
