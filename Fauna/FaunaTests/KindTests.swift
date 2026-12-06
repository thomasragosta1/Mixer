import XCTest
@testable import Fauna

/// Never two of a kind in a row: no two ants, two bears, two frogs.
@MainActor
final class KindTests: XCTestCase {
    private let library = AnimalLibrary.load()
    private func a(_ id: String) -> Animal { library.first { $0.id == id }! }

    func testKinds() {
        XCTAssertTrue(a("leafcutter-ant").isSameKind(as: a("asian-weaver-ant")))
        XCTAssertTrue(a("polar-bear").isSameKind(as: a("grizzly-bear")))
        XCTAssertFalse(a("polar-bear").isSameKind(as: a("red-panda")))
        XCTAssertFalse(a("polar-bear").isSameKind(as: a("polar-bear")), "an animal isn't a repeat of itself")
        XCTAssertEqual(Animal.kind(name: "Spectacled Tortoise", group: .reptile), Animal.kind(name: "Snapping Turtle", group: .reptile))
        XCTAssertEqual(Animal.kind(name: "American Bullfrog", group: .amphibian), Animal.kind(name: "Poison Dart Frog", group: .amphibian))
        XCTAssertNotEqual(Animal.kind(name: "Komodo Dragon", group: .reptile),
                          Animal.kind(name: "Blue Dragon", group: .marineInvertebrate), "a lizard and a sea slug")
    }

    /// Daily animals and unlocked ones, over many days, never repeat a kind back to back.
    func testNoTwoOfAKindInARow() {
        let cal = Calendar.current
        let store = AppStore(fileURL: nil)
        store.setFocus(groups: [], regions: [])
        store.completeOnboarding()
        var order = store.todayAnimals
        for day in 1...150 {
            store.refreshDay(now: cal.date(byAdding: .day, value: day, to: .now)!)
            order.append(contentsOf: store.todayAnimals.suffix(1))
            if day % 3 == 0, let current = store.currentAnimal {
                store.markQuizPassed(current)
                if store.reserveNext() != nil, let next = store.unlockReservedNow(after: current) { order.append(next) }
            }
        }
        XCTAssertGreaterThan(order.count, 150)
        for (x, y) in zip(order, order.dropFirst()) {
            XCTAssertFalse(x.isSameKind(as: y), "\(x.name) then \(y.name)")
        }
    }

    func testSpreadKeepsOrderWhenNothingClashes() {
        let store = AppStore(fileURL: nil)
        let ids = ["polar-bear", "leafcutter-ant", "grizzly-bear", "asian-weaver-ant", "axolotl"]
        let out = store.spread(ids, after: nil)
        XCTAssertEqual(Set(out), Set(ids))
        XCTAssertEqual(out.first, "polar-bear")
        for (x, y) in zip(out, out.dropFirst()) { XCTAssertFalse(a(x).isSameKind(as: a(y))) }
        XCTAssertEqual(store.spread(["axolotl", "polar-bear"], after: nil), ["axolotl", "polar-bear"])
        XCTAssertEqual(store.spread(["grizzly-bear", "axolotl"], after: a("polar-bear")), ["axolotl", "grizzly-bear"])
    }
}
