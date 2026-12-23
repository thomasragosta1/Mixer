import XCTest
@testable import Fauna

/// Metric-to-imperial rewriting of article text. Expected values follow the app's rounding:
/// two significant figures under 10, whole numbers under 100, then steps of 5, 50 and 100.
final class UnitsTests: XCTestCase {
    private func imperial(_ s: String) -> String { UnitText.localize(s, imperial: true) }

    func testMetricLeavesTextAlone() {
        XCTAssertEqual(UnitText.localize("Up to 30 m long and 3–6 kg", imperial: false), "Up to 30 m long and 3–6 kg")
    }

    func testKilogramRange() { XCTAssertEqual(imperial("3–6 kg"), "6.6–13 lb") }
    func testSpeed() { XCTAssertEqual(imperial("speeds of over 100 km/h."), "speeds of over 62 mph.") }
    func testMetresSymbol() { XCTAssertEqual(imperial("Up to ~30 m"), "Up to ~98 ft") }
    func testKilometresWordWithThousands() { XCTAssertEqual(imperial("up to 4,500 kilometres"), "up to 2,800 miles") }
    func testCentimetresStayInches() { XCTAssertEqual(imperial("50 cm"), "20 in") }
    func testCentimetresPromoteToFeet() { XCTAssertEqual(imperial("120 cm"), "3.9 ft") }
    func testMillimetres() { XCTAssertEqual(imperial("17–24 mm"), "0.67–0.94 in") }
    func testGramsStayOunces() { XCTAssertEqual(imperial("About 200 g"), "About 7.1 oz") }
    func testGramsPromoteToPounds() { XCTAssertEqual(imperial("2,000 g"), "4.4 lb") }
    func testTonnes() { XCTAssertEqual(imperial("Up to 6–7 tonnes"), "Up to 6.6–7.7 tons") }
    func testMetresPerSecond() { XCTAssertEqual(imperial("About 23 m/s"), "About 51 mph") }
    func testSpelledOutUnits() {
        XCTAssertEqual(imperial("around 100 kilograms"), "around 220 pounds")
        XCTAssertEqual(imperial("dive to around 60 metres"), "dive to around 195 feet")
        XCTAssertEqual(imperial("about 7 centimetres"), "about 2.8 inches")
    }

    func testSquareKilometresAreAreasNotLengths() {
        XCTAssertEqual(imperial("can exceed 20 square kilometres"), "can exceed 7.7 square miles")
        XCTAssertEqual(imperial("up to 1,000 km²"), "up to 385 sq mi")
    }

    func testRangeWithTo() { XCTAssertEqual(imperial("2 to 4 m"), "6.6 to 13 ft") }
    func testDecimals() { XCTAssertEqual(imperial("About 1.5 m"), "About 4.9 ft") }

    func testTonneSymbol() {
        XCTAssertEqual(imperial("About 4.65 t"), "About 5.1 tons")
        XCTAssertEqual(imperial("Up to about 57 t"), "Up to about 63 tons")
        XCTAssertEqual(imperial("10 to 15 t"), "11 to 17 tons")
        XCTAssertEqual(imperial("3 teeth and 5 toes"), "3 teeth and 5 toes", "a word that starts with t isn't a unit")
    }

    /// "a 9-metre squid": a measurement hyphenated to its unit stays hyphenated and singular.
    func testHyphenatedMeasurements() {
        XCTAssertEqual(imperial("a 9-metre squid"), "a 30-foot squid")
        XCTAssertEqual(imperial("the whole 4,800-kilometre length"), "the whole 3,000-mile length")
        XCTAssertEqual(imperial("a 3-kilogram sifaka"), "a 6.6-pound sifaka")
        XCTAssertEqual(imperial("a 14-kg Philippine deer"), "a 31-lb Philippine deer")
        XCTAssertEqual(imperial("a 5-metre-high crab bridge"), "a 16-foot-high crab bridge")
        XCTAssertEqual(imperial("a 205-centimetre record"), "a 6.7-foot record", "promoted to feet, still singular")
        XCTAssertEqual(imperial("a seven-metre wave"), "a seven-metre wave", "number words are still left alone")
    }

    /// Singular or plural follows the number that is shown, not the exact value behind it.
    func testSingularWhenTheShownNumberIsOne() {
        XCTAssertEqual(imperial("just 2.6 centimetres across"), "just 1 inch across")
        XCTAssertEqual(imperial("around 2 to 2.6 centimetres long"), "around 0.79 to 1 inch long")
        XCTAssertEqual(imperial("28.35 grams"), "1 ounce")
        XCTAssertEqual(imperial("0.305 metres"), "1 foot")
        XCTAssertEqual(imperial("0.91 tonnes"), "1 ton")
        XCTAssertEqual(imperial("2.59 square kilometres"), "1 square mile")
        XCTAssertEqual(imperial("1 metre"), "3.3 feet")
    }

    func testUnitLettersInsideWordsAreIgnored() {
        XCTAssertEqual(imperial("5 mice and 3 geese"), "5 mice and 3 geese")
        XCTAssertEqual(imperial("in 1980 many died"), "in 1980 many died")
    }

    func testNumberWordsAreNotConverted() {
        XCTAssertEqual(imperial("seven metres"), "seven metres")
    }

    func testSeveralMeasurementsInOneSentence() {
        XCTAssertEqual(imperial("3 metres and 11 kg, flying 12 km"), "9.8 feet and 24 lb, flying 7.5 mi")
    }

    func testEmptyAndUnitlessText() {
        XCTAssertEqual(imperial(""), "")
        XCTAssertEqual(imperial("No numbers here."), "No numbers here.")
    }

    func testPreferenceFlags() {
        XCTAssertFalse(UnitPreference.metric.usesImperial)
        XCTAssertTrue(UnitPreference.imperial.usesImperial)
        XCTAssertEqual(UnitPreference.automatic.usesImperial, Locale.current.measurementSystem == .us)
        XCTAssertEqual(UnitPreference.allCases.map(\.title), ["Automatic", "Metric", "Imperial"])
    }

    /// Every sentence in the library converts without leaving a metric unit behind next to a
    /// number, whether it follows a space, a hyphen ("9-metre") or nothing at all.
    func testWholeLibraryConvertsCleanly() throws {
        let leftover = try NSRegularExpression(
            pattern: #"\d(?:\s(?:million|billion|thousand))?[\s\-]?(km/h|km|kg|cm|mm|m|g|t|ha|hectares?|square (?:centi)?metres?|kilometres?|metres?|centimetres?|millimetres?|grams?|kilograms?|tonnes?)(?![A-Za-z])"#)
        for a in AnimalLibrary.load() {
            var texts = [a.tagline, a.lede, a.home, a.life, a.remarkable, a.outlook, a.didYouKnow, a.range,
                         a.anatomy ?? "", a.family ?? "", a.people ?? "", a.relatives ?? ""]
            texts += a.facts.map(\.value)
            texts += a.quiz.flatMap { [$0.prompt, $0.explanation] + $0.choices }
            for t in texts {
                let out = imperial(t)
                let ns = out as NSString
                XCTAssertNil(leftover.firstMatch(in: out, range: NSRange(location: 0, length: ns.length)),
                             "\(a.id): \(out)")
            }
        }
    }

    /// Hectares and square metres are areas, like square kilometres: acres and square feet.
    func testSmallAreasConvert() {
        XCTAssertEqual(imperial("About 2 ha of island"), "About 4.9 acres of island")
        XCTAssertEqual(imperial("a home range of about 4 hectares"), "a home range of about 9.9 acres")
        XCTAssertEqual(imperial("territories of 6 to 10 hectares"), "territories of 15 to 25 acres")
        XCTAssertEqual(imperial("across 2.3 million hectares"), "across 5.7 million acres")
        XCTAssertEqual(imperial("over 120 square metres"), "over 1,300 square feet")
        XCTAssertEqual(imperial("about 160 square centimetres"), "about 25 square inches")
        XCTAssertEqual(imperial("within about 1 square metre"), "within about 11 square feet")
        XCTAssertEqual(imperial("a 2-hectare plot"), "a 4.9-acre plot")
        // No number right before the unit, or "ha" inside a word: nothing to convert.
        XCTAssertEqual(imperial("370 cicadas per square metre"), "370 cicadas per square metre")
        XCTAssertEqual(imperial("5 hares and 3 hatchlings"), "5 hares and 3 hatchlings")
        XCTAssertEqual(UnitText.localize("About 2 ha of island", imperial: [.length, .weight]), "About 2 ha of island",
                       "areas follow the distance setting")
    }

    func testARangeThatRoundsToOneNumberShowsItOnce() {
        XCTAssertEqual(imperial("32–34 cm"), "13 in")
        XCTAssertEqual(imperial("37 to 39 centimetres long"), "15 inches long")
        XCTAssertEqual(imperial("28 to 29 millimetres"), "1.1 inches")
        XCTAssertEqual(imperial("10 and 10.1 cm"), "3.9 and 4 in")
    }

    func testInchesAreSpelledOutBeforeTheWordIn() {
        XCTAssertEqual(imperial("Over 15 cm in the largest"), "Over 5.9 inches in the largest")
        XCTAssertEqual(imperial("20 to 25 mm in summer"), "0.79 to 0.98 inches in summer")
        XCTAssertEqual(imperial("15 cm indoors"), "5.9 in indoors")
    }

    func testScaleWordsStayWithTheirNumber() {
        XCTAssertEqual(imperial("about 2.4 million kilometres"), "about 1.5 million miles")
        XCTAssertEqual(imperial("70 million square kilometres"), "27 million square miles")
        XCTAssertEqual(imperial("2 million tonnes"), "2.2 million tons")
        XCTAssertEqual(imperial("1 million kilometres"), "0.62 million miles")
        XCTAssertEqual(UnitText.localize("2 million tonnes", imperial: false), "2 million tonnes")
    }

    /// Hammer the converter with random measurement strings: it must never crash or emit NaN.
    func testRandomMeasurementsStress() {
        let units = ["mm", "cm", "m", "km", "g", "kg", "t", "tonnes", "km/h", "m/s", "metres", "kilometres", "grams",
                     "kilograms", "centimetres", "millimetres", "square kilometres", "km²"]
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<2_000 {
            let a = Double(Int.random(in: 0...50_000, using: &rng)) / 10
            let b = a + Double(Int.random(in: 1...5_000, using: &rng)) / 10
            let unit = units.randomElement(using: &rng)!
            let text = Bool.random() ? "about \(a) \(unit) long" : "\(a)–\(b) \(unit)"
            let out = imperial(text)
            XCTAssertFalse(out.contains("nan") || out.contains("inf"), out)
            XCTAssertNotEqual(out, text, text)
        }
    }
}
