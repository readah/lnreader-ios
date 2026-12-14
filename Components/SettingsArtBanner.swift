// SettingsArtBanner.swift
// Framed editorial artwork banner for the top of Settings screens.

import SwiftUI

/// A compact, non-interactive artwork card placed in the top section of a Settings screen.
/// Scrolls away naturally with the form and never overlaps controls or text.
struct SettingsArtBanner: View {
    let imageName: String
    var height: CGFloat = 136
    @Environment(\.appFormRow) private var inCustomForm

    var body: some View {
        Section {
            let cornerRadius: CGFloat = inCustomForm ? 16 : 20
            Image(imageName)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
                )
                .padding(.vertical, inCustomForm ? 6 : 0)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .accessibilityHidden(true)
        }
    }
}
