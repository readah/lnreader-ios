@main
enum SourceListingRequestChecks {
    static func main() {
        var request = SourceListingRequest()
        let popular = request.restart()
        precondition(request.query == nil && request.accepts(popular))

        // The field's draft may keep changing; only Submit changes the
        // committed listing used by paging and by the existing filter sheet.
        var draft = "Comet"
        let first = request.submit(draft)
        draft = "Comet Garden"
        precondition(request.query == "Comet" && !request.accepts(popular))
        let page = request.claimPage()!
        precondition(page == first && request.claimPage() == nil)

        // Change filters with the same query while an earlier page is in flight.
        let filtered = request.restart()
        precondition(request.query == "Comet" && !request.accepts(page) && request.accepts(filtered))
        let currentPage = request.claimPage()!
        request.finishPage(page)
        precondition(request.claimPage() == nil, "Old completion released the newer page")
        request.finishPage(currentPage)
        precondition(request.claimPage() == filtered)

        let second = request.submit(draft)
        let clear = request.submit(nil)
        precondition(!request.accepts(second) && request.accepts(clear) && request.query == nil)
        let repeatQuery = request.submit("Comet")
        precondition(request.accepts(repeatQuery) && !request.accepts(first))
        print("PASS source search: draft vs submitted, filtered pagination, clear, stale and duplicate completions")
    }
}
