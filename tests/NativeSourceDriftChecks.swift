// Offline behavior regressions for native sources, independent of upstream commit hashes.
// Run via scripts/try-native.sh CHECK_FIXTURES=... (see script header).
import Foundation
import SwiftSoup

@main
struct NativeSourceDriftChecks {
    static func main() async throws {
        try await NovGoChecks.run()
        checkIndependentMangaSourceIdentity()
        try await checkAllMangaCatalog()
        try checkMangaFireCatalog()

        try await checkMangaKatana()
        try await checkMangaRead()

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

    // Leaving upstream hash tracking must not alter the adapter's persisted identity.
    // Exercise the actual registry, website link routing and backup ID mapping offline.
    static func checkIndependentMangaSourceIdentity() {
        let sources = NativeSources.all()
        let allManga = sources.filter { $0.key == "builtin:allmanga" }
        let mangaFire = sources.filter { $0.key == "builtin:mangafire" }
        precondition(allManga.count == 1 && mangaFire.count == 1)
        guard let all = allManga.first as? AllMangaSource,
              let fire = mangaFire.first as? MangaFireSource else {
            preconditionFailure("Independently maintained manga sources must remain registered")
        }

        precondition(all.kind == .manga && all.name == "AllManga" && all.lang == "en")
        precondition(fire.kind == .manga && fire.name == "MangaFire" && fire.lang == "en")
        precondition(all.supportsLatest && fire.supportsLatest)
        precondition(NativeSourceIDs.mihon[4_709_139_914_729_853_090] == all.key)
        precondition(NativeSourceIDs.mihon[6_084_907_896_154_116_083] == fire.key)
        precondition(NativeSourceIDs.sourceID(for: all.key) == 4_709_139_914_729_853_090)
        precondition(NativeSourceIDs.sourceID(for: fire.key) == 6_084_907_896_154_116_083)

        // Backups may contain the original path or a newer bare AllManga ID.
        precondition(all.homepage?.absoluteString == "https://mkissa.to")
        for saved in ["/manga/fixture/original-slug", "fixture"] {
            precondition(all.webURL(saved)?.absoluteString == "https://mkissa.to/manga/fixture?fromSearch=1")
        }
        precondition(all.webURL("") == nil)

        // Both MangaFire entry formats are persisted; website links preserve the path.
        precondition(fire.homepage?.absoluteString == "https://mangafire.to")
        for saved in ["/manga/fixture-title.abc", "/title/abc-fixture-title"] {
            precondition(fire.webURL(saved)?.absoluteString == "https://mangafire.to" + saved)
        }
    }

    static func checkMangaFireCatalog() throws {
        let source = MangaFireSource()
        let saved = SourceEntry(sourceKey: source.key, kind: .manga, url: "/manga/saved.abc", title: "Old", thumbnailURL: "old-cover")
        func details(_ json: String) throws -> SourceEntry {
            let response = try JSONDecoder().decode(MangaFireDetailsResponse.self, from: Data(json.utf8))
            return source.details(from: response, replacing: saved)
        }

        let rich = try details(#"""
        {"data":{"title":"Title","type":"manhwa","synopsis_html":"<p>Synopsis</p>","content_rating":"suggestive",
        "year":2024,"rating":{"average":8,"count":1},"follows":0,"genres":[{"name":"Action"}],
        "alt_titles":["Title"," alt ","ALT"],"links":[{"name":"Site","url":"https://example.org/title"},
        {"name":"Bad","url":"javascript:bad"},{"name":"Missing"}]}}
        """#)
        precondition(rich.id == saved.id && rich.kind == .manga)
        precondition(rich.url == saved.url && rich.thumbnailURL == saved.thumbnailURL && rich.title == "Title")
        precondition(rich.genres == ["Manhwa", "Action"])
        let summary = rich.description ?? ""
        for line in ["Synopsis", "Original language: Korean", "Content rating: Teen", "Year: 2024",
                     "Rating: 8/10 (1 vote)", "Followers: 0", "Site: https://example.org/title"] {
            precondition(summary.components(separatedBy: "\n").contains(line))
        }
        precondition(summary.hasSuffix("Alternative titles:\n- alt") && !summary.contains("Bad") && !summary.contains("Missing"))

        let sparse = try details(#"{"data":{"title":"Title","type":"comic","rating":{"average":9,"count":0},"year":0}}"#)
        precondition(sparse.description == nil)
        let modern = SourceEntry(sourceKey: source.key, kind: .manga, url: "/title/abc-fixture-title", title: "Old")
        let response = try JSONDecoder().decode(MangaFireDetailsResponse.self,
                                                from: Data(#"{"data":{"title":"Updated"}}"#.utf8))
        let refreshed = source.details(from: response, replacing: modern)
        precondition(refreshed.id == modern.id && refreshed.title == "Updated")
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
            "status": "Cancelled", "malId": "123", "nativeName": "原題", "altNames": ["Alternate", "原題", "Original Title", "Catalog Title"],
            "countryOfOrigin": " tw ", "airedStart": ["year": 2025], "magazine": " Weekly ", "isAdult": true,
            "pageStatus": ["views": 0, "userScoreCount": 2, "userScoreAverValue": 9.0] as [String: Any],
        ], url: "/manga/fixture/saved-slug")
        precondition(details.id == "builtin:allmanga::/manga/fixture/saved-slug" && details.kind == .manga)
        precondition(details.url == "/manga/fixture/saved-slug" && details.title == "Catalog Title")
        precondition(details.author == "A. Smith, B. Lee" && details.artist == "A. Smith")
        precondition(details.genres == ["Action", "Male Protagonist", "Plain Tag"])
        precondition(details.status == .cancelled)
        precondition(details.description?.contains("https://myanimelist.net/manga/123") == true)
        precondition(details.description?.hasSuffix("Alternative Titles:\n- Original Title\n- 原題\n- Alternate") == true)
        let lines = details.description?.components(separatedBy: "\n") ?? []
        for fact in ["Original language: Traditional Chinese", "Year: 2025", "Magazine: Weekly", "Content rating: Adults", "Views: 0", "Rating: 9/10 (2 votes)"] {
            precondition(lines.contains(fact), "Missing \(fact) in \(lines)")
        }
        let sparse = source.details(from: ["name": "Original Title", "status": "Not Yet Released"], url: "fixture")
        precondition(sparse.author == nil && sparse.genres.isEmpty && sparse.status == .unknown)
        precondition(sparse.description?.isEmpty != false)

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
        precondition(chapters.map(\.chapterNumber) == [3.5, 2, 1])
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

extension NativeSourceDriftChecks {
    static func checkMangaRead() async throws {
        let base = "https://www.mangaread.org"
        let cover = base + "/wp-content/uploads/fixture-cover.jpg"
        let catalog = """
        <div class="page-item-detail manga">
          <div class="item-thumb"><a><img src="\(cover)"></a></div>
          <div class="post-title"><h3><a href="/manga/sample/">Sample</a></h3></div>
        </div>
        <div class="page-item-detail manga"><div class="post-title"><a href="\(base)/manga/sample/">Duplicate</a></div></div>
        <div class="page-item-detail manga"><div class="post-title"><a href="https://evil.invalid/manga/sample/">External</a></div></div>
        <nav class="navigation-ajax"><a id="navigation-ajax">Load more</a></nav>
        """
        let lastCatalog = """
        <div class="page-item-detail manga">
          <div class="post-title"><a href="/manga/another/">Another</a></div>
        </div>
        """
        let search = """
        <div class="c-tabs-item__content"><div class="tab-thumb"><img src="\(cover)"></div>
        <div class="tab-summary"><div class="post-title"><a href="/manga/sample/">Sample</a></div></div></div>
        <nav class="navigation-ajax"><a id="navigation-ajax">Load more</a></nav>
        """
        let details = """
        <div class="post-title"><h1>Sample</h1></div>
        <div class="summary_image"><img src="/wp-content/uploads/full-cover.webp"></div>
        <div class="post-content_item"><div class="summary-heading">Author(s)</div><div class="summary-content">Author A</div></div>
        <div class="post-content_item"><div class="summary-heading">Artist(s)</div><div class="summary-content">Artist A</div></div>
        <div class="post-content_item"><div class="summary-heading">Genre(s)</div><div class="summary-content"><a>Action</a>, <a>Fantasy</a></div></div>
        <div class="post-content_item"><div class="summary-heading">Status</div><div class="summary-content">Completed</div></div>
        <div class="summary__content"><p>First paragraph.</p><p>Second paragraph.</p></div>
        <div class="listing-chapters_wrap"><ul>
          <li class="wp-manga-chapter"><a href="/manga/sample/chapter-10-5/">Chapter 10.5: Extra</a><span class="chapter-release-date">28.12.2026</span></li>
          <li class="wp-manga-chapter"><a href="/manga/sample/chapter-1/">Chapter 1</a></li>
          <li class="wp-manga-chapter"><a href="\(base)/manga/sample/chapter-1/">Chapter 1 duplicate</a></li>
          <li class="wp-manga-chapter"><a href="#">Locked</a></li>
        </ul></div>
        """
        let reader = """
        <div class="reading-content">
          <img src="/wp-content/uploads/ad.jpg">
          <img class="wp-manga-chapter-img" id="image-0" src="  \(base)/wp-content/uploads/fixture-0.png  ">
          <img class="wp-manga-chapter-img" id="image-1" src="/wp-content/uploads/fixture-1.webp">
        </div>
        """
        let source = MangaReadSource { path in
            let fixture: String
            switch path {
            case "/manga/?m_orderby=views", "/manga/?m_orderby=latest": fixture = catalog
            case "/manga/page/2/?m_orderby=views", "/manga/page/2/?m_orderby=latest": fixture = lastCatalog
            case "/?s=A%2BB%20%26%20C&post_type=wp-manga": fixture = search
            case "/page/2/?s=A%2BB%20%26%20C&post_type=wp-manga": fixture = search.replacingOccurrences(of: "sample", with: "another").replacingOccurrences(of: "<nav class=\"navigation-ajax\"><a id=\"navigation-ajax\">Load more</a></nav>", with: "")
            case "/?s=no-match&post_type=wp-manga": fixture = "<div class='no-results'>No results</div>"
            case "/manga/sample/": fixture = details
            case "/manga/sample/chapter-10-5/": fixture = reader
            case "/manga/sample/chapter-1/": fixture = "<div class='reading-content'><img class='wp-manga-chapter-img' src='https://evil.invalid/page.jpg'></div>"
            default: throw SourceError.entryNotFound(path)
            }
            return try SwiftSoup.parse(fixture, base + path)
        }
        let popular = try await source.popular(page: 1, filters: FilterState())
        precondition(popular.entries.count == 1 && popular.hasNextPage)
        precondition(popular.entries[0].thumbnailURL == cover && popular.entries[0].url == "/manga/sample/")
        let next = try await source.popular(page: 2, filters: FilterState())
        precondition(next.entries.map(\.url) == ["/manga/another/"] && !next.hasNextPage)
        let latest = try await source.latest(page: 2, filters: FilterState())
        precondition(latest.entries.map(\.url) == next.entries.map(\.url))
        let results = try await source.search(query: " A+B & C ", page: 1, filters: FilterState())
        precondition(results.entries[0].thumbnailURL == cover && results.hasNextPage)
        let more = try await source.search(query: "A+B & C", page: 2, filters: FilterState())
        precondition(more.entries.map(\.url) == ["/manga/another/"] && !more.hasNextPage)
        let empty = try await source.search(query: "no-match", page: 1, filters: FilterState())
        precondition(empty.entries.isEmpty && !empty.hasNextPage)
        let blank = try await source.search(query: " ", page: 2, filters: FilterState())
        precondition(blank.entries.map(\.url) == next.entries.map(\.url))

        let entry = popular.entries[0]
        let fetched = try await source.fetchEntry(entry, onDetails: { published in
            precondition(published.title == "Sample" && published.author == "Author A")
        }, onChapterProgress: { _, _ in })
        let metadata = fetched.details
        precondition(metadata.url == entry.url && metadata.status == .completed)
        precondition(metadata.thumbnailURL == base + "/wp-content/uploads/full-cover.webp")
        precondition(metadata.artist == "Artist A" && metadata.genres == ["Action", "Fantasy"])
        precondition(metadata.description?.contains("First paragraph.\n\nSecond paragraph.") == true)
        precondition(source.webURL(metadata.url)?.absoluteString == base + "/manga/sample/")
        precondition(source.webURL("https://evil.invalid/manga/sample/") == nil)
        precondition(source.webURL("/manga/sample/chapter-1/") == nil)

        let chapters = fetched.chapters
        precondition(chapters.map(\.chapterNumber) == [1, 10.5] && chapters.last?.dateUpload != nil)
        let standaloneChapters = try await source.chapters(entry)
        precondition(standaloneChapters == chapters)
        let standaloneDetails = try await source.details(entry)
        precondition(standaloneDetails == metadata)
        let pages = try await source.pages(chapters[1])
        precondition(pages.map(\.index) == [0, 1])
        precondition(pages.map(\.url) == [base + "/wp-content/uploads/fixture-0.png", base + "/wp-content/uploads/fixture-1.webp"])
        let request = try await source.imageRequest(pages[0])
        precondition(request.url?.absoluteString == pages[0].url && pages[0].headers.isEmpty)
        precondition(request.value(forHTTPHeaderField: "Referer") == nil)
        do {
            _ = try await source.pages(chapters[0])
            preconditionFailure("External reader assets must not be requested")
        } catch SourceError.parseFailed { }
        do {
            _ = try await source.imageRequest(SourcePage(index: 0, url: "https://evil.invalid/page.jpg"))
            preconditionFailure("External image request must not be constructed")
        } catch HTTPError.invalidURL { }
    }
}
