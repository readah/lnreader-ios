// Source catalog service adapter, with the existing Blood paging cursor.
// No Swift view owns a catalogue screen, query, selection or presentation.
import Foundation

extension BloodBrowseBridge {
    func loadCatalog(sourceID: UInt64, request: BrowseWireRequest) {
        catalogTask?.cancel()
        activePage = nil
        catalogSource = sourceID
        catalogRequest = request
        listing.submit(request.query.isEmpty ? nil : request.query)
        let revision = listing.revision
        publishCatalog()
        guard let source = source(id: sourceID) else {
            listing.firstPageFailed(revision, message: "This source is no longer available.")
            publishCatalog()
            return
        }
        let state = filterState(for: request, sourceID: sourceID)
        let definitionsForRequest = filterSource == sourceID ? definitions : []
        catalogTask = Task { [weak self] in
            guard let self else { return }
            do {
                let page = try await Self.fetchPage(
                    1, from: source, request: request, state: state, definitions: definitionsForRequest)
                try Task.checkCancellation()
                guard catalogSource == sourceID, catalogRequest?.generation == request.generation,
                      listing.revision == revision else { return }
                var seen = Set<String>()
                listing.firstPage(revision, entries: page.entries.filter { seen.insert($0.id).inserted },
                                  hasMore: page.hasNextPage)
            } catch {
                guard !Task.isCancelled, catalogSource == sourceID,
                      catalogRequest?.generation == request.generation, listing.revision == revision else { return }
                listing.firstPageFailed(revision, message: error.localizedDescription)
            }
            publishCatalog()
        }
    }

    func appendCatalog(sourceID: UInt64, request: BrowseWireRequest) {
        guard sourceID == catalogSource, let active = catalogRequest,
              request.generation == active.generation, let source = source(id: sourceID),
              let page = listing.claimPage(retry: request.retry) else {
            // An obsolete or rejected append must not strand the Blood spinner.
            publishCatalog()
            return
        }
        activePage = page
        let state = filterState(for: active, sourceID: sourceID)
        let definitionsForRequest = filterSource == sourceID ? definitions : []
        publishCatalog()
        catalogTask = Task { [weak self] in
            guard let self else { return }
            do {
                let next = try await Self.fetchPage(
                    page.number, from: source, request: active, state: state, definitions: definitionsForRequest)
                try Task.checkCancellation()
                guard catalogSource == sourceID, catalogRequest?.generation == active.generation,
                      activePage == page else { return }
                var seen = Set(listing.entries.map(\.id))
                let fresh = next.entries.filter { seen.insert($0.id).inserted }
                if fresh.isEmpty, !next.entries.isEmpty, next.hasNextPage {
                    listing.finish(page, failed: true, message: "The source repeated the previous page.")
                } else {
                    listing.append(page, entries: fresh, hasMore: next.hasNextPage)
                }
            } catch {
                guard catalogSource == sourceID, catalogRequest?.generation == active.generation,
                      activePage == page else { return }
                listing.finish(page, failed: !Task.isCancelled, message: error.localizedDescription)
            }
            guard activePage == page else { return }
            activePage = nil
            publishCatalog()
        }
    }

    func publishCatalog() {
        guard let request = catalogRequest else { return }
        let saved = libraryIdentityMap()
        let sourceName = source(id: catalogSource)?.name ?? ""
        let rows = listing.entries.map { entry in
            let metadata = [sourceName, entry.author].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            return BrowseWireRow(id: bookID(entry, saved: saved[entry.id]), title: saved[entry.id]?.displayTitle ?? entry.title, subtitle: metadata,
                cover: (saved[entry.id]?.displayThumbnailURL ?? entry.thumbnailURL) != nil, owned: saved[entry.id] != nil)
        }
        host.send("browse.catalog", BrowseWireData(part: "catalog", source: catalogSource, generation: request.generation,
            rows: rows, busy: listing.phase == .loading || listing.isAppending,
            hasMore: listing.hasMore, error: listing.appendError ?? (listing.phase == .failed
                ? listing.error ?? "The source did not answer." : "")))
    }

    private nonisolated static func fetchPage(_ page: Int, from source: any CatalogSource,
        request: BrowseWireRequest, state: FilterState, definitions: [SourceFilter]) async throws -> EntriesPage {
        let listing = CatalogListing(rawValue: request.listing) ?? .popular
        let route = listing.route(query: request.query.isEmpty ? nil : request.query,
            modifiedFilters: state.isModified(for: definitions), filtersApplyToPopular: source.filtersApplyToPopular,
            supportsLatest: source.supportsLatest)
        switch route {
        case .search(let term): return try await source.search(query: term, page: page, filters: state)
        case .filteredPopular: return try await source.popular(page: page, filters: state)
        case .popular: return try await source.popular(page: page, filters: FilterState())
        case .latest: return try await source.latest(page: page, filters: FilterState())
        }
    }

    func loadFilters(sourceID: UInt64) {
        filterTask?.cancel()
        filterEpoch &+= 1
        let epoch = filterEpoch
        filterSource = sourceID
        definitions = []
        filterDefinitionsByID = [:]
        filterIDsByKey = [:]
        filterReady = false
        filterBusy = true
        filterStatus = ""
        filterFetchedAt = nil
        guard let source = source(id: sourceID) else {
            filterReady = true
            filterBusy = false
            publishFilters()
            return
        }
        if source.filtersAreRemote, let stored = SourceFilterStore.load(sourceKey: source.key) {
            definitions = stored.filters
            filterFetchedAt = stored.fetchedAt
            filterReady = true
            filterBusy = false
            publishFilters()
            if stored.isStale { refreshFilters(sourceID: sourceID) }
            return
        }
        publishFilters()
        filterTask = Task { [weak self] in
            let result = try? await source.filters()
            guard let self, !Task.isCancelled, filterEpoch == epoch, filterSource == sourceID else { return }
            let loaded = result ?? []
            definitions = loaded
            filterReady = true
            filterBusy = false
            if source.filtersAreRemote, source.filtersAreComplete(loaded) {
                filterFetchedAt = SourceFilterStore.save(loaded, sourceKey: source.key)?.fetchedAt
            } else if result == nil {
                filterStatus = "Could not load filters."
            }
            publishFilters()
        }
    }

    func refreshFilters(sourceID: UInt64) {
        guard sourceID == filterSource, let source = source(id: sourceID),
              source.filtersAreRemote, !filterBusy else { publishFilters(); return }
        filterTask?.cancel()
        filterEpoch &+= 1
        let epoch = filterEpoch
        filterBusy = true
        filterStatus = "Refreshing filter lists…"
        publishFilters()
        filterTask = Task { [weak self] in
            let loaded = (try? await source.filters()) ?? []
            guard let self, !Task.isCancelled, filterEpoch == epoch, filterSource == sourceID else { return }
            filterBusy = false
            guard source.filtersAreComplete(loaded) else {
                filterStatus = "Couldn't refresh. Showing the last saved lists."
                publishFilters()
                return
            }
            definitions = loaded
            filterFetchedAt = SourceFilterStore.save(loaded, sourceKey: source.key)?.fetchedAt
            filterStatus = ""
            publishFilters()
        }
    }

    func publishFilters() {
        let wire = makeFilterWire(definitions)
        let remote = source(id: filterSource)?.filtersAreRemote == true
        let status: String
        if filterStatus.isEmpty, let fetched = filterFetchedAt {
            status = "Lists updated \(fetched.formatted(.relative(presentation: .named)))."
        } else { status = filterStatus }
        host.send("browse.filters", BrowseWireData(part: "filters", source: filterSource, busy: filterBusy, filters: wire,
            filterReady: filterReady, filterRemote: remote, filterStatus: status))
    }
}
