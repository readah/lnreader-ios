// BulkMigrateView.swift - Move every entry of one source to another source.
//
// Started by holding a source in Browse, because the source is the unit of the
// operation: "these books come from a site that is gone, find them elsewhere".
// Nothing changes until the user presses Migrate on the review screen.
//
// Matching and loading go through `MigrationPacer`, so a run of forty entries
// does not become forty bursts: one request at a time per source, spaced out,
// retried with exponential backoff, and a source that stops answering is left
// alone for a while instead of being asked again by every remaining entry.

import SwiftData
import Foundation
import Observation

// MARK: - Model

@Observable
@MainActor
final class BulkMigrationModel {

    struct Row: Identifiable {
        enum State: Equatable {
            /// Not searched yet.
            case waiting
            case searching
            case matched
            /// Searched, nothing close enough to offer.
            case noMatch
            case migrating
            case done(MigrationOutcome)
            case failed(String)
        }

        let entry: Entry
        var candidate: MigrationCandidate?
        var state: State = .waiting
        /// Ticked for migration. Set from the score when a match arrives.
        var include = false
        /// Sources that did not answer for this row, for the detail line.
        var failedSources: [String] = []

        var id: PersistentIdentifier { entry.persistentModelID }
        var isReady: Bool { candidate != nil && state == .matched }
        var isSettled: Bool {
            switch state {
            case .waiting, .searching, .migrating: false
            case .matched, .noMatch, .done, .failed: true
            }
        }
    }

    private(set) var rows: [Row]
    private(set) var isMatching = false
    private(set) var isApplying = false
    /// Rows whose search has finished, for "Searching 12 of 34".
    private(set) var settledCount = 0
    /// Rows the current run has worked through, for "Migrating 3 of 12".
    private(set) var applyDone = 0
    private(set) var applyTotal = 0
    private(set) var didMatch = false

    /// Two entries in flight. Each one asks its sources in order, and the pacer
    /// keeps any single source down to one request at a time.
    private let concurrentEntries = 2

    init(entries: [Entry]) {
        rows = entries.map { Row(entry: $0) }
    }

    // MARK: Counts

    var selectedCount: Int { rows.count { $0.include && $0.isReady } }
    var matchedCount: Int { rows.count { if case .matched = $0.state { true } else { false } } }
    var doneCount: Int { rows.count { if case .done = $0.state { true } else { false } } }
    var failedCount: Int { rows.count { if case .failed = $0.state { true } else { false } } }
    var noMatchCount: Int { rows.count { if case .noMatch = $0.state { true } else { false } } }

    var totalCount: Int { rows.count }
    var searchProgress: Double { totalCount == 0 ? 0 : Double(settledCount) / Double(totalCount) }

    /// Every source that failed to answer anywhere in this run.
    var failedSources: [String] {
        Array(Set(rows.flatMap(\.failedSources))).sorted()
    }

    // MARK: Editing

    func setInclude(_ include: Bool, for id: PersistentIdentifier) {
        guard let index = rows.firstIndex(where: { $0.id == id }), rows[index].isReady else { return }
        rows[index].include = include
    }

    func choose(_ candidate: MigrationCandidate, for id: PersistentIdentifier) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].candidate = candidate
        rows[index].state = .matched
        rows[index].include = true
        rows[index].failedSources = []
    }

    // MARK: Matching

    /// Search every row that has not been searched, `concurrentEntries` at a time.
    func match(sources: [any CatalogSource]) async {
        guard !isMatching, !sources.isEmpty else { return }
        didMatch = true
        isMatching = true
        defer { isMatching = false }

        for index in rows.indices where rows[index].state == .waiting {
            rows[index].state = .searching
        }
        let work = rows.filter { $0.state == .searching }.map {
            ($0.id, MigrationSearch.titles(for: $0.entry), "\($0.entry.sourceKey)::\($0.entry.url)")
        }
        settledCount = rows.count { $0.isSettled }

        await withTaskGroup(of: (PersistentIdentifier, MigrationMatch).self) { group in
            var iterator = work.makeIterator()
            func launch() {
                guard let (id, titles, own) = iterator.next() else { return }
                group.addTask {
                    let match = await MigrationSearch.bestInPriority(
                        titles: titles, sources: sources, excluding: own)
                    return (id, match)
                }
            }
            for _ in 0..<concurrentEntries { launch() }
            for await (id, match) in group {
                if Task.isCancelled { break }
                record(match, for: id)
                launch()
            }
            group.cancelAll()
        }
    }

    /// Put a row back in the queue and search it again, by hand.
    func retry(_ id: PersistentIdentifier, sources: [any CatalogSource]) async {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        guard !rows[index].isReady else { return }
        rows[index].state = .waiting
        rows[index].candidate = nil
        rows[index].include = false
        rows[index].failedSources = []
        await match(sources: sources)
    }

    /// Reset every failed row and run again. Used by "Retry failed".
    func retryFailed(sources: [any CatalogSource]) async {
        for index in rows.indices {
            switch rows[index].state {
            case .noMatch, .failed:
                rows[index].state = .waiting
                rows[index].candidate = nil
                rows[index].include = false
                rows[index].failedSources = []
            default:
                continue
            }
        }
        settledCount = rows.count { $0.isSettled }
        await match(sources: sources)
    }

    private func record(_ match: MigrationMatch, for id: PersistentIdentifier) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].candidate = match.candidate
        rows[index].failedSources = match.failed
        rows[index].state = match.candidate == nil ? .noMatch : .matched
        // A weak match waits for the user to look at it; a strong one is ticked.
        rows[index].include = match.candidate?.isConfident == true
        settledCount = rows.count { $0.isSettled }
    }

    // MARK: Applying

    /// Migrate the ticked rows one at a time, so one failure cannot take the
    /// rest of the run with it.
    func apply(
        options: MigrationOptions,
        sourceManager: SourceManager,
        libraryManager: LibraryManager,
        context: ModelContext,
        prepared: [PersistentIdentifier: (details: SourceEntry, chapters: [SourceChapter])] = [:],
        onMigrated: ((Entry) -> Void)? = nil
    ) async {
        guard !isApplying else { return }
        isApplying = true
        defer { isApplying = false }

        let queue = rows.filter { $0.include && $0.isReady }.map(\.id)
        applyTotal = queue.count
        applyDone = 0
        await MigrationPacer.shared.reset()

        for id in queue {
            if Task.isCancelled { break }
            // One frame between entries: the insert builds the new entry's chapters
            // on the main actor, and without a breath the progress bar would only
            // jump at the end of the run.
            try? await Task.sleep(for: .milliseconds(16))
            guard let index = rows.firstIndex(where: { $0.id == id }),
                  let candidate = rows[index].candidate else { continue }
            rows[index].state = .migrating
            guard let source = sourceManager.source(forKey: candidate.entry.sourceKey) else {
                rows[index].state = .failed(MigrationError.sourceMissing.errorDescription ?? "Source missing")
                applyDone += 1
                continue
            }
            do {
                let loaded: (details: SourceEntry, chapters: [SourceChapter])
                if let cached = prepared[id] { loaded = cached }
                else { loaded = try await MigrationSearch.load(candidate, from: source) }
                let result = EntryMigrator.migrate(
                    rows[index].entry, to: loaded.details, chapters: loaded.chapters,
                    options: options, context: context, libraryManager: libraryManager)
                rows[index].state = .done(result.outcome)
                rows[index].include = false
                onMigrated?(result.entry)
            } catch is CancellationError {
                rows[index].state = .matched
                break
            } catch {
                rows[index].state = .failed(error.localizedDescription)
            }
            applyDone += 1
        }
        // One cue for the run, not one per entry, and none if it was abandoned.
        if !Task.isCancelled && !queue.isEmpty {
            Haptics.shared.notify(failedCount > 0 ? .warning : .success)
        }
    }
}

// MARK: - Apple service adapter for Blood migration routes

struct BrowseMigrationWireRow: Encodable {
    let id: UInt64
    let title: String
    let detail: String
    let status: String
    var ready = false
    var confident = false
    var cover = false
}

struct BrowseMigrationWireData: Encodable {
    let session: UInt64
    var title = ""
    var originID: UInt64 = 0
    var single = false
    var source: UInt64 = 0
    var entries = 0
    var destinations: [BrowseWireSource] = []
    var ordered: [UInt64] = []
    var rows: [BrowseMigrationWireRow] = []
    var matching = false
    var applying = false
    var settled = 0
    var applied = 0
    var applyTotal = 0
    var error = ""
    var choosing: UInt64 = 0
    var choices: [BrowseWireRow] = []
    var searchBusy = false
    var searchError = ""
    var previewBusy = false
    var previewReady = false
    var preview = ""
    var previewError = ""
    var newEntry: UInt64 = 0
}

struct BrowseMigrationWireRequest: Decodable {
    let session: UInt64
    var ordered: [UInt64]
    let chosen: [UInt64]
    let carryProgress: Bool
    let carryCategories: Bool
    let carryTracking: Bool
    let deleteDownloads: Bool
    let query: String

    var options: MigrationOptions {
        MigrationOptions(carryProgress: carryProgress, carryCategories: carryCategories,
            carryTracking: carryTracking, deleteOldDownloads: deleteDownloads)
    }
}

extension BloodBrowseBridge {
    func startMigration(kind: String, id: UInt64) {
        // Never abandon a write that the user already confirmed to start a
        // second migration. Match/preview requests are safe to cancel.
        if migrationModel?.isApplying == true { publishMigration(); return }
        resetMigrationTasks()
        migrationEpoch &+= 1
        migrationOrigin = (kind, id)
        migrationNewEntry = 0
        let entries: [Entry]
        if kind == "browse-migrate-entry" {
            if let entry = host.storedBook(id), entry.inLibrary {
                entries = [entry]
                migrationKey = entry.sourceKey
                migrationKind = entry.kind
            } else {
                entries = []
                migrationKey = ""
            }
        } else if let source = source(id: id) {
            migrationKey = source.key
            migrationKind = source.kind
            entries = libraryEntries().filter { $0.sourceKey == source.key }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        } else {
            entries = []
            migrationKey = ""
        }
        migrationModel = BulkMigrationModel(entries: entries)
        watchMigration(epoch: migrationEpoch)
    }

    func clearMigrationIfIdle() {
        guard migrationModel?.isApplying != true else { return }
        resetMigrationTasks()
        migrationEpoch &+= 1
        migrationOrigin = nil
        migrationModel = nil
    }

    private func resetMigrationTasks() {
        migrationTask?.cancel()
        migrationTask = nil
        migrationSearchTask?.cancel()
        migrationSearchTask = nil
        migrationSearchEpoch &+= 1
        migrationChoiceFor = 0
        migrationChoices = [:]
        migrationChoiceOrder = []
        migrationSearchBusy = false
        migrationSearchError = ""
        migrationLastSearch = nil
        migrationNeedsSearch = false
        clearPreview()
    }

    private func watchMigration(epoch: UInt64) {
        guard migrationEpoch == epoch, migrationModel != nil else { return }
        withObservationTracking { publishMigration() } onChange: { [weak self] in
            Task { @MainActor in self?.watchMigration(epoch: epoch) }
        }
    }

    private var singleMigration: Bool { migrationOrigin?.0 == "browse-migrate-entry" }

    private func validatedOrder(_ ids: [UInt64]) -> [any CatalogSource] {
        var keys = Set<String>()
        return ids.compactMap { id in
            guard let source = source(id: id), source.kind == migrationKind,
                  keys.insert(source.key).inserted else { return nil }
            return source
        }
    }

    private func destinations(for request: BrowseMigrationWireRequest) -> [any CatalogSource] {
        validatedOrder(request.ordered).filter { $0.key != migrationKey }
    }

    func handleMigration(_ command: BloodCommand) {
        guard let model = migrationModel else { return }
        if command.action == "browse.migration.pick" {
            guard !model.isMatching, !model.isApplying,
                  let oldID = UInt64(command.value), oldID == migrationChoiceFor,
                  let candidate = migrationChoices[command.id],
                  let row = model.rows.first(where: { bookID($0.entry) == oldID }) else { return }
            model.choose(candidate, for: row.id)
            migrationChoiceFor = 0
            migrationChoices = [:]
            migrationChoiceOrder = []
            migrationLastSearch = nil
            migrationNeedsSearch = false
            if singleMigration { previewSingle() }
            publishMigration()
            return
        }
        guard let request: BrowseMigrationWireRequest = decode(command.value), request.session == migrationEpoch else { return }
        switch command.action {
        case "browse.migration.order":
            MigrationSources.save(validatedOrder(request.ordered).map(\.key), for: migrationKind)
            if migrationChoiceFor != 0, var last = migrationLastSearch {
                last.ordered = request.ordered
                migrationLastSearch = last
                migrationNeedsSearch = true
            }
        case "browse.migration.search":
            findCandidates(for: command.id, request: request)
        case "browse.migration.preview-retry":
            if singleMigration { previewSingle() }
        case "browse.migration.match", "browse.migration.retry", "browse.migration.retry-all", "browse.migration.apply":
            guard migrationTask == nil, !model.isApplying, !model.isMatching else { return }
            let sources = destinations(for: request)
            let action = command.action
            let rowID = model.rows.first(where: { bookID($0.entry) == command.id })?.id
            let epoch = migrationEpoch

            var prepared: [PersistentIdentifier: (details: SourceEntry, chapters: [SourceChapter])] = [:]
            if action == "browse.migration.apply" {
                let chosen = Set(request.chosen)
                guard !chosen.isEmpty else { return }
                if singleMigration {
                    guard let row = model.rows.first, let candidate = row.candidate,
                          let cached = migrationPrepared, cached.candidateID == candidate.id,
                          chosen.contains(bookID(row.entry)) else { return }
                    prepared[row.id] = (cached.details, cached.chapters)
                }
                for row in model.rows {
                    model.setInclude(chosen.contains(bookID(row.entry)), for: row.id)
                }
                guard model.selectedCount > 0 else { return }
            } else {
                clearPreview()
            }

            migrationTask = Task { [weak self, model] in
                guard let self, migrationEpoch == epoch else { return }
                switch action {
                case "browse.migration.match":
                    await model.match(sources: sources)
                case "browse.migration.retry":
                    if let rowID { await model.retry(rowID, sources: sources) }
                case "browse.migration.retry-all":
                    await model.retryFailed(sources: sources)
                case "browse.migration.apply":
                    await model.apply(options: request.options, sourceManager: host.sourceManager,
                        libraryManager: host.libraryManager, context: host.modelContext, prepared: prepared) { [weak self] new in
                            guard let self, migrationEpoch == epoch, singleMigration else { return }
                            migrationNewEntry = bookID(new)
                        }
                default:
                    break
                }
                guard migrationEpoch == epoch else { return }
                migrationTask = nil
                if action == "browse.migration.apply" {
                    host.refresh()
                } else if singleMigration {
                    previewSingle()
                }
                publishMigration()
            }
        default:
            break
        }
    }

    func resumeMigrationChoiceSearch() {
        guard migrationNeedsSearch, migrationChoiceFor != 0, let request = migrationLastSearch else { return }
        migrationNeedsSearch = false
        findCandidates(for: migrationChoiceFor, request: request)
    }

    private func findCandidates(for id: UInt64, request: BrowseMigrationWireRequest) {
        guard let row = migrationModel?.rows.first(where: { bookID($0.entry) == id }) else { return }
        migrationSearchTask?.cancel()
        migrationSearchEpoch &+= 1
        let epoch = migrationSearchEpoch
        let session = migrationEpoch
        let sources = destinations(for: request)
        let titles = MigrationSearch.titles(for: row.entry)
        let own = "\(row.entry.sourceKey)::\(row.entry.url)"
        let term = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
        migrationChoiceFor = id
        migrationLastSearch = request
        migrationNeedsSearch = false
        migrationChoices = [:]
        migrationChoiceOrder = []
        migrationSearchBusy = true
        migrationSearchError = ""
        publishMigration()
        migrationSearchTask = Task { [weak self] in
            let result = await MigrationSearch.candidates(titles: titles, sources: sources,
                query: term.isEmpty ? nil : term, excluding: own)
            guard let self, !Task.isCancelled, migrationEpoch == session, migrationSearchEpoch == epoch else { return }
            var seen = Set<UInt64>()
            let saved = libraryIdentityMap()
            for hit in result.hits {
                let handle = bookID(hit.entry, saved: saved[hit.entry.id])
                guard seen.insert(handle).inserted else { continue }
                migrationChoices[handle] = hit
                migrationChoiceOrder.append(handle)
            }
            migrationSearchBusy = false
            migrationSearchError = result.failed.isEmpty ? "" : "\(result.failed.joined(separator: ", ")) did not answer."
            publishMigration()
        }
    }

    private func clearPreview() {
        migrationPreviewTask?.cancel()
        migrationPreviewTask = nil
        migrationPrepared = nil
        migrationPreviewBusy = false
        migrationPreviewError = ""
    }

    private func previewSingle() {
        clearPreview()
        guard let row = migrationModel?.rows.first, row.isReady, let candidate = row.candidate,
              let source = host.sourceManager.source(forKey: candidate.entry.sourceKey) else { publishMigration(); return }
        let epoch = migrationEpoch
        migrationPreviewBusy = true
        publishMigration()
        migrationPreviewTask = Task { [weak self] in
            do {
                let loaded = try await MigrationSearch.load(candidate, from: source)
                try Task.checkCancellation()
                guard let self, migrationEpoch == epoch, migrationModel?.rows.first?.candidate?.id == candidate.id else { return }
                migrationPrepared = (candidate.id, loaded.details, loaded.chapters)
                migrationPreviewBusy = false
                publishMigration()
            } catch {
                guard let self, !Task.isCancelled, migrationEpoch == epoch else { return }
                migrationPreviewError = error.localizedDescription
                migrationPreviewBusy = false
                publishMigration()
            }
        }
    }

    func publishMigration() {
        guard let model = migrationModel, let origin = migrationOrigin else { return }
        let ordered = MigrationSources.ordered(for: migrationKind, in: host.sourceManager)
        // Keep saved sources that aren't discoverable so the user can remove
        // or reorder them, just as the prior preference editor did.
        var seen = Set<String>()
        let sourceList = (host.sourceManager.sources(of: migrationKind) + ordered)
            .filter { $0.kind == migrationKind && seen.insert($0.key).inserted }
        let rows = model.rows.map { row -> BrowseMigrationWireRow in
            let detail: String
            let status: String
            switch row.state {
            case .waiting, .searching:
                detail = "Searching…"; status = "searching"
            case .matched, .migrating:
                if let candidate = row.candidate {
                    detail = "\(candidate.entry.title) · \(candidate.sourceName)"
                        + (candidate.isConfident ? "" : " · Review match")
                } else { detail = "No match." }
                status = row.isReady ? "matched" : "migrating"
            case .noMatch:
                detail = row.failedSources.isEmpty ? "No match. Choose another title."
                    : "No match · \(row.failedSources.joined(separator: ", ")) did not answer"
                status = "no-match"
            case .failed(let error):
                detail = error; status = "failed"
            case .done(let outcome):
                detail = outcome.oldWithState == 0 ? "Migrated" : "Migrated · \(outcome.carried) of \(outcome.oldWithState) carried"
                status = "done"
            }
            return BrowseMigrationWireRow(id: bookID(row.entry), title: row.entry.displayTitle, detail: detail,
                status: status, ready: row.isReady, confident: row.candidate?.isConfident == true,
                cover: row.entry.displayThumbnailURL != nil)
        }
        let choices = migrationChoiceOrder.compactMap { id -> BrowseWireRow? in
            guard let hit = migrationChoices[id] else { return nil }
            return BrowseWireRow(id: id, title: hit.entry.title,
                subtitle: "\(hit.sourceName) · \(hit.score >= 1 ? "Exact" : hit.isConfident ? "Close" : "Review match")",
                cover: hit.entry.thumbnailURL != nil)
        }
        var preview = ""
        if let prepared = migrationPrepared, let old = model.rows.first?.entry {
            let carry = MigrationSearch.previewCarry(from: old, into: prepared.chapters, title: prepared.details.title)
            preview = "\(prepared.chapters.count) chapters. "
            if carry.oldWithState == 0 { preview += "Nothing read yet, so only the entry moves." }
            else {
                preview += "\(carry.carried) of \(carry.oldWithState) read or bookmarked chapters carry over."
                if carry.missed > 0 { preview += " \(carry.missed) have no match." }
            }
        }
        let title = singleMigration ? model.rows.first?.entry.displayTitle ?? "Entry unavailable"
            : host.sourceManager.source(forKey: migrationKey)?.name ?? "Source unavailable"
        host.send("browse.migration", BrowseWireData(part: "migration", migration: BrowseMigrationWireData(
            session: migrationEpoch, title: title, originID: origin.1, single: singleMigration,
            source: migrationKey.isEmpty ? 0 : sourceID(migrationKey),
            entries: model.totalCount, destinations: sourceList.map { wireSource($0) },
            ordered: ordered.map { sourceID($0.key) }, rows: rows,
            matching: model.isMatching, applying: model.isApplying, settled: model.settledCount,
            applied: model.applyDone, applyTotal: model.applyTotal,
            error: model.failedSources.isEmpty ? "" : "\(model.failedSources.joined(separator: ", ")) did not answer.",
            choosing: migrationChoiceFor, choices: choices, searchBusy: migrationSearchBusy,
            searchError: migrationSearchError, previewBusy: migrationPreviewBusy,
            previewReady: migrationPrepared != nil, preview: preview, previewError: migrationPreviewError,
            newEntry: migrationNewEntry)))
    }
}
