// MangaKatanaSource.swift - Public HTML requests; never execute reader scripts or bypass access controls.
import Foundation
import SwiftSoup

final class MangaKatanaSource: MangaSource {
    private static let site = SiteClient(
        sourceKey: SourceKey.makeBuiltin(id: "mangakatana"), baseURL: "https://mangakatana.com"
    )
    private static let client = HTTPClient(interceptors: [RateLimitInterceptor(), RetryInterceptor()])
    private static let userAgent = "LNReaderIOS (+https://github.com/readah/lnreader-ios)"
    private static let imageAccept = "image/avif,image/webp,image/*,*/*;q=0.8"
    let key = SourceKey.makeBuiltin(id: "mangakatana")
    let kind = ContentKind.manga
    let name = "MangaKatana"
    let lang = "en"
    let iconAsset: String? = "MangaKatanaIcon"
    let supportsLatest = true
    var homepage: URL? { URL(string: Self.site.baseURL) }

    private let fetchHTML: @Sendable (String) async throws -> String
    init(fetchHTML: (@Sendable (String) async throws -> String)? = nil) {
        self.fetchHTML = fetchHTML ?? { path in
            try await Self.client.getString(
                Self.site.absolute(path), headers: ["User-Agent": Self.userAgent], sourceKey: Self.site.sourceKey
            )
        }
    }

    func webURL(_ entryURL: String) -> URL? {
        Self.path(entryURL, chapter: false).flatMap { URL(string: Self.site.absolute($0)) }
    }

    func popular(page: Int, filters: FilterState) async throws -> EntriesPage {
        // The Hot Manga widget is not paginated.
        guard page == 1 else { return EntriesPage(entries: []) }
        return try await listing("/", selector: "#hot_book", paginated: false)
    }

    func latest(page: Int, filters: FilterState) async throws -> EntriesPage {
        try await listing(Self.pagePath("/latest", page))
    }

    func search(query: String, page: Int, filters: FilterState) async throws -> EntriesPage {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return try await listing(Self.pagePath("/genres", page)) }
        return try await listing(Self.pagePath("", page) + "?search=\(text.queryEscaped)&search_by=m_name")
    }

    private static func pagePath(_ base: String, _ page: Int) -> String {
        page > 1 ? "\(base)/page/\(page)" : (base.isEmpty ? "/" : base)
    }

    private func document(_ path: String) async throws -> Document {
        try SwiftSoup.parse(try await fetchHTML(path), Self.site.absolute(path))
    }

    private func listing(_ path: String, selector: String = "#book_list", paginated: Bool = true) async throws -> EntriesPage {
        let doc = try await document(path)
        guard let container = try doc.select(selector).first() else {
            throw SourceError.parseFailed("MangaKatana catalog")
        }
        var seen = Set<String>()
        let entries = try container.select(".item[data-id]").compactMap { card -> SourceEntry? in
            guard let href = card.firstAttr("h3.title a", "href"),
                  let path = Self.path(href, chapter: false),
                  let title = card.firstText("h3.title a"),
                  seen.insert(path).inserted else { return nil }
            return SourceEntry(sourceKey: key, kind: kind, url: path, title: title,
                               thumbnailURL: Self.cover(card), status: EntryStatus.parse(card.firstText(".status")))
        }
        let more = paginated && !entries.isEmpty && doc.firstAttr(".uk-pagination a.next", "href") != nil
        return EntriesPage(entries: entries, hasNextPage: more)
    }

    func details(_ entry: SourceEntry) async throws -> SourceEntry {
        guard let path = Self.path(entry.url, chapter: false) else { throw SourceError.entryNotFound(entry.url) }
        let doc = try await document(path)
        guard let info = try doc.select("#single_book").first(),
              let title = info.firstText("h1.heading") else { throw SourceError.parseFailed("MangaKatana details") }
        let authors = try info.select(".authors a.author").compactMap { try? $0.text() }
        let genres = try info.select(".genres a").compactMap { try? $0.text() }
        let synopsis = info.firstText(".summary p") ?? info.firstText(".summary .content")
        let alt = info.firstText(".alt_name")
        let provenance = "Source: MangaKatana (\(Self.site.absolute(path))). Only read material you are entitled to access."
        let description = [synopsis, alt.map { "Alternative titles: \($0)" }, provenance]
            .compactMap { $0 }.joined(separator: "\n\n")
        return SourceEntry(sourceKey: key, kind: kind, url: entry.url, title: title,
                           thumbnailURL: Self.cover(info) ?? entry.thumbnailURL,
                           author: authors.isEmpty ? nil : authors.joined(separator: ", "),
                           description: description, genres: genres, status: EntryStatus.parse(info.firstText(".status")))
    }

    func chapters(_ entry: SourceEntry) async throws -> [SourceChapter] {
        guard let path = Self.path(entry.url, chapter: false) else { throw SourceError.entryNotFound(entry.url) }
        let doc = try await document(path)
        guard let container = try doc.select(".chapters table").first() else {
            throw SourceError.parseFailed("MangaKatana chapter list")
        }
        var seen = Set<String>()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM-dd-yyyy"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        let rows = try container.select("tr").compactMap { row -> SourceChapter? in
            guard let href = row.firstAttr(".chapter a", "href"),
                  let chapter = Self.path(href, chapter: true),
                  chapter.hasPrefix(path + "/"),
                  let title = row.firstText(".chapter a"),
                  seen.insert(chapter).inserted else { return nil }
            let number = chapter.split(separator: "/").last.flatMap { Double($0.dropFirst()) } ?? -1
            return SourceChapter(url: chapter, name: title, chapterNumber: number,
                                 dateUpload: row.firstText(".update_time").flatMap { formatter.date(from: $0) })
        }
        return Array(rows.reversed()) // website displays newest first
    }

    func pages(_ chapter: SourceChapter) async throws -> [SourcePage] {
        guard let path = Self.path(chapter.url, chapter: true) else { throw SourceError.entryNotFound(chapter.url) }
        let doc = try await document(path)
        guard let viewer = try doc.select("#imgs").first(),
              let count = viewer.firstAttr(".wrap_img[data-pages]", "data-pages").flatMap(Int.init), count > 0 else {
            throw SourceError.parseFailed("MangaKatana public reader unavailable")
        }
        // The rendered reader contains a literal array directly assigned to the
        // page images. No script execution, obfuscation decoding or challenges.
        let declaration = try NSRegularExpression(pattern: #"\bvar\s+thzq\s*=\s*\[([^\]]*)\]\s*;"#)
        let literal = try NSRegularExpression(pattern: #"^\s*(['"])(https://[^'"\s\\]+)\1\s*$"#)
        for script in try doc.select("script:not([src])") {
            let content = try script.html()
            guard let match = declaration.firstMatch(in: content, range: NSRange(content.startIndex..., in: content)),
                  let range = Range(match.range(at: 1), in: content) else { continue }
            var parts = String(content[range]).components(separatedBy: ",")
            if parts.last?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true { parts.removeLast() }
            guard parts.count == count else { throw SourceError.parseFailed("MangaKatana page count changed") }
            let urls = try parts.map { part -> String in
                guard let match = literal.firstMatch(in: part, range: NSRange(part.startIndex..., in: part)),
                      let range = Range(match.range(at: 2), in: part),
                      let url = Self.image(String(part[range])) else {
                    throw SourceError.parseFailed("MangaKatana did not provide ordinary image URLs")
                }
                return url.absoluteString
            }
            // The reader consumes SourcePage.headers directly, whereas offline
            // downloads call imageRequest. Keep both paths on the same headers.
            var headers = ["Accept": Self.imageAccept, "User-Agent": Self.userAgent]
            // Chapter documents normally use the browser's default cross-origin
            // referrer policy. Never manufacture a referrer when explicitly suppressed.
            let policy = doc.firstAttr("meta[name=referrer]", "content")?.lowercased()
            if policy != "no-referrer" && policy != "never" && policy != "same-origin" {
                headers["Referer"] = Self.site.baseURL + "/"
            }
            return urls.enumerated().map {
                SourcePage(index: $0.offset, url: $0.element, headers: headers)
            }
        }
        throw SourceError.parseFailed("MangaKatana public page list unavailable")
    }

    func imageRequest(_ page: SourcePage) async throws -> URLRequest {
        guard let url = Self.image(page.url) else { throw HTTPError.invalidURL(page.url) }
        var request = URLRequest(url: url)
        request.setValue(page.headers["Accept"] ?? Self.imageAccept, forHTTPHeaderField: "Accept")
        request.setValue(page.headers["User-Agent"] ?? Self.userAgent, forHTTPHeaderField: "User-Agent")
        if page.headers["Referer"] == Self.site.baseURL + "/" {
            request.setValue(Self.site.baseURL + "/", forHTTPHeaderField: "Referer")
        }
        return request
    }

    private static func cover(_ element: Element) -> String? {
        // Like the published picture element, choose an advertised image format
        // instead of a static JPEG fallback or a lazy-loading placeholder.
        for format in ["webp", "avif"] {
            for container in [".cover", ".wrap_img"] {
                if let value = element.firstAttr("\(container) picture source[type=\"image/\(format)\"]", "srcset"),
                   let url = image(value) { return url.absoluteString }
            }
        }
        for selector in [".cover img", ".wrap_img img"] {
            for attr in ["lazy-src", "data-src", "src"] {
                if let value = element.firstAttr(selector, attr), let url = image(value) { return url.absoluteString }
            }
        }
        return nil
    }

    private static func firstPartyURL(_ value: String) -> URL? {
        guard let url = URL(string: site.absolute(value)), url.scheme == "https",
              url.user == nil, url.password == nil, url.port == nil, let host = url.host?.lowercased(),
              host == "mangakatana.com" || host.hasSuffix(".mangakatana.com") else { return nil }
        return url
    }

    private static func image(_ value: String) -> URL? {
        guard let url = firstPartyURL(value), url.query == nil, url.fragment == nil,
              ["jpg", "jpeg", "png", "webp", "avif", "gif"].contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private static func path(_ value: String, chapter: Bool) -> String? {
        let pattern = chapter ? #"^/manga/[^/]+\.\d+/c[0-9][0-9A-Za-z._-]*$"# : #"^/manga/[^/]+\.\d+$"#
        guard let url = firstPartyURL(value), url.host?.lowercased() == "mangakatana.com",
              url.query == nil, url.fragment == nil, url.path.range(of: pattern, options: .regularExpression) != nil,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        return components.percentEncodedPath
    }
}
