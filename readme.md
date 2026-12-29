# LNReader Blood for iOS

The experimental Blood rework of LNReader. The Library and source catalogs use
the actual Blood renderer, backed by the real persisted library and source
services. Blood also owns the portable chapter, reader-progress, catalog,
download and backup policies. Native SwiftData, UIKit/SwiftUI platform controls,
the two readers, source networking, audio, system file access and Apple
framework integrations remain where needed.

This branch has **one Blood app configuration**. It does not build or update
the regular Swift LNReader app. Its data, app identity and cloud-restore
workflow are isolated, so you can compare both on your phone.

## Build and test on a physical device

Requirements: an Apple Silicon Mac with Xcode 26+, a paired iPhone/iPad on
iOS 26+ with Developer Mode enabled, and your Apple development team.

```sh
cp Config/Local.xcconfig.example Config/Local.xcconfig   # once
# Set DEVELOPMENT_TEAM in that ignored file, or export DEVELOPMENT_TEAM.
./scripts/install-blood.sh fast
```

The installer selects a paired physical device, prepares the pinned Blood
0.0.26 libraries/renderer, builds, signs, verifies and installs **LNReader Blood**.
See the [physical device runbook](experimental/blood/app/README.md) for
toolchain overrides, backups and testing details. If you already have an
ordinary LNReader library, export a backup there and explicitly restore a copy
in LNReader Blood with the original recovery key. A new sandbox starts empty.

```sh
./scripts/install-blood.sh --ipa    # LNReaderBlood-unsigned.ipa
```

The unsigned IPA needs re-signing. Direct Xcode builds of the Blood configuration
run the same preparation step. The old install and IPA script names forward to
the isolated app; production release is disabled here. The regular app and
its release feed are maintained on [main](https://github.com/readah/lnreader-ios/tree/main).

## Checks

| Command | Purpose |
|---|---|
| `./experimental/blood/verify.sh` | Blood compiler check/lint, VM/native and actual C ABI tests |
| `./experimental/blood/core/tests/verify-library-flow.sh` | Swift library/directory bridge and adaptive grid checks |
| `./experimental/blood/reader/test-host.sh` | Actual reader-progress, prefetch and navigation bridge |
| `./experimental/blood/integration/storage/check.sh` | Actual download/backup/feed bridge |
| `./scripts/typecheck.sh` | Full app typecheck with iPhoneOS SDK and generated modules on Mac |
| `./scripts/check.sh all` | Original headless feature checks using real Blood core on Mac |
| `CHECK_FIXTURES=1 ./scripts/try-native.sh` | Offline native source regression fixtures |

The Blood compiler/checks run on Apple Silicon or a compatible Linux host.
Full app builds and SwiftData/WebKit tests need Apple's SDK. Native package/test
success does not verify actual Metal rendering, touch or device navigation.

## Layout

```
Models/Schema/     SchemaV1 — entries, chapters, history, categories, tracks, download queue
Models/Enums/      Library filters, sorts, badges, display modes
Features/          Library, Novel, MangaReader, Reader, Browse, History, Updates, More, Tracking
Services/          Sources (Native/ holds every site), Network, Images, Backup, downloads, TTS
Design/            Theme, control styles, shared view modifiers
Utilities/         Date parsing, HTML/XML, ZIP, gzip
tests/             Headless checks; scripts/check.sh compiles and runs them
docs/              Status ledger, performance numbers, feature notes
```

## Sources

- Each site is a `CatalogSource` in `Services/Sources/Native/`, registered by `NativeSources.all()`.
  Fixing a site means changing its Swift file and reinstalling the app.
- `scripts/try-native.sh` runs the sources against their live sites (`SOURCES=mangafire,novelfire`
  to pick some). It needs network access and is not part of `scripts/check.sh all`.
- Existing upstream-tracked manga sources are ports of [keiyoushi/extensions-source](https://github.com/keiyoushi/extensions-source);
  existing upstream-tracked novel sources are ports of the LNReader plugins. Mihon source ids are computed in
  `NativeSourceIDs`, so a backup lands on the right source.

## Docs

- [AGENTS.md](AGENTS.md) — the rules and assumptions condensed from the docs below, for anyone
  (or any agent) about to change code.
- [docs/V2_PROGRESS.md](docs/V2_PROGRESS.md) — status of everything, open issues, next steps.
  Start here.
- [docs/ADDING_A_SOURCE.md](docs/ADDING_A_SOURCE.md) — how to add a source.
- [docs/PERFORMANCE.md](docs/PERFORMANCE.md) — measured hot paths and the rules that came out
  of them.
- [docs/OFFLINE_LIBRARY.md](docs/OFFLINE_LIBRARY.md) — downloads, background work, backup
  format, `.tachibk` import.
- [docs/MANGA_SUPPORT_PLAN.md](docs/MANGA_SUPPORT_PLAN.md) — architecture decisions that still
  constrain the code.
- [docs/LIBRARY_QUERY_PLAN.md](docs/LIBRARY_QUERY_PLAN.md) — proposed library data-flow
  rewrite.
- [docs/UI_AUDIT.md](docs/UI_AUDIT.md) and [docs/TTS_REVAMP_PLAN.md](docs/TTS_REVAMP_PLAN.md)
  are historical records, kept on purpose.

## Contributing

Work on the experimental Blood branch. Commits explain *why* and carry one logical change each. Before handing off a change, run:

```sh
./scripts/typecheck.sh
./scripts/check.sh all
```

If a new `.swift` file is added, it has to be added to the app target in
`LNReader.xcodeproj` — the project lists files individually, and a missing entry fails
silently. `plutil -lint LNReader.xcodeproj/project.pbxproj` validates the file afterwards.

Bug reports are most useful with the device, the iOS version, the build number from More →
About, and what the source was.

## Related repositories

- `lnreader-backend` — the narration pipeline and account services.

## License

Original project work covered by the [license scope](LICENSE-SCOPE.md) is licensed under [MIT + NO CLAUDE (MITNC-1.0)](LICENSE), a source-available license. Existing third-party rights and notices are preserved.
