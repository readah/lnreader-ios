// UpdatesView.swift
// Feed of newly available chapters from library entries.

import SwiftData
import SwiftUI

struct UpdatesView: View {
    @Environment(ReaderRouter.self) private var readerRouter
    @Namespace private var chapterTransitions
    @Environment(\.modelContext) private var modelContext
    @Environment(SourceManager.self) private var sourceManager
    @Environment(LibraryManager.self) private var libraryManager
    @State private var showClearConfirmation = false
    @State private var isClearing = false
    /// Chapters cleared in the background. The @Query is not refreshed reliably by a
    /// background save, so these are hidden here until the store catches up.
    @State private var clearedIDs: Set<PersistentIdentifier> = []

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
        let result = clearedIDs.isEmpty ? allRecentChapters : allRecentChapters.filter { !clearedIDs.contains($0.persistentModelID) }
        held.items = result
        return result
    }

    init() {
        _allRecentChapters = Query(FeedQueries.updates)
    }

    var body: some View {
        AppNavigationStack(path: $path) {
            Group {
                if recentChapters.isEmpty {
                    ScrollView {
                        EmptyStateView(
                            icon: "bell.badge",
                            title: "No Updates",
                            subtitle: "New chapters from your library will appear here."
                        )
                        .frame(maxWidth: .infinity, minHeight: 300)
                    }
                    .appRefreshable("Refresh updates", enabled: !libraryManager.isUpdating) {
                        // The update banner shows progress; the pull indicator
                        // has no job beyond starting the run. Sleeping here
                        // pinned it for 1.5 s while the update wrote to the
                        // store, leaving the list sitting in its pulled state.
                        let context = modelContext, sources = sourceManager
                        Task { await libraryManager.updateLibrary(context: context, sourceManager: sources) }
                    }
                } else {
                    List {
                        ForEach(groupedUpdates, id: \.key) { date, chapters in
                            Section(date) {
                                ForEach(chapters) { chapter in
                                    UpdateRow(
                                        chapter: chapter,
                                        onOpenEntry: {
                                            if let entry = chapter.entry { path.append(entry) }
                                        },
                                        onOpenChapter: { readerRouter.open(chapter) }
                                    )
                                    .listRowBackground(Color.clear)
                                }
                            }
                            .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .appRefreshable("Refresh updates", enabled: !libraryManager.isUpdating) {
                        // The update banner shows progress; the pull indicator
                        // has no job beyond starting the run. Sleeping here
                        // pinned it for 1.5 s while the update wrote to the
                        // store, leaving the list sitting in its pulled state.
                        let context = modelContext, sources = sourceManager
                        Task { await libraryManager.updateLibrary(context: context, sourceManager: sources) }
                    }
                }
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
                        Task {
                            await libraryManager.updateLibrary(context: modelContext, sourceManager: sourceManager)
                        }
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

    /// Clears every badge on a background context, with a spinner on the trash
    /// button meanwhile; nothing is mutated on the main thread.
    private func clearAll() {
        let container = modelContext.container
        let visible = Set(allRecentChapters.map(\.persistentModelID))
        isClearing = true
        Task {
            await libraryManager.clearUpdates(container: container)
            clearedIDs.formUnion(visible)
            isClearing = false
        }
    }

    // MARK: - Grouping

    /// Group chapters by the day they were fetched.
    private var groupedUpdates: [(key: String, items: [Chapter])] {
        DaySections.of(recentChapters, date: \.dateFetch, rows: { $0 })
    }
}
