// MoreView.swift
// Settings hub: profile and sync, then grouped navigation rows in a native inset list.

import PhotosUI
import SwiftData
import SwiftUI

struct MoreView: View {
    @Environment(SyncManager.self) private var syncManager
    @Environment(\.modelContext) private var modelContext
    @Query private var profiles: [UserProfile]

    @State private var showingEditProfile = false
    @State private var showingSignIn = false
    @State private var showingRestore = false
    @State private var showingSignOut = false
    @State private var showingRestartOnboarding = false

    private var userProfile: UserProfile {
        profiles.first ?? UserProfile(name: "Reader")
    }

    var body: some View {
        AppNavigationStack {
            AppForm {
                profileSection
                libraryManagementSection
                syncSection
                settingsSection
                infoSection
            }
            .appNavigationTitle("More")
            .appSheet(isPresented: $showingEditProfile) {
                ProfileEditSheet(profile: userProfile)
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
            .onAppear {
                ensureProfileExists()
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

    // MARK: - Profile

    private var profileSection: some View {
        Section {
            HStack(spacing: 14) {
                avatar

                VStack(alignment: .leading, spacing: 2) {
                    Text(userProfile.name)
                        .font(Typography.headline)
                    Text(accountSubtitle)
                        .font(Typography.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    Haptics.shared.impact(.light)
                    showingEditProfile = true
                } label: {
                    AppIcon(systemName: "pencil", size: 17, relativeTo: .body)
                }
                .appBorderedButtonStyle()
                .buttonBorderShape(.circle)
                .accessibilityLabel("Edit profile")
            }
        }
    }

    private var accountSubtitle: String {
        if let currentUser = syncManager.currentUser {
            return currentUser.displayUsername ?? currentUser.username ?? "Signed in"
        }
        return "Reading on this device"
    }

    @ViewBuilder
    private var avatar: some View {
        if let data = userProfile.avatarData, let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: 52, height: 52)
                .clipShape(Circle())
                .overlay(Circle().stroke(AppTheme.hairline, lineWidth: 1))
        } else {
            Image(systemName: "person.crop.circle.fill")
                .resizable()
                .foregroundStyle(.secondary)
                .frame(width: 52, height: 52)
        }
    }

    // MARK: - Sync

    private var syncSection: some View {
        Section {
            if syncManager.currentUser == nil {
                Button {
                    Haptics.shared.impact(.light)
                    showingSignIn = true
                } label: {
                    HStack(spacing: 12) {
                        AppIcon(systemName: "person.crop.circle.badge.plus", size: 22, relativeTo: .title2)
                            .font(Typography.title)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Sign in or create account")
                                .font(Typography.headline)
                            Text("Restore your cloud library")
                                .font(Typography.body)
                        }
                        Spacer(minLength: 0)
                        AppIcon(systemName: "chevron.right", size: 17, relativeTo: .body)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Opens account setup. An account is not required to read.")
            } else {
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
            link("Downloads", symbol: "arrow.down.circle") { OfflineLibraryView() }
            link("Bookmarks", symbol: "bookmark") { BookmarksView() }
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
                AppLabel("Restart Onboarding", systemName: "arrow.counterclockwise", size: 17, relativeTo: .body)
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
        haptic: Haptics.Weight = .light,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        AppNavigationLink {
            // Fired on push: a tap gesture on the link itself swallows touches
            // on the label, leaving only the empty part of the row tappable.
            destination()
                .onAppear { Haptics.shared.impact(haptic) }
        } label: {
            AppLabel(title, systemName: symbol, size: 17, relativeTo: .body)
        }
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
