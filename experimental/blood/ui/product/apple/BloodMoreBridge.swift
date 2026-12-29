// Platform persistence and service adapter for the Blood-owned More routes.
import Foundation
import SwiftData
import SwiftUI
import UIKit
import UserNotifications
import UniformTypeIdentifiers

@MainActor
final class BloodMoreBridge {
    private struct Choice: Encodable {
        let value: String
        let label: String
        init(_ value: String, _ label: String? = nil) {
            self.value = value; self.label = label ?? value
        }
    }
    private struct Preference: Encodable {
        let key: String
        let value: String
        let choices: [Choice]
    }
    private struct CategoryData: Encodable {
        let id: UInt64
        let name: String
        let excluded: Bool
        let members: [UInt64]
    }
    private struct BookData: Encodable {
        let id: UInt64
        let title: String
        let source: String
        let strategy: String
    }
    private struct ChapterData: Encodable {
        let id: UInt64
        let book: UInt64
        let title: String
        let name: String
        let detail: String
        let state: String
    }
    private struct Connection: Encodable {
        let id: UInt64
        let name: String
        let connected: Bool
    }
    private struct VoiceData: Encodable {
        let id: String
        let name: String
        let description: String
        let status: String
        let custom: Bool
        let preview: Bool
        let failed: Bool
        let selected: Bool
    }
    private struct AudioData: Encodable {
        let id: String
        let title: String
        let detail: String
    }
    private struct Metric: Encodable {
        let section: String
        let title: String
        let value: Int
        let maximum: Int
        let display: String
    }
    private struct BackupIssue: Encodable, Equatable {
        let name: String
        let count: Int
    }
    private struct BackupActivity: Encodable, Equatable {
        var id = ""
        var headline = ""
        var subtitle = ""
        var fraction = 0.0
        var finished = false
        var cancelling = false
        var failed = false
        var cancelled = false
        var inFlight: [String] = []
        var missing: [BackupIssue] = []
    }
    private struct Snapshot: Encodable {
        let name: String
        let account: String
        let accountStatus: String
        let busy: Bool
        let preferences: [Preference]
        let categories: [CategoryData]
        let books: [BookData]
        let queue: [ChapterData]
        let downloads: [ChapterData]
        let bookmarks: [ChapterData]
        let highlights: [ChapterData]
        let connections: [Connection]
        let voices: [VoiceData]
        let audio: [AudioData]
        let ttsStatus: String
        let storage: String
        let stats: String
        let metrics: [Metric]
        let version: String
        let error: String
    }

    private unowned let host: BloodAppHost
    private var ids: [PersistentIdentifier: UInt64] = [:]
    private var categoryByID: [UInt64: Category] = [:]
    private var entryByID: [UInt64: Entry] = [:]
    private var chapterByID: [UInt64: Chapter] = [:]
    private var itemByID: [UInt64: DownloadItem] = [:]
    private var highlightByID: [UInt64: Highlight] = [:]
    private var nextID: UInt64 = 1
    private var failure = ""
    private var refreshing = false
    private var lastProgress: [String: Double] = [:]
    private var lastBackupActivity: BackupActivity?
    private var lastSyncWorking = false
    private var storageBytes: Int64?
    private var storageCount: Int?
    private var lastAudioState = ""
    private var context: ModelContext { host.modelContext }
    private let defaults = UserDefaults.standard
    private var downloads: ChapterDownloadManager { .shared }

    init(host: BloodAppHost) { self.host = host }

    /// Never make an action refer to another object because the store reordered.
    private func identifier(_ key: PersistentIdentifier) -> UInt64 {
        if let id = ids[key] { return id }
        let id = nextID
        nextID += 1
        ids[key] = id
        return id
    }

    private func preferenceValues() -> [Preference] {
        func toggle(_ key: String, _ fallback: Bool, actual: Bool? = nil, storage: String? = nil) -> Preference {
            let saved = defaults.object(forKey: storage ?? key) as? Bool
            return Preference(key: key, value: (actual ?? saved ?? fallback) ? "true" : "false", choices: [])
        }
        func text(_ key: String, _ fallback: String, _ choices: [Choice], storage: String? = nil) -> Preference {
            Preference(key: key, value: defaults.string(forKey: storage ?? key) ?? fallback, choices: choices)
        }
        func number(_ key: String, _ fallback: Double, _ choices: [Choice], storage: String? = nil) -> Preference {
            let n = (defaults.object(forKey: storage ?? key) as? NSNumber)?.doubleValue ?? fallback
            let raw = n.rounded() == n ? String(Int(n)) : String(n)
            return Preference(key: key, value: raw, choices: choices)
        }
        let strength = (5...20).map { Choice($0 == 20 ? "1" : ($0 == 0 ? "0" : String(Double($0) / 20)), "\($0 * 5)%") }
        let tintStrength = (0...20).map { Choice($0 == 20 ? "1" : ($0 == 0 ? "0" : String(Double($0) / 20)), "\($0 * 5)%") }
        return [
            text("general.defaultSortOrder", SortOrder.lastRead.rawValue, SortOrder.allCases.map { Choice($0.rawValue, $0.displayName) }),
            text("general.defaultSortDirection", SortDirection.descending.rawValue, SortDirection.allCases.map { Choice($0.rawValue) }),
            text("general.defaultDisplayMode", DisplayMode.comfortable.rawValue, DisplayMode.allCases.map { Choice($0.rawValue) }),
            text(AppTab.openingKey, AppTab.library.rawValue, AppTab.allCases.map { Choice($0.rawValue, $0.title) } + [Choice(AppTab.lastUsedChoice, "Last used tab")]),
            toggle("general.showUnreadBadges", true),
            toggle("general.showNewBadges", false),
            toggle("general.showDownloadBadges", false),
            toggle("general.showLanguageBadges", false),
            toggle("general.confirmRemove", true),
            toggle("sources.hideAdult", true, actual: host.sourceManager.hidesAdultSources),
            toggle(Haptics.enabledKey, true),
            toggle(Haptics.scrollEnabledKey, false),
            number(Haptics.strengthKey, 1.0, strength),
            text(AppColorScheme.key, AppColorScheme.dark.rawValue, AppColorScheme.allCases.map { Choice($0.rawValue, $0.title) }),
            toggle("chrome.neutral", ChromeAppearance.defaultNoLiquidGlass, storage: ChromeAppearance.noLiquidGlassKey),
            toggle("chrome.forms", ChromeAppearance.defaultSystemForms, storage: ChromeAppearance.systemFormsKey),
            toggle("appearance.motion", false, storage: RevealMotion.enabledKey),
            text("appearance.icons", IconPack.swiftIcons.rawValue, IconPack.allCases.map { Choice($0.rawValue, $0.displayName) }, storage: IconPack.storageKey),
            toggle("appearance.tint", false, storage: AppearanceTint.enabledKey),
            number("appearance.tintStrength", AppearanceTint.defaultStrength, tintStrength, storage: AppearanceTint.strengthKey),
            toggle("appearance.minimal", false, storage: MinimalMode.enabledKey),
            toggle("downloads.wifiOnly", true),
            number("downloads.aheadCount", 0, [Choice("0", "Off")] + [1, 2, 3, 5, 10].map { Choice(String($0), "\($0) chapters") }),
            number("downloads.deleteAfterRead", 0, [Choice("0", "Never"), Choice("1", "Chapter just read")] + (2...5).map { Choice(String($0), "\($0) chapters behind") }),
            toggle("downloads.deleteOnMarkRead", false),
            toggle("downloads.keepBookmarked", true),
            toggle("general.autoUpdateOnLaunch", false),
            toggle("updates.backgroundEnabled", false),
            number("updates.intervalHours", 6, (1...72).map { Choice(String($0), "\($0) hours") }),
            toggle("general.updateOnWifiOnly", true),
            toggle("updates.skipUnread", false),
            toggle("updates.skipCompleted", false),
            toggle("updates.autoDownloadNew", false),
            toggle("updates.notify", false),
            toggle("tracking.autoUpdate", false, actual: host.trackingManager.autoUpdate),
            toggle("tts.enabled", true),
            text("tts.provider", "kaggle", [Choice("kaggle", "Kaggle"), Choice("colab", "Google Colab")]),
            toggle("backup.encrypted", true),
            toggle("backup.includeLocalBooks", false),
        ]
    }

    func refresh() {
        guard !refreshing, host.activeRoute == nil || host.activeRoute?.kind.hasPrefix("more") == true else { return }
        refreshing = true
        defer { refreshing = false }
        do {
            let entries = try context.fetch(FetchDescriptor<Entry>(predicate: #Predicate { $0.inLibrary }))
                .sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
            let categories = try context.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.order)]))
            let queue = try context.fetch(FetchDescriptor<DownloadItem>(sortBy: [SortDescriptor(\.order)]))
            let saved = ChapterOrder.newestFirst(try context.fetch(FetchDescriptor<Chapter>(predicate: #Predicate { $0.bookmark && !$0.hidden })))
            let highlights = try context.fetch(FetchDescriptor<Highlight>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))
            var profiles = try context.fetch(FetchDescriptor<UserProfile>())
            if profiles.isEmpty {
                let profile = UserProfile(name: "Reader")
                context.insert(profile); try context.save()
                profiles = [profile]
            }
            categoryByID = Dictionary(uniqueKeysWithValues: categories.map { (identifier($0.persistentModelID), $0) })
            entryByID = Dictionary(uniqueKeysWithValues: entries.map { (identifier($0.persistentModelID), $0) })
            chapterByID = Dictionary(uniqueKeysWithValues: saved.map { (identifier($0.persistentModelID), $0) })
            itemByID = Dictionary(uniqueKeysWithValues: queue.map { (identifier($0.persistentModelID), $0) })
            highlightByID = Dictionary(uniqueKeysWithValues: highlights.map { (identifier($0.persistentModelID), $0) })
            let books = entries.map { entry in
                BookData(id: identifier(entry.persistentModelID), title: entry.displayTitle,
                         source: host.sourceManager.source(forKey: entry.sourceKey)?.name ?? SourceKey.identifier(from: entry.sourceKey),
                         strategy: entry.isLocal ? "" : String(entry.updateStrategy.rawValue))
            }
            let categoryData = categories.map {
                CategoryData(id: identifier($0.persistentModelID), name: $0.name, excluded: CategoryFlags.isExcluded($0.flags),
                             members: $0.entries.filter(\.inLibrary).map { identifier($0.persistentModelID) })
            }
            let queueData = queue.compactMap { item -> ChapterData? in
                guard let chapter = item.chapter, let entry = chapter.entry else { return nil }
                return ChapterData(id: identifier(item.persistentModelID), book: identifier(entry.persistentModelID),
                                   title: entry.displayTitle, name: chapter.name,
                                   detail: item.error ?? (item.state == .downloading ? "\(Int(downloads.progress(of: item) * 100))%" : (chapter.scanlator ?? "")),
                                   state: item.state == .completed && chapter.hidden ? "Hidden" : item.state.rawValue.capitalized)
            }
            let offline = queueData.filter { itemByID[$0.id]?.state == .completed }
            if host.activeRoute?.kind == "more-downloads", !downloads.isRunning, storageCount != offline.count {
                storageCount = offline.count
                Task {
                    storageBytes = await Task.detached(priority: .utility) { ChapterDownloadManager.storageBytes() }.value
                    refresh()
                }
            }
            let bookmarked = saved.compactMap { chapter -> ChapterData? in
                guard let entry = chapter.entry else { return nil }
                return ChapterData(id: identifier(chapter.persistentModelID), book: identifier(entry.persistentModelID),
                                   title: entry.displayTitle, name: chapter.name, detail: chapter.scanlator ?? "", state: "")
            }
            let highlightsData = highlights.map {
                ChapterData(id: identifier($0.persistentModelID), book: 0, title: $0.displayBookTitle,
                            name: $0.chapterName, detail: $0.text, state: "")
            }
            let tracking = host.trackingManager
            let connections = [Connection(id: 1, name: tracking.userName.map { "AniList · \($0)" } ?? "AniList", connected: tracking.isLoggedIn)]
                + CommentSite.allCases.enumerated().map { index, site in
                    Connection(id: UInt64(index + 2), name: site.displayName, connected: NovelFireCommentsService.shared.hasSession(for: site))
                }
            let total = try context.fetchCount(FetchDescriptor<Chapter>(predicate: #Predicate { !$0.hidden && $0.read }))
            var metrics: [Metric] = []
            if host.activeRoute?.kind == "more-statistics" {
                let unread = try context.fetchCount(FetchDescriptor<Chapter>(predicate: #Predicate { !$0.hidden && !$0.read }))
                let all = max(1, total + unread)
                let histories = try context.fetch(FetchDescriptor<History>(sortBy: [SortDescriptor(\.lastRead, order: .reverse)]))
                metrics += [
                    Metric(section: "Overview", title: "Library", value: entries.count, maximum: 0, display: String(entries.count)),
                    Metric(section: "Overview", title: "Chapters read", value: total, maximum: 0, display: String(total)),
                    Metric(section: "Overview", title: "Downloaded", value: offline.count, maximum: 0, display: String(offline.count)),
                    Metric(section: "Overview", title: "Last read", value: 0, maximum: 0, display: histories.first?.lastRead.timeAgo ?? "Never"),
                    Metric(section: "Reading progress", title: "Read", value: total, maximum: all, display: "\(total)"),
                    Metric(section: "Reading progress", title: "Unread", value: unread, maximum: all, display: "\(unread)")
                ]
                let calendar = Calendar.current
                let today = calendar.startOfDay(for: .now)
                let dayCounts = Dictionary(grouping: histories, by: { calendar.startOfDay(for: $0.lastRead) }).mapValues(\.count)
                let week = (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
                let maximum = max(1, week.map { dayCounts[$0, default: 0] }.max() ?? 0)
                for day in week {
                    let count = dayCounts[day, default: 0]
                    metrics.append(Metric(section: "Weekly reading activity", title: day.formatted(.dateTime.weekday(.abbreviated)), value: count, maximum: maximum, display: String(count)))
                }
                let categoryCounts = categoryData.sorted { $0.members.count > $1.members.count }.prefix(5)
                let maxCategory = max(1, categoryCounts.first?.members.count ?? 1)
                for category in categoryCounts {
                    metrics.append(Metric(section: "Category breakdown", title: category.name, value: category.members.count, maximum: maxCategory, display: String(category.members.count)))
                }
                let hours = Dictionary(grouping: histories) { calendar.component(.hour, from: $0.lastRead) }.mapValues(\.count)
                let maxHour = max(1, hours.values.max() ?? 0)
                for hour in 0..<24 {
                    let count = hours[hour, default: 0]
                    metrics.append(Metric(section: "Best reading hours", title: String(format: "%02d:00", hour), value: count, maximum: maxHour, display: String(count)))
                }
                let sourceCounts = Dictionary(grouping: books, by: \.source).mapValues(\.count)
                    .sorted { $0.value > $1.value }.prefix(5)
                let maxSource = max(1, sourceCounts.first?.value ?? 1)
                for source in sourceCounts {
                    metrics.append(Metric(section: "Books by source", title: source.key, value: source.value, maximum: maxSource, display: String(source.value)))
                }
            }
            let sync = host.syncManager
            let account = sync.currentUser.map { $0.displayUsername ?? $0.username ?? "Signed in" } ?? ""
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
            let narration = TTSOfflineLibrary.shared
            let voices = narration.voices.map { voice in
                VoiceData(id: voice.id, name: voice.name, description: voice.description,
                          status: voice.preview?.error ?? voice.status ?? "",
                          custom: voice.isCustom,
                          preview: narration.records.contains { $0.isPreview && $0.isAvailable && $0.rendition.voiceId == voice.id },
                          failed: voice.preview?.status == "failed",
                          selected: voice.id == narration.migratedDefaultVoice)
            }
            let audio = narration.records.filter { !$0.isPreview }.map { record in
                AudioData(id: record.id, title: record.rendition.bookTitle,
                          detail: "\(record.rendition.title) · \(record.isAvailable ? "Available offline" : record.state)")
            }
            let snapshot = Snapshot(name: profiles.first?.name ?? "Reader", account: account,
                                    accountStatus: sync.lastError ?? sync.lastMessage ?? (account.isEmpty ? "Not signed in" : "Cloud restore only"),
                                    busy: sync.isWorking, preferences: preferenceValues(), categories: categoryData,
                                    books: books, queue: queueData.filter { itemByID[$0.id]?.state != .completed }, downloads: offline,
                                    bookmarks: bookmarked, highlights: highlightsData, connections: connections,
                                    voices: voices, audio: audio, ttsStatus: narration.errorMessage ?? narration.engineState?.message ?? "",
                                    storage: storageBytes?.formatted(.byteCount(style: .file)) ?? "",
                                    stats: "\(entries.count) library titles · \(total) read chapters · \(offline.count) offline chapters",
                                    metrics: metrics, version: "LNReader \(version) (\(build)) · \(Bundle.main.bundleIdentifier ?? "")", error: failure)
            host.send("more", snapshot)
        } catch {
            failure = error.localizedDescription
        }
    }

    private func backupID(_ progress: BackupProgress) -> String {
        String(progress.startedAt.timeIntervalSinceReferenceDate)
    }

    private func publishBackupActivity() {
        let payload: BackupActivity
        if let progress = BackupManager.shared.progress {
            payload = BackupActivity(id: backupID(progress), headline: progress.headline,
                                     subtitle: progress.subtitle, fraction: progress.fraction,
                                     finished: progress.isFinished, cancelling: progress.isCancelling,
                                     failed: progress.error != nil, cancelled: progress.wasCancelled,
                                     inFlight: progress.inFlight, missing: progress.unmatchedSources
                                        .sorted { $0.key < $1.key }.map {
                                            BackupIssue(name: $0.key, count: $0.value)
                                        })
        } else { payload = BackupActivity() }
        guard lastBackupActivity != payload else { return }
        lastBackupActivity = payload
        host.send("more.activity", payload)
    }

    func refreshActivity() {
        publishBackupActivity()
        guard host.activeRoute?.kind.hasPrefix("more") == true else { return }
        let progress = downloads.liveProgress
        let syncWorking = host.syncManager.isWorking
        var changed = progress != lastProgress || syncWorking != lastSyncWorking
        lastProgress = progress
        lastSyncWorking = syncWorking
        if host.activeRoute?.kind == "more-tts" || host.activeRoute?.kind == "more-audio" {
            let narration = TTSOfflineLibrary.shared
            let audioState = narration.records.map { "\($0.id):\($0.state):\($0.bytesReceived)" }.joined(separator: "|")
                + narration.voices.map { "\($0.id):\($0.preview?.status ?? "")" }.joined(separator: "|")
                + (narration.errorMessage ?? "") + (TTSVoicePreviewPlayer.shared.voiceId ?? "")
            if audioState != lastAudioState { changed = true; lastAudioState = audioState }
        }
        if changed { refresh() }
    }

    private func setPreference(_ key: String, value: String) {
        guard let pref = preferenceValues().first(where: { $0.key == key }) else { return }
        if pref.choices.isEmpty {
            guard value == "true" || value == "false" else { return }
            let flag = value == "true"
            switch key {
            case "sources.hideAdult": host.sourceManager.hidesAdultSources = flag
            case "tracking.autoUpdate": host.trackingManager.autoUpdate = flag
            default:
                let aliases = [
                    "chrome.neutral": ChromeAppearance.noLiquidGlassKey, "chrome.forms": ChromeAppearance.systemFormsKey,
                    "appearance.motion": RevealMotion.enabledKey, "appearance.tint": AppearanceTint.enabledKey,
                    "appearance.minimal": MinimalMode.enabledKey,
                ]
                defaults.set(flag, forKey: aliases[key] ?? key)
            }
            switch key {
            case Haptics.enabledKey where flag: Haptics.shared.chapterBreak()
            case "downloads.wifiOnly": downloads.networkPolicyChanged()
            case "updates.backgroundEnabled": LibraryMaintenance.schedule()
            case "updates.notify" where flag:
                Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) }
            default: break
            }
        } else {
            guard pref.choices.contains(where: { $0.value == value }) else { return }
            switch key {
            case Haptics.strengthKey, "appearance.tintStrength", "updates.intervalHours":
                guard let number = Double(value) else { return }
                defaults.set(number, forKey: key == "appearance.tintStrength" ? AppearanceTint.strengthKey : key)
                if key == Haptics.strengthKey { Haptics.shared.scroll(ScrollFeel.detent(speed: 800)) }
                if key == "updates.intervalHours" { LibraryMaintenance.schedule() }
            case "downloads.aheadCount", "downloads.deleteAfterRead":
                guard let number = Int(value) else { return }
                defaults.set(number, forKey: key)
            case "appearance.icons": defaults.set(value, forKey: IconPack.storageKey)
            case "tts.provider":
                defaults.set(value, forKey: key)
                Task { await TTSOfflineLibrary.shared.refresh() }
            default: defaults.set(value, forKey: key)
            }
        }
    }

    private func saveCategory(id: UInt64, name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !categoryByID.contains(where: { $0.key != id && $0.value.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) else {
            failure = "Give your category a unique name."
            return
        }
        if id == 0 {
            let cat = Category(name: name, order: (categoryByID.values.map(\.order).max() ?? -1) + 1)
            context.insert(cat)
        } else if let cat = categoryByID[id] {
            let old = cat.name
            cat.name = name
            do { try context.save() } catch { cat.name = old; throw error }
            if old != name { migrateCategorySettings(from: old, to: name) }
            return
        }
        try context.save()
        host.navigate(kind: "shell.back")
    }

    private func migrateCategorySettings(from old: String, to new: String?) {
        var sorts = LibrarySortStore(json: defaults.string(forKey: "library.sorts") ?? "{}")
        var displays = LibraryDisplayStore(json: defaults.string(forKey: "library.displays") ?? "{}")
        var filters = LibraryFilterStore(json: defaults.string(forKey: "library.filters") ?? "{}")
        if let new {
            sorts.rename(from: old, to: new)
            displays.rename(from: old, to: new)
            filters.rename(from: old, to: new)
        } else {
            sorts.remove(old); displays.remove(old); filters.remove(old)
        }
        defaults.set(sorts.json, forKey: "library.sorts")
        defaults.set(displays.json, forKey: "library.displays")
        defaults.set(filters.json, forKey: "library.filters")
    }

    private func moveCategory(id: UInt64, direction: Int) throws {
        guard let category = categoryByID[id] else { return }
        var ordered = categoryByID.values.sorted { $0.order < $1.order }
        guard let index = ordered.firstIndex(where: { $0 === category }), ordered.indices.contains(index + direction) else { return }
        ordered.swapAt(index, index + direction)
        for (index, item) in ordered.enumerated() { item.order = index }
        try context.save()
    }

    private func connection(_ id: UInt64) {
        let tracking = host.trackingManager
        if id == 1 {
            if tracking.isLoggedIn { tracking.logout() }
            else {
                Task {
                    do { try await tracking.login() }
                    catch AniListError.cancelled {}
                    catch { failure = error.localizedDescription }
                    host.refresh()
                }
            }
            return
        }
        guard id >= 2 && id - 2 < UInt64(CommentSite.allCases.count) else { return }
        let site = CommentSite.allCases[Int(id - 2)]
        if NovelFireCommentsService.shared.hasSession(for: site) { NovelFireCommentsService.shared.disconnect(from: site) }
        else { host.login(site: site) { [weak self] in self?.host.refresh() } }
    }

    private func native(_ value: String) {
        switch value {
        case "profile":
            if let profile = try? context.fetch(FetchDescriptor<UserProfile>()).first {
                host.presentApple(ProfileEditSheet(profile: profile))
            }
        case "signin", "onboarding-signin":
            host.presentApple(BloodSignInSheet {
                if value == "onboarding-signin" {
                    self.defaults.set(true, forKey: OnboardingStorage.completionKey)
                    if self.host.activeRoute?.kind == "more-onboarding" { self.host.navigate(kind: "shell.back") }
                    self.host.navigate(kind: "library")
                }
                self.host.refresh()
            })
        // Apple color controls, authenticated voice creation/playback and file
        // import/export/secure key entry remain platform presentations.
        case "reader": host.presentApple(AppNavigationStack { ReaderSettingsView() })
        case "voice-create":
            host.presentApple(CustomVoiceCreationView { voice in
                self.defaults.set(voice.id, forKey: "tts.voice")
                self.host.refresh()
            })
        case "voice-passage": host.presentApple(AppNavigationStack { VoiceReferencePassageView() })
        case "recovery-key":
            do {
                let key = try LibraryBackup.key()
                let dialog = UIAlertController(title: "Recovery key", message: key, preferredStyle: .alert)
                dialog.addAction(UIAlertAction(title: "Copy", style: .default) { _ in UIPasteboard.general.string = key })
                dialog.addAction(UIAlertAction(title: "Done", style: .cancel))
                host.presentNative(dialog)
            } catch { failure = error.localizedDescription }
        case "backup-export", "mihon-export":
            host.presentApple(BloodBackupExportSheet(container: context.container, mihon: value == "mihon-export"))
        case "backup-import", "mihon-import":
            host.presentApple(BloodBackupImportSheet(container: context.container, mihon: value == "mihon-import"))
        default: break
        }
    }

    private func website(_ value: String) {
        let urls = [
            "ios": "https://github.com/readah/lnreader-ios", "issues": "https://github.com/readah/lnreader-ios/issues",
            "android": "https://github.com/LNReader/lnreader", "plugins": "https://github.com/LNReader/lnreader-plugins",
            "mihon": "https://github.com/mihonapp/mihon", "extensions": "https://github.com/keiyoushi/extensions-source",
        ]
        if let link = urls[value], let url = URL(string: link) { host.openWebsite(url, title: "About") }
    }

    func handle(_ command: BloodCommand) {
        failure = ""
        let id = command.id
        let value = command.value
        do {
            switch command.action {
            case "more.backup-stop", "more.backup-dismiss":
                let manager = BackupManager.shared
                guard let progress = manager.progress, backupID(progress) == value else { return }
                if command.action == "more.backup-stop", manager.isRunning, !progress.isCancelling { manager.cancel() }
                else if command.action == "more.backup-dismiss", progress.isFinished { manager.dismiss() }
                publishBackupActivity()
                return
            case "more.set":
                let parts = value.split(separator: "\u{1f}", maxSplits: 1, omittingEmptySubsequences: false)
                guard parts.count == 2 else { return }
                setPreference(String(parts[0]), value: String(parts[1]))
            case "more.category-save": try saveCategory(id: id, name: value)
            case "more.category-move":
                if value == "1" || value == "-1" { try moveCategory(id: id, direction: value == "1" ? 1 : -1) }
            case "more.category-exclude":
                if let category = categoryByID[id] {
                    category.flags = CategoryFlags.setting(category.flags, excluded: !CategoryFlags.isExcluded(category.flags))
                    try context.save()
                }
            case "more.category-member":
                if let categoryID = UInt64(value), let cat = categoryByID[categoryID], let entry = entryByID[id], entry.inLibrary {
                    if cat.entries.contains(where: { $0.persistentModelID == entry.persistentModelID }) {
                        cat.entries.removeAll { $0.persistentModelID == entry.persistentModelID }
                    } else { cat.entries.append(entry) }
                    try context.save()
                }
            case "more.category-delete":
                if let cat = categoryByID[id] {
                    let name = cat.name
                    let remain = categoryByID.values.filter { $0 !== cat }.sorted { $0.order < $1.order }
                    context.delete(cat)
                    for (index, item) in remain.enumerated() { item.order = index }
                    try context.save()
                    migrateCategorySettings(from: name, to: nil)
                    host.navigate(kind: "shell.back")
                }
            case "more.update-strategy":
                if let entry = entryByID[id], let number = Int(value), let strategy = UpdateStrategy(rawValue: number), !entry.isLocal {
                    entry.updateStrategy = strategy; try context.save()
                }
            case "more.queue-pause": downloads.pauseAll()
            case "more.queue-resume": downloads.resumeAll(); LibraryMaintenance.scheduleDownloads()
            case "more.queue-retry": downloads.retryFailed()
            case "more.queue-cancel": downloads.cancelAll()
            case "more.downloads-clear": downloads.clearAll()
            case "more.queue-toggle":
                if let item = itemByID[id], item.state != .completed {
                    if item.state == .downloading || item.state == .queued { downloads.pause(item) }
                    else { downloads.retry(item) }
                }
            case "more.queue-next":
                if let item = itemByID[id], item.state != .completed { downloads.moveToTop(item) }
            case "more.queue-down":
                let pending = itemByID.values.filter { $0.state != .completed }.sorted { $0.order < $1.order }
                if let index = pending.firstIndex(where: { $0.persistentModelID == itemByID[id]?.persistentModelID }),
                   index + 1 < pending.count {
                    downloads.move(pending, from: IndexSet(integer: index), to: index + 2)
                }
            case "more.download-remove":
                if let item = itemByID[id] { downloads.remove(item) }
            case "more.download-title-details":
                if let entry = itemByID.values.compactMap({ $0.chapter?.entry }).first(where: { identifier($0.persistentModelID) == id }) {
                    host.navigate(kind: "entry", id: host.bookID(sourceKey: entry.sourceKey, path: entry.url, title: entry.displayTitle, kind: entry.kind))
                }
            case "more.download-title-remove":
                let selected = Set(value.split(separator: ",").compactMap { UInt64($0) })
                let items = selected.compactMap { itemByID[$0] }.filter { item in
                    guard item.state == .completed, let entry = item.chapter?.entry else { return false }
                    return identifier(entry.persistentModelID) == id
                }
                downloads.removeBatch(items)
            case "more.open-chapter":
                let chapter: Chapter? = chapterByID[id] ?? itemByID[id].flatMap { $0.state == .completed ? $0.chapter : nil }
                if let chapter, !chapter.hidden { host.openSavedChapter(chapter) }
            case "more.open-highlight":
                if let highlight = highlightByID[id] { host.openHighlight(highlight) }
            case "more.bookmark-remove":
                if let chapter = chapterByID[id] { chapter.bookmark = false; try context.save() }
            case "more.highlight-remove":
                if let highlight = highlightByID[id] { context.delete(highlight); try context.save() }
            case "more.connection": connection(id)
            case "more.cloud-restore":
                if !host.syncManager.isWorking && host.syncManager.currentUser != nil {
                    Task { await host.syncManager.restore(into: context); host.refresh() }
                }
            case "more.signout":
                if !host.syncManager.isWorking { Task { await host.syncManager.signOut(); host.refresh() } }
            case "more.cleanup":
                let container = context.container
                Task {
                    let result = await LibraryMaintenance.cleanUpOrphans(container: container)
                    LibraryChapterCounts.shared.invalidate()
                    failure = "Removed \(result.entries) books and \(result.chapters) chapters; \(result.skipped) active downloads kept."
                    host.refresh()
                }
            case "more.reader-reset":
                for key in ["reader.fontSize", "reader.lineHeight", "reader.fontFamily", "reader.padding", "reader.justifyText", "reader.keepScreenOn", "reader.backgroundColor", "reader.textColor"] {
                    defaults.removeObject(forKey: key)
                }
                MangaReaderPreferences.resetDefaults(defaults)
            case "more.onboarding-restart": defaults.set(false, forKey: OnboardingStorage.completionKey); host.navigate(kind: "more-onboarding")
            case "more.onboarding.complete": defaults.set(true, forKey: OnboardingStorage.completionKey)
            case "more.voice-select":
                if TTSOfflineLibrary.shared.voices.contains(where: { $0.id == value }) {
                    defaults.set(value, forKey: "tts.voice")
                }
            case "more.voice-preview":
                if let record = TTSOfflineLibrary.shared.records.first(where: { $0.isPreview && $0.isAvailable && $0.rendition.voiceId == value }) {
                    TTSVoicePreviewPlayer.shared.play(record)
                }
            case "more.voice-retry":
                if let voice = TTSOfflineLibrary.shared.voices.first(where: { $0.id == value }), let preview = voice.preview, preview.status == "failed" {
                    Task {
                        do { try await TTSAPIClient().action("retry", renditionId: preview.id); await TTSOfflineLibrary.shared.refreshVoices() }
                        catch { self.failure = error.localizedDescription }
                        host.refresh()
                    }
                }
            case "more.voice-delete":
                if let voice = TTSOfflineLibrary.shared.voices.first(where: { $0.id == value && $0.isCustom }) {
                    Task {
                        do { try await TTSOfflineLibrary.shared.deleteCustomVoice(voice) }
                        catch { self.failure = error.localizedDescription }
                        host.refresh()
                    }
                }
            case "more.audio-delete":
                if TTSOfflineLibrary.shared.records.contains(where: { $0.id == value && !$0.isPreview }) {
                    Task { await TTSOfflineLibrary.shared.delete(value); host.refresh() }
                }
            case "more.tts-refresh":
                Task { await TTSOfflineLibrary.shared.refreshVoices(force: true); await TTSOfflineLibrary.shared.refresh(); host.refresh() }
            case "more.route", "more.reselect":
                refresh()
                if value == "more-tts" {
                    Task { await TTSOfflineLibrary.shared.refreshVoices(); await TTSOfflineLibrary.shared.refresh(); host.refresh() }
                }
            case "more.native": native(value)
            case "more.website": website(value)
            default: return
            }
        } catch {
            context.rollback()
            failure = error.localizedDescription
        }
        host.refresh()
    }
}

/// Optional native authentication presenter. Blood owns the introduction,
/// icon selection, and completion state. The credential workflow stays on
/// Apple's TextField/SecureField and Password AutoFill, with no legacy intro.
private struct BloodSignInSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(SyncManager.self) private var syncManager
    @State private var setup = OnboardingSetup()
    let complete: () -> Void

    var body: some View {
        AppNavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    OnboardingSetupContent(setup: setup, onSubmit: advance)
                    Button(action: advance) {
                        HStack {
                            Text(setup.step == .signedIn ? "Done" : "Continue")
                            Spacer(minLength: 12)
                            if setup.isSubmitting || syncManager.isWorking { ProgressView() }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 16)
                    }
                    .primaryActionStyle()
                    .disabled(setup.isSubmitting || syncManager.isWorking)
                }
                .padding(24)
            }
            .appNavigationTitle("Cloud account")
            .navigationBarTitleDisplayMode(.inline)
            .appToolbar {
                AppToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(setup.isSubmitting)
                }
                AppToolbarItem(placement: .topBarLeading) {
                    if setup.step != .identifier && setup.step != .signedIn {
                        Button("Back") {
                            if setup.step == .username {
                                setup.beginSignIn(reduceMotion: reduceMotion)
                            } else {
                                _ = setup.back(reduceMotion: reduceMotion)
                            }
                        }
                        .disabled(setup.isSubmitting)
                    }
                }
            }
        }
        .interactiveDismissDisabled(setup.isSubmitting)
    }

    private func advance() {
        guard setup.canContinue, !syncManager.isWorking else { return }
        Task {
            await setup.advance(sync: syncManager, reduceMotion: reduceMotion, onComplete: {
                dismiss()
                complete()
            })
        }
    }
}

/// Native FileDocument/UIDocumentPicker bridge. The ordinary backup options and
/// operation selection are owned by Blood; key material never crosses its ABI.
private struct BloodBackupExportSheet: View {
    let container: ModelContainer
    let mihon: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var manager = BackupManager.shared
    @State private var document: LibraryBackupDocument?
    @State private var tachibk: TachibkBackupDocument?
    @State private var exporting = false
    @State private var failure: String?
    @State private var started = false
    @State private var operationStartedAt: Date?
    private var ownProgress: BackupProgress? {
        guard let progress = manager.progress, progress.startedAt == operationStartedAt else { return nil }
        return progress
    }
    private var ownsRunningJob: Bool { ownProgress?.isFinished == false }
    var body: some View {
        VStack(spacing: 16) {
            if let failure { Text(failure).font(.body) }
            else if let progress = ownProgress {
                Text(progress.headline).font(Typography.headline)
                Text(progress.subtitle).font(Typography.body)
                if !progress.isFinished {
                    ProgressView(value: progress.fraction)
                    Button(progress.isCancelling ? "Stopping…" : "Cancel export", role: .destructive) { manager.cancel() }
                        .disabled(progress.isCancelling)
                } else if !progress.wasCancelled && progress.error == nil, document != nil || tachibk != nil {
                    Button("Save backup file") { exporting = true }
                }
            } else { ProgressView("Preparing backup…") }
            Button("Close") { dismiss() }.disabled(ownsRunningJob)
        }
        .padding(24)
        .interactiveDismissDisabled(ownsRunningJob)
        .task {
            guard !started else { return }
            started = true
            if manager.isRunning { failure = "A backup is already running."; return }
            if mihon {
                manager.exportTachibk(container: container) { doc in tachibk = doc; exporting = true }
                operationStartedAt = manager.progress?.startedAt
            } else {
                let encrypted = UserDefaults.standard.object(forKey: "backup.encrypted") as? Bool ?? true
                do {
                    let key = encrypted ? try LibraryBackup.key() : ""
                    manager.export(container: container,
                                   includeLocalBooks: UserDefaults.standard.bool(forKey: "backup.includeLocalBooks"),
                                   encrypted: encrypted, recoveryKey: key) { doc in
                        document = doc; exporting = true
                    }
                    operationStartedAt = manager.progress?.startedAt
                } catch { failure = error.localizedDescription }
            }
        }
        .modifier(BloodBackupFileExporter(mihon: mihon, exporting: $exporting, document: document,
                                          tachibk: tachibk, completed: { result in
            if case .failure(let error) = result { failure = error.localizedDescription }
            else { dismiss() }
        }))
    }
}

private struct BloodBackupFileExporter: ViewModifier {
    let mihon: Bool
    @Binding var exporting: Bool
    let document: LibraryBackupDocument?
    let tachibk: TachibkBackupDocument?
    let completed: (Result<URL, Error>) -> Void
    func body(content: Content) -> some View {
        if mihon {
            content.fileExporter(isPresented: $exporting, document: tachibk, contentType: .tachibkBackup,
                                 defaultFilename: "mihon_\(Date().formatted(.iso8601.year().month().day())).tachibk", onCompletion: completed)
        } else {
            content.fileExporter(isPresented: $exporting, document: document, contentType: .lnreaderBackup,
                                 defaultFilename: "lnreader_\(Date().formatted(.iso8601.year().month().day())).lnbk", onCompletion: completed)
        }
    }
}

private struct BloodBackupImportSheet: View {
    let container: ModelContainer
    let mihon: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var picking = false
    @State private var picked: URL?
    @State private var busy = false
    @State private var failure: String?
    @State private var snapshot: LibraryBackup.Snapshot?
    @State private var tachibk: MihonBackup.Backup?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !mihon {
                SecureField("Recovery key (if required)", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                Text("Leave blank for this device’s key or an unencrypted backup.").font(.caption)
            }
            if let failure { Text(failure).foregroundStyle(.red) }
            if busy { ProgressView("Reading backup…") }
            Button("Choose backup file") { picking = true }.disabled(busy)
            Button("Cancel", role: .cancel) { dismiss() }.disabled(busy)
        }
        .padding(24)
        .interactiveDismissDisabled(busy)
        .sheet(isPresented: $picking, onDismiss: {
            if let picked { Task { await read(picked) } }
        }) {
            CopyDocumentPicker(types: mihon ? [.tachibkBackup, .data] : [.lnreaderBackup, .data]) { urls in
                picked = urls?.first; picking = false
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: Binding(get: { snapshot != nil }, set: { if !$0 { snapshot = nil } })) {
            if let snapshot {
                LNReaderBackupPreviewSheet(snapshot: snapshot) {
                    BackupManager.shared.restoreLN(snapshot, container: container)
                    dismiss()
                }
            }
        }
        .sheet(isPresented: Binding(get: { tachibk != nil }, set: { if !$0 { tachibk = nil } })) {
            if let tachibk {
                MihonBackupPreviewSheet(backup: tachibk) {
                    BackupManager.shared.restoreMihon(tachibk, container: container)
                    dismiss()
                }
            }
        }
    }
    private func read(_ url: URL) async {
        guard !busy, !BackupManager.shared.isRunning else { return }
        busy = true
        defer { busy = false; picked = nil }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            if mihon {
                tachibk = try await Task.detached(priority: .userInitiated) {
                    guard try (url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 256 * 1024 * 1024 else {
                        throw CocoaError(.fileReadTooLarge)
                    }
                    return try MihonBackup.decode(Data(contentsOf: url))
                }.value
            } else {
                // Unencrypted backups do not require a key, but a blank field
                // retains the original reader's use of the device recovery key.
                let recovery = key.isEmpty ? try LibraryBackup.key() : key
                snapshot = try await Task.detached(priority: .userInitiated) {
                    guard try (url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= LibraryBackup.limit + 64 else {
                        throw CocoaError(.fileReadTooLarge)
                    }
                    return try LibraryBackup.open(Data(contentsOf: url), recoveryKey: recovery)
                }.value
            }
        } catch { failure = error.localizedDescription }
    }
}
