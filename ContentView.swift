// ContentView.swift
// Root view with the Blood navigation bar.

import SwiftData
import SwiftUI
import UIKit

/// The real app shell. Blood owns its bottom navigation surface; native stacks
/// continue to host the existing reader, forms and service actions.
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.springUnblurMotion) private var springUnblurMotion
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(LibraryManager.self) private var libraryManager
    @Environment(SyncManager.self) private var syncManager
    @Environment(SourceManager.self) private var sourceManager
    @Environment(\.modelContext) private var modelContext
    @AppStorage(AppTab.openingKey) private var openingPreference = AppTab.library.rawValue
    @AppStorage("general.autoUpdateOnLaunch") private var autoUpdateOnLaunch = false
    @AppStorage(MinimalMode.enabledKey) private var minimalMode = false
    @AppStorage(ChromeAppearance.noLiquidGlassKey) private var noLiquidGlass = ChromeAppearance.defaultNoLiquidGlass
    @AppStorage(AppearanceTint.enabledKey) private var tintDetails = false
    @AppStorage(AppearanceTint.strengthKey) private var tintStrength = AppearanceTint.defaultStrength
    @State private var classicTabBarHidden = false
    @State private var updateReceipt: LibraryUpdateProgress.Receipt?
    @State private var keyboardVisible = false
    @State private var selectedTab: AppTab

    init() {
        // Seed state before the first body, never flash Library and jump a frame later.
        _selectedTab = State(initialValue: AppTab.openingTab())
    }
    @State private var readerRouter = ReaderRouter()
    @State private var tabResets: [AppTab: Int] = [:]
    /// Bumped when the History tab is tapped while already showing; resumes the top entry.
    @State private var historyResume = 0
    /// An entry a link asked for. The library pushes it; see `EntryLink`.
    @State private var openedEntry: SourceEntry?

    var body: some View {
        // Minimal Mode is the library alone: no tab bar, no other sections. A
        // vertical swipe on the library's title goes in, and the same swipe on
        // the title inside comes back out. Its three pages — Library, History,
        // Updates — are one vertical pager, so the library can be swapped for
        // either neighbour with a swipe.
        //
        // A crossfade, not the spring-unblur: that transition blurs the whole
        // subtree, and the subtree on the way out of Minimal Mode is the entire
        // library. Blurring hundreds of covers on every frame is what made the
        // switch crawl.
        ZStack {
            if minimalMode {
                MinimalModeView(openedEntry: $openedEntry, updateNotice: updateNotice)
                    .transition(.opacity)
            } else {
                tabRoot
                    .transition(.opacity)
            }
        }
        .animation(springUnblurMotion ? AppMotion.reveal(reduceMotion: reduceMotion) : AppMotion.tabSwitch(reduceMotion: reduceMotion), value: minimalMode)
        .id(ObjectIdentifier(modelContext))
        .overlay(alignment: .top) {
            SyncProgressToast()
                .padding(.horizontal, 16)
                .padding(.top, 8)
        }
        // Present from the root, not the banner: a classic sheet needs the whole screen.
        .appSheet(item: $updateReceipt) { receipt in
            RefreshFailureList(receipt: receipt).appPresentationDetents([.medium, .large])
        }
        .onChange(of: ObjectIdentifier(modelContext.container)) { updateReceipt = nil }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                libraryManager.flushProgress(context: modelContext)
                LibraryMaintenance.schedule()
                LibraryMaintenance.scheduleDownloads()
            } else if phase == .active {
                ChapterDownloadManager.shared.resume()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
            if let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect, frame.height > 100 {
                keyboardVisible = true
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardVisible = false
        }
        .environment(readerRouter)
        .onChange(of: openingPreference) { _, choice in
            if choice != AppTab.lastUsedChoice { UserDefaults.standard.removeObject(forKey: AppTab.lastKey) }
            else if !IncognitoMode.shared.isOn { AppTab.remember(selectedTab) }
        }
        .onChange(of: selectedTab) { _, tab in
            // Incognito history does not leak into the next public launch.
            if !IncognitoMode.shared.isOn { AppTab.remember(tab) }
        }
        .environment(\.isReaderPresented, readerRouter.request != nil)
        // A `lnreader://entry` link (see `EntryLink`) opens in the library stack,
        // so Back lands there. The reader is closed first, or the entry would be
        // pushed behind its cover.
        .onOpenURL { url in
            guard let link = EntryLink.parse(url) else { return }
            readerRouter.close()
            selectedTab = .library
            openedEntry = link.sourceEntry
        }
        // The reader is its own window: anything that opens a chapter goes
        // through the router, and this is the single place it is presented.
        .fullScreenCover(
            item: Binding(
                get: { readerRouter.request },
                set: { readerRouter.request = $0 }
            )
        ) { request in
            ChapterReader(
                sourceKey: request.sourceKey,
                entryURL: request.entryURL,
                kind: request.kind,
                chapterURL: request.chapterURL,
                chapterName: request.chapterName,
                highlightParagraph: request.paragraphIndex,
                directory: request.directory,
                chapterPosition: request.chapterPosition
            )
            .environment(readerRouter)
        }
        .onChange(of: ObjectIdentifier(modelContext)) { _, _ in
            readerRouter.close()
            ChapterDownloadManager.shared.configure(context: modelContext, sources: sourceManager)
        }
        .task {
            await syncManager.loadSession()
            // Sources are registered in `SourceManager.init`: a link can open an
            // entry before this task gets here.
            ChapterDownloadManager.shared.configure(context: modelContext, sources: sourceManager)
            LibraryMaintenance.schedule()
            // The HTTP stack gets its Cloudflare solver before any source is browsed.
            await CloudflareSolveGate.shared.install(WebKitCloudflareSolver())
            if autoUpdateOnLaunch {
                // A library update is two requests per book plus a merge pass on
                // the main actor. Starting it inside the launch task means the
                // first scroll of the session competes with it. Give the first
                // frame and the first tap a clear run.
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard !Task.isCancelled else { return }
                await libraryManager.updateLibrary(context: modelContext, sourceManager: sourceManager, automatic: true)
            }
        }
        // The adapter reads `noLiquidGlass`, so the environment has to be
        // outside it; applied the other way round it always saw the default.
        .modifier(AppRootButtonStyle())
        .environment(\.noLiquidGlass, noLiquidGlass)
        // One slider, one source of truth: every sheet, card and control reads
        // this instead of hard-coding its own tint opacity.
        .environment(\.coverTintStrength, tintDetails ? tintStrength : 0)
    }

    private var updateNotice: LibraryUpdateNotice? {
        guard !keyboardVisible, readerRouter.request == nil,
              let run = libraryManager.updateProgress, !run.noticeDismissed,
              run.storeID == ObjectIdentifier(modelContext.container) else { return nil }
        return LibraryUpdateNotice(run: run) { updateReceipt = $0 }
    }

    private func selectTab(_ tab: AppTab) {
        guard tab == selectedTab else {
            selectedTab = tab
            return
        }
        switch tab {
        case .library, .browse, .more:
            tabResets[tab, default: 0] += 1
        case .history:
            historyResume += 1
        case .updates:
            break
        }
    }

    /// Reserve the actual navigation area in the parent layout. The old overlay
    /// and transparent safe-area compensation could not shrink UIKit-hosted Blood
    /// lists, which left the last card behind the floating bar.
    private var tabRoot: some View {
        let backupActive = BackupManager.shared.progress != nil
        let notice = updateNotice

        return VStack(spacing: 0) {
            TabView(selection: Binding(get: { selectedTab }, set: selectTab)) {
                Tab(value: .library) {
                    LibraryView(openedEntry: $openedEntry) { selectedTab = .browse }
                        .id(tabResets[.library, default: 0])
                        .appBackdrop()
                        .toolbarVisibility(.hidden, for: .tabBar)
                        .relayDockVisibility(when: selectedTab == .library)
                } label: {
                    Label(AppTab.library.title, systemImage: AppTab.library.icon)
                }

                Tab(value: .updates) {
                    UpdatesView()
                        .appBackdrop()
                        .toolbarVisibility(.hidden, for: .tabBar)
                        .relayDockVisibility(when: selectedTab == .updates)
                } label: {
                    Label(AppTab.updates.title, systemImage: AppTab.updates.icon)
                }

                Tab(value: .history) {
                    HistoryView(resumeTrigger: historyResume)
                        .appBackdrop()
                        .toolbarVisibility(.hidden, for: .tabBar)
                        .relayDockVisibility(when: selectedTab == .history)
                } label: {
                    Label(AppTab.history.title, systemImage: AppTab.history.icon)
                }

                Tab(value: .browse) {
                    BrowseView()
                        .id(tabResets[.browse, default: 0])
                        .appBackdrop()
                        .toolbarVisibility(.hidden, for: .tabBar)
                        .relayDockVisibility(when: selectedTab == .browse)
                } label: {
                    Label(AppTab.browse.title, systemImage: AppTab.browse.icon)
                }

                Tab(value: .more) {
                    MoreView()
                        .id(tabResets[.more, default: 0])
                        .appBackdrop()
                        .toolbarVisibility(.hidden, for: .tabBar)
                        .relayDockVisibility(when: selectedTab == .more)
                } label: {
                    Label(AppTab.more.title, systemImage: AppTab.more.icon)
                }
            }
            .appPeerArrival(trigger: selectedTab)
            .tabBarMinimizeBehavior(.never)
            .scrollContentBackground(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            if !keyboardVisible && (!classicTabBarHidden || notice != nil || backupActive) {
                BottomActivityPanel(notice: notice, backupActive: backupActive, placement: .tabs) {
                    if !classicTabBarHidden {
                        BloodTabBar(selected: selectedTab, select: selectTab)
                            .frame(maxWidth: 520)
                    }
                }
            }
        }
        .background(AppTheme.canvas)
        .onPreferenceChange(ClassicTabBarHiddenKey.self) { classicTabBarHidden = $0 }
    }
}

private extension View {
    /// TabView may keep inactive stacks mounted. A drill-in on another tab
    /// must not hide the dock for a newly opened root or an incoming deep link.
    func relayDockVisibility(when selected: Bool) -> some View {
        transformPreference(ClassicTabBarHiddenKey.self) { hidden in
            if !selected { hidden = false }
        }
    }
}

private struct SyncProgressToast: View {
    @Environment(SyncManager.self) private var syncManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack {
            if let progress = syncManager.progress {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) {
                        AppIcon(systemName: progress.failed ? "exclamationmark.triangle" : (progress.isFinished ? "checkmark.circle" : "arrow.triangle.2.circlepath"), size: 20)
                            .foregroundStyle(progress.failed ? AppTheme.destructive : .primary)
                        Text(progress.failed ? "Sync failed" : (progress.isFinished ? "Sync complete" : progress.title))
                            .font(Typography.headline)
                        Spacer(minLength: 0)
                        if progress.isFinished {
                            Button {
                                Haptics.shared.selection()
                                syncManager.dismissProgress()
                            } label: {
                                AppIcon(systemName: "xmark", size: 15)
                                    .frame(width: 32, height: 32)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss sync notification")
                        } else {
                            Text(progress.fraction, format: .percent.precision(.fractionLength(0)))
                                .font(Typography.caption)
                                .monospacedDigit()
                        }
                    }
                    Text(progress.detail)
                        .font(Typography.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(progress.failed ? 4 : 2)
                    ProgressView(value: progress.fraction)
                        .progressViewStyle(.linear)
                        .tint(progress.failed ? AppTheme.destructive : .primary)
                        .accessibilityLabel("Sync progress")
                }
                .padding(16)
                .frame(maxWidth: 420)
                .appGlassEffect(.regular, in: .rect(cornerRadius: 24))
                .appReveal(edge: .top)
                .transition(.move(edge: .top))
            }
        }
        .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: syncManager.progress?.id)
    }
}

#Preview {
    ContentView()
        .modelContainer(for: [Entry.self, Chapter.self, History.self], inMemory: true)
}
