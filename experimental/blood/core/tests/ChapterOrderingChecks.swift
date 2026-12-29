// Native Swift/Clang-module smoke, separate from the existing application and its data.
import Foundation

@main
enum ChapterOrderingChecks {
    static func main() throws {
        typealias Row = BloodChapterOrdering.Input
        let decomposed = "/cafe\u{0301}"
        let precomposed = "/caf\u{00e9}"
        let rows = [
            Row(path: decomposed, number: 1, uploaded: nil),
            Row(path: precomposed, number: 1, uploaded: nil),
            Row(path: "/Caf\u{00e9}", number: 1, uploaded: nil),
            Row(path: "/caf%C3%A9", number: 1, uploaded: nil)
        ]
        let indices = try BloodChapterOrdering.permutation(for: rows)
        precondition(indices == [0, 2, 3])
        precondition(Array(rows[indices[0]].path.utf8) == Array(decomposed.utf8))
        let fractional = [
            Row(path: "/later", number: -1, uploaded: Date(timeIntervalSince1970: 1000.002)),
            Row(path: "/earlier", number: -1, uploaded: Date(timeIntervalSince1970: 1000.001))
        ]
        let timestampOrder = try BloodChapterOrdering.permutation(for: fractional)
        precondition(timestampOrder == [1, 0])
        let empty = try BloodChapterOrdering.permutation(for: [])
        precondition(empty.isEmpty)
        print("PASS: Foundation Unicode identity, original URL bytes, fractional-date order")
    }
}
