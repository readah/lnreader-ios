import SwiftUI
import SwiftData
import UIKit

@main
@MainActor
struct FixtureApp: App {
    let store: ModelContainer
    let reuseOnly = ProcessInfo.processInfo.arguments.contains("-probeCoverReuse")
    @State private var library = LibraryManager()
    @State private var sources = SourceManager()
    @State private var tracker = TrackingManager()
    @State private var router = ReaderRouter()

    init() {
        let store = try! ModelContainerFactory.make(inMemory: true)
        self.store = store
        let ctx = store.mainContext
        let amber = Category(name: "Amber shelf", order: 1)
        let violet = Category(name: "Violet shelf", order: 2)
        ctx.insert(amber); ctx.insert(violet)
        for i in 0..<8 {
            let title = i == 0 ? "Ochre Atlas" : (i == 1 ? "Violet Almanac" : String(format: "Fixture book %02d", i))
            let model = Entry(kind: i % 2 == 0 ? .novel : .manga, sourceKey: SourceKey.local, url: "fixture-book-\(i)", title: title)
            model.inLibrary = true
            model.author = "Local author \(title)"
            model.categories = [i % 2 == 0 ? amber : violet]
            model.lastReadAt = Date(timeIntervalSince1970: 1000 - Double(i))
            let url = Self.cover(i)
            model.thumbnailURL = url.absoluteString
            let chapter = Chapter(url: "fixture-chapter-\(i)", name: "Local chapter \(title)", sourceOrder: 1)
            chapter.entry = model
            ctx.insert(model); ctx.insert(chapter)
        }
        try! ctx.save()
    }
    static func cover(_ n: Int) -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-\(n).png")
        let image = UIGraphicsImageRenderer(size: CGSize(width: 240,height: 360)).image { r in
            (n % 2 == 0 ? UIColor.systemOrange : UIColor.systemIndigo).setFill()
            r.fill(CGRect(x: 0,y: 0,width: 240,height: 360))
            UIColor.white.setFill()
            r.fill(CGRect(x: 20,y: 27,width: 42,height: 42))
            r.fill(CGRect(x: 80,y: 170,width: 138,height: 15))
            r.fill(CGRect(x: 80,y: 202,width: 88,height: 8))
        }
        try! image.pngData()!.write(to: url)
        ImageCache.store(image,for: url)
        ImageCache.store(image,for: url,maxPixelSize: CoverDecode.heroMaxPixelSize)
        return url
    }
    var body: some Scene {
        WindowGroup {
            Group {
                if reuseOnly { RebindingProbe() }
                else {
                    LibraryView(openedEntry: .constant(nil))
                        .environment(library).environment(sources).environment(tracker)
                        .environment(router).environment(IncognitoMode.shared)
                }
            }
            .preferredColorScheme(.dark)
        }.modelContainer(store)
    }
}

@MainActor
private struct RebindingProbe: View {
    @State private var old = BookCoverTile()
    @State private var new = BookCoverTile()
    @State private var switched = false
    @State private var changedArtwork = false
    @State private var verdict = "Waiting"
    static let a = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-0.png").absoluteString
    static let b = FileManager.default.temporaryDirectory.appendingPathComponent("fixture-1.png").absoluteString
    var body: some View {
        VStack(spacing: 16) {
            EntryCoverView(url: changedArtwork ? Self.b : Self.a)
                .frame(width: 110,height: 165)
                .environment(\.bookCoverTile, switched ? new : old)
            Text(verdict).accessibilityIdentifier("verdict")
        }.task {
            func settled(_ check: @MainActor () -> Bool) async -> Bool {
                for _ in 0..<70 { if check() { return true }; try? await Task.sleep(for: .milliseconds(40)) }
                return false
            }
            guard await settled({ old.source(for: Self.a) != nil }) else { verdict = "FAIL: first source"; return }
            let original = old.source(for: Self.a)
            switched = true
            guard await settled({ new.source(for: Self.a) != nil && old.source(for: Self.a) == nil && old.bitmap(for: Self.a) == nil }) else {
                verdict = "FAIL: stale previous tile"; return
            }
            let reused = new.source(for: Self.a) === original
            changedArtwork = true
            guard await settled({ new.source(for: Self.b) != nil && new.source(for: Self.a) == nil && old.source(for: Self.b) == nil }) else { verdict = "FAIL: stale previous artwork"; return }
            verdict = reused ? "PASS: same UIImageView rebound A to B, new art, old tile rejected" : "PASS: replacement UIImageView, new art, old tile rejected"
        }
    }
}
