// MangaFireSource.swift - MangaFire, ported from keiyoushi/extensions-source src/all/mangafire.
//
// The site has a JSON API under `/api/v2/`. Each request uses the current public client signing
// configuration; encrypted responses are decoded by MangaFireVrf.
//
// Urls are source-relative and keep the shape the earlier JS port stored:
// entries `/title/<hid>-<slug>` (or Mihon's `/manga/<slug>.<hid>`), chapters `/chapter/<id>`
// (or `/manga/<slug>/<id>-chapter-<n>-en` under an old-shape entry).

import Foundation
import SwiftSoup

final class MangaFireSource: MangaSource {

    static let mihonID = MihonSourceID.make(name: "MangaFire", lang: "en")

    let key = SourceKey.makeBuiltin(id: "mangafire")
    let kind = ContentKind.manga
    let name = "MangaFire"
    let lang = "en"
    let iconAsset: String? = "MangaFireIcon"
    let supportsLatest = true
    let filtersAreRemote = true
    private let vrf = MangaFireVrf()
    private let filterOptions = MangaFireFilterCache()

    private let langCode = "en"
    private let site = SiteClient(
        sourceKey: SourceKey.makeBuiltin(id: "mangafire"),
        baseURL: "https://mangafire.to",
        headers: ["Accept": "application/json", "Referer": "https://mangafire.to/"]
    )

    var homepage: URL? { URL(string: site.baseURL) }

    // MARK: Browsing

    func popular(page: Int, filters: FilterState) async throws -> EntriesPage {
        try await list([
            ("order[views_30d]", "desc"), ("languages[]", langCode),
            ("page", String(page)), ("limit", "50"),
        ], page: page)
    }

    func latest(page: Int, filters: FilterState) async throws -> EntriesPage {
        try await list([
            ("order[chapter_updated_at]", "desc"), ("languages[]", langCode),
            ("page", String(page)), ("limit", "50"),
        ], page: page)
    }

    func search(query: String, page: Int, filters: FilterState) async throws -> EntriesPage {
        var params: [(String, String)] = []
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { params.append(("keyword", trimmed)) }
        params += [("languages[]", langCode), ("page", String(page)), ("limit", "50")]

        // Selected state is independent of the displayed remote option list. These definitions
        // carry the defaults and supported filter IDs without a second network request.
        for filter in SourceFilter.flatten(Self.filterDefinitions()) {
            guard let selection = filters.value(for: filter) else { continue }
            switch (filter.id, selection) {
            case (Filters.author, .text(let text)):
                let author = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if author.isEmpty { continue }
                guard let tag = try await authorTag(author) else { return EntriesPage(entries: []) }
                params.append((tag.type == "artist" ? "artists[]" : "authors[]", String(tag.id)))
            case (Filters.mode, .option(let mode)):
                params += [("genres_mode", mode), ("theme_mode", mode)]
            case (Filters.sort, .sort(let index, let ascending)):
                if Self.sortFields.indices.contains(index) {
                    let field = Self.sortFields[index].1
                    let asc = ascending != (field == "rank")
                    params.append(("order[\(field)]", asc ? "asc" : "desc"))
                }
            case (Filters.sort, .option(let sort)):
                // Tolerate a previously saved selection from the fixed-direction picker.
                let parts = sort.split(separator: ":").map(String.init)
                if parts.count == 2 { params.append(("order[\(parts[0])]", parts[1])) }
            case (Filters.minChapters, .text(let text)):
                if let value = Int(text.trimmingCharacters(in: .whitespaces)), value > 0 {
                    params.append(("min_chap", String(value)))
                }
            case (Filters.yearFrom, .text(let text)):
                if let value = Int(text.trimmingCharacters(in: .whitespaces)) { params.append(("year_from", String(value))) }
            case (Filters.yearTo, .text(let text)):
                if let value = Int(text.trimmingCharacters(in: .whitespaces)) { params.append(("year_to", String(value))) }
            case (Filters.genres, .exclude(let included, let excluded)):
                params += included.sorted().map { ("genres_in[]", $0) }
                params += excluded.sorted().map { ("genres_ex[]", $0) }
            case (let id, .options(let values)):
                if let param = Self.multiParams[id] { params += values.sorted().map { (param, $0) } }
            default:
                break
            }
        }
        return try await list(params, page: page)
    }

    func filters() async throws -> [SourceFilter] {
        do {
            let options = try await filterOptions.load { [self] in
                let response: FilterOptionsResponse = try await api("/filter-options")
                return response.data
            }
            return Self.filterDefinitions(remote: options)
        } catch {
            let unavailable: Set<String> = [Filters.genres, Filters.themes, Filters.demographics, Filters.mode]
            return Self.filterDefinitions().filter { !unavailable.contains($0.id) }
        }
    }

    func filtersAreComplete(_ filters: [SourceFilter]) -> Bool {
        let ids = Set(filters.compactMap { filter -> String? in
            switch filter {
            case .multiSelect(let id, _, let options, _), .excludable(let id, _, let options, _, _):
                return options.isEmpty ? nil : id
            default: return nil
            }
        })
        return ids.isSuperset(of: [Filters.genres, Filters.themes, Filters.demographics])
    }

    // MARK: Details

    func webURL(_ entryURL: String) -> URL? { URL(string: site.absolute(entryURL)) }

    func details(_ entry: SourceEntry) async throws -> SourceEntry {
        let response: MangaFireDetailsResponse = try await api("/titles/\(Self.hid(of: entry.url))")
        return details(from: response, replacing: entry)
    }

    func details(from response: MangaFireDetailsResponse, replacing entry: SourceEntry) -> SourceEntry {
        let data = response.data
        var genres: [String] = []
        if let type = data.type, !type.isEmpty { genres.append(type.prefix(1).uppercased() + type.dropFirst()) }
        genres += (data.formats ?? []).map(\.name)
        genres += (data.genres ?? []).map(\.name)
            + (data.demographics ?? []).map(\.name)
            + (data.themes ?? []).map(\.name)

        var blocks: [String] = []
        if let synopsis = data.synopsisHtml.map(Self.plainText), !synopsis.isEmpty {
            blocks.append(synopsis)
        }
        var facts: [String] = []
        switch data.type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "manga", "mangá", "манга", "مانجا", "مانغا", "มังงะ": facts.append("Original language: Japanese")
        case "manhwa", "manwha", "манхва", "مانهوا", "มังฮวา": facts.append("Original language: Korean")
        case "manhua", "маньхуа", "مانها", "มังฮัว": facts.append("Original language: Chinese")
        default: break
        }
        let ratings = ["safe": "Everyone", "suggestive": "Teen", "erotica": "Mature", "pornographic": "Adults"]
        if let value = data.contentRating, let rating = ratings[value] { facts.append("Content rating: \(rating)") }
        if let year = data.year, year > 0 { facts.append("Year: \(year)") }
        if let rating = catalogRatingLine(average: data.rating?.average, votes: data.rating?.count) { facts.append(rating) }
        if let follows = data.follows, follows >= 0 { facts.append("Followers: \(follows.formatted())") }
        if !facts.isEmpty { blocks.append(facts.joined(separator: "\n")) }

        let links = (data.links ?? []).compactMap { link -> String? in
            guard let url = link.url.flatMap(URL.init(string:)),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
            let label = link.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return label.isEmpty ? url.absoluteString : "\(label): \(url.absoluteString)"
        }
        if !links.isEmpty { blocks.append(links.joined(separator: "\n")) }
        var seen = Set([data.title.lowercased()])
        let alternatives = (data.altTitles ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        if !alternatives.isEmpty {
            blocks.append("Alternative titles:\n" + alternatives.map { "- \($0)" }.joined(separator: "\n"))
        }
        return SourceEntry(
            sourceKey: key, kind: kind, url: entry.url, title: data.title,
            thumbnailURL: data.poster?.best ?? entry.thumbnailURL,
            author: Self.names(data.authors), artist: Self.names(data.artists),
            description: blocks.isEmpty ? nil : blocks.joined(separator: "\n\n"),
            genres: genres, status: Self.status(data.status)
        )
    }

    func chapters(_ entry: SourceEntry) async throws -> [SourceChapter] {
        let hid = Self.hid(of: entry.url)
        let legacy = entry.url.hasPrefix("/manga/")
        let slugSegments = entry.url.split(separator: "/", omittingEmptySubsequences: false)
        let prefix = "/manga/" + (slugSegments.count > 2 ? String(slugSegments[2]) : "")

        let first: ListResponse<ChapterDTO> = try await api("/titles/\(hid)/chapters", [
            ("language", langCode), ("limit", "200"), ("order", "desc"),
            ("page", "1"), ("with_total", "1"),
        ])
        let lastPage = min(first.meta?.lastPage ?? 1, 50)
        var allItems = first.items
        if lastPage >= 2 {
            let pages: [(Int, [ChapterDTO])] = try await withThrowingTaskGroup(of: (Int, [ChapterDTO]).self) { group in
                for page in 2...lastPage {
                    group.addTask {
                        let response: ListResponse<ChapterDTO> = try await self.api("/titles/\(hid)/chapters", [
                            ("language", self.langCode), ("limit", "200"), ("order", "desc"),
                            ("page", String(page)), ("with_total", "1"),
                        ])
                        return (page, response.items)
                    }
                }
                var collected: [(Int, [ChapterDTO])] = []
                for try await batch in group { collected.append(batch) }
                return collected.sorted { $0.0 < $1.0 }
            }
            for (_, items) in pages { allItems.append(contentsOf: items) }
        }

        return allItems.map { item in
            let number = Self.numberString(item.number)
            // An entry saved under the old shape keeps old-shape chapter urls, so read state
            // restored from a backup still lines up.
            let url = legacy ? "\(prefix)/\(item.id)-chapter-\(number)-\(langCode)" : "/chapter/\(item.id)"
            let subtitle = item.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let title = subtitle.isEmpty ? "Ch. \(number)" : "Ch. \(number) - \(subtitle)"
            return SourceChapter(
                url: url, name: title, chapterNumber: item.number, scanlator: item.type,
                dateUpload: item.createdAt.map { Date(timeIntervalSince1970: $0) }
            )
        }
    }

    func pages(_ chapter: SourceChapter) async throws -> [SourcePage] {
        let segments = chapter.url.split(separator: "/").map(String.init)
        guard let last = segments.last else { throw SourceError.entryNotFound(chapter.url) }
        let path: String
        if segments.contains("volume") {
            path = "/volumes/\(last)"
        } else {
            // The v2 API switched IDs to strings, so don't reject non-numeric IDs.
            let id = last.components(separatedBy: "-chapter-").first ?? last
            guard !id.isEmpty else { throw SourceError.entryNotFound(chapter.url) }
            path = "/chapters/\(id)"
        }
        let response: PagesResponse = try await api(path)
        return response.data.pages.items.enumerated().map { index, page in
            SourcePage(index: index, url: page.url, headers: ["Referer": site.baseURL + "/"])
        }
    }

    // MARK: API

    private func list(_ params: [(String, String)], page: Int) async throws -> EntriesPage {
        let response: ListResponse<TitleDTO> = try await api("/titles", params)
        let meta = response.meta
        let hasNext = meta?.hasNext == true || meta?.lastPage.map { page < $0 } == true
        return EntriesPage(entries: response.items.map(entry), hasNextPage: hasNext)
    }

    private func entry(_ item: TitleDTO) -> SourceEntry {
        let url = "/title/\(item.id)" + (item.slug.map { "-\($0)" } ?? "")
        return SourceEntry(
            sourceKey: key, kind: kind, url: url, title: item.title,
            thumbnailURL: item.poster?.best, status: Self.status(item.status)
        )
    }

    private func authorTag(_ name: String) async throws -> TagResponse.Tag? {
        let response: TagResponse = try await api("/tags", [("keyword", name)])
        return response.data.first { $0.type == "author" || $0.type == "artist" }
    }

    /// GET the v2 endpoint using the site's current public-client request configuration.
    private func api<T: Decodable>(_ path: String, _ params: [(String, String)] = []) async throws -> T {
        let data = try await vrf.request(site: site, path: "/api/v2" + path, params: params)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw HTTPError.decoding(String(describing: error)) }
    }

    // MARK: Mapping

    private static func status(_ value: String?) -> EntryStatus {
        switch value?.lowercased() {
        case "releasing": .ongoing
        case "finished": .completed
        case "discontinued": .cancelled
        case "on_hiatus": .onHiatus
        default: .unknown
        }
    }

    private static func names(_ entities: [EntityDTO]?) -> String? {
        guard let entities, !entities.isEmpty else { return nil }
        return entities.map(\.name).joined(separator: ", ")
    }

    /// `1` for 1.0, `1.5` for 1.5, matching how the site and the old port wrote chapter numbers.
    private static func numberString(_ number: Double) -> String {
        number == number.rounded() && abs(number) < 1e9 ? String(Int(number)) : String(number)
    }

    private static func plainText(_ html: String) -> String {
        var text = html
        for (pattern, replacement) in [("<br\\s*/?>", "\n"), ("</(p|div|li)>", "\n"), ("<[^>]+>", "")] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive])
        }
        text = (try? Entities.unescape(text)) ?? text
        return text.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The title id inside either url shape: `/title/728q1-overgeared`, `/manga/overgeared.728q1`.
    static func hid(of url: String) -> String {
        var last = url.hasSuffix("/") ? String(url.dropLast()) : url
        last = last.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? last
        if let dot = last.lastIndex(of: ".") { return String(last[last.index(after: dot)...]) }
        if let dash = last.firstIndex(of: "-") { return String(last[..<dash]) }
        return last
    }

    // MARK: Filters

    private enum Filters {
        static let rating = "contentRating", types = "types", mode = "genreMode", genres = "genres"
        static let themes = "themes", demographics = "demographics", status = "status", author = "author", yearFrom = "yearFrom"
        static let yearTo = "yearTo", minChapters = "minChapters", sort = "sort"
    }

    /// Multi-select filter id to the query parameter each picked value is sent under.
    private static let multiParams = [
        Filters.rating: "content_ratings[]", Filters.types: "types[]",
        Filters.themes: "theme_ids[]", Filters.demographics: "demographics[]", Filters.status: "statuses[]",
    ]

    private static func options(_ pairs: [(String, String)]) -> [FilterOption] {
        pairs.map { FilterOption(id: $0.1, name: $0.0) }
    }

    private static func filterDefinitions(remote: FilterOptionsDTO? = nil) -> [SourceFilter] { [
        .multiSelect(
            id: Filters.rating, name: "Content rating",
            options: options(["Safe", "Suggestive", "Erotica", "Pornographic"].map { ($0, $0.lowercased()) }),
            defaultSelection: []
        ),
        .separator(id: "sep1"),
        .multiSelect(
            id: Filters.types, name: "Type",
            options: options([("Manga", "manga"), ("Manhwa", "manhwa"), ("Manhua", "manhua"), ("Other", "other")]),
            defaultSelection: []
        ),
        .separator(id: "sep2"),
        .select(
            id: Filters.mode, name: "Genre and theme match mode",
            options: options([("AND", "and"), ("OR", "or")]), defaultOption: "and"
        ),
        .excludable(
            id: Filters.genres, name: "Genres", options: remote?.genres.map(\.option) ?? [],
            defaultIncluded: [], defaultExcluded: []
        ),
        .separator(id: "sep3"),
        .multiSelect(id: Filters.themes, name: "Themes", options: remote?.themes.map(\.option) ?? [], defaultSelection: []),
        .separator(id: "sep4"),
        .multiSelect(id: Filters.demographics, name: "Demographics", options: remote?.demographics.map(\.option) ?? [], defaultSelection: []),
        .multiSelect(
            id: Filters.status, name: "Status",
            options: options([
                ("Releasing", "releasing"), ("Finished", "finished"), ("On Hiatus", "on_hiatus"),
                ("Discontinued", "discontinued"), ("Not Yet Released", "not_yet_released"),
            ]),
            defaultSelection: []
        ),
        .separator(id: "sep5"),
        .text(id: Filters.author, name: "Author / Artist", hint: nil, defaultValue: ""),
        .text(id: Filters.yearFrom, name: "Release year (From)", hint: nil, defaultValue: ""),
        .text(id: Filters.yearTo, name: "Release year (To)", hint: nil, defaultValue: ""),
        .text(id: Filters.minChapters, name: "Minimum chapters", hint: nil, defaultValue: ""),
        .separator(id: "sep6"),
        .sort(id: Filters.sort, name: "Sort by", options: options(sortFields), defaultIndex: 1, defaultAscending: false),
    ] }

    private static let sortFields: [(String, String)] = [
        ("Latest update", "chapter_updated_at"), ("Best match", "relevance"),
        ("Recently added", "created_at"), ("Title", "title"), ("Year", "year"),
        ("Rating", "score"), ("Views 7 days", "views_7d"), ("Views 30 days", "views_30d"),
        ("Views all time", "views_total"), ("Follows", "follows_total"),
        ("Trending", "trending"), ("Rank", "rank"),
    ]
}

// MARK: - DTOs

private struct ListResponse<T: Decodable>: Decodable {
    let items: [T]
    let meta: Meta?

    struct Meta: Decodable {
        let lastPage: Int?
        let hasNext: Bool?
        enum CodingKeys: String, CodingKey { case lastPage = "last_page", hasNext = "has_more" }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decode([T].self, forKey: .data)
        meta = try container.decodeIfPresent(Meta.self, forKey: .meta)
    }

    private enum CodingKeys: String, CodingKey { case data, meta }
}

private struct PosterDTO: Decodable {
    let small: String?, medium: String?, large: String?
    var best: String? { large ?? medium ?? small }
}

private struct EntityDTO: Decodable { let name: String }

private struct TitleDTO: Decodable {
    let id: String
    let slug: String?
    let title: String
    let status: String?
    let poster: PosterDTO?
}

struct MangaFireDetailsResponse: Decodable {
    fileprivate let data: Details

    fileprivate struct Details: Decodable {
        struct Rating: Decodable { let average: Double?, count: Int? }
        struct Link: Decodable { let name: String?, url: String? }
        let contentRating: String?
        let year: Int?
        let follows: Int?
        let rating: Rating?
        let links: [Link]?
        let title: String
        let type: String?
        let status: String?
        let poster: PosterDTO?
        let altTitles: [String]?
        let synopsisHtml: String?
        let authors: [EntityDTO]?
        let artists: [EntityDTO]?
        let formats: [EntityDTO]?
        let genres: [EntityDTO]?
        let demographics: [EntityDTO]?
        let themes: [EntityDTO]?
        enum CodingKeys: String, CodingKey {
            case title, type, status, poster, authors, artists, formats, genres, demographics, themes, year, follows, rating, links
            case contentRating = "content_rating"
            case altTitles = "alt_titles"
            case synopsisHtml = "synopsis_html"
        }
    }
}

private struct ChapterDTO: Decodable {
    let id: String
    let number: Double
    let name: String?
    let createdAt: TimeInterval?
    let type: String?
    enum CodingKeys: String, CodingKey { case id, number, name, type, createdAt = "created_at" }
}

private struct TagResponse: Decodable {
    let data: [Tag]
    struct Tag: Decodable { let id: Int; let type: String }
}

private struct PagesResponse: Decodable {
    let data: Chapter
    struct Chapter: Decodable { let pages: PageList }
    struct PageList: Decodable { let items: [Page] }
    struct Page: Decodable { let url: String }
}


private struct FilterOptionsResponse: Decodable { let data: FilterOptionsDTO }
private struct FilterOptionsDTO: Decodable, Sendable {
    let genres: [Option]
    let themes: [Option]
    let demographics: [Option]
    struct Option: Decodable, Sendable {
        let id: Int
        let name: String
        var option: FilterOption { FilterOption(id: String(id), name: name) }
    }
}

private actor MangaFireFilterCache {
    private var cached: (Date, FilterOptionsDTO)?
    private var pending: Task<FilterOptionsDTO, Error>?
    func load(_ fetch: @escaping @Sendable () async throws -> FilterOptionsDTO) async throws -> FilterOptionsDTO {
        if let cached, Date().timeIntervalSince(cached.0) < 600 { return cached.1 }
        if let pending { return try await pending.value }
        let task = Task { try await fetch() }
        pending = task
        defer { pending = nil }
        let value = try await task.value
        cached = (Date(), value)
        return value
    }
}
