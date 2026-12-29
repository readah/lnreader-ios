# Source catalog port

Pure Blood 0.0.26 code for the experimental LNReader package. It is not a
network client and it is **not enabled** in the shipping Swift app. No provider,
chapter, cover image or remote service is accessed during these tests.

| Source | Implemented in Blood | Host boundary |
| --- | --- | --- |
| MangaPill | Popular/search routes, typed filters, validated cards, stable identity, genre/status metadata, next-page detection, one-page latest shelf, detail merge and fallback cover | Host fetches the public website and supplies HTML fields. |
| NovGo | Popular/latest/search routes, explicit empty vs failed list, card normalization and deduplication, scope-checked next links, details available independently of chapter fetching | Host supplies parsed HTML fields. No chapter pager or chapter body is ported here. |
| Omega Scans / HeanCMS | Direct, typed decoding of catalog-page and single-series JSON; exact `/series/<slug>#<numeric-id>` identity, credits, status, sorted genres and comic format, cover resolution, pagination checks | Host supplies already-available metadata and a trusted cover origin. No new API client, auth, or chapter requests. Embedded description HTML is typed as a fragment, not safe-to-display text. |

The shared `lnreader.core.EntryKey` is the original source key and its
*source-specific* path, not a slug or title. MangaPill intentionally removes
search/query fragments from public card links. HeanCMS's numeric ID fragment
is part of the **stored** path and must never be stripped. Source order is
retained; two different manga paths with the same title remain separate.

## HTML boundary

The production Swift sources already use SwiftSoup. This port deliberately
does not grow a partial HTML parser. The following is the input contract for
wiring the Apple host, not a claim that the bridge is already in the app:

- **MangaPill search:** require `form[action=/search]`; pass cards from
  `a.relative.block[href^=/manga/]` with their parent title
  (`a[href^=/manga/] div.font-black`), absolute `img[data-src]`, first badge
  group (format/status), remaining genre badges, and public search hrefs.
  **Latest:** pass entry anchors with titles and nearby covers; the public
  recent-chapter shelf has no next page. **Details:** title/summary and labeled
  Type/Status/Year, the cover and genre links.
- **NovGo:** distinguish `.fwn-rank-list .li-row`, explicit
  `.fwn-arch-empty`, and a missing container. Pass `h3.tit a`
  href/title, `.pic img` src, genre labels and `a[rel=next]` href. Details
  use `h1.tit`, `.m-book1`, its author/genre/cover/status fields and
  `#novel-summary-inner`. A broken listing is a recoverable error, not a
  successful empty catalog. Detail metadata requires no chapter-page results.

The HeanCMS reader preserves ordinary catalog metadata but does not yet
compose Swift's optional ratings, release schedule/year and alternate-name
description footer; the existing host must convert HTML fragments to text.
This is not a complete replacement for the production source registry,
downloaders, protected adapters or HTML/network host integration.

## Verification

From `experimental/blood` in the common package (including `core/chapters.blood`):

```sh
blood check --offline
blood test --offline --engine vm sources/sources_tests.blood
blood test --offline --engine native sources/sources_tests.blood  # Clang 16+
```

Tests exercise the same public Blood functions the host will call. Fixtures
are self-authored neutral titles, metadata JSON and typed DOM fields. They use no
credentials or network, pin no live-site assumptions, and do not establish
that today's sites, Apple host, or iOS ABI have been tested.
