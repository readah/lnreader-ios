// EntryCoverView.swift
// Async image view for an entry's cover, with placeholder and loading states.

import SwiftUI

/// Displays an entry's cover image loaded asynchronously with a styled placeholder.
struct EntryCoverView: View {
    @Environment(\.bookCoverTile) private var tile
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let url: String?
    var aspectRatio: CGFloat = LayoutConstants.coverAspectRatio
    var cornerRadius: CGFloat = LayoutConstants.cornerRadius

    var body: some View {
        // `Color.clear` + `aspectRatio` gives a flexible box with a fixed ratio
        // without a `GeometryReader` per cell. A GeometryReader in every grid
        // cell costs a layout pass each and is a known scroll-time drag.
        Color.clear
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                if let urlString = url, let imageURL = URL(string: urlString) {
                    CustomAsyncImage(url: imageURL) { phase in
                        switch phase {
                        case .success(let image):
                            if !reduceMotion, let tile, let bitmap = ImageCache.cached(imageURL) {
                                LiveBookArtwork(tile: tile, artwork: urlString, image: bitmap, radius: cornerRadius)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            } else {
                                image.resizable().scaledToFill()
                            }
                        case .failure:
                            placeholderView
                        case .empty:
                            shimmerPlaceholder
                        @unknown default:
                            placeholderView
                        }
                    }
                } else {
                    placeholderView
                }
            }
            .clipped()
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
    }

    private var placeholderView: some View {
        Rectangle()
            .fill(.quaternary)
            .overlay {
                AppIcon(systemName: "book.closed.fill", size: 22, relativeTo: .title2)
                    .font(.title2)
                    .foregroundStyle(.quaternary)
            }
    }

    private var shimmerPlaceholder: some View {
        Rectangle()
            .fill(.quaternary.opacity(0.6))
            .overlay {
                ProgressView()
            }
    }
}

// A route points to one live tile, not the last book tapped or a saved screen rect.
// Two copies of the same cover can never borrow each other's return animation.
final class BookCoverTile {
    let id = UUID()
    fileprivate weak var imageView: BookTileImageView?

    @MainActor func bitmap(for artwork: String) -> UIImage? {
        guard let view = imageView, view.tile === self, view.artwork == artwork else { return nil }
        return view.image
    }

    @MainActor func source(for artwork: String) -> UIImageView? {
        guard bitmap(for: artwork) != nil, let view = imageView,
              let window = view.window, !view.bounds.isEmpty else { return nil }
        let rect = view.convert(view.bounds, to: window)
        guard CoverCrop.fullyVisible(rect, within: window.bounds) else { return nil }
        var ancestor: UIView? = view
        while let current = ancestor, current !== window {
            guard !current.isHidden, current.alpha > 0.01 else { return nil }
            if current.clipsToBounds {
                let bounds = (current as? UIScrollView).map { $0.bounds.inset(by: $0.adjustedContentInset) } ?? current.bounds
                let viewport = current.convert(bounds, to: window)
                guard CoverCrop.fullyVisible(rect, within: viewport) else { return nil }
            }
            ancestor = current.superview
        }
        return view
    }

    @MainActor func flight(artwork: String?, in namespace: Namespace.ID) -> BookCoverFlight? {
        guard let artwork, source(for: artwork) != nil else { return nil }
        return BookCoverFlight(tile: self, artwork: artwork, namespace: namespace)
    }
}

struct BookCoverFlight: Hashable {
    let tile: BookCoverTile
    let artwork: String
    let namespace: Namespace.ID
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.tile === rhs.tile && lhs.artwork == rhs.artwork && lhs.namespace == rhs.namespace
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(tile.id); hasher.combine(artwork); hasher.combine(namespace)
    }
}

struct SavedBookOpen: Hashable {
    let entry: Entry
    var flight: BookCoverFlight? = nil
}

private struct BookCoverAlignmentKey: EnvironmentKey {
    static let defaultValue: BookCoverFlight? = nil
}
private extension EnvironmentValues {
    var bookCoverAlignment: BookCoverFlight? {
        get { self[BookCoverAlignmentKey.self] }
        set { self[BookCoverAlignmentKey.self] = newValue }
    }
}

private struct BookCoverTileKey: EnvironmentKey {
    static let defaultValue: BookCoverTile? = nil
}
extension EnvironmentValues {
    var bookCoverTile: BookCoverTile? {
        get { self[BookCoverTileKey.self] }
        set { self[BookCoverTileKey.self] = newValue }
    }
}

/// This *is* the thumbnail, not a snapshot or a hidden duplicate. No layout
/// observer, display link or per-scroll callback; geometry is read at navigation.
fileprivate final class BookTileImageView: UIImageView {
    weak var tile: BookCoverTile?
    var artwork: String?
}
private struct LiveBookArtwork: UIViewRepresentable {
    let tile: BookCoverTile
    let artwork: String
    let image: UIImage
    let radius: CGFloat

    func makeUIView(context: Context) -> BookTileImageView {
        let v = BookTileImageView()
        v.contentMode = .scaleAspectFill
        v.clipsToBounds = true
        v.isAccessibilityElement = false
        v.isUserInteractionEnabled = false
        v.layer.cornerCurve = .continuous
        return v
    }
    func updateUIView(_ v: BookTileImageView, context: Context) {
        v.image = image
        v.layer.cornerRadius = radius
        v.artwork = artwork
        v.tile = tile
        tile.imageView = v
    }
    static func dismantleUIView(_ v: BookTileImageView, coordinator: ()) {
        if v.tile?.imageView === v { v.tile?.imageView = nil }
        v.tile = nil; v.artwork = nil
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: BookTileImageView, context: Context) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height else { return nil }
        return CGSize(width: w, height: h)
    }
}

private struct BookCoverSource: ViewModifier {
    @Environment(\.bookCoverTile) private var tile
    let artwork: String?
    let namespace: Namespace.ID?
    let radius: CGFloat
    @ViewBuilder func body(content: Content) -> some View {
        if let tile, let artwork, let namespace {
            content.matchedTransitionSource(id: CoverTileID(tile: tile.id, artwork: artwork), in: namespace) {
                $0.clipShape(.rect(cornerRadius: radius))
            }
        } else { content }
    }
}
extension View {
    func bookCoverSource(artwork: String?, in namespace: Namespace.ID?, radius: CGFloat = LayoutConstants.cornerRadius) -> some View {
        modifier(BookCoverSource(artwork: artwork, namespace: namespace, radius: radius))
    }
}

struct BookCoverZoom: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let flight: BookCoverFlight?
    let artwork: String?
    @State private var opening = Opening()

    /// Ask for the source only once, when SwiftUI actually mounts the
    /// destination; its visibility changes once the library is underneath.
    /// There is no scroll observer or repeat geometry walk on detail redraws.
    @MainActor private final class Opening {
        private var result: Bool?
        func canZoom(_ flight: BookCoverFlight) -> Bool {
            if let result { return result }
            let live = flight.tile.source(for: flight.artwork) != nil
            result = live
            return live
        }
    }

    @ViewBuilder func body(content: Content) -> some View {
        if let flight, !reduceMotion, flight.artwork == artwork, opening.canZoom(flight) {
            content.environment(\.bookCoverAlignment, flight)
                .navigationTransition(.zoom(sourceID: CoverTileID(tile: flight.tile.id, artwork: flight.artwork), in: flight.namespace))
        } else { content.environment(\.bookCoverAlignment, nil) }
    }
}

/// Only a destination which actually started a native zoom installs the
/// alignment bridge. No bridge on random/deep links, missing art or Reduce Motion.
struct BookHeroAnchor: View {
    @Environment(\.bookCoverAlignment) private var flight
    var body: some View {
        if let flight {
            BookHeroAlignment(flight: flight)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

struct BrowseBookLink<Label: View>: View {
    @State private var tile = BookCoverTile()
    let entry: SourceEntry
    let namespace: Namespace.ID
    @ViewBuilder let label: () -> Label
    var body: some View {
        AppNavigationLink {
            // NavigationLink may construct its destination before the tile has
            // painted. Resolve live visibility inside BookCoverZoom, not here.
            EntryDetailView(sourceEntry: entry, coverFlight: entry.thumbnailURL.map {
                BookCoverFlight(tile: tile, artwork: $0, namespace: namespace)
            })
        } label: {
            label()
                .environment(\.bookCoverTile, tile)
                // Plain navigation links otherwise hit only painted SwiftUI content.
                // The cover is decorative; the entire card is one activation target.
                .contentShape(.interaction, Rectangle())
        }
        .accessibilityLabel(Text(entry.title))
    }
}

/// The same native interactive spring as SwiftUI's zoom, with UIKit's public
/// alignment rect aimed at the artwork instead of the centre of a whole page.
/// A stack which doesn't vend a pushed controller keeps SwiftUI's native zoom.
struct BookHeroAlignment: UIViewControllerRepresentable {
    let flight: BookCoverFlight
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ vc: Controller, context: Context) {
        vc.flight = flight
        vc.installIfReady()
    }
    static func dismantleUIViewController(_ vc: Controller, coordinator: ()) { vc.uninstall() }

    final class Controller: UIViewController {
        var flight: BookCoverFlight?
        private weak var owner: UIViewController?
        private var installed: UIViewController.Transition?
        private var previous: UIViewController.Transition?
        private var installedFlight: BookCoverFlight?
        override func loadView() {
            let marker = UIView()
            marker.isUserInteractionEnabled = false
            marker.accessibilityElementsHidden = true
            view = marker
        }
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            if parent == nil { uninstall() } else { installIfReady() }
        }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            installIfReady()
        }
        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            if owner == nil { installIfReady() }
        }
        func uninstall() {
            if let owner, let installed, owner.preferredTransition === installed {
                owner.preferredTransition = previous
            }
            owner = nil; installed = nil; previous = nil; installedFlight = nil
        }
        func installIfReady() {
            guard let flight, let nav = navigationController, !UIAccessibility.isReduceMotionEnabled else { return }
            var candidate = parent
            while let p = candidate, p.parent !== nav { candidate = p.parent }
            // Never configure the library/root controller, another stack, or the
            // covering chapter reader. SwiftUI owns the stack and all gestures.
            guard let host = candidate, nav.viewControllers.first !== host,
                  nav.viewControllers.contains(where: { $0 === host }) else { return }
            if host === owner, installedFlight == flight { return }
            uninstall()
            let options = UIViewController.Transition.ZoomOptions()
            options.alignmentRectProvider = { [weak self] context in
                guard let self, let hero = self.viewIfLoaded, !hero.bounds.isEmpty,
                      let src = context.sourceView as? UIImageView, let image = src.image,
                      let destination = context.zoomedViewController.viewIfLoaded,
                      hero.isDescendant(of: destination) else { return nil }
                let box = hero.convert(hero.bounds, to: destination)
                guard box.intersects(destination.bounds) else { return nil }
                return CoverCrop.alignmentRect(image: image.size, source: src.bounds.size, hero: box)
            }
            let transition = UIViewController.Transition.zoom(options: options) { [weak self] _ in
                guard let self, let flight = self.flight, !UIAccessibility.isReduceMotionEnabled,
                      let hero = self.viewIfLoaded, let owner = self.owner?.viewIfLoaded,
                      hero.convert(hero.bounds, to: owner).intersects(owner.bounds)
                else { return nil }
                guard let source = flight.tile.source(for: flight.artwork), source.window === owner.window else { return nil }
                return source
            }
            previous = host.preferredTransition
            owner = host; installed = transition; installedFlight = flight
            host.preferredTransition = transition
        }
    }
}

#Preview {
    HStack {
        EntryCoverView(url: "https://picsum.photos/300/420")
            .frame(width: 120)
        EntryCoverView(url: nil)
            .frame(width: 120)
    }
    .padding()
}
