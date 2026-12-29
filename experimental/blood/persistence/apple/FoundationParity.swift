import Foundation

/// Exercises the shipping Codable types, never the user's SwiftData store,
/// file directory, defaults or Keychain.
@main enum FoundationParity {
    static func example() throws -> LibraryBackup.Snapshot {
        let date = Date(timeIntervalSinceReferenceDate: 812_345_678.1234567)
        let part = LibraryBackup.Part(
            url: "/series/special?group=A", name: "Extra", number: 101.5, order: 3_955,
            scanlator: "組", uploaded: nil, fetched: date, read: false, bookmark: true,
            progress: 62.3712345678901, page: 7, pagesLeft: 9, paragraph: nil,
            memo: "A retained memo", lastRead: date, timeRead: 42.5
        )
        let tracking = LibraryBackup.Tracking(
            syncId: 2, remoteId: Int64.max - 1, libraryId: 9_007_199_254_740_993,
            title: "Tracker", lastChapter: 101.5, total: 4_000, status: 2,
            score: 8.5, url: "/remote", start: nil, finish: date
        )
        let book = LibraryBackup.Book(
            sourceKey: "builtin:mangaread", url: "/series", kind: .manga,
            title: "星の本", author: "A", artist: nil, summary: "Summary",
            genres: ["Mystery"], status: .onHiatus, thumbnail: nil, inLibrary: true,
            dateAdded: Date(timeIntervalSinceReferenceDate: -120.75),
            lastUpdate: nil, lastReadAt: date, viewerFlags: 15, strategy: .onlyFetchOnce,
            memo: "book", customTitle: "Mine", customAuthor: nil, customArtist: nil,
            customDescription: nil, customThumbnail: nil, categories: ["Favorites"],
            chapters: [part], tracks: [tracking]
        )
        let prefs = try PropertyListSerialization.data(
            fromPropertyList: ["reader.test": true], format: .binary, options: 0
        )
        return LibraryBackup.Snapshot(
            createdAt: date, entries: [book],
            categories: [.init(name: "Favorites", order: 2, flags: 0)],
            preferences: prefs, localFiles: ["fixture/ch1.txt": Data("sample".utf8)]
        )
    }

    static func main() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let expected = try encoder.encode(example())
        switch CommandLine.arguments.dropFirst().first {
        case "emit":
            try FileHandle.standardOutput.write(contentsOf: expected)
        case "check":
            let actual = try LibraryBackup.open(FileHandle.standardInput.readDataToEndOfFile())
            guard try encoder.encode(actual) == expected else {
                throw CocoaError(.fileReadCorruptFile)
            }
            print("PASS: shipped Foundation Codable → Blood → shipped LibraryBackup.open (all fields)")
        default:
            throw CocoaError(.fileReadUnknown)
        }
    }
}
