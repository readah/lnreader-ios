#if LNREADER_BLOOD
import LNReaderBlood

/// Ordinary public listing requests only. The native SourceManager, HTTP client,
/// source identities, HTML parser, chapter reader and credentials are unchanged.
enum BloodCatalogRoutes {
    enum Mode: UInt8 { case mangaPillSearch, novGoPopular, novGoLatest, novGoSearch }

    static func path(_ mode: Mode, page: Int, query: String = "",
                     type: String = "", status: String = "") -> String? {
        guard page > 0 else { return nil }
        let format: UInt8 = switch type {
        case "manga": 1; case "one-shot": 2; case "manhua": 3; case "oel": 4; case "doujinshi": 5
        default: 0
        }
        let publication: UInt8 = switch status {
        case "publishing": 1; case "finished": 2; case "on hiatus": 3; case "discontinued": 4
        default: 0
        }
        return BloodRuntime.withCore {
            let input = Array(query.utf8)
            return input.withUnsafeBufferPointer { text in
                func fill(_ bytes: UnsafeMutableBufferPointer<UInt8>, needed: inout UInt64) -> UInt32? {
                    let code = lnr_blood_catalog_request_path(mode.rawValue, UInt64(page), text.baseAddress, text.count,
                                                             format, publication, bytes.baseAddress, bytes.count, &needed)
                    guard blood_last_trap_code() == 0 else { return nil }
                    return code
                }
                var required: UInt64 = 0
                // Returned length counts UTF-8 bytes, not Swift Character count.
                guard fill(.init(start: nil, count: 0), needed: &required) == 3,
                      let count = Int(exactly: required), count > 0 else {
                    return nil
                }
                var bytes = [UInt8](repeating: 0, count: count)
                let code = bytes.withUnsafeMutableBufferPointer { fill($0, needed: &required) }
                guard code == 0, required == UInt64(count),
                      let path = String(validating: bytes, as: UTF8.self) else {
                    return nil
                }
                return path
            }
        }
    }
}
#endif
