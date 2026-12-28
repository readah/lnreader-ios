// EntryDetailView.swift
// Entry detail screen supporting both library and browse modes.
//
// One view for both kinds: the header, metadata and chapter list are shared,
// and kind-specific sections (manga reader entry, downloads) hang off the same
// `Entry` once the manga reader lands.

import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct EntryDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(SourceManager.self) private var sourceManager
    @Environment(LibraryManager.self) private var libraryManager
    @Environment(ReaderRouter.self) private var readerRouter
    @Environment(TrackingManager.self) private var tracking
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    /// Stored entry, when opened from the library or from a search hit that is
    /// already in the library.
    let entry: Entry?
    /// Source-side entry, when opened from browse/search.
    let sourceEntry: SourceEntry?
    let sourceKey: String
    let coverFlight: BookCoverFlight?
    /// Swap this screen for another entry, supplied by the stack that pushed it.
    /// `nil` where there is nothing to swap (a browse result).
    let onReplace: ((Entry) -> Void)?

    @Namespace private var chapterTransition
    @State private var localEntry: Entry? = nil
    @State private var details: SourceEntry?
    @State private var sourceChapters: [SourceChapter] = []
    @State private var isLoading = true
    /// Both initial load and refresh belong to the view's task.
    /// An identity check keeps a cancelled request from publishing into a newer one.
    private struct FetchRequest: Hashable, Sendable {
        let id = UUID()
        let force: Bool
    }
    @State private var fetchRequest: FetchRequest? = FetchRequest(force: false)
    @State private var chapterProgress: (loaded: Int, total: Int)?
    @State private var showFullDescription = false
    @State private var selectedFilter: ChapterFilter = .all
    @State private var errorMessage: String?
    /// A manual refetch is running; the page stays up while it does.
    @State private var isRefetching = false
    @State private var refetchError: String?
    /// When this screen last fetched from the source, for entries with no
    /// stored `lastUpdate` (a browse result).
    @State private var fetchedAt: Date?

    // Search + navigation state
    @State private var chapterSearch = ""
    @State private var showTracker = false
    @State private var showMigrate = false
    @State private var showWebView = false
    /// The entry a migration produced, waiting for the sheet to finish closing.
    @State private var migratedInto: Entry?
    /// Chapter order for the detail list and the full directory (`ChapterListView` owns the menu).
    @AppStorage(ChapterOrder.ascendingKey) private var chaptersAscending = false
    @State private var navigateToChapter: ChapterDisplay? = nil
    @State private var allChapters: [ChapterDisplay] = []
    /// `allChapters` after scanlator rules, in newest-first display order.
    ///
    /// Kept as state, not a computed property: the sort compares localized
    /// titles and the scanlator pass rebuilds the array, so recomputing it on
    /// every body evaluation meant two full passes over every chapter each time
    /// a chip, a search keystroke, or a scroll tick re-rendered the screen.
    @State private var orderedChapters: [ChapterDisplay] = []
    /// The chapter opened most recently, from history; fetched with the chapters.
    @State private var lastOpenedPath: String?
    /// The chapter "Continue reading" opens, also shown on the button.
    /// Rebuilt with `orderedChapters` so the body never walks relationships.
    @State private var resumeChapter: ChapterDisplay?
    @State private var hasUnreadChapters = false
    @State private var hasStartedChapters = false
    @State private var hasDownloadedChapters = false
    @State private var availableScanlators: [String] = []
    @State private var showCoverPicker = false
    /// A cover resolved or chosen on this screen before it is written to the entry.
    @State private var chosenCover: String?
    /// The user picked a cover (or the source cover); automatic lookup must not undo it.
    @State private var coverWasPicked = false
    /// The lookup key already attempted, so a redraw does not repeat the request.
    @State private var coverLookupAttempted: String?
    /// Asks the page to bring a chapter row into view.
    @State private var scrollRequest: ChapterScrollRequest?
    /// The row briefly lit after a scroll lands on it.
    @State private var highlightedChapterID: String?
    @State private var showAudioDownloads = false
    /// The EPUB built from this entry's downloads, waiting for the save panel.
    @State private var exportDocument: EpubDocument?
    @State private var showEPUBExporter = false
    @State private var isPreparingEPUB = false
    @State private var exportError: String?
    /// Hold-to-select state for the chapter list; the bar pins to this screen.
    @State private var chapterSelection = ChapterSelection()
    /// True while the entry is being written to the library.
    @State private var isAddingToLibrary = false
    /// Scanlator priority for this entry, loaded from its own defaults key.
    @State private var scanlatorSettings: ScanlatorSettings
    /// The title was copied a moment ago; the toast is on screen.
    @State private var titleCopied = false
    /// Cover tint, when the user turned it on in Settings › Appearance.
    @AppStorage(AppearanceTint.enabledKey) private var tintDetails = false
    @AppStorage(AppearanceTint.strengthKey) private var tintStrength = AppearanceTint.defaultStrength
    @State private var coverTint: Color?

    // MARK: - Initializers

    /// View a saved library entry.
    ///
    /// - Parameter onReplace: how the stack that pushed this screen swaps it for
    ///   another entry. Migration uses it: the old entry leaves the library, so
    ///   showing the new one *in its place* keeps Back pointing at the library
    ///   instead of at a book that is no longer in it. A stack that does not pass
    ///   one gets the old behaviour, a plain pop.
    init(entry: Entry, coverFlight: BookCoverFlight? = nil, onReplace: ((Entry) -> Void)? = nil) {
        self.coverFlight = coverFlight
        self.entry = entry
        self.sourceEntry = nil
        self.sourceKey = entry.sourceKey
        self.onReplace = onReplace
        self._localEntry = State(initialValue: entry)
        self._scanlatorSettings = State(
            initialValue: ScanlatorSettings(key: "\(entry.sourceKey)::\(entry.url)")
        )
    }

    /// View an entry discovered from browse/search.
    init(sourceEntry: SourceEntry, coverFlight: BookCoverFlight? = nil) {
        self.coverFlight = coverFlight
        self.entry = nil
        self.sourceEntry = sourceEntry
        self.sourceKey = sourceEntry.sourceKey
        self.onReplace = nil
        self._localEntry = State(initialValue: nil)
        self._scanlatorSettings = State(
            initialValue: ScanlatorSettings(key: "\(sourceEntry.sourceKey)::\(sourceEntry.url)")
        )
    }

    var body: some View {
        let filtered = filteredChapters
        let displayed = chaptersAscending ? filtered.reversed() : filtered
        EntryDetailScrollView(
            scrollRequest: scrollRequest,
            onArrive: flashChapter,
            content: VStack(spacing: 0) {
                EntryHeaderView(
                    transitionNamespace: chapterTransition,
                    name: displayTitle,
                    author: displayAuthor,
                    artist: localEntry?.displayArtist ?? details?.artist,
                    cover: displayCover,
                    tappedCover: coverFlight,
                    status: localEntry?.status ?? details?.status ?? .unknown,
                    source: sourceName,
                    hasStartedReading: hasStartedReading,
                    isFinished: isFinished,
                    continueChapterName: resumeChapter?.name,
                    canStartReading: !allChapters.isEmpty && !isFinished,
                    inLibrary: localEntry?.inLibrary ?? false,
                    isAddingToLibrary: isAddingToLibrary,
                    onContinueReading: continueReading,
                    onToggleLibrary: toggleLibrary,
                    onScrollToCurrent: scrollToCurrentChapter,
                    onCopyTitle: copyTitle
                ) {
                    EntryActionBar(
                        entry: localEntry,
                        isManga: isManga,
                        track: localEntry.flatMap { tracking.aniListTrack(for: $0) },
                        onTracking: { showTracker = true },
                        onAudio: { showAudioDownloads = true }
                    )
                }
                .background { BookHeroAnchor() }
                .padding(.bottom, 16)

                if isLoading && localEntry == nil && details == nil {
                    ProgressView("Loading entry details…")
                        .frame(maxWidth: .infinity)
                        .frame(height: 200)
                } else {
                    if localEntry != nil || details != nil {
                        EntryInfoSection(
                            summary: localEntry?.displaySummary ?? details?.description,
                            genres: displayGenres,
                            showFullDescription: $showFullDescription
                        )
                    }

                    if let error = errorMessage {
                        ContentUnavailableView {
                            Label("Couldn't finish loading", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(error)
                        } actions: {
                            if canRefetch {
                                Button("Retry", action: requestRefresh)
                                    .disabled(fetchRequest != nil)
                            }
                        }
                    }
                    if errorMessage == nil || !allChapters.isEmpty {
                        ChapterListView(
                            entry: localEntry,
                            allChapters: allChapters,
                            chapters: displayed,
                            totalCount: orderedChapters.count,
                            filteredCount: filtered.count,
                            showsChapterNumbers: !isManga,
                            highlightedChapterID: highlightedChapterID,
                            scanlatorSettings: scanlatorSettings,
                            precomputedScanlators: availableScanlators,
                            sourceKey: sourceKey,
                            isLoading: isLoading,
                            selection: localEntry == nil ? nil : chapterSelection,
                            selectedFilter: $selectedFilter,
                            searchText: $chapterSearch,
                            fetchStatus: fetchStatus
                        )
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture {
                hideKeyboard()
            }
        )
        .scrollDisabled(chapterSelection.isDragSelecting)
        .chapterSelectionToolbar(
            selection: chapterSelection, entry: localEntry,
            ordered: displayed, allChapters: allChapters, sourceKey: sourceKey)
        // `allChapters` is a snapshot of `ChapterDisplay` values, so a read-state
        // change has to be rebuilt from the store before the rows can show it.
        .onReceive(NotificationCenter.default.publisher(for: .lnreaderChapterReadChanged)) { _ in
            refreshChapters()
        }
        .onReceive(NotificationCenter.default.publisher(for: ChapterVisibility.didChange)) { _ in
            refreshChapters()
        }
        // One colour from the cover, reused for the page, the chapter card and
        // the chapter list's buttons. Recomputed only when the cover changes.
        .task(id: tintDetails ? (displayCover ?? "") : "") {
            let result = tintDetails ? await CoverTint.color(for: displayCover) : nil
            guard !Task.isCancelled else { return }
            coverTint = result
        }
        // Look for a better cover once per title; a hit is written as the
        // entry's custom cover, so it survives refreshes and backups.
        .task(id: coverLookupKey) { await resolveCoverArtIfNeeded() }
        .environment(\.coverTint, coverTint)
        .background {
            if tintDetails {
                EntryAtmosphericBackdrop(
                    coverURL: displayCover,
                    tint: coverTint,
                    strength: tintStrength
                )
            } else {
                OnboardingBackdrop().ignoresSafeArea()
            }
        }
        // A screen-level overlay, so the confirmation is where the eye lands
        // after a hold, not inside the hero that scrolls it away.
        .overlay(alignment: .bottom) { copyToast }
        .task(id: titleCopied) { await retireCopyToast() }
        .onDisappear { chapterSelection.end() }
        .toolbar(removing: .title)
        .appToolbar {
            AppToolbarItem(placement: .topBarTrailing) { moreMenu }
            if canRefetch {
                AppToolbarItem(placement: .topBarTrailing) { refreshButton }
            }
        }
        // The sheet reports the new entry; this screen closes it, and only once the
        // sheet is gone does it ask the stack to show that entry in its place. The
        // entry on screen is no longer in the library, so it is not worth going
        // back to.
        .appSheet(isPresented: $showMigrate, onDismiss: {
            guard let newEntry = migratedInto else { return }
            migratedInto = nil
            if let onReplace { onReplace(newEntry) } else { dismiss() }
        }) {
            if let localEntry {
                MigrateEntrySheet(entry: localEntry) { newEntry in
                    migratedInto = newEntry
                    showMigrate = false
                }
            }
        }
        .appSheet(isPresented: $showWebView) {
            if let webURL { EntryWebView(url: webURL, title: displayTitle) }
        }
        .appSheet(isPresented: $showTracker) {
            if let localEntry { TrackerSheet(entry: localEntry) }
        }
        .appSheet(isPresented: $showAudioDownloads) {
            BookAudioDownloadsView(
                bookId: TTSBookIdentity.make(pluginId: sourceKey, novelPath: bookPath),
                bookTitle: displayTitle,
                sourceKey: sourceKey,
                entryURL: bookPath,
                chapters: allChapters.map { TTSChapterChoice($0) },
                coverURL: displayCover,
                // The sheet's chapter, download and range actions start where
                // the reader is, not at the oldest chapter of a long book.
                initialChapter: resumeChapter?.path
            )
            // Applied to the sheet content directly: the sheet is chained after
            // the `.environment(\.coverTint,…)` above, so it does not inherit it.
            .environment(\.coverTint, coverTint)
        }
        .appSheet(isPresented: $showCoverPicker) {
            CoverPickerSheet(
                title: displayTitle,
                isNovel: !isManga,
                currentCover: displayCover,
                sourceCover: sourceCover,
                onChoose: pickCover)
                .appPresentationDetents([.medium, .large])
        }
        // The reader is a full-screen window of its own; this screen only
        // decides which chapter to open.
        .onChange(of: navigateToChapter) { _, chapter in
            guard let chapter else { return }
            openReader(chapter)
            navigateToChapter = nil
        }
        .onAppear {
            syncLocalEntry()
            refreshChapters()
        }
        .onChange(of: entry) { refreshChapters() }
        // The reader is a full-screen cover, so this screen never disappears and
        // `onAppear` does not run again. Refresh once the reader has closed and
        // again when its closing write lands.
        .onChange(of: readerRouter.request == nil) { _, closed in
            if closed { refreshChapters() }
        }
        .onChange(of: libraryManager.progressSaveCount) {
            if readerRouter.request == nil { refreshChapters() }
        }
        .onChange(of: localEntry) { refreshChapters() }
        // Scanlator priority changes the merge/hide result, so the ordered list
        // has to be rebuilt — it is no longer a computed property.
        .onChange(of: scanlatorSettings.value) { rebuildOrderedChapters() }
        .task(id: fetchRequest) { [fetchRequest] in
            guard let request = fetchRequest else { return }
            await fetchDetails(request)
        }
        .appAlert("Couldn't refresh", isPresented: Binding(
            get: { refetchError != nil },
            set: { if !$0 { refetchError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(refetchError ?? "")
        }
        .fileExporter(isPresented: $showEPUBExporter, document: exportDocument,
                      contentType: .epubBook, defaultFilename: exportFilename) { result in
            exportDocument = nil
            if case .failure(let error) = result {
                exportError = "Export failed: \(error.localizedDescription)"
            }
        }
        .appAlert("Couldn't export EPUB", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
        .modifier(BookCoverZoom(flight: coverFlight, artwork: displayCover))
    }

    // MARK: - Fetch status

    /// Whether this entry has a source to fetch from (local books do not).
    private var canRefetch: Bool { sourceManager.source(forKey: sourceKey) != nil }

    private var lastFetched: Date? { fetchedAt ?? localEntry?.lastUpdate }

    /// When the list was last fetched, shown under the chapter count.
    private var fetchStatus: String? {
        if let progress = chapterProgress {
            return "Loading \(progress.loaded) of \(progress.total) chapters…"
        }
        if isRefetching { return "Refreshing…" }
        if isLoading { return "Loading chapters…" }
        guard canRefetch else { return nil }
        guard let lastFetched else { return "Not fetched yet" }
        return "Updated \(lastFetched.formatted(.relative(presentation: .named)))"
    }

    /// The screen's actions behind one `…`. Five separate buttons crowded the
    /// bar; an overflow menu earns its place once it holds several.
    private var moreMenu: some View {
        AppMenu {
            coverButton
            if let localEntry, localEntry.inLibrary, !localEntry.isLocal {
                migrateButton
            }
            if webURL != nil {
                webViewButton
            }
            if canExportEPUB {
                Button {
                    prepareEPUB()
                } label: {
                    AppMenuLabel("Export downloaded as EPUB", systemImage: "book.closed")
                }
                .disabled(isPreparingEPUB)
            }
            if let shareURL {
                ShareLink(item: shareURL) {
                    AppMenuLabel("Share link", systemImage: "square.and.arrow.up")
                }
            }
        } label: {
            AppLabel("More", systemName: "ellipsis.circle", size: 17, relativeTo: .body)
        }
        .menuOrder(.fixed)
    }

    /// Refresh and cancel share one slot. The view task is cancelled on departure,
    /// and a late result cannot replace the screen's current request.
    private var refreshButton: some View {
        Button {
            if fetchRequest != nil { cancelFetch() }
            else { requestRefresh() }
        } label: {
            AppIcon(systemName: fetchRequest != nil ? "xmark.circle" : "arrow.clockwise", size: 17, relativeTo: .body)
        }
        .accessibilityLabel(fetchRequest != nil ? "Cancel loading" : "Refresh")
    }

    private func requestRefresh() {
        guard fetchRequest == nil else { return }
        errorMessage = nil
        isRefetching = true
        if lastFetched == nil { isLoading = true }
        fetchRequest = FetchRequest(force: true)
    }

    private func cancelFetch() {
        fetchRequest = nil
        chapterProgress = nil
        isLoading = false
        isRefetching = false
        if lastFetched == nil {
            errorMessage = "Loading cancelled. Tap Retry to try again."
        }
    }

    private var coverButton: some View {
        AppMenuButton("Change cover", systemImage: "photo") { showCoverPicker = true }
    }

    /// Move this entry to another source. It is what you come here for when a
    /// source breaks, so it sits at the top of the menu.
    private var migrateButton: some View {
        AppMenuButton("Migrate to another source", systemImage: "arrow.triangle.swap") { showMigrate = true }
    }

    /// The entry's page on its site, when its source has one.
    private var webURL: URL? {
        guard !bookPath.isEmpty else { return nil }
        return sourceManager.source(forKey: sourceKey)?.webURL(bookPath)
    }

    /// This entry as a shareable link; `nil` when it has no source to open again
    /// (a local import, or a source this build no longer has).
    private var shareURL: URL? {
        guard sourceManager.source(forKey: sourceKey) != nil else { return nil }
        return EntryLink(
            sourceKey: sourceKey,
            entryPath: bookPath,
            kind: contentKind,
            title: displayTitle
        ).shareURL
    }

    /// The entry's kind; a link that carries none falls back to its source.
    private var contentKind: ContentKind {
        localEntry?.kind ?? sourceEntry?.kind
            ?? sourceManager.source(forKey: sourceKey)?.kind ?? .novel
    }

    /// Open the entry's page on its site, in the app, sharing the scraper's
    /// cookies: the way to check what the site shows, or to clear a Cloudflare
    /// check, when the source misbehaves.
    private var webViewButton: some View {
        AppMenuButton("Open in web view", systemImage: "globe") { showWebView = true }
    }

    /// Only saved, source-backed novels with something downloaded can be
    /// exported. Local imports already keep their own files, and manga has no
    /// chapter HTML to put in a reading spine.
    private var canExportEPUB: Bool {
        guard let localEntry, !localEntry.isLocal, !isManga else { return false }
        return hasDownloadedChapters
    }

    private var exportFilename: String {
        let base = displayTitle
            .replacingOccurrences(of: #"[^\w\- .]"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (base.isEmpty ? "Novel" : base) + ".epub"
    }

    /// File reads and deflating the archive would stall the main thread, so the
    /// whole build runs in a detached task and only the finished document comes
    /// back to the view.
    private func prepareEPUB() {
        guard let localEntry, !isPreparingEPUB else { return }
        let container = modelContext.container
        let sourceKey = localEntry.sourceKey
        let entryURL = localEntry.url
        let title = displayTitle
        let author = displayAuthor
        isPreparingEPUB = true
        Task.detached(priority: .userInitiated) {
            do {
                let book = try EpubExporter.collect(
                    container: container, sourceKey: sourceKey, entryURL: entryURL,
                    title: title, author: author
                )
                let data = try EpubExporter.epubData(for: book)
                await MainActor.run {
                    self.isPreparingEPUB = false
                    self.exportDocument = EpubDocument(data: data)
                    self.showEPUBExporter = true
                }
            } catch {
                await MainActor.run {
                    self.isPreparingEPUB = false
                    self.exportError = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Chapter Computation

    private var bookPath: String {
        localEntry?.url ?? sourceEntry?.url ?? ""
    }

    private func refreshChapters() {
        if let localEntry {
            let entryURL = localEntry.url
            let entrySourceKey = localEntry.sourceKey
            let entryKind = localEntry.kind
            let entryIsLocal = localEntry.isLocal
            let container = modelContext.container

            Task.detached(priority: .userInitiated) {
                let context = ModelContext(container)
                let predicate = #Predicate<Chapter> {
                    $0.entry?.url == entryURL && $0.entry?.sourceKey == entrySourceKey
                }
                var descriptor = FetchDescriptor<Chapter>(
                    predicate: predicate,
                    sortBy: [SortDescriptor(\.sourceOrder)]
                )
                descriptor.relationshipKeyPathsForPrefetching = []

                var lastOpened = FetchDescriptor<History>(
                    predicate: #Predicate {
                        $0.chapter?.entry?.url == entryURL && $0.chapter?.entry?.sourceKey == entrySourceKey
                    },
                    sortBy: [SortDescriptor(\.lastRead, order: .reverse)]
                )
                lastOpened.fetchLimit = 1

                do {
                    let fetched = try context.fetch(descriptor)
                    // Which chapters have a finished download, in one query. The
                    // chapters are already materialised above, so reading a
                    // download's chapter here is a row-cache hit, not a fetch —
                    // asking each chapter for its `downloadItem` instead was a
                    // query per chapter.
                    let completedState = DownloadState.completed
                    let downloads = (try? context.fetch(FetchDescriptor<DownloadItem>(
                        predicate: #Predicate<DownloadItem> {
                            $0.state == completedState
                                && $0.chapter?.entry?.url == entryURL
                                && $0.chapter?.entry?.sourceKey == entrySourceKey
                        }
                    ))) ?? []
                    let downloaded = Set(downloads.compactMap { $0.chapter?.url })
                    let isLocal = entryIsLocal
                    // The entry's identity is known here, so the mapping does
                    // not have to walk `chapter.entry` per chapter either.
                    let mapped = fetched.map {
                        ChapterDisplay(chapter: $0, sourceKey: entrySourceKey,
                                       entryURL: entryURL, kind: entryKind,
                                       isLocal: isLocal, downloaded: downloaded.contains($0.url))
                    }
                    let lastOpenedPath = (try? context.fetch(lastOpened))?.first?.chapterURL
                    await MainActor.run {
                        self.allChapters = mapped
                        self.lastOpenedPath = lastOpenedPath
                        self.rebuildOrderedChapters()
                    }
                } catch {
                    print("⚠️ Failed to fetch chapters on background context: \(error)")
                    await MainActor.run {
                        let mapped = localEntry.chapters.map {
                            ChapterDisplay(chapter: $0, sourceKey: entrySourceKey,
                                           entryURL: entryURL, kind: entryKind,
                                           isLocal: entryIsLocal)
                        }
                        self.allChapters = ChapterOrder.oldestFirst(mapped)
                        self.rebuildOrderedChapters()
                    }
                }
            }
        } else {
            let kind = localEntry?.kind ?? sourceEntry?.kind ?? .novel
            let mapped = sourceChapters.enumerated().map {
                ChapterDisplay(
                    sourceChapter: $1,
                    position: $0,
                    sourceKey: sourceKey,
                    entryURL: sourceEntry?.url,
                    kind: kind
                )
            }
            self.allChapters = mapped
            rebuildOrderedChapters()
        }
    }

    /// Newest first: the source's own order, reversed.
    ///
    /// Sources list oldest first (`CatalogSource.chapters`, enforced by
    /// `ChapterOrder.normalized`), so `sourceOrder` counts from the oldest
    /// chapter and the list is that, reversed. `ChapterOrder` is the only place
    /// that decides this; the screen never sorts chapters itself.
    private func rebuildOrderedChapters() {
        // Merge and hide by scanlator before ordering, so the list shows what
        // the user actually asked for.
        // A saved entry carries the decision (`Chapter.hidden`); only a browse
        // result, which has no stored rows, still applies the rules itself.
        let base = localEntry != nil
            ? allChapters.filter { !$0.hidden }
            : ScanlatorRules.apply(scanlatorSettings.value, to: allChapters)
        // Both ends of the same order, each from `ChapterOrder`: the two sorts
        // differ on a tie (`orderIdentity` ascending in both), so reversing one
        // would not be the other.
        let oldestFirst = ChapterOrder.oldestFirst(base)
        orderedChapters = ChapterOrder.newestFirst(base)
        resumeChapter = ChapterOrder.resume(
            oldestFirst: oldestFirst,
            lastOpenedPath: lastOpenedPath,
            isUnread: \.unread
        )
        var unread = false
        var downloaded = false
        for chapter in orderedChapters {
            if chapter.unread { unread = true }
            if chapter.downloaded { downloaded = true }
            if unread && downloaded { break }
        }
        hasUnreadChapters = unread
        hasDownloadedChapters = downloaded
        var started = false
        var scanlatorSet: Set<String> = []
        for chapter in allChapters {
            if !started && (!chapter.unread || chapter.isInProgress) { started = true }
            if let scanlator = chapter.scanlator, !scanlator.isEmpty { scanlatorSet.insert(scanlator) }
        }
        hasStartedChapters = started
        availableScanlators = scanlatorSet.sorted()
    }

    private var filteredChapters: [ChapterDisplay] {
        var result = orderedChapters
        switch selectedFilter {
        case .all: break
        case .unread: result = result.filter { $0.unread }
        case .downloaded: result = result.filter { $0.downloaded }
        case .bookmarked: result = result.filter { $0.bookmarked }
        }
        if !chapterSearch.isEmpty {
            let query = chapterSearch.trimmingCharacters(in: .whitespaces)
            result = result.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || ($0.chapterNumber.map { String(Int($0)) } == query)
            }
        }
        return result
    }

    private var isManga: Bool {
        contentKind == .manga
    }

    /// `orderedChapters` is newest-first; the oldest-first option flips only
    /// what it hands to the screen. Every chapter is listed, for both kinds.
    private var pagedChapters: [ChapterDisplay] {
        let list = filteredChapters
        return chaptersAscending ? list.reversed() : list
    }

    // MARK: - Display Helpers

    private var displayTitle: String {
        localEntry?.displayTitle ?? details?.title ?? sourceEntry?.title ?? "Unknown"
    }

    private var displayAuthor: String? {
        localEntry?.displayAuthor ?? details?.author ?? sourceEntry?.author
    }

    private var displayCover: String? {
        if let custom = localEntry?.customThumbnailURL, !custom.isEmpty { return custom }
        if let chosenCover { return chosenCover }
        return localEntry?.thumbnailURL ?? details?.thumbnailURL ?? sourceEntry?.thumbnailURL
    }

    /// The cover written for the source itself, ignoring this screen's override.
    private var sourceCover: String? {
        localEntry?.thumbnailURL ?? details?.thumbnailURL ?? sourceEntry?.thumbnailURL
    }

    // MARK: - Cover art

    /// Reruns when a browse title resolves or a browse result becomes a library entry.
    private var coverLookupKey: String {
        "\(displayTitle)\u{0}\(displayAuthor ?? "")\u{0}\(bookPath)\u{0}\(localEntry != nil ? 1 : 0)"
    }

    /// Ask AniList for a cover once per library book. Only an exact-enough title
    /// match is written; otherwise the source's cover stays and the picker offers
    /// the results for the user to choose from.
    private func resolveCoverArtIfNeeded() async {
        let key = coverLookupKey
        guard coverLookupAttempted != key else { return }
        coverLookupAttempted = key
        guard !coverWasPicked else { return }
        // Library books only: browsing a source must not spend a lookup per
        // result. Adding the book flips `coverLookupKey` and runs this again.
        guard let localEntry else { return }
        if let custom = localEntry.customThumbnailURL, !custom.isEmpty { return }
        guard !bookPath.isEmpty, displayTitle != "Unknown",
              !CoverArt.isAutoDisabled(sourceKey: sourceKey, url: bookPath) else { return }

        let mediaID = localEntry.tracks.first { $0.syncId == TrackerID.aniList }?.remoteId
        guard let cover = await CoverArt.bestCover(
            title: displayTitle, isNovel: !isManga, mediaID: mediaID),
            cover != displayCover else { return }
        guard !Task.isCancelled, !coverWasPicked else { return }

        chosenCover = cover
        if localEntry.customThumbnailURL == nil {
            localEntry.customThumbnailURL = cover
            try? modelContext.save()
        }
    }

    /// The picker's choice. `nil` restores the source's cover and stops the
    /// automatic lookup from replacing it again.
    private func pickCover(_ url: String?) {
        coverWasPicked = true
        chosenCover = url
        if url == nil {
            CoverArt.disableAuto(sourceKey: sourceKey, url: bookPath)
        }
        guard let localEntry else { return }
        localEntry.customThumbnailURL = url
        try? modelContext.save()
    }

    private var displayGenres: [String] {
        if let local = localEntry, !local.genres.isEmpty { return local.genres }
        if let details, !details.genres.isEmpty { return details.genres }
        return sourceEntry?.genres ?? []
    }

    private var sourceName: String {
        sourceManager.source(forKey: sourceKey)?.name ?? SourceKey.identifier(from: sourceKey)
    }

    /// Every visible chapter is read, so the hero button is disabled and says so.
    private var isFinished: Bool {
        localEntry != nil && !orderedChapters.isEmpty && !hasUnreadChapters
    }

    private var hasStartedReading: Bool {
        localEntry != nil && (lastOpenedPath != nil || hasStartedChapters)
    }

    // MARK: - Copying the title

    /// The toast for a title that just went to the clipboard.
    ///
    /// A `UIPasteboard` write from code is silent — the system's "pasted from"
    /// banner only appears when something is read back — so a copy has to
    /// acknowledge itself. Hidden from VoiceOver, which gets an announcement
    /// instead, so the confirmation is heard once and not read twice.
    @ViewBuilder
    private var copyToast: some View {
        if titleCopied {
            AppLabel("Title copied", systemName: "checkmark", size: 13, relativeTo: .footnote)
                .font(Typography.caption)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .appGlassEffect(.regular, in: .capsule)
                .padding(.bottom, 24)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    /// Hold the title to keep it. The gesture is the hero's; the copy, the haptic
    /// and the confirmation are this screen's.
    private func copyTitle() {
        UIPasteboard.general.string = displayTitle
        Haptics.shared.impact(.light)
        AccessibilityNotification.Announcement("Title copied").post()
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { titleCopied = true }
    }

    /// Takes the toast away again, and cancels itself if another copy lands first.
    private func retireCopyToast() async {
        guard titleCopied else { return }
        try? await Task.sleep(for: .seconds(1.8))
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { titleCopied = false }
    }

    // MARK: - Actions

    private func syncLocalEntry() {
        if localEntry == nil {
            let url = entry?.url ?? sourceEntry?.url ?? ""
            guard !url.isEmpty else { return }
            let entrySourceKey = sourceKey
            let predicate = #Predicate<Entry> { $0.url == url && $0.sourceKey == entrySourceKey }
            var descriptor = FetchDescriptor<Entry>(predicate: predicate)
            descriptor.fetchLimit = 1
            if let fetched = try? modelContext.fetch(descriptor).first {
                self.localEntry = fetched
            }
        }
    }

    /// Opening an entry never refetches one that already has stored chapters:
    /// the user decides, with Refresh. A fetch happens on its own only when
    /// there is nothing to show yet (a browse result, or a library entry that
    /// was never fetched). `force` is the Refresh button.
    private func fetchDetails(_ request: FetchRequest) async {
        guard fetchRequest == request, !Task.isCancelled else { return }
        let force = request.force
        defer {
            if fetchRequest == request {
                isLoading = false
                isRefetching = false
                chapterProgress = nil
                // A cancelled view task may be restarted on appearance. An
                // explicit cancel or retry already replaced the request.
                if !Task.isCancelled { fetchRequest = nil }
            }
        }

        syncLocalEntry()
        refreshChapters()

        if !force, let stored = localEntry, stored.lastUpdate != nil { return }
        // Metadata can now be visible before the complete index. Only a full
        // fetch (or saved entry) is grounds for skipping this request.
        guard force || fetchedAt == nil else { return }

        guard let source = sourceManager.source(forKey: sourceKey) else {
            if localEntry == nil, details == nil {
                errorMessage = "This link is for a source this version doesn't have."
            }
            return
        }

        let url = localEntry?.url ?? sourceEntry?.url ?? ""
        guard !url.isEmpty else { return }
        let hadCompleteFetch = lastFetched != nil
        isLoading = !hadCompleteFetch
        isRefetching = force
        errorMessage = nil
        chapterProgress = nil

        do {
            let entry = localEntry.map(Self.sourceEntry(from:))
                ?? sourceEntry
                ?? SourceEntry(sourceKey: sourceKey, kind: .novel, url: url, title: "")
            let result = try await source.fetchEntry(entry, onDetails: { metadata in
                guard !Task.isCancelled, self.fetchRequest == request else { return }
                // Browse can immediately show title, author, cover and synopsis;
                // a saved book still commits metadata + TOC atomically.
                if self.localEntry == nil { self.details = metadata }
            }, onChapterProgress: { loaded, total in
                guard !Task.isCancelled, self.fetchRequest == request else { return }
                self.chapterProgress = (loaded, total)
            })
            guard !Task.isCancelled, fetchRequest == request else { return }

            if let localEntry {
                let merger = LibraryUpdateMerger(container: modelContext.container)
                try await merger.updateOne(id: localEntry.persistentModelID,
                                           details: result.details, chapters: result.chapters)
            }
            guard !Task.isCancelled, fetchRequest == request else { return }

            details = result.details
            // Only complete chapter lists reach this boundary or the store.
            sourceChapters = ChapterOrder.normalized(result.chapters)
            fetchedAt = .now
            refreshChapters()
        } catch {
            guard !Task.isCancelled, fetchRequest == request else { return }
            if force && hadCompleteFetch {
                refetchError = error.localizedDescription
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// A stored entry has to be re-expressed as a source value to be refetched.
    private static func sourceEntry(from entry: Entry) -> SourceEntry {
        SourceEntry(
            sourceKey: entry.sourceKey,
            kind: entry.kind,
            url: entry.url,
            title: entry.title,
            thumbnailURL: entry.thumbnailURL,
            author: entry.author,
            artist: entry.artist,
            description: entry.summary,
            genres: entry.genres,
            status: entry.status
        )
    }

    private func toggleLibrary() {
        guard !isAddingToLibrary else { return }

        let morph = AppMotion.glassMorph(reduceMotion: reduceMotion)

        // Removing is local and instant. The flag flips inside the animation so
        // the action bar merges back into the library button.
        if let localEntry, localEntry.inLibrary {
            withAnimation(morph) {
                libraryManager.removeFromLibrary(entry: localEntry, context: modelContext)
            }
            return
        }

        // Adding has to work the moment the screen opens, not only after the
        // details request lands. A browse result already carries everything the
        // library row needs, so seed from it and let `fetchDetails` merge the
        // chapter list when it arrives.
        let seed: SourceEntry? = localEntry.map(Self.sourceEntry(from:)) ?? details ?? sourceEntry
        guard let seed else { return }

        isAddingToLibrary = true
        let container = modelContext.container
        let chapters = sourceChapters
        let previousFetch = fetchedAt
        Task { @MainActor in
            // Inserting every chapter is off the main actor; only the id comes back.
            let id = await LibraryUpdateMerger(container: container).add(entry: seed, chapters: chapters)
            guard let added = modelContext.model(for: id) as? Entry else {
                isAddingToLibrary = false
                return
            }
            // A cover resolved or picked while this was only a browse result
            // becomes the new entry's override.
            if let chosenCover, added.customThumbnailURL == nil {
                added.customThumbnailURL = chosenCover
                try? modelContext.save()
            }
            // One transaction: the other actions split out of the library
            // button as it shrinks to the left.
            withAnimation(morph) {
                localEntry = added
                isAddingToLibrary = false
            }
            if let fresh = details, let fetchedAt, fetchedAt != previousFetch,
               fresh != seed || sourceChapters != chapters {
                // The fetch may have finished while the browse entry was being
                // added. Reconcile only the complete snapshot; never seed an
                // interrupted index as a library's authoritative chapter list.
                do {
                    try await LibraryUpdateMerger(container: container).updateOne(
                        id: added.persistentModelID, details: fresh, chapters: sourceChapters)
                    refreshChapters()
                } catch {
                    refetchError = error.localizedDescription
                }
            }
        }
    }

    private func openReader(_ chapter: ChapterDisplay) {
        readerRouter.open(
            chapter,
            sourceKey: sourceKey,
            entryURL: localEntry?.url ?? sourceEntry?.url,
            kind: localEntry?.kind ?? sourceEntry?.kind ?? .novel
        )
    }

    private func continueReading() {
        if let resumeChapter { navigateToChapter = resumeChapter }
    }

    /// Hold on "Continue reading": scroll the list to the chapter it would open.
    /// A filter or search that hides that chapter is cleared first, or there
    /// would be no row to scroll to.
    private func scrollToCurrentChapter() {
        guard let resumeChapter else { return }
        hideKeyboard()
        if !pagedChapters.contains(where: { $0.id == resumeChapter.id }) {
            selectedFilter = .all
            chapterSearch = ""
        }
        scrollRequest = ChapterScrollRequest(id: resumeChapter.id)
    }

    /// Light the row the scroll landed on, then let it fade, so the eye finds it.
    private func flashChapter(_ id: String) {
        withAnimation(AppMotion.gentle(reduceMotion: reduceMotion)) { highlightedChapterID = id }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1100))
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.6)) { highlightedChapterID = nil }
        }
    }
}

/// Filter options for the chapter list.
enum ChapterFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case unread = "Unread"
    case downloaded = "Downloaded"
    case bookmarked = "Bookmarked"

    var id: String { rawValue }
}

/// One request to scroll the detail page to a chapter row. The token makes a
/// repeat request for the same chapter count as a new one.
struct ChapterScrollRequest: Equatable {
    let id: String
    let token = UUID()
}

/// A performance-optimized ScrollView wrapper that isolates scroll offset tracking
struct EntryDetailScrollView<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var scrollRequest: ChapterScrollRequest? = nil
    /// Called once the page has settled on the requested row.
    var onArrive: (String) -> Void = { _ in }
    let content: Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content
            }
            // Keep the first swipe's offset as the entry finishes laying out.
            .transaction { transaction in
                transaction.scrollContentOffsetAdjustmentBehavior = .disabled
            }
            .scrollDismissesKeyboard(.immediately)
            .onChange(of: scrollRequest) { _, request in
                guard let request else { return }
                // A cleared filter rebuilds the rows first; scroll once they exist.
                Task { @MainActor in
                    await Task.yield()
                    withAnimation(AppMotion.layoutSettle(reduceMotion: reduceMotion)) {
                        proxy.scrollTo(request.id, anchor: .center)
                    }
                    try? await Task.sleep(for: .milliseconds(reduceMotion ? 0 : 350))
                    onArrive(request.id)
                }
            }
        }
        .ignoresSafeArea(edges: .top)
    }
}

extension UTType {
    static var epubBook: UTType { UTType(filenameExtension: "epub") ?? .data }
}

/// The generated book, held just long enough for the system save panel.
struct EpubDocument: FileDocument {
    let data: Data

    static var readableContentTypes: [UTType] { [.epubBook] }

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
