// Offline regressions for the native source-drift reconciliation.
// Run via scripts/try-native.sh CHECK_FIXTURES=... (see script header).
import Foundation
import SwiftSoup

@main
struct NativeSourceDriftChecks {
    static func main() async throws {
        try await NovGoChecks.run()
        try await checkAllMangaCatalog()

        try await checkMangaKatana()

        // A season marker anywhere in the list numbers every valid chapter.
        precondition(WeebCentralSource.chapterNumbers(["Chapter 2", "Season 2 Chapter 1", "Chapter 99"]) == [3, 2, 1])
        precondition(WeebCentralSource.chapterNumbers(["Chapter 10", "Extras 2"]) == [-1, -1])
        precondition(WeebCentralSource.chapterNumbers(["S2 Chapter 1"]) == [1])

        let phoenix = NovelFireEngine(sourceKey: "test", baseURL: "https://example.invalid", defaultSort: "rank-top", advancedSearchV2: true)
        let fire = NovelFireEngine(sourceKey: "test", baseURL: "https://example.invalid", defaultSort: "date")
        var state = FilterState(values: [
            "language": .option("2"), "chapters": .option("50,100"),
            "tags": .options(["12", "4"]), "content_rating": .option("1"),
            "latest_release_date": .option("2"),
        ])
        let query = try await phoenix.browseQuery(page: 2, latest: false, filters: state)
        func values(_ key: String, in query: [(String, String)]) -> [String] {
            query.filter { $0.0 == key }.map { $0.1 }
        }
        precondition(values("country_id", in: query) == ["2"])
        precondition(values("country_id[]", in: query).isEmpty)
        precondition(values("chapter_min", in: query) == ["50"])
        precondition(values("chapter_max", in: query) == ["100"])
        precondition(values("totalchapter", in: query).isEmpty)
        precondition(Set(values("tags[]", in: query)) == ["12", "4"])
        precondition(values("content_rating", in: query) == ["1"])
        precondition(values("latest_release_date", in: query) == ["2"])
        state["language"] = .options(["1", "3"])
        let previous = try await fire.browseQuery(page: 1, latest: true, filters: state)
        precondition(values("country_id[]", in: previous) == ["1", "3"])
        precondition(values("totalchapter", in: previous) == ["50,100"])
        precondition(values("chapter_min", in: previous).isEmpty)
        precondition(values("content_rating", in: previous).isEmpty)
        let empty = try await phoenix.browseQuery(page: 1, latest: false, filters: FilterState())
        precondition(values("country_id", in: empty).isEmpty)
        precondition(values("chapter_min", in: empty).isEmpty)

        let valid = try SwiftSoup.parse("<div class='novel-item'><span><i class='icon-book-open'></i> 75 Chapters</span></div>")
        try NovelFireEngine.validateChapterFilter(valid, range: "50,100")
        let ignored = try SwiftSoup.parse(String(repeating: "<div class='novel-item'><span><i class='icon-book-open'></i> 1,234 Chapters</span></div>", count: 3))
        do {
            try NovelFireEngine.validateChapterFilter(ignored, range: "50,100")
            preconditionFailure("A silently ignored chapter filter must be reported")
        } catch SourceError.parseFailed { }

        // Independently-generated synthetic HMAC and AES-GCM/raw-DEFLATE fixtures;
        // no live credentials, network, or WebKit are needed for the codecs.
        let keys = try MangaFireVrf.Keys(prefix: "test", sign: "0102030405060708090a0b0c0d0e0f10", data: "00112233445566778899aabbccddeeff")
        let target = MangaFireVrf.target(path: "/api/v2/titles", params: [
            ("keyword", "A+B & C"), ("genres_in[]", "7")
        ])
        precondition(target == "/api/v2/titles?keyword=A%2BB%20%26%20C&genres_in%5B%5D=7")
        precondition(MangaFireVrf.signature(target: target, keys: keys, epochSeconds: 1_800_000_000) == "test.1satc.gFNmtlWF8-ZrJb5b")
        let fixture = Data(base64Encoded: "AAECAwQFBgcICQoLgIN9jYLe29IVln9VXNzzv0cr2ZglmyehRhffPD05rWJ8AoDBe2s8ZAD+yj94hOfydNP3SihO29t5IeJDjk5IBRhcnGtthEGoXd6Dk1W4pQ==")!
        let decoded = try MangaFireVrf.decodeEncrypted(fixture, keys: keys)
        precondition(String(data: decoded, encoding: .utf8) == #"{"data":[{"id":"a1","title":"Fixture"}],"meta":{"has_more":false}}"#)
        var corrupt = fixture
        corrupt[corrupt.endIndex - 1] ^= 1
        do {
            _ = try MangaFireVrf.decodeEncrypted(corrupt, keys: keys)
            preconditionFailure("A corrupt GCM tag must be rejected")
        } catch { }

        try await checkMangaPill()
        try await ReadNovelFullChecks.run()
        print("PASS native-source-drift fixtures")
    }

    static func checkAllMangaCatalog() async throws {
        precondition(AllMangaSource.searchText("  King's  “A” & B’s  ") == "King “A” B")
        precondition(AllMangaSource.searchText(" ' & \" ") == "")
        let source = AllMangaSource()
        let filters = try await source.filters()
        guard let sort = filters.first(where: { $0.id == "sort" }),
              case let .select(_, _, options, defaultOption) = sort else {
            preconditionFailure("AllManga must expose its catalog sort picker")
        }
        precondition(defaultOption == "")
        precondition(options == [
            FilterOption(id: "", name: "Update"),
            FilterOption(id: "Popular", name: "Popular"),
            FilterOption(id: "Top", name: "Top"),
            FilterOption(id: "Release_Year", name: "Release Year"),
            FilterOption(id: "Name_ASC", name: "Name Ascending"),
            FilterOption(id: "Name_DESC", name: "Name Descending"),
        ])

        let details = source.details(from: [
            "name": "Original Title", "englishName": "Catalog Title",
            "authors": [" A. Smith ", " ", "B. Lee"], "genres": ["Action"],
            "tags": ["theme:male_protagonist", "theme:action", "Plain Tag"],
            "status": "Cancelled", "malId": "123", "altNames": ["Alternate", "Original Title", "Catalog Title"],
        ], url: "/manga/fixture/saved-slug")
        precondition(details.url == "/manga/fixture/saved-slug" && details.title == "Catalog Title")
        precondition(details.author == "A. Smith, B. Lee" && details.artist == "A. Smith")
        precondition(details.genres == ["Action", "Male Protagonist", "Plain Tag"])
        precondition(details.status == .cancelled)
        precondition(details.description?.contains("https://myanimelist.net/manga/123") == true)
        precondition(details.description?.hasSuffix("Alternative Titles:\n- Original Title\n- Alternate") == true)
        let sparse = source.details(from: ["name": "Original Title", "status": "Not Yet Released"], url: "fixture")
        precondition(sparse.author == nil && sparse.genres.isEmpty && sparse.status == .unknown)

        let pages = AllMangaSource.pages(from: [
            ["pictureUrlHead": "empty.example", "pictureUrls": []],
            ["pictureUrlHead": "cdn.example/images/", "pictureUrls": [["url": "/1.jpg"], ["url": "2.jpg"]]],
        ])
        precondition(pages.map(\.url) == ["https://cdn.example/images/1.jpg", "https://cdn.example/images/2.jpg"])

        let sparseChapters = AllMangaSource.chapters(from: [
            "availableChaptersDetail": ["sub": ["1.5"]],
        ], episodeInfos: [], id: "fixture")
        precondition(sparseChapters.first?.name == "Chapter 1.5")

        let chapters = AllMangaSource.chapters(from: [
            "name": "A Series", "availableChaptersDetail": ["sub": ["3.5", 2, 1]],
        ], episodeInfos: [
            ["episodeIdNum": "3.5", "notes": "Chapter 3.50"],
            ["episodeIdNum": "2.0", "notes": "The 7 Days"],
            ["episodeIdNum": 1, "notes": "District 9"],
        ], id: "fixture")
        precondition(chapters.map(\.name) == ["Chapter 3.5", "Chapter 2: The 7 Days", "Chapter 1: District 9"])
        precondition(chapters.map(\.url) == [
            "/read/fixture/a-series/chapter-3.5-sub", "/read/fixture/a-series/chapter-2-sub",
            "/read/fixture/a-series/chapter-1-sub",
        ])
    }

    static func checkMangaKatana() async throws {
        let listing = """
        <div id="book_list">
          <div class="item" data-id="1"><h3 class="title"><a href="/manga/fictional-title.1">Fictional Title</a></h3>
          <div class="wrap_img"><img lazy-src="https://mangakatana.com/fixture/cover.jpg"></div><div class="status">Ongoing</div></div>
          <div class="item" data-id="1"><h3 class="title"><a href="/manga/fictional-title.1">Duplicate</a></h3></div>
          <div class="item" data-id="2"><h3 class="title"><a href="https://evil.invalid/manga/fictional-title.2">Wrong site</a></h3></div>
        </div><ul class="uk-pagination"><li><a class="next page-numbers" href="/latest/page/3">Next</a></li></ul>
        """
        let hot = """
        <div id="hot_book"><div class="item" data-id="1"><h3 class="title"><a href="/manga/fictional-title.1">Hot title</a></h3></div></div>
        \(listing)
        """
        let detail = """
        <div id="single_book"><h1 class="heading">Fictional Title</h1>
        <div class="cover"><picture><source type="image/webp" srcset="https://mangakatana.com/fixture/new-cover.webp"><img src="https://mangakatana.com/fixture/fallback.jpg"></picture></div>
        <div class="authors"><a class="author">Author A</a><a class="author">Author B</a></div>
        <div class="genres"><a>Fantasy</a><a>Adventure</a></div><div class="status">Completed</div>
        <div class="summary"><p>Fixture synopsis.</p></div><div class="alt_name">Alternative</div>
        </div>
        <div class="chapters"><table><tbody>
        <tr><td class="chapter"><a href="/manga/fictional-title.1/c10.5">Chapter 10.5: Extra</a></td><td class="update_time">Dec-28-2026</td></tr>
        <tr><td class="chapter"><a href="/manga/other-title.2/c1">Wrong series</a></td></tr>
        <tr><td class="chapter"><a href="/manga/fictional-title.1/c2">Chapter 2</a></td></tr>
        <tr><td class="chapter"><a href="/manga/fictional-title.1/c2">Duplicate</a></td></tr>
        </tbody></table></div>
        """
        let source = MangaKatanaSource { path in
            switch path {
            case "/": return hot
            case "/latest/page/2", "/genres", "/page/2?search=A%2BB%20%26%20C&search_by=m_name": return listing
            case "/manga/fictional-title.1": return detail
            case "/manga/fictional-title.1/c10.5":
                return """
                <div id="imgs"><div class="wrap_img" data-pages="2"><img data-src="#"></div></div>
                <script>var ytaw=['https://i1.mangakatana.com/fixture/decoy.jpg',]; var thzq = ['https://i1.mangakatana.com/fixture/1.jpg', "https://i1.mangakatana.com/fixture/2.webp",];</script>
                """
            case "/manga/fictional-title.1/c2":
                return """
                <div id="imgs"><div class="wrap_img" data-pages="2"></div></div>
                <script>var thzq=['https://i1.mangakatana.com/fixture/1.jpg','https://evil.invalid/fixture/2.jpg'];</script>
                """
            case "/manga/fictional-title.1/c3":
                return """
                <head><meta name="referrer" content="never"></head>
                <div id="imgs"><div class="wrap_img" data-pages="1"></div></div>
                <script>var thzq=['https://i1.mangakatana.com/fixture/no-referrer.jpg'];</script>
                """
            default: throw SourceError.entryNotFound(path)
            }
        }
        let latest = try await source.latest(page: 2, filters: FilterState())
        precondition(latest.hasNextPage && latest.entries.count == 1)
        precondition(latest.entries[0].thumbnailURL == "https://mangakatana.com/fixture/cover.jpg")
        precondition(latest.entries[0].status == .ongoing)
        let hotPage = try await source.popular(page: 1, filters: FilterState())
        precondition(hotPage.entries.count == 1 && hotPage.entries[0].title == "Hot title" && !hotPage.hasNextPage)
        let emptyHot = try await source.popular(page: 2, filters: FilterState())
        precondition(emptyHot.entries.isEmpty && !emptyHot.hasNextPage)
        let searched = try await source.search(query: "A+B & C", page: 2, filters: FilterState())
        precondition(searched.entries.count == 1)
        let catalog = try await source.search(query: "", page: 1, filters: FilterState())
        precondition(catalog.entries.count == 1)
        let entry = try await source.details(latest.entries[0])
        precondition(entry.url == latest.entries[0].url && entry.status == .completed)
        precondition(entry.thumbnailURL == "https://mangakatana.com/fixture/new-cover.webp")
        precondition(entry.author == "Author A, Author B" && entry.genres == ["Fantasy", "Adventure"])
        precondition(entry.description?.contains("Fixture synopsis.") == true)
        precondition(source.webURL(entry.url)?.absoluteString == "https://mangakatana.com/manga/fictional-title.1")
        let chapters = try await source.chapters(entry)
        precondition(chapters.map(\.chapterNumber) == [2, 10.5] && chapters.last?.dateUpload != nil)
        let pages = try await source.pages(chapters[1])
        precondition(pages.map(\.index) == [0, 1] && pages[0].url.hasSuffix("/1.jpg") && pages[1].url.hasSuffix("/2.webp"))
        let request = try await source.imageRequest(pages[1])
        precondition(request.url?.absoluteString == pages[1].url)
        precondition(pages[1].headers["Referer"] == "https://mangakatana.com/")
        precondition(pages[1].headers["Accept"]?.contains("image/webp") == true)
        precondition(pages[1].headers["User-Agent"]?.contains("LNReaderIOS") == true)
        precondition(request.value(forHTTPHeaderField: "Referer") == pages[1].headers["Referer"])
        precondition(request.value(forHTTPHeaderField: "Accept") == pages[1].headers["Accept"])
        precondition(request.value(forHTTPHeaderField: "User-Agent") == pages[1].headers["User-Agent"])
        let noReferrer = try await source.pages(SourceChapter(url: "/manga/fictional-title.1/c3", name: "Chapter 3"))
        precondition(noReferrer.count == 1 && noReferrer[0].headers["Referer"] == nil)
        let privateRequest = try await source.imageRequest(noReferrer[0])
        precondition(privateRequest.value(forHTTPHeaderField: "Referer") == nil)
        do {
            _ = try await source.pages(chapters[0])
            preconditionFailure("External image URL must not be requested")
        } catch SourceError.parseFailed { }
        do {
            _ = try await source.imageRequest(SourcePage(index: 0, url: "https://evil.invalid/p.jpg"))
            preconditionFailure("Foreign image request must be rejected")
        } catch HTTPError.invalidURL { }
    }

}

extension NativeSourceDriftChecks {
    static func checkMangaPill() async throws {
        let card = """
        <div><a class="relative block" href="/manga/12/example"><figure><img data-src="https://cdn.readdetectiveconan.com/file/mangapill/i/fixture.jpg?h=fixture"></figure></a>
        <div><a href="/manga/12/example"><div class="font-black">Example</div></a>
        <div class="flex flex-wrap gap-1"><div>manga</div><div>2025</div><div>publishing</div></div>
        <div class="flex flex-wrap gap-1"><div>Comedy</div></div></div></div>
        """
        let source: any MangaSource = MangaPillSource(load: { path in
            let html: String
            switch path {
            case "/chapters":
                let recent = """
                <div><a href="/chapters/12-456/example"><figure><img data-src="https://cdn.readdetectiveconan.com/file/mangapill/i/fixture.jpg?h=fixture"></figure></a>
                <div><a href="/manga/12/example"><div class="font-bold">Example</div></a></div></div>
                """
                html = recent + recent
            case "/manga/12/example":
                html = """
                <h1>Example</h1><img class="lazy absolute" data-src="https://cdn.readdetectiveconan.com/file/mangapill/i/fixture.jpg?h=fixture">
                <div><label>Type</label><div>manga</div></div><div><label>Status</label><div>finished</div></div>
                <div><label>Year</label><div>2025</div></div><p class="text--secondary">Summary</p>
                <a href="/search?genre=Comedy">Comedy</a><div id="chapters">
                <a href="/chapters/12-456/example-2">Chapter 2</a><a href="/chapters/99-abc/unrelated">Chapter 4</a>
                <a href="/chapters/12-345/example-1.5">Chapter 1.5</a></div>
                """
            case "/chapters/12-456/example-2":
                html = """
                <img src="https://example.invalid/advertisement.png">
                <img class="js-page" data-src="https://example.invalid/001.jpg?token=opaque">
                <img class="js-page" src="https://example.invalid/002.jpg">
                """
            default:
                let query = URLComponents(string: path)?.queryItems ?? []
                precondition(query.contains(.init(name:"type", value:"manga")))
                if query.contains(.init(name:"q", value:"")) {
                    // The real public catalog returns no results without the type parameter.
                    precondition(query.contains(.init(name:"status", value:"")))
                    if query.contains(.init(name:"page", value:"1")) {
                        html = "<form action='/search'></form>\(card)<a href='/search?q=&amp;status=&amp;type=manga&amp;page=2'>Next</a>"
                    } else {
                        precondition(query.contains(.init(name:"page", value:"2")))
                        let second = card.replacingOccurrences(of: "/manga/12/example", with: "/manga/34/another")
                        html = "<form action='/search'></form>\(second)"
                    }
                } else {
                    precondition(query.contains(.init(name:"q", value:"A+B & C")))
                    precondition(query.contains(.init(name:"status", value:"finished")))
                    precondition(query.contains(.init(name:"page", value:"2")))
                    let novel = card.replacingOccurrences(of: "/manga/12/example", with: "/manga/11/novel")
                        .replacingOccurrences(of: ">manga<", with: ">novel<")
                    html = "<form action='/search'></form>\(card)\(novel)\(card)<a href='/search?q=test&amp;page=3'>Next</a>"
                }
            }
            return try SwiftSoup.parse(html, "https://mangapill.com")
        })
        let popular = try await source.popular(page: 1, filters: FilterState())
        let second = try await source.popular(page: 2, filters: FilterState())
        let recent = try await source.latest(page: 1, filters: FilterState())
        precondition(popular.entries.count == 1 && popular.hasNextPage && source.filtersApplyToPopular)
        let cover = URL(string: popular.entries[0].thumbnailURL!)!
        let requestForCover = HTTPRequest.cover(cover)
        precondition(requestForCover.url == cover && requestForCover.header("Referer") == "https://mangapill.com/")
        precondition(second.entries.count == 1 && !second.hasNextPage && second.entries[0].url != popular.entries[0].url)
        precondition(recent.entries.count == 1 && !recent.hasNextPage)
        let search = try await source.search(query: " A+B & C ", page: 2,
                                             filters: FilterState(values: ["type": .option("manga"), "status": .option("finished")]))
        precondition(search.entries.count == 1 && search.hasNextPage)
        let entry = try await source.details(search.entries[0])
        precondition(entry.title == "Example" && entry.status == .completed && entry.genres == ["Comedy"])
        precondition(entry.description?.contains("Source: MangaPill") == true)
        precondition(source.webURL(entry.url)?.absoluteString == "https://mangapill.com/manga/12/example")
        let chapters = try await source.chapters(entry)
        precondition(chapters.map(\.chapterNumber) == [1.5, 2])
        let pages = try await source.pages(chapters[1])
        precondition(pages.count == 2 && pages.map(\.index) == [0, 1])
        precondition(pages[0].url.hasSuffix("?token=opaque"))
        let request = try await source.imageRequest(pages[0])
        precondition(request.value(forHTTPHeaderField: "Referer") == "https://mangapill.com/chapters/12-456/example-2")
        let bad = MangaPillSource(load: { _ in try SwiftSoup.parse("<img class='js-page'>", "https://mangapill.com") })
        do { _ = try await bad.pages(chapters[1]); preconditionFailure("Invalid reader manifest should fail instead of dropping pages") }
        catch SourceError.parseFailed { }
        print("PASS MangaPill public-HTML fixtures")
    }
}
