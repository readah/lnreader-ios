// ChapterListView.swift
// Sortable, filterable chapter list. Pagination and filtering are driven
// from the parent (EntryDetailView); this view only renders what it receives.

import SwiftData
import SwiftUI

struct ChapterListView: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let entry: Entry?
    var allChapters: [ChapterDisplay] = []
    let chapters: [ChapterDisplay]
    let totalCount: Int
    let filteredCount: Int
    let unreadCount: Int
    let downloadedCount: Int
    /// Print each chapter's number beside its title (novels).
    var showsChapterNumbers = false
    /// A row to light briefly, after the page scrolls to it.
    var highlightedChapterID: String? = nil
    /// Per-entry scanlator priority, when the parent owns one.
    var scanlatorSettings: ScanlatorSettings? = nil
    /// Precomputed sorted scanlator names when the parent already scanned the list.
    var precomputedScanlators: [String]? = nil
    let sourceKey: String
    /// The chapter list is still being fetched. Without this the screen said
    /// "No chapters yet" while the request was in flight.
    var isLoading: Bool = false
    /// Hold-to-select state, owned by the screen so its action bar can pin.
    var selection: ChapterSelection? = nil
    @Binding var selectedFilter: ChapterFilter
    @Binding var searchText: String
    /// When the list was last fetched, or that it is being fetched now.
    var fetchStatus: String? = nil
    var directory: ChapterDirectorySession? = nil
    var loadedCount = 0
    var feedTotal = 0
    var hasMoreBefore = false
    var hasMoreAfter = false
    var isPaging = false
    var pageControlsDisabled = false
    var searchLimitedToLoaded = false
    var pageError: String?
    var onLoadMore: ((Bool) -> Void)?
    var onRetryPage: (() -> Void)?
    @AppStorage(ChapterOrder.ascendingKey) private var ascending = false
    /// Colour from the open book's cover, when Settings › Appearance turns it on.
    @Environment(\.coverTint) private var coverTint
    @Environment(\.coverTintStrength) private var tintStrength
    @State private var visibleTrailingID: String?
    @State private var showScanlators = false
    @FocusState private var searchFocused: Bool

    private var isFiltered: Bool { selectedFilter != .all || !searchText.isEmpty }
    private var searchField: some View {
        HStack(spacing: 8) {
            AppIcon(systemName: "magnifyingglass", size: 15)
                .foregroundStyle(AppTheme.mutedForeground)
                .accessibilityHidden(true)
            TextField(searchLimitedToLoaded ? "Search loaded chapters" : "Find a chapter", text: $searchText)
                .font(.subheadline)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($searchFocused)
                .onSubmit { searchFocused = false }
            if !searchText.isEmpty {
                Button { searchText = "" } label: {
                    AppIcon(systemName: "xmark.circle.fill", size: 15)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear chapter search")
            }
        }
        .foregroundStyle(AppTheme.foreground)
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(minHeight: 44)
        .background(AppTheme.panel, in: .rect(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7).strokeBorder(AppTheme.subtleBorder)
                .allowsHitTesting(false)
        }
    }

    /// Every scanlator in the list, for the scanlator sheet.
    private var scanlators: [String] {
        if let precomputedScanlators { return precomputedScanlators }
        return Set((allChapters.isEmpty ? chapters : allChapters).compactMap(\.scanlator).filter { !$0.isEmpty }).sorted()
    }

    private var hasActiveScanlatorRules: Bool { scanlatorSettings?.hasActiveRules ?? false }

    /// The list's only menu: order, filter, and scanlators when there are any.
    /// Entry-wide actions (downloads, tracking) live in `EntryActionBar`.
    private var filterMenu: some View {
        AppMenu {
            AppPicker("Order", selection: $ascending) {
                AppLabel("Newest first", systemName: "arrow.down", size: 17, relativeTo: .body).tag(false)
                AppLabel("Oldest first", systemName: "arrow.up", size: 17, relativeTo: .body).tag(true)
            }
            AppPicker("Filter chapters", selection: $selectedFilter) {
                ForEach(ChapterFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            if scanlatorSettings != nil, !scanlators.isEmpty {
                Section {
                    Button { showScanlators = true } label: {
                        AppLabel("Scanlators…", systemName: hasActiveScanlatorRules ? "person.2.fill" : "person.2", size: 17, relativeTo: .body)
                    }
                }
            }
        } label: {
            AppIcon(systemName: selectedFilter != .all || hasActiveScanlatorRules
                    ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease", size: 17)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppPlainButtonStyle())
        .accessibilityLabel("Sort and filter chapters")
    }


    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let headerLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
            headerLayout {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Chapters").font(.title3.weight(.semibold))
                        .foregroundStyle(AppTheme.foreground)
                        .accessibilityAddTraits(.isHeader)
                    if !isLoading || totalCount > 0 {
                        Text("\(unreadCount) unread · \(downloadedCount) downloaded" +
                             (searchLimitedToLoaded ? " in known chapters" : ""))
                            .font(.caption.monospacedDigit()).foregroundStyle(AppTheme.mutedForeground)
                    }
                    if let fetchStatus {
                        Text(fetchStatus)
                            .font(.caption).foregroundStyle(AppTheme.mutedForeground)
                    }
                }
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                filterMenu.foregroundStyle(AppTheme.foreground)
            }
            searchField
            Text(chapterCountLabel)
                .font(.caption.weight(.medium).monospacedDigit())
                .foregroundStyle(AppTheme.mutedForeground)

            // Only a jump into the middle leaves a previous window. A leading
            // row appearing is also how the reader scrolls upward to the book
            // header, so it must never issue a prepend and force an anchor.
            if hasMoreBefore { feedControl(before: true) }
            if chapters.isEmpty && isLoading {
                // Initial fetch progress is shown in the pinned refresh
                // button. Preserve the loading card's size below the fold.
                Text("Waiting for chapters…")
                    .font(Typography.small).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .background(AppTheme.panel, in: .rect(cornerRadius: 8))
            } else if chapters.isEmpty {
                ContentUnavailableView(isFiltered ? (searchLimitedToLoaded ? "No matches in loaded chapters" : "No matching chapters") : "No chapters yet", systemImage: "text.magnifyingglass")
            } else if (entry?.kind ?? chapters.first?.kind ?? .novel) == .manga {
                chapterRows(audioCounts: [:])
            } else {
                let bookPath = entry?.url ?? chapters.first?.entryURL ?? ""
                let bookId = TTSBookIdentity.make(pluginId: sourceKey, novelPath: bookPath)
                NovelAudioCountsReader(bookId: bookId) { audioCounts in
                    chapterRows(audioCounts: audioCounts)
                }
            }
            feedControl(before: false)
        }
        .padding(.top, 16)
        .overlay(alignment: .top) {
            Rectangle().fill(AppTheme.subtleBorder).frame(height: 1).accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        // The first short native window may become visible while its fetch
        // task is still retiring. Recheck the actual visible edge when idle.
        .onChange(of: isPaging || pageControlsDisabled) {
            triggerVisibleEdge()
        }
        .appSheet(isPresented: $showScanlators) {
            if let scanlatorSettings {
                ScanlatorSettingsView(
                    settings: scanlatorSettings,
                    scanlators: scanlators
                )
            }
        }
    }

    private var chapterCountLabel: String {
        if isLoading && totalCount == 0 { return "Loading chapter list…" }
        if isFiltered {
            return "\(filteredCount) matching chapters" + (searchLimitedToLoaded ? " loaded" : "")
        }
        if loadedCount < feedTotal {
            return searchLimitedToLoaded ? "\(loadedCount) of \(feedTotal) chapters loaded" : "Showing \(loadedCount) of \(feedTotal) chapters"
        }
        return "\(totalCount) chapters"
    }

    /// A footer retries an interrupted append; a leading control is only
    /// relevant after a jump into the middle of a directory.
    @ViewBuilder private func feedControl(before: Bool) -> some View {
        if !before && isPaging {
            ProgressView("Loading more chapters…").frame(maxWidth: .infinity)
        } else if !before, let pageError {
            VStack(alignment: .leading, spacing: 8) {
                Text(pageError).font(Typography.small).foregroundStyle(.secondary)
                if let onRetryPage { Button("Retry", action: onRetryPage) }
            }
        } else if (before ? hasMoreBefore : hasMoreAfter), !isPaging {
            Button(before ? "Load earlier chapters" : "Load more chapters") { onLoadMore?(before) }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.primaryFill)
                .disabled(pageControlsDisabled || pageError != nil)
                .frame(maxWidth: .infinity)
        }
    }

    private func rowVisible(_ index: Int, id: String, visible: Bool) {
        guard index == max(0, chapters.count - 4) else { return }
        if visible {
            visibleTrailingID = id
            triggerVisibleEdge()
        } else if visibleTrailingID == id {
            visibleTrailingID = nil
        }
    }

    private func triggerVisibleEdge() {
        guard !isPaging, !pageControlsDisabled, pageError == nil, hasMoreAfter,
              !(searchLimitedToLoaded && isFiltered), !chapters.isEmpty else { return }
        if visibleTrailingID == chapters[max(0, chapters.count - 4)].id { onLoadMore?(false) }
    }

    private func chapterRows(audioCounts: [String: Int]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(chapters.enumerated()), id: \.element.id) { index, chapter in
                let joins = selection?.neighbours(at: index, in: chapters) ?? (above: false, below: false)
                let selected = selection?.paths.contains(chapter.path) == true
                ChapterRow(chapter: chapter, entry: entry, sourceKey: sourceKey,
                           selection: selection,
                           joinsAbove: joins.above, joinsBelow: joins.below,
                           showsNumber: showsChapterNumbers,
                           audioCount: audioCounts[chapter.path] ?? 0,
                           directory: directory)
                    .onScrollVisibilityChange(threshold: 0.5) { visible in
                        rowVisible(index, id: chapter.id, visible: visible)
                    }
                    .onDisappear { rowVisible(index, id: chapter.id, visible: false) }
                    .overlay {
                        if chapter.id == highlightedChapterID {
                            Rectangle()
                                .fill(coverTint?.opacity(0.10 + tintStrength * 0.16) ?? AppTheme.primaryFill.opacity(0.16))
                                .allowsHitTesting(false)
                                .transition(.opacity)
                        }
                    }
                // No rule inside or at the edge of a selected block.
                if index + 1 < chapters.count {
                    Rectangle().fill(AppTheme.subtleBorder)
                        .frame(height: 0.5).padding(.leading, 16)
                        .opacity(selected || joins.below ? 0 : 1)
                }
            }
        }
        .coordinateSpace(name: ChapterSelection.coordinateSpace)
        .chapterDragSelection(selection, orderedPaths: { chapters.map(\.path) })
        .background {
            if let coverTint, tintStrength > 0 {
                coverTint.opacity(tintStrength * 0.06)
            }
        }
    }
}

/// Isolates `TTSOfflineLibrary` observation to novel chapter lists so manga
/// views never instantiate the TTS library and each row does an O(1) lookup.
private struct NovelAudioCountsReader<Content: View>: View {
    @ObservedObject private var audioLibrary = TTSOfflineLibrary.shared
    let bookId: String
    @ViewBuilder let content: ([String: Int]) -> Content

    var body: some View {
        content(audioLibrary.availableCounts(forBook: bookId))
    }
}

// MARK: - Unified Chapter Display

/// Bridges a stored chapter and a source chapter into a single displayable type.
///
/// The two sources of chapters differ (SwiftData rows carry read state, source
/// rows do not), so the list only ever renders this value.
struct ChapterDisplay: Identifiable, Hashable {
    let id: String
    let name: String
    let path: String
    /// Release date, formatted on demand.
    ///
    /// It used to be a `String` formatted inside the initializer, which meant
    /// building and running a date formatter for every chapter in the book —
    /// thousands of them — to display ten rows.
    let releaseDate: Date?
    let unread: Bool
    let bookmarked: Bool
    let downloaded: Bool
    let progress: Int?
    let isInProgress: Bool
    let position: Int
    let chapterNumber: Double?
    /// Which group released this chapter, when the source says.
    let scanlator: String?
    /// Ordering key that does not depend on how the source listed the chapters.
    /// MangaFire returns newest-first, most novel sources oldest-first, so
    /// `position` is not comparable across sources — the number is.
    let sortNumber: Double
    let sourceKey: String
    let entryURL: String?
    /// Which reader opens this chapter. Needed because a browse result has no
    /// stored entry to ask.
    let kind: ContentKind
    /// Stored chapters only: `Chapter.hidden`. A source chapter has no stored
    /// decision yet, so `ScanlatorRules` is applied to those at the call site.
    let hidden: Bool

    /// Both search surfaces match exact fractional numbers and scanlator
    /// names, retaining every matching release. The full directory prints
    /// ordinals for both kinds; the detail view prints them for novels only.
    func matchesSearch(_ query: String, number: Double?, showsOrdinal: Bool) -> Bool {
        if query.isEmpty || name.localizedCaseInsensitiveContains(query)
            || scanlator?.localizedCaseInsensitiveContains(query) == true { return true }
        guard let number, number.isFinite else { return false }
        return chapterNumber == number || (showsOrdinal && Double(position) + 1 == number)
    }

    /// Shared so a row does not rebuild a format style per access.
    private static let releaseStyle = Date.FormatStyle()

    var releaseTime: String? {
        releaseDate.map { $0.formatted(Self.releaseStyle) }
    }

    init(
        chapter: Chapter,
        position: Int? = nil,
        sourceKey: String? = nil,
        entryURL: String? = nil,
        kind: ContentKind? = nil,
        isLocal: Bool? = nil,
        downloaded: Bool? = nil
    ) {
        self.id = chapter.url
        self.name = chapter.name
        self.path = chapter.url
        self.releaseDate = chapter.dateUpload
        self.unread = !chapter.read
        self.bookmarked = chapter.bookmark
        self.progress = chapter.progress > 0 ? Int(chapter.progress) : nil
        self.isInProgress = chapter.isInProgress
        self.position = position ?? chapter.sourceOrder
        self.chapterNumber = chapter.chapterNumber >= 0 ? chapter.chapterNumber : nil
        self.scanlator = chapter.scanlator
        self.sortNumber = chapter.chapterNumber >= 0
            ? chapter.chapterNumber
            : Double((position ?? chapter.sourceOrder) + 1)
        // The values below live on the entry or on the download row, so reading
        // them through `chapter` faults a row per chapter — 1,200 of them for a
        // long manga, on the main actor, every time the list is rebuilt. A
        // caller that already has them passes them in.
        if let sourceKey, let entryURL, let kind {
            self.sourceKey = sourceKey
            self.entryURL = entryURL
            self.kind = kind
        } else {
            self.sourceKey = chapter.entry?.sourceKey ?? ""
            self.entryURL = chapter.entry?.url
            self.kind = chapter.entry?.kind ?? .novel
        }
        if let downloaded {
            self.downloaded = downloaded
        } else if let isLocal {
            // A local book is on disk by definition; anything else needs a
            // finished download.
            self.downloaded = isLocal || chapter.downloadItem?.state == .completed
        } else {
            self.downloaded = chapter.isDownloaded
        }
        self.hidden = chapter.hidden
    }

    init(
        sourceChapter: SourceChapter,
        position: Int,
        sourceKey: String = "",
        entryURL: String? = nil,
        kind: ContentKind = .novel
    ) {
        self.id = sourceChapter.url
        self.name = sourceChapter.name
        self.path = sourceChapter.url
        self.releaseDate = sourceChapter.dateUpload
        self.unread = true
        self.bookmarked = false
        self.downloaded = false
        self.progress = nil
        self.isInProgress = false
        self.position = position
        self.chapterNumber = sourceChapter.chapterNumber >= 0 ? sourceChapter.chapterNumber : nil
        self.scanlator = sourceChapter.scanlator
        let parsed = sourceChapter.chapterNumber >= 0
            ? sourceChapter.chapterNumber
            : ChapterRecognition.parseChapterNumber(sourceChapter.name)
        self.sortNumber = parsed >= 0 ? parsed : Double(position + 1)
        self.sourceKey = sourceKey
        self.entryURL = entryURL
        self.kind = kind
        self.hidden = false
    }

    /// A stored chapter whose values the caller already holds.
    ///
    /// The manga reader fetches its list on a background context and has plain
    /// values rather than a `Chapter` row to hand over.
    init(
        stored chapter: StoredChapter,
        position: Int,
        sourceKey: String,
        entryURL: String?,
        kind: ContentKind
    ) {
        self.id = chapter.url
        self.name = chapter.name
        self.path = chapter.url
        self.releaseDate = chapter.dateUpload
        self.unread = !chapter.read
        self.bookmarked = chapter.bookmark
        self.downloaded = chapter.downloaded
        self.progress = chapter.progress > 0 ? Int(chapter.progress) : nil
        self.isInProgress = !chapter.read && chapter.progress > 0
        self.position = position
        self.chapterNumber = chapter.chapterNumber >= 0 ? chapter.chapterNumber : nil
        self.scanlator = chapter.scanlator
        self.sortNumber = chapter.chapterNumber >= 0 ? chapter.chapterNumber : Double(position + 1)
        self.sourceKey = sourceKey
        self.entryURL = entryURL
        self.kind = kind
        self.hidden = chapter.hidden
    }
}

/// A stored chapter as plain values, so a screen can read the list off the main
/// actor.
///
/// A `Chapter` belongs to the `ModelContext` that fetched it and cannot be
/// handed to another one, so a background fetch has to return this instead. It
/// carries what the chapter lists show and the identifier that turns back into
/// the row — for a write, or for state the list does not display (`lastPageRead`,
/// which is read from the row).
struct StoredChapter: Sendable {
    /// The row, for the one write that needs a `Chapter`.
    let id: PersistentIdentifier
    let url: String
    let name: String
    let chapterNumber: Double
    let scanlator: String?
    /// The source's own index, `0` = oldest. The tie-break when two chapters
    /// carry the same number.
    let sourceOrder: Int
    let dateUpload: Date?
    let read: Bool
    let bookmark: Bool
    let progress: Double
    let hidden: Bool
    let downloaded: Bool
}

/// A row's `position` is its index in the source's list, `0` = oldest — the same
/// invariant `ChapterOrder` keeps for a stored chapter's `sourceOrder`.
extension ChapterDisplay: ChapterOrdered {
    var orderIndex: Int { position }
    var orderIdentity: String { path }
}

/// Bounded chapter pages keep navigation manageable even for very long novels.
struct ChapterDirectoryView: View {
    @Environment(\.appDismiss) private var dismiss
    @Environment(\.coverTint) private var coverTint
    @AppStorage(AppearanceTint.strengthKey) private var tintStrength = AppearanceTint.defaultStrength
    let entry: Entry?
    let sourceEntry: SourceEntry?
    /// Complete oldest-first reading order from the reader, including its
    /// existing scanlator decisions. Display order is applied exactly once.
    let chapters: [ChapterDisplay]
    let sourceKey: String
    let currentChapterPath: String?
    var onSelect: ((ChapterDisplay) -> Void)? = nil
    var onClose: (() -> Void)? = nil
    let initialSearch: String
    let initialFilter: ChapterFilter

    init(entry: Entry?, chapters: [ChapterDisplay], sourceKey: String, currentChapterPath: String?, onSelect: ((ChapterDisplay) -> Void)? = nil, onClose: (() -> Void)? = nil, initialSearch: String = "", initialFilter: ChapterFilter = .all, sourceEntry: SourceEntry? = nil) {
        self.entry = entry; self.sourceEntry = sourceEntry; self.chapters = chapters; self.sourceKey = sourceKey; self.currentChapterPath = currentChapterPath
        self.onSelect = onSelect; self.onClose = onClose; self.initialSearch = initialSearch; self.initialFilter = initialFilter
        self._search = State(initialValue: initialSearch); self._selectedFilter = State(initialValue: initialFilter)
    }

    @AppStorage(ChapterOrder.ascendingKey) private var ascending = false
    @State private var search = ""
    @State private var selectedFilter: ChapterFilter = .all
    @State private var span: ChapterFeedSpan?
    @State private var feedKey: FeedKey?
    @State private var jumpNumber = ""
    @State private var jumpError: String?
    @State private var initialized = false
    @State private var scrollTarget: String?
    @State private var scrollToTop = false
    @State private var scrollRequest = UUID()
    @State private var hasUserScrolled = false
    @State private var visibleEdges: Set<Bool> = []
    @State private var selection = ChapterSelection()
    @FocusState private var jumpFocused: Bool
    private let batchSize = SourceChapterPage.maximumCount

    private struct FeedKey: Equatable {
        let search: String
        let filter: ChapterFilter
        let ascending: Bool
    }

    private var key: FeedKey { FeedKey(search: search, filter: selectedFilter, ascending: ascending) }

    private var filtered: [ChapterDisplay] {
        let displayed = ascending ? chapters : Array(chapters.reversed())
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = Double(query)
        return displayed.filter { chapter in
            let included: Bool
            switch selectedFilter {
            case .all: included = true
            case .unread: included = chapter.unread
            case .downloaded: included = chapter.downloaded
            case .bookmarked: included = chapter.bookmarked
            }
            return included && chapter.matchesSearch(query, number: number, showsOrdinal: true)
        }
    }

    /// The complete directory is already local. Keep the accumulated span in
    /// display-index order, rather than using sparse provider ordinals as indexes.
    private func initialSpan(_ items: [ChapterDisplay], anchor: String?) -> ChapterFeedSpan {
        let index = anchor.flatMap { path in items.firstIndex { $0.path == path } } ?? 0
        let start = index / batchSize * batchSize
        return ChapterFeedSpan(range: start..<min(items.count, start + batchSize), total: items.count)
    }

    private func window(_ items: [ChapterDisplay]) -> ChapterFeedSpan {
        if let span, feedKey == key, span.total == items.count { return span }
        let anchor = !initialized && search.isEmpty && selectedFilter == .all ? currentChapterPath : nil
        return initialSpan(items, anchor: anchor)
    }

    var body: some View { screen() }

    /// Keep the list instance and row IDs stable as the visible span grows.
    private func screen() -> some View {
        let items = filtered
        let window = window(items)
        let rows = Array(items[window.range])
        let paths = items.map(\.path)
        let configuration = key

        return AppNavigationStack {
            ScrollViewReader { proxy in
            List {
                Section {
                    HStack(spacing: 12) {
                        EntryCoverView(url: entry?.displayThumbnailURL ?? sourceEntry?.thumbnailURL, aspectRatio: LayoutConstants.coverAspectRatio).frame(width: 42, height: 60)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry?.displayTitle ?? sourceEntry?.title ?? "Chapters").font(.headline).lineLimit(2)
                            Text("\(chapters.count) chapters").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { goToCurrent() } label: { AppLabel("Go to current chapter", systemName: "location.fill", size: 17, relativeTo: .body).labelStyle(.iconOnly) }
                            .buttonStyle(AppBorderlessButtonStyle())
                            .tint(coverTint)
                    }
                    HStack {
                        Label { TextField("Jump to chapter", text: $jumpNumber).keyboardType(.numberPad).focused($jumpFocused) } icon: { AppIcon(systemName: "number", size: 12, relativeTo: .caption) }
                        Button("Go", action: jump).buttonStyle(AppBorderlessButtonStyle()).disabled(jumpNumber.isEmpty)
                            .tint(coverTint)
                    }
                    if let jumpError { Text(jumpError).font(.caption).foregroundStyle(AppTheme.destructive) }
                }.id("chapter-directory-header")
                Section {
                    if window.previousPosition(ascending: true) != nil {
                        feedEdge(leading: true, window: window, items: items, configuration: configuration)
                    }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, chapter in
                        directoryRow(chapter, index: index, rows: rows)
                    }
                    if rows.isEmpty { ContentUnavailableView("No chapters", systemImage: "text.magnifyingglass", description: Text("Try another number, title, or filter.")) }
                    if window.nextPosition(ascending: true) != nil {
                        feedEdge(leading: false, window: window, items: items, configuration: configuration)
                    }
                } header: {
                    Text(search.isEmpty && selectedFilter == .all
                        ? "\(window.range.count) loaded of \(items.count) chapters"
                        : "\(window.range.count) of \(items.count) matching chapters")
                }
            }
            .listStyle(.insetGrouped)
            .onScrollPhaseChange { _, phase in
                if phase == .interacting {
                    hasUserScrolled = true
                    if visibleEdges.contains(false) {
                        extend(leading: false, window: window, items: items, configuration: configuration)
                    } else if visibleEdges.contains(true) {
                        extend(leading: true, window: window, items: items, configuration: configuration)
                    }
                }
            }
            .coordinateSpace(name: ChapterSelection.coordinateSpace)
            .chapterDragSelection(entry == nil ? nil : selection, orderedPaths: { paths })
            .scrollDisabled(selection.isDragSelecting)
            .scrollContentBackground(.hidden)
            .background {
                EntryAtmosphericBackdrop(
                    coverURL: entry?.displayThumbnailURL ?? sourceEntry?.thumbnailURL,
                    tint: coverTint,
                    strength: tintStrength
                )
            }
            .appSearchable(text: $search, prompt: "Search every chapter")
            .appNavigationTitle("Chapters").navigationBarTitleDisplayMode(.large)
            .appToolbar {
                AppToolbarItem(placement: .topBarLeading) {
                    AppMenu {
                        AppPicker("Order", selection: $ascending) {
                            Text("Newest first").tag(false)
                            Text("Oldest first").tag(true)
                        }
                        AppPicker("Filter", selection: $selectedFilter) {
                            ForEach(ChapterFilter.allCases) { Text($0.rawValue).tag($0) }
                        }
                    } label: {
                        AppLabel("Sort and filter chapters", systemName: "line.3.horizontal.decrease.circle.fill", size: 17, relativeTo: .body)
                            .foregroundStyle(selectedFilter != .all ? (coverTint ?? .primary) : .primary)
                    }
                }
                AppToolbarItem(placement: .confirmationAction) { Button("Done") { if let onClose { onClose() } else { dismiss() } } }
            }
            .chapterSelectionToolbar(
                selection: selection, entry: entry, ordered: items,
                allChapters: chapters, sourceKey: sourceKey)
            .onChange(of: key) { previous, current in
                guard feedKey != current else { return }
                selection.end()
                if previous.ascending != current.ascending, previous.search == current.search,
                   previous.filter == current.filter {
                    reset(anchor: scrollTarget ?? currentChapterPath)
                } else { reset(anchor: nil) }
            }
            .onChange(of: chapters) { _, _ in
                if !initialized { initialize() }
                else if span?.total != filtered.count {
                    reset(anchor: scrollTarget ?? currentChapterPath)
                }
            }
            .onAppear { initialize() }
            .onChange(of: scrollRequest) { _, request in
                Task { @MainActor in
                    await Task.yield()
                    guard scrollRequest == request, let scrollTarget else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        proxy.scrollTo(scrollTarget, anchor: scrollToTop ? .top : .center)
                    }
                }
            }
            }
        }
    }

    private func feedEdge(leading: Bool, window: ChapterFeedSpan, items: [ChapterDisplay],
                          configuration: FeedKey) -> some View {
        Button {
            extend(leading: leading, window: window, items: items, configuration: configuration)
        } label: {
            Text("Load more chapters")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(AppPlainButtonStyle())
        .accessibilityLabel(leading ? "Load more chapters above" : "Load more chapters")
        // Viewport visibility, not List row prefetch, triggers a single adjacent batch.
        .onScrollVisibilityChange(threshold: 0.5) { visible in
            if visible {
                visibleEdges.insert(leading)
                if hasUserScrolled || selection.isDragSelecting {
                    extend(leading: leading, window: window, items: items, configuration: configuration)
                }
            } else { visibleEdges.remove(leading) }
        }
        // Near-edge List mounting is a fallback, but never load a batch just
        // because the initial programmatic jump mounted a sentinel.
        .onAppear {
            visibleEdges.insert(leading)
            if hasUserScrolled || selection.isDragSelecting {
                extend(leading: leading, window: window, items: items, configuration: configuration)
            }
        }
        .onDisappear { visibleEdges.remove(leading) }
        .id("directory-feed-edge-\(leading)-\(window.range.lowerBound)-\(window.range.upperBound)")
    }

    private func extend(leading: Bool, window: ChapterFeedSpan, items: [ChapterDisplay], configuration: FeedKey) {
        guard initialized, feedKey == configuration, key == configuration, span == window else { return }
        let position = leading ? window.previousPosition(ascending: true) : window.nextPosition(ascending: true)
        guard let position else { return }
        let start = position / batchSize * batchSize
        var expanded = window
        guard expanded.include(start..<min(items.count, start + batchSize)), expanded.range != window.range else { return }
        span = expanded
        if leading, !window.range.isEmpty {
            // The old first row stays visible while preceding rows are inserted.
            scrollTarget = items[window.range.lowerBound].path
            scrollToTop = true
            scrollRequest = UUID()
        }
    }

    private func initialize() {
        guard !initialized, !chapters.isEmpty else { return }
        initialized = true
        reset(anchor: initialSearch.isEmpty && initialFilter == .all ? currentChapterPath : nil)
    }

    private func reset(anchor: String?) {
        let items = filtered
        span = initialSpan(items, anchor: anchor)
        feedKey = key
        hasUserScrolled = false
        visibleEdges = []
        scrollTarget = anchor.flatMap { path in items.contains(where: { $0.path == path }) ? path : nil }
            ?? "chapter-directory-header"
        scrollToTop = anchor == nil
        scrollRequest = UUID()
    }

    private func goToCurrent() {
        search = ""; selectedFilter = .all
        reset(anchor: currentChapterPath)
        jumpError = nil; jumpFocused = false
    }

    private func jump() {
        guard let number = Int(jumpNumber), let chapter = chapters.first(where: { $0.position + 1 == number }) else {
            jumpError = "Enter a chapter number from this book."; return
        }
        search = ""; selectedFilter = .all
        reset(anchor: chapter.path)
        jumpNumber = ""; jumpError = nil; jumpFocused = false
    }

    /// One row of the directory `List`.
    ///
    /// Split out of the `ForEach` body: the inline row was an `HStack` of a
    /// ternaried number, a bracketed `if let`/`else`, a nested label `HStack`
    /// and a second `if`/`else if`, all in one expression — heavy enough that
    /// the type checker gave up on the whole `body`. Passing `rows` in keeps the
    /// run detection identical to what the list drew before.
    @ViewBuilder
    private func directoryRow(_ chapter: ChapterDisplay, index: Int, rows: [ChapterDisplay]) -> some View {
        let joins = selection.neighbours(at: index, in: rows)
        let picked = selection.paths.contains(chapter.path)
        HStack(spacing: 8) {
            Text(String(chapter.position + 1))
                .font(.caption.monospacedDigit())
                .foregroundStyle(chapter.path == currentChapterPath ? .primary : .secondary)
                .fontWeight(chapter.path == currentChapterPath ? .semibold : .regular)
                .frame(minWidth: 32)
            if let onSelect {
                Button { onSelect(chapter) } label: { selectableLabel(chapter) }
                    .buttonStyle(AppPlainButtonStyle())
            } else {
                ChapterRow(chapter: chapter, entry: entry, sourceKey: sourceKey,
                           selection: entry == nil ? nil : selection,
                           joinsAbove: joins.above, joinsBelow: joins.below)
                    .listRowInsets(EdgeInsets())
            }
        }
        .listRowSeparator(picked || joins.below ? .hidden : .automatic)
        .id(chapter.path)
    }

    /// The tappable half of a directory row when the sheet hands selection back
    /// to the caller rather than to `ChapterRow`.
    private func selectableLabel(_ chapter: ChapterDisplay) -> some View {
        HStack {
            Text(chapter.name)
                .font(.subheadline)
                .fontWeight(chapter.path == currentChapterPath ? .semibold : .regular)
                .foregroundStyle(.primary)
                .lineLimit(2)
            Spacer()
            if chapter.path == currentChapterPath {
                AppIcon(systemName: "book.fill", size: 17, relativeTo: .body)
                    .foregroundStyle(coverTint.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
            } else if chapter.bookmarked {
                AppIcon(systemName: "bookmark.fill", size: 17, relativeTo: .body)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }
}
