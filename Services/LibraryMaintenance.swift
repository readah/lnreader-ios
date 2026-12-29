import BackgroundTasks
import Foundation
import SwiftData
import UIKit
import UserNotifications

@MainActor enum LibraryMaintenance {
    #if LNREADER_BLOOD
    static let refreshID = "org.readah.lnreader.bloodpreview.library.refresh"
    static let downloadID = "org.readah.lnreader.bloodpreview.chapter.downloads"
    #else
    static let refreshID = "com.lnreader.library.refresh"
    static let downloadID = "com.lnreader.chapter.downloads"
    #endif
    static var container: ModelContainer?

    /// Copy reads to same-numbered chapters from other scanlators, once, for
    /// entries read before `ChapterTwins` existed.
    static func reconcileTwinReads() {
        let key = "maintenance.twinReads.v1"
        guard !UserDefaults.standard.bool(forKey: key), let container else { return }
        let context = container.mainContext
        guard let entries = try? context.fetch(FetchDescriptor<Entry>()) else { return }
        var changed = 0
        for entry in entries { changed += ChapterTwins.reconcile(entry) }
        if changed > 0 {
            try? context.save()
            LibraryChapterCounts.shared.invalidate()
        }
        UserDefaults.standard.set(true, forKey: key)
    }

    /// Fill in `Chapter.hidden` from the saved scanlator rules, once, for a store
    /// migrated from before the column existed. Later changes keep it current
    /// (`ChapterVisibility`).
    static func reconcileVisibility() {
        let key = "maintenance.visibility.v1"
        guard !UserDefaults.standard.bool(forKey: key), let container else { return }
        UserDefaults.standard.set(true, forKey: key)
        Task { await ChapterVisibility.reconcileAll(container: container) }
    }

    struct CleanupResult: Sendable {
        var entries = 0
        var chapters = 0
        var skipped = 0
    }

    /// Delete every entry that is not in the library, with its chapters, history,
    /// download rows and files, tracks and per-series settings. Local books and
    /// entries that still have a queued or running download are kept. Runs on a
    /// background context; only plain values cross back.
    @concurrent static func cleanUpOrphans(container: ModelContainer) async -> CleanupResult {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let predicate = #Predicate<Entry> { !$0.inLibrary }
        guard let orphans = try? context.fetch(FetchDescriptor<Entry>(predicate: predicate)) else { return CleanupResult() }
        var result = CleanupResult()
        let defaults = UserDefaults.standard
        let files = FileManager.default
        for entry in orphans {
            if entry.isLocal { continue }
            let pending = entry.chapters.contains { $0.downloadItem.map { $0.state == .queued || $0.state == .downloading } ?? false }
            if pending { result.skipped += 1; continue }
            let key = "\(entry.sourceKey)::\(entry.url)"
            for chapter in entry.chapters {
                let folder = OfflineChapters.folder(sourceKey: entry.sourceKey, entryURL: entry.url, chapterURL: chapter.url)
                try? files.removeItem(at: folder)
            }
            defaults.removeObject(forKey: ScanlatorPreference.defaultsKey(key))
            defaults.removeObject(forKey: "mangareader.\(key)")
            result.chapters += entry.chapters.count
            result.entries += 1
            context.delete(entry)
        }
        if result.entries > 0 { try? context.save() }
        return result
    }
    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshID, using: .main) { task in
            Task { @MainActor in handle(task, downloadsOnly: false) }
        }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: downloadID, using: .main) { task in
            Task { @MainActor in handle(task, downloadsOnly: true) }
        }
    }

    // MARK: Continued processing

    /// Work the user started that should keep going once the app leaves the
    /// screen. The work already runs in this process; an iOS 26 continued
    /// processing task keeps the process awake, shows its progress in the
    /// system UI (as Safari's downloads do), and stops it if the user or the
    /// system cancels.
    typealias ContinuedKind = ContinuedTaskRegistry.Kind
    typealias ContinuedWork = ContinuedTaskRegistry.Work
    private static var continued = ContinuedTaskRegistry()

    static func isContinuing(_ kind: ContinuedKind) -> Bool {
        continued.isContinuing(kind)
    }

    /// Ask iOS to keep foreground-started work running. A refusal (including a
    /// sideloaded bundle with a mismatched plist) must not interrupt the actual
    /// refresh/download. Register the exact ID immediately before submitting.
    @discardableResult
    static func continueInBackground(_ kind: ContinuedKind, _ work: ContinuedWork) -> Bool {
        let scheduler = BGTaskScheduler.shared
        let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        do {
            try continued.begin(kind, work: work, bundleID: Bundle.main.bundleIdentifier,
                                permitted: permitted, foreground: UIApplication.shared.applicationState == .active,
                                register: { identifier in
                scheduler.register(forTaskWithIdentifier: identifier, using: .main) { task in
                    guard let task = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
                    Task { @MainActor in run(task) }
                }
            }, submit: { identifier in
                let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: work.title,
                                                               subtitle: work.progress()?.detail ?? work.title)
                request.strategy = .fail
                try scheduler.submit(request)
            })
            UserDefaults.standard.removeObject(forKey: "background.continuedError")
            return true
        } catch {
            print("⚠️ Continued processing request rejected: \(error)")
            UserDefaults.standard.set(error.localizedDescription, forKey: "background.continuedError")
            return false
        }
    }

    /// End at the actual worker boundary, not the next progress poll. A new
    /// refresh can start immediately; the previous job cannot stop it.
    static func finishContinuation(_ kind: ContinuedKind) {
        for identifier in continued.finish(kind) {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
        }
    }

    private static func run(_ task: BGContinuedProcessingTask) {
        let identifier = task.identifier
        guard let work = continued.work(for: identifier) else { task.setTaskCompleted(success: false); return }
        let loop = Task { @MainActor in
            var detail = ""
            while !Task.isCancelled, continued.work(for: identifier) != nil, let state = work.progress() {
                let total = max(state.total, 1)
                let done = state.done.isFinite ? min(max(state.done, 0), Double(total)) : 0
                task.progress.totalUnitCount = Int64(total) * 1000
                task.progress.completedUnitCount = Int64(done * 1000)
                if state.detail != detail {
                    detail = state.detail
                    task.updateTitle(work.title, subtitle: detail)
                }
                try? await Task.sleep(for: .seconds(1))
            }
            // Expiration from a finished run must never cancel its successor.
            let current = continued.remove(identifier)
            if Task.isCancelled { current?.stop() }
            else { task.progress.completedUnitCount = task.progress.totalUnitCount }
            task.expirationHandler = nil
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { loop.cancel() }
    }
    static func schedule() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refreshID)
        guard UserDefaults.standard.bool(forKey: "updates.backgroundEnabled") else {
            UserDefaults.standard.removeObject(forKey: "updates.scheduleBase")
            return
        }
        let hours = max(1, UserDefaults.standard.object(forKey: "updates.intervalHours") as? Double ?? 6)
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        let base = UserDefaults.standard.object(forKey: "updates.lastBackgroundRun") as? Date
            ?? UserDefaults.standard.object(forKey: "updates.scheduleBase") as? Date ?? Date()
        UserDefaults.standard.set(base, forKey: "updates.scheduleBase")
        request.earliestBeginDate = max(Date(timeIntervalSinceNow: 900), base.addingTimeInterval(hours * 3600))
        do {
            try BGTaskScheduler.shared.submit(request)
            UserDefaults.standard.removeObject(forKey: "updates.schedulingError")
        }
        catch { UserDefaults.standard.set(error.localizedDescription, forKey: "updates.schedulingError") }
    }
    static func scheduleDownloads() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: downloadID)
        if let container {
            let items = (try? ModelContext(container).fetch(FetchDescriptor<DownloadItem>())) ?? []
            guard items.contains(where: { $0.state == .queued || $0.state == .downloading }) else {
                BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: downloadID)
                return
            }
        }
        let request = BGProcessingTaskRequest(identifier: downloadID)
        request.requiresNetworkConnectivity = true
        request.requiresExternalPower = false
        do { try BGTaskScheduler.shared.submit(request) }
        catch { UserDefaults.standard.set(error.localizedDescription, forKey: "downloads.schedulingError") }
    }
    private static func handle(_ task: BGTask, downloadsOnly: Bool) {
        let work = Task { @MainActor in
            defer {
                task.expirationHandler = nil
                if !downloadsOnly { schedule() }
            }
            guard let container else { task.setTaskCompleted(success: false); return }
            if !downloadsOnly, !UserDefaults.standard.bool(forKey: "updates.backgroundEnabled") {
                task.setTaskCompleted(success: true); return
            }
            await CloudflareSolveGate.shared.install(WebKitCloudflareSolver())
            let sources = SourceManager()
            sources.registerNativeSources()
            let context = ModelContext(container)
            // The queue is shared with the live Downloads UI. Keep its model objects in the
            // main context even when a background refresh discovers work in its own context.
            let downloadContext = container.mainContext
            let started = Date()
            if !downloadsOnly {
                let manager = LibraryManager()
                // `updateLibrary` runs in its own task, so an expiring background
                // task has to ask it to stop rather than rely on cancellation.
                await withTaskCancellationHandler {
                    await manager.updateLibrary(context: context, sourceManager: sources, automatic: true)
                } onCancel: {
                    Task { @MainActor in manager.cancelUpdate() }
                }
                guard !Task.isCancelled else { task.setTaskCompleted(success: false); return }
                let notify = UserDefaults.standard.bool(forKey: "updates.notify")
                let autoDownload = UserDefaults.standard.bool(forKey: "updates.autoDownloadNew")
                if notify || autoDownload {
                    let predicate = #Predicate<Chapter> {
                        $0.dateFetch != nil && $0.dateFetch! >= started && !$0.hidden && !$0.read
                    }
                    let recentChapters = (try? context.fetch(FetchDescriptor<Chapter>(predicate: predicate))) ?? []
                    let added = recentChapters.filter { $0.entry?.inLibrary == true }
                    if notify, !added.isEmpty {
                        let content = UNMutableNotificationContent()
                        content.title = "New chapters"
                        content.body = "\(added.count) new chapters are ready in Updates."
                        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
                    }
                    if autoDownload, !added.isEmpty {
                        ChapterDownloadManager.shared.configure(context: downloadContext, sources: sources)
                        ChapterDownloadManager.shared.enqueue(added, userInitiated: false)
                    }
                }
                UserDefaults.standard.set(Date(), forKey: "updates.lastBackgroundRun")
            }
            guard !Task.isCancelled else { task.setTaskCompleted(success: false); return }
            ChapterDownloadManager.shared.configure(context: downloadContext, sources: sources)
            ChapterDownloadManager.shared.resume()
            // Keep the BGProcessing assertion while the durable queue runs.
            while ChapterDownloadManager.shared.isRunning && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
            }
            if Task.isCancelled { await ChapterDownloadManager.shared.stop() }
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }
    }
}
