// The library refresh notice and its per-run chapter receipt.
import SwiftUI

struct LibraryUpdateNotice: View {
    @Environment(LibraryManager.self) private var library
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    let run: LibraryUpdateProgress
    let showChapters: (LibraryUpdateProgress.Receipt) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            statusIcon(run)
                .padding(.top, 7)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.headline).font(Typography.headline)
                    Text(run.detail).font(Typography.caption).foregroundStyle(.secondary)
                        .lineLimit(2)
                        .accessibilityLabel(run.detail)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                if let receipt = run.receipt {
                    Button {
                        Haptics.shared.selection()
                        showChapters(receipt)
                    } label: {
                        Text("View new chapters")
                            .font(Typography.caption.weight(.semibold))
                            .frame(minHeight: 44, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows only the chapters added in this refresh")
                }
            }
            .padding(.top, 4)
            Spacer(minLength: 0)
            Button {
                guard library.updateProgress?.id == run.id else { return }
                Haptics.shared.selection()
                if run.isFinished || run.isCancelling {
                    library.dismissUpdateNotice(id: run.id)
                } else {
                    library.cancelUpdate()
                }
            } label: {
                AppIcon(systemName: "xmark", size: 15, relativeTo: .body)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(run.isFinished || run.isCancelling
                ? "Dismiss update notification" : "Cancel library update")
        }
        .padding(.leading, 14).padding(.trailing, 3).padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        // Don't make an uneventful automatic check a permanent obstacle.
        // Never time out actionable results, failures, or VoiceOver users.
        .task(id: expiryID(for: run)) {
            guard let id = expiryID(for: run) else { return }
            do { try await Task.sleep(for: .seconds(7)) } catch { return }
            library.dismissUpdateNotice(id: id)
        }
    }

    private func expiryID(for run: LibraryUpdateProgress) -> UUID? {
        guard scenePhase == .active, !voiceOver, run.isFinished, run.books.isEmpty,
              !run.hasProblems, !run.wasCancelled, run.note == nil, run.notInstalled == 0 else { return nil }
        return run.id
    }

    @ViewBuilder private func statusIcon(_ run: LibraryUpdateProgress) -> some View {
        if run.isFinished {
            let symbol = run.hasProblems ? "exclamationmark.triangle" :
                (run.wasCancelled || run.note != nil || run.total == 0 ? "info.circle" : "checkmark.circle")
            AppIcon(systemName: symbol, size: 19)
                .foregroundStyle(run.hasProblems ? AppTheme.warning : .primary)
        } else if run.total > 0 {
            ProgressView(value: run.fraction).progressViewStyle(.circular)
        } else {
            ProgressView().controlSize(.small)
        }
    }
}

struct RefreshChapterList: View {
    @Environment(\.appDismiss) private var dismiss
    let receipt: LibraryUpdateProgress.Receipt

    var body: some View {
        AppNavigationStack {
            List {
                ForEach(receipt.books) { book in
                    Section {
                        ForEach(book.chapters) { chapter in
                            Text(chapter.name.isEmpty ? chapter.id : chapter.name)
                                .font(Typography.body)
                        }
                    } header: {
                        VStack(alignment: .leading) {
                            Text(book.title).font(Typography.headline)
                            Text(book.source).font(Typography.caption)
                        }
                        .textCase(nil)
                    }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).appBackdrop()
            .appNavigationTitle("New chapters")
            .appToolbar {
                AppToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

struct BackupActivityBanner: View {
    @State private var backupManager = BackupManager.shared
    @State private var showBackupDetail = false

    var body: some View {
        if let progress = backupManager.progress {
            Button { showBackupDetail = true } label: { backupBannerLabel(progress) }
                .buttonStyle(AppPlainButtonStyle())
                .appSheet(isPresented: $showBackupDetail) {
                    BackupProgressSheet(manager: backupManager).appPresentationDetents([.medium, .large])
                }
        }
    }

    private func backupBannerLabel(_ progress: BackupProgress) -> some View {
        HStack(spacing: 12) {
            if progress.isFinished {
                AppIcon(systemName: progress.icon, size: 17)
                    .foregroundStyle(backupIconColor(progress))
            } else {
                ProgressView(value: progress.fraction)
                    .progressViewStyle(.circular)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(progress.headline).font(.subheadline.weight(.semibold))
                Text(progress.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            AppIcon(systemName: "chevron.up", size: 12, relativeTo: .caption).font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .contentShape(.rect)
    }

    private func backupIconColor(_ progress: BackupProgress) -> Color {
        if progress.error != nil { return AppTheme.destructive }
        if progress.wasCancelled { return AppTheme.warning }
        return progress.unmatchedSources.isEmpty ? Color.green : AppTheme.warning
    }
}


/// One surface for all live rows and the controls underneath them.
struct BottomActivityPanel<Controls: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let notice: LibraryUpdateNotice?
    let backupActive: Bool
    enum Placement { case floating, tabs, classic }
    var placement: Placement = .floating
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        let expanded = notice != nil || backupActive
        let rows = VStack(spacing: 0) {
            if let notice {
                notice.transition(rowTransition)
            }
            if backupActive {
                BackupActivityBanner().transition(rowTransition)
            }
            controls()
        }
        .frame(maxWidth: .infinity)

        Group {
            if placement == .classic {
                rows.background {
                    FrostedBackdrop(dense: true).ignoresSafeArea(edges: .bottom)
                }
            } else {
                rows.padding(.top, expanded ? 6 : 0)
                    .background {
                        if placement != .tabs || expanded {
                            Color.clear.appGlassEffect(.regular, in: .rect(cornerRadius: 31))
                                .allowsHitTesting(false)
                                .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, placement == .floating ? ChromeAppearance.bottomBarMargin : 0)
            }
        }
        .animation(AppMotion.layoutSettle(reduceMotion: reduceMotion), value: notice != nil)
        .animation(AppMotion.layoutSettle(reduceMotion: reduceMotion), value: backupActive)
    }

    private var rowTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom))
    }
}
