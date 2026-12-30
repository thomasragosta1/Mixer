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

    /// How much less playback is left, and how much louder the person is than
    /// everything that isn't theirs, from two seconds in.
    private func clean(_ take: Take, left: [Float], right: [Float], startFrame: Int64 = 0) throws -> (removed: Double, clean: Double, out: [Float], outcome: PlaybackRemover.Outcome) {
        let mic = try write(take.mic, "mic.caf")
        let output = dir.appendingPathComponent("out.caf")
        let outcome = try PlaybackRemover.remove(.init(url: write(left, right, "played.caf"), startFrame: startFrame), from: mic, to: output)
        let out = outcome == .nothingToRemove ? take.mic : try CAFReader(url: output).readAll()
        XCTAssertEqual(out.count, take.mic.count)
        let from = min(2 * Self.rate, out.count / 4)
        let wrong = out.indices.map { out[$0] - take.person[$0] - take.noise[$0] }
        return (dB(power(take.echo[from...]) / power(wrong[from...])), dB(power(take.person[from...]) / power(wrong[from...])), out, outcome)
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
            func removed(_ seconds: Range<Int>) -> Double {
                let part = seconds.lowerBound * Self.rate..<seconds.upperBound * Self.rate
                let wrong = part.map { out[$0] - take.person[$0] - take.noise[$0] }
                return dB(power(take.echo[part]) / power(wrong[...]))
            }
            print("short take", name, stride(from: 0, to: 30, by: 3).map { Int(removed($0..<$0 + 3).rounded()) })
            XCTAssertGreaterThan(removed(2..<9), 18, name)
            XCTAssertGreaterThan(removed(21..<30), 18, name)
            // The moment itself is a mix of both.
            XCTAssertGreaterThan(removed(9..<21), 8, name)
        }
    }

    /// Headphones, or the volume all the way down: the take isn't touched.
    func testTakeWithoutPlaybackInItStaysAsItIs() throws {
        let played = guitar(12, seed: 11)
        var take = take(voice(12, seed: 3), left: played, right: played)
        take.echo = take.echo.map { _ in 0 }
        let result = try clean(take, left: played, right: played)
        XCTAssertGreaterThan(result.clean, 45)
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

    func testShortTakes() throws {
        let played = guitar(8, seed: 11), person = voice(8, seed: 3)
        let whole = take(person, left: played, right: played)
        for (seconds, least) in [(1.0, 4.0), (1.5, 8), (2, 12), (3.5, 18)] {
            let part = 2 * Self.rate..<2 * Self.rate + Int(seconds * Double(Self.rate))
            let take = Take(person: Array(whole.person[part]), echo: Array(whole.echo[part]), noise: Array(whole.noise[part]))
            let result = try clean(take, left: Array(played[part]), right: Array(played[part]))
            print("short take", seconds, result.removed, result.outcome)
            XCTAssertGreaterThan(result.removed, least, "\(seconds) s")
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
