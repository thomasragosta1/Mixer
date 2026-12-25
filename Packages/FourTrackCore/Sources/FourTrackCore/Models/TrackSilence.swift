/// Why a track can't be heard. Mixing shows it, because its page has no Mute
/// button and moving sliders on a silent track changes nothing you can hear.
public enum TrackSilence: Equatable, Sendable {
    case muted
    /// Other tracks are soloed and this one isn't. Their indices, top to bottom.
    case othersSoloed([Int])
}

extension Project {
    /// Nil when the track is heard.
    public func silence(of index: Int) -> TrackSilence? {
        guard !isAudible(index) else { return nil }
        // Muted wins: with both, turning solo off would still leave silence.
        if tracks[index].mute { return .muted }
        return .othersSoloed(laneOrder.filter { tracks[$0].solo })
    }
}
