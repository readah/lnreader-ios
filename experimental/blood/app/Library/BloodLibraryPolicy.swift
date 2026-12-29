// Only the isolated Blood target compiles this file. The app continues to own
// its models, locale-sensitive collation, URLs, and source requests. Blood
// receives plain facts and returns indices into caller-owned arrays.
import Foundation
import LNReaderBlood

enum BloodLibraryPolicy {
    static func filter<T>(_ items: [T], by filter: LibraryFilter, facts: (T) -> LibraryFilterFacts) -> [T] {
        let states = [filter.downloaded, filter.unread, filter.newChapters, filter.started, filter.completed, filter.tracked]
        var required: UInt8 = 0, excluded: UInt8 = 0
        for (bit, state) in states.enumerated() {
            switch state {
            case .include: required |= 1 << bit
            case .exclude: excluded |= 1 << bit
            case .off: break
            }
        }
        let tags: [UInt8] = items.map {
            let f = facts($0)
            return (f.hasDownloads ? 1 : 0) | (f.hasUnread ? 2 : 0) | (f.newChapters > 0 ? 4 : 0)
                | (f.isStarted ? 8 : 0) | (f.isCompleted ? 16 : 0) | (f.isTracked ? 32 : 0)
        }
        var indices = [UInt64](repeating: 0, count: tags.count)
        var count: UInt64 = 0
        let ok = BloodRuntime.withCore {
            tags.withUnsafeBufferPointer { input in
                indices.withUnsafeMutableBufferPointer { out in
                    let status = lnr_blood_library_filter(input.baseAddress, input.count, required, excluded,
                                                          out.baseAddress, out.count, &count)
                    return blood_last_trap_code() == 0 && status == 0
                }
            }
        }
        if ok, count <= UInt64(indices.count) {
            let accepted = indices.prefix(Int(count))
            if accepted.allSatisfy({ $0 < UInt64(items.count) }) {
                return accepted.map { items[Int($0)] }
            }
        }
        return items.filter { filter.matches(facts($0)) }
    }

    /// Returns nil for a non-finite date or a failed call; use the host's
    /// established comparison in that case. Missing dates keep their exact
    /// Foundation sentinel, independent of the "empty last" option.
    static func sort<T>(_ keyed: [(item: T, facts: LibrarySortFacts)], by sort: LibrarySort) -> [T]? {
        guard sort.order != .alphabetical else { return nil } // Locale-aware ICU is a host facility.
        var ranks: [lnreader_core_LibraryRank] = []
        ranks.reserveCapacity(keyed.count)
        for row in keyed {
            let f = row.facts
            let key: UInt64
            switch sort.order {
            case .unread: key = integerRank(f.unread)
            case .totalChapters: key = integerRank(f.total)
            default:
                let date: Date?
                switch sort.order {
                case .dateAdded: date = f.dateAdded
                case .lastRead: date = f.lastReadAt
                case .lastUpdated: date = f.lastChecked
                case .latestChapter: date = f.latestUpload
                case .chapterFetched: date = f.latestFetch
                default: return nil
                }
                let value = (date ?? Date.distantPast).timeIntervalSinceReferenceDate
                guard value.isFinite else { return nil }
                let bits = (value == 0 ? 0.0 : value).bitPattern
                key = value < 0 ? ~bits : bits ^ (1 << 63)
            }
            ranks.append(.init(key: key, empty: f.isEmpty(for: sort.order) ? 1 : 0))
        }
        let emptyLast = sort.emptyLast && sort.order.supportsEmptyLast
        var indices = [UInt64](repeating: 0, count: ranks.count)
        let ok = BloodRuntime.withCore {
            ranks.withUnsafeBufferPointer { input in
                indices.withUnsafeMutableBufferPointer { out in
                    let status = lnr_blood_library_sort(input.baseAddress, input.count,
                                                        sort.direction.isAscending ? 1 : 0, emptyLast ? 1 : 0,
                                                        out.baseAddress, out.count)
                    return blood_last_trap_code() == 0 && status == 0
                }
            }
        }
        guard ok, indices.allSatisfy({ $0 < UInt64(keyed.count) }) else { return nil }

        // Blood's numeric groups are stable. Pay for ICU only *within* tied
        // groups, including ties on which the selected direction is descending.
        var start = 0
        while start < indices.count {
            let first = ranks[Int(indices[start])]
            var end = start + 1
            while end < indices.count {
                let other = ranks[Int(indices[end])]
                guard other.key == first.key, !emptyLast || other.empty == first.empty else { break }
                end += 1
            }
            if end > start + 1 {
                indices[start..<end].sort {
                    keyed[Int($0)].facts.title.localizedStandardCompare(keyed[Int($1)].facts.title) == .orderedAscending
                }
            }
            start = end
        }
        return indices.map { keyed[Int($0)].item }
    }

    private static func integerRank(_ n: Int) -> UInt64 {
        UInt64(bitPattern: Int64(n)) ^ (1 << 63)
    }
}
