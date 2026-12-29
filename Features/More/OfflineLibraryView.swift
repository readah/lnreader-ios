import Observation
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications

struct OfflineLibraryView: View {
    @Query(sort: \DownloadItem.order) private var queue: [DownloadItem]
    @State private var downloads = ChapterDownloadManager.shared
    @AppStorage("downloads.wifiOnly") private var wifiOnly = true
    @AppStorage("downloads.aheadCount") private var aheadCount = 0
    @AppStorage("downloads.deleteAfterRead") private var deleteAfterRead = 0
    @AppStorage("downloads.keepBookmarked") private var keepBookmarked = true
    @AppStorage("downloads.deleteOnMarkRead") private var deleteOnMarkRead = false
    @State private var storageBytes: Int64?
    @State private var confirmCancelAll = false
    @State private var confirmClearAll = false
    @State private var removingTitle: Removal?

    /// Freeze the explicit selection. Rows downloaded while the confirmation
    /// is on screen are not part of it, nor is a different title's copy.
    private struct Removal {
        let entry: PersistentIdentifier
        let title: String
        let items: Set<PersistentIdentifier>
    }
    private var confirmingTitleRemoval: Binding<Bool> {
        Binding(get: { removingTitle != nil }, set: { if !$0 { removingTitle = nil } })
    }
    @State private var editMode: EditMode = .inactive

    /// Still to do, in the order they will run.
    private var pending: [DownloadItem] { queue.filter { $0.state != .completed } }
    private var completed: [DownloadItem] { queue.filter { $0.state == .completed } }
    private var isEmpty: Bool { queue.isEmpty }
    private var hasRunning: Bool { pending.contains { $0.state == .queued || $0.state == .downloading } }

    var body: some View {
        List {
            if isEmpty {
                ContentUnavailableView(
                    "No downloads yet", systemImage: "arrow.down.circle",
                    description: Text("Download chapters from a title’s chapter list. They show up here while they download and stay readable offline."))
                    .listRowBackground(Color.clear)
            } else {
                overviewSection
            }
            if !pending.isEmpty { queueSection }
            if !completed.isEmpty { downloadedSection }
            automationSection
        }
        .settingsScreen("Downloads")
        .environment(\.editMode, $editMode)
        .appToolbar { toolbarItems }
        .task(id: downloads.isRunning ? nil : Optional(completed.count)) {
            // A long download batch shouldn't walk every page file after each chapter.
            guard !downloads.isRunning else { return }
            let scan = Task.detached(priority: .utility) { ChapterDownloadManager.storageBytes() }
            let bytes = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            if !Task.isCancelled { storageBytes = bytes }
        }
        .appConfirmationDialog("Delete downloads for \(removingTitle?.title ?? "this title")?",
                               isPresented: confirmingTitleRemoval, titleVisibility: .visible) {
            if let selection = removingTitle {
                Button("Delete \(selection.items.count) downloaded chapter\(selection.items.count == 1 ? "" : "s")",
                       role: .destructive) {
                    downloads.removeBatch(completed.filter {
                        selection.items.contains($0.persistentModelID) && $0.chapter?.entry?.persistentModelID == selection.entry
                    })
                    removingTitle = nil
                }
            }
            Button("Cancel", role: .cancel) { removingTitle = nil }
        } message: {
            Text("This removes only the offline copies. Your library and reading progress are kept.")
        }
        .appConfirmationDialog("Cancel every pending download?", isPresented: $confirmCancelAll, titleVisibility: .visible) {
            Button("Cancel \(pending.count) downloads", role: .destructive) { downloads.cancelAll() }
        }
        .appConfirmationDialog("Delete every downloaded chapter?", isPresented: $confirmClearAll, titleVisibility: .visible) {
            Button("Delete all downloads", role: .destructive) { downloads.clearAll() }
        } message: {
            Text("Chapters stay in your library and can be downloaded again.")
        }
    }

    // MARK: Sections

    private var overviewSection: some View {
        Section {
            LabeledContent("Downloaded", value: "\(completed.count) chapters")
            LabeledContent("Storage used", value: storageBytes.map { $0.formatted(.byteCount(style: .file)) } ?? "…")
            Toggle("Wi-Fi only", isOn: $wifiOnly).onChange(of: wifiOnly) { _, _ in downloads.networkPolicyChanged() }
            let failed = pending.count { $0.state == .failed }
            if failed > 0 {
                AppMenuButton("Retry failed (\(failed))", systemImage: "arrow.clockwise") {
                    downloads.retryFailed()
                }
            }
            if !pending.isEmpty {
                AppMenuButton(hasRunning ? "Pause all" : "Resume all", systemImage: hasRunning ? "pause.fill" : "play.fill") {
                    if hasRunning { downloads.pauseAll() } else { downloads.resumeAll() }
                    LibraryMaintenance.scheduleDownloads()
                }
            }
        } footer: {
            if let message = downloads.message { Text(message) }
        }
    }

    private var automationSection: some View {
        Section {
            AppPicker("Download ahead", selection: $aheadCount) {
                Text("Off").tag(0)
                ForEach([1, 2, 3, 5, 10], id: \.self) { Text("\($0) chapters").tag($0) }
            }
            AppPicker("Delete after reading", selection: $deleteAfterRead) {
                Text("Never").tag(0)
                Text("Chapter just read").tag(1)
                Text("Second to last read").tag(2)
                Text("Third to last read").tag(3)
                Text("Fourth to last read").tag(4)
                Text("Fifth to last read").tag(5)
            }
            Toggle("Remove when marked as read", isOn: $deleteOnMarkRead)
            Toggle("Keep bookmarked chapters", isOn: $keepBookmarked)
        } header: {
            Text("While reading")
        }
    }

    private var queueSection: some View {
        Section {
            ForEach(pending) { item in
                DownloadQueueRow(item: item)
            }
            .onMove { source, destination in downloads.move(pending, from: source, to: destination) }
        } header: {
            Text("Queue · \(pending.count)")
        }
    }

    private var downloadedSection: some View {
        let groups = Dictionary(grouping: completed) { $0.chapter?.entry?.persistentModelID }
        let rows = groups.compactMap { _, items -> (entry: Entry, items: [DownloadItem])? in
            guard let entry = items.first?.chapter?.entry else { return nil }
            return (entry, items)
        }.sorted { $0.entry.displayTitle.localizedStandardCompare($1.entry.displayTitle) == .orderedAscending }
        return Section("Downloaded") {
            ForEach(rows, id: \.entry.persistentModelID) { row in
                AppNavigationLink {
                    DownloadedTitleView(entry: row.entry)
                } label: {
                    HStack(spacing: 12) {
                        EntryCoverView(url: row.entry.displayThumbnailURL, cornerRadius: 5)
                            .frame(width: 40, height: 56)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.entry.displayTitle)
                                .font(Typography.headline)
                                .foregroundStyle(AppTheme.foreground)
                            Text("\(row.items.count) offline \(row.items.count == 1 ? "chapter" : "chapters")")
                                .font(Typography.caption)
                                .foregroundStyle(AppTheme.mutedForeground)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Delete", role: .destructive) {
                            removingTitle = Removal(entry: row.entry.persistentModelID, title: row.entry.displayTitle,
                                                    items: Set(row.items.map(\.persistentModelID)))
                        }
                    }
            }
        }
    }

    @AppToolbarBuilder private var toolbarItems: some AppToolbarContent {
        if !isEmpty {
            AppToolbarItem(placement: .topBarTrailing) {
                AppMenu {
                    if pending.count > 1 {
                        AppMenuButton(editMode.isEditing ? "Done reordering" : "Reorder queue", systemImage: "arrow.up.arrow.down") {
                            withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                        }
                    }
                    if !pending.isEmpty {
                        AppMenuButton("Cancel all pending", systemImage: "xmark", role: .destructive) { confirmCancelAll = true }
                    }
                    if !completed.isEmpty {
                        AppMenuButton("Delete all downloads", systemImage: "trash", role: .destructive) { confirmClearAll = true }
                    }
                } label: { AppLabel("More", systemName: "ellipsis.circle", size: 17, relativeTo: .body) }
            }
        }
    }
}

/// The shelf can open an offline chapter without waiting for an entry refresh.
private struct DownloadedTitleView: View {
    let entry: Entry
    @Query private var items: [DownloadItem]
    @AppStorage(ChapterOrder.ascendingKey) private var ascending = false
    @Environment(ReaderRouter.self) private var readerRouter
    @State private var removingID: PersistentIdentifier?

    init(entry: Entry) {
        self.entry = entry
        let id = entry.persistentModelID
        var descriptor = FetchDescriptor<DownloadItem>(
            predicate: #Predicate { $0.chapter?.entry?.persistentModelID == id }
        )
        descriptor.relationshipKeyPathsForPrefetching = [\.chapter]
        _items = Query(descriptor)
    }

    var body: some View {
        let completed = items.filter { $0.state == .completed }
        let visible = ChapterOrder.display(completed.compactMap(\.chapter).filter { !$0.hidden }, ascending: ascending)
        List {
            Section {
                AppNavigationLink { EntryDetailView(entry: entry) } label: {
                    AppLabel("Title details", systemName: "book", size: 17, relativeTo: .body)
                }
            }
            Section {
                ForEach(visible) { chapter in
                    Button {
                        Haptics.shared.impact(.light)
                        readerRouter.open(chapter)
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(chapter.name).font(Typography.body.weight(.semibold))
                                .foregroundStyle(AppTheme.foreground)
                            if let scanlator = chapter.scanlator, !scanlator.isEmpty {
                                Text(scanlator).font(Typography.caption)
                                    .foregroundStyle(AppTheme.mutedForeground)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(AppPlainButtonStyle())
                    .accessibilityHint("Reads the downloaded chapter")
                    .swipeActions(allowsFullSwipe: false) {
                        Button("Remove download", role: .destructive) {
                            removingID = chapter.downloadItem?.persistentModelID
                        }
                    }
                }
                if visible.isEmpty {
                    Text(completed.isEmpty ? "No downloaded chapters remain." : "Your scanlator preferences hide these chapters.")
                        .font(Typography.body)
                        .foregroundStyle(AppTheme.mutedForeground)
                }
            } header: {
                Text("Offline chapters")
            }
        }
        .settingsScreen(entry.displayTitle)
        .appConfirmationDialog("Remove this offline copy?", isPresented: Binding(
            get: { removingID != nil }, set: { if !$0 { removingID = nil } }
        ), titleVisibility: .visible) {
            if let id = removingID, let item = completed.first(where: { $0.persistentModelID == id }) {
                Button("Remove download", role: .destructive) {
                    ChapterDownloadManager.shared.remove(item)
                    removingID = nil
                }
            }
            Button("Cancel", role: .cancel) { removingID = nil }
        } message: {
            Text("The chapter and your reading progress stay in your library.")
        }
    }
}

/// One pending download: a state button on the left that pauses or resumes it,
/// the title and chapter, and a plain-language status line.
private struct DownloadQueueRow: View {
    let item: DownloadItem
    private let downloads = ChapterDownloadManager.shared

    private var isActive: Bool { item.state == .queued || item.state == .downloading }
    private var progress: Double { downloads.progress(of: item) }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                Haptics.shared.selection()
                if isActive { downloads.pause(item) } else { downloads.retry(item) }
            } label: { stateIcon.frame(width: 44, height: 44).contentShape(Rectangle()) }
                .buttonStyle(AppPlainButtonStyle())
                .accessibilityLabel(isActive ? "Pause download" : "Resume download")
            if let entry = item.chapter?.entry {
                AppNavigationLink { EntryDetailView(entry: entry) } label: { details }
            } else {
                details
            }
        }
        .swipeActions(edge: .trailing) {
            Button("Cancel", role: .destructive) { downloads.remove(item) }
        }
        .swipeActions(edge: .leading) {
            AppMenuButton("Run next", systemImage: "arrow.up.to.line") { downloads.moveToTop(item) }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.chapter?.entry?.displayTitle ?? "Removed title")
                .font(Typography.small).foregroundStyle(.secondary).lineLimit(1)
            Text(item.chapter?.name ?? "Removed chapter").font(Typography.body).lineLimit(2)
            Text(status).font(Typography.small).foregroundStyle(item.state == .failed ? AppTheme.warning : .secondary)
                .lineLimit(2)
        }
    }

    private var transferStatus: ChapterDownloadStatus {
        .init(queueState: item.state, progress: item.state == .downloading ? progress : 0)
    }
    private var stateIcon: some View { ChapterTransferGlyph(status: transferStatus) }

    private var status: String {
        switch item.state {
        case .queued: "Waiting"
        case .downloading: transferStatus.measuredFraction.map { "Downloading · \(Int($0 * 100))%" } ?? "Downloading"
        case .paused: "Paused"
        case .failed: item.error ?? "Failed"
        case .completed: "Downloaded"
        }
    }
}

struct LibraryUpdateSettingsView: View {
    @Query(filter: #Predicate<Entry> { $0.inLibrary }) private var entries: [Entry]
    @AppStorage("general.autoUpdateOnLaunch") private var autoUpdateOnLaunch = false
    @AppStorage("updates.backgroundEnabled") private var enabled = false
    @AppStorage("updates.intervalHours") private var hours = 6.0
    @AppStorage("general.updateOnWifiOnly") private var wifiOnly = true
    @AppStorage("updates.notify") private var notify = false
    @AppStorage("updates.autoDownloadNew") private var autoDownload = false
    @AppStorage("updates.skipUnread") private var skipUnread = false
    @AppStorage("updates.skipCompleted") private var skipCompleted = false
    @AppStorage("updates.schedulingError") private var schedulingError = ""
    var body: some View {
        AppForm {
            Section("On launch") {
                Toggle("Update library on launch", isOn: $autoUpdateOnLaunch)
            }
            Section {
                Toggle("Check for new chapters", isOn: $enabled)
                AppStepper("Requested interval: \(Int(hours)) hours", value: $hours, in: 1...72, step: 1)
                Toggle("Wi-Fi only", isOn: $wifiOnly)
                Toggle("Only titles without unread chapters", isOn: $skipUnread)
                Toggle("Skip completed titles", isOn: $skipCompleted)
                Toggle("Download new chapters", isOn: $autoDownload)
                Toggle("Notify about new chapters", isOn: $notify)
            } header: {
                SettingsSectionHeader(
                    title: "Refresh",
                    info: "iOS decides when this runs; Low Power Mode can delay it."
                )
            } footer: {
                if !schedulingError.isEmpty { Text(schedulingError) }
            }
            Section {
                AppNavigationLink {
                    PerTitleUpdatesView(entries: entries)
                } label: {
                    LabeledContent("Per-title updates", value: perTitleSummary)
                }
            }
        }
        .settingsScreen("Library updates")
        .onChange(of: enabled) { _, _ in LibraryMaintenance.schedule() }
        .onChange(of: hours) { _, _ in LibraryMaintenance.schedule() }
        .onChange(of: notify) { _, value in
            if value { Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) } }
        }
    }

    /// "All titles" when nothing is overridden, otherwise how many are not checked every time.
    private var perTitleSummary: String {
        let overridden = entries.lazy.filter { !$0.isLocal && $0.updateStrategy != .always }.count
        return overridden == 0 ? "All titles" : "\(overridden) limited"
    }
}

/// Every library title with its update strategy. Searchable, and filterable by strategy
/// so the handful of titles that are skipped are easy to find again. The library query
/// lives in `LibraryUpdateSettingsView`, which passes its results down.
private struct PerTitleUpdatesView: View {
    let entries: [Entry]
    @Environment(\.modelContext) private var context
    @State private var search = ""
    @State private var scope: UpdateStrategy?

    var body: some View {
        let rows = visibleRows
        List {
            if rows.isEmpty {
                Group {
                    if search.isEmpty && scope == nil {
                        ContentUnavailableView("No titles", systemImage: "books.vertical",
                                               description: Text("Titles you add to your library show up here."))
                    } else {
                        ContentUnavailableView.search(text: search)
                    }
                }
                .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(rows) { entry in
                        PerTitleUpdateRow(entry: entry) { strategy in
                            entry.updateStrategy = strategy
                            try? context.save()
                        }
                    }
                } header: {
                    SettingsSectionHeader(
                        title: "Titles",
                        info: "“Only once” fetches the chapter list once, for finished series. “Never” skips the title in every update, manual or automatic."
                    )
                }
            }
        }
        .settingsScreen("Per-title updates")
        .appSearchable(text: $search, prompt: "Search titles")
        .appToolbar {
            AppToolbarItem(placement: .topBarTrailing) { filterMenu }
        }
    }

    private var filterMenu: some View {
        AppMenu {
            AppPicker("Show", selection: $scope) {
                Text("All titles").tag(UpdateStrategy?.none)
                ForEach(UpdateStrategy.allCases, id: \.self) { Text($0.displayName).tag(UpdateStrategy?.some($0)) }
            }
        } label: {
            AppLabel("Filter", systemName: scope == nil
                  ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill", size: 17, relativeTo: .body)
        }
    }

    private var visibleRows: [Entry] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return entries
            .filter { entry in
                !entry.isLocal
                    && (scope == nil || entry.updateStrategy == scope)
                    && (query.isEmpty || entry.displayTitle.localizedStandardContains(query))
            }
            .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
    }
}

/// Title on the left, wrapping up to two lines; the strategy menu on the right at a fixed
/// width so it never drops to its own line when the title is long.
private struct PerTitleUpdateRow: View {
    let entry: Entry
    let onChange: (UpdateStrategy) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(entry.displayTitle)
                .font(Typography.body)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            AppMenu {
                AppPicker("Update", selection: Binding(get: { entry.updateStrategy }, set: onChange)) {
                    ForEach(UpdateStrategy.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(entry.updateStrategy.displayName)
                    AppIcon(systemName: "chevron.up.chevron.down", size: 15, relativeTo: .subheadline).imageScale(.small)
                }
                .font(Typography.body)
            }
            .fixedSize()
            .accessibilityLabel("Updates for \(entry.displayTitle)")
            .accessibilityValue(entry.updateStrategy.displayName)
        }
    }
}

extension UTType {
    // The separate app imports the original reader's document types. Keep the
    // same identifiers/extensions without competing to own them on the phone.
    static var lnreaderBackup: UTType { UTType(importedAs: "com.lnreader.backup", conformingTo: .data) }
    static var tachibkBackup: UTType { UTType(importedAs: "org.tachiyomi.tachibk", conformingTo: .data) }
}
struct LibraryBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.lnreaderBackup] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
struct TachibkBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.tachibkBackup, .data] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

enum BackupOperationKind: Equatable {
    case export
    case exportTachibk
    case restoreLN
    case restoreMihon

    var title: String {
        switch self {
        case .export: "Backup export"
        case .exportTachibk: "Tachibk export"
        case .restoreLN: "LNReader restore"
        case .restoreMihon: "Mihon import"
        }
    }
}

struct BackupProgress: Equatable {
    let kind: BackupOperationKind
    var total: Int
    var completed = 0
    var inFlight: [String] = []
    var isCancelling = false
    var wasCancelled = false
    let startedAt = Date()
    var finishedAt: Date?
    var error: String?

    var added = 0
    var merged = 0
    var chapters = 0
    var categories = 0
    var localFiles = 0
    var unmatchedSources: [String: Int] = [:]

    var isFinished: Bool { finishedAt != nil || error != nil }
    var fraction: Double { total <= 0 ? 0 : min(1.0, Double(completed) / Double(total)) }

    var headline: String {
        if error != nil { return "Operation failed" }
        if wasCancelled { return "\(kind.title) stopped" }
        if isCancelling { return "Stopping…" }
        if isFinished {
            switch kind {
            case .export, .exportTachibk: return "Backup created"
            case .restoreLN: return "Restore complete"
            case .restoreMihon: return "Import complete"
            }
        }
        switch kind {
        case .export: return "Exporting backup · \(completed) of \(total)"
        case .exportTachibk: return "Exporting .tachibk · \(completed) of \(total)"
        case .restoreLN: return "Restoring backup · \(completed) of \(total)"
        case .restoreMihon: return "Importing backup · \(completed) of \(total)"
        }
    }

    var subtitle: String {
        if let error { return error }
        if isFinished {
            var parts: [String] = []
            switch kind {
            case .export, .exportTachibk:
                parts.append("\(completed) titles")
                if localFiles > 0 { parts.append("\(localFiles) local files") }
            case .restoreLN, .restoreMihon:
                let totalRestored = added + merged
                if totalRestored > 0 {
                    parts.append("\(totalRestored) titles (\(added) new, \(merged) merged)")
                }
                if chapters > 0 { parts.append("\(chapters) chapters") }
                if categories > 0 { parts.append("\(categories) categories") }
                if !unmatchedSources.isEmpty {
                    let missing = unmatchedSources.values.reduce(0, +)
                    parts.append("\(missing) from missing sources")
                }
            }
            return parts.isEmpty ? "Completed" : parts.joined(separator: " · ")
        }
        return inFlight.first.map { "Now: \($0)" } ?? "Processing…"
    }

    var icon: String {
        if error != nil { return "xmark.circle.fill" }
        if wasCancelled { return "stop.circle.fill" }
        if !isFinished { return "arrow.triangle.2.circlepath" }
        return unmatchedSources.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
    }
}

@Observable
@MainActor
final class BackupManager {
    static let shared = BackupManager()

    var progress: BackupProgress?
    private var activeTask: Task<Void, Never>?

    var isRunning: Bool {
        guard let progress else { return false }
        return !progress.isFinished
    }

    func cancel() {
        guard isRunning else { return }
        progress?.isCancelling = true
        activeTask?.cancel()
    }

    func dismiss() {
        if !isRunning {
            progress = nil
        }
    }

    func reportProgress(completed: Int, total: Int, current: String) {
        guard isRunning else { return }
        progress?.total = max(1, total)
        progress?.completed = completed
        progress?.inFlight = [current]
    }

    func export(
        container: ModelContainer,
        includeLocalBooks: Bool,
        encrypted: Bool = true,
        recoveryKey: String = "",
        onExportReady: @escaping (LibraryBackupDocument) -> Void
    ) {
        guard !isRunning else { return }
        let trimmedKey = recoveryKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if encrypted {
            guard !trimmedKey.isEmpty else { return }
        }

        progress = BackupProgress(kind: .export, total: 1)
        activeTask = Task.detached(priority: .userInitiated) {
            do {
                let context = ModelContext(container)
                let entryCount = (try? context.fetchCount(FetchDescriptor<Entry>())) ?? 0
                await MainActor.run {
                    BackupManager.shared.progress?.total = max(1, entryCount)
                }

                let snapshot = try LibraryBackup.snapshot(context: context, includeLocalFiles: includeLocalBooks) { completed, total, current in
                    Task { @MainActor in
                        BackupManager.shared.reportProgress(completed: completed, total: total, current: current)
                    }
                }

                if Task.isCancelled {
                    await MainActor.run {
                        BackupManager.shared.progress?.wasCancelled = true
                        BackupManager.shared.progress?.finishedAt = Date()
                        BackupManager.shared.progress?.inFlight = []
                    }
                    return
                }

                await MainActor.run {
                    BackupManager.shared.progress?.inFlight = [encrypted ? "Encrypting backup…" : "Packaging backup…"]
                }

                let encoded = try JSONEncoder().encode(snapshot)
                let finalData: Data
                if encrypted {
                    finalData = try LibraryBackup.seal(encoded, recoveryKey: trimmedKey)
                } else {
                    finalData = try LibraryBackup.packUnencrypted(encoded)
                }

                if Task.isCancelled {
                    await MainActor.run {
                        BackupManager.shared.progress?.wasCancelled = true
                        BackupManager.shared.progress?.finishedAt = Date()
                        BackupManager.shared.progress?.inFlight = []
                    }
                    return
                }

                await MainActor.run {
                    let mgr = BackupManager.shared
                    if let total = mgr.progress?.total { mgr.progress?.completed = total }
                    mgr.progress?.localFiles = snapshot.localFiles.count
                    mgr.progress?.finishedAt = Date()
                    mgr.progress?.inFlight = []
                    Haptics.shared.notify(.success)
                    let doc = LibraryBackupDocument(data: finalData)
                    onExportReady(doc)
                }
            } catch {
                await MainActor.run {
                    let mgr = BackupManager.shared
                    if Task.isCancelled {
                        mgr.progress?.wasCancelled = true
                    } else {
                        mgr.progress?.error = error.localizedDescription
                        Haptics.shared.notify(.error)
                    }
                    mgr.progress?.finishedAt = Date()
                    mgr.progress?.inFlight = []
                }
            }
        }
    }

    func export(
        container: ModelContainer,
        includeLocalBooks: Bool,
        recoveryKey: String,
        onExportReady: @escaping (LibraryBackupDocument) -> Void
    ) {
        export(container: container, includeLocalBooks: includeLocalBooks, encrypted: true, recoveryKey: recoveryKey, onExportReady: onExportReady)
    }

    func exportTachibk(
        container: ModelContainer,
        onExportReady: @escaping (TachibkBackupDocument) -> Void
    ) {
        guard !isRunning else { return }

        progress = BackupProgress(kind: .exportTachibk, total: 1)
        activeTask = Task.detached(priority: .userInitiated) {
            do {
                let context = ModelContext(container)
                let mangaCount = (try? context.fetch(FetchDescriptor<Entry>()).filter { $0.kind == .manga }.count) ?? 0
                await MainActor.run {
                    BackupManager.shared.progress?.total = max(1, mangaCount)
                }

                let data = try MihonBackup.export(context: context) { completed, total, current in
                    Task { @MainActor in
                        BackupManager.shared.reportProgress(completed: completed, total: total, current: current)
                    }
                }

                if Task.isCancelled {
                    await MainActor.run {
                        BackupManager.shared.progress?.wasCancelled = true
                        BackupManager.shared.progress?.finishedAt = Date()
                        BackupManager.shared.progress?.inFlight = []
                    }
                    return
                }

                await MainActor.run {
                    let mgr = BackupManager.shared
                    if let total = mgr.progress?.total { mgr.progress?.completed = total }
                    mgr.progress?.finishedAt = Date()
                    mgr.progress?.inFlight = []
                    Haptics.shared.notify(.success)
                    let doc = TachibkBackupDocument(data: data)
                    onExportReady(doc)
                }
            } catch {
                await MainActor.run {
                    let mgr = BackupManager.shared
                    if Task.isCancelled {
                        mgr.progress?.wasCancelled = true
                    } else {
                        mgr.progress?.error = error.localizedDescription
                        Haptics.shared.notify(.error)
                    }
                    mgr.progress?.finishedAt = Date()
                    mgr.progress?.inFlight = []
                }
            }
        }
    }

    func restoreLN(
        _ snapshot: LibraryBackup.Snapshot,
        container: ModelContainer
    ) {
        guard !isRunning else { return }
        progress = BackupProgress(kind: .restoreLN, total: max(1, snapshot.entries.count))

        activeTask = Task.detached(priority: .userInitiated) {
            do {
                let summary = try LibraryBackup.restore(snapshot, container: container) { completed, total, current in
                    Task { @MainActor in
                        BackupManager.shared.reportProgress(completed: completed, total: total, current: current)
                    }
                }

                await MainActor.run {
                    let mgr = BackupManager.shared
                    LibraryChapterCounts.shared.invalidate()
                    if Task.isCancelled {
                        mgr.progress?.wasCancelled = true
                    } else {
                        if let total = mgr.progress?.total { mgr.progress?.completed = total }
                        mgr.progress?.added = summary.added
                        mgr.progress?.merged = summary.merged
                        mgr.progress?.chapters = summary.chapters
                        mgr.progress?.categories = summary.categories
                        mgr.progress?.localFiles = summary.localFiles
                        Haptics.shared.notify(.success)
                    }
                    mgr.progress?.finishedAt = Date()
                    mgr.progress?.inFlight = []
                }
            } catch {
                await MainActor.run {
                    let mgr = BackupManager.shared
                    LibraryChapterCounts.shared.invalidate()
                    if Task.isCancelled {
                        mgr.progress?.wasCancelled = true
                    } else {
                        mgr.progress?.error = error.localizedDescription
                        Haptics.shared.notify(.error)
                    }
                    mgr.progress?.finishedAt = Date()
                    mgr.progress?.inFlight = []
                }
            }
        }
    }

    func restoreMihon(
        _ backup: MihonBackup.Backup,
        container: ModelContainer
    ) {
        guard !isRunning else { return }
        progress = BackupProgress(kind: .restoreMihon, total: max(1, backup.manga.count))

        activeTask = Task.detached(priority: .userInitiated) {
            do {
                let summary = try MihonBackup.restore(backup, into: container) { completed, total, current in
                    Task { @MainActor in
                        BackupManager.shared.reportProgress(completed: completed, total: total, current: current)
                    }
                }

                await MainActor.run {
                    let mgr = BackupManager.shared
                    LibraryChapterCounts.shared.invalidate()
                    if Task.isCancelled {
                        mgr.progress?.wasCancelled = true
                    } else {
                        if let total = mgr.progress?.total { mgr.progress?.completed = total }
                        mgr.progress?.added = summary.added
                        mgr.progress?.merged = summary.merged
                        mgr.progress?.chapters = summary.chapters
                        mgr.progress?.categories = summary.categories
                        mgr.progress?.unmatchedSources = summary.unmatchedSources
                        Haptics.shared.notify(.success)
                    }
                    mgr.progress?.finishedAt = Date()
                    mgr.progress?.inFlight = []
                }
            } catch {
                await MainActor.run {
                    let mgr = BackupManager.shared
                    LibraryChapterCounts.shared.invalidate()
                    if Task.isCancelled {
                        mgr.progress?.wasCancelled = true
                    } else {
                        mgr.progress?.error = error.localizedDescription
                        Haptics.shared.notify(.error)
                    }
                    mgr.progress?.finishedAt = Date()
                    mgr.progress?.inFlight = []
                }
            }
        }
    }
}

private struct SnapshotWrapper: Identifiable {
    let id = UUID()
    let snapshot: LibraryBackup.Snapshot
}

private struct MihonWrapper: Identifiable {
    let id = UUID()
    let backup: MihonBackup.Backup
}

struct LNReaderBackupPreviewSheet: View {
    let snapshot: LibraryBackup.Snapshot
    let onConfirm: () -> Void
    @Environment(\.appDismiss) private var dismiss

    var body: some View {
        AppNavigationStack {
            AppForm {
                Section {
                    HStack(spacing: 14) {
                        AppIcon(systemName: "externaldrive.badge.checkmark", size: 28, relativeTo: .body)
                            .font(.system(size: 28))
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Restore LNReader Backup")
                                .font(Typography.headline)
                            Text("Created \(snapshot.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    LabeledContent("Titles", value: "\(snapshot.entries.count)")
                    LabeledContent("Categories", value: "\(snapshot.categories.count)")
                    let totalChapters = snapshot.entries.reduce(0) { $0 + $1.chapters.count }
                    LabeledContent("Chapters", value: "\(totalChapters)")
                    if !snapshot.localFiles.isEmpty {
                        let totalBytes = snapshot.localFiles.values.reduce(0) { $0 + $1.count }
                        LabeledContent("Imported book files", value: "\(snapshot.localFiles.count) (\(ByteCountFormatter.string(fromByteCount: Int64(totalBytes), countStyle: .file)))")
                    }
                    LabeledContent("Reading progress & settings", value: "Included")
                } header: {
                    SettingsSectionHeader(
                        title: "Contents",
                        info: "Existing titles and reading progress will be merged non-destructively. Downloaded chapter files and newer reading history on this device will not be lost."
                    )
                }
            }
            .appNavigationTitle("Restore backup")
            .navigationBarTitleDisplayMode(.inline)
            .appToolbar {
                AppToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                AppToolbarItem(placement: .confirmationAction) {
                    Button("Restore") {
                        dismiss()
                        onConfirm()
                    }
                    .bold()
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    dismiss()
                    onConfirm()
                } label: {
                    Text("Restore Backup")
                        .frame(maxWidth: .infinity)
                }
                .primaryActionStyle()
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
            }
        }
        .appPresentationDetents([.medium, .large])
    }
}

struct MihonBackupPreviewSheet: View {
    let backup: MihonBackup.Backup
    let onConfirm: () -> Void
    @Environment(\.appDismiss) private var dismiss

    var body: some View {
        AppNavigationStack {
            AppForm {
                Section {
                    HStack(spacing: 14) {
                        AppIcon(systemName: "arrow.down.doc.fill", size: 28, relativeTo: .body)
                            .font(.system(size: 28))
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Import Mihon Backup")
                                .font(Typography.headline)
                            Text("From Mihon, Tachiyomi, Yokai, or Tachimanga")
                                .font(Typography.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    LabeledContent("Manga titles", value: "\(backup.manga.count)")
                    LabeledContent("Categories", value: "\(backup.categories.count)")
                    let totalChapters = backup.manga.reduce(0) { $0 + $1.chapters.count }
                    LabeledContent("Chapters", value: "\(totalChapters)")
                    let totalTracks = backup.manga.reduce(0) { $0 + $1.tracks.count }
                    if totalTracks > 0 {
                        LabeledContent("Tracking entries", value: "\(totalTracks)")
                    }
                } header: {
                    SettingsSectionHeader(
                        title: "Contents",
                        info: "Existing library titles and reading progress will be merged non-destructively."
                    )
                }

                let preview = MihonBackup.preview(backup)
                Section("Sources") {
                    if preview.matched > 0 {
                        HStack {
                            AppIcon(systemName: "checkmark.circle.fill", size: 15, relativeTo: .subheadline)
                                .foregroundStyle(Color.green)
                            Text("\(preview.matched) titles from built-in sources")
                                .font(Typography.body)
                        }
                    }
                    if !preview.unmatched.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                AppIcon(systemName: "exclamationmark.triangle.fill", size: 15, relativeTo: .subheadline)
                                    .foregroundStyle(AppTheme.warning)
                                let missingCount = preview.unmatched.values.reduce(0, +)
                                Text("\(missingCount) titles from uninstalled sources")
                                    .font(Typography.body.weight(.medium))
                            }
                            let sourceList = preview.unmatched.sorted { $0.value > $1.value }
                                .map { "\($0.key) (\($0.value))" }
                                .joined(separator: ", ")
                            Text("These titles will be added to your library, but cannot fetch new chapters until their source is available: \(sourceList).")
                                .font(Typography.small)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .appNavigationTitle("Import backup")
            .navigationBarTitleDisplayMode(.inline)
            .appToolbar {
                AppToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                AppToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        dismiss()
                        onConfirm()
                    }
                    .bold()
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    dismiss()
                    onConfirm()
                } label: {
                    Text("Import Backup")
                        .frame(maxWidth: .infinity)
                }
                .primaryActionStyle()
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
            }
        }
        .appPresentationDetents([.medium, .large])
    }
}

struct BackupProgressSheet: View {
    @Bindable var manager: BackupManager
    @Environment(\.appDismiss) private var dismiss

    var body: some View {
        AppNavigationStack {
            AppForm {
                if let progress = manager.progress {
                    Section {
                        if progress.isFinished {
                            HStack(spacing: 12) {
                                AppIcon(systemName: progress.icon, size: 22, relativeTo: .title2)
                                    .font(.title2)
                                    .foregroundStyle(iconColor(progress))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(progress.headline).font(Typography.headline)
                                    Text(progress.subtitle).font(Typography.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        } else {
                            ProgressView(value: progress.fraction) {
                                Text("\(progress.completed) of \(progress.total) titles")
                            }
                        }

                        if progress.added > 0 || progress.merged > 0 {
                            LabeledContent("New titles added", value: "\(progress.added)")
                            LabeledContent("Existing titles merged", value: "\(progress.merged)")
                        }
                        if progress.chapters > 0 {
                            LabeledContent("Chapters restored", value: "\(progress.chapters)")
                        }
                        if progress.categories > 0 {
                            LabeledContent("Categories", value: "\(progress.categories)")
                        }
                        if progress.localFiles > 0 {
                            LabeledContent("Local book files", value: "\(progress.localFiles)")
                        }
                        LabeledContent(progress.isFinished ? "Took" : "Running for") {
                            elapsed(progress)
                        }
                    }

                    if !progress.isFinished, !progress.inFlight.isEmpty {
                        Section("Processing now") {
                            ForEach(progress.inFlight, id: \.self) { Text($0).lineLimit(1) }
                        }
                    }

                    if !progress.unmatchedSources.isEmpty {
                        Section("Uninstalled sources (\(progress.unmatchedSources.values.reduce(0, +)) titles)") {
                            ForEach(progress.unmatchedSources.sorted(by: { $0.value > $1.value }), id: \.key) { name, count in
                                LabeledContent(name, value: "\(count)")
                            }
                        }
                    }

                    if let error = progress.error {
                        Section("Error") {
                            Text(error)
                                .font(Typography.caption)
                                .foregroundStyle(AppTheme.destructive)
                        }
                    }
                }
            }
            .appNavigationTitle("Backup & restore")
            .navigationBarTitleDisplayMode(.inline)
            .appToolbar {
                AppToolbarItem(placement: .topBarLeading) {
                    if manager.isRunning {
                        Button("Stop", role: .destructive) { manager.cancel() }
                            .disabled(manager.progress?.isCancelling == true)
                    } else {
                        Button {
                            manager.dismiss()
                            dismiss()
                        } label: {
                            AppIcon(systemName: "xmark", size: 15, relativeTo: .body)
                        }
                        .accessibilityLabel("Dismiss")
                    }
                }
                AppToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func iconColor(_ progress: BackupProgress) -> Color {
        if progress.error != nil { return AppTheme.destructive }
        if progress.wasCancelled { return AppTheme.warning }
        return progress.unmatchedSources.isEmpty ? Color.green : AppTheme.warning
    }

    @ViewBuilder
    private func elapsed(_ progress: BackupProgress) -> some View {
        if let end = progress.finishedAt {
            Text(Duration.seconds(end.timeIntervalSince(progress.startedAt)),
                 format: .time(pattern: .minuteSecond))
        } else {
            Text(progress.startedAt, style: .timer)
        }
    }
}

private struct SettingsRowButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.55 : 1.0)
            .appPressFeedback(configuration.isPressed)
            .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

struct LibraryBackupView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var backupManager = BackupManager.shared
    @State private var recoveryKey = ""
    @State private var importKey = ""
    @State private var showRecoveryKey = false
    @State private var showImportKey = false
    @State private var copiedKey = false
    @State private var pastedKey = false
    @State private var document: LibraryBackupDocument?
    @State private var tachibkDocument: TachibkBackupDocument?
    @State private var exporting = false
    @State private var exportingTachibk = false
    @State private var importing = false
    @State private var picked: URL?
    @State private var readingFile = false
    @State private var readErrorMessage: String?
    @State private var pendingSnapshot: LibraryBackup.Snapshot?
    @State private var pendingMihon: MihonBackup.Backup?
    @AppStorage("backup.encrypted") private var encryptBackup = true
    @AppStorage("backup.includeLocalBooks") private var includeLocalBooks = false
    @State private var importsMihon = false

    private var isExportDisabled: Bool {
        backupManager.isRunning || readingFile || (encryptBackup && recoveryKey.isEmpty)
    }

    var body: some View {
        AppForm {
            if readingFile {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Reading backup file…")
                            .font(Typography.body)
                    }
                }
            }

            Section {
                Toggle("Encrypt backup", isOn: $encryptBackup.animation(AppMotion.gentle(reduceMotion: reduceMotion)))
                if encryptBackup {
                    HStack {
                        Text("Recovery key")
                            .font(Typography.body)
                        Spacer()
                        if showRecoveryKey {
                            Text(recoveryKey)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(.secondary)
                        } else {
                            Text(recoveryKey.isEmpty ? "Generating…" : "••••••••••••••••")
                                .font(Typography.body)
                                .foregroundStyle(.secondary)
                        }
                        if !recoveryKey.isEmpty {
                            Button {
                                showRecoveryKey.toggle()
                                Haptics.shared.selection()
                            } label: {
                                AppIcon(systemName: showRecoveryKey ? "eye.slash" : "eye", size: 17)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 32, height: 32)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(AppPlainButtonStyle())
                            .accessibilityLabel(showRecoveryKey ? "Hide recovery key" : "Show recovery key")
                        }
                    }

                    Button {
                        copyRecoveryKey()
                    } label: {
                        HStack(spacing: 10) {
                            AppIcon(systemName: copiedKey ? "checkmark.circle.fill" : "doc.on.doc", size: 15, relativeTo: .subheadline)
                                .foregroundStyle(copiedKey ? Color.green : AppTheme.accent)
                            Text(copiedKey ? "Copied recovery key" : "Copy recovery key")
                                .font(Typography.body)
                                .foregroundStyle(recoveryKey.isEmpty ? .secondary : AppTheme.accent)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SettingsRowButtonStyle())
                    .disabled(recoveryKey.isEmpty)
                }

                Toggle("Include imported books (EPUBs)", isOn: $includeLocalBooks)

                Button {
                    export()
                } label: {
                    HStack(spacing: 10) {
                        AppIcon(systemName: "square.and.arrow.up", size: 15, relativeTo: .subheadline)
                            .foregroundStyle(isExportDisabled ? .secondary : AppTheme.accent)
                        Text("Export .lnbk backup")
                            .font(Typography.body)
                            .foregroundStyle(isExportDisabled ? .secondary : AppTheme.accent)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SettingsRowButtonStyle())
                .disabled(isExportDisabled)
            } header: {
                SettingsSectionHeader(
                    title: encryptBackup ? "Encrypted backup" : "Backup (.lnbk)",
                    info: encryptBackup
                        ? "Keep the recovery key apart from the backup; restoring on another device needs it. Imported book files are large, so leaving them out means importing them again after a restore."
                        : "The backup is saved without encryption and does not need a recovery key to restore. Imported book files are large, so leaving them out means importing them again after a restore."
                )
            }

            Section {
                HStack(spacing: 8) {
                    if showImportKey {
                        TextField("Recovery key from backup device", text: $importKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(Typography.body)
                    } else {
                        SecureField("Recovery key from backup device", text: $importKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(Typography.body)
                    }
                    if !importKey.isEmpty {
                        Button {
                            importKey = ""
                            Haptics.shared.selection()
                        } label: {
                            AppIcon(systemName: "xmark.circle.fill", size: 17, relativeTo: .body)
                                .foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(AppPlainButtonStyle())
                        .accessibilityLabel("Clear recovery key")
                    }
                    Button {
                        showImportKey.toggle()
                        Haptics.shared.selection()
                    } label: {
                        AppIcon(systemName: showImportKey ? "eye.slash" : "eye", size: 17)
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AppPlainButtonStyle())
                    .accessibilityLabel(showImportKey ? "Hide recovery key" : "Show recovery key")
                }

                Button {
                    pasteImportKey()
                } label: {
                    HStack(spacing: 10) {
                        AppIcon(systemName: pastedKey ? "checkmark.circle.fill" : "doc.on.clipboard", size: 15, relativeTo: .subheadline)
                            .foregroundStyle(pastedKey ? Color.green : AppTheme.accent)
                        Text(pastedKey ? "Pasted recovery key" : "Paste from clipboard")
                            .font(Typography.body)
                            .foregroundStyle((backupManager.isRunning || readingFile) ? .secondary : AppTheme.accent)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SettingsRowButtonStyle())
                .disabled(backupManager.isRunning || readingFile)

                Button {
                    importsMihon = false
                    importing = true
                } label: {
                    HStack(spacing: 10) {
                        AppIcon(systemName: "square.and.arrow.down", size: 15, relativeTo: .subheadline)
                            .foregroundStyle((backupManager.isRunning || readingFile) ? .secondary : AppTheme.accent)
                        Text("Choose .lnbk backup")
                            .font(Typography.body)
                            .foregroundStyle((backupManager.isRunning || readingFile) ? .secondary : AppTheme.accent)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SettingsRowButtonStyle())
                .disabled(backupManager.isRunning || readingFile)
            } header: {
                SettingsSectionHeader(
                    title: "Restore and merge",
                    info: "Leave blank to use this device’s key. Unencrypted backups do not require a key."
                )
            }

            Section {
                Button {
                    exportTachibk()
                } label: {
                    HStack(spacing: 10) {
                        AppIcon(systemName: "square.and.arrow.up", size: 15, relativeTo: .subheadline)
                            .foregroundStyle((backupManager.isRunning || readingFile) ? .secondary : AppTheme.accent)
                        Text("Export .tachibk backup")
                            .font(Typography.body)
                            .foregroundStyle((backupManager.isRunning || readingFile) ? .secondary : AppTheme.accent)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SettingsRowButtonStyle())
                .disabled(backupManager.isRunning || readingFile)

                Button {
                    importsMihon = true
                    importing = true
                } label: {
                    HStack(spacing: 10) {
                        AppIcon(systemName: "square.and.arrow.down", size: 15, relativeTo: .subheadline)
                            .foregroundStyle((backupManager.isRunning || readingFile) ? .secondary : AppTheme.accent)
                        Text("Choose .tachibk backup")
                            .font(Typography.body)
                            .foregroundStyle((backupManager.isRunning || readingFile) ? .secondary : AppTheme.accent)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(SettingsRowButtonStyle())
                .disabled(backupManager.isRunning || readingFile)
            } header: {
                SettingsSectionHeader(
                    title: "Mihon / Tachiyomi (.tachibk)",
                    info: "Export or import backups compatible with Mihon, Tachiyomi, Yokai or Tachimanga."
                )
            }
        }
        .settingsScreen("Backup & restore")
        .task {
            do {
                recoveryKey = try LibraryBackup.key()
            } catch {
                readErrorMessage = error.localizedDescription
            }
        }
        .fileExporter(
            isPresented: $exporting,
            document: document,
            contentType: .lnreaderBackup,
            defaultFilename: "lnreader_\(Date().formatted(.iso8601.year().month().day())).lnbk"
        ) { result in
            if case .failure(let error) = result {
                readErrorMessage = "Export failed: \(error.localizedDescription)"
            }
        }
        .fileExporter(
            isPresented: $exportingTachibk,
            document: tachibkDocument,
            contentType: .tachibkBackup,
            defaultFilename: "mihon_\(Date().formatted(.iso8601.year().month().day())).tachibk"
        ) { result in
            if case .failure(let error) = result {
                readErrorMessage = "Export failed: \(error.localizedDescription)"
            }
        }
        .appSheet(isPresented: $importing, onDismiss: openPicked) {
            CopyDocumentPicker(types: [.lnreaderBackup, .tachibkBackup, .data]) { urls in
                picked = urls?.first
                importing = false
            }
            .ignoresSafeArea()
        }
        .appSheet(item: Binding(get: {
            pendingSnapshot.map { SnapshotWrapper(snapshot: $0) }
        }, set: {
            pendingSnapshot = $0?.snapshot
        })) { wrapper in
            LNReaderBackupPreviewSheet(snapshot: wrapper.snapshot) {
                let container = context.container
                backupManager.restoreLN(wrapper.snapshot, container: container)
            }
        }
        .appSheet(item: Binding(get: {
            pendingMihon.map { MihonWrapper(backup: $0) }
        }, set: {
            pendingMihon = $0?.backup
        })) { wrapper in
            MihonBackupPreviewSheet(backup: wrapper.backup) {
                let container = context.container
                backupManager.restoreMihon(wrapper.backup, container: container)
            }
        }
        .appAlert("Could Not Open Backup", isPresented: Binding(get: { readErrorMessage != nil }, set: { if !$0 { readErrorMessage = nil } })) {
            Button("OK") { readErrorMessage = nil }
        } message: {
            if let readErrorMessage { Text(readErrorMessage) }
        }
    }

    private func copyRecoveryKey() {
        guard !recoveryKey.isEmpty else { return }
        UIPasteboard.general.string = recoveryKey
        Haptics.shared.notify(.success)
        copiedKey = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            copiedKey = false
        }
    }

    private func pasteImportKey() {
        guard let clipboard = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !clipboard.isEmpty else {
            Haptics.shared.notify(.warning)
            return
        }
        importKey = clipboard
        Haptics.shared.notify(.success)
        pastedKey = true
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            pastedKey = false
        }
    }

    private func export() {
        let container = context.container
        let key = encryptBackup ? recoveryKey : ""
        let includeLocal = includeLocalBooks
        backupManager.export(container: container, includeLocalBooks: includeLocal, encrypted: encryptBackup, recoveryKey: key) { doc in
            document = doc
            exporting = true
        }
    }

    private func exportTachibk() {
        let container = context.container
        backupManager.exportTachibk(container: container) { doc in
            tachibkDocument = doc
            exportingTachibk = true
        }
    }

    private func openPicked() {
        guard let url = picked else { return }
        picked = nil
        Task { await read(url) }
    }

    private func read(_ url: URL) async {
        readingFile = true
        defer { readingFile = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            if importsMihon {
                let decoded = try await Task.detached(priority: .userInitiated) {
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size <= 256 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                    return try MihonBackup.decode(Data(contentsOf: url))
                }.value
                Haptics.shared.notify(.success)
                pendingMihon = decoded
                return
            }
            let key = importKey.isEmpty ? recoveryKey : importKey
            let snapshot = try await Task.detached(priority: .userInitiated) {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= LibraryBackup.limit + 64 else { throw CocoaError(.fileReadTooLarge) }
                return try LibraryBackup.open(Data(contentsOf: url), recoveryKey: key)
            }.value
            Haptics.shared.notify(.success)
            pendingSnapshot = snapshot
        } catch {
            Haptics.shared.notify(.error)
            readErrorMessage = importsMihon
                ? "Could not read that backup. \(error.localizedDescription)"
                : "Could not open backup. Check the recovery key and verify the file is a valid LNReader backup. (\(error.localizedDescription))"
        }
    }
}
