// BadgeView.swift
// Small count badge for unread chapters and download indicators.

import SwiftUI

/// A small pill badge showing a numeric count, typically overlaid on novel covers.
struct BadgeView: View {
    let count: Int
    var style: BadgeStyle = .accent

    enum BadgeStyle {
        case accent
        case secondary

        var color: Color {
            switch self {
            case .accent: Color.primary
            case .secondary: .secondary
            }
        }
    }

    var body: some View {
        Text("\(count)")
            .font(Typography.small)
            .fontWeight(.bold)
            .foregroundStyle(AppTheme.onPrimaryFill)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(style.color, in: .capsule)
    }
}

#Preview {
    HStack(spacing: 12) {
        BadgeView(count: 5)
        BadgeView(count: 42, style: .secondary)
    }
    .padding()
}
