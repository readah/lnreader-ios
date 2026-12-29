# Persistence: native backup JSON and a non-destructive restore plan

This is the Blood port of one boundary, not a new database or backup format.
It has no host capabilities or production call site. A read-only inspector may
be exported by the integrated library; restore has no write ABI.

**Wire format.** `decode_snapshot_json` and `encode_snapshot_json` model all
fields of LNReader's `LibraryBackup.Snapshot` payload version **2** at
`4fd1c74` (`Services/LibraryBackup.swift`). The input is plaintext JSON after
the Apple host has authenticated/decompressed it, if applicable. Dates are
Foundation seconds since 2001-01-01, including fractions; binary fields are
opaque standard base64; track IDs remain signed 64-bit integers. Missing/null
optional values are equivalent. JSON formatting, object member order, and the
presence of null optionals are not a byte-for-byte archival contract. Keep the
original bytes.

The decoder bounds the input at 256 MiB and 100,000 titles, rejects ambiguous
duplicate members/identities, checks enum values, finite reading state, binary
data and lexical local-file paths. Strict unknown-field handling is intentional:
never accept a future field and write it back as if it were absent. A failure
means **use the existing Swift importer with the unchanged input**, not
“corrupt backup.” The host still validates that the preferences blob is a
property-list dictionary and that file paths do not resolve outside its root.
This whole-document port is not yet memory-profiled for production-size iOS
archives.

**Restore.** `plan_restore(local_entries, local_categories, saved, scope)`
returns new entry/category values and counts, or no plan. It never mutates its
inputs. Identity is the pair (exact persisted source key, exact entry URL),
then chapter URL within a book. Titles, display order and chapter numbers are
not identifiers. Distinct scanlators with separate URLs stay separate.
`inLibrary`, read and bookmark are additive. The planner keeps local metadata
and memos; combines reading state with its corresponding cursor, retains
known paragraphs on missing data, and advances history and tracker progress
without rewinding. A conflict in book kind or tracker identity aborts the plan.
This is *backup import*, not the cloud's authoritative “Sync down” operation.

Neither `FullArchive` nor `PartialSelection` prunes missing rows. A fresh
full-archive book may inherit its saved `lastUpdate`; a partial selection may
never certify a fresh nonlocal directory. Adding a previously unknown chapter
to an existing nonlocal book invalidates completeness until the source
certifies the directory again, even when the backup is full. A matched subset
cannot downgrade a completed local directory or promote an incomplete one.
These conservative rules deliberately differ from blind snapshot replacement.

Unicode text is preserved in the wire records. Swift compares canonically
equivalent strings as equal, whereas this Blood version compares bytes. The
restore planner therefore defers **non-ASCII identity strings** (source keys,
book/chapter URLs, category names) to Swift with `NeedsHostIdentity` rather than
merging possibly equivalent records. It does not reject Unicode titles or
other display text. No URLs, IDs or paths are normalized or rewritten here.

**Still on Apple.** SwiftData schema V1–V4 and its migration plan; on-disk
transactions; preferences; file containment, symlinks and rollback; categories
and relationships in the live store; highlights (not represented in native
Snapshot v2); download assets; cloud sync; Mihon `.tachibk`/protobuf; and the
LNRB outer envelopes (2 sealed, 3 compressed/sealed, 4 compressed/plaintext).
No keys, accounts, real archives, or library databases are required by these
tests. Before wiring this up, compare real Swift `JSONEncoder`/`JSONDecoder`
on synthetic records in both directions, compare plans against in-memory
SwiftData, and profile representative large archives on Apple. Do not turn the
experimental DTO codec into the default importer based on these tests alone.

**Verify offline**, from `experimental/blood` with the pinned v0.0.26 compiler:

```sh
blood check
blood test --engine vm persistence/snapshot_tests.blood persistence/restore_tests.blood
blood test --engine native persistence/snapshot_tests.blood persistence/restore_tests.blood
```

The fixtures include the known native source keys (including retired
MangaKatana), same entry path on multiple sources, two same-number releases,
sparse absolute ordinals, binary data, large tracker IDs above 2^53, fractional
dates, partial/full imports, idempotence, and validation failures. The shipping
Apple host already has separate coverage via `./scripts/check.sh offline`.

On a Mac, run `experimental/blood/persistence/apple/check.sh` from the repo
with `BLOOD` set to the pinned compiler (or `blood` in PATH). It builds the
actual production Foundation DTOs, sends a synthetic v2 JSON through the Blood
codec, calls the production `LibraryBackup.open`, and checks every typed field
against the original. It never reads the user's defaults, Keychain, files, or
SwiftData. This acceptance gate requires Xcode and is not covered by Linux tests.

The C inspection endpoint accepts an already-decrypted/decompressed JSON payload only; a rejection means Blood did not accept that representation, not that a user backup is corrupt. Keep the bytes, and defer to the shipping Swift codec rather than deleting or overwriting anything.
