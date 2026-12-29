# Download jobs, library refresh, cloud upload

`lnreader.jobs` contains pure Blood state transitions. The existing Swift app does not call them yet. There is no HTTP, Apple API, cloud login, filesystem, or database access in these files.

## How to drive a download

1. Restore SwiftData rows with `DownloadQueue.from_stored` and a **new worker-session epoch**, or create an empty queue. Unknown raw states and duplicate identities fail the entire import without rewriting data. An interrupted transfer becomes queued; a completed item with a confirmed missing manifest becomes failed. Manifest inspection stays native.
2. Enqueue by `lnreader.core.ChapterKey`: the source, opaque entry URL, and opaque chapter URL all matter. Load the durable host's existing sort order into `DownloadCursor` once per order revision. `claim_next` rechecks current eligibility and connectivity and returns a lease for exactly one worker. A user-reordered list requires a fresh revision; an interruption leaves the current chapter at the head until its worker drains. The host persists phase, error detail and order using the existing model; this module doesn't introduce a second file format.
3. Stage a transfer separately for each lease. Route real progress to `measure`; a zero or missing measurement is not a percentage. Path loss or background expiration calls `interrupt`, which requeues; a user pause stays paused. After a stop request the host cancels its worker, discards uncommitted files, then calls `settle`. A later job cannot claim the slot until the original worker drains.
4. Recheck `may_install` on the same serialized owner before atomically installing staged chapter files, without allowing cancel/retry between that check and publication. Report `Installed` only after installation succeeds. Stale callbacks cannot complete another attempt. Cancelling doesn't delete a completed chapter. Any separately authorized deletion stays native and preserves files if saving model changes fails.

## Incremental library updates

The host captures a `DirectoryVersion` before requesting pages. Under the directory writer's transaction, re-read that version, load fresh stored slots, and call `latest_write`. The store epoch changes when switching stores; the revision must change for **every** relevant directory edit. A changed book, store, or revision causes a no-op. The shared core verifies URL positions and the tail anchor. A missing anchor, conflict or shrink requests full reconciliation rather than interpreting absent rows as deleted. No incremental decision clears reading history, marks a partial directory complete or updates its authoritative timestamp.

`LibraryRefresh` gives a background run a stable identity, deduplicates scheduled entries, and counts each result once. Only send `Saved(n)` after the native database transaction commits, reporting actual announceable new chapters, not the raw length of a fetched page. On rollback send the failed outcome for each staged entry. An interrupted title isn't counted as checked. Opened failure receipts are snapshots.

## Whole-library cloud upload

`CloudUpload` is deliberately distinct from incremental chapter refresh. The native host first freezes the complete payload and ordered blob plan, reads the target cloud head, and displays the exact local/remote title counts and target account. A local revision must identify **all** reviewed content (including equal-count edits, bookmarks, files and settings); the remote revision must identify the actual cloud snapshot, not the API's schema version. Uploading an empty snapshot over an existing one requires a separate explicit choice.

No blob may be sent before confirmation. Send only the index returned by `next_blob`, acknowledge it only on native transfer success, and route callbacks to their original upload instance. The final write must enforce the exact returned precondition **atomically on the server**. Re-reading cloud state before an unconditional PUT is not equivalent. The checked-in Swift v2 client sends an unconditional `PUT /api/sync`; no compatible conditional-write backend is established here. Keep `conditional_publish` false unless the host can prove this capability. The experimental gate then fails closed; it doesn't change the shipping client's behavior.

## Offline checks

From the containing `experimental/blood` package with Blood 0.0.26:

```sh
blood check --offline
blood test jobs/ --engine vm --offline
blood test jobs/ --engine native --offline
```

The tests use synthetic keys, manifests, core directory windows, and simulated host completion events. They do not establish iOS background execution, actual atomic disk installation, live server support, or cryptographic suitability. Transport, credentials and cryptography stay in the native host.
