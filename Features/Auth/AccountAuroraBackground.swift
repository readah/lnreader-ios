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
    /// Each screen owns the same solid adaptive canvas. The actual animated
    /// onboarding light field stays in OnboardingBackdrop, not behind lists.
    func appBackdrop() -> some View {
        background {
            AppTheme.canvas
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }
}
