// LibraryResultDissolve.swift
// A category/filter change keeps the original scroll view and live cover cells.
import CoreGraphics
import Foundation

enum LibraryResultViewport {
    /// The scroll view's inset-adjusted viewport in its own coordinates. The
    /// one-point marker is the start of the results, *below* the category rail.
    /// Never snapshot an offscreen book or anything elsewhere in the window.
    static func visibleSlice(in viewport: CGRect, resultsTop: CGFloat) -> CGRect? {
        guard resultsTop.isFinite, !viewport.isInfinite, !viewport.isNull,
              viewport.width > 0, viewport.height > 0 else { return nil }
        let top = max(viewport.minY, resultsTop)
        guard top < viewport.maxY else { return nil }
        return CGRect(x: viewport.minX, y: top, width: viewport.width, height: viewport.maxY - top)
    }
}

#if canImport(UIKit)
import SwiftUI
import UIKit

@MainActor final class LibraryResultDissolve: NSObject, UIGestureRecognizerDelegate {
    weak var marker: UIView?
    private weak var overlay: UIView?
    private weak var touchObserver: UITapGestureRecognizer?
    var pendingCounts: String?

    func begin(reduceMotion: Bool) {
        guard !reduceMotion, !UIAccessibility.isReduceMotionEnabled else {
            cancel()
            return
        }
        // A fast scrub (or a count finishing mid-fade) retargets the one
        // live collection, rather than stacking more snapshots on top of it.
        guard overlay == nil, let marker,
              marker.window?.windowScene?.activationState == .foregroundActive else { return }
        var ancestor = marker.superview
        while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
        guard let scroll = ancestor as? UIScrollView,
              let slice = LibraryResultViewport.visibleSlice(
                in: scroll.bounds.inset(by: scroll.adjustedContentInset),
                resultsTop: marker.convert(CGPoint.zero, to: scroll).y),
              let cover = scroll.resizableSnapshotView(
                from: slice, afterScreenUpdates: false, withCapInsets: .zero) else { return }

        // A short-lived render-server snapshot, not another live grid. No
        // covering the controls; no duplicate badge/thumbnail tasks, matched
        // cover sources, or accessibility elements.
        cover.frame = slice
        cover.isUserInteractionEnabled = false
        cover.accessibilityElementsHidden = true
        scroll.addSubview(cover)
        overlay = cover
        // Remove outgoing pixels on touch down, before the live row can open
        // or show its long-press menu. This observer rejects every touch.
        let observer = UITapGestureRecognizer()
        observer.cancelsTouchesInView = false
        observer.delaysTouchesBegan = false
        observer.delaysTouchesEnded = false
        observer.delegate = self
        scroll.addGestureRecognizer(observer)
        touchObserver = observer
        UIView.animate(withDuration: 0.16, delay: 0,
                       options: [.curveEaseOut, .allowUserInteraction]) {
            cover.alpha = 0
        } completion: { [weak self] _ in
            cover.removeFromSuperview()
            observer.view?.removeGestureRecognizer(observer)
            if self?.overlay === cover {
                self?.overlay = nil
                self?.touchObserver = nil
            }
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === touchObserver { cancel() }
        return false
    }

    func cancel() {
        pendingCounts = nil
        let cover = overlay
        let observer = touchObserver
        overlay = nil
        touchObserver = nil
        cover?.removeFromSuperview()
        cover?.layer.removeAllAnimations()
        // If called by shouldReceive, leave its recognizer in place until
        // UIKit has finished distributing the initial touch to the real row.
        if let observer {
            DispatchQueue.main.async { observer.view?.removeGestureRecognizer(observer) }
        }
    }
}

/// SwiftUI owns the scroll view and its content offset. This transparent
/// one-point marker only locates the visible result region when asked.
struct LibraryResultBounds: UIViewRepresentable {
    let dissolve: LibraryResultDissolve

    func makeUIView(context: Context) -> UIView {
        let marker = UIView()
        marker.isUserInteractionEnabled = false
        marker.accessibilityElementsHidden = true
        dissolve.marker = marker
        return marker
    }

    func updateUIView(_ marker: UIView, context: Context) {
        dissolve.marker = marker
    }
}
#endif
