import Foundation
import UserNotifications

/// What every daily reminder's identifier starts with.
private let reminderPrefix = "fauna.daily."

/// Schedules the daily "meet today's animal" notification for the next few weeks.
///
/// Only tomorrow's notification names its animal (the head of the queue). The queue moves on
/// one animal per day Fauna is opened, not per day, so a name promised any further ahead would
/// be wrong after a missed day; those days get the generic text. The schedule is rebuilt
/// whenever the queue changes: on launch, after an unlock, and after a focus change.
@MainActor
enum Reminders {
    private static let prefix = reminderPrefix
    private static let days = 30

    static func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    static func reschedule(_ store: AppStore) async {
        let status = await authorizationStatus()
        // Nothing waits after this point, so overlapping calls can't interleave: whichever gets
        // here last replaces the whole schedule, using the settings as they are now.
        replaceSchedule(store, allowed: status == .authorized || status == .provisional || status == .ephemeral)
    }

    /// Clears the schedule and builds it again in one step. Deliberately not `async`.
    private static func replaceSchedule(_ store: AppStore, allowed: Bool) {
        let center = UNUserNotificationCenter.current()
        // Fauna schedules nothing but these reminders.
        center.removeAllPendingNotificationRequests()

        let state = store.state
        guard allowed, state.hasOnboarded, state.reminderEnabled else { return }

        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        for offset in 1...days {
            guard let day = cal.date(byAdding: .day, value: offset, to: today) else { continue }
            var parts = cal.dateComponents([.year, .month, .day], from: day)
            parts.hour = state.reminderHour
            parts.minute = state.reminderMinute

            let message = text(daysAhead: offset, store: store)
            let content = UNMutableNotificationContent()
            content.title = message.title
            content.body = message.body
            content.sound = .default
            content.threadIdentifier = "daily-animal"

            let request = UNNotificationRequest(
                identifier: prefix + AppStore.dayKey(for: day),
                content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
            center.add(request, withCompletionHandler: nil)
        }
    }

    /// What the notification `offset` days from today says. Only tomorrow's can name its animal,
    /// and not while the date has moved back a day: "tomorrow" may then still be today's animal
    /// (see AppStore.refreshDay), so it gets the general text until the next new day.
    static func text(daysAhead offset: Int, store: AppStore) -> (title: String, body: String) {
        if offset == 1, store.state.heldDayKey == nil, let animal = store.upcomingDailyAnimals(count: 1).first {
            return ("Meet the \(animal.name)", "\(store.measured(animal.tagline)). \(animal.readingMinutes)-minute read.")
        }
        // Once every animal has been met, each day brings back the one seen longest ago. (Rebuilt
        // on every launch and unlock, so this changes the day the last one is met.)
        let title = store.undiscovered.isEmpty ? "An old friend is waiting" : "A new animal is waiting"
        return (title, "Today's creature is ready for you.")
    }
}

/// Hears a reminder being tapped, which opens today's animal wherever the app was left.
///
/// Only taps are handled: with no `willPresent`, a reminder due while Fauna is open stays out of
/// the way, as it always has.
final class ReminderTaps: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ReminderTaps()
    /// Set once at launch, before a tap that launched the app is passed on.
    var opened: (@MainActor () -> Void)?

    /// A tap on the reminder itself (not a dismissal from Notification Center) of a daily reminder.
    static func opensToday(action: String, request: String) -> Bool {
        action == UNNotificationDefaultActionIdentifier && request.hasPrefix(reminderPrefix)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if Self.opensToday(action: response.actionIdentifier, request: response.notification.request.identifier),
           let opened {
            Task { @MainActor in opened() }
        }
        completionHandler()
    }
}
