// MangaPill's ordinary public HTML catalog and reader. No private JSON API,
// generated CDN signatures, or access-control workarounds.
import Foundation
import SwiftSoup

struct MangaPillSource: MangaSource {
    let key = SourceKey.makeBuiltin(id: "mangapill")
    let kind = ContentKind.manga
    let name = "MangaPill"
    let lang = "en"
    let iconAsset: String? = "MangaPillIcon"
    let supportsLatest = true
    let filtersApplyToPopular = true
    let homepage = URL(string: "https://mangapill.com")
    private let load: @Sendable (String) async throws -> Document

    init(load: (@Sendable (String) async throws -> Document)? = nil) {
        let site = SiteClient(sourceKey: key, baseURL: "https://mangapill.com")
        self.load = load ?? { try await site.html($0) }
    }

    // The site's Trending shelf only contains ten titles. Browse the full
    // manga catalog instead, using the search form's blank title + manga type.
    // Leaving both title and type blank returns only the search form.
    func popular(page: Int, filters: FilterState) async throws -> EntriesPage {
        try await search(query: "", page: page, filters: filters)
    }

    func latest(page: Int, filters: FilterState) async throws -> EntriesPage {
        // The site publishes only its 120 newest chapters, not a paginated series feed.
        guard page == 1 else { return EntriesPage(entries: []) }
        let document = try await load("/chapters")
        var seen = Set<String>(), result: [SourceEntry] = []
        for anchor in try document.select("a[href^=/manga/]").array() {
            guard let url = entryPath(try anchor.attr("href")), seen.insert(url).inserted,
                  let title = anchor.firstText("div.font-bold") ?? anchor.firstText("div.font-black"),
                  let cover = anchor.parent()?.parent()?.firstAttr("img[data-src]", "abs:data-src")
            else { continue }
            result.append(SourceEntry(sourceKey: key, kind: kind, url: url, title: title, thumbnailURL: cover))
        }
        guard !result.isEmpty else { throw SourceError.emptyResponse("MangaPill recent chapters") }
        return EntriesPage(entries: result)
    }

    func filters() async throws -> [SourceFilter] {
        [
            .select(id: "type", name: "Type", options: [
                FilterOption(id: "", name: "All comics (title search)"), FilterOption(id: "manga", name: "Manga"), FilterOption(id: "one-shot", name: "One-shot"),
                FilterOption(id: "manhua", name: "Manhua"), FilterOption(id: "oel", name: "Original English"),
                FilterOption(id: "doujinshi", name: "Doujinshi")
            ], defaultOption: "manga"),
            .select(id: "status", name: "Status", options: [
                FilterOption(id: "", name: "All"), FilterOption(id: "publishing", name: "Publishing"),
                FilterOption(id: "finished", name: "Finished"), FilterOption(id: "on hiatus", name: "On hiatus"),
                FilterOption(id: "discontinued", name: "Discontinued")
            ], defaultOption: "")
        ]
    }

    func search(query: String, page: Int, filters: FilterState) async throws -> EntriesPage {
        guard page > 0 else { return EntriesPage(entries: []) }
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let type: String
        if case .option(let selected) = filters["type"],
           ["manga", "one-shot", "manhua", "oel", "doujinshi"].contains(selected) { type = selected }
        else {
            // A blank search requires a type, but a title search can cover all comic types.
            type = title.isEmpty ? "manga" : ""
        }
        let status: String
        if case .option(let selected) = filters["status"] { status = selected }
        else { status = "" }
        #if LNREADER_BLOOD
        guard let path = BloodCatalogRoutes.path(.mangaPillSearch, page: page, query: title, type: type, status: status)
        else { throw SourceError.parseFailed("MangaPill catalog URL") }
        #else
        let path = "/search?q=\(title.queryEscaped)&type=\(type.queryEscaped)&status=\(status.queryEscaped)&page=\(page)"
        #endif
        let document = try await load(path)
        guard try document.select("form[action=/search]").first() != nil else {
            throw SourceError.parseFailed("MangaPill search form")
        }
        let entries = try cards(document)
        let hasNext = try document.select("a[href^=/search?]").array().contains { a in
            let url = URLComponents(string: try a.attr("href"))
            return url?.queryItems?.contains(URLQueryItem(name: "page", value: String(page + 1))) == true
        }
        return EntriesPage(entries: entries, hasNextPage: hasNext)
    }

    private func cards(_ root: Element) throws -> [SourceEntry] {
        var seen = Set<String>(), entries: [SourceEntry] = []
        for anchor in try root.select("a.relative.block[href^=/manga/]").array() {
            guard let url = entryPath(try anchor.attr("href")),
                  let card = anchor.parent(),
                  let title = card.firstText("a[href^=/manga/] div.font-black"),
                  !title.isEmpty else { continue }
            let cover = anchor.firstAttr("img[data-src]", "abs:data-src")
            let badges = try card.select("div.flex.flex-wrap.gap-1").first()?.select("> div").array().map { try $0.text() } ?? []
            if badges.first == "novel" || badges.first == "manhwa" { continue }
            guard seen.insert(url).inserted else { continue }
            let genres = try card.select("div.flex.flex-wrap.gap-1").array().dropFirst()
                .flatMap { try $0.select("> div").array().map { try $0.text() } }
            entries.append(SourceEntry(sourceKey: key, kind: kind, url: url, title: title,
                                       thumbnailURL: cover, genres: genres, status: EntryStatus.parse(badges.last)))
        }
        return entries
    }

    func webURL(_ entryURL: String) -> URL? {
        guard let path = entryPath(entryURL) else { return nil }
        return URL(string: path, relativeTo: homepage)?.absoluteURL
    }

    func details(_ entry: SourceEntry) async throws -> SourceEntry {
        guard let path = entryPath(entry.url) else { throw SourceError.entryNotFound(entry.url) }
        let document = try await load(path)
        guard let title = document.firstText("h1"), !title.isEmpty else {
            throw SourceError.parseFailed("MangaPill title")
        }
        let type = try metadata(document, label: "Type")
        guard type != "novel", type != "manhwa" else { throw SourceError.notSupported("this MangaPill format") }
        let status = try metadata(document, label: "Status")
        let year = try metadata(document, label: "Year")
        let cover = document.firstAttr("img.lazy.absolute[data-src]", "abs:data-src")
        var parts = [document.firstText("p.text--secondary")]
        if let year { parts.append("Year: " + year) }
        parts.append("Source: MangaPill")
        return SourceEntry(sourceKey: key, kind: kind, url: path, title: title,
                           thumbnailURL: cover ?? entry.thumbnailURL,
                           description: parts.compactMap { $0 }.joined(separator: "\n\n"),
                           genres: try document.select("a[href^=/search?genre=]").array().map { try $0.text() },
                           status: EntryStatus.parse(status))
    }

    private func metadata(_ document: Document, label: String) throws -> String? {
        try document.select("label").array().first(where: { try $0.text() == label })?.nextElementSibling()?.text()
    }

    func chapters(_ entry: SourceEntry) async throws -> [SourceChapter] {
        guard let path = entryPath(entry.url) else { throw SourceError.entryNotFound(entry.url) }
        let document = try await load(path)
        guard document.firstText("h1") != nil else { throw SourceError.parseFailed("MangaPill title") }
        let id = path.split(separator: "/")[1]
        var seen = Set<String>(), result: [SourceChapter] = []
        for anchor in try document.select("#chapters a[href^=/chapters/]").array().reversed() {
            guard let url = chapterPath(try anchor.attr("href")),
                  url.split(separator: "/")[1].hasPrefix(id + "-"),
                  seen.insert(url).inserted else { continue }
            let name = try anchor.text()
            let number = name.hasPrefix("Chapter ") ? Double(name.dropFirst("Chapter ".count)) : nil
            result.append(SourceChapter(url: url, name: name, chapterNumber: number ?? -1))
        }
        return result
    }

    func pages(_ chapter: SourceChapter) async throws -> [SourcePage] {
        guard let path = chapterPath(chapter.url) else { throw SourceError.entryNotFound(chapter.url) }
        let document = try await load(path)
        let images = try document.select("img.js-page").array()
        let urls = try images.map { image -> String in
            // Only accept the URLs explicitly supplied by the ordinary public reader.
            let value = try image.absUrl("data-src").isEmpty ? image.absUrl("src") : image.absUrl("data-src")
            guard let url = URL(string: value), url.scheme == "https", url.host != nil else {
                throw SourceError.parseFailed("MangaPill page image URL")
            }
            return value
        }
        guard !urls.isEmpty else { throw SourceError.emptyResponse("MangaPill chapter pages") }
        guard Set(urls).count == urls.count else { throw SourceError.parseFailed("duplicate MangaPill page images") }
        let referer = URL(string: path, relativeTo: homepage)?.absoluteURL.absoluteString ?? "https://mangapill.com/"
        return urls.enumerated().map { SourcePage(index: $0.offset, url: $0.element, headers: ["Referer": referer]) }
    }

    private func entryPath(_ raw: String) -> String? { path(raw, prefix: "manga") }
    private func chapterPath(_ raw: String) -> String? { path(raw, prefix: "chapters") }
    private func path(_ raw: String, prefix: String) -> String? {
        guard let url = URL(string: raw, relativeTo: homepage)?.absoluteURL,
              url.scheme == "https", url.host == homepage?.host,
              url.pathComponents.count == 4, url.pathComponents[1] == prefix else { return nil }
        return url.path
    }
}
