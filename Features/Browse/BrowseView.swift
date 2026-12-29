// Browse's Apple adapter. The retained Blood domain owns the screens, routes,
// drafts, selections, and controls; this file only projects registered sources
// and persistent records, translates requests, and activates platform services.
import Foundation
import SwiftData

struct BrowseWireSource: Encodable {
    let id: UInt64
    let name: String
    let kind: String
    let detail: String
    var cover = false
    var saved = 0
    var latest = false
    var website = false
    var login = false
}

struct BrowseWireRow: Encodable {
    let id: UInt64
    let title: String
    var subtitle = ""
    var cover = false
    var showsTitle = true
    var supportsOptions = false
    var owned = false
}

struct BrowseWireOption: Encodable {
    let key: String
    let title: String
}

struct BrowseWireValue: Codable, Equatable {
    let field: UInt64
    var text = ""
    var selected: [String] = []
    var excluded: [String] = []
    var checked = false
    var tri = 0
    var index = 0
    var ascending = false
}

struct BrowseWireFilter: Encodable {
    let id: UInt64
    let title: String
    var kind: String
    var hint = ""
    var options: [BrowseWireOption] = []
    var initial: BrowseWireValue
}

struct BrowseWireRequest: Decodable {
    let generation: UInt64
    let query: String
    let listing: String
    let values: [BrowseWireValue]
    let retry: Bool
}

struct BrowseWireData: Encodable {
    let part: String
    var source: UInt64 = 0
    var generation: UInt64 = 0
    var sources: [BrowseWireSource] = []
    var kind = "novel"
    var compact = false
    var display = DisplayMode.comfortable.rawValue
    var columns = 0
    var rows: [BrowseWireRow] = []
    var busy = false
    var hasMore = false
    var error = ""
    var filters: [BrowseWireFilter] = []
    var filterReady = false
    var filterRemote = false
    var filterStatus = ""
    var eligible = 0
    var failures: [BrowseWireRow] = []
    var migration: BrowseMigrationWireData?
}

@MainActor
final class BloodBrowseBridge {
    unowned let host: BloodAppHost
    private var sourceByID: [UInt64: String] = [:]
    private var idBySource: [String: UInt64] = [:]
    private static let sourceNamespace: UInt64 = 0x4000_0000_0000_0000

    // Provider catalog cursor and asynchronous services. Every provider entry
    // retains its original source key and source-relative URL.
    var catalogSource: UInt64 = 0
    var catalogRequest: BrowseWireRequest?
    var listing = SourceListingRequest<SourceEntry>()
    var catalogTask: Task<Void, Never>?
    var activePage: SourceListingRequest<SourceEntry>.Page?
    var definitions: [SourceFilter] = []
    var filterSource: UInt64 = 0
    var filterEpoch: UInt64 = 0
    var filterTask: Task<Void, Never>?
    var filterDefinitionsByID: [UInt64: SourceFilter] = [:]
    var filterIDsByKey: [String: UInt64] = [:]
    var filterReady = false
    var filterBusy = false
    var filterStatus = ""
    var filterFetchedAt: Date?

    struct GlobalReport: Sendable {
        let sourceKey: String
        let entries: [SourceEntry]
        let failure: String?
    }
    var globalTask: Task<Void, Never>?
    var globalRequest: BrowseWireRequest?
    var globalReports: [String: GlobalReport] = [:]
    var globalBusy = false
    var globalSources: [any CatalogSource] = []

    // Source and single-entry migration share the existing paced, authoritative
    // migration service. UI choices are Blood values, applied only on commands.
    var migrationEpoch: UInt64 = 0
    var migrationOrigin: (String, UInt64)?
    var migrationKey = ""
    var migrationKind: ContentKind = .novel
    var migrationModel: BulkMigrationModel?
    var migrationTask: Task<Void, Never>?
    var migrationSearchTask: Task<Void, Never>?
    var migrationSearchEpoch: UInt64 = 0
    var migrationChoiceFor: UInt64 = 0
    var migrationChoices: [UInt64: MigrationCandidate] = [:]
    var migrationChoiceOrder: [UInt64] = []
    var migrationSearchBusy = false
    var migrationSearchError = ""
    var migrationLastSearch: BrowseMigrationWireRequest?
    var migrationNeedsSearch = false
    var migrationPreviewTask: Task<Void, Never>?
    var migrationPreviewBusy = false
    var migrationPreviewError = ""
    var migrationPrepared: (candidateID: String, details: SourceEntry, chapters: [SourceChapter])?
    var migrationNewEntry: UInt64 = 0

    init(host: BloodAppHost) {
        self.host = host
    }

    func handle(_ command: BloodCommand) {
        switch command.action {
        case "browse.route":
            routeChanged(kind: command.value, id: command.id)
        case "browse.preference.kind":
            guard command.value == "novel" || command.value == "manga" else { return }
            UserDefaults.standard.set(command.value == "novel" ? "novels" : "manga", forKey: "browse.kind")
        case "browse.preference.compact":
            UserDefaults.standard.set(command.value == "true", forKey: "browse.compactSources")
        case "browse.preference.display":
            guard DisplayMode(rawValue: command.value) != nil else { return }
            UserDefaults.standard.set(command.value, forKey: "general.defaultDisplayMode")
            host.refresh()
        case "browse.preference.columns":
            guard let count = Int(command.value), count == LibraryGridColumns.automatic || LibraryGridColumns.range.contains(count) else { return }
            UserDefaults.standard.set(count, forKey: LibraryGridColumns.key)
            host.refresh()
        case "browse.catalog.load":
            guard let request: BrowseWireRequest = decode(command.value) else { return }
            loadCatalog(sourceID: command.id, request: request)
        case "browse.catalog.next":
            guard let request: BrowseWireRequest = decode(command.value) else { return }
            appendCatalog(sourceID: command.id, request: request)
        case "browse.filters.load":
            loadFilters(sourceID: command.id)
        case "browse.filters.refresh":
            refreshFilters(sourceID: command.id)
        case "browse.catalog.website":
            guard let source = source(id: command.id), let url = source.homepage else { return }
            host.openWebsite(url, title: source.name)
        case "browse.catalog.login":
            guard let source = source(id: command.id),
                  let site = CommentSite.site(for: SourceKey.identifier(from: source.key)) else { return }
            let original = command.id
            host.login(site: site) { [weak self] in
                guard let self, catalogSource == original, let request = catalogRequest else { return }
                loadCatalog(sourceID: original, request: request)
            }
        case "browse.global.search":
            guard let request: BrowseWireRequest = decode(command.value) else { return }
            searchGlobally(request)
        default:
            handleMigration(command)
        }
    }

    func refresh() {
        publishDirectory()
        if catalogRequest != nil { publishCatalog() }
        if globalRequest != nil { publishGlobal() }
        if migrationModel != nil { publishMigration() }
    }

    private func routeChanged(kind: String, id: UInt64) {
        switch kind {
        case "browse-migrate-source", "browse-migrate-entry":
            if migrationOrigin?.0 != kind || migrationOrigin?.1 != id {
                startMigration(kind: kind, id: id)
            } else { publishMigration() }
        case "browse-migration-choices":
            resumeMigrationChoiceSearch()
            publishMigration()
        case "browse-migration-review", "browse-migration-destinations", "browse-migration-options":
            publishMigration()
        case "browse":
            clearMigrationIfIdle()
            publishDirectory()
        case "source":
            clearMigrationIfIdle()
            publishDirectory()
            if catalogSource == id { publishCatalog() }
        case "global-search":
            publishDirectory()
        default:
            break
        }
    }

    func decode<T: Decodable>(_ text: String) -> T? {
        try? JSONDecoder().decode(T.self, from: Data(text.utf8))
    }

    func sourceID(_ key: String) -> UInt64 {
        if let id = idBySource[key] { return id }
        let id = Self.sourceNamespace + UInt64(idBySource.count) + 1
        idBySource[key] = id
        sourceByID[id] = key
        return id
    }

    func source(id: UInt64) -> (any CatalogSource)? {
        guard let key = sourceByID[id] else { return nil }
        return host.sourceManager.source(forKey: key)
    }

    func libraryEntries() -> [Entry] {
        (try? host.modelContext.fetch(FetchDescriptor<Entry>(predicate: #Predicate<Entry> { $0.inLibrary }))) ?? []
    }

    func bookID(_ entry: SourceEntry, saved: Entry? = nil) -> UInt64 {
        let id = host.bookID(sourceKey: entry.sourceKey, path: entry.url, title: saved?.displayTitle ?? entry.title, kind: entry.kind)
        // The same opaque book may also be mounted on the library shelf. Never
        // overwrite its custom artwork with the provider's thumbnail.
        host.cover(id: id, url: saved?.displayThumbnailURL ?? entry.thumbnailURL, asset: nil)
        return id
    }

    func libraryIdentityMap() -> [String: Entry] {
        Dictionary(libraryEntries().map { ("\($0.sourceKey)::\($0.url)", $0) },
                   uniquingKeysWith: { first, _ in first })
    }

    func bookID(_ entry: Entry) -> UInt64 {
        let id = host.bookID(sourceKey: entry.sourceKey, path: entry.url, title: entry.displayTitle, kind: entry.kind)
        host.cover(id: id, url: entry.displayThumbnailURL, asset: nil)
        return id
    }

    func wireSource(_ source: any CatalogSource, saved: Int = 0) -> BrowseWireSource {
        let id = sourceID(source.key)
        host.cover(id: id, url: source.iconURL, asset: source.iconAsset)
        var detail = [source.kind.displayName]
        if !source.lang.isEmpty { detail.append(source.lang.uppercased()) }
        if source.isAdult { detail.append("18+") }
        if !source.supportsLatest { detail.append("Popular only") }
        detail.append("\(saved) in library")
        return BrowseWireSource(id: id, name: source.name, kind: source.kind.rawValue, detail: detail.joined(separator: " · "),
            cover: source.iconURL != nil || source.iconAsset != nil, saved: saved, latest: source.supportsLatest,
            website: source.homepage != nil, login: CommentSite.site(for: SourceKey.identifier(from: source.key)) != nil)
    }

    func publishDirectory() {
        let counts = Dictionary(grouping: libraryEntries(), by: \.sourceKey).mapValues(\.count)
        let sources = host.sourceManager.allSources.map { wireSource($0, saved: counts[$0.key, default: 0]) }
        let defaults = UserDefaults.standard
        host.send("browse.directory", BrowseWireData(part: "directory", sources: sources,
            kind: defaults.string(forKey: "browse.kind") == "manga" ? "manga" : "novel",
            compact: defaults.bool(forKey: "browse.compactSources"),
            display: defaults.string(forKey: "general.defaultDisplayMode") ?? DisplayMode.comfortable.rawValue,
            columns: max(0, defaults.integer(forKey: LibraryGridColumns.key))))
    }
}
