// Compact book identity and one primary action. The actual cover is the zoom
// anchor; the layout leaves room for chapters, instead of a fixed screen hero.
import SwiftUI

struct EntryHeaderView<Actions: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var suppressTap = false

    var transitionNamespace: Namespace.ID? = nil
    let name: String
    let author: String?
    var artist: String? = nil
    let cover: String?
    let status: EntryStatus
    var source: String? = nil
    var hasStartedReading = true
    var isFinished = false
    var continueChapterName: String? = nil
    var canStartReading = true
    var inLibrary = false
    var isAddingToLibrary = false
    let onContinueReading: () -> Void
    let onToggleLibrary: () -> Void
    var onScrollToCurrent: (() -> Void)? = nil
    var onCopyTitle: (() -> Void)? = nil
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    artwork
                    identity
                }
            } else {
                HStack(alignment: .top, spacing: 14) {
                    artwork
                    identity
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack(spacing: 8) {
                continueButton
                libraryButton
            }
            actions
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var artwork: some View {
        EntryCoverView(url: cover, aspectRatio: 2 / 3, cornerRadius: 8)
            .frame(width: 108, height: 162)
            .background { BookHeroAnchor() }
            .accessibilityHidden(true)
    }

    private var byline: String? {
        var names: [String] = []
        for name in [author, artist].compactMap({ $0?.trimmingCharacters(in: .whitespaces) })
            where !name.isEmpty && !names.contains(name) {
            names.append(name)
        }
        return names.isEmpty ? nil : names.joined(separator: " · ")
    }

    private var statusLine: String {
        [status == .unknown ? nil : status.displayName, source]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .onLongPressGesture(minimumDuration: 0.5) { onCopyTitle?() }
                .accessibilityAction(named: Text("Copy title")) { onCopyTitle?() }

            if let byline {
                Text(byline)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !statusLine.isEmpty {
                Text(statusLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var continueButton: some View {
        Button {
            if suppressTap {
                suppressTap = false
                return
            }
            onContinueReading()
        } label: {
            VStack(spacing: 2) {
                AppLabel(
                    isFinished ? "All caught up" : (hasStartedReading ? "Continue" : "Start reading"),
                    systemName: isFinished ? "checkmark.circle.fill" : "book.fill",
                    size: 16, relativeTo: .body
                )
                .font(.headline)
                if !isFinished, let chapter = continueChapterName, !chapter.isEmpty {
                    Text(chapter)
                        .font(.caption)
                        .foregroundStyle(AppTheme.onPrimaryFill.opacity(0.8))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
            .foregroundStyle(AppTheme.onPrimaryFill)
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(AppTheme.primaryFill, in: .rect(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canStartReading)
        .opacity(canStartReading ? 1 : 0.45)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                guard canStartReading, let onScrollToCurrent else { return }
                Haptics.shared.impact(.medium)
                suppressTap = true
                Task { try? await Task.sleep(for: .milliseconds(600)); suppressTap = false }
                onScrollToCurrent()
            }
        )
        .accessibilityAction(named: Text("Scroll to current chapter")) { onScrollToCurrent?() }
        .bookTransitionSource("continue", in: transitionNamespace)
    }

    private var libraryButton: some View {
        Button(action: onToggleLibrary) {
            Image(systemName: inLibrary ? "heart.fill" : "heart")
                .font(.title3.weight(.medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(inLibrary ? AppTheme.onPrimaryFill : Color.primary)
                .frame(width: 48, height: 48)
                .background(inLibrary ? AppTheme.primaryFill : AppTheme.surface, in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(isAddingToLibrary)
        .accessibilityLabel(inLibrary ? "Remove from library" : "Add to library")
    }
}
