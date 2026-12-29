// SourceDetailView.swift
// Browse one source with search and pagination.
//
// Talks to the v2 source layer: the source key only identifies which source to ask for,
// everything else goes through `CatalogSource`.

import SwiftUI

struct SourceDetailView: View {
    @Namespace private var bookTransitions
    let sourceKey: String
    let title: String
    @Environment(SourceManager.self) private var sourceManager

    private var entries: [SourceEntry] { listingRequest.entries }
    @State private var searchText = ""
    @Environment(\.noLiquidGlass) private var classic
    @State private var listingRequest = SourceListingRequest<SourceEntry>()
    #if LNREADER_BLOOD
    @State private var catalogHandles = BloodCatalogHandles()
    @State private var openEntry: SourceEntry?
    @State private var activeBloodPage: SourceListingRequest<SourceEntry>.Page?
    #endif
    private var pageSearch: AppPageSearch {
        AppPageSearch(text: $searchText, prompt: "Search \(title)") {
            let query = searchText
            guard !query.isEmpty else { return }
            listingRequest.submit(query)
        }
    }
    @State private var filterDefinitions: [SourceFilter] = []
    @State private var filtersLoaded = false
    @State private var filtersFetchedAt: Date?
    @State private var isRefreshingFilters = false
    @State private var filterRefreshFailed = false
    @State private var filterState = FilterState()
    @State private var showFilters = false
    /// The source's own site, in the app's web view. What it earns — a login, a
    /// solved challenge — is exported to the scraper's cookies when it closes.
    @State private var showWebsite = false

    /// The Library's display preferences, set from the Browse page.
    @AppStorage("general.defaultDisplayMode") private var displayMode = DisplayMode.comfortable
    @AppStorage(LibraryGridColumns.key) private var columnCount = LibraryGridColumns.automatic

    private var columns: [GridItem] { LibraryGridColumns.gridItems(count: columnCount) }

    private var loadMoreFooter: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .padding()
            .task { await loadMore() }
    }

    @ViewBuilder
    private func entryLink(_ entry: SourceEntry) -> some View {
        BrowseBookLink(entry: entry, namespace: bookTransitions) {
            if displayMode == .list {
                BrowseEntryRow(entry: entry, transitionNamespace: bookTransitions)
            } else {
                BrowseEntryCell(
                    entry: entry, displayMode: displayMode, transitionNamespace: bookTransitions)
            }
        }
        .buttonStyle(AppPlainButtonStyle())
    }

    @ViewBuilder
    private var entriesLayout: some View {
        if displayMode == .list {
            LazyVStack(spacing: 0) {
                ForEach(entries) { entryLink($0) }
                if listingRequest.hasMore { loadMoreFooter }
            }
        } else {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(entries) { entryLink($0) }
                if listingRequest.hasMore { loadMoreFooter }
            }
            .padding(.horizontal)
        }
    }

    /// `CatalogSource`, not `NovelSource`: browse is identical for both kinds.
    private var source: (any CatalogSource)? {
        sourceManager.source(forKey: sourceKey)
    }

    /// The site itself, when there is one to open. A source that is no longer
    /// installed has none, and the bar loses the button with it.
    private var homepage: URL? { source?.homepage }

    var body: some View {
        Group {
            #if LNREADER_BLOOD
            bloodCatalog
            #else
            ScrollView {
                if classic { pageSearch.field }
                if entries.isEmpty {
                    // Never put a full-page overlay above the input.
                    listingStatus.frame(maxWidth: .infinity, minHeight: 300)
                } else {
                    entriesLayout
                }
            }
            #endif
        }
        .appNavigationTitle(title)
        .appPageSearch(pageSearch)
        .onChange(of: searchText) { _, text in
            if text.isEmpty, listingRequest.query != nil { listingRequest.submit(nil) }
        }
        // Cancel stale/offscreen network work. Returning to a completed
        // listing keeps the same scroll view and cover source; Retry alone
        // restarts a failed first page.
        .task(id: listingRequest.revision) {
            guard listingRequest.phase == .loading, !Task.isCancelled else { return }
            await loadFirstPage(revision: listingRequest.revision)
        }
        .onDisappear { listingRequest.leavePage() }
        .task { await loadFilterDefinitions() }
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
        .appToolbar {
            // One group, so the browser button and Filters stay a single cluster
            // instead of drifting apart: Filters is the one you press all the
            // time, so it takes the right end of the bar.
            AppToolbarItemGroup(placement: .primaryAction) {
                if homepage != nil {
                    Button { showWebsite = true } label: {
                        AppLabel("Open website", systemName: "safari", size: 17, relativeTo: .body)
                    }
                }
                if hasFilters {
                    Button { showFilters = true } label: {
                        AppLabel("Filters", systemName: activeFilterCount > 0
                            ? "line.3.horizontal.decrease.circle.fill"
                            : "line.3.horizontal.decrease.circle", size: 17, relativeTo: .body)
                    }
                    .accessibilityValue(activeFilterCount > 0 ? "\(activeFilterCount) active" : "")
                }
            }
            if let site = CommentSite.site(for: SourceKey.identifier(from: sourceKey)) {
                AppToolbarItem(placement: .primaryAction) {
                    AppNavigationLink(destination: NovelFireLoginView(onLoginSuccess: {
                        listingRequest.submit(listingRequest.query)
                    }, site: site)) {
                        AppLabel("Login", systemName: "person.badge.key", size: 17, relativeTo: .body)
                    }
                }
            }
        }
    }

    #if LNREADER_BLOOD
    private var bloodCatalog: some View {
        VStack(spacing: 0) {
            if classic { pageSearch.field }
            if entries.isEmpty {
                listingStatus.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    // The source may repeat the last book of one page on the next.
                    // Present just one row per provider identity, not per title.
                    let byID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let rows = bloodCatalogRows
                    let columns = columnCount >= LibraryGridColumns.range.lowerBound
                        ? min(columnCount, LibraryGridColumns.range.upperBound)
                        : max(1, Int((geometry.size.width + 12) / (LayoutConstants.gridItemMinSize + 12)))
                    BloodRowsView(rows: rows, layout: displayMode == .list ? .list : .grid(columns: columns),
                                  status: listingRequest.isAppending ? "Loading more…" : nil,
                                  hasMore: listingRequest.hasMore, onTap: { id in
                        guard let original = catalogHandles.key(for: id) else { return }
                        openEntry = byID[original]
                    }, onNearEnd: { claimBloodPage(retry: false) })
                }
                if let message = listingRequest.appendError {
                    VStack(spacing: 3) {
                        Text("Couldn’t load the next page").font(.headline)
                        Text(message).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                        Button("Retry") { claimBloodPage(retry: true) }
                    }
                    .padding(8)
                }
            }
        }
        .appBackdrop()
        .appNavigationDestination(item: $openEntry) { entry in EntryDetailView(sourceEntry: entry) }
        .task(id: activeBloodPage) { [request = activeBloodPage] in
            guard let request, let source else { return }
            do {
                let next = try await fetchPage(request.number, from: source)
                try Task.checkCancellation()
                var seen = Set(entries.map(\.id))
                let fresh = next.entries.filter { seen.insert($0.id).inserted }
                if fresh.isEmpty, !next.entries.isEmpty, next.hasNextPage {
                    // A bad pager must not spin on the same full page indefinitely.
                    listingRequest.finish(request, failed: true, message: "The source repeated the previous page.")
                } else {
                    listingRequest.append(request, entries: fresh, hasMore: next.hasNextPage)
                }
            } catch {
                listingRequest.finish(request, failed: !Task.isCancelled, message: error.localizedDescription)
            }
            if activeBloodPage == request { activeBloodPage = nil }
        }
        .onChange(of: listingRequest.revision) { _, _ in activeBloodPage = nil }
        .onDisappear { activeBloodPage = nil }
    }

    private func claimBloodPage(retry: Bool) {
        if let page = listingRequest.claimPage(retry: retry) { activeBloodPage = page }
    }

    private var bloodCatalogRows: [BloodUIRow] {
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard seen.insert(entry.id).inserted else { return nil }
            let author = displayMode == .comfortable || displayMode == .list ? entry.author ?? "" : ""
            return BloodUIRow(id: catalogHandles.id(for: entry.id), title: entry.title, subtitle: author,
                              coverURL: entry.thumbnailURL, showsTitle: displayMode != .coverOnly)
        }
    }
    #endif

    @ViewBuilder
    private var listingStatus: some View {
        if listingRequest.phase == .loading {
            LoadingView(message: "Loading...")
        } else if let loadError = listingRequest.error {
            EmptyStateView(
                icon: "exclamationmark.triangle",
                title: "Couldn't Load",
                subtitle: "The source did not answer as expected.",
                detail: loadError,
                actionTitle: "Try Again",
                prominent: true
            ) { listingRequest.submit(listingRequest.query) }
        } else if let query = listingRequest.query {
            ContentUnavailableView.search(text: query)
        } else {
            ContentUnavailableView(
                "No Results",
                systemImage: "books.vertical",
                description: Text("This source is not installed, or returned nothing.")
            )
        }
    }

    // MARK: - Data Loading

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
        if let query = listingRequest.query {
            return try await source.search(query: query, page: page, filters: filterState)
        }
        if filterState.isModified(for: filterDefinitions) {
            return source.filtersApplyToPopular
                ? try await source.popular(page: page, filters: filterState)
                : try await source.search(query: "", page: page, filters: filterState)
        }
        return try await source.popular(page: page, filters: FilterState())
    }

    private func loadFirstPage(revision: UInt) async {
        guard let source else {
            listingRequest.firstPageFailed(revision, message: nil)
            return
        }
        do {
            let page = try await fetchPage(1, from: source)
            guard !Task.isCancelled else { return }
            listingRequest.firstPage(revision, entries: page.entries, hasMore: page.hasNextPage)
        } catch {
            guard !Task.isCancelled else { return }
            listingRequest.firstPageFailed(revision, message: error.localizedDescription)
        }
    }

    private func loadMore() async {
        guard let source, let request = listingRequest.claimPage() else { return }
        do {
            let page = try await fetchPage(request.number, from: source)
            if !Task.isCancelled {
                listingRequest.append(request, entries: page.entries, hasMore: page.hasNextPage)
            }
        } catch {
            if !Task.isCancelled { listingRequest.finish(request, failed: true) }
        }
        listingRequest.finish(request, failed: false)
    }

}

// MARK: - Browse Entry Cell

struct BrowseEntryCell: View {
    let entry: SourceEntry
    var displayMode: DisplayMode = .compact
    var transitionNamespace: Namespace.ID? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            EntryCoverView(
                url: entry.thumbnailURL,
                aspectRatio: LayoutConstants.coverAspectRatio
            )
            .bookCoverSource(artwork: entry.thumbnailURL, in: transitionNamespace)

            if displayMode != .coverOnly {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(Typography.caption)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(.primary)

                    if displayMode == .comfortable, let author = entry.author, !author.isEmpty {
                        Text(author)
                            .font(Typography.small)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }
}

/// The `.list` layout: a small cover beside title and author.
struct BrowseEntryRow: View {
    let entry: SourceEntry
    var transitionNamespace: Namespace.ID? = nil

    var body: some View {
        HStack(spacing: 12) {
            EntryCoverView(
                url: entry.thumbnailURL,
                aspectRatio: LayoutConstants.coverAspectRatio
            )
            .frame(width: 60, height: 86)
            .bookCoverSource(artwork: entry.thumbnailURL, in: transitionNamespace)
            .clipShape(.rect(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(Typography.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let author = entry.author, !author.isEmpty {
                    Text(author)
                        .font(Typography.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .frame(minHeight: LayoutConstants.listRowHeight)
        .contentShape(.rect)
    }
}
