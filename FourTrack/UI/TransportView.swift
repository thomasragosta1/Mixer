import SwiftUI
import FourTrackCore

/// Bottom transport: time readout with the song's position bar, return to
/// start, skip back/forward 15 s, play/pause, a line that says what Record
/// will do, and the big red record button. Kept short: on the smallest iPhones
/// every point here is one less for the tracks.
struct TransportView: View {
    @Bindable var model: ProjectViewModel
    var recordSize: CGFloat = 80

    var body: some View {
        VStack(spacing: 2) {
            if !model.isSimple {
                MetronomeBar(model: model)
                    .padding(.bottom, 2)
            }

            SongPosition(model: model)

            HStack(spacing: 0) {
                transportButton("backward.end.fill", label: "Return to start") { model.returnToStart() }
                transportButton("gobackward.15", label: "Skip back 15 seconds") { model.skip(by: -15) }
                Button {
                    model.togglePlay()
                } label: {
                    Image(systemName: model.isPlaying || model.isRecording ? "pause.fill" : "play.fill")
                        .font(.system(size: 34))
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(model.isPlaying || model.isRecording ? "Pause" : "Play")
                .accessibilityAddTraits(model.isPlaying || model.isRecording ? [] : .startsMediaSession)
                .accessibilityShowsLargeContentViewer()
                .disabled(!model.hasAnyAudio && !model.isRecording)
                transportButton("goforward.15", label: "Skip forward 15 seconds") { model.skip(by: 15) }
                Color.clear.frame(height: 44).frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .disabled(model.isSaving)

            RecordArea(model: model, size: recordSize)
        }
        .padding(.horizontal)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func transportButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .disabled(model.isRecording || !model.canMovePlayhead)
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer()
    }
}

/// The red button, and above it one quiet line that says what it will do
/// ("Replaces Guitar from 0:00"). The line keeps its room while recording, so
/// nothing moves under the thumb.
private struct RecordArea: View {
    let model: ProjectViewModel
    let size: CGFloat

    var body: some View {
        VStack(spacing: 2) {
            Text(caption.isEmpty ? " " : caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .opacity(model.isRecording ? 0 : 1)
                .accessibilityHidden(model.isRecording || caption.isEmpty)
            RecordButton(isRecording: model.isRecording, size: size) {
                model.toggleRecord()
            }
            .accessibilityIdentifier("recordButton")
            .accessibilityHint(model.isRecording ? "" : caption)
            .disabled(model.isSaving)
            .overlay(alignment: .trailing) {
                if model.isSaving {
                    ProgressView().offset(x: 56)
                }
            }
        }
    }

    private var caption: String { model.recordCaption }
}

/// The time readout, and under it a thin bar that shows where that is in the
/// song and how long the song is. Drag anywhere on it, sideways, to move
/// through the whole song. Nothing but the time while there is no song yet or
/// while recording.
struct SongPosition: View {
    let model: ProjectViewModel
    /// The drum and mixing screens have their own time readout.
    var barOnly = false
    @State private var barWidth: CGFloat = 0
    /// The playhead when the drag began.
    @State private var dragStart: Double?
    /// Resets by itself when the drag is taken away (a call, a system gesture).
    @GestureState private var isDragging = false

    private static let thumb: CGFloat = 9

    private var showsBar: Bool { model.duration > 0 && !model.isRecording }

    var body: some View {
        Group {
            if barOnly {
                // First in line: on the mixing screen a swipe turns the page.
                barAndLength
                    .frame(minHeight: 20)
                    .contentShape(Rectangle().inset(by: -4))
                    .highPriorityGesture(barDrag, including: showsBar ? .all : .subviews)
                    .onChange(of: isDragging) { _, dragging in
                        if !dragging { dragEnded() }
                    }
            } else {
                VStack(spacing: 0) {
                    readout
                    barAndLength
                        .frame(minHeight: 14)
                }
                .overlay {
                    // The whole block takes the drag: the bar alone is far too thin for a thumb.
                    if showsBar {
                        AxisPan(axis: .horizontal, onChanged: { dragged(by: $0) }, onEnded: { dragEnded() }, onDoubleTap: nil)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
        .onChange(of: showsBar) { _, shows in
            if !shows { dragEnded() }
        }
        .onDisappear { dragEnded() }
    }

    /// Keeps its room while it isn't shown.
    private var barAndLength: some View {
        HStack(spacing: 8) {
            bar
            Text(TimeFormat.duration(model.duration))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .opacity(showsBar ? 1 : 0)
        .accessibilityHidden(true)
    }

    private var barDrag: some Gesture {
        DragGesture(minimumDistance: 4)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { dragged(by: $0.translation.width) }
            .onEnded { _ in dragEnded() }
    }

    private var readout: some View {
        Text(model.isCountingIn ? "Count-in" : TimeFormat.precise(model.playhead))
            .font(.system(size: 28, weight: .light, design: .rounded).monospacedDigit())
            .foregroundStyle(model.isRecording ? .red : .primary)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(model.isRecording ? "Recording time" : "Playhead")
            .accessibilityValue(spokenPosition)
            // Swipe up or down to move the playhead 5 seconds.
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: model.skip(by: 5)
                case .decrement: model.skip(by: -5)
                @unknown default: break
                }
            }
    }

    private var spokenPosition: String {
        let now = TimeFormat.duration(model.playhead)
        return showsBar ? "\(now) of \(TimeFormat.duration(model.duration))" : now
    }

    private var bar: some View {
        let fraction = model.duration > 0 ? min(1, max(0, model.playhead / model.duration)) : 0
        let x = CGFloat(fraction) * max(0, barWidth - Self.thumb)
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(Color(uiColor: .systemFill))
                .frame(height: 3)
            Capsule()
                .fill(Color.secondary)
                .frame(width: x + Self.thumb / 2, height: 3)
            Circle()
                .fill(Color.accentColor)
                .frame(width: Self.thumb, height: Self.thumb)
                .offset(x: x)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { barWidth = $0 }
    }

    private func dragged(by dx: CGFloat) {
        guard showsBar, !model.isSaving, barWidth > Self.thumb else { return }
        if dragStart == nil {
            dragStart = model.playhead
            model.beginScrub()
        }
        let before = model.playhead
        model.scrub(to: (dragStart ?? 0) + Double(dx / (barWidth - Self.thumb)) * model.duration)
        // Ends of the song only: whole bars fly past too fast here to tick.
        Haptics.scrubTick(from: before, to: model.playhead, grid: nil, end: model.duration)
    }

    private func dragEnded() {
        guard dragStart != nil else { return }
        dragStart = nil
        model.endScrub()
    }
}

/// Voice Memos-style record button: white ring, red circle that becomes a
/// rounded square while recording.
struct RecordButton: View {
    let isRecording: Bool
    var size: CGFloat = 80
    let action: () -> Void

    init(isRecording: Bool, size: CGFloat = 80, action: @escaping () -> Void) {
        self.isRecording = isRecording
        self.size = size
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            let k = size / 80
            ZStack {
                Circle()
                    .strokeBorder(Color(uiColor: .systemGray3), lineWidth: 4 * k)
                    .frame(width: 72 * k, height: 72 * k)
                RoundedRectangle(cornerRadius: isRecording ? 8 * k : 29 * k, style: .continuous)
                    .fill(Color.red)
                    .frame(width: (isRecording ? 30 : 58) * k, height: (isRecording ? 30 : 58) * k)
                    .animation(.spring(response: 0.3, dampingFraction: 0.8), value: isRecording)
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isRecording ? "Stop recording" : "Record")
        // VoiceOver stops talking at once, so its voice isn't in the take.
        .accessibilityAddTraits(isRecording ? [] : .startsMediaSession)
    }
}
