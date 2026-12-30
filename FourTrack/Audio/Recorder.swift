import AVFoundation
import FourTrackCore


/// Receives tap buffers on the audio tap thread, converts them to the 48 kHz
/// working format, writes them to a scratch file and keeps a live peak array
/// for the waveform. Thread-safe: the tap thread writes, the main thread reads
/// snapshots. One takes the microphone, and during a take through the speaker
/// another takes what is played.
///
/// A buffer that never arrives, or can't be converted, is replaced by the same
/// length of silence, so the rest of the take stays in time.
final class RecordingSink: @unchecked Sendable {
    let url: URL
    private let writer: CAFWriter
    private var converter: AVAudioConverter?
    private let inputFormat: AVAudioFormat
    /// What the converter gets: the input, or only the channels that are used.
    private let usedInput: AVAudioFormat
    /// What is written.
    private let output: AVAudioFormat
    private let channels: Channels
    private let lock = NSLock()
    private var peaks = PeakAccumulator()
    private var firstHostTime: UInt64?
    /// Where the next buffer should begin if none is missing.
    private var nextSampleTime: AVAudioFramePosition?
    private var nextHostSeconds: Double?
    private var filled: Int64 = 0
    private var failed = false
    private var finished = false

    enum Channels {
        /// Only the first, for a microphone.
        case first
        /// Every input of a multi-channel interface, added up.
        case mixed
        /// The first two as they are, for what the speaker plays.
        case stereo
    }

    init(url: URL, inputFormat: AVAudioFormat, channels: Channels = .first) throws {
        self.url = url
        self.inputFormat = inputFormat
        self.channels = channels
        let count: AVAudioChannelCount = channels == .stereo ? min(2, inputFormat.channelCount) : 1
        output = count == 2 ? EngineFormat.stereo : EngineFormat.mono
        writer = try CAFWriter(url: url, sampleRate: EngineFormat.sampleRate, channelCount: Int(count))
        if inputFormat.channelCount > count, inputFormat.commonFormat == .pcmFormatFloat32, !inputFormat.isInterleaved,
           let used = AVAudioFormat(standardFormatWithSampleRate: inputFormat.sampleRate, channels: count) {
            usedInput = used
        } else {
            usedInput = inputFormat
        }
        if usedInput.sampleRate != EngineFormat.sampleRate || usedInput.channelCount != count
            || usedInput.commonFormat != .pcmFormatFloat32 || (count > 1 && usedInput.isInterleaved) {
            converter = AVAudioConverter(from: usedInput, to: output)
            converter?.downmix = channels == .mixed
        }
    }

    /// Called from the tap.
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
                guard let converted = convert(buffer), let data = converted.floatChannelData else {
                    try writeSilence(inputFrames: length)
                    return
                }
                let count = Int(converted.frameLength)
                guard channels == .stereo else {
                    let samples = UnsafeBufferPointer(start: data[0], count: count)
                    try writer.write(samples)
                    peaks.append(samples)
                    return
                }
                let width = writer.channelCount
                try writer.write((0..<count * width).map { data[$0 % width][$0 / width] })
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
        let width = writer.channelCount
        let silence = [Float](repeating: 0, count: Int(min(left, 48_000)) * width)
        while left > 0 {
            let part = Int(min(left, 48_000))
            try silence.withUnsafeBufferPointer { samples in
                let samples = UnsafeBufferPointer(rebasing: samples[..<(part * width)])
                try writer.write(samples)
                if channels != .stereo { peaks.append(samples) }
            }
            left -= Int64(part)
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let buffer = usedChannels(buffer) else { return nil }
        guard let converter else { return buffer }
        let ratio = EngineFormat.sampleRate / usedInput.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return nil }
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

    /// The first channels, or every channel added up, so an instrument is heard
    /// at full level whichever input it's plugged into. A microphone that sends
    /// the same signal on two channels counts once.
    private func usedChannels(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard usedInput !== inputFormat else { return buffer }
        guard let data = buffer.floatChannelData,
              let out = AVAudioPCMBuffer(pcmFormat: usedInput, frameCapacity: buffer.frameLength),
              let mixed = out.floatChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        out.frameLength = buffer.frameLength
        for channel in 0..<Int(usedInput.channelCount) { mixed[channel].update(from: data[channel], count: frames) }
        guard channels == .mixed else { return out }
        for channel in 1..<Int(inputFormat.channelCount)
        where memcmp(data[channel], data[0], frames * MemoryLayout<Float>.size) != 0 {
            for i in 0..<frames { mixed[0][i] += data[channel][i] }
        }
        return out
    }

    /// Host time of the first captured sample, once audio has arrived.
    var firstSampleHostTime: UInt64? { lock.withLock { firstHostTime } }

    var framesWritten: Int64 { lock.withLock { writer.framesWritten } }

    /// Seconds of silence put in where audio went missing.
    var filledSeconds: Double { lock.withLock { Double(filled) / EngineFormat.sampleRate } }

    /// A write to the scratch file failed (the iPhone is out of storage).
    var didFail: Bool { lock.withLock { failed } }

    /// The file is closed: nothing more is added to it.
    var isFinished: Bool { lock.withLock { finished } }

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

extension RecordingSink {
    /// Frame of this recording at which `other` started, by the clock. nil
    /// until both have.
    func frame(whereStarts other: RecordingSink) -> Int64? {
        guard let own = firstSampleHostTime, let its = other.firstSampleHostTime else { return nil }
        let seconds = AVAudioTime.seconds(forHostTime: its) - AVAudioTime.seconds(forHostTime: own)
        return Int64((seconds * EngineFormat.sampleRate).rounded())
    }
}
