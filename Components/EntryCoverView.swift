// EntryCoverView.swift
// Async image view for an entry's cover, with placeholder and loading states.

import SwiftUI

/// Displays an entry's cover image loaded asynchronously with a styled placeholder.
struct EntryCoverView: View {
    @Environment(\.bookCoverTile) private var tile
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
                            if let tile, let bitmap = ImageCache.cached(imageURL) {
                                LiveBookArtwork(tile: tile, artwork: urlString, image: bitmap, radius: cornerRadius)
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
    weak var imageView: UIImageView?
    var artwork: String?

    @MainActor func source(for artwork: String) -> UIImageView? {
        guard self.artwork == artwork, let view = imageView, view.image != nil,
              let window = view.window, !view.bounds.isEmpty else { return nil }
        let rect = view.convert(view.bounds, to: window)
        guard window.bounds.insetBy(dx: -1, dy: -1).contains(rect) else { return nil }
        var ancestor: UIView? = view
        while let current = ancestor, current !== window {
            guard !current.isHidden, current.alpha > 0.01 else { return nil }
            if current.clipsToBounds {
                let viewport = current.convert(current.bounds, to: window)
                guard viewport.insetBy(dx: -1, dy: -1).contains(rect) else { return nil }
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
private struct LiveBookArtwork: UIViewRepresentable {
    let tile: BookCoverTile
    let artwork: String
    let image: UIImage
    let radius: CGFloat

    func makeUIView(context: Context) -> UIImageView {
        let v = UIImageView()
        v.contentMode = .scaleAspectFill
        v.clipsToBounds = true
        v.isAccessibilityElement = false
        v.isUserInteractionEnabled = false
        v.layer.cornerCurve = .continuous
        return v
    }
    func updateUIView(_ v: UIImageView, context: Context) {
        v.image = image
        v.layer.cornerRadius = radius
        tile.artwork = artwork
        tile.imageView = v
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? {
        guard let w = proposal.width, let h = proposal.height else { return nil }
        return CGSize(width: w, height: h)
    }
}

private struct BookCoverSource: ViewModifier {
    @Environment(\.bookCoverTile) private var tile
    let namespace: Namespace.ID?
    let radius: CGFloat
    @ViewBuilder func body(content: Content) -> some View {
        if let tile, let namespace {
            content.matchedTransitionSource(id: tile.id, in: namespace) {
                $0.clipShape(.rect(cornerRadius: radius))
            }
        } else { content }
    }
}
extension View {
    func bookCoverSource(in namespace: Namespace.ID?, radius: CGFloat = LayoutConstants.cornerRadius) -> some View {
        modifier(BookCoverSource(namespace: namespace, radius: radius))
    }
}

struct BookCoverZoom: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let flight: BookCoverFlight?
    let artwork: String?
    @ViewBuilder func body(content: Content) -> some View {
        if let flight, !reduceMotion, flight.artwork == artwork {
            content.navigationTransition(.zoom(sourceID: flight.tile.id, in: flight.namespace))
        } else { content }
    }
}

struct BrowseBookLink<Label: View>: View {
    @State private var tile = BookCoverTile()
    let entry: SourceEntry
    let namespace: Namespace.ID
    @ViewBuilder let label: () -> Label
    var body: some View {
        AppNavigationLink {
            EntryDetailView(sourceEntry: entry, coverFlight: tile.flight(artwork: entry.thumbnailURL, in: namespace))
        } label: {
            label().environment(\.bookCoverTile, tile)
        }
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
            guard let flight, let nav = navigationController else { return }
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
                return flight.tile.source(for: flight.artwork)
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
