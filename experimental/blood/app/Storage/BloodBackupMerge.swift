#if LNREADER_BLOOD
import Foundation
import LNReaderBlood

enum BloodBackupMerge {
    typealias Mark = lnreader_persistence_BackupMark

    /// Existing Swift String keys preserve Unicode canonical equivalence. Book
    /// identity was resolved by the native restore, so same-number scanlator
    /// releases remain distinct whenever their original chapter URLs differ.
    static func marks(for parts: [LibraryBackup.Part], existing: [String: Chapter]) throws -> [Mark] {
        guard !parts.isEmpty else { return [] }
        var local: [Mark] = []
        var saved: [Mark] = []
        local.reserveCapacity(parts.count)
        saved.reserveCapacity(parts.count)
        for part in parts {
            if let old = existing[part.url] {
                local.append(Mark(progress: old.progress, paragraph: Int64(old.paragraphIndex ?? 0),
                                  page: Int64(old.lastPageRead), pages_left: Int64(old.pagesLeft),
                                  has_paragraph: old.paragraphIndex == nil ? 0 : 1,
                                  read: old.read ? 1 : 0, bookmark: old.bookmark ? 1 : 0, present: 1))
            } else {
                local.append(Mark()) // Distinct from a real chapter saved on page zero.
            }
            saved.append(Mark(progress: part.progress, paragraph: Int64(part.paragraph ?? 0),
                              page: Int64(part.page), pages_left: Int64(part.pagesLeft),
                              has_paragraph: part.paragraph == nil ? 0 : 1,
                              read: part.read ? 1 : 0, bookmark: part.bookmark ? 1 : 0, present: 1))
        }
        var result = [Mark](repeating: Mark(), count: parts.count)
        let valid = BloodRuntime.withCore {
            local.withUnsafeBufferPointer { local in
                saved.withUnsafeBufferPointer { saved in
                    result.withUnsafeMutableBufferPointer { out in
                        let status = lnr_blood_merge_backup_marks(local.baseAddress, local.count, saved.baseAddress, saved.count,
                                                                  out.baseAddress, out.count)
                        let trap = blood_last_trap_code()
                        return trap == 0 && status == 0
                    }
                }
            }
        }
        guard valid else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }
}
#endif
