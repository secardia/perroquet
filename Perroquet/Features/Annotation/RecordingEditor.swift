import PerroquetCore
import SwiftUI

/// Player, text editor and actions for one recording: independent of how recordings are queued.
struct RecordingEditor: View {
    let recording: DatasetRecording
    @Binding var text: String
    /// Whether to start playing on arrival; called once per recording.
    let shouldAutoplay: () -> Bool
    /// Search marked in the transcript; blank marks nothing.
    var highlight = SearchQuery()
    let onDelete: () throws -> Void
    let onValidate: () throws -> Void

    @State private var player = AudioPlayer()
    @State private var peaks: [Float]?
    /// Loudest sample of the recording, once read; the playback gain brings it to `normalizedPeak`.
    @State private var loudest: Float?
    @State private var speech: SpeechSpans?
    @State private var actionError: String?
    @AppStorage("playbackRate") private var rate = 1.0
    /// Whether playback skips the silences, when the recording's speech is known.
    @AppStorage("skipsSilences") private var skipsSilences = true

    /// Speeds the speed button cycles through.
    private static let rates = [1, 1.5, 2]
    /// Level the loudest sample is normalized to: -1 dBFS.
    private static let normalizedPeak: Float = 0.891
    /// Extra gain over the normalized level, +6 dB, calibrated by ear; louder parts are clipped.
    private static let boost: Float = 1.995
    /// Largest normalization gain, +30 dB, so a near-silent recording is not blown up to noise.
    private static let maxNormalization: Float = 31.6

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            playerRow
            TranscriptEditor(text: $text, highlight: highlight)
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: ControlCorners.card, style: .continuous)
                        .fill(AppColors.card))
            if let message = actionError ?? player.errorMessage {
                Text(message).foregroundStyle(AppColors.error)
            }
            bottomBar
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 14)
        .task(id: recording.id) { await arrive() }
        .onChange(of: rate) { player.setRate(rate) }
        .onChange(of: skipsSilences) { player.skippedSilences = skipsSilences ? speech : nil }
        .onDisappear { player.stop() }
    }

    /// Full-width waveform above the transport controls, so the shaded silences stay readable.
    private var playerRow: some View {
        VStack(spacing: 8) {
            PlaybackWaveform(player: player, peaks: peaks, silences: silenceFractions)
            HStack(spacing: 12) {
                playButton
                PlaybackClock(player: player)
                Spacer()
                if speech != nil {
                    silenceSwitch
                    Spacer()
                }
                speedButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: ControlCorners.card, style: .continuous)
                .fill(AppColors.card))
    }

    private var playButton: some View {
        Button(action: player.togglePlayPause) {
            Label(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill")
                .labelStyle(.iconOnly)
                .font(.system(size: 12))
                .foregroundStyle(AppColors.accent)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: ControlCorners.button, style: .continuous)
                        .fill(AppColors.accentMuted))
                .contentShape(RoundedRectangle(cornerRadius: ControlCorners.button, style: .continuous))
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.space, modifiers: .control)
        .help(player.isPlaying ? "Pause (⌃Space)" : "Play (⌃Space)")
    }

    /// Silences as fractions of the recording, for the waveform; empty until the duration is known.
    private var silenceFractions: [Range<Double>] {
        guard let speech, player.duration > 0 else { return [] }
        return speech.silences(duration: player.duration).map {
            $0.lowerBound / player.duration..<$0.upperBound / player.duration
        }
    }

    private var silenceSwitch: some View {
        SegmentedGroup {
            silenceCell(skips: true, symbol: "waveform.badge.minus", label: "No silences")
            silenceCell(skips: false, symbol: "waveform", label: "Raw")
        }
        .fixedSize()
    }

    private func silenceCell(skips: Bool, symbol: String, label: LocalizedStringKey) -> some View {
        SegmentedCell(size: CGSize(width: 44, height: SegmentedMetrics.cell.height), isSelected: skipsSilences == skips) {
            skipsSilences = skips
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .accessibilityLabel(Text(label))
        }
        .help(Text(label))
    }

    /// Cycles through the speeds on each click; it keeps the widest speed's width, so the controls never shift.
    private var speedButton: some View {
        Button {
            rate = Self.rate(after: rate)
        } label: {
            ZStack {
                ForEach(Self.rates, id: \.self) { Text("\(Self.format(rate: $0))×").hidden() }
                Text("\(Self.format(rate: rate))×")
            }
            .font(.system(size: 12, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(AppColors.text)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: ControlCorners.button, style: .continuous)
                    .fill(AppColors.button))
            .contentShape(RoundedRectangle(cornerRadius: ControlCorners.button, style: .continuous))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Playback speed")
    }

    /// Normalizes the recording's loudest sample to `normalizedPeak`, then adds `boost`.
    private func applyGain() {
        let normalization = loudest.map { $0 > 0 ? min(Self.normalizedPeak / $0, Self.maxNormalization) : 1 } ?? 1
        player.setGain(normalization * Self.boost)
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Spacer()
            Button("Delete") { perform(onDelete) }
                .buttonStyle(.appNeutral)
            Button {
                perform(onValidate)
            } label: {
                HStack(spacing: 6) {
                    Text("Validate")
                    Text(verbatim: "⌘↩").foregroundStyle(AppColors.accent.opacity(0.6))
                }
            }
            .buttonStyle(.appPrimary)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Validate (⌘↩)")
        }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func arrive() async {
        actionError = nil
        peaks = nil
        loudest = nil
        applyGain()
        if !Self.rates.contains(rate) { rate = 1 }
        speech = recording.readSpeechSpans()
        player.skippedSilences = skipsSilences ? speech : nil
        player.setRate(rate)
        player.load(recording.audio, autoplay: shouldAutoplay())
        let analysis = await Waveform.analysis(of: recording.audio)
        if !Task.isCancelled {
            peaks = analysis.peaks.isEmpty ? nil : analysis.peaks
            loudest = analysis.loudest
            applyGain()
        }
    }

    /// The speed after `rate` in `rates`, back to the first after the last one.
    private static func rate(after rate: Double) -> Double {
        rates.first { $0 > rate } ?? rates[0]
    }

    private static func format(rate: Double) -> String {
        rate.formatted(.number.precision(.fractionLength(0...2)))
    }
}

/// Waveform with the playback position. It reads the position itself, so only it redraws about 30 times a second while
/// playing, not the whole editor.
private struct PlaybackWaveform: View {
    let player: AudioPlayer
    let peaks: [Float]?
    let silences: [Range<Double>]

    var body: some View {
        WaveformView(
            peaks: peaks,
            progress: player.duration > 0 ? player.currentTime / player.duration : 0,
            silences: silences
        ) { fraction in
            player.play(from: fraction * player.duration)
        }
    }
}

/// Position and length of the recording; reads the position itself for the same reason as `PlaybackWaveform`.
private struct PlaybackClock: View {
    let player: AudioPlayer

    var body: some View {
        Text(verbatim: "\(player.currentTime.clockText) / \(player.duration.clockText)")
            .font(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(AppColors.textSecondary)
    }
}
