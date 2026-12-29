@main
enum SourceListingRequestChecks {
    static func main() {
        // Both catalog segments use the provider's own page endpoint. A
        // committed query or filters take precedence; unsupported Latest does
        // not accidentally hit a dead route, even after a source swap.
        for selection in CatalogListing.allCases {
            for supportsLatest in [true, false] {
                for directFilters in [true, false] {
                    for modified in [true, false] {
                        let route = selection.route(query: nil, modifiedFilters: modified,
                                                    filtersApplyToPopular: directFilters, supportsLatest: supportsLatest)
                        let expected: CatalogListing.Route = modified ? (directFilters ? .filteredPopular : .search(""))
                            : (selection == .latest && supportsLatest ? .latest : .popular)
                        precondition(route == expected)
                        precondition(selection.route(query: "Comet", modifiedFilters: modified,
                                                     filtersApplyToPopular: directFilters, supportsLatest: supportsLatest) == .search("Comet"))
                    }
                }
            }
        }

        var listing = SourceListingRequest<String>()
        precondition(listing.phase == .loading && listing.claimPage() == nil)
        listing.firstPage(listing.revision, entries: ["Popular"], hasMore: true)

        // A -> B fails -> Retry -> Clear, including a late first and second
        // page from A. No unrelated book or page-two request can leak through.
        var draft = "Comet"
        listing.submit(draft)
        let a = listing.revision
        listing.firstPage(a, entries: ["A1"], hasMore: true)
        let slowA = listing.claimPage()!
        precondition(slowA.number == 2 && listing.claimPage() == nil)
        draft = "Garden"
        precondition(listing.query == "Comet" && listing.entries == ["A1"])
        listing.submit(draft)
        let b = listing.revision
        precondition(listing.entries.isEmpty && !listing.hasMore && listing.claimPage() == nil)
        listing.firstPageFailed(b, message: "Offline")
        listing.firstPage(a, entries: ["stale A1"], hasMore: true)
        listing.append(slowA, entries: ["stale A2"], hasMore: true)
        precondition(listing.phase == .failed && listing.error == "Offline")
        precondition(listing.entries.isEmpty && !listing.hasMore && listing.claimPage() == nil)

        listing.submit(listing.query)
        let retry = listing.revision
        listing.firstPageFailed(b, message: "old error")
        listing.firstPage(retry, entries: ["B1"], hasMore: true)
        precondition(listing.phase == .ready && listing.query == "Garden" && listing.error == nil)
        let oldB = listing.claimPage()!
        listing.leavePage()
        let newB = listing.claimPage()!
        precondition(oldB.number == newB.number)
        listing.finish(oldB, failed: true)
        precondition(listing.claimPage() == nil, "A cancelled page cannot release a newer attempt")
        listing.append(newB, entries: ["B2"], hasMore: false)
        precondition(listing.entries == ["B1","B2"] && listing.claimPage() == nil)

        // Leaving a completed page must not discard displayed books or trigger
        // a reload. Explicit filter changes restart the same committed query.
        listing.leavePage()
        precondition(listing.entries == ["B1","B2"] && listing.phase == .ready)
        listing.submit(listing.query)
        let filtered = listing.revision
        precondition(listing.query == "Garden" && listing.entries.isEmpty)
        listing.submit(nil)
        listing.firstPage(filtered, entries: ["late filter"], hasMore: true)
        precondition(listing.query == nil && listing.entries.isEmpty && listing.claimPage() == nil)
        listing.firstPage(listing.revision, entries: ["Popular again"], hasMore: false)
        precondition(listing.entries == ["Popular again"] && listing.phase == .ready)
        print("PASS source search: A → B error → Retry → Clear, stale pages, offscreen retry, filter/draft isolation")
    }
}
