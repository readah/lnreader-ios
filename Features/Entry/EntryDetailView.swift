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
    private enum FetchMode: Hashable, Sendable { case initial, latest, all }
    private struct FetchRequest: Hashable, Sendable {
        let id = UUID()
        let mode: FetchMode
        var force: Bool { mode != .initial }
    }
    @State private var fetchRequest: FetchRequest? = FetchRequest(mode: .initial)
    @State private var chapterProgress: (loaded: Int, total: Int)?
    @State private var directory: ChapterDirectorySession?
    @State private var remoteFeed: ChapterFeedSpan?
    @State private var directoryPages: [SourceChapterPage] = []
    private enum FeedExtension: Hashable, Sendable { case reset, append, prepend, reader }
    private struct PageRequest: Hashable, Sendable {
        let id = UUID()
        let position: Int
        var extensionMode: FeedExtension = .reset
        var readAfter = false
        var scrollAfter = false
        var anchorID: String? = nil
        var scrollIntent: UUID? = nil
    }
    @State private var pageRequest: PageRequest?
    @State private var failedPageRequest: PageRequest?
    @State private var pageError: String?
    @State private var localFeed: ChapterFeedSpan?
    @State private var localFeedFilterKey: String?
    @State private var chapterRefreshID = UUID()
    @State private var isRefreshingChapterRows = false
    @State private var chapterScroll = ChapterScrollState()
    @State private var fullDownloadUnread: Bool?
    @State private var retryFetchMode: FetchMode = .initial
    @State private var latestCheckedAt: Date?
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
    @State private var showLibraryCategories = false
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
    @State private var resumePosition: Int?
    @State private var unreadChapterCount = 0
    @State private var hasStartedChapters = false
    @State private var downloadedChapterCount = 0
    @State private var availableScanlators: [String] = []
    @State private var showCoverPicker = false
    /// A cover resolved or chosen on this screen before it is written to the entry.
    @State private var chosenCover: String?
    /// The user picked a cover (or the source cover); automatic lookup must not undo it.
    @State private var coverWasPicked = false
    /// The lookup key already attempted, so a redraw does not repeat the request.
    @State private var coverLookupAttempted: String?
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
        entryLifecycle
        .fileExporter(isPresented: $showEPUBExporter, document: exportDocument,
                      contentType: .epubBook, defaultFilename: exportFilename,
                      onCompletion: finishExport)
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

    private func finishExport(_ result: Result<URL, Error>) {
        exportDocument = nil
        if case .failure(let error) = result {
            exportError = "Export failed: \(error.localizedDescription)"
        }
    }

    // Keep each SwiftUI modifier group independently type-checkable.
    private var entryLifecycle: some View {
        entrySheets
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
            if closed {
                refreshChapters()
                if let directory {
                    Task { @MainActor in
                        let pages = await directory.loadedPages()
                        guard self.directory == directory else { return }
                        directoryPages = pages
                        refreshChapters()
                    }
                }
            }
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
        .task(id: pageRequest) { [pageRequest] in
            guard let request = pageRequest else { return }
            await loadChapterPage(request)
        }
        .onChange(of: chaptersAscending) { _, ascending in
            chapterScroll.cancel()
            chapterSelection.end()
            localFeed = nil
            if let feed = remoteFeed, feed.total > 0 {
                selectChapterPage(ascending ? 0 : feed.total - 1)
            }
        }
        .onChange(of: chapterSearch) { resetFeedForFilter() }
        .onChange(of: selectedFilter) { resetFeedForFilter() }
        .appAlert("Couldn't refresh", isPresented: Binding(
            get: { refetchError != nil },
            set: { if !$0 { refetchError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(refetchError ?? "")
        }
    }

    private var entrySheets: some View {
        entryAppearance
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
        .appSheet(isPresented: $showLibraryCategories) {
            if let localEntry, localEntry.inLibrary {
                EntryLibraryCategories(entry: localEntry) {
                    showLibraryCategories = false
                    libraryManager.removeFromLibrary(entry: localEntry, context: modelContext)
                }
                .appPresentationDetents([.medium, .large])
            }
        }
        .appSheet(isPresented: $showTracker) {
            if let localEntry { TrackerSheet(entry: localEntry) }
        }
        .appSheet(isPresented: $showAudioDownloads) {
            BookAudioDownloadsView(
                bookId: TTSBookIdentity.make(pluginId: sourceKey, novelPath: bookPath),
                bookTitle: hasCompleteDirectory ? displayTitle : displayTitle + " (loaded chapters)",
                sourceKey: sourceKey,
                entryURL: bookPath,
                chapters: (hasCompleteDirectory ? allChapters : pagedChapters).map { TTSChapterChoice($0) },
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
    }

    private var entryAppearance: some View {
        entryScroll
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
                AppTheme.canvas.ignoresSafeArea()
            }
        }
        // A screen-level overlay, so the confirmation is where the eye lands
        // after a hold, not inside the hero that scrolls it away.
        .overlay(alignment: .bottom) { copyToast }
        .task(id: titleCopied) { await retireCopyToast() }
        .onDisappear {
            chapterSelection.end()
            chapterScroll.cancel()
        }
        .appNavigationTitle("Details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(AppTheme.canvas, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        .appToolbar {
            AppToolbarItemGroup(placement: .topBarTrailing, sharedBackground: .hidden) {
                if canRefetch { refreshButton }
                moreMenu
            }
        }
    }

    private var entryScroll: some View {
        let window = chapterWindow
        return EntryDetailScrollView(
            scrollRequest: chapterScroll.active,
            onArrive: chapterScrollArrived,
            onUserScroll: { chapterScroll.cancel() },
            content: entryContent(window: window)
        )
        .scrollDisabled(chapterSelection.isDragSelecting)
        .chapterSelectionToolbar(
            selection: chapterSelection, entry: localEntry,
            ordered: window.rows, allChapters: allChapters, sourceKey: sourceKey,
            selectionLimited: window.total > window.end - window.offset,
            completeDirectory: hasCompleteDirectory)
        // `allChapters` is a snapshot of `ChapterDisplay` values, so a read-state
        // change has to be rebuilt from the store before the rows can show it.
        .onReceive(NotificationCenter.default.publisher(for: .lnreaderChapterReadChanged)) { _ in
            refreshChapters()
        }
        .onReceive(NotificationCenter.default.publisher(for: ChapterVisibility.didChange)) { _ in
            refreshChapters()
        }
    }

    private func entryContent(window: (rows: [ChapterDisplay], offset: Int, end: Int, total: Int)) -> some View {
        VStack(spacing: 0) {
            entryHeader

            if isLoading && localEntry == nil && details == nil {
                // The directory request's progress is pinned in the refresh
                // slot; keep the placeholder stable without a second spinner.
                Text("Loading entry details…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 72)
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
                            Button("Retry", action: retryEntry)
                                .disabled(fetchRequest != nil)
                        }
                    }
                }
                if errorMessage == nil || !allChapters.isEmpty {
                    entryChapterList(window: window)
                }
            }
        }
        .padding(.bottom, 12)
    }

    private var entryHeader: some View {
        let fullDownload: ((Bool) -> Void)? = isNativePagedSource ? requestFullDownload : nil
        return EntryHeaderView(
            transitionNamespace: chapterTransition,
            name: displayTitle,
            author: displayAuthor,
            artist: localEntry?.displayArtist ?? details?.artist,
            cover: displayCover,
            kind: contentKind,
            status: localEntry?.status ?? details?.status ?? sourceEntry?.status ?? .unknown,
            sourceName: sourceName,
            source: sourceManager.source(forKey: sourceKey),
            hasStartedReading: hasStartedReading,
            isFinished: isFinished,
            continueChapterName: resumeChapter?.name,
            canStartReading: !isFinished && (resumeChapter != nil || resumePosition != nil),
            chaptersPending: fetchRequest != nil || isRefreshingChapterRows,
            inLibrary: localEntry?.inLibrary ?? false,
            isAddingToLibrary: isAddingToLibrary,
            onContinueReading: continueReading,
            onLibraryAction: manageLibrary,
            onScrollToCurrent: scrollToCurrentChapter,
            onCopyTitle: copyTitle
        ) {
            EntryActionBar(
                entry: localEntry,
                isManga: isManga,
                track: localEntry.flatMap { tracking.aniListTrack(for: $0) },
                onTracking: { showTracker = true },
                onAudio: { showAudioDownloads = true },
                hasCompleteDirectory: hasCompleteDirectory,
                onRequestFullDownload: fullDownload
            )
        }
        .padding(.bottom, 12)
    }

    private func entryChapterList(window: (rows: [ChapterDisplay], offset: Int, end: Int, total: Int)) -> ChapterListView {
        let displayed = window.rows
        return ChapterListView(
            entry: localEntry,
            allChapters: allChapters,
            chapters: displayed,
            totalCount: remoteFeed?.total ?? orderedChapters.count,
            filteredCount: remoteFeed != nil ? displayed.count : filteredChapters.count,
            unreadCount: unreadChapterCount,
            downloadedCount: downloadedChapterCount,
            showsChapterNumbers: !isManga,
            highlightedChapterID: highlightedChapterID,
            scanlatorSettings: scanlatorSettings,
            precomputedScanlators: availableScanlators,
            sourceKey: sourceKey,
            isLoading: isLoading,
            selection: localEntry == nil ? nil : chapterSelection,
            selectedFilter: $selectedFilter,
            searchText: $chapterSearch,
            fetchStatus: fetchStatus,
            directory: readerDirectory,
            loadedCount: window.end - window.offset,
            feedTotal: window.total,
            hasMoreBefore: chaptersAscending ? window.offset > 0 : window.end < window.total,
            hasMoreAfter: chaptersAscending ? window.end < window.total : window.offset > 0,
            isPaging: pageRequest != nil,
            pageControlsDisabled: isRefetching || fetchRequest != nil || isRefreshingChapterRows || chapterScroll.hasRequest || chapterSelection.isDragSelecting,
            searchLimitedToLoaded: remoteFeed != nil,
            pageError: pageError,
            onLoadMore: extendChapterFeed,
            onRetryPage: retryChapterPage
        )
    }

    // MARK: - Fetch status

    /// Whether this entry has a source to fetch from (local books do not).
    private var canRefetch: Bool { sourceManager.source(forKey: sourceKey) != nil }

    private var lastFetched: Date? { fetchedAt ?? localEntry?.lastUpdate }
    private var hasCompleteDirectory: Bool { localEntry?.isLocal == true || lastFetched != nil }
    private var isNativePagedSource: Bool { (sourceManager.source(forKey: sourceKey) as? any PagedChapterSource) != nil }
    private var readerDirectory: ChapterDirectorySession? {
        // A complete stored book already has authoritative navigation rows.
        localEntry != nil && hasCompleteDirectory ? nil : directory
    }

    /// When the list was last fetched, shown under the chapter count.
    private var fetchStatus: String? {
        if let progress = chapterProgress {
            return "Loading \(progress.loaded) of \(progress.total) chapters…"
        }
        if isRefetching { return "Refreshing…" }
        // Partial saved rows keep the screen readable, so isLoading can be
        // false even though the initial directory fetch is still in flight.
        if fetchRequest?.mode == .initial || isLoading {
            return isLoading && allChapters.isEmpty ? nil : "Loading chapters…"
        }
        if let latestCheckedAt { return "Latest checked \(latestCheckedAt.formatted(.relative(presentation: .named)))" }
        if remoteFeed != nil { return "More chapters load as you scroll" }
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
            if canRefetch {
                Button { requestRefresh(mode: .all) } label: {
                    AppMenuLabel("Refetch All", systemImage: "arrow.clockwise")
                }
                .disabled(fetchRequest != nil)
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
            AppIcon(systemName: "ellipsis", size: 17, relativeTo: .body)
                .accessibilityLabel("More actions")
        }
        .menuOrder(.fixed)
    }

    /// Refresh and cancel share one slot. The view task is cancelled on departure,
    /// and a late result cannot replace the screen's current request.
    private var refreshButton: some View {
        // The actual request (not isLoading) tracks the directory's lifetime.
        // Metadata or saved rows may be visible before the first batch arrives.
        let fetchingDirectory = fetchRequest != nil
        return Button {
            if fetchRequest != nil { cancelFetch() }
            else if let request = pageRequest {
                failedPageRequest = request
                pageError = "Loading cancelled."
                pageRequest = nil
            }
            else { requestRefresh() }
        } label: {
            AppIcon(systemName: fetchingDirectory || pageRequest != nil ? "xmark.circle" : "arrow.clockwise", size: 17, relativeTo: .body)
                // Keep the existing toolbar symbol's layout in both states.
                // The small cross preserves the tap-to-cancel affordance.
                .opacity(fetchingDirectory ? 0 : 1)
                .overlay {
                    if fetchingDirectory {
                        ZStack {
                            ProgressView().controlSize(.small)
                            AppIcon(systemName: "xmark", size: 6, relativeTo: .caption2)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .accessibilityLabel(fetchingDirectory || pageRequest != nil ? "Cancel loading" : "Refresh")
        .accessibilityValue(fetchingDirectory ? "Loading chapters" : "")
    }

    private func requestRefresh(mode: FetchMode = .latest) {
        guard fetchRequest == nil else { return }
        chapterScroll.cancel()
        pageRequest = nil
        failedPageRequest = nil
        pageError = nil
        errorMessage = nil
        isRefetching = true
        if lastFetched == nil && allChapters.isEmpty { isLoading = true }
        fetchRequest = FetchRequest(mode: mode)
    }

    private func retryEntry() {
        guard fetchRequest == nil else { return }
        if retryFetchMode != .initial { requestRefresh(mode: retryFetchMode) }
        else {
            errorMessage = nil
            isLoading = true
            fetchRequest = FetchRequest(mode: .initial)
        }
    }

    private func cancelFetch() {
        retryFetchMode = fetchRequest?.mode ?? .initial
        fetchRequest = nil
        chapterProgress = nil
        fullDownloadUnread = nil
        isLoading = false
        isRefetching = false
        if lastFetched == nil && allChapters.isEmpty {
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
        return downloadedChapterCount > 0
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
        let generation = UUID()
        chapterRefreshID = generation
        if let localEntry {
            isRefreshingChapterRows = true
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
                        guard self.chapterRefreshID == generation, self.bookPath == entryURL else { return }
                        self.allChapters = mapped
                        self.lastOpenedPath = lastOpenedPath
                        self.rebuildOrderedChapters()
                        self.finishChapterRowRefresh()
                    }
                } catch {
                    print("⚠️ Failed to fetch chapters on background context: \(error)")
                    await MainActor.run {
                        guard self.chapterRefreshID == generation, self.bookPath == entryURL else { return }
                        let mapped = localEntry.chapters.map {
                            ChapterDisplay(chapter: $0, sourceKey: entrySourceKey,
                                           entryURL: entryURL, kind: entryKind,
                                           isLocal: entryIsLocal)
                        }
                        self.allChapters = ChapterOrder.oldestFirst(mapped)
                        self.rebuildOrderedChapters()
                        self.finishChapterRowRefresh()
                    }
                }
            }
        } else {
            let kind = localEntry?.kind ?? sourceEntry?.kind ?? .novel
            let mapped: [ChapterDisplay]
            if remoteFeed != nil {
                mapped = directoryPages.flatMap { page in
                    page.chapters.enumerated().map {
                        ChapterDisplay(sourceChapter: $1, position: page.offset + $0,
                                       sourceKey: sourceKey, entryURL: sourceEntry?.url, kind: kind)
                    }
                }
            } else {
                mapped = sourceChapters.enumerated().map {
                    ChapterDisplay(sourceChapter: $1, position: $0,
                                   sourceKey: sourceKey, entryURL: sourceEntry?.url, kind: kind)
                }
            }
            self.allChapters = mapped
            rebuildOrderedChapters()
            finishChapterRowRefresh()
        }
    }

    private func finishChapterRowRefresh() {
        isRefreshingChapterRows = false
        chapterScroll.rowsReady()
    }

    private func requestChapterScroll(_ request: ChapterScrollRequest, intent: UUID) {
        chapterScroll.request(request, intent: intent, waitingForRows: isRefreshingChapterRows)
    }

    private func chapterScrollArrived(_ token: UUID) {
        guard let request = chapterScroll.consume(token: token) else { return }
        if !request.preserveAnchor { flashChapter(request.id) }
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
        if let page = remoteFeed, !hasCompleteDirectory {
            // Use the same sparse target for the hero, tap and hold. A gap is
            // unread/unknown, never permission to jump to a cached later title.
            let byPosition = Dictionary(oldestFirst.map { ($0.position, $0) }, uniquingKeysWith: { first, _ in first })
            let last = lastOpenedPath.flatMap { path in oldestFirst.first(where: { $0.path == path }) }
            var position = (last?.position ?? oldestFirst.last(where: { !$0.unread })?.position ?? -1) + 1
            if let last, last.unread { position = last.position }
            while position < page.total, byPosition[position]?.unread == false { position += 1 }
            if position >= page.total {
                position = 0
                while position < page.total, byPosition[position]?.unread == false { position += 1 }
            }
            resumePosition = position < page.total ? position : nil
            resumeChapter = resumePosition.flatMap { byPosition[$0] }
        } else {
            resumeChapter = ChapterOrder.resume(oldestFirst: oldestFirst, lastOpenedPath: lastOpenedPath, isUnread: \.unread)
            resumePosition = resumeChapter?.position
        }
        // Count the already materialized, rule-filtered display values, never
        // the SwiftData relationship from a view. A partial feed is labelled
        // as such, rather than claiming these are whole-book totals.
        var unread = 0
        var downloaded = 0
        for chapter in orderedChapters {
            if chapter.unread { unread += 1 }
            if chapter.downloaded { downloaded += 1 }
        }
        unreadChapterCount = unread
        downloadedChapterCount = downloaded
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
            let query = chapterSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            let number = Double(query)
            result = result.filter { $0.matchesSearch(query, number: number, showsOrdinal: !isManga) }
        }
        return result
    }

    private var isManga: Bool {
        contentKind == .manga
    }

    /// Native feed positions are source ordinals. Complete/local feeds use
    /// indices in the filtered order (including any scanlator rules).
    private var feedFilterKey: String { selectedFilter.rawValue + "\u{0}" + chapterSearch }

    private func resetFeedForFilter() {
        if localFeedFilterKey != feedFilterKey { localFeed = nil }
        chapterSelection.end()
    }

    private var feedSpan: ChapterFeedSpan {
        if let remoteFeed { return remoteFeed }
        let total = filteredChapters.count
        guard total > 0 else { return ChapterFeedSpan(range: 0..<0, total: 0) }
        if let localFeed, localFeedFilterKey == feedFilterKey, !localFeed.range.isEmpty {
            return localFeed.resizedForLocalTotal(total)
        }
        let count = min(total, SourceChapterPage.maximumCount)
        return ChapterFeedSpan(range: chaptersAscending ? 0..<count : total - count..<total, total: total)
    }

    private var chapterWindow: (rows: [ChapterDisplay], offset: Int, end: Int, total: Int) {
        let span = feedSpan
        let rows: [ChapterDisplay]
        if remoteFeed != nil {
            // Disjoint cached pages remain available for resume/reader only;
            // never make them appear adjacent in the active scrolling feed.
            let paths = Set(directoryPages.filter {
                $0.offset < span.range.upperBound && $0.end > span.range.lowerBound
            }.flatMap { page in
                page.chapters.enumerated().compactMap {
                    span.contains(page.offset + $0.offset) ? $0.element.url : nil
                }
            })
            rows = filteredChapters.filter { paths.contains($0.path) }
        } else {
            let oldest = ChapterOrder.oldestFirst(filteredChapters)
            rows = Array(oldest[span.range])
        }
        return (ChapterOrder.display(rows, ascending: chaptersAscending),
                span.range.lowerBound, span.range.upperBound, span.total)
    }

    private var pagedChapters: [ChapterDisplay] { chapterWindow.rows }

    private func extendChapterFeed(_ before: Bool) {
        guard fetchRequest == nil, pageRequest == nil, pageError == nil,
              !isRefreshingChapterRows, !chapterScroll.hasRequest, !chapterSelection.isDragSelecting else { return }
        var span = feedSpan
        guard let position = before ? span.previousPosition(ascending: chaptersAscending)
                                    : span.nextPosition(ascending: chaptersAscending) else { return }
        let anchor = before ? pagedChapters.first?.id : nil
        let intent = anchor == nil ? nil : chapterScroll.beginIntent()
        if remoteFeed != nil {
            pageRequest = PageRequest(position: position, extensionMode: before ? .prepend : .append,
                                      anchorID: anchor, scrollIntent: intent)
        } else {
            let count = SourceChapterPage.maximumCount
            let range = position < span.range.lowerBound
                ? max(0, span.range.lowerBound - count)..<span.range.lowerBound
                : span.range.upperBound..<min(span.total, span.range.upperBound + count)
            guard span.include(range) else { return }
            localFeed = span
            localFeedFilterKey = feedFilterKey
            if let anchor, let intent {
                requestChapterScroll(ChapterScrollRequest(id: anchor, preserveAnchor: true), intent: intent)
            }
        }
    }

    private func selectChapterPage(_ position: Int, readAfter: Bool = false, scrollIntent: UUID? = nil) {
        guard fetchRequest?.force != true else { return }
        if !readAfter { chapterSelection.end() }
        pageError = nil
        failedPageRequest = nil
        if remoteFeed != nil {
            pageRequest = PageRequest(position: position, extensionMode: readAfter ? .reader : .reset,
                                      readAfter: readAfter, scrollAfter: scrollIntent != nil, scrollIntent: scrollIntent)
        } else if position >= 0 {
            let total = filteredChapters.count
            guard position < total else { return }
            let count = min(total, SourceChapterPage.maximumCount)
            let lower = min(max(0, position - count / 2), total - count)
            localFeed = ChapterFeedSpan(range: lower..<lower + count, total: total)
            localFeedFilterKey = feedFilterKey
        }
    }

    private func retryChapterPage() {
        guard let failed = failedPageRequest, pageRequest == nil, fetchRequest == nil else { return }
        pageError = nil
        failedPageRequest = nil
        let intent = failed.scrollIntent == chapterScroll.intent ? failed.scrollIntent : nil
        // A failed explicit jump loses its right to replace the visible feed
        // if the user has since dragged away. They can request a new jump.
        if failed.scrollAfter, intent == nil { return }
        pageRequest = PageRequest(position: failed.position, extensionMode: failed.extensionMode,
                                  readAfter: failed.readAfter, scrollAfter: failed.scrollAfter && intent != nil,
                                  anchorID: intent == nil ? nil : failed.anchorID, scrollIntent: intent)
    }

    private func loadChapterPage(_ request: PageRequest) async {
        guard let directory, pageRequest == request, !Task.isCancelled else { return }
        defer {
            if pageRequest == request && !Task.isCancelled { pageRequest = nil }
        }
        do {
            let page = try await directory.page(containing: request.position)
            let metadata = await directory.detailSnapshot() ?? details ?? directory.entry
            // A cancelled middle jump may still have populated the session's
            // cache; don't replace the visible directory or move the viewport.
            guard !request.scrollAfter || request.scrollIntent == chapterScroll.intent else { return }
            try await installDirectoryPage(page, metadata: metadata, session: directory, requestID: request.id,
                                           extensionMode: request.extensionMode)
            guard !Task.isCancelled, pageRequest == request else { return }
            if request.readAfter || request.scrollAfter, page.contains(request.position) {
                let value = page.chapters[request.position - page.offset]
                let row = ChapterDisplay(sourceChapter: value, position: request.position,
                                         sourceKey: sourceKey, entryURL: bookPath, kind: contentKind)
                if request.readAfter { openReader(row) }
                if request.scrollAfter, let intent = request.scrollIntent {
                    requestChapterScroll(ChapterScrollRequest(id: row.id), intent: intent)
                }
            } else if let anchor = request.anchorID, let intent = request.scrollIntent {
                requestChapterScroll(ChapterScrollRequest(id: anchor, preserveAnchor: true), intent: intent)
            }
        } catch {
            guard !Task.isCancelled, pageRequest == request,
                  !request.scrollAfter || request.scrollIntent == chapterScroll.intent else { return }
            pageError = error.localizedDescription
            failedPageRequest = request
        }
    }

    private func requestIsCurrent(_ id: UUID, session: ChapterDirectorySession) -> Bool {
        !Task.isCancelled && directory == session && (fetchRequest?.id == id || pageRequest?.id == id)
    }

    private func installDirectoryPage(_ page: SourceChapterPage, metadata: SourceEntry,
                                      session: ChapterDirectorySession, requestID: UUID,
                                      extensionMode: FeedExtension = .reset) async throws {
        let complete = await session.completeSnapshot()
        let pages = await session.loadedPages()
        guard requestIsCurrent(requestID, session: session),
              pageRequest?.scrollAfter != true || pageRequest?.scrollIntent == chapterScroll.intent else {
            throw CancellationError()
        }
        var span = remoteFeed ?? ChapterFeedSpan(page: page)
        switch extensionMode {
        case .reset: span = ChapterFeedSpan(page: page)
        case .append, .prepend:
            guard span.include(page) else { throw SourceError.parseFailed("Chapter list changed. Refresh to retry.") }
        case .reader: break // independent cached page; no gap in the visible feed
        }

        if let localEntry {
            let merger = LibraryUpdateMerger(container: modelContext.container)
            if let complete {
                try await merger.updateOne(id: localEntry.persistentModelID, details: metadata,
                                           chapters: complete, isPagedDirectory: isNativePagedSource)
            } else {
                try await merger.updatePage(id: localEntry.persistentModelID, details: metadata, page: page)
            }
        }
        guard requestIsCurrent(requestID, session: session),
              pageRequest?.scrollAfter != true || pageRequest?.scrollIntent == chapterScroll.intent else {
            throw CancellationError()
        }
        details = metadata
        directoryPages = pages
        if let complete {
            sourceChapters = complete
            fetchedAt = .now
            // Finish a native feed without collapsing its already visible rows.
            // For a one-shot source, show a bounded initial local feed.
            if remoteFeed != nil {
                let visible = span.range.count
                let total = complete.count
                let lower = min(span.range.lowerBound, total - min(visible, total))
                localFeed = ChapterFeedSpan(range: lower..<min(total, span.range.upperBound), total: total)
                localFeedFilterKey = feedFilterKey
            } else {
                localFeed = nil
            }
            remoteFeed = nil
        } else {
            remoteFeed = span
        }
        refreshChapters()
    }

    private func requestFullDownload(_ unread: Bool) {
        // An explicit all-download asks the paged source for an authoritative
        // set, not a cache that may include chapters removed by the provider.
        if fetchRequest != nil { cancelFetch() }
        pageRequest = nil
        fullDownloadUnread = unread
        requestRefresh(mode: .all)
    }

    private func enqueueCompleteDownload(unread: Bool, chapters source: [SourceChapter]) throws {
        let url = bookPath, key = sourceKey
        let descriptor = FetchDescriptor<Chapter>(predicate: #Predicate {
            $0.entry?.url == url && $0.entry?.sourceKey == key && !$0.hidden
        })
        let allowed = Set(source.map(\.url))
        let chapters = try ModelContext(modelContext.container).fetch(descriptor).filter { allowed.contains($0.url) && (!unread || !$0.read) }
        ChapterDownloadManager.shared.enqueue(ChapterOrder.oldestFirst(chapters))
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
        hasCompleteDirectory && localEntry != nil && !orderedChapters.isEmpty && unreadChapterCount == 0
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
                fullDownloadUnread = nil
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
        isLoading = !hadCompleteFetch && allChapters.isEmpty
        isRefetching = force
        errorMessage = nil
        chapterProgress = nil

        do {
            let entry = localEntry.map(Self.sourceEntry(from:))
                ?? sourceEntry
                ?? SourceEntry(sourceKey: sourceKey, kind: .novel, url: url, title: "")
            if request.mode == .initial {
                let session = ChapterDirectorySession(source: source, entry: entry)
                let initial = try await session.open(newestFirst: !chaptersAscending, onDetails: { metadata in
                    guard !Task.isCancelled, self.fetchRequest == request else { return }
                    if self.localEntry == nil { self.details = metadata }
                })
                guard !Task.isCancelled, fetchRequest == request else { return }
                let target = chaptersAscending ? 0 : max(0, initial.page.total - 1)
                let visible = initial.page.total == 0 || initial.page.contains(target)
                    ? initial.page : try await session.page(containing: target)
                guard !Task.isCancelled, fetchRequest == request else { return }
                directory = session
                try await installDirectoryPage(visible, metadata: initial.details, session: session, requestID: request.id)
                return
            }
            if request.mode == .latest, source is any PagedChapterSource {
                try await refreshLatest(source: source, entry: entry, request: request)
                return
            }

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
                                           details: result.details, chapters: result.chapters,
                                           isPagedDirectory: isNativePagedSource)
            }
            guard !Task.isCancelled, fetchRequest == request else { return }

            details = result.details
            // Only complete chapter lists reach this boundary or the store.
            let session = ChapterDirectorySession(source: source, entry: entry, details: result.details,
                                                  chapters: result.chapters, newestFirst: !chaptersAscending)
            sourceChapters = await session.completeSnapshot() ?? []
            directory = localEntry == nil ? session : nil
            remoteFeed = nil
            directoryPages = []
            localFeed = nil
            latestCheckedAt = nil
            fetchedAt = .now
            refreshChapters()
            if let unread = fullDownloadUnread {
                fullDownloadUnread = nil
                try enqueueCompleteDownload(unread: unread, chapters: result.chapters)
            }
        } catch {
            guard !Task.isCancelled, fetchRequest == request else { return }
            if force && hadCompleteFetch {
                refetchError = error.localizedDescription
            } else {
                retryFetchMode = request.mode
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Normal refresh checks a fresh latest window, with at most one adjacent
    /// predecessor to validate overlap with a saved authoritative tail.
    /// Refetch All is the only explicit exhaustive request.
    private func refreshLatest(source: any CatalogSource, entry: SourceEntry,
                               request: FetchRequest) async throws {
        let baseline = localEntry?.lastUpdate
        let tail = allChapters.map(\.position).max()
        let session = ChapterDirectorySession(source: source, entry: entry)
        let latest = try await session.open(newestFirst: true, onDetails: { _ in })
        guard !Task.isCancelled, fetchRequest == request else { throw CancellationError() }

        var observationPages = [latest.page]
        if localEntry != nil, let tail, latest.page.offset > tail, latest.page.offset > 0 {
            let predecessor = try await session.page(containing: latest.page.offset - 1)
            observationPages.insert(predecessor, at: 0)
        }
        guard !Task.isCancelled, fetchRequest == request else { throw CancellationError() }

        if let localEntry {
            let previousSpan = remoteFeed == nil ? feedSpan : nil
            let previousFilter = feedFilterKey
            let previousAscending = chaptersAscending
            let merger = LibraryUpdateMerger(container: modelContext.container)
            let observed = try await merger.observeLatest(id: localEntry.persistentModelID,
                details: latest.details, pages: observationPages, expectedLastUpdate: baseline)
            guard !Task.isCancelled, fetchRequest == request else { throw CancellationError() }
            switch observed {
            case .needsReconciliation:
                refetchError = "The source chapter list changed. Use Refetch All to reconcile the complete directory."
                return
            case .unchanged, .appended:
                // The saved full directory remains authoritative and the reader
                // can navigate it offline. No fresh sparse feed replaces it.
                directory = nil
                directoryPages = []
                remoteFeed = nil
                details = latest.details
                let presentationUnchanged = previousFilter == feedFilterKey && previousAscending == chaptersAscending
                if presentationUnchanged, let previousSpan, !previousSpan.range.isEmpty {
                    localFeed = previousSpan
                    localFeedFilterKey = previousFilter
                }
                latestCheckedAt = .now
                refreshChapters()
                return
            case .partial:
                break
            }
        }

        // Browse or saved partial: restart a validated contiguous feed at the
        // requested sort edge, never mix old ordinals with a fresh revision.
        let visible = chaptersAscending && latest.page.offset > 0
            ? try await session.page(containing: 0) : latest.page
        let pages = await session.loadedPages()
        guard !Task.isCancelled, fetchRequest == request else { throw CancellationError() }
        if let localEntry, !observationPages.contains(visible) {
            try await LibraryUpdateMerger(container: modelContext.container)
                .updatePage(id: localEntry.persistentModelID, details: latest.details, page: visible)
        }
        guard !Task.isCancelled, fetchRequest == request else { throw CancellationError() }
        directory = session
        directoryPages = pages
        remoteFeed = ChapterFeedSpan(page: visible)
        localFeed = nil
        sourceChapters = []
        fetchedAt = nil
        details = latest.details
        latestCheckedAt = .now
        refreshChapters()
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

    private func manageLibrary() {
        guard !isAddingToLibrary else { return }

        let morph = AppMotion.glassMorph(reduceMotion: reduceMotion)

        if localEntry?.inLibrary == true {
            showLibraryCategories = true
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
            let merger = LibraryUpdateMerger(container: container)
            let id: PersistentIdentifier
            do {
                if let directory, let available = await directory.completeSnapshot() {
                    if isNativePagedSource {
                        id = try await merger.add(entry: seed, chapters: available, isPagedDirectory: true)
                    } else {
                        id = await merger.add(entry: seed, chapters: available)
                    }
                } else if let directory {
                    id = try await merger.add(entry: seed, pages: await directory.loadedPages())
                } else if isNativePagedSource && fetchedAt != nil {
                    id = try await merger.add(entry: seed, chapters: chapters, isPagedDirectory: true)
                } else {
                    id = await merger.add(entry: seed, chapters: chapters)
                }
            } catch {
                isAddingToLibrary = false
                refetchError = error.localizedDescription
                return
            }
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
            showLibraryCategories = true
            if let directory, remoteFeed != nil {
                do {
                    let pages = await directory.loadedPages()
                    for page in pages {
                        try await merger.updatePage(id: added.persistentModelID, details: details, page: page)
                    }
                    refreshChapters()
                } catch {
                    refetchError = error.localizedDescription
                }
            } else if let fresh = details, let fetchedAt, fetchedAt != previousFetch,
               fresh != seed || sourceChapters != chapters {
                // The fetch may have finished while the browse entry was being
                // added. Reconcile only the complete snapshot; never seed an
                // interrupted index as a library's authoritative chapter list.
                do {
                    try await LibraryUpdateMerger(container: container).updateOne(
                        id: added.persistentModelID, details: fresh, chapters: sourceChapters, isPagedDirectory: isNativePagedSource)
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
            kind: localEntry?.kind ?? sourceEntry?.kind ?? .novel,
            directory: readerDirectory, chapterPosition: readerDirectory == nil ? nil : chapter.position
        )
    }

    private func continueReading() {
        if remoteFeed != nil, !hasCompleteDirectory {
            if let resumeChapter { openReader(resumeChapter) }
            else if let resumePosition { selectChapterPage(resumePosition, readAfter: true) }
        } else if let resumeChapter {
            navigateToChapter = resumeChapter
        }
    }

    /// Hold on "Continue reading": scroll the list to the chapter it would open.
    /// A filter or search that hides that chapter is cleared first, or there
    /// would be no row to scroll to.
    private func scrollToCurrentChapter() {
        hideKeyboard()
        let intent = chapterScroll.beginIntent()
        guard let resumeChapter else {
            if let resumePosition, remoteFeed != nil {
                selectedFilter = .all
                chapterSearch = ""
                selectChapterPage(resumePosition, scrollIntent: intent)
            }
            return
        }
        if !pagedChapters.contains(where: { $0.id == resumeChapter.id }) {
            selectedFilter = .all
            chapterSearch = ""
        }
        if remoteFeed == nil {
            let oldest = ChapterOrder.oldestFirst(filteredChapters)
            if let index = oldest.firstIndex(where: { $0.id == resumeChapter.id }), !feedSpan.contains(index) { selectChapterPage(index) }
        } else if let page = remoteFeed, !page.contains(resumeChapter.position) {
            selectChapterPage(resumeChapter.position, scrollIntent: intent)
            return
        }
        requestChapterScroll(ChapterScrollRequest(id: resumeChapter.id), intent: intent)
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

/// Membership is the actual SwiftData relationship for one entry. Category
/// names, flags, order and other titles are never rewritten here.
private struct EntryLibraryCategories: View {
    let entry: Entry
    let removeFromLibrary: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.appDismiss) private var dismiss
    @Query(sort: \Category.order) private var categories: [Category]
    @State private var memberIDs: Set<PersistentIdentifier> = []
    @State private var confirmRemoval = false
    @State private var saveError: String?

    var body: some View {
        AppNavigationStack {
            List {
                Section {
                    if categories.isEmpty {
                        Text("No categories yet. Create your own in More → Categories.")
                            .foregroundStyle(AppTheme.mutedForeground)
                    }
                    ForEach(categories) { category in
                        let selected = memberIDs.contains(category.persistentModelID)
                        Button { toggle(category) } label: {
                            HStack {
                                Text(category.name)
                                Spacer()
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? AppTheme.selectionAccent : AppTheme.quietForeground)
                                    .accessibilityHidden(true)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                } header: {
                    Text(entry.displayTitle).textCase(nil)
                } footer: {
                    Text("A title can belong to several categories, or none.")
                }
                Section {
                    Button("Remove from library", role: .destructive) { confirmRemoval = true }
                }
            }
            .appNavigationTitle("Library categories")
            .navigationBarTitleDisplayMode(.inline)
            .appToolbar {
                AppToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { memberIDs = Set(entry.categories.map(\.persistentModelID)) }
            .appConfirmationDialog("Remove this title from your library?",
                                   isPresented: $confirmRemoval, titleVisibility: .visible) {
                Button("Remove from library", role: .destructive, action: removeFromLibrary)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your chapters and reading history are kept.")
            }
            .appAlert("Couldn't change category", isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } }
            )) { Button("OK", role: .cancel) {} } message: { Text(saveError ?? "") }
        }
    }

    private func toggle(_ category: Category) {
        let previous = entry.categories
        let id = category.persistentModelID
        if previous.contains(where: { $0.persistentModelID == id }) {
            entry.categories.removeAll { $0.persistentModelID == id }
        } else {
            entry.categories.append(category)
        }
        do {
            try modelContext.save()
            memberIDs = Set(entry.categories.map(\.persistentModelID))
            Haptics.shared.selection()
        } catch {
            entry.categories = previous
            saveError = error.localizedDescription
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

/// A performance-optimized ScrollView wrapper that isolates scroll offset tracking
struct EntryDetailScrollView<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var scrollRequest: ChapterScrollRequest? = nil
    /// Called once the page has settled on the requested row.
    var onArrive: (UUID) -> Void = { _ in }
    var onUserScroll: () -> Void = {}
    let content: Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content
            }
            // Respect native navigation safe area and native offset adjustment
            // when metadata, rows or safe insets change. A user's scroll must
            // always win over a late chapter-page fetch.
            .scrollDismissesKeyboard(.interactively)
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { onUserScroll() }
            }
            .task(id: scrollRequest?.token) {
                guard let request = scrollRequest else { return }
                // The rows have been installed before scrolling; let SwiftUI
                // settle their identities. A newer request cancels this task.
                await Task.yield()
                guard !Task.isCancelled else { return }
                if request.preserveAnchor {
                    proxy.scrollTo(request.id, anchor: .top)
                    await Task.yield()
                } else {
                    withAnimation(AppMotion.layoutSettle(reduceMotion: reduceMotion)) {
                        proxy.scrollTo(request.id, anchor: .center)
                    }
                    try? await Task.sleep(for: .milliseconds(reduceMotion ? 0 : 350))
                }
                guard !Task.isCancelled else { return }
                onArrive(request.token)
            }
        }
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
