import XCTest
@testable import FourTrackCore

/// The projects folder as a whole: projects that can't be read, imports, and
/// a folder that can't be created.
final class ProjectLibraryTests: XCTestCase {
    private var dir: URL!
    private var store: ProjectStore!

    override func setUpWithError() throws {
        dir = try makeTempDir()
        store = try ProjectStore(rootURL: dir.appendingPathComponent("Projects"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Projects this version can't read

    private func makeUnknownTrackKind(_ p: Project) throws -> Data {
        let url = store.metadataURL(for: p.id)
        let text = try String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "\"kind\" : \"audio\"", with: "\"kind\" : \"synth\"")
        XCTAssertTrue(text.contains("synth"))
        try Data(text.utf8).write(to: url)
        return Data(text.utf8)
    }

    /// An unknown track kind must not open as an audio track (and be saved
    /// that way), and the project must not vanish either.
    func testProjectWithAnUnknownTrackKindIsListedNotOpened() throws {
        let good = try store.create(name: "Good")
        let p = try store.create(name: "Newer")
        let written = try makeUnknownTrackKind(p)

        let library = store.loadLibrary()
        XCTAssertEqual(library.projects.map(\.id), [good.id])
        XCTAssertEqual(library.unreadable.map(\.id), [p.id])
        XCTAssertEqual(library.unreadable.first?.name, "Newer")
        XCTAssertEqual(library.unreadable.first?.isDeleted, false)

        // Nothing the lists offer can change it.
        XCTAssertThrowsError(try store.load(id: p.id))
        XCTAssertThrowsError(try store.moveToBin(id: p.id))
        XCTAssertThrowsError(try store.restore(id: p.id))
        let file = try writeCAF([0.1], to: dir.appendingPathComponent("new.caf"))
        XCTAssertThrowsError(try store.addTrack(movingAudioFrom: file, peaks: [], name: "New", to: p.id))
        XCTAssertEqual(try Data(contentsOf: store.metadataURL(for: p.id)), written)
        XCTAssertTrue(store.allProjectIDs().contains(p.id), "sync still sees it on this device")
    }

    func testDamagedAndBinnedUnreadableProjects() throws {
        let broken = UUID()
        try FileManager.default.createDirectory(at: store.directory(for: broken), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: store.metadataURL(for: broken))
        let binned = try store.create(name: "Binned")
        try store.moveToBin(id: binned.id)
        _ = try makeUnknownTrackKind(binned)

        let library = store.loadLibrary()
        XCTAssertEqual(library.projects, [])
        XCTAssertEqual(library.binned, [])
        XCTAssertEqual(Set(library.unreadable.map(\.id)), [broken, binned.id])
        XCTAssertNil(library.unreadable.first { $0.id == broken }?.name)
        XCTAssertEqual(library.unreadable.first { $0.id == broken }?.isDeleted, false)
        XCTAssertEqual(library.unreadable.first { $0.id == binned.id }?.isDeleted, true)
    }

    // MARK: Adding a finished recording

    func testAddTrackUsesTheProjectAsItIsOnDisk() throws {
        let p = try store.create(name: "Song")
        // While the recording was being converted, a take was made on Track 1
        // and the project was renamed.
        var edited = p
        try writeCAF([Float](repeating: 0.5, count: 4_800), to: store.audioURL(project: p.id, track: 0))
        edited.tracks[0].audioFileName = ProjectStore.audioFileName(track: 0)
        edited.name = "Better Song"
        edited.updatedAt = Date().addingTimeInterval(3_600)
        try store.save(edited)

        let file = try writeCAF([Float](repeating: 0.25, count: 9_600), to: dir.appendingPathComponent("import.caf"))
        let result = try store.addTrack(movingAudioFrom: file, peaks: [0.25], name: "Memo", to: p.id)
        XCTAssertEqual(try store.load(id: p.id).tracks, result.tracks, "saved")
        XCTAssertEqual(result.name, "Better Song")
        XCTAssertEqual(result.visibleLanes, [0, 1])
        XCTAssertEqual(try readCAF(store.audioURL(project: p.id, track: 0)), [Float](repeating: 0.5, count: 4_800), "the take is untouched")
        XCTAssertEqual(try readCAF(store.audioURL(project: p.id, track: 1)).count, 9_600)
        XCTAssertEqual(result.tracks[1].name, "Memo")
        XCTAssertEqual(result.durationSeconds, 0.2, accuracy: 1e-9)
        XCTAssertGreaterThan(result.updatedAt, edited.updatedAt)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAddTrackFailuresLeaveEverythingInPlace() throws {
        var full = try store.create(now: Date(timeIntervalSince1970: 1_700_000_000))
        for i in 0..<4 {
            try writeCAF([0.1], to: store.audioURL(project: full.id, track: i))
            full.tracks[i].audioFileName = ProjectStore.audioFileName(track: i)
        }
        full.visibleTrackCount = 4
        try store.save(full)
        let file = try writeCAF([0.2], to: dir.appendingPathComponent("import.caf"))
        XCTAssertThrowsError(try store.addTrack(movingAudioFrom: file, peaks: [], name: "Fifth", to: full.id)) {
            XCTAssertEqual($0 as? ProjectStore.TrackBinError, .noFreeLane)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try store.load(id: full.id), full)
    }

    // MARK: No projects folder

    func testNothingIsCreatedWhileTheFolderCannotBeMade() throws {
        // A file where the folder's parent should be.
        let parent = dir.appendingPathComponent("Support")
        try Data([1]).write(to: parent)
        let late = ProjectStore(creatingLater: parent.appendingPathComponent("Projects"))
        XCTAssertEqual(late.loadLibrary(), ProjectLibrary())
        XCTAssertThrowsError(try late.create())
        // Once there's room, the same store works.
        try FileManager.default.removeItem(at: parent)
        let p = try late.create()
        XCTAssertEqual(late.loadAll().map(\.id), [p.id])
    }

    func testProjectsLeftInTheFallbackFolderComeHome() throws {
        let fallback = try ProjectStore(rootURL: dir.appendingPathComponent("tmp/Projects"))
        let a = try fallback.create(name: "Recorded in tmp")
        try writeCAF([0.1, 0.2], to: fallback.audioURL(project: a.id, track: 0))
        let b = try fallback.create(name: "Already here")
        try FileManager.default.copyItem(at: fallback.directory(for: b.id), to: store.directory(for: b.id))
        var here = b
        here.name = "Newer here"
        try store.save(here)

        store.adoptProjects(from: fallback.rootURL)
        XCTAssertEqual(Set(store.loadAll().map(\.name)), ["Recorded in tmp", "Newer here"])
        XCTAssertEqual(try readCAF(store.audioURL(project: a.id, track: 0)), [0.1, 0.2])
        XCTAssertEqual(fallback.loadAll().map(\.id), [b.id], "one that already exists is left where it is")
        // No fallback folder is the normal case.
        store.adoptProjects(from: dir.appendingPathComponent("nothing"))
        store.adoptProjects(from: store.rootURL)
        XCTAssertEqual(store.loadAll().count, 2)
    }

    func testHoldsAudio() throws {
        let p = try store.create()
        XCTAssertFalse(store.holdsAudio(project: p.id))
        try writeCAF([0.1], to: store.recordingTempURL(project: p.id))
        XCTAssertTrue(store.holdsAudio(project: p.id), "a take waiting to be saved counts")
    }
}
