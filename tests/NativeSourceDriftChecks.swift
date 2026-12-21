// Offline regressions for the native source-drift reconciliation.
// Run via scripts/try-native.sh CHECK_FIXTURES=... (see script header).
import Foundation
import SwiftSoup

@main
struct NativeSourceDriftChecks {
    static func main() async throws {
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

        print("PASS native-source-drift fixtures")
    }
}
