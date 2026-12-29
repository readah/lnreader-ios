// Run on macOS with scripts/check.sh tts-contracts
import AppKit
import Foundation
import WebKit
struct ChapterDisplay { let path: String; let name: String; let position: Int }
@main struct Check {
    @MainActor static func main() {
        _ = NSApplication.shared
        Task { @MainActor in
            do {
                let data: [String: Any] = [
                    "schema": 1, "id": String(repeating: "a", count: 64), "bookId": "b", "chapterId": "c", "bookTitle": "Book", "title": "Chapter", "position": 0,
                    "contentRevision": "r", "voiceId": "qwen-ryan", "voiceName": "Ryan", "modelID": "Qwen/Qwen3-TTS-12Hz-1.7B-CustomVoice", "modelRevision": "pinned", "pipeline": "test",
                    "duration": 3.0, "sampleRate": 24000, "audioBytes": 10, "audioSHA256": String(repeating: "b", count: 64), "blocks": ["Hello 🌟 world 42."],
                    "words": [
                        ["paragraphIndex": 0, "sourceStart": 0, "sourceEnd": 5, "start": 0.0, "end": 0.4],
                        ["paragraphIndex": 0, "sourceStart": 9, "sourceEnd": 14, "start": 0.5, "end": 1.0],
                        ["paragraphIndex": 0, "sourceStart": 15, "sourceEnd": 17, "start": 1.2, "end": 1.4],
                        ["paragraphIndex": 0, "sourceStart": 15, "sourceEnd": 17, "start": 1.5, "end": 1.8]
                    ]
                ]
                let manifest = try JSONDecoder().decode(TTSManifest.self, from: JSONSerialization.data(withJSONObject: data))
                try manifest.validate()
                var cloned = data
                cloned["modelID"] = "Qwen/Qwen3-TTS-12Hz-1.7B-Base"
                cloned["voiceId"] = "custom-fixture"
                try JSONDecoder().decode(TTSManifest.self, from: JSONSerialization.data(withJSONObject: cloned)).validate()
                precondition(manifest.time(paragraph: 0, offset: 16) == 1.2, "Number expansion must seek to its first spoken word")
                precondition(manifest.word(at: 0.7)?.sourceStart == 9, "Use the media clock with UTF-16 offsets after emoji")
                precondition(manifest.word(at: 1.7)?.sourceStart == 15)
                precondition(manifest.word(at: 0.46) == nil, "Recognition gaps must not invent a word highlight")
                precondition(manifest.word(at: 2.5) == nil, "The last word must not stick through chapter trailing silence")
                precondition(manifest.word(at: -1) == nil && manifest.word(at: .nan) == nil)
                var corrupt = data
                corrupt["words"] = [["paragraphIndex": 0, "sourceStart": 500, "sourceEnd": 510, "start": 0.0, "end": 1.0]]
                let invalid = try JSONDecoder().decode(TTSManifest.self, from: JSONSerialization.data(withJSONObject: corrupt))
                do { try invalid.validate(); fatalError("Corrupt source offsets must be rejected") } catch TTSError.invalidManifest { }
                let extractor = TTSChapterTextExtractor()
                let blocks = try await extractor.extract("<article><p> Hello <em>🌟 world</em> <a role=\"doc-noteref\" href=\"#fn1\">1</a> 42.</p><p>Second<br>line.</p></article>")
                guard blocks == ["Hello 🌟 world 42.", "Second line."] else { fatalError(String(describing: blocks)) }
                let citations = try await extractor.extract("<p>Read this sentence.<sup><a href='notes.xhtml#note-10'>10</a></sup></p><p>Another<a epub:type='noteref' href='notes.xhtml#x'>11</a> sentence with 10 books.</p><aside epub:type='footnote'><p>Annotation body.</p></aside>")
                precondition(citations == ["Read this sentence.", "Another sentence with 10 books."], "EPUB references and annotation bodies must be excluded while real quantities stay")
                let fallback = try await extractor.extract("<div>Plain <em>chapter</em><br>with breaks.</div>")
                guard fallback == ["Plain chapter with breaks."] else { fatalError(String(describing: fallback)) }
                try await ReaderInteractionChecks().run()
                print("PASS: media-clock word lookup, number expansion seeks, corrupt manifest rejection, real WKWebView UTF-16 extraction, notes, line breaks and plain div fallback")
                exit(0)
            } catch { print("FAIL: \(error)"); exit(1) }
        }
        RunLoop.main.run()
    }
}

@MainActor final class ReaderInteractionChecks: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var continuation: CheckedContinuation<Void, Error>?
    var messages: [String] = []
    var tapOrigin: ReaderChromeOrigin?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        messages.append(message.name)
        if message.name == "toggleControls" { tapOrigin = ReaderChromeOrigin(message: message.body) }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { continuation?.resume(); continuation = nil }
    func run() async throws {
        let config = WKWebViewConfiguration()
        for name in ["toggleControls", "ttsWordTap", "ttsFollowChanged"] { config.userContentController.add(self, name: name) }
        defer { config.userContentController.removeAllScriptMessageHandlers() }
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 393, height: 780), configuration: config)
        webView.navigationDelegate = self
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            webView.loadHTMLString("<style>" + ReaderTTSJavaScript.highlightStyle + ReaderTTSJavaScript.speechLayoutStyle + "</style><p style='margin:40px;font-size:24px'>Read this book.</p>", baseURL: nil)
        }
        _ = try await webView.evaluateJavaScript(ReaderTTSJavaScript.mapping + ReaderTTSJavaScript.interaction + "window.ttsExtractBlocks(); window.setTTSSpeechMode(true); window.setTTSControlsVisible(false);")
        _ = try await webView.evaluateJavaScript("window.setTTSActiveWord({paragraphIndex:0,sourceStart:5,sourceEnd:9,start:0.5,end:0.9});")
        let wordHighlight = try await webView.evaluateJavaScript("({text:CSS.highlights.get('tts-word').values().next().value.toString(),count:CSS.highlights.get('tts-word').size,paragraphBackground:getComputedStyle(document.querySelector('p')).backgroundColor,paragraphShadow:getComputedStyle(document.querySelector('p')).boxShadow})") as! [String: Any]
        precondition(wordHighlight["text"] as? String == "this" && wordHighlight["count"] as? Int == 1, "Only the current word should be highlighted")
        precondition(wordHighlight["paragraphBackground"] as? String == "rgba(0, 0, 0, 0)" && wordHighlight["paragraphShadow"] as? String == "none", "The active paragraph must not have a highlight box")
        _ = try await webView.evaluateJavaScript("window.setTTSActiveWord({paragraphIndex:0,sourceStart:10,sourceEnd:14,start:1,end:1.4});")
        let movedWord = try await webView.evaluateJavaScript("CSS.highlights.get('tts-word').values().next().value.toString()") as? String
        precondition(movedWord == "book", "Advancing narration must replace the previous word highlight")
        let marker = try await webView.evaluateJavaScript("({visible:document.getElementById('tts-word-marker').style.opacity,width:parseFloat(document.getElementById('tts-word-marker').style.width)})") as! [String: Any]
        precondition(marker["visible"] as? String == "1" && (marker["width"] as? Double ?? 0) > 0)
        let stableFocus = try await webView.evaluateJavaScript("""
        (() => {
            const target = document.querySelector('p');
            const before = {top: target.getBoundingClientRect().top, height: document.body.scrollHeight, scroll: window.scrollY};
            for (let i = 0; i < 8; i++) { window.setTTSControlsVisible(i % 2 === 0); }
            const after = {top: target.getBoundingClientRect().top, height: document.body.scrollHeight, scroll: window.scrollY};
            return JSON.stringify(before) === JSON.stringify(after);
        })()
        """) as? Bool
        precondition(stableFocus == true, "Focused/unfocused listening must not move text, change document height or scroll")
        let themedHighlight = try await webView.evaluateJavaScript("""
        document.documentElement.style.setProperty('--reader-highlight', 'rgba(80, 140, 100, 0.3)');
        getComputedStyle(document.getElementById('tts-word-marker')).backgroundColor;
        """) as? String
        precondition(themedHighlight == "rgba(80, 140, 100, 0.3)", "Word highlight must follow the reader's selected color and strength")
        print("PASS: repeated focus toggles preserve WebKit layout/scroll and highlight color updates in place")
        print("PASS: exactly one spoken-word highlight, media-clock updates, and no paragraph background in real WKWebView")
        let bridge = ReaderContentBridge()
        // Opening the chrome after reading in focus mode uses this in-session
        // number, even for an untracked chapter. It is not a history write.
        precondition(bridge.lastScrollPosition == nil)
        bridge.onParagraphScroll("37:100")
        precondition(bridge.lastScrollPosition?.percent == 38)
        bridge.onParagraphScroll("invalid")
        precondition(bridge.lastScrollPosition?.percent == 38)
        bridge.contentDidChange()
        precondition(bridge.lastScrollPosition == nil, "Previous chapter's percent must not leak into the next one")

        bridge.setWebView(webView); bridge.contentDidFinishLoad(); bridge.setSpeechMode(true)
        bridge.setActiveWord(.init(paragraphIndex: 0, sourceStart: 5, sourceEnd: 9, start: 0.5, end: 0.9))
        bridge.setActiveWord(nil); bridge.resumeFollowing(); bridge.setControlsVisible(true)
        let cleared = try await webView.evaluateJavaScript("!CSS.highlights.has('tts-word') && window.__ttsWord === null && !document.querySelector('.tts-active') && document.getElementById('tts-word-marker').style.opacity === '0'") as? Bool
        precondition(cleared == true, "Clearing a timed gap must remove native and JS saved highlights; follow/focus cannot restore it")
        bridge.setActiveWord(.init(paragraphIndex: 0, sourceStart: 5, sourceEnd: 9, start: 0.5, end: 0.9))
        bridge.setActiveWord(.init(paragraphIndex: 99, sourceStart: 0, sourceEnd: 4, start: 1, end: 2))
        let invalidCleared = try await webView.evaluateJavaScript("!CSS.highlights.has('tts-word')") as? Bool
        precondition(invalidCleared == true, "An invalid source position must clear an older highlight")
        bridge.setSpeechMode(false)
        bridge.setActiveWord(.init(paragraphIndex: 0, sourceStart: 5, sourceEnd: 9, start: 0.5, end: 0.9))
        let stoppedCleared = try await webView.evaluateJavaScript("!CSS.highlights.has('tts-word') && window.__ttsWord === null") as? Bool
        precondition(stoppedCleared == true, "Late word updates after stopping must not paint highlights")
        bridge.setSpeechMode(true); bridge.setControlsVisible(false)
        print("PASS: bridge clears silence, invalid mappings and stop; follow/focus cannot resurrect highlights")
        let hidden = try await webView.evaluateJavaScript("window.__ttsSpeechMode && !window.__ttsControlsVisible && getComputedStyle(document.body).paddingBottom === '190px'") as? Bool
        precondition(hidden == true, "Focused listening must retain speech mode and the same layout insets")
        let tap = "var p=document.querySelector('p'); p.dispatchEvent(new PointerEvent('pointerdown',{isPrimary:true,clientX:55,clientY:55,bubbles:true})); p.dispatchEvent(new PointerEvent('pointerup',{isPrimary:true,clientX:55,clientY:55,bubbles:true}));"
        _ = try await webView.evaluateJavaScript(tap)
        try await Task.sleep(for: .milliseconds(400))
        precondition(messages.filter { $0 == "toggleControls" }.count == 1, "A listening single tap must toggle focus")
        guard let origin = tapOrigin,
              let viewport = try await webView.evaluateJavaScript("[window.innerWidth, window.innerHeight]") as? [NSNumber],
              viewport.count == 2 else { fatalError("Missing tapped viewport anchor") }
        let w = CGFloat(viewport[0].doubleValue), h = CGFloat(viewport[1].doubleValue)
        precondition(abs(origin.x * w - 55) < 0.001 && abs(origin.y * h - 55) < 0.001)
        precondition(origin == ReaderChromeOrigin(point: CGPoint(x: 55, y: 55), viewport: CGSize(width: w, height: h)),
                     "Novel and manga must agree on a tap in the same viewport")
        precondition(ReaderChromeOrigin(message: "") == nil && ReaderChromeOrigin(point: .zero, viewport: .zero) == nil)
        precondition(ReaderChromeOrigin(x: .nan, y: 0, viewportHeight: 900) == nil)
        for height in [CGFloat(680), 1024, 1366] {
            let size = CGSize(width: 390, height: 86)
            for top in [true, false] {
                let point = CGPoint(x: 30, y: height * 0.26)
                let tap = ReaderChromeOrigin(point: point, viewport: CGSize(width: size.width, height: height))!
                let local = CGPoint(x: point.x, y: point.y - (top ? 0 : height - size.height))
                for phase in [CGFloat(0), 0.35, 1, 0.35, 0] {
                    let m = tap.transform(size: size, top: top, phase: phase)
                    let projected = local.applying(m)
                    precondition(abs(projected.x - local.x) < 0.001 && abs(projected.y - local.y) < 0.001,
                                 "The actual tap is a fixed pivot on entry and return")
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let moved = center.applying(m)
                    precondition(hypot(moved.x - center.x, moved.y - center.y) <= 38.001 && m.a == m.d)
                    if phase == 0 { precondition(m.isIdentity) }
                }
            }
        }
        _ = try await webView.evaluateJavaScript(tap + tap + "var r=document.createRange(); r.setStart(p.firstChild,0); r.setEnd(p.firstChild,4); var rect=r.getBoundingClientRect(); p.dispatchEvent(new MouseEvent('dblclick',{clientX:rect.x+rect.width/2,clientY:rect.y+rect.height/2,bubbles:true,cancelable:true}));")
        try await Task.sleep(for: .milliseconds(400))
        precondition(messages.filter { $0 == "toggleControls" }.count == 1, "Double tap seeking must not toggle focus")
        precondition(messages.filter { $0 == "ttsWordTap" }.count == 1, "Double tap must still seek the tapped word")
        _ = try await webView.evaluateJavaScript(#"""
        (() => {
            const p = document.querySelector('p'), a = document.createElement('a');
            a.href = '#fixture'; a.textContent = 'link'; p.appendChild(a);
            const pair = (el, x, endX) => {
                for (const [type, clientX] of [['pointerdown',x],['pointerup',endX]]) {
                    el.dispatchEvent(new PointerEvent(type,{isPrimary:true,clientX,clientY:30,bubbles:true}));
                }
            };
            pair(a, 40, 40); pair(p, 40, 95);
            const r = document.createRange(); r.selectNodeContents(p);
            window.getSelection().removeAllRanges(); window.getSelection().addRange(r);
            pair(p, 60, 60); window.getSelection().removeAllRanges(); a.remove();
        })()
        """#)
        try await Task.sleep(for: .milliseconds(400))
        precondition(messages.filter { $0 == "toggleControls" }.count == 1, "Links, swipes and text selection own their gestures")
        print("PASS: tap-centred novel/manga chrome, bounded undistorted transforms, and gesture ownership")
        _ = try await webView.evaluateJavaScript("window.ttsSetFollowing(false); window.setTTSControlsVisible(true);")
        let restored = try await webView.evaluateJavaScript("window.__ttsControlsVisible && !window.__ttsFollowing && getComputedStyle(document.body).paddingBottom === '190px'") as? Bool
        precondition(restored == true, "Showing controls must preserve a manually detached reading position")
        print("PASS: listening focus toggle, control insets, double-tap word seek, and detached follow state in real WKWebView")
        let mappingChecks = try await webView.evaluateJavaScript(#"""
        (() => {
            const root = document.createElement('article');
            root.innerHTML = '<p> Read   <em>🌟</em><br>after <a role="doc-noteref">42</a> tea. </p>'
                + '<p>another paragraph</p><p>' + 'lantern '.repeat(120) + '</p>';
            document.body.replaceChildren(root);
            const nodes = root.querySelectorAll('p'), map = window.ttsTextMap;
            let textOnly = 0, full = 0;
            window.ttsTextMap = function(node, offsets) {
                const result = map(node, offsets);
                if (offsets === false && result.map === null) textOnly++;
                else full++;
                return result;
            };
            function read(para, start, end) {
                const mapped = window.ttsRange({paragraphIndex:para, sourceStart:start, sourceEnd:end});
                return mapped && mapped.range.toString();
            }
            const blocks = window.ttsExtractBlocks();
            if (textOnly !== 3 || full !== 0 || blocks[0] !== 'Read 🌟 after tea.' ||
                blocks[0] !== map(nodes[0]).text) throw Error('Text-only extraction parity');
            for (let i=0; i<100; i++) {
                if (read(0,8,13) !== 'after' || read(0,5,7) !== '🌟') throw Error('UTF-16/backward seek');
            }
            if (full !== 1) throw Error('Expected one mapping across 200 spoken words');
            const replacement = document.createElement('strong');
            replacement.textContent = '🌟';
            nodes[0].querySelector('em').replaceWith(replacement);
            const m = window.ttsRange({paragraphIndex:0, sourceStart:5, sourceEnd:7});
            if (full !== 2 || m.range.startContainer !== replacement.firstChild) throw Error('Stale DOM node after bionic markup');
            replacement.firstChild.data = '✨';
            if (read(0,7,12) !== 'after' || full !== 3) throw Error('Character-data rewrite');
            if (read(1,0,7) !== 'another' || read(0,5,6) !== '✨' || full !== 5) throw Error('Reverse paragraph / bounded map');
            window.setTTSSpeechMode(false);
            if (read(0,5,6) !== '✨' || full !== 6) throw Error('Stop retained mapping');
            // A synthetic, same-WebKit workload: 120 words in a paragraph, visit
            // the next 100 word ranges. Report medians; never gate on wall time.
            const word = {paragraphIndex:2, sourceStart:0, sourceEnd:7};
            function uncached() {
                const t = document.querySelector('[data-tts-index="2"]'), u = map(t).map;
                const r = document.createRange(), a = u[word.sourceStart], b = u[word.sourceEnd-1];
                r.setStart(a.node, a.offset); r.setEnd(b.node, b.offset+1); return r;
            }
            const before = [], after = [];
            function sample(useCache) {
                window.ttsReleaseWordMap();
                const t = performance.now();
                for (let i=0; i<100; i++) {
                    word.sourceStart=i*8; word.sourceEnd=word.sourceStart+7;
                    const r = useCache ? window.ttsRange(word).range : uncached();
                    if (r.toString() !== 'lantern') throw Error('Timing fixture differs');
                }
                return performance.now()-t;
            }
            sample(false); sample(true);
            for (let i=0;i<7;i++) {
                if (i%2) { after.push(sample(true)); before.push(sample(false)); }
                else { before.push(sample(false)); after.push(sample(true)); }
            }
            window.ttsTextMap = map;
            // 12,000 words spread over a long chapter, including styled text,
            // BRs, an emoji and footnote markers. Compare production extraction
            // against the previous text-plus-offset-map mode in the same view.
            root.innerHTML = ('<p>' + 'lantern '.repeat(57) + '<b>🌟</b><br>night sky<a role="doc-noteref">1</a></p>').repeat(200);
            const timeExtraction = function(withOffsets) {
                let offsetObjects = 0;
                window.ttsTextMap = function(node) {
                    const result = map(node, withOffsets);
                    offsetObjects += result.map ? result.map.length : 0;
                    return result;
                };
                const tic = performance.now();
                const result = window.ttsExtractBlocks();
                const ms = performance.now() - tic;
                if (result.length !== 200 || !result.every(t => t === 'lantern '.repeat(57) + '🌟 night sky')) throw Error('Long-chapter text differs');
                return [ms, offsetObjects];
            };
            const beforeText = [], afterText = [];
            let oldObjects = 0;
            for (let i=0; i<5; i++) {
                const b = i%2 ? null : timeExtraction(true);
                const a = timeExtraction(false);
                const previous = b || timeExtraction(true);
                oldObjects = previous[1];
                if (oldObjects <= 0 || a[1] !== 0) throw Error('Nonzero offset allocations during extraction');
                if(i) { beforeText.push(previous[0]); afterText.push(a[0]); }
            }
            window.ttsTextMap = map;
            const median = arr => { arr.sort((a,b)=>a-b); return (arr[(arr.length-1)>>1]+arr[arr.length>>1])/2; };
            return '100 word seeks: ' + median(before) + ' → ' + median(after) + ' ms; 200-paragraph extraction: ' + median(beforeText) + ' → ' + median(afterText) + ' ms, ' + oldObjects + ' → 0 character offsets';

        })()
        """#) as? String
        guard let mappingChecks else { fatalError("Missing word-map measurements") }
        print("PASS: UTF-16 word-offset cache, DOM mutation, reverse seek and text-only extraction; " + mappingChecks)
    }
}
