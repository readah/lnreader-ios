// MangaReaderSettingsSheet.swift - Reader settings: this series, and how input behaves.

import SwiftUI

struct MangaReaderSettingsSheet: View {
    @Environment(\.appDismiss) private var dismiss
    /// Per-series layout and tap zones.
    let series: MangaSeriesSettings
    /// Volume keys, auto scroll, hold to scroll: these follow the user.
    @Binding var controls: MangaControlSettings

    static let compactDetent: AppPresentationDetent = .height(420)

    /// Everything the half sheet leaves out, on its own sheet.
    @State private var showAllSettings = false

    init(
        series: MangaSeriesSettings,
        controls: Binding<MangaControlSettings>
    ) {
        self.series = series
        self._controls = controls
    }

    var body: some View {
        bloodContent(compact: true)
            .appSheet(isPresented: $showAllSettings, systemBackground: true) {
                bloodContent(compact: false)
                    .appPresentationDetents([.large])
                    .presentationDragIndicator(.hidden)
            }
    }

    private func bloodContent(compact: Bool) -> some View {
        MangaReaderSettingsContent(
            readingMode: Binding(get: { series.resolved.readingMode }, set: { series.setReadingMode($0) }),
            direction: Binding(get: { series.resolved.direction }, set: { series.setDirection($0) }),
            tapZones: Binding(get: { series.resolved.tapZones }, set: { series.setTapZones($0) }),
            invertTapZones: Binding(get: { series.resolved.invertTapZones }, set: { series.setInvertTapZones($0) }),
            controls: $controls,
            unconditional: false,
            hidesBackground: true,
            bloodCompact: compact,
            bloodSeries: series,
            bloodClose: { if compact { dismiss() } else { showAllSettings = false } },
            bloodCustomize: { showAllSettings = true },
            layoutScope: { scopeSection }
        )
    }

    // MARK: - Scope & Defaults

    private var scopeSection: some View {
        Section {
            if series.hasOverrides {
                Button("Use for all series") {
                    series.makeDefault()
                }

                Button("Reset this series to default", role: .destructive) {
                    series.reset()
                }
            } else {
                Text("This series uses the default layout")
                    .foregroundStyle(.secondary)
            }
        } header: {
            SettingsSectionHeader(
                title: "Settings Scope",
                info: "Use for all series makes this layout the default for every title in "
                    + "your library. Resetting drops this series' own changes."
            )
        }
    }
}

// MARK: - Shared Manga Reader Settings Content

struct MangaReaderSettingsContent<LayoutScope: View, BottomContent: View>: View {
    @Binding var readingMode: MangaReadingMode
    @Binding var direction: MangaPagingDirection
    @Binding var tapZones: MangaTapZoneLayout
    @Binding var invertTapZones: Bool
    @Binding var controls: MangaControlSettings
    var unconditional: Bool = false
    /// The settings screen embeds this form on the app backdrop; the reader's
    /// own sheet keeps its system background.
    var hidesBackground: Bool = false
    var bloodCompact = false
    var bloodSeries: MangaSeriesSettings?
    var bloodClose: (() -> Void)?
    var bloodCustomize: (() -> Void)?
    @State private var bloodRendererFailed = false
    @State private var confirmReset = false
    @ViewBuilder var layoutScope: () -> LayoutScope
    @ViewBuilder var bottomContent: () -> BottomContent

    @AppStorage(Haptics.enabledKey) private var hapticsEnabled = true
    @AppStorage(Haptics.scrollEnabledKey) private var scrollHaptics = false
    @ObservedObject private var focusManager = FocusModeManager.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        readingMode: Binding<MangaReadingMode>,
        direction: Binding<MangaPagingDirection>,
        tapZones: Binding<MangaTapZoneLayout>,
        invertTapZones: Binding<Bool>,
        controls: Binding<MangaControlSettings>,
        unconditional: Bool = false,
        hidesBackground: Bool = false,
        bloodCompact: Bool = false,
        bloodSeries: MangaSeriesSettings? = nil,
        bloodClose: (() -> Void)? = nil,
        bloodCustomize: (() -> Void)? = nil,
        @ViewBuilder layoutScope: @escaping () -> LayoutScope = { EmptyView() },
        @ViewBuilder bottomContent: @escaping () -> BottomContent = { EmptyView() }
    ) {
        self._readingMode = readingMode
        self._direction = direction
        self._tapZones = tapZones
        self._invertTapZones = invertTapZones
        self._controls = controls
        self.unconditional = unconditional
        self.hidesBackground = hidesBackground
        self.bloodCompact = bloodCompact
        self.bloodSeries = bloodSeries
        self.bloodClose = bloodClose
        self.bloodCustomize = bloodCustomize
        self.layoutScope = layoutScope
        self.bottomContent = bottomContent
    }

    var body: some View {
        if bloodRendererFailed || dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 0) {
                if let bloodClose { ReaderSheetHeader(title: "Manga settings", onClose: bloodClose).padding(.horizontal) }
                nativeRecovery
            }
        } else {
            BloodReaderSurface(route: "reader-settings", data: bloodProjection,
                               command: handleBloodSetting, failure: { bloodRendererFailed = true })
                .appConfirmationDialog("Reset manga defaults?", isPresented: $confirmReset, titleVisibility: .visible) {
                    Button("Reset manga defaults", role: .destructive) { resetBloodDefaults() }
                } message: { Text("Reading mode, page direction, tap zones, and scroll controls will return to defaults.") }
        }
    }

    private var bloodProjection: BloodReaderProjection {
        var p = BloodReaderProjection()
        p.manga = true
        p.settingsMode = unconditional ? "manga-global" : bloodCompact ? "manga-quick" : "manga-full"
        p.prefs = [
            .init(21, focusManager.overrideType), .init(22, scrollHaptics), .init(23, hapticsEnabled),
            .init(50, readingMode.rawValue), .init(51, direction.rawValue), .init(52, tapZones.rawValue),
            .init(53, invertTapZones), .init(54, controls.volumeKeys), .init(55, controls.volumeKeysInverted),
            .init(56, controls.stripWidth), .init(57, controls.momentum.rawValue),
            .init(58, controls.autoScrollStyle.rawValue), .init(59, controls.autoScrollSpeed),
            .init(60, controls.holdScrollEnabled), .init(61, controls.hold.baseSpeed),
            .init(62, controls.hold.minSpeed), .init(63, controls.hold.maxSpeed),
            .init(64, controls.hold.speedPerPoint), .init(65, controls.hold.upIncreases),
            .init(66, bloodSeries?.hasOverrides == true)
        ]
        p.zones = tapZones.zones(in: CGSize(width: 1, height: 1),
                                 inverted: invertTapZones, rightToLeft: readingMode == .pager && direction == .rightToLeft).map { zone in
            let action: String
            switch zone.action {
            case .previous: action = "Back"
            case .next: action = "Next"
            case .menu: action = "Menu"
            }
            return BloodReaderZone(action: action, x: Double(zone.rect.minX), y: Double(zone.rect.minY),
                                   width: Double(zone.rect.width), height: Double(zone.rect.height))
        }
        let status = bloodReaderFocusStatus(focusManager)
        p.focusStatus = status.text; p.focusPermission = status.canRequest
        return p
    }

    private func handleBloodSetting(_ c: BloodCommand) {
        func number(_ bounds: ClosedRange<Double>) -> Double? {
            guard let n = Double(c.value), n.isFinite,
                  n >= bounds.lowerBound - 0.0001, n <= bounds.upperBound + 0.0001 else { return nil }
            return min(bounds.upperBound, max(bounds.lowerBound, n))
        }
        switch c.action {
        case "reader.close": bloodClose?()
        case "reader.customize": bloodCustomize?()
        case "reader.make-default": bloodSeries?.makeDefault()
        case "reader.reset-series": bloodSeries?.reset()
        case "reader.reset-manga": if unconditional { confirmReset = true }
        case "reader.focus-access": focusManager.requestAuthorization()
        case "reader.set":
            let flag = c.value == "true"
            switch c.id {
            case 21:
                if ["none", "auto", "dnd", "work", "sleep"].contains(c.value) {
                    focusManager.overrideType = c.value; focusManager.updateFocusStatus()
                }
            case 22:
                if hapticsEnabled {
                    scrollHaptics = flag
                    if flag { Haptics.shared.scroll(ScrollFeel.detent(speed: 800)) }
                }
            case 50: if let v = MangaReadingMode(rawValue: c.value) { readingMode = v }
            case 51: if let v = MangaPagingDirection(rawValue: c.value) { direction = v }
            case 52: if let v = MangaTapZoneLayout(rawValue: c.value) { tapZones = v }
            case 53: invertTapZones = flag
            case 54: controls.volumeKeys = flag
            case 55: controls.volumeKeysInverted = flag
            case 56: if let v = number(MangaControlSettings.stripWidthRange) { controls.stripWidth = v }
            case 57: if let v = WebtoonMomentum(rawValue: c.value) { controls.momentum = v }
            case 58: if let v = AutoScrollStyle(rawValue: c.value) { controls.autoScrollStyle = v }
            case 59: if let v = number(MangaControlSettings.autoSpeedRange) { controls.autoScrollSpeed = v }
            case 60: controls.holdScrollEnabled = flag
            case 61: if let v = number(HoldScrollConfig.baseRange) { controls.hold.baseSpeed = v }
            case 62: if let v = number(10...600) { controls.hold.minSpeed = v }
            case 63: if let v = number(100...3000) { controls.hold.maxSpeed = v }
            case 64: if let v = number(HoldScrollConfig.stepRange) { controls.hold.speedPerPoint = v }
            case 65: controls.hold.upIncreases = flag
            default: break
            }
        default: break
        }
    }

    private func resetBloodDefaults() {
        MangaReaderPreferences.resetDefaults()
        readingMode = .pager; direction = .leftToRight; tapZones = .standard; invertTapZones = false
        controls = MangaControlSettings()
        Haptics.shared.notify(.warning)
    }

    private var nativeRecovery: some View {
        AppForm {
            readingModeSection

            if unconditional || readingMode == .pager {
                directionSection
            }

            tapZonesSection
                .listRowBackground(sheetRowBackground)

            layoutScope()
                .listRowBackground(sheetRowBackground)

            volumeButtonsSection
                .listRowBackground(sheetRowBackground)

            if unconditional || readingMode == .webtoon {
                stripSection
                    .listRowBackground(sheetRowBackground)
                autoScrollSection
                    .listRowBackground(sheetRowBackground)
                holdSection
                    .listRowBackground(sheetRowBackground)
            }

            environmentSection
                .listRowBackground(sheetRowBackground)

            bottomContent()
        }
        .scrollContentBackground(hidesBackground ? .hidden : .automatic)
        .transition(.opacity)
    }

    private var sheetRowBackground: some View {
        unconditional ? nil : Rectangle().fill(.ultraThinMaterial)
    }

    // MARK: - Sections

    private var readingModeSection: some View {
        Section {
            HStack(spacing: 12) {
                ForEach(MangaReadingMode.allCases) { mode in
                    ReadingModeCard(
                        mode: mode,
                        isSelected: readingMode == mode
                    ) {
                        readingMode = mode
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(Color.clear)
        } header: {
            SettingsSectionHeader(
                title: "Reading Mode",
                info: "How the chapter flows. Paged turns one screen at a time; Webtoon scrolls continuously."
            )
        }
    }

    private var directionSection: some View {
        Section {
            HStack(spacing: 12) {
                directionCard(
                    title: "Left to Right",
                    icon: "arrow.right",
                    isSelected: direction == .leftToRight
                ) {
                    direction = .leftToRight
                }

                directionCard(
                    title: "Right to Left",
                    icon: "arrow.left",
                    isSelected: direction == .rightToLeft
                ) {
                    direction = .rightToLeft
                }
            }
            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            .listRowBackground(Color.clear)
        } header: {
            SettingsSectionHeader(
                title: "Page Direction",
                info: "Which way the pages run in paged mode. Right to left is the manga format: "
                    + "page 2 sits to the left of page 1."
            )
        }
    }

    private func directionCard(
        title: String,
        icon: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                AppIcon(systemName: icon, size: 22)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(isSelected ? AppTheme.selectionAccent : AppTheme.mutedForeground)

                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.ultraThinMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(isSelected ? AppTheme.primaryFill : Color.clear, lineWidth: 2)
            )
            .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: isSelected)
        }
        .buttonStyle(AppPlainButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var tapZonesSection: some View {
        Section {
            TapZoneDiagram(
                layout: tapZones,
                inverted: invertTapZones,
                rightToLeft: direction == .rightToLeft
            )
            .frame(maxWidth: .infinity)
            .listRowInsets(EdgeInsets(top: 14, leading: 16, bottom: 10, trailing: 16))
            .listRowSeparator(.hidden)
            .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: tapZones)

            AppPicker("Tap zones", selection: $tapZones) {
                ForEach(MangaTapZoneLayout.allCases) { layout in
                    Text(layout.shortName).tag(layout)
                }
            }
            .appPickerStyle(.segmented)
            .labelsHidden()

            Toggle("Invert tap zones", isOn: $invertTapZones)
                .tint(AppTheme.controlFill)
        } header: {
            SettingsSectionHeader(
                title: "Tap Zones",
                info: "Where a tap lands on the page. Red turns back, blue turns forward and "
                    + "the rest opens the menu; each layout arranges them differently. Invert "
                    + "swaps back and forward."
            )
        }
    }

    private var volumeButtonsSection: some View {
        Section {
            Toggle("Volume buttons turn pages", isOn: $controls.volumeKeys)
                .tint(AppTheme.controlFill)

            if controls.volumeKeys {
                Toggle("Invert volume buttons", isOn: $controls.volumeKeysInverted)
                    .tint(AppTheme.controlFill)
            }
        } header: {
            SettingsSectionHeader(
                title: "Volume Buttons",
                info: "Volume up goes back and volume down goes forward, unless inverted."
            )
        }
    }

    private var stripSection: some View {
        Section {
            sliderRow(
                "Strip width",
                symbol: "rectangle.portrait.split.2x1",
                value: $controls.stripWidth,
                range: MangaControlSettings.stripWidthRange,
                step: 0.05,
                valueText: "\(Int((controls.stripWidth * 100).rounded()))%"
            )

            AppPicker("Scroll momentum", selection: $controls.momentum) {
                ForEach(WebtoonMomentum.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
        } header: {
            SettingsSectionHeader(
                title: "Webtoon Strip",
                info: "Strip width frames the art in still margins, so less of the field of "
                    + "view moves. Momentum is how far the strip glides after a flick."
            )
        }
    }

    private var autoScrollSection: some View {
        Section {
            AppPicker("Scroll style", selection: $controls.autoScrollStyle) {
                ForEach(AutoScrollStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }

            sliderRow(
                controls.autoScrollStyle == .stepped ? "Pace" : "Speed",
                symbol: "play.circle",
                value: $controls.autoScrollSpeed,
                range: MangaControlSettings.autoSpeedRange,
                step: 5,
                valueText: "\(Int(controls.autoScrollSpeed)) pt/s"
            )
        } header: {
            SettingsSectionHeader(
                title: "Auto Scroll",
                info: "Continuous crawls at the set pace. A screen at a time rests while you "
                    + "read, then moves a whole screenful at the same average pace."
            )
        }
    }

    private var holdSection: some View {
        Section {
            Toggle("Hold to scroll", isOn: $controls.holdScrollEnabled)
                .tint(AppTheme.controlFill)

            if controls.holdScrollEnabled {
                sliderRow(
                    "Base speed",
                    symbol: "speedometer",
                    value: $controls.hold.baseSpeed,
                    range: HoldScrollConfig.baseRange,
                    step: 10,
                    valueText: "\(Int(controls.hold.baseSpeed)) pt/s"
                )

                sliderRow(
                    "Min speed",
                    symbol: "tortoise",
                    value: $controls.hold.minSpeed,
                    range: 10...600,
                    step: 10,
                    valueText: "\(Int(controls.hold.minSpeed)) pt/s"
                )

                sliderRow(
                    "Max speed",
                    symbol: "hare",
                    value: $controls.hold.maxSpeed,
                    range: 100...3000,
                    step: 50,
                    valueText: "\(Int(controls.hold.maxSpeed)) pt/s"
                )

                sliderRow(
                    "Drag sensitivity",
                    symbol: "arrow.up.and.down",
                    value: $controls.hold.speedPerPoint,
                    range: HoldScrollConfig.stepRange,
                    step: 0.1,
                    valueText: String(format: "%.1f pt/s per pt", controls.hold.speedPerPoint)
                )

                AppPicker("Faster when swiping", selection: $controls.hold.upIncreases) {
                    Text("Swipe Up").tag(true)
                    Text("Swipe Down").tag(false)
                }
            }
        } header: {
            SettingsSectionHeader(
                title: "Hold to Scroll",
                info: "Hold a finger down to scroll at the base speed, then drag to speed up "
                    + "or slow down. Min and max are how far a drag can take it."
            )
        }
    }

    private var environmentSection: some View {
        Section {
            Toggle("Scroll haptics", isOn: $scrollHaptics)
                .tint(AppTheme.controlFill)
                .disabled(!hapticsEnabled)
                .onChange(of: scrollHaptics) { _, on in
                    if on { Haptics.shared.scroll(ScrollFeel.detent(speed: 800)) }
                }

            AppPicker("Active Focus display", selection: focusOverride) {
                Text("Off").tag("none")
                Text("System auto").tag("auto")
                Text("Do Not Disturb").tag("dnd")
                Text("Work Focus").tag("work")
                Text("Sleep Focus").tag("sleep")
            }
            .appPickerStyle(.menu)

            if focusManager.overrideType == "auto" {
                FocusStatusRow(focusManager: focusManager)
            }
        } header: {
            SettingsSectionHeader(
                title: "Haptics & Focus",
                info: (hapticsEnabled
                    ? "Scroll haptics are a soft swell as you scroll, stronger the faster you "
                        + "flick. The master switch and strength live in Settings › General › "
                        + "Haptics. "
                    : "All vibration is off in Settings › General › Haptics. ")
                    + "The Focus display shows the active Focus mode near the top of the page "
                    + "while the controls are hidden."
            )
        }
    }

    private var focusOverride: Binding<String> {
        Binding(
            get: { focusManager.overrideType },
            set: { value in
                focusManager.overrideType = value
                focusManager.updateFocusStatus()
            }
        )
    }

    private func sliderRow(
        _ title: LocalizedStringKey, symbol: String, value: Binding<Double>,
        range: ClosedRange<Double>, step: Double = 1, valueText: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent {
                Text(valueText).monospacedDigit()
            } label: {
                Label {
                    Text(title)
                } icon: {
                    AppIcon(systemName: symbol, size: 17)
                        .foregroundStyle(.secondary)
                }
            }
            AppSlider(value: value, in: range, step: step)
                .tint(AppTheme.controlFill)
                .accessibilityLabel(title)
                .accessibilityValue(valueText)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Reading Mode Card

/// One of the two ways a chapter can flow: a single symbol and its name. The
/// little page mockups that used to be here read as clutter at this size.
struct ReadingModeCard: View {
    let mode: MangaReadingMode
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                AppIcon(systemName: mode.iconName, size: 22)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(isSelected ? AppTheme.selectionAccent : AppTheme.mutedForeground)
                    .frame(height: 26)

                Text(mode.displayName)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 70)
            .readerControlSurface(selected: isSelected)
            .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: isSelected)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPlainButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Tap Zone Diagram

/// The reader screen as a picture: one translucent box per tap target, red for
/// back, blue for forward, the menu left almost bare.
///
/// Drawn from `MangaTapZoneLayout.zones(in:)` — the same rectangles
/// `action(at:)` tests a tap against — so the picture cannot promise something
/// the tap will not do. The colours belong to the action, not to the side, so
/// inverting swaps which side is red instead of lying about it.
struct TapZoneDiagram: View {
    let layout: MangaTapZoneLayout
    var inverted = false
    var rightToLeft = false

    /// A phone's proportions. This is the only picture of the zones in the app,
    /// so it is drawn large enough to read at a glance.
    var size = CGSize(width: 180, height: 230)

    /// Labels and corners grow with the screen, so a bigger picture is readable
    /// rather than just bigger.
    private var scale: CGFloat { size.width / 110 }

    private var zones: [MangaTapZone] {
        layout.zones(in: size, inverted: inverted, rightToLeft: rightToLeft)
    }

    /// One label per action, in the largest box that carries it: the L layout is
    /// drawn from five boxes but has three names.
    private var anchors: [MangaTapZone] {
        var largest: [MangaTapAction: MangaTapZone] = [:]
        for zone in zones {
            let area = zone.rect.width * zone.rect.height
            if let kept = largest[zone.action],
               kept.rect.width * kept.rect.height >= area { continue }
            largest[zone.action] = zone
        }
        return zones.filter { largest[$0.action] == $0 }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(white: 0.09)

            ForEach(Array(zones.enumerated()), id: \.offset) { _, zone in
                Rectangle()
                    .fill(zone.action.zoneFill)
                    .frame(width: zone.rect.width, height: zone.rect.height)
                    .offset(x: zone.rect.minX, y: zone.rect.minY)
            }

            ForEach(Array(anchors.enumerated()), id: \.offset) { _, zone in
                label(for: zone)
                    .frame(width: zone.rect.width, height: zone.rect.height)
                    .offset(x: zone.rect.minX, y: zone.rect.minY)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 14 * scale, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14 * scale, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    @ViewBuilder
    private func label(for zone: MangaTapZone) -> some View {
        let narrow = zone.rect.width < 34 * scale
        if zone.action == .menu {
            if !narrow { zoneText("Menu") }
        } else if narrow {
            // An edge strip is too thin for a word.
            AppIcon(systemName: zone.action == .previous ? "chevron.left" : "chevron.right", size: 10 * scale, relativeTo: .caption2)
                .font(.system(size: 10 * scale, weight: .bold))
                .foregroundStyle(.white.opacity(0.85))
        } else {
            zoneText(zone.action == .previous ? "Back" : "Next")
        }
    }

    private func zoneText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10 * scale, weight: .semibold))
            .foregroundStyle(.white.opacity(0.92))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 2 * scale)
            .shadow(color: .black.opacity(0.35), radius: scale, y: 0.5 * scale)
    }

    private var accessibilitySummary: String {
        guard zones.contains(where: { $0.action != .menu }) else {
            return "\(layout.displayName): every tap opens the menu."
        }
        return "\(layout.displayName): red turns back, blue turns forward, the rest opens the menu."
    }
}

private extension MangaTapAction {
    /// Back is red and forward is blue, the two colours a reader tells apart at
    /// a glance. The menu stays almost bare, so the page-turn regions are what
    /// stands out.
    var zoneFill: Color {
        switch self {
        case .previous: Color.red.opacity(0.34)
        case .next: Color.blue.opacity(0.34)
        case .menu: Color.white.opacity(0.07)
        }
    }
}
