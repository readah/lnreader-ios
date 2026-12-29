import SwiftUI

#if os(iOS)
import UIKit
#endif

// MARK: - App Theme

/// Semantic color tokens for the LNReader app.
///
/// Use these instead of raw `Color` literals so the palette can be
/// updated in a single place.
enum AppTheme {

    // The two reading-room palettes are shared by native chrome and Blood.
    // Reader page themes and user-selected cover tints are intentionally separate.
    static let canvas = adaptive(light: 0xF3EFE5, dark: 0x181D19)
    static let bar = adaptive(light: 0xFAF7ED, dark: 0x131814)
    static let panel = adaptive(light: 0xE8E9DF, dark: 0x242B24)
    static let raised = adaptive(light: 0xDFE3D6, dark: 0x30382F)
    static let subtleBorder = adaptive(light: 0xC3CABC, dark: 0x414A40)
    static let foreground = adaptive(light: 0x252E24, dark: 0xF3EEE0)
    static let mutedForeground = adaptive(light: 0x4B594D, dark: 0xB7BFB0)
    static let quietForeground = adaptive(light: 0x566753, dark: 0x929C8E)
    static let sage = adaptive(light: 0x446039, dark: 0xB9CBA4)
    static let selectionAccent = Color("AccentColor")
    // Slightly lighter than prototype tint: normal-size accent text must clear 4.5:1.
    static let selectionSurface = adaptive(light: 0xF3E4D6, dark: 0x392D25)
    static let accent = selectionAccent
    static let primaryFill = selectionAccent
    static let onPrimaryFill = adaptive(light: 0xFFF5E6, dark: 0x28201A)
    static let controlFill = selectionAccent
    static let surface = panel

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        func rgb(_ value: UInt32) -> Color {
            Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
        }
        return Color(light: rgb(light), dark: rgb(dark))
    }

    // MARK: Reader

    /// Warm, paper-like background for the reader view.
    static let readerBackground = Color(
        light: Color(hue: 0.10, saturation: 0.08, brightness: 0.98),
        dark: Color(hue: 0.10, saturation: 0.05, brightness: 0.12)
    )

    /// Primary text color for the reader view.
    static let readerText = Color(
        light: Color(hue: 0.0, saturation: 0.0, brightness: 0.12),
        dark: Color(hue: 0.0, saturation: 0.0, brightness: 0.90)
    )

    // MARK: Surface & Text

    /// Quiet inset card background.
    static let cardBackground = surface

    /// Hairline outline for cards and avatars.
    static let hairline = subtleBorder

    // MARK: Semantic

    /// Destructive action color (delete, remove, failed state).
    ///
    /// Red is intentionally rare: use it only where the user must recognize a
    /// destructive or failed outcome, never for decoration or ordinary accents.
    static let destructive = Color.red

    /// Recoverable problems: a paused job, a failed preview, a bulk delete
    /// that sits beside the red single delete.
    static let warning = Color.orange
}

/// The app's canvas appearance, independent of the reader's own page themes.
enum AppColorScheme: String, CaseIterable, Identifiable {
    case dark, light, system
    static let key = "appearance.colorScheme"
    var id: Self { self }
    var title: String { rawValue.capitalized }
    var value: ColorScheme? {
        switch self {
        case .dark: .dark
        case .light: .light
        case .system: nil
        }
    }
}

// MARK: - Switches

/// The app's switch: the stock switch with the `controlFill` track. Applied
/// once at the root with `.toggleStyle(AppToggleStyle())`, which reaches every
/// toggle without a root `.tint`, so buttons keep the primary accent and their
/// roles. Toggles inside menus still draw as checkmarks.
struct AppToggleStyle: ToggleStyle {
    @Environment(\.noLiquidGlass) private var classic
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ViewBuilder func makeBody(configuration: Configuration) -> some View {
        if classic && !dynamicTypeSize.isAccessibilitySize && !voiceOver {
            Toggle(configuration).toggleStyle(ClassicToggleStyle())
        } else {
            Toggle(configuration).toggleStyle(.switch).tint(AppTheme.controlFill)
        }
    }
}

// MARK: - Sliding selection

/// Shared by the library, source catalogues, reader settings, and options sheets.
/// Supports both tap-to-switch and continuous drag-to-scrub.
struct AppSlidingPicker<Selection: Hashable>: View {
    let title: String
    @Binding var selection: Selection
    let options: [Selection]
    let label: (Selection) -> String

    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.layoutDirection) private var layoutDirection

    @State private var isDragging = false
    @State private var dragX: CGFloat?

    private var selectedIndex: Int {
        options.firstIndex(of: selection) ?? 0
    }

    private var selectionSpring: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.18)
    }

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                accessibilityStack
            } else {
                horizontalBar
            }
        }
        .hapticFeedback(.selection, trigger: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    // MARK: - Horizontal selection

    private var horizontalBar: some View {
        let inset: CGFloat = 4
        let barHeight: CGFloat = 52

        return GeometryReader { geo in
            let count = max(options.count, 1)
            let innerWidth = max(1, geo.size.width - inset * 2)
            let segmentWidth = innerWidth / CGFloat(count)
            let maxOffset = max(0, innerWidth - segmentWidth)

            let visualIndex = layoutDirection == .rightToLeft
                ? (count - 1 - selectedIndex)
                : selectedIndex
            let restingX = CGFloat(visualIndex) * segmentWidth

            let selectionX: CGFloat = {
                guard let dragX else { return restingX }
                let centered = dragX - inset - segmentWidth * 0.5
                if centered < 0 { return dampedOverdrag(centered) }
                if centered > maxOffset { return maxOffset + dampedOverdrag(centered - maxOffset) }
                return centered
            }()

            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(AppTheme.panel)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(AppTheme.subtleBorder, lineWidth: 1)
                    }

                RoundedRectangle(cornerRadius: 7)
                    .fill(AppTheme.selectionSurface)
                    .frame(width: segmentWidth, height: barHeight - inset * 2)
                    .offset(x: inset + selectionX)
                    .allowsHitTesting(false)

                // Segment labels
                HStack(spacing: 0) {
                    ForEach(options, id: \.self) { option in
                        let isSelected = selection == option
                        Button {
                            withAnimation(selectionSpring) { selection = option }
                        } label: {
                            Text(label(option))
                                .font(Typography.subheadline)
                                .fontWeight(isSelected ? .semibold : .regular)
                                .foregroundStyle(isSelected ? AppTheme.selectionAccent : AppTheme.mutedForeground)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(AppPlainButtonStyle())
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(inset)
            }
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard abs(value.translation.width) >= abs(value.translation.height) * 0.8 else { return }
                        if !isDragging {
                            withAnimation(reduceMotion ? nil : .spring(duration: 0.2, bounce: 0.15)) {
                                isDragging = true
                            }
                        }
                        dragX = value.location.x

                        let localX = min(max(value.location.x - inset, 0), innerWidth - 0.01)
                        let rawIdx = min(max(Int(localX / segmentWidth), 0), count - 1)
                        let logicalIdx = layoutDirection == .rightToLeft ? (count - 1 - rawIdx) : rawIdx
                        if options.indices.contains(logicalIdx), options[logicalIdx] != selection {
                            selection = options[logicalIdx]
                        }
                    }
                    .onEnded { _ in
                        withAnimation(selectionSpring) {
                            isDragging = false
                            dragX = nil
                        }
                    }
            )
            .animation(isDragging && !reduceMotion ? .interactiveSpring(response: 0.14, dampingFraction: 0.88) : selectionSpring, value: selectionX)
            .animation(selectionSpring, value: selection)
        }
        .frame(height: barHeight)
    }

    // MARK: - Accessibility Vertical Fallback

    private var accessibilityStack: some View {
        VStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection == option
                Button {
                    withAnimation(selectionSpring) { selection = option }
                } label: {
                    Text(label(option))
                        .font(Typography.body)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .foregroundStyle(isSelected ? AppTheme.selectionAccent : AppTheme.mutedForeground)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 7)
                                    .fill(AppTheme.selectionSurface)
                                    .matchedGeometryEffect(id: "selection", in: indicator)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(AppPlainButtonStyle())
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(AppTheme.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(AppTheme.subtleBorder, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .animation(selectionSpring, value: selection)
    }

    private func dampedOverdrag(_ excess: CGFloat) -> CGFloat {
        let sign: CGFloat = excess < 0 ? -1 : 1
        let magnitude = abs(excess)
        return sign * (4.0 * magnitude / (magnitude + 36.0))
    }
}

// MARK: - Adaptive Color Helper

extension Color {
    /// Creates a color that adapts between light and dark appearances.
    init(light: Color, dark: Color) {
        #if os(iOS)
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(dark)
                : UIColor(light)
        })
        #elseif os(macOS)
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(dark)
                : NSColor(light)
        })
        #else
        self = light
        #endif
    }
}

// MARK: - Typography

/// Typographic scale for the LNReader app.
///
/// Provides a consistent set of fonts sized for the app's
/// information hierarchy — from large titles down to small captions.
enum Typography {

    // Every token is a text style, so the scale follows the user's Dynamic Type
    // setting. The point sizes in the comments are the default (Large) sizes.

    /// Editorial screen title; custom relative sizing retains Dynamic Type.
    static let largeTitle: Font = .custom("Georgia", size: 39, relativeTo: .largeTitle)

    /// Section heading — 22pt semibold sans.
    static let title: Font = .system(.title2, weight: .semibold)

    static let navigationTitle: Font = .system(.headline, weight: .semibold)

    /// Row / card heading — 17pt semibold.
    static let headline: Font = .headline

    /// Body text — 15pt regular.
    static let body: Font = .subheadline

    /// Interactive controls — the same 15pt face as `body`, named for the
    /// UI-sans role it plays in the classic (non-glass) surface system.
    static let subheadline: Font = .subheadline

    /// Captions and metadata — 13pt medium.
    static let caption: Font = .footnote.weight(.medium)

    /// Smallest text — 11pt regular.
    static let small: Font = .caption2
}

extension View {
    /// Keeps native navigation behavior while styling the screen's actual bar
    /// and navigation item, rather than an appearance proxy SwiftUI can override.
    func appNavigationTitle(_ title: Text, onTitleVerticalSwipe: (() -> Void)? = nil) -> some View {
        #if os(iOS)
        self
            .scrollContentBackground(.hidden)
            .appBackdrop()
            .accentColor(AppTheme.accent)
            .navigationTitle(title)
            .preference(key: AppScreenTitleKey.self, value: title)
            .environment(\.appScreenTitle, title)
            .modifier(AppTitleSwipePreference(action: onTitleVerticalSwipe))
            .appNavigationChrome()
            .background {
                NavigationTitleFontBridge(onTitleVerticalSwipe: onTitleVerticalSwipe)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        #else
        self
            .scrollContentBackground(.hidden)
            .appBackdrop()
            .accentColor(AppTheme.accent)
            .navigationTitle(title)
        #endif
    }

    func appNavigationTitle(_ title: LocalizedStringKey, onTitleVerticalSwipe: (() -> Void)? = nil) -> some View {
        appNavigationTitle(Text(title), onTitleVerticalSwipe: onTitleVerticalSwipe)
    }

    @_disfavoredOverload
    func appNavigationTitle<S: StringProtocol>(_ title: S, onTitleVerticalSwipe: (() -> Void)? = nil) -> some View {
        appNavigationTitle(Text(title), onTitleVerticalSwipe: onTitleVerticalSwipe)
    }
}

#if os(iOS)
private struct NavigationTitleFontBridge: UIViewControllerRepresentable {
    var onTitleVerticalSwipe: (() -> Void)?

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.onTitleVerticalSwipe = onTitleVerticalSwipe
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.onTitleVerticalSwipe = onTitleVerticalSwipe
        controller.refresh()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.removeTitleSwipe()
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var onTitleVerticalSwipe: (() -> Void)?
        private weak var swipeBar: UINavigationBar?
        private weak var swipeHost: UIView?
        private var titlePan: UIPanGestureRecognizer?
        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
                (controller: Controller, _: UITraitCollection) in
                controller.refresh()
            }
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            refresh()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            refresh()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            applyFonts()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            removeTitleSwipe()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            applyFonts()
        }

        func refresh() {
            applyFonts()
            // SwiftUI may configure the navigation item later in this update.
            DispatchQueue.main.async { [weak self] in self?.applyFonts() }
        }

        private func applyFonts() {
            guard let navigationController else { return }
            var owner: UIViewController = self
            while let parent = owner.parent, parent !== navigationController {
                owner = parent
            }
            // An outgoing or offscreen screen must not restyle the current bar.
            guard navigationController.topViewController === owner else { return }

            let large = UIFontMetrics(forTextStyle: .largeTitle).scaledFont(
                for: UIFont(name: "Georgia", size: 39) ?? .systemFont(ofSize: 39),
                compatibleWith: traitCollection
            )
            let inline = navigationFont(size: 17, weight: .semibold, style: .headline)
            let bar = navigationController.navigationBar
            let item = owner.navigationItem
            updateTitleSwipe(on: bar)

            func update(
                _ appearance: UINavigationBarAppearance?,
                set: (UINavigationBarAppearance) -> Void
            ) {
                guard let appearance else { return }
                let hasLargeFont = (appearance.largeTitleTextAttributes[.font] as? UIFont)?.isEqual(large) == true
                let hasInlineFont = (appearance.titleTextAttributes[.font] as? UIFont)?.isEqual(inline) == true
                guard !hasLargeFont || !hasInlineFont else { return }
                let copy = appearance.copy()
                copy.largeTitleTextAttributes[.font] = large
                copy.titleTextAttributes[.font] = inline
                set(copy)
            }

            // Preserve nil states and their native transparent/compact fallbacks.
            // Item appearances take precedence over the bar's entire appearance.
            update(bar.standardAppearance) { bar.standardAppearance = $0 }
            update(bar.scrollEdgeAppearance) { bar.scrollEdgeAppearance = $0 }
            update(bar.compactAppearance) { bar.compactAppearance = $0 }
            update(bar.compactScrollEdgeAppearance) { bar.compactScrollEdgeAppearance = $0 }
            update(item.standardAppearance) { item.standardAppearance = $0 }
            update(item.scrollEdgeAppearance) { item.scrollEdgeAppearance = $0 }
            update(item.compactAppearance) { item.compactAppearance = $0 }
            update(item.compactScrollEdgeAppearance) { item.compactScrollEdgeAppearance = $0 }
        }

        private func updateTitleSwipe(on bar: UINavigationBar) {
            guard onTitleVerticalSwipe != nil else {
                removeTitleSwipe()
                return
            }
            guard let host = bar.window else { return }
            guard swipeBar !== bar || swipeHost !== host || titlePan == nil else { return }
            removeTitleSwipe()
            let pan = UIPanGestureRecognizer(target: self, action: #selector(titleSwiped(_:)))
            pan.maximumNumberOfTouches = 1
            // The touch that starts on the title is aimed at the mode, not at
            // the list behind the glass: take it, do not share it.
            pan.cancelsTouchesInView = true
            pan.delegate = self
            // Glass chrome can hit-test through the bar. Observe from its window,
            // but accept only touches on the visible title below.
            host.addGestureRecognizer(pan)
            swipeHost = host
            swipeBar = bar
            titlePan = pan
        }

        func removeTitleSwipe() {
            if let titlePan { swipeHost?.removeGestureRecognizer(titlePan) }
            releaseScrolls()
            titlePan = nil
            swipeBar = nil
            swipeHost = nil
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let bar = swipeBar else { return false }
            // Restrict the recognizer to the visible large-title text, not the
            // toolbar buttons or the scroll view beneath the navigation bar.
            func titleFrame(in view: UIView) -> CGRect? {
                guard !view.isHidden, view.alpha > 0.01 else { return nil }
                if let label = view as? UILabel,
                   label.text?.isEmpty == false,
                   label.font.pointSize >= 24 {
                    let frame = label.convert(label.bounds, to: bar)
                    if frame.intersects(bar.bounds) { return frame }
                }
                for child in view.subviews {
                    if let frame = titleFrame(in: child) { return frame }
                }
                return nil
            }
            if let frame = titleFrame(in: bar) {
                return frame.insetBy(dx: -8, dy: -6).contains(touch.location(in: bar))
            }
            // iOS can host the large title in a private SwiftUI-backed view,
            // not a UILabel. Use that title container's bounds as a fallback.
            func largeTitleFrame(in view: UIView) -> CGRect? {
                guard !view.isHidden, view.alpha > 0.01 else { return nil }
                if String(describing: type(of: view)).contains("LargeTitle"),
                   view.bounds.width > 0, view.bounds.height > 0 {
                    return view.convert(view.bounds, to: bar)
                }
                for child in view.subviews {
                    if let frame = largeTitleFrame(in: child) { return frame }
                }
                return nil
            }
            guard let frame = largeTitleFrame(in: bar) else { return false }
            return frame.intersection(bar.bounds).contains(touch.location(in: bar))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: swipeBar)
            return abs(velocity.y) > abs(velocity.x) * 1.5
        }

        @objc private func titleSwiped(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .began:
                stallScrolls(under: pan)
            case .ended:
                releaseScrolls()
                let translation = pan.translation(in: swipeBar)
                guard LibrarySwipeInteraction.isTitleSwipe(horizontal: translation.x, vertical: translation.y) else { return }
                onTitleVerticalSwipe?()
            case .cancelled, .failed:
                releaseScrolls()
            default:
                break
            }
        }

        /// Scroll views under the title, and the offset each had before the
        /// drag. A swipe on the title switches library mode; the same touch
        /// also reaches the list behind the glass bar, and a mode switch that
        /// scrolls the library on its way out reads as two things at once.
        private var stalledScrolls: [(scroll: UIScrollView, offset: CGPoint)] = []

        private func stallScrolls(under pan: UIPanGestureRecognizer) {
            guard let host = swipeHost else { return }
            releaseScrolls()
            let point = pan.location(in: host)
            stalledScrolls = scrollViews(in: host, containing: point).map { (scroll: $0, offset: $0.contentOffset) }
            for entry in stalledScrolls {
                entry.scroll.panGestureRecognizer.isEnabled = false
                // The drag had already moved the list before the pan began.
                entry.scroll.setContentOffset(entry.offset, animated: false)
            }
        }

        private func releaseScrolls() {
            for entry in stalledScrolls { entry.scroll.panGestureRecognizer.isEnabled = true }
            stalledScrolls = []
        }

        private func scrollViews(in host: UIView, containing point: CGPoint) -> [UIScrollView] {
            var found: [UIScrollView] = []
            func walk(_ view: UIView) {
                guard !view.isHidden, view.alpha > 0.01 else { return }
                if let scroll = view as? UIScrollView,
                   scroll.convert(scroll.bounds, to: host).contains(point) {
                    found.append(scroll)
                }
                view.subviews.forEach(walk)
            }
            walk(host)
            return found
        }

        private func navigationFont(size: CGFloat, weight: UIFont.Weight, style: UIFont.TextStyle) -> UIFont {
            UIFontMetrics(forTextStyle: style).scaledFont(
                for: UIFont.systemFont(ofSize: size, weight: weight),
                compatibleWith: traitCollection
            )
        }
    }
}
#endif

// MARK: - Hex Color Helper

extension Color {
    /// Converts a Color to its hex string representation (e.g. "#RRGGBB").
    func toHex() -> String? {
        #if os(iOS)
        let uiColor = UIColor(self)
        guard let cgColor = uiColor.cgColor.converted(to: CGColorSpaceCreateDeviceRGB(), intent: .defaultIntent, options: nil),
              let components = cgColor.components,
              components.count >= 3 else {
            return nil
        }
        let red = components[0]
        let green = components[1]
        let blue = components[2]
        let alpha = components.count > 3 ? components[3] : 1.0
        #elseif os(macOS)
        let nsColor = NSColor(self)
        guard let rgbColor = nsColor.usingColorSpace(.deviceRGB) else { return nil }
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        rgbColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        #endif
        
        if alpha < 1.0 {
            return String(format: "#%02lX%02lX%02lX%02lX",
                          Int(round(red * 255)),
                          Int(round(green * 255)),
                          Int(round(blue * 255)),
                          Int(round(alpha * 255)))
        } else {
            return String(format: "#%02lX%02lX%02lX",
                          Int(round(red * 255)),
                          Int(round(green * 255)),
                          Int(round(blue * 255)))
        }
    }
}

// Native navigation keeps the source view alive for the interactive return zoom.
extension View {
    @ViewBuilder func bookTransitionSource<ID: Hashable>(_ id: ID, in namespace: Namespace.ID?) -> some View {
        #if os(iOS)
        if let namespace { self.matchedTransitionSource(id: id, in: namespace) } else { self }
        #else
        self
        #endif
    }
}


extension View {
    /// The one filled call to action on a screen (Log in, Retry, Sync): a
    /// solid accent control in the primary fill with contrasting text.
    func primaryActionStyle() -> some View {
        self
            .appGlassButtonStyle(prominent: true)
            .tint(AppTheme.primaryFill)
            .foregroundStyle(AppTheme.onPrimaryFill)
    }

    /// Chrome shared by every settings screen: a large sentence-case title, a
    /// clear scroll surface on the adaptive app canvas.
    func settingsScreen(_ title: String) -> some View {
        self
            .appNavigationTitle(title)
            .navigationBarTitleDisplayMode(.large)
    }
}
