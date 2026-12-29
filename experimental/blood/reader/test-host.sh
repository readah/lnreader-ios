#!/bin/sh
# Build a host-platform archive, then exercise the same Swift bridge the
# physical-device build links. No simulator and no provider/network access.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
pkg=$(CDPATH='' cd -- "$here/.." && pwd)
root=$(CDPATH='' cd -- "$pkg/../.." && pwd)
blood=$(command -v "${BLOOD:-blood}")
swiftc=$(command -v "${SWIFTC:-swiftc}")
work=$(mktemp -d "${TMPDIR:-/tmp}/lnreader-reader.XXXXXX")
trap 'rm -rf -- "$work"' EXIT
(cd "$pkg" && "$blood" --db "$work/db" build lnreader --offline --emit staticlib \
    --emit-header "$work/LNReaderBlood.h" -o "$work/libLNReaderBlood.a")
printf '%s\n' 'module LNReaderBlood { header "LNReaderBlood.h" export * }' > "$work/module.modulemap"
case "$(uname -s)" in Linux) set -- -Xlinker -ldl -Xlinker -lpthread -Xlinker -lm;; Darwin) set --;; *) exit 2;; esac
"$swiftc" -O -D LNREADER_BLOOD -I "$work" \
    "$pkg/app/Host/BloodRuntime.swift" "$pkg/app/Reader/BloodReading.swift" \
    "$root/Features/MangaReader/MangaProgress.swift" "$root/Features/MangaReader/PagePrefetchPlan.swift" \
    "$root/Models/ReadingNavigation.swift" "$here/tests/ReaderChecks.swift" \
    "$work/libLNReaderBlood.a" "$@" -o "$work/reader-tests"
"$work/reader-tests"
