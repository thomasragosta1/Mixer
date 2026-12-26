import SwiftUI
import UIKit
import FourTrackCore

/// The metronome, kept to one row:
/// - the mode button cycles Click → Silent (beats shown, no sound) → Off;
///   switching it on starts it keeping time at once, on its own or with the song,
/// - the time signature cycles 4/4 → 3/4 → 2/4 (press and hold for more),
/// - the arrows change the tempo by the project's step (press and hold for 1 BPM steps),
/// - the tempo itself opens the metronome sheet: an exact tempo, tap tempo, count-in, click volume,
/// - the beat lights pulse in time whenever the metronome runs.
///
/// Every control is drawn 32 pt tall but can be touched over 44 pt, reaching
/// into the gaps between them and the space above and below the row.
struct MetronomeBar: View {
    @Bindable var model: ProjectViewModel

    /// How tall the row is drawn, and how far each control reaches past its drawing.
    static let height: CGFloat = 32
    static let reach: CGFloat = 3

    private var m: MetronomeSettings { model.project.metronome }

    var body: some View {
        HStack(spacing: 0) {
            MetronomeModeButton(model: model)
            signatureButton
            TempoArrow(systemName: "chevron.left", label: "Slower") {
                model.nudgeTempo(-1, fine: $0)
            }
            tempoButton
            TempoArrow(systemName: "chevron.right", label: "Faster") {
                model.nudgeTempo(1, fine: $0)
            }
            Spacer(minLength: 2)
            if m.enabled || model.isPreviewingClick {
                BeatLights(
                    metronome: m,
                    clock: model.isPreviewingClick ? model.previewClock : model.clock,
                    anchor: { model.beatAnchor },
                    emphasized: m.mode == .visual
                )
                .frame(maxWidth: 64)
                .padding(.trailing, Self.reach)
                .transition(.opacity)
            }
        }
        // The touch areas stick out of the row without taking up room.
        .padding(.horizontal, -Self.reach)
        .padding(.vertical, (Self.height - SliderMetrics.hitTarget) / 2)
        // Usable while recording too: switch the click on, or change tempo, mid-take.
        .disabled(model.isSaving)
        .animation(.easeOut(duration: 0.2), value: m.mode)
    }

    /// The tempo. Tap it to set it exactly, or to reach the other click settings.
    private var tempoButton: some View {
        Button {
            // `ProjectView` shows it, so it stays open when the phone is
            // turned and this row is laid out anew.
            model.showingMetronome = true
        } label: {
            VStack(spacing: -2) {
                Text("\(Int(m.bpm))")
                    .font(.system(.body, design: .rounded).weight(.semibold).monospacedDigit())
                Text("BPM")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Color.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: 40, height: SliderMetrics.hitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tempo")
        .accessibilityValue("\(Int(m.bpm)) beats per minute")
        .accessibilityHint("Opens tap tempo, count-in and click volume. Swipe up or down to change the tempo by 1.")
        // Single steps here; the arrows take the big ones.
        .accessibilityAdjustableAction { direction in
            model.nudgeTempo(direction == .increment ? 1 : -1, fine: true)
        }
        .accessibilityShowsLargeContentViewer { Text("\(Int(m.bpm)) BPM") }
    }

    /// Tap cycles the common signatures; press and hold opens the rest.
    private var signatureButton: some View {
        Menu {
            Section("Common") {
                ForEach(TimeSignature.quick, id: \.self) { signatureChoice($0) }
            }
            Section("More") {
                ForEach(TimeSignature.more, id: \.self) { signatureChoice($0) }
            }
        } label: {
            Text(m.timeSignature.label)
                .font(.system(.subheadline, design: .rounded).weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 4)
                .frame(width: 46, height: Self.height)
                .background(Capsule().fill(Color(uiColor: .tertiarySystemFill)))
                .padding(.horizontal, Self.reach)
                .frame(height: SliderMetrics.hitTarget)
                .contentShape(Rectangle())
        } primaryAction: {
            model.cycleTimeSignature()
            UISelectionFeedbackGenerator().selectionChanged()
        }
        .buttonStyle(.plain)
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in
            Haptics.hold()
            Hints.shared.dismiss(.metronomeHolds)
        })
        .accessibilityLabel("Time signature")
        .accessibilityValue(m.timeSignature.label)
        .accessibilityHint("Tap to cycle 4/4, 3/4 and 2/4. Press and hold for more.")
        .accessibilityShowsLargeContentViewer { Text("Time signature: \(m.timeSignature.label)") }
    }

    private func signatureChoice(_ signature: TimeSignature) -> some View {
        Button {
            model.setTimeSignature(signature)
        } label: {
            if signature == m.timeSignature {
                Label(signature.label, systemImage: "checkmark")
            } else {
                Text(signature.label)
            }
        }
    }
}

/// Click → Silent → Off, in the metronome row and (while it's on) in Mixing's
/// transport. After the song stops, the click rests with it: the button goes
/// quiet too, and one tap starts it ticking again.
struct MetronomeModeButton: View {
    @Bindable var model: ProjectViewModel
    /// Mixing's transport only has room for the symbol.
    var iconOnly = false

    private var mode: MetronomeMode { model.project.metronome.mode }

    var body: some View {
        Button {
            model.cycleMetronomeMode()
            UISelectionFeedbackGenerator().selectionChanged()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                if !iconOnly {
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(.horizontal, 6)
            .frame(width: iconOnly ? 38 : 76, height: MetronomeBar.height)
            .foregroundStyle(foreground)
            .background(Capsule().fill(background))
            .padding(.horizontal, MetronomeBar.reach)
            .frame(height: SliderMetrics.hitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Metronome")
        .accessibilityValue(mode == .on ? "Click on" : (mode == .visual ? "Silent, beats shown" : "Off"))
        .accessibilityHint(model.isClickResting ? "Not ticking now. Tap to start it again." : "Cycles click, silent and off")
        .accessibilityShowsLargeContentViewer { Label("Metronome: \(title)", systemImage: icon) }
    }

    private var icon: String {
        switch mode {
        case .on: return model.isClickResting ? "metronome" : "metronome.fill"
        case .visual: return "eye.fill"
        case .off: return "metronome"
        }
    }

    private var title: String {
        switch mode {
        case .on: return "Click"
        case .visual: return "Silent"
        case .off: return "Off"
        }
    }

    private var foreground: Color {
        switch mode {
        case .on: return model.isClickResting ? Color.accentColor : Color.white
        case .visual: return Color.accentColor
        case .off: return Color.secondary
        }
    }

    private var background: Color {
        let quiet = Color(uiColor: .tertiarySystemFill)
        switch mode {
        case .on: return model.isClickResting ? quiet : Color.accentColor
        case .visual: return model.isClickResting ? quiet : Color.accentColor.opacity(0.16)
        case .off: return quiet
        }
    }
}

/// An arrow that steps on tap and repeats fine steps while held.
struct TempoArrow: View {
    let systemName: String
    let label: String
    /// Called with `fine: false` for a tap, `fine: true` for each repeat while held.
    let onStep: (Bool) -> Void
    @State private var holdTask: Task<Void, Never>?
    @State private var didRepeat = false
    /// Resets by itself however the press ends. When a call or a scroll takes
    /// the touch away, SwiftUI never calls `onEnded`, and the repeats would run
    /// on to the slowest or fastest tempo.
    @GestureState private var pressed = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .bold))
            .frame(width: 36, height: MetronomeBar.height)
            .background(Capsule().fill(Color(uiColor: .tertiarySystemFill).opacity(pressed ? 1 : 0.6)))
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(pressed ? 0.92 : 1)
            .animation(.easeOut(duration: 0.1), value: pressed)
            .padding(.horizontal, MetronomeBar.reach)
            .frame(height: SliderMetrics.hitTarget)
            .contentShape(Rectangle())
            .gesture(press)
            .onChange(of: pressed) { _, down in
                if !down { stopRepeating() }
            }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { stopRepeating() }
            }
            .onDisappear { stopRepeating() }
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onStep(false) }
    }

    private var press: some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($pressed) { _, state, _ in state = true }
            .onChanged { _ in startRepeating() }
            .onEnded { _ in
                stopRepeating()
                if !didRepeat && isEnabled {
                    onStep(false)
                    UISelectionFeedbackGenerator().selectionChanged()
                }
            }
    }

    private func startRepeating() {
        guard holdTask == nil, isEnabled else { return }
        didRepeat = false
        holdTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(HoldRepeat.startDelay))
            guard !Task.isCancelled else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            Hints.shared.dismiss(.metronomeHolds)
            var step = 0
            while !Task.isCancelled {
                didRepeat = true
                onStep(true)
                UISelectionFeedbackGenerator().selectionChanged()
                try? await Task.sleep(for: .seconds(HoldRepeat.pause(after: step)))
                step += 1
            }
        }
    }

    private func stopRepeating() {
        holdTask?.cancel()
        holdTask = nil
    }
}

/// One light per beat; the current beat pulses (the downbeat in red).
struct BeatLights: View {
    let metronome: MetronomeSettings
    let clock: PlayheadClock
    /// The click's current grid anchor (it moves when the tempo changes mid-play).
    var anchor: () -> (seconds: Double, beat: Double) = { (0, 0) }
    /// Bigger lights when the metronome is silent and the lights are the only cue.
    var emphasized = false

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !clock.running)) { context in
            let position = clock.rawPosition(at: context.date)
            let a = anchor()
            let beats = a.beat + (position - a.seconds) * metronome.bpm / 60
            let whole = beats.rounded(.down)
            let n = Double(max(1, metronome.beatsPerBar))
            let beat = Int((whole.truncatingRemainder(dividingBy: n) + n).truncatingRemainder(dividingBy: n))
            let phase = beats - whole
            let count = max(1, metronome.beatsPerBar)
            let size: CGFloat = count > 6 ? 4 : (count > 4 ? 6 : (emphasized ? 10 : 8))
            HStack(spacing: count > 6 ? 1.5 : 4) {
                ForEach(0..<count, id: \.self) { i in
                    let active = clock.running && i == beat
                    Circle()
                        .fill(active ? (i == 0 ? Color.red : Color.accentColor) : Color.secondary.opacity(0.25))
                        .frame(width: size, height: size)
                        .scaleEffect(active ? 1 + 0.45 * (1 - phase) : 1)
                        .opacity(active ? 0.55 + 0.45 * (1 - phase) : 1)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
