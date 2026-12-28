// MangaRead's public catalog, chapter index and ordinary HTML reader.
import Foundation
import SwiftSoup

struct MangaReadSource: MangaSource {
    let key = SourceKey.makeBuiltin(id: "mangaread")
    let kind = ContentKind.manga
    let name = "MangaRead"
    let lang = "en"
    let iconAsset: String? = "MangaReadIcon"
    let supportsLatest = true
    let homepage = URL(string: "https://www.mangaread.org")

    private let load: @Sendable (String) async throws -> Document

    init(load: (@Sendable (String) async throws -> Document)? = nil) {
        let site = SiteClient(sourceKey: key, baseURL: "https://www.mangaread.org")
        self.load = load ?? { try await site.html($0) }
    }

    func popular(page: Int, filters: FilterState) async throws -> EntriesPage {
        try await listing(page: page, order: "views")
    }

    func latest(page: Int, filters: FilterState) async throws -> EntriesPage {
        try await listing(page: page, order: "latest")
    }

    private func listing(page: Int, order: String) async throws -> EntriesPage {
        guard page > 0 else { return EntriesPage(entries: []) }
        let path = "/manga/" + (page > 1 ? "page/\(page)/" : "") + "?m_orderby=\(order)"
        let document = try await load(path)
        return try entries(document, selector: ".page-item-detail.manga")
    }

    func search(query: String, page: Int, filters: FilterState) async throws -> EntriesPage {
        guard page > 0 else { return EntriesPage(entries: []) }
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { return try await popular(page: page, filters: filters) }
        let path = (page > 1 ? "/page/\(page)/" : "/") + "?s=\(title.queryEscaped)&post_type=wp-manga"
        let document = try await load(path)
        return try entries(document, selector: ".c-tabs-item__content")
    }

    private func entries(_ document: Document, selector: String) throws -> EntriesPage {
        let cards = try document.select(selector).array()
        if cards.isEmpty {
            guard try document.select(".no-results").first() != nil else {
                throw SourceError.parseFailed("MangaRead catalog")
            }
            return EntriesPage(entries: [])
        }
        var seen = Set<String>()
        let entries = cards.compactMap { card -> SourceEntry? in
            guard let link = card.firstAttr(".post-title a", "href"),
                  let path = entryPath(link), let title = card.firstText(".post-title a"),
                  seen.insert(path).inserted else { return nil }
            return SourceEntry(sourceKey: key, kind: kind, url: path, title: title,
                               thumbnailURL: cover(card, selector: "img"))
        }
        guard !entries.isEmpty else { throw SourceError.parseFailed("MangaRead catalog entries") }
        // Madara marks additional archive/search results with its visible Load More control.
        // The corresponding ordinary GET page routes work without an AJAX token.
        let more = try document.select("nav.navigation-ajax #navigation-ajax, link[rel=next], a.next.page-numbers").first() != nil
        return EntriesPage(entries: entries, hasNextPage: more)
    }

    func webURL(_ entryURL: String) -> URL? {
        entryPath(entryURL).flatMap { URL(string: $0, relativeTo: homepage)?.absoluteURL }
    }

    func details(_ entry: SourceEntry) async throws -> SourceEntry {
        guard let path = entryPath(entry.url) else { throw SourceError.entryNotFound(entry.url) }
        return try parseDetails(await load(path), entry: entry)
    }

    func chapters(_ entry: SourceEntry) async throws -> [SourceChapter] {
        guard let path = entryPath(entry.url) else { throw SourceError.entryNotFound(entry.url) }
        return try parseChapters(await load(path), entryPath: path)
    }

    // MangaRead publishes metadata and its complete chapter index in the same HTML.
    func fetchEntry(_ entry: SourceEntry,
                    onDetails: @MainActor @Sendable (SourceEntry) -> Void,
                    onChapterProgress: @escaping @MainActor @Sendable (Int, Int) -> Void)
        async throws -> (details: SourceEntry, chapters: [SourceChapter]) {
        guard let path = entryPath(entry.url) else { throw SourceError.entryNotFound(entry.url) }
        let document = try await load(path)
        let metadata = try parseDetails(document, entry: entry)
        try Task.checkCancellation()
        await onDetails(metadata)
        let chapters = try parseChapters(document, entryPath: path)
        try Task.checkCancellation()
        return (metadata, chapters)
    }

    private func parseDetails(_ document: Document, entry: SourceEntry) throws -> SourceEntry {
        guard let title = document.firstText(".post-title h1") else {
            throw SourceError.parseFailed("MangaRead details")
        }
        var fields: [String: Element] = [:]
        for item in try document.select(".post-content_item").array() {
            if let heading = item.firstText(".summary-heading")?.lowercased(),
               let content = try item.select(".summary-content").first() {
                fields[heading] = content
            }
        }
        func text(_ label: String) -> String? {
            guard let value = try? fields[label]?.text(), !value.isEmpty else { return nil }
            return value
        }
        let authors = text("author(s)")
        let artists = text("artist(s)")
        let genres = try fields["genre(s)"]?.select("a").array().map { try $0.text() } ?? []
        let paragraphs = try document.select(".summary__content p").array().map { try $0.text() }
        let synopsis = paragraphs.isEmpty ? document.firstText(".summary__content") : paragraphs.joined(separator: "\n\n")
        let alt = text("alternative")
        let provenance = webURL(entry.url).map { "Source: MangaRead (\($0.absoluteString)). Only read material you are entitled to access." }
        let description = [synopsis, alt.map { "Alternative titles: \($0)" }, provenance]
            .compactMap { $0 }.joined(separator: "\n\n")
        return SourceEntry(sourceKey: key, kind: kind, url: entry.url, title: title,
                           thumbnailURL: cover(document, selector: ".summary_image img") ?? entry.thumbnailURL,
                           author: authors, artist: artists, description: description, genres: genres,
                           status: EntryStatus.parse(text("status")))
    }

    private func parseChapters(_ document: Document, entryPath path: String) throws -> [SourceChapter] {
        guard let index = try document.select(".listing-chapters_wrap").first() else {
            throw SourceError.parseFailed("MangaRead chapter list")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "dd.MM.yyyy"
        var seen = Set<String>(), chapters: [SourceChapter] = []
        for row in try index.select("li.wp-manga-chapter").array() {
            guard let href = row.firstAttr("> a", "href") else {
                throw SourceError.parseFailed("MangaRead chapter link")
            }
            // A locked entry may be represented by a disabled/non-navigable link.
            if href.hasPrefix("#") || href.hasPrefix("javascript:") { continue }
            guard let chapter = chapterPath(href), chapter.hasPrefix(path),
                  let title = row.firstText("> a") else {
                throw SourceError.parseFailed("MangaRead chapter path")
            }
            guard seen.insert(chapter).inserted else { continue }
            let number = title.range(of: #"(?i)(?<=chapter)\s*\d+(?:\.\d+)?"#, options: .regularExpression)
                .flatMap { Double(title[$0].trimmingCharacters(in: .whitespaces)) } ?? -1
            let date = row.firstText(".chapter-release-date")
            chapters.append(SourceChapter(url: chapter, name: title, chapterNumber: number,
                                          dateUpload: date.flatMap { formatter.date(from: $0) } ?? DateParsing.parse(date)))
        }
        return Array(chapters.reversed()) // website publishes the index newest first
    }

    func pages(_ chapter: SourceChapter) async throws -> [SourcePage] {
        guard let path = chapterPath(chapter.url) else { throw SourceError.entryNotFound(chapter.url) }
        let document = try await load(path)
        let images = try document.select(".reading-content img.wp-manga-chapter-img").array()
        guard !images.isEmpty else { throw SourceError.emptyResponse("MangaRead chapter pages") }
        var seen = Set<String>()
        return try images.enumerated().map { index, image in
            let raw = try image.attr("src")
            guard let url = imageURL(raw), seen.insert(url.absoluteString).inserted else {
                throw SourceError.parseFailed("MangaRead page image URL")
            }
            // The public image endpoints accept a normal request without a Referer.
            return SourcePage(index: index, url: url.absoluteString)
        }
    }

    func imageRequest(_ page: SourcePage) async throws -> URLRequest {
        guard let url = imageURL(page.url) else { throw HTTPError.invalidURL(page.url) }
        return URLRequest(url: url)
    }

    private func cover(_ root: Element, selector: String) -> String? {
        // Use the published image, not a synthesized CDN URL or a lazy placeholder.
        for attribute in ["data-src", "data-lazy-src", "src"] {
            if let value = root.firstAttr(selector, attribute), let url = imageURL(value) {
                return url.absoluteString
            }
        }
        return nil
    }

    private func firstPartyURL(_ raw: String) -> URL? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let url = URL(string: value, relativeTo: homepage)?.absoluteURL,
              url.scheme == "https", let host = url.host?.lowercased(),
              host == "www.mangaread.org" || host == "mangaread.org",
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    private func imageURL(_ raw: String) -> URL? {
        guard let url = firstPartyURL(raw), url.path.hasPrefix("/wp-content/uploads/"),
              ["jpg", "jpeg", "png", "gif", "webp", "avif"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private func entryPath(_ raw: String) -> String? { path(raw, components: 2) }
    private func chapterPath(_ raw: String) -> String? { path(raw, components: 3) }
    private func path(_ raw: String, components: Int) -> String? {
        guard let url = firstPartyURL(raw), let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let first = url.pathComponents.dropFirst().first, first == "manga",
              url.pathComponents.count == components + 1 else { return nil }
        let path = parts.percentEncodedPath
        return path.hasSuffix("/") ? path : path + "/"
    }
}
