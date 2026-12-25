import AVFoundation
import FourTrackCore


/// Receives input-tap buffers on the audio tap thread, converts them to the
/// 48 kHz mono working format, writes them to the scratch file and keeps a
/// live peak array for the waveform. Thread-safe: the tap thread writes,
/// the main thread reads snapshots.
///
/// A buffer that never arrives, or can't be converted, is replaced by the same
/// length of silence, so the rest of the take stays in time.
final class RecordingSink: @unchecked Sendable {
    let url: URL
    private let writer: CAFWriter
    private var converter: AVAudioConverter?
    private let inputFormat: AVAudioFormat
    /// What the converter gets: the input, or its channels already made mono.
    private let monoInput: AVAudioFormat
    private let mixesChannels: Bool
    private let lock = NSLock()
    private var peaks = PeakAccumulator()
    private var firstHostTime: UInt64?
    /// Where the next buffer should begin if none is missing.
    private var nextSampleTime: AVAudioFramePosition?
    private var nextHostSeconds: Double?
    private var filled: Int64 = 0
    private var failed = false
    private var finished = false

    /// `mixesChannels`: record every input of a multi-channel interface.
    /// Otherwise only the first is used, which is the processed one when echo
    /// cancellation is on.
    init(url: URL, inputFormat: AVAudioFormat, mixesChannels: Bool = false) throws {
        self.url = url
        self.inputFormat = inputFormat
        self.mixesChannels = mixesChannels
        writer = try CAFWriter(url: url, sampleRate: EngineFormat.sampleRate)
        if inputFormat.channelCount > 1, inputFormat.commonFormat == .pcmFormatFloat32, !inputFormat.isInterleaved,
           let mono = AVAudioFormat(standardFormatWithSampleRate: inputFormat.sampleRate, channels: 1) {
            monoInput = mono
        } else {
            monoInput = inputFormat
        }
        if monoInput.sampleRate != EngineFormat.sampleRate || monoInput.channelCount != 1 || monoInput.commonFormat != .pcmFormatFloat32 {
            converter = AVAudioConverter(from: monoInput, to: EngineFormat.mono)
            converter?.downmix = mixesChannels
        }
    }

    /// Called from the input tap.
    func append(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        lock.withLock {
            guard !finished, !failed, buffer.frameLength > 0 else { return }
            if firstHostTime == nil {
                firstHostTime = time.isHostTimeValid ? time.hostTime : mach_absolute_time()
            }
            let missing = missingFrames(before: time)
            let length = Int64(buffer.frameLength)
            nextSampleTime = time.isSampleTimeValid ? time.sampleTime + length : nil
            nextHostSeconds = time.isHostTimeValid
                ? AVAudioTime.seconds(forHostTime: time.hostTime) + Double(length) / inputFormat.sampleRate
                : nil
            do {
                try writeSilence(inputFrames: missing)
                guard let mono = convert(buffer), let data = mono.floatChannelData else {
                    try writeSilence(inputFrames: length)
                    return
                }
                let samples = UnsafeBufferPointer(start: data[0], count: Int(mono.frameLength))
                try writer.write(samples)
                peaks.append(samples)
            } catch {
                failed = true
            }
        }
    }

    /// Input frames lost between the last buffer and one that starts at `time`.
    /// The sample count is exact but can restart, and the clock always runs on
    /// but isn't exact, so a gap in the count only counts when the clock agrees,
    /// and one in the clock alone has to be clearly longer than its jitter.
    private func missingFrames(before time: AVAudioTime) -> Int64 {
        let rate = inputFormat.sampleRate
        let counted = nextSampleTime.flatMap { time.isSampleTimeValid ? time.sampleTime - $0 : nil }
        let elapsed = nextHostSeconds.flatMap { next in
            time.isHostTimeValid ? Int64(((AVAudioTime.seconds(forHostTime: time.hostTime) - next) * rate).rounded()) : nil
        }
        if let counted, let elapsed, abs(counted - elapsed) <= Int64(rate * 0.002) {
            return counted > Int64(rate * 0.003) ? counted : 0
        }
        guard let gap = elapsed ?? counted, gap > Int64(rate * (counted == 0 ? 0.050 : 0.010)) else { return 0 }
        return gap
    }

    private func writeSilence(inputFrames: Int64) throws {
        guard inputFrames > 0 else { return }
        var left = Int64((Double(inputFrames) * EngineFormat.sampleRate / inputFormat.sampleRate).rounded())
        filled += left
        let silence = [Float](repeating: 0, count: Int(min(left, 48_000)))
        while left > 0 {
            let part = Int(min(left, Int64(silence.count)))
            try silence.withUnsafeBufferPointer { samples in
                let samples = UnsafeBufferPointer(rebasing: samples[..<part])
                try writer.write(samples)
                peaks.append(samples)
            }
            left -= Int64(part)
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let buffer = singleChannel(buffer) else { return nil }
        guard let converter else { return buffer }
        let ratio = EngineFormat.sampleRate / monoInput.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: EngineFormat.mono, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        let status = converter.convert(to: out, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }
        return status == .error ? nil : out
    }

    /// The first channel, or every channel added up, so an instrument is heard
    /// at full level whichever input it's plugged into. A microphone that sends
    /// the same signal on two channels counts once.
    private func singleChannel(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard monoInput !== inputFormat else { return buffer }
        guard let data = buffer.floatChannelData,
              let out = AVAudioPCMBuffer(pcmFormat: monoInput, frameCapacity: buffer.frameLength),
              let mixed = out.floatChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        out.frameLength = buffer.frameLength
        mixed[0].update(from: data[0], count: frames)
        guard mixesChannels else { return out }
        for channel in 1..<Int(inputFormat.channelCount)
        where memcmp(data[channel], data[0], frames * MemoryLayout<Float>.size) != 0 {
            for i in 0..<frames { mixed[0][i] += data[channel][i] }
        }
        return out
    }

    /// Host time of the first captured sample, once audio has arrived.
    var firstSampleHostTime: UInt64? { lock.withLock { firstHostTime } }

    var framesWritten: Int64 { lock.withLock { writer.framesWritten } }

    /// Seconds of silence put in where the microphone's audio went missing.
    var filledSeconds: Double { lock.withLock { Double(filled) / EngineFormat.sampleRate } }

    /// A write to the scratch file failed (the iPhone is out of storage).
    var didFail: Bool { lock.withLock { failed } }

    /// Finished peaks from `index` on, and the one that is still filling up.
    /// Only the new ones, so a long take costs no more per update than a short one.
    func livePeaks(from index: Int) -> (finished: [Float], pending: Float?) {
        lock.withLock {
            let all = peaks.peaks
            guard index <= all.count else { return ([], nil) }
            return (Array(all[index...]), peaks.pending)
        }
    }

    /// Flushes and closes the scratch file. Safe to call more than once.
    func finish() throws {
        try lock.withLock {
            guard !finished else { return }
            finished = true
            try writer.finish()
        }
    }
}

/// Timing for one recording pass, captured when it starts.
struct RecordingPlan {
    let trackIndex: Int
    /// Timeline frame of the playhead when record was pressed.
    let startFrame: Int64
    /// Host time at which timeline `startFrame` is rendered by the players.
    let startHostTime: UInt64
    /// Round-trip compensation in seconds for the route in use.
    let latency: Double
    let route: AudioRouteKind
    let inputGainDB: Double

    /// Where the scratch recording goes on the timeline. The scratch file's
    /// frame 0 was captured at `firstSampleHost`; a sound the performer made
    /// in time with timeline `startFrame` arrives `latency` later, so we skip
    /// everything before that point.
    func placement(firstSampleHost: UInt64?) -> (skip: Int64, insert: Int64) {
        guard let firstSampleHost else {
            return (Int64((latency * EngineFormat.sampleRate).rounded()), startFrame)
        }
        let startSec = AVAudioTime.seconds(forHostTime: startHostTime)
        let firstSec = AVAudioTime.seconds(forHostTime: firstSampleHost)
        let offsetFrames = Int64(((startSec - firstSec + latency) * EngineFormat.sampleRate).rounded())
        if offsetFrames >= 0 {
            return (offsetFrames, startFrame)
        }
        // Capture began after the timeline start (should not happen, since the
        // tap is installed before playback starts): place it later instead.
        return (0, startFrame - offsetFrames)
    }
}
