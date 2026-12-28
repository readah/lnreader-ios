// V2ChapterSyncChecks.swift - Chapter number parsing and list merging.
//
// The parsing cases mirror Yokai's `ChapterRecognitionTest` (Apache-2.0) so the
// port can be diffed against the reference behaviour. The merge cases drive a
// real in-memory store.

import Foundation
import SwiftData

@main
@MainActor
struct V2ChapterSyncChecks {

    static func main() throws {
        checkChapterRecognition()
        try checkMerge()
        try checkNewestFirstSourceIsNormalized()
        try checkRefreshNoticeIdentity()
        try checkSavedRefreshBatch()
        try checkSingleEntryRefresh()
        try checkPartialDirectorySaves()
        try checkPagedScanlatorsAndStalePages()
        try checkLatestDirectoryObservation()
        try checkPartialLatestDirectoryObservation()
        try checkHiddenReceipt()
        try checkMissingChapterGuard()
        try checkReaddedChapterKeepsState()
        try checkTwinReads()
        try checkVisibility()
        print("PASS: chapter recognition (Yokai cases) and source sync "
            + "(add/update/remove, delete guard, re-add keeps read state, same chapter from another scanlator, hidden and merged chapters, no \"new\" for a copy of a read one)")
    }

    // MARK: - Chapter numbers

    private static func checkChapterRecognition() {
        let cases: [(title: String, name: String, expected: Double)] = [
            // "Ch." prefix, with and without a space after the period.
            ("Mokushiroku Alice", "Mokushiroku Alice Vol.1 Ch.4: Misrepresentation", 4),
            ("Mokushiroku Alice", "Mokushiroku Alice Vol. 1 Ch. 4: Misrepresentation", 4),
            ("Mokushiroku Alice", "Mokushiroku Alice Vol.1 Ch.4.1: Misrepresentation", 4.1),
            ("Mokushiroku Alice", "Mokushiroku Alice Vol.1 Ch.4.a: Misrepresentation", 4.1),
            ("Mokushiroku Alice", "Mokushiroku Alice Vol.1 Ch.4.b: Misrepresentation", 4.2),
            ("Mokushiroku Alice", "Mokushiroku Alice Vol.1 Ch.4.extra: Misrepresentation", 4.99),

            // Plain numbers in the title.
            ("Bleach", "Bleach 567 Down With Snowwhite", 567),
            ("Bleach", "Bleach 567.1 Down With Snowwhite", 567.1),
            ("Bleach", "Bleach 567.b Down With Snowwhite", 567.2),
            ("Bleach", "Bleach 567.extra Down With Snowwhite", 567.99),

            // Title itself contains the number being parsed.
            ("Solanin", "Solanin 028 Vol. 2", 28),
            ("Solanin", "Solanin 028.1 Vol. 2", 28.1),
            ("Onepunch-Man", "Onepunch-Man Punch Ver002 028", 28),
            ("Onepunch-Man", "Onepunch-Man Punch Ver002 028.extra", 28.99),
            ("Onepunch-Man", "Onepunch-Man Punch Ver002 086 : Creeping Darkness [3]", 86),
            ("Ayame 14", "Ayame 14 1 - The summer of 14", 1),
            ("Ayame 14", "Vol.1 Ch.1: March 25 (First Day Cohabiting)", 1),

            // Version / volume / season noise.
            ("random", "Vol.1 Ch.5v.2: Alones", 5),
            ("random", "Vol.001 Ch.003: Kaguya Doesn't Know Much", 3),
            ("Ansatsu Kyoushitsu", "Ansatsu Kyoushitsu 011v002: Assembly Time", 11),
            ("D.I.C.E", "D.I.C.E[Season 001] Ep. 007", 7),
            ("The Gamer", "S3 - Chapter 20", 20),
            ("Tokyo ESP", "Tokyo ESP 027: Part 002: Chapter 001", 27),
            ("One-punch Man", "Mag Version 195.5", 195.5),

            // Punctuation and trailing text.
            ("random", "Fairy Tail 404: 00:00", 404),
            ("random", "Asu No Yoichi 19a", 19.1),
            ("Fairy Tail", "Fairy Tail 404.extravol002", 404.99),
            ("Fairy Tail", "Fairy Tail 404 extravol002", 404.99),
            ("Fairy Tail", "Fairy Tail 404.omakevol002", 404.98),
            ("Fairy Tail", "Fairy Tail 404.specialvol002", 404.97),
            ("One Piece", "One Piece 300,a", 300.1),
            ("One Piece", "One Piece Ch,123,extra", 123.99),
            ("One Piece", "One Piece the sunny, goes swimming 024,005", 24.005),
            ("Solo Leveling", "ch 122-a", 122.1),
            ("Solo Leveling", "Solo Leveling Ch.123-extra", 123.99),
            ("Solo Leveling", "Solo Leveling, 024-005", 24.005),
            ("Solo Leveling", "Ch.191-200 Read Online", 191.2),
            ("One Outs", "One Outs 001", 1),
            ("The Sister of the Woods with a Thousand Young", "The 1st Night", 1),
            ("The Sister of the Woods with a Thousand Young", "The 4th Night", 4),

            // Nothing to find.
            ("random", "Foo", -1),
        ]

        for testCase in cases {
            let parsed = ChapterRecognition.parseChapterNumber(
                testCase.name, mangaTitle: testCase.title
            )
            precondition(
                abs(parsed - testCase.expected) < 0.0001,
                "\(testCase.name) → \(parsed), expected \(testCase.expected)"
            )
        }

        // A number the source already gave us wins over parsing.
        precondition(
            ChapterRecognition.parseChapterNumber("Ch.4", mangaTitle: "", knownNumber: 9) == 9
        )
        // `-2` is the "source says it is special" sentinel and is preserved.
        precondition(
            ChapterRecognition.parseChapterNumber("Ch.4", mangaTitle: "", knownNumber: -2) == -2
        )
    }

    // MARK: - Merge

    private static func makeContainer() throws -> ModelContainer {
        let schema = Schema(versionedSchema: SchemaV4.self)
        return try ModelContainer(
            for: schema,
            migrationPlan: LNReaderSchemaMigrationPlan.self,
            configurations: ModelConfiguration(
                "V2ChapterSyncChecks", schema: schema, isStoredInMemoryOnly: true
            )
        )
    }

    private static func sourceChapter(
        _ url: String,
        _ name: String,
        number: Double = -1
    ) -> SourceChapter {
        SourceChapter(url: url, name: name, chapterNumber: number)
    }

    private static func checkMerge() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let entry = Entry(kind: .manga, sourceKey: "mihon:1", url: "/manga/x", title: "X")
        context.insert(entry)

        // Initial add.
        let initial = ChapterSourceSync.merge(
            [
                sourceChapter("1", "Chapter 1", number: 1),
                sourceChapter("2", "Chapter 2", number: 2),
                sourceChapter("3", "Chapter 3", number: 3),
            ],
            into: entry,
            context: context
        )
        precondition(initial.added == 3, "fresh merge adds every chapter")
        precondition(initial.newChapterCount == 3)
        precondition(initial.updated == 0 && initial.removed == 0)
        try context.save()
        precondition(entry.chapters.count == 3)

        // Rename one, add one, drop one.
        let second = ChapterSourceSync.merge(
            [
                sourceChapter("1", "Chapter 1", number: 1),
                sourceChapter("2", "Chapter 2 (fixed)", number: 2),
                sourceChapter("4", "Chapter 4", number: 4),
            ],
            into: entry,
            context: context
        )
        precondition(second.added == 1, "chapter 4 is new")
        precondition(second.newChapterCount == 1,
                     "The new chapter count must omit old chapters, renamed rows and earlier additions")
        precondition(second.updated == 1, "chapter 2 was renamed")
        precondition(second.removed == 1, "chapter 3 was dropped and is unread")
        try context.save()

        precondition(entry.chapters.count == 3)
        precondition(entry.chapters.contains { $0.url == "2" && $0.name == "Chapter 2 (fixed)" })

        // A merge that changes nothing must report nothing.
        let third = ChapterSourceSync.merge(
            [
                sourceChapter("1", "Chapter 1", number: 1),
                sourceChapter("2", "Chapter 2 (fixed)", number: 2),
                sourceChapter("4", "Chapter 4", number: 4),
            ],
            into: entry,
            context: context
        )
        precondition(third.newChapterCount == 0)
        precondition(third.isNoOp, "identical lists are a no-op, got \(third)")

        // Duplicate URLs in one payload collapse to one chapter.
        let fourth = ChapterSourceSync.merge(
            [
                sourceChapter("1", "Chapter 1", number: 1),
                sourceChapter("1", "Chapter 1", number: 1),
                sourceChapter("2", "Chapter 2 (fixed)", number: 2),
                sourceChapter("4", "Chapter 4", number: 4),
            ],
            into: entry,
            context: context
        )
        precondition(fourth.added == 0 && fourth.newChapterCount == 0)
        precondition(entry.chapters.count == 3)

        // A chapter the source reports without a number gets one parsed.
        let fifth = ChapterSourceSync.merge(
            [
                sourceChapter("1", "Chapter 1", number: 1),
                sourceChapter("2", "Chapter 2 (fixed)", number: 2),
                sourceChapter("4", "Chapter 4", number: 4),
                sourceChapter("5", "Chapter 12: The Long Night"),
            ],
            into: entry,
            context: context
        )
        precondition(fifth.added == 1)
        let parsed = entry.chapters.first { $0.url == "5" }
        precondition(parsed?.chapterNumber == 12, "number parsed from the title")
    }

    private static func checkRefreshNoticeIdentity() throws {
        let store = try makeContainer(), storeID = ObjectIdentifier(store)
        let context = ModelContext(store)
        let entry = Entry(kind: .novel, sourceKey: "test", url: "/n", title: "Sample")
        context.insert(entry)
        try context.save()
        var first = LibraryUpdateProgress(total: 2, automatic: false, storeID: storeID)
        first.dismissNotice(id: first.id)
        precondition(first.noticeDismissed && !first.isFinished && !first.isCancelling && !first.wasCancelled)
        first.completed = 2
        first.newChapters = 1
        precondition(first.receipt == nil, "A running job never offers a partial receipt")
        first.failures = [.init(id: entry.persistentModelID, title: "First", source: "Example", message: "Timeout")]
        precondition(first.receipt == nil)
        first.finishedAt = .now
        let snapshot = try unwrap(first.receipt)
        precondition(first.noticeDismissed && first.newChapters == 1 && snapshot.failures[0].message == "Timeout")
        var next = LibraryUpdateProgress(total: 2, automatic: false, storeID: storeID)
        next.dismissNotice(id: first.id)
        precondition(!next.noticeDismissed && next.receipt == nil && next.id != first.id)
        next.completed = 2; next.finishedAt = .now
        precondition(next.receipt == nil && next.detail == "No new chapters")
        next.newChapters = 1
        precondition(next.receipt == nil)
        next.failures = [.init(id: entry.persistentModelID, title: "Second book", source: "Example", message: "Offline")]
        precondition(next.newChapters == first.newChapters && next.receipt?.id != snapshot.id)
        precondition(snapshot.failures[0].message == "Timeout" && next.headline.contains("issues"))
        next.wasCancelled = true
        precondition(next.headline.contains("stopped") && next.receipt?.failures.first?.id == entry.persistentModelID)
        print("PASS: refresh notice dismissal is isolated from the job; equal-count runs have distinct immutable failure reports")
    }

    private static func checkSingleEntryRefresh() throws {
        let store = try makeContainer(), writer = ModelContext(store)
        let seed = Entry(kind: .novel, sourceKey: "fixture", url: "/one", title: "Original")
        writer.insert(seed)
        try writer.save()
        let id = seed.persistentModelID
        let details = SourceEntry(sourceKey: "fixture", kind: .novel, url: "/one", title: "Updated")
        let update = try ChapterSourceSync.saveOne(id: id, details: details,
            chapters: [sourceChapter("chapter-one", "Chapter 1")], context: ModelContext(store))
        precondition(update.added == 1 && update.newChapterCount == 1, "Detail refresh counts the new chapter")
        let observer = ModelContext(store)
        let persisted = try unwrap(try observer.fetch(FetchDescriptor<Entry>()).first)
        precondition(persisted.title == "Updated" && persisted.chapters.map(\.url) == ["chapter-one"])
        observer.delete(persisted)
        try observer.save()
        do {
            _ = try ChapterSourceSync.saveOne(id: id, details: details, chapters: [], context: ModelContext(store))
            preconditionFailure("A deleted book cannot report a successful refresh")
        } catch {
            precondition((error as NSError).domain == "LNReader.LibraryUpdate")
        }
        print("PASS: manual detail refresh saves immediately and reports removed books")
    }

    private static func checkPartialDirectorySaves() throws {
        let store = try makeContainer()
        let writer = ModelContext(store)
        let entry = Entry(kind: .novel, sourceKey: "builtin:novgo", url: "/partial.html", title: "Sparse")
        writer.insert(entry)
        try writer.save()
        let id = entry.persistentModelID
        let details = SourceEntry(sourceKey: entry.sourceKey, kind: entry.kind, url: entry.url, title: "Updated")
        let chapters = [
            sourceChapter("one", "Volume 1 Chapter 8", number: 8),
            sourceChapter("two", "Volume 1 Chapter 7", number: 7),
            sourceChapter("three", "Volume 2 Chapter 3", number: 3),
            sourceChapter("four", "Volume 2 Chapter 2", number: 2),
            sourceChapter("five", "Volume 2 Chapter 1", number: 1),
        ]
        // The source explicitly says this is oldest-first despite its numbering.
        let tail = try SourceChapterPage(offset: 3, total: 5, chapters: Array(chapters.suffix(2)), revision: "a")
        let head = try SourceChapterPage(offset: 0, total: 5, chapters: Array(chapters.prefix(2)), revision: "a")
        let first = try ChapterSourceSync.savePage(id: id, details: details, page: tail, context: ModelContext(store))
        precondition(first.added == 2 && first.newChapterCount == 0)
        let observer = ModelContext(store)
        let saved = try unwrap(try observer.fetch(FetchDescriptor<Entry>()).first)
        precondition(saved.title == "Updated" && saved.lastUpdate == nil)
        precondition(ChapterOrder.oldestFirst(saved.chapters).map(\.sourceOrder) == [3, 4])
        precondition(ChapterOrder.oldestFirst(saved.chapters).map(\.url) == ["four", "five"])
        precondition(saved.chapters.allSatisfy { $0.dateFetch == nil })
        let progressed = try unwrap(saved.chapters.first { $0.url == "four" })
        progressed.progress = 27
        progressed.paragraphIndex = 9
        let downloaded = try unwrap(saved.chapters.first { $0.url == "five" })
        let item = DownloadItem(chapter: downloaded, order: 1)
        observer.insert(item)
        downloaded.downloadItem = item
        try observer.save()

        _ = try ChapterSourceSync.savePage(id: id, page: head, context: ModelContext(store))
        let duplicate = try ChapterSourceSync.savePage(id: id, page: tail, context: ModelContext(store))
        precondition(duplicate.isNoOp && duplicate.newChapterCount == 0)
        let readContext = ModelContext(store)
        let sparse = try unwrap(try readContext.fetch(FetchDescriptor<Entry>()).first)
        let byURL = Dictionary(uniqueKeysWithValues: sparse.chapters.map { ($0.url, $0) })
        precondition(sparse.lastUpdate == nil && sparse.chapters.count == 4)
        precondition(ChapterOrder.oldestFirst(sparse.chapters).map(\.sourceOrder) == [0, 1, 3, 4])
        precondition(byURL["four"]?.progress == 27 && byURL["four"]?.paragraphIndex == 9)
        precondition(byURL["five"]?.downloadItem != nil)

        // A conflicting absolute position or directory revision is rejected before save.
        let conflict = try SourceChapterPage(offset: 3, total: 5, chapters: [chapters[0]], revision: "a")
        do {
            try ChapterSourceSync.validate([head, tail, conflict])
            preconditionFailure("conflicting chapter directory positions")
        } catch SourceError.parseFailed {}
        let newRevision = try SourceChapterPage(offset: 0, total: 5, chapters: [chapters[0]], revision: "b")
        do {
            try ChapterSourceSync.validate([tail, newRevision])
            preconditionFailure("mixed directory revisions")
        } catch SourceError.parseFailed {}

        do {
            _ = try ChapterSourceSync.saveOne(id: id, details: details, chapters: [chapters[0], chapters[0]],
                                              context: ModelContext(store), isPagedDirectory: true)
            preconditionFailure("An invalid full snapshot cannot mark the directory complete")
        } catch SourceError.parseFailed {}
        let completed = try ChapterSourceSync.saveOne(id: id, details: details, chapters: chapters,
                                                         context: ModelContext(store), isPagedDirectory: true)
        precondition(completed.added == 1 && completed.newChapterCount == 0)
        let completedContext = ModelContext(store)
        let full = try unwrap(try completedContext.fetch(FetchDescriptor<Entry>()).first)
        let baseline = try unwrap(full.lastUpdate)
        precondition(ChapterOrder.oldestFirst(full.chapters).map(\.url) == chapters.map(\.url))
        precondition(full.chapters.allSatisfy { $0.dateFetch == nil })
        let later = try SourceChapterPage(offset: 0, total: 5, chapters: [chapters[0]], revision: "a")
        _ = try ChapterSourceSync.savePage(id: id, page: later, context: ModelContext(store))
        let nextContext = ModelContext(store)
        let afterPage = try unwrap(try nextContext.fetch(FetchDescriptor<Entry>()).first)
        precondition(afterPage.lastUpdate == baseline && afterPage.chapters.count == 5)

        // A later complete refresh can announce truly new rows and remove only
        // disposable missing rows. Queued downloads and progress are user state.
        let next = [chapters[0], chapters[1], chapters[2], sourceChapter("six", "Chapter 6", number: 6)]
        let refresh = try ChapterSourceSync.saveOne(id: id, details: details, chapters: next,
                                                       context: ModelContext(store), isPagedDirectory: true)
        precondition(refresh.newChapterCount == 1 && refresh.removed == 0)
        let endContext = ModelContext(store)
        let end = try unwrap(try endContext.fetch(FetchDescriptor<Entry>()).first)
        precondition(end.chapters.contains { $0.url == "four" && $0.progress == 27 })
        precondition(end.chapters.contains { $0.url == "five" && $0.downloadItem != nil })
        precondition(end.chapters.contains { $0.url == "six" && $0.dateFetch != nil })

        let empty = Entry(kind: .novel, sourceKey: "builtin:novgo", url: "/empty.html", title: "Empty")
        endContext.insert(empty)
        _ = ChapterSourceSync.apply(details: SourceEntry(sourceKey: empty.sourceKey, kind: empty.kind, url: empty.url, title: empty.title),
                                    chapters: [], into: empty, context: endContext, isPagedDirectory: true)
        precondition(empty.lastUpdate != nil && empty.chapters.isEmpty)
        print("PASS: sparse absolute chapter positions, persisted read/download state, initial complete baseline and subsequent real updates")
    }

    private static func checkPagedScanlatorsAndStalePages() throws {
        let store = try makeContainer()
        let context = ModelContext(store)
        let entry = Entry(kind: .manga, sourceKey: "builtin:paging-fixture", url: "/multigroup", title: "Original")
        context.insert(entry)
        try context.save()
        let id = entry.persistentModelID
        let a = SourceChapter(url: "group-a", name: "Chapter 1", chapterNumber: 1, scanlator: "A")
        let b = SourceChapter(url: "group-b", name: "Chapter 1", chapterNumber: 1, scanlator: "B")
        let first = try SourceChapterPage(offset: 0, total: 2, chapters: [a], revision: "r")
        let second = try SourceChapterPage(offset: 1, total: 2, chapters: [b], revision: "r")
        _ = try ChapterSourceSync.savePage(id: id, page: first, context: ModelContext(store))
        _ = try ChapterSourceSync.savePage(id: id, page: second, context: ModelContext(store))
        let loaded = ModelContext(store)
        let partial = try unwrap(try loaded.fetch(FetchDescriptor<Entry>()).first)
        let savedA = try unwrap(partial.chapters.first { $0.url == a.url })
        let savedB = try unwrap(partial.chapters.first { $0.url == b.url })
        savedA.bookmark = true; savedA.progress = 31
        savedB.progress = 52; savedB.paragraphIndex = 4
        let queued = DownloadItem(chapter: savedB, order: 1)
        loaded.insert(queued); savedB.downloadItem = queued
        try loaded.save()
        let repeatPage = try ChapterSourceSync.savePage(id: id, page: second, context: ModelContext(store))
        precondition(repeatPage.isNoOp && partial.chapters.count == 2)
        let replacement = SourceChapter(url: "unseen", name: "Chapter 1", chapterNumber: 1, scanlator: "C")
        let collision = try SourceChapterPage(offset: 1, total: 2, chapters: [replacement], revision: "new")
        let attemptedDetails = SourceEntry(sourceKey: partial.sourceKey, kind: partial.kind, url: partial.url, title: "Not saved")
        do {
            _ = try ChapterSourceSync.savePage(id: id, details: attemptedDetails, page: collision, context: ModelContext(store))
            preconditionFailure("An occupied absolute position cannot be overwritten by a partial page")
        } catch SourceError.parseFailed {}
        let verifiedContext = ModelContext(store)
        let verified = try unwrap(try verifiedContext.fetch(FetchDescriptor<Entry>()).first)
        precondition(verified.title == "Original" && verified.lastUpdate == nil && verified.chapters.count == 2)

        // A context opened before the full refresh must not be trusted for the
        // subsequent write. The save API re-reads the committed baseline.
        let staleContext = ModelContext(store)
        _ = try staleContext.fetch(FetchDescriptor<Entry>())
        let fullDetails = SourceEntry(sourceKey: partial.sourceKey, kind: partial.kind, url: partial.url, title: "Authoritative")
        _ = try ChapterSourceSync.saveOne(id: id, details: fullDetails, chapters: [a, b],
                                         context: ModelContext(store), isPagedDirectory: true)
        let readComplete = ModelContext(store)
        let completed = try unwrap(try readComplete.fetch(FetchDescriptor<Entry>()).first)
        let timestamp = try unwrap(completed.lastUpdate)
        let matching = try ChapterSourceSync.savePage(id: id, details: fullDetails, page: first, context: staleContext)
        precondition(matching.isNoOp)
        let staleOrder = try SourceChapterPage(offset: 1, total: 2, chapters: [a], revision: "old")
        let staleMetadata = try SourceChapterPage(offset: 0, total: 2, chapters: [
            SourceChapter(url: a.url, name: "Old chapter label", chapterNumber: 1, scanlator: "A")
        ], revision: "old")
        for page in [staleOrder, staleMetadata, collision] {
            do {
                _ = try ChapterSourceSync.savePage(id: id, page: page, context: staleContext)
                preconditionFailure("Stale page must not overwrite authoritative rows")
            } catch SourceError.parseFailed {}
        }
        do {
            _ = try ChapterSourceSync.savePage(id: id, details: attemptedDetails, page: first, context: staleContext)
            preconditionFailure("Stale book metadata must not overwrite the complete baseline")
        } catch SourceError.parseFailed {}

        let finalContext = ModelContext(store)
        let final = try unwrap(try finalContext.fetch(FetchDescriptor<Entry>()).first)
        precondition(final.title == "Authoritative" && final.lastUpdate == timestamp)
        let afterA = try unwrap(final.chapters.first { $0.url == a.url })
        let afterB = try unwrap(final.chapters.first { $0.url == b.url })
        precondition(afterA.sourceOrder == 0 && afterA.name == a.name && afterA.bookmark && afterA.progress == 31)
        precondition(afterB.sourceOrder == 1 && !afterB.bookmark && afterB.progress == 52 && afterB.downloadItem != nil)
        var preference = ScanlatorPreference()
        preference.priorityEnabled = true
        preference.priority = ["B", "A"]
        ChapterVisibility.reconcile(final, preference: preference)
        precondition(afterA.hidden && !afterB.hidden && final.chapters.count == 2)
        print("PASS: stale-window rejection preserves completed ordering, scanlator identity, read and download state")
    }

    private static func checkLatestDirectoryObservation() throws {
        let store = try makeContainer(), writer = ModelContext(store)
        let entry = Entry(kind: .manga, sourceKey: "builtin:latest-fixture", url: "/latest", title: "Original")
        writer.insert(entry)
        try writer.save()
        let id = entry.persistentModelID
        let original = (1...50).map { index in
            // Two existing copies of chapter 1; retain their saved per-URL
            // reading state even if a third scanlator appears during refresh.
            SourceChapter(url: "chapter-\(index)", name: "Chapter \(index == 2 ? 1 : index)",
                          chapterNumber: Double(index == 2 ? 1 : index), scanlator: index == 2 ? "Z" : "A")
        }
        let details = SourceEntry(sourceKey: entry.sourceKey, kind: entry.kind, url: entry.url, title: "Latest")
        _ = try ChapterSourceSync.saveOne(id: id, details: details, chapters: original,
                                         context: writer, isPagedDirectory: true)
        let baselineContext = ModelContext(store)
        let full = try unwrap(try baselineContext.fetch(FetchDescriptor<Entry>()).first)
        let baseline = Date(timeIntervalSince1970: 1_700_000_000)
        full.lastUpdate = baseline
        let first = try unwrap(full.chapters.first { $0.url == "chapter-1" })
        first.read = true; first.progress = 100
        let secondCopy = try unwrap(full.chapters.first { $0.url == "chapter-2" })
        secondCopy.progress = 21
        let oldTail = try unwrap(full.chapters.first { $0.url == "chapter-50" })
        oldTail.bookmark = true; oldTail.progress = 37
        oldTail.paragraphIndex = 8
        let download = DownloadItem(chapter: oldTail, order: 1)
        baselineContext.insert(download); oldTail.downloadItem = download
        try baselineContext.save()

        // A new scanlation of an old read number is still a distinct URL, but
        // doesn't become unread/new. The genuinely new chapter does.
        let alternate = SourceChapter(url: "chapter-1-group-b", name: "Chapter 1", chapterNumber: 1, scanlator: "B")
        let newChapter = SourceChapter(url: "chapter-51", name: "Chapter 51", chapterNumber: 51, scanlator: "A")
        let boundaryTail = try SourceChapterPage(offset: 50, total: 51, chapters: [alternate], revision: "new")
        let anchor = try SourceChapterPage(offset: 0, total: 51, chapters: original, revision: "new")
        let tail = try SourceChapterPage(offset: 50, total: 52, chapters: [alternate, newChapter], revision: "later")
        func observe(_ windows: [SourceChapterPage], metadata: SourceEntry? = nil) throws -> LatestChapterObservation {
            try ChapterSourceSync.observeLatest(id: id, details: metadata ?? details, pages: windows,
                                               expectedLastUpdate: baseline, context: writer)
        }
        let unanchored = try observe([boundaryTail])
        precondition(unanchored == .needsReconciliation, "newest-only page cannot prove the old tail")
        let boundaryAppend = try observe([boundaryTail, anchor])
        precondition(boundaryAppend == .appended(1), "fetch exactly one adjacent anchor at a page boundary")
        let appended = try observe([tail])
        precondition(appended == .appended(1))
        let appendedContext = ModelContext(store)
        let after = try unwrap(try appendedContext.fetch(FetchDescriptor<Entry>()).first)
        let byURL = Dictionary(uniqueKeysWithValues: after.chapters.map { ($0.url, $0) })
        precondition(after.lastUpdate == baseline && after.chapters.count == 52)
        precondition(byURL["chapter-1"]?.read == true && byURL["chapter-1"]?.dateFetch == nil)
        precondition(byURL["chapter-2"]?.read == false && byURL["chapter-2"]?.progress == 21
                     && byURL["chapter-2"]?.dateFetch == nil)
        precondition(byURL[oldTail.url]?.sourceOrder == 49 && byURL[oldTail.url]?.bookmark == true
                     && byURL[oldTail.url]?.progress == 37 && byURL[oldTail.url]?.paragraphIndex == 8
                     && byURL[oldTail.url]?.downloadItem != nil)
        precondition(byURL[alternate.url]?.sourceOrder == 50 && byURL[alternate.url]?.read == true
                     && byURL[alternate.url]?.dateFetch == nil)
        let newDate = try unwrap(byURL[newChapter.url]?.dateFetch)
        precondition(byURL[newChapter.url]?.sourceOrder == 51 && byURL[newChapter.url]?.read == false)
        precondition(after.chapters.filter { $0.dateFetch != nil }.map(\.url) == [newChapter.url])
        let rechecked = try observe([tail])
        precondition(rechecked == .unchanged)

        let forbiddenDetails = SourceEntry(sourceKey: entry.sourceKey, kind: entry.kind, url: entry.url, title: "Do not save")
        let reordered = try SourceChapterPage(offset: 50, total: 52, chapters: [newChapter, alternate])
        let removed = try SourceChapterPage(offset: 50, total: 51, chapters: [alternate])
        let remoteOnly = try SourceChapterPage(offset: 52, total: 53,
            chapters: [SourceChapter(url: "unanchored", name: "New")])
        let gap = try SourceChapterPage(offset: 49, total: 53, chapters: [original[49]])
        let duplicate = try SourceChapterPage(offset: 51, total: 53, chapters: [newChapter, original[0]])
        for windows in [[reordered], [removed], [remoteOnly], [gap, remoteOnly], [duplicate]] {
            let rejected = try observe(windows, metadata: forbiddenDetails)
            precondition(rejected == .needsReconciliation)
        }
        let rejectedContext = ModelContext(store)
        let retained = try unwrap(try rejectedContext.fetch(FetchDescriptor<Entry>()).first)
        precondition(retained.title == "Latest" && retained.lastUpdate == baseline && retained.chapters.count == 52)
        precondition(retained.chapters.first { $0.url == newChapter.url }?.dateFetch == newDate)

        // A full refresh is still authoritative. It does not announce rows
        // already observed, and an in-flight old latest check cannot overwrite it.
        let refetchedDetails = SourceEntry(sourceKey: entry.sourceKey, kind: entry.kind, url: entry.url, title: "Refetched")
        let refetched = try ChapterSourceSync.saveOne(id: id, details: refetchedDetails,
            chapters: original + [alternate, newChapter], context: writer, isPagedDirectory: true)
        precondition(refetched.newChapterCount == 0 && refetched.added == 0)
        let stale = try observe([tail], metadata: forbiddenDetails)
        precondition(stale == .needsReconciliation)
        let finalContext = ModelContext(store)
        let final = try unwrap(try finalContext.fetch(FetchDescriptor<Entry>()).first)
        precondition(final.title == "Refetched" && final.lastUpdate != baseline && final.chapters.count == 52)
        precondition(final.chapters.first { $0.url == oldTail.url }?.downloadItem != nil)
        print("PASS: anchored newest append, adjacent-page anchor (50→51), unchanged/reorder/shrink/gap/stale guards and scanlator state")
    }

    private static func checkPartialLatestDirectoryObservation() throws {
        let store = try makeContainer(), writer = ModelContext(store)
        let entry = Entry(kind: .novel, sourceKey: "builtin:latest-fixture", url: "/sparse-latest", title: "Sparse")
        writer.insert(entry)
        try writer.save()
        let id = entry.persistentModelID
        let details = SourceEntry(sourceKey: entry.sourceKey, kind: entry.kind, url: entry.url, title: entry.title)
        let a = sourceChapter("old", "Chapter 49", number: 49)
        let b = sourceChapter("tail", "Chapter 50", number: 50)
        let c = sourceChapter("new", "Chapter 51", number: 51)
        let old = try SourceChapterPage(offset: 48, total: 50, chapters: [a, b])
        _ = try ChapterSourceSync.savePage(id: id, page: old, context: writer)
        let currentContext = ModelContext(store)
        let current = try unwrap(try currentContext.fetch(FetchDescriptor<Entry>()).first)
        current.chapters.first { $0.url == a.url }?.progress = 42
        try currentContext.save()
        let latest = try SourceChapterPage(offset: 50, total: 51, chapters: [c])
        let result = try ChapterSourceSync.observeLatest(id: id, details: details, pages: [latest],
                                                        expectedLastUpdate: nil, context: writer)
        precondition(result == .partial)
        let conflict = try SourceChapterPage(offset: 49, total: 51, chapters: [a, c])
        let rejected = try ChapterSourceSync.observeLatest(id: id, details: details, pages: [conflict],
                                                          expectedLastUpdate: nil, context: writer)
        precondition(rejected == .needsReconciliation)
        let finalContext = ModelContext(store)
        let final = try unwrap(try finalContext.fetch(FetchDescriptor<Entry>()).first)
        precondition(final.lastUpdate == nil && final.chapters.count == 3)
        precondition(final.chapters.allSatisfy { $0.dateFetch == nil })
        precondition(final.chapters.first { $0.url == a.url }?.progress == 42)
        precondition(final.chapters.map(\.sourceOrder).sorted() == [48, 49, 50])
        print("PASS: newest partial window remains sparse, preserves reading state and announces no new rows")
    }

    private static func checkSavedRefreshBatch() throws {
        let store = try makeContainer(), context = ModelContext(store)
        let entry = Entry(kind: .manga, sourceKey: "x", url: "/m", title: "Test")
        context.insert(entry)
        try context.save()
        func merge(_ names: [String]) -> LibraryUpdateProgress.PendingSave {
            let result = ChapterSourceSync.merge(names.map { sourceChapter($0, $0) }, into: entry, context: context,
                                                 removeMissing: false)
            return .init(id: entry.persistentModelID, title: entry.title, source: "Example", newChapterCount: result.newChapterCount)
        }
        var saved = LibraryUpdateProgress.SavedBatches()
        let good = merge(["chapter-1"])
        saved.commit([good], save: { try context.save() }, rollback: { context.rollback() })
        let bad = merge(["chapter-2"])
        precondition(bad.newChapterCount == 1)
        saved.commit([bad], save: { throw CheckFailure.missingValue }, rollback: { context.rollback() })
        precondition(saved.newChapterCount == 1 && saved.failures.map(\.id) == [bad.id])
        let separate = ModelContext(store)
        let actual = try separate.fetch(FetchDescriptor<Chapter>()).map(\.url)
        precondition(actual == ["chapter-1"], "A rolled-back batch is neither stored nor reported")
        print("PASS: a failed refresh save rolls back, never exposing uncommitted chapter names")
    }

    private static func checkHiddenReceipt() throws {
        let store = try makeContainer(), context = ModelContext(store)
        let entry = Entry(kind: .manga, sourceKey: "fixture", url: UUID().uuidString, title: "Visibility")
        context.insert(entry)
        let key = ScanlatorPreference.defaultsKey("\(entry.sourceKey)::\(entry.url)")
        var rules = ScanlatorPreference()
        rules.disabled = ["Hidden"]
        UserDefaults.standard.set(try JSONEncoder().encode(rules), forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let result = ChapterSourceSync.merge([
            SourceChapter(url: "h", name: "Hidden row", chapterNumber: 1, scanlator: "Hidden"),
            SourceChapter(url: "v", name: "Visible row", chapterNumber: 2, scanlator: "Visible")
        ], into: entry, context: context)
        precondition(result.added == 2 && result.newChapterCount == 1)
    }

    /// A source that lists newest-first must still store sourceOrder 0 = oldest.
    private static func checkNewestFirstSourceIsNormalized() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let entry = Entry(kind: .manga, sourceKey: "mihon:2", url: "/manga/y", title: "Y")
        context.insert(entry)

        ChapterSourceSync.merge(
            [
                sourceChapter("5", "Chapter 5", number: 5),
                sourceChapter("4", "Chapter 4", number: 4),
                sourceChapter("3", "Chapter 3", number: 3),
                sourceChapter("2", "Chapter 2", number: 2),
                sourceChapter("1", "Chapter 1", number: 1),
            ],
            into: entry,
            context: context
        )
        try context.save()

        let byURL = Dictionary(entry.chapters.map { ($0.url, $0.sourceOrder) }, uniquingKeysWith: { first, _ in first })
        precondition(byURL["1"] == 0, "chapter 1 is the oldest, got \(String(describing: byURL["1"]))")
        precondition(byURL["5"] == 4, "chapter 5 is the newest, got \(String(describing: byURL["5"]))")

        // What the list shows: newest first, chapter 5 at the top.
        let newestFirst = ChapterOrder.newestFirst(entry.chapters).map(\.url)
        precondition(newestFirst == ["5", "4", "3", "2", "1"], "newest first shows 5, 4, 3, 2, 1 — got \(newestFirst)")
        precondition(ChapterOrder.oldestFirst(entry.chapters).map(\.url) == ["1", "2", "3", "4", "5"])
    }

    private static func checkMissingChapterGuard() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let entry = Entry(kind: .novel, sourceKey: "ln:x", url: "novel/x", title: "X")
        context.insert(entry)
        ChapterSourceSync.merge(
            [
                sourceChapter("1", "Chapter 1", number: 1),
                sourceChapter("2", "Chapter 2", number: 2),
            ],
            into: entry,
            context: context
        )
        try context.save()

        let read = try unwrap(entry.chapters.first { $0.url == "1" })
        read.read = true
        read.progress = 100
        let bookmarked = try unwrap(entry.chapters.first { $0.url == "2" })
        bookmarked.bookmark = true
        try context.save()

        // Both chapters disappear from the source, but the user has a stake in
        // both, so neither may be deleted.
        let result = ChapterSourceSync.merge([], into: entry, context: context)
        precondition(result.removed == 0, "read and bookmarked chapters must survive")
        try context.save()
        precondition(entry.chapters.count == 2)
    }

    private static func checkReaddedChapterKeepsState() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let entry = Entry(kind: .novel, sourceKey: "ln:y", url: "novel/y", title: "Y")
        context.insert(entry)
        ChapterSourceSync.merge(
            [sourceChapter("1", "Chapter 1", number: 1)],
            into: entry,
            context: context
        )
        try context.save()

        let chapter = try unwrap(entry.chapters.first)
        chapter.read = true
        chapter.bookmark = true
        chapter.progress = 100
        try context.save()

        // Removed from the source, then re-added later.
        _ = ChapterSourceSync.merge([], into: entry, context: context)
        try context.save()

        let readd = ChapterSourceSync.merge(
            [sourceChapter("1", "Chapter 1", number: 1)],
            into: entry,
            context: context
        )
        precondition(readd.added == 0, "the kept chapter is matched, not re-added")
        try context.save()

        let after = try unwrap(entry.chapters.first)
        precondition(after.read, "re-added chapter keeps its read state")
        precondition(after.bookmark)
        precondition(after.progress == 100)
    }

    private static func checkTwinReads() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let entry = Entry(kind: .manga, sourceKey: "mihon:2", url: "/manga/z", title: "Z")
        context.insert(entry)

        func chapter(_ url: String, _ n: Double, _ group: String?) -> SourceChapter {
            SourceChapter(url: url, name: "Chapter \(Int(n))", chapterNumber: n, scanlator: group)
        }
        ChapterSourceSync.merge(
            [chapter("a1", 1, "A"), chapter("b1", 1, "B"), chapter("a2", 2, "A"), chapter("b2", 2, "B")],
            into: entry, context: context)
        func row(_ url: String) throws -> Chapter { try unwrap(entry.chapters.first { $0.url == url }) }

        let a1 = try row("a1")
        a1.read = true
        precondition(ChapterTwins.fanOut(from: a1, read: true).count == 1)
        let (b1, a2, b2) = (try row("b1"), try row("a2"), try row("b2"))
        precondition(b1.read && !a2.read && !b2.read, "reading one scanlator's chapter reads its twin only")
        a1.read = false
        ChapterTwins.fanOut(from: a1, read: false)
        precondition(!b1.read, "unread fans out too")

        // A late upload of an already-read chapter arrives read.
        a2.read = true
        let twins = ChapterSourceSync.merge(
            [chapter("a2", 2, "A"), chapter("b2", 2, "B"), chapter("c2", 2, "C")],
            into: entry, context: context, removeMissing: false)
        precondition(twins.added == 1 && twins.newChapterCount == 0)
        let c2 = try row("c2")
        precondition(c2.read && b2.read, "twins reconciled on merge")

        // One scanlator: same number is not a twin.
        let solo = Entry(kind: .novel, sourceKey: "ln:z", url: "n/z", title: "S")
        context.insert(solo)
        ChapterSourceSync.merge([chapter("s1", 1, nil), chapter("s2", 1, nil)], into: solo, context: context)
        let s1 = try unwrap(solo.chapters.first { $0.url == "s1" })
        s1.read = true
        precondition(ChapterTwins.fanOut(from: s1, read: true).isEmpty, "single-scanlator entries are untouched")
    }

    /// Hidden and merged-away chapters do not exist, and a copy of a read chapter
    /// is not new.
    private static func checkVisibility() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let entry = Entry(kind: .manga, sourceKey: "mihon:3", url: "/manga/v", title: "V")
        context.insert(entry)
        // Rules are looked up by `sourceKey::url`; use a private suite.
        let suite = UserDefaults(suiteName: "V2ChapterSyncChecks.visibility")!
        suite.removePersistentDomain(forName: "V2ChapterSyncChecks.visibility")
        func rules(_ preference: ScanlatorPreference) {
            suite.set(try? JSONEncoder().encode(preference), forKey: ScanlatorPreference.defaultsKey("mihon:3::/manga/v"))
        }
        func chapter(_ url: String, _ n: Double, _ group: String) -> SourceChapter {
            SourceChapter(url: url, name: "Chapter \(Int(n))", chapterNumber: n, scanlator: group)
        }
        ChapterSourceSync.merge(
            [chapter("a1", 1, "A"), chapter("b1", 1, "B"), chapter("a2", 2, "A"), chapter("b2", 2, "B")],
            into: entry, context: context)
        func hidden() -> Set<String> { Set(entry.chapters.filter(\.hidden).map(\.url)) }

        precondition(hidden().isEmpty && entry.unreadCount == 4, "no rules: everything exists")

        var preference = ScanlatorPreference()
        preference.disabled = ["B"]
        rules(preference)
        precondition(ChapterVisibility.reconcile(entry, preference: ScanlatorPreference.load(key: "mihon:3::/manga/v", defaults: suite)) == 2)
        precondition(hidden() == ["b1", "b2"], "a hidden scanlator's chapters are hidden")
        precondition(entry.unreadCount == 2 && entry.totalChapterCount == 2 && entry.hasUnread, "counts skip hidden")
        precondition(entry.latestChapter?.url == "a2")

        // Show it again and merge by priority instead: one copy per number.
        preference = ScanlatorPreference()
        preference.priorityEnabled = true
        preference.priority = ["B", "A"]
        ChapterVisibility.reconcile(entry, preference: preference)
        precondition(hidden() == ["a1", "a2"], "priority keeps the top scanlator, hides the rest")
        precondition(entry.unreadCount == 2)

        // Nothing changed -> nothing to write.
        precondition(ChapterVisibility.reconcile(entry, preference: preference) == 0, "reconcile is idempotent")
        ChapterVisibility.reconcile(entry, preference: ScanlatorPreference())
        precondition(hidden().isEmpty, "clearing the rules shows everything")

        // A copy of a read chapter is not new, and a hidden one is not new either.
        entry.chapters.first { $0.url == "a1" }?.read = true
        let delta = ChapterSourceSync.merge(
            [chapter("a1", 1, "A"), chapter("b1", 1, "B"), chapter("a2", 2, "A"), chapter("b2", 2, "B"),
             chapter("c1", 1, "C"), chapter("c3", 3, "C"), chapter("c3", 3, "C")],
            into: entry, context: context)
        precondition(delta.newChapterCount == 1, "No existing, duplicate or read-twin rows in the count")
        let c1 = try unwrap(entry.chapters.first { $0.url == "c1" })
        let c3 = try unwrap(entry.chapters.first { $0.url == "c3" })
        precondition(c1.read && c1.dateFetch == nil, "twin of a read chapter never enters Updates")
        precondition(!c3.read && c3.dateFetch != nil, "a genuinely new chapter does")
    }

    private static func unwrap<T>(_ value: T?) throws -> T {
        guard let value else { throw CheckFailure.missingValue }
        return value
    }

    private enum CheckFailure: Error {
        case missingValue
    }
}
