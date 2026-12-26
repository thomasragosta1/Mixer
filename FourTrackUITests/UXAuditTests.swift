import XCTest

/// UX walkthrough: does what a new user would do, photographs every screen,
/// runs Apple's accessibility audit on each and lists controls smaller than
/// 44 pt. It reports, it never fails on a finding. Runs only in the UX Audit
/// workflow (UX_AUDIT=1), never in the normal test run.
final class UXAuditTests: XCTestCase {
    private var app: XCUIApplication!
    private var scene = ""
    private var taps = 0

    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["UX_AUDIT"] == "1", "UX Audit workflow only")
        continueAfterFailure = true
        executionTimeAllowance = 1_500
        app = XCUIApplication()
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: Helpers

    private func say(_ text: String) { print("UXLOG|\(scene)|\(text)") }

    /// The whole screen, so system prompts show up too.
    private func shot(_ name: String, audit: Bool = false) {
        usleep(900_000)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "\(scene)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        say("SHOT \(name) taps=\(taps)")
        if audit { self.audit(name) }
    }

    private func audit(_ name: String) {
        do {
            try app.performAccessibilityAudit(for: .all) { issue in
                // A snapshot, because asking an element that has gone (a tip
                // that timed out) for its frame fails the test.
                let e = try? issue.element?.snapshot()
                let f = e?.frame ?? .zero
                print("UXA11Y|\(self.scene)-\(name)|\(issue.auditType.rawValue)|\(issue.compactDescription)|\(e?.label ?? "?")|\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))")
                return true
            }
        } catch {
            say("AUDIT ERROR \(name): \(error)")
        }
        if let root = try? app.snapshot() { listSmall(root, name) }
    }

    private func listSmall(_ node: XCUIElementSnapshot, _ name: String) {
        let kinds: [XCUIElement.ElementType] = [.button, .slider, .switch, .segmentedControl, .popUpButton, .menuButton]
        let f = node.frame
        if kinds.contains(node.elementType), f.width > 0, f.height > 0, f.width < 44 || f.height < 44 {
            print("UXSMALL|\(scene)-\(name)|\(node.label)|\(Int(f.width))x\(Int(f.height))")
        }
        node.children.forEach { listSmall($0, name) }
    }

    private func find(_ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @discardableResult
    private func tap(_ label: String, timeout: TimeInterval = 5) -> Bool {
        let button = app.buttons[label].firstMatch
        let element = button.waitForExistence(timeout: timeout) ? button : find(label)
        guard element.exists else {
            say("MISSING \(label)")
            XCTAssertNotEqual(app.state, .notRunning, "the app crashed before \(label) was tapped")
            return false
        }
        guard element.isHittable else { say("NOT HITTABLE \(label) \(element.frame)"); return false }
        guard element.isEnabled else { say("DISABLED \(label)"); return false }
        element.tap()
        taps += 1
        return true
    }

    @discardableResult
    private func hold(_ label: String, _ seconds: TimeInterval = 1.2) -> Bool {
        let button = app.buttons[label].firstMatch
        let element = button.waitForExistence(timeout: 4) ? button : find(label)
        guard element.exists, element.isHittable else { say("CAN'T HOLD \(label)"); return false }
        element.press(forDuration: seconds)
        taps += 1
        return true
    }

    /// The switch in the ⋯ menu. Its label also has the line underneath.
    private func tapSimpleMode() {
        let item = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Simple Mode'")).firstMatch
        guard item.waitForExistence(timeout: 5) else { say("MISSING Simple Mode"); return }
        item.tap()
        taps += 1
    }

    private func closeMenu() {
        // A tap beside the menu, at the very bottom: with large text it fills
        // most of the screen. If it's still up, one more.
        for _ in 0..<2 {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.93)).tap()
            sleep(1)
            if app.buttons["More"].firstMatch.isHittable { return }
        }
        say("MENU STILL OPEN")
    }

    private func back() {
        let b = app.navigationBars.buttons.element(boundBy: 0)
        if b.exists, b.isHittable { b.tap() } else { say("NO BACK BUTTON") }
        sleep(2)
    }

    /// Any app alert that's up: photograph it, log its text, press a button.
    @discardableResult
    private func alert(_ name: String, press label: String? = nil) -> Bool {
        let a = app.alerts.firstMatch
        guard a.waitForExistence(timeout: 2) else { say("NO ALERT \(name)"); return false }
        say("ALERT \(name): \(a.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: " / "))")
        shot(name)
        if let label, a.buttons[label].exists { a.buttons[label].tap() } else { a.buttons.element(boundBy: a.buttons.count - 1).tap() }
        return true
    }

    private func allowMicrophone(_ name: String) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let prompt = springboard.alerts.firstMatch
        guard prompt.waitForExistence(timeout: 5) else { say("no microphone prompt"); return }
        shot(name)
        for label in ["Allow", "OK"] where prompt.buttons[label].exists { prompt.buttons[label].tap(); taps += 1; return }
    }

    /// Echo cancellation is off here except where a test asks for the app's
    /// defaults: the simulator's microphone didn't always start with it on.
    private func launch(_ arguments: [String], defaults: Bool = false) {
        app.launchArguments = arguments + (defaults ? [] : ["-speakerEchoCancellation", "<false/>"])
        app.launch()
        _ = app.buttons["New recording"].firstMatch.waitForExistence(timeout: 20)
    }

    // MARK: 12. Turning the phone on an empty list

    func test12TurnedWhileEmpty() {
        scene = "12turn"
        // The phone's own text size, then every other one that lays out
        // differently.
        guard turn("own", []) else { return }
        for size in ["L", "XL", "XXXL", "AccessibilityM", "AccessibilityXL", "AccessibilityXXXL"] {
            guard turn(size, ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory" + size]) else { return }
        }
        guard turn("list", ["-demoContent", "YES"]) else { return }

        // The list also turns behind what's open on top of it.
        launch([])
        for (open, close) in [("New Project", "Cancel"), ("Settings", "Done")] {
            tap(open)
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(3)
            XCUIDevice.shared.orientation = .portrait
            sleep(3)
            XCTAssertTrue(tap(close), "the app stopped answering when turned with \(open) open")
        }
    }

    /// Opens the app, turns the phone sideways and back twice, and checks that
    /// it still answers each time.
    private func turn(_ name: String, _ arguments: [String]) -> Bool {
        launch(arguments)
        shot("\(name)-0")
        for (i, way) in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait].enumerated() {
            XCUIDevice.shared.orientation = way
            sleep(3)
            let button = app.buttons["New Project"].firstMatch
            let answers = button.waitForExistence(timeout: 10)
            say("TURN \(name) \(i + 1) answers=\(answers)")
            guard answers else { XCTFail("the app stopped answering after turn \(i + 1), text \(name)"); return false }
            XCTAssertTrue(button.isHittable, "New Project can't be tapped after turn \(i + 1), text \(name)")
            if i < 2 { shot("\(name)-\(i + 1)") }
        }
        return true
    }

    // MARK: 1. First run: record, layer a second part, export

    func test1FirstRun() {
        scene = "1first"
        launch([])
        shot("01-empty", audit: true)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        shot("01b-empty-landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        tap("New Project")
        shot("02-new-project", audit: true)
        tap("Cancel")
        taps = 0
        tap("New recording")
        allowMicrophone("03-mic-prompt")
        sleep(4)
        alert("04-problem")
        shot("05-recording", audit: true)
        tap("Stop recording")
        sleep(1)
        shot("06-after-take", audit: true)
        sleep(4)
        shot("07-after-take-later")
        tap("Add Track 2")
        shot("08-second-track")
        tap("Record")
        sleep(3)
        alert("09-problem")
        shot("10-overdub")
        tap("Stop recording")
        sleep(2)
        shot("11-two-tracks")
        tap("Play")
        sleep(2)
        shot("12-playing")
        tap("Pause", timeout: 2)
        tap("More")
        shot("13-more-menu")
        if tap("Share / Export") {
            shot("14-export", audit: true)
            tap("Export Mix")
            let sheet = app.otherElements["ActivityListView"].firstMatch
            var shared = sheet.waitForExistence(timeout: 40)
            if !shared {
                // Did the tap miss (the audit above changes the text size for a
                // moment), or is the app stuck? A second tap tells.
                say("NO SHARE SHEET, exporting=\(app.progressIndicators.firstMatch.exists)")
                shot("14b-no-share-sheet")
                tap("Export Mix")
                shared = sheet.waitForExistence(timeout: 40)
            }
            say("SHARE SHEET \(shared)")
            XCTAssertTrue(shared, "Export Mix never opened the share sheet")
            sleep(2)
            shot("15-share-sheet")
            say("FIRST SONG TO SHARE SHEET taps=\(taps)")
            // Did it fail without saying so? The project screen's alert only
            // shows once the export sheet is gone.
            if app.buttons["Export Mix"].firstMatch.exists {
                tap("Done", timeout: 2)
                if !alert("15b-export-problem") { shot("15b-export-nothing") }
            }
        }
        app.terminate()

        launch([])
        shot("16-list-after", audit: true)
        let row = app.cells.firstMatch
        if row.waitForExistence(timeout: 3) {
            row.swipeLeft(velocity: .slow)
            say("SWIPE SHOWS DELETE \(app.buttons["Delete"].firstMatch.waitForExistence(timeout: 3))")
            shot("17-swipe-row")
        }
    }

    // MARK: 2. Microphone refused

    func test2MicrophoneRefused() {
        scene = "2refused"
        launch(["-hintsDisabled", "YES"])
        tap("New recording")
        sleep(2)
        if !alert("01-refused", press: "Not Now") { shot("01-no-alert") }
        shot("02-after")
        back()
        shot("03-list")
    }

    // MARK: 3. A full project, screen by screen

    func test3FullProject() {
        scene = "3full"
        launch(["-demoContent", "YES", "-hintsDisabled", "YES"])
        shot("01-list", audit: true)
        tap("Deleted Projects")
        shot("02-bin", audit: true)
        back()
        hold("Kitchen Jam")
        alert("03-rename-project", press: "Cancel")

        app.staticTexts["Late Night Demo"].firstMatch.tap()
        sleep(2)
        shot("04-tracks", audit: true)
        tap("More")
        shot("05-more-menu")
        closeMenu()
        tap("Bass, armed")
        // On the smallest iPhone the keyboard used to close it again.
        XCTAssertTrue(alert("06-rename-track", press: "Cancel"), "tapping a track's name should open the rename box")
        tap("Skip forward 15 seconds")
        tap("Solo Vocal")
        tap("Mute Acoustic")
        shot("07-mute-solo")
        tap("Solo Vocal")
        tap("Mute Acoustic")
        tap("Clean Up Vocal")
        shot("08-cleaning")
        tap("Metronome")
        shot("09-metronome-click", audit: true)
        tap("Metronome")
        shot("10-metronome-silent")
        hold("Time signature")
        shot("11-time-signature")
        closeMenu()
        if app.buttons["Metronome"].firstMatch.exists { tap("Metronome") }
        tap("Play")
        sleep(2)
        shot("12-playing")
        tap("Pause", timeout: 2)
        tap("Mixing")
        shot("13-mixing", audit: true)
        app.swipeUp()
        shot("14-mixing-scrolled", audit: true)
        tap("Previous track")
        shot("15-mixing-other-track")
        tap("Record")
        sleep(1)

        // Recording over the middle of a take: is anything said first?
        tap("Record")
        sleep(3)
        alert("16-problem")
        shot("17-recording-over-take")
        tap("Stop recording")
        sleep(2)
        shot("18-after-overwrite")

        if !tap("Add Track 4", timeout: 3) {
            app.scrollViews.firstMatch.swipeUp()
            sleep(1)
            tap("Add Track 4")
        }
        shot("19-add-track-menu")
        tap("Drum Track")
        sleep(1)
        shot("20-drums", audit: true)
        for pad in ["Kick", "Snare", "Closed Hat"] { tap(pad) }
        hold("Snare")
        shot("21-pad-settings", audit: true)
        tap("Done", timeout: 2)
        tap("808", timeout: 2)
        shot("22-drums-808")
        tap("Hide drum pads")
        shot("23-pads-hidden", audit: true)
        tap("Show drum pads")
        sleep(1)

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(4)
        shot("24-landscape-drums", audit: true)
        tap("Hide drum pads", timeout: 2)
        shot("25-landscape-tracks", audit: true)
        tap("Mixing")
        shot("26-landscape-mixing", audit: true)
        tap("Record")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)

        tap("More")
        tapSimpleMode()
        alert("27-switch-to-simple", press: "Cancel")
        tap("More")
        tap("Settings")
        sleep(1)
        shot("28-settings", audit: true)
        app.swipeUp()
        shot("29-settings-scrolled", audit: true)
        tap("Done", timeout: 2)
    }

    // MARK: 4. Simple project, landscape, tips

    func test4SimpleProject() {
        scene = "4simple"
        launch(["-demoContent", "YES"])
        sleep(2)
        shot("01-list-with-tip")
        app.staticTexts["Kitchen Jam"].firstMatch.tap()
        sleep(2)
        shot("02-simple", audit: true)
        tap("Add Track 3")
        sleep(1)
        if !tap("Add Track 4", timeout: 2) {
            app.scrollViews.firstMatch.swipeUp()
            tap("Add Track 4")
        }
        sleep(1)
        say("TRACK 4 IN SIGHT \(app.buttons["Clean Up Track 4"].firstMatch.isHittable)")
        shot("03-four-tracks", audit: true)
        app.scrollViews.firstMatch.swipeUp()
        shot("04-four-tracks-scrolled")
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(4)
        shot("05-landscape", audit: true)
        XCUIDevice.shared.orientation = .portrait
        sleep(20)
        shot("06-track-tip")
        back()
        app.staticTexts["Voice Note – Bridge Idea"].firstMatch.tap()
        sleep(2)
        shot("07-one-track")
        tap("More")
        tap("Deleted Tracks")
        shot("08-track-bin", audit: true)
    }

    // MARK: 5. Developer Mode

    func test5DeveloperMode() {
        scene = "5dev"
        launch(["-demoContent", "YES", "-hintsDisabled", "YES", "-developerMode", "YES", "-warmthEnabled", "YES"])
        app.staticTexts["Late Night Demo"].firstMatch.tap()
        sleep(2)
        shot("01-tracks")
        tap("Mixing")
        shot("02-mixing", audit: true)
        app.swipeUp()
        app.swipeUp()
        shot("03-mixing-bottom", audit: true)
        app.swipeUp()
        let advanced = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'advanced' OR label CONTAINS[c] 'detail'")).firstMatch
        if advanced.waitForExistence(timeout: 3), advanced.isHittable {
            advanced.tap()
            sleep(1)
            shot("04-advanced", audit: true)
            app.swipeUp()
            shot("05-advanced-scrolled")
            tap("Done", timeout: 2)
        } else { say("MISSING advanced controls button") }
        tap("Next track")
        shot("06-next-page")
        tap("Record")
        tap("More")
        tap("Share / Export")
        shot("07-export")
        tap("Export Track…")
        shot("08-export-track", audit: true)
        tap("Back", timeout: 2)
        tap("Done", timeout: 2)
        tap("More")
        tap("Settings")
        sleep(1)
        app.swipeUp()
        shot("09-settings", audit: true)
        app.swipeUp()
        shot("10-settings-bottom")
    }

    // MARK: 6. Leaving in the middle of a take

    /// The take must be there when the project is opened again.
    func test6LeaveWhileRecording() {
        scene = "6leave"
        launch([])
        tap("New recording")
        allowMicrophone("00-mic-prompt")
        sleep(5)
        shot("01-recording")
        say("RECORDING \(app.buttons["Stop recording"].firstMatch.exists)")
        back()
        sleep(4)
        shot("02-list")
        let row = app.cells.firstMatch
        guard row.waitForExistence(timeout: 5) else { say("NO ROW"); return }
        say("ROW \(row.staticTexts.allElementsBoundByIndex.map(\.label)) \(row.label)")
        row.tap()
        sleep(3)
        shot("03-reopened")
        say("REOPENED empty=\(app.staticTexts["Ready to record"].firstMatch.exists) canPlay=\(app.buttons["Play"].firstMatch.isEnabled)")
        back()
        sleep(1)
        app.cells.firstMatch.tap()
        sleep(3)
        shot("04-reopened-again")
        say("REOPENED AGAIN empty=\(app.staticTexts["Ready to record"].firstMatch.exists) canPlay=\(app.buttons["Play"].firstMatch.isEnabled)")
    }

    // MARK: 7. A second part through the speaker, app defaults

    func test7SpeakerOverdub() {
        scene = "7overdub"
        launch(["-hintsDisabled", "YES"], defaults: true)
        tap("New recording")
        allowMicrophone("00-mic-prompt")
        sleep(4)
        tap("Stop recording")
        sleep(2)
        tap("Add Track 2")
        tap("Record")
        sleep(4)
        if !alert("01-problem") { shot("01-overdub") }
        say("OVERDUBBING \(app.buttons["Stop recording"].firstMatch.exists)")
        if app.buttons["Stop recording"].firstMatch.exists { tap("Stop recording") }
        sleep(2)
        tap("Record")
        sleep(3)
        if !alert("02-problem-again") { shot("02-second-try") }
    }

    // MARK: 8. Drums

    func test8Drums() {
        scene = "8drums"
        launch(["-demoContent", "YES", "-hintsDisabled", "YES"])
        app.staticTexts["Late Night Demo"].firstMatch.tap()
        sleep(2)
        if !tap("Add Track 4", timeout: 3) {
            app.scrollViews.firstMatch.swipeUp()
            sleep(1)
            tap("Add Track 4")
        }
        shot("01-add-track-menu")
        tap("Drum Track")
        sleep(1)
        shot("02-pads", audit: true)
        app.descendants(matching: .any)["Drums"].firstMatch.tap()
        XCTAssertTrue(alert("02b-rename-drums", press: "Cancel"), "tapping the drum track's name should open the rename box")
        sleep(1)
        for pad in ["Kick", "Snare", "Closed Hat"] { tap(pad) }
        hold("Snare")
        shot("03-pad-settings", audit: true)
        tap("Done", timeout: 2)
        tap("808", timeout: 2)
        shot("04-808")
        tap("Record")
        sleep(3)
        for pad in ["Kick", "Snare", "Kick", "Snare"] { tap(pad) }
        shot("05-recording-drums")
        tap("Stop recording")
        sleep(3)
        shot("06-after-drum-take")
        tap("Hide drum pads", timeout: 2)
        shot("07-pads-hidden", audit: true)
        tap("Show drum pads", timeout: 2)
        sleep(1)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(4)
        shot("08-landscape", audit: true)
        hold("Snare")
        shot("08b-landscape-pad-sheet", audit: true)
        XCTAssertTrue(tap("Cancel"), "a pad's sheet needs a way out that saves nothing when the phone is sideways")
        sleep(1)
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        tap("Mixing")
        shot("09-mixing")
        tap("Record")
        tap("More")
        tapSimpleMode()
        alert("10-simple-with-drums")
    }

    // MARK: 9. Undoing the switch to Full from the Mixing page

    func test9UndoFullMode() {
        scene = "9undo"
        launch(["-demoContent", "YES", "-hintsDisabled", "YES"])
        app.staticTexts["Kitchen Jam"].firstMatch.tap()
        sleep(2)
        tap("More")
        tapSimpleMode()
        sleep(1)
        tap("Mixing")
        sleep(1)
        shot("01-mixing")
        let undo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Undo'")).firstMatch
        if undo.waitForExistence(timeout: 3), undo.isEnabled { undo.tap() } else { say("NO UNDO") }
        sleep(2)
        shot("02-after-undo")
        for name in ["Record", "Play", "Mixing", "Add Track 3"] { say("\(name) exists=\(app.buttons[name].firstMatch.exists)") }
    }

    // MARK: 11. What a person sees once: record over, and the metronome's sheet

    func test11RecordOver() {
        scene = "11over"
        launch(["-demoContent", "YES"])
        app.staticTexts["Late Night Demo"].firstMatch.tap()
        sleep(2)
        tap("Return to start", timeout: 2)
        shot("01-before", audit: true)
        app.buttons["recordButton"].firstMatch.tap()
        if !alert("02-record-over", press: "New Track") { shot("02-no-question") }
        sleep(4)
        // Under the controls, only the card's top would be left.
        let card = app.buttons["Clean Up Track 4"].firstMatch.frame, stop = app.buttons["Stop recording"].firstMatch.frame
        say("NEW TRACK IN SIGHT \(card.maxY > 0 && card.maxY < stop.minY - 150) card \(card) stop \(stop)")
        shot("03-recording-on-new-track")
        tap("Stop recording", timeout: 3)
        sleep(3)
        shot("04-after")
        tap("Metronome")
        let tempo = app.buttons.matching(NSPredicate(format: "label == 'Tempo'")).firstMatch
        if tempo.waitForExistence(timeout: 3), tempo.isHittable {
            tempo.tap()
            sleep(1)
            shot("05-metronome-sheet", audit: true)
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(3)
            shot("06-metronome-sheet-turned")
            XCUIDevice.shared.orientation = .portrait
            sleep(3)
            tap("Done", timeout: 3)
        } else { say("MISSING tempo button") }
        tap("More")
        shot("07-menu-with-track")
        let delete = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Delete ' AND label != 'Delete Project'")).firstMatch
        if delete.waitForExistence(timeout: 3) {
            delete.tap()
            alert("08-delete-track", press: "Delete")
            sleep(1)
            shot("09-track-deleted")
            tap("More")
            tap("Deleted Tracks")
            sleep(1)
            shot("10-deleted-tracks", audit: true)
        } else { say("MISSING delete in the menu") }
    }

    // MARK: 10. Settings

    func test10Settings() {
        scene = "10settings"
        launch(["-demoContent", "YES", "-hintsDisabled", "YES"])
        tap("Settings")
        sleep(1)
        shot("01-top", audit: true)
        for page in 2...4 {
            app.swipeUp()
            shot("0\(page)-page")
        }
    }
}
