import Foundation
@main struct NavigationContractChecks {
    static func main() {
        let suite = "LNReader.navigation." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        precondition(AppTab.openingTab(in: prefs) == .library)
        for tab in AppTab.allCases {
            prefs.set(tab.rawValue, forKey: AppTab.openingKey)
            precondition(AppTab.openingTab(in: prefs) == tab)
        }
        AppTab.remember(.more, in: prefs)
        precondition(prefs.string(forKey: AppTab.lastKey) == nil)
        prefs.set(AppTab.lastUsedChoice, forKey: AppTab.openingKey)
        precondition(AppTab.openingTab(in: prefs) == .library)
        AppTab.remember(.history, in: prefs)
        precondition(AppTab.openingTab(in: prefs) == .history)
        prefs.set("removed", forKey: AppTab.lastKey)
        precondition(AppTab.openingTab(in: prefs) == .library)
        prefs.set("removed", forKey: AppTab.openingKey)
        precondition(AppTab.openingTab(in: prefs) == .library)
        for total in [0, 1, 49, 50, 51, 999, 1000, 1003, 10000] {
            let pages = (0..<ChapterPages.count(total: total)).flatMap { Array(ChapterPages.bounds(total: total, page: $0)) }
            precondition(pages == Array(0..<total), "Every chapter must appear once, including the final partial page")
            precondition(ChapterPages.bounds(total: total, page: -1).lowerBound == 0)
            precondition(ChapterPages.bounds(total: total, page: Int.max).upperBound == total)
        }
        // First and last provider pages may be cached together. A reader step
        // at the edge of the first page must request ordinal 50, not 3950.
        let first = (0..<50).map { "chapter-\($0)" }
        let last = (3950..<4000).map { "chapter-\($0)" }
        precondition(ChapterDirectoryStep.resolve(path: "chapter-49", pageOffset: 0, paths: first,
                                                 total: 4000, direction: 1) == .chapter(50))
        precondition(ChapterDirectoryStep.resolve(path: "chapter-3950", pageOffset: 3950, paths: last,
                                                 total: 4000, direction: -1) == .chapter(3949))
        precondition(ChapterDirectoryStep.resolve(path: "chapter-0", pageOffset: 0, paths: first,
                                                 total: 4000, direction: -1) == .end(position: 0))
        precondition(ChapterDirectoryStep.resolve(path: "chapter-3999", pageOffset: 3950, paths: last,
                                                 total: 4000, direction: 1) == .end(position: 3999))
        precondition(ChapterDirectoryStep.resolve(path: "chapter-49", pageOffset: 3950, paths: last,
                                                 total: 4000, direction: 1) == .stale)
        precondition(ChapterDirectoryStep.resolve(path: "single", pageOffset: 0, paths: ["single"],
                                                 total: 1, direction: 1) == .end(position: 0))
        precondition(ChapterDirectoryStep.resolve(path: "missing", pageOffset: 0, paths: [],
                                                 total: 0, direction: 1) == .stale)
        let ambiguous: [Int: [String]] = [48: ["chapter-48"], 49: ["chapter-49"],
                                                   50: ["old-chapter-50", "chapter-50"]]
        precondition(ChapterDirectoryStep.uniqueSavedNeighbor(path: "chapter-49", position: 49,
            direction: 1, storedPositions: ambiguous) == nil, "Duplicate target ordinals must never choose arbitrarily")
        precondition(ChapterDirectoryStep.uniqueSavedNeighbor(path: "chapter-50", position: 50,
            direction: -1, storedPositions: ambiguous) == nil, "Ambiguous current ordinal cannot establish adjacency")
        precondition(ChapterDirectoryStep.uniqueSavedNeighbor(path: "chapter-49", position: 49,
            direction: -1, storedPositions: ambiguous) == "chapter-48")
        precondition(ChapterDirectoryStep.uniqueSavedNeighbor(path: "chapter-48", position: 48,
            direction: -1, storedPositions: ambiguous) == nil, "Missing ordinal cannot be skipped")
        precondition(ChapterDirectoryStep.uniqueSavedNeighbor(path: "stale-chapter-49", position: 49,
            direction: 1, storedPositions: [49: ["chapter-49"], 50: ["chapter-50"]]) == nil)
        // The provider's validated page still identifies the correct ordinal,
        // irrespective of the conflicting offline cache.
        precondition(ChapterDirectoryStep.resolve(path: "chapter-49", pageOffset: 0, paths: first,
            total: 4000, direction: 1) == .chapter(50))
        let swipe = LibrarySwipeInteraction()
        precondition(swipe.allowsActivation(at: 0), "A normal tap opens a book")
        swipe.changed(horizontal: 4, vertical: 3)
        precondition(swipe.allowsActivation(at: 0), "Small finger jitter is still a tap")
        swipe.ended(at: 0)
        precondition(swipe.allowsActivation(at: 0), "A tap needs no cooldown")
        swipe.changed(horizontal: -25, vertical: 2)
        precondition(!swipe.allowsActivation(at: 10), "An unfinished drag cannot open a cover")
        precondition(LibrarySwipeInteraction.pageStep(horizontal: -25, vertical: 2) == 0)
        swipe.ended(at: 10)
        precondition(!swipe.allowsActivation(at: 10), "An aborted swipe cannot become a release-time tap")
        precondition(!swipe.allowsActivation(at: 10.1), "Delayed release callbacks are suppressed")
        precondition(swipe.allowsActivation(at: 10.3), "A fresh tap works after a swipe")
        swipe.changed(horizontal: 90, vertical: 1)
        swipe.ended(at: 20)
        precondition(!swipe.allowsActivation(at: 20), "An edge swipe cannot open a cover either")
        precondition(LibrarySwipeInteraction.pageStep(horizontal: -100, vertical: 10) == 1)
        precondition(LibrarySwipeInteraction.pageStep(horizontal: 100, vertical: 10) == -1)
        precondition(LibrarySwipeInteraction.pageStep(horizontal: 20, vertical: 100) == 0)
        precondition(LibrarySwipeInteraction.pageStep(horizontal: 100, vertical: 80) == 0)
        swipe.changed(horizontal: 0, vertical: 20)
        precondition(!swipe.allowsActivation(at: 30), "Vertical scrolling is not a cover tap")
        swipe.ended(at: 30)
        precondition(swipe.allowsActivation(at: 31), "Cancelled drags recover on gesture reset")
        precondition(LibrarySwipeInteraction.isTitleSwipe(horizontal: 2, vertical: -50))
        precondition(LibrarySwipeInteraction.isTitleSwipe(horizontal: 2, vertical: 50))
        precondition(!LibrarySwipeInteraction.isTitleSwipe(horizontal: 50, vertical: 2))
        precondition(!LibrarySwipeInteraction.isTitleSwipe(horizontal: 2, vertical: 15))
        precondition(!LibrarySwipeInteraction.isTitleSwipe(horizontal: 40, vertical: 50))
        for direction in [-1.0, 1.0] {
            let sourceSwipe = LibrarySwipeInteraction()
            sourceSwipe.changed(horizontal: direction * 30, vertical: 0)
            precondition(!sourceSwipe.allowsActivation(at: 40), "Browse swipes never activate a source, even without a catalogue change")
            sourceSwipe.ended(at: 40)
            precondition(!sourceSwipe.allowsActivation(at: 40.1))
            precondition(sourceSwipe.allowsActivation(at: 40.3))
        }
        precondition(!MinimalPageSwipe.isVertical(horizontal: 40, vertical: 20), "A horizontal drag never pages")
        precondition(MinimalPageSwipe.isVertical(horizontal: 20, vertical: -40))
        precondition(MinimalPageSwipe.commits(translation: -80, predicted: -90), "An upward drag past the threshold pages")
        precondition(MinimalPageSwipe.commits(translation: -20, predicted: -220), "A flick commits below the drag threshold")
        precondition(!MinimalPageSwipe.commits(translation: -20, predicted: -25), "A short drag springs back")
        precondition(!MinimalPageSwipe.commits(translation: 200, predicted: 300), "A downward drag never pages")
        precondition(!MinimalPageSwipe.commits(translation: 80, predicted: -20), "A drag that ends downward does not page")
        precondition(MinimalPageSwipe.lift(translation: 100) == 0, "A downward drag lifts nothing")
        precondition(MinimalPageSwipe.lift(translation: -12) > 0, "An upward drag lifts at once")
        precondition(MinimalPageSwipe.lift(translation: -100) > MinimalPageSwipe.lift(translation: -12),
                     "The lift keeps growing with the finger")
        precondition(MinimalPageSwipe.lift(translation: -200) > MinimalPageSwipe.lift(translation: -100),
                     "The lift never stops growing, it only slows")
        precondition(MinimalPageSwipe.lift(translation: -5000) < MinimalPageSwipe.maxLift,
                     "The lift approaches its ceiling without reaching it")
        precondition(MinimalPageSwipe.lift(translation: -MinimalPageSwipe.commitDistance) < MinimalPageSwipe.maxLift,
                     "A committing drag is a lift, not a page of travel")
        precondition(SheetDragDecision.resolve(translation: 100, predicted: 110, canDismiss: true) == .dismiss)
        precondition(SheetDragDecision.resolve(translation: 30, predicted: 220, canDismiss: true) == .dismiss)
        precondition(SheetDragDecision.resolve(translation: 100, predicted: 220, canDismiss: false) == .restore)
        precondition(SheetDragDecision.resolve(translation: 10, predicted: 220, canDismiss: true) == .restore)
        precondition(SheetDragDecision.resolve(translation: -60, predicted: -100, canDismiss: true) == .expand)
        precondition(SheetDragDecision.resolve(translation: 20, predicted: 25, canDismiss: true) == .restore)
        var pull = PullToRefreshState()
        pull.changed(distance: 120)
        precondition(!pull.isPulling && !pull.end(distance: 120, enabled: true), "Layout and programmatic scrolls cannot refresh")
        pull.begin(enabled: true)
        pull.changed(distance: 40)
        precondition(pull.isPulling && pull.progress == 0.5 && !pull.didRelease, "Pull progress follows the finger, not an async refresh task")
        pull.changed(distance: 120)
        precondition(pull.progress == 1 && !pull.didRelease, "Crossing the threshold must wait for release")
        precondition(!pull.end(distance: 30, enabled: true), "Pulling back below the threshold cancels the refresh")
        pull.begin(enabled: true)
        precondition(pull.end(distance: 80, enabled: true), "A full pull triggers on release")
        precondition(!pull.end(distance: 90, enabled: true), "One gesture cannot trigger twice")
        pull.changed(distance: 0)
        precondition(pull.distance == 0, "The indicator retracts with bounce, not update completion")
        pull.begin(enabled: false)
        precondition(!pull.end(distance: 120, enabled: true), "A gesture begun during an update stays disabled")
        pull.begin(enabled: true)
        precondition(!pull.end(distance: 120, enabled: false), "Do not start a second update if one began mid-pull")
        pull.begin(enabled: true)
        pull.changed(distance: 120)
        pull.cancel()
        precondition(!pull.end(distance: 120, enabled: true) && pull.distance == 0, "Cancelled touches cannot refresh")
        var chapterScroll = ChapterScrollState()
        let firstIntent = chapterScroll.beginIntent()
        let firstRequest = ChapterScrollRequest(id: "chapter-50?team=A", preserveAnchor: true)
        chapterScroll.request(firstRequest, intent: firstIntent, waitingForRows: true)
        precondition(chapterScroll.hasRequest && chapterScroll.active == nil)
        chapterScroll.rowsReady()
        precondition(chapterScroll.active == firstRequest)
        precondition(chapterScroll.consume(token: UUID()) == nil && chapterScroll.active == firstRequest)
        precondition(chapterScroll.consume(token: firstRequest.token) == firstRequest && !chapterScroll.hasRequest)
        precondition(chapterScroll.consume(token: firstRequest.token) == nil, "Completed scroll cannot replay")

        let cancelledIntent = chapterScroll.beginIntent()
        chapterScroll.request(ChapterScrollRequest(id: "chapter-50?team=B"),
                              intent: cancelledIntent, waitingForRows: true)
        chapterScroll.cancel() // user drags to the title before remote result arrives
        chapterScroll.rowsReady()
        chapterScroll.request(firstRequest, intent: cancelledIntent, waitingForRows: false)
        precondition(!chapterScroll.hasRequest, "Late page or row refresh cannot scroll after finger input")
        let newIntent = chapterScroll.beginIntent()
        let repeatRequest = ChapterScrollRequest(id: firstRequest.id)
        chapterScroll.request(repeatRequest, intent: newIntent, waitingForRows: false)
        precondition(chapterScroll.consume(token: firstRequest.token) == nil, "Old callback cannot consume repeated target")
        precondition(chapterScroll.consume(token: repeatRequest.token) == repeatRequest)
        print("PASS: chapter pages, title gestures, tap suppression, minimal page swipes, sheet drags, one-shot scroll intent and pull-to-refresh lifecycle")
    }
}
