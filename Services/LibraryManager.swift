// LibraryManager.swift
// Library operations: adding entries, updating chapters, recording progress.

import Foundation
import Network
import Observation
import SwiftData

struct UpdateJob: Sendable {
    let id: PersistentIdentifier
    let sourceKey: String
    let url: String
    let kind: ContentKind
    let title: String
    let sourceName: String
}

struct UpdateWork {
    let source: any CatalogSource
    let job: UpdateJob
}

struct UpdateResult: Sendable {
    let job: UpdateJob
    let details: SourceEntry?
    let chapters: [SourceChapter]
    let error: String?
    var isPagedDirectory = false
}

/// Merges fetched source details and chapter lists into the persistent store
/// off the main actor, so background refreshes and unlock catches never stall
/// scrolling or UI interactions.
actor LibraryUpdateMerger {
    let context: ModelContext
    private var staged: [LibraryUpdateProgress.PendingSave] = []
    private var saved = LibraryUpdateProgress.SavedBatches()

    init(container: ModelContainer) {
        self.context = ModelContext(container)
    }

    struct Outcome: Sendable {
        let id: PersistentIdentifier
        let title: String
        let sourceName: String
        let error: String?
        /// Whether the entry's chapters changed, so the caller knows which
        /// counts to drop at the end of the run.
        let merged: Bool
    }

    func merge(_ result: UpdateResult) -> Outcome {
        if let details = result.details, result.error == nil {
            // A completed paged directory must commit atomically against reader
            // and detail-page saves, not sit uncommitted in a later bulk batch.
            if result.isPagedDirectory {
                do {
                    let sync = try ChapterSourceSync.saveOne(id: result.job.id, details: details,
                                                            chapters: result.chapters, context: context,
                                                            isPagedDirectory: true)
                    saved.commit([.init(id: result.job.id, title: result.job.title, source: result.job.sourceName,
                                        newChapterCount: sync.newChapterCount)], save: {}, rollback: {})
                    return Outcome(id: result.job.id, title: result.job.title, sourceName: result.job.sourceName,
                                   error: nil, merged: true)
                } catch {
                    return Outcome(id: result.job.id, title: result.job.title, sourceName: result.job.sourceName,
                                   error: error.localizedDescription, merged: false)
                }
            }
            guard let entry = context.model(for: result.job.id) as? Entry else {
                return Outcome(id: result.job.id, title: result.job.title,
                               sourceName: result.job.sourceName,
                               error: "Entry no longer in database", merged: false)
            }
            // Counts are dropped once, by the caller, when the whole run ends.
            // Invalidating per merged entry cleared the library's entire count
            // cache 300 times during a 300-title update.
            let sync = LibraryManager.applyUpdate(entry, details: details, chapters: result.chapters,
                                                  context: context, saveImmediately: false,
                                                  invalidatesCounts: false)
            staged.append(.init(id: result.job.id, title: entry.displayTitle,
                                source: result.job.sourceName, newChapterCount: sync.newChapterCount))
            if staged.count >= 10 { saveBatch() }
            return Outcome(id: result.job.id, title: result.job.title,
                           sourceName: result.job.sourceName,
                           error: nil, merged: true)
        } else {
            return Outcome(id: result.job.id, title: result.job.title,
                           sourceName: result.job.sourceName,
                           error: result.error ?? "unknown error", merged: false)
        }
    }

    /// A detail refresh commits just this book and reports a missing entry or failed save to the existing alert.
    func updateOne(id: PersistentIdentifier, details: SourceEntry, chapters: [SourceChapter],
                   isPagedDirectory: Bool = false) throws {
        let result = try ChapterSourceSync.saveOne(id: id, details: details, chapters: chapters, context: context,
                                                   isPagedDirectory: isPagedDirectory)
        if !result.isNoOp { LibraryChapterCounts.notify([id]) }
    }

    func updatePage(id: PersistentIdentifier, details: SourceEntry? = nil, page: SourceChapterPage) throws {
        let result = try ChapterSourceSync.savePage(id: id, details: details, page: page, context: context)
        if !result.isNoOp { LibraryChapterCounts.notify([id]) }
    }

    func observeLatest(id: PersistentIdentifier, details: SourceEntry, pages: [SourceChapterPage],
                       expectedLastUpdate: Date?) throws -> LatestChapterObservation {
        let result = try ChapterSourceSync.observeLatest(id: id, details: details, pages: pages,
                                                         expectedLastUpdate: expectedLastUpdate, context: context)
        if result != .needsReconciliation { LibraryChapterCounts.notify([id]) }
        return result
    }

    /// Add an entry with its chapters on this actor's context. Inserting a few
    /// thousand chapters and saving them is too much for the main thread; the
    /// caller gets the id back and resolves it on its own context.
    func add(entry: SourceEntry, chapters: [SourceChapter]) -> PersistentIdentifier {
        LibraryManager.addToLibrary(entry: entry, chapters: chapters, context: context).persistentModelID
    }

    func add(entry: SourceEntry, chapters: [SourceChapter], isPagedDirectory: Bool) throws -> PersistentIdentifier {
        guard isPagedDirectory else { return add(entry: entry, chapters: chapters) }
        let id = try ChapterSourceSync.withDirectoryWrite {
            let fresh = ModelContext(context.container)
            fresh.autosaveEnabled = false
            return try LibraryManager.addCompleteDirectory(entry: entry, chapters: chapters, context: fresh).persistentModelID
        }
        LibraryChapterCounts.notify([id])
        return id
    }

    /// A browse or reader session may have loaded just a few pages. Save those
    /// pages together without implying that the rest of the directory vanished.
    func add(entry: SourceEntry, pages: [SourceChapterPage]) throws -> PersistentIdentifier {
        let id = try ChapterSourceSync.withDirectoryWrite {
            let fresh = ModelContext(context.container)
            fresh.autosaveEnabled = false
            return try LibraryManager.addToLibrary(entry: entry, pages: pages, context: fresh).persistentModelID
        }
        LibraryChapterCounts.notify([id])
        return id
    }

    /// Roll back failed batches so a later save cannot silently retry them.
    private func saveBatch() {
        let ctx = context
        saved.commit(staged, save: { try ctx.save() }, rollback: { ctx.rollback() })
        staged.removeAll(keepingCapacity: true)
    }

    func finish() -> LibraryUpdateProgress.SavedBatches {
        saveBatch()
        return saved
    }
}

/// Coordinates library-level operations: adding entries from a source,
/// refreshing chapter lists, and recording reading progress.
///
/// Source-agnostic by design: it works with `SourceEntry` / `SourceChapter`
/// values and the `SourceManager` registry, so a novel and a manga go through
/// exactly the same code path.
@Observable
@MainActor
final class LibraryManager {

    /// Told when a chapter flips to read, so tracked titles stay in step.
    @ObservationIgnored weak var tracking: TrackingManager?

    /// Whether a library-wide update is in progress.
    private(set) var isUpdating = false

    /// What the current (or most recent) library update is doing, for the UI.
    /// Stays set after the update ends so its outcome can be read; the user
    /// dismisses it.
    private(set) var updateProgress: LibraryUpdateProgress?
    private var updateCancelRequested = false

    /// Stop starting new titles. Ones already being fetched finish.
    func cancelUpdate() {
        guard isUpdating else { return }
        updateCancelRequested = true
        updateProgress?.isCancelling = true
    }

    /// Dismissing is purely presentational: the same run keeps merging, and
    /// late taps from a previous notice cannot hide a newer run.
    func dismissUpdateNotice(id: UUID) {
        updateProgress?.dismissNotice(id: id)
    }

    /// A refresh the user started keeps going when they leave the app, with its
    /// progress in the system UI. Cancelling it there stops starting new titles.
    private func keepRunningInBackground() {
        LibraryMaintenance.continueInBackground(.libraryUpdate, .init(title: "Updating library", progress: { [weak self] in
            guard let self, self.isUpdating, let progress = self.updateProgress else { return nil }
            return (Double(progress.completed), progress.total, "\(progress.completed) of \(progress.total) titles")
        }, stop: { [weak self] in
            self?.cancelUpdate()
        }))
    }

    // MARK: - Progress persistence
    //
    // Reading position changes on every scroll tick (the reader debounces its
    // JS scroll listener by 300 ms). Saving each one costs a SQLite write plus
    // a store-change notification, and that notification re-runs every `@Query`
    // in the app — the library's entry query included, which re-sorts and
    // re-walks chapter arrays. Doing that four times a second while the user
    // scrolls is what made the reader stutter.
    //
    // So: mutate the model in memory immediately (the UI stays live) and let
    // the write coalesce. `flushProgress` is called when the reader closes or
    // the app backgrounds, so the window where a crash loses position is the
    // same few seconds the reader was already tolerant of.

    /// Minimum gap between two progress writes.
    static let progressSaveInterval: Duration = .seconds(3)
    static let deferredSaveInterval: Duration = .seconds(30)

    /// Timestamp bump inside `History` / `Entry` is only useful at a coarse
    /// granularity — nothing reads it below a minute.
    private static let timestampRefreshInterval: TimeInterval = 60

    /// Bumped after every progress write lands. Screens that show chapter
    /// progress and sit under the reader watch it, because the reader's last
    /// write happens after it has already started closing.
    private(set) var progressSaveCount = 0

    private var pendingProgressSave = false
    private var progressSaveTask: Task<Void, Never>?
    private var lastProgressSave = Date.distantPast

    // MARK: - Adding and removing

    /// Add an entry to the library, or return the existing row.
    ///
    /// Chapters already known for the entry are left untouched, so re-adding a
    /// removed entry keeps its read state.
    @discardableResult
    func addToLibrary(
        entry sourceEntry: SourceEntry,
        chapters: [SourceChapter],
        context: ModelContext
    ) -> Entry {
        Self.addToLibrary(entry: sourceEntry, chapters: chapters, context: context)
    }

    /// The work behind `addToLibrary`, free of the main actor so a background
    /// context can run it (`LibraryUpdateMerger.add`).
    @discardableResult
    nonisolated static func addToLibrary(
        entry sourceEntry: SourceEntry,
        chapters: [SourceChapter],
        context: ModelContext
    ) -> Entry {
        if let existing = try? storedEntry(for: sourceEntry, context: context) {
            existing.inLibrary = true
            if existing.chapters.isEmpty {
                Self.insertChapters(chapters, into: existing, context: context)
                if !chapters.isEmpty { existing.lastUpdate = .now }
            }
            try? context.save()
            return existing
        }

        let entry = makeLibraryEntry(sourceEntry, context: context)
        Self.insertChapters(chapters, into: entry, context: context)
        if !chapters.isEmpty { entry.lastUpdate = .now }
        try? context.save()
        return entry
    }

    /// Complete paged directory add: the first full directory is a baseline even
    /// when empty. Never report an add that failed its durable save.
    nonisolated static func addCompleteDirectory(
        entry sourceEntry: SourceEntry, chapters: [SourceChapter], context: ModelContext
    ) throws -> Entry {
        try ChapterSourceSync.validateComplete(chapters)
        let entry = try storedEntry(for: sourceEntry, context: context)
            ?? makeLibraryEntry(sourceEntry, context: context)
        entry.inLibrary = true
        _ = ChapterSourceSync.apply(details: sourceEntry, chapters: chapters, into: entry,
                                    context: context, isPagedDirectory: true)
        do {
            try context.save()
            return entry
        } catch {
            context.rollback()
            throw error
        }
    }

    /// Partial directory add: failure is reported and rolled back as one save.
    @discardableResult
    nonisolated static func addToLibrary(
        entry sourceEntry: SourceEntry,
        pages: [SourceChapterPage],
        context: ModelContext
    ) throws -> Entry {
        try ChapterSourceSync.validate(pages)
        let entry = try storedEntry(for: sourceEntry, context: context)
            ?? makeLibraryEntry(sourceEntry, context: context)
        entry.inLibrary = true
        do {
            for page in pages {
                try ChapterSourceSync.applyPage(details: sourceEntry, page: page, into: entry, context: context)
            }
            try context.save()
            return entry
        } catch {
            context.rollback()
            throw error
        }
    }

    nonisolated private static func storedEntry(for sourceEntry: SourceEntry, context: ModelContext) throws -> Entry? {
        let sourceKey = sourceEntry.sourceKey, url = sourceEntry.url
        let predicate = #Predicate<Entry> { $0.sourceKey == sourceKey && $0.url == url }
        var descriptor = FetchDescriptor(predicate: predicate)
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    nonisolated private static func makeLibraryEntry(_ sourceEntry: SourceEntry, context: ModelContext) -> Entry {
        let entry = Entry(kind: sourceEntry.kind, sourceKey: sourceEntry.sourceKey,
                          url: sourceEntry.url, title: sourceEntry.title)
        entry.thumbnailURL = sourceEntry.thumbnailURL
        entry.author = sourceEntry.author
        entry.artist = sourceEntry.artist
        entry.summary = sourceEntry.description
        entry.genres = sourceEntry.genres
        entry.status = sourceEntry.status
        entry.inLibrary = true
        entry.dateAdded = .now
        context.insert(entry)
        return entry
    }

    /// A library-row "download unread" action for a paged source means all
    /// unread, not just the rows that happened to have been loaded before.
    private(set) var fetchingDownloadDirectories: Set<PersistentIdentifier> = []

    func downloadUnreadDirectory(entry: Entry, source: any PagedChapterSource, context: ModelContext) async throws {
        let id = entry.persistentModelID
        guard fetchingDownloadDirectories.insert(id).inserted else { return }
        defer { fetchingDownloadDirectories.remove(id) }
        let container = context.container
        let snapshot = SourceEntry(sourceKey: entry.sourceKey, kind: entry.kind, url: entry.url,
                                   title: entry.title)
        let (details, chapters) = try await source.fetchEntry(snapshot,
            onDetails: { _ in }, onChapterProgress: { _, _ in })
        try Task.checkCancellation()
        let merger = LibraryUpdateMerger(container: container)
        try await merger.updateOne(id: id, details: details, chapters: chapters, isPagedDirectory: true)
        try Task.checkCancellation()
        // Fetch the committed rows in a fresh context; the library view may still
        // hold the old relationship. Kept, removed-from-source chapters do not queue.
        let fresh = ModelContext(container)
        var request = FetchDescriptor<Entry>(predicate: #Predicate { $0.persistentModelID == id })
        request.fetchLimit = 1
        guard let stored = try fresh.fetch(request).first, stored.inLibrary else { return }
        let listed = Set(chapters.map(\.url))
        let unread = stored.visibleChapters.filter { listed.contains($0.url) && !$0.read && !$0.isDownloaded }
        ChapterDownloadManager.shared.enqueue(unread)
    }

    /// Remove an entry from the library but keep its chapters and history.
    func removeFromLibrary(entry: Entry, context: ModelContext) {
        entry.inLibrary = false
        try? context.save()
    }

    nonisolated private static func insertChapters(
        _ chapters: [SourceChapter],
        into entry: Entry,
        context: ModelContext
    ) {
        // The boundary again: `sourceOrder` counts from the oldest chapter, so an
        // entry added straight from a browse list stores the same order a sync
        // would have written.
        for (index, sourceChapter) in ChapterOrder.normalized(chapters).enumerated() {
            let number = sourceChapter.chapterNumber > -1
                ? sourceChapter.chapterNumber
                : ChapterRecognition.parseChapterNumber(sourceChapter.name, mangaTitle: entry.title)
            let chapter = Chapter(
                url: sourceChapter.url,
                name: sourceChapter.name,
                chapterNumber: number,
                sourceOrder: index
            )
            chapter.scanlator = sourceChapter.scanlator
            chapter.dateUpload = sourceChapter.dateUpload
            chapter.entry = entry
            context.insert(chapter)
        }
    }

    // MARK: - Reading state

    /// Record that a chapter was opened.
    ///
    /// Opening is not reading: `read` only flips once the reader reaches the
    /// end, which is why this only touches history and the "recently read"
    /// timestamp.
    func recordHistory(entry: Entry, chapter: Chapter, context: ModelContext) {
        // Incognito: no history row, and `lastReadAt` stays put so the library
        // sort cannot reveal that this was opened.
        guard !IncognitoMode.shared.isOn else { return }

        let chapterURL = "\(entry.sourceKey)\u{1F}\(entry.url)\u{1F}\(chapter.url)"
        let predicate = #Predicate<History> { $0.chapterURL == chapterURL }
        var descriptor = FetchDescriptor(predicate: predicate)
        descriptor.fetchLimit = 1

        if let existing = chapter.history ?? (try? context.fetch(descriptor).first) {
            existing.lastRead = .now
        } else {
            let history = History(chapterURL: chapterURL)
            history.chapter = chapter
            context.insert(history)
            chapter.history = history
        }

        entry.lastReadAt = .now
        scheduleProgressSave(context, deferred: true)
    }

    /// Record how far the user has read into a chapter.
    ///
    /// Reaching `Chapter.finishedThreshold` marks the chapter read; a finished
    /// chapter keeps 100% and reopens from the top, and rereading it never
    /// moves it back to unread.
    func recordReadingPosition(
        chapter: Chapter,
        paragraphIndex: Int,
        percent: Int,
        context: ModelContext
    ) {
        ChapterDownloadManager.shared.chapterOpened(chapter)
        let incognito = IncognitoMode.shared.isOn
        let wasRead = chapter.read
        #if LNREADER_BLOOD
        if let position = BloodReading.novelPosition(
            previous: chapter.progress, wasRead: wasRead, paragraph: paragraphIndex,
            percent: percent, incognito: incognito, threshold: Int(Chapter.finishedThreshold)
        ) {
            if chapter.progress != position.progress { chapter.progress = position.progress }
            if chapter.read != position.read { chapter.read = position.read }
            chapter.paragraphIndex = position.paragraph
        } else {
            // Leave no gap in a reading session on an unavailable Blood result.
            applyNativePosition(to: chapter, paragraphIndex: paragraphIndex, percent: percent, incognito: incognito)
        }
        #else
        applyNativePosition(to: chapter, paragraphIndex: paragraphIndex, percent: percent, incognito: incognito)
        #endif

        // A chapter flipping to read is the one change the library cares about.
        if chapter.read != wasRead {
            if let entry = chapter.entry { LibraryChapterCounts.shared.invalidate([entry.persistentModelID]) }
            if chapter.read {
                ChapterTwins.fanOut(from: chapter, read: true)
                ChapterDownloadManager.shared.chapterFinished(chapter)
                if let entry = chapter.entry { tracking?.readStateChanged(entry: entry) }
            }
        }

        if !incognito { touchTimestamps(chapter) }
        scheduleProgressSave(context)
    }

    private func applyNativePosition(to chapter: Chapter, paragraphIndex: Int, percent: Int, incognito: Bool) {
        let finished = chapter.read && chapter.progress >= 100
        let clamped = min(max(percent, 0), 100)

        if finished {
            chapter.paragraphIndex = clamped >= Int(Chapter.finishedThreshold) ? 0 : paragraphIndex
        } else if clamped >= Int(Chapter.finishedThreshold) {
            // Incognito keeps the position but never flips the chapter to read,
            // so the library counts, the read fan-out and the tracker all stay
            // untouched.
            if !incognito { chapter.read = true }
            chapter.progress = 100
            chapter.paragraphIndex = 0
        } else {
            chapter.progress = Double(clamped)
            chapter.paragraphIndex = paragraphIndex
        }
    }

    /// Refresh the "recently read" timestamps, but not on every scroll tick.
    ///
    /// `Entry.lastReadAt` is a cached column that the library sorts on, so
    /// rewriting it 4×/second invalidates the library query for no benefit:
    /// nothing distinguishes two reads one second apart.
    private func touchTimestamps(_ chapter: Chapter) {
        let now = Date.now
        if let history = chapter.history {
            if now.timeIntervalSince(history.lastRead) > Self.timestampRefreshInterval {
                history.lastRead = now
            }
        }
        if let entry = chapter.entry {
            if let lastReadAt = entry.lastReadAt,
               now.timeIntervalSince(lastReadAt) <= Self.timestampRefreshInterval {
                return
            }
            entry.lastReadAt = now
        }
    }

    /// Coalesce a progress write. Safe to call as often as the reader likes.
    ///
    /// `deferred` is for readers that turn a page every few seconds. The
    /// "first write after idle lands immediately" rule below fits a scroll
    /// stream but not page-by-page reading: every turn is a fresh idle stretch,
    /// so every turn saved, and each save re-runs every `@Query` on the main
    /// thread. Deferred writes wait out `deferredSaveInterval` instead; the
    /// reader still flushes on close, on a chapter change and on backgrounding.
    private func scheduleProgressSave(_ context: ModelContext, deferred: Bool = false) {
        pendingProgressSave = true
        guard progressSaveTask == nil else { return }

        // First write after an idle stretch lands immediately, so closing the
        // reader right after opening it still persists.
        if !deferred, Date.now.timeIntervalSince(lastProgressSave) >= 3 {
            flushProgress(context: context)
            return
        }

        let interval = deferred ? Self.deferredSaveInterval : Self.progressSaveInterval
        progressSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: interval)
            guard let self, !Task.isCancelled else { return }
            self.progressSaveTask = nil
            self.flushProgress(context: context)
        }
    }

    /// Write any pending reading progress now.
    ///
    /// Called when a reader closes and when the app backgrounds, so the
    /// coalescing window never outlives the screen that produced it.
    func flushProgress(context: ModelContext) {
        progressSaveTask?.cancel()
        progressSaveTask = nil
        guard pendingProgressSave else { return }
        pendingProgressSave = false
        lastProgressSave = .now
        try? context.save()
        progressSaveCount += 1
    }

    /// Record a manga page turn.
    ///
    /// Separate from `recordReadingPosition` because a manga chapter is measured
    /// in pages, not paragraphs, and "finished" means the reader reached 95% or the
    /// last page.
    func recordMangaProgress(
        chapter: Chapter,
        pageIndex: Int,
        pageCount: Int,
        context: ModelContext
    ) {
        ChapterDownloadManager.shared.chapterOpened(chapter)
        let incognito = IncognitoMode.shared.isOn
        let update = MangaProgress.update(pageIndex: pageIndex, pageCount: pageCount)
        let wasRead = chapter.read

        chapter.lastPageRead = update.lastPageRead
        chapter.pagesLeft = update.pagesLeft
        chapter.progress = update.progress
        if update.finished, !incognito {
            chapter.read = true
        }

        if chapter.read != wasRead {
            if let entry = chapter.entry { LibraryChapterCounts.shared.invalidate([entry.persistentModelID]) }
            if chapter.read {
                ChapterTwins.fanOut(from: chapter, read: true)
                ChapterDownloadManager.shared.chapterFinished(chapter)
                if let entry = chapter.entry { tracking?.readStateChanged(entry: entry) }
            }
        }

        if !incognito { touchTimestamps(chapter) }
        scheduleProgressSave(context, deferred: true)
    }

    // MARK: - Network state

    /// Whether the current connection is cellular.
    private func isCellularConnection() -> Bool {
        NetworkMonitor.shared.isCellular()
    }

    // MARK: - Library updates

    /// Refresh library entries from their sources.
    ///
    /// `category` limits the run to that category's titles and ignores its
    /// "exclude from updates" flag; without it, titles in excluded categories
    /// are skipped (`LibraryUpdateScope`).
    ///
    /// The work runs in its own task. A caller can be cancelled mid-run: the
    /// pull-to-refresh task is cancelled by SwiftUI as soon as the first
    /// results change the library and the view re-renders, which used to fail
    /// every fetch after the first few with `CancellationError`. Cancelling the
    /// caller now only stops waiting; `cancelUpdate()` is what stops the run.
    func updateLibrary(context: ModelContext, sourceManager: SourceManager, automatic: Bool = false,
                       category: String? = nil) async {
        guard !isUpdating else { return }
        await Task { @MainActor in
            await self.performUpdate(context: context, sourceManager: sourceManager,
                                     automatic: automatic, category: category)
        }.value
    }

    private func performUpdate(context: ModelContext, sourceManager: SourceManager, automatic: Bool,
                               category: String?) async {
        guard !isUpdating else { return }

        if UserDefaults.standard.object(forKey: "general.updateOnWifiOnly") as? Bool ?? true {
            await NetworkMonitor.shared.waitForPath()
            guard !isUpdating else { return }
            if !NetworkMonitor.shared.isOnWiFi() {
                print("📶 Library update skipped: Wi-Fi only setting is enabled and current network is cellular.")
                var skipped = LibraryUpdateProgress(total: 0, automatic: automatic, storeID: ObjectIdentifier(context.container))
                skipped.note = "Skipped: updates are set to Wi-Fi only and this device is not on Wi-Fi."
                skipped.finishedAt = .now
                updateProgress = skipped
                return
            }
        }

        // The network-path wait can yield to another refresh.
        guard !isUpdating else { return }
        isUpdating = true
        updateCancelRequested = false
        updateProgress = LibraryUpdateProgress(total: 0, automatic: automatic, storeID: ObjectIdentifier(context.container))
        defer {
            if !automatic { LibraryMaintenance.finishContinuation(.libraryUpdate) }
            isUpdating = false
            updateProgress?.finishedAt = .now
        }

        let predicate = #Predicate<Entry> { $0.inLibrary }
        let entries: [Entry]
        do { entries = try context.fetch(FetchDescriptor(predicate: predicate)) }
        catch {
            updateProgress?.errorMessage = "Couldn’t read the library: " + error.localizedDescription
            return
        }
        guard !entries.isEmpty else { return }

        // Fetch sources concurrently (network-bound, 4 at a time) and apply each
        // result to the store off the main actor, so new chapters arrive without
        // stalling the UI, touch, or active readers.
        var pending: [UpdateWork] = []
        var notInstalled = 0
        let skipUnread = UserDefaults.standard.bool(forKey: "updates.skipUnread")
        let skipCompleted = UserDefaults.standard.bool(forKey: "updates.skipCompleted")
        let excludedCategories: Set<String>
        if category == nil {
            let all = (try? context.fetch(FetchDescriptor<Category>())) ?? []
            excludedCategories = Set(all.filter { CategoryFlags.isExcluded($0.flags) }.map(\.name))
        } else {
            excludedCategories = []
        }
        for entry in entries where !entry.isLocal {
            guard !Task.isCancelled else { return }
            if category != nil || !excludedCategories.isEmpty {
                guard LibraryUpdateScope.includes(categories: entry.categories.map(\.name),
                                                  excluded: excludedCategories, only: category) else { continue }
            }
            // `hasUnread` faults in every chapter of the entry on the main actor,
            // so only ask when the answer can change the outcome.
            guard LibraryUpdatePolicy.permits(strategy: entry.updateStrategy, hasFetched: entry.lastUpdate != nil,
                status: entry.status, hasUnread: skipUnread ? entry.hasUnread : false,
                skipUnread: skipUnread, skipCompleted: skipCompleted) else { continue }
            guard let source = sourceManager.source(forKey: entry.sourceKey) else {
                notInstalled += 1
                continue
            }
            let job = UpdateJob(
                id: entry.persistentModelID,
                sourceKey: entry.sourceKey,
                url: entry.url,
                kind: entry.kind,
                title: entry.title,
                sourceName: source.name
            )
            pending.append(UpdateWork(source: source, job: job))
        }
        updateProgress?.total = pending.count
        updateProgress?.notInstalled = notInstalled
        guard !pending.isEmpty else { return }
        if !automatic { keepRunningInBackground() }

        let merger = LibraryUpdateMerger(container: context.container)
        var changed: [PersistentIdentifier] = []

        var failures: [LibraryUpdateProgress.Failure] = []
        await withTaskGroup(of: UpdateResult.self) { group in
            let maxConcurrent = 4
            var queue = pending[...]

            @MainActor func submit(_ work: UpdateWork) {
                updateProgress?.inFlight.append(work.job.title)
                group.addTask {
                    let entry = SourceEntry(
                        sourceKey: work.job.sourceKey,
                        kind: work.job.kind,
                        url: work.job.url,
                        title: work.job.title
                    )
                    do {
                        try Task.checkCancellation()
                        let (details, chapters) = try await work.source.fetchEntry(entry,
                            onDetails: { _ in }, onChapterProgress: { _, _ in })
                        try Task.checkCancellation()
                        return UpdateResult(job: work.job, details: details, chapters: chapters, error: nil,
                                            isPagedDirectory: work.source is any PagedChapterSource)
                    } catch {
                        return UpdateResult(job: work.job, details: nil, chapters: [],
                                            error: error.localizedDescription)
                    }
                }
            }

            for _ in 0..<min(maxConcurrent, queue.count) {
                submit(queue.removeFirst())
            }
            while let result = await group.next() {
                let outcome = await merger.merge(result)
                if outcome.merged { changed.append(outcome.id) }
                updateProgress?.inFlight.removeAll { $0 == outcome.title }
                updateProgress?.completed += 1
                if let error = outcome.error {
                    print("Failed to update \(outcome.title): \(error)")
                    failures.append(.init(
                        id: outcome.id, title: outcome.title, source: outcome.sourceName, message: error))
                }

                if updateCancelRequested || Task.isCancelled {
                    queue.removeAll()
                } else if !queue.isEmpty {
                    submit(queue.removeFirst())
                }
            }
        }

        let report = await merger.finish()
        updateProgress?.newChapters = report.newChapterCount
        updateProgress?.failures = (failures + report.failures).sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        LibraryChapterCounts.shared.invalidate(changed)
        if updateCancelRequested { updateProgress?.wasCancelled = true }
    }

    /// Merge source metadata and a chapter list into a stored entry.
    ///
    /// Metadata is overwritten from the source; the chapter list goes through
    /// `ChapterSourceSync`, which matches by URL, keeps read state, stamps new
    /// chapters for Updates and prunes chapters the source dropped.
    ///
    /// - Parameter invalidatesCounts: drop this entry's cached chapter counts.
    ///   Off for a bulk run, which drops them once at the end instead.
    @discardableResult
    nonisolated static func applyUpdate(
        _ entry: Entry,
        details: SourceEntry,
        chapters: [SourceChapter],
        context: ModelContext,
        saveImmediately: Bool = true,
        invalidatesCounts: Bool = true,
        isPagedDirectory: Bool = false
    ) -> ChapterSyncResult {
        let result = ChapterSourceSync.apply(details: details, chapters: chapters, into: entry,
                                            context: context, isPagedDirectory: isPagedDirectory)
        if invalidatesCounts, !result.isNoOp {
            LibraryChapterCounts.notify([entry.persistentModelID])
        }

        if saveImmediately {
            try? context.save()
        }
        return result
    }

    @discardableResult
    func applyUpdate(
        _ entry: Entry,
        details: SourceEntry,
        chapters: [SourceChapter],
        context: ModelContext,
        saveImmediately: Bool = true,
        invalidatesCounts: Bool = true,
        isPagedDirectory: Bool = false
    ) -> ChapterSyncResult {
        Self.applyUpdate(entry, details: details, chapters: chapters, context: context,
                         saveImmediately: saveImmediately, invalidatesCounts: invalidatesCounts,
                         isPagedDirectory: isPagedDirectory)
    }

    /// Mark every "new chapter" badge as seen.
    ///
    /// Runs on a background context: on a large library, touching every chapter
    /// on the main thread froze the app. A background save does not refresh the
    /// Updates `@Query` on its own, so the screen hides the rows it showed (see
    /// `UpdatesView.clearAll`).
    func clearUpdates(container: ModelContainer) async {
        await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            let predicate = #Predicate<Chapter> { $0.dateFetch != nil }
            guard let chapters = try? context.fetch(FetchDescriptor(predicate: predicate)) else { return }
            for chapter in chapters { chapter.dateFetch = nil }
            try? context.save()
        }.value
        LibraryChapterCounts.shared.invalidate()
    }
}

// MARK: - Shared network path monitor

/// Singleton wrapper around NWPathMonitor. Creating a monitor per check
/// (plus a semaphore wait) blocks the caller and spins up threads;
/// share one long-lived monitor instead.
final class NetworkMonitor: @unchecked Sendable {
    static let shared = NetworkMonitor()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.lnreader.network-monitor")
    private let lock = NSLock()
    private var _isCellular = false
    private var _isOnWiFi = false
    private var _isConnected = false
    private var _hasPath = false
    private var started = false

    private init() {}

    private func ensureStarted() {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let cellular = path.usesInterfaceType(.cellular)
            let wifi = path.status == .satisfied && path.usesInterfaceType(.wifi)
            let connected = path.status == .satisfied
            self.lock.lock()
            let changed = !self._hasPath || self._isCellular != cellular || self._isOnWiFi != wifi || self._isConnected != connected
            self._isCellular = cellular
            self._isOnWiFi = wifi
            self._isConnected = connected
            self._hasPath = true
            self.lock.unlock()
            if changed {
                NotificationCenter.default.post(name: Notification.Name("LNReaderNetworkChanged"), object: nil)
            }
        }
        monitor.start(queue: queue)
    }

    func isCellular() -> Bool {
        ensureStarted()
        lock.lock()
        defer { lock.unlock() }
        return _isCellular
    }

    func isOnWiFi() -> Bool {
        ensureStarted()
        lock.lock(); defer { lock.unlock() }
        return _isOnWiFi
    }
    func isConnected() -> Bool {
        ensureStarted(); lock.lock(); defer { lock.unlock() }; return _isConnected
    }
    private func hasPath() -> Bool {
        lock.lock(); defer { lock.unlock() }; return _hasPath
    }
    func waitForPath() async {
        ensureStarted()
        for _ in 0..<20 {
            if hasPath() || Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}
