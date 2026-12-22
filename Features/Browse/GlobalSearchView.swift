// GlobalSearchView.swift
// Search across every installed source concurrently.

import SwiftUI

struct GlobalSearchView: View {
    @Environment(SourceManager.self) private var sourceManager
    @State private var searchText = ""
    @State private var results: [SourceSearchResult] = []
    @State private var isSearching = false
    @State private var submittedQuery: String?
    @State private var searchRevision: UInt = 0
    @State private var finishedSources: Set<String> = []
    @Environment(\.noLiquidGlass) private var classic
    private var pageSearch: AppPageSearch {
        AppPageSearch(text: $searchText, prompt: "Search all sources", submit: submitSearch)
    }

    var body: some View {
        List {
            if classic { pageSearch.field }
            ForEach(results) { result in
                if !result.entries.isEmpty {
                    SourceResultSection(result: result)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .appBackdrop()
        .overlay {
            Group {
                if results.isEmpty && !isSearching {
                    ContentUnavailableView(
                        "Global Search",
                        systemImage: "magnifyingglass",
                        description: Text("Search across all installed sources at once.")
                    )
                } else if isSearching && results.isEmpty {
                    LoadingView(message: "Searching \(sourceManager.novelSources.count) sources...")
                }
            }
            // Empty/loading messages are decorative, never a layer that
            // intercepts taps on the classic field at the top of the List.
            .allowsHitTesting(false)
        }
        .appNavigationTitle("Global Search")
        .appPageSearch(pageSearch)
        .onChange(of: searchText) { _, text in
            if text.isEmpty, submittedQuery != nil {
                searchRevision &+= 1
                submittedQuery = nil
                finishedSources.removeAll()
                results = []
                isSearching = false
            }
        }
        .task(id: searchRevision) {
            guard isSearching, let query = submittedQuery, !Task.isCancelled else { return }
            await performSearch(query: query, revision: searchRevision)
        }
    }

    // MARK: - Search

    private func submitSearch() {
        let query = searchText
        guard !query.isEmpty else { return }
        searchRevision &+= 1
        submittedQuery = query
        finishedSources.removeAll()
        isSearching = true
        results = []
    }

    private func performSearch(query: String, revision: UInt) async {
        // A push cancels the network task. On back, keep visible sections
        // and ask only sources that never completed this submitted query.
        let sources = sourceManager.novelSources.filter { !finishedSources.contains($0.key) }

        await withTaskGroup(of: SourceSearchResult.self) { group in
            for source in sources {
                group.addTask {
                    do {
                        let page = try await source.search(query: query, page: 1, filters: FilterState())
                        return SourceSearchResult(
                            sourceKey: source.key,
                            sourceName: source.name,
                            entries: page.entries
                        )
                    } catch {
                        return SourceSearchResult(sourceKey: source.key, sourceName: source.name, entries: [])
                    }
                }
            }

            for await result in group {
                guard !Task.isCancelled, revision == searchRevision else { group.cancelAll(); return }
                guard finishedSources.insert(result.sourceKey).inserted else { continue }
                if !result.entries.isEmpty { results.append(result) }
            }
        }

        guard !Task.isCancelled, revision == searchRevision else { return }
        results.sort { $0.entries.count > $1.entries.count }
        isSearching = false
    }
}

// MARK: - Result Models

struct SourceSearchResult: Identifiable {
    let id = UUID()
    let sourceKey: String
    let sourceName: String
    let entries: [SourceEntry]
}

// MARK: - Result Section

struct SourceResultSection: View {
    @Namespace private var bookTransitions
    let result: SourceSearchResult

    var body: some View {
        Section(result.sourceName) {
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(result.entries.prefix(10)) { entry in
                        AppNavigationLink {
                            EntryDetailView(sourceEntry: entry)
                                .bookZoom(from: entry.url, in: bookTransitions)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                EntryCoverView(
                                    url: entry.thumbnailURL,
                                    aspectRatio: LayoutConstants.coverAspectRatio
                                )
                                .frame(width: 120)
                                .bookTransitionSource(entry.url, in: bookTransitions)

                                Text(entry.title)
                                    .font(Typography.small)
                                    .lineLimit(2)
                                    .frame(width: 120, alignment: .leading)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(AppPlainButtonStyle())
                    }
                }
                .padding(.horizontal, 16)
            }
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
        }
    }
}
