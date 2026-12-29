import SwiftData
import SwiftUI

enum BrowseKind: String, CaseIterable, Identifiable {
    case novels, manga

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
    @Environment(\.isReaderPresented) private var isReaderPresented
    @AppStorage("browse.kind") private var kindRaw = BrowseKind.novels.rawValue
    @AppStorage("general.defaultDisplayMode") private var displayMode = DisplayMode.comfortable
    @State private var searchText = ""
    @AppStorage("browse.compactSources") private var compactSources = false
    @State private var showDisplay = false
    @State private var showMangaSearch = false
    @State private var migratingSource: MigratingSource?
    @State private var openSource: SourceTarget?
    @State private var sourceHandles = BloodCatalogHandles()
    @State private var heldCounts = HeldCounts()
    @Query(filter: #Predicate<Entry> { $0.inLibrary }) private var libraryEntries: [Entry]

    private var kind: BrowseKind { BrowseKind(rawValue: kindRaw) ?? .novels }

    /// Hold counts while a reader is updating progress under the mounted tab.
    private var libraryCounts: [String: Int] {
        if isReaderPresented, let held = heldCounts.value { return held }
        let counts = Dictionary(grouping: libraryEntries, by: \.sourceKey).mapValues(\.count)
        heldCounts.value = counts
        return counts
    }

    private var visibleSources: [any CatalogSource] {
        let all = sourceManager.sources(of: kind.contentKind)
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        AppNavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                CatalogPageHeader(title: "Browse", subtitle: "Browse by source") {
                    if kind == .novels {
                        AppNavigationLink { GlobalSearchView(kind: .novels) } label: {
                            CatalogActionIcon(symbol: "text.magnifyingglass")
                        }
                        .accessibilityLabel("Search across novel sources")
                    }
                    Menu {
                        Toggle("Compact source rows", isOn: $compactSources)
                        Button("Catalog display", systemImage: "rectangle.grid.2x2") { showDisplay = true }
                        if kind == .manga {
                            Button("Search manga sources", systemImage: "magnifyingglass") { showMangaSearch = true }
                        }
                    } label: { CatalogActionIcon(symbol: "slider.horizontal.3") }
                    .accessibilityLabel("Browse options")
                }
                CatalogSegmentedPicker(
                    label: "Catalogue", choices: BrowseKind.allCases,
                    selection: Binding(get: { kind }, set: { kindRaw = $0.rawValue }),
                    title: { $0.title }
                )
                .padding(.horizontal, 20)
                CatalogSearchField(text: $searchText, prompt: "Search sources")
                    .padding(.horizontal, 20)
                CatalogSectionLabel("Sources · \(visibleSources.count)")
                sourcesList.appPeerArrival(trigger: kind)
            }
            .appBackdrop()
            .toolbarVisibility(.hidden, for: .navigationBar)
            .appNavigationDestination(item: $openSource) { target in
                SourceDetailView(sourceKey: target.key, title: target.name)
            }
            .appNavigationDestination(isPresented: $showMangaSearch) { GlobalSearchView(kind: .manga) }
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
            .appSheet(item: $migratingSource) { source in
                MigrateSourceSheet(sourceKey: source.key) { migratingSource = nil }
            }
        }
    }

    private var sourcesList: some View {
        let sources = visibleSources
        let counts = libraryCounts
        let rows = sources.map { source in
            let count = counts[source.key, default: 0]
            var parts: [String] = []
            if !source.lang.isEmpty { parts.append(source.lang.uppercased()) }
            if source.isAdult { parts.append("18+") }
            if !source.supportsLatest { parts.append("Popular only") }
            parts.append("\(count) in library")
            return BloodUIRow(id: sourceHandles.id(for: source.key), title: source.name,
                              subtitle: parts.joined(separator: " · "), coverURL: source.iconURL,
                              assetName: source.iconAsset, supportsOptions: count > 0)
        }
        let empty = searchText.isEmpty ? "No visible sources" : "No matching sources"
        return BloodRowsView(rows: rows, layout: .sources(compact: compactSources), status: rows.isEmpty ? empty : nil,
                             hasMore: false, onTap: { id in
            guard let key = sourceHandles.key(for: id),
                  let source = sources.first(where: { $0.key == key }) else { return }
            openSource = SourceTarget(key: key, name: source.name)
        }, onOptions: { id in
            guard let key = sourceHandles.key(for: id), counts[key, default: 0] > 0,
                  sources.contains(where: { $0.key == key }) else { return }
            migratingSource = MigratingSource(key: key)
        })
    }
}

/// The heading keeps its subtitle and controls outside the Blood scroll surface;
/// iOS owns text input, focus and navigation, and Blood owns the scrolling rows.
struct CatalogPageHeader<Actions: View>: View {
    let title: String
    let subtitle: String
    var source: (any CatalogSource)? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 10) {
            if let source {
                SourceIconView(source: source, size: 48)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Typography.largeTitle)
                    .foregroundStyle(AppTheme.foreground)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(Typography.caption)
                    .foregroundStyle(AppTheme.mutedForeground)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions()
        }
        .buttonStyle(AppPlainButtonStyle())
        .padding(.horizontal, 20)
        .padding(.top, 7)
        .padding(.bottom, 3)
    }
}

struct CatalogBackBar<Actions: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack {
            Button { dismiss() } label: {
                Label("Browse", systemImage: "chevron.left")
                    .font(Typography.caption)
                    .frame(minHeight: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Back to Browse")
            Spacer()
            actions()
        }
        .buttonStyle(AppPlainButtonStyle())
        .foregroundStyle(AppTheme.foreground)
        .padding(.horizontal, 20)
    }
}

struct CatalogActionIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.medium))
            .foregroundStyle(AppTheme.foreground)
            .frame(width: 44, height: 44)
            .background(AppTheme.panel, in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(AppTheme.subtleBorder).allowsHitTesting(false) }
            .contentShape(.rect)
    }
}

struct CatalogSectionLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .tracking(1)
            .foregroundStyle(AppTheme.mutedForeground)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 20)
    }
}

/// Same affordance for catalog kind and a source's actual supported listings.
struct CatalogSegmentedPicker<Value: Hashable>: View {
    @Namespace private var indicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let label: String
    let choices: [Value]
    @Binding var selection: Value
    let title: (Value) -> String

    var body: some View {
        HStack(spacing: 3) {
            ForEach(choices, id: \.self) { choice in
                Button {
                    guard choice != selection else { return }
                    Haptics.shared.selection()
                    selection = choice
                } label: {
                    Text(title(choice))
                        .font(Typography.caption)
                        .foregroundStyle(choice == selection ? AppTheme.foreground : AppTheme.mutedForeground)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background {
                            if choice == selection {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(AppTheme.raised)
                                    .matchedGeometryEffect(id: "selected", in: indicator)
                                    .allowsHitTesting(false)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(AppPlainButtonStyle())
                .accessibilityAddTraits(choice == selection ? .isSelected : [])
            }
        }
        .animation(AppMotion.layoutSettle(reduceMotion: reduceMotion), value: selection)
        .padding(3)
        .background(AppTheme.panel, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(AppTheme.subtleBorder).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

struct CatalogSearchField: View {
    @Binding var text: String
    let prompt: String
    var submit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AppTheme.mutedForeground)
                .accessibilityHidden(true)
            TextField(prompt, text: $text)
                .font(Typography.body)
                .foregroundStyle(AppTheme.foreground)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .onSubmit { submit(); focused = false }
                .accessibilityLabel(prompt)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(AppTheme.mutedForeground)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AppPlainButtonStyle())
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, text.isEmpty ? 12 : 0)
        .frame(minHeight: 44)
        .background(AppTheme.panel, in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? AppTheme.selectionAccent : AppTheme.subtleBorder, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

/// Bulk migration is scoped to the selected native source.
struct MigratingSource: Identifiable {
    let key: String
    var id: String { key }
}

private struct SourceTarget: Identifiable, Hashable {
    let key: String
    let name: String
    var id: String { key }
}

private final class HeldCounts {
    var value: [String: Int]?
}
