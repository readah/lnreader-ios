#if LNREADER_BLOOD
import LNReaderBlood

/// Swift retains the provider's unchanged entries. Only an accepted transition
/// may publish their payload; cancelled tasks cannot release a newer attempt.
struct BloodSourceListingRequest<Item> {
    enum Phase { case loading, ready, failed }

    struct Page: Equatable {
        fileprivate let revision: UInt64
        fileprivate let attempt: UInt64
        let number: Int
    }

    private enum Event: UInt8 {
        case submit, first, firstFailure, claim, append, appendFailure, cancel, leave, retry
    }

    private var cursor = lnreader_sources_CatalogCursor()
    private(set) var query: String?
    private(set) var entries = [Item]()
    private(set) var error: String?
    private(set) var appendError: String?

    var revision: UInt { UInt(cursor.revision) }
    var hasMore: Bool { cursor.more != 0 && cursor.phase == 1 }
    var isAppending: Bool { cursor.phase == 3 }
    var phase: Phase {
        switch cursor.phase {
        case 0: .loading
        case 2: .failed
        default: .ready
        }
    }

    private mutating func send(_ event: Event, revision: UInt64, attempt: UInt64 = 0,
                               more: Bool = false) -> Bool {
        // Rejected/stale events do not mutate Swift data. Copy the POD before
        // crossing the ABI, so a trapped call never partially changes the cursor.
        var next = cursor
        let accepted = BloodRuntime.withCore {
            let status = lnr_blood_catalog_step(&next, event.rawValue, revision, attempt, more ? 1 : 0)
            return blood_last_trap_code() == 0 && status == 0
        }
        if accepted { cursor = next }
        return accepted
    }

    mutating func submit(_ value: String?) {
        guard send(.submit, revision: cursor.revision) else { return }
        query = value
        entries.removeAll()
        error = nil
        appendError = nil
    }

    mutating func firstPage(_ id: UInt, entries: [Item], hasMore: Bool) {
        guard send(.first, revision: UInt64(id), more: hasMore && !entries.isEmpty) else { return }
        self.entries = entries
    }

    mutating func firstPageFailed(_ id: UInt, message: String?) {
        guard send(.firstFailure, revision: UInt64(id)) else { return }
        error = message
    }

    mutating func claimPage(retry: Bool = false) -> Page? {
        guard send(retry ? .retry : .claim, revision: cursor.revision) else { return nil }
        appendError = nil
        return Page(revision: cursor.revision, attempt: cursor.attempt, number: Int(cursor.last_page) + 1)
    }

    mutating func append(_ page: Page, entries: [Item], hasMore: Bool) {
        guard send(.append, revision: page.revision, attempt: page.attempt, more: hasMore && !entries.isEmpty)
        else { return }
        self.entries.append(contentsOf: entries)
    }

    mutating func finish(_ page: Page, failed: Bool, message: String? = nil) {
        guard send(failed ? .appendFailure : .cancel, revision: page.revision, attempt: page.attempt)
        else { return }
        if failed { appendError = message ?? "The source did not return this page." }
    }

    mutating func leavePage() {
        _ = send(.leave, revision: cursor.revision)
    }
}
#endif
