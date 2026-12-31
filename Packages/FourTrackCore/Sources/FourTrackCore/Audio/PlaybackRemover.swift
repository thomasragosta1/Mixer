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
/// gated or filtered. Echo cancellation made for phone calls works the other
/// way round and cuts into the performance.
///
/// The danger is a person who plays the same notes as the playback: a note
/// both hold could be taken for playback. So there is a single way from the
/// speaker to the microphone for the whole take, which has to explain every
/// frequency at once, and it's learned in very long frames (2.7 s): there a
/// held note is a few frequencies among thousands, and counts as little as
/// that. The beginnings of notes, noise and different notes decide. Only if the
/// phone was moved during the take there are two ways, before and after that.
///
/// Before anything is taken out, one half of the take has to confirm what was
/// learned from the other. If it doesn't, or if nobody could tell the two
/// apart, the take stays as it was recorded.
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
        /// The speaker was silent, the microphone didn't pick it up, or it
        /// can't be told from what the person played. No file was written.
        case nothingToRemove
    }

    enum Problem: Error {
        case notANumber
    }

    /// Below this nothing audible left the speaker (-80 dB).
    static let silence = 1e-4
    /// In less than a second there's too little to learn from.
    static let shortest = Int64(CAFFormat.defaultSampleRate)

    /// How much likelier the playback has to make the recording, as a
    /// logarithm. Takes without any in them reach 50, the faintest that was
    /// there 300.
    private static let clear = 150.0
    /// When every wrong delay makes the recording less likely, both play the
    /// same few notes and chance can look like playback. Then it takes more.
    private static let sameNotes = -50.0, clearDespiteSameNotes = 3_500.0
    /// Sound arrives after it was sent, and not a quarter of a second later.
    private static let plausibleDelays = -480...12_000
    /// What isn't clear at once may be after a first try, but then by far.
    private static let clearInTheEnd = 40_000.0
    /// How low the speaker may play, in Hz. The one that makes the recording
    /// likelier is taken: a speaker that plays lower leaves its low notes in
    /// otherwise, and with one that doesn't, low notes of the person that the
    /// playback has too could be mistaken for it.
    private static let lowest = [300.0, 150.0]

    static let hop = Int(PB_HOP)
    static let frame = Int(PB_FRAME)
    /// Frames learned from at a time, and rendered at a time.
    private static let framesAtOnce = 8
    /// A long take doesn't teach more after this (about three minutes).
    private static let mostPartsToLearn = 32
    /// How much of the person may be at stake (`pb_at_stake`). When both hold
    /// the same notes on the same sound, nobody can say for sure whose they
    /// are. In simulated takes with more than this the person lost up to 8 dB in
    /// a third of an octave; with less mostly under one, in a few up to 3 dB,
    /// all of them with playback that was louder than the person.
    private static let mostAtStake = 0.02
    /// From here on the phone was moved (`pb_moved`): by the whole way, or by
    /// the echoes of the room alone. Those change at every place, also when the
    /// speaker and the microphone, which move together, sound the same.
    private static let moved = 1.5, movedByEchoes = 0.7
    /// The first tap that is an echo, 2 ms after the sound itself.
    private static let firstEcho = PB_LEAD + 96
    /// Frames to each side of that moment in which one side may take over from
    /// the other, and the samples it takes (0.1 s).
    private static let changeoverReach = 8, changeoverFade = 4_800

    /// - Parameters:
    ///   - takesItsTime: asked again and again, from any thread. While it says
    ///     yes, half of one core does the work: iOS ends an app that works
    ///     harder than that in the background.
    ///   - progress: 0...1, from any thread.
    public static func remove(
        _ playback: Playback, from recording: URL, to output: URL,
        takesItsTime: (@Sendable () -> Bool)? = nil, progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> Outcome {
        let crew = try Crew(recording: recording, playback: playback.url, takesItsTime: takesItsTime)
        guard crew.mic.frameCount >= shortest, crew.played.frameCount > 0 else { return .nothingToRemove }
        guard let sent = try measure(crew), sent.peak >= silence else { return .nothingToRemove }

        let whole = try Job(Take(crew: crew, startFrame: playback.startFrame, sent: sent, progress: Progress(report: progress)))
        guard let delay = try whole.find() else { return .nothingToRemove }
        if let part = try whole.begin(), let two = try sides(of: whole, movedAt: part) {
            try render([two.before, two.after], to: output)
            return .removed(delayFrames: two.delay)
        }
        guard try whole.learn() else { return .nothingToRemove }
        try render([whole], to: output)
        return .removed(delayFrames: delay)
    }

    /// The phone was moved, or something else changed at once: then what comes
    /// before and after is learned like two takes. nil if one of the two can't
    /// be cleaned by itself; the whole take may still be.
    private static func sides(of whole: Job, movedAt part: Int) throws -> (before: Job, after: Job, delay: Int)? {
        let take = whole.take
        take.progress.expect(twoSides: true)
        defer { take.progress.expect(twoSides: false) }
        let before = Job(take, only: 0..<part)
        guard let delay = try before.find(), try before.learn() else { return nil }
        let after = Job(take, only: part..<take.parts.count)
        guard try after.find() != nil, try after.learn() else { return nil }
        return (before, after, delay)
    }

    // MARK: What was sent to the speaker

    private struct Sent {
        var peak: Double
        /// For `pb_model_set_levels`.
        var levels: [Double]
        /// Left and right differ.
        var isStereo: Bool
    }

    private static func measure(_ crew: Crew) throws -> Sent? {
        let block = 1 << 19, warmup = Int(PB_WARMUP)
        let frames = Int(crew.played.frameCount)
        var sums = [Double](repeating: 0, count: Int(PB_MEASURED))

        func round(_ means: [Double]?) throws {
            try crew.run((frames + block - 1) / block) { worker, k in
                let count = min(block, frames - k * block)
                let (left, right) = try worker.played.readStereo(from: Int64(k * block - warmup), count: warmup + count)
                var own = [Double](repeating: 0, count: sums.count)
                pb_measure(left, right, Int32(warmup), Int32(count), means, &own)
                return own
            } inOrder: { own in
                for i in own.indices { sums[i] = i == PB_MEASURED - 1 ? max(sums[i], own[i]) : sums[i] + own[i] }
            }
        }
        try round(nil)
        let power = [max(sums[1], 1e-30), max(sums[3], 1e-30)]
        let means = [sums[0] / power[0], sums[2] / power[1]]
        try round(means)
        guard sums.allSatisfy(\.isFinite) else { throw Problem.notANumber }
        let logs = [sums[4] / power[0], sums[6] / power[1]]
        let spread = [sums[5] / power[0] - logs[0] * logs[0], sums[7] / power[1] - logs[1] * logs[1]]
        // A side 70 dB below the middle is only rounding.
        return Sent(peak: sums[Int(PB_MEASURED) - 1], levels: means + logs + spread, isStereo: sums[9] > 1e-7 * sums[8])
    }

    // MARK: The work

    /// The recording and what is known about it from the start.
    private final class Take {
        let crew: Crew
        let plan = Plan()
        let progress: Progress
        let startFrame: Int64
        let sent: Sent
        let total: Int64
        /// The middle of frame t is at t * hop.
        let frames: Int
        /// 0 for frames in which the microphone missed something.
        let usable: [Double]
        /// Power per sample that is always taken to be there besides the playback.
        let floor: Double
        let parts: [Range<Int>]

        init(crew: Crew, startFrame: Int64, sent: Sent, progress: Progress) throws {
            self.crew = crew
            self.startFrame = startFrame
            self.sent = sent
            self.progress = progress
            total = crew.mic.frameCount
            let total = total

            let hops = Int((total + Int64(hop) - 1) / Int64(hop)), frames = hops + 1
            self.frames = frames
            var run: Int32 = 0, power = 0.0
            var missing = [Int]()
            for k in 0..<hops {
                let mic = try crew.mic.read(from: Int64(k * hop), count: Int(min(Int64(hop), total - Int64(k * hop))))
                missing.append(Int(pb_inspect(mic, Int32(mic.count), &run, &power)))
            }
            guard power.isFinite else { throw Problem.notANumber }
            floor = 1e-6 * power / Double(total)
            usable = (0..<frames).map { t in
                missing[max(0, t - 2)..<min(hops, t + 2)].reduce(0, +) * 20 > frame ? 0 : 1
            }

            var parts = stride(from: 0, to: frames, by: framesAtOnce).map { $0..<min(frames, $0 + framesAtOnce) }
            if parts.count > 1, let last = parts.last, last.count < 3 {
                parts.removeLast(2)
                parts.append(last.lowerBound - framesAtOnce..<last.upperBound)
            }
            self.parts = parts
        }
    }

    /// Learns the way from the speaker to the microphone from a take, or from
    /// one side of it.
    private final class Job {
        let take: Take
        private let crew: Crew
        private let plan: Plan
        private let model: Model
        private let progress: Progress
        private let total: Int64, frames: Int, usable: [Double]
        /// Where the playback's first sample is in the recording, less the lead.
        private var shift: Int64 = 0
        /// Those of the take's parts that are learned from: evenly spread over
        /// a long take, all of a normal one.
        private let lessons: [Range<Int>]
        /// Frames of the take that this can be asked for.
        let covers: Range<Int>
        /// The volume over the take, PB_BANDS for each frame. Each thread writes its own frames.
        private let gains: UnsafeMutableBufferPointer<Float>
        private var volumeMoves = false
        /// The playback was found at once.
        private var isClear = false
        /// What the first round of `learn` found, if `begin` did it already.
        private var begun: Sums?

        /// `only`: the parts of the side to learn from. What it can be asked for
        /// goes a little further, to where the other side may begin.
        init(_ take: Take, only side: Range<Int>? = nil) {
            self.take = take
            crew = take.crew
            plan = take.plan
            progress = take.progress
            total = take.total
            frames = take.frames
            usable = take.usable
            model = Model(channels: take.sent.isStereo ? 2 : 1)
            pb_model_set_levels(model.pointer, take.sent.levels)
            let own = take.parts[side ?? 0..<take.parts.count]
            let step = (own.count + mostPartsToLearn - 1) / mostPartsToLearn
            lessons = stride(from: own.startIndex, to: own.endIndex, by: step).map { own[$0] }
            covers = side == nil ? 0..<frames
                : max(0, own.first!.lowerBound - changeoverReach)..<min(frames, own.last!.upperBound + changeoverReach)
            gains = .allocate(capacity: frames * Int(PB_BANDS))
            gains.initialize(repeating: 0)
        }

        deinit { gains.deallocate() }

        // MARK: Reading

        private func readPlayed(_ worker: Worker, from start: Int64, count: Int) throws -> (left: [Float], right: [Float]) {
            try worker.played.readStereo(from: start - Int64(PB_BEFORE) - shift, count: Int(PB_BEFORE) + count + Int(PB_AFTER))
        }

        /// Adds up what `body` finds in the parts, in order, so the result
        /// doesn't depend on how many cores there are. `each` gets to see them
        /// one by one, in order too.
        private func addUp(
            _ parts: [Range<Int>], each: ((Sums) -> Void)? = nil, _ body: (Worker, Range<Int>, Sums) throws -> Void
        ) throws -> Sums {
            let all = Sums(), pool = Pool()
            all.use { pb_sums_clear($0, model.pointer) }
            try crew.run(parts.count) { worker, k in
                let sums = pool.take()
                sums.use { pb_sums_clear($0, model.pointer) }
                try body(worker, parts[k], sums)
                return sums
            } inOrder: { sums in
                each?(sums)
                all.use { all in sums.use { pb_sums_add(all, $0) } }
                pool.giveBack(sums)
            }
            return all
        }

        @discardableResult
        private func learn(_ what: Int, from parts: [Range<Int>], each: ((Sums) -> Void)? = nil) throws -> Sums {
            let context = what & (Int(PB_GAINS) | Int(PB_STEADY)) == 0 ? 0 : 2
            return try addUp(parts, each: each) { worker, own, sums in
                let loaded = max(0, own.lowerBound - context)..<min(frames, own.upperBound + context)
                let start = Int64(loaded.lowerBound * hop - frame / 2), count = (loaded.count - 1) * hop + frame
                let mic = try worker.mic.read(from: start, count: count)
                let (left, right) = try readPlayed(worker, from: start, count: count)
                sums.use {
                    pb_learn(
                        plan.pointer, model.pointer, mic, left, right, Int64(loaded.lowerBound * hop), total, Int32(loaded.count),
                        Int32(own.lowerBound - loaded.lowerBound), Int32(own.upperBound - loaded.lowerBound),
                        Array(usable[loaded]), Int32(what), $0, gains.baseAddress
                    )
                }
            }
        }

        /// The recording without the playback, from a multiple of `hop` on.
        func rendered(_ worker: Worker, from start: Int64, count: Int, gains: Bool? = nil) throws -> [Float] {
            let gains = gains ?? volumeMoves
            let mic = try worker.mic.read(from: start, count: count)
            let (left, right) = try readPlayed(worker, from: start, count: count)
            var out = [Float](repeating: 0, count: count)
            pb_render(
                plan.pointer, model.pointer, mic, left, right, start, Int32(count), total,
                gains ? UnsafePointer(self.gains.baseAddress) : nil, Int32(frames), &out
            )
            return out
        }

        // MARK: Is it there?

        private struct Match {
            var found: pb_found
            /// Power of the microphone over that of the playback.
            var ratio: Double
        }

        private func search(knowingThePath: Bool) throws -> Match {
            struct Part {
                var cross = [Double](repeating: 0, count: 2 * Int(PB_DELAYS))
                var spectrum = [Double](repeating: 0, count: Int(PB_BINS))
                var power = [0.0, 0.0]
                mutating func add(_ other: Part) {
                    for i in cross.indices { cross[i] += other.cross[i] }
                    for i in spectrum.indices { spectrum[i] += other.spectrum[i] }
                    for i in power.indices { power[i] += other.power[i] }
                }
            }
            var all = Part()
            let before = Int64(PB_SCAN_BEFORE), scale = pb_model_scale(model.pointer)
            try crew.run(lessons.count) { worker, k in
                let first = Int64(lessons[k].lowerBound * hop), start = first - Int64(frame / 2)
                let count = (lessons[k].count - 1) * hop + frame
                let mic = try worker.mic.read(from: start, count: count)
                var rest = mic
                if knowingThePath {
                    rest = try rendered(worker, from: start, count: count, gains: false)
                    // Outside the recording there is nothing to be left.
                    for i in rest.indices.prefix(Int(max(0, -start))) { rest[i] = 0 }
                    for i in rest.indices.suffix(Int(max(0, start + Int64(count) - total))) { rest[i] = 0 }
                }
                let (left, right) = try worker.played.readStereo(from: start - before - take.startFrame, count: count + Int(before) - Int(PB_FIRST_DELAY))
                var part = Part()
                pb_scan(
                    plan.pointer, model.pointer, mic, rest, left, right, first, Int32(lessons[k].count),
                    knowingThePath ? 0.01 * scale : 0, &part.cross, &part.spectrum, &part.power
                )
                return part
            } inOrder: { all.add($0) }
            let ratio = all.power[0] / max(all.power[1], 1e-30)
            return Match(found: pb_find_delay(plan.pointer, all.cross, all.spectrum, knowingThePath ? scale : ratio), ratio: ratio)
        }

        /// Finds the playback in the recording and learns a first path. nil if
        /// it isn't there, or can't be told from the person.
        func find() throws -> Int? {
            pb_model_reset(model.pointer, take.floor)
            let tries = try lowest.map { hz in
                pb_model_set_lowest(model.pointer, hz)
                return (hz: hz, match: try search(knowingThePath: false))
            }
            let best = tries.dropFirst().reduce(tries[0]) { $1.match.found.evidence > $0.match.found.evidence ? $1 : $0 }
            pb_model_set_lowest(model.pointer, best.hz)
            let first = best.match
            progress.advance(by: 0.06)
            var found = first.found
            let easy = found.elsewhere > sameNotes && plausibleDelays.contains(Int(found.delay))
            isClear = found.evidence >= (easy ? clear : clearDespiteSameNotes)
            if isClear {
                try start(at: Int(found.delay), ratio: first.ratio, passes: 2)
                return Int(found.delay)
            }
            // With a first idea of the path it's known where the person is
            // loud, and the playback stands out more.
            for _ in 0..<3 {
                let tried = found.delay
                try start(at: Int(tried), ratio: first.ratio, passes: 3)
                found = try search(knowingThePath: true).found
                if abs(found.delay - tried) <= Int32(PB_LEAD) { break }
            }
            guard found.evidence >= clearInTheEnd, found.evidence >= 2 * found.elsewhere else { return nil }
            let sameChord = try learn(Int(PB_STEADY), from: lessons).use { pb_same_chord($0) != 0 }
            return sameChord ? nil : Int(found.delay)
        }

        private func start(at delay: Int, ratio: Double, passes: Int) throws {
            // A quarter of a millisecond later than found: the middle of the search's step.
            shift = take.startFrame + Int64(delay) + 12 - Int64(PB_LEAD)
            pb_model_reset(model.pointer, take.floor)
            for pass in 0..<passes {
                try learn(Int(PB_PATH), from: lessons).use { sums in
                    if pass == 0 { pb_model_begin(model.pointer, sums, ratio) }
                    pb_solve_path(plan.pointer, model.pointer, sums, Int32(pass))
                }
                progress.advance(by: 0.12)
            }
        }

        // MARK: Learning it well

        private static let path = Int(PB_PATH), level = Int(PB_LEVEL), volume = Int(PB_GAINS), stake = Int(PB_STAKE)
        private static let rounds = [level | path, level | path, level | path | volume, path | volume | stake]

        /// The first round of `learn`. On the way it finds out whether the way
        /// from the speaker to the microphone changed during the take. Then it
        /// returns the first of the take's parts after that.
        func begin() throws -> Int? {
            guard lessons.count >= 4 else { return nil }
            var pulls = [Float]()
            let length = Int(PB_TAPS) * (take.sent.isStereo ? 2 : 1)
            pulls.reserveCapacity(length * lessons.count)
            begun = try learn(Self.rounds[0], from: lessons, each: { sums in
                pulls.append(contentsOf: [Float](unsafeUninitializedCapacity: length) { pull, count in
                    sums.use { pb_path_pull($0, self.model.pointer, pull.baseAddress) }
                    count = length
                })
            })
            for (first, limit) in [(0, moved), (firstEcho, movedByEchoes)] {
                var after: Int32 = 0
                if pb_moved(pulls, Int32(lessons.count), take.sent.isStereo ? 2 : 1, first, &after) > limit {
                    return take.parts.firstIndex(of: lessons[Int(after)])
                }
            }
            return nil
        }

        /// False if too much of the person is at stake to take anything out.
        func learn() throws -> Bool {
            for (round, what) in Self.rounds.enumerated() {
                let what = round == 3 && !volumeMoves ? what & ~Self.volume : what
                let sums: Sums
                if round == 0, let first = begun {
                    sums = first
                    begun = nil
                } else {
                    sums = try learn(what, from: lessons)
                }
                if what & Self.stake != 0, sums.use(pb_at_stake) > mostAtStake { return false }
                sums.use { sums in
                    if what & Self.volume != 0 { volumeMoves = pb_choose_gains(model.pointer, sums) != 0 }
                    if what & Self.level != 0 { pb_solve_level(model.pointer, sums) }
                    pb_solve_path(plan.pointer, model.pointer, sums, Int32(3 + round))
                }
                if round == 0 { pb_model_widen(model.pointer) }
                progress.advance(by: 0.13)
            }
            if volumeMoves { try learn(Self.volume, from: take.parts.filter { $0.overlaps(covers) }) }
            return true
        }
    }

    // MARK: Taking it out

    /// `jobs`: one for the whole take, or one for each side of it.
    private static func render(_ jobs: [Job], to output: URL) throws {
        let take = jobs[0].take, total = take.total
        let over = jobs.count == 2 ? try changeover(from: jobs[0], to: jobs[1]) : .max
        let writer = try CAFWriter(url: output, sampleRate: CAFFormat.defaultSampleRate)
        let stretch = framesAtOnce * hop, margin = Int64(PB_GAP), fade = Int64(changeoverFade / 2)
        let stretches = Int((total + Int64(stretch) - 1) / Int64(stretch))
        let rest = take.progress.left
        try take.crew.run(stretches) { worker, k in
            let start = Int64(k * stretch), count = Int(min(Int64(stretch), total - start))
            let whole = (count + hop - 1) / hop * hop
            var out: [Float]
            if start + Int64(count) <= over - fade || jobs.count == 1 {
                out = try jobs[0].rendered(worker, from: start, count: whole)
            } else if start >= over + fade {
                out = try jobs[1].rendered(worker, from: start, count: whole)
            } else {
                out = try jobs[0].rendered(worker, from: start, count: whole)
                let next = try jobs[1].rendered(worker, from: start, count: whole)
                for i in out.indices {
                    let part = Float(start + Int64(i) - over) / Float(changeoverFade) + 0.5
                    out[i] += min(max(part, 0), 1) * (next[i] - out[i])
                }
            }
            out.removeLast(out.count - count)
            let mic = try worker.mic.read(from: start - margin, count: count + 2 * Int(margin))
            guard pb_keep_gaps(mic, Int32(count), &out) != 0 else { throw Problem.notANumber }
            return out
        } inOrder: { out in
            try writer.write(out)
            take.progress.advance(by: rest / Double(stretches))
        }
        try writer.finish()
    }

    /// The sample at which one side takes over from the other: near where they
    /// meet, and so that the least is left.
    private static func changeover(from before: Job, to after: Job) throws -> Int64 {
        let take = before.take
        let near = after.covers.lowerBound..<min(before.covers.upperBound, take.frames - 1)
        let start = Int64(near.lowerBound * hop), end = min(take.total, Int64(near.upperBound * hop))
        let sides = try [before, after].map { job in
            var out = [Float]()
            try take.crew.run(near.count) { worker, k in
                try job.rendered(worker, from: start + Int64(k * hop), count: hop)
            } inOrder: { out += $0 }
            return out
        }
        return start + Int64(pb_changeover(sides[0], sides[1], Int32(end - start)))
    }

    /// How far it is. Never goes back, never says it's done before it is.
    private final class Progress {
        private let report: (@Sendable (Double) -> Void)?
        private var done = 0.0
        private var pace = 1.0
        var left: Double { 1 - done }

        init(report: (@Sendable (Double) -> Void)?) { self.report = report }

        /// Learning two sides takes twice as long as learning a take.
        func expect(twoSides: Bool) {
            pace = twoSides ? 0.45 * left : 1
        }

        func advance(by step: Double) {
            // Extra rounds share what is left.
            done += min(step * pace, 0.5 * left)
            report?(done)
        }
    }

    // MARK: Memory of the C code

    // The plan and the model belong to a job, which is there while it works.
    private final class Plan {
        let pointer: OpaquePointer = pb_plan_create()
        deinit { pb_plan_destroy(pointer) }
    }

    private final class Model {
        let pointer: OpaquePointer
        init(channels: Int32) { pointer = pb_model_create(channels) }
        deinit { pb_model_destroy(pointer) }
    }

    private final class Sums {
        private let pointer: OpaquePointer = pb_sums_create()
        deinit { pb_sums_destroy(pointer) }

        /// The memory, for as long as `body` runs. Swift may let go of an object
        /// once nobody mentions it any more, even if C still works with what it
        /// holds.
        func use<R>(_ body: (OpaquePointer) throws -> R) rethrows -> R {
            try withExtendedLifetime(self) { try body(pointer) }
        }
    }

    /// Sums are big (13 MB), so they're used again.
    private final class Pool {
        private let lock = NSLock()
        private var idle: [Sums] = []

        func take() -> Sums {
            lock.lock()
            defer { lock.unlock() }
            return idle.popLast() ?? Sums()
        }

        func giveBack(_ sums: Sums) {
            lock.lock()
            defer { lock.unlock() }
            idle.append(sums)
        }
    }

    // MARK: Workers

    /// The files, for one thread.
    private final class Worker {
        let mic: CAFReader
        let played: CAFReader

        init(recording: URL, playback: URL) throws {
            mic = try CAFReader(url: recording)
            played = try CAFReader(url: playback)
        }
    }

    private final class Crew {
        private let workers: [Worker]
        private let takesItsTime: (@Sendable () -> Bool)?
        var mic: CAFReader { workers[0].mic }
        var played: CAFReader { workers[0].played }

        init(recording: URL, playback: URL, takesItsTime: (@Sendable () -> Bool)?) throws {
            self.takesItsTime = takesItsTime
            // iPhones have two fast cores. More threads than this would mostly
            // cost memory, about 100 MB each.
            let count = min(3, max(1, ProcessInfo.processInfo.activeProcessorCount))
            workers = try (0..<count).map { _ in try Worker(recording: recording, playback: playback) }
        }

        /// Runs `work` for 0..<count, each worker taking the next one when it's
        /// done, and hands over the results one at a time and in order. Throws
        /// the first error.
        func run<Result>(_ count: Int, _ work: (Worker, Int) throws -> Result, inOrder handOver: (Result) throws -> Void) throws {
            let state = NSCondition()
            var next = 0, handedOver = 0
            var waiting: [Int: Result] = [:]
            var problem: Error?
            /// The next piece of work. Nobody runs far ahead of a slow core, or
            /// the results would pile up.
            func nextTask(_ worker: Int) -> Int? {
                state.lock()
                defer { state.unlock() }
                while problem == nil, next < count {
                    if worker > 0, takesItsTime?() == true {
                        // The first one does it alone for now.
                        _ = state.wait(until: Date(timeIntervalSinceNow: 0.05))
                    } else if next > handedOver + workers.count {
                        state.wait()
                    } else {
                        next += 1
                        return next - 1
                    }
                }
                return nil
            }
            DispatchQueue.concurrentPerform(iterations: min(count, workers.count)) { w in
                while let task = nextTask(w) {
                    let began = DispatchTime.now().uptimeNanoseconds
                    let result = Swift.Result { try work(workers[w], task) }
                    state.lock()
                    do {
                        waiting[task] = try result.get()
                        while problem == nil, let result = waiting.removeValue(forKey: handedOver) {
                            try handOver(result)
                            handedOver += 1
                        }
                    } catch {
                        problem = problem ?? error
                    }
                    state.broadcast()
                    state.unlock()
                    if takesItsTime?() == true {
                        Thread.sleep(forTimeInterval: Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9)
                    }
                }
            }
            if let problem { throw problem }
        }
    }
}
