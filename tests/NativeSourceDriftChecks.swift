// Offline regressions for the native source-drift reconciliation.
// Run via scripts/try-native.sh CHECK_FIXTURES=... (see script header).
import Foundation
import SwiftSoup

@main
struct NativeSourceDriftChecks {
    static func main() async throws {
        let filters = try await AllMangaSource().filters()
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
}
