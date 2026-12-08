import SwiftUI

struct OnboardingBackdrop: View {
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(.black)
                .colorEffect(ShaderLibrary.onboardingBackdrop(
                    .float2(geometry.size.width, geometry.size.height), .float(displayScale)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// The onboarding light field behind a screen.
    ///
    /// Each screen paints it: a background outside a `TabView` or
    /// `NavigationStack` is covered by the container's system surface, and
    /// pushed destinations add their own layer.
    func appBackdrop() -> some View {
        background {
            OnboardingBackdrop()
                .ignoresSafeArea()
        }
    }
}
