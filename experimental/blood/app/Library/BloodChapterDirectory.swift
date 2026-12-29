// Portable directory decisions from Blood. No SwiftData, views or library
// sorting types required, so every source fixture can exercise this boundary.
import Foundation
import LNReaderBlood

enum BloodChapterDirectory {
    /// A public provider's one-shot directory has no absolute ordinals yet.
    /// Apply Blood's permutation to the original records, never to their URLs.
    static func directory(_ rows: [SourceChapter]) throws -> [SourceChapter] {
        let records = rows.map { BloodChapterOrdering.Input(path: $0.url, number: $0.chapterNumber, uploaded: $0.dateUpload) }
        return try BloodChapterOrdering.permutation(for: records).map { rows[$0] }
    }

    static func window(total: Int, position: Int, newestFirst: Bool) throws -> Range<Int> {
        guard total >= 0, position >= 0 else { throw SourceError.parseFailed("Invalid chapter directory position") }
        var out = lnreader_core_FeedSpan()
        let ok = BloodRuntime.withCore {
            let status = lnr_blood_chapter_window(UInt64(total), UInt64(position), newestFirst ? 1 : 0, &out)
            return blood_last_trap_code() == 0 && status == 0
        }
        guard ok, out.start <= out.end, out.end <= UInt64(total) else {
            throw SourceError.parseFailed("Couldn't read the chapter window")
        }
        return Int(out.start)..<Int(out.end)
    }

    /// A checked gap, stale total, or trap cannot expand the on-screen feed.
    static func including(_ page: Range<Int>, in span: ChapterFeedSpan) -> Range<Int>? {
        guard page.lowerBound >= 0, page.upperBound <= span.total else { return nil }
        var current = raw(span.range, total: span.total)
        var addition = raw(page, total: span.total)
        var out = lnreader_core_FeedSpan()
        let ok = BloodRuntime.withCore {
            let status = lnr_blood_feed_include(&current, &addition, &out)
            return blood_last_trap_code() == 0 && status == 0
        }
        return ok && out.start <= out.end && out.end <= UInt64(span.total) ? Int(out.start)..<Int(out.end) : nil
    }

    static func resized(_ span: ChapterFeedSpan, to total: Int) -> Range<Int>? {
        var current = raw(span.range, total: span.total)
        var out = lnreader_core_FeedSpan()
        let ok = BloodRuntime.withCore {
            let status = lnr_blood_feed_resize(&current, UInt64(total), &out)
            return blood_last_trap_code() == 0 && status == 0
        }
        return ok && out.start <= out.end && out.end <= UInt64(total) ? Int(out.start)..<Int(out.end) : nil
    }

    static func adjacent(_ span: ChapterFeedSpan, ascending: Bool) -> Int? {
        var current = raw(span.range, total: span.total)
        var position: UInt64 = .max
        let ok = BloodRuntime.withCore {
            let status = lnr_blood_feed_next(&current, ascending ? 1 : 0, &position)
            return blood_last_trap_code() == 0 && status == 0
        }
        return ok && position < UInt64(span.total) ? Int(position) : nil
    }

    private static func raw(_ range: Range<Int>, total: Int) -> lnreader_core_FeedSpan {
        .init(total: UInt64(total), start: UInt64(range.lowerBound), end: UInt64(range.upperBound))
    }
}
