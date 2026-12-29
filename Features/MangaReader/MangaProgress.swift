// MangaProgress.swift - How a page turn maps to stored reading state.
//
// Pure on purpose: the pager and the webtoon strip both call it, and getting
// "finished" wrong is the difference between a chapter being marked read and
// the tracker never updating.

import Foundation

enum MangaProgress {

    /// Percent at which a chapter counts as read; mirrors `Chapter.finishedThreshold`.
    static let threshold: Double = 95

    struct Update: Equatable {
        /// 0–100, kind-agnostic progress stored on the chapter.
        let progress: Double
        let lastPageRead: Int
        let pagesLeft: Int
        /// Whether this page turn completes the chapter.
        let finished: Bool
    }

    /// State after the reader shows `pageIndex` (0-based) of `pageCount`.
    static func update(pageIndex: Int, pageCount: Int) -> Update? {
        // If the runtime reports a fault, do not replace a real saved reading
        // position with fabricated zero progress.
        BloodReading.mangaPosition(page: pageIndex, count: pageCount, threshold: threshold)
    }
}
