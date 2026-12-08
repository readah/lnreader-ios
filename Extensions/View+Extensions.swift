import SwiftUI
#if os(iOS)
import UIKit
#endif

extension View {

    // MARK: - Scroll View

    /// Removes the UIScrollView content-touch delay for the nearest ancestor scroll view.
    /// Without this, iOS waits ~150 ms before passing a touch to subviews while it
    /// decides whether the gesture is a scroll — making long-press feel sluggish.
    func immediateScrollTouches() -> some View {
        #if os(iOS)
            return background(ImmediateScrollTouchesHelper())
        #else
            return self
        #endif
    }


    // MARK: - Keyboard

    /// Dismisses the software keyboard.
    func hideKeyboard() {
        #if os(iOS)
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil, from: nil, for: nil
            )
        #endif
    }

    // MARK: - Keyboard dismissal on background tap

    /// Dismisses the keyboard when the user taps outside any text field.
    func appKeyboardDismissOnTap() -> some View {
        #if os(iOS)
        modifier(AppKeyboardDismissOnTap())
        #else
        self
        #endif
    }

    // MARK: - Conditional Modifier

    /// Applies `transform` only when `condition` is `true`.
    ///
    /// ```swift
    /// Text("Hello")
    ///     .if(isHighlighted) { $0.foregroundStyle(.yellow) }
    /// ```
    @ViewBuilder
    func `if`<Content: View>(
        _ condition: Bool,
        transform: (Self) -> Content
    ) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }

    // MARK: - Platform Helpers

    /// `true` when running on iPhone (not iPad).
    @MainActor
    var isPhone: Bool {
        #if os(iOS)
            UIDevice.current.userInterfaceIdiom == .phone
        #else
            false
        #endif
    }

    /// `true` when running on iPad.
    @MainActor
    var isPad: Bool {
        #if os(iOS)
            UIDevice.current.userInterfaceIdiom == .pad
        #else
            false
        #endif
    }
}

// MARK: - ImmediateScrollTouchesHelper

#if os(iOS)
    import UIKit

    /// Walks up the UIKit view hierarchy from its anchor point and disables
    /// `delaysContentTouches` on the first `UIScrollView` it finds.
    /// Placed as a `.background()` on a SwiftUI `ScrollView`, this makes
    /// gesture recognisers on cells respond immediately instead of waiting
    /// for the scroll view's 150 ms touch-delay heuristic.
    private struct ImmediateScrollTouchesHelper: UIViewRepresentable {
        func makeUIView(context: Context) -> UIView { UIView() }

        func updateUIView(_ uiView: UIView, context: Context) {
            // Defer one run-loop so the view hierarchy is fully assembled.
            DispatchQueue.main.async {
                var ancestor: UIView? = uiView.superview
                while let view = ancestor {
                    if let scrollView = view as? UIScrollView {
                        scrollView.delaysContentTouches = false
                        return
                    }
                    ancestor = view.superview
                }
            }
        }
    }
#endif


#if os(iOS)
/// A window-level tap recognizer that resigns the keyboard on any tap that
/// does not land on a text field. It never cancels touches and recognizes
/// simultaneously, so scrolling, rows, buttons and holds keep working.
/// Checking the hit view is what lets you move between fields: a tap on a
/// field must not resign the focus it just gained.
private final class AppKeyboardDismissTap: UITapGestureRecognizer, UIGestureRecognizerDelegate {
    private weak var installedWindow: UIWindow?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
        addTarget(self, action: #selector(dismiss))
    }

    func install(on window: UIWindow) {
        installedWindow = window
        window.addGestureRecognizer(self)
    }

    func uninstall() {
        view?.removeGestureRecognizer(self)
        installedWindow = nil
    }

    @objc private func dismiss() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
        )
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool { true }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let window = installedWindow ?? view else { return false }
        let point = location(in: window)
        guard let hit = window.hitTest(point, with: nil) else { return false }
            var candidate: UIView? = hit
            while let view = candidate {
                if view is UITextField || view is UITextView { return false }
                // A control handles its own action (Clear refocuses the field,
                // Close collapses it). Resigning here would fight that action.
                if view is UIControl { return false }
                candidate = view.superview
            }
            return true
    }
}

private final class AppKeyboardDismissToken {
    var recognizer: AppKeyboardDismissTap?
}

/// Attached once at the app root: every custom search field and input form,
/// including classic-mode search bars, closes when the user taps elsewhere.
private struct AppKeyboardDismissOnTap: ViewModifier {
    @State private var token = AppKeyboardDismissToken()

    func body(content: Content) -> some View {
        content
            .onAppear {
                // Defer a frame so the key window exists before installing.
                DispatchQueue.main.async {
                    guard token.recognizer == nil else { return }
                    guard let window = UIApplication.shared.connectedScenes
                        .compactMap({ $0 as? UIWindowScene })
                        .filter({ $0.activationState == .foregroundActive })
                        .flatMap({ $0.windows })
                        .first(where: { $0.isKeyWindow }) else { return }
                    let recognizer = AppKeyboardDismissTap()
                    recognizer.install(on: window)
                    token.recognizer = recognizer
                }
            }
            .onDisappear {
                token.recognizer?.uninstall()
                token.recognizer = nil
            }
    }
}
#endif
