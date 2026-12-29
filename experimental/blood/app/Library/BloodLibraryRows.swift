import SwiftData
import SwiftUI

/// Live shelf for the experimental build. Blood owns the scrollable row/card
/// scenes; SwiftData keeps ownership of every entry, cover and action. Only
/// handles from the current snapshot can navigate, never a sorted row offset.
struct BloodLibraryRows: View {
    let entries: [Entry]
    let display: DisplayMode
    let counts: [PersistentIdentifier: LibraryChapterCounts.Counts]
    let onOpen: (Entry) -> Void
    let onRemove: (Entry) -> Void

    @Environment(SourceManager.self) private var sources
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(LibraryGridColumns.key) private var gridColumns = LibraryGridColumns.automatic
    private var badgePrefs = LibraryBadgePrefs()
    @State private var handles = Handles()
    @State private var options: Entry?
    @State private var afterDismiss: (() -> Void)?

    var body: some View {
        let snapshot = rows()
        GeometryReader { proxy in
            BloodRowsView(
                rows: snapshot.rows,
                layout: display == .list || dynamicTypeSize.isAccessibilitySize ? .list : .grid(columns: LibraryGridColumns.resolved(count: gridColumns, width: proxy.size.width, shelf: true)),
                status: nil, hasMore: false,
                onTap: { id in
                    guard let entry = snapshot.entries[id], entry.modelContext != nil, entry.inLibrary else { return }
                    onOpen(entry)
                },
                onOptions: { id in
                    guard let entry = snapshot.entries[id], entry.modelContext != nil, entry.inLibrary else { return }
                    options = entry
                }
            )
        }
        .appSheet(item: $options, onDismiss: {
            let action = afterDismiss
            afterDismiss = nil
            action?()
        }) { entry in
            NavigationStack {
                List {
                    LibraryEntryQuickActions(
                        entry: entry,
                        onOpen: { onOpen(entry) },
                        onRemove: { onRemove(entry) },
                        perform: { action in
                            afterDismiss = action
                            options = nil
                        }
                    )
                }
                .navigationTitle(entry.displayTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { options = nil }
                    }
                }
            }
            .appPresentationDetents([.medium, .large])
        }
    }

    private final class Handles {
        private var next: UInt64 = 1
        private var values: [PersistentIdentifier: UInt64] = [:]

        func id(for persistentID: PersistentIdentifier) -> UInt64 {
            if let id = values[persistentID] { return id }
            let id = next
            next += 1
            values[persistentID] = id
            return id
        }
    }

    private func rows() -> (rows: [BloodUIRow], entries: [UInt64: Entry]) {
        var rows: [BloodUIRow] = []
        var byID: [UInt64: Entry] = [:]
        rows.reserveCapacity(entries.count)
        byID.reserveCapacity(entries.count)
        let settings = badgePrefs.settings
        for entry in entries {
            let id = handles.id(for: entry.persistentModelID)
            let count = counts[entry.persistentModelID]
            let source = sources.source(for: entry)
            let badge = LibraryBadges.resolve(unread: count?.unread ?? 0,
                                              downloaded: count?.downloaded ?? 0, new: count?.new ?? 0,
                                              lang: settings.language ? source?.lang : nil,
                                              isLocal: entry.isLocal, settings: settings)
            // Compact remains titles-only unless an optional status badge is
            // enabled. The regular shelf adds the real source and author.
            var detail: [String] = []
            if display == .comfortable || display == .list {
                detail.append(source?.name ?? (entry.isLocal ? "Local" : SourceKey.identifier(from: entry.sourceKey)))
            }
            if badge.downloaded > 0 { detail.append("\(badge.downloaded) offline") }
            if badge.new > 0 { detail.append("\(badge.new) new") }
            if let language = badge.language { detail.append(language) }
            if display == .list, let count { detail.append("\(count.total) chapters") }
            if display == .list || display == .comfortable, let author = entry.displayAuthor, !author.isEmpty {
                detail.append(author)
            }
            // An absent count is loading, not zero unread. A zero-chapter title
            // has no reading progress to show. Neither asks SwiftData to fault
            // its chapters or downloads from the scrollable view.
            let known = count.flatMap { $0.total > 0 ? $0 : nil }
            let unread = settings.unread ? known.map { max(0, $0.unread) } : nil
            let progress = known.flatMap { value -> Double? in
                let read = max(0, min(value.total, value.total - value.unread))
                return read > 0 ? Double(read) / Double(value.total) : nil
            }
            rows.append(BloodUIRow(id: id, title: entry.displayTitle, subtitle: detail.joined(separator: " · "),
                                   coverURL: entry.displayThumbnailURL,
                                   showsTitle: display != .coverOnly || dynamicTypeSize.isAccessibilitySize,
                                   unreadCount: unread, readingProgress: progress))
            byID[id] = entry
        }
        return (rows, byID)
    }
}
