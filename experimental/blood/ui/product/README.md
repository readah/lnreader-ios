# Native Blood product

The experimental app mounts a single retained Blood app scene. Its domain modules
own ordinary route state, drawing, controls and navigation; SwiftData and Apple
platform/service adapters remain authoritative for existing saved records, network,
documents and native reader content. See [Architecture](ARCHITECTURE.md) for
the ownership contract, compatibility boundary and validation limits.

Build from the parent UI workspace using the pinned Blood compiler:
`blood build lnreader.productui --emit staticlib --target ios-arm64 --rt-prefix lnr_product_ui`.
The separate runtime prefix prevents collision with the common domain ABI. The Apple host
links the official Blood v0.0.26 Metal renderer and the thin `apple/BloodProductSurface.m`
adapter; do not also link the fixture UIKit adapter. The renderer's MIT notice is included
in `apple/LICENSE-Blood`. The product model never opens a database or accesses a source.

Native headless checks: `blood --frozen test --offline product/` from this UI workspace.

The device screenshot revealed that the previous 78-point invisible-glass-sized overlay
could cover the last title in a UIKit-hosted catalog. The root now physically reserves the
bottom panel as a layout sibling, not a transparent inset or overlay. The Blood tab row
is a flat, edge-to-edge 62-point panel (at least 74 at accessibility sizes), with a
vermilion selection accent, centered symbols and labels, and a 34×2-point
selection rule at the upper edge instead of a floating pill. A subtle boundary separates it from content;
the solid surface continues through the home-indicator safe area. Native VoiceOver and large-text access use the toolkit’s semantic tree translated
by the host. Reader accessibility-specific recovery is separate. The Blood palette mirrors
AppTheme's semantic canvas, panel, border, text, muted foreground and selection accent
in light and dark appearances.

The grid uses a single measured row pitch for rendering and viewport realization.
At a 393-point phone viewport, two clipped 5:7 covers occupy 171×239.4 points each,
with 20-point side margins, 11-point intercolumn gaps and 17-point row gaps. Tall and wide decoded images fill the
entire cover and crop centered; the source directory fits actual logos into 46- or
34-point squares. Saved catalog badges use the source-scoped library identity. Shelf
badges and optional progress are supplied by the existing library count and preference
projection; missing data is not rendered as "caught up." The badges and progress
paint over the cover without becoming tap targets. The fixed two-line
title lane is removed entirely for cover-only projections. Grid options sit over the
cover as independent 44-point targets. Regression tests measure the real Blood scene,
including centered bitmap bounds, exact title/gap pitch, tab controls at narrow and large
phone widths, and the fully reachable last row above the reserved navigation viewport.
The `host_smoke.c` test links the actual common domain static archive and the actual
prefixed UI shared library on Linux with their generated headers (the Linux desktop toolkit
has platform linker flags and cannot be embedded in a static archive). This verifies
separate runtime initialization, accepted/rejected real host projections and first-frame
cover demand. It does not replace actual iPhoneOS SDK linkage, Metal rendering, VoiceOver,
touch inertia, Dynamic Type and long-title/device regression testing.
