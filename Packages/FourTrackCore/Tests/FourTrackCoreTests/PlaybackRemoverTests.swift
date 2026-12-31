import CPlayback
import XCTest
@testable import FourTrackCore

/// Simulated takes through a phone's speaker: the playback, coloured by a small
/// speaker and a room, plus a person who sings or plays over it.
final class PlaybackRemoverTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("playback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: dir)
    }

    // MARK: Made-up sound

    private struct Dice {
        var state: UInt64
        mutating func next() -> Float { // -1...1
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Float(Double(state >> 11) / Double(1 << 53)) * 2 - 1
        }
    }

    private static let rate = 48_000

    /// Plucked chords, one every `beat` seconds.
    private func guitar(_ seconds: Double, seed: UInt64, beat: Double = 0.62, tune: Double = 1) -> [Float] {
        var dice = Dice(state: seed)
        let n = Int(seconds * Double(Self.rate))
        var out = [Float](repeating: 0, count: n)
        let chords: [[Double]] = [[82.4, 123.5, 164.8, 246.9, 329.6], [110, 164.8, 220, 261.6], [73.4, 146.8, 220, 293.7], [98, 146.8, 196, 246.9]]
        var t = 0.0, k = 0
        while t < seconds {
            for f in chords[(k / 4) % 4] {
                let period = Int(Double(Self.rate) / (f * tune))
                var string = (0..<period).map { _ in dice.next() }
                let start = Int((t + abs(Double(dice.next())) * 0.01) * Double(Self.rate))
                var last: Float = 0
                for i in 0..<Self.rate * 3 / 2 where start + i < n {
                    let v = string[i % period]
                    out[start + i] += v * 0.12
                    string[i % period] = 0.498 * (v + last)
                    last = v
                }
            }
            t += beat
            k += 1
        }
        return out
    }

    /// Sung notes with vibrato, and a pause after every phrase.
    private func voice(_ seconds: Double, seed: UInt64) -> [Float] {
        var dice = Dice(state: seed)
        let n = Int(seconds * Double(Self.rate))
        var out = [Float](repeating: 0, count: n)
        let notes: [Double] = [196, 220, 247, 262, 294, 330]
        var t = 0.9, k = 0
        while t < seconds {
            let length = 0.3 + 0.4 * abs(Double(dice.next()))
            let f = notes[Int(abs(dice.next()) * 5.99)]
            var phase = 0.0, low: Float = 0, mid: Float = 0
            let start = Int(t * Double(Self.rate)), frames = Int(length * Double(Self.rate))
            for i in 0..<frames where start + i < n {
                let time = Double(i) / Double(Self.rate)
                phase += f * (1 + 0.008 * sin(2 * .pi * 5.5 * time)) / Double(Self.rate)
                let saw = Float(phase - phase.rounded(.down)) * 2 - 1 + 0.03 * dice.next()
                low += 0.25 * (saw - low)
                mid += 0.05 * (low - mid)
                let edge = Float(min(1, min(time / 0.02, (length - time) / 0.04)))
                out[start + i] += (0.6 * low - 0.3 * mid) * edge * 0.4
            }
            t += length
            k += 1
            if k % 5 == 0 { t += 1 }
        }
        return out
    }

    private func power(_ x: ArraySlice<Float>) -> Double { x.reduce(0) { $0 + Double($1) * Double($1) } / Double(max(1, x.count)) }
    private func dB(_ ratio: Double) -> Double { 10 * log10(max(ratio, 1e-20)) }

    /// What the microphone hears of the speaker, `delay` frames late.
    private func throughSpeaker(_ left: [Float], _ right: [Float], delay: Int, room: UInt64 = 77, squashes: Bool = false) -> [Float] {
        var direct = Dice(state: 77), reflections = Dice(state: room &* 7_919)
        // A strong direct path of about a millisecond, then a quiet room.
        let taps = 6_000
        func path(_ level: Float) -> [Float] {
            (0..<taps).map { i in
                let near: Float = i < 120 ? exp(-Float(i) / 18) * direct.next() * 0.6 + (i == 6 ? 1 : 0) : 0
                return level * (near + (i > 120 ? 0.02 * exp(-Float(i) / 1_800) * reflections.next() : 0))
            }
        }
        func speaker(_ x: [Float]) -> [Float] {
            var low: Float = 0, low2: Float = 0, level: Float = 0
            return x.map { v in
                low += 0.05 * (v - low)
                low2 += 0.05 * (v - low - low2)
                var s = v - low - low2
                if squashes {
                    level += (s * s - level) * 0.0012
                    s *= min(1, powf(0.05 / max(level.squareRoot(), 1e-6), 0.6))
                }
                return s + 0.15 * (tanh(2.2 * s) / 2.2 - s)
            }
        }
        let a = convolve(speaker(left), path(1)), b = convolve(speaker(right), path(0.5))
        return (0..<left.count).map { $0 < delay ? 0 : a[$0 - delay] + b[$0 - delay] }
    }

    private func convolve(_ x: [Float], _ h: [Float]) -> [Float] {
        // Overlap-add in the same Fourier transform the app uses.
        let n = 32_768, step = n - h.count
        let fft = TestFFT(n)
        let H = fft.forward(h + [Float](repeating: 0, count: n - h.count))
        var out = [Float](repeating: 0, count: x.count + n)
        for start in stride(from: 0, to: x.count, by: step) {
            var part = Array(x[start..<min(x.count, start + step)])
            part += [Float](repeating: 0, count: n - part.count)
            var X = fft.forward(part)
            for k in X.re.indices {
                let r = X.re[k] * H.re[k] - X.im[k] * H.im[k]
                X.im[k] = X.re[k] * H.im[k] + X.im[k] * H.re[k]
                X.re[k] = r
            }
            for (i, v) in fft.inverse(X.re, X.im).enumerated() { out[start + i] += v }
        }
        return Array(out[..<x.count])
    }

    // MARK: A take

    private struct Take {
        var person: [Float]
        var echo: [Float]
        var noise: [Float]
        var mic: [Float] { person.indices.map { person[$0] + echo[$0] + noise[$0] } }
    }

    /// `level`: the playback in the microphone compared to the person, in dB.
    private func take(_ person: [Float], left: [Float], right: [Float], level: Double = 0, delay: Int = 1_900, squashes: Bool = false) -> Take {
        var echo = throughSpeaker(left, right, delay: delay, squashes: squashes)
        let loudness = power(person[...]) > 0 ? power(person[...]) : 0.003
        let gain = Float((loudness / max(power(echo[...]), 1e-12)).squareRoot() * pow(10, level / 20))
        for i in echo.indices { echo[i] *= gain }
        var dice = Dice(state: 5)
        return Take(person: person, echo: echo, noise: person.map { _ in dice.next() * 0.0002 })
    }

    private func write(_ mono: [Float], _ name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let writer = try CAFWriter(url: url)
        try writer.write(mono)
        try writer.finish()
        return url
    }

    private func write(_ left: [Float], _ right: [Float], _ name: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let writer = try CAFWriter(url: url, channelCount: 2)
        try writer.write(zip(left, right).flatMap { [$0, $1] })
        try writer.finish()
        return url
    }

    /// What people can hear of it: up to 18 kHz. The made-up speaker plays
    /// higher than that and a phone's hardly does, so what is up there is left
    /// in and doesn't count.
    private func audible(_ x: [Float]) -> [Float] {
        var n = 1 << 14
        while n < x.count { n *= 2 }
        let fft = TestFFT(n)
        var X = fft.forward(x + [Float](repeating: 0, count: n - x.count))
        for k in X.re.indices where Double(k) * Double(Self.rate) / Double(n) > 18_000 { X.re[k] = 0; X.im[k] = 0 }
        return Array(fft.inverse(X.re, X.im)[..<x.count])
    }

    /// How much less playback is left, and how much louder the person is than
    /// everything that isn't theirs, from two seconds in.
    private func clean(_ take: Take, left: [Float], right: [Float], startFrame: Int64 = 0) throws -> (removed: Double, clean: Double, out: [Float], outcome: PlaybackRemover.Outcome) {
        let mic = try write(take.mic, "mic.caf")
        let output = dir.appendingPathComponent("out.caf")
        let outcome = try PlaybackRemover.remove(.init(url: write(left, right, "played.caf"), startFrame: startFrame), from: mic, to: output)
        let out = outcome == .nothingToRemove ? take.mic : try CAFReader(url: output).readAll()
        XCTAssertEqual(out.count, take.mic.count)
        let from = min(2 * Self.rate, out.count / 4)
        let wrong = audible(out.indices.map { out[$0] - take.person[$0] - take.noise[$0] })
        return (dB(power(audible(take.echo)[from...]) / power(wrong[from...])), dB(power(audible(take.person)[from...]) / power(wrong[from...])), out, outcome)
    }

    // MARK: Tests

    func testSingingOverAGuitar() throws {
        let played = guitar(20, seed: 11)
        let result = try clean(take(voice(20, seed: 3), left: played, right: played), left: played, right: played)
        XCTAssertGreaterThan(result.removed, 28)
        XCTAssertGreaterThan(result.clean, 28)
        guard case .removed(let delay) = result.outcome else { return XCTFail("nothing removed") }
        XCTAssertEqual(Double(delay), 1_900, accuracy: 40)
    }

    /// The hardest case: the same chords on the same instrument, in tune.
    func testSecondGuitarOverTheSameChords() throws {
        let played = guitar(30, seed: 11)
        let result = try clean(take(guitar(30, seed: 12, tune: 1.003), left: played, right: played), left: played, right: played)
        XCTAssertGreaterThan(result.removed, 15)
    }

    /// "Eating into" a take means some of its frequencies come out quieter.
    /// Here none do, whether it's sung or played, while the playback goes on.
    func testThePersonIsNeverTurnedDown() throws {
        let played = guitar(20, seed: 11)
        let n = 1 << 19
        let fft = TestFFT(n)
        for (name, person, allowed) in [("voice", voice(20, seed: 3), 0.3), ("guitar", guitar(20, seed: 12, beat: 0.47), 0.8)] {
            let take = take(person, left: played, right: played)
            let out = try clean(take, left: played, right: played).out
            let window = (0..<n).map { Float(sin(Double.pi * Double($0) / Double(n))) }
            let own = fft.forward((0..<n).map { person[2 * Self.rate + $0] * window[$0] })
            let got = fft.forward((0..<n).map { out[2 * Self.rate + $0] * window[$0] })
            let whole = zip(own.re, own.im).reduce(0) { $0 + Double($1.0 * $1.0 + $1.1 * $1.1) }
            // A third of an octave at a time: how much of the person is in the result.
            for band in 0..<18 {
                let from = Int(100 * pow(2, Double(band) / 3) * Double(n) / 48_000), to = Int(100 * pow(2, Double(band + 1) / 3) * Double(n) / 48_000)
                var same = 0.0, all = 0.0
                for k in from..<to {
                    same += Double(own.re[k] * got.re[k] + own.im[k] * got.im[k])
                    all += Double(own.re[k] * own.re[k] + own.im[k] * own.im[k])
                }
                guard all > whole * 1e-4 else { continue }
                XCTAssertEqual(20 * log10(max(same / all, 1e-3)), 0, accuracy: allowed, "\(name) at \(Int(100 * pow(2, Double(band) / 3))) Hz")
            }
        }
    }

    /// Organ chords, held until the next one. Every organ is in tune with
    /// every other, so two that play the same chord differ in nothing but level.
    private func organ(_ seconds: Double, seed: UInt64, chord length: Double = 1.9, tones: [Double] = [1, 0.5, 0.3, 0.12, 0.08]) -> [Float] {
        var dice = Dice(state: seed)
        let n = Int(seconds * Double(Self.rate)), long = Int(length * Double(Self.rate)), edge = Double(Self.rate) * 0.03
        let chords = [[220, 277.18, 329.63], [146.83, 220, 293.66, 369.99], [164.81, 246.94, 329.63, 415.3], [220, 261.63, 329.63]]
        var out = [Float](repeating: 0, count: n)
        for (k, start) in stride(from: 0, to: n, by: long).enumerated() {
            for note in chords[k % chords.count] {
                for (h, level) in tones.enumerated() {
                    let step = 2 * Double.pi * note * Double(h + 1) / Double(Self.rate), phase = Double(dice.next()) * .pi
                    for i in 0..<min(long, n - start) {
                        let envelope = min(1, Double(i) / edge, Double(long - i) / edge)
                        out[start + i] += Float(0.05 * level * envelope * sin(phase + step * Double(i)))
                    }
                }
            }
        }
        return out
    }

    /// What became of the person, a third of an octave at a time: 0 dB is
    /// untouched. The same take once with the person upside down tells it
    /// exactly, whatever is left of the playback.
    private func changeOfThePerson(_ take: Take, left: [Float], right: [Float]) throws -> [(hz: Int, change: Double)] {
        var other = take
        other.person = take.person.map { -$0 }
        let a = try clean(take, left: left, right: right).out, b = try clean(other, left: left, right: right).out
        var n = 1 << 14
        while n * 2 <= a.count { n *= 2 }
        let fft = TestFFT(n), window = (0..<n).map { Float(sin(Double.pi * Double($0) / Double(n))) }
        let own = fft.forward((0..<n).map { take.person[$0] * window[$0] })
        let got = fft.forward((0..<n).map { (a[$0] - b[$0]) / 2 * window[$0] })
        let whole = zip(own.re, own.im).reduce(0) { $0 + Double($1.0 * $1.0 + $1.1 * $1.1) }
        return (0..<21).compactMap { band in
            let hz = 100 * pow(2, Double(band) / 3), from = Int(hz * Double(n) / 48_000), to = Int(hz * pow(2, 1.0 / 3) * Double(n) / 48_000)
            var same = 0.0, all = 0.0
            for k in from..<max(from + 1, to) {
                same += Double(own.re[k] * got.re[k] + own.im[k] * got.im[k])
                all += Double(own.re[k] * own.re[k] + own.im[k] * own.im[k])
            }
            return all > whole * 1e-4 ? (Int(hz), 20 * log10(max(same / all, 1e-3))) : nil
        }
    }

    /// The same organ chords at the same moments: both tracks hold the very
    /// same tones. The first method took half of the person's part away here.
    func testTheSameChordsOnTheSameOrgan() throws {
        let played = organ(24, seed: 21)
        for level in [-6.0, 6] {
            let take = take(organ(24, seed: 22, tones: [1, 0.35, 0.4, 0.2, 0.05]), left: played, right: played, level: level)
            for (hz, change) in try changeOfThePerson(take, left: played, right: played) {
                XCTAssertEqual(change, 0, accuracy: 1, "\(level) dB, at \(hz) Hz")
            }
        }
    }

    /// Nothing is learned about what is above 18 kHz, so nothing may be taken
    /// out there. A path that was free to do anything there once filled a take
    /// with sound a hundred times too loud, after the phone was moved early on.
    func testNothingAboveWhatIsLearnedChanges() throws {
        var dice = Dice(state: 5)
        let left: [Float] = guitar(12, seed: 11).map { $0 + 0.02 * dice.next() }
        let right: [Float] = organ(12, seed: 21).map { $0 + 0.02 * dice.next() }
        var take = take(voice(12, seed: 3), left: left, right: right, level: 12)
        let moved = throughSpeaker(left, right, delay: 1_700, room: 5), before = throughSpeaker(left, right, delay: 1_900)
        let gain = Float((power(take.echo[...]) / power(before[...])).squareRoot())
        for i in take.echo.indices where i > 4 * Self.rate { take.echo[i] = gain * moved[i] }
        let out = try clean(take, left: left, right: right).out, mic = take.mic
        /// Power from 18.5 kHz on.
        func top(_ x: [Float]) -> Double {
            let n = 1 << 19, spectrum = TestFFT(n).forward(Array(x.prefix(n)))
            var sum = 0.0
            for k in 18_500 * n / 48_000..<n / 2 {
                let re = Double(spectrum.re[k]), im = Double(spectrum.im[k])
                sum += re * re + im * im
            }
            return sum
        }
        let taken: [Float] = zip(mic, out).map { $0 - $1 }
        XCTAssertLessThan(dB(top(taken) / top(mic)), -40)
        let loudest: Float = mic.map(abs).max()!
        XCTAssertLessThan(out.map(abs).max()!, 1.2 * loudest)
    }

    /// The person listens for a while and then plays along on the same
    /// instrument. That's no reason to think the playback can't be heard.
    func testPersonWhoPlaysAlongLater() throws {
        let played = organ(26, seed: 21)
        var person = organ(26, seed: 22, tones: [1, 0.35, 0.4, 0.2, 0.05])
        for i in 0..<10 * Self.rate { person[i] = 0 }
        let take = take(person, left: played, right: played, level: 3)
        XCTAssertGreaterThan(try clean(take, left: played, right: played).removed, 20)
    }

    /// Both hold the same few notes and the playback is louder: at first it
    /// isn't clear that it's there at all, and only a second look finds it.
    func testLoudPlaybackOfTheSameOrgan() throws {
        for seconds in [8.0, 16] {
            let played = organ(seconds, seed: 21)
            let take = take(organ(seconds, seed: 22, tones: [1, 0.35, 0.4, 0.2, 0.05]), left: played, right: played, level: 10)
            let result = try clean(take, left: played, right: played)
            XCTAssertGreaterThan(result.removed, 12, "\(seconds) s")
        }
    }

    /// Short takes, with the playback from as loud as the person to barely
    /// there: never worse than what the microphone heard, and nothing jumps out.
    func testShortTakesAreNeverMadeWorse() throws {
        let kinds: [(name: String, played: [Float], person: [Float])] = [
            ("guitar over guitar", guitar(6, seed: 11), guitar(6, seed: 12, beat: 0.47)),
            ("organ over guitar", guitar(6, seed: 11), organ(6, seed: 22, chord: 1.2)),
            ("voice over organ", organ(6, seed: 21), voice(6, seed: 3)),
            ("organ over organ", organ(6, seed: 21), organ(6, seed: 22, tones: [1, 0.35, 0.4])),
        ]
        for (name, played, person) in kinds {
            for level in [0.0, -12, -24] {
                for seconds in [3, 6] {
                    let part = 0..<seconds * Self.rate, sent = Array(played[part])
                    let take = take(Array(person[part]), left: sent, right: sent, level: level)
                    let result = try clean(take, left: sent, right: sent)
                    XCTAssertGreaterThan(result.removed, -0.5, "\(name), \(level) dB, \(seconds) s")
                    let loudest = take.mic.map(abs).max() ?? 0
                    XCTAssertLessThan(result.out.map(abs).max() ?? 0, loudest * 1.1, "\(name), \(level) dB, \(seconds) s: peak")
                }
            }
        }
    }

    /// Reverb differs between left and right, and the phone has two speakers.
    func testStereoPlayback() throws {
        let played = guitar(20, seed: 11)
        let left = zip(played, convolve(played, room(1))).map { $0 + $1 }, right = zip(played, convolve(played, room(2))).map { $0 + $1 }
        let result = try clean(take(voice(20, seed: 3), left: left, right: right), left: left, right: right)
        XCTAssertGreaterThan(result.removed, 26)
    }

    private func room(_ seed: UInt64) -> [Float] {
        var dice = Dice(state: seed * 7_919)
        return (0..<12_000).map { exp(-Float($0) / 4_000) * dice.next() * 0.01 }
    }

    /// Much louder than the person, through a speaker that turns itself down.
    func testLoudPlaybackThroughASpeakerThatHoldsBack() throws {
        let played = guitar(20, seed: 11)
        let result = try clean(take(voice(20, seed: 3), left: played, right: played, level: 10, squashes: true), left: played, right: played)
        XCTAssertGreaterThan(result.removed, 17)
    }

    func testPlaybackAlone() throws {
        let played = guitar(12, seed: 11)
        let result = try clean(take([Float](repeating: 0, count: played.count), left: played, right: played), left: played, right: played)
        XCTAssertGreaterThan(result.removed, 25)
    }

    /// The person moves the phone, or turns the volume down, halfway: the
    /// first and the last part are as clean as any other take.
    func testPhoneMovesDuringTheTake() throws {
        let played = guitar(30, seed: 11)
        let still = take(voice(30, seed: 3), left: played, right: played)
        let level = Float((power(still.echo[...]) / power(throughSpeaker(played, played, delay: 1_900)[...])).squareRoot())
        for (name, room, volume) in [("moved", UInt64(5), Float(1)), ("quieter", 77, 0.4)] {
            var take = still
            let other = throughSpeaker(played, played, delay: 1_900, room: room)
            for i in take.echo.indices where i > 15 * Self.rate { take.echo[i] = level * volume * other[i] }
            let out = try clean(take, left: played, right: played).out
            let echo = audible(take.echo), wrong = audible(out.indices.map { out[$0] - take.person[$0] - take.noise[$0] })
            func removed(_ seconds: Range<Int>) -> Double {
                let part = seconds.lowerBound * Self.rate..<seconds.upperBound * Self.rate
                return dB(power(echo[part]) / power(wrong[part]))
            }
            XCTAssertGreaterThan(removed(2..<9), 18, name)
            XCTAssertGreaterThan(removed(21..<30), 18, name)
            // The moment itself is a mix of both.
            XCTAssertGreaterThan(removed(9..<21), 8, name)
        }
    }

    /// Only some moments of a long take are learned from. What lies between two
    /// of them, one before the phone was moved and one after, is clean too.
    func testPhoneMovesBetweenTheMomentsLearnedFrom() throws {
        let played = guitar(60, seed: 11)
        var take = take(voice(60, seed: 3), left: played, right: played)
        let level = Float((power(take.echo[...]) / power(throughSpeaker(played, played, delay: 1_900)[...])).squareRoot())
        let other = throughSpeaker(played, played, delay: 1_900, room: 5)
        // Parts of 5.5 s. With 4 lessons, 16.4 to 21.8 s is one and 32.8 to 38.2 s the next.
        for i in take.echo.indices where i > 22 * Self.rate { take.echo[i] = level * other[i] }
        let output = dir.appendingPathComponent("out.caf")
        _ = try PlaybackRemover.remove(.init(url: write(played, played, "played.caf"), startFrame: 0), from: write(take.mic, "mic.caf"), to: output, learningFrom: 4)
        let out = try CAFReader(url: output).readAll()
        let echo = audible(take.echo), wrong = audible(out.indices.map { out[$0] - take.person[$0] - take.noise[$0] })
        for second in stride(from: 12, to: 42, by: 5) {
            let part = second * Self.rate..<(second + 5) * Self.rate
            XCTAssertGreaterThan(dB(power(echo[part]) / power(wrong[part])), 15, "from \(second) s")
        }
    }

    /// The volume was all the way down for a part of the take: there nothing
    /// can be learned, but the rest is as clean as any other take.
    func testVolumeAllTheWayDownForAPart() throws {
        let played = guitar(30, seed: 11)
        let still = take(voice(30, seed: 3), left: played, right: played)
        for (name, silent) in [("at first", 0..<6), ("first half", 0..<15), ("second half", 15..<30), ("at last", 24..<30)] {
            for hiss in [Float(1), 0.1] {
                var take = still
                for i in silent.lowerBound * Self.rate..<silent.upperBound * Self.rate { take.echo[i] = 0 }
                for i in take.noise.indices { take.noise[i] *= hiss }
                let out = try clean(take, left: played, right: played).out
                let echo = audible(still.echo), wrong = audible(out.indices.map { out[$0] - take.person[$0] - take.noise[$0] })
                /// How far what is wrong is below what the playback would be.
                func below(_ seconds: Range<Int>) -> Double {
                    let part = seconds.lowerBound * Self.rate..<seconds.upperBound * Self.rate
                    return dB(power(echo[part]) / power(wrong[part]))
                }
                let heard = silent.lowerBound == 0 ? silent.upperBound..<30 : 0..<silent.lowerBound
                XCTAssertGreaterThan(below(heard), 18, "\(name), \(hiss)")
                // And nothing is added where there was nothing.
                XCTAssertGreaterThan(below(silent), 18, "\(name), \(hiss), silent part")
            }
        }
    }

    /// How far everything that is neither the person nor the noise is below
    /// what the playback would have been at full volume, in dB.
    private func below(_ take: Take, _ full: [Float], _ out: [Float]) -> (ClosedRange<Double>) -> Double {
        let full = audible(full), wrong = audible(out.indices.map { out[$0] - take.person[$0] - take.noise[$0] })
        return { seconds in
            let from = Int(seconds.lowerBound * Double(Self.rate)), to = Int(seconds.upperBound * Double(Self.rate))
            return self.dB(self.power(full[from..<to]) / self.power(wrong[from..<to]))
        }
    }

    /// The volume goes all the way down for a moment, or far down for longer.
    /// Taking out what isn't there would add the other track upside down.
    func testVolumeDownForAMoment() throws {
        let played = guitar(30, seed: 11)
        var take = take(voice(30, seed: 3), left: played, right: played)
        let full = take.echo
        let moments: [(from: Double, to: Double, volume: Float)] = [(9.3, 10.8, 0), (15.3, 18, 0), (22, 27, 0.1)]
        for moment in moments {
            let from = Int(moment.from * Double(Self.rate)), to = Int(moment.to * Double(Self.rate))
            for i in from..<to { take.echo[i] *= moment.volume }
        }
        let below = below(take, full, try clean(take, left: played, right: played).out)
        for moment in moments {
            let from = moment.from + 0.3, to = moment.to - 0.2
            let inside = from...to
            XCTAssertGreaterThan(below(inside), 20, "from \(moment.from) s")
        }
        // At a tenth of the volume it is 20 dB down by itself.
        XCTAssertGreaterThan(below(23.2...25.8), 28, "quiet, but not off")
        let others: [ClosedRange<Double>] = [2...8.3, 11.8...14.3, 19...21, 28...30]
        for heard in others {
            XCTAssertGreaterThan(below(heard), 18, "\(heard)")
        }
    }

    /// A hand over the microphone for the second half: everything is muffled
    /// and a lot quieter there, but the other track can still be heard.
    func testHandOverTheMicrophone() throws {
        let played = guitar(30, seed: 11)
        var take = take(voice(30, seed: 3), left: played, right: played, level: 14)
        func muffle(_ x: inout [Float]) {
            for _ in 0..<2 {
                var low: Float = 0
                for i in 15 * Self.rate..<x.count {
                    low += 0.11 * (x[i] - low)
                    x[i] = low
                }
            }
        }
        muffle(&take.person)
        muffle(&take.echo)
        for i in 15 * Self.rate..<take.echo.count { take.echo[i] *= 0.5 }
        let below = below(take, take.echo, try clean(take, left: played, right: played).out)
        XCTAssertGreaterThan(below(2...12), 18)
        XCTAssertGreaterThan(below(19...30), 10)
    }

    /// The volume was all the way down between two of the moments of a long
    /// take that are learned from.
    func testVolumeDownBetweenTheMomentsLearnedFrom() throws {
        let played = guitar(60, seed: 11)
        var take = take(voice(60, seed: 3), left: played, right: played)
        let full = take.echo
        // Parts of 5.5 s. With 4 lessons, 16.4 to 21.8 s is one and 32.8 to 38.2 s the next.
        for i in 23 * Self.rate..<31 * Self.rate { take.echo[i] = 0 }
        let output = dir.appendingPathComponent("out.caf")
        _ = try PlaybackRemover.remove(.init(url: write(played, played, "played.caf"), startFrame: 0), from: write(take.mic, "mic.caf"), to: output, learningFrom: 4)
        let below = below(take, full, try CAFReader(url: output).readAll())
        XCTAssertGreaterThan(below(23.2...30.8), 30)
        XCTAssertGreaterThan(below(5...22), 18)
        XCTAssertGreaterThan(below(33...55), 18)
    }

    /// With the volume all the way down for a third of the take, held chords
    /// only show in the other two. In the second of these takes the delay is
    /// only right if it's looked for in those alone.
    func testHeldChordsWithTheVolumeDownForAWhile() throws {
        for (seconds, silent, least) in [(30.0, 9..<19, 12.0), (24, 6..<14, 28)] {
            let played = organ(seconds, seed: 11)
            var take = take(voice(seconds, seed: 3), left: played, right: played, level: 6)
            let full = take.echo
            for i in silent.lowerBound * Self.rate..<silent.upperBound * Self.rate { take.echo[i] = 0 }
            let below = below(take, full, try clean(take, left: played, right: played).out)
            let from = Double(silent.lowerBound), to = Double(silent.upperBound)
            XCTAssertGreaterThan(below(2...from - 1), least, "\(seconds) s")
            XCTAssertGreaterThan(below(from + 0.3...to - 0.2), 30, "\(seconds) s")
            XCTAssertGreaterThan(below(to + 1...seconds - 1), least, "\(seconds) s")
        }
    }

    /// Far below what the person plays, chance decides whether a frame gets a
    /// little louder or quieter without the playback. That's no silence, however
    /// long it goes on; one at either end takes as much as one in the middle.
    func testChanceMakesNoSilence() {
        let chance = (0..<60).map { [0.4, -0.3, 0.2, -0.2][$0 % 4] }
        XCTAssertEqual(PlaybackRemover.silentStretches(chance), [])
        XCTAssertEqual(PlaybackRemover.silentStretches([]), [])
        let heard = [Double](repeating: -3, count: 6)
        for more in [1.5, 2.5] {
            // 6 or 10 altogether, and two changes cost 8.
            let silent = [Double](repeating: more, count: 4)
            let found = [0..<4, 6..<10, 6..<10].map { more > 2 ? [$0] : [] }
            XCTAssertEqual(PlaybackRemover.silentStretches(silent + heard), found[0])
            XCTAssertEqual(PlaybackRemover.silentStretches(heard + silent + heard), found[1])
            XCTAssertEqual(PlaybackRemover.silentStretches(heard + silent), found[2])
            XCTAssertEqual(PlaybackRemover.silentStretches(silent), more > 2 ? [0..<4] : [])
        }
        let twice = [Double](repeating: 5, count: 3)
        XCTAssertEqual(PlaybackRemover.silentStretches(twice + heard + twice), [0..<3, 9..<12])
    }

    /// The volume goes off and on again somewhere between two clicks. The click
    /// before that and the one after it are taken out like all the others, and
    /// none turns up in between.
    func testVolumeOffBetweenClicks() throws {
        let click = (0..<24 * Self.rate).map { i -> Float in
            let k = i % (Self.rate / 2)
            return k < 960 ? 0.5 * sin(Float(k) * 2 * .pi * 1_000 / 48_000) * exp(-Float(k) / 200) : 0
        }
        let still = take(voice(24, seed: 3), left: click, right: click)
        for (from, to) in [(8.3, 12.2), (9.1, 14.4)] {
            var take = still
            for i in Int(from * Double(Self.rate))..<Int(to * Double(Self.rate)) { take.echo[i] = 0 }
            let below = below(take, still.echo, try clean(take, left: click, right: click).out)
            XCTAssertGreaterThan(below(from - 0.6...from), 30, "before \(from) s")
            XCTAssertGreaterThan(below(from...to), 30, "from \(from) s")
            XCTAssertGreaterThan(below(to...to + 0.6), 30, "after \(to) s")
        }
    }

    /// Loud held notes that are all but absent from the microphone, as when the
    /// volume went down while they sounded. They count by far the most then,
    /// and rounding alone once broke the search for the way: the whole other
    /// track stayed in a take of ten minutes.
    func testLoudNotesThatTheMicrophoneHardlyHears() {
        let plan: OpaquePointer = pb_plan_create(), model: OpaquePointer = pb_model_create(1), sums: OpaquePointer = pb_sums_create()
        defer {
            pb_plan_destroy(plan)
            pb_model_destroy(model)
            pb_sums_destroy(sums)
        }
        let frames = 8, length = (frames - 1) * Int(PB_HOP) + Int(PB_FRAME)
        var dice = Dice(state: 9)
        let mic = (0..<length).map { _ in dice.next() * 1e-4 }
        var played = [Float](repeating: 0, count: Int(PB_BEFORE) + length + Int(PB_AFTER))
        for hz in [262.0, 330, 392, 524, 660, 1_048] {
            for i in played.indices { played[i] += 0.1 * Float(sin(Double(i) * 2 * .pi * hz / 48_000)) }
        }
        let all = [Double](repeating: 1, count: frames)
        pb_model_reset(model, 1e-12)
        pb_sums_clear(sums, model)
        pb_learn(plan, model, mic, played, played, Int64(PB_FRAME) / 2, Int64(length), Int32(frames), 0, Int32(frames), all, all, Int32(PB_PATH), sums, nil)
        pb_model_begin(model, sums, 1)
        pb_solve_path(plan, model, sums, 0)
        XCTAssertEqual(pb_has_path(model), 1)
        XCTAssertLessThan(pb_model_scale(model), 1e-3, "hardly anything gets to the microphone")
    }

    /// The other track begins in the middle of the take, or is over by then.
    /// That isn't a phone that was moved, and there's nothing to learn from
    /// the part without it.
    func testPlaybackThatBeginsLateOrEndsEarly() throws {
        // What rounding leaves of silence, far below anything that can be heard.
        var dice = Dice(state: 9)
        for (name, silent) in [("late", 0..<12), ("early", 8..<20)] {
            var played = guitar(20, seed: 11)
            for i in silent.lowerBound * Self.rate..<silent.upperBound * Self.rate {
                played[i] = Float((Double(dice.next()) * 4).rounded() * 0x1p-58)
            }
            let take = take(voice(20, seed: 3), left: played, right: played, level: 6)
            let result = try clean(take, left: played, right: played)
            XCTAssertGreaterThan(result.removed, 30, name)
            XCTAssertGreaterThan(result.clean, 26, name)
        }
    }

    /// The other track is a lot quieter in one half. That says little about the
    /// way, and isn't a phone that was moved.
    func testPlaybackThatIsQuietForAWhile() throws {
        var played = guitar(24, seed: 11)
        for i in 12 * Self.rate..<played.count { played[i] *= 0.01 }
        let take = take(voice(24, seed: 3), left: played, right: played, level: 6)
        let result = try clean(take, left: played, right: played)
        XCTAssertGreaterThan(result.removed, 35)
    }

    /// Headphones, or the volume all the way down: the take isn't touched.
    func testTakeWithoutPlaybackInItStaysAsItIs() throws {
        let played = guitar(12, seed: 11)
        var take = take(voice(12, seed: 3), left: played, right: played)
        take.echo = take.echo.map { _ in 0 }
        let result = try clean(take, left: played, right: played)
        XCTAssertGreaterThan(result.clean, 45)
    }

    /// The same with what is easily mistaken for playback: a part in the same
    /// key, or claps on the beat of a click that only the headphones play.
    func testWhatOnlySoundsLikeThePlaybackStays() throws {
        let click = (0..<12 * Self.rate).map { i -> Float in
            let k = i % (Self.rate / 2)
            return k < 960 ? 0.5 * sin(Float(k) * 2 * .pi * 1_000 / 48_000) * exp(-Float(k) / 200) : 0
        }
        var dice = Dice(state: 9)
        let claps = (0..<12 * Self.rate).map { i -> Float in 0.4 * dice.next() * exp(-Float((i + 300) % (Self.rate / 2)) / 500) }
        for (name, played, person) in [
            ("same chords", organ(12, seed: 21), organ(12, seed: 22, tones: [1, 0.35, 0.4])),
            ("same key", guitar(12, seed: 11), guitar(12, seed: 12)),
            ("claps on a click", click, claps),
        ] {
            var take = take(person, left: played, right: played)
            take.echo = take.echo.map { _ in 0 }
            XCTAssertGreaterThan(try clean(take, left: played, right: played).clean, 40, name)
        }
    }

    /// One broken sample in what was played must not reach the take. It's an
    /// error, so the app keeps the recording as it was made.
    func testBrokenPlaybackIsAnError() throws {
        var played = guitar(6, seed: 11)
        let mic = try write(take(voice(6, seed: 3), left: played, right: played).mic, "mic.caf")
        played[100_000] = .nan
        XCTAssertThrowsError(try PlaybackRemover.remove(
            .init(url: write(played, "played.caf"), startFrame: 0), from: mic, to: dir.appendingPathComponent("out.caf")))
    }

    /// In the background it works slower, with the same result.
    func testSameResultWhenItTakesItsTime() throws {
        let played = guitar(4, seed: 11)
        let mic = try write(take(voice(4, seed: 3), left: played, right: played).mic, "mic.caf")
        let playback = try PlaybackRemover.Playback(url: write(played, "played.caf"), startFrame: 0)
        let fast = dir.appendingPathComponent("fast.caf"), slow = dir.appendingPathComponent("slow.caf")
        XCTAssertNotEqual(try PlaybackRemover.remove(playback, from: mic, to: fast), .nothingToRemove)
        _ = try PlaybackRemover.remove(playback, from: mic, to: slow, takesItsTime: { true })
        XCTAssertEqual(try CAFReader(url: fast).readAll(), try CAFReader(url: slow).readAll())
    }

    func testSilentPlaybackWritesNothing() throws {
        let nothing = [Float](repeating: 0, count: 5 * Self.rate)
        let result = try clean(take(voice(5, seed: 3), left: nothing, right: nothing), left: nothing, right: nothing)
        XCTAssertEqual(result.outcome, .nothingToRemove)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("out.caf").path))
    }

    /// From 1.25 s on. In a take of one second there is often a single note, or
    /// none, and then one half can't confirm the other: it stays as it is.
    func testShortTakes() throws {
        let played = guitar(8, seed: 11), person = voice(8, seed: 3)
        let whole = take(person, left: played, right: played)
        for (seconds, least) in [(1.0, 0.0), (1.25, 8), (1.5, 8), (2, 12), (3.5, 18)] {
            let part = 2 * Self.rate..<2 * Self.rate + Int(seconds * Double(Self.rate))
            let take = Take(person: Array(whole.person[part]), echo: Array(whole.echo[part]), noise: Array(whole.noise[part]))
            let result = try clean(take, left: Array(played[part]), right: Array(played[part]))
            XCTAssertGreaterThan(result.removed, least - 0.1, "\(seconds) s")
        }
    }

    /// Too short to learn from: left alone rather than damaged.
    func testTinyTakesStayAsTheyAre() throws {
        for seconds in [0.02, 0.3, 0.9] {
            let played = guitar(seconds, seed: 11)
            let result = try clean(take(played, left: played, right: played), left: played, right: played)
            XCTAssertEqual(result.outcome, .nothingToRemove, "\(seconds) s")
        }
    }

    /// The two recordings never start at the same moment.
    func testPlaybackThatStartedEarlierOrLater() throws {
        let played = guitar(12, seed: 11)
        let whole = take(voice(12, seed: 3), left: played, right: played)
        for start in [-20_000, 9_000] {
            let part = start < 0 ? played + [] : Array(played[start...])
            // Earlier: the microphone's first 20,000 frames are missing.
            let mic = start < 0
                ? Take(person: Array(whole.person[(-start)...]), echo: Array(whole.echo[(-start)...]), noise: Array(whole.noise[(-start)...]))
                : whole
            XCTAssertGreaterThan(try clean(mic, left: part, right: part, startFrame: Int64(start)).removed, 24, "\(start)")
        }
    }

    /// A moment the microphone missed is silence in the take, and stays that.
    func testMissingMomentStaysSilent() throws {
        let played = guitar(12, seed: 11)
        var take = take(voice(12, seed: 3), left: played, right: played)
        let gap = 300_000..<306_000
        for i in gap { take.person[i] = 0; take.echo[i] = 0; take.noise[i] = 0 }
        let result = try clean(take, left: played, right: played)
        XCTAssertTrue(result.out[gap].allSatisfy { $0 == 0 })
        XCTAssertGreaterThan(result.removed, 24)
    }

    /// The microphone cut out for longer. The rest is as clean as without that.
    func testMissingSecondsDoNotSpoilTheRest() throws {
        let played = guitar(16, seed: 11)
        let whole = take(voice(16, seed: 3), left: played, right: played, level: -16)
        for missing in [0..<2, 7..<10] {
            var take = whole
            for i in missing.lowerBound * Self.rate..<missing.upperBound * Self.rate {
                take.person[i] = 0
                take.echo[i] = 0
                take.noise[i] = 0
            }
            XCTAssertGreaterThan(try clean(take, left: played, right: played).removed, 18, "\(missing)")
        }
    }

    func testSameResultWhateverTheNumberOfFramesLeftOver() throws {
        // Lengths around the edges of frames and stretches.
        let played = guitar(8, seed: 11)
        let person = voice(8, seed: 3)
        for count in [143_360, 143_361, 286_720 - 6_144, 286_721, 300_001] {
            let part = Array(played[..<count])
            let result = try clean(take(Array(person[..<count]), left: part, right: part), left: part, right: part)
            XCTAssertGreaterThan(result.removed, 15, "\(count)")
        }
    }

    func testStereoFile() throws {
        let url = try write([0.1, 0.2, 0.3], [-0.1, 0, 0.5], "stereo.caf")
        let reader = try CAFReader(url: url)
        XCTAssertEqual(reader.frameCount, 3)
        let (left, right) = try reader.readStereo(from: -1, count: 5)
        XCTAssertEqual(left, [0, 0.1, 0.2, 0.3, 0])
        XCTAssertEqual(right, [0, -0.1, 0, 0.5, 0])
        XCTAssertEqual(try reader.read(from: 2, count: 1)[0], 0.4, accuracy: 1e-6)
    }
}
