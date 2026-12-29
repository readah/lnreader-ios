// Exercise the actual shipping adapter and entry points, not a mirror Swift ABI.
import Foundation

@main
enum ReaderChecks {
    static func main() {
        BloodRuntime.validateLinkedCore()
        // Compare the existing Swift progress and prefetch policies against the
        // Blood implementations over both ordinary input and edge cards.
        var pages = 0
        var schedules = 0
        for n in 0...96 {
            for page in -2...(n + 2) {
                let expected = nativeManga(page, n)
                guard let actual = BloodReading.mangaPosition(page: page, count: n, threshold: 95) else {
                    fatalError("manga bridge did not run")
                }
                precondition(actual == expected)
                precondition(MangaProgress.update(pageIndex: page, pageCount: n) == expected)
                pages += 1
                for ahead in [-1, 0, 1, 3, 6, 13] {
                    for behind in [-1, 0, 1, 3, 8] {
                        let expected = nativePrefetch(page, n, ahead, behind)
                        let bridged = BloodReading.prefetchOrder(current: page, count: n, ahead: ahead, behind: behind)
                        precondition(bridged == expected)
                        precondition(PagePrefetchPlan.loadOrder(current: page, pageCount: n,
                                                               ahead: ahead, behind: behind) == expected)
                        schedules += 1
                    }
                }
            }
        }
        var novels = 0
        for alreadyRead in [false, true] {
            for old in [0.0, 93.0, 95.0, 99.5, 100.0, 101.0] {
                for pct in -5...105 {
                    for incognito in [false, true] {
                        guard let native = BloodReading.novelPosition(
                            previous: old, wasRead: alreadyRead, paragraph: 23,
                            percent: pct, incognito: incognito, threshold: 95
                        ) else { fatalError("novel bridge did not run") }
                        let reached = pct >= 95
                        precondition(native.read == (alreadyRead || (reached && !incognito)))
                        precondition(native.paragraph == (reached ? 0 : 23))
                        let expected = alreadyRead && old >= 100 ? old : (reached ? 100 : Double(max(0, pct)))
                        precondition(native.progress == expected)
                        novels += 1
                    }
                }
            }
        }
        verifyDirectory()
        print("PASS: \(novels) novel positions, \(pages) manga positions, \(schedules) page schedules, exact cross-page navigation")
    }

    static func nativeManga(_ page: Int, _ n: Int) -> MangaProgress.Update {
        guard n > 0 else { return .init(progress: 0, lastPageRead: 0, pagesLeft: 0, finished: false) }
        let current = min(max(0, page), n - 1)
        let percent = Double(current + 1) / Double(n) * 100
        return .init(progress: percent, lastPageRead: current, pagesLeft: n - current - 1,
                     finished: percent >= 95 || current == n - 1)
    }

    static func nativePrefetch(_ page: Int, _ n: Int, _ ahead: Int, _ behind: Int) -> [Int] {
        guard n > 0 else { return [] }
        let current = max(0, min(page, n - 1))
        var order = [current]
        if ahead > 0 {
            for i in 1...ahead {
                if current + i < n { order.append(current + i) }
                if i <= behind && current >= i { order.append(current - i) }
            }
        }
        return order
    }

    static func verifyDirectory() {
        let paths = (50..<100).map { "c\($0)" }
        precondition(ChapterDirectoryStep.resolve(path: "c99", pageOffset: 50, paths: paths, total: 3_956, direction: 1) == .chapter(100))
        precondition(ChapterDirectoryStep.resolve(path: "c50", pageOffset: 50, paths: paths, total: 3_956, direction: -1) == .chapter(49))
        precondition(ChapterDirectoryStep.resolve(path: "c49", pageOffset: 50, paths: paths, total: 3_956, direction: 1) == .stale)
        let scans = ["/ch1?scan=A", "/ch1?scan=B", "/caf\u{e9}"]
        precondition(ChapterDirectoryStep.resolve(path: scans[0], pageOffset: 0, paths: scans, total: 3, direction: 1) == .chapter(1))
        precondition(ChapterDirectoryStep.resolve(path: "/cafe\u{301}", pageOffset: 0, paths: scans, total: 3, direction: 1) == .end(position: 2))
        precondition(ChapterDirectoryStep.resolve(path: scans[0], pageOffset: Int.max, paths: scans, total: Int.max, direction: 1) == .stale)
        precondition(ChapterDirectoryStep.uniqueSavedNeighbor(path: scans[0], position: 50, direction: 1,
            storedPositions: [50: [scans[0]], 52: [scans[2]]]) == nil)
        precondition(ChapterDirectoryStep.uniqueSavedNeighbor(path: scans[0], position: 50, direction: 1,
            storedPositions: [50: [scans[0]], 51: [scans[1], scans[2]]]) == nil)
    }
}
