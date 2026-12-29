// LibraryView.swift
// Main library screen showing saved novels with search, categories, and sorting.

import SwiftData
import SwiftUI

struct LibraryView: View {
    /// An entry a `lnreader://entry` link asked for, pushed when it arrives.
    @Binding var openedEntry: SourceEntry?
    /// Sends an empty library to Browse instead of leaving the reader to hunt
    /// through the tab bar.
    var onExploreSources: () -> Void = {}

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.modelContext) private var modelContext
    @Environment(\.isReaderPresented) private var isReaderPresented
    @Environment(SourceManager.self) private var sourceManager
    @Environment(LibraryManager.self) private var libraryManager

    @Query(
        filter: #Predicate<Entry> { $0.inLibrary },
        sort: \Entry.title
    )
    private var novels: [Entry]
    @Query(sort: \Category.order) private var categories: [Category]

    @Namespace private var bookTransitions
    @State private var swipeInteraction = LibrarySwipeInteraction()
    @GestureState private var isKindDragging = false
    @State private var resultDissolve = LibraryResultDissolve()
    @State private var searchText = ""
    @Environment(\.noLiquidGlass) private var classic
    private var pageSearch: AppPageSearch { AppPageSearch(text: $searchText, prompt: "Search library") }
    @State private var selectedCategory: Category?
    @AppStorage("general.defaultSortOrder") private var defaultSortOrder: SortOrder = .lastRead
    @AppStorage("general.defaultSortDirection") private var defaultSortDirection: SortDirection = .descending
    /// Sort overrides, one per category (`LibrarySortStore`).
    @AppStorage("library.sorts") private var sortsJSON = "{}"
    @AppStorage("general.defaultDisplayMode") private var defaultDisplayMode: DisplayMode = .comfortable
    /// Display overrides, one per category (`LibraryDisplayStore`).
    @AppStorage("library.displays") private var displaysJSON = "{}"
    @AppStorage("general.confirmRemove") private var confirmRemove = true
    @AppStorage("library.kindFilter") private var kindFilterRaw = LibraryKindFilter.all.rawValue
    @AppStorage(MinimalMode.enabledKey) private var minimalMode = false
    /// Tri-state filters, one per category (`LibraryFilterStore`).
    @AppStorage("library.filters") private var filtersJSON = "{}"
    /// Chapter counts for the filters, loaded off the main thread. Filtering
    /// reads this (sort and filter), not `Entry.chapters` (see `LibraryChapterCounts`).
    @State private var filterCounts: [PersistentIdentifier: LibraryChapterCounts.Counts] = [:]
    /// True once the first count pass has finished. Until then a count-based
    /// sort has nothing to sort by, and showing it anyway reshuffles the grid
    /// the moment the counts arrive.
    @State private var hasLoadedCounts = false
    #if LNREADER_BLOOD
    private var bloodBadgePrefs = LibraryBadgePrefs()
    #endif
    @State private var showOptionsSheet = false
    @State private var optionsTab: LibraryOptionsSheet.Tab = .sort
    /// Work `body` would otherwise redo on every pass: the preference stores,
    /// the last sort, and the list held while the reader covers the screen.
    @State private var bodyCache = LibraryBodyCache()

    @State private var novelToDelete: Entry? = nil
    @State private var showDeleteConfirmation = false
    @State private var navigationPath = NavigationPath()
    @State private var showFileImporter = false
    /// "Open random unread" counts chapters on a background context.
    @State private var isPickingRandom = false
    @State private var showNoUnreadManga = false
    /// Don't hand out the same manga twice in a row when there is a choice.
    @State private var lastRandomEntryID: PersistentIdentifier?
    /// The bottom of the pinned kind picker (or of the bar above the content
    /// when it is hidden), in global coordinates. Cells blur progressively as
    /// they scroll up under it, the way the Minimal library's rows do.
    @State private var headerBottom: CGFloat = 0

    var body: some View {
        AppNavigationStack(path: $navigationPath) {
            Group {
                if libraryIsEmpty {
                    ScrollView {
                        if classic { pageSearch.field }
                        emptyLibraryState.containerRelativeFrame(.vertical) { height, _ in
                            max(0, height - (classic ? 52 : 0))
                        }
                    }
                } else {
                    libraryPager
                }
            }
            .appPageSearch(pageSearch)
            .appNavigationTitle("Library", onTitleVerticalSwipe: {
                Haptics.shared.selection()
                withAnimation(AppMotion.tabSwitch(reduceMotion: reduceMotion)) {
                    minimalMode = true
                }
            })
            .onChange(of: isKindDragging) { _, dragging in
                if !dragging { swipeInteraction.ended(at: ProcessInfo.processInfo.systemUptime) }
            }
            .appToolbar { libraryToolbar }
            .appSheet(isPresented: $showOptionsSheet) {
                LibraryOptionsSheet(
                    tab: $optionsTab,
                    filter: activeFilterBinding,
                    sort: activeSortBinding,
                    displayMode: displayModeBinding,
                    hasSortOverride: sortStore.hasOverride(for: selectedCategory?.name),
                    hasDisplayOverride: displayStore.hasOverride(for: selectedCategory?.name),
                    onResetSort: resetActiveSort,
                    onResetDisplay: resetDisplayMode
                )
                .appPresentationDetents([.medium, .large])
            }
            .task(id: filterCountsKey) { await loadFilterCounts() }
            .onChange(of: categoryIDs) { _, _ in
                // A category deleted on the settings page leaves this tab
                // holding a deleted model. Fall back to All before `body`
                // reads its name, rather than faulting a dead object.
                if let selected = selectedCategory, !categories.contains(where: { $0 === selected }) {
                    selectedCategory = nil
                }
            }
            .appAlert("Remove from Library?", isPresented: $showDeleteConfirmation, presenting: novelToDelete) { novel in
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) {
                    libraryManager.removeFromLibrary(entry: novel, context: modelContext)
                }
            } message: { novel in
                Text("Are you sure you want to remove '\(novel.displayTitle)' from your library?")
            }
            .appAlert("No unread manga", isPresented: $showNoUnreadManga) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Every manga in your library is up to date.")
            }
            .appNavigationDestination(for: SavedBookOpen.self) { route in
                let novel = route.entry
                // A migrated entry takes the place of the one that left the
                // library, so Back goes here rather than to a dead page.
                EntryDetailView(entry: novel, coverFlight: route.flight) { replacement in
                    if !navigationPath.isEmpty { navigationPath.removeLast() }
                    navigationPath.append(SavedBookOpen(entry: replacement))
                }
                .id(novel.persistentModelID)
            }
            // A linked entry that is not in the library: nothing stored to push.
            .appNavigationDestination(for: SourceEntry.self) { entry in
                EntryDetailView(sourceEntry: entry)
            }
            // A link can arrive before or after this screen appears; one path,
            // which clears the value so it cannot push twice.
            .onChange(of: openedEntry) { openLinkedEntry() }
            .task { openLinkedEntry() }
            .localBookImporter(isPresented: $showFileImporter)
        }
    }

    // MARK: - Empty library

    /// A new install has two ways forward. The buttons say everything the old
    /// paragraph did, so the paragraph is gone.
    private var emptyLibraryState: some View {
        ContentUnavailableView {
            AppLabel("Library Empty", systemName: "books.vertical", size: 17, relativeTo: .body)
        } actions: {
            VStack(spacing: 10) {
                Button {
                    Haptics.shared.impact(.light)
                    onExploreSources()
                } label: {
                    AppLabel("Explore Sources", systemName: "safari", size: 17, relativeTo: .body)
                        .frame(maxWidth: 260)
                }
                .primaryActionStyle()
                .buttonBorderShape(.capsule)
                .controlSize(.large)

                Button {
                    Haptics.shared.impact(.light)
                    showFileImporter = true
                } label: {
                    AppLabel("Import EPUB", systemName: "square.and.arrow.down", size: 17, relativeTo: .body)
                        .frame(maxWidth: 260)
                }
                .appGlassButtonStyle()
                .buttonBorderShape(.capsule)
                .controlSize(.large)
            }
        }
    }

    // MARK: - Toolbar

    @AppToolbarBuilder
    private var libraryToolbar: some AppToolbarContent {
        #if LNREADER_BLOOD
        AppToolbarItem(placement: .topBarTrailing) {
            Button { refreshLibraryPage() } label: {
                AppIcon(systemName: "arrow.clockwise", size: 17, relativeTo: .body)
            }
            .disabled(libraryManager.isUpdating || libraryIsEmpty)
            .accessibilityLabel("Refresh library")
        }
        #endif
        LibraryToolbar(
            isCustomised: activeFilter.isActive
                || sortStore.hasOverride(for: selectedCategory?.name)
                || displayStore.hasOverride(for: selectedCategory?.name),
            hasManga: hasManga,
            isPickingRandom: isPickingRandom,
            onShowOptions: { showOptionsSheet = true },
            onImport: { showFileImporter = true },
            onOpenRandom: openRandomUnread
        )
    }

    // MARK: - Content

    /// Only the selected kind is built; the custom selector and the swipe both
    /// move it. One scroll view, rows cross-fading in place: swapping the whole
    /// page rebuilt the scroll view under the navigation bar and lagged.
    private var libraryPager: some View {
        libraryPage(showsKindPicker ? (LibraryKindFilter(rawValue: kindFilterRaw) ?? .all) : .all)
            // The band every cell measures itself against while it scrolls.
            .environment(\.progressiveBlurBand, headerBottom)
            .safeAreaInset(edge: .top, spacing: 0) {
                // A ZStack, not a bare `if`: the probe below needs a view that
                // lays out even when the picker is hidden, or the band would
                // go stale at its last measured value.
                ZStack {
                    if showsKindPicker { kindPicker }
                }
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .global).maxY
                } action: { headerBottom = $0 }
            }
            .onDisappear { resultDissolve.cancel() }
            .onChange(of: navigationPath.count) { _, _ in resultDissolve.cancel() }
            .onChange(of: reduceMotion) { _, reduced in
                if reduced { resultDissolve.cancel() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { resultDissolve.cancel() }
            }
            .simultaneousGesture(kindSwipe)
    }

    /// Steps between kinds on a clearly horizontal swipe. Only reacts when the
    /// drag ends, so vertical scrolling is never touched.
    private var kindSwipe: some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($isKindDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                swipeInteraction.changed(
                    horizontal: value.translation.width,
                    vertical: value.translation.height
                )
            }
            .onEnded { value in
                swipeInteraction.ended(at: ProcessInfo.processInfo.systemUptime)
                guard showsKindPicker else { return }
                let step = LibrarySwipeInteraction.pageStep(
                    horizontal: value.translation.width,
                    vertical: value.translation.height
                )
                guard step != 0 else { return }
                let options = kindOptions.map(\.rawValue)
                guard let current = options.firstIndex(of: kindFilterRaw) else { return }
                let next = current + step
                if options.indices.contains(next) { selectKind(options[next]) }
            }
    }

    private func selectKind(_ raw: String) {
        guard kindFilterRaw != raw else { return }
        resultDissolve.begin(reduceMotion: reduceMotion)
        // The picker supplies its own lens animation locally. Its caller's
        // spring should not animate insertion, removal or layout of 1,000 rows.
        withTransaction(Transaction(animation: nil)) { kindFilterRaw = raw }
    }

    /// Capture only on an explicit selection, never while searching, updating
    /// a badge, re-sorting, scrolling, or returning from the reader.
    private func changeLibrarySelection(_ change: () -> Void) {
        let before = filterCountsKey
        resultDissolve.begin(reduceMotion: reduceMotion)
        withTransaction(Transaction(animation: nil)) { change() }
        let after = filterCountsKey
        if !needsChapterCounts {
            resultDissolve.pendingCounts = nil
        } else if before != after {
            // The first pass can keep unknown books visible until an optional
            // count arrives. Dissolve *that* change too, not future refreshes.
            resultDissolve.pendingCounts = after
        }
    }

    private var kindOptions: [LibraryKindFilter] { [.all, .manga, .novels] }

    private var kindPicker: some View {
        AppSlidingPicker(
            title: "Library content",
            selection: Binding(get: { kindFilterRaw }, set: selectKind),
            options: kindOptions.map(\.rawValue)
        ) { raw in
            let option = LibraryKindFilter(rawValue: raw) ?? .all
            return option == .novels ? "Novel" : option.title
        }
        .padding(.horizontal)
        .padding(.top, 4)
        .padding(.bottom, 8)
    }

    /// Category chips and the grid scroll beneath the pinned kind selector.
    private func libraryPage(_ kind: LibraryKindFilter) -> some View {
        let items = pageItems(for: kind)

        #if LNREADER_BLOOD
        return VStack(spacing: 0) {
            libraryPageHeader
            if items.isEmpty, activeSort.needsChapterCounts, !hasLoadedCounts {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                emptyPage(kind).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                BloodLibraryRows(entries: items, display: displayMode, counts: filterCounts, onOpen: { entry in
                    resultDissolve.cancel()
                    guard swipeInteraction.allowsActivation(at: ProcessInfo.processInfo.systemUptime) else { return }
                    navigationPath.append(SavedBookOpen(entry: entry))
                }, onRemove: handleDelete)
            }
        }
        #else
        return ScrollView {
            libraryPageHeader
            VStack(spacing: 0) {
                if items.isEmpty, activeSort.needsChapterCounts, !hasLoadedCounts {
                    // Waiting for the first counts is not an empty library.
                    ProgressView().padding(.top, 80)
                } else if items.isEmpty {
                    emptyPage(kind)
                } else {
                    libraryContent(items)
                }
            }
            .frame(maxWidth: .infinity)
            .background(alignment: .topLeading) {
                LibraryResultBounds(dissolve: resultDissolve)
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .immediateScrollTouches()
        .appRefreshable("Refresh library", enabled: !libraryManager.isUpdating) { refreshLibraryPage() }
        #endif
    }

    @ViewBuilder private var libraryPageHeader: some View {
        if classic { pageSearch.field }
        if !categories.isEmpty {
            CategoryTabView(
                categories: categories,
                selectedCategory: Binding(get: { selectedCategory }, set: { category in
                    changeLibrarySelection { selectedCategory = category }
                }),
                isUpdating: libraryManager.isUpdating,
                onUpdate: updateCategory,
                onToggleUpdates: toggleUpdates
            )
            .padding(.horizontal)
            .progressiveTopBlur()
        }
    }

    private func refreshLibraryPage() {
        let context = modelContext, sources = sourceManager, category = selectedCategory?.name
        Task { await libraryManager.updateLibrary(context: context, sourceManager: sources, category: category) }
    }

    /// An empty page is normal when only one kind is in the library, so say
    /// which one is empty instead of pretending the library has nothing.
    private func emptyPage(_ kind: LibraryKindFilter) -> some View {
        let isFiltering = !searchText.isEmpty || selectedCategory != nil || activeFilter.isActive
        return EmptyStateView(
            icon: isFiltering ? "magnifyingglass" : "books.vertical",
            title: isFiltering ? "No Matches" : "No \(kind.title)",
            subtitle: isFiltering
                ? "Nothing here matches the current search or category."
                : "Add \(kind.title.lowercased()) from Browse and it will show up here."
        )
        .padding(.top, 60)
    }

    /// Split out of `body`: two 15-line cell constructors inline pushed the
    /// view builder past what the type checker will infer in reasonable time.
    @ViewBuilder
    private func libraryContent(_ items: [Entry]) -> some View {
        if displayMode == .list {
            LibraryListView(
                transitionNamespace: bookTransitions,
                novels: items,
                onDelete: handleDelete,
                onSelect: handleSelect
            )
        } else {
            LibraryGridView(
                transitionNamespace: bookTransitions,
                novels: items,
                displayMode: displayMode,
                onDelete: handleDelete,
                onSelect: handleSelect
            )
        }
    }

    private func handleDelete(_ novel: Entry) {
        if confirmRemove {
            novelToDelete = novel
            showDeleteConfirmation = true
        } else {
            libraryManager.removeFromLibrary(entry: novel, context: modelContext)
        }
    }

    private func handleSelect(_ novel: Entry, tile: BookCoverTile) {
        // Keyboard and accessibility activation do not send touch-down.
        // Never launch a cover transition underneath the last category.
        resultDissolve.cancel()
        guard swipeInteraction.allowsActivation(at: ProcessInfo.processInfo.systemUptime) else { return }
        navigationPath.append(SavedBookOpen(entry: novel, flight: tile.flight(artwork: novel.displayThumbnailURL, in: bookTransitions)))
    }

    /// Push the entry a link asked for, once.
    private func openLinkedEntry() {
        guard let entry = openedEntry else { return }
        openedEntry = nil
        navigationPath.append(entry)
    }

    // MARK: - Open random unread

    /// `novels.isEmpty` and `novels.count` for `body`, held while the reader is
    /// open. Touching `novels` after a save re-fetches and re-sorts every entry,
    /// and the library sits under the reader re-running that on each progress write.
    private var libraryIsEmpty: Bool {
        if isReaderPresented, let held = bodyCache.isEmpty { return held }
        let empty = novels.isEmpty
        bodyCache.isEmpty = empty
        return empty
    }

    private var libraryCount: Int {
        if isReaderPresented, let held = bodyCache.count { return held }
        let count = novels.count
        bodyCache.count = count
        return count
    }

    /// A novel-only library has nothing the dice button can open.
    private var hasManga: Bool {
        if isReaderPresented, let held = bodyCache.hasManga { return held }
        let value = novels.contains { $0.kind == .manga }
        bodyCache.hasManga = value
        return value
    }

    /// Push the detail screen of a random manga with unread chapters, from the
    /// whole library: the kind tab, search and view filters shape what is on
    /// screen, not which books are eligible.
    ///
    /// The counts come from `LibraryChapterCounts`, which already answers "how
    /// many unread, hidden excluded" off the main actor and caches it. This used
    /// to run its own fetch and its own `fetchCount` per manga — a second place
    /// that had to know the same rule, and a second round of queries for numbers
    /// the badges had just loaded.
    private func openRandomUnread() {
        guard !isPickingRandom else { return }
        isPickingRandom = true
        let candidates = novels.filter { $0.kind == .manga }.map(\.persistentModelID)
        let container = modelContext.container

        Task { @MainActor in
            let counts = await LibraryChapterCounts.shared.counts(
                for: candidates, container: container, fresh: true)
            isPickingRandom = false

            let unread = candidates.filter { (counts[$0]?.unread ?? 0) > 0 }
            let pool = unread.count > 1 ? unread.filter { $0 != lastRandomEntryID } : unread
            guard let id = pool.randomElement(),
                  let entry = novels.first(where: { $0.persistentModelID == id }) else {
                showNoUnreadManga = true
                return
            }
            lastRandomEntryID = id
            Haptics.shared.impact(.light)
            navigationPath.append(SavedBookOpen(entry: entry))
        }
    }

    // MARK: - Filtering & Sorting

    /// Only offer the split when the library actually holds both kinds.
    private var showsKindPicker: Bool {
        var sawNovel = false
        var sawManga = false
        for entry in novels {
            if entry.kind == .novel { sawNovel = true } else { sawManga = true }
            if sawNovel && sawManga { return true }
        }
        return false
    }

    /// `filteredNovels`, except while the reader is open. The library is still
    /// alive under the reader's full screen cover and its `@Query`s re-run on
    /// every progress save; nothing it shows can be seen, so hold the last
    /// result and recompute once the reader closes.
    private func pageItems(for kind: LibraryKindFilter) -> [Entry] {
        if isReaderPresented, let held = bodyCache.items[kind] { return held }
        if activeSort.needsChapterCounts, !hasLoadedCounts { return bodyCache.items[kind] ?? [] }
        let items = filteredNovels(for: kind)
        bodyCache.items[kind] = items
        return items
    }

    /// Entries for one page: kind, then category, then search, then sort.
    private func filteredNovels(for kind: LibraryKindFilter) -> [Entry] {
        var result = novels

        switch kind {
        case .all: break
        case .novels: result = result.filter { $0.kind == .novel }
        case .manga: result = result.filter { $0.kind == .manga }
        }

        if let category = selectedCategory {
            result = result.filter { $0.categories.contains(category) }
        }

        if !searchText.isEmpty {
            result = result.filter {
                $0.displayTitle.localizedCaseInsensitiveContains(searchText)
            }
        }

        let filter = activeFilter
        if filter.isActive {
            #if LNREADER_BLOOD
            result = BloodLibraryPolicy.filter(result, by: filter) { facts(for: $0, filter: filter) }
            #else
            result = result.filter { filter.matches(facts(for: $0, filter: filter)) }
            #endif
        }

        return sortedNovels(result)
    }

    // MARK: Filters

    /// The three per-category stores, decoded once per distinct JSON.
    ///
    /// They used to be computed properties that each built a store from its
    /// `@AppStorage` string on every read, and `body` reads them a dozen times
    /// (the toolbar, the filter, the sort, the display mode, the empty state) —
    /// a dozen `JSONDecoder` runs per pass over the same unchanged strings.
    private var stores: (filters: LibraryFilterStore, sorts: LibrarySortStore, displays: LibraryDisplayStore) {
        bodyCache.stores(filters: filtersJSON, sorts: sortsJSON, displays: displaysJSON)
    }

    private var filterStore: LibraryFilterStore { stores.filters }

    private var activeFilter: LibraryFilter { filterStore.filter(for: selectedCategory?.name) }

    private var activeFilterBinding: Binding<LibraryFilter> {
        let name = selectedCategory?.name
        return Binding(
            get: { filterStore.filter(for: name) },
            set: { selection in
                var store = filterStore
                guard selection != store.filter(for: name) else { return }
                store.set(selection, for: name)
                changeLibrarySelection { filtersJSON = store.json }
            }
        )
    }

    /// A rename leaves these IDs alone; adding or deleting a category does not.
    private var categoryIDs: [PersistentIdentifier] {
        categories.map(\.persistentModelID)
    }

    /// Re-run the count pass when the filter, the category or the library
    /// changes — and when a write dropped a count, so a finished chapter shows
    /// up in the badges and in an unread sort without a relaunch.
    private var filterCountsKey: String {
        "\(needsChapterCounts)|\(countExtras.rawValue)|\(libraryCount)|\(scenePhase == .active)"
            + "|\(LibraryChapterCounts.shared.revision)"
    }

    /// Sorting by unread, total or a chapter date reads chapter data too, so it
    /// needs the background count pass just as a chapter-based filter does.
    private var needsChapterCounts: Bool {
        #if LNREADER_BLOOD
        if bloodBadgePrefs.settings.needsChapterCounts || displayMode == .list { return true }
        #endif
        return activeFilter.needsChapterCounts || activeSort.needsChapterCounts
    }

    /// The optional counts this screen reads. Total and unread are always
    /// counted; these are one extra query per entry each.
    private var countExtras: LibraryChapterCounts.Extras {
        var extras = activeSort.countExtras
        #if LNREADER_BLOOD
        extras.formUnion(bloodBadgePrefs.extras)
        #endif
        if activeFilter.needsDownloads { extras.insert(.downloads) }
        if activeFilter.newChapters != .off { extras.insert(.newCount) }
        return extras
    }

    // MARK: Categories

    private func updateCategory(_ category: Category) {
        Task {
            await libraryManager.updateLibrary(
                context: modelContext, sourceManager: sourceManager, category: category.name)
        }
    }

    private func toggleUpdates(_ category: Category) {
        category.flags = CategoryFlags.setting(category.flags, excluded: !CategoryFlags.isExcluded(category.flags))
        try? modelContext.save()
    }

    // MARK: Display

    private var displayStore: LibraryDisplayStore { stores.displays }

    /// The display mode for the selected category, else the global default.
    private var displayMode: DisplayMode {
        displayStore.mode(for: selectedCategory?.name, default: defaultDisplayMode)
    }

    private var displayModeBinding: Binding<DisplayMode> {
        let name = selectedCategory?.name
        return Binding(
            get: { displayStore.mode(for: name, default: defaultDisplayMode) },
            set: {
                var store = displayStore
                store.set($0, for: name)
                displaysJSON = store.json
            }
        )
    }

    private func resetDisplayMode() {
        var store = displayStore
        store.reset(selectedCategory?.name)
        displaysJSON = store.json
    }

    // MARK: Sorts

    private var defaultSort: LibrarySort {
        LibrarySort(order: defaultSortOrder, direction: defaultSortDirection)
    }

    private var sortStore: LibrarySortStore { stores.sorts }

    /// The sort for the selected category, else the global default.
    private var activeSort: LibrarySort {
        sortStore.sort(for: selectedCategory?.name, default: defaultSort)
    }

    private var activeSortBinding: Binding<LibrarySort> {
        let name = selectedCategory?.name
        return Binding(
            get: { sortStore.sort(for: name, default: defaultSort) },
            set: {
                var store = sortStore
                store.set($0, for: name)
                sortsJSON = store.json
            }
        )
    }

    private func resetActiveSort() {
        var store = sortStore
        store.reset(selectedCategory?.name)
        sortsJSON = store.json
    }

    private func loadFilterCounts() async {
        guard needsChapterCounts else { return }
        let ids = novels.map(\.persistentModelID)
        guard !ids.isEmpty else {
            filterCounts = [:]
            hasLoadedCounts = true
            return
        }
        // One call for the whole library. The cache answers every entry whose
        // count is still good, so after a single chapter read this costs one
        // entry's queries, not the library's.
        let loaded = await LibraryChapterCounts.shared.counts(
            for: ids, container: modelContext.container, extras: countExtras)
        if Task.isCancelled { return }
        if resultDissolve.pendingCounts == filterCountsKey {
            resultDissolve.pendingCounts = nil
            resultDissolve.begin(reduceMotion: reduceMotion)
        }
        filterCounts = loaded
        hasLoadedCounts = true
    }

    /// An entry whose counts have not loaded yet is treated as passing, so a
    /// filter never blanks the library while the count pass runs.
    private func facts(for entry: Entry, filter: LibraryFilter) -> LibraryFilterFacts {
        var facts = LibraryFilterFacts()
        if filter.needsChapterCounts, let counts = filterCounts[entry.persistentModelID] {
            facts.unread = counts.unread
            facts.total = counts.total
            facts.downloaded = counts.loaded.contains(.downloads) ? counts.downloaded : (filter.downloaded == .include ? 1 : 0)
            facts.newChapters = counts.loaded.contains(.newCount) ? counts.new : (filter.newChapters == .include ? 1 : 0)
        } else if filter.needsChapterCounts {
            // Unknown: satisfy whatever the filter asks so the entry stays visible.
            facts.unread = filter.unread == .exclude ? 0 : 1
            facts.total = filter.started == .exclude ? facts.unread : facts.unread + 1
            facts.downloaded = filter.downloaded == .exclude ? 0 : 1
            facts.newChapters = filter.newChapters == .include ? 1 : 0
        }
        facts.isCompleted = entry.status == .completed
        if filter.tracked != .off { facts.isTracked = !entry.tracks.isEmpty }
        return facts
    }

    private func sortedNovels(_ novels: [Entry]) -> [Entry] {
        let sort = activeSort
        // Counts come from the background pass (`loadFilterCounts`). Never walk
        // `novel.chapters` here: this runs in `body`, and faulting every chapter
        // of every entry was ~19 of 31 s of main-thread time in a profile. An
        // entry whose count has not loaded yet sorts as 0 until it arrives.
        let counts = sort.needsChapterCounts ? filterCounts : [:]
        return sort.sorted(novels, counts: counts, cache: bodyCache.order)
    }

}

/// Library split between light novels and manga.
enum LibraryKindFilter: String, CaseIterable, Identifiable {
    case all
    case novels
    case manga

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .novels: "Novels"
        case .manga: "Manga"
        }
    }
}

// MARK: - Hold menu

/// Quick actions on a library book. Grid and list cells share it, so an action
/// cannot exist in one layout and not the other.
struct LibraryEntryQuickActions: View {
    let entry: Entry
    var onOpen: (() -> Void)? = nil
    var onRemove: () -> Void
    // A native menu runs immediately. A sheet dismisses before starting
    // navigation, a destructive confirmation or another presentation.
    var perform: (@escaping () -> Void) -> Void = { $0() }

    @Environment(\.modelContext) private var modelContext
    @Environment(SourceManager.self) private var sourceManager
    @Environment(ReaderRouter.self) private var readerRouter
    @Environment(LibraryManager.self) private var libraryManager

    private var pagedSource: (any PagedChapterSource)? {
        sourceManager.source(forKey: entry.sourceKey) as? any PagedChapterSource
    }

    var body: some View {
        Button {
            perform(continueReading)
        } label: {
            AppMenuLabel("Continue reading", systemImage: "arrow.right.circle")
        }

        Button {
            perform(markAllRead)
        } label: {
            AppMenuLabel(pagedSource != nil ? "Mark saved chapters as read" : "Mark as read", systemImage: "checkmark.circle")
        }

        if !entry.isLocal {
            let fetching = libraryManager.fetchingDownloadDirectories.contains(entry.persistentModelID)
            Button {
                perform {
                    if let source = pagedSource {
                        Task {
                            do {
                                try await libraryManager.downloadUnreadDirectory(entry: entry, source: source, context: modelContext)
                                Haptics.shared.notify(.success)
                            } catch {
                                ChapterDownloadManager.shared.message = error.localizedDescription
                                Haptics.shared.notify(.error)
                            }
                        }
                    } else {
                        ChapterDownloadManager.shared.enqueueUnread(nil, in: entry)
                    }
                }
            } label: {
                AppMenuLabel(fetching ? "Loading complete chapter list…" : "Download unread", systemImage: "arrow.down.circle")
            }
            .disabled(fetching)
        }

        if let shareURL {
            ShareLink(item: shareURL) {
                AppMenuLabel("Share", systemImage: "square.and.arrow.up")
            }
        }

        Divider()

        AppMenuButton("Remove from library", systemImage: "trash", role: .destructive) { perform(onRemove) }
    }

    /// No source means no link: a local EPUB/PDF has no page to point at.
    private var shareURL: URL? {
        guard sourceManager.source(forKey: entry.sourceKey) != nil else { return nil }
        return EntryLink(
            sourceKey: entry.sourceKey,
            entryPath: entry.url,
            kind: entry.kind,
            title: entry.displayTitle
        ).shareURL
    }

    /// Every visible chapter ends up read, so twins cannot disagree and no
    /// fan-out is needed. One entry, one pass, one save, off `body`.
    private func markAllRead() {
        let chapters = entry.visibleChapters.filter { !$0.read }
        guard !chapters.isEmpty else { return }
        for chapter in chapters {
            chapter.read = true
            chapter.progress = 100
            chapter.paragraphIndex = 0
            chapter.lastPageRead = 0
            chapter.pagesLeft = 0
        }
        ChapterDownloadManager.shared.chaptersMarkedRead(chapters)
        try? modelContext.save()
        LibraryChapterCounts.shared.invalidate([entry.persistentModelID])
        NotificationCenter.default.post(name: .lnreaderChapterReadChanged, object: entry)
        Haptics.shared.notify(.success)
    }

    private func continueReading() {
        guard readerRouter.request == nil else { return }
        let entryID = entry.persistentModelID
        let sourceKey = entry.sourceKey
        let entryURL = entry.url
        let kind = entry.kind
        let container = modelContext.container

        Task {
            let target = await Self.resolveResumeChapter(
                entryID: entryID,
                sourceKey: sourceKey,
                entryURL: entryURL,
                container: container
            )
            guard readerRouter.request == nil else { return }
            if let target {
                Haptics.shared.impact(.light)
                readerRouter.open(
                    sourceKey: sourceKey,
                    entryURL: entryURL,
                    kind: kind,
                    chapterURL: target.url,
                    chapterName: target.name
                )
            } else {
                onOpen?()
            }
        }
    }

    @concurrent
    private nonisolated static func resolveResumeChapter(
        entryID: PersistentIdentifier,
        sourceKey: String,
        entryURL: String,
        container: ModelContainer
    ) async -> (url: String, name: String)? {
        let context = ModelContext(container)

        var descriptor = FetchDescriptor<Chapter>(
            predicate: #Predicate<Chapter> {
                $0.entry?.persistentModelID == entryID && !$0.hidden
            },
            sortBy: [SortDescriptor(\.sourceOrder)]
        )
        descriptor.relationshipKeyPathsForPrefetching = []

        var lastOpened = FetchDescriptor<History>(
            predicate: #Predicate<History> {
                $0.chapter?.entry?.url == entryURL && $0.chapter?.entry?.sourceKey == sourceKey
            },
            sortBy: [SortDescriptor(\.lastRead, order: .reverse)]
        )
        lastOpened.fetchLimit = 1

        guard let chapters = try? context.fetch(descriptor), !chapters.isEmpty else {
            return nil
        }

        let oldestFirst = ChapterOrder.oldestFirst(chapters)
        let lastOpenedPath = (try? context.fetch(lastOpened))?.first?.chapterURL

        guard let chapter = ChapterOrder.resume(
            oldestFirst: oldestFirst,
            lastOpenedPath: lastOpenedPath,
            isUnread: { !$0.read }
        ) else {
            return nil
        }
        return (chapter.url, chapter.name)
    }
}

/// Work `body` would otherwise redo on every pass.
///
/// Not observed: writing it from `body` must not invalidate the view. It holds
/// three things that are pure functions of inputs `body` already has —
///
/// - the three per-category preference stores, decoded once per JSON string
///   instead of once per read,
/// - the last sort, reused while the facts and the sort order are unchanged,
/// - the list held while the reader covers the screen, since nothing it shows
///   can be seen and its `@Query` re-runs on every progress save.
private final class LibraryBodyCache {

    // MARK: Stores

    private struct StoreKey: Equatable {
        var filters: String
        var sorts: String
        var displays: String
    }

    private var storeKey = StoreKey(filters: "", sorts: "", displays: "")
    private var filterStore = LibraryFilterStore()
    private var sortStore = LibrarySortStore()
    private var displayStore = LibraryDisplayStore()

    func stores(
        filters: String, sorts: String, displays: String
    ) -> (filters: LibraryFilterStore, sorts: LibrarySortStore, displays: LibraryDisplayStore) {
        let key = StoreKey(filters: filters, sorts: sorts, displays: displays)
        if key != storeKey {
            storeKey = key
            filterStore = LibraryFilterStore(json: filters)
            sortStore = LibrarySortStore(json: sorts)
            displayStore = LibraryDisplayStore(json: displays)
        }
        return (filters: filterStore, sorts: sortStore, displays: displayStore)
    }

    // MARK: Sort

    /// The last answer `sortedNovels` got, kept here because this is what `body`
    /// holds between passes. `LibrarySort.sorted` owns the rule.
    let order = LibrarySortCache()

    // MARK: Held page

    var items: [LibraryKindFilter: [Entry]] = [:]
    var isEmpty: Bool?
    var count: Int?
    var hasManga: Bool?
}
