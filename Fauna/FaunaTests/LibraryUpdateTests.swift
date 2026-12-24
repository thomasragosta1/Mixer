import XCTest
import CoreGraphics
@testable import Fauna

/// Publishing new animals, and keeping enough unmet animals ready for offline reading.
@MainActor
final class LibraryUpdateTests: XCTestCase {
    private func onboarded(_ library: [Animal]) -> AppStore {
        let store = AppStore(library: library, fileURL: nil)
        store.completeOnboarding()
        return store
    }

    private func renamed(_ a: Animal, _ id: String) throws -> Animal {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: Any])
        json["id"] = id
        json["name"] = a.name + " " + id
        json["wikipediaTitle"] = a.wikipediaTitle + " " + id
        return try JSONDecoder().decode(Animal.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testNewlyPublishedAnimalsJoinTheQueue() throws {
        let all = AnimalLibrary.load()
        let store = onboarded(Array(all.prefix(40)))
        let today = store.currentAnimal?.id
        let added = try (0..<5).map { try renamed(all[$0], "new\($0)") }
        store.applyLibrary(Array(all.prefix(40)) + added)
        XCTAssertEqual(store.library.count, 45)
        for a in added { XCTAssertTrue(store.state.queue.contains(a.id), a.id) }
        XCTAssertEqual(store.currentAnimal?.id, today, "today's animal doesn't change")
    }

    private func moved(_ a: Animal, to regions: [Region]) throws -> Animal {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: Any])
        json["regions"] = regions.map(\.rawValue)
        return try JSONDecoder().decode(Animal.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testAnAnimalAnUpdateMovesOutOfTheFocusLeavesTheQueue() throws {
        let all = AnimalLibrary.load()
        let store = AppStore(library: all, fileURL: nil)
        store.setFocus(groups: [], regions: [.naEast])
        store.completeOnboarding()
        let leaving = try XCTUnwrap(store.state.queue.first)
        let arriving = try XCTUnwrap(all.first { !$0.regions.contains(.naEast) && !store.metIDs.contains($0.id) })
        let updated = try all.map { a -> Animal in
            if a.id == leaving { return try moved(a, to: [.oceania]) }
            if a.id == arriving.id { return try moved(a, to: a.regions + [.naEast]) }
            return a
        }
        store.applyLibrary(updated)
        XCTAssertFalse(store.state.queue.contains(leaving), "no longer in the focus")
        XCTAssertTrue(store.state.queue.contains(arriving.id), "now in the focus")
    }

    func testTheAnimalPromisedForTomorrowStaysWhenAnUpdateMovesIt() throws {
        let all = AnimalLibrary.load()
        let store = AppStore(library: all, fileURL: nil)
        store.setFocus(groups: [], regions: [.naEast])
        store.completeOnboarding()
        store.markQuizPassed(try XCTUnwrap(store.currentAnimal))
        let reserved = try XCTUnwrap(store.reserveNext()).id
        XCTAssertTrue(store.isWaitingForTomorrow)
        let updated = try all.map { $0.id == reserved ? try moved($0, to: [.oceania]) : $0 }
        store.applyLibrary(updated)
        XCTAssertEqual(store.state.queue.first, reserved, "tomorrow's animal is still tomorrow's")
    }

    func testARevisitSkipsAnAnimalAnUpdateRemoved() throws {
        let library = Array(AnimalLibrary.load().prefix(25))
        let store = onboarded(library)
        // Every animal met, the first longest ago, and the app last opened yesterday.
        var s = store.state
        s.journal = library.enumerated().map { i, a in
            JournalEntry(animalID: a.id, date: Calendar.current.date(byAdding: .day, value: i - 40, to: .now)!, source: .daily)
        }
        s.todayChain = [library[library.count - 1].id]
        s.queue = []
        s.dayKey = AppStore.dayKey(for: Calendar.current.date(byAdding: .day, value: -1, to: .now)!)
        store.state = s
        // The animal met longest ago is removed; taking the update starts the new day.
        store.applyLibrary(Array(library.dropFirst()))
        XCTAssertNotNil(store.currentAnimal, "Today is never left empty")
        XCTAssertNotEqual(store.state.todayChain.last, library[0].id)
    }

    func testAMapMovedByAContentUpdateIsDrawnAgain() throws {
        let animal = AnimalLibrary.load()[0]
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(animal)) as? [String: Any])
        json["coordinate"] = ["latitude": animal.coordinate.latitude + 5, "longitude": animal.coordinate.longitude]
        let movedPin = try JSONDecoder().decode(Animal.self, from: JSONSerialization.data(withJSONObject: json))
        json["coordinate"] = ["latitude": animal.coordinate.latitude, "longitude": animal.coordinate.longitude]
        json["mapSpan"] = animal.mapSpan + 10
        let widened = try JSONDecoder().decode(Animal.self, from: JSONSerialization.data(withJSONObject: json))
        let size = CGSize(width: 349, height: 210)
        XCTAssertEqual(RangeSnapshots.key(animal, size), RangeSnapshots.key(animal, size), "an unchanged map keeps its file")
        XCTAssertNotEqual(RangeSnapshots.key(animal, size), RangeSnapshots.key(movedPin, size), "a moved pin draws a new map")
        XCTAssertNotEqual(RangeSnapshots.key(animal, size), RangeSnapshots.key(widened, size), "a new span draws a new map")
        XCTAssertNotEqual(RangeSnapshots.key(animal, size), RangeSnapshots.key(animal, CGSize(width: 300, height: 210)))
    }

    func testSavedMapsAreFreshForThirtyDays() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 24 * 60 * 60
        XCTAssertTrue(RangeSnapshots.isFresh(savedAt: now, now: now))
        XCTAssertTrue(RangeSnapshots.isFresh(savedAt: now - 29 * day, now: now))
        XCTAssertFalse(RangeSnapshots.isFresh(savedAt: now - 30 * day, now: now))
        XCTAssertTrue(RangeSnapshots.isFresh(savedAt: now + 60 * 60, now: now), "a clock set back an hour changes nothing")
        XCTAssertFalse(RangeSnapshots.isFresh(savedAt: now + 40 * day, now: now), "saved while the clock was wrong")
        XCTAssertLessThanOrEqual(OfflineLibrary.mapTarget, 7, "maps are fetched only a little way ahead")
    }

    func testOldMapsAreDeletedAndRecentOnesKept() async throws {
        // Asked once first, so the folder exists.
        await RangeSnapshots.shared.removeExpired()
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
            .appendingPathComponent("RangeMaps", isDirectory: true)
        let old = dir.appendingPathComponent("test-old@1.5,2.5,10.0-349x210-v1.jpg")
        let recent = dir.appendingPathComponent("test-recent@1.5,2.5,10.0-349x210-v1.jpg")
        defer { for file in [old, recent] { try? FileManager.default.removeItem(at: file) } }
        for (file, days) in [(old, 31.0), (recent, 29.0)] {
            try Data("map".utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date.now - days * 24 * 60 * 60],
                                                  ofItemAtPath: file.path)
        }
        await RangeSnapshots.shared.removeExpired()
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path), "a map from 31 days ago is deleted")
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path), "one from 29 days ago is kept")
    }

    func testRemovedAnimalsLeaveTheQueueButNotTheJournal() {
        let all = AnimalLibrary.load()
        let store = onboarded(all)
        let today = store.currentAnimal!.id
        let trimmed = all.filter { $0.id != today && !store.state.queue.prefix(3).contains($0.id) }
        let removedFromQueue = Array(store.state.queue.prefix(3))
        store.applyLibrary(trimmed)
        for id in removedFromQueue { XCTAssertFalse(store.state.queue.contains(id)) }
        XCTAssertTrue(store.state.journal.contains { $0.animalID == today }, "journal history is kept")
        XCTAssertNotNil(store.currentAnimal, "a removed daily animal is replaced")
    }

    func testPublishingTheSameLibraryChangesNothing() {
        let all = AnimalLibrary.load()
        let store = onboarded(all)
        let before = store.state
        store.applyLibrary(all)
        XCTAssertEqual(store.state, before)
    }

    func testAtLeastThirtyUnmetAnimalsAreLinedUpForOffline() {
        let store = onboarded(AnimalLibrary.load())
        let upcoming = store.upcomingForOffline(count: OfflineLibrary.target)
        XCTAssertGreaterThanOrEqual(OfflineLibrary.target, 30)
        XCTAssertEqual(upcoming.count, OfflineLibrary.target)
        XCTAssertEqual(upcoming.first?.id, store.currentAnimal?.id, "today's animal comes first")
        XCTAssertEqual(Set(upcoming.map(\.id)).count, upcoming.count)
        XCTAssertGreaterThanOrEqual(upcoming.dropFirst().filter { !store.metIDs.contains($0.id) }.count, 30)
        XCTAssertEqual(Array(upcoming.dropFirst().prefix(5).map(\.id)), Array(store.state.queue.prefix(5)),
                       "then the animals the daily queue will bring")
    }

    func testOfflineListFollowsUnlocks() {
        let store = onboarded(AnimalLibrary.load())
        let next = store.unlockNext(for: store.currentAnimal!, allowOutsideFocus: true)!
        let upcoming = store.upcomingForOffline(count: 10)
        XCTAssertEqual(upcoming.first?.id, next.id)
        XCTAssertFalse(upcoming.dropFirst().contains { store.metIDs.contains($0.id) })
    }

    func testOnlyCompleteLibrariesAreAccepted() throws {
        let all = AnimalLibrary.load()
        let good = try JSONEncoder().encode(all)
        XCTAssertEqual(ContentSync.decodeLibrary(good)?.count, all.count)
        XCTAssertNil(ContentSync.decodeLibrary(Data("<html>404</html>".utf8)), "an error page is ignored")
        XCTAssertNil(ContentSync.decodeLibrary(good.prefix(good.count / 2)), "a half-downloaded file is ignored")
        XCTAssertNil(ContentSync.decodeLibrary(try JSONEncoder().encode(Array(all.prefix(3)))), "a near-empty library is ignored")
        XCTAssertNil(ContentSync.decodeLibrary(try JSONEncoder().encode(all + [all[0]])), "duplicate ids are rejected")
    }

    func testBundleHashIsStable() {
        XCTAssertEqual(ContentSync.bundleHash().count, 64)
        XCTAssertEqual(ContentSync.bundleHash(), ContentSync.bundleHash())
    }

    func testPublishedFilesComeFromTheLibraryBranch() {
        XCTAssertEqual(ContentSync.baseURL.appendingPathComponent("animals.json").absoluteString,
                       "https://cdn.jsdelivr.net/gh/thomasragosta1/Mixer@library/animals.json")
        XCTAssertTrue(PrivacyPolicy.parts.flatMap(\.paragraphs).contains { $0.contains(ContentSync.baseURL.host()!) },
                      "the privacy policy names the server the library comes from")
    }

    // MARK: Which library wins (see ContentSync)

    private func temporaryFolder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testTheServersAnswerToThisBuildIsUsedAsItIs() throws {
        let all = AnimalLibrary.load()
        // Fewer animals than the bundle, and one it doesn't have: the server's word is final.
        let published = try Array(all.prefix(40)) + [renamed(all[0], "extra")]
        let downloaded = try JSONEncoder().encode(published)
        let chosen = ContentSync.library(bundled: all, downloaded: downloaded, sameBuild: true)
        XCTAssertEqual(chosen.map(\.id), published.map(\.id))
    }

    func testAfterAnAppUpdateTheBundleIsJoinedByTheDownloadedAnimalsItLacks() throws {
        let all = AnimalLibrary.load()
        let extra = try renamed(all[0], "extra")
        // What the build before left behind: an older wording of one bundled animal, an animal
        // the new bundle doesn't have, and none of the animals this build added.
        let older = try renamed(all[1], all[1].id)
        let left: [Animal] = [older] + Array(all[2..<30]) + [extra]
        let downloaded = try JSONEncoder().encode(left)
        let chosen = ContentSync.library(bundled: all, downloaded: downloaded, sameBuild: false)
        XCTAssertEqual(chosen.map(\.id), all.map(\.id) + ["extra"], "the bundle first, then what only the download has")
        XCTAssertEqual(chosen.first(where: { $0.id == older.id })?.name, all[1].name, "the bundle's wording wins")
        XCTAssertEqual(Set(chosen.map(\.id)).count, chosen.count, "no animal twice")
    }

    func testAnAnimalFromADownloadIsStillThereAfterAnAppUpdate() throws {
        let all = AnimalLibrary.load()
        let downloaded = try JSONEncoder().encode(all + [renamed(all[0], "extra")])
        let store = onboarded(ContentSync.library(bundled: all, downloaded: downloaded, sameBuild: false))
        XCTAssertTrue(store.library.contains { $0.id == "extra" })
        XCTAssertEqual(store.library.count, all.count + 1)
    }

    func testADownloadThatIsNotAWholeLibraryIsNeverUsed() throws {
        let all = AnimalLibrary.load()
        let good = try JSONEncoder().encode(all)
        let unusable: [Data?] = [nil, Data(), Data("<html>404</html>".utf8), good.prefix(good.count / 2)]
        for downloaded in unusable {
            for sameBuild in [true, false] {
                let chosen = ContentSync.library(bundled: all, downloaded: downloaded, sameBuild: sameBuild)
                XCTAssertEqual(chosen.map(\.id), all.map(\.id), "the bundled library is used instead")
            }
        }
    }

    func testANewerLibraryFromTheServerIsSavedAndUsed() throws {
        let all = AnimalLibrary.load()
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let newer = try all + [renamed(all[0], "extra")]
        let data = try JSONEncoder().encode(newer)
        guard case .taken(let animals) = ContentSync.take(library: data, into: dir) else {
            return XCTFail("a complete library is taken")
        }
        XCTAssertEqual(animals?.map(\.id), newer.map(\.id))
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent("animals.json")), data, "and kept for the next launch")
    }

    func testTheBundledLibraryComingBackFromTheServerDropsAnOlderDownload() throws {
        let all = AnimalLibrary.load()
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("animals.json")
        // A bad publish that has since been rolled back: the phone still holds it.
        try JSONEncoder().encode(Array(all.prefix(30))).write(to: file)
        let bundled = try Data(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "animals", withExtension: "json")))
        guard case .taken(let animals) = ContentSync.take(library: bundled, into: dir) else {
            return XCTFail("the app's own library is taken")
        }
        XCTAssertEqual(animals?.map(\.id), all.map(\.id), "the app goes back to its own library")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "and the download is gone")
        XCTAssertEqual(ContentSync.take(library: bundled, into: dir), .taken(nil), "with no download left, nothing changes")
    }

    func testABadLibraryFromTheServerNeverReplacesAGoodOne() throws {
        let all = AnimalLibrary.load()
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("animals.json")
        let good = try JSONEncoder().encode(all + [renamed(all[0], "extra")])
        try good.write(to: file)
        let nearEmpty = try JSONEncoder().encode(Array(all.prefix(3)))
        let unusable: [Data] = [Data("<html>404</html>".utf8), good.prefix(good.count / 2), nearEmpty]
        for bad in unusable {
            XCTAssertEqual(ContentSync.take(library: bad, into: dir), .refused)
            XCTAssertEqual(try Data(contentsOf: file), good, "the library already saved is left alone")
        }
    }

    func testALibraryThatCannotBeSavedChangesNothing() throws {
        let all = AnimalLibrary.load()
        let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let data = try JSONEncoder().encode(all + [renamed(all[0], "extra")])
        XCTAssertEqual(ContentSync.take(library: data, into: nowhere), .unsaved)
    }
}
