// ReaderView.swift
// Full-screen chapter reader with tap-to-toggle controls.

import SwiftData
import SwiftUI
import WebKit
import GlurBackdrop

struct ReaderView: View {
    @Environment(SourceManager.self) private var sourceManager
    @Environment(LibraryManager.self) private var libraryManager
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("reader.highlightColor") private var highlightColorHex = ""
    @AppStorage("reader.highlightOpacity") private var highlightOpacity = 0.26
    @AppStorage("reader.justifyText") private var justifyText = true

    @StateObject private var ttsBridge = ReaderContentBridge()
    private let ttsManager = ReaderTTSManager.shared
    private let audioLibrary = TTSOfflineLibrary.shared
    @State private var ttsErrorMessage: String?
    @State private var isCurrentSpeechActive = false
    @State private var showAudioDownloads = false
    @State private var showSleepPicker = false
    @State private var showSpeedPicker = false
    @State private var speechScrubTime: Double?

    @State private var currentChapterPath: String
    @State private var currentChapterName: String
    let sourceKey: String
    let entryURL: String?

    // Highlights
    @State private var chapterHighlights: [Highlight] = []
    /// Set when Bookmarks opens a chapter at a saved highlight.
    @State private var pendingHighlightParagraph: Int?

    private func fetchEntry() -> Entry? {
        guard let entryURL else { return nil }
        let key = sourceKey
        let predicate = #Predicate<Entry> { $0.url == entryURL && $0.sourceKey == key }
        var descriptor = FetchDescriptor<Entry>(predicate: predicate)
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    @State private var htmlContent = ""
    @State private var displayedAudioRevision: String?
    @State private var chapterLoadID = UUID()
    @State private var baseURL: URL? = nil
    @State private var isLoading = true
    @Namespace private var controlSpace
    @State private var chrome: ReaderChromeState = .control
    @State private var chromeOrigin: ReaderChromeOrigin?
    @State private var sheetOrigin: ReaderControlID?
    @State private var narrationOriginChapter: String?
    @State private var showSettings = false
    @State private var showChapterList = false
    @State private var startTTSWhenReady = false
    @State private var errorMessage: String?
    @State private var isPreparingTTS = false
    @State private var cachedChapters: [Chapter] = []
    // Include hidden stored rows here: an occupied ordinal is ambiguous even
    // when one of its old URL variants is omitted from the visible list.
    @State private var storedPositions: [Int: [String]] = [:]
    // Resolved once per chapter load, not on each scroll/TTS tick or toolbar redraw.
    @State private var chapterIndex: Int?
    @State private var directory: ChapterDirectorySession?
    @State private var chapterPosition: Int?
    @State private var directoryTotal: Int?
    @State private var partialWithoutSource = false
    @State private var navigationTask: Task<Void, Never>?
    @State private var navigationID = UUID()
    @State private var directoryError: String?
    @State private var chapterTask: Task<Void, Never>?
    @AppStorage(ChapterOrder.ascendingKey) private var chaptersAscending = false
    
    // NovelFire / NovelPhoenix Comments State (same backend, different host)
    @State private var showCommentsSheet = false

    /// Comment site for the current source, if chapter comments are supported.
    private var commentSite: CommentSite? { CommentSite.site(for: SourceKey.identifier(from: sourceKey)) }

    // Reader settings persisted across sessions
    @AppStorage("reader.fontSize") private var fontSize: Double = 18
    @AppStorage("reader.lineHeight") private var lineHeight: Double = 1.6
    @AppStorage("reader.fontFamily") private var fontFamily = "Georgia"
    @AppStorage("reader.padding") private var horizontalPadding: Double = 16
    @AppStorage("reader.backgroundColor") private var backgroundColorHex: String = ""
    @AppStorage("reader.textColor") private var textColorHex: String = ""
    @AppStorage("reader.bionicReading") private var bionicReading = false
    @AppStorage("reader.characterSpacing") private var characterSpacing: Double = 0.0
    @AppStorage("reader.wordSpacing") private var wordSpacing: Double = 0.0
    @AppStorage("reader.grainIntensity") private var grainIntensity: Double = 0
    @AppStorage("reader.lineFocusEnabled") private var lineFocusEnabled = false
    @AppStorage("reader.lineFocusLines") private var lineFocusLines = 1
    @AppStorage("reader.lineFocusDulling") private var lineFocusDulling = "mid"
    @AppStorage("reader.verticalPadding") private var verticalPadding: Double = 20
    /// Set by the brightness slider in the themes sheet; drawn as a veil below.
    @AppStorage(ReaderDim.key) private var dimLevel: Double = 0
    @AppStorage("tts.voice") private var ttsVoiceId: String = "breeze-warm"
    @AppStorage("tts.speed") private var ttsSpeed: Double = 1.0
    @AppStorage(AppearanceTint.enabledKey) private var tintDetails = true
    @State private var coverTint: Color?
    /// Read once when the reader opens: a fetch in the body would run on every
    /// scroll and TTS tick.
    @State private var displayCover: String?


    init(
        chapterPath: String,
        chapterName: String,
        sourceKey: String,
        entryURL: String?,
        highlightParagraph: Int? = nil,
        directory: ChapterDirectorySession? = nil,
        chapterPosition: Int? = nil
    ) {
        self._currentChapterPath = State(initialValue: chapterPath)
        self._currentChapterName = State(initialValue: chapterName)
        self._pendingHighlightParagraph = State(initialValue: highlightParagraph)
        self._directory = State(initialValue: directory)
        self._chapterPosition = State(initialValue: chapterPosition)
        self.sourceKey = sourceKey
        self.entryURL = entryURL
    }

    private func toggleControls(from origin: ReaderChromeOrigin? = nil) {
        setChrome(chrome.toggled, from: origin)
    }

    private func openSettings(from control: ReaderControlID) {
        sheetOrigin = control
        showSettings = true
    }

    /// Single tap moves between the two states: focus shows the page, control
    /// shows every action.
    private func setChrome(_ state: ReaderChromeState, from origin: ReaderChromeOrigin? = nil) {
        guard chrome != state else { return }
        chromeOrigin = origin
        chrome = state
        if !state.isControl { speechScrubTime = nil }
        Haptics.shared.impact(.light)
    }

    /// Kept out of the modifier chain: inlining it pushes the body past what the
    /// type checker will infer in reasonable time.
    private var narrationAlert: Binding<Bool> {
        Binding(
            get: { ttsErrorMessage != nil },
            set: { presented in
                if !presented {
                    ttsErrorMessage = nil
                    ttsManager.errorMessage = nil
                }
            }
        )
    }

    private var chapterDirectoryAlert: Binding<Bool> {
        Binding(get: { directoryError != nil }, set: { if !$0 { directoryError = nil } })
    }

    var body: some View {
        presentation
            .task {
                displayCover = fetchEntry()?.displayThumbnailURL
                await loadChapter()
                updateSpeechState()
            }
            // Resolve directory state separately; first paint never waits for a chapter list.
            .task(id: currentChapterPath) { await prepareDirectory() }
            // The sheets draw the book's atmosphere; extract its colour once
            // per cover instead of per redraw, exactly as the manga reader does.
            .task(id: tintDetails ? (displayCover ?? "") : "") {
                let result = tintDetails ? await CoverTint.color(for: displayCover) : nil
                guard !Task.isCancelled else { return }
                coverTint = result
            }
            .onChange(of: showChapterList) { _, showing in
                if !showing { Task { await prepareDirectory() } }
            }
            .onChange(of: currentChapterPath) { _, _ in
                chromeOrigin = nil
                narrationOriginChapter = nil
                sheetOrigin = nil
            }
            .onChange(of: ttsBridge.isReady) { _, ready in handleBridgeReady(ready) }
            .onReceive(ttsManager.$currentBlockIndex) { newIndex in handleBlockIndex(newIndex) }
            .onReceive(ttsManager.$isSpeaking) { _ in updateSpeechState() }
            .onReceive(ttsManager.$manifest) { _ in
                updateSpeechState()
                handleManifestChange()
            }
            .onReceive(ttsManager.$errorMessage) { error in
                ttsErrorMessage = error
                if error != nil { isPreparingTTS = false }
            }
            .onReceive(ttsManager.$currentWord) { word in
                guard isCurrentSpeech, speechScrubTime == nil else { return }
                ttsBridge.setActiveWord(word)
            }
            .onAppear { FocusModeManager.shared.updateFocusStatus() }
            .onDisappear {
                cancelNavigation()
                chapterTask?.cancel()
                chapterLoadID = UUID()
                // Reading position is written on a coalescing timer while
                // scrolling; closing the reader is the moment to make sure the
                // last few seconds are not lost.
                libraryManager.flushProgress(context: modelContext)
            }
    }

    // MARK: - View composition
    //
    // Split into three properties on purpose: one flat body with ~25 modifiers
    // is past what the Swift type checker will infer in reasonable time.

    /// Sheets, covers and alerts.
    private var presentation: some View {
        readerStack
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.hidden, for: .tabBar)
            .statusBarHidden(!chrome.isControl)
            .background(EdgeSwipeDismiss(edges: [.left]) {
                guard !showSettings, !showChapterList, !showCommentsSheet, !showAudioDownloads else { return }
                dismiss()
            })
            .onChange(of: chrome) { _, state in ttsBridge.setControlsVisible(state.isControl) }
            .appSheet(isPresented: $showSettings, systemBackground: true) {
                settingsSheet.readerControlDestination(sheetOrigin, in: controlSpace, reduceMotion: reduceMotion)
            }
            .fullScreenCover(isPresented: $showChapterList) {
                chapterListSheet.readerControlDestination(.chapters, in: controlSpace, reduceMotion: reduceMotion)
            }
            .appSheet(isPresented: $showCommentsSheet) {
                commentsSheet.readerControlDestination(.comments, in: controlSpace, reduceMotion: reduceMotion)
            }
            .appSheet(isPresented: $showAudioDownloads) {
                audioDownloadsSheet.readerControlDestination(sheetOrigin, in: controlSpace, reduceMotion: reduceMotion)
            }
            .alert("Chapters", isPresented: chapterDirectoryAlert) {
                Button("OK", role: .cancel) { directoryError = nil }
            } message: { Text(directoryError ?? "") }
            .alert("Narration", isPresented: narrationAlert) {
                Button("OK", role: .cancel) {
                    ttsErrorMessage = nil
                    ttsManager.errorMessage = nil
                }
            } message: { Text(ttsErrorMessage ?? "") }
            .onReceive(ttsBridge.paragraphScrollPublisher) { position in
                // A Find jump isn't reading progress (it can land on the last paragraph).
                #if os(iOS)
                guard ttsBridge.webView?.findInteraction?.isFindNavigatorVisible != true else { return }
                #endif
                // Only update progress when TTS is not active (TTS updates it automatically)
                guard !isCurrentSpeech, let chapter = currentChapter else { return }
                libraryManager.recordReadingPosition(
                    chapter: chapter, paragraphIndex: position.paragraphIndex,
                    percent: position.percent, context: modelContext
                )
            }
            .onReceive(ttsBridge.wordTapPublisher) { position in
                guard isCurrentSpeech else { return }
                ttsManager.seek(paragraph: position.paragraphIndex, offset: position.offset)
                ttsManager.resume()
                ttsBridge.resumeFollowing()
            }
            .onReceive(ttsBridge.highlightRequestPublisher) { request in
                saveHighlight(request)
            }
            .appConfirmationDialog("Playback speed", isPresented: $showSpeedPicker) {
                ForEach([0.75, 1, 1.25, 1.5, 1.75, 2, 2.5], id: \.self) { speed in
                    Button(String(format: "%.2gx", speed)) { updateSpeed(speed) }
                }
            }
            .appConfirmationDialog("Sleep timer", isPresented: $showSleepPicker) {
                ForEach([15, 30, 60], id: \.self) { minutes in
                    Button("\(minutes) minutes") { ttsManager.setSleep(minutes: minutes) }
                }
                Button("End of chapter") { ttsManager.sleepAfterChapter() }
                Button("Off") { ttsManager.setSleep(minutes: nil) }
            }
    }

    /// The reader itself: background, page content, toolbar, overlays.
    private var readerStack: some View {
        ZStack {
            // Background
            resolvedBackgroundColor.ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { toggleControls() }

            // Content
            if isLoading {
                LoadingView(message: "Loading chapter...")
            } else if let error = errorMessage {
                ContentUnavailableView {
                    Label("Couldn't load chapter", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try again") {
                        isLoading = true
                        startChapterLoad()
                    }
                    .appBorderedButtonStyle()
                }
            } else {
                ReaderContent(
                    htmlContent: htmlContent,
                    fontSize: fontSize,
                    lineHeight: lineHeight,
                    fontFamily: fontFamily,
                    horizontalPadding: horizontalPadding,
                    verticalPadding: verticalPadding,
                    backgroundColorHex: backgroundColorHex,
                    textColorHex: textColorHex,
                    bionicReading: bionicReading,
                    lineFocusEnabled: lineFocusEnabled,
                    lineFocusLines: lineFocusLines,
                    lineFocusDulling: lineFocusDulling,
                    showControls: chrome.isControl,
                    bridge: ttsBridge,
                    baseURL: baseURL,
                    characterSpacing: characterSpacing,
                    wordSpacing: wordSpacing,
                    grainIntensity: grainIntensity,
                    highlightColorHex: highlightColorHex,
                    highlightOpacity: highlightOpacity,
                    justifyText: justifyText,
                    onTap: { toggleControls(from: $0) },
                    onParagraphTap: { _ in }
                )
                .ignoresSafeArea(.all)
                .opacity(ttsBridge.isReady ? 1 : 0)
            }

            // The edge blur alone keeps text clear of the toolbar; the old
            // solid gradient band across the top is gone.
            chromeGlur

            // Brightness. A veil over the page only: the toolbar and the
            // settings sheet stay at full contrast so they are still usable
            // at the dimmest setting.
            Color.black
                .opacity(dimLevel * ReaderDim.maxVeil)
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            readerControls

            // Focus Status Indicator Overlay (visible when controls and TTS speaking overlay are hidden, and Line Focus mode is active)
            VStack(spacing: 8) {
                if !chrome.isControl && !isCurrentSpeech {
                    if lineFocusEnabled {
                        ReaderFocusIndicator()
                            .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    }
                    IncognitoIndicator()
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                }
                Spacer()
            }
            .ignoresSafeArea(.keyboard)
            .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: chrome)
            .allowsHitTesting(!chrome.isControl && !isCurrentSpeech)
            .padding(.top, 12)

        }
    }

    // Animation is scoped to the floating controls. WebKit never receives a
    // spring transaction, even if a tap arrives during a scroll or word seek.
    private var readerControls: some View {
        ZStack {
            ReaderToolbar(
                visible: chrome.isControl,
                origin: chromeOrigin,
                controlSpace: controlSpace,
                chapterName: currentChapterName,
                hasPrevious: hasPreviousChapter,
                hasNext: hasNextChapter,
                isPreparingTTS: isPreparingTTS,
                onDismiss: { dismiss() },
                onSettings: { openSettings(from: .settings) },
                onFind: {
                    #if os(iOS)
                    guard ttsBridge.isReady, let find = ttsBridge.webView?.findInteraction else { return }
                    setChrome(.focus)
                    find.presentFindNavigator(showingReplace: false)
                    #endif
                },
                canFind: ttsBridge.isReady && !isLoading && errorMessage == nil,
                onTTSStart: { isCurrentSpeech ? stopTTSPlayback() : startTTSPlayback(fromControl: true) },
                onPreviousChapter: navigateToPreviousChapter,
                onNextChapter: navigateToNextChapter,
                onChapterClick: { cancelNavigation(); showChapterList = true },
                onComments: commentSite != nil ? { showCommentsSheet = true } : nil,
                isListening: isCurrentSpeech
            )

            if chrome.isControl && isCurrentSpeech {
                ttsControlsOverlay
                    .transition(.readerChrome(from: chromeOrigin, top: false, reduceMotion: reduceMotion))
            }
        }
        .allowsHitTesting(chrome.isControl)
        .accessibilityHidden(!chrome.isControl)
        .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: chrome)
        .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: isCurrentSpeech)
    }

    /// The manga reader's edge blur, shown with the controls: text melts into
    /// the top and bottom of the screen instead of stopping at a hard line.
    /// Same light radius as the manga reader; it never intercepts taps or
    /// scrolls, and it fades out with the controls.
    private var chromeGlur: some View {
        VStack(spacing: 0) {
            GlurView(radius: 2, direction: .up)
                .frame(height: 140)
            Spacer(minLength: 0)
            GlurView(radius: 2, direction: .down)
                .frame(height: 140)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .opacity(chrome.isControl ? 1 : 0)
        .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: chrome)
    }

    private var settingsSheet: some View {
        ReaderSettings(
            fontSize: $fontSize,
            lineHeight: $lineHeight,
            fontFamily: $fontFamily,
            horizontalPadding: $horizontalPadding,
            verticalPadding: $verticalPadding,
            backgroundColorHex: $backgroundColorHex,
            textColorHex: $textColorHex,
            bionicReading: $bionicReading,
            lineFocusEnabled: $lineFocusEnabled,
            lineFocusLines: $lineFocusLines,
            lineFocusDulling: $lineFocusDulling,
            characterSpacing: $characterSpacing,
            wordSpacing: $wordSpacing,
            grainIntensity: $grainIntensity
        )
        // One height: Customize opens its own sheet for everything else.
        .appPresentationDetents([ReaderSettings.compactDetent])
        // The sheet draws its own close button and title, so the grabber would
        // only push that header down.
        .presentationDragIndicator(.hidden)
    }

    private var chapterListSheet: some View {
        ReaderChapterListSheet(
            entry: fetchEntry(),
            currentChapterPath: currentChapterPath,
            directory: directory,
            chapterPosition: chapterPosition,
            onSelectChapter: { chapter, page in
                showChapterList = false
                if let page {
                    selectDirectoryChapter(chapter, page: page)
                } else {
                    navigateToChapter(path: chapter.path, name: chapter.name, position: nil)
                }
            },
            onDismiss: { showChapterList = false }
        )
        .environment(\.coverTint, coverTint)
    }

    private var commentsSheet: some View {
        NovelFireCommentsView(chapterPath: currentChapterPath, backgroundColorHex: backgroundColorHex,
                             textColorHex: textColorHex, site: commentSite ?? .novelFire)
            .id(currentChapterPath)
    }

    private var audioDownloadsSheet: some View {
        BookAudioDownloadsView(
            bookId: audioBookId,
            bookTitle: fetchEntry()?.displayTitle ?? currentChapterName,
            sourceKey: sourceKey,
            entryURL: entryURL ?? "",
            chapters: audioChapterChoices,
            coverURL: displayCover,
            initialChapter: currentChapterPath
        )
        .environment(\.coverTint, coverTint)
    }

    // MARK: - TTS event handlers

    private func handleBridgeReady(_ ready: Bool) {
        guard ready else { return }
        ttsBridge.setSpeechMode(isCurrentSpeech)
        if isCurrentSpeech { ttsBridge.setActiveWord(displayedSpeechWord) }

        // A reload gives every paragraph its index again, so this is the
        // moment to repaint the saved highlights.
        refreshChapterHighlights()
        applyStoredHighlights()

        if let paragraph = pendingHighlightParagraph {
            pendingHighlightParagraph = nil
            ttsBridge.scrollToParagraph(paragraph)
            ttsBridge.flashParagraph(paragraph)
        } else if !isCurrentSpeech, let lastIndex = currentChapter?.paragraphIndex, lastIndex > 0 {
            ttsBridge.scrollToParagraph(lastIndex)
        }
        if startTTSWhenReady {
            startTTSWhenReady = false
            startTTSPlayback()
        }
    }

    private func handleBlockIndex(_ newIndex: Int?) {
        guard isCurrentSpeech, let newIndex else { return }
        if speechScrubTime == nil { ttsBridge.setActiveWord(ttsManager.currentWord) }

        // Save reading progress to database
        let total = ttsManager.totalBlocks
        guard let chapter = currentChapter, total > 0 else { return }
        let percent = Int(Double(newIndex + 1) / Double(total) * 100)
        libraryManager.recordReadingPosition(
            chapter: chapter,
            paragraphIndex: newIndex,
            percent: min(max(percent, 0), 100),
            context: modelContext
        )
    }

    private func handleSpeechChange(_ isSpeaking: Bool) {
        ttsBridge.setSpeechMode(isSpeaking)
        if isSpeaking {
            isPreparingTTS = false
            ttsBridge.setActiveWord(displayedSpeechWord)
        } else {
            speechScrubTime = nil
            ttsBridge.clearActive()
        }
    }

    private func handleManifestChange() {
        guard let manifest = ttsManager.manifest, manifest.bookId == audioBookId else { return }
        if currentChapterPath != manifest.chapterId || displayedAudioRevision != manifest.contentRevision {
            cancelNavigation()
            if currentChapterPath != manifest.chapterId { chapterPosition = nil }
            currentChapterPath = manifest.chapterId
            currentChapterName = manifest.title
            isLoading = true
            startChapterLoad()
        }
    }

    // MARK: - Highlights

    /// A color chosen from the native selection menu: replace any highlight it
    /// overlaps, then repaint the page.
    private func saveHighlight(_ request: ReaderHighlightRequest) {
        guard let color = request.readerColor else { return }
        let overlapping = chapterHighlights.filter {
            $0.paragraphIndex == request.paragraphIndex
                && $0.startOffset < request.endOffset
                && request.startOffset < $0.endOffset
        }
        for highlight in overlapping { modelContext.delete(highlight) }

        if !color.isClearSwatch {
            let entry = fetchEntry()
            let highlight = Highlight(
                text: request.text,
                color: color.rawValue,
                sourceKey: sourceKey,
                entryURL: entryURL,
                chapterURL: currentChapterPath,
                chapterName: currentChapterName,
                chapterNumber: currentChapter?.chapterNumber ?? -1,
                sourceOrder: currentChapter?.sourceOrder ?? chapterPosition ?? 0,
                paragraphIndex: request.paragraphIndex,
                startOffset: request.startOffset,
                endOffset: request.endOffset,
                bookTitle: entry?.displayTitle ?? currentChapterName,
                bookCoverURL: entry?.displayThumbnailURL
            )
            modelContext.insert(highlight)
        }
        try? modelContext.save()
        refreshChapterHighlights()
        applyStoredHighlights()
    }

    private func refreshChapterHighlights() {
        let chapterURL = currentChapterPath, book = entryURL, source = sourceKey
        let descriptor = FetchDescriptor<Highlight>(
            predicate: #Predicate { $0.chapterURL == chapterURL && $0.entryURL == book && $0.sourceKey == source },
            sortBy: [SortDescriptor(\.paragraphIndex), SortDescriptor(\.startOffset)]
        )
        chapterHighlights = (try? modelContext.fetch(descriptor)) ?? []
    }

    private func applyStoredHighlights() {
        let payload = chapterHighlights.compactMap { highlight -> ReaderStoredHighlight? in
            guard !highlight.color.isEmpty else { return nil }
            return ReaderStoredHighlight(
                paragraphIndex: highlight.paragraphIndex,
                startOffset: highlight.startOffset,
                endOffset: highlight.endOffset,
                color: highlight.color
            )
        }
        ttsBridge.applyHighlights(payload)
    }

    private var resolvedBackgroundColor: Color {
        if backgroundColorHex.isEmpty {
            return AppTheme.readerBackground
        }
        return Color(hex: backgroundColorHex) ?? AppTheme.readerBackground
    }

    private var currentChapter: Chapter? {
        guard let chapterIndex, cachedChapters.indices.contains(chapterIndex),
              cachedChapters[chapterIndex].url == currentChapterPath else { return nil }
        return cachedChapters[chapterIndex]
    }

    // MARK: - Navigation Helpers

    private func neighbouringChapter(_ offset: Int, refresh: Bool = false) -> Chapter? {
        guard currentChapter != nil, let chapterIndex else { return nil }
        if partialWithoutSource {
            return uniqueSavedNeighbor(position: cachedChapters[chapterIndex].sourceOrder,
                                       direction: offset, refresh: refresh)
        }
        let neighbour = chapterIndex + offset
        guard cachedChapters.indices.contains(neighbour) else { return nil }
        return cachedChapters[neighbour]
    }

    private func uniqueSavedNeighbor(position: Int, direction: Int, refresh: Bool) -> Chapter? {
        let positions: [Int: [String]]
        if refresh {
            guard let entryURL else { return nil }
            let key = sourceKey
            let (target, overflow) = position.addingReportingOverflow(direction)
            guard !overflow, target >= 0 else { return nil }
            // Check only the two actual ordinals in a fresh read context. A
            // background library refresh can have changed the saved rows since
            // the reader's initial snapshot, even while its current HTML stays.
            let predicate = #Predicate<Chapter> {
                $0.entry?.url == entryURL && $0.entry?.sourceKey == key
                    && ($0.sourceOrder == position || $0.sourceOrder == target)
            }
            let context = ModelContext(modelContext.container)
            guard let rows = try? context.fetch(FetchDescriptor(predicate: predicate)) else { return nil }
            positions = Dictionary(grouping: rows, by: \.sourceOrder).mapValues { $0.map(\.url) }
        } else {
            positions = storedPositions
        }
        guard let path = ChapterDirectoryStep.uniqueSavedNeighbor(path: currentChapterPath,
            position: position, direction: direction, storedPositions: positions) else { return nil }
        guard let chapter = cachedChapters.first(where: { $0.url == path }), !chapter.hidden else { return nil }
        return chapter
    }

    private var hasPreviousChapter: Bool { canNavigate(-1) }
    private var hasNextChapter: Bool { canNavigate(1) }

    private func canNavigate(_ offset: Int) -> Bool {
        guard navigationTask == nil, !isLoading else { return false }
        if directory != nil {
            guard let chapterPosition else { return false }
            let (target, overflow) = chapterPosition.addingReportingOverflow(offset)
            guard !overflow else { return false }
            // Unknown total for a partially saved book: allow a deliberate attempt.
            // Only an authoritative page response can say this is the last chapter.
            return target >= 0 && (directoryTotal.map { target < $0 } ?? true)
        }
        return neighbouringChapter(offset) != nil
    }

    private func navigateToPreviousChapter() { navigate(-1) }
    private func navigateToNextChapter() { navigate(1) }

    private func navigate(_ offset: Int) {
        guard canNavigate(offset) else { return }
        guard let directory, let position = chapterPosition else {
            if let chapter = neighbouringChapter(offset, refresh: true) {
                navigateToChapter(path: chapter.url, name: chapter.name, position: nil)
            }
            return
        }
        let target = position + offset
        let start = currentChapterPath
        performDirectoryNavigation { token in
            // Online navigation must follow the validated live directory. A
            // known offline connection can use a unique adjacent download
            // immediately without trying to initialise a remote session.
            if directoryTotal == nil, !NetworkMonitor.shared.isConnected() {
                await NetworkMonitor.shared.waitForPath()
                guard isCurrentNavigation(token, path: start) else { return }
                if !NetworkMonitor.shared.isConnected(),
                   let saved = uniqueSavedNeighbor(position: position, direction: offset, refresh: true), saved.isDownloaded {
                    navigateToChapter(path: saved.url, name: saved.name, position: target)
                    return
                }
            }
            do {
                let current = try await openPage(containing: position, directory: directory)
                let step = ChapterDirectoryStep.resolve(path: start, pageOffset: current.offset,
                                                        paths: current.chapters.map(\.url),
                                                        total: current.total, direction: offset)
                let next: Int
                switch step {
                case .stale:
                    throw SourceError.parseFailed("Chapter order changed. Choose a chapter from the directory.")
                case .end(let position):
                    guard isCurrentNavigation(token, path: start) else { return }
                    chapterPosition = position
                    directoryTotal = current.total
                    return
                case .chapter(let target):
                    next = target
                }
                let page = current.contains(next) ? current : try await directory.page(containing: next)
                guard isCurrentNavigation(token, path: start) else { return }
                try await persistDirectoryPage(page)
                guard isCurrentNavigation(token, path: start) else { return }
                let chapter = page.chapters[next - page.offset]
                directoryTotal = page.total
                navigateToChapter(path: chapter.url, name: chapter.name, position: next)
            } catch {
                guard isCurrentNavigation(token, path: start) else { return }
                // A network outage must not strand an already downloaded,
                // consecutive saved chapter. Do not use this recovery for a
                // changed/reordered directory or for a sparse gap.
                let unavailable = (error as? HTTPError)?.isRetryable == true || error is URLError
                if unavailable,
                   let saved = uniqueSavedNeighbor(position: position, direction: offset, refresh: true), saved.isDownloaded {
                    navigateToChapter(path: saved.url, name: saved.name, position: target)
                } else {
                    throw error
                }
            }
        }
    }

    private func selectDirectoryChapter(_ chapter: ChapterDisplay, page: SourceChapterPage) {
        let start = currentChapterPath
        performDirectoryNavigation { token in
            guard page.contains(chapter.position), page.chapters[chapter.position - page.offset].url == chapter.path else {
                throw SourceError.parseFailed("Chapter selection no longer matches the directory")
            }
            try await persistDirectoryPage(page)
            guard isCurrentNavigation(token, path: start) else { return }
            directoryTotal = page.total
            navigateToChapter(path: chapter.path, name: chapter.name, position: chapter.position)
        }
    }

    private func performDirectoryNavigation(_ work: @escaping @MainActor (UUID) async throws -> Void) {
        guard navigationTask == nil else { return }
        let token = UUID()
        navigationID = token
        let path = currentChapterPath
        navigationTask = Task { @MainActor in
            defer { if navigationID == token { navigationTask = nil } }
            do {
                try await work(token)
            } catch {
                if isCurrentNavigation(token, path: path) { directoryError = error.localizedDescription }
            }
        }
    }

    private func isCurrentNavigation(_ token: UUID, path: String) -> Bool {
        !Task.isCancelled && navigationID == token && currentChapterPath == path
    }

    private func cancelNavigation() {
        navigationTask?.cancel()
        navigationTask = nil
        navigationID = UUID()
    }

    private func openPage(containing position: Int, directory: ChapterDirectorySession) async throws -> SourceChapterPage {
        if await directory.totalCount() == nil {
            let opened = try await directory.open(newestFirst: !chaptersAscending, onDetails: { _ in })
            if opened.page.contains(position) { return opened.page }
        }
        return try await directory.page(containing: position)
    }

    private func prepareDirectory() async {
        let path = currentChapterPath
        primeDirectory(path: path)
        guard let directory else { return }
        let pages = await directory.loadedPages()
        let total = await directory.totalCount()
        guard !Task.isCancelled, currentChapterPath == path else { return }
        directoryTotal = total
        if let loaded = pages.first(where: { $0.chapters.contains(where: { $0.url == path }) }),
           let index = loaded.chapters.firstIndex(where: { $0.url == path }) {
            chapterPosition = loaded.offset + index
        } else if chapterPosition == nil {
            chapterPosition = storedChapter(path)?.sourceOrder
        }
    }

    private func primeDirectory(path: String) {
        // No network here: History/Library can open a partially stored book offline.
        guard directory == nil, let entryURL else { return }
        let entry = fetchEntry()
        // Complete saved books and imported books keep their existing local navigator.
        if let entry, entry.lastUpdate != nil || entry.isLocal { return }
        // A detached highlight can carry the absolute ordinal from an earlier reader.
        guard entry != nil || chapterPosition != nil else { return }
        guard let source = sourceManager.novelSource(forKey: sourceKey) else {
            partialWithoutSource = true
            return
        }
        if entry != nil, !(source is any PagedChapterSource) { return }
        let seed = SourceEntry(sourceKey: sourceKey, kind: .novel, url: entryURL,
                               title: entry?.title ?? currentChapterName, thumbnailURL: entry?.thumbnailURL)
        directory = ChapterDirectorySession(source: source, entry: seed)
        chapterPosition = storedChapter(path)?.sourceOrder ?? chapterPosition
    }

    /// Insert only a validated page into an already stored book. Never create
    /// phantom models for a browse-only reader or replace the complete list.
    private func persistDirectoryPage(_ page: SourceChapterPage) async throws {
        try Task.checkCancellation()
        guard let entry = fetchEntry(), !entry.isLocal else { return }
        let id = entry.persistentModelID
        libraryManager.flushProgress(context: modelContext)
        let merger = LibraryUpdateMerger(container: modelContext.container)
        try await merger.updatePage(id: id, page: page)
        try Task.checkCancellation()
        // Newly inserted chapters must be resolved in this context before
        // history, progress and bookmarking can refer to them.
        cachedChapters = []
        storedPositions = [:]
        chapterIndex = nil
        loadStoredChapters(path: currentChapterPath)
    }

    private func navigateToChapter(path: String, name: String, position: Int?) {
        libraryManager.flushProgress(context: modelContext)
        ttsManager.stop()
        chapterPosition = position
        currentChapterPath = path
        currentChapterName = name
        isLoading = true
        startChapterLoad()
    }

    private func startChapterLoad() {
        chapterTask?.cancel()
        chapterLoadID = UUID()
        chapterTask = Task { await loadChapter() }
    }

    private func storedChapter(_ path: String) -> Chapter? {
        guard let entryURL else { return nil }
        let key = sourceKey
        let predicate = #Predicate<Chapter> { $0.entry?.url == entryURL && $0.entry?.sourceKey == key && $0.url == path }
        var descriptor = FetchDescriptor<Chapter>(predicate: predicate)
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    private func loadStoredChapters(path: String) {
        if cachedChapters.isEmpty, let entryURL {
            let key = sourceKey
            let predicate = #Predicate<Chapter> { $0.entry?.url == entryURL && $0.entry?.sourceKey == key }
            var descriptor = FetchDescriptor<Chapter>(predicate: predicate, sortBy: [SortDescriptor(\.sourceOrder)])
            descriptor.relationshipKeyPathsForPrefetching = []
            if let fetched = try? modelContext.fetch(descriptor) {
                storedPositions = Dictionary(grouping: fetched, by: \.sourceOrder).mapValues { $0.map(\.url) }
                // Hidden chapters are excluded from complete/offline navigation.
                cachedChapters = ChapterOrder.oldestFirst(fetched.filter { !$0.hidden || $0.url == path })
            }
        }
        chapterIndex = cachedChapters.firstIndex { $0.url == path }
    }

    // MARK: - Data Loading

    private func loadChapter() async {
        let loadID = UUID(); chapterLoadID = loadID
        let requestedPath = currentChapterPath
        errorMessage = nil
        ttsBridge.contentDidChange()
        displayedAudioRevision = nil
        primeDirectory(path: requestedPath)
        loadStoredChapters(path: requestedPath)
        if let manifest = ttsManager.manifest, manifest.bookId == audioBookId, manifest.chapterId == currentChapterPath {
            htmlContent = TTSBookIdentity.html(blocks: manifest.blocks)
            displayedAudioRevision = manifest.contentRevision
            baseURL = nil; isLoading = false
            return
        }

        // Everything else the reader can show without the network — a
        // downloaded chapter, an imported book's file, a chapter saved by a TTS
        // download — is disk and JSON work, so it happens off the main actor.
        // Opening a chapter used to read the file, `stat` every page of the
        // manifest and build the HTML on the main thread, before the first line
        // could paint.
        let selected = audioLibrary.selectedVoice(bookId: audioBookId, chapterId: currentChapterPath)
        let recordID = audioLibrary.downloaded(bookId: audioBookId, chapterId: currentChapterPath, voiceId: selected)?.id
            ?? audioLibrary.downloaded(bookId: audioBookId, chapterId: currentChapterPath)?.id
        let offline = await Self.loadOfflineChapter(
            sourceKey: sourceKey,
            entryURL: entryURL,
            chapterURL: requestedPath,
            audioBookId: audioBookId,
            audioRecordID: recordID
        )
        guard !Task.isCancelled, chapterLoadID == loadID, currentChapterPath == requestedPath else { return }

        switch offline {
        case .html(let html, let base, let revision, let recordsHistory):
            htmlContent = html
            baseURL = base
            displayedAudioRevision = revision
            isLoading = false
            if recordsHistory, let entry = fetchEntry(),
               let chapter = currentChapter {
                libraryManager.recordHistory(entry: entry, chapter: chapter, context: modelContext)
            }
            return
        case .problem(let message):
            errorMessage = message
            isLoading = false
            return
        case .none:
            break
        }

        guard let source = sourceManager.novelSource(forKey: sourceKey) else {
            errorMessage = "Source not available. Reinstall the extension and try again."
            isLoading = false
            return
        }

        do {
            let parsed = try await source.chapterHTML(
                SourceChapter(url: requestedPath, name: currentChapterName)
            )
            guard !Task.isCancelled, chapterLoadID == loadID, currentChapterPath == requestedPath else { return }
            htmlContent = parsed
            baseURL = nil
            isLoading = false

            // Record reading history
            if let entry = fetchEntry(),
               let chapter = currentChapter {
                libraryManager.recordHistory(entry: entry, chapter: chapter, context: modelContext)
            }

        } catch {
            guard !Task.isCancelled, chapterLoadID == loadID, currentChapterPath == requestedPath else { return }
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    // MARK: - Offline copies

    /// Read whatever copy of a chapter is already on disk.
    ///
    /// Off the main actor on purpose: a TTS manifest is a JSON decode plus a
    /// `stat` per page, a local chapter is a whole file read, and the HTML that
    /// goes to the web view is built from it. None of that belongs between a
    /// tap and the first painted line.
    ///
    /// The order is the reader's preference: a downloaded audio rendition (its
    /// blocks are the chapter's text), then a chapter text saved by a TTS
    /// download, then a chapter downloaded for offline reading, then an
    /// imported book's own file.
    @concurrent
    private nonisolated static func loadOfflineChapter(
        sourceKey: String,
        entryURL: String?,
        chapterURL: String,
        audioBookId: String,
        audioRecordID: String?
    ) async -> OfflineChapterLoad {
        if let audioRecordID, let manifest = TTSStorage.readManifest(audioRecordID) {
            return .html(TTSBookIdentity.html(blocks: manifest.blocks), baseURL: nil,
                         audioRevision: manifest.contentRevision, recordsHistory: false)
        }
        if let text = TTSStorage.readChapterText(bookId: audioBookId, chapterId: chapterURL) {
            return .html(TTSBookIdentity.html(blocks: text.blocks), baseURL: nil,
                         audioRevision: text.contentRevision, recordsHistory: false)
        }
        guard let entryURL else { return .none }

        if let html = OfflineChapters.novel(sourceKey: sourceKey, entryURL: entryURL, chapterURL: chapterURL) {
            return .html(html, baseURL: nil, audioRevision: nil, recordsHistory: true)
        }

        // An imported book keeps one file per chapter in the book's folder.
        guard sourceKey == SourceKey.local else { return .none }
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let novelId = entryURL.replacingOccurrences(of: "local://", with: "")
        let file = documents
            .appendingPathComponent("LocalNovels")
            .appendingPathComponent(novelId)
            .appendingPathComponent(chapterURL)
        guard FileManager.default.fileExists(atPath: file.path) else {
            return .problem("Chapter file not found: \(chapterURL)")
        }
        do {
            return .html(try EPUBBookImport.chapterText(at: file),
                         baseURL: file.deletingLastPathComponent(),
                         audioRevision: nil, recordsHistory: true)
        } catch {
            return .problem("Failed to load local chapter: \(error.localizedDescription)")
        }
    }

    private var audioBookId: String { TTSBookIdentity.make(pluginId: sourceKey, novelPath: entryURL ?? currentChapterPath) }
    private var isCurrentSpeech: Bool { isCurrentSpeechActive }

    private func updateSpeechState() {
        let active = ttsManager.isSpeaking && ttsManager.manifest?.bookId == audioBookId && ttsManager.manifest?.chapterId == currentChapterPath
        if isCurrentSpeechActive != active {
            chromeOrigin = nil
            if !active { narrationOriginChapter = nil }
            isCurrentSpeechActive = active
            handleSpeechChange(active)
        }
    }

    private var audioChapterChoices: [TTSChapterChoice] {
        if cachedChapters.isEmpty { return [.init(path: currentChapterPath, title: currentChapterName, position: 0)] }
        return cachedChapters.map { .init(path: $0.url, title: $0.name, position: $0.sourceOrder) }
    }
    private func toggleTTSPlayback() {
        if isCurrentSpeech { ttsManager.togglePause() } else { startTTSPlayback() }
    }
    private func startTTSPlayback(from startIndex: Int? = nil, fromControl: Bool = false) {
        let voice = audioLibrary.selectedVoice(bookId: audioBookId, chapterId: currentChapterPath)
        guard let record = audioLibrary.downloaded(bookId: audioBookId, chapterId: currentChapterPath, voiceId: voice) ?? audioLibrary.downloads(bookId: audioBookId, chapterId: currentChapterPath).first(where: { $0.rendition.voiceId == voice && $0.rendition.completedChunks > 0 }) else {
            sheetOrigin = fromControl ? .narration : nil
            showAudioDownloads = true
            return
        }
        narrationOriginChapter = fromControl ? currentChapterPath : nil
        ttsManager.attachCover(url: fetchEntry()?.displayThumbnailURL, bookId: audioBookId)
        if record.isAvailable { ttsManager.play(renditionID: record.id, paragraph: startIndex) }
        else { ttsManager.playAvailable(record) }
        ttsBridge.setSpeechMode(true)
        ttsBridge.resumeFollowing()
        isPreparingTTS = false
        updateSpeechState()
    }
    private func stopTTSPlayback() {
        ttsManager.stop(); ttsBridge.setSpeechMode(false); ttsBridge.clearActive()
        updateSpeechState()
    }
    private func updateSpeed(_ newSpeed: Double) { ttsSpeed = newSpeed; ttsManager.setRate(newSpeed) }
    private var displayedSpeechWord: TTSWordTiming? {
        if let speechScrubTime { return ttsManager.manifest?.word(at: speechScrubTime) }
        return ttsManager.currentWord
    }
    private var ttsControlsOverlay: some View {
        ReaderTTSControlsHost(
            ttsBridge: ttsBridge,
            controlSpace: controlSpace,
            matchTransport: narrationOriginChapter == currentChapterPath,
            ttsVoiceId: ttsVoiceId,
            onSettings: { openSettings(from: .playerSettings) },
            onRate: { showSpeedPicker = true },
            onVoice: { sheetOrigin = .voice; showAudioDownloads = true },
            onBookmark: { if let chapter = currentChapter { chapter.bookmark.toggle(); try? modelContext.save() } },
            onSleep: { showSleepPicker = true },
            onScrub: { time in
                let wasScrubbing = speechScrubTime != nil
                speechScrubTime = time
                if time != nil && !wasScrubbing { ttsBridge.resumeFollowing() }
                ttsBridge.setActiveWord(displayedSpeechWord)
            }
        )
    }

}

/// Hosts TTS playback controls as an isolated `@ObservedObject` consumer of
/// `ReaderTTSManager`, so high-frequency `elapsed` updates (20 Hz) re-render
/// only this control bar rather than the entire `ReaderView` and its `WKWebView`.
private struct ReaderTTSControlsHost: View {
    @ObservedObject private var ttsManager = ReaderTTSManager.shared
    @ObservedObject private var audioLibrary = TTSOfflineLibrary.shared
    @ObservedObject var ttsBridge: ReaderContentBridge

    let controlSpace: Namespace.ID
    let matchTransport: Bool
    let ttsVoiceId: String
    let onSettings: () -> Void
    let onRate: () -> Void
    let onVoice: () -> Void
    let onBookmark: () -> Void
    let onSleep: () -> Void
    let onScrub: (Double?) -> Void

    var body: some View {
        TTSPlaybackControls(
            controlSpace: controlSpace,
            matchTransport: matchTransport,
            isPlaying: !ttsManager.isPaused,
            isBuffering: ttsManager.isBuffering,
            elapsed: ttsManager.elapsed,
            duration: ttsManager.duration,
            rate: ttsManager.rate,
            voiceId: ttsManager.manifest?.voiceId ?? ttsVoiceId,
            voiceName: audioLibrary.voices.first { $0.id == (ttsManager.manifest?.voiceId ?? ttsVoiceId) }?.name ?? ttsManager.manifest?.voiceName ?? "Breeze",
            isFollowing: ttsBridge.isFollowing,
            sleepTimerLabel: ttsManager.sleepTimerLabel,
            playbackStatus: ttsManager.playbackStatus,
            onSettings: onSettings,
            onPlayPause: { ttsManager.togglePause() },
            onSkipBack: { ttsManager.skip(-15) },
            onSkipForward: { ttsManager.skip(30) },
            onRate: onRate,
            onVoice: onVoice,
            onBookmark: onBookmark,
            onSleep: onSleep,
            onFollow: { ttsBridge.resumeFollowing() },
            onSeek: { ttsManager.seek(to: $0); ttsBridge.resumeFollowing() },
            onScrub: onScrub
        )
    }
}

// MARK: - Focus Indicator View Overlay
struct ReaderFocusIndicator: View {    @ObservedObject var focusManager = FocusModeManager.shared
    @State private var showLabel = false
    /// The old version held a `Timer` and mutated `@State` from its closure. The
    /// timer outlived the view, so it kept writing to a `@State` that was no
    /// longer installed — a SwiftUI runtime fault, not a compile error. A
    /// cancellable task is torn down with the view instead.
    @State private var hideTask: Task<Void, Never>? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let activeType = focusManager.currentFocusType

        Group {
            if activeType != .none {
                VStack(spacing: 8) {
                    Button {
                        withAnimation(AppMotion.gentle(reduceMotion: reduceMotion)) {
                            showLabel = true
                        }
                        hideTask?.cancel()
                        hideTask = Task {
                            try? await Task.sleep(for: .seconds(4))
                            guard !Task.isCancelled else { return }
                            withAnimation(AppMotion.gentle(reduceMotion: reduceMotion)) {
                                showLabel = false
                            }
                        }
                    } label: {
                        if showLabel {
                            AppLabel(activeType.displayName, systemName: activeType.iconName, size: 17, relativeTo: .body)
                        } else {
                            AppLabel(activeType.displayName, systemName: activeType.iconName, size: 17, relativeTo: .body)
                                .labelStyle(.iconOnly)
                        }
                    }
                    .appGlassButtonStyle()
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .font(.caption2.weight(.bold))
                    .accessibilityLabel("Focus mode: \(activeType.displayName)")

                    // If label is shown, offer a small manual override selector
                    if showLabel {
                        Button("Change Focus") { cycleOverride() }
                            .appGlassButtonStyle()
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                            .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    }
                }
            }
        }
        .onAppear { focusManager.updateFocusStatus() }
        .onDisappear {
            hideTask?.cancel()
            hideTask = nil
        }
    }

    private func cycleOverride() {
        let options = ["auto", "dnd", "work", "sleep", "none"]
        if let index = options.firstIndex(of: focusManager.overrideType) {
            let nextIndex = (index + 1) % options.count
            withAnimation(AppMotion.gentle(reduceMotion: reduceMotion)) {
                focusManager.overrideType = options[nextIndex]
                focusManager.updateFocusStatus()
            }
        }
    }
}

// MARK: - Offline copies

/// What the reader found on disk for a chapter, as a plain value so it can come
/// back from the loading task.
enum OfflineChapterLoad: Sendable {
    /// The chapter's HTML, the base URL its relative links resolve against,
    /// the audio revision it belongs to (nil for text), and whether opening it
    /// should be recorded in history — a TTS chapter is already in it.
    case html(String, baseURL: URL?, audioRevision: String?, recordsHistory: Bool)
    /// A local book's file is gone or unreadable, with the message to show.
    case problem(String)
    /// Nothing on disk; the reader fetches from the source.
    case none
}

// MARK: - Incognito Indicator

/// Marks a session that is not being recorded.
///
/// Shown with the chrome hidden, in the same slot as the Focus indicator, so
/// incognito cannot be on without something on screen saying so. The History
/// toolbar carries the same marker while the controls are visible.
struct IncognitoIndicator: View {
    var body: some View {
        if IncognitoMode.shared.isOn {
            AppLabel("Incognito", systemName: "eye.slash.fill", size: 11, relativeTo: .caption2)
                .labelStyle(.iconOnly)
                .font(.caption2.weight(.bold))
                .foregroundStyle(AppTheme.warning)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .appGlassEffect(.regular, in: .capsule)
                .accessibilityLabel("Incognito, nothing is being recorded")
        }
    }
}
