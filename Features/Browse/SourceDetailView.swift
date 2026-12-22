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

    @State private var entries: [SourceEntry] = []
    @State private var searchText = ""
    @Environment(\.noLiquidGlass) private var classic
    @State private var listingRequest = SourceListingRequest()
    private var pageSearch: AppPageSearch {
        AppPageSearch(text: $searchText, prompt: "Search \(title)") {
            let query = searchText
            guard !query.isEmpty else { return }
            startListing(query: query)
        }
    }
    @State private var currentPage = 1
    @State private var isLoading = false
    @State private var hasMore = true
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
    /// Why the last load came back empty. Shown in place of the generic empty state, so a broken
    /// source says what went wrong instead of "returned nothing".
    @State private var loadError: String?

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
        AppNavigationLink {
            EntryDetailView(sourceEntry: entry)
                .bookZoom(from: entry.url, in: bookTransitions)
        } label: {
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
                if hasMore && !isLoading && !entries.isEmpty { loadMoreFooter }
            }
        } else {
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(entries) { entryLink($0) }
                if hasMore && !isLoading && !entries.isEmpty { loadMoreFooter }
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
        ScrollView {
            if classic { pageSearch.field }
            if entries.isEmpty {
                // Keep the input tappable, including Retry and zero results.
                // A full-page overlay would sit above the scrolling field.
                listingStatus.frame(maxWidth: .infinity, minHeight: 300)
            } else {
                entriesLayout
            }
        }
        .appNavigationTitle(title)
        .appPageSearch(pageSearch)
        .onChange(of: searchText) { _, text in
            if text.isEmpty { startListing(query: nil) }
        }
        .task { await loadCurrentListing() }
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
                        Task { await reload() }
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
                        Task { await loadCurrentListing() }
                    }, site: site)) {
                        AppLabel("Login", systemName: "person.badge.key", size: 17, relativeTo: .body)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var listingStatus: some View {
        if isLoading {
            LoadingView(message: "Loading...")
        } else if let loadError {
            EmptyStateView(
                icon: "exclamationmark.triangle",
                title: "Couldn't Load",
                subtitle: "The source did not answer as expected.",
                detail: loadError,
                actionTitle: "Try Again",
                prominent: true
            ) { Task { await loadCurrentListing() } }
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

    /// Re-runs the current listing (search or browse) from the first page.
    private func reload() async {
        entries = []
        await loadCurrentListing()
    }

    /// Search is submitted, not live. Paging and applied filters use the
    /// last committed query, never the unsubmitted text still being typed.
    private func startListing(query: String?) {
        let revision = listingRequest.submit(query)
        isLoading = true // exclude the previous result footer before the task starts
        Task { await loadFirstPage(revision: revision) }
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

    private func loadCurrentListing() async {
        let revision = listingRequest.restart()
        await loadFirstPage(revision: revision)
    }

    private func loadFirstPage(revision: UInt) async {
        guard listingRequest.accepts(revision) else { return }
        guard let source else { isLoading = false; return }
        isLoading = true
        currentPage = 1
        hasMore = true
        loadError = nil

        do {
            let page = try await fetchPage(1, from: source)
            guard listingRequest.accepts(revision) else { return }
            entries = page.entries
            hasMore = page.hasNextPage
        } catch {
            guard listingRequest.accepts(revision) else { return }
            print("⚠️ Failed to load source entries: \(error)")
            loadError = error.localizedDescription
        }
        isLoading = false
    }

    private func loadMore() async {
        guard let source, hasMore, !isLoading, let revision = listingRequest.claimPage() else { return }
        defer { listingRequest.finishPage(revision) }
        currentPage += 1

        do {
            let page = try await fetchPage(currentPage, from: source)
            guard listingRequest.accepts(revision) else { return }
            if page.entries.isEmpty {
                hasMore = false
            } else {
                entries.append(contentsOf: page.entries)
                hasMore = page.hasNextPage
            }
        } catch {
            guard listingRequest.accepts(revision) else { return }
            hasMore = false
            if entries.isEmpty { loadError = error.localizedDescription }
        }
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
            .bookTransitionSource(entry.url, in: transitionNamespace)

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
            .bookTransitionSource(entry.url, in: transitionNamespace)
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
