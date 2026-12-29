// ReaderToolbar.swift
// Quiet, edge-mounted reading controls. Both readers use the same title strip,
// directory affordance and bookmark, not the same navigation or content model.

import SwiftData
import SwiftUI
import UIKit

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

// Snapshot of actual native content/services. Blood owns the layout and
// chooses which controls and settings to expose. No URLs cross the UI ABI.
struct BloodReaderProjection: Encodable, Equatable {
    var title = ""
    var chapter = ""
    var manga = false
    var previous = false
    var next = false
    var bookmarkable = false
    var bookmarked = false
    var narration = "disabled"
    var find = false
    var comments = false
    var autoscroll = false
    var autoreading = false
    var progress = -1
    var page: UInt64 = 0
    var pageCount: UInt64 = 0
    var elapsed = 0.0
    var duration = 0.0
    var playing = false
    var buffering = false
    var voice = ""
    var rate = ""
    var sleep = ""
    var playbackStatus = ""
    var settingsMode = ""
    var prefs: [BloodReaderPref] = []
    var zones: [BloodReaderZone] = []
    var focusStatus = ""
    var focusPermission = false
    var rows: [BloodReaderChapterRow] = []
    var current: UInt64 = 0
    var ascending = false
    var complete = true
    var total: UInt64 = 0
    var loading = false
    var error = ""
    var before = false
    var after = false
    var automaticBefore = true
    var automaticAfter = true
    var selectable = true
    var anchor: UInt64 = 0
    var anchorSerial: UInt64 = 0
    var anchorLeading = false
}

struct BloodReaderPref: Encodable, Equatable {
    var id: UInt64
    var value: String
    init<T: CustomStringConvertible>(_ id: UInt64, _ value: T) {
        self.id = id
        self.value = value.description
    }
}

struct BloodReaderZone: Encodable, Equatable {
    let action: String
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct BloodReaderChapterRow: Encodable, Equatable {
    let id: UInt64
    let ordinal: UInt64
    let name: String
    let scanlator: String
    let number: Double
    let unread: Bool
    let bookmarked: Bool
    let downloaded: Bool
}

struct BloodReaderSurface: View {
    var route: String
    var data: BloodReaderProjection
    let command: (BloodCommand) -> Void
    var failure: () -> Void = {}
    var body: some View {
        BloodAppSurface(route: .init(kind: route, id: 0, aux: 0),
                        data: [BloodPayload(topic: "reader", data)],
                        onCommand: command, onFailure: failure)
    }
}

/// The overlay has a view only at each edge. The native content surface
/// continues to own every tap, swipe, zoom, selection and scroll in between.
struct BloodReaderBar: View {
    let top: Bool
    var data: BloodReaderProjection
    var chapter: Chapter? = nil
    let perform: (BloodCommand) -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var dynamicType
    @State private var failure: String?
    @State private var rendererFailed = false

    var body: some View {
        Group {
            if rendererFailed || dynamicType.isAccessibilitySize {
                accessibleBar
            } else {
                BloodReaderSurface(route: top ? "reader-top" : "reader-bottom", data: projection,
                                   command: handle, failure: { rendererFailed = true })
                    .frame(height: 52)
            }
        }
        .background(AppTheme.bar)
        .alert("Could not save bookmark", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("OK") { failure = nil } } message: { Text(failure ?? "") }
    }

    private var projection: BloodReaderProjection {
        var p = data
        p.bookmarkable = chapter != nil
        p.bookmarked = chapter?.bookmark == true
        return p
    }

    private func handle(_ command: BloodCommand) {
        guard command.action == "reader.bookmark" else { perform(command); return }
        guard let chapter else { return }
        let previous = chapter.bookmark
        chapter.bookmark.toggle()
        do { try context.save() }
        catch { chapter.bookmark = previous; failure = error.localizedDescription }
    }

    // Emergency/large-type accessibility adapter for the same service intents.
    // Not used by the ordinary Blood renderer and never synthesizes data.
    private var accessibleBar: some View {
        VStack(alignment: .leading, spacing: 2) {
            if top {
                HStack {
                    fallback("Close", "reader.dismiss", "chevron.backward")
                    Spacer()
                    if data.autoscroll { fallback(data.autoreading ? "Stop auto scroll" : "Auto scroll", "reader.auto", "play.circle") }
                    if data.narration != "disabled" { fallback("Listen", "reader.narrate", "waveform").disabled(data.narration == "preparing") }
                    fallback("Settings", "reader.settings", "slider.horizontal.3")
                    if let chapter { fallback("Bookmark", "reader.bookmark", chapter.bookmark ? "bookmark.fill" : "bookmark") }
                }
                Text(data.title.isEmpty ? data.chapter : data.title).font(.subheadline)
                if !data.title.isEmpty { Text(data.chapter).font(.caption).foregroundStyle(AppTheme.mutedForeground) }
            } else {
                HStack(spacing: 2) {
                    fallback("Previous chapter", "reader.previous", "chevron.backward").disabled(!data.previous)
                    fallback("Chapters", "reader.directory", "list.bullet")
                    Spacer()
                    if data.find { fallback("Find", "reader.find", "magnifyingglass") }
                    if data.comments { fallback("Comments", "reader.comments", "bubble.left.and.bubble.right") }
                    fallback("Next chapter", "reader.next", "chevron.forward").disabled(!data.next)
                }
                if data.manga, data.pageCount > 1 {
                    Slider(value: Binding(get: { Double(data.page) }, set: { perform(.init(action: "reader.seek", id: UInt64($0.rounded()), value: "")) }),
                           in: 0...Double(data.pageCount - 1), step: 1)
                    Text("Page \(data.page + 1) of \(data.pageCount)").font(.caption)
                } else if data.progress >= 0 { Text("\(data.progress)%").font(.caption) }
            }
        }
        .padding(8)
    }

    private func fallback(_ label: String, _ action: String, _ icon: String) -> some View {
        ReaderBarButton(symbol: icon, label: label) { handle(.init(action: action, id: 0, value: "")) }
    }
}

struct ReaderToolbar: View {
    let visible: Bool
    let origin: ReaderChromeOrigin?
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
                BloodReaderBar(top: true, data: projection, chapter: chapter, perform: command)
                    .id(chapterPath)
                    .transition(.readerChrome(from: origin, top: true, reduceMotion: reduceMotion))
            }
            Spacer(minLength: 0)
            if visible && !isListening {
                BloodNovelBottomBar(data: projection, bridge: bridge, chapter: chapter, perform: command)
                    .id(chapterPath)
                    .transition(.readerChrome(from: origin, top: false, reduceMotion: reduceMotion))
            }
        }
    }

    private var projection: BloodReaderProjection {
        var p = BloodReaderProjection()
        p.title = bookTitle ?? ""; p.chapter = chapterName
        p.previous = hasPrevious; p.next = hasNext
        p.narration = !ttsEnabled ? "disabled" : isPreparingTTS ? "preparing" : isListening ? "playing" : "ready"
        p.find = canFind; p.comments = onComments != nil
        return p
    }

    private func command(_ c: BloodCommand) {
        switch c.action {
        case "reader.dismiss": onDismiss()
        case "reader.settings": onSettings()
        case "reader.narrate": if ttsEnabled && !isPreparingTTS { onTTSStart() }
        case "reader.directory": onChapterClick()
        case "reader.find": if canFind { onFind() }
        case "reader.comments": onComments?()
        case "reader.previous": if hasPrevious { onPreviousChapter() }
        case "reader.next": if hasNext { onNextChapter() }
        default: break
        }
    }
}

/// Reading progress is observed only by the bottom surface. Neither the top
/// bar nor WKWebView is reprojected on every paragraph scroll.
private struct BloodNovelBottomBar: View {
    let data: BloodReaderProjection
    let bridge: ReaderContentBridge
    let chapter: Chapter?
    let perform: (BloodCommand) -> Void
    @State private var latest: Int?

    var body: some View {
        var p = data
        let stored = chapter.flatMap { $0.progress.isFinite ? Int(min(100, max(0, $0.progress))) : nil }
        p.progress = latest ?? bridge.lastScrollPosition?.percent ?? stored ?? -1
        return BloodReaderBar(top: false, data: p, perform: perform)
            .onReceive(bridge.paragraphScrollPublisher) { latest = $0.percent }
    }
}

/// Apple's Focus authorization and native color picker are platform services.
/// Their current state is projected back into the Blood settings surface.
@MainActor
func bloodReaderFocusStatus(_ manager: FocusModeManager) -> (text: String, canRequest: Bool) {
    switch manager.authorization {
    case .notDetermined: return ("", true)
    case .unavailable: return ("Focus status is unavailable in this build. Manual Focus remains available.", false)
    case .denied, .restricted: return ("Allow Focus status in iOS Settings > Privacy & Security > Focus.", false)
    case .authorized: return (manager.isFocused ? "Active Focus: \(manager.currentFocusType.displayName)" : "Active Focus: None", false)
    }
}

struct BloodReaderColorRequest: Identifiable {
    let id: UInt64
    let color: UIColor
}

/// Real system color editor; the Blood settings surface supplies the semantic
/// action and receives the selected value. No Swift-rendered color form.
struct BloodReaderColorPicker: UIViewControllerRepresentable {
    let initial: UIColor
    let choose: (UIColor) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(choose: choose) }
    func makeUIViewController(context: Context) -> UIColorPickerViewController {
        let picker = UIColorPickerViewController()
        picker.selectedColor = initial
        picker.supportsAlpha = false
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIColorPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        let choose: (UIColor) -> Void
        init(choose: @escaping (UIColor) -> Void) { self.choose = choose }
        func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
            choose(color)
        }
    }
}
