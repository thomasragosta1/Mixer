import XCTest
@testable import FourTrackCore

final class MixerHelpersTests: XCTestCase {
    // MARK: Tap tempo

    private func taps(_ taps: inout TapTempo, bpm: Double, count: Int, from start: TimeInterval) -> Double? {
        var result: Double?
        for i in 0..<count { result = taps.tap(at: start + Double(i) * 60 / bpm) }
        return result
    }

    func testTapTempoFindsTheTempo() {
        for bpm in [40.0, 62, 92, 120, 187, 240] {
            var t = TapTempo()
            XCTAssertEqual(taps(&t, bpm: bpm, count: 6, from: 1_000), bpm)
        }
    }

    func testTapTempoWaitsForAThirdTap() {
        var t = TapTempo()
        XCTAssertNil(t.tap(at: 10))
        XCTAssertNil(t.tap(at: 10.1), "a double tap by accident must not set 240 BPM")
        XCTAssertEqual(t.count, 2)
    }

    func testTapTempoAveragesUnevenTaps() {
        var t = TapTempo()
        // 100 BPM is a beat every 0.6 s; each tap is up to 25 ms off.
        let wobble = [0, 0.02, -0.015, 0.025, -0.02, 0.01, 0]
        var result: Double?
        for (i, w) in wobble.enumerated() { result = t.tap(at: 5 + Double(i) * 0.6 + w) }
        XCTAssertEqual(try XCTUnwrap(result), 100, accuracy: 1)
    }

    func testTapTempoStartsOverAfterAPause() {
        var t = TapTempo()
        XCTAssertEqual(taps(&t, bpm: 120, count: 4, from: 0), 120)
        XCTAssertNil(t.tap(at: 30))
        XCTAssertEqual(taps(&t, bpm: 80, count: 4, from: 30.75), 80)
    }

    func testTapTempoFollowsANewSpeed() {
        var t = TapTempo()
        XCTAssertEqual(taps(&t, bpm: 180, count: 5, from: 0), 180)
        // Straight on at half the speed, without a pause.
        let last = 4 * 60 / 180.0
        XCTAssertEqual(taps(&t, bpm: 90, count: 5, from: last + 60 / 90.0), 90)
    }

    func testTapTempoStaysInRange() {
        var t = TapTempo()
        XCTAssertEqual(taps(&t, bpm: 600, count: 5, from: 0), MetronomeSettings.bpmRange.upperBound)
        var slow = TapTempo()
        XCTAssertEqual(taps(&slow, bpm: 32, count: 5, from: 0), MetronomeSettings.bpmRange.lowerBound)
    }

    // MARK: Holding a tempo arrow

    func testHeldArrowIsSlowFirstThenSpeedsUp() {
        // The finding: steps came 0.13 s apart at once, too fast to stop on a number.
        for step in 0..<3 { XCTAssertGreaterThanOrEqual(HoldRepeat.pause(after: step), 0.3) }
        var last = HoldRepeat.pause(after: 0)
        var held = HoldRepeat.startDelay
        for step in 0..<200 {
            let pause = HoldRepeat.pause(after: step)
            XCTAssertLessThanOrEqual(pause, last)
            XCTAssertGreaterThan(pause, 0.04)
            last = pause
            held += pause
        }
        XCTAssertLessThan(held, 15, "the whole range (40 to 240) is reachable in one hold")
    }

    // MARK: Why a track is silent

    func testSilenceSaysWhyATrackIsNotHeard() {
        var p = Project(name: "Song")
        XCTAssertNil(p.silence(of: 0))

        p.tracks[0].mute = true
        XCTAssertEqual(p.silence(of: 0), .muted)

        p.tracks[2].solo = true
        XCTAssertEqual(p.silence(of: 0), .muted, "muted and not soloed: unmuting comes first")
        XCTAssertEqual(p.silence(of: 1), .othersSoloed([2]))
        XCTAssertNil(p.silence(of: 2))

        // Listed in the order they're on screen.
        p.tracks[1].solo = true
        p.laneOrder = [2, 0, 3, 1]
        XCTAssertEqual(p.silence(of: 3), .othersSoloed([2, 1]))

        for i in p.tracks.indices {
            XCTAssertEqual(p.silence(of: i) == nil, p.isAudible(i), "track \(i)")
        }
    }
}
