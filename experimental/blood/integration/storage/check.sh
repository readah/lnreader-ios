#!/bin/sh
# Offline adapter checks: real Swift bridge, actual Blood static library, value fixtures.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
package=$(CDPATH='' cd -- "$here/../.." && pwd)
root=$(CDPATH='' cd -- "$package/../.." && pwd)
compiler=$(command -v "${BLOOD:-blood}")
swiftc=$(command -v "${SWIFTC:-swiftc}")
case "$compiler" in /*) ;; *) compiler="$(pwd)/$compiler";; esac
case "$swiftc" in /*) ;; *) swiftc="$(pwd)/$swiftc";; esac
case "$("$compiler" --version)" in 'blood 0.0.26 '*) ;; *) echo "Requires Blood v0.0.26" >&2; exit 2;; esac
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$package"
"$compiler" --db "$work/db" build lnreader --offline --emit staticlib \
    --emit-header "$work/LNReaderBlood.h" -o "$work/libLNReaderBlood.a"
cp "$package/app/core.modulemap" "$work/module.modulemap"
cp "$here/StorageBridgeChecks.swift.in" "$work/StorageBridgeChecks.swift"
case "$(uname -s)" in
    Linux) set -- -Xlinker -lm -Xlinker -ldl -Xlinker -lpthread ;;
    Darwin) set -- -Xlinker -lm -Xlinker -lpthread ;;
    *) exit 2 ;;
esac
"$swiftc" -D LNREADER_BLOOD -parse-as-library -swift-version 5 -I "$work" -L "$work" -lLNReaderBlood "$@" \
    "$package/app/Host/BloodRuntime.swift" "$root/Models/Schema/DownloadState.swift" \
    "$package"/app/Storage/*.swift "$work/StorageBridgeChecks.swift" -o "$work/storage-check"
"$work/storage-check"
