import SwiftUI

/// Every animal you've met, plus blurred teasers of the ones still waiting.
struct JournalView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    /// How wide the stats card's content is, to tell whether its three tiles fit side by side.
    @State private var statsWidth: CGFloat = 0
    /// Two cards across; one at accessibility text sizes, where two leave the captions a few letters wide.
    private var columns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]
    }
    @State private var filter = JournalFilter.all

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    stats
                    if !store.journalAnimals.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Eyebrow("Animals you've met")
                                .accessibilityAddTraits(.isHeader)
                            let names = filterNames
                            Picker("Show", selection: $filter) {
                                Text("All").tag(JournalFilter.all)
                                Text(names.toTake).tag(JournalFilter.quizToTake)
                                Text(names.passed).tag(JournalFilter.completed)
                            }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("journal.filter")
                            if filter == .quizToTake && store.quizzesToTake.isEmpty {
                                emptyNote("You've passed every quiz so far.", symbol: "checkmark.seal.fill")
                            }
                            if filter == .completed && store.quizzesCompleted.isEmpty {
                                emptyNote("Pass an animal's quiz to earn its gold seal.", symbol: "rosette")
                            }
                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(shownItems) { item in
                                    if item.animal.id == store.currentAnimal?.id {
                                        // Today's animal lives on Today, where its quiz unlocks the next one.
                                        Button {
                                            store.showToday()
                                        } label: {
                                            JournalCard(animal: item.animal, date: item.entry.date,
                                                        passed: store.hasPassedQuiz(item.animal), isToday: true)
                                        }
                                        .buttonStyle(PressableStyle())
                                        .accessibilityHint("Opens Today")
                                    } else {
                                        NavigationLink(value: item.animal) {
                                            JournalCard(animal: item.animal, date: item.entry.date,
                                                        passed: store.hasPassedQuiz(item.animal))
                                        }
                                        .buttonStyle(PressableStyle())
                                    }
                                }
                            }
                        }
                    }
                    if !store.undiscovered.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Eyebrow("Still out there")
                                .accessibilityAddTraits(.isHeader)
                            Text("Read today's animal and pass its quiz to meet another.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(store.undiscovered) { animal in
                                Button {
                                    store.showToday()
                                } label: {
                                    LockedCard(animal: animal)
                                }
                                .buttonStyle(PressableStyle())
                                .accessibilityHint("Opens Today, where you can unlock your next animal")
                            }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 32)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Journal")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { store.showSettings = true } label: {
                        Image(systemName: "gearshape.fill")
                    }
                    .accessibilityLabel("Settings")
                }
            }
            .navigationDestination(for: Animal.self) { AnimalArticleView(animal: $0, mode: .journal) }
        }
    }

    /// The filter's names, shorter where a segment would cut them: a segment neither wraps nor shrinks
    /// its name, drawn at 13 points at every text size. "Quiz needed (6)" is wider than a third of a
    /// 320-point screen, and with a three-figure count wider than a third of a 375-point one.
    private var filterNames: (toTake: String, passed: String) {
        let toTake = store.quizzesToTake.count, passed = store.quizzesCompleted.count
        let full = (toTake: "Quiz needed (\(toTake))", passed: "Completed (\(passed))")
        guard statsWidth > 0 else { return full }
        let font = WholeWords.font(13, legibilityWeight == .bold ? .bold : .medium)
        // As wide as the stats card, whose content is 20 points in from either edge.
        let room = (statsWidth + 40) / 3 - 2
        let fits = [full.toTake, full.passed].allSatisfy { ($0 as NSString).size(withAttributes: [.font: font]).width <= room }
        return fits ? full : (toTake: "To quiz (\(toTake))", passed: "Passed (\(passed))")
    }

    private var shownItems: [AppStore.JournalItem] {
        switch filter {
        case .all: store.journalAnimals
        case .quizToTake: store.quizzesToTake
        case .completed: store.quizzesCompleted
        }
    }

    private func emptyNote(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
    }

    private var stats: some View {
        // The animals shown below, not every entry ever made: an update can take an animal out
        // of the library, and counting it here would disagree with the cards and the filters.
        let met = store.journalAnimals.count
        let total = store.library.count
        // The seven groups Focus filters by (mammals, birds, fish, insects...).
        let groups = Set(store.journalAnimals.map { $0.animal.group }).count
        // Side by side, or one under the other at the largest text sizes, or wherever a third of the
        // width is too narrow for a number and its label (larger text or a long count on a 320-point
        // screen, or a long count at xxxLarge).
        let tiles = dynamicTypeSize.isAccessibilitySize
            || statTilesTooNarrow(["\(store.streak)", "\(store.quizzesCompleted.count)/\(met)",
                                   "\(groups)/\(AnimalGroup.allCases.count)"])
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 12))
        // The count and its words on one baseline, or the words under the count at the largest
        // text sizes, where beside it "discovered" would break mid-word.
        let headline = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
        return VStack(alignment: .leading, spacing: 16) {
            headline {
                Text("\(met)")
                    .font(FaunaFont.display(54))
                    .contentTransition(.numericText())
                WholeWordsText(text: "of \(total) animals discovered", style: .headline, font: .system(.headline, design: .serif),
                               weight: .semibold, design: .serif, evenly: true)
                    .foregroundStyle(.secondary)
            }
            // One line for VoiceOver, not the number and then its words.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(met) of \(total) animals discovered")
            ProgressView(value: Double(met), total: Double(max(total, 1)))
                .tint(Color.faunaMoss)
            tiles {
                StatTile(value: "\(store.streak)", label: "day streak",
                         symbol: "flame.fill", tint: .orange)
                // Out of the animals met, since those are the quizzes there are to take.
                // Spoken "7 of 13", not as a fraction or a date.
                StatTile(value: "\(store.quizzesCompleted.count)/\(met)", label: "quizzes passed",
                         symbol: "checkmark.seal.fill", tint: .faunaMoss,
                         spoken: "\(store.quizzesCompleted.count) of \(met)")
                // The seven groups Focus filters by, so say so.
                StatTile(value: "\(groups)/\(AnimalGroup.allCases.count)",
                         label: "groups, like birds or fish",
                         symbol: "square.grid.2x2.fill", tint: .blue,
                         spoken: "\(groups) of \(AnimalGroup.allCases.count)")
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { statsWidth = $0 }
        .padding(20)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    /// A third of the card can be too narrow for "quizzes", "groups," or a count at its smallest (on a
    /// 320-point screen, a count from "100/100" at the default size; on wider ones a long count at xxxLarge).
    private func statTilesTooNarrow(_ counts: [String]) -> Bool {
        guard statsWidth > 0 else { return false }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let bold = legibilityWeight == .bold
        let caption = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits).pointSize,
                                        weight: bold ? .bold : .regular)
        // The count draws down to six tenths of its size before it would be cut short.
        let size = UIFont.preferredFont(forTextStyle: .title2, compatibleWith: traits).pointSize * 0.6
        let base = UIFont.systemFont(ofSize: size, weight: bold ? .heavy : .bold)
        let count = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
        // Three tiles 12 points apart, each with 12 points of padding either side.
        let room = (statsWidth - 24) / 3 - 24
        let words = ["streak", "quizzes", "passed", "groups,", "birds"].map { ($0 as NSString).size(withAttributes: [.font: caption]).width }
        return (words + counts.map { ($0 as NSString).size(withAttributes: [.font: count]).width }).contains { $0 > room }
    }
}

private enum JournalFilter: Hashable { case all, quizToTake, completed }

private struct StatTile: View {
    let value: String
    let label: String
    let symbol: String
    let tint: Color
    /// The value as VoiceOver should say it, when the written one reads badly ("7/13").
    var spoken: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(value)
                .font(.system(.title2, design: .rounded).weight(.bold))
                // A long count ("123/410") draws a little smaller rather than breaking in two.
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                // As many lines as the label needs: it's never cut short.
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(spoken ?? value) \(label)")
    }
}

private struct JournalCard: View {
    let animal: Animal
    let date: Date
    let passed: Bool
    var isToday = false
    /// At accessibility text sizes the grid has one column: the card is about twice as wide, so
    /// it takes the larger photo, and the name grows with the text so it stays above the caption.
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight
    @State private var cardWidth: CGFloat = 0

    var body: some View {
        AnimalPhoto(animal: animal, size: dynamicTypeSize.isAccessibilitySize ? .hero : .card)
            .aspectRatio(0.78, contentMode: .fit)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { cardWidth = $0 }
            .overlay {
                LinearGradient(colors: [.clear, .clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(animal.name)
                        .font(nameFont)
                        .foregroundStyle(.white)
                        // Room for the longest names ("Christmas Island Forest Skink"), and a
                        // long name draws a little smaller rather than being cut short ("Rabbs'
                        // Fringe-limbed Treefrog" on a 320-point screen needs about three quarters).
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                        .minimumScaleFactor(0.7)
                        .multilineTextAlignment(.leading)
                    Text(isToday ? "Today · tap to read" : date.formatted(.dateTime.month(.abbreviated).day()))
                        .font(.caption.weight(isToday ? .bold : .medium))
                        .foregroundStyle(isToday ? Color.faunaGold : .white.opacity(0.75))
                }
                .padding(14)
            }
            .overlay(alignment: .topTrailing) {
                if passed {
                    PassedSeal()
                        .padding(9)
                }
            }
            .overlay(alignment: .topLeading) {
                Image(systemName: animal.group.symbol)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(animal.group.onColor)
                    .frame(width: 26, height: 26)
                    .background(animal.group.color, in: Circle())
                    .padding(10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                // A gold frame for every quiz passed, so a full journal glitters.
                if passed {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(PassedSeal.gold, lineWidth: 2.5)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 10, y: 6)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(animal.name), met \(date.formatted(date: .abbreviated, time: .omitted))\(passed ? ", quiz passed" : "")")
    }

    /// The title style at accessibility sizes, else 19 points; smaller when the name's longest word
    /// is wider than the card, so no name breaks mid-word. Two columns on a 320-point screen leave
    /// 107 points, and "Hippopotamus" is 134 at 19 points; at AX4 and AX5 the one column is too
    /// narrow for it too.
    private var nameFont: Font {
        let ax = dynamicTypeSize.isAccessibilitySize
        let fitted = WholeWords.size([animal.name], full: ax ? WholeWords.pointSize(.title3, at: dynamicTypeSize) : 19,
                                     room: cardWidth - 28) {
            WholeWords.font($0, legibilityWeight == .bold ? .heavy : .bold, .serif)
        }
        return fitted.map { FaunaFont.display($0) } ?? (ax ? FaunaFont.display(.title3) : FaunaFont.display(19))
    }
}

/// The gold seal on a journal card whose quiz has been passed: a glowing medal with a white
/// check and a sparkle, which pops in when it first appears.
struct PassedSeal: View {
    static let gold = LinearGradient(
        colors: [Color(red: 1.0, green: 0.90, blue: 0.55), Color.faunaGold, Color(red: 0.80, green: 0.55, blue: 0.12)],
        startPoint: .topLeading, endPoint: .bottomTrailing)

    /// The mark in the middle: a check on the journal, a question mark before a quiz.
    var symbol = "checkmark"
    /// The seal's size in points; everything inside scales with it.
    var size: CGFloat = 34
    /// Slowly swells and settles, its glow rising and falling with it, like something breathing:
    /// for the seal that's still waiting on its quiz. Still when Reduce Motion is on.
    var breathing = false

    @State private var shown = false
    @State private var inhaled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let k = size / 34
        // The glow at rest, and at the bottom and top of a breath.
        let glowOpacity: Double = !breathing ? 0.8 : (inhaled ? 1 : 0.55)
        let glowRadius: CGFloat = !breathing ? 6 : (inhaled ? 12 : 5)
        ZStack {
            Image(systemName: "seal.fill")
                .font(.system(size: size))
                .foregroundStyle(Self.gold)
                .shadow(color: Color.faunaGold.opacity(glowOpacity), radius: glowRadius * k)
            Image(systemName: "seal")
                .font(.system(size: size, weight: .light))
                .foregroundStyle(.white.opacity(0.7))
            Image(systemName: symbol)
                .font(.system(size: 13 * k, weight: .black))
                .foregroundStyle(.white)
                .shadow(color: Color(red: 0.55, green: 0.35, blue: 0.0).opacity(0.6), radius: 1 * k, y: 1 * k)
            Image(systemName: "sparkle")
                .font(.system(size: 10 * k, weight: .bold))
                .foregroundStyle(.white)
                .offset(x: 15 * k, y: -15 * k)
                .opacity(shown ? 1 : 0)
        }
        .scaleEffect(shown || reduceMotion ? 1 : 0.4)
        .scaleEffect(inhaled ? 1.07 : 1)
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.5)) { shown = true }
        }
        .task(id: breathing && !reduceMotion) {
            guard breathing, !reduceMotion else {
                inhaled = false
                return
            }
            // Let the pop-in settle, then breathe: about five seconds in and out, a resting pace.
            try? await Task.sleep(for: .seconds(0.7))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { inhaled = true }
        }
        .accessibilityHidden(true)
    }
}

private struct LockedCard: View {
    let animal: Animal

    var body: some View {
        AnimalPhoto(animal: animal, size: .card)
            .blur(radius: 22)
            .saturation(0.7)
            .aspectRatio(0.78, contentMode: .fit)
            .overlay(Color.black.opacity(0.25))
            .overlay {
                VStack(spacing: 10) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.ultraThinMaterial, in: Circle())
                    Label(animal.group.singular, systemImage: animal.group.symbol)
                        .font(.caption.weight(.semibold))
                        // "Sea invertebrate" takes two lines at most: on a 320-point screen it draws a touch
                        // smaller at the largest text sizes rather than break "invertebrate" onto a third.
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                        .foregroundStyle(.white.opacity(0.9))
                    Text(animal.regions.first?.shortTitle ?? "")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.7))
                }
                .environment(\.colorScheme, .dark)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .accessibilityElement(children: .ignore)
            // The place too, as printed on the card, in full ("Eastern North America", not "E.").
            .accessibilityLabel("Undiscovered \(animal.group.singular.lowercased())"
                                + (animal.regions.first.map { ", \($0.title)" } ?? ""))
    }
}
