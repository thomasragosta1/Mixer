import XCTest
import AVFoundation
import SwiftUI
import UIKit
@testable import FourTrack
import FourTrackCore

/// Runs inside the real app on the simulator, so crashes in the audio graph
/// or SwiftUI show up in CI with a stack trace instead of only on a phone.
@MainActor
final class DrumTrackTests: XCTestCase {
    private var dir: URL!
    private var store: ProjectStore!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = try ProjectStore(rootURL: dir)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    /// Voice Memos-style import: a stereo 44.1 kHz AAC file becomes a 48 kHz
    /// mono track, first in a new project, then as the next track of it.
    func testImportingAudioMakesATrack() async throws {
        let source = dir.appendingPathComponent("New Recording 7.m4a")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
        do {
            let file = try AVAudioFile(forWriting: source, settings: settings)
            let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200)!
            buffer.frameLength = 88_200
            for ch in 0..<2 {
                for i in 0..<88_200 { buffer.floatChannelData![ch][i] = 0.4 * sin(Float(i) * 2 * .pi * 440 / 44_100) }
            }
            try file.write(from: buffer)
        }

        let list = ProjectsViewModel(store: store)
        list.pendingImport = source
        let imported = await list.importPending(into: nil)
        let id = try XCTUnwrap(imported, list.errorMessage ?? "import failed")
        var project = try store.load(id: id)
        XCTAssertEqual(project.name, "New Recording 7")
        XCTAssertEqual(project.tracks[0].name, "New Recording 7")
        let reader = try CAFReader(url: store.audioURL(project: id, track: 0))
        XCTAssertEqual(reader.sampleRate, 48_000)
        XCTAssertEqual(reader.channelCount, 1)
        XCTAssertEqual(reader.durationSeconds, 2, accuracy: 0.1)
        XCTAssertGreaterThan(try reader.readAll().map(abs).max() ?? 0, 0.2, "the audio came through")
        XCTAssertEqual(project.durationSeconds, 2, accuracy: 0.1)

        list.pendingImport = source
        let added = await list.importPending(into: project)
        XCTAssertNotNil(added, list.errorMessage ?? "second import failed")
        project = try store.load(id: id)
        XCTAssertEqual(project.visibleTrackCount, 2)
        XCTAssertFalse(project.tracks[project.visibleLanes[1]].isEmpty, "added as the next track")

        list.pendingImport = dir.appendingPathComponent("missing.m4a")
        let failed = await list.importPending(into: nil)
        XCTAssertNil(failed)
        XCTAssertNotNil(list.errorMessage)
        XCTAssertEqual(store.loadAll().count, 1, "a failed import leaves no empty project behind")
    }

    /// iCloud audio: Apple Lossless there and back is exact to 24 bits; a
    /// take with samples beyond full scale travels as the original file.
    func testSyncAudioRoundTrip() throws {
        func write(_ samples: [Float], _ name: String) throws -> URL {
            let url = dir.appendingPathComponent(name)
            let writer = try CAFWriter(url: url)
            try writer.write(samples)
            try writer.finish()
            return url
        }
        let step: Double = 2 * Double.pi * 220 / 48_000
        let tone: [Float] = (0..<96_000).map { (i: Int) -> Float in Float(0.6 * sin(Double(i) * step)) }
        let source = try write(tone, "tone.caf")
        let staged = try SyncAudio.stage(source, as: dir.appendingPathComponent("up"))
        XCTAssertEqual(staged.pathExtension, "m4a")
        let stagedSize = try FileManager.default.attributesOfItem(atPath: staged.path)[.size] as? Int ?? 0
        XCTAssertLessThan(stagedSize, 96_000 * 4 * 3 / 4, "smaller than the float file")
        let back = dir.appendingPathComponent("back.caf")
        try SyncAudio.restore(staged, to: back)
        let restored = try CAFReader(url: back).readAll()
        XCTAssertEqual(restored.count, tone.count)
        let largest: Float = zip(restored, tone).map { (a: Float, b: Float) -> Float in abs(a - b) }.max() ?? 1
        XCTAssertLessThan(largest, 1e-6, "lossless at 24 bits")

        let hot = try write(tone.map { $0 * 2 }, "hot.caf")
        let stagedHot = try SyncAudio.stage(hot, as: dir.appendingPathComponent("uphot"))
        XCTAssertEqual(stagedHot.pathExtension, "caf", "over full scale keeps the original")
        let backHot = dir.appendingPathComponent("backhot.caf")
        try SyncAudio.restore(stagedHot, to: backHot)
        XCTAssertEqual(try CAFReader(url: backHot).readAll(), tone.map { $0 * 2 })
    }

    /// Opening and closing a project without editing doesn't make it look
    /// newer, which would beat an edit made on another device.
    func testOpeningAndClosingDoesNotCountAsAnEdit() throws {
        let created = try store.create(name: "Untouched")
        let before = try store.load(id: created.id)
        let model = ProjectViewModel(project: before, store: store)
        model.activate()
        model.close()
        let after = try store.load(id: created.id)
        XCTAssertEqual(after.updatedAt.timeIntervalSince1970, before.updatedAt.timeIntervalSince1970, accuracy: 0.001)
    }

    func testDrumSamplesShipInTheApp() {
        for folder in ["studio", "studio-tight", "hand"] {
            for pad in 0..<DrumKit.padCount {
                for take in 1...2 {
                    let url = DrumSamples.directory?.appendingPathComponent("\(folder)/\(pad)_\(take).caf")
                    XCTAssertTrue(FileManager.default.fileExists(atPath: url?.path ?? ""), "\(folder)/\(pad)_\(take).caf missing")
                }
            }
        }
        // Real samples, not the synthesized fallback: the sampled Tight kick is a recording.
        XCTAssertNotNil(DrumSamples.load(kit: .studioTight, pad: 0, variant: 0, sampleRate: 48_000))
    }

    func testAddingDrumTrackAndPlayingPads() throws {
        let project = try store.create(mode: .full)
        let model = ProjectViewModel(project: project, store: store)
        model.activate()
        model.addTrack(kind: .drums)
        XCTAssertTrue(model.isDrumArmed)
        for kit in DrumKit.allCases {
            model.setDrumKit(model.armedTrack, kit)
            XCTAssertEqual(model.project.tracks[model.armedTrack].drumKit, kit)
            for pad in 0..<DrumKit.padCount { model.hitPad(pad) }
            spin(0.2)
            XCTAssertNil(model.errorMessage, "\(kit.rawValue)'s pads couldn't play")
        }
        model.close()
    }

    func testDrumScreenRenders() throws {
        // A project whose second lane is an empty drum track: opening it arms
        // that lane, so the drum layout is what gets drawn.
        var project = try store.create(mode: .full)
        project.visibleTrackCount = 2
        project.tracks[1].kind = .drums
        project.tracks[1].name = "Drums"
        let url = store.audioURL(project: project.id, track: 0)
        let w = try CAFWriter(url: url)
        try w.write([Float](repeating: 0.1, count: 48_000))
        try w.finish()
        project.tracks[0].audioFileName = ProjectStore.audioFileName(track: 0)
        try store.save(project)

        let view = NavigationStack {
            ProjectView(project: try! store.load(id: project.id), store: store) { _ in }
        }
        let host = UIHostingController(rootView: view)
        let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = host
        window.makeKeyAndVisible()
        spin(1.5)
        host.view.layoutIfNeeded()

        // The pads are really there: each has its own touch view, laid out on
        // the screen at a size a finger can hit.
        var pads: [Int: CGRect] = [:]
        func collectPads(in view: UIView) {
            if let pad = view as? PadTouchView { pads[pad.pad] = pad.convert(pad.bounds, to: window) }
            for subview in view.subviews { collectPads(in: subview) }
        }
        collectPads(in: window)
        XCTAssertEqual(Set(pads.keys), Set(0..<DrumKit.padCount), "every pad of the kit is on screen")
        for (pad, frame) in pads {
            XCTAssertTrue(window.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)), "pad \(pad) is off screen: \(frame)")
            XCTAssertGreaterThan(min(frame.width, frame.height), 40, "pad \(pad) has no room: \(frame)")
        }
        window.isHidden = true
    }

    /// An iPhone SE leaves about 549 pt under the Record / Mixing switch. With
    /// four tracks the drum screen needed some 640, which pushed the record
    /// button off the bottom; now the track rows give way instead.
    func testDrumScreenFitsASmallPhone() throws {
        let room = CGSize(width: 375, height: 549)
        try showDrumsWithFourTracks(in: room) { screen, _ in
            XCTAssertLessThanOrEqual(screen.sizeThatFits(in: room).height, room.height + 0.5)
        }
    }

    /// An iPhone 15 leaves about 660 pt: all four rows show without scrolling,
    /// above the song position bar.
    func testDrumScreenShowsFourTracksOnAnIPhone15() throws {
        let room = CGSize(width: 393, height: 660)
        try showDrumsWithFourTracks(in: room) { screen, window in
            XCTAssertLessThanOrEqual(screen.sizeThatFits(in: room).height, room.height + 0.5)
            var lists: [UIScrollView] = [], views: [UIView] = [window]
            while let view = views.popLast() {
                if let list = view as? UIScrollView { lists.append(list) }
                views += view.subviews
            }
            XCTAssertFalse(lists.isEmpty)
            for list in lists {
                XCTAssertLessThanOrEqual(list.contentSize.height, list.bounds.height + 0.5, "a track is cut off")
            }
        }
    }

    private func showDrumsWithFourTracks(in room: CGSize, check: (UIHostingController<DrumStudioView>, UIWindow) -> Void) throws {
        var project = try store.create(mode: .full)
        project.visibleTrackCount = Project.trackCount
        let drums = project.visibleLanes[Project.trackCount - 1]
        project.tracks[drums].kind = .drums
        try store.save(project)
        let model = ProjectViewModel(project: project, store: store)
        model.activate()
        model.arm(drums)
        XCTAssertTrue(model.showsDrumPads)

        let screen = UIHostingController(rootView: DrumStudioView(model: model) { _ in })
        screen.safeAreaRegions = []
        // In a window, because the screen measures itself before it slims down.
        let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow()
        window.frame = CGRect(origin: .zero, size: room)
        window.rootViewController = screen
        window.makeKeyAndVisible()
        spin(0.5)
        check(screen, window)
        model.close()
    }

    /// Swiping back is off while pads are on screen, from the edge and (iOS 26)
    /// from anywhere, and always comes back on, also when turning the phone puts
    /// the new pads up before the old ones have gone.
    func testSwipingBackIsOffWhilePadsAreOnScreen() throws {
        let screen = UIViewController()
        let navigation = UINavigationController(rootViewController: UIViewController())
        let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        navigation.pushViewController(screen, animated: false)
        spin(0.3)
        var gestures = [navigation.interactivePopGestureRecognizer].compactMap { $0 }
        if #available(iOS 26.0, *), let anywhere = navigation.interactiveContentPopGestureRecognizer {
            gestures.append(anywhere)
        }
        XCTAssertFalse(gestures.isEmpty)
        for gesture in gestures { gesture.isEnabled = true }

        let old = PopGestureBlocker.BlockerView()
        let new = PopGestureBlocker.BlockerView()
        screen.view.addSubview(old)
        XCTAssertTrue(gestures.allSatisfy { !$0.isEnabled }, "swiping back must be off while pads are up")
        screen.view.addSubview(new)
        old.removeFromSuperview()
        XCTAssertTrue(gestures.allSatisfy { !$0.isEnabled }, "the new pads are still up")
        new.removeFromSuperview()
        XCTAssertTrue(gestures.allSatisfy { $0.isEnabled }, "swiping back must work again without pads")
        window.isHidden = true
    }

    /// With VoiceOver a touch plays the pad at once. A pad played some other
    /// way (Voice Control, Switch Control) isn't left looking pressed.
    func testPadsArePlayableWithVoiceOver() {
        let pad = PadTouchView(touches: PadTouches())
        var played = 0
        var pressed = 0
        pad.onActivate = { played += 1 }
        pad.onDown = { _ in pressed += 1 }
        XCTAssertTrue(pad.isAccessibilityElement)
        XCTAssertTrue(pad.accessibilityTraits.contains(.allowsDirectInteraction))
        XCTAssertTrue(pad.accessibilityDirectTouchOptions.contains(.silentOnTouch))
        XCTAssertTrue(pad.accessibilityActivate())
        XCTAssertEqual(played, 1)
        XCTAssertEqual(pressed, 0, "nothing would ever lift this finger again")
    }

    /// The whole track chain (EQ -> in-house compressor -> warmth -> reverb)
    /// must render real audio, at every compressor setting.
    func testTrackChainRendersThroughCompressor() throws {
        var project = try store.create(mode: .full)
        let url = store.audioURL(project: project.id, track: 0)
        let w = try CAFWriter(url: url)
        let step: Double = 2 * Double.pi * 220 / 48_000
        try w.write((0..<48_000).map { (i: Int) -> Float in Float(0.5 * sin(step * Double(i))) })
        try w.finish()
        project.tracks[0].audioFileName = ProjectStore.audioFileName(track: 0)
        store.refreshDurations(&project)
        for slider in [0.0, 0.3, 1.0] {
            project.tracks[0].compressor = slider
            var options = ExportOptions()
            options.format = .wav
            let out = try Exporter.exportTrack(0, project: project, store: store, options: options, warmthEnabled: false) { _ in }
            let file = try AVAudioFile(forReading: out)
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buffer)
            let samples = UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
            let peak = samples.map { abs($0) }.max() ?? 0
            XCTAssertGreaterThan(peak, 0.05, "compressor \(slider) rendered silence")
            XCTAssertLessThanOrEqual(peak, 1.0)
        }
    }

    func testUndoRedoRestoresSettingsAndAudio() throws {
        var project = try store.create(mode: .full)
        let url = store.audioURL(project: project.id, track: 0)
        let w = try CAFWriter(url: url)
        try w.write([Float](repeating: 0.25, count: 4_800))
        try w.finish()
        project.tracks[0].audioFileName = ProjectStore.audioFileName(track: 0)
        store.refreshDurations(&project)
        try store.save(project)

        let model = ProjectViewModel(project: project, store: store)
        model.activate()
        XCTAssertFalse(model.canUndo)

        model.toggleMute(0)
        XCTAssertTrue(model.project.tracks[0].mute)
        model.setVolume(0, 0.5)
        model.setVolume(0, 0.4)   // merges with the previous move
        model.deleteTrack(0)      // moves the take into the project's bin
        XCTAssertNil(model.project.tracks[0].audioFileName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        model.undo()              // delete
        XCTAssertEqual(model.project.tracks[0].audioFileName, ProjectStore.audioFileName(track: 0))
        XCTAssertEqual(try CAFReader(url: url).frameCount, 4_800, "the take's audio is back")
        XCTAssertEqual(model.project.tracks[0].volume, 0.4, accuracy: 1e-9)
        model.undo()              // both volume moves at once
        XCTAssertEqual(model.project.tracks[0].volume, MacroCurves.volumeUnitySlider, accuracy: 1e-9)
        model.undo()              // mute
        XCTAssertFalse(model.project.tracks[0].mute)
        XCTAssertFalse(model.canUndo)

        model.redo()
        XCTAssertTrue(model.project.tracks[0].mute)
        model.redo()
        XCTAssertEqual(model.project.tracks[0].volume, 0.4, accuracy: 1e-9)
        model.redo()              // the delete again (it clears the slot)
        XCTAssertNil(model.project.tracks[0].audioFileName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        model.undo()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        model.close()
    }

    /// Pads must sound while the other tracks play, without recording.
    func testPadsPlayAlongWithPlayback() throws {
        var project = try store.create(mode: .full)
        let url = store.audioURL(project: project.id, track: 0)
        let w = try CAFWriter(url: url)
        var tone = [Float](repeating: 0, count: 48_000 * 4)
        let step: Double = 2 * Double.pi * 220 / 48_000
        for i in tone.indices {
            let phase: Double = step * Double(i)
            tone[i] = Float(0.3 * sin(phase))
        }
        try w.write(tone)
        try w.finish()
        project.tracks[0].audioFileName = ProjectStore.audioFileName(track: 0)
        project.visibleTrackCount = 2
        project.tracks[1].kind = .drums
        store.refreshDurations(&project)
        try store.save(project)

        let model = ProjectViewModel(project: project, store: store)
        model.activate()
        model.arm(0)
        model.play()
        XCTAssertTrue(model.isPlaying)
        model.arm(1)              // switch to the drum track while the song plays
        XCTAssertTrue(model.isPlaying, "arming the drums must not stop playback")

        var peak: Float = 0
        let lock = NSLock()
        let mixer = model.engineForTesting.pads.mixer
        mixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            guard let d = buffer.floatChannelData?[0] else { return }
            var m: Float = 0
            for i in 0..<Int(buffer.frameLength) { m = max(m, abs(d[i])) }
            lock.lock(); peak = max(peak, m); lock.unlock()
        }
        for pad in [0, 1, 0, 1] {
            model.hitPad(pad)
            spin(0.15)
        }
        spin(0.4)
        mixer.removeTap(onBus: 0)
        lock.lock(); let heard = peak; lock.unlock()
        XCTAssertGreaterThan(heard, 0.05, "pads were silent during playback")
        XCTAssertTrue(model.isPlaying)
        XCTAssertFalse(model.isRecording)
        XCTAssertTrue(model.project.tracks[1].drumHits.isEmpty, "playing along must not record")
        model.close()
    }

    /// What you play is what gets recorded, also in level: the same two hits
    /// come out of the track as loud live as when the take is played back.
    func testPadsSoundAsLoudLiveAsOnTheTrack() throws {
        for kit in DrumKit.allCases {
            var project = try store.create(mode: .full)
            let hits = [DrumHit(time: 0.1, pad: 1), DrumHit(time: 0.7, pad: 1)]
            project.tracks[0].kind = .drums
            project.tracks[0].drumKit = kit
            project.tracks[0].drumHits = hits
            project.tracks[0].drumRenderVersion = DrumRenderer.version
            project.tracks[0].audioFileName = ProjectStore.audioFileName(track: 0)
            try DrumRenderer.write(hits, kit: kit, to: store.audioURL(project: project.id, track: 0))
            store.refreshDurations(&project)
            try store.save(project)
            let model = ProjectViewModel(project: project, store: store)
            model.activate()
            model.arm(0)

            /// Everything that comes out of the track while `body` runs.
            func energy(_ body: () -> Void) -> Double {
                let out = model.engineForTesting.chains[0].trackMixer
                var sum = 0.0
                let lock = NSLock()
                out.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
                    guard let d = buffer.floatChannelData?[0] else { return }
                    var s = 0.0
                    for i in 0..<Int(buffer.frameLength) { s += Double(d[i] * d[i]) }
                    lock.lock(); sum += s; lock.unlock()
                }
                body()
                out.removeTap(onBus: 0)
                lock.lock(); defer { lock.unlock() }
                return sum
            }
            let live = energy {
                for _ in hits {
                    model.hitPad(1)
                    spin(0.6)
                }
                spin(0.8)
            }
            let played = energy {
                model.play()
                spin(2)
            }
            XCTAssertGreaterThan(played, 0, "\(kit): the take was silent")
            XCTAssertEqual(10 * log10(live / max(played, 1e-12)), 0, accuracy: 1.5, "\(kit): live pads against the recorded track, in dB")
            model.close()
        }
    }

    /// Live pads choke like the recorded track: hammering the 808 kick must not
    /// stack its tails into something louder (and distorted) than one hit.
    func testRapid808KicksDontPileUpLive() throws {
        var project = try store.create(mode: .full)
        project.tracks[0].kind = .drums
        project.tracks[0].drumKit = .eightOhEight
        try store.save(project)
        let model = ProjectViewModel(project: project, store: store)
        model.activate()
        model.arm(0)
        let mixer = model.engineForTesting.pads.mixer
        func peak(hits: Int, gap: TimeInterval) -> Float {
            var peak: Float = 0
            let lock = NSLock()
            mixer.installTap(onBus: 0, bufferSize: 512, format: nil) { buffer, _ in
                guard let d = buffer.floatChannelData?[0] else { return }
                var m: Float = 0
                for i in 0..<Int(buffer.frameLength) { m = max(m, abs(d[i])) }
                lock.lock(); peak = max(peak, m); lock.unlock()
            }
            for _ in 0..<hits {
                model.hitPad(0)
                spin(gap)
            }
            spin(0.6)
            mixer.removeTap(onBus: 0)
            lock.lock(); defer { lock.unlock() }
            return peak
        }
        let single = peak(hits: 1, gap: 0.05)
        spin(1.5)
        let rapid = peak(hits: 12, gap: 0.06)
        XCTAssertGreaterThan(single, 0.05, "the kick must sound")
        XCTAssertLessThanOrEqual(rapid, single * 1.25, "rapid kicks piled up: \(rapid) vs one hit \(single)")
        model.close()
    }

    /// Live pads are always heard, even when another track is soloed or the
    /// drum track itself is muted; only its recorded take follows mute/solo.
    func testPadsAudibleWhileAnotherTrackIsSoloed() throws {
        var project = try store.create(mode: .full)
        let w = try CAFWriter(url: store.audioURL(project: project.id, track: 0))
        try w.write([Float](repeating: 0.1, count: 48_000))
        try w.finish()
        project.tracks[0].audioFileName = ProjectStore.audioFileName(track: 0)
        project.visibleTrackCount = 2
        project.tracks[1].kind = .drums
        store.refreshDurations(&project)
        try store.save(project)
        let model = ProjectViewModel(project: project, store: store)
        model.activate()
        model.toggleSolo(0)
        model.toggleMute(1)
        model.arm(1)
        let out = model.engineForTesting.chains[1].trackMixer
        var peak: Float = 0
        let lock = NSLock()
        out.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            guard let d = buffer.floatChannelData?[0] else { return }
            var m: Float = 0
            for i in 0..<Int(buffer.frameLength) { m = max(m, abs(d[i])) }
            lock.lock(); peak = max(peak, m); lock.unlock()
        }
        for pad in [0, 1, 0, 1] {
            model.hitPad(pad)
            spin(0.15)
        }
        spin(0.4)
        out.removeTap(onBus: 0)
        lock.lock(); let heard = peak; lock.unlock()
        XCTAssertGreaterThan(heard, 0.02, "pads were silenced by solo/mute")
        model.close()
    }

    /// The metronome opens Off, and the very first time it's turned on (with
    /// the audio engine not yet started) it must actually click.
    func testFirstClickIsHeard() throws {
        var project = try store.create(mode: .full)
        project.metronome.mode = .on      // saved on: still opens Off
        try store.save(project)
        let model = ProjectViewModel(project: try store.load(id: project.id), store: store)
        model.activate()
        XCTAssertEqual(model.project.metronome.mode, .off)
        let player = model.engineForTesting.metronome.player
        var peak: Float = 0
        let lock = NSLock()
        model.cycleMetronomeMode()        // Off -> Click: starts keeping time
        XCTAssertTrue(model.isPreviewingClick)
        player.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            guard let d = buffer.floatChannelData?[0] else { return }
            var m: Float = 0
            for i in 0..<Int(buffer.frameLength) { m = max(m, abs(d[i])) }
            lock.lock(); peak = max(peak, m); lock.unlock()
        }
        spin(1.5)
        player.removeTap(onBus: 0)
        lock.lock(); let heard = peak; lock.unlock()
        XCTAssertGreaterThan(heard, 0.01, "the first click was silent")
        model.close()
    }

    /// iOS ends the app if its audio service doesn't answer in time, so opening
    /// a project must not need it: only the first play, take or pad does. The
    /// Developer Mode meters start with it.
    func testOpeningAProjectLeavesTheAudioHardwareAlone() throws {
        var project = try store.create(mode: .full)
        let w = try CAFWriter(url: store.audioURL(project: project.id, track: 0))
        try w.write([Float](repeating: 0.2, count: 48_000 * 3))
        try w.finish()
        project.tracks[0].audioFileName = ProjectStore.audioFileName(track: 0)
        store.refreshDurations(&project)
        try store.save(project)
        let suite = "hardware-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        settings.developerMode = true

        let model = ProjectViewModel(project: project, store: store, settings: settings)
        model.activate()
        model.developerModeChanged()
        _ = model.estimatedLatencyMs
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: model.engineForTesting.engine)
        spin(0.3)
        XCTAssertFalse(model.engineForTesting.outputConnected, "opening a project started the audio hardware")
        XCTAssertFalse(model.engineForTesting.engine.isRunning)

        model.play()
        XCTAssertTrue(model.isPlaying)
        XCTAssertTrue(model.engineForTesting.outputConnected)
        spin(1)
        let levels = model.engineForTesting.meters.snapshot()
        XCTAssertGreaterThan(levels[0].peak, 0.02, "the track's meter doesn't move")
        XCTAssertGreaterThan(levels[MeterStore.masterIndex].peak, 0.02, "the master's meter doesn't move")
        model.close()
    }

    /// Recording a drum track while the song plays starts from the live spot,
    /// without restarting; adding a track mid-song doesn't stop or rewind it.
    func testPunchInAndAddTrackWhilePlaying() async throws {
        var project = try store.create(mode: .full)
        let url = store.audioURL(project: project.id, track: 0)
        let w = try CAFWriter(url: url)
        try w.write([Float](repeating: 0.1, count: 48_000 * 6))
        try w.finish()
        project.tracks[0].audioFileName = ProjectStore.audioFileName(track: 0)
        store.refreshDurations(&project)
        try store.save(project)

        let model = ProjectViewModel(project: project, store: store)
        model.activate()
        model.play()
        XCTAssertTrue(model.isPlaying)
        spin(1.0)

        model.addTrack(kind: .drums)                 // mid-song
        XCTAssertTrue(model.isPlaying, "adding a track must not stop the song")
        XCTAssertGreaterThan(model.engineForTesting.currentSeconds, 0.5, "adding a track must not rewind")
        XCTAssertTrue(model.isDrumArmed)

        let before = model.engineForTesting.currentSeconds
        await model.startRecording()                 // punch in
        XCTAssertTrue(model.isRecording)
        XCTAssertGreaterThanOrEqual(model.recordingStartSeconds, before - 0.05, "records from the live spot, not 0:00")
        spin(0.3)
        model.hitPad(0)
        spin(0.3)
        model.hitPad(1)
        spin(0.3)
        model.stopRecording()
        spin(1.5)                                    // drum render
        let hits = model.project.tracks[model.armedTrack].drumHits
        XCTAssertEqual(hits.count, 2)
        XCTAssertGreaterThan(hits.first?.time ?? 0, before, "hits land after the punch point")
        model.close()
    }

    /// Owner crash: Simple project, delete an audio track, press Undo. Runs the
    /// real screen around the model so a crash in the views shows up here.
    func testUndoTrackDeleteOnScreenInSimpleMode() throws {
        var project = try store.create(mode: .simple)
        project.visibleTrackCount = 2
        for i in 0..<2 {
            let w = try CAFWriter(url: store.audioURL(project: project.id, track: i))
            try w.write([Float](repeating: 0.2, count: 96_000))
            try w.finish()
            project.tracks[i].audioFileName = ProjectStore.audioFileName(track: i)
        }
        // Track 2 has Clean Up on, with its render on disk.
        let c = try CAFWriter(url: store.cleanedURL(project: project.id, track: 1))
        try c.write([Float](repeating: 0.1, count: 96_000))
        try c.finish()
        project.tracks[1].cleanedFileName = ProjectStore.cleanedFileName(track: 1)
        project.tracks[1].cleanup = 0.6
        project.tracks[1].volume = 0.5
        store.refreshDurations(&project)
        try store.save(project)

        let model = ProjectViewModel(project: try store.load(id: project.id), store: store)
        let host = UIHostingController(rootView: NavigationStack { ProjectView(model: model) })
        let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
        let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
        window.rootViewController = host
        window.makeKeyAndVisible()
        spin(1)

        for index in [1, 0] {
            model.arm(index)
            spin(0.3)
            model.deleteTrack(index)
            spin(0.6)
            host.view.layoutIfNeeded()
            model.undo()
            spin(0.6)
            host.view.layoutIfNeeded()
            XCTAssertNotNil(model.project.tracks[index].audioFileName, "track \(index + 1) is back")
        }
        // Delete both, then undo both.
        model.deleteTrack(1)
        spin(0.4)
        model.deleteTrack(0)
        spin(0.4)
        model.undo()
        spin(0.4)
        model.undo()
        spin(0.6)
        host.view.layoutIfNeeded()
        XCTAssertEqual(model.project.visibleLanes.count, 2)
        // And while playing.
        model.play()
        spin(0.4)
        model.deleteTrack(1)
        spin(0.4)
        model.undo()
        spin(0.6)
        model.pause()
        host.view.layoutIfNeeded()
        window.isHidden = true
        model.close()
    }

    /// Clean Up renders long takes in parallel segments; the joined result must
    /// keep the take's exact length and not be silent.
    func testCleanupKeepsLengthAcrossSegments() throws {
        let input = dir.appendingPathComponent("long.caf")
        let output = dir.appendingPathComponent("long.cleaned.caf")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let frames = 48_000 * 30 + 123          // 30 s: several segments
        var samples = [Float](repeating: 0, count: frames)
        for i in 0..<frames {
            let t = Float(i) / 48_000
            samples[i] = 0.3 * sinf(2 * .pi * 220 * t) * (sinf(2 * .pi * 3 * t) > 0 ? 1 : 0.2)
        }
        let w = try CAFWriter(url: input)
        try w.write(samples)
        try w.finish()
        let start = Date()
        try CleanupEngine.render(input: input, output: output, progress: { _ in }, isCancelled: { false })
        print("Cleanup of 30 s took \(Date().timeIntervalSince(start)) s (Voice Isolation available: \(VoiceIsolation.isAvailable))")
        XCTAssertEqual(try CAFReader(url: output).frameCount, Int64(frames))
        // Every stretch still has sound in it. The input is about 0.15 RMS;
        // even if all but the trace of the original that stays underneath
        // (5%) were taken for noise, 0.008 would be left.
        let cleaned = try CAFReader(url: output).readAll()
        let stretch = 48_000 * 5
        for start in stride(from: 0, to: cleaned.count - stretch / 2, by: stretch) {
            let part = cleaned[start..<min(cleaned.count, start + stretch)]
            let power = part.reduce(Double(0)) { $0 + Double($1) * Double($1) }
            let rms = (power / Double(part.count)).squareRoot()
            XCTAssertGreaterThan(rms, 0.003, "Clean Up left silence from \(start / 48_000) s")
        }
    }

    /// The core of the app through the real microphone path: record, record
    /// over the middle, undo, redo. A take that doesn't start or comes out
    /// empty fails here. It's only skipped where there is nothing to record
    /// with; CI allows the microphone beforehand and warns about a skip.
    func testRecordOverdubAndUndoWithMicrophone() async throws {
        let session = AudioSessionManager.shared
        guard session.permission == .granted else { throw XCTSkip("The microphone isn't allowed on this simulator") }
        try session.configure()
        guard AVAudioSession.sharedInstance().isInputAvailable else { throw XCTSkip("This simulator has no microphone") }

        let suite = "microphone-test-\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: UserDefaults(suiteName: suite) ?? .standard)
        let project = try store.create(name: "Mic", mode: .simple)
        let model = ProjectViewModel(project: project, store: store, settings: settings)
        model.activate()
        await pressRecord(model)
        guard model.isRecording else {
            let why = model.errorMessage ?? "no reason given"
            model.close()
            return XCTFail("Recording didn't start: \(why)")
        }
        await letAppWork(1.2)
        model.stopRecording()
        await letAppWork(10) { !model.isRecording && !model.isSaving && model.project.tracks[0].audioFileName != nil }
        guard model.project.tracks[0].audioFileName != nil else {
            let why = model.errorMessage ?? "the microphone delivered no audio"
            model.close()
            return XCTFail("The take wasn't kept: \(why)")
        }
        let first = model.duration
        XCTAssertGreaterThan(first, 0.5)

        model.seek(to: 0.3)
        await pressRecord(model)
        XCTAssertTrue(model.isRecording, model.errorMessage ?? "recording over the middle didn't start")
        await letAppWork(0.3)
        model.stopRecording()
        await letAppWork(0.3)
        await letAppWork(10) { !model.isRecording && !model.isSaving }
        XCTAssertEqual(model.duration, first, accuracy: 0.1, "recording over the middle keeps what comes after")

        model.undo()
        await letAppWork(0.3)
        XCTAssertEqual(model.duration, first, accuracy: 0.1)
        model.undo()
        await letAppWork(0.3)
        XCTAssertNil(model.project.tracks[0].audioFileName, "undoing the first take empties the track")
        model.redo()
        await letAppWork(0.3)
        XCTAssertNotNil(model.project.tracks[0].audioFileName)
        XCTAssertNil(model.errorMessage)
        model.close()
    }

    /// Record, and "Record Over" if the app asks about replacing a part.
    private func pressRecord(_ model: ProjectViewModel) async {
        await model.startRecording()
        guard model.recordOverQuestion != nil else { return }
        model.recordOver()
        await letAppWork(5) { model.isRecording || model.errorMessage != nil }
    }

    /// For async tests: waits up to `seconds`, or until `done`. Suspending is
    /// what lets the app's own main-actor work run; a run loop alone doesn't
    /// (see `stressSpin`).
    private func letAppWork(_ seconds: TimeInterval, until done: () -> Bool = { false }) async {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            try? await Task.sleep(nanoseconds: 2_000_000)
        } while !done() && Date() < end
    }

    private func spin(_ seconds: TimeInterval) {
        RunLoop.main.run(until: Date().addingTimeInterval(seconds))
    }
}
