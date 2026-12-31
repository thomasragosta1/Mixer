import CloudKit
import Foundation
import Observation
import UIKit
import FourTrackCore

/// Keeps projects in step across a person's devices through their own iCloud
/// (the private CloudKit database, which only they can read; the developer
/// has no access). Built on `CKSyncEngine`, which schedules the network work,
/// retries and resumes after the app is killed.
///
/// In iCloud, each project is one small record (project.json and a manifest
/// of its audio files) and each audio file is its own immutable record, so a
/// slider tweak sends a few kilobytes and a new take sends only that take.
/// Conflicts are settled per project: the most recently edited version wins.
/// A project that's open is only updated while nothing has been edited since
/// it was opened. Otherwise the update waits, and the person is told.
/// What an update does to the files on this device is in `IncomingUpdate`.
@Observable
@MainActor
final class CloudSync {
    static let shared = CloudSync()

    enum Status: Equatable {
        case off
        case checking
        case noAccount
        case syncing
        case upToDate
        case storageFull
        case failed(String)

        var text: String {
            switch self {
            case .off: "Off"
            case .checking: "Checking iCloud…"
            case .noAccount: "Sign in to iCloud in Settings to sync."
            case .syncing: "Syncing…"
            case .upToDate: "Up to date"
            case .storageFull: "Your iCloud storage is full. Projects stay on this iPhone."
            case .failed(let message): message
            }
        }
    }

    private(set) var status: Status = .off

    /// Posted when projects on disk changed because of another device.
    static let projectsChanged = Notification.Name("CloudSyncProjectsChanged")

    @ObservationIgnored private var store: ProjectStore?
    @ObservationIgnored private var engine: CKSyncEngine?
    @ObservationIgnored private var disk = SyncDisk()
    /// What's in ledger.json now, so it's only written when something changed.
    @ObservationIgnored private var savedDisk: SyncDisk?
    /// The switch in Settings.
    @ObservationIgnored private var isWanted = false
    /// The person just turned the switch on: that means the account that's
    /// signed in now, whichever it was before.
    @ObservationIgnored private var acceptsNewAccount = false
    @ObservationIgnored private var startTask: Task<Void, Never>?
    /// Projects saved or deleted since the last scan.
    @ObservationIgnored private var changedProjects: Set<UUID> = []
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    /// Nothing is known yet about what's in iCloud (sync was just switched on,
    /// or its notes were lost), so nothing is sent before a first look.
    @ObservationIgnored private var awaitingFirstFetch = false
    @ObservationIgnored private var lastFetch: Date?
    /// Project records being sent.
    @ObservationIgnored private var sentProjects: [String: SentProject] = [:]
    @ObservationIgnored private var staging: Set<String> = []

    private struct SentProject {
        var hash: UInt64
        var remoteIDs: Set<String>
        /// Every version tried since the last confirmed save. One may have
        /// arrived without this device hearing about it.
        var tried: Set<UInt64>
    }

    // The project on screen.
    @ObservationIgnored private var openProject: UUID?
    @ObservationIgnored private weak var openScreen: OpenProjectSyncDelegate?
    /// Its last-edited time when it was opened.
    @ObservationIgnored private var openedVersion: Date?
    /// The edit times this device has sent since then. Another device can send
    /// the same edit back with a Clean Up copy added: that's nothing new.
    @ObservationIgnored private var ownEdits: Set<Date> = []
    /// The waiting update the person has been told about, by its edit time.
    @ObservationIgnored private var toldAbout: Date?
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    /// The last update applied here, for a screen that loaded just before it.
    @ObservationIgnored private var lastApplied: (id: UUID, at: Date)?

    // Problems, shown as the status until they're solved.
    /// Records that didn't fit in the person's iCloud storage.
    @ObservationIgnored private var didNotFit: Set<String> = []
    @ObservationIgnored private var lastSendError: String?
    /// Uploads whose compressed copy couldn't be written.
    @ObservationIgnored private var stagingFailures: Set<String> = []
    /// Projects whose waiting update or delete couldn't be carried out (or
    /// copied aside first).
    @ObservationIgnored private var failedUpdates: Set<UUID> = []
    @ObservationIgnored private var projectsAreMissing = false
    /// Projects with audio that's gone from this device but not from iCloud.
    @ObservationIgnored private var lostAudioIn: Set<UUID> = []

    private let zoneID = CKRecordZone.ID(zoneName: SyncNames.zoneName)

    // MARK: Folders

    private static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CloudSync", isDirectory: true)
    }
    private static var diskURL: URL { folder.appendingPathComponent("ledger.json") }
    private static var engineStateURL: URL { folder.appendingPathComponent("engine.json") }
    private static var outgoingFolder: URL { folder.appendingPathComponent("Outgoing", isDirectory: true) }
    private static var incomingFolder: URL { folder.appendingPathComponent("Incoming", isDirectory: true) }

    // MARK: Lifecycle

    /// False in a build that was signed without iCloud (the switch is hidden;
    /// touching CloudKit there would crash).
    static var isAvailable: Bool {
        Bundle.main.object(forInfoDictionaryKey: "FTCloudSyncAvailable") as? Bool ?? true
    }

    /// Called once at launch with the app's project store.
    func configure(store: ProjectStore, enabled: Bool) {
        self.store = store
        // Detached: a save made while the engine is telling us something isn't
        // part of that (it refuses to fetch or send from there).
        store.onChange = { id in
            Task.detached { @MainActor in CloudSync.shared.localChange(id) }
        }
        // Deletions noted by an earlier version get a date, once.
        if UserDefaults.standard.stringArray(forKey: Self.deletedKey) != nil { Self.deletedHere = Self.deletedHere }
        purgeSafetyCopies()
        isWanted = enabled
        if !enabled, let reason = UserDefaults.standard.string(forKey: Self.offReasonKey) { status = .failed(reason) }
        guard Self.isAvailable else { return }
        // Signed in to iCloud (or it became available) while the app is open.
        _ = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in
            Task { @MainActor in CloudSync.shared.startIfWanted() }
        }
        startIfWanted()
    }

    /// Old safety copies go whether sync is on or not.
    private func purgeSafetyCopies() {
        Task { await offMain(qos: .utility) { SafetyCopies.purge() } }
    }

    func setEnabled(_ on: Bool) {
        isWanted = on
        UserDefaults.standard.removeObject(forKey: Self.offReasonKey)
        if on {
            acceptsNewAccount = true
            startIfWanted()
        } else {
            stop()
            status = .off
        }
    }

    private func startIfWanted() {
        guard isWanted, engine == nil else { return }
        startTask?.cancel()
        startTask = Task { await start() }
    }

    /// The Apple Account sync was set up with (an ID that only means anything
    /// to this app).
    private static let accountKey = "syncAccount"

    private func start() async {
        guard engine == nil, store != nil, Self.isAvailable, !DemoContent.isEnabled, !Task.isCancelled else { return }
        status = .checking
        let container = CKContainer.default()
        let state = (try? await container.accountStatus()) ?? .couldNotDetermine
        let account = state == .available ? (try? await container.userRecordID())?.recordName : nil
        // Switched off, or started again, while waiting for the answer.
        guard !Task.isCancelled, isWanted, engine == nil else { return }
        guard state == .available else {
            status = state == .noAccount ? .noAccount : .failed(Self.unavailableText)
            return
        }
        let known = UserDefaults.standard.string(forKey: Self.accountKey)
        var saved = Self.loadEngineState()
        if let known, let account, known != account {
            guard acceptsNewAccount else {
                accountSwitched()
                return
            }
            // Notes about the other account don't say anything about this one.
            resetSyncState()
            saved = nil
        }
        if known != nil, account == nil, saved == nil {
            // Signed in again, but not known as whom: nothing is sent until it is.
            status = .failed(Self.unavailableText)
            return
        }
        if let account {
            UserDefaults.standard.set(account, forKey: Self.accountKey)
            acceptsNewAccount = false
        }

        if let loaded = Self.loadDisk() {
            disk = loaded
        } else {
            // No notes, or damaged ones: look at everything in iCloud again
            // instead of trusting an engine that has already seen it.
            resetSyncState()
            saved = nil
        }
        for dir in [Self.folder, Self.outgoingFolder, Self.incomingFolder] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        awaitingFirstFetch = disk.fetchedOnce != true && (saved == nil || disk.ledger.projects.isEmpty)
        clearProblems()
        lastFetch = nil
        purgeArrivedAudio()
        // An update of the app may be able to read them now.
        disk.unread = disk.unread?.mapValues { _ in false }

        var config = CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: saved,
            delegate: self
        )
        config.automaticallySync = true
        let engine = CKSyncEngine(config)
        self.engine = engine
        if !disk.zoneCreated {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        }
        status = .syncing
        await scanAll()
        await refresh()
    }

    private func stop() {
        engine = nil
        startTask?.cancel()
        scanTask?.cancel()
        settleTask?.cancel()
        settleTask = nil
        sentProjects = [:]
        clearProblems()
    }

    private func clearProblems() {
        didNotFit = []
        lastSendError = nil
        stagingFailures = []
        failedUpdates = []
        projectsAreMissing = false
    }

    /// Sync turns itself off and says why. Projects stay on this device.
    private func turnOff(because reason: String) {
        stop()
        resetSyncState()
        AppSettings.shared.iCloudSync = false
        isWanted = false
        status = .failed(reason)
        UserDefaults.standard.set(reason, forKey: Self.offReasonKey)
    }

    /// Why sync turned itself off, until the switch is used again: Settings may
    /// not be opened before the app has been restarted.
    private static let offReasonKey = "syncOffReason"

    /// Someone else's iCloud: never fill it with this device's projects
    /// without being asked.
    private func accountSwitched() {
        turnOff(because: "This iPhone uses a different Apple Account now, so sync was turned off. Turn it on to copy your projects to this account.")
    }

    /// The person deleted this app's iCloud data (Settings → iCloud). Respect
    /// that: stop syncing rather than upload everything again.
    private func iCloudDataDeleted() {
        turnOff(because: "Four-Track's iCloud data was deleted, so sync was turned off. Your projects are still on this iPhone.")
    }

    private static let unavailableText = "iCloud isn't available right now. Sync starts when it is."

    /// Asks iCloud for other devices' changes. False if it couldn't be reached.
    @discardableResult
    private func refresh() async -> Bool {
        guard let engine else { return false }
        do { try await engine.fetchChanges() } catch { return false }
        guard engine === self.engine else { return false }
        lastFetch = Date()
        if awaitingFirstFetch {
            awaitingFirstFetch = false
            disk.fetchedOnce = true
            await scanAll()
        }
        return true
    }

    /// App came to the front: pick up other devices' changes.
    func appBecameActive() {
        purgeSafetyCopies()
        guard engine != nil else {
            startIfWanted()
            return
        }
        Task {
            await refresh()
            await scanAll()
        }
    }

    /// App going to the background: send what's waiting, including a take that
    /// was only just finished and still has to be compressed.
    func appWillResignActive() {
        guard engine != nil else { return }
        beginBackgroundTime()
        Task {
            await scanAll()
            while !staging.isEmpty, engine != nil {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            try? await engine?.sendChanges()
            // Deletes are sent after a look at iCloud, on their own.
            while isSendingDeletes, engine != nil {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            endBackgroundTime()
        }
    }

    @ObservationIgnored private var backgroundTime = UIBackgroundTaskIdentifier.invalid

    /// iOS suspends the app within seconds otherwise.
    private func beginBackgroundTime() {
        guard backgroundTime == .invalid else { return }
        backgroundTime = UIApplication.shared.beginBackgroundTask(withName: "iCloud sync") { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTime() }
        }
    }

    private func endBackgroundTime() {
        guard backgroundTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTime)
        backgroundTime = .invalid
    }

    // MARK: The project on screen

    /// The project on screen was saved again, but by nobody's edit: a newer
    /// version can still take its place without a question.
    func openProjectIsUnedited(_ id: UUID) {
        if openProject == id { openedVersion = localProject(id)?.updatedAt }
    }

    /// `delegate` is the screen's model (held weakly). Without one, updates
    /// wait until the project is closed.
    func projectOpened(_ id: UUID, delegate: OpenProjectSyncDelegate? = nil) {
        openProject = id
        openScreen = delegate
        openedVersion = localProject(id)?.updatedAt
        ownEdits = []
        toldAbout = nil
        // Replaced while the screen was being built: it may show the old version.
        if let lastApplied, lastApplied.id == id, Date().timeIntervalSince(lastApplied.at) < 5 {
            delegate?.remoteUpdateApplied()
        }
        guard engine != nil else { return }
        // Bring it up to date before editing starts, where possible.
        Task { await refresh() }
    }

    func projectClosed(_ id: UUID) {
        if openProject == id {
            openProject = nil
            openScreen = nil
        }
        guard engine != nil else { return }
        settleIncoming(id)
        putBackLostAudio(id)
        saveDisk()
        updateStatus()
    }

    /// When the other device's version that's waiting was edited. nil if none
    /// is (any more).
    func waitingUpdateDate(_ id: UUID) -> Date? {
        guard let incoming = disk.incoming[id], !incoming.deleted else { return nil }
        return incoming.updatedAt
    }

    /// The person chose this device's version, and it has been saved as the
    /// newest edit: it replaces the other one in iCloud.
    func keepOurs(_ id: UUID) {
        guard let incoming = disk.incoming[id], !incoming.deleted else { return }
        // Also the answer to an update that arrived while the question was up.
        toldAbout = incoming.updatedAt
        dropIncoming(id)
        replaceRemote(id, manifest: incoming.manifest, isOlder: true)
        saveDisk()
        updateStatus()
    }

    /// Why the other device's version isn't on screen yet.
    enum WaitingUpdateError: LocalizedError {
        case gone
        case downloading
        case failed

        var errorDescription: String? {
            switch self {
            case .gone: "The newer version isn't available any more, so this one stays."
            case .downloading: "The newer version is still downloading. You'll be asked again when it's here. If you close this project before that, the newer version replaces it, unless you've made more changes here."
            case .failed: "The newer version couldn't be saved. Free up some space on this iPhone, then close this project and open it again."
            }
        }
    }

    /// The person chose the other device's version, or changed nothing here.
    /// This device's goes to the safety copies first. If it can't be done yet,
    /// a choice is remembered, and carried out once the project is closed.
    func applyWaitingUpdate(_ id: UUID) throws {
        guard waitingUpdateDate(id) != nil else { throw WaitingUpdateError.gone }
        if applyIncoming(id) { return }
        // With nothing changed here, nobody was asked: the newest edit still wins.
        if openScreen?.canAcceptRemoteUpdate != true { disk.incoming[id]?.chosenOver = localProject(id)?.updatedAt }
        saveDisk()
        guard !missingAudio(id).isEmpty else { throw WaitingUpdateError.failed }
        // The person may be recording by then, so the screen asks once more.
        toldAbout = nil
        fetchMissingAudio()
        throw WaitingUpdateError.downloading
    }

    // MARK: Safety copies

    /// What sync replaced or removed in the last 30 days, newest first.
    static func safetyCopies() -> [SafetyCopy] { SafetyCopies.list() }

    /// Brings a copy back as a new project.
    static func restoreSafetyCopy(_ copy: SafetyCopy, store: ProjectStore) throws -> Project {
        try SafetyCopies.restore(copy, to: store)
    }

    static func deleteSafetyCopy(_ copy: SafetyCopy) { SafetyCopies.delete(copy) }

    // MARK: Local changes → iCloud

    /// Projects the person permanently deleted on this device, and when (also
    /// while sync was off). Only these are ever deleted from iCloud: a project
    /// that's merely missing from disk is never treated as a deletion. An
    /// entry goes once iCloud has confirmed the delete.
    private static let deletedKey = "syncLocallyDeletedProjects"
    private static var deletedHere: [UUID: Date] {
        get {
            let defaults = UserDefaults.standard
            if let dates = defaults.dictionary(forKey: deletedKey) as? [String: Double] {
                return Dictionary(uniqueKeysWithValues: dates.compactMap { key, value in UUID(uuidString: key).map { ($0, Date(timeIntervalSince1970: value)) } })
            }
            // Earlier versions kept no date.
            let ids = (defaults.stringArray(forKey: deletedKey) ?? []).compactMap(UUID.init(uuidString:))
            return Dictionary(ids.map { ($0, Date()) }, uniquingKeysWith: { a, _ in a })
        }
        set {
            let dates = Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.uuidString, $0.value.timeIntervalSince1970) })
            UserDefaults.standard.set(dates, forKey: deletedKey)
        }
    }

    /// The app itself is about to delete a project nothing was ever done with
    /// here. Dated when it was last touched, not now: if another device has
    /// recorded into it since, that wins, even when this one hasn't heard yet.
    static func willClearAway(_ project: Project) {
        deletedHere[project.id] = project.updatedAt
    }

    private func isHere(_ id: UUID) -> Bool {
        guard let store else { return false }
        return FileManager.default.fileExists(atPath: store.metadataURL(for: id).path)
    }

    private func localProject(_ id: UUID) -> Project? {
        guard let store else { return nil }
        return store.metadataData(for: id).flatMap(store.decodeProject)
    }

    private func localChange(_ id: UUID) {
        if let store {
            let isGone = !FileManager.default.fileExists(atPath: store.directory(for: id).path)
            var deleted = Self.deletedHere
            if isGone != (deleted[id] != nil) {
                deleted[id] = isGone ? Date() : nil
                Self.deletedHere = deleted
            }
        }
        guard engine != nil else { return }
        changedProjects.insert(id)
        // Saves come in bursts while editing; settle first.
        scanTask?.cancel()
        scanTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            if awaitingFirstFetch { await refresh() }
            scanChanged()
        }
    }

    /// Looks at the projects saved since the last scan.
    private func scanChanged() {
        guard engine != nil, !awaitingFirstFetch else { return }
        let ids = changedProjects
        changedProjects = []
        for id in ids {
            settleIncoming(id)
            scanProject(id)
        }
        finishScan()
    }

    /// Looks at every project. The reading is done off the main thread; only
    /// the ones that differ from what iCloud has are looked at again here.
    private func scanAll() async {
        guard engine != nil, let store, !awaitingFirstFetch else { return }
        for id in Array(disk.incoming.keys) { settleIncoming(id) }
        let ledger = disk.ledger
        var different = await offMain { Self.differences(in: store, from: ledger) }
        guard engine != nil else { return }
        different.formUnion(disk.gone?.keys.map { $0 } ?? [])
        for id in different { scanProject(id) }
        finishScan()
    }

    private func finishScan() {
        passOnDeletions()
        saveDisk()
        updateStatus()
        fetchMissingAudio()
        fetchUnread()
    }

    /// Projects whose project.json or audio isn't what the ledger says.
    private nonisolated static func differences(in store: ProjectStore, from ledger: SyncLedger) -> Set<UUID> {
        let uploading = Set(ledger.outgoing.values.map(\.projectID))
        return Set(store.allProjectIDs().filter { id in
            guard !uploading.contains(id), let state = ledger.projects[id], let data = store.metadataData(for: id),
                  state.metadataHash == SyncPlanner.hash(data) else { return true }
            let files = store.syncableFiles(in: id)
            return files.count != state.files.count || files.contains { state.files[$0.key]?.fingerprint != $0.value }
        })
    }

    private func passOnDeletions() {
        var deleted = Self.deletedHere
        for id in deleted.keys where isHere(id) { deleted[id] = nil }
        if deleted != Self.deletedHere { Self.deletedHere = deleted }
        for (id, date) in deleted {
            // Edited on another device after it was deleted here: it comes back.
            if let incoming = disk.incoming[id], !incoming.deleted, incoming.updatedAt > date { continue }
            if disk.ledger.projects[id] != nil || disk.incoming[id] != nil { deleteRemote(id) }
        }
        // Gone from this device without having been deleted: a storage
        // problem, so iCloud keeps its copy.
        projectsAreMissing = disk.ledger.projects.keys.contains { deleted[$0] == nil && disk.incoming[$0] == nil && !isHere($0) }
    }

    private func scanProject(_ id: UUID) {
        guard let engine, let store, !awaitingFirstFetch else { return }
        // Another device's version is waiting to be applied, or can't be read
        // here: don't send over it.
        guard disk.incoming[id] == nil, disk.unread?[id] == nil else { return }
        guard let data = store.metadataData(for: id), let project = store.decodeProject(data) else { return }
        let needed = project.syncedAudioNames
        var state = disk.ledger.projects[id] ?? ProjectSyncState()
        let files = store.syncableFiles(in: id)
        var changed = false

        // Audio another device removed from iCloud, though this version still
        // uses it: uploaded again under a new ID.
        if let gone = disk.gone?.removeValue(forKey: id) {
            state.files = state.files.filter { !gone.contains($0.value.remoteID) }
        }
        // Uploads overtaken by newer edits (or a deleted file) are dropped.
        for (name, out) in disk.ledger.outgoing where out.projectID == id {
            let isLast = files[out.fileName] == nil && needed.contains(out.fileName) && out.staged && stagedURL(name) != nil
            guard !isLast, files[out.fileName] != out.fingerprint || state.files[out.fileName]?.fingerprint == out.fingerprint else { continue }
            dropUpload(name)
            changed = true
        }
        let uploading = Dictionary(disk.ledger.outgoing.values.filter { $0.projectID == id }.map { ($0.fileName, $0.fingerprint) }, uniquingKeysWith: { a, _ in a })
        let plan = SyncPlanner.outgoing(local: files, synced: state.files, uploading: uploading, needed: needed)
        if plan.lost.isEmpty { lostAudioIn.remove(id) } else { lostAudioIn.insert(id) }
        for name in plan.uploads {
            guard let fingerprint = files[name] else { continue }
            let out = OutgoingFile(projectID: id, fileName: name, fingerprint: fingerprint, remoteID: UUID().uuidString.lowercased())
            disk.ledger.outgoing[out.recordName] = out
            changed = true
        }
        if !plan.retired.isEmpty {
            // The old audio stays in iCloud until the project record that no
            // longer uses it has been saved (see `sent`), so another device
            // never finds a project pointing at audio that's gone.
            retire(plan.retired, in: id)
            state.files = state.files.filter { !plan.retired.contains($0.value.remoteID) }
            changed = true
        }
        disk.ledger.projects[id] = state

        // Every upload staged (compressed) and queued.
        let pendingSaves = Set(engine.state.pendingRecordZoneChanges.compactMap { change -> String? in
            if case .saveRecord(let rid) = change { return rid.recordName }
            return nil
        })
        for (name, out) in disk.ledger.outgoing where out.projectID == id {
            if out.staged, stagedURL(name) != nil {
                if !pendingSaves.contains(name) { engine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID(name))]) }
            } else {
                stage(out)
            }
        }
        if changed || SyncPlanner.hash(data) != state.metadataHash { queueProject(id) }
    }

    /// Removed and added again, so the engine schedules a send even if the
    /// record was already waiting.
    private func queueProject(_ id: UUID) {
        let change = CKSyncEngine.PendingRecordZoneChange.saveRecord(recordID(SyncNames.projectRecordName(id)))
        engine?.state.remove(pendingRecordZoneChanges: [change])
        engine?.state.add(pendingRecordZoneChanges: [change])
    }

    /// Remote IDs this project no longer uses.
    private func retire(_ remoteIDs: [String], in id: UUID) {
        guard !remoteIDs.isEmpty else { return }
        var retired = disk.retired ?? [:]
        for remoteID in remoteIDs where retired[id]?.contains(remoteID) != true { retired[id, default: []].append(remoteID) }
        disk.retired = retired
    }

    private func dropUpload(_ recordName: String) {
        disk.ledger.outgoing[recordName] = nil
        stagingFailures.remove(recordName)
        engine?.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID(recordName))])
        removeStaged(recordName)
    }

    /// Nothing of this project is sent any more.
    private func dropUploads(of id: UUID) {
        for name in disk.ledger.outgoing.filter({ $0.value.projectID == id }).keys { dropUpload(name) }
        engine?.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID(SyncNames.projectRecordName(id)))])
    }

    private func deletions(of remoteIDs: some Sequence<String>, in id: UUID) -> [CKSyncEngine.PendingRecordZoneChange] {
        remoteIDs.map { .deleteRecord(recordID(SyncNames.audioRecordName(project: id, remoteID: $0))) }
    }

    /// Queues the delete of a project the person deleted here, with every
    /// audio record it's known to have had. It's only sent right after a look
    /// at what's in iCloud (see `nextBatch`).
    private func deleteRemote(_ id: UUID) {
        guard let engine else { return }
        let record = CKSyncEngine.PendingRecordZoneChange.deleteRecord(recordID(SyncNames.projectRecordName(id)))
        retire((disk.ledger.projects[id]?.files.values.map(\.remoteID) ?? [])
            + disk.ledger.outgoing.values.filter { $0.projectID == id && $0.staged }.map(\.remoteID)
            + Array((disk.incoming[id]?.manifest ?? [:]).values), in: id)
        dropUploads(of: id)
        dropIncoming(id)
        // Kept until iCloud confirms, so a delete that fails is tried again.
        if disk.ledger.projects[id] == nil { disk.ledger.projects[id] = ProjectSyncState() }
        let queued = Set(engine.state.pendingRecordZoneChanges)
        engine.state.add(pendingRecordZoneChanges: ([record] + deletions(of: disk.retired?[id] ?? [], in: id)).filter { !queued.contains($0) })
    }

    /// The project was edited on another device after it was deleted here.
    private func cancelDeletion(_ id: UUID, manifest: [String: String]) {
        Self.deletedHere[id] = nil
        engine?.state.remove(pendingRecordZoneChanges: [.deleteRecord(recordID(SyncNames.projectRecordName(id)))] + deletions(of: manifest.values, in: id))
        forget(id)
    }

    private func forget(_ id: UUID) {
        dropUploads(of: id)
        disk.ledger.forget(id)
        disk.retired?[id] = nil
        disk.gone?[id] = nil
    }

    /// Every audio record this device knows the project to have.
    private func audioInCloud(of id: UUID) -> [String] {
        (disk.ledger.projects[id]?.files.values.map(\.remoteID) ?? []) + (disk.retired?[id] ?? [])
    }

    /// The project was deleted in iCloud, but this device has edits that never
    /// got there. It's uploaded again as a new copy, all of its audio included.
    private func startOver(_ id: UUID) {
        let old = audioInCloud(of: id)
        forget(id)
        dropIncoming(id)
        engine?.state.add(pendingRecordZoneChanges: deletions(of: old, in: id))
        scanProject(id)
    }

    /// Compresses a file for upload off the main thread, then queues it.
    private func stage(_ out: OutgoingFile) {
        let name = out.recordName
        guard let store, !staging.contains(name) else { return }
        staging.insert(name)
        let source = store.fileURL(out.fileName, in: out.projectID)
        let base = Self.outgoingFolder.appendingPathComponent(name)
        Task {
            let ok = await offMain(qos: .utility) { () -> Bool in
                (try? SyncAudio.stage(source, as: base)) != nil
            }
            staging.remove(name)
            guard var current = disk.ledger.outgoing[name], current.fingerprint == out.fingerprint else {
                removeStaged(name)
                return
            }
            if ok {
                current.staged = true
                disk.ledger.outgoing[name] = current
                stagingFailures.remove(name)
                engine?.state.add(pendingRecordZoneChanges: [.saveRecord(recordID(name))])
            } else {
                // Stays on the list, so the project isn't sent without this
                // take. The next scan tries again, or drops it if the file
                // changed or vanished meanwhile.
                stagingFailures.insert(name)
            }
            saveDisk()
            updateStatus()
        }
    }

    private func stagedURL(_ recordName: String) -> URL? {
        for ext in ["m4a", "caf"] {
            let url = Self.outgoingFolder.appendingPathComponent(recordName).appendingPathExtension(ext)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    private func removeStaged(_ recordName: String) {
        for ext in ["m4a", "caf", "json"] {
            try? FileManager.default.removeItem(at: Self.outgoingFolder.appendingPathComponent(recordName).appendingPathExtension(ext))
        }
    }

    /// Builds the record for a pending save, or nil if it can't be sent now.
    private func record(for id: CKRecord.ID) -> CKRecord? {
        guard let store else { return nil }
        let name = id.recordName
        let record = existingRecord(name) ?? CKRecord(recordType: UUID(uuidString: name) != nil ? SyncNames.projectType : SyncNames.audioType, recordID: id)
        if let projectID = UUID(uuidString: name) {
            // Not over another device's version that's waiting or unreadable.
            guard !awaitingFirstFetch, disk.incoming[projectID] == nil, disk.unread?[projectID] == nil else { return nil }
            guard let data = store.metadataData(for: projectID), let project = store.decodeProject(data) else { return nil }
            // A take saved since the last scan isn't on the file list yet.
            let plan = SyncPlanner.outgoing(local: store.syncableFiles(in: projectID), synced: disk.ledger.projects[projectID]?.files ?? [:], uploading: [:], needed: project.syncedAudioNames)
            if !plan.isEmpty { scanProject(projectID) }
            // Wait until every take it lists is in iCloud, so no device ever
            // receives a project pointing at audio that isn't there yet.
            guard !disk.ledger.outgoing.values.contains(where: { $0.projectID == projectID }) else { return nil }
            let json = Self.outgoingFolder.appendingPathComponent(name).appendingPathExtension("json")
            guard (try? data.write(to: json, options: .atomic)) != nil else { return nil }
            record["json"] = CKAsset(fileURL: json)
            let manifest = disk.ledger.manifest(for: projectID)
            record["files"] = SyncNames.encodeManifest(manifest) as CKRecordValue
            record["updatedAt"] = project.updatedAt as CKRecordValue
            let hash = SyncPlanner.hash(data)
            if openProject == projectID { ownEdits.insert(project.updatedAt) }
            sentProjects[name] = SentProject(hash: hash, remoteIDs: Set(manifest.values), tried: (sentProjects[name]?.tried ?? []).union([hash]))
        } else {
            guard let out = disk.ledger.outgoing[name], let url = stagedURL(name) else { return nil }
            record["audio"] = CKAsset(fileURL: url)
            record["codec"] = (url.pathExtension == "m4a" ? "alac" : "caf") as CKRecordValue
            record["project"] = out.projectID.uuidString as CKRecordValue
        }
        return record
    }

    // MARK: iCloud → this device

    private func received(_ record: CKRecord) async {
        if record.recordType == SyncNames.audioType {
            remember(record)
            await receivedAudio(record)
        } else if record.recordType == SyncNames.projectType {
            receivedProject(record)
        }
    }

    private func receivedAudio(_ record: CKRecord) async {
        let name = record.recordID.recordName
        guard let store, let projectID = SyncNames.project(ofAudioRecord: name), let remoteID = SyncNames.remoteID(ofAudioRecord: name),
              let asset = record["audio"] as? CKAsset, let url = asset.fileURL else { return }
        // Our own upload coming back.
        if disk.ledger.outgoing[name] != nil { return }
        if IncomingUpdate.isHere(remoteID, in: projectID, store: store, synced: disk.ledger.projects[projectID], missing: missingAudio(projectID)) { return }
        let ext = (record["codec"] as? String) == "caf" ? "caf" : "m4a"
        let copy = Self.incomingFolder.appendingPathComponent(name + ".download").appendingPathExtension(ext)
        let target = arrivedURL(remoteID, in: projectID)
        try? FileManager.default.removeItem(at: copy)
        // The asset file only lives for this callback: copy it now, convert after.
        guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { return }
        let ok = await offMain(qos: .utility) { () -> Bool in
            defer { try? FileManager.default.removeItem(at: copy) }
            return (try? SyncAudio.restore(copy, to: target)) != nil
        }
        guard ok else {
            failedUpdates.insert(projectID)
            updateStatus()
            return
        }
        settleIncoming(projectID)
        putBackLostAudio(projectID)
    }

    /// iCloud's current version of a project. Its change tag is only noted
    /// once the version has been read: with it, this device's next save
    /// replaces that version.
    private func receivedProject(_ record: CKRecord) {
        guard let store, let id = UUID(uuidString: record.recordID.recordName) else { return }
        guard let asset = record["json"] as? CKAsset, let url = asset.fileURL, let data = try? Data(contentsOf: url) else {
            // Came without its file: fetched again directly.
            disk.unread = (disk.unread ?? [:]).merging([id: false]) { old, _ in old }
            return
        }
        guard let remote = store.decodeProject(data), remote.id == id else {
            // Saved by a newer version of the app. This device stops sending
            // the project until it can read it.
            disk.unread = (disk.unread ?? [:]).merging([id: true]) { _, new in new }
            return
        }
        disk.unread?[id] = nil
        let manifest = SyncNames.decodeManifest(record["files"] as? [String] ?? [])
        let hash = SyncPlanner.hash(data)
        if let deletedAt = Self.deletedHere[id], !isHere(id) {
            guard remote.updatedAt > deletedAt else {
                retire(Array(manifest.values), in: id)
                deleteRemote(id)
                return
            }
            cancelDeletion(id, manifest: manifest)
        }
        remember(record)
        let state = disk.ledger.projects[id]
        let since = disk.incoming[id].flatMap { $0.manifest == manifest ? $0.waitingSince : nil }
        // Chosen over this device's version, it stays chosen when the other
        // device edits it again, until something is changed here.
        let chosenOver = disk.incoming[id].flatMap { old in
            localProject(id).map(old.isChosen(over:)) == true ? old.chosenOver : nil
        }
        var isSameEdit: Bool?

        if let local = localProject(id) {
            if local.isSameVersion(as: remote) {
                if !SyncPlanner.hasOtherAudio(remote: manifest, synced: state?.files ?? [:], local: store.syncableFiles(in: id), retired: Set(disk.retired?[id] ?? [])) {
                    dropIncoming(id)
                    sameVersion(id, manifest: manifest, hash: hash)
                    return
                }
                isSameEdit = true
            } else if remote.updatedAt <= local.updatedAt {
                let isOurs = state?.metadataHash == hash || sentProjects[record.recordID.recordName]?.tried.contains(hash) == true
                // The project on screen was already out of date when it was
                // opened, and has been edited since: the person chooses.
                // Not when they already did ("Keep This One"), or when it's an
                // edit made here.
                let isAnswered = disk.incoming[id] == nil && toldAbout == remote.updatedAt
                let isUnseen = openProject == id && openScreen != nil && !isOurs && !isAnswered && !ownEdits.contains(remote.updatedAt)
                    && openedVersion.map { remote.updatedAt > $0 } ?? false
                let isChosen = disk.incoming[id]?.isChosen(over: local) == true
                // Otherwise a project on this device is only replaced by a
                // strictly newer edit from another device. Anything else
                // leaves this device's version alone, and it gets sent.
                guard isUnseen || isChosen else {
                    dropIncoming(id)
                    replaceRemote(id, manifest: manifest, isOlder: remote.updatedAt < local.updatedAt && !isOurs)
                    return
                }
            }
        }
        // An update that was waiting has been overtaken by this one.
        if let old = disk.incoming[id] {
            let used = Set(manifest.values)
            removeArrived(id, old.manifest.values.filter { !used.contains($0) })
        }
        disk.incoming[id] = IncomingProject(json: data, manifest: manifest, updatedAt: remote.updatedAt, waitingSince: since, isSameEdit: isSameEdit, chosenOver: chosenOver)
        saveDisk()
        settleIncoming(id)
    }

    /// iCloud has the version this device has: our own save coming back, or
    /// another device's with the same edits.
    private func sameVersion(_ id: UUID, manifest: [String: String], hash: UInt64) {
        guard let store, let project = localProject(id) else { return }
        didNotFit.remove(SyncNames.projectRecordName(id))
        var state = disk.ledger.projects[id] ?? ProjectSyncState()
        if state.metadataHash == hash, manifest == disk.ledger.manifest(for: id) { return }
        let isSending = engine?.state.pendingRecordZoneChanges.contains(.saveRecord(recordID(SyncNames.projectRecordName(id)))) == true
        let match = SyncPlanner.sameVersion(
            remote: manifest, synced: state.files, local: store.syncableFiles(in: id),
            needed: project.syncedAudioNames, retired: Set(disk.retired?[id] ?? []), sending: isSending
        )
        state.files = match.files
        state.metadataHash = hash
        disk.ledger.projects[id] = state
        retire(match.unused, in: id)
        removeArrived(id, manifest.values.filter { remoteID in !match.files.values.contains { $0.remoteID == remoteID && $0.fingerprint == .absent } })
        putBackLostAudio(id)
        scanProject(id)
    }

    /// This device's version stays, and replaces iCloud's.
    private func replaceRemote(_ id: UUID, manifest: [String: String], isOlder: Bool) {
        let ours = Set(disk.ledger.manifest(for: id).values)
        let theirs = manifest.values.filter { !ours.contains($0) }
        retire(theirs, in: id)
        removeArrived(id, theirs)
        scanProject(id)
        if isOlder { queueProject(id) }
    }

    /// Forgets a waiting update, and its audio that has already arrived.
    private func dropIncoming(_ id: UUID) {
        guard let incoming = disk.incoming.removeValue(forKey: id) else { return }
        removeArrived(id, incoming.manifest.values)
    }

    private func removeArrived(_ id: UUID, _ remoteIDs: some Sequence<String>) {
        for remoteID in remoteIDs { try? FileManager.default.removeItem(at: arrivedURL(remoteID, in: id)) }
    }

    /// Applies a waiting update if it can be applied now, or drops it if this
    /// device's version is newer.
    private func settleIncoming(_ id: UUID) {
        guard let incoming = disk.incoming[id] else { return }
        let isOpen = openProject == id
        // Its screen has closed, but a take is still being saved: the project
        // is looked at once that's done (see `projectClosed`).
        if !isOpen, ProjectViewModel.isSavingInBackground(id) { return }
        if incoming.deleted {
            if !isOpen { applyDeletion(id) }
            return
        }
        if let deletedAt = Self.deletedHere[id], !isHere(id), incoming.updatedAt <= deletedAt {
            deleteRemote(id)
            return
        }
        let local = localProject(id)
        // Here, but not readable by this version of the app: it would be
        // replaced as if it didn't exist. The update waits instead.
        if local == nil, isHere(id) { return }
        let screen = isOpen ? IncomingUpdate.OpenScreen(canAccept: openScreen?.canAcceptRemoteUpdate ?? false, hasEdits: local?.updatedAt != openedVersion) : nil
        switch IncomingUpdate.decide(incoming, local: local, open: screen) {
        case .apply:
            applyIncoming(id)
        case .keepOurs:
            if var kept = local, kept.updatedAt < incoming.updatedAt {
                // Kept although the other device's clock is ahead: dated after
                // that version, so this one wins there too.
                kept.markEdited(now: incoming.updatedAt.addingTimeInterval(0.001))
                try? store?.save(kept)
                NotificationCenter.default.post(name: Self.projectsChanged, object: nil)
            }
            dropIncoming(id)
            if let remote = store?.decodeProject(incoming.json), local?.isSameVersion(as: remote) == true {
                // The app was closed just after applying it, say.
                sameVersion(id, manifest: incoming.manifest, hash: SyncPlanner.hash(incoming.json))
            } else {
                replaceRemote(id, manifest: incoming.manifest, isOlder: true)
            }
            saveDisk()
        case .ask:
            // Once per update, and only when it's ready to be used.
            guard let openScreen, toldAbout != incoming.updatedAt, missingAudio(id).isEmpty else { return }
            toldAbout = incoming.updatedAt
            openScreen.remoteUpdateWaiting()
        case .wait:
            if isOpen { settleSoon(id) }
        }
    }

    /// An update that has just arrived, or (nil) another look at the one that's
    /// waiting. For the in-app tests only.
    func receiveForTesting(_ incoming: IncomingProject?, for id: UUID) {
        if let incoming { disk.incoming[id] = incoming }
        settleIncoming(id)
    }

    /// The project is open with nothing edited, but it's playing (or busy some
    /// other way): the update goes in once that's over.
    private func settleSoon(_ id: UUID) {
        guard openScreen != nil, settleTask == nil else { return }
        settleTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            settleTask = nil
            guard !Task.isCancelled, engine != nil, openProject == id else { return }
            settleIncoming(id)
        }
    }

    private func missingAudio(_ id: UUID) -> [String: String] {
        guard let store, let incoming = disk.incoming[id], !incoming.deleted else { return [:] }
        return IncomingUpdate.missingAudio(for: incoming, project: id, store: store, synced: disk.ledger.projects[id], arrived: Self.incomingFolder)
    }

    /// Applies a waiting update once all its audio has arrived (`partly`: with
    /// what there is, for a project that isn't on this device yet).
    @discardableResult
    private func applyIncoming(_ id: UUID, partly: Bool = false) -> Bool {
        guard let store, let incoming = disk.incoming[id], partly || missingAudio(id).isEmpty else { return false }
        let before = disk.ledger.projects[id]
        do {
            disk.ledger.projects[id] = try IncomingUpdate.apply(incoming, to: id, store: store, synced: before, arrived: Self.incomingFolder)
        } catch {
            // Nothing has been lost: the update waits, and is tried again when
            // the app is next opened.
            failedUpdates.insert(id)
            updateStatus()
            return false
        }
        failedUpdates.remove(id)
        // The update's audio is in use again, whatever this device had planned.
        // Its own that the update doesn't use goes from iCloud later.
        let used = Set(incoming.manifest.values)
        disk.retired?[id]?.removeAll(where: used.contains)
        retire((before?.files.values.map(\.remoteID) ?? []).filter { !used.contains($0) }, in: id)
        disk.gone?[id]?.formIntersection(used)
        dropIncoming(id)
        if Self.deletedHere[id] != nil { Self.deletedHere[id] = nil }
        lastApplied = (id, Date())
        // The version that didn't fit isn't sent any more.
        didNotFit.remove(SyncNames.projectRecordName(id))
        scanProject(id)
        saveDisk()
        NotificationCenter.default.post(name: Self.projectsChanged, object: nil)
        if openProject == id {
            openedVersion = incoming.updatedAt
            openScreen?.remoteUpdateApplied()
        }
        // Nothing may be sent or fetched after this for a while.
        updateStatus()
        return true
    }

    private func applyDeletion(_ id: UUID) {
        guard let store else { return }
        let state = disk.ledger.projects[id]
        do {
            if try IncomingUpdate.applyDeletion(of: id, store: store, synced: state) {
                dropIncoming(id)
                // The other device only deleted the audio it knew about.
                let old = audioInCloud(of: id)
                forget(id)
                engine?.state.add(pendingRecordZoneChanges: deletions(of: old, in: id))
                NotificationCenter.default.post(name: Self.projectsChanged, object: nil)
            } else if state?.metadataHash != nil {
                startOver(id)
            } else {
                // Already on its way to iCloud as a new copy.
                dropIncoming(id)
                scanProject(id)
            }
            failedUpdates.remove(id)
        } catch {
            // It waits, and is tried again when the app is next opened.
            failedUpdates.insert(id)
        }
        saveDisk()
        updateStatus()
    }

    /// Audio this device lost, once it's back from iCloud (and the project
    /// isn't on screen, or still saving a take).
    private func putBackLostAudio(_ id: UUID) {
        guard let store, openProject != id, !ProjectViewModel.isSavingInBackground(id), disk.incoming[id] == nil, let state = disk.ledger.projects[id],
              let restored = IncomingUpdate.putBackLostAudio(in: id, store: store, synced: state, arrived: Self.incomingFolder) else { return }
        disk.ledger.projects[id] = restored
        saveDisk()
        NotificationCenter.default.post(name: Self.projectsChanged, object: nil)
    }

    @ObservationIgnored private var fetchingMissing = false

    /// Audio a waiting update needs, or this device lost, that hasn't come
    /// through the change feed: fetched directly.
    private func fetchMissingAudio() {
        guard engine != nil, let store, !fetchingMissing else { return }
        var wanted: [CKRecord.ID] = []
        for id in disk.incoming.keys {
            wanted += missingAudio(id).values.map { recordID(SyncNames.audioRecordName(project: id, remoteID: $0)) }
        }
        for id in lostAudioIn where disk.incoming[id] == nil {
            guard let state = disk.ledger.projects[id] else { continue }
            for remoteID in IncomingUpdate.lostAudio(in: id, store: store, synced: state).values
            where !FileManager.default.fileExists(atPath: arrivedURL(remoteID, in: id).path) {
                wanted.append(recordID(SyncNames.audioRecordName(project: id, remoteID: remoteID)))
            }
        }
        guard !wanted.isEmpty else { return }
        fetchingMissing = true
        Task {
            defer { fetchingMissing = false }
            // A few at a time: CloudKit refuses very long lists.
            for start in stride(from: 0, to: wanted.count, by: 50) {
                let some = Array(wanted[start..<min(start + 50, wanted.count)])
                guard let results = try? await CKContainer.default().privateCloudDatabase.records(for: some), engine != nil else { return }
                for (id, result) in results {
                    switch result {
                    case .success(let record):
                        await received(record)
                    case .failure(let error):
                        if (error as? CKError)?.code == .unknownItem { audioIsMissing(id.recordName) }
                    }
                }
                saveDisk()
                updateStatus()
            }
        }
    }

    /// Audio that's listed but isn't in iCloud. An update that needs it keeps
    /// waiting: nothing on this device is removed or replaced because of audio
    /// that's missing. It can't wait forever, though. After a day, an update
    /// for a project that already exists here is dropped and this device keeps
    /// its own version. A project that isn't here yet is made after ten
    /// minutes with the takes there are; one that still has the missing take
    /// uploads it again.
    private func audioIsMissing(_ recordName: String) {
        guard let projectID = SyncNames.project(ofAudioRecord: recordName), let remoteID = SyncNames.remoteID(ofAudioRecord: recordName) else { return }
        guard var incoming = disk.incoming[projectID] else {
            // Lost here and gone there: the file list shouldn't promise it.
            guard let state = disk.ledger.projects[projectID] else { return }
            disk.ledger.projects[projectID]?.files = state.files.filter { $0.value.remoteID != remoteID }
            disk.incomplete = (disk.incomplete ?? []).union([projectID])
            scanProject(projectID)
            queueProject(projectID)
            return
        }
        let since = incoming.waitingSince ?? Date()
        incoming.waitingSince = since
        disk.incoming[projectID] = incoming
        let waited = Date().timeIntervalSince(since)
        if isHere(projectID) {
            if waited > 86_400 { dropIncoming(projectID) }
        } else if waited > 600, applyIncoming(projectID, partly: true) {
            disk.incomplete = (disk.incomplete ?? []).union([projectID])
            queueProject(projectID)
        }
    }

    /// The name of a project on this device with a take that's neither here
    /// nor in iCloud. It's only on the device that recorded it, if anywhere.
    private func incompleteProject() -> String? {
        for id in disk.incomplete ?? [] {
            guard let store, let project = localProject(id), project.deletedAt == nil else { continue }
            let here = store.syncableFiles(in: id)
            if project.tracks.contains(where: { $0.audioFileName.map { here[$0] == nil } ?? false }) { return project.name }
            disk.incomplete?.remove(id)
        }
        return nil
    }

    /// Project records that came without their file, or that this version of
    /// the app couldn't read when it last tried.
    private func fetchUnread() {
        let wanted = (disk.unread ?? [:]).filter { !$0.value }.map { recordID(SyncNames.projectRecordName($0.key)) }
        guard engine != nil, !wanted.isEmpty, !fetchingUnread else { return }
        fetchingUnread = true
        Task {
            defer { fetchingUnread = false }
            guard let results = try? await CKContainer.default().privateCloudDatabase.records(for: wanted), engine != nil else { return }
            for (id, result) in results {
                guard let projectID = UUID(uuidString: id.recordName) else { continue }
                switch result {
                case .success(let record): receivedProject(record)
                case .failure(let error):
                    guard (error as? CKError)?.code == .unknownItem else { continue }
                    disk.unread?[projectID] = nil
                }
                scanProject(projectID)
            }
            saveDisk()
            updateStatus()
            fetchMissingAudio()
        }
    }

    @ObservationIgnored private var fetchingUnread = false

    private func arrivedURL(_ remoteID: String, in id: UUID) -> URL {
        IncomingUpdate.arrivedURL(remoteID, project: id, in: Self.incomingFolder)
    }

    /// Downloads nothing is waiting for any more. Recent ones may belong to a
    /// project that's still on its way.
    private func purgeArrivedAudio() {
        let fm = FileManager.default
        var wanted: Set<String> = []
        for (id, incoming) in disk.incoming { wanted.formUnion(incoming.manifest.values.map { arrivedURL($0, in: id).lastPathComponent }) }
        for (id, state) in disk.ledger.projects { wanted.formUnion(state.files.values.map { arrivedURL($0.remoteID, in: id).lastPathComponent }) }
        for name in (try? fm.contentsOfDirectory(atPath: Self.incomingFolder.path)) ?? [] where !wanted.contains(name) {
            let url = Self.incomingFolder.appendingPathComponent(name)
            let modified = (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date ?? .distantPast
            if Date().timeIntervalSince(modified) > 86_400 { try? fm.removeItem(at: url) }
        }
    }

    private func receivedDeletion(_ id: CKRecord.ID, type: CKRecord.RecordType) {
        let name = id.recordName
        disk.ledger.systemFields[name] = nil
        if type == SyncNames.audioType {
            guard let projectID = SyncNames.project(ofAudioRecord: name), let remoteID = SyncNames.remoteID(ofAudioRecord: name) else { return }
            removeArrived(projectID, [remoteID])
            // Still on this device's list: looked at once all changes are in,
            // as the project's new version may be right behind.
            if disk.ledger.projects[projectID]?.files.values.contains(where: { $0.remoteID == remoteID }) == true {
                disk.gone = (disk.gone ?? [:]).merging([projectID: [remoteID]]) { $0.union($1) }
            }
            return
        }
        guard type == SyncNames.projectType, let projectID = UUID(uuidString: name) else { return }
        disk.unread?[projectID] = nil
        dropIncoming(projectID)
        disk.incoming[projectID] = IncomingProject(json: Data(), manifest: [:], updatedAt: .distantFuture, deleted: true)
        saveDisk()
        settleIncoming(projectID)
    }

    // MARK: Records' system fields (change tags)

    private func recordID(_ name: String) -> CKRecord.ID { CKRecord.ID(recordName: name, zoneID: zoneID) }

    private func remember(_ record: CKRecord) {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        disk.ledger.systemFields[record.recordID.recordName] = archiver.encodedData
    }

    private func existingRecord(_ name: String) -> CKRecord? {
        guard let data = disk.ledger.systemFields[name],
              let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        unarchiver.requiresSecureCoding = true
        defer { unarchiver.finishDecoding() }
        return CKRecord(coder: unarchiver)
    }

    // MARK: Events

    fileprivate func handle(_ event: CKSyncEngine.Event, engine: CKSyncEngine) async {
        guard engine === self.engine else { return }
        switch event {
        case .stateUpdate(let update):
            saveDisk()
            // Not ahead of the notes: what couldn't be written down is fetched
            // again at the next launch.
            if disk == savedDisk { Self.saveEngineState(update.stateSerialization) }

        case .accountChange(let change):
            switch change.changeType {
            case .signIn:
                await scanAll()
            case .switchAccounts:
                accountSwitched()
            case .signOut:
                // Start over next time, keeping everything on this device.
                stop()
                resetSyncState()
                status = .noAccount
            @unknown default:
                break
            }

        case .fetchedDatabaseChanges(let changes):
            if changes.deletions.contains(where: { $0.zoneID == zoneID }) { iCloudDataDeleted() }

        case .fetchedRecordZoneChanges(let changes):
            for modification in changes.modifications {
                await received(modification.record)
                // Switched off, or signed out, meanwhile.
                guard engine === self.engine else { return }
            }
            for deletion in changes.deletions {
                receivedDeletion(deletion.recordID, type: deletion.recordType)
            }
            saveDisk()

        case .sentDatabaseChanges(let changes):
            if changes.savedZones.contains(where: { $0.zoneID == zoneID }) {
                disk.zoneCreated = true
                saveDisk()
            }

        case .sentRecordZoneChanges(let changes):
            sent(changes, engine: engine)

        case .didFetchChanges:
            for id in (disk.gone ?? [:]).keys { scanProject(id) }
            fetchMissingAudio()
            fetchUnread()
            saveDisk()
            updateStatus()

        case .didSendChanges:
            updateStatus()

        case .willFetchChanges, .willSendChanges:
            if status == .upToDate { status = .syncing }

        default:
            break
        }
    }

    private func sent(_ changes: CKSyncEngine.Event.SentRecordZoneChanges, engine: CKSyncEngine) {
        let failures = changes.failedRecordSaves
        if failures.contains(where: { $0.error.code == .userDeletedZone }) {
            iCloudDataDeleted()
            return
        }
        for record in changes.savedRecords {
            let name = record.recordID.recordName
            if let id = UUID(uuidString: name) {
                removeStaged(name)
                let saved = sentProjects.removeValue(forKey: name)
                // Deleted here while it was being sent: the delete follows.
                if Self.deletedHere[id] != nil, !isHere(id) { continue }
                remember(record)
                projectSaved(id, as: saved)
            } else {
                remember(record)
                audioConfirmed(name)
            }
        }
        if !changes.savedRecords.isEmpty { lastSendError = nil }
        didNotFit.subtract(changes.savedRecords.map(\.recordID.recordName))
        didNotFit.formUnion(failures.filter { $0.error.code == .quotaExceeded }.map(\.record.recordID.recordName))
        // A delete of something that's already gone is done too.
        let alreadyGone = changes.failedRecordDeletes.filter { $0.value.code == .unknownItem }.map(\.key)
        for deleted in changes.deletedRecordIDs + alreadyGone {
            disk.ledger.systemFields[deleted.recordName] = nil
            guard let id = UUID(uuidString: deleted.recordName), Self.deletedHere[id] != nil, !isHere(id) else { continue }
            Self.deletedHere[id] = nil
            forget(id)
        }
        if failures.contains(where: { $0.error.code == .zoneNotFound }) {
            uploadEverythingAgain()
            return
        }
        for failure in failures { sendFailed(failure.record.recordID, failure.error, engine: engine) }
        saveDisk()
        updateStatus()
    }

    private func sendFailed(_ id: CKRecord.ID, _ error: CKError, engine: CKSyncEngine) {
        let projectID = UUID(uuidString: id.recordName)
        switch error.code {
        case .serverRecordChanged:
            guard let projectID else {
                // Audio records are immutable; the server copy is the same content.
                if let server = error.serverRecord { remember(server) }
                audioConfirmed(id.recordName)
                return
            }
            // Edited on two devices: the newer one wins.
            if let server = error.serverRecord {
                receivedProject(server)
            } else {
                disk.unread = (disk.unread ?? [:]).merging([projectID: false]) { old, _ in old }
            }
            fetchUnread()
            fetchMissingAudio()
            if disk.incoming[projectID] == nil, isHere(projectID) { queueProject(projectID) }
        case .unknownItem:
            if let projectID {
                // Deleted on another device, but edited here since.
                startOver(projectID)
            } else {
                disk.ledger.systemFields[id.recordName] = nil
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            }
        case .quotaExceeded:
            break
        default:
            // Shown in Settings instead of "Syncing…" forever.
            lastSendError = "Four-Track keeps trying. Check that this iPhone is online. (iCloud error \(error.code.rawValue))"
        }
    }

    /// iCloud has this version of the project now.
    private func projectSaved(_ id: UUID, as sent: SentProject?) {
        var state = disk.ledger.projects[id] ?? ProjectSyncState()
        state.metadataHash = sent?.hash ?? state.metadataHash
        disk.ledger.projects[id] = state
        // Audio this project stopped using can go now. Not what the saved
        // version still lists (a newer take may have come in meanwhile), and
        // never anything that's on the list today.
        let current = Set(disk.ledger.manifest(for: id).values)
        let retired = (disk.retired?[id] ?? []).filter { !current.contains($0) }
        let stillListed = retired.filter { sent?.remoteIDs.contains($0) ?? true }
        disk.retired?[id] = stillListed.isEmpty ? nil : stillListed
        engine?.state.add(pendingRecordZoneChanges: deletions(of: retired.filter { !stillListed.contains($0) }, in: id))
        // Edited again while it was on its way.
        scanProject(id)
    }

    /// The zone is gone, but not because the person deleted this app's data:
    /// every project goes up again, with all of its audio.
    private func uploadEverythingAgain() {
        guard let engine else { return }
        for name in Array(disk.ledger.outgoing.keys) { removeStaged(name) }
        for id in Array(disk.incoming.keys) { dropIncoming(id) }
        disk = SyncDisk(fetchedOnce: true)
        engine.state.remove(pendingRecordZoneChanges: engine.state.pendingRecordZoneChanges)
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
        saveDisk()
        Task { await scanAll() }
    }

    /// An audio upload is in iCloud. Once a project has none left to send,
    /// its own record (held back until now) is queued.
    private func audioConfirmed(_ recordName: String) {
        guard let projectID = SyncNames.project(ofAudioRecord: recordName), let remoteID = SyncNames.remoteID(ofAudioRecord: recordName) else { return }
        removeStaged(recordName)
        guard let out = disk.ledger.outgoing[recordName] else {
            // Overtaken by a newer take (or the project was deleted) while it
            // was on its way: nothing will ever use it.
            if !disk.ledger.manifest(for: projectID).values.contains(remoteID) {
                engine?.state.add(pendingRecordZoneChanges: deletions(of: [remoteID], in: projectID))
            }
            return
        }
        if let old = disk.ledger.projects[projectID]?.files[out.fileName], old.remoteID != remoteID { retire([old.remoteID], in: projectID) }
        disk.ledger.confirmUpload(recordName: recordName)
        guard !disk.ledger.outgoing.values.contains(where: { $0.projectID == projectID }) else { return }
        queueProject(projectID)
    }

    private func updateStatus() {
        guard let engine else { return }
        let isBusy = awaitingFirstFetch || !engine.state.pendingRecordZoneChanges.isEmpty || !staging.isEmpty || !disk.incoming.isEmpty
        if let problem = currentProblem(isBusy: isBusy) {
            status = problem
        } else {
            status = isBusy ? .syncing : .upToDate
        }
    }

    /// The one thing worth telling, most pressing first.
    private func currentProblem(isBusy: Bool) -> Status? {
        if !failedUpdates.isDisjoint(with: disk.incoming.keys) {
            return .failed("A change from another device couldn't be saved. Free up some space on this iPhone, then open the app again.")
        }
        if let id = disk.unread?.first(where: \.value)?.key {
            let name = localProject(id)?.name
            return .failed("Update Four-Track to sync \(quoted(name, or: "all your projects")). A newer version of the app saved \(name == nil ? "one of them" : "it").")
        }
        if projectsAreMissing {
            return .failed("Some projects couldn't be read on this iPhone, so sync paused deletions to keep iCloud's copies safe.")
        }
        // Not for a project that has been deleted since, or a take that has
        // been replaced.
        if didNotFit.contains(where: { !isUnwanted($0) }) { return .storageFull }
        if let id = stagingFailures.lazy.compactMap({ self.disk.ledger.outgoing[$0]?.projectID }).first {
            return .failed("\(quoted(localProject(id)?.name, or: "A project")) couldn't be prepared for iCloud. Free up some space on this iPhone.")
        }
        if isBusy, let lastSendError {
            return .failed("Some changes couldn't be sent to iCloud yet. \(lastSendError)")
        }
        if let waiting = disk.incoming.values.first(where: { $0.waitingSince != nil }) {
            return .failed(Self.missingRecording(in: quoted(store?.decodeProject(waiting.json)?.name, or: "A project")))
        }
        if let name = incompleteProject() { return .failed(Self.missingRecording(in: quoted(name, or: "A project"))) }
        return nil
    }

    private static func missingRecording(in project: String) -> String {
        "\(project) has a recording that isn't in iCloud. Open Four-Track on the device that recorded it."
    }

    private func quoted(_ name: String?, or other: String) -> String { name.map { "\u{201C}\($0)\u{201D}" } ?? other }

    fileprivate func nextBatch(_ context: CKSyncEngine.SendChangesContext, engine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard engine === self.engine else { return nil }
        let pending = engine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        guard !pending.isEmpty else { return nil }
        var records: [CKRecord.ID: CKRecord] = [:]
        var unsendable: [CKSyncEngine.PendingRecordZoneChange] = []
        for change in pending {
            guard case .saveRecord(let id) = change else { continue }
            if let record = record(for: id) {
                records[id] = record
            } else if isUnwanted(id.recordName) {
                unsendable.append(change)
            }
        }
        engine.state.remove(pendingRecordZoneChanges: unsendable)
        // A delete made here carries no date, so iCloud can't tell that the
        // project was edited elsewhere since. Look first, then send it.
        let hasLooked = lastFetch.map { Date().timeIntervalSince($0) < 60 } ?? false
        let deleted = hasLooked ? [:] : Self.deletedHere
        var holdsDelete = false
        let sendable = pending.filter { change in
            if case .saveRecord(let id) = change { return records[id] != nil }
            if case .deleteRecord(let id) = change, let project = UUID(uuidString: id.recordName) ?? SyncNames.project(ofAudioRecord: id.recordName), deleted[project] != nil {
                holdsDelete = true
                return false
            }
            return true
        }
        saveDisk()
        if holdsDelete { sendDeletesAfterFetching() }
        guard !sendable.isEmpty else { return nil }
        let prepared = records
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: sendable) { prepared[$0] }
    }

    /// A save that will never be needed: an upload that was overtaken, or a
    /// project that's gone.
    private func isUnwanted(_ recordName: String) -> Bool {
        if let id = UUID(uuidString: recordName) { return !isHere(id) }
        return disk.ledger.outgoing[recordName] == nil
    }

    @ObservationIgnored private var isSendingDeletes = false

    private func sendDeletesAfterFetching() {
        guard !isSendingDeletes else { return }
        isSendingDeletes = true
        // Detached: the engine is waiting for the batch this was called from.
        Task.detached { @MainActor in
            if await self.refresh() { try? await self.engine?.sendChanges() }
            self.isSendingDeletes = false
        }
    }

    // MARK: Persistence

    private func resetSyncState() {
        disk = SyncDisk()
        savedDisk = nil
        toldAbout = nil
        awaitingFirstFetch = false
        try? FileManager.default.removeItem(at: Self.folder)
    }

    private func saveDisk() {
        guard disk != savedDisk, let data = try? JSONEncoder().encode(disk) else { return }
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        guard (try? data.write(to: Self.diskURL, options: .atomic)) != nil else { return }
        savedDisk = disk
    }

    /// nil when there are no notes, or they can't be read.
    private static func loadDisk() -> SyncDisk? {
        guard let data = try? Data(contentsOf: diskURL) else { return nil }
        return try? JSONDecoder().decode(SyncDisk.self, from: data)
    }

    private static func saveEngineState(_ state: CKSyncEngine.State.Serialization) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: engineStateURL, options: .atomic)
    }

    private static func loadEngineState() -> CKSyncEngine.State.Serialization? {
        guard let data = try? Data(contentsOf: engineStateURL) else { return nil }
        return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
    }
}

/// Sync's notes, kept in ledger.json.
struct SyncDisk: Codable, Equatable {
    var ledger = SyncLedger()
    var incoming: [UUID: IncomingProject] = [:]
    var zoneCreated = false
    /// Remote IDs of audio a project has stopped using, deleted from iCloud
    /// once the project record that no longer lists them is saved.
    var retired: [UUID: [String]]?
    /// Remote IDs another device deleted from iCloud that this device's
    /// version of a project still uses.
    var gone: [UUID: Set<String>]?
    /// Projects whose version in iCloud couldn't be read here, so this device
    /// doesn't send its own over it. True: it needs a newer version of the app.
    var unread: [UUID: Bool]?
    /// Everything in iCloud has been looked at once.
    var fetchedOnce: Bool?
    /// Projects made here without a take iCloud doesn't have.
    var incomplete: Set<UUID>?
}

extension CloudSync: CKSyncEngineDelegate {
    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        await handle(event, engine: syncEngine)
    }

    nonisolated func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        await nextBatch(context, engine: syncEngine)
    }
}
