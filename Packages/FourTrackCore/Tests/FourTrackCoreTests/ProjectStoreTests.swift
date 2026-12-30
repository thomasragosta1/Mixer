import XCTest
@testable import FourTrackCore

final class ProjectStoreTests: XCTestCase {
    var dir: URL!
    var store: ProjectStore!

    override func setUpWithError() throws {
        dir = try makeTempDir()
        store = try ProjectStore(rootURL: dir.appendingPathComponent("Projects"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testNewProjectHasFourDefaultTracks() throws {
        let p = try store.create()
        XCTAssertEqual(p.tracks.count, 4)
        XCTAssertEqual(p.tracks.map(\.name), ["Track 1", "Track 2", "Track 3", "Track 4"])
        XCTAssertEqual(p.tracks.map(\.index), [0, 1, 2, 3])
        XCTAssertTrue(p.tracks.allSatisfy { $0.isEmpty && $0.volume == 0.75 && $0.cleanup == 0 && $0.compressor == 0 })
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.metadataURL(for: p.id).path))
    }

    func testSaveAndLoadRoundTrip() throws {
        var p = try store.create(name: "Song", now: Date(timeIntervalSince1970: 1_700_000_000))
        p.tracks[2].name = "Vocal"
        p.tracks[2].eqHigh = 0.4
        p.tracks[1].mute = true
        p.tracks[3].devOverrides = DevParams(compressor: MacroCurves.compressor(0.9), inputGainDB: 6)
        p.playheadSeconds = 12.5
        p.metronome.bpm = 92
        try store.save(p)
        let loaded = try store.load(id: p.id)
        XCTAssertEqual(loaded, p)
    }

    func testListIsNewestFirstAndSkipsJunk() throws {
        let a = try store.create(name: "A", now: Date(timeIntervalSince1970: 1_000))
        let b = try store.create(name: "B", now: Date(timeIntervalSince1970: 2_000))
        try FileManager.default.createDirectory(at: store.rootURL.appendingPathComponent("not-a-project"), withIntermediateDirectories: true)
        let broken = UUID()
        try FileManager.default.createDirectory(at: store.directory(for: broken), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: store.metadataURL(for: broken))
        XCTAssertEqual(store.loadAll().map(\.id), [b.id, a.id])
        // Unreadable projects are skipped, never deleted.
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.metadataURL(for: broken).path))
    }

    func testDeleteRemovesFolder() throws {
        let p = try store.create()
        try writeCAF([1], to: store.audioURL(project: p.id, track: 0))
        try store.delete(id: p.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory(for: p.id).path))
        XCTAssertEqual(store.loadAll(), [])
    }

    func testDefaultNamesIncrement() throws {
        XCTAssertEqual(try store.create().name, "New Project")
        XCTAssertEqual(try store.create().name, "New Project 2")
        XCTAssertEqual(try store.create().name, "New Project 3")
    }

    func testDecodingAlwaysYieldsFourTracks() throws {
        let id = UUID()
        let json = """
        {"id":"\(id.uuidString)","name":"Old","createdAt":1735689600,
         "tracks":[{"index":2,"name":"Only"},{"index":7,"name":"Bogus"}]}
        """
        try FileManager.default.createDirectory(at: store.directory(for: id), withIntermediateDirectories: true)
        try Data(json.utf8).write(to: store.metadataURL(for: id))
        let p = try store.load(id: id)
        XCTAssertEqual(p.tracks.count, 4)
        XCTAssertEqual(p.tracks[2].name, "Only")
        XCTAssertEqual(p.tracks[0].name, "Track 1")
        XCTAssertEqual(p.tracks[2].volume, 0.75)
        XCTAssertEqual(p.masterVolume, 0.75)
    }

    func testRefreshDurationsUsesLongestTrack() throws {
        var p = try store.create()
        try writeCAF(Array(repeating: 0, count: 48_000), to: store.audioURL(project: p.id, track: 0))
        try writeCAF(Array(repeating: 0, count: 96_000), to: store.audioURL(project: p.id, track: 3))
        p.tracks[0].audioFileName = ProjectStore.audioFileName(track: 0)
        p.tracks[3].audioFileName = ProjectStore.audioFileName(track: 3)
        store.refreshDurations(&p)
        XCTAssertEqual(p.tracks[0].durationSeconds, 1, accuracy: 1e-9)
        XCTAssertEqual(p.tracks[3].durationSeconds, 2, accuracy: 1e-9)
        XCTAssertEqual(p.durationSeconds, 2, accuracy: 1e-9)
    }

    func testPendingRecordingRecovery() throws {
        let p = try store.create()
        XCTAssertNil(store.pendingRecording(project: p.id))
        let pending = PendingRecording(trackIndex: 1, insertFrame: 4_800, skipFrames: 0, inputGainDB: 0, route: .wired)
        try store.savePendingRecording(pending, project: p.id)
        // Marker alone (no audio captured) is not recoverable.
        XCTAssertNil(store.pendingRecording(project: p.id))
        try writeCAF([0.1, 0.2], to: store.recordingTempURL(project: p.id))
        XCTAssertEqual(store.pendingRecording(project: p.id), pending)
        store.clearPendingRecording(project: p.id)
        XCTAssertNil(store.pendingRecording(project: p.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.recordingTempURL(project: p.id).path))
    }

    /// What the speaker played goes wherever the recording goes.
    func testFilesOfATakeStayTogether() throws {
        let p = try store.create()
        let take = store.waitingTake(project: p.id, take: UUID())
        var marker = PendingRecording(trackIndex: 0, insertFrame: 0, skipFrames: 0, inputGainDB: 0, route: .speaker, take: take.take)
        marker.playedFrom = -120
        func write() throws {
            try store.savePendingRecording(marker, project: p.id)
            try writeCAF([0.1], to: take.playedURL)
            try writeCAF([0.1], to: take.dryURL)
        }
        func names() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: store.directory(for: p.id).path).filter { $0.hasPrefix(".") }.sorted()
        }
        try write()
        XCTAssertFalse(store.holdsAudio(project: p.id), "worth nothing without the recording")
        store.cleanTemporaryFiles(project: p.id, olderThan: 0)
        XCTAssertEqual(try names(), [])

        try write()
        try writeCAF([0.1, 0.2], to: take.url)
        store.cleanTemporaryFiles(project: p.id, olderThan: 0)
        XCTAssertEqual(try names().count, 4)
        XCTAssertEqual(store.waitingTakes(project: p.id).map(\.url), [take.url])
        XCTAssertEqual(store.waitingTakes(project: p.id).first?.marker, marker)

        XCTAssertTrue(store.setAside(take, project: p.id))
        let kept = try XCTUnwrap(store.waitingTakes(project: p.id).first)
        XCTAssertTrue(kept.isSetAside)
        XCTAssertEqual(kept.marker?.playedFrom, -120)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.playedURL.path))
        XCTAssertEqual(try names().count, 3, "half a result is of no use")
        store.clear(kept, project: p.id)
        XCTAssertEqual(try names(), [])
    }

    /// A take left behind by an earlier version has no playback to take out.
    func testMarkerFromAnEarlierVersion() throws {
        let old = #"{"trackIndex":1,"insertFrame":48,"skipFrames":0,"inputGainDB":0,"route":"speaker"}"#
        let marker = try JSONDecoder().decode(PendingRecording.self, from: Data(old.utf8))
        XCTAssertNil(marker.playedFrom)
        XCTAssertNil(marker.removals)
    }

    func testCleanTemporaryFiles() throws {
        let p = try store.create()
        let junk = store.directory(for: p.id).appendingPathComponent(".track1.caf.splice-123")
        try Data([1]).write(to: junk)
        store.cleanTemporaryFiles(project: p.id, olderThan: 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: junk.path))
    }

    func testBinKeepsProjectsUntilPermanentDelete() throws {
        let a = try store.create(name: "A", now: Date(timeIntervalSince1970: 1_000))
        let b = try store.create(name: "B", now: Date(timeIntervalSince1970: 2_000))
        try writeCAF([1], to: store.audioURL(project: a.id, track: 0))

        try store.moveToBin(id: a.id, now: Date(timeIntervalSince1970: 5_000))
        XCTAssertEqual(store.loadAll().map(\.id), [b.id])
        XCTAssertEqual(store.loadBin().map(\.id), [a.id])
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.audioURL(project: a.id, track: 0).path))

        try store.restore(id: a.id)
        XCTAssertEqual(store.loadAll().map(\.id), [b.id, a.id])
        XCTAssertEqual(store.loadBin(), [])

        try store.moveToBin(id: a.id)
        try store.delete(id: a.id)
        XCTAssertEqual(store.loadBin(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory(for: a.id).path))
    }

    func testLaneOrder() throws {
        var p = Project(name: "x")
        p.visibleTrackCount = 3
        XCTAssertEqual(p.visibleLanes, [0, 1, 2])
        p.moveLanes(fromOffsets: [2], toOffset: 0)
        XCTAssertEqual(p.visibleLanes, [2, 0, 1])
        XCTAssertEqual(p.laneOrder, [2, 0, 1, 3])
        p.moveLanes(fromOffsets: [0], toOffset: 3)
        XCTAssertEqual(p.laneOrder, [0, 1, 2, 3])
        // Corrupt orders are repaired.
        p.laneOrder = [3, 3, 9]
        p.normalizeTracks()
        XCTAssertEqual(p.laneOrder, [3, 0, 1, 2])
        // A recorded track is never hidden, wherever it sits.
        var q = Project(name: "y")
        q.laneOrder = [1, 2, 3, 0]
        q.tracks[0].audioFileName = "track1.caf"
        q.visibleTrackCount = 1
        q.normalizeTracks()
        XCTAssertEqual(q.visibleTrackCount, 4)
        // Round trip.
        let data = try JSONEncoder().encode(p)
        XCTAssertEqual(try JSONDecoder().decode(Project.self, from: data).laneOrder, p.laneOrder)
    }

    func testVisibleTrackCount() throws {
        var p = try store.create()
        XCTAssertEqual(p.visibleTrackCount, 1)
        p.visibleTrackCount = 3
        try store.save(p)
        XCTAssertEqual(try store.load(id: p.id).visibleTrackCount, 3)

        // Older projects without the field show every lane that has audio.
        var old = Project(name: "Old")
        old.tracks[2].audioFileName = "track3.caf"
        old.visibleTrackCount = 1
        old.normalizeTracks()
        XCTAssertEqual(old.visibleTrackCount, 3)
        old.visibleTrackCount = 9
        old.normalizeTracks()
        XCTAssertEqual(old.visibleTrackCount, 4)
    }

    func testSoloAndMuteAudibility() {
        var p = Project(name: "x")
        XCTAssertTrue((0..<4).allSatisfy { p.isAudible($0) })
        p.tracks[1].mute = true
        XCTAssertFalse(p.isAudible(1))
        p.tracks[2].solo = true
        XCTAssertEqual((0..<4).map { p.isAudible($0) }, [false, false, true, false])
        p.tracks[1].solo = true // muted beats solo
        XCTAssertEqual((0..<4).map { p.isAudible($0) }, [false, false, true, false])
    }

    /// Writes project.json for `p` after changing the raw JSON.
    private func rewrite(_ p: Project, _ change: (inout [String: Any]) -> Void) throws {
        let url = store.metadataURL(for: p.id)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        change(&json)
        try JSONSerialization.data(withJSONObject: json).write(to: url)
    }

    /// A newer version's file opened by an older one: an unknown setting
    /// falls back instead of making the project disappear.
    func testUnknownSettingsFallBack() throws {
        var p = try store.create(name: "From the future")
        p.tracks[0].lastRecordedRoute = .wired
        p.tracks[0].devOverrides = DevParams(reverb: ReverbParams(preset: .plate, wetDryMix: 10))
        try store.save(p)
        try rewrite(p) { json in
            var tracks = json["tracks"] as! [[String: Any]]
            tracks[0]["lastRecordedRoute"] = "neuralLink"
            tracks[0]["devOverrides"] = ["reverb": ["preset": "moon", "wetDryMix": 3]]
            json["tracks"] = tracks
            json["metronome"] = "groovy"
        }
        let loaded = try XCTUnwrap(store.loadAll().first)
        XCTAssertEqual(loaded.name, "From the future")
        XCTAssertNil(loaded.tracks[0].lastRecordedRoute)
        XCTAssertNil(loaded.tracks[0].devOverrides)
        XCTAssertEqual(loaded.metronome, MetronomeSettings())
    }

    /// One deleted track this version can't read doesn't take the project
    /// with it, and isn't lost when the project is saved here.
    func testUnknownDeletedTrackIsKept() throws {
        var p = try store.create(name: "Song")
        p.deletedTracks = [DeletedTrack(track: Track(index: 1, name: "Old take"), deletedAt: Date(timeIntervalSince1970: 1_700_000_000))]
        try store.save(p)
        let strange: [String: Any] = [
            "id": UUID().uuidString, "deletedAt": 1_700_000_001.5, "isNew": true, "note": NSNull(),
            "track": ["index": 2, "name": "Synth", "kind": "synth", "notes": [1, 2.5, "x"]] as [String: Any],
        ]
        try rewrite(p) { $0["deletedTracks"] = ($0["deletedTracks"] as! [Any]) + [strange] }

        var loaded = try XCTUnwrap(store.loadAll().first)
        XCTAssertEqual(loaded.deletedTracks.map(\.track.name), ["Old take"])
        loaded.name = "Song 2"
        try store.save(loaded)
        XCTAssertEqual(try store.load(id: p.id), loaded)

        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.metadataURL(for: p.id))) as? [String: Any])
        let bin = try XCTUnwrap(json["deletedTracks"] as? [[String: Any]])
        XCTAssertEqual(bin.count, 2)
        XCTAssertEqual(NSDictionary(dictionary: bin[1]), NSDictionary(dictionary: strange))
    }

    /// Clocks differ between devices: an edit made here is always newer than
    /// the version it was made on.
    func testBinningAndRestoringNeverGoBackInTime() throws {
        var p = try store.create()
        p.updatedAt = Date().addingTimeInterval(3_600)
        try store.save(p)
        try store.moveToBin(id: p.id)
        let binned = try store.load(id: p.id).updatedAt
        XCTAssertGreaterThan(binned, p.updatedAt)
        try store.restore(id: p.id)
        XCTAssertGreaterThan(try store.load(id: p.id).updatedAt, binned)
    }

    /// A damaged header is refused, not crashed on (or read as endless).
    func testDamagedAudioHeaders() throws {
        let url = dir.appendingPathComponent("damaged.caf")
        // Offsets in the file: "caff" header 8, "desc" chunk header 12, then the format.
        func damage(_ change: (inout Data) -> Void) throws {
            try writeCAF([0.1, 0.2], to: url)
            var data = try Data(contentsOf: url)
            change(&data)
            try data.write(to: url)
        }
        try damage { $0.replaceSubrange(44..<52, with: Data(repeating: 0xFF, count: 8)) } // channels and bits
        XCTAssertThrowsError(try CAFReader(url: url))
        for rate in [0.0, -48_000, .infinity, .nan, 1e-300] {
            try damage { data in
                withUnsafeBytes(of: rate.bitPattern.bigEndian) { data.replaceSubrange(20..<28, with: $0) }
            }
            XCTAssertThrowsError(try CAFReader(url: url), "sample rate \(rate)")
        }
        // A track with such a file still leaves a project that saves.
        var p = try store.create()
        try FileManager.default.copyItem(at: url, to: store.audioURL(project: p.id, track: 0))
        p.tracks[0].audioFileName = ProjectStore.audioFileName(track: 0)
        store.refreshDurations(&p)
        XCTAssertEqual(p.durationSeconds, 0)
        XCTAssertNoThrow(try store.save(p))
    }

    func testLatencySettings() throws {
        var s = LatencySettings()
        XCTAssertEqual(s.compensation(for: .wired, estimate: 0.012), 0.012, accuracy: 1e-12)
        s.measured[.wired] = 0.010
        s.manualOffsetMs[.wired] = 2
        XCTAssertEqual(s.compensation(for: .wired, estimate: 0.5), 0.012, accuracy: 1e-12)
        s.manualOffsetMs[.speaker] = -100
        XCTAssertEqual(s.compensation(for: .speaker, estimate: 0.02), 0)
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(LatencySettings.self, from: data), s)
        XCTAssertEqual(LatencyModel.estimate(inputLatency: 0.002, outputLatency: 0.003, ioBufferDuration: 0.005), 0.015, accuracy: 1e-12)
    }
}

final class ProjectModeTests: XCTestCase {
    func testNewProjectsDefaultToSimpleOldOnesFull() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try ProjectStore(rootURL: dir)
        XCTAssertEqual(try store.create().mode, .simple, "Simple is the default")
        XCTAssertEqual(try store.create(mode: .full).mode, .full)
        let old = try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(Project(name: "Old")).withoutKey("mode"))
        XCTAssertEqual(old.mode, .full)
    }

    func testResetMakesProjectSimpleSafe() {
        var p = Project(name: "P", mode: .full)
        p.tracks[0].mute = true
        p.tracks[0].eqLow = 0.4
        p.tracks[0].cleanup = 0.6
        p.tracks[0].volume = 0.5
        p.metronome.mode = .on
        p.tracks[1].kind = .drums
        p.tracks[1].name = "Drums"
        p.visibleTrackCount = 2
        XCTAssertTrue(p.usesFullModeFeatures)
        XCTAssertTrue(p.drumTracksWithTakes.isEmpty, "an empty drum track has no takes")
        p.resetFullModeFeatures()
        XCTAssertFalse(p.usesFullModeFeatures)
        XCTAssertEqual(p.tracks[0].cleanup, 0.6, "Clean Up stays")
        XCTAssertEqual(p.tracks[0].volume, 0.5, "volume stays")
        XCTAssertEqual(p.tracks[1].kind, .audio, "empty drum track becomes audio")
        XCTAssertEqual(p.tracks[1].name, "Track 2")
    }

    func testFullFeatureDetection() {
        var p = Project(name: "P", mode: .full)
        XCTAssertFalse(p.usesFullModeFeatures)
        p.tracks[0].cleanup = 0.6        // Clean Up is part of Simple mode
        p.tracks[0].volume = 0.4         // and so is volume
        XCTAssertFalse(p.usesFullModeFeatures)
        for change in [{ (q: inout Project) in q.tracks[0].mute = true },
                       { $0.tracks[2].eqLow = 0.2 },
                       { $0.metronome.mode = .visual },
                       { $0.tracks[1].kind = .drums }] {
            var q = p
            change(&q)
            XCTAssertTrue(q.usesFullModeFeatures)
        }
    }

    func testDrumTakesAndMigration() {
        var p = Project(name: "P", mode: .simple)
        p.visibleTrackCount = 2
        p.tracks[1].kind = .drums
        p.tracks[1].name = "Drums"
        var empty = p
        empty.migrateSimpleMode()
        XCTAssertEqual(empty.mode, .simple)
        XCTAssertEqual(empty.tracks[1].kind, .audio)

        p.tracks[1].drumHits = [DrumHit(time: 0.5, pad: 0, velocity: 0.9)]
        XCTAssertEqual(p.drumTracksWithTakes, [1])
        p.migrateSimpleMode()
        XCTAssertEqual(p.mode, .full, "a Simple project with drum takes keeps them by becoming Full")
        XCTAssertEqual(p.tracks[1].kind, .drums)
    }
}

private extension Data {
    func withoutKey(_ key: String) -> Data {
        var obj = try! JSONSerialization.jsonObject(with: self) as! [String: Any]
        obj.removeValue(forKey: key)
        return try! JSONSerialization.data(withJSONObject: obj)
    }
}
