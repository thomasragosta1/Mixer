import XCTest
@testable import Fauna

/// The daily flow, unlocking, focus, persistence and streaks.
@MainActor
final class StoreTests: XCTestCase {
    private let cal = Calendar.current

    private func onboarded(groups: Set<AnimalGroup> = [], regions: Set<Region> = [], fileURL: URL? = nil) -> AppStore {
        let store = AppStore(fileURL: fileURL)
        store.setFocus(groups: groups, regions: regions)
        store.completeOnboarding()
        return store
    }

    private func day(_ offset: Int) -> Date { cal.date(byAdding: .day, value: offset, to: .now)! }

    /// A kind-and-place pair no animal has, for testing an empty focus.
    private func emptyFocus() -> (AnimalGroup, Region)? {
        let library = AnimalLibrary.load()
        for g in AnimalGroup.allCases {
            for r in Region.allCases where !library.contains(where: { $0.group == g && $0.regions.contains(r) }) { return (g, r) }
        }
        return nil
    }

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("fauna-test-\(UUID().uuidString).json")
    }

    /// The saved form of a state. Dates are stored to the second, so compare what's on disk.
    private func saved(_ state: AppState) -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = .sortedKeys
        return try! e.encode(state)
    }

    /// Invariants that must hold after any sequence of actions.
    private func assertConsistent(_ store: AppStore, file: StaticString = #filePath, line: UInt = #line) {
        let s = store.state
        XCTAssertEqual(Set(s.journal.map(\.animalID)).count, s.journal.count, "journal has duplicates", file: file, line: line)
        XCTAssertTrue(Set(s.todayChain).isSubset(of: store.metIDs), "today's animals missing from journal", file: file, line: line)
        XCTAssertEqual(Set(s.todayChain).count, s.todayChain.count, "an animal appears twice today", file: file, line: line)
        XCTAssertTrue(Set(s.queue).isDisjoint(with: store.metIDs), "queue holds a met animal", file: file, line: line)
        XCTAssertEqual(Set(s.quizPassedIDs).count, s.quizPassedIDs.count, "duplicate quiz passes", file: file, line: line)
    }

    // MARK: Daily flow

    func testNothingHappensBeforeOnboarding() {
        let store = AppStore(fileURL: nil)
        store.refreshDay()
        XCTAssertNil(store.currentAnimal)
        XCTAssertTrue(store.state.journal.isEmpty)
    }

    func testOnboardingAssignsTodaysAnimal() {
        let store = onboarded()
        XCTAssertNotNil(store.currentAnimal)
        XCTAssertEqual(store.state.journal.count, 1)
        XCTAssertEqual(store.state.journal.first?.source, .daily)
        XCTAssertEqual(store.dayNumber, 1)
        assertConsistent(store)
    }

    func testRefreshingTheSameDayKeepsTheAnimal() {
        let store = onboarded()
        let first = store.currentAnimal?.id
        for _ in 0..<20 { store.refreshDay() }
        XCTAssertEqual(store.currentAnimal?.id, first)
        XCTAssertEqual(store.state.journal.count, 1)
    }

    func testNewDayBringsANewAnimal() {
        let store = onboarded()
        let first = store.currentAnimal?.id
        store.refreshDay(now: day(1))
        XCTAssertNotEqual(store.currentAnimal?.id, first)
        XCTAssertEqual(store.state.todayChain.count, 1)
        XCTAssertEqual(store.state.journal.count, 2)
        assertConsistent(store)
    }

    func testEveryAnimalAppearsOnceBeforeAnyRepeat() {
        let store = onboarded()
        var seen = [store.currentAnimal!.id]
        for d in 1..<store.library.count {
            store.refreshDay(now: day(d))
            seen.append(store.currentAnimal!.id)
        }
        XCTAssertEqual(Set(seen).count, store.library.count)
        XCTAssertTrue(store.undiscovered.isEmpty)
        // With everything met, the next day revisits the animal seen longest ago.
        store.refreshDay(now: day(store.library.count))
        XCTAssertEqual(store.currentAnimal?.id, seen.first)
        assertConsistent(store)
    }

    func testUnknownTodayAnimalIsReplaced() {
        let store = onboarded()
        var s = store.state
        s.todayChain = ["an-animal-removed-in-an-update"]
        store.state = s
        XCTAssertNil(store.currentAnimal)
        store.refreshDay()
        XCTAssertNotNil(store.currentAnimal, "Today must not stay empty until midnight")
    }

    // MARK: Unlocking

    func testPassingAQuizUnlocksAnotherAnimal() {
        let store = onboarded()
        let today = store.currentAnimal!
        let next = store.unlockNext(for: today, allowOutsideFocus: true)
        XCTAssertNotNil(next)
        XCTAssertNotEqual(next?.id, today.id)
        XCTAssertEqual(store.currentAnimal?.id, next?.id)
        XCTAssertTrue(store.hasPassedQuiz(today))
        XCTAssertEqual(store.state.journal.last?.source, .unlocked)
        assertConsistent(store)
    }

    func testUnlimitedUnlocksUntilEverythingIsMet() {
        let store = onboarded()
        var unlocked = 0
        while let current = store.currentAnimal, let _ = store.unlockNext(for: current, allowOutsideFocus: true) {
            unlocked += 1
            if unlocked > store.library.count { return XCTFail("unlocking never ends") }
        }
        XCTAssertEqual(unlocked, store.library.count - 1)
        XCTAssertFalse(store.canUnlockAnywhere)
        XCTAssertNil(store.unlockNext(for: store.currentAnimal!, allowOutsideFocus: true))
        XCTAssertEqual(store.state.todayChain.count, store.library.count)
        assertConsistent(store)
    }

    func testUnlockingStaysInsideFocus() {
        let store = onboarded(groups: [.insect], regions: [.naEast])
        let pool = Set(store.focusPool.map(\.id))
        XCTAssertFalse(pool.isEmpty)
        var current = store.currentAnimal!
        while let next = store.unlockNext(for: current, allowOutsideFocus: false) {
            XCTAssertTrue(pool.contains(next.id), "\(next.id) is outside the focus")
            current = next
        }
        XCTAssertFalse(store.canUnlockInFocus)
        // Once the focus is exhausted, the reader can still choose an animal from anywhere.
        XCTAssertNotNil(store.unlockNext(for: current, allowOutsideFocus: true))
        assertConsistent(store)
    }

    func testMarkQuizPassedIsIdempotent() {
        let store = onboarded()
        let a = store.currentAnimal!
        for _ in 0..<5 { store.markQuizPassed(a) }
        XCTAssertEqual(store.state.quizPassedIDs, [a.id])
    }

    // MARK: Focus

    func testEmptyFocusMatchesEverything() {
        let store = AppStore(fileURL: nil)
        XCTAssertEqual(store.focusPool.count, store.library.count)
        XCTAssertFalse(store.hasFocus)
    }

    func testFocusNeedsBothKindAndPlace() {
        let store = AppStore(fileURL: nil)
        store.setFocus(groups: [.insect], regions: [.naEast])
        XCTAssertTrue(store.focusPool.allSatisfy { $0.group == .insect && $0.regions.contains(.naEast) })
        store.setFocus(groups: [.bird, .fish], regions: [])
        XCTAssertTrue(store.focusPool.allSatisfy { [.bird, .fish].contains($0.group) })
    }

    func testFocusQueueOnlyHoldsMatchingUnmetAnimals() {
        let store = onboarded()
        store.setFocus(groups: [.mammal], regions: [])
        XCTAssertFalse(store.state.queue.isEmpty)
        for id in store.state.queue {
            XCTAssertEqual(store.animal(id)?.group, .mammal)
            XCTAssertFalse(store.metIDs.contains(id))
        }
    }

    func testImpossibleFocusStillGivesADailyAnimal() throws {
        let empty = try XCTUnwrap(emptyFocus(), "every kind lives in every place")
        let store = onboarded(groups: [empty.0], regions: [empty.1])
        XCTAssertTrue(store.focusPool.isEmpty)
        XCTAssertNotNil(store.currentAnimal)
        store.refreshDay(now: day(1))
        XCTAssertNotNil(store.currentAnimal)
    }

    func testFocusSummary() {
        let store = AppStore(fileURL: nil)
        XCTAssertEqual(store.focusSummary, "Every animal, everywhere")
        store.setFocus(groups: [.bird], regions: [])
        XCTAssertEqual(store.focusSummary, "Birds")
        store.setFocus(groups: [], regions: [.naEast])
        XCTAssertEqual(store.focusSummary, "Anything in E. North America")
        store.setFocus(groups: [.insect], regions: [.naEast])
        XCTAssertEqual(store.focusSummary, "Insects & Bugs in E. North America")
    }

    // MARK: Persistence

    func testStateSurvivesARelaunch() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = onboarded(groups: [.bird], fileURL: url)
        store.unlockNext(for: store.currentAnimal!, allowOutsideFocus: true)
        store.state.units = .imperial
        let relaunched = AppStore(fileURL: url)
        XCTAssertEqual(saved(relaunched.state), saved(store.state))
        XCTAssertEqual(relaunched.currentAnimal?.id, store.currentAnimal?.id)
    }

    func testCorruptSaveFileStartsFresh() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("not json at all {".utf8).write(to: url)
        let store = AppStore(fileURL: url)
        XCTAssertEqual(store.state, AppState())
    }

    /// Started by iOS before the phone is first unlocked after a restart, the app can see its saved
    /// file but not read it. It must not take that for a first launch and write over the journal.
    func testProgressLockedAtLaunchIsReadLaterAndNeverOverwritten() throws {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let before = onboarded(fileURL: url)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)

        let store = AppStore(fileURL: url)
        XCTAssertTrue(store.savedStateLocked)
        store.completeOnboarding()
        store.readLockedState()
        XCTAssertTrue(store.savedStateLocked, "still locked: nothing to read yet")

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        store.readLockedState()
        XCTAssertFalse(store.savedStateLocked)
        XCTAssertEqual(saved(store.state), saved(before.state))
        // Saving works again.
        store.unlockNext(for: store.currentAnimal!, allowOutsideFocus: true)
        XCTAssertEqual(saved(AppStore(fileURL: url).state), saved(store.state))
    }

    func testANewReaderHasNothingLocked() {
        let url = tempURL()
        XCTAssertFalse(AppStore(fileURL: url).savedStateLocked)
        XCTAssertFalse(AppStore(fileURL: nil).savedStateLocked)
    }

    func testOldOrPartialSaveFilesStillLoad() throws {
        let json = #"{"hasOnboarded":true,"queue":["axolotl"],"focusGroups":["dragon"],"units":"furlongs"}"#
        let state = try JSONDecoder.fauna.decode(AppState.self, from: Data(json.utf8))
        XCTAssertTrue(state.hasOnboarded)
        XCTAssertEqual(state.queue, ["axolotl"])
        XCTAssertEqual(state.focusGroups, [], "unknown kinds are dropped, not fatal")
        XCTAssertEqual(state.units, .automatic, "unknown units fall back to automatic")
        XCTAssertEqual(state.reminderHour, 8)
    }

    func testResetKeepsSettingsAndClearsProgress() {
        let store = onboarded(groups: [.mammal])
        store.state.units = .metric
        store.state.reminderHour = 21
        for _ in 0..<5 { store.unlockNext(for: store.currentAnimal!, allowOutsideFocus: true) }
        store.resetProgress()
        XCTAssertEqual(store.state.journal.count, 1)
        XCTAssertEqual(store.state.todayChain.count, 1)
        XCTAssertTrue(store.state.quizPassedIDs.isEmpty)
        XCTAssertEqual(store.state.units, .metric)
        XCTAssertEqual(store.state.reminderHour, 21)
        XCTAssertEqual(store.state.focusGroups, [.mammal])
        assertConsistent(store)
    }

    /// The confirmation says "today's animal will change", also in a focus that holds only one or two.
    func testResettingBringsADifferentAnimal() {
        let store = onboarded(groups: [.insect], regions: [.arctic])
        for _ in 0..<20 {
            let before = store.currentAnimal?.id
            XCTAssertNotNil(before)
            store.resetProgress()
            XCTAssertNotEqual(store.currentAnimal?.id, before)
            XCTAssertEqual(store.state.journal.count, 1)
            assertConsistent(store)
        }
    }

    // MARK: Journal, streaks, units

    func testStreakCountsConsecutiveDays() {
        let store = AppStore(fileURL: nil)
        var s = AppState()
        s.journal = [0, -1, -2, -4].enumerated().map { i, offset in
            JournalEntry(animalID: store.library[i].id, date: day(offset), source: .daily)
        }
        store.state = s
        XCTAssertEqual(store.streak, 3, "the gap two days ago ends the streak")
    }

    func testStreakSurvivesUntilTodaysAnimalIsOpened() {
        let store = AppStore(fileURL: nil)
        var s = AppState()
        s.journal = [-1, -2].enumerated().map { i, offset in
            JournalEntry(animalID: store.library[i].id, date: day(offset), source: .daily)
        }
        store.state = s
        XCTAssertEqual(store.streak, 2)
    }

    func testJournalIsNewestFirstAndSkipsRemovedAnimals() {
        let store = AppStore(fileURL: nil)
        var s = AppState()
        s.journal = [
            JournalEntry(animalID: "axolotl", date: day(-3), source: .daily),
            JournalEntry(animalID: "no-longer-exists", date: day(-2), source: .daily),
            JournalEntry(animalID: "okapi", date: day(-1), source: .daily),
        ]
        store.state = s
        XCTAssertEqual(store.journalAnimals.map(\.animal.id), ["okapi", "axolotl"])
    }

    func testQuizzesToTakeListsJournalAnimalsNotYetPassed() {
        let store = AppStore(fileURL: nil)
        var s = AppState()
        s.journal = [
            JournalEntry(animalID: "axolotl", date: day(-3), source: .daily),
            JournalEntry(animalID: "okapi", date: day(-2), source: .daily),
            JournalEntry(animalID: "platypus", date: day(-1), source: .daily),
        ]
        s.quizPassedIDs = ["okapi"]
        store.state = s
        XCTAssertEqual(store.quizzesToTake.map(\.animal.id), ["platypus", "axolotl"])
        XCTAssertEqual(store.quizzesCompleted.map(\.animal.id), ["okapi"])
        s.quizPassedIDs = ["okapi", "axolotl", "platypus"]
        store.state = s
        XCTAssertTrue(store.quizzesToTake.isEmpty)
        XCTAssertEqual(store.quizzesCompleted.count, 3)
    }

    func testTheReservedNextAnimalIsTheOneThatArrives() {
        let store = onboarded()
        let today = store.currentAnimal!
        store.markQuizPassed(today)
        let next = store.reserveNext()
        XCTAssertNotNil(next)
        XCTAssertEqual(store.reservedNext?.id, next?.id)
        XCTAssertEqual(store.reserveNext()?.id, next?.id, "reserving again keeps the same animal")
        XCTAssertTrue(store.isWaitingForTomorrow)
        XCTAssertEqual(store.currentAnimal?.id, today.id, "nothing unlocks until asked")
        XCTAssertFalse(store.metIDs.contains(next!.id), "the hidden animal isn't in the journal yet")
        XCTAssertEqual(store.unlockReservedNow(after: today)?.id, next?.id, "unlocking now brings the blurred one")
        XCTAssertFalse(store.isWaitingForTomorrow)
        assertConsistent(store)
    }

    func testOnlyAPassedQuizUnlocksTheReservedAnimal() {
        let store = onboarded()
        store.markQuizPassed(store.currentAnimal!)
        let reserved = store.reserveNext()!
        // The day rolls over with the quiz results still on screen: the hidden animal arrives.
        store.refreshDay(now: day(1))
        XCTAssertEqual(store.currentAnimal?.id, reserved.id)
        let met = store.metIDs
        XCTAssertNil(store.unlockReservedNow(after: reserved), "its own quiz hasn't been taken")
        XCTAssertFalse(store.hasPassedQuiz(reserved), "arriving doesn't count as passing")
        XCTAssertEqual(store.metIDs, met, "and nothing else was unlocked")
    }

    func testTheReservedNextAnimalArrivesTomorrow() {
        let store = onboarded()
        store.markQuizPassed(store.currentAnimal!)
        let next = store.reserveNext()
        store.refreshDay(now: day(1))
        XCTAssertEqual(store.currentAnimal?.id, next?.id, "tomorrow's animal is the one shown blurred")
        XCTAssertFalse(store.isWaitingForTomorrow)
    }

    func testMissedDaysDontPileUp() {
        let store = onboarded()
        let monday = store.state.journal.count
        let noon = Calendar.current.startOfDay(for: .now).addingTimeInterval(12 * 3600)
        // Skip Tuesday entirely; open on Wednesday: one new animal, not one for Tuesday too.
        store.refreshDay(now: noon.addingTimeInterval(2 * 86_400))
        XCTAssertEqual(store.state.journal.count, monday + 1)
        // A week away still brings just one.
        store.refreshDay(now: noon.addingTimeInterval(9 * 86_400))
        XCTAssertEqual(store.state.journal.count, monday + 2)
        // Opening several times on the same day changes nothing.
        store.refreshDay(now: noon.addingTimeInterval(9 * 86_400 + 3600))
        XCTAssertEqual(store.state.journal.count, monday + 2)
        XCTAssertEqual(store.todayAnimals.count, 1)
        assertConsistent(store)
    }

    func testBookmarksToggleNewestFirstAndSurviveReset() throws {
        let store = onboarded()
        let a = store.library[0], b = store.library[1]
        store.toggleBookmark(a)
        store.toggleBookmark(b)
        XCTAssertEqual(store.bookmarkedAnimals.map(\.id), [b.id, a.id])
        XCTAssertTrue(store.isBookmarked(a))
        store.toggleBookmark(a)
        XCTAssertFalse(store.isBookmarked(a))
        XCTAssertEqual(store.bookmarkedAnimals.map(\.id), [b.id])
        let back = try JSONDecoder.fauna.decode(AppState.self, from: JSONEncoder.fauna.encode(store.state))
        XCTAssertEqual(back.bookmarkedIDs, [b.id])
        store.resetProgress()
        XCTAssertEqual(store.state.bookmarkedIDs, [b.id], "favourites aren't progress")
    }

    func testDayKeyIsZeroPadded() {
        var greg = Calendar(identifier: .gregorian)
        greg.timeZone = .autoupdatingCurrent
        let date = greg.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: 12))!
        XCTAssertEqual(AppStore.dayKey(for: date), "2026-01-05")
    }

    /// Keys are Gregorian whatever calendar the phone shows, and keys an earlier version wrote
    /// in the phone's own calendar are rewritten once, without touching Gregorian ones.
    func testDayKeysAreGregorianWhateverThePhoneCalendar() {
        var greg = Calendar(identifier: .gregorian)
        greg.timeZone = .autoupdatingCurrent
        let now = greg.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 9))!
        XCTAssertEqual(AppStore.dayKey(for: now), "2026-12-12")
        for id in [Calendar.Identifier.buddhist, .japanese, .islamicUmmAlQura, .hebrew, .persian, .republicOfChina] {
            var phone = Calendar(identifier: id)
            phone.timeZone = .autoupdatingCurrent
            let c = phone.dateComponents([.year, .month, .day], from: now)
            let legacy = String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
            XCTAssertEqual(AppStore.gregorianKey(legacy, phone: phone, now: now), "2026-12-12", "\(id)")
            XCTAssertEqual(AppStore.gregorianKey("2026-12-12", phone: phone, now: now), "2026-12-12",
                           "\(id): a Gregorian key is never rewritten again")
        }
        XCTAssertEqual(AppStore.gregorianKey("2569-12-12", phone: greg, now: now), "2569-12-12",
                       "nothing to rewrite on a Gregorian phone")
        XCTAssertEqual(AppStore.gregorianKey("", now: now), "")
    }

    func testMeasuredFollowsTheUnitsSetting() {
        let store = AppStore(fileURL: nil)
        store.state.units = .imperial
        XCTAssertEqual(store.measured("Up to ~30 m"), "Up to ~98 ft")
        store.state.units = .metric
        XCTAssertEqual(store.measured("Up to ~30 m"), "Up to ~30 m")
    }

    func testEachKindOfUnitCanBeSwitchedOnItsOwn() {
        let store = AppStore(fileURL: nil)
        store.state.setAllUnits(.metric)
        store.state.setUnitOverride(.weight, .imperial)
        let text = "It weighs 70 kg, is 2 m long and travels 250 km at 40 km/h"
        XCTAssertEqual(store.measured(text), "It weighs 155 lb, is 2 m long and travels 250 km at 40 km/h")
        store.state.setUnitOverride(.distance, .imperial)
        XCTAssertEqual(store.measured(text), "It weighs 155 lb, is 2 m long and travels 155 mi at 25 mph")
        store.state.setUnitOverride(.length, .imperial)
        XCTAssertEqual(store.measured(text), "It weighs 155 lb, is 6.6 ft long and travels 155 mi at 25 mph")
        XCTAssertEqual(store.imperialKinds, Set(MeasureKind.allCases))
        store.state.setAllUnits(.metric)
        XCTAssertEqual(store.measured(text), text, "the all-units switch clears per-kind choices")
        XCTAssertNil(store.state.weightUnits)
    }

    func testPerKindUnitsPersistAndOldSavesHaveNone() throws {
        var s = AppState()
        s.units = .imperial
        s.setUnitOverride(.length, .metric)
        let back = try JSONDecoder.fauna.decode(AppState.self, from: JSONEncoder.fauna.encode(s))
        XCTAssertEqual(back.lengthUnits, .metric)
        XCTAssertNil(back.weightUnits)
        let old = try JSONDecoder.fauna.decode(AppState.self, from: Data(#"{"units":"imperial"}"#.utf8))
        XCTAssertEqual(old.units, .imperial)
        XCTAssertNil(old.lengthUnits)
        XCTAssertNil(old.distanceUnits)
    }

    func testDemoStore() {
        let store = AppStore.demo()
        XCTAssertEqual(store.currentAnimal?.id, "red-panda")
        XCTAssertEqual(store.metIDs.count, 12)
        XCTAssertEqual(store.streak, 12)
        XCTAssertTrue(store.hasPassedQuiz(store.animal("axolotl")!))
        XCTAssertFalse(store.hasPassedQuiz(store.animal("red-panda")!))
        assertConsistent(store)
    }

    func testUpcomingAnimalsFollowTheQueue() {
        let store = onboarded()
        let upcoming = store.upcomingDailyAnimals(count: 30).map(\.id)
        XCTAssertEqual(upcoming, Array(store.state.queue.prefix(30)))
        store.refreshDay(now: day(1))
        XCTAssertEqual(store.currentAnimal?.id, upcoming.first, "tomorrow's notification names tomorrow's animal")
    }

    // MARK: Stress

    /// Thousands of random actions in random order; the store must stay consistent throughout.
    func testRandomActionsKeepTheStoreConsistent() {
        let store = onboarded()
        var offset = 0
        for step in 0..<3_000 {
            switch Int.random(in: 0..<10) {
            case 0, 1, 2:
                if let a = store.currentAnimal { store.unlockNext(for: a, allowOutsideFocus: Bool.random()) }
            case 3, 4:
                offset += Int.random(in: 0...2)
                store.refreshDay(now: day(offset))
            case 5:
                store.setFocus(groups: Set(AnimalGroup.allCases.filter { _ in Int.random(in: 0..<4) == 0 }),
                               regions: Set(Region.allCases.filter { _ in Int.random(in: 0..<5) == 0 }))
            case 6:
                if let a = store.library.randomElement() { store.markQuizPassed(a) }
            case 7:
                if Int.random(in: 0..<40) == 0 { store.resetProgress() }
            case 8:
                store.state.units = UnitPreference.allCases.randomElement()!
            default:
                _ = (store.streak, store.dayNumber, store.journalAnimals.count, store.focusSummary)
            }
            assertConsistent(store)
            XCTAssertNotNil(store.currentAnimal, "Today went empty at step \(step)")
            if store.currentAnimal == nil { return }
        }
    }

    /// Saving and loading in a tight loop never loses or corrupts progress.
    func testRepeatedSaveAndLoad() {
        let url = tempURL()
        defer { try? FileManager.default.removeItem(at: url) }
        var store = onboarded(fileURL: url)
        for _ in 0..<100 {
            store.unlockNext(for: store.currentAnimal!, allowOutsideFocus: true)
            let expected = store.state
            store = AppStore(fileURL: url)
            XCTAssertEqual(saved(store.state), saved(expected))
        }
    }
}
