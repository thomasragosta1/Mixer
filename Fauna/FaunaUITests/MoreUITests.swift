import XCTest

/// More end-to-end checks: units in the article, article sections, focus edge cases, large text.
@MainActor
final class MoreUITests: XCTestCase {
    private func launch(_ args: [String] = ["-FaunaDemo"]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = args + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    private func any(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    private func button(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    /// The Journal's count, which VoiceOver reads as one line: "12 of 410 animals discovered".
    private func journalCount(_ app: XCUIApplication, _ met: Int) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "\(met) of \(LibraryFacts.total) animals discovered")).firstMatch
    }

    /// "Take the quiz", at the end of today's article.
    private func pill(_ app: XCUIApplication) -> XCUIElement { app.buttons["unlock.quiz"] }

    @discardableResult
    private func scroll(_ app: XCUIApplication, to element: XCUIElement, maxSwipes: Int = 25) -> Bool {
        for _ in 0..<maxSwipes {
            if element.exists && element.isHittable { return true }
            app.swipeUp()
        }
        return element.exists
    }

    private func tab(_ app: XCUIApplication, _ name: String) {
        let b = app.tabBars.buttons[name]
        XCTAssertTrue(b.waitForExistence(timeout: 10))
        b.tap()
    }

    private func setUnits(_ app: XCUIApplication, _ name: String) {
        tab(app, "Journal")
        let gear = app.navigationBars["Journal"].buttons["Settings"]
        let journal = app.tabBars.buttons["Journal"]
        // A slow simulator can lose a tap made while the app is still starting. Only a tab that
        // never opened is tapped again: a Journal without its button is the app's fault, and fails.
        if !gear.waitForExistence(timeout: 10) {
            // Shown in the CI log, to tell the two apart.
            print("TAB-TAP miss: selected=\(journal.isSelected) hittable=\(journal.isHittable) frame=\(journal.frame) "
                  + "buttons=\(app.buttons.allElementsBoundByIndex.prefix(12).map(\.label))")
            if !journal.isSelected { journal.tap() }
        }
        XCTAssertTrue(gear.waitForExistence(timeout: 10), "no settings button in the Journal")
        gear.tap()
        let seg = app.buttons[name]
        XCTAssertTrue(scroll(app, to: seg))
        seg.tap()
        app.buttons["Done"].tap()
        tab(app, "Today")
    }

    private func openQuiz(_ app: XCUIApplication) {
        XCTAssertTrue(pill(app).waitForExistence(timeout: 15))
        // At the largest text size the article is many more screens long.
        XCTAssertTrue(scroll(app, to: pill(app), maxSwipes: 70))
        tapOpensQuiz(app, pill(app))
    }

    /// Taps a button that opens a quiz. On a slow simulator the page can still be gliding from the
    /// last swipe, and a tap then only stops it: wait until the button can be reached, and retry a
    /// missed tap.
    private func tapOpensQuiz(_ app: XCUIApplication, _ button: XCUIElement) {
        let opened = app.staticTexts["1 of 3"]
        for attempt in 1...3 {
            settle(button)
            if button.exists { button.tap() }
            if opened.waitForExistence(timeout: 8) { return }
            // Shown in the CI log, to tell a tap that never landed from a quiz that was slow to appear.
            print("QUIZ-OPEN miss \(attempt): exists=\(button.exists) hittable=\(button.isHittable) frame=\(button.frame) "
                  + "window=\(app.windows.firstMatch.frame) buttons=\(app.buttons.allElementsBoundByIndex.prefix(12).map(\.label))")
        }
        XCTAssertTrue(opened.waitForExistence(timeout: 5), "quiz didn't open")
    }

    /// Waits until the element can be reached and has stopped moving (the page can still be gliding
    /// from the last swipe), so a tap isn't spent only stopping the scroll.
    private func settle(_ element: XCUIElement, timeout: TimeInterval = 10) {
        let deadline = Date().addingTimeInterval(timeout)
        var lastY = CGFloat.infinity
        while Date() < deadline {
            if element.exists && element.isHittable {
                let y = element.frame.midY
                if abs(y - lastY) < 1 { return }
                lastY = y
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        }
    }

    private func answerCorrectly(_ app: XCUIApplication, questions: Int = 3) {
        for q in 0..<questions {
            app.buttons["quiz.choice.correct"].firstMatch.tap()
            let next = app.buttons[q < 2 ? "Next question" : "See results"]
            XCTAssertTrue(next.waitForExistence(timeout: 5))
            next.tap()
        }
    }

    // MARK: Units in the article

    func testImperialFactsInTheArticle() {
        let app = launch()
        setUnits(app, "Imperial")
        XCTAssertTrue(scroll(app, to: any(app, "Weight: 6.6–13 lb")), "Red Panda's 3–6 kg should read in pounds")
    }

    func testMetricFactsInTheArticle() {
        let app = launch()
        setUnits(app, "Metric")
        XCTAssertTrue(scroll(app, to: any(app, "Weight: 3–6 kg")))
    }

    // MARK: Quiz flow

    func testQuizCountsUp() {
        let app = launch()
        openQuiz(app)
        app.buttons["quiz.choice.correct"].tap()
        app.buttons["Next question"].tap()
        XCTAssertTrue(app.staticTexts["2 of 3"].waitForExistence(timeout: 5))
    }

    func testLastQuestionLeadsToResults() {
        let app = launch()
        openQuiz(app)
        for _ in 0..<2 {
            app.buttons["quiz.choice.correct"].tap()
            app.buttons["Next question"].tap()
        }
        app.buttons["quiz.choice.correct"].tap()
        XCTAssertTrue(app.buttons["See results"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Next question"].exists)
    }

    func testPassingCountsInTheJournal() {
        let app = launch()
        openQuiz(app)
        answerCorrectly(app)
        let meet = button(app, "Meet my next animal")
        XCTAssertTrue(meet.waitForExistence(timeout: 10))
        meet.tap()
        tab(app, "Journal")
        XCTAssertTrue(journalCount(app, 13).waitForExistence(timeout: 5), "12 met + 1")
        let passed = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == '7 of 13 quizzes passed'")).firstMatch
        XCTAssertTrue(passed.exists, "6 passed + Red Panda, out of 13 met")
    }

    func testQuizWorksAfterSwitchingToImperial() {
        let app = launch()
        setUnits(app, "Imperial")
        openQuiz(app)
        answerCorrectly(app)
        XCTAssertTrue(app.staticTexts["3 for 3. You really read it."].waitForExistence(timeout: 10))
    }

    // MARK: Article sections

    func testReadingTimeIsShown() {
        let app = launch()
        XCTAssertTrue(scroll(app, to: any(app, "min read")))
    }

    func testConservationStatusIsShown() {
        let app = launch()
        XCTAssertTrue(scroll(app, to: any(app, "Conservation status: Endangered")))
    }

    func testRangeMapIsShown() {
        let app = launch()
        XCTAssertTrue(scroll(app, to: any(app, "Map of the Red Panda's range")))
    }

    func testDidYouKnowCard() {
        let app = launch()
        XCTAssertTrue(scroll(app, to: any(app, "Did you know?")))
    }

    func testDonateLinkNamesTheOrganisation() {
        let app = launch()
        XCTAssertTrue(scroll(app, to: button(app, "Donate at redpandanetwork.org")))
    }

    func testPhotoViewerShowsTheScientificName() {
        let app = launch()
        let photo = app.descendants(matching: .any)["Photo of the Red Panda"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        XCTAssertTrue(app.staticTexts["Ailurus fulgens"].waitForExistence(timeout: 10))
    }

    // MARK: Journal and Focus

    func testJournalShowsWhatsStillOutThere() {
        let app = launch(["-FaunaDemo", "-FaunaTab", "journal"])
        XCTAssertTrue(scroll(app, to: any(app, "Still out there")))
    }

    func testFocusExplainsItself() {
        let app = launch(["-FaunaDemo", "-FaunaTab", "focus"])
        XCTAssertTrue(any(app, "bugs in eastern Canada").waitForExistence(timeout: 10))
    }

    func testImpossibleFocusWarnsInsteadOfBreaking() throws {
        guard let empty = LibraryFacts.emptyCombination else { throw XCTSkip("every kind lives in every place") }
        let app = launch(["-FaunaDemo", "-FaunaTab", "focus"])
        let kind = button(app, LibraryFacts.groupTitles[empty.group]!)
        XCTAssertTrue(kind.waitForExistence(timeout: 10))
        kind.tap()
        let place = button(app, LibraryFacts.regionTitles[empty.region]!)
        XCTAssertTrue(scroll(app, to: place))
        place.tap()
        XCTAssertTrue(app.staticTexts["No animals match yet"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        tab(app, "Today")
        XCTAssertTrue(pill(app).waitForExistence(timeout: 10), "Today still works")
    }

    func testSourcesCreditAppleMaps() {
        let app = launch(["-FaunaDemo", "-FaunaTab", "focus"])
        let link = button(app, "Sources & Licenses")
        XCTAssertTrue(scroll(app, to: link))
        link.tap()
        XCTAssertTrue(scroll(app, to: any(app, "Apple Maps imagery")))
    }

    func testAnyJournalAnimalCanBeQuizzed() {
        // The Atlantic Puffin is in the demo journal but its quiz was never taken.
        let app = launch(["-FaunaDemo", "-FaunaTab", "journal"])
        let card = button(app, "Atlantic Puffin,")
        XCTAssertTrue(scroll(app, to: card))
        card.tap()
        XCTAssertTrue(app.buttons["article.more"].waitForExistence(timeout: 10), "the article didn't open")
        let take = button(app, "Take the quiz")
        XCTAssertTrue(scroll(app, to: take, maxSwipes: 40), "every journal article ends with its quiz")
        XCTAssertFalse(pill(app).exists, "the quiz that unlocks animals is only on Today")
        tapOpensQuiz(app, take)
        answerCorrectly(app)
        XCTAssertTrue(app.buttons["quiz.notNow"].waitForExistence(timeout: 10))
        XCTAssertFalse(button(app, "Meet my next animal").exists, "journal quizzes don't unlock animals")
        app.buttons["quiz.notNow"].tap()
        XCTAssertTrue(scroll(app, to: button(app, "Retake the quiz")), "and can be taken again")
    }

    func testJournalCanShowOnlyQuizzesToTake() {
        // In the demo, the puffin's quiz was never taken and the axolotl's was passed.
        let app = launch(["-FaunaDemo", "-FaunaTab", "journal"])
        let toTake = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Quiz needed'")).firstMatch
        XCTAssertTrue(toTake.waitForExistence(timeout: 10), "the filter sits above the journal")
        toTake.tap()
        XCTAssertTrue(scroll(app, to: button(app, "Atlantic Puffin,")), "an untaken quiz stays listed")
        // Checked here, not further down: unfiltered, the axolotl sits beside the puffin, and the
        // lazy grid drops cards that are far off screen.
        XCTAssertFalse(button(app, "Axolotl,").exists, "a passed quiz is hidden")
        for _ in 0..<12 { app.swipeDown() }
        app.buttons["All"].tap()
        XCTAssertTrue(scroll(app, to: button(app, "Axolotl,")), "All shows it again")
    }

    func testJournalCanShowOnlyCompletedQuizzes() {
        let app = launch(["-FaunaDemo", "-FaunaTab", "journal"])
        let completed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Completed'")).firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 10))
        completed.tap()
        let axolotl = button(app, "Axolotl,")
        XCTAssertTrue(scroll(app, to: axolotl), "a passed quiz is listed")
        XCTAssertTrue(axolotl.label.contains("quiz passed"), "and announced as passed")
        // Checked here, not further down: unfiltered, the puffin sits beside the axolotl.
        XCTAssertFalse(button(app, "Atlantic Puffin,").exists, "an untaken quiz is hidden")
    }

    /// In the two-column journal, a tap at the very edge of a card must open that card's animal,
    /// never its neighbour's (wide photos used to spill over and take the tap).
    private func edgeTap(open target: String, neighbour: String, dx: CGFloat) {
        let app = launch(["-FaunaDemo", "-FaunaTab", "journal"])
        let card = button(app, "\(target),")
        let other = button(app, "\(neighbour),")
        XCTAssertTrue(scroll(app, to: card))
        // Bring the row well clear of the tab bar, so the tap lands on the card itself.
        for _ in 0..<6 where card.frame.maxY > app.frame.height * 0.7 {
            app.swipeUp(velocity: .slow)
        }
        sleep(2) // let the photos load, since they're what used to steal taps
        let frames = "\(target) card \(card.frame), \(neighbour) card \(other.frame)"
        card.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.5)).tap()
        sleep(3)
        let opened = app.descendants(matching: .any)["Photo of the \(target)"].firstMatch.exists
        let wrong = app.descendants(matching: .any)["Photo of the \(neighbour)"].firstMatch.exists
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "after edge tap on \(target)"
        shot.lifetime = .keepAlways
        add(shot)
        print("EDGE-TAP \(target): opened=\(opened) neighbourOpened=\(wrong) back=\(app.navigationBars.buttons.firstMatch.exists) \(frames)")
        XCTAssertFalse(wrong, "the \(neighbour) opened instead (\(frames))")
        XCTAssertTrue(opened, "the \(target) didn't open (\(frames))")
    }

    func testRightEdgeOfALeftCardOpensThatAnimal() {
        edgeTap(open: "Jaguar", neighbour: "Luna Moth", dx: 0.95)
    }

    func testLeftEdgeOfARightCardOpensThatAnimal() {
        edgeTap(open: "Luna Moth", neighbour: "Jaguar", dx: 0.05)
    }

    // MARK: Red List

    func testTheScaleSpellsOutTheCategory() {
        let app = launch(["-FaunaDemo"])
        let name = app.staticTexts["Endangered"]
        XCTAssertTrue(scroll(app, to: name, maxSwipes: 40), "the red panda's category is written out beside the scale")
    }

    // MARK: Size comparisons

    func testTappingWeightComparesItWithSomethingFamiliar() {
        let app = launch(["-FaunaDemo"])
        let weight = app.buttons["fact.compare.weight"]
        XCTAssertTrue(scroll(app, to: weight), "length and weight facts can be tapped")
        weight.tap()
        XCTAssertTrue(app.navigationBars["How heavy?"].waitForExistence(timeout: 10))
        let sentence = app.staticTexts["size.sentence"]
        XCTAssertTrue(sentence.waitForExistence(timeout: 5))
        XCTAssertTrue(sentence.label.contains("house cat"), sentence.label)
        app.buttons["Done"].tap()
        let length = app.buttons["fact.compare.length"]
        XCTAssertTrue(length.waitForExistence(timeout: 5))
        length.tap()
        XCTAssertTrue(app.navigationBars["How long?"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["size.sentence"].label.contains("as long as"))
    }

    // MARK: Accessibility

    func testLargestTextSizeStillWorks() {
        let app = launch(["-FaunaDemo", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        openQuiz(app)
        answerCorrectly(app)
        XCTAssertTrue(button(app, "Meet my next animal").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["quiz.notNow"].exists)
    }
}
