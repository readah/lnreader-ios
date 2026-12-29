# LNReader Blood on a physical iPhone

This is the **full LNReader application target** in the branch’s sole `Blood` build configuration. It is not the two-book fixture and not a claim that every existing iOS API has been reimplemented in Blood. The five original destinations, persisted library, real source registry, both readers, downloads and settings are in the app. Blood supplies product list/grid surfaces and core policies; SwiftUI/UIKit, SwiftData, the existing provider adapters, WebKit, networking, file access, audio and background execution still do the platform work.

## Install

On an Apple Silicon Mac with Xcode 26+, from this branch:

```sh
./scripts/install-blood.sh fast
```

Unlock and trust your iPhone and enable Developer Mode. The development team comes from the existing local signing configuration. `--device "device name"` selects one explicitly; `--no-launch` only installs it. The old `experimental/blood/ui/preview/install-fast.sh` path now calls this full installer. No simulator or CI is involved.

If not already supplied, the installer uses a cached, SHA-256-verified Blood **0.0.26** compiler and the exact **v0.0.26** source commit. It checks `$HOME/blood-v0.0.26` first. Override with `BLOOD=/absolute/path/to/blood` and `BLOOD_SOURCE=/absolute/checkout`. A full shallow tag clone suffices. The compiler rejects whitespace in a local mirror URL; use a whitespace-free checkout or symlink for `BLOOD_SOURCE`. Git reads verified objects for locked Blood dependencies **locally**. On a new Mac, downloading the compiler, initial source checkout, Xcode provisioning, or Xcode's two pinned Swift package dependencies may still need network access. Existing `.build/device/SourcePackages` is reused if available; `LNREADER_SOURCE_PACKAGES` overrides that path.

```sh
./scripts/install-blood.sh --ipa
```

This alternative writes `LNReaderBlood-unsigned.ipa` for re-signing in AltStore/SideStore. It does not connect to a device or sign the bundle.

## First launch and personal data

The home-screen app is **LNReader Blood**. It updates only the old preview (`org.readah.lnreader.bloodpreview`), not your ordinary LNReader installation. That means **an empty Library on first launch is correct**. The fixture books are gone: open **Browse**, choose a real source, search for a title, open it and add it to Library. Local content does not need a provider connection. To test with your existing library, explicitly export a backup from ordinary LNReader and restore a copy using the experimental app's existing backup screen. For an encrypted `.lnbk`, paste the **original recovery key** at restore: the separate app cannot access the ordinary reader’s keychain. Existing files in another app's sandbox are not magically shared. Keep your original app and backup.

For an on-device check, try a novel and manga, read one chapter, close/relaunch, verify the reading position, and download one chapter before taking it offline. Test a backup only in the separate experimental container. Its external links use `lnreader-blood://entry`; background task identifiers are also isolated. Cloud download is still explicit; the experimental build must not overwrite a cloud library using an unreviewed unconditional upload path.

## V3 design and an upgrade check

The green-ink Library, Updates, History, Browse and More screens operate on the
same records as before. The **All** tab is an aggregate, not a saved category.
The other tabs come from your own categories in their saved order, including
multi-category membership; the review prototype's sample titles, releases,
categories and storage are not used. The store schema, source keys, bundle ID,
data paths and reader preference keys have not been replaced.

Before and after updating the experimental app, check an existing title with a
custom category and per-category sort, a downloaded chapter, a bookmark and a
partially read chapter. Use both a novel and manga. Open the same title from
Library and its source catalog, select an alternate scanlator, and try swiping
back; the dock should return at the root and never cover the last row. Toggle
light/dark mode and a larger text size. More → Categories should show your own
labels and order after relaunch. The [More device checklist](../../../tests/V3MoreDeviceChecks.md)
covers offline reading, safe removal and restore with disposable data.

### Motion on a real iPhone

Switch Library → More → Browse in quick succession. The active dock rule should
travel to the new tab; the *buttons* stay put. Change a real Library category or
catalog listing: the selection moves and the shelf settles without resetting
navigation or animating every cover. Hold a cover, then drag to scroll: a
canceled press must not open the entry. Native sheet and back gestures remain
system-owned. With **Settings → Accessibility → Motion → Reduce Motion** on,
repeat those steps: no moving rule, zooming controls, or page-arrival effect;
selected/pressed states, focus, and navigation must still work.

## Build boundary

`prepare.sh` builds two distinct static libraries for `ios-arm64` using the checked-in manifests and creates Clang modules from their generated C headers. The UI archive has a namespaced runtime so its main-thread-owned surfaces never share a heap/handle table with the core. UIKit and the tagged Metal renderer are compiled for the same device target. Generated binaries live in the ignored `.build/blood-app`, not in Git. The old non-Blood build configurations and superseded Swift implementations have been removed from this branch. Native host code remains for real platform integrations and accessible failure paths. Direct device builds in Xcode run the same preparation step. The historical synthetic QA scene remains available only via the explicit `ui/preview/install-fixture.sh`; it is not on the product path.

The full SwiftUI integration, Metal rendering, signing and successful installation of **this** build require a real Mac/iPhone test. A headless Linux pass or a successful installation of the old fixture does not verify those.
