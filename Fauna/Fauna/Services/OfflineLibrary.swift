import UIKit

/// Keeps Fauna usable without a connection.
///
/// Article text for every animal is always on the device (bundled, or a newer published
/// library saved by ContentSync). Photos and range maps are the parts that need the network,
/// so this prepares them ahead of time for the animals the reader is likely to meet next:
/// today's, then the queue, then the rest. Photos for `target` of them, so at least 30 unmet
/// animals can be read offline at all times; maps only for the first `mapTarget`.
@MainActor
enum OfflineLibrary {
    /// How many upcoming animals to keep ready. Comfortably above the 30-animal minimum, so a
    /// reader who unlocks several in a row offline still has plenty left.
    static let target = 40
    /// How many of those get their map ahead of time: about a week of daily animals. Kept low
    /// because Apple allows its maps to be fetched ahead and stored only to a limited extent.
    static let mapTarget = 7

    private static var running: Task<Void, Never>?
    /// A request made while a run was going: the upcoming animals may have changed since it
    /// started (a new focus, an unlock, a library update), so another run follows it.
    private static var again = false
    private static var refreshing = false

    /// Checks for newly published animals (at most every few hours), then tops up the offline set.
    static func refresh(_ store: AppStore, force: Bool = false) async {
        // A launch asks twice (as the first screen appears, and as the app becomes active):
        // one check at a time, or everything is downloaded twice.
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        if let update = await ContentSync.check(force: force) {
            if let photos = update.photos { await WikiImages.shared.updateSources(from: photos) }
            if let animals = update.animals {
                store.applyLibrary(animals)
                await Reminders.reschedule(store)
            }
        }
        prepare(store)
    }

    /// Deletes maps kept long enough, then downloads photos and maps for the upcoming animals
    /// that don't have them yet. Runs in the background, one animal at a time; a call made while
    /// it runs is remembered and run after it.
    static func prepare(_ store: AppStore) {
        // Not before onboarding has built the queue: until then the upcoming animals are just
        // the first ones in the library. Today starts the run once the first animal is picked.
        guard store.state.hasOnboarded else { return }
        guard running == nil else { again = true; return }
        let animals = store.upcomingForOffline(count: target)
        let mapSize = CGSize(width: UIScreen.main.bounds.width - 44, height: 210)
        running = Task(priority: .utility) {
            // First, so it happens offline too, where the downloads can take a while to give up.
            await RangeSnapshots.shared.removeExpired()
            await WikiImages.shared.makeAvailableOffline(animals.map(\.wikipediaTitle))
            await RangeSnapshots.shared.prefetch(Array(animals.prefix(mapTarget)), size: mapSize)
            // Last, so neither of those waits: saved photos that need fetching again.
            await WikiImages.shared.refetchCopies()
            running = nil
            if again { again = false; prepare(store) }
        }
    }

    /// How many unmet animals can be read with photos right now, without a connection.
    static func readyCount(_ store: AppStore) -> Int {
        let met = store.metIDs
        return store.library.filter { !met.contains($0.id) && WikiImages.shared.isAvailableOffline($0.wikipediaTitle) }.count
    }

    /// The same count, worked out off the main thread: it looks for two files per unmet animal,
    /// which is enough to make a screen stutter as it opens.
    static func readyCountInBackground(_ store: AppStore) async -> Int {
        let met = store.metIDs
        let titles = store.library.filter { !met.contains($0.id) }.map(\.wikipediaTitle)
        return await Task.detached(priority: .userInitiated) {
            titles.filter { WikiImages.shared.isAvailableOffline($0) }.count
        }.value
    }
}
