# Product UI surfaces

The experimental app embeds these Blood-driven retained surfaces into the existing, real
LNReader shell. SwiftData and production source/cover services remain authoritative; the
Swift host supplies display projections and maps stable nonzero row IDs back to current
native entries. Blood draws/scrolls the Library and catalog rows/cards, controls selected
tabs, emits named options, visible-cover demand/eviction and near-end events. The existing
native navigation stack, reader, downloads, settings, data management and platform services
remain in use, not simulated. The SwiftUI fallback is deliberately visible if the Metal
surface cannot initialize or a projection cannot be accepted.

Build from the parent UI workspace using the pinned Blood compiler:
`blood build lnreader.productui --emit staticlib --target ios-arm64 --rt-prefix lnr_product_ui`.
The separate runtime prefix prevents collision with the common domain ABI. The Apple host
links the official Blood v0.0.26 Metal renderer and the thin `apple/BloodProductSurface.m`
adapter; do not also link the fixture UIKit adapter. The renderer's MIT notice is included
in `apple/LICENSE-Blood`. The product model never opens a database or accesses a source.

Native headless checks: `blood --frozen test --offline product/` from this UI workspace.
The `host_smoke.c` test links the actual common domain static archive and the actual
prefixed UI shared library on Linux with their generated headers (the Linux desktop toolkit
has platform linker flags and cannot be embedded in a static archive). This verifies
separate runtime initialization, accepted/rejected real host projections and first-frame
cover demand. It does not replace actual iPhoneOS SDK linkage, Metal rendering, VoiceOver,
touch inertia, Dynamic Type and long-title/device regression testing.
