// UpdatesView.swift
// Feed of newly available chapters from library entries.

import SwiftData
import SwiftUI

struct UpdatesView: View {
    @Environment(ReaderRouter.self) private var readerRouter
    @Environment(\.modelContext) private var modelContext
    @Environment(SourceManager.self) private var sourceManager
    @Environment(LibraryManager.self) private var libraryManager
    @State private var showClearConfirmation = false
    @State private var isClearing = false
    /// Chapters cleared in the background. The @Query is not refreshed reliably by a
    /// background save, so these are hidden here until the store catches up.
    @State private var clearedDates: [PersistentIdentifier: Date] = [:]

    @Query private var allRecentChapters: [Chapter]
    /// Tapping a cover pushes the book onto this stack, the way History does.
    @State private var path = NavigationPath()

    @Environment(\.isReaderPresented) private var isReaderPresented
    /// The last feed shown. Updates stays mounted under the reader and its query
    /// (a scan of every chapter for `dateFetch`) re-runs on each progress save, on
    /// the main thread, mid-scroll. Nothing here is visible then: hold the list.
    @State private var held = HeldItems<Chapter>()

    private var recentChapters: [Chapter] {
        if isReaderPresented, let items = held.items { return items }
        let result = allRecentChapters.filter { chapter in
            guard let fetched = chapter.dateFetch else { return false }
            return clearedDates[chapter.persistentModelID] != fetched
        }
        held.items = result
        return result
    }

    init() {
        _allRecentChapters = Query(FeedQueries.updates)
    }

    var body: some View {
        AppNavigationStack(path: $path) {
            List {
                let items = recentChapters
                if !items.isEmpty {
                    Text(items.count == FeedQueries.updates.fetchLimit
                         ? "Latest \(items.count) chapters" : "\(items.count) recent \(items.count == 1 ? "chapter" : "chapters")")
                        .font(Typography.caption)
                        .foregroundStyle(AppTheme.mutedForeground)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
                if items.isEmpty {
                    EmptyStateView(
                        icon: "bell.badge",
                        title: libraryManager.isUpdating ? "Checking for updates…" : "No new chapters",
                        subtitle: "New chapters from your library will appear here.",
                        actionTitle: libraryManager.isUpdating ? nil : "Check now",
                        action: { startUpdate() }
                    )
                    .frame(maxWidth: .infinity, minHeight: 300)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(DaySections.updates(items), id: \.key) { date, chapters in
                        Section {
                            ForEach(chapters) { chapter in
                                UpdateRow(
                                    chapter: chapter,
                                    onOpenEntry: {
                                        if let entry = chapter.entry { path.append(entry) }
                                    },
                                    onOpenChapter: { readerRouter.open(chapter) }
                                )
                                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                                .listRowSeparatorTint(AppTheme.subtleBorder)
                                .listRowBackground(Color.clear)
                            }
                        } header: { FeedDayHeading(title: date) }
                        .listRowBackground(Color.clear)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .appRefreshable("Refresh updates", enabled: !libraryManager.isUpdating) {
                startUpdate()
            }
            .onChange(of: allRecentChapters.map(\.persistentModelID)) {
                // Release hide markers after the store's query catches up. A
                // chapter fetched again on a newer date is a new update.
                let remaining = Set(allRecentChapters.map(\.persistentModelID))
                clearedDates = clearedDates.filter { remaining.contains($0.key) }
            }
            .appNavigationTitle("Updates")
            .appNavigationDestination(for: Entry.self) { entry in
                // A migrated entry takes the place of the one that left the library.
                EntryDetailView(entry: entry) { replacement in
                    if !path.isEmpty { path.removeLast() }
                    path.append(replacement)
                }
                .id(entry.persistentModelID)
            }
            .appToolbar {
                AppToolbarItemGroup(placement: .primaryAction) {
                    if !recentChapters.isEmpty {
                        Button(role: .destructive) {
                            showClearConfirmation = true
                        } label: {
                            if isClearing {
                                ProgressView()
                            } else {
                                AppLabel("Clear Updates", systemName: "trash", size: 17, relativeTo: .body)
                            }
                        }
                        .disabled(isClearing)
                    }

                    Button(action: {
                        if libraryManager.isUpdating {
                            libraryManager.cancelUpdate()
                            return
                        }
                        startUpdate()
                    }) {
                        AppIcon(systemName: libraryManager.isUpdating ? "stop.circle" : "arrow.clockwise",
                                size: 17, relativeTo: .body)
                    }
                    .accessibilityLabel(libraryManager.isUpdating ? "Stop library update" : "Refresh library")
                    .disabled(libraryManager.updateProgress?.isCancelling == true && libraryManager.isUpdating)
                }
            }
            // Owned by the screen, not the toolbar button: a dialog attached
            // inside a toolbar item does not reliably present, which is why the
            // trash button appeared to do nothing.
            .appConfirmationDialog(
                "Are you sure you want to clear all updates?",
                isPresented: $showClearConfirmation,
                titleVisibility: .visible
            ) {
                Button("Clear All", role: .destructive) {
                    clearAll()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    private func startUpdate() {
        guard !libraryManager.isUpdating else { return }
        Task { await libraryManager.updateLibrary(context: modelContext, sourceManager: sourceManager) }
    }

    /// Clears every badge on a background context, with a spinner on the trash
    /// button meanwhile; nothing is mutated on the main thread.
    private func clearAll() {
        let container = modelContext.container
        let visible = allRecentChapters.reduce(into: [PersistentIdentifier: Date]()) { snapshot, chapter in
            snapshot[chapter.persistentModelID] = chapter.dateFetch
        }
        isClearing = true
        Task {
            await libraryManager.clearUpdates(container: container)
            clearedDates.merge(visible) { _, new in new }
            isClearing = false
        }
    }
}
