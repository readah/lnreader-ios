#!/bin/sh
# Build the full LNReader Blood variant and install it on a paired iPhone.
#   ./scripts/install-blood.sh [fast] [--device NAME] [--no-launch]
#   ./scripts/install-blood.sh --ipa
# Optional: BLOOD, BLOOD_SOURCE, DEVELOPMENT_TEAM, LNREADER_SOURCE_PACKAGES.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
appdir="$root/experimental/blood/app"
usage() { sed -n '2,5p' "$0" | sed 's/^# *//'; }
die() { printf 'LNReader Blood: %s\n' "$*" >&2; exit 1; }
mode=install
launch=1
wanted=
while [ "$#" -gt 0 ]; do
    case "$1" in
        fast|--fast) ;;
        --device) [ "$#" -ge 2 ] && [ -n "$2" ] || die '--device needs a paired device name or identifier'; wanted=$2; shift ;;
        --no-launch) launch=0 ;;
        --ipa) mode=ipa ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; die "unknown option: $1" ;;
    esac
    shift
done
[ "$mode" != ipa ] || { [ -z "$wanted" ] && [ "$launch" -eq 1 ]; } || die '--ipa does not install or launch'
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || die 'use an Apple Silicon Mac with Xcode 26+'

if [ "$mode" = install ]; then
    if [ -n "$wanted" ]; then
        device=$(python3 "$root/scripts/lib/pick-device.py" "$wanted")
    else
        device=$(python3 "$root/scripts/lib/pick-device.py")
    fi
    [ -n "$device" ] || die 'no paired physical device; connect and trust your iPhone first'
    identifier=$(printf '%s' "$device" | cut -f1)
    name=$(printf '%s' "$device" | cut -f3)
fi

"$appdir/prepare.sh"
derived="$root/.build/blood-app-$mode/DerivedData"
set -- -project "$root/LNReader.xcodeproj" -scheme LNReader -configuration Blood \
       -sdk iphoneos -derivedDataPath "$derived" -onlyUsePackageVersionsFromResolvedFile BLOOD_PREPARED=YES
# Reuse the same pinned SwiftSoup/Glur checkouts as a normal fast install when
# available. No credentials or package pins are copied into the app.
packages=${LNREADER_SOURCE_PACKAGES:-}
if [ -z "$packages" ] && [ -d "$root/.build/device/SourcePackages" ]; then
    packages="$root/.build/device/SourcePackages"
fi
if [ -n "$packages" ]; then set -- "$@" -clonedSourcePackagesDirPath "$packages"; fi
if [ "$mode" = install ]; then
    set -- "$@" -destination "id=$identifier" -allowProvisioningUpdates CODE_SIGN_STYLE=Automatic
    if [ -n "${DEVELOPMENT_TEAM:-}" ]; then set -- "$@" "DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM"; fi
    printf '==> Building LNReader Blood for %s\n' "$name"
else
    set -- "$@" -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY=
    printf '%s\n' '==> Building unsigned LNReader Blood for iPhone'
fi
xcodebuild "$@" build

# Only the isolated, device arm64 product is ever passed to devicectl.
app="$derived/Build/Products/Blood-iphoneos/LNReaderBloodPreview.app"
bundle=org.readah.lnreader.bloodpreview
validator="$root/experimental/blood/ui/preview/pack-device.py"
if [ "$mode" = ipa ]; then
    output="$root/LNReaderBlood-unsigned.ipa"
    python3 "$validator" "$app" "$root/Info.plist" "$output"
    printf 'Unsigned IPA: %s\n' "$output"
else
    python3 "$validator" "$app" "$root/Info.plist"
    [ -s "$app/embedded.mobileprovision" ] || die 'missing development provisioning profile'
    codesign --verify --strict "$app"
    xcrun devicectl device install app --device "$identifier" "$app"
    if [ "$launch" -eq 1 ]; then
        xcrun devicectl device process launch --device "$identifier" --terminate-existing "$bundle"
    fi
    printf 'Installed LNReader Blood on %s. Your regular LNReader is unchanged.\n' "$name"
fi
