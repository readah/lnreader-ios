import Foundation
import PhotosUI
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Apple data/service adapter. The displayed screen, panels, gestures, query
/// and selection intent live in app_entry.blood. Persisted models never cross
/// the foreign call; chapter handles resolve to source-scoped URL identities.
@MainActor
final class BloodEntryBridge {
    private unowned let host: BloodAppHost
    init(host: BloodAppHost) { self.host = host }

    private struct Query: Codable, Equatable {
        var text = ""
        var filter = "All"
        var ascending = false
    }
    private struct Choice: Encodable {
        let id: UInt64
        let title: String
        var active = false
        var subtitle = ""
    }
    private struct Row: Encodable {
        let id: UInt64
        let title: String
        let subtitle: String
        let unread: Bool
        let downloaded: Bool
        let bookmarked: Bool
        let downloadState: String
        let position: Int
    }
    private struct Snapshot: Encodable {
        let bookID: UInt64
        let title: String
        let author: String
        let source: String
        let kind: String
        let status: String
        let summary: String
        let shortSummary: String
        let genres: [String]
        let coverID: UInt64
        let saved: Bool
        let local: Bool
        let started: Bool
        let finished: Bool
        let resumeID: UInt64
        let resumeName: String
        let resumePosition: Int
        let chapters: [Row]
        let count: Int
        let total: Int
        let unread: Int
        let downloaded: Int
        let partial: Bool
        let more: Bool
        let earlier: Bool
        let busy: Bool
        let fetchStatus: String
        let error: String
        let categories: [Choice]
        let scanlators: [Choice]
        let priority: Bool
        let ascending: Bool
        let tracking: String
        let trackLoggedIn: Bool
        let trackResults: [Choice]
        let trackStatus: Int
        let trackProgress: String
        let trackScore: String
        let trackPrivate: Bool
        let trackStarted: String
        let trackFinished: String
        let trackURL: String
        let audioVoices: [Choice]
        let audioRecords: [Choice]
        let audioCount: Int
        let audioRange: String
        let audioProvider: String
        let audioStatus: String
        let audioPreparing: Bool
        let audioInitial: Int
        let audioPreferred: UInt64
        let coverResults: [Choice]
        let coverSearch: String
        let coverStatus: String
    }

    private var bookID: UInt64 = 0
    private var generation = UUID()
    private var work: Task<Void, Never>?
    private var query = Query()
    private var metadata: SourceEntry?
    private var rows: [ChapterDisplay] = []
    private var lastOpened: String?
    private var fetchedRows: [SourceChapter] = []
    private var pages: [SourceChapterPage] = []
    private var activeRange: Range<Int>?
    private var total: Int?
    private var sessions: [UInt64: ChapterDirectorySession] = [:]
    private var positions: [UInt64: Int] = [:]
    private var limit = SourceChapterPage.maximumCount
    private var busy = false
    private var status = ""
    private var error = ""
    private var lastOperation = ""
    private var categoryIDs: [UInt64: PersistentIdentifier] = [:]
    private var scanlatorIDs: [UInt64: String] = [:]
    private var trackResults: [TrackSearchResult] = []
    private var scanlatorSettings: ScanlatorSettings?
    private var pickedCover: String?
    private var adding = false
    private var nextCategoryID: UInt64 = 1
    private var nextScanlatorID: UInt64 = 1
    private var refreshActivityAt: TimeInterval = 0
    private var loadRevision = UUID()
    private var audioCandidates: [ChapterDisplay] = []
    private var audioBookID: UInt64 = 0
    private var audioInitialPath: String?
    private var audioIdentityOverride: String?
    private var readerAudioSeed: (bookID:UInt64,bookIdentity:String,chapters:[TTSChapterChoice],cover:String?,initial:String?)?
    private var voiceHandles: [UInt64:String] = [:]
    private var audioHandles: [UInt64:String] = [:]
    private var nextAudioHandle: UInt64 = 1
    private var audioTask: Task<Void,Never>?
    private var audioStatus = ""
    private var coverCandidates: [UInt64:CoverCandidate] = [:]
    private var nextCoverArt: UInt64 = 0x7200000000000000
    private var coverQuery = ""
    private var coverStatus = ""
    private var coverPicked = false
    private var autoCoverBooks: Set<UInt64> = []
    private var coverImporter: EntryCoverImporter?
    private struct AudioPrepare: Decodable { let voices: [UInt64]; let from: String; let through: String }
    private var failedPage: (position: Int, reset: Bool, openAfter: Bool)?

    func seedReaderAudio(bookID:UInt64,bookIdentity:String,chapters:[TTSChapterChoice],cover:String?,initial:String?) {
        readerAudioSeed=(bookID,bookIdentity,chapters,cover,initial)
    }
    func directory(bookID id: UInt64) -> ChapterDirectorySession? { sessions[id] }
    func position(chapterID id: UInt64) -> Int? { positions[id] }
    func refresh() { if ["entry","entry-audio"].contains(host.activeRoute?.kind ?? ""), host.activeRoute?.id == bookID { reloadStored() } }
    func refreshActivity() {
        let now = ProcessInfo.processInfo.systemUptime
        if ["entry","entry-audio"].contains(host.activeRoute?.kind ?? ""), host.activeRoute?.id == bookID, now - refreshActivityAt >= 0.5 {
            refreshActivityAt = now
            project()
        }
    }

    private var store: ModelContext { host.modelContext }
    private var local: Entry? { host.storedBook(bookID) }
    private var seed: SourceEntry? {
        guard let ref = host.book(bookID) else { return nil }
        if let e = local {
            return SourceEntry(sourceKey: e.sourceKey, kind: e.kind, url: e.url,
                               title: e.title, thumbnailURL: e.thumbnailURL, author: e.author,
                               artist: e.artist, description: e.summary, genres: e.genres, status: e.status)
        }
        return metadata ?? SourceEntry(sourceKey: ref.sourceKey, kind: ref.kind, url: ref.path, title: ref.title)
    }
    private var complete: Bool { activeRange == nil }
    private var visible: [ChapterDisplay] {
        if local != nil { return rows.filter { !$0.hidden } }
        return ScanlatorRules.apply(scanlatorSettings?.value ?? ScanlatorPreference(), to: rows)
    }

    func handle(_ command: BloodCommand) {
        let action = command.action, id = command.id, value = command.value
        if action == "entry.open" || (action=="entry.route" && value=="entry-audio") { open(id); return }
        guard bookID != 0,["entry","entry-audio"].contains(host.activeRoute?.kind ?? ""),host.activeRoute?.id == bookID else { return }
        switch action {
        case "entry.query":
            guard id == bookID, let next = try? JSONDecoder().decode(Query.self, from: Data(value.utf8)),
                  ["All","Unread","Downloaded","Bookmarked"].contains(next.filter) else { return }
            let changedOrder = query.ascending != next.ascending
            query = next
            UserDefaults.standard.set(next.ascending, forKey: ChapterOrder.ascendingKey)
            limit = max(SourceChapterPage.maximumCount,activeRange?.count ?? 0)
            if changedOrder, let total, activeRange != nil { fetchPage(at: next.ascending ? 0 : max(total - 1, 0), reset: true) }
            else { project() }
        case "entry.more":
            if let range = activeRange, let total {
                let next = query.ascending ? range.upperBound : range.lowerBound - 1
                if next >= 0 && next < total { fetchPage(at: next, reset: false) }
            } else { limit += SourceChapterPage.maximumCount; project() }
        case "entry.earlier":
            if let range = activeRange, let total {
                let next = query.ascending ? range.lowerBound - 1 : range.upperBound
                if next >= 0 && next < total { fetchPage(at: next, reset: false) }
            }
        case "entry.refresh":
            if busy { cancel() } else { fetch(mode: "latest") }
        case "entry.refetch": if !busy { fetch(mode: "all") }
        case "entry.retry":
            if !busy {
                if let failedPage { fetchPage(at: failedPage.position,reset:failedPage.reset,openAfter:failedPage.openAfter) }
                else { fetch(mode:lastOperation.isEmpty ? "initial" : lastOperation) }
            }
        case "entry.resume", "entry.scroll-resume": resume(shouldOpen: action == "entry.resume")
        case "entry.add": add()
        case "entry.remove":
            if let entry = local { host.libraryManager.removeFromLibrary(entry: entry, context: store); project(); host.refresh() }
        case "entry.category": changeCategory(id)
        case "entry.priority":
            if let rules = scanlatorSettings { rules.setPriorityEnabled(!rules.isPriorityEnabled); reloadStored() }
        case "entry.scan-toggle":
            if let group = scanlatorIDs[id], let rules = scanlatorSettings {
                rules.setVisible(group, rules.value.disabled.contains(group)); reloadStored()
            }
        case "entry.scan-all":
            scanlatorSettings?.setAllVisible(Array(scanlatorIDs.values), value == "show"); reloadStored()
        case "entry.scan-move": moveScanlator(id, up: value == "up")
        case "entry.download":
            if let entry = local {
                if let count = Int(value), count > 0 { ChapterDownloadManager.shared.enqueueUnread(count, in: entry); project() }
                else if value == "all" || value == "unread" {
                    if complete, entry.lastUpdate != nil || entry.isLocal {
                        if value == "unread" { ChapterDownloadManager.shared.enqueueUnread(nil, in: entry) }
                        else { ChapterDownloadManager.shared.enqueue(entry.visibleChapters) }
                        project()
                    } else { fetch(mode: "all", download: value) }
                }
            }
        case "entry.delete-downloads":
            if let entry = local { ChapterDownloadManager.shared.deleteDownloads(in: entry); project() }
        case "entry.mark-read", "entry.mark-unread", "entry.bookmark", "entry.delete-selected", "entry.download-selected", "entry.mark-previous":
            guard id == bookID, let handles = try? JSONDecoder().decode([UInt64].self, from: Data(value.utf8)) else { return }
            mutate(action, ids: handles)
        case "entry.read-one": mutate("entry.mark-read", ids: [id])
        case "entry.unread-one": mutate("entry.mark-unread", ids: [id])
        case "entry.bookmark-one": mutate("entry.bookmark", ids: [id])
        case "entry.download-tap", "entry.download-one", "entry.pause-one", "entry.remove-one", "entry.promote-one":
            downloadAction(action, id: id)
        case "entry.copy": UIPasteboard.general.string = local?.displayTitle ?? metadata?.title ?? seed?.title
        case "entry.website":
            if let e = seed, let url = host.sourceManager.source(forKey: e.sourceKey)?.webURL(e.url) { host.openWebsite(url, title: e.title) }
        case "entry.share":
            if let e = seed, let url = EntryLink(sourceKey: e.sourceKey, entryPath: e.url, kind: e.kind, title: e.title).shareURL {
                host.presentNative(UIActivityViewController(activityItems: [url], applicationActivities: nil))
            }
        case "entry.cover-search": coverSearch(value)
        case "entry.cover-source": chooseCover(nil)
        case "entry.cover-paste":
            let raw=value.trimmingCharacters(in:.whitespacesAndNewlines)
            guard let url=URL(string:raw),let scheme=url.scheme?.lowercased(),["http","https"].contains(scheme),url.host != nil else{
                coverStatus="Enter a valid HTTP(S) image URL.";project();return
            }
            chooseCover(raw)
        case "entry.cover-pick":
            if let candidate=coverCandidates[id]{chooseCover(candidate.coverURL)}
        case "entry.cover-photo": importCover(photo:true)
        case "entry.cover-file": importCover(photo:false)
        case "entry.export": export()
        case "entry.audio": audio(id: nil)
        case "entry.audio-one": audio(id: id)
        case "entry.audio-provider":
            guard value == "kaggle" || value == "colab" else { return }
            UserDefaults.standard.set(value, forKey:"tts.provider"); project()
        case "entry.audio-refresh": audioRefresh()
        case "entry.audio-prepare":
            if let request=try? JSONDecoder().decode(AudioPrepare.self,from:Data(value.utf8)){prepareAudio(request)}
        case "entry.audio-cancel": audioTask?.cancel()
        case "entry.audio-custom":
            host.presentApple(CustomVoiceCreationView{[weak self] _ in self?.audioRefresh()})
        case "entry.audio-prefer":
            if let voice=voiceHandles[id],let path=audioInitialPath,let seed {
                TTSOfflineLibrary.shared.selectVoice(voice,bookId:audioIdentity(for:seed),chapterId:path);project()
            }
        case "entry.audio-preview":
            if let voice=voiceHandles[id],let record=TTSOfflineLibrary.shared.records.first(where:{$0.isPreview && $0.isAvailable && $0.rendition.voiceId==voice}){TTSVoicePreviewPlayer.shared.play(record)}
        case "entry.audio-play","entry.audio-pause","entry.audio-retry","entry.audio-delete","entry.audio-retry-all": audioAction(action,id:id)
        case "entry.track-login": trackTask { try await self.host.trackingManager.login() }
        case "entry.track-search":
            guard let e = seed else { return }
            trackTask { self.trackResults = try await self.host.trackingManager.search(value, kind: e.kind) }
        case "entry.track-bind":
            guard let result = trackResults.first(where: { $0.id >= 0 && UInt64($0.id) == id }), let entry = local else { return }
            trackTask { _ = try await self.host.trackingManager.bind(result, to: entry, isPrivate: value=="private", context: self.store) }
        case "entry.track-status":
            guard let entry = local, let track = host.trackingManager.aniListTrack(for: entry),
                  let raw = Int(exactly: id), let selected = TrackStatus(rawValue: raw) else { return }
            trackTask { try await self.host.trackingManager.update(track, status: selected, context: self.store) }
        case "entry.track-private":
            if let entry = local, let track = host.trackingManager.aniListTrack(for: entry) {
                trackTask { try await self.host.trackingManager.update(track, isPrivate: !track.isPrivate, context: self.store) }
            }
        case "entry.track-save":
            guard let entry = local, let track = host.trackingManager.aniListTrack(for: entry),
                  let fields = try? JSONDecoder().decode([String].self, from: Data(value.utf8)), fields.count == 2,
                  let progress = Int(fields[0]), progress >= 0, let score = Double(fields[1]), score.isFinite, (0...100).contains(score) else {
                error = "Enter a valid progress and score."; project(); return
            }
            trackTask { try await self.host.trackingManager.update(track, progress: progress, score: score, context: self.store) }
        case "entry.track-save-started", "entry.track-save-finished":
            guard let entry=local,let track=host.trackingManager.aniListTrack(for:entry) else{return}
            let text=value.trimmingCharacters(in:.whitespacesAndNewlines)
            let date:Date?
            if text.isEmpty {date=nil}
            else{
                let format=trackingDateFormat()
                guard let parsed=format.date(from:text),format.string(from:parsed)==text else{error="Use YYYY-MM-DD.";project();return}
                date=parsed
            }
            trackTask {
                if action=="entry.track-save-started" {try await self.host.trackingManager.update(track,start:.some(date),context:self.store)}
                else{try await self.host.trackingManager.update(track,finish:.some(date),context:self.store)}
            }
        case "entry.track-website":
            if let entry=local,let track=host.trackingManager.aniListTrack(for:entry),let url=URL(string:track.remoteURL){host.openWebsite(url,title:track.title)}
        case "entry.track-remove":
            if let entry = local, let track = host.trackingManager.aniListTrack(for: entry) {
                trackTask { try await self.host.trackingManager.remove(track, fromAniList: value == "remote", context: self.store) }
            }
        default: break
        }
    }

    private func open(_ id: UInt64) {
        guard host.book(id) != nil else { return }
        work?.cancel()
        generation = UUID()
        let same = bookID == id
        bookID = id; busy = false; error = ""; status = ""
        if !same {
            query = Query(ascending: UserDefaults.standard.bool(forKey: ChapterOrder.ascendingKey))
            metadata = nil; fetchedRows = []; pages = []; rows = []; lastOpened = nil
            adding = false; failedPage = nil; categoryIDs = [:]; scanlatorIDs = [:]
            activeRange = nil; total = nil; limit = SourceChapterPage.maximumCount
            pickedCover = nil; coverPicked = false; trackResults = []
            coverCandidates=[:];coverStatus="";coverQuery=""
            if let e = seed { scanlatorSettings = ScanlatorSettings(key: "\(e.sourceKey)::\(e.url)") }
        }
        if let supplied=readerAudioSeed,supplied.bookID==id,let seed {
            audioIdentityOverride=supplied.bookIdentity;audioInitialPath=supplied.initial
            audioBookID=id;pickedCover=supplied.cover
            audioCandidates=supplied.chapters.map{
                ChapterDisplay(sourceChapter:SourceChapter(url:$0.path,name:$0.title),position:$0.position,sourceKey:seed.sourceKey,entryURL:seed.url,kind:.novel)
            }
            rows=audioCandidates;project();audioRefresh();return
        }
        project()
        if same && sessions[id] != nil { reloadStored(); return }
        if let entry = local, entry.isLocal || entry.lastUpdate != nil { reloadStored(); return }
        fetch(mode: "initial")
    }

    private func cancel() {
        generation = UUID(); work?.cancel(); work = nil; busy = false
        status = "Loading cancelled"; project()
    }

    /// Network I/O is delegated to the existing source/session implementations.
    /// A latest refresh validates overlap; only explicit exhaustive refresh can
    /// prune old chapters or complete an authoritative source index.
    private func fetch(mode: String, download: String? = nil) {
        guard !busy, let seed, let source = host.sourceManager.source(forKey: seed.sourceKey) else { return }
        let token = UUID()
        generation = token; busy = true; status = "Loading chapters…"; lastOperation = mode; error = ""; project()
        work = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == token { self.busy = false; self.work = nil; self.project() } }
            do {
                let isPaged = source is any PagedChapterSource
                let merger = LibraryUpdateMerger(container: self.store.container)
                if mode == "all" || !isPaged && mode == "latest" {
                    let result = try await source.fetchEntry(seed, onDetails: { [weak self] d in
                        guard let self, self.generation == token else { return }
                        self.metadata = d; self.project()
                    }, onChapterProgress: { [weak self] loaded, total in
                        guard let self, self.generation == token else { return }
                        self.status = "Loading \(loaded) of \(total)"; self.project()
                    })
                    guard self.generation == token, !Task.isCancelled else { return }
                    if let entry = self.local { try await merger.updateOne(id: entry.persistentModelID, details: result.details, chapters: result.chapters, isPagedDirectory: isPaged) }
                    guard self.generation == token else { return }
                    self.metadata = result.details; self.fetchedRows = result.chapters
                    self.activeRange = nil; self.pages = []; self.total = result.chapters.count
                    self.sessions[self.bookID] = ChapterDirectorySession(source: source, entry: seed, details: result.details, chapters: result.chapters, newestFirst: !self.query.ascending)
                    if let download, let entry = self.local {
                        let context = ModelContext(self.store.container)
                        let sourceKey = seed.sourceKey, path = seed.url
                        let allowed = Set(result.chapters.map(\.url))
                        let fetched = try context.fetch(FetchDescriptor<Chapter>(predicate:#Predicate {
                            $0.entry?.sourceKey == sourceKey && $0.entry?.url == path && !$0.hidden
                        }))
                        ChapterDownloadManager.shared.enqueue(ChapterOrder.oldestFirst(fetched.filter { allowed.contains($0.url) && (download != "unread" || !$0.read) }))
                        _ = entry
                    }
                } else {
                    let session = ChapterDirectorySession(source: source, entry: seed)
                    let latest = mode == "latest"
                    let first = try await session.open(newestFirst: latest || !self.query.ascending, onDetails: { [weak self] d in
                        guard let self, self.generation == token else { return }
                        self.metadata = d; self.project()
                    })
                    guard self.generation == token, !Task.isCancelled else { return }
                    if !isPaged, let all = await session.completeSnapshot() {
                        if let entry = self.local { try await merger.updateOne(id: entry.persistentModelID, details: first.details, chapters: all) }
                        self.activeRange = nil; self.fetchedRows = all; self.pages = []; self.total = all.count
                    } else {
                        var observed = [first.page]
                        if latest, let entry = self.local {
                            if let tail = self.rows.map(\.position).max(), first.page.offset > tail, first.page.offset > 0 {
                                observed.insert(try await session.page(containing: first.page.offset - 1), at: 0)
                            }
                            guard self.generation == token, !Task.isCancelled else { return }
                            let result = try await merger.observeLatest(id: entry.persistentModelID, details: first.details, pages: observed, expectedLastUpdate: entry.lastUpdate)
                            switch result {
                            case .needsReconciliation: self.error = "The chapter directory changed. Refetch All to reconcile it."; return
                            case .unchanged, .appended:
                                self.metadata = first.details; self.activeRange = nil; self.pages = []; self.sessions.removeValue(forKey: self.bookID)
                                self.status = "Latest checked"; await self.loadRows(token); return
                            case .partial: break
                            }
                        }
                        let page = self.query.ascending && first.page.offset > 0 ? try await session.page(containing: 0) : first.page
                        guard self.generation == token else { return }
                        if let entry = self.local, !latest || !observed.contains(page) {
                            try await merger.updatePage(id: entry.persistentModelID, details: first.details, page: page)
                        }
                        self.activeRange = page.offset..<page.end
                        self.pages = [page]; self.total = page.total; self.fetchedRows = []
                    }
                    self.metadata = first.details
                    self.sessions[self.bookID] = session
                }
                guard self.generation == token else { return }
                self.status = mode == "latest" ? "Latest checked" : "Chapters updated"
                await self.loadRows(token)
            } catch {
                if self.generation == token, !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func fetchPage(at position: Int, reset: Bool, openAfter: Bool = false) {
        guard !busy, let session = sessions[bookID] else { return }
        let token = UUID(); generation = token; busy = true; error = ""; failedPage = nil; status = "Loading next chapters…"; project()
        work = Task { [weak self] in
            guard let self else { return }
            defer { if self.generation == token { self.busy = false; self.work = nil; self.project() } }
            do {
                let page = try await session.page(containing: position)
                guard self.generation == token, !Task.isCancelled else { return }
                if let entry = self.local {
                    try await LibraryUpdateMerger(container: self.store.container).updatePage(id: entry.persistentModelID, details: self.metadata, page: page)
                }
                guard self.generation == token else { return }
                if reset {
                    self.pages = [page]; self.activeRange = page.offset..<page.end
                    self.limit = SourceChapterPage.maximumCount
                } else if let range = self.activeRange {
                    if !self.pages.contains(page) { self.pages.append(page) }
                    self.activeRange = min(range.lowerBound,page.offset)..<max(range.upperBound,page.end)
                    self.limit = max(self.limit,self.activeRange?.count ?? 0)
                }
                await self.loadRows(token)
                if openAfter, page.contains(position) {
                    let ch = page.chapters[position-page.offset]
                    let id = self.host.chapterID(bookID: self.bookID, path: ch.url, name: ch.name)
                    self.positions[id] = position
                    self.host.navigate(kind: "reader", id: self.bookID, aux: id)
                }
                self.status = ""
            } catch {
                if self.generation == token,!Task.isCancelled { self.error = error.localizedDescription; self.failedPage = (position,reset,openAfter) }
            }
        }
    }

    private func reloadStored() {
        let token = generation
        Task { [weak self] in await self?.loadRows(token) }
    }

    private func loadRows(_ token: UUID) async {
        guard let e = seed else { return }
        let revision = UUID(); loadRevision = revision
        if let entry = local {
            let container = store.container, id = entry.persistentModelID
            let (loaded, last): ([ChapterDisplay], String?) = await Task.detached(priority: .utility) {
                let ctx = ModelContext(container)
                guard let fresh = ctx.model(for: id) as? Entry else { return ([],nil) }
                let sourceKey = fresh.sourceKey, entryURL = fresh.url, kind = fresh.kind
                let stored = (try? ctx.fetch(FetchDescriptor<Chapter>(predicate: #Predicate {
                    $0.entry?.sourceKey == sourceKey && $0.entry?.url == entryURL
                }))) ?? []
                let last = try? ctx.fetch(FetchDescriptor<History>(predicate: #Predicate {
                    $0.chapter?.entry?.sourceKey == sourceKey && $0.chapter?.entry?.url == entryURL
                }, sortBy: [SortDescriptor(\.lastRead, order: .reverse)])).first?.chapterURL
                return (stored.map { ChapterDisplay(chapter: $0, sourceKey: sourceKey, entryURL: entryURL, kind: kind, isLocal: fresh.isLocal) }, last)
            }.value
            guard generation == token, loadRevision == revision else { return }
            rows = loaded; lastOpened = last
        } else if activeRange != nil {
            rows = pages.flatMap { p in p.chapters.enumerated().map { ChapterDisplay(sourceChapter: $0.element, position: p.offset + $0.offset, sourceKey: e.sourceKey, entryURL: e.url, kind: e.kind) } }
        } else {
            rows = ChapterOrder.normalized(fetchedRows).enumerated().map {
                ChapterDisplay(sourceChapter: $0.element, position: $0.offset, sourceKey: e.sourceKey, entryURL: e.url, kind: e.kind)
            }
        }
        if generation == token { project(); autoCover() }
    }

    private func resume(shouldOpen: Bool) {
        let oldest = ChapterOrder.oldestFirst(visible)
        let candidate = ChapterOrder.resume(oldestFirst: oldest, lastOpenedPath: lastOpened, isUnread: \.unread)
        if let position = resumePosition(), activeRange != nil {
            if let c = oldest.first(where: { $0.position == position }) {
                let id = handle(c)
                if shouldOpen { host.navigate(kind: "reader", id: bookID, aux: id) }
                else if activeRange?.contains(position) == false { fetchPage(at: position, reset: true) }
            } else { fetchPage(at: position, reset: !shouldOpen, openAfter: shouldOpen) }
        } else if let candidate, shouldOpen {
            host.navigate(kind: "reader", id: bookID, aux: handle(candidate))
        } else if let candidate {
            query.text = "";query.filter = "All";limit = max(limit, oldest.count);project()
        }
    }
    private func resumePosition() -> Int? {
        guard activeRange != nil, let total, total > 0 else { return nil }
        let oldest = ChapterOrder.oldestFirst(visible)
        let last = lastOpened.flatMap { path in oldest.first { $0.path == path } }
        let byPosition = Dictionary(oldest.map { ($0.position, $0) }, uniquingKeysWith: { a,_ in a })
        var p = (last?.position ?? oldest.last(where: { !$0.unread })?.position ?? -1)+1
        if let last,last.unread { p=last.position }
        while p<total,byPosition[p]?.unread == false { p += 1 }
        if p>=total { p=0;while p<total,byPosition[p]?.unread == false {p += 1} }
        return p<total ? p:nil
    }
    private func handle(_ chapter: ChapterDisplay) -> UInt64 {
        let h = host.chapterID(bookID: bookID,path: chapter.path,name: chapter.name)
        positions[h] = chapter.position
        return h
    }

    private func project() {
        guard let seed else { return }
        let entry = local
        let all = visible
        var displayed = all.filter { c in
            if let activeRange, !activeRange.contains(c.position) { return false }
            switch query.filter {
            case "Unread": if !c.unread { return false }
            case "Downloaded": if !c.downloaded { return false }
            case "Bookmarked": if !c.bookmarked { return false }
            default: break
            }
            let q = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return c.matchesSearch(q, number: Double(q), showsOrdinal: seed.kind == .novel)
        }
        displayed = ChapterOrder.display(displayed, ascending: query.ascending)
        let oldest = ChapterOrder.oldestFirst(all)
        let current = resumePosition().flatMap { i in all.first(where: { $0.position == i }) } ?? (activeRange == nil ? ChapterOrder.resume(oldestFirst: oldest,lastOpenedPath:lastOpened,isUnread:\.unread) : nil)
        let number = resumePosition() ?? current?.position ?? -1
        let finished = activeRange == nil && !all.isEmpty && all.allSatisfy { !$0.unread }
        let choices = (try? store.fetch(FetchDescriptor<Category>(sortBy: [SortDescriptor(\.order)]))) ?? []
        let membership = Set(entry?.categories.map(\.persistentModelID) ?? [])
        let cats = choices.map { category -> Choice in
            let key=category.persistentModelID
            let handle: UInt64
            if let existing=categoryIDs.first(where:{$0.value==key})?.key {handle=existing}
            else {handle=nextCategoryID;nextCategoryID += 1;categoryIDs[handle]=key}
            return Choice(id:handle,title:category.name,active:membership.contains(key))
        }
        let groups = Array(Set(rows.compactMap(\.scanlator).filter { !$0.isEmpty })).sorted()
        let orderedGroups = scanlatorSettings?.orderedScanlators(from: groups) ?? groups
        let scans = orderedGroups.map { group -> Choice in
            let handle: UInt64
            if let existing=scanlatorIDs.first(where:{$0.value==group})?.key {handle=existing}
            else {handle=nextScanlatorID;nextScanlatorID += 1;scanlatorIDs[handle]=group}
            return Choice(id:handle,title:group,active:!(scanlatorSettings?.value.disabled.contains(group) ?? false))
        }
        let track = entry.flatMap { host.trackingManager.aniListTrack(for: $0) }
        let downloadManager = ChapterDownloadManager.shared
        let wire = displayed.prefix(limit).map { c -> Row in
            let state = entry == nil ? ChapterDownloadStatus.none : downloadManager.status(sourceKey: seed.sourceKey, entryURL: seed.url, chapterURL: c.path, downloaded: entry?.isLocal == true)
            var description = [c.scanlator,c.releaseTime].compactMap { $0 }.joined(separator:" · ")
            if seed.kind == .novel { description = "#\(c.position+1) · " + description }
            if let progress=c.progress, c.unread, progress>0 { description += " · \(progress)%" }
            if state != .none { description += " · \(String(describing:state))" }
            return Row(id:handle(c),title:c.name,subtitle:description,unread:c.unread,downloaded:c.downloaded,bookmarked:c.bookmarked,downloadState:state == .none ? "" : String(describing:state),position:c.position)
        }
        let summary = entry?.displaySummary ?? metadata?.description ?? seed.description ?? ""
        let cover = pickedCover ?? entry?.displayThumbnailURL ?? metadata?.thumbnailURL ?? seed.thumbnailURL
        host.cover(id:bookID,url:cover)
        let byline = [entry?.displayAuthor ?? metadata?.author ?? seed.author,entry?.displayArtist ?? metadata?.artist ?? seed.artist].compactMap { $0 }.joined(separator:" · ")
        let audioLibrary = TTSOfflineLibrary.shared
        let audioActive = audioBookID == bookID
        let audioBook = audioIdentity(for:seed)
        let voiceChoices: [Choice] = audioActive ? audioLibrary.voices.map{ voice in
            Choice(id:audioHandle(voice.id,voice:true),title:voice.name,subtitle:voice.description)
        }: []
        let audioChoices: [Choice] = audioActive ? audioLibrary.downloads(bookId:audioBook).map { item in
            let voice=audioLibrary.voices.first(where:{$0.id==item.rendition.voiceId})?.name ?? item.rendition.voiceId
            return Choice(id:audioHandle(item.id,voice:false),title:item.rendition.title,subtitle:"\(voice) · \(item.state) · \(Int((item.progress.isFinite ? max(0,min(item.progress,1)):0)*100))%")
        }: []
        let preferredVoice = audioInitialPath.map{audioLibrary.selectedVoice(bookId:audioBook,chapterId:$0)}
        let audioPreferred = audioActive ? preferredVoice.map{audioHandle($0,voice:true)} ?? 0:0
        let initialAudioIndex = audioInitialPath.flatMap{path in audioCandidates.firstIndex{$0.path==path}} ?? 0
        let totalCount = total ?? displayed.count
        let more = activeRange.map { query.ascending ? $0.upperBound < totalCount : $0.lowerBound > 0 } ?? (displayed.count > limit)
        let earlier = activeRange.map { query.ascending ? $0.lowerBound > 0 : $0.upperBound < totalCount } ?? false
        host.send(topic:"entry",Snapshot(bookID:bookID,title:entry?.displayTitle ?? metadata?.title ?? seed.title,
            author:byline,source:host.sourceManager.source(forKey:seed.sourceKey)?.name ?? SourceKey.identifier(from:seed.sourceKey),
            kind:seed.kind == .novel ? "Light novel":"Manga",status:(entry?.status ?? metadata?.status ?? seed.status).displayName,
            summary:summary,shortSummary:summary.count>210 ? String(summary.prefix(210))+"…":summary,
            genres:entry?.genres ?? metadata?.genres ?? seed.genres,coverID:bookID,saved:entry?.inLibrary == true,local:entry?.isLocal == true,
            started:lastOpened != nil || all.contains { !$0.unread || $0.isInProgress },finished:finished,
            resumeID:finished ? 0:current.map(handle) ?? 0,resumeName:current?.name ?? (number>=0 ? "Chapter \(number+1)":""),
            resumePosition:finished ? -1:number,chapters:Array(wire),count:displayed.count,total:totalCount,unread:all.filter(\.unread).count,
            downloaded:all.filter(\.downloaded).count,partial:activeRange != nil,more:more,earlier:earlier,busy:busy,fetchStatus:status,error:error,
            categories:cats,scanlators:scans,priority:scanlatorSettings?.isPriorityEnabled ?? false,ascending:query.ascending,
            tracking:track.flatMap{TrackStatus(rawValue:$0.status)?.title} ?? "",trackLoggedIn:host.trackingManager.isLoggedIn,
            trackResults:trackResults.filter{$0.id>0}.map{Choice(id:UInt64($0.id),title:$0.title,subtitle:$0.format)},
            trackStatus:track?.status ?? 0,trackProgress:String(Int(track?.lastChapterRead ?? 0)),trackScore:String(track?.score ?? 0),trackPrivate:track?.isPrivate ?? false,
            trackStarted:track?.startDate.map{trackingDateFormat().string(from:$0)} ?? "",
            trackFinished:track?.finishDate.map{trackingDateFormat().string(from:$0)} ?? "",trackURL:track?.remoteURL ?? "",
            audioVoices:voiceChoices,audioRecords:audioChoices,audioCount:audioActive ? audioCandidates.count:0,
            audioRange:audioActive ? (audioCandidates.first?.name ?? "")+" … "+(audioCandidates.last?.name ?? ""):"",
            audioProvider:UserDefaults.standard.string(forKey:"tts.provider") ?? "kaggle",audioStatus:audioStatus,audioPreparing:audioTask != nil,
            audioInitial:initialAudioIndex+1,audioPreferred:audioPreferred,
            coverResults:coverCandidates.sorted{$0.key<$1.key}.map{Choice(id:$0.key,title:$0.value.title,subtitle:[$0.value.format,$0.value.year.map(String.init) ?? ""].filter{!$0.isEmpty}.joined(separator:" · "))},
            coverSearch:coverQuery,coverStatus:coverStatus))
    }

    private func add() {
        guard local?.inLibrary != true, !adding, let seed else { return }
        adding=true
        let id=bookID
        Task { [weak self] in
            guard let self else { return }
            defer { if self.bookID==id {self.adding=false;self.project()} }
            do {
                let merger = LibraryUpdateMerger(container:self.store.container)
                if let session=self.sessions[self.bookID] {
                    if let all=await session.completeSnapshot() {
                        _ = try await merger.add(entry:seed,chapters:all,isPagedDirectory:self.host.sourceManager.source(forKey:seed.sourceKey) is any PagedChapterSource)
                    } else { _ = try await merger.add(entry:seed,pages:await session.loadedPages()) }
                } else {
                    if self.host.sourceManager.source(forKey:seed.sourceKey) is any PagedChapterSource {
                        _ = try await merger.add(entry:seed,pages:[])
                    } else { _ = await merger.add(entry:seed,chapters:self.fetchedRows) }
                }
                guard self.bookID == id else { return }
                if let art=self.pickedCover,let entry=self.local {entry.customThumbnailURL=art;try self.store.save()}
                await self.loadRows(self.generation);self.host.refresh()
            }catch{ self.error=error.localizedDescription;self.project() }
        }
    }
    private func changeCategory(_ id: UInt64) {
        guard let entry=local,entry.inLibrary,let key=categoryIDs[id],let category=store.model(for:key) as? Category else {return}
        let prior=entry.categories
        if prior.contains(where:{$0.persistentModelID==key}) {entry.categories.removeAll{$0.persistentModelID==key}}
        else {entry.categories.append(category)}
        do{try store.save();project();host.refresh()}catch{entry.categories=prior;self.error=error.localizedDescription;project()}
    }
    private func moveScanlator(_ id:UInt64,up:Bool) {
        guard let name=scanlatorIDs[id],let rules=scanlatorSettings else{return}
        var order=rules.orderedScanlators(from:Array(scanlatorIDs.values))
        guard let i=order.firstIndex(of:name) else{return}
        let j=i+(up ? -1:1);guard order.indices.contains(j) else{return}
        order.swapAt(i,j);rules.setPriority(order);reloadStored()
    }
    private func chapterPath(_ id:UInt64)->String? { guard let ref=host.chapter(id),ref.bookID==bookID else{return nil};return ref.path }
    private func mutate(_ action:String,ids:[UInt64]) {
        guard let entry=local,entry.inLibrary else{return}
        let paths=Set(ids.compactMap(chapterPath))
        guard !paths.isEmpty else{return}
        var chapters=entry.visibleChapters.filter{paths.contains($0.url)}
        if action=="entry.mark-previous",let floor=rows.filter({paths.contains($0.path)}).map(\.sortNumber).min(){
            let earlier=Set(visible.filter{$0.sortNumber<floor}.map(\.path));chapters=entry.visibleChapters.filter{earlier.contains($0.url)}
        }
        switch action {
        case "entry.bookmark":
            let target = !chapters.allSatisfy(\.bookmark);for c in chapters{c.bookmark=target}
        case "entry.download-selected": ChapterDownloadManager.shared.enqueue(chapters.filter{!$0.isDownloaded})
        case "entry.delete-selected": for i in chapters.compactMap(\.downloadItem){ChapterDownloadManager.shared.remove(i)}
        default:
            let read = action != "entry.mark-unread", twins = ChapterTwins.hasTwins(entry)
            for c in chapters {
                c.read=read;c.progress=read ? 100:0;c.paragraphIndex=read ? 0:nil;c.lastPageRead=0;c.pagesLeft=0
                if twins{ChapterTwins.fanOut(from:c,read:read,entryHasTwins:true)}
            }
            if read{ChapterDownloadManager.shared.chaptersMarkedRead(chapters)}
        }
        do{try store.save();host.trackingManager.readStateChanged(entry:entry);LibraryChapterCounts.shared.invalidate([entry.persistentModelID]);reloadStored();host.refresh()}catch{self.error=error.localizedDescription;project()}
    }
    private func downloadAction(_ action:String,id:UInt64) {
        guard let entry=local,entry.inLibrary,let path=chapterPath(id) else{return}
        let manager=ChapterDownloadManager.shared
        if let item=manager.storedItem(path,in:entry){
            switch action{
            case "entry.pause-one":manager.pause(item)
            case "entry.remove-one":manager.remove(item)
            case "entry.promote-one":manager.moveToTop(item)
            case "entry.download-one":manager.retry(item)
            case "entry.download-tap": if item.state == .failed || item.state == .paused{manager.retry(item)}
            default:break
            }
        }else if action=="entry.download-one" || action=="entry.download-tap"{manager.download(path,in:entry)}
        reloadStored()
    }
    private func trackingDateFormat()->DateFormatter{
        let format=DateFormatter();format.locale=Locale(identifier:"en_US_POSIX")
        format.timeZone = .current;format.dateFormat="yyyy-MM-dd";format.isLenient=false
        return format
    }
    private func trackTask(_ operation:@escaping @MainActor () async throws->Void){
        let id=bookID
        Task{[weak self] in
            guard let self else{return}
            do{try await operation()}catch{if self.bookID==id{self.error=error.localizedDescription}}
            if self.bookID==id{self.project()}
        }
    }
    // Apple presentation boundary: security-scoped Files/Photos selection,
    // share sheet and document export use existing platform adapters.
    private func coverSearch(_ query:String){
        guard let seed else{return}
        let id=bookID
        coverCandidates=[:];coverQuery=query;coverStatus="Searching…";project()
        Task{[weak self] in
            do{
                let results=try await CoverArt.candidates(for:query,isNovel:seed.kind == .novel)
                guard let self,self.bookID==id,self.coverQuery==query else{return}
                for c in results{
                    let key=self.nextCoverArt;self.nextCoverArt+=1
                    self.coverCandidates[key]=c;self.host.cover(id:key,url:c.coverURL)
                }
                self.coverStatus=results.isEmpty ? "No results":"";self.project()
            }catch{self?.coverStatus=error.localizedDescription;self?.project()}
        }
    }
    private func chooseCover(_ url:String?){
        guard let seed else{return}
        coverPicked=true;pickedCover=url
        if url==nil{CoverArt.disableAuto(sourceKey:seed.sourceKey,url:seed.url)}
        if let entry=local{entry.customThumbnailURL=url;try? store.save()}
        coverStatus="Cover updated";project();host.refresh()
    }
    private func autoCover(){
        guard let seed,let entry=local,!coverPicked,entry.customThumbnailURL==nil,
              !CoverArt.isAutoDisabled(sourceKey:seed.sourceKey,url:seed.url),
              autoCoverBooks.insert(bookID).inserted else{return}
        let id=bookID,title=entry.displayTitle,mediaID=entry.tracks.first{$0.syncId==TrackerID.aniList}?.remoteId
        Task{[weak self] in
            guard let art=await CoverArt.bestCover(title:title,isNovel:seed.kind == .novel,mediaID:mediaID),
                  let self,self.bookID==id,!self.coverPicked,let current=self.local,current.customThumbnailURL==nil else{return}
            current.customThumbnailURL=art;try? self.store.save();self.project();self.host.refresh()
        }
    }
    private func importCover(photo:Bool){
        let id=bookID
        let importer=EntryCoverImporter{[weak self] result in
            guard let self,self.bookID==id else{return}
            switch result{
            case .success(let url):self.chooseCover(url)
            case .failure(let error):self.coverStatus=error.localizedDescription;self.project()
            }
        }
        coverImporter=importer
        if photo{
            var configuration=PHPickerConfiguration()
            configuration.filter = .images;configuration.selectionLimit=1
            let picker=PHPickerViewController(configuration:configuration)
            picker.delegate=importer;host.presentNative(picker)
        }else{
            let picker=UIDocumentPickerViewController(forOpeningContentTypes:[.image],asCopy:false)
            picker.delegate=importer;host.presentNative(picker)
        }
    }
    private func audioIdentity(for seed:SourceEntry)->String{
        audioIdentityOverride ?? TTSBookIdentity.make(pluginId:seed.sourceKey,novelPath:seed.url)
    }
    private func audioHandle(_ name:String,voice:Bool)->UInt64{
        if let existing=(voice ? voiceHandles:audioHandles).first(where:{$0.value==name})?.key{return existing}
        let id=nextAudioHandle;nextAudioHandle += 1
        if voice{voiceHandles[id]=name}else{audioHandles[id]=name};return id
    }
    private func audio(id:UInt64?){
        guard let seed,seed.kind == .novel else{return}
        if audioBookID != bookID && audioTask != nil {error="Finish or cancel the current narration preparation first.";project();return}
        let path=id.flatMap(chapterPath)
        audioBookID=bookID;audioIdentityOverride=nil
        audioCandidates=ChapterOrder.oldestFirst(visible.filter{path==nil || $0.path==path})
        audioInitialPath=path ?? lastOpened ?? audioCandidates.first?.path
        audioRefresh()
    }
    private func audioRefresh(){
        project()
        Task{[weak self,lifetime=host] in
            defer{_ = lifetime}
            await TTSOfflineLibrary.shared.refreshVoices()
            await TTSOfflineLibrary.shared.refresh(includeEngine:true,includeFailed:true)
            self?.project()
        }
    }
    private func prepareAudio(_ request:AudioPrepare){
        guard let seed,audioBookID==bookID,audioTask==nil,
              let low=Int(request.from),let high=Int(request.through),low>0,high>=low,high<=audioCandidates.count else{
            audioStatus="Choose a valid range within the known chapters.";project();return
        }
        let voices=request.voices.compactMap{voiceHandles[$0]}
        guard !voices.isEmpty else{audioStatus="Choose at least one voice.";project();return}
        let chapters=Array(audioCandidates[(low-1)..<high]), source=host.sourceManager.novelSource(forKey:seed.sourceKey)
        let book=audioIdentity(for:seed),library=TTSOfflineLibrary.shared
        audioTask=Task{[weak self,lifetime=host] in
            guard let self else{return}
            defer{self.audioTask=nil;self.project();_ = lifetime}
            do{
                for (index,c) in chapters.enumerated(){
                    try Task.checkCancellation()
                    self.audioStatus="Preparing \(index+1) of \(chapters.count)…"; self.project()
                    let blocks:[String]
                    if let cached=library.localText(bookId:book,chapterId:c.path){blocks=cached.blocks}
                    else{
                        let html:String
                        if seed.sourceKey==SourceKey.local{
                            let folder=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("LocalNovels").appendingPathComponent(seed.url.replacingOccurrences(of:"local://",with:""))
                            let file=folder.appendingPathComponent(c.path).standardizedFileURL
                            guard file.path.hasPrefix(folder.standardizedFileURL.path+"/") else{throw TTSError.request("Invalid local chapter path")}
                            html=try EPUBBookImport.chapterText(at:file)
                        }else{
                            guard let source else{throw TTSError.request("Source is unavailable")}
                            html=try await source.chapterHTML(SourceChapter(url:c.path,name:c.name))
                        }
                        blocks=try await TTSChapterTextExtractor().extract(html)
                    }
                    try await library.prepare(chapter:TTSChapterRequest(bookId:book,bookTitle:seed.title,chapterId:c.path,title:c.name,position:c.position,blocks:blocks),voiceIds:voices)
                }
                self.audioStatus="Added selected chapters to preparation."
            }catch is CancellationError{self.audioStatus="Preparation cancelled. Already queued chapters remain."}
            catch{self.audioStatus=error.localizedDescription}
        }
        project()
    }
    private func audioAction(_ action:String,id:UInt64){
        guard audioBookID==bookID,let seed else{return}
        let library=TTSOfflineLibrary.shared,book=audioIdentity(for:seed)
        if action=="entry.audio-retry-all"{
            Task{[lifetime=host] in await library.retryAllFailed(bookId:book);project();_ = lifetime};return
        }
        guard let key=audioHandles[id],let record=library.downloads(bookId:book).first(where:{$0.id==key}) else{return}
        switch action{
        case "entry.audio-play":
            guard record.isAvailable || record.rendition.completedChunks>0 else{audioStatus="This chapter's audio is not available yet.";project();return}
            library.selectVoice(record.rendition.voiceId,bookId:book,chapterId:record.rendition.chapterId)
            ReaderTTSManager.shared.attachCover(url:local?.displayThumbnailURL ?? seed.thumbnailURL,bookId:book)
            ReaderTTSManager.shared.playAvailable(record)
        case "entry.audio-pause":library.pause(key)
        case "entry.audio-retry":Task{[lifetime=host] in await library.retry(key);project();_ = lifetime}
        case "entry.audio-delete":Task{[lifetime=host] in await library.delete(key);project();_ = lifetime}
        default:break
        }
        project()
    }
    private func export(){
        guard let seed,let entry=local,entry.kind == .novel,!entry.isLocal else{return}
        let container=store.container, title=entry.displayTitle, author=entry.displayAuthor
        Task{[weak self] in
            do{
                let file=try await Task.detached(priority:.userInitiated){
                    let book=try EpubExporter.collect(container:container,sourceKey:seed.sourceKey,entryURL:seed.url,title:title,author:author)
                    let archive=try EpubExporter.epubData(for:book)
                    let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".epub")
                    try archive.write(to:url,options:.atomic);return url
                }.value
                self?.host.presentNative(UIDocumentPickerViewController(forExporting:[file],asCopy:true))
            }catch{self?.error=error.localizedDescription;self?.project()}
        }
    }
}


/// Retained UIKit delegate; the choice/form and AniList search are Blood.
@MainActor
private final class EntryCoverImporter: NSObject,PHPickerViewControllerDelegate,UIDocumentPickerDelegate{
    let completion:(Result<String,Error>)->Void
    init(completion:@escaping(Result<String,Error>)->Void){self.completion=completion}
    func picker(_ picker:PHPickerViewController,didFinishPicking results:[PHPickerResult]){
        picker.dismiss(animated:true)
        guard let provider=results.first?.itemProvider else{return}
        provider.loadDataRepresentation(forTypeIdentifier:UTType.image.identifier){[weak self] data,error in
            Task{@MainActor [weak self] in
                guard let self else{return}
                if let data{self.save(data)}
                else{self.completion(.failure(error ?? CocoaError(.fileReadCorruptFile)))}
            }
        }
    }
    func documentPicker(_ controller:UIDocumentPickerViewController,didPickDocumentsAt urls:[URL]){
        guard let url=urls.first else{return}
        let accessed=url.startAccessingSecurityScopedResource()
        defer{if accessed{url.stopAccessingSecurityScopedResource()}}
        do{save(try Data(contentsOf:url))}catch{completion(.failure(error))}
    }
    private func save(_ data:Data){
        guard let image=UIImage(data:data),let jpeg=image.jpegData(compressionQuality:0.85) else{
            completion(.failure(CocoaError(.fileReadCorruptFile)));return
        }
        do{
            let folder=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("Covers",isDirectory:true)
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
            let name=UUID().uuidString+".jpg"
            try jpeg.write(to:folder.appendingPathComponent(name),options:.atomic)
            completion(.success("local://Covers/"+name))
        }catch{completion(.failure(error))}
    }
}


/// Apple's native reader still owns WebKit/AVFoundation. This wrapper hosts the
/// exact same Blood narration UI inside its native sheet, using a separate
/// scene/route handle so the root entry state cannot be overwritten.
struct BloodReaderAudioPanel: View {
    @Environment(\.modelContext) private var context
    @Environment(SourceManager.self) private var sources
    @Environment(LibraryManager.self) private var library
    @Environment(SyncManager.self) private var sync
    @Environment(TrackingManager.self) private var tracking
    @Environment(\.appDismiss) private var dismiss
    let bookId:String
    let bookTitle:String
    let sourceKey:String
    let entryURL:String
    let chapters:[TTSChapterChoice]
    var coverURL:String?=nil
    var initialChapter:String?=nil

    var body:some View {
        BloodReaderAudioHost(context:context,sources:sources,library:library,sync:sync,tracking:tracking,
            bookIdentity:bookId,bookTitle:bookTitle,sourceKey:sourceKey,entryURL:entryURL,
            chapters:chapters,cover:coverURL,initial:initialChapter,onDismiss:{dismiss()})
    }
}

private struct BloodReaderAudioHost: View {
    @State private var host:BloodAppHost
    let route:BloodRoute
    let onDismiss:()->Void

    @MainActor init(context:ModelContext,sources:SourceManager,library:LibraryManager,sync:SyncManager,
                   tracking:TrackingManager,bookIdentity:String,bookTitle:String,sourceKey:String,entryURL:String,
                   chapters:[TTSChapterChoice],cover:String?,initial:String?,onDismiss:@escaping()->Void){
        let native=BloodAppHost(context:context,sources:sources,library:library,sync:sync,tracking:tracking)
        let handle=native.bookID(sourceKey:sourceKey,path:entryURL,title:bookTitle,kind:.novel)
        native.entryBridge.seedReaderAudio(bookID:handle,bookIdentity:bookIdentity,chapters:chapters,cover:cover,initial:initial)
        _host=State(initialValue:native);route=BloodRoute(kind:"entry-audio",id:handle)
        self.onDismiss=onDismiss
    }
    var body:some View {
        BloodAppSurface(route:route,data:host.payloads,artwork:host.artwork,onCommand:{ command in
            if command.action=="entry.audio-dismiss"{onDismiss()}else{host.handle(command)}
        },onFailure:{host.failed=true})
        .overlay {
            if host.failed {
                VStack(spacing:12){Text("Narration controls could not initialize.");Button("Close",action:onDismiss)}
                    .padding(24).background(AppTheme.panel)
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(700))
                guard !Task.isCancelled else{return}
                host.entryBridge.refreshActivity()
            }
        }
    }
}
