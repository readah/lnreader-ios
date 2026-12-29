# Experimental native Blood app: ownership contract

This branch is isolated from the ordinary LNReader application. It uses Blood
0.0.26 and the pinned native UI/Metal toolkit. There is one retained product
root, not a SwiftUI navigation stack with custom list islands. The previous
interactive design review was a visual reference; the product does not load its
fixtures, HTML/CSS/JS, storage, titles, or fake categories.

## Boundaries

| Owner | Responsibilities |
| --- | --- |
| Blood product | Root routes and per-tab stacks, root dock and reselect, Library/categories/kind/search/filter/sort/display controls, Updates and History, catalog and global search UI/request intent, migration review/confirmation, entry metadata/chapter windows/selection, More/preferences/bookmarks/downloads, reader toolbar and chapter directory/settings, playback transport, retained layout, hit targets, focus/semantic labels, art demand and motion. Domain modules own typed UI state and transitions; reusable controls draw native Blood nodes. |
| Existing Blood domain core | Stable ordinal/window/dedup/sort/filter/navigation and reader/prefetch policies, archive inspection/merge, download/feed and source-catalog request policies already used by the services. |
| Swift service adapters | SwiftData queries and transactional writes against the existing store, native source networking/cookies, source-specific parsing, provider paging, library update/download/audio/tracking/cloud-sync workers, Keychain/security and file storage. They translate typed route/action/data events, resolve opaque source-scoped IDs, return authoritative data and errors, and perform work requested by Blood. They do not produce a SwiftUI shelf/catalog/navigation/menu tree on the normal product path. Existing native services are intentionally reused: replacing persistence, source parsing and networking with invented implementations would violate the data and source compatibility requirement. |
| UIKit / ObjC / WebKit | Actual Metal layer, display-link, touch, UIKit text-input/IME, native accessibility and system presentation, photos/files/camera/microphone/account/web authentication; the novel's WebKit document renderer and manga image/zoom/pager/scroll surface, AV/media playback. Apple controls are allowed for actual platform operations and reader engine integration, not as a second ordinary app shell. |

## Real runtime

1. `LNReaderApp` opens the same SwiftData model configuration and existing
   services. `ContentView` mounts `BloodAppSurface`; on mount the platform
   adapter supplies an initial route derived from the existing opening-tab and
   completed-onboarding preferences. Blood validates this once and initializes
   its route stacks. A platform reader may have smaller standalone Blood control
   surfaces attached to its native content canvas.
2. The host calls `lnr_product_data` with a bounded UTF-8 topic and typed JSON.
   Blood decodes only declared topics. A snapshot updates that domain, not the
   navigation stack. Catalog parts can arrive independently, and each domain
   guards pending request/selection identity before accepting asynchronous data.
3. The toolkit sends real touch/accessibility input to the scene. Blood reducers
   either change local screen state or append a typed `Command` for a service.
   The ObjC bridge drains bounded JSON commands outside the borrowed frame and
   defers callbacks until UIKit may safely present or Swift may update the store.
   It also drains bounded artwork demand/eviction events. Swift supplies real
   cached/loaded artwork only for live IDs.
4. Swift adapters validate stable handles against actual source and chapter
   identities before data writes or platform operations. User-provided labels
   and saved identifiers are not inferred from row positions or chapter numbers.
   On completion they publish data or an actionable error. Reader launch uses
   a Blood route with opaque book/chapter handles, and real Apple reader
   dismissal returns to that stack. A deep link explicitly closes the old
   reader route before opening the new title.
5. The root physically reserves dock/activity space. Domain lists realize a
   limited viewport, not one native UIView per chapter. Motion is restricted to
   control/route transitions; selection never animates all list rows. The
   platform forwards Reduce Motion, appearance, accessibility text size and
   actual keyboard edits, including committed composition.

## Invariants

- Preserve SwiftData schema, persisted source keys, paths, saved chapters and
  alternate scanlator identities; keep category strings/membership and their
  per-category settings. "All" remains the synthetic aggregate separate from
  any real user category with that name.
- A route or service action carries identity, not index. No chapter URL or book
  is fabricated to make an interface render. Existing sources, storage and
  source policy limits remain authoritative.
- The chapter directory retains bounded provider windows and exact ordinal
  navigation. A partial result never masquerades as a complete index or deletes
  local records. Distinct scanlations remain distinct.
- Confirmation lives before dangerous mutations. Cancel changes no persisted
  data; a pending operation retains the exact target. Preserve actual backup
  encryption, security scope, restore validation, tracking and media behavior.
- One app path and one branch. Retain platform-backed service/storage code and
  reusable non-presentation domain policy. Delete replaced ordinary SwiftUI
  views when their real call path is gone. A renderer failure must be explicit
  rather than silently mounting fake demo data.

## Validation boundary

Pinned compiler native/VM checks exercise actual Blood models, provider window
policy, rendered hit targets and command routes; a Linux C host smoke links both
namespaced runtimes and exchanges real product data. Swift 6.3 arm64 iOS frontend
syntax and the Xcode source graph are checked without the Apple SDK. Native
SwiftData/UIKit/WebKit/Metal linkage, security sheets, device safe areas,
VoiceOver, active keyboard editing and reader/media integration still require
an actual signed build on Apple Silicon and a real iPhone. No automated headless
result is represented as that device verification.

The normal app's branch, bundle identifier, release workflow, and source/store
format do not change. The prototype-only fixture project remains a separate
explicit QA entry point.

## Measured shipping source inventory

Counted from the exact previous experimental tree `ffd2312169b6` and this Xcode Sources phase; physical lines (including comments/blank lines), no tests or generated binaries in the Swift count. Blood product includes its pinned legacy geometry/ABI regression lane, but only the typed route/data ABI has a shipping UIKit caller.

| Code | Previous | Native route rewrite |
| --- | ---: | ---: |
| Xcode Swift runtime files | 227 | 200 |
| Xcode Swift runtime lines | 59,874 | 48,531 |
| Blood product non-test files | 4 | 13 |
| Blood product non-test lines | 599 | 5,340 |

The retained Swift lines primarily include native provider adapters, store and
backup implementations, platform reading/media engines and Apple APIs; this is
a **native Blood app interface and route ownership rewrite**, not a claim that
every provider/infrastructure algorithm has been translated. The old generic
Blood row/geometry command ABI remains in the headless compatibility tests;
the shipping Objective-C host no longer exposes the old projection mount.
Small native reader gesture/status controls and SDK operation presenters are
still used where tied to the actual Apple engine. The app's normal ordinary
Library, Updates, History, Browse, Entry, More, onboarding, directory,
reader settings and narration paths are Blood-rendered. Retain tested SDK
presentation recovery for reader accessibility; do not count it as a
second product shell.
