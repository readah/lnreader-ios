// UpdateRow.swift
// Single update entry showing book cover thumbnail and chapter info.

import SwiftUI

struct UpdateRow: View {
    let chapter: Chapter
    /// The cover opens the book; the rest of the row opens the chapter. Same
    /// split as `HistoryRow`, through the same `RowCoverButton`.
    var onOpenEntry: () -> Void = {}
    var onOpenChapter: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            // Book cover thumbnail
            if let entry = chapter.entry {
                RowCoverButton(entry: entry, action: onOpenEntry)
            }

            details
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpenChapter)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityValue(chapter.read ? "Read" : "Unread")
                .accessibilityHint("Opens the chapter")
        }
        .padding(.vertical, 6)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(chapter.entry?.displayTitle ?? "Unknown title")
                .font(Typography.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)

            Text(chapter.name)
                .font(Typography.body)
                .foregroundStyle(chapter.read ? .secondary : .primary)
                .lineLimit(2)

            Text(metadata)
                .font(Typography.small)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    private var metadata: String {
        var parts = [chapter.read ? "Read" : "Unread"]
        if let released = chapter.dateUpload?.formatted { parts.append(released) }
        return parts.joined(separator: " · ")
    }
}
