// NovGo's public catalog and reader; the chapter-list API is the site's own pager.
// https://novgo.net/tos - ordinary personal access only; no restrictions are bypassed.
import Foundation
import SwiftSoup

actor NovGoSource: NovelSource, PagedChapterSource {
    nonisolated let key = SourceKey.makeBuiltin(id: "novgo")
    nonisolated let kind = ContentKind.novel
    nonisolated let name = "NovGo"
    nonisolated let lang = "English"
    nonisolated let iconAsset: String? = "NovGoIcon"
    nonisolated let supportsLatest = true
    nonisolated var homepage: URL? { Self.site }

    private static let site = URL(string: "https://novgo.net")!
    private static let client = HTTPClient(interceptors: [RateLimitInterceptor(minimumInterval: 1.25)])
    typealias Fetch = @Sendable (URL) async throws -> String
    private let fetch: Fetch
    // A short-lived completed TOC for non-refresh complete-list consumers only.
    private var cache: (path: String, until: Date, chapters: [SourceChapter])?
    // Multiple detail/reader sessions can coexist. Retain a small number of
    // validated public index descriptors, keyed by canonical novel path.
    private var headers: [String: (index: Index, until: Date)] = [:]

    init(fetch: Fetch? = nil) {
        self.fetch = fetch ?? { url in
            var headers = ["User-Agent": "LNReader-iOS (https://github.com/readah/lnreader-ios)"]
            if url.path == "/ajax-chapter-list" || Self.path(url.absoluteString, depth: 1) != nil {
                headers["Cache-Control"] = "no-cache"
            }
            let request = HTTPRequest(url: url, headers: headers)
            let response = try await Self.client.send(request, sourceKey: "builtin:novgo")
            guard response.url.scheme == "https", response.url.host == Self.site.host else {
                throw SourceError.parseFailed("NovGo redirected off site")
            }
            return response.text
        }
    }

    private static func url(_ raw: String) -> URL? {
        guard let url = URL(string: raw, relativeTo: site)?.absoluteURL, url.scheme == "https",
              url.host == site.host, url.port == nil, url.user == nil, url.password == nil else { return nil }
        return url
    }

    private static func path(_ raw: String, depth: Int) -> String? {
        guard let url = url(raw), url.query == nil, url.path.hasSuffix(".html"),
              url.path.split(separator: "/").count == depth else { return nil }
        return url.path
    }

    nonisolated func webURL(_ entryURL: String) -> URL? {
        Self.path(entryURL, depth: 1).flatMap(Self.url)
    }

    func popular(page: Int, filters: FilterState) async throws -> EntriesPage {
        try await listing("/most-popular", query: nil, page: page)
    }

    func latest(page: Int, filters: FilterState) async throws -> EntriesPage {
        try await listing("/latest-release-novel", query: nil, page: page)
    }

    func search(query: String, page: Int, filters: FilterState) async throws -> EntriesPage {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? try await popular(page: page, filters: filters)
            : try await listing("/search", query: term, page: page)
    }

    private func document(_ url: URL) async throws -> Document {
        try Task.checkCancellation()
        let html = try await fetch(url)
        try Task.checkCancellation()
        return try SwiftSoup.parse(html, url.absoluteString)
    }

    private func listing(_ path: String, query: String?, page: Int) async throws -> EntriesPage {
        guard page > 0, page < Int.max else { return EntriesPage(entries: []) }
        #if LNREADER_BLOOD
        let mode: BloodCatalogRoutes.Mode = switch path {
        case "/most-popular": .novGoPopular
        case "/latest-release-novel": .novGoLatest
        case "/search": .novGoSearch
        default: throw SourceError.parseFailed("unknown NovGo catalog route")
        }
        guard let route = BloodCatalogRoutes.path(mode, page: page, query: query ?? ""),
              let listingURL = Self.url(route) else { throw SourceError.parseFailed("NovGo catalog URL") }
        #else
        var components = URLComponents(url: Self.url(path)!, resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "page", value: String(page))]
        if let query { items.insert(URLQueryItem(name: "keyword", value: query), at: 0) }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let listingURL = components.url!
        #endif
        let doc = try await document(listingURL)
        guard let list = try doc.select(".fwn-rank-list").first() else {
            if query != nil, doc.firstText(".fwn-arch-empty") != nil { return EntriesPage(entries: []) }
            throw SourceError.parseFailed("NovGo catalog")
        }
        var entries: [SourceEntry] = [], seen = Set<String>()
        for card in try list.select(".li-row").array() {
            guard let raw = card.firstAttr("h3.tit a", "href"), let path = Self.path(raw, depth: 1),
                  let title = card.firstText("h3.tit a"), seen.insert(path).inserted else { continue }
            let cover = card.firstAttr(".pic img", "src").flatMap(Self.url)?.absoluteString
            let genres = try card.select("a[href^=/genre/]").array().map { try $0.text() }
            entries.append(SourceEntry(sourceKey: key, kind: kind, url: path, title: title, thumbnailURL: cover, genres: genres))
        }
        if entries.isEmpty, !(try list.select(".li-row").isEmpty()) { throw SourceError.parseFailed("NovGo catalog items") }
        let next = doc.firstAttr("a[rel=next]", "href").flatMap(Self.url)
        let nextPage = next.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "page" })?.value }.flatMap(Int.init)
        return EntriesPage(entries: entries, hasNextPage: !entries.isEmpty && next?.path == path && nextPage == page + 1)
    }

    func details(_ entry: SourceEntry) async throws -> SourceEntry {
        guard let url = webURL(entry.url) else { throw SourceError.entryNotFound(entry.url) }
        return try parseDetails(await document(url), entry: entry, url: url)
    }

    private func parseDetails(_ doc: Document, entry: SourceEntry, url: URL) throws -> SourceEntry {
        guard let title = doc.firstText("h1.tit"), let info = try doc.select(".m-book1").first() else {
            throw SourceError.parseFailed("NovGo novel details")
        }
        let author = try info.select("a[href^=/author/]").array().map { try $0.text() }.joined(separator: ", ")
        let genres = try info.select("a[href^=/genre/]").array().map { try $0.text() }
        let status = EntryStatus.parse(info.firstAttr("a[title=Completed], a[title=Ongoing]", "title"))
        return SourceEntry(sourceKey: key, kind: kind, url: entry.url, title: title,
            thumbnailURL: info.firstAttr(".pic img", "src").flatMap(Self.url)?.absoluteString ?? entry.thumbnailURL,
            author: author.isEmpty ? entry.author : author,
            description: [doc.firstText("#novel-summary-inner"), "Source: NovGo (\(url.absoluteString))"].compactMap { $0 }.joined(separator: "\n\n"),
            genres: genres.isEmpty ? entry.genres : genres, status: status)
    }

    private struct ChapterPage: Decodable {
        let code: Int, html: String, page: Int, pageSize: Int, totalPage: Int, totalChapters: Int
    }

    private struct Index {
        let path: String
        let novelID: Int
        let pageSize: Int
        let total: Int
        let pages: Int
        let first: SourceChapterPage
    }

    private func rows(_ elements: Elements, path: String, offset: Int, expected: Int) throws -> [SourceChapter] {
        guard elements.count == expected else { throw SourceError.parseFailed("NovGo chapter index contains missing rows") }
        var result: [SourceChapter] = [], seen = Set<String>()
        for row in elements.array() {
            guard let chapterPath = Self.path(try row.attr("href"), depth: 2),
                  chapterPath.hasPrefix(String(path.dropLast(5)) + "/"),
                  seen.insert(chapterPath).inserted, let title = row.firstText("span.chapter-text") else {
                throw SourceError.parseFailed("NovGo chapter index contains invalid or repeated rows")
            }
            // The publisher's picker supplies oldest-first, including extras.
            result.append(SourceChapter(url: chapterPath, name: title, chapterNumber: Double(offset + result.count + 1)))
        }
        return result
    }

    private func index(path: String, document doc: Document) throws -> Index {
        guard let list = try doc.select("#list-chapter").first(),
              try list.attr("data-current-page") == "1", try list.attr("data-list-url") == "/ajax-chapter-list",
              let novelID = Int(try list.attr("data-novel-id")), novelID > 0,
              let pageSize = Int(try list.attr("data-page-size")), (1...50).contains(pageSize),
              let total = Int(try list.attr("data-total-chapters")), (0...100_000).contains(total),
              let pages = Int(try list.attr("data-total-page")), pages == max(1, (total + pageSize - 1) / pageSize) else {
            throw SourceError.parseFailed("NovGo chapter index")
        }
        let first = try rows(list.select("#idData li a.con[href]"), path: path, offset: 0, expected: min(total, pageSize))
        // A total alone misses replacements. Bind every remote page to the
        // validated first-page URLs; never mix two headers in a directory.
        let revision = "\(novelID):\(total):\(pageSize):" + first.map(\.url).joined(separator: "|")
        let page = try SourceChapterPage(offset: 0, total: total, chapters: first, revision: revision)
        let descriptor = Index(path: path, novelID: novelID, pageSize: pageSize, total: total, pages: pages, first: page)
        headers[path] = (descriptor, Date().addingTimeInterval(300))
        if headers.count > 4, let oldest = headers.min(by: { $0.value.until < $1.value.until })?.key {
            headers.removeValue(forKey: oldest)
        }
        return descriptor
    }

    private func readPage(_ number: Int, in index: Index, reuseCache: Bool = false) async throws -> SourceChapterPage {
        try Task.checkCancellation()
        guard (1...index.pages).contains(number) else { throw SourceError.entryNotFound("NovGo chapter directory page") }
        if number == 1 { return index.first }
        let offset = (number - 1) * index.pageSize
        let length = min(index.pageSize, index.total - offset)
        if reuseCache, let cache, cache.path == index.path, cache.until > Date(), cache.chapters.count == index.total,
           cache.chapters.prefix(index.first.chapters.count).elementsEqual(index.first.chapters) {
            return try SourceChapterPage(offset: offset, total: index.total,
                chapters: Array(cache.chapters[offset..<offset + length]), revision: index.first.revision)
        }
        // Same page size and request as the site's normal chapter picker.
        let target = Self.url("/ajax-chapter-list?novelId=\(index.novelID)&page=\(number)&pageSize=\(index.pageSize)")!
        let text = try await fetch(target)
        try Task.checkCancellation()
        let response = try JSONDecoder().decode(ChapterPage.self, from: Data(text.utf8))
        guard response.code == 200, response.page == number, response.pageSize == index.pageSize,
              response.totalPage == index.pages, response.totalChapters == index.total else {
            throw SourceError.parseFailed("NovGo chapter index changed while loading; refresh to retry")
        }
        let fragment = try SwiftSoup.parseBodyFragment(response.html)
        let chapters = try rows(fragment.select("li a.con[href]"), path: index.path, offset: offset, expected: length)
        return try SourceChapterPage(offset: offset, total: index.total, chapters: chapters, revision: index.first.revision)
    }

    func openChapterDirectory(_ entry: SourceEntry, newestFirst: Bool,
                              onDetails: @MainActor @Sendable (SourceEntry) -> Void)
        async throws -> (details: SourceEntry, page: SourceChapterPage) {
        guard let url = webURL(entry.url) else { throw SourceError.entryNotFound(entry.url) }
        let doc = try await document(url)
        let metadata = try parseDetails(doc, entry: entry, url: url)
        let header = try index(path: url.path, document: doc)
        try Task.checkCancellation()
        await onDetails(metadata)
        return (metadata, try await readPage(newestFirst ? header.pages : 1, in: header))
    }

    func chapterPage(_ entry: SourceEntry, containing position: Int) async throws -> SourceChapterPage {
        guard let url = webURL(entry.url) else { throw SourceError.entryNotFound(entry.url) }
        let header: Index
        if let cached = headers[url.path], cached.until > Date() {
            header = cached.index
        } else {
            header = try index(path: url.path, document: await document(url))
        }
        guard position >= 0, position < header.total || (position == 0 && header.total == 0) else {
            throw SourceError.entryNotFound("NovGo chapter directory position")
        }
        return try await readPage(position / header.pageSize + 1, in: header)
    }

    // Complete authoritative list stays available to explicit refresh,
    // downloads and library updates; ordinary detail browsing uses the pager.
    func fetchEntry(_ entry: SourceEntry,
                    onDetails: @MainActor @Sendable (SourceEntry) -> Void,
                    onChapterProgress: @escaping @MainActor @Sendable (Int, Int) -> Void)
        async throws -> (details: SourceEntry, chapters: [SourceChapter]) {
        guard let url = webURL(entry.url) else { throw SourceError.entryNotFound(entry.url) }
        let doc = try await document(url)
        let metadata = try parseDetails(doc, entry: entry, url: url)
        let header = try index(path: url.path, document: doc)
        try Task.checkCancellation()
        await onDetails(metadata)
        return (metadata, try await chapterIndex(header, reuseCache: false, onProgress: onChapterProgress))
    }

    func chapters(_ entry: SourceEntry) async throws -> [SourceChapter] {
        guard let url = webURL(entry.url) else { throw SourceError.entryNotFound(entry.url) }
        if let cache, cache.path == url.path, cache.until > Date() { return cache.chapters }
        let header = try index(path: url.path, document: await document(url))
        return try await chapterIndex(header, reuseCache: true)
    }

    private func chapterIndex(_ index: Index, reuseCache: Bool,
                              onProgress: (@MainActor @Sendable (Int, Int) -> Void)? = nil) async throws -> [SourceChapter] {
        try Task.checkCancellation()
        if reuseCache, let cache, cache.path == index.path, cache.until > Date(), cache.chapters.count == index.total,
           cache.chapters.prefix(index.first.chapters.count).elementsEqual(index.first.chapters) {
            await onProgress?(index.total, index.total)
            return cache.chapters
        }
        var result: [SourceChapter] = [], seen = Set<String>()
        for number in 1...index.pages {
            let page = try await readPage(number, in: index, reuseCache: reuseCache)
            guard page.offset == result.count, page.chapters.allSatisfy({ seen.insert($0.url).inserted }) else {
                throw SourceError.parseFailed("NovGo chapter index contains invalid or repeated rows")
            }
            result.append(contentsOf: page.chapters)
            await onProgress?(result.count, index.total)
        }
        guard result.count == index.total else { throw SourceError.parseFailed("NovGo incomplete chapter index") }
        try Task.checkCancellation()
        cache = (index.path, Date().addingTimeInterval(300), result)
        return result
    }

    func chapterHTML(_ chapter: SourceChapter) async throws -> String {
        guard let path = Self.path(chapter.url, depth: 2), let url = Self.url(path) else {
            throw SourceError.entryNotFound(chapter.url)
        }
        let doc = try await document(url)
        guard let content = try doc.select("#chapter-content.chapter-c").first(), !(try content.text()).isEmpty,
              !content.hasAttr("hidden"), (try content.attr("style")).replacingOccurrences(of: " ", with: "").lowercased().contains("display:none") == false else {
            throw SourceError.emptyResponse("public NovGo chapter content")
        }
        // Hidden UI is not chapter prose. Do not expose it when stripping styling.
        for node in try content.select("[hidden], script, iframe, form").array() {
            try node.remove()
        }
        for node in try content.select("[style]").array() {
            if (try node.attr("style")).lowercased().filter({ !$0.isWhitespace }).contains("display:none") {
                try node.remove()
            }
        }
        for image in try content.select("img").array() {
            if let target = Self.url(try image.attr("src")) { try image.attr("src", target.absoluteString) }
            else { try image.remove() }
        }
        guard !(try content.text()).isEmpty,
              let html = try SwiftSoup.clean(content.html(), url.absoluteString, Whitelist.relaxed()), !html.isEmpty else {
            throw SourceError.emptyResponse("public NovGo chapter content")
        }
        // No scripts, hidden content extraction, paywall handling or alternate-host requests.
        let attribution = "<p>Source: <a href=\"\(url.absoluteString)\">NovGo</a></p>"
        return html + attribution
    }
}
