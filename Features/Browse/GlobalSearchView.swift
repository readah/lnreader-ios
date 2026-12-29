// Bounded global search service over the same discoverable source registry.
// Blood owns search scope, drafts, result display, failures and retry controls.
import Foundation

extension BloodBrowseBridge {
    func searchGlobally(_ request: BrowseWireRequest) {
        guard let kind = ContentKind(rawValue: request.listing) else { return }
        globalTask?.cancel()
        let previous = globalRequest
        globalRequest = request
        let retry = request.retry && previous?.query == request.query && previous?.listing == request.listing
        if retry {
            globalReports = globalReports.filter { $0.value.failure == nil }
        } else {
            globalReports = [:]
        }
        globalSources = host.sourceManager.sources(of: kind)
        globalBusy = !request.query.isEmpty
        publishGlobal()
        guard globalBusy else { return }
        let pending = globalSources.filter { globalReports[$0.key] == nil }
        globalTask = Task { [weak self] in
            await withTaskGroup(of: GlobalReport.self) { group in
                var next = pending.makeIterator()
                for _ in 0..<min(3, pending.count) {
                    if let source = next.next() { group.addTask { await Self.fetchGlobal(source, query: request.query) } }
                }
                while let report = await group.next() {
                    guard let self, !Task.isCancelled, self.globalRequest?.generation == request.generation else {
                        group.cancelAll()
                        return
                    }
                    self.globalReports[report.sourceKey] = report
                    self.publishGlobal()
                    if let source = next.next() { group.addTask { await Self.fetchGlobal(source, query: request.query) } }
                }
            }
            guard let self, !Task.isCancelled, self.globalRequest?.generation == request.generation else { return }
            globalBusy = false
            publishGlobal()
        }
    }

    func publishGlobal() {
        guard let request = globalRequest else { return }
        var seen = Set<String>()
        let saved = libraryIdentityMap()
        let rows: [BrowseWireRow] = globalSources.flatMap { source in
            (globalReports[source.key]?.entries ?? []).compactMap { entry in
                guard seen.insert(entry.id).inserted else { return nil }
                return BrowseWireRow(id: bookID(entry, saved: saved[entry.id]), title: saved[entry.id]?.displayTitle ?? entry.title, subtitle: source.name,
                    cover: (saved[entry.id]?.displayThumbnailURL ?? entry.thumbnailURL) != nil, owned: saved[entry.id] != nil)
            }
        }
        let failures = globalSources.compactMap { source -> BrowseWireRow? in
            guard let failure = globalReports[source.key]?.failure else { return nil }
            return BrowseWireRow(id: sourceID(source.key), title: source.name, subtitle: failure)
        }
        host.send("browse.global", BrowseWireData(part: "global", generation: request.generation, rows: rows,
            busy: globalBusy, eligible: globalSources.count, failures: failures))
    }

    private nonisolated static func fetchGlobal(_ source: any CatalogSource, query: String) async -> GlobalReport {
        do {
            let page = try await source.search(query: query, page: 1, filters: FilterState())
            return GlobalReport(sourceKey: source.key, entries: page.entries, failure: nil)
        } catch {
            return GlobalReport(sourceKey: source.key, entries: [], failure: error.localizedDescription)
        }
    }
}
