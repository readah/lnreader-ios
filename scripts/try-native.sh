#!/bin/sh
# Runs native sources against their live sites and prints PASS/FAIL per source.
# Needs network access; not part of the offline check suite.
#
#   scripts/try-native.sh                      every source
#   SOURCES=mangafire,novelfire scripts/try-native.sh
#   CHECK_FIXTURES=1 scripts/try-native.sh    offline source-drift fixture checks
#   QUERY=term                                 change the search term
#   EXTRA="Path/One.swift Path/Two.swift"      app files a source needs beyond the defaults
set -eu
cd "$(dirname "$0")/.."

if [ -n "${SWIFTSOUP_CHECKOUT:-}" ]; then
  SWIFTSOUP="$SWIFTSOUP_CHECKOUT/Sources"
else
  SWIFTSOUP=$(ls -d .build/blood-app-*/DerivedData/SourcePackages/checkouts/SwiftSoup/Sources \
    .build/device/SourcePackages/checkouts/SwiftSoup/Sources \
    "$HOME"/Library/Developer/Xcode/DerivedData/LNReader-*/SourcePackages/checkouts/SwiftSoup/Sources 2>/dev/null | head -1)
fi
MODDIR=${MODDIR:-/tmp/lnr-mac}
BIN=$MODDIR/native-live-checks-$$
CHECK=tests/NativeLiveChecks.swift
if [ "${CHECK_FIXTURES:-0}" = 1 ]; then
  CHECK="tests/NativeSourceDriftChecks.swift tests/ReadNovelFullChecks.swift tests/NovGoChecks.swift"
fi
work=$(mktemp -d "${TMPDIR:-/tmp}/lnreader-native.XXXXXX")
trap 'rm -f "$BIN"; rm -rf -- "$work"' EXIT
./scripts/lib/build-blood-host.sh "$work"

mkdir -p "$MODDIR"
if [ ! -f "$MODDIR/libSwiftSoup.a" ]; then
  xcrun swiftc -emit-library -static -disable-sandbox -module-name SwiftSoup \
    -o "$MODDIR/libSwiftSoup.a" -emit-module-path "$MODDIR/SwiftSoup.swiftmodule" \
    "$SWIFTSOUP"/*.swift
fi

# shellcheck disable=SC2086
xcrun swiftc -parse-as-library -swift-version 5 -disable-sandbox \
  -I "$work" experimental/blood/app/Host/BloodRuntime.swift \
  experimental/blood/core/apple/ChapterOrdering.swift experimental/blood/app/Library/BloodChapterDirectory.swift \
  experimental/blood/app/Catalog/BloodCatalogRoutes.swift \
  Models/Schema/ContentKind.swift Models/Schema/EntryStatus.swift \
  Services/Sources/SourceKey.swift Services/Sources/SourceModels.swift \
  Services/Sources/SourceFilters.swift Services/Sources/CatalogSource.swift \
  Services/Network/HTTPTypes.swift Services/Network/Interceptors.swift Services/Network/HTTPClient.swift \
  Services/Network/CookieJar.swift \
  Utilities/DateParsing.swift \
  Services/Sources/Native/*.swift ${EXTRA:-} $CHECK \
  -I "$MODDIR" -L "$MODDIR" -lSwiftSoup "$work/libLNReaderBlood.a" -o "$BIN"

if [ "${CHECK_FIXTURES:-0}" = 1 ]; then
  "$BIN"
else
  "$BIN" | grep -E '^(PASS|FAIL) '
fi
