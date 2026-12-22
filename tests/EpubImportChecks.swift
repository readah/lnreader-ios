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
                let content = try String(contentsOf: path, encoding: .utf8)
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
            let imported = try EPUBBookImport.importPickedFile(at: fixture, context: ModelContext(store), documents: documents)
            try check(imported == title, "File-picker import returned the wrong book")
            try readBack(title, author: "F. Author", names: ["First stop", "Last stop"],
                         markers: ["chapter-first-" + String(edition), "chapter-last-" + String(edition)],
                         cover: Data(contentsOf: root.appendingPathComponent("cover.png")))
        }
        print("PASS: independent deflated EPUB 2/3 via picker import, prefixed OPF/NCX, percent-encoded chapter/cover paths, spine order and real files in fresh SwiftData contexts")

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

        let beforeFiles = try files(library), beforeCovers = try files(covers)
        let beforeCount = try ModelContext(store).fetchCount(FetchDescriptor<Entry>())
        var rejected = false
        do { _ = try EPUBBookImport.importPickedFile(at: root.appendingPathComponent("incomplete.epub"),
                                                      context: ModelContext(store), documents: documents) }
        catch { rejected = true }
        try check(rejected, "Incomplete package reported success")
        let afterCount = try ModelContext(store).fetchCount(FetchDescriptor<Entry>())
        try check(afterCount == beforeCount, "Incomplete import left a database record")
        let afterFiles = try files(library), afterCovers = try files(covers)
        try check(afterFiles == beforeFiles && afterCovers == beforeCovers, "Incomplete import left book/cover files")
        print("PASS: incomplete EPUB leaves existing books intact and no orphaned book or cover")
    }
}
