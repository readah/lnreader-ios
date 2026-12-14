// VoiceGlow.swift
// Flat, solid pastel surface for a narrator's identity — no gradients, no glow.

import SwiftUI

/// A narrator's voice drawn as a simple, flat solid pastel card or dot.
struct VoiceGlowSurface: View {
    let voiceId: String
    /// Nil makes a capsule (or circle on a square frame).
    var cornerRadius: CGFloat? = nil
    var animated = true
    var intensity: Double = 1
    var halo: CGFloat = 0

    var body: some View {
        let fill = TTSVoicePalette.accent(for: voiceId)

        GeometryReader { geometry in
            let r = radius(for: geometry.size)
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(fill)
        }
        .accessibilityHidden(true)
    }

    private func radius(for size: CGSize) -> CGFloat {
        let wanted = cornerRadius ?? size.height / 2
        return max(0, min(wanted, min(size.width, size.height) / 2))
    }
}

/// A 12pt flat pastel voice marker for a row that is about the recording.
struct VoiceGlowDot: View {
    let voiceId: String

    var body: some View {
        Circle()
            .fill(TTSVoicePalette.accent(for: voiceId))
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)
    }
}
