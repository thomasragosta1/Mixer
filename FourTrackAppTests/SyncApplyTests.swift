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
        func decide(at time: TimeInterval, open: IncomingUpdate.OpenScreen? = nil, sameEdit: Bool? = nil) -> IncomingUpdate.Decision {
            let update = IncomingProject(json: Data(), manifest: [:], updatedAt: Date(timeIntervalSince1970: time), isSameEdit: sameEdit)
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
