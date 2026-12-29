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
            case .accent: AppTheme.primaryFill
            case .secondary: AppTheme.panel
            }
        }

        var textColor: Color {
            switch self {
            case .accent: AppTheme.onPrimaryFill
            case .secondary: AppTheme.foreground
            }
        }
    }

    var body: some View {
        Text("\(count)")
            .font(Typography.small)
            .fontWeight(.bold)
            .foregroundStyle(style.textColor)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(style.color, in: RoundedRectangle(cornerRadius: 4))
    }
}

#Preview {
    HStack(spacing: 12) {
        BadgeView(count: 5)
        BadgeView(count: 42, style: .secondary)
    }
    .padding()
}
