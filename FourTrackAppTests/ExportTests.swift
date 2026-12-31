import AVFoundation
import XCTest
import FourTrackCore
@testable import FourTrack

/// The exported file is what people send to each other, so it's checked for
/// what's in it: every track that's heard, for its whole length, in time.
@MainActor
final class ExportTests: XCTestCase {
    private var dir: URL!
    private var store: ProjectStore!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        store = try ProjectStore(rootURL: dir)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: The mix

    func testMixHoldsEveryTrackForItsWholeLength() throws {
        let project = try makeProject([
            ("Guitar", tone(220, seconds: 3)),
            ("Vocal", tone(1_000, seconds: 2)),
        ])
        for format in ExportOptions.Format.allCases {
            for sampleRate in ExportOptions.sampleRates {
                let what = "\(format.rawValue) \(sampleRate)"
                let mix = try exportMix(project, ExportOptions(format: format, sampleRate: sampleRate))
                XCTAssertEqual(mix.rate, sampleRate, what)
                XCTAssertEqual(mix.seconds, 3 + Exporter.minimumTail, accuracy: format == .wav ? 0.002 : 0.1, what)
                XCTAssertGreaterThan(mix.level(of: 220, from: 0.5, to: 1.5), 0.1, "\(what): guitar")
                XCTAssertGreaterThan(mix.level(of: 1_000, from: 0.5, to: 1.5), 0.1, "\(what): vocal")
                XCTAssertGreaterThan(mix.level(of: 220, from: 2.2, to: 2.9), 0.1, "\(what): guitar to the end")
                XCTAssertLessThan(mix.level(of: 1_000, from: 2.2, to: 2.9), 0.002, "\(what): vocal is over")
            }
        }
    }

    func testMixFollowsMuteAndSolo() throws {
        var project = try makeProject([
            ("Guitar", tone(220, seconds: 2)),
            ("Vocal", tone(1_000, seconds: 2)),
        ])
        project.tracks[1].mute = true
        var mix = try exportMix(project, .wav48)
        XCTAssertGreaterThan(mix.level(of: 220, from: 0.5, to: 1.5), 0.1)
        XCTAssertLessThan(mix.level(of: 1_000, from: 0.5, to: 1.5), 0.0005, "muted")

        project.tracks[1].mute = false
        project.tracks[1].solo = true
        mix = try exportMix(project, .wav48)
        XCTAssertGreaterThan(mix.level(of: 1_000, from: 0.5, to: 1.5), 0.1)
        XCTAssertLessThan(mix.level(of: 220, from: 0.5, to: 1.5), 0.0005, "another track is soloed")

        // A single track is exported on its own, whatever mute and solo say.
        let url = try Exporter.exportTrack(0, project: project, store: store, options: .wav48, warmthEnabled: false, progress: { _ in })
        let guitar = try Recording(url)
        XCTAssertGreaterThan(guitar.level(of: 220, from: 0.5, to: 1.5), 0.1)
        XCTAssertLessThan(guitar.level(of: 1_000, from: 0.5, to: 1.5), 0.0005)
    }

    func testClicksLandWhereTheyWerePlayed() throws {
        // One click per track, so this also checks the tracks against each other.
        var early = [Float](repeating: 0, count: 48_000 * 3)
        var late = early
        for i in 0..<48 {
            let shape = Float(0.7 * sin(Double.pi * Double(i) / 48))
            early[24_000 + i] = shape
            late[120_000 + i] = shape
        }
        let project = try makeProject([("Early", early), ("Late", late)])
        // The limiter may look ahead by a few milliseconds; that shifts every
        // track alike, in the app as well.
        let lookAhead = MasterChain().limiter.auAudioUnit.latency
        for format in ExportOptions.Format.allCases {
            for sampleRate in ExportOptions.sampleRates {
                let what = "\(format.rawValue) \(sampleRate)"
                let mix = try exportMix(project, ExportOptions(format: format, sampleRate: sampleRate))
                let first = mix.loudestMoment(from: 0, to: 1.5)
                let second = mix.loudestMoment(from: 1.5, to: 3)
                XCTAssertEqual(first, 0.5005, accuracy: 0.004 + lookAhead, what)
                XCTAssertEqual(second - first, 2, accuracy: 0.001, "\(what): drifts from the timeline")
            }
        }
    }

    /// With its fader at 0 dB a track comes out as loud as it was recorded,
    /// less the 1 dB of headroom, and the fader does what it says.
    func testFaderAtZeroKeepsTheLevelOfTheRecording() throws {
        var project = try makeProject([("Guitar", tone(1_000, seconds: 1.5, amplitude: 0.25))])
        for (slider, gain) in [(MacroCurves.volumeUnitySlider, 0.0), (1, 6), (MacroCurves.volumeSlider(forDB: -12), -12)] {
            project.tracks[0].volume = slider
            let level = try exportMix(project, .wav48).level(of: 1_000, from: 0.5, to: 1.2)
            XCTAssertEqual(20 * log10(level / 0.25 / Double(MasterChain.headroomGain)), gain, accuracy: 0.2, "fader at \(gain) dB")
        }
    }

    /// Four loud tracks drive the limiter hard; converting the result to
    /// 44.1 kHz or AAC must not push it over full scale.
    func testLoudMixLeavesHeadroom() throws {
        let loud = tone(110, seconds: 1.5, amplitude: 0.9)
        var project = try makeProject([("A", loud), ("B", loud), ("C", loud), ("D", loud)])
        for i in project.tracks.indices { project.tracks[i].volume = 1 }
        for format in ExportOptions.Format.allCases {
            for sampleRate in ExportOptions.sampleRates {
                let mix = try exportMix(project, ExportOptions(format: format, sampleRate: sampleRate))
                XCTAssertGreaterThan(mix.peak, 0.5, "\(format.rawValue) \(sampleRate)")
                XCTAssertLessThan(mix.peak, 0.98, "\(format.rawValue) \(sampleRate)")
            }
        }
    }

    func testReverbRingsOutInsteadOfBeingCutOff() throws {
        var project = try makeProject([("Piano", tone(440, seconds: 0.5, amplitude: 0.5))])
        XCTAssertEqual(try exportMix(project, .wav48).seconds, 0.5 + Exporter.minimumTail, accuracy: 0.002, "no reverb, no extra silence")

        for preset in [ReverbPresetChoice.cathedral, .smallRoom] {
            project.tracks[0].devOverrides = DevParams(reverb: ReverbParams(preset: preset, wetDryMix: 60))
            let mix = try exportMix(project, .wav48)
            XCTAssertGreaterThan(mix.seconds, 0.5 + Exporter.minimumTail)
            XCTAssertLessThanOrEqual(mix.seconds, 0.5 + Exporter.maximumReverbTail + 0.002)
            XCTAssertLessThan(mix.peak(from: mix.seconds - 0.002, to: mix.seconds), 0.001, "\(preset) ends in silence")
        }
    }

    // MARK: What it says when something is wrong

    func testErrorsSayWhatIsWrong() throws {
        let empty = try store.create(name: "Empty", mode: .full)
        XCTAssertEqual(errorOfMix(empty), .nothingToExport)

        var project = try makeProject([("Guitar", tone(220, seconds: 0.5)), ("Vocal", tone(1_000, seconds: 0.5))])
        project.tracks[0].mute = true
        project.tracks[1].mute = true
        XCTAssertEqual(errorOfMix(project), .everyTrackMuted)
        project.tracks[0].mute = false
        project.tracks[1].mute = false
        project.tracks[2].solo = true    // an empty track
        XCTAssertEqual(errorOfMix(project), .everyTrackMuted)
        project.tracks[2].solo = false
        XCTAssertNil(errorOfMix(project))

        // A take that is damaged, or missing, isn't quietly left out.
        let vocal = store.audioURL(project: project.id, track: 1)
        try Data("not audio".utf8).write(to: vocal)
        XCTAssertEqual(errorOfMix(project), .unreadableTrack("Vocal"))
        try FileManager.default.removeItem(at: vocal)
        XCTAssertEqual(errorOfMix(project), .unreadableTrack("Vocal"))
        XCTAssertThrowsError(try Exporter.exportTrack(1, project: project, store: store, options: .standard, warmthEnabled: false, progress: { _ in }))
        XCTAssertThrowsError(try Exporter.exportAllTracks(project: project, store: store, options: .standard, warmthEnabled: false, progress: { _ in }))
        // Muted, it isn't part of the mix.
        project.tracks[1].mute = true
        XCTAssertNil(errorOfMix(project))
    }

    func testMixNoteNamesWhatIsLeftOut() throws {
        var project = try makeProject([("Guitar", [0.1]), ("Vocal", [0.1]), ("Bass", [0.1])])
        XCTAssertNil(Exporter.mixNote(project))
        project.tracks[3].mute = true    // empty: nothing is missing
        XCTAssertNil(Exporter.mixNote(project))
        project.tracks[0].mute = true
        XCTAssertEqual(Exporter.mixNote(project), "Leaves out Guitar (muted).")
        project.tracks[1].solo = true
        XCTAssertEqual(Exporter.mixNote(project), "Only Vocal will be heard (solo is on).")
        project.tracks[1].mute = true
        XCTAssertEqual(Exporter.mixNote(project)?.hasPrefix("Every track is muted"), true)
    }

    // MARK: Files

    func testTracksWithTheSameNameGetTheirOwnFiles() throws {
        let project = try makeProject([("Drums", tone(220, seconds: 0.2)), ("drums", tone(330, seconds: 0.2)), ("Vocal", tone(440, seconds: 0.2))])
        let urls = try Exporter.exportAllTracks(project: project, store: store, options: .standard, warmthEnabled: false, progress: { _ in })
        XCTAssertEqual(urls.map(\.lastPathComponent), ["Song - Drums.m4a", "Song - drums 2.m4a", "Song - Vocal.m4a"])
        urls.forEach { XCTAssertTrue(FileManager.default.fileExists(atPath: $0.path)) }
    }

    func testCancelledExportLeavesNothingBehind() throws {
        let project = try makeProject([("Guitar", tone(220, seconds: 0.5)), ("Vocal", tone(330, seconds: 0.5))])
        let exports = FileManager.default.temporaryDirectory.appendingPathComponent("Exports")
        func folders() -> Set<String> {
            Set((try? FileManager.default.contentsOfDirectory(atPath: exports.path)) ?? [])
        }
        let before = folders()
        // Cancelled during the second track: the finished first one goes too.
        let progress = ProgressBox()
        XCTAssertThrowsError(try Exporter.exportAllTracks(
            project: project, store: store, options: .standard, warmthEnabled: false,
            progress: { progress.value = $0 },
            isCancelled: { progress.value > 0.6 }
        )) { XCTAssertEqual($0 as? ExportError, .cancelled) }
        XCTAssertGreaterThan(progress.value, 0.5)
        XCTAssertEqual(folders(), before)
    }

    func testOwnExportsAreRecognised() throws {
        let project = try makeProject([("Guitar", tone(220, seconds: 0.5))])
        let url = try Exporter.exportMix(project: project, store: store, options: .wav48, warmthEnabled: false, progress: { _ in })
        XCTAssertTrue(Exporter.isOwnExport(url))
        func copy(named name: String) throws -> URL {
            let copy = dir.appendingPathComponent(name)
            try FileManager.default.copyItem(at: url, to: copy)
            return copy
        }
        XCTAssertTrue(Exporter.isOwnExport(try copy(named: "Song.wav")), "as the share sheet hands it over")
        XCTAssertTrue(Exporter.isOwnExport(try copy(named: "Song-1.wav")), "the second time")
        XCTAssertFalse(Exporter.isOwnExport(try copy(named: "Bass idea.wav")))
        // The same song back from somebody else: same name, same length, different sound.
        var data = try Data(contentsOf: url)
        for i in (data.count / 2)..<(data.count / 2 + 600) { data[i] = data[i] &+ 1 }
        let mastered = dir.appendingPathComponent("mastered", isDirectory: true)
        try FileManager.default.createDirectory(at: mastered, withIntermediateDirectories: true)
        try data.write(to: mastered.appendingPathComponent("Song.wav"))
        XCTAssertFalse(Exporter.isOwnExport(mastered.appendingPathComponent("Song.wav")))
        XCTAssertFalse(Exporter.isOwnExport(dir.appendingPathComponent("missing.wav")))
    }

    // MARK: From the export screen

    /// Clean Up is on but its render never finished (the app was closed). The
    /// export does it first instead of handing over the noisy original.
    func testExportFinishesCleanUpFirst() async throws {
        var project = try makeProject([("Vocal", tone(220, seconds: 1.5))])
        project.tracks[0].cleanup = 0.6
        try store.save(project)
        let model = makeModel(project)
        model.export(.mix)
        var statuses: Set<String> = []
        try await waitForExport(model) { if let s = model.exportStatus { statuses.insert(s) } }
        XCTAssertTrue(statuses.contains("Finishing Clean Up…"))
        XCTAssertNil(model.exportStatus)
        XCTAssertNotNil(model.project.tracks[0].cleanedFileName, "exported before Clean Up was done")
        XCTAssertNil(model.exportError)
        XCTAssertEqual(model.exportedURLs.count, 1)
        model.close()
    }

    func testFailedCleanUpStillExportsAndSaysSo() async throws {
        var project = try makeProject([("Vocal", tone(220, seconds: 0.5))])
        project.tracks[0].cleanup = 0.6
        try store.save(project)
        let model = makeModel(project)
        // Nothing can be written next to the take, so Clean Up can't work.
        let folder = store.directory(for: project.id).path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        model.export(.mix)
        try await waitForExport(model)
        XCTAssertEqual(model.exportedURLs.count, 1, model.exportError ?? "no error")
        XCTAssertEqual(model.exportError?.contains("Clean Up didn't work on Vocal"), true)
        XCTAssertNil(model.errorMessage, "said once, on the export screen")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder)
        model.close()
    }

    func testExportScreenGetsTheReasonForAFailure() async throws {
        var project = try makeProject([("Vocal", tone(220, seconds: 0.5))])
        project.tracks[0].mute = true
        let model = makeModel(project)
        model.export(.mix)
        try await waitForExport(model)
        XCTAssertEqual(model.exportError, ExportError.everyTrackMuted.errorDescription)
        XCTAssertNil(model.errorMessage, "an alert under the export screen is never seen")
        XCTAssertTrue(model.exportedURLs.isEmpty)
        model.close()
    }

    func testCancellingAnExport() async throws {
        let project = try makeProject([("Guitar", [Float](repeating: 0.1, count: 48_000 * 120))])
        let model = makeModel(project)
        model.export(.mix)
        try await Task.sleep(nanoseconds: 100_000_000)
        model.cancelExport()
        try await waitForExport(model, atMost: 5)
        XCTAssertTrue(model.exportedURLs.isEmpty)
        XCTAssertNil(model.exportError, "cancelling isn't an error")
        // And the next one works.
        model.export(.track(0))
        try await waitForExport(model)
        XCTAssertEqual(model.exportedURLs.count, 1)
        model.close()
    }

    // MARK: The audio thread

    /// The compressor gets its settings as one set only if the chain can reach
    /// the unit itself; one by one, a change can be heard half done.
    func testCompressorTakesItsSettingsAsOneSet() throws {
        let chain = TrackChain(index: 0)
        let unit = try XCTUnwrap(chain.compressorUnit)
        var track = Track(index: 0)
        track.compressor = 1
        chain.apply(track, audible: true, warmthEnabled: false)
        XCTAssertEqual(unit.params, MacroCurves.compressor(1))
        XCTAssertNotEqual(unit.params, MacroCurves.compressor(Track.defaultCompressor), "or this proves nothing")
    }

    /// After a kit change the ringing voice holds the last copy of its sound.
    /// The audio thread must hand it back, never free it itself.
    func testPadSoundsAreFreedOnTheMainThread() {
        let voices = PadVoices()
        var out = [Float](repeating: 0, count: 512)
        func render(_ blocks: Int) {
            for _ in 0..<blocks {
                out.withUnsafeMutableBufferPointer { voices.render(into: $0.baseAddress!, frames: 512) }
            }
        }
        // Writing to an array only copies it if somebody else still holds it.
        func isFree(_ sound: inout [Float]) -> Bool {
            let before = sound.withUnsafeBufferPointer { $0.baseAddress }
            sound[0] += 0
            return sound.withUnsafeBufferPointer { $0.baseAddress } == before
        }
        var ended = [Float](repeating: 0.5, count: 2_000)
        voices.queue(ended, gain: 1, group: 0)
        render(8)
        XCTAssertFalse(isFree(&ended), "freed on the audio thread when it ended")

        var replaced = [Float](repeating: 0.5, count: 2_000)
        voices.queue(replaced, gain: 1, group: 0)
        render(8)
        for group in 0..<(PadVoices.voiceCount * 2) {
            voices.queue([0.1, 0.1], gain: 1, group: group)
        }
        render(1)
        XCTAssertFalse(isFree(&replaced), "freed on the audio thread when another note took its place")

        var returned = [Float](repeating: 0.5, count: 2_000)
        voices.queue(returned, gain: 1, group: 0)
        render(8)
        for group in 0..<(PadVoices.voiceCount * 2) {
            voices.queue([0.1, 0.1], gain: 1, group: group)
        }
        render(1)
        voices.releaseFinished()
        XCTAssertTrue(isFree(&returned), "the main thread lets go of it")
    }

    // MARK: Helpers

    private func tone(_ frequency: Double, seconds: Double, amplitude: Double = 0.2) -> [Float] {
        let step = 2 * Double.pi * frequency / 48_000
        return (0..<Int(seconds * 48_000)).map { Float(amplitude * sin(step * Double($0))) }
    }

    /// A project called "Song" with these takes on its tracks.
    private func makeProject(_ takes: [(name: String, samples: [Float])]) throws -> Project {
        var project = try store.create(name: "Song", mode: .full)
        project.visibleTrackCount = max(1, takes.count)
        for (i, take) in takes.enumerated() {
            let writer = try CAFWriter(url: store.audioURL(project: project.id, track: i))
            try writer.write(take.samples)
            try writer.finish()
            project.tracks[i].name = take.name
            project.tracks[i].audioFileName = ProjectStore.audioFileName(track: i)
        }
        store.refreshDurations(&project)
        try store.save(project)
        return project
    }

    private func makeModel(_ project: Project) -> ProjectViewModel {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "ExportTests-\(UUID().uuidString)")!)
        return ProjectViewModel(project: project, store: store, settings: settings)
    }

    private func exportMix(_ project: Project, _ options: ExportOptions) throws -> Recording {
        try Recording(Exporter.exportMix(project: project, store: store, options: options, warmthEnabled: false, progress: { _ in }))
    }

    private func errorOfMix(_ project: Project) -> ExportError? {
        do {
            _ = try Exporter.exportMix(project: project, store: store, options: .wav48, warmthEnabled: false, progress: { _ in })
            return nil
        } catch {
            XCTAssertTrue(error is ExportError, "\(error)")
            return error as? ExportError
        }
    }

    private func waitForExport(_ model: ProjectViewModel, atMost seconds: Double = 60, eachTime: () -> Void = {}) async throws {
        let end = Date().addingTimeInterval(seconds)
        while model.exportProgress != nil && Date() < end {
            eachTime()
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertNil(model.exportProgress, "the export never finished")
    }
}

private extension ExportOptions {
    static let wav48 = ExportOptions(format: .wav, sampleRate: 48_000)
}

/// An exported file, read back.
private struct Recording {
    let rate: Double
    let left: [Float]
    let peak: Float

    init(_ url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        rate = file.processingFormat.sampleRate
        var left: [Float] = []
        var peak: Float = 0
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_384))
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            let channels = try XCTUnwrap(buffer.floatChannelData)
            for c in 0..<Int(buffer.format.channelCount) {
                let samples = UnsafeBufferPointer(start: channels[c], count: Int(buffer.frameLength))
                if c == 0 { left.append(contentsOf: samples) }
                for s in samples { peak = max(peak, abs(s)) }
            }
        }
        self.left = left
        self.peak = peak
    }

    var seconds: Double { Double(left.count) / rate }

    private func frames(from start: Double, to end: Double) -> Range<Int> {
        let first = min(left.count, max(0, Int(start * rate)))
        return first..<min(left.count, max(first, Int(end * rate)))
    }

    /// How loud one frequency is (the amplitude of its sine wave).
    func level(of frequency: Double, from start: Double, to end: Double) -> Double {
        let range = frames(from: start, to: end)
        guard !range.isEmpty else { return 0 }
        let step = 2 * Double.pi * frequency / rate
        var re = 0.0
        var im = 0.0
        for (n, i) in range.enumerated() {
            let phase = step * Double(n)
            // Hann window: a loud neighbour doesn't leak into this frequency.
            let window = 1 - cos(2 * Double.pi * Double(n) / Double(range.count))
            re += Double(left[i]) * window * cos(phase)
            im += Double(left[i]) * window * sin(phase)
        }
        return 2 * (re * re + im * im).squareRoot() / Double(range.count)
    }

    func peak(from start: Double, to end: Double) -> Float {
        left[frames(from: start, to: end)].map { abs($0) }.max() ?? 0
    }

    /// Time of the loudest sample in a stretch.
    func loudestMoment(from start: Double, to end: Double) -> Double {
        let range = frames(from: start, to: end)
        let loudest = range.max { abs(left[$0]) < abs(left[$1]) } ?? range.lowerBound
        return Double(loudest) / rate
    }
}
