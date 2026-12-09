import XCTest
@testable import Fauna

/// Highlights, sentences and find in page.
@MainActor
final class ReaderTests: XCTestCase {
    private var animal: Animal { AnimalLibrary.load().first { $0.id == "axolotl" }! }

    func testSentencesRebuildTheParagraphExactly() {
        for a in AnimalLibrary.load().prefix(40) {
            for section in ArticleReader.sections(of: a) {
                for p in ReaderText.paragraphs(section.text) {
                    let parts = ReaderText.sentences(p)
                    XCTAssertEqual(parts.joined(), p, "\(a.id) \(section.key)")
                    XCTAssertFalse(parts.isEmpty)
                }
            }
        }
        XCTAssertEqual(ReaderText.sentences("One thing. Two things here. Three.").count, 3)
    }

    func testHighlightsToggleAndSurviveAReset() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fauna-hl-\(UUID()).json")
        let store = AppStore(fileURL: url)
        let sentence = ReaderText.sentences(ReaderText.paragraphs(animal.life)[0])[0]
        XCTAssertFalse(store.hasHighlights(animal))
        store.toggleHighlight(animal, section: "life", sentence: sentence)
        XCTAssertTrue(store.isHighlighted(animal, section: "life", sentence: sentence))
        XCTAssertFalse(store.isHighlighted(animal, section: "home", sentence: sentence), "keyed by section")
        XCTAssertTrue(store.hasHighlights(animal))

        store.resetProgress()
        XCTAssertTrue(store.isHighlighted(animal, section: "life", sentence: sentence), "highlights last forever")
        XCTAssertTrue(AppStore(fileURL: url).isHighlighted(animal, section: "life", sentence: sentence), "saved to disk")

        store.state.showHighlights = false
        store.toggleHighlight(animal, section: "life", sentence: sentence)
        XCTAssertTrue(store.state.showHighlights, "a tap while highlights are hidden shows them again")
        XCTAssertTrue(store.hasHighlights(animal), "and doesn't remove one the reader couldn't see")
        store.toggleHighlight(animal, section: "life", sentence: sentence)
        XCTAssertFalse(store.hasHighlights(animal), "a second tap removes it")
        store.state.showHighlights = false
        store.toggleHighlight(animal, section: "life", sentence: sentence)
        XCTAssertTrue(store.state.showHighlights, "a new highlight turns highlights back on")
        store.clearHighlights(animal)
        XCTAssertFalse(store.hasHighlights(animal))
        try? FileManager.default.removeItem(at: url)
    }

    func testOlderSavedStateStillLoads() throws {
        let json = #"{"hasOnboarded":true,"bookmarkedIDs":["axolotl"]}"#
        let state = try JSONDecoder.fauna.decode(AppState.self, from: Data(json.utf8))
        XCTAssertTrue(state.highlights.isEmpty)
        XCTAssertTrue(state.showHighlights)
        XCTAssertEqual(state.bookmarkedIDs, ["axolotl"])
    }

    func testFindCountsAndCyclesThroughMatches() {
        let reader = ArticleReader(animal: animal)
        reader.query = "AXOLOTL"
        reader.refresh(measured: { $0 })
        let expected = ArticleReader.sections(of: animal).map { section in
            section.text.lowercased().components(separatedBy: "axolotl").count - 1
        }.reduce(0, +)
        XCTAssertEqual(reader.matches.count, expected, "case doesn't matter")
        XCTAssertGreaterThan(expected, 1)
        XCTAssertEqual(reader.index, 0)
        reader.next()
        XCTAssertEqual(reader.index, 1)
        reader.previous(); reader.previous()
        XCTAssertEqual(reader.index, expected - 1, "wraps round")
        reader.query = "zzqqxx"
        reader.refresh(measured: { $0 })
        XCTAssertTrue(reader.matches.isEmpty)
        XCTAssertNil(reader.current)
        reader.endFind()
        XCTAssertFalse(reader.finding)
    }

    /// The same animal with its opening paragraph rewritten, as a content update would deliver it.
    private func corrected(_ a: Animal, lede: String) throws -> Animal {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(a)) as? [String: Any])
        json["lede"] = lede
        return try JSONDecoder().decode(Animal.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func testEveryStepAndRecountAsksForAScroll() throws {
        // One match only, so stepping can't change which match is current.
        let once = try corrected(animal, lede: "A zzqqxx walks in.")
        let reader = ArticleReader(animal: once)
        XCTAssertEqual(reader.scrollRequest, 0)
        reader.query = "zzqq"
        reader.refresh(measured: { $0 })
        XCTAssertEqual(reader.matches.count, 1)
        XCTAssertEqual(reader.scrollRequest, 1, "finding something scrolls to it")
        let only = reader.current
        reader.next()
        XCTAssertEqual(reader.current, only)
        XCTAssertEqual(reader.scrollRequest, 2, "the same match again still asks for the scroll")
        reader.previous()
        XCTAssertEqual(reader.scrollRequest, 3)
        reader.query = "zzqqxx"
        reader.refresh(measured: { $0 })
        XCTAssertEqual(reader.current, only, "typing on keeps the match")
        XCTAssertEqual(reader.scrollRequest, 4, "and scrolls back to it")

        reader.query = "zzqqxxzz"
        reader.refresh(measured: { $0 })
        reader.next()
        reader.previous()
        XCTAssertTrue(reader.matches.isEmpty)
        XCTAssertEqual(reader.scrollRequest, 4, "nothing found, nowhere to scroll")
    }

    func testFindFollowsACorrectedArticle() throws {
        let reader = ArticleReader(animal: animal)
        reader.query = "zzqqxx"
        reader.refresh(measured: { $0 })
        XCTAssertTrue(reader.matches.isEmpty)

        // A content update swaps in the same animal with new text: find searches what's on screen.
        reader.animal = try corrected(animal, lede: "Zzqqxx first. Then zzqqxx again.")
        reader.refresh(measured: { $0 })
        XCTAssertEqual(reader.matches.count, 2)
        XCTAssertEqual(reader.current, FindMatch(section: "lede", paragraph: 0, occurrence: 0))
    }

    func testAHighlightFollowsItsSentenceWhenAnUpdateRewordsIt() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fauna-hl-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = AppStore(library: [animal], fileURL: url)
        let old = ReaderText.sentences(animal.lede)[0]
        store.toggleHighlight(animal, section: "lede", sentence: old)
        let updated = try corrected(animal, lede: animal.lede.replacingOccurrences(
            of: "leave the water.", with: "leave the water for good."))
        let now = ReaderText.sentences(updated.lede)[0]
        XCTAssertNotEqual(now, old)

        // A new bundle (app update) carries the highlight over at launch.
        XCTAssertTrue(AppStore(library: [updated], fileURL: url).isHighlighted(updated, section: "lede", sentence: now))

        // So does a published update.
        store.applyLibrary([updated])
        XCTAssertTrue(store.isHighlighted(updated, section: "lede", sentence: now), "moves to the reworded sentence")
        XCTAssertEqual(store.state.highlights[animal.id]?.count, 1)

        // Text rewritten beyond recognition doesn't pull the highlight onto an unrelated sentence.
        let other = try corrected(updated, lede: "Zzqqxx first. Then zzqqxx again.")
        store.applyLibrary([other])
        XCTAssertFalse(ReaderText.sentences(other.lede).contains { store.isHighlighted(other, section: "lede", sentence: $0) })
    }

    func testAShortHighlightDoesNotJumpToALongerSentenceThatSharesItsWords() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fauna-hl-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let shark = try XCTUnwrap(AnimalLibrary.load().first { $0.id == "whale-shark" })
        let store = AppStore(library: [shark], fileURL: url)
        let short = "Whale sharks are endangered. "
        XCTAssertTrue(shark.outlook.hasPrefix(short))
        store.toggleHighlight(shark, section: "outlook", sentence: short)

        // An update drops that sentence; the next one also mentions whale sharks, but says something else.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(shark)) as? [String: Any])
        json["outlook"] = String(shark.outlook.dropFirst(short.count))
        let updated = try JSONDecoder().decode(Animal.self, from: JSONSerialization.data(withJSONObject: json))
        store.applyLibrary([updated])
        let sentences = ReaderText.paragraphs(updated.outlook).flatMap(ReaderText.sentences)
        XCTAssertFalse(sentences.contains { store.isHighlighted(updated, section: "outlook", sentence: $0) })
    }

    func testFindIgnoresTheOkinaAndApostropheAndDashStyles() {
        let text = AttributedString("The Kauaʻi ʻōʻō and the tortoise’s shell, at −40 °C.")
        let kauai = ReaderText.ranges(of: "kauai", in: text)
        XCTAssertEqual(kauai.count, 1)
        XCTAssertEqual(String(text[kauai[0]].characters), "Kauaʻi", "the match covers the word as written")
        XCTAssertEqual(ReaderText.ranges(of: "tortoise's", in: text).count, 1)
        XCTAssertEqual(ReaderText.ranges(of: "tortoise’s", in: text).count, 1)
        XCTAssertEqual(ReaderText.ranges(of: "-40", in: text).count, 1)
        XCTAssertEqual(ReaderText.ranges(of: "oo", in: text).count, 1, "ʻōʻō, accents and ʻokina aside")
        XCTAssertTrue(ReaderText.ranges(of: "ʻ", in: text).isEmpty)
    }

    func testFindKnowsWhereEachMatchSitsInItsParagraph() throws {
        let reader = ArticleReader(animal: try corrected(animal,
            lede: "Zzqqxx first. Then a much longer stretch of words, and finally zzqqxx."))
        reader.query = "zzqqxx"
        reader.refresh(measured: { $0 })
        XCTAssertEqual(reader.matches.count, 2)
        XCTAssertEqual(reader.position, 0, accuracy: 0.001, "the first opens the paragraph")
        reader.next()
        XCTAssertGreaterThan(reader.position, 0.8, "the second is near its end")
        reader.endFind()
        XCTAssertEqual(reader.position, 0.5)
    }

    func testUnquizzedLeavesOutPassedAndExcludedAnimals() {
        let store = AppStore.demo()
        let ids = store.unquizzed(excluding: ["jaguar"]).map(\.id)
        XCTAssertFalse(ids.contains("jaguar"))
        XCTAssertFalse(ids.contains("axolotl"), "already passed")
        XCTAssertTrue(ids.contains("atlantic-puffin"))
    }
}
