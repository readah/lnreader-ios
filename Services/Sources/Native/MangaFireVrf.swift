// MangaFireVrf.swift - MangaFire's v2 public client protocol, as ported from
// keiyoushi/extensions-source src/all/mangafire/VrfSigner.kt (d39460e).
//
// The site's public JavaScript imports the signing and response keys when it boots.
// Discover that configuration using WebKit, cache it in memory, and use the site's
// current protocol. No hardcoded stale tables, persistence, or external key service.

import Foundation
import CryptoKit
import Compression

actor MangaFireVrf {
    struct Keys: Equatable, Sendable {
        let prefix: String
        let sign: Data
        let data: Data

        init(prefix: String, sign: String, data: String) throws {
            guard !prefix.isEmpty, prefix.count < 128,
                  let signingKey = Self.hex(sign), !signingKey.isEmpty,
                  let dataKey = Self.hex(data), [16, 24, 32].contains(dataKey.count) else {
                throw SourceError.parseFailed("Invalid MangaFire client configuration")
            }
            self.prefix = prefix
            self.sign = signingKey
            self.data = dataKey
        }

        private static func hex(_ value: String) -> Data? {
            let chars = Array(value.utf8)
            guard chars.count.isMultiple(of: 2), chars.count <= 512 else { return nil }
            var bytes = Data()
            for index in stride(from: 0, to: chars.count, by: 2) {
                guard let pair = String(bytes: chars[index...index+1], encoding: .utf8),
                      let byte = UInt8(pair, radix: 16) else { return nil }
                bytes.append(byte)
            }
            return bytes
        }
    }

    // Advance the HTTP Date using elapsed time so device clock changes cannot shift periods.
    private var serverClock: (epoch: TimeInterval, uptime: TimeInterval)?

    private func updateClock(_ response: HTTPResponse) {
        guard let header = response.header("Date") else { return }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: header) {
            serverClock = (date.timeIntervalSince1970, ProcessInfo.processInfo.systemUptime)
        }
    }

    private var keys: Keys?
    private var pending: Task<Keys, Error>?

    func request(site: SiteClient, path: String, params: [(String, String)]) async throws -> Data {
        let target = Self.target(path: path, params: params)
        let first = try await configuration(site: site)
        do {
            return try await send(site: site, target: target, keys: first)
        } catch HTTPError.badStatus(let code, _) where code == 403 {
            // The shared HTTP client deliberately doesn't expose a non-success response body.
            // A plain 403 can mean a retired configuration; refresh once, not in a retry loop.
            // Cloudflare challenges are a different error and are not intercepted here.
            if keys == first { keys = nil }
            let fresh = try await configuration(site: site)
            return try await send(site: site, target: target, keys: fresh)
        }
    }

    private func configuration(site: SiteClient) async throws -> Keys {
        if let keys { return keys }
        if let pending { return try await pending.value }
        let task = Task { try await self.readConfiguration(site: site) }
        pending = task
        defer { pending = nil }
        let loaded = try await task.value
        keys = loaded
        return loaded
    }

    private func send(site: SiteClient, target: String, keys: Keys) async throws -> Data {
        let now = serverClock.map { $0.epoch + (ProcessInfo.processInfo.systemUptime - $0.uptime) }
            ?? Date().timeIntervalSince1970
        let vrf = Self.signature(target: target, keys: keys, epochSeconds: Int64(now))
        let separator = target.contains("?") ? "&" : "?"
        let response = try await site.send(target + separator + "vrf=" + vrf, headers: [
            "X-Requested-With": "XMLHttpRequest"
        ])
        updateClock(response)
        guard response.header("x-enc") == "1" else { return response.data }
        return try Self.decodeEncrypted(response.data, keys: keys)
    }

    /// One canonical request target; sign exactly the bytes sent on the wire, including /api/v2.
    static func target(path: String, params: [(String, String)]) -> String {
        let query = params.map { "\(escape($0.0))=\(escape($0.1))" }.joined(separator: "&")
        return path + (query.isEmpty ? "" : "?" + query)
    }

    static func signature(target: String, keys: Keys, epochSeconds: Int64 = Int64(Date().timeIntervalSince1970)) -> String {
        let period = String(epochSeconds / 600, radix: 36)
        let input = Data("\(period)\n\(target)".utf8)
        let mac = HMAC<SHA256>.authenticationCode(for: input, using: SymmetricKey(data: keys.sign))
        let encoded = Data(mac).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
        return "\(keys.prefix).\(period).\(encoded.prefix(16))"
    }

    /// Wire response: 12-byte nonce, ciphertext, then 16-byte GCM authentication tag.
    /// The authenticated plaintext is a raw DEFLATE stream.
    static func decodeEncrypted(_ bytes: Data, keys: Keys) throws -> Data {
        guard bytes.count > 28 else { throw SourceError.parseFailed("Truncated encrypted MangaFire response") }
        let nonce = try AES.GCM.Nonce(data: bytes.prefix(12))
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: bytes.dropFirst(12).dropLast(16), tag: bytes.suffix(16))
        let compressed = try AES.GCM.open(box, using: SymmetricKey(data: keys.data))
        return try inflate(compressed)
    }

    private static func inflate(_ compressed: Data) throws -> Data {
        // COMPRESSION_ZLIB is raw DEFLATE, as in EpubExporter. Grow only if necessary;
        // a damaged/decompression-bomb response cannot allocate unlimited memory.
        let maximum = 32 * 1024 * 1024
        guard !compressed.isEmpty, compressed.count <= maximum else {
            throw SourceError.parseFailed("Invalid compressed MangaFire response")
        }
        var capacity = min(maximum, max(4096, compressed.count * 3))
        while true {
            var output = [UInt8](repeating: 0, count: capacity)
            let count = compressed.withUnsafeBytes { raw -> Int in
                guard let source = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(&output, capacity, source, compressed.count, nil, COMPRESSION_ZLIB)
            }
            if count > 0, count < capacity { return Data(output.prefix(count)) }
            guard capacity < maximum else {
                throw SourceError.parseFailed("Invalid or oversized MangaFire response")
            }
            capacity = min(maximum, capacity * 2)
        }
    }

    private func readConfiguration(site: SiteClient) async throws -> Keys {
        // Read only the module URL selected by the public website, never an arbitrary caller URL.
        let response = try await site.send("/", headers: ["Accept": "text/html"])
        updateClock(response)
        let home = response.text
        let pattern = try NSRegularExpression(pattern: #"https:[^"\s<>]+/polyfill-[^"\s<>]+\.js"#)
        guard let match = pattern.firstMatch(in: home, range: NSRange(home.startIndex..., in: home)),
              let range = Range(match.range, in: home) else {
            throw SourceError.parseFailed("MangaFire client module not found")
        }
        let module = String(home[range])
        guard let url = URL(string: module), url.scheme == "https", url.host() != nil,
              let literal = try? JSONEncoder().encode(module),
              let encoded = String(data: literal, encoding: .utf8) else {
            throw SourceError.parseFailed("MangaFire client module URL is invalid")
        }

        // Match the upstream module initialization. This is the normal client-side configuration
        // distributed by the website; do not attempt to solve a site verification challenge.
        let html = """
        <!doctype html><meta charset="utf-8"><script type="module">
        try {
            const keys = {};
            const original = SubtleCrypto.prototype.importKey;
            SubtleCrypto.prototype.importKey = function(format, key, algorithm) {
                const name = algorithm.name ?? algorithm;
                if (name === "HMAC" || name === "AES-GCM") {
                    const bytes = ArrayBuffer.isView(key)
                        ? new Uint8Array(key.buffer, key.byteOffset, key.byteLength) : new Uint8Array(key);
                    keys[name] = Array.from(bytes, byte => byte.toString(16).padStart(2, "0")).join("");
                }
                return original.apply(this, arguments);
            };
            const site = await import(\(encoded));
            const sign = Object.values(site).find(value => typeof value === "function" && value.length === 2);
            if (!sign) throw new Error("Missing signing function");
            const { url } = await sign({ url: location.origin + "/api/v2/me" }, config => config.url);
            const prefix = new URL(url).searchParams.get("vrf").split(".")[0];
            window.__lnrPost(JSON.stringify({prefix, sign: keys.HMAC, data: keys["AES-GCM"]}));
        } catch (_) {
            window.__lnrPost(JSON.stringify({error: true}));
        }
        </script>
        """
        let result = try await WebViewCapture.capture(WebViewCaptureOptions(
            url: site.baseURL + "/", html: html, timeoutMs: 20_000
        ))
        struct Config: Decodable { let prefix: String; let sign: String; let data: String }
        guard let config = try? JSONDecoder().decode(Config.self, from: Data(result.utf8)) else {
            throw SourceError.parseFailed("MangaFire client configuration could not be loaded")
        }
        return try Keys(prefix: config.prefix, sign: config.sign, data: config.data)
    }

    private static func escape(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        // Use RFC 3986 unreserved ASCII only; percent encoding must match URL's wire form.
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}
