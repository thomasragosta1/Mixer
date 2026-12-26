import SwiftUI
import UIKit
import FourTrackCore

/// Record mode while a drum track is armed. The screen is rebuilt around
/// playing: the lanes shrink to slim rows (still tappable to switch tracks),
/// the pads take most of the screen, and the transport becomes a compact
/// panel with the metronome on top. Press and hold a pad to adjust its sound.
struct DrumStudioView: View {
    @Bindable var model: ProjectViewModel
    let onDeleteTrack: (Int) -> Void
    @State private var editingPad: PadID?
    @State private var renamingTrack: Int?
    @State private var draftName = ""

    struct PadID: Identifiable { let id: Int }

    private var index: Int { model.armedTrack }
    private var track: Track { model.project.tracks[index] }

    /// Wider than tall (landscape, or an unfolded inner display): controls in
    /// a column on the left, the pads filling the right.
    @State private var isWide = false
    /// Not enough height for everything at full size (iPhone SE and mini, or
    /// landscape): slimmer rows, tighter gaps, and the pads may be smaller.
    @State private var isShort = false

    var body: some View {
        Group {
            if isWide { wideLayout } else { tallLayout }
        }
        .onGeometryChange(for: Bool.self, of: { $0.size.width > $0.size.height * 1.1 }) { isWide = $0 }
        .onGeometryChange(for: Bool.self, of: { $0.size.height < 650 }) { isShort = $0 }
        .padding(.top, 2)
        .sheet(item: $editingPad) { item in
            PadSettingsSheet(model: model, trackIndex: index, pad: item.id)
        }
        .alert("Rename Track", isPresented: isRenaming, presenting: renamingTrack) { i in
            TextField("Name", text: $draftName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.rename(track: i, to: draftName) }
        }
        .selectsName(whenRenaming: renamingTrack != nil)
    }

    /// The transport stays put under the scrolling part, so play and record
    /// are always on screen.
    private var wideLayout: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 6) {
                ArmedLaneScroller(armedTrack: index) {
                    VStack(spacing: 10) {
                        lanes
                        if !isShort { trackControls }
                    }
                    .padding(.bottom, 4)
                }
                // On a phone there's room for a row or two: the kit, M, S, Q
                // and the handle would never be seen below them.
                if isShort { pinnedControls }
                transportPanel
            }
            .frame(width: 380)
            pads
                .padding(.trailing, 12)
                .padding(.bottom, 8)
        }
    }

    /// When the screen is too short for all of it, the pads and transport keep
    /// their place and the rows of tracks scroll.
    private var tallLayout: some View {
        VStack(spacing: isShort ? 6 : 10) {
            ArmedLaneScroller(armedTrack: index) { lanes }
                .scrollBounceBehavior(.basedOnSize)
                .frame(
                    minHeight: CompactLaneList.rowHeight(compact: isShort),
                    maxHeight: CompactLaneList.height(lanes: model.visibleTrackCount, compact: isShort)
                )
                .layoutPriority(1)
            trackControls
            pads
            transportPanel
        }
    }

    private var lanes: some View {
        CompactLaneList(model: model, compact: isShort, onRename: rename, onDeleteTrack: onDeleteTrack)
    }

    private var isRenaming: Binding<Bool> {
        Binding(get: { renamingTrack != nil }, set: { if !$0 { renamingTrack = nil } })
    }

    private func rename(_ i: Int) {
        // Not in the middle of a take: a question would cover the pads.
        guard model.canEditTracks else { return }
        draftName = model.project.tracks[i].name
        renamingTrack = i
    }

    @ViewBuilder private var trackControls: some View {
        if model.isSimple {
            Text(track.name)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
        } else {
            DrumTrackControls(model: model, index: index, isInScroller: isWide) { rename(index) }
                .padding(.horizontal, 16)

            DrumKitPicker(kit: track.drumKit) { model.setDrumKit(index, $0) }
                .disabled(!model.canEditDrums)
                .padding(.horizontal, 16)
        }
    }

    /// One line in landscape, with the kit as a menu.
    @ViewBuilder private var pinnedControls: some View {
        if model.isSimple {
            trackControls
        } else {
            DrumTrackControls(model: model, index: index, showsKit: true) { rename(index) }
                .padding(.horizontal, 16)
        }
    }

    private var pads: some View {
        DrumPadGrid(
            kit: track.drumKit,
            settings: track.padSettings,
            // Under 72 pt only where four tracks and the Studio kit need the room.
            minPadHeight: isShort ? 56 : 62
        ) { pad, lateBy in
            model.hitPad(pad, lateBy: lateBy)
        } onHold: { pad in
            guard !model.isRecording, !model.isSaving else { return }
            Hints.shared.dismiss(.padSound)
            editingPad = PadID(id: pad)
        }
        .padding(.horizontal, isWide ? 0 : 12)
        .frame(maxHeight: .infinity)
    }

    private var transportPanel: some View {
        VStack(spacing: isShort ? 4 : 6) {
            if !model.isSimple {
                MetronomeBar(model: model)
                    .padding(.horizontal, 14)
                    .padding(.top, isShort ? 7 : 10)
            }
            DrumTransport(model: model, compact: isShort, recordSize: isWide && isShort ? 50 : 60)
        }
        .glassPanel()
        .padding(.horizontal, 12)
        .padding(.bottom, 4)
    }
}

/// Scrolls its content and keeps the armed track's row in view.
private struct ArmedLaneScroller<Content: View>: View {
    let armedTrack: Int
    @ViewBuilder let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content
            }
            .onAppear { proxy.scrollTo(armedTrack) }
            .onChange(of: armedTrack) { _, armed in
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo(armed) }
            }
        }
    }
}

// MARK: - Track controls

/// The armed drum track's header: a small handle centred at the very top,
/// then the name (tap it to rename) and M, S and Q (quantize). Swipe down
/// anywhere on it (or tap the handle) to put the pads away. The handle itself
/// never moves: the swipe is recognised, then one spring animation does the rest.
struct DrumTrackControls: View {
    @Bindable var model: ProjectViewModel
    let index: Int
    /// In landscape on an iPad it sits in a scrolling column.
    var isInScroller = false
    /// The kit as a menu beside the name, where there's no room for the picker.
    var showsKit = false
    let onRename: () -> Void

    private var track: Track { model.project.tracks[index] }

    /// The last moment a finger was swiping down here. A swipe that starts and
    /// ends on a button only puts the pads away; the button would act as well.
    @State private var swipedAt = Date.distantPast

    /// Invisible touch area around M, S and Q, over the edge of the handle's:
    /// a tap just above a button used to put the pads away. It stops short of
    /// the bar that's drawn, which M reaches on the narrowest screens.
    private static let above: CGFloat = 8
    private static let below: CGFloat = 6

    var body: some View {
        VStack(spacing: 0) {
            GrabberBar()
                .onTapGesture { hidePads() }
                // On the handle itself a swipe always works, wherever the column is scrolled to.
                .simultaneousGesture(SwipeDownToHide.drag(onSwipe: { swipedAt = .now }, hide: { hidePads() }), including: isInScroller ? .all : .subviews)
                .accessibilityElement()
                .accessibilityLabel("Hide drum pads")
                .accessibilityHint("Shows every track full size")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { hidePads() }
            HStack(spacing: 0) {
                // A tap gesture, not a button: a swipe down that starts on the
                // name must only put the pads away.
                Text(track.name)
                    .font(.headline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { onRename() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("Renames the track")
                    .accessibilityAction { onRename() }
                    .padding(EdgeInsets(top: Self.above, leading: 0, bottom: Self.below, trailing: 2))
                if showsKit {
                    // It sits under the handle itself, so it takes less of it.
                    KitMenu(kit: track.drumKit, reach: EdgeInsets(top: 6, leading: 2, bottom: 8, trailing: 2)) {
                        model.setDrumKit(index, $0)
                    }
                    .disabled(!model.canEditDrums)
                    .padding(.top, 4)
                }
                ToggleChip(title: "M", isOn: track.mute, onColor: .orange, accessibilityName: "Mute \(track.name)", reach: chipReach) {
                    if !wasSwipe { model.toggleMute(index) }
                }
                ToggleChip(title: "S", isOn: track.solo, onColor: .yellow, accessibilityName: "Solo \(track.name)", reach: chipReach) {
                    if !wasSwipe { model.toggleSolo(index) }
                }
                QuantizeChip(model: model, index: index, reach: EdgeInsets(top: Self.above, leading: 2, bottom: Self.below, trailing: 0)) {
                    !wasSwipe
                }
            }
            .padding(.top, -Self.above)
        }
        .contentShape(Rectangle())
        .modifier(SwipeDownToHide(isInScroller: isInScroller, onSwipe: { swipedAt = .now }, hide: { hidePads() }))
        .padding(.bottom, -Self.below)
    }

    private var wasSwipe: Bool { Date.now.timeIntervalSince(swipedAt) < 0.4 }

    private var chipReach: EdgeInsets {
        EdgeInsets(top: Self.above, leading: 2, bottom: Self.below, trailing: 2)
    }

    private func hidePads() {
        guard !model.isRecording, !model.drumPadsHidden else { return }
        Haptics.slot.selectionChanged()
        withAnimation(PadsDrawer.animation) { model.drumPadsHidden = true }
    }
}

/// Swipe down anywhere on the drum header to put the pads away.
private struct SwipeDownToHide: ViewModifier {
    let isInScroller: Bool
    /// While the finger is moving, before it's known where it will lift.
    let onSwipe: () -> Void
    let hide: () -> Void

    func body(content: Content) -> some View {
        if !isInScroller {
            content.simultaneousGesture(Self.drag(onSwipe: onSwipe, hide: hide))
        } else if #available(iOS 18.0, *) {
            // SwiftUI's own drag would stop the column scrolling here.
            content.gesture(SwipeDownFromTop(onSwipe: hide))
        } else {
            content.simultaneousGesture(Self.drag(onSwipe: onSwipe, hide: hide))
        }
    }

    static func drag(onSwipe: @escaping () -> Void, hide: @escaping () -> Void) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { if isSwipe($0) { onSwipe() } }
            .onEnded { g in
                guard isSwipe(g) else { return }
                onSwipe()
                hide()
            }
    }

    private static func isSwipe(_ g: DragGesture.Value) -> Bool {
        guard abs(g.translation.height) > abs(g.translation.width) else { return false }
        return g.translation.height > 20 || g.predictedEndTranslation.height > 70
    }
}

/// A swipe down inside a scroll view that only counts while the view is
/// scrolled to its top, as closing a sheet does. Further down, the same swipe
/// scrolls back up.
@available(iOS 18.0, *)
private struct SwipeDownFromTop: UIGestureRecognizerRepresentable {
    let onSwipe: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        guard recognizer.state == .ended else { return }
        let isFlick = recognizer.velocity(in: recognizer.view).y > 200
        if recognizer.translation(in: recognizer.view).y > 20 || isFlick { onSwipe() }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private weak var scrollView: UIScrollView?

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let v = view, !(v is UIScrollView) { view = v.superview }
            scrollView = view as? UIScrollView
            return true
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            guard v.y > abs(v.x) else { return false }
            guard let scrollView else { return true }
            return scrollView.contentOffset.y <= 1 - scrollView.adjustedContentInset.top
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// How the pads come and go: one smooth, slightly damped spring.
enum PadsDrawer {
    static let animation = Animation.spring(response: 0.42, dampingFraction: 0.92)
}

/// The iOS-style grabber: a short rounded bar with a generous, invisible hit area.
struct GrabberBar: View {
    var body: some View {
        Capsule()
            .fill(Color.secondary.opacity(0.45))
            .frame(width: 36, height: 5)
            .frame(maxWidth: .infinity, minHeight: 22)
            .contentShape(Rectangle())
    }
}

/// Q: tap to snap the drum track to the grid (at the current tempo) or back to
/// as played; press and hold to pick the grid.
struct QuantizeChip: View {
    @Bindable var model: ProjectViewModel
    let index: Int
    /// Invisible touch area around the chip.
    var reach = EdgeInsets()
    /// Asked when it's tapped: false for a swipe that only ended on it.
    var takesTap: () -> Bool = { true }

    private var q: QuantizeSettings { model.project.tracks[index].quantize }

    var body: some View {
        Menu {
            Section("Quantize to") {
                ForEach(QuantizeDivision.menuOrder) { d in
                    Button {
                        model.setQuantizeDivision(index, d)
                    } label: {
                        if q.enabled && q.division == d {
                            Label(d.label, systemImage: "checkmark")
                        } else {
                            Text(d.label)
                        }
                    }
                }
            }
            Section("Strength") {
                ForEach(QuantizeSettings.strengths, id: \.self) { s in
                    Button {
                        model.setQuantizeStrength(index, s)
                    } label: {
                        let title = s == 1 ? "100% (exact)" : "\(Int(s * 100))% (keeps some feel)"
                        if q.enabled && abs(q.strength - s) < 0.001 {
                            Label(title, systemImage: "checkmark")
                        } else {
                            Text(title)
                        }
                    }
                }
            }
            if q.enabled {
                Button("Off (as played)") { model.toggleQuantize(index) }
            }
        } label: {
            Text(q.enabled ? "Q \(q.division.shortLabel)" : "Q")
                .font(.footnote.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(width: q.enabled ? 56 : 40, height: 28)
                .foregroundStyle(q.enabled ? Color.black : Color.primary)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(q.enabled ? Color.green : Color(uiColor: .tertiarySystemFill))
                )
                .padding(reach)
                .contentShape(Rectangle())
        } primaryAction: {
            guard takesTap() else { return }
            model.toggleQuantize(index)
            UISelectionFeedbackGenerator().selectionChanged()
        }
        .buttonStyle(.plain)
        .simultaneousGesture(LongPressGesture(minimumDuration: 0.35).onEnded { _ in Haptics.hold() })
        .disabled(model.isRecording || model.isSaving)
        .animation(.easeOut(duration: 0.15), value: q.enabled)
        .accessibilityLabel("Quantize")
        .accessibilityValue(q.enabled ? "On, \(q.division.label), \(Int(q.strength * 100)) percent" : "Off")
        .accessibilityHint("Tap to snap hits to the grid. Press and hold to choose the grid.")
        .accessibilityShowsLargeContentViewer { Text(q.enabled ? "Quantize: \(q.division.label)" : "Quantize: Off") }
    }
}

// MARK: - Kit choice

/// Studio / 808 / Hand Percussion, plus a Tight / Roomy switch under Studio.
struct DrumKitPicker: View {
    let kit: DrumKit
    let onChange: (DrumKit) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            Picker("Kit", selection: Binding(get: { kit.choice }, set: { onChange(kit.choosing($0)) })) {
                ForEach(DrumKit.kitChoices) { Text($0.familyName).tag($0) }
            }
            .pickerStyle(.segmented)

            if kit.isStudio {
                Picker("Studio sound", selection: Binding(get: { kit }, set: onChange)) {
                    ForEach(DrumKit.studioSounds) { Text($0.soundName ?? $0.familyName).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
                .transition(AnyTransition.moving(edge: .top, reduceMotion: reduceMotion))
                .accessibilityHint("Tight is dry and punchy; Roomy keeps the sound of the room.")
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: kit.isStudio)
    }
}

// MARK: - Pads

/// The pads. Each pad has its own UIKit touch area, so UIKit itself routes
/// every finger to the pad it landed on: no position bookkeeping that can drift
/// out of step with the layout. Fingers are tracked independently: a pad
/// sounds the instant a finger lands (also a second finger on a pad that's
/// already held, for rolls), sliding doesn't retrigger, and the touch's own
/// timestamp is passed on so recorded hits land where the finger did.
struct DrumPadGrid: View {
    let kit: DrumKit
    var settings: [PadSettings] = []
    var minPadHeight: CGFloat = 72
    /// A pad was hit; `lateBy` is how long ago the finger actually landed.
    let onHit: (Int, TimeInterval) -> Void
    var onHold: ((Int) -> Void)? = nil

    @State private var held: Set<Int> = []
    @State private var hits: [Int: Int] = [:]
    /// Shared by every pad: how many fingers are down anywhere on the grid.
    @State private var touches = PadTouches()

    static let spacing: CGFloat = 10

    var body: some View {
        VStack(spacing: Self.spacing) {
            ForEach(Array(kit.padLayout.enumerated()), id: \.offset) { _, row in
                HStack(spacing: Self.spacing) {
                    ForEach(row, id: \.self) { padView($0) }
                }
            }
        }
        .background(PopGestureBlocker().accessibilityHidden(true))
    }

    private func padView(_ pad: Int) -> some View {
        let isAdjusted = settings.indices.contains(pad) && !settings[pad].isDefault
        let family = kit.family(of: pad)
        return DrumPad(
            name: kit.padNames[pad],
            color: Self.color(family),
            litText: Self.textColor(on: family),
            minHeight: minPadHeight,
            isAdjusted: isAdjusted,
            isHeld: held.contains(pad),
            hitCount: hits[pad, default: 0]
        )
        // Half the gap on every side, so a finger between two pads still
        // plays the nearer one.
        .overlay(
            PadTouchArea(
                pad: pad,
                touches: touches,
                margin: Self.spacing / 2,
                name: kit.padNames[pad],
                value: Self.exposesHitCount ? "\(hits[pad, default: 0])" : (isAdjusted ? "Adjusted" : nil),
                onDown: { lateBy in
                    hit(pad, lateBy: lateBy)
                    held.insert(pad)
                },
                onUp: { held.remove(pad) },
                onActivate: { hit(pad, lateBy: 0) },
                onHold: onHold.map { hold in { hold(pad) } }
            )
            .padding(-Self.spacing / 2)
        )
    }

    private func hit(_ pad: Int, lateBy: TimeInterval) {
        onHit(pad, lateBy)
        hits[pad, default: 0] += 1
    }

    /// UI tests launch with `-padHitCounts YES` to read each pad's hit count.
    private static let exposesHitCount = UserDefaults.standard.bool(forKey: "padHitCounts")

    /// Colour by what the pad is, the same in every kit: kicks red, snares and
    /// claps orange, hats and shakers yellow, toms purple, cymbals teal.
    static func color(_ family: DrumKit.PadFamily) -> Color {
        switch family {
        case .kick: return Color(red: 0.93, green: 0.30, blue: 0.33)
        case .snare: return Color(red: 0.98, green: 0.58, blue: 0.20)
        case .hat: return Color(red: 0.96, green: 0.78, blue: 0.18)
        case .tom: return Color(red: 0.58, green: 0.42, blue: 0.93)
        case .cymbal: return Color(red: 0.20, green: 0.72, blue: 0.78)
        case .accent: return Color(red: 0.30, green: 0.62, blue: 0.96)
        }
    }

    /// Text on a pad's full colour: black where white would be hard to read.
    static func textColor(on family: DrumKit.PadFamily) -> Color {
        switch family {
        case .kick, .tom: return .white
        case .snare, .hat, .cymbal, .accent: return .black
        }
    }
}

/// One pad, drawing only (`PadTouchArea` handles touch and VoiceOver): presses
/// in while held, flashes on every hit.
struct DrumPad: View {
    let name: String
    let color: Color
    /// Colour of the name while the pad is lit.
    let litText: Color
    let minHeight: CGFloat
    var isAdjusted = false
    var isHeld = false
    /// Goes up by one on every hit, so each hit flashes, even repeated ones.
    var hitCount = 0
    @State private var lit = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        shape
            .fill(color.opacity(lit ? 0.95 : 0.22))
            .overlay(shape.strokeBorder(color.opacity(lit ? 1 : 0.55), lineWidth: 1.5))
            .overlay(alignment: .bottomLeading) {
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    // A single word shrinks instead of being split ("Cow-bell").
                    .lineLimit(name.contains(" ") ? 2 : 1)
                    .minimumScaleFactor(name.contains(" ") ? 0.7 : 0.5)
                    .foregroundStyle(lit ? litText : Color.primary)
                    // The smallest pads only just fit two lines.
                    .padding(minHeight < 60 ? 9 : 12)
            }
            .overlay(alignment: .topTrailing) {
                if isAdjusted {
                    // This pad's sound has been adjusted.
                    Image(systemName: "slider.horizontal.3")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(lit ? litText : Color.primary)
                        .padding(10)
                }
            }
            .frame(minHeight: minHeight, maxHeight: 150)
            .scaleEffect(isHeld ? 0.94 : 1)
            .animation(.spring(response: 0.16, dampingFraction: 0.6), value: isHeld)
            .onChange(of: hitCount) {
                // Light up at once, then fade; a new hit relights immediately.
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { lit = true }
                DispatchQueue.main.async {
                    withAnimation(.easeOut(duration: 0.28)) { lit = false }
                }
            }
            .accessibilityHidden(true)
    }
}

/// Fingers down anywhere on the pad grid. Press-and-hold for a pad's settings
/// only counts when it's the only finger down, so resting a finger while
/// drumming never opens it; any new finger cancels a pending hold.
final class PadTouches {
    var fingers = 0
    private var pendingHold: DispatchWorkItem?

    func began(count: Int) {
        fingers += count
        cancelHold()
    }

    func ended(count: Int) {
        fingers = max(0, fingers - count)
        if fingers == 0 { cancelHold() }
    }

    func scheduleHold(_ work: DispatchWorkItem, after delay: TimeInterval) {
        cancelHold()
        pendingHold = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func cancelHold() {
        pendingHold?.cancel()
        pendingHold = nil
    }
}

/// One pad's touch area, and what VoiceOver sees of the pad.
struct PadTouchArea: UIViewRepresentable {
    let pad: Int
    let touches: PadTouches
    /// How far the area reaches past the drawn pad.
    let margin: CGFloat
    let name: String
    let value: String?
    var onDown: (TimeInterval) -> Void
    var onUp: () -> Void
    /// Played without a finger on it (Voice Control, Switch Control).
    var onActivate: () -> Void
    var onHold: (() -> Void)?

    func makeUIView(context: Context) -> PadTouchView { PadTouchView(touches: touches) }

    func updateUIView(_ view: PadTouchView, context: Context) {
        view.pad = pad
        view.margin = margin
        view.onDown = onDown
        view.onUp = onUp
        view.onActivate = onActivate
        view.onHold = onHold
        view.accessibilityLabel = name
        view.accessibilityValue = value
        view.accessibilityCustomActions = onHold.map { hold in
            [UIAccessibilityCustomAction(name: "Adjust sound") { _ in
                hold()
                return true
            }]
        }
    }
}

final class PadTouchView: UIView {
    var pad = 0
    var margin: CGFloat = 0
    var onDown: (TimeInterval) -> Void = { _ in }
    var onUp: () -> Void = {}
    var onActivate: () -> Void = {}
    var onHold: (() -> Void)?

    private let touches: PadTouches
    /// Fingers on this pad, and where the one that may become a hold started.
    private var down: Set<ObjectIdentifier> = []
    private var holdStart: (id: ObjectIdentifier, point: CGPoint)?
    private let haptic = UIImpactFeedbackGenerator(style: .light)
    private let holdHaptic = UIImpactFeedbackGenerator(style: .medium)

    static let holdDelay: TimeInterval = 0.55
    static let holdSlop: CGFloat = 16

    init(touches: PadTouches) {
        self.touches = touches
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
        backgroundColor = .clear
        // With VoiceOver on, a touch plays the pad straight away, like an
        // instrument, instead of only selecting it. VoiceOver stays quiet
        // then, so the drum is what you hear.
        isAccessibilityElement = true
        accessibilityTraits = [.button, .allowsDirectInteraction]
        accessibilityDirectTouchOptions = .silentOnTouch
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The drawn pad, without the part that reaches into the gaps.
    override var accessibilityFrame: CGRect {
        get { UIAccessibility.convertToScreenCoordinates(bounds.insetBy(dx: margin, dy: margin), in: self) }
        set {}
    }

    override func accessibilityActivate() -> Bool {
        onActivate()
        return true
    }

    override func touchesBegan(_ set: Set<UITouch>, with event: UIEvent?) {
        let now = ProcessInfo.processInfo.systemUptime
        let wasIdle = touches.fingers == 0
        touches.began(count: set.count)
        holdStart = nil
        for touch in set {
            down.insert(ObjectIdentifier(touch))
            onDown(max(0, now - touch.timestamp))
        }
        haptic.impactOccurred()
        haptic.prepare()
        if onHold != nil, wasIdle, set.count == 1, let touch = set.first {
            let id = ObjectIdentifier(touch)
            holdStart = (id, touch.location(in: self))
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.touches.fingers == 1, self.holdStart?.id == id, self.down.contains(id) else { return }
                self.holdHaptic.impactOccurred()
                self.onHold?()
            }
            touches.scheduleHold(work, after: Self.holdDelay)
        }
    }

    override func touchesMoved(_ set: Set<UITouch>, with event: UIEvent?) {
        guard let start = holdStart, let touch = set.first(where: { ObjectIdentifier($0) == start.id }) else { return }
        let p = touch.location(in: self)
        if hypot(p.x - start.point.x, p.y - start.point.y) > Self.holdSlop {
            holdStart = nil
            touches.cancelHold()
        }
    }

    override func touchesEnded(_ set: Set<UITouch>, with event: UIEvent?) { lift(set) }
    override func touchesCancelled(_ set: Set<UITouch>, with event: UIEvent?) { lift(set) }

    private func lift(_ set: Set<UITouch>) {
        var lifted = 0
        for touch in set where down.remove(ObjectIdentifier(touch)) != nil {
            lifted += 1
            if holdStart?.id == ObjectIdentifier(touch) {
                holdStart = nil
                touches.cancelHold()
            }
        }
        touches.ended(count: lifted)
        // The pad stays pressed while another finger is still on it.
        if lifted > 0 && down.isEmpty { onUp() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            haptic.prepare()
        } else if !down.isEmpty {
            // Off screen mid-touch: release everything.
            touches.ended(count: down.count)
            down.removeAll()
            holdStart = nil
            onUp()
        }
    }
}

/// While the pads are on screen, swiping back is off: from the edge, so the
/// left-hand pads respond instantly, and from anywhere on the screen (iOS 26),
/// so a finger sliding across the pads can't close the project mid-take.
struct PopGestureBlocker: UIViewRepresentable {
    func makeUIView(context: Context) -> BlockerView { BlockerView() }
    func updateUIView(_ view: BlockerView, context: Context) {}

    final class BlockerView: UIView {
        /// Shared, because turning the phone swaps one pad grid for another
        /// and the old one can leave after the new one has arrived.
        private static let onScreen = NSHashTable<BlockerView>.weakObjects()
        private var blocked: [UIGestureRecognizer] = []

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                Self.onScreen.add(self)
                blocked = swipeBackGestures
                for gesture in blocked { gesture.isEnabled = false }
            } else {
                Self.onScreen.remove(self)
                let stillBlocked = Self.onScreen.allObjects.flatMap { $0.blocked }
                for gesture in blocked where !stillBlocked.contains(gesture) { gesture.isEnabled = true }
                blocked = []
            }
        }

        private var swipeBackGestures: [UIGestureRecognizer] {
            guard let navigation = navigationController else { return [] }
            var gestures = [navigation.interactivePopGestureRecognizer]
            if #available(iOS 26.0, *) {
                gestures.append(navigation.interactiveContentPopGestureRecognizer)
            }
            return gestures.compactMap { $0 }
        }

        private var navigationController: UINavigationController? {
            var responder: UIResponder? = self
            while let r = responder {
                if let vc = r as? UIViewController { return vc.navigationController }
                responder = r.next
            }
            return nil
        }
    }
}

// MARK: - Slim lanes

/// Every lane as one slim row: name, small waveform, armed dot. Tap a row to
/// arm it (an audio lane brings back the full recording view); drag sideways
/// to scrub; press and hold to rename, mute or delete.
struct CompactLaneList: View {
    @Bindable var model: ProjectViewModel
    /// Slimmer rows, for screens short on height.
    var compact = false
    let onRename: (Int) -> Void
    let onDeleteTrack: (Int) -> Void

    private static let addHeight: CGFloat = 34

    static func rowHeight(compact: Bool) -> CGFloat { compact ? 34 : 44 }
    static func spacing(compact: Bool) -> CGFloat { compact ? 4 : 6 }

    /// How tall the whole list is.
    static func height(lanes: Int, compact: Bool) -> CGFloat {
        let adds = lanes < Project.trackCount
        let gaps = CGFloat(lanes - (adds ? 0 : 1)) * spacing(compact: compact)
        return CGFloat(lanes) * rowHeight(compact: compact) + gaps + (adds ? addHeight : 0)
    }

    var body: some View {
        VStack(spacing: Self.spacing(compact: compact)) {
            ForEach(model.visibleLanes, id: \.self) { i in
                row(i)
            }
            if model.visibleTrackCount < Project.trackCount {
                AddTrackButton(nextNumber: model.visibleTrackCount + 1, height: Self.addHeight) { kind in model.addTrack(kind: kind) }
                    .disabled(!model.canEditTracks)
            }
        }
        .padding(.horizontal, 16)
    }

    private func row(_ i: Int) -> some View {
        let track = model.project.tracks[i]
        let armed = model.armedTrack == i
        return HStack(spacing: 10) {
            Image(systemName: track.mute ? "speaker.slash.fill" : (track.isDrums ? "square.grid.2x2.fill" : "waveform"))
                .font(.footnote)
                .foregroundStyle(armed ? Color.red : Color.secondary)
                .frame(width: 18)
            Text(track.name)
                .font(.subheadline.weight(armed ? .semibold : .regular))
                .lineLimit(1)
                .frame(width: 80, alignment: .leading)
            waveform(i)
        }
        .padding(.horizontal, 12)
        .frame(height: Self.rowHeight(compact: compact))
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.red.opacity(armed ? 0.8 : 0), lineWidth: 1.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onTapGesture {
            if !armed && !model.isRecording { Haptics.slot.selectionChanged() }
            model.arm(i)
        }
        .modifier(HoldBuzz())
        .contextMenu { rowMenu(i) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(track.name)\(armed ? ", armed" : "")")
        .accessibilityValue(track.mute ? "Muted" : "")
        .accessibilityAddTraits(armed ? .isSelected : [])
        .accessibilityAction(named: "Arm for recording") { model.arm(i) }
    }

    @ViewBuilder private func rowMenu(_ i: Int) -> some View {
        if model.canEditTracks {
            let muted = model.project.tracks[i].mute
            Button {
                onRename(i)
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button {
                model.toggleMute(i)
            } label: {
                Label(muted ? "Unmute" : "Mute", systemImage: muted ? "speaker.wave.2" : "speaker.slash")
            }
            Button(role: .destructive) {
                onDeleteTrack(i)
            } label: {
                Label("Delete Track", systemImage: "trash")
            }
        }
    }

    private func waveform(_ i: Int) -> some View {
        let live = model.liveTrack == i
        return WaveformView(
            peaks: model.peaks[i],
            livePeaks: live ? model.livePeaks : [],
            liveStart: model.recordingStartSeconds,
            showsLive: live && !model.isCountingIn,
            liveIsGrowing: model.isRecording,
            clock: model.clock,
            anchor: model.isRecording ? 1 : 0.5,
            showsPlayheadLine: !model.isRecording,
            pointsPerSecond: WaveformView.defaultPointsPerSecond * model.effectiveZoom,
            color: model.project.isAudible(i) ? .primary : .secondary,
            beatGrid: model.beatGrid
        )
        .frame(height: compact ? 26 : 30)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .modifier(LaneScrub(model: model))
    }
}

/// Drag a small waveform sideways to move the playhead.
private struct LaneScrub: ViewModifier {
    let model: ProjectViewModel
    @State private var start: Double?
    /// iOS 17: resets by itself when the drag is taken away (a call, a system
    /// gesture), which never reaches `onEnded`.
    @GestureState private var dragging = false

    func body(content: Content) -> some View {
        attached(content)
            .onDisappear { finish() }
    }

    @ViewBuilder private func attached(_ content: Content) -> some View {
        if #available(iOS 18.0, *) {
            // SwiftUI's own drag would stop the rows scrolling here.
            content.modifier(RecognizerModifier(recognizer: HorizontalPan(onChange: { move($0) }, onEnd: { finish() })))
        } else {
            content
                .gesture(
                    DragGesture(minimumDistance: 8)
                        .updating($dragging) { _, state, _ in state = true }
                        .onChanged { g in
                            guard start != nil || abs(g.translation.width) > abs(g.translation.height) else { return }
                            move(g.translation.width)
                        }
                        .onEnded { _ in finish() }
                )
                .onChange(of: dragging) { _, isDragging in
                    if !isDragging { finish() }
                }
        }
    }

    private func move(_ distance: CGFloat) {
        guard !model.isRecording, !model.isZooming else { return }
        if start == nil {
            start = model.playhead
            model.beginScrub()
        }
        let before = model.playhead
        model.scrub(to: (start ?? 0) - Double(distance / (WaveformView.defaultPointsPerSecond * model.effectiveZoom)))
        Haptics.scrubTick(from: before, to: model.playhead, grid: model.beatGrid, end: model.duration)
    }

    private func finish() {
        guard start != nil else { return }
        start = nil
        model.endScrub()
    }
}

/// The light buzz when a press-and-hold menu opens. From iOS 18 the system's
/// own is enough, and a second SwiftUI long press here would stop the rows
/// scrolling.
private struct HoldBuzz: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
        } else {
            content.simultaneousGesture(LongPressGesture(minimumDuration: 0.4).onEnded { _ in Haptics.hold() })
        }
    }
}

// MARK: - Transport

/// Where the playhead is in the song (not on short screens), and one row: time,
/// return to start, play, record, skip back. Record sits in the middle under
/// the pads so it's reachable without leaving the groove.
/// Under it, one small line says what record will do.
struct DrumTransport: View {
    @Bindable var model: ProjectViewModel
    /// Less space around the row, for screens short on height.
    var compact = false
    var recordSize: CGFloat = 60

    var body: some View {
        VStack(spacing: compact ? 0 : 2) {
            if !compact { SongPosition(model: model, barOnly: true) }
            HStack(spacing: 0) {
                time
                button("backward.end.fill", "Return to start") { model.returnToStart() }
                    .disabled(model.isRecording || !model.canMovePlayhead)
                button(model.isPlaying || model.isRecording ? "pause.fill" : "play.fill",
                       model.isPlaying || model.isRecording ? "Pause" : "Play") { model.togglePlay() }
                    .accessibilityAddTraits(model.isPlaying || model.isRecording ? [] : .startsMediaSession)
                    .disabled(!model.hasAnyAudio && !model.isRecording)

                RecordButton(isRecording: model.isRecording, size: recordSize) { model.toggleRecord() }
                    .accessibilityIdentifier("recordButton")
                    .accessibilityHint(model.isRecording ? "" : model.recordCaption)
                    .frame(maxWidth: .infinity)

                button("gobackward.15", "Skip back 15 seconds") { model.skip(by: -15) }
                    .disabled(model.isRecording || !model.canMovePlayhead)
            }
            .buttonStyle(.plain)
            .disabled(model.isSaving)

            // Keeps its line while recording, so nothing jumps.
            Text(model.recordCaption.isEmpty ? " " : model.recordCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .opacity(model.isRecording ? 0 : 1)
                .accessibilityHidden(model.isRecording || model.recordCaption.isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.top, compact ? 2 : 8)
        .padding(.bottom, compact ? 5 : 8)
    }

    private var time: some View {
        Text(model.isCountingIn ? "Count-in" : TimeFormat.precise(model.playhead))
            .font(.system(size: 17, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(model.isRecording ? .red : .primary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: 92, alignment: .leading)
            .modifier(PlayheadAccessibility(model: model))
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer()
    }
}

/// The time readout for VoiceOver, on the drum and mixing screens: what it is,
/// and swipe up or down to move the playhead 5 seconds, as on the main transport.
struct PlayheadAccessibility: ViewModifier {
    let model: ProjectViewModel

    private var value: String {
        let now = TimeFormat.duration(model.playhead)
        return model.duration > 0 && !model.isRecording ? "\(now) of \(TimeFormat.duration(model.duration))" : now
    }

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(model.isRecording ? "Recording time" : "Playhead")
            .accessibilityValue(value)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: model.skip(by: 5)
                case .decrement: model.skip(by: -5)
                @unknown default: break
                }
            }
    }
}
