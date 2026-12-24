import XCTest

/// Drives the real app in the simulator. `-FaunaDemo` starts with sample history (Red Panda today,
/// 12 animals met); `-FaunaOnboarding` starts fresh. Neither touches saved progress.
@MainActor
final class FaunaUITests: XCTestCase {

    // MARK: Helpers

    private func launch(_ args: String...) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = args + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        return app
    }

    /// The Journal's count, which VoiceOver reads as one line: "12 of 410 animals discovered".
    private func journalCount(_ app: XCUIApplication, _ met: Int) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "\(met) of \(LibraryFacts.total) animals discovered")).firstMatch
    }

    /// Labels of buttons can start with an icon's name, so match on what they contain.
    private func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    private func button(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    /// "Take the quiz", at the end of today's article (there's no floating button).
    private func unlockPill(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["unlock.quiz"]
    }

    private func tab(_ app: XCUIApplication, _ name: String) {
        let button = app.tabBars.buttons[name]
        XCTAssertTrue(button.waitForExistence(timeout: 10), "no \(name) tab")
        button.tap()
    }

    /// Articles have no back arrow; going back is a drag from the left edge.
    private func swipeBack(_ app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    /// Scrolls the frontmost scroll view until `element` is on screen.
    @discardableResult
    private func scroll(_ app: XCUIApplication, to element: XCUIElement, maxSwipes: Int = 25) -> Bool {
        for _ in 0..<maxSwipes {
            if element.exists && element.isHittable { return true }
            app.swipeUp()
        }
        return element.exists
    }

    /// Waits until an element can actually be tapped (not mid-animation), then taps it.
    private func tapWhenReady(_ element: XCUIElement, timeout: TimeInterval = 10) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout), "\(element) never appeared")
        let deadline = Date().addingTimeInterval(timeout)
        while !element.isHittable && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        element.tap()
    }

    /// Waits until an element is on screen where a finger can reach it; false if it never is.
    private func becomesHittable(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        guard element.waitForExistence(timeout: timeout) else { return false }
        let deadline = Date().addingTimeInterval(timeout)
        while !element.isHittable && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return element.isHittable
    }

    /// Waits for an element to go away; false if it's still there when the time runs out.
    private func goesAway(_ element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while element.exists && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        return !element.exists
    }

    /// Waits for an element's label to read `label`; false if it never does.
    private func reads(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 8) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !(element.exists && element.label == label) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return element.exists && element.label == label
    }

    /// The article's actions (highlight, find, share, bookmark) hang under the one "more" button
    /// at the top right, which reads "More" while they're put away and "Close actions" while
    /// they show. Opens them if they're put away.
    private func openActions(_ app: XCUIApplication) {
        let more = app.buttons["article.more"]
        XCTAssertTrue(more.waitForExistence(timeout: 15), "no more button on the article")
        // The page may still be settling: retry a tap that didn't land.
        for _ in 0..<2 where more.label != "Close actions" {
            tapWhenReady(more)
            _ = reads(more, "Close actions")
        }
        XCTAssertEqual(more.label, "Close actions", "the more button didn't open")
        XCTAssertTrue(app.buttons["article.find"].waitForExistence(timeout: 3), "the article's actions didn't show")
    }

    /// Puts the article's actions away again, if they're showing.
    private func closeActions(_ app: XCUIApplication) {
        let more = app.buttons["article.more"]
        if more.label == "Close actions" { tapWhenReady(more) }
        XCTAssertTrue(reads(more, "More"), "the more button didn't close")
        XCTAssertTrue(goesAway(app.buttons["article.find"]), "the article's actions are still there once put away")
    }

    /// Waits for the highlighter to say what a tap on it does next: "Stop highlighting" while
    /// highlighting is on, "Highlight" while it's off. The actions have to be showing.
    private func highlighterReads(_ app: XCUIApplication, _ label: String) -> Bool {
        app.buttons.matching(identifier: "article.highlight")
            .matching(NSPredicate(format: "label == %@", label)).firstMatch.waitForExistence(timeout: 5)
    }

    private func openQuiz(_ app: XCUIApplication) {
        let pill = unlockPill(app)
        XCTAssertTrue(pill.waitForExistence(timeout: 15), "no quiz button on Today")
        XCTAssertTrue(scroll(app, to: pill, maxSwipes: 40), "the quiz is at the end of the article")
        // The button breathes and the page may still be gliding: wait until it has stopped moving,
        // and retry a missed tap.
        let opened = app.staticTexts["1 of 3"]
        for attempt in 1...3 {
            let deadline = Date().addingTimeInterval(10)
            var lastY = CGFloat.infinity
            while Date() < deadline {
                if pill.exists && pill.isHittable {
                    let y = pill.frame.midY
                    if abs(y - lastY) < 1 { break }
                    lastY = y
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            }
            if pill.exists { pill.tap() }
            if opened.waitForExistence(timeout: 8) { return }
            // Shown in the CI log, to tell a tap that never landed from a quiz that was slow to appear.
            print("QUIZ-OPEN miss \(attempt): exists=\(pill.exists) hittable=\(pill.isHittable) frame=\(pill.frame) "
                  + "window=\(app.windows.firstMatch.frame) buttons=\(app.buttons.allElementsBoundByIndex.prefix(12).map(\.label))")
        }
        XCTAssertTrue(opened.waitForExistence(timeout: 5), "quiz didn't open")
    }

    /// Answers the open quiz; `wrong` lists the questions (0-based) to get wrong.
    private func answer(_ app: XCUIApplication, wrong: Set<Int> = []) {
        for q in 0..<3 {
            let id = wrong.contains(q) ? "quiz.choice.wrong" : "quiz.choice.correct"
            let choice = app.buttons[id].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 10), "question \(q + 1) has no \(id)")
            choice.tap()
            let next = app.buttons[q < 2 ? "Next question" : "See results"]
            XCTAssertTrue(next.waitForExistence(timeout: 5))
            next.tap()
        }
    }

    private func title(_ app: XCUIApplication) -> String {
        let t = app.staticTexts["article.title"].firstMatch
        _ = t.waitForExistence(timeout: 10)
        return t.exists ? t.label : ""
    }

    /// Passes today's quiz and meets the next animal straight away; returns its name.
    private func passAndMeetNext(_ app: XCUIApplication) -> String {
        let before = title(app)
        openQuiz(app)
        answer(app)
        XCTAssertTrue(app.staticTexts["3 for 3. You really read it."].waitForExistence(timeout: 10))
        let meet = app.buttons["Meet my next animal"]
        XCTAssertTrue(meet.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["quiz.notNow"].exists, "meeting the next animal is a choice")
        meet.tap()
        var now = title(app)
        for _ in 0..<20 where now == before || now.isEmpty {
            usleep(500_000)
            now = title(app)
        }
        XCTAssertNotEqual(now, before, "a new animal should open on Today")
        return now
    }

    func testPassingOffersAnimalsNotYetQuizzed() {
        let app = launch("-FaunaDemo")
        let before = title(app)
        openQuiz(app)
        answer(app)
        XCTAssertTrue(app.buttons["Meet my next animal"].waitForExistence(timeout: 10))
        let card = app.buttons["quiz.read.0"]
        XCTAssertTrue(card.waitForExistence(timeout: 5), "unquizzed animals show as cards")
        XCTAssertTrue(app.buttons["quiz.notNow"].exists)
        card.tap()
        // The newest animal met but not yet quizzed opens, and its quiz is at the end.
        XCTAssertTrue(app.staticTexts["Jaguar"].waitForExistence(timeout: 10), "the picked animal opens")
        XCTAssertTrue(scroll(app, to: button(app, containing: "Take the quiz"), maxSwipes: 40))
        swipeBack(app)
        XCTAssertTrue(app.staticTexts[before].waitForExistence(timeout: 10), "back to today")
    }

    func testFindInPage() {
        let app = launch("-FaunaDemo")
        XCTAssertTrue(app.buttons["article.more"].waitForExistence(timeout: 15), "no more button on the article")
        XCTAssertFalse(app.buttons["article.find"].exists, "the actions stay put away until they're asked for")
        openActions(app)
        tapWhenReady(app.buttons["article.find"])
        let field = app.textFields["find.field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(goesAway(app.buttons["article.find"]), "choosing find puts the actions away")
        field.typeText("panda")
        let count = app.staticTexts["find.count"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.hasPrefix("1 of "), count.label)
        app.buttons["find.next"].tap()
        XCTAssertTrue(count.label.hasPrefix("2 of "), count.label)
        app.buttons["find.done"].tap()
        XCTAssertFalse(field.waitForExistence(timeout: 2), "Done closes find")
    }

    func testHighlighting() {
        let app = launch("-FaunaDemo")
        let highlighter = app.buttons["article.highlight"]
        // While highlighting is on, every sentence is a link. The licence link at the end of the
        // article is always there, whatever the highlighter does, so it must not count as one.
        let sentences = app.links.matching(NSPredicate(format: "NOT (label CONTAINS[c] %@)", "license"))
        openActions(app)
        XCTAssertTrue(highlighterReads(app, "Highlight"), "highlighting starts off")
        XCTAssertFalse(sentences.firstMatch.exists, "sentences are plain text until it's turned on")
        tapWhenReady(highlighter)
        XCTAssertTrue(goesAway(highlighter), "turning it on puts the actions away, out of the way of the text")
        XCTAssertTrue(sentences.firstMatch.waitForExistence(timeout: 5), "sentences can be tapped")
        XCTAssertTrue(element(app, containing: "Tap a sentence to highlight").waitForExistence(timeout: 5), "the tip shows the first time")
        // Closing the tip keeps highlighting on.
        app.buttons["highlight.close"].tap()
        XCTAssertFalse(app.buttons["highlight.close"].waitForExistence(timeout: 2), "the tip closes")
        openActions(app)
        XCTAssertTrue(highlighterReads(app, "Stop highlighting"), "closing the tip leaves highlighting on")
        closeActions(app)
        let sentence = sentences.firstMatch
        XCTAssertTrue(sentence.waitForExistence(timeout: 5), "sentences can still be tapped")
        sentence.tap()
        // The highlighter turns it off, and on again.
        openActions(app)
        tapWhenReady(highlighter)
        XCTAssertTrue(goesAway(sentences.firstMatch), "and sentences are plain text again")
        openActions(app)
        XCTAssertTrue(highlighterReads(app, "Highlight"), "highlighting is off")
        tapWhenReady(highlighter)
        XCTAssertTrue(sentences.firstMatch.waitForExistence(timeout: 5), "with sentences to tap again")
        XCTAssertFalse(element(app, containing: "Tap a sentence to highlight").exists, "the tip only ever shows once")
        openActions(app)
        XCTAssertTrue(highlighterReads(app, "Stop highlighting"), "and back on")
        // Touch and hold offers hiding them all.
        highlighter.press(forDuration: 1.2)
        let pill = app.buttons["highlight.toggleShown"]
        XCTAssertTrue(pill.waitForExistence(timeout: 5), "holding drops the pill")
        XCTAssertTrue(pill.label.contains("Hide all highlights"))
        pill.tap()
        XCTAssertFalse(pill.waitForExistence(timeout: 2), "the pill closes once used")
        openActions(app)
        highlighter.press(forDuration: 1.2)
        XCTAssertTrue(pill.waitForExistence(timeout: 5))
        XCTAssertTrue(pill.label.contains("See all highlights"), "hidden highlights can be shown again")
    }

    func testSavingTheNextAnimalForTomorrowKeepsItHidden() {
        let app = launch("-FaunaDemo")
        let before = title(app)
        openQuiz(app)
        answer(app)
        let save = app.buttons["quiz.notNow"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        save.tap()
        XCTAssertEqual(title(app), before, "today's animal stays")
        XCTAssertTrue(app.buttons["tomorrow.unlock"].waitForExistence(timeout: 10), "the next one waits, blurred, at the end")
        XCTAssertFalse(unlockPill(app).exists, "no quiz to take again")
        // Once the quiz is passed, the waiting animal floats over the article.
        let unlock = app.buttons["tomorrow.pill"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 5), "the unlocks-tomorrow bar floats")
        unlock.tap()
        XCTAssertTrue(button(app, containing: "Tap again to unlock").waitForExistence(timeout: 3), "one tap only asks for a second")
        XCTAssertEqual(title(app), before, "a single tap doesn't unlock")
        XCTAssertFalse(app.sheets.firstMatch.exists, "no popup")
        sleep(4)
        XCTAssertTrue(button(app, containing: "Unlock it now").exists, "without a second tap it resets")
        XCTAssertEqual(title(app), before)
        // The second tap has three seconds to follow the first. Two separate taps can take a
        // busy simulator longer than that (each waits for the app to settle and looks the bar up
        // again), and a late second tap only asks again. A double tap sends both at once: the
        // first asks for the second, as checked above, and the second unlocks.
        unlock.doubleTap()
        var now = title(app)
        for _ in 0..<10 where now == before || now.isEmpty { usleep(500_000); now = title(app) }
        // Should the simulator have passed that on as a single tap, the bar has reset by now, and
        // two separate taps do the same job (twice over, in case the first pair came too far apart).
        for _ in 0..<2 where now == before || now.isEmpty {
            unlock.tap()
            if button(app, containing: "Tap again to unlock").waitForExistence(timeout: 3) { unlock.tap() }
            for _ in 0..<10 where now == before || now.isEmpty { usleep(500_000); now = title(app) }
        }
        XCTAssertNotEqual(now, before, "confirming unlocks it")
        XCTAssertTrue(unlockPill(app).waitForExistence(timeout: 10), "and its quiz is next")
    }

    // MARK: Onboarding

    func testOnboardingWelcome() {
        let app = launch("-FaunaOnboarding")
        let name = app.staticTexts["Creaturely"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertLessThan(name.frame.height, 100, "the name stays on one line")
        XCTAssertTrue(app.staticTexts["One remarkable animal, every day."].exists)
        XCTAssertTrue(app.buttons["Get started"].exists)
    }

    func testOnboardingSurpriseMeLandsOnToday() {
        let app = launch("-FaunaOnboarding")
        app.buttons["Get started"].tap()
        XCTAssertTrue(app.staticTexts["\(LibraryFacts.total) animals to discover"].waitForExistence(timeout: 5))
        app.buttons["Surprise me"].tap()
        XCTAssertTrue(app.buttons["Not now"].waitForExistence(timeout: 5))
        app.buttons["Not now"].tap()
        XCTAssertTrue(app.tabBars.buttons["Today"].waitForExistence(timeout: 10))
        XCTAssertTrue(unlockPill(app).waitForExistence(timeout: 10))
    }

    func testOnboardingChoosingAKindChangesTheButton() {
        let app = launch("-FaunaOnboarding")
        app.buttons["Get started"].tap()
        let birds = button(app, containing: "Birds")
        XCTAssertTrue(birds.waitForExistence(timeout: 5))
        birds.tap()
        XCTAssertTrue(app.buttons["Continue"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["\(LibraryFacts.count(group: "bird")) animals to discover"].exists)
        XCTAssertFalse(app.buttons["Surprise me"].exists)
    }

    func testOnboardingBugsInEasternNorthAmerica() {
        let app = launch("-FaunaOnboarding")
        app.buttons["Get started"].tap()
        tapWhenReady(button(app, containing: "Insects & Bugs"))
        XCTAssertTrue(app.staticTexts["\(LibraryFacts.count(group: "insect")) animals to discover"].waitForExistence(timeout: 5))
        let east = button(app, containing: "Eastern North America")
        scroll(app, to: east)
        tapWhenReady(east)
        XCTAssertTrue(app.staticTexts["\(LibraryFacts.count(group: "insect", region: "naEast")) animals to discover"].waitForExistence(timeout: 5))
        tapWhenReady(app.buttons["Continue"])
        tapWhenReady(app.buttons["Not now"])
        XCTAssertTrue(unlockPill(app).waitForExistence(timeout: 10))
        let bugs = LibraryFacts.names(group: "insect", region: "naEast")
        XCTAssertTrue(bugs.contains { app.staticTexts[$0].exists }, "today's animal isn't an eastern bug")
    }

    /// However large the text, each step's button stays on screen (what's above it scrolls), so
    /// there is always a way through to the app.
    func testOnboardingCanBeFinishedAtTheLargestTextSize() {
        let app = launch("-FaunaOnboarding", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL")
        for name in ["Get started", "Surprise me", "Not now"] {
            let step = app.buttons[name]
            XCTAssertTrue(becomesHittable(step), "\(name) can't be reached at the largest text size")
            step.tap()
        }
        XCTAssertTrue(app.tabBars.buttons["Today"].waitForExistence(timeout: 10), "onboarding ends on Today")
    }

    // MARK: Today and the quiz

    func testTodayShowsTheDailyAnimal() {
        let app = launch("-FaunaDemo")
        XCTAssertTrue(app.staticTexts["Red Panda"].waitForExistence(timeout: 10))
        XCTAssertTrue(unlockPill(app).exists)
        openActions(app)
        XCTAssertTrue(app.buttons["Share"].exists, "sharing is one of the article's actions")
    }

    func testUnlockOpensTheQuiz() {
        let app = launch("-FaunaDemo")
        openQuiz(app)
        XCTAssertTrue(element(app, containing: "About the Red Panda").exists)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'quiz.choice'")).count, 4)
    }

    func testClosingTheQuizReturnsToTheArticle() {
        let app = launch("-FaunaDemo")
        openQuiz(app)
        app.buttons["Close"].tap()
        XCTAssertTrue(unlockPill(app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Red Panda"].exists, "closing must not change today's animal")
    }

    func testCorrectAnswerFeedback() {
        let app = launch("-FaunaDemo")
        openQuiz(app)
        app.buttons["quiz.choice.correct"].tap()
        XCTAssertTrue(app.staticTexts["Exactly right."].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Next question"].exists)
    }

    func testDoubleTappingNextQuestionAdvancesOnce() {
        let app = launch("-FaunaDemo")
        openQuiz(app)
        app.buttons["quiz.choice.correct"].tap()
        let next = app.buttons["Next question"]
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.doubleTap()
        XCTAssertTrue(app.staticTexts["2 of 3"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["3 of 3"].exists, "a double tap must not skip a question")
    }

    func testWrongAnswerRevealsTheRightOne() {
        let app = launch("-FaunaDemo")
        openQuiz(app)
        app.buttons["quiz.choice.wrong"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Not quite."].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["quiz.choice.correct"].value as? String, "Correct answer")
        XCTAssertFalse(app.buttons["quiz.choice.correct"].isEnabled, "answers lock after a pick")
    }

    func testPassingUnlocksTheNextAnimal() {
        let app = launch("-FaunaDemo")
        let name = passAndMeetNext(app)
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 10), "Today should show the \(name)")
        XCTAssertFalse(element(app, containing: "About the Red Panda").exists)
        XCTAssertTrue(unlockPill(app).waitForExistence(timeout: 10), "you can keep going")
    }

    func testOneWrongAnswerMeansTryAgain() {
        let app = launch("-FaunaDemo")
        openQuiz(app)
        answer(app, wrong: [1])
        XCTAssertTrue(app.staticTexts["2 of 3. So close."].waitForExistence(timeout: 5))
        app.buttons["Try the questions again"].tap()
        XCTAssertTrue(app.staticTexts["1 of 3"].waitForExistence(timeout: 5))
    }

    func testReadItAgainGoesBackToTheArticle() {
        let app = launch("-FaunaDemo")
        openQuiz(app)
        answer(app, wrong: [0, 1, 2])
        XCTAssertTrue(app.staticTexts["0 of 3. Not yet."].waitForExistence(timeout: 5))
        app.buttons["Read it again"].tap()
        XCTAssertTrue(app.staticTexts["Red Panda"].waitForExistence(timeout: 5))
        XCTAssertTrue(unlockPill(app).exists)
    }

    func testThreeUnlocksInARow() {
        let app = launch("-FaunaDemo")
        var names: Set<String> = []
        for _ in 0..<3 { names.insert(passAndMeetNext(app)) }
        XCTAssertEqual(names.count, 3, "each unlock should bring a different animal")
        tab(app, "Journal")
        XCTAssertTrue(journalCount(app, 15).waitForExistence(timeout: 5), "12 met + 3 unlocked")
    }

    func testPhotoViewerOpensAndCloses() {
        let app = launch("-FaunaDemo")
        let photo = app.descendants(matching: .any)["Photo of the Red Panda"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        let close = app.buttons["Close"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        XCTAssertTrue(unlockPill(app).waitForExistence(timeout: 5))
    }

    func testArticleEndsWithAttributionAndHelp() {
        let app = launch("-FaunaDemo")
        XCTAssertTrue(scroll(app, to: element(app, containing: "Help the Red Panda")), "no Help section")
        let wiki = button(app, containing: "Read the full article on Wikipedia")
        XCTAssertTrue(scroll(app, to: wiki), "no link to Wikipedia")
        XCTAssertTrue(element(app, containing: "CC BY-SA 4.0").exists, "no license notice")
    }

    func testUnlockCardAtTheEndOfTheArticle() {
        let app = launch("-FaunaDemo")
        XCTAssertTrue(app.staticTexts["Red Panda"].waitForExistence(timeout: 10))
        // The card's own button is already there, far down the page (the article isn't lazy), but
        // no quiz button may be on screen yet.
        XCTAssertTrue(unlockPill(app).waitForExistence(timeout: 10))
        let quizButtons = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Take the quiz'")).allElementsBoundByIndex
        XCTAssertFalse(quizButtons.contains { $0.isHittable }, "no floating quiz button while reading")
        let card = element(app, containing: "Ready for your quiz?")
        XCTAssertTrue(scroll(app, to: card, maxSwipes: 40))
        button(app, containing: "Take the quiz").tap()
        XCTAssertTrue(app.staticTexts["1 of 3"].waitForExistence(timeout: 10))
    }

    // MARK: Journal

    func testJournalShowsProgress() {
        let app = launch("-FaunaDemo", "-FaunaTab", "journal")
        XCTAssertTrue(app.navigationBars["Journal"].waitForExistence(timeout: 10))
        XCTAssertTrue(journalCount(app, 12).waitForExistence(timeout: 5))
    }

    func testJournalTodayCardOpensToday() {
        let app = launch("-FaunaDemo", "-FaunaTab", "journal")
        let card = button(app, containing: "Red Panda,")
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        // Tap near the edge next to the neighbouring card, where a wide photo used to steal taps.
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(unlockPill(app).waitForExistence(timeout: 10))
        XCTAssertTrue(app.tabBars.buttons["Today"].isSelected, "should switch to Today")
        XCTAssertTrue(app.staticTexts["Red Panda"].exists, "Today should show today's animal")
        XCTAssertFalse(app.navigationBars["Journal"].exists)
    }

    func testJournalOpensAPastAnimal() {
        let app = launch("-FaunaDemo", "-FaunaTab", "journal")
        let card = button(app, containing: "Axolotl,")
        XCTAssertTrue(scroll(app, to: card))
        card.tap()
        XCTAssertTrue(app.staticTexts["Axolotl"].waitForExistence(timeout: 10))
        XCTAssertFalse(unlockPill(app).exists, "past animals don't unlock new ones")
    }

    func testRetakingAPassedQuizIsPracticeOnly() {
        let app = launch("-FaunaDemo", "-FaunaTab", "journal")
        let card = button(app, containing: "Axolotl,")
        XCTAssertTrue(scroll(app, to: card))
        card.tap()
        let retake = button(app, containing: "Retake the quiz")
        XCTAssertTrue(scroll(app, to: retake), "passed quizzes can be retaken")
        retake.tap()
        XCTAssertTrue(app.staticTexts["1 of 3"].waitForExistence(timeout: 10))
        answer(app)
        // Practice offers other animals still to quiz, or "Not now"; never a new animal.
        XCTAssertTrue(app.buttons["quiz.notNow"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["quiz.read.0"].exists, "unquizzed animals are offered")
        XCTAssertFalse(button(app, containing: "Meet my next animal").exists, "practice must not unlock an animal")
        app.buttons["quiz.notNow"].tap()
        tab(app, "Journal")
        XCTAssertTrue(journalCount(app, 12).waitForExistence(timeout: 5))
    }

    func testLockedTileSendsYouToToday() {
        let app = launch("-FaunaDemo", "-FaunaTab", "journal")
        let locked = button(app, containing: "Undiscovered")
        XCTAssertTrue(scroll(app, to: locked))
        locked.tap()
        XCTAssertTrue(unlockPill(app).waitForExistence(timeout: 10))
    }

    // MARK: Settings and bookmarks

    func testSettingsOpenFromTheJournal() {
        let app = launch("-FaunaDemo", "-FaunaTab", "journal")
        let gear = app.navigationBars["Journal"].buttons["Settings"]
        XCTAssertTrue(gear.waitForExistence(timeout: 10), "a settings button at the top right of the Journal")
        gear.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        XCTAssertTrue(button(app, containing: "Mammals").exists, "focus lives in Settings")
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Journal"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.tabBars.buttons["Focus"].exists, "Focus is no longer a tab")
    }

    func testBookmarkAnArticle() {
        let app = launch("-FaunaDemo")
        tab(app, "Bookmarks")
        XCTAssertTrue(app.staticTexts["No bookmarks yet"].waitForExistence(timeout: 10))
        tab(app, "Today")
        openActions(app)
        let bookmark = app.buttons["article.bookmark"]
        XCTAssertTrue(bookmark.waitForExistence(timeout: 10), "a bookmark among the article's actions")
        XCTAssertEqual(bookmark.label, "Bookmark")
        bookmark.tap()
        // The actions stay down after a bookmark, so the button shows what it did.
        XCTAssertEqual(app.buttons["article.bookmark"].label, "Remove bookmark")
        closeActions(app)
        tab(app, "Bookmarks")
        let card = button(app, containing: "Red Panda, bookmarked")
        XCTAssertTrue(card.waitForExistence(timeout: 10), "the bookmarked animal is listed")
        card.tap()
        openActions(app)
        let inside = app.buttons["article.bookmark"]
        XCTAssertTrue(inside.waitForExistence(timeout: 10))
        XCTAssertEqual(inside.label, "Remove bookmark")
        inside.tap()
        closeActions(app)
        swipeBack(app)
        XCTAssertTrue(app.staticTexts["No bookmarks yet"].waitForExistence(timeout: 10), "removing it empties the tab")
    }

    // MARK: Focus

    func testFocusListsKindsAndPlaces() {
        let app = launch("-FaunaDemo", "-FaunaTab", "focus")
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        XCTAssertTrue(button(app, containing: "Mammals").exists)
        XCTAssertTrue(button(app, containing: "Africa").exists)
        XCTAssertTrue(app.staticTexts["\(LibraryFacts.total) animals match"].exists)
    }

    func testFocusChipUpdatesTheCount() {
        let app = launch("-FaunaDemo", "-FaunaTab", "focus")
        let birds = button(app, containing: "Birds")
        XCTAssertTrue(birds.waitForExistence(timeout: 10))
        birds.tap()
        XCTAssertTrue(app.staticTexts["\(LibraryFacts.count(group: "bird")) animals match"].waitForExistence(timeout: 5))
        birds.tap()
        XCTAssertTrue(app.staticTexts["\(LibraryFacts.total) animals match"].waitForExistence(timeout: 5))
    }

    func testUnitsSetting() {
        let app = launch("-FaunaDemo", "-FaunaTab", "focus")
        let imperial = app.buttons["Imperial"]
        XCTAssertTrue(scroll(app, to: imperial))
        imperial.tap()
        XCTAssertTrue(app.staticTexts["Feet, pounds, miles."].waitForExistence(timeout: 5))
        app.buttons["Metric"].tap()
        XCTAssertTrue(app.staticTexts["Metres, kilograms, kilometres."].waitForExistence(timeout: 5))
    }

    func testWeightLengthAndDistanceSwitchSeparately() {
        let app = launch("-FaunaDemo", "-FaunaTab", "focus")
        let metric = app.buttons["Metric"]
        XCTAssertTrue(scroll(app, to: metric))
        metric.tap()
        app.buttons["oz, lb"].tap()
        XCTAssertTrue(app.staticTexts["Metres, pounds, kilometres."].waitForExistence(timeout: 5))
        app.buttons["mi, mph"].tap()
        XCTAssertTrue(app.staticTexts["Metres, pounds, miles."].waitForExistence(timeout: 5))
        // One switch at a time, each confirmed before the next: two taps in a row on a slow
        // simulator could land while the first segment was still settling.
        app.buttons["in, ft"].tap()
        XCTAssertTrue(app.staticTexts["Feet, pounds, miles."].waitForExistence(timeout: 10))
        app.buttons["g, kg"].tap()
        XCTAssertTrue(app.staticTexts["Feet, kilograms, miles."].waitForExistence(timeout: 10))
        metric.tap()
        XCTAssertTrue(app.staticTexts["Metres, kilograms, kilometres."].waitForExistence(timeout: 5),
                      "Metric resets every kind")
    }

    func testSourcesAndLicenses() {
        let app = launch("-FaunaDemo", "-FaunaTab", "focus")
        let link = button(app, containing: "Sources & Licenses")
        XCTAssertTrue(scroll(app, to: link))
        link.tap()
        XCTAssertTrue(element(app, containing: "Creative Commons BY-SA 4.0").waitForExistence(timeout: 10))
        let credit = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Photo: ' AND NOT (label CONTAINS 'Wikimedia Commons')")).firstMatch
        XCTAssertTrue(credit.waitForExistence(timeout: 15), "photo credits should name authors")
    }

    func testResetJournal() {
        let app = launch("-FaunaDemo", "-FaunaTab", "focus")
        let reset = app.buttons["Reset journal"]
        XCTAssertTrue(scroll(app, to: reset))
        let listFrame = reset.frame
        reset.tap()
        // The confirmation adds a second "Reset journal" button; tap that one, not the list row.
        let deadline = Date().addingTimeInterval(5)
        var confirm: XCUIElement?
        while confirm == nil && Date() < deadline {
            confirm = app.buttons.matching(identifier: "Reset journal").allElementsBoundByIndex
                .first { $0.frame != listFrame && $0.isHittable }
            if confirm == nil { RunLoop.current.run(until: Date().addingTimeInterval(0.25)) }
        }
        XCTAssertNotNil(confirm, "no confirmation before erasing progress")
        confirm?.tap()
        tapWhenReady(app.buttons["Done"])
        tab(app, "Journal")
        XCTAssertTrue(journalCount(app, 1).waitForExistence(timeout: 5), "only today's animal remains")
    }

    // MARK: Stress

    func testRapidTabSwitching() {
        let app = launch("-FaunaDemo")
        for i in 0..<30 { tab(app, ["Today", "Journal", "Bookmarks"][i % 3]) }
        tab(app, "Today")
        XCTAssertTrue(unlockPill(app).waitForExistence(timeout: 10))
        XCTAssertEqual(app.state, .runningForeground)
    }

    func testRepeatedLaunches() {
        for _ in 0..<5 {
            let app = launch("-FaunaDemo")
            XCTAssertTrue(unlockPill(app).waitForExistence(timeout: 15))
            app.terminate()
        }
    }

    func testRapidQuizOpenAndClose() {
        let app = launch("-FaunaDemo")
        for _ in 0..<8 {
            openQuiz(app)
            app.buttons["Close"].tap()
        }
        XCTAssertTrue(app.staticTexts["Red Panda"].waitForExistence(timeout: 5))
    }
}
