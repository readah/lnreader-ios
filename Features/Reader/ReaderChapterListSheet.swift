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
            BloodReaderDirectory(entry: entry, chapters: chapters, sourceKey: entry?.sourceKey ?? "",
                currentChapterPath: currentChapterPath, onSelect: { onSelectChapter($0, nil) }, onClose: onDismiss)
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
    @State private var scrollTarget: String?
    @State private var scrollToTop = false
    @State private var scrollRequest: UInt64 = 0
    @State private var automaticBlocked: Set<FeedChange> = []
    @State private var identities = BloodReaderDirectoryIdentity()
    @State private var fallback = false

    private enum FeedChange: Hashable { case replace, append, prepend }

    var body: some View {
        Group {
            if fallback { fallbackDirectory }
            else {
                BloodReaderSurface(route: "reader-directory", data: projection, command: command,
                                   failure: { fallback = true })
            }
        }
        .task(id: requestID) {
            guard loading else { return }
            let token = requestID
            let position = requestedPosition ?? chapterPosition
            await load(position, change: requestedChange, order: ascending, token: token)
        }
        .onReceive(NotificationCenter.default.publisher(for: .lnreaderChapterReadChanged)) { _ in
            rows = pages.values.sorted { $0.offset < $1.offset }.flatMap(displayRows)
        }
    }

    private var projection: BloodReaderProjection {
        var p = BloodReaderProjection()
        p.title = entry?.displayTitle ?? directory.entry.title
        p.rows = identities.project(rows)
        p.current = identities.id(for: currentChapterPath)
        p.ascending = ascending; p.complete = false
        p.total = UInt64(max(0, span?.total ?? 0))
        p.loading = loading; p.error = error ?? ""
        p.before = span?.previousPosition(ascending: ascending) != nil
        p.after = span?.nextPosition(ascending: ascending) != nil
        p.automaticBefore = !automaticBlocked.contains(.prepend)
        p.automaticAfter = !automaticBlocked.contains(.append)
        p.selectable = !(loading && requestedChange == .replace)
        p.anchor = scrollTarget.map { identities.id(for: $0) } ?? 0
        p.anchorSerial = scrollRequest
        p.anchorLeading = scrollToTop
        return p
    }

    private func command(_ c: BloodCommand) {
        switch c.action {
        case "reader.close": onDismiss()
        case "reader.order":
            let next = c.value == "true"
            guard next != ascending else { return }
            ascending = next
            request(chapterPosition, change: .replace)
        case "reader.current": focus(rows.first(where: { $0.path == currentChapterPath })?.position ?? chapterPosition)
        case "reader.jump": if let ordinal = Int(exactly: c.id), ordinal > 0 { focus(ordinal - 1) }
        case "reader.select":
            guard !(loading && requestedChange == .replace),
                  let chapter = identities.chapter(c.id, in: rows),
                  let page = pages.values.first(where: {
                      $0.contains(chapter.position) && $0.chapters[chapter.position - $0.offset].url == chapter.path
                  }) else { return }
            onSelect(chapter, page)
        case "reader.before": if let span { extend(.prepend, expected: span) }
        case "reader.after": if let span { extend(.append, expected: span) }
        case "reader.retry": retry()
        default: break
        }
    }

    // Recovery only: still presents exact chapters and adjacent requests if the
    // Metal surface cannot initialize on this device.
    private var fallbackDirectory: some View {
        VStack {
            HStack {
                Text("Chapters").font(.headline)
                Spacer()
                Button("Done", action: onDismiss)
            }.padding()
            if loading { ProgressView("Loading chapters…") }
            if let error { Text(error); Button("Retry", action: retry) }
            List {
                if let span, span.previousPosition(ascending: ascending) != nil {
                    Button("Load more chapters") { extend(.prepend, expected: span) }
                }
                ForEach(ascending ? rows : Array(rows.reversed())) { chapter in
                    Button { command(.init(action: "reader.select", id: identities.id(for: chapter.path), value: "")) } label: {
                        VStack(alignment: .leading) {
                            Text(chapter.name)
                            if let group = chapter.scanlator { Text(group).font(.caption) }
                        }
                    }
                }
                if let span, span.nextPosition(ascending: ascending) != nil {
                    Button("Load more chapters") { extend(.append, expected: span) }
                }
            }
        }
    }

    private func request(_ position: Int?, change: FeedChange) {
        requestedPosition = position
        requestedChange = change
        loading = true
        error = nil
        if change == .replace { automaticBlocked = [] }
        requestID = UUID()
    }

    private func extend(_ change: FeedChange, expected: ChapterFeedSpan) {
        guard !loading, error == nil, span == expected else { return }
        let target = change == .prepend ? expected.previousPosition(ascending: ascending)
            : expected.nextPosition(ascending: ascending)
        guard let target else { return }
        request(target, change: change)
    }

    private func retry() { request(requestedPosition, change: requestedChange) }

    private func focus(_ position: Int?) {
        if let position, span?.contains(position) == true,
           let row = rows.first(where: { $0.position == position }) {
            loading = false
            requestID = UUID()
            error = nil
            scrollTarget = row.path
            scrollToTop = false
            scrollRequest &+= 1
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
                scrollRequest &+= 1
            case .append, .prepend:
                guard var expanded = span, expanded.include(result), expanded != span else {
                    throw SourceError.parseFailed("Chapter directory page did not extend the loaded range")
                }
                let prependedAnchor = order ? rows.first?.path : rows.last?.path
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
                    scrollRequest &+= 1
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

/// Ephemeral, collision-free handles scoped to one actual reader directory.
/// IDs remain stable across loading, order, search and scroll. The original
/// chapter path (and its verified provider page in PagedReaderChapterSheet)
/// remains authoritative at selection time, never a row index.
@MainActor
final class BloodReaderDirectoryIdentity {
    private var ids: [String: UInt64] = [:]
    private var paths: [UInt64: String] = [:]
    private var next: UInt64 = 1

    func id(for path: String) -> UInt64 {
        if let id = ids[path] { return id }
        let id = next
        next += 1
        ids[path] = id; paths[id] = path
        return id
    }

    func chapter(_ id: UInt64, in chapters: [ChapterDisplay]) -> ChapterDisplay? {
        guard let path = paths[id] else { return nil }
        return chapters.first { $0.path == path }
    }

    func project(_ chapters: [ChapterDisplay]) -> [BloodReaderChapterRow] {
        var seen = Set<UInt64>()
        return chapters.compactMap { chapter in
            let id = id(for: chapter.path)
            guard seen.insert(id).inserted else { return nil }
            return .init(id: id, ordinal: UInt64(max(0, chapter.position) + 1), name: chapter.name,
                         scanlator: chapter.scanlator ?? "",
                         number: chapter.chapterNumber.flatMap { $0.isFinite ? $0 : nil } ?? -1,
                         unread: chapter.unread, bookmarked: chapter.bookmarked, downloaded: chapter.downloaded)
        }
    }
}

/// Whole-index sources already hold their exact native chapter list. Blood
/// virtualizes and filters it without treating provider scanlation names or
/// numbers as identities; no chapter bodies or image lists are fetched here.
struct BloodReaderDirectory: View {
    let entry: Entry?
    let chapters: [ChapterDisplay]
    let sourceKey: String
    let currentChapterPath: String
    let onSelect: (ChapterDisplay) -> Void
    let onClose: () -> Void
    var sourceEntry: SourceEntry? = nil
    var loading = false
    var error: String? = nil
    var retry: (() -> Void)? = nil
    @AppStorage(ChapterOrder.ascendingKey) private var ascending = false
    @State private var identities = BloodReaderDirectoryIdentity()
    @State private var fallback = false

    var body: some View {
        if fallback {
            ChapterDirectoryView(entry: entry, chapters: chapters, sourceKey: sourceKey,
                                 currentChapterPath: currentChapterPath, onSelect: onSelect,
                                 onClose: onClose, sourceEntry: sourceEntry)
        } else {
            BloodReaderSurface(route: "reader-directory", data: projection, command: command,
                               failure: { fallback = true })
        }
    }

    private var projection: BloodReaderProjection {
        var p = BloodReaderProjection()
        p.title = entry?.displayTitle ?? sourceEntry?.title ?? "Chapters"
        p.rows = identities.project(chapters)
        p.current = identities.id(for: currentChapterPath)
        p.ascending = ascending; p.total = UInt64(chapters.count)
        p.loading = loading; p.error = error ?? ""
        return p
    }

    private func command(_ c: BloodCommand) {
        switch c.action {
        case "reader.close": onClose()
        case "reader.order": ascending = c.value == "true"
        case "reader.select": if let row = identities.chapter(c.id, in: chapters) { onSelect(row) }
        case "reader.retry": retry?()
        default: break
        }
    }
}
