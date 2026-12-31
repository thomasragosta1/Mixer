import AVFoundation
import Foundation
import Observation
import FourTrackCore
import UIKit

/// Drives one open project. The UI talks only to this; it talks to
/// `MixerEngine` and the `ProjectStore`.
@Observable
@MainActor
final class ProjectViewModel {
    // MARK: Published state

    private(set) var project: Project
    /// Cached waveform peaks per track (one per 10 ms).
    private(set) var peaks: [[Float]] = Array(repeating: [], count: Project.trackCount)
    /// Peaks of the take in progress, starting at `recordingStartSeconds`.
    private(set) var livePeaks: [Float] = []
    private(set) var recordingStartSeconds: Double = 0
    private(set) var playhead: Double = 0
    /// Smoothly animatable playhead for the waveforms.
    private(set) var clock = PlayheadClock(seconds: 0, date: Date(), running: false)
    private(set) var isPlaying = false {
        didSet { if isPlaying != oldValue { updateNowPlaying() } }
    }
    private(set) var isRecording = false {
        didSet { if isRecording != oldValue { updateNowPlaying() } }
    }
    /// True during a count-in, before the take starts.
    private(set) var isCountingIn = false
    /// Undo / redo availability and what the next step is, for the toolbar.
    private(set) var canUndo = false
    private(set) var canRedo = false
    private(set) var undoLabel: String?
    private(set) var redoLabel: String?
    /// The metronome is playing on its own (its play button).
    private(set) var isPreviewingClick = false
    /// Beat-light clock for the click preview.
    private(set) var previewClock = PlayheadClock(seconds: 0, date: Date(), running: false)
    /// A finished take or drum track is being written, or an earlier screen of
    /// this project is still doing that.
    private(set) var isSaving = false {
        didSet {
            if oldValue && !isSaving {
                resumeClickIfWanted()
                scheduleIdle()
            }
        }
    }
    /// How far taking the playback out of a take is, when that takes a moment.
    private(set) var removingPlayback: Double?
    var armedTrack = 0
    var mixMode = false {
        didSet {
            guard mixMode != oldValue else { return }
            if mixMode {
                // Open Mixing on the armed track.
                mixPage = armedTrack
                mixOpenedOn = armedTrack
            } else if mixPage != mixOpenedOn, project.tracks.indices.contains(mixPage),
                      !project.tracks[armedTrack].isUnused || project.tracks[mixPage].isUnused {
                // Moved on to another track there: that's the one Record is
                // expected to use now. Except from an empty track, armed for
                // the next part, to one that has a take: looking at a take
                // mustn't be enough to have it recorded over.
                arm(mixPage)
            }
        }
    }
    /// Track index shown in Mixing (or MixView.masterPage).
    var mixPage = 0
    @ObservationIgnored private var mixOpenedOn = 0
    /// The track Mixing is about. Once the one in `mixPage` is gone (deleted,
    /// or its lane went with an undo), that's the armed one.
    var mixTrack: Int { visibleLanes.contains(mixPage) ? mixPage : armedTrack }

    /// The metronome's sheet is open. Kept here because the row that opens it
    /// is made anew when the phone is turned.
    var showingMetronome = false

    /// Cleanup progress per track (nil = not running).
    private(set) var cleanupProgress: [Int: Double] = [:]

    var showPermissionDenied = false
    var errorMessage: String? {
        didSet {
            // iOS shows one alert at a time, so the question about another
            // device's version waits until this message has gone.
            guard errorMessage == nil, oldValue != nil, updateIsWaiting else { return }
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                self?.checkWaitingUpdate()
            }
        }
    }

    private(set) var meterLevels: [MeterStore.Level] = Array(repeating: .init(), count: Project.trackCount + 1)

    // Export
    private(set) var exportProgress: Double?
    var exportedURLs: [URL] = []

    /// Shown on the export screen while the export waits for something
    /// ("Finishing Clean Up…").
    private(set) var exportStatus: String?
    /// Why the last export failed; the export screen shows it.
    var exportError: String?

    // MARK: What the screen says

    /// One line above the red button that always says what it will do:
    /// "Records on Track 2", "Replaces Guitar from 0:00", "Adds to Guitar from 0:19".
    var recordCaption: String {
        guard project.tracks.indices.contains(armedTrack) else { return "" }
        let track = project.tracks[armedTrack]
        if isCountingIn { return "Counting in…" }
        if isRecording { return "Recording on \(track.name)" }
        if isStartingRecording { return "Starting…" }
        if let removingPlayback { return "Taking out the playback… \(Int(removingPlayback * 100))%" }
        if isSaving { return "Saving…" }
        if track.isDrums ? track.drumHits.isEmpty : track.isEmpty { return "Records on \(track.name)" }
        return "\(wouldReplacePart ? "Replaces" : "Adds to") \(track.name) from \(TimeFormat.duration(playhead))"
    }

    /// Recording from the playhead would record over audio, or drum hits, on
    /// the armed track. The last few hundredths of a take don't count: that's
    /// adding to its end.
    private var wouldReplacePart: Bool {
        let track = project.tracks[armedTrack]
        // By when they're heard, like recording over them.
        if track.isDrums { return track.drumHits.contains { track.quantize.heardTime(of: $0) >= playhead - 0.0005 } }
        return !track.isEmpty && track.durationSeconds > playhead + 0.05
    }

    /// Asked once ever, before Record first replaces a finished part.
    struct RecordOverQuestion: Identifiable, Equatable {
        let id = UUID()
        let trackIndex: Int
        let trackName: String
        /// False when all four tracks are in use, so "New Track" isn't offered.
        let canAddTrack: Bool
    }
    var recordOverQuestion: RecordOverQuestion?
    /// The track the question is about. Kept apart, because the question may
    /// already be gone when its button's action runs.
    @ObservationIgnored private var recordOverTrack: Int?
    /// Tracks an earlier take was just saved into because Record was pressed.
    /// The person hasn't seen it there before, so Record asks about these
    /// again, even after the one time.
    @ObservationIgnored private var justSavedInto: Set<Int> = []

    /// "Record Over"
    func recordOver() {
        recordOverQuestion = nil
        if let index = recordOverTrack { arm(index) }
        Task { await startRecording() }
    }

    /// "New Track": records on a track of the same kind that's still empty, or
    /// adds one. A new drum track gets the same kit and pad sounds.
    func recordOnNewTrack() {
        recordOverQuestion = nil
        guard canEditTracks else { return }
        let old = project.tracks[recordOverTrack ?? armedTrack]
        if let empty = emptyLane(drums: old.isDrums) {
            arm(empty)
        } else if project.visibleTrackCount < Project.trackCount {
            addTrack(kind: old.kind)
            if old.isDrums, project.tracks[armedTrack].isDrums {
                project.tracks[armedTrack].drumKit = old.drumKit
                project.tracks[armedTrack].padSettings = old.padSettings
                routePadsIfNeeded()
            }
        } else {
            errorMessage = "All four tracks are in use. Delete a track you don't need, then record again."
            return
        }
        Task { await startRecording() }
    }

    private func emptyLane(drums: Bool) -> Int? {
        project.visibleLanes.first { project.tracks[$0].isUnused && project.tracks[$0].isDrums == drums }
    }

    /// The title for `errorMessage`.
    var errorTitle: String {
        if canTryRecordingAgain { return "Can't Record Right Now" }
        return errorMessage == CloudSync.WaitingUpdateError.downloading.errorDescription ? "Still Downloading" : "Something Went Wrong"
    }
    /// `errorMessage` says recording couldn't start, for a reason that may be
    /// gone in a moment: "Try Again" fits next to "OK".
    var canTryRecordingAgain: Bool { errorMessage == Self.microphoneProblem || errorMessage == Self.drumTakeProblem }
    func tryRecordingAgain() {
        errorMessage = nil
        Task { await startRecording() }
    }

    private static let microphoneProblem = "The microphone couldn't start. Another app or a call may be using it. End it, or unplug and reconnect your headset, then try again."
    private static let drumTakeProblem = "Recording couldn't start. Another app or a call may be using the sound. End it, then try again."
    private static let playbackProblem = "Playback couldn't start. Another app or a call may be using the sound. End it, then press play again."

    /// The lane that draws `livePeaks` instead of its saved waveform: the one
    /// being recorded, and then until that take has been saved.
    private(set) var liveTrack: Int?

    /// Tracks can be deleted, recovered or change type: nothing is recording,
    /// starting to record or being saved.
    var canEditTracks: Bool { !isRecording && !isSaving && !isStartingRecording }

    /// With nothing recorded there's nowhere to go, except back to the start.
    var canMovePlayhead: Bool { hasAnyAudio || playhead > 0 }

    /// A short line that fades by itself: "Undid Recording", "Guitar muted".
    struct BriefNote: Identifiable, Equatable {
        let id = UUID()
        let text: String
    }
    private(set) var note: BriefNote?
    @ObservationIgnored private var noteTask: Task<Void, Never>?
    func showNote(_ text: String) {
        note = BriefNote(text: text)
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.note = nil
        }
    }

    /// Bluetooth is connected and the next take will play along with another
    /// part, which it would lag behind. For a one-time tip before recording.
    var bluetoothOverdubAhead: Bool {
        isOnBluetooth && !isRecording && !isDrumArmed && otherPartIsAudible
    }
    /// Kept here rather than asked for, so the screen notices when it changes.
    private var isOnBluetooth = false

    /// Another device's newer version of this project is waiting, but this one
    /// has edits. The screen asks which to keep.
    var newerVersionWaiting = false
    func useNewerVersion() {
        newerVersionWaiting = false
        guard canEditTracks else {
            // Asked again once the take is saved.
            updateIsWaiting = true
            return
        }
        pause()
        // Sync keeps a copy of this version, which has to be the latest one. It
        // then tells this screen to show the other one (`remoteUpdateApplied`).
        guard saveNow() else {
            // Asked again once the message about it has gone.
            updateIsWaiting = true
            return
        }
        // A Clean Up that's still running belongs to the version just saved.
        // Finishing it is no reason to keep that one.
        catchingUp.formUnion(cleanupJobs.keys)
        do { try CloudSync.shared.applyWaitingUpdate(project.id) } catch { errorMessage = error.localizedDescription }
    }

    /// A take or drum render of this project is still being written, possibly
    /// by a screen that has already closed.
    static func isSavingInBackground(_ id: UUID) -> Bool { runningSaves[id] != nil }

    /// Changes made to a project while a take of it was still being saved, in
    /// order. That save writes the project as its own screen knew it; these go
    /// on top once it's done.
    private static var heldChanges: [UUID: [(inout Project) -> Void]] = [:]

    /// For a project that `isSavingInBackground`.
    static func hold(_ id: UUID, _ change: @escaping (inout Project) -> Void) {
        heldChanges[id, default: []].append(change)
    }

    /// The project as it will be once the save that's running is done.
    static func withHeldChanges(_ project: Project) -> Project {
        var project = project
        heldChanges[project.id]?.forEach { $0(&project) }
        return project
    }

    /// Writes them for a project that isn't open. Returns what went wrong.
    private static func writeHeldChanges(_ id: UUID, in store: ProjectStore) -> String? {
        guard heldChanges[id] != nil else { return nil }
        defer { heldChanges[id] = nil }
        guard let onDisk = try? store.load(id: id) else { return nil }
        var changed = withHeldChanges(onDisk)
        guard changed != onDisk else { return nil }
        changed.markEdited()
        do {
            try store.save(changed)
            return nil
        } catch {
            return "Your last changes to \(onDisk.name) couldn't be saved. Check that this iPhone has free storage."
        }
    }

    // MARK: Dependencies

    let store: ProjectStore
    let settings: AppSettings
    private let engine: MixerEngine
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var cleanupJobs: [Int: ProgressBox] = [:]
    /// Tracks whose running Clean Up nobody just asked for: it makes a copy
    /// the project should already have. Not an edit: see `didCleanup`.
    @ObservationIgnored private var catchingUp: Set<Int> = []
    @ObservationIgnored private var take: TakeInProgress?
    @ObservationIgnored private var tailTask: Task<Void, Never>?
    /// When the take began (system uptime), so a double tap on the record
    /// button doesn't end it.
    @ObservationIgnored private var takeBegan: TimeInterval = 0
    private static let doubleTapSeconds: TimeInterval = 0.4
    /// How many of `livePeaks` are final; the last one may still be filling up.
    @ObservationIgnored private var finishedLivePeaks = 0
    @ObservationIgnored private var lastSpaceCheck: TimeInterval = 0
    /// Free storage in bytes, instead of asking the system. For the in-app tests only.
    @ObservationIgnored var freeBytesForTesting: Int64?
    /// Takes that are in their track, but in no saved project yet: their
    /// recovery copies go once it is saved.
    @ObservationIgnored private var takesToClear: [WaitingTake] = []
    /// The same for drum takes that are in their track.
    @ObservationIgnored private var drumTakesToClear: [UUID] = []
    /// Audio an undo or redo took out of the project: it goes once that has
    /// been saved.
    @ObservationIgnored private var leftovers: Set<String> = []
    /// A Clean Up finished while a take was starting or running. Its audio is
    /// loaded once that's over: see `didCleanup`.
    @ObservationIgnored private var reloadIsWaiting = false
    /// Takes and drum renders this screen is writing. Several can overlap, so
    /// the first one done must not end the others.
    @ObservationIgnored private var saveJobs = 0
    /// Progress that arrives late belongs to an earlier one of these.
    @ObservationIgnored private var removalRun = 0
    @ObservationIgnored private var isWaitingForEarlierSave = false
    /// The project as it was when that wait began.
    @ObservationIgnored private var shownWhileWaiting: Project
    /// Another device's newer version has to wait: see `remoteUpdateWaiting`.
    @ObservationIgnored private var updateIsWaiting = false
    @ObservationIgnored private var scrubWasPlaying = false
    /// Set when a take finishes: the next Play starts from the beginning of
    /// the song (moving the playhead yourself cancels it).
    @ObservationIgnored private var playFromStartNext = false
    @ObservationIgnored private var isClosed = false
    @ObservationIgnored private var isActive = false
    /// Guards against a double tap while permission or the engine is starting.
    private(set) var isStartingRecording = false
    // Drum takes
    @ObservationIgnored private var isDrumTake = false
    @ObservationIgnored private var drumTakeStart: Double = 0
    @ObservationIgnored private var drumTakeHits: [DrumHit] = []
    /// The copy on disk of the drum take being played (see `keepDrumTakeSafe`).
    @ObservationIgnored private var drumTakeCopy: DrumTakeInProgress?
    @ObservationIgnored private var lastDrumTakeCopy: TimeInterval = 0
    @ObservationIgnored private var padPeaksCache: [DrumKit: [[Float]]] = [:]
    @ObservationIgnored private var padRenderTask: Task<Void, Never>?
    @ObservationIgnored private lazy var history = UndoHistory(store: store, projectID: project.id)
    @ObservationIgnored private var tempoRestartTask: Task<Void, Never>?
    @ObservationIgnored private var drumRenderGeneration = [Int](repeating: 0, count: Project.trackCount)
    /// The last drum render of each track: the next one waits for it.
    @ObservationIgnored private var drumRenders: [Int: Task<Void, Never>] = [:]
    /// How many of `saveJobs` are drum renders.
    @ObservationIgnored private var runningDrumRenders = 0
    /// Bumped on every splice so a Cleanup render of an older take is discarded.
    @ObservationIgnored private var takeGeneration = [Int](repeating: 0, count: Project.trackCount)

    /// Projects opened since the app process started.
    private static var openedThisLaunch: Set<UUID> = []
    /// How many takes and drum renders of each project are being written right
    /// now (possibly by a screen that has already closed), so a screen opened
    /// meanwhile waits for them.
    private static var runningSaves: [UUID: Int] = [:]
    /// Scratch recordings being recorded or saved right now: not to be
    /// recovered as well.
    private static var takesInUse: Set<URL> = []
    /// How many open screens each project has.
    private static var openCount: [UUID: Int] = [:]
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    /// Seconds of nothing playing before the audio hardware is rested.
    private static let idleSeconds: Double = 30

    init(project: Project, store: ProjectStore, settings: AppSettings = .shared) {
        var project = project
        project.migrateSimpleMode()
        // The click always starts off when a project opens (tempo and the rest
        // of its settings are kept); turning it on starts it keeping time.
        project.metronome.mode = .off
        store.refreshDurations(&project)
        self.project = project
        self.lastSaved = project
        self.openedAs = project
        self.shownWhileWaiting = project
        self.store = store
        self.settings = settings
        self.engine = MixerEngine()
        // First open since the app launched (it was killed or the phone
        // restarted): start at 0:00. Reopening during the same run of the app
        // returns to where you left off.
        let firstOpenThisLaunch = Self.openedThisLaunch.insert(project.id).inserted
        playhead = firstOpenThisLaunch ? 0 : min(project.playheadSeconds, project.durationSeconds)
        // Arm the first empty lane, or the last one if all have takes.
        armedTrack = project.visibleLanes.first(where: { project.tracks[$0].isUnused }) ?? project.visibleLanes.last ?? 0
        engine.load(project: project, store: store)
        applyAll()
        loadPeaks()
        engine.seek(to: playhead)
        clock = PlayheadClock(seconds: playhead, date: Date(), running: false)
        routePadsIfNeeded()
        engine.onWillReconfigure = { [weak self] in self?.handleEngineWillReconfigure() }
        engine.onConfigurationChange = { [weak self] in self?.applyAll() }
        engine.onRebuilt = { [weak self] in self?.restoreEngine() }
    }

    /// The engine replaced itself with a fresh one: give it the project back.
    private func restoreEngine() {
        engine.load(project: project, store: store)
        applyAll()
        engine.setMetersEnabled(settings.developerMode)
        routePadsIfNeeded()
        engine.seek(to: playhead)
    }

    /// Called when the project screen appears: takes over session events and
    /// recovers any take interrupted by a crash.
    func activate() {
        guard !isActive else { return }
        isActive = true
        Self.openCount[project.id, default: 0] += 1
        CloudSync.shared.projectOpened(project.id, delegate: self)
        AudioSessionManager.shared.owner = ObjectIdentifier(self)
        AudioSessionManager.shared.onEvent = { [weak self] event in self?.handleSessionEvent(event) }
        isOnBluetooth = currentRoute == .bluetooth
        store.cleanTemporaryFiles(project: project.id)
        developerModeChanged()
        startNowPlaying()
        if Self.isSavingInBackground(project.id) {
            waitForEarlierSave()
        } else {
            // Sync or an earlier screen may have written it since it was listed.
            if let onDisk = try? store.load(id: project.id), onDisk.updatedAt.timeIntervalSince(project.updatedAt) > 0.0005 {
                show(onDisk)
                openedAs = project
            }
            finishOpening()
        }
    }

    /// The project on screen is the one on disk: finishes what was left undone.
    private func finishOpening() {
        let waiting = waitingTakes()
        if !waiting.isEmpty {
            beginSave()
            Task {
                let result = await self.recover(waiting)
                self.endSave()
                guard !self.isClosed else { return }
                switch result.problem {
                case nil:
                    if result.saved > 0 { self.showNote("Recovered your last take") }
                case .noSpace:
                    self.errorMessage = "A take from last time still has to be saved, and there isn't enough free storage. Free up some space on this iPhone, then open this project again."
                case .allTracksInUse:
                    self.errorMessage = "A take from last time is waiting, but all four tracks are in use. Delete a track, then open this project again to get it back."
                case .failed:
                    self.errorMessage = "A take from last time couldn't be saved. It's kept, and saving it is tried again when you press record or open this project."
                }
            }
        }
        recoverDrumTakes()
        renderMissingAudio()
    }

    /// Audio this project should have but doesn't: drum tracks whose last
    /// render didn't finish (or came from an older renderer), and Clean Up
    /// that's on without its copy because the app was closed while it was being
    /// made, or an undo went back to before it was.
    private func renderMissingAudio() {
        for i in project.tracks.indices where project.tracks[i].needsDrumRerender {
            // Version 0: the hits changed, and the audio never followed.
            renderDrums(i, isEdit: project.tracks[i].drumRenderVersion == 0)
        }
        for i in project.tracks.indices where needsCleanUp(i) && audioFingerprint(i) != nil { runCleanup(i, isEdit: false) }
    }

    /// This project was closed moments ago while a take was still being
    /// saved. Wait for that save, then show what it wrote.
    private func waitForEarlierSave() {
        let id = project.id
        project = Self.withHeldChanges(project)
        applyAll()
        shownWhileWaiting = project
        isWaitingForEarlierSave = true
        isSaving = true
        Task {
            while Self.isSavingInBackground(id) {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard !self.isClosed else { return }
            self.holdChangesWhileWaiting()
            if let fresh = try? self.store.load(id: id) { self.show(fresh) }
            self.isWaitingForEarlierSave = false
            self.applyHeldChanges()
            // If that save failed, its scratch recording is still waiting.
            self.finishOpening()
            self.isSaving = self.saveJobs > 0
        }
    }

    /// What was changed on this screen (names, mute, sliders, the metronome)
    /// belongs in the version that save writes.
    private func holdChangesWhileWaiting() {
        let before = shownWhileWaiting, after = project
        guard after != before else { return }
        Self.hold(project.id) { $0.carryOver(from: before, to: after) }
    }

    /// The save is done and its version is on screen.
    private func applyHeldChanges() {
        guard Self.heldChanges[project.id] != nil else { return }
        let changed = Self.withHeldChanges(project)
        Self.heldChanges[project.id] = nil
        guard changed != project else { return }
        project = changed
        applyAll()
        scheduleSave()
    }

    /// Replaces what's on screen with a version that was written to disk by
    /// something else.
    private func show(_ onDisk: Project) {
        pause()
        stopClickPreview()
        clickWanted = false
        saveTask?.cancel()
        var fresh = onDisk
        fresh.migrateSimpleMode()
        fresh.metronome.mode = .off
        store.refreshDurations(&fresh)
        for i in project.tracks.indices {
            takeGeneration[i] += 1
            drumRenderGeneration[i] += 1
            cleanupJobs[i]?.cancel()
        }
        // The steps so far are about audio that has been replaced.
        history.clear()
        refreshUndoState()
        project = fresh
        lastSaved = fresh
        engine.load(project: fresh, store: store)
        applyAll()
        loadPeaks()
        if !project.visibleLanes.contains(armedTrack) {
            armedTrack = project.visibleLanes.first(where: { project.tracks[$0].isUnused }) ?? project.visibleLanes.last ?? 0
        }
        if isSimple {
            mixMode = false
            showingMetronome = false
        }
        routePadsIfNeeded()
        playhead = min(playhead, project.durationSeconds)
        engine.seek(to: playhead)
        syncClock()
        updateNowPlaying()
    }

    // MARK: Saving

    private func beginSave() {
        saveJobs += 1
        isSaving = true
        Self.runningSaves[project.id, default: 0] += 1
    }

    /// Call once the project that refers to the new audio has been saved.
    private func endSave() {
        let id = project.id
        let left = (Self.runningSaves[id] ?? 1) - 1
        Self.runningSaves[id] = left > 0 ? left : nil
        saveJobs -= 1
        loadWaitingAudio()
        isSaving = saveJobs > 0 || isWaitingForEarlierSave
        guard left <= 0 else { return }
        guard isClosed else { return applyHeldChanges() }
        // This screen closed while something was being saved: sync and the
        // list hear about it now, unless the project is open again.
        guard (Self.openCount[id] ?? 0) == 0 else { return }
        let problem = Self.writeHeldChanges(id, in: store)
        CloudSync.shared.projectClosed(id)
        NotificationCenter.default.post(name: .projectSavedInBackground, object: id, userInfo: problem.map { ["problem": $0] })
    }

    // MARK: Resting the audio hardware

    /// Called whenever something stops. If nothing plays, records or clicks
    /// for a while, the engine is stopped (and the microphone let go), so the
    /// app isn't kept running in the background with the mic indicator on.
    private func scheduleIdle() {
        checkWaitingUpdate()
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ProjectViewModel.idleSeconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.restIfQuiet()
        }
    }

    private func restIfQuiet() {
        guard !isClosed, !isPlaying, !isRecording, !isSaving, !isPreviewingClick, !isCalibrating, !isStartingRecording else { return }
        if engine.inputPrepared {
            // A fresh engine without the microphone: its indicator goes off.
            // The next take sets the microphone up again.
            engine.rebuild()
            restoreEngine()
        } else {
            engine.stopWhenIdle()
        }
    }

    // MARK: Derived

    var duration: Double { project.durationSeconds }
    var visibleTrackCount: Int { project.visibleTrackCount }
    /// Track indices on screen, top to bottom.
    var visibleLanes: [Int] { project.visibleLanes }

    /// Press-and-hold reordering of lanes. Not while recording.
    func moveLanes(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !isRecording else { return }
        checkpoint("Reorder Tracks")
        project.moveLanes(fromOffsets: source, toOffset: destination)
        scheduleSave()
    }
    var developerMode: Bool { settings.developerMode }
    var hasAnyAudio: Bool { project.tracks.contains { !$0.isEmpty } }

    // MARK: Lifecycle

    func close() {
        guard !isClosed else { return }
        stopClickPreview()
        stopRecordingAtOnce()
        if isPlaying { pause() }
        idleTask?.cancel()
        cleanupJobs.values.forEach { $0.cancel() }
        project.playheadSeconds = playhead
        saveNow()
        ticker?.cancel()
        engine.teardown()
        nowPlaying.deactivate()
        if AudioSessionManager.shared.owner == ObjectIdentifier(self) {
            AudioSessionManager.shared.onEvent = nil
            AudioSessionManager.shared.owner = nil
            // Hand the audio back: the microphone is released and other
            // apps' music can carry on.
            AudioSessionManager.shared.deactivate()
        }
        history.clear()
        isClosed = true
        if isActive {
            Self.openCount[project.id] = max(0, (Self.openCount[project.id] ?? 1) - 1)
        }
        if isWaitingForEarlierSave { holdChangesWhileWaiting() }
        // A take still being saved tells sync the project is closed once it's written.
        if !Self.isSavingInBackground(project.id) {
            if (Self.openCount[project.id] ?? 0) == 0, let problem = Self.writeHeldChanges(project.id, in: store) {
                NotificationCenter.default.post(name: .projectSavedInBackground, object: project.id, userInfo: ["problem": problem])
            }
            CloudSync.shared.projectClosed(project.id)
        }
    }

    // MARK: Lock screen

    @ObservationIgnored private let nowPlaying = NowPlaying()

    private func startNowPlaying() {
        nowPlaying.activate(NowPlaying.Handlers(
            play: { [weak self] in
                guard let self, !self.isRecording else { return false }
                if !self.isPlaying { self.play() }
                return self.isPlaying
            },
            pause: { [weak self] in
                guard let self else { return false }
                if self.isRecording { self.stopRecording() } else if self.isPlaying { self.pause() }
                return true
            },
            toggle: { [weak self] in
                guard let self else { return false }
                self.togglePlay()
                return true
            },
            skip: { [weak self] seconds in
                guard let self, !self.isRecording else { return false }
                self.skip(by: seconds)
                return true
            },
            seek: { [weak self] seconds in
                guard let self, !self.isRecording else { return false }
                self.seek(to: seconds)
                return true
            }
        ))
        updateNowPlaying()
    }

    /// Keeps the lock screen player in step with the transport.
    private func updateNowPlaying() {
        guard isActive, !isClosed else { return }
        let running = isPlaying || isRecording
        // During a count-in the transport hasn't reached its start yet.
        let elapsed = max(0, running ? engine.currentSeconds : playhead)
        nowPlaying.update(
            title: project.name,
            duration: max(duration, elapsed),
            elapsed: elapsed,
            playing: isPlaying,
            recording: isRecording
        )
    }

    func enteredBackground() {
        stopClickPreview()
        project.playheadSeconds = playhead
        saveNow()
        // Nothing playing or recording: don't keep the hardware (or the
        // microphone) running behind the lock screen.
        restIfQuiet()
    }

    // MARK: Transport

    /// Re-anchors the waveform clock to the engine after any transport change.
    private func syncClock() {
        if isPlaying || isRecording {
            let anchor = engine.timelineAnchor
            let nowHost = AVAudioTime.seconds(forHostTime: mach_absolute_time())
            clock = PlayheadClock(seconds: anchor.seconds, date: Date().addingTimeInterval(anchor.hostSeconds - nowHost), running: true)
        } else {
            clock = PlayheadClock(seconds: playhead, date: Date(), running: false)
        }
    }

    func togglePlay() {
        if isRecording {
            stopRecording()
            return
        }
        isPlaying ? pause() : play()
    }

    func play() {
        guard !isRecording, !isSaving, !isStartingRecording, !isCalibrating else { return }
        stopClickPreview()
        // The click stops with the song: once play takes over, pausing
        // leaves the metronome silent until it's turned on again.
        clickWanted = false
        // After a take, and (Voice Memos behavior) at the end: play from the start.
        if playFromStartNext || playhead >= duration - 0.01 {
            playFromStartNext = false
            playhead = 0
            engine.seek(to: 0)
        }
        guard duration > 0 else { return }
        playFromPlayhead()
        if isPlaying { startTicker() }
    }

    /// Starts the engine at the playhead, or carries on there after something
    /// swapped the audio. If it can't start, the screen shows it stopped.
    private func playFromPlayhead() {
        do {
            try engine.play(from: playhead, metronome: metronomeIfEnabled)
            isPlaying = true
        } catch {
            isPlaying = false
            errorMessage = Self.playbackProblem
            scheduleIdle()
        }
        syncClock()
    }

    func pause() {
        guard isPlaying else { return }
        playhead = min(engine.pause(), duration)
        isPlaying = false
        syncClock()
        project.playheadSeconds = playhead
        scheduleSave()
        resumeClickIfWanted()
        scheduleIdle()
    }

    func skip(by seconds: Double) {
        seek(to: playhead + seconds)
    }

    func returnToStart() {
        seek(to: 0)
    }

    func seek(to seconds: Double) {
        guard !isRecording, !isCalibrating else { return }
        playFromStartNext = false
        let target = min(max(0, seconds), duration)
        let wasPlaying = isPlaying
        if wasPlaying { _ = engine.pause() }
        playhead = target
        engine.seek(to: target)
        project.playheadSeconds = target
        if wasPlaying {
            playFromPlayhead()
        } else if isPreviewingClick {
            // The free-running click picks up from the new spot's beat.
            stopClickPreview()
            startClickPreview()
        }
        syncClock()
        scheduleSave()
        updateNowPlaying()
    }

    // Scrubbing: dragging the waveform moves the playhead like Voice Memos.

    func beginScrub() {
        guard !isRecording else { return }
        playFromStartNext = false
        scrubWasPlaying = isPlaying
        if isPlaying {
            playhead = engine.pause()
            isPlaying = false
        }
        syncClock()
    }

    func scrub(to seconds: Double) {
        guard !isRecording else { return }
        playhead = min(max(0, seconds), duration)
        engine.seek(to: playhead)
        syncClock()
    }

    func endScrub() {
        guard !isRecording else { return }
        project.playheadSeconds = playhead
        scheduleSave()
        updateNowPlaying()
        if isPreviewingClick && !scrubWasPlaying {
            stopClickPreview()
            startClickPreview()
        }
        if scrubWasPlaying {
            scrubWasPlaying = false
            play()
        }
    }

    // MARK: Recording

    /// The take being recorded, until it's handed over to be saved.
    private struct TakeInProgress {
        /// Its scratch recording, and the marker that says where it goes.
        let files: WaitingTake
        var marker: PendingRecording
        /// The marker has the exact timing (see `refineMarker`).
        var isTimed = false
        /// Timeline frame where Stop was pressed.
        var stopFrame: Int64?
    }

    private static func frame(_ seconds: Double) -> Int64 {
        Int64((seconds * EngineFormat.sampleRate).rounded())
    }

    /// The record button.
    func toggleRecord() {
        if isRecording {
            // The second half of a double tap, often delivered only once the
            // microphone has started: not a wish to stop.
            guard ProcessInfo.processInfo.systemUptime - takeBegan >= Self.doubleTapSeconds else { return }
            stopRecording()
            return
        }
        // Recording drums needs the pads.
        if isDrumArmed && drumPadsHidden { drumPadsHidden = false }
        // Asked only from a stop: punching in while the song plays is seamless.
        if !isPlaying, canEditTracks, wouldReplacePart, justSavedInto.remove(armedTrack) != nil || settings.firstTime(.recordOver) {
            recordOverTrack = armedTrack
            recordOverQuestion = RecordOverQuestion(
                trackIndex: armedTrack,
                trackName: project.tracks[armedTrack].name,
                canAddTrack: emptyLane(drums: isDrumArmed) != nil || project.visibleTrackCount < Project.trackCount
            )
            return
        }
        Task { await startRecording() }
    }

    func startRecording() async {
        guard !isRecording, !isSaving, !isStartingRecording, !isCalibrating, !isClosed else { return }
        isStartingRecording = true
        defer {
            isStartingRecording = false
            if !isRecording {
                loadWaitingAudio()
                // It didn't start, but the microphone may be on already.
                scheduleIdle()
            }
        }
        stopClickPreview()
        clickWanted = false
        // Pressing record while the song plays punches in from the live spot.
        let punch = isPlaying
        let index = armedTrack
        if project.tracks[index].isDrums {
            if !punch, engine.needsSetup { await letButtonRedraw() }
            guard !isClosed else { return }
            startDrumTake(punch: punch)
            return
        }
        guard await saveEarlierTakes() else { return }
        guard await AudioSessionManager.shared.requestPermission() else {
            if isPlaying { pause() }
            showPermissionDenied = true
            return
        }
        // A take needs room for itself and for the copy made while it's saved.
        if let free = await freeBytes(), free < bytesToSave(onto: index, upTo: Self.frame(playhead)) + Self.takeMargin {
            if isPlaying { pause() }
            errorMessage = "There isn't enough free storage on this iPhone to record. Free up some space and try again."
            return
        }
        guard !isClosed else { return }
        if !punch, engine.needsSetup {
            await letButtonRedraw()
            guard !isClosed else { return }
        }
        do {
            try engine.startIfNeeded()
        } catch {
            if isPlaying { pause() }
            errorMessage = Self.microphoneProblem
            return
        }
        let route = currentRoute
        // Every take has files of its own, so saving one can't touch another.
        let files = store.waitingTake(project: project.id, take: UUID())
        let playbackURL = keepsPlaybackOut(route) ? files.playedURL : nil

        if punch, isPlaying, !engine.needsSetup {
            let latency = latencyCompensation(route)
            guard let marker = mark(files, onto: index, at: engine.currentSeconds, latency: latency, route: route) else { return }
            if let plan = try? engine.punchInRecording(
                trackIndex: index,
                scratchURL: files.url,
                playbackURL: playbackURL,
                latency: latency,
                route: route,
                inputGainDB: inputGain(index)
            ) {
                // Seamless: the song never stops.
                playhead = Double(plan.startFrame) / EngineFormat.sampleRate
                isPlaying = false
                take = TakeInProgress(files: files, marker: marker)
                takeStarted(on: index, countingIn: false)
                return
            }
            discard(files)
        }
        // Couldn't punch in seamlessly (the first recording sets up the mic):
        // stop and record from right here instead, with no count-in.
        if isPlaying {
            pause()
            await letButtonRedraw()
            guard !isClosed else { return }
        }
        // Set up the microphone first, so the latency estimate reflects the path
        // this take really uses.
        do {
            try engine.prepareInput()
        } catch {
            errorMessage = Self.microphoneProblem
            return
        }
        let latency = latencyCompensation(route)

        // A new track starts at 0:00 when recording from a stop; overwrite-anywhere
        // applies once it has a take, and a punch-in records from the live spot.
        if project.tracks[index].isEmpty && !punch {
            playhead = 0
            engine.seek(to: 0)
        }
        guard let marker = mark(files, onto: index, at: playhead, latency: latency, route: route) else { return }
        let metronome = punch ? metronomeWithoutCountIn : metronomeIfEnabled
        do {
            _ = try engine.startRecording(
                trackIndex: index,
                from: playhead,
                project: project,
                scratchURL: files.url,
                playbackURL: playbackURL,
                latency: latency,
                route: route,
                metronome: metronome
            )
        } catch {
            discard(files)
            errorMessage = Self.microphoneProblem
            return
        }
        take = TakeInProgress(files: files, marker: marker)
        takeStarted(on: index, countingIn: metronome.map { $0.countInBars > 0 } ?? false)
    }

    /// Starting the hardware can hold up the main thread for a few tenths of a
    /// second. The record button shows it was pressed before that.
    private func letButtonRedraw() async {
        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    private func takeStarted(on index: Int, countingIn: Bool) {
        recordingStartSeconds = playhead
        livePeaks = []
        finishedLivePeaks = 0
        liveTrack = index
        isRecording = true
        isCountingIn = countingIn
        takeBegan = ProcessInfo.processInfo.systemUptime
        lastSpaceCheck = takeBegan
        syncClock()
        startTicker()
    }

    /// Writes the crash-safety marker of a take that's about to start; it's
    /// refined with exact timing once audio arrives. Without it the take would
    /// lose its place after a crash, so recording doesn't start.
    private func mark(_ files: WaitingTake, onto index: Int, at seconds: Double, latency: Double, route: AudioRouteKind) -> PendingRecording? {
        let marker = PendingRecording(
            trackIndex: index,
            insertFrame: Self.frame(seconds),
            skipFrames: Self.frame(latency),
            inputGainDB: inputGain(index),
            route: route,
            take: files.take,
            trackBefore: PendingRecording.TrackAudio(file: audioFingerprint(index))
        )
        do {
            try store.savePendingRecording(marker, project: project.id)
        } catch {
            errorMessage = "Recording couldn't start because nothing can be written to this project. Check that this iPhone has free storage, then try again."
            return nil
        }
        Self.takesInUse.insert(files.url)
        return marker
    }

    /// Only Developer Mode shows the input gain, so a value left behind there
    /// doesn't go on changing takes once it's off.
    private func inputGain(_ index: Int) -> Double {
        settings.developerMode ? project.tracks[index].inputGainDB : 0
    }

    /// For a take that never started or holds nothing: removes its own files only.
    private func discard(_ files: WaitingTake) {
        store.clear(files, project: project.id)
        Self.takesInUse.remove(files.url)
    }

    /// The track's audio as it is on disk now, nil if it has none.
    private func audioFingerprint(_ index: Int) -> FileFingerprint? {
        project.tracks[index].audioFileName.flatMap { store.fingerprint(of: store.fileURL($0, in: project.id)) }
    }

    /// Room a take needs on top of the file it's saved into.
    private static let takeMargin: Int64 = 50_000_000

    /// Saving a take writes a copy of the whole track, however short the take is.
    private func bytesToSave(onto index: Int, upTo frame: Int64) -> Int64 {
        max(Self.frame(project.tracks[index].durationSeconds), frame) * Int64(MemoryLayout<Float>.size)
    }

    /// nil when the system doesn't say.
    private func freeBytes() async -> Int64? {
        if let freeBytesForTesting { return freeBytesForTesting }
        let url = store.rootURL
        return await offMain { () -> Int64? in
            let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            guard let free = values?.volumeAvailableCapacityForImportantUsage, free > 0 else { return nil }
            return free
        }
    }

    /// Recording through the iPhone speaker while something plays back: the
    /// microphone hears it too. What plays is recorded along with the take and
    /// taken out of it after Stop (`PlaybackRemover`), so the take itself is
    /// always the plain microphone, the same as Voice Memos.
    private func keepsPlaybackOut(_ route: AudioRouteKind) -> Bool {
        settings.speakerEchoCancellation && route == .speaker && backingMayBeHeard
    }

    /// Whether anything can come out of the speaker during a take on the armed
    /// track: another track with audio, or the click. A track that's muted now,
    /// and in Full mode the click, can still be switched on during the take.
    private var backingMayBeHeard: Bool {
        !isSimple || project.visibleLanes.contains { $0 != armedTrack && !project.tracks[$0].isEmpty }
    }

    private var otherPartIsAudible: Bool {
        project.visibleLanes.contains { i in
            i != armedTrack && !project.tracks[i].isEmpty && project.isAudible(i)
        }
    }

    /// How far to move a take earlier.
    private func latencyCompensation(_ route: AudioRouteKind) -> Double {
        settings.latency.compensation(for: route, estimate: engine.estimatedLatency)
    }

    /// The click without a count-in, for recording that starts mid-song.
    private var metronomeWithoutCountIn: MetronomeSettings? {
        guard var s = metronomeIfEnabled else { return nil }
        s.countInBars = 0
        return s
    }

    /// Stops the take: at once for the person, a moment later for the
    /// microphone, because the last thing played or sung arrives with a delay.
    func stopRecording() {
        if isDrumTake {
            stopDrumTake()
            return
        }
        guard endTake() else { return }
        let deadline = ProcessInfo.processInfo.systemUptime + min(1, (engine.recordingPlan?.latency ?? 0) + 0.3)
        tailTask = Task { [weak self] in
            while self?.isTailMissing == true, ProcessInfo.processInfo.systemUptime < deadline {
                try? await Task.sleep(nanoseconds: 10_000_000)
                guard !Task.isCancelled else { return }
            }
            guard !Task.isCancelled else { return }
            self?.finishTake()
        }
    }

    /// Stops without waiting for the last moments, for when the microphone or
    /// this screen is going away. Also finishes a take that's still waiting for them.
    private func stopRecordingAtOnce() {
        if isDrumTake {
            stopDrumTake()
            return
        }
        endTake()
        finishTake()
    }

    /// The players stop, and the screen shows the take as stopped. False if
    /// there is none.
    @discardableResult
    private func endTake() -> Bool {
        guard isRecording, !isDrumTake else { return false }
        beginSave()
        playhead = max(engine.endTake() ?? playhead, recordingStartSeconds)
        take?.stopFrame = Self.frame(playhead)
        isRecording = false
        isCountingIn = false
        engine.seek(to: playhead)
        playFromStartNext = true
        syncClock()
        return true
    }

    /// Audio from before Stop can still arrive from the microphone.
    private var isTailMissing: Bool {
        guard engine.isCapturing, let sink = engine.recordingSink, let plan = engine.recordingPlan, !sink.didFail,
              let stop = take?.stopFrame, stop > plan.startFrame else { return false }
        guard let first = sink.firstSampleHostTime else { return true }
        let placement = plan.placement(firstSampleHost: first)
        if let playback = engine.playbackSink, !playback.didFail, !playback.isFinished, let start = sink.frame(whereStarts: playback) {
            // What played until Stop has to be there too, or it couldn't be taken out.
            let end = placement.skip + stop - placement.insert - Self.frame(plan.latency)
            if start + playback.framesWritten < end { return true }
        }
        return sink.framesWritten < placement.skip + stop - placement.insert
    }

    /// Lets go of the microphone and saves the take off the main thread.
    private func finishTake() {
        guard let take else { return }
        tailTask?.cancel()
        tailTask = nil
        updateLivePeaks()
        self.take = nil
        let files = take.files
        var marker = take.marker
        let capture = engine.finishCapture()
        if let capture {
            let placement = capture.plan.placement(firstSampleHost: capture.sink.firstSampleHostTime)
            marker.insertFrame = placement.insert
            marker.skipFrames = placement.skip
            marker.playedFrom = capture.playback.flatMap { $0.didFail ? nil : capture.sink.frame(whereStarts: $0) }
        }
        if let stop = take.stopFrame {
            // The take ends where Stop was pressed.
            let length = max(0, stop - marker.insertFrame)
            marker.frameLimit = length
            livePeaks.removeLast(max(0, livePeaks.count - Int(length / Int64(PeakGenerator.framesPerPeak)) - 1))
        }

        guard Self.framesToSave(marker, in: files.url) != 0 else {
            // Stopped during the count-in: nothing was recorded, so there's no
            // step to undo and the track (and its Clean Up) stays as it was.
            discard(files)
            endLiveWaveform(marker.trackIndex)
            endSave()
            return
        }
        try? store.savePendingRecording(marker, project: project.id)
        let cutOut = (capture?.sink.filledSeconds ?? 0) > 0.1
        Task {
            let problem = await self.save(files, marker, onto: marker.trackIndex)
            Self.takesInUse.remove(files.url)
            // If it couldn't be saved, the old waveform comes back.
            self.endLiveWaveform(marker.trackIndex)
            switch problem {
            case nil:
                if cutOut { self.showNote("The microphone cut out for a moment") }
            case .noSpace:
                self.errorMessage = "The take couldn't be saved because this iPhone is out of storage. It's kept. Free up some space, then press record to save it."
            case .allTracksInUse, .failed:
                self.errorMessage = "The take couldn't be saved. It's kept, and saving it is tried again when you press record or open this project."
            }
            self.endSave()
        }
    }

    /// The lane goes back to its saved waveform.
    private func endLiveWaveform(_ index: Int) {
        guard liveTrack == index, !isRecording else { return }
        liveTrack = nil
        livePeaks = []
    }

    // MARK: Saving takes

    /// Why a take couldn't be saved. Its scratch recording is still there.
    private enum SaveProblem {
        case noSpace, allTracksInUse, failed
    }

    /// Frames of a scratch recording that belong in the track: none if it was
    /// stopped during the count-in. nil if it can't be read.
    private static func framesToSave(_ marker: PendingRecording, in url: URL) -> Int64? {
        guard let recording = try? CAFReader(url: url) else { return nil }
        return max(0, min(recording.frameCount - max(0, marker.skipFrames), marker.frameLimit ?? .max))
    }

    /// Splices a scratch recording into track `index` and saves the project.
    /// `newTrack`: the track to make of it, for a recovered take that gets one
    /// of its own. When it doesn't work, the track is as it was.
    private func save(_ files: WaitingTake, _ marker: PendingRecording, onto index: Int, as newTrack: Track? = nil) async -> SaveProblem? {
        let length = Self.framesToSave(marker, in: files.url) ?? 0
        // Taking the playback out makes a copy of the recording as well.
        let copy = marker.playedFrom == nil ? 0 : (store.fingerprint(of: files.url)?.size ?? 0)
        if let free = await freeBytes(), free < bytesToSave(onto: index, upTo: marker.insertFrame + length) + copy { return .noSpace }

        // A screen that has closed has no undo.
        let undoes = !isClosed
        if undoes { checkpoint("Recording", audio: true, takeStart: Double(marker.insertFrame) / EngineFormat.sampleRate) }
        let undoFolder = undoes ? history.undoSteps.last?.files?.folder : nil

        let store = self.store
        let projectID = project.id
        let existing = newTrack == nil ? project.tracks[index].audioFileName.map { store.fileURL($0, in: projectID) } : nil
        let destination = store.audioURL(project: projectID, track: index)
        let peaksURL = store.peaksURL(project: projectID, track: index)
        let removal = marker.playedFrom == nil ? nil : showRemoval()
        let background = BackgroundState.shared
        background.update()
        defer { hideRemoval() }
        let outcome = await offMain(qos: .userInitiated) { () -> Result<[Float], Error> in
            do {
                let recording = try Self.withoutPlayback(files, marker, in: store, project: projectID, takesItsTime: { background.isInBackground }, progress: removal)
                try Splicer.splice(.init(
                    trackURL: existing,
                    destinationURL: destination,
                    recordingURL: recording,
                    recordingSkipFrames: marker.skipFrames,
                    recordingFrameLimit: marker.frameLimit,
                    insertFrame: marker.insertFrame,
                    inputGainDB: marker.inputGainDB
                ))
            } catch {
                try? FileManager.default.removeItem(at: files.dryURL)
                return .failure(error)
            }
            // From here on the take is in the track, even if the app is killed
            // before the project is saved.
            var done = marker
            done.trackIndex = index
            done.trackAfter = PendingRecording.TrackAudio(file: store.fingerprint(of: destination))
            try? store.updateMarker(of: files, to: done, project: projectID)
            return .success(Self.readPeaks(of: destination, cache: peaksURL))
        }
        switch outcome {
        case .success(let newPeaks):
            attach(files, to: index, as: newTrack, route: marker.route, peaks: newPeaks)
            return nil
        case .failure(let error):
            // Nothing changed, so there's nothing to undo. If something else was
            // edited meanwhile, that step stays.
            if undoes, let last = history.undoSteps.last, last.label == "Recording", last.files?.folder == undoFolder {
                takeBackCheckpoint()
            }
            return Self.isOutOfSpace(error) ? .noSpace : .failed
        }
    }

    /// The recording to save: without what the speaker played, if it was to be
    /// kept out. When that can't be done the take is saved as it was recorded;
    /// only a full iPhone is a reason to wait.
    nonisolated private static func withoutPlayback(
        _ files: WaitingTake, _ marker: PendingRecording, in store: ProjectStore, project: UUID,
        takesItsTime: @escaping @Sendable () -> Bool, progress: (@Sendable (Double) -> Void)?
    ) throws -> URL {
        guard let start = marker.playedFrom, (marker.removals ?? 0) < 2 else { return files.url }
        // Counts how often the app didn't live through this. While it's in the
        // background it can end for reasons that say nothing about the take.
        let attempt = RemovalAttempt { counts in
            var now = marker
            if counts { now.removals = (marker.removals ?? 0) + 1 }
            try? store.updateMarker(of: files, to: now, project: project)
        }
        attempt.setCounts(!takesItsTime())
        defer { attempt.setCounts(false) }
        do {
            let outcome = try PlaybackRemover.remove(
                .init(url: files.playedURL, startFrame: start), from: files.url, to: files.dryURL,
                takesItsTime: {
                    let isInBackground = takesItsTime()
                    attempt.setCounts(!isInBackground)
                    return isInBackground
                },
                progress: progress
            )
            return outcome == .nothingToRemove ? files.url : files.dryURL
        } catch where isOutOfSpace(error) {
            // Half a result would take up the space that's missing.
            try? FileManager.default.removeItem(at: files.dryURL)
            throw error
        } catch {
            return files.url
        }
    }

    /// Shows how far taking the playback out is, once it has taken a moment.
    private func showRemoval() -> @Sendable (Double) -> Void {
        let began = ProcessInfo.processInfo.systemUptime
        let run = removalRun
        return { [weak self] done in
            guard ProcessInfo.processInfo.systemUptime - began > 0.7 else { return }
            Task { @MainActor in
                guard let self, self.removalRun == run else { return }
                self.removingPlayback = done
            }
        }
    }

    private func hideRemoval() {
        removalRun += 1
        removingPlayback = nil
    }

    nonisolated private static func readPeaks(of audio: URL, cache: URL) -> [Float] {
        let peaks = (try? PeakGenerator.peaks(ofFileAt: audio)) ?? []
        try? PeakGenerator.write(peaks, to: cache)
        return peaks
    }

    nonisolated private static func isOutOfSpace(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain && error.code == NSFileWriteOutOfSpaceError { return true }
        if error.domain == NSPOSIXErrorDomain && error.code == Int(ENOSPC) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? Error).map(isOutOfSpace) ?? false
    }

    /// The take is in track `index`'s audio file: the project refers to it from now on.
    private func attach(_ files: WaitingTake, to index: Int, as newTrack: Track? = nil, route: AudioRouteKind, peaks newPeaks: [Float]) {
        var track = newTrack ?? project.tracks[index]
        track.audioFileName = ProjectStore.audioFileName(track: index)
        track.lastRecordedRoute = route
        // The old Cleanup render no longer matches the take.
        if let cleaned = track.cleanedFileName {
            try? FileManager.default.removeItem(at: store.fileURL(cleaned, in: project.id))
            track.cleanedFileName = nil
        }
        // Also makes sure its lane is on screen.
        project.placeRecovered(track, in: index)
        peaks[index] = newPeaks
        endLiveWaveform(index)
        takeGeneration[index] += 1
        cleanupJobs[index]?.cancel()
        store.refreshDurations(&project)
        project.markEdited()
        takesToClear.append(files)
        saveNow()
        // A screen that has closed only needed to save the take.
        guard !isClosed else { return }
        reloadAudio()
        // Clean Up re-renders a new take if it's on. No "Clean up this take?" prompt:
        // the Clean Up pill is right there on the track.
        if track.cleanup > 0 {
            runCleanup(index)
        }
    }

    // MARK: Recovering takes

    /// Takes on disk that never made it into the project: the app was killed,
    /// or saving failed.
    private func waitingTakes() -> [WaitingTake] {
        store.waitingTakes(project: project.id).filter { waiting in
            !Self.takesInUse.contains(waiting.url) && !takesToClear.contains { $0.url == waiting.url }
        }
    }

    /// Before a new take: one that couldn't be saved goes first. False if
    /// there's no room for it, and so none for another either. Also false once
    /// it is saved, so that the same tap doesn't record over it: it can be on
    /// the armed track now, and the next tap is made with that on screen.
    private func saveEarlierTakes() async -> Bool {
        let waiting = waitingTakes().filter { !$0.isSetAside }
        guard !waiting.isEmpty else { return true }
        if isPlaying { pause() }
        let before = takeGeneration
        beginSave()
        let result = await recover(waiting)
        endSave()
        guard !isClosed else { return false }
        switch result.problem {
        case nil:
            break
        case .noSpace:
            errorMessage = "Your last take still has to be saved, and there isn't enough free storage. Free up some space on this iPhone, then press record to save it."
            return false
        case .allTracksInUse, .failed:
            // It would fail every time, and recording has to go on: it's kept
            // under another name and tried again when the project opens.
            waitingTakes().filter { !$0.isSetAside }.forEach { store.setAside($0, project: project.id) }
            showNote("Your earlier take is kept for later")
        }
        guard result.saved > 0 else { return true }
        justSavedInto = Set(project.tracks.indices.filter { takeGeneration[$0] != before[$0] })
        showNote("Your earlier take is saved")
        return false
    }

    private enum Recovery {
        case saved, nothingRecorded
        case problem(SaveProblem)
    }

    /// Saves takes that are still waiting, oldest first. A take that failed
    /// before was reported then, and isn't again.
    private func recover(_ waiting: [WaitingTake]) async -> (saved: Int, problem: SaveProblem?) {
        var saved = 0
        var problem: SaveProblem?
        for take in waiting {
            Self.takesInUse.insert(take.url)
            defer { Self.takesInUse.remove(take.url) }
            switch await recover(take) {
            case .saved: saved += 1
            case .nothingRecorded: break
            case .problem(let new): if !take.isSetAside { problem = new }
            }
        }
        return (saved, problem)
    }

    private func recover(_ take: WaitingTake) async -> Recovery {
        // Without its marker there's no telling where it belongs.
        let marker = take.marker ?? PendingRecording(trackIndex: 0, insertFrame: 0, skipFrames: 0, inputGainDB: 0, route: .other)
        guard Self.framesToSave(marker, in: take.url) != 0, store.fingerprint(of: take.url)?.size != 0 else {
            store.clear(take, project: project.id)
            return .nothingRecorded
        }
        switch take.marker == nil ? .newTrack : place(for: marker, recorded: take.modified) {
        case .alreadyThere:
            let audio = store.audioURL(project: project.id, track: marker.trackIndex)
            let cache = store.peaksURL(project: project.id, track: marker.trackIndex)
            let newPeaks = await offMain { Self.readPeaks(of: audio, cache: cache) }
            attach(take, to: marker.trackIndex, route: marker.route, peaks: newPeaks)
            return .saved
        case .itsTrack:
            guard let problem = await save(take, marker, onto: marker.trackIndex) else { return .saved }
            // Anything but storage may be about the track's old audio (a
            // damaged file, say): it still gets a track of its own.
            if problem == .noSpace { return .problem(problem) }
        case .newTrack:
            break
        }
        guard let slot = project.freeSlotForRecovery() else { return .problem(.allTracksInUse) }
        let problem = await save(take, marker, onto: slot, as: Track(index: slot, name: "Recovered Take"))
        return problem.map(Recovery.problem) ?? .saved
    }

    private enum Place {
        case alreadyThere, itsTrack, newTrack
    }

    /// Where a waiting take goes. When in doubt it gets a track of its own, so
    /// it never replaces something newer.
    private func place(for marker: PendingRecording, recorded: Date) -> Place {
        let index = marker.trackIndex
        guard project.tracks.indices.contains(index), !project.tracks[index].isDrums else { return .newTrack }
        if let after = marker.trackAfter?.file, after == store.fingerprint(of: store.audioURL(project: project.id, track: index)) {
            return .alreadyThere
        }
        let current = audioFingerprint(index)
        if let before = marker.trackBefore { return before.file == current ? .itsTrack : .newTrack }
        // Recorded by an earlier version, which didn't note the track's audio.
        guard let current else { return project.tracks[index].isEmpty ? .itsTrack : .newTrack }
        return Date(timeIntervalSince1970: current.modified) <= recorded ? .itsTrack : .newTrack
    }

    // MARK: Ticker (playhead, live waveform, meters)

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            var stillTicks = 0
            while !Task.isCancelled {
                guard let self else { return }
                self.tick()
                guard !Task.isCancelled else { return }
                stillTicks = self.isPlaying || self.isRecording || self.metersAreMoving ? 0 : stillTicks + 1
                // Developer Mode's meters get a second for the sound of a pad to reach them.
                if stillTicks > (self.settings.developerMode ? 30 : 0) {
                    self.stopTicker()
                    return
                }
                try? await Task.sleep(nanoseconds: 33_000_000)
            }
        }
    }

    /// Nothing moves any more: the screen isn't redrawn until something plays.
    private func stopTicker() {
        ticker = nil
        // The levels stay where they were if the engine stopped first.
        meterLevels = meterLevels.map { MeterStore.Level(clipped: $0.clipped) }
    }

    private var metersAreMoving: Bool {
        settings.developerMode && engine.engine.isRunning && meterLevels.contains { $0.peak > 0.001 }
    }

    private func tick() {
        if isRecording {
            playhead = engine.currentSeconds
            isCountingIn = !engine.isPastCountIn
            if isDrumTake {
                // Extend the live region up to "now" so the lane scrolls with the take.
                let wanted = Int((playhead - drumTakeStart) * WaveformView.peaksPerSecond)
                if wanted > livePeaks.count { livePeaks += [Float](repeating: 0, count: wanted - livePeaks.count) }
                keepDrumTakeSafe()
            } else if let sink = engine.recordingSink {
                updateLivePeaks()
                refineMarker(sink: sink)
                if sink.didFail {
                    stopRecordingAtOnce()
                    errorMessage = "Recording stopped because this iPhone is out of storage. What was captured up to then is kept."
                } else {
                    checkSpaceDuringTake()
                }
            } else {
                // The engine lost the take: save what there is.
                stopRecordingAtOnce()
            }
        } else if isPlaying {
            let position = engine.currentSeconds
            if position >= duration {
                playhead = duration
                pause()
            } else {
                playhead = position
            }
        }
        updateMeters()
    }

    /// Adds what the microphone has captured since the last update, without
    /// pre-roll and latency, so the live waveform sits where the take will land.
    private func updateLivePeaks() {
        guard let sink = engine.recordingSink, let plan = engine.recordingPlan, let first = sink.firstSampleHostTime else { return }
        let skip = Int(plan.placement(firstSampleHost: first).skip / Int64(PeakGenerator.framesPerPeak))
        let new = sink.livePeaks(from: skip + finishedLivePeaks)
        func extend(_ live: inout [Float]) {
            // The one that was still filling up last time.
            live.removeLast(max(0, live.count - finishedLivePeaks))
            live += new.finished
            if let pending = new.pending { live.append(pending) }
        }
        extend(&livePeaks)
        finishedLivePeaks += new.finished.count
    }

    /// The first audio says exactly when the microphone started.
    private func refineMarker(sink: RecordingSink) {
        guard var take, !take.isTimed, let first = sink.firstSampleHostTime, let plan = engine.recordingPlan else { return }
        let placement = plan.placement(firstSampleHost: first)
        take.marker.insertFrame = placement.insert
        take.marker.skipFrames = placement.skip
        if let playback = engine.playbackSink {
            // Its first audio comes a moment later.
            guard let start = sink.frame(whereStarts: playback) else { return }
            take.marker.playedFrom = start
        }
        take.isTimed = true
        self.take = take
        try? store.savePendingRecording(take.marker, project: project.id)
    }

    /// Ends the take while there is still room to save it. Asking for the free
    /// space can take a moment, so only every few seconds and off the main thread.
    private func checkSpaceDuringTake() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastSpaceCheck >= 5, let id = take?.files.take else { return }
        lastSpaceCheck = now
        Task {
            guard let free = await self.freeBytes(), self.isRecording, let take = self.take, take.files.take == id else { return }
            let end = Int64((self.playhead * EngineFormat.sampleRate).rounded())
            let copy = self.engine.playbackSink == nil ? 0 : (self.store.fingerprint(of: take.files.url)?.size ?? 0)
            guard free < self.bytesToSave(onto: take.marker.trackIndex, upTo: end) + copy + Self.takeMargin / 2 else { return }
            self.stopRecordingAtOnce()
            self.errorMessage = "Recording stopped because this iPhone is almost out of storage. Everything up to then is kept. Free up some space before you go on."
        }
    }

    private func updateMeters() {
        guard settings.developerMode else { return }
        meterLevels = engine.meters.snapshot()
    }

    func developerModeChanged() {
        engine.setMetersEnabled(settings.developerMode)
        applyAll()
        if settings.developerMode { startTicker() }
    }

    func resetClip(_ index: Int) {
        engine.meters.resetClip(index: index)
        updateMeters()
    }

    // MARK: Session events

    private func handleSessionEvent(_ event: AudioSessionManager.Event) {
        isOnBluetooth = currentRoute == .bluetooth
        switch event {
        case .interruptionBegan:
            // Calls, Siri, alarms: keep everything captured so far.
            stopClickPreview()
            stopRecordingAtOnce()
            if isPlaying { pause() }
        case .interruptionEnded:
            // Nothing restarts by itself: the next play or take reactivates
            // the session and starts the engine.
            break
        case .outputDeviceLost:
            stopRecordingAtOnce()
            if isPlaying { pause() }
        case .routeChanged:
            if currentRoute != .speaker { engine.endPlaybackCapture() }
        case .mediaServicesReset:
            stopClickPreview()
            stopRecordingAtOnce()
            pause()
            engine.rebuild()
            restoreEngine()
        }
    }

    private func handleEngineWillReconfigure() {
        stopRecordingAtOnce()
        if isPlaying {
            playhead = min(engine.pause(), duration)
            isPlaying = false
        }
        // The engine doesn't start the click again, so it shows as resting.
        clickWanted = false
        stopClickPreview()
        syncClock()
        scheduleIdle()
    }

    // MARK: Tracks

    /// For the in-app tests only.
    var engineForTesting: MixerEngine { engine }

    func arm(_ index: Int) {
        guard !isRecording, !isStartingRecording, project.visibleLanes.contains(index) else { return }
        // Tapping the drum track that's already armed asks for its pads.
        if index == armedTrack && isDrumArmed { drumPadsHidden = false }
        armedTrack = index
        routePadsIfNeeded()
    }

    // MARK: Drums

    /// An empty track can switch between audio and drums. Simple projects only
    /// have audio tracks.
    func canSwitchKind(_ index: Int) -> Bool {
        let track = project.tracks[index]
        return track.isDrums ? track.isUnused : track.isEmpty && !isSimple
    }

    func setKind(_ index: Int, _ kind: TrackKind) {
        // Not while a take is being saved: it may be about to land on this track.
        guard canEditTracks, canSwitchKind(index), project.tracks[index].kind != kind else { return }
        checkpoint("Track Type")
        project.tracks[index].kind = kind
        if kind == .drums && project.tracks[index].name == "Track \(index + 1)" {
            project.tracks[index].name = project.nextDrumTrackName()
        } else if kind == .audio && project.tracks[index].hasDefaultDrumName {
            project.tracks[index].name = "Track \(index + 1)"
        }
        routePadsIfNeeded()
        scheduleSave()
    }

    var isDrumArmed: Bool { project.tracks[armedTrack].isDrums }

    /// The drum pads pulled down out of the way: every track shows as a full
    /// card, the same as with an audio track armed. Pull the tab back up (or
    /// press record on a drum track) to bring the pads back.
    var drumPadsHidden = false

    /// The drum screen (pads) is showing.
    var showsDrumPads: Bool { isDrumArmed && !drumPadsHidden }

    /// Points the live pads at the armed drum track's chain and kit.
    private func routePadsIfNeeded() {
        let track = project.tracks[armedTrack]
        guard track.isDrums else { return }
        engine.routePads(to: armedTrack, kit: track.drumKit, pads: track.padSettings)
    }

    /// Plays a pad; during a drum take, also records the hit.
    /// `lateBy`: how long ago the finger actually landed (the touch event's
    /// own timestamp), so a recorded hit lands where the finger did even when
    /// the main thread was busy for a moment.
    func hitPad(_ pad: Int, lateBy: TimeInterval = 0) {
        let velocity: Float = 0.9
        do {
            try engine.hitPad(pad, velocity: velocity)
        } catch {
            errorMessage = "The pads couldn't start. Another app or a call may be using the sound. End it, then tap again."
            return
        }
        scheduleIdle()
        // Moves the meters again if they had come to rest.
        if settings.developerMode && ticker == nil { startTicker() }
        guard isDrumTake, engine.isPastCountIn || isForFirstBeat(lateBy: lateBy) else { return }
        let time = max(drumTakeStart, engine.currentSeconds - engine.padTimingCompensation - min(lateBy, 0.1))
        drumTakeHits.append(DrumHit(time: time, pad: pad, velocity: velocity))
        drawLiveHit(pad: pad, at: time)
    }

    /// People tap a little ahead of a click, so a hit at the very end of the
    /// count-in is meant for the first beat (`hitPad` puts it there).
    private func isForFirstBeat(lateBy: TimeInterval) -> Bool {
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        let tapped = now - engine.padTimingCompensation - min(lateBy, 0.1)
        let halfBeat = 30 / max(1, project.metronome.bpm)
        return engine.timelineAnchor.hostSeconds - tapped <= min(0.15, halfBeat)
    }

    /// Drum tracks can change: like `canEditTracks`, but another drum render may
    /// be running, because they take turns.
    var canEditDrums: Bool {
        !isRecording && !isStartingRecording && !isWaitingForEarlierSave && saveJobs == runningDrumRenders
    }

    /// Changes a drum track's kit and re-renders its existing hits with it.
    func setDrumKit(_ index: Int, _ kit: DrumKit) {
        guard canEditDrums, project.tracks[index].isDrums, project.tracks[index].drumKit != kit else { return }
        checkpoint("Drum Kit", audio: true)
        project.tracks[index].drumKit = kit
        if index == armedTrack { routePadsIfNeeded() }
        scheduleSave()
        if !project.tracks[index].drumHits.isEmpty {
            renderDrums(index)
        }
    }

    private func startDrumTake(punch: Bool = false) {
        let index = armedTrack
        stopClickPreview()
        if punch, let start = engine.punchInDrums(trackIndex: index) {
            // Seamless drum punch-in: hits record from the live spot.
            routePadsIfNeeded()
            playhead = start
            isPlaying = false
            drumTakeStarted(countingIn: false)
            return
        }
        if isPlaying { pause() }
        // Drum takes start wherever the playhead is, even on an empty track
        // (the rendered track is silent before the first hit).
        routePadsIfNeeded()
        do {
            try engine.startDrumTake(trackIndex: index, from: playhead, metronome: metronomeIfEnabled)
        } catch {
            errorMessage = Self.drumTakeProblem
            return
        }
        drumTakeStarted(countingIn: metronomeIfEnabled.map { $0.countInBars > 0 } ?? false)
    }

    private func drumTakeStarted(countingIn: Bool) {
        drumTakeStart = playhead
        drumTakeHits = []
        let copy = DrumTakeInProgress(on: project.tracks[armedTrack], from: drumTakeStart)
        Self.takesInUse.insert(store.drumTakeURL(copy.id, project: project.id))
        drumTakeCopy = copy
        lastDrumTakeCopy = ProcessInfo.processInfo.systemUptime
        isDrumTake = true
        takeStarted(on: armedTrack, countingIn: countingIn)
    }

    /// Writes the drum take so far to disk about once a second, so it can be
    /// put back if the app is killed or the battery dies before Stop.
    private func keepDrumTakeSafe() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastDrumTakeCopy >= 1, !drumTakeHits.isEmpty, var copy = drumTakeCopy else { return }
        lastDrumTakeCopy = now
        copy.update(hits: drumTakeHits, until: playhead - engine.padTimingCompensation)
        drumTakeCopy = copy
        let (store, projectID, written) = (self.store, project.id, copy)
        Self.drumTakeFiles.async { try? store.saveDrumTake(written, project: projectID) }
    }

    /// One after the other, so a copy is never removed before it's written.
    private static let drumTakeFiles = DispatchQueue(label: "drum-take-copies", qos: .utility)

    private func clearDrumTake(_ take: UUID) {
        let (store, projectID) = (self.store, project.id)
        Self.drumTakeFiles.async { store.clearDrumTake(take, project: projectID) }
    }

    private func stopDrumTake() {
        let stopSeconds = max(engine.stopDrumTake(), drumTakeStart)
        // The take ends with what was heard when Stop was pressed: Bluetooth
        // headphones play late, and hits they hadn't reached yet stay.
        let end = max(drumTakeStart, stopSeconds - engine.padTimingCompensation)
        isDrumTake = false
        isRecording = false
        isCountingIn = false
        playhead = stopSeconds
        engine.seek(to: playhead)
        playFromStartNext = true
        syncClock()
        let index = armedTrack
        let track = project.tracks[index]
        let hits = DrumRenderer.overwrite(track.drumHits, from: drumTakeStart, to: end, with: drumTakeHits, quantize: track.quantize)
        drumTakeHits = []
        let copy = drumTakeCopy?.id
        drumTakeCopy = nil
        if let copy { Self.takesInUse.remove(store.drumTakeURL(copy, project: project.id)) }
        guard hits != track.drumHits else {
            // Stopped during the count-in, or nothing was played and nothing
            // was there: no step to undo, and what could be redone still can.
            if let copy { clearDrumTake(copy) }
            endLiveWaveform(index)
            loadWaitingAudio()
            scheduleIdle()
            return
        }
        if let copy { drumTakesToClear.append(copy) }
        checkpoint("Drum Recording", audio: true, takeStart: drumTakeStart)
        project.tracks[index].drumHits = hits
        renderDrums(index)
    }

    /// Drum takes that were cut short go into their track, as if Stop had been
    /// pressed when they were last written down.
    private func recoverDrumTakes() {
        for waiting in store.waitingDrumTakes(project: project.id)
        where !Self.takesInUse.contains(store.drumTakeURL(waiting.id, project: project.id)) {
            var index = waiting.trackIndex
            switch waiting.place(in: project) {
            case .nothingToDo:
                clearDrumTake(waiting.id)
                continue
            case .itsTrack:
                checkpoint("Drum Recording", audio: true, takeStart: waiting.start)
            case .newTrack:
                guard let slot = project.freeSlotForRecovery() else {
                    errorMessage = "A take from last time is waiting, but all four tracks are in use. Delete a track, then open this project again to get it back."
                    continue
                }
                checkpoint("Drum Recording", audio: true, takeStart: waiting.start)
                var track = Track(index: slot, name: "Recovered Take")
                track.kind = .drums
                track.drumKit = waiting.kit
                project.placeRecovered(track, in: slot)
                index = slot
            }
            let track = project.tracks[index]
            // Rendered by `renderMissingAudio`, which also saves it.
            project.tracks[index].drumHits = DrumRenderer.overwrite(track.drumHits, from: waiting.start, to: waiting.end, with: waiting.hits, quantize: track.quantize)
            project.tracks[index].drumRenderVersion = 0
            // Only Full Mode has drums.
            project.migrateSimpleMode()
            drumTakesToClear.append(waiting.id)
            showNote("Recovered your last take")
        }
    }

    /// Adds a hit's waveform to the live peaks while a take is running.
    private func drawLiveHit(pad: Int, at time: Double) {
        let kit = project.tracks[armedTrack].drumKit
        if padPeaksCache[kit] == nil {
            padPeaksCache[kit] = (0..<DrumKit.padCount).map { PeakGenerator.peaks(of: kit.sample(pad: $0)) }
        }
        guard let hitPeaks = padPeaksCache[kit]?[pad] else { return }
        let start = Int((time - drumTakeStart) * WaveformView.peaksPerSecond)
        guard start >= 0 else { return }
        let needed = start + hitPeaks.count
        if livePeaks.count < needed { livePeaks += [Float](repeating: 0, count: needed - livePeaks.count) }
        for (i, p) in hitPeaks.enumerated() where p > livePeaks[start + i] {
            livePeaks[start + i] = p
        }
    }

    /// Renders a drum track's hits with its kit into its audio file, off the main thread.
    /// `isEdit`: false if only the sound of the drums has changed with an update.
    private func renderDrums(_ index: Int, isEdit: Bool = true) {
        guard !project.tracks[index].drumHits.isEmpty else {
            emptyDrumTrack(index)
            return
        }
        // Saved right away, marked as not rendered: the audio on disk isn't
        // what the hits say yet, so if this render never finishes it's done
        // again when the project is next opened. An older version says the same.
        if isEdit {
            project.tracks[index].drumRenderVersion = 0
            saveNow()
        }
        let track = project.tracks[index]
        let hits = track.playableDrumHits
        let kit = track.drumKit
        let pads = track.padSettings
        let url = store.audioURL(project: project.id, track: index)
        let peaksURL = store.peaksURL(project: project.id, track: index)
        drumRenderGeneration[index] += 1
        let generation = drumRenderGeneration[index]
        let earlier = drumRenders[index]
        beginSave()
        runningDrumRenders += 1
        drumRenders[index] = Task {
            defer {
                self.runningDrumRenders -= 1
                self.endSave()
            }
            // One at a time: an older render mustn't land on top of this one.
            await earlier?.value
            guard generation == self.drumRenderGeneration[index] else { return }
            let outcome = await offMain(qos: .userInitiated) { () -> Result<[Float], Error> in
                do {
                    try DrumRenderer.write(hits, kit: kit, pads: pads, to: url)
                    let peaks = try PeakGenerator.peaks(ofFileAt: url)
                    try? PeakGenerator.write(peaks, to: peaksURL)
                    return .success(peaks)
                } catch {
                    return .failure(error)
                }
            }
            guard generation == self.drumRenderGeneration[index] else { return }
            self.endLiveWaveform(index)
            switch outcome {
            case .success(let newPeaks):
                self.project.tracks[index].audioFileName = ProjectStore.audioFileName(track: index)
                self.project.tracks[index].drumRenderVersion = DrumRenderer.version
                self.peaks[index] = newPeaks
                self.store.refreshDurations(&self.project)
                if isEdit { self.saveNow() } else { self.saveNewSound(ofDrums: index) }
                // A screen that has closed only needed to save the track.
                guard !self.isClosed else { return }
                self.reloadAudio()
            case .failure:
                // Tried again when the project is next opened.
                self.saveNow()
                self.errorMessage = "The drum track couldn't be saved. Check that this iPhone has free storage, then close this project and open it again."
            }
        }
    }

    /// Nobody changed anything: opening a project mustn't make it look newer
    /// than a take another device has recorded into it. It's dated just a
    /// millisecond later, so this version wins over the same song with the old
    /// sound. With the same date, two devices would keep putting their own
    /// version back into iCloud.
    private func saveNewSound(ofDrums index: Int) {
        func update(_ saved: inout Project) {
            saved.tracks[index].audioFileName = project.tracks[index].audioFileName
            saved.tracks[index].drumRenderVersion = project.tracks[index].drumRenderVersion
            // Of every track: another one's new audio may be there already.
            for i in saved.tracks.indices { saved.tracks[i].durationSeconds = project.tracks[i].durationSeconds }
            saved.durationSeconds = project.durationSeconds
            saved.updatedAt += 0.001
        }
        update(&lastSaved)
        update(&openedAs)
        project.updatedAt += 0.001
        if saveNow(evenIfUnchanged: true), !isEdited { CloudSync.shared.openProjectIsUnedited(project.id) }
    }

    /// A take removed every hit: the track is empty again.
    private func emptyDrumTrack(_ index: Int) {
        drumRenderGeneration[index] += 1
        project.tracks[index].audioFileName = nil
        project.tracks[index].drumRenderVersion = DrumRenderer.version
        peaks[index] = []
        store.refreshDurations(&project)
        endLiveWaveform(index)
        // Only once the saved project no longer refers to them.
        if saveNow() {
            try? FileManager.default.removeItem(at: store.audioURL(project: project.id, track: index))
            try? FileManager.default.removeItem(at: store.peaksURL(project: project.id, track: index))
        }
        reloadAudio()
        scheduleIdle()
    }

    /// What couldn't be loaded while a take was starting or running.
    private func loadWaitingAudio() {
        guard reloadIsWaiting, !isClosed, !isRecording, !isStartingRecording else { return }
        reloadAudio()
    }

    /// Plays the audio as it is on disk now, carrying on if the song was playing.
    private func reloadAudio() {
        reloadIsWaiting = false
        let wasPlaying = isPlaying
        if wasPlaying { playhead = engine.pause() }
        engine.load(project: project, store: store)
        applyAll()
        if wasPlaying { playFromPlayhead() } else { syncClock() }
    }

    /// Reveals the next lane, arms it and rewinds, so the new part is laid
    /// down from the top of the song.
    func addTrack(kind requested: TrackKind = .audio) {
        guard canEditTracks, project.visibleTrackCount < Project.trackCount else { return }
        // Simple projects only have audio tracks.
        let kind: TrackKind = isSimple ? .audio : requested
        checkpoint("Add Track")
        project.visibleTrackCount += 1
        armedTrack = project.laneOrder[project.visibleTrackCount - 1]
        if project.tracks[armedTrack].isEmpty {
            project.tracks[armedTrack].kind = kind
            if kind == .drums && project.tracks[armedTrack].name == "Track \(armedTrack + 1)" {
                project.tracks[armedTrack].name = project.nextDrumTrackName()
            }
        }
        // A new drum track without its pads would be an empty card.
        if isDrumArmed { drumPadsHidden = false }
        routePadsIfNeeded()
        // While the song plays, a new track appears without stopping or
        // jumping; from a stop, it rewinds so the part is laid down from the top.
        if !isPlaying { seek(to: 0) }
        scheduleSave()
    }

    // MARK: Pad settings

    /// While the pad bubble is open: hear a draft on the live pads without saving it.
    func previewPadSettings(track index: Int, pad: Int, _ settings: PadSettings) {
        guard index == armedTrack, project.tracks[index].isDrums, project.tracks[index].padSettings.indices.contains(pad) else { return }
        var pads = project.tracks[index].padSettings
        pads[pad] = settings
        engine.routePads(to: index, kit: project.tracks[index].drumKit, pads: pads)
    }

    /// The bubble closed without Apply: back to the saved sound.
    func endPadPreview() {
        routePadsIfNeeded()
    }

    /// Apply: saves the pad's sound and re-renders the track's existing hits with it.
    func applyPadSettings(track index: Int, pad: Int, _ settings: PadSettings) {
        guard canEditDrums, project.tracks[index].isDrums, project.tracks[index].padSettings.indices.contains(pad),
              project.tracks[index].padSettings[pad] != settings else {
            routePadsIfNeeded()
            return
        }
        checkpoint("\(project.tracks[index].drumKit.padNames[pad]) Sound", audio: true)
        project.tracks[index].padSettings[pad] = settings
        routePadsIfNeeded()
        scheduleSave()
        if !project.tracks[index].drumHits.isEmpty { renderDrums(index) }
    }

    func revertPad(track index: Int, pad: Int) {
        applyPadSettings(track: index, pad: pad, .default)
    }

    // MARK: Quantize

    /// Q: snaps the drum track to the grid at the current tempo, or back to as played.
    func toggleQuantize(_ index: Int) {
        guard canEditDrums, project.tracks[index].isDrums else { return }
        var q = project.tracks[index].quantize
        if q.enabled {
            q.enabled = false
        } else {
            q = QuantizeSettings(enabled: true, division: q.division, bpm: project.metronome.bpm, beatUnit: project.metronome.beatUnit, strength: q.strength)
        }
        setQuantize(index, q, label: q.enabled ? "Quantize" : "Quantize Off")
    }

    /// Picks the grid (press and hold Q); turns quantize on at the current
    /// tempo. If it's already on it keeps its own, or the drums would drift
    /// away from what was played along with them.
    func setQuantizeDivision(_ index: Int, _ division: QuantizeDivision) {
        guard canEditDrums, project.tracks[index].isDrums else { return }
        var q = project.tracks[index].quantize
        if q.enabled {
            q.division = division
        } else {
            q = QuantizeSettings(enabled: true, division: division, bpm: project.metronome.bpm, beatUnit: project.metronome.beatUnit, strength: q.strength)
        }
        setQuantize(index, q, label: "Quantize \(division.label)")
    }

    /// How far hits move toward the grid (100% snaps exactly; less keeps feel).
    func setQuantizeStrength(_ index: Int, _ strength: Double) {
        guard canEditDrums, project.tracks[index].isDrums else { return }
        var q = project.tracks[index].quantize
        if !q.enabled {
            q = QuantizeSettings(enabled: true, division: q.division, bpm: project.metronome.bpm, beatUnit: project.metronome.beatUnit)
        }
        q.strength = strength
        setQuantize(index, q, label: "Quantize Strength")
    }

    private func setQuantize(_ index: Int, _ q: QuantizeSettings, label: String) {
        guard project.tracks[index].quantize != q else { return }
        checkpoint(label, audio: true)
        project.tracks[index].quantize = q
        scheduleSave()
        if q.enabled, settings.firstTime(.quantize) {
            let hasHits = !project.tracks[index].drumHits.isEmpty
            showNote("\(hasHits ? "\(project.tracks[index].name) snapped" : "Hits will snap") to the beat (\(q.division.label)). Hold Q for more.")
        }
        if !project.tracks[index].drumHits.isEmpty { renderDrums(index) }
    }

    // MARK: Simple / Full mode

    var isSimple: Bool { project.mode == .simple }

    // MARK: Waveform zoom

    /// Full mode: how far the waveforms are zoomed (pinch the tracks). 1 is
    /// the standard scale; Simple mode always uses it.
    var waveformZoom: Double = 1
    static let zoomRange: ClosedRange<Double> = 0.25...4
    var effectiveZoom: Double { isSimple ? 1 : waveformZoom }
    /// A pinch is in progress, so a one-finger scrub doesn't fight it.
    @ObservationIgnored var isZooming = false

    /// VoiceOver zoom, and anything else that steps instead of pinching.
    func stepZoom(in zoomIn: Bool) {
        let z = waveformZoom * (zoomIn ? 1.5 : 1 / 1.5)
        waveformZoom = min(max(z, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }

    /// Full mode adds the mixer, mute/solo, metronome, quantize and every drum kit.
    func switchToFullMode() {
        guard isSimple, !isRecording else { return }
        checkpoint("Full Mode")
        project.mode = .full
        scheduleSave()
    }

    /// Switching to Simple would turn off settings it hides (asks first).
    var simpleModeResetsSettings: Bool { project.usesFullModeFeatures }

    /// Simple mode has no drums: tracks with drum takes have to go first.
    var simpleModeBlockedByDrums: Bool { !project.drumTracksWithTakes.isEmpty }

    /// To Simple. Anything Simple mode hides is reset first so no hidden setting
    /// keeps changing the sound; it's one undo step.
    func switchToSimpleMode() {
        guard !isSimple, !isRecording, !isSaving, !simpleModeBlockedByDrums else { return }
        stopClickPreview()
        checkpoint("Simple Mode")
        mixMode = false
        if isPlaying { pause() }
        project.resetFullModeFeatures()
        project.mode = .simple
        // Arm an audio track (an empty drum track just became one).
        if !project.visibleLanes.contains(armedTrack) { armedTrack = project.visibleLanes.first ?? 0 }
        applyAll()
        scheduleSave()
    }

    // MARK: Undo / redo

    /// Records the project before a change. See `UndoHistory`.
    private func checkpoint(_ label: String, key: String? = nil, audio: Bool = false, takeStart: Double? = nil) {
        history.checkpoint(project, label: label, key: key, audio: audio, takeStart: takeStart)
        refreshUndoState()
    }

    private func refreshUndoState() {
        canUndo = history.canUndo
        canRedo = history.canRedo
        undoLabel = history.undoLabel
        redoLabel = history.redoLabel
    }

    /// The change the last checkpoint was for didn't happen.
    private func takeBackCheckpoint() {
        history.discardLastCheckpoint()
        refreshUndoState()
    }

    /// Undo and redo wait for recording, saving and Cleanup renders to finish.
    var isUndoBlocked: Bool { isRecording || isSaving || isStartingRecording || !cleanupProgress.isEmpty }

    func undo() {
        guard !isUndoBlocked, history.canUndo else { return }
        guard let step = history.undo(current: project) else {
            errorMessage = "That couldn't be undone. Check that this iPhone has free storage, then try again."
            return
        }
        // To do a take over, back to where it began, not to where it stopped.
        if !isPlaying, let start = step.takeStart {
            playhead = start
            playFromStartNext = false
        }
        restore(step)
        showNote("Undid \(step.label)")
    }

    func redo() {
        guard !isUndoBlocked, history.canRedo else { return }
        guard let step = history.redo(current: project) else {
            errorMessage = "That couldn't be redone. Check that this iPhone has free storage, then try again."
            return
        }
        restore(step)
        showNote("Redid \(step.label)")
    }

    private func restore(_ step: UndoHistory.Step) {
        stopClickPreview()
        padRenderTask?.cancel()
        tempoRestartTask?.cancel()
        var restored = step.project
        // Undo never pulls a binned project back out of Deleted Projects.
        restored.deletedAt = project.deletedAt
        // Going back is a new edit, not the old version again. When audio came
        // back that may be all that changed, which saving can't see by itself.
        restored.updatedAt = project.updatedAt
        if step.files != nil { restored.markEdited() }
        project = restored
        leftovers.formUnion(step.leftovers)
        // Simple Mode has no Mixing (and no button to leave it with).
        if isSimple { mixMode = false }
        refreshUndoState()
        afterTrackBinChange()
        renderMissingAudio()
    }

    // MARK: Track bin

    /// Moves a track to the project's Deleted Tracks (after the user confirms).
    func deleteTrack(_ index: Int) {
        guard canEditTracks else { return }
        checkpoint("Delete Track", audio: true)
        cleanupJobs[index]?.cancel()
        takeGeneration[index] += 1
        drumRenderGeneration[index] += 1
        do {
            try store.binTrack(&project, index: index)
        } catch {
            takeBackCheckpoint()
            errorMessage = "The track couldn't be deleted. Check that this iPhone has free storage, then try again."
            return
        }
        afterTrackBinChange()
    }

    /// Puts a deleted track back into a free lane.
    func recoverTrack(_ id: UUID) {
        guard canEditTracks else { return }
        if isSimple, project.deletedTracks.first(where: { $0.id == id })?.track.isDrums == true {
            errorMessage = "Drum tracks are only in Full Mode. Turn off Simple Mode in the ⋯ menu to recover this one."
            return
        }
        guard project.freeSlotForRecovery() != nil else {
            errorMessage = "All four tracks are in use. Delete a track first, then recover this one."
            return
        }
        checkpoint("Recover Track", audio: true)
        do {
            let slot = try store.recoverTrack(&project, id: id)
            takeGeneration[slot] += 1
            drumRenderGeneration[slot] += 1
            // Deleted in Full Mode, it can bring back a mute, solo or effect
            // that Simple Mode has no control for.
            if isSimple { project.resetFullModeFeatures() }
            afterTrackBinChange()
            armedTrack = slot
            routePadsIfNeeded()
            renderMissingAudio()
        } catch ProjectStore.TrackBinError.noFreeLane {
            takeBackCheckpoint()
            errorMessage = "All four tracks are in use. Delete a track first, then recover this one."
        } catch {
            takeBackCheckpoint()
            errorMessage = "The track couldn't be recovered. Check that this iPhone has free storage, then try again."
        }
    }

    func deleteTrackPermanently(_ id: UUID) {
        guard canEditTracks else { return }
        checkpoint("Delete Track Permanently", audio: true)
        store.deleteTrackPermanently(&project, id: id)
        saveNow()
    }

    private func afterTrackBinChange() {
        let wasPlaying = isPlaying
        if wasPlaying { playhead = engine.pause() }
        saveNow()
        engine.load(project: project, store: store)
        applyAll()
        loadPeaks()
        if !project.visibleLanes.contains(armedTrack) {
            armedTrack = project.visibleLanes.first(where: { project.tracks[$0].isUnused }) ?? project.visibleLanes.last ?? 0
        }
        routePadsIfNeeded()
        playhead = min(playhead, project.durationSeconds)
        if wasPlaying {
            playFromPlayhead()
        } else {
            engine.seek(to: playhead)
            syncClock()
        }
    }

    func rename(track index: Int, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let newName = trimmed.isEmpty ? "Track \(index + 1)" : trimmed
        guard newName != project.tracks[index].name else { return }
        checkpoint("Rename Track")
        project.tracks[index].name = newName
        scheduleSave()
    }

    func renameProject(to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != project.name else { return }
        checkpoint("Rename Project")
        project.name = trimmed
        scheduleSave()
    }

    func toggleMute(_ index: Int) {
        checkpoint(project.tracks[index].mute ? "Mute Off" : "Mute")
        project.tracks[index].mute.toggle()
        applyAll()
        scheduleSave()
        // The first time, say what the letter stands for.
        if project.tracks[index].mute, settings.firstTime(.mute) { showNote("\(project.tracks[index].name) muted") }
    }

    func toggleSolo(_ index: Int) {
        checkpoint(project.tracks[index].solo ? "Solo Off" : "Solo")
        project.tracks[index].solo.toggle()
        applyAll()
        scheduleSave()
        let playing = project.tracks.filter { project.isAudible($0.index) }
        if playing.count == 1, playing[0].index == index, project.tracks[index].solo, settings.firstTime(.solo) {
            showNote("Only \(playing[0].name) is playing")
        }
    }

    /// Generic slider edit. Moving a macro hands control back from any
    /// Developer Mode override of the same section.
    func update(track index: Int, label: String = "Mix Change", key: String? = nil, _ change: (inout Track) -> Void) {
        checkpoint(label, key: key ?? "\(label)-\(index)")
        change(&project.tracks[index])
        engine.chains[index].apply(project.tracks[index], audible: project.isAudible(index), warmthEnabled: warmthActive)
        scheduleSave()
    }

    func setVolume(_ index: Int, _ value: Double) { update(track: index, label: "Volume") { $0.volume = value } }

    func setEQ(_ index: Int, low: Double? = nil, mid: Double? = nil, high: Double? = nil) {
        update(track: index, label: low != nil ? "Low Tone" : (mid != nil ? "Mid Tone" : "High Tone")) { t in
            // Only the band that moved follows its slider again.
            if let low { t.eqLow = low; t.resetEQBand(0) }
            if let mid { t.eqMid = mid; t.resetEQBand(1) }
            if let high { t.eqHigh = high; t.resetEQBand(2) }
        }
    }

    /// Developer Mode set this Tone band (0 Low, 1 Mid, 2 High) to something
    /// other than its slider.
    func isEQBandCustom(_ index: Int, band: Int) -> Bool { project.tracks[index].isEQBandCustom(band) }

    func setCompressor(_ index: Int, _ value: Double) {
        update(track: index, label: "Compressor") { t in
            t.compressor = value
            t.devOverrides?.compressor = nil
            t.devOverrides = t.devOverrides.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    func setSpace(_ index: Int, _ value: Double) {
        update(track: index, label: "Space") { t in
            t.space = value
            t.devOverrides?.reverb = nil
            t.devOverrides = t.devOverrides.flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    func setWarmth(_ index: Int, _ value: Double) { update(track: index, label: "Warmth") { $0.warmth = value } }

    /// The on/off button under M/S. Off remembers the level for next time.
    func toggleCleanup(_ index: Int) {
        let track = project.tracks[index]
        guard !track.isDrums else { return }
        if track.isCleanupOn {
            update(track: index, label: "Clean Up Off", key: UUID().uuidString) { t in
                t.cleanupLevel = t.cleanup
                t.cleanup = 0
            }
        } else {
            setCleanup(index, track.cleanupLevel > 0 ? track.cleanupLevel : Track.defaultCleanupLevel)
        }
    }

    /// Moving Cleanup above zero renders the cleaned copy if it doesn't exist yet.
    func setCleanup(_ index: Int, _ value: Double) {
        update(track: index, label: "Clean Up") { t in
            t.cleanup = value
            if value > 0 { t.cleanupLevel = value }
        }
        if needsCleanUp(index) { runCleanup(index) }
    }

    func setMasterVolume(_ value: Double) {
        checkpoint("Master Volume", key: "master")
        project.masterVolume = value
        engine.master.apply(masterVolume: value)
        scheduleSave()
    }

    // Developer Mode exploded values

    func editDevParams(_ index: Int, _ change: (inout DevParams, Track) -> Void) {
        update(track: index, label: "Advanced Control") { t in
            var params = t.devOverrides ?? DevParams()
            change(&params, t)
            t.devOverrides = params.isEmpty ? nil : params
        }
    }

    func resetDevOverrides(_ index: Int) {
        update(track: index, label: "Reset to Mixing Sliders", key: UUID().uuidString) { $0.devOverrides = nil }
    }

    func setMetronome(_ change: (inout MetronomeSettings) -> Void) {
        let before = project.metronome
        var proposed = before
        change(&proposed)
        guard proposed != before else { return }
        checkpoint("Metronome", key: "metronome")
        project.metronome = proposed
        let after = project.metronome
        scheduleSave()
        // Turning the metronome on starts it ticking right away (heard in
        // Click, lights only in Silent); Off stops it.
        // Turned on during a song or a take, it stops with that.
        if after.enabled && !before.enabled { clickWanted = !isPlaying && !isRecording && !isStartingRecording }
        if !after.enabled { clickWanted = false }
        if isPreviewingClick {
            if !after.enabled {
                stopClickPreview()
            } else {
                engine.metronome.update(settings: previewSettings)
            }
            return
        }
        if !isPlaying && !isRecording {
            resumeClickIfWanted()
            return
        }
        // While playing or recording, nothing restarts: changes apply live.
        guard isPlaying || isRecording else { return }
        if before.enabled && after.enabled, let live = metronomeIfEnabled {
            // Tempo, time signature, volume, Click <-> Silent: the beat carries on
            // from where it is, just faster or slower.
            engine.metronome.update(settings: live)
        } else if let live = metronomeIfEnabled {
            // Switched on after pressing play or record: joins in on the beat.
            engine.startClickLive(settings: live)
        } else {
            engine.stopClick()
        }
    }

    /// Beat lines for the waveforms while the metronome is on (Click or Silent).
    var beatGrid: BeatGrid? {
        guard !isSimple, project.metronome.enabled else { return nil }
        let m = project.metronome
        // While the click runs, follow its (possibly moved) grid; otherwise the
        // grid the next play will start on.
        let a = (isPlaying || isRecording) ? beatAnchor : (seconds: 0, beat: 0)
        return BeatGrid(bpm: m.bpm, beatsPerBar: m.beatsPerBar, anchorSeconds: a.seconds, anchorBeat: a.beat)
    }

    /// Where the click's beat grid is anchored (moves when the tempo changes
    /// while it plays), for the beat lights.
    var beatAnchor: (seconds: Double, beat: Double) {
        (Double(engine.metronome.anchorFrame) / EngineFormat.sampleRate, engine.metronome.anchorBeat)
    }

    // MARK: Free-running click

    /// Turning the metronome on while nothing plays starts it keeping time on
    /// its own, on the song's beat grid from the playhead, so play or record
    /// take over seamlessly. Once the song plays, the click stops with it.
    @ObservationIgnored private var clickWanted = false

    /// Silent runs the same click at zero volume, so the lights keep time.
    private var previewSettings: MetronomeSettings {
        var s = project.metronome
        if s.mode == .visual { s.volume = 0 }
        s.countInBars = 0
        return s
    }

    /// Starts the free-running click if the metronome is on and nothing plays.
    private func resumeClickIfWanted() {
        guard clickWanted, !isSimple, project.metronome.enabled, !isPreviewingClick else { return }
        startClickPreview()
    }

    private func startClickPreview() {
        guard !isPlaying, !isRecording, !isSaving, !isCalibrating, !isClosed else { return }
        do {
            let from = playhead
            let firstClickHost = try engine.startClickPreview(settings: previewSettings, fromSeconds: from)
            let nowHost = AVAudioTime.seconds(forHostTime: mach_absolute_time())
            previewClock = PlayheadClock(seconds: from, date: Date().addingTimeInterval(firstClickHost - nowHost), running: true)
            isPreviewingClick = true
        } catch {
            errorMessage = "The click couldn't start. Another app or a call may be using the sound. End it, then turn the metronome on again."
        }
    }

    func stopClickPreview() {
        guard isPreviewingClick else { return }
        engine.stopClickPreview()
        scheduleIdle()
        isPreviewingClick = false
        previewClock = PlayheadClock(seconds: 0, date: Date(), running: false)
    }

    /// The metronome is on but not ticking, because it stopped with the song.
    var isClickResting: Bool {
        !isSimple && project.metronome.enabled && !isPreviewingClick && !isPlaying && !isRecording && !isStartingRecording
    }

    /// Tap the metronome: On → visual-only → Off. While it's resting, a tap
    /// starts it ticking again instead.
    func cycleMetronomeMode() {
        guard !isClickResting else {
            clickWanted = true
            resumeClickIfWanted()
            return
        }
        setMetronome { $0.mode = $0.mode.next }
    }

    /// Tap the time signature: 4/4 → 3/4 → 2/4.
    func cycleTimeSignature() {
        setMetronome { $0.timeSignature = $0.timeSignature.nextQuick }
    }

    func setTimeSignature(_ signature: TimeSignature) {
        setMetronome { $0.timeSignature = signature }
    }

    /// Arrow taps move by the project's tempo step; holding moves by 1 BPM.
    func nudgeTempo(_ direction: Int, fine: Bool) {
        let delta = Double(direction) * (fine ? 1 : project.metronome.tempoStep)
        setMetronome { $0.nudgeTempo(by: delta) }
    }

    /// What the engine plays: nothing when off; a silent click when visual-only,
    /// so the count-in and beat grid behave exactly the same.
    private var metronomeIfEnabled: MetronomeSettings? {
        guard !isSimple, project.metronome.enabled else { return nil }
        var settings = project.metronome
        if settings.mode == .visual { settings.volume = 0 }
        return settings
    }

    private var warmthActive: Bool { settings.developerMode && settings.warmthEnabled }

    private func applyAll() {
        engine.apply(project: project, warmthEnabled: warmthActive)
        if !settings.developerMode {
            engine.master.apply(masterVolume: MacroCurves.volumeUnitySlider)
        }
    }

    // MARK: Cleanup

    /// `isEdit`: because of something the person just did.
    func runCleanup(_ index: Int, isEdit: Bool = true) {
        guard let name = project.tracks[index].audioFileName else { return }
        if isEdit { catchingUp.remove(index) } else { catchingUp.insert(index) }
        guard cleanupProgress[index] == nil else { return }
        let input = store.fileURL(name, in: project.id)
        let output = store.cleanedURL(project: project.id, track: index)
        let projectID = project.id
        let generation = takeGeneration[index]
        cleanupProgress[index] = 0
        let job = ProgressBox()
        cleanupJobs[index] = job
        Task {
            let poll = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    // Cancelled once the render is done: writing the progress
                    // again would leave the track "Cleaning…" for good.
                    guard !Task.isCancelled else { return }
                    self?.cleanupProgress[index] = job.value
                }
            }
            let outcome = await offMain(qos: .userInitiated) { () -> Error? in
                do {
                    try CleanupEngine.render(
                        input: input,
                        output: output,
                        progress: { job.value = $0 },
                        isCancelled: { job.isCancelled }
                    )
                    return nil
                } catch {
                    return error
                }
            }
            poll.cancel()
            self.didCleanup(index: index, projectID: projectID, generation: generation, error: outcome)
        }
    }

    private func didCleanup(index: Int, projectID: UUID, generation: Int, error: Error?) {
        cleanupProgress[index] = nil
        cleanupJobs[index] = nil
        let isEdit = catchingUp.remove(index) == nil
        defer { checkWaitingUpdate() }
        guard !isClosed, projectID == project.id else { return }
        guard generation == takeGeneration[index] else {
            // The track was re-recorded while this render ran: render the new take instead.
            if error == nil {
                try? FileManager.default.removeItem(at: store.cleanedURL(project: project.id, track: index))
            }
            if needsCleanUp(index) { runCleanup(index, isEdit: isEdit) }
            return
        }
        if let error {
            if !(error is CleanupPipeline.Failure) {
                errorMessage = "Clean Up failed. To try again, turn it off and back on."
            }
            return
        }
        project.tracks[index].cleanedFileName = ProjectStore.cleanedFileName(track: index)
        if !isEdit {
            // Nobody changed anything: opening a project mustn't make it look
            // newer than a take another device has recorded into it.
            lastSaved.tracks[index].cleanedFileName = project.tracks[index].cleanedFileName
            openedAs.tracks[index].cleanedFileName = project.tracks[index].cleanedFileName
        }
        saveNow(evenIfUnchanged: !isEdit)
        if isRecording || isStartingRecording {
            // Loading it now would turn this track down, or off, for whoever is
            // playing along with it.
            reloadIsWaiting = true
        } else {
            reloadAudio()
        }
    }

    // MARK: Export

    enum ExportKind: Sendable {
        case mix
        case track(Int)
        case allTracks
    }

    @ObservationIgnored private var exportJob: ProgressBox?

    func export(_ kind: ExportKind) {
        guard exportProgress == nil else { return }
        if isPlaying { pause() }
        let job = ProgressBox()
        exportJob = job
        exportError = nil
        // If the share sheet never opened for the last export, it can for this one.
        exportedURLs = []
        exportProgress = 0
        Task { await runExport(kind, job: job) }
    }

    /// Stops the export that's running and deletes what it had written.
    func cancelExport() {
        exportJob?.cancel()
    }

    private func runExport(_ kind: ExportKind, job: ProgressBox) async {
        let uncleaned = await finishPendingWork(before: kind, job: job)
        exportStatus = nil
        defer {
            exportProgress = nil
            exportJob = nil
        }
        guard !job.isCancelled, !isClosed else { return }
        exportProgress = 0
        // With Developer Mode off, playback runs the master at unity; the
        // export has to match what was heard.
        var heard = self.project
        if !settings.developerMode { heard.masterVolume = MacroCurves.volumeUnitySlider }
        let project = heard
        let store = self.store
        let options = settings.exportOptions
        let warmth = warmthActive
        let poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                // Cancelled once the export is done: writing the progress
                // again would leave the sheet on "Exporting…" for good.
                guard !Task.isCancelled else { return }
                self?.exportProgress = job.value
            }
        }
        let result = await offMain(qos: .userInitiated) { () -> Result<[URL], Error> in
            do {
                let report: @Sendable (Double) -> Void = { job.value = $0 }
                let isCancelled: @Sendable () -> Bool = { job.isCancelled }
                switch kind {
                case .mix:
                    return .success([try Exporter.exportMix(project: project, store: store, options: options, warmthEnabled: warmth, progress: report, isCancelled: isCancelled)])
                case .track(let i):
                    return .success([try Exporter.exportTrack(i, project: project, store: store, options: options, warmthEnabled: warmth, progress: report, isCancelled: isCancelled)])
                case .allTracks:
                    return .success(try Exporter.exportAllTracks(project: project, store: store, options: options, warmthEnabled: warmth, progress: report, isCancelled: isCancelled))
                }
            } catch {
                return .failure(error)
            }
        }
        poll.cancel()
        switch result {
        case .success(let urls):
            // Cancelled just as it finished: still cancelled.
            guard !job.isCancelled else {
                urls.forEach { Exporter.discard($0) }
                return
            }
            if !uncleaned.isEmpty {
                let names = ListFormatter.localizedString(byJoining: uncleaned)
                exportError = "Clean Up didn't work on \(names), so the export has the original sound there. To try again, turn Clean Up off and back on."
            }
            exportedURLs = urls
        case .failure(let error):
            guard !job.isCancelled else { return }
            exportError = (error as? ExportError ?? .renderFailed).localizedDescription
        }
    }

    /// The export has to sound like the app will once everything is done, so it
    /// first waits for a take that's still being saved and for Clean Up. A
    /// track with Clean Up on that was never cleaned (its last try failed, or
    /// the app was closed) gets it now. Returns the names of the tracks that
    /// couldn't be cleaned; those are exported as recorded.
    private func finishPendingWork(before kind: ExportKind, job: ProgressBox) async -> [String] {
        var errorBefore: String?
        var tried: Set<Int> = []
        while !job.isCancelled, !isClosed {
            if isSaving {
                exportStatus = "Saving…"
            } else {
                let waiting = tracksInExport(kind).filter { needsCleanUp($0) }
                // Not earlier: a take that was still being saved can have left
                // a message of its own.
                if tried.isEmpty { errorBefore = errorMessage }
                for i in waiting where cleanupProgress[i] == nil && !tried.contains(i) { runCleanup(i, isEdit: false) }
                let running = waiting.filter { cleanupProgress[$0] != nil }
                if running.isEmpty {
                    // Clean Up's own message would only show once the export
                    // screen is closed; the export says it instead.
                    if !waiting.isEmpty { errorMessage = errorBefore }
                    return waiting.map { project.tracks[$0].name }
                }
                tried.formUnion(running)
                exportStatus = "Finishing Clean Up…"
                exportProgress = running.compactMap { cleanupProgress[$0] }.min() ?? 0
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return []
    }

    /// Tracks that will be heard in an export.
    private func tracksInExport(_ kind: ExportKind) -> [Int] {
        switch kind {
        case .mix: return project.tracks.indices.filter { project.isAudible($0) }
        case .track(let i): return [i]
        case .allTracks: return Array(project.tracks.indices)
        }
    }

    /// Clean Up is on, but there is no cleaned copy to play.
    private func needsCleanUp(_ index: Int) -> Bool {
        let track = project.tracks[index]
        guard track.isCleanupOn, !track.isDrums, !track.isEmpty else { return false }
        guard let cleaned = track.cleanedFileName else { return true }
        return !FileManager.default.fileExists(atPath: store.fileURL(cleaned, in: project.id).path)
    }

    // MARK: Latency calibration (Developer Mode)

    private(set) var isCalibrating = false

    func calibrateLatency() async -> String {
        guard !isRecording, !isStartingRecording, !isCalibrating, !isClosed else { return "" }
        guard !isSaving else { return "The last take is still being saved. Try again in a moment." }
        // From here on play and record wait: they would stop the clicks.
        isCalibrating = true
        defer {
            isCalibrating = false
            engine.seek(to: playhead)
            resumeClickIfWanted()
            // Lets go of the microphone after a while, also when it didn't work.
            scheduleIdle()
        }
        stopClickPreview()
        if isPlaying { pause() }
        guard await AudioSessionManager.shared.requestPermission() else {
            showPermissionDenied = true
            return "Microphone access is off."
        }
        let route = AudioSessionManager.shared.currentRoute
        let scratch = store.directory(for: project.id).appendingPathComponent(".calibration.caf")
        do {
            try engine.startIfNeeded()
            let seconds = try await LatencyCalibrator.run(engine: engine, scratchURL: scratch, route: route)
            settings.latency.measured[route] = seconds
            return String(format: "%@: %.1f ms", route.displayName, seconds * 1000)
        } catch let failure as LatencyCalibrator.Failure {
            return failure.localizedDescription
        } catch {
            return Self.microphoneProblem
        }
    }

    var currentRoute: AudioRouteKind { AudioSessionManager.shared.currentRoute }
    var estimatedLatencyMs: Double { engine.estimatedLatency * 1000 }

    // MARK: Persistence

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// What was last written, so opening and closing a project without
    /// changing anything doesn't make it look newer (which would win over an
    /// edit made on another device).
    @ObservationIgnored private var lastSaved: Project

    /// The project as this screen first showed it. If that's still what it is,
    /// a newer version from another device can take its place.
    @ObservationIgnored private var openedAs: Project

    /// False if it couldn't be written. `evenIfUnchanged`: there's something to
    /// write that is no edit.
    @discardableResult
    func saveNow(evenIfUnchanged: Bool = false) -> Bool {
        saveTask?.cancel()
        // What's on screen is from before the take that is still being saved:
        // writing it would undo that.
        guard !isWaitingForEarlierSave else { return false }
        // A late save (e.g. a Cleanup render finishing) must not pull a binned project back out.
        if let onDisk = try? store.load(id: project.id), onDisk.deletedAt != nil {
            project.deletedAt = onDisk.deletedAt
        }
        if project.updatedAt > lastSaved.updatedAt {
            // Already marked as edited (a new take changes audio, not always the project).
        } else if Self.sameContent(project, lastSaved) {
            // At most the playhead moved: keep it without counting as an edit.
            guard evenIfUnchanged || project.playheadSeconds != lastSaved.playheadSeconds else {
                clearSavedTakes()
                return true
            }
            project.updatedAt = lastSaved.updatedAt
        } else {
            project.markEdited()
        }
        do {
            try store.save(project)
            lastSaved = project
            clearSavedTakes()
            return true
        } catch {
            errorMessage = "Your last changes couldn't be saved. Check that this iPhone has free storage. They're saved along with your next change."
            return false
        }
    }

    /// The saved project has these takes, so their recovery copies can go. So
    /// can audio it no longer uses.
    private func clearSavedTakes() {
        takesToClear.forEach { store.clear($0, project: project.id) }
        takesToClear = []
        drumTakesToClear.forEach { clearDrumTake($0) }
        drumTakesToClear = []
        // Not a lane's file while a take or a render is being written: it may
        // be that very file, before the project lists it.
        let isWriting = saveJobs > 0 || !cleanupProgress.isEmpty
        let unused = isWriting ? leftovers.filter { $0.hasPrefix("deleted-") } : leftovers
        leftovers.subtract(unused)
        for name in unused.subtracting(project.syncedAudioNames) {
            try? FileManager.default.removeItem(at: store.fileURL(name, in: project.id))
        }
    }

    private static func sameContent(_ a: Project, _ b: Project) -> Bool {
        var a = a, b = b
        a.playheadSeconds = 0
        b.playheadSeconds = 0
        a.updatedAt = .distantPast
        b.updatedAt = .distantPast
        return a == b
    }

    private func loadPeaks() {
        for track in project.tracks {
            guard let name = track.audioFileName else {
                peaks[track.index] = []
                continue
            }
            let cache = store.peaksURL(project: project.id, track: track.index)
            if let cached = try? PeakGenerator.read(from: cache), !cached.isEmpty {
                peaks[track.index] = cached
            } else if let computed = try? PeakGenerator.peaks(ofFileAt: store.fileURL(name, in: project.id)) {
                peaks[track.index] = computed
                try? PeakGenerator.write(computed, to: cache)
            }
        }
    }
}

// MARK: Updates from another device

extension ProjectViewModel: OpenProjectSyncDelegate {
    var canAcceptRemoteUpdate: Bool {
        !isClosed && !isEdited && !isPlaying && !isRecording && !isStartingRecording && !isSaving
            && !isCalibrating && cleanupProgress.isEmpty && exportProgress == nil && recordOverQuestion == nil
    }

    /// Changed since it was opened (moving the playhead doesn't count).
    private var isEdited: Bool {
        project.updatedAt > openedAs.updatedAt || !Self.sameContent(project, openedAs)
    }

    func remoteUpdateApplied() {
        updateIsWaiting = false
        newerVersionWaiting = false
        guard !isClosed, let fresh = try? store.load(id: project.id) else { return }
        show(fresh)
        openedAs = project
        showNote("Updated from your other device")
        renderMissingAudio()
    }

    func remoteUpdateWaiting() {
        updateIsWaiting = true
        checkWaitingUpdate()
    }

    /// "Keep This One": this version becomes the newest edit, even if this
    /// device's clock is behind the other one's, and replaces it in iCloud.
    func keepThisVersion() {
        let other = CloudSync.shared.waitingUpdateDate(project.id) ?? .distantPast
        project.markEdited(now: max(Date(), other.addingTimeInterval(0.001)))
        guard saveNow() else { return }
        CloudSync.shared.keepOurs(project.id)
    }

    /// Takes over a waiting version once nothing is going on, or asks which to
    /// keep if this one was changed. Called whenever something finishes.
    private func checkWaitingUpdate() {
        guard updateIsWaiting else { return }
        // Not from inside whatever just finished.
        Task { [weak self] in
            guard let self, self.updateIsWaiting, !self.isClosed, self.canEditTracks, self.errorMessage == nil else { return }
            if self.isEdited {
                self.updateIsWaiting = false
                self.newerVersionWaiting = true
            } else if self.canAcceptRemoteUpdate {
                self.updateIsWaiting = false
                try? CloudSync.shared.applyWaitingUpdate(self.project.id)
            }
        }
    }
}

/// Runs blocking work (file I/O, offline rendering) on a GCD queue instead of
/// Swift's cooperative thread pool. That pool has about one thread per core:
/// a couple of long blocking jobs (Clean Up renders, a splice) could occupy all
/// of it, and every other background job, an export included, then waited
/// behind them. On a phone that looked like Export hanging on "Exporting…".
func offMain<T: Sendable>(qos: DispatchQoS.QoSClass = .userInitiated, _ work: @escaping @Sendable () -> T) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: qos).async { continuation.resume(returning: work()) }
    }
}

/// Progress and cancellation shared between a background job and the UI.
final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Double = 0
    private var _cancelled = false

    var value: Double {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }

    var isCancelled: Bool { lock.withLock { _cancelled } }

    func cancel() { lock.withLock { _cancelled = true } }
}

/// Whether an attempt to take the playback out of a take would count if the app
/// ended now. `write` puts that on disk, only when it changes.
final class RemovalAttempt: @unchecked Sendable {
    private let lock = NSLock()
    private let write: (Bool) -> Void
    private var counts = false

    init(write: @escaping (Bool) -> Void) { self.write = write }

    /// From any thread.
    func setCounts(_ new: Bool) {
        lock.withLock {
            guard new != counts else { return }
            counts = new
            write(new)
        }
    }
}

/// Whether the app is in the background, for work on other threads.
final class BackgroundState: @unchecked Sendable {
    static let shared = BackgroundState()
    private let lock = NSLock()
    private var value = false

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in self?.set(true) }
        center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [weak self] _ in self?.set(false) }
    }

    var isInBackground: Bool { lock.withLock { value } }

    private func set(_ new: Bool) { lock.withLock { value = new } }

    /// For when it's first asked in the background already.
    @MainActor func update() { set(UIApplication.shared.applicationState == .background) }
}
