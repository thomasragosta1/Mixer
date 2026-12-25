import SwiftUI
import FourTrackCore

/// One track as an iOS-style card: name, M/S and the Cleanup pill on the
/// left, waveform with the playhead on the right. Tap the card to arm it;
/// drag the waveform sideways to scrub. In Simple projects the card has no
/// M/S and a volume bar runs along its bottom instead.
struct TrackRowView<Scrub: ViewModifier, Hold: ViewModifier>: View {
    @Bindable var model: ProjectViewModel
    let index: Int
    let onScrub: Scrub
    /// Goes on the card without its volume bar, so holding the fader never
    /// picks up the card (iOS 17; later versions tell the touches apart).
    let onHold: Hold
    @State private var renaming = false
    @State private var draftName = ""

    static func cardHeight(simple: Bool) -> CGFloat { simple ? 136 : 112 }

    private var track: Track { model.project.tracks[index] }
    private var isArmed: Bool { model.armedTrack == index }
    /// This lane draws the take in progress (until it has been saved).
    private var isLive: Bool { model.liveTrack == index }

    /// The left column reaches from the card's edge to halfway to the waveform.
    private static var columnWidth: CGFloat { 110 }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                controls
                waveform
                    .padding(.leading, 6)
                    .padding(.trailing, 12)
                    .padding(.top, 12)
                    .padding(.bottom, model.isSimple ? 0 : 12)
            }
            .contentShape(Rectangle())
            .modifier(onHold)
            if model.isSimple {
                volumeBar
                    .padding(.horizontal, 12)
                    .padding(.bottom, 2)
            }
        }
        .frame(height: Self.cardHeight(simple: model.isSimple))
        .background(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                .strokeBorder(Color.red.opacity(isArmed ? 0.85 : 0), lineWidth: 2)
        )
        .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
        .onTapGesture { arm() }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isArmed ? .isSelected : [])
        .accessibilityAction(named: "Arm for recording") { model.arm(index) }
        .alert("Rename Track", isPresented: $renaming) {
            TextField("Name", text: $draftName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.rename(track: index, to: draftName) }
        }
        .selectsName(whenRenaming: renaming)
    }

    /// Simple mode's only mix control: the track's volume, full width.
    private var volumeBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VolumeFader(label: "\(track.name) Volume", value: Binding(
                get: { track.volume },
                set: { model.setVolume(index, $0) }
            ))
            Text(SliderSpeech.shortDB(MacroCurves.volumeDB(track.volume)))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 48, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .frame(height: 44)
    }

    private func arm() {
        if !isArmed && !model.isRecording { Haptics.slot.selectionChanged() }
        model.arm(index)
    }

    private var waveform: some View {
        WaveformView(
            peaks: model.peaks[index],
            livePeaks: isLive ? model.livePeaks : [],
            liveStart: model.recordingStartSeconds,
            showsLive: isLive && !model.isCountingIn,
            liveIsGrowing: model.isRecording,
            clock: model.clock,
            // All lanes share one anchor so they stay aligned: the right edge
            // while recording (newest audio enters from the right), the center
            // otherwise.
            anchor: model.isRecording ? 1 : 0.5,
            showsPlayheadLine: !model.isRecording,
            pointsPerSecond: WaveformView.defaultPointsPerSecond * model.effectiveZoom,
            color: model.project.isAudible(index) ? .primary : .secondary,
            beatGrid: model.beatGrid
        )
        .overlay {
            if track.isEmpty && !isLive {
                Text(isArmed ? "Ready to record" : "Empty")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color(uiColor: .secondarySystemGroupedBackground)))
                    .allowsHitTesting(false)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous)
                .fill(Color(uiColor: .tertiarySystemFill).opacity(0.5))
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous))
        .contentShape(Rectangle())
        // The scrub only follows sideways drags; vertical ones scroll the list.
        .modifier(onScrub)
    }

    /// Name, M / S and the pill. Together their touch areas fill the column to
    /// the card's edge, each reaching halfway into the gap to the next, so a
    /// near miss still lands on the control it was aimed at.
    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            nameButton
            if !model.isSimple {
                HStack(spacing: 0) {
                    ToggleChip(title: "M", isOn: track.mute, onColor: .orange, accessibilityName: "Mute \(track.name)",
                               reach: EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 3)) {
                        model.toggleMute(index)
                    }
                    ToggleChip(title: "S", isOn: track.solo, onColor: .yellow, accessibilityName: "Solo \(track.name)",
                               reach: EdgeInsets(top: 4, leading: 3, bottom: 4, trailing: 12)) {
                        model.toggleSolo(index)
                    }
                }
            }
            pill
        }
        .frame(width: Self.columnWidth, alignment: .leading)
        // Anything else in the column (Clean Up while it can't be used) does
        // nothing, instead of arming the track.
        .contentShape(Rectangle())
        .onTapGesture {}
    }

    /// Tapping the name of another track arms it, like tapping anywhere on its
    /// card; tapping the armed track's name renames it.
    private var nameButton: some View {
        Button {
            if isArmed {
                draftName = track.name
                renaming = true
            } else {
                arm()
            }
        } label: {
            HStack(spacing: 5) {
                if isArmed {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                }
                Text(track.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(.primary)
            }
            .frame(height: 20)
            .padding(EdgeInsets(top: model.isSimple ? 25 : 12, leading: 12, bottom: 4, trailing: 6))
            .frame(width: Self.columnWidth, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(track.name)\(isArmed ? ", armed" : "")")
        .accessibilityHint(isArmed ? "Renames the track" : "Arms the track for recording")
    }

    private var pillReach: EdgeInsets {
        EdgeInsets(top: 4, leading: 12, bottom: model.isSimple ? 13 : 12, trailing: 12)
    }

    @ViewBuilder
    private var pill: some View {
        if track.isDrums {
            KitMenu(kit: track.drumKit, reach: pillReach) { model.setDrumKit(index, $0) }
                .disabled(!model.canEditDrums)
        } else {
            CleanupToggle(
                isOn: track.isCleanupOn,
                progress: model.cleanupProgress[index],
                trackName: track.name,
                reach: pillReach
            ) {
                if !track.isCleanupOn { Hints.shared.request(.cleanUpIsForVoices) }
                model.toggleCleanup(index)
            }
            .disabled(track.isEmpty || model.isRecording)
        }
    }
}

/// Thin pill under M / S on drum tracks showing the kit; tap to change it.
struct KitMenu: View {
    let kit: DrumKit
    /// Invisible touch area around the pill.
    var reach = EdgeInsets()
    let onChange: (DrumKit) -> Void

    var body: some View {
        Menu {
            Picker("Kit", selection: Binding(get: { kit }, set: onChange)) {
                ForEach(DrumKit.menuOrder) { Text($0.displayName).tag($0) }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.grid.3x2.fill")
                Text(kit.displayName)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Color.primary)
            .frame(width: 86, height: 24)
            .background(Capsule().fill(Color(uiColor: .tertiarySystemFill)))
            .padding(reach)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Drum kit")
        .accessibilityValue(kit.displayName)
        .accessibilityShowsLargeContentViewer {
            Label("Drum kit: \(kit.displayName)", systemImage: "square.grid.3x2.fill")
        }
    }
}

/// Long thin on/off button for Clean Up, under M / S. Shows render progress
/// while the cleaned copy is being made.
struct CleanupToggle: View {
    let isOn: Bool
    let progress: Double?
    let trackName: String
    /// Invisible touch area around the pill.
    var reach = EdgeInsets()
    let action: () -> Void

    private var isWorking: Bool { progress != nil && isOn }
    private var title: String { isWorking ? "Cleaning…" : "Clean Up" }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(isOn ? Color.accentColor : Color(uiColor: .tertiarySystemFill))
                if let progress, isOn {
                    GeometryReader { geo in
                        Capsule()
                            .fill(Color.white.opacity(0.35))
                            .frame(width: geo.size.width * progress)
                    }
                }
                // One piece of text, symbol included, so it shrinks as one at
                // larger text sizes instead of being cut to "Clean…".
                // While it's working the filling pill says enough by itself.
                (isWorking ? Text(title) : Text("\(Image(systemName: "wand.and.stars")) \(title)"))
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .foregroundStyle(isOn ? Color.white : Color.primary)
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity)
            }
            .frame(width: 86, height: 24)
            .clipShape(Capsule())
            .padding(reach)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clean Up \(trackName)")
        .accessibilityValue(isOn ? (isWorking ? "On, processing" : "On") : "Off")
        .accessibilityShowsLargeContentViewer {
            Label("Clean Up \(trackName): \(isOn ? "On" : "Off")", systemImage: "wand.and.stars")
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The small M / S buttons. Large enough to hit with a thumb.
struct ToggleChip: View {
    let title: String
    let isOn: Bool
    let onColor: Color
    let accessibilityName: String
    /// Invisible touch area around the chip.
    var reach = EdgeInsets()
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.bold))
                .frame(width: 40, height: 28)
                .foregroundStyle(isOn ? Color.black : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isOn ? onColor : Color(uiColor: .tertiarySystemFill))
                )
                .padding(reach)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityName)
        .accessibilityShowsLargeContentViewer { Text(accessibilityName) }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
