// Host adapter for the authoritative Blood chapter ordering policy.
import Foundation
import LNReaderBlood

enum BloodChapterOrdering {
    struct Input {
        let path: String
        let number: Double
        let uploaded: Date?
    }

    enum BridgeError: Error {
        case wrongVersion
        case trap(Int32)
        case failed(UInt32)
        case invalidPermutation
    }

    /// Direction-only: do not deduplicate, skip invalid paths, or collapse
    /// ordinal gaps. The caller decides what to do with its original rows.
    static func isNewestFirst(for chapters: [Input]) throws -> Bool {
        let records = chapters.map { chapter in
            lnreader_core_OrderRow(start: 0, length: 0, number: chapter.number,
                                   uploaded: chapter.uploaded?.timeIntervalSince1970 ?? 0,
                                   has_upload: chapter.uploaded == nil ? 0 : 1)
        }
        return try BloodRuntime.withCore {
            var reversed: UInt8 = 0
            let status = records.withUnsafeBufferPointer {
                lnr_blood_chapter_direction($0.baseAddress, $0.count, &reversed)
            }
            let trap = blood_last_trap_code()
            guard trap == 0 else { throw BridgeError.trap(trap) }
            guard status == 0, reversed <= 1 else { throw BridgeError.failed(status) }
            return reversed == 1
        }
    }

    /// Apply the permutation to *original* SourceChapter values at the call site.
    /// Foundation String compares canonical Unicode equivalents as equal, while Blood
    /// str compares bytes. NFC is for comparison ONLY: don't send it to a provider or
    /// rewrite the path in a saved library, query, anchor, or backup.
    static func permutation(for chapters: [Input]) throws -> [Int] {
        var keyBytes: [UInt8] = []
        var records: [lnreader_core_OrderRow] = []
        records.reserveCapacity(chapters.count)
        for chapter in chapters {
            let start = keyBytes.count
            keyBytes.append(contentsOf: chapter.path.precomposedStringWithCanonicalMapping.utf8)
            records.append(lnreader_core_OrderRow(
                start: UInt64(start), length: UInt64(keyBytes.count - start), number: chapter.number,
                uploaded: chapter.uploaded?.timeIntervalSince1970 ?? 0, has_upload: chapter.uploaded == nil ? 0 : 1
            ))
        }

        return try BloodRuntime.withCore {
            let version = lnr_blood_abi_version()
            let versionTrap = blood_last_trap_code()
            guard versionTrap == 0 else { throw BridgeError.trap(versionTrap) }
            guard version == 1 else { throw BridgeError.wrongVersion }

            var needed: UInt64 = 0
            var indices = [UInt64](repeating: 0, count: chapters.count)
            let status = keyBytes.withUnsafeBufferPointer { bytes in
                records.withUnsafeBufferPointer { rows in
                    indices.withUnsafeMutableBufferPointer { output in
                        lnr_blood_normalize_chapters(bytes.baseAddress, bytes.count, rows.baseAddress, rows.count,
                                                    output.baseAddress, output.count, &needed)
                    }
                }
            }
            let trap = blood_last_trap_code()
            guard trap == 0 else { throw BridgeError.trap(trap) }
            guard status == 0 else { throw BridgeError.failed(status) }
            guard needed <= UInt64(indices.count) else { throw BridgeError.invalidPermutation }
            return try indices.prefix(Int(needed)).map { index in
                guard index < UInt64(chapters.count) else { throw BridgeError.invalidPermutation }
                return Int(index)
            }
        }
    }
}
