// BrowseView.swift
// Sources, split by kind: light novels and manga are separate catalogues.
//
// Every source is built into the app, so each catalogue is just the registry filtered by kind.
// A shared ultra-thin material selector switches between them in place.

import SwiftData
import SwiftUI

/// Which catalogue the browse screen is showing.
enum BrowseKind: String, CaseIterable, Identifiable {
    case novels
    case manga

    var id: String { rawValue }

    var title: String {
        switch self {
        case .novels: "Light Novels"
        case .manga: "Manga"
        }
    }

    var contentKind: ContentKind {
        switch self {
        case .novels: .novel
        case .manga: .manga
        }
    }
}

struct BrowseView: View {
    @Environment(SourceManager.self) private var sourceManager

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("browse.kind") private var kindRaw = BrowseKind.novels.rawValue
    @State private var searchText = ""
    @Environment(\.noLiquidGlass) private var classic
    private var pageSearch: AppPageSearch { AppPageSearch(text: $searchText, prompt: searchPrompt) }
    @State private var swipeInteraction = LibrarySwipeInteraction()
    @GestureState private var isKindDragging = false
    @State private var showDisplay = false
    /// Same keys as the Library's default display, so the two always agree.
    @AppStorage("general.defaultDisplayMode") private var displayMode = DisplayMode.comfortable
    /// The source whose entries are being migrated, if any.
    @State private var migratingSource: MigratingSource?
    /// The source whose catalogue is open.
    @State private var openSource: SourceTarget?
    #if LNREADER_BLOOD
    @State private var sourceHandles = BloodCatalogHandles()
    #endif
    /// The bottom of the pinned kind slider, in global coordinates. Rows blur
    /// progressively as they scroll up under it, the way the Minimal library's
    /// rows blur under their title.
    @State private var headerBottom: CGFloat = 0

    /// Library entries, only to count them per source: a source row says how many
    /// of its books are in the library, and offers to migrate them.
    @Query(filter: #Predicate<Entry> { $0.inLibrary }) private var libraryEntries: [Entry]

    private var kind: BrowseKind {
        BrowseKind(rawValue: kindRaw) ?? .novels
    }

    /// How many library entries came from each source.
    private var libraryCounts: [String: Int] {
        if isReaderPresented, let held = heldCounts.value { return held }
        let counts = Dictionary(grouping: libraryEntries, by: \.sourceKey).mapValues(\.count)
        heldCounts.value = counts
        return counts
    }
    @Environment(\.isReaderPresented) private var isReaderPresented
    /// Held while the reader is open: this view stays mounted under it, and
    /// reading `libraryEntries` after each save re-fetches the whole library.
    @State private var heldCounts = HeldCounts()

    var body: some View {
        AppNavigationStack {
            content
                .appNavigationTitle("Browse")
                .navigationBarTitleDisplayMode(.large)
                .appPageSearch(pageSearch)
                .appToolbar { toolbarContent }
                .appSheet(isPresented: $showDisplay) {
                    AppNavigationStack {
                        DisplayOptionsList(displayMode: $displayMode)
                        .appNavigationTitle("Display")
                        .navigationBarTitleDisplayMode(.inline)
                        .appToolbar {
                            AppToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showDisplay = false }.bold()
                            }
                        }
                    }
                    .appPresentationDetents([.medium, .large])
                }
                // Holding a source with entries offers to move all of them, which
                // is the only bulk migration there is: the source is the unit.
                .appSheet(item: $migratingSource) { source in
                    MigrateSourceSheet(sourceKey: source.key) { migratingSource = nil }
                }
        }
    }

    // MARK: - Toolbar

    @AppToolbarBuilder
    private var toolbarContent: some AppToolbarContent {
        AppToolbarItem(placement: .topBarTrailing) {
            Button { showDisplay = true } label: {
                AppIcon(systemName: "rectangle.grid.2x2", size: 17, relativeTo: .body)
            }
            .accessibilityLabel("Display")
        }
        #if LNREADER_BLOOD
        AppToolbarItem(placement: .topBarTrailing) {
            AppNavigationLink { BloodCatalogSearchView(kind: kind) } label: {
                AppIcon(systemName: "text.magnifyingglass", size: 17, relativeTo: .body)
            }
            .accessibilityLabel("Search all \(kind == .novels ? "novel" : "manga") sources")
        }
        #else
        if kind == .novels {
            AppToolbarItem(placement: .topBarTrailing) {
                AppNavigationLink {
                    GlobalSearchView()
                } label: {
                    AppIcon(systemName: "text.magnifyingglass", size: 17, relativeTo: .body)
                }
                .accessibilityLabel("Search all sources")
            }
        }
        #endif
    }

    // MARK: - Kind switcher

    private var kindSwitcher: some View {
        AppSlidingPicker(
            title: "Catalogue",
            selection: $kindRaw,
            options: BrowseKind.allCases.map(\.rawValue)
        ) { raw in
            (BrowseKind(rawValue: raw) ?? .novels).title
        }
    }

    private var searchPrompt: String {
        kind == .novels ? "Search novel sources" : "Search manga sources"
    }

    // MARK: - Content

    /// Search and catalogue selection stay together above one shared source list.
    private var content: some View {
        Group {
            #if LNREADER_BLOOD
            VStack(spacing: 0) {
                if classic { pageSearch.field }
                bloodSources
            }
            .appBackdrop()
            #else
            AppForm {
                if classic { Section { pageSearch.field } }
                sourcesContent
            }
            #endif
        }
        // The band every row measures itself against while it scrolls.
        .environment(\.progressiveBlurBand, headerBottom)
        .safeAreaInset(edge: .top, spacing: 0) {
            kindSwitcher
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 8)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .global).maxY
                } action: { headerBottom = $0 }
        }
        .animation(AppMotion.tabSwitch(reduceMotion: reduceMotion), value: kindRaw)
        .simultaneousGesture(kindSwipe)
        .onChange(of: isKindDragging) { _, dragging in
            if !dragging { swipeInteraction.ended(at: ProcessInfo.processInfo.systemUptime) }
        }
        // Rows are buttons, not links: the hold needs to own the touch (see
        // `SourceRow`), so navigation goes through a destination instead.
        .appNavigationDestination(item: $openSource) { target in
            SourceDetailView(sourceKey: target.key, title: target.name)
        }
    }

    /// Steps between catalogues on a clearly horizontal swipe. Only reacts when
    /// the drag ends, so vertical scrolling is never touched.
    private var kindSwipe: some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($isKindDragging) { _, dragging, _ in dragging = true }
            .onChanged { value in
                swipeInteraction.changed(horizontal: value.translation.width, vertical: value.translation.height)
            }
            .onEnded { value in
                swipeInteraction.ended(at: ProcessInfo.processInfo.systemUptime)
                let dx = value.translation.width
                guard abs(dx) > 80, abs(dx) > abs(value.translation.height) * 2 else { return }
                let target: BrowseKind = dx < 0 ? .manga : .novels
                if target != kind { kindRaw = target.rawValue }
            }
    }

    @ViewBuilder
    private var sourcesContent: some View {
        if visibleSources.isEmpty {
            Section {
                if searchText.isEmpty {
                    ContentUnavailableView(
                        kind == .novels ? "No novel sources" : "No manga sources",
                        systemImage: "books.vertical"
                    )
                    .frame(maxWidth: .infinity, minHeight: 220)
                } else {
                    ContentUnavailableView.search(text: searchText)
                        .frame(maxWidth: .infinity, minHeight: 220)
                }
            }
        } else {
            // Counted once for the whole list rather than per row.
            let counts = libraryCounts
            Section {
                ForEach(visibleSources, id: \.key) { source in
                    SourceRow(
                        source: source,
                        inLibrary: counts[source.key] ?? 0,
                        onOpen: {
                            guard swipeInteraction.allowsActivation(at: ProcessInfo.processInfo.systemUptime) else { return }
                            openSource = SourceTarget(key: source.key, name: source.name)
                        },
                        onMigrate: {
                            guard swipeInteraction.allowsActivation(at: ProcessInfo.processInfo.systemUptime) else { return }
                            migratingSource = MigratingSource(key: source.key)
                        }
                    )
                    .progressiveTopBlur()
                }
            } header: {
                Text("Sources · \(visibleSources.count)")
                    .progressiveTopBlur()
            }
        }
    }

    #if LNREADER_BLOOD
    private var bloodSources: some View {
        let sources = visibleSources
        let counts = libraryCounts
        let rows = sources.map { source in
            let count = counts[source.key, default: 0]
            var parts: [String] = []
            if !source.lang.isEmpty { parts.append(source.lang.uppercased()) }
            if source.isAdult { parts.append("18+") }
            if !source.supportsLatest { parts.append("Popular only") }
            if count > 0 { parts.append("\(count) in library") }
            return BloodUIRow(id: sourceHandles.id(for: source.key), title: source.name,
                              subtitle: parts.joined(separator: " · "), coverURL: source.iconURL,
                              assetName: source.iconAsset, supportsOptions: count > 0)
        }
        let empty = searchText.isEmpty ? "No visible sources" : "No matching sources"
        return BloodRowsView(rows: rows, layout: .list, status: rows.isEmpty ? empty : nil,
                             hasMore: false, onTap: { id in
            guard swipeInteraction.allowsActivation(at: ProcessInfo.processInfo.systemUptime),
                  let key = sourceHandles.key(for: id), let source = sources.first(where: { $0.key == key })
            else { return }
            openSource = SourceTarget(key: key, name: source.name)
        }, onOptions: { id in
            guard let key = sourceHandles.key(for: id), counts[key, default: 0] > 0,
                  sources.contains(where: { $0.key == key }) else { return }
            migratingSource = MigratingSource(key: key)
        })
    }
    #endif

    // MARK: - Filtering

    private var visibleSources: [any CatalogSource] {
        let all = sourceManager.sources(of: kind.contentKind)
        guard !searchText.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }
}

/// A source selected for bulk migration. A `String` key is not `Identifiable`,
/// and the sheet needs one.
struct MigratingSource: Identifiable {
    let key: String
    var id: String { key }
}

/// A source to push the catalogue for. The rows are buttons, so navigation needs
/// a value to push rather than a `NavigationLink`.
private struct SourceTarget: Identifiable, Hashable {
    let key: String
    let name: String
    var id: String { key }
}

// MARK: - Row

/// One source: tap opens its catalogue, hold moves its library entries elsewhere.
///
/// Deliberately not a `NavigationLink` with a `.appContextMenu`: the system menu
/// lifts the row into a preview and fades that whole overlay out on dismissal,
/// which reads as the screen sticking for a beat after you back out of it. A hold
/// that opens the sheet directly has nothing to fade. The library rows do use a
/// `.appContextMenu`, but they are buttons with manual navigation and supply their
/// own compact preview — nothing is pushed from the menu, so there is no screen
/// to stick on the way back.
private struct SourceRow: View {
    let source: any CatalogSource
    let inLibrary: Int
    let onOpen: () -> Void
    let onMigrate: () -> Void

    /// Set when a hold fires, so the tap that ends the same touch does not also
    /// open the catalogue. Cleared on a timer as well, because a hold that opens a
    /// sheet may never report a tap at all.
    @State private var didHold = false

    var body: some View {
        Button {
            if didHold { didHold = false } else { onOpen() }
        } label: {
            HStack(spacing: 12) {
                SourceIconView(source: source, size: 44)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(source.name)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                        if source.isAdult { adultChip }
                    }
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                // The rows are buttons, so the disclosure chevron is ours.
                AppIcon(systemName: "chevron.right", size: 13, relativeTo: .footnote)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPlainButtonStyle())
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4, maximumDistance: 10).onEnded { _ in
                guard inLibrary > 0 else { return }
                Haptics.shared.impact(.medium)
                didHold = true
                Task { try? await Task.sleep(for: .milliseconds(600)); didHold = false }
                onMigrate()
            }
        )
        .accessibilityHint(inLibrary > 0
            ? "Hold to migrate \(inLibrary) \(inLibrary == 1 ? "entry" : "entries")"
            : "")
        // The hold is a gesture, so VoiceOver needs the same action by name.
        .accessibilityActions {
            if inLibrary > 0 {
                Button(inLibrary == 1 ? "Migrate entry" : "Migrate \(inLibrary) entries") {
                    onMigrate()
                }
            }
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if !source.lang.isEmpty { parts.append(source.lang.uppercased()) }
        if !source.supportsLatest { parts.append("Popular only") }
        if inLibrary > 0 { parts.append("\(inLibrary) in library") }
        return parts.joined(separator: " · ")
    }

    private var adultChip: some View {
        Text("18+")
            .font(Typography.small.weight(.bold))
            .foregroundStyle(AppTheme.destructive)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(AppTheme.destructive.opacity(0.15), in: Capsule())
            .accessibilityLabel("Adult content")
    }
}

/// A reference box: writing to it while `body` runs does not invalidate the view.
private final class HeldCounts {
    var value: [String: Int]?
}
