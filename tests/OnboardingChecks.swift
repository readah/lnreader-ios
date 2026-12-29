// swiftc Features/Onboarding/OnboardingGeometry.swift tests/OnboardingChecks.swift -o /tmp/onboarding-checks
import Foundation

@main
enum OnboardingChecks {
    static func main() {
        let suite = "lnreader-onboarding-checks.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("test defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }

        let key = OnboardingStorage.completionKey
        let fresh = OnboardingPresentation(completed: defaults.bool(forKey: key), exit: .idle)
        precondition(!fresh.mountsApp && fresh.mountsIntro)
        precondition(!fresh.appInteractive && fresh.introInteractive && fresh.introVisible)

        // The host writes this flag immediately when Skip/Not now or normal
        // signed-in completion runs, regardless of the exit phase.
        defaults.set(true, forKey: key)
        let mounting = OnboardingPresentation(completed: defaults.bool(forKey: key), exit: .mounting)
        precondition(mounting.mountsApp && mounting.mountsIntro && !mounting.appVisible && mounting.introVisible)
        precondition(!mounting.appInteractive && !mounting.introInteractive)

        let revealing = OnboardingPresentation(completed: defaults.bool(forKey: key), exit: .revealing)
        precondition(revealing.mountsApp && revealing.mountsIntro && revealing.appVisible && !revealing.introVisible)
        precondition(!revealing.appInteractive && !revealing.introInteractive)

        // Simulates restarting the host before its animation task finished, or
        // completion with Reduce Motion (which never starts the animation).
        let relaunched = OnboardingPresentation(completed: UserDefaults(suiteName: suite)!.bool(forKey: key), exit: .idle)
        precondition(relaunched.mountsApp && relaunched.appVisible && !relaunched.mountsIntro)
        precondition(relaunched.appInteractive && !relaunched.introInteractive)

        // Settings -> Restart onboarding only clears the flag. A subsequent
        // completion may run the same exit path again.
        defaults.set(false, forKey: key)
        let replay = OnboardingPresentation(completed: defaults.bool(forKey: key), exit: .idle)
        precondition(replay.mountsIntro && replay.introInteractive && !replay.mountsApp)
        precondition(!replay.appInteractive)

        print("PASS: fresh intro, durable completion during mounting/fade, no invisible touch/accessibility target, relaunch, Reduce Motion and restart")
    }
}
