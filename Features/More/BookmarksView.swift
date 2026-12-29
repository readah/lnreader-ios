// BookmarksView.swift
// Saved chapters and highlights, each using the ordinary reader route.

import SwiftData
import SwiftUI

struct BookmarksView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ReaderRouter.self) private var readerRouter
    @Query(filter: #Predicate<Chapter> { $0.bookmark && !$0.hidden }) private var savedChapters: [Chapter]
    @Query(sort: \Highlight.createdAt, order: .reverse) private var highlights: [Highlight]
    @Query private var entries: [Entry]
    @State private var selection: Kind = .chapters
    @State private var selectedInitialTab = false
    @State private var failure: String?

    private enum Kind: String, CaseIterable, Identifiable {
        case chapters = "Chapters", highlights = "Highlights"
        var id: Self { self }
    }

    private struct SavedBook: Identifiable {
        var id: PersistentIdentifier { entry.persistentModelID }
        let entry: Entry
        let chapters: [Chapter]
    }

    private var chapterBooks: [SavedBook] {
        Dictionary(grouping: savedChapters) { $0.entry?.persistentModelID }
            .compactMap { _, chapters -> SavedBook? in
                guard let entry = chapters.first?.entry else { return nil }
                return SavedBook(entry: entry, chapters: ChapterOrder.newestFirst(chapters))
            }
            .sorted {
                let order = $0.entry.displayTitle.localizedStandardCompare($1.entry.displayTitle)
                if order != .orderedSame { return order == .orderedAscending }
                if $0.entry.sourceKey != $1.entry.sourceKey { return $0.entry.sourceKey < $1.entry.sourceKey }
                return $0.entry.url < $1.entry.url
            }
    }

    private var books: [BookmarkBook] {
        let entriesByKey = entryLookup
        let grouped = Dictionary(grouping: highlights, by: \.entryKey)
        return grouped.compactMap { key, items -> BookmarkBook? in
            guard let first = items.first else { return nil }
            let entry = entriesByKey[key]
            return BookmarkBook(
                id: key,
                sourceKey: first.sourceKey,
                entryURL: first.entryURL,
                title: entry?.displayTitle ?? first.displayBookTitle,
                coverURL: entry?.displayThumbnailURL ?? first.bookCoverURL,
                highlights: items.sorted { $0.createdAt > $1.createdAt }
            )
        }
        .sorted { lhs, rhs in
            (lhs.highlights.first?.createdAt ?? .distantPast) > (rhs.highlights.first?.createdAt ?? .distantPast)
        }
    }

    private var entryLookup: [String: Entry] {
        var lookup: [String: Entry] = [:]
        for entry in entries {
            let key = Highlight.entryKey(sourceKey: entry.sourceKey, entryURL: entry.url)
            if lookup[key] == nil { lookup[key] = entry }
        }
        return lookup
    }

    var body: some View {
        VStack(spacing: 8) {
            AppSlidingPicker(title: "Bookmark type", selection: $selection, options: Kind.allCases) {
                $0.rawValue
            }
            .padding(.horizontal, 16)

            List {
                switch selection {
                case .chapters: savedChapterRows
                case .highlights: highlightRows
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
        .settingsScreen("Bookmarks")
        .onAppear {
            guard !selectedInitialTab else { return }
            selectedInitialTab = true
            if chapterBooks.isEmpty, !books.isEmpty { selection = .highlights }
        }
        .appAlert("Could not remove bookmark", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: {
            if let failure { Text(failure) }
        }
    }

    @ViewBuilder private var savedChapterRows: some View {
        let grouped = chapterBooks
        if grouped.isEmpty {
            EmptyStateView(icon: "bookmark", title: "No saved chapters",
                           subtitle: "Bookmark a chapter to find it here again, for manga and novels.")
                .frame(maxWidth: .infinity, minHeight: 280)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        } else {
            ForEach(grouped) { book in
                Section {
                    ForEach(book.chapters) { chapter in
                        savedChapterRow(chapter, in: book.entry)
                    }
                } header: {
                    Text(book.entry.displayTitle)
                        .font(Typography.caption)
                        .foregroundStyle(AppTheme.mutedForeground)
                }
            }
        }
    }

    private func savedChapterRow(_ chapter: Chapter, in entry: Entry) -> some View {
        HStack(spacing: 12) {
            AppNavigationLink {
                EntryDetailView(entry: entry)
            } label: {
                EntryCoverView(url: entry.displayThumbnailURL, cornerRadius: 6)
                    .frame(width: 44, height: 63)
            }
            .buttonStyle(AppPlainButtonStyle())
            .frame(width: 44)
            .accessibilityLabel("Open \(entry.displayTitle)")
            Button {
                Haptics.shared.impact(.light)
                readerRouter.open(chapter)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(chapter.name).font(Typography.body)
                            .foregroundStyle(AppTheme.foreground)
                            .lineLimit(2)
                        if let scanlator = chapter.scanlator, !scanlator.isEmpty {
                            Text(scanlator).font(Typography.caption).foregroundStyle(AppTheme.mutedForeground)
                        }
                    }
                    Spacer(minLength: 4)
                    AppIcon(systemName: "bookmark.fill", size: 15)
                        .foregroundStyle(AppTheme.selectionAccent)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(AppPlainButtonStyle())
            .accessibilityHint("Opens the bookmarked chapter")
        }
        .listRowBackground(Color.clear)
        .swipeActions(allowsFullSwipe: false) {
            Button("Remove bookmark", role: .destructive) { remove(chapter) }
        }
    }

    @ViewBuilder private var highlightRows: some View {
        let grouped = books
        if grouped.isEmpty {
            EmptyStateView(icon: "highlighter", title: "No highlights",
                           subtitle: "Select text in a novel to save a highlight at its original position.")
                .frame(maxWidth: .infinity, minHeight: 280)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        } else {
            ForEach(grouped) { book in
                AppNavigationLink {
                    BookmarkedBookView(sourceKey: book.sourceKey, entryURL: book.entryURL, fallbackTitle: book.title)
                } label: {
                    BookmarkBookRow(book: book)
                }
                .listRowBackground(Color.clear)
            }
        }
    }

    private func remove(_ chapter: Chapter) {
        chapter.bookmark = false
        do {
            try modelContext.save()
        } catch {
            chapter.bookmark = true
            failure = error.localizedDescription
        }
    }

}

// MARK: - Grouping

private struct BookmarkBook: Identifiable {
    let id: String
    let sourceKey: String
    let entryURL: String?
    let title: String
    let coverURL: String?
    let highlights: [Highlight]

    var chapterCount: Int {
        Set(highlights.map(\.chapterURL)).count
    }
}

private struct BookmarkedChapter: Identifiable {
    let id: String
    let name: String
    let number: Double
    let sourceOrder: Int
    let highlights: [Highlight]
}

private struct BookmarkBookRow: View {
    let book: BookmarkBook

    var body: some View {
        HStack(spacing: 14) {
            EntryCoverView(url: book.coverURL, cornerRadius: 6)
                .frame(width: 44, height: 66)

            VStack(alignment: .leading, spacing: 3) {
                Text(book.title)
                    .font(.headline)
                    .lineLimit(2)
                Text("\(book.highlights.count) \(book.highlights.count == 1 ? "highlight" : "highlights") · \(book.chapterCount) \(book.chapterCount == 1 ? "chapter" : "chapters")")
                    .font(.caption)
                    .foregroundStyle(AppTheme.mutedForeground)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - One book

private struct BookmarkedBookView: View {
    let sourceKey: String
    let entryURL: String?
    let fallbackTitle: String

    @Environment(ReaderRouter.self) private var readerRouter
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \Highlight.createdAt, order: .reverse) private var allHighlights: [Highlight]
    @Query private var entries: [Entry]

    private var entryKey: String {
        Highlight.entryKey(sourceKey: sourceKey, entryURL: entryURL)
    }

    private var highlights: [Highlight] {
        allHighlights.filter { $0.entryKey == entryKey }
    }

    private var entry: Entry? {
        entries.first {
            Highlight.entryKey(sourceKey: $0.sourceKey, entryURL: $0.url) == entryKey
        }
    }

    private var title: String {
        entry?.displayTitle ?? fallbackTitle
    }

    private var chapters: [BookmarkedChapter] {
        Dictionary(grouping: highlights, by: \.chapterURL)
            .compactMap { url, items -> BookmarkedChapter? in
                guard let first = items.first else { return nil }
                return BookmarkedChapter(
                    id: url,
                    name: first.chapterName,
                    number: first.chapterNumber,
                    sourceOrder: first.sourceOrder,
                    highlights: items.sorted {
                        $0.paragraphIndex == $1.paragraphIndex
                            ? $0.startOffset < $1.startOffset
                            : $0.paragraphIndex < $1.paragraphIndex
                    }
                )
            }
            .sorted { lhs, rhs in
                if lhs.number < 0 || rhs.number < 0 {
                    if lhs.number < 0 && rhs.number < 0 {
                        return lhs.sourceOrder < rhs.sourceOrder
                    }
                    return rhs.number < 0
                }
                if lhs.number != rhs.number { return lhs.number < rhs.number }
                if lhs.sourceOrder != rhs.sourceOrder { return lhs.sourceOrder < rhs.sourceOrder }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    var body: some View {
        Group {
            if chapters.isEmpty {
                ContentUnavailableView(
                    "No highlights left",
                    systemImage: "highlighter",
                    description: Text("Highlights you delete here are removed from the page too.")
                )
            } else {
                List {
                    ForEach(chapters) { chapter in
                        Section(chapter.name) {
                            ForEach(chapter.highlights) { highlight in
                                Button {
                                    open(highlight: highlight)
                                } label: {
                                    HighlightRow(highlight: highlight)
                                }
                                .buttonStyle(AppPlainButtonStyle())
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) {
                                        modelContext.delete(highlight)
                                        try? modelContext.save()
                                    } label: {
                                        AppMenuLabel("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .settingsScreen(title)
    }

    private func open(highlight: Highlight) {
        Haptics.shared.impact(.light)
        readerRouter.open(
            sourceKey: highlight.sourceKey,
            entryURL: highlight.entryURL,
            kind: .novel,
            chapterURL: highlight.chapterURL,
            chapterName: highlight.chapterName,
            paragraphIndex: highlight.paragraphIndex,
            chapterPosition: highlight.sourceOrder
        )
    }
}

private struct HighlightRow: View {
    let highlight: Highlight

    private var color: ReaderHighlightColor? {
        ReaderHighlightColor(rawValue: highlight.color)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color?.swatchColor ?? Color.secondary)
                .frame(width: 3, height: 34)

            VStack(alignment: .leading, spacing: 4) {
                Text(highlight.text.replacingOccurrences(of: "\n", with: " "))
                    .font(.body)
                    .foregroundStyle(AppTheme.foreground)
                    .lineLimit(3)
                Text(highlight.createdAt.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption)
                    .foregroundStyle(AppTheme.mutedForeground)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the chapter at this highlight")
    }
}
