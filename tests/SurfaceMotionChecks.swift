// Run on macOS with ./scripts/check.sh surface-motion.
import SwiftUI

@main
struct SurfaceMotionChecks {
    @MainActor static func main() {
        // Sample SwiftUI's actual solver, not a CSS curve or a reimplementation.
        // The pager caps launch velocity at one unit of remaining distance/sec.
        // Deliberately do not claim arbitrary launch velocities cannot overshoot.
        let rate = 240.0
        for duration in [0.30, 0.36, 0.42, 0.56] {
            let spring = AppMotion.surfaceSpring(duration: duration)
            precondition(spring.dampingRatio > 1 && spring.bounce < 0)
            for direction in [-1.0, 1.0] {
                for speed in [0.0, 0.5, 1.0] {
                    var last = 0.0
                    for tick in 0...Int(ceil(duration * 6 * rate)) {
                        let position = spring.value(target: direction, initialVelocity: direction * speed,
                                                    time: Double(tick) / rate)
                        let progress = direction * position
                        precondition(progress.isFinite && progress >= last - 0.000001 && progress <= 1.000001,
                                     "Text-bearing surfaces must not rebound or cross the target")
                        last = progress
                    }
                    precondition(last > 0.995, "Cushioned must still arrive, not crawl indefinitely")
                }
            }
        }

        for pressed in [false, true] {
            precondition(AppMotion.press(pressed: pressed, reduceMotion: true) == nil)
            precondition(AppMotion.press(pressed: pressed, reduceMotion: false) != nil)
        }
        precondition(AppMotion.pageSticky(speed: 900, distance: 40, reduceMotion: true) == nil)
        precondition(AppMotion.layoutSettle(reduceMotion: true) == nil)
        precondition(AppMotion.onboardingPage(reduceMotion: true) == nil)
        let old = Spring(duration: 0.42, bounce: 0.12)
        let new = AppMotion.surfaceSpring(duration: 0.42)
        func peak(_ spring: Spring) -> Double {
            (0...480).map { spring.value(target: 1.0, time: Double($0) / rate) }.max()!
        }
        print(String(format: "PASS: SwiftUI surface curves, 4 durations × 2 directions × 3 launch speeds; page peak %.5f → %.5f; Reduce Motion", peak(old), peak(new)))
    }
}
