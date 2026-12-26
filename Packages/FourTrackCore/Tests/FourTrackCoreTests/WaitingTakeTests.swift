import XCTest
@testable import FourTrackCore

/// The files that keep a take safe until it's in its track.
final class WaitingTakeTests: XCTestCase {
    private var root: URL!
    private var store: ProjectStore!
    private var project: Project!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("waiting-\(UUID().uuidString)")
        store = try ProjectStore(rootURL: root)
        project = try store.create(name: "Song")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func writeScratch(take: UUID?, frames: Int = 480, modified: Date? = nil) throws {
        let url = store.recordingTempURL(project: project.id, take: take)
        let writer = try CAFWriter(url: url)
        try writer.write([Float](repeating: 0.5, count: frames))
        try writer.finish()
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
    }

    private func marker(take: UUID?, track: Int = 0) -> PendingRecording {
        PendingRecording(trackIndex: track, insertFrame: 100, skipFrames: 20, inputGainDB: 0, route: .wired, take: take)
    }

    func testEveryTakeHasItsOwnFiles() throws {
        let a = UUID(), b = UUID()
        for take in [a, b] {
            try writeScratch(take: take)
            try store.savePendingRecording(marker(take: take), project: project.id)
        }
        // Saving one take cleans up after itself, and only itself.
        store.clearPendingRecording(project: project.id, take: a)
        XCTAssertNil(store.pendingRecording(project: project.id, take: a))
        XCTAssertEqual(store.pendingRecording(project: project.id, take: b), marker(take: b))
        XCTAssertEqual(store.waitingTakes(project: project.id).map(\.take), [b])
    }

    func testWaitingTakesAreOldestFirstAndIncludeEarlierNames() throws {
        let now = Date()
        let new = UUID()
        try writeScratch(take: new, modified: now)
        try writeScratch(take: nil, modified: now.addingTimeInterval(-100))
        try store.savePendingRecording(marker(take: nil, track: 2), project: project.id)

        let waiting = store.waitingTakes(project: project.id)
        XCTAssertEqual(waiting.map(\.take), [nil, new])
        XCTAssertEqual(waiting[0].marker?.trackIndex, 2)
        // Without a marker the audio is still there to recover.
        XCTAssertNil(waiting[1].marker)
        XCTAssertEqual(try CAFReader(url: waiting[1].url).frameCount, 480)
    }

    func testSettingAsideKeepsTheTake() throws {
        for take in [UUID(), nil] {
            try writeScratch(take: take)
            try store.savePendingRecording(marker(take: take), project: project.id)
            let waiting = try XCTUnwrap(store.waitingTakes(project: project.id).first { !$0.isSetAside })
            XCTAssertTrue(store.setAside(waiting, project: project.id))
        }
        let kept = store.waitingTakes(project: project.id)
        XCTAssertEqual(kept.count, 2)
        for take in kept {
            XCTAssertTrue(take.isSetAside)
            XCTAssertEqual(take.marker?.insertFrame, 100)
            XCTAssertEqual(try CAFReader(url: take.url).frameCount, 480)
            // Already out of the way: nothing changes.
            XCTAssertTrue(store.setAside(take, project: project.id))
        }
        XCTAssertEqual(store.waitingTakes(project: project.id), kept)
        store.clear(kept[0], project: project.id)
        XCTAssertEqual(store.waitingTakes(project: project.id), [kept[1]])
    }

    func testScratchFilesNeverSyncAndAreNeverCleanedUp() throws {
        let a = UUID()
        try writeScratch(take: a)
        try store.savePendingRecording(marker(take: a), project: project.id)
        let waiting = try XCTUnwrap(store.waitingTakes(project: project.id).first)
        XCTAssertTrue(store.setAside(waiting, project: project.id))
        try writeScratch(take: UUID())
        try writeScratch(take: nil)

        let names = try FileManager.default.contentsOfDirectory(atPath: store.directory(for: project.id).path)
        XCTAssertEqual(names.filter { $0.hasSuffix(".caf") }.count, 3)
        for name in names {
            XCTAssertFalse(SyncNames.isSyncable(name), name)
            XCTAssertFalse(ProjectStore.isTemporary(name), name)
        }
        store.cleanTemporaryFiles(project: project.id, olderThan: -10)
        XCTAssertEqual(store.waitingTakes(project: project.id).count, 3)
    }

    func testCleaningRemovesWhatHoldsNoTake() throws {
        // A marker whose recording never started, and a stopped calibration.
        let a = UUID()
        try store.savePendingRecording(marker(take: a), project: project.id)
        let calibration = store.fileURL(".calibration.caf", in: project.id)
        try Data([1]).write(to: calibration)

        store.cleanTemporaryFiles(project: project.id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: calibration.path), "It may still be running")

        store.cleanTemporaryFiles(project: project.id, olderThan: -10)
        XCTAssertFalse(FileManager.default.fileExists(atPath: calibration.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.pendingRecordingURL(project: project.id, take: a).path))
    }

    /// A marker written by the version before takes had their own files.
    func testReadsMarkersFromEarlierVersions() throws {
        try writeScratch(take: nil)
        let json = #"{"trackIndex":1,"insertFrame":48000,"skipFrames":960,"inputGainDB":3,"route":"speaker"}"#
        try Data(json.utf8).write(to: store.pendingRecordingURL(project: project.id))
        let old = try XCTUnwrap(store.pendingRecording(project: project.id))
        XCTAssertEqual(old, PendingRecording(trackIndex: 1, insertFrame: 48_000, skipFrames: 960, inputGainDB: 3, route: .speaker))
        XCTAssertNil(old.take)
        XCTAssertNil(old.trackBefore)
        XCTAssertNil(old.frameLimit)
    }

    func testMarkerRemembersTheTrackItRecordedOver() throws {
        let track = store.audioURL(project: project.id, track: 0)
        XCTAssertNil(store.fingerprint(of: track))
        let writer = try CAFWriter(url: track)
        try writer.write([Float](repeating: 0.1, count: 100))
        try writer.finish()

        let take = UUID()
        try writeScratch(take: take)
        var pending = marker(take: take)
        pending.trackBefore = .init(file: store.fingerprint(of: track))
        pending.frameLimit = 4_800
        try store.savePendingRecording(pending, project: project.id)
        let read = try XCTUnwrap(store.pendingRecording(project: project.id, take: take))
        XCTAssertEqual(read, pending)
        XCTAssertEqual(read.trackBefore?.file, store.fingerprint(of: track))
        // An empty track and "not known" are different things.
        pending.trackBefore = .init(file: nil)
        try store.savePendingRecording(pending, project: project.id)
        XCTAssertEqual(store.pendingRecording(project: project.id, take: take)?.trackBefore, .init(file: nil))
    }
}
