import SwiftUI
import SwiftData

struct ReaderChapterListSheet: View {
    let entry: Entry?
    let currentChapterPath: String
    var directory: ChapterDirectorySession? = nil
    var chapterPosition: Int? = nil
    let onSelectChapter: (ChapterDisplay, SourceChapterPage?) -> Void
    let onDismiss: () -> Void
    @State private var chapters: [ChapterDisplay] = []

    var body: some View {
        if let directory {
            PagedReaderChapterSheet(entry: entry, directory: directory,
                                    currentChapterPath: currentChapterPath, chapterPosition: chapterPosition,
                                    onSelect: { chapter, page in onSelectChapter(chapter, page) },
                                    onDismiss: onDismiss)
        } else {
            ChapterDirectoryView(entry: entry, chapters: chapters, sourceKey: entry?.sourceKey ?? "",
                currentChapterPath: currentChapterPath,
                onSelect: { onSelectChapter($0, nil) }, onClose: onDismiss)
                .onAppear(perform: load)
                // The rows are value snapshots, so a read-state change made in this
                // sheet has to rebuild them before the unread dot can go away.
                .onReceive(NotificationCenter.default.publisher(for: .lnreaderChapterReadChanged)) { _ in load() }
        }
    }

    private func load() {
        // The book is already here, so pass its identity to each display value.
        let key = entry?.sourceKey ?? ""
        chapters = ChapterOrder.oldestFirst(entry?.visibleChapters ?? []).map { ChapterDisplay(chapter: $0, sourceKey: key, entryURL: entry?.url, kind: .novel) }
    }
}

/// A provider-native feed of touching chapter windows. One request at a time;
/// never concatenate sparse cached ranges and call them adjacent. Selection
/// passes the original validated source page, not a recomputed page or ordinal.
private struct PagedReaderChapterSheet: View {
    let entry: Entry?
    let directory: ChapterDirectorySession
    let currentChapterPath: String
    let chapterPosition: Int?
    let onSelect: (ChapterDisplay, SourceChapterPage) -> Void
    let onDismiss: () -> Void
    @AppStorage(ChapterOrder.ascendingKey) private var ascending = false
    @Environment(\.modelContext) private var modelContext
    @State private var span: ChapterFeedSpan?
    @State private var pages: [Int: SourceChapterPage] = [:]
    @State private var rows: [ChapterDisplay] = []
    @State private var requestedPosition: Int?
    @State private var requestedChange: FeedChange = .replace
    @State private var requestID = UUID()
    @State private var loading = true
    @State private var error: String?
    @State private var jumpError: String?
    @State private var jump = ""
    @State private var search = ""
    @State private var scrollTarget: String?
    @State private var scrollToTop = false
    @State private var scrollRequest = UUID()
    @State private var automaticBlocked: Set<FeedChange> = []
    @State private var leadingVisible = false
    @State private var trailingVisible = false
    @State private var hasUserScrolled = false
    @FocusState private var jumpFocused: Bool

    private enum FeedChange: Hashable { case replace, append, prepend }

    var body: some View {
        let displayed = ascending ? rows : Array(rows.reversed())
        let filtered = search.isEmpty ? displayed : displayed.filter {
            $0.name.localizedCaseInsensitiveContains(search) || String($0.position + 1) == search.trimmingCharacters(in: .whitespaces)
        }

        return AppNavigationStack {
            ScrollViewReader { proxy in
                List {
                    Section {
                        HStack {
                            Text(entry?.displayTitle ?? directory.entry.title).font(.headline)
                            Spacer()
                            Button { focus(rows.first(where: { $0.path == currentChapterPath })?.position ?? chapterPosition) } label: {
                                AppLabel("Go to current chapter", systemName: "location.fill", size: 17, relativeTo: .body).labelStyle(.iconOnly)
                            }
                            .buttonStyle(AppBorderlessButtonStyle())
                        }
                        if let span {
                            Text("\(span.range.count) loaded of \(span.total) chapters")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        HStack {
                            TextField("Jump to chapter", text: $jump)
                                .keyboardType(.numberPad).focused($jumpFocused)
                            Button("Go", action: jumpToNumber)
                                .buttonStyle(AppBorderlessButtonStyle())
                                .disabled(jump.isEmpty)
                        }
                        if let jumpError { Text(jumpError).font(.caption).foregroundStyle(.secondary) }
                        if requestedChange == .replace {
                            if loading { ProgressView("Loading chapters…") }
                            else if let error {
                                Text(error).font(.caption).foregroundStyle(.secondary)
                                Button("Retry") { retry() }
                            }
                        }
                    }
                    if let span {
                        Section {
                            if span.previousPosition(ascending: ascending) != nil {
                                feedEdge(.prepend, span: span)
                            }
                            ForEach(filtered) { chapter in
                                Button {
                                    guard let page = pages.values.first(where: {
                                        $0.contains(chapter.position)
                                            && $0.chapters[chapter.position - $0.offset].url == chapter.path
                                    }) else { return }
                                    onSelect(chapter, page)
                                } label: { chapterRow(chapter) }
                                .buttonStyle(AppPlainButtonStyle())
                                .disabled(loading && requestedChange == .replace)
                                .id(chapter.path)
                            }
                            if filtered.isEmpty && !loading {
                                Text(search.isEmpty ? "No chapters in the loaded range" : "No matches in loaded chapters")
                                    .foregroundStyle(.secondary)
                            }
                            if span.nextPosition(ascending: ascending) != nil {
                                feedEdge(.append, span: span)
                            }
                        } header: {
                            if span.range.isEmpty { Text("Chapters") }
                            else { Text(search.isEmpty ? "Chapters \(span.range.lowerBound + 1)–\(span.range.upperBound)" : "\(filtered.count) matches in loaded chapters") }
                        }
                    }
                }
                .listStyle(.plain)
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting {
                        hasUserScrolled = true
                        if let span {
                            if trailingVisible { autoExtend(.append, span: span) }
                            else if leadingVisible { autoExtend(.prepend, span: span) }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(AppTheme.canvas)
                .tint(AppTheme.selectionAccent)
                .appSearchable(text: $search, prompt: "Search loaded chapters")
                .appNavigationTitle("Chapters").navigationBarTitleDisplayMode(.large)
                .appToolbar {
                    AppToolbarItem(placement: .topBarLeading) {
                        AppMenu {
                            AppPicker("Order", selection: $ascending) {
                                Text("Newest first").tag(false)
                                Text("Oldest first").tag(true)
                            }
                        } label: { AppLabel("Order chapters", systemName: "arrow.up.arrow.down", size: 17, relativeTo: .body) }
                    }
                    AppToolbarItem(placement: .confirmationAction) { Button("Done", action: onDismiss) }
                }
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
        .task(id: requestID) {
            guard loading else { return }
            let token = requestID
            let position = requestedPosition ?? chapterPosition
            let change = requestedChange, order = ascending
            await load(position, change: change, order: order, token: token)
        }
        .onChange(of: ascending) { _, _ in
            // A sort change invalidates any request made on the old visual edge.
            request(chapterPosition, change: .replace)
        }
        .onReceive(NotificationCenter.default.publisher(for: .lnreaderChapterReadChanged)) { _ in
            rows = pages.values.sorted { $0.offset < $1.offset }.flatMap(displayRows)
        }
    }

    private func feedEdge(_ change: FeedChange, span: ChapterFeedSpan) -> some View {
        VStack(spacing: 6) {
            if loading && requestedChange == change {
                ProgressView("Loading chapters…")
            } else if let error, requestedChange == change {
                Text(error).font(.caption).foregroundStyle(.secondary)
                Button("Retry") { retry() }.buttonStyle(AppBorderlessButtonStyle())
            } else {
                Button {
                    extend(change, expected: span)
                } label: {
                    Text("Load more chapters")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(AppPlainButtonStyle())
                .accessibilityLabel(change == .prepend ? "Load more chapters above" : "Load more chapters")
                .disabled(loading || error != nil)
                .onScrollVisibilityChange(threshold: 0.5) { visible in
                    // A search of loaded rows must not drain the entire remote
                    // catalogue just because it has few or no matches.
                    setEdge(change, visible: visible)
                    if visible { autoExtend(change, span: span) }
                }
                // List may mount its near-edge content before the viewport
                // callback. This fallback is also gated on real user scrolling.
                .onAppear {
                    setEdge(change, visible: true)
                    autoExtend(change, span: span)
                }
                .onDisappear { setEdge(change, visible: false) }
            }
        }
        .id("reader-feed-edge-\(change)-\(span.range.lowerBound)-\(span.range.upperBound)")
    }

    private func chapterRow(_ chapter: ChapterDisplay) -> some View {
        let current = chapter.path == currentChapterPath
        return HStack(spacing: 10) {
            Text(String(chapter.position + 1))
                .font(.caption.monospacedDigit())
                .foregroundStyle(current ? AppTheme.selectionAccent : AppTheme.mutedForeground)
                .frame(minWidth: 32, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                Text(chapter.name)
                    .font(.subheadline.weight(current ? .semibold : .regular))
                    .foregroundStyle(AppTheme.foreground)
                if let group = chapter.scanlator, !group.isEmpty {
                    Text(group).font(.caption).foregroundStyle(AppTheme.mutedForeground)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            if current {
                AppIcon(systemName: "book.fill", size: 16, relativeTo: .body)
                    .foregroundStyle(AppTheme.selectionAccent).accessibilityLabel("Current chapter")
            }
            if chapter.bookmarked {
                AppIcon(systemName: "bookmark.fill", size: 14, relativeTo: .body)
                    .foregroundStyle(AppTheme.mutedForeground).accessibilityLabel("Bookmarked")
            }
            if chapter.downloaded {
                AppIcon(systemName: "arrow.down.circle", size: 16, relativeTo: .body)
                    .foregroundStyle(AppTheme.mutedForeground).accessibilityLabel("Downloaded")
            }
        }
        .frame(minHeight: 50)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(current ? .isSelected : [])
    }

    private func request(_ position: Int?, change: FeedChange) {
        requestedPosition = position
        requestedChange = change
        loading = true
        error = nil
        jumpError = nil
        if change == .replace {
            search = ""
            hasUserScrolled = false
            automaticBlocked = []
            leadingVisible = false
            trailingVisible = false
        }
        requestID = UUID()
    }

    private func extend(_ change: FeedChange, expected: ChapterFeedSpan) {
        guard !loading, error == nil, span == expected else { return }
        let target = change == .prepend ? expected.previousPosition(ascending: ascending)
            : expected.nextPosition(ascending: ascending)
        guard let target else { return }
        request(target, change: change)
    }

    private func setEdge(_ change: FeedChange, visible: Bool) {
        if change == .prepend { leadingVisible = visible }
        else { trailingVisible = visible }
    }

    private func autoExtend(_ change: FeedChange, span: ChapterFeedSpan) {
        guard hasUserScrolled, search.isEmpty, !rows.isEmpty, !automaticBlocked.contains(change) else { return }
        extend(change, expected: span)
    }

    private func retry() { request(requestedPosition, change: requestedChange) }

    private func jumpToNumber() {
        guard let number = Int(jump), number > 0, let span, number <= span.total else {
            jumpError = "Enter a chapter number within this book."
            return
        }
        jump = ""
        jumpFocused = false
        focus(number - 1)
    }

    private func focus(_ position: Int?) {
        if let position, span?.contains(position) == true,
           let row = rows.first(where: { $0.position == position }) {
            // An explicit jump supersedes an in-flight edge load, even when
            // the destination is already present in the contiguous feed.
            loading = false
            requestID = UUID()
            error = nil
            jumpError = nil
            search = ""
            hasUserScrolled = false
            scrollTarget = row.path
            scrollToTop = false
            scrollRequest = UUID()
        } else { request(position, change: .replace) }
    }

    private func load(_ position: Int?, change: FeedChange, order: Bool, token: UUID) async {
        do {
            let first: SourceChapterPage?
            if await directory.totalCount() == nil {
                let opened = try await directory.open(newestFirst: !order, onDetails: { _ in })
                first = opened.page
            } else {
                first = nil
            }
            let total = await directory.totalCount() ?? 0
            let target = position ?? (order ? 0 : max(0, total - 1))
            let result: SourceChapterPage
            if let first, first.contains(target) || first.total == 0 { result = first }
            else if total == 0, let empty = await directory.loadedPages().first { result = empty }
            else { result = try await directory.page(containing: target) }
            guard !Task.isCancelled, requestID == token, ascending == order else { return }

            let newRows = displayRows(result)
            switch change {
            case .replace:
                span = ChapterFeedSpan(page: result)
                pages = [result.offset: result]
                rows = newRows
                scrollTarget = newRows.first(where: { $0.position == target })?.path
                    ?? (order ? newRows.first?.path : newRows.last?.path)
                scrollToTop = false
                scrollRequest = UUID()
            case .append, .prepend:
                guard var expanded = span, expanded.include(result), expanded != span else {
                    throw SourceError.parseFailed("Chapter directory page did not extend the loaded range")
                }
                let matchingRows = search.isEmpty ? rows : rows.filter {
                    $0.name.localizedCaseInsensitiveContains(search) || String($0.position + 1) == search.trimmingCharacters(in: .whitespaces)
                }
                let prependedAnchor = order ? matchingRows.first?.path : matchingRows.last?.path
                pages[result.offset] = result
                let known = Set(rows.map(\.path))
                let added = newRows.filter { !known.contains($0.path) }
                rows = (rows + added).sorted { $0.position < $1.position }
                span = expanded
                // A page containing only hidden rows must not repeatedly fire
                // the same visible sentinel and silently fetch the whole book.
                if added.isEmpty { automaticBlocked.insert(change) }
                else { automaticBlocked.remove(change) }
                if change == .prepend, let prependedAnchor {
                    scrollTarget = prependedAnchor
                    scrollToTop = true
                    scrollRequest = UUID()
                }
            }
            loading = false
        } catch {
            guard !Task.isCancelled, requestID == token, ascending == order else { return }
            self.error = error.localizedDescription
            loading = false
        }
    }

    private func displayRows(_ page: SourceChapterPage) -> [ChapterDisplay] {
        let saved: [Chapter]
        if let entry, !page.chapters.isEmpty {
            let entryURL = entry.url, key = entry.sourceKey, paths = page.chapters.map(\.url)
            let predicate = #Predicate<Chapter> {
                $0.entry?.url == entryURL && $0.entry?.sourceKey == key && paths.contains($0.url)
            }
            saved = (try? modelContext.fetch(FetchDescriptor(predicate: predicate))) ?? entry.chapters
        } else { saved = [] }
        let stored = Dictionary(saved.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        return page.chapters.enumerated().compactMap { index, source in
            let position = page.offset + index
            if let saved = stored[source.url] {
                if saved.hidden && saved.url != currentChapterPath { return nil }
                return ChapterDisplay(chapter: saved, position: position, sourceKey: directory.entry.sourceKey,
                                      entryURL: directory.entry.url, kind: .novel)
            }
            return ChapterDisplay(sourceChapter: source, position: position,
                                  sourceKey: directory.entry.sourceKey, entryURL: directory.entry.url, kind: .novel)
        }
    }
}
