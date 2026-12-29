// ReaderChromeState.swift - The reader's two states.
//
// Focus: just the content. Control: metadata and actions at the edges.
// One tap moves between them; there is no third state.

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
    let viewportHeight: CGFloat

    init?(x: CGFloat, y: CGFloat, viewportHeight: CGFloat) {
        guard x.isFinite, y.isFinite, viewportHeight.isFinite, viewportHeight > 0 else { return nil }
        self.x = min(1, max(0, x))
        self.y = min(1, max(0, y))
        self.viewportHeight = viewportHeight
    }

    init?(point: CGPoint, viewport: CGSize) {
        guard viewport.width.isFinite, viewport.width > 0 else { return nil }
        self.init(x: point.x / viewport.width, y: point.y / viewport.height, viewportHeight: viewport.height)
    }

    init?(message: Any) {
        guard let point = message as? [String: NSNumber], let x = point["x"],
              let y = point["y"], let h = point["height"] else { return nil }
        self.init(x: CGFloat(x.doubleValue), y: CGFloat(y.doubleValue), viewportHeight: CGFloat(h.doubleValue))
    }

    /// A uniform scale about the actual tap, expressed in this bar's local
    /// coordinates. The same finger is the pivot for both bars, even when it
    /// lies well outside either. Cap the centre's travel at 38 points on iPad.
    func transform(size: CGSize, top: Bool, phase: CGFloat) -> CGAffineTransform {
        let px = x * size.width
        let py = y * viewportHeight - (top ? 0 : viewportHeight - size.height)
        let distance = hypot(px - size.width / 2, py - size.height / 2)
        let contraction = min(0.085, 38 / max(1, distance)) * phase
        return CGAffineTransform(a: 1 - contraction, b: 0, c: 0, d: 1 - contraction,
                                 tx: contraction * px, ty: contraction * py)
    }
}

private struct ReaderBarProjection: GeometryEffect {
    let origin: ReaderChromeOrigin
    let top: Bool
    var phase: CGFloat
    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(origin.transform(size: size, top: top, phase: phase))
    }
}

extension AnyTransition {
    static func readerChrome(from origin: ReaderChromeOrigin?, top: Bool, reduceMotion: Bool) -> Self {
        guard !reduceMotion else { return .identity }
        // A button, keyboard action or auto-hide has no tap pivot. Slide only
        // the chrome from its own edge; the underlying page never moves.
        guard let origin else {
            return .offset(y: top ? -18 : 18).combined(with: .opacity)
        }
        return .modifier(active: ReaderBarProjection(origin: origin, top: top, phase: 1),
                         identity: ReaderBarProjection(origin: origin, top: top, phase: 0))
            .combined(with: .opacity)
    }
}

enum ReaderControlID: Hashable {
    case chapters, settings, comments, voice, narration, playerSettings, playback
}

extension View {
    /// Only the small transport button travels from Listen to Play/Pause.
    /// Matching position, not size, keeps the glyph and slider undistorted.
    @ViewBuilder func readerTransportMatch(in namespace: Namespace.ID, enabled: Bool) -> some View {
        if enabled {
            self.matchedGeometryEffect(id: ReaderControlID.playback, in: namespace, properties: .position)
        } else {
            self
        }
    }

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
