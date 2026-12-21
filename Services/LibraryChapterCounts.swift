// LibraryChapterCounts.swift - Cached library chapter totals and background counting.

import Foundation
import Observation
import SwiftData

// MARK: - Library chapter counts

/// Cached per-entry chapter totals for the library.
///
/// `Entry.unreadCount` and `Entry.totalChapterCount` resolve the `chapters`
/// relationship, which faults every chapter row for that entry. A grid cell
/// asks for both, three times over, and sorting by unread asks for them for
/// every entry. With a few hundred books that is tens of thousands of row
/// faults per body pass — the single largest cost in library scrolling and
/// sorting.
///
/// This counts with `fetchCount` (a SQL `COUNT`, not a materialised array),
/// caches the answer per entry, and lets cells read it synchronously. Nothing
/// is stored on the model, so the count cannot drift from the chapters
/// themselves — it is only ever a cached read of them.
///
/// Requests are **coalesced into one pass**: a grid asking for thirty cells in
/// one frame becomes one `ModelContext` and one round of queries, not thirty
/// contexts and 120 queries. A pass runs off the main actor, so the caller
/// only ever pays for the await.
///
/// Invalidation is per entry. A chapter read, a download finishing or a sync
/// dropping chapters marks the entries it touched; only a global change
/// (scanlator visibility, migration, a restore) drops everything.
@Observable
@MainActor
final class LibraryChapterCounts {

    static let shared = LibraryChapterCounts()

    struct Counts: Equatable, Sendable, Codable {
        var total = 0
        var unread = 0
        /// Chapters whose download finished and is on disk. Filled only when
        /// `loaded` has `.downloads`.
        var downloaded = 0
        /// Unread chapters the last refresh added and Updates has not been
        /// cleared of. Filled only when `loaded` has `.newCount`.
        var new = 0
        /// Newest `dateUpload` and `dateFetch`. Filled only when `loaded`
        /// has `.dates`.
        var latestUpload: Date?
        var latestFetch: Date?
        /// Which optional fields were computed. Each is another query per
        /// entry, so a caller asks only for what it shows or sorts by.
        var loaded: Extras = []
    }

    struct Extras: OptionSet, Sendable, Codable {
        let rawValue: Int
        /// Chapters with a finished download. A badge or filter asks for it.
        static let downloads = Extras(rawValue: 1)
        static let newCount = Extras(rawValue: 2)
        static let dates = Extras(rawValue: 4)
    }

    /// How long a count is trusted without being invalidated. Invalidation is
    /// explicit now, so this is only a backstop for a write nobody reported;
    /// long enough that scrolling back over a cell never re-queries.
    private let ttl: TimeInterval = 30

    private struct Cached {
        var counts: Counts
        var at: Date
    }

    private var cache: [PersistentIdentifier: Cached] = [:]
    /// Every extra each entry has been asked for, so a cell asking for nothing
    /// extra reuses the answer a sort already computed, and one asking for more
    /// does not throw away what is there.
    private var wanted: [PersistentIdentifier: Extras] = [:]
    /// Entries the running (or next) pass has to count.
    private var pending: Set<PersistentIdentifier> = []
    private var pass: Task<Void, Never>?
    /// Bumped by every invalidation, so a pass that started before a write
    /// cannot store a stale answer.
    private var generation = 0

    /// Bumped by every invalidation. Views that hold a count (a cell's badge,
    /// the library's sort) watch it and ask again.
    private(set) var revision = 0

    private init() {
        // Hiding or showing a scanlator changes every count at once.
        NotificationCenter.default.addObserver(
            forName: ChapterVisibility.didChange, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.invalidate() } }
        seedFromDisk()
    }

    // MARK: - Persistence

    /// The counts of the last session, so the first frame after launch can
    /// sort by unread instead of waiting for the whole pass. A hint, not a
    /// source of truth: every entry is re-counted and replaced.
    private struct DiskEntry: Codable {
        var id: PersistentIdentifier
        var counts: Counts
        var at: Date
    }

    private struct DiskFile: Codable {
        var version: Int
        var entries: [DiskEntry]
    }

    nonisolated private static let diskVersion = 1
    private static var diskURL: URL {
        ModelContainerFactory.storeURL
            .deletingLastPathComponent()
            .appending(path: "chapter-counts.json")
    }

    private var loadTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    /// Counts read from disk, waiting to be matched to the live identifiers a
    /// view asks for. Not stored in `cache` directly: a decoded identifier is
    /// `==` to the live one but does not hash the same, so it cannot be a
    /// dictionary key. Keyed by the identifier's encoded form instead, which
    /// is a plain string and matches in O(1).
    private var pendingSeed: [String: DiskEntry] = [:]

    nonisolated private static func seedKey(_ id: PersistentIdentifier) -> String? {
        guard let data = try? JSONEncoder().encode(id) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Read the previous session's counts off the main actor. `counts(for:)`
    /// waits for this, so a cached answer is available in the same launch
    /// rather than one pass later.
    private func seedFromDisk() {
        let url = Self.diskURL
        // A global invalidation that lands while the file is read wins: its
        // counts describe changes the file cannot know about.
        let start = generation
        loadTask = Task { [weak self] in
            let seed: [String: DiskEntry]? = await Task.detached(priority: .utility) {
                guard let data = try? Data(contentsOf: url),
                      let file = try? JSONDecoder().decode(DiskFile.self, from: data),
                      file.version == Self.diskVersion
                else { return nil }
                var out: [String: DiskEntry] = [:]
                out.reserveCapacity(file.entries.count)
                for entry in file.entries {
                    if let key = Self.seedKey(entry.id) { out[key] = entry }
                }
                return out
            }.value
            // `invalidate()` clears `pendingSeed`, so a seed that arrives
            // after one must not be installed.
            guard let self, start == self.generation, let seed else { return }
            self.pendingSeed = seed
        }
    }

    /// Move last session's counts into `cache` under the live identifiers.
    private func takeSeed(for ids: [PersistentIdentifier]) {
        guard !pendingSeed.isEmpty else { return }
        for id in ids {
            guard let key = Self.seedKey(id),
                  let entry = pendingSeed.removeValue(forKey: key) else { continue }
            cache[id] = Cached(counts: entry.counts, at: entry.at)
        }
    }

    /// Write the cache once the pass settles. Debounced: a burst of
    /// invalidations would otherwise rewrite the file per entry. Losing the
    /// file costs one count pass, never correctness.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            // A copy-on-write snapshot; the map and encode happen off main.
            let snapshot = self.cache
            let url = Self.diskURL
            await Task.detached(priority: .utility) {
                let file = DiskFile(
                    version: Self.diskVersion,
                    entries: snapshot.map {
                        DiskEntry(id: $0.key, counts: $0.value.counts, at: $0.value.at)
                    })
                guard let data = try? JSONEncoder().encode(file) else { return }
                try? data.write(to: url, options: .atomic)
            }.value
        }
    }

    /// Synchronous read for body code. `nil` means "not known yet".
    func cached(_ id: PersistentIdentifier) -> Counts? {
        guard let entry = cache[id],
              Date.now.timeIntervalSince(entry.at) < ttl
        else { return nil }
        return entry.counts
    }

    /// Drop every count. For a change that is not about one entry: scanlator
    /// visibility, a migration, a backup restore.
    func invalidate() {
        generation &+= 1
        cache.removeAll()
        wanted.removeAll()
        pendingSeed.removeAll()
        revision &+= 1
    }

    /// Drop the counts of the entries a write touched.
    func invalidate(_ ids: [PersistentIdentifier]) {
        guard !ids.isEmpty else { return }
        generation &+= 1
        for id in ids { cache[id] = nil }
        revision &+= 1
    }

    /// Drop the counts of the entries a write touched, from any actor.
    ///
    /// Saves happen on background contexts; the cache lives on the main actor,
    /// so this is the one hop those paths need. A write that replaced the whole
    /// library posts `ChapterVisibility.didChange` instead.
    nonisolated static func notify(_ ids: [PersistentIdentifier]) {
        guard !ids.isEmpty else { return }
        Task { @MainActor in shared.invalidate(ids) }
    }

    // MARK: - Reading

    func counts(for entry: Entry, container: ModelContainer, extras: Extras = []) async -> Counts {
        let id = entry.persistentModelID
        let all = await counts(for: [id], container: container, extras: extras)
        return all[id] ?? Counts()
    }

    /// Counts for a set of entries, in one pass.
    ///
    /// Entries already known are answered from the cache without waiting.
    /// Everything else joins the same pass, so a caller asking for the whole
    /// library and thirty cells asking for themselves cost one round of
    /// queries between them.
    ///
    /// A count from a previous session (or older than the TTL) is answered
    /// immediately while the pass re-counts it, so a launch does not block on
    /// the whole library. Only a count nothing has ever seen is awaited.
    /// `fresh` opts a caller that acts on the answer out of the hint.
    func counts(
        for ids: [PersistentIdentifier],
        container: ModelContainer,
        extras: Extras = [],
        fresh: Bool = false
    ) async -> [PersistentIdentifier: Counts] {
        // A caller that opts out of the hint has no use for the seed.
        if !fresh, let loadTask { await loadTask.value }
        takeSeed(for: ids)
        var out: [PersistentIdentifier: Counts] = [:]
        out.reserveCapacity(ids.count)
        var needed: [PersistentIdentifier] = []
        var answeredStale = false

        for id in ids {
            wanted[id, default: []].formUnion(extras)
            if let counts = cached(id), counts.loaded.isSuperset(of: extras) {
                out[id] = counts
            } else if !fresh, let counts = cache[id]?.counts, counts.loaded.isSuperset(of: extras) {
                out[id] = counts
                answeredStale = true
                needed.append(id)
            } else {
                needed.append(id)
            }
        }

        guard !needed.isEmpty else { return out }
        if answeredStale {
            // Displayable now; tell watchers to ask again once the pass lands.
            pending.formUnion(needed)
            startPassIfNeeded(container)
            let running = pass
            Task { @MainActor in
                await running?.value
                revision &+= 1
            }
            return out
        }

        // A pass that is already running picks up `pending` when it loops, so
        // the first await normally answers everything. A second one is only
        // needed when a write landed mid-pass and the result was dropped.
        var attempt = 0
        while !needed.isEmpty, attempt < 4 {
            attempt += 1
            pending.formUnion(needed)
            startPassIfNeeded(container)
            await pass?.value
            for id in needed {
                if let counts = cached(id), counts.loaded.isSuperset(of: extras) { out[id] = counts }
            }
            needed = needed.filter { out[$0] == nil }
        }
        return out
    }

    // MARK: - The pass

    private func startPassIfNeeded(_ container: ModelContainer) {
        guard pass == nil, !pending.isEmpty else { return }
        pass = Task { @MainActor in
            // One run-loop turn, so every request made while a frame builds
            // joins the same pass instead of starting its own.
            await Task.yield()
            while !pending.isEmpty {
                let ids = pending
                pending = []
                let start = generation
                let results = await ChapterCountEngine.count(
                    ids: Array(ids), extras: wanted, container: container)
                // A write landed while this ran: what it computed may already
                // be wrong, and storing it would pin the stale answer for the
                // whole TTL. Drop it; the caller re-asks against a new pass.
                guard start == generation else { continue }
                var changed = false
                for (id, counts) in results {
                    if cache[id]?.counts != counts { changed = true }
                    cache[id] = Cached(counts: counts, at: .now)
                }
                if changed { scheduleSave() }
            }
            pass = nil
        }
    }
}

/// The counting itself, off the main actor.
///
/// A context per entry was the old shape: a 300-book library meant 300 of them,
/// each re-opening the store for four `COUNT`s. This uses at most
/// `maxWorkers` contexts for the whole pass — enough to overlap the queries, few
/// enough that the store is not fighting itself — and one context for the
/// usual case of a handful of entries.
///
/// Hidden chapters do not exist (AGENTS.md), so every predicate below skips them.
private enum ChapterCountEngine {

    /// Contexts a pass may use. The same ceiling the library update uses for
    /// its fetches, for the same reason: the device has cores to spare but not
    /// hundreds.
    private static let maxWorkers = 4

    @concurrent
    static func count(
        ids: [PersistentIdentifier],
        extras: [PersistentIdentifier: LibraryChapterCounts.Extras],
        container: ModelContainer
    ) async -> [PersistentIdentifier: LibraryChapterCounts.Counts] {
        let workers = min(maxWorkers, ids.count)
        guard !ids.isEmpty else { return [:] }
        guard workers > 1 else {
            return countChunk(ids, extras: extras, container: container)
        }

        // Round-robin, so one chunk is not all of the slow half.
        var chunks = [[PersistentIdentifier]](repeating: [], count: workers)
        for (index, id) in ids.enumerated() {
            chunks[index % workers].append(id)
        }

        return await withTaskGroup(of: [PersistentIdentifier: LibraryChapterCounts.Counts].self) { group in
            for chunk in chunks {
                group.addTask { countChunk(chunk, extras: extras, container: container) }
            }
            var out: [PersistentIdentifier: LibraryChapterCounts.Counts] = [:]
            out.reserveCapacity(ids.count)
            for await part in group { out.merge(part) { _, new in new } }
            return out
        }
    }

    /// Counts for a slice of the pass, on its own context.
    ///
    /// Not `@concurrent` on purpose: its only callers are already off the main
    /// actor (the pass, and the group's child tasks), so a plain function keeps
    /// running where it was called instead of hopping again.
    private static func countChunk(
        _ ids: [PersistentIdentifier],
        extras: [PersistentIdentifier: LibraryChapterCounts.Extras],
        container: ModelContainer
    ) -> [PersistentIdentifier: LibraryChapterCounts.Counts] {
        let context = ModelContext(container)
        let completedState = DownloadState.completed
        var out: [PersistentIdentifier: LibraryChapterCounts.Counts] = [:]
        out.reserveCapacity(ids.count)

        for id in ids {
            // Match on the entry's identity: comparing url + sourceKey joined
            // Entry per chapter and was ~4x slower (300 books: 10.8 s vs 2.5 s).
            let entryID = id
            let want = extras[id] ?? []
            var counts = LibraryChapterCounts.Counts()

            do {
                counts.total = try context.fetchCount(FetchDescriptor<Chapter>(predicate: #Predicate<Chapter> {
                    $0.entry?.persistentModelID == entryID && !$0.hidden
                }))
                counts.unread = try context.fetchCount(FetchDescriptor<Chapter>(predicate: #Predicate<Chapter> {
                    $0.entry?.persistentModelID == entryID && !$0.hidden && !$0.read
                }))

                if want.contains(.downloads) {
                    counts.downloaded = try context.fetchCount(FetchDescriptor<Chapter>(predicate: #Predicate<Chapter> {
                        $0.entry?.persistentModelID == entryID && !$0.hidden
                            && $0.downloadItem?.state == completedState
                    }))
                    counts.loaded.insert(.downloads)
                }
                if want.contains(.newCount) {
                    counts.new = try context.fetchCount(FetchDescriptor<Chapter>(predicate: #Predicate<Chapter> {
                        $0.entry?.persistentModelID == entryID
                            && !$0.hidden && !$0.read && $0.dateFetch != nil
                    }))
                    counts.loaded.insert(.newCount)
                }
                if want.contains(.dates) {
                    var upload = FetchDescriptor<Chapter>(
                        predicate: #Predicate<Chapter> {
                            $0.entry?.persistentModelID == entryID && !$0.hidden && $0.dateUpload != nil
                        },
                        sortBy: [SortDescriptor(\Chapter.dateUpload, order: .reverse)]
                    )
                    upload.fetchLimit = 1
                    var fetch = FetchDescriptor<Chapter>(
                        predicate: #Predicate<Chapter> {
                            $0.entry?.persistentModelID == entryID && !$0.hidden && $0.dateFetch != nil
                        },
                        sortBy: [SortDescriptor(\Chapter.dateFetch, order: .reverse)]
                    )
                    fetch.fetchLimit = 1
                    counts.latestUpload = try context.fetch(upload).first?.dateUpload
                    counts.latestFetch = try context.fetch(fetch).first?.dateFetch
                    counts.loaded.insert(.dates)
                }
            } catch {
                counts = LibraryChapterCounts.Counts()
            }
            out[id] = counts
        }
        return out
    }
}
