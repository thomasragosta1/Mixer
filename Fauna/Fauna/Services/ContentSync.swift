import CryptoKit
import Foundation

/// Keeps the animal library current without an App Store update.
///
/// The app ships with `animals.json` and `photos.json` in its bundle, so it always works
/// offline. When online, it fetches the same two files from jsDelivr, a free delivery network
/// (one small conditional request each, at most every few hours). If the published library
/// differs from what's installed, the new one is saved to disk and used from then on. Adding
/// animals is therefore just a matter of publishing an updated `animals.json`.
///
/// Which library wins:
/// 1. What the server last sent this build. If that is the bundled library itself (nothing
///    newer is published yet, or a bad publish was rolled back), any older download is dropped
///    and the bundle is used.
/// 2. After an app update, until the server has answered the new build: the bundle, plus the
///    downloaded animals the bundle doesn't have. Neither copy is known to be the newer one,
///    and an animal already met must not vanish because the app was updated.
/// 3. With no usable download: the bundle, which is always there and needs no network.
/// A download that doesn't decode, or looks incomplete, is never used and never replaces anything.
enum ContentSync {
    /// Where the published content lives: this repository's `library` branch, served by jsDelivr.
    /// The "Fauna content" workflow puts a library there once it has been checked. Every copy of
    /// this version asks here, so the branch and the repository must keep their names.
    static let baseURL = URL(string: "https://cdn.jsdelivr.net/gh/thomasragosta1/Mixer@library/")!

    /// How often to look for new content.
    static let checkInterval: TimeInterval = 6 * 60 * 60

    private static let lastCheckKey = "ContentSync.lastCheck"
    private static let etagKey = "ContentSync.etag."
    /// The build, named by the hash of its bundled library, that the server gave the saved
    /// `animals.json` to (or told that there is nothing newer than its bundle).
    private static let bundleHashKey = "ContentSync.bundleHash"
    /// A note kept beside the downloads, naming the build the saved ETags belong to.
    private static let buildNote = "build"

    static var directory: URL? {
        guard let support = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                          appropriateFor: nil, create: true) else { return nil }
        var dir = support.appendingPathComponent("Content", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Published content can always be downloaded again, so it stays out of backups.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    // MARK: Loading

    /// The library to start with (see "Which library wins" above).
    static func initialLibrary(bundle: Bundle = .main) -> [Animal] {
        // Demo and onboarding launches (screenshots, UI tests) and test runs use the bundled
        // library, so what they show matches the build being tested.
        if usesBundledLibraryOnly { return AnimalLibrary.load(bundle: bundle) }
        guard let dir = directory,
              let downloaded = try? Data(contentsOf: dir.appendingPathComponent("animals.json")) else {
            return AnimalLibrary.load(bundle: bundle)
        }
        return library(bundled: AnimalLibrary.load(bundle: bundle), downloaded: downloaded,
                       sameBuild: UserDefaults.standard.string(forKey: bundleHashKey) == bundleHash(bundle: bundle))
    }

    /// Chooses between the bundled library and a downloaded one. `sameBuild` says whether the
    /// download is the server's answer to this build, or was left by the build before an update.
    static func library(bundled: @autoclosure () -> [Animal], downloaded: Data?, sameBuild: Bool) -> [Animal] {
        guard let downloaded, let published = decodeLibrary(downloaded) else { return bundled() }
        if sameBuild { return published }
        let ours = bundled()
        let ids = Set(ours.map(\.id))
        return ours + published.filter { !ids.contains($0.id) }
    }

    /// Photo credits and files published alongside the library, if a copy was downloaded. Unlike
    /// the library, it is used across app updates: the photos already saved were made from it,
    /// so it goes on describing them until the server sends a newer one.
    static func cachedPhotos() -> Data? {
        if usesBundledLibraryOnly { return nil }
        guard let dir = directory else { return nil }
        return try? Data(contentsOf: dir.appendingPathComponent("photos.json"))
    }

    static var usesBundledLibraryOnly: Bool {
        let info = ProcessInfo.processInfo
        return info.arguments.contains("-FaunaDemo") || info.arguments.contains("-FaunaOnboarding")
            || info.environment["XCTestConfigurationFilePath"] != nil
    }

    static func bundleHash(bundle: Bundle = .main) -> String {
        guard let url = bundle.url(forResource: "animals", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return "" }
        return hash(data)
    }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A library is only accepted if it decodes and looks complete: never replace a good
    /// library with a truncated or half-written one.
    static func decodeLibrary(_ data: Data, minimumCount: Int = 20) -> [Animal]? {
        guard let animals = try? JSONDecoder().decode([Animal].self, from: data),
              animals.count >= minimumCount,
              Set(animals.map(\.id)).count == animals.count,
              animals.allSatisfy({ !$0.quiz.isEmpty && $0.quiz.allSatisfy { $0.choices.count >= 2 } })
        else { return nil }
        return animals
    }

    // MARK: Syncing

    struct Update {
        var animals: [Animal]?
        var photos: Data?
    }

    /// Checks for new content. Returns what changed, or nil when there's nothing new, it's too
    /// soon to check again, or the network isn't available.
    static func check(force: Bool = false, session: URLSession = .shared, bundle: Bundle = .main) async -> Update? {
        let defaults = UserDefaults.standard
        let now = Date()
        guard let dir = directory else { return nil }
        // The saved ETags stand for what the server last gave this build, as kept in this
        // folder. After an app update, or on a restored phone (the folder isn't backed up), they
        // stand for nothing: forget them and ask again in full, straight away. The note that
        // says whose they are is kept in the folder, so that it is lost along with the files.
        let currentBundle = bundleHash(bundle: bundle)
        let note = dir.appendingPathComponent(buildNote)
        if (try? String(contentsOf: note, encoding: .utf8)) != currentBundle {
            for name in ["animals.json", "photos.json"] { defaults.removeObject(forKey: etagKey + name) }
            defaults.removeObject(forKey: lastCheckKey)
            try? Data(currentBundle.utf8).write(to: note, options: .atomic)
        }
        // A last check in the future means the clock has been set back since: it doesn't count.
        if !force, let last = defaults.object(forKey: lastCheckKey) as? Date,
           last <= now, now.timeIntervalSince(last) < checkInterval {
            return nil
        }

        var update = Update()
        // Whether both files were answered and dealt with. If not (no network, a full disk),
        // the next check isn't made to wait out the interval.
        var settled = true

        // Photos first, so the library is the last thing saved: once it is, nothing waits on the
        // network before the store takes it. (A library saved but never taken would stay so:
        // the next check is told it hasn't changed, and its new animals never join the queue.)
        switch await fetch("photos.json", session: session) {
        case .failed:
            settled = false
        case .unchanged:
            break
        case .body(let data, let etag):
            if (try? JSONSerialization.jsonObject(with: data)) is [String: Any] {
                if (try? data.write(to: dir.appendingPathComponent("photos.json"), options: .atomic)) != nil {
                    update.photos = data
                    defaults.set(etag, forKey: etagKey + "photos.json")
                } else {
                    settled = false
                }
            } else {
                defaults.set(etag, forKey: etagKey + "photos.json")
                settled = false
            }
        }

        switch await fetch("animals.json", session: session) {
        case .failed:
            settled = false
        case .unchanged:
            break
        case .body(let data, let etag):
            // The ETag is only remembered once the file has been dealt with, so one that
            // couldn't be saved is fetched again.
            switch take(library: data, into: dir, bundle: bundle) {
            case .taken(let animals):
                update.animals = animals
                defaults.set(currentBundle, forKey: bundleHashKey)
                defaults.set(etag, forKey: etagKey + "animals.json")
            case .refused:
                // Remembered too, so a bad file isn't downloaded over and over: a corrected one
                // will have a new ETag.
                defaults.set(etag, forKey: etagKey + "animals.json")
                settled = false
            case .unsaved:
                settled = false
            }
        }

        if settled { defaults.set(now, forKey: lastCheckKey) }
        return update.animals == nil && update.photos == nil ? nil : update
    }

    /// What became of a library the server sent.
    enum Verdict: Equatable {
        /// It is now the library in force, and the folder says so. Carries the library to switch
        /// to, or nil when that is no change (the bundle's own, with no older download to drop).
        case taken([Animal]?)
        /// Not a usable library. Nothing changes: a bad library never replaces a good one.
        case refused
        /// Usable, but it couldn't be saved. Nothing changes, so that what is shown now and
        /// what the next launch loads stay the same.
        case unsaved
    }

    /// Deals with a library the server sent, saving it in `dir` (see "Which library wins").
    static func take(library data: Data, into dir: URL, bundle: Bundle = .main) -> Verdict {
        let files = FileManager.default
        let file = dir.appendingPathComponent("animals.json")
        if hash(data) == bundleHash(bundle: bundle) {
            // The published library is this build's own: nothing newer yet, or a bad publish
            // was rolled back. An older download must not outlive it.
            let hadDownload = files.fileExists(atPath: file.path)
            try? files.removeItem(at: file)
            if files.fileExists(atPath: file.path) { return .unsaved }
            return .taken(hadDownload ? AnimalLibrary.load(bundle: bundle) : nil)
        }
        guard let animals = decodeLibrary(data) else { return .refused }
        guard (try? data.write(to: file, options: .atomic)) != nil else { return .unsaved }
        return .taken(animals)
    }

    private enum Fetched {
        /// No answer, or not one that says anything about the file.
        case failed
        /// The file is the one last fetched (304).
        case unchanged
        case body(Data, etag: String?)
    }

    /// A conditional GET: returns the body only when the file changed since the last fetch.
    private static func fetch(_ name: String, session: URLSession) async -> Fetched {
        var request = URLRequest(url: baseURL.appendingPathComponent(name),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        if let etag = UserDefaults.standard.string(forKey: etagKey + name) {
            request.setValue(etag, forHTTPHeaderField: "If-None-Match")
        }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return .failed }
        switch http.statusCode {
        case 200: return .body(data, etag: http.value(forHTTPHeaderField: "ETag"))
        case 304: return .unchanged
        default: return .failed
        }
    }
}
