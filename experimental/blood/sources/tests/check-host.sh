#!/bin/sh
# Use the core archive and header from this platform's Blood build, not an iOS
# archive on the host. No network, simulator or provider credentials are needed.
set -eu
[ "$#" -eq 2 ] || { echo 'Usage: check-host.sh path/to/LNReaderBlood.h path/to/libLNReaderBlood.a' >&2; exit 2; }
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH='' cd -- "$here/../../../.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/lnreader-source-check.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
cp "$1" "$work/LNReaderBlood.h"
archive=$(CDPATH='' cd -- "$(dirname -- "$2")" && pwd)/$(basename -- "$2")
printf '%s\n' 'module LNReaderBlood { header "LNReaderBlood.h" export * }' > "$work/module.modulemap"
run() {
    check=$1
    shift
    "${SWIFTC:-swiftc}" -parse-as-library -swift-version 5 -D LNREADER_BLOOD -I "$work" \
        "$root/experimental/blood/app/Host/BloodRuntime.swift" \
        "$root/experimental/blood/app/Catalog/BloodSourceListingRequest.swift" \
        "$root/Features/Browse/SourceListingRequest.swift" "$@" "$archive" -o "$work/$check"
    "$work/$check"
}
run existing "$root/tests/SourceListingRequestChecks.swift"
run catalog "$root/experimental/blood/app/Catalog/BloodCatalogHandles.swift" \
    "$root/experimental/blood/app/Catalog/BloodCatalogRoutes.swift" "$here/CatalogHostChecks.swift"
