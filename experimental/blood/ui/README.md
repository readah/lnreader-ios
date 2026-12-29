# LNReader’s Blood UI

An isolated native UI slice, not a replacement iOS build. The shipping SwiftUI target, library store, bundles, adapters and release jobs are untouched. Source and toolchain: [Blood v0.0.26](https://github.com/anomalyco/blood/tree/v0.0.26), commit `5e39bf1df33b6f948a10ad29dc8060682bf0233d`. The workspace lock pins all ten official packages. No renderer sources or prebuilt artifacts are vendored.

## What is implemented

- Library → entry → chapters → reader and Sources → source catalog → entry → chapters → reader. Back returns to the originating catalog/library and stepping out of the reader keeps the loaded chapter list. Source icons and entry covers are optional registered image handles; the entire card is one named action. The dark, monochrome layout reserves the bottom for status/tabs rather than covering controls.
- Chapters and catalogs render the visible rows plus a short overscan, not every loaded row. A measured scroll edge requests one next window; it cannot start another while busy, retry a failure by itself, or loop on an unchanged cursor. First load, retry, genuinely empty, refresh and explicit **Refetch all chapters** have distinct UI states. An append failure retains cached rows and the exact continuation. Refresh/refetch keeps the old list visible until the host delivers a reconciled projection.
- The text reader wraps local paragraphs, with a named retry after network failure. The manga UI displays a single registered page texture, with bounds-checked next/previous actions. It does not decode images, fetch a whole series or replace the shipping reader’s zoom/webtoon/narration behavior.

`Model.take_requests()` drains one-shot effects. A real host must bind nonzero row handles to collision-free core entry/chapter identities, never display labels or chapter numbers; normalize order/filter scanlators in the core; use its window API to produce at most 500 rows on first/append; and run provider I/O off the UI thread. Return the original request to `Mobile.rows`, `document` or `failed`; stale completions are ignored. The view does not own source pagination, persistence, pruning or update checkpoints. Real adapters/store/reader metadata have not been wired to this slice.

## Run locally

Install Blood 0.0.26 and a native compiler the Blood release supports, then, from this UI directory:

```sh
blood pkg fetch           # first use: materialize the pinned official dependencies
./verify-host.sh          # offline checks, native headless tests, C ABI smoke
```

Tests use original synthetic entries. They drive real Blood scene layout, accessibility semantics and the iOS event decoder, including taps and scrolling through a 500-row directory. Headless semantics are **not** a VoiceOver or Metal test. The C smoke links a real generated header and general-purpose host shared library, not an iOS binary. The pinned Linux UI package declares native linker flags; the Blood compiler refuses to embed those in a Linux static archive. This is why the non-Apple-host ABI check uses a shared library.

### Stand-alone UIKit fixture preview (Apple gate)

`preview/` is a separate package (`lnreader.preview`); the reusable views do not export the fixture ABI. It has two synthetic novels, a local source and 120 chapters per novel. It implements the four callbacks required by upstream’s `BloodViewController`, with independent main-thread handles, strict versioned route restoration and a private preview cache. It does not read or write LNReader app data.

On an Apple Silicon Mac with Xcode and an iOS 26+ Simulator SDK, set `BLOOD_SOURCE` to a **clean checkout of the exact upstream commit above**. After fetching dependencies:

```sh
BLOOD_SOURCE=/path/to/blood ./preview/build-simulator.sh
# The script prints the new, isolated .app path. To use a simulator you already booted:
xcrun simctl install booted /the/printed/LNReaderBloodPreview.app
xcrun simctl launch booted org.readah.lnreader.bloodpreview
```

The recipe links the tagged UIKit controller/Metal renderer, uses a separate bundle ID, and builds/signs only the local simulator bundle. It does not boot, install, launch, push, run CI, sign for distribution or publish. On the available Linux host, the Blood callback library and C client were built and executed. The ObjC app, Apple archive/link, real device rendering, Dynamic Type, VoiceOver rotor/navigation, touch inertia, long-text layout, memory pressure and on-device reader parity still require Apple validation. This snapshot is deliberately not production-ready.
