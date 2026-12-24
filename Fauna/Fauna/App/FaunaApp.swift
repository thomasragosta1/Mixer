import Combine
import SwiftUI
import UserNotifications

@main
struct FaunaApp: App {
    @State private var store: AppStore

    init() {
        // `-FaunaDemo` launches with sample history (used for screenshots), and `-FaunaStore <animal>`
        // with it makes that today's animal, among ones whose photos the App Store may show;
        // `-FaunaOnboarding` starts fresh without touching saved progress.
        let args = ProcessInfo.processInfo.arguments
        let store: AppStore
        if args.contains("-FaunaDemo") {
            if let i = args.firstIndex(of: "-FaunaStore"), i + 1 < args.count {
                store = AppStore.demo(todayID: args[i + 1], past: AppStore.freePhotoAnimals)
            } else {
                store = AppStore.demo()
            }
            if let i = args.firstIndex(of: "-FaunaTab"), i + 1 < args.count {
                switch args[i + 1] {
                case "journal": store.selectedTab = .journal
                case "focus", "settings":
                    store.selectedTab = .journal
                    store.showSettings = true
                case "bookmarks": store.selectedTab = .bookmarks
                default: break
                }
            }
        } else if args.contains("-FaunaOnboarding") {
            store = AppStore(fileURL: nil)
        } else {
            store = AppStore()
        }
        _store = State(initialValue: store)
        // Set before launch finishes, so a tap that launched the app is heard too.
        ReminderTaps.shared.opened = { [weak store] in
            guard let store else { return }
            ShareSheet.dismiss()
            Task { await store.openFromReminder() }
        }
        UNUserNotificationCenter.current().delegate = ReminderTaps.shared
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .tint(.faunaMoss)
        }
    }
}

struct RootView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            if store.state.hasOnboarded {
                MainTabs()
                    .transition(.opacity)
            } else if store.savedStateLocked {
                // Only until the saved progress is read, as the app comes on screen.
                Color(.systemBackground).ignoresSafeArea()
            } else {
                OnboardingView()
                    .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.6), value: store.state.hasOnboarded)
        // On screen, so the phone is unlocked: read the saved progress if it was locked at launch.
        .onAppear { store.readLockedState() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            store.readLockedState()
            // The app is open, so the reminders already delivered have done their job. Left in
            // Notification Center, "Meet the Okapi" would open another animal on a later day.
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            store.refreshDay()
            Task {
                await Reminders.reschedule(store)
                await refreshContent()
            }
        }
        .task { await refreshContent() }
        // Offline at the last check (Airplane Mode switched off from Control Center makes the app
        // active before the radio is back): check again, and save upcoming animals, once it returns.
        .onChange(of: Connectivity.shared.isOnline) { _, online in
            guard online else { return }
            Task { await refreshContent() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            store.refreshDay()
            // A new day moves the queue on, so the reminder that names tomorrow's animal is
            // rebuilt as well.
            Task { await Reminders.reschedule(store) }
        }
    }
}

extension RootView {
    /// Picks up newly published animals and prepares upcoming ones for offline reading.
    /// Demo and onboarding launches (screenshots, UI tests) stay on the bundled library.
    fileprivate func refreshContent() async {
        guard !ContentSync.usesBundledLibraryOnly else { return }
        await OfflineLibrary.refresh(store)
    }
}

struct MainTabs: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        @Bindable var store = store
        TabView(selection: $store.selectedTab) {
            TodayView()
                .tabItem { Label("Today", systemImage: "sun.horizon.fill") }
                .tag(AppStore.Tab.today)
            JournalView()
                .tabItem { Label("Journal", systemImage: "book.closed.fill") }
                .tag(AppStore.Tab.journal)
            BookmarksView()
                .tabItem { Label("Bookmarks", systemImage: "bookmark.fill") }
                .tag(AppStore.Tab.bookmarks)
        }
        .sheet(isPresented: $store.showSettings) { FocusView() }
    }
}

#Preview("Today") {
    MainTabs()
        .environment(AppStore.demo())
        .tint(.faunaMoss)
}

#Preview("Onboarding") {
    OnboardingView()
        .environment(AppStore(fileURL: nil))
}

/// Articles hide the back arrow, which also switches off UIKit's edge swipe. Keep the swipe,
/// so a pushed article can still be closed by dragging from the left edge.
extension UINavigationController: UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === interactivePopGestureRecognizer else { return true }
        // Never mid-transition: a swipe that starts while a page is still sliding in can leave
        // the stack frozen.
        return viewControllers.count > 1 && transitionCoordinator == nil
    }
}
