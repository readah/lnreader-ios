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
    /// The same setting the detail screen's menu writes.
    @AppStorage(ChapterOrder.ascendingKey) private var ascending = false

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
                .onChange(of: ascending) { _, _ in load() }
        }
    }

    private func load() {
        // The book is already here, so pass its identity to each display value.
        let sorted = ChapterOrder.display(entry?.visibleChapters ?? [], ascending: ascending)
        let key = entry?.sourceKey ?? ""
        chapters = sorted.map { ChapterDisplay(chapter: $0, sourceKey: key, entryURL: entry?.url, kind: .novel) }
    }
}

/// A provider-native chapter window. One load at a time; never concatenate sparse
/// ranges and call them adjacent. Selection reads a real source row, but bulk
/// actions are deliberately left to the detail screen's persisted selection.
private struct PagedReaderChapterSheet: View {
    let entry: Entry?
    let directory: ChapterDirectorySession
    let currentChapterPath: String
    let chapterPosition: Int?
    let onSelect: (ChapterDisplay, SourceChapterPage) -> Void
    let onDismiss: () -> Void
    @AppStorage(ChapterOrder.ascendingKey) private var ascending = false
    @Environment(\.coverTint) private var coverTint
    @Environment(\.modelContext) private var modelContext
    @State private var page: SourceChapterPage?
    @State private var rows: [ChapterDisplay] = []
    @State private var requestedPosition: Int?
    @State private var requestID = UUID()
    @State private var loading = true
    @State private var error: String?
    @State private var jump = ""
    @State private var search = ""
    @FocusState private var jumpFocused: Bool

    var body: some View {
        let displayed = ascending ? rows : Array(rows.reversed())
        let filtered = search.isEmpty ? displayed : displayed.filter {
            $0.name.localizedCaseInsensitiveContains(search) || String($0.position + 1) == search
        }
        AppNavigationStack {
            List {
                Section {
                    Text(entry?.displayTitle ?? directory.entry.title)
                        .font(.headline)
                    if let page {
                        Text("\(page.chapters.count) loaded of \(page.total) chapters")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    HStack {
                        TextField("Jump to chapter", text: $jump)
                            .keyboardType(.numberPad).focused($jumpFocused)
                        Button("Go", action: jumpToNumber)
                            .buttonStyle(AppBorderlessButtonStyle())
                            .disabled(loading || jump.isEmpty)
                    }
                    if let error {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                        Button("Retry") { request(requestedPosition) }
                    }
                    if loading { ProgressView("Loading chapters…") }
                }
                if let page {
                    Section {
                        ForEach(filtered) { chapter in
                            Button { onSelect(chapter, page) } label: { chapterRow(chapter) }
                                .buttonStyle(AppPlainButtonStyle())
                                .disabled(loading)
                        }
                        if filtered.isEmpty && !loading {
                            Text(search.isEmpty ? "No chapters" : "No matches in this page")
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text(page.chapters.isEmpty ? "Chapters" : "Chapters \(page.offset + 1)–\(page.end)")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .appSearchable(text: $search, prompt: "Search loaded page")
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
                if let page, page.total > page.chapters.count {
                    AppToolbarItemGroup(placement: .bottomBar) {
                        Button { request(ascending ? page.offset - 1 : page.end) } label: {
                            AppLabel("Previous chapter page", systemName: "chevron.left", size: 17, relativeTo: .body).labelStyle(.iconOnly)
                        }
                        .disabled(loading || (ascending ? page.offset == 0 : page.end >= page.total))
                        Spacer()
                        Text("\(page.offset + 1)–\(page.end) / \(page.total)").font(.subheadline.monospacedDigit())
                        Spacer()
                        Button { request(ascending ? page.end : page.offset - 1) } label: {
                            AppLabel("Next chapter page", systemName: "chevron.right", size: 17, relativeTo: .body).labelStyle(.iconOnly)
                        }
                        .disabled(loading || (ascending ? page.end >= page.total : page.offset == 0))
                    }
                }
            }
            .toolbar((page.map { $0.total > $0.chapters.count } ?? false) ? .visible : .hidden, for: .bottomBar)
        }
        .task(id: requestID) {
            let token = requestID
            let position = requestedPosition ?? chapterPosition
            await load(position, token: token)
        }
        .onReceive(NotificationCenter.default.publisher(for: .lnreaderChapterReadChanged)) { _ in
            if let page { rebuildRows(page) }
        }
    }

    private func chapterRow(_ chapter: ChapterDisplay) -> some View {
        HStack(spacing: 12) {
            Text(String(chapter.position + 1))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(minWidth: 32)
            Text(chapter.name)
                .font(.subheadline)
                .fontWeight(chapter.path == currentChapterPath ? .semibold : .regular)
                .multilineTextAlignment(.leading)
            Spacer()
            if chapter.path == currentChapterPath {
                AppIcon(systemName: "book.fill", size: 17, relativeTo: .body).foregroundStyle(.tint)
            } else if chapter.bookmarked {
                AppIcon(systemName: "bookmark.fill", size: 17, relativeTo: .body).foregroundStyle(.secondary)
            }
            if chapter.downloaded {
                AppIcon(systemName: "arrow.down.circle.fill", size: 17, relativeTo: .body).foregroundStyle(.secondary)
            }
        }
        .frame(minHeight: 50)
        .contentShape(Rectangle())
    }

    private func request(_ position: Int?) {
        requestedPosition = position
        loading = true
        error = nil
        search = ""
        requestID = UUID()
    }

    private func jumpToNumber() {
        guard let number = Int(jump), number > 0, let page, number <= page.total else {
            error = "Enter a chapter number within this book."
            return
        }
        jump = ""
        jumpFocused = false
        request(number - 1)
    }

    private func load(_ position: Int?, token: UUID) async {
        do {
            let first: SourceChapterPage?
            if await directory.totalCount() == nil {
                let opened = try await directory.open(newestFirst: !ascending, onDetails: { _ in })
                first = opened.page
            } else {
                first = nil
            }
            let total = await directory.totalCount() ?? 0
            let target = position ?? (ascending ? 0 : max(0, total - 1))
            let result: SourceChapterPage
            if let first, first.contains(target) || first.total == 0 { result = first }
            else if total == 0, let empty = await directory.loadedPages().first { result = empty }
            else { result = try await directory.page(containing: target) }
            guard !Task.isCancelled, requestID == token else { return }
            page = result
            rebuildRows(result)
            loading = false
        } catch {
            guard !Task.isCancelled, requestID == token else { return }
            self.error = error.localizedDescription
            loading = false
        }
    }

    private func rebuildRows(_ page: SourceChapterPage) {
        let saved: [Chapter]
        if let entry, !page.chapters.isEmpty {
            let entryURL = entry.url, key = entry.sourceKey, paths = page.chapters.map(\.url)
            let predicate = #Predicate<Chapter> {
                $0.entry?.url == entryURL && $0.entry?.sourceKey == key && paths.contains($0.url)
            }
            // Fetch only this bounded batch. If the store cannot answer the
            // predicate, use its already available relationship for display.
            saved = (try? modelContext.fetch(FetchDescriptor(predicate: predicate))) ?? entry.chapters
        } else { saved = [] }
        let stored = Dictionary(saved.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
        rows = page.chapters.enumerated().compactMap { index, source in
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
