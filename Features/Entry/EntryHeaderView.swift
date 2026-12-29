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
                HStack(alignment: .top, spacing: 12) {
                    artwork
                    identity
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                let actionLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                    : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
                actionLayout {
                    continueButton
                    libraryButton
                }
                if !isFinished, let chapter = continueChapterName, !chapter.isEmpty {
                    Text(chapter)
                        .font(.caption)
                        .foregroundStyle(AppTheme.mutedForeground)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .accessibilityLabel(Text("Next chapter: " + chapter))
                }
            }
            actions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private var artwork: some View {
        EntryCoverView(url: cover, aspectRatio: 2 / 3, cornerRadius: 8)
            .frame(width: 96, height: 144)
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
                .font(.title2.weight(.bold))
                .foregroundStyle(AppTheme.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .onLongPressGesture(minimumDuration: 0.5) { onCopyTitle?() }
                .accessibilityAction(named: Text("Copy title")) { onCopyTitle?() }

            if let byline {
                Text(byline)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !statusLine.isEmpty {
                Text(statusLine)
                    .font(.caption)
                    .foregroundStyle(AppTheme.mutedForeground)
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
            AppLabel(
                isFinished ? "All caught up" : (hasStartedReading ? "Continue" : "Start reading"),
                systemName: isFinished ? "checkmark" : "book",
                size: 16, relativeTo: .body
            )
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(AppTheme.onPrimaryFill)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(AppTheme.selectionAccent, in: .rect(cornerRadius: 8))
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
        .accessibilityValue(continueChapterName ?? "")
        .accessibilityAction(named: Text("Scroll to current chapter")) {
            if canStartReading { onScrollToCurrent?() }
        }
        .bookTransitionSource("continue", in: transitionNamespace)
    }

    private var libraryButton: some View {
        Button(action: onToggleLibrary) {
            AppLabel(inLibrary ? "Saved" : "Library",
                     systemName: inLibrary ? "heart.fill" : "heart",
                     size: 16, relativeTo: .body)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(AppTheme.foreground)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .background {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(AppTheme.subtleBorder, lineWidth: 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isAddingToLibrary)
        .accessibilityLabel(inLibrary ? "Remove from library" : "Add to library")
    }
}
