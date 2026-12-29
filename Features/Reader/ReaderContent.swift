// ReaderContent.swift
// WKWebView-based HTML rendering with configurable reader styles.

import SwiftUI
import WebKit
import os

private let readerLog = Logger(subsystem: "com.lnreader", category: "reader")

#if os(iOS)
    struct ReaderContent: UIViewRepresentable, Equatable {
        let htmlContent: String
        var chapterHeading: String = ""
        let fontSize: Double
        let lineHeight: Double
        let fontFamily: String
        let horizontalPadding: Double
        let verticalPadding: Double
        let backgroundColorHex: String
        let textColorHex: String
        let bionicReading: Bool
        let lineFocusEnabled: Bool
        let lineFocusLines: Int
        let lineFocusDulling: String
        let showControls: Bool
        let bridge: ReaderContentBridge
        let baseURL: URL?
        let characterSpacing: Double
        let wordSpacing: Double
        let grainIntensity: Double
        let highlightColorHex: String
        let highlightOpacity: Double
        let justifyText: Bool
        var onTap: ((ReaderChromeOrigin?) -> Void)? = nil
        var onParagraphTap: ((Int) -> Void)? = nil

        class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, WKUIDelegate {
            var parent: ReaderContent?
            var onTap: ((ReaderChromeOrigin?) -> Void)?
            var onParagraphTap: ((Int) -> Void)?
            weak var bridge: ReaderContentBridge?
            
            var loadedHtmlContent: String?
            var loadedHeading: String?
            var loadedFontSize: Double?
            var loadedLineHeight: Double?
            var loadedFontFamily: String?
            var loadedHorizontalPadding: Double?
            var loadedVerticalPadding: Double?
            var loadedBackgroundColorHex: String?
            var loadedTextColorHex: String?
            var loadedBionicReading: Bool?
            var loadedLineFocusEnabled: Bool?
            var loadedLineFocusLines: Int?
            var loadedLineFocusDulling: String?
            var loadedShowControls: Bool?
            var loadedCharacterSpacing: Double?
            var loadedWordSpacing: Double?
            var loadedGrainIntensity: Double?
            var loadedHighlightColorHex: String?
            var loadedHighlightOpacity: Double?
            var loadedJustifyText: Bool?

            private var scrollObservation: NSKeyValueObservation?
            private var speedometer = ScrollSpeedometer()
            private var detents = ScrollDetents()
            private var edgeBump = ScrollEdgeBump()

            init(onTap: ((ReaderChromeOrigin?) -> Void)?, bridge: ReaderContentBridge?) {
                self.onTap = onTap
                self.bridge = bridge
            }

            /// The web view keeps its scroll view's delegate for itself, so the
            /// offset is watched instead.
            func watchScroll(_ scrollView: UIScrollView) {
                scrollObservation = scrollView.observe(\.contentOffset) { [weak self] view, _ in
                    MainActor.assumeIsolated { self?.scrolled(view) }
                }
            }

            /// A steady tick as the text moves, and a thud on running into the
            /// top or the end. Only for the reader's
            /// own drag and its momentum: restores and narration follow are silent.
            @MainActor private func scrolled(_ view: UIScrollView) {
                // Both trackers below run on every scroll frame. With scroll
                // haptics off neither can produce a cue, so neither runs.
                guard Haptics.isScrollEnabled else { return }
                let userDriven = view.isDragging || view.isDecelerating
                let now = CACurrentMediaTime()
                let top = Double(view.contentOffset.y)
                let speed = speedometer.sample(offset: top, time: now)
                let inset = view.adjustedContentInset
                let detent = detents.update(offset: top, speed: speed, time: now, userDriven: userDriven)
                let edge = edgeBump.update(
                    offset: top,
                    minOffset: -Double(inset.top),
                    maxOffset: Double(view.contentSize.height - view.bounds.height + inset.bottom),
                    speed: speed,
                    userDriven: userDriven
                )
                if let cue = edge ?? detent { Haptics.shared.scroll(cue) }
            }

            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                readerLog.debug("didFinish navigation")
                failedLoads = 0
                ReaderEditMenu.installIfNeeded(in: webView)
                bridge?.contentDidFinishLoad()
            }

            /// The last chance to adopt the interaction before its menu is
            /// built, and the moment a newly created one can be found.
            func webView(_ webView: WKWebView, willPresentEditMenuWithAnimator animator: UIEditMenuInteractionAnimating) {
                ReaderEditMenu.installIfNeeded(in: webView)
            }

            // iOS kills the page's WebContent process while the app sits in the
            // background. The web view then draws nothing and `didFinish` never
            // arrives, and the reader stays hidden until it does: a blank screen.
            // Reload the chapter from what was last loaded; the reader view
            // scrolls back to the saved paragraph once it is ready again.

            private var failedLoads = 0
            private var activeObserver: NSObjectProtocol?

            deinit {
                if let activeObserver { NotificationCenter.default.removeObserver(activeObserver) }
            }

            func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
                readerLog.error("Web content process terminated; reloading")
                reload(webView)
            }

            func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
                retry(webView, after: error)
            }

            func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
                retry(webView, after: error)
            }

            /// A dead process is not always reported while the app is suspended,
            /// so ask the page for a value on coming back; a failure means it is gone.
            func watchLifecycle(_ webView: WKWebView) {
                activeObserver = NotificationCenter.default.addObserver(
                    forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
                ) { [weak self, weak webView] _ in
                    MainActor.assumeIsolated {
                        guard let webView, self?.bridge?.isReady == true else { return }
                        webView.evaluateJavaScript("1") { _, error in
                            guard error != nil else { return }
                            MainActor.assumeIsolated { self?.reload(webView) }
                        }
                    }
                }
            }

            @MainActor private func retry(_ webView: WKWebView, after error: Error) {
                if (error as NSError).code == NSURLErrorCancelled { return }
                failedLoads += 1
                readerLog.error("Load failed (\(self.failedLoads)): \(error.localizedDescription, privacy: .public)")
                guard failedLoads <= 2 else { return }
                reload(webView)
            }

            @MainActor private func reload(_ webView: WKWebView) {
                guard let parent, let content = loadedHtmlContent else { return }
                bridge?.contentDidChange()
                let html = parent.readerHTML(content: content)
                webView.loadHTMLString(html, baseURL: parent.baseURL)
            }

            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
                if message.name == "readerSelectionChanged" {
                    if let webView = message.webView {
                        ReaderEditMenu.installIfNeeded(in: webView)
                    }
                    return
                }
                if bridge?.receive(message.name, body: message.body) == true { return }
                if message.name == "tapParagraph",
                   let body = message.body as? String,
                   let index = Int(body) {
                    DispatchQueue.main.async { [weak self] in
                        self?.onParagraphTap?(index)
                    }
                } else if message.name == "scrollParagraph",
                          let body = message.body as? String {
                    DispatchQueue.main.async { [weak self] in
                        self?.bridge?.onParagraphScroll(body)
                    }
                } else if message.name == "jsError",
                          let errorBody = message.body as? String {
                    readerLog.error("JavaScript error: \(errorBody, privacy: .public)")
                } else if message.name == "toggleControls" {
                    let origin = ReaderChromeOrigin(message: message.body)
                    DispatchQueue.main.async { [weak self] in
                        self?.onTap?(origin)
                    }
                }
            }
        }

        func makeCoordinator() -> Coordinator {
            Coordinator(onTap: onTap, bridge: bridge)
        }

        func makeUIView(context: Context) -> WKWebView {
            let config = WKWebViewConfiguration()
            let userContentController = WKUserContentController()
            let helper = ScriptMessageHandlerHelper(delegate: context.coordinator)
            userContentController.add(helper, name: "tapParagraph")
            userContentController.add(helper, name: "ttsWordTap")
            userContentController.add(helper, name: "ttsFollowChanged")
            userContentController.add(helper, name: "scrollParagraph")
            userContentController.add(helper, name: "jsError")
            userContentController.add(helper, name: "toggleControls")
            userContentController.add(helper, name: "readerHighlightRequest")
            userContentController.add(helper, name: "readerSelectionChanged")
            config.userContentController = userContentController

            let webView = WKWebView(frame: .zero, configuration: config)
            webView.isFindInteractionEnabled = true
            let uiColor = UIColor(hex: backgroundColorHex) ?? UIColor(AppTheme.readerBackground)
            webView.isOpaque = false
            webView.underPageBackgroundColor = uiColor
            webView.backgroundColor = uiColor
            webView.scrollView.backgroundColor = uiColor
            webView.scrollView.showsHorizontalScrollIndicator = false
            webView.scrollView.showsVerticalScrollIndicator = showControls
            webView.scrollView.contentInsetAdjustmentBehavior = .never
            webView.navigationDelegate = context.coordinator
            webView.uiDelegate = context.coordinator
            context.coordinator.watchScroll(webView.scrollView)
            context.coordinator.watchLifecycle(webView)
            Haptics.shared.prepare()
            bridge.setWebView(webView)
            ReaderEditMenu.installIfNeeded(in: webView)

            return webView
        }

        func updateUIView(_ webView: WKWebView, context: Context) {
            context.coordinator.parent = self
            context.coordinator.onTap = onTap
            context.coordinator.onParagraphTap = onParagraphTap
            context.coordinator.bridge = bridge
            
            #if os(iOS)
            let uiColor = UIColor(hex: backgroundColorHex) ?? UIColor(AppTheme.readerBackground)
            webView.underPageBackgroundColor = uiColor
            webView.backgroundColor = uiColor
            webView.scrollView.backgroundColor = uiColor
            webView.scrollView.isScrollEnabled = true
            // The system scroll bar belongs to the chrome: shown while the
            // controls are up, hidden again in focus mode. Toggling it also
            // flashes it, so tapping the page reveals it alongside the toolbar.
            if webView.scrollView.showsVerticalScrollIndicator != showControls {
                webView.scrollView.showsVerticalScrollIndicator = showControls
                if showControls { webView.scrollView.flashScrollIndicators() }
            }
            #endif
            
            let contentChanged = context.coordinator.loadedHtmlContent != htmlContent ||
                                 context.coordinator.loadedHeading != chapterHeading ||
                                 context.coordinator.loadedBionicReading != bionicReading
            let styleChanged = context.coordinator.loadedFontSize != fontSize ||
                               context.coordinator.loadedLineHeight != lineHeight ||
                               context.coordinator.loadedFontFamily != fontFamily ||
                               context.coordinator.loadedHorizontalPadding != horizontalPadding ||
                               context.coordinator.loadedVerticalPadding != verticalPadding ||
                               context.coordinator.loadedBackgroundColorHex != backgroundColorHex ||
                               context.coordinator.loadedTextColorHex != textColorHex ||
                               context.coordinator.loadedLineFocusEnabled != lineFocusEnabled ||
                               context.coordinator.loadedLineFocusLines != lineFocusLines ||
                               context.coordinator.loadedLineFocusDulling != lineFocusDulling ||
                               context.coordinator.loadedCharacterSpacing != characterSpacing ||
                               context.coordinator.loadedWordSpacing != wordSpacing ||
                               context.coordinator.loadedGrainIntensity != grainIntensity ||
                               context.coordinator.loadedHighlightColorHex != highlightColorHex ||
                               context.coordinator.loadedHighlightOpacity != highlightOpacity ||
                               context.coordinator.loadedJustifyText != justifyText
            
            #if DEBUG
            readerLog.debug("updateUIView: loadedHtmlContentIsNil: \(context.coordinator.loadedHtmlContent == nil), contentChanged: \(contentChanged), styleChanged: \(styleChanged)")
            #endif
            if contentChanged {
                if context.coordinator.loadedHtmlContent != htmlContent {
                    #if DEBUG
                    readerLog.debug("htmlContent changed! (\(context.coordinator.loadedHtmlContent?.count ?? 0) chars -> \(htmlContent.count) chars)")
                    #endif
                }
                if context.coordinator.loadedBionicReading != bionicReading {
                    #if DEBUG
                    readerLog.debug("bionicReading changed! (\(String(describing: context.coordinator.loadedBionicReading)) -> \(bionicReading))")
                    #endif
                }
            }
            if styleChanged {
                #if DEBUG
                if context.coordinator.loadedFontSize != fontSize {
                    readerLog.debug("fontSize changed! (\(String(describing: context.coordinator.loadedFontSize)) -> \(fontSize))")
                }
                if context.coordinator.loadedLineHeight != lineHeight {
                    readerLog.debug("lineHeight changed! (\(String(describing: context.coordinator.loadedLineHeight)) -> \(lineHeight))")
                }
                if context.coordinator.loadedFontFamily != fontFamily {
                    readerLog.debug("fontFamily changed! (\(String(describing: context.coordinator.loadedFontFamily)) -> \(fontFamily))")
                }
                if context.coordinator.loadedHorizontalPadding != horizontalPadding {
                    readerLog.debug("horizontalPadding changed! (\(String(describing: context.coordinator.loadedHorizontalPadding)) -> \(horizontalPadding))")
                }
                if context.coordinator.loadedVerticalPadding != verticalPadding {
                    readerLog.debug("verticalPadding changed! (\(String(describing: context.coordinator.loadedVerticalPadding)) -> \(verticalPadding))")
                }
                if context.coordinator.loadedBackgroundColorHex != backgroundColorHex {
                    readerLog.debug("backgroundColorHex changed! (\(String(describing: context.coordinator.loadedBackgroundColorHex)) -> \(backgroundColorHex))")
                }
                if context.coordinator.loadedTextColorHex != textColorHex {
                    readerLog.debug("textColorHex changed! (\(String(describing: context.coordinator.loadedTextColorHex)) -> \(textColorHex))")
                }
                if context.coordinator.loadedLineFocusEnabled != lineFocusEnabled {
                    readerLog.debug("lineFocusEnabled changed! (\(String(describing: context.coordinator.loadedLineFocusEnabled)) -> \(lineFocusEnabled))")
                }
                if context.coordinator.loadedLineFocusLines != lineFocusLines {
                    readerLog.debug("lineFocusLines changed! (\(String(describing: context.coordinator.loadedLineFocusLines)) -> \(lineFocusLines))")
                }
                if context.coordinator.loadedLineFocusDulling != lineFocusDulling {
                    readerLog.debug("lineFocusDulling changed! (\(String(describing: context.coordinator.loadedLineFocusDulling)) -> \(lineFocusDulling))")
                }
                if context.coordinator.loadedCharacterSpacing != characterSpacing {
                    readerLog.debug("characterSpacing changed! (\(String(describing: context.coordinator.loadedCharacterSpacing)) -> \(characterSpacing))")
                }
                if context.coordinator.loadedWordSpacing != wordSpacing {
                    readerLog.debug("wordSpacing changed! (\(String(describing: context.coordinator.loadedWordSpacing)) -> \(wordSpacing))")
                }
                if context.coordinator.loadedGrainIntensity != grainIntensity ||
                               context.coordinator.loadedHighlightColorHex != highlightColorHex ||
                               context.coordinator.loadedHighlightOpacity != highlightOpacity {
                    readerLog.debug("grainIntensity changed! (\(String(describing: context.coordinator.loadedGrainIntensity)) -> \(grainIntensity))")
                }
                #endif
            }
            
            if contentChanged || context.coordinator.loadedHtmlContent == nil {
                bridge.contentDidChange()
                let html = readerHTML(content: htmlContent)
                webView.loadHTMLString(html, baseURL: baseURL)
                
                context.coordinator.loadedHtmlContent = htmlContent
                context.coordinator.loadedHeading = chapterHeading
                context.coordinator.loadedFontSize = fontSize
                context.coordinator.loadedLineHeight = lineHeight
                context.coordinator.loadedFontFamily = fontFamily
                context.coordinator.loadedHorizontalPadding = horizontalPadding
                context.coordinator.loadedVerticalPadding = verticalPadding
                context.coordinator.loadedBackgroundColorHex = backgroundColorHex
                context.coordinator.loadedTextColorHex = textColorHex
                context.coordinator.loadedBionicReading = bionicReading
                context.coordinator.loadedLineFocusEnabled = lineFocusEnabled
                context.coordinator.loadedLineFocusLines = lineFocusLines
                context.coordinator.loadedLineFocusDulling = lineFocusDulling
                context.coordinator.loadedShowControls = showControls
                context.coordinator.loadedCharacterSpacing = characterSpacing
                context.coordinator.loadedWordSpacing = wordSpacing
                context.coordinator.loadedGrainIntensity = grainIntensity
                context.coordinator.loadedHighlightColorHex = highlightColorHex
                context.coordinator.loadedHighlightOpacity = highlightOpacity
                context.coordinator.loadedJustifyText = justifyText
            } else if styleChanged {
                let resolvedBg = backgroundColorHex.isEmpty ? "" : backgroundColorHex
                let resolvedText = textColorHex.isEmpty ? "" : textColorHex
                
                let lineFocusOpacity = resolvedLineFocusOpacity(dulling: lineFocusDulling)
                let lineFocusHeight = resolvedLineFocusHeight(lines: lineFocusLines, fontSize: fontSize, lineHeight: lineHeight)
                let lineFocusDisplay = lineFocusEnabled ? "block" : "none"
                
                let topOffset = 136.0 + verticalPadding
                let bottomOffset = 120.0 + verticalPadding
                
                let js = """
                window.__lnrEnsureFont && window.__lnrEnsureFont('\(fontFamily)');
                document.body.style.fontFamily = "'\(fontFamily)', 'Georgia', serif";
                document.body.style.fontSize = '\(fontSize)px';
                document.body.style.lineHeight = '\(lineHeight)';
                document.body.style.letterSpacing = '\(characterSpacing / 100.0)em';
                document.body.style.wordSpacing = '\(wordSpacing / 100.0)em';
                document.body.style.padding = '\(topOffset)px \(horizontalPadding)px \(bottomOffset)px';
                document.body.style.overflow = 'visible';
                document.body.style.height = 'auto';
                document.body.style.background = '\(resolvedBg)';
                document.body.style.color = '\(resolvedText)';
                
                document.documentElement.style.setProperty('--reader-text-align', '\(justifyText ? "justify" : "start")');
                document.documentElement.style.setProperty('--reader-highlight', '\(ReaderAppearance.highlightCSS(background: backgroundColorHex, custom: highlightColorHex, opacity: highlightOpacity))');
                if (window.__ttsWord) { requestAnimationFrame(function() { window.setTTSActiveWord(window.__ttsWord); }); }
                var ruler = document.getElementById("line-focus-ruler");
                if (ruler) {
                    ruler.style.display = '\(lineFocusDisplay)';
                    ruler.style.height = '\(lineFocusHeight)px';
                    ruler.style.boxShadow = '0 0 0 9999px rgba(0, 0, 0, \(lineFocusOpacity))';
                }
                
                var grain = document.getElementById("paper-grain-overlay");
                if (grain) {
                    grain.style.opacity = '\(grainIntensity / 100.0)';
                }
                """
                webView.evaluateJavaScript(js)
                
                context.coordinator.loadedFontSize = fontSize
                context.coordinator.loadedLineHeight = lineHeight
                context.coordinator.loadedFontFamily = fontFamily
                context.coordinator.loadedHorizontalPadding = horizontalPadding
                context.coordinator.loadedVerticalPadding = verticalPadding
                context.coordinator.loadedBackgroundColorHex = backgroundColorHex
                context.coordinator.loadedTextColorHex = textColorHex
                context.coordinator.loadedLineFocusEnabled = lineFocusEnabled
                context.coordinator.loadedLineFocusLines = lineFocusLines
                context.coordinator.loadedLineFocusDulling = lineFocusDulling
                context.coordinator.loadedShowControls = showControls
                context.coordinator.loadedCharacterSpacing = characterSpacing
                context.coordinator.loadedWordSpacing = wordSpacing
                context.coordinator.loadedGrainIntensity = grainIntensity
                context.coordinator.loadedHighlightColorHex = highlightColorHex
                context.coordinator.loadedHighlightOpacity = highlightOpacity
                context.coordinator.loadedJustifyText = justifyText
            }
        }

        static func == (lhs: ReaderContent, rhs: ReaderContent) -> Bool {
            lhs.htmlContent == rhs.htmlContent &&
            lhs.chapterHeading == rhs.chapterHeading &&
            lhs.fontSize == rhs.fontSize &&
            lhs.lineHeight == rhs.lineHeight &&
            lhs.fontFamily == rhs.fontFamily &&
            lhs.horizontalPadding == rhs.horizontalPadding &&
            lhs.verticalPadding == rhs.verticalPadding &&
            lhs.backgroundColorHex == rhs.backgroundColorHex &&
            lhs.textColorHex == rhs.textColorHex &&
            lhs.bionicReading == rhs.bionicReading &&
            lhs.lineFocusEnabled == rhs.lineFocusEnabled &&
            lhs.lineFocusLines == rhs.lineFocusLines &&
            lhs.lineFocusDulling == rhs.lineFocusDulling &&
            lhs.showControls == rhs.showControls &&
            lhs.bridge === rhs.bridge &&
            lhs.baseURL == rhs.baseURL &&
            lhs.characterSpacing == rhs.characterSpacing &&
            lhs.wordSpacing == rhs.wordSpacing &&
            lhs.grainIntensity == rhs.grainIntensity &&
            lhs.highlightColorHex == rhs.highlightColorHex &&
            lhs.highlightOpacity == rhs.highlightOpacity &&
            lhs.justifyText == rhs.justifyText
        }
    }
#else
    struct ReaderContent: NSViewRepresentable, Equatable {
        let htmlContent: String
        var chapterHeading: String = ""
        let fontSize: Double
        let lineHeight: Double
        let fontFamily: String
        let horizontalPadding: Double
        let verticalPadding: Double
        let backgroundColorHex: String
        let textColorHex: String
        let bionicReading: Bool
        let lineFocusEnabled: Bool
        let lineFocusLines: Int
        let lineFocusDulling: String
        let showControls: Bool
        let bridge: ReaderContentBridge
        let baseURL: URL?
        let characterSpacing: Double
        let wordSpacing: Double
        let grainIntensity: Double
        let highlightColorHex: String
        let highlightOpacity: Double
        let justifyText: Bool
        var onTap: ((ReaderChromeOrigin?) -> Void)? = nil
        var onParagraphTap: ((Int) -> Void)? = nil

        class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
            var loadedHtmlContent: String?
            var loadedHeading: String?
            var loadedFontSize: Double?
            var loadedLineHeight: Double?
            var loadedFontFamily: String?
            var loadedHorizontalPadding: Double?
            var loadedVerticalPadding: Double?
            var loadedBackgroundColorHex: String?
            var loadedTextColorHex: String?
            var loadedBionicReading: Bool?
            var loadedLineFocusEnabled: Bool?
            var loadedLineFocusLines: Int?
            var loadedLineFocusDulling: String?
            var loadedShowControls: Bool?
            var loadedCharacterSpacing: Double?
            var loadedWordSpacing: Double?
            var loadedGrainIntensity: Double?
            var loadedHighlightColorHex: String?
            var loadedHighlightOpacity: Double?
            var loadedJustifyText: Bool?
            weak var bridge: ReaderContentBridge?
            var onParagraphTap: ((Int) -> Void)?
            var onTap: ((ReaderChromeOrigin?) -> Void)?
            var parent: ReaderContent?

            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                bridge?.contentDidFinishLoad()
            }

            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
                if bridge?.receive(message.name, body: message.body) == true { return }
                if message.name == "tapParagraph",
                   let body = message.body as? String,
                   let index = Int(body) {
                    DispatchQueue.main.async { [weak self] in
                        self?.onParagraphTap?(index)
                    }
                } else if message.name == "scrollParagraph",
                          let body = message.body as? String {
                    DispatchQueue.main.async { [weak self] in
                        self?.bridge?.onParagraphScroll(body)
                    }
                } else if message.name == "toggleControls" {
                    let origin = ReaderChromeOrigin(message: message.body)
                    DispatchQueue.main.async { [weak self] in
                        self?.onTap?(origin)
                    }
                }
            }
        }

        func makeCoordinator() -> Coordinator {
            let coordinator = Coordinator()
            coordinator.bridge = bridge
            return coordinator
        }

        func makeNSView(context: Context) -> WKWebView {
            let config = WKWebViewConfiguration()
            let userContentController = WKUserContentController()
            let helper = ScriptMessageHandlerHelper(delegate: context.coordinator)
            userContentController.add(helper, name: "tapParagraph")
            userContentController.add(helper, name: "ttsWordTap")
            userContentController.add(helper, name: "ttsFollowChanged")
            userContentController.add(helper, name: "scrollParagraph")
            userContentController.add(helper, name: "toggleControls")
            userContentController.add(helper, name: "readerHighlightRequest")
            userContentController.add(helper, name: "readerSelectionChanged")
            config.userContentController = userContentController

            let webView = WKWebView(frame: .zero, configuration: config)
            webView.navigationDelegate = context.coordinator
            bridge.setWebView(webView)
            return webView
        }

        func updateNSView(_ webView: WKWebView, context: Context) {
            context.coordinator.parent = self
            context.coordinator.bridge = bridge
            context.coordinator.onParagraphTap = onParagraphTap
            context.coordinator.onTap = onTap
            
            let contentChanged = context.coordinator.loadedHtmlContent != htmlContent ||
                                 context.coordinator.loadedHeading != chapterHeading ||
                                 context.coordinator.loadedBionicReading != bionicReading
            let styleChanged = context.coordinator.loadedFontSize != fontSize ||
                               context.coordinator.loadedLineHeight != lineHeight ||
                               context.coordinator.loadedFontFamily != fontFamily ||
                               context.coordinator.loadedHorizontalPadding != horizontalPadding ||
                               context.coordinator.loadedVerticalPadding != verticalPadding ||
                               context.coordinator.loadedBackgroundColorHex != backgroundColorHex ||
                               context.coordinator.loadedTextColorHex != textColorHex ||
                               context.coordinator.loadedLineFocusEnabled != lineFocusEnabled ||
                               context.coordinator.loadedLineFocusLines != lineFocusLines ||
                               context.coordinator.loadedLineFocusDulling != lineFocusDulling ||
                               context.coordinator.loadedCharacterSpacing != characterSpacing ||
                               context.coordinator.loadedWordSpacing != wordSpacing ||
                               context.coordinator.loadedGrainIntensity != grainIntensity ||
                               context.coordinator.loadedHighlightColorHex != highlightColorHex ||
                               context.coordinator.loadedHighlightOpacity != highlightOpacity ||
                               context.coordinator.loadedJustifyText != justifyText
            
            if contentChanged || context.coordinator.loadedHtmlContent == nil {
                bridge.contentDidChange()
                let html = readerHTML(content: htmlContent)
                webView.loadHTMLString(html, baseURL: baseURL)
                
                context.coordinator.loadedHtmlContent = htmlContent
                context.coordinator.loadedHeading = chapterHeading
                context.coordinator.loadedFontSize = fontSize
                context.coordinator.loadedLineHeight = lineHeight
                context.coordinator.loadedFontFamily = fontFamily
                context.coordinator.loadedHorizontalPadding = horizontalPadding
                context.coordinator.loadedVerticalPadding = verticalPadding
                context.coordinator.loadedBackgroundColorHex = backgroundColorHex
                context.coordinator.loadedTextColorHex = textColorHex
                context.coordinator.loadedBionicReading = bionicReading
                context.coordinator.loadedLineFocusEnabled = lineFocusEnabled
                context.coordinator.loadedLineFocusLines = lineFocusLines
                context.coordinator.loadedLineFocusDulling = lineFocusDulling
                context.coordinator.loadedShowControls = showControls
                context.coordinator.loadedCharacterSpacing = characterSpacing
                context.coordinator.loadedWordSpacing = wordSpacing
                context.coordinator.loadedGrainIntensity = grainIntensity
                context.coordinator.loadedHighlightColorHex = highlightColorHex
                context.coordinator.loadedHighlightOpacity = highlightOpacity
                context.coordinator.loadedJustifyText = justifyText
            } else if styleChanged {
                let resolvedBg = backgroundColorHex.isEmpty ? "" : backgroundColorHex
                let resolvedText = textColorHex.isEmpty ? "" : textColorHex
                
                let lineFocusOpacity = resolvedLineFocusOpacity(dulling: lineFocusDulling)
                let lineFocusHeight = resolvedLineFocusHeight(lines: lineFocusLines, fontSize: fontSize, lineHeight: lineHeight)
                let lineFocusDisplay = lineFocusEnabled ? "block" : "none"
                
                let topOffset = 136.0 + verticalPadding
                let bottomOffset = 120.0 + verticalPadding
                
                let js = """
                window.__lnrEnsureFont && window.__lnrEnsureFont('\(fontFamily)');
                document.body.style.fontFamily = "'\(fontFamily)', 'Georgia', serif";
                document.body.style.fontSize = '\(fontSize)px';
                document.body.style.lineHeight = '\(lineHeight)';
                document.body.style.letterSpacing = '\(characterSpacing / 100.0)em';
                document.body.style.wordSpacing = '\(wordSpacing / 100.0)em';
                document.body.style.padding = '\(topOffset)px \(horizontalPadding)px \(bottomOffset)px';
                document.body.style.overflow = 'visible';
                document.body.style.height = 'auto';
                document.body.style.background = '\(resolvedBg)';
                document.body.style.color = '\(resolvedText)';
                
                document.documentElement.style.setProperty('--reader-text-align', '\(justifyText ? "justify" : "start")');
                document.documentElement.style.setProperty('--reader-highlight', '\(ReaderAppearance.highlightCSS(background: backgroundColorHex, custom: highlightColorHex, opacity: highlightOpacity))');
                if (window.__ttsWord) { requestAnimationFrame(function() { window.setTTSActiveWord(window.__ttsWord); }); }
                var ruler = document.getElementById("line-focus-ruler");
                if (ruler) {
                    ruler.style.display = '\(lineFocusDisplay)';
                    ruler.style.height = '\(lineFocusHeight)px';
                    ruler.style.boxShadow = '0 0 0 9999px rgba(0, 0, 0, \(lineFocusOpacity))';
                }
                
                var grain = document.getElementById("paper-grain-overlay");
                if (grain) {
                    grain.style.opacity = '\(grainIntensity / 100.0)';
                }
                """
                webView.evaluateJavaScript(js)
                
                context.coordinator.loadedFontSize = fontSize
                context.coordinator.loadedLineHeight = lineHeight
                context.coordinator.loadedFontFamily = fontFamily
                context.coordinator.loadedHorizontalPadding = horizontalPadding
                context.coordinator.loadedVerticalPadding = verticalPadding
                context.coordinator.loadedBackgroundColorHex = backgroundColorHex
                context.coordinator.loadedTextColorHex = textColorHex
                context.coordinator.loadedLineFocusEnabled = lineFocusEnabled
                context.coordinator.loadedLineFocusLines = lineFocusLines
                context.coordinator.loadedLineFocusDulling = lineFocusDulling
                context.coordinator.loadedShowControls = showControls
                context.coordinator.loadedCharacterSpacing = characterSpacing
                context.coordinator.loadedWordSpacing = wordSpacing
                context.coordinator.loadedGrainIntensity = grainIntensity
                context.coordinator.loadedHighlightColorHex = highlightColorHex
                context.coordinator.loadedHighlightOpacity = highlightOpacity
                context.coordinator.loadedJustifyText = justifyText
            }
        }

        static func == (lhs: ReaderContent, rhs: ReaderContent) -> Bool {
            lhs.htmlContent == rhs.htmlContent &&
            lhs.chapterHeading == rhs.chapterHeading &&
            lhs.fontSize == rhs.fontSize &&
            lhs.lineHeight == rhs.lineHeight &&
            lhs.fontFamily == rhs.fontFamily &&
            lhs.horizontalPadding == rhs.horizontalPadding &&
            lhs.verticalPadding == rhs.verticalPadding &&
            lhs.backgroundColorHex == rhs.backgroundColorHex &&
            lhs.textColorHex == rhs.textColorHex &&
            lhs.bionicReading == rhs.bionicReading &&
            lhs.lineFocusEnabled == rhs.lineFocusEnabled &&
            lhs.lineFocusLines == rhs.lineFocusLines &&
            lhs.lineFocusDulling == rhs.lineFocusDulling &&
            lhs.showControls == rhs.showControls &&
            lhs.bridge === rhs.bridge &&
            lhs.baseURL == rhs.baseURL &&
            lhs.characterSpacing == rhs.characterSpacing &&
            lhs.wordSpacing == rhs.wordSpacing &&
            lhs.grainIntensity == rhs.grainIntensity &&
            lhs.highlightColorHex == rhs.highlightColorHex &&
            lhs.highlightOpacity == rhs.highlightOpacity &&
            lhs.justifyText == rhs.justifyText
        }
    }
#endif

// MARK: - HTML Template

extension ReaderContent {
    func readerHTML(content: String) -> String {
        // A visual chapter lead must never become a TTS paragraph or a new
        // DOM text offset: stored highlights and resume positions use those.
        // The attribute is escaped as HTML, not interpolated into script/CSS.
        let heading = chapterHeading
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let resolvedBg = backgroundColorHex.isEmpty ? "transparent" : backgroundColorHex
        let resolvedText = textColorHex.isEmpty ? "#2c2c2e" : textColorHex

        let darkMediaQuery =
            textColorHex.isEmpty
            ? """
            @media (prefers-color-scheme: dark) {
                body { color: #e5e5e7; }
            }
            """ : ""

        let topOffset = 136.0 + verticalPadding
        let bottomOffset = 120.0 + verticalPadding

        // Only fetch the web font when it is actually the selected family.
        // This used to be unconditional, which put a stylesheet request to a
        // third-party CDN in `<head>` on every chapter load — a render-blocking
        // network round trip before the first line of text could paint.
        let fontStylesheet: String = fontFamily.localizedCaseInsensitiveContains("dyslexic")
            ? #"<link href="https://fonts.cdnfonts.com/css/open-dyslexic" rel="stylesheet">"#
            : ""

        return """
            <!DOCTYPE html>
            <html>
            <head>
            <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
            \(fontStylesheet)
            <style>
            :root {
                color-scheme: light dark;
            }
            :root { --reader-text-align: \(justifyText ? "justify" : "start"); --reader-top-inset: \(topOffset)px; --reader-highlight: \(ReaderAppearance.highlightCSS(background: backgroundColorHex, custom: highlightColorHex, opacity: highlightOpacity)); }
            ::selection { background: var(--reader-highlight); }
            \(ReaderHighlightJavaScript.css)
            * { margin: 0; padding: 0; box-sizing: border-box; }
            body {
                font-family: '\(fontFamily)', 'Georgia', serif;
                font-size: \(fontSize)px;
                line-height: \(lineHeight);
                letter-spacing: \(characterSpacing / 100.0)em;
                word-spacing: \(wordSpacing / 100.0)em;
                padding: \(topOffset)px \(horizontalPadding)px \(bottomOffset)px;
                color: \(resolvedText);
                background: \(resolvedBg);
                -webkit-font-smoothing: antialiased;
                word-wrap: break-word;
                overflow-wrap: break-word;
                position: relative;
                overflow: visible;
                height: auto;
            }
            \(darkMediaQuery)
            body:not([data-reader-heading=""]):not(:has(h1, h2, h3)):not(.tts-speech-mode)::before {
                content: attr(data-reader-heading);
                display: block;
                font: 600 1.6em/1.15 Georgia, serif;
                letter-spacing: -0.025em;
                margin-bottom: 0.8em;
                overflow-wrap: anywhere;
            }
            p {
                margin-bottom: 1em;
                text-align: var(--reader-text-align) !important;
            }
            p:empty { display: none; }
            img { max-width: 100%; height: auto; border-radius: 8px; margin: 1em 0; }
            h1, h2, h3, h4, h5, h6 {
                margin: 1.4em 0 0.6em;
                line-height: 1.3;
            }
            h1 { font-size: 1.5em; }
            h2 { font-size: 1.3em; }
            h3 { font-size: 1.15em; }
            a { color: inherit; text-underline-offset: .16em; }
            blockquote {
                border-inline-start: 3px solid currentColor;
                padding-left: 1em;
                margin: 1em 0;
                color: inherit;
            }
            hr { border: none; border-top: 1px solid #3a3a3c; margin: 2em 0; }
            em { font-style: italic; }
            strong { font-weight: bold; }
            \(ReaderTTSJavaScript.highlightStyle)
            \(ReaderTTSJavaScript.speechLayoutStyle)
            #tts-dot {
                position: absolute;
                width: 6px;
                height: 6px;
                border-radius: 999px;
                background: currentColor;
                opacity: 0;
                pointer-events: none;
                transition: transform 0.2s ease, opacity 0.2s ease;
            }
            #line-focus-ruler {
                position: fixed;
                top: 50%;
                left: 0;
                width: 100%;
                height: \(resolvedLineFocusHeight(lines: lineFocusLines, fontSize: fontSize, lineHeight: lineHeight))px;
                transform: translateY(-50%);
                background: transparent;
                box-shadow: 0 0 0 9999px rgba(0, 0, 0, \(resolvedLineFocusOpacity(dulling: lineFocusDulling)));
                pointer-events: none;
                z-index: 9999;
                border-top: 1px dashed var(--reader-highlight);
                border-bottom: 1px dashed var(--reader-highlight);
                display: \(lineFocusEnabled ? "block" : "none");
            }
            #paper-grain-overlay {
                position: fixed;
                top: 0;
                left: 0;
                width: 100vw;
                height: 100vh;
                pointer-events: none;
                z-index: 99999;
                opacity: \(grainIntensity / 100.0);
                background-image: url("\(ReaderAppearance.paperDataURL)");
                background-repeat: repeat;
                background-size: 128px 128px;
                contain: strict;
                mix-blend-mode: soft-light;
            }

            .d-none {
                display: none !important;
            }
            </style>
            </head>
            <body data-reader-heading="\(heading)">
            \(content)
            <div id="tts-dot"></div>
            <div id="line-focus-ruler"></div>
            <div id="paper-grain-overlay"></div>
            <script>
            window.onerror = function(message, source, lineno, colno, error) {
                var errorStr = message + " at " + source + ":" + lineno + ":" + colno;
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.jsError) {
                    window.webkit.messageHandlers.jsError.postMessage(errorStr);
                }
                return false;
            };
            </script>
            <script>
            // The web font is only linked when the family needs it. Changing
            // the family from the settings sheet does not reload the document,
            // so add or drop the stylesheet here instead of blocking the
            // initial paint for everyone.
            window.__lnrEnsureFont = function(family) {
                var needsFont = /dyslexic/i.test(family);
                var existing = document.getElementById("lnr-remote-font");
                if (needsFont && !existing) {
                    var link = document.createElement("link");
                    link.id = "lnr-remote-font";
                    link.rel = "stylesheet";
                    link.href = "https://fonts.cdnfonts.com/css/open-dyslexic";
                    document.head.appendChild(link);
                } else if (!needsFont && existing) {
                    existing.remove();
                }
            }
            </script>
            <script>
            \(getTTSJavaScriptSource())
            </script>
            <script>
            \(ReaderHighlightJavaScript.source)
            </script>
            </body>
            </html>
            """
    }

    func getTTSJavaScriptSource() -> String {
        let resolvedBionic = bionicReading ? "true" : "false"
        return """
        window.scrollToParagraph = function(index) {
            var target = document.querySelector('[data-tts-index="' + index + '"]');
            if (!target) return;
            window.__restoreIndex = index;
            // Ignore scroll events caused by the restore itself so they cannot overwrite the saved position.
            window.__ignoreScrollUntil = Date.now() + 700;
            target.scrollIntoView({ behavior: 'auto', block: 'start' });
            window.scrollBy(0, -80);
        }

        window.getParagraphs = function() {
            if (!window.__cachedParagraphs) {
                var allNodes = Array.from(document.querySelectorAll("p, h1, h2, h3, h4, h5, h6, li"));
                window.__cachedParagraphs = allNodes.filter(function(node) {
                    return !node.closest("#lnw-comments-section") && !(node.tagName === "LI" && node.querySelector("p,li"));
                });
            }
            return window.__cachedParagraphs;
        }

        \(ReaderTTSJavaScript.mapping)
        window.collectBlocks = function() {
            if (!window.__ttsBlocks) window.__ttsBlocks = window.ttsExtractBlocks();
        };

        window.applyBionicToNode = function(startNode) {
            var processNode = function(node) {
                if (node.nodeType === 3) {
                    var text = node.nodeValue;
                    if (!text.trim()) return;
                    
                    var parent = node.parentNode;
                    if (parent && (parent.tagName === 'SCRIPT' || parent.tagName === 'STYLE' || parent.tagName === 'TITLE' || parent.className === 'tts-active' || parent.id === 'tts-dot' || parent.id === 'line-focus-ruler')) {
                        return;
                    }
                    
                    var wordRegex = /(\\p{L}+)/gu;
                    var match;
                    var fragment = document.createDocumentFragment();
                    var lastIndex = 0;
                    var hasWord = false;
                    
                    while ((match = wordRegex.exec(text)) !== null) {
                        hasWord = true;
                        var matchIndex = match.index;
                        var matchWord = match[0];
                        
                        if (matchIndex > lastIndex) {
                            fragment.appendChild(document.createTextNode(text.substring(lastIndex, matchIndex)));
                        }
                        
                        var len = matchWord.length;
                        var boldLen = len <= 3 ? (len === 3 ? 2 : 1) : Math.ceil(len * 0.5);
                        var part1 = matchWord.substring(0, boldLen);
                        var part2 = matchWord.substring(boldLen);
                        
                        var b = document.createElement('strong');
                        b.textContent = part1;
                        fragment.appendChild(b);
                        
                        if (part2.length > 0) {
                            fragment.appendChild(document.createTextNode(part2));
                        }
                        
                        lastIndex = wordRegex.lastIndex;
                    }
                    
                    if (hasWord) {
                        if (lastIndex < text.length) {
                            fragment.appendChild(document.createTextNode(text.substring(lastIndex)));
                        }
                        parent.replaceChild(fragment, node);
                    }
                } else if (node.nodeType === 1) {
                    var tagName = node.tagName.toUpperCase();
                    if (tagName !== 'SCRIPT' && tagName !== 'STYLE' && tagName !== 'TITLE' && node.id !== 'tts-dot' && node.id !== 'line-focus-ruler') {
                        var children = Array.from(node.childNodes);
                        for (var i = 0; i < children.length; i++) {
                            processNode(children[i]);
                        }
                    }
                }
            };
            processNode(startNode);
            if (window.lnrScheduleHighlightRefresh) window.lnrScheduleHighlightRefresh();
        }

        window.applyBionicReading = function() {
            window.applyBionicToNode(document.body);
        }

        window.applyLazyBionicReading = function() {
            if (window.__lnrBionicInstalled) return;
            window.__lnrBionicInstalled = true;
            if (!window.IntersectionObserver) {
                window.applyBionicReading();
                return;
            }
            var paragraphs = window.getParagraphs();
            // Rewriting a paragraph's text nodes collapses any native selection
            // inside it, so hold bionic work while text is selected.
            var pending = [];
            var flush = function() {
                if (window.__lnrShimmerActive) return;
                var selection = window.getSelection();
                if (selection && !selection.isCollapsed) return;
                var nodes = pending;
                pending = [];
                for (var i = 0; i < nodes.length; i++) {
                    window.applyBionicToNode(nodes[i]);
                }
            };
            var observer = new IntersectionObserver(function(entries) {
                entries.forEach(function(entry) {
                    if (entry.isIntersecting) {
                        pending.push(entry.target);
                        observer.unobserve(entry.target);
                    }
                });
                flush();
            }, { rootMargin: "250px" });
            
            paragraphs.forEach(function(p) {
                observer.observe(p);
            });
            document.addEventListener('selectionchange', flush);
        }

        window.ensureDot = function() {
            var dot = document.getElementById("tts-dot");
            if (!dot) {
                dot = document.createElement("div");
                dot.id = "tts-dot";
                document.body.appendChild(dot);
            }
            return dot;
        }

        window.prepareTTS = function() {
            if (\(resolvedBionic)) {
                window.applyLazyBionicReading();
            }
            window.collectBlocks();
            window.ensureDot();
        };

        window.getTTSBlocks = function() {
            window.collectBlocks();
            return window.__ttsBlocks || [];
        };

        window.isElementVisible = function(el) {
            var rect = el.getBoundingClientRect();
            return (
                rect.top >= 100 &&
                rect.bottom <= (window.innerHeight || document.documentElement.clientHeight) - 120
            );
        }

        window.setTTSActiveIndex = function(index) {
            window.collectBlocks();
            var active = document.querySelector(".tts-active");
            if (active) {
                active.classList.remove("tts-active");
            }
            var target = document.querySelector('[data-tts-index="' + index + '"]');
            var dot = window.ensureDot();
            if (!target) {
                if (dot) { dot.style.opacity = 0; }
                return;
            }
            target.classList.add("tts-active");
            window.__restoreIndex = index;
            if (window.__ttsFollowing && !window.isElementVisible(target)) {
                target.scrollIntoView({ behavior: 'smooth', block: 'center' });
            }
            if (dot) {
                var rect = target.getBoundingClientRect();
                var x = rect.left + window.scrollX - 10;
                var y = rect.top + window.scrollY + 8;
                if (x < 6) { x = 6; }
                dot.style.transform = "translate(" + x + "px, " + y + "px)";
                dot.style.opacity = 1;
            }
        };

        window.reportReadingPosition = function(ignoreBottom) {
            if (!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.scrollParagraph)) return;
            var paragraphs = window.getParagraphs();
            if (!paragraphs.length) return;
            var lastIndex = -1;
            for (var j = paragraphs.length - 1; j >= 0 && lastIndex < 0; j--) {
                var lastAttr = paragraphs[j].getAttribute("data-tts-index");
                if (lastAttr) lastIndex = parseInt(lastAttr);
            }
            var root = document.scrollingElement || document.documentElement;
            // `ignoreBottom` is for the report taken when the chapter opens. A
            // chapter that fits on one screen is "at the bottom" before the
            // reader has read a word of it, so the shortcut below would record
            // it as finished the moment it was opened.
            var atBottom = !ignoreBottom && (window.scrollY + window.innerHeight >= root.scrollHeight - 48);
            var topIndex = -1;
            if (atBottom) {
                topIndex = lastIndex;
            } else {
                for (var i = 0; i < paragraphs.length; i++) {
                    if (paragraphs[i].getBoundingClientRect().bottom > 80) {
                        var indexAttr = paragraphs[i].getAttribute("data-tts-index");
                        if (indexAttr) { topIndex = parseInt(indexAttr); break; }
                    }
                }
            }
            if (topIndex >= 0 && lastIndex >= 0) {
                window.webkit.messageHandlers.scrollParagraph.postMessage(topIndex + ":" + (lastIndex + 1));
            }
        };

        window.addEventListener("scroll", function() {
            if (window.__ignoreScrollUntil && Date.now() < window.__ignoreScrollUntil) return;
            if (window.__scrollTimeout) {
                clearTimeout(window.__scrollTimeout);
            }
            window.__scrollTimeout = setTimeout(window.reportReadingPosition, 300);
        });

        // Record where the chapter was opened. This used to fire only for a
        // chapter that fit on one screen, and reported it as fully read; the
        // effect was that opening a short chapter completed it. Reporting the
        // top paragraph instead leaves it in progress until it is actually read.
        window.addEventListener("load", function() {
            setTimeout(function() { window.reportReadingPosition(true); }, 800);
        });

        \(ReaderTTSJavaScript.interaction)
        window.prepareTTS();
        """
    }

    private func resolvedLineFocusOpacity(dulling: String) -> Double {
        switch dulling {
        case "low": return 0.3
        case "high": return 0.75
        default: return 0.5
        }
    }

    private func resolvedLineFocusHeight(lines: Int, fontSize: Double, lineHeight: Double) -> Double {
        return (Double(lines) + 0.5) * lineHeight * fontSize
    }
}

class ScriptMessageHandlerHelper: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    
    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }
    
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

extension UIColor {
    convenience init?(hex: String) {
        var hexSanitized = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        hexSanitized = hexSanitized.replacingOccurrences(of: "#", with: "")

        var rgb: UInt64 = 0

        guard Scanner(string: hexSanitized).scanHexInt64(&rgb) else { return nil }

        let r, g, b, a: CGFloat
        if hexSanitized.count == 6 {
            r = CGFloat((rgb & 0xFF0000) >> 16) / 255.0
            g = CGFloat((rgb & 0x00FF00) >> 8) / 255.0
            b = CGFloat(rgb & 0x0000FF) / 255.0
            a = 1.0
        } else if hexSanitized.count == 8 {
            r = CGFloat((rgb & 0xFF000000) >> 24) / 255.0
            g = CGFloat((rgb & 0x00FF0000) >> 16) / 255.0
            b = CGFloat((rgb & 0x0000FF00) >> 8) / 255.0
            a = CGFloat(rgb & 0x000000FF) / 255.0
        } else {
            return nil
        }

        self.init(red: r, green: g, blue: b, alpha: a)
    }
}

