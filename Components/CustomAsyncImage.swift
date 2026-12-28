// CustomAsyncImage.swift
// Cover loading: disk cache, dedupe, off-main decode, and the app's HTTP stack.

import CryptoKit
import ImageIO
import SwiftUI

#if canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
#elseif canImport(AppKit)
import AppKit
typealias PlatformImage = NSImage
#endif

extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
        self.init(uiImage: platformImage)
        #elseif canImport(AppKit)
        self.init(nsImage: platformImage)
        #endif
    }
}

/// Decoding helpers for cover art.
///
/// `UIImage(data:)` keeps the compressed data and decodes lazily on first
/// draw — on the main thread, inside the render pass. A 1200×1800 cover
/// decodes to ~8 MB, and a library grid asks for a dozen at once. Downsampling
/// with ImageIO decodes once, off the main thread, to the size actually shown.
enum CoverDecode {

    /// Longest edge of a decoded cover. A grid cell is at most ~200 pt wide
    /// (600 px at 3×), so a 1200 px cover is 4× the memory for no visible gain.
    static let defaultMaxPixelSize = 700

    /// Longest edge for the detail screen's full-bleed hero. One image, sized
    /// for a 560 pt header at 3× — the 700 px grid decode would be visibly
    /// soft there, but a library's worth of covers must not pay for it.
    static let heroMaxPixelSize = 1800

    static func image(from data: Data, maxPixelSize: Int = defaultMaxPixelSize) -> PlatformImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }

        // `ShouldCacheImmediately` decodes now rather than at draw time, which
        // is the whole point: the work happens on whatever executor we are on.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        #if canImport(UIKit)
        return UIImage(cgImage: cgImage)
        #else
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #endif
    }

    /// Bytes the decoded image occupies, for `NSCache` cost accounting.
    static func cost(of image: PlatformImage) -> Int {
        #if canImport(UIKit)
        let size = image.size
        let scale = image.scale
        #else
        let size = image.size
        let scale: CGFloat = 1
        #endif
        return max(Int(size.width * scale * size.height * scale * 4), 1)
    }
}

/// The same URL can appear in two cells; a recycled cell can show a different
/// cover. A return flight must match *both* the original tile and its artwork.
struct CoverTileID: Hashable {
    let tile: UUID
    let artwork: String
}

/// The source and hero both use a centred aspect-fill crop. Map the exact
/// source crop into the hero's coordinate space using a *single* uniform scale.
enum CoverCrop {
    // Tolerate one point of subpixel rounding but don't fly a clipped or
    // vanished tile. Scroll insets and ancestor clips are supplied by the UI.
    static func fullyVisible(_ rect: CGRect, within viewport: CGRect) -> Bool {
        !rect.isEmpty && !viewport.isEmpty && viewport.insetBy(dx: -1, dy: -1).contains(rect)
    }

    static func alignmentRect(image: CGSize, source: CGSize, hero: CGRect) -> CGRect? {
        guard [image.width, image.height, source.width, source.height, hero.width, hero.height]
            .allSatisfy({ $0.isFinite && $0 > 0 }), hero.midX.isFinite, hero.midY.isFinite else { return nil }
        let thumbnailScale = max(source.width / image.width, source.height / image.height)
        let heroScale = max(hero.width / image.width, hero.height / image.height)
        let scale = heroScale / thumbnailScale
        let w = source.width * scale, h = source.height * scale
        return CGRect(x: hero.midX - w / 2, y: hero.midY - h / 2, width: w, height: h)
    }
}

/// Simple in-memory cache to prevent redundant image downloads.
///
/// Keyed by URL *and* decoded size: the hero asks for 1800 px where a grid
/// cell asks for 700, and sharing one key would hand whichever was decoded
/// first to both. Bytes still come from one disk entry per URL.
final class ImageCache {
    static let shared: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        // Cost is set from the decoded pixel size on every insert, so this is a
        // real byte budget rather than a count that happens to be bounded.
        cache.countLimit = 200
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()

    /// The cache key for one URL at one decode size.
    static func key(for url: URL, maxPixelSize: Int = CoverDecode.defaultMaxPixelSize) -> NSString {
        "\(maxPixelSize)|\(url.absoluteString)" as NSString
    }

    static func cached(_ url: URL, maxPixelSize: Int = CoverDecode.defaultMaxPixelSize) -> PlatformImage? {
        shared.object(forKey: key(for: url, maxPixelSize: maxPixelSize))
    }

    /// A detail hero can display the exact decoded cover the user just tapped
    /// immediately. This is a memory-only display fallback, never a pipeline hit:
    /// the larger decode still runs, and thumbnail eviction never causes an extra fetch.
    static func displayImage(for url: URL, maxPixelSize: Int) -> PlatformImage? {
        if let exact = cached(url, maxPixelSize: maxPixelSize) { return exact }
        guard maxPixelSize == CoverDecode.heroMaxPixelSize else { return nil }
        return cached(url)
    }

    static func store(_ image: PlatformImage, for url: URL, maxPixelSize: Int = CoverDecode.defaultMaxPixelSize) {
        shared.setObject(
            image,
            forKey: key(for: url, maxPixelSize: maxPixelSize),
            cost: CoverDecode.cost(of: image))
    }
}

/// On-disk cover store under `Caches/`, independent of server cache headers.
///
/// `URLCache` only keeps what the CDN's headers allow, and many sources send
/// `no-store` or no validators, so an evicted cover was a full re-download.
/// This keeps the downloaded bytes keyed by a hash of the URL; a hit costs one
/// small file read and an off-main ImageIO decode.
final class CoverDiskCache: @unchecked Sendable {
    private static let maxAge: TimeInterval = 30 * 24 * 3600
    private static let maxBytes = 300 * 1024 * 1024

    static let shared = CoverDiskCache()

    private let directory: URL
    init(directory: URL? = nil) {
        if let directory { self.directory = directory; return }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Covers", isDirectory: true)
        self.directory = dir
    }

    private let writes = NSLock()
    private var writeCount = 0

    private func file(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8))
        return directory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined())
    }

    /// Stored bytes, and whether they are older than `maxAge`.
    func read(_ url: URL) -> (data: Data, isStale: Bool)? {
        let path = file(for: url)
        guard let data = try? Data(contentsOf: path), !data.isEmpty else { return nil }
        let modified = (try? path.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let stale = modified.map { Date().timeIntervalSince($0) > Self.maxAge } ?? true
        return (data, stale)
    }

    func write(_ data: Data, for url: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file(for: url), options: .atomic)
        } catch { return }
        let shouldTrim = writes.withLock { () -> Bool in
            writeCount += 1
            return writeCount % 50 == 0
        }
        if shouldTrim { trim() }
    }

    /// Drops the oldest files once the folder passes `maxBytes`.
    private func trim() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { url -> (URL, Date, Int)? in
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, v.contentModificationDate ?? .distantPast, v.fileSize ?? 0)
        }
        var total = entries.reduce(0) { $0 + $1.2 }
        guard total > Self.maxBytes else { return }
        entries.sort { $0.1 < $1.1 }
        for entry in entries where total > Self.maxBytes * 3 / 4 {
            try? FileManager.default.removeItem(at: entry.0)
            total -= entry.2
        }
    }
}

/// One operation per key. A recycled cell leaves promptly without cancelling another
/// subscriber's cover. An old waiter can never release a replacement flight.
private actor CoverFlights<Key: Hashable, Value> {
    private struct Flight {
        var waiters: Set<UUID>
        let task: Task<Value, Error>
    }
    private var active: [Key: Flight] = [:]

    func value(for key: Key, work: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let waiter = UUID()
        let task: Task<Value, Error>
        if let existing = active[key] {
            task = existing.task
            active[key]?.waiters.insert(waiter)
        } else {
            task = Task.detached(priority: Task.currentPriority, operation: work)
            active[key] = Flight(waiters: [waiter], task: task)
        }
        defer { leave(key, waiter) }
        return try await withTaskCancellationHandler {
            let result = try await task.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            Task { await self.leave(key, waiter) }
        }
    }

    private func leave(_ key: Key, _ waiter: UUID) {
        guard active[key]?.waiters.remove(waiter) != nil, active[key]?.waiters.isEmpty == true else { return }
        active.removeValue(forKey: key)?.task.cancel()
    }
}

/// Grid/hero/backdrop sizes share a single disk read or download but never share
/// the wrong resolution. Only compressed bytes in active loads are retained.
final class CoverPipeline: Sendable {
    static let shared = CoverPipeline()
    typealias Fetch = @Sendable (URL) async throws -> Data

    private struct Variant: Hashable { let url: URL; let size: Int }
    private struct Loaded {
        let bytes: Data
        let firstSize: Int
        let firstImage: PlatformImage
    }
    private let variants = CoverFlights<Variant, PlatformImage>()
    private let sources = CoverFlights<URL, Loaded>()
    private let disk: CoverDiskCache
    private let fetch: Fetch

    init(disk: CoverDiskCache = .shared, fetch: @escaping Fetch = { url in
        try await HTTPClient.covers.send(HTTPRequest.cover(url)).data
    }) {
        self.disk = disk
        self.fetch = fetch
    }

    func image(for url: URL, maxPixelSize size: Int) async throws -> PlatformImage {
        try Task.checkCancellation()
        if let image = ImageCache.cached(url, maxPixelSize: size) { return image }
        return try await variants.value(for: Variant(url: url, size: size)) { [self] in
            if let image = ImageCache.cached(url, maxPixelSize: size) { return image }
            let loaded = try await sources.value(for: url) { [self] in
                try await load(url, size: size)
            }
            try Task.checkCancellation()
            let image: PlatformImage
            if size == loaded.firstSize { image = loaded.firstImage }
            else if let decoded = CoverDecode.image(from: loaded.bytes, maxPixelSize: size) { image = decoded }
            else { throw URLError(.cannotDecodeContentData) }
            try Task.checkCancellation()
            ImageCache.store(image, for: url, maxPixelSize: size)
            return image
        }
    }

    private func load(_ url: URL, size: Int) async throws -> Loaded {
        func decoded(_ data: Data) -> Loaded? {
            CoverDecode.image(from: data, maxPixelSize: size).map {
                Loaded(bytes: data, firstSize: size, firstImage: $0)
            }
        }
        if url.scheme == "local" || url.isFileURL {
            let path: URL
            if url.scheme == "local" {
                let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                path = documents.appendingPathComponent((url.host ?? "").appending(url.path))
            } else { path = url }
            let data = try Data(contentsOf: path, options: .mappedIfSafe)
            guard let result = decoded(data) else { throw URLError(.cannotDecodeContentData) }
            return result
        }

        let stored = disk.read(url)
        if let stored, !stored.isStale, let result = decoded(stored.data) { return result }
        do {
            try Task.checkCancellation()
            let data = try await fetch(url)
            try Task.checkCancellation()
            // A 200 HTML response must never overwrite the last usable cover.
            guard let result = decoded(data) else { throw URLError(.cannotDecodeContentData) }
            disk.write(data, for: url)
            return result
        } catch {
            try Task.checkCancellation()
            if let stored, let result = decoded(stored.data) { return result }
            throw error
        }
    }
}

/// A drop-in replacement for SwiftUI's AsyncImage that keeps covers in a memory and a disk cache,
/// shares one download between the cells that show the same URL, and decodes off the main thread.
struct CustomAsyncImage: View {
    private let url: URL?
    private let maxPixelSize: Int
    private let content: (AsyncImagePhase) -> AnyView

    private struct Request: Hashable { let url: URL?; let size: Int }
    private var request: Request { Request(url: url, size: maxPixelSize) }
    @State private var rendered: (request: Request, phase: AsyncImagePhase)?

    /// Initialize with a phase closure.
    init<Content: View>(
        url: URL?,
        maxPixelSize: Int = CoverDecode.defaultMaxPixelSize,
        @ViewBuilder content: @escaping (AsyncImagePhase) -> Content
    ) {
        self.url = url
        self.maxPixelSize = maxPixelSize
        self.content = { phase in AnyView(content(phase)) }
    }

    /// Initialize with separate success and placeholder closures.
    init<I: View, P: View>(
        url: URL?,
        maxPixelSize: Int = CoverDecode.defaultMaxPixelSize,
        @ViewBuilder content: @escaping (Image) -> I,
        @ViewBuilder placeholder: @escaping () -> P
    ) {
        self.url = url
        self.maxPixelSize = maxPixelSize
        self.content = { phase in
            switch phase {
            case .success(let image):
                return AnyView(content(image))
            default:
                return AnyView(placeholder())
            }
        }
    }

    /// A memory hit is known at construction, so a cell that scrolls back into
    /// view never renders the loading state first.
    private static func cachedPhase(for url: URL?, maxPixelSize: Int) -> AsyncImagePhase {
        guard let url, let image = ImageCache.displayImage(for: url, maxPixelSize: maxPixelSize) else { return .empty }
        return .success(Image(platformImage: image))
    }

    var body: some View {
        let key = request
        let phase = rendered?.request == key ? rendered!.phase : Self.cachedPhase(for: url, maxPixelSize: maxPixelSize)
        content(phase)
            .task(id: key) {
                guard let url = key.url else { return }
                do {
                    let image = try await CoverPipeline.shared.image(for: url, maxPixelSize: key.size)
                    guard !Task.isCancelled else { return }
                    rendered = (key, .success(Image(platformImage: image)))
                } catch {
                    guard !Task.isCancelled else { return }
                    // A failed refinement is not a reason to blank the thumbnail.
                    if case .success(let image) = Self.cachedPhase(for: url, maxPixelSize: key.size) {
                        rendered = (key, .success(image))
                    } else {
                        rendered = (key, .failure(error))
                    }
                }
            }
    }
}
