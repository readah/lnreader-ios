#if LNREADER_BLOOD
import Foundation
import LNReaderBlood

/// Apple computes the user's local day and localizes its label. Blood lays out
/// the real query in day/run order. No SwiftData model, stored ID or date is
/// rewritten. Tokens are interned, not hashes (two titles may share a URL).
enum BloodReadingFeed {
    private typealias Slot = lnreader_jobs_ReadingFeedSlot
    private typealias Key = lnreader_jobs_ReadingFeedKey

    private static func visit<Item, ID: Hashable>(
        _ items: [Item], date: (Item) -> Date?, book: (Item) -> ID?,
        row: (Item, String?, Bool) -> Void
    ) -> Bool {
        guard !items.isEmpty else { return true }
        let calendar = Calendar.current
        var tokens: [ID: UInt64] = [:]
        let keys = items.map { item -> Key in
            let date = date(item).map { calendar.startOfDay(for: $0) }
            let token: UInt64
            if let id = book(item) {
                if let existing = tokens[id] { token = existing } else {
                    token = UInt64(tokens.count) + 1
                    tokens[id] = token
                }
            } else { token = 0 }
            return Key(day: date?.timeIntervalSinceReferenceDate ?? 0, entry: token, dated: date == nil ? 0 : 1)
        }
        var slots = [Slot](repeating: Slot(), count: items.count)
        let valid = BloodRuntime.withCore {
            keys.withUnsafeBufferPointer { keys in
                slots.withUnsafeMutableBufferPointer { slots in
                    let status = lnr_blood_feed_layout(keys.baseAddress, keys.count, slots.baseAddress, slots.count)
                    let trap = blood_last_trap_code()
                    return trap == 0 && status == 0
                }
            }
        }
        guard valid, slots.first?.starts_day == 1 else { return false }
        for slot in slots {
            guard slot.index < UInt64(items.count) else { return false }
            let index = Int(slot.index)
            let key = keys[index]
            let label: String?
            if slot.starts_day == 1 {
                label = key.dated == 0 ? "Unknown" : Date(timeIntervalSinceReferenceDate: key.day).daySectionTitle
            } else { label = nil }
            row(items[index], label, slot.starts_run == 1)
        }
        return true
    }

    static func history(_ items: [History]) -> [(key: String, items: [HistoryRun])]? {
        var sections: [(key: String, items: [HistoryRun])] = []
        var run: [History] = []
        let valid = visit(items, date: { $0.lastRead }, book: { $0.chapter?.entry?.persistentModelID }) { item, label, startsRun in
            if startsRun, !run.isEmpty {
                sections[sections.count - 1].items.append(HistoryRun(items: run))
                run = []
            }
            if let label { sections.append((label, [])) }
            run.append(item)
        }
        guard valid else { return nil }
        if !run.isEmpty { sections[sections.count - 1].items.append(HistoryRun(items: run)) }
        return sections
    }

    static func updates(_ items: [Chapter]) -> [(key: String, items: [Chapter])]? {
        var sections: [(key: String, items: [Chapter])] = []
        let valid = visit(items, date: { $0.dateFetch }, book: { _ -> Int? in nil }) { item, label, _ in
            if let label { sections.append((label, [])) }
            sections[sections.count - 1].items.append(item)
        }
        return valid ? sections : nil
    }
}
#endif
