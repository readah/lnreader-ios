import Foundation
import CryptoKit
import SwiftData

@main @MainActor struct OfflineLibraryChecks {
    static func main() throws {
        let schema = Schema(versionedSchema: SchemaV4.self)
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let context = ModelContext(container)
        let entry = Entry(kind: .novel, sourceKey: "ln:test-backup", url: "/test", title: "Original title")
        entry.inLibrary = true
        let chapter = Chapter(url: "/test/chapter", name: "One", chapterNumber: 1)
        context.insert(entry); context.insert(chapter); chapter.entry = entry
        chapter.read = true; chapter.progress = 60; chapter.bookmark = true; chapter.paragraphIndex = 8
        let history = History(chapterURL: chapter.url, lastRead: Date(timeIntervalSince1970: 100))
        context.insert(history); history.chapter = chapter; chapter.history = history; history.timeRead = 120
        let category = Category(name: "Favorites"); context.insert(category); entry.categories = [category]
        let track = Track(syncId: 2, remoteId: 321, title: "Tracking")
        context.insert(track); track.entry = entry; track.lastChapterRead = 10
        try context.save()
        let snapshot = try LibraryBackup.snapshot(context: context)
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
        let data = try LibraryBackup.seal(JSONEncoder().encode(snapshot), recoveryKey: key)
        precondition(LibraryBackup.isEncrypted(data))
        let restored = try LibraryBackup.open(data, recoveryKey: key)
        precondition(restored.entries.first?.chapters.first?.paragraph == 8)
        var tampered = data; tampered[tampered.count - 1] ^= 1
        try rejects { _ = try LibraryBackup.open(tampered, recoveryKey: key) }
        try rejects { _ = try LibraryBackup.open(data, recoveryKey: Data(repeating: 0, count: 32).base64EncodedString()) }
        try rejects { _ = try LibraryBackup.open(Data("not a backup".utf8), recoveryKey: key) }

        let unencryptedData = try LibraryBackup.packUnencrypted(JSONEncoder().encode(snapshot))
        precondition(!LibraryBackup.isEncrypted(unencryptedData))
        let restoredUnencrypted = try LibraryBackup.open(unencryptedData)
        precondition(restoredUnencrypted.entries.first?.chapters.first?.paragraph == 8)
        var tamperedUnencrypted = unencryptedData; tamperedUnencrypted[tamperedUnencrypted.count - 1] ^= 1
        try rejects { _ = try LibraryBackup.open(tamperedUnencrypted) }
        let rawJson = try JSONEncoder().encode(snapshot)
        precondition(!LibraryBackup.isEncrypted(rawJson))
        let restoredJson = try LibraryBackup.open(rawJson)
        precondition(restoredJson.entries.first?.chapters.first?.paragraph == 8)
        let bad = LibraryBackup.Snapshot(createdAt: .now, entries: [], categories: [], preferences: snapshot.preferences,
                                        localFiles: ["../escape/file": Data()])
        try rejects { try LibraryBackup.validate(bad) }
        let target = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        _ = try LibraryBackup.restore(restored, container: target)
        let check = ModelContext(target)
        let e = try check.fetch(FetchDescriptor<Entry>())[0]
        precondition(e.inLibrary && e.chapters.count == 1 && e.categories.first?.name == "Favorites")
        precondition(e.chapters[0].read && e.chapters[0].bookmark && e.chapters[0].history?.timeRead == 120)
        precondition(e.tracks.first?.lastChapterRead == 10)
        e.title = "Keep my title"; e.chapters[0].progress = 90; e.tracks[0].lastChapterRead = 20
        try check.save()
        _ = try LibraryBackup.restore(restored, container: target)
        let verify = ModelContext(target)
        let merged = try verify.fetch(FetchDescriptor<Entry>())
        precondition(merged.count == 1 && merged[0].title == "Keep my title")
        precondition(merged[0].chapters.count == 1 && merged[0].chapters[0].progress == 90)
        precondition(merged[0].tracks[0].lastChapterRead == 20)
        try checkNewNativeSourceRoundTrip(schema: schema)
        try checkOfflineFiles()
        checkQueuePlanning()
        checkTransferPresentation()
        checkNetworkQueueTransitions()
        precondition(!LibraryUpdatePolicy.permits(strategy: .never, hasFetched: false, status: .ongoing,
            hasUnread: true, skipUnread: false, skipCompleted: false))
        precondition(!LibraryUpdatePolicy.permits(strategy: .onlyFetchOnce, hasFetched: true, status: .ongoing,
            hasUnread: true, skipUnread: false, skipCompleted: false))
        precondition(LibraryUpdatePolicy.permits(strategy: .onlyFetchOnce, hasFetched: false, status: .ongoing,
            hasUnread: false, skipUnread: true, skipCompleted: true))
        precondition(!LibraryUpdatePolicy.permits(strategy: .always, hasFetched: false, status: .publishingFinished,
            hasUnread: true, skipUnread: false, skipCompleted: true))
        precondition(!LibraryUpdatePolicy.permits(strategy: .always, hasFetched: true, status: .ongoing,
            hasUnread: true, skipUnread: true, skipCompleted: false))
        print("PASS: backup encryption/authentication, wrong-key/tamper rejection, traversal rejection, full-state restore, idempotent non-destructive merge, offline manifests and missing files")
    }
    static func checkNewNativeSourceRoundTrip(schema: Schema) throws {
        let fixtures: [(key: String, kind: ContentKind, url: String)] = [
            ("builtin:mangapill", .manga, "/manga/12/example"),
            ("builtin:mangakatana", .manga, "/manga/example.12"),
            ("builtin:readnovelfull", .novel, "/example.html"),
            ("builtin:novgo", .novel, "/example.html"),
        ]
        let source = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        let context = ModelContext(source)
        for item in fixtures {
            let entry = Entry(kind: item.kind, sourceKey: item.key, url: item.url, title: item.key)
            entry.inLibrary = true
            context.insert(entry)
            if item.key == "builtin:novgo" {
                // A paged directory can persist sparse absolute positions
                // while lastUpdate remains nil until an authoritative refresh.
                for position in [100, 101, 3955] {
                    let chapter = Chapter(url: "/example/part-\(position).html", name: "Part \(position)",
                                          chapterNumber: Double(position + 1), sourceOrder: position)
                    context.insert(chapter)
                    chapter.entry = entry
                }
            }
        }
        try context.save()
        let snapshot = try LibraryBackup.snapshot(context: context)
        let data = try LibraryBackup.packUnencrypted(JSONEncoder().encode(snapshot))
        let decoded = try LibraryBackup.open(data)
        let target = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        _ = try LibraryBackup.restore(decoded, container: target)
        let restored = try ModelContext(target).fetch(FetchDescriptor<Entry>())
        precondition(restored.count == fixtures.count)
        for item in fixtures {
            precondition(restored.contains { $0.sourceKey == item.key && $0.kind == item.kind && $0.url == item.url && $0.inLibrary })
        }
        let sparse = restored.first { $0.sourceKey == "builtin:novgo" }
        precondition(sparse?.lastUpdate == nil)
        precondition(sparse?.chapters.map(\.sourceOrder).sorted() == [100, 101, 3955])
        // The same path on two novel sources identifies two distinct books.
        _ = try LibraryBackup.restore(decoded, container: target)
        let merged = try ModelContext(target).fetch(FetchDescriptor<Entry>())
        precondition(merged.count == fixtures.count)
        precondition(merged.first { $0.sourceKey == "builtin:novgo" }?.chapters.count == 3)
        print("PASS: native backup preserves source identity and sparse absolute chapter positions")
    }

    static func checkTransferPresentation() {
        // The row and queue feed the same stable phase. Only a real page fraction
        // is measurable; unknown progress must never animate a fabricated sweep.
        let available = ChapterDownloadStatus.none
        precondition(available.phase == .available && available.measuredFraction == nil)
        for bad in [0.0, -0.1, Double.nan, Double.infinity] {
            let transfer = ChapterDownloadStatus(queueState: .downloading, progress: bad)
            precondition(transfer.phase == .transferring && transfer.measuredFraction == nil)
        }
        let series: [DownloadState] = [.queued, .downloading, .paused, .queued, .downloading, .completed]
        let phases = series.map { ChapterDownloadStatus(queueState: $0, progress: 0.37).phase }
        precondition(phases == [.queued, .transferring, .paused, .queued, .transferring, .complete])
        precondition(ChapterDownloadStatus.downloading(0.37).measuredFraction == 0.37)
        precondition(ChapterDownloadStatus.downloading(1.25).measuredFraction == 1)
        for state in [DownloadState.queued, .paused, .failed, .completed] {
            precondition(ChapterDownloadStatus(queueState: state, progress: 0.9).measuredFraction == nil)
        }
        print("PASS: chapter and queue transfer presentation, reverse/complete, finite real progress only")
    }

    static func checkNetworkQueueTransitions() {
        func action(_ state: DownloadState, connected: Bool = true, wifi: Bool, wifiOnly: Bool = true) -> DownloadConnectionAction {
            .evaluate(hasWork: state == .queued || state == .downloading,
                      connected: connected, onWiFi: wifi, wifiOnly: wifiOnly)
        }
        precondition(action(.queued, wifi: true) == .resume)
        precondition(action(.downloading, wifi: false) == .waitForWiFi)
        let autoPaused = DownloadState.downloading.afterInterruption
        precondition(autoPaused == .queued && action(autoPaused, wifi: false) == .waitForWiFi)
        precondition(action(autoPaused, wifi: true) == .resume && action(autoPaused, wifi: false, wifiOnly: false) == .resume)
        precondition(action(autoPaused, connected: false, wifi: false, wifiOnly: false) == .waitForNetwork)
        // A user action racing the interrupted worker wins: paused, failed and completed
        // chapters never auto-resume; a deliberate retry remains queued.
        for state in [DownloadState.paused, .failed, .completed] {
            precondition(state.afterInterruption == state && action(state, wifi: true) == .idle)
        }
        precondition(DownloadState.queued.afterInterruption == .queued)
        print("PASS: Wi-Fi loss, offline, policy change, recovery and manual pause/retry transitions")
    }

    /// Exercise the same cursor and retry policy the download worker uses, including
    /// live pause/removal, reordering, a newly queued item, and a large stable drain.
    static func checkQueuePlanning() {
        var states: [Int: DownloadState] = [0: .queued, 1: .queued, 2: .paused, 3: .failed, 4: .completed, 5: .queued]
        var order = [0, 1, 2, 3, 4, 5]
        var loads = 0
        var cursor = DownloadQueueCursor<Int>()
        func next(_ revision: UInt64) -> Int? {
            cursor.next(revision: revision) {
                loads += 1
                return order.filter { states[$0] == .queued }
            } eligible: { states[$0] == .queued }
        }
        precondition(next(0) == 0); states[0] = .completed
        states[1] = .paused
        states[5] = nil
        precondition(next(0) == nil && loads == 1, "paused/deleted rows are not started")
        for id in order where states[id]?.shouldResume(includingPaused: false) == true { states[id] = .queued }
        states[6] = .queued
        order = [6, 5, 4, 3, 2, 1, 0]
        precondition(next(1) == 6 && next(1) == 3 && next(1) == nil && loads == 2)
        precondition(states[1] == .paused && states[2] == .paused && states[4] == .completed)
        for state in DownloadState.allCases {
            precondition(state.shouldResume(includingPaused: true) == (state == .paused || state == .failed))
        }

        let backlog = Array(0..<10_000)
        var large = DownloadQueueCursor<Int>()
        var queries = 0, checks = 0, drained = 0
        while let id = large.next(revision: 0, load: { queries += 1; return backlog }, eligible: { _ in checks += 1; return true }) {
            precondition(id == drained); drained += 1
        }
        precondition(queries == 1 && checks == backlog.count && drained == backlog.count)
        print("PASS: download cursor drains 10000 slots in order with 1 ordered load and 10000 eligibility checks; live reorder, pause, remove and retry-failed isolation")
    }
    static func rejects(_ body: () throws -> Void) throws {
        var rejected = false
        do { try body() } catch { rejected = true }
        precondition(rejected)
    }
    static func checkOfflineFiles() throws {
        let id = UUID().uuidString
        let folder = OfflineChapters.folder(sourceKey: id, entryURL: "entry", chapterURL: "chapter")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let manifest = OfflineChapters.Manifest(sourceKey: id, entryURL: "entry", chapterURL: "chapter", kind: .novel, files: ["chapter.html"])
        try JSONEncoder().encode(manifest).write(to: folder.appendingPathComponent("manifest.json"))
        precondition(OfflineChapters.novel(sourceKey: id, entryURL: "entry", chapterURL: "chapter") == nil)
        try Data("<p>Offline</p>".utf8).write(to: folder.appendingPathComponent("chapter.html"))
        precondition(OfflineChapters.novel(sourceKey: id, entryURL: "entry", chapterURL: "chapter") == "<p>Offline</p>")
        let bad = OfflineChapters.Manifest(sourceKey: id, entryURL: "entry", chapterURL: "chapter", kind: .novel, files: ["../outside"])
        try JSONEncoder().encode(bad).write(to: folder.appendingPathComponent("manifest.json"))
        precondition(OfflineChapters.manifest(sourceKey: id, entryURL: "entry", chapterURL: "chapter") == nil)
        precondition(folder != OfflineChapters.folder(sourceKey: id + "entry", entryURL: "", chapterURL: "chapter"))
    }
}
