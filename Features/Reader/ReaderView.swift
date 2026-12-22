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
    @State private var chrome: ReaderChromeState = .control
    @State private var showSettings = false
    @State private var showChapterList = false
    @State private var startTTSWhenReady = false
    @State private var errorMessage: String?
    @State private var isPreparingTTS = false
    @State private var cachedChapters: [Chapter] = []
    
    // NovelFire / NovelPhoenix Comments State (same backend, different host)
    @State private var novelfirePostId = ""
    @State private var novelfireChapterId = ""
    @State private var novelfireCsrfToken = ""
    @State private var commentsHtml = ""
    @State private var nextCursor: String? = nil
    @State private var hasMoreComments = false
    @State private var showLoginSheet = false
    @State private var showCommentsSheet = false
    @State private var commentsTask: Task<Void, Never>?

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

    @ObservedObject private var focusManager = FocusModeManager.shared

    init(
        chapterPath: String,
        chapterName: String,
        sourceKey: String,
        entryURL: String?,
        highlightParagraph: Int? = nil
    ) {
        self._currentChapterPath = State(initialValue: chapterPath)
        self._currentChapterName = State(initialValue: chapterName)
        self._pendingHighlightParagraph = State(initialValue: highlightParagraph)
        self.sourceKey = sourceKey
        self.entryURL = entryURL
    }

    private func toggleControls() {
        setChrome(chrome.toggled)
    }

    private func openSettings() {
        showSettings = true
    }

    /// Single tap moves between the two states: focus shows the page, control
    /// shows every action.
    private func setChrome(_ state: ReaderChromeState) {
        guard chrome != state else { return }
        withAnimation(AppMotion.gentle(reduceMotion: reduceMotion)) { chrome = state }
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

    var body: some View {
        presentation
            .task {
                displayCover = fetchEntry()?.displayThumbnailURL
                await loadChapter()
                updateSpeechState()
            }
            // The sheets draw the book's atmosphere; extract its colour once
            // per cover instead of per redraw, exactly as the manga reader does.
            .task(id: tintDetails ? (displayCover ?? "") : "") {
                let result = tintDetails ? await CoverTint.color(for: displayCover) : nil
                guard !Task.isCancelled else { return }
                coverTint = result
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
                commentsTask?.cancel()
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
                guard !showSettings, !showChapterList, !showLoginSheet, !showCommentsSheet, !showAudioDownloads else { return }
                dismiss()
            })
            .onChange(of: chrome) { _, state in ttsBridge.setControlsVisible(state.isControl) }
            .appSheet(isPresented: $showSettings, systemBackground: true) { settingsSheet }
            .fullScreenCover(isPresented: $showChapterList) { chapterListSheet }
            .appSheet(isPresented: $showLoginSheet) { loginSheet }
            .appSheet(isPresented: $showCommentsSheet) { commentsSheet }
            .appSheet(isPresented: $showAudioDownloads) { audioDownloadsSheet }
            .alert("Narration", isPresented: narrationAlert) {
                Button("OK", role: .cancel) {
                    ttsErrorMessage = nil
                    ttsManager.errorMessage = nil
                }
            } message: { Text(ttsErrorMessage ?? "") }
            .onReceive(ttsBridge.paragraphScrollPublisher) { position in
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
                ContentUnavailableView(
                    "Couldn't load chapter",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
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
                    commentsHtml: "",
                    hasMoreComments: false,
                    onTap: { toggleControls() },
                    onParagraphTap: { _ in },
                    onLoadMoreComments: nil,
                    onLikeComment: nil,
                    onDislikeComment: nil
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

            // Reading and listening share the same top navigation.
            ReaderToolbar(
                chapterName: currentChapterName,
                hasPrevious: hasPreviousChapter,
                hasNext: hasNextChapter,
                isPreparingTTS: isPreparingTTS,
                onDismiss: { dismiss() },
                onSettings: openSettings,
                onTTSStart: { isCurrentSpeech ? stopTTSPlayback() : startTTSPlayback() },
                onPreviousChapter: navigateToPreviousChapter,
                onNextChapter: navigateToNextChapter,
                onChapterClick: { showChapterList = true },
                onComments: commentSite != nil ? { showCommentsSheet = true } : nil,
                isListening: isCurrentSpeech
            )
            .appUnblurVisibility(chrome.isControl, edge: .top)
            .opacity(chrome.isControl ? 1.0 : 0.0)
            .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: chrome)
            .allowsHitTesting(chrome.isControl)
            .accessibilityHidden(!chrome.isControl)

            // TTS Controls Overlay (visible when isCurrentSpeech is true)
            ttsControlsOverlay
                .appUnblurVisibility(isCurrentSpeech && chrome.isControl)
                .opacity(isCurrentSpeech && chrome.isControl ? 1.0 : 0.0)
                .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: chrome)
                .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: isCurrentSpeech)
                .allowsHitTesting(isCurrentSpeech && chrome.isControl)
                .accessibilityHidden(!isCurrentSpeech || !chrome.isControl)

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
            .allowsHitTesting(!chrome.isControl && !isCurrentSpeech)
            .padding(.top, 12)

        }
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
            onSelectChapter: { chapter in
                showChapterList = false
                navigateToChapter(chapter)
            },
            onDismiss: { showChapterList = false }
        )
        .environment(\.coverTint, coverTint)
    }

    private var loginSheet: some View {
        NovelFireLoginView(onLoginSuccess: {
            loadNovelFireComments()
        }, site: commentSite ?? .novelFire)
    }

    private var commentsSheet: some View {
        NovelFireCommentsView(
            postId: novelfirePostId,
            chapterId: novelfireChapterId,
            csrfToken: novelfireCsrfToken,
            initialCommentsHtml: commentsHtml,
            initialNextCursor: nextCursor,
            initialHasMore: hasMoreComments,
            chapterPath: currentChapterPath,
            backgroundColorHex: backgroundColorHex,
            textColorHex: textColorHex,
            site: commentSite ?? .novelFire
        )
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
            currentChapterPath = manifest.chapterId
            currentChapterName = manifest.title
            isLoading = true
            Task { await loadChapter() }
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
                sourceOrder: currentChapter?.sourceOrder ?? 0,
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
        let chapterURL = currentChapterPath
        let descriptor = FetchDescriptor<Highlight>(
            predicate: #Predicate { $0.chapterURL == chapterURL },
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
        cachedChapters.first(where: { $0.url == currentChapterPath })
    }

    // MARK: - Navigation Helpers

    private var sortedChapters: [Chapter] {
        cachedChapters
    }

    private var hasPreviousChapter: Bool {
        guard entryURL != nil,
            let currentIndex = sortedChapters.firstIndex(where: { $0.url == currentChapterPath })
        else { return false }
        return currentIndex > 0
    }

    private var hasNextChapter: Bool {
        guard entryURL != nil,
            let currentIndex = sortedChapters.firstIndex(where: { $0.url == currentChapterPath })
        else { return false }
        return currentIndex < sortedChapters.count - 1
    }

    private func navigateToPreviousChapter() {
        ttsManager.stop()
        guard
            let currentIndex = sortedChapters.firstIndex(where: { $0.url == currentChapterPath }),
            currentIndex > 0
        else { return }
        let prevChapter = sortedChapters[currentIndex - 1]
        currentChapterPath = prevChapter.url
        currentChapterName = prevChapter.name
        isLoading = true
        Task {
            await loadChapter()
        }
    }

    private func navigateToNextChapter() {
        ttsManager.stop()
        guard
            let currentIndex = sortedChapters.firstIndex(where: { $0.url == currentChapterPath }),
            currentIndex < sortedChapters.count - 1
        else { return }
        let nextChapter = sortedChapters[currentIndex + 1]
        currentChapterPath = nextChapter.url
        currentChapterName = nextChapter.name
        isLoading = true
        Task {
            await loadChapter()
        }
    }

    private func navigateToChapter(_ chapter: Chapter) {
        ttsManager.stop()
        currentChapterPath = chapter.url
        currentChapterName = chapter.name
        isLoading = true
        Task {
            await loadChapter()
        }
    }

    // MARK: - Data Loading

    private func loadChapter() async {
        let loadID = UUID(); chapterLoadID = loadID
        let requestedPath = currentChapterPath
        errorMessage = nil
        ttsBridge.contentDidChange()
        displayedAudioRevision = nil
        if cachedChapters.isEmpty, let entryURL {
            let key = sourceKey
            let predicate = #Predicate<Chapter> { $0.entry?.url == entryURL && $0.entry?.sourceKey == key }
            var descriptor = FetchDescriptor<Chapter>(predicate: predicate, sortBy: [SortDescriptor(\.sourceOrder)])
            descriptor.relationshipKeyPathsForPrefetching = []
            if let fetched = try? modelContext.fetch(descriptor) {
                // Reading order, oldest first: previous/next follow the chapter
                // list, not the source's array. Hidden chapters do not exist for
                // previous/next, except the one that is open.
                self.cachedChapters = ChapterOrder.oldestFirst(
                    fetched.filter { !$0.hidden || $0.url == requestedPath }
                )
            }
        }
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
        guard chapterLoadID == loadID, currentChapterPath == requestedPath else { return }

        switch offline {
        case .html(let html, let base, let revision, let recordsHistory):
            htmlContent = html
            baseURL = base
            displayedAudioRevision = revision
            isLoading = false
            if recordsHistory, let entry = fetchEntry(),
               let chapter = entry.chapters.first(where: { $0.url == requestedPath }) {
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
            guard chapterLoadID == loadID, currentChapterPath == requestedPath else { return }
            htmlContent = parsed
            baseURL = nil
            isLoading = false

            // Record reading history
            if let entry = fetchEntry(),
               let chapter = cachedChapters.first(where: { $0.url == currentChapterPath }) {
                libraryManager.recordHistory(entry: entry, chapter: chapter, context: modelContext)
            }

            // Fetch NovelFire / NovelPhoenix comments asynchronously
            if commentSite != nil {
                loadNovelFireComments()
            }
        } catch {
            guard chapterLoadID == loadID else { return }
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
            return .html(try String(contentsOf: file, encoding: .utf8),
                         baseURL: file.deletingLastPathComponent(),
                         audioRevision: nil, recordsHistory: true)
        } catch {
            return .problem("Failed to load local chapter: \(error.localizedDescription)")
        }
    }

    private func loadNovelFireComments() {
        guard let site = commentSite else { return }
        // Cancel any in-flight fetch from a previous chapter so a slow
        // response can't overwrite the current chapter's comments.
        commentsTask?.cancel()
        self.novelfirePostId = ""
        self.novelfireChapterId = ""
        self.novelfireCsrfToken = ""
        self.commentsHtml = ""
        self.nextCursor = nil
        self.hasMoreComments = false

        commentsTask = Task {
            do {
                let meta = try await NovelFireCommentsService.shared.fetchChapterMetadata(chapterPath: currentChapterPath, site: site)
                guard !Task.isCancelled else { return }
                self.novelfirePostId = meta.postId
                self.novelfireChapterId = meta.chapterId
                self.novelfireCsrfToken = meta.csrfToken

                let response = try await NovelFireCommentsService.shared.fetchComments(postId: meta.postId, chapterId: meta.chapterId, site: site)
                guard !Task.isCancelled else { return }
                self.commentsHtml = response.html
                self.nextCursor = response.next_cursor
                self.hasMoreComments = response.has_more_pages
            } catch is CancellationError {
                // Superseded by a newer chapter — ignore.
            } catch {
                #if DEBUG
                print("⚠️ Failed to load \(site.displayName) comments: \(error.localizedDescription)")
                #endif
            }
        }
    }

    private func loadMoreComments() {
        guard let site = commentSite,
              !novelfirePostId.isEmpty && !novelfireChapterId.isEmpty,
              let cursor = nextCursor else { return }
        Task {
            do {
                let response = try await NovelFireCommentsService.shared.fetchComments(
                    postId: novelfirePostId,
                    chapterId: novelfireChapterId,
                    cursor: cursor,
                    site: site
                )
                self.commentsHtml += response.html
                self.nextCursor = response.next_cursor
                self.hasMoreComments = response.has_more_pages

                // Append comments via JS to prevent losing scroll position.
                // JSON-encode the fragment so quotes/newlines/emoji survive.
                let encoded: String = {
                    if let data = try? JSONEncoder().encode(response.html),
                       let s = String(data: data, encoding: .utf8) { return s }
                    return "\"\""
                }()
                let js = "window.appendComments(\(encoded), \(response.has_more_pages ? "true" : "false"));"
                _ = try? await ttsBridge.webView?.evaluateJavaScript(js)
            } catch {
                #if DEBUG
                print("⚠️ Failed to load more comments: \(error)")
                #endif
            }
        }
    }

    private func handleLikeComment(commentId: String) {
        handleCommentAction(commentId: commentId, isLike: true)
    }

    private func handleDislikeComment(commentId: String) {
        handleCommentAction(commentId: commentId, isLike: false)
    }

    private func handleCommentAction(commentId: String, isLike: Bool) {
        guard let site = commentSite else { return }
        if !NovelFireCommentsService.shared.hasSession(for: site) {
            self.showLoginSheet = true
            return
        }

        let csrf = self.novelfireCsrfToken
        let referer = site.referer(chapterPath: currentChapterPath)

        Task {
            do {
                let response: NovelFireCommentsService.ActionResponse
                if isLike {
                    response = try await NovelFireCommentsService.shared.likeComment(commentId: commentId, csrfToken: csrf, referer: referer, site: site)
                } else {
                    response = try await NovelFireCommentsService.shared.dislikeComment(commentId: commentId, csrfToken: csrf, referer: referer, site: site)
                }

                // Success! Update WebView UI
                let js = "window.updateCommentLikes(\"\(commentId)\", \(response.likes), \(response.dislikes), \(isLike ? "true" : "false"));"
                _ = try? await ttsBridge.webView?.evaluateJavaScript(js)
            } catch {
                #if DEBUG
                print("⚠️ Comment action failed: \(error)")
                #endif
                if (error as NSError).code == 419 {
                    do {
                        let meta = try await NovelFireCommentsService.shared.fetchChapterMetadata(chapterPath: currentChapterPath, site: site, forceRefresh: true)
                        self.novelfireCsrfToken = meta.csrfToken
                        let js = "alert('Session refreshed. Please try liking/disliking again.');"
                        _ = try? await ttsBridge.webView?.evaluateJavaScript(js)
                    } catch {
                        #if DEBUG
                        print("⚠️ Failed to refresh CSRF token: \(error)")
                        #endif
                    }
                }
            }
        }
    }

    private var audioBookId: String { TTSBookIdentity.make(pluginId: sourceKey, novelPath: entryURL ?? currentChapterPath) }
    private var isCurrentSpeech: Bool { isCurrentSpeechActive }

    private func updateSpeechState() {
        let active = ttsManager.isSpeaking && ttsManager.manifest?.bookId == audioBookId && ttsManager.manifest?.chapterId == currentChapterPath
        if isCurrentSpeechActive != active {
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
    private func startTTSPlayback(from startIndex: Int? = nil) {
        let voice = audioLibrary.selectedVoice(bookId: audioBookId, chapterId: currentChapterPath)
        guard let record = audioLibrary.downloaded(bookId: audioBookId, chapterId: currentChapterPath, voiceId: voice) ?? audioLibrary.downloads(bookId: audioBookId, chapterId: currentChapterPath).first(where: { $0.rendition.voiceId == voice && $0.rendition.completedChunks > 0 }) else {
            showAudioDownloads = true
            return
        }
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
            ttsVoiceId: ttsVoiceId,
            onSettings: openSettings,
            onRate: { showSpeedPicker = true },
            onVoice: { showAudioDownloads = true },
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

    let ttsVoiceId: String
    let onSettings: () -> Void
    let onRate: () -> Void
    let onVoice: () -> Void
    let onBookmark: () -> Void
    let onSleep: () -> Void
    let onScrub: (Double?) -> Void

    var body: some View {
        TTSPlaybackControls(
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
