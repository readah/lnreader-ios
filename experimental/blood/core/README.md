# Chapter core

`EntryKey(source,path)` and `ChapterKey(entry,path)` are structural keys, not concatenated strings. Never deduplicate by number, title, or scanlator. The Apple adapter supplies canonically composed **comparison keys** because Swift String compares canonically equivalent spellings; it applies Blood's permutation to the *original* records. No trimming, URL decoding, case folding or rewriting of persisted/request URLs occurs. Native callers interoperating with Swift must honor that same identity contract.

* **One-shot directories:** count numeric rises/falls ignoring unusable numbers; if tied, compare upload timestamps (fractional Unix seconds); if still tied, honor provider order. Reverse once if needed, skip empty keys, keep the first occurrence in normalized order. Never numerically sort volumes or merge scanlators. `chapter_window` returns at most 500 display rows, aligned to the selected edge; it does not claim that a full-response provider downloaded only 500.
* **Native pages:** require bounded, oldest-first rows with unique nonempty keys and valid absolute ordinals. `FeedSpan` grows only across overlapping/touching ranges with the same total. Retain more than 500 already displayed rows, and never jump across disjoint caches. `reader_step` asks for the next absolute ordinal, not the next cached array element. The caller owns source page fetches, cancellation, ordering of visible rows, and scroll/UI state.
* **Normal refresh:** `observe_latest` checks one or two contiguous same-revision pages ending at the new total against the title's sparse or complete baseline. A complete baseline can append only a verified suffix sharing an old anchor. Reorder, shrink, duplicate, gap, stale revision or unknown anchor must trigger reconciliation; partial observations cannot delete, mark read, establish completeness, or advance the authoritative timestamp. `lnreader.jobs.latest_write` additionally rejects a changed transaction/version before applying that decision.

## Host ABI, version 1

The compiler-generated `LNReaderBlood.h` defines layouts and exact prototypes. Inputs and output storage are borrowed only during a synchronous call. Register the current thread, sample `blood_last_trap_code()` immediately after each exported call, and leave that thread when finished. Never alias a mutable output with input memory. No Blood object, closure or allocator crosses the ABI.

| Export (common `lnr_blood_` prefix) | Function |
|---|---|
| `abi_version` | Return 1. |
| `chapter_window` | Map a zero-based position and sort edge to a bounded absolute span. Empty directory accepts position 0 only. |
| `feed_include`, `feed_resize`, `feed_next` | Join a continuous displayed span, adjust an authoritative local total, and determine its next position. |
| `normalize_chapters` | Borrow UTF-8 comparison bytes and flat metadata rows; write original record indices, not modified URLs. |
| `inspect_snapshot_json` | Borrow already-decoded v2 JSON; count entries, chapters, categories and files. Never open a database, decrypt a backup, or carry out a restore. |

Statuses are `0` success, `1` invalid input, `2` no further feed position, `3` output too small (only required count is written), `4` unsupported snapshot version, `5` snapshot exceeds limit. A runtime trap is separate from these statuses and can return zero, which is why the host must check it independently. Reported snapshot counts cover recognized data; they do not validate an Apple property list or authorize an import.

From `experimental/blood`, run `./verify.sh` with Blood v0.0.26, Clang 16+, and a C11 compiler. `BLOOD`, `BLOOD_CC`, and `CC` may be set to explicit executables. This runs the real VM and native tests, compiles the static library and generated header, and links and runs the C smoke without GitHub or a provider.

### Live library in the experimental iOS build

The experimental target consumes the chapter ABI in the production
`ChapterDirectorySession` and `ChapterFeedSpan` paths. The selected entry and
all writes still belong to SwiftData. Blood also selects the continue-reading
position and orders/filters the live shelf in whole batches:

* `lnr_blood_chapter_resume` reads oldest-first unread flags and a last-opened
  index. A missing last-opened row is `UINT64_MAX`; an empty list returns status 2.
* `lnr_blood_library_filter` accepts fact bits in order: downloaded, unread,
  new, started, completed, tracked. Include and exclude masks cannot overlap.
  It emits the original offsets, in order, into a caller-owned array.
* `lnr_blood_library_sort` orders numeric date/count ranks in either direction;
  missing/empty values can go last independently. Swift preserves locale-aware
  alphabetical collation for titles and ties, without rewriting stored text.

Run `./core/tests/verify-library-flow.sh` from this directory with Blood 0.0.26
and Swift 6.2+. It compiles the actual app policy adapters and chapter session
against the generated static archive. Deterministic metadata exercises every
filter combination, numeric orders, resume and pagination without contacting
providers or touching a library. This does not verify SwiftUI, SwiftData or
physical-device rendering.
