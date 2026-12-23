import XCTest
@testable import Fauna

/// Hidden highlights, the streak once every animal has been met, a focus change while the next
/// animal is promised, and what the daily reminders say.
@MainActor
final class StoreFixesTests: XCTestCase {
    private let cal = Calendar.current

    private func onboarded() -> AppStore {
        let store = AppStore(fileURL: nil)
        store.completeOnboarding()
        return store
    }

    private func day(_ offset: Int) -> Date { cal.date(byAdding: .day, value: offset, to: .now)! }

    // MARK: Highlights

    func testAHiddenHighlightIsShownAgainNotRemoved() {
        let store = AppStore(fileURL: nil)
        let animal = store.library[0]
        store.toggleHighlight(animal, section: "life", sentence: "First sentence.")
        store.toggleHighlight(animal, section: "life", sentence: "Second sentence.")
        store.state.showHighlights = false

        // The sentence looks plain, so the tap is meant to highlight it.
        store.toggleHighlight(animal, section: "life", sentence: "First sentence.")
        XCTAssertTrue(store.state.showHighlights, "highlights come back")
        XCTAssertTrue(store.isHighlighted(animal, section: "life", sentence: "First sentence."),
                      "a highlight the reader couldn't see is kept")
        XCTAssertTrue(store.isHighlighted(animal, section: "life", sentence: "Second sentence."))

        store.toggleHighlight(animal, section: "life", sentence: "First sentence.")
        XCTAssertFalse(store.isHighlighted(animal, section: "life", sentence: "First sentence."),
                       "once it can be seen, a tap removes it")
        XCTAssertTrue(store.isHighlighted(animal, section: "life", sentence: "Second sentence."))
        XCTAssertTrue(store.state.showHighlights)
    }

    func testANewHighlightTurnsHiddenHighlightsBackOn() {
        let store = AppStore(fileURL: nil)
        let animal = store.library[0]
        store.state.showHighlights = false
        store.toggleHighlight(animal, section: "home", sentence: "A sentence.")
        XCTAssertTrue(store.state.showHighlights)
        XCTAssertTrue(store.isHighlighted(animal, section: "home", sentence: "A sentence."))
    }

    // MARK: Streak

    func testStreakKeepsGrowingOnceEveryAnimalHasBeenMet() {
        let store = AppStore(fileURL: nil)
        let count = store.library.count
        var s = AppState()
        s.hasOnboarded = true
        // One animal a day, the last of them yesterday. Saved before visited days were kept.
        s.journal = store.library.enumerated().map { i, a in
            JournalEntry(animalID: a.id, date: day(i - count), source: .daily)
        }
        s.dayKey = AppStore.dayKey(for: day(-1))
        store.state = s
        XCTAssertEqual(store.streak, count)

        // Today revisits the animal met longest ago, which moves its journal entry to today.
        store.refreshDay()
        XCTAssertEqual(store.currentAnimal?.id, store.library[0].id)
        XCTAssertEqual(store.state.journal.count, count)
        XCTAssertEqual(store.streak, count + 1, "the day the revisited animal came from still counts")

        store.refreshDay(now: day(1))
        XCTAssertEqual(store.currentAnimal?.id, store.library[1].id)
        XCTAssertEqual(store.streak, count + 1, "and tomorrow's revisit takes nothing away either")

        store.resetProgress()
        XCTAssertEqual(store.streak, 1, "starting over starts the streak over")
    }

    func testEachDayOpenedIsRememberedOnce() {
        let store = onboarded()
        let today = AppStore.dayKey(for: .now)
        XCTAssertEqual(store.state.visitedDays, [today])
        store.refreshDay()
        store.unlockNext(for: store.currentAnimal!, allowOutsideFocus: true)
        XCTAssertEqual(store.state.visitedDays, [today])
        store.refreshDay(now: day(1))
        XCTAssertEqual(store.state.visitedDays, [today, AppStore.dayKey(for: day(1))])
    }

    func testSavesFromBeforeVisitedDaysStillLoad() throws {
        let json = #"{"hasOnboarded":true,"queue":["axolotl"],"bookmarkedIDs":["okapi"],"highlights":{"okapi":["life|One."]},"journal":[{"animalID":"okapi","date":"2026-01-05T12:00:00Z","source":"daily"}]}"#
        let old = try JSONDecoder.fauna.decode(AppState.self, from: Data(json.utf8))
        XCTAssertEqual(old.visitedDays, [])
        XCTAssertEqual(old.journal.map(\.animalID), ["okapi"])
        XCTAssertEqual(old.queue, ["axolotl"])
        XCTAssertEqual(old.bookmarkedIDs, ["okapi"])
        XCTAssertEqual(old.highlights, ["okapi": ["life|One."]])

        var s = old
        s.visitedDays = ["2026-01-04"]
        let back = try JSONDecoder.fauna.decode(AppState.self, from: JSONEncoder.fauna.encode(s))
        XCTAssertEqual(back, s)
    }

    // MARK: Focus

    func testChangingFocusKeepsTheAnimalPromisedForTomorrow() {
        let store = onboarded()
        let today = store.currentAnimal!
        store.markQuizPassed(today)
        let reserved = store.reserveNext()!
        XCTAssertTrue(store.isWaitingForTomorrow)

        // A focus the promised animal isn't part of.
        let other = AnimalGroup.allCases.first { $0 != reserved.group && $0 != today.group }!
        store.setFocus(groups: [other], regions: [])
        XCTAssertEqual(store.state.queue.first, reserved.id, "the blurred animal is still the next one")
        XCTAssertEqual(store.reservedNext?.id, reserved.id)
        XCTAssertEqual(Set(store.state.queue).count, store.state.queue.count, "and it is queued only once")
        for id in store.state.queue.dropFirst() {
            XCTAssertEqual(store.animal(id)?.group, other, "everything after it follows the new focus")
        }

        // Back to the old focus: still the same animal, and it is the one that arrives.
        store.setFocus(groups: [], regions: [])
        XCTAssertEqual(store.reservedNext?.id, reserved.id)
        XCTAssertEqual(Set(store.state.queue).count, store.state.queue.count)
        store.refreshDay(now: day(1))
        XCTAssertEqual(store.currentAnimal?.id, reserved.id)
    }

    /// Two frogs never follow each other while there's a choice, but the one already shown blurred,
    /// and named by the reminder, has been promised.
    func testThePromisedAnimalArrivesEvenWhenItIsOfTodaysKind() {
        let store = AppStore(fileURL: nil)
        // Frogs and toads only.
        store.setFocus(groups: [.amphibian], regions: [.southAmerica])
        store.completeOnboarding()
        let today = store.currentAnimal!
        store.markQuizPassed(today)
        let reserved = store.reserveNext()!
        XCTAssertTrue(reserved.isSameKind(as: today))

        store.setFocus(groups: [], regions: [])
        // One animal fewer, so it counts as an update.
        store.applyLibrary(store.library.filter { $0.id != "red-panda" })
        XCTAssertEqual(store.reservedNext?.id, reserved.id, "an update doesn't move it either")
        store.refreshDay(now: day(1))
        XCTAssertEqual(store.currentAnimal?.id, reserved.id)
    }

    func testWithNothingPromisedAFocusChangeRebuildsTheWholeQueue() {
        let store = onboarded()
        XCTAssertFalse(store.isWaitingForTomorrow)
        store.setFocus(groups: [.bird], regions: [])
        XCTAssertFalse(store.state.queue.isEmpty)
        XCTAssertTrue(store.state.queue.allSatisfy { store.animal($0)?.group == .bird })
    }

    // MARK: Reminders

    func testOnlyTomorrowsReminderNamesItsAnimal() {
        let store = onboarded()
        let next = store.upcomingDailyAnimals(count: 1)[0]
        XCTAssertEqual(Reminders.text(daysAhead: 1, store: store).title, "Meet the \(next.name)")
        // Further ahead nobody can say: the queue moves on one animal per day Fauna is opened.
        for offset in [2, 3, 30] {
            let text = Reminders.text(daysAhead: offset, store: store)
            XCTAssertEqual(text.title, "A new animal is waiting")
            XCTAssertEqual(text.body, "Today's creature is ready for you.")
        }
        // After missed days, the next open still brings the animal that reminder named.
        store.refreshDay(now: day(3))
        XCTAssertEqual(store.currentAnimal?.id, next.id)
    }

    func testOnceEveryAnimalHasBeenMetTheRemindersPromiseAnOldFriend() {
        let store = AppStore(fileURL: nil)
        let count = store.library.count
        var s = AppState()
        s.hasOnboarded = true
        s.journal = store.library.enumerated().map { i, a in
            JournalEntry(animalID: a.id, date: day(i - count), source: .daily)
        }
        store.state = s
        store.refreshDay()
        XCTAssertTrue(store.undiscovered.isEmpty)
        XCTAssertNotNil(store.currentAnimal, "a revisit")
        XCTAssertTrue(store.upcomingDailyAnimals(count: 1).isEmpty)
        for offset in [1, 2, 30] {
            let text = Reminders.text(daysAhead: offset, store: store)
            XCTAssertEqual(text.title, "An old friend is waiting")
            XCTAssertEqual(text.body, "Today's creature is ready for you.")
        }
    }

    func testRemindersAreGenericWhenNoAnimalIsQueued() {
        let store = AppStore(fileURL: nil)
        XCTAssertEqual(Reminders.text(daysAhead: 1, store: store).title, "A new animal is waiting")
    }

    func testTheReminderGivesTheTaglineInTheReadersUnits() throws {
        let store = AppStore(fileURL: nil)
        guard let animal = store.library.first(where: { UnitText.localize($0.tagline, imperial: true) != $0.tagline }) else {
            throw XCTSkip("no tagline has a measurement in it")
        }
        var s = AppState()
        s.queue = [animal.id]
        s.units = .imperial
        store.state = s
        XCTAssertEqual(Reminders.text(daysAhead: 1, store: store).body,
                       "\(UnitText.localize(animal.tagline, imperial: true)). \(animal.readingMinutes)-minute read.")
        store.state.units = .metric
        XCTAssertEqual(Reminders.text(daysAhead: 1, store: store).body,
                       "\(animal.tagline). \(animal.readingMinutes)-minute read.")
    }
}
