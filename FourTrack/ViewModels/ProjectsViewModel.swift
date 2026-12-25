import Foundation
import Observation
import FourTrackCore

/// The Voice Memos-style list of projects.
@Observable
@MainActor
final class ProjectsViewModel {
    private(set) var projects: [Project] = []
    private(set) var binned: [Project] = []
    /// Projects this version of the app can't read. They're listed, so nobody
    /// thinks they're gone, but can't be opened or changed.
    private(set) var unreadable: [UnreadableProject] = []
    private(set) var unreadableInBin: [UnreadableProject] = []
    /// What iCloud sync replaced on this iPhone in the last 30 days.
    private(set) var safetyCopies: [SafetyCopy] = []
    var binCount: Int { binned.count + unreadableInBin.count + safetyCopies.count }
    var errorMessage: String?
    let store: ProjectStore

    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init(store: ProjectStore) {
        self.store = store
        reload()
        if isMissingFolder { errorMessage = Self.missingFolderMessage }
        let center = NotificationCenter.default
        // Projects added, changed or deleted on another device.
        observers.append(center.addObserver(forName: CloudSync.projectsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        })
        // A take that was still being saved when its screen closed is in now.
        observers.append(center.addObserver(forName: .projectSavedInBackground, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.removeEmptyRecordings()
                self?.reload()
            }
        })
    }

    static func makeStore() -> ProjectStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        if DemoContent.isEnabled, let demo = try? DemoContent.makeStore(root: support.appendingPathComponent("DemoProjects", isDirectory: true)) {
            return demo
        }
        return makeStore(
            root: support.appendingPathComponent("Projects", isDirectory: true),
            oldFallback: FileManager.default.temporaryDirectory.appendingPathComponent("Projects", isDirectory: true)
        )
    }

    /// When the projects folder can't be created (no free space), nothing is
    /// recorded anywhere else: making a project says why it failed, and tries
    /// the folder again each time. Earlier versions recorded into temporary
    /// storage, which iOS empties; projects still there are moved out.
    static func makeStore(root: URL, oldFallback: URL) -> ProjectStore {
        guard let store = try? ProjectStore(rootURL: root) else { return ProjectStore(creatingLater: root) }
        store.adoptProjects(from: oldFallback)
        return store
    }

    private var isMissingFolder: Bool { !FileManager.default.fileExists(atPath: store.rootURL.path) }
    private static let missingFolderMessage = "Four-Track can't make the folder it keeps projects in, so nothing can be recorded yet. Free up some space on your iPhone, then try again."

    /// The app's own errors say what's wrong. The system's don't say what to
    /// do, and by far the likeliest cause is a full iPhone.
    private static func advice(for error: Error) -> String {
        if error is AudioImporter.ImportError || error is SafetyCopies.RestoreError { return error.localizedDescription }
        return "Check that this iPhone has free storage, then try again."
    }

    func reload() {
        let library = store.loadLibrary()
        projects = library.projects
        binned = library.binned
        unreadable = library.unreadable.filter { !$0.isDeleted }
        unreadableInBin = library.unreadable.filter(\.isDeleted)
        safetyCopies = CloudSync.safetyCopies()
    }

    var nextDefaultName: String { store.nextDefaultName() }

    func createProject(named name: String? = nil, mode: ProjectMode = .simple) -> Project? {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let project = try store.create(name: (trimmed?.isEmpty ?? true) ? nil : trimmed, mode: mode)
            reload()
            return project
        } catch {
            errorMessage = isMissingFolder ? Self.missingFolderMessage : "Couldn't create a project. \(Self.advice(for: error))"
            return nil
        }
    }

    /// The big red button: a project that only stays if something is recorded.
    func createProjectForRecording() -> Project? {
        guard let project = createProject() else { return nil }
        madeByRecordButton[project.id] = project.name
        return project
    }

    // MARK: Open project screens

    /// How many screens each project has open, from appearing to closed.
    @ObservationIgnored private var openScreens: [UUID: Int] = [:]
    /// Projects the red button made since launch, and the name each was given.
    /// Also kept on disk, for `removeLeftoverRecordings`.
    @ObservationIgnored private var madeByRecordButton: [UUID: String] = [:] {
        didSet {
            let names = Dictionary(uniqueKeysWithValues: madeByRecordButton.map { ($0.key.uuidString, $0.value) })
            UserDefaults.standard.set(names, forKey: Self.madeByRecordButtonKey)
        }
    }
    private static let madeByRecordButtonKey = "madeByRecordButton"
    /// Projects whose screen has been open since launch.
    @ObservationIgnored private var hasBeenOpened: Set<UUID> = []

    /// The project as it is on disk, for its screen. Never the copy in
    /// `projects`: that can be older than a take that was still being saved,
    /// and the screen saving it again would lose the take. nil if it's gone.
    func projectToOpen(_ id: UUID) -> Project? { try? store.load(id: id) }

    func projectScreenOpened(_ id: UUID) {
        openScreens[id, default: 0] += 1
        hasBeenOpened.insert(id)
    }

    /// Call once the screen has closed its project, so what it saved last is
    /// what the list shows.
    func projectScreenClosed(_ id: UUID) {
        let left = (openScreens[id] ?? 1) - 1
        openScreens[id] = left > 0 ? left : nil
        removeEmptyRecordings()
        reload()
    }

    /// Backing out before anything was recorded (the microphone was refused,
    /// say) shouldn't leave an empty project behind. Only projects the red
    /// button made, with nothing recorded, renamed or set up in them. (One that
    /// was made a moment ago is still waiting for its screen.)
    private func removeEmptyRecordings() {
        for (id, name) in madeByRecordButton
        where hasBeenOpened.contains(id) && openScreens[id] == nil && !ProjectViewModel.isSavingInBackground(id) {
            madeByRecordButton[id] = nil
            Self.removeIfEmpty(id, name: name, in: store)
        }
    }

    private static func removeIfEmpty(_ id: UUID, name: String, in store: ProjectStore) {
        guard let project = try? store.load(id: id), project.deletedAt == nil,
              project.name == name, project.mode == .simple,
              project.tracks == Project(name: name).tracks, project.deletedTracks.isEmpty,
              !store.holdsAudio(project: id) else { return }
        CloudSync.willClearAway(project)
        try? store.delete(id: id)
    }

    /// Once, at launch: the same for a project that was still open when the app
    /// closed. iOS closes it when its microphone access is changed in Settings,
    /// which is just what someone does who refused it at first.
    static func removeLeftoverRecordings(in store: ProjectStore) {
        let left = UserDefaults.standard.dictionary(forKey: madeByRecordButtonKey) as? [String: String] ?? [:]
        UserDefaults.standard.removeObject(forKey: madeByRecordButtonKey)
        for (id, name) in left {
            if let id = UUID(uuidString: id) { removeIfEmpty(id, name: name, in: store) }
        }
    }

    // MARK: Importing audio

    /// A recording shared in (Voice Memos → Share → Four-Track) or picked with
    /// Import Audio, waiting for "New Project or which project?".
    var pendingImport: URL?
    private(set) var isImporting = false

    /// A song exported from this app and shared straight back into it (it's
    /// the first app the share sheet offers). The list says it's already here;
    /// importing it takes a second yes, for a mix that is to become one track.
    var alreadyHere: URL?

    /// Projects a recording can go into: any with a lane free.
    var projectsWithRoom: [Project] { projects.filter { $0.freeSlotForRecovery() != nil } }

    /// Voice Memos (or Files) → Share → Four-Track.
    func receiveShared(_ url: URL) {
        dropWaiting()
        if Exporter.isOwnExport(url) { alreadyHere = url } else { pendingImport = url }
    }

    /// Forgets a shared recording that's still waiting for an answer.
    func dropWaiting() {
        cancelImport()
        if let alreadyHere { dismissAlreadyHere(alreadyHere) }
    }

    /// The shared-in copy of a song that's already here isn't needed.
    func dismissAlreadyHere(_ url: URL) {
        alreadyHere = nil
        Self.discardInboxCopy(url)
    }

    /// Asks where a recording should go. It takes the place of one that was
    /// still waiting for an answer.
    func chooseDestination(for url: URL) {
        if pendingImport != url { cancelImport() }
        pendingImport = url
    }

    /// Converts the recording into a new track. With no project, it starts a
    /// new one named after the recording. Returns the project to open.
    ///
    /// The conversion can take a while, so it goes into a temporary file and
    /// touches no project. Only when it's done is the project read, given the
    /// new track and saved, all in one step.
    func importPending(into existing: Project?) async -> UUID? {
        guard !isImporting, let source = pendingImport else { return nil }
        pendingImport = nil
        isImporting = true
        try? FileManager.default.createDirectory(at: Self.importFolder, withIntermediateDirectories: true)
        let converted = Self.importFolder.appendingPathComponent("\(UUID().uuidString).caf")
        defer {
            isImporting = false
            try? FileManager.default.removeItem(at: converted)
            Self.discardInboxCopy(source)
        }
        let title = Self.title(for: source)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let outcome = await offMain(qos: .userInitiated) { () -> Result<[Float], Error> in
            do {
                try AudioImporter.importAudio(from: source, to: converted)
                return .success(try PeakGenerator.peaks(ofFileAt: converted))
            } catch {
                return .failure(error)
            }
        }
        switch outcome {
        case .success(let peaks):
            if let existing { await waitUntilClosed(existing.id) }
            return addTrack(converted, peaks: peaks, title: title, to: existing)
        case .failure(let error):
            errorMessage = "Couldn't import \u{201C}\(title)\u{201D}. \(Self.advice(for: error))"
            return nil
        }
    }

    /// Sharing a recording in closes the project that was open. If that one is
    /// also where it goes, its last take has to be saved first.
    private func waitUntilClosed(_ id: UUID) async {
        var waits = 0
        // The screen's own closing is quick; saving a long take may not be.
        while ProjectViewModel.isSavingInBackground(id) || (openScreens[id] != nil && waits < 100) {
            waits += 1
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Puts the converted recording into the project as it is on disk now.
    private func addTrack(_ file: URL, peaks: [Float], title: String, to existing: Project?) -> UUID? {
        var created: Project?
        defer { reload() }
        do {
            if existing == nil { created = try store.create(name: title, mode: .simple) }
            guard let target = existing ?? created else { return nil }
            return try store.addTrack(movingAudioFrom: file, peaks: peaks, name: String(title.prefix(30)), to: target.id).id
        } catch {
            if let created { try? store.delete(id: created.id) }
            if case ProjectStore.TrackBinError.noFreeLane = error, let existing {
                errorMessage = "\(existing.name) already has four tracks. Delete one, or add the recording to a new project."
            } else {
                errorMessage = "Couldn't add \u{201C}\(title)\u{201D} to \(existing?.name ?? "a new project"). \(Self.advice(for: error))"
            }
            return nil
        }
    }

    func cancelImport() {
        if let source = pendingImport { Self.discardInboxCopy(source) }
        pendingImport = nil
    }

    /// "New Recording 12.m4a" → "New Recording 12".
    static func title(for url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Imported Audio" : name
    }

    /// Where recordings are converted before they go into a project.
    private static var importFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Imports", isDirectory: true)
    }

    /// Called at launch, when nothing is being imported yet: clears what an
    /// import left behind when the app was closed in the middle of it.
    static func purgeOldImports() {
        try? FileManager.default.removeItem(at: importFolder)
        purgeInbox()
    }

    /// Files shared into the app land in Documents/Inbox; once imported, the
    /// copy is no longer needed.
    private static func discardInboxCopy(_ url: URL) {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].standardizedFileURL.path
        if url.standardizedFileURL.path.hasPrefix(documents) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Shared copies whose import was never finished (the app was closed while
    /// it was asking where to put them). At launch, a recording being shared
    /// right now is already in the folder, so only ones that have been there
    /// for a day go.
    static func purgeInbox(_ folder: URL? = nil, olderThan age: TimeInterval = 86_400) {
        let fm = FileManager.default
        let inbox = folder ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Inbox", isDirectory: true)
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .attributeModificationDateKey, .creationDateKey, .contentModificationDateKey]
        guard let files = try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: Array(keys)) else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for file in files {
            // A copy can keep the dates of the original recording, so the
            // newest date is the one that says when it got here.
            guard let values = try? file.resourceValues(forKeys: keys),
                  let arrived = [values.addedToDirectoryDate, values.attributeModificationDate, values.creationDate, values.contentModificationDate].compactMap({ $0 }).max(),
                  arrived < cutoff else { continue }
            try? fm.removeItem(at: file)
        }
    }

    // MARK: Deleting and recovering

    /// Moves a project to Deleted Projects. Nothing is lost until it's deleted from there.
    func delete(_ project: Project) {
        do {
            try store.moveToBin(id: project.id)
        } catch {
            errorMessage = "Couldn't delete \(project.name). \(Self.advice(for: error))"
        }
        reload()
    }

    func recover(_ project: Project) {
        do {
            try store.restore(id: project.id)
        } catch {
            errorMessage = "Couldn't recover \(project.name). \(Self.advice(for: error))"
        }
        reload()
    }

    /// Brings back what iCloud sync replaced, as a new project next to the
    /// current version. False if it couldn't be.
    func recover(_ copy: SafetyCopy) -> Bool {
        defer { reload() }
        do {
            _ = try CloudSync.restoreSafetyCopy(copy, store: store)
            return true
        } catch {
            errorMessage = "Couldn't recover \(copy.projectName). \(Self.advice(for: error))"
            return false
        }
    }

    /// Permanent, behind a confirmation. The project it's a copy of stays.
    func deletePermanently(_ copy: SafetyCopy) {
        CloudSync.deleteSafetyCopy(copy)
        reload()
    }

    /// Permanent. Only offered behind a confirmation: in Deleted Projects, and
    /// for a project that can't be opened (which can't go there).
    func deletePermanently(id: UUID, name: String) {
        do {
            try store.delete(id: id)
        } catch {
            errorMessage = "Couldn't delete \(name). \(Self.advice(for: error))"
        }
        reload()
    }

    func rename(_ project: Project, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        // Its last take is still being saved, along with the old name.
        guard !ProjectViewModel.isSavingInBackground(project.id) else {
            if let row = projects.firstIndex(where: { $0.id == project.id }) { projects[row].name = trimmed }
            Task {
                while ProjectViewModel.isSavingInBackground(project.id) || openScreens[project.id] != nil {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
                rename(project, to: trimmed)
            }
            return
        }
        do {
            var loaded = try store.load(id: project.id)
            loaded.name = trimmed
            loaded.markEdited()
            try store.save(loaded)
        } catch {
            errorMessage = "Couldn't rename \(project.name). \(Self.advice(for: error))"
        }
        reload()
    }
}

extension Notification.Name {
    /// A project screen that has already closed finished saving a take (or
    /// anything else): the list re-reads the project. `object` is its UUID.
    static let projectSavedInBackground = Notification.Name("ProjectSavedInBackground")
}

enum TimeFormat {
    /// "0:42", "3:07", "1:02:03" like Voice Memos.
    static func duration(_ seconds: Double) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// "0:42.37" for the transport readout.
    static func precise(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let total = Int(clamped.rounded(.down))
        let hundredths = Int((clamped - Double(total)) * 100)
        let m = total / 60, s = total % 60
        return String(format: "%d:%02d.%02d", m, s, hundredths)
    }
}
