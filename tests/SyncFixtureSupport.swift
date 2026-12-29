// Fixtures only. The application cannot upload a cloud snapshot. These wire
// constructors and sample chunk writers let tests seed a disposable backend
// and verify the read-only client's restore contract against original writers.
import Foundation
import SwiftData

struct SyncPayload: Codable {
    var profile: SyncProfilePayload
    var library: [SyncNovelPayload]
    var sources: [SyncSourcePayload]
    var clientUpdatedAt: String?
    var overwrite = true
    var localFiles: [SyncFilePayload] = []
    var highlights: [SyncHighlightPayload] = []
}

extension SyncHighlightPayload {
    init(_ highlight: Highlight) {
        id = highlight.id
        text = highlight.text
        color = highlight.color
        createdAt = highlight.createdAt
        sourceKey = highlight.sourceKey
        entryURL = highlight.entryURL
        chapterURL = highlight.chapterURL
        chapterName = highlight.chapterName
        chapterNumber = highlight.chapterNumber
        sourceOrder = highlight.sourceOrder
        paragraphIndex = highlight.paragraphIndex
        startOffset = highlight.startOffset
        endOffset = highlight.endOffset
        bookTitle = highlight.bookTitle
        bookCoverURL = highlight.bookCoverURL
    }
}

extension SyncWire {
    static func string(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

extension SyncNovelPayload {
    init(entry: Entry) {
        path = entry.url
        pluginId = SourceKey.identifier(from: entry.sourceKey)
        name = entry.title
        cover = entry.displayThumbnailURL ?? entry.thumbnailURL
        summary = entry.summary
        author = entry.author
        artist = entry.artist
        status = entry.status.legacyRawValue
        genres = entry.genres.isEmpty ? nil : entry.genres.joined(separator: ", ")
        inLibrary = entry.inLibrary
        totalPages = 0
        chapters = ChapterOrder.oldestFirst(entry.visibleChapters).map { SyncChapterPayload(chapter: $0) }
        sourceKey = entry.sourceKey
        kind = entry.kind
        lastReadAt = entry.lastReadAt.map(SyncWire.string(from:))
        lastUpdate = entry.lastUpdate.map(SyncWire.string(from:))
    }
}

extension SyncChapterPayload {
    init(chapter: Chapter) {
        path = chapter.url
        name = chapter.name
        releaseTime = chapter.dateUpload.map(SyncWire.string(from:))
        bookmark = chapter.bookmark
        unread = !chapter.read
        isDownloaded = false
        chapterNumber = chapter.chapterNumber >= 0 ? chapter.chapterNumber : nil
        page = String(chapter.lastPageRead)
        position = chapter.sourceOrder
        progress = chapter.progress
        lastReadParagraphIndex = chapter.paragraphIndex
        lastPageRead = chapter.lastPageRead
        pagesLeft = chapter.pagesLeft
        lastRead = (chapter.history?.lastRead).map(SyncWire.string(from:))
        timeRead = chapter.history?.timeRead
        scanlator = chapter.scanlator
    }
}

extension SyncFiles {
    static func snapshot(_ books: [SyncNovelPayload], includeLocalBooks: Bool = true, root: URL = documents,
                         onProgress: (Int, Int) -> Void = { _, _ in }) throws -> [SyncFilePayload] {
        var paths = Set<String>()
        let fm = FileManager.default
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        if includeLocalBooks {
            let locals = books.filter { $0.sourceKey == SourceKey.local }
            for (index, book) in locals.enumerated() {
                let id = try localID(book)
                let directory = resolvedRoot.appendingPathComponent("LocalNovels/\(id)")
                var enumerationError: Error?
                guard let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                    errorHandler: { _, error in enumerationError = error; return false }) else { throw CocoaError(.fileNoSuchFile) }
                for case let file as URL in enumerator {
                    let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard values.isSymbolicLink != true else { throw CocoaError(.fileReadInvalidFileName) }
                    guard values.isRegularFile == true else { continue }
                    let resolved = file.resolvingSymlinksInPath().standardizedFileURL.path
                    guard resolved.hasPrefix(directory.path + "/") else { throw CocoaError(.fileReadInvalidFileName) }
                    paths.insert(String(resolved.dropFirst(resolvedRoot.path.count + 1)))
                }
                if let enumerationError { throw enumerationError }
                onProgress(index + 1, locals.count)
            }
        }
        for book in books {
            if let cover = book.cover, cover.hasPrefix("local://Covers/") {
                let relPath = String(cover.dropFirst(8))
                if fm.fileExists(atPath: resolvedRoot.appendingPathComponent(relPath).path) {
                    paths.insert(relPath)
                }
            }
        }
        var files: [SyncFilePayload] = []
        for path in paths.sorted() {
            let url = try fileURL(path, root: root)
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= fileLimit else { throw CocoaError(.fileReadTooLarge) }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var chunks: [String] = []
            while let bytes = try handle.read(upToCount: chunkSize), !bytes.isEmpty { chunks.append(hash(bytes)) }
            files.append(SyncFilePayload(path: path, size: size, chunks: chunks))
        }
        try validate(files, books: books, allowMissingLocalFiles: !includeLocalBooks)
        return files
    }

    static func chunk(_ file: SyncFilePayload, index: Int, root: URL = documents) throws -> Data {
        let handle = try FileHandle(forReadingFrom: fileURL(file.path, root: root))
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(index * chunkSize))
        let bytes = try handle.read(upToCount: chunkSize) ?? Data()
        guard hash(bytes) == file.chunks[index], bytes.count == min(chunkSize, file.size - index * chunkSize) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return bytes
    }
}
