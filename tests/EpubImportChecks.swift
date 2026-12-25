// Boundary regression for the file picker, archive parser and persisted local reader data.
// All book contents are synthetic and all files and SwiftData models are disposable.
import Foundation
import SwiftData

@main
enum EpubImportChecks {
    enum TestError: Error { case missing(String), mismatch(String) }

    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw TestError.mismatch(message) }
    }
    static func unwrap<T>(_ value: T?, _ what: String) throws -> T {
        guard let value else { throw TestError.missing(what) }
        return value
    }
    static func files(_ directory: URL) throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("lnreader-import-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: documents, withIntermediateDirectories: true)
        let generate = Process()
        generate.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        generate.arguments = ["python3", "tests/MakeEpubFixtures.py", root.path]
        try generate.run()
        generate.waitUntilExit()
        try check(generate.terminationStatus == 0, "Independent ZIP fixture generator failed")

        let schema = Schema(versionedSchema: SchemaV4.self)
        let store = try ModelContainer(for: schema, configurations:
            ModelConfiguration("LocalImportQA", schema: schema, isStoredInMemoryOnly: true))
        let covers = documents.appendingPathComponent("Covers", isDirectory: true)
        let library = documents.appendingPathComponent("LocalNovels", isDirectory: true)

        func readBack(_ title: String, author: String, names: [String], markers: [String], cover: Data?) throws {
            let observer = ModelContext(store)
            let all = try observer.fetch(FetchDescriptor<Entry>())
            let matches = all.filter { $0.title == title }
            try check(matches.count == 1, "Expected exactly one saved entry for " + title)
            let e = try unwrap(matches.first, title)
            try check(e.sourceKey == SourceKey.local && e.inLibrary && e.kind == .novel, "Not a readable local library entry")
            try check(e.author == author, "Incorrect creator metadata")
            let prefix = "local://"
            try check(e.url.hasPrefix(prefix), "Entry lost its app local URL")
            let id = String(e.url.dropFirst(prefix.count))
            try check(UUID(uuidString: id) != nil, "Invalid local book identifier")
            let ordered = e.chapters.sorted { $0.sourceOrder < $1.sourceOrder }
            try check(ordered.map(\.name) == names, "Spine names/order incorrect: " + String(describing: ordered.map(\.name)))
            try check(ordered.map(\.sourceOrder) == Array(0..<names.count), "Reader order is not contiguous")
            for (chapter, marker) in zip(ordered, markers) {
                let path = library.appendingPathComponent(id, isDirectory: true).appendingPathComponent(chapter.url)
                let content = try EPUBBookImport.chapterText(at: path)
                try check(content.contains(marker), "Persisted chapter does not resolve to its actual content")
                try check(!chapter.url.contains("#"), "Stored chapter URLs must resolve to files, not fragments")
            }
            if let cover {
                let value = try unwrap(e.thumbnailURL, "thumbnailURL")
                try check(value.hasPrefix("local://Covers/"), "Cover does not use local library storage")
                let persisted = try Data(contentsOf: documents.appendingPathComponent(String(value.dropFirst(prefix.count))))
                try check(persisted == cover, "Cover bytes not preserved")
            }
        }
        for edition in [2, 3] {
            let title = "Field Notes " + String(edition)
            let fixture = root.appendingPathComponent("fixture" + String(edition) + ".epub")
            let original = try Data(contentsOf: fixture)
            let received = root.appendingPathComponent("Picker Copy " + String(edition), isDirectory: true)
            try fm.createDirectory(at: received, withIntermediateDirectories: true)
            let copy = received.appendingPathComponent(fixture.lastPathComponent)
            try fm.copyItem(at: fixture, to: copy)
            let imported = try EPUBBookImport.importPickedFile(at: copy, context: ModelContext(store), documents: documents)
            try check(imported == title, "File-picker copy import returned the wrong book")
            try check(try Data(contentsOf: fixture) == original, "Original document changed during copy-mode import")
            try check(try Data(contentsOf: copy) == original, "Picker copy changed during import")
            // After import the app must read its own persisted chapters, even
            // when Files' temporary copy disappears.
            try fm.removeItem(at: received)
            try readBack(title, author: "F. Author", names: ["First stop", "Last stop"],
                         markers: ["chapter-first-" + String(edition), "chapter-last-" + String(edition)],
                         cover: Data(contentsOf: root.appendingPathComponent("cover.png")))
        }
        print("PASS: independent deflated EPUB 2/3 via picker copies, original unchanged, copy removed, prefixed OPF/NCX, percent-encoded chapter/cover paths, spine order and real files in fresh SwiftData contexts")

        let opf = "Volumes/Leaf/book.opf"
        try check(EPUBBookImport.resolve("Text/Caf%C3%A9%20One.xhtml#first", relativeTo: opf)
                  == "Volumes/Leaf/Text/Café One.xhtml", "URI percent/fragment handling")
        try check(EPUBBookImport.resolve("../A%23B%2520.css", relativeTo: opf)
                  == "Volumes/A#B%20.css", "Resolve URI once, keep literal percent/hash")
        for bad in ["bad%GG.xhtml", "../../../../Unrelated", "A/%2e%2e/B", "A%2fB", "/outside"] {
            try check(EPUBBookImport.resolve(bad, relativeTo: opf) == nil, "Rejected invalid or ambiguous URI")
        }
        print("PASS: relative hrefs decode exactly once, reject malformed/escaping references")

        let provided = root.appendingPathComponent("provider.epub", isDirectory: true)
        let providerTitle = try EPUBBookImport.importPickedFile(at: provided, context: ModelContext(store), documents: documents)
        try check(providerTitle == "Files Package", "Could not import an expanded Files package")
        try readBack(providerTitle, author: "F. Author", names: ["First stop", "Last stop"],
                     markers: ["chapter-first-3", "chapter-last-3"], cover: Data(contentsOf: root.appendingPathComponent("cover.png")))
        let readContext = ModelContext(store)
        let importedEntry = try unwrap(try readContext.fetch(FetchDescriptor<Entry>()).first { $0.title == providerTitle }, providerTitle)
        let providerRoot = library.appendingPathComponent(String(importedEntry.url.dropFirst("local://".count)))
        for relative in ["Volumes/Leaf/Text/Café One.xhtml", "Volumes/Leaf/Styles/reader.css", "Volumes/Leaf/Art/blue tile.png"] {
            try check(try Data(contentsOf: provided.appendingPathComponent(relative))
                    == Data(contentsOf: providerRoot.appendingPathComponent(relative)), "Changed original chapter/asset bytes")
        }
        let html = try EPUBBookImport.chapterText(at: providerRoot.appendingPathComponent("Volumes/Leaf/Text/Café One.xhtml"))
        try check(html.contains("../Styles/reader.css") && html.contains("Two.xhtml#last") && html.contains("../Art/blue%20tile.png"),
                  "Relative chapter links, anchors and assets were not preserved")
        print("PASS: Files directory package, UTF-16 readback, untouched HTML fragments, stylesheet and image bytes")

        let bytes = try EpubExporter.epubData(for: .init(title: "Export Round Trip", author: "Writer",
            chapters: [.init(title: "Start", html: "<p>marker-rt-first</p>"),
                       .init(title: "Ending", html: "<p>marker-rt-last</p>")]))
        let exported = root.appendingPathComponent("native-export.epub")
        try bytes.write(to: exported)
        let imported = try EPUBBookImport.importPickedFile(at: exported, context: ModelContext(store), documents: documents)
        try check(imported == "Export Round Trip", "The app cannot import its own EPUB export")
        try readBack(imported, author: "Writer", names: ["Start", "Ending"],
                     markers: ["marker-rt-first", "marker-rt-last"], cover: nil)
        print("PASS: native exported EPUB re-imports with both chapters readable in order")

        let beforeFiles = try files(library), beforeCovers = try files(covers), beforeRoot = try files(documents)
        let beforeCount = try ModelContext(store).fetchCount(FetchDescriptor<Entry>())
        var rejected = false
        do { _ = try EPUBBookImport.importPickedFile(at: root.appendingPathComponent("incomplete.epub"),
                                                      context: ModelContext(store), documents: documents) }
        catch { rejected = true }
        try check(rejected, "Incomplete package reported success")
        let afterCount = try ModelContext(store).fetchCount(FetchDescriptor<Entry>())
        try check(afterCount == beforeCount, "Incomplete import left a database record")
        let afterFiles = try files(library), afterCovers = try files(covers), afterRoot = try files(documents)
        try check(afterFiles == beforeFiles && afterCovers == beforeCovers && afterRoot == beforeRoot, "Incomplete import left book/cover files")
        print("PASS: incomplete EPUB leaves existing books intact and no orphaned book or cover")

        // An ordinary storage conflict after the book directory has moved.
        // Import a real coverless book here first and verify its rows/files,
        // not just counts. The conflicting Covers file belongs to the user.
        let rollbackRoot = root.appendingPathComponent("Rollback", isDirectory: true)
        let rollbackStore = try ModelContainer(for: schema, configurations:
            ModelConfiguration("LocalRollbackQA", schema: schema, isStoredInMemoryOnly: true))
        try fm.createDirectory(at: rollbackRoot, withIntermediateDirectories: true)
        _ = try EPUBBookImport.importPickedFile(at: exported, context: ModelContext(rollbackStore), documents: rollbackRoot)
        let conflicting = rollbackRoot.appendingPathComponent("Covers")
        let sentinel = Data("pre-existing file".utf8)
        try sentinel.write(to: conflicting)
        let rollbackBooks = rollbackRoot.appendingPathComponent("LocalNovels", isDirectory: true)
        let previousRoot = try files(rollbackRoot), previousBooks = try files(rollbackBooks)
        func existingContent() throws -> [String] {
            let reader = ModelContext(rollbackStore)
            let entries = try reader.fetch(FetchDescriptor<Entry>())
            try check(entries.count == 1, "Unexpected persisted entry after rollback")
            let e = try unwrap(entries.first, "Previously imported book")
            let folder = rollbackBooks.appendingPathComponent(String(e.url.dropFirst("local://".count)))
            return [e.url, e.title] + (try e.chapters.sorted { $0.sourceOrder < $1.sourceOrder }.map {
                try EPUBBookImport.chapterText(at: folder.appendingPathComponent($0.url))
            })
        }
        let previousContent = try existingContent()
        var storageFailed = false
        do {
            _ = try EPUBBookImport.importPickedFile(at: root.appendingPathComponent("fixture3.epub"),
                                                    context: ModelContext(rollbackStore), documents: rollbackRoot)
        } catch { storageFailed = true }
        try check(storageFailed, "Expected thumbnail destination conflict to fail import")
        try check(try files(rollbackRoot) == previousRoot, "Uncommitted staging remained")
        try check(try files(rollbackBooks) == previousBooks, "Uncommitted book remained after move")
        try check(try Data(contentsOf: conflicting) == sentinel, "Existing Covers file was changed")
        try check(try existingContent() == previousContent, "An earlier successful import was changed")
        print("PASS: post-move failure preserves an existing book's identity and chapter bytes, conflicting file and clean storage")
    }
}
