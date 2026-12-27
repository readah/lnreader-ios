// The current library refresh and its failed entries.
import Foundation
import SwiftData

struct LibraryUpdateProgress: Equatable, Identifiable {
    /// A sheet owns an immutable receipt. If the next refresh completes while
    /// it is open, its rows and identity must not silently switch underneath it.
    struct Receipt: Equatable, Identifiable {
        let id: UUID
        let failures: [Failure]
    }
    let id = UUID()
    let storeID: ObjectIdentifier
    private(set) var noticeDismissed = false

    struct PendingSave: Sendable {
        let id: PersistentIdentifier
        let title: String
        let source: String
        let newChapterCount: Int
    }

    /// One writer, one commit boundary. Count additions only after a successful save.
    struct SavedBatches {
        private(set) var newChapterCount = 0
        private(set) var failures: [Failure] = []

        mutating func commit(_ staged: [PendingSave], save: () throws -> Void, rollback: () -> Void) {
            guard !staged.isEmpty else { return }
            do {
                try save()
                newChapterCount += staged.reduce(0) { $0 + $1.newChapterCount }
            } catch {
                rollback()
                failures.append(contentsOf: staged.map {
                    Failure(id: $0.id, title: $0.title, source: $0.source, message: error.localizedDescription)
                })
            }
        }
    }

    struct Failure: Equatable, Identifiable, Sendable {
        let id: PersistentIdentifier
        let title: String
        let source: String
        let message: String
    }

    var total: Int
    var automatic: Bool
    var completed = 0
    var newChapters = 0
    var failures: [Failure] = []
    /// Titles being fetched right now.
    var inFlight: [String] = []
    /// Library titles skipped because their source is not installed.
    var notInstalled = 0
    var isCancelling = false
    var wasCancelled = false
    var note: String?
    var errorMessage: String?
    var finishedAt: Date?

    init(total: Int, automatic: Bool, storeID: ObjectIdentifier) {
        self.total = total
        self.automatic = automatic
        self.storeID = storeID
    }

    mutating func dismissNotice(id: UUID) {
        guard id == self.id else { return }
        noticeDismissed = true
    }

    var receipt: Receipt? {
        guard isFinished, !failures.isEmpty else { return nil }
        return Receipt(id: id, failures: failures)
    }

    var hasProblems: Bool { errorMessage != nil || !failures.isEmpty }

    var headline: String {
        if isFinished && errorMessage != nil { return "Library update failed" }
        if note != nil { return "Library update skipped" }
        if !isFinished { return isCancelling ? "Stopping library update…" : "Updating library…" }
        if wasCancelled { return "Library update stopped" }
        if !failures.isEmpty { return failures.count >= total ? "Library update failed" : "Library update finished with issues" }
        return total == 0 ? "Nothing to update" : "Library updated"
    }

    var detail: String {
        if let errorMessage { return errorMessage }
        if let note { return note }
        if !isFinished {
            guard total > 0 else { return "Preparing…" }
            let count = "\(completed) of \(total) titles"
            return inFlight.first.map { count + " · " + $0 } ?? count
        }
        let noAdditions = hasProblems || wasCancelled || notInstalled > 0 ? "No chapters added" : "No new chapters"
        var parts = [newChapters == 0 ? noAdditions : "\(newChapters) new " + (newChapters == 1 ? "chapter" : "chapters")]
        if wasCancelled { parts.append("\(completed) of \(total) checked") }
        if !failures.isEmpty { parts.append("\(failures.count) failed") }
        if notInstalled > 0 { parts.append("\(notInstalled) skipped (missing source)") }
        return parts.joined(separator: " · ")
    }

    var isFinished: Bool { finishedAt != nil }
    var fraction: Double { total == 0 ? 1 : Double(completed) / Double(total) }
}
