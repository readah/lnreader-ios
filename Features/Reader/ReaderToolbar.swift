// ReaderToolbar.swift
// Glass overlay toolbar with chapter navigation and settings controls.

import SwiftUI

struct ReaderToolbar: View {
    let visible: Bool
    let origin: ReaderChromeOrigin?
    let controlSpace: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let chapterName: String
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

    @Namespace private var topNamespace
    @Namespace private var bottomNamespace
    @AppStorage("tts.enabled") private var ttsEnabled = true

    var body: some View {
        VStack {
            if visible {
                topBar.transition(.readerChrome(from: origin, top: true, reduceMotion: reduceMotion))
            }
            Spacer()
            if visible && !isListening {
                bottomBar.transition(.readerChrome(from: origin, top: false, reduceMotion: reduceMotion))
            }
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        AppGlassEffectContainer {
            ZStack {
                HStack {
                    GlassIconButton(symbol: "chevron.left", label: "Close reader", action: onDismiss)
                        .glassEffectID("back", in: topNamespace)
                    Spacer()
                }

                GlassPillButton(action: onChapterClick) {
                    Text(chapterName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .glassEffectID("title", in: topNamespace)
                .readerControlSource(.chapters, in: controlSpace)
                // Both sides of the pill are the same distance from the same
                // sized control, so the title sits centred between them.
                .padding(.horizontal, GlassMetrics.edgeInset + GlassMetrics.side + GlassMetrics.pillGap)
                .accessibilityLabel("Chapters: \(chapterName)")

                HStack {
                    Spacer()
                    if ttsEnabled { ttsButton }
                }
            }
        }
        .padding(.horizontal, GlassMetrics.edgeInset)
        .padding(.top, 8)
    }

    @ViewBuilder private var ttsButton: some View {
        if isPreparingTTS {
            ProgressView()
                .controlSize(.small)
                .frame(width: GlassMetrics.side, height: GlassMetrics.side)
                .appGlassEffect(.regular, in: .circle)
                .glassEffectID("tts-trigger", in: topNamespace)
        } else {
            if isListening {
                GlassIconButton(symbol: "stop.fill", label: "Stop listening", action: onTTSStart)
                    .glassEffectID("tts-trigger", in: topNamespace)
            } else {
                GlassIconButton(symbol: "waveform", label: "Listen to chapter", action: onTTSStart)
                    .glassEffectID("tts-trigger", in: topNamespace)
                    .readerControlSource(.narration, in: controlSpace)
                    .readerTransportMatch(in: controlSpace, enabled: !reduceMotion)
            }
        }
    }

    // MARK: - Bottom Bar

    private var bottomBar: some View {
        AppGlassEffectContainer {
            HStack(spacing: 8) {
                #if os(iOS)
                GlassIconButton(symbol: "magnifyingglass", label: String(localized: "Find in chapter"), action: onFind)
                    .disabled(!canFind)
                    .glassEffectID("find", in: bottomNamespace)
                #endif
                if let onComments {
                    // Settings and comments act on the same page, so they share
                    // one capsule instead of floating as two separate circles.
                    HStack(spacing: 0) {
                        GlassSegment(symbol: "textformat.size", label: "Reader settings", action: onSettings)
                            .readerControlSource(.settings, in: controlSpace)
                        GlassSegmentDivider()
                        GlassSegment(symbol: "bubble.left.and.bubble.right", label: "Comments", action: onComments)
                            .readerControlSource(.comments, in: controlSpace)
                    }
                    .appGlassEffect(.regular.interactive(), in: .capsule)
                    .glassEffectID("settings-group", in: bottomNamespace)
                } else {
                    GlassIconButton(symbol: "textformat.size", label: "Reader settings", action: onSettings)
                        .glassEffectID("settings", in: bottomNamespace)
                        .readerControlSource(.settings, in: controlSpace)
                }
                Spacer()
                GlassStepper(
                    backLabel: "Previous chapter",
                    forwardLabel: "Next chapter",
                    canGoBack: hasPrevious,
                    canGoForward: hasNext,
                    back: onPreviousChapter,
                    forward: onNextChapter
                )
                .glassEffectID("nav-group", in: bottomNamespace)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }
}
