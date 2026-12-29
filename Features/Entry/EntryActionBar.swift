// EntryActionBar.swift
// Compact, accessible row of tracking, download and audio actions.

import SwiftUI

struct EntryActionBar: View {
    let entry: Entry?
    let isManga: Bool
    /// The bound AniList entry, when there is one.
    let track: Track?
    let onTracking: () -> Void
    let onAudio: () -> Void
    var hasCompleteDirectory = true
    /// Paged sources enumerate the authoritative directory before a global action.
    /// true = unread; false = all.
    var onRequestFullDownload: ((Bool) -> Void)? = nil

    @State private var confirmDeleteDownloads = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var inLibrary: Bool { entry?.inLibrary ?? false }
    private var showsAnyAction: Bool { (entry != nil && inLibrary) || !isManga }

    var body: some View {
        if showsAnyAction {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 16))
            layout {
                if let entry, inLibrary {
                    trackingButton
                    if !entry.isLocal { downloadMenu(entry) }
                }
                if !isManga { audioButton }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) {
                Rectangle().fill(AppTheme.subtleBorder)
                    .frame(height: 0.5)
                    .accessibilityHidden(true)
            }
            .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: inLibrary)
            .hapticFeedback(.success, trigger: inLibrary)
            .accessibilityElement(children: .contain)
        }
    }

    private var trackingButton: some View {
        Button(action: onTracking) {
            actionPillLabel(
                title: trackingTitle,
                systemImage: track == nil ? "chart.bar" : "chart.bar.fill",
                active: track != nil
            )
        }
        .buttonStyle(AppPlainButtonStyle())
        .accessibilityLabel("Tracking")
        .accessibilityValue(trackingTitle)
        .transition(.asymmetric(insertion: .opacity, removal: .identity))
    }

    private var audioButton: some View {
        Button(action: onAudio) {
            actionPillLabel(title: "Audio", systemImage: "headphones", active: false)
        }
        .buttonStyle(AppPlainButtonStyle())
        .accessibilityLabel("Chapter audio downloads")
    }

    private func actionPillLabel(title: String, systemImage: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.semibold))
                .contentTransition(.symbolEffect(.replace))
            Text(title)
                .font(Typography.caption.weight(.semibold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        }
        .foregroundStyle(active ? AppTheme.selectionAccent : AppTheme.foreground)
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
        .frame(minWidth: 44, minHeight: 44)
        .background {
            if active {
                RoundedRectangle(cornerRadius: 6).fill(AppTheme.selectionAccent.opacity(0.10))
            }
        }
        .contentShape(Rectangle())
    }

    private var trackingTitle: String {
        guard let track else { return "Track" }
        return (TrackStatus(rawValue: track.status) ?? .planning).title
    }

    /// Mihon's download menu: the next few unread chapters, all unread, or all.
    private func downloadMenu(_ entry: Entry) -> some View {
        AppMenu {
            Button(hasCompleteDirectory ? "Next chapter" : "1 loaded unread chapter") { ChapterDownloadManager.shared.enqueueUnread(1, in: entry) }
            ForEach([5, 10, 25], id: \.self) { count in
                Button(hasCompleteDirectory ? "Next \(count) chapters" : "\(count) loaded unread chapters") {
                    ChapterDownloadManager.shared.enqueueUnread(count, in: entry)
                }
            }
            Divider()
            Button(hasCompleteDirectory ? "All unread chapters" : "Load & download all unread") {
                if let onRequestFullDownload { onRequestFullDownload(true) }
                else if hasCompleteDirectory { ChapterDownloadManager.shared.enqueueUnread(nil, in: entry) }
            }
            .disabled(!hasCompleteDirectory && onRequestFullDownload == nil)
            Button(hasCompleteDirectory ? "All chapters" : "Load & download all chapters") {
                if let onRequestFullDownload { onRequestFullDownload(false) }
                else if hasCompleteDirectory { ChapterDownloadManager.shared.enqueue(entry.visibleChapters) }
            }
            .disabled(!hasCompleteDirectory && onRequestFullDownload == nil)
            Divider()
            AppMenuButton("Delete downloads", systemImage: "trash", role: .destructive) { confirmDeleteDownloads = true }
        } label: {
            actionPillLabel(title: "Download", systemImage: "arrow.down.circle", active: false)
        }
        .buttonStyle(AppPlainButtonStyle())
        .accessibilityLabel("Download chapters")
        .appConfirmationDialog(
            "Delete every downloaded chapter of this title?",
            isPresented: $confirmDeleteDownloads, titleVisibility: .visible
        ) {
            Button("Delete downloads", role: .destructive) { ChapterDownloadManager.shared.deleteDownloads(in: entry) }
        }
    }
}
