#!/bin/sh
# Build the core for the machine running the regression tests, not for iPhoneOS.
set -eu
[ "$#" = 1 ] || { echo 'Usage: build-blood-host.sh OUTPUT_DIRECTORY' >&2; exit 2; }
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd)
mkdir -p "$1"
out=$(CDPATH='' cd -- "$1" && pwd)
if [ -n "${BLOOD:-}" ]; then
    compiler=$(command -v "$BLOOD")
elif command -v blood >/dev/null 2>&1; then
    compiler=$(command -v blood)
else
    compiler="$HOME/Library/Caches/org.readah.lnreader.bloodpreview/v0.0.26/toolchain/blood"
fi
[ -x "$compiler" ] || { echo 'Install pinned Blood v0.0.26 or set BLOOD to its executable' >&2; exit 2; }
compiler="$(CDPATH='' cd -- "$(dirname -- "$compiler")" && pwd)/$(basename -- "$compiler")"
case "$("$compiler" version)" in 'blood 0.0.26'|'blood 0.0.26 '*) ;; *) echo 'Expected Blood v0.0.26' >&2; exit 2;; esac
cd "$root/experimental/blood"
"$compiler" --db "$out/db" build lnreader --offline --emit staticlib --emit-header "$out/LNReaderBlood.h" -o "$out/libLNReaderBlood.a"
cp app/core.modulemap "$out/module.modulemap"
