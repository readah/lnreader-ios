// Synchronous value-only decisions. No host objects, page bytes or URLs cross
// this boundary, and no result is used until its thread-local trap is checked.
import LNReaderBlood

enum BloodReading {
    /// Native URL identity is authoritative; the caller has matched the row on
    /// a validated page, not an index in a possibly discontiguous local list.
    static func directoryStep(offset: Int, count: Int, index: Int,
                              total: Int, direction: Int) -> ChapterDirectoryStep {
        guard offset >= 0, count >= 0, total >= 0, index >= 0,
              let delta = Int8(exactly: direction) else { return .stale }
        return BloodRuntime.withCore {
            var target: UInt64 = 0
            let status = lnr_blood_reader_step(UInt64(offset), UInt64(count), UInt64(index),
                                               UInt64(total), delta, &target)
            let trap = blood_last_trap_code()
            guard trap == 0, let position = Int(exactly: target) else { return .stale }
            switch status {
            case 0: return .chapter(position)
            case 2: return .end(position: position)
            default: return .stale
            }
        }
    }

    static func novelPosition(previous: Double, wasRead: Bool, paragraph: Int,
                              percent: Int, incognito: Bool, threshold: Int)
        -> (progress: Double, paragraph: Int, read: Bool)? {
        BloodRuntime.withCore {
            var result = lnreader_reader_NovelPosition()
            let status = lnr_blood_novel_progress(
                previous, wasRead ? 1 : 0, Int64(paragraph), Int64(percent),
                incognito ? 1 : 0, Int64(threshold), &result)
            let trap = blood_last_trap_code()
            guard status == 0, trap == 0 else { return nil }
            return (result.progress, Int(result.paragraph), result.read == 1)
        }
    }

    static func mangaPosition(page: Int, count: Int, threshold: Double) -> MangaProgress.Update? {
        BloodRuntime.withCore {
            var result = lnreader_reader_MangaPosition()
            let status = lnr_blood_manga_progress(Int64(page), Int64(count), threshold, &result)
            let trap = blood_last_trap_code()
            guard status == 0, trap == 0 else { return nil }
            return .init(progress: result.progress, lastPageRead: Int(result.last_page),
                         pagesLeft: Int(result.pages_left), finished: result.finished == 1)
        }
    }

    static func prefetchOrder(current: Int, count: Int, ahead: Int, behind: Int) -> [Int]? {
        guard count > 0 else { return [] }
        // The schedule never exceeds either this chapter or its requested
        // lookaround. Allocate for eight in the default configuration, not an
        // entire chapter, even if it contains thousands of panels.
        let forwardCapacity = min(max(ahead, 0), count - 1)
        let backCapacity = min(max(min(ahead, behind), 0), count - 1 - forwardCapacity)
        var slots = [Int64](repeating: 0, count: 1 + forwardCapacity + backCapacity)
        return BloodRuntime.withCore {
            var written: UInt64 = 0
            let status = slots.withUnsafeMutableBufferPointer { buffer in
                lnr_blood_page_prefetch(Int64(current), Int64(count), Int64(ahead), Int64(behind),
                                        buffer.baseAddress, buffer.count, &written)
            }
            let trap = blood_last_trap_code()
            guard status == 0, trap == 0, written <= UInt64(slots.count) else { return nil }
            let order = slots.prefix(Int(written))
            guard order.allSatisfy({ $0 >= 0 && $0 < Int64(count) }) else { return nil }
            return order.map { Int($0) }
        }
    }
}
