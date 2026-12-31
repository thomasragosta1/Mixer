import XCTest

/// Taps through the app like a person: new project, "+", Drum Track, pads.
final class DrumFlowUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    func testCreateDrumTrackAndPlayPads() {
        let app = XCUIApplication()
        // Press-and-hold tips would sit over the controls being tapped.
        app.launchArguments += ["-hintsDisabled", "YES"]
        app.launch()

        app.buttons["New Project"].firstMatch.tap()
        let create = app.buttons["Create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()

        // New projects default to Simple mode; ⋯ → Simple Mode toggles it.
        XCTAssertTrue(app.buttons["Add Track 2"].firstMatch.waitForExistence(timeout: 15), "the new project didn't open")
        XCTAssertTrue(app.descendants(matching: .any)["Track 1 Volume"].firstMatch.waitForExistence(timeout: 10), "Simple mode is the default and shows a volume bar on each track")
        XCTAssertFalse(app.buttons["Metronome"].exists, "Simple mode hides the metronome")
        app.buttons["More"].firstMatch.tap()
        // (Its label also has the line underneath, "Turn off for drums…".)
        let simpleMode = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Simple Mode'")).firstMatch
        XCTAssertTrue(simpleMode.waitForExistence(timeout: 3))
        simpleMode.tap()
        XCTAssertTrue(app.buttons["Metronome"].firstMatch.waitForExistence(timeout: 3), "switched to Full")

        let add = app.buttons["Add Track 2"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        let drum = app.buttons["Drum Track"].firstMatch
        XCTAssertTrue(drum.waitForExistence(timeout: 5))
        drum.tap()

        let kick = app.buttons["Kick"].firstMatch
        XCTAssertTrue(kick.waitForExistence(timeout: 5), "drum pads didn't appear")
        for name in ["Kick", "Snare", "Closed Hat", "Crash"] {
            app.buttons[name].firstMatch.tap()
        }
        // New drum tracks start on Studio · Tight; switch to Roomy and back.
        XCTAssertTrue(app.buttons["Tight"].firstMatch.waitForExistence(timeout: 3), "Studio sound switch missing")
        for sound in ["Roomy", "Tight"] {
            app.buttons[sound].firstMatch.tap()
            sleep(1)
            app.buttons["Kick"].firstMatch.tap()
            app.buttons["Snare"].firstMatch.tap()
        }
        for kit in ["808", "Hand Percussion", "Studio"] {
            app.buttons[kit].firstMatch.tap()
            sleep(1)
            app.buttons[kit == "Hand Percussion" ? "Cajón" : "Kick"].firstMatch.tap()
        }
        XCTAssertTrue(app.buttons["Tight"].firstMatch.exists, "Studio should come back on Tight")
        // Put the pads away (tap the grabber): every track shows full size, then bring them back.
        let hide = app.descendants(matching: .any)["Hide drum pads"].firstMatch
        XCTAssertTrue(hide.waitForExistence(timeout: 3))
        hide.tap()
        let show = app.descendants(matching: .any)["Show drum pads"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 3), "pull tab to bring the pads back is missing")
        XCTAssertFalse(app.buttons["Kick"].exists, "pads should be hidden")
        show.tap()
        XCTAssertTrue(app.buttons["Kick"].firstMatch.waitForExistence(timeout: 3), "pads didn't come back")
        // Metronome: Click → Silent → Off, a time signature tap, tempo arrows.
        let metronome = app.buttons["Metronome"].firstMatch
        XCTAssertTrue(metronome.waitForExistence(timeout: 3))
        metronome.tap(); metronome.tap(); metronome.tap()
        app.buttons["Time signature"].firstMatch.tap()
        app.descendants(matching: .any)["Faster"].firstMatch.tap()
        app.descendants(matching: .any)["Slower"].firstMatch.press(forDuration: 1.2)
        // Turning the metronome on starts it keeping time at once; there's no
        // separate play button any more.
        XCTAssertFalse(app.buttons["Play click"].exists)
        metronome.tap()                      // Click: ticking now
        sleep(1)
        XCTAssertEqual(metronome.value as? String, "Click on")
        metronome.tap(); metronome.tap()     // Silent, then Off
        // The tempo number opens its settings: an exact tempo, tap tempo, count-in.
        app.descendants(matching: .any)["Tempo"].firstMatch.tap()
        let click = app.navigationBars["Metronome"].firstMatch
        XCTAssertTrue(click.waitForExistence(timeout: 3), "tapping the tempo should open the metronome sheet")
        XCTAssertTrue(app.buttons["Tap tempo"].firstMatch.exists)
        click.buttons["Done"].tap()
        sleep(1)

        // Press and hold a pad: its settings bubble, an edit, then revert (asks first).
        app.buttons["Snare"].firstMatch.press(forDuration: 1.2)
        let revert = app.buttons["Revert to Default"].firstMatch
        let tune = app.descendants(matching: .any)["Snare tune"].firstMatch
        XCTAssertTrue(tune.waitForExistence(timeout: 5), "pad settings didn't open")
        XCTAssertFalse(revert.exists, "there's nothing to revert yet")
        let place = tune.frame
        tune.swipeRight()
        let isChanged = revert.waitForExistence(timeout: 3)
        XCTAssertTrue(isChanged, "a changed sound can be reverted. Tune says \(tune.value ?? "nothing"), at \(place) before the swipe and \(tune.frame) after it")
        revert.tap()
        XCTAssertTrue(app.buttons["Are you sure?"].firstMatch.waitForExistence(timeout: 3))
        app.buttons["Are you sure?"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 3), "back to the saved sound")
        XCTAssertFalse(app.buttons["Are you sure?"].exists)
        XCTAssertFalse(revert.exists, "nothing left to revert")
        app.buttons["Done"].firstMatch.tap()
        sleep(1)

        // M, S and Q on the drum track, then undo / redo.
        app.buttons["Mute Drums"].firstMatch.tap()
        app.buttons["Solo Drums"].firstMatch.tap()
        app.buttons["Quantize"].firstMatch.tap()
        let undo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Undo'")).firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 3))
        for _ in 0..<3 { undo.tap(); usleep(300_000) }
        let redo = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Redo'")).firstMatch
        redo.tap()

        // Back to the audio lane and to drums again.
        app.descendants(matching: .any)["Track 1"].firstMatch.tap()
        sleep(1)
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// The drum track's name renames it. Sideways, with four tracks, play and
    /// record stay on screen beside the pads, and Mixing opens with the volume
    /// in view. (That row used to be below the fold, and Mixing had no slider
    /// on screen at all.)
    func testRenamingAndLandscapeWithDrums() {
        let app = XCUIApplication()
        app.launchArguments += ["-hintsDisabled", "YES", "-demoContent", "YES"]
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait }

        let song = app.staticTexts["Late Night Demo"].firstMatch
        XCTAssertTrue(song.waitForExistence(timeout: 15))
        song.tap()
        let add = app.buttons["Add Track 4"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        if !add.isHittable { app.scrollViews.firstMatch.swipeUp() }
        add.tap()
        let drum = app.buttons["Drum Track"].firstMatch
        XCTAssertTrue(drum.waitForExistence(timeout: 5))
        drum.tap()
        XCTAssertTrue(app.buttons["Kick"].firstMatch.waitForExistence(timeout: 5))

        app.descendants(matching: .any)["Drums"].firstMatch.tap()
        let rename = app.alerts["Rename Track"].firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 5), "tapping the drum track's name should rename it")
        let field = rename.textFields.firstMatch
        // The box opens with the whole name selected, so typing replaces it.
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("Beat")
        rename.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Mute Beat"].firstMatch.waitForExistence(timeout: 5), "the new name should replace the old one")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        for name in ["Return to start", "Play", "Skip back 15 seconds", "Kick", "Mute Beat", "Drum kit", "Quantize"] {
            XCTAssertTrue(app.buttons[name].firstMatch.isHittable, "\(name) is off screen in landscape")
        }
        // By its identifier: its label is "Record", like the Record tab's.
        let record = app.buttons["recordButton"].firstMatch
        XCTAssertTrue(record.isHittable, "Record is off screen in landscape")

        // With the pads away, the tab that brings them back takes room.
        app.descendants(matching: .any)["Hide drum pads"].firstMatch.tap()
        let show = app.descendants(matching: .any)["Show drum pads"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        sleep(1)
        // Clear of the home indicator too, or this only fails on the smallest
        // iPhones. An iPhone SE, the only one this short and wide, has none.
        let window = app.windows.firstMatch.frame
        let homeIndicator: CGFloat = window.width > window.height * 1.9 ? 20 : 0
        XCTAssertLessThanOrEqual(record.frame.maxY, window.maxY - homeIndicator, "Record is cut off in landscape")

        // Swiping the pads away over M doesn't mute as well.
        show.tap()
        let mute = app.buttons["Mute Beat"].firstMatch
        XCTAssertTrue(mute.waitForExistence(timeout: 5))
        sleep(1)
        let above = mute.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05))
        above.press(forDuration: 0.05, thenDragTo: above.withOffset(CGVector(dx: 0, dy: 30)))
        XCTAssertTrue(show.waitForExistence(timeout: 5), "swiping down on the header should put the pads away")
        sleep(1)
        show.tap()
        XCTAssertTrue(app.buttons["Kick"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(mute.isSelected, "swiping the pads away over M muted the track")
        sleep(1)

        // The metronome's sheet stays open when the phone is turned back.
        app.descendants(matching: .any)["Tempo"].firstMatch.tap()
        let click = app.navigationBars["Metronome"].firstMatch
        XCTAssertTrue(click.waitForExistence(timeout: 5), "tapping the tempo should open the metronome sheet in landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(3)
        XCTAssertTrue(click.exists, "turning the phone closed the metronome sheet")
        click.buttons["Done"].tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        app.buttons["Mixing"].firstMatch.tap()
        sleep(1)
        let volumes = app.descendants(matching: .any).matching(NSPredicate(format: "label ENDSWITH ' Volume'"))
        XCTAssertTrue(volumes.allElementsBoundByIndex.contains { $0.isHittable }, "Mixing should open with the volume in view in landscape")
    }

    /// Turning the phone rebuilds the track cards. The rename box used to go
    /// with them, and what had been typed.
    func testRenameBoxStaysWhenThePhoneTurns() {
        let app = XCUIApplication()
        app.launchArguments += ["-hintsDisabled", "YES", "-demoContent", "YES"]
        app.launch()
        defer { XCUIDevice.shared.orientation = .portrait }

        let song = app.staticTexts["Late Night Demo"].firstMatch
        XCTAssertTrue(song.waitForExistence(timeout: 15))
        song.tap()
        let name = app.buttons["Bass, armed"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 15))
        name.tap()
        let rename = app.alerts["Rename Track"].firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 5), "tapping the armed track's name should rename it")
        let field = rename.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.typeText("Low End")

        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(3)
        XCTAssertTrue(rename.exists, "turning the phone closed the rename box")
        XCTAssertEqual(field.value as? String, "Low End", "turning the phone lost what was typed")
        rename.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Low End, armed"].firstMatch.waitForExistence(timeout: 5), "the new name should be saved")
    }

    /// Every pad of every kit: a tap in the middle, near each corner, and just
    /// outside its edge (in the gap) plays that pad, and only that pad.
    func testEveryPadPlaysOnlyItself() {
        let app = XCUIApplication()
        app.launchArguments += ["-hintsDisabled", "YES", "-padHitCounts", "YES"]
        app.launch()

        app.buttons["New Project"].firstMatch.tap()
        let create = app.buttons["Create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()
        XCTAssertTrue(app.buttons["More"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["More"].firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Simple Mode'")).firstMatch.tap()
        let add = app.buttons["Add Track 2"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()
        app.buttons["Drum Track"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Kick"].firstMatch.waitForExistence(timeout: 5))

        let kits: [(String, [String])] = [
            ("Studio", ["Kick", "Snare", "Closed Hat", "Open Hat", "Low Tom", "High Tom", "Ride", "Crash"]),
            ("808", ["Kick", "Snare", "Clap", "Closed Hat", "Open Hat", "Cowbell", "Rim", "Tom"]),
            ("Hand Percussion", ["Cajón", "Slap", "Bongo Low", "Bongo High", "Conga", "Shaker", "Tambourine", "Woodblock"]),
        ]
        // Middle, two opposite corners (inside), and 3 pt into the gap on the right and below.
        let spots: [(CGVector, CGVector)] = [
            (CGVector(dx: 0.5, dy: 0.5), .zero),
            (CGVector(dx: 0.08, dy: 0.08), .zero),
            (CGVector(dx: 0.92, dy: 0.92), .zero),
            (CGVector(dx: 1, dy: 0.5), CGVector(dx: 3, dy: 0)),
            (CGVector(dx: 0.5, dy: 1), CGVector(dx: 0, dy: 3)),
        ]
        for (kit, names) in kits {
            app.buttons[kit].firstMatch.tap()
            sleep(1)
            XCTAssertTrue(app.buttons[names[0]].firstMatch.waitForExistence(timeout: 3), "\(kit) pads missing")
            func counts() -> [String: Int] {
                Dictionary(uniqueKeysWithValues: names.map { ($0, Int(app.buttons[$0].firstMatch.value as? String ?? "") ?? -1) })
            }
            for name in names {
                let pad = app.buttons[name].firstMatch
                for (offset, extra) in spots {
                    let before = counts()
                    pad.coordinate(withNormalizedOffset: offset).withOffset(extra).tap()
                    usleep(250_000)
                    let after = counts()
                    for other in names {
                        let expected = (before[other] ?? 0) + (other == name ? 1 : 0)
                        XCTAssertEqual(after[other], expected, "\(kit): tapping \(name) at \(offset)+\(extra) changed \(other)")
                    }
                }
            }
        }
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// With four tracks the list is taller than the screen: a vertical drag
    /// that starts on a waveform scrolls it, so the last track can be reached.
    func testTrackListScrollsToTheLastTrack() {
        let app = XCUIApplication()
        app.launchArguments += ["-hintsDisabled", "YES"]
        app.launch()
        app.buttons["New Project"].firstMatch.tap()
        let create = app.buttons["Create"].firstMatch
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()
        for n in 2...4 {
            let add = app.buttons["Add Track \(n)"].firstMatch
            XCTAssertTrue(add.waitForExistence(timeout: 15))
            add.tap()
        }
        let last = app.descendants(matching: .any)["Track 4 Volume"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        let list = app.scrollViews.firstMatch
        // Adding a track scrolls to it; start from the top again.
        for _ in 0..<3 { list.swipeDown() }
        sleep(1)
        func report(_ step: String) {
            print("SCROLLDIAG \(step): list=\(list.exists ? "\(list.frame)" : "none") last=\(last.frame) hittable=\(last.isHittable) window=\(app.windows.firstMatch.frame)")
        }
        report("start")
        if last.isHittable { print("Screen tall enough to show all four tracks; scrolling not needed here.") }
        let third = app.descendants(matching: .any)["Track 3 Volume"].firstMatch
        // 1. Drag up starting on the third track's waveform.
        let start = third.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: -1.5))
        let end = third.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: -5))
        start.press(forDuration: 0.05, thenDragTo: end)
        sleep(1)
        report("after waveform drag")
        let fromWaveform = last.isHittable
        // 2. Drag up starting on the name column.
        if !fromWaveform {
            let s2 = third.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: -1.5))
            let e2 = third.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: -5))
            s2.press(forDuration: 0.05, thenDragTo: e2)
            sleep(1)
            report("after name-column drag")
        }
        // 3. A plain swipe on the list.
        if !last.isHittable, list.exists {
            list.swipeUp()
            sleep(1)
            report("after list swipe")
        }
        XCTAssertTrue(fromWaveform, "a drag starting on a waveform should scroll the list")
        XCTAssertTrue(last.isHittable, "the last track's controls should scroll into view")
    }
}
