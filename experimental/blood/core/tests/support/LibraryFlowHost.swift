// Only enough platform types to link the standalone core-policy probe. No
// database or network implementation is substituted for a feature under test:
// the test constructs plain SourceChapter/LibrarySortFacts and the *actual*
// ChapterDirectorySession consumes them. This file is never an app input.
import Foundation
#if canImport(SwiftData)
import SwiftData
#else
struct PersistentIdentifier: Hashable {}
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
typealias URLRequest = FoundationNetworking.URLRequest
#endif

struct Chapter { let sourceOrder: Int; let url: String }
final class Entry {
    let persistentModelID: PersistentIdentifier
    var displayTitle = ""
    var dateAdded = Date()
    var lastReadAt: Date?
    var lastUpdate: Date?
    init(id: PersistentIdentifier) { persistentModelID = id }
}
enum LibraryChapterCounts {
    struct Extras: OptionSet {
        let rawValue: UInt8
        static let dates = Self(rawValue: 1)
    }
    struct Counts {
        let total: Int
        let unread: Int
        let latestUpload: Date?
        let latestFetch: Date?
    }
}
enum HTTPError: Error { case invalidURL(String) }
