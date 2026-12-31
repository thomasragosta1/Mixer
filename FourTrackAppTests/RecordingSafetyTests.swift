import XCTest
import AVFoundation
import FourTrackCore
@testable import FourTrack

/// Nothing recorded may ever get lost or end up out of time. None of these
/// need a microphone: they feed the recorder made-up audio, or leave the files
/// a crash would leave behind and open the project.
@MainActor
final class RecordingSafetyTests: XCTestCase {
    private var root: URL!
    private var store: ProjectStore!
    private var settings: AppSettings!
    private var suite: String!
    private var open: [ProjectViewModel] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("safety-\(UUID().uuidString)")
        store = try ProjectStore(rootURL: root)
        suite = "recording-safety-\(UUID().uuidString)"
        settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
    }

    override func tearDown() async throws {
        open.forEach { $0.close() }
        open = []
        UserDefaults.standard.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    /// A project whose first tracks hold these takes: seconds and level each.
    private func project(_ takes: [(seconds: Double, level: Float)] = [], lanes: Int? = nil) throws -> Project {
        var project = try store.create(name: "Song")
        for (i, take) in takes.enumerated() {
            try writeAudio([Float](repeating: take.level, count: Int(take.seconds * 48_000)), to: store.audioURL(project: project.id, track: i))
            project.tracks[i].audioFileName = ProjectStore.audioFileName(track: i)
        }
        project.visibleTrackCount = lanes ?? max(1, takes.count)
        store.refreshDurations(&project)
        try store.save(project)
        return project
    }

    private func writeAudio(_ samples: [Float], to url: URL) throws {
        let writer = try CAFWriter(url: url)
        try writer.write(samples)
        try writer.finish()
    }

    private func audio(_ project: Project, track: Int) throws -> [Float] {
        try CAFReader(url: store.audioURL(project: project.id, track: track)).readAll()
    }

    /// What's left on disk when the app dies during a take.
    @discardableResult
    private func leaveTake(
        in project: Project, track: Int = 0, at insert: Int64 = 0, skip: Int64 = 0, limit: Int64? = nil,
        samples: [Float], named take: UUID? = UUID(), after: PendingRecording.TrackAudio? = nil,
        playedFrom: Int64? = nil, removals: Int? = nil
    ) throws -> URL {
        let url = store.recordingTempURL(project: project.id, take: take)
        try writeAudio(samples, to: url)
        let audio = project.tracks[track].audioFileName.flatMap { store.fingerprint(of: store.fileURL($0, in: project.id)) }
        var marker = PendingRecording(
            trackIndex: track, insertFrame: insert, skipFrames: skip, frameLimit: limit, inputGainDB: 0, route: .wired,
            take: take, trackBefore: take == nil ? nil : PendingRecording.TrackAudio(file: audio)
        )
        marker.trackAfter = after
        marker.playedFrom = playedFrom
        marker.removals = removals
        try store.savePendingRecording(marker, project: project.id)
        return url
    }

    /// Opens the project the way tapping it in the list does.
    private func openProject(_ project: Project, freeBytes: Int64 = 10_000_000_000) throws -> ProjectViewModel {
        let model = ProjectViewModel(project: try store.load(id: project.id), store: store, settings: settings)
        model.freeBytesForTesting = freeBytes
        open.append(model)
        model.activate()
        return model
    }

    private func wait(_ seconds: Double = 10, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done() && Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func saved(_ model: ProjectViewModel) async {
        await wait { !model.isSaving }
        XCTAssertFalse(model.isSaving, "still saving")
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    // MARK: Capturing

    private let start = AVAudioTime.seconds(forHostTime: mach_absolute_time())

    /// A buffer of `level` on every channel in `levels`, captured `offset` frames after the first.
    private func deliver(_ levels: [Float], frames: Int = 960, at offset: Int64, jitter: Double = 0, rate: Double = 48_000, to sink: RecordingSink) throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(levels.count)))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        for (channel, level) in levels.enumerated() {
            for i in 0..<frames { buffer.floatChannelData?[channel][i] = level }
        }
        let host = AVAudioTime.hostTime(forSeconds: start + Double(offset) / rate + jitter)
        sink.append(buffer, at: AVAudioTime(hostTime: host, sampleTime: 5_000 + offset, atRate: rate))
    }

    private func sink(channels: AVAudioChannelCount = 1, rate: Double = 48_000, as use: RecordingSink.Channels = .first) throws -> RecordingSink {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
        return try RecordingSink(url: root.appendingPathComponent("\(UUID().uuidString).caf"), inputFormat: format, channels: use)
    }

    /// Lost microphone audio becomes silence of the same length, so what comes
    /// after it stays in time.
    func testMissingAudioIsReplacedBySilence() async throws {
        let sink = try sink()
        try deliver([0.5], at: 0, to: sink)
        try deliver([0.5], at: 960, to: sink)
        // Two buffers never arrive.
        try deliver([0.7], at: 3_840, to: sink)
        try sink.finish()
        let take = try CAFReader(url: sink.url).readAll()
        XCTAssertEqual(take.count, 4_800)
        XCTAssertEqual(take[at: 1_900], 0.5)
        XCTAssertEqual(take[at: 2_500], 0)
        XCTAssertEqual(take[at: 3_839], 0)
        XCTAssertEqual(take[at: 3_840], 0.7)
        XCTAssertEqual(sink.filledSeconds, 0.04, accuracy: 0.0001)
        XCTAssertFalse(sink.didFail)
    }

    /// The clock that comes with each buffer isn't exact. That alone is no gap.
    func testAnUnsteadyClockAddsNoSilence() async throws {
        let sink = try sink()
        for (i, jitter) in [0, 0.004, -0.003, 0.012, 0].enumerated() {
            try deliver([0.5], at: Int64(i) * 960, jitter: jitter, to: sink)
        }
        XCTAssertEqual(sink.framesWritten, 4_800)
        XCTAssertEqual(sink.filledSeconds, 0)
    }

    /// An instrument plugged into the second input of an interface is recorded.
    func testEveryInputOfAnInterfaceIsHeard() async throws {
        let sink = try sink(channels: 2, as: .mixed)
        try deliver([0, 0.4], at: 0, to: sink)
        try deliver([0.2, 0.4], at: 960, to: sink)
        // The same microphone on both channels counts once.
        try deliver([0.3, 0.3], at: 1_920, to: sink)
        try sink.finish()
        let take = try CAFReader(url: sink.url).readAll()
        XCTAssertEqual(take[at: 500], 0.4, accuracy: 0.001)
        XCTAssertEqual(take[at: 1_500], 0.6, accuracy: 0.001)
        XCTAssertEqual(take[at: 2_500], 0.3, accuracy: 0.001)
    }

    /// Each update of the live waveform only gets what's new.
    func testLivePeaksOnlyBringWhatIsNew() async throws {
        let sink = try sink()
        try deliver([0.5], frames: 1_200, at: 0, to: sink)
        let first = sink.livePeaks(from: 0)
        XCTAssertEqual(first.finished.count, 2, "one peak per 480 frames")
        XCTAssertNotNil(first.pending)
        try deliver([0.8], frames: 1_200, at: 1_200, to: sink)
        let next = sink.livePeaks(from: 2)
        XCTAssertEqual(next.finished, [0.8, 0.8, 0.8])
        XCTAssertNil(next.pending)
        XCTAssertTrue(sink.livePeaks(from: 100).finished.isEmpty)
    }

    /// A take is lined up by when its first sample was captured.
    func testPlacementOnTheTimeline() async throws {
        let host = { (seconds: Double) in AVAudioTime.hostTime(forSeconds: self.start + seconds) }
        let plan = RecordingPlan(trackIndex: 0, startFrame: 48_000, startHostTime: host(1), latency: 0.1, route: .wired, inputGainDB: 0)
        // The microphone was on 0.25 s before the song started: skip that, and
        // the 0.1 s it takes for a sound to arrive.
        let early = plan.placement(firstSampleHost: host(0.75))
        XCTAssertEqual(early.insert, 48_000)
        XCTAssertEqual(Double(early.skip), 0.35 * 48_000, accuracy: 1)
        // It came on late: nothing to skip, and the take starts later.
        let late = plan.placement(firstSampleHost: host(1.6))
        XCTAssertEqual(late.skip, 0)
        XCTAssertEqual(Double(late.insert), 48_000 + 0.5 * 48_000, accuracy: 1)
        // Not known: the best guess is that it started with the song.
        let unknown = plan.placement(firstSampleHost: nil)
        XCTAssertEqual(unknown.insert, 48_000)
        XCTAssertEqual(unknown.skip, 4_800)
    }

    // MARK: Recovering

    /// The app died in the middle of a take: opening the project puts it
    /// exactly where it was being recorded.
    func testTakeFromACrashGoesBackWhereItBelongs() async throws {
        let song = try project([(3, 0.2)])
        let scratch = try leaveTake(in: song, at: 48_000, skip: 4_800, samples: [Float](repeating: 0.9, count: 4_800) + [Float](repeating: 0.6, count: 24_000))
        let model = try openProject(song)
        XCTAssertTrue(model.isSaving)
        await saved(model)

        let result = try audio(song, track: 0)
        XCTAssertEqual(result.count, 3 * 48_000)
        XCTAssertEqual(result[at: 47_999], 0.2, "before the take")
        XCTAssertEqual(result[at: 48_000 + 300], 0.6, accuracy: 0.0001)
        XCTAssertEqual(result[at: 72_000 - 300], 0.6, accuracy: 0.0001)
        XCTAssertEqual(result[at: 72_000], 0.2, "after the take")
        XCTAssertFalse(result.contains { $0 > 0.7 }, "what came before the start isn't in the take")
        XCTAssertFalse(exists(scratch), "it's in the project now")
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.note?.text, "Recovered your last take")

        XCTAssertEqual(model.undoLabel, "Recording")
        model.undo()
        XCTAssertEqual(try audio(song, track: 0)[at: 50_000], 0.2)
    }

    /// Stop had been pressed, but the app died before the take was saved.
    func testRecoveredTakeEndsWhereStopWasPressed() async throws {
        let song = try project([(2, 0.2)])
        try leaveTake(in: song, at: 24_000, limit: 12_000, samples: [Float](repeating: 0.6, count: 30_000))
        await saved(try openProject(song))
        let result = try audio(song, track: 0)
        XCTAssertEqual(result[at: 35_000], 0.6)
        XCTAssertEqual(result[at: 36_000], 0.2)
    }

    /// The first take on a track, left behind by the version before takes had
    /// names of their own.
    func testTakeFromAnEarlierVersionIsRecovered() async throws {
        let song = try project()
        let scratch = try leaveTake(in: song, samples: [Float](repeating: 0.6, count: 24_000), named: nil)
        let model = try openProject(song)
        await saved(model)
        XCTAssertEqual(try audio(song, track: 0).count, 24_000)
        XCTAssertEqual(try store.load(id: song.id).tracks[0].audioFileName, ProjectStore.audioFileName(track: 0))
        XCTAssertFalse(exists(scratch))
    }

    /// Without its marker nobody knows where a take belongs. It gets a track
    /// of its own instead of being thrown away.
    func testTakeWithoutAMarkerGetsItsOwnTrack() async throws {
        let song = try project([(1, 0.2)])
        for take in [nil, UUID()] {
            try writeAudio([Float](repeating: 0.6, count: 24_000), to: store.recordingTempURL(project: song.id, take: take))
        }
        let model = try openProject(song)
        await saved(model)
        XCTAssertEqual(try audio(song, track: 0).first, 0.2)
        let onDisk = try store.load(id: song.id)
        XCTAssertEqual(onDisk.visibleTrackCount, 3)
        for lane in onDisk.visibleLanes.dropFirst() {
            XCTAssertEqual(onDisk.tracks[lane].name, "Recovered Take")
            XCTAssertEqual(try audio(song, track: lane).count, 24_000)
        }
        XCTAssertTrue(store.waitingTakes(project: song.id).isEmpty)
    }

    /// Opening the project also renders an old drum track again. Whichever is
    /// done first, the project counts as saving until both are.
    func testTakeAndDrumRenderAreBothFinished() async throws {
        var song = try project([(1, 0.2)], lanes: 2)
        song.mode = .full
        song.tracks[1].kind = .drums
        song.tracks[1].drumHits = [DrumHit(time: 0.2, pad: 0)]
        try store.save(song)
        // A minute, so the drums are done well before it.
        try leaveTake(in: song, samples: [Float](repeating: 0.6, count: 60 * 48_000))
        let model = try openProject(song)
        await saved(model)
        XCTAssertEqual(model.duration, 60, accuracy: 0.001)
        XCTAssertFalse(model.project.tracks[1].needsDrumRerender)
        let onDisk = try store.load(id: song.id)
        XCTAssertFalse(onDisk.tracks[0].isEmpty || onDisk.tracks[1].isEmpty)
        XCTAssertTrue(store.waitingTakes(project: song.id).isEmpty)
    }

    /// Something newer was recorded on the track since: it stays.
    func testRecoveredTakeNeverReplacesANewerOne() async throws {
        let song = try project([(1, 0.2)])
        try leaveTake(in: song, samples: [Float](repeating: 0.6, count: 24_000))
        try writeAudio([Float](repeating: 0.3, count: 60_000), to: store.audioURL(project: song.id, track: 0))
        let model = try openProject(song)
        await saved(model)
        XCTAssertEqual(try audio(song, track: 0), [Float](repeating: 0.3, count: 60_000))
        XCTAssertEqual(try audio(song, track: 1).count, 24_000)
        XCTAssertEqual(model.project.tracks[1].name, "Recovered Take")
    }

    /// The app died after the take was in its track but before the project was
    /// saved. It isn't added a second time, which would be heard at its edges.
    func testTakeThatIsAlreadyInItsTrackIsOnlyAttached() async throws {
        let song = try project()
        let url = store.audioURL(project: song.id, track: 0)
        try writeAudio([Float](repeating: 0.6, count: 24_000), to: url)
        let before = store.fingerprint(of: url)
        let scratch = try leaveTake(in: song, samples: [Float](repeating: 0.6, count: 24_000), after: .init(file: before))
        let model = try openProject(song)
        await saved(model)
        XCTAssertEqual(store.fingerprint(of: url), before, "not written again")
        XCTAssertEqual(try store.load(id: song.id).tracks[0].audioFileName, ProjectStore.audioFileName(track: 0))
        XCTAssertEqual(model.duration, 0.5, accuracy: 0.001)
        XCTAssertFalse(exists(scratch))
    }

    /// Stopped during the count-in, or killed right after: nothing to recover.
    func testTakeWithNothingInItLeavesNoTrace() async throws {
        let song = try project([(1, 0.2)])
        let scratch = try leaveTake(in: song, skip: 48_000, samples: [Float](repeating: 0.6, count: 24_000))
        let model = try openProject(song)
        await saved(model)
        XCTAssertFalse(exists(scratch))
        XCTAssertFalse(model.canUndo)
        XCTAssertNil(model.note)
        XCTAssertEqual(try audio(song, track: 0), [Float](repeating: 0.2, count: 48_000))
    }

    /// "Tap undo, then record again": the next take has to begin where the bad
    /// one did, not where it stopped.
    func testUndoOfATakeGoesBackToWhereItBegan() async throws {
        let song = try project([(3, 0.2)])
        try leaveTake(in: song, at: 48_000, samples: [Float](repeating: 0.6, count: 24_000))
        let model = try openProject(song)
        await saved(model)
        for _ in 0..<2 {
            model.seek(to: 1.5)
            model.undo()
            XCTAssertEqual(model.playhead, 1)
            XCTAssertEqual(model.recordCaption, "Replaces Track 1 from 0:01")
            model.seek(to: 2)
            model.redo()
            XCTAssertEqual(model.playhead, 2, "only undo moves it")
        }
        // Any other step leaves the playhead alone.
        model.toggleMute(0)
        model.undo()
        XCTAssertEqual(model.playhead, 2)
    }

    // MARK: Takes through the speaker

    /// What plays is written as it is: both sides, at its own level, in time.
    func testPlaybackIsRecordedInStereo() async throws {
        for rate in [48_000.0, 44_100] {
            let sink = try sink(channels: 2, rate: rate, as: .stereo)
            let frames = Int(rate / 50)
            for k in 0..<10 where k != 4 {
                try deliver([0.5, -0.25], frames: frames, at: Int64(k * frames), rate: rate, to: sink)
            }
            try sink.finish()
            let reader = try CAFReader(url: sink.url)
            XCTAssertEqual(Double(reader.frameCount), 9_600, accuracy: 40)
            let (left, right) = try reader.readStereo(from: 0, count: 9_600)
            for i in [1_000, 2_500, 6_000, 8_500] {
                XCTAssertEqual(left[at: i], 0.5, accuracy: 0.01)
                XCTAssertEqual(right[at: i], -0.25, accuracy: 0.01)
            }
            XCTAssertEqual(left[at: 4_300], 0, accuracy: 0.01, "the part that never arrived")
        }
    }

    /// Four seconds in which the speaker plays bursts of noise and someone sings.
    /// Like a phone's, the speaker has no bass and next to nothing above 18 kHz,
    /// where `PlaybackRemover` leaves everything as it is.
    private func speakerTake() -> (person: [Float], played: [Float], mic: [Float]) {
        var seed: UInt32 = 7
        let n = 4 * 48_000
        let pitches: [Float] = [220, 262, 294, 247]
        var person = [Float](repeating: 0, count: n), played = person, speaker = person
        var last: Float = 0, secondLast: Float = 0, low: Float = 0, low2: Float = 0
        for i in 0..<n {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let next: Float = Float(seed >> 8) / 8_388_608 - 1
            let noise: Float = (secondLast + 2 * last + next) / 4
            secondLast = last
            last = next
            let fade: Float = exp(-Float(i % 20_000) / 6_000)
            played[i] = 0.4 * noise * fade
            low += 0.05 * (played[i] - low)
            low2 += 0.05 * (played[i] - low - low2)
            speaker[i] = played[i] - low - low2
            // A note every second, with a breath after it.
            let t = Float(i % 48_000) / 48_000
            guard t < 0.7 else { continue }
            let phase: Float = 2 * Float.pi * pitches[i / 48_000] * t
            let first: Float = sin(phase), second: Float = sin(2 * phase)
            person[i] = 0.2 * first + 0.1 * second
        }
        var mic = person
        for i in 0..<n {
            mic[i] += 1e-5
            guard i >= 1_000 else { continue }
            let direct: Float = speaker[i - 900], bounced: Float = speaker[i - 931]
            mic[i] += 0.4 * direct + 0.2 * bounced
        }
        return (person, played, mic)
    }

    /// The power of what's wrong in a take, compared with the recording it was made from.
    private func playbackLeft(in take: [Float], from skipped: Int = 0, person: [Float], mic: [Float]) -> Float {
        var left: Float = 0, before: Float = 0
        for i in 24_000..<min(180_000, take.count) {
            let wrong: Float = take[i] - person[i + skipped], recorded: Float = mic[i + skipped] - person[i + skipped]
            left += wrong * wrong
            before += recorded * recorded
        }
        return left / before
    }

    /// What a take leaves behind until it's saved. (Undo has a folder of its own.)
    private func scratchFiles(_ project: Project) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: store.directory(for: project.id).path).filter { $0.contains("recording") }
    }

    /// Only what the person sang ends up in the track, at full level.
    func testPlaybackIsTakenOutOfATake() async throws {
        let (person, played, mic) = speakerTake()
        let song = try project([(4, 0.2)], lanes: 2)
        let take = UUID()
        try leaveTake(in: song, track: 1, skip: 900, samples: mic, named: take, playedFrom: 0)
        try writeAudio(played, to: store.waitingTake(project: song.id, take: take).playedURL)
        let model = try openProject(song)
        await saved(model)
        let result = try audio(song, track: 1)
        XCTAssertEqual(result.count, mic.count - 900)
        XCTAssertLessThan(playbackLeft(in: result, from: 900, person: person, mic: mic), 0.01, "20 dB")
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.removingPlayback)
        XCTAssertEqual(try scratchFiles(song), [])
        model.undo()
        XCTAssertTrue(model.project.tracks[1].isEmpty)
        model.redo()
        XCTAssertEqual(try audio(song, track: 1), result)
    }

    /// The take is worth more than getting the playback out of it.
    func testTakeIsSavedAsItIsWhenPlaybackCannotBeTakenOut() async throws {
        let (_, played, mic) = speakerTake()
        for (problem, removals) in [("missing", nil), ("damaged", nil), ("the app never survived it", 2)] as [(String, Int?)] {
            let song = try project([(4, 0.2)], lanes: 2)
            let take = UUID()
            try leaveTake(in: song, track: 1, samples: mic, named: take, playedFrom: 0, removals: removals)
            let url = store.waitingTake(project: song.id, take: take).playedURL
            if problem == "damaged" { try Data("not audio".utf8).write(to: url) }
            if removals != nil { try writeAudio(played, to: url) }
            let model = try openProject(song)
            await saved(model)
            let result = try audio(song, track: 1)
            XCTAssertEqual(result.count, mic.count, problem)
            // Both ends of a take are faded, over 5 ms.
            XCTAssertEqual(Array(result[240..<(mic.count - 240)]), Array(mic[240..<(mic.count - 240)]), problem)
            XCTAssertNil(model.errorMessage, problem)
            XCTAssertEqual(try scratchFiles(song), [], problem)
        }
    }

    /// An app that ends in the background didn't end because of the take.
    func testOnlyEndingInFrontOfThePersonCountsAgainstATake() {
        var written = [Bool]()
        let attempt = RemovalAttempt { written.append($0) }
        for isInBackground in [false, false, true, true, false, false] { attempt.setCounts(!isInBackground) }
        attempt.setCounts(false)
        XCTAssertEqual(written, [true, false, true, false])
        written = []
        let hidden = RemovalAttempt { written.append($0) }
        hidden.setCounts(false)
        hidden.setCounts(false)
        XCTAssertEqual(written, [])
    }

    /// It needs room for a copy. Without it the take waits, whole.
    func testTakingPlaybackOutWaitsForStorage() async throws {
        let (person, played, mic) = speakerTake()
        let song = try project([(4, 0.2)], lanes: 2)
        let take = UUID()
        let scratch = try leaveTake(in: song, track: 1, samples: mic, named: take, playedFrom: 0)
        try writeAudio(played, to: store.waitingTake(project: song.id, take: take).playedURL)
        let model = try openProject(song, freeBytes: Int64(mic.count * 4 + 10_000))
        await saved(model)
        XCTAssertTrue(exists(scratch))
        XCTAssertTrue(model.project.tracks[1].isEmpty)
        XCTAssertNotNil(model.errorMessage)
        model.freeBytesForTesting = 10_000_000_000
        await model.startRecording()
        await saved(model)
        XCTAssertLessThan(playbackLeft(in: try audio(song, track: 1), person: person, mic: mic), 0.01)
        XCTAssertEqual(try scratchFiles(song), [])
    }

    /// Everything that plays during a take is there afterwards, the click too,
    /// and nothing about the microphone or the session changes for it: that
    /// made playback quiet after a take.
    func testWhatPlaysIsRecordedAlongWithATake() async throws {
        guard await AudioSessionManager.shared.requestPermission() else { throw XCTSkip("no microphone access") }
        var song = try project([(5, 0.2)], lanes: 2)
        song.mode = .full // Simple projects have no click
        try store.save(song)
        let model = try openProject(song)
        model.armedTrack = 1
        model.setMetronome { $0.mode = .on; $0.bpm = 120; $0.countInBars = 0 }
        let engine = model.engineForTesting
        await model.startRecording()
        XCTAssertTrue(model.isRecording, model.errorMessage ?? "")
        let usesSpeaker = AudioSessionManager.shared.currentRoute == .speaker
        XCTAssertEqual(engine.playbackSink != nil, usesSpeaker)
        XCTAssertFalse(engine.engine.inputNode.isVoiceProcessingEnabled)
        XCTAssertEqual(AVAudioSession.sharedInstance().mode, .default)
        await wait { engine.currentSeconds > 1.5 }
        let running = engine.engine
        let playback = engine.playbackSink, microphone = engine.recordingSink
        let copy = root.appendingPathComponent("played.caf")
        if let playback {
            try? FileManager.default.copyItem(at: playback.url, to: copy)
            let start = try XCTUnwrap(microphone?.frame(whereStarts: playback))
            XCTAssertEqual(Double(start) / 48_000, 0, accuracy: 0.6)
        }
        model.stopRecording()
        await saved(model)
        XCTAssertTrue(engine.engine === running, "no new engine after a take")
        XCTAssertFalse(engine.needsSetup)
        XCTAssertNil(engine.playbackSink)
        XCTAssertEqual(try scratchFiles(song), [])
        guard usesSpeaker else { throw XCTSkip("this simulator doesn't play through a speaker") }
        let (left, _) = try CAFReader(url: copy).readStereo(from: 0, count: 96_000)
        let steady = left.filter { $0 > 0.05 }.count
        XCTAssertGreaterThan(steady, 24_000, "the other track")
        let usual: Float = left.sorted()[left.count * 9 / 10]
        XCTAssertGreaterThan(left.max() ?? 0, 1.3 * usual, "the click on top of it")
    }

    /// The click can be switched on in the middle of a first take, when
    /// nothing else plays, so what the speaker gets is recorded from the start.
    func testClickSwitchedOnDuringAFirstTakeIsRecordedAlong() async throws {
        guard await AudioSessionManager.shared.requestPermission() else { throw XCTSkip("no microphone access") }
        var song = try project()
        song.mode = .full
        try store.save(song)
        let model = try openProject(song)
        let engine = model.engineForTesting
        await model.startRecording()
        XCTAssertTrue(model.isRecording, model.errorMessage ?? "")
        guard AudioSessionManager.shared.currentRoute == .speaker else { throw XCTSkip("this simulator doesn't play through a speaker") }
        XCTAssertNotNil(engine.playbackSink)
        // Headphones take over: nothing more is written, and Stop doesn't wait for it.
        engine.endPlaybackCapture()
        XCTAssertEqual(engine.playbackSink?.isFinished, true)
        await wait { engine.currentSeconds > 0.5 }
        model.stopRecording()
        await saved(model)
        XCTAssertFalse(model.project.tracks[0].isEmpty)
        XCTAssertEqual(try scratchFiles(song), [])
    }

    // MARK: When saving fails

    /// Export hides Clean Up's own message, because it says it itself. That
    /// the take it waited for couldn't be saved still has to be told.
    func testExportKeepsTheMessageAboutATake() async throws {
        let song = try project([(1, 0.2), (1, 0.2)], lanes: 3)
        // Saving the first take takes a moment. There's no room for the other
        // one, a minute into the song.
        try leaveTake(in: song, track: 2, samples: [Float](repeating: 0.6, count: 48_000))
        try leaveTake(in: song, track: 0, at: 60 * 48_000, samples: [Float](repeating: 0.6, count: 4_800))
        let model = try openProject(song, freeBytes: 5_000_000)
        XCTAssertTrue(model.isSaving)
        // Clean Up doesn't work either.
        try Data("not audio".utf8).write(to: store.audioURL(project: song.id, track: 1))
        model.update(track: 1) { $0.cleanup = 1 }
        model.export(.mix)
        await wait { model.exportProgress == nil }
        XCTAssertNil(model.exportProgress)
        XCTAssertFalse(model.project.tracks[2].isEmpty)
        let message = try XCTUnwrap(model.errorMessage)
        XCTAssertTrue(message.hasPrefix("A take from last time still has to be saved"), message)
    }

    /// Saving copies the whole track, so a short take into a long track needs
    /// room for the long one. Without it the take waits, and nothing changes.
    func testTakeWaitsUntilThereIsRoomForTheWholeTrack() async throws {
        let song = try project([(10, 0.2)])
        let scratch = try leaveTake(in: song, samples: [Float](repeating: 0.6, count: 4_800))
        // The take is 19 KB, the track 1.9 MB.
        let model = try openProject(song, freeBytes: 1_000_000)
        await saved(model)
        XCTAssertTrue(exists(scratch))
        XCTAssertEqual(try audio(song, track: 0).first, 0.2)
        XCTAssertFalse(model.canUndo)
        XCTAssertTrue(model.errorMessage?.contains("free storage") == true, model.errorMessage ?? "no message")
        model.close()

        await saved(try openProject(song))
        XCTAssertEqual(try audio(song, track: 0)[at: 2_000], 0.6)
        XCTAssertFalse(exists(scratch))
    }

    func testTakeIsKeptWhileAllFourTracksAreInUse() async throws {
        let song = try project([(1, 0.1), (1, 0.2), (1, 0.3), (1, 0.4)])
        let url = store.recordingTempURL(project: song.id, take: UUID())
        try writeAudio([Float](repeating: 0.6, count: 24_000), to: url)
        let model = try openProject(song)
        await saved(model)
        XCTAssertTrue(exists(url))
        XCTAssertTrue(model.errorMessage?.contains("all four tracks") == true, model.errorMessage ?? "no message")
        for (i, level) in [Float(0.1), 0.2, 0.3, 0.4].enumerated() { XCTAssertEqual(try audio(song, track: i).first, level) }
    }

    /// Record first saves the take that had to wait for storage. The same tap
    /// mustn't go on to record over it.
    func testSavingAnEarlierTakeDoesNotRecordOverIt() async throws {
        let song = try project([(3, 0.2)], lanes: 2)
        let scratch = try leaveTake(in: song, track: 1, samples: [Float](repeating: 0.6, count: 24_000))
        let model = try openProject(song, freeBytes: 1_000)
        await saved(model)
        XCTAssertTrue(exists(scratch))
        XCTAssertEqual(model.recordCaption, "Records on Track 2", "it still looks empty")

        model.errorMessage = nil
        model.freeBytesForTesting = 10_000_000_000
        model.seek(to: 0)
        await model.startRecording()
        XCTAssertFalse(model.isRecording)
        XCTAssertEqual(model.note?.text, "Your earlier take is saved")
        XCTAssertNil(model.errorMessage)
        let result = try audio(song, track: 1)
        XCTAssertEqual(result.count, 24_000)
        XCTAssertEqual(result[at: 12_000], 0.6)
        XCTAssertFalse(exists(scratch))
        XCTAssertEqual(model.recordCaption, "Replaces Track 2 from 0:00")

        // The next press would replace it, so it asks, even though that
        // question normally comes only once.
        _ = settings.firstTime(.recordOver)
        model.toggleRecord()
        XCTAssertEqual(model.recordOverQuestion?.trackIndex, 1)
        XCTAssertFalse(model.isRecording)
        model.recordOverQuestion = nil
    }

    /// One of two waiting takes can't be read. The other one is on the armed
    /// track now, so the tap stops there, too.
    func testSavingOneOfTwoEarlierTakesDoesNotRecordOverIt() async throws {
        let song = try project([(3, 0.2)], lanes: 2)
        try leaveTake(in: song, track: 1, samples: [Float](repeating: 0.6, count: 24_000))
        let unreadable = try leaveTake(in: song, track: 0, samples: [0.6])
        try Data("not audio".utf8).write(to: unreadable)
        let model = try openProject(song, freeBytes: 1_000)
        await saved(model)
        model.freeBytesForTesting = 10_000_000_000
        await model.startRecording()
        XCTAssertFalse(model.isRecording)
        let result = try audio(song, track: 1)
        XCTAssertEqual(result.count, 24_000)
        XCTAssertEqual(result[at: 12_000], 0.6)
        XCTAssertEqual(store.waitingTakes(project: song.id).map(\.isSetAside), [true], "kept, and tried again another time")
    }

    /// A recording that can't be read is never deleted, and the track it was
    /// for is untouched.
    func testUnreadableTakeIsKept() async throws {
        let song = try project([(1, 0.2)])
        let url = try leaveTake(in: song, samples: [0.6])
        try Data("not audio".utf8).write(to: url)
        let model = try openProject(song)
        await saved(model)
        XCTAssertTrue(exists(url))
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.canUndo)
        XCTAssertEqual(try audio(song, track: 0), [Float](repeating: 0.2, count: 48_000))
        XCTAssertEqual(model.project.visibleTrackCount, 1)
    }

    /// The recovery copy goes only once the project that has the take is on
    /// disk. Until then a crash would still lose it.
    func testRecoveryCopyStaysUntilTheProjectIsSaved() async throws {
        let song = try project()
        let scratch = try leaveTake(in: song, samples: [Float](repeating: 0.6, count: 24_000))
        let model = try openProject(song)
        // Saving starts on the next turn of the main thread, after this.
        let json = store.directory(for: song.id).appendingPathComponent("project.json")
        let good = try Data(contentsOf: json)
        try FileManager.default.removeItem(at: json)
        // A folder in its place: the project can't be written.
        try FileManager.default.createDirectory(at: json.appendingPathComponent("blocked"), withIntermediateDirectories: true)
        await saved(model)
        XCTAssertFalse(model.project.tracks[0].isEmpty)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertTrue(exists(scratch), "the project on disk doesn't have the take yet")

        try FileManager.default.removeItem(at: json)
        try good.write(to: json)
        XCTAssertTrue(model.saveNow())
        XCTAssertFalse(exists(scratch))
        XCTAssertFalse(try store.load(id: song.id).tracks[0].isEmpty)
    }

    // MARK: Leaving while a take is saved

    /// Closing the project doesn't stop the save, and the list hears about it.
    func testTakeIsSavedAfterThePersonLeaves() async throws {
        let song = try project([(1, 0.2)])
        try leaveTake(in: song, samples: [Float](repeating: 0.6, count: 24_000))
        let told = expectation(forNotification: .projectSavedInBackground, object: nil) { $0.object as? UUID == song.id }
        let model = try openProject(song)
        model.close()
        XCTAssertTrue(ProjectViewModel.isSavingInBackground(song.id))
        await fulfillment(of: [told], timeout: 10)
        XCTAssertFalse(ProjectViewModel.isSavingInBackground(song.id))
        XCTAssertEqual(try audio(song, track: 0)[at: 10_000], 0.6)
        XCTAssertTrue(store.waitingTakes(project: song.id).isEmpty)
    }

    /// Opening the project again meanwhile waits for that save and shows it.
    func testOpeningAgainWaitsForTheSave() async throws {
        let song = try project([(1, 0.2)])
        try leaveTake(in: song, samples: [Float](repeating: 0.6, count: 96_000))
        let first = try openProject(song)
        first.close()
        let second = try openProject(song)
        XCTAssertTrue(second.isSaving)
        XCTAssertFalse(second.saveNow(), "it would write the project from before the take")
        await saved(second)
        XCTAssertEqual(second.duration, 2, accuracy: 0.001)
        XCTAssertNil(second.errorMessage)
        XCTAssertTrue(second.saveNow())
    }

    /// What's changed on screen in the meantime isn't lost when the saved
    /// version takes its place.
    func testChangesWhileWaitingForThatSaveAreKept() async throws {
        let song = try project([(1, 0.2)], lanes: 2)
        try leaveTake(in: song, samples: [Float](repeating: 0.6, count: 96_000))
        try openProject(song).close()
        let second = try openProject(song)
        XCTAssertTrue(second.isSaving)
        second.toggleMute(1)
        second.setVolume(0, 0.4)
        second.rename(track: 0, to: "Guitar")
        second.renameProject(to: "Later name")
        await saved(second)
        XCTAssertEqual(second.duration, 2, accuracy: 0.001, "with the take")
        XCTAssertTrue(second.saveNow())
        let onDisk = try store.load(id: song.id)
        XCTAssertEqual(onDisk.name, "Later name")
        XCTAssertEqual(onDisk.tracks[0].name, "Guitar")
        XCTAssertEqual(onDisk.tracks[0].volume, 0.4)
        XCTAssertTrue(onDisk.tracks[1].mute)
        XCTAssertEqual(onDisk.tracks[0].durationSeconds, 2, accuracy: 0.001)
    }

    /// A Simple project made a Full one in the meantime stays one: a track
    /// soloed there would otherwise have no Solo button to turn it off again.
    func testModeChangedWhileWaitingForThatSaveIsKept() async throws {
        var song = try project([(1, 0.2)], lanes: 2)
        song.mode = .simple
        try store.save(song)
        try leaveTake(in: song, samples: [Float](repeating: 0.6, count: 96_000))
        try openProject(song).close()
        let second = try openProject(song)
        XCTAssertTrue(second.isSimple)
        second.switchToFullMode()
        second.toggleSolo(0)
        await saved(second)
        XCTAssertFalse(second.isSimple)
        XCTAssertTrue(second.project.tracks[0].solo)
    }

    /// Leaving again before that save is done doesn't lose them either, and the
    /// last name given wins, wherever it was given.
    func testChangesLeftBehindBeforeThatSaveIsDoneAreKept() async throws {
        let song = try project([(1, 0.2)], lanes: 2)
        try leaveTake(in: song, samples: [Float](repeating: 0.6, count: 96_000))
        let told = expectation(forNotification: .projectSavedInBackground, object: nil) { $0.object as? UUID == song.id }
        try openProject(song).close()
        XCTAssertTrue(ProjectViewModel.isSavingInBackground(song.id))
        // Renamed from the list, twice.
        ProjectViewModel.hold(song.id) { $0.name = "First" }
        ProjectViewModel.hold(song.id) { $0.name = "Second" }
        XCTAssertEqual(ProjectViewModel.withHeldChanges(song).name, "Second", "the list shows it at once")

        let second = try openProject(song)
        XCTAssertEqual(second.project.name, "Second")
        second.renameProject(to: "Third")
        second.toggleMute(1)
        second.close()
        let third = try openProject(song)
        XCTAssertEqual(third.project.name, "Third")
        XCTAssertTrue(third.project.tracks[1].mute)
        third.setVolume(0, 0.4)
        third.close()
        await fulfillment(of: [told], timeout: 10)

        let onDisk = try store.load(id: song.id)
        XCTAssertEqual(onDisk.name, "Third")
        XCTAssertTrue(onDisk.tracks[1].mute)
        XCTAssertEqual(onDisk.tracks[0].volume, 0.4)
        XCTAssertEqual(onDisk.tracks[0].durationSeconds, 2, accuracy: 0.001, "with the take")
        XCTAssertEqual(ProjectViewModel.withHeldChanges(song).name, song.name, "nothing is held any more")
    }

    // MARK: Record over

    /// The line above the red button always says what it will do.
    func testCaptionSaysWhatRecordingWillDo() async throws {
        let song = try project([(3, 0.2)], lanes: 2)
        let model = try openProject(song)
        model.rename(track: 0, to: "Guitar")
        model.arm(1)
        XCTAssertEqual(model.recordCaption, "Records on Track 2")
        model.arm(0)
        model.seek(to: 0)
        XCTAssertEqual(model.recordCaption, "Replaces Guitar from 0:00")
        model.seek(to: 3)
        XCTAssertEqual(model.recordCaption, "Adds to Guitar from 0:03")
    }

    /// Quantized hits count where they're heard, as they do when a take
    /// replaces them.
    func testCaptionGoesByWhenHitsAreHeard() async throws {
        var song = try project([], lanes: 1)
        song.mode = .full
        song.tracks[0].kind = .drums
        song.tracks[0].drumHits = [DrumHit(time: 3.8, pad: 0)]
        song.tracks[0].quantize = QuantizeSettings(enabled: true, division: .quarter, bpm: 120)
        try store.save(song)
        let model = try openProject(song)
        await saved(model)
        model.seek(to: 3.9)
        XCTAssertTrue(model.recordCaption.hasPrefix("Replaces"), "heard at 4 s: \(model.recordCaption)")
        model.seek(to: 4.1)
        XCTAssertTrue(model.recordCaption.hasPrefix("Adds to"), model.recordCaption)
    }

    /// The first Record that would replace a part asks, once ever.
    func testRecordOverIsAskedOnlyOnce() async throws {
        let song = try project([(3, 0.2)])
        let model = try openProject(song)
        model.seek(to: 0)
        model.toggleRecord()
        let question = try XCTUnwrap(model.recordOverQuestion)
        XCTAssertEqual(question.trackIndex, 0)
        XCTAssertTrue(question.canAddTrack)
        XCTAssertFalse(model.isRecording || model.isStartingRecording, "waits for the answer")
        XCTAssertFalse(settings.firstTime(.recordOver), "won't ask again")
    }

    func testNewTrackIsNotOfferedWhenAllFourAreInUse() async throws {
        let song = try project([(1, 0.1), (1, 0.2), (1, 0.3), (1, 0.4)])
        let model = try openProject(song)
        model.seek(to: 0)
        model.toggleRecord()
        XCTAssertEqual(model.recordOverQuestion?.canAddTrack, false)
        model.recordOnNewTrack()
        XCTAssertTrue(model.errorMessage?.contains("All four tracks are in use") == true)
        XCTAssertFalse(model.isStartingRecording)
    }

    /// A second drum pass from the top replaces the first one, so it asks too.
    /// "New Track" is another drum track that sounds the same.
    func testRecordingOverDrumsAsksAndKeepsTheKit() async throws {
        var song = try project([(1, 0.2)], lanes: 2)
        song.mode = .full
        song.tracks[1].kind = .drums
        song.tracks[1].drumKit = .eightOhEight
        song.tracks[1].drumHits = [DrumHit(time: 0.2, pad: 0)]
        song.tracks[1].padSettings[2].tune = 3
        try store.save(song)
        let model = try openProject(song)
        await saved(model)
        model.arm(1)
        model.seek(to: 0.5)
        XCTAssertTrue(model.recordCaption.hasPrefix("Adds to"))
        model.seek(to: 0)
        XCTAssertTrue(model.recordCaption.hasPrefix("Replaces"))
        model.toggleRecord()
        let question = try XCTUnwrap(model.recordOverQuestion)
        XCTAssertEqual(question.trackIndex, 1)
        XCTAssertTrue(question.canAddTrack)
        model.recordOnNewTrack()
        XCTAssertEqual(model.project.visibleTrackCount, 3)
        XCTAssertEqual(model.armedTrack, 2)
        let new = model.project.tracks[2]
        XCTAssertTrue(new.isDrums && new.drumHits.isEmpty)
        XCTAssertEqual(new.drumKit, .eightOhEight)
        XCTAssertEqual(new.padSettings, model.project.tracks[1].padSettings)
        XCTAssertEqual(model.project.tracks[1].drumHits.count, 1, "the first pass stays")
    }

    /// A first drum take whose sound couldn't be made has no audio, but it's
    /// no empty track: "New Track" has to leave it alone.
    func testNewTrackKeepsADrumTakeThatHasNoAudioYet() async throws {
        var song = try project([(1, 0.2)], lanes: 2)
        song.mode = .full
        song.tracks[1].kind = .drums
        song.tracks[1].drumHits = [DrumHit(time: 0.2, pad: 0)]
        try store.save(song)
        // In the way of the file, so making it fails.
        let inTheWay = store.audioURL(project: song.id, track: 1).appendingPathComponent("x")
        try FileManager.default.createDirectory(at: inTheWay, withIntermediateDirectories: true)
        let model = try openProject(song)
        await saved(model)
        XCTAssertTrue(model.project.tracks[1].isEmpty && model.errorMessage != nil, "it couldn't be made")
        model.errorMessage = nil
        model.setKind(1, .audio)
        XCTAssertTrue(model.project.tracks[1].isDrums && !model.canSwitchKind(1), "that would hide the take")
        model.arm(1)
        model.seek(to: 0)
        model.toggleRecord()
        XCTAssertNotNil(model.recordOverQuestion)
        model.recordOnNewTrack()
        XCTAssertEqual(model.armedTrack, 2)
        XCTAssertEqual(model.project.visibleTrackCount, 3)
        XCTAssertEqual(model.project.tracks[1].drumHits.count, 1)
    }

    /// Looking at such a take in Mixing doesn't make it the track to record on.
    func testMixingDoesNotArmADrumTakeWithoutAudio() async throws {
        var song = try project([], lanes: 2)
        song.mode = .full
        song.tracks[0].kind = .drums
        song.tracks[0].drumHits = [DrumHit(time: 0.2, pad: 0)]
        try store.save(song)
        try FileManager.default.createDirectory(at: store.audioURL(project: song.id, track: 0).appendingPathComponent("x"), withIntermediateDirectories: true)
        let model = try openProject(song)
        await saved(model)
        XCTAssertTrue(model.project.tracks[0].isEmpty, "it couldn't be made")
        XCTAssertEqual(model.armedTrack, 1)
        model.mixMode = true
        model.mixPage = 0
        model.mixMode = false
        XCTAssertEqual(model.armedTrack, 1)
    }

    // MARK: A version from another device

    /// Opened but not touched: the other device's version takes its place.
    func testUntouchedProjectShowsTheOtherDevicesVersion() async throws {
        let song = try project([(1, 0.2)])
        let model = try openProject(song)
        model.seek(to: 0.5)
        XCTAssertTrue(model.canAcceptRemoteUpdate, "looking around is no edit")

        var other = try store.load(id: song.id)
        other.name = "Song, with vocal"
        try writeAudio([Float](repeating: 0.6, count: 96_000), to: store.audioURL(project: song.id, track: 1))
        other.tracks[1].audioFileName = ProjectStore.audioFileName(track: 1)
        other.visibleTrackCount = 2
        store.refreshDurations(&other)
        try store.save(other)
        model.remoteUpdateApplied()
        XCTAssertEqual(model.project.name, "Song, with vocal")
        XCTAssertEqual(model.duration, 2, accuracy: 0.001)
        XCTAssertFalse(model.peaks[1].isEmpty)
        XCTAssertFalse(model.canUndo)
        XCTAssertTrue(model.canAcceptRemoteUpdate, "still untouched")
    }

    /// Edited here: nothing is replaced without asking.
    func testEditedProjectAsksWhichVersionToKeep() async throws {
        let song = try project([(1, 0.2)])
        let model = try openProject(song)
        model.toggleMute(0)
        XCTAssertFalse(model.canAcceptRemoteUpdate)
        model.remoteUpdateWaiting()
        await wait { model.newerVersionWaiting }
        XCTAssertTrue(model.newerVersionWaiting)
        XCTAssertTrue(model.project.tracks[0].mute)
    }

    func testNoUpdateWhileATakeIsBeingSaved() async throws {
        let song = try project([(1, 0.2)])
        try leaveTake(in: song, samples: [Float](repeating: 0.6, count: 24_000))
        let model = try openProject(song)
        XCTAssertFalse(model.canAcceptRemoteUpdate)
        await saved(model)
    }
}

private extension [Float] {
    /// Not a number if the audio is too short, so the test fails instead of crashing.
    subscript(at frame: Int) -> Float { indices.contains(frame) ? self[frame] : .nan }
}
