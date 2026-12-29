// SourceModels.swift - Values exchanged with sources.
//
// These are deliberately source-agnostic: an LN JS plugin and a transpiled
// Mihon extension both hand back the same shapes, so the rest of the app never
// branches on which runtime produced the data.

import Foundation

// MARK: - Entry

/// A novel or manga as a source describes it.
///
/// `url` is *source-relative*: a plugin path for LN sources (`"novel/foo-123"`)
/// and a relative URL for Mihon sources (`"/manga/foo"`). Resolving it against
/// the source's base URL is the source's job, not the caller's.
struct SourceEntry: Identifiable, Hashable, Sendable {

    let sourceKey: String
    let kind: ContentKind
    let url: String
    let title: String
    let thumbnailURL: String?
    let author: String?
    let artist: String?
    let description: String?
    let genres: [String]
    let status: EntryStatus

    /// Stable identity: an entry is unique per (source, url), matching the
    /// `#Unique` constraint on the stored `Entry`.
    var id: String { "\(sourceKey)::\(url)" }

    init(
        sourceKey: String,
        kind: ContentKind,
        url: String,
        title: String,
        thumbnailURL: String? = nil,
        author: String? = nil,
        artist: String? = nil,
        description: String? = nil,
        genres: [String] = [],
        status: EntryStatus = .unknown
    ) {
        self.sourceKey = sourceKey
        self.kind = kind
        self.url = url
        self.title = title
        self.thumbnailURL = thumbnailURL
        self.author = author
        self.artist = artist
        self.description = description
        self.genres = genres
        self.status = status
    }
}

// MARK: - Pages of entries

/// One page of browse/search results.
struct EntriesPage: Sendable {
    let entries: [SourceEntry]
    /// Whether another page exists. Sources that can't tell say `false`.
    let hasNextPage: Bool

    init(entries: [SourceEntry], hasNextPage: Bool = false) {
        self.entries = entries
        self.hasNextPage = hasNextPage
    }
}

// MARK: - Chapter

/// A chapter as a source describes it.
struct SourceChapter: Identifiable, Hashable, Sendable {

    let url: String
    let name: String
    /// `-1` when the source gives nothing usable.
    let chapterNumber: Double
    let scanlator: String?
    let dateUpload: Date?

    var id: String { url }

    init(
        url: String,
        name: String,
        chapterNumber: Double = -1,
        scanlator: String? = nil,
        dateUpload: Date? = nil
    ) {
        self.url = url
        self.name = name
        self.chapterNumber = chapterNumber
        self.scanlator = scanlator
        self.dateUpload = dateUpload
    }
}

extension SourceChapter {
    static func oldestFirst(_ incoming: [SourceChapter]) -> [SourceChapter] {
        guard incoming.count > 1 else { return incoming }

        let numbered = incoming.filter { $0.chapterNumber >= 0 }
        let dated = incoming.filter { $0.dateUpload != nil }

        let newestFirst = descending(numbered, by: { $0.chapterNumber })
            ?? descending(dated, by: { $0.dateUpload?.timeIntervalSince1970 ?? 0 })
            ?? false

        return newestFirst ? Array(incoming.reversed()) : incoming
    }

    /// Whether `items` mostly counts down. `nil` when it does not say — fewer
    /// than two usable values, or as many steps up as down.
    ///
    /// Counting adjacent pairs instead of comparing the ends keeps one stray
    /// chapter (a bonus chapter numbered 0, a pinned announcement) from
    /// flipping the whole list.
    private static func descending<T>(_ items: [T], by value: (T) -> Double) -> Bool? {
        guard items.count > 1 else { return nil }
        var rising = 0
        var falling = 0
        var previous = value(items[0])
        for item in items.dropFirst() {
            let current = value(item)
            if current > previous { rising += 1 } else if current < previous { falling += 1 }
            previous = current
        }
        guard rising != falling else { return nil }
        return falling > rising
    }
}

/// A validated, oldest-first window in the provider's chapter directory.
/// Offset is absolute, not the position in a currently visible list.
struct SourceChapterPage: Sendable, Hashable {
    static let maximumCount = 500
    let offset: Int
    let total: Int
    let chapters: [SourceChapter]
    /// Sources can identify the index version independently of its count.
    let revision: String?
    var end: Int { offset + chapters.count }

    init(offset: Int, total: Int, chapters: [SourceChapter], revision: String? = nil) throws {
        guard total >= 0, offset >= 0, offset <= total,
              chapters.count <= Self.maximumCount, chapters.count <= total - offset,
              (total == 0 && offset == 0) || !chapters.isEmpty,
              chapters.allSatisfy({ !$0.url.isEmpty }),
              Set(chapters.map(\.url)).count == chapters.count else {
            throw SourceError.parseFailed("Invalid chapter directory page")
        }
        self.offset = offset
        self.total = total
        self.chapters = chapters
        self.revision = revision
    }

    func contains(_ position: Int) -> Bool { position >= offset && position < end }
}

/// Continuous displayed source positions, independent of disjoint cached pages.
/// Local complete directories use filtered-array positions instead.
struct ChapterFeedSpan: Equatable, Sendable {
    let total: Int
    private(set) var range: Range<Int>

    init(range: Range<Int>, total: Int) {
        precondition(total >= 0 && range.lowerBound >= 0 && range.upperBound <= total)
        self.total = total
        self.range = range
    }

    init(page: SourceChapterPage) {
        self.init(range: page.offset..<page.end, total: page.total)
    }

    func contains(_ position: Int) -> Bool { range.contains(position) }

    mutating func include(_ page: SourceChapterPage) -> Bool {
        guard total == page.total else { return false }
        return include(page.offset..<page.end)
    }

    mutating func include(_ other: Range<Int>) -> Bool {
        #if LNREADER_BLOOD
        guard let expanded = BloodLibraryPolicy.including(other, in: self) else { return false }
        range = expanded
        #else
        guard other.lowerBound >= 0, other.upperBound <= total,
              other.lowerBound <= range.upperBound, range.lowerBound <= other.upperBound else { return false }
        range = min(range.lowerBound, other.lowerBound)..<max(range.upperBound, other.upperBound)
        #endif
        return true
    }

    /// A complete local list can grow after a verified suffix is appended.
    /// Keep the exposed lower bound and extend an already exposed latest edge
    /// instead of shifting the same-size window and dropping older rows.
    func resizedForLocalTotal(_ newTotal: Int) -> ChapterFeedSpan {
        precondition(newTotal >= 0)
        if newTotal == total { return self }
        #if LNREADER_BLOOD
        if let resized = BloodLibraryPolicy.resized(self, to: newTotal) {
            return ChapterFeedSpan(range: resized, total: newTotal)
        }
        #endif
        let upper = range.upperBound == total ? newTotal : min(range.upperBound, newTotal)
        let lower = min(range.lowerBound, max(0, upper - min(range.count, upper)))
        return ChapterFeedSpan(range: lower..<upper, total: newTotal)
    }

    /// The position contiguous with the visible trailing or leading edge.
    func nextPosition(ascending: Bool) -> Int? {
        #if LNREADER_BLOOD
        return BloodLibraryPolicy.adjacent(self, ascending: ascending)
        #else
        let position = ascending ? range.upperBound : range.lowerBound - 1
        return position >= 0 && position < total ? position : nil
        #endif
    }

    func previousPosition(ascending: Bool) -> Int? { nextPosition(ascending: !ascending) }
}

// MARK: - Image page

/// One page of a manga chapter.
///
/// The URL is resolved lazily: some sources only produce a signed URL after a
/// per-chapter request, and holding 200 of them in memory is pointless when the
/// reader shows one at a time.
struct SourcePage: Identifiable, Hashable, Sendable {

    /// 0-based page index.
    let index: Int
    let url: String
    /// Extra headers the CDN needs (Referer, auth token).
    let headers: [String: String]

    var id: Int { index }

    init(index: Int, url: String, headers: [String: String] = [:]) {
        self.index = index
        self.url = url
        self.headers = headers
    }
}

// MARK: - Errors

/// Failures a source can report.
enum SourceError: LocalizedError, Equatable {
    case notSupported(String)
    case entryNotFound(String)
    case emptyResponse(String)
    case parseFailed(String)

    var errorDescription: String? {
        switch self {
        case .notSupported(let what): "Source does not support \(what)"
        case .entryNotFound(let url): "Entry not found: \(url)"
        case .emptyResponse(let what): "Source returned no \(what)"
        case .parseFailed(let detail): "Could not parse source response: \(detail)"
        }
    }
}
