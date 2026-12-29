// The library refresh notice and its per-run failure report.
import SwiftUI

struct LibraryUpdateNotice: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(LibraryManager.self) private var library
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    let run: LibraryUpdateProgress
    let showFailures: (LibraryUpdateProgress.Receipt) -> Void

    private var canCancel: Bool { !run.isFinished && !run.isCancelling }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            statusIcon(run)
                .padding(.top, 7)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.headline).font(Typography.headline).foregroundStyle(AppTheme.foreground)
                    Text(run.detail).font(Typography.caption).foregroundStyle(AppTheme.mutedForeground)
                        .lineLimit(2)
                        .accessibilityLabel(run.detail)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                if let receipt = run.receipt {
                    Button {
                        Haptics.shared.selection()
                        showFailures(receipt)
                    } label: {
                        Text("View failed updates")
                            .font(Typography.caption.weight(.semibold))
                            .frame(minHeight: 44, alignment: .leading)
                            .contentShape(.rect)
                    }
                    .buttonStyle(AppPlainButtonStyle())
                    .accessibilityHint("Review errors and open affected entries")
                }
            }
            .padding(.top, 4)
            Spacer(minLength: 0)
            if canCancel {
                Button {
                    guard library.updateProgress?.id == run.id else { return }
                    Haptics.shared.selection()
                    library.cancelUpdate()
                } label: {
                    AppIcon(systemName: "stop.circle", size: 17, relativeTo: .body)
                        .frame(width: 44, height: 44).contentShape(.rect)
                }
                .buttonStyle(AppPlainButtonStyle())
                .accessibilityLabel("Stop library update")
            }
            Button {
                Haptics.shared.selection()
                library.dismissUpdateNotice(id: run.id)
            } label: {
                AppIcon(systemName: "xmark", size: 15, relativeTo: .body)
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(AppPlainButtonStyle())
            .accessibilityLabel("Dismiss update notification")
            .accessibilityHint(run.isFinished ? "" : "The update continues in the background")
        }
        .padding(.leading, 14).padding(.trailing, 3).padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        // Don't make a successful check a permanent obstacle.
        // Never time out actionable results, failures, or VoiceOver users.
        .task(id: expiryID(for: run)) {
            guard let id = expiryID(for: run) else { return }
            do { try await Task.sleep(for: .seconds(7)) } catch { return }
            library.dismissUpdateNotice(id: id)
        }
    }

    private func expiryID(for run: LibraryUpdateProgress) -> UUID? {
        guard scenePhase == .active, !voiceOver, run.isFinished,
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
                .animation(AppMotion.quickReveal(reduceMotion: reduceMotion), value: run.fraction)
        } else {
            ProgressView().controlSize(.small)
        }
    }
}

struct RefreshFailureList: View {
    @Environment(\.appDismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var path = NavigationPath()
    @State private var missingEntry = false
    let receipt: LibraryUpdateProgress.Receipt

    var body: some View {
        AppNavigationStack(path: $path) {
            List(receipt.failures) { failure in
                Button {
                    guard let entry = context.model(for: failure.id) as? Entry,
                          !entry.isDeleted else {
                        missingEntry = true
                        return
                    }
                    path.append(entry)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(failure.title).font(Typography.headline)
                        Text(failure.source).font(Typography.caption).foregroundStyle(.secondary)
                        Text(failure.message).font(Typography.body).foregroundStyle(.secondary)
                        AppLabel("Open entry", systemName: "chevron.forward", size: 12, relativeTo: .caption)
                            .font(Typography.caption.weight(.semibold))
                            .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain).scrollContentBackground(.hidden).appBackdrop()
            .appNavigationTitle("Failed updates")
            .appAlert("Entry no longer available", isPresented: $missingEntry) {
                Button("OK", role: .cancel) {}
            }
            .appNavigationDestination(for: Entry.self) { entry in
                EntryDetailView(entry: entry) { replacement in
                    if !path.isEmpty { path.removeLast() }
                    path.append(replacement)
                }
                .id(entry.persistentModelID)
            }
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
    @Environment(\.displayScale) private var displayScale
    let notice: LibraryUpdateNotice?
    let backupActive: Bool
    enum Placement { case floating, tabs, classic }
    var placement: Placement = .floating
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        let expanded = notice != nil || backupActive
        let rows = VStack(spacing: 0) {
            if let notice {
                notice.frame(maxWidth: placement == .tabs ? 520 : .infinity).transition(rowTransition)
            }
            if backupActive {
                BackupActivityBanner().frame(maxWidth: placement == .tabs ? 520 : .infinity).transition(rowTransition)
            }
            controls()
        }
        .frame(maxWidth: .infinity)
        .padding(.top, expanded && placement != .classic ? 6 : 0)
        .background {
            if expanded {
                // Catch taps between controls before they reach the library.
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture {}
                    .accessibilityHidden(true)
            }
        }

        Group {
            if placement == .tabs {
                // One edge-to-edge reserved surface, including the home
                // indicator safe area. No floating glass shell or inset dock.
                rows
                    .background { AppTheme.bar.ignoresSafeArea(edges: .bottom) }
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(AppTheme.subtleBorder)
                            .frame(height: 1 / displayScale)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
            } else if placement == .classic {
                rows.background {
                    FrostedBackdrop(dense: true).ignoresSafeArea(edges: .bottom)
                }
            } else {
                rows
                    .background {
                        Color.clear.appGlassEffect(.regular, in: .rect(cornerRadius: 31))
                            .allowsHitTesting(false)
                            .transition(.opacity)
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
