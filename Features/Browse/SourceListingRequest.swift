/// The actual catalog lifecycle is owned by the Blood cursor.
typealias SourceListingRequest<Item> = BloodSourceListingRequest<Item>

/// Browsing latest does not mean "sort these downloaded rows": it uses a
/// provider's actual latest endpoint. A submitted search/filter instead uses
/// the same provider-specific route regardless of the previous segment.
enum CatalogListing: String, CaseIterable {
    case popular = "Popular", latest = "Latest"

    enum Route: Equatable {
        case popular, filteredPopular, latest, search(String)
    }

    func route(query: String?, modifiedFilters: Bool, filtersApplyToPopular: Bool, supportsLatest: Bool) -> Route {
        if let query { return .search(query) }
        if modifiedFilters { return filtersApplyToPopular ? .filteredPopular : .search("") }
        return self == .latest && supportsLatest ? .latest : .popular
    }
}
