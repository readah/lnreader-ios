// IconPack.swift
// Selectable icon sets. `AppIcon` replaces `Image(systemName:)` in views; menus
// keep SF Symbols because UIKit builds those rows from a `UIImage`.

import SwiftUI
import UIKit

enum IconPack: String, CaseIterable, Identifiable {
    case swiftIcons = "Swift Icons"
    case paperIcons = "Paper Icons"
    case modernArt = "Modern Art"
    case pastelIcons = "Pastel Icons"

    var id: String { rawValue }
    var displayName: String { rawValue }

    static let storageKey = "appearance.iconPack"
}

enum IconPackCatalog {
    static func paperAsset(for symbol: String) -> String? {
        if let exact = paperMap[symbol] { return "paper_\(exact)" }
        let stripped = symbol
            .replacingOccurrences(of: ".fill", with: "")
            .replacingOccurrences(of: ".circle", with: "")
        if let fallback = paperMap[stripped] { return "paper_\(fallback)" }
        return nil
    }

    static func modernArtAsset(for symbol: String) -> String {
        if let exact = modernArtMap[symbol] { return "art_shape_\(exact)" }
        var hash: Int = 0
        for byte in symbol.utf8 { hash = (hash &* 31 &+ Int(byte)) & 0x7FFFFFFF }
        return "art_shape_\((hash % 72) + 1)"
    }

    static func pastelAsset(for symbol: String) -> String? {
        if let exact = pastelMap[symbol] { return "pastel_\(exact)" }
        let stripped = symbol
            .replacingOccurrences(of: ".fill", with: "")
            .replacingOccurrences(of: ".circle", with: "")
        if let fallback = pastelMap[stripped] { return "pastel_\(fallback)" }
        return nil
    }

    // Paper Icons (@weihuasongguo/variable-width-svg), curated for the SF Symbols
    // this app draws. Anything absent falls back to its SF Symbol.
    private static let paperMap: [String: String] = [
        // Navigation and reading
        "books.vertical": "book_open",
        "book": "book_open",
        "book.fill": "book_open",
        "book.closed.fill": "book_close",
        "book.pages": "book_open",
        "scroll": "note",
        "bookmark": "bookmark",
        "bookmark.fill": "bookmark",
        "highlighter": "pen_tool",
        "text.quote": "text_quote",
        "textformat.size": "align_left",
        "safari": "compass",
        "globe": "earth",
        "clock": "calendar_clock",
        "clock.fill": "calendar_clock",
        "clock.arrow.circlepath": "calendar_clock",
        "calendar": "calendar",
        "bell": "bell_jingle",
        "bell.fill": "bell_jingle",
        "ellipsis": "list",
        "ellipsis.circle": "list",
        "square.grid.2x2": "widget",
        "square.grid.2x2.fill": "widget",
        "rectangle.grid.2x2": "widget",
        "list.number": "list_ordered",
        "list.bullet": "list",
        "text.badge.checkmark": "checklist",
        "textformat.abc": "align_left",
        "bubble.left.and.bubble.right": "messages",
        "photo": "image_exposure",
        "line.3.horizontal.decrease": "filter",
        "line.3.horizontal.decrease.circle": "filter",
        "line.3.horizontal.decrease.circle.fill": "filter",
        "text.magnifyingglass": "search",
        "magnifyingglass": "search",
        "link": "link",

        // Actions
        "trash": "delete",
        "trash.fill": "delete",
        "arrow.down.circle": "download",
        "arrow.down.circle.fill": "download",
        "arrow.down.doc.fill": "download",
        "square.and.arrow.down": "import",
        "square.and.arrow.up": "share",
        "arrow.clockwise": "refresh",
        "arrow.clockwise.circle": "refresh",
        "arrow.clockwise.circle.fill": "refresh",
        "arrow.counterclockwise": "undo",
        "arrow.uturn.backward.circle.fill": "undo",
        "arrow.triangle.2.circlepath": "refresh",
        "arrow.triangle.swap": "exchange",
        "arrow.up.arrow.down": "switch",
        "arrow.up.and.down.and.arrow.left.and.right": "move",
        "rectangle.split.3x1": "distribute_horizontal",
        "lock.fill": "package",
        "lock": "package",
        "arrow.up.arrow.down.circle": "sort",
        "dice": "sort",
        "dice.fill": "sort",
        "hand.thumbsdown": "feedback",
        "rectangle.portrait.and.arrow.right": "logout",
        "rectangle.portrait.and.arrow.right.fill": "logout",
        "arrow.up": "arrow_up",
        "arrow.up.to.line": "arrow_up",
        "arrow.up.right.square": "arrow_up_right",
        "arrow.down": "arrow_down",
        "arrow.right": "arrow_right",
        "chevron.right": "caret_right",
        "chevron.forward": "caret_right",
        "chevron.left": "caret_left",
        "chevron.backward": "caret_left",
        "chevron.up": "chevron_up",
        "chevron.down": "chevron_down",
        "chevron.up.chevron.down": "chevron_down",
        "checkmark": "check",
        "checkmark.circle": "check",
        "checkmark.circle.fill": "check",
        "xmark": "close",
        "xmark.circle.fill": "close_circle",
        "plus.circle": "add_circle",
        "minus": "clear",
        "pencil": "edit",
        "slider.horizontal.3": "sliders",
        "externaldrive": "save",
        "externaldrive.badge.checkmark": "save",
        "paintbrush": "pen_tool",
        "location.fill": "location_pin",
        "hyphen": "clear",

        // Status and info
        "exclamationmark.circle": "warning",
        "exclamationmark.circle.fill": "warning",
        "exclamationmark.triangle": "warning",
        "exclamationmark.triangle.fill": "warning",
        "exclamationmark.shield": "warning",
        "info.circle": "help_circle",
        "info.circle.fill": "help_circle",
        "questionmark.circle": "help_circle",
        "stop.fill": "stop",
        "stop.circle.fill": "stop",
        "hand.thumbsup": "approval",
        "hand.thumbsup.fill": "approval",

        // TTS and media
        "waveform": "activity",
        "waveform.badge.plus": "microphone",
        "headphones": "microphone",
        "mic.fill": "microphone",
        "pause.circle": "pause",
        "pause.circle.fill": "pause",
        "pause.fill": "pause",
        "play": "play",
        "play.fill": "play",
        "play.circle": "play_circle",
        "play.circle.fill": "play_circle",
        "circle": "circle",
        "circle.fill": "circle",
        "moon.zzz": "moon",
        "moon.zzz.fill": "moon",
        "moon.fill": "moon",
        "sun.min": "sun",
        "sun.max": "sun",
        "sparkles": "sparkle",

        // People
        "person.crop.circle": "user",
        "person.crop.circle.fill": "user",
        "person.crop.circle.badge.plus": "user",
        "person.crop.circle.badge.questionmark": "user",
        "person.badge.key": "user",
        "person.2": "users",
        "person.2.fill": "users",
        "hand.point.up.left": "approval",

        // Metrics and storage
        "chart.bar": "activity",
        "chart.bar.fill": "activity",
        "chart.pie": "image_mosaic",
        "percent": "calculator",
        "number": "calculator",
        "icloud.fill": "cloud",
        "cloud": "cloud",
        "iphone": "widget",
        "eye": "eye",
        "eye.slash": "eye_off",
        "eye.slash.fill": "eye_off",
        "briefcase.fill": "backpack",
        "bed.double.fill": "bed",
        "wand.and.rays": "sparkle",
        "doc.on.doc": "copy",
        "doc.on.clipboard": "copy"
    ]

    // A fixed shape per symbol, so the same action always looks the same.
    private static let modernArtMap: [String: Int] = [
        "books.vertical": 1,
        "book.fill": 1,
        "book.closed.fill": 1,
        "book.pages": 1,
        "clock": 2,
        "clock.fill": 2,
        "arrow.clockwise": 3,
        "arrow.clockwise.circle": 3,
        "arrow.clockwise.circle.fill": 3,
        "arrow.triangle.2.circlepath": 3,
        "arrow.counterclockwise": 4,
        "arrow.uturn.backward.circle.fill": 4,
        "person.2": 5,
        "person.2.fill": 5,
        "person.crop.circle": 6,
        "person.crop.circle.fill": 6,
        "person.crop.circle.badge.plus": 6,
        "person.badge.key": 6,
        "trash": 7,
        "trash.fill": 7,
        "arrow.down.circle": 8,
        "arrow.down.circle.fill": 8,
        "arrow.down.doc.fill": 8,
        "bookmark": 9,
        "bookmark.fill": 9,
        "square.and.arrow.down": 10,
        "square.and.arrow.up": 11,
        "bell": 12,
        "bell.fill": 12,
        "safari": 13,
        "globe": 13,
        "magnifyingglass": 14,
        "text.magnifyingglass": 14,
        "checkmark": 15,
        "checkmark.circle": 15,
        "checkmark.circle.fill": 15,
        "xmark": 16,
        "xmark.circle.fill": 16,
        "plus.circle": 17,
        "minus": 17,
        "exclamationmark.triangle": 18,
        "exclamationmark.triangle.fill": 18,
        "exclamationmark.circle": 18,
        "info.circle": 19,
        "info.circle.fill": 19,
        "waveform": 20,
        "waveform.badge.plus": 20,
        "headphones": 20,
        "pause.circle": 21,
        "pause.fill": 21,
        "stop.fill": 22,
        "stop.circle.fill": 22,
        "chart.bar.fill": 23,
        "chart.pie": 24,
        "pencil": 25,
        "slider.horizontal.3": 26,
        "line.3.horizontal.decrease": 27,
        "chevron.right": 28,
        "chevron.left": 29,
        "chevron.up": 30,
        "chevron.down": 31,
        "square.grid.2x2": 32,
        "rectangle.grid.2x2": 32,
        "list.number": 33,
        "highlighter": 34,
        "text.quote": 35,
        "sparkles": 36,
        "moon.zzz": 37,
        "sun.max": 38,
        "eye.slash": 39,
        "icloud.fill": 40,
        "externaldrive": 41,
        "location.fill": 42,
        "arrow.up": 43,
        "arrow.down": 44,
        "arrow.right": 45,
        "arrow.up.arrow.down": 46,
        "paintbrush": 47,
        "hand.thumbsup": 48,
        "ellipsis": 49,
        "ellipsis.circle": 49
    ]

    // Pure flat pastel icons covering every SF Symbol used across LNReader.
    private static let pastelMap: [String: String] = [
        // Navigation and reading
        "books.vertical": "bookshelf",
        "book": "book_open",
        "book.fill": "book_open",
        "book.pages": "book_open",
        "book.closed": "book_closed",
        "book.closed.fill": "book_closed",
        "scroll": "scroll",
        "bookmark": "bookmark",
        "bookmark.fill": "bookmark",
        "highlighter": "highlighter",
        "text.quote": "quote",
        "textformat.size": "text_size",
        "textformat.abc": "text_abc",
        "bold": "bold",
        "text.justify": "text_justify",
        "text.word.spacing": "word_spacing",
        "arrow.up.and.down.text.horizontal": "line_spacing",
        "character.cursor.ibeam": "cursor_ibeam",
        "rectangle.portrait.split.2x1": "split_page",
        "rectangle.split.3x1": "split_columns",
        "safari": "compass",
        "globe": "globe",
        "clock": "clock",
        "clock.fill": "clock",
        "clock.arrow.circlepath": "clock_history",
        "calendar": "calendar",
        "bell": "bell",
        "bell.fill": "bell",
        "ellipsis": "more_grid",
        "ellipsis.circle": "more_grid",
        "square.grid.2x2": "grid",
        "square.grid.2x2.fill": "grid",
        "rectangle.grid.2x2": "grid",
        "list.number": "list_number",
        "list.bullet": "list_bullet",
        "checklist": "checklist",
        "text.badge.checkmark": "checklist",
        "bubble.left.and.bubble.right": "comments",
        "photo": "photo",
        "photo.on.rectangle": "photo",
        "line.3.horizontal.decrease": "filter",
        "line.3.horizontal.decrease.circle": "filter",
        "line.3.horizontal.decrease.circle.fill": "filter",
        "text.magnifyingglass": "search",
        "magnifyingglass": "search",
        "link": "link",

        // Actions
        "trash": "trash",
        "trash.fill": "trash",
        "arrow.down.circle": "download",
        "arrow.down.circle.fill": "download",
        "arrow.down.doc.fill": "download",
        "square.and.arrow.down": "import",
        "square.and.arrow.up": "share",
        "arrow.clockwise": "refresh",
        "arrow.clockwise.circle": "refresh",
        "arrow.clockwise.circle.fill": "refresh",
        "arrow.triangle.2.circlepath": "refresh",
        "arrow.counterclockwise": "undo",
        "arrow.uturn.backward.circle.fill": "undo",
        "arrow.triangle.swap": "swap",
        "arrow.left.arrow.right": "swap",
        "arrow.left.and.right": "swap",
        "arrow.up.arrow.down": "sort",
        "arrow.up.arrow.down.circle": "sort",
        "arrow.up.and.down": "sort",
        "arrow.up.and.down.and.arrow.left.and.right": "move",
        "lock": "lock",
        "lock.fill": "lock",
        "dice": "dice",
        "dice.fill": "dice",
        "hand.thumbsdown": "thumbs_down",
        "hand.thumbsup": "thumbs_up",
        "hand.thumbsup.fill": "thumbs_up",
        "hand.point.up.left": "hand_tap",
        "rectangle.portrait.and.arrow.right": "logout",
        "rectangle.portrait.and.arrow.right.fill": "logout",
        "arrow.up": "arrow_up",
        "arrow.up.circle": "arrow_up",
        "arrow.up.to.line": "arrow_up_line",
        "arrow.up.right.square": "arrow_up_right",
        "arrow.down": "arrow_down",
        "arrow.down.to.line": "arrow_down_line",
        "arrow.right": "arrow_right",
        "arrow.right.circle": "arrow_right",
        "chevron.right": "chevron_right",
        "chevron.forward": "chevron_right",
        "chevron.left": "chevron_left",
        "chevron.backward": "chevron_left",
        "chevron.up": "chevron_up",
        "chevron.down": "chevron_down",
        "chevron.up.chevron.down": "chevron_up_down",
        "checkmark": "check",
        "checkmark.circle": "check_circle",
        "checkmark.circle.fill": "check_circle",
        "checkmark.seal": "check_seal",
        "xmark": "close",
        "xmark.circle.fill": "close_circle",
        "plus": "plus",
        "plus.circle": "plus_circle",
        "minus": "minus",
        "hyphen": "minus",
        "pencil": "pencil",
        "slider.horizontal.3": "sliders",
        "gearshape": "gear",
        "folder": "folder",
        "externaldrive": "drive",
        "externaldrive.badge.checkmark": "drive",
        "paintbrush": "paintbrush",
        "paintpalette": "palette",
        "location.fill": "pin",
        "doc.on.doc": "copy",
        "doc.on.clipboard": "copy",

        // Status and info
        "exclamationmark.circle": "alert_circle",
        "exclamationmark.circle.fill": "alert_circle",
        "exclamationmark.triangle": "warning",
        "exclamationmark.triangle.fill": "warning",
        "exclamationmark.shield": "warning",
        "info.circle": "info",
        "info.circle.fill": "info",
        "questionmark.circle": "help",
        "circle": "circle",
        "circle.fill": "circle",
        "circle.dotted": "circle_dotted",

        // TTS and media
        "waveform": "waveform",
        "waveform.badge.plus": "waveform",
        "headphones": "headphones",
        "mic.fill": "mic",
        "pause": "pause",
        "pause.circle": "pause",
        "pause.circle.fill": "pause",
        "pause.fill": "pause",
        "play": "play",
        "play.fill": "play",
        "play.circle": "play",
        "play.circle.fill": "play",
        "stop.fill": "stop",
        "stop.circle.fill": "stop",
        "moon.zzz": "moon",
        "moon.zzz.fill": "moon",
        "moon.fill": "moon",
        "sun.min": "sun",
        "sun.max": "sun",
        "sparkles": "sparkles",
        "wand.and.rays": "sparkles",
        "speedometer": "speed",
        "hare": "hare",
        "tortoise": "tortoise",

        // People
        "person.crop.circle": "user",
        "person.crop.circle.fill": "user",
        "person.crop.circle.badge.plus": "user",
        "person.crop.circle.badge.questionmark": "user",
        "person.badge.key": "user",
        "person.2": "users",
        "person.2.fill": "users",

        // Metrics and storage
        "chart.bar": "chart_bar",
        "chart.bar.fill": "chart_bar",
        "chart.pie": "chart_pie",
        "percent": "percent",
        "number": "number",
        "icloud.fill": "cloud",
        "cloud": "cloud",
        "iphone": "iphone",
        "eye": "eye",
        "eye.slash": "eye_off",
        "eye.slash.fill": "eye_off",
        "briefcase.fill": "briefcase",
        "bed.double.fill": "bed"
    ]
}

/// An SF Symbol name drawn from the selected icon pack.
struct AppIcon: View {
    let systemName: String
    var size: CGFloat = 17
    var renderingMode: Image.TemplateRenderingMode = .template

    @AppStorage(IconPack.storageKey) private var packRaw = IconPack.swiftIcons.rawValue
    @ScaledMetric private var scaledSize: CGFloat

    init(
        systemName: String,
        size: CGFloat = 17,
        relativeTo style: Font.TextStyle = .body,
        renderingMode: Image.TemplateRenderingMode = .template
    ) {
        self.systemName = systemName
        self.size = size
        self.renderingMode = renderingMode
        _scaledSize = ScaledMetric(wrappedValue: size, relativeTo: style)
    }

    var body: some View {
        switch IconPack(rawValue: packRaw) ?? .swiftIcons {
        case .swiftIcons:
            Image(systemName: systemName)
        case .paperIcons:
            if let asset = IconPackCatalog.paperAsset(for: systemName) {
                assetImage(asset, mode: renderingMode)
            } else {
                Image(systemName: systemName)
            }
        case .modernArt:
            assetImage(IconPackCatalog.modernArtAsset(for: systemName), mode: renderingMode)
        case .pastelIcons:
            if let asset = IconPackCatalog.pastelAsset(for: systemName) {
                assetImage(asset, mode: .original, scale: 1.30)
            } else {
                Image(systemName: systemName)
            }
        }
    }

    private func assetImage(_ name: String, mode: Image.TemplateRenderingMode, scale: CGFloat = 1.0) -> some View {
        let effective = scaledSize * scale
        return Image(name)
            .renderingMode(mode)
            .resizable()
            .scaledToFit()
            .frame(width: effective, height: effective)
    }
}

/// A `Label` whose icon follows the selected pack. Menu and context-menu rows
/// keep `Label(_:systemImage:)`: UIKit renders those from a `UIImage`.
struct AppLabel: View {
    let title: String
    let systemName: String
    var size: CGFloat
    var relativeTo: Font.TextStyle

    init(
        _ title: String,
        systemName: String,
        size: CGFloat = 17,
        relativeTo style: Font.TextStyle = .body
    ) {
        self.title = title
        self.systemName = systemName
        self.size = size
        self.relativeTo = style
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            AppIcon(systemName: systemName, size: size, relativeTo: relativeTo)
        }
    }
}

/// A `Label` whose icon follows the selected pack, including inside native UIKit
/// `Menu`, `.contextMenu`, and `.swipeActions` rows.
struct AppMenuLabel: View {
    let title: String
    let systemName: String

    @AppStorage(IconPack.storageKey) private var packRaw = IconPack.swiftIcons.rawValue

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemName = systemImage
    }

    var body: some View {
        let pack = IconPack(rawValue: packRaw) ?? .swiftIcons
        if let img = IconPackCatalog.menuImage(for: systemName, pack: pack) {
            Label {
                Text(title)
            } icon: {
                Image(uiImage: img)
                    .renderingMode(pack == .pastelIcons ? .original : .template)
            }
        } else {
            Label(title, systemImage: systemName)
        }
    }
}

/// Drop-in replacement for `Button(_:systemImage:role:action:)` inside `Menu`,
/// `.contextMenu`, and `.swipeActions` so menu rows render the active icon pack
/// (including flat full-color Pastel icons).
struct AppMenuButton: View {
    let title: String
    let systemName: String
    let role: ButtonRole?
    let action: () -> Void

    init(
        _ title: String,
        systemImage: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemName = systemImage
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            AppMenuLabel(title, systemImage: systemName)
        }
    }
}

extension IconPackCatalog {
    nonisolated(unsafe) private static let menuImageCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 512
        return cache
    }()

    /// Pre-renders an asset icon at a crisp menu-row size (`22pt` for Pastel,
    /// `19pt` for Paper / Modern Art) so UIKit's `UIMenu` displays it at the
    /// exact right dimensions and preserves original pastel colors.
    static func menuImage(for symbol: String, pack: IconPack) -> UIImage? {
        guard pack != .swiftIcons else { return nil }
        let assetName: String?
        let targetSide: CGFloat
        let renderingMode: UIImage.RenderingMode

        switch pack {
        case .swiftIcons:
            return nil
        case .paperIcons:
            assetName = paperAsset(for: symbol)
            targetSide = 19
            renderingMode = .alwaysTemplate
        case .modernArt:
            assetName = modernArtAsset(for: symbol)
            targetSide = 19
            renderingMode = .alwaysTemplate
        case .pastelIcons:
            assetName = pastelAsset(for: symbol)
            targetSide = 22
            renderingMode = .alwaysOriginal
        }

        guard let assetName else { return nil }
        let key = "\(pack.rawValue)|\(assetName)|\(Int(targetSide))" as NSString
        if let cached = menuImageCache.object(forKey: key) {
            return cached
        }
        guard let source = UIImage(named: assetName) else { return nil }

        let canvasSize = CGSize(width: targetSide, height: targetSide)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)
        let rendered = renderer.image { _ in
            let srcSize = source.size
            let aspect = (srcSize.width > 0 && srcSize.height > 0) ? (srcSize.width / srcSize.height) : 1.0
            let drawW: CGFloat
            let drawH: CGFloat
            if aspect >= 1.0 {
                drawW = targetSide
                drawH = targetSide / aspect
            } else {
                drawH = targetSide
                drawW = targetSide * aspect
            }
            let rect = CGRect(
                x: (targetSide - drawW) * 0.5,
                y: (targetSide - drawH) * 0.5,
                width: drawW,
                height: drawH
            )
            source.draw(in: rect)
        }.withRenderingMode(renderingMode)

        menuImageCache.setObject(rendered, forKey: key)
        return rendered
    }
}

/// The tab bar only accepts a `Label` for its icon and title, so this returns
/// one directly instead of wrapping `AppIcon` in another view.
struct AppTabLabel: View {
    let title: String
    let systemName: String

    @AppStorage(IconPack.storageKey) private var packRaw = IconPack.swiftIcons.rawValue

    var body: some View {
        switch IconPack(rawValue: packRaw) ?? .swiftIcons {
        case .swiftIcons:
            Label(title, systemImage: systemName)
        case .paperIcons:
            if let asset = IconPackCatalog.paperAsset(for: systemName) {
                Label {
                    Text(title)
                } icon: {
                    Image(asset).renderingMode(.template)
                }
            } else {
                Label(title, systemImage: systemName)
            }
        case .modernArt:
            Label {
                Text(title)
            } icon: {
                Image(IconPackCatalog.modernArtAsset(for: systemName)).renderingMode(.template)
            }
        case .pastelIcons:
            if let asset = IconPackCatalog.pastelAsset(for: systemName) {
                Label {
                    Text(title)
                } icon: {
                    Image(asset).renderingMode(.original)
                }
            } else {
                Label(title, systemImage: systemName)
            }
        }
    }
}
