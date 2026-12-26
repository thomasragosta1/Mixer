import AVFoundation
import FourTrackCore

struct ExportOptions: Equatable {
    enum Format: String, CaseIterable, Identifiable {
        case aac = "AAC"
        case wav = "WAV"
        var id: String { rawValue }
        var fileExtension: String { self == .aac ? "m4a" : "wav" }
    }

    var format: Format = .aac
    var sampleRate: Double = 48_000

    static let standard = ExportOptions()
    static let sampleRates: [Double] = [44_100, 48_000]
}

enum ExportError: LocalizedError, Equatable {
    case nothingToExport
    /// There are takes, but mute or solo silences all of them.
    case everyTrackMuted
    /// A take's file is missing or damaged. Carries the track's name.
    case unreadableTrack(String)
    case outOfStorage
    case renderFailed
    case cancelled

    var errorDescription: String? {
        switch self {
        case .nothingToExport: return "There's nothing recorded to export yet. Record a part first."
        case .everyTrackMuted: return "Every track is muted. Unmute a track, or turn off Solo, to export the mix."
        case .unreadableTrack(let name): return "The recording on \(name) can't be opened, so nothing was exported. If this project is still downloading from iCloud, wait for that to finish and try again. Otherwise, record \(name) again or delete the track."
        case .outOfStorage: return "There isn't enough free storage on this iPhone to export. Free up some space and try again."
        case .renderFailed: return "The export couldn't be finished. Please try again."
        case .cancelled: return "The export was cancelled."
        }
    }
}

/// Bounces a project offline through the same DSP graph as playback
/// (AVAudioEngine manual rendering), so the export sounds like the app.
enum Exporter {
    /// Seconds of extra render after the last sample.
    static let minimumTail = 0.1
    /// With Space on, the render goes on until the reverb has died away
    /// (below -70 dBFS), but no longer than this.
    static let maximumReverbTail = 8.0
    private static let silence = Float(pow(10, -70.0 / 20))
    /// How long it has to stay that quiet before the export ends.
    private static let silenceSeconds = 0.1
    /// Fade at the end when the reverb is still ringing after the maximum.
    private static let fadeSeconds = 0.5

    static func exportMix(project: Project, store: ProjectStore, options: ExportOptions, warmthEnabled: Bool, progress: @escaping @Sendable (Double) -> Void, isCancelled: @escaping @Sendable () -> Bool = { false }) throws -> URL {
        let url = destination(name: project.name, options: options)
        try render(project: project, store: store, tracks: Set(0..<Project.trackCount), soloTrack: nil, options: options, warmthEnabled: warmthEnabled, to: url, progress: progress, isCancelled: isCancelled)
        rememberExport(url)
        return url
    }

    static func exportTrack(_ index: Int, project: Project, store: ProjectStore, options: ExportOptions, warmthEnabled: Bool, progress: @escaping @Sendable (Double) -> Void, isCancelled: @escaping @Sendable () -> Bool = { false }) throws -> URL {
        let url = destination(name: "\(project.name) - \(project.tracks[index].name)", options: options)
        try render(project: project, store: store, tracks: [index], soloTrack: index, options: options, warmthEnabled: warmthEnabled, to: url, progress: progress, isCancelled: isCancelled)
        rememberExport(url)
        return url
    }

    /// Developer Mode: every non-empty track as its own file.
    static func exportAllTracks(project: Project, store: ProjectStore, options: ExportOptions, warmthEnabled: Bool, progress: @escaping @Sendable (Double) -> Void, isCancelled: @escaping @Sendable () -> Bool = { false }) throws -> [URL] {
        let names = trackFileNames(project)
        guard !names.isEmpty else { throw ExportError.nothingToExport }
        // Find a damaged take now, not after the tracks before it are done.
        try checkTakes(names.map { $0.index }, project: project, store: store)
        var urls: [URL] = []
        do {
            for (n, entry) in names.enumerated() {
                let base = Double(n) / Double(names.count)
                let url = destination(name: entry.name, options: options)
                try render(project: project, store: store, tracks: [entry.index], soloTrack: entry.index, options: options, warmthEnabled: warmthEnabled, to: url, progress: { progress(base + $0 / Double(names.count)) }, isCancelled: isCancelled)
                urls.append(url)
            }
        } catch {
            urls.forEach(discard)
            throw error
        }
        urls.forEach(rememberExport)
        return urls
    }

    /// The tracks with audio, top to bottom, and what to call each one's file.
    /// Two tracks with the same name ("Drums" and "Drums") get different file
    /// names: "Song - Drums" and "Song - Drums 2".
    static func trackFileNames(_ project: Project) -> [(index: Int, name: String)] {
        var taken: Set<String> = []
        return project.laneOrder.filter { !project.tracks[$0].isEmpty }.map { index in
            let base = "\(project.name) - \(project.tracks[index].name)"
            var name = base
            var number = 2
            while !taken.insert(sanitized(name).lowercased()).inserted {
                name = "\(base) \(number)"
                number += 1
            }
            return (index: index, name: name)
        }
    }

    /// One line saying which tracks Export Mix leaves out, because of mute or
    /// solo. nil when everything recorded is in the mix.
    static func mixNote(_ project: Project) -> String? {
        let recorded = project.laneOrder.filter { !project.tracks[$0].isEmpty }
        let heard = recorded.filter { project.isAudible($0) }
        guard heard.count < recorded.count else { return nil }
        func names(_ indices: [Int]) -> String {
            ListFormatter.localizedString(byJoining: indices.map { project.tracks[$0].name })
        }
        if heard.isEmpty { return "Every track is muted, so there's nothing to hear in the mix. Unmute a track, or turn off Solo." }
        if project.isAnySoloed { return "Only \(names(heard)) will be heard (solo is on)." }
        return "Leaves out \(names(recorded.filter { !heard.contains($0) })) (muted)."
    }

    // MARK: Rendering

    /// Renders to `url`. If that fails or is cancelled, nothing is left behind.
    private static func render(project: Project, store: ProjectStore, tracks: Set<Int>, soloTrack: Int?, options: ExportOptions, warmthEnabled: Bool, to url: URL, progress: (Double) -> Void, isCancelled: () -> Bool) throws {
        do {
            try renderFile(project: project, store: store, tracks: tracks, soloTrack: soloTrack, options: options, warmthEnabled: warmthEnabled, to: url, progress: progress, isCancelled: isCancelled)
        } catch {
            let full = isStorageFull
            discard(url)
            // Core Audio only says "write error" when the disk is full.
            if full && !(error is ExportError) { throw ExportError.outOfStorage }
            throw error
        }
    }

    /// Every take going into the export has to open: a missing or damaged file
    /// would otherwise just be silent in it.
    private static func checkTakes(_ indices: [Int], project: Project, store: ProjectStore) throws {
        for index in indices {
            let track = project.tracks[index]
            guard let name = track.audioFileName, TrackChain.openPlayable(store.fileURL(name, in: project.id)) != nil else {
                throw ExportError.unreadableTrack(track.name)
            }
        }
    }

    /// - Parameters:
    ///   - tracks: which tracks to include.
    ///   - soloTrack: when set, that track is rendered "on its own" with its
    ///     processing and fader, ignoring mute and solo.
    private static func renderFile(project: Project, store: ProjectStore, tracks: Set<Int>, soloTrack: Int?, options: ExportOptions, warmthEnabled: Bool, to url: URL, progress: (Double) -> Void, isCancelled: () -> Bool) throws {
        let recorded = tracks.filter { !project.tracks[$0].isEmpty }
        guard !recorded.isEmpty else { throw ExportError.nothingToExport }
        let included = recorded.filter { soloTrack != nil || project.isAudible($0) }
        guard !included.isEmpty else { throw ExportError.everyTrackMuted }
        try checkTakes(included.sorted(), project: project, store: store)

        guard let renderFormat = AVAudioFormat(standardFormatWithSampleRate: options.sampleRate, channels: 2) else {
            throw ExportError.renderFailed
        }
        let engine = AVAudioEngine()
        // Before anything asks for the main mixer, which would otherwise open
        // the audio hardware.
        try engine.enableManualRenderingMode(.offline, format: renderFormat, maximumFrameCount: 4096)
        let chains = (0..<Project.trackCount).map { TrackChain(index: $0) }
        let master = MasterChain()
        chains.forEach { $0.attach(to: engine) }
        master.attach(to: engine)
        chains.forEach { $0.connect(in: engine) }
        master.connect(tracks: chains, in: engine)
        master.connectOutput(in: engine)

        var lengthSeconds = 0.0
        var hasSpace = false
        for chain in chains {
            let track = project.tracks[chain.index]
            if included.contains(chain.index) {
                let audio = track.audioFileName.map { store.fileURL($0, in: project.id) }
                let cleaned = track.cleanedFileName.map { store.fileURL($0, in: project.id) }
                chain.load(audioURL: audio, cleanedURL: cleaned)
                chain.apply(track, audible: true, warmthEnabled: warmthEnabled)
                lengthSeconds = max(lengthSeconds, Double(chain.lengthFrames) / EngineFormat.sampleRate)
                hasSpace = hasSpace || track.resolvedReverb.wetDryMix > 0
            } else {
                chain.apply(track, audible: false, warmthEnabled: warmthEnabled)
            }
        }
        master.apply(masterVolume: soloTrack == nil ? project.masterVolume : MacroCurves.volumeUnitySlider)

        try engine.start()
        defer { engine.stop() }
        for chain in chains where included.contains(chain.index) {
            if chain.schedule(from: 0) {
                chain.play(at: nil)
            }
        }

        let songFrames = AVAudioFramePosition(((lengthSeconds + minimumTail) * options.sampleRate).rounded())
        // With reverb this is the most it can be; it normally ends sooner.
        let totalFrames = hasSpace ? AVAudioFramePosition(((lengthSeconds + maximumReverbTail) * options.sampleRate).rounded()) : songFrames
        let fadeStart = totalFrames - AVAudioFramePosition(fadeSeconds * options.sampleRate)
        let file = try AVAudioFile(forWriting: url, settings: fileSettings(options), commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            throw ExportError.renderFailed
        }

        var lastReported = -1.0
        var stalled = 0
        var quietFrames = 0.0
        var diedAway = false
        while !diedAway && engine.manualRenderingSampleTime < totalFrames {
            if isCancelled() { throw ExportError.cancelled }
            let position = engine.manualRenderingSampleTime
            let remaining = totalFrames - position
            let frames = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), remaining))
            switch try engine.renderOffline(frames, to: buffer) {
            case .success:
                stalled = 0
                if hasSpace {
                    let end = position + AVAudioFramePosition(buffer.frameLength)
                    if position >= songFrames {
                        quietFrames = peak(of: buffer) < silence ? quietFrames + Double(buffer.frameLength) : 0
                        diedAway = quietFrames >= silenceSeconds * options.sampleRate
                    }
                    fadeOut(buffer, startingAt: position, from: diedAway ? position : fadeStart, to: diedAway ? end : totalFrames)
                }
                try file.write(from: buffer)
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                // Normally clears on the next pass; if it never does, fail the
                // export instead of leaving "Exporting…" up for good.
                stalled += 1
                if stalled > 2_000 { throw ExportError.renderFailed }
                continue
            case .error:
                throw ExportError.renderFailed
            @unknown default:
                throw ExportError.renderFailed
            }
            let p = Double(engine.manualRenderingSampleTime) / Double(songFrames)
            if p - lastReported >= 0.01 {
                lastReported = p
                progress(min(1, p))
            }
        }
        progress(1)
    }

    private static func peak(of buffer: AVAudioPCMBuffer) -> Float {
        guard let channels = buffer.floatChannelData else { return 0 }
        var peak: Float = 0
        for c in 0..<Int(buffer.format.channelCount) {
            for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(channels[c][i])) }
        }
        return peak
    }

    /// Fades from full level at frame `start` to silence at frame `end`, for
    /// the part of that stretch that is in `buffer`.
    private static func fadeOut(_ buffer: AVAudioPCMBuffer, startingAt position: AVAudioFramePosition, from start: AVAudioFramePosition, to end: AVAudioFramePosition) {
        let frames = Int(buffer.frameLength)
        guard let channels = buffer.floatChannelData, end > start, position + AVAudioFramePosition(frames) > start else { return }
        for i in max(0, Int(start - position))..<frames {
            let left = Float(end - position - AVAudioFramePosition(i) - 1)
            let gain = max(0, left / Float(end - start))
            for c in 0..<Int(buffer.format.channelCount) { channels[c][i] *= gain }
        }
    }

    private static func fileSettings(_ options: ExportOptions) -> [String: Any] {
        switch options.format {
        case .aac:
            return [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: options.sampleRate,
                AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: 256_000,
            ]
        case .wav:
            return [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: options.sampleRate,
                AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 24,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
        }
    }

    /// A fresh file in a per-export temporary folder, named after the project.
    private static func destination(name: String, options: ExportOptions) -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Exports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent(sanitized(name)).appendingPathExtension(options.format.fileExtension)
    }

    /// Deletes an export and the folder made for it.
    static func discard(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private static var isStorageFull: Bool {
        let values = try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        guard let free = values?.volumeAvailableCapacity else { return false }
        return free < 20_000_000
    }

    static func sanitized(_ name: String) -> String {
        let illegal = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let cleaned = name.components(separatedBy: illegal).joined(separator: "-").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Four-Track" : cleaned
    }

    /// Removes exports from earlier sessions.
    static func purgeOldExports() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Recognising our own exports

    /// What an export looked like when it was made. Sharing it hands out an
    /// exact copy.
    private struct ExportRecord: Codable, Equatable {
        var name: String
        var size: Int
        /// Sum of a piece from the middle, so the same song mastered elsewhere
        /// (same name, same length) still counts as a new recording.
        var middle: UInt64
    }

    private static let recordsKey = "recentExports"
    private static let recordsKept = 50

    private static func rememberExport(_ url: URL) {
        guard let record = record(of: url) else { return }
        var records = recentExports()
        records.removeAll { $0 == record }
        records.append(record)
        if let data = try? JSONEncoder().encode(Array(records.suffix(recordsKept))) {
            UserDefaults.standard.set(data, forKey: recordsKey)
        }
    }

    private static func recentExports() -> [ExportRecord] {
        guard let data = UserDefaults.standard.data(forKey: recordsKey) else { return [] }
        return (try? JSONDecoder().decode([ExportRecord].self, from: data)) ?? []
    }

    private static func record(of url: URL) -> ExportRecord? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let middle = data.dropFirst(data.count / 2).prefix(16_384).reduce(UInt64(0)) { $0 &* 31 &+ UInt64($1) }
        return ExportRecord(name: url.lastPathComponent, size: data.count, middle: middle)
    }

    /// True when a file handed to the app is one it exported recently, for
    /// example when someone picks Four-Track in Four-Track's own share sheet.
    static func isOwnExport(_ url: URL) -> Bool {
        guard let incoming = record(of: url) else { return false }
        return recentExports().contains { $0.size == incoming.size && $0.middle == incoming.middle && isSameName(incoming.name, as: $0.name) }
    }

    /// iOS adds "-1", "-2"... to a shared file when it already has one with that name.
    private static func isSameName(_ name: String, as exported: String) -> Bool {
        if name == exported { return true }
        let (incoming, original) = (name as NSString, exported as NSString)
        guard incoming.pathExtension == original.pathExtension else { return false }
        let prefix = original.deletingPathExtension + "-"
        let stem = incoming.deletingPathExtension
        guard stem.hasPrefix(prefix) else { return false }
        let number = stem.dropFirst(prefix.count)
        return !number.isEmpty && number.allSatisfy(\.isNumber)
    }
}
