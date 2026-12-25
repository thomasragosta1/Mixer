import XCTest
import FourTrackCore
@testable import FourTrack

/// The list screen's own work: showing what's on disk, adding recordings
/// shared in, and never losing or inventing a project.
@MainActor
final class ProjectListTests: XCTestCase {
    private var dir: URL!
    private var store: ProjectStore!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = try ProjectStore(rootURL: dir.appendingPathComponent("Projects"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    private func writeAudio(_ url: URL, seconds: Double, level: Float = 0.4) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try CAFWriter(url: url)
        let step: Float = 2 * Float.pi * 220 / 48_000
        try writer.write((0..<Int(seconds * 48_000)).map { (i: Int) -> Float in level * sin(step * Float(i)) })
        try writer.finish()
    }

    /// What a project screen writes when a take is done.
    private func saveTake(in id: UUID, track: Int, seconds: Double) throws {
        var project = try store.load(id: id)
        try writeAudio(store.audioURL(project: id, track: track), seconds: seconds)
        project.tracks[track].audioFileName = ProjectStore.audioFileName(track: track)
        store.refreshDurations(&project)
        project.markEdited()
        try store.save(project)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async {
        for _ in 0..<500 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), what)
    }

    // MARK: Up to date with the disk

    /// A take is still being saved when its screen closes: the list catches up.
    func testListShowsATakeSavedAfterItsScreenClosed() async throws {
        let project = try store.create()
        let list = ProjectsViewModel(store: store)
        list.projectScreenOpened(project.id)
        list.projectScreenClosed(project.id)
        XCTAssertEqual(list.projects.first?.durationSeconds, 0)

        try saveTake(in: project.id, track: 0, seconds: 2)
        NotificationCenter.default.post(name: .projectSavedInBackground, object: project.id)
        await waitUntil("the take shows") { list.projects.first?.durationSeconds == 2 }
    }

    /// The list may not have caught up yet when the project is tapped again.
    /// Opening the list's copy would lose the take at the next save.
    func testAProjectOpensAsItIsOnDisk() throws {
        let project = try store.create()
        let list = ProjectsViewModel(store: store)
        try saveTake(in: project.id, track: 0, seconds: 1)
        XCTAssertEqual(list.projects.first?.durationSeconds, 0, "the list's copy is older")

        let opened = try XCTUnwrap(list.projectToOpen(project.id))
        XCTAssertEqual(opened.tracks[0].audioFileName, ProjectStore.audioFileName(track: 0))
        let screen = ProjectViewModel(project: opened, store: store)
        screen.setVolume(0, 0.5)
        screen.close()
        let saved = try store.load(id: project.id)
        XCTAssertEqual(saved.tracks[0].volume, 0.5)
        XCTAssertEqual(saved.tracks[0].durationSeconds, 1, accuracy: 0.01, "the take is still there")
        XCTAssertNil(list.projectToOpen(UUID()))
    }

    func testListReloadsWhenAScreenCloses() throws {
        let project = try store.create()
        let list = ProjectsViewModel(store: store)
        list.projectScreenOpened(project.id)
        try saveTake(in: project.id, track: 0, seconds: 1)
        list.projectScreenClosed(project.id)
        XCTAssertEqual(list.projects.first?.durationSeconds, 1)
    }

    // MARK: Importing

    /// A take recorded into the same project while the import was converting
    /// keeps its track, and the import goes on the next one.
    func testImportKeepsATakeMadeMeanwhile() async throws {
        let project = try store.create(name: "Song")
        let list = ProjectsViewModel(store: store)
        let source = dir.appendingPathComponent("Voice Memo.caf")
        try writeAudio(source, seconds: 3)

        list.chooseDestination(for: source)
        let importing = Task { await list.importPending(into: project) }
        while !list.isImporting { await Task.yield() }
        // The import can only finish once this has let go of the main actor.
        try saveTake(in: project.id, track: 0, seconds: 5)
        var renamed = try store.load(id: project.id)
        renamed.name = "Better Song"
        try store.save(renamed)
        let imported = await importing.value

        XCTAssertEqual(imported, project.id, list.errorMessage ?? "")
        let result = try store.load(id: project.id)
        XCTAssertEqual(result.name, "Better Song")
        XCTAssertEqual(result.tracks[0].durationSeconds, 5, accuracy: 0.01, "the take is still there")
        XCTAssertEqual(try CAFReader(url: store.audioURL(project: project.id, track: 0)).durationSeconds, 5, accuracy: 0.01)
        let second = try XCTUnwrap(result.visibleLanes.dropFirst().first)
        XCTAssertEqual(result.tracks[second].name, "Voice Memo")
        XCTAssertEqual(result.tracks[second].durationSeconds, 3, accuracy: 0.05)
        XCTAssertFalse(list.isImporting)
    }

    /// The tracks filled up while the import was converting.
    func testImportIntoAFullProjectChangesNothing() async throws {
        let project = try store.create(name: "Song")
        let list = ProjectsViewModel(store: store)
        let source = dir.appendingPathComponent("Voice Memo.caf")
        try writeAudio(source, seconds: 1)
        var full = project
        full.visibleTrackCount = 4
        try store.save(full)
        for i in 0..<4 { try saveTake(in: project.id, track: i, seconds: 0.5) }
        let before = try Data(contentsOf: store.metadataURL(for: project.id))

        list.chooseDestination(for: source)
        let imported = await list.importPending(into: project)
        XCTAssertNil(imported)
        XCTAssertEqual(list.errorMessage, "Song already has four tracks. Delete one, or add the recording to a new project.")
        XCTAssertEqual(try Data(contentsOf: store.metadataURL(for: project.id)), before)
    }

    /// Files shared in are copies in Documents/Inbox: none may stay behind.
    func testASecondShareReplacesTheFirstAndItsCopy() throws {
        let inbox = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Inbox")
        let first = inbox.appendingPathComponent("First \(UUID().uuidString).caf")
        let second = inbox.appendingPathComponent("Second \(UUID().uuidString).caf")
        try writeAudio(first, seconds: 0.1)
        try writeAudio(second, seconds: 0.1)
        defer { for url in [first, second] { try? FileManager.default.removeItem(at: url) } }

        let list = ProjectsViewModel(store: store)
        list.receiveShared(first)
        XCTAssertEqual(list.pendingImport, first)
        list.receiveShared(second)
        XCTAssertEqual(list.pendingImport, second)
        XCTAssertFalse(exists(first))
        XCTAssertTrue(exists(second))
        list.cancelImport()
        XCTAssertNil(list.pendingImport)
        XCTAssertFalse(exists(second))
    }

    /// At launch the recording being shared right now is already in the Inbox,
    /// and its copy keeps the date it was recorded on.
    func testOnlyOldSharedCopiesAreCleared() throws {
        let inbox = dir.appendingPathComponent("Inbox")
        let shared = inbox.appendingPathComponent("Last year.caf")
        try writeAudio(shared, seconds: 0.1)
        let lastYear = Date().addingTimeInterval(-365 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: lastYear], ofItemAtPath: shared.path)

        ProjectsViewModel.purgeInbox(inbox)
        XCTAssertTrue(exists(shared), "it only just arrived")
        ProjectsViewModel.purgeInbox(inbox, olderThan: -60)
        XCTAssertFalse(exists(shared))
        ProjectsViewModel.purgeInbox(dir.appendingPathComponent("No Inbox"))
    }

    /// "Share" on an export offers Four-Track itself: nothing to import.
    func testASongExportedFromHereIsNotImported() throws {
        let project = try store.create(name: "Finished Song \(UUID().uuidString.prefix(6))")
        try saveTake(in: project.id, track: 0, seconds: 1)
        let mix = try Exporter.exportMix(project: store.load(id: project.id), store: store, options: ExportOptions(), warmthEnabled: false, progress: { _ in })
        defer { Exporter.discard(mix) }
        let shared = dir.appendingPathComponent(mix.lastPathComponent)
        try FileManager.default.copyItem(at: mix, to: shared)

        let list = ProjectsViewModel(store: store)
        list.receiveShared(shared)
        XCTAssertNil(list.pendingImport)
        XCTAssertEqual(list.alreadyHere, shared)

        // Import Anyway: the finished mix as one track is still possible.
        list.alreadyHere = nil
        list.chooseDestination(for: shared)
        XCTAssertEqual(list.pendingImport, shared)

        let other = dir.appendingPathComponent("Voice Memo.caf")
        try writeAudio(other, seconds: 1)
        list.receiveShared(shared)
        list.receiveShared(other)
        XCTAssertEqual(list.pendingImport, other)
        XCTAssertNil(list.alreadyHere)
    }

    // MARK: Projects nothing was recorded in

    func testBackingOutOfARecordingLeavesNoProject() throws {
        let list = ProjectsViewModel(store: store)
        let project = try XCTUnwrap(list.createProjectForRecording())
        list.projectScreenOpened(project.id)
        list.reload()
        XCTAssertEqual(list.projects.map(\.id), [project.id], "still open")
        list.projectScreenClosed(project.id)
        XCTAssertEqual(list.projects, [])
        XCTAssertFalse(exists(store.directory(for: project.id)))
    }

    /// The screen of the project before is still closing, or its last take is
    /// still being saved, when the red button is pressed: the new project has
    /// to be there for its own screen.
    func testANewRecordingIsNotClearedBeforeItsScreenAppears() async throws {
        let list = ProjectsViewModel(store: store)
        let before = try XCTUnwrap(list.createProjectForRecording())
        list.projectScreenOpened(before.id)
        let project = try XCTUnwrap(list.createProjectForRecording())
        list.projectScreenClosed(before.id)
        XCTAssertEqual(list.projects.map(\.id), [project.id], "only the one that was backed out of goes")
        NotificationCenter.default.post(name: .projectSavedInBackground, object: before.id)
        XCTAssertNotNil(list.projectToOpen(project.id))
        // Backing out of this one, too, still clears it.
        list.projectScreenOpened(project.id)
        list.projectScreenClosed(project.id)
        XCTAssertEqual(list.projects, [])
    }

    /// iOS closes the app when its microphone access is changed in Settings:
    /// the project that was open then goes at the next launch, unless there is
    /// something in it.
    func testAnEmptyRecordingLeftOpenGoesAtTheNextLaunch() throws {
        let list = ProjectsViewModel(store: store)
        let empty = try XCTUnwrap(list.createProjectForRecording())
        list.projectScreenOpened(empty.id)
        let recorded = try XCTUnwrap(list.createProjectForRecording())
        try writeAudio(store.recordingTempURL(project: recorded.id), seconds: 0.1)
        let setUp = try XCTUnwrap(list.createProject(named: nil, mode: .simple))

        let key = "syncLocallyDeletedProjects", before = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(before, forKey: key) }
        ProjectsViewModel.removeLeftoverRecordings(in: store)
        XCTAssertEqual(Set(store.loadLibrary().projects.map(\.id)), [recorded.id, setUp.id])
        // For sync it went when it was last touched, so a take recorded into it
        // on another device since then is newer and brings it back.
        let removed = UserDefaults.standard.dictionary(forKey: key)?[empty.id.uuidString] as? Double
        XCTAssertEqual(try XCTUnwrap(removed), empty.updatedAt.timeIntervalSince1970, accuracy: 0.001)
        // Only once: nothing is remembered any more, not even with its take gone.
        try FileManager.default.removeItem(at: store.recordingTempURL(project: recorded.id))
        ProjectsViewModel.removeLeftoverRecordings(in: store)
        XCTAssertEqual(store.loadLibrary().projects.count, 2)
    }

    /// The take is written along with the name its screen knew. A new name from
    /// the list waits for that.
    func testRenamingWhileATakeIsBeingSaved() async throws {
        var song = try store.create(mode: .full)
        song.tracks[0].kind = .drums
        song.tracks[0].drumHits = [DrumHit(time: 0.2, pad: 0)]
        try store.save(song)
        let list = ProjectsViewModel(store: store)
        let screen = ProjectViewModel(project: song, store: store)
        screen.activate()
        screen.close()
        XCTAssertTrue(ProjectViewModel.isSavingInBackground(song.id), "the drums are being rendered")
        list.rename(song, to: "Not this one")
        list.rename(song, to: "Renamed")
        list.reload()
        XCTAssertEqual(list.projects.first { $0.id == song.id }?.name, "Renamed")
        await waitUntil("the name is saved") { (try? store.load(id: song.id))?.name == "Renamed" && !ProjectViewModel.isSavingInBackground(song.id) }
        XCTAssertEqual(try store.load(id: song.id).name, "Renamed")
        XCTAssertNotNil(try store.load(id: song.id).tracks[0].audioFileName, "and so is the take")
    }

    /// Deleted for good on another device while the new name was being typed.
    func testRenamingAProjectThatIsGone() throws {
        let song = try store.create()
        let list = ProjectsViewModel(store: store)
        try store.delete(id: song.id)
        list.rename(song, to: "Renamed")
        XCTAssertNil(list.errorMessage)
        XCTAssertFalse(list.projects.contains { $0.id == song.id })
    }

    func testProjectsWithSomethingInThemStay() throws {
        let list = ProjectsViewModel(store: store)
        func close(_ project: Project) {
            list.projectScreenOpened(project.id)
            list.projectScreenClosed(project.id)
        }

        let recorded = try XCTUnwrap(list.createProjectForRecording())
        try saveTake(in: recorded.id, track: 0, seconds: 0.1)
        close(recorded)

        // A take that couldn't be saved yet is waiting to be recovered.
        let waiting = try XCTUnwrap(list.createProjectForRecording())
        try writeAudio(store.recordingTempURL(project: waiting.id), seconds: 0.1)
        close(waiting)

        let renamed = try XCTUnwrap(list.createProjectForRecording())
        list.rename(renamed, to: "Tomorrow's idea")
        close(renamed)

        let deletedTake = try XCTUnwrap(list.createProjectForRecording())
        try saveTake(in: deletedTake.id, track: 0, seconds: 0.1)
        var binned = try store.load(id: deletedTake.id)
        try store.binTrack(&binned, index: 0)
        close(deletedTake)

        // Set up on purpose with New Project.
        let setUp = try XCTUnwrap(list.createProject(named: nil, mode: .simple))
        close(setUp)

        XCTAssertEqual(Set(list.projects.map(\.id)), [recorded.id, waiting.id, renamed.id, deletedTake.id, setUp.id])
    }

    // MARK: Replaced by iCloud

    /// The bin leads to the copies sync keeps of what it replaced here.
    func testAVersionReplacedByICloudCanBeRecovered() throws {
        let name = "Duet \(UUID().uuidString.prefix(6))"
        let project = try store.create(name: name)
        try saveTake(in: project.id, track: 0, seconds: 1)
        try SafetyCopies.make(of: project.id, in: store)
        // The other device's version doesn't have the take.
        var newer = try store.load(id: project.id)
        newer.tracks[0] = Track(index: 0)
        newer.durationSeconds = 0
        try store.save(newer)
        try FileManager.default.removeItem(at: store.audioURL(project: project.id, track: 0))

        let list = ProjectsViewModel(store: store)
        let copy = try XCTUnwrap(list.safetyCopies.first { $0.projectID == project.id })
        XCTAssertGreaterThan(list.binCount, 0, "the bin isn't shown as empty")
        XCTAssertTrue(list.recover(copy), list.errorMessage ?? "")

        let recovered = try XCTUnwrap(list.projects.first { $0.name == name + " (Recovered)" })
        XCTAssertNotEqual(recovered.id, project.id)
        XCTAssertEqual(recovered.durationSeconds, 1, accuracy: 0.01)
        XCTAssertTrue(exists(store.audioURL(project: recovered.id, track: 0)))
        XCTAssertTrue(list.projects.contains { $0.id == project.id }, "the current version stays")
        XCTAssertFalse(list.safetyCopies.contains { $0.projectID == project.id })
    }

    func testAReplacedVersionCanBeDeletedForGood() throws {
        let project = try store.create(name: "Duet")
        try SafetyCopies.make(of: project.id, in: store)
        let list = ProjectsViewModel(store: store)
        let copy = try XCTUnwrap(list.safetyCopies.first { $0.projectID == project.id })
        list.deletePermanently(copy)
        XCTAssertFalse(list.safetyCopies.contains { $0.projectID == project.id })
        XCTAssertEqual(list.projects.map(\.id), [project.id])
    }

    // MARK: Projects that can't be read

    func testAnUnreadableProjectIsListedAndLeftAlone() throws {
        let project = try store.create(name: "From a newer version")
        let url = store.metadataURL(for: project.id)
        let written = Data(try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: "\"kind\" : \"audio\"", with: "\"kind\" : \"synth\"").utf8)
        try written.write(to: url)

        let list = ProjectsViewModel(store: store)
        XCTAssertEqual(list.projects, [])
        XCTAssertEqual(list.unreadable.map(\.displayName), ["From a newer version"])
        XCTAssertEqual(list.binCount, 0 + list.safetyCopies.count)
        XCTAssertEqual(list.projectsWithRoom, [], "nothing can be imported into it")
        XCTAssertEqual(try Data(contentsOf: url), written)

        list.deletePermanently(id: project.id, name: "From a newer version")
        XCTAssertEqual(list.unreadable, [])
        XCTAssertNil(list.errorMessage)
    }

    // MARK: No projects folder

    func testNothingIsRecordedIntoTemporaryStorage() throws {
        // A file where the folder should go stands in for a full disk.
        let support = dir.appendingPathComponent("Support")
        try Data([1]).write(to: support)
        let root = support.appendingPathComponent("Projects")
        let fallback = dir.appendingPathComponent("tmp/Projects")

        let list = ProjectsViewModel(store: ProjectsViewModel.makeStore(root: root, oldFallback: fallback))
        XCTAssertNotNil(list.errorMessage, "says so at launch")
        list.errorMessage = nil
        XCTAssertNil(list.createProjectForRecording())
        XCTAssertNotNil(list.errorMessage, "and when trying to record")
        XCTAssertFalse(exists(fallback))

        // Once there's room, recording works without restarting the app.
        try FileManager.default.removeItem(at: support)
        XCTAssertNotNil(list.createProjectForRecording())
        XCTAssertTrue(exists(root))
    }

    /// Earlier versions recorded into temporary storage when that happened.
    func testProjectsLeftInTemporaryStorageComeBack() throws {
        let fallback = try ProjectStore(rootURL: dir.appendingPathComponent("tmp/Projects"))
        let stranded = try fallback.create(name: "Stranded")
        let list = ProjectsViewModel(store: ProjectsViewModel.makeStore(root: store.rootURL, oldFallback: fallback.rootURL))
        XCTAssertEqual(list.projects.map(\.id), [stranded.id])
        XCTAssertNil(list.errorMessage)
        XCTAssertFalse(exists(fallback.rootURL))
    }
}
