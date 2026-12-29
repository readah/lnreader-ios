#!/bin/sh
# Build the isolated Blood fixture preview on a real iPhone, not a simulator.
#
#   BLOOD_SOURCE=/path/to/blood ./install-fast.sh [--device NAME] [--no-launch]
#   BLOOD_SOURCE=/path/to/blood ./install-fast.sh --ipa
#   Optional: BLOOD=/path/to/blood/compiler DEVELOPMENT_TEAM=YOURTEAMID
#
# The install path uses the existing LNReader device picker and Xcode's automatic
# development signing. --ipa instead builds an unsigned bundle for AltStore/SideStore.
set -eu

usage() { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; }
die() { printf 'Blood preview: %s\n' "$*" >&2; exit 1; }
mode=install
launch=1
wanted=
while [ "$#" -gt 0 ]; do
    case "$1" in
        --ipa) mode=ipa ;;
        --device)
            [ "$#" -ge 2 ] && [ -n "$2" ] || die '--device needs a name, UDID or device id'
            wanted=$2; shift ;;
        --no-launch) launch=0 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
done
if [ "$mode" = ipa ] && { [ -n "$wanted" ] || [ "$launch" -ne 1 ]; }; then
    die '--ipa does not install or launch; omit device options'
fi

[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || die 'Apple Silicon Mac with Xcode and an iPhoneOS 26+ SDK required'
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH='' cd -- "$here/../../../.." && pwd)
: "${BLOOD_SOURCE:?Set BLOOD_SOURCE to a clean checkout of Blood v0.0.26. See ../README.md.}"
src=$(CDPATH='' cd -- "$BLOOD_SOURCE" && pwd)
# Blood 0.0.26 rejects whitespace/control bytes in Git source URLs, including
# encoded file URLs. A whitespace-free symlink to the exact checkout also works.
case "$src" in *[[:space:]]*|*[[:cntrl:]]*) die 'BLOOD_SOURCE must be a whitespace-free checkout path (or symlink to it)' ;; esac
pinned=5e39bf1df33b6f948a10ad29dc8060682bf0233d
[ "$(git -C "$src" rev-parse HEAD)" = "$pinned" ] || die 'unexpected Blood source revision'
[ -z "$(git -C "$src" status --porcelain --untracked-files=all -- pkg/ui)" ] || die 'the pinned UI sources have local modifications'
[ -r "$src/pkg/ui/ios/BloodViewController.m" ] && [ -r "$src/pkg/ui/mac/metal_mac.m" ] || die 'missing tagged renderer sources'
compiler=$(command -v "${BLOOD:-blood}") || die 'Blood compiler not found; install v0.0.26 or set BLOOD'
compiler="$(CDPATH='' cd -- "$(dirname -- "$compiler")" && pwd)/$(basename -- "$compiler")"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
version=$(xcrun --sdk iphoneos --show-sdk-version)
[ "${version%%.*}" -ge 26 ] || die 'iPhoneOS SDK 26 or newer required'

if [ "$mode" = install ]; then
    if [ -n "$wanted" ]; then
        device=$(python3 "$root/scripts/lib/pick-device.py" "$wanted")
    else
        device=$(python3 "$root/scripts/lib/pick-device.py")
    fi
    [ -n "$device" ] || die 'no paired physical device; connect and trust your iPhone first'
    device_id=$(printf '%s' "$device" | cut -f1)
    device_name=$(printf '%s' "$device" | cut -f3)
fi

# A separate build directory for signed and unsigned products prevents accidental
# packaging of a signed app and retains Blood/Xcode incremental work on later runs.
stage="$root/.build/blood-preview-$mode"
mkdir -p "$stage"
project=LNReaderBloodPreview.xcodeproj
scheme=LNReaderBloodPreview
template="$here/ios/device/$project"
mkdir -p "$stage/$project/xcshareddata/xcschemes"
copy_if_changed() {
    if ! cmp -s "$1" "$2"; then cp -p "$1" "$2"; fi
}
copy_if_changed "$template/project.pbxproj" "$stage/$project/project.pbxproj"
copy_if_changed "$template/xcshareddata/xcschemes/$scheme.xcscheme" "$stage/$project/xcshareddata/xcschemes/$scheme.xcscheme"
copy_if_changed "$here/ios/AppDelegate.m" "$stage/AppDelegate.m"
copy_if_changed "$here/ios/Info.plist" "$stage/Info.plist"
copy_if_changed "$here/ios/device/Signing.xcconfig" "$stage/Signing.xcconfig"
# The symlinks are build inputs, never part of the iOS bundle.
set_link() {
    target=$1
    link=$2
    if [ -L "$link" ]; then
        if [ "$(readlink "$link")" = "$target" ]; then return; fi
        unlink "$link"
    fi
    [ ! -e "$link" ] || die "unexpected existing build input: $link"
    ln -s "$target" "$link"
}
set_link "$src/pkg/ui" "$stage/toolkit"
if [ "$mode" = install ] && [ -f "$root/Config/Local.xcconfig" ]; then
    set_link "$root/Config/Local.xcconfig" "$stage/Local.xcconfig"
elif [ -L "$stage/Local.xcconfig" ]; then
    unlink "$stage/Local.xcconfig"
fi
if [ "$mode" = ipa ] && [ -e "$stage/Local.xcconfig" ]; then
    die 'unexpected local signing config in unsigned build'
fi

echo '==> Building Blood arm64 iPhone static library'
(
    cd "$here/.."
    # Blood's supported official repository override keeps the canonical URL,
    # commit and content hash in the lock, but reads Git objects locally. Keep
    # this endpoint for both fetch and build: provenance receipts are bound to it.
    export BLOOD_PKG_OFFICIAL_REPO="$src"
    export BLOOD_PKG_ALLOW_LOCAL=0
    # Isolate local-mirror receipts from those used by normal Blood workspaces.
    export BLOOD_PKG_CACHE="${BLOOD_PKG_CACHE:-$HOME/Library/Caches/org.readah.lnreader.bloodpreview/v0.0.26/pkgs}"
    [ -s package.lock ] || die 'missing checked-in Blood UI package.lock'
    locked=$(shasum -a 256 package.lock)
    "$compiler" pkg fetch
    [ "$(shasum -a 256 package.lock)" = "$locked" ] || die 'Blood package fetch changed package.lock; refusing to build'
    BLOOD_IOS_SDK="$sdk" "$compiler" --frozen --db "$stage/blood-db" build lnreader.preview --offline \
        --emit staticlib --target ios-arm64 --emit-header "$stage/BloodApp.h" -o "$stage/Preview.a"
)
[ -s "$stage/Preview.a" ] && [ -s "$stage/BloodApp.h" ] || die 'missing Blood static library or generated header'

# Match the normal fast installer: Debug, automatic development provisioning,
# explicitly no debug stub dylib, destination selected by the existing picker.
set -- -project "$stage/$project" -scheme "$scheme" -configuration Debug -sdk iphoneos \
    -derivedDataPath "$stage/DerivedData" PRODUCT_BUNDLE_IDENTIFIER=org.readah.lnreader.bloodpreview \
    CODE_SIGN_ENTITLEMENTS= ENABLE_DEBUG_DYLIB=NO
if [ "$mode" = install ]; then
    set -- "$@" -destination "id=$device_id" -allowProvisioningUpdates CODE_SIGN_STYLE=Automatic
    if [ -n "${DEVELOPMENT_TEAM:-}" ]; then set -- "$@" "DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM"; fi
    echo "==> Building development-signed preview for $device_name"
else
    set -- "$@" -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=
    echo '==> Building unsigned device preview'
fi
xcodebuild "$@" build

app="$stage/DerivedData/Build/Products/Debug-iphoneos/$scheme.app"
[ -d "$app" ] || die "missing built app: $app"
xcrun vtool -show-build "$app/$scheme"

if [ "$mode" = ipa ]; then
    output="$root/LNReaderBloodPreview-unsigned.ipa"
    python3 "$here/pack-device.py" "$app" "$here/ios/Info.plist" "$output"
    printf 'Unsigned IPA: %s\nRe-sign/install with AltStore or SideStore.\n' "$output"
else
    python3 "$here/pack-device.py" "$app" "$here/ios/Info.plist"
    [ -s "$app/embedded.mobileprovision" ] || die 'missing development provisioning profile'
    codesign --verify --strict "$app"
    xcrun devicectl device install app --device "$device_id" "$app"
    if [ "$launch" -eq 1 ]; then
        xcrun devicectl device process launch --device "$device_id" --terminate-existing org.readah.lnreader.bloodpreview
    fi
    printf 'Installed LNReader Preview on %s\n' "$device_name"
fi
