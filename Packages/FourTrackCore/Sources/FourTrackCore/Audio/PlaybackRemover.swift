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
        /// The result would be a lot louder than the recording.
        case tooLoud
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
    private static let framesAtOnce = 8, stretch = framesAtOnce * hop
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
    /// A lesson with less than this of the power of the loudest one says next to
    /// nothing about the way, which looks like another way.
    private static let tooQuiet = 0.01
    /// A lesson with less than this of the clearest one's clarity may have
    /// moments in which the playback can't be heard.
    private static let faint = 0.1
    /// The playback can't be heard in a frame that gets louder by this much
    /// (dB) when it's taken out.
    private static let makesLouder = 2.0
    /// To stop taking it out for a while has to be worth this, in dB x frames.
    private static let changeCost = 4.0
    /// When the volume is followed: how far down (dB) counts as silent, how much
    /// quieter (dB) a frame must get for the playback to be there all the same,
    /// and the most that one frame can say.
    private static let silentVolume = -17.0, makesQuieter = -0.2, mostPerFrame = 10.0
    /// Samples it takes one side to take over from the other (0.1 s).
    private static let changeoverFade = 4_800

    /// - Parameters:
    ///   - takesItsTime: asked again and again, from any thread. While it says
    ///     yes, half of one core does the work: iOS ends an app that works
    ///     harder than that in the background.
    ///   - progress: 0...1, from any thread.
    public static func remove(
        _ playback: Playback, from recording: URL, to output: URL,
        takesItsTime: (@Sendable () -> Bool)? = nil, progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> Outcome {
        try remove(playback, from: recording, to: output, learningFrom: mostPartsToLearn, takesItsTime: takesItsTime, progress: progress)
    }

    /// `most`: parts of the take. The tests use fewer, for short takes that are
    /// treated like long ones.
    static func remove(
        _ playback: Playback, from recording: URL, to output: URL, learningFrom most: Int,
        takesItsTime: (@Sendable () -> Bool)? = nil, progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> Outcome {
        let crew = try Crew(recording: recording, playback: playback.url, takesItsTime: takesItsTime)
        guard crew.mic.frameCount >= shortest, crew.played.frameCount > 0 else { return .nothingToRemove }
        guard let sent = try measure(crew), sent.peak >= silence else { return .nothingToRemove }

        let whole = try Job(Take(crew: crew, startFrame: playback.startFrame, sent: sent, mostLessons: most, progress: Progress(report: progress)))
        guard let delay = try whole.find() else { return .nothingToRemove }
        if let move = try whole.begin(), let sides = try sides(of: whole, around: move) {
            try render(sides.before, sides.after, changingWithin: sides.near, to: output)
            return .removed(delayFrames: sides.delay)
        }
        guard try whole.learn() else { return .nothingToRemove }
        try render(whole, whole, to: output)
        return .removed(delayFrames: delay)
    }

    /// The two sides of a moment in which something changed, and the frames in
    /// which that moment is.
    private typealias Sides = (before: Job, after: Job, near: Range<Int>, delay: Int)

    /// The phone was moved, or something else changed at once: then what comes
    /// before and after is learned like two takes. `move`: the last part before
    /// that moment and the first one after it that are known to be on one side.
    /// nil if one of the two can't be cleaned by itself; the whole take may
    /// still be.
    private static func sides(of whole: Job, around move: ClosedRange<Int>) throws -> Sides? {
        let take = whole.take, parts = take.parts
        take.progress.expect(twoSides: true)
        defer { take.progress.expect(twoSides: false) }
        let near = parts[move.lowerBound].lowerBound..<parts[move.upperBound].upperBound
        let before = Job(take, only: 0..<move.lowerBound + 1, covers: 0..<near.upperBound)
        guard let delay = try before.find(), try before.learn() else { return nil }
        let after = Job(take, only: move.upperBound..<parts.count, covers: near.lowerBound..<take.frames)
        guard try after.find() != nil, try after.learn() else { return nil }
        return (before, after, near, delay)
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
        let mostLessons: Int

        init(crew: Crew, startFrame: Int64, sent: Sent, mostLessons: Int, progress: Progress) throws {
            self.crew = crew
            self.mostLessons = mostLessons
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
        private let total: Int64, frames: Int
        /// 0 for frames that aren't learned from: the microphone missed
        /// something, or the playback can't be heard.
        private var usable: [Double]
        /// Where the playback can't be heard, because the volume was all the
        /// way down. Nothing is taken out there.
        private var silences: [Range<Int64>] = []
        /// The same in frames, which is only about where.
        private var silentFrames: [Range<Int>] = []
        /// Lessons that are left out although the playback is in them. The way
        /// may be another one there.
        private var quiet: [Range<Int>] = []
        /// Where the playback's first sample is in the recording, less the lead.
        private var shift: Int64 = 0
        /// Those of the take's parts that are learned from: evenly spread over
        /// a long take, all of a normal one.
        private let lessons: [Range<Int>]
        /// Frames of the take that this can be asked for.
        private let covers: Range<Int>
        /// The volume over the take, PB_BANDS for each frame. Each thread writes its own frames.
        private let gains: UnsafeMutableBufferPointer<Float>
        private var volumeMoves = false
        /// The playback was found at once.
        private var isClear = false
        /// Whether each of the lessons can say anything about the way: something
        /// was played, not much quieter than in the others, and the microphone
        /// was on.
        private var isTelling: [Bool]
        /// What the first round of `learn` found, if `begin` did it already.
        private var begun: Sums?

        /// `only`: the parts of the side to learn from. What it can be asked for
        /// goes further, to where the other side may begin.
        init(_ take: Take, only side: Range<Int>? = nil, covers: Range<Int>? = nil) {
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
            let step = (own.count + take.mostLessons - 1) / take.mostLessons
            lessons = stride(from: own.startIndex, to: own.endIndex, by: step).map { own[$0] }
            isTelling = lessons.map { _ in false }
            self.covers = covers ?? 0..<frames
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
                var mic = try worker.mic.read(from: start, count: count)
                // Nothing is expected where the microphone gave nothing.
                for silence in silences {
                    let from = max(silence.lowerBound - start, 0), to = min(silence.upperBound - start, Int64(count))
                    for i in stride(from: from, to: to, by: 1) { mic[Int(i)] = 0 }
                }
                let (left, right) = try readPlayed(worker, from: start, count: count)
                sums.use {
                    pb_learn(
                        plan.pointer, model.pointer, mic, left, right, Int64(loaded.lowerBound * hop), total, Int32(loaded.count),
                        Int32(own.lowerBound - loaded.lowerBound), Int32(own.upperBound - loaded.lowerBound),
                        Array(take.usable[loaded]), Array(usable[loaded]), Int32(what), $0, gains.baseAddress
                    )
                }
            }
        }

        /// The recording without the playback, from a multiple of `hop` on.
        func rendered(_ worker: Worker, from start: Int64, count: Int) throws -> [Float] {
            let whole = (count + hop - 1) / hop * hop
            let mic = try worker.mic.read(from: start, count: whole)
            var out = try without(mic, worker, from: start, gains: volumeMoves)
            for silence in silences where silence.lowerBound < start + Int64(count) && silence.upperBound > start {
                let fade = Float(changeoverFade)
                for i in out.indices {
                    let at = start + Int64(i)
                    let share = min(Float(at - silence.lowerBound), Float(silence.upperBound - at), fade) / fade
                    if share > 0 { out[i] += share * (mic[i] - out[i]) }
                }
            }
            return Array(out.prefix(count))
        }

        /// `mic`: the recording from `start` on.
        private func without(_ mic: [Float], _ worker: Worker, from start: Int64, gains: Bool) throws -> [Float] {
            let (left, right) = try readPlayed(worker, from: start, count: mic.count)
            var out = [Float](repeating: 0, count: mic.count)
            pb_render(
                plan.pointer, model.pointer, mic, left, right, start, Int32(mic.count), total,
                gains ? UnsafePointer(self.gains.baseAddress) : nil, Int32(frames), &out
            )
            // Outside the recording there is nothing to be left.
            for i in out.indices.prefix(Int(max(0, -start))) { out[i] = 0 }
            for i in out.indices.suffix(Int(max(0, start + Int64(mic.count) - total))) { out[i] = 0 }
            return out
        }

        /// How much louder each frame is without what would be taken out, in
        /// dB. 0 for all that aren't in `parts`.
        private func louder(_ parts: [Range<Int>], gains: Bool) throws -> [Double] {
            try compare(parts) { mic, worker, start in [(mic, try without(mic, worker, from: start, gains: gains))] }[0]
        }

        /// How much louder the second of two sounds is in each frame, in dB, for
        /// each pair that `sounds` gives. 0 for all that aren't in `parts`.
        private func compare(_ parts: [Range<Int>], _ sounds: ([Float], Worker, Int64) throws -> [([Float], [Float])]) throws -> [[Double]] {
            var all = [[Double]]()
            try crew.run(parts.count) { (worker: Worker, k: Int) -> (Range<Int>, [[Double]]) in
                let start = Int64(parts[k].lowerBound * hop - frame / 2), count = (parts[k].count - 1) * hop + frame
                let mic = try worker.mic.read(from: start, count: count)
                return (parts[k], try sounds(mic, worker, start).map { first, second in
                    var own = [Double](repeating: 0, count: parts[k].count)
                    pb_louder(plan.pointer, model.pointer, first, second, Int32(own.count), &own)
                    return own
                })
            } inOrder: { part, own in
                if all.isEmpty { all = own.map { _ in [Double](repeating: 0, count: frames) } }
                for i in own.indices { all[i].replaceSubrange(part, with: own[i]) }
                progress.advance(by: 0.04 / Double(parts.count))
            }
            return all
        }

        // MARK: Is it there?

        /// What a scan of one lesson, or of all, adds up to.
        private struct Scan {
            var cross = [Double](repeating: 0, count: 2 * Int(PB_DELAYS))
            var spectrum = [Double](repeating: 0, count: Int(PB_BINS))
            var power = [0.0, 0.0]
            var isTelling = false

            mutating func add(_ other: Scan) {
                for i in cross.indices { cross[i] += other.cross[i] }
                for i in spectrum.indices { spectrum[i] += other.spectrum[i] }
                for i in power.indices { power[i] += other.power[i] }
            }
        }

        private struct Match {
            var found: pb_found
            /// Power of the microphone over that of the playback.
            var ratio: Double
            /// How clearly each of the lessons has the playback in it at that
            /// delay, compared to how clearly it could.
            var clarity: [Double]
            var scans: [Scan]
        }

        /// `damp`: how much of the playback is always taken to be left.
        private func search(knowingThePath: Bool, damp: Double) throws -> Match {
            var all = Scan(), parts = [Scan]()
            let before = Int64(PB_SCAN_BEFORE), scale = pb_model_scale(model.pointer)
            try crew.run(lessons.count) { worker, k in
                let first = Int64(lessons[k].lowerBound * hop), start = first - Int64(frame / 2)
                let count = (lessons[k].count - 1) * hop + frame
                let mic = try worker.mic.read(from: start, count: count)
                let rest = knowingThePath ? try without(mic, worker, from: start, gains: false) : mic
                let (left, right) = try worker.played.readStereo(from: start - before - take.startFrame, count: count + Int(before) - Int(PB_FIRST_DELAY))
                var part = Scan()
                part.isTelling = usable[lessons[k]].contains(1)
                    && (left.contains { Double(abs($0)) >= silence } || right.contains { Double(abs($0)) >= silence })
                pb_scan(
                    plan.pointer, model.pointer, mic, rest, left, right, first, Int32(lessons[k].count),
                    Array(usable[lessons[k]]), damp, &part.cross, &part.spectrum, &part.power
                )
                return part
            } inOrder: { part in
                all.add(part)
                parts.append(part)
            }
            let loudest = parts.map { $0.power[1] }.max() ?? 0
            isTelling = parts.map { $0.isTelling && $0.power[1] >= tooQuiet * loudest }
            let ratio = all.power[0] / max(all.power[1], 1e-30), expected = knowingThePath ? scale : ratio
            let found = pb_find_delay(plan.pointer, all.cross, all.spectrum, expected)
            let clarity = parts.map { pb_clarity(plan.pointer, $0.cross, $0.spectrum, expected, found.delay) }
            return Match(found: found, ratio: ratio, clarity: clarity, scans: parts)
        }

        private struct Try {
            let hz: Double, match: Match
        }

        private func isClear(_ found: pb_found) -> Bool {
            let easy = found.elsewhere > sameNotes && plausibleDelays.contains(Int(found.delay))
            return found.evidence >= (easy ? clear : clearDespiteSameNotes)
        }

        /// What only those lessons say that have the playback in them for sure.
        /// nil unless at least two do, at the same delay: with this many tries,
        /// one alone could be chance.
        private func onlyWhereClear(_ match: Match) throws -> Match? {
            func find(_ scan: Scan) -> (found: pb_found, ratio: Double) {
                let ratio = scan.power[0] / max(scan.power[1], 1e-30)
                return (pb_find_delay(plan.pointer, scan.cross, scan.spectrum, ratio), ratio)
            }
            let telling = match.scans.filter(\.isTelling)
            var clearOnes = [(scan: Scan, found: pb_found)]()
            try crew.run(telling.count) { _, k in
                (telling[k], find(telling[k]).found)
            } inOrder: { one in
                if isClear(one.1) { clearOnes.append(one) }
            }
            guard let best = clearOnes.max(by: { $0.found.evidence < $1.found.evidence }) else { return nil }
            let agreeing = clearOnes.filter { abs($0.found.delay - best.found.delay) <= Int32(PB_LEAD) }
            guard agreeing.count >= 2 else { return nil }
            var sum = Scan()
            for one in agreeing { sum.add(one.scan) }
            let (found, ratio) = find(sum)
            let clarity = match.scans.map { pb_clarity(plan.pointer, $0.cross, $0.spectrum, ratio, found.delay) }
            return Match(found: found, ratio: ratio, clarity: clarity, scans: match.scans)
        }

        /// Finds the playback in the recording and learns a first path. nil if
        /// it isn't there, or can't be told from the person.
        func find() throws -> Int? {
            pb_model_reset(model.pointer, take.floor)
            func tries(damp: Double) throws -> [Try] {
                try lowest.map { hz in
                    pb_model_set_lowest(model.pointer, hz)
                    return Try(hz: hz, match: try search(knowingThePath: false, damp: damp))
                }
            }
            func likeliest(_ tries: [Try]) -> Try {
                tries.dropFirst().reduce(tries[0]) { $1.match.found.evidence > $0.match.found.evidence ? $1 : $0 }
            }
            var all = try tries(damp: 0)
            var first = likeliest(all)
            guard isTelling.contains(true) else { return nil }
            if !isClear(first.match.found) {
                // Moments in which the microphone hears next to nothing count
                // most, but if the volume was all the way down then, they hide
                // the playback in the others.
                let again = try tries(damp: 0.01 * first.match.ratio)
                all += again
                if isClear(likeliest(again).match.found) {
                    first = likeliest(again)
                } else {
                    // Or it's only looked for where it's heard.
                    let inParts = try all.compactMap { one in
                        try onlyWhereClear(one.match).map { Try(hz: one.hz, match: $0) }
                    }
                    if !inParts.isEmpty { first = likeliest(inParts) }
                }
            }
            pb_model_set_lowest(model.pointer, first.hz)
            isClear = isClear(first.match.found)
            progress.advance(by: 0.06)
            var found = first.match.found
            var ratio = first.match.ratio
            if isClear {
                let clarity = zip(first.match.clarity, isTelling).filter(\.1).map(\.0)
                if clarity.min()! < faint * clarity.max()! {
                    // Those that don't have it only blur what the others say.
                    if let better = try onlyWhereClear(first.match), better.found.evidence > found.evidence {
                        found = better.found
                        ratio = better.ratio
                        try leaveOutSilences(better)
                    } else {
                        try leaveOutSilences(first.match)
                    }
                }
                try start(at: Int(found.delay), ratio: ratio, passes: 2)
                return Int(found.delay)
            }
            // With a first idea of the path it's known where the person is
            // loud, and the playback stands out more.
            for _ in 0..<3 {
                let tried = found.delay
                try start(at: Int(tried), ratio: ratio, passes: 3)
                found = try search(knowingThePath: true, damp: 0.01 * pb_model_scale(model.pointer)).found
                if abs(found.delay - tried) <= Int32(PB_LEAD) { break }
            }
            guard found.evidence >= clearInTheEnd, found.evidence >= 2 * found.elsewhere else { return nil }
            let sameChord = try learn(Int(PB_STEADY), from: lessons).use { pb_same_chord($0) != 0 }
            return sameChord ? nil : Int(found.delay)
        }

        private func setDelay(_ delay: Int) {
            // A quarter of a millisecond later than found: the middle of the search's step.
            shift = take.startFrame + Int64(delay) + 12 - Int64(PB_LEAD)
            pb_model_reset(model.pointer, take.floor)
        }

        private func start(at delay: Int, ratio: Double, passes: Int) throws {
            setDelay(delay)
            for pass in 0..<passes {
                try learn(Int(PB_PATH), from: lessons).use { sums in
                    if pass == 0 { pb_model_begin(model.pointer, sums, ratio) }
                    pb_solve_path(plan.pointer, model.pointer, sums, Int32(pass))
                }
                progress.advance(by: 0.12)
            }
        }

        // MARK: The volume all the way down

        /// Keeps frames in which the playback can't be heard from being learned
        /// from. They are often the quietest ones, which count most, and say
        /// that nothing reaches the microphone.
        private func leaveOutSilences(_ match: Match) throws {
            let delay = Int(match.found.delay), ratio = match.ratio
            // A path that all frames have the same say in is too weak, but where
            // the playback can't be heard it still makes things louder. Without
            // those frames the next one is better.
            for _ in 0..<3 {
                setDelay(delay)
                pb_model_set_scale(model.pointer, ratio)
                try learn(Int(PB_PATH) | Int(PB_EVENLY), from: lessons).use { sums in
                    pb_model_begin(model.pointer, sums, ratio)
                    pb_solve_path(plan.pointer, model.pointer, sums, 0)
                }
                let louder = try louder(lessons, gains: false), known = usable
                for t in usable.indices { usable[t] = louder[t] > makesLouder ? 0 : take.usable[t] }
                if usable == known { break }
            }
            let leftOut = lessons.indices.filter { k in isTelling[k] && !usable[lessons[k]].contains(where: { $0 > 0 }) }
            try crew.run(leftOut.count) { _, i in
                isHeard(in: match.scans[leftOut[i]], at: delay, ratio) ? leftOut[i] : nil
            } inOrder: { heard in
                // Turned down a lot, or with a hand on the microphone, it's
                // quieter than that path says but still there.
                if let heard { quiet.append(lessons[heard]) }
            }
            for k in leftOut where !quiet.contains(lessons[k]) { isTelling[k] = false }
            // From here on as if this hadn't happened.
            pb_model_set_scale(model.pointer, 0)
        }

        /// Whether the playback is in one lesson, up to 40 dB quieter than in all.
        private func isHeard(in scan: Scan, at delay: Int, _ ratio: Double) -> Bool {
            (0...4).contains { step in
                let found = pb_find_delay(plan.pointer, scan.cross, scan.spectrum, ratio * pow(10, -Double(step)))
                return found.evidence >= clear && abs(Int(found.delay) - delay) <= Int(PB_LEAD)
            }
        }

        /// With the volume followed, taking the playback out makes hardly any
        /// frame louder. This is as if it wasn't followed, but far below 0 where
        /// the playback is quieter and still there.
        private func louderWithoutVolume(_ parts: [Range<Int>]) throws -> [Double] {
            let all = try compare(parts) { mic, worker, start in
                let atFull = try without(mic, worker, from: start, gains: false)
                let asHeard = try without(mic, worker, from: start, gains: true)
                let takenAtFull: [Float] = zip(mic, atFull).map { $0 - $1 }
                let takenAsHeard: [Float] = zip(mic, asHeard).map { $0 - $1 }
                return [(mic, asHeard), (mic, atFull), (takenAtFull, takenAsHeard)]
            }
            return (0..<frames).map { t in
                if all[0][t] < makesQuieter { return -mostPerFrame }
                return min(max(all[1][t], silentVolume - all[2][t], -mostPerFrame), mostPerFrame)
            }
        }

        /// The stretches in which taking the playback out makes things louder.
        private func findSilences() throws {
            let parts = take.parts.filter { $0.overlaps(covers) }
            let louder = volumeMoves ? try louderWithoutVolume(parts) : try louder(parts, gains: false)
            silentFrames = PlaybackRemover.silentStretches(louder)
        }

        /// Where exactly the silences begin and end, with the volume as it's known.
        private func findEdges() throws {
            silences = try silentFrames.compactMap { silent in
                let from = try edge(at: silent.lowerBound, silentAfter: true), to = try edge(at: silent.upperBound, silentAfter: false)
                // The two are looked for apart, so those of a short one can cross.
                return from < to ? from..<to : nil
            }
        }

        /// The sample near the start of frame `t` at which it's best to change.
        private func edge(at t: Int, silentAfter: Bool) throws -> Int64 {
            guard t > 0 else { return -Int64(changeoverFade) }
            guard t < frames else { return total + Int64(changeoverFade) }
            // A frame reaches two hops to each side, and counts as silent only
            // when hardly any of the playback is left in it.
            let before = silentAfter ? 4 : 1, after = silentAfter ? 1 : 4
            let start = Int64(max(0, t - before) * hop), end = min(total, Int64((t + after) * hop))
            var change = 0
            try crew.run(1) { (worker: Worker, _: Int) -> [[Float]] in
                let mic = try worker.mic.read(from: start, count: Int(end - start) + hop - 1)
                let out = try without(Array(mic.prefix(mic.count / hop * hop)), worker, from: start, gains: volumeMoves)
                return silentAfter ? [out, mic] : [mic, out]
            } inOrder: { sides in
                change = Int(pb_middle_of_change(sides[0], sides[1], Int32(end - start)))
            }
            return start + Int64(change) + Int64(silentAfter ? -changeoverFade / 2 : changeoverFade / 2)
        }

        // MARK: Learning it well

        private static let path = Int(PB_PATH), level = Int(PB_LEVEL), volume = Int(PB_GAINS), stake = Int(PB_STAKE)
        private static let rounds = [level | path, level | path, level | path | volume, path | volume | stake]

        /// The first round of `learn`. On the way it finds out whether the way
        /// from the speaker to the microphone changed during the take. Then it
        /// returns the last of the take's parts before that and the first one
        /// after it. In a long take there may be others in between, which it
        /// knows nothing about.
        func begin() throws -> ClosedRange<Int>? {
            let telling = zip(lessons, isTelling).filter(\.1).map(\.0)
            guard telling.count >= 4 else { return nil }
            var pulls = [Float]()
            let length = Int(PB_TAPS) * (take.sent.isStereo ? 2 : 1)
            pulls.reserveCapacity(length * telling.count)
            var isTelling = isTelling.makeIterator()
            for lesson in quiet { usable.replaceSubrange(lesson, with: take.usable[lesson]) }
            defer {
                // A way for the whole take is learned better without them.
                if !quiet.isEmpty {
                    for lesson in quiet { usable.replaceSubrange(lesson, with: lesson.map { _ in 0 }) }
                    begun = nil
                }
            }
            begun = try learn(Self.rounds[0], from: lessons, each: { sums in
                guard isTelling.next() == true else { return }
                pulls.append(contentsOf: [Float](unsafeUninitializedCapacity: length) { pull, count in
                    sums.use { pb_path_pull($0, self.model.pointer, pull.baseAddress) }
                    count = length
                })
            })
            for (first, limit) in [(0, moved), (firstEcho, movedByEchoes)] {
                var after: Int32 = 0
                if pb_moved(pulls, Int32(telling.count), take.sent.isStereo ? 2 : 1, first, &after) > limit {
                    return take.parts.firstIndex(of: telling[Int(after) - 1])!...take.parts.firstIndex(of: telling[Int(after)])!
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
                progress.advance(by: 0.1)
            }
            // Without a way there would be nothing to take out.
            guard pb_has_path(model.pointer) != 0 else { return false }
            if volumeMoves { try followVolume() }
            try findSilences()
            try findEdges()
            if !silences.isEmpty {
                // Without the silence, which the volume beside it was drawn to.
                volumeMoves = try learn(Self.volume, from: lessons).use { pb_choose_gains(model.pointer, $0) != 0 }
                if volumeMoves { try followVolume() }
                try findEdges()
            }
            return true
        }

        /// The volume in all of the take, not only where the rest is learned.
        private func followVolume() throws {
            let parts = take.parts.filter { $0.overlaps(covers) }
            try learn(Self.volume, from: parts, each: { _ in self.progress.advance(by: 0.05 / Double(parts.count)) })
        }
    }

    /// The stretches of frames that get louder altogether when the playback is
    /// taken out, by more than a change costs at both of their ends. That goes
    /// for the start and the end of the take too: it was heard somewhere, and
    /// `louder` says little about one far below what the person plays.
    static func silentStretches(_ louder: [Double]) -> [Range<Int>] {
        // The best way through the take, which is `on` before and after it.
        var on = 0.0, off = -changeCost
        var cameFrom: [(on: Bool, off: Bool)] = []
        for more in louder {
            let stay = (on: on >= off - changeCost, off: off >= on - changeCost)
            (on, off) = (stay.on ? on : off - changeCost, (stay.off ? off : on - changeCost) + more)
            cameFrom.append((on: stay.on, off: !stay.off))
        }
        var stretches: [Range<Int>] = []
        var isOn = on >= off - changeCost, end = louder.count
        for t in louder.indices.reversed() {
            let before = isOn ? cameFrom[t].on : cameFrom[t].off
            if before != isOn || t == 0 {
                if !isOn { stretches.append(t..<end) }
                end = t
            }
            isOn = before
        }
        return stretches.reversed()
    }

    // MARK: Taking it out

    /// Goes over from one job to the other somewhere in `near`, if there is one.
    private static func render(_ before: Job, _ after: Job, changingWithin near: Range<Int>? = nil, to output: URL) throws {
        let take = before.take
        let total = take.total
        let over = try near.map { try changeover(from: before, to: after, within: $0) } ?? .max
        let writer = try CAFWriter(url: output, sampleRate: CAFFormat.defaultSampleRate)
        let margin = Int64(PB_GAP), fade = Int64(changeoverFade / 2)
        let stretches = Int((total + Int64(stretch) - 1) / Int64(stretch))
        let rest = take.progress.left
        var loudest: (mic: Float, out: Float) = (0, 0)
        try take.crew.run(stretches) { (worker: Worker, k: Int) -> (out: [Float], loudest: (mic: Float, out: Float)) in
            let start = Int64(k * stretch), count = Int(min(Int64(stretch), total - start))
            var out: [Float]
            if near == nil || start + Int64(count) <= over - fade {
                out = try before.rendered(worker, from: start, count: count)
            } else if start >= over + fade {
                out = try after.rendered(worker, from: start, count: count)
            } else {
                out = try before.rendered(worker, from: start, count: count)
                let next = try after.rendered(worker, from: start, count: count)
                for i in out.indices {
                    let part = Float(start + Int64(i) - over) / Float(changeoverFade) + 0.5
                    out[i] += min(max(part, 0), 1) * (next[i] - out[i])
                }
            }
            let mic = try worker.mic.read(from: start - margin, count: count + 2 * Int(margin))
            guard pb_keep_gaps(mic, Int32(count), &out) != 0 else { throw Problem.notANumber }
            return (out, (pb_loudest(mic, Int32(mic.count)), pb_loudest(out, Int32(count))))
        } inOrder: { done in
            try writer.write(done.out)
            loudest = (max(loudest.mic, done.loudest.mic), max(loudest.out, done.loudest.out))
            take.progress.advance(by: rest / Double(stretches))
        }
        // Whatever went wrong then: the recording is better than this.
        guard loudest.out <= 2 * loudest.mic else { throw Problem.tooLoud }
        try writer.finish()
    }

    /// The sample at which one side takes over from the other: so that the
    /// least is left.
    private static func changeover(from before: Job, to after: Job, within near: Range<Int>) throws -> Int64 {
        let take = before.take, start = Int64(near.lowerBound * hop), end = min(take.total, Int64(near.upperBound * hop))
        var change = pb_change(sum: 0, least: 0, at: 0, seen: 0)
        let stretches = Int((end - start + Int64(stretch) - 1) / Int64(stretch))
        try take.crew.run(stretches) { (worker: Worker, k: Int) -> [[Float]] in
            let from = start + Int64(k * stretch), count = Int(min(Int64(stretch), end - from))
            return try [before, after].map { try $0.rendered(worker, from: from, count: count) }
        } inOrder: { sides in
            pb_changeover(sides[0], sides[1], Int32(sides[0].count), &change)
        }
        return start + change.at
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
