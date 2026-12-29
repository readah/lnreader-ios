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

    var hasCover: Bool { coverURL != nil || assetName != nil }
    fileprivate var coverKey: String { (coverURL ?? "") + "\u{0}" + (assetName ?? "") }
}

enum BloodRowsLayout: Equatable {
    case list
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
                                HStack {
                                    if let name = row.assetName {
                                        Image(name).resizable().scaledToFit().frame(width: 40, height: 56)
                                            .accessibilityHidden(true)
                                    } else if row.coverURL != nil {
                                        EntryCoverView(url: row.coverURL).frame(width: 40, height: 56)
                                            .accessibilityHidden(true)
                                    }
                                    VStack(alignment: .leading) {
                                        Text(row.title).font(.headline).foregroundStyle(AppTheme.foreground)
                                        if !row.subtitle.isEmpty {
                                            Text(row.subtitle).font(.caption).foregroundStyle(AppTheme.mutedForeground)
                                        }
                                    }
                                    Spacer()
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(row.title)
                            .accessibilityValue(row.subtitle)
                            if row.supportsOptions, let onOptions {
                                Button { onOptions(row.id) } label: {
                                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                                }
                                    .accessibilityLabel("Options for \(row.title)")
                            }
                        }
                    }
                    if let status { Text(status).font(.caption) }
                    if hasMore { Button("Load more", action: onNearEnd) }
                }
                .padding(.horizontal, 12)
            }
            .background(AppTheme.canvas)
        } else {
            BloodProductRepresentable(rows: rows, layout: layout, status: status ?? "", hasMore: hasMore,
                                      tabs: false, selected: 0, onTap: onTap, onOptions: onOptions,
                                      onNearEnd: onNearEnd, onFailure: { rendererFailed = true })
        }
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

    private let tabs = AppTab.allCases
    private var height: CGFloat { dynamicType.isAccessibilitySize ? 66 : 52 }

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
                            VStack(spacing: 2) {
                                Capsule()
                                    .fill(tab == selected ? AppTheme.selectionAccent : .clear)
                                    .frame(width: 18, height: 2)
                                    .accessibilityHidden(true)
                                Image(systemName: tab.icon)
                                    .font(.system(size: 21, weight: tab == selected ? .semibold : .medium))
                                    .frame(width: 24, height: 21)
                                    .accessibilityHidden(true)
                                Text(tab.title)
                                    .font(.caption2.weight(tab == selected ? .semibold : .medium))
                                    .lineLimit(dynamicType.isAccessibilitySize ? 2 : 1)
                                    .minimumScaleFactor(0.75)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .foregroundStyle(tab == selected ? AppTheme.selectionAccent : AppTheme.mutedForeground)
                            .frame(maxWidth: .infinity, minHeight: height)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(tab.title)
                        .accessibilityAddTraits(tab == selected ? .isSelected : [])
                    }
                }
                .background(AppTheme.panel)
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
        init(_ row: BloodUIRow) {
            id = row.id; title = row.title; subtitle = row.subtitle
            cover = row.hasCover; showsTitle = row.showsTitle; supportsOptions = row.supportsOptions
        }
    }
    fileprivate struct Projection: Encodable, Equatable {
        let rows: [WireRow]
        let columns: Int
        let grid: Bool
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
        switch layout {
        case .list: grid = false; columns = 1
        case .grid(let count): grid = true; columns = min(max(count, 1), 8)
        }
        let projection = Projection(rows: rows.map(WireRow.init), columns: columns, grid: grid,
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
