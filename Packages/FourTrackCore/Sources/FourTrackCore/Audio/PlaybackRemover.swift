import CPlayback
import Dispatch
import Foundation

/// Takes the playback out of a recording made through the phone's speaker, so
/// only what the person played or sang is left.
///
/// The microphone hears the person and the speaker. What was sent to the
/// speaker is known exactly, so the way it reached the microphone (its delay,
/// the speaker's sound, the room) can be learned from the take itself, and the
/// playback as it was heard there is subtracted. Nothing is ever turned down,
/// gated or filtered: the person's own sound only loses what matches the
/// playback, even while both sound at once. Echo cancellation made for phone
/// calls works the other way round and cuts into the performance.
///
/// How it learns: per frequency, by least squares over the whole take, with the
/// moments in which the person is loud counting little. Then a small correction
/// for each stretch of six seconds, in case the phone or the volume moved. A
/// correction, or the subtraction itself, is only used where it proves better
/// on audio it wasn't fitted to, so a take without playback stays as it is.
public enum PlaybackRemover {
    /// What the speaker was sent during the recording.
    public struct Playback: Sendable {
        public var url: URL
        /// The frame of the recording at which the first frame of `url` was
        /// played, as far as the clock knows. The delay on top of it is found.
        public var startFrame: Int64

        public init(url: URL, startFrame: Int64) {
            self.url = url
            self.startFrame = startFrame
        }
    }

    public enum Outcome: Equatable, Sendable {
        /// The result is in the output file, as long as the recording and in
        /// time with it. The delay is what the speaker, the air and the
        /// microphone added to `Playback.startFrame`.
        case removed(delayFrames: Int)
        /// The speaker was silent, or the microphone didn't pick it up. No
        /// file was written.
        case nothingToRemove
    }

    enum Problem: Error {
        case notANumber
    }

    /// Below this nothing audible left the speaker (-80 dB).
    static let silence: Float = 1e-4
    /// The delays that are looked for: the clock can be a little off, and some
    /// speaker paths are slow.
    static let delays = -7_200...16_800
    /// How clearly the playback has to stand out in the recording.
    static let leastClarity: Float = 8

    /// In less than a second there's too little to learn from.
    static let shortest = Int64(CAFFormat.defaultSampleRate)

    static let hop = Int(PB_HOP)
    static let frame = Int(PB_FRAME)
    private static let framesAtOnce = 64
    /// Frames from one stretch to the next; each overlaps the one before by half.
    private static let stretch = 70
    private static let passes = 4
    /// A long take doesn't teach more after this (about six minutes).
    private static let mostPartsToLearn = 128

    /// - Parameters:
    ///   - takesItsTime: asked again and again, from any thread. While it says
    ///     yes, half of one core does the work: iOS ends an app that works
    ///     harder than that in the background.
    ///   - progress: 0...1, from any thread.
    public static func remove(
        _ playback: Playback, from recording: URL, to output: URL,
        takesItsTime: (@Sendable () -> Bool)? = nil, progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> Outcome {
        let mic = try CAFReader(url: recording)
        let played = try CAFReader(url: playback.url)
        let total = mic.frameCount
        guard total >= shortest, played.frameCount > 0 else { return .nothingToRemove }

        let crew = try Crew(recording: recording, playback: playback.url, takesItsTime: takesItsTime)
        guard let levels = try measure(crew, frames: played.frameCount), levels.peak >= silence else { return .nothingToRemove }
        guard let delay = try findDelay(crew, startFrame: playback.startFrame, loudest: levels.loudest, total: total) else { return .nothingToRemove }

        // A frame earlier than the sound arrives, so the filter can reach back.
        let shift = playback.startFrame + Int64(delay) - 240
        let job = Job(crew: crew, total: total, shift: shift)
        job.model.setLevels(levels.means)
        let steps = Double(passes) + 2
        try job.measureMicrophone()
        for pass in 0..<passes {
            try job.learn { progress?((Double(pass) + $0) / steps) }
        }
        try job.render(to: output) { progress?((Double(passes) + 2 * $0) / steps) }
        return .removed(delayFrames: delay)
    }

    // MARK: Before it starts

    private struct Levels {
        var means: [Double]
        var peak: Float
        /// Where the playback is loudest, as frames of its file.
        var loudest: [Int64]
    }

    private static let block = 65_536

    private static func measure(_ crew: Crew, frames: Int64) throws -> Levels? {
        let warmup = Int(PB_WARMUP)
        let count = Int((frames + Int64(block) - 1) / Int64(block))
        var sums = [[Double]](repeating: [], count: count)
        var peaks = [Float](repeating: 0, count: count)
        let lock = NSLock()
        try crew.run(count) { worker, k in
            let start = Int64(k) * Int64(block)
            let length = Int(min(Int64(block), frames - start))
            let (left, right) = try worker.played.readStereo(from: start - Int64(warmup), count: warmup + length)
            var sum = [Double](repeating: 0, count: 1 + Int(PB_BANDS))
            var peak: Float = 0
            pb_measure(left, right, Int32(warmup), Int32(length), &sum, &peak)
            lock.whileLocked {
                sums[k] = sum
                peaks[k] = peak
            }
        }
        guard let peak = peaks.max() else { return nil }
        let means = (0...Int(PB_BANDS)).map { band in sums.reduce(0) { $0 + $1[band] } / Double(frames) }
        let loudest = sums.indices.sorted { sums[$0][0] > sums[$1][0] }.prefix(40).map { Int64($0) * Int64(block) }
        return Levels(means: means, peak: peak, loudest: loudest)
    }

    /// Finds the playback in the recording: the delay at which the two match
    /// best, most frequencies counting about the same. nil if it isn't there.
    private static func findDelay(_ crew: Crew, startFrame: Int64, loudest: [Int64], total: Int64) throws -> Int? {
        let bins = block / 2 + 1
        let middle = (delays.lowerBound + delays.upperBound) / 2
        var re = [Float](repeating: 0, count: bins), im = re
        let window = (0..<block).map { Float(sin(Double.pi * (Double($0) + 0.5) / Double(block))) }
        let fft = FFT(block)
        let lock = NSLock()
        try crew.run(loudest.count) { worker, k in
            let start = loudest[k]
            let at = start + startFrame + Int64(middle)
            guard at < total, at + Int64(block) > 0 else { return }
            var (left, right) = try worker.played.readStereo(from: start, count: block)
            var heard = try worker.mic.read(from: at, count: block)
            for i in 0..<block {
                left[i] = (left[i] + right[i]) * window[i]
                heard[i] *= window[i]
            }
            right = []
            let x = fft.forward(left), y = fft.forward(heard)
            var ownRe = [Float](repeating: 0, count: bins), ownIm = ownRe
            // Where a phone's speaker plays and its microphone hears: 400 Hz to 8 kHz.
            for f in block / 120..<block / 6 {
                let r = y.re[f] * x.re[f] + y.im[f] * x.im[f]
                let i = y.im[f] * x.re[f] - y.re[f] * x.im[f]
                let size = (r * r + i * i).squareRoot()
                guard size > 1e-12 else { continue }
                let weight = powf(size, -0.7)
                ownRe[f] = r * weight
                ownIm[f] = i * weight
            }
            lock.whileLocked {
                for f in 0..<bins {
                    re[f] += ownRe[f]
                    im[f] += ownIm[f]
                }
            }
        }
        let match = fft.inverse(re: re, im: im)
        var best = 0, top: Float = 0, sum: Float = 0
        for delay in delays {
            let v = abs(match[(delay - middle + block) % block])
            sum += v * v
            if v > top { (top, best) = (v, delay) }
        }
        let typical = (sum / Float(delays.count)).squareRoot()
        return typical > 0 && top >= leastClarity * typical ? best : nil
    }

    // MARK: The work

    private final class Job {
        let crew: Crew
        let model = Model()
        private let total: Int64
        private let shift: Int64
        private let frames: Int
        private let usable: [UInt8]
        private var sums = Sums()

        init(crew: Crew, total: Int64, shift: Int64) {
            self.crew = crew
            self.total = total
            self.shift = shift
            // The first frame ends just inside the recording, so every sample is
            // in as many frames as any other.
            let frames = Int((total + Int64(frame - hop) + Int64(hop) - 1) / Int64(hop))
            self.frames = frames
            // Frames that hang over either end only see part of the playback.
            let edge = frame / hop - 1
            // The less there is to learn from, the simpler the model has to be, or
            // it would mistake the person for playback.
            pb_model_set_size(model.pointer, frames < 35 ? 1 : frames < 100 ? 5 : frames < 190 ? 9 : PB_SIZE)
            usable = (0..<frames).map { frames <= 40 || ($0 >= edge && $0 < frames - edge) ? 1 : 0 }
        }

        private func start(_ t: Int) -> Int64 { Int64(t * hop) - Int64(frame - hop) }

        private func readMic(_ worker: Worker, _ range: Range<Int>) throws -> [Float] {
            try worker.mic.read(from: start(range.lowerBound - 1), count: (range.count + 1) * hop + frame)
        }

        private func load(_ worker: Worker, _ range: Range<Int>) throws {
            let mic = try readMic(worker, range)
            let before = Int(PB_BEFORE), after = Int(PB_AFTER), warmup = Int(PB_WARMUP)
            let (left, right) = try worker.played.readStereo(
                from: start(range.lowerBound - before) - Int64(warmup) - shift,
                count: warmup + (range.count + before + after - 1) * hop + frame
            )
            pb_load(worker.work.pointer, model.pointer, mic, left, right, Int32(range.count))
        }

        /// Evenly spread over a long take, all of a normal one.
        private lazy var parts: [Range<Int>] = {
            let all = stride(from: 0, to: frames, by: framesAtOnce).map { $0..<min(frames, $0 + framesAtOnce) }
            let step = max(1, (all.count + mostPartsToLearn - 1) / mostPartsToLearn)
            return stride(from: 0, to: all.count, by: step).map { all[$0] }
        }()

        /// Adds up what `body` finds in every part of the take, in order, so the
        /// result doesn't depend on how many cores there are.
        private func addUp(progress: ((Double) -> Void)? = nil, _ body: (Worker, Range<Int>, Sums) throws -> Void) throws -> Sums {
            let parts = parts
            let all = Sums()
            for batch in stride(from: 0, to: parts.count, by: crew.workers.count) {
                let count = min(crew.workers.count, parts.count - batch)
                try crew.run(count) { worker, k in
                    pb_sums_clear(crew.sums[k].pointer)
                    try body(worker, parts[batch + k], crew.sums[k])
                }
                for k in 0..<count { pb_sums_add(all.pointer, crew.sums[k].pointer) }
                progress?(Double(batch + count) / Double(parts.count))
            }
            return all
        }

        func measureMicrophone() throws {
            let power = try addUp { worker, range, sums in
                pb_load_mic(worker.work.pointer, try self.readMic(worker, range), Int32(range.count))
                pb_add_power(worker.work.pointer, sums.pointer)
            }
            pb_model_set_power(model.pointer, power.pointer)
        }

        func learn(progress: (Double) -> Void) throws {
            sums = try withoutActuallyEscaping(progress) { progress in try addUp(progress: progress) { worker, range, sums in
                try self.load(worker, range)
                pb_learn(worker.work.pointer, self.model.pointer, Array(self.usable[range]), sums.pointer)
            } }
            pb_model_solve(model.pointer, sums.pointer)
        }

        func render(to output: URL, progress: (Double) -> Void) throws {
            let writer = try CAFWriter(url: output, sampleRate: CAFFormat.defaultSampleRate)
            let stretches = max(1, (frames - 1) / stretch)
            var heard = [[Float]](repeating: [], count: crew.workers.count)
            // The playback from `written` on, as far as it's known.
            var pending: [Float] = []
            var pendingStart = start(0)
            let lock = NSLock()
            for batch in stride(from: 0, to: stretches, by: crew.workers.count) {
                let count = min(crew.workers.count, stretches - batch)
                try crew.run(count) { worker, k in
                    let s = batch + k
                    let first = s * stretch
                    let range = first..<(s == stretches - 1 ? self.frames : first + 2 * stretch)
                    try self.load(worker, range)
                    var out = [Float](repeating: 0, count: (range.count - 1) * hop + frame)
                    pb_render(
                        worker.work.pointer, self.model.pointer, self.sums.pointer, Array(self.usable[range]),
                        1, Int32(stretch), s > 0 ? 1 : 0, s < stretches - 1 ? 1 : 0, &out
                    )
                    lock.whileLocked { heard[k] = out }
                }
                for k in 0..<count {
                    let s = batch + k
                    let at = Int(start(s * stretch) - pendingStart)
                    if pending.count < at + heard[k].count { pending += [Float](repeating: 0, count: at + heard[k].count - pending.count) }
                    for i in heard[k].indices { pending[at + i] += heard[k][i] }
                    heard[k] = []
                    // The next stretch adds nothing before its own first frame.
                    let end = s == stretches - 1 ? total : min(total, start((s + 1) * stretch))
                    let done = Int(end - pendingStart)
                    guard done > 0 else { continue }
                    let skip = Int(max(0, -pendingStart))
                    if done > skip { try write(pending[skip..<done], from: pendingStart + Int64(skip), to: writer) }
                    pending.removeSubrange(..<done)
                    pendingStart = end
                }
                progress(Double(batch + count) / Double(stretches))
            }
            try writer.finish()
        }

        /// The recording without `playback`. Where the microphone delivered
        /// nothing the take stays silent, or the playback would turn up there.
        private func write(_ playback: ArraySlice<Float>, from start: Int64, to writer: CAFWriter) throws {
            var out = try crew.workers[0].mic.read(from: start, count: playback.count)
            var silent = 0
            for (i, heard) in zip(out.indices, playback) {
                // Something in the playback was broken. The recording isn't.
                guard heard.isFinite else { throw Problem.notANumber }
                let dry = out[i]
                out[i] = dry - heard
                silent = dry == 0 ? silent + 1 : 0
                if silent == 240 {
                    for k in i - 239...i { out[k] = 0 }
                } else if silent > 240 {
                    out[i] = 0
                }
            }
            try writer.write(out)
        }
    }

    // MARK: Workers

    private final class Work {
        let pointer: OpaquePointer
        init(frames: Int) { pointer = pb_work_create(Int32(frames)) }
        deinit { pb_work_destroy(pointer) }
    }

    private final class Sums {
        let pointer: OpaquePointer = pb_sums_create()
        deinit { pb_sums_destroy(pointer) }
    }

    private final class Model {
        let pointer: OpaquePointer = pb_model_create()
        deinit { pb_model_destroy(pointer) }
        func setLevels(_ means: [Double]) { pb_model_set_levels(pointer, means) }
    }

    /// Files and memory of one thread.
    private final class Worker {
        let mic: CAFReader
        let played: CAFReader
        lazy var work = Work(frames: 2 * PlaybackRemover.stretch)

        init(recording: URL, playback: URL) throws {
            mic = try CAFReader(url: recording)
            played = try CAFReader(url: playback)
        }
    }

    private final class Crew {
        let workers: [Worker]
        let sums: [Sums]

        private let takesItsTime: (@Sendable () -> Bool)?

        init(recording: URL, playback: URL, takesItsTime: (@Sendable () -> Bool)?) throws {
            self.takesItsTime = takesItsTime
            // More than this would only cost memory, about 40 MB each.
            let count = min(6, max(1, ProcessInfo.processInfo.activeProcessorCount))
            workers = try (0..<count).map { _ in try Worker(recording: recording, playback: playback) }
            sums = (0..<count).map { _ in Sums() }
        }

        /// Runs `body` for 0..<count, each worker taking the next one when it's
        /// done. Throws the first error.
        func run(_ count: Int, _ body: (Worker, Int) throws -> Void) throws {
            let lock = NSLock()
            var next = 0
            var problem: Error?
            DispatchQueue.concurrentPerform(iterations: min(count, workers.count)) { w in
                while true {
                    let slowly = takesItsTime?() ?? false
                    if slowly, w > 0 {
                        // The first one does it alone for now.
                        guard lock.whileLocked({ problem == nil && next < count }) else { return }
                        Thread.sleep(forTimeInterval: 0.05)
                        continue
                    }
                    let began = DispatchTime.now().uptimeNanoseconds
                    let task: Int? = lock.whileLocked { () -> Int? in
                        guard problem == nil, next < count else { return nil }
                        next += 1
                        return next - 1
                    }
                    guard let task else { return }
                    do {
                        try body(workers[w], task)
                    } catch {
                        lock.whileLocked { problem = problem ?? error }
                    }
                    if slowly { Thread.sleep(forTimeInterval: Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9) }
                }
            }
            if let problem { throw problem }
        }
    }

    private final class FFT {
        private let n: Int
        private let pointer: OpaquePointer

        init(_ n: Int) {
            self.n = n
            pointer = pb_fft_create(Int32(n))
        }

        deinit { pb_fft_destroy(pointer) }

        func forward(_ x: [Float]) -> (re: [Float], im: [Float]) {
            var re = [Float](repeating: 0, count: n / 2 + 1), im = re
            var scratch = [Float](repeating: 0, count: 2 * n)
            pb_fft_forward(pointer, x, &re, &im, &scratch)
            return (re, im)
        }

        func inverse(re: [Float], im: [Float]) -> [Float] {
            var x = [Float](repeating: 0, count: n)
            var scratch = [Float](repeating: 0, count: 2 * n)
            pb_fft_inverse(pointer, re, im, &x, &scratch)
            return x
        }
    }
}

private extension NSLock {
    /// `withLock`, which Linux doesn't have yet.
    func whileLocked<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
