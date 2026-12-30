import Foundation
import SwiftData
import UIKit

/// Store/platform adapter to the retained Blood Library, Updates and History.
/// There is no native presentation here: the renderer owns all routes, controls,
/// query state, selection, menus, confirmations and expanded history runs.
/// Apple owns durable records, locale-aware matching, OS file/share services,
/// calendar formatting, and asynchronous store/download/reader operations.
@MainActor
final class BloodLibraryBridge {
    private unowned let host: BloodAppHost
    private let defaults = UserDefaults.standard
    private let downloads = ChapterDownloadManager.shared

    private struct Query: Codable, Equatable {
        var category: UInt64 = 0
        var kind = "all"
        var search = ""
        var historySearch = ""
    }

    private struct CategoryData: Encodable, Equatable {
        let id: UInt64
        let title: String
        let excluded: Bool
    }

    private struct OptionsData: Encodable, Equatable {
        let filter: [String]
        let order: String
        let direction: String
        let emptyLast: Bool
        let sortOverride: Bool
        let display: String
        let displayOverride: Bool
        let columns: UInt64
    }

    private struct RowData: Encodable, Equatable {
        let id: UInt64
        let title: String
        let subtitle: String
        let cover: Bool
        let showsTitle: Bool
        let unread: Int
        let progress: Double
        let supportsOptions = true
    }

    private struct BookData: Encodable, Equatable {
        let row: RowData
        let local: Bool
        let paged: Bool
        let canShare: Bool
        let fetching: Bool
    }

    private struct FeedRow: Encodable, Equatable {
        let id: UInt64
        let book: UInt64
        let chapter: UInt64
        let title: String
        let name: String
        let detail: String
        let read: Bool
        var transfer: String
        var transferProgress: Double = -1
    }

    private struct FeedRun: Encodable, Equatable {
        let id: UInt64
        let day: String
        var rows: [FeedRow]
    }

    private struct FailureData: Encodable, Equatable {
        let book: UInt64
        let title: String
        let source: String
        let detail: String
    }

    private struct Notice: Encodable, Equatable {
        var id = ""
        var headline = ""
        var detail = ""
        var fraction: Double = -1
        var canStop = false
        var failures: [FailureData] = []
    }

    private struct DataSnapshot: Encodable, Equatable {
        var query = Query()
        var categories: [CategoryData] = []
        var allTitle = "All"
        var confirmRemove = true
        var books: [BookData] = []
        var libraryCount = 0
        var summary = ""
        var mixed = false
        var hasManga = false
        var pickingRandom = false
        var loading = false
        var options = OptionsData(filter: Array(repeating: "off", count: 6),
                                  order: "Last Read", direction: "Descending", emptyLast: false,
                                  sortOverride: false, display: "Comfortable", displayOverride: false, columns: 0)
        var updating = false
        var clearing = false
        var updates: [FeedRun] = []
        var history: [FeedRun] = []
        var historyCount = 0
        var incognito = false
        var notice = Notice()
        var message = ""
    }

    /// Category and reading-history IDs are domain handles over real persistent
    /// IDs (not names, positions, hashes, or chapter numbers).
    private final class Handles {
        var values: [PersistentIdentifier: UInt64] = [:]
        private var next: UInt64 = 1
        func id(_ value: PersistentIdentifier) -> UInt64 {
            if let known = values[value] { return known }
            let issued = next
            next += 1
            values[value] = issued
            return issued
        }
    }

    private let categoryHandles = Handles()
    private let historyHandles = Handles()
    private let updateHandles = Handles()
    private var categoryByID: [UInt64: Category] = [:]
    private var historyByID: [UInt64: History] = [:]
    private var historyRuns: [UInt64: [History]] = [:]
    private var query = Query()
    private var snapshot = DataSnapshot()
    private var lastSent: DataSnapshot?
    private var entries: [Entry] = []
    private var sortCache = LibrarySortCache()
    private var counts: [PersistentIdentifier: LibraryChapterCounts.Counts] = [:]
    private var countsTask: Task<Void, Never>?
    private struct CountKey: Equatable {
        let ids: [PersistentIdentifier]
        let extras: LibraryChapterCounts.Extras
        let revision: Int
    }
    private var countsKey: CountKey?
    private var finishedCountsKey: CountKey?
    private var activeRoute = "library"
    private var clearing = false
    private var picking = false
    private var lastRandomID: PersistentIdentifier?
    private var clearedDates: [PersistentIdentifier: Date] = [:]
    private var noticeExpiry: Task<Void, Never>?
    private var expiringNoticeID: UUID?
    private var storeID: ObjectIdentifier?

    init(host: BloodAppHost) {
        self.host = host
        query.kind = defaults.string(forKey: "library.kindFilter") ?? "all"
    }

    private var context: ModelContext { host.modelContext }
    private var sources: SourceManager { host.sourceManager }
    private var library: LibraryManager { host.libraryManager }

    private var categoryName: String? { categoryByID[query.category]?.name }
    private var filterStore: LibraryFilterStore { LibraryFilterStore(json: defaults.string(forKey: "library.filters") ?? "{}") }
    private var sortStore: LibrarySortStore { LibrarySortStore(json: defaults.string(forKey: "library.sorts") ?? "{}") }
    private var displayStore: LibraryDisplayStore { LibraryDisplayStore(json: defaults.string(forKey: "library.displays") ?? "{}") }
    private var defaultSort: LibrarySort {
        LibrarySort(order: defaults.string(forKey: "general.defaultSortOrder").flatMap(SortOrder.init(rawValue:)) ?? .lastRead,
                    direction: defaults.string(forKey: "general.defaultSortDirection").flatMap(SortDirection.init(rawValue:)) ?? .descending)
    }
    private var activeFilter: LibraryFilter { filterStore.filter(for: categoryName) }
    private var activeSort: LibrarySort { sortStore.sort(for: categoryName, default: defaultSort) }
    private var display: DisplayMode {
        displayStore.mode(for: categoryName, default: defaults.string(forKey: "general.defaultDisplayMode").flatMap(DisplayMode.init(rawValue:)) ?? .comfortable)
    }
    private var badges: LibraryBadgeSettings {
        let unread = defaults.object(forKey: "general.showUnreadBadges") as? Bool ?? true
        return LibraryBadgeSettings(unread: unread, downloaded: defaults.bool(forKey: "general.showDownloadBadges"),
                                   language: defaults.bool(forKey: "general.showLanguageBadges"), new: defaults.bool(forKey: "general.showNewBadges"))
    }

    /// Called on real SwiftData / service changes. The feed's group boundaries
    /// only come from actual persisted dates, not hardcoded labels or records.
    func refresh() {
        let currentStore = ObjectIdentifier(context.container)
        if storeID != currentStore {
            storeID = currentStore
            countsTask?.cancel()
            countsKey = nil
            finishedCountsKey = nil
            clearing = false
            picking = false
            counts = [:]
            categoryByID = [:]
            historyByID = [:]
            historyRuns = [:]
            clearedDates = [:]
            query.category = 0
            snapshot = DataSnapshot()
        }
        do {
            let descriptor = FetchDescriptor<Entry>(predicate: #Predicate { $0.inLibrary }, sortBy: [SortDescriptor(\.title)])
            entries = try context.fetch(descriptor)
            let categories = try context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.order)]))
            categoryByID = Dictionary(uniqueKeysWithValues: categories.map { (categoryHandles.id($0.persistentModelID), $0) })
            snapshot.categories = categories.map { CategoryData(id: categoryHandles.id($0.persistentModelID), title: $0.name, excluded: CategoryFlags.isExcluded($0.flags)) }
            snapshot.allTitle = categories.contains { $0.name.localizedCaseInsensitiveCompare("All") == .orderedSame } ? "All titles" : "All"
            if query.category != 0 && categoryByID[query.category] == nil { query.category = 0 }
            rebuildShelf()
            if activeRoute == "updates" || activeRoute == "minimal-updates" || activeRoute == "library-download-options" { try rebuildUpdates() }
            if activeRoute == "history" || activeRoute == "minimal-history" || activeRoute == "library-history-options" { try rebuildHistory() }
        } catch {
            snapshot.message = "Could not load saved data: \(error.localizedDescription)"
        }
        publish()
    }

    private func publish() {
        snapshot.query = query
        snapshot.pickingRandom = picking
        snapshot.clearing = clearing
        snapshot.updating = library.isUpdating
        snapshot.confirmRemove = defaults.object(forKey: "general.confirmRemove") as? Bool ?? true
        snapshot.incognito = IncognitoMode.shared.isOn
        updateNotice()
        guard snapshot != lastSent else { return }
        lastSent = snapshot
        host.send(topic: "library", snapshot)
    }

    private func rebuildShelf() {
        let filter = activeFilter
        let sort = activeSort
        let mode = display
        let prefs = badges
        snapshot.options = OptionsData(
            filter: [filter.downloaded, filter.unread, filter.newChapters, filter.started, filter.completed, filter.tracked].map(\.rawValue),
            order: sort.order.rawValue, direction: sort.direction.rawValue, emptyLast: sort.emptyLast,
            sortOverride: sortStore.hasOverride(for: categoryName), display: mode.rawValue,
            displayOverride: displayStore.hasOverride(for: categoryName), columns: UInt64(max(0, defaults.integer(forKey: LibraryGridColumns.key)))
        )
        snapshot.libraryCount = entries.count
        snapshot.hasManga = entries.contains { $0.kind == .manga }
        snapshot.mixed = snapshot.hasManga && entries.contains { $0.kind == .novel }
        let total = entries.count
        var summary = "\(total) \(total == 1 ? "title" : "titles")"
        if prefs.unread && counts.count == total && total > 0 {
            summary += " · \(counts.values.reduce(0) { $0 + $1.unread }) unread"
        }
        snapshot.summary = summary
        var extra = sort.countExtras
        if prefs.downloaded || filter.needsDownloads { extra.insert(.downloads) }
        if prefs.new || filter.newChapters != .off { extra.insert(.newCount) }
        let need = prefs.needsChapterCounts || mode == .list || sort.needsChapterCounts || filter.needsChapterCounts
        if need { requestCounts(extras: extra) }
        let pending = sort.needsChapterCounts && finishedCountsKey != countsKey && entries.contains { entry in
            guard let count = counts[entry.persistentModelID] else { return true }
            return !count.loaded.isSuperset(of: sort.countExtras)
        }
        snapshot.loading = pending
        if pending {
            // Never replace a new scope with old scope's already-sorted rows.
            snapshot.books = []
            return
        }
        let selected = categoryByID[query.category]
        var visible = entries.filter { entry in
            if snapshot.mixed {
                if query.kind == "novels", entry.kind != .novel { return false }
                if query.kind == "manga", entry.kind != .manga { return false }
            }
            if let selected, !entry.categories.contains(selected) { return false }
            return query.search.isEmpty || entry.displayTitle.localizedCaseInsensitiveContains(query.search)
        }
        if filter.isActive { visible = BloodLibraryPolicy.filter(visible, by: filter) { facts(for: $0, filter: filter) } }
        visible = sort.sorted(visible, counts: counts, cache: sortCache)
        snapshot.books = visible.map { bookData($0, mode: mode, prefs: prefs) }
    }

    private func requestCounts(extras: LibraryChapterCounts.Extras) {
        let ids = entries.map(\.persistentModelID)
        let key = CountKey(ids: ids, extras: extras, revision: LibraryChapterCounts.shared.revision)
        guard key != countsKey else { return }
        countsKey = key
        countsTask?.cancel()
        let currentIDs = Set(ids)
        counts = counts.filter { currentIDs.contains($0.key) }
        guard !ids.isEmpty else { finishedCountsKey = key; return }
        let container = context.container
        countsTask = Task { [weak self] in
            let loaded = await LibraryChapterCounts.shared.counts(for: ids, container: container, extras: extras)
            guard let self, !Task.isCancelled, self.countsKey == key,
                  ObjectIdentifier(self.context.container) == ObjectIdentifier(container) else { return }
            self.counts = loaded
            self.finishedCountsKey = key
            self.rebuildShelf()
            self.publish()
        }
    }

    private func facts(for entry: Entry, filter: LibraryFilter) -> LibraryFilterFacts {
        var result = LibraryFilterFacts()
        if let count = counts[entry.persistentModelID] {
            result.total = count.total
            result.unread = count.unread
            result.downloaded = count.loaded.contains(.downloads) ? count.downloaded : (filter.downloaded == .include ? 1 : 0)
            result.newChapters = count.loaded.contains(.newCount) ? count.new : (filter.newChapters == .include ? 1 : 0)
        } else {
            // Unknown counts cannot blank the shelf while the native count
            // service works; satisfy either tri-state until facts are known.
            result.unread = filter.unread == .exclude ? 0 : 1
            result.total = filter.started == .exclude ? result.unread : result.unread + 1
            result.downloaded = filter.downloaded == .exclude ? 0 : 1
            result.newChapters = filter.newChapters == .include ? 1 : 0
        }
        result.isCompleted = entry.status == .completed
        if filter.tracked != .off { result.isTracked = !entry.tracks.isEmpty }
        return result
    }

    private func bookID(_ entry: Entry) -> UInt64 {
        let id = host.bookID(sourceKey: entry.sourceKey, path: entry.url, title: entry.displayTitle, kind: entry.kind)
        host.cover(id: id, url: entry.displayThumbnailURL)
        return id
    }

    private func bookData(_ entry: Entry, mode: DisplayMode, prefs: LibraryBadgeSettings) -> BookData {
        let id = bookID(entry)
        let count = counts[entry.persistentModelID]
        let source = sources.source(for: entry)
        let badge = LibraryBadges.resolve(unread: count?.unread ?? 0, downloaded: count?.downloaded ?? 0,
                                          new: count?.new ?? 0, lang: source?.lang, isLocal: entry.isLocal, settings: prefs)
        var detail: [String] = []
        if mode == .comfortable || mode == .list { detail.append(sourceName(entry)) }
        if badge.downloaded > 0 { detail.append("\(badge.downloaded) offline") }
        if badge.new > 0 { detail.append("\(badge.new) new") }
        if let language = badge.language { detail.append(language) }
        if mode == .list, let count { detail.append("\(count.total) chapters") }
        if mode == .list || mode == .comfortable, let author = entry.displayAuthor, !author.isEmpty { detail.append(author) }
        let known = count.flatMap { $0.total > 0 ? $0 : nil }
        let progress = known.flatMap { value -> Double? in
            let read = max(0, min(value.total, value.total - value.unread))
            return read > 0 ? Double(read) / Double(value.total) : nil
        }
        return BookData(row: RowData(id: id, title: entry.displayTitle, subtitle: detail.joined(separator: " · "),
                                    cover: entry.displayThumbnailURL != nil, showsTitle: mode != .coverOnly || UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory,
                                    unread: prefs.unread ? known?.unread ?? -1 : -1, progress: progress ?? -1),
                        local: entry.isLocal, paged: (source as? any PagedChapterSource) != nil,
                        canShare: source != nil, fetching: library.fetchingDownloadDirectories.contains(entry.persistentModelID))
    }

    private func sourceName(_ entry: Entry) -> String {
        sources.source(for: entry)?.name ?? (entry.isLocal ? "Local" : SourceKey.identifier(from: entry.sourceKey))
    }

    private func registeredChapter(_ chapter: Chapter, book: UInt64) -> UInt64 {
        host.chapterID(bookID: book, path: chapter.url, name: chapter.name)
    }

    private func transfer(_ chapter: Chapter, entry: Entry) -> String {
        guard entry.inLibrary, !entry.isLocal else { return "" }
        return transferTag(downloads.status(sourceKey: entry.sourceKey, entryURL: entry.url, chapterURL: chapter.url, downloaded: false))
    }

    private func transferTag(_ status: ChapterDownloadStatus) -> String {
        switch status {
        case .none: return "none"
        case .queued: return "queued"
        case .paused: return "paused"
        case .failed: return "failed"
        case .downloaded: return "downloaded"
        case .downloading: return "downloading"
        }
    }

    private func rebuildUpdates() throws {
        let all = try context.fetch(FeedQueries.updates)
        let remaining = Set(all.map(\.persistentModelID))
        clearedDates = clearedDates.filter { remaining.contains($0.key) }
        let items = all.filter { chapter in
            guard let date = chapter.dateFetch else { return false }
            return clearedDates[chapter.persistentModelID] != date
        }
        var sections: [FeedRun] = []
        for (day, chapters) in DaySections.updates(items) {
            for (index, chapter) in chapters.enumerated() {
                let entry = chapter.entry
                let book = entry.map(bookID) ?? 0
                let id = updateHandles.id(chapter.persistentModelID)
                let chapterID = book != 0 ? registeredChapter(chapter, book: book) : 0
                var facts = entry.map { [sourceName($0)] } ?? []
                if let scanlator = chapter.scanlator, !scanlator.isEmpty { facts.append(scanlator) }
                facts.append(chapter.read ? "Read" : "Unread")
                if let released = chapter.dateUpload?.formatted { facts.append(released) }
                let row = FeedRow(id: id, book: book, chapter: chapterID, title: entry?.displayTitle ?? "Unknown title",
                                  name: chapter.name, detail: facts.joined(separator: " · "), read: chapter.read,
                                  transfer: entry.map { transfer(chapter, entry: $0) } ?? "")
                sections.append(FeedRun(id: id, day: index == 0 ? day : "", rows: [row]))
            }
        }
        snapshot.updates = sections
    }

    private func rebuildHistory() throws {
        let items = try context.fetch(FeedQueries.history)
        snapshot.historyCount = items.count
        let filtered = items.filter { item in
            query.historySearch.isEmpty || item.chapter?.entry?.displayTitle.localizedCaseInsensitiveContains(query.historySearch) == true ||
            item.chapter?.name.localizedCaseInsensitiveContains(query.historySearch) == true
        }
        historyByID = [:]
        historyRuns = [:]
        var sections: [FeedRun] = []
        for (day, runs) in DaySections.history(filtered) {
            for (index, run) in runs.enumerated() {
                let id = historyHandles.id(run.id)
                historyRuns[id] = run.items
                let rows: [FeedRow] = run.items.map { item in
                    let handle = historyHandles.id(item.persistentModelID)
                    historyByID[handle] = item
                    let chapter = item.chapter
                    let entry = chapter?.entry
                    let book = entry.map(bookID) ?? 0
                    let chapterID = chapter.map { book != 0 ? registeredChapter($0, book: book) : 0 } ?? 0
                    var facts = entry.map { [sourceName($0)] } ?? []
                    if let value = chapter?.progress, value > 0, value < 100 { facts.append("\(Int(value))%") }
                    facts.append(item.lastRead.timeAgo)
                    return FeedRow(id: handle, book: book, chapter: chapterID, title: entry?.displayTitle ?? "Unknown title",
                                   name: chapter?.name ?? "Removed chapter", detail: facts.joined(separator: " · "),
                                   read: chapter?.read ?? false, transfer: "")
                }
                sections.append(FeedRun(id: id, day: index == 0 ? day : "", rows: rows))
            }
        }
        snapshot.history = sections
    }

    private func updateNotice() {
        guard let run = library.updateProgress, run.storeID == ObjectIdentifier(context.container), !run.noticeDismissed else {
            snapshot.notice = Notice()
            noticeExpiry?.cancel()
            expiringNoticeID = nil
            return
        }
        let failures: [FailureData] = run.receipt?.failures.map { failure in
            let book = (context.model(for: failure.id) as? Entry).flatMap { $0.isDeleted ? nil : bookID($0) } ?? 0
            return FailureData(book: book, title: failure.title, source: failure.source, detail: failure.message)
        } ?? []
        snapshot.notice = Notice(id: run.id.uuidString, headline: run.headline, detail: run.detail,
                                 fraction: !run.isFinished && run.total > 0 ? min(1, max(0, run.fraction)) : -1,
                                 canStop: !run.isFinished && !run.isCancelling, failures: failures)
        // A successful receipt can expire; actionable failures, skipped runs,
        // interrupted updates and VoiceOver users never lose their notice.
        guard run.isFinished, !run.hasProblems, !run.wasCancelled, run.note == nil, run.notInstalled == 0,
              UIApplication.shared.applicationState == .active, !UIAccessibility.isVoiceOverRunning else {
            noticeExpiry?.cancel()
            expiringNoticeID = nil
            return
        }
        guard expiringNoticeID != run.id else { return }
        noticeExpiry?.cancel()
        expiringNoticeID = run.id
        noticeExpiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(7)) } catch { return }
            guard let self, self.library.updateProgress?.id == run.id, UIApplication.shared.applicationState == .active,
                  !UIAccessibility.isVoiceOverRunning else { return }
            self.library.dismissUpdateNotice(id: run.id)
            self.publish()
        }
    }

    /// Cheap activity refresh: no SwiftData fetch, sorting, or chapter faults.
    /// The transfer manager's real keyed state is sampled only for the visible
    /// feed route. Publishing compares snapshots, so idle Metal stays asleep.
    func refreshActivity() {
        if activeRoute == "updates" || activeRoute == "minimal-updates" || activeRoute == "library-download-options" {
            for runIndex in snapshot.updates.indices {
                for rowIndex in snapshot.updates[runIndex].rows.indices {
                    let row = snapshot.updates[runIndex].rows[rowIndex]
                    guard !row.transfer.isEmpty, let ref = host.chapter(row.chapter), let book = host.book(ref.bookID) else { continue }
                    let status = downloads.status(sourceKey: book.sourceKey, entryURL: book.path,
                                                  chapterURL: ref.path, downloaded: false)
                    snapshot.updates[runIndex].rows[rowIndex].transfer = transferTag(status)
                    snapshot.updates[runIndex].rows[rowIndex].transferProgress = status.measuredFraction ?? -1
                }
            }
        }
        if snapshot.pickingRandom != picking { snapshot.pickingRandom = picking }
        publish()
    }

    /// Blood sends only explicit, typed intents. A stale handle cannot target a
    /// different object after sorting, deleting, changing categories or restore.
    func handle(_ command: BloodCommand) {
        let id = command.id
        let value = command.value
        switch command.action {
        case "library.route":
            activeRoute = value
            refresh()
        case "library.query":
            guard let requested = try? JSONDecoder().decode(Query.self, from: Data(value.utf8)),
                  ["all", "novels", "manga"].contains(requested.kind),
                  requested.category == 0 || categoryByID[requested.category] != nil else { return }
            query = requested
            defaults.set(query.kind, forKey: "library.kindFilter")
            Haptics.shared.selection()
            refresh()
        case "library.preference.filter", "library.preference.order", "library.preference.direction",
             "library.preference.emptyLast", "library.preference.display", "library.preference.columns", "library.preference.reset":
            preference(command)
            refresh()
        case "library.category.exclude":
            guard let category = liveCategory(id), value == "true" || value == "false" else { return }
            category.flags = CategoryFlags.setting(category.flags, excluded: value == "true")
            save()
            refresh()
        case "library.refresh":
            guard !library.isUpdating, id == 0 || liveCategory(id) != nil else { return }
            let category = id == 0 ? nil : liveCategory(id)?.name
            Task { [weak self] in
                guard let self else { return }
                await self.library.updateLibrary(context: self.context, sourceManager: self.sources, category: category)
                self.refresh()
            }
        case "library.notice.stop":
            guard let run = library.updateProgress, run.storeID == ObjectIdentifier(context.container),
                  value.isEmpty || value == run.id.uuidString, !run.isFinished else { return }
            library.cancelUpdate()
            Haptics.shared.selection()
            publish()
        case "library.notice.dismiss":
            guard let uuid = UUID(uuidString: value), library.updateProgress?.id == uuid else { return }
            library.dismissUpdateNotice(id: uuid)
            Haptics.shared.selection()
            publish()
        case "library.import":
            host.present(.importEPUB)
        case "library.random":
            pickRandom()
        case "library.book.resume":
            guard let entry = liveBook(id) else { return }
            resume(entry, id: id)
        case "library.book.readAll":
            guard let entry = liveBook(id) else { return }
            markAllRead(entry)
        case "library.book.downloadUnread":
            guard let entry = liveBook(id), !entry.isLocal else { return }
            downloadUnread(entry)
        case "library.book.share":
            guard let entry = liveBook(id), sources.source(for: entry) != nil,
                  let url = EntryLink(sourceKey: entry.sourceKey, entryPath: entry.url, kind: entry.kind,
                                      title: entry.displayTitle).shareURL else { return }
            host.present(.share(url))
        case "library.book.remove.confirm":
            guard let entry = liveBook(id) else { return }
            library.removeFromLibrary(entry: entry, context: context)
            refresh()
        case "library.chapter.open":
            guard let chapter = liveChapter(id) else { return }
            host.openSavedChapter(chapter)
        case "history.reselect", "library.history.resumeLatest":
            guard host.readerRouter.request == nil,
                  let chapter = (try? context.fetch(FeedQueries.history))?.first(where: { $0.chapter != nil })?.chapter else { return }
            host.openSavedChapter(chapter)
        case "library.history.refresh":
            library.flushProgress(context: context)
            context.processPendingChanges()
            refresh()
        case "library.incognito":
            IncognitoMode.shared.toggle()
            Haptics.shared.impact(.light, intensity: 0.8)
            publish()
        case "library.history.delete.confirm":
            guard let item = historyByID[id], item.modelContext != nil, !item.isDeleted else { return }
            deleteHistory([item])
        case "library.history.deleteRun.confirm":
            guard let items = historyRuns[id] else { return }
            deleteHistory(items)
        case "library.history.clear.confirm":
            deleteHistory((try? context.fetch(FeedQueries.history)) ?? [])
        case "library.updates.clear.confirm":
            clearUpdates()
        case "library.download.start", "library.download.pause", "library.download.retry",
             "library.download.remove", "library.download.next":
            transferCommand(command)
        default:
            return
        }
    }

    private func liveCategory(_ id: UInt64) -> Category? {
        guard let category = categoryByID[id], category.modelContext != nil, !category.isDeleted else { return nil }
        return category
    }

    private func liveBook(_ id: UInt64) -> Entry? {
        guard let book = host.storedBook(id), book.modelContext != nil, !book.isDeleted, book.inLibrary else { return nil }
        return book
    }

    private func liveChapter(_ id: UInt64) -> Chapter? {
        guard let ref = host.chapter(id), let book = host.storedBook(ref.bookID), !book.isDeleted else { return nil }
        let entryID = book.persistentModelID
        let path = ref.path
        var descriptor = FetchDescriptor<Chapter>(predicate: #Predicate { $0.entry?.persistentModelID == entryID && $0.url == path && !$0.hidden })
        descriptor.fetchLimit = 1
        guard let chapter = try? context.fetch(descriptor).first, !chapter.isDeleted else { return nil }
        return chapter
    }

    private func preference(_ command: BloodCommand) {
        let id = command.id
        guard id == 0 || liveCategory(id) != nil else { return }
        // Any option mutation includes the actual category ID at presentation,
        // not a name or whatever category is selected by the time it arrives.
        let name = liveCategory(id)?.name
        switch command.action {
        case "library.preference.filter":
            let pair = command.value.split(separator: ":", maxSplits: 1)
            guard pair.count == 2, let index = Int(pair[0]), (0...5).contains(index),
                  let state = TriState(rawValue: String(pair[1])) else { return }
            var store = filterStore
            var filter = store.filter(for: name)
            switch index {
            case 0: filter.downloaded = state
            case 1: filter.unread = state
            case 2: filter.newChapters = state
            case 3: filter.started = state
            case 4: filter.completed = state
            default: filter.tracked = state
            }
            store.set(filter, for: name)
            defaults.set(store.json, forKey: "library.filters")
        case "library.preference.order", "library.preference.direction", "library.preference.emptyLast":
            var store = sortStore
            var sort = store.sort(for: name, default: defaultSort)
            if command.action == "library.preference.order" {
                guard let order = SortOrder(rawValue: command.value), order != sort.order else { return }
                sort.select(order)
            } else if command.action == "library.preference.direction" {
                guard let direction = SortDirection(rawValue: command.value) else { return }
                sort.direction = direction
            } else {
                guard sort.order.supportsEmptyLast, command.value == "true" || command.value == "false" else { return }
                sort.emptyLast = command.value == "true"
            }
            store.set(sort, for: name)
            defaults.set(store.json, forKey: "library.sorts")
        case "library.preference.display":
            guard let mode = DisplayMode(rawValue: command.value) else { return }
            var store = displayStore
            store.set(mode, for: name)
            defaults.set(store.json, forKey: "library.displays")
        case "library.preference.columns":
            guard let count = Int(command.value), count == 0 || LibraryGridColumns.range.contains(count) else { return }
            defaults.set(count, forKey: LibraryGridColumns.key)
        case "library.preference.reset":
            switch command.value {
            case "Filter":
                var store = filterStore
                store.set(LibraryFilter(), for: name)
                defaults.set(store.json, forKey: "library.filters")
            case "Sort":
                var store = sortStore
                store.reset(name)
                defaults.set(store.json, forKey: "library.sorts")
            case "Display":
                var store = displayStore
                store.reset(name)
                defaults.set(store.json, forKey: "library.displays")
            default: return
            }
        default: return
        }
        Haptics.shared.selection()
    }

    private func save() {
        do { try context.save(); snapshot.message = "" }
        catch { snapshot.message = error.localizedDescription }
    }

    private func deleteHistory(_ items: [History]) {
        for item in items where item.modelContext != nil && !item.isDeleted { context.delete(item) }
        save()
        // Rebuild even when the current route is the confirmation/menu stack.
        do { try rebuildHistory() }
        catch { snapshot.message = error.localizedDescription }
        publish()
    }

    private func clearUpdates() {
        guard !clearing else { return }
        clearing = true
        let visible = ((try? context.fetch(FeedQueries.updates)) ?? []).reduce(into: [PersistentIdentifier: Date]()) {
            $0[$1.persistentModelID] = $1.dateFetch
        }
        let container = context.container
        publish()
        Task { [weak self] in
            guard let self else { return }
            await self.library.clearUpdates(container: container)
            guard ObjectIdentifier(self.context.container) == ObjectIdentifier(container) else { return }
            self.clearedDates.merge(visible) { _, newest in newest }
            self.clearing = false
            do { try self.rebuildUpdates() }
            catch { self.snapshot.message = error.localizedDescription }
            self.publish()
        }
    }

    private func transferCommand(_ command: BloodCommand) {
        guard let chapter = liveChapter(command.id), let entry = chapter.entry, entry.inLibrary, !entry.isLocal else { return }
        if command.action == "library.download.start" {
            downloads.download(chapter.url, in: entry)
        } else {
            guard let item = downloads.storedItem(chapter.url, in: entry) else { return }
            switch command.action {
            case "library.download.next": downloads.moveToTop(item)
            case "library.download.pause": downloads.pause(item)
            case "library.download.retry": downloads.retry(item)
            case "library.download.remove": downloads.remove(item)
            default: return
            }
        }
        Haptics.shared.impact(.light)
        refresh()
    }

    private func pickRandom() {
        guard !picking else { return }
        picking = true
        let ids = entries.filter { $0.kind == .manga }.map(\.persistentModelID)
        let container = context.container
        publish()
        Task { [weak self] in
            let counts = await LibraryChapterCounts.shared.counts(for: ids, container: container, fresh: true)
            guard let self, ObjectIdentifier(self.context.container) == ObjectIdentifier(container) else { return }
            self.picking = false
            let unread = ids.filter { (counts[$0]?.unread ?? 0) > 0 }
            let preferred = unread.count > 1 ? unread.filter { $0 != self.lastRandomID } : unread
            guard let selected = preferred.randomElement(), let entry = self.entries.first(where: { $0.persistentModelID == selected && $0.inLibrary }) else {
                self.snapshot.message = "Every manga in your library is up to date."
                self.publish()
                return
            }
            self.lastRandomID = selected
            self.snapshot.message = ""
            self.publish()
            self.host.navigate(kind: "entry", id: self.bookID(entry), aux: 0)
        }
    }

    private func markAllRead(_ entry: Entry) {
        let chapters = entry.visibleChapters.filter { !$0.read }
        guard !chapters.isEmpty else { return }
        for chapter in chapters {
            chapter.read = true
            chapter.progress = 100
            chapter.paragraphIndex = 0
            chapter.lastPageRead = 0
            chapter.pagesLeft = 0
        }
        downloads.chaptersMarkedRead(chapters)
        save()
        LibraryChapterCounts.shared.invalidate([entry.persistentModelID])
        NotificationCenter.default.post(name: .lnreaderChapterReadChanged, object: entry)
        Haptics.shared.notify(.success)
        refresh()
    }

    private func downloadUnread(_ entry: Entry) {
        if let paged = sources.source(for: entry) as? any PagedChapterSource {
            guard !library.fetchingDownloadDirectories.contains(entry.persistentModelID) else { return }
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.library.downloadUnreadDirectory(entry: entry, source: paged, context: self.context)
                    Haptics.shared.notify(.success)
                } catch {
                    self.downloads.message = error.localizedDescription
                    Haptics.shared.notify(.error)
                }
                self.refresh()
            }
        } else {
            downloads.enqueueUnread(nil, in: entry)
        }
    }

    private func resume(_ entry: Entry, id: UInt64) {
        guard host.readerRouter.request == nil else { return }
        let entryID = entry.persistentModelID
        let sourceKey = entry.sourceKey
        let entryURL = entry.url
        let kind = entry.kind
        let bookTitle = entry.displayTitle
        let container = context.container
        Task { [weak self] in
            let target = await Self.resolveResumeChapter(entryID: entryID, sourceKey: sourceKey, entryURL: entryURL, container: container)
            guard let self, self.host.readerRouter.request == nil, self.liveBook(id) != nil,
                  ObjectIdentifier(self.context.container) == ObjectIdentifier(container) else { return }
            if let target {
                Haptics.shared.impact(.light)
                self.host.openReader(sourceKey: sourceKey, entryURL: entryURL, kind: kind,
                                     chapterURL: target.url, chapterName: target.name,
                                     bookTitle: bookTitle, chapterPosition: target.position)
            } else {
                self.host.navigate(kind: "entry", id: id, aux: 0)
            }
        }
    }

    @concurrent
    private nonisolated static func resolveResumeChapter(
        entryID: PersistentIdentifier, sourceKey: String, entryURL: String, container: ModelContainer
    ) async -> (url: String, name: String, position: Int)? {
        let context = ModelContext(container)
        var descriptor = FetchDescriptor<Chapter>(
            predicate: #Predicate<Chapter> { $0.entry?.persistentModelID == entryID && !$0.hidden },
            sortBy: [SortDescriptor(\.sourceOrder)]
        )
        descriptor.relationshipKeyPathsForPrefetching = []
        var lastOpened = FetchDescriptor<History>(
            predicate: #Predicate<History> { $0.chapter?.entry?.url == entryURL && $0.chapter?.entry?.sourceKey == sourceKey },
            sortBy: [SortDescriptor(\.lastRead, order: .reverse)]
        )
        lastOpened.fetchLimit = 1
        guard let chapters = try? context.fetch(descriptor), !chapters.isEmpty,
              let chapter = ChapterOrder.resume(oldestFirst: ChapterOrder.oldestFirst(chapters),
                                                lastOpenedPath: (try? context.fetch(lastOpened))?.first?.chapterURL,
                                                isUnread: { !$0.read }) else { return nil }
        return (chapter.url, chapter.name, chapter.sourceOrder)
    }
}
