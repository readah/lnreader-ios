// MasonrySource.swift - the `masonry` multisrc family (MetArt Hunter and its siblings).
//
// Port of keiyoushi's `lib-multisrc/masonry`. Every site in the family shares one layout: a
// gallery grid on the home, archive and updates pages; one "Gallery" chapter per entry; and the
// full-size images as `.list-gallery` links pointing at the site's CDN.
//
// One configured class rather than a base class plus subclasses, so a sibling site is a single
// entry in `NativeSources.all()`.

import Foundation
import SwiftSoup

final class MasonrySource: MangaSource {

    let key: String
    let kind = ContentKind.manga
    let name: String
    let lang = "all"
    let iconAsset: String?
    let isAdult = true
    let supportsLatest = true
    let filtersAreRemote = true

    func filtersAreComplete(_ filters: [SourceFilter]) -> Bool {
        filters.contains { $0.id == "tag" }
    }

    private let site: SiteClient

    var homepage: URL? { URL(string: site.baseURL) }

    init(id: String, name: String, baseURL: String, iconAsset: String? = nil) {
        let builtinKey = SourceKey.makeBuiltin(id: id)
        self.key = builtinKey
        self.name = name
        self.iconAsset = iconAsset
        self.site = SiteClient(sourceKey: builtinKey, baseURL: baseURL)
    }

    // MARK: Filters

    private static let orderOptions = [
        FilterOption(id: "0", name: "Any Order"),
        FilterOption(id: "popular", name: "Popular"),
        FilterOption(id: "newest", name: "Newest"),
    ]

    private static let qualityOptions = [
        FilterOption(id: "0", name: "All Quality"),
        FilterOption(id: "hd", name: "HD"),
    ]

    private static let gridPageSize = 20

    func filters() async throws -> [SourceFilter] {
        var result: [SourceFilter] = [
            .select(
                id: "order", name: "Order",
                options: Self.orderOptions, defaultOption: "0"
            ),
            .select(
                id: "quality", name: "Quality",
                options: Self.qualityOptions, defaultOption: "0"
            ),
        ]
        // The tag list is site data. A failed fetch leaves the order and quality filters usable.
        if let document = try? await site.html("/sort/newest/"),
           let tags = Self.tagOptions(in: document) {
            result.append(.multiSelect(
                id: "tag", name: "Tags",
                options: tags, defaultSelection: []
            ))
        }
        return result
    }

    private static func tagOptions(in document: Document) -> [FilterOption]? {
        guard let labels = try? document.select("#filter-a section[data-slot=tags] label") else { return nil }
        let options = labels.compactMap { label -> FilterOption? in
            guard let value = try? label.select("input").attr("value"), !value.isEmpty else {
                return nil
            }
            let name = ((try? label.select(".txt").text()) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return FilterOption(id: value, name: name.isEmpty ? value : name)
        }
        return options.isEmpty ? nil : options
    }

    // MARK: Browsing

    func popular(page: Int, filters: FilterState) async throws -> EntriesPage {
        try await gridPage(page: page, content: "updates", sort: "trending")
    }

    func latest(page: Int, filters: FilterState) async throws -> EntriesPage {
        try await gridPage(page: page, content: "updates", sort: "newest")
    }

    func search(query: String, page: Int, filters: FilterState) async throws -> EntriesPage {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return try await searchListing("/search/post/\(Self.pathSegment(trimmed))/mpage/\(page)/")
        }

        let order = Self.optionID("order", in: filters, fallback: "0")
        let quality = Self.optionID("quality", in: filters, fallback: "0")
        let tags = Self.selectedTags(in: filters)
        let label = tags.isEmpty ? "0" : tags.joined(separator: "+")
        // Same field order as the site's filter panel.
        let payload = GridFilter(content: "pix", quality: quality, label: label, ord: order)
        let encoded = (try? JSONEncoder().encode(payload)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        return try await gridPage(page: page, content: encoded, sort: "filter")
    }

    private struct GridFilter: Encodable {
        let content: String
        let quality: String
        let label: String
        let ord: String
    }

    private static func optionID(_ id: String, in filters: FilterState, fallback: String) -> String {
        if case .option(let value)? = filters[id], !value.isEmpty { return value }
        return fallback
    }

    private static func selectedTags(in filters: FilterState) -> [String] {
        if case .options(let values)? = filters["tag"] { return values.sorted() }
        if case .option(let value)? = filters["tag"], !value.isEmpty { return [value] }
        return []
    }

    /// One path segment, so a tag or query containing `/` cannot add a level.
    private static func pathSegment(_ value: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    private func gridPage(page: Int, content: String, sort: String) async throws -> EntriesPage {
        let query = [
            ("content", content),
            ("sort", sort),
            ("mpage", String(page)),
        ].map { "\($0.0)=\($0.1.queryEscaped)" }.joined(separator: "&")
        let document = try await site.html("/gridapi/?" + query)
        let figures = (try? document.select("figure")) ?? Elements()
        let entries = figures.array().compactMap { figure -> SourceEntry? in
            if (try? figure.select(".icon-play").isEmpty()) == false { return nil }
            return Self.entry(from: figure, sourceKey: key, kind: kind, site: site)
        }
        return EntriesPage(entries: entries, hasNextPage: figures.size() >= Self.gridPageSize)
    }

    private func searchListing(_ path: String) async throws -> EntriesPage {
        let document = try await site.html(path)
        let hasNext = ((try? document.select(".pagination-a li.next"))?.isEmpty == false)
        let selector = ".list-gallery:not(.static) figure:not(:has(a[href*=/video/]))"
        let figures = (try? document.select(selector)) ?? Elements()
        let entries = figures.array().compactMap {
            Self.entry(from: $0, sourceKey: key, kind: kind, site: site)
        }
        return EntriesPage(entries: entries, hasNextPage: hasNext)
    }

    private static func entry(
        from figure: Element, sourceKey: String, kind: ContentKind, site: SiteClient
    ) -> SourceEntry? {
        guard let anchors = try? figure.select("a"), let anchor = anchors.first(),
              let href = try? anchor.absUrl("href"), !href.isEmpty else { return nil }
        var title = ((try? anchor.attr("title")) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            title = Self.texts(figure, "a[href*=/model/]").joined(separator: ", ")
        }
        guard !title.isEmpty else { return nil }
        var image: Element?
        if let images = try? figure.select("img") { image = images.first() }
        return SourceEntry(
            sourceKey: sourceKey,
            kind: kind,
            url: href.sourceRelative,
            title: title,
            thumbnailURL: imageURL(image).map(site.absolute)
        )
    }

    /// The first usable image url on an element, in upstream's preference order.
    private static func imageURL(_ image: Element?) -> String? {
        guard let image else { return nil }
        if image.hasAttr("srcset"), let raw = try? image.attr("abs:srcset"), !raw.isEmpty {
            let first = raw.split(separator: " ").first.map(String.init) ?? raw
            if !first.isEmpty { return first }
        }
        for attribute in ["data-cfsrc", "data-src", "data-lazy-src", "src"] {
            guard image.hasAttr(attribute) else { continue }
            if let value = try? image.attr("abs:" + attribute), !value.isEmpty { return value }
        }
        return nil
    }

    // MARK: Details

    func webURL(_ entryURL: String) -> URL? { URL(string: site.absolute(entryURL)) }

    func details(_ entry: SourceEntry) async throws -> SourceEntry {
        let document = try await site.html(entry.url)
        var info: Element?
        if let elements = try? document.select("p.link-btn") { info = elements.first() }

        let models = Self.texts(info, "a[href*=/model/]")
        let genres = Self.texts(info, "a[href*=/tag/]")
        let author = Self.texts(info, "a").first

        return SourceEntry(
            sourceKey: key,
            kind: kind,
            url: entry.url,
            title: entry.title,
            thumbnailURL: entry.thumbnailURL,
            author: author ?? (models.isEmpty ? nil : models.joined(separator: ", ")),
            artist: models.isEmpty ? nil : models.joined(separator: ", "),
            description: document.firstText("#content > p"),
            genres: genres,
            status: .completed
        )
    }

    func chapters(_ entry: SourceEntry) async throws -> [SourceChapter] {
        [SourceChapter(url: entry.url, name: "Gallery", chapterNumber: 1)]
    }

    // MARK: Pages

    func pages(_ chapter: SourceChapter) async throws -> [SourcePage] {
        let document = try await site.html(chapter.url)
        guard let anchors = try? document.select(".list-gallery a[href^=https://cdn.]") else {
            return []
        }
        var pages: [SourcePage] = []
        for anchor in anchors {
            guard let href = try? anchor.absUrl("href"), !href.isEmpty else { continue }
            pages.append(
                SourcePage(
                    index: pages.count, url: href, headers: ["Referer": site.baseURL + "/"]
                )
            )
        }
        return pages
    }

    private static func texts(_ root: Element?, _ selector: String) -> [String] {
        guard let root, let elements = try? root.select(selector) else { return [] }
        return elements.compactMap { try? $0.text() }.filter { !$0.isEmpty }
    }
}
