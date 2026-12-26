import XCTest
import FourTrackCore
@testable import FourTrack

/// What an update or a delete from another device does to the files on this
/// one. No iCloud: the project store, the downloads folder and the safety
/// copies are temporary folders.
@MainActor
final class SyncApplyTests: XCTestCase {
    private var root = URL(fileURLWithPath: "/")
    private var store: ProjectStore!
    private var arrived: URL { root.appendingPathComponent("Incoming", isDirectory: true) }
    private var copies: URL { root.appendingPathComponent("SyncBackups", isDirectory: true) }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SyncApplyTests-\(UUID().uuidString)", isDirectory: true)
        store = try ProjectStore(rootURL: root.appendingPathComponent("Projects", isDirectory: true))
        try FileManager.default.createDirectory(at: arrived, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Which version wins

    func testTheNewestEditWins() throws {
        let project = Project(name: "Song", updatedAt: Date(timeIntervalSince1970: 1000))
        func decide(at time: TimeInterval, open: IncomingUpdate.OpenScreen? = nil, sameEdit: Bool? = nil, chosenOver: TimeInterval? = nil) -> IncomingUpdate.Decision {
            let update = IncomingProject(json: Data(), manifest: [:], updatedAt: Date(timeIntervalSince1970: time), isSameEdit: sameEdit, chosenOver: chosenOver.map(Date.init(timeIntervalSince1970:)))
            return IncomingUpdate.decide(update, local: project, open: open)
        }
        XCTAssertEqual(decide(at: 1001), .apply)
        XCTAssertEqual(decide(at: 999), .keepOurs, "an update that waited while a newer take was recorded here")
        XCTAssertEqual(decide(at: 1000), .keepOurs, "a tie leaves this device's version alone")
        XCTAssertEqual(decide(at: 1000, sameEdit: true), .apply, "the same edit with other audio behind it")

        let idle = IncomingUpdate.OpenScreen(canAccept: true, hasEdits: false)
        let playing = IncomingUpdate.OpenScreen(canAccept: false, hasEdits: false)
        let edited = IncomingUpdate.OpenScreen(canAccept: false, hasEdits: true)
        XCTAssertEqual(decide(at: 1001, open: idle), .apply)
        XCTAssertEqual(decide(at: 1001, open: playing), .wait)
        XCTAssertEqual(decide(at: 1001, open: edited), .ask)
        XCTAssertEqual(decide(at: 999, open: edited), .ask, "the version that was opened was already out of date")

        // "Use Newer Version", when it couldn't be used yet.
        XCTAssertEqual(decide(at: 999, chosenOver: 1000), .apply, "though a take was saved here after it")
        XCTAssertEqual(decide(at: 999, open: idle, chosenOver: 1000), .apply)
        XCTAssertEqual(decide(at: 999, open: edited, chosenOver: 1000), .ask, "a take may be running")
        XCTAssertEqual(decide(at: 999, chosenOver: 998), .keepOurs, "edited or moved to the bin here since the choice")
        XCTAssertEqual(decide(at: 1001, chosenOver: 998), .keepOurs, "though the other device's clock is ahead")
        XCTAssertEqual(decide(at: 1001, open: idle, chosenOver: 998), .wait, "opened again: it's kept once that closes")

        let new = IncomingProject(json: Data(), manifest: [:], updatedAt: .distantPast)
        XCTAssertEqual(IncomingUpdate.decide(new, local: nil, open: nil), .apply, "not on this device yet")
    }

    // MARK: Replacing a project

    func testAnUpdateReplacesTheProjectAndKeepsACopy() throws {
        let (id, notes) = try song([0.1, 0.2])
        var update = try store.load(id: id)
        update.name = "From the iPad"
        update.tracks[1] = Track(index: 1)
        update.markEdited()
        try arrive("new", 0.8, for: id)
        let incoming = try self.incoming(update, manifest: ["track1.caf": "new"])

        let after = try IncomingUpdate.apply(incoming, to: id, store: store, synced: notes, arrived: arrived, copies: copies)

        XCTAssertEqual(try store.load(id: id).name, "From the iPad")
        XCTAssertEqual(level(id, 0), 0.8)
        XCTAssertNil(level(id, 1), "a track deleted on the other device goes here too")
        XCTAssertEqual(after.metadataHash, SyncPlanner.hash(incoming.json))
        XCTAssertEqual(after.files["track1.caf"], SyncedFile(fingerprint: try XCTUnwrap(store.syncableFiles(in: id)["track1.caf"]), remoteID: "new"))
        XCTAssertEqual(after.files.count, 1)

        let copy = try XCTUnwrap(SafetyCopies.list(in: copies).first)
        XCTAssertEqual(copy.projectID, id)
        XCTAssertEqual(copy.projectName, "Song")
        // On a whole second: saving rounds a date by a fraction of a microsecond.
        let later = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.up) + 1)
        let back = try SafetyCopies.restore(copy, to: store, folder: copies, now: later)
        XCTAssertNotEqual(back.id, id, "a project of its own, next to the current one")
        XCTAssertEqual(back.name, "Song (Recovered)")
        XCTAssertEqual(level(back.id, 0), 0.1)
        XCTAssertEqual(level(back.id, 1), 0.2)
        XCTAssertEqual(try store.load(id: back.id), back)
        XCTAssertEqual(level(id, 0), 0.8, "the current version isn't touched")
        XCTAssertTrue(SafetyCopies.list(in: copies).isEmpty, "a recovered copy is no longer needed")
    }

    func testAnUpdateWithoutItsAudioChangesNothing() throws {
        let (id, notes) = try song([0.1])
        var update = try store.load(id: id)
        update.name = "From the iPad"
        update.markEdited()
        let incoming = try self.incoming(update, manifest: ["track1.caf": "late"])

        XCTAssertEqual(IncomingUpdate.missingAudio(for: incoming, project: id, store: store, synced: notes, arrived: arrived), ["track1.caf": "late"])
        XCTAssertThrowsError(try IncomingUpdate.apply(incoming, to: id, store: store, synced: notes, arrived: arrived, copies: copies))
        XCTAssertEqual(try store.load(id: id).name, "Song")
        XCTAssertEqual(level(id, 0), 0.1)

        // A project that isn't here yet is made with the takes there are.
        let other = try ProjectStore(rootURL: root.appendingPathComponent("Other phone", isDirectory: true))
        let after = try IncomingUpdate.apply(incoming, to: id, store: other, synced: nil, arrived: arrived, copies: copies)
        XCTAssertEqual(try other.load(id: id).name, "From the iPad")
        XCTAssertTrue(after.files.isEmpty, "never noted as here")
    }

    func testAudioThatNeverUploadedIsNotRemoved() throws {
        let (id, notes) = try song([0.1])
        try record(0.9, track: 1, in: id)       // not in the notes: iCloud doesn't have it
        var update = try store.load(id: id)
        update.tracks[1] = Track(index: 1)
        update.markEdited()
        _ = try IncomingUpdate.apply(incoming(update, manifest: ["track1.caf": "r0"]), to: id, store: store, synced: notes, arrived: arrived, copies: copies)

        XCTAssertNotNil(store.syncableFiles(in: id)["track2.caf"], "still on disk")
        let copy = try XCTUnwrap(SafetyCopies.list(in: copies).first, "and the version that listed it is kept")
        XCTAssertEqual(level(try SafetyCopies.restore(copy, to: store, folder: copies).id, 1), 0.9)
    }

    func testATakeTheUpdateListsIsNotRemovedForAGapInItsFileList() throws {
        let (id, notes) = try song([0.1, 0.2])
        var update = try store.load(id: id)
        update.name = "From the iPad"
        update.markEdited()
        _ = try IncomingUpdate.apply(incoming(update, manifest: ["track1.caf": "r0"]), to: id, store: store, synced: notes, arrived: arrived, copies: copies)
        XCTAssertEqual(level(id, 1), 0.2)
    }

    func testNothingIsReplacedWhenTheCopyCannotBeMade() throws {
        let (id, notes) = try song([0.1])
        try Data().write(to: copies)            // a file where the folder should go
        var update = try store.load(id: id)
        update.name = "From the iPad"
        update.markEdited()
        try arrive("new", 0.8, for: id)
        let incoming = try self.incoming(update, manifest: ["track1.caf": "new"])
        XCTAssertThrowsError(try IncomingUpdate.apply(incoming, to: id, store: store, synced: notes, arrived: arrived, copies: copies))
        XCTAssertThrowsError(try IncomingUpdate.applyDeletion(of: id, store: store, synced: notes, copies: copies))
        XCTAssertEqual(try store.load(id: id).name, "Song")
        XCTAssertEqual(level(id, 0), 0.1)

        // With room again, it goes through.
        try FileManager.default.removeItem(at: copies)
        _ = try IncomingUpdate.apply(incoming, to: id, store: store, synced: notes, arrived: arrived, copies: copies)
        XCTAssertEqual(level(id, 0), 0.8)
    }

    // MARK: Deleted on another device

    func testADeleteMovesTheProjectAside() throws {
        let (id, notes) = try song([0.1])
        XCTAssertTrue(try IncomingUpdate.applyDeletion(of: id, store: store, synced: notes, copies: copies))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory(for: id).path))
        let copy = try XCTUnwrap(SafetyCopies.list(in: copies).first)
        XCTAssertEqual(level(try SafetyCopies.restore(copy, to: store, folder: copies).id, 0), 0.1)
        XCTAssertTrue(try IncomingUpdate.applyDeletion(of: id, store: store, synced: notes, copies: copies), "already gone")
    }

    func testADeleteLeavesEditsIcloudNeverReceived() throws {
        // A take recorded since the last sync.
        let (id, notes) = try song([0.1])
        try record(0.9, track: 1, in: id)
        XCTAssertFalse(try IncomingUpdate.applyDeletion(of: id, store: store, synced: notes, copies: copies))
        XCTAssertEqual(level(id, 1), 0.9)

        // Sync's notes were lost: it can't be ruled out.
        let (lost, _) = try song([0.1])
        XCTAssertFalse(try IncomingUpdate.applyDeletion(of: lost, store: store, synced: nil, copies: copies))

        // A take that still has to be saved into its track.
        let (waiting, known) = try song([0.1])
        try Data([1]).write(to: store.recordingTempURL(project: waiting, take: UUID()))
        XCTAssertFalse(try IncomingUpdate.applyDeletion(of: waiting, store: store, synced: known, copies: copies))
        XCTAssertTrue(SafetyCopies.list(in: copies).isEmpty)
    }

    func testADeleteLeavesADrumTakeThatWasCutShort() throws {
        let hits = [DrumHit(time: 1, pad: 0), DrumHit(time: 2, pad: 1)]
        var project = try store.create(name: "Song")
        project.tracks[0].kind = .drums
        try store.save(project)
        var take = DrumTakeInProgress(on: project.tracks[0], from: 0)
        take.update(hits: hits, until: 3)
        try store.saveDrumTake(take, project: project.id)
        func notes() throws -> ProjectSyncState { ProjectSyncState(metadataHash: SyncPlanner.hash(try XCTUnwrap(store.metadataData(for: project.id)))) }
        XCTAssertFalse(try IncomingUpdate.applyDeletion(of: project.id, store: store, synced: notes(), copies: copies))
        XCTAssertEqual(store.waitingDrumTakes(project: project.id), [take])

        // The take was saved after all, only its file was left behind.
        project.tracks[0].drumHits = hits
        try store.save(project)
        XCTAssertTrue(try IncomingUpdate.applyDeletion(of: project.id, store: store, synced: notes(), copies: copies))
    }

    // MARK: Audio lost on this device

    func testLostAudioIsPutBack() throws {
        let (id, notes) = try song([0.1, 0.2])
        try FileManager.default.removeItem(at: store.audioURL(project: id, track: 0))
        XCTAssertEqual(IncomingUpdate.lostAudio(in: id, store: store, synced: notes), ["track1.caf": "r0"])
        XCTAssertNil(IncomingUpdate.putBackLostAudio(in: id, store: store, synced: notes, arrived: arrived), "not downloaded yet")

        try arrive("r0", 0.1, for: id)
        let after = try XCTUnwrap(IncomingUpdate.putBackLostAudio(in: id, store: store, synced: notes, arrived: arrived))
        XCTAssertEqual(level(id, 0), 0.1)
        XCTAssertEqual(after.files["track1.caf"]?.fingerprint, store.syncableFiles(in: id)["track1.caf"])
        XCTAssertEqual(IncomingUpdate.lostAudio(in: id, store: store, synced: after), [:])

        // A track that was deleted here isn't lost.
        var project = try store.load(id: id)
        project.tracks[1] = Track(index: 1)
        try store.save(project)
        try FileManager.default.removeItem(at: store.audioURL(project: id, track: 1))
        XCTAssertEqual(IncomingUpdate.lostAudio(in: id, store: store, synced: after), [:])
    }

    // MARK: Safety copies

    func testCopiesAreKeptForThirtyDays() throws {
        let (id, _) = try song([0.1])
        let now = Date()
        let day: TimeInterval = 86_400
        try SafetyCopies.make(of: id, in: store, folder: copies, now: now.addingTimeInterval(-31 * day))
        try SafetyCopies.make(of: id, in: store, folder: copies, now: now.addingTimeInterval(-29 * day))
        try SafetyCopies.make(of: id, in: store, folder: copies, now: now)
        try SafetyCopies.make(of: id, in: store, folder: copies, now: now)
        XCTAssertEqual(SafetyCopies.list(in: copies).count, 4, "two in the same second don't collide")

        SafetyCopies.purge(in: copies, now: now)
        let left = SafetyCopies.list(in: copies)
        XCTAssertEqual(left.count, 3)
        XCTAssertEqual(left.map(\.date), left.map(\.date).sorted(by: >), "newest first")
        XCTAssertEqual(try XCTUnwrap(left.last).date.timeIntervalSince(now), -29 * day, accuracy: 1)

        for copy in left { SafetyCopies.delete(copy, in: copies) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: copies.path), [])
    }

    /// "Use Newer Version" after recording over the take it was made with.
    func testAudioRecordedOverIsDownloadedAgainForAnUpdate() throws {
        let (id, notes) = try song([0.1])
        var update = try store.load(id: id)
        update.markEdited()
        func missing() throws -> [String: String] {
            IncomingUpdate.missingAudio(for: try incoming(update, manifest: ["track1.caf": "r0"]), project: id, store: store, synced: notes, arrived: arrived)
        }
        XCTAssertTrue(IncomingUpdate.isHere("r0", in: id, store: store, synced: notes, missing: try missing()))
        try write(0.8, to: store.audioURL(project: id, track: 0))
        XCTAssertEqual(try missing(), ["track1.caf": "r0"])
        XCTAssertFalse(IncomingUpdate.isHere("r0", in: id, store: store, synced: notes, missing: try missing()))
        XCTAssertTrue(IncomingUpdate.isHere("r0", in: id, store: store, synced: notes, missing: [:]), "nothing needs it")
    }

    /// Same recordings, another mix: that's lost too without a copy.
    func testAnUpdateToTheMixKeepsACopy() throws {
        let (id, notes) = try song([0.1])
        var update = try store.load(id: id)
        update.playheadSeconds = 0.05
        update.markEdited()
        let after = try IncomingUpdate.apply(incoming(update, manifest: ["track1.caf": "r0"]), to: id, store: store, synced: notes, arrived: arrived, copies: copies)
        XCTAssertTrue(SafetyCopies.list(in: copies).isEmpty, "only the playhead moved")

        update.tracks[0].volume = 0.2
        update.markEdited()
        _ = try IncomingUpdate.apply(incoming(update, manifest: ["track1.caf": "r0"]), to: id, store: store, synced: after, arrived: arrived, copies: copies)
        XCTAssertEqual(try store.load(id: id).tracks[0].volume, 0.2)
        let copy = try XCTUnwrap(SafetyCopies.list(in: copies).first)
        XCTAssertEqual(try SafetyCopies.restore(copy, to: store, folder: copies).tracks[0].volume, 0.75)
    }

    /// Another device is being worked on while the project is closed here.
    func testManySmallUpdatesLeaveOnlyAFewCopies() throws {
        let (id, first) = try song([0.1, 0.2])
        var notes = first
        var update = try store.load(id: id)
        for i in 1...30 {
            update.name = "Change \(i)"
            update.markEdited()
            notes = try IncomingUpdate.apply(incoming(update, manifest: ["track1.caf": "r0", "track2.caf": "r1"]), to: id, store: store, synced: notes, arrived: arrived, copies: copies)
        }
        let names = SafetyCopies.list(in: copies).map(\.projectName)
        XCTAssertLessThanOrEqual(names.count, SafetyCopies.keptOfReceived + 2)
        XCTAssertTrue(names.contains("Song"), "the version from this device stays")
    }

    func testNoCopyGoesThatHasTheOnlyRecording() throws {
        let (id, _) = try song([0.1, 0.2])
        // Two takes can have the same size and date without being the same.
        for track in 0...1 {
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: store.audioURL(project: id, track: track).path)
        }
        var minute = 0
        func copy(_ name: String, isReceived: Bool = true, _ change: (inout Project) throws -> Void = { _ in }) throws {
            var project = try store.load(id: id)
            project.name = name
            try change(&project)
            try store.save(project)
            minute += 1
            try SafetyCopies.make(of: id, in: store, isReceived: isReceived, folder: copies, now: Date(timeIntervalSince1970: 1_800_000_000 + Double(minute) * 60))
        }
        try copy("Before")
        try write(0.8, to: store.audioURL(project: id, track: 0))
        try copy("Another guitar")
        try copy("Drums") {
            $0.tracks[2].kind = .drums
            $0.tracks[2].audioFileName = ProjectStore.audioFileName(track: 2)
            $0.tracks[2].drumHits = [DrumHit(time: 1, pad: 0)]
            try write(0.3, to: store.audioURL(project: id, track: 2))
        }
        // Drums rendered again every time, from the same hits.
        for i in 1...20 {
            try write(0.3 + Float(i) / 100, to: store.audioURL(project: id, track: 2))
            try copy("Change \(i)")
        }
        try copy("Mixed here", isReceived: false)
        try copy("Other drums") { $0.tracks[2].drumHits = [DrumHit(time: 2, pad: 1)] }
        for i in 21...40 { try copy("Change \(i)") }

        let left = SafetyCopies.list(in: copies)
        XCTAssertEqual(left.map(\.projectName), (30...40).reversed().map { "Change \($0)" } + ["Mixed here", "Before"])
        XCTAssertEqual(level(try SafetyCopies.restore(XCTUnwrap(left.last), to: store, folder: copies).id, 0), 0.1)
    }

    func testAnIncompleteCopyStaysAfterRecovering() throws {
        // Earlier versions only copied the files that were replaced.
        let (id, _) = try song([0.1, 0.2])
        try SafetyCopies.make(of: id, in: store, folder: copies)
        let copy = try XCTUnwrap(SafetyCopies.list(in: copies).first)
        try FileManager.default.removeItem(at: copies.appendingPathComponent(copy.id).appendingPathComponent("track2.caf"))
        let back = try SafetyCopies.restore(copy, to: store, folder: copies)
        XCTAssertEqual(level(back.id, 0), 0.1)
        XCTAssertNil(back.tracks[1].audioFileName, "no track that plays nothing")
        XCTAssertEqual(SafetyCopies.list(in: copies).count, 1)
    }

    // MARK: Helpers

    /// A project whose takes (each a constant level) are all in iCloud, as
    /// remote IDs r0, r1, … and sync's notes about it.
    private func song(_ levels: [Float]) throws -> (id: UUID, notes: ProjectSyncState) {
        let id = try store.create(name: "Song").id
        for (track, level) in levels.enumerated() { try record(level, track: track, in: id) }
        let files = store.syncableFiles(in: id)
        var notes = ProjectSyncState(metadataHash: SyncPlanner.hash(try XCTUnwrap(store.metadataData(for: id))))
        for track in levels.indices {
            let name = ProjectStore.audioFileName(track: track)
            notes.files[name] = SyncedFile(fingerprint: try XCTUnwrap(files[name]), remoteID: "r\(track)")
        }
        return (id, notes)
    }

    private func record(_ level: Float, track: Int, in id: UUID) throws {
        try write(level, to: store.audioURL(project: id, track: track))
        var project = try store.load(id: id)
        project.tracks[track].audioFileName = ProjectStore.audioFileName(track: track)
        store.refreshDurations(&project)
        project.markEdited()
        try store.save(project)
    }

    private func arrive(_ remoteID: String, _ level: Float, for id: UUID) throws {
        try write(level, to: IncomingUpdate.arrivedURL(remoteID, project: id, in: arrived))
    }

    private func write(_ level: Float, to url: URL) throws {
        let writer = try CAFWriter(url: url)
        try writer.write([Float](repeating: level, count: 4800))
        try writer.finish()
    }

    /// The level a track plays at, or nil when it has no audio.
    private func level(_ id: UUID, _ track: Int) -> Float? {
        guard let name = try? store.load(id: id).tracks[track].audioFileName,
              let reader = try? CAFReader(url: store.fileURL(name, in: id)) else { return nil }
        return try? reader.readAll().first
    }

    /// The update as another device sends it.
    private func incoming(_ project: Project, manifest: [String: String]) throws -> IncomingProject {
        let other = try ProjectStore(rootURL: root.appendingPathComponent("Sender-\(UUID().uuidString)", isDirectory: true))
        try other.save(project)
        return IncomingProject(json: try XCTUnwrap(other.metadataData(for: project.id)), manifest: manifest, updatedAt: project.updatedAt)
    }
}

// MARK: With a project screen

/// Sync and the screen a project is open on, without iCloud. Screens talk to
/// the app's own sync, so it's lent this test's projects.
@MainActor
final class WaitingUpdateTests: XCTestCase {
    private var root = URL(fileURLWithPath: "/")
    private var store: ProjectStore!
    private var suite = ""
    private var models: [ProjectViewModel] = []
    /// The app's sync notes, put back at the end.
    private let notesURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("CloudSync/ledger.json")
    private var notes: Data?

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("WaitingUpdateTests-\(UUID().uuidString)", isDirectory: true)
        store = try ProjectStore(rootURL: root)
        suite = "waiting-update-\(UUID().uuidString)"
        notes = try? Data(contentsOf: notesURL)
        CloudSync.shared.setEnabled(false)
        CloudSync.shared.configure(store: store, enabled: false)
        store.onChange = nil
    }

    override func tearDown() async throws {
        models.forEach { $0.close() }
        await wait { !self.models.contains { ProjectViewModel.isSavingInBackground($0.project.id) } }
        models.forEach { CloudSync.shared.keepOurs($0.project.id) }
        models = []
        try? FileManager.default.removeItem(at: notesURL)
        try? notes?.write(to: notesURL, options: .atomic)
        CloudSync.shared.configure(store: ProjectsViewModel.makeStore(), enabled: AppSettings.shared.iCloudSync)
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func wait(until done: () -> Bool) async {
        let end = Date().addingTimeInterval(10)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func open(_ project: Project) throws -> ProjectViewModel {
        let model = ProjectViewModel(project: project, store: store, settings: AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        model.freeBytesForTesting = 10_000_000_000
        models.append(model)
        model.activate()
        return model
    }

    /// The other device's version. Its audio, if any, is still to be downloaded.
    private func update(_ project: Project, in seconds: TimeInterval, manifest: [String: String] = [:]) throws -> IncomingProject {
        var update = project
        update.name = "From the iPad"
        update.updatedAt = Date().addingTimeInterval(seconds)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return IncomingProject(json: try encoder.encode(update), manifest: manifest, updatedAt: update.updatedAt)
    }

    /// The answer holds even if the app is killed right after it, and though
    /// the other device's clock runs ahead.
    func testKeepThisOneCountsAtOnce() async throws {
        let model = try open(store.create(name: "Song"))
        let id = model.project.id
        model.toggleMute(0)
        let update = try update(model.project, in: 3600)
        CloudSync.shared.receiveForTesting(update, for: id)
        XCTAssertNotNil(CloudSync.shared.waitingUpdateDate(id))

        model.keepThisVersion()
        XCTAssertNil(CloudSync.shared.waitingUpdateDate(id), "nothing left that could replace it")
        let saved = try store.load(id: id)
        XCTAssertEqual(saved.name, "Song")
        XCTAssertTrue(saved.tracks[0].mute)
        XCTAssertEqual(IncomingUpdate.decide(update, local: saved, open: nil), .keepOurs)
    }

    func testANewerVersionThatIsStillDownloadingKeepsWaiting() async throws {
        let model = try open(store.create(name: "Song"))
        let id = model.project.id
        model.toggleMute(0)
        CloudSync.shared.receiveForTesting(try update(model.project, in: 1, manifest: ["track1.caf": "late"]), for: id)
        model.useNewerVersion()
        XCTAssertEqual(model.errorMessage, CloudSync.WaitingUpdateError.downloading.errorDescription)
        XCTAssertEqual(model.errorTitle, "Still Downloading")
        XCTAssertNotNil(CloudSync.shared.waitingUpdateDate(id))
        XCTAssertEqual(model.project.name, "Song")

        // It's no longer there to be used.
        CloudSync.shared.keepOurs(id)
        model.useNewerVersion()
        XCTAssertEqual(model.errorMessage, CloudSync.WaitingUpdateError.gone.errorDescription)
    }

    /// The audio can arrive while the message about it is still up. iOS shows
    /// one alert at a time, so the question comes after it.
    func testTheQuestionWaitsForTheMessage() async throws {
        let model = try open(store.create(name: "Song"))
        model.toggleMute(0)
        model.errorMessage = CloudSync.WaitingUpdateError.downloading.errorDescription
        model.remoteUpdateWaiting()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertFalse(model.newerVersionWaiting)
        model.errorMessage = nil
        await wait { model.newerVersionWaiting }
        XCTAssertTrue(model.newerVersionWaiting)
    }

    /// The choice is about the version that was here then. Later work isn't
    /// replaced by it, not even in another session.
    func testChoosingTheNewerVersionDoesNotReplaceLaterWork() async throws {
        try await chooseThenBin(otherVersionEdited: -5)
    }

    /// Kept, and dated after the other version, so it also wins on the device
    /// whose clock is ahead.
    func testLaterWorkStaysThoughTheOtherClockIsAhead() async throws {
        try await chooseThenBin(otherVersionEdited: 300)
    }

    private func chooseThenBin(otherVersionEdited seconds: TimeInterval) async throws {
        let model = try open(store.create(name: "Song"))
        let id = model.project.id
        model.toggleMute(0)
        XCTAssertTrue(model.saveNow())
        let other = try update(model.project, in: seconds, manifest: ["track1.caf": "late"])
        CloudSync.shared.receiveForTesting(other, for: id)
        model.useNewerVersion()
        model.close()
        CloudSync.shared.receiveForTesting(nil, for: id)
        XCTAssertNotNil(CloudSync.shared.waitingUpdateDate(id), "chosen, but still to be downloaded")

        try store.moveToBin(id: id)
        CloudSync.shared.receiveForTesting(nil, for: id)
        XCTAssertNil(CloudSync.shared.waitingUpdateDate(id))
        let saved = try store.load(id: id)
        XCTAssertEqual(saved.name, "Song")
        XCTAssertNotNil(saved.deletedAt, "it stays in the bin")
        XCTAssertGreaterThan(saved.updatedAt, other.updatedAt)
    }

    /// The screen has closed and another project is open, but a take is still
    /// being saved into this one.
    func testAnUpdateWaitsUntilTheTakeIsSaved() async throws {
        let project = try store.create(name: "Song")
        let update = try update(project, in: 0)
        let take = UUID()
        let writer = try CAFWriter(url: store.recordingTempURL(project: project.id, take: take))
        try writer.write([Float](repeating: 0.6, count: 24_000))
        try writer.finish()
        try store.savePendingRecording(PendingRecording(
            trackIndex: 0, insertFrame: 0, skipFrames: 0, frameLimit: nil, inputGainDB: 0, route: .wired,
            take: take, trackBefore: PendingRecording.TrackAudio(file: nil)
        ), project: project.id)
        // Opening the project saves the take that was left behind.
        try open(project).close()
        _ = try open(store.create(name: "Other"))
        XCTAssertTrue(ProjectViewModel.isSavingInBackground(project.id))
        CloudSync.shared.receiveForTesting(IncomingProject(json: Data(), manifest: [:], updatedAt: update.updatedAt, deleted: true), for: project.id)
        XCTAssertEqual(try store.load(id: project.id).name, "Song", "a delete waits too")
        CloudSync.shared.receiveForTesting(update, for: project.id)
        XCTAssertEqual(try store.load(id: project.id).name, "Song")
        XCTAssertNotNil(CloudSync.shared.waitingUpdateDate(project.id))

        await wait { !ProjectViewModel.isSavingInBackground(project.id) }
        CloudSync.shared.receiveForTesting(update, for: project.id)
        XCTAssertNil(CloudSync.shared.waitingUpdateDate(project.id), "the take made this device's version the newer one")
        let saved = try store.load(id: project.id)
        XCTAssertEqual(saved.name, "Song")
        XCTAssertEqual(try CAFReader(url: store.fileURL(XCTUnwrap(saved.tracks[0].audioFileName), in: project.id)).frameCount, 24_000)
    }
}
