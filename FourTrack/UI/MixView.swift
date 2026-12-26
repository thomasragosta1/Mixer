import SwiftUI
import FourTrackCore

/// Mixing mode: one track per page, swipe (or tap the arrows) to change
/// track. The current track and a compact transport stay pinned at the top
/// so you can play and rewind while adjusting; the controls below are
/// native-style horizontal sliders in grouped sections.
struct MixView: View {
    @Bindable var model: ProjectViewModel
    @State private var advancedTrack: Int?
    /// Wider than tall: the header and transport go in a column on the left,
    /// as on the Record screen, so the sliders get the full height.
    @State private var isWide = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Page ids: track indices in lane order, plus the master page in Developer Mode.
    static let masterPage = -1
    private var pages: [Int] {
        model.visibleLanes + (model.developerMode ? [Self.masterPage] : [])
    }

    /// Never another track than the ⋯ menu is about: see `mixTrack`.
    private var currentPage: Int {
        pages.contains(model.mixPage) ? model.mixPage : model.mixTrack
    }

    var body: some View {
        Group {
            if isWide {
                HStack(alignment: .top, spacing: 0) {
                    pinnedHeader.frame(width: 350)
                    Divider()
                    pageView
                }
            } else {
                VStack(spacing: 0) {
                    pinnedHeader
                    Divider()
                    pageView
                }
            }
        }
        .onGeometryChange(for: Bool.self, of: { $0.size.width > $0.size.height * 1.1 }) { isWide = $0 }
        .background(Color(uiColor: .systemGroupedBackground))
        .sheet(item: Binding(
            get: { advancedTrack.map(TrackID.init) },
            set: { advancedTrack = $0?.id }
        )) { item in
            DevTrackControlsView(model: model, index: item.id)
        }
    }

    private var pageView: some View {
        TabView(selection: Binding(get: { currentPage }, set: { model.mixPage = $0 })) {
            ForEach(pages, id: \.self) { page in
                Group {
                    if page == Self.masterPage {
                        MasterMixPage(model: model)
                    } else {
                        TrackMixPage(model: model, index: page) { advancedTrack = page }
                    }
                }
                .tag(page)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: currentPage)
    }

    // MARK: Pinned header

    private var pinnedHeader: some View {
        VStack(spacing: 10) {
            pager
            if currentPage == Self.masterPage {
                MasterSummaryCard(model: model)
            } else {
                CompactTrackCard(model: model, index: currentPage)
            }
            CompactTransport(model: model)
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .background(Color(uiColor: .systemGroupedBackground))
        // Swiping the header pages too, so the gesture works everywhere above the sliders.
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { g in
                    guard abs(g.translation.width) > abs(g.translation.height) else { return }
                    step(g.translation.width < 0 ? 1 : -1)
                }
        )
    }

    /// "‹  Track 2  ›" with page dots: makes the swipe discoverable.
    private var pager: some View {
        let position = pages.firstIndex(of: currentPage) ?? 0
        return HStack {
            Button { step(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 36)
                    .contentShape(Rectangle())
            }
            .disabled(position == 0)
            .accessibilityLabel("Previous track")
            .accessibilityShowsLargeContentViewer()

            Spacer(minLength: 0)
            VStack(spacing: 5) {
                Text(title(for: currentPage))
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    ForEach(Array(pages.enumerated()), id: \.offset) { i, _ in
                        Circle()
                            .fill(i == position ? Color.primary : Color.secondary.opacity(0.35))
                            .frame(width: 6, height: 6)
                    }
                }
                .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue("\(position + 1) of \(pages.count)")
            Spacer(minLength: 0)

            Button { step(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 36)
                    .contentShape(Rectangle())
            }
            .disabled(position >= pages.count - 1)
            .accessibilityLabel("Next track")
            .accessibilityShowsLargeContentViewer()
        }
        .buttonStyle(.borderless)
    }

    private func title(for page: Int) -> String {
        page == Self.masterPage ? "Master" : model.project.tracks[page].name
    }

    private func step(_ delta: Int) {
        guard let i = pages.firstIndex(of: currentPage) else { return }
        let next = min(max(0, i + delta), pages.count - 1)
        guard next != i else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { model.mixPage = pages[next] }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private struct TrackID: Identifiable {
        let id: Int
    }
}

// MARK: - Pinned pieces

/// Smaller version of the record-mode card: S and the waveform. Drag the
/// waveform sideways to scrub. When the track can't be heard, a line under it
/// says why, and tapping that makes it heard again.
struct CompactTrackCard: View {
    @Bindable var model: ProjectViewModel
    let index: Int
    @State private var scrubStart: Double?
    /// Resets by itself when the drag is taken away (a call, a system
    /// gesture), which never reaches `onEnded`.
    @GestureState private var isScrubbing = false

    private var track: Track { model.project.tracks[index] }

    /// An empty track is silent anyway.
    private var silence: TrackSilence? { track.isEmpty ? nil : model.project.silence(of: index) }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                // Its touch area reaches the card's edge and halfway to the waveform.
                ToggleChip(title: "S", isOn: track.solo, onColor: .yellow, accessibilityName: "Solo \(track.name)",
                           reach: EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 5)) {
                    model.toggleSolo(index)
                }
                .padding(EdgeInsets(top: -8, leading: -10, bottom: -8, trailing: -5))
                waveform
            }
            .frame(height: 40)
            if let silence { silenceButton(silence) }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Color(uiColor: .secondarySystemGroupedBackground)))
        .animation(.easeOut(duration: 0.2), value: silence)
    }

    private var waveform: some View {
        WaveformView(
            peaks: model.peaks[index],
            clock: model.clock,
            pointsPerSecond: WaveformView.defaultPointsPerSecond * model.effectiveZoom,
            color: model.project.isAudible(index) ? .primary : .secondary,
            beatGrid: model.beatGrid
        )
        .overlay {
            if track.isEmpty {
                // On a small capsule, so the playhead doesn't run through it.
                Text("Empty")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color(uiColor: .secondarySystemGroupedBackground)))
                    .allowsHitTesting(false)
            }
        }
        .background(RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous).fill(Color(uiColor: .tertiarySystemFill).opacity(0.5)))
        .clipShape(RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous))
        .contentShape(Rectangle())
        .highPriorityGesture(scrub)
        .onChange(of: isScrubbing) { _, scrubbing in
            if !scrubbing { endScrub() }
        }
        .onDisappear { endScrub() }
    }

    private var scrub: some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($isScrubbing) { _, state, _ in state = true }
            .onChanged { g in
                if scrubStart == nil {
                    scrubStart = model.playhead
                    model.beginScrub()
                }
                model.scrub(to: (scrubStart ?? 0) - Double(g.translation.width / (WaveformView.defaultPointsPerSecond * model.effectiveZoom)))
            }
            .onEnded { _ in endScrub() }
    }

    private func endScrub() {
        guard scrubStart != nil else { return }
        scrubStart = nil
        model.endScrub()
    }

    // MARK: Why it's silent

    private func silenceButton(_ silence: TrackSilence) -> some View {
        Button {
            makeHeard(silence)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "speaker.slash.fill")
                    .foregroundStyle(.secondary)
                Text(reason(silence))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.leading)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(uiColor: .tertiarySystemFill)))
            // 44 pt to touch, into the card's own padding.
            .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .transition(.opacity)
    }

    private func reason(_ silence: TrackSilence) -> String {
        switch silence {
        case .muted:
            return "Muted. Tap to unmute"
        case .othersSoloed(let soloed):
            let names = soloed.map { model.project.tracks[$0].name }
            switch names.count {
            case 1: return "Silent: \(names[0]) is soloed. Tap to turn solo off"
            case 2: return "Silent: \(names[0]) and \(names[1]) are soloed. Tap to turn solo off"
            default: return "Silent: the other tracks are soloed. Tap to turn solo off"
            }
        }
    }

    private func makeHeard(_ silence: TrackSilence) {
        switch silence {
        case .muted: model.toggleMute(index)
        case .othersSoloed(let soloed): soloed.forEach { model.toggleSolo($0) }
        }
        UISelectionFeedbackGenerator().selectionChanged()
    }
}

/// Master page header: overall level (Developer Mode).
struct MasterSummaryCard: View {
    @Bindable var model: ProjectViewModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "slider.horizontal.3")
                .foregroundStyle(.secondary)
            Text("All tracks")
                .font(.subheadline.weight(.semibold))
            Spacer()
            HorizontalMeter(level: model.meterLevels[MeterStore.masterIndex]) {
                model.resetClip(MeterStore.masterIndex)
            }
            .frame(width: 120)
        }
        .padding(.horizontal, 14)
        .frame(height: 60)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous).fill(Color(uiColor: .secondarySystemGroupedBackground)))
    }
}

/// Transport for mixing: where the playhead is in the song, and one line with
/// the time, return to start, back/forward 15 s, play/pause, and the metronome
/// while it's on, since it clicks along here too.
struct CompactTransport: View {
    @Bindable var model: ProjectViewModel

    var body: some View {
        VStack(spacing: 0) {
            if model.hasAnyAudio { SongPosition(model: model, barOnly: true) }
            controls
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Text(TimeFormat.precise(model.playhead))
                .font(.system(.body, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(minWidth: 60, maxWidth: 84, alignment: .leading)
                .layoutPriority(1)
                .modifier(PlayheadAccessibility(model: model))
            Spacer(minLength: 0)
            if model.project.metronome.enabled {
                MetronomeModeButton(model: model, iconOnly: true)
                    .transition(.opacity)
            }
            button("backward.end.fill", "Return to start") { model.returnToStart() }
            button("gobackward.15", "Skip back 15 seconds") { model.skip(by: -15) }
            Button {
                model.togglePlay()
            } label: {
                Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 36))
                    .symbolRenderingMode(.hierarchical)
                    .frame(width: 52, height: 44)
            }
            .disabled(!model.hasAnyAudio || (model.isSaving && !model.isPlaying))
            .accessibilityShowsLargeContentViewer()
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
            .accessibilityAddTraits(model.isPlaying ? [] : .startsMediaSession)
            button("goforward.15", "Skip forward 15 seconds") { model.skip(by: 15) }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.primary)
        .animation(.easeOut(duration: 0.2), value: model.project.metronome.enabled)
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .frame(width: 44, height: 44)
        }
        .disabled(!model.canMovePlayhead)
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer()
    }
}

// MARK: - Pages

/// All controls for one track, as native-style horizontal sliders.
struct TrackMixPage: View {
    @Bindable var model: ProjectViewModel
    let index: Int
    let onAdvanced: () -> Void

    /// Beside the pinned column on an iPhone SE held sideways.
    @State private var isNarrow = false

    private var track: Track { model.project.tracks[index] }
    private var name: String { track.name }

    var body: some View {
        List {
            // First, because balancing the volumes is most of mixing.
            levelSection

            if track.isDrums {
                Section {
                    if isNarrow {
                        // "Hand Percussion" would be cut off side by side.
                        Picker("Kit", selection: Binding(get: { track.drumKit }, set: { model.setDrumKit(index, $0) })) {
                            ForEach(DrumKit.menuOrder) { Text($0.displayName).tag($0) }
                        }
                        .disabled(model.isRecording)
                    } else {
                        DrumKitPicker(kit: track.drumKit) { model.setDrumKit(index, $0) }
                            .disabled(model.isRecording)
                            // The page's full width: "Hand Percussion" doesn't fit
                            // a row's on the smallest iPhones.
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                } header: {
                    Text("Drum Kit")
                } footer: {
                    Text(track.drumKit.isStudio
                         ? "Tight is dry and punchy; Roomy keeps the sound of the room. Changing either re-plays every hit on this track."
                         : "Changing the kit re-plays every hit on this track with the new sounds.")
                }
            } else {
            Section {
                Toggle(isOn: Binding(
                    get: { track.isCleanupOn },
                    set: { _ in model.toggleCleanup(index) }
                )) {
                    HStack {
                        Text("Clean Up")
                        if let progress = model.cleanupProgress[index] {
                            ProgressView(value: progress)
                                .progressViewStyle(.circular)
                                .controlSize(.small)
                                .padding(.leading, 4)
                        }
                    }
                }
                .disabled(track.isEmpty)
                if track.isCleanupOn {
                    SliderRow(title: "Amount", value: percent(track.cleanup)) {
                        MacroSlider(label: "\(name) Clean Up amount", value: Binding(
                            get: { track.cleanup },
                            set: { model.setCleanup(index, $0) }
                        ), defaultValue: Track.defaultCleanupLevel)
                    }
                }
            } footer: {
                Text("Reduces background noise, harsh \"s\" sounds and room echo. Works best on voice.")
            }
            }

            Section("Tone") {
                eqRow("High", band: 2, value: track.eqHigh) { model.setEQ(index, high: $0) }
                eqRow("Mid", band: 1, value: track.eqMid) { model.setEQ(index, mid: $0) }
                eqRow("Low", band: 0, value: track.eqLow) { model.setEQ(index, low: $0) }
            }

            Section {
                SliderRow(title: "Compressor", value: track.isCompressorCustom ? "Custom" : percent(track.compressor)) {
                    MacroSlider(label: "\(name) Compressor", value: Binding(
                        get: { track.compressor },
                        set: { model.setCompressor(index, $0) }
                    ), defaultValue: Track.defaultCompressor, isCustom: track.isCompressorCustom)
                }
                SliderRow(title: "Space", value: track.isSpaceCustom ? "Custom" : percent(track.space)) {
                    MacroSlider(label: "\(name) Space", value: Binding(
                        get: { track.space },
                        set: { model.setSpace(index, $0) }
                    ), isCustom: track.isSpaceCustom)
                }
                if model.developerMode && model.settings.warmthEnabled {
                    SliderRow(title: "Warmth", value: percent(track.warmth)) {
                        MacroSlider(label: "\(name) Warmth", value: Binding(
                            get: { track.warmth },
                            set: { model.setWarmth(index, $0) }
                        ))
                    }
                }
            } header: {
                Text("Character")
            } footer: {
                Text("Compressor evens out loud and quiet parts. Space adds reverb, like a room around the sound.")
            }

            if model.developerMode {
                Section {
                    Button("Advanced Controls…", action: onAdvanced)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .onGeometryChange(for: Bool.self, of: { $0.size.width < 340 }) { isNarrow = $0 }
    }

    private var levelSection: some View {
        Section {
            SliderRow(title: "Volume", value: SliderSpeech.shortDB(MacroCurves.volumeDB(track.volume))) {
                VolumeFader(label: "\(name) Volume", value: Binding(
                    get: { track.volume },
                    set: { model.setVolume(index, $0) }
                ))
            }
            if model.developerMode {
                HorizontalMeter(level: model.meterLevels[index]) { model.resetClip(index) }
                    .frame(height: 22)
            }
        } header: {
            Text("Level")
        } footer: {
            Text("0 dB means unchanged, here and under Tone.")
        }
    }

    /// `band` counts from low to high. "Custom" shows only on a band whose
    /// Advanced Controls no longer match its slider.
    private func eqRow(_ title: String, band: Int, value: Double, set: @escaping (Double) -> Void) -> some View {
        let isCustom = model.isEQBandCustom(index, band: band)
        return SliderRow(title: title, value: isCustom ? "Custom" : SliderSpeech.shortDB(MacroCurves.eqGainDB(value))) {
            CenteredSlider(label: "\(name) \(title)", value: Binding(get: { value }, set: set), isCustom: isCustom)
        }
    }

    private func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
}

/// Master volume (Developer Mode).
struct MasterMixPage: View {
    @Bindable var model: ProjectViewModel

    var body: some View {
        List {
            Section {
                SliderRow(title: "Master Volume", value: SliderSpeech.shortDB(MacroCurves.volumeDB(model.project.masterVolume))) {
                    VolumeFader(label: "Master volume", value: Binding(
                        get: { model.project.masterVolume },
                        set: { model.setMasterVolume($0) }
                    ))
                }
                HorizontalMeter(level: model.meterLevels[MeterStore.masterIndex]) {
                    model.resetClip(MeterStore.masterIndex)
                }
                .frame(height: 22)
            } footer: {
                Text("A limiter on the master keeps the mix from clipping.")
            }
        }
        .listStyle(.insetGrouped)
    }
}

/// Settings-style row: title and value on one line, slider underneath.
struct SliderRow<Slider: View>: View {
    let title: String
    let value: String
    @ViewBuilder let slider: () -> Slider

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(value)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .accessibilityHidden(true)
            slider()
        }
        .padding(.vertical, 2)
    }
}

/// Peak/RMS level bar with a sticky clip light (tap to reset).
struct HorizontalMeter: View {
    let level: MeterStore.Level
    let onResetClip: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(uiColor: .tertiarySystemFill))
                    Capsule()
                        .fill(gradient)
                        .frame(width: geo.size.width * Self.fraction(level.peak))
                        .opacity(0.35)
                    Capsule()
                        .fill(gradient)
                        .frame(width: geo.size.width * Self.fraction(level.rms))
                }
            }
            .frame(height: 6)
            Circle()
                .fill(level.clipped ? Color.red : Color(uiColor: .tertiarySystemFill))
                .frame(width: 8, height: 8)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onResetClip)
        .accessibilityElement()
        .accessibilityLabel("Level")
        .accessibilityValue(level.clipped ? "Clipped" : SliderSpeech.decibels(MacroCurves.gainToDB(Double(level.peak))))
    }

    private var gradient: LinearGradient {
        LinearGradient(colors: [.green, .green, .yellow, .red], startPoint: .leading, endPoint: .trailing)
    }

    /// -60...0 dBFS mapped to 0...1.
    static func fraction(_ amplitude: Float) -> CGFloat {
        guard amplitude > 0 else { return 0 }
        let db = 20 * log10(Double(amplitude))
        return CGFloat(min(1, max(0, (db + 60) / 60)))
    }
}
