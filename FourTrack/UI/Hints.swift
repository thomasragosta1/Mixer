import SwiftUI
import UIKit

/// Things the screen can't show by itself: press-and-hold gestures nobody can
/// see, and what to do next. Each gets a short tip, shown once ever, the first
/// time the thing it explains is on screen.
enum HoldHint: String, CaseIterable {
    case renameProject
    case dragTrackToBin
    case padSound
    case metronomeHolds
    /// After the first take: how to add the next part.
    case addSecondPart
    /// After a take: how to do it over.
    case tryAgain
    /// The first time Clean Up is turned on.
    case cleanUpIsForVoices
    /// Before recording along with another part on Bluetooth headphones.
    case bluetoothDelay
    /// The drum pads are put away.
    case showPads
    case pinchZoom

    var text: String {
        switch self {
        case .renameProject: "Press and hold a project to rename it."
        case .dragTrackToBin: "Press and hold a track to move or delete it."
        case .padSound: "Press and hold a pad to change its sound."
        case .metronomeHolds: "Press and hold the time signature for more choices, or an arrow for 1 BPM steps."
        case .addSecondPart: "Tap Add Track to record another part while this one plays."
        case .tryAgain: "Not happy with a take? Tap undo, then record again."
        case .cleanUpIsForVoices: "Clean Up is made for voices and can thin out a guitar. Tap it again to turn it off."
        case .bluetoothDelay: "Bluetooth headphones play a little late, so parts may not line up. Wired headphones or the speaker work better."
        case .showPads: "Swipe up on the handle above the transport, or tap it, to bring the drum pads back."
        case .pinchZoom: "Pinch the tracks to zoom the waveforms in or out."
        }
    }

    /// For VoiceOver, which has its own way of doing most of these.
    var spokenText: String {
        switch self {
        case .renameProject: "Swipe up or down on a project for Rename and Delete."
        case .dragTrackToBin: "Swipe up or down on a track's name for Delete Track, Move Up and Move Down."
        case .padSound: "Swipe up or down on a pad, then double tap, to adjust its sound."
        case .metronomeHolds: "Swipe up or down on the tempo to change it."
        case .addSecondPart: "Use Add Track to record another part while this one plays."
        case .tryAgain: "Not happy with a take? Use Undo, then record again."
        case .showPads: "Use Show drum pads to bring the pads back."
        case .pinchZoom: "Use Zoom in the rotor to zoom the waveforms in or out."
        case .cleanUpIsForVoices, .bluetoothDelay: text
        }
    }

    fileprivate var symbol: String {
        switch self {
        case .cleanUpIsForVoices: "wand.and.stars"
        case .bluetoothDelay: "headphones"
        default: "hand.tap"
        }
    }

    /// Only useful right now, so it doesn't wait for its turn.
    fileprivate var isTimely: Bool { self == .cleanUpIsForVoices || self == .bluetoothDelay }
}

/// Which tip is showing. One at a time; each is remembered as seen the moment
/// it appears, so it never comes back.
@Observable
@MainActor
final class Hints {
    static let shared = Hints()

    private(set) var current: HoldHint?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var pending: HoldHint?
    @ObservationIgnored private var lastHidden: Date?
    /// Seconds between one tip going away and the next appearing.
    private static let spacing: TimeInterval = 25

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// UI tests launch with `-hintsDisabled YES` so tips never cover controls.
    private var disabled: Bool { defaults.bool(forKey: "hintsDisabled") }

    private func key(_ hint: HoldHint) -> String { "hintSeen.\(hint.rawValue)" }

    func hasSeen(_ hint: HoldHint) -> Bool { disabled || defaults.bool(forKey: key(hint)) }

    /// Six seconds isn't enough to find a tip with VoiceOver or Switch Control,
    /// or to read it at the largest text sizes: there it stays until dismissed.
    fileprivate static var staysUntilDismissed: Bool {
        UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning
            || UIApplication.shared.preferredContentSizeCategory.isAccessibilityCategory
    }

    /// Shows the tip after a short beat (so it doesn't land on top of the
    /// screen's own entrance), unless it's been seen or another tip is up.
    /// Tips are spaced out: never two back to back, except a timely one, which
    /// takes over.
    func request(_ hint: HoldHint) {
        guard !hasSeen(hint), current != hint, pending != hint else { return }
        // The Clean Up tip answers a tap: an ordinary one can't push it aside.
        guard pending != .cleanUpIsForVoices || hint.isTimely else { return }
        if current != nil {
            guard hint.isTimely else { return }
            dismiss()
        }
        task?.cancel()
        pending = hint
        let sinceLast = lastHidden.map { Date().timeIntervalSince($0) } ?? .infinity
        let delay = hint.isTimely ? 0.8 : max(0.8, Self.spacing - sinceLast)
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, self.current == nil, !self.hasSeen(hint) else { return }
            self.pending = nil
            self.defaults.set(true, forKey: self.key(hint))
            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { self.current = hint }
            UIAccessibility.post(notification: .announcement, argument: "Tip: \(hint.spokenText)")
            guard !Self.staysUntilDismissed else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self.dismiss()
        }
    }

    /// What the screen wanted to explain went away before its tip appeared.
    func cancelPending() {
        guard current == nil, pending != .cleanUpIsForVoices else { return }
        task?.cancel()
        task = nil
        pending = nil
    }

    /// The person did the thing (or tapped the tip): it's done its job.
    func dismiss(_ hint: HoldHint? = nil) {
        if let hint {
            defaults.set(true, forKey: key(hint))
            if pending == hint {
                task?.cancel()
                task = nil
                pending = nil
            }
            guard current == hint else { return }
        }
        task?.cancel()
        task = nil
        pending = nil
        if current != nil { lastHidden = Date() }
        withAnimation(.easeOut(duration: 0.2)) { current = nil }
    }

    /// Hides the tip that's up when its screen goes away (or a take starts); an
    /// unshown pending one stays unseen so it can appear next time. `hints` are
    /// the screen's own: the next screen may already have asked for one of its.
    func screenDisappeared(_ hints: Set<HoldHint>) {
        guard let hint = current ?? pending, hints.contains(hint) else { return }
        task?.cancel()
        task = nil
        pending = nil
        if current != nil { lastHidden = Date() }
        current = nil
    }

    /// Settings → Show Tips Again.
    func resetAll() {
        for hint in HoldHint.allCases { defaults.removeObject(forKey: key(hint)) }
    }
}

/// The tip bubble. Tap to dismiss; it also fades on its own.
private struct HintBubble: View {
    let hint: HoldHint

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: hint.symbol)
                .foregroundStyle(.tint)
            Text(hint.text)
                .font(.subheadline)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if Hints.staysUntilDismissed {
                // It waits for a tap, so it has to look as if it takes one.
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: shape)
        .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
        // Only the bubble takes the tap, not the space beside it.
        .contentShape(shape)
        .onTapGesture { Hints.shared.dismiss() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tip: \(hint.spokenText)")
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Dismisses the tip")
        .padding(.horizontal, 16)
    }
}

/// Shows whichever of `hints` is up, or nothing. The screen decides where.
struct CurrentHint: View {
    let hints: Set<HoldHint>
    /// The edge it slides in from.
    var edge: Edge = .bottom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let hint = Hints.shared.current, hints.contains(hint) {
            HintBubble(hint: hint)
                .transition(AnyTransition.moving(edge: edge, reduceMotion: reduceMotion))
        }
    }
}

private struct HintAboveNewProject: ViewModifier {
    let hints: Set<HoldHint>
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    /// One line of the floating New Project button.
    @ScaledMetric(relativeTo: .headline) private var line: CGFloat = 22

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            CurrentHint(hints: hints)
                // Sideways the button isn't over the list.
                .padding(.bottom, verticalSizeClass == .compact ? 8 : line + 68)
        }
    }
}

extension View {
    /// Shows any of `hints` that are up as a bubble at the bottom of a list,
    /// just above its New Project button, so it doesn't cover the first row.
    func hintBubble(_ hints: Set<HoldHint>) -> some View {
        modifier(HintAboveNewProject(hints: hints))
    }
}
