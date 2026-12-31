import XCTest
import AVFoundation
import FourTrackCore
@testable import FourTrack

/// Undo, drums, Clean Up and the mixer. None of these need a microphone: they
/// play drums, or start from files on disk.
@MainActor
final class ProjectEditingTests: XCTestCase {
    private var root: URL!
    private var store: ProjectStore!
    private var settings: AppSettings!
    private var suite: String!
    private var open: [ProjectViewModel] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("editing-\(UUID().uuidString)")
        store = try ProjectStore(rootURL: root)
        suite = "project-editing-\(UUID().uuidString)"
        settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    override func tearDown() async throws {
        open.forEach { $0.close() }
        open = []
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    /// A Full Mode project on screen. Its first tracks hold takes of these
    /// lengths; `change` can edit it before it's opened.
    private func openProject(takes: [Double] = [], lanes: Int? = nil, _ change: (inout Project) throws -> Void = { _ in }) throws -> ProjectViewModel {
        var project = try store.create(name: "Song", mode: .full)
        for (i, seconds) in takes.enumerated() {
            try writeTake([Float](repeating: 0.25, count: Int(seconds * 48_000)), to: i, of: &project)
        }
        project.visibleTrackCount = lanes ?? max(1, takes.count)
        try change(&project)
        store.refreshDurations(&project)
        try store.save(project)
        return try reopen(project.id)
    }

    private func writeTake(_ samples: [Float], to track: Int, of project: inout Project) throws {
        let writer = try CAFWriter(url: store.audioURL(project: project.id, track: track))
        try writer.write(samples)
        try writer.finish()
        project.tracks[track].audioFileName = ProjectStore.audioFileName(track: track)
    }

    /// Opens a project the way tapping it in the list does.
    private func reopen(_ id: UUID) throws -> ProjectViewModel {
        let model = ProjectViewModel(project: try store.load(id: id), store: store, settings: settings)
        model.freeBytesForTesting = 10_000_000_000
        open.append(model)
        model.activate()
        return model
    }

    private func makeDrums(_ project: inout Project, track: Int, hits: [Double]) {
        project.tracks[track].kind = .drums
        project.tracks[track].name = "Drums"
        project.tracks[track].drumHits = hits.map { DrumHit(time: $0, pad: 0) }
        project.tracks[track].drumRenderVersion = 0
    }

    private func onDisk(_ model: ProjectViewModel) throws -> Project { try store.load(id: model.project.id) }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func sleep(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    private func wait(_ seconds: Double = 20, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end { await sleep(0.01) }
    }

    private func saved(_ model: ProjectViewModel) async {
        await wait { !model.isSaving && model.cleanupProgress.isEmpty }
        XCTAssertFalse(model.isSaving, "still saving")
        XCTAssertTrue(model.cleanupProgress.isEmpty, "still cleaning up")
    }

    // MARK: Undo

    /// Undo of a mute mustn't take away a Clean Up that finished after it.
    func testUndoOfAnotherStepKeepsWhatFinishedMeanwhile() async throws {
        let model = try openProject(takes: [1])
        model.setCleanup(0, 1)
        XCTAssertNotNil(model.cleanupProgress[0])
        model.toggleMute(0)
        await saved(model)
        XCTAssertNotNil(model.project.tracks[0].cleanedFileName)
        model.undo()
        XCTAssertFalse(model.project.tracks[0].mute)
        XCTAssertNotNil(model.project.tracks[0].cleanedFileName, "Clean Up is on but wouldn't be heard")
        XCTAssertTrue(model.cleanupProgress.isEmpty, "nothing to clean up again")
    }

    /// The same for a take that was still being saved when a slider moved.
    func testUndoOfASliderKeepsATakeSavedAfterIt() async throws {
        var before = try store.create(name: "Song", mode: .full)
        before.visibleTrackCount = 1
        let history = UndoHistory(store: store, projectID: before.id)
        history.checkpoint(before, label: "Volume")
        var now = before
        now.tracks[0].volume = 0.2
        now.visibleTrackCount = 2
        now.tracks[1].audioFileName = ProjectStore.audioFileName(track: 1)
        now.tracks[1].durationSeconds = 3
        now.durationSeconds = 3
        let undone = try XCTUnwrap(history.undo(current: now)).project
        XCTAssertEqual(undone.tracks[0].volume, before.tracks[0].volume)
        XCTAssertEqual(undone.tracks[1].audioFileName, ProjectStore.audioFileName(track: 1))
        XCTAssertEqual(undone.durationSeconds, 3)
        XCTAssertTrue(undone.visibleLanes.contains(1), "a lane with audio is never hidden")
        let redone = try XCTUnwrap(history.redo(current: undone)).project
        XCTAssertEqual(redone.tracks[0].volume, 0.2)
        XCTAssertNotNil(redone.tracks[1].audioFileName)
    }

    /// A second take of the same length leaves the project itself as it was:
    /// only the audio is different. Going back is still an edit that other
    /// devices have to get, or they'd keep the take that was undone.
    func testUndoOfATakeCountsAsAnEdit() async throws {
        let first = try openProject(takes: [1]) { $0.tracks[0].lastRecordedRoute = .wired }
        let id = first.project.id
        let audio = store.audioURL(project: id, track: 0)
        first.close()
        let take = UUID()
        let recording = try CAFWriter(url: store.recordingTempURL(project: id, take: take))
        try recording.write([Float](repeating: 0.7, count: 48_000))
        try recording.finish()
        try store.savePendingRecording(PendingRecording(
            trackIndex: 0, insertFrame: 0, skipFrames: 0, frameLimit: nil, inputGainDB: 0, route: .wired,
            take: take, trackBefore: PendingRecording.TrackAudio(file: store.fingerprint(of: audio))
        ), project: id)
        let model = try reopen(id)
        await saved(model)
        XCTAssertEqual(model.undoLabel, "Recording")
        XCTAssertEqual(try CAFReader(url: audio).readAll()[at: 24_000], 0.7)
        let recorded = try onDisk(model).updatedAt
        model.undo()
        XCTAssertEqual(try CAFReader(url: audio).readAll()[at: 24_000], 0.25)
        XCTAssertGreaterThan(try onDisk(model).updatedAt, recorded)
    }

    /// The bin's copy of the audio goes again when a delete is undone: nothing
    /// refers to it any more, so nothing would ever remove it.
    func testUndoOfADeleteLeavesNoFileBehind() async throws {
        let model = try openProject(takes: [1])
        let folder = store.directory(for: model.project.id)
        func files() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") && $0.hasSuffix(".caf") }.sorted()
        }
        let before = try files()
        model.deleteTrack(0)
        XCTAssertNotEqual(try files(), before)
        model.undo()
        XCTAssertEqual(try files(), before)
        model.redo()
        let binned = try XCTUnwrap(model.project.deletedTracks.first?.track.audioFileName)
        XCTAssertTrue(exists(store.fileURL(binned, in: model.project.id)), "redo puts it back in the bin, with its audio")
    }

    /// The app can be killed right after an undo or redo, or the project can't
    /// be saved. The one on disk still has all of its audio then.
    func testUndoLeavesTheSavedProjectWholeUntilItIsSavedAgain() async throws {
        let model = try openProject(takes: [1])
        let id = model.project.id
        let folder = store.directory(for: id)
        let json = store.metadataURL(for: id)
        model.deleteTrack(0)
        for redoes in [false, true] {
            let listed = try onDisk(model).syncedAudioNames
            let good = try Data(contentsOf: json)
            try FileManager.default.removeItem(at: json)
            // A folder in its place: the project can't be written.
            try FileManager.default.createDirectory(at: json.appendingPathComponent("blocked"), withIntermediateDirectories: true)
            if redoes { model.redo() } else { model.undo() }
            XCTAssertNotNil(model.errorMessage, "it couldn't be saved")
            XCTAssertEqual(listed.count, 1)
            for name in listed { XCTAssertTrue(exists(store.fileURL(name, in: id)), name) }

            try FileManager.default.removeItem(at: json)
            try good.write(to: json)
            model.errorMessage = nil
            XCTAssertTrue(model.saveNow())
            let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { !$0.hasPrefix(".") && $0.hasSuffix(".caf") }
            XCTAssertEqual(Set(files), try onDisk(model).syncedAudioNames, "nothing is left behind")
            XCTAssertNotEqual(Set(files), listed)
        }
    }

    /// Without room to keep the audio there is now, undo does nothing at all.
    func testUndoThatCantKeepTheAudioChangesNothing() async throws {
        let model = try openProject(takes: [1])
        model.deleteTrack(0)
        let binned = try XCTUnwrap(model.project.deletedTracks.first?.track.audioFileName)
        let folder = store.directory(for: model.project.id).appendingPathComponent(".undo")
        let aside = root.appendingPathComponent("aside")
        try FileManager.default.moveItem(at: folder, to: aside)
        // A file where the folder should be: nothing can be copied there.
        try Data().write(to: folder)
        model.undo()
        XCTAssertEqual(model.errorMessage, "That couldn't be undone. Check that this iPhone has free storage, then try again.")
        XCTAssertNil(model.project.tracks[0].audioFileName)
        XCTAssertTrue(exists(store.fileURL(binned, in: model.project.id)))
        XCTAssertTrue(model.canUndo)

        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: aside, to: folder)
        model.undo()
        XCTAssertEqual(try CAFReader(url: store.audioURL(project: model.project.id, track: 0)).frameCount, 48_000)
    }

    /// If the audio before a change can't be kept, there's no way back past it:
    /// better no undo than one that deletes a take.
    func testAChangeWhoseAudioCantBeKeptStartsHistoryOver() async throws {
        let model = try openProject(takes: [1])
        model.toggleMute(0)
        XCTAssertTrue(model.canUndo)
        try Data().write(to: store.directory(for: model.project.id).appendingPathComponent(".undo"))
        model.deleteTrack(0)
        XCTAssertFalse(model.canUndo)
        XCTAssertEqual(model.project.deletedTracks.count, 1, "it can still be recovered from the bin")
    }

    /// Taking a step back because its change never happened leaves redo alone.
    func testACheckpointTakenBackKeepsRedo() async throws {
        let project = try store.create(name: "Song", mode: .full)
        let history = UndoHistory(store: store, projectID: project.id)
        history.checkpoint(project, label: "Mute")
        _ = history.undo(current: project)
        XCTAssertTrue(history.canRedo)
        history.checkpoint(project, label: "Recording", audio: true)
        XCTAssertFalse(history.canRedo)
        history.discardLastCheckpoint()
        XCTAssertEqual(history.redoLabel, "Mute")
        XCTAssertFalse(history.canUndo)
        history.checkpoint(project, label: "Solo")
        XCTAssertFalse(history.canRedo, "a change that did happen ends it")
    }

    func testUndoSaysWhatItDid() async throws {
        let model = try openProject(takes: [1])
        model.deleteTrack(0)
        model.undo()
        XCTAssertEqual(model.note?.text, "Undid Delete Track")
        model.redo()
        XCTAssertEqual(model.note?.text, "Redid Delete Track")
    }

    /// Simple Mode has no button to leave Mixing with.
    func testUndoingBackToSimpleModeLeavesMixing() async throws {
        let model = try openProject(takes: [1]) { $0.mode = .simple }
        model.switchToFullMode()
        model.mixMode = true
        model.undo()
        XCTAssertTrue(model.isSimple)
        XCTAssertFalse(model.mixMode)
    }

    // MARK: Drums

    /// The drums sound different after an update, so their audio is made again.
    /// Nobody edited the song: it mustn't look newer than what another device
    /// has recorded into it.
    func testNewDrumSoundsAreNoEdit() async throws {
        let edited = Date(timeIntervalSince1970: 1_700_000_000)
        let model = try openProject {
            self.makeDrums(&$0, track: 0, hits: [0.1, 2])
            try self.writeTake([0.5, 0.5], to: 0, of: &$0)
            $0.tracks[0].drumRenderVersion = DrumRenderer.version - 1
            // Two at once: either may finish while the other's audio is there
            // but not yet in the project.
            self.makeDrums(&$0, track: 1, hits: [0.1, 40])
            try self.writeTake([0.5, 0.5], to: 1, of: &$0)
            $0.tracks[1].drumRenderVersion = DrumRenderer.version - 1
            $0.updatedAt = edited
        }
        await saved(model)
        let now = try onDisk(model)
        XCTAssertEqual(now.tracks[0].drumRenderVersion, DrumRenderer.version)
        XCTAssertGreaterThan(now.tracks[0].durationSeconds, 2)
        XCTAssertEqual(now.tracks[1].drumRenderVersion, DrumRenderer.version)
        XCTAssertGreaterThan(now.tracks[1].durationSeconds, 40)
        // Later than the same song with the old sound on another device, or
        // both would keep replacing the other. But older than any real edit.
        XCTAssertGreaterThan(now.updatedAt, edited)
        XCTAssertLessThan(now.updatedAt.timeIntervalSince(edited), 0.01)
        XCTAssertTrue(model.canAcceptRemoteUpdate)

        // Hits that never got their audio are an edit.
        let unfinished = try openProject {
            self.makeDrums(&$0, track: 0, hits: [0.1, 2])
            $0.updatedAt = edited
        }
        await saved(unfinished)
        XCTAssertGreaterThan(try onDisk(unfinished).updatedAt, edited)
    }

    /// The app was killed during a drum take: what was played goes into its
    /// track, once, and can be undone.
    func testADrumTakeThatWasCutShortIsRecovered() async throws {
        let first = try openProject { self.makeDrums(&$0, track: 0, hits: [0.1, 5]) }
        await saved(first)
        first.close()
        var take = DrumTakeInProgress(on: first.project.tracks[0], from: 1)
        take.update(hits: [DrumHit(time: 1.5, pad: 2), DrumHit(time: 2, pad: 3)], until: 2.5)
        try store.saveDrumTake(take, project: first.project.id)

        let model = try reopen(first.project.id)
        XCTAssertEqual(model.project.tracks[0].drumHits.map(\.time), [0.1, 1.5, 2, 5])
        XCTAssertEqual(model.note?.text, "Recovered your last take")
        await saved(model)
        XCTAssertEqual(try onDisk(model).tracks[0].drumRenderVersion, DrumRenderer.version)
        await wait { !self.exists(self.store.drumTakeURL(take.id, project: first.project.id)) }
        XCTAssertTrue(store.waitingDrumTakes(project: first.project.id).isEmpty)
        model.undo()
        XCTAssertEqual(model.project.tracks[0].drumHits.map(\.time), [0.1, 5])
        model.close()

        // Its track has other hits now: the take gets one of its own.
        var changed = first.project.tracks[0]
        changed.drumHits = [DrumHit(time: 3, pad: 0)]
        var other = DrumTakeInProgress(on: changed, from: 1)
        other.update(hits: take.hits, until: 2.5)
        try store.saveDrumTake(other, project: first.project.id)
        let again = try reopen(first.project.id)
        XCTAssertEqual(again.project.tracks[0].drumHits.map(\.time), [0.1, 5])
        XCTAssertEqual(again.visibleTrackCount, 2)
        let lane = try XCTUnwrap(again.project.visibleLanes.dropFirst().first)
        XCTAssertEqual(again.project.tracks[lane].name, "Recovered Take")
        XCTAssertEqual(again.project.tracks[lane].drumHits.map(\.time), [1.5, 2])
        await saved(again)
        XCTAssertNotNil(again.project.tracks[lane].audioFileName)
    }

    /// A drum take is on disk while it's played, and in the project the moment
    /// it stops, marked so that an unfinished render is done again.
    func testDrumHitsAreSavedBeforeTheyAreRendered() async throws {
        let model = try openProject { self.makeDrums(&$0, track: 0, hits: []) }
        await model.startRecording()
        XCTAssertTrue(model.isRecording, model.errorMessage ?? "")
        await wait { model.engineForTesting.isPastCountIn }
        model.hitPad(0)
        await wait(4) { !self.store.waitingDrumTakes(project: model.project.id).isEmpty }
        XCTAssertEqual(store.waitingDrumTakes(project: model.project.id).first?.hits.count, 1)

        model.stopRecording()
        let stopped = try onDisk(model)
        XCTAssertEqual(stopped.tracks[0].drumHits.count, 1)
        XCTAssertTrue(stopped.tracks[0].needsDrumRerender)
        await saved(model)
        XCTAssertFalse(try onDisk(model).tracks[0].needsDrumRerender)
        XCTAssertNotNil(try onDisk(model).tracks[0].audioFileName)
        await wait { self.store.waitingDrumTakes(project: model.project.id).isEmpty }
        XCTAssertTrue(store.waitingDrumTakes(project: model.project.id).isEmpty)
    }

    /// The take that's done over begins where the bad one did.
    func testUndoOfADrumTakeGoesBackToWhereItBegan() async throws {
        // The second hit is so late that even a slow machine stops before it's
        // recorded over.
        let model = try openProject { self.makeDrums(&$0, track: 0, hits: [0.1, 25]) }
        await saved(model)
        model.seek(to: 1)
        await model.startRecording()
        XCTAssertTrue(model.isRecording, model.errorMessage ?? "")
        await wait { model.engineForTesting.currentSeconds > 1.3 }
        model.hitPad(1)
        model.stopRecording()
        await saved(model)
        XCTAssertEqual(model.project.tracks[0].drumHits.count, 3, "\(model.project.tracks[0].drumHits.map(\.time)), stopped at \(model.playhead)")
        XCTAssertGreaterThan(model.playhead, 1.2)
        model.undo()
        XCTAssertEqual(model.project.tracks[0].drumHits.count, 2)
        XCTAssertEqual(model.playhead, 1, accuracy: 0.001)
        await saved(model)
    }

    /// Recording silence over every hit empties the track, on disk too.
    func testADrumTakeOverEveryHitEmptiesTheTrack() async throws {
        let model = try openProject { self.makeDrums(&$0, track: 0, hits: [0.05]) }
        await saved(model)
        let audio = store.audioURL(project: model.project.id, track: 0)
        XCTAssertTrue(exists(audio))
        await model.startRecording()
        await wait { model.engineForTesting.currentSeconds > 0.5 }
        model.stopRecording()
        XCTAssertNil(try onDisk(model).tracks[0].audioFileName)
        XCTAssertTrue(try onDisk(model).tracks[0].drumHits.isEmpty)
        XCTAssertFalse(exists(audio))
        XCTAssertNil(model.liveTrack)
        await saved(model)
        model.undo()
        XCTAssertEqual(model.project.tracks[0].drumHits.count, 1)
        XCTAssertTrue(exists(audio))
    }

    /// Stopped before anything was played: no step to undo, and what could be
    /// redone still can be.
    func testADrumTakeWithNothingInItIsNoStep() async throws {
        let model = try openProject { self.makeDrums(&$0, track: 0, hits: []) }
        model.toggleMute(0)
        model.undo()
        XCTAssertTrue(model.canRedo)
        await model.startRecording()
        XCTAssertTrue(model.isRecording, model.errorMessage ?? "")
        model.stopRecording()
        XCTAssertFalse(model.isSaving)
        XCTAssertNil(model.liveTrack)
        XCTAssertFalse(model.canUndo)
        XCTAssertTrue(model.canRedo)
    }

    /// People tap a little ahead of the beat. The last moment of the count-in
    /// counts as the first beat; the clicks before it don't.
    func testAPadJustBeforeTheFirstBeatCounts() async throws {
        let model = try openProject { self.makeDrums(&$0, track: 0, hits: []) }
        model.setMetronome { $0.mode = .on; $0.bpm = 120; $0.countInBars = 1 }
        await model.startRecording()
        XCTAssertTrue(model.isCountingIn, model.errorMessage ?? "")
        func untilStart() -> Double {
            model.engineForTesting.timelineAnchor.hostSeconds - AVAudioTime.seconds(forHostTime: mach_absolute_time())
        }
        model.hitPad(1)
        while untilStart() > 0.08 { await sleep(0.002) }
        guard untilStart() > 0 else { throw XCTSkip("too slow to tap ahead of the beat") }
        // The finger landed a moment before the app heard about it.
        model.hitPad(0, lateBy: 0.05)
        await wait { model.engineForTesting.currentSeconds > 0.2 }
        model.stopRecording()
        XCTAssertEqual(model.project.tracks[0].drumHits.map(\.pad), [0])
        XCTAssertEqual(model.project.tracks[0].drumHits.first?.time, 0)
        await saved(model)
    }

    /// One change right after another: both are kept, in the audio too.
    func testDrumChangesCanFollowEachOther() async throws {
        let model = try openProject { self.makeDrums(&$0, track: 0, hits: [0.3]) }
        await saved(model)
        model.setDrumKit(0, .eightOhEight)
        XCTAssertTrue(model.isSaving)
        model.applyPadSettings(track: 0, pad: 0, PadSettings(tune: 0.5))
        XCTAssertEqual(model.project.tracks[0].padSettings[0].tune, 0.5)
        XCTAssertTrue(try onDisk(model).tracks[0].needsDrumRerender)
        await saved(model)
        let track = model.project.tracks[0]
        XCTAssertFalse(track.needsDrumRerender)
        let expected = DrumRenderer.render(track.playableDrumHits, kit: track.drumKit, pads: track.padSettings)
        XCTAssertEqual(try CAFReader(url: store.audioURL(project: model.project.id, track: 0)).readAll(), expected)
    }

    /// Picking another grid doesn't move the drums to the metronome's tempo of
    /// today: the other tracks were played along with the old one.
    func testAnotherGridKeepsTheTempo() async throws {
        let model = try openProject {
            self.makeDrums(&$0, track: 0, hits: [0.3])
            $0.tracks[0].quantize = QuantizeSettings(enabled: true, bpm: 100)
            $0.metronome.bpm = 140
        }
        await saved(model)
        model.setQuantizeDivision(0, .eighth)
        XCTAssertEqual(model.project.tracks[0].quantize.division, .eighth)
        XCTAssertEqual(model.project.tracks[0].quantize.bpm, 100)
        await saved(model)
        model.toggleQuantize(0)
        model.setQuantizeDivision(0, .quarter)
        XCTAssertEqual(model.project.tracks[0].quantize.bpm, 140, "turned on again, it's at today's tempo")
        await saved(model)
    }

    func testDrumTracksAreNumberedAndShowTheirPads() async throws {
        let model = try openProject(takes: [1])
        model.addTrack(kind: .drums)
        XCTAssertEqual(model.project.tracks[model.armedTrack].name, "Drums")
        model.drumPadsHidden = true
        model.addTrack(kind: .drums)
        XCTAssertEqual(model.project.tracks[model.armedTrack].name, "Drums 2")
        XCTAssertTrue(model.showsDrumPads)
        model.drumPadsHidden = true
        model.arm(model.armedTrack)
        XCTAssertTrue(model.showsDrumPads, "tapping the armed drum track brings its pads back")
    }

    /// While something is being saved, a lane can't become a drum track: a
    /// take may be about to land on it.
    func testATrackKeepsItsKindWhileSaving() async throws {
        let model = try openProject(lanes: 2) { self.makeDrums(&$0, track: 0, hits: [0.3]) }
        XCTAssertTrue(model.isSaving, "the hits are being rendered")
        model.setKind(1, .drums)
        XCTAssertEqual(model.project.tracks[1].kind, .audio)
        await saved(model)
        model.setKind(1, .drums)
        XCTAssertEqual(model.project.tracks[1].kind, .drums)
        XCTAssertEqual(model.project.tracks[1].name, "Drums 2")
        model.setKind(1, .audio)
        XCTAssertEqual(model.project.tracks[1].name, "Track 2")
    }

    // MARK: Clean Up

    /// The app was closed before Clean Up was done, or an undo went back to
    /// before it was: it's on, so it has to be heard.
    func testCleanUpThatIsOnIsFinished() async throws {
        let model = try openProject(takes: [1]) { $0.tracks[0].cleanup = 1 }
        await saved(model)
        let cleaned = store.cleanedURL(project: model.project.id, track: 0)
        XCTAssertTrue(exists(cleaned))
        XCTAssertNotNil(try onDisk(model).tracks[0].cleanedFileName)

        model.deleteTrack(0)
        XCTAssertFalse(exists(cleaned))
        let id = try XCTUnwrap(model.project.deletedTracks.first?.id)
        // The bin's copy went missing.
        if let name = model.project.deletedTracks.first?.track.cleanedFileName {
            try? FileManager.default.removeItem(at: store.fileURL(name, in: model.project.id))
        }
        model.recoverTrack(id)
        await saved(model)
        XCTAssertTrue(exists(cleaned))
    }

    /// Opening a project finishes its Clean Up. Nobody changed anything, so it
    /// mustn't look newer than a take another device recorded into it.
    func testCleanUpThatFinishesByItselfIsNoEdit() async throws {
        let model = try openProject(takes: [1]) { $0.tracks[0].cleanup = 1 }
        let opened = try onDisk(model).updatedAt
        await saved(model)
        let cleaned = try onDisk(model)
        XCTAssertNotNil(cleaned.tracks[0].cleanedFileName, "written down")
        XCTAssertEqual(cleaned.updatedAt, opened)
        XCTAssertTrue(model.canAcceptRemoteUpdate, "still as it was opened")
        model.close()
        XCTAssertEqual(try onDisk(model).updatedAt, opened)

        // Switched on by the person, it is one.
        let again = try reopen(model.project.id)
        again.toggleCleanup(0)
        again.saveNow()
        try FileManager.default.removeItem(at: store.cleanedURL(project: model.project.id, track: 0))
        again.toggleCleanup(0)
        let switchedOn = try onDisk(again).updatedAt
        await saved(again)
        XCTAssertGreaterThan(try onDisk(again).updatedAt, switchedOn)
        XCTAssertFalse(again.canAcceptRemoteUpdate)
    }

    /// Clean Up that finishes while someone plays along with the track isn't
    /// swapped in under them.
    func testCleanUpDoneDuringATakeWaitsForIt() async throws {
        let model = try openProject(takes: [1], lanes: 2) { self.makeDrums(&$0, track: 1, hits: []) }
        model.arm(1)
        await model.startRecording()
        XCTAssertTrue(model.isRecording, model.errorMessage ?? "")
        let player = model.engineForTesting.chains[0].playerDry
        XCTAssertEqual(player.volume, 1)
        model.setCleanup(0, 1)
        await wait { model.project.tracks[0].cleanedFileName != nil }
        XCTAssertTrue(model.isRecording)
        XCTAssertNotNil(try onDisk(model).tracks[0].cleanedFileName, "saved at once")
        XCTAssertEqual(player.volume, 1, "the original keeps playing")
        // Nothing was played, so there's no render that would load it anyway.
        model.stopRecording()
        XCTAssertLessThan(player.volume, 0.5, "the cleaned copy takes over")
    }

    // MARK: Tracks and mixing

    /// Simple Mode shows no mute or solo, so a track that comes back from the
    /// bin mustn't bring one.
    func testATrackRecoveredInSimpleModeIsHeard() async throws {
        let model = try openProject(takes: [1, 1])
        model.toggleSolo(1)
        model.deleteTrack(1)
        model.switchToSimpleMode()
        model.recoverTrack(try XCTUnwrap(model.project.deletedTracks.first?.id))
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.visibleTrackCount, 2)
        XCTAssertTrue(model.project.tracks.allSatisfy { !$0.solo && !$0.mute })
        XCTAssertTrue(model.project.isAudible(0))
    }

    /// Record goes onto the track that was being mixed.
    func testLeavingMixingArmsTheTrackOnScreen() async throws {
        let model = try openProject(takes: [1, 1, 1])
        model.arm(0)
        model.mixMode = true
        XCTAssertEqual(model.mixPage, 0)
        model.mixPage = 2
        model.mixMode = false
        XCTAssertEqual(model.armedTrack, 2)
        // The master page (-1) is no track.
        model.mixMode = true
        model.mixPage = -1
        model.mixMode = false
        XCTAssertEqual(model.armedTrack, 2)
    }

    /// Looking at another track in Mixing mustn't be enough to have it recorded
    /// over: an empty track stays armed for the next part.
    func testLeavingMixingKeepsAnEmptyTrackArmed() async throws {
        let model = try openProject(takes: [1, 1], lanes: 4)
        XCTAssertEqual(model.armedTrack, 2)
        model.mixMode = true
        model.mixPage = 0
        model.mixMode = false
        XCTAssertEqual(model.armedTrack, 2)
        // Another empty one can take over.
        model.mixMode = true
        model.mixPage = 3
        model.mixMode = false
        XCTAssertEqual(model.armedTrack, 3)
    }

    /// The track on screen in Mixing is deleted, or an undo takes its lane
    /// away: the page, the ⋯ menu and Record are all about the armed one then.
    func testMixingAndRecordAgreeOnceATrackIsGone() async throws {
        let model = try openProject(takes: [1, 1, 1])
        model.arm(2)
        model.mixMode = true
        model.mixPage = 1
        XCTAssertEqual(model.mixTrack, 1)
        model.deleteTrack(1)
        XCTAssertEqual(model.mixTrack, 2)
        model.mixMode = false
        XCTAssertEqual(model.armedTrack, 2)

        model.addTrack()
        let added = model.armedTrack
        model.mixMode = true
        XCTAssertEqual(model.mixTrack, added)
        model.undo()
        XCTAssertFalse(model.visibleLanes.contains(added))
        XCTAssertEqual(model.mixTrack, model.armedTrack)
        XCTAssertTrue(model.visibleLanes.contains(model.mixTrack))
    }

    /// Simple Mode has no metronome, so its sheet goes when the version from
    /// another device is a simple one.
    func testTheMetronomeSheetGoesWithTheMetronome() async throws {
        let model = try openProject(takes: [1])
        model.showingMetronome = true
        var other = try onDisk(model)
        other.name = "Song, louder"
        try store.save(other)
        model.remoteUpdateApplied()
        XCTAssertTrue(model.showingMetronome, "still a Full Mode project")
        other.mode = .simple
        try store.save(other)
        model.remoteUpdateApplied()
        XCTAssertFalse(model.showingMetronome)
    }

    /// Moving one Tone slider leaves the other bands as Developer Mode set them.
    func testMovingOneToneSliderKeepsTheOtherBands() async throws {
        let model = try openProject(takes: [1]) {
            $0.tracks[0].devOverrides = DevParams(eq: [
                EQBandParams(kind: .lowShelf, frequency: 90, gainDB: -4, bandwidthOctaves: 1),
                EQBandParams(kind: .parametric, frequency: 700, gainDB: 3, bandwidthOctaves: 1),
                EQBandParams(kind: .highShelf, frequency: 9_000, gainDB: 2, bandwidthOctaves: 1),
            ])
        }
        XCTAssertTrue((0...2).allSatisfy { model.isEQBandCustom(0, band: $0) })
        model.setEQ(0, high: 0.5)
        XCTAssertEqual((0...2).map { model.isEQBandCustom(0, band: $0) }, [true, true, false])
        XCTAssertEqual(model.project.tracks[0].resolvedEQ[0].frequency, 90)
        XCTAssertEqual(model.project.tracks[0].resolvedEQ[2].gainDB, 6, accuracy: 0.001)
    }

    /// The letters explain themselves once.
    func testTheFirstMuteAndSoloSayWhatTheyDo() async throws {
        let model = try openProject(takes: [1, 1])
        model.rename(track: 1, to: "Guitar")
        model.toggleMute(1)
        XCTAssertEqual(model.note?.text, "Guitar muted")
        model.toggleMute(1)
        model.toggleSolo(1)
        XCTAssertEqual(model.note?.text, "Only Guitar is playing")
        let shown = model.note
        model.toggleSolo(1)
        model.toggleMute(1)
        model.toggleSolo(1)
        XCTAssertEqual(model.note, shown, "only the first time")
    }

    /// The click stopped with the song. One tap starts it again; it doesn't
    /// become silent first.
    func testATapStartsARestingClick() async throws {
        let model = try openProject(takes: [1])
        XCTAssertFalse(model.isClickResting, "it's off")
        model.cycleMetronomeMode()
        XCTAssertTrue(model.isPreviewingClick, model.errorMessage ?? "")
        XCTAssertFalse(model.isClickResting)
        model.play()
        model.pause()
        XCTAssertTrue(model.isClickResting)
        model.cycleMetronomeMode()
        XCTAssertEqual(model.project.metronome.mode, .on)
        XCTAssertTrue(model.isPreviewingClick)
        model.cycleMetronomeMode()
        XCTAssertEqual(model.project.metronome.mode, .visual)
    }

    /// Turned on while the song plays, the click stops with it too. And when
    /// the audio hardware changes it can't go on, so it shows as resting.
    func testTheClickNeverOutlivesWhatItPlayedWith() async throws {
        let model = try openProject(takes: [1])
        model.play()
        XCTAssertTrue(model.isPlaying, model.errorMessage ?? "")
        model.cycleMetronomeMode()
        XCTAssertEqual(model.project.metronome.mode, .on)
        model.pause()
        XCTAssertFalse(model.isPreviewingClick)
        XCTAssertTrue(model.isClickResting)
        model.cycleMetronomeMode()
        XCTAssertTrue(model.isPreviewingClick, "a tap starts it again")
        model.engineForTesting.onWillReconfigure?()
        XCTAssertFalse(model.isPreviewingClick)
        XCTAssertTrue(model.isClickResting)
    }

    // MARK: Tips

    /// One tip at a time, spaced out. Only a timely one takes over.
    func testTipsAreSpacedOut() async throws {
        let tips = "tips-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: tips))
        defer { UserDefaults.standard.removePersistentDomain(forName: tips) }
        let hints = Hints(defaults: defaults)
        hints.request(.addSecondPart)
        await sleep(1.2)
        XCTAssertEqual(hints.current, .addSecondPart)
        XCTAssertTrue(hints.hasSeen(.addSecondPart))
        hints.request(.bluetoothDelay)
        await sleep(1.2)
        XCTAssertEqual(hints.current, .bluetoothDelay)
        hints.dismiss()
        hints.request(.dragTrackToBin)
        await sleep(1.2)
        XCTAssertNil(hints.current)
        XCTAssertFalse(hints.hasSeen(.dragTrackToBin), "it still gets its turn")
        hints.screenDisappeared(Set(HoldHint.allCases))
    }

    /// While a project slides in, the list underneath goes away. That takes
    /// the list's own tip along, not the one the project has just asked for.
    func testAScreenThatGoesAwayTakesOnlyItsOwnTip() async throws {
        let tips = "tips-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: tips))
        defer { UserDefaults.standard.removePersistentDomain(forName: tips) }
        let hints = Hints(defaults: defaults)
        hints.request(.bluetoothDelay)
        hints.screenDisappeared([.renameProject])
        await sleep(1.2)
        XCTAssertEqual(hints.current, .bluetoothDelay)
        hints.screenDisappeared([.renameProject])
        XCTAssertEqual(hints.current, .bluetoothDelay)
        hints.screenDisappeared([.bluetoothDelay, .tryAgain])
        XCTAssertNil(hints.current)

        let more = Hints(defaults: defaults)
        more.request(.renameProject)
        more.screenDisappeared([.renameProject])
        await sleep(1.2)
        XCTAssertNil(more.current)
        XCTAssertFalse(more.hasSeen(.renameProject))
    }

    // MARK: Export

    /// Another device renames the project while the Export screen is open.
    /// Closing that screen mustn't put the old name back.
    func testTheExportNameFollowsTheProjectUntilSomethingIsTyped() {
        var name = NameDraft()
        name.load("New Project")
        name.follow("Love Song")
        XCTAssertEqual(name.text, "Love Song")
        XCTAssertFalse(name.isTyped, "nothing to write back")
        name.text = "Love Song (Demo)"
        XCTAssertTrue(name.isTyped)
        name.follow("Hate Song")
        XCTAssertEqual(name.text, "Love Song (Demo)", "what was typed stays")
        XCTAssertTrue(name.isTyped)
        name.load("Love Song (Demo)")
        XCTAssertFalse(name.isTyped, "saved")
    }
}

private extension Array where Element == Float {
    /// nil past the end, so a short file fails the test instead of ending it.
    subscript(at index: Int) -> Float? { indices.contains(index) ? self[index] : nil }
}
