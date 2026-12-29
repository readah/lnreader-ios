#if LNREADER_BLOOD
typealias SourceListingRequest<Item> = BloodSourceListingRequest<Item>
#else
// The displayed books belong to one submitted source query + filter revision.
// Starting, failing or clearing page one can never leave page two appendable
// to a different listing. The native input owns the draft independently.
struct SourceListingRequest<Item> {
    enum Phase: Equatable { case loading, ready, failed }
    struct Page: Equatable {
        fileprivate let revision: UInt
        fileprivate let attempt: UInt
        let number: Int
    }

    private(set) var query: String?
    private(set) var revision: UInt = 0
    private(set) var phase: Phase = .loading
    private(set) var entries: [Item] = []
    private(set) var error: String?
    private(set) var hasMore = false
    private var lastPage = 0
    private var attempt: UInt = 0
    private var pendingPage: Page?

    mutating func submit(_ value: String?) {
        query = value
        revision &+= 1
        phase = .loading
        entries = []
        error = nil
        lastPage = 0
        hasMore = false
        pendingPage = nil
    }

    mutating func firstPage(_ id: UInt, entries: [Item], hasMore: Bool) {
        guard id == revision, phase == .loading else { return }
        self.entries = entries
        self.hasMore = hasMore && !entries.isEmpty
        lastPage = 1
        phase = .ready
    }

    mutating func firstPageFailed(_ id: UInt, message: String?) {
        guard id == revision, phase == .loading else { return }
        error = message
        phase = .failed
    }

    mutating func claimPage() -> Page? {
        guard phase == .ready, hasMore, pendingPage == nil else { return nil }
        attempt &+= 1
        let page = Page(revision: revision, attempt: attempt, number: lastPage + 1)
        pendingPage = page
        return page
    }

    mutating func append(_ page: Page, entries: [Item], hasMore: Bool) {
        guard page == pendingPage else { return }
        self.entries.append(contentsOf: entries)
        self.hasMore = hasMore && !entries.isEmpty
        lastPage = page.number
        pendingPage = nil
    }

    mutating func finish(_ page: Page, failed: Bool) {
        guard page == pendingPage else { return }
        if failed { hasMore = false }
        pendingPage = nil
    }

    mutating func leavePage() { pendingPage = nil }
}
#endif
