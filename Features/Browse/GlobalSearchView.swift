import SwiftUI

/// Search the selected catalog kind, respecting hidden/retired sources. Native
/// adapters own requests. The exact results sent to Blood are the same values
/// used to open entry details; a failed source is never reported as no matches.
struct GlobalSearchView: View {
    let kind: BrowseKind
    @Environment(SourceManager.self) private var registry
    @State private var draft = ""
    @State private var query: String?
    @State private var revision: UInt = 0
    @State private var busy = false
    @State private var reports: [String: Report] = [:]
    @State private var handles = BloodCatalogHandles()
    @State private var openEntry: SourceEntry?
    @State private var showFailures = false

    private struct Report: Sendable {
        let source: String
        let entries: [SourceEntry]
        let failure: String?
    }

    private var sources: [any CatalogSource] { registry.sources(of: kind.contentKind) }
    private var scope: String { kind == .novels ? "novel" : "manga" }
    var body: some View {
        let eligible = sources
        let failures = eligible.compactMap { source in
            reports[source.key]?.failure.map { (name: source.name, message: $0) }
        }
        let items = eligible.flatMap { source in reports[source.key]?.entries ?? [] }
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        let rows: [BloodUIRow] = eligible.flatMap { source in
            (reports[source.key]?.entries ?? []).compactMap { entry in
                guard seen.insert(entry.id).inserted else { return nil }
                return BloodUIRow(id: handles.id(for: entry.id), title: entry.title,
                                  subtitle: source.name, coverURL: entry.thumbnailURL)
            }
        }
        return VStack(alignment: .leading, spacing: 10) {
            CatalogBackBar { EmptyView() }
            CatalogPageHeader(title: kind == .novels ? "Global search" : "Manga search",
                              subtitle: "\(eligible.count) visible \(scope) sources") { EmptyView() }
            CatalogSearchField(text: $draft, prompt: "Search \(scope) sources", submit: submit)
                .padding(.horizontal, 20)
            BloodRowsView(rows: rows, layout: .list,
                          status: status(found: !rows.isEmpty, eligible: eligible.count, failed: failures.count),
                          hasMore: false, onTap: { id in
                guard let key = handles.key(for: id) else { return }
                openEntry = byID[key]
            })
            if !failures.isEmpty {
                HStack {
                    Button("\(failures.count) \(failures.count == 1 ? "source" : "sources") unavailable") {
                        showFailures = true
                    }
                    Spacer()
                    Button("Retry failed") {
                        reports = reports.filter { $0.value.failure == nil }
                        busy = true
                        revision &+= 1
                    }
                    .disabled(busy)
                }
                .padding(.horizontal)
                .frame(minHeight: 44)
            }
        }
        .appBackdrop()
        .toolbarVisibility(.hidden, for: .navigationBar)
        .appNavigationDestination(item: $openEntry) { entry in EntryDetailView(sourceEntry: entry) }
        .alert("Unavailable sources", isPresented: $showFailures) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failures.map { "\($0.name): \($0.message)" }.joined(separator: "\n"))
        }
        .onChange(of: draft) { _, value in
            if value.isEmpty && query != nil { clear() }
        }
        .task(id: revision) {
            guard busy, let query, !Task.isCancelled else { return }
            await perform(query: query, revision: revision)
        }
    }

    private func status(found: Bool, eligible: Int, failed: Int) -> String? {
        if query == nil { return "Search your visible \(scope) sources." }
        if eligible == 0 { return "No visible \(scope) sources." }
        if busy { return "Searching \(scope) sources…" }
        if found { return nil }
        if failed == eligible { return "No sources could be reached." }
        return failed == 0 ? "No titles matched." : "No matches in the sources that responded."
    }

    private func submit() {
        let term = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { clear(); return }
        reports.removeAll()
        query = term
        busy = true
        revision &+= 1
    }

    private func clear() {
        revision &+= 1
        query = nil
        reports.removeAll()
        busy = false
    }

    private func perform(query: String, revision expected: UInt) async {
        // Cancel on push/new query. Returning from a title resumes only the
        // missing results; Retry is explicit for completed failures.
        let waiting = sources.filter { reports[$0.key] == nil }
        await withTaskGroup(of: Report.self) { group in
            var next = waiting.makeIterator()
            for _ in 0..<min(3, waiting.count) {
                if let source = next.next() { group.addTask { await Self.fetch(source, query: query) } }
            }
            while let report = await group.next() {
                guard !Task.isCancelled, revision == expected else { group.cancelAll(); return }
                reports[report.source] = report
                if let source = next.next() { group.addTask { await Self.fetch(source, query: query) } }
            }
        }
        if !Task.isCancelled && revision == expected { busy = false }
    }

    private nonisolated static func fetch(_ source: any CatalogSource, query: String) async -> Report {
        do {
            let page = try await source.search(query: query, page: 1, filters: FilterState())
            return Report(source: source.key, entries: page.entries, failure: nil)
        } catch {
            return Report(source: source.key, entries: [], failure: error.localizedDescription)
        }
    }
}
