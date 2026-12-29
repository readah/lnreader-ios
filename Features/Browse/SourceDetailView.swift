// SourceDetailView.swift
// Browse one source with search and pagination.
//
// Talks to the v2 source layer: the source key only identifies which source to ask for,
// everything else goes through `CatalogSource`.

import SwiftData
import SwiftUI

struct SourceDetailView: View {
    let sourceKey: String
    let title: String
    @Environment(SourceManager.self) private var sourceManager

    private var entries: [SourceEntry] { listingRequest.entries }
    @Query private var savedEntries: [Entry]
    @State private var searchText = ""
    @State private var listing = CatalogListing.popular

    init(sourceKey: String, title: String) {
        self.sourceKey = sourceKey
        self.title = title
        _savedEntries = Query(filter: #Predicate<Entry> { $0.inLibrary && $0.sourceKey == sourceKey })
    }

    @State private var listingRequest = SourceListingRequest<SourceEntry>()
    @State private var catalogHandles = BloodCatalogHandles()
    @State private var openEntry: SourceEntry?
    @State private var activePage: SourceListingRequest<SourceEntry>.Page?

    @State private var filterDefinitions: [SourceFilter] = []
    @State private var filtersLoaded = false
    @State private var filtersFetchedAt: Date?
    @State private var isRefreshingFilters = false
    @State private var filterRefreshFailed = false
    @State private var filterState = FilterState()
    @State private var showFilters = false
    @State private var showWebsite = false
    @State private var showDisplay = false
    @State private var showLogin = false

    @AppStorage("general.defaultDisplayMode") private var displayMode = DisplayMode.comfortable
    @AppStorage(LibraryGridColumns.key) private var columnCount = LibraryGridColumns.automatic

    private var source: (any CatalogSource)? { sourceManager.source(forKey: sourceKey) }
    private var homepage: URL? { source?.homepage }
    private var loginSite: CommentSite? { CommentSite.site(for: SourceKey.identifier(from: sourceKey)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CatalogBackBar { catalogMenu }
            if let source {
                CatalogPageHeader(title: title, subtitle: [source.kind.displayName, source.lang]
                    .filter { !$0.isEmpty }.joined(separator: " · "), source: source) { EmptyView() }
            }
            HStack(spacing: 8) {
                CatalogSearchField(text: $searchText, prompt: "Search \(title)", submit: submit)
                if hasFilters { filterButton }
            }
            .padding(.horizontal, 20)
            if source?.supportsLatest == true && listingRequest.query == nil && !filterState.isModified(for: filterDefinitions) {
                CatalogSegmentedPicker(label: "Catalog listing", choices: CatalogListing.allCases, selection: $listing, title: { $0.rawValue })
                    .padding(.horizontal, 20)
            }
            if !entries.isEmpty {
                CatalogSectionLabel("\(entries.count) \(entries.count == 1 ? "title" : "titles") loaded")
            }
            catalog.appPeerArrival(trigger: listing)
        }
        .onChange(of: listing) { _, _ in listingRequest.submit(listingRequest.query) }
        .appBackdrop()
        .toolbarVisibility(.hidden, for: .navigationBar)
        .onChange(of: searchText) { _, text in
            if text.isEmpty, listingRequest.query != nil { listingRequest.submit(nil) }
        }
        .task(id: listingRequest.revision) {
            guard listingRequest.phase == .loading, !Task.isCancelled else { return }
            await loadFirstPage(revision: listingRequest.revision)
        }
        .task(id: activePage) { [request = activePage] in
            guard let request, let source else { return }
            do {
                let next = try await fetchPage(request.number, from: source)
                try Task.checkCancellation()
                var seen = Set(entries.map(\.id))
                let fresh = next.entries.filter { seen.insert($0.id).inserted }
                if fresh.isEmpty, !next.entries.isEmpty, next.hasNextPage {
                    listingRequest.finish(request, failed: true, message: "The source repeated the previous page.")
                } else {
                    listingRequest.append(request, entries: fresh, hasMore: next.hasNextPage)
                }
            } catch {
                listingRequest.finish(request, failed: !Task.isCancelled, message: error.localizedDescription)
            }
            if activePage == request { activePage = nil }
        }
        .onChange(of: listingRequest.revision) { _, _ in activePage = nil }
        .onDisappear {
            listingRequest.leavePage()
            activePage = nil
        }
        .task { await loadFilterDefinitions() }
        .appNavigationDestination(item: $openEntry) { entry in EntryDetailView(sourceEntry: entry) }
        .appNavigationDestination(isPresented: $showLogin) {
            if let site = loginSite {
                NovelFireLoginView(onLoginSuccess: { listingRequest.submit(listingRequest.query) }, site: site)
            }
        }
        .appSheet(isPresented: $showFilters) {
            Group {
                if filtersLoaded {
                    SourceFilterSheet(
                        filters: filterDefinitions,
                        applied: filterState,
                        refresh: source?.filtersAreRemote == true
                            ? FilterRefresh(
                                fetchedAt: filtersFetchedAt,
                                isRefreshing: isRefreshingFilters,
                                failed: filterRefreshFailed,
                                action: { Task { await refreshFilters() } }
                            )
                            : nil
                    ) { newState in
                        guard newState != filterState else { return }
                        filterState = newState
                        listingRequest.submit(listingRequest.query)
                    }
                } else {
                    LoadingView(message: "Loading filters...")
                }
            }
            .appPresentationDetents([.medium, .large])
        }
        .appSheet(isPresented: $showWebsite) {
            if let homepage { EntryWebView(url: homepage, title: title) }
        }
        .appSheet(isPresented: $showDisplay) {
            AppNavigationStack {
                DisplayOptionsList(displayMode: $displayMode)
                    .appNavigationTitle("Display")
                    .navigationBarTitleDisplayMode(.inline)
                    .appToolbar {
                        AppToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showDisplay = false }.bold()
                        }
                    }
            }
            .appPresentationDetents([.medium, .large])
        }
    }

    private var catalogMenu: some View {
        Menu {
            Button("Display", systemImage: "rectangle.grid.2x2") { showDisplay = true }
            Button("Reload", systemImage: "arrow.clockwise") { listingRequest.submit(listingRequest.query) }
            if homepage != nil {
                Button("Open website", systemImage: "safari") { showWebsite = true }
            }
            if loginSite != nil {
                Button("Log in", systemImage: "person.badge.key") { showLogin = true }
            }
        } label: { CatalogActionIcon(symbol: "ellipsis") }
        .accessibilityLabel("Catalog options")
    }

    private var filterButton: some View {
        Button { showFilters = true } label: {
            CatalogActionIcon(symbol: "line.3.horizontal.decrease")
                .overlay(alignment: .topTrailing) {
                    if activeFilterCount > 0 {
                        Text(activeFilterCount, format: .number)
                            .font(.caption2.weight(.semibold))
                            .padding(3)
                            .foregroundStyle(AppTheme.onPrimaryFill)
                            .background(AppTheme.primaryFill, in: Capsule())
                            .accessibilityHidden(true)
                            .allowsHitTesting(false)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filters")
        .accessibilityValue("\(activeFilterCount) active")
    }

    private var catalog: some View {
        let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = catalogRows
        return VStack(spacing: 0) {
            GeometryReader { geometry in
                let columns = LibraryGridColumns.resolved(count: columnCount, width: geometry.size.width)
                BloodRowsView(rows: rows,
                              layout: displayMode == .list ? .list : .grid(columns: columns),
                              status: catalogStatus, hasMore: listingRequest.hasMore,
                              onTap: { id in
                    guard let original = catalogHandles.key(for: id) else { return }
                    openEntry = byID[original]
                }, onNearEnd: { claimPage(retry: false) })
            }
            if let message = listingRequest.appendError {
                failureFooter(message: message) { claimPage(retry: true) }
            } else if listingRequest.phase == .failed {
                failureFooter(message: listingRequest.error ?? "The source did not answer.") {
                    listingRequest.submit(listingRequest.query)
                }
            }
        }
    }

    private var catalogRows: [BloodUIRow] {
        let savedURLs = Set(savedEntries.map(\.url))
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard seen.insert(entry.id).inserted else { return nil }
            let metadata = displayMode == .comfortable || displayMode == .list
                ? [title, entry.author].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                : ""
            return BloodUIRow(id: catalogHandles.id(for: entry.id), title: entry.title, subtitle: metadata,
                              coverURL: entry.thumbnailURL, showsTitle: displayMode != .coverOnly,
                              owned: savedURLs.contains(entry.url))
        }
    }

    private var catalogStatus: String? {
        if listingRequest.phase == .loading { return "Loading catalog…" }
        if listingRequest.phase == .failed { return "Couldn’t load this catalog." }
        if listingRequest.isAppending { return "Loading more…" }
        if entries.isEmpty { return listingRequest.query == nil ? "No titles yet." : "No matching titles." }
        return nil
    }

    private func failureFooter(message: String, retry: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(message).font(Typography.caption).foregroundStyle(AppTheme.mutedForeground)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Retry", action: retry)
                .font(.body.weight(.semibold))
                .frame(minHeight: 44)
        }
        .padding(.horizontal, 12)
        .background(AppTheme.panel)
    }

    private func submit() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        listingRequest.submit(query.isEmpty ? nil : query)
    }

    private func claimPage(retry: Bool) {
        if let page = listingRequest.claimPage(retry: retry) { activePage = page }
    }


    /// Shown straight away; hidden only once the source reports it has nothing to filter.
    private var hasFilters: Bool {
        !filtersLoaded || SourceFilter.flatten(filterDefinitions).contains { $0.isSelectable }
    }

    private var activeFilterCount: Int { filterState.modifiedCount(for: filterDefinitions) }

    /// Remote filter lists come from disk when there is a copy, and are refetched quietly once it
    /// is past 30 days. Sources with built-in lists are just asked, which costs nothing.
    private func loadFilterDefinitions() async {
        guard let source else { return }
        if source.filtersAreRemote, let stored = SourceFilterStore.load(sourceKey: sourceKey) {
            filterDefinitions = stored.filters
            filtersFetchedAt = stored.fetchedAt
            filtersLoaded = true
            if stored.isStale { await refreshFilters() }
            return
        }
        let loaded = (try? await source.filters()) ?? []
        filterDefinitions = loaded
        if source.filtersAreRemote, source.filtersAreComplete(loaded) {
            filtersFetchedAt = SourceFilterStore.save(loaded, sourceKey: sourceKey)?.fetchedAt
        }
        filtersLoaded = true
    }

    /// Refetches a remote list. A failed or partial result keeps the copy already on screen.
    private func refreshFilters() async {
        guard let source, source.filtersAreRemote, !isRefreshingFilters else { return }
        isRefreshingFilters = true
        filterRefreshFailed = false
        defer { isRefreshingFilters = false }

        let loaded = (try? await source.filters()) ?? []
        guard source.filtersAreComplete(loaded) else {
            filterRefreshFailed = true
            return
        }
        filterDefinitions = loaded
        filtersFetchedAt = SourceFilterStore.save(loaded, sourceKey: sourceKey)?.fetchedAt
    }

    /// One page of whatever the screen is showing. A search always carries the filters. Browsing
    /// carries them only once changed, through `popular` for sources that read them there and
    /// through an empty search for the rest.
    private func fetchPage(_ page: Int, from source: any CatalogSource) async throws -> EntriesPage {
        let route = listing.route(query: listingRequest.query, modifiedFilters: filterState.isModified(for: filterDefinitions),
                                  filtersApplyToPopular: source.filtersApplyToPopular, supportsLatest: source.supportsLatest)
        switch route {
        case .search(let term): return try await source.search(query: term, page: page, filters: filterState)
        case .filteredPopular: return try await source.popular(page: page, filters: filterState)
        case .popular: return try await source.popular(page: page, filters: FilterState())
        case .latest: return try await source.latest(page: page, filters: FilterState())
        }
    }

    private func loadFirstPage(revision: UInt) async {
        guard let source else {
            listingRequest.firstPageFailed(revision, message: "This source is no longer available.")
            return
        }
        do {
            let page = try await fetchPage(1, from: source)
            guard !Task.isCancelled else { return }
            var seen = Set<String>()
            let unique = page.entries.filter { seen.insert($0.id).inserted }
            listingRequest.firstPage(revision, entries: unique, hasMore: page.hasNextPage)
        } catch {
            guard !Task.isCancelled else { return }
            listingRequest.firstPageFailed(revision, message: error.localizedDescription)
        }
    }

}
