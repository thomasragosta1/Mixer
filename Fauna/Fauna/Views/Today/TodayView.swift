import SwiftUI

struct TodayView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var quizAnimal: Animal?
    @State private var path = NavigationPath()
    /// An animal picked from the quiz results, opened once the quiz has closed.
    @State private var pendingRead: Animal?

    /// How a new animal arrives: a gentle zoom, or a plain fade when Reduce Motion is on.
    private var arrival: AnyTransition {
        reduceMotion ? .opacity
                     : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 1.04)), removal: .opacity)
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let animal = store.currentAnimal {
                    AnimalArticleView(animal: animal, mode: .today) { quizAnimal = animal }
                        .id(animal.id)
                        .transition(arrival)
                } else {
                    ContentUnavailableView("No animal yet",
                                           systemImage: "pawprint",
                                           description: Text("Your first animal arrives as soon as you finish setting up."))
                }
            }
            .animation(.smooth(duration: 0.6), value: store.currentAnimal?.id)
            .navigationDestination(for: Animal.self) { AnimalArticleView(animal: $0, mode: .journal) }
        }
        .fullScreenCover(item: $quizAnimal, onDismiss: {
            if let next = pendingRead { pendingRead = nil; path.append(next) }
        }) {
            QuizView(animal: $0) { picked in pendingRead = picked }
        }
        .onChange(of: store.todayRootRequest) { path = NavigationPath() }
        .onChange(of: store.dismissRequest) {
            pendingRead = nil
            quizAnimal = nil
        }
        .onAppear {
            if ProcessInfo.processInfo.arguments.contains("-FaunaQuiz") { quizAnimal = store.currentAnimal }
        }
        .task(id: store.currentAnimal?.id) {
            // Warm tomorrow's photo so the next day opens instantly.
            let titles = store.upcomingDailyAnimals(count: 2).map(\.wikipediaTitle)
            await WikiImages.shared.prefetch(titles, size: .hero)
            // Whenever the reader moves on, top up the animals kept ready for offline reading.
            if !ProcessInfo.processInfo.arguments.contains("-FaunaDemo") { OfflineLibrary.prepare(store) }
        }
    }
}
