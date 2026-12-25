import AVFoundation
import FourTrackCore

/// "Calibrate" helper: plays clicks, records them back through the mic, and
/// measures how late they arrive relative to when they were rendered. The
/// result is the full round-trip compensation for the current route.
@MainActor
enum LatencyCalibrator {
    static let clickCount = 6
    static let bpm = 100.0

    enum Failure: LocalizedError {
        case notHeard
        /// Something else took over the audio before all clicks had played.
        case interrupted
        var errorDescription: String? {
            switch self {
            case .notHeard:
                return "Couldn't hear the clicks. Turn the volume up, or hold the headphones next to the microphone, and try again."
            case .interrupted:
                return "The clicks were interrupted. Try again."
            }
        }
    }

    /// Returns the measured compensation in seconds.
    static func run(engine: MixerEngine, scratchURL: URL, route: AudioRouteKind) async throws -> Double {
        let silent = Project(name: "Calibration")
        let clicks = MetronomeSettings(enabled: true, bpm: bpm, countInBars: 0, beatsPerBar: 1, volume: 1)

        var sink: RecordingSink?
        defer {
            // Whatever happened, the microphone is let go. Only this recording is
            // ever stopped here, never a take that was started since.
            if let sink, engine.recordingSink === sink { engine.stopRecording() }
            try? FileManager.default.removeItem(at: scratchURL)
        }
        _ = try engine.startRecording(
            trackIndex: 0,
            from: 0,
            project: silent,
            scratchURL: scratchURL,
            latency: 0,
            route: route,
            // Echo cancellation would remove the very clicks being measured.
            echoCancellation: false,
            metronome: clicks,
            playsTracks: false
        )
        sink = engine.recordingSink
        let beatSeconds = 60 / bpm
        try await Task.sleep(nanoseconds: UInt64((Double(clickCount) * beatSeconds + 0.6) * 1_000_000_000))
        guard let sink, engine.recordingSink === sink, engine.state == .recording,
              let result = engine.stopRecording() else { throw Failure.interrupted }

        let placement = result.plan.placement(firstSampleHost: result.sink.firstSampleHostTime)
        let url = result.sink.url
        let count = clickCount
        let tempo = bpm
        let delay: Int? = try await Task.detached(priority: .userInitiated) {
            let reader = try CAFReader(url: url)
            let all = try reader.read(from: placement.skip, count: Int(max(0, reader.frameCount - placement.skip)))
            let sampleRate = CAFFormat.defaultSampleRate
            let clickFrames = ClickTrack.beats(from: 0, to: Int64(Double(count) * beatSeconds * sampleRate), bpm: tempo, beatsPerBar: 1)
                .map { Int($0.frame) }
            return LatencyCalibration.measureDelay(
                recorded: all,
                clickFrames: clickFrames,
                template: ClickTrack.click(accent: true),
                maxDelayFrames: Int(0.4 * sampleRate)
            )
        }.value
        guard let delay else { throw Failure.notHeard }
        return Double(delay) / CAFFormat.defaultSampleRate
    }
}
