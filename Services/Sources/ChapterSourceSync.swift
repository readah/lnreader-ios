// ChapterSourceSync.swift - Merges a freshly fetched chapter list into an entry.
//
// One implementation for both kinds: the merge only looks at URLs, names and
// numbers, so a manga with 1,200 chapters and a novel with 30 take the same
// path.

import Foundation
import SwiftData

/// What a merge changed, for logging and for deciding whether to save.
struct ChapterSyncResult: Equatable {
    var added = 0
    var updated = 0
    var removed = 0
    /// Of the added chapters, the ones that count as new: not hidden and not a
    /// duplicate of a chapter already read. What Updates and the banner show.
    var newChapterCount = 0

    var isNoOp: Bool { added == 0 && updated == 0 && removed == 0 }
}

/// A newest-window observation does not certify unseen parts of the directory.
enum LatestChapterObservation: Equatable, Sendable {
    case unchanged
    case appended(Int)
    case partial
    case needsReconciliation
}

enum ChapterSourceSync {
    // Paged writes may come from a reader, a detail screen, or a background
    // refresh running in separate contexts. Serialize their *transactions* and
    // read from a fresh context inside the lock, never a stale actor-held model.
    private static let directoryWriteLock = NSLock()

    static func withDirectoryWrite<T>(_ operation: () throws -> T) rethrows -> T {
        try directoryWriteLock.withLock(operation)
    }

    /// Common metadata + chapter edits for a bulk pass and a manual single-book refresh.
    static func apply(details: SourceEntry, chapters: [SourceChapter], into entry: Entry,
                      context: ModelContext, isPagedDirectory: Bool = false) -> ChapterSyncResult {
        // A partial add has never established its baseline. Completing that first
        // directory must not announce thousands of historical chapters as new.
        let announceNew = !isPagedDirectory || entry.lastUpdate != nil
        applyMetadata(details, into: entry)
        entry.lastUpdate = .now
        if isPagedDirectory {
            // A validated directory is already in absolute oldest-first order.
            // Normalizing by chapter numbers here can reverse volumes or specials.
            return mergeOrdered(chapters, startingAt: 0, into: entry, context: context,
                                removeMissing: true, announceNew: announceNew)
        }
        return merge(chapters, into: entry, context: context)
    }

    private static func applyMetadata(_ details: SourceEntry, into entry: Entry) {
        if !details.title.isEmpty { entry.title = details.title }
        if let thumbnail = details.thumbnailURL { entry.thumbnailURL = thumbnail }
        if let summary = details.description, !summary.isEmpty { entry.summary = summary }
        if let author = details.author { entry.author = author }
        if let artist = details.artist { entry.artist = artist }
        if !details.genres.isEmpty { entry.genres = details.genres }
        entry.status = details.status
    }

    /// Save one detail-screen refresh immediately.
    /// Fetch by identity so a deleted book never becomes a fault.
    static func saveOne(id: PersistentIdentifier, details: SourceEntry, chapters: [SourceChapter],
                        context: ModelContext, isPagedDirectory: Bool = false) throws -> ChapterSyncResult {
        if isPagedDirectory {
            return try withDirectoryWrite {
                let fresh = ModelContext(context.container)
                fresh.autosaveEnabled = false
                return try saveOneInContext(id: id, details: details, chapters: chapters,
                                            context: fresh, isPagedDirectory: true)
            }
        }
        return try saveOneInContext(id: id, details: details, chapters: chapters,
                                    context: context, isPagedDirectory: false)
    }

    private static func saveOneInContext(id: PersistentIdentifier, details: SourceEntry, chapters: [SourceChapter],
                                         context: ModelContext, isPagedDirectory: Bool) throws -> ChapterSyncResult {
        var request = FetchDescriptor<Entry>(predicate: #Predicate { $0.persistentModelID == id })
        request.fetchLimit = 1
        guard let entry = try context.fetch(request).first else {
            throw NSError(domain: "LNReader.LibraryUpdate", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "This book is no longer in the library."])
        }
        if isPagedDirectory {
            guard details.kind == entry.kind, details.sourceKey == entry.sourceKey, details.url == entry.url else {
                throw SourceError.parseFailed("Chapter directory belongs to a different title")
            }
            try validateComplete(chapters)
        }
        let result = apply(details: details, chapters: chapters, into: entry, context: context,
                           isPagedDirectory: isPagedDirectory)
        do { try context.save() }
        catch { context.rollback(); throw error }
        return result
    }

    /// Persist only the known rows of a directory. Never change lastUpdate,
    /// never delete unseen rows, never stamp old chapters as new.
    static func savePage(id: PersistentIdentifier, details: SourceEntry? = nil,
                         page: SourceChapterPage, context: ModelContext) throws -> ChapterSyncResult {
        try withDirectoryWrite {
            let fresh = ModelContext(context.container)
            fresh.autosaveEnabled = false
            return try savePageInContext(id: id, details: details, page: page, context: fresh)
        }
    }

    private static func savePageInContext(id: PersistentIdentifier, details: SourceEntry?,
                                          page: SourceChapterPage, context: ModelContext) throws -> ChapterSyncResult {
        var request = FetchDescriptor<Entry>(predicate: #Predicate { $0.persistentModelID == id })
        request.fetchLimit = 1
        guard let entry = try context.fetch(request).first else {
            throw NSError(domain: "LNReader.LibraryUpdate", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "This book is no longer in the library."])
        }
        do {
            let result = try applyPage(details: details, page: page, into: entry, context: context)
            try context.save()
            return result
        } catch {
            context.rollback()
            throw error
        }
    }

    /// A normal refresh can check the latest chapters without reading the
    /// entire directory. Use the same fresh-context transaction as full sync.
    static func observeLatest(id: PersistentIdentifier, details: SourceEntry, pages: [SourceChapterPage],
                              expectedLastUpdate: Date?, context: ModelContext) throws -> LatestChapterObservation {
        try withDirectoryWrite {
            let fresh = ModelContext(context.container)
            fresh.autosaveEnabled = false
            var request = FetchDescriptor<Entry>(predicate: #Predicate { $0.persistentModelID == id })
            request.fetchLimit = 1
            guard let entry = try fresh.fetch(request).first else {
                throw NSError(domain: "LNReader.LibraryUpdate", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "This book is no longer in the library."])
            }
            // A full refresh or restore may have committed while the newest
            // request was in flight. Never let that older response undo it.
            guard entry.lastUpdate == expectedLastUpdate else { return .needsReconciliation }
            do {
                let result = try applyLatest(details: details, pages: pages, into: entry, context: fresh)
                if result != .needsReconciliation { try fresh.save() }
                return result
            } catch {
                fresh.rollback()
                throw error
            }
        }
    }

    /// Validate the entire observation before changing even one row. For a
    /// completed directory the window must overlap the old tail and cover all
    /// new positions; no deletion or assumption about the unseen middle.
    private static func applyLatest(details: SourceEntry, pages: [SourceChapterPage],
                                    into entry: Entry, context: ModelContext) throws -> LatestChapterObservation {
        guard details.kind == entry.kind, details.sourceKey == entry.sourceKey, details.url == entry.url else {
            throw SourceError.parseFailed("Chapter directory belongs to a different title")
        }
        let windows = pages.sorted { $0.offset < $1.offset }
        guard (1...2).contains(windows.count), let first = windows.first, let last = windows.last,
              last.end == last.total, (try? validate(windows)) != nil,
              windows.count == 1 || first.end == last.offset else { return .needsReconciliation }
        let observed = windows.flatMap(\.chapters)
        guard observed.count == last.total - first.offset else { return .needsReconciliation }

        var storedByURL: [String: Int] = [:]
        var storedByPosition: [Int: String] = [:]
        for chapter in entry.chapters {
            guard !chapter.url.isEmpty, (0..<last.total).contains(chapter.sourceOrder),
                  storedByURL.updateValue(chapter.sourceOrder, forKey: chapter.url) == nil,
                  storedByPosition.updateValue(chapter.url, forKey: chapter.sourceOrder) == nil else {
                return .needsReconciliation
            }
        }
        // Matches are by stable URL, never by chapter number (scanlations
        // often share a number), and every observed occupied slot agrees.
        for (index, chapter) in observed.enumerated() {
            let position = first.offset + index
            guard storedByURL[chapter.url, default: position] == position,
                  storedByPosition[position, default: chapter.url] == chapter.url else {
                return .needsReconciliation
            }
        }

        let hadCompleteDirectory = entry.lastUpdate != nil
        if hadCompleteDirectory {
            let storedCount = storedByURL.count
            // Reject gaps, retained orphan positions, shrinkage, or an
            // entirely unanchored newest window. Empty→empty is a valid check.
            guard storedCount <= last.total,
                  (0..<storedCount).allSatisfy({ storedByPosition[$0] != nil }),
                  first.offset < storedCount || (storedCount == 0 && last.total == 0) else {
                return .needsReconciliation
            }
        }

        applyMetadata(details, into: entry)
        // Update only observed rows, append new ones and preserve existing read
        // flags even in the presence of newly discovered scanlator twins.
        let result = mergeOrdered(observed, startingAt: first.offset, into: entry, context: context,
                                  removeMissing: false, announceNew: hadCompleteDirectory,
                                  preserveExistingReadState: true)
        // lastUpdate deliberately remains the last authoritative full check.
        if !hadCompleteDirectory { return .partial }
        return result.added == 0 ? .unchanged : .appended(result.added)
    }

    /// The directory supplies absolute positions. Changing the user's sort,
    /// reading from another page or re-opening a page cannot renumber a row.
    static func applyPage(details: SourceEntry? = nil, page: SourceChapterPage,
                          into entry: Entry, context: ModelContext) throws -> ChapterSyncResult {
        if let details {
            guard details.kind == entry.kind, details.sourceKey == entry.sourceKey, details.url == entry.url else {
                throw SourceError.parseFailed("Chapter page belongs to a different title")
            }
        }

        let incomingPositions = Dictionary(uniqueKeysWithValues: page.chapters.enumerated().map {
            ($0.element.url, page.offset + $0.offset)
        })
        let changed = SourceError.parseFailed("The chapter directory changed. Refresh the complete list to continue.")
        // Never rewrite an authoritative baseline with an older or newer window.
        // If a window is an exact match, its fetch has nothing new to persist.
        if entry.lastUpdate != nil {
            if let details, metadataDiffers(details, from: entry) { throw changed }
            let storedByURL = Dictionary(entry.chapters.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
            for (index, incoming) in page.chapters.enumerated() {
                guard let stored = storedByURL[incoming.url],
                      stored.sourceOrder == page.offset + index,
                      stored.name == incoming.name, stored.scanlator == incoming.scanlator,
                      stored.dateUpload == incoming.dateUpload,
                      incoming.chapterNumber <= -1 || stored.chapterNumber == incoming.chapterNumber else { throw changed }
            }
            // A retained cached row can occupy an old position; don't pretend two
            // URLs are one verified position in this completed directory.
            for stored in entry.chapters where page.contains(stored.sourceOrder) {
                guard incomingPositions[stored.url] == stored.sourceOrder else { throw changed }
            }
            return ChapterSyncResult()
        }

        // A provider can move chapters between revisions. A page can relocate
        // the same URLs together, but must not introduce a duplicate position
        // with a different cached row outside the page. Keep user data and ask
        // for an authoritative refresh instead of guessing which row vanished.
        for stored in entry.chapters where page.contains(stored.sourceOrder) {
            guard incomingPositions[stored.url] != nil else { throw changed }
        }
        if let details { applyMetadata(details, into: entry) }
        return mergeOrdered(page.chapters, startingAt: page.offset, into: entry, context: context,
                            removeMissing: false, announceNew: false)
    }

    private static func metadataDiffers(_ details: SourceEntry, from entry: Entry) -> Bool {
        (!details.title.isEmpty && details.title != entry.title)
            || (details.thumbnailURL != nil && details.thumbnailURL != entry.thumbnailURL)
            || (details.description.map { !$0.isEmpty && $0 != entry.summary } ?? false)
            || (details.author != nil && details.author != entry.author)
            || (details.artist != nil && details.artist != entry.artist)
            || (!details.genres.isEmpty && details.genres != entry.genres)
            || details.status != entry.status
    }

    /// A full paged snapshot must not silently collapse repeated or missing
    /// identities. Its source is responsible for traversing the entire index.
    static func validateComplete(_ chapters: [SourceChapter]) throws {
        guard chapters.allSatisfy({ !$0.url.isEmpty }),
              Set(chapters.map(\.url)).count == chapters.count else {
            throw SourceError.parseFailed("Invalid complete chapter directory")
        }
    }

    /// Validate before any write; pages can have gaps between them, but cannot
    /// put two different URLs at one position or one URL at two positions.
    static func validate(_ pages: [SourceChapterPage]) throws {
        guard let first = pages.first else { return }
        var urls: [String: Int] = [:]
        var positions: [Int: String] = [:]
        for page in pages {
            guard page.total == first.total, page.revision == first.revision else {
                throw SourceError.parseFailed("Chapter directory changed between pages")
            }
            for (index, chapter) in page.chapters.enumerated() {
                let position = page.offset + index
                guard urls[chapter.url, default: position] == position,
                      positions[position, default: chapter.url] == chapter.url else {
                    throw SourceError.parseFailed("Chapter directory changed between pages")
                }
                urls[chapter.url] = position
                positions[position] = chapter.url
            }
        }
    }

    /// Merge `incoming` into `entry.chapters`.
    ///
    /// Rules:
    /// - Chapters match by URL. The incoming list's order, normalised to
    ///   oldest-first (`ChapterOrder.normalized`), becomes `sourceOrder`.
    /// - A chapter the source no longer lists is deleted **only** when the user
    ///   has no stake in it: unread, unbookmarked and without history. Deleting
    ///   those would throw away reading progress for a chapter the site merely
    ///   renamed or hid, and a re-added chapter would come back unread.
    /// - New chapters are stamped with `dateFetch`, which is what Updates reads.
    ///
    /// - Returns: counts of added, updated and removed chapters.
    @discardableResult
    static func merge(
        _ incoming: [SourceChapter],
        into entry: Entry,
        context: ModelContext,
        removeMissing: Bool = true
    ) -> ChapterSyncResult {
        // One boundary for a one-shot source's list.
        mergeOrdered(ChapterOrder.normalized(incoming), startingAt: 0, into: entry, context: context,
                     removeMissing: removeMissing, announceNew: true)
    }

    private static func mergeOrdered(
        _ ordered: [SourceChapter], startingAt offset: Int, into entry: Entry,
        context: ModelContext, removeMissing: Bool, announceNew: Bool,
        preserveExistingReadState: Bool = false
    ) -> ChapterSyncResult {
        var result = ChapterSyncResult()

        // Dedupe the incoming list: sources occasionally repeat a chapter URL,
        // and the first occurrence is the one the source itself lists first.
        var seen = Set<String>()
        var addedChapters: [Chapter] = []
        var unique: [SourceChapter] = []
        unique.reserveCapacity(ordered.count)
        for chapter in ordered where !chapter.url.isEmpty {
            if seen.insert(chapter.url).inserted {
                unique.append(chapter)
            }
        }

        var existingByURL: [String: Chapter] = [:]
        existingByURL.reserveCapacity(entry.chapters.count)
        for chapter in entry.chapters {
            existingByURL[chapter.url] = chapter
        }

        for (index, sourceChapter) in unique.enumerated() {
            if let existing = existingByURL[sourceChapter.url] {
                if update(existing, from: sourceChapter, order: offset + index, entryTitle: entry.title) {
                    result.updated += 1
                }
            } else {
                let chapter = Chapter(
                    url: sourceChapter.url,
                    name: sourceChapter.name,
                    chapterNumber: resolvedNumber(for: sourceChapter, entryTitle: entry.title),
                    sourceOrder: offset + index
                )
                chapter.scanlator = sourceChapter.scanlator
                chapter.dateUpload = sourceChapter.dateUpload
                // Only a completed refresh with a baseline announces newly seen rows.
                chapter.dateFetch = announceNew ? .now : nil
                chapter.entry = entry
                context.insert(chapter)
                addedChapters.append(chapter)
                result.added += 1
            }
        }

        if removeMissing {
            let incomingURLs = Set(unique.map(\.url))
            for chapter in entry.chapters where !incomingURLs.contains(chapter.url) {
                guard canDiscard(chapter) else { continue }
                context.delete(chapter)
                result.removed += 1
            }
        }

        // Decide what exists (hidden scanlators, merged duplicates), then what
        // is new: a new upload of a chapter the user already read, from another
        // scanlator, is not.
        if !result.isNoOp { ChapterVisibility.reconcile(entry) }
        if result.added > 0 {
            ChapterTwins.reconcile(entry, only: preserveExistingReadState ? addedChapters : nil)
            if announceNew { result.newChapterCount = addedChapters.count { !$0.hidden && !$0.read } }
        }

        return result
    }

    /// A missing chapter is only safe to drop when nothing depends on it.
    static func canDiscard(_ chapter: Chapter) -> Bool {
        !chapter.read && !chapter.bookmark && chapter.history == nil && chapter.downloadItem == nil
            && chapter.progress == 0 && chapter.lastPageRead == 0 && chapter.pagesLeft == 0
            && chapter.paragraphIndex == nil && chapter.memo == "{}"
    }

    // MARK: - Per-chapter update

    /// - Returns: whether anything actually changed.
    @discardableResult
    private static func update(
        _ chapter: Chapter,
        from source: SourceChapter,
        order: Int,
        entryTitle: String
    ) -> Bool {
        var changed = false

        if chapter.name != source.name {
            chapter.name = source.name
            changed = true
        }
        if chapter.scanlator != source.scanlator {
            chapter.scanlator = source.scanlator
            changed = true
        }
        if chapter.dateUpload != source.dateUpload {
            chapter.dateUpload = source.dateUpload
            changed = true
        }
        if chapter.sourceOrder != order {
            chapter.sourceOrder = order
            changed = true
        }

        // Keep a number the source gave us; fill in or repair a missing one.
        if source.chapterNumber > -1, chapter.chapterNumber != source.chapterNumber {
            chapter.chapterNumber = source.chapterNumber
            changed = true
        } else if chapter.chapterNumber <= -1 {
            let parsed = ChapterRecognition.parseChapterNumber(
                source.name, mangaTitle: entryTitle
            )
            if parsed > -1 {
                chapter.chapterNumber = parsed
                changed = true
            }
        }

        return changed
    }

    private static func resolvedNumber(for chapter: SourceChapter, entryTitle: String) -> Double {
        if chapter.chapterNumber > -1 { return chapter.chapterNumber }
        return ChapterRecognition.parseChapterNumber(chapter.name, mangaTitle: entryTitle)
    }
}

// MARK: - Same chapter, other scanlator

/// Chapters that are the same number from a different scanlator.
///
/// Read state is per row, so reading chapter 5 from one scanlator left the
/// other's chapter 5 unread, and the library badge counted both. Rather than
/// make every count apply the per-entry scanlator rules, a read is copied to
/// the twins, so `!read` stays the only thing anything has to ask.
///
/// Only entries with more than one scanlator are touched: a novel that reuses
/// a number across volumes has a single (or no) scanlator and is left alone.
enum ChapterTwins {

    /// Copy `read` from `chapter` to its twins. Returns the ones that changed.
    @discardableResult
    static func fanOut(from chapter: Chapter, read: Bool, entryHasTwins: Bool? = nil) -> [Chapter] {
        guard chapter.chapterNumber > 0, let entry = chapter.entry,
              entryHasTwins ?? hasSeveralScanlators(entry.chapters) else { return [] }
        var changed: [Chapter] = []
        for other in entry.chapters
        where other.chapterNumber == chapter.chapterNumber
            && other.url != chapter.url
            && other.read != read {
            other.read = read
            // A copy of a chapter the user has read is not an update.
            if read { other.dateFetch = nil }
            other.progress = read ? 100 : 0
            other.paragraphIndex = read ? 0 : nil
            if !read {
                other.lastPageRead = 0
                other.pagesLeft = 0
            }
            changed.append(other)
        }
        return changed
    }

    /// Make every twin of a read chapter read. For fetched chapters and for
    /// entries read before this existed. Returns how many it changed.
    @discardableResult
    static func reconcile(_ entry: Entry, only candidates: [Chapter]? = nil) -> Int {
        let chapters = entry.chapters
        guard hasSeveralScanlators(chapters) else { return 0 }
        let readNumbers = Set(chapters.lazy.filter { $0.read && $0.chapterNumber > 0 }.map(\.chapterNumber))
        guard !readNumbers.isEmpty else { return 0 }
        var count = 0
        for chapter in candidates ?? chapters where !chapter.read && readNumbers.contains(chapter.chapterNumber) {
            chapter.read = true
            chapter.dateFetch = nil
            chapter.progress = 100
            chapter.paragraphIndex = 0
            count += 1
        }
        return count
    }

    /// Whether `fanOut` can do anything for this entry. A bulk action asks once and
    /// passes the answer in, instead of every chapter rescanning the whole list.
    static func hasTwins(_ entry: Entry) -> Bool { hasSeveralScanlators(entry.chapters) }

    private static func hasSeveralScanlators(_ chapters: [Chapter]) -> Bool {
        var first: String?
        for chapter in chapters {
            guard let name = chapter.scanlator, !name.isEmpty else { continue }
            if let first { if first != name { return true } } else { first = name }
        }
        return false
    }
}
