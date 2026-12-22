// Request identity for one source catalogue. Draft text belongs only to the
// native search field. Filters, retries and later pages use the submitted query.
struct SourceListingRequest {
    private(set) var query: String?
    private(set) var revision: UInt = 0
    private var paging: UInt?

    mutating func submit(_ value: String?) -> UInt {
        query = value
        return restart()
    }

    mutating func restart() -> UInt {
        revision &+= 1
        paging = nil
        return revision
    }

    func accepts(_ request: UInt) -> Bool { request == revision }

    /// A footer that disappears and reappears while its request is running
    /// must not claim another page. A previous query cannot release this one.
    mutating func claimPage() -> UInt? {
        guard paging == nil else { return nil }
        paging = revision
        return revision
    }

    mutating func finishPage(_ request: UInt) {
        if paging == request { paging = nil }
    }
}
