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
    @State private var showDisplay = false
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
            VStack(spacing: 6) {
                CatalogPageHeader(title: "Sources") {
                    Button { showDisplay = true } label: {
                        CatalogActionIcon(symbol: "rectangle.grid.2x2")
                    }
                    .accessibilityLabel("Display")
                    AppNavigationLink { GlobalSearchView(kind: kind) } label: {
                        CatalogActionIcon(symbol: "text.magnifyingglass")
                    }
                    .accessibilityLabel("Search all \(kind == .novels ? "novel" : "manga") sources")
                }
                CatalogSearchField(text: $searchText, prompt: "Find a source")
                Picker("Catalogue", selection: $kindRaw) {
                    ForEach(BrowseKind.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 12)
                .padding(.bottom, 2)
                sourcesList
            }
            .appBackdrop()
            .toolbarVisibility(.hidden, for: .navigationBar)
            .appNavigationDestination(item: $openSource) { target in
                SourceDetailView(sourceKey: target.key, title: target.name)
            }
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
            if count > 0 { parts.append("\(count) in library") }
            return BloodUIRow(id: sourceHandles.id(for: source.key), title: source.name,
                              subtitle: parts.joined(separator: " · "), coverURL: source.iconURL,
                              assetName: source.iconAsset, supportsOptions: count > 0)
        }
        let empty = searchText.isEmpty ? "No visible sources" : "No matching sources"
        return BloodRowsView(rows: rows, layout: .list, status: rows.isEmpty ? empty : nil,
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

/// Apple owns the keyboard and navigation controls, Blood owns the scrollable
/// surfaces. A single compact title line avoids the inherited large-title
/// reservation / separate toolbar over the rendered content.
struct CatalogPageHeader<Actions: View>: View {
    let title: String
    var showsBack = false
    @ViewBuilder var actions: () -> Actions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 8) {
            if showsBack {
                Button { dismiss() } label: { CatalogActionIcon(symbol: "chevron.left") }
                    .accessibilityLabel("Back")
            }
            Text(title)
                .font(Typography.headline)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions()
        }
        .buttonStyle(.plain)
        .foregroundStyle(AppTheme.foreground)
        .frame(minHeight: 52)
        .padding(.horizontal, 16)
        .background(AppTheme.canvas)
        .overlay(alignment: .bottom) {
            Rectangle().fill(AppTheme.subtleBorder).frame(height: 1).allowsHitTesting(false)
        }
    }
}

struct CatalogActionIcon: View {
    let symbol: String
    var body: some View {
        Image(systemName: symbol)
            .font(.body.weight(.medium))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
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
                .buttonStyle(.plain)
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
        .padding(.horizontal, 12)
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
