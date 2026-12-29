# LNReader in Blood: experimental port

The [physical iPhone app](app/README.md) combines these Blood packages with LNReader's real production services in an isolated Xcode build configuration. From the repository root, run `./scripts/install-blood.sh fast`. No fixture data or simulator is involved. This branch builds only the isolated Blood app; the ordinary Swift product remains on main. The product deliberately retains native Apple framework integrations and accessible UI fallbacks.

## Run locally

Use the [official Blood v0.0.26 release](https://github.com/anomalyco/blood/releases/tag/v0.0.26), Clang 16+ and a C11 compiler on macOS or Linux. With `blood` and `clang` on PATH:

```sh
./experimental/blood/verify.sh
```

If needed, set `BLOOD` to the compiler executable and `BLOOD_CC` to clang. This checks the common package, lints it, executes the fixtures on both the VM and native backends, emits a static library plus C header, and exercises that real ABI through a C host. Builds and fixtures stay in a temporary directory; the common package has no network, database, or filesystem capabilities.

## What runs

| Domain | Blood owns | Still at a platform boundary |
|---|---|---|
| [Chapters and navigation](core/README.md) | Stable source/title/chapter keys, oldest-first normalization, scanlator-preserving deduplication, bounded feed windows, resume and verified refresh decisions | Source fetches, UI event delivery, atomic database writes |
| [Sources](sources/README.md) | MangaPill and NovGo catalog requests/metadata mapping and Omega/HeanCMS JSON decoding | HTTP, HTML extraction, chapter contents, media and most provider adapters |
| [Library backups](persistence/README.md) | Strict plaintext v2 archive decoding/encoding, inspection, and a non-destructive restore plan | SwiftData, backup envelopes, Apple property lists and committing a restore |
| [Downloads and sync](jobs/README.md) | Queue state/recovery and refresh planning; conditional upload policy remains a testable contract | Networking, file installation, background execution, download-only cloud restore |
| [Product UI](ui/product/) | Projected real library, catalog and navigation surfaces | Native screen flows, SwiftData, real cover loaders, platform readers and advanced controls |

The common [lifecycle fixture](integration/library_lifecycle_tests.blood) exercises a catalog match, scanlator variants, chapter ordering, offline/online queue transitions, relaunch, and the saved reading position together. [PORTING.md](PORTING.md) documents the Apple toolchain floor, ABI rules, and separate Apple-only verification gates. Runtime or compiler success on Linux is not a device test.
