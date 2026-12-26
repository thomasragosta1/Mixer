import Foundation

/// What iCloud sync knows about each project, so only real changes travel.
///
/// A project is one small record (its project.json plus a manifest of its
/// audio files) and one record per audio file. Audio records are immutable:
/// a file that changes gets a new remote ID and a new record, and the old one
/// is deleted. So editing a slider re-sends a few kilobytes, and re-recording
/// one track re-sends that track only.

/// Cheap change detection for a file on disk.
public struct FileFingerprint: Codable, Equatable, Sendable {
    public var size: Int64
    public var modified: Double

    /// Stands for a file iCloud has but this device doesn't (it's lost, or
    /// still has to be downloaded). Matches no real file.
    public static let absent = FileFingerprint(size: -1, modified: 0)

    public init(size: Int64, modified: Double) {
        self.size = size
        self.modified = modified
    }
}

/// An audio file as it was last confirmed in iCloud.
public struct SyncedFile: Codable, Equatable, Sendable {
    public var fingerprint: FileFingerprint
    public var remoteID: String

    public init(fingerprint: FileFingerprint, remoteID: String) {
        self.fingerprint = fingerprint
        self.remoteID = remoteID
    }
}

/// An audio file waiting to be uploaded under a new remote ID.
public struct OutgoingFile: Codable, Equatable, Sendable {
    public var projectID: UUID
    public var fileName: String
    public var fingerprint: FileFingerprint
    public var remoteID: String
    /// The compressed copy for upload has been written.
    public var staged: Bool

    public init(projectID: UUID, fileName: String, fingerprint: FileFingerprint, remoteID: String, staged: Bool = false) {
        self.projectID = projectID
        self.fileName = fileName
        self.fingerprint = fingerprint
        self.remoteID = remoteID
        self.staged = staged
    }

    public var recordName: String { SyncNames.audioRecordName(project: projectID, remoteID: remoteID) }
}

public struct ProjectSyncState: Codable, Equatable, Sendable {
    /// Hash of the project.json last sent or received.
    public var metadataHash: UInt64?
    /// Audio confirmed in iCloud, by local file name.
    public var files: [String: SyncedFile] = [:]
    /// Hash of the project.json another device last sent here. While that's
    /// what is on disk, nothing has been changed on this device since.
    public var receivedHash: UInt64?

    public init(metadataHash: UInt64? = nil, files: [String: SyncedFile] = [:]) {
        self.metadataHash = metadataHash
        self.files = files
    }
}

public struct SyncLedger: Codable, Equatable, Sendable {
    public var projects: [UUID: ProjectSyncState] = [:]
    /// Uploads in flight, by audio record name.
    public var outgoing: [String: OutgoingFile] = [:]
    /// CloudKit system fields (change tags) of the last known server records.
    public var systemFields: [String: Data] = [:]

    public init() {}

    /// The manifest a project record carries: every audio file and the remote
    /// ID holding its current content (confirmed or still uploading).
    public func manifest(for id: UUID) -> [String: String] {
        var m = (projects[id]?.files ?? [:]).mapValues(\.remoteID)
        for file in outgoing.values where file.projectID == id { m[file.fileName] = file.remoteID }
        return m
    }

    /// Records the end of an upload.
    public mutating func confirmUpload(recordName: String) {
        guard let file = outgoing.removeValue(forKey: recordName) else { return }
        var state = projects[file.projectID] ?? ProjectSyncState()
        state.files[file.fileName] = SyncedFile(fingerprint: file.fingerprint, remoteID: file.remoteID)
        projects[file.projectID] = state
    }

    /// Forgets a project (deleted here or in iCloud), with its pending uploads.
    public mutating func forget(_ id: UUID) {
        projects[id] = nil
        outgoing = outgoing.filter { $0.value.projectID != id }
        systemFields[SyncNames.projectRecordName(id)] = nil
    }
}

public enum SyncNames {
    public static let zoneName = "Projects"
    public static let projectType = "Project"
    public static let audioType = "AudioFile"

    public static func projectRecordName(_ id: UUID) -> String { id.uuidString }

    public static func audioRecordName(project: UUID, remoteID: String) -> String { "\(project.uuidString).\(remoteID)" }

    /// The project an audio record belongs to.
    public static func project(ofAudioRecord name: String) -> UUID? {
        guard let dot = name.firstIndex(of: ".") else { return nil }
        return UUID(uuidString: String(name[..<dot]))
    }

    public static func remoteID(ofAudioRecord name: String) -> String? {
        guard let dot = name.firstIndex(of: ".") else { return nil }
        return String(name[name.index(after: dot)...])
    }

    /// Audio worth syncing: the tracks, their Clean Up renders and binned
    /// tracks. Not scratch recordings, splice temps or waveform caches.
    public static func isSyncable(_ fileName: String) -> Bool {
        fileName.hasSuffix(".caf") && !fileName.hasPrefix(".") && !fileName.contains(".splice-") && !fileName.contains("/")
    }

    private static let separator: Character = "\u{1F}"

    public static func encodeManifest(_ manifest: [String: String]) -> [String] {
        manifest.sorted { $0.key < $1.key }.map { "\($0.key)\(separator)\($0.value)" }
    }

    public static func decodeManifest(_ entries: [String]) -> [String: String] {
        var m: [String: String] = [:]
        for entry in entries {
            let parts = entry.split(separator: separator, maxSplits: 1).map(String.init)
            guard parts.count == 2, isSyncable(parts[0]), !parts[1].isEmpty else { continue }
            m[parts[0]] = parts[1]
        }
        return m
    }
}

extension Project {
    /// Every audio file project.json names: takes, Clean Up renders and
    /// deleted tracks that can still be recovered.
    public var syncedAudioNames: Set<String> {
        let all = tracks + deletedTracks.map(\.track)
        return Set(all.flatMap { [$0.audioFileName, $0.cleanedFileName].compactMap { $0 } })
    }

    /// The same edit of the same project: at most the playhead moved.
    public func isSameVersion(as other: Project) -> Bool {
        var mine = self
        mine.playheadSeconds = other.playheadSeconds
        return mine == other
    }

    /// Nothing is lost when one replaces the other: at most the playhead, the
    /// time of the edit and whether it's in the bin are different.
    public func hasSameContent(as other: Project) -> Bool {
        var mine = self
        mine.updatedAt = other.updatedAt
        mine.deletedAt = other.deletedAt
        return mine.isSameVersion(as: other)
    }
}

public enum SyncPlanner {
    /// What to upload and what to retire after local changes.
    public struct Outgoing: Equatable, Sendable {
        /// Files whose content isn't in iCloud yet.
        public var uploads: [String] = []
        /// Remote IDs no longer used by any file.
        public var retired: [String] = []
        /// File name → remote ID of audio that's gone from this device though
        /// the project still uses it. iCloud's copy is the good one: it's kept
        /// and downloaded again.
        public var lost: [String: String] = [:]

        /// Everything on this device is in iCloud (or on its way there).
        public var isEmpty: Bool { uploads.isEmpty && retired.isEmpty }
    }

    /// Compares the audio on disk with what iCloud has (or is receiving).
    /// `needed` is the audio project.json names: a needed file that's missing
    /// here was lost, not deleted.
    public static func outgoing(local: [String: FileFingerprint], synced: [String: SyncedFile], uploading: [String: FileFingerprint], needed: Set<String> = []) -> Outgoing {
        var plan = Outgoing()
        for (name, fingerprint) in local.sorted(by: { $0.key < $1.key }) {
            if synced[name]?.fingerprint == fingerprint || uploading[name] == fingerprint { continue }
            plan.uploads.append(name)
        }
        for (name, file) in synced.sorted(by: { $0.key < $1.key }) where local[name] != file.fingerprint {
            if local[name] == nil, needed.contains(name) {
                plan.lost[name] = file.remoteID
            } else {
                plan.retired.append(file.remoteID)
            }
        }
        return plan
    }

    /// iCloud has other audio for a file this device holds unchanged. When
    /// both have the same edit of a project, that audio was swapped without an
    /// edit (uploaded again, or an undo by an earlier version of the app). It
    /// has to be downloaded: it may not be what this device has. `retired` are
    /// IDs this device has already replaced, coming back in an older record.
    public static func hasOtherAudio(remote: [String: String], synced: [String: SyncedFile], local: [String: FileFingerprint], retired: Set<String>) -> Bool {
        remote.contains { name, remoteID in
            guard let mine = synced[name], mine.remoteID != remoteID, !retired.contains(remoteID) else { return false }
            return local[name] == mine.fingerprint
        }
    }

    /// Matches this device's notes to iCloud's file list when both hold the
    /// same version of a project: after the notes were lost, so nothing is
    /// uploaded twice, and to fill a gap on either side. Returns the new notes
    /// and the remote IDs they no longer use. (Not when `hasOtherAudio`.)
    ///
    /// With `sending`, this device is about to send its own file list, so what
    /// iCloud's lacks is no gap.
    public static func sameVersion(remote: [String: String], synced: [String: SyncedFile], local: [String: FileFingerprint], needed: Set<String>, retired: Set<String>, sending: Bool) -> (files: [String: SyncedFile], unused: [String]) {
        var files = synced
        var unused: [String] = []
        for (name, remoteID) in remote.sorted(by: { $0.key < $1.key }) where synced[name]?.remoteID != remoteID && !retired.contains(remoteID) {
            if let fingerprint = local[name] {
                // Noted as something else, so it was changed here since: this
                // device's is uploaded in its place.
                guard synced[name] == nil else {
                    unused.append(remoteID)
                    continue
                }
                files[name] = SyncedFile(fingerprint: fingerprint, remoteID: remoteID)
            } else if needed.contains(name) {
                if let mine = synced[name] { unused.append(mine.remoteID) }
                files[name] = SyncedFile(fingerprint: .absent, remoteID: remoteID)
            }
        }
        if !sending {
            // Audio another device couldn't find in iCloud: upload it again.
            for (name, mine) in synced.sorted(by: { $0.key < $1.key }) where remote[name] == nil && needed.contains(name) && local[name] != nil {
                files[name] = nil
                unused.append(mine.remoteID)
            }
        }
        return (files, unused)
    }

    /// What to do on this device to match a project's manifest from iCloud.
    public struct Incoming: Equatable, Sendable {
        /// File name → remote ID to download.
        public var downloads: [String: String] = [:]
        /// Local files the remote project no longer has.
        public var removals: [String] = []
    }

    public static func incoming(remote: [String: String], synced: [String: SyncedFile], local: [String: FileFingerprint]) -> Incoming {
        var plan = Incoming()
        for (name, remoteID) in remote {
            // Already have this exact content, unchanged since it was synced.
            if let s = synced[name], s.remoteID == remoteID, local[name] == s.fingerprint { continue }
            plan.downloads[name] = remoteID
        }
        plan.removals = local.keys.filter { remote[$0] == nil }.sorted()
        return plan
    }

    /// FNV-1a, for spotting changed project.json without a crypto dependency.
    public static func hash(_ data: Data) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for byte in data {
            h ^= UInt64(byte)
            h = h &* 0x100000001b3
        }
        return h
    }
}
