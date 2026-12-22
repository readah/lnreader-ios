// LibraryGridView.swift
// Adaptive grid layout for novel covers in the library.

import SwiftData
import SwiftUI

struct LibraryGridView: View {
    var transitionNamespace: Namespace.ID? = nil
    let novels: [Entry]
    let displayMode: DisplayMode
    var onDelete: (Entry) -> Void
    var onSelect: (Entry, BookCoverTile) -> Void

    /// Items per row; 0 picks as many as fit (`LibraryGridColumns`).
    @AppStorage(LibraryGridColumns.key) private var columnCount = LibraryGridColumns.automatic

    private var columns: [GridItem] { LibraryGridColumns.gridItems(count: columnCount) }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(novels) { novel in
                InteractiveGridCell(
                    transitionNamespace: transitionNamespace,
                    novel: novel,
                    displayMode: displayMode,
                    onSelect: onSelect,
                    onRemove: { onDelete(novel) }
                )
                // Blurs out under the pinned kind picker; the band comes from
                // the Library through the environment.
                .progressiveTopBlur()
            }
        }
        .padding(.horizontal)
    }
}

/// The "items per row" preference, shared by the grid and the options sheet.
enum LibraryGridColumns {
    static let key = "library.gridColumns"
    static let automatic = 0
    static let range = 2...8

    /// Grid columns for a stored count; anything outside `range` means "as many as fit".
    @MainActor static func gridItems(count: Int) -> [GridItem] {
        if count >= range.lowerBound {
            return Array(repeating: GridItem(.flexible(), spacing: 12), count: min(count, range.upperBound))
        }
        return [GridItem(.adaptive(minimum: LayoutConstants.gridItemMinSize), spacing: 12)]
    }
}

// MARK: - Interactive Grid Cell Wrapper

struct InteractiveGridCell: View {
    var transitionNamespace: Namespace.ID? = nil
    @State private var tile = BookCoverTile()
    let novel: Entry
    let displayMode: DisplayMode
    var onSelect: (Entry, BookCoverTile) -> Void
    var onRemove: () -> Void

    var body: some View {
        // A `Menu` with a primary action, not `.contextMenu`: tap opens, hold
        // shows the actions, and sliding onto one and lifting picks it — the
        // system's press-drag-release, which a context menu does not offer.
        Menu {
            LibraryEntryQuickActions(
                entry: novel,
                onOpen: { onSelect(novel, tile) },
                onRemove: onRemove
            )
        } label: {
            NovelGridCell(
                transitionNamespace: transitionNamespace,
                novel: novel,
                displayMode: displayMode
            )
            .environment(\.bookCoverTile, tile)
            .contentShape(Rectangle())
        } primaryAction: {
            onSelect(novel, tile)
        }
        .menuStyle(.button)
        .buttonStyle(AppPlainButtonStyle())
        .menuOrder(.fixed)
    }
}

// MARK: - Grid Cell

struct NovelGridCell: View {
    var transitionNamespace: Namespace.ID? = nil
    private var badgePrefs = LibraryBadgePrefs()
    @Environment(\.modelContext) private var modelContext
    @Environment(SourceManager.self) private var sourceManager
    let novel: Entry
    let displayMode: DisplayMode

    /// Counts come from a cached `fetchCount`, never from walking the entry's
    /// chapter array — see `LibraryChapterCounts`.
    @State private var counts: LibraryChapterCounts.Counts?
    /// Reserved text heights, so a row of covers stays level at any text size.
    @ScaledMetric(relativeTo: .footnote) private var titleHeight: CGFloat = 36
    @ScaledMetric(relativeTo: .caption2) private var authorHeight: CGFloat = 14

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            EntryCoverView(
                url: novel.displayThumbnailURL,
                aspectRatio: LayoutConstants.coverAspectRatio
            )
            .bookCoverSource(artwork: novel.displayThumbnailURL, in: transitionNamespace)
            // An overlay, not a sibling: it takes exactly the cover's size.
            .overlay {
                let resolved = badges
                if !resolved.isEmpty {
                    LibraryCoverBadges(badges: resolved)
                }
            }

            if displayMode != .coverOnly {
                VStack(alignment: .leading, spacing: 2) {
                    Text(novel.displayTitle)
                        .font(Typography.caption)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(.primary)
                        .frame(height: titleHeight, alignment: .topLeading)

                    if displayMode == .comfortable {
                        Text(novel.displayAuthor ?? "")
                            .font(Typography.small)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .frame(height: authorHeight, alignment: .topLeading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task(id: countRequest) {
            guard badgePrefs.settings.needsChapterCounts else { counts = nil; return }
            let extras = badgePrefs.extras
            if let cached = LibraryChapterCounts.shared.cached(novel.persistentModelID, extras: extras) {
                counts = cached
            }
            let loaded = await LibraryChapterCounts.shared.counts(
                for: novel, container: modelContext.container, extras: extras)
            guard !Task.isCancelled else { return }
            counts = loaded
        }
    }

    private var countRequest: LibraryCountsTaskID? {
        guard badgePrefs.settings.needsChapterCounts else { return nil }
        return LibraryCountsTaskID(id: novel.persistentModelID, extras: badgePrefs.extras.rawValue,
                                   revision: LibraryChapterCounts.shared.revision)
    }

    private var badges: LibraryBadges {
        let settings = badgePrefs.settings
        return LibraryBadges.resolve(
            unread: counts?.unread ?? 0, downloaded: counts?.downloaded ?? 0, new: counts?.new ?? 0,
            lang: settings.language ? sourceManager.source(for: novel)?.lang : nil, isLocal: novel.isLocal,
            settings: settings)
    }
}
