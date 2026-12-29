// CatalogSource.swift - What a content source has to implement.

import Foundation

/// Anything that can list, search and describe entries.
///
/// Two implementations are planned: `LNPluginSource` (the existing
/// JavaScriptCore runtime) and `MihonSource` (transpiled Kotlin extensions).
/// A hand-written `BuiltinSource` for a handful of high-traffic sites fits here
/// too — see the built-in sources section of docs/MANGA_SUPPORT_PLAN.md.
protocol CatalogSource: Identifiable, Sendable {

    /// `"ln:<pluginId>"` or `"mihon:<extensionId>"`. Persisted, so stable.
    var key: String { get }

    var kind: ContentKind { get }
    var name: String { get }
    /// Language tag or display name the source reports (e.g. `"English"`).
    var lang: String { get }
    var iconURL: String? { get }
    /// Asset-catalog name for sources whose icon ships in the binary.
    var iconAsset: String? { get }
    /// Whether the source has a distinct "latest" listing.
    var supportsLatest: Bool { get }
    /// Whether `popular(page:filters:)` applies the filters itself. Otherwise Browse runs a
    /// filtered listing as `search(query: "", ...)`, which is where Mihon-style sources read them.
    var filtersApplyToPopular: Bool { get }
    /// Whether `filters()` fetches part of its list from the site. Browse caches those on disk.
    var filtersAreRemote: Bool { get }
    /// Whether a `filters()` result includes everything it should. Remote fetches that fail
    /// quietly return a shorter list, which must not be cached.
    func filtersAreComplete(_ filters: [SourceFilter]) -> Bool
    /// Whether the whole source is adult content; Browse marks it with an 18+ chip.
    var isAdult: Bool { get }
    /// The site itself, for opening it in the app's web view. A login or a solved
    /// Cloudflare challenge earned there is what the scraper then uses, so this is
    /// the way in when a source starts answering with a challenge page. Nil when
    /// the source has no site to show.
    var homepage: URL? { get }

    // MARK: Browsing

    func filters() async throws -> [SourceFilter]
    func popular(page: Int, filters: FilterState) async throws -> EntriesPage
    func latest(page: Int, filters: FilterState) async throws -> EntriesPage
    func search(query: String, page: Int, filters: FilterState) async throws -> EntriesPage

    // MARK: Details

    /// Full metadata for one entry.
    func details(_ entry: SourceEntry) async throws -> SourceEntry
    /// Chapter list, oldest first. `ChapterOrder.normalized` fixes up a source
    /// that lists newest-first before the order is stored, so a source may hand
    /// back either direction; see `Services/ChapterOrder.swift`.
    func chapters(_ entry: SourceEntry) async throws -> [SourceChapter]

    /// Detail-screen load. Publish metadata as soon as it resolves; the returned
    /// chapters are still a complete snapshot, never a partial list to merge.
    /// Sources with a paged index may report its progress and share their detail request.
    func fetchEntry(_ entry: SourceEntry,
                    onDetails: @MainActor @Sendable (SourceEntry) -> Void,
                    onChapterProgress: @escaping @MainActor @Sendable (Int, Int) -> Void)
        async throws -> (details: SourceEntry, chapters: [SourceChapter])
    /// The entry's page on the site, for "Open in web view". `entryURL` is the
    /// stored `url`, in whatever shape this source persists it. Nil when the
    /// source has no page to show.
    func webURL(_ entryURL: String) -> URL?
}

extension CatalogSource {
    var id: String { key }

    var iconURL: String? { nil }
    var homepage: URL? { nil }
    func webURL(_ entryURL: String) -> URL? { nil }
    var iconAsset: String? { nil }
    var supportsLatest: Bool { false }
    var isAdult: Bool { false }
    var filtersApplyToPopular: Bool { false }
    var filtersAreRemote: Bool { false }
    func filtersAreComplete(_ filters: [SourceFilter]) -> Bool { true }

    func filters() async throws -> [SourceFilter] { [] }

    func fetchEntry(_ entry: SourceEntry,
                    onDetails: @MainActor @Sendable (SourceEntry) -> Void,
                    onChapterProgress: @escaping @MainActor @Sendable (Int, Int) -> Void)
        async throws -> (details: SourceEntry, chapters: [SourceChapter]) {
        async let pendingDetails = details(entry)
        async let pendingChapters = chapters(entry)
        let metadata = try await pendingDetails
        try Task.checkCancellation()
        await onDetails(metadata)
        let complete = try await pendingChapters
        try Task.checkCancellation()
        return (metadata, complete)
    }

    func latest(page: Int, filters: FilterState) async throws -> EntriesPage {
        throw SourceError.notSupported("latest listing")
    }

    func popular(page: Int, filters: FilterState) async throws -> EntriesPage {
        throw SourceError.notSupported("popular listing")
    }

    /// Default search ignores filters, which is correct for sources that have none.
    func search(query: String, page: Int, filters: FilterState) async throws -> EntriesPage {
        throw SourceError.notSupported("search")
    }
}

// MARK: - Chapter directory paging

/// Opt-in for a source whose public catalog genuinely supports smaller pages.
protocol PagedChapterSource: CatalogSource {
    func openChapterDirectory(_ entry: SourceEntry, newestFirst: Bool,
                              onDetails: @MainActor @Sendable (SourceEntry) -> Void)
        async throws -> (details: SourceEntry, page: SourceChapterPage)
    func chapterPage(_ entry: SourceEntry, containing position: Int) async throws -> SourceChapterPage
}

/// One view/reader session. Native paging requests only the selected window;
/// legacy sources fetch their unavoidable single full response once and slice
/// it locally. Missing windows are never mistaken for deleted chapters.
actor ChapterDirectorySession: Hashable {
    nonisolated let id = UUID()
    nonisolated let entry: SourceEntry
    private let source: any CatalogSource
    private var metadata: SourceEntry?
    private var pages: [Int: SourceChapterPage] = [:]
    private var full: [SourceChapter]?
    private var total: Int?
    private var revision: String?
    private var urlPositions: [String: Int] = [:]
    private var newestAligned = false
    private var loading = false

    init(source: any CatalogSource, entry: SourceEntry) {
        self.source = source
        self.entry = entry
    }

    /// Seed a browse session from an already complete explicit refresh.
    /// No second request is required to navigate the refreshed reader.
    init(source: any CatalogSource, entry: SourceEntry, details: SourceEntry,
         chapters: [SourceChapter], newestFirst: Bool) {
        self.source = source
        self.entry = entry
        self.metadata = details
        let unique = Self.directoryRows(chapters, orderIsAuthoritative: source is any PagedChapterSource)
        self.full = unique
        self.total = unique.count
        self.newestAligned = newestFirst
    }

    nonisolated static func == (lhs: ChapterDirectorySession, rhs: ChapterDirectorySession) -> Bool { lhs.id == rhs.id }
    nonisolated func hash(into hasher: inout Hasher) { hasher.combine(id) }

    func open(newestFirst: Bool, onDetails: @MainActor @Sendable (SourceEntry) -> Void)
        async throws -> (details: SourceEntry, page: SourceChapterPage) {
        try await acquire()
        defer { loading = false }
        if let metadata, let total {
            await onDetails(metadata)
            return (metadata, try await readPage(containing: newestFirst ? max(0, total - 1) : 0))
        }
        if let paged = source as? any PagedChapterSource {
            let result = try await paged.openChapterDirectory(entry, newestFirst: newestFirst, onDetails: onDetails)
            try Task.checkCancellation()
            let expectedPosition = newestFirst ? max(0, result.page.total - 1) : 0
            guard result.page.total == 0 || result.page.contains(expectedPosition) else {
                throw SourceError.parseFailed("Incorrect first chapter directory page")
            }
            try remember(result.page)
            metadata = result.details
            return result
        }
        let result = try await source.fetchEntry(entry, onDetails: onDetails, onChapterProgress: { _, _ in })
        try Task.checkCancellation()
        let chapters = Self.directoryRows(result.chapters, orderIsAuthoritative: false)
        full = chapters
        newestAligned = newestFirst
        total = chapters.count
        metadata = result.details
        return (result.details, try await readPage(containing: newestFirst ? max(0, chapters.count - 1) : 0))
    }

    /// Native paged offsets are already authoritative: never reverse them. A one-shot
    /// index is normalized oldest-first and deduplicated by exact source identity.
    private nonisolated static func directoryRows(_ input: [SourceChapter], orderIsAuthoritative: Bool) -> [SourceChapter] {
        #if LNREADER_BLOOD
        if !orderIsAuthoritative, let result = try? BloodLibraryPolicy.directory(input) { return result }
        #endif
        let ordered = orderIsAuthoritative ? input : SourceChapter.oldestFirst(input)
        var seen = Set<String>()
        return ordered.filter { !$0.url.isEmpty && seen.insert($0.url).inserted }
    }

    /// Serialize network requests and check the cache again after waiting.
    /// A cancelled waiter stops waiting; the active caller still owns its own request.
    private func acquire() async throws {
        while loading { try await Task.sleep(for: .milliseconds(20)) }
        try Task.checkCancellation()
        loading = true
    }

    func page(containing position: Int) async throws -> SourceChapterPage {
        try await acquire()
        defer { loading = false }
        return try await readPage(containing: position)
    }

    private func readPage(containing position: Int) async throws -> SourceChapterPage {
        try Task.checkCancellation()
        guard let total, position >= 0, position < total || (total == 0 && position == 0) else {
            throw SourceError.entryNotFound("Chapter directory position \(position)")
        }
        if let cached = pages.values.first(where: { $0.contains(position) || $0.total == 0 }) { return cached }
        let result: SourceChapterPage
        if let full {
            #if LNREADER_BLOOD
            let range = try BloodLibraryPolicy.window(total: full.count, position: position, newestFirst: newestAligned)
            #else
            let limit = SourceChapterPage.maximumCount
            let leading = newestAligned ? full.count % limit : 0
            let offset = position < leading ? 0 : leading + ((position - leading) / limit) * limit
            let end = position < leading ? leading : offset + min(limit, full.count - offset)
            let range = offset..<end
            #endif
            result = try SourceChapterPage(offset: range.lowerBound, total: full.count, chapters: Array(full[range]))
        } else if let paged = source as? any PagedChapterSource {
            result = try await paged.chapterPage(entry, containing: position)
        } else {
            throw SourceError.parseFailed("Chapter directory not loaded")
        }
        try Task.checkCancellation()
        guard result.total == 0 || result.contains(position) else {
            throw SourceError.parseFailed("Incorrect chapter directory page")
        }
        try remember(result)
        return result
    }

    private func remember(_ page: SourceChapterPage) throws {
        if let total {
            guard page.total == total, revision == page.revision else {
                throw SourceError.parseFailed("Chapter directory changed; refresh to try again")
            }
        }
        for existing in pages.values {
            if existing.offset == page.offset {
                guard existing == page else { throw SourceError.parseFailed("Chapter directory changed; refresh to try again") }
            } else {
                guard page.end <= existing.offset || existing.end <= page.offset else {
                    throw SourceError.parseFailed("Chapter directory contains overlapping rows; refresh to try again")
                }
            }
        }
        for (index, chapter) in page.chapters.enumerated() {
            if let position = urlPositions[chapter.url], position != page.offset + index {
                throw SourceError.parseFailed("Chapter directory contains overlapping rows; refresh to try again")
            }
        }
        for (index, chapter) in page.chapters.enumerated() { urlPositions[chapter.url] = page.offset + index }
        total = page.total
        revision = page.revision
        pages[page.offset] = page
    }

    func totalCount() -> Int? { total }
    func detailSnapshot() -> SourceEntry? { metadata }

    func loadedPages() -> [SourceChapterPage] { pages.values.sorted { $0.offset < $1.offset } }

    /// Available only with a genuinely complete response or a gap-free set
    /// of validated pages. Callers may use this as an authoritative snapshot.
    func completeSnapshot() -> [SourceChapter]? {
        if let full { return full }
        guard let total else { return nil }
        var result: [SourceChapter] = []
        for page in loadedPages() {
            guard result.count == page.offset else { return nil }
            result.append(contentsOf: page.chapters)
        }
        return result.count == total ? result : nil
    }
}

// MARK: - Novel

/// A source that yields chapter HTML, rendered by the existing web reader.
protocol NovelSource: CatalogSource {
    func chapterHTML(_ chapter: SourceChapter) async throws -> String
}

// MARK: - Manga

/// A source that yields ordered image pages, rendered by the manga reader.
protocol MangaSource: CatalogSource {
    /// Ordered pages of one chapter. Index 0 is the first page.
    func pages(_ chapter: SourceChapter) async throws -> [SourcePage]

    /// Absolute image URL, for pages whose URL is produced lazily.
    func imageURL(_ page: SourcePage) async throws -> String

    /// Fully-formed request for one page, including the headers the CDN needs.
    func imageRequest(_ page: SourcePage) async throws -> URLRequest
}

extension MangaSource {
    func imageURL(_ page: SourcePage) async throws -> String { page.url }

    func imageRequest(_ page: SourcePage) async throws -> URLRequest {
        let urlString = try await imageURL(page)
        guard let url = URL(string: urlString) else {
            throw HTTPError.invalidURL(urlString)
        }
        var request = URLRequest(url: url)
        for (name, value) in page.headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }
}
