import Foundation
import SwiftUI

struct TTSPlaybackControls: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isPlaying: Bool
    let isBuffering: Bool
    let elapsed: Double
    let duration: Double
    let rate: Double
    let voiceId: String
    let voiceName: String
    let isFollowing: Bool
    let sleepTimerLabel: String
    let playbackStatus: String?
    var bookmarkable = false
    var bookmarked = false
    let onSettings: () -> Void
    let onPlayPause: () -> Void
    let onSkipBack: () -> Void
    let onSkipForward: () -> Void
    let onRate: () -> Void
    let onVoice: () -> Void
    let onBookmark: () -> Void
    let onSleep: () -> Void
    let onFollow: () -> Void
    let onSeek: (Double) -> Void
    let onScrub: (Double?) -> Void

    @State private var scrubValue: Double = 0.0
    @State private var isScrubbing: Bool = false
    @State private var rendererFailed = false
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        if rendererFailed || dynamicType.isAccessibilitySize { nativeRecovery }
        else {
            VStack(spacing: 0) {
                if !isFollowing {
                    BloodReaderSurface(route: "reader-follow", data: projection,
                                       command: handle, failure: { rendererFailed = true })
                        .frame(height: 48)
                        .padding(.horizontal, 24)
                        .padding(.top, 72)
                        .transition(reduceMotion ? .identity : .opacity)
                }
                Spacer()
                BloodReaderSurface(route: "reader-tts", data: projection,
                                   command: handle, failure: { rendererFailed = true })
                    .frame(height: safeDuration > 0 ? 154 : 124)
                    .background(AppTheme.bar)
            }
            .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: isFollowing)
            .onDisappear { onScrub(nil) }
        }
    }

    private var projection: BloodReaderProjection {
        var p = BloodReaderProjection()
        p.elapsed = clampedElapsed; p.duration = safeDuration
        p.playing = isPlaying; p.buffering = isBuffering
        p.voice = voiceName; p.rate = formatRate(rate)
        p.sleep = sleepTimerLabel; p.playbackStatus = playbackStatus ?? ""
        p.bookmarkable = bookmarkable; p.bookmarked = bookmarked
        return p
    }

    private func handle(_ c: BloodCommand) {
        switch c.action {
        case "reader.tts-follow": onFollow()
        case "reader.tts-back": onSkipBack()
        case "reader.tts-forward": onSkipForward()
        case "reader.tts-play": onPlayPause()
        case "reader.tts-rate": onRate()
        case "reader.tts-sleep": onSleep()
        case "reader.tts-voice": onVoice()
        case "reader.tts-settings": onSettings()
        case "reader.tts-bookmark": if bookmarkable { onBookmark() }
        case "reader.tts-preview":
            if let n = Double(c.value), n.isFinite, safeDuration > 0 {
                onScrub(min(max(0,n),safeDuration))
            }
        case "reader.tts-seek":
            if let n = Double(c.value), n.isFinite, safeDuration > 0 {
                onSeek(min(max(0,n),safeDuration))
            }
            onScrub(nil)
        case "reader.tts-cancel": onScrub(nil)
        default: break
        }
    }

    private var nativeRecovery: some View {
        VStack(spacing: 0) {
            if !isFollowing {
                followBanner
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            Spacer()

            bottomControlsPanel
        }
        .animation(AppMotion.gentle(reduceMotion: reduceMotion), value: isFollowing)
    }

    private var followBanner: some View {
        GlassPillButton(action: onFollow) {
            AppLabel("Back to current", systemName: "arrow.uturn.backward.circle.fill", size: 17, relativeTo: .body)
        }
        .accessibilityLabel("Back to current reading position")
        .padding(.top, 72)
    }

    private var bottomControlsPanel: some View {
        VStack(spacing: 2) {
            scrubberSection
            transportRow
            secondaryRow
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .appGlassEffect(.regular, in: .rect(cornerRadius: 26))
        .frame(maxWidth: .infinity)
        .padding(.horizontal, ChromeAppearance.bottomBarMargin)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity)
    }

    private var scrubberSection: some View {
        VStack(spacing: 0) {
            AppSlider(
                value: scrubberBinding,
                in: 0...safeRangeUpper,
                onEditingChanged: handleScrubEditing
            )
            .disabled(safeDuration <= 0)
            .accessibilityLabel("Playback progress")
            .accessibilityValue("\(formatTime(displayedTime)) of \(formatTime(safeDuration))")

            HStack {
                Text(formatTime(displayedTime))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer(minLength: 8)
                if let playbackStatus { Text(playbackStatus).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                Spacer(minLength: 8)

                Text("-" + formatTime(max(0, safeDuration - displayedTime)))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var sleepActive: Bool { !(sleepTimerLabel.isEmpty || sleepTimerLabel == "Off") }

    private var transportRow: some View {
        HStack(spacing: 0) {
            Button(action: onSleep) {
                VStack(spacing: 2) {
                    AppIcon(systemName: sleepActive ? "moon.zzz.fill" : "moon.zzz", size: 20, relativeTo: .title3)
                        .font(.title3)
                    if sleepActive {
                        Text(sleepTimerLabel)
                            .font(.system(.caption2, design: .rounded, weight: .bold))
                    }
                }
                .foregroundStyle(sleepActive ? .primary : .secondary)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(AppBorderlessButtonStyle())
            .accessibilityLabel(sleepActive ? "Sleep timer: \(sleepTimerLabel)" : "Sleep timer")

            transportButton("gobackward.15", label: "Rewind 15 seconds", action: onSkipBack)

            playPauseButton
                .frame(maxWidth: .infinity)

            transportButton("goforward.30", label: "Fast forward 30 seconds", action: onSkipForward)

            Button(action: onRate) {
                Text(formatRate(rate))
                    .font(.system(.subheadline, design: .rounded, weight: .bold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(AppBorderlessButtonStyle())
            .foregroundStyle(.primary)
            .accessibilityLabel("Playback speed \(formatRate(rate))")
        }
    }

    private func transportButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(AppBorderlessButtonStyle())
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
    }

    private var playPauseButton: some View {
        Button(action: onPlayPause) {
            if isBuffering {
                ProgressView()
            } else {
                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3.weight(.bold))
            }
        }
        // `glassProminent` fills with the accent colour, and the accent is white
        // in dark mode, so an untinted prominent button is a white glyph on a
        // white circle. `primaryActionStyle` pairs the fill with its contrast.
        .primaryActionStyle()
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .accessibilityLabel(isBuffering ? "Buffering" : (isPlaying ? "Pause" : "Play"))
    }

    private var secondaryRow: some View {
        ZStack {
            HStack {
                Button(action: onSettings) {
                    AppLabel("Reader settings", systemName: "textformat.size", size: 20, relativeTo: .title3)
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(AppBorderlessButtonStyle())
                .foregroundStyle(.primary)

                Spacer()

                Button(action: onBookmark) {
                    AppLabel("Bookmark", systemName: "bookmark", size: 20, relativeTo: .title3)
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                }
                .buttonStyle(AppBorderlessButtonStyle())
                .foregroundStyle(.primary)
                .disabled(!bookmarkable)
            }

            Button(action: onVoice) {
                TTSVoiceChip(voiceId: voiceId, name: voiceName, animated: false)
                    .frame(minHeight: 44)
                    .contentShape(.capsule)
            }
            .buttonStyle(AppPlainButtonStyle())
            .accessibilityLabel("Voice: \(voiceName)")
            .padding(.horizontal, 52)
        }
    }

    private var safeDuration: Double {
        guard duration.isFinite && !duration.isNaN && duration > 0 else { return 0 }
        return duration
    }

    private var safeRangeUpper: Double {
        safeDuration > 0 ? safeDuration : 1.0
    }

    private var clampedElapsed: Double {
        guard elapsed.isFinite && !elapsed.isNaN && elapsed >= 0 else { return 0 }
        return safeDuration > 0 ? min(elapsed, safeDuration) : 0
    }

    private var displayedTime: Double {
        isScrubbing ? scrubValue : clampedElapsed
    }

    private var scrubberBinding: Binding<Double> {
        Binding(
            get: { displayedTime },
            set: { scrubValue = $0; if isScrubbing { onScrub($0) } }
        )
    }

    private func handleScrubEditing(_ isEditing: Bool) {
        if isEditing {
            isScrubbing = true
            scrubValue = clampedElapsed
            onScrub(scrubValue)
        } else {
            isScrubbing = false
            let clampedTarget = min(max(scrubValue, 0), safeDuration)
            onSeek(clampedTarget)
            onScrub(nil)
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && !seconds.isNaN && seconds >= 0 else { return "0:00" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainingSeconds = total % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainingSeconds)
        } else {
            return String(format: "%d:%02d", minutes, remainingSeconds)
        }
    }

    private func formatRate(_ value: Double) -> String {
        let text = String(format: "%g", value)
        return "\(text)x"
    }
}


/// A voice keeps its flat pastel colour across chapters, offline playback, and launches.
struct TTSVoiceChip: View {
    let voiceId: String
    let name: String
    var animated = true

    var body: some View {
        HStack(spacing: 6) {
            AppIcon(systemName: "waveform", size: 12, relativeTo: .caption).font(.caption.weight(.semibold))
            Text(name).font(.subheadline.weight(.semibold)).lineLimit(1)
        }
        .foregroundStyle(TTSVoicePalette.inkColor)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background { VoiceGlowSurface(voiceId: voiceId, cornerRadius: 10) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Voice: \(name)")
    }
}

/// Flat, warm earthy pastel palette for narrators; stable per voice ID.
enum TTSVoicePalette {
    /// Crisp charcoal ink for high-contrast text and icons on soft pastel fills.
    static let inkColor = Color(red: 0.14, green: 0.13, blue: 0.12)

    /// Simple flat pastels (Golden Summer Fields, Soft Peachy Delight, Soft Sand, Pastel Bliss).
    private static let swatches: [Color] = [
        Color(red: 0.988, green: 0.835, blue: 0.808), // 0: Soft Peach (#FCD5CE)
        Color(red: 0.800, green: 0.835, blue: 0.682), // 1: Sage Leaf (#CCD5AE)
        Color(red: 0.996, green: 0.784, blue: 0.604), // 2: Warm Apricot (#FEC89A)
        Color(red: 0.980, green: 0.929, blue: 0.804), // 3: Soft Cream (#FAEDCD)
        Color(red: 0.847, green: 0.886, blue: 0.863), // 4: Dusty Mint (#D8E2DC)
        Color(red: 1.000, green: 0.710, blue: 0.655), // 5: Blush Coral (#FFB5A7)
        Color(red: 0.890, green: 0.835, blue: 0.792), // 6: Warm Sand (#E3D5CA)
        Color(red: 0.914, green: 0.929, blue: 0.788)  // 7: Soft Butter (#E9EDC9)
    ]

    private static func paletteIndex(for voiceId: String) -> Int {
        let defaults = UserDefaults.standard
        let key = "tts.voice-palette.v4"
        var assigned = defaults.dictionary(forKey: key) as? [String: Int] ?? [:]
        if let saved = assigned[voiceId], swatches.indices.contains(saved) {
            return saved
        }
        var counts = Array(repeating: 0, count: swatches.count)
        for index in assigned.values where swatches.indices.contains(index) {
            counts[index] += 1
        }
        let minCount = counts.min() ?? 0
        let chosen = counts.firstIndex(of: minCount) ?? 0
        assigned[voiceId] = chosen
        defaults.set(assigned, forKey: key)
        return chosen
    }

    static func accent(for voiceId: String) -> Color {
        swatches[paletteIndex(for: voiceId)]
    }

    static func colors(for voiceId: String) -> [Color] {
        [accent(for: voiceId)]
    }
}
