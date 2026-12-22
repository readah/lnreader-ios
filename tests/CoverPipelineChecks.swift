// Exercise the loader used by CustomAsyncImage and CoverTint with real ImageIO,
// an isolated Caches directory, synthetic images and a counting transport.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

private actor Transport {
    let bytes: Data
    var calls = 0
    var cancelled = 0
    init(_ bytes: Data) { self.bytes = bytes }

    func read(_ url: URL) async throws -> Data {
        calls += 1
        if url.path == "/cancel" && calls == 1 {
            do { try await Task.sleep(for: .seconds(8)) }
            catch { cancelled += 1; throw error }
        } else {
            try await Task.sleep(for: .milliseconds(30))
        }
        return bytes
    }
}

@main
struct CoverPipelineChecks {
    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pixels = CGContext(data: nil, width: 400, height: 600, bitsPerComponent: 8,
                               bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        pixels.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1))
        pixels.fill(CGRect(x: 0, y: 0, width: 400, height: 600))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, pixels.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(dest))
        let bytes = out as Data
        let host = "https://\(UUID().uuidString).invalid"
        let url = URL(string: host + "/cover")!
        let disk = CoverDiskCache(directory: dir)
        let transport = Transport(bytes)
        let loader = CoverPipeline(disk: disk, fetch: { try await transport.read($0) })

        // A grid revisits the same book while the hero and blurred backing mount.
        let sizes = [100, 200, 300]
        let widths = try await withThrowingTaskGroup(of: (Int, Int).self) { group in
            for i in 0..<24 {
                let size = sizes[i % sizes.count]
                group.addTask {
                    let img = try await loader.image(for: url, maxPixelSize: size)
                    return (size, Int(img.size.height))
                }
            }
            var outputs: [(Int, Int)] = []
            for try await r in group { outputs.append(r) }
            return outputs
        }
        precondition(widths.count == 24 && widths.allSatisfy { $0.0 == $0.1 })
        let requests = await transport.calls
        precondition(requests == 1)
        precondition(disk.read(url)?.data == bytes)

        // First hero frame is the already-drawn poster; the larger independent
        // decode later takes precedence. Never borrow art from another URL/role.
        let thumb = try await loader.image(for: url, maxPixelSize: CoverDecode.defaultMaxPixelSize)
        let heroSize = CoverDecode.heroMaxPixelSize
        precondition(ImageCache.displayImage(for: url, maxPixelSize: heroSize) === thumb)
        precondition(ImageCache.cached(url, maxPixelSize: heroSize) == nil)
        let different = URL(string: host + "/other-book")!
        precondition(ImageCache.displayImage(for: different, maxPixelSize: heroSize) == nil)
        precondition(ImageCache.displayImage(for: url, maxPixelSize: 320) == nil)
        let hero = try await loader.image(for: url, maxPixelSize: heroSize)
        precondition(ImageCache.displayImage(for: url, maxPixelSize: heroSize) === hero)
        let afterHero = await transport.calls
        precondition(afterHero == 1)
        print("PASS: same-cover thumbnail paints first, hero refines without fetching, other books stay isolated")

        // After memory eviction a normal hit uses disk, not transport.
        ImageCache.shared.removeAllObjects()
        _ = try await loader.image(for: url, maxPixelSize: 101)
        let diskHitCalls = await transport.calls
        precondition(diskHitCalls == 1)

        // An expired cache plus an HTTP 200 that is not an image must return
        // the old art without replacing it or bumping its modification date.
        let path = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first!
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 60)], ofItemAtPath: path.path)
        let broken = Transport(Data("not an image".utf8))
        let offline = CoverPipeline(disk: disk, fetch: { try await broken.read($0) })
        let kept = try await offline.image(for: url, maxPixelSize: 99)
        precondition(Int(kept.size.height) == 99 && disk.read(url)?.data == bytes && disk.read(url)?.isStale == true)
        let misses = await broken.calls
        precondition(misses == 1)

        // Replacing a corrupt cached file requires a valid decode.
        let badURL = URL(string: host + "/corrupt")!
        disk.write(Data("invalid".utf8), for: badURL)
        _ = try await loader.image(for: badURL, maxPixelSize: 121)
        precondition(disk.read(badURL)?.data == bytes)
        let afterRepair = await transport.calls
        precondition(afterRepair == 2)

        // A cancelled sole consumer must release both the size and URL work.
        let slow = Transport(bytes)
        let cancellable = CoverPipeline(disk: disk, fetch: { try await slow.read($0) })
        let cancelURL = URL(string: host + "/cancel")!
        let old = Task { try await cancellable.image(for: cancelURL, maxPixelSize: 111) }
        for _ in 0..<500 {
            if await slow.calls > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let started = await slow.calls
        precondition(started == 1)
        old.cancel()
        do { _ = try await old.value; fatalError("Cancelled cover published") } catch is CancellationError {}
        let cancellations = await slow.cancelled
        precondition(cancellations == 1 && disk.read(cancelURL) == nil)
        let next = try await cancellable.image(for: cancelURL, maxPixelSize: 111)
        let retryCalls = await slow.calls
        precondition(Int(next.size.height) == 111 && retryCalls == 2)

        let file = dir.appendingPathComponent("picked-cover.png")
        try bytes.write(to: file)
        let local = try await loader.image(for: file, maxPixelSize: 77)
        let localCalls = await transport.calls
        precondition(Int(local.size.height) == 77 && localCalls == afterRepair)
        print("PASS: 24 cover requests at 3 sizes -> 1 fetch; correct sizes, disk hit, stale fallback, corrupt repair, cancellation, retry and local artwork")
    }
}
