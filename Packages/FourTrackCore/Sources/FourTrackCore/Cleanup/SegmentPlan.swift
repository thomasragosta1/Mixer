import Foundation

/// How a take is cut up for a slow render: segments that are rendered on their
/// own (in parallel) and joined again with a short crossfade. The joined
/// result is always exactly as long as the take.
public struct SegmentPlan: Equatable, Sendable {
    /// Where the segments meet, from 0 to the take's length.
    public let bounds: [Int64]
    /// Frames each segment runs on past its end, to fade into the next one.
    public let crossfade: Int64

    public var count: Int { bounds.count - 1 }

    /// One segment per worker, but never shorter than `shortest` or longer
    /// than `longest`.
    public init(total: Int64, parallel: Int, shortest: Int64, longest: Int64, crossfade: Int64) {
        let length = min(longest, max(shortest, total / Int64(max(1, parallel)) + 1))
        var bounds: [Int64] = [0]
        while let last = bounds.last, last < total {
            let next = last + length
            // A leftover too short to hold the crossfade joins the segment before it.
            bounds.append(next + crossfade > total ? total : next)
        }
        if bounds.count == 1 { bounds.append(total) }
        self.bounds = bounds
        self.crossfade = crossfade
    }

    public func start(_ k: Int) -> Int64 { bounds[k] }

    /// How far segment `k` is rendered: into the next one by the crossfade.
    public func renderEnd(_ k: Int) -> Int64 {
        k == count - 1 ? bounds[count] : bounds[k + 1] + crossfade
    }
}

/// Joins rendered segments, in order.
public struct SegmentJoiner {
    private let plan: SegmentPlan
    private var next = 0
    /// The previous segment's extra tail, to be faded into the next one.
    private var carry: [Float] = []

    public init(_ plan: SegmentPlan) {
        self.plan = plan
    }

    /// Takes the next segment (`renderEnd - start` samples) and returns the
    /// finished audio up to where the segment after it begins.
    public mutating func add(_ segment: [Float]) -> [Float] {
        var samples = segment
        let fade = min(carry.count, samples.count)
        for i in 0..<fade {
            let t = Float(i + 1) / Float(fade + 1)
            samples[i] = carry[i] * (1 - t) + samples[i] * t
        }
        let keep = min(samples.count, Int(plan.bounds[next + 1] - plan.bounds[next]))
        carry = Array(samples[keep...])
        samples.removeSubrange(keep...)
        next += 1
        return samples
    }
}
