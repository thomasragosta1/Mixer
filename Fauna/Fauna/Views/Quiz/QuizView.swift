import Accessibility
import SwiftUI

/// Up to three multiple-choice questions about the animal just read. All must be right to
/// unlock the next animal; a miss explains the answer and offers another go.
struct QuizView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    let animal: Animal
    /// Practice quizzes (from the Journal) test you without unlocking a new animal.
    var practice = false
    /// Opens another animal's article: one picked from the "not quizzed yet" cards.
    var onRead: ((Animal) -> Void)? = nil

    private struct Item: Identifiable {
        let id = UUID()
        let prompt: String
        let choices: [String]
        let correct: Int
        let explanation: String
    }

    private enum Phase: Equatable { case asking, results }

    @State private var items: [Item] = []
    @State private var index = 0
    @State private var picked: Int?
    @State private var correctCount = 0
    @State private var phase: Phase = .asking
    @State private var shake = 0
    /// The animal that comes next, kept hidden until the reader chooses to meet it.
    @State private var upcoming: Animal?
    /// The day changed while this quiz was open, so `upcoming` is the new day's animal, already on Today.
    @State private var arrivedOvernight = false
    @State private var revealed = false
    /// Animals met but not yet quizzed, offered once this quiz is passed.
    @State private var toQuiz: [Animal] = []

    private var passed: Bool { correctCount == items.count && !items.isEmpty }
    /// VoiceOver's place, moved to the new question or the result: the button that brought
    /// them goes away with the old question, and they would otherwise arrive unannounced. Keyed
    /// by question (or "results"), so the one sliding out can't take it while both are on screen.
    @AccessibilityFocusState private var focusedHeadline: String?
    @State private var focusTask: Task<Void, Never>?
    /// How wide an answer button is inside its padding, to size the answers so no word breaks.
    @State private var choiceWidth: CGFloat = 0

    /// Names the question on screen, so it can be scrolled to its end.
    private static let questionID = "quiz.question"
    /// VoiceOver's place on the results screen (the pass and the retry heading alike).
    private static let resultsFocus = "quiz.results"

    /// How one question gives way to the next: a slide across, or a plain fade when Reduce
    /// Motion is on.
    private var questionTransition: AnyTransition {
        reduceMotion ? .opacity
                     : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                   removal: .move(edge: .leading).combined(with: .opacity))
    }

    /// How the explanation arrives: up from below, or a plain fade when Reduce Motion is on.
    private var feedbackTransition: AnyTransition {
        reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity)
    }

    var body: some View {
        ZStack {
            backdrop
            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                switch phase {
                case .asking:
                    if items.indices.contains(index) {
                        ScrollViewReader { proxy in
                            ScrollIfNeeded { question(items[index]).id(Self.questionID) }
                                .task(id: picked) { await showFeedback(proxy) }
                        }
                        .id(items[index].id)
                        .transition(questionTransition)
                    }
                case .results:
                    ScrollIfNeeded { results }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                }
            }
        }
        // The escape gesture (VoiceOver's two-finger scrub, Switch Control's and Full Keyboard
        // Access's escape) closes the quiz, as the Close button does.
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { dismiss() }
        .preferredColorScheme(.dark)
        .onAppear(perform: start)
        // A quiz closed within the moment before VoiceOver is moved doesn't reach for it.
        .onDisappear { focusTask?.cancel() }
    }

    // MARK: Chrome

    private var backdrop: some View {
        ZStack {
            AnimalPhoto(animal: animal, size: .card)
                .blur(radius: 40)
                .scaleEffect(1.3)
            LinearGradient(colors: [.black.opacity(0.55), .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack(spacing: 14) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
                    // A 44-point touch target around the 36-point circle...
                    .padding(4)
                    .contentShape(Rectangle())
            }
            // ...which takes no more room in the bar than the circle did.
            .padding(-4)
            .accessibilityLabel("Close")

            HStack(spacing: 6) {
                ForEach(items.indices, id: \.self) { i in
                    Capsule()
                        .fill(i < index || phase == .results ? Color.faunaGold :
                                (i == index ? Color.white : Color.white.opacity(0.22)))
                        .frame(height: 5)
                }
            }
            .animation(.smooth, value: index)
            .accessibilityHidden(true)

            Text(phase == .results ? "Done" : "\(index + 1) of \(items.count)")
                .font(.footnote.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
                // Always on one line: the capsules give way, not the count.
                .fixedSize()
                .frame(minWidth: 44, alignment: .trailing)
        }
    }

    // MARK: Question

    private func question(_ item: Item) -> some View {
        // As wide as an answer button: its inside and the 16 points of padding either side.
        let room = choiceWidth > 0 ? choiceWidth + 32 : 0
        return VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 20)
            Eyebrow("About the \(animal.name)", color: .faunaGold, room: room)
                .padding(.bottom, 12)
            Text(item.prompt)
                .displayFont(30, wholeWords: item.prompt, in: room)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityFocused($focusedHeadline, equals: item.id.uuidString)
                .padding(.bottom, 28)

            VStack(spacing: 12) {
                ForEach(item.choices.indices, id: \.self) { i in
                    choiceButton(item, i)
                }
            }
            .modifier(Shake(animatableData: CGFloat(shake)))

            if let picked {
                feedback(item, wasRight: picked == item.correct)
                    .padding(.top, 20)
                    .transition(feedbackTransition)
            }
            Spacer(minLength: 20)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 12)
    }

    private func choiceButton(_ item: Item, _ i: Int) -> some View {
        let letter = ["A", "B", "C", "D", "E"][min(i, 4)]
        let isPicked = picked == i
        let isCorrect = i == item.correct
        let revealedState: Color? = picked == nil ? nil : (isCorrect ? .green : (isPicked ? .red : nil))

        return Button {
            choose(i, in: item)
        } label: {
            // The letter beside the answer, or above it at accessibility sizes, where beside it a long
            // word ("Parthenogenesis") breaks mid-word.
            let row = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 14))
            row {
                ZStack {
                    Circle()
                        .fill(revealedState.map { AnyShapeStyle($0) } ?? AnyShapeStyle(Color.white.opacity(0.12)))
                        .frame(width: 34, height: 34)
                    if picked != nil && (isCorrect || isPicked) {
                        Image(systemName: isCorrect ? "checkmark" : "xmark")
                            .font(.system(size: 14, weight: .heavy))
                            .transition(.scale.combined(with: .opacity))
                    } else {
                        Text(letter).font(.system(.subheadline, design: .rounded).weight(.bold))
                            // The letter only labels the circle, which stays 34 points.
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                }
                .foregroundStyle(.white)
                Text(item.choices[i])
                    .font(choiceFont(item.choices))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            // The frame less its 16 points of padding either side; it doesn't depend on the text.
            .onGeometryChange(for: CGFloat.self) { $0.size.width - 32 } action: { choiceWidth = $0 }
            .background {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill((revealedState ?? .clear).opacity(0.22))
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder((revealedState ?? .white).opacity(revealedState == nil ? 0.12 : 0.8), lineWidth: revealedState == nil ? 1 : 2)
            }
            .opacity(picked != nil && !isCorrect && !isPicked ? 0.45 : 1)
        }
        .buttonStyle(PressableStyle())
        .disabled(picked != nil)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: picked)
        .accessibilityLabel(item.choices[i])
        .accessibilityValue(picked == nil ? "" : (isCorrect ? "Correct answer" : (isPicked ? "Your answer, incorrect" : "")))
        // For UI tests; identifiers are never spoken by VoiceOver.
        .accessibilityIdentifier(isCorrect ? "quiz.choice.correct" : "quiz.choice.wrong")
    }

    private func feedback(_ item: Item, wasRight: Bool) -> some View {
        // The symbol beside the words, or above them at accessibility sizes, like an answer's letter:
        // beside it a long word ("temperatures") breaks mid-word.
        let row = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return VStack(alignment: .leading, spacing: 16) {
            row {
                Image(systemName: wasRight ? "checkmark.circle.fill" : "info.circle.fill")
                    .font(.title3)
                    .foregroundStyle(wasRight ? .green : .orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(wasRight ? "Exactly right." : "Not quite.")
                        .font(.headline)
                        .foregroundStyle(.white)
                    WholeWordsText(text: item.explanation, style: .subheadline, font: .subheadline)
                        .foregroundStyle(.white.opacity(0.78))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button(action: advance) {
                Text(index + 1 < items.count ? "Next question" : "See results")
                    .foregroundStyle(wasRight ? Color.white : .onSystemColor)
            }
            .buttonStyle(ProminentPillStyle(tint: wasRight ? .faunaMoss : .orange))
        }
    }

    // MARK: Results

    @ViewBuilder
    private var results: some View {
        if passed {
            success
        } else {
            retry
        }
    }

    private var success: some View {
        VStack(spacing: 22) {
            Spacer()
            ZStack {
                ForEach(0..<3) { ring in
                    Circle()
                        .strokeBorder(Color.faunaGold.opacity(0.35 - Double(ring) * 0.1), lineWidth: 1.5)
                        .frame(width: 120 + CGFloat(ring) * 44, height: 120 + CGFloat(ring) * 44)
                        // With Reduce Motion on the rings fade in where they stand.
                        .scaleEffect(revealed || reduceMotion ? 1 : 0.6)
                        .opacity(revealed ? 1 : 0)
                        .animation(.spring(response: 0.7, dampingFraction: 0.6).delay(Double(ring) * 0.08), value: revealed)
                }
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 72, weight: .semibold))
                    .foregroundStyle(Color.faunaGold)
                    .symbolEffect(.bounce, value: revealed)
                    .accessibilityHidden(true)
            }
            .frame(height: 220)

            VStack(spacing: 8) {
                Text("\(items.count) for \(items.count). You really read it.")
                    .displayFont(28)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .accessibilityFocused($focusedHeadline, equals: Self.resultsFocus)
                WholeWordsText(text: successMessage, style: .callout, font: .callout, alignment: .center)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 14) {
                if let upcoming, !practice {
                    HiddenAnimalTile(animal: upcoming, caption: "Your next animal is ready")
                    Button {
                        // If the day rolled over while this was open, the hidden animal has already
                        // arrived as today's: closing shows it, and nothing more unlocks.
                        if !store.metIDs.contains(upcoming.id) { store.unlockReservedNow(after: animal) }
                        Task { await Reminders.reschedule(store) }
                        dismiss()
                    } label: {
                        Label("Meet my next animal", systemImage: "sparkles")
                    }
                    .buttonStyle(ProminentPillStyle(tint: .faunaMoss))
                    .accessibilityIdentifier("quiz.meetNext")
                }
                if showsCards {
                    unquizzedCards
                }
                Button {
                    dismiss()
                } label: {
                    Text((upcoming != nil && !practice) || showsCards ? "Not now" : (practice ? "Done" : "Back to today"))
                        // A touch target at least 44 points each way...
                        .padding(.vertical, 11)
                        .frame(minWidth: 44)
                        .contentShape(Rectangle())
                }
                .font(.headline)
                .foregroundStyle(.white.opacity(0.85))
                // ...in the room the words had before, with 6 points above and below them.
                .padding(.vertical, -5)
                .accessibilityIdentifier("quiz.notNow")
            }
            .opacity(revealed ? 1 : 0)
            .offset(y: revealed || reduceMotion ? 0 : 30)
            .animation(.spring(response: 0.6, dampingFraction: 0.8).delay(0.35), value: revealed)
            Spacer()
        }
        .padding(.horizontal, 24)
        .onAppear { revealed = true }
    }

    private var showsCards: Bool { !toQuiz.isEmpty && onRead != nil }

    /// The "not quizzed yet" cards' width: 132 points, 240 at accessibility text sizes, where a name
    /// wouldn't fit in 132 even on four lines. Above the default size a card is widened to its name's
    /// longest word, so no name breaks mid-word ("Hippopotam|us").
    private func cardWidth(for name: String) -> CGFloat {
        let base: CGFloat = dynamicTypeSize.isAccessibilitySize ? 240 : 132
        guard dynamicTypeSize > .large else { return base }
        let font = WholeWords.font(WholeWords.pointSize(.subheadline, at: dynamicTypeSize), legibilityWeight == .bold ? .bold : .semibold)
        let widest = WholeWords.widest([name], font: font)
        // 10 points of padding either side, and a point to spare.
        return max(base, ceil(widest) + 21)
    }

    /// Body, or above the default size a little smaller for every answer to a question that has a
    /// word wider than the button ("Parthenogenesis" at AX4 and AX5), so no answer breaks mid-word.
    private func choiceFont(_ choices: [String]) -> Font {
        let standard = Font.system(.body, design: .default).weight(.medium)
        guard dynamicTypeSize > .large, choiceWidth > 0 else { return standard }
        // At accessibility sizes the answer has the whole width under its letter; otherwise it sits
        // beside the 34-point circle, with 14 points of spacing either side (the row's Spacer too).
        let room = choiceWidth - (dynamicTypeSize.isAccessibilitySize ? 0 : 62)
        // Bold Text draws the answers heavier: measured bold, they fit either way.
        let fitted = WholeWords.size(choices, full: WholeWords.pointSize(.body, at: dynamicTypeSize), room: room) {
            WholeWords.font($0, legibilityWeight == .bold ? .bold : .medium)
        }
        return fitted.map { Font.system(size: $0, weight: .medium) } ?? standard
    }

    /// Animals already met whose quiz is still to take, as cards: tap one to read it.
    private var unquizzedCards: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(upcoming != nil && !practice ? "Or read one you haven't been quizzed on" : "Read one you haven't been quizzed on?")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.8))
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    ForEach(Array(toQuiz.enumerated()), id: \.element.id) { i, other in
                        Button {
                            Haptics.tap()
                            onRead?(other)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 0) {
                                AnimalPhoto(animal: other, size: .card)
                                    .frame(width: cardWidth(for: other.name), height: 96)
                                    .clipped()
                                Text(other.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                    // Two lines hold every name at the default size; larger text gets more.
                                    .lineLimit(dynamicTypeSize > .large ? 4 : 2, reservesSpace: true)
                                    // A long name ("Christmas Island Forest Skink") draws a
                                    // little smaller rather than being cut short.
                                    .minimumScaleFactor(0.85)
                                    .multilineTextAlignment(.leading)
                                    .padding(10)
                                    .frame(width: cardWidth(for: other.name), alignment: .leading)
                            }
                            .background(.ultraThinMaterial)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.15)))
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel("Read about the \(other.name)")
                        .accessibilityIdentifier("quiz.read.\(i)")
                    }
                }
                .padding(.horizontal, 24)
            }
            .scrollIndicators(.hidden)
            .padding(.horizontal, -24)
        }
    }

    private var retry: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "book.and.wrench.fill")
                .font(.system(size: 60))
                .foregroundStyle(.orange)
                .symbolEffect(.bounce, value: phase)
                .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text("\(correctCount) of \(items.count). " + (correctCount == items.count - 1 ? "So close." : "Not yet."))
                    .displayFont(30)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .accessibilityFocused($focusedHeadline, equals: Self.resultsFocus)
                // A quiz that can unlock nothing (practice, or every animal met) doesn't say that it does.
                Text(practice || !store.canUnlockAnywhere
                     ? "Every answer needs to be right to pass. Everything you need is in the article."
                     : "Every answer needs to be right to unlock the next animal. Everything you need is in the article.")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 12) {
                Button("Read it again") {
                    // If the day changed while the quiz was open, Today now shows the new day's
                    // animal: this one's article is opened over it, as the button says.
                    if !practice, store.currentAnimal?.id != animal.id { onRead?(animal) }
                    dismiss()
                }
                    .buttonStyle(ProminentPillStyle(tint: .faunaMoss))
                Button {
                    withAnimation(.smooth) { start() }
                    focusHeadline()
                } label: {
                    Text("Try the questions again")
                        // A touch target 44 points tall...
                        .padding(.vertical, 11)
                        .contentShape(Rectangle())
                }
                .font(.headline)
                .foregroundStyle(.white.opacity(0.85))
                // ...in the room the words had before, with 8 points above and below them.
                .padding(.vertical, -3)
            }
            Spacer()
        }
        .padding(.horizontal, 28)
    }

    // MARK: Logic

    private func start() {
        var asked = animal.quiz.prefix(3).shuffled()
        // The App Store's picture always shows the same question.
        if ProcessInfo.processInfo.arguments.contains("-FaunaStore") { asked.sort { $0.prompt.count > $1.prompt.count } }
        items = asked.map { q in
            let order = q.choices.indices.shuffled()
            return Item(prompt: store.measured(q.prompt),
                        choices: order.map { store.measured(q.choices[$0]) },
                        correct: order.firstIndex(of: 0) ?? 0,
                        explanation: store.measured(q.explanation))
        }
        index = 0
        picked = nil
        correctCount = 0
        upcoming = nil
        arrivedOvernight = false
        toQuiz = []
        revealed = false
        phase = .asking
    }

    private func choose(_ i: Int, in item: Item) {
        guard picked == nil else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { picked = i }
        if i == item.correct {
            correctCount += 1
            Haptics.success()
        } else {
            Haptics.error()
            // The wobble is only for show: the colours and the explanation already say it.
            if !reduceMotion { withAnimation(.linear(duration: 0.4)) { shake += 1 } }
        }
    }

    /// On a small screen the explanation makes a question too tall to fit, so it starts to
    /// scroll from the top with "Next question" out of sight below. Brings the end into view.
    private func showFeedback(_ proxy: ScrollViewProxy) async {
        guard picked != nil else { return }
        // A moment for the layout to catch up: the scrolling version of the question only
        // exists once the answer has made it too tall.
        try? await Task.sleep(for: .milliseconds(100))
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.3)) {
            proxy.scrollTo(Self.questionID, anchor: .bottom)
        }
        // VoiceOver can't see the colours, and loses its place when the question starts to
        // scroll, so say how it went.
        guard let choice = picked, items.indices.contains(index) else { return }
        let item = items[index]
        let said = choice == item.correct
            ? "Exactly right. " + item.explanation
            : "Not quite. The answer is " + item.choices[item.correct] + ". " + item.explanation
        // High priority, so VoiceOver's own reaction to the tap doesn't cut the explanation off.
        var announcement = AttributedString(said)
        announcement.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(announcement).post()
    }

    private var successMessage: String {
        if practice { return "The \(animal.name) is yours." }
        guard upcoming != nil else { return "You've discovered every animal in Creaturely. Come back tomorrow." }
        if arrivedOvernight { return "A new day has begun, and it's already here." }
        return "Meet it now, or it'll be waiting tomorrow."
    }

    private func advance() {
        // Only once per answer: the outgoing question's button still takes taps while it
        // slides (or fades) away, and a second call would skip the next question.
        guard picked != nil, phase == .asking else { return }
        Haptics.tap()
        if index + 1 < items.count {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) {
                index += 1
                picked = nil
            }
        } else {
            if passed && practice {
                store.markQuizPassed(animal)
                Haptics.success()
            } else if passed {
                store.markQuizPassed(animal)
                // If the day rolled over while the quiz was open, the new day's animal is already
                // on Today: show that one as next, so closing reveals it and nothing extra unlocks.
                arrivedOvernight = store.currentAnimal?.id != animal.id
                upcoming = arrivedOvernight ? store.currentAnimal : store.reserveNext()
                Task { await Reminders.reschedule(store) }
                Haptics.success()
            }
            if passed {
                // Quizzes still to take, newest first; a random quiz never unlocks a new animal.
                // The animal kept hidden above is left out: after a day change it is already in
                // the journal, and a card would show the very photo and name the tile hides.
                var skip: Set<String> = [animal.id]
                if !practice, let hidden = upcoming { skip.insert(hidden.id) }
                toQuiz = Array(store.unquizzed(excluding: skip).prefix(12))
            }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.85)) { phase = .results }
        }
        focusHeadline()
    }

    /// Takes VoiceOver to the new question's prompt or the result's heading, once it has slid in,
    /// so it is read out. Does nothing without VoiceOver.
    private func focusHeadline() {
        let target = phase == .results ? Self.resultsFocus
                                       : (items.indices.contains(index) ? items[index].id.uuidString : nil)
        focusedHeadline = nil
        focusTask?.cancel()
        focusTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            focusedHeadline = target
        }
    }
}

/// Horizontal wobble for a wrong answer.
private struct Shake: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 9 * sin(animatableData * .pi * 4), y: 0))
    }
}
