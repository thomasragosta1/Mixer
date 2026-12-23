import SwiftUI
import UIKit
import XCTest
@testable import Fauna

/// No word is broken mid-word ("Hippopotamu/s"), at any text size and on any iPhone width, measured
/// with the fonts the app draws with. And nothing changes at the default text size on 375 points and up.
final class WholeWordsTests: XCTestCase {
    private static let animals = AnimalLibrary.load()
    private var animals: [Animal] { Self.animals }
    private let accessibilitySizes: [DynamicTypeSize] = [.accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5]
    /// Screen widths, from an iPhone SE with Display Zoom to the largest iPhone.
    private let widths: [CGFloat] = [320, 375, 393, 402, 430, 440]

    private func heading(_ size: CGFloat, bold: Bool) -> UIFont { WholeWords.font(size, bold ? .heavy : .bold, .serif) }

    func testTheHelperMeasuresPiecesBetweenBreaks() {
        let font = WholeWords.font(17, .semibold)
        XCTAssertEqual(WholeWords.widest(["Fringe-limbed Treefrog"], font: font),
                       WholeWords.widest(["Fringe-", "limbed", "Treefrog"], font: font), accuracy: 0.01)
        XCTAssertEqual(WholeWords.widest(["8–10 years"], font: font), WholeWords.widest(["8–", "10", "years"], font: font), accuracy: 0.01)
        XCTAssertEqual(WholeWords.widest([], font: font), 0)
        XCTAssertGreaterThan(WholeWords.widest(["CHROMOSOMES"], font: font, kern: 0.8), WholeWords.widest(["CHROMOSOMES"], font: font))
    }

    func testAWordThatFitsKeepsItsSizeAndOneThatDoesNotIsShrunkToFit() {
        XCTAssertNil(WholeWords.size(["Moose"], full: 19, room: 134) { heading($0, bold: false) })
        XCTAssertNil(WholeWords.size(["Hippopotamus"], full: 19, room: 0) { heading($0, bold: false) }, "not measured yet")
        // Card names: two columns, or one at accessibility sizes (14 points of padding either side).
        let names = Set(animals.map(\.name).filter { WholeWords.widest([$0], font: heading(19, bold: false)) > 95 })
        XCTAssertTrue(names.contains("Hippopotamus"))
        for name in names {
            for bold in [false, true] {
                for size in accessibilitySizes {
                    let full = WholeWords.pointSize(.title3, at: size)
                    for width in widths {
                        let room = width - 64
                        let drawn = WholeWords.size([name], full: full, room: room) { heading($0, bold: bold) } ?? full
                        XCTAssertLessThanOrEqual(WholeWords.widest([name], font: heading(drawn, bold: bold)), room, "\(name) at \(size), \(width)")
                        XCTAssertLessThanOrEqual(drawn, full)
                    }
                }
                let drawn = WholeWords.size([name], full: 19, room: 107) { heading($0, bold: bold) } ?? 19
                XCTAssertLessThanOrEqual(WholeWords.widest([name], font: heading(drawn, bold: bold)), 107, "\(name) on a 320-point screen")
                XCTAssertGreaterThanOrEqual(drawn, 12, "\(name) is still easy to read")
            }
        }
    }

    /// The article is 22 points in from either edge; two tiles stand 12 apart with 14 of padding.
    func testFactTilesStayTwoToARowAtTheDefaultSize() {
        for a in animals {
            for imperial in [false, true] {
                let facts = a.facts.map { Fact(label: $0.label, value: UnitText.localize($0.value, imperial: imperial)) }
                for bold in [false, true] {
                    XCTAssertFalse(FactGrid.hasWord(in: facts, widerThan: (375 - 44 - 12) / 2 - 28, at: .large, bold: bold), a.id)
                }
            }
        }
        // On a 320-point screen "Phytoplankton" doesn't fit half the row.
        let pyrosome = animals.filter { $0.facts.contains { $0.value.contains("Phytoplankton") } }
        for a in pyrosome {
            XCTAssertTrue(FactGrid.hasWord(in: a.facts, widerThan: (320 - 44 - 12) / 2 - 28, at: .large, bold: false), a.id)
        }
    }

    /// The weight sheet's rows: 42 points of sheet and card padding either side, and 70 for the icon.
    func testWeightsStayBesideNamesAtTheDefaultSize() {
        var sheets = 0
        for a in animals {
            for item in a.facts {
                guard let c = SizeComparison.make(for: item, of: a), c.kind == .weight else { continue }
                sheets += 1
                for imperial in [false, true] {
                    for bold in [false, true] {
                        for (name, value) in [(a.name, c.valueText), (c.reference.name, c.referenceText)] {
                            let weight = UnitText.localize(value, imperial: imperial)
                            XCTAssertFalse(SizeComparisonView.breaksBesideWeight(name, weight: weight, room: 375 - 154, at: .large, bold: bold),
                                           "\(name), \(weight)")
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(sheets, 200)
    }

    /// Answers sit inside 22 points of page and 16 of button padding either side.
    func testQuizAnswersShrinkOnlyALittle() {
        let full = WholeWords.pointSize(.body, at: .accessibility5)
        // Only a long word can be too wide.
        let questions = animals.flatMap(\.quiz).filter { $0.choices.contains { $0.split(separator: " ").contains { $0.count >= 10 } } }
        XCTAssertGreaterThan(questions.count, 50)
        for q in questions {
            for width in [320, 375, 402] as [CGFloat] {
                let room = width - 76
                func font(_ size: CGFloat) -> UIFont { WholeWords.font(size, .bold) }
                let drawn = WholeWords.size(q.choices, full: full, room: room, font: font) ?? full
                XCTAssertLessThanOrEqual(WholeWords.widest(q.choices, font: font(drawn)), room, q.prompt)
                XCTAssertGreaterThanOrEqual(drawn, 26, "\(q.prompt): larger than the largest ordinary text size")
            }
        }
    }

    /// The article's title, section headings and tagline, and the quiz's questions, at the default size:
    /// 22 points of page either side, and 38 for a heading's symbol.
    func testDisplayTextIsUnchangedAtTheDefaultSize() {
        let headings = animals.flatMap { ["Help the \($0.name)", "People and the \($0.name)"] } + ["What makes it remarkable"]
        XCTAssertLessThanOrEqual(WholeWords.widest(animals.map(\.name), font: heading(44, bold: false)), 331)
        XCTAssertLessThanOrEqual(WholeWords.widest(headings, font: heading(22, bold: true)), 293)
        XCTAssertLessThanOrEqual(WholeWords.widest(animals.map { "“\($0.tagline)”" }, font: WholeWords.font(27, .bold, .serif)), 331)
        XCTAssertLessThanOrEqual(WholeWords.widest(animals.flatMap(\.quiz).map(\.prompt), font: heading(30, bold: true)), 331)
    }

    /// The same texts at the largest size (the title's 44 points become about 78), where long words are shrunk.
    func testLongWordsInDisplayTextShrinkToTheirLine() {
        let words = Set((animals.map(\.name) + animals.flatMap(\.quiz).map(\.prompt))
            .flatMap { $0.components(separatedBy: " ") }.filter { $0.count >= 11 })
        XCTAssertTrue(words.contains("Hippopotamus"))
        for word in words {
            for (full, room) in [(78, 276), (78, 349), (62, 276), (56, 238)] as [(CGFloat, CGFloat)] {
                let drawn = WholeWords.size([word], full: full, room: room) { heading($0, bold: true) } ?? full
                XCTAssertLessThanOrEqual(WholeWords.widest([word], font: heading(drawn, bold: true)), room, word)
                XCTAssertGreaterThanOrEqual(drawn, 26, "\(word): larger than the largest ordinary text size")
            }
        }
    }

    func testOnlyAWordTooWideForItsLineIsDrawnSmaller() throws {
        let text = "Few conservationists expected it, but conservation worked."
        let full = WholeWords.pointSize(.body, at: .accessibility5)
        var shown = AttributedString(text)
        WholeWords.shrinkWideWords(in: &shown, full: full, room: 0, design: .serif, bold: false)
        XCTAssertEqual(shown, AttributedString(text), "not measured yet")
        WholeWords.shrinkWideWords(in: &shown, full: 17, room: 331, design: .serif, bold: true)
        XCTAssertEqual(shown, AttributedString(text), "everything fits at the default size")

        WholeWords.shrinkWideWords(in: &shown, full: full, room: 331, design: .serif, bold: false)
        XCTAssertEqual(String(shown.characters), text)
        let long: Font? = shown[try XCTUnwrap(shown.range(of: "conservationists"))].font
        let short: Font? = shown[try XCTUnwrap(shown.range(of: "expected"))].font
        XCTAssertNotNil(long)
        XCTAssertNil(short)

        // A web address wraps, as it always has, rather than shrink until it can't be read.
        var address = AttributedString("From raw.githubusercontent.com today.")
        let before = address
        WholeWords.shrinkWideWords(in: &address, full: full, room: 256, bold: true)
        XCTAssertEqual(address, before)
    }

    /// At the largest size every long word of every article is drawn whole, on the narrowest screen too.
    @MainActor func testNoArticleWordIsLeftBroken() {
        let full = WholeWords.pointSize(.body, at: .accessibility5)
        let texts: [String] = animals.flatMap { a in ArticleReader.sections(of: a).map { $0.text } }
        let words = Set(texts.flatMap { $0.components(separatedBy: .whitespacesAndNewlines) }.filter { $0.count >= 14 })
        XCTAssertGreaterThan(words.count, 100)
        for word in words {
            let drawn = WholeWords.size([word], full: full, room: 276) { WholeWords.font($0, .regular, .serif) } ?? full
            XCTAssertGreaterThanOrEqual(drawn, full * 0.45, word)
        }
    }

    /// Italics are measured as italics: New York's are narrower than its upright letters.
    func testItalicsAreMeasuredAsDrawn() {
        let upright = WholeWords.font(43, .regular, .serif), italic = WholeWords.font(43, .regular, .serif, italic: true)
        XCTAssertTrue(italic.fontDescriptor.symbolicTraits.contains(.traitItalic))
        XCTAssertNotEqual(WholeWords.widest(["Hyalinobatrachium"], font: upright), WholeWords.widest(["Hyalinobatrachium"], font: italic))
    }

    func testACapsuleStopsRoundingAroundWrappedLabels() {
        let line = CGRect(x: 0, y: 0, width: 200, height: 52)
        XCTAssertEqual(WrappingCapsule().path(in: line), Capsule().path(in: line), "one line is a plain capsule")
        let wrapped = CGRect(x: 0, y: 0, width: 241, height: 165)
        XCTAssertTrue(WrappingCapsule().path(in: wrapped).contains(CGPoint(x: 12, y: 12)))
        XCTAssertFalse(Capsule().path(in: wrapped).contains(CGPoint(x: 12, y: 12)))
    }

    /// Focus chips: the row in Settings (72 points narrower than the screen) and in onboarding (48).
    @MainActor func testFocusChipsFitTheirRow() {
        let titles = AnimalGroup.allCases.map { ($0.title, $0.symbol) } + Region.allCases.map { ($0.title, $0.symbol) }
        for width in widths {
            for row in [width - 72, width - 48] {
                let size = FocusPicker.largestChipText(in: row)
                for bold in [false, true] {
                    let icon = UIImage.SymbolConfiguration(pointSize: WholeWords.pointSize(.footnote, at: size), weight: bold ? .heavy : .bold)
                    for (title, symbol) in titles {
                        for name in [symbol, "checkmark"] {
                            let image = UIImage(systemName: name, withConfiguration: icon)
                            XCTAssertNotNil(image, name)
                            // 14 points of padding either side and 6 between the symbol and the words.
                            let room = row - 34 - (image?.size.width ?? 0)
                            let font = WholeWords.font(WholeWords.pointSize(.subheadline, at: size), bold ? .bold : .semibold)
                            XCTAssertLessThanOrEqual(WholeWords.widest([title], font: font), room, "\(title) with \(name), \(row) points, bold: \(bold)")
                        }
                    }
                }
            }
        }
    }
}
