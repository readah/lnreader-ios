#!/bin/sh
# On Apple Silicon with the pinned Blood release and Xcode 26; run from the
# package directory. No installs, writes to the app, simulator boots or CI.
set -eu
if [ "$(uname -s)" != Darwin ] || [ "$(uname -m)" != arm64 ]; then
    echo "This gate needs an Apple Silicon Mac and Xcode's device and simulator SDKs." >&2
    exit 2
fi
BLOOD=${BLOOD:-blood}
PKG=${1:-lnreader}
version=$("$BLOOD" version)
case "$version" in 'blood 0.0.26'|'blood 0.0.26 '*) ;; *) printf 'Expected blood 0.0.26, got %s\n' "$version" >&2; exit 2;; esac
[ -f package.blood ] || { echo 'Run this in the Blood package directory.' >&2; exit 2; }
out=$(mktemp -d "${TMPDIR:-/tmp}/lnreader-blood-apple.XXXXXX")
printf 'Artifacts: %s\n' "$out"
export BLOOD_OFFLINE=1
for sdk in macosx iphoneos iphonesimulator; do
    case "$sdk" in
      macosx)          target=macos-arm64; triple=arm64-apple-macos15.0;;
      iphoneos)        target=ios-arm64; triple=arm64-apple-ios26.0;;
      iphonesimulator) target=ios-sim-arm64; triple=arm64-apple-ios26.0-simulator;;
    esac
    sdk_path=$(xcrun --sdk "$sdk" --show-sdk-path)
    slice="$out/$sdk"
    mkdir -p "$slice/include"
    "$BLOOD" --db "$slice/db" build "$PKG" --offline --emit staticlib --target "$target" \
        --emit-header "$slice/include/LNReaderBlood.h" -o "$slice/libLNReaderBlood.a"
    cat > "$slice/include/module.modulemap" <<'MODULE'
module LNReaderBlood {
    header "LNReaderBlood.h"
    export *
}
MODULE
    cat > "$slice/smoke.swift" <<'SWIFT'
import LNReaderBlood
import Foundation

@main
struct Smoke {
    static func main() {
        precondition(blood_thread_enter() == 0)
        defer { blood_thread_leave() }
        let version = lnr_blood_abi_version()
        let trap = blood_last_trap_code()
        precondition(trap == 0 && version == 1)
    }
}
SWIFT
    xcrun --sdk "$sdk" swiftc -sdk "$sdk_path" -target "$triple" -parse-as-library \
        -I "$slice/include" "$slice/smoke.swift" \
        "$slice/libLNReaderBlood.a" -o "$slice/abi-smoke"
    xcrun vtool -show-build "$slice/abi-smoke"
    if [ "$sdk" = macosx ]; then "$slice/abi-smoke"; fi
    if [ "$PKG" = lnreader ]; then
        xcrun --sdk "$sdk" swiftc -sdk "$sdk_path" -target "$triple" -parse-as-library \
            -I "$slice/include" app/Host/BloodRuntime.swift \
            core/apple/ChapterOrdering.swift core/tests/ChapterOrderingChecks.swift \
            "$slice/libLNReaderBlood.a" -o "$slice/chapter-ordering-checks"
        if [ "$sdk" = macosx ]; then "$slice/chapter-ordering-checks"; fi
    fi
done
a="$out/iphoneos"; b="$out/iphonesimulator"
cmp "$a/include/LNReaderBlood.h" "$b/include/LNReaderBlood.h"
xcodebuild -create-xcframework \
    -library "$a/libLNReaderBlood.a" -headers "$a/include" \
    -library "$b/libLNReaderBlood.a" -headers "$b/include" \
    -output "$out/LNReaderBlood.xcframework"
printf '%s\n' "Host checks passed and both Apple mobile variants linked; no simulator or device app has been run."
