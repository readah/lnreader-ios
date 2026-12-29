#!/bin/sh
# A two-way synthetic parity probe against the actual app DTOs. No real backup
# or user file is accepted as an argument; only private temporary files are used.
set -eu
if [ "$(uname -s)" != Darwin ]; then
    echo "Requires macOS with Xcode/SwiftData; no Apple compatibility check ran." >&2
    exit 2
fi

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo=$(CDPATH='' cd -- "$here/../../../.." && pwd)
blood=$(command -v "${BLOOD:-blood}")
case "$blood" in /*) ;; *) blood="$(pwd)/$blood";; esac
case "$("$blood" --version)" in "blood 0.0.26 "*) ;; *)
    echo "Requires the project's pinned Blood v0.0.26." >&2; exit 2;; esac
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/codec"
cp "$repo/experimental/blood/core/chapters.blood" "$here/../snapshot.blood" "$scratch/codec/"
cp "$here/stdio.blood.in" "$scratch/codec/stdio.blood"
cat > "$scratch/codec/package.blood" <<'MANIFEST'
Package {
    name: "lnr_parity"
    toolchain: "0.0.26"
    entry: "lnr_parity.main"
    caps: [.Stdio]
}
MANIFEST
(cd "$scratch/codec" && "$blood" build lnr_parity.main -o "$scratch/round-trip")

# Use the same production files as the project's existing headless offline
# test target. Only this tiny test main changes; the real models stay untouched.
cd "$repo"
xcrun swiftc -parse-as-library -swift-version 5 \
    Models/Schema/ContentKind.swift Models/Schema/EntryStatus.swift \
    Models/Schema/UpdateStrategy.swift Models/Schema/DownloadState.swift \
    Models/Schema/SchemaV1.swift Models/Schema/SchemaV2.swift \
    Models/Schema/SchemaV3.swift Models/Schema/SchemaV4.swift \
    Models/UserProfile.swift Services/Sources/SourceKey.swift \
    Services/Sources/SourceModels.swift Services/LibraryBackup.swift \
    Services/ChapterOrder.swift Services/ChapterVisibility.swift \
    Features/Entry/ScanlatorRules.swift Services/OfflineChapters.swift \
    "$here/FoundationParity.swift" -o "$scratch/foundation"
"$scratch/foundation" emit > "$scratch/input.json"
"$scratch/round-trip" < "$scratch/input.json" > "$scratch/output.json"
"$scratch/foundation" check < "$scratch/output.json"
