#if LNREADER_BLOOD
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
                layout: display == .list ? .list : .grid(columns: columns(in: proxy.size.width)),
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

    private func columns(in width: CGFloat) -> Int {
        if LibraryGridColumns.range.contains(gridColumns) { return gridColumns }
        // The native grid has 16-point horizontal margins and 12-point gaps.
        return max(1, min(8, Int((max(0, width - 32) + 12) / (LayoutConstants.gridItemMinSize + 12))))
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
            let badge = LibraryBadges.resolve(unread: count?.unread ?? 0,
                                              downloaded: count?.downloaded ?? 0, new: count?.new ?? 0,
                                              lang: settings.language ? sources.source(for: entry)?.lang : nil,
                                              isLocal: entry.isLocal, settings: settings)
            var detail: [String] = []
            if display == .comfortable || display == .list, let author = entry.displayAuthor, !author.isEmpty {
                detail.append(author)
            }
            if display == .list, let count { detail.append("\(count.total) chapters") }
            if badge.unread > 0 { detail.append("\(badge.unread) unread") }
            if badge.new > 0 { detail.append("\(badge.new) new") }
            if badge.downloaded > 0 { detail.append("\(badge.downloaded) downloaded") }
            if let language = badge.language { detail.append(language) }
            rows.append(BloodUIRow(id: id, title: entry.displayTitle, subtitle: detail.joined(separator: " · "),
                                   coverURL: entry.displayThumbnailURL, showsTitle: display != .coverOnly))
            byID[id] = entry
        }
        return (rows, byID)
    }
}
#endif
