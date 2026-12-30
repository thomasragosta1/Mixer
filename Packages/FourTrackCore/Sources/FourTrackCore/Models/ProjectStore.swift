import Foundation

/// Persists project metadata as JSON next to the project's audio files:
///
///     <root>/<project-id>/project.json
///     <root>/<project-id>/track1.caf ... track4.caf
///     <root>/<project-id>/track1.cleaned.caf
///     <root>/<project-id>/track1.peaks
///
/// `root` is `Application Support/Projects` in the app. Stateless apart from
/// its root URL, so it is safe to use from background tasks.
public final class ProjectStore: @unchecked Sendable {
    public let rootURL: URL
    private let fm = FileManager.default
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()
    private let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    /// Called after a project is saved or deleted (iCloud sync listens). May
    /// be called from any thread.
    public var onChange: (@Sendable (UUID) -> Void)?

    public init(rootURL: URL) throws {
        self.rootURL = rootURL
        try fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
    }

    /// A store whose folder can't be made right now (no free space). It's
    /// empty, and every new project tries again: it either lands in the right
    /// place or fails with an error, never somewhere temporary.
    public init(creatingLater rootURL: URL) {
        self.rootURL = rootURL
    }

    // MARK: Paths

    public func directory(for id: UUID) -> URL {
        rootURL.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    public func metadataURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("project.json")
    }

    public static func audioFileName(track index: Int) -> String { "track\(index + 1).caf" }
    public static func cleanedFileName(track index: Int) -> String { "track\(index + 1).cleaned.caf" }
    public static func peaksFileName(track index: Int) -> String { "track\(index + 1).peaks" }

    public func fileURL(_ name: String, in id: UUID) -> URL {
        directory(for: id).appendingPathComponent(name)
    }

    public func audioURL(project id: UUID, track index: Int) -> URL {
        fileURL(ProjectStore.audioFileName(track: index), in: id)
    }

    public func cleanedURL(project id: UUID, track index: Int) -> URL {
        fileURL(ProjectStore.cleanedFileName(track: index), in: id)
    }

    public func peaksURL(project id: UUID, track index: Int) -> URL {
        fileURL(ProjectStore.peaksFileName(track: index), in: id)
    }

    /// Scratch file the input tap writes into while recording. Every take has
    /// its own, so saving one can never touch another's. Without a take: the
    /// one name all takes shared in earlier versions, still recovered.
    public func recordingTempURL(project id: UUID, take: UUID? = nil) -> URL {
        fileURL(ScratchName(take: take).audio, in: id)
    }

    // MARK: CRUD

    public func create(name: String? = nil, mode: ProjectMode = .simple, now: Date = Date()) throws -> Project {
        let project = Project(name: name ?? nextDefaultName(), createdAt: now, mode: mode)
        try fm.createDirectory(at: directory(for: project.id), withIntermediateDirectories: true)
        try save(project)
        return project
    }

    public func save(_ project: Project) throws {
        let dir = directory(for: project.id)
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let data = try encoder.encode(project)
        try data.write(to: metadataURL(for: project.id), options: .atomic)
        onChange?(project.id)
    }

    public func load(id: UUID) throws -> Project {
        let data = try Data(contentsOf: metadataURL(for: id))
        return try decoder.decode(Project.self, from: data)
    }

    /// Everything in the projects folder, read once.
    public func loadLibrary() -> ProjectLibrary {
        var library = ProjectLibrary()
        for id in allProjectIDs() {
            if let project = try? load(id: id) {
                if project.deletedAt == nil {
                    library.projects.append(project)
                } else {
                    library.binned.append(project)
                }
            } else if let unreadable = describeUnreadable(id) {
                library.unreadable.append(unreadable)
            }
        }
        library.projects.sort { $0.createdAt > $1.createdAt }
        library.binned.sort { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        library.unreadable.sort { $0.modifiedAt > $1.modifiedAt }
        return library
    }

    /// Live projects, newest first. Unreadable folders are skipped here (see
    /// `loadLibrary`), never deleted.
    public func loadAll() -> [Project] { loadLibrary().projects }

    /// Projects in the bin, most recently deleted first.
    public func loadBin() -> [Project] { loadLibrary().binned }

    /// What can still be said about a project that doesn't decode.
    private func describeUnreadable(_ id: UUID) -> UnreadableProject? {
        let url = metadataURL(for: id)
        // Deleted between listing the folder and reading it.
        guard let attributes = try? fm.attributesOfItem(atPath: url.path) else { return nil }
        let json = metadataData(for: id).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        return UnreadableProject(
            id: id,
            name: json?["name"] as? String,
            modifiedAt: attributes[.modificationDate] as? Date ?? .distantPast,
            isDeleted: json?["deletedAt"] is NSNumber
        )
    }

    /// Moves a project to the bin. Nothing is removed from disk.
    public func moveToBin(id: UUID, now: Date = Date()) throws {
        var project = try load(id: id)
        project.deletedAt = now
        project.markEdited(now: now)
        try save(project)
    }

    /// Takes a project back out of the bin.
    public func restore(id: UUID) throws {
        var project = try load(id: id)
        project.deletedAt = nil
        project.markEdited()
        try save(project)
    }

    /// Adds a finished audio file as a new track, in one step: reads the
    /// project as it is on disk now, picks a lane that is still free, moves the
    /// file in and saves. If anything fails, the project is as it was and the
    /// file is back where it came from. Returns the saved project.
    @discardableResult
    public func addTrack(movingAudioFrom file: URL, peaks: [Float], name: String, to id: UUID) throws -> Project {
        var project = try load(id: id)
        guard let slot = project.freeSlotForRecovery() else { throw TrackBinError.noFreeLane }
        let audio = audioURL(project: id, track: slot)
        let peaksURL = peaksURL(project: id, track: slot)
        // Clear whatever the empty slot may still have on disk.
        for stale in [audio, cleanedURL(project: id, track: slot), peaksURL] { try? fm.removeItem(at: stale) }
        try fm.moveItem(at: file, to: audio)
        do {
            var track = Track(index: slot, name: name)
            track.audioFileName = audio.lastPathComponent
            project.placeRecovered(track, in: slot)
            refreshDurations(&project)
            project.markEdited()
            try save(project)
        } catch {
            try? fm.moveItem(at: audio, to: file)
            throw error
        }
        // Only a cache: the waveform is rebuilt if this fails.
        try? PeakGenerator.write(peaks, to: peaksURL)
        return project
    }

    /// Moves projects out of `folder`, where earlier versions put them when the
    /// real folder couldn't be made. One that already exists here stays there.
    public func adoptProjects(from folder: URL) {
        guard folder.standardizedFileURL != rootURL.standardizedFileURL,
              let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where UUID(uuidString: name) != nil {
            let target = rootURL.appendingPathComponent(name, isDirectory: true)
            guard !fm.fileExists(atPath: target.path) else { continue }
            try? fm.moveItem(at: folder.appendingPathComponent(name, isDirectory: true), to: target)
        }
        if (try? fm.contentsOfDirectory(atPath: folder.path))?.isEmpty == true { try? fm.removeItem(at: folder) }
    }

    /// Whether the project's folder holds any recording at all: a track, a
    /// deleted one, or a take that is still waiting to be saved.
    public func holdsAudio(project id: UUID) -> Bool {
        let names = (try? fm.contentsOfDirectory(atPath: directory(for: id).path)) ?? []
        return names.contains { $0.hasSuffix(".caf") }
    }

    /// Permanently removes a project and its audio. Only the bin calls this.
    public func delete(id: UUID) throws {
        let dir = directory(for: id)
        if fm.fileExists(atPath: dir.path) {
            try fm.removeItem(at: dir)
        }
        onChange?(id)
    }

    // MARK: Track bin

    public enum TrackBinError: Error, Equatable {
        case notFound
        /// All four lanes already hold audio.
        case noFreeLane
    }

    /// Moves a track's audio aside and its settings into the project's own bin
    /// ("Deleted Tracks"), clears its lane and saves the project. If the save
    /// fails, `project` and the files are as they were.
    public func binTrack(_ project: inout Project, index: Int, now: Date = Date()) throws {
        let id = UUID()
        var updated = project
        var track = project.tracks[index]
        var files = SafeRename(in: directory(for: project.id))
        do {
            track.audioFileName = try files.rename(track.audioFileName, to: "deleted-\(id.uuidString).caf")
            track.cleanedFileName = try files.rename(track.cleanedFileName, to: "deleted-\(id.uuidString).cleaned.caf")
            updated.deletedTracks.append(DeletedTrack(id: id, track: track, deletedAt: now))
            updated.removeLane(index)
            refreshDurations(&updated)
            updated.markEdited(now: now)
            try save(updated)
        } catch {
            files.cancel()
            throw error
        }
        files.finish()
        project = updated
        try? fm.removeItem(at: peaksURL(project: project.id, track: index))
    }

    /// Puts a deleted track back into a free lane and saves the project;
    /// returns the lane's track index. If the save fails, `project` and the
    /// track's files are as they were.
    @discardableResult
    public func recoverTrack(_ project: inout Project, id: UUID) throws -> Int {
        guard let entry = project.deletedTracks.first(where: { $0.id == id }) else { throw TrackBinError.notFound }
        guard let slot = project.freeSlotForRecovery() else { throw TrackBinError.noFreeLane }
        var updated = project
        var track = entry.track
        // Its audio is gone: leave the entry alone rather than recover an empty
        // track. What's in the slot stays, too: it may be that very audio.
        if let name = track.audioFileName, !fm.fileExists(atPath: fileURL(name, in: project.id).path) {
            throw CocoaError(.fileNoSuchFile)
        }
        // Clear whatever an empty slot may still have on disk.
        for name in [ProjectStore.audioFileName(track: slot), ProjectStore.cleanedFileName(track: slot), ProjectStore.peaksFileName(track: slot)] {
            try? fm.removeItem(at: fileURL(name, in: project.id))
        }
        var files = SafeRename(in: directory(for: project.id))
        do {
            if track.audioFileName != nil {
                track.audioFileName = try files.rename(track.audioFileName, to: ProjectStore.audioFileName(track: slot))
                guard track.audioFileName != nil else { throw CocoaError(.fileNoSuchFile) }
            }
            // Clean Up can be rendered again, so a lost copy doesn't stop this.
            track.cleanedFileName = (try? files.rename(track.cleanedFileName, to: ProjectStore.cleanedFileName(track: slot))) ?? nil
            updated.deletedTracks.removeAll { $0.id == id }
            updated.placeRecovered(track, in: slot)
            refreshDurations(&updated)
            updated.markEdited()
            try save(updated)
        } catch {
            files.cancel()
            throw error
        }
        files.finish()
        if track.cleanedFileName == nil, let lost = entry.track.cleanedFileName {
            try? fm.removeItem(at: fileURL(lost, in: project.id))
        }
        project = updated
        return slot
    }

    /// Renames that wait for project.json. Each file first gets its new name as
    /// a second one (a hard link: instant, no extra space), and the old name
    /// goes only once project.json has been saved. A crash or a full disk in
    /// between leaves every file the saved project points to in place.
    private struct SafeRename {
        private let folder: URL
        private var done: [(old: URL, new: URL)] = []
        private var fm: FileManager { .default }

        init(in folder: URL) { self.folder = folder }

        /// The new name, or nil when there's no such file.
        mutating func rename(_ name: String?, to newName: String) throws -> String? {
            guard let name else { return nil }
            let old = folder.appendingPathComponent(name)
            let new = folder.appendingPathComponent(newName)
            guard fm.fileExists(atPath: old.path) else { return nil }
            do {
                try fm.linkItem(at: old, to: new)
            } catch {
                do {
                    try fm.copyItem(at: old, to: new)
                } catch {
                    try? fm.removeItem(at: new)
                    throw error
                }
            }
            done.append((old, new))
            return newName
        }

        func finish() { for file in done { try? fm.removeItem(at: file.old) } }
        func cancel() { for file in done { try? fm.removeItem(at: file.new) } }
    }

    /// Erases a deleted track's audio for good.
    public func deleteTrackPermanently(_ project: inout Project, id: UUID) {
        guard let entry = project.deletedTracks.first(where: { $0.id == id }) else { return }
        let dir = directory(for: project.id)
        for name in [entry.track.audioFileName, entry.track.cleanedFileName].compactMap({ $0 }) {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
        project.deletedTracks.removeAll { $0.id == id }
    }

    /// "New Project", "New Project 2", ... like Voice Memos' "New Recording N".
    public func nextDefaultName() -> String {
        let names = Set(loadAll().map(\.name))
        let base = "New Project"
        if !names.contains(base) { return base }
        var n = 2
        while names.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: Sync support

    /// Every project folder on disk, live or binned.
    public func allProjectIDs() -> [UUID] {
        guard let entries = try? fm.contentsOfDirectory(atPath: rootURL.path) else { return [] }
        return entries.compactMap(UUID.init(uuidString:)).filter { fm.fileExists(atPath: metadataURL(for: $0).path) }
    }

    public func metadataData(for id: UUID) -> Data? {
        try? Data(contentsOf: metadataURL(for: id))
    }

    /// Writes project.json received from another device, after checking it
    /// decodes. Doesn't call `onChange`: it isn't a local edit.
    public func replaceMetadata(_ data: Data, for id: UUID) throws {
        let project = try decoder.decode(Project.self, from: data)
        guard project.id == id else { throw CocoaError(.fileReadCorruptFile) }
        try fm.createDirectory(at: directory(for: id), withIntermediateDirectories: true)
        try data.write(to: metadataURL(for: id), options: .atomic)
    }

    /// The audio files sync carries for a project, with fingerprints.
    public func syncableFiles(in id: UUID) -> [String: FileFingerprint] {
        let dir = directory(for: id)
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return [:] }
        var out: [String: FileFingerprint] = [:]
        for name in names where SyncNames.isSyncable(name) {
            guard let attrs = try? fm.attributesOfItem(atPath: dir.appendingPathComponent(name).path) else { continue }
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let modified = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            out[name] = FileFingerprint(size: size, modified: modified)
        }
        return out
    }

    public func decodeProject(_ data: Data) -> Project? {
        try? decoder.decode(Project.self, from: data)
    }

    // MARK: Derived data

    /// Re-reads track lengths from disk and updates per-track and project durations.
    public func refreshDurations(_ project: inout Project) {
        for i in project.tracks.indices {
            if let name = project.tracks[i].audioFileName,
               let reader = try? CAFReader(url: fileURL(name, in: project.id)) {
                project.tracks[i].durationSeconds = reader.durationSeconds
            } else {
                project.tracks[i].durationSeconds = 0
            }
        }
        project.durationSeconds = project.tracks.map(\.durationSeconds).max() ?? 0
    }

    /// Removes temp files left behind by an interrupted splice, drum render,
    /// Clean Up, import or latency calibration. Files touched in the last
    /// `olderThan` seconds are left alone: they belong to a job that is still
    /// running. Scratch recordings are never touched: `waitingTakes(project:)`
    /// hands them back for recovery.
    public func cleanTemporaryFiles(project id: UUID, olderThan: TimeInterval = 60) {
        let dir = directory(for: id)
        guard let entries = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        let cutoff = Date().addingTimeInterval(-olderThan)
        // What belongs to a scratch recording that never came to be, or is gone.
        let orphans = entries.filter { name in
            ScratchName(companion: name).map { !entries.contains($0.audio) } ?? false
        }
        for name in entries.filter(ProjectStore.isTemporary) + orphans {
            let url = dir.appendingPathComponent(name)
            let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            if let modified, modified > cutoff { continue }
            try? fm.removeItem(at: url)
        }
    }

    static func isTemporary(_ name: String) -> Bool {
        name.contains(".splice-") || name.contains(".drums-") || name.contains(".cleanup-")
            || name.contains(".isolated-") || name.hasPrefix(".import-") || name == ".calibration.caf"
    }

    // MARK: Crash recovery

    public func pendingRecordingURL(project id: UUID, take: UUID? = nil) -> URL {
        fileURL(ScratchName(take: take).marker, in: id)
    }

    /// Written when recording starts so a take survives a crash or a kill
    /// before the splice runs.
    public func savePendingRecording(_ pending: PendingRecording, project id: UUID) throws {
        try encoder.encode(pending).write(to: pendingRecordingURL(project: id, take: pending.take), options: .atomic)
    }

    /// Rewrites the marker of a take that is waiting, also one that was set aside.
    public func updateMarker(of waiting: WaitingTake, to pending: PendingRecording, project id: UUID) throws {
        try encoder.encode(pending).write(to: fileURL(waiting.name.marker, in: id), options: .atomic)
    }

    public func pendingRecording(project id: UUID, take: UUID? = nil) -> PendingRecording? {
        let name = ScratchName(take: take)
        guard fm.fileExists(atPath: fileURL(name.audio, in: id).path) else { return nil }
        return marker(name, in: id)
    }

    private func marker(_ name: ScratchName, in id: UUID) -> PendingRecording? {
        guard let data = try? Data(contentsOf: fileURL(name.marker, in: id)) else { return nil }
        return try? decoder.decode(PendingRecording.self, from: data)
    }

    /// Removes one take's scratch recording and marker, once it's safely saved.
    public func clearPendingRecording(project id: UUID, take: UUID? = nil) {
        clear(ScratchName(take: take), in: id)
    }

    public func clear(_ waiting: WaitingTake, project id: UUID) {
        clear(waiting.name, in: id)
    }

    private func clear(_ name: ScratchName, in id: UUID) {
        for file in [name.marker, name.audio, name.played, name.dry] {
            try? fm.removeItem(at: fileURL(file, in: id))
        }
    }

    /// One take's scratch recording, whether or not anything has been written to it yet.
    public func waitingTake(project id: UUID, take: UUID?) -> WaitingTake {
        waitingTake(ScratchName(take: take), in: id)
    }

    private func waitingTake(_ name: ScratchName, in id: UUID) -> WaitingTake {
        let url = fileURL(name.audio, in: id)
        let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        return WaitingTake(name: name, url: url, marker: marker(name, in: id), modified: modified ?? .distantPast)
    }

    /// Recordings that never made it into their track (the app was killed, or
    /// saving failed), oldest first, with or without a readable marker.
    public func waitingTakes(project id: UUID) -> [WaitingTake] {
        let entries = (try? fm.contentsOfDirectory(atPath: directory(for: id).path)) ?? []
        return entries.compactMap { entry -> WaitingTake? in
            ScratchName(audio: entry).map { waitingTake($0, in: id) }
        }
        .sorted { ($0.modified, $0.url.lastPathComponent) < ($1.modified, $1.url.lastPathComponent) }
    }

    /// Keeps a take that can't be saved now under another name, so it no longer
    /// stands in the way of recording. It's tried again when the project opens.
    @discardableResult
    public func setAside(_ waiting: WaitingTake, project id: UUID) -> Bool {
        guard !waiting.isSetAside else { return true }
        let kept = ScratchName(take: waiting.name.take ?? UUID(), isSetAside: true)
        do {
            try fm.moveItem(at: waiting.url, to: fileURL(kept.audio, in: id))
        } catch {
            return false
        }
        // Without its marker the audio is still recovered, onto a free track.
        try? fm.moveItem(at: fileURL(waiting.name.marker, in: id), to: fileURL(kept.marker, in: id))
        try? fm.moveItem(at: waiting.playedURL, to: fileURL(kept.played, in: id))
        try? fm.removeItem(at: waiting.dryURL)
        return true
    }

    /// What a file looks like now, or nil if there is none.
    public func fingerprint(of url: URL) -> FileFingerprint? {
        guard let attributes = try? fm.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return FileFingerprint(size: size, modified: modified)
    }
}

/// Everything in the projects folder, sorted the way the lists show it.
public struct ProjectLibrary: Equatable, Sendable {
    /// Live projects, newest first.
    public var projects: [Project] = []
    /// Projects in the bin, most recently deleted first.
    public var binned: [Project] = []
    public var unreadable: [UnreadableProject] = []

    public init() {}
}

/// A project whose project.json this version can't read: damaged, or saved by
/// a newer version. Its files are left exactly as they are.
public struct UnreadableProject: Identifiable, Equatable, Sendable {
    public var id: UUID
    /// The name, when at least that much could be read.
    public var name: String?
    public var modifiedAt: Date
    /// It was in the bin when it was last saved.
    public var isDeleted: Bool
}

/// Everything needed to splice a scratch recording into its track later.
public struct PendingRecording: Codable, Equatable, Sendable {
    public var trackIndex: Int
    /// Timeline frame where recording started.
    public var insertFrame: Int64
    /// Frames of the scratch file to skip (latency + pre-roll), when known.
    public var skipFrames: Int64
    /// Frames to use after the skip, so the take ends where Stop was pressed.
    /// nil = everything that was captured (it never got to Stop).
    public var frameLimit: Int64?
    public var inputGainDB: Double
    public var route: AudioRouteKind
    /// Names the take's own scratch and marker files. nil: a take recorded
    /// before each had its own.
    public var take: UUID?
    /// The track's audio when the take started, to tell later whether
    /// something newer has been recorded there. nil: not known (see `take`).
    public var trackBefore: TrackAudio?
    /// The track's audio once this take was in it. Set as soon as the splice is
    /// done, before the project is saved.
    public var trackAfter: TrackAudio?
    /// Frame of the scratch file at which the playback in `playedURL` started.
    /// nil: there's no playback to take out of this recording.
    public var playedFrom: Int64?
    /// How often taking it out was started. If the app doesn't live to see the
    /// end of it, the take is saved with the playback in it.
    public var removals: Int?

    /// A track's audio file at one moment; `file` is nil for an empty track.
    public struct TrackAudio: Codable, Equatable, Sendable {
        public var file: FileFingerprint?

        public init(file: FileFingerprint?) {
            self.file = file
        }
    }

    public init(
        trackIndex: Int,
        insertFrame: Int64,
        skipFrames: Int64,
        frameLimit: Int64? = nil,
        inputGainDB: Double,
        route: AudioRouteKind,
        take: UUID? = nil,
        trackBefore: TrackAudio? = nil
    ) {
        self.trackIndex = trackIndex
        self.insertFrame = insertFrame
        self.skipFrames = skipFrames
        self.frameLimit = frameLimit
        self.inputGainDB = inputGainDB
        self.route = route
        self.take = take
        self.trackBefore = trackBefore
    }
}
