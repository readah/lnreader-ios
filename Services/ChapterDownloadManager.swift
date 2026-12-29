import CryptoKit
import Foundation
import ImageIO
import SwiftData
import UIKit

@Observable @MainActor
final class ChapterDownloadManager {
    static let shared = ChapterDownloadManager()
    private var context: ModelContext?
    private var sources: SourceManager?
    private var worker: Task<Void, Never>?
    private var networkTask: Task<Void, Never>?
    private var active: PersistentIdentifier?
    @ObservationIgnored private var pendingFileRemoval: Task<Void, Never>?
    @ObservationIgnored private var queueRevision: UInt64 = 0
    @ObservationIgnored private var stateCounts: [DownloadState: Int] = [:]
    private var backgroundID: UIBackgroundTaskIdentifier = .invalid
    var isRunning = false
    var message: String?
    /// Live per-page progress for the running item. Held in memory because every
    /// `save()` re-runs every `@Query` in the app; a per-page save made the whole
    /// UI stutter for as long as a manga chapter was downloading.
    private(set) var liveProgress: [String: Double] = [:]
    /// Every item's state keyed by chapter, so a chapter row reads its own state in
    /// O(1) and updates the moment the queue changes, without a model lookup.
    private(set) var states: [String: DownloadState] = [:]

    static func key(sourceKey: String, entryURL: String, chapterURL: String) -> String {
        "\(sourceKey)\u{1F}\(entryURL)\u{1F}\(chapterURL)"
    }
    private func key(_ item: DownloadItem) -> String? {
        guard let chapter = item.chapter, let entry = chapter.entry else { return nil }
        return Self.key(sourceKey: entry.sourceKey, entryURL: entry.url, chapterURL: chapter.url)
    }
    private func set(_ item: DownloadItem, _ state: DownloadState) {
        item.state = state
        if let key = key(item) { cache(state, for: key) }
    }

    private func cache(_ state: DownloadState?, for key: String) {
        let old = states[key]
        guard old != state else { return }
        if let old { stateCounts[old, default: 0] -= 1 }
        states[key] = state
        if let state { stateCounts[state, default: 0] += 1 }
    }

    /// A download starting, finishing or going away changes that entry's
    /// "downloaded" count. Nothing else about a download is counted.
    private func countsChanged(for item: DownloadItem) {
        guard let id = item.chapter?.entry?.persistentModelID else { return }
        LibraryChapterCounts.shared.invalidate([id])
    }

    func progress(of item: DownloadItem) -> Double {
        key(item).flatMap { liveProgress[$0] } ?? item.progress
    }

    func status(sourceKey: String, entryURL: String, chapterURL: String, downloaded: Bool) -> ChapterDownloadStatus {
        let key = Self.key(sourceKey: sourceKey, entryURL: entryURL, chapterURL: chapterURL)
        switch states[key] {
        case .none: return downloaded ? .downloaded : .none
        case .queued: return .queued
        case .downloading: return .downloading(liveProgress[key] ?? 0)
        case .paused: return .paused
        case .failed: return .failed
        case .completed: return .downloaded
        }
    }

    func configure(context: ModelContext, sources: SourceManager) {
        let isConfigured = self.context != nil
        self.context = context; self.sources = sources
        guard !isConfigured else { resume(); return }
        networkTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: Notification.Name("LNReaderNetworkChanged")) {
                self?.networkPolicyChanged()
            }
        }
        do {
            // One fetch, and no disk on the main actor: checking that each finished
            // download still has its files reads a manifest per item, which is
            // seconds of I/O for a big library. That part runs detached below.
            var completed: [(id: PersistentIdentifier, sourceKey: String, entryURL: String, chapterURL: String)] = []
            for item in try context.fetch(FetchDescriptor<DownloadItem>()) {
                guard let chapter = item.chapter, let entry = chapter.entry else { context.delete(item); continue }
                if let next = item.state.next(.interrupted) { set(item, next) }
                if let key = key(item) { cache(item.state, for: key) }
                if item.state == .completed {
                    completed.append((item.persistentModelID, entry.sourceKey, entry.url, chapter.url))
                }
            }
            try context.save()
            resume()
            guard !completed.isEmpty else { return }
            Task { [weak self] in
                let missing = await Task.detached(priority: .utility) {
                    completed.filter {
                        OfflineChapters.manifest(sourceKey: $0.sourceKey, entryURL: $0.entryURL, chapterURL: $0.chapterURL) == nil
                    }.map(\.id)
                }.value
                guard let self, let context = self.context, !missing.isEmpty else { return }
                for id in missing {
                    guard let item = context.model(for: id) as? DownloadItem, let next = item.state.next(.missingFiles) else { continue }
                    self.set(item, next)
                    item.error = "Offline files are missing. Retry this download."
                    self.countsChanged(for: item)
                }
                self.persist()
            }
        } catch { message = error.localizedDescription }
    }
    func enqueue(_ chapters: [Chapter], userInitiated: Bool = true) {
        guard let context else { return }
        do {
            var lastOrder = FetchDescriptor<DownloadItem>(sortBy: [SortDescriptor(\.order, order: .reverse)])
            lastOrder.fetchLimit = 1
            var order = (try context.fetch(lastOrder)).first?.order ?? 0
            var changed = false
            for incoming in ChapterOrder.oldestFirst(chapters) {
                guard let chapter = context.model(for: incoming.persistentModelID) as? Chapter,
                      chapter.entry?.isLocal == false, !chapter.hidden else { continue }
                if let item = chapter.downloadItem {
                    guard item.state.shouldResume(includingPaused: true) else { continue }
                    set(item, .queued); item.error = nil
                } else {
                    order += 1
                    let item = DownloadItem(chapter: chapter, order: order)
                    context.insert(item); chapter.downloadItem = item
                    set(item, .queued)
                }
                changed = true
            }
            guard changed else {
                // A manual tap can also wake a queue waiting for connectivity.
                resume()
                return
            }
            queueRevision &+= 1
            try context.save()
            resume()
            if userInitiated { keepRunningInBackground() } else { LibraryMaintenance.scheduleDownloads() }
        } catch { message = error.localizedDescription }
    }
    /// The queue keeps going when the user leaves the app, with progress in the
    /// system UI; if iOS will not take that, a processing task picks it up later.
    private func keepRunningInBackground() {
        let baseline = finishedCount
        let work = LibraryMaintenance.ContinuedWork(title: "Downloading chapters", progress: { [weak self] in
            guard let self, self.isRunning else { return nil }
            let done = max(0, self.finishedCount - baseline)
            let left = self.stateCounts[.queued, default: 0] + self.stateCounts[.downloading, default: 0]
            let live = self.liveProgress.values.reduce(0, +)
            return (Double(done) + live, done + left, "\(done) of \(done + left) chapters")
        }, stop: { [weak self] in
            self?.worker?.cancel()
        })
        if !LibraryMaintenance.continueInBackground(.downloads, work) { LibraryMaintenance.scheduleDownloads() }
    }
    private var finishedCount: Int { stateCounts[.completed, default: 0] + stateCounts[.failed, default: 0] }
    func pause(_ item: DownloadItem) {
        guard let next = item.state.next(.pause) else { return }
        set(item, next)
        if active == item.persistentModelID {
            let stopping = worker
            stopping?.cancel()
            Task { [weak self] in await stopping?.value; self?.resume() }
        }
        persist()
    }
    func retry(_ item: DownloadItem) {
        guard item.state.shouldResume(includingPaused: true) else { return }
        set(item, .queued); item.error = nil; queueRevision &+= 1
        persist(); resume(); keepRunningInBackground()
    }
    func remove(_ item: DownloadItem) {
        removeBatch([item])
    }

    func removeBatch(_ items: [DownloadItem]) {
        guard let context, !items.isEmpty else { return }
        var deferred: [DownloadItem] = []
        var foldersToDelete: [URL] = []
        var invalidatedEntries = Set<PersistentIdentifier>()
        var deletedAny = false

        for item in items {
            if active == item.persistentModelID {
                set(item, .paused)
                deferred.append(item)
                continue
            }
            if let key = key(item) { cache(nil, for: key); liveProgress[key] = nil }
            if let chapter = item.chapter, let entry = chapter.entry {
                foldersToDelete.append(OfflineChapters.folder(sourceKey: entry.sourceKey, entryURL: entry.url, chapterURL: chapter.url))
                chapter.downloadItem = nil
                invalidatedEntries.insert(entry.persistentModelID)
            }
            context.delete(item)
            deletedAny = true
        }

        if !invalidatedEntries.isEmpty {
            LibraryChapterCounts.shared.invalidate(Array(invalidatedEntries))
        }
        if deletedAny || !deferred.isEmpty {
            do { try context.save() }
            catch {
                // Keep the durable bytes if the model removal couldn't be committed.
                if !deferred.isEmpty { worker?.cancel() }
                message = error.localizedDescription
                return
            }
        }
        if !foldersToDelete.isEmpty {
            let previous = pendingFileRemoval
            pendingFileRemoval = Task.detached(priority: .utility) {
                await previous?.value
                for folder in foldersToDelete {
                    try? FileManager.default.removeItem(at: folder)
                }
            }
        }
        if !deferred.isEmpty {
            let stopping = worker
            stopping?.cancel()
            Task { [weak self] in
                await stopping?.value
                self?.removeBatch(deferred)
                self?.resume()
            }
        }
    }
    private var connectionAction: DownloadConnectionAction {
        let monitor = NetworkMonitor.shared
        return .evaluate(hasWork: isRunning || stateCounts[.queued, default: 0] > 0,
                         connected: monitor.isConnected(), onWiFi: monitor.isOnWiFi(),
                         wifiOnly: UserDefaults.standard.object(forKey: "downloads.wifiOnly") as? Bool ?? true)
    }
    /// The transport may change mid-chapter, not just between two queued items.
    /// Cancel the active chapter on loss of an allowed path; cancellation returns
    /// it to queued (never changes a user-paused item). The next path event resumes.
    func networkPolicyChanged() {
        let action = connectionAction
        guard action != .idle else { return }
        if let waiting = action.waitMessage {
            message = waiting
            worker?.cancel()
        } else {
            resume()
        }
    }
    func resume() {
        if let stopping = worker, stopping.isCancelled {
            Task { [weak self] in await stopping.value; self?.resume() }
            return
        }
        guard worker == nil, stateCounts[.queued, default: 0] > 0, let context, let sources else { return }
        isRunning = true
        worker = Task {
            // Without a continued processing task this buys ~30 s; when it runs
            // out the chapter in flight goes back to the queue. With one, iOS
            // keeps the app running, so the queue carries on.
            backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Chapter downloads") {
                MainActor.assumeIsolated {
                    let manager = ChapterDownloadManager.shared
                    if !LibraryMaintenance.isContinuing(.downloads) { manager.worker?.cancel() }
                    if manager.backgroundID != .invalid {
                        UIApplication.shared.endBackgroundTask(manager.backgroundID); manager.backgroundID = .invalid
                    }
                }
            }
            var unsavedCount = 0
            var queue = DownloadQueueCursor<DownloadItem>()
            defer {
                if unsavedCount > 0 {
                    do { try context.save() } catch { message = error.localizedDescription }
                    unsavedCount = 0
                }
                LibraryMaintenance.finishContinuation(.downloads)
                active = nil; isRunning = false; worker = nil
                if backgroundID != .invalid { UIApplication.shared.endBackgroundTask(backgroundID); backgroundID = .invalid }
            }
            do {
                while !Task.isCancelled {
                    if let waiting = connectionAction.waitMessage { message = waiting; break }
                    message = nil
                    let next = try queue.next(revision: queueRevision) {
                        // Exclude completed history once per order revision, not once per chapter.
                        try context.fetch(FetchDescriptor<DownloadItem>(sortBy: [SortDescriptor(\.order)]))
                            .filter { $0.state == .queued }
                    } eligible: {
                        $0.modelContext != nil && !$0.isDeleted && $0.state == .queued && $0.chapter?.entry != nil
                    }
                    guard let item = next, let chapter = item.chapter, let entry = chapter.entry else { break }
                    // No save here: `configure` requeues stale `.downloading` rows, and the
                    // outcome below is saved. Coalescing saves (batches of 3 or at queue end)
                    // avoids re-running every `@Query` in the app after every single chapter.
                    guard let claimed = item.state.next(.claim) else { continue }
                    active = item.persistentModelID; set(item, claimed); item.error = nil
                    do {
                        try await download(chapter, entry: entry, item: item, sources: sources)
                        try Task.checkCancellation()
                        guard item.modelContext != nil else { continue }
                        if let finished = item.state.next(.installed) {
                            set(item, finished); item.progress = 1
                            countsChanged(for: item)
                        }
                        if let key = key(item) { liveProgress[key] = nil }
                    } catch {
                        guard item.modelContext != nil else { continue }
                        if Task.isCancelled {
                            let state = item.state.afterInterruption
                            if item.state != state { set(item, state) }
                        }
                        else if let failed = item.state.next(.failed) { set(item, failed); item.error = error.localizedDescription }
                    }
                    if item.modelContext != nil, let key = key(item) { liveProgress[key] = nil }
                    active = nil
                    unsavedCount += 1
                    if unsavedCount >= 3 || stateCounts[.queued, default: 0] == 0 {
                        try context.save()
                        unsavedCount = 0
                    }
                }
            } catch { message = error.localizedDescription }
        }
    }
    func stop() async { worker?.cancel(); await worker?.value }
    private func persist() { do { try context?.save() } catch { message = error.localizedDescription } }
    /// Everything a chapter's download touches besides the queue's own rows
    /// runs in `fetch`, off the main actor. Only the queue bookkeeping (a few
    /// model writes and one save per chapter) stays here, because the queue
    /// screen edits the same rows.
    private func download(_ chapter: Chapter, entry: Entry, item: DownloadItem, sources: SourceManager) async throws {
        let job = DownloadJob(sourceKey: entry.sourceKey, entryURL: entry.url, chapterURL: chapter.url,
                              chapterName: chapter.name, kind: entry.kind)
        let source: DownloadJob.Source
        if entry.kind == .novel {
            guard let novel = sources.novelSource(forKey: entry.sourceKey) else { throw CocoaError(.fileNoSuchFile) }
            source = .novel(novel)
        } else {
            guard let manga = sources.mangaSource(forKey: entry.sourceKey) else { throw CocoaError(.fileNoSuchFile) }
            source = .manga(manga)
        }
        // A chapter removed and immediately re-enqueued must not lose its new
        // files to an older asynchronous deletion of the same folder.
        await pendingFileRemoval?.value
        try Task.checkCancellation()
        let key = key(item)
        try await Self.fetch(job, from: source) { @MainActor [weak self] fraction in
            if let key { self?.liveProgress[key] = fraction }
        }
    }

    /// One chapter to download, as plain values: no models cross into `fetch`.
    private struct DownloadJob: Sendable {
        enum Source: Sendable {
            case novel(any NovelSource)
            case manga(any MangaSource)
        }
        let sourceKey: String
        let entryURL: String
        let chapterURL: String
        let chapterName: String
        let kind: ContentKind
    }

    /// Fetch a chapter and write it to its offline folder: source calls, page
    /// requests, disk writes and the manifest, all off the main actor. A
    /// removed or paused item cancels the worker, which cancels this.
    @concurrent
    private nonisolated static func fetch(
        _ job: DownloadJob,
        from source: DownloadJob.Source,
        progress: @escaping @Sendable @MainActor (Double) -> Void
    ) async throws {
        var root = OfflineChapters.root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var values = URLResourceValues(); values.isExcludedFromBackup = true; try root.setResourceValues(values)
        let folder = OfflineChapters.folder(sourceKey: job.sourceKey, entryURL: job.entryURL, chapterURL: job.chapterURL)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Removing the old manifest prevents partial replacements being advertised as complete.
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("manifest.json"))
        let sourceChapter = SourceChapter(url: job.chapterURL, name: job.chapterName)
        var files: [String] = []
        switch source {
        case .novel(let source):
            try checkSpace(at: root)
            let html = try await source.chapterHTML(sourceChapter)
            try Task.checkCancellation()
            guard !html.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            try Data(html.utf8).write(to: folder.appendingPathComponent("chapter.html"), options: .atomic)
            files = ["chapter.html"]
        case .manga(let source):
            let pages = try await source.pages(sourceChapter)
            guard !pages.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            // Once per chapter: the 200 MB margin covers a chapter, and a full
            // disk still fails the write below.
            try checkSpace(at: root)
            let loader = PageLoader()
            let total = pages.count
            let maxConcurrent = 3
            var orderedFiles = [String](repeating: "", count: total)
            var completed = 0
            try await withThrowingTaskGroup(of: (Int, String).self) { group in
                var nextIndex = 0
                func enqueueNext() {
                    guard nextIndex < total else { return }
                    let index = nextIndex
                    let page = pages[index]
                    nextIndex += 1
                    group.addTask {
                        try Task.checkCancellation()
                        // Resolve lazy image URLs and preserve source-specific request headers.
                        let request = try await source.imageRequest(page)
                        guard let url = request.url else { throw CocoaError(.fileReadCorruptFile) }
                        let imagePage = SourcePage(index: index, url: url.absoluteString, headers: request.allHTTPHeaderFields ?? [:])
                        let data = try await loader.bytesForDownload(imagePage, sourceKey: job.sourceKey)
                        try Task.checkCancellation()
                        guard let probe = CGImageSourceCreateWithData(data as CFData, nil),
                              CGImageSourceGetCount(probe) > 0 else {
                            // Drop the bad response, otherwise Retry can only read the same bytes.
                            await ChapterCache.shared.remove(imagePage.url)
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        let name = String(format: "%06d.page", index)
                        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
                        return (index, name)
                    }
                }
                for _ in 0..<min(maxConcurrent, total) { enqueueNext() }
                while let (index, name) = try await group.next() {
                    orderedFiles[index] = name
                    completed += 1
                    await progress(Double(completed) / Double(total))
                    enqueueNext()
                }
            }
            files = orderedFiles
        }
        try Task.checkCancellation()
        let manifest = OfflineChapters.Manifest(sourceKey: job.sourceKey, entryURL: job.entryURL,
                                                chapterURL: job.chapterURL, kind: job.kind, files: files)
        try JSONEncoder().encode(manifest).write(to: folder.appendingPathComponent("manifest.json"), options: .atomic)
    }

    /// Never on the main actor: the "important usage" capacity is a synchronous
    /// call to the system's storage service, about 45 ms. Made once per page on
    /// the main actor, it stalled the reader four times a second while a
    /// chapter downloaded behind it.
    private nonisolated static func checkSpace(at url: URL) throws {
        let free = try url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? 0
        guard free > 200 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
    }

    // MARK: Reading-driven automation

    /// Chapters already counted for download-ahead this session, so the queue is
    /// touched once per chapter and not on every progress tick.
    private var aheadTriggered: Set<PersistentIdentifier> = []

    /// Called as a chapter is read. With "Download ahead" on, queues the next few
    /// chapters by number (never `sourceOrder`) that have no download yet.
    func chapterOpened(_ chapter: Chapter) {
        let ahead = UserDefaults.standard.integer(forKey: "downloads.aheadCount")
        guard ahead > 0, let entry = chapter.entry, entry.inLibrary, !entry.isLocal,
              chapter.chapterNumber >= 0,
              aheadTriggered.insert(chapter.persistentModelID).inserted else { return }
        var seen = Set<Double>()
        let window = entry.visibleChapters
            .filter { $0.chapterNumber > chapter.chapterNumber }
            .sorted { $0.chapterNumber < $1.chapterNumber }
            .filter { seen.insert($0.chapterNumber).inserted }
            .prefix(ahead)
        let missing = window.filter { $0.downloadItem == nil }
        if !missing.isEmpty { enqueue(missing, userInitiated: false) }
    }

    /// Called when a chapter flips to read. "Delete after reading" removes the
    /// download of the chapter `offset - 1` places behind it (1 = the one just
    /// read), optionally sparing bookmarks.
    func chapterFinished(_ chapter: Chapter) {
        let offset = UserDefaults.standard.integer(forKey: "downloads.deleteAfterRead")
        guard offset > 0, let entry = chapter.entry, !entry.isLocal, chapter.chapterNumber >= 0 else { return }
        let keepBookmarked = UserDefaults.standard.object(forKey: "downloads.keepBookmarked") as? Bool ?? true
        var seen = Set<Double>()
        let numbers = entry.chapters
            .map(\.chapterNumber)
            .filter { $0 <= chapter.chapterNumber && $0 >= 0 }
            .sorted(by: >)
            .filter { seen.insert($0).inserted }
        guard numbers.count >= offset else { return }
        let target = numbers[offset - 1]
        for old in entry.chapters where old.chapterNumber == target {
            guard let item = old.downloadItem, item.state == .completed else { continue }
            if keepBookmarked && old.bookmark { continue }
            remove(item)
        }
    }

    /// Chapters the user marked read by hand (selection bar). With "Remove after
    /// marked as read" on, their downloads go, sparing bookmarks if asked.
    func chaptersMarkedRead(_ chapters: [Chapter]) {
        guard UserDefaults.standard.bool(forKey: "downloads.deleteOnMarkRead") else { return }
        let keepBookmarked = UserDefaults.standard.object(forKey: "downloads.keepBookmarked") as? Bool ?? true
        let items = chapters.compactMap { chapter -> DownloadItem? in
            guard chapter.entry?.isLocal == false, let item = chapter.downloadItem, item.state == .completed else { return nil }
            if keepBookmarked && chapter.bookmark { return nil }
            return item
        }
        removeBatch(items)
    }

    // MARK: Queue and per-title actions

    /// Items still to do, in the order they will run.
    private func pending() -> [DownloadItem] {
        guard let context else { return [] }
        let all = (try? context.fetch(FetchDescriptor<DownloadItem>(sortBy: [SortDescriptor(\.order)]))) ?? []
        return all.filter { $0.state != .completed }
    }

    func storedItem(_ chapterURL: String, in entry: Entry) -> DownloadItem? {
        entry.chapters.first { $0.url == chapterURL }?.downloadItem
    }

    func download(_ chapterURL: String, in entry: Entry) {
        guard let chapter = entry.chapters.first(where: { $0.url == chapterURL }) else { return }
        enqueue([chapter])
    }

    /// The next `count` unread chapters that are not already downloaded, oldest first;
    /// `nil` means every unread one.
    func enqueueUnread(_ count: Int?, in entry: Entry) {
        let candidates = ChapterOrder.oldestFirst(
            entry.visibleChapters.filter { !$0.read && !$0.isDownloaded }
        )
        enqueue(count.map { Array(candidates.prefix($0)) } ?? candidates)
    }

    func deleteDownloads(in entry: Entry) {
        removeBatch(entry.chapters.compactMap(\.downloadItem))
    }

    func pauseAll() {
        let items = pending().filter { $0.state == .queued || $0.state == .downloading }
        guard !items.isEmpty else { return }
        let stopsActive = items.contains { $0.persistentModelID == active }
        for item in items { set(item, .paused) }
        if stopsActive { worker?.cancel() }
        persist()
    }
    func resumeAll() { requeue(includingPaused: true) }
    func retryFailed() { requeue(includingPaused: false) }
    private func requeue(includingPaused: Bool) {
        let items = pending().filter { $0.state.shouldResume(includingPaused: includingPaused) }
        if !items.isEmpty {
            for item in items { set(item, .queued); item.error = nil }
            queueRevision &+= 1
            persist()
        }
        guard stateCounts[.queued, default: 0] > 0 else { return }
        resume(); keepRunningInBackground()
    }
    func cancelAll() {
        removeBatch(pending())
    }
    func clearAll() {
        guard let context else { return }
        removeBatch((try? context.fetch(FetchDescriptor<DownloadItem>())) ?? [])
    }

    func moveToTop(_ item: DownloadItem) {
        let first = pending().first?.order ?? item.order
        item.order = first - 1
        queueRevision &+= 1
        persist()
    }

    /// Reorder the pending queue as the list showed it. The same set of `order`
    /// values is handed out again, so finished rows keep their place.
    func move(_ items: [DownloadItem], from source: IndexSet, to destination: Int) {
        var reordered = items
        reordered.move(fromOffsets: source, toOffset: destination)
        let slots = items.map(\.order).sorted()
        for (item, slot) in zip(reordered, slots) { item.order = slot }
        queueRevision &+= 1
        persist()
    }

    /// Bytes under the downloads folder; walks the disk, so call it off the main actor.
    nonisolated static func storageBytes() -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = FileManager.default.enumerator(at: OfflineChapters.root, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        let requestedKeys = Set(keys)
        for case let url as URL in walker {
            guard !Task.isCancelled else { break }
            guard let values = try? url.resourceValues(forKeys: requestedKeys), values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
