import Foundation

/// Tap tempo: tap along with the song and read the speed off the taps.
public struct TapTempo: Equatable, Sendable {
    /// Two taps could be an accidental double tap, so the tempo waits for a third.
    public static let tapsNeeded = 3
    /// Averaging over the last few beats irons out uneven tapping, and still
    /// follows someone who settles into a different speed.
    static let tapsKept = 9
    /// Longer than this between taps means starting over, not a very slow song.
    static let longestGap: TimeInterval = 2

    private var times: [TimeInterval] = []

    public init() {}

    /// Taps counted towards the tempo so far.
    public var count: Int { times.count }

    /// Adds a tap and returns the tempo, once there are enough taps to tell.
    public mutating func tap(at time: TimeInterval) -> Double? {
        if let last = times.last {
            let gap = time - last
            if gap <= 0 || gap > Self.longestGap {
                times = []
            } else if times.count >= Self.tapsNeeded {
                // Far off the pace so far: a new tempo, or a missed beat.
                let pace = (last - times[0]) / Double(times.count - 1)
                if gap > pace * 1.5 || gap < pace * 0.6 { times = [last] }
            }
        }
        times.append(time)
        if times.count > Self.tapsKept { times.removeFirst(times.count - Self.tapsKept) }
        guard times.count >= Self.tapsNeeded else { return nil }
        let beat = (time - times[0]) / Double(times.count - 1)
        let range = MetronomeSettings.bpmRange
        return min(max((60 / beat).rounded(), range.lowerBound), range.upperBound)
    }
}

/// How a held button repeats: a wait before the first step, a few slow steps
/// so you can stop on the one you want, then faster and faster.
public enum HoldRepeat {
    /// Seconds a button is held before it starts repeating.
    public static let startDelay: TimeInterval = 0.4
    static let slowSteps = 4
    static let slowest: TimeInterval = 0.33
    static let fastest: TimeInterval = 0.045

    /// Seconds from repeat number `step` (0 is the first) to the next one.
    public static func pause(after step: Int) -> TimeInterval {
        guard step >= slowSteps else { return slowest }
        return max(fastest, slowest * pow(0.8, Double(step - slowSteps + 1)))
    }
}
