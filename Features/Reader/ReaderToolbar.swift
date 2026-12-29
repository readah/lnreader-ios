// ReaderToolbar.swift
// Quiet, edge-mounted reading controls. Both readers use the same title strip,
// directory affordance and bookmark, not the same navigation or content model.

import SwiftData
import SwiftUI

struct ReaderBarButton: View {
    let symbol: String
    let label: String
    var color: Color = AppTheme.foreground
    // A committed action may replace the glyph. Changes from a new source
    // chapter (including a webtoon boundary) don't trigger this feedback.
    var feedbackID: Int? = nil
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                AppIcon(systemName: symbol, size: 18, relativeTo: .body)
                    .id(symbol)
                    .transition(reduceMotion ? .identity : .opacity)
            }
            .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: feedbackID)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPlainButtonStyle())
        .foregroundStyle(isEnabled ? color : AppTheme.quietForeground)
        .accessibilityLabel(label)
    }
}

struct ReaderBarHeader<Actions: View>: View {
    let bookTitle: String?
    let chapterName: String
    let onClose: () -> Void
    var animateChapterChanges = true
    @ViewBuilder let actions: () -> Actions
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 0) { close; Spacer(minLength: 0); actions }
                    identity.padding(.horizontal, 10).padding(.bottom, 8)
                }
            } else {
                HStack(spacing: 2) {
                    close
                    identity.frame(maxWidth: .infinity, alignment: .leading)
                    actions
                }
            }
        }
        .frame(maxWidth: .infinity)
        .readerBar(edge: .bottom)
    }

    private var close: some View {
        ReaderBarButton(symbol: "chevron.backward", label: "Close reader",
                        color: AppTheme.selectionAccent, action: onClose)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let bookTitle, !bookTitle.isEmpty {
                Text(bookTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.foreground)
                chapterIdentity
                    .font(.caption)
                    .foregroundStyle(AppTheme.mutedForeground)
            } else {
                chapterIdentity
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.foreground)
            }
        }
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var chapterIdentity: some View {
        // Keep accessibility-size multiline text and scroll-driven webtoon
        // updates immediate; only the single-line chapter label crossfades.
        let animate = animateChapterChanges && !reduceMotion && !dynamicTypeSize.isAccessibilitySize
        return Text(chapterName)
            .contentTransition(animate ? .opacity : .identity)
            .animation(AppMotion.gentle(reduceMotion: !animate), value: chapterName)
    }
}

struct ReaderDirectoryButton: View {
    let chapterName: String
    let controlSpace: Namespace.ID
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 7) {
                AppIcon(systemName: "list.bullet", size: 15, relativeTo: .subheadline)
                ViewThatFits(in: .horizontal) {
                    Text(chapterName).fixedSize(horizontal: true, vertical: false)
                    Text("Chapters").fixedSize(horizontal: true, vertical: false)
                    EmptyView()
                }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(AppTheme.panel, in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(AppTheme.subtleBorder, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPlainButtonStyle())
        .foregroundStyle(AppTheme.foreground)
        .readerControlSource(.chapters, in: controlSpace)
        .accessibilityLabel("Chapter directory: \(chapterName)")
    }
}

struct ReaderBookmarkButton: View {
    // Browse-only chapters have no stored row. Never create a phantom library
    // entry (or pretend the bookmark was saved) just to make a control work.
    let chapter: Chapter?
    @Environment(\.modelContext) private var context
    @State private var failure: String?
    @State private var feedbackID = 0

    var body: some View {
        if let chapter {
            ReaderBarButton(symbol: chapter.bookmark ? "bookmark.fill" : "bookmark",
                            label: chapter.bookmark ? "Remove chapter bookmark" : "Bookmark chapter",
                            color: chapter.bookmark ? AppTheme.selectionAccent : AppTheme.foreground,
                            feedbackID: feedbackID) {
                let previous = chapter.bookmark
                chapter.bookmark.toggle()
                do {
                    try context.save()
                    feedbackID &+= 1
                } catch {
                    chapter.bookmark = previous
                    failure = error.localizedDescription
                }
            }
            .alert("Could not save bookmark", isPresented: Binding(
                get: { failure != nil }, set: { if !$0 { failure = nil } }
            )) {
                Button("OK") { failure = nil }
            } message: { Text(failure ?? "") }
        }
    }
}

extension View {
    /// The background extends into the system inset, never the hit targets.
    func readerBar(edge: VerticalEdge) -> some View {
        padding(.horizontal, 8)
            .padding(.vertical, 4)
            .frame(minHeight: 52)
            .background(AppTheme.bar)
            .overlay(alignment: edge == .top ? .top : .bottom) {
                Rectangle().fill(AppTheme.subtleBorder).frame(height: 1).allowsHitTesting(false)
            }
    }
}

struct ReaderToolbar: View {
    let visible: Bool
    let origin: ReaderChromeOrigin?
    let controlSpace: Namespace.ID
    let bookTitle: String?
    let chapterName: String
    let chapterPath: String
    let chapter: Chapter?
    let bridge: ReaderContentBridge
    let hasPrevious: Bool
    let hasNext: Bool
    let isPreparingTTS: Bool
    let onDismiss: () -> Void
    let onSettings: () -> Void
    let onFind: () -> Void
    let canFind: Bool
    let onTTSStart: () -> Void
    let onPreviousChapter: () -> Void
    let onNextChapter: () -> Void
    let onChapterClick: () -> Void
    var onComments: (() -> Void)? = nil
    var isListening = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("tts.enabled") private var ttsEnabled = true

    var body: some View {
        VStack(spacing: 0) {
            if visible {
                ReaderBarHeader(bookTitle: bookTitle, chapterName: chapterName, onClose: onDismiss) {
                    if ttsEnabled { ttsButton }
                    ReaderBarButton(symbol: "textformat.size", label: "Reader settings", action: onSettings)
                        .readerControlSource(.settings, in: controlSpace)
                    ReaderBookmarkButton(chapter: chapter)
                }
                .transition(.readerChrome(from: origin, top: true, reduceMotion: reduceMotion))
            }
            Spacer(minLength: 0)
            if visible && !isListening {
                bottomBar.transition(.readerChrome(from: origin, top: false, reduceMotion: reduceMotion))
            }
        }
    }

    @ViewBuilder private var ttsButton: some View {
        if isPreparingTTS {
            ProgressView().controlSize(.small).frame(width: 44, height: 44)
                .accessibilityLabel("Preparing narration")
        } else if isListening {
            ReaderBarButton(symbol: "stop.fill", label: "Stop listening", action: onTTSStart)
        } else {
            ReaderBarButton(symbol: "waveform", label: "Listen to chapter", action: onTTSStart)
                .readerControlSource(.narration, in: controlSpace)
                .readerTransportMatch(in: controlSpace, enabled: !reduceMotion)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 3) {
            ReaderBarButton(symbol: "chevron.backward", label: "Previous chapter", action: onPreviousChapter)
                .disabled(!hasPrevious)
            ReaderDirectoryButton(chapterName: chapterName, controlSpace: controlSpace, open: onChapterClick)
            NovelPositionReadout(bridge: bridge, chapter: chapter)
                .id(chapterPath)
            #if os(iOS)
            if let onComments {
                Menu {
                    Button("Find in chapter", systemImage: "magnifyingglass", action: onFind)
                        .disabled(!canFind)
                    Button("Comments", systemImage: "bubble.left.and.bubble.right", action: onComments)
                } label: {
                    AppIcon(systemName: "ellipsis", size: 18, relativeTo: .body)
                        .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .foregroundStyle(AppTheme.foreground)
                .accessibilityLabel("Chapter actions")
                .readerControlSource(.comments, in: controlSpace)
            } else {
                ReaderBarButton(symbol: "magnifyingglass", label: "Find in chapter", action: onFind)
                    .disabled(!canFind)
            }
            #else
            if let onComments {
                ReaderBarButton(symbol: "bubble.left.and.bubble.right", label: "Comments", action: onComments)
                    .readerControlSource(.comments, in: controlSpace)
            }
            #endif
            ReaderBarButton(symbol: "chevron.forward", label: "Next chapter", action: onNextChapter)
                .disabled(!hasNext)
        }
        .readerBar(edge: .top)
    }
}

/// Redraw only this label on scroll. A transient browse/incognito position is
/// valid to display, but it never gets written to the chapter from here.
private struct NovelPositionReadout: View {
    let bridge: ReaderContentBridge
    let chapter: Chapter?
    @State private var latest: Int?

    var body: some View {
        let stored = chapter.map { $0.progress }.flatMap { $0.isFinite ? Int(min(100, max(0, $0))) : nil }
        let value = latest ?? bridge.lastScrollPosition?.percent ?? stored
        Text(value.map { "\($0)%" } ?? "–")
            .font(.caption.monospacedDigit())
            .foregroundStyle(AppTheme.mutedForeground)
            .accessibilityLabel(value.map { "Reading position: \($0) percent" } ?? "Reading position unavailable")
            .onReceive(bridge.paragraphScrollPublisher) { latest = $0.percent }
    }
}
