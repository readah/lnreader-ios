// The chapter button, entry cover and transfer control each target their own
// real persisted object. A download menu cannot trigger the chapter reader.
import SwiftUI

struct UpdateRow: View {
    let chapter: Chapter
    var onOpenEntry: () -> Void = {}
    var onOpenChapter: () -> Void = {}
    @Environment(SourceManager.self) private var sources

    var body: some View {
        HStack(spacing: 11) {
            if let entry = chapter.entry {
                RowCoverButton(entry: entry, action: onOpenEntry)
            }
            Button(action: onOpenChapter) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(chapter.entry?.displayTitle ?? "Unknown title")
                        .font(Typography.headline).foregroundStyle(AppTheme.foreground).lineLimit(2)
                    Text(chapter.name)
                        .font(Typography.body)
                        .foregroundStyle(chapter.read ? AppTheme.mutedForeground : AppTheme.foreground)
                        .lineLimit(2)
                    Text(metadata)
                        .font(Typography.caption).foregroundStyle(AppTheme.mutedForeground).lineLimit(3)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(chapter.read ? "Read" : "Unread")
            .accessibilityHint("Opens the chapter")
            if let entry = chapter.entry, entry.inLibrary, !entry.isLocal {
                ChapterDownloadControl(entry: entry, chapterPath: chapter.url)
            }
        }
        .padding(.vertical, 10)
    }

    private var metadata: String {
        var parts: [String] = []
        if let entry = chapter.entry {
            parts.append(sources.source(for: entry)?.name ?? (entry.isLocal ? "Local" : SourceKey.identifier(from: entry.sourceKey)))
        }
        if let scanlator = chapter.scanlator, !scanlator.isEmpty { parts.append(scanlator) }
        parts.append(chapter.read ? "Read" : "Unread")
        if let released = chapter.dateUpload?.formatted { parts.append(released) }
        return parts.joined(separator: " · ")
    }
}
