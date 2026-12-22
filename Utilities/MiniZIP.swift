import Compression
import Foundation
import zlib

/// Single-disk OCF ZIP (stored / raw DEFLATE). Validate the directory before
/// allocating member buffers; never treat a partly parsed archive as success.
final class MiniZIP {
    enum Failure: LocalizedError {
        case invalid, limit, unsupported, path
        var errorDescription: String? {
            switch self {
            case .invalid: return "The EPUB archive is incomplete or damaged."
            case .limit: return "This EPUB exceeds the supported import size or file-count limit."
            case .unsupported: return "This EPUB uses an unsupported ZIP format or encrypted files. Choose a DRM-free EPUB."
            case .path: return "This EPUB contains an invalid or conflicting file path."
            }
        }
    }
    static let archiveLimit = 512 * 1024 * 1024
    static let memberLimit = 64 * 1024 * 1024
    static let expandedLimit = 1024 * 1024 * 1024
    static let countLimit = 32_000

    struct Entry {
        let range: Range<Int>
        let method: UInt16
        let size: Int
        let crc: UInt32
    }

    private let data: Data
    private(set) var entries: [String: Entry] = [:]

    convenience init?(data: Data) {
        do { try self.init(validating: data) } catch { return nil }
    }

    init(validating data: Data) throws {
        guard data.count <= Self.archiveLimit else { throw Failure.limit }
        self.data = data
        let size = data.count
        guard size >= 22 else { throw Failure.invalid }
        let start = max(0, size - 65_535 - 22)
        guard let end = stride(from: size - 22, through: start, by: -1).first(where: {
            data.u32($0) == 0x06054b50 && $0 + 22 + Int(data.u16($0 + 20)) == size
        }) else { throw Failure.invalid }
        let count = Int(data.u16(end + 10)), directory = Int(data.u32(end + 16))
        guard data.u16(end + 4) == 0, data.u16(end + 6) == 0,
              Int(data.u16(end + 8)) == count, count != 65_535 else { throw Failure.unsupported }
        guard count > 0, directory + Int(data.u32(end + 12)) == end else { throw Failure.invalid }
        guard count <= Self.countLimit else { throw Failure.limit }

        var pos = directory, expanded = 0
        for _ in 0..<count {
            guard pos + 46 <= end, data.u32(pos) == 0x02014b50 else { throw Failure.invalid }
            let flags = data.u16(pos + 8), method = data.u16(pos + 10)
            let compressed = Int(data.u32(pos + 20)), plain = Int(data.u32(pos + 24))
            let nameStart = pos + 46, nameEnd = nameStart + Int(data.u16(pos + 28))
            let next = nameEnd + Int(data.u16(pos + 30)) + Int(data.u16(pos + 32))
            let local = Int(data.u32(pos + 42)), mode = data.u32(pos + 38) >> 16
            guard flags & 0x0041 == 0, method == 0 || method == 8,
                  data.u16(pos + 34) == 0 else { throw Failure.unsupported }
            let creator = data.u16(pos + 4) >> 8
            if creator == 3 || creator == 19 {
                guard [0, 0x4000, 0x8000].contains(mode & 0xf000) else { throw Failure.path }
            }
            expanded += plain
            guard plain <= Self.memberLimit, expanded <= Self.expandedLimit else { throw Failure.limit }
            guard next <= end, nameEnd > nameStart, nameEnd - nameStart <= 4096,
                  let name = String(data: data[nameStart..<nameEnd], encoding: .utf8),
                  Self.validMember(name), entries[name] == nil else { throw Failure.path }
            guard local + 30 <= directory, data.u32(local) == 0x04034b50,
                  data.u16(local + 6) == flags, data.u16(local + 8) == method,
                  Int(data.u16(local + 26)) == nameEnd - nameStart else { throw Failure.invalid }
            let localName = local + 30, localNameEnd = localName + nameEnd - nameStart
            let from = localNameEnd + Int(data.u16(local + 28)), to = from + compressed
            guard to <= directory, data[localName..<localNameEnd].elementsEqual(data[nameStart..<nameEnd]),
                  method != 0 || compressed == plain, !name.hasSuffix("/") || plain == 0 else { throw Failure.invalid }
            entries[name] = Entry(range: from..<to, method: method, size: plain, crc: data.u32(pos + 16))
            pos = next
        }
        guard pos == end else { throw Failure.invalid }
    }

    static func validMember(_ name: String) -> Bool {
        let raw = name.hasSuffix("/") ? String(name.dropLast()) : name
        let parts = raw.split(separator: "/", omittingEmptySubsequences: false)
        return !raw.isEmpty && raw.utf8.count <= 4096 && !raw.contains("\\") && !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            && !(parts.first?.contains(":") ?? true)
            && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }
    }

    func fileData(for path: String) -> Data? {
        guard let member = entries[path] else { return nil }
        let bytes: Data
        if member.method == 0 {
            bytes = data.subdata(in: member.range)
        } else {
            // One byte of headroom detects output beyond the declared size.
            var result = Data(count: member.size + 1)
            let decoded = result.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                data.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                    compression_decode_buffer(out.bindMemory(to: UInt8.self).baseAddress!, out.count,
                        input.bindMemory(to: UInt8.self).baseAddress!.advanced(by: member.range.lowerBound),
                        member.range.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard decoded == member.size else { return nil }
            result.removeLast()
            bytes = result
        }
        let crc = bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            UInt32(crc32(0, raw.bindMemory(to: Bytef.self).baseAddress, uInt(raw.count)))
        }
        return crc == member.crc ? bytes : nil
    }
}

private extension Data {
    func u16(_ i: Int) -> UInt16 { UInt16(self[i]) | UInt16(self[i + 1]) << 8 }
    func u32(_ i: Int) -> UInt32 { UInt32(u16(i)) | UInt32(u16(i + 2)) << 16 }
}
