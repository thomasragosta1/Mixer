import XCTest
import UIKit
@testable import Fauna

final class SizeComparisonTests: XCTestCase {
    private func fact(_ label: String, _ value: String) -> Fact { Fact(label: label, value: value) }

    func testParsesTheTopOfARange() {
        XCTAssertEqual(SizeComparison.parse("50–64 cm + tail", kind: .length)!, 0.64, accuracy: 0.0001)
        XCTAssertEqual(SizeComparison.parse("Up to 1,000–1,500 kg", kind: .weight)!, 1500, accuracy: 0.01)
        XCTAssertEqual(SizeComparison.parse("30–35 g, queens up to 80 g", kind: .weight)!, 0.035, accuracy: 0.0001)
        XCTAssertEqual(SizeComparison.parse("Males up to about 6 m", kind: .length)!, 6, accuracy: 0.0001)
        XCTAssertEqual(SizeComparison.parse("8 mm", kind: .length)!, 0.008, accuracy: 0.00001)
        XCTAssertEqual(SizeComparison.parse("Up to 2 tonnes", kind: .weight)!, 2000, accuracy: 0.01)
    }

    func testOnlyLengthsAndWeightsCompare() {
        XCTAssertNil(SizeComparison.make(for: fact("Lifespan", "8–10 years")))
        XCTAssertNil(SizeComparison.make(for: fact("Diet", "Mostly bamboo")))
        XCTAssertNil(SizeComparison.make(for: fact("Weight", "Unknown")))
        XCTAssertNil(SizeComparison.make(for: fact("Length", "40 kg")), "a weight in a length fact is ignored")
        XCTAssertEqual(SizeComparison.make(for: fact("Wingspan", "3 m"))?.kind, .length)
        XCTAssertEqual(SizeComparison.make(for: fact("Weight", "3 kg"))?.kind, .weight)
    }

    func testPicksTheClosestFamiliarThing() {
        XCTAssertEqual(SizeComparison.make(for: fact("Length", "Up to about 6 m"))?.reference.name, "a car")
        XCTAssertEqual(SizeComparison.make(for: fact("Length", "1.8 m"))?.reference.name, "a bicycle")
        XCTAssertEqual(SizeComparison.make(for: fact("Height", "1.8 m"))?.reference.name, "an adult person")
        XCTAssertEqual(SizeComparison.make(for: fact("Length", "8 mm"), region: "US")?.reference.name, "a US quarter")
        XCTAssertEqual(SizeComparison.make(for: fact("Weight", "150 tonnes"))?.reference.name, "a bus")
        XCTAssertEqual(SizeComparison.make(for: fact("Weight", "3–6 kg"))?.reference.name, "a house cat")
    }

    func testSentencesReadNaturally() {
        let croc = SizeComparison.make(for: fact("Length", "Males up to about 6 m"))!
        XCTAssertEqual(croc.sentence(animal: "Saltwater Crocodile"),
                       "The Saltwater Crocodile is about 1.3 times as long as a car.")
        let heavy = SizeComparison.make(for: fact("Weight", "Up to 1,000–1,500 kg"))!
        XCTAssertEqual(heavy.sentence(animal: "Saltwater Crocodile"), "The Saltwater Crocodile is about as heavy as a car.")
        let whale = SizeComparison.make(for: fact("Weight", "144 tonnes"))!
        XCTAssertEqual(whale.sentence(animal: "Blue Whale"), "The Blue Whale weighs about as much as 12 buses.")
        let small = SizeComparison.make(for: fact("Length", "8 cm"))!
        XCTAssertEqual(small.sentence(animal: "Naked Mole-rat"), "The Naked Mole-rat is about as long as a credit card.")
        let panda = SizeComparison.make(for: fact("Weight", "3–6 kg"))!
        XCTAssertEqual(panda.sentence(animal: "Red Panda"), "The Red Panda is a little heavier than a house cat.")
        // 1.5 kg is not "about 2" bottles: a count is used only where it rounds close to the ratio.
        XCTAssertEqual(SizeComparison.make(for: fact("Weight", "1.5 kg"), region: "GB")?.sentence(animal: "American Marten"),
                       "The American Marten is about 1.5 times as heavy as a 1-litre bottle of water.")
        XCTAssertFalse(SizeComparison.countFits(1.5))
        XCTAssertTrue(SizeComparison.countFits(3.43))
    }

    func testHeightsAndWingspansAreWordedForWhatTheyMeasure() {
        let rhino = SizeComparison.make(for: fact("Shoulder height", "1.32–1.8 m"))!
        XCTAssertEqual(rhino.sentence(animal: "Black Rhinoceros"), "The Black Rhinoceros is about as tall as an adult person.")
        let albatross = SizeComparison.make(for: fact("Wingspan", "Up to 3.5 m"))!
        XCTAssertEqual(albatross.sentence(animal: "Wandering Albatross"),
                       "The Wandering Albatross's wingspan is about three-quarters the length of a car.")
        // 1.42 m against 1.7 m: three-quarters, not two-thirds.
        XCTAssertEqual(SizeComparison.make(for: fact("Height", "122–142 cm at shoulder"))?.sentence(animal: "Przewalski's Horse"),
                       "The Przewalski's Horse is about three-quarters as tall as an adult person.")
    }

    /// Where the number leaves out a tail or a tusk that the picture shows, or is a shell's, the sentence
    /// says so: "about as long as a bicycle" over a cheetah drawn a quarter longer doesn't add up.
    func testASentenceSaysWhatItsNumberLeavesOut() throws {
        func sentence(_ label: String, _ value: String, _ name: String) -> String? {
            SizeComparison.make(for: fact(label, value), region: "US")?.sentence(animal: name)
        }
        XCTAssertEqual(sentence("Length", "1.1–1.5 m + tail", "Cheetah"),
                       "Not counting its tail, the Cheetah is about as long as a bicycle.")
        XCTAssertEqual(sentence("Head and body", "Up to 1.6 m (males)", "Red Kangaroo"),
                       "Not counting its tail, the Red Kangaroo is about as long as a bicycle.")
        XCTAssertEqual(sentence("Length", "4–5.5 m + tusk", "Narwhal"),
                       "Not counting its tusk, the Narwhal is about 1.2 times as long as a car.")
        XCTAssertEqual(sentence("Shell length", "20–36 cm", "Common Snapping Turtle"),
                       "The Common Snapping Turtle's shell is about three-quarters as long as a house cat.")
        XCTAssertEqual(sentence("Height", "About 1.7 m (males upright)", "Mountain Gorilla"),
                       "Standing upright, the Mountain Gorilla is about as tall as an adult person.")
        // A length that includes the tail, and a weight, read as before.
        XCTAssertEqual(sentence("Length", "1–1.35 m with tail", "Coyote"), "The Coyote is about three-quarters as long as a bicycle.")
        XCTAssertNil(SizeComparison.make(for: fact("Weight", "55–90 kg (males)"))?.opening)
        // Every fact that names a part it leaves out is caught, and no animal without a tail loses one.
        let library = AnimalLibrary.load()
        for animal in library {
            for item in animal.facts {
                guard let c = SizeComparison.make(for: item, of: animal), c.kind == .length else { continue }
                if item.value.contains("+ ") || item.value.contains("without") {
                    XCTAssertNotNil(c.opening, "\(animal.name): \(item.value)")
                }
            }
        }
        let bat = try XCTUnwrap(library.first { $0.id == "honduran-white-bat" })
        XCTAssertFalse(bat.facts.contains { $0.label == "Head and body" }, "it has no tail")

        // Where only the picture shows the difference, the sentence made for the animal says why.
        func opening(_ id: String, _ label: String = "Length") throws -> String? {
            let animal = try XCTUnwrap(library.first { $0.id == id }, id)
            let item = try XCTUnwrap(animal.facts.first { $0.label == label }, id)
            return try XCTUnwrap(SizeComparison.make(for: item, of: animal), id).opening
        }
        for id in ["common-vampire-bat", "honduran-white-bat", "western-barn-owl", "snow-petrel", "common-swift",
                   "great-white-pelican", "snowy-owl", "barn-swallow"] {
            XCTAssertEqual(try opening(id), "Not counting its wings", id)
        }
        XCTAssertEqual(try opening("american-lobster"), "Not counting its claws")
        XCTAssertEqual(try opening("tuatara"), "Stretched out")
        XCTAssertEqual(try opening("seahorse", "Height"), "Stretched out")
        // Drawn from end to end, there's nothing to explain.
        XCTAssertNil(try opening("green-darner"))
        XCTAssertNil(try opening("stellers-sea-eagle"))
    }

    func testTheCoinIsOneYouKnow() {
        let tiny = fact("Length", "35 mm")
        XCTAssertEqual(SizeComparison.make(for: tiny, region: "US")?.reference.name, "a US quarter")
        XCTAssertEqual(SizeComparison.make(for: tiny, region: "CA")?.reference.name, "a Canadian quarter")
        XCTAssertEqual(SizeComparison.make(for: tiny, region: "GB")?.reference.name, "a £1 coin")
        XCTAssertEqual(SizeComparison.make(for: tiny, region: "FR")?.reference.name, "a €1 coin")
        XCTAssertEqual(SizeComparison.make(for: tiny, region: "AU")?.reference.name, "an Australian $1 coin")
        XCTAssertEqual(SizeComparison.make(for: tiny, region: nil)?.reference.name, "a US quarter")
        XCTAssertEqual(SizeComparison.make(for: tiny, region: "US")?.reference.measure, "across")
        XCTAssertEqual(SizeComparison.make(for: fact("Weight", "6 g"), region: "CA")?.reference.plural, "Canadian quarters")
        // A count never sits next to the coin's own number.
        XCTAssertEqual(SizeComparison.make(for: fact("Weight", "Nearly 30 g"), region: "GB")?.sentence(animal: "Golden Poison Frog"),
                       "The Golden Poison Frog weighs about as much as 3 one-pound coins.")
        XCTAssertEqual(SizeComparison.make(for: fact("Weight", "16–22 g"), region: "FR")?.reference.plural, "one-euro coins")
        XCTAssertEqual(SizeComparison.make(for: tiny, region: "NZ")?.reference.name, "an NZ $1 coin")
        for region in ["US", "CA", "GB", "DE", "AU", "NZ", "JP"] {
            let c = SizeComparison.make(for: tiny, region: region)!
            XCTAssertFalse(c.sentence(animal: "Spring Peeper").contains("a coin"), region)
        }
    }

    func testHeadAndBodyAndStandingHeightCompare() {
        let kangaroo = SizeComparison.make(for: fact("Head and body", "Up to 1.6 m (males)"))
        XCTAssertEqual(kangaroo?.kind, .length)
        XCTAssertEqual(kangaroo?.dimension, .long)
        XCTAssertEqual(kangaroo?.value ?? 0, 1.6, accuracy: 0.0001)
        let bonobo = SizeComparison.make(for: fact("Standing height", "About 1.1–1.2 m"), region: "US")
        XCTAssertEqual(bonobo?.dimension, .tall)
        XCTAssertEqual(bonobo?.reference.measure, "tall")
    }

    /// A tester, on a perched Grey Parrot's length measured up its side beside a cat's measured
    /// along the ground: "Doesn't make sense". A length drawn upright is set against heights, so
    /// both arrows run up the picture, and the sentence says so.
    func testALengthDrawnUprightIsSetAgainstHeights() throws {
        let parrot = SizeComparison.make(for: fact("Length", "About 33 cm"), region: "US", standing: true)!
        XCTAssertTrue(parrot.reference.upright)
        XCTAssertEqual(parrot.reference.name, "a house cat")
        XCTAssertEqual(parrot.reference.measure, "tall")
        XCTAssertEqual(parrot.sentence(animal: "Grey Parrot"), "The Grey Parrot is about 1.3 times as long as a house cat is tall.")
        XCTAssertEqual(SizeComparison.make(for: fact("Length", "Up to 3 m"), region: "US", standing: true)?
                        .sentence(animal: "Giant Tube Worm"), "The Giant Tube Worm is about as long as a truck is tall.")
        XCTAssertEqual(SizeComparison.make(for: fact("Length", "14 cm"), region: "GB", standing: true)?
                        .sentence(animal: "Superb Fairywren"), "The Superb Fairywren is about as long as a phone is tall.")
        // Heights and wingspans read as before.
        XCTAssertEqual(SizeComparison.make(for: fact("Height", "Up to 5.5 m"), region: "US", standing: true)?
                        .sentence(animal: "Giraffe"), "The Giraffe is about two-thirds as tall as a two-story house.")
        XCTAssertFalse(SizeComparison.make(for: fact("Wingspan", "2 m"), region: "US", standing: true)!.reference.upright)

        // The animal's own picture decides: every length drawn upright, and only those. The list is
        // pinned so a pose edit (or a group symbol's shape) can't quietly move another sheet.
        let library = AnimalLibrary.load()
        var standing = Set<String>()
        for animal in library {
            for item in animal.facts {
                guard let c = SizeComparison.make(for: item, of: animal), c.kind == .length, c.dimension == .long else { continue }
                XCTAssertEqual(c.reference.upright, c.figure(for: animal).vertical, "\(animal.name): \(item.value)")
                if c.reference.upright { standing.insert(animal.id) }
            }
        }
        XCTAssertEqual(standing, ["atlantic-puffin", "great-grey-owl", "adelie-penguin", "burrowing-owl", "giant-tube-worm",
                                  "grey-parrot", "hyacinth-macaw", "koala", "philippine-eagle", "meerkat", "common-hoopoe",
                                  "superb-fairywren", "scarlet-macaw", "sea-angel", "resplendent-quetzal"])
        let grey = try XCTUnwrap(library.first { $0.id == "grey-parrot" })
        XCTAssertTrue(SizeComparison.make(for: grey.facts.first { $0.label == "Length" }!, of: grey)!.reference.upright)
        let cheetah = try XCTUnwrap(library.first { $0.id == "cheetah" })
        XCTAssertFalse(SizeComparison.make(for: cheetah.facts.first { $0.label == "Length" }!, of: cheetah)!.reference.upright)
    }

    func testHeightsCompareWithHeightsAndLengthsWithLengths() {
        for f in ["Length", "Body length", "Wingspan", "Shell length"] {
            for v in ["2 cm", "30 cm", "1.2 m", "6 m", "20 m"] {
                let c = SizeComparison.make(for: fact(f, v), region: "US")!
                XCTAssertFalse(c.reference.upright, "\(f) \(v) compared with a height (\(c.reference.name))")
                XCTAssertNotEqual(c.reference.measure, "tall")
            }
        }
        for f in ["Height", "Shoulder height"] {
            for v in ["10 cm", "30 cm", "1 m", "1.8 m", "5.5 m"] {
                let c = SizeComparison.make(for: fact(f, v), region: "US")!
                XCTAssertTrue(c.reference.upright, "\(f) \(v) compared with a length (\(c.reference.name))")
                XCTAssertEqual(c.reference.measure, "tall")
                XCTAssertTrue(c.sentence(animal: "Giraffe").contains("tall"))
            }
        }
        XCTAssertEqual(SizeComparison.make(for: fact("Height", "Up to 5.5 m"), region: "GB")?.reference.name, "a two-storey house")
        // American spelling where the phone is set up in the US, as for "liter".
        let us = SizeComparison.make(for: fact("Height", "Up to 5.5 m"), region: "US")
        XCTAssertEqual(us?.reference.name, "a two-story house")
        XCTAssertEqual(us?.reference.plural, "two-story houses")
        XCTAssertEqual(us?.sentence(animal: "Giraffe"), "The Giraffe is about two-thirds as tall as a two-story house.")
        XCTAssertEqual(SizeComparison.make(for: fact("Length", "29–33 cm"), region: "US")?.sentence(animal: "Atlantic Puffin"),
                       "The Atlantic Puffin is about two-thirds as long as a house cat.")
    }

    func testMetricTextForTheReadersUnits() {
        XCTAssertEqual(SizeComparison.text(6, kind: .length), "6 m")
        XCTAssertEqual(SizeComparison.text(0.64, kind: .length), "64 cm")
        XCTAssertEqual(SizeComparison.text(0.008, kind: .length), "8 mm")
        XCTAssertEqual(SizeComparison.text(1.7, kind: .length), "1.7 m")
        XCTAssertEqual(SizeComparison.text(1000, kind: .weight), "1 tonne")
        XCTAssertEqual(SizeComparison.text(150_000, kind: .weight), "150 tonnes")
        XCTAssertEqual(SizeComparison.text(0.035, kind: .weight), "35 g")
    }

    /// The sheet opens from a fact, so the animal's size reads as it does there.
    func testAnimalSizeKeepsTheDigitsOfItsFact() {
        func text(_ label: String, _ value: String) -> String? { SizeComparison.make(for: fact(label, value), region: "GB")?.valueText }
        XCTAssertEqual(text("Length", "About 1.15 m, up to 1.8 m"), "1.15 m")
        XCTAssertEqual(text("Length", "Up to 16.5 cm"), "16.5 cm")
        XCTAssertEqual(text("Wingspan", "105 cm"), "1.05 m")
        XCTAssertEqual(text("Height", "2.1–2.75 m"), "2.75 m")
        XCTAssertEqual(text("Length", "57 cm"), "57 cm")
        XCTAssertEqual(text("Weight", "Up to 18.5 kg"), "18.5 kg")
        XCTAssertEqual(text("Weight", "Up to 1,300 kg"), "1.3 tonnes")
        // The familiar thing's size stays round.
        XCTAssertEqual(SizeComparison.text(1.75, kind: .length), "1.8 m")
    }

    func testMostAnimalsHaveAComparison() {
        let animals = AnimalLibrary.load()
        let comparable = animals.filter { $0.facts.contains { SizeComparison.make(for: $0) != nil } }
        XCTAssertGreaterThan(Double(comparable.count) / Double(animals.count), 0.85)
        for a in animals {
            for f in a.facts {
                if let c = SizeComparison.make(for: f) {
                    XCTAssertFalse(c.sentence(animal: a.name).contains("nan"), a.id)
                    XCTAssertTrue(c.value.isFinite && c.value > 0, a.id)
                }
            }
        }
    }
    /// A tester: "Oz and lb are mixed here." Both sizes are given in one unit, the bigger one's.
    func testBothSizesAreInTheSameUnit() {
        let pigeon = SizeComparison.make(for: fact("Weight", "Up to 850 g"), region: "NZ")!
        XCTAssertEqual(pigeon.reference.size, 1)
        XCTAssertEqual(pigeon.valueText, "0.85 kg")
        XCTAssertEqual(pigeon.referenceText, "1 kg")
        XCTAssertEqual(UnitText.localize(pigeon.valueText, imperial: true), "1.9 lb")
        XCTAssertEqual(UnitText.localize(pigeon.referenceText, imperial: true), "2.2 lb")
        // 95 cm beside a bicycle: no longer "95 cm" (or 37 in) beside "1.8 m".
        let wings = SizeComparison.make(for: fact("Wingspan", "95 cm"))!
        XCTAssertEqual(wings.reference.name, "a bicycle")
        XCTAssertEqual(wings.valueText, "0.95 m")
        XCTAssertEqual(UnitText.localize(wings.valueText, imperial: true), "3.1 ft")
        XCTAssertTrue(UnitText.localize(wings.referenceText, imperial: true).hasSuffix(" ft"))
        // Small things stay small: grams (ounces) for both.
        let mouse = SizeComparison.make(for: fact("Weight", "20 g"))!
        XCTAssertTrue(mouse.valueText.hasSuffix(" g") && mouse.referenceText.hasSuffix(" g"), mouse.referenceText)
        for animal in AnimalLibrary.load() {
            for f in animal.facts {
                guard let c = SizeComparison.make(for: f) else { continue }
                let units = [c.valueText, c.referenceText].map { UnitText.localize($0, imperial: true).split(separator: " ").last ?? "" }
                    .map { $0 == "ton" ? "tons" : $0 }
                XCTAssertEqual(units[0], units[1], "\(animal.name), \(f.label): \(c.valueText) vs \(c.referenceText)")
            }
        }
    }

    /// A tester: "A person is a bit of an arbitrary weight since humans vary so much." Weights
    /// are compared with things whose weight hardly varies.
    func testWeightsAreComparedWithThingsOfASteadyWeight() {
        let names = SizeComparison.references(.weight, region: "US").map(\.name)
        XCTAssertFalse(names.contains { $0.contains("person") || $0.contains("dog") }, "\(names)")
        XCTAssertEqual(SizeComparison.make(for: fact("Weight", "60–70 kg"))?.reference.name, "a washing machine")
        XCTAssertEqual(SizeComparison.make(for: fact("Weight", "20–25 kg"))?.reference.name, "a full suitcase")
        let anteater = SizeComparison.make(for: fact("Weight", "Up to 50 kg"))!
        XCTAssertEqual(anteater.sentence(animal: "Giant Anteater"), "The Giant Anteater is about two-thirds as heavy as a washing machine.")
    }

    /// Every familiar thing is drawn with a symbol the system has.
    func testEveryReferenceSymbolExists() {
        let all = SizeComparison.references(.weight, region: "US") + SizeComparison.references(.length, region: "GB")
            + SizeComparison.heightReferences
        for r in all { XCTAssertNotNil(UIImage(systemName: r.symbol), "\(r.name): no symbol \(r.symbol)") }
    }

    func testHalfAKiloComparesWithABottleOfWater() {
        let us = SizeComparison.make(for: fact("Weight", "400–540 g"), region: "US")!
        XCTAssertEqual(us.reference.name, "a 1-liter bottle of water")
        let gb = SizeComparison.make(for: fact("Weight", "400–540 g"), region: "GB")!
        XCTAssertEqual(gb.reference.name, "a 1-litre bottle of water")
        XCTAssertEqual(gb.reference.size, 1)
    }
}

final class SilhouetteTests: XCTestCase {
    func testMostAnimalsHaveACreditedSilhouette() {
        let animals = AnimalLibrary.load()
        let with = animals.filter { Silhouettes.image(for: $0.id) != nil }
        XCTAssertGreaterThan(Double(with.count) / Double(animals.count), 0.9)
        for a in with {
            let credit = Silhouettes.credits[a.id]
            XCTAssertNotNil(credit, "\(a.id) has a silhouette but no credit")
            XCTAssertNotNil(Silhouettes.creditLine(for: a.id), a.id)
            XCTAssertFalse(credit?.licenseURL.lowercased().contains("/nc") ?? true, "\(a.id): non-commercial licence")
        }
    }

    /// The credit shown under the picture reads the same as the plain one, with the licence's
    /// name and "PhyloPic" as links.
    func testSilhouetteCreditLinksItsLicenceAndPage() throws {
        let id = try XCTUnwrap(Silhouettes.credits.keys.sorted().first)
        let c = try XCTUnwrap(Silhouettes.credits[id])
        let credit = try XCTUnwrap(Silhouettes.credit(for: id))
        XCTAssertEqual(String(credit.characters), Silhouettes.creditLine(for: id))
        XCTAssertEqual(credit.runs.compactMap { $0.link },
                       [URL(string: c.licenseURL), URL(string: c.page)].compactMap { $0 })
        // A picture retouched after download says so, as its CC BY licence asks.
        let edited = try XCTUnwrap(Silhouettes.credits.first { $0.value.edited == true }?.key)
        XCTAssertTrue(Silhouettes.creditLine(for: edited)?.hasSuffix(", via PhyloPic, edited.") ?? false, edited)
        XCTAssertEqual(String(try XCTUnwrap(Silhouettes.credit(for: edited)).characters),
                       Silhouettes.creditLine(for: edited))
    }

    // MARK: Drawing to scale

    private func fact(_ label: String, _ value: String) -> Fact { Fact(label: label, value: value) }

    private func pose(length: SizeComparison.Measure? = nil, wingspan: SizeComparison.Measure? = nil,
                      height: SizeComparison.Measure? = nil) -> Silhouettes.Pose {
        Silhouettes.Pose(length: length, wingspan: wingspan, height: height)
    }

    func testASideViewIsMeasuredAcross() {
        let cheetah = SizeComparison.make(for: fact("Length", "1.5 m"))!
        let figure = cheetah.figure(aspect: 2)
        XCTAssertEqual(figure.width, 1.5, accuracy: 0.001, "nose to tail is the picture's width")
        XCTAssertEqual(figure.height, 0.75, accuracy: 0.001)
        XCTAssertEqual(figure.span, 1.5, accuracy: 0.001)
        XCTAssertFalse(figure.vertical)
        XCTAssertFalse(figure.turned)
        XCTAssertTrue(figure.guides)
    }

    func testAnAnimalDrawnNoseUpIsTurnedOnItsSide() {
        // The crocodile's silhouette is seen from above, nose at the top: 0.41 wide for 1 tall.
        let croc = SizeComparison.make(for: fact("Length", "3.5–5 m (males)"))!
        let figure = croc.figure(aspect: 0.41, pose: pose(length: .turned))
        XCTAssertTrue(figure.turned)
        XCTAssertFalse(figure.vertical, "it lies along the same axis as the car")
        XCTAssertEqual(figure.width, 5, accuracy: 0.001, "its length runs across once turned")
        XCTAssertEqual(figure.height, 5 * 0.41, accuracy: 0.001, "and it is as thin as the picture")
        XCTAssertTrue(figure.guides)
    }

    func testLegsAndAntennaeReachingPastTheBodyAreLeftOffTheArrow() throws {
        // A Jerusalem cricket seen from above, nose up: laid on its side like any nose-up
        // picture, but only its body spans the arrow; antennae and hind legs reach beyond it.
        let pose = try JSONDecoder().decode(Silhouettes.Pose.self, from: Data(#"{"length": {"turn": 2.25}}"#.utf8))
        XCTAssertEqual(pose.length, .turnedLoose(2.25))
        let cricket = SizeComparison.make(for: fact("Length", "8 cm"))!
        let figure = cricket.figure(aspect: 0.6, pose: pose)
        XCTAssertTrue(figure.turned)
        XCTAssertFalse(figure.vertical)
        XCTAssertFalse(figure.guides)
        XCTAssertEqual(figure.span, 0.08, accuracy: 0.0001)
        XCTAssertEqual(figure.width, 0.18, accuracy: 0.0001)
        XCTAssertEqual(figure.height, 0.108, accuracy: 0.0001)
        // Anything else in braces is refused, not read as a plain picture.
        XCTAssertThrowsError(try JSONDecoder().decode(Silhouettes.Pose.self, from: Data(#"{"length": {"spin": 2}}"#.utf8)))
    }

    func testAPerchedBirdIsMeasuredTopToBottom() {
        let puffin = SizeComparison.make(for: fact("Length", "28–30 cm"))!
        let figure = puffin.figure(aspect: 0.69, pose: pose(length: .upright))
        XCTAssertTrue(figure.vertical)
        XCTAssertFalse(figure.turned)
        XCTAssertEqual(figure.height, 0.30, accuracy: 0.001)
        XCTAssertEqual(figure.width, 0.30 * 0.69, accuracy: 0.001)
    }

    func testATallPictureWithNoPoseIsMeasuredTopToBottom() {
        let unknown = SizeComparison.make(for: fact("Length", "1 m"))!
        XCTAssertTrue(unknown.figure(aspect: 0.4).vertical, "never stretched across by its narrow side")
        XCTAssertFalse(unknown.figure(aspect: 0.9).vertical)
    }

    func testACoiledSnakeIsDrawnSmallerThanItsLength() {
        let cobra = SizeComparison.make(for: fact("Length", "3.2–4 m (record 5.85 m)"))!
        let figure = cobra.figure(aspect: 0.86, pose: pose(length: .loose(0.35)))
        XCTAssertEqual(figure.span, 4, accuracy: 0.001, "the arrow still shows the full length")
        XCTAssertEqual(figure.width, 1.4, accuracy: 0.001)
        XCTAssertFalse(figure.guides, "the coil's ends aren't the snake's ends")
    }

    func testSpreadWingsSpanTheWholeArrow() {
        let condor = SizeComparison.make(for: fact("Wingspan", "Up to 3.3 m"))!
        let figure = condor.figure(aspect: 2.6, pose: pose(wingspan: .across))
        XCTAssertEqual(figure.width, 3.3, accuracy: 0.001)
        XCTAssertTrue(figure.guides)
        let albatross = SizeComparison.make(for: fact("Wingspan", "2.5–3.5 m"))!
        let turned = albatross.figure(aspect: 0.84, pose: pose(wingspan: .turned))
        XCTAssertTrue(turned.turned, "wings drawn up and down are laid level")
        XCTAssertEqual(turned.width, 3.5, accuracy: 0.001)
    }

    func testAPerchedBirdsWingspanKeepsTheBirdAtItsTrueSize() {
        let wingspan = SizeComparison.make(for: fact("Wingspan", "2 m"))!
        // With its length known, the bird is drawn that long beside the wingspan arrow.
        let known = wingspan.figure(aspect: 2, bodyLength: 0.9)
        XCTAssertEqual(known.width, 0.9, accuracy: 0.001)
        XCTAssertEqual(known.span, 2, accuracy: 0.001)
        XCTAssertFalse(known.guides)
        // An upright bird's length runs up the picture.
        let upright = wingspan.figure(aspect: 0.5, pose: pose(length: .upright), bodyLength: 1)
        XCTAssertEqual(upright.height, 1, accuracy: 0.001)
        XCTAssertEqual(upright.width, 0.5, accuracy: 0.001)
        // With no length, a little under half the span, along the picture's longer side.
        let unknown = wingspan.figure(aspect: 0.5)
        XCTAssertEqual(unknown.height, 0.9, accuracy: 0.001)
        XCTAssertFalse(unknown.vertical, "the arrow is still the wingspan, lying flat")
        // Never drawn bigger than the wingspan itself.
        let long = wingspan.figure(aspect: 4, bodyLength: 3)
        XCTAssertEqual(long.width, 2, accuracy: 0.001)
    }

    func testASoaringBirdsLengthKeepsTheBirdAtItsTrueSize() {
        // Wings open across the picture: the bird stays as wide as its wingspan, and the arrow
        // shows the shorter body length.
        let length = SizeComparison.make(for: fact("Length", "40 cm"))!
        let figure = length.figure(aspect: 1.6, pose: pose(wingspan: .across), wingspan: 0.9)
        XCTAssertEqual(figure.width, 0.9, accuracy: 0.001)
        XCTAssertEqual(figure.span, 0.4, accuracy: 0.001)
        XCTAssertFalse(figure.guides)
    }

    func testHeightsAreAlwaysUpright() {
        let giraffe = SizeComparison.make(for: fact("Height", "5.5 m"))!
        let figure = giraffe.figure(aspect: 0.6, pose: pose(length: .turned))
        XCTAssertTrue(figure.vertical)
        XCTAssertFalse(figure.turned)
        XCTAssertEqual(figure.height, 5.5, accuracy: 0.001)
    }

    func testAPictureThatCantStandAtItsHeightIsDrawnBesideAFullArrow() {
        // A gorilla on all fours, measured upright: drawn at its own height beside the whole
        // arrow, with no guides joining the two.
        let gorilla = SizeComparison.make(for: fact("Height", "1.7 m"))!
        let figure = gorilla.figure(aspect: 1.1, pose: pose(height: .loose(0.7)))
        XCTAssertTrue(figure.vertical)
        XCTAssertFalse(figure.turned)
        XCTAssertFalse(figure.guides)
        XCTAssertEqual(figure.span, 1.7, accuracy: 0.001)
        XCTAssertEqual(figure.height, 1.19, accuracy: 0.001)
        XCTAssertEqual(figure.width, 1.309, accuracy: 0.001)
        // Arms raised: the picture is taller than the animal.
        XCTAssertEqual(gorilla.figure(aspect: 0.8, pose: pose(height: .loose(1.4))).height, 2.38, accuracy: 0.001)
        // Only a share is read.
        let whole = gorilla.figure(aspect: 1.1, pose: pose(height: .turned))
        XCTAssertEqual(whole.height, 1.7, accuracy: 0.001)
        XCTAssertTrue(whole.guides)
        // The pictures the review caught: on all fours, arms raised, horns, a lowered head, a long neck.
        for id in ["mountain-gorilla", "bornean-orangutan", "arabian-oryx", "saola", "emu", "gerenuk"] {
            guard case .loose? = Silhouettes.pose(for: id).height else { return XCTFail("\(id) has no height share") }
        }
    }

    func testAnArrowCanStartUnderTheBodyOfAPictureDrawnAsAShare() {
        // A cheetah facing right with its tail laid out behind it: its head-and-body arrow runs
        // from the base of the tail to the nose, not along the tail.
        let cheetah = SizeComparison.make(for: fact("Length", "1.1–1.5 m + tail"))!
        let facingRight = cheetah.figure(aspect: 2.33, pose: Silhouettes.Pose(length: .loose(1.45), arrow: 1))
        XCTAssertEqual(facingRight.width, 2.175, accuracy: 0.001)
        XCTAssertEqual(facingRight.arrowStart + facingRight.span, facingRight.width, accuracy: 0.001, "ends at the nose")
        XCTAssertFalse(facingRight.guides)
        // Part way along, from the left end by default, and never past the picture's end.
        XCTAssertEqual(cheetah.figure(aspect: 2.33, pose: Silhouettes.Pose(length: .loose(1.45), arrow: 0.2)).arrowStart,
                       0.435, accuracy: 0.001)
        XCTAssertEqual(cheetah.figure(aspect: 2.33, pose: Silhouettes.Pose(length: .loose(1.45))).arrowStart, 0)
        XCTAssertEqual(cheetah.figure(aspect: 2.33, pose: Silhouettes.Pose(length: .loose(0.8), arrow: 1)).arrowStart, 0,
                       "a picture shorter than its arrow")
        // A picture fitted to its arrow keeps it end to end.
        XCTAssertEqual(cheetah.figure(aspect: 2.33, pose: Silhouettes.Pose(length: .across, arrow: 1)).arrowStart, 0)
        XCTAssertEqual(Silhouettes.pose(for: "cheetah").arrow, 1)
    }

    func testEveryPoseBelongsToAnAnimalWithASilhouette() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "silhouette-poses", withExtension: "json"))
        let poses = try JSONDecoder().decode([String: Silhouettes.Pose].self, from: Data(contentsOf: url))
        XCTAssertFalse(poses.isEmpty)
        XCTAssertEqual(Silhouettes.poses.count, poses.count, "the app reads the same table")
        let ids = Set(AnimalLibrary.load().map(\.id))
        for (id, pose) in poses {
            // A wings-open picture's pose is under "<animal>-wings", a stretched-out one's under "<animal>-long".
            let suffix = ["-wings", "-long"].first { id.hasSuffix($0) } ?? ""
            let animal = String(id.dropLast(suffix.count))
            XCTAssertTrue(ids.contains(animal), "\(id) isn't an animal")
            XCTAssertNotNil(Silhouettes.image(for: id), "\(id) has a pose but no silhouette")
            XCTAssertTrue(pose.length != nil || pose.wingspan != nil || pose.height != nil, "\(id) has an empty pose")
            if let arrow = pose.arrow {
                XCTAssertTrue((0...1).contains(arrow), "\(id)'s arrow starts off its picture")
                XCTAssertTrue(pose.length?.isLoose ?? (pose.wingspan != nil),
                              "\(id)'s arrow is only moved beside a picture drawn as a share")
            }
        }
        // The one a tester caught: the Nile crocodile is drawn nose-up and has to be laid flat.
        XCTAssertEqual(Silhouettes.pose(for: "nile-crocodile").length, .turned)
    }

    /// A tester: "When talking about wingspan, the icon should be different than talking about
    /// length." A wingspan is drawn with the wings open wherever the main picture has them folded.
    func testWingspansAreDrawnWithTheWingsOpen() {
        // PhyloPic has no wings-open picture of these, nor of a relative that reads as the same kind
        // of animal (docs/feedback/STATUS.md, 13 Dec): their folded picture is kept on purpose.
        let stillFolded: Set = ["secretarybird", "northern-lapwing", "rock-ptarmigan", "common-cuckoo",
                                "lilac-breasted-roller", "common-kingfisher", "oilbird", "antlions"]
        for animal in AnimalLibrary.load() where animal.facts.contains(where: { $0.label.lowercased() == "wingspan" }) {
            let wings = Silhouettes.wingsID(for: animal.id)
            guard Silhouettes.credits[wings] != nil else {
                guard Silhouettes.image(for: animal.id) != nil, !stillFolded.contains(animal.id) else { continue }
                XCTAssertNotNil(Silhouettes.pose(for: animal.id).wingspan,
                                "\(animal.name)'s wingspan would be drawn with its wings folded")
                continue
            }
            XCTAssertNotNil(Silhouettes.image(for: wings), "\(wings) has a credit but no picture")
            XCTAssertNotNil(Silhouettes.pose(for: wings).wingspan, "\(wings) needs its wingspan pose")
            XCTAssertFalse(Silhouettes.credits[wings]?.licenseURL.lowercased().contains("/nc") ?? true, wings)
        }
    }

    /// A tester, on a coiled adder drawn at half the width of the cat it's "about 1.3 times as long
    /// as": "Makes no sense". A length's picture reaches most of the way along its arrow, and an
    /// animal said to be longer than something is never drawn shorter than it.
    func testLengthPicturesAgreeWithTheirSentences() throws {
        let library = AnimalLibrary.load()
        var checked = 0
        for animal in library {
            for item in animal.facts {
                guard let c = SizeComparison.make(for: item, of: animal), c.kind == .length, c.dimension == .long else { continue }
                let figure = c.figure(for: animal)
                checked += 1
                XCTAssertGreaterThan((figure.vertical ? figure.height : figure.width) / figure.span, 0.69,
                                     "\(animal.name)'s picture stops far short of its length")
                if (figure.vertical ? figure.height : figure.width) < figure.span * 0.84 {
                    XCTAssertNotNil(c.opening, "\(animal.name)'s picture stops short of its arrow and the sentence doesn't say why")
                }
                if c.ratio > 1.2, !figure.vertical {
                    XCTAssertGreaterThan(figure.width, c.reference.size,
                                         "\(animal.name) is longer than \(c.reference.name) but drawn shorter")
                }
            }
        }
        XCTAssertGreaterThan(checked, 200)

        // Snakes lie stretched out for their length and keep their own picture for their weight.
        let adder = try XCTUnwrap(library.first { $0.id == "adder" })
        let length = try XCTUnwrap(SizeComparison.make(for: adder.facts.first { $0.label == "Length" }!, of: adder))
        XCTAssertEqual(length.silhouetteID(for: adder), "adder-long")
        XCTAssertTrue(length.figure(for: adder).guides, "the arrow runs from its tail to its nose")
        let weight = try XCTUnwrap(SizeComparison.make(for: adder.facts.first { $0.label == "Weight" }!, of: adder))
        XCTAssertEqual(weight.silhouetteID(for: adder), "adder")
        for id in Silhouettes.credits.keys where id.hasSuffix("-long") {
            XCTAssertNotNil(Silhouettes.image(for: id), "\(id) has a credit but no picture")
            XCTAssertNotNil(Silhouettes.pose(for: id).length, "\(id) needs its length pose")
            XCTAssertFalse(Silhouettes.credits[id]?.licenseURL.lowercased().contains("/nc") ?? true, id)
        }
    }

    func testNoLengthIsStretchedAcrossATallSilhouette() {
        // A silhouette with no pose recorded must never have a length drawn along its narrow
        // side: that made the Nile crocodile a third of its real size, standing on its tail.
        for animal in AnimalLibrary.load() where Silhouettes.pose(for: animal.id).length == nil {
            guard let image = Silhouettes.image(for: animal.id), image.size.height > 0 else { continue }
            let aspect = Double(image.size.width / image.size.height)
            for item in animal.facts {
                guard let comparison = SizeComparison.make(for: item), comparison.kind == .length,
                      comparison.dimension == .long else { continue }
                let figure = comparison.figure(aspect: aspect, pose: Silhouettes.pose(for: animal.id))
                if figure.guides && !figure.vertical {
                    XCTAssertLessThanOrEqual(figure.height, figure.width * 1.45,
                                             "\(animal.name) is drawn across its narrow side")
                }
            }
        }
    }
}
