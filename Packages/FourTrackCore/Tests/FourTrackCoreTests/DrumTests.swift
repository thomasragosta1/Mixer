import XCTest
@testable import FourTrackCore

final class DrumTests: XCTestCase {
    override class func setUp() {
        super.setUp()
        // The samples live in the app's resources: <repo>/FourTrack/Resources/Drums.
        DrumSamples.directory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("FourTrack/Resources/Drums")
    }

    func testMissingSamplesFallBackToSynthesis() {
        let saved = DrumSamples.directory
        DrumSamples.directory = URL(fileURLWithPath: "/nonexistent")
        defer { DrumSamples.directory = saved }
        XCTAssertGreaterThan(DrumKit.studio.sample(pad: 0).count, 1_000)
    }
    func testEveryPadOfEveryKitRendersCleanly() {
        for kit in DrumKit.allCases {
            XCTAssertEqual(kit.padNames.count, DrumKit.padCount)
            for pad in 0..<DrumKit.padCount {
              for variant in 0..<kit.variantCount {
                // The source sample (balancing then sets its level in the kit).
                let s = kit.rawSample(pad: pad, variant: variant, sampleRate: 48_000)
                XCTAssertGreaterThan(s.count, 1_000, "\(kit) pad \(pad) too short")
                XCTAssertLessThan(s.count, 48_000 * 4, "\(kit) pad \(pad) too long")
                let peak = s.map { abs($0) }.max() ?? 0
                XCTAssertEqual(peak, 0.89, accuracy: 0.001, "\(kit) pad \(pad) not normalized")
                XCTAssertFalse(s.contains { $0.isNaN || $0.isInfinite })
                XCTAssertLessThan(abs(s.last ?? 1), 0.01, "\(kit) pad \(pad) ends with a click")
                // Pads must speak immediately: loud within the first 5 ms.
                let attack = s.prefix(240).map { abs($0) }.max() ?? 0
                XCTAssertGreaterThan(attack, 0.1, "\(kit) pad \(pad) v\(variant) attack is late")
              }
            }
        }
    }

    func testPadLayoutUsesEveryPadOnceWithGrooveOnTheBottomRow() {
        for kit in DrumKit.allCases {
            let flat = kit.padLayout.flatMap { $0 }
            XCTAssertEqual(flat.sorted(), Array(0..<DrumKit.padCount), "\(kit)")
            XCTAssertEqual(kit.padLayout.count, 2)
            let bottom = kit.padLayout[1]
            XCTAssertEqual(kit.family(of: bottom[0]), .kick, "\(kit) kick bottom-left")
            XCTAssertEqual(kit.family(of: bottom[1]), .snare, "\(kit) snare next to kick")
        }
    }

    func testStudioSounds() {
        // Existing tracks keep the original Studio kit; it is now the "Roomy" sound.
        XCTAssertEqual(DrumKit(rawValue: "studio"), .studio)
        XCTAssertEqual(DrumKit.studio.displayName, "Studio · Roomy")
        XCTAssertEqual(DrumKit.studioTight.displayName, "Studio · Tight")
        XCTAssertEqual(DrumKit.eightOhEight.displayName, "808")
        XCTAssertEqual(Track(index: 0).drumKit, .studioTight)
        // Picking "Studio" keeps the current Studio sound, or starts on Tight.
        XCTAssertEqual(DrumKit.studio.choosing(.studio), .studio)
        XCTAssertEqual(DrumKit.eightOhEight.choosing(.studio), .studioTight)
        XCTAssertEqual(DrumKit.studioTight.choosing(.handPercussion), .handPercussion)
        XCTAssertEqual(Set(DrumKit.menuOrder), Set(DrumKit.allCases))
        XCTAssertEqual(DrumKit.studioTight.choice, .studio)
        // Tight really is tighter: every drum (not cymbal) pad is shorter than its Roomy twin.
        for pad in [0, 1, 2, 4, 5] {
            XCTAssertLessThan(DrumKit.studioTight.sample(pad: pad).count, DrumKit.studio.sample(pad: pad).count, "pad \(pad)")
        }
        // A kit this version doesn't know decodes to the default instead of failing the project.
        let json = #"{"index":1,"kind":"drums","drumKit":"someFutureKit"}"#
        XCTAssertEqual(try JSONDecoder().decode(Track.self, from: Data(json.utf8)).drumKit, .studioTight)
    }

    func testKitsSoundDifferent() {
        // Same pad slot across kits must not be near-identical.
        for pad in 0..<DrumKit.padCount {
            let a = DrumKit.studio.sample(pad: pad)
            let b = DrumKit.eightOhEight.sample(pad: pad)
            let c = DrumKit.handPercussion.sample(pad: pad)
            XCTAssertLessThan(abs(correlation(a, b)), 0.9, "pad \(pad) studio vs 808")
            XCTAssertLessThan(abs(correlation(a, c)), 0.9, "pad \(pad) studio vs hand")
            XCTAssertLessThan(abs(correlation(b, c)), 0.9, "pad \(pad) 808 vs hand")
        }
    }

    func testSampledKitsLoadRealSamplesAndAlternateTakes() {
        for kit in [DrumKit.studio, .studioTight, .handPercussion] {
            XCTAssertNotNil(DrumSamples.load(kit: kit, pad: 0, variant: 0, sampleRate: 48_000), "\(kit) samples missing from bundle")
            for pad in 0..<DrumKit.padCount {
                let a = kit.sample(pad: pad, variant: 0)
                let b = kit.sample(pad: pad, variant: 1)
                XCTAssertNotEqual(a, b, "\(kit) pad \(pad) takes identical")
            }
        }
        // Two quick kicks render two different takes.
        let out = DrumRenderer.render([DrumHit(time: 0, pad: 0, velocity: 1), DrumHit(time: 1, pad: 0, velocity: 1)], kit: .studio)
        XCTAssertNotEqual(Array(out[0..<4_800]), Array(out[48_000..<52_800]))
        // Resampled renders keep their length ratio.
        let r = DrumKit.studio.sample(pad: 0, sampleRate: 44_100)
        XCTAssertEqual(Double(r.count), Double(DrumKit.studio.sample(pad: 0).count) * 44_100 / 48_000, accuracy: 2)
    }

    func testRenderPlacesHitsAtTheirTimes() {
        let hits = [DrumHit(time: 0.5, pad: 0, velocity: 1), DrumHit(time: 1.0, pad: 1, velocity: 1)]
        let out = DrumRenderer.render(hits, kit: .studio)
        XCTAssertTrue(out[0..<23_990].allSatisfy { $0 == 0 })
        XCTAssertGreaterThan(out[24_000..<24_480].map { abs($0) }.max()!, 0.1)
        XCTAssertGreaterThan(out.count, 48_000)
        XCTAssertLessThanOrEqual(out.map { abs($0) }.max()!, 1)
    }

    func testDensePatternNeverClips() {
        let hits = (0..<200).map { DrumHit(time: Double($0) * 0.01, pad: $0 % 8, velocity: 1) }
        let out = DrumRenderer.render(hits, kit: .eightOhEight)
        XCTAssertLessThanOrEqual(out.map { abs($0) }.max()!, 1.0)
    }

    func testOverwriteReplacesOnlyTheRegion() {
        let old = [0.5, 1.5, 2.5, 3.5].map { DrumHit(time: $0, pad: 0) }
        let new = [DrumHit(time: 2.0, pad: 3)]
        let merged = DrumRenderer.overwrite(old, from: 1.0, to: 3.0, with: new)
        XCTAssertEqual(merged.map(\.time), [0.5, 2.0, 3.5])
        XCTAssertEqual(merged.map(\.pad), [0, 3, 0])
    }

    /// With quantize on, what's replaced goes by where hits are heard: an old
    /// hit heard on the first replaced beat goes, one heard after the end stays.
    func testOverwriteGoesByWhereQuantizedHitsAreHeard() {
        let q = QuantizeSettings(enabled: true, division: .sixteenth, bpm: 120)
        // Heard at 2.0, 3.0, 4.0 and 4.125. All but the last were played a little early.
        let old = [1.97, 2.99, 3.98, 4.13].map { DrumHit(time: $0, pad: 0) }
        let new = [DrumHit(time: 2.51, pad: 3)]
        XCTAssertEqual(DrumRenderer.overwrite(old, from: 2, to: 3.99, with: new, quantize: q).map(\.time), [2.51, 3.98, 4.13])
        // At half strength the first one is heard at 1.985, before the take.
        var half = q
        half.strength = 0.5
        XCTAssertEqual(DrumRenderer.overwrite(old, from: 2, to: 3.98, with: new, quantize: half).map(\.time), [1.97, 2.51, 3.98, 4.13])
        // Hits that sound as one keep both played times.
        let flam = [1.0, 1.01].map { DrumHit(time: $0, pad: 1) }
        XCTAssertEqual(DrumRenderer.overwrite(flam, from: 2, to: 3, with: [], quantize: q), flam)
    }

    /// Rounding mustn't put a hit that sounds exactly on the edge on the wrong side.
    func testOverwriteEdgesOnTheGridAtAnyTempo() {
        for bpm in stride(from: 61.0, through: 199, by: 7) {
            let q = QuantizeSettings(enabled: true, division: .sixteenth, bpm: bpm)
            for slot in 8..<40 {
                let line = Double(slot) * q.gridSeconds
                for played in [line - 0.02, line - 0.007, line + 0.013] {
                    let hit = DrumHit(time: played, pad: 0)
                    XCTAssertEqual(DrumRenderer.overwrite([hit], from: line, to: line + 1, with: [], quantize: q), [], "\(bpm) \(slot)")
                    XCTAssertEqual(DrumRenderer.overwrite([hit], from: line - 1, to: line, with: [], quantize: q), [hit], "\(bpm) \(slot)")
                }
            }
        }
    }

    // MARK: Names

    func testDrumTracksAreNumbered() {
        var p = Project(name: "Song")
        XCTAssertEqual(p.nextDrumTrackName(), "Drums")
        p.tracks[2].name = "Drums"
        XCTAssertEqual(p.nextDrumTrackName(), "Drums 2")
        p.tracks[0].name = "Drums 2"
        XCTAssertEqual(p.nextDrumTrackName(), "Drums 3")
        for (name, isDefault) in [("Drums", true), ("Drums 2", true), ("Drums 12", true), ("Drums loud", false), ("Drumset", false), ("Track 1", false)] {
            XCTAssertEqual(Track(index: 0, name: name).hasDefaultDrumName, isDefault, name)
        }
    }

    // MARK: Takes that were cut short

    private func drumProject(_ hits: [Double]) -> Project {
        var p = Project(name: "Song")
        p.tracks[1].kind = .drums
        p.tracks[1].drumHits = hits.map { DrumHit(time: $0, pad: 0) }
        return p
    }

    func testCutShortDrumTakeIsKeptOnDiskAndNeverSyncs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("drumtake-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ProjectStore(rootURL: root)
        let project = try store.create(name: "Song")
        XCTAssertEqual(store.waitingDrumTakes(project: project.id), [])

        var take = DrumTakeInProgress(on: project.tracks[1], from: 1.0 / 3)
        take.update(hits: [DrumHit(time: 0.1 + 0.2, pad: 2)], until: 1)
        try store.saveDrumTake(take, project: project.id)
        take.update(hits: take.hits + [DrumHit(time: 4.0 / 3, pad: 5)], until: 2.5)
        try store.saveDrumTake(take, project: project.id)

        // Opening a project tidies up temp files; this isn't one.
        store.cleanTemporaryFiles(project: project.id, olderThan: 0)
        XCTAssertEqual(store.waitingDrumTakes(project: project.id), [take], "read back exactly, last version only")
        XCTAssertTrue(store.syncableFiles(in: project.id).isEmpty)
        store.clearDrumTake(take.id, project: project.id)
        XCTAssertEqual(store.waitingDrumTakes(project: project.id), [])
    }

    func testWhereACutShortDrumTakeGoes() {
        var project = drumProject([1, 2])
        var take = DrumTakeInProgress(on: project.tracks[1], from: 1.5)
        XCTAssertEqual(take.place(in: project), .nothingToDo, "nothing was played")
        take.update(hits: [DrumHit(time: 1.6, pad: 4)], until: 3)
        XCTAssertEqual(take.place(in: project), .itsTrack)
        // Mute, volume and so on don't matter.
        project.tracks[1].mute = true
        XCTAssertEqual(take.place(in: project), .itsTrack)

        // It had been saved, and the app was killed before the copy was removed.
        var saved = project
        saved.tracks[1].drumHits = DrumRenderer.overwrite(project.tracks[1].drumHits, from: 1.5, to: 3, with: take.hits)
        XCTAssertEqual(take.place(in: saved), .nothingToDo)

        // Other hits arrived from another device, or the track is something else now.
        XCTAssertEqual(take.place(in: drumProject([1, 2, 5])), .newTrack)
        project.tracks[1].kind = .audio
        XCTAssertEqual(take.place(in: project), .newTrack)
    }

    func testWriteAndEmpty() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("track2.caf")
        let frames = try DrumRenderer.write([DrumHit(time: 0.1, pad: 2)], kit: .handPercussion, to: url)
        XCTAssertEqual(try CAFReader(url: url).frameCount, Int64(frames))
        XCTAssertEqual(DrumRenderer.render([], kit: .studio), [])
    }

    func testTrackDrumFieldsRoundTrip() throws {
        var t = Track(index: 1)
        XCTAssertEqual(t.kind, .audio)
        t.kind = .drums
        t.drumKit = .eightOhEight
        t.drumHits = [DrumHit(time: 1.25, pad: 4, velocity: 0.7)]
        let back = try JSONDecoder().decode(Track.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back, t)
        // Old projects decode as audio tracks.
        let old = try JSONDecoder().decode(Track.self, from: Data(#"{"index":0}"#.utf8))
        XCTAssertEqual(old.kind, .audio)
        XCTAssertEqual(old.drumHits, [])
    }

    private func correlation(_ a: [Float], _ b: [Float]) -> Float {
        let n = min(a.count, b.count)
        var ab: Float = 0, aa: Float = 0, bb: Float = 0
        for i in 0..<n { ab += a[i] * b[i]; aa += a[i] * a[i]; bb += b[i] * b[i] }
        return aa > 0 && bb > 0 ? ab / (aa.squareRoot() * bb.squareRoot()) : 0
    }

    /// Hammering the 808 kick must sound like one kick re-struck, not a stack
    /// of sine tails adding up into distortion.
    func testRepeatedKickIsChokedNotStacked() {
        let kit = DrumKit.eightOhEight
        let single = DrumRenderer.render([DrumHit(time: 0, pad: 0, velocity: 1)], kit: kit)
        let singlePeak = single.map(abs).max() ?? 0
        let hits = (0..<12).map { DrumHit(time: Double($0) * 0.09, pad: 0, velocity: 1) }
        let many = DrumRenderer.render(hits, kit: kit)
        let manyPeak = many.map(abs).max() ?? 0
        XCTAssertLessThanOrEqual(manyPeak, singlePeak * 1.001, "re-hits must not pile up")
        // The last hit rings out fully; the earlier ones are cut at the next hit.
        XCTAssertEqual(many.count, Int((11 * 0.09 * 48_000).rounded()) + single.count, accuracy: 2)
        // Every kick before the last is silent at the moment the next one starts.
        for k in 1..<12 {
            let start = Int((Double(k) * 0.09 * 48_000).rounded())
            XCTAssertEqual(many[start - 1], 0, accuracy: 0.02, "kick \(k) still ringing when the next starts")
        }
    }

    /// Closed hat chokes the open hat, like a real hi-hat; other drums overlap.
    func testHiHatsChokeEachOtherButDrumsOverlap() {
        let kit = DrumKit.studioTight
        XCTAssertEqual(DrumVoicing.chokeGroup(kit: kit, pad: 2), DrumVoicing.chokeGroup(kit: kit, pad: 3))
        XCTAssertNotEqual(DrumVoicing.chokeGroup(kit: kit, pad: 0), DrumVoicing.chokeGroup(kit: kit, pad: 1))
        let open = DrumRenderer.render([DrumHit(time: 0, pad: 3)], kit: kit)
        let choked = DrumRenderer.render([DrumHit(time: 0, pad: 3), DrumHit(time: 0.1, pad: 2)], kit: kit)
        let closedAlone = DrumRenderer.render([DrumHit(time: 0.1, pad: 2)], kit: kit)
        // After the fade, only the closed hat is left.
        let after = 4_800 + 200
        let tailLength = min(choked.count, closedAlone.count) - after
        if tailLength > 0, open.count > after + tailLength {
            for k in stride(from: after, to: after + tailLength, by: 97) {
                XCTAssertEqual(choked[k], closedAlone[k], accuracy: 1e-6)
            }
        }
        // Fade, not a hard cut: no jump bigger than the samples themselves make.
        XCTAssertEqual(DrumVoicing.chokeGain(frame: 0, chokeFrame: 10, fadeFrames: 384), 1)
        XCTAssertLessThan(DrumVoicing.chokeGain(frame: 10, chokeFrame: 10, fadeFrames: 384), 1)
        XCTAssertEqual(DrumVoicing.chokeGain(frame: 10 + 384, chokeFrame: 10, fadeFrames: 384), 0)
    }

    /// Every pad sits at its role's level relative to the kit's kick (or below,
    /// when its peak doesn't allow raising it), and nothing comes near clipping.
    func testPadsAreBalancedByLoudness() {
        for kit in DrumKit.allCases {
            let kick = DrumLevels.loudness(kit.sample(pad: 0), sampleRate: 48_000)
            for pad in 0..<DrumKit.padCount {
                for v in 0..<kit.variantCount {
                    let s = kit.sample(pad: pad, variant: v)
                    let loud = DrumLevels.loudness(s, sampleRate: 48_000)
                    let target = pad == 0 ? kick : kick - DrumLevels.kickEmphasis(kit: kit) + DrumLevels.targetOffset(kit: kit, pad: pad)
                    XCTAssertLessThanOrEqual(loud, target + 0.6, "\(kit) \(kit.padNames[pad]) v\(v) too loud")
                    XCTAssertLessThanOrEqual(s.map(abs).max() ?? 0, 0.901, "\(kit) \(kit.padNames[pad]) peak")
                }
            }
            // Cymbals and hats sit well under the kick, snare near it.
            XCTAssertLessThan(DrumLevels.targetOffset(kit: kit, pad: kit.padNames.firstIndex(of: "Closed Hat") ?? 5), -5)
        }
    }

    /// The owner found the drums "super quiet when I'm playing them": kicks
    /// landed at -16 to -18.5 and everything else under that.
    func testKitsPlayLoud() {
        for kit in DrumKit.allCases {
            XCTAssertGreaterThan(DrumLevels.loudness(kit.sample(pad: 0), sampleRate: 48_000), -15, "\(kit) kick")
            for pad in 1..<DrumKit.padCount {
                for v in 0..<kit.variantCount {
                    let quietest = -15 + DrumLevels.targetOffset(kit: kit, pad: pad) - 0.6
                    XCTAssertGreaterThan(DrumLevels.loudness(kit.sample(pad: pad, variant: v), sampleRate: 48_000), quietest, "\(kit) \(kit.padNames[pad]) v\(v)")
                }
            }
        }
    }

    /// Rounding off the tips of a hit leaves everything else exactly as it was,
    /// and the hit still sounds like itself.
    func testLoudHitsAreOnlyRoundedOff() {
        let ramp = (-300...300).map { Float($0) / 100 }
        let bent = DrumLevels.rounded(ramp, gain: 1)
        for (x, y) in zip(ramp, bent) {
            if abs(x) <= DrumLevels.roundedFrom { XCTAssertEqual(x, y) }
            XCTAssertLessThanOrEqual(abs(y), DrumLevels.peakCeiling)
        }
        for (a, b) in zip(bent, bent.dropFirst()) { XCTAssertLessThanOrEqual(a, b, "not even") }

        for kit in DrumKit.allCases {
            for pad in 0..<DrumKit.padCount {
                let raw = kit.rawSample(pad: pad, variant: 0, sampleRate: 48_000).map(Double.init)
                let played = kit.sample(pad: pad).map(Double.init)
                XCTAssertEqual(raw.count, played.count)
                let gain = zip(raw, played).reduce(0) { $0 + $1.0 * $1.1 } / raw.reduce(0) { $0 + $1 * $1 }
                let changed = zip(raw, played).reduce(0) { $0 + pow($1.1 - gain * $1.0, 2) } / played.reduce(0) { $0 + $1 * $1 }
                XCTAssertLessThan(10 * log10(changed + 1e-12), -12, "\(kit) \(kit.padNames[pad]) sounds different")
            }
        }
    }

    /// The 808 kick must carry on small speakers: real energy above the sub
    /// range (harmonics and click), not just a 40-50 Hz sine.
    func test808KickHasAudibleHarmonics() {
        let s = DrumKit.eightOhEight.rawSample(pad: 0, variant: 0, sampleRate: 48_000)
        var hp = Biquad.highPass(frequency: 150, sampleRate: 48_000)
        let total = s.prefix(9_600).reduce(0.0) { $0 + Double($1 * $1) }
        let upper = s.prefix(9_600).reduce(0.0) { acc, x in let y = hp.process(x); return acc + Double(y * y) }
        XCTAssertGreaterThan(upper / total, 0.05, "808 kick is almost all sub bass")
    }
}
