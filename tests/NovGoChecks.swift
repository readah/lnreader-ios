// Synthetic public catalog and reader fixtures. Exercise the real source contract.
import Foundation

enum NovGoChecks {
    private actor Fixture {
        var requests: [String] = []
        let failPage: Bool
        init(failPage: Bool = false) { self.failPage = failPage }

        func fetch(_ url: URL) throws -> String {
            precondition(url.host == "novgo.net" && url.scheme == "https")
            requests.append(url.path)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            func value(_ key: String) -> String? { items.first { $0.name == key }?.value }
            switch url.path {
            case "/most-popular", "/latest-release-novel", "/search":
                if url.path == "/search" {
                    if value("keyword") == "No Such Title" { return "<p class='fwn-arch-empty'>No novels matched.</p>" }
                    precondition(value("keyword") == "A+B & C")
                }
                let second = value("page") == "2"
                let href = second ? "" : "<a rel='next' href='\(url.path)?page=2'>next</a>"
                return """
                   <div class='fwn-rank-list'><div class='li-row'>
                    <div class='pic'><img src='/cover.jpg'></div>
                    <h3 class='tit'><a href='/test-novel.html'>Test Title</a></h3>
                    <a href='/genre/Fantasy'>Fantasy</a>
                   </div><div class='li-row'><h3 class='tit'><a href='https://elsewhere.invalid/test.html'>Bad</a></h3></div></div>
                   \(href)
                   """
            case "/test-novel.html":
                return """
                  <div class='m-book1'><div class='pic'><img src='/full.jpg'></div>
                   <a href='/author/Writer'>Writer</a><a href='/genre/Fantasy'>Fantasy</a>
                   <a title='Completed' href='/completed-novel'>Completed</a></div>
                  <h1 class='tit'>Test Novel</h1><div id='novel-summary-inner'><p>Synthetic summary.</p></div>
                  <div id='latest-chapter'><a href='/test-novel/wrong.html'>Do not merge</a></div>
                  <div id='list-chapter' data-current-page='1' data-list-url='/ajax-chapter-list' data-novel-id='77'
                    data-page-size='2' data-total-page='2' data-total-chapters='3'>
                   <ul id='idData'><li><a class='con' href='/test-novel/chapter-a.html'><span class='chapter-text'>Prelude</span></a></li>
                   <li><a class='con' href='/test-novel/chapter-b.html'><span class='chapter-text'>First</span></a></li></ul>
                  </div>
                  """
            case "/ajax-chapter-list":
                precondition(value("novelId") == "77" && value("page") == "2" && value("pageSize") == "2")
                let last = failPage ? "/test-novel/chapter-a.html" : "/test-novel/bonus.html"
                return """
                  {"code":200,"page":2,"pageSize":2,"totalPage":2,"totalChapters":3,"html":"<li><a class='con' href='\(last)'><span class='chapter-text'>Bonus</span></a></li>"}
                  """
            case "/test-novel/chapter-a.html":
                return """
                  <div id='chapter-content' class='chapter-c'><p>Original synthetic prose.</p>
                  <p hidden>Hidden material.</p><script>bad_script()</script><img src='https://elsewhere.invalid/pixel.png'>
                  <p>Credit: Writer.</p></div><div class='comment'>Unrelated comments</div>
                  """
            case "/test-novel/chapter-b.html":
                return "<html><body><p>Sign in to read.</p></body></html>"
            default: throw SourceError.entryNotFound(url.path)
            }
        }
    }

    /// An actual 3,956-row shape with page two deliberately parked until
    /// the test observes the metadata. No timing assumptions about view speed.
    private actor LargeIndex {
        let total = 3_956
        let pageSize = 50
        var requests: [Int] = []
        var requestBooks: [Int] = []
        var detailRequests = 0
        var blocked = false
        var released = false
        var tailRevision = false

        func fetch(_ url: URL) async throws -> String {
            precondition(url.host == "novgo.net")
            let pages = (total + pageSize - 1) / pageSize
            let novelID = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "novelId" })?.value.flatMap(Int.init)
                ?? (url.path == "/other-novel.html" ? 78 : 77)
            let slug = novelID == 78 ? "other-novel" : "test-novel"
            func rows(_ page: Int) -> String {
                let start = (page - 1) * pageSize + 1
                let end = min(total, page * pageSize)
                return (start...end).map { number in
                    let suffix = tailRevision && number == total ? "-revised" : ""
                    return "<li><a class='con' href='/\(slug)/chapter-\(number)\(suffix).html'><span class='chapter-text'>Chapter \(number)</span></a></li>"
                }.joined()
            }
            if url.path == "/test-novel.html" || url.path == "/other-novel.html" {
                detailRequests += 1
                return """
                  <h1 class='tit'>Large Novel</h1>
                  <div class='m-book1'><div class='pic'><img src='/full.jpg'></div><a href='/author/Writer'>Writer</a></div>
                  <div id='novel-summary-inner'>Details available immediately.</div>
                  <div id='list-chapter' data-current-page='1' data-list-url='/ajax-chapter-list' data-novel-id='\(novelID)'
                    data-page-size='\(pageSize)' data-total-page='\(pages)' data-total-chapters='\(total)'>
                  <ul id='idData'>\(rows(1))</ul></div>
                  """
            }
            guard url.path == "/ajax-chapter-list",
                  let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first(where: { $0.name == "page" })?.value.flatMap(Int.init),
                  (2...pages).contains(page) else { throw SourceError.entryNotFound(url.path) }
            requests.append(page)
            requestBooks.append(novelID)
            if page == 2 {
                blocked = true
                while !released { try await Task.sleep(for: .milliseconds(10)) }
            }
            try Task.checkCancellation()
            return """
                {"code":200,"page":\(page),"pageSize":\(pageSize),"totalPage":\(pages),"totalChapters":\(total),"html":"\(rows(page))"}
                """
        }

        func waitForSecondPage() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while !blocked {
                guard ContinuousClock.now < deadline else { throw SourceError.parseFailed("Test pager never started") }
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        func unblock() { released = true }
        func reviseTail() { tailRevision = true }
    }

    @MainActor
    private final class Probe {
        var details: SourceEntry?
        var progress: [Int] = []
        var total: Int?
        var complete = false
    }

    private static func checkProgressiveLoad(_ entry: SourceEntry) async throws {
        let fixture = LargeIndex()
        let source: any CatalogSource = NovGoSource(fetch: { try await fixture.fetch($0) })
        let probe = await MainActor.run { Probe() }
        let load = Task {
            let result = try await source.fetchEntry(entry, onDetails: { probe.details = $0 },
                onChapterProgress: { loaded, total in
                    probe.progress.append(loaded)
                    probe.total = total
                })
            await MainActor.run { probe.complete = true }
            return result
        }
        try await fixture.waitForSecondPage()
        await MainActor.run {
            precondition(probe.details?.title == "Large Novel" && probe.details?.thumbnailURL == "https://novgo.net/full.jpg")
            precondition(probe.progress == [50] && probe.total == 3_956 && !probe.complete,
                         "Details and first-page progress must arrive while chapter fetch is blocked")
        }
        let firstDetailRequests = await fixture.detailRequests
        precondition(firstDetailRequests == 1, "Metadata and index must share one detail request")
        load.cancel()
        do { _ = try await load.value; preconditionFailure("Cancelled load published a complete TOC") }
        catch is CancellationError { }
        let cancelledPages = await fixture.requests
        precondition(cancelledPages == [2], "Cancellation must stop subsequent page requests")
        await fixture.unblock()
        await MainActor.run {
            probe.progress = []
        }
        let completed = try await source.fetchEntry(entry, onDetails: { probe.details = $0 },
            onChapterProgress: { loaded, total in
                probe.progress.append(loaded)
                probe.total = total
            })
        precondition(completed.chapters.count == 3_956 && completed.chapters.last?.chapterNumber == 3_956)
        await MainActor.run {
            precondition(probe.progress == Array(stride(from: 50, through: 3_950, by: 50)) + [3_956])
        }
        let retriedPages = await fixture.requests
        precondition(retriedPages == [2] + Array(2...80), "Retry must fetch full index, not cache cancelled data")
        let cached = try await source.chapters(entry)
        let afterCache = await fixture.requests
        precondition(cached == completed.chapters && afterCache == retriedPages)

        // Same total and identical first page do not imply the last rows are
        // unchanged. Both quick refresh and Refetch All must see revised URLs
        // instead of returning the short-lived completed cache.
        await fixture.reviseTail()
        let latest = try await ChapterDirectorySession(source: source, entry: entry)
            .open(newestFirst: true, onDetails: { _ in })
        let afterLatest = await fixture.requests
        precondition(latest.page.chapters.last?.url == "/test-novel/chapter-3956-revised.html")
        precondition(afterLatest == afterCache + [80], "Latest refresh should fetch just the latest native page")
        let refreshed = try await source.fetchEntry(entry, onDetails: { _ in }, onChapterProgress: { _, _ in })
        let afterRefresh = await fixture.requests
        precondition(refreshed.chapters.last?.url == "/test-novel/chapter-3956-revised.html")
        precondition(afterRefresh == afterLatest + Array(2...80), "Refetch All must enumerate fresh pages")
        print("PASS NovGo detail-first load, 3,956 chapters, progress, cancellation, cache, fresh latest and explicit full refetch")
    }

    private actor LegacySource: CatalogSource {
        nonisolated let key = "fixture"
        nonisolated let kind = ContentKind.novel
        nonisolated let name = "Legacy"
        nonisolated let lang = "English"
        let count: Int
        var fetches = 0
        init(count: Int) { self.count = count }
        func details(_ entry: SourceEntry) async throws -> SourceEntry { entry }
        func chapters(_ entry: SourceEntry) async throws -> [SourceChapter] {
            fetches += 1
            return (1...count).map { SourceChapter(url: "/legacy/\($0)", name: "Chapter \($0)", chapterNumber: Double($0)) }
        }
    }

    private struct ScanlatorDirectory: CatalogSource {
        let key = "groups"
        let kind = ContentKind.manga
        let name = "Group fixture"
        let lang = "English"
        func details(_ entry: SourceEntry) async throws -> SourceEntry { entry }
        func chapters(_ entry: SourceEntry) async throws -> [SourceChapter] {
            [
                SourceChapter(url: "/groups/one", name: "Chapter 1", chapterNumber: 1, scanlator: "Group A"),
                SourceChapter(url: "/groups/two", name: "Chapter 1", chapterNumber: 1, scanlator: "Group B"),
                SourceChapter(url: "/groups/one", name: "Repeated URL", chapterNumber: 1, scanlator: "Group C"),
                SourceChapter(url: "/groups/three", name: "Chapter 2", chapterNumber: 2, scanlator: "Group A"),
            ]
        }
    }

    private struct PagedScanlatorDirectory: PagedChapterSource {
        let key = "paged-groups"
        let kind = ContentKind.manga
        let name = "Paged group fixture"
        let lang = "English"
        let conflict: Bool
        func details(_ entry: SourceEntry) async throws -> SourceEntry { entry }
        func chapters(_ entry: SourceEntry) async throws -> [SourceChapter] {
            [
                SourceChapter(url: "/scan-a", name: "Chapter 25", chapterNumber: 25, scanlator: "Group A"),
                SourceChapter(url: conflict ? "/scan-a" : "/scan-b", name: "Chapter 25", chapterNumber: 25, scanlator: "Group B")
            ]
        }
        func openChapterDirectory(_ entry: SourceEntry, newestFirst: Bool,
                                  onDetails: @MainActor @Sendable (SourceEntry) -> Void)
            async throws -> (details: SourceEntry, page: SourceChapterPage) {
            await onDetails(entry)
            return (entry, try await chapterPage(entry, containing: newestFirst ? 1 : 0))
        }
        func chapterPage(_ entry: SourceEntry, containing position: Int) async throws -> SourceChapterPage {
            let rows = try await chapters(entry)
            return try SourceChapterPage(offset: position, total: rows.count, chapters: [rows[position]], revision: "groups")
        }
    }

    private static func checkFeedSpan() throws {
        let newest = try SourceChapterPage(offset: 3_950, total: 3_956, chapters: (3_951...3_956).map {
            SourceChapter(url: "/chapter/\($0)", name: "Chapter \($0)")
        })
        let before = try SourceChapterPage(offset: 3_900, total: 3_956, chapters: (3_901...3_950).map {
            SourceChapter(url: "/chapter/\($0)", name: "Chapter \($0)")
        })
        let disjoint = try SourceChapterPage(offset: 0, total: 3_956, chapters: [
            SourceChapter(url: "/chapter/1", name: "Chapter 1")
        ])
        var span = ChapterFeedSpan(page: newest)
        precondition(span.nextPosition(ascending: false) == 3_949 && span.previousPosition(ascending: false) == nil)
        precondition(!span.include(disjoint) && span.range == 3_950..<3_956)
        precondition(span.include(before) && span.range == 3_900..<3_956)
        precondition(span.nextPosition(ascending: false) == 3_899)
        let stale = try SourceChapterPage(offset: 3_899, total: 3_957, chapters: [
            SourceChapter(url: "/chapter/3900", name: "Chapter 3900")
        ])
        precondition(!span.include(stale) && span.range == 3_900..<3_956)

        var anchored = ChapterFeedSpan(range: 500..<1_000, total: 1_501)
        precondition(anchored.previousPosition(ascending: true) == 499)
        precondition(anchored.nextPosition(ascending: true) == 1_000)
        precondition(anchored.include(0..<500) && anchored.range == 0..<1_000)
        precondition(anchored.include(1_000..<1_500) && anchored.include(1_500..<1_501))
        precondition(anchored.range == 0..<1_501 && anchored.nextPosition(ascending: true) == nil)
        var local = ChapterFeedSpan(range: 501..<1_001, total: 1_001)
        precondition(local.include(1..<501) && local.include(0..<1))
        precondition(local.range == 0..<1_001 && local.nextPosition(ascending: false) == nil)
        // A newest-first list with 1,000 exposed rows must keep every old
        // displayed identity when an ordinary refresh appends new chapters.
        let exposed = ChapterFeedSpan(range: 1_000..<2_000, total: 2_000)
        let refreshed = exposed.resizedForLocalTotal(2_003)
        precondition(refreshed.range == 1_000..<2_003)
        precondition(refreshed.contains(1_200) && refreshed.contains(1_000))
        precondition(exposed.resizedForLocalTotal(2_000) == exposed)
        let middle = ChapterFeedSpan(range: 500..<1_500, total: 2_000)
        precondition(middle.resizedForLocalTotal(2_003).range == 500..<1_500)
        let oldest = ChapterFeedSpan(range: 0..<1_000, total: 2_000)
        precondition(oldest.resizedForLocalTotal(2_003).range == 0..<1_000)
        let shrunk = exposed.resizedForLocalTotal(700)
        precondition(shrunk.range == 0..<700)
        print("PASS contiguous feed newest/oldest, adjacent append/prepend, disjoint/stale rejection, local 500 batches")
    }

    private static func checkDirectoryPaging(_ entry: SourceEntry) async throws {
        let fixture = LargeIndex()
        await fixture.unblock()
        let source: any CatalogSource = NovGoSource(fetch: { try await fixture.fetch($0) })
        let firstSession = ChapterDirectorySession(source: source, entry: entry)
        let first = try await firstSession.open(newestFirst: false, onDetails: { _ in })
        precondition(first.page.offset == 0 && first.page.chapters.count == 50 && first.page.total == 3_956)
        let initialRequests = await fixture.requests
        precondition(initialRequests.isEmpty, "The initial oldest page must not request the rest of the index")

        // Newest goes directly to the last native page, not through pages 2–79.
        let latestSession = ChapterDirectorySession(source: source, entry: entry)
        let latest = try await latestSession.open(newestFirst: true, onDetails: { _ in })
        precondition(latest.page.offset == 3_950 && latest.page.chapters.count == 6)
        let latestRequests = await fixture.requests
        precondition(latestRequests == [80])
        let oldest = try await latestSession.page(containing: 0)
        precondition(oldest.offset == 0)
        async let boundaryA = latestSession.page(containing: 50)
        async let boundaryB = latestSession.page(containing: 70)
        let (next, same) = try await (boundaryA, boundaryB)
        precondition(next == same && next.offset == 50 && next.chapters.first?.chapterNumber == 51)
        let requests = await fixture.requests
        precondition(requests == [80, 2], "Overlapping requests should share the page")

        // Another title must not replace the index identity of the first session.
        let other = SourceEntry(sourceKey: source.key, kind: .novel, url: "/other-novel.html", title: "Other")
        let otherSession = ChapterDirectorySession(source: source, entry: other)
        _ = try await otherSession.open(newestFirst: false, onDetails: { _ in })
        let page3 = try await latestSession.page(containing: 100)
        let otherPage3 = try await otherSession.page(containing: 100)
        precondition(page3.chapters.first?.url == "/test-novel/chapter-101.html")
        precondition(otherPage3.chapters.first?.url == "/other-novel/chapter-101.html")
        let books = await fixture.requestBooks
        precondition(books == [77, 77, 77, 78])
        let incomplete = await latestSession.completeSnapshot()
        precondition(incomplete == nil, "A last page and disjoint windows are not a complete snapshot")

        // A failed next page retains the validated first page; it cannot turn
        // into a complete snapshot or create a false 'all chapters' boundary.
        let brokenFixture = Fixture(failPage: true)
        let broken = ChapterDirectorySession(source: NovGoSource(fetch: { try await brokenFixture.fetch($0) }), entry: entry)
        _ = try await broken.open(newestFirst: false, onDetails: { _ in })
        do { _ = try await broken.page(containing: 2); preconditionFailure("Overlapping index accepted") }
        catch SourceError.parseFailed { }
        let remaining = await broken.loadedPages()
        let brokenComplete = await broken.completeSnapshot()
        precondition(remaining.count == 1 && remaining[0].chapters.count == 2 && brokenComplete == nil)

        for count in [501, 1_001] {
            for newest in [false, true] {
                let legacy = LegacySource(count: count)
                let session = ChapterDirectorySession(source: legacy, entry: entry)
                let opened = try await session.open(newestFirst: newest, onDetails: { _ in })
                precondition(opened.page.chapters.count == 500 && opened.page.offset == (newest ? count - 500 : 0))
                let first = try await session.page(containing: 0)
                let last = try await session.page(containing: count - 1)
                precondition(first.contains(0) && last.contains(count - 1) && last.chapters.count <= 500)
                let full = await session.completeSnapshot()
                let fetches = await legacy.fetches
                precondition(full?.count == count && fetches == 1, "Legacy source should fetch exactly once")
            }
        }
        let groupSession = ChapterDirectorySession(source: ScanlatorDirectory(), entry: entry)
        let groups = try await groupSession.open(newestFirst: false, onDetails: { _ in })
        precondition(groups.page.chapters.map(\.url) == ["/groups/one", "/groups/two", "/groups/three"])
        precondition(groups.page.chapters.prefix(2).map(\.scanlator) == ["Group A", "Group B"])
        precondition(groups.page.chapters.prefix(2).map(\.name) == ["Chapter 1", "Chapter 1"])
        let nativeGroups = ChapterDirectorySession(source: PagedScanlatorDirectory(conflict: false), entry: entry)
        _ = try await nativeGroups.open(newestFirst: false, onDetails: { _ in })
        _ = try await nativeGroups.page(containing: 1)
        let nativeFull = await nativeGroups.completeSnapshot()
        precondition(nativeFull?.map(\.url) == ["/scan-a", "/scan-b"])
        precondition(nativeFull?.map(\.scanlator) == ["Group A", "Group B"])
        precondition(nativeFull?.map(\.chapterNumber) == [25, 25])

        let overlap = ChapterDirectorySession(source: PagedScanlatorDirectory(conflict: true), entry: entry)
        _ = try await overlap.open(newestFirst: false, onDetails: { _ in })
        do { _ = try await overlap.page(containing: 1); preconditionFailure("Duplicate URL at another ordinal accepted") }
        catch SourceError.parseFailed {}
        let overlapPages = await overlap.loadedPages()
        let overlapFull = await overlap.completeSnapshot()
        precondition(overlapPages.count == 1 && overlapPages[0].chapters.first?.scanlator == "Group A" && overlapFull == nil)

        let seeded = ChapterDirectorySession(source: ScanlatorDirectory(), entry: entry, details: entry,
                                             chapters: groups.page.chapters, newestFirst: false)
        let seedPage = try await seeded.page(containing: 1)
        precondition(seedPage.chapters == groups.page.chapters)
        print("PASS native direct page and latest jump, adjacent boundary, coalescing, A/B/A, failure retention, legacy 500-row caps and URL-only dedup")
    }

    static func run() async throws {
        try checkFeedSpan()
        let fixture = Fixture()
        let source: any NovelSource = NovGoSource(fetch: { try await fixture.fetch($0) })
        let popular = try await source.popular(page: 1, filters: .init())
        let latest = try await source.latest(page: 1, filters: .init())
        let search = try await source.search(query: "A+B & C", page: 1, filters: .init())
        let final = try await source.search(query: "A+B & C", page: 2, filters: .init())
        let empty = try await source.search(query: "No Such Title", page: 1, filters: .init())
        precondition(empty.entries.isEmpty && !empty.hasNextPage)
        precondition(popular.entries == latest.entries && popular.entries == search.entries && popular.entries.count == 1)
        precondition(popular.hasNextPage && search.hasNextPage && !final.hasNextPage)
        let entry = try await source.details(popular.entries[0])
        precondition(entry.title == "Test Novel" && entry.author == "Writer" && entry.status == .completed && entry.genres == ["Fantasy"])
        precondition(entry.thumbnailURL == "https://novgo.net/full.jpg" && entry.description?.contains("Synthetic summary.") == true)
        try await checkDirectoryPaging(entry)
        try await checkProgressiveLoad(entry)
        let chapters = try await source.chapters(entry)
        precondition(chapters.map(\.name) == ["Prelude", "First", "Bonus"] && chapters.map(\.chapterNumber) == [1, 2, 3])
        let cached = try await source.chapters(entry)
        precondition(cached == chapters)
        let requests = await fixture.requests
        precondition(requests.filter { $0 == "/ajax-chapter-list" }.count == 1)
        precondition(!requests.contains("/test-novel/chapter-a.html"))
        let persisted = SourceChapter(url: chapters[0].url, name: "Saved")
        let body = try await source.chapterHTML(persisted)
        precondition(body.contains("Original synthetic prose.") && body.contains("Credit: Writer.") && body.contains("https://novgo.net/test-novel/chapter-a.html"))
        precondition(!body.contains("bad_script") && !body.contains("Unrelated comments") && !body.contains("Hidden material") && !body.contains("elsewhere.invalid"))
        do { _ = try await source.chapterHTML(chapters[1]); preconditionFailure("Missing chapter accepted") }
        catch SourceError.emptyResponse { }
        let broken = Fixture(failPage: true)
        let brokenSource = NovGoSource(fetch: { try await broken.fetch($0) })
        do { _ = try await brokenSource.chapters(entry); preconditionFailure("Partial TOC accepted") }
        catch SourceError.parseFailed { }
        print("PASS NovGo catalog, search, complete paced index, cache, source attribution and safe chapter HTML")
    }
}
