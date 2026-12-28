// ReadNovelFull's ordinary catalog pages and public chapter archive.
import Foundation
import SwiftSoup

final class ReadNovelFullSource: NovelSource {
    private static let origin = "https://readnovelfull.com"
    let key = SourceKey.makeBuiltin(id: "readnovelfull")
    let kind = ContentKind.novel
    let name = "ReadNovelFull"
    let lang = "English"
    let iconAsset: String? = "ReadNovelFullIcon"
    let supportsLatest = true
    let filtersApplyToPopular = true
    var homepage: URL? { URL(string: Self.origin) }

    private let load: @Sendable (String, [String: String]) async throws -> String

    init() {
        let site = SiteClient(sourceKey: key, baseURL: Self.origin)
        load = { path, headers in try await site.text(path, headers: headers) }
    }

    init(load: @escaping @Sendable (String, [String: String]) async throws -> String) { self.load = load }

    // Only paths on the source itself, never arbitrary remote destinations.
    private static func contentPath(_ href: String, chapter: Bool) -> String? {
        guard let base = URL(string: origin),
              let url = URL(string: href, relativeTo: base)?.absoluteURL,
              url.scheme == "https", url.host?.lowercased() == base.host, url.port == nil,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.path.hasSuffix(".html"),
              url.path.split(separator: "/").count == (chapter ? 2 : 1) else { return nil }
        return url.absoluteString.sourceRelative
    }

    func webURL(_ entryURL: String) -> URL? {
        guard let path = Self.contentPath(entryURL, chapter: false) else { return nil }
        return URL(string: Self.origin + path)
    }

    func filters() async throws -> [SourceFilter] {
        [.select(id: "listing", name: "Listing", options: [
            FilterOption(id: "most-popular-novel", name: "Most Popular"),
            FilterOption(id: "hot-novel", name: "Hot Novels"),
            FilterOption(id: "completed-novel", name: "Completed Novels"),
        ], defaultOption: "most-popular-novel")]
    }

    func popular(page: Int, filters: FilterState) async throws -> EntriesPage {
        let value: String
        if case .option(let option)? = filters["listing"],
           ["most-popular-novel", "hot-novel", "completed-novel"].contains(option) {
            value = option
        } else { value = "most-popular-novel" }
        return try await listing("/novel-list/" + value + "?page=" + String(page), page: page)
    }

    func latest(page: Int, filters: FilterState) async throws -> EntriesPage {
        try await listing("/novel-list/latest-release-novel?page=" + String(page), page: page)
    }

    func search(query: String, page: Int, filters: FilterState) async throws -> EntriesPage {
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try await popular(page: page, filters: filters)
        }
        return try await listing("/novel-list/search?keyword=" + query.queryEscaped + "&page=" + String(page), page: page)
    }

    private func document(_ path: String, headers: [String: String] = [:]) async throws -> Document {
        try SwiftSoup.parse(await load(path, headers), Self.origin + path)
    }

    private func listing(_ path: String, page: Int) async throws -> EntriesPage {
        guard page > 0 else { return EntriesPage(entries: []) }
        let doc = try await document(path)
        guard let main = try doc.select("#list-page .col-novel-main").first() else {
            throw SourceError.parseFailed("ReadNovelFull catalog")
        }
        var seen = Set<String>()
        var entries = [SourceEntry]()
        for row in try main.select(".list-novel .row") {
            guard let link = try row.select(".novel-title a[href]").first(),
                  let path = Self.contentPath(try link.attr("href"), chapter: false),
                  seen.insert(path).inserted else { continue }
            let title = try link.text()
            guard !title.isEmpty else { continue }
            entries.append(SourceEntry(sourceKey: key, kind: kind, url: path, title: title,
                                       thumbnailURL: Self.cover(row), author: row.firstText(".author")))
        }
        let next = try !doc.select("ul.pagination li.next a[href]").isEmpty()
        return EntriesPage(entries: entries, hasNextPage: next && !entries.isEmpty)
    }

    private static func cover(_ body: Element) -> String? {
        guard let image = try? body.select("img.cover, .book img").first(),
              let path = try? image.attr("src"),
              let url = URL(string: path, relativeTo: URL(string: origin))?.absoluteURL,
              url.scheme == "https" else { return nil }
        return url.absoluteString
    }

    func details(_ entry: SourceEntry) async throws -> SourceEntry {
        guard let path = Self.contentPath(entry.url, chapter: false) else { throw SourceError.entryNotFound(entry.url) }
        let doc = try await document(path)
        guard let title = doc.firstText("[itemprop=name].title, h3.title") else {
            throw SourceError.parseFailed("ReadNovelFull novel details")
        }
        var author: String?
        var genres = [String]()
        var status: String?
        var provenance: String?
        for item in try doc.select("ul.info-meta li") {
            guard let heading = item.firstText("h3") else { continue }
            let text = try item.text()
            let value = String(text.dropFirst(heading.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            let links = try item.select("a").array().map { try $0.text() }.filter { !$0.isEmpty }
            switch heading.lowercased() {
            case "author:": author = links.isEmpty ? value : links.joined(separator: ", ")
            case "genre:": genres = links
            case "status:": status = value
            case "source:": provenance = value
            default: break
            }
        }
        var blocks = [String]()
        if let synopsis = doc.firstText(".desc-text[itemprop=description], .desc-text") { blocks.append(synopsis) }
        if let provenance, !provenance.isEmpty { blocks.append("Original source listed by ReadNovelFull: " + provenance) }
        blocks.append("Collected by ReadNovelFull: \(Self.origin + path)\nRead only works you have permission to access.")
        return SourceEntry(sourceKey: key, kind: kind, url: entry.url, title: title,
                           thumbnailURL: Self.cover(doc) ?? entry.thumbnailURL,
                           author: author ?? entry.author, description: blocks.joined(separator: "\n\n"),
                           genres: genres, status: EntryStatus.parse(status))
    }

    func chapters(_ entry: SourceEntry) async throws -> [SourceChapter] {
        guard let path = Self.contentPath(entry.url, chapter: false) else { throw SourceError.entryNotFound(entry.url) }
        let doc = try await document(path)
        let inline = try Self.chapterLinks(doc)
        let expected = doc.firstText("#tab-chapters-title .badge").flatMap { Int($0.replacingOccurrences(of: ",", with: "")) }
        let hasLoading = try !doc.select("#chapter-archive .loading, #list-chapter .loading").isEmpty()
        if !hasLoading && !inline.isEmpty && (expected == nil || inline.count >= (expected ?? 0)) { return inline }

        // The ordinary GET issued on opening the chapter-list tab; robots.txt permits it.
        guard let bookID = doc.firstAttr("#rating[data-novel-id]", "data-novel-id"),
              !bookID.isEmpty, bookID.allSatisfy(\.isNumber) else {
            throw SourceError.parseFailed("ReadNovelFull chapter archive ID")
        }
        let archive = try await document("/ajax/chapter-archive?novelId=" + bookID, headers: [
            "X-Requested-With": "XMLHttpRequest",
            "Referer": Self.origin + path,
        ])
        let result = try Self.chapterLinks(archive)
        guard !result.isEmpty, expected.map({ result.count >= $0 }) ?? true else {
            throw SourceError.emptyResponse("complete ReadNovelFull chapter list")
        }
        return result
    }

    private static func chapterLinks(_ doc: Document) throws -> [SourceChapter] {
        var chapters = [SourceChapter]()
        var seen = Set<String>()
        for link in try doc.select(".list-chapter a[href]") {
            guard let path = contentPath(try link.attr("href"), chapter: true),
                  seen.insert(path).inserted else { continue }
            let title = try link.text()
            guard !title.isEmpty else { continue }
            // Site orders chronologically, including unnumbered and interlude chapters.
            chapters.append(SourceChapter(url: path, name: title, chapterNumber: Double(chapters.count + 1)))
        }
        return chapters
    }

    func chapterHTML(_ chapter: SourceChapter) async throws -> String {
        guard let path = Self.contentPath(chapter.url, chapter: true) else { throw SourceError.entryNotFound(chapter.url) }
        let doc = try await document(path)
        guard let content = try doc.select("#chr-content, #chapter-content").first(),
              !content.hasAttr("hidden"), !content.hasAttr("inert"),
              try content.attr("aria-hidden") != "true",
              try !content.attr("style").replacingOccurrences(of: " ", with: "").lowercased().contains("display:none"),
              try content.select("[data-reader-order=pending], .paywall, .unlock-buttons, [data-locked=true]").isEmpty() else {
            throw SourceError.emptyResponse("public ReadNovelFull chapter text; open the source page if access is restricted")
        }
        try content.select("script, style, iframe, object, embed, ins, form, button, [hidden], .ads, .advertisement").remove()
        let text = try content.text().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw SourceError.emptyResponse("ReadNovelFull chapter text") }
        let safe = try Whitelist.basicWithImages().addTags("h1", "h2", "h3", "h4", "hr", "div")
        let pageURL = Self.origin + path
        let html = try SwiftSoup.clean(content.html(), pageURL, safe) ?? ""
        guard !html.isEmpty else { throw SourceError.emptyResponse("ReadNovelFull chapter text") }
        let footer = Element(Tag("p"), pageURL)
        try footer.appendText("Collected by ")
        try footer.appendElement("a").attr("href", pageURL).text("ReadNovelFull")
        return try html + "\n" + footer.outerHtml()
    }
}
