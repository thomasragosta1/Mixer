import SwiftUI

/// Three quiet steps: what Fauna is, what you'd like to learn about, and when to say hello.
struct OnboardingView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var step = 0
    @State private var groups: Set<AnimalGroup> = []
    @State private var regions: Set<Region> = []
    @State private var reminderTime = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: .now) ?? .now
    @State private var appeared = false
    /// VoiceOver's place, moved to the new step's heading: the button that brought it goes away
    /// with the old step, and it would otherwise arrive unannounced.
    @AccessibilityFocusState private var focusedStep: Int?

    /// How a step arrives: sliding in from the side, or a plain fade when Reduce Motion is on.
    private var stepTransition: AnyTransition {
        reduceMotion ? .opacity
                     : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                   removal: .move(edge: .leading).combined(with: .opacity))
    }

    var body: some View {
        ZStack {
            DriftingBackdrop()
            VStack(spacing: 0) {
                pageDots
                    .padding(.top, 12)
                Group {
                    switch step {
                    case 0: welcome
                    case 1: focus
                    default: reminder
                    }
                }
                .transition(stepTransition)
                .id(step)
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { withAnimation(.easeOut(duration: 1.2)) { appeared = true } }
    }

    private var pageDots: some View {
        HStack(spacing: 8) {
            ForEach(0..<3) { i in
                Capsule()
                    .fill(i == step ? Color.white : Color.white.opacity(0.25))
                    .frame(width: i == step ? 22 : 7, height: 7)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: step)
        .accessibilityHidden(true)
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(spacing: 0) {
            // Everything above the button scrolls when large text makes it too tall to fit, so
            // the button stays on screen: it's the only way into the app.
            ScrollIfNeeded {
                VStack(spacing: 0) {
                    Spacer()
                    Image("Logo")
                        .resizable()
                        .frame(width: 112, height: 112)
                        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                        .shadow(color: .black.opacity(0.4), radius: 20, y: 10)
                        // With Reduce Motion on the logo fades in where it stands.
                        .scaleEffect(appeared || reduceMotion ? 1 : 0.85)
                        .opacity(appeared ? 1 : 0)
                        .padding(.bottom, 20)
                        .accessibilityHidden(true)
                    Text("Creaturely")
                        .font(FaunaFont.display(64))
                        // One word nearly as wide as the screen: drawn smaller on a narrow one.
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                    Text("One remarkable animal, every day.")
                        .font(.system(.title3, design: .serif).italic())
                        .foregroundStyle(.white.opacity(0.8))
                        // One line as a rule, on the narrowest screen too; larger text wraps,
                        // centred and clear of the edges.
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 4)
                        .padding(.horizontal, 8)
                    VStack(alignment: .leading, spacing: 18) {
                        PromiseRow(symbol: "book.pages.fill", title: "A four-minute read",
                                text: "Wikipedia, condensed into something you'll actually finish.")
                        PromiseRow(symbol: "checkmark.seal.fill", title: "Earn the next one",
                                text: "Want another? Answer three quick questions to prove you read it.")
                        PromiseRow(symbol: "heart.fill", title: "Help if you're moved",
                                text: "Every animal links to the people working to protect it.")
                    }
                    .padding(.top, 36)
                    .padding(.horizontal, 32)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
            Button("Get started") { go(to: 1) }
                .buttonStyle(ProminentPillStyle(tint: .faunaMoss))
                .padding(.horizontal, 24)
                .padding(.bottom, 12)
        }
    }

    private var focus: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("What would you like to meet?")
                        .font(FaunaFont.display(36))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($focusedStep, equals: 1)
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Pick as many as you like, or none for a surprise from anywhere. You can change this any time.")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                    FocusPicker(groups: $groups, regions: $regions, onDark: true)
                        .padding(.top, 14)
                }
                .padding(.horizontal, 24)
                .padding(.top, 36)
                .padding(.bottom, 24)
            }
            .scrollIndicators(.hidden)
            VStack(spacing: 10) {
                let count = store.library.filter { store.matchesFocus($0, groups: groups, regions: regions) }.count
                Text(count == 0 ? "Nothing matches yet; we'll surprise you." : count == 1 ? "1 animal to discover" : "\(count) animals to discover")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .contentTransition(.numericText())
                    .animation(.smooth, value: count)
                Button(groups.isEmpty && regions.isEmpty ? "Surprise me" : "Continue") { go(to: 2) }
                    .buttonStyle(ProminentPillStyle(tint: .faunaMoss))
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
    }

    private var reminder: some View {
        VStack(spacing: 0) {
            // As on the welcome step: what's above the buttons scrolls when it can't fit, and
            // the two buttons stay on screen.
            ScrollIfNeeded {
                VStack(spacing: 0) {
                    Spacer()
                    // A pretend notification. Its card is 78 points tall as a rule and taller
                    // when larger text needs the room; being only a picture, its text stops
                    // growing before it crowds out the rest of the step.
                    HStack(spacing: 12) {
                        Image("Logo")
                            .resizable()
                            .frame(width: 38, height: 38)
                            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("FAUNA").font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
                                Spacer()
                                Text("now").font(.caption2).foregroundStyle(.white.opacity(0.6))
                            }
                            Text("Meet the Okapi").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                            Text("The forest giraffe with zebra legs. 4-minute read.")
                                .font(.footnote).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 78)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .padding(.horizontal, 28)
                    .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
                    .accessibilityHidden(true)

                    Text("A daily hello")
                        .font(FaunaFont.display(36))
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityFocused($focusedStep, equals: 2)
                        .foregroundStyle(.white)
                        .padding(.top, 40)
                    Text("We'll tell you which animal is waiting each morning. One notification a day, never more.")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                        // Wraps onto as many lines as it needs rather than being cut short.
                        .fixedSize(horizontal: false, vertical: true)
                        // Closer to the edges at accessibility sizes, so "notification" fits a 320-point screen.
                        .padding(.horizontal, dynamicTypeSize.isAccessibilitySize ? 20 : 36)
                        .padding(.top, 8)
                    DatePicker("Reminder time", selection: $reminderTime, displayedComponents: .hourAndMinute)
                        .datePickerStyle(.wheel)
                        .labelsHidden()
                        .frame(height: 150)
                        .clipped()
                        .padding(.top, 12)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            }
            VStack(spacing: 12) {
                Button("Remind me daily") { finish(withReminder: true) }
                    .buttonStyle(ProminentPillStyle(tint: .faunaMoss))
                Button {
                    finish(withReminder: false)
                } label: {
                    Text("Not now")
                        // A touch target 44 points tall...
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                }
                .font(.headline)
                .foregroundStyle(.white.opacity(0.7))
                // ...in the room the words had before, with 6 points above and below them.
                .padding(.vertical, -5)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
        }
    }

    // MARK: Actions

    private func go(to next: Int) {
        Haptics.tap()
        withAnimation(.spring(response: 0.55, dampingFraction: 0.88)) { step = next }
        // Once the step has slid in, as in the quiz. Does nothing without VoiceOver.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            focusedStep = next
        }
    }

    private func finish(withReminder: Bool) {
        Haptics.success()
        let c = Calendar.current.dateComponents([.hour, .minute], from: reminderTime)
        store.state.reminderHour = c.hour ?? 8
        store.state.reminderMinute = c.minute ?? 0
        store.state.reminderEnabled = withReminder
        store.setFocus(groups: groups, regions: regions)
        Task {
            if withReminder {
                let granted = await Reminders.requestAuthorization()
                if !granted { store.state.reminderEnabled = false }
            }
            withAnimation(.smooth(duration: 0.7)) { store.completeOnboarding() }
            await Reminders.reschedule(store)
        }
    }
}

private struct PromiseRow: View {
    let symbol: String
    let title: String
    let text: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // The symbol beside the words, or above them at accessibility sizes, where beside it a long
        // word ("condensed") breaks on a 320-point screen.
        let row = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        row {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.faunaGold)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(.white)
                Text(text).font(.subheadline).foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Deep forest gradient with animal silhouettes drifting slowly upward.
struct DriftingBackdrop: View {
    private struct Mote {
        let symbol: String
        let x: Double, speed: Double, size: Double, phase: Double, spin: Double
    }

    /// Scattered once and kept. As a property of each view they were scattered afresh every
    /// time the screen in front redrew, so the silhouettes jumped on every tap and step.
    private static let motes: [Mote] = {
        var rng = SystemRandomNumberGenerator()
        let symbols = AnimalGroup.allCases.map(\.symbol) + ["leaf.fill", "tortoise.fill", "hare.fill", "ant.fill"]
        return (0..<22).map { i in
            Mote(symbol: symbols[i % symbols.count],
                 x: Double.random(in: 0...1, using: &rng),
                 speed: Double.random(in: 0.012...0.03, using: &rng),
                 size: Double.random(in: 16...38, using: &rng),
                 phase: Double.random(in: 0...1, using: &rng),
                 spin: Double.random(in: -20...20, using: &rng))
        }
    }()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.faunaInk
            TimelineView(.animation(paused: reduceMotion)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                GeometryReader { geo in
                    ForEach(Self.motes.indices, id: \.self) { i in
                        let m = Self.motes[i]
                        let progress = (m.phase + t * m.speed).truncatingRemainder(dividingBy: 1)
                        Image(systemName: m.symbol)
                            .font(.system(size: m.size))
                            .foregroundStyle(.white.opacity(0.07 + 0.05 * sin(progress * .pi)))
                            .rotationEffect(.degrees(m.spin * sin(t * 0.3 + m.phase * 6)))
                            .position(x: geo.size.width * (m.x + 0.04 * sin(t * 0.4 + m.phase * 10)),
                                      y: geo.size.height * (1.1 - progress * 1.2))
                    }
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
