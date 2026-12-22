import Foundation
import SwiftData

/// The Files picker and the native import regression test enter here. No user
/// document is modified: assets stage under a new UUID, then rows commit once.
enum EPUBBookImport {
    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    @discardableResult
    static func importPickedFile(at url: URL, context: ModelContext, documents: URL) throws -> String {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?, result: Result<String, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
            result = Result {
                try install(readable, fallback: url.deletingPathExtension().lastPathComponent,
                            container: context.container, documents: documents)
            }
        }
        guard coordinationError == nil, let result else {
            throw Failure("Files could not provide this EPUB. Download it on this device and try again.")
        }
        do { return try result.get() } catch let error as MiniZIP.Failure { throw error }
        catch let error as Failure { throw error }
        catch {
            let code = (error as NSError).code
            if code == NSFileWriteOutOfSpaceError { throw Failure("There is not enough space to import this book.") }
            throw Failure("The book could not be read or saved. Download the complete EPUB in Files and try again.")
        }
    }

    private static func install(_ source: URL, fallback: String, container: ModelContainer, documents: URL) throws -> String {
        let fm = FileManager.default, id = UUID().uuidString
        let books = documents.appendingPathComponent("LocalNovels", isDirectory: true)
        try fm.createDirectory(at: books, withIntermediateDirectories: true)
        let staging = documents.appendingPathComponent(".import-\(id)", isDirectory: true)
        let destination = books.appendingPathComponent(id, isDirectory: true)
        guard !fm.fileExists(atPath: staging.path), !fm.fileExists(atPath: destination.path) else {
            throw Failure("Could not allocate a new local book. Try importing again.")
        }
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        var ownBook = false, ownCover: URL?, saved = false
        defer {
            try? fm.removeItem(at: staging)
            if !saved {
                if ownBook { try? fm.removeItem(at: destination) }
                if let ownCover { try? fm.removeItem(at: ownCover) }
            }
        }

        let values = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isSymbolicLink != true else { throw MiniZIP.Failure.path }
        if values.isDirectory == true {
            try copyPackage(at: source, to: staging)
        } else {
            guard values.isRegularFile == true else { throw Failure("Choose a readable EPUB document in Files.") }
            guard let size = values.fileSize, size <= MiniZIP.archiveLimit else { throw MiniZIP.Failure.limit }
            let zip = try MiniZIP(validating: Data(contentsOf: source, options: .mappedIfSafe))
            for path in zip.entries.keys where !path.hasSuffix("/") {
                let file = staging.appendingPathComponent(path)
                try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                guard let data = zip.fileData(for: path) else { throw MiniZIP.Failure.invalid }
                try data.write(to: file, options: .withoutOverwriting)
            }
        }

        let book = try parse(at: staging, fallback: fallback)
        // Same-volume rename; collisions never overwrite existing local books.
        try fm.moveItem(at: staging, to: destination)
        ownBook = true

        let writer = ModelContext(container)
        let novel = Entry(kind: .novel, sourceKey: SourceKey.local, url: "local://\(id)", title: book.title)
        if let cover = book.cover {
            let covers = documents.appendingPathComponent("Covers", isDirectory: true)
            try fm.createDirectory(at: covers, withIntermediateDirectories: true)
            let file = covers.appendingPathComponent("\(id).jpg")
            // Copy to an exclusively owned temporary file first. A failed
            // copy/save cannot leave a published thumbnail or overwrite one.
            let scratch = books.appendingPathComponent(".cover-\(id)")
            guard !fm.fileExists(atPath: scratch.path) else { throw Failure("Could not allocate a new cover file.") }
            defer { try? fm.removeItem(at: scratch) }
            try fm.copyItem(at: destination.appendingPathComponent(cover), to: scratch)
            try fm.moveItem(at: scratch, to: file)
            ownCover = file
            novel.thumbnailURL = "local://Covers/\(id).jpg"
        }
        novel.author = book.author
        novel.summary = book.summary
        novel.genres = book.subjects
        novel.status = .completed
        novel.inLibrary = true
        writer.insert(novel)
        for (index, item) in book.chapters.enumerated() {
            let chapter = Chapter(url: item.path, name: item.name, chapterNumber: Double(index + 1), sourceOrder: index)
            chapter.entry = novel
            writer.insert(chapter)
        }
        do { try writer.save() } catch {
            writer.rollback()
            throw Failure("LNReader could not save this book to your library. No existing books were changed.")
        }
        saved = true
        return book.title
    }

    /// Some file providers present a document package as a directory. Copy
    /// regular files only while coordinated; never follow a link or alias.
    private static func copyPackage(at root: URL, to staging: URL) throws {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        var enumerationError: Error?
        // Providers may hand us /var while directory enumeration returns
        // /private/var. Canonicalize the already-checked package root once;
        // member URLs themselves are never resolved through symlinks.
        let packageRoot = root.resolvingSymlinksInPath().standardizedFileURL
        guard let iterator = fm.enumerator(at: packageRoot, includingPropertiesForKeys: Array(keys),
              errorHandler: { _, error in enumerationError = error; return false }) else { throw MiniZIP.Failure.invalid }
        let prefix = packageRoot.standardizedFileURL.path + "/"
        var count = 0, total = 0
        for case let file as URL in iterator {
            count += 1
            let path = file.standardizedFileURL.path
            guard path.hasPrefix(prefix) else { throw MiniZIP.Failure.path }
            let relative = String(path.dropFirst(prefix.count))
            let v = try file.resourceValues(forKeys: keys)
            guard v.isSymbolicLink != true, MiniZIP.validMember(relative) else { throw MiniZIP.Failure.path }
            guard count <= MiniZIP.countLimit else { throw MiniZIP.Failure.limit }
            if v.isDirectory == true { continue }
            guard v.isRegularFile == true, let size = v.fileSize, size >= 0,
                  size <= MiniZIP.memberLimit, size <= MiniZIP.expandedLimit - total else { throw MiniZIP.Failure.limit }
            total += size
            let target = staging.appendingPathComponent(relative)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: file, to: target)
        }
        if let enumerationError { throw enumerationError }
    }

    /// URL references in OPF, NCX or XHTML are not ZIP member names. Strip a
    /// raw fragment/query and decode each path component exactly once. Literal
    /// ".." can refer to a sibling *inside* the book, never above its root.
    static func resolve(_ href: String, relativeTo document: String) -> String? {
        let clean = href.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = clean.prefix { $0 != "#" && $0 != "?" }
        if path.isEmpty { return document.isEmpty ? nil : document }
        guard path.first != "/", !path.contains("\\"), path.utf8.count <= 8192 else { return nil }
        let raw = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !(raw.first?.contains(":") ?? true) else { return nil }
        var parts = document.split(separator: "/").dropLast().map(String.init)
        for component in raw {
            guard !component.isEmpty, let value = String(component).removingPercentEncoding,
                  !value.contains("/"), !value.contains("\\"), !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
                  else { return nil }
            if value == "." || value == ".." {
                // Do not reinterpret percent-encoded separators or dot segments.
                guard value == String(component) else { return nil }
                if value == ".." {
                    guard !parts.isEmpty else { return nil }
                    parts.removeLast()
                }
            } else { parts.append(value) }
        }
        let resolved = parts.joined(separator: "/")
        return MiniZIP.validMember(resolved) ? resolved : nil
    }

    /// EPUB XHTML can be UTF-8 or UTF-16. Keep the original file bytes for
    /// relative styles/images and share one decoding rule with the reader.
    static func chapterText(at url: URL) throws -> String {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0, size <= MiniZIP.memberLimit else { throw Failure("A chapter is empty or too large to read.") }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let encoding: String.Encoding
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]) { encoding = .utf16 }
        else if data.starts(with: [0x00, 0x3c]) { encoding = .utf16BigEndian }
        else if data.starts(with: [0x3c, 0x00]) { encoding = .utf16LittleEndian }
        else { encoding = .utf8 }
        guard let text = String(data: data, encoding: encoding),
              text.utf8.contains(where: { ![9, 10, 13, 32].contains($0) }), !text.utf8.contains(0) else {
            throw Failure("A chapter is not readable UTF-8 or UTF-16 text. Choose an unprotected EPUB.")
        }
        return text
    }

    private struct Item {
        let href: String, type: String
        let properties: Set<String>
        let fallback: String?
    }
    private struct Book {
        let title: String, author: String?, summary: String?, subjects: [String]
        let cover: String?
        let chapters: [(name: String, path: String)]
    }

    private static func parse(at root: URL, fallback: String) throws -> Book {
        let fm = FileManager.default
        func exists(_ path: String) -> Bool {
            var directory: ObjCBool = false
            return fm.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &directory) && !directory.boolValue
        }
        func xml(_ path: String) -> XMLNode? {
            let url = root.appendingPathComponent(path)
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 16 * 1024 * 1024,
                  let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return parseXML(data: bytes)
        }
        let ocf = "urn:oasis:names:tc:opendocument:xmlns:container", opf = "http://www.idpf.org/2007/opf"
        let dc = "http://purl.org/dc/elements/1.1/"
        guard let container = xml("META-INF/container.xml"), container.name == "container",
              container.namespace == ocf || container.namespace.isEmpty,
              let files = container.child(named: "rootfiles") else {
            throw Failure("The EPUB is missing a readable META-INF/container.xml.")
        }
        let roots = files.children(named: "rootfile")
        guard let package = roots.first(where: { $0.attributes["media-type"] == "application/oebps-package+xml" }) ?? roots.first,
              let fullPath = package.attributes["full-path"], let opfPath = resolve(fullPath, relativeTo: ""),
              exists(opfPath), let doc = xml(opfPath), doc.name == "package",
              doc.namespace == opf || doc.namespace.isEmpty else {
            throw Failure("The EPUB's package document is missing or unreadable.")
        }
        guard let manifest = doc.child(named: "manifest"), let spine = doc.child(named: "spine") else {
            throw Failure("The EPUB has no readable manifest and reading order.")
        }
        var items: [String: Item] = [:]
        for node in manifest.children(named: "item") {
            guard let id = node.attributes["id"], !id.isEmpty, items[id] == nil,
                  let href = node.attributes["href"], let type = node.attributes["media-type"] else {
                throw Failure("The EPUB manifest contains an invalid item.")
            }
            items[id] = Item(href: href, type: type.lowercased(),
                             properties: Set((node.attributes["properties"] ?? "").split(whereSeparator: \.isWhitespace).map(String.init)),
                             fallback: node.attributes["fallback"])
        }
        let metadata = doc.child(named: "metadata")
        func values(_ name: String) -> [String] {
            metadata?.children(named: name).filter { $0.namespace == dc || $0.namespace.isEmpty }.map(\.value).filter { !$0.isEmpty } ?? []
        }
        func itemPath(_ item: Item) -> String? { resolve(item.href, relativeTo: opfPath) }

        // TOC is an optional source of labels, not the reading order. A TOC
        // may intentionally omit the foreword or contain several anchors
        // inside one chapter. Preserve the complete spine in those cases.
        var labels: [String: String] = [:]
        func label(_ href: String?, _ text: String?, from document: String) {
            guard let href, let text, !text.isEmpty, let path = resolve(href, relativeTo: document),
                  labels[path] == nil else { return }
            labels[path] = text
        }
        if let item = items.values.first(where: { $0.properties.contains("nav") }),
           let navPath = itemPath(item), let navDoc = xml(navPath) {
            let navs = navDoc.descendants(named: "nav")
            let toc = navs.first { node in
                node.attributes.contains { key, value in
                    (key == "type" || key.hasSuffix(":type")) && value.split(whereSeparator: \.isWhitespace).contains("toc")
                }
            } ?? (navs.count == 1 ? navs.first : nil)
            for link in toc?.descendants(named: "a") ?? [] { label(link.attributes["href"], link.value, from: navPath) }
        }
        if let item = spine.attributes["toc"].flatMap({ items[$0] }) ?? items.values.first(where: { $0.type == "application/x-dtbncx+xml" }),
           let path = itemPath(item), let ncx = xml(path) {
            for point in ncx.descendants(named: "navPoint") {
                label(point.child(named: "content")?.attributes["src"], point.child(named: "navLabel")?.child(named: "text")?.value, from: path)
            }
        }

        var protected = Set<String>()
        if exists("META-INF/encryption.xml") {
            guard let encryption = xml("META-INF/encryption.xml") else { throw Failure("This EPUB declares unreadable or protected resources.") }
            for ref in encryption.descendants(named: "CipherReference") {
                if let link = ref.attributes["URI"], let path = resolve(link, relativeTo: "") { protected.insert(path) }
            }
        }

        var chapters: [(name: String, path: String)] = [], seen = Set<String>()
        for node in spine.children(named: "itemref") {
            guard var id = node.attributes["idref"], items[id] != nil else { throw Failure("A chapter in the EPUB is missing from its manifest.") }
            var chain = Set<String>()
            while let item = items[id], chain.insert(id).inserted {
                if item.type == "application/xhtml+xml" || item.type == "text/html" {
                    guard let path = itemPath(item), exists(path) else { throw Failure("A chapter listed by the EPUB is missing or has an invalid path.") }
                    guard !protected.contains(path) else { throw Failure("The chapter content is encrypted. Import a DRM-free EPUB.") }
                    if seen.insert(path).inserted {
                        _ = try chapterText(at: root.appendingPathComponent(path))
                        var title = labels[path]
                        if title == nil, let html = xml(path) {
                            title = ["title", "h1"].lazy.compactMap { html.descendants(named: $0).first?.value }.first(where: { !$0.isEmpty })
                        }
                        chapters.append((title ?? "Chapter \(chapters.count + 1)", path))
                    }
                    break
                }
                guard let fallback = item.fallback else { break }
                id = fallback
            }
        }
        guard !chapters.isEmpty else { throw Failure("No readable HTML chapters were found in the EPUB's reading order.") }
        let legacyCover = metadata?.children(named: "meta").first { $0.attributes["name"] == "cover" }?.attributes["content"]
        let candidate = items.values.first { $0.properties.contains("cover-image") }
            ?? legacyCover.flatMap { items[$0] }
            ?? ["cover", "cover-image", "cover-img"].compactMap { items[$0] }.first
        let cover = candidate.flatMap { item -> String? in
            guard item.type.hasPrefix("image/"), let path = itemPath(item), exists(path), !protected.contains(path) else { return nil }
            return path
        }
        return Book(title: values("title").first ?? fallback, author: values("creator").first,
                    summary: values("description").first, subjects: values("subject"), cover: cover, chapters: chapters)
    }
}
