import SwiftUI
import UIKit
import LNReaderBloodUI

/// Nonzero stable row identity scoped to this one view. The native owner maps it
/// to actual SwiftData entries or source catalog records, not displayed indices.
struct BloodUIRow: Equatable, Identifiable {
    let id: UInt64
    let title: String
    var subtitle: String = ""
    var coverURL: String? = nil
    var assetName: String? = nil
    var showsTitle: Bool = true
    var supportsOptions: Bool = true
    /// Nil means the library badge preference is off or counts are not known.
    var unreadCount: Int? = nil
    var readingProgress: Double? = nil
    /// A source result whose (source key, entry URL) exists in the library.
    var owned: Bool = false

    var hasCover: Bool { coverURL != nil || assetName != nil }
    fileprivate var coverKey: String { (coverURL ?? "") + "\u{0}" + (assetName ?? "") }
}

enum BloodRowsLayout: Equatable {
    case list
    case sources(compact: Bool)
    case grid(columns: Int)
}

/// Real retained Blood scrolling surface. Swift owns filtering, data and native
/// navigation. The emergency native fallback is explicit, never an empty demo.
struct BloodRowsView: View {
    let rows: [BloodUIRow]
    let layout: BloodRowsLayout
    let status: String?
    let hasMore: Bool
    let onTap: (UInt64) -> Void
    var onOptions: ((UInt64) -> Void)? = nil
    var onNearEnd: () -> Void = {}
    @State private var rendererFailed = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var body: some View {
        // Native controls at accessibility text sizes and for VoiceOver keep
        // names readable and focus reliable using the same live projections.
        if rendererFailed || voiceOverEnabled || dynamicTypeSize.isAccessibilitySize {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if rendererFailed {
                        Text("Blood renderer unavailable. Showing native rows.")
                            .font(.caption).foregroundStyle(AppTheme.mutedForeground)
                    }
                    ForEach(rows) { row in
                        HStack {
                            Button {
                                onTap(row.id)
                            } label: {
                                HStack(spacing: 12) {
                                    if let name = row.assetName {
                                        Image(name).resizable().scaledToFit().frame(width: 44, height: 52)
                                            .accessibilityHidden(true)
                                    } else if row.coverURL != nil {
                                        EntryCoverView(url: row.coverURL).frame(width: 44, height: 58)
                                            .accessibilityHidden(true)
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(row.title).font(Typography.headline).foregroundStyle(AppTheme.foreground)
                                        if !row.subtitle.isEmpty {
                                            Text(row.subtitle).font(Typography.caption).foregroundStyle(AppTheme.mutedForeground)
                                        }
                                        if let n = row.unreadCount {
                                            Text(n > 0 ? "\(n) unread" : "Caught up").font(.caption).foregroundStyle(AppTheme.selectionAccent)
                                        } else if row.owned {
                                            Label("In library", systemImage: "checkmark").font(.caption).foregroundStyle(AppTheme.sage)
                                        }
                                        if let amount = row.readingProgress, amount.isFinite {
                                            ProgressView(value: min(max(amount, 0), 1)).tint(AppTheme.selectionAccent)
                                                .accessibilityLabel("Reading progress")
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(.rect)
                            }
                            .buttonStyle(BloodRowPressStyle())
                            .accessibilityElement(children: .combine)
                            if row.supportsOptions, let onOptions {
                                Button { onOptions(row.id) } label: {
                                    Image(systemName: "ellipsis")
                                        .foregroundStyle(AppTheme.mutedForeground)
                                        .frame(width: 44, height: 44)
                                        .contentShape(.rect)
                                }
                                .buttonStyle(BloodRowPressStyle())
                                .accessibilityLabel(optionLabel(row))
                            }
                        }
                        Divider().overlay(AppTheme.subtleBorder)
                    }
                    if let status { Text(status).font(.caption) }
                    if hasMore {
                        Button(action: onNearEnd) {
                            Text("Load more")
                                .foregroundStyle(AppTheme.selectionAccent)
                                .frame(minHeight: 44)
                                .contentShape(.rect)
                        }
                        .buttonStyle(BloodRowPressStyle())
                    }
                }
                .padding(.horizontal, 20)
            }
            .background(AppTheme.canvas)
        } else {
            BloodProductRepresentable(rows: rows, layout: layout, status: status ?? "", hasMore: hasMore,
                                      tabs: false, selected: 0, onTap: onTap, onOptions: onOptions,
                                      onNearEnd: onNearEnd, onFailure: { rendererFailed = true })
        }
    }

    private func optionLabel(_ row: BloodUIRow) -> String {
        if case .sources = layout { return "Migrate entries from \(row.title)" }
        return "Options for \(row.title)"
    }

}

/// Matches the retained Blood row's visual response without changing layout,
/// adding competing gestures, or suppressing immediate Reduce Motion feedback.
private struct BloodRowPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(AppMotion.press(pressed: configuration.isPressed, reduceMotion: reduceMotion),
                       value: configuration.isPressed)
    }
}

/// This bar is used by the shipping app's experimental variant in its actual
/// bottom activity panel. Native selectTab retains reselect, deep link, saved
/// opening-tab and keyboard/reader semantics.
struct BloodTabBar: View {
    let selected: AppTab
    let select: (AppTab) -> Void
    @State private var failed = false
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    @Namespace private var activeRule
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let tabs = AppTab.allCases
    private var height: CGFloat { dynamicType.isAccessibilitySize ? 74 : 62 }

    var body: some View {
        Group {
            if failed || voiceOverEnabled || dynamicType.isAccessibilitySize {
                // Same routes and visual hierarchy with native accessibility.
                // Reserve space for larger type instead of clipping the labels.
                HStack(spacing: 0) {
                    ForEach(tabs) { tab in
                        Button {
                            choose(tab)
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: tab.icon)
                                    .font(.system(size: 23, weight: tab == selected ? .semibold : .medium))
                                    .frame(width: 24, height: 24)
                                    .accessibilityHidden(true)
                                Text(tab.title)
                                    .font(.caption2.weight(tab == selected ? .semibold : .medium))
                                    .lineLimit(dynamicType.isAccessibilitySize ? nil : 1)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .foregroundStyle(tab == selected ? AppTheme.selectionAccent : AppTheme.mutedForeground)
                            .frame(maxWidth: .infinity, minHeight: height)
                            .overlay(alignment: .top) {
                                if tab == selected {
                                    Capsule()
                                        .fill(AppTheme.selectionAccent)
                                        .frame(width: 34, height: 2)
                                        .matchedGeometryEffect(id: "selection", in: activeRule)
                                        .accessibilityHidden(true)
                                        .allowsHitTesting(false)
                                }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(AppPlainButtonStyle())
                        .accessibilityLabel(tab.title)
                        .accessibilityAddTraits(tab == selected ? .isSelected : [])
                    }
                }
                .animation(AppMotion.layoutSettle(reduceMotion: reduceMotion), value: selected)
                .background(AppTheme.bar)
            } else {
                BloodProductRepresentable(
                    rows: tabs.enumerated().map { index, tab in
                        BloodUIRow(id: UInt64(index + 1), title: tab.title, supportsOptions: false)
                    }, layout: .list, status: "", hasMore: false, tabs: true,
                    selected: UInt64((tabs.firstIndex(of: selected) ?? 0) + 1),
                    onTap: { id in
                        guard id > 0, id <= UInt64(tabs.count) else { return }
                        choose(tabs[Int(id - 1)])
                    }, onOptions: nil, onNearEnd: {}, onFailure: { failed = true }
                )
                .frame(height: height)
            }
        }
    }

    private func choose(_ tab: AppTab) {
        Haptics.shared.selection()
        select(tab)
    }
}

@MainActor
private struct BloodProductRepresentable: UIViewRepresentable {
    let rows: [BloodUIRow]
    let layout: BloodRowsLayout
    let status: String
    let hasMore: Bool
    let tabs: Bool
    let selected: UInt64
    let onTap: (UInt64) -> Void
    let onOptions: ((UInt64) -> Void)?
    let onNearEnd: () -> Void
    let onFailure: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    fileprivate struct WireRow: Encodable, Equatable {
        let id: UInt64
        let title: String
        let subtitle: String
        let cover: Bool
        let showsTitle: Bool
        let supportsOptions: Bool
        let unread: Int
        let progress: Double
        let owned: Bool
        init(_ row: BloodUIRow) {
            id = row.id; title = row.title; subtitle = row.subtitle
            unread = row.unreadCount.map { max(0, $0) } ?? -1
            progress = row.readingProgress.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil } ?? -1
            owned = row.owned
            cover = row.hasCover; showsTitle = row.showsTitle; supportsOptions = row.supportsOptions
        }
    }
    fileprivate struct Projection: Encodable, Equatable {
        let rows: [WireRow]
        let columns: Int
        let grid: Bool
        let sourceRows: Bool
        let compactSources: Bool
        let tabs: Bool
        let selected: UInt64
        let status: String
        let hasMore: Bool
        let options: Bool
        let dark: Bool
        let scale: Double
    }

    private var scale: Double {
        switch dynamicTypeSize {
        case .xSmall: 0.85
        case .small: 0.9
        case .medium: 0.95
        case .large: 1
        case .xLarge: 1.12
        case .xxLarge: 1.24
        case .xxxLarge: 1.38
        case .accessibility1: 1.5
        case .accessibility2: 1.7
        case .accessibility3: 1.9
        case .accessibility4: 2.15
        case .accessibility5: 2.4
        @unknown default: 1
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> LNRBloodProductSurface {
        let surface = LNRBloodProductSurface(frame: .zero)
        let coordinator = context.coordinator
        surface.actionHandler = { [weak coordinator, weak surface] kind, id in
            guard let coordinator, let surface else { return }
            coordinator.action(kind: kind, id: id, surface: surface)
        }
        return surface
    }

    func updateUIView(_ uiView: LNRBloodProductSurface, context: Context) {
        let coordinator = context.coordinator
        coordinator.onTap = onTap
        coordinator.onOptions = onOptions
        coordinator.onNearEnd = onNearEnd
        uiView.failureHandler = onFailure
        let grid: Bool
        let columns: Int
        var sourceRows = false
        var compactSources = false
        uiView.holdForOptions = onOptions != nil
        switch layout {
        case .list: grid = false; columns = 1
        case .sources(let compact):
            grid = false; columns = 1; sourceRows = true; compactSources = compact
        case .grid(let count): grid = true; columns = min(max(count, 1), 8)
        }
        let projection = Projection(rows: rows.map(WireRow.init), columns: columns, grid: grid,
                                    sourceRows: sourceRows, compactSources: compactSources,
                                    tabs: tabs, selected: selected, status: status, hasMore: hasMore,
                                    options: onOptions != nil, dark: colorScheme == .dark, scale: scale)
        if coordinator.appliedProjection != projection {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            guard let bytes = try? encoder.encode(projection), uiView.applyProjection(bytes) else {
                let failure = onFailure
                DispatchQueue.main.async { failure() }
                return
            }
            coordinator.appliedProjection = projection
        }
        coordinator.updateRows(rows, surface: uiView)
    }

    static func dismantleUIView(_ uiView: LNRBloodProductSurface, coordinator: Coordinator) {
        coordinator.cancel()
        uiView.shutdown()
    }

    @MainActor
    final class Coordinator {
        var onTap: ((UInt64) -> Void)?
        var onOptions: ((UInt64) -> Void)?
        var onNearEnd: (() -> Void)?
        fileprivate var appliedProjection: Projection?
        private var lastRows: [BloodUIRow] = []
        private var rows: [UInt64: BloodUIRow] = [:]
        private var visible: Set<UInt64> = []
        private var loads: [UInt64: Task<Void, Never>] = [:]

        func updateRows(_ updated: [BloodUIRow], surface: LNRBloodProductSurface) {
            guard lastRows != updated else { return }
            lastRows = updated
            let mapped = Dictionary(updated.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let changed = visible.filter { rows[$0]?.coverKey != mapped[$0]?.coverKey }
            rows = mapped
            for id in changed {
                loads.removeValue(forKey: id)?.cancel()
                _ = surface.applyArtwork(nil, rowID: id)
                if mapped[id] != nil { startCover(id, surface: surface) }
                else { visible.remove(id) }
            }
        }

        func action(kind: UInt32, id: UInt64, surface: LNRBloodProductSurface) {
            switch kind {
            case 1 where rows[id] != nil: onTap?(id)
            case 2 where rows[id]?.supportsOptions == true: onOptions?(id)
            case 3: onNearEnd?()
            case 4:
                guard rows[id]?.hasCover == true else { return }
                visible.insert(id)
                startCover(id, surface: surface)
            case 5:
                visible.remove(id)
                loads.removeValue(forKey: id)?.cancel()
                _ = surface.applyArtwork(nil, rowID: id)
            default: break
            }
        }

        private func startCover(_ id: UInt64, surface: LNRBloodProductSurface) {
            guard loads[id] == nil, let row = rows[id], row.hasCover else { return }
            let key = row.coverKey
            loads[id] = Task { [weak self, weak surface] in
                let image: UIImage?
                if let asset = row.assetName, let bundled = UIImage(named: asset) {
                    image = bundled
                } else if let raw = row.coverURL, let url = URL(string: raw) {
                    image = try? await CoverPipeline.shared.image(for: url, maxPixelSize: 512)
                } else { image = nil }
                guard let self, let surface, !Task.isCancelled,
                      self.visible.contains(id), self.rows[id]?.coverKey == key else { return }
                self.loads.removeValue(forKey: id)
                if let image { _ = surface.applyArtwork(image, rowID: id) }
            }
        }

        func cancel() {
            for task in loads.values { task.cancel() }
            loads.removeAll()
            visible.removeAll()
        }
    }
}
