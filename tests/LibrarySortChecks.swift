// LibrarySortChecks.swift - Library sort rules and per-category store, headless.

import Foundation
import SwiftData

@main
struct LibrarySortChecks {
    static func check(_ condition: Bool, _ message: String) {
        guard condition else { print("FAIL: \(message)"); exit(1) }
    }

    static func titles(_ items: [LibrarySortFacts], _ sort: LibrarySort) -> [String] {
        LibrarySorter.sorted(items, by: sort) { $0 }.map(\.title)
    }

    @MainActor static func main() async throws {
        let day: TimeInterval = 86_400
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let a = LibrarySortFacts(title: "Alpha", dateAdded: now - 3 * day, lastReadAt: now - day,
                                 lastChecked: now - 2 * day, total: 10, unread: 4, latestUpload: now - 5 * day, latestFetch: nil)
        let b = LibrarySortFacts(title: "bravo", dateAdded: now - 2 * day, lastReadAt: nil,
                                 lastChecked: now - 3 * day, total: 50, unread: 0, latestUpload: now - day, latestFetch: now - day)
        let c = LibrarySortFacts(title: "Chapter 10", dateAdded: now - day, lastReadAt: now - 2 * day,
                                 lastChecked: nil, total: 5, unread: 5, latestUpload: nil, latestFetch: now - 4 * day)
        let all = [a, b, c]

        check(titles(all, LibrarySort(order: .alphabetical)) == ["Alpha", "bravo", "Chapter 10"], "A to Z ascending, case-insensitive")
        check(titles(all, LibrarySort(order: .alphabetical, direction: .descending)) == ["Chapter 10", "bravo", "Alpha"], "alphabetical descending")
        check(titles(all, LibrarySort(order: .lastRead)) == ["Alpha", "Chapter 10", "bravo"], "last read newest first, never-read last")
        check(titles(all, LibrarySort(order: .lastRead, direction: .ascending)) == ["bravo", "Chapter 10", "Alpha"], "last read oldest first")
        check(titles(all, LibrarySort(order: .lastUpdated)) == ["Alpha", "bravo", "Chapter 10"], "last checked, never-checked last")
        check(titles(all, LibrarySort(order: .totalChapters)) == ["bravo", "Alpha", "Chapter 10"], "most chapters first")
        check(titles(all, LibrarySort(order: .unread)) == ["Chapter 10", "Alpha", "bravo"], "most unread first")
        check(titles(all, LibrarySort(order: .dateAdded)) == ["Chapter 10", "bravo", "Alpha"], "newest added first")
        check(titles(all, LibrarySort(order: .latestChapter)) == ["bravo", "Alpha", "Chapter 10"], "latest chapter, no upload date last")
        check(titles(all, LibrarySort(order: .chapterFetched)) == ["bravo", "Chapter 10", "Alpha"], "chapter fetch date, nil last")

        let twins = [LibrarySortFacts(title: "Zed", unread: 1), LibrarySortFacts(title: "Ace", unread: 1)]
        check(titles(twins, LibrarySort(order: .unread)) == ["Ace", "Zed"], "ties break by title")
        check(titles(twins, LibrarySort(order: .unread, direction: .ascending)) == ["Ace", "Zed"], "ties break by title in either direction")

        // Empty last: bravo has 0 unread and must trail in both directions.
        check(titles(all, LibrarySort(order: .unread, direction: .ascending)) == ["bravo", "Alpha", "Chapter 10"], "ascending unread without emptyLast puts 0 first")
        check(titles(all, LibrarySort(order: .unread, direction: .ascending, emptyLast: true)) == ["Alpha", "Chapter 10", "bravo"], "ascending unread, empty last")
        check(titles(all, LibrarySort(order: .unread, direction: .descending, emptyLast: true)) == ["Chapter 10", "Alpha", "bravo"], "descending unread, empty last")
        check(titles(all, LibrarySort(order: .latestChapter, direction: .ascending, emptyLast: true)).prefix(2).contains("Alpha"), "missing upload dates trail")
        check(LibrarySort(order: .alphabetical, emptyLast: true).order.supportsEmptyLast == false, "alphabetical has no empty")
        var picked = LibrarySort(order: .alphabetical)
        picked.select(.unread)
        check(picked.emptyLast, "selecting a count order turns empty-last on")
        let legacy = try! JSONDecoder().decode(LibrarySort.self, from: Data(#"{"order":"Unread","direction":"Ascending"}"#.utf8))
        check(!legacy.emptyLast, "saved sorts decode with emptyLast off")

        var sort = LibrarySort(order: .lastRead)
        check(sort.direction == .descending, "last read starts newest first")
        sort.select(.lastRead)
        check(sort.direction == .ascending, "selecting the current order flips direction")
        sort.select(.alphabetical)
        check(sort == LibrarySort(order: .alphabetical, direction: .ascending), "a new order starts in its natural direction")
        check(LibrarySort(order: .unread).needsChapterCounts && !LibrarySort(order: .unread).needsChapterDates, "unread needs counts only")
        check(LibrarySort(order: .latestChapter).needsChapterDates && !LibrarySort(order: .dateAdded).needsChapterCounts, "dates need the date pass")

        let fallback = LibrarySort(order: .lastRead, direction: .descending)
        var store = LibrarySortStore()
        check(store.sort(for: "Manga", default: fallback) == fallback, "no override follows the default")
        store.set(LibrarySort(order: .unread), for: "Manga")
        check(store.sort(for: "Manga", default: fallback).order == .unread, "category override wins")
        check(store.sort(for: nil, default: fallback) == fallback && store.sort(for: "Other", default: fallback) == fallback, "categories independent")
        check(store.hasOverride(for: "Manga") && !store.hasOverride(for: nil), "override flag")
        let reloaded = LibrarySortStore(json: store.json)
        check(reloaded.sort(for: "Manga", default: fallback) == LibrarySort(order: .unread), "round trips through JSON")
        store.reset("Manga")
        check(store.sorts.isEmpty, "reset removes the override")
        check(LibrarySortStore(json: "garbage").sort(for: nil, default: fallback) == fallback, "bad JSON falls back to default")

        // The category editor keys every override by name.
        var renamed = LibrarySortStore()
        renamed.set(LibrarySort(order: .unread), for: "Manga")
        renamed.set(LibrarySort(order: .alphabetical), for: "Novels")
        renamed.rename(from: "Manga", to: "Comics")
        check(renamed.sort(for: "Comics", default: fallback).order == .unread, "rename moves the sort override")
        check(!renamed.hasOverride(for: "Manga"), "rename drops the old sort key")
        check(renamed.sort(for: "Novels", default: fallback).order == .alphabetical, "rename leaves other categories alone")
        renamed.remove("Comics")
        check(!renamed.hasOverride(for: "Comics") && renamed.hasOverride(for: "Novels"), "delete drops one sort override")

        let old = #"{"order":"Unread","future":"x"}"#
        let decoded = try? JSONDecoder().decode(LibrarySort.self, from: Data(old.utf8))
        check(decoded?.order == .unread && decoded?.direction == .descending, "old data decodes")

        try await checkCountConsumers()
        print("PASS: library sorts — every order, direction, nil handling, tie-breaks, per-category store, name migration, decoding")
    }

    /// Exercise the same async cache both the shelf and the filter use, against
    /// real rows. Advancing a clock expires the hint without sleeping 30 s.
    @MainActor private static func checkCountConsumers() async throws {
        let container = try ModelContainerFactory.make(inMemory: true)
        let context = ModelContext(container)
        let a = Entry(kind: .novel, sourceKey: "fixture", url: "/first", title: "Same title")
        let b = Entry(kind: .novel, sourceKey: "fixture", url: "/second", title: "Same title")
        a.inLibrary = true; b.inLibrary = true; b.dateAdded = a.dateAdded
        context.insert(a); context.insert(b)
        func chapter(_ number: Int, _ entry: Entry, read: Bool = false, hidden: Bool = false, new: Bool = false) -> Chapter {
            let c = Chapter(url: "\(entry.url)/\(number)", name: "Chapter \(number)", sourceOrder: number)
            c.entry = entry; c.hidden = hidden; c.read = read
            if new { c.dateFetch = Date(timeIntervalSince1970: 1234) }
            context.insert(c)
            return c
        }
        let downloaded = chapter(1, a, new: true)
        let second = chapter(2, a)
        _ = chapter(3, a, read: true, new: true)
        _ = chapter(4, a, hidden: true, new: true)
        let download = DownloadItem(chapter: downloaded)
        download.state = .completed
        context.insert(download)
        _ = chapter(1, b)
        try context.save()
        let aID = a.persistentModelID, bID = b.persistentModelID
        let order = LibrarySort(order: .alphabetical), sortCache = LibrarySortCache()
        check(order.sorted([a], cache: sortCache).first === a, "sort cache seeded")
        check(order.sorted([b], cache: sortCache).first === b, "equal sort facts must not return another book")
        a.lastReadAt = Date(timeIntervalSince1970: 5678)
        check(order.facts(for: a) == order.facts(for: b), "alphabetical sort ignores progress-only metadata")

        var time = Date(timeIntervalSince1970: 1000)
        let cache = LibraryChapterCounts(diskURL: nil, now: { time })
        let extras: LibraryChapterCounts.Extras = [.downloads, .newCount]
        let first = await cache.counts(for: [aID], container: container, fresh: true)
        check(first[aID]?.unread == 2 && first[aID]?.total == 3, "visible unread/total")
        check(cache.cached(aID, extras: extras) == nil, "unknown extras are not reported as zero")
        let upgraded = await cache.counts(for: [aID], container: container, extras: extras)
        check(upgraded[aID]?.downloaded == 1 && upgraded[aID]?.new == 1, "completed download and real new unread chapters")
        check(upgraded[aID]?.loaded.isSuperset(of: extras) == true, "advertise only computed extras")
        time.addTimeInterval(31)
        let mixed = await cache.counts(for: [aID, bID], container: container, extras: extras)
        check(mixed[aID]?.unread == 2 && mixed[bID]?.unread == 1, "a stale hint cannot hide a never-counted book")
        let oldRevision = cache.revision
        time.addTimeInterval(31)
        let answers = await withTaskGroup(of: Int?.self, returning: [Int?].self) { group in
            for _ in 0..<40 {
                group.addTask {
                    let result = await cache.counts(for: [aID], container: container, extras: extras)
                    return result[aID]?.new
                }
            }
            var answers: [Int?] = []
            for await result in group { answers.append(result) }
            return answers
        }
        _ = await cache.counts(for: [aID], container: container, extras: extras, fresh: true)
        check(answers.count == 40 && answers.allSatisfy { $0 == 1 }, "concurrent stale consumers see complete counts")
        check(cache.revision == oldRevision, "forty unchanged badge requests produce no global revision")
        second.dateFetch = Date(timeIntervalSince1970: 9000)
        try context.save()
        time.addTimeInterval(31)
        let hint = await cache.counts(for: [aID], container: container, extras: extras)
        check(hint[aID]?.new == 1, "stale display may use its previous complete answer")
        let corrected = await cache.counts(for: [aID], container: container, extras: extras, fresh: true)
        check(corrected[aID]?.new == 2 && cache.revision == oldRevision + 1, "one publication for corrected hints")
        cache.invalidate([aID])
        let cancelled = Task { @MainActor in
            await cache.counts(for: [aID], container: container, extras: extras)
        }
        cancelled.cancel()
        let afterCancel = await cancelled.value
        check(afterCancel.isEmpty, "cancelled view does not start another pass")
        let after = await cache.counts(for: [aID], container: container, extras: extras, fresh: true)
        check(after[aID]?.new == 2, "cancelling one view does not poison the next request")
        print("PASS: real SwiftData library counts, hidden/read/updates/download semantics, distinct titles, mixed freshness, cancellation; 40 unchanged badge requests = 0 global publications")
    }

}
