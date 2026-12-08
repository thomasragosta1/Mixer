import XCTest
@testable import Fauna

/// The parts of the photo service that need no network: where a photo is asked for, how its
/// author is written, and which saved copies are still good.
final class ServiceFixesTests: XCTestCase {
    private let commons = "https://upload.wikimedia.org/wikipedia/commons/"

    // MARK: Addresses

    func testAnSVGIsAlwaysAskedForAsAPNG() throws {
        // The Vaquita's photo is a 700-pixel SVG. Its hero and full sizes used to ask for the SVG
        // itself, which can't be shown.
        let svg = try XCTUnwrap(URL(string: commons + "2/25/Vaquita_size.svg"))
        for width in [500, 1280, 1920] {
            XCTAssertEqual(WikiImages.photoURL(original: svg, originalWidth: 700, width: width).absoluteString,
                           commons + "thumb/2/25/Vaquita_size.svg/\(width)px-Vaquita_size.svg.png")
        }
    }

    func testASmallPhotoIsLoadedAsItIs() throws {
        let small = try XCTUnwrap(URL(string: commons + "a/ab/Small.jpg?utm_source=x"))
        XCTAssertEqual(WikiImages.photoURL(original: small, originalWidth: 400, width: 500).absoluteString,
                       commons + "a/ab/Small.jpg", "without the tracking parameters")
    }

    func testAWidePhotoIsAskedForAtAStandardWidth() throws {
        let wide = try XCTUnwrap(URL(string: commons + "a/ab/Wide.jpg?utm_source=x"))
        XCTAssertEqual(WikiImages.photoURL(original: wide, originalWidth: 4000, width: 1280).absoluteString,
                       commons + "thumb/a/ab/Wide.jpg/1280px-Wide.jpg")
    }

    // MARK: Authors

    func testAShortAuthorIsLeftAlone() {
        XCTAssertEqual(WikiImages.shortened("Jane Smith"), "Jane Smith")
        let eighty = String(repeating: "a", count: 80)
        XCTAssertEqual(WikiImages.shortened(eighty), eighty)
    }

    func testALongAuthorIsCutAtAWordAndMarked() {
        let long = "This illustration was made by Samuel Blanc. If you plan on using it, an email to the author would be appreciated"
        XCTAssertEqual(WikiImages.shortened(long),
                       "This illustration was made by Samuel Blanc. If you plan on using it, an email…")
        XCTAssertEqual(WikiImages.shortened("One, two; three: four", to: 10), "One, two…", "no punctuation left hanging")
        let unbroken = String(repeating: "a", count: 100)
        XCTAssertEqual(WikiImages.shortened(unbroken), String(repeating: "a", count: 80) + "…")
    }

    // MARK: Saved copies

    func testOnlyCopiesOfAReplacedPhotoAreOutdated() {
        let saved = ["Okapi#500": "Okapi_old.jpg", "Okapi#1280": "Okapi_old.jpg",
                     "Red panda#500": "Red_panda.jpg", "Dodo#500": "Dodo.jpg"]
        let current = ["Okapi": "Okapi_new.jpg", "Red panda": "Red_panda.jpg"]
        XCTAssertEqual(Set(WikiImages.outdatedCopies(savedFrom: saved, current: current)), ["Okapi#500", "Okapi#1280"],
                       "an unchanged photo is kept, and so is one whose article has no known photo")
    }

    func testNothingIsOutdatedWhileNoPhotoHasChanged() {
        let saved = ["Okapi#500": "Okapi.jpg", "Okapi#1280": "Okapi.jpg"]
        XCTAssertTrue(WikiImages.outdatedCopies(savedFrom: saved, current: ["Okapi": "Okapi.jpg"]).isEmpty)
        XCTAssertTrue(WikiImages.outdatedCopies(savedFrom: saved, current: [:]).isEmpty)
        XCTAssertTrue(WikiImages.outdatedCopies(savedFrom: [:], current: ["Okapi": "Okapi.jpg"]).isEmpty)
    }

    func testASavedCopysKeyGivesItsArticleAndSize() {
        XCTAssertEqual(WikiImages.copy(named: "Okapi#500")?.title, "Okapi")
        XCTAssertEqual(WikiImages.copy(named: "Okapi#500")?.size, .card)
        XCTAssertEqual(WikiImages.copy(named: "Brown-throated sloth#1280")?.title, "Brown-throated sloth")
        XCTAssertEqual(WikiImages.copy(named: "Brown-throated sloth#1280")?.size, .hero)
        XCTAssertEqual(WikiImages.copy(named: "C#-sharp#500")?.title, "C#-sharp", "the last # marks the size")
        XCTAssertNil(WikiImages.copy(named: "Okapi"), "no size")
        XCTAssertNil(WikiImages.copy(named: "Okapi#640"), "not a width photos are kept at")
    }
}
