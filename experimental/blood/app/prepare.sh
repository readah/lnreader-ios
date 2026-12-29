#!/bin/sh
# Prepare only the pinned Blood libraries, UIKit renderer and plist for the
# "Blood" Xcode configuration. Reuses compiler work and fetches from the already
# verified local source tree, not from GitHub on every install.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
pkg=$(CDPATH='' cd -- "$here/.." && pwd)
root=$(CDPATH='' cd -- "$pkg/../.." && pwd)
die() { printf 'LNReader Blood: %s\n' "$*" >&2; exit 1; }
[ "$(uname -s)" = Darwin ] && [ "$(uname -m)" = arm64 ] || die 'Apple Silicon Mac required'
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
sdk_version=$(xcrun --sdk iphoneos --show-sdk-version)
[ "${sdk_version%%.*}" -ge 26 ] || die 'iPhoneOS 26+ SDK required'
cache="$HOME/Library/Caches/org.readah.lnreader.bloodpreview/v0.0.26"
mkdir -p "$cache"
# Keeps the complete compiler distribution together: its std-store and runtime
# are resolved relative to the executable.
if [ -n "${BLOOD:-}" ]; then
    compiler=$(command -v "$BLOOD") || die "compiler not found: $BLOOD (unset BLOOD to use the pinned cached toolchain)"
elif command -v blood >/dev/null 2>&1; then
    compiler=$(command -v blood)
else
    compiler="$cache/toolchain/blood"
    if [ ! -x "$compiler" ]; then
        [ ! -e "$cache/toolchain" ] || die 'incomplete cached toolchain; set BLOOD to a working v0.0.26 binary'
        temp=$(mktemp -d "$cache/compiler.XXXXXX")
        trap 'rm -rf -- "$temp"' EXIT
        printf '%s\n' '==> Downloading pinned Blood 0.0.26 compiler (one time)'
        curl -fL 'https://github.com/anomalyco/blood/releases/download/v0.0.26/blood-0.0.26-macos-arm64.tar.gz' -o "$temp/compiler.tgz"
        (cd "$temp" && printf '%s  compiler.tgz\n' d057a989731a975d68da322a5cee546b72dff5a0553ae9a7df0bf3cdbe2bf028 | shasum -a 256 -c -)
        mkdir "$temp/toolchain"
        tar -xzf "$temp/compiler.tgz" -C "$temp/toolchain"
        [ -x "$temp/toolchain/blood" ] || die 'unexpected Blood release archive layout'
        mv "$temp/toolchain" "$cache/toolchain"
    fi
fi
compiler="$(CDPATH='' cd -- "$(dirname -- "$compiler")" && pwd)/$(basename -- "$compiler")"
case "$("$compiler" version)" in 'blood 0.0.26'|'blood 0.0.26 '*) ;; *) die 'expected Blood compiler 0.0.26' ;; esac

if [ -n "${BLOOD_SOURCE:-}" ]; then
    src=$BLOOD_SOURCE
elif [ -d "$HOME/blood-v0.0.26" ]; then
    src="$HOME/blood-v0.0.26"
else
    src="$cache/source"
    if [ ! -d "$src" ]; then
        printf '%s\n' '==> Cloning the pinned renderer source (one time)'
        git clone --depth 1 --branch v0.0.26 https://github.com/anomalyco/blood.git "$src"
    fi
fi
src=$(CDPATH='' cd -- "$src" && pwd) || die 'BLOOD_SOURCE does not exist'
case "$src" in *[[:space:]]*|*[[:cntrl:]]*) die 'BLOOD_SOURCE needs a whitespace-free checkout path or symlink' ;; esac
[ "$(git -C "$src" rev-parse HEAD)" = 5e39bf1df33b6f948a10ad29dc8060682bf0233d ] || die 'expected the v0.0.26 Blood checkout'
[ -z "$(git -C "$src" status --porcelain --untracked-files=all -- pkg/ui)" ] || die 'pinned renderer has local modifications'

build="$root/.build/blood-app"
mkdir -p "$build/core" "$build/ui"
python3 "$here/make-info.py" "$root/Info.plist" "$build/Info.plist" "$src"
export BLOOD_IOS_SDK="$sdk"
printf '%s\n' '==> Building Blood reader, library, catalog and job policies'
(cd "$pkg" && "$compiler" --db "$build/core-db" build lnreader --offline --emit staticlib --target ios-arm64 \
    --emit-header "$build/core/LNReaderBlood.h" -o "$build/libLNReaderBlood.a")
printf '%s\n' '==> Building the real Blood library and catalog surfaces'
(
    cd "$pkg/ui"
    export BLOOD_PKG_OFFICIAL_REPO="$src" BLOOD_PKG_ALLOW_LOCAL=0
    export BLOOD_PKG_CACHE="${BLOOD_PKG_CACHE:-$cache/pkgs}"
    [ -s package.lock ] || die 'missing pinned UI package.lock'
    locked=$(shasum -a 256 package.lock)
    "$compiler" pkg fetch
    [ "$(shasum -a 256 package.lock)" = "$locked" ] || die 'Blood dependency fetch changed package.lock; refusing to build'
    "$compiler" --frozen --db "$build/ui-db" build lnreader.productui --offline --emit staticlib --target ios-arm64 \
        --rt-prefix lnr_product_ui --emit-header "$build/ui/BloodApp.h" -o "$build/libLNReaderBloodUI.a"
)
bridge="$pkg/ui/product/apple"
# Apple UIKit/Metal/voiceover/texture bindings. Upstream renderer uses C23
# #embed for its exact shader source; compile it with the same device target.
compile_objc() {
    xcrun --sdk iphoneos clang -target arm64-apple-ios26.0 -isysroot "$sdk" -std=c23 \
        -fobjc-arc -fblocks -fmodules -O1 -I "$build/ui" -I "$src/pkg/ui" -I "$src/pkg/ui/mac" \
        -c "$1" -o "$2"
}
compile_objc "$src/pkg/ui/mac/metal_mac.m" "$build/metal.o"
compile_objc "$bridge/BloodProductSurface.m" "$build/surface.o"
xcrun --sdk iphoneos libtool -static -o "$build/libLNReaderBloodRenderer.a" "$build/metal.o" "$build/surface.o"
copy_if_changed() { if ! cmp -s "$1" "$2"; then cp "$1" "$2"; fi; }
copy_if_changed "$here/core.modulemap" "$build/core/module.modulemap"
copy_if_changed "$bridge/BloodProductSurface.h" "$build/ui/BloodProductSurface.h"
copy_if_changed "$here/ui.modulemap" "$build/ui/module.modulemap"
for output in "$build/core/LNReaderBlood.h" "$build/ui/BloodApp.h" "$build/libLNReaderBlood.a" "$build/libLNReaderBloodUI.a" "$build/libLNReaderBloodRenderer.a"; do
    [ -s "$output" ] || die "missing build product: $output"
done
