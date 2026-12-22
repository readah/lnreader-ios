// ReaderChromeState.swift - The reader's two states.
//
// Focus: just the content. Control: every number and every action, floating on
// Liquid Glass. One tap moves between them; there is no third state.

import SwiftUI

enum ReaderChromeState: String, CaseIterable {
    /// Content only — nothing overlays the page.
    case focus
    /// All metadata and actions.
    case control

    var isControl: Bool { self == .control }

    var toggled: ReaderChromeState {
        self == .control ? .focus : .control
    }
}

// A viewport-relative touch, not a stored view frame. Page turns, automatic
// chrome changes and assistive actions without a point have no origin.
struct ReaderChromeOrigin: Equatable {
    let x: CGFloat
    let y: CGFloat

    init?(x: CGFloat, y: CGFloat) {
        guard x.isFinite, y.isFinite else { return nil }
        self.x = min(1, max(0, x))
        self.y = min(1, max(0, y))
    }

    init?(point: CGPoint, viewport: CGSize) {
        guard viewport.width > 0, viewport.height > 0 else { return nil }
        self.init(x: point.x / viewport.width, y: point.y / viewport.height)
    }

    init?(message: Any) {
        guard let point = message as? [String: NSNumber],
              let x = point["x"], let y = point["y"] else { return nil }
        self.init(x: CGFloat(x.doubleValue), y: CGFloat(y.doubleValue))
    }

    /// Top and bottom controls move toward the same finger, from opposite
    /// edges. Travel is deliberately bounded even on a large iPad.
    func offset(top: Bool) -> CGSize {
        CGSize(width: (x - 0.5) * 28, height: top ? y * 36 : (y - 1) * 36)
    }
}

extension AnyTransition {
    static func readerChrome(from origin: ReaderChromeOrigin?, top: Bool, reduceMotion: Bool) -> Self {
        guard !reduceMotion else { return .identity }
        guard let origin else { return .opacity }
        let offset = origin.offset(top: top)
        return .opacity.combined(with: .scale(scale: 0.94, anchor: UnitPoint(x: origin.x, y: top ? 1 : 0)))
            .combined(with: .offset(x: offset.width, y: offset.height))
    }
}

enum ReaderControlID: Hashable {
    case chapters, settings, voice, narration, playerSettings, playback
}

extension View {
    // Both helpers are attached to the real control, before flexible padding.
    // An absent source (automatic narration / keyboard route) keeps the
    // platform's ordinary presentation rather than borrowing a stale control.
    @ViewBuilder func readerControlSource(_ id: ReaderControlID, in namespace: Namespace.ID) -> some View {
        #if os(iOS)
        self.matchedTransitionSource(id: id, in: namespace)
        #else
        self
        #endif
    }

    @ViewBuilder func readerControlDestination(_ id: ReaderControlID?, in namespace: Namespace.ID, reduceMotion: Bool) -> some View {
        #if os(iOS)
        if let id, !reduceMotion {
            self.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
        #else
        self
        #endif
    }
}
