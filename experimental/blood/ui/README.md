# LNReader’s Blood UI

For the **real LNReader app** with your own books and real source catalogs, use the [full product installer](../app/README.md). `product/` owns the live Blood surfaces. The rest of this page describes the **older standalone fixture** retained for regression tests, not the product. Source and toolchain: [Blood v0.0.26](https://github.com/anomalyco/blood/tree/v0.0.26), commit `5e39bf1df33b6f948a10ad29dc8060682bf0233d`. The workspace lock pins all ten official packages. No renderer sources or prebuilt artifacts are vendored.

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

#### Physical iPhone (fixture only)

Use an Apple Silicon Mac with Xcode 26 or newer, an iPhoneOS 26+ SDK, Python 3,
and the [Blood 0.0.26 compiler](https://github.com/anomalyco/blood/releases/tag/v0.0.26).
Clone the pinned renderer source once (no CI or release workflow is used):

```sh
git clone --depth 1 --branch v0.0.26 https://github.com/anomalyco/blood.git ~/blood-v0.0.26
```

To intentionally install the synthetic development fixture **instead of** the real Blood app, use the physical-device workflow from
`./scripts/install-release.sh fast`:

```sh
BLOOD_SOURCE="$HOME/blood-v0.0.26" ./experimental/blood/ui/preview/install-fixture.sh
```

This builds a Debug arm64 iPhone static library and links the actual tagged UIKit
controller and Metal renderer into a **separate** development-signed app. It uses
the existing paired-device picker, automatically provisions through Xcode, installs
and launches `org.readah.lnreader.bloodpreview`. The shipping app and its data are
not touched. Unlock and trust the iPhone, enable Developer Mode, and sign into your
Apple development account in Xcode. Your existing ignored `Config/Local.xcconfig`
may supply `DEVELOPMENT_TEAM` (or pass it in the environment). No new app capability
or distribution certificate is needed. If multiple devices are paired, the picker
asks; `--device "iPhone name"` chooses one and `--no-launch` skips opening it.
The script fetches the existing locked packages directly from the verified
`BLOOD_SOURCE` checkout using Blood's official-repository override, so dependency
bootstrap requires no GitHub connection after the initial clone. It verifies
`package.lock` is unchanged before the frozen, offline build and retains isolated
build directories for incremental builds. It keeps the local endpoint scoped to
the compiler subprocess, and uses a separate package cache under
`~/Library/Caches/org.readah.lnreader.bloodpreview/v0.0.26/pkgs` (override with an
absolute `BLOOD_PKG_CACHE`) so endpoint-bound provenance receipts do not conflict
with normal Blood projects. Set `BLOOD=/absolute/path/to/compiler` if Blood is
not on PATH. Blood 0.0.26 requires a whitespace-free checkout path; a symlink
with no whitespace to the exact checkout is also accepted. For an incomplete,
filtered checkout, obtain the full shallow tag as shown above. Do not regenerate
or update the lockfile, or enable unverified local dependencies.

#### Unsigned IPA (AltStore / SideStore)

To build without provisioning, signing or connecting a phone:

```sh
BLOOD_SOURCE="$HOME/blood-v0.0.26" ./experimental/blood/ui/preview/install-fixture.sh --ipa
```

Output: `LNReaderBloodPreview-unsigned.ipa` in the repository root. The packer checks
the separate bundle ID, source version, iPhoneOS metadata and the executable's actual
arm64 Mach-O device platform and deployment target. The archive uses a deterministic
`Payload/LNReaderBloodPreview.app/` layout; the packer rejects provisioning/signature
resources. Import it into AltStore or SideStore to apply your personal signing
identity and provisioning profile. An unsigned IPA cannot install by itself.

#### Optional simulator recipe

On an Apple Silicon Mac with Xcode and an iOS 26+ Simulator SDK, the existing
`preview/build-simulator.sh` recipe remains available when run from this UI directory
with the same pinned `BLOOD_SOURCE`. It builds only the isolated simulator app.

#### Verification

The Blood callback library and C client were built and executed on Linux. The
physical-device packaging tests can run independently with
`python3 preview/pack_device_test.py` from this UI directory: they exercise metadata,
synthetic Mach-O headers, deterministic ZIP output, and rejection of simulator or
signed/provisioned inputs. The installer-entrypoint regression tests
(`python3 preview/install_fast_test.py`) use test doubles to check first-use and
repeat bootstrap, isolated local-mirror admission, frozen offline build, and the lockfile guard. These tests do
not create runnable iPhone binaries.

The Objective-C Apple link, on-device signing and install, actual iPhone rendering,
Dynamic Type, VoiceOver rotor/navigation, touch inertia, long-text layout, memory
pressure and reader parity remain Apple-device validation gates. This snapshot is
deliberately not production-ready.
