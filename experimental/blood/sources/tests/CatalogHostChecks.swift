import Foundation

@main enum CatalogHostChecks {
    static func main() {
        // Same IDs and URLs communicated by the real adapters and row views.
        let handles = BloodCatalogHandles()
        let manga = handles.id(for: "builtin:mangapill::/manga/42/test")
        let book = handles.id(for: "builtin:novgo::/test.html")
        precondition(book != manga && handles.key(for: book) == "builtin:novgo::/test.html")
        precondition(handles.id(for: "builtin:mangapill::/manga/42/test") == manga)
        precondition(handles.key(for: 0) == nil)
        precondition(BloodCatalogRoutes.path(.mangaPillSearch, page: 1) == "/search?q=&type=manga&status=&page=1")
        precondition(BloodCatalogRoutes.path(.mangaPillSearch, page: 2, query: "  岩 & tide?  ", type: "one-shot", status: "on hiatus")
                     == "/search?q=%E5%B2%A9%20%26%20tide%3F&type=one-shot&status=on%20hiatus&page=2")
        precondition(BloodCatalogRoutes.path(.novGoSearch, page: 1, query: "a+b&c") == "/search?keyword=a%2Bb%26c&page=1")
        precondition(BloodCatalogRoutes.path(.novGoLatest, page: 3) == "/latest-release-novel?page=3")
        precondition(BloodCatalogRoutes.path(.novGoSearch, page: 2, query: " ") == "/most-popular?page=2")
        precondition(BloodCatalogRoutes.path(.novGoSearch, page: 0) == nil)

        var listing = SourceListingRequest<String>()
        listing.submit("test")
        listing.firstPage(listing.revision, entries: ["first"], hasMore: true)
        let page = listing.claimPage()!
        precondition(listing.isAppending && listing.claimPage() == nil)
        listing.finish(page, failed: true, message: "Offline")
        precondition(listing.entries == ["first"] && listing.appendError == "Offline" && listing.claimPage() == nil)
        let retry = listing.claimPage(retry: true)!
        precondition(page.number == retry.number && page != retry && listing.appendError == nil)
        listing.append(page, entries: ["stale"], hasMore: true)
        precondition(listing.isAppending && listing.entries == ["first"])
        listing.append(retry, entries: ["second"], hasMore: false)
        precondition(!listing.isAppending && !listing.hasMore && listing.entries == ["first", "second"])
        print("PASS Blood native catalog: actual Swift page routes, identity map, status, stale rejection and explicit page retry")
    }
}
