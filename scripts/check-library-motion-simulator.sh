#!/bin/sh
# Run the ephemeral app on an already-booted iOS 26+ simulator (no changes
# to LNReader's data, the release workflow, or system accessibility settings).
# Usage: ./scripts/check-library-motion-simulator.sh <UDID-or-booted>
set -eu
cd "$(dirname "$0")/.."
device=${1:?Pass the UDID of a booted test simulator, or booted}
tmp=$(mktemp -d)
app="$tmp/LibraryMotionProbe.app"
bundle="com.lnreader.fixture.library-motion.p$$"
trap 'xcrun simctl uninstall "$device" "$bundle" >/dev/null 2>&1 || :; rm -rf "$tmp"' EXIT
mkdir "$app"
cat > "$app/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle</string>
<key>CFBundleExecutable</key><string>Probe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleName</key><string>Library Motion Probe</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>MinimumOSVersion</key><string>26.0</string>
<key>CFBundleSupportedPlatforms</key><array><string>iPhoneSimulator</string></array>
<key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UIApplicationSceneManifest</key><dict>
<key>UIApplicationSupportsMultipleScenes</key><false/>
<key>UISceneConfigurations</key><dict>
<key>UIWindowSceneSessionRoleApplication</key><array><dict>
<key>UISceneDelegateClassName</key><string>MotionProbeScene</string>
</dict></array></dict></dict>
</dict></plist>
PLIST
xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 \
  -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -target "$(uname -m)-apple-ios26.0-simulator" \
  Features/Library/LibraryResultDissolve.swift tests/LibraryResultDissolveSimulator.swift -o "$app/Probe"
codesign --force --sign - --timestamp=none "$app"
xcrun simctl install "$device" "$app"
xcrun simctl launch "$device" "$bundle"
container=$(xcrun simctl get_app_container "$device" "$bundle" data)
file="$container/tmp/motion-result.txt"
i=0; while [ ! -s "$file" ] && [ "$i" -lt 30 ]; do sleep 1; i=$((i + 1)); done
test -s "$file" || { echo "No result from simulator app"; exit 1; }
cat "$file"; printf '\n'
grep -q '^PASS ' "$file"
