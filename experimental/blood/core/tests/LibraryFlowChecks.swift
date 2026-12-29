// Links the actual Swift chapter session, presentation policies and generated C
// module. Uses deterministic in-memory metadata; never reads a person's store.
import Foundation

@main enum LibraryFlowChecks {
    struct Row: ChapterOrdered { let orderIndex: Int; let orderIdentity: String; let unread: Bool }
    struct Source: CatalogSource {
        let key = "local:checks"
        let name = "Library flow checks"
        let kind = ContentKind.novel
        let lang = "en"
        let input: [SourceChapter]
        func details(_ entry: SourceEntry) async throws -> SourceEntry { entry }
        func chapters(_ entry: SourceEntry) async throws -> [SourceChapter] { input }
    }

    static func main() async throws {
        checkGrid()
        try checkOrdering()
        checkFilters()
        checkSorting()
        checkResume()
        try await checkDirectory()
        print("PASS: adaptive grid, actual library filters, non-alphabetical orders, resume, source directory and contiguous feed")
    }

    private static func checkGrid() {
        for width: CGFloat in [320, 375, 390, 430] {
            precondition(LibraryGridColumns.resolved(count: 0, width: width) == 2)
        }
        for width: CGFloat in [375, 393, 430] {
            precondition(LibraryGridColumns.resolved(count: 0, width: width, shelf: true) == 3)
            precondition(LibraryGridColumns.resolved(count: 0, width: width) == 2)
        }
        precondition(LibraryGridColumns.resolved(count: 0, width: 320, shelf: true) == 2)
        for selected in LibraryGridColumns.range {
            precondition(LibraryGridColumns.resolved(count: selected, width: 393, shelf: true) == selected)
            precondition(LibraryGridColumns.resolved(count: selected, width: 393) == selected)
        }
        precondition(LibraryGridColumns.resolved(count: 0, width: 744) == 4)
        precondition(LibraryGridColumns.resolved(count: 0, width: 1024) == 5)
        precondition(LibraryGridColumns.resolved(count: 0, width: 10_000) == 8)
        precondition(LibraryGridColumns.resolved(count: 0, width: .nan) == 1)
        precondition(LibraryGridColumns.resolved(count: 3, width: 320) == 3)
    }

    private static func checkOrdering() throws {
        let rows = [
            SourceChapter(url: "b?team=2", name: "variant", chapterNumber: 2),
            SourceChapter(url: "b?team=1", name: "variant", chapterNumber: 2),
            SourceChapter(url: "", name: "invalid", chapterNumber: 1),
            SourceChapter(url: "é", name: "duplicate", chapterNumber: 1),
            SourceChapter(url: "e\u{301}", name: "original", chapterNumber: 1)
        ]
        // Direction-only import preserves all raw rows and their exact
        // duplicates, including empty URLs, for the owning merge policy.
        let oldest = SourceChapter.oldestFirst(rows)
        precondition(oldest.map(\.name) == rows.reversed().map(\.name))
        precondition(Array(oldest[0].url.utf8) == Array(rows[4].url.utf8) && oldest[2].url.isEmpty)
        let result = try BloodChapterDirectory.directory(rows)
        precondition(result.map(\.name) == ["original", "variant", "variant"])
        precondition(Array(result[0].url.utf8) == Array(rows[4].url.utf8))
        precondition(result.map(\.url).suffix(2) == ["b?team=1", "b?team=2"])
    }

    private static func checkFilters() {
        let rows = (0..<64).map { code in
            LibraryFilterFacts(unread: code & 2 != 0 ? 1 : 0,
                               total: (code & 2 != 0 ? 1 : 0) + (code & 8 != 0 ? 1 : 0),
                               downloaded: code & 1, newChapters: code & 4,
                               isCompleted: code & 16 != 0, isTracked: code & 32 != 0)
        }
        let states: [TriState] = [.off, .include, .exclude]
        for code in 0..<729 {
            let digits = [1, 3, 9, 27, 81, 243].map { states[(code / $0) % 3] }
            var filter = LibraryFilter()
            (filter.downloaded, filter.unread, filter.newChapters, filter.started, filter.completed, filter.tracked)
                = (digits[0], digits[1], digits[2], digits[3], digits[4], digits[5])
            let indices = Array(rows.indices)
            let actual = BloodLibraryPolicy.filter(indices, by: filter) { rows[$0] }
            precondition(actual == indices.filter { filter.matches(rows[$0]) })
        }
    }

    private static func checkSorting() {
        let since: (Double) -> Date = { Date(timeIntervalSinceReferenceDate: $0) }
        let names = ["Book 10", "Book 2", "Book 02", "Book 2", "Alpha", "Z", "Last"]
        let numbers = [0, 0, 2, 2, Int.max - 1, Int.max, 0]
        let dates: [Date?] = [nil, .distantPast, since(1.9), since(1.9), since(-4.1), since(-0.0), since(0)]
        let rows = names.indices.map { i in
            (item: i, facts: LibrarySortFacts(title: names[i], dateAdded: dates[i] ?? .distantPast,
                                             lastReadAt: dates[i], lastChecked: dates[i], total: numbers[i], unread: numbers[i],
                                             latestUpload: dates[i], latestFetch: dates[i]))
        }
        for order in SortOrder.allCases where order != .alphabetical {
            for direction in [SortDirection.ascending, .descending] {
                for emptyLast in [false, true] {
                    let sort = LibrarySort(order: order, direction: direction, emptyLast: emptyLast)
                    let expected = Array(names.indices).sorted { a, b in
                        if emptyLast && order.supportsEmptyLast {
                            let ae = rows[a].facts.isEmpty(for: order), be = rows[b].facts.isEmpty(for: order)
                            if ae != be { return be }
                        }
                        if order == .totalChapters || order == .unread {
                            if numbers[a] != numbers[b] {
                                return direction.isAscending ? numbers[a] < numbers[b] : numbers[a] > numbers[b]
                            }
                        } else {
                            let l = dates[a] ?? .distantPast, r = dates[b] ?? .distantPast
                            if l != r { return direction.isAscending ? l < r : l > r }
                        }
                        return names[a].localizedStandardCompare(names[b]) == .orderedAscending
                    }
                    precondition(BloodLibraryPolicy.sort(rows, by: sort) == expected)
                    precondition(LibrarySorter.sorted(rows, by: sort) == expected)
                }
            }
        }
    }

    private static func checkResume() {
        for mask in 0..<256 {
            let rows = (0..<8).map { Row(orderIndex: $0, orderIdentity: "path/\($0)", unread: mask & (1 << $0) != 0) }
            for last in -1..<10 {
                let lastPath = last == -1 ? nil : "path/\(last)"
                let saved = rows.first { $0.orderIdentity == lastPath && $0.unread }
                let after = rows.lastIndex { !$0.unread }.flatMap { rows[$0...].first(where: \.unread) }
                let expected = (saved ?? after ?? rows.first(where: \.unread) ?? rows.last)?.orderIdentity
                precondition(ChapterOrder.resume(oldestFirst: rows, lastOpenedPath: lastPath, isUnread: \.unread)?.orderIdentity == expected)
            }
        }
    }

    @MainActor private static func checkDirectory() async throws {
        let input = (0..<1_201).reversed().map { SourceChapter(url: "chapter/\($0)", name: "Chapter \($0)", chapterNumber: Double($0)) }
        let source = Source(input: input)
        let entry = SourceEntry(sourceKey: source.key, kind: .novel, url: "series", title: "Collection")
        let directory = ChapterDirectorySession(source: source, entry: entry)
        let first = try await directory.open(newestFirst: true, onDetails: { detail in precondition(detail == entry) }).page
        precondition(first.offset == 701 && first.end == 1_201 && first.chapters.count == 500)
        let earliest = try await directory.page(containing: 0)
        precondition(earliest.offset == 0 && earliest.end == 201)
        var feed = ChapterFeedSpan(page: first)
        precondition(!feed.include(earliest))
        let next = try await directory.page(containing: feed.nextPosition(ascending: false)!)
        precondition(feed.include(next) && feed.include(earliest) && feed.range == 0..<1_201)
        precondition(feed.nextPosition(ascending: false) == nil && feed.resizedForLocalTotal(1_202).range == 0..<1_202)
        let full = await directory.completeSnapshot()
        precondition(full?.first?.url == "chapter/0" && full?.last?.url == "chapter/1200")
    }
}
