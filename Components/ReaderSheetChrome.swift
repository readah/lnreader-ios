// ReaderSheetChrome.swift
// Settings surfaces shared by both full-screen readers.

import SwiftUI

extension View {
    func readerControlSurface(selected: Bool = false) -> some View {
        background(selected ? AppTheme.selectionSurface : AppTheme.panel,
                   in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? AppTheme.selectionAccent : AppTheme.subtleBorder, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

/// The preview sheet may supply the text color of its own paper. Keep it on
/// both the title and the close glyph, independently of the app palette.
struct ReaderSheetHeader: View {
    let title: String
    var foreground: Color = AppTheme.foreground
    let onClose: () -> Void
    var onConfirm: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            ReaderBarButton(symbol: "xmark", label: "Close", color: foreground, action: onClose)
            Text(title)
                .font(.system(.title3, design: .serif, weight: .semibold))
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            if let onConfirm {
                ReaderBarButton(symbol: "checkmark", label: "Keep changes",
                                color: foreground, action: onConfirm)
            }
        }
        .frame(minHeight: 48)
    }
}

struct ReaderToggleSegment: View {
    let symbol: String
    let label: String
    var isOn = false
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            Haptics.shared.selection()
            action()
        } label: {
            AppIcon(systemName: symbol, size: 16)
                .foregroundStyle(isOn ? AppTheme.selectionAccent : AppTheme.mutedForeground)
                .frame(minWidth: 44, minHeight: 44)
                .background(isOn ? AppTheme.selectionSurface : .clear,
                            in: RoundedRectangle(cornerRadius: 6))
                .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: isOn)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppPlainButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct SheetActionButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                AppIcon(systemName: systemImage, size: 16, relativeTo: .subheadline)
                Text(title).font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(AppTheme.foreground)
            .readerControlSurface()
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPlainButtonStyle())
    }
}

// MARK: - Info popover

/// A small ⓘ that explains a setting in a popover.
///
/// Reader settings are dense, and a paragraph of footer text under every
/// section drowns the controls. The explanation lives here instead, one tap
/// away, and the sheet stays quiet.
struct InfoButton: View {
    let text: String
    @State private var isShowing = false

    var body: some View {
        Button {
            isShowing = true
        } label: {
            AppIcon(systemName: "info.circle", size: 13, relativeTo: .body)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .contentShape(.rect)
        }
        .buttonStyle(AppPlainButtonStyle())
        .accessibilityLabel("More about this setting")
        .popover(isPresented: $isShowing) {
            Text(text)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                .padding(16)
                .frame(width: 280)
                // Keep it a popover on iPhone too; adapting to a sheet would
                // cover the very control being explained.
                .presentationCompactAdaptation(.popover)
        }
    }
}

/// A section header with its explanation behind an ⓘ.
struct SettingsSectionHeader: View {
    let title: String
    let info: String

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            InfoButton(text: info)
        }
    }
}
