import AVFoundation
import FourTrackCore

/// The four-track engine for one open project:
///
///     inputNode ──tap──> RecordingSink (scratch file for the armed track)
///     TrackChain 1...4 -> MasterChain (mixer -> limiter) -> mainMixer -> output
///     Metronome --------------------------------------> mainMixer
///
/// The graph is built once per project open; only parameters change while
/// playing. The last step, into mainMixer, waits for the first play, take or
/// pad: see `connectOutput`. All methods run on the main actor except the tap
/// callbacks.
@MainActor
final class MixerEngine {
    enum State: Equatable {
        case stopped
        case playing
        case recording
    }

    private(set) var engine = AVAudioEngine()
    private(set) var chains: [TrackChain] = (0..<Project.trackCount).map { TrackChain(index: $0) }
    private(set) var master = MasterChain()
    private(set) var metronome = Metronome()
    private(set) var pads = PadSampler()
    let meters = MeterStore()

    private(set) var state: State = .stopped
    /// Timeline frame and host time that playback started from.
    private var startFrame: Int64 = 0
    private var startHost: UInt64 = 0
    private(set) var inputPrepared = false
    private var configObserver: NSObjectProtocol?
    private var metersInstalled = false
    private var metersWanted = false
    /// The graph reaches the main mixer, so the audio hardware is open.
    private(set) var outputConnected = false

    /// The take being captured. Outlives `state == .recording` for a moment:
    /// see `endTake`.
    private(set) var recordingSink: RecordingSink?
    private(set) var recordingPlan: RecordingPlan?

    /// Called before and after the engine reconnects for a hardware
    /// configuration change.
    var onWillReconfigure: (() -> Void)?
    /// Called after the engine replaced itself with a fresh one (to change
    /// echo cancellation): the owner loads the project's audio and settings again.
    var onRebuilt: (() -> Void)?
    /// This engine's hardware has run at least once.
    private var everStarted = false
    var onConfigurationChange: (() -> Void)?

    /// Apple's voice processing (echo cancellation) is on for the input and
    /// output. Used when recording through the speaker so the playing tracks
    /// aren't captured by the microphone.
    private(set) var voiceProcessingActive = false

    /// How far ahead of "now" to start players, so all four start together.
    static let startLead = 0.05

    init() {
        build()
    }

    // MARK: Graph

    private func build() {
        chains.forEach { $0.attach(to: engine) }
        master.attach(to: engine)
        metronome.attach(to: engine)
        pads.attach(to: engine)
        connectGraph()
        observeConfigurationChanges()
    }

    private func connectGraph() {
        chains.forEach { $0.connect(in: engine) }
        master.connect(tracks: chains, in: engine)
        pads.connect(to: chains[pads.routedTrack], in: engine)
        if outputConnected { connectToMainMixer() }
    }

    private func connectToMainMixer() {
        master.connectOutput(in: engine)
        metronome.connect(in: engine)
    }

    /// Reading the engine's main mixer (or its output) opens the audio
    /// hardware, and iOS ends the app when its audio service doesn't answer in
    /// time. Opening a project used to do that while its screen was being
    /// built, before the audio session was set up. Now only something that
    /// needs sound does, once the session is active: a service that isn't there
    /// fails that step first, with an error that can be shown.
    private func connectOutput() {
        guard !outputConnected else { return }
        outputConnected = true
        connectToMainMixer()
        if metersWanted { installMeterTaps() }
    }

    /// Preparing or starting an engine without a usable output raises an
    /// exception that ends the app.
    private var hasOutput: Bool {
        let format = engine.outputNode.outputFormat(forBus: 0)
        return format.sampleRate > 0 && format.channelCount > 0
    }

    private func observeConfigurationChanges() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleConfigurationChange()
            }
        }
    }

    /// Hardware format changed (route switch, sample rate change). The engine
    /// has stopped itself; reconnect and restart, keeping parameters and files.
    private func handleConfigurationChange() {
        // The notification arrives asynchronously; if the engine was already
        // restarted (e.g. by enabling the input for the first recording), the
        // graph is live and there is nothing to repair. Nor is there if it
        // hasn't opened the hardware yet.
        guard outputConnected, !engine.isRunning else { return }
        // Let the owner finalize any recording while the scratch file is intact.
        onWillReconfigure?()
        stopPlayers()
        removeInputTap()
        let hadMeters = metersInstalled
        removeMeterTaps()
        engine.stop()
        for node in ownNodes {
            engine.disconnectNodeOutput(node)
        }
        connectGraph()
        if hasOutput {
            engine.prepare()
            try? engine.start()
        }
        everStarted = true
        if hadMeters { installMeterTaps() }
        state = .stopped
        onConfigurationChange?()
    }

    private var ownNodes: [AVAudioNode] {
        chains.flatMap(\.nodes) + [master.mixer, master.limiter, metronome.player] + pads.nodes
    }

    /// Throws away the whole engine (media services reset) and rebuilds it.
    func rebuild() {
        teardown()
        engine = AVAudioEngine()
        chains = (0..<Project.trackCount).map { TrackChain(index: $0) }
        master = MasterChain()
        metronome = Metronome()
        let kit = pads.kit
        let padSettings = pads.padSettings
        let routed = pads.routedTrack
        pads = PadSampler()
        pads.routedTrack = routed
        if let kit { pads.load(kit: kit, pads: padSettings) }
        inputPrepared = false
        outputConnected = false
        everStarted = false
        // The new engine starts without voice processing.
        voiceProcessingActive = false
        build()
    }

    func teardown() {
        removeInputTap()
        removeMeterTaps()
        chains.forEach { $0.stop() }
        metronome.stop()
        engine.stop()
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        state = .stopped
    }

    func startIfNeeded() throws {
        if !AudioSessionManager.shared.isConfigured {
            try AudioSessionManager.shared.configure()
        }
        if !engine.isRunning {
            do {
                try AudioSessionManager.shared.reactivate()
            } catch where outputConnected {
                // The hardware is open already: starting it says if it can't.
            }
            connectOutput()
            guard hasOutput else { throw RecorderError.noOutput }
            engine.prepare()
            try startHardware()
        }
    }

    private func startHardware() throws {
        let startedAt = mach_absolute_time()
        try engine.start()
        everStarted = true
        waitForFirstRender(since: startedAt)
    }

    /// Nothing has played for a while: stop the hardware so the app can rest
    /// in the background. The next play, take or pad starts it again.
    func stopWhenIdle() {
        guard state == .stopped, engine.isRunning else { return }
        stopPlayers()
        engine.stop()
    }

    /// The first start after the audio session activates can take longer than
    /// our 50 ms start lead before the hardware actually renders. Anything
    /// scheduled for a moment that has already passed by then is skipped
    /// entirely (the first click after turning the metronome on was silent).
    /// So wait, briefly and only on a fresh start, until audio is flowing.
    private func waitForFirstRender(since startedAt: UInt64) {
        let deadline = Date().addingTimeInterval(0.6)
        while engine.isRunning, !hasRendered(since: startedAt), Date() < deadline {
            usleep(5_000)
        }
    }

    /// A restarted engine can still report the last render from before it stopped.
    private func hasRendered(since startedAt: UInt64) -> Bool {
        guard let last = engine.outputNode.lastRenderTime, last.isSampleTimeValid else { return false }
        return !last.isHostTimeValid || last.hostTime >= startedAt
    }

    // MARK: Project state

    func load(project: Project, store: ProjectStore) {
        for chain in chains {
            let track = project.tracks[chain.index]
            let audio = track.audioFileName.map { store.fileURL($0, in: project.id) }
            let cleaned = track.cleanedFileName.map { store.fileURL($0, in: project.id) }
            chain.load(audioURL: audio, cleanedURL: cleaned)
        }
    }

    func apply(project: Project, warmthEnabled: Bool) {
        for chain in chains {
            chain.apply(project.tracks[chain.index], audible: project.isAudible(chain.index), warmthEnabled: warmthEnabled)
        }
        master.apply(masterVolume: project.masterVolume)
    }

    // MARK: Transport

    /// Current playhead in seconds while playing or recording.
    var currentSeconds: Double {
        guard state != .stopped else { return Double(startFrame) / EngineFormat.sampleRate }
        let now = AVAudioTime.seconds(forHostTime: mach_absolute_time())
        let start = AVAudioTime.seconds(forHostTime: startHost)
        return Double(startFrame) / EngineFormat.sampleRate + max(0, now - start)
    }

    /// The timeline position at which the transport started, and the host time
    /// (in seconds) it is rendered, for smooth UI interpolation.
    var timelineAnchor: (seconds: Double, hostSeconds: Double) {
        (Double(startFrame) / EngineFormat.sampleRate, AVAudioTime.seconds(forHostTime: startHost))
    }

    /// Plays every track with audio after `seconds`.
    func play(from seconds: Double, metronome settings: MetronomeSettings?) throws {
        // Nothing records during playback: let go of a leftover capture.
        finishCapture()
        try startIfNeeded()
        stopPlayers()
        startFrame = frame(seconds)
        startHost = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: MixerEngine.startLead)
        let time = AVAudioTime(hostTime: startHost)
        for chain in chains where chain.schedule(from: startFrame) {
            chain.play(at: time)
        }
        if let settings, settings.enabled {
            metronome.start(fromFrame: startFrame, at: startHost, settings: settings)
        }
        state = .playing
    }

    /// Plays the click on its own (no tracks), from beat 1, to try a tempo.
    /// Returns the host time (seconds) of the first click.
    @discardableResult
    func startClickPreview(settings: MetronomeSettings, fromSeconds: Double = 0) throws -> Double {
        try startIfNeeded()
        let host = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: MixerEngine.startLead)
        // On the song's grid from `fromSeconds`, so the beat lines up with the timeline.
        metronome.start(fromFrame: frame(fromSeconds), at: host, settings: settings)
        return AVAudioTime.seconds(forHostTime: host)
    }

    /// Starts the click mid-song or mid-take, in time with what's playing
    /// (the metronome was switched on after play or record was pressed).
    func startClickLive(settings: MetronomeSettings) {
        guard state != .stopped else { return }
        let host = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: MixerEngine.startLead)
        let elapsed = AVAudioTime.seconds(forHostTime: host) - AVAudioTime.seconds(forHostTime: startHost)
        metronome.start(fromFrame: startFrame + frame(elapsed), at: host, settings: settings)
    }

    func stopClick() {
        metronome.stop()
    }

    func stopClickPreview() {
        metronome.stop()
    }

    /// Stops playback and returns where it stopped.
    @discardableResult
    func pause() -> Double {
        let position = currentSeconds
        stopPlayers()
        startFrame = frame(position)
        state = .stopped
        return position
    }

    func seek(to seconds: Double) {
        startFrame = frame(seconds)
    }

    private func stopPlayers() {
        chains.forEach { $0.stop() }
        metronome.stop()
    }

    // MARK: Drum pads

    /// Sends the pads through a drum track's chain so they sound like the track.
    func routePads(to trackIndex: Int, kit: DrumKit, pads padSettings: [PadSettings]) {
        pads.load(kit: kit, pads: padSettings)
        guard pads.routedTrack != trackIndex else { return }
        pads.routedTrack = trackIndex
        engine.disconnectNodeOutput(pads.mixer)
        pads.connect(to: chains[trackIndex], in: engine)
    }

    func hitPad(_ pad: Int, velocity: Float) throws {
        try startIfNeeded()
        guard engine.isRunning else { return }
        pads.trigger(pad, velocity: velocity)
    }

    /// Output-side delay: a pad tapped in time with what the player hears
    /// lands this much earlier on the timeline than the engine clock says.
    var padTimingCompensation: Double {
        outputLatency + AudioSessionManager.shared.ioBufferDuration
    }

    /// Without opening the hardware just to ask.
    private var outputLatency: Double {
        outputConnected ? engine.outputNode.presentationLatency : AudioSessionManager.shared.outputLatency
    }

    /// Starts a drum take: like a recording but with no microphone. The other
    /// tracks play for monitoring; hits are collected by the caller.
    func startDrumTake(trackIndex: Int, from seconds: Double, metronome settings: MetronomeSettings?) throws {
        stopPlayers()
        try startIfNeeded()
        var countIn = 0.0
        if let settings, settings.enabled, settings.countInBars > 0 {
            countIn = Double(ClickTrack.countInFrames(bars: settings.countInBars, bpm: settings.bpm, beatsPerBar: settings.beatsPerBar)) / EngineFormat.sampleRate
        }
        startFrame = frame(seconds)
        startHost = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: MixerEngine.startLead + countIn)
        let time = AVAudioTime(hostTime: startHost)
        playOthers(than: trackIndex, at: time)
        if let settings, settings.enabled {
            let countInFrames = frame(countIn)
            metronome.start(fromFrame: startFrame - countInFrames, at: startHost - AVAudioTime.hostTime(forSeconds: countIn), settings: settings)
        }
        recordingSink = nil
        recordingPlan = nil
        state = .recording
    }

    /// Muted tracks (and those silenced by a solo) run along silently, so they
    /// come in on time when M or S is changed during the take.
    private func playOthers(than trackIndex: Int, at time: AVAudioTime) {
        for chain in chains where chain.index != trackIndex && chain.schedule(from: startFrame) {
            chain.play(at: time)
        }
    }

    /// Ends a drum take; returns the timeline position it stopped at.
    func stopDrumTake() -> Double {
        let stopSeconds = currentSeconds
        stopPlayers()
        startFrame = frame(stopSeconds)
        state = .stopped
        return stopSeconds
    }

    // MARK: Recording

    /// Starting a recording like this one first has to start the hardware or
    /// rebuild the engine, which can take a few tenths of a second.
    func needsSetup(echoCancellation: Bool) -> Bool {
        !engine.isRunning || !inputPrepared || voiceProcessingActive != echoCancellation
    }

    /// Starts recording onto `trackIndex` from `seconds`, with every other
    /// track playing for monitoring. With a count-in, the click starts
    /// `countInBars` early and recording proper begins on the playhead.
    func startRecording(
        trackIndex: Int,
        from seconds: Double,
        project: Project,
        scratchURL: URL,
        latency: Double,
        route: AudioRouteKind,
        echoCancellation: Bool,
        metronome settings: MetronomeSettings?,
        playsTracks: Bool = true
    ) throws -> RecordingPlan {
        stopPlayers()
        try prepareInput(echoCancellation: echoCancellation)
        try startIfNeeded()

        var inputFormat = microphoneFormat
        if inputFormat == nil {
            // Echo cancellation left the microphone without a usable format, or
            // the engine still has the one from before the route changed: record
            // with the plain microphone on a fresh engine rather than not at all.
            rebuild()
            onRebuilt?()
            try prepareInput(echoCancellation: false)
            try startIfNeeded()
            inputFormat = microphoneFormat
        }
        guard let inputFormat else { throw RecorderError.noInput }
        let sink = try capture(from: engine.inputNode, format: inputFormat, to: scratchURL)

        var countIn = 0.0
        if let settings, settings.enabled, settings.countInBars > 0 {
            countIn = Double(ClickTrack.countInFrames(bars: settings.countInBars, bpm: settings.bpm, beatsPerBar: settings.beatsPerBar)) / EngineFormat.sampleRate
        }

        startFrame = frame(seconds)
        startHost = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: MixerEngine.startLead + countIn)
        let time = AVAudioTime(hostTime: startHost)
        if playsTracks { playOthers(than: trackIndex, at: time) }
        if let settings, settings.enabled {
            let countInFrames = frame(countIn)
            let clickHost = startHost - AVAudioTime.hostTime(forSeconds: countIn)
            metronome.start(fromFrame: startFrame - countInFrames, at: clickHost, settings: settings)
        }

        let plan = RecordingPlan(
            trackIndex: trackIndex,
            startFrame: startFrame,
            startHostTime: startHost,
            latency: latency,
            route: route,
            inputGainDB: project.tracks[trackIndex].inputGainDB
        )
        recordingSink = sink
        recordingPlan = plan
        state = .recording
        return plan
    }

    /// What the microphone delivers, or nil if it can't be recorded from.
    /// `installTap` raises an exception that ends the app when the format isn't
    /// the hardware's own sample rate, which can be so for a moment after
    /// headphones are plugged in or out.
    private var microphoneFormat: AVAudioFormat? {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return nil }
        guard voiceProcessingActive || input.inputFormat(forBus: 0).sampleRate == format.sampleRate else { return nil }
        return format
    }

    /// Starts writing the microphone to `url`.
    private func capture(from input: AVAudioInputNode, format: AVAudioFormat, to url: URL) throws -> RecordingSink {
        let sink = try RecordingSink(
            url: url,
            inputFormat: format,
            mixesChannels: AudioSessionManager.shared.usesInterface && !voiceProcessingActive
        )
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, time in
            sink.append(buffer, at: time)
        }
        return sink
    }

    /// Punch-in: starts recording onto `trackIndex` while the song is already
    /// playing, without stopping or restarting anything. Recording begins at
    /// the current playback position; the other tracks and the click keep
    /// going. Returns nil when that isn't possible (not playing, or the
    /// microphone hasn't been set up yet, or echo cancellation has to be
    /// switched; either briefly stops the engine), and the caller then starts
    /// a normal recording from here.
    func punchInRecording(trackIndex: Int, scratchURL: URL, latency: Double, route: AudioRouteKind, inputGainDB: Double, echoCancellation: Bool) throws -> RecordingPlan? {
        guard state == .playing, inputPrepared, engine.isRunning, voiceProcessingActive == echoCancellation else { return nil }
        guard let inputFormat = microphoneFormat else { return nil }
        let sink = try capture(from: engine.inputNode, format: inputFormat, to: scratchURL)
        // The punch point on the running timeline. Audio that arrives a little
        // later is placed where it really happened (see RecordingPlan.placement).
        let punchHost = max(mach_absolute_time(), startHost)
        let elapsed = AVAudioTime.seconds(forHostTime: punchHost) - AVAudioTime.seconds(forHostTime: startHost)
        let punchFrame = startFrame + frame(elapsed)
        // The track being recorded goes quiet; everything else keeps playing.
        chains[trackIndex].stop()
        let plan = RecordingPlan(
            trackIndex: trackIndex,
            startFrame: punchFrame,
            startHostTime: punchHost,
            latency: latency,
            route: route,
            inputGainDB: inputGainDB
        )
        recordingSink = sink
        recordingPlan = plan
        state = .recording
        return plan
    }

    /// Punch-in for a drum track: hits start recording now, nothing restarts.
    /// Returns the timeline position the take starts at, or nil if not playing.
    func punchInDrums(trackIndex: Int) -> Double? {
        guard state == .playing else { return nil }
        chains[trackIndex].stop()
        recordingSink = nil
        recordingPlan = nil
        state = .recording
        return currentSeconds
    }

    /// True once the count-in (if any) is over and the take is running.
    var isPastCountIn: Bool {
        state == .recording && mach_absolute_time() >= startHost
    }

    /// Stop: playback ends at once and the timeline stays where it is. The
    /// microphone keeps running until `finishCapture()`, because the last thing
    /// played or sung arrives a moment after it happened. Returns the stop
    /// position, or nil if no take is being recorded.
    @discardableResult
    func endTake() -> Double? {
        guard state == .recording, recordingSink != nil else { return nil }
        let stopSeconds = currentSeconds
        stopPlayers()
        startFrame = frame(stopSeconds)
        state = .stopped
        return stopSeconds
    }

    /// Lets go of the microphone and returns the finished scratch recording for
    /// splicing, or nil if there is none.
    @discardableResult
    func finishCapture() -> (sink: RecordingSink, plan: RecordingPlan)? {
        guard let sink = recordingSink, let plan = recordingPlan else { return nil }
        removeInputTap()
        try? sink.finish()
        recordingSink = nil
        recordingPlan = nil
        return (sink, plan)
    }

    /// More of the current take can still arrive from the microphone.
    var isCapturing: Bool { recordingSink != nil && engine.isRunning }

    /// Both at once, for a recording that doesn't need its last moments.
    @discardableResult
    func stopRecording() -> (sink: RecordingSink, plan: RecordingPlan)? {
        endTake()
        return finishCapture()
    }

    private func removeInputTap() {
        if inputPrepared {
            engine.inputNode.removeTap(onBus: 0)
        }
    }

    /// The input node is enabled lazily on the first recording so playback
    /// alone never turns on the microphone. Also switches echo cancellation
    /// to what this recording needs (only while stopped).
    ///
    /// Voice processing is only ever switched on, and only on an engine that
    /// has never run. Switching it on a used engine (or off again) tears down
    /// the engine's input and output while parts of it are still referenced,
    /// which crashed the app at the start of speaker takes. So a change in
    /// either direction starts from a fresh engine instead.
    func prepareInput(echoCancellation: Bool) throws {
        // The session must be .playAndRecord before the input node is created.
        if !AudioSessionManager.shared.isConfigured {
            try AudioSessionManager.shared.configure()
        }
        guard !inputPrepared || voiceProcessingActive != echoCancellation else { return }
        let wasRunning = engine.isRunning
        if voiceProcessingActive != echoCancellation {
            if everStarted || inputPrepared || voiceProcessingActive {
                rebuild()
                onRebuilt?()
            }
            connectOutput()
            if echoCancellation {
                let input = engine.inputNode
                do {
                    try input.setVoiceProcessingEnabled(true)
                } catch {
                    // Without it the take still records, just with the speaker bleed.
                }
                voiceProcessingActive = input.isVoiceProcessingEnabled
                if voiceProcessingActive {
                    // Music, not a phone call: no automatic gain riding the level,
                    // and other apps' audio ducked as little as possible.
                    input.isVoiceProcessingAGCEnabled = false
                    input.voiceProcessingOtherAudioDuckingConfiguration = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                        enableAdvancedDucking: false,
                        duckingLevel: .min
                    )
                    // Voice processing changes the I/O formats; reconnect the graph to match.
                    let hadMeters = metersInstalled
                    removeMeterTaps()
                    for node in ownNodes {
                        engine.disconnectNodeOutput(node)
                    }
                    engine.disconnectNodeOutput(engine.mainMixerNode)
                    engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
                    connectGraph()
                    if hadMeters { installMeterTaps() }
                }
            } else {
                // The fresh engine needs its input before it first starts.
                _ = engine.inputNode
            }
        } else {
            connectOutput()
            if wasRunning { engine.stop() }
            _ = engine.inputNode
        }
        inputPrepared = true
        guard hasOutput else { throw RecorderError.noOutput }
        engine.prepare()
        if wasRunning { try startHardware() }
    }

    /// Turns echo cancellation off again (headphones plugged in, or the setting
    /// switched off) so playback isn't processed. Only while stopped.
    func disableVoiceProcessingIfIdle() {
        guard voiceProcessingActive, state == .stopped, recordingSink == nil else { return }
        // A fresh engine, without voice processing and without the microphone.
        rebuild()
        onRebuilt?()
    }

    // MARK: Latency

    /// Spec formula, using the engine's own view of IO latency.
    var estimatedLatency: Double {
        let session = AudioSessionManager.shared
        let inLatency = inputPrepared ? engine.inputNode.presentationLatency : session.inputLatency
        return LatencyModel.estimate(
            inputLatency: inLatency,
            outputLatency: outputLatency,
            ioBufferDuration: session.ioBufferDuration
        )
    }

    // MARK: Meters (Developer Mode)

    func setMetersEnabled(_ enabled: Bool) {
        metersWanted = enabled
        // Before anything has played there is nothing to measure.
        if enabled, outputConnected { installMeterTaps() } else { removeMeterTaps() }
    }

    private func installMeterTaps() {
        guard !metersInstalled else { return }
        metersInstalled = true
        let store = meters
        for chain in chains {
            let index = chain.index
            chain.trackMixer.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
                store.update(index: index, buffer: buffer)
            }
        }
        master.limiter.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            store.update(index: MeterStore.masterIndex, buffer: buffer)
        }
    }

    private func removeMeterTaps() {
        guard metersInstalled else { return }
        metersInstalled = false
        chains.forEach { $0.trackMixer.removeTap(onBus: 0) }
        master.limiter.removeTap(onBus: 0)
        meters.reset()
    }

    // MARK: Helpers

    private func frame(_ seconds: Double) -> Int64 {
        Int64((max(0, seconds) * EngineFormat.sampleRate).rounded())
    }
}

enum RecorderError: LocalizedError {
    case noInput
    case noOutput
    case permissionDenied

    var errorDescription: String? {
        switch self {
        case .noInput: return "No microphone is available."
        case .noOutput: return "No sound output is available."
        case .permissionDenied: return "Microphone access is off."
        }
    }
}

/// Peak and RMS levels per track plus master, written from tap threads and
/// read by the UI.
final class MeterStore: @unchecked Sendable {
    static let masterIndex = Project.trackCount

    struct Level: Equatable {
        var peak: Float = 0
        var rms: Float = 0
        /// Sticky until reset by tapping the meter.
        var clipped = false
    }

    private let lock = NSLock()
    private var levels = [Level](repeating: Level(), count: Project.trackCount + 1)

    func update(index: Int, buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        var peak: Float = 0
        var sum: Float = 0
        for ch in 0..<channels {
            let p = data[ch]
            for i in 0..<frames {
                let v = abs(p[i])
                if v > peak { peak = v }
                sum += v * v
            }
        }
        let rms = frames > 0 ? (sum / Float(frames * max(channels, 1))).squareRoot() : 0
        lock.withLock {
            var level = levels[index]
            // Fast attack, ~300 ms fall at 1024-frame buffers.
            level.peak = max(peak, level.peak * 0.8)
            level.rms = max(rms, level.rms * 0.8)
            if peak >= 0.999 { level.clipped = true }
            levels[index] = level
        }
    }

    func snapshot() -> [Level] {
        lock.withLock { levels }
    }

    func resetClip(index: Int) {
        lock.withLock { levels[index].clipped = false }
    }

    func reset() {
        lock.withLock { levels = [Level](repeating: Level(), count: Project.trackCount + 1) }
    }
}
