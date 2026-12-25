import Foundation
import FourTrackCore

/// What sync needs to know about, and tell, the screen a project is open on.
@MainActor
protocol OpenProjectSyncDelegate: AnyObject {
    /// Nothing has been edited since the project was opened, and nothing is
    /// recording, saving, cleaning or playing: a newer version from another
    /// device can replace what's on screen.
    var canAcceptRemoteUpdate: Bool { get }
    /// The project's files on disk were just replaced: reload them.
    func remoteUpdateApplied()
    /// A newer version from another device is waiting, but this one has edits.
    func remoteUpdateWaiting()
}

/// An update from another device, kept on disk until its audio has arrived.
struct IncomingProject: Codable, Equatable {
    var json: Data
    var manifest: [String: String]
    var updatedAt: Date
    var deleted = false
    /// When audio this update needs was first found missing from iCloud.
    var waitingSince: Date?
    /// The edit this device already has, with other audio behind it (uploaded
    /// again, or an undo by an earlier version of the app).
    var isSameEdit: Bool?
}

/// What happens to a project on this device when another device changed or
/// deleted it. Plain functions on the project store and local files, so they
/// can be tested without iCloud.
enum IncomingUpdate {
    enum Decision: Equatable {
        /// The update replaces this device's version.
        case apply
        /// This device's version is the newer one: the update is dropped.
        case keepOurs
        /// The project is open and busy (it's playing, say): not right now.
        case wait
        /// The project is open and has edits: the person chooses.
        case ask
    }

    /// The screen a project is open on.
    struct OpenScreen {
        var canAccept: Bool
        /// Something was saved since the project was opened.
        var hasEdits: Bool
    }

    enum Problem: Error {
        /// The update doesn't hold this project.
        case unreadable
        /// Some of its audio isn't here yet, and there's a version to protect.
        case audioMissing
    }

    /// The newest edit wins. `local` is nil when the project isn't on this
    /// device, `open` when it isn't on screen.
    static func decide(_ incoming: IncomingProject, local: Project?, open: OpenScreen?) -> Decision {
        guard let local else { return open == nil ? .apply : .wait }
        if let open, open.hasEdits { return .ask }
        guard incoming.updatedAt > local.updatedAt || (incoming.isSameEdit == true && incoming.updatedAt == local.updatedAt) else { return .keepOurs }
        guard let open else { return .apply }
        return open.canAccept ? .apply : .wait
    }

    /// Where a downloaded audio file waits, ready to use.
    static func arrivedURL(_ remoteID: String, project id: UUID, in folder: URL) -> URL {
        folder.appendingPathComponent(SyncNames.audioRecordName(project: id, remoteID: remoteID)).appendingPathExtension("caf")
    }

    /// Audio the update needs that hasn't arrived: file name → remote ID.
    static func missingAudio(for incoming: IncomingProject, project id: UUID, store: ProjectStore, synced: ProjectSyncState?, arrived folder: URL) -> [String: String] {
        SyncPlanner.incoming(remote: incoming.manifest, synced: synced?.files ?? [:], local: store.syncableFiles(in: id)).downloads
            .filter { !FileManager.default.fileExists(atPath: arrivedURL($0.value, project: id, in: folder).path) }
    }

    /// This device's version holds something iCloud never received. When
    /// that's not known (the sync notes were lost), it counts as yes.
    static func hasUnsentEdits(_ id: UUID, in store: ProjectStore, synced: ProjectSyncState?) -> Bool {
        // A take that still has to be saved into its track.
        guard store.waitingTakes(project: id).isEmpty else { return true }
        guard let synced, let data = store.metadataData(for: id), synced.metadataHash == SyncPlanner.hash(data) else { return true }
        return !SyncPlanner.outgoing(local: store.syncableFiles(in: id), synced: synced.files, uploading: [:]).uploads.isEmpty
    }

    /// Replaces this device's version with the update and returns the new sync
    /// notes. Whatever is replaced or removed, or was never in iCloud, is
    /// copied aside first; if that fails, nothing changes. A project that
    /// isn't on this device yet may be made without audio iCloud doesn't have.
    static func apply(_ incoming: IncomingProject, to id: UUID, store: ProjectStore, synced: ProjectSyncState?, arrived folder: URL, alwaysCopy: Bool = false, copies: URL = SafetyCopies.folder) throws -> ProjectSyncState {
        guard let update = store.decodeProject(incoming.json), update.id == id else { throw Problem.unreadable }
        let fm = FileManager.default
        let dir = store.directory(for: id)
        let isHere = fm.fileExists(atPath: dir.path)
        let known = synced?.files ?? [:]
        let local = store.syncableFiles(in: id)
        let missing = missingAudio(for: incoming, project: id, store: store, synced: synced, arrived: folder)
        guard missing.isEmpty || store.metadataData(for: id) == nil else { throw Problem.audioMissing }

        let plan = SyncPlanner.incoming(remote: incoming.manifest, synced: known, local: local)
        let downloads = plan.downloads.filter { missing[$0.key] == nil }
        // Only audio this device knows is in iCloud is removed, and never a
        // take the project still lists (its file list may have a gap).
        let needed = update.syncedAudioNames
        let removals = plan.removals.filter { local[$0] == known[$0]?.fingerprint && !needed.contains($0) }

        let losesAudio = !removals.isEmpty || downloads.keys.contains { local[$0] != nil }
        if isHere, alwaysCopy || losesAudio || hasUnsentEdits(id, in: store, synced: synced) {
            try SafetyCopies.make(of: id, in: store, folder: copies)
        }

        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for (fileName, remoteID) in downloads {
            try AtomicFile.replace(dir.appendingPathComponent(fileName), with: arrivedURL(remoteID, project: id, in: folder))
            removePeaks(of: fileName, in: dir)
        }
        // Only once project.json has stopped listing them.
        try store.replaceMetadata(incoming.json, for: id)
        for fileName in removals {
            try? fm.removeItem(at: dir.appendingPathComponent(fileName))
            removePeaks(of: fileName, in: dir)
        }

        let now = store.syncableFiles(in: id)
        var files: [String: SyncedFile] = [:]
        for (fileName, remoteID) in incoming.manifest where missing[fileName] == nil {
            if let fingerprint = now[fileName] { files[fileName] = SyncedFile(fingerprint: fingerprint, remoteID: remoteID) }
        }
        return ProjectSyncState(metadataHash: SyncPlanner.hash(incoming.json), files: files)
    }

    /// The project was deleted on another device: moves it aside, to be kept
    /// for a while. Returns false, and changes nothing, when it holds edits
    /// iCloud never received; those aren't taken by the delete.
    static func applyDeletion(of id: UUID, store: ProjectStore, synced: ProjectSyncState?, copies: URL = SafetyCopies.folder) throws -> Bool {
        guard FileManager.default.fileExists(atPath: store.directory(for: id).path) else { return true }
        guard !hasUnsentEdits(id, in: store, synced: synced) else { return false }
        try SafetyCopies.moveAside(id, from: store, folder: copies)
        return true
    }

    /// Audio that was lost on this device and has been downloaded again: puts
    /// it back where the project expects it. nil when there was none.
    static func putBackLostAudio(in id: UUID, store: ProjectStore, synced: ProjectSyncState, arrived folder: URL) -> ProjectSyncState? {
        var state = synced
        let dir = store.directory(for: id)
        for (fileName, remoteID) in lostAudio(in: id, store: store, synced: synced) {
            let target = dir.appendingPathComponent(fileName)
            guard (try? AtomicFile.replace(target, with: arrivedURL(remoteID, project: id, in: folder))) != nil,
                  let fingerprint = store.syncableFiles(in: id)[fileName] else { continue }
            removePeaks(of: fileName, in: dir)
            state.files[fileName] = SyncedFile(fingerprint: fingerprint, remoteID: remoteID)
        }
        return state == synced ? nil : state
    }

    /// Audio the project lists that's in iCloud but gone from this device:
    /// file name → remote ID.
    static func lostAudio(in id: UUID, store: ProjectStore, synced: ProjectSyncState) -> [String: String] {
        let gone = synced.files.filter { !FileManager.default.fileExists(atPath: store.fileURL($0.key, in: id).path) }
        guard !gone.isEmpty, let project = store.metadataData(for: id).flatMap(store.decodeProject) else { return [:] }
        let needed = project.syncedAudioNames
        return gone.filter { needed.contains($0.key) }.mapValues(\.remoteID)
    }

    /// The waveform cache is rebuilt from the new audio.
    private static func removePeaks(of fileName: String, in dir: URL) {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(fileName.replacingOccurrences(of: ".caf", with: ".peaks")))
    }
}

/// A copy sync made before it replaced or removed something, kept for 30 days.
struct SafetyCopy: Identifiable, Equatable {
    /// Path of the copy below the SyncBackups folder.
    let id: String
    let projectID: UUID
    let projectName: String
    let date: Date
}

/// The copies themselves, each a complete project folder:
/// Application Support/SyncBackups/<date>/<project>/.
enum SafetyCopies {
    static let keptFor: TimeInterval = 30 * 86_400

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SyncBackups", isDirectory: true)
    }

    enum RestoreError: LocalizedError {
        case unreadable
        case failed

        var errorDescription: String? {
            switch self {
            case .unreadable: "This copy can't be read any more."
            case .failed: "This copy couldn't be recovered. Free up some space on this iPhone, then try again."
            }
        }
    }

    /// Copies project.json and all of the project's audio. (On the iPhone's
    /// file system a copy takes no space until the original changes.)
    static func make(of id: UUID, in store: ProjectStore, folder: URL = SafetyCopies.folder, now: Date = Date()) throws {
        let fm = FileManager.default
        let target = try newPlace(for: id, in: folder, now: now)
        do {
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            if fm.fileExists(atPath: store.metadataURL(for: id).path) {
                try fm.copyItem(at: store.metadataURL(for: id), to: target.appendingPathComponent("project.json"))
            }
            for name in store.syncableFiles(in: id).keys {
                try fm.copyItem(at: store.fileURL(name, in: id), to: target.appendingPathComponent(name))
            }
        } catch {
            remove(target)
            throw error
        }
    }

    /// Moves a whole project out of the store. Needs almost no space, and the
    /// project is only gone from the store once it's here.
    static func moveAside(_ id: UUID, from store: ProjectStore, folder: URL = SafetyCopies.folder, now: Date = Date()) throws {
        let target = try newPlace(for: id, in: folder, now: now)
        do {
            try FileManager.default.moveItem(at: store.directory(for: id), to: target)
        } catch {
            remove(target)
            throw error
        }
    }

    /// The copies that hold something to recover, newest first.
    static func list(in folder: URL = SafetyCopies.folder) -> [SafetyCopy] {
        var found: [SafetyCopy] = []
        for stamp in stamps(in: folder) {
            guard let store = try? ProjectStore(rootURL: folder.appendingPathComponent(stamp, isDirectory: true)) else { continue }
            for id in store.allProjectIDs() {
                guard let project = try? store.load(id: id) else { continue }
                let audio = project.syncedAudioNames
                let here = store.syncableFiles(in: id)
                guard audio.isEmpty || audio.contains(where: { here[$0] != nil }) else { continue }
                found.append(SafetyCopy(id: "\(stamp)/\(id.uuidString)", projectID: id, projectName: project.name, date: date(of: stamp, in: folder)))
            }
        }
        return found.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// Brings a copy back as a new project next to whatever is there now, and
    /// lets the copy go once everything in it has been recovered.
    static func restore(_ copy: SafetyCopy, to store: ProjectStore, folder: URL = SafetyCopies.folder, now: Date = Date()) throws -> Project {
        let fm = FileManager.default
        let source = folder.appendingPathComponent(copy.id, isDirectory: true)
        guard let copies = try? ProjectStore(rootURL: source.deletingLastPathComponent()),
              var project = try? copies.load(id: copy.projectID) else { throw RestoreError.unreadable }
        let audio = copies.syncableFiles(in: copy.projectID)
        project.id = UUID()
        project.name += " (Recovered)"
        project.createdAt = now
        project.deletedAt = nil
        project.markEdited(now: now)
        // Copies from earlier versions didn't always hold every file.
        let isComplete = project.syncedAudioNames.allSatisfy { audio[$0] != nil }
        func existing(_ name: String?) -> String? { name.flatMap { audio[$0] == nil ? nil : $0 } }
        for i in project.tracks.indices {
            project.tracks[i].audioFileName = existing(project.tracks[i].audioFileName)
            project.tracks[i].cleanedFileName = existing(project.tracks[i].cleanedFileName)
        }
        for i in project.deletedTracks.indices {
            project.deletedTracks[i].track.audioFileName = existing(project.deletedTracks[i].track.audioFileName)
            project.deletedTracks[i].track.cleanedFileName = existing(project.deletedTracks[i].track.cleanedFileName)
        }
        let target = store.directory(for: project.id)
        do {
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            for name in audio.keys {
                try fm.copyItem(at: copies.fileURL(name, in: copy.projectID), to: target.appendingPathComponent(name))
            }
            store.refreshDurations(&project)
            try store.save(project)
        } catch {
            try? fm.removeItem(at: target)
            throw RestoreError.failed
        }
        if isComplete { remove(source) }
        return project
    }

    static func delete(_ copy: SafetyCopy, in folder: URL = SafetyCopies.folder) {
        remove(folder.appendingPathComponent(copy.id, isDirectory: true))
    }

    /// Removes copies older than 30 days.
    static func purge(in folder: URL = SafetyCopies.folder, now: Date = Date()) {
        for stamp in stamps(in: folder) where now.timeIntervalSince(date(of: stamp, in: folder)) > keptFor {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(stamp, isDirectory: true))
        }
    }

    // MARK: Folders

    /// "2026-12-25T10-15-30Z", with "-2" and so on when that's taken.
    private static func newPlace(for id: UUID, in folder: URL, now: Date) throws -> URL {
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        var name = stamp
        var n = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).appendingPathComponent(id.uuidString).path) {
            name = "\(stamp)-\(n)"
            n += 1
        }
        let place = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        return place.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    private static func stamps(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.filter { !$0.hasPrefix(".") } ?? []
    }

    /// When a copy was made, read back from its folder's name (or the
    /// folder's own date, should the name ever be something else).
    private static func date(of stamp: String, in folder: URL) -> Date {
        let parts = stamp.prefix(20).split(separator: "T", maxSplits: 1).map(String.init)
        if parts.count == 2,
           let date = ISO8601DateFormatter().date(from: parts[0] + "T" + parts[1].replacingOccurrences(of: "-", with: ":")) {
            return date
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(stamp).path)
        return attributes?[.creationDate] as? Date ?? attributes?[.modificationDate] as? Date ?? Date()
    }

    /// Removes one copy, and its date folder once that's empty.
    private static func remove(_ copy: URL) {
        let fm = FileManager.default
        try? fm.removeItem(at: copy)
        let day = copy.deletingLastPathComponent()
        if (try? fm.contentsOfDirectory(atPath: day.path))?.isEmpty == true { try? fm.removeItem(at: day) }
    }
}
