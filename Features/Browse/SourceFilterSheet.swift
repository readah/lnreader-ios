// Typed provider filter translation. Blood implements the actual filter form,
// draft, inclusion/exclusion cycle, single/multi-choice list and sort controls.
import Foundation

extension BloodBrowseBridge {
    func makeFilterWire(_ filters: [SourceFilter]) -> [BrowseWireFilter] {
        var records: [BrowseWireFilter] = []
        var live: [UInt64: SourceFilter] = [:]

        func id(for key: String) -> UInt64 {
            if let id = filterIDsByKey[key] { return id }
            let id = UInt64(filterIDsByKey.count) + 1
            filterIDsByKey[key] = id
            return id
        }

        func visit(_ definitions: [SourceFilter]) {
            for filter in definitions {
                let handle = id(for: filter.id)
                var record = BrowseWireFilter(id: handle, title: filter.name ?? "", kind: "",
                    initial: BrowseWireValue(field: handle))
                func options(_ items: [FilterOption]) -> [BrowseWireOption] {
                    items.map { BrowseWireOption(key: $0.id, title: $0.name) }
                }
                switch filter {
                case .separator: continue
                case .header: record.kind = "header"
                case .group(_, _, let children):
                    record.kind = "header"
                    records.append(record)
                    visit(children)
                    continue
                case .select(_, _, let items, let selected):
                    record.kind = "select"
                    record.options = options(items)
                    record.initial.text = selected ?? ""
                case .text(_, _, let hint, let value):
                    record.kind = "text"
                    record.hint = hint ?? ""
                    record.initial.text = value
                case .checkbox(_, _, let checked):
                    record.kind = "checkbox"
                    record.initial.checked = checked
                case .triState: record.kind = "tri"
                case .multiSelect(_, _, let items, let selected):
                    record.kind = "multi"
                    record.options = options(items)
                    record.initial.selected = selected.sorted()
                case .excludable(_, _, let items, let included, let excluded):
                    record.kind = "exclude"
                    record.options = options(items)
                    record.initial.selected = included.sorted()
                    record.initial.excluded = excluded.sorted()
                case .sort(_, _, let items, let index, let ascending):
                    record.kind = "sort"
                    record.options = options(items)
                    record.initial.index = max(0, index)
                    record.initial.ascending = ascending
                }
                if filter.isSelectable { live[handle] = filter }
                records.append(record)
            }
        }
        visit(filters)
        filterDefinitionsByID = live
        return records
    }

    func filterState(for request: BrowseWireRequest, sourceID: UInt64) -> FilterState {
        guard filterSource == sourceID else { return FilterState() }
        var state = FilterState()
        for value in request.values {
            guard let filter = filterDefinitionsByID[value.field] else { continue }
            let selection: FilterSelection
            switch filter {
            case .header, .separator, .group: continue
            case .text: selection = .text(value.text)
            case .select(_, _, let options, _):
                guard options.contains(where: { $0.id == value.text }) else { continue }
                selection = .option(value.text)
            case .checkbox: selection = .checkbox(value.checked)
            case .triState:
                guard value.tri >= 0, value.tri <= 2 else { continue }
                selection = .triState(included: value.tri == 1, excluded: value.tri == 2)
            case .multiSelect(_, _, let options, _):
                selection = .options(Set(value.selected).intersection(options.map(\.id)))
            case .excludable(_, _, let options, _, _):
                let allowed = Set(options.map(\.id))
                let included = Set(value.selected).intersection(allowed)
                let excluded = Set(value.excluded).intersection(allowed).subtracting(included)
                selection = .exclude(included: included, excluded: excluded)
            case .sort(_, _, let options, _, _):
                guard options.indices.contains(value.index) else { continue }
                selection = .sort(index: value.index, ascending: value.ascending)
            }
            // A reset-to-default does not keep an explicit stale filter active.
            if selection != FilterState().value(for: filter) { state[filter.id] = selection }
        }
        return state
    }
}
