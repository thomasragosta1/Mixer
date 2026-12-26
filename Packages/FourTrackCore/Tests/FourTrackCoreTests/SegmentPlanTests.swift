import XCTest
@testable import FourTrackCore

/// Clean Up renders a take in segments: however long the take is, the joined
/// result must be the same length, with every sample from the right moment.
final class SegmentPlanTests: XCTestCase {
    // The numbers Voice Isolation uses, scaled down 100 times so every take
    // length can be tried.
    private let shortest: Int64 = 3_840, longest: Int64 = 28_800, crossfade: Int64 = 10

    /// Joins segments of a "render" that changes nothing.
    private func joined(_ take: [Float], _ plan: SegmentPlan) -> [Float] {
        var joiner = SegmentJoiner(plan)
        var out: [Float] = []
        for k in 0..<plan.count {
            out += joiner.add(Array(take[Int(plan.start(k))..<Int(plan.renderEnd(k))]))
        }
        return out
    }

    func testJoinedTakeKeepsLengthAndTiming() {
        // A ramp: a sample from the wrong moment has the wrong value.
        let ramp = (0..<130_000).map { Float($0) }
        var lengths = Array(1...60) + Array(3_800...3_900) + Array(7_670...7_700) + Array(11_500...11_560)
        lengths += [15_359, 15_360, 15_361, 28_801, 115_200, 115_203, 115_209, 115_211, 129_999]
        for parallel in 1...4 {
            for total in lengths {
                let plan = SegmentPlan(total: Int64(total), parallel: parallel, shortest: shortest, longest: longest, crossfade: crossfade)
                let take = Array(ramp[0..<total])
                let out = joined(take, plan)
                XCTAssertEqual(out.count, total, "\(total) frames, \(parallel) at a time")
                guard out.count == total else { return }
                let off = zip(out, take).map { abs($0 - $1) }.max() ?? 0
                XCTAssertLessThan(off, 0.1, "\(total) frames, \(parallel) at a time: audio from the wrong moment")
            }
        }
    }

    func testSegmentsStayWithinTheirLimits() {
        for total: Int64 in [100, 3_840, 3_841, 30_000, 115_203, 1_000_000] {
            let plan = SegmentPlan(total: total, parallel: 4, shortest: shortest, longest: longest, crossfade: crossfade)
            XCTAssertEqual(plan.bounds.first, 0)
            XCTAssertEqual(plan.bounds.last, total)
            for k in 0..<plan.count {
                XCTAssertLessThanOrEqual(plan.renderEnd(k), total)
                XCTAssertLessThan(plan.bounds[k + 1] - plan.start(k), longest + crossfade)
                if k > 0 { XCTAssertGreaterThanOrEqual(plan.bounds[k + 1] - plan.start(k), crossfade) }
            }
        }
    }

    /// The crossfade itself: each segment hands over to the next smoothly.
    func testSegmentsFadeIntoEachOther() {
        let plan = SegmentPlan(total: 40, parallel: 2, shortest: 20, longest: 100, crossfade: 4)
        XCTAssertEqual(plan.bounds, [0, 21, 40])
        var joiner = SegmentJoiner(plan)
        let first = joiner.add([Float](repeating: 0, count: Int(plan.renderEnd(0))))
        let second = joiner.add([Float](repeating: 1, count: Int(plan.renderEnd(1) - plan.start(1))))
        XCTAssertEqual(first.count, 21)
        XCTAssertEqual(second.count, 19)
        XCTAssertEqual(Array(second.prefix(5)).map { ($0 * 10).rounded() / 10 }, [0.2, 0.4, 0.6, 0.8, 1])
    }
}
