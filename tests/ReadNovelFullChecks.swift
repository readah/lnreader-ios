import Foundation

enum ReadNovelFullChecks {
    static func run() async throws {
        let row = """
            <div class="row"><img class="cover" src="//img.readnovelfull.com/test.jpg">
            <h3 class="novel-title"><a href="/story.html">Story</a></h3><span class="author">Author</span></div>
            """
        let catalog = """
            <div id="list-page"><div class="col-novel-main"><div class="list-novel">\(row)\(row)
            <div class="row"><h3 class="novel-title"><a href="https://example.org/out.html">Outside</a></h3></div>
            </div></div><div class="col-sidebar">\(row)</div>
            """
        let next = "<ul class='pagination'><li class='next'><a href='?page=2'>Next</a></li></ul>"
        let first = "<ul class='list-chapter'><li><a href='/story/preface.html'>Preface</a></li></ul>"
        let rest = "<ul class='list-chapter'><li><a href='/story/chapter-1.html'>A New Start</a></li><li><a href='/story/chapter-2.html'>Chapter 2</a></li></ul>"
        let book = """
            <h3 class="title" itemprop="name">Story</h3><div class="book"><img src="/cover.jpg"></div>
            <ul class="info-meta"><li><h3>Author:</h3><a href="/authors/author">Author</a></li>
            <li><h3>Genre:</h3><a>Fantasy</a>, <a>Adventure</a></li>
            <li><h3>Status:</h3>Completed</li><li><h3>Source:</h3>Creator Site</li></ul>
            <div class="desc-text">Original fixture</div><div id="rating" data-novel-id="123"></div>
            <a id="tab-chapters-title"><span class="badge">3</span></a>
            <div id="chapter-archive">\(first)<div class="loading"></div></div>
            """
        let fixture: any NovelSource = ReadNovelFullSource { path, headers in
            switch path {
            case "/novel-list/most-popular-novel?page=1": return catalog + "</div>" + next
            case "/novel-list/most-popular-novel?page=2": return catalog + "</div>"
            case "/novel-list/latest-release-novel?page=1": return catalog + "</div>" + next
            case "/novel-list/search?keyword=A%26B%2BC&page=1": return catalog + "</div>"
            case "/story.html": return book
            case "/ajax/chapter-archive?novelId=123":
                precondition(headers["Referer"] == "https://readnovelfull.com/story.html")
                return first + rest + rest
            case "/story/preface.html":
                return "<div id='chr-content'><p onclick='bad()'>Original <em>fixture</em>.</p><script>bad()</script><div class='ads'>Advertisement</div></div>"
            case "/story/chapter-1.html":
                return "<div id='chr-content'><div class='paywall'>Restricted</div></div>"
            default: throw SourceError.entryNotFound(path)
            }
        }
        let page = try await fixture.popular(page: 1, filters: FilterState())
        precondition(page.entries.count == 1 && page.hasNextPage)
        let last = try await fixture.popular(page: 2, filters: FilterState())
        precondition(!last.hasNextPage)
        let recent = try await fixture.latest(page: 1, filters: FilterState())
        precondition(recent.hasNextPage)
        let search = try await fixture.search(query: "A&B+C", page: 1, filters: FilterState())
        precondition(search.entries[0].url == "/story.html")
        let entry = try await fixture.details(search.entries[0])
        precondition(entry.author == "Author" && entry.genres == ["Fantasy", "Adventure"] && entry.status == .completed)
        precondition(entry.description?.contains("Creator Site") == true && entry.description?.contains("https://readnovelfull.com/story.html") == true)
        precondition(fixture.webURL(entry.url)?.host == "readnovelfull.com")
        precondition(fixture.webURL("https://example.org/story.html") == nil)
        let chapters = try await fixture.chapters(entry)
        precondition(chapters.map(\.chapterNumber) == [1, 2, 3] && chapters.map(\.name) == ["Preface", "A New Start", "Chapter 2"])
        let html = try await fixture.chapterHTML(chapters[0])
        precondition(html.contains("<em>fixture</em>") && html.contains("https://readnovelfull.com/story/preface.html"))
        precondition(!html.contains("bad()") && !html.contains("Advertisement"))
        do {
            _ = try await fixture.chapterHTML(chapters[1])
            preconditionFailure("Do not render restricted chapters")
        } catch SourceError.emptyResponse {}
        print("PASS ReadNovelFull fixtures")
    }
}
