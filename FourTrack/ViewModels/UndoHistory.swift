import Foundation
import FourTrackCore

/// Undo / redo for a project, with a long history (1,000 steps).
///
/// Each step stores the whole project as it was before a change (projects are
/// small value types). Steps that rewrite audio (recording, drum renders, kit
/// and pad changes, deleting tracks) also keep the affected audio files as they
/// were, as clones in the project's `.undo` folder. On iOS (APFS) a clone
/// shares storage with the original until the original is rewritten, so only
/// audio that actually changed takes space. Slider moves within a second of
/// each other on the same control merge into one step.
final class UndoHistory {
    struct FileSnapshot {
        let folder: URL
        /// Every file name the snapshot covers, and which of them existed.
        let names: Set<String>
        let present: Set<String>
    }

    struct Step {
        var project: Project
        var label: String
        var files: FileSnapshot?
        /// Where the take this step is about began, in seconds.
        var takeStart: Double?
        /// Audio nothing uses any more once `project` has been saved. Until
        /// then the project on disk may still list it.
        var leftovers: Set<String> = []
    }

    static let limit = 1_000
    /// Steps that keep audio (takes, drum renders, deleted tracks) each hold a
    /// copy of what they replaced. Only this many are kept, so a long session
    /// can't fill the iPhone's storage.
    static let audioStepLimit = 20
    static let mergeWindow: TimeInterval = 1.0

    private let store: ProjectStore
    private let projectID: UUID
    private let fm = FileManager.default
    private(set) var undoSteps: [Step] = []
    private(set) var redoSteps: [Step] = []
    /// Redo steps the last checkpoint made obsolete, in case it's taken back.
    private var replacedRedo: [Step] = []
    private var lastKey: String?
    private var lastTime = Date.distantPast

    init(store: ProjectStore, projectID: UUID) {
        self.store = store
        self.projectID = projectID
        // Leftovers from a session that ended without closing.
        try? fm.removeItem(at: folder)
    }

    var folder: URL { store.directory(for: projectID).appendingPathComponent(".undo", isDirectory: true) }

    var canUndo: Bool { !undoSteps.isEmpty }
    var canRedo: Bool { !redoSteps.isEmpty }
    var undoLabel: String? { undoSteps.last?.label }
    var redoLabel: String? { redoSteps.last?.label }

    /// Records the state before a change. `key` merges rapid repeats of the same
    /// edit (a slider drag) into one step; `audio` also keeps the audio files.
    func checkpoint(_ project: Project, label: String, key: String? = nil, audio: Bool = false, takeStart: Double? = nil) {
        let now = Date()
        if !audio, let key, key == lastKey, now.timeIntervalSince(lastTime) < Self.mergeWindow {
            lastTime = now
            return
        }
        lastKey = audio ? nil : key
        lastTime = now
        discard(&replacedRedo)
        replacedRedo = redoSteps
        redoSteps = []
        let files = audio ? snapshotFiles(of: project) : nil
        guard !audio || files != nil else {
            // The audio couldn't be kept, so there's no way back past this
            // change. History has to stay continuous: it starts over after it.
            discard(&undoSteps)
            discard(&replacedRedo)
            return
        }
        undoSteps.append(Step(project: project, label: label, files: files, takeStart: takeStart))
        if undoSteps.count > Self.limit {
            let dropped = undoSteps.removeFirst()
            remove(dropped.files)
        }
        trimAudioSteps()
    }

    /// Drops the oldest steps once more than `audioStepLimit` of them hold
    /// audio. History has to stay continuous, so everything up to and
    /// including the oldest surplus audio step goes.
    private func trimAudioSteps() {
        let audioSteps = undoSteps.indices.filter { undoSteps[$0].files != nil }
        guard audioSteps.count > Self.audioStepLimit else { return }
        let cut = audioSteps[audioSteps.count - Self.audioStepLimit - 1]
        for step in undoSteps[...cut] { remove(step.files) }
        undoSteps.removeSubrange(...cut)
    }

    /// Takes back the last checkpoint when the change it was for didn't
    /// happen (a take that couldn't be saved). What could be redone before
    /// still can be.
    func discardLastCheckpoint() {
        guard let step = undoSteps.popLast() else { return }
        remove(step.files)
        redoSteps = replacedRedo
        replacedRedo = []
        lastKey = nil
    }

    /// Takes back the last step. `current` becomes a redo step. Returns the
    /// project to restore, or nil (and changes nothing) if there's no step or
    /// the audio there is now couldn't be kept for redo.
    func undo(current: Project) -> Step? {
        guard let step = undoSteps.last, let back = reversed(step, current: current) else { return nil }
        undoSteps.removeLast()
        redoSteps.append(back)
        return goBack(to: step, from: current)
    }

    func redo(current: Project) -> Step? {
        guard let step = redoSteps.last, let back = reversed(step, current: current) else { return nil }
        redoSteps.removeLast()
        undoSteps.append(back)
        return goBack(to: step, from: current)
    }

    /// The step that returns to `current`, or nil if its audio can't be kept.
    private func reversed(_ step: Step, current: Project) -> Step? {
        guard let files = step.files else { return Step(project: current, label: step.label, files: nil) }
        return snapshotFiles(of: current, also: files.names).map { Step(project: current, label: step.label, files: $0, takeStart: step.takeStart) }
    }

    private func goBack(to step: Step, from current: Project) -> Step {
        lastKey = nil
        discard(&replacedRedo)
        var step = step
        guard let files = step.files else {
            step.project = Self.keepingAudio(of: current, in: step.project)
            return step
        }
        // Files the project no longer refers to (the audio of a track that was
        // deleted and is now back in its lane) would never be removed. Audio
        // waits until the project has been saved; a waveform cache, or audio
        // the step's project was missing, would be taken for the right one.
        let unused = fileNames(of: current).union(files.names).subtracting(files.present)
        step.leftovers = unused.filter { $0.hasSuffix(".caf") }.subtracting(step.project.syncedAudioNames)
        restore(files)
        for name in unused.subtracting(step.leftovers) {
            try? fm.removeItem(at: store.fileURL(name, in: projectID))
        }
        return step
    }

    /// A step without audio files didn't change any audio. What has happened to
    /// it since (a take was still being saved, a Clean Up finished) stays.
    private static func keepingAudio(of current: Project, in old: Project) -> Project {
        var restored = old
        for i in restored.tracks.indices {
            let now = current.tracks[i]
            restored.tracks[i].audioFileName = now.audioFileName
            restored.tracks[i].cleanedFileName = now.cleanedFileName
            restored.tracks[i].durationSeconds = now.durationSeconds
            restored.tracks[i].lastRecordedRoute = now.lastRecordedRoute
            restored.tracks[i].drumRenderVersion = now.drumRenderVersion
        }
        restored.durationSeconds = current.durationSeconds
        // Never hides a lane that has audio.
        restored.normalizeTracks()
        return restored
    }

    /// Deletes the history and its audio copies (when the project closes).
    func clear() {
        undoSteps.removeAll()
        redoSteps.removeAll()
        replacedRedo.removeAll()
        try? fm.removeItem(at: folder)
    }

    // MARK: Files

    /// Every audio-related file a project state depends on: the four tracks'
    /// takes, Cleanup renders and waveform caches (present or not), plus the
    /// audio of tracks in the project's Deleted Tracks.
    private func fileNames(of project: Project) -> Set<String> {
        var names = Set<String>()
        for i in 0..<Project.trackCount {
            names.insert(ProjectStore.audioFileName(track: i))
            names.insert(ProjectStore.cleanedFileName(track: i))
            names.insert(ProjectStore.peaksFileName(track: i))
        }
        for t in project.tracks {
            if let n = t.audioFileName { names.insert(n) }
            if let n = t.cleanedFileName { names.insert(n) }
        }
        for d in project.deletedTracks {
            if let n = d.track.audioFileName { names.insert(n) }
            if let n = d.track.cleanedFileName { names.insert(n) }
        }
        return names
    }

    /// nil if anything couldn't be copied: a snapshot with a hole in it would
    /// look like there was no audio, and going back to it would delete some.
    private func snapshotFiles(of project: Project, also extra: Set<String> = []) -> FileSnapshot? {
        let dir = store.directory(for: projectID)
        let snap = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: snap, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let names = fileNames(of: project).union(extra)
        var present = Set<String>()
        for name in names {
            let src = dir.appendingPathComponent(name)
            guard fm.fileExists(atPath: src.path) else { continue }
            // copyItem clones on APFS: instant, and no extra space until the original changes.
            do {
                try fm.copyItem(at: src, to: snap.appendingPathComponent(name))
            } catch {
                // Gone since a moment ago (a waveform cache, say): not there.
                guard fm.fileExists(atPath: src.path) else { continue }
                try? fm.removeItem(at: snap)
                return nil
            }
            present.insert(name)
        }
        return FileSnapshot(folder: snap, names: names, present: present)
    }

    /// Puts the files in the snapshot back into the project folder, which uses
    /// it up. Each file moves over the current one in a single step, so there's
    /// always a whole one in place.
    private func restore(_ snapshot: FileSnapshot) {
        let dir = store.directory(for: projectID)
        for name in snapshot.present {
            try? AtomicFile.replace(dir.appendingPathComponent(name), with: snapshot.folder.appendingPathComponent(name))
        }
        remove(snapshot)
    }

    private func remove(_ snapshot: FileSnapshot?) {
        guard let snapshot else { return }
        try? fm.removeItem(at: snapshot.folder)
    }

    private func discard(_ steps: inout [Step]) {
        steps.forEach { remove($0.files) }
        steps.removeAll()
    }
}
