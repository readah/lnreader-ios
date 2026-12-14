// VoiceGlow.swift
// Soft painterly gradient surface for a narrator's identity, matching LNReader's
// twilight-indigo, sakura, and prism-light artwork palette without Metal shaders.

import SwiftUI

/// A narrator's voice drawn as a smooth, native SwiftUI gradient pill or dot.
///
/// Replaces the previous Metal glass shader with a lightweight, matte painterly
/// gradient harmonized with the app's twilight & sakura artwork palette.
struct VoiceGlowSurface: View {
    let voiceId: String
    /// Nil makes a capsule, which is a circle on a square frame.
    var cornerRadius: CGFloat? = nil
    var animated = true
    var intensity: Double = 1
    var halo: CGFloat = 0

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let colors = TTSVoicePalette.colors(for: voiceId)
        let accent = TTSVoicePalette.accent(for: voiceId)

        GeometryReader { geometry in
            let r = radius(for: geometry.size)
            let shape = VoiceGradientShape(cornerRadius: r)

            ZStack {
                shape
                    .fill(
                        LinearGradient(
                            colors: colors,
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                if !reduceTransparency {
                    shape
                        .fill(
                            RadialGradient(
                                colors: [
                                    Color.white.opacity(0.22 * intensity),
                                    Color.clear
                                ],
                                center: .topLeading,
                                startRadius: 2,
                                endRadius: max(geometry.size.width, geometry.size.height) * 0.85
                            )
                        )
                }

                shape
                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
            }
            .shadow(
                color: halo > 0 && !reduceTransparency
                    ? accent.opacity(0.32 * intensity)
                    : .clear,
                radius: min(halo, 8),
                y: 2
            )
        }
        .accessibilityHidden(true)
    }

    private func radius(for size: CGSize) -> CGFloat {
        let wanted = cornerRadius ?? size.height / 2
        return max(0, min(wanted, min(size.width, size.height) / 2))
    }

    private struct VoiceGradientShape: InsettableShape {
        var cornerRadius: CGFloat
        var insetAmount: CGFloat = 0

        func path(in rect: CGRect) -> Path {
            let insetRect = rect.insetBy(dx: insetAmount, dy: insetAmount)
            let r = max(0, cornerRadius - insetAmount)
            return Path(roundedRect: insetRect, cornerRadius: r, style: .continuous)
        }

        func inset(by amount: CGFloat) -> Self {
            var copy = self
            copy.insetAmount += amount
            return copy
        }
    }
}

/// A 12pt voice marker for a row that is about the recording, not the narrator.
struct VoiceGlowDot: View {
    let voiceId: String

    var body: some View {
        VoiceGlowSurface(voiceId: voiceId, halo: 3)
            .frame(width: 12, height: 12)
    }
}
