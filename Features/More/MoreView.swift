// MoreView.swift
// The reading workspace: a local profile, real library tools, and preferences.

import PhotosUI
import SwiftData
import SwiftUI

struct MoreView: View {
    @Environment(SyncManager.self) private var syncManager
    @Environment(\.modelContext) private var modelContext
    @Query private var profiles: [UserProfile]

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @AppStorage(ChromeAppearance.systemFormsKey) private var systemForms = ChromeAppearance.defaultSystemForms

    @State private var downloadCount: Int?
    @State private var bookmarkCount: Int?
    @State private var showingAccount = false
    @State private var showingEditProfile = false
    @State private var showingSignIn = false
    @State private var showingRestore = false
    @State private var showingSignOut = false
    @State private var showingRestartOnboarding = false

    private var usesSystemForm: Bool {
        systemForms || voiceOver || dynamicTypeSize.isAccessibilitySize
    }

    var body: some View {
        AppNavigationStack {
            Group {
                if usesSystemForm {
                    AppForm { hubSections }
                } else {
                    List { hubSections }
                        .listStyle(.plain)
                        .listSectionSpacing(.compact)
                }
            }
            .appNavigationTitle("More")
            .appSheet(isPresented: $showingEditProfile) {
                if let profile = profiles.first { ProfileEditSheet(profile: profile) }
            }
            .appSheet(isPresented: $showingAccount) {
                AppNavigationStack {
                    AppForm { syncSection }
                        .appNavigationTitle("Cloud library")
                        .navigationBarTitleDisplayMode(.inline)
                        .appToolbar {
                            AppToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showingAccount = false }
                            }
                        }
                }
                .appPresentationDetents([.medium, .large])
            }
            .appNavigationDestination(isPresented: $showingSignIn) {
                LiquidGlassOnboardingView(onComplete: {
                    showingSignIn = false
                }, entryPoint: .signIn)
                .navigationBarBackButtonHidden()
                .toolbar(.hidden, for: .navigationBar)
                .toolbar(.hidden, for: .tabBar)
                .preference(key: ClassicTabBarHiddenKey.self, value: true)
            }
            .appConfirmationDialog(
                "Show the onboarding intro again?",
                isPresented: $showingRestartOnboarding,
                titleVisibility: .visible
            ) {
                Button("Restart") { restartOnboarding() }
                Button("Cancel", role: .cancel) {}
            }
            .onAppear { ensureProfileExists() }
            .task(id: scenePhase) {
                if scenePhase == .active { await loadCounts() }
            }
            .onChange(of: syncManager.currentUser == nil) { _, signedOut in
                if signedOut { showingAccount = false }
            }
        }
    }

    private func ensureProfileExists() {
        if profiles.isEmpty {
            let defaultProfile = UserProfile(name: "Reader")
            modelContext.insert(defaultProfile)
            try? modelContext.save()
        }
    }

    @ViewBuilder private var hubSections: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                Text("Your reading workspace")
                    .font(Typography.caption)
                    .foregroundStyle(AppTheme.mutedForeground)
                profileCard
            }
            .padding(.vertical, 4)
            .listRowSeparator(.hidden)
            .listRowBackground(usesSystemForm ? nil : AppTheme.canvas)
        }
        libraryManagementSection
        settingsSection
        infoSection
    }

    // Count in the store, away from the main thread. Do not materialize every
    // downloaded chapter or read relationships while drawing the tab.
    private func loadCounts() async {
        let container = modelContext.container
        let counts = await Task.detached(priority: .utility) { () -> (Int?, Int?) in
            let context = ModelContext(container)
            // The Downloads destination lists both queued and completed rows.
            let downloads = try? context.fetchCount(FetchDescriptor<DownloadItem>())
            let saved = try? context.fetchCount(FetchDescriptor<Chapter>(
                predicate: #Predicate { $0.bookmark && !$0.hidden }
            ))
            let highlights = try? context.fetchCount(FetchDescriptor<Highlight>())
            let bookmarks = saved.flatMap { chapters in highlights.map { chapters + $0 } }
            return (downloads, bookmarks)
        }.value
        guard !Task.isCancelled else { return }
        downloadCount = counts.0
        bookmarkCount = counts.1
    }

    // MARK: - Profile

    private var profileCard: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        let signedIn = syncManager.currentUser != nil
        return layout {
            Button {
                Haptics.shared.impact(.light)
                showingEditProfile = true
            } label: {
                HStack(spacing: 10) {
                    avatar
                    VStack(alignment: .leading, spacing: 3) {
                        Text(profiles.first?.name ?? "Reader")
                            .font(Typography.headline)
                            .foregroundStyle(AppTheme.foreground)
                        Text(accountSubtitle)
                            .font(Typography.caption)
                            .foregroundStyle(AppTheme.mutedForeground)
                    }
                    AppIcon(systemName: "pencil", size: 12)
                        .foregroundStyle(AppTheme.quietForeground)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(AppPlainButtonStyle())
            .disabled(profiles.first == nil)
            .accessibilityLabel("Edit profile: \(profiles.first?.name ?? "Reader")")
            .accessibilityValue(accountSubtitle)

            Button {
                Haptics.shared.impact(.light)
                if signedIn { showingAccount = true }
                else { showingSignIn = true }
            } label: {
                Text(signedIn ? "Account" : "Sign in")
                    .font(Typography.caption)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(AppTheme.raised, in: RoundedRectangle(cornerRadius: 7))
                    .foregroundStyle(AppTheme.foreground)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AppPlainButtonStyle())
            .accessibilityHint(signedIn ? "Cloud restore and sign out" : "An account is not required to read")
        }
        .padding(12)
        .background(AppTheme.panel, in: RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9).strokeBorder(AppTheme.subtleBorder, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var accountSubtitle: String {
        if let user = syncManager.currentUser {
            return user.displayUsername ?? user.username ?? "Signed in"
        }
        return "Reading on this device"
    }

    @ViewBuilder private var avatar: some View {
        if let data = profiles.first?.avatarData, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFill()
                .frame(width: 42, height: 42).clipShape(Circle())
                .accessibilityHidden(true)
        } else {
            AppIcon(systemName: "person", size: 19)
                .foregroundStyle(AppTheme.sage)
                .frame(width: 42, height: 42)
                .background(AppTheme.raised, in: Circle())
                .accessibilityHidden(true)
        }
    }

    // MARK: - Sync

    private var syncSection: some View {
        Section {
            if syncManager.currentUser != nil {
                Button {
                    showingRestore = true
                } label: {
                    HStack {
                        AppLabel("Download cloud library", systemName: "arrow.down.circle", size: 17, relativeTo: .body)
                        if syncManager.isWorking {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(syncManager.isWorking)
                .appConfirmationDialog(
                    "Restore your library from the cloud?",
                    isPresented: $showingRestore,
                    titleVisibility: .visible
                ) {
                    Button("Restore library", action: download)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The cloud copy wins wherever the two disagree. Reading progress made on this device since the last sync is replaced.")
                }

                Button(role: .destructive) {
                    showingSignOut = true
                } label: {
                    AppLabel("Sign out", systemName: "rectangle.portrait.and.arrow.right", size: 17, relativeTo: .body)
                }
                .disabled(syncManager.isWorking)
                .appConfirmationDialog(
                    "Sign out of cloud sync?",
                    isPresented: $showingSignOut,
                    titleVisibility: .visible
                ) {
                    Button("Sign out", role: .destructive) {
                        Task { await syncManager.signOut() }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Your library stays on this device, and your cloud copy is not deleted. Export a backup first if you want to keep a transferable copy of new reading progress.")
                }
            }
        } header: {
            Text("Cloud library")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                syncStatus
                Text(syncManager.currentUser == nil
                     ? "Your account is optional. Read on this device or sign in to restore an existing cloud library."
                     : "Download only. Use Backup & restore to export changes; uploading is unavailable because the server cannot protect a newer cloud copy from being overwritten.")
            }
            .font(Typography.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func download() {
        Task { await syncManager.restore(into: modelContext) }
    }

    @ViewBuilder
    private var syncStatus: some View {
        if let error = syncManager.lastError {
            AppLabel(error, systemName: "exclamationmark.triangle.fill", size: 13, relativeTo: .footnote)
                .font(.footnote)
                .foregroundStyle(AppTheme.destructive)
        } else if let message = syncManager.lastMessage {
            AppLabel(message, systemName: "info.circle.fill", size: 13, relativeTo: .footnote)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if syncManager.currentUser == nil {
            AppLabel("On-device reading · Not signed in", systemName: "iphone", size: 13, relativeTo: .footnote)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else if !syncManager.hasSynced {
            AppLabel("Signed in, no cloud restore yet", systemName: "cloud", size: 13, relativeTo: .footnote)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            AppLabel("Cloud library restored", systemName: "icloud.fill", size: 13, relativeTo: .footnote)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Navigation rows

    private var libraryManagementSection: some View {
        Section("Your reading") {
            link("Downloads", symbol: "arrow.down.circle", count: downloadCount) { OfflineLibraryView() }
            link("Bookmarks", symbol: "bookmark", count: bookmarkCount) { BookmarksView() }
            link("Backup & restore", symbol: "externaldrive") { LibraryBackupView() }
            link("Categories", symbol: "square.grid.2x2") { CategoriesSettingsView() }
            link("Library updates", symbol: "arrow.triangle.2.circlepath") { LibraryUpdateSettingsView() }
            link("Connections", symbol: "link") { ConnectionsSettingsView() }
        }
    }

    private var settingsSection: some View {
        Section("Settings") {
            link("General", symbol: "gearshape") { GeneralSettingsView() }
            link("Appearance", symbol: "paintpalette") { AppearanceSettingsView() }
            link("Reader", symbol: "textformat.size") { ReaderSettingsView() }
            link("TTS", symbol: "waveform") { TTSSettingsView() }
            link("Advanced", symbol: "slider.horizontal.3") { AdvancedSettingsView() }

            Button {
                showingRestartOnboarding = true
            } label: {
                indexLabel("Restart onboarding", symbol: "arrow.counterclockwise")
            }
        }
    }

    private var infoSection: some View {
        Section("About") {
            link("Statistics", symbol: "chart.bar.fill", haptic: .medium) { StatisticsView() }
            link("About", symbol: "info.circle", haptic: .medium) { AboutView() }
        }
    }

    private func restartOnboarding() {
        Haptics.shared.impact(.light)
        UserDefaults.standard.set(false, forKey: OnboardingStorage.completionKey)
    }

    private func link<Destination: View>(
        _ title: String,
        symbol: String,
        count: Int? = nil,
        haptic: Haptics.Weight = .light,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        AppNavigationLink {
            // Fired on push: a tap gesture on the link itself swallows touches
            // on the label, leaving only the empty part of the row tappable.
            destination()
                .onAppear { Haptics.shared.impact(haptic) }
        } label: {
            indexLabel(title, symbol: symbol, count: count)
        }
        .listRowBackground(usesSystemForm ? nil : AppTheme.canvas)
        .listRowSeparatorTint(AppTheme.subtleBorder)
    }

    private func indexLabel(_ title: String, symbol: String, count: Int? = nil) -> some View {
        HStack(spacing: 12) {
            AppIcon(systemName: symbol, size: 19)
                .foregroundStyle(AppTheme.selectionAccent)
                .frame(width: 22)
                .accessibilityHidden(true)
            Text(title).font(Typography.body.weight(.semibold)).foregroundStyle(AppTheme.foreground)
            Spacer(minLength: 4)
            if let count {
                Text(count.formatted()).font(Typography.caption.monospacedDigit())
                    .foregroundStyle(AppTheme.mutedForeground)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

// MARK: - Profile Edit Sheet

struct ProfileEditSheet: View {
    @Bindable var profile: UserProfile
    @Environment(\.appDismiss) private var dismiss
    
    @State private var selectedItem: PhotosPickerItem? = nil
    @State private var nameInput: String = ""
    @State private var currentAvatarData: Data? = nil
    
    var body: some View {
        AppNavigationStack {
            AppForm {
                Section("Avatar") {
                    HStack {
                        Spacer()
                        VStack(spacing: 12) {
                            if let data = currentAvatarData, let uiImage = UIImage(data: data) {
                                Image(uiImage: uiImage)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 100, height: 100)
                                    .clipShape(Circle())
                            } else {
                                Image(systemName: "person.crop.circle.fill")
                                    .resizable()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 100, height: 100)
                            }
                            
                            PhotosPicker(selection: $selectedItem, matching: .images) {
                                Text("Choose Photo")
                            }
                            .onChange(of: selectedItem) { _, newItem in
                                Task {
                                    if let data = try? await newItem?.loadTransferable(type: Data.self) {
                                        currentAvatarData = data
                                    }
                                }
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 8)
                }
                
                Section("Name") {
                    TextField("Enter name", text: $nameInput)
                }
            }
            .appNavigationTitle("Edit Profile")
            .navigationBarTitleDisplayMode(.large)
            .appToolbar {
                AppToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                AppToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        profile.name = nameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Reader" : nameInput
                        profile.avatarData = currentAvatarData
                        dismiss()
                    }
                }
            }
            .onAppear {
                nameInput = profile.name
                currentAvatarData = profile.avatarData
            }
        }
    }
}
