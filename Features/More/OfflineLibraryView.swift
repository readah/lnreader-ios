// Native backup documents, security preview and backup engine. Ordinary offline/download/update routes live in Blood.
import Observation
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications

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
