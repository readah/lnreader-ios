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
        var detailRequests = 0
        var blocked = false
        var released = false

        func fetch(_ url: URL) async throws -> String {
            precondition(url.host == "novgo.net")
            let pages = (total + pageSize - 1) / pageSize
            func rows(_ page: Int) -> String {
                let start = (page - 1) * pageSize + 1
                let end = min(total, page * pageSize)
                return (start...end).map {
                    "<li><a class='con' href='/test-novel/chapter-\($0).html'><span class='chapter-text'>Chapter \($0)</span></a></li>"
                }.joined()
            }
            if url.path == "/test-novel.html" {
                detailRequests += 1
                return """
                  <h1 class='tit'>Large Novel</h1>
                  <div class='m-book1'><div class='pic'><img src='/full.jpg'></div><a href='/author/Writer'>Writer</a></div>
                  <div id='novel-summary-inner'>Details available immediately.</div>
                  <div id='list-chapter' data-current-page='1' data-list-url='/ajax-chapter-list' data-novel-id='77'
                    data-page-size='\(pageSize)' data-total-page='\(pages)' data-total-chapters='\(total)'>
                  <ul id='idData'>\(rows(1))</ul></div>
                  """
            }
            guard url.path == "/ajax-chapter-list",
                  let page = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                    .first(where: { $0.name == "page" })?.value.flatMap(Int.init),
                  (2...pages).contains(page) else { throw SourceError.entryNotFound(url.path) }
            requests.append(page)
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
        let beforeCache = await fixture.requests
        let cached = try await source.fetchEntry(entry, onDetails: { _ in },
                                                onChapterProgress: { _, _ in })
        let afterCache = await fixture.requests
        precondition(cached.chapters == completed.chapters && beforeCache == afterCache)
        print("PASS NovGo detail-first load, 3,956 chapters, progress, cancellation, retry and complete cache")
    }

    static func run() async throws {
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
