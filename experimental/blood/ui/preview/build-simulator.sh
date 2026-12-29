#!/bin/sh
# Builds only; never boots a simulator, installs, launches, uses a distribution identity or uploads.
set -eu
if [ "$(uname -s)" != Darwin ] || [ "$(uname -m)" != arm64 ]; then
    printf '%s\n' 'An Apple Silicon Mac with Xcode and an iOS 26 Simulator SDK is required.' >&2; exit 1
fi
: "${BLOOD_SOURCE:?Set BLOOD_SOURCE to the official, clean v0.0.26 Blood source checkout.}"
pinned=5e39bf1df33b6f948a10ad29dc8060682bf0233d
[ "$(git -C "$BLOOD_SOURCE" rev-parse HEAD)" = "$pinned" ] || { echo 'Unexpected Blood source revision.' >&2; exit 1; }
[ -z "$(git -C "$BLOOD_SOURCE" status --porcelain --untracked-files=all -- pkg/ui)" ] || {
    echo 'The pinned UI sources have local modifications.' >&2; exit 1
}
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
src=$(CDPATH='' cd -- "$BLOOD_SOURCE/pkg/ui" && pwd)
[ -r "$src/ios/BloodViewController.m" ] && [ -r "$src/mac/metal_mac.m" ] || { echo 'Missing tagged renderer sources.' >&2; exit 1; }
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
version=$(xcrun --sdk iphonesimulator --show-sdk-version)
[ "${version%%.*}" -ge 26 ] || { echo 'An iOS 26 or newer SDK is required.' >&2; exit 1; }
out=$(mktemp -d "${TMPDIR:-/tmp}/lnreader-preview.XXXXXX")
app="$out/LNReaderBloodPreview.app"
mkdir "$app"
cd "$here/.."
BLOOD_IOS_SIMULATOR_SDK="$sdk" "${BLOOD:-blood}" --frozen build lnreader.preview \
    --emit staticlib --target ios-sim-arm64 --emit-header "$out/BloodApp.h" -o "$out/Preview.a"
xcrun --sdk iphonesimulator clang -isysroot "$sdk" -target arm64-apple-ios26.0-simulator \
    -std=c23 -fobjc-arc -I"$out" -I"$src" -I"$src/ios" -I"$src/mac" \
    "$here/ios/AppDelegate.m" "$src/ios/BloodViewController.m" "$src/mac/metal_mac.m" "$out/Preview.a" \
    -framework Foundation -framework UIKit -framework Metal -framework QuartzCore -framework CoreText \
    -framework CoreGraphics -framework ImageIO -framework UniformTypeIdentifiers -framework CoreVideo \
    -framework IOSurface -Wl,-dead_strip -o "$app/LNReaderBloodPreview"
cp "$here/ios/Info.plist" "$app/Info.plist"
plutil -lint "$app/Info.plist"
codesign --force --sign - "$app"
xcrun vtool -show-build "$app/LNReaderBloodPreview"
printf '%s\n' "$app"
