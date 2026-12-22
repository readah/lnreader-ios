// A real foreground SwiftUI ScrollView + UIKit snapshot lifecycle smoke.
// Built only by scripts/check-library-motion-simulator.sh, never in LNReader.
import SwiftUI
import UIKit

@main
final class MotionProbeApp: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = MotionProbeScene.self
        return config
    }
}

private struct ProbeFailure: Error { let reason: String }

@objc(MotionProbeScene)
final class MotionProbeScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    let dissolve = LibraryResultDissolve()
    private var ran = false

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView:
            ScrollView {
                Text("Categories").frame(height: 52)
                LazyVStack {
                    ForEach(0..<120, id: \.self) { i in Text("Book \(i)").frame(height: 52) }
                }
                .background(alignment: .topLeading) {
                    LibraryResultBounds(dissolve: dissolve).frame(width: 1, height: 1)
                }
            }
        )
        self.window = window
        window.makeKeyAndVisible()
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard !ran else { return }
        ran = true
        Task { @MainActor in
            // afterScreenUpdates: false requires one real rendered frame.
            try? await Task.sleep(for: .milliseconds(350))
            let output: String
            do { try await exercise(); output = "PASS visible results capture, rapid selection, route cleanup, replacement, Reduce Motion" }
            catch { output = "FAIL \(error)" }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("motion-result.txt")
            try? Data(output.utf8).write(to: url, options: .atomic)
        }
    }

    @MainActor private func exercise() async throws {
        func check(_ condition: Bool, _ why: String) throws {
            if !condition { throw ProbeFailure(reason: why) }
        }
        guard !UIAccessibility.isReduceMotionEnabled else {
            throw ProbeFailure(reason: "Run normal and app-requested reduced motion on a simulator with system Reduce Motion off")
        }
        var ancestor = dissolve.marker?.superview
        while let v = ancestor, !(v is UIScrollView) { ancestor = v.superview }
        guard let scroll = ancestor as? UIScrollView else { throw ProbeFailure(reason: "Missing live result scroll") }
        let initial = Set(scroll.subviews.map { ObjectIdentifier($0) })
        func covers() -> [UIView] {
            scroll.subviews.filter { !initial.contains(ObjectIdentifier($0)) && !$0.isUserInteractionEnabled && $0.accessibilityElementsHidden }
        }
        func observers() -> [UIGestureRecognizer] {
            (scroll.gestureRecognizers ?? []).filter { $0.delegate === dissolve }
        }
        let offset = scroll.contentOffset
        dissolve.begin(reduceMotion: false)
        guard let first = covers().first, let observer = observers().first else {
            throw ProbeFailure(reason: "No snapshot/observer on the real scroll view")
        }
        try check(first.frame.minY >= (dissolve.marker?.convert(CGPoint.zero, to: scroll).y ?? 0), "Captured header")
        try check(!observer.cancelsTouchesInView && !observer.delaysTouchesBegan && !observer.delaysTouchesEnded, "Observer owns/delays a touch")
        dissolve.begin(reduceMotion: false)
        try check(covers().count == 1 && covers().first === first, "Scrub stacked snapshots")
        // This is also the non-touch route callback: what the cover hero will
        // see on keyboard / accessibility open rather than physical touch.
        dissolve.cancel()
        try check(first.superview == nil, "Stale outgoing book on immediate open")
        dissolve.begin(reduceMotion: false)
        guard let second = covers().first else { throw ProbeFailure(reason: "Return did not create fresh overlay") }
        try check(second !== first, "Old snapshot reused after return")
        try? await Task.sleep(for: .milliseconds(300))
        try check(covers().isEmpty && observers().isEmpty, "Overlay or observer survived fade")
        dissolve.begin(reduceMotion: true)
        try check(covers().isEmpty && observers().isEmpty, "Reduce Motion captured a snapshot")
        try check(scroll.contentOffset == offset, "Selection changed scroll offset")
    }
}
