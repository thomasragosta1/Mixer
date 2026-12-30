import Foundation

/// A recording that never made it into its track: the app was killed before it
/// was saved, or saving failed. See `ProjectStore.waitingTakes(project:)`.
public struct WaitingTake: Equatable, Sendable {
    let name: ScratchName
    /// The recorded audio.
    public let url: URL
    /// Where the take belongs, if its marker can be read.
    public let marker: PendingRecording?
    /// When it was last recorded into.
    public let modified: Date

    /// What the speaker played during the take, if it's to be taken out again.
    public var playedURL: URL { sibling(name.played) }
    /// The recording without it, while the take is being saved.
    public var dryURL: URL { sibling(name.dry) }

    private func sibling(_ fileName: String) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(fileName)
    }

    public var take: UUID? { name.take }
    /// Saving failed before for a reason that may not go away (`setAside`).
    public var isSetAside: Bool { name.isSetAside }
}

/// The names of a take's scratch recording and the files that go with it. All
/// start with a dot, so they never sync and are never mistaken for a track.
struct ScratchName: Equatable, Sendable {
    /// nil: the one name all takes shared in earlier versions.
    var take: UUID?
    var isSetAside = false

    var audio: String { stem + ".caf" }
    var marker: String { stem + ".json" }
    // Not .caf: on their own these two aren't a recording.
    var played: String { stem + ".played" }
    var dry: String { stem + ".dry" }

    private var stem: String {
        guard let take else { return ScratchName.recording }
        return "\(isSetAside ? ScratchName.kept : ScratchName.recording)-\(take.uuidString)"
    }

    private static let recording = ".recording"
    private static let kept = ".kept-recording"

    init(take: UUID?, isSetAside: Bool = false) {
        self.take = take
        // Only a take with a name of its own can be set aside.
        self.isSetAside = isSetAside && take != nil
    }

    init?(audio fileName: String) { self.init(fileName, suffix: ".caf") }
    /// From any of the files that are worth nothing without the recording.
    init?(companion fileName: String) {
        guard let suffix = [".json", ".played", ".dry"].first(where: fileName.hasSuffix) else { return nil }
        self.init(fileName, suffix: suffix)
    }

    private init?(_ fileName: String, suffix: String) {
        guard fileName.hasSuffix(suffix) else { return nil }
        let stem = String(fileName.dropLast(suffix.count))
        if stem == ScratchName.recording {
            self.init(take: nil)
            return
        }
        for (prefix, isSetAside) in [(ScratchName.kept, true), (ScratchName.recording, false)]
        where stem.hasPrefix(prefix + "-") {
            guard let take = UUID(uuidString: String(stem.dropFirst(prefix.count + 1))) else { return nil }
            self.init(take: take, isSetAside: isSetAside)
            return
        }
        return nil
    }
}
