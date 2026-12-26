import SwiftUI
import UIKit
import FourTrackCore

/// Everything about the click in one place: tempo, tap tempo, count-in,
/// click volume and step size. Opened by tapping the tempo in the metronome
/// row. Changes apply at once, also while the click is running.
struct MetronomeSheet: View {
    let model: ProjectViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var taps = TapTempo()

    private var m: MetronomeSettings { model.project.metronome }

    private static let tempos = Array(Int(MetronomeSettings.bpmRange.lowerBound)...Int(MetronomeSettings.bpmRange.upperBound))

    var body: some View {
        NavigationStack {
            Form {
                tempoSection
                beatSection
                clickSection
            }
            // A take is being written; the row behind is off then, too.
            .disabled(model.isSaving)
            .navigationTitle("Metronome")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
    }

    // MARK: Sections

    private var tempoSection: some View {
        Section {
            HStack(spacing: 12) {
                Picker("Tempo", selection: tempo) {
                    ForEach(Self.tempos, id: \.self) { Text("\($0) BPM").tag($0) }
                }
                .pickerStyle(.wheel)
                .labelsHidden()
                .frame(maxWidth: .infinity)
                .frame(height: 132)
                tapButton
            }
        } footer: {
            Text(m.beatUnit == 8
                 ? "Or tap along with the song. In \(m.timeSignature.label) the tempo counts eighth notes."
                 : "Or tap along with the song.")
        }
    }

    private var tapButton: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            if let bpm = taps.tap(at: ProcessInfo.processInfo.systemUptime) {
                model.setMetronome { $0.bpm = bpm }
            }
        } label: {
            Text("Tap")
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(width: 88, height: 88)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: Theme.cardRadius))
        .accessibilityLabel("Tap tempo")
        .accessibilityHint("Tap three times or more, in time with the song.")
    }

    private var beatSection: some View {
        Section {
            Picker("Time signature", selection: signature) {
                ForEach(TimeSignature.quick + TimeSignature.more, id: \.self) { Text($0.label).tag($0) }
            }
            Picker("Count-in", selection: countIn) {
                Text("None").tag(0)
                Text("1 bar").tag(1)
                Text("2 bars").tag(2)
            }
        } footer: {
            Text("The count-in plays before recording starts, while the metronome is on.")
        }
    }

    private var clickSection: some View {
        Section {
            SliderRow(title: "Click volume", value: "\(Int((m.volume * 100).rounded()))%") {
                MacroSlider(label: "Click volume", value: volume, defaultValue: 0.6)
            }
            Stepper(value: step, in: MetronomeSettings.tempoStepRange, step: 1) {
                LabeledContent("Tempo arrows step", value: "\(Int(m.tempoStep)) BPM")
            }
        } footer: {
            Text("Tap the metronome button for Click, Silent (beats shown, no sound) or Off. Hold a tempo arrow to change the tempo 1 BPM at a time. The click is never part of an export.")
        }
    }

    // MARK: Values

    private var tempo: Binding<Int> {
        Binding(
            get: { Int(m.bpm.rounded()) },
            set: { v in model.setMetronome { $0.bpm = Double(v) } }
        )
    }

    private var signature: Binding<TimeSignature> {
        Binding(get: { m.timeSignature }, set: { model.setTimeSignature($0) })
    }

    private var countIn: Binding<Int> {
        Binding(get: { m.countInBars }, set: { v in model.setMetronome { $0.countInBars = v } })
    }

    private var volume: Binding<Double> {
        Binding(get: { m.volume }, set: { v in model.setMetronome { $0.volume = v } })
    }

    private var step: Binding<Double> {
        Binding(get: { m.tempoStep }, set: { v in model.setMetronome { $0.tempoStep = v } })
    }
}
