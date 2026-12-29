// The hero shows the source's actual book identity. The cover remains the
// transition anchor, and the reading action uses the parent’s exact chapter.
import SwiftUI

struct EntryHeaderView<Actions: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var suppressTap = false

    var transitionNamespace: Namespace.ID? = nil
    let name: String
    let author: String?
    var artist: String? = nil
    let cover: String?
    let kind: ContentKind
    let status: EntryStatus
    let sourceName: String
    let source: (any CatalogSource)?
    var hasStartedReading = true
    var isFinished = false
    var continueChapterName: String? = nil
    var canStartReading = true
    var chaptersPending = false
    var inLibrary = false
    var isAddingToLibrary = false
    let onContinueReading: () -> Void
    let onLibraryAction: () -> Void
    var onScrollToCurrent: (() -> Void)? = nil
    var onCopyTitle: (() -> Void)? = nil
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            let identityLayout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
            identityLayout {
                artwork
                identity
            }
            HStack(alignment: .center, spacing: 8) {
                continueButton
                libraryButton
            }
            actions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var artwork: some View {
        EntryCoverView(url: cover, aspectRatio: 5.0 / 7, cornerRadius: 7)
            .frame(width: 105, height: 147)
            .overlay {
                RoundedRectangle(cornerRadius: 7).strokeBorder(AppTheme.subtleBorder)
            }
            .background { BookHeroAnchor() }
            .accessibilityHidden(true)
    }

    private var byline: String? {
        var names: [String] = []
        for name in [author, artist].compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
            where !name.isEmpty && !names.contains(name) {
            names.append(name)
        }
        return names.isEmpty ? nil : names.joined(separator: " · ")
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(kind == .manga ? "Manga" : "Light novel")
                .font(.caption.weight(.bold))
                .textCase(.uppercase)
                .tracking(1.1)
                .foregroundStyle(AppTheme.selectionAccent)
            Text(name)
                .font(.system(.title, design: .serif))
                .foregroundStyle(AppTheme.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .onLongPressGesture(minimumDuration: 0.5) { onCopyTitle?() }
                .accessibilityAction(named: Text("Copy title")) { onCopyTitle?() }
            if let byline {
                Text(byline).font(.subheadline)
                    .foregroundStyle(AppTheme.mutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 5) {
                if let source {
                    SourceIconView(source: source, size: 20).accessibilityHidden(true)
                }
                Text(sourceName).font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.mutedForeground)
            }
            .padding(.top, 2)
            if status != .unknown {
                HStack(spacing: 6) {
                    Circle().frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(status.displayName).font(.caption.weight(.semibold))
                }
                .foregroundStyle(AppTheme.sage)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var readingTitle: String {
        if isFinished { return "All caught up" }
        if !canStartReading { return chaptersPending ? "Loading chapters…" : "No chapters to read" }
        return hasStartedReading ? "Resume reading" : "Start reading"
    }

    private var continueButton: some View {
        Button {
            if suppressTap {
                suppressTap = false
                return
            }
            onContinueReading()
        } label: {
            HStack(spacing: 9) {
                AppIcon(systemName: isFinished ? "checkmark" : "book", size: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(readingTitle).font(.subheadline.weight(.semibold))
                    if !isFinished, let chapter = continueChapterName, !chapter.isEmpty {
                        Text(chapter).font(.caption)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if canStartReading && !dynamicTypeSize.isAccessibilitySize {
                    AppIcon(systemName: "chevron.right", size: 12).accessibilityHidden(true)
                }
            }
            .multilineTextAlignment(.leading)
            .foregroundStyle(AppTheme.onPrimaryFill)
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .background(AppTheme.primaryFill, in: .rect(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPlainButtonStyle())
        .disabled(!canStartReading)
        .opacity(canStartReading ? 1 : 0.6)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                guard canStartReading, let onScrollToCurrent else { return }
                Haptics.shared.impact(.medium)
                suppressTap = true
                Task { try? await Task.sleep(for: .milliseconds(600)); suppressTap = false }
                onScrollToCurrent()
            }
        )
        .accessibilityLabel(readingTitle)
        .accessibilityValue(continueChapterName ?? "")
        .accessibilityAction(named: Text("Scroll to current chapter")) {
            if canStartReading { onScrollToCurrent?() }
        }
        .bookTransitionSource("continue", in: transitionNamespace)
    }

    private var libraryButton: some View {
        Button(action: onLibraryAction) {
            ZStack {
                if isAddingToLibrary {
                    ProgressView().controlSize(.small)
                } else {
                    AppIcon(systemName: inLibrary ? "checkmark" : "plus", size: 20)
                        .contentTransition(reduceMotion ? .identity : .opacity)
                }
            }
            .animation(AppMotion.quickReveal(reduceMotion: reduceMotion), value: inLibrary)
            .foregroundStyle(AppTheme.selectionAccent)
            .frame(width: 58, height: 58)
            .background(inLibrary ? AppTheme.selectionSurface : AppTheme.panel,
                        in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(inLibrary ? AppTheme.selectionAccent : AppTheme.subtleBorder)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPlainButtonStyle())
        .disabled(isAddingToLibrary)
        .accessibilityLabel(inLibrary ? "Manage library categories" : "Add to library")
        .accessibilityValue(inLibrary ? "In library" : "")
    }
}
