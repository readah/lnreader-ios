// UIKit/Metal transport for the real Blood product. No domain layout or
// navigation is decided here. Retained state belongs to the Blood handle.
import Foundation
import LNReaderBloodUI
import SwiftUI
import UIKit

struct BloodRoute: Codable, Equatable {
    var kind: String
    var id: UInt64 = 0
    var aux: UInt64 = 0
}
struct BloodCommand: Codable, Equatable {
    var action: String
    var id: UInt64 = 0
    var value: String = ""
}
struct BloodPayload: Equatable {
    let topic: String
    let bytes: Data
    let event: UUID?
    init(topic: String, _ value: some Encodable, event: UUID? = nil) {
        self.topic = topic
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        self.bytes = (try? encoder.encode(value)) ?? Data()
        self.event = event
    }
}
struct BloodArtRef: Equatable {
    let url: String?
    let asset: String?
    let tint: UInt32?
    init(url: String?, asset: String? = nil, tint: UInt32? = nil) {
        self.url = url; self.asset = asset; self.tint = tint
    }
}

@MainActor
struct BloodAppSurface: UIViewRepresentable {
    var route: BloodRoute = BloodRoute(kind: "library")
    let data: [BloodPayload]
    var artwork: [UInt64: BloodArtRef] = [:]
    var onCommand: (BloodCommand) -> Void
    var onFailure: () -> Void = {}
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicType
    @AppStorage(MinimalMode.enabledKey) private var minimal = false
    @AppStorage(IconPack.storageKey) private var iconPackRaw = IconPack.swiftIcons.rawValue

    struct IconAsset: Encodable {
        let symbol: String
        let id: UInt64
    }
    struct Configuration: Encodable {
        let dark: Bool
        let scale: Double
        let minimal: Bool
        let icons: [IconAsset]
    }
    // All semantic symbols declared by the shipping Blood shell and domains.
    private static let productSymbols = [
        "books.vertical", "bell", "clock", "safari", "ellipsis",
        "book.closed", "book.fill", "bookmark", "bookmark.fill",
        "arrow.down.circle", "highlighter", "externaldrive", "square.grid.2x2",
        "arrow.triangle.2.circlepath", "link", "gearshape", "paintbrush", "paintpalette", "headphones",
        "textformat.size", "waveform", "slider.horizontal.3", "chart.bar",
        "info.circle", "person.crop.circle", "list.bullet", "arrow.counterclockwise",
        "chevron.right", "chevron.backward", "chevron.forward", "checkmark.circle.fill",
        "magnifyingglass", "bubble.left.and.bubble.right", "pause.circle", "play.circle",
        "stop.fill", "hourglass", "xmark", "checkmark", "moon", "moon.zzz",
        "gobackward.15", "goforward.30", "pause.fill", "play.fill", "timer"
    ]
    private func iconAssets(dark: Bool) -> ([IconAsset], [UInt64: BloodArtRef]) {
        let pack = IconPack(rawValue: iconPackRaw) ?? .swiftIcons
        guard pack != .swiftIcons else { return ([], [:]) }
        var entries: [IconAsset] = [], images: [UInt64: BloodArtRef] = [:]
        for (offset, symbol) in Self.productSymbols.enumerated() {
            let asset: String?
            switch pack {
            case .paperIcons: asset = IconPackCatalog.paperAsset(for: symbol)
            case .modernArt: asset = IconPackCatalog.modernArtAsset(for: symbol)
            case .pastelIcons: asset = IconPackCatalog.pastelAsset(for: symbol)
            case .swiftIcons: asset = nil
            }
            guard let asset else { continue }
            let id = UInt64(0x6000000000000000) + UInt64(offset + 1)
            entries.append(IconAsset(symbol: symbol, id: id))
            images[id] = BloodArtRef(url: nil, asset: asset,
                                      tint: pack == .pastelIcons ? nil : (dark ? 0xF3EEE0 : 0x252E24))
        }
        return (entries, images)
    }
    private var scale: Double {
        switch dynamicType {
        case .xSmall: 0.85
        case .small: 0.9
        case .medium: 0.95
        case .large: 1.0
        case .xLarge: 1.12
        case .xxLarge: 1.24
        case .xxxLarge: 1.38
        case .accessibility1: 1.5
        case .accessibility2: 1.7
        case .accessibility3: 1.9
        case .accessibility4: 2.15
        case .accessibility5: 2.4
        @unknown default: 1.0
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> LNRBloodProductSurface {
        let view = LNRBloodProductSurface(frame: .zero)
        let coordinator = context.coordinator
        coordinator.surface = view
        coordinator.onCommand = onCommand
        coordinator.onFailure = onFailure
        view.failureHandler = onFailure
        view.holdForOptions = true
        view.actionHandler = { [weak coordinator] kind, id in coordinator?.artEvent(kind, id) }
        view.commandHandler = { [weak coordinator] bytes in coordinator?.receive(bytes) }
        coordinator.apply(BloodPayload(topic: "route", route), force: true)
        return view
    }

    func updateUIView(_ view: LNRBloodProductSurface, context: Context) {
        let c = context.coordinator
        c.onCommand = onCommand
        c.onFailure = onFailure
        view.failureHandler = onFailure
        let dark = colorScheme == .dark
        let icons = iconAssets(dark: dark)
        c.keepPendingEvents(Set(data.compactMap(\.event)))
        c.updateArt(artwork.merging(icons.1) { _, icon in icon })
        c.apply(BloodPayload(topic: "configuration", Configuration(dark: dark, scale: scale, minimal: minimal, icons: icons.0)))
        for payload in data { c.apply(payload) }
    }

    static func dismantleUIView(_ view: LNRBloodProductSurface, coordinator: Coordinator) {
        coordinator.shutdown()
        view.shutdown()
    }

    @MainActor
    final class Coordinator: NSObject, UITextFieldDelegate {
        weak var surface: LNRBloodProductSurface?
        var onCommand: ((BloodCommand) -> Void)?
        var onFailure: (() -> Void)?
        private var sent: [String: Data] = [:]
        private var delivered: Set<UUID> = []
        private var visible: Set<UInt64> = []
        private var art: [UInt64: BloodArtRef] = [:]
        private var loads: [UInt64: Task<Void, Never>] = [:]
        private weak var activeField: UITextField?
        private var editAction: String?

        func keepPendingEvents(_ current: Set<UUID>) { delivered.formIntersection(current) }

        private struct DomainError: Encodable { let topic: String; let message: String }
        func apply(_ payload: BloodPayload, force: Bool = false) {
            guard let surface else { return }
            if let id = payload.event {
                guard !delivered.contains(id) else { return }
                delivered.insert(id)
            } else {
                guard force || sent[payload.topic] != payload.bytes else { return }
                sent[payload.topic] = payload.bytes
            }
            guard !payload.bytes.isEmpty, payload.bytes.count <= 16 * 1024 * 1024,
                  surface.applyTopic(payload.topic, data: payload.bytes) else {
                // A huge or malformed domain response is not a renderer
                // failure. Keep the last validated snapshot and offer retry.
                let domain = payload.topic.split(separator: ".").first.map(String.init) ?? ""
                if ["library", "browse", "entry", "reader", "more"].contains(domain) {
                    let detail = payload.bytes.count > 16 * 1024 * 1024
                        ? "Too many records for this view. Narrow the search or filter, then retry."
                        : "Could not load the latest data. Retry to refresh this view."
                    let warning = BloodPayload(topic: "domain-error", DomainError(topic: domain, message: detail))
                    if surface.applyTopic(warning.topic, data: warning.bytes) { return }
                }
                DispatchQueue.main.async { [weak self] in self?.onFailure?() }
                return
            }
        }

        func receive(_ bytes: Data) {
            guard let command = try? JSONDecoder().decode(BloodCommand.self, from: bytes) else { onFailure?(); return }
            if command.action == "shell.retry-data" {
                sent = sent.filter { !($0.key == command.value || $0.key.hasPrefix(command.value + ".")) }
            }
            if command.action == "platform.edit" {
                edit(command.value)
            } else {
                if command.action == "shell.route" { closeEditor() }
                onCommand?(command)
            }
        }

        /// Native UITextField provides the actual Apple keyboard, selection,
        /// composition, accessibility focus, dictation and secure IME. Blood
        /// draws the field's nonediting state and receives committed text.
        private struct Edit: Decodable { let action: String; let text: String; let placeholder: String }
        private func edit(_ raw: String) {
            guard let surface, let request = try? JSONDecoder().decode(Edit.self, from: Data(raw.utf8)) else { return }
            closeEditor()
            let candidates = (surface.accessibilityElements ?? []).compactMap { $0 as? UIAccessibilityElement }
            let target = candidates.first(where: { $0.accessibilityLabel == request.placeholder })?.accessibilityFrameInContainerSpace
            let bounds = surface.bounds
            let rect = target.map { $0.intersection(bounds) } ?? CGRect(x: 20, y: 12, width: max(44, bounds.width - 40), height: 44)
            let field = UITextField(frame: rect.isNull || rect.height < 24 ? CGRect(x: 20, y: 12, width: max(44, bounds.width - 40), height: 44) : rect)
            field.delegate = self
            field.font = .preferredFont(forTextStyle: .body)
            field.adjustsFontForContentSizeCategory = true
            field.backgroundColor = .secondarySystemBackground
            field.textColor = .label
            field.layer.cornerRadius = 7
            field.borderStyle = .roundedRect
            field.text = request.text
            field.placeholder = request.placeholder
            field.accessibilityLabel = request.placeholder
            field.clearButtonMode = .whileEditing
            field.returnKeyType = .search
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
            field.addTarget(self, action: #selector(changed(_:)), for: .editingChanged)
            surface.addSubview(field)
            activeField = field
            editAction = request.action
            field.becomeFirstResponder()
        }

        @objc private func changed(_ sender: UITextField) {
            guard let editAction, sender.markedTextRange == nil else { return }
            apply(BloodPayload(topic: "intent", BloodCommand(action: editAction, value: sender.text ?? "")), force: true)
        }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            changed(textField)
            if let editAction {
                apply(BloodPayload(topic: "intent", BloodCommand(action: editAction + ".submit", value: textField.text ?? "")), force: true)
            }
            closeEditor()
            return true
        }
        func textFieldDidEndEditing(_ textField: UITextField) {
            if activeField === textField { closeEditor() }
        }
        private func closeEditor() {
            guard let field = activeField else { return }
            activeField = nil; editAction = nil
            field.resignFirstResponder()
            field.removeFromSuperview()
        }

        func updateArt(_ updated: [UInt64: BloodArtRef]) {
            guard art != updated else { return }
            let changed = visible.filter { art[$0] != updated[$0] }
            art = updated
            for id in changed { evict(id, removeDemand: false); load(id) }
        }
        func artEvent(_ kind: UInt32, _ id: UInt64) {
            if kind == 4 { visible.insert(id); load(id) }
            else if kind == 5 { evict(id, removeDemand: true) }
        }
        private func evict(_ id: UInt64, removeDemand: Bool) {
            if removeDemand { visible.remove(id) }
            loads.removeValue(forKey: id)?.cancel()
            _ = surface?.applyArtwork(nil, rowID: id)
        }
        private func load(_ id: UInt64) {
            guard loads[id] == nil, let item = art[id] else { return }
            loads[id] = Task { [weak self] in
                let image: UIImage?
                if let asset = item.asset, let bundled = UIImage(named: asset) {
                    if let tint = item.tint {
                        let color = UIColor(red: CGFloat((tint >> 16) & 255) / 255,
                                            green: CGFloat((tint >> 8) & 255) / 255,
                                            blue: CGFloat(tint & 255) / 255, alpha: 1)
                        image = bundled.withTintColor(color, renderingMode: .alwaysOriginal)
                    } else { image = bundled.withRenderingMode(.alwaysOriginal) }
                }
                else if let raw = item.url, let url = URL(string: raw) { image = try? await CoverPipeline.shared.image(for: url, maxPixelSize: 512) }
                else { image = nil }
                guard let self, !Task.isCancelled, visible.contains(id), art[id] == item else { return }
                loads.removeValue(forKey: id)
                if let image { _ = surface?.applyArtwork(image, rowID: id) }
            }
        }
        func shutdown() {
            closeEditor()
            for task in loads.values { task.cancel() }
            loads.removeAll()
            visible.removeAll()
        }
    }
}
