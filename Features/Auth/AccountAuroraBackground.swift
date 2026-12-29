import SwiftUI

extension View {
    /// Each screen owns the same solid adaptive canvas.
    func appBackdrop() -> some View {
        background {
            AppTheme.canvas
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
    }
}
