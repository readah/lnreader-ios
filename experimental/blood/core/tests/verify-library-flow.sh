#!/bin/sh
# Exercise the experimental app's Swift policy adapters with real Blood code.
# No iPhone, network, SwiftData database, or live provider required.
set -eu
repo=$(CDPATH='' cd -- "$(dirname -- "$0")/../../../.." && pwd)
blood=$(command -v "${BLOOD:-blood}")
swift=$(command -v "${SWIFTC:-swiftc}")
case "$blood" in /*) ;; *) blood="$(pwd)/$blood";; esac
case "$swift" in /*) ;; *) swift="$(pwd)/$swift";; esac
case "$("$blood" --version)" in 'blood 0.0.26 '*) ;; *) echo 'Blood 0.0.26 required' >&2; exit 2;; esac
work=$(mktemp -d "${TMPDIR:-/tmp}/lnreader-library.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
(cd "$repo/experimental/blood" && "$blood" --db "$work/db" build lnreader --offline --emit staticlib \
    --emit-header "$work/LNReaderBlood.h" -o "$work/libLNReaderBlood.a")
printf 'module LNReaderBlood { header "LNReaderBlood.h" export * }\n' > "$work/module.modulemap"
cd "$repo"
"$swift" -parse-as-library -swift-version 5 -I "$work" \
    Models/Schema/ContentKind.swift Models/Schema/EntryStatus.swift \
    Models/Enums/LibraryFilter.swift Models/Enums/SortOrder.swift Models/Enums/LibrarySort.swift Features/Library/LibraryGridColumns.swift \
    Services/Sources/SourceModels.swift Services/Sources/SourceFilters.swift Services/Sources/CatalogSource.swift \
    Services/ChapterOrder.swift experimental/blood/core/apple/ChapterOrdering.swift \
    "${BLOOD_RUNTIME:-experimental/blood/app/Host/BloodRuntime.swift}" experimental/blood/app/Library/BloodLibraryPolicy.swift experimental/blood/app/Library/BloodChapterDirectory.swift \
    experimental/blood/core/tests/support/LibraryFlowHost.swift experimental/blood/core/tests/LibraryFlowChecks.swift \
    "$work/libLNReaderBlood.a" -o "$work/flow-check"
"$work/flow-check"
