// ChapterReader.swift - Picks the reader for a chapter's kind.
//
// Novels keep the WKWebView reader (TTS, comments, highlighting); manga get the
// image reader. Everything that opens a chapter goes through here so the choice
// is made in one place.

import SwiftUI

struct ChapterReader: View {

    let sourceKey: String
    let entryURL: String?
    let kind: ContentKind
    let chapterURL: String
    let chapterName: String
    var highlightParagraph: Int? = nil
    var directory: ChapterDirectorySession? = nil
    var chapterPosition: Int? = nil

    var body: some View {
        switch kind {
        case .manga:
            MangaReaderView(
                sourceKey: sourceKey,
                entryURL: entryURL,
                chapterURL: chapterURL,
                chapterName: chapterName,
                directory: directory
            )
            // Manga's image canvas and white overlay controls deliberately
            // retain their dark presentation, independent of app appearance.
            .preferredColorScheme(.dark)
            .environment(\.colorScheme, .dark)
        case .novel:
            ReaderView(
                chapterPath: chapterURL,
                chapterName: chapterName,
                sourceKey: sourceKey,
                entryURL: entryURL,
                highlightParagraph: highlightParagraph,
                directory: directory,
                chapterPosition: chapterPosition
            )
        }
    }
}
