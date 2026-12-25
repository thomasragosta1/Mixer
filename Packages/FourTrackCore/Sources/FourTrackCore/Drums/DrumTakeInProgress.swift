import Foundation

/// A drum take while it's being played. Its hits are only in memory until Stop,
/// so a copy is written about once a second; if the app is killed (or the
/// battery dies), the take is put into its track when the project is next opened.
public struct DrumTakeInProgress: Codable, Equatable, Sendable {
    public let id: UUID
    public let trackIndex: Int
    /// Timeline position the take began at.
    public let start: Double
    /// How far it had got.
    public private(set) var end: Double
    public private(set) var hits: [DrumHit]
    /// For a track of its own, if the one it was played on has changed.
    public let kit: DrumKit
    /// Stands for the hits the track had before the take.
    let trackBefore: UInt64

    public init(id: UUID = UUID(), on track: Track, from start: Double) {
        self.id = id
        self.trackIndex = track.index
        self.start = start
        self.end = start
        self.hits = []
        self.kit = track.drumKit
        self.trackBefore = DrumTakeInProgress.fingerprint(of: track.drumHits)
    }

    public mutating func update(hits: [DrumHit], until end: Double) {
        self.hits = hits
        self.end = max(start, end)
    }

    /// What to do with a take that was cut short.
    public enum Place: Equatable, Sendable {
        /// It was saved after all, or there's nothing in it.
        case nothingToDo
        case itsTrack
        /// Its track is no longer the one it was played over (an update from
        /// another device, say): it mustn't replace anything there.
        case newTrack
    }

    public func place(in project: Project) -> Place {
        guard !hits.isEmpty else { return .nothingToDo }
        guard project.tracks.indices.contains(trackIndex), project.tracks[trackIndex].isDrums else { return .newTrack }
        let track = project.tracks[trackIndex]
        if hits.allSatisfy(track.drumHits.contains) { return .nothingToDo }
        return DrumTakeInProgress.fingerprint(of: track.drumHits) == trackBefore ? .itsTrack : .newTrack
    }

    private static func fingerprint(of hits: [DrumHit]) -> UInt64 {
        var data = Data()
        for hit in hits {
            withUnsafeBytes(of: hit.time.bitPattern.bigEndian) { data.append(contentsOf: $0) }
            data.append(UInt8(truncatingIfNeeded: hit.pad))
        }
        return SyncPlanner.hash(data)
    }

    /// Starts with a dot, so it never syncs.
    private static let filePrefix = ".drum-take-"

    static func fileName(_ id: UUID) -> String { "\(filePrefix)\(id.uuidString).json" }

    static func isFileName(_ name: String) -> Bool { name.hasPrefix(filePrefix) && name.hasSuffix(".json") }
}

extension ProjectStore {
    public func drumTakeURL(_ take: UUID, project id: UUID) -> URL {
        fileURL(DrumTakeInProgress.fileName(take), in: id)
    }

    /// Drum takes that were cut short, oldest first.
    public func waitingDrumTakes(project id: UUID) -> [DrumTakeInProgress] {
        let folder = directory(for: id)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let found = names.filter(DrumTakeInProgress.isFileName).compactMap { name -> (take: DrumTakeInProgress, modified: Date)? in
            let url = folder.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), let take = try? JSONDecoder().decode(DrumTakeInProgress.self, from: data) else { return nil }
            let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            return (take, modified ?? .distantPast)
        }
        return found.sorted { $0.modified < $1.modified }.map(\.take)
    }

    public func saveDrumTake(_ take: DrumTakeInProgress, project id: UUID) throws {
        try JSONEncoder().encode(take).write(to: drumTakeURL(take.id, project: id), options: .atomic)
    }

    public func clearDrumTake(_ take: UUID, project id: UUID) {
        try? FileManager.default.removeItem(at: drumTakeURL(take, project: id))
    }
}
