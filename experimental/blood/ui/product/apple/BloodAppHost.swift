import Foundation
import Observation
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Stable handles exist only for this scene. Database and source IDs are
/// unchanged. URLs are never inferred from an ordinal or display title.
struct BloodBookRef: Hashable {
    let sourceKey: String
    let path: String
    let title: String
    let kind: ContentKind
}
struct BloodChapterRef: Hashable {
    let bookID: UInt64
    let path: String
    let name: String
}
enum BloodApplePresentation {
    case importEPUB
    case share(URL)
}

@MainActor @Observable
final class BloodAppHost: NSObject, UIDocumentPickerDelegate {
    let modelContext: ModelContext
    let sourceManager: SourceManager
    let libraryManager: LibraryManager
    let syncManager: SyncManager
    let trackingManager: TrackingManager
    let readerRouter = ReaderRouter()
    let initialRoute: BloodRoute
    private(set) var artwork: [UInt64: BloodArtRef] = [:]
    var failed = false
    private var projections: [String: BloodPayload] = [:]
    private var events: [BloodPayload] = []
    @ObservationIgnored private lazy var libraryBridge = BloodLibraryBridge(host: self)
    @ObservationIgnored private lazy var browseBridge = BloodBrowseBridge(host: self)
    @ObservationIgnored lazy var entryBridge = BloodEntryBridge(host: self)
    @ObservationIgnored private lazy var moreBridge = BloodMoreBridge(host: self)
    @ObservationIgnored private var books: [UInt64: BloodBookRef] = [:]
    @ObservationIgnored private var bookKeys: [BookIdentity: UInt64] = [:]
    @ObservationIgnored private var savedFaces: [BookIdentity: SavedFace] = [:]
    private struct SavedFace { var title: String?; var cover: String? }
    @ObservationIgnored private var chapters: [UInt64: BloodChapterRef] = [:]
    @ObservationIgnored private var chapterKeys: [ChapterIdentity: UInt64] = [:]
    @ObservationIgnored private var nextBook: UInt64 = 1
    @ObservationIgnored private var nextChapter: UInt64 = 0x3000000000000000
    @ObservationIgnored private(set) var activeRoute: BloodRoute?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var readerRouteEntered = false
    @ObservationIgnored private var pendingReader: [UInt64: ReaderRequest] = [:]
    @ObservationIgnored private var linkedDestinationEvent: UUID?
    private struct NavigationIntent: Encodable {
        var kind: String
        var id: UInt64
        var aux: UInt64
        var token: String
    }
    private struct BookIdentity: Hashable { let source: String; let path: String }
    private struct ChapterIdentity: Hashable { let bookID: UInt64; let path: String }

    init(context: ModelContext, sources: SourceManager, library: LibraryManager, sync: SyncManager, tracking: TrackingManager) {
        modelContext = context; sourceManager = sources; libraryManager = library
        syncManager = sync; trackingManager = tracking
        if UserDefaults.standard.bool(forKey: OnboardingStorage.completionKey) {
            initialRoute = BloodRoute(kind: AppTab.openingTab().rawValue)
        } else {
            initialRoute = BloodRoute(kind: "more-onboarding")
        }
        super.init()
        refreshFaces()
    }

    var payloads: [BloodPayload] {
        projections.keys.sorted().compactMap { projections[$0] } + events
    }

    func send(topic: String, _ data: some Encodable) {
        let payload = BloodPayload(topic: topic, data)
        if projections[topic] != payload { projections[topic] = payload }
    }
    func send(_ topic: String, _ data: some Encodable) { send(topic: topic, data) }
    @discardableResult
    func navigate(kind: String, id: UInt64 = 0, aux: UInt64 = 0) -> UUID {
        let event = UUID()
        events.append(BloodPayload(topic: "navigate",
            NavigationIntent(kind: kind, id: id, aux: aux, token: event.uuidString), event: event))
        return event
    }

    func bookID(sourceKey: String, path: String, title: String, kind: ContentKind) -> UInt64 {
        let key = BookIdentity(source: sourceKey, path: path)
        let id: UInt64
        if let existing = bookKeys[key] { id = existing }
        else { id = nextBook; nextBook += 1; bookKeys[key] = id }
        books[id] = BloodBookRef(sourceKey: sourceKey, path: path, title: savedFaces[key]?.title ?? title, kind: kind)
        return id
    }
    func book(_ id: UInt64) -> BloodBookRef? { books[id] }

    func storedBook(_ id: UInt64) -> Entry? {
        guard let ref = books[id] else { return nil }
        let source = ref.sourceKey, path = ref.path
        var descriptor = FetchDescriptor<Entry>(predicate: #Predicate { $0.sourceKey == source && $0.url == path })
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }
    func chapterID(bookID: UInt64, path: String, name: String) -> UInt64 {
        let key = ChapterIdentity(bookID: bookID, path: path)
        let id: UInt64
        if let existing = chapterKeys[key] { id = existing }
        else { id = nextChapter; nextChapter += 1; chapterKeys[key] = id }
        chapters[id] = BloodChapterRef(bookID: bookID, path: path, name: name)
        return id
    }
    func chapter(_ id: UInt64) -> BloodChapterRef? { chapters[id] }

    func openSavedChapter(_ chapter: Chapter) {
        guard let entry = chapter.entry else { return }
        openReader(sourceKey: entry.sourceKey, entryURL: entry.url, kind: entry.kind,
                   chapterURL: chapter.url, chapterName: chapter.name, bookTitle: entry.displayTitle,
                   chapterPosition: chapter.sourceOrder)
    }
    func openHighlight(_ highlight: Highlight) {
        openReader(sourceKey: highlight.sourceKey, entryURL: highlight.entryURL, kind: .novel,
                   chapterURL: highlight.chapterURL, chapterName: highlight.chapterName, bookTitle: highlight.bookTitle,
                   paragraphIndex: highlight.paragraphIndex, chapterPosition: highlight.sourceOrder)
    }
    func openReader(sourceKey: String, entryURL: String?, kind: ContentKind, chapterURL: String,
                    chapterName: String, bookTitle: String = "", paragraphIndex: Int? = nil,
                    chapterPosition: Int? = nil) {
        let book = entryURL.map { bookID(sourceKey: sourceKey, path: $0, title: bookTitle, kind: kind) } ?? 0
        let chapter: UInt64
        if book == 0 {
            // Existing orphan highlight/history can still be opened. It is a
            // one-use route intent, never a fabricated stored entry.
            chapter = nextChapter; nextChapter += 1
        } else { chapter = chapterID(bookID: book, path: chapterURL, name: chapterName) }
        pendingReader[chapter] = ReaderRequest(sourceKey: sourceKey, entryURL: entryURL, kind: kind,
            chapterURL: chapterURL, chapterName: chapterName, paragraphIndex: paragraphIndex,
            directory: entryBridge.directory(bookID: book), chapterPosition: chapterPosition)
        navigate(kind: "reader", id: book, aux: chapter)
    }

    func cover(id: UInt64, url: String?, asset: String? = nil) {
        guard id != 0 else { return }
        // One source/path has one canonical identity across all domains. The
        // user's saved cover must win even if a delayed source page publishes
        // its original thumbnail after Library or Entry.
        let ref = books[id]
        let storedCover = ref.flatMap { savedFaces[BookIdentity(source: $0.sourceKey, path: $0.path)]?.cover }
        let item = BloodArtRef(url: storedCover ?? url, asset: storedCover == nil ? asset : nil)
        if artwork[id] != item { artwork[id] = item }
    }

    /// Domain state chooses a screen and issues a typed intent. Only concrete
    /// Apple/store/network work takes place here; no Swift navigation stacks.
    func handle(_ command: BloodCommand) {
        switch command.action {
        case "shell.route":
            activeRoute = try? JSONDecoder().decode(BloodRoute.self, from: Data(command.value.utf8))
            if activeRoute?.kind != "reader" { refreshFaces() }
        case "shell.retry-data":
            let prefix = command.value
            // Remove only the rejected wire payload so the explicit refresh
            // re-emits even when its underlying authoritative data is equal.
            projections = projections.filter { !($0.key == prefix || $0.key.hasPrefix(prefix + ".")) }
            refresh()
        case "shell.ack":
            guard let event = UUID(uuidString: command.value) else { return }
            events.removeAll { $0.event == event }
            if linkedDestinationEvent == event { linkedDestinationEvent = nil }
        case "shell.remember":
            if let tab = AppTab(rawValue: command.value), !IncognitoMode.shared.isOn { AppTab.remember(tab) }
        case "shell.minimal":
            UserDefaults.standard.set(command.value == "1", forKey: MinimalMode.enabledKey)
        case "reader.open":
            // Commands from a previous platform frame may still be queued
            // when a new external link arrives; none of those readers may
            // cover the linked destination before its acknowledgement.
            guard linkedDestinationEvent == nil,
                  let chapterID = UInt64(command.value), activeRoute?.kind == "reader",
                  activeRoute?.id == command.id, activeRoute?.aux == chapterID else { return }
            if let request = pendingReader.removeValue(forKey: chapterID) {
                readerRouteEntered = true; readerRouter.request = request
                return
            }
            guard let c = chapter(chapterID), c.bookID == command.id,
                  let b = book(command.id) else { navigate(kind: "shell.back"); return }
            readerRouteEntered = true
            readerRouter.open(sourceKey: b.sourceKey, entryURL: b.path, kind: b.kind, chapterURL: c.path,
                              chapterName: c.name, directory: entryBridge.directory(bookID: command.id),
                              chapterPosition: entryBridge.position(chapterID: chapterID))
        default:
            if command.action.hasPrefix("library.") || command.action == "history.reselect" {
                libraryBridge.handle(command)
            } else if command.action.hasPrefix("browse.") {
                browseBridge.handle(command)
            } else if command.action.hasPrefix("entry.") {
                entryBridge.handle(command)
            } else if command.action.hasPrefix("more.") {
                moreBridge.handle(command)
            }
        }
    }

    func readerDidClose() {
        if readerRouteEntered { readerRouteEntered = false; navigate(kind: "shell.back") }
        refresh()
    }
    func openLink(_ url: URL) {
        guard let link = EntryLink.parse(url) else { return }
        // The platform cover dismissal callback arrives asynchronously. Pop
        // the existing Blood reader route before enqueueing the linked entry,
        // and disarm the callback so it cannot pop the NEW destination.
        if readerRouteEntered {
            readerRouteEntered = false
            navigate(kind: "shell.back")
        }
        pendingReader.removeAll()
        readerRouter.close()
        let e = link.sourceEntry
        navigate(kind: "library")
        linkedDestinationEvent = navigate(kind: "entry", id: bookID(sourceKey: e.sourceKey, path: e.url, title: e.title, kind: e.kind))
    }

    private func refreshFaces() {
        let predicate = #Predicate<Entry> { $0.customTitle != nil || $0.customThumbnailURL != nil }
        guard let entries = try? modelContext.fetch(FetchDescriptor<Entry>(predicate: predicate)) else { return }
        let faces = entries.map {
            (BookIdentity(source: $0.sourceKey, path: $0.url), SavedFace(title: $0.customTitle, cover: $0.customThumbnailURL))
        }
        savedFaces = Dictionary(faces, uniquingKeysWith: { _, latest in latest })
    }

    func refresh() {
        // A hidden shelf must not sort/query thousands of chapters with every
        // reader progress save. The canonical route calls its domain refresh
        // on entry; any visible activity notice has its own bounded update.
        guard readerRouter.request == nil, activeRoute?.kind != "reader",
              refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            await Task.yield()
            guard let self else { return }
            self.refreshTask = nil
            guard self.readerRouter.request == nil, self.activeRoute?.kind != "reader" else { return }
            self.refreshFaces()
            let route = self.activeRoute?.kind ?? self.initialRoute.kind
            if route == "updates" || route == "history" || route.hasPrefix("library") || route.hasPrefix("minimal-") {
                self.libraryBridge.refresh()
            } else if route.hasPrefix("browse") || route.hasPrefix("catalog") || route.hasPrefix("global-") || route == "source" {
                self.browseBridge.refresh()
            } else if route.hasPrefix("entry") {
                self.entryBridge.refresh()
            } else if route.hasPrefix("more") {
                self.moreBridge.refresh()
            }
        }
    }
    func refreshActivity() {
        libraryBridge.refreshActivity()
        if activeRoute?.kind.hasPrefix("entry") == true { entryBridge.refreshActivity() }
        moreBridge.refreshActivity()
    }

    private var presenter: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }),
              var root = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return nil }
        while let next = root.presentedViewController, !next.isBeingDismissed { root = next }
        return root
    }
    func presentNative(_ view: UIViewController) {
        guard let presenter else { return }
        if let popover = view.popoverPresentationController {
            popover.sourceView = presenter.view
            popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
        }
        presenter.present(view, animated: true)
    }
    func presentApple<Content: View>(_ view: Content) {
        let content = view
            .environment(\.modelContext, modelContext)
            .environment(sourceManager)
            .environment(libraryManager)
            .environment(syncManager)
            .environment(trackingManager)
            .environment(readerRouter)
            .environment(IncognitoMode.shared)
        presentNative(UIHostingController(rootView: content))
    }
    func openWebsite(_ url: URL, title: String) {
        presentApple(EntryWebView(url: url, title: title))
    }
    func login(site: CommentSite, onSuccess: @escaping () -> Void) {
        presentApple(NovelFireLoginView(onLoginSuccess: onSuccess, site: site))
    }
    func present(_ operation: BloodApplePresentation) {
        switch operation {
        case .share(let url):
            presentNative(UIActivityViewController(activityItems: [url], applicationActivities: nil))
        case .importEPUB:
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.epub, .pdf], asCopy: false)
            picker.delegate = self
            presentNative(picker)
        }
    }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else { return }
        Task {
            do {
                _ = try await LocalBookManager.importSelection(at: url, container: modelContext.container)
                refresh()
            } catch {
                let alert = UIAlertController(title: "Import failed", message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                presentNative(alert)
            }
        }
    }
}
