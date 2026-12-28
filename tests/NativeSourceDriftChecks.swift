// Offline regressions for the native source-drift reconciliation.
// Run via scripts/try-native.sh CHECK_FIXTURES=... (see script header).
import Foundation
import SwiftSoup

@main
struct NativeSourceDriftChecks {
    static func main() async throws {
        try await checkAllMangaCatalog()
        try checkMangaFireCatalog()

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

        print("PASS native-source-drift fixtures")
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
        precondition(chapters.map(\.name) == ["Chapter 3.5", "Chapter 2: The 7 Days", "Chapter 1: District 9"])
        precondition(chapters.map(\.url) == [
            "/read/fixture/a-series/chapter-3.5-sub", "/read/fixture/a-series/chapter-2-sub",
            "/read/fixture/a-series/chapter-1-sub",
        ])
    }
}
