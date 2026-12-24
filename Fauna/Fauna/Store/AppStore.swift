import Foundation
import Observation

/// Everything the app remembers between launches.
struct AppState: Codable, Equatable {
    var hasOnboarded = false
    var focusGroups: [AnimalGroup] = []
    var focusRegions: [Region] = []
    var reminderEnabled = false
    var reminderHour = 8
    var reminderMinute = 0
    /// Upcoming animals in order. Tomorrow's animal is the head of the queue.
    var queue: [String] = []
    /// "yyyy-MM-dd" of the day `todayChain` belongs to.
    var dayKey = ""
    /// Animals met today: the daily one first, then any unlocked with a quiz.
    var todayChain: [String] = []
    var journal: [JournalEntry] = []
    var quizPassedIDs: [String] = []
    /// The setting for all units at once.
    var units: UnitPreference = .automatic
    /// Per-kind choices that override `units`; nil follows it.
    var lengthUnits: UnitPreference? = nil
    var weightUnits: UnitPreference? = nil
    var distanceUnits: UnitPreference? = nil
    /// Favourite animals, most recently bookmarked first.
    var bookmarkedIDs: [String] = []
    /// Highlighted sentences per animal, as "section|sentence" (the original, metric wording).
    /// Kept forever, even when progress is reset.
    var highlights: [String: [String]] = [:]
    /// Whether highlights are drawn in articles.
    var showHighlights = true
    /// The highlighting tip has been shown. It only ever appears once.
    var seenHighlightTip = false
    /// Days Fauna was opened, as day keys, for the streak. Journal dates alone aren't enough:
    /// once every animal has been met, a revisit moves an old entry to today. Older saves have
    /// none, so the streak reads the journal's own dates as well.
    var visitedDays: [String] = []
    /// While the date has moved back a day (see `AppStore.refreshDay`): the later day today's
    /// animals were picked for, and when the date moved back.
    var heldDayKey: String? = nil
    var heldSince: Date? = nil

    init() {}

    func unitOverride(_ kind: MeasureKind) -> UnitPreference? {
        switch kind {
        case .length: lengthUnits
        case .weight: weightUnits
        case .distance: distanceUnits
        }
    }

    mutating func setUnitOverride(_ kind: MeasureKind, _ value: UnitPreference?) {
        switch kind {
        case .length: lengthUnits = value
        case .weight: weightUnits = value
        case .distance: distanceUnits = value
        }
    }

    /// Sets every kind at once, clearing the per-kind choices.
    mutating func setAllUnits(_ value: UnitPreference) {
        units = value
        for k in MeasureKind.allCases { setUnitOverride(k, nil) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppState()
        hasOnboarded = try c.decodeIfPresent(Bool.self, forKey: .hasOnboarded) ?? d.hasOnboarded
        focusGroups = (try? c.decodeIfPresent([AnimalGroup].self, forKey: .focusGroups)) ?? d.focusGroups
        focusRegions = (try? c.decodeIfPresent([Region].self, forKey: .focusRegions)) ?? d.focusRegions
        reminderEnabled = try c.decodeIfPresent(Bool.self, forKey: .reminderEnabled) ?? d.reminderEnabled
        reminderHour = try c.decodeIfPresent(Int.self, forKey: .reminderHour) ?? d.reminderHour
        reminderMinute = try c.decodeIfPresent(Int.self, forKey: .reminderMinute) ?? d.reminderMinute
        queue = try c.decodeIfPresent([String].self, forKey: .queue) ?? d.queue
        dayKey = try c.decodeIfPresent(String.self, forKey: .dayKey) ?? d.dayKey
        todayChain = try c.decodeIfPresent([String].self, forKey: .todayChain) ?? d.todayChain
        journal = try c.decodeIfPresent([JournalEntry].self, forKey: .journal) ?? d.journal
        quizPassedIDs = try c.decodeIfPresent([String].self, forKey: .quizPassedIDs) ?? d.quizPassedIDs
        units = (try? c.decodeIfPresent(UnitPreference.self, forKey: .units)) ?? d.units
        lengthUnits = (try? c.decodeIfPresent(UnitPreference.self, forKey: .lengthUnits)) ?? nil
        weightUnits = (try? c.decodeIfPresent(UnitPreference.self, forKey: .weightUnits)) ?? nil
        distanceUnits = (try? c.decodeIfPresent(UnitPreference.self, forKey: .distanceUnits)) ?? nil
        bookmarkedIDs = (try? c.decodeIfPresent([String].self, forKey: .bookmarkedIDs)) ?? d.bookmarkedIDs
        highlights = (try? c.decodeIfPresent([String: [String]].self, forKey: .highlights)) ?? d.highlights
        showHighlights = (try? c.decodeIfPresent(Bool.self, forKey: .showHighlights)) ?? d.showHighlights
        seenHighlightTip = (try? c.decodeIfPresent(Bool.self, forKey: .seenHighlightTip)) ?? d.seenHighlightTip
        visitedDays = (try? c.decodeIfPresent([String].self, forKey: .visitedDays)) ?? d.visitedDays
        heldDayKey = (try? c.decodeIfPresent(String.self, forKey: .heldDayKey)) ?? nil
        heldSince = (try? c.decodeIfPresent(Date.self, forKey: .heldSince)) ?? nil
    }
}

struct JournalEntry: Codable, Hashable, Identifiable {
    enum Source: String, Codable { case daily, unlocked }
    let animalID: String
    let date: Date
    let source: Source
    var id: String { animalID }
}

@MainActor
@Observable
final class AppStore {
    /// Every animal Fauna knows about: the bundled library, or a newer one published since.
    private(set) var library: [Animal]
    private var byID: [String: Animal]
    private let fileURL: URL?
    /// The saved progress is there but can't be read yet: iOS may start the app early after a
    /// restart, before the phone is first unlocked, while its files are still locked. Until it has
    /// been read, nothing is written over it.
    private(set) var savedStateLocked = false

    private var stateStorage: AppState

    /// Every write is saved to disk.
    var state: AppState {
        get { stateStorage }
        set {
            guard newValue != stateStorage else { return }
            stateStorage = newValue
            persist()
        }
    }

    /// Selected tab, so any screen can send the reader somewhere else.
    var selectedTab: Tab = .today

    enum Tab: Hashable { case today, journal, bookmarks }
    /// Bumped to send Today back to today's animal, closing anything opened on top of it.
    var todayRootRequest = 0
    /// Switches to Today showing today's animal itself.
    func showToday() {
        todayRootRequest += 1
        selectedTab = .today
    }
    /// Settings (focus, reminders, units) open as a sheet from the Journal.
    var showSettings = false
    /// Bumped to close whatever an article or Today has open over the page: a photo, a size
    /// comparison or a quiz.
    var dismissRequest = 0
    /// A tapped reminder always lands on today's animal: Today's tab, at its root, with nothing
    /// left open on top of it from any tab. (The share sheet is closed by the app, see FaunaApp.)
    func openFromReminder() async {
        showSettings = false
        dismissRequest += 1
        // Today a moment later: whatever is open is closed by the tab it was opened in, which
        // might not update once another tab is selected.
        try? await Task.sleep(for: .milliseconds(100))
        showToday()
    }

    init(library: [Animal] = ContentSync.initialLibrary(), fileURL: URL? = AppStore.defaultFileURL) {
        self.library = library
        self.byID = Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0) })
        self.fileURL = fileURL
        let data = fileURL.flatMap { try? Data(contentsOf: $0) }
        stateStorage = data.flatMap { try? JSONDecoder.fauna.decode(AppState.self, from: $0) } ?? AppState()
        if data == nil, let fileURL { savedStateLocked = FileManager.default.fileExists(atPath: fileURL.path) }
        bringStateUpToDate()
    }

    /// Reads the saved progress once the phone is unlocked, if it was still locked at launch.
    func readLockedState() {
        guard savedStateLocked, let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        // A downloaded library was locked along with it.
        library = ContentSync.initialLibrary()
        byID = Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0) })
        stateStorage = (try? JSONDecoder.fauna.decode(AppState.self, from: data)) ?? AppState()
        bringStateUpToDate()
        savedStateLocked = false
    }

    private func bringStateUpToDate() {
        // A bundle with corrected text (an app update) keeps the reader's highlights too.
        stateStorage.highlights = Self.reanchoredHighlights(stateStorage.highlights, in: byID)
        // Day keys saved in the phone's own calendar by earlier versions, now in Gregorian.
        stateStorage.dayKey = Self.gregorianKey(stateStorage.dayKey)
        stateStorage.visitedDays = stateStorage.visitedDays.map { Self.gregorianKey($0) }
    }

    nonisolated static var defaultFileURL: URL? {
        guard let dir = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true) else { return nil }
        return dir.appendingPathComponent("fauna-state.json")
    }

    private func persist() {
        guard !savedStateLocked, let fileURL, let data = try? JSONEncoder.fauna.encode(state) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }

    // MARK: - Lookups

    func animal(_ id: String) -> Animal? { byID[id] }

    func usesImperial(_ kind: MeasureKind) -> Bool { (state.unitOverride(kind) ?? state.units).usesImperial }

    var imperialKinds: Set<MeasureKind> { Set(MeasureKind.allCases.filter { usesImperial($0) }) }

    /// Text with measurements shown in the reader's preferred units.
    func measured(_ text: String) -> String { UnitText.localize(text, imperial: imperialKinds) }

    var todayAnimals: [Animal] { state.todayChain.compactMap { byID[$0] } }
    var currentAnimal: Animal? { todayAnimals.last }

    var metIDs: Set<String> { Set(state.journal.map(\.animalID)) }

    struct JournalItem: Identifiable {
        let entry: JournalEntry
        let animal: Animal
        var id: String { entry.id }
    }

    var journalAnimals: [JournalItem] {
        state.journal.sorted { $0.date > $1.date }.compactMap { entry in
            byID[entry.animalID].map { JournalItem(entry: entry, animal: $0) }
        }
    }

    var undiscovered: [Animal] {
        let met = metIDs
        return library.filter { !met.contains($0.id) }
    }

    func hasPassedQuiz(_ animal: Animal) -> Bool { state.quizPassedIDs.contains(animal.id) }

    // MARK: Bookmarks

    func isBookmarked(_ animal: Animal) -> Bool { state.bookmarkedIDs.contains(animal.id) }

    func toggleBookmark(_ animal: Animal) {
        if let i = state.bookmarkedIDs.firstIndex(of: animal.id) {
            state.bookmarkedIDs.remove(at: i)
        } else {
            state.bookmarkedIDs.insert(animal.id, at: 0)
        }
    }

    // MARK: Highlights

    static func highlightKey(section: String, sentence: String) -> String {
        section + "|" + sentence.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func isHighlighted(_ animal: Animal, section: String, sentence: String) -> Bool {
        state.highlights[animal.id]?.contains(Self.highlightKey(section: section, sentence: sentence)) ?? false
    }

    func toggleHighlight(_ animal: Animal, section: String, sentence: String) {
        let key = Self.highlightKey(section: section, sentence: sentence)
        var list = state.highlights[animal.id] ?? []
        if !state.showHighlights {
            // A new highlight should be seen, so hidden highlights come back first. A sentence
            // that turns out to be highlighted already is kept: the reader couldn't see it.
            state.showHighlights = true
            if list.contains(key) { return }
        }
        if let i = list.firstIndex(of: key) { list.remove(at: i) } else { list.append(key) }
        state.highlights[animal.id] = list.isEmpty ? nil : list
    }

    func hasHighlights(_ animal: Animal) -> Bool { !(state.highlights[animal.id] ?? []).isEmpty }

    func clearHighlights(_ animal: Animal) { state.highlights[animal.id] = nil }

    /// Highlights are kept by their sentence's text. When an update rewords a sentence, its
    /// highlight moves to the sentence in the same section that now says most of the same words.
    static func reanchoredHighlights(_ highlights: [String: [String]], in byID: [String: Animal]) -> [String: [String]] {
        var out = highlights
        for (id, keys) in highlights {
            guard let animal = byID[id] else { continue }
            var sentences: [String: [String]] = [:]
            func now(_ section: String) -> [String] {
                if let cached = sentences[section] { return cached }
                let text = ArticleReader.sections(of: animal).first { $0.key == section }?.text ?? ""
                let list = ReaderText.paragraphs(text).flatMap(ReaderText.sentences)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                sentences[section] = list
                return list
            }
            var seen = Set<String>()
            out[id] = keys.map { reanchored($0, now: now) }.filter { seen.insert($0).inserted }
        }
        return out
    }

    /// The same list the content checks use (scripts/validate_content.py).
    private static let stopWords: Set<String> = Set((
        "the a an and or of to in on at for with by from as is are was were be been its it their they "
        + "this that these those which who can may also than then into over about up out only more most "
        + "some many much very such not no but if so all each other one two three has have had do does "
        + "just even like around while when where how what why there here because").split(separator: " ").map(String.init))

    private static func reanchored(_ key: String, now: (String) -> [String]) -> String {
        guard let bar = key.firstIndex(of: "|") else { return key }
        let section = String(key[..<bar]), old = String(key[key.index(after: bar)...])
        let candidates = now(section)
        guard !candidates.contains(old) else { return key }
        // Content words only: "the", "are" and the like would let any long sentence nearby match.
        func words(_ s: String) -> Set<String> {
            Set(s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
                .filter { $0.count > 2 && !stopWords.contains($0) })
        }
        let had = words(old)
        // Shared words over all the words of both, so a long sentence that happens to contain a
        // short one's few words doesn't win.
        func score(_ s: String) -> Double {
            let w = words(s)
            return Double(w.intersection(had).count) / Double(max(w.union(had).count, 1))
        }
        // Most words on both sides must match, so a rewrite never pulls it onto an unrelated sentence.
        guard !had.isEmpty, let best = candidates.max(by: { score($0) < score($1) }),
              score(best) >= 0.5, words(best).intersection(had).count >= 2 else { return key }
        return highlightKey(section: section, sentence: best)
    }

    /// Journal animals whose quiz hasn't been passed, apart from the ones given.
    func unquizzed(excluding ids: Set<String>) -> [Animal] {
        quizzesToTake.map(\.animal).filter { !ids.contains($0.id) }
    }

    /// Bookmarked animals, newest first. Animals an update removed are skipped.
    var bookmarkedAnimals: [Animal] { state.bookmarkedIDs.compactMap { byID[$0] } }

    /// Journal animals whose quiz hasn't been passed yet (never taken, or taken and missed).
    var quizzesToTake: [JournalItem] { journalAnimals.filter { !hasPassedQuiz($0.animal) } }

    /// Journal animals whose quiz has been passed.
    var quizzesCompleted: [JournalItem] { journalAnimals.filter { hasPassedQuiz($0.animal) } }

    /// The ordinal of today's daily animal: "Day 12" means the twelfth day you've opened Fauna.
    var dayNumber: Int {
        Set(state.journal.filter { $0.source == .daily }.map { Self.dayKey(for: $0.date) }).count
    }

    var streak: Int {
        let days = Set(state.journal.map { Self.dayKey(for: $0.date) }).union(state.visitedDays)
        let cal = Calendar.current
        var day = cal.startOfDay(for: .now)
        if !days.contains(Self.dayKey(for: day)) {
            day = cal.date(byAdding: .day, value: -1, to: day)!
        }
        var count = 0
        while days.contains(Self.dayKey(for: day)) {
            count += 1
            day = cal.date(byAdding: .day, value: -1, to: day)!
        }
        return count
    }

    // MARK: - Focus

    var focusGroups: Set<AnimalGroup> { Set(state.focusGroups) }
    var focusRegions: Set<Region> { Set(state.focusRegions) }

    func matchesFocus(_ animal: Animal, groups: Set<AnimalGroup>? = nil, regions: Set<Region>? = nil) -> Bool {
        let g = groups ?? focusGroups
        let r = regions ?? focusRegions
        return (g.isEmpty || g.contains(animal.group)) && (r.isEmpty || !r.isDisjoint(with: animal.regions))
    }

    var focusPool: [Animal] { library.filter { matchesFocus($0) } }

    var unmetInFocus: [Animal] {
        let met = metIDs
        return focusPool.filter { !met.contains($0.id) }
    }

    var hasFocus: Bool { !state.focusGroups.isEmpty || !state.focusRegions.isEmpty }

    var focusSummary: String {
        let groups = state.focusGroups.sorted { $0.title < $1.title }.map(\.title)
        let regions = state.focusRegions.sorted { $0.title < $1.title }.map(\.shortTitle)
        switch (groups.isEmpty, regions.isEmpty) {
        case (true, true): return "Every animal, everywhere"
        case (false, true): return groups.formatted(.list(type: .or))
        case (true, false): return "Anything in " + regions.formatted(.list(type: .or))
        case (false, false): return groups.formatted(.list(type: .or)) + " in " + regions.formatted(.list(type: .or))
        }
    }

    func setFocus(groups: Set<AnimalGroup>, regions: Set<Region>) {
        // An animal already promised for tomorrow (shown blurred on Today) stays the next one;
        // the new focus starts after it.
        let reserved = isWaitingForTomorrow ? reservedNext?.id : nil
        state.focusGroups = AnimalGroup.allCases.filter(groups.contains)
        state.focusRegions = Region.allCases.filter(regions.contains)
        rebuildQueue()
        if let reserved {
            var next = state
            next.queue.removeAll { $0 == reserved }
            next.queue.insert(reserved, at: 0)
            state = next
        }
    }

    // MARK: - Daily flow

    /// Day keys are written in the Gregorian calendar, in the phone's time zone, whatever calendar
    /// the phone shows: switching the iPhone to another calendar or region mid-day must never
    /// make today look like a new day (and hand out a second daily animal).
    static func dayKey(for date: Date) -> String {
        let c = keyCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static var keyCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .autoupdatingCurrent
        return cal
    }

    /// Earlier versions wrote day keys in the phone's own calendar (Buddhist, Japanese, Islamic…).
    /// A key that can't be a Gregorian day of Fauna's life, but reads as one in the phone's
    /// calendar, is rewritten in Gregorian, so the update itself doesn't look like a new day.
    /// Gregorian keys come back unchanged, so this is safe to run on every launch.
    static func gregorianKey(_ key: String, phone: Calendar = .current, now: Date = .now) -> String {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, phone.identifier != .gregorian else { return key }
        let greg = keyCalendar
        guard let earliest = greg.date(from: DateComponents(year: 2025, month: 1, day: 1)) else { return key }
        let latest = now.addingTimeInterval(2 * 86_400)
        func plausible(_ date: Date?) -> Bool { date.map { $0 >= earliest && $0 <= latest } ?? false }
        if plausible(greg.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))) { return key }
        let written = phone.date(from: DateComponents(era: phone.component(.era, from: now),
                                                      year: parts[0], month: parts[1], day: parts[2], hour: 12))
        guard let written, plausible(written) else { return key }
        return dayKey(for: written)
    }

    /// Assigns today's animal when the date has changed (or none was ever assigned).
    func refreshDay(now: Date = .now) {
        guard state.hasOnboarded else { return }
        let key = Self.dayKey(for: now)
        // A date that moves back a day or two (east over the date line, a time zone flipping near
        // a border, a corrected clock) is not a new day: today's animals stay, and the next local
        // midnight starts the next day as usual. A date far behind is treated as a new day.
        if key < state.dayKey, !todayAnimals.isEmpty,
           state.dayKey <= Self.dayKey(for: now.addingTimeInterval(2 * 86_400)) {
            var next = state
            next.heldDayKey = max(state.heldDayKey ?? state.dayKey, state.dayKey)
            next.heldSince = now
            next.dayKey = key
            // Opened on this day too, for the streak (the journal has the later date).
            if !next.visitedDays.contains(key) { next.visitedDays.append(key) }
            state = next
            return
        }
        // Forward again to the day today's animals were picked for, with no local midnight since
        // the date moved back (a time zone flipping to and fro near a border): still the same day.
        if key > state.dayKey, let held = state.heldDayKey, let since = state.heldSince, key <= held,
           !todayAnimals.isEmpty, Self.keyCalendar.startOfDay(for: now) <= since {
            var next = state
            next.dayKey = key
            if key == held { next.heldDayKey = nil; next.heldSince = nil }
            if !next.visitedDays.contains(key) { next.visitedDays.append(key) }
            state = next
            return
        }
        // Also re-pick when today's animal no longer exists (an update renamed or removed it),
        // so Today is never left empty until midnight.
        guard key != state.dayKey || todayAnimals.isEmpty else { return }
        var next = state
        next.dayKey = key
        next.heldDayKey = nil
        next.heldSince = nil
        // Picked while yesterday's chain is still there, so it never repeats the last one's kind.
        let picked = popNext(in: &next, allowOutsideFocus: true)
        next.todayChain = []
        if let id = picked {
            next.todayChain = [id]
            record(id, source: .daily, date: now, in: &next)
            if !next.visitedDays.contains(key) { next.visitedDays.append(key) }
        }
        state = next
    }

    /// Whether another animal can be unlocked inside the reader's focus.
    var canUnlockInFocus: Bool { !unmetInFocus.isEmpty }
    var canUnlockAnywhere: Bool { !undiscovered.isEmpty }

    /// Called after a passed quiz. Returns the newly unlocked animal.
    @discardableResult
    func unlockNext(for passed: Animal, allowOutsideFocus: Bool) -> Animal? {
        var next = state
        if !next.quizPassedIDs.contains(passed.id) { next.quizPassedIDs.append(passed.id) }
        guard let id = popNext(in: &next, allowOutsideFocus: allowOutsideFocus, unmetOnly: true) else {
            state = next
            return nil
        }
        next.todayChain.append(id)
        record(id, source: .unlocked, date: .now, in: &next)
        state = next
        return byID[id]
    }

    /// The animal that comes next, whether unlocked now or arriving tomorrow. Reserving it at
    /// the front of the queue means the blurred preview is exactly the animal that follows.
    @discardableResult
    func reserveNext() -> Animal? {
        var next = state
        let anywhere = !canUnlockInFocus
        guard let id = popNext(in: &next, allowOutsideFocus: anywhere, unmetOnly: true) else { return nil }
        next.queue.insert(id, at: 0)
        if next != state { state = next }
        return byID[id]
    }

    /// The reserved next animal, if there is one and it hasn't been met.
    var reservedNext: Animal? {
        let met = metIDs.union(state.todayChain)
        return state.queue.first { !met.contains($0) && byID[$0] != nil }.flatMap { byID[$0] }
    }

    /// Today's animal has been quizzed and the reader chose to wait: the next one is kept
    /// blurred until tomorrow (or until they unlock it now).
    var isWaitingForTomorrow: Bool {
        guard let current = currentAnimal, hasPassedQuiz(current), canUnlockAnywhere else { return false }
        return reservedNext != nil
    }

    /// Unlocks the reserved animal now instead of tomorrow. `passed` is the animal whose quiz
    /// earned it: naming it (rather than taking whatever is on Today) means a quiz left open
    /// over midnight can't mark the new day's animal as passed.
    @discardableResult
    func unlockReservedNow(after passed: Animal) -> Animal? {
        guard hasPassedQuiz(passed) else { return nil }
        return unlockNext(for: passed, allowOutsideFocus: !canUnlockInFocus)
    }

    func markQuizPassed(_ animal: Animal) {
        guard !state.quizPassedIDs.contains(animal.id) else { return }
        state.quizPassedIDs.append(animal.id)
    }

    func completeOnboarding() {
        var next = state
        next.hasOnboarded = true
        state = next
        rebuildQueue()
        refreshDay()
    }

    func resetProgress() {
        let keep = state
        var fresh = AppState()
        fresh.hasOnboarded = true
        fresh.focusGroups = keep.focusGroups
        fresh.focusRegions = keep.focusRegions
        fresh.reminderEnabled = keep.reminderEnabled
        fresh.reminderHour = keep.reminderHour
        fresh.reminderMinute = keep.reminderMinute
        fresh.units = keep.units
        fresh.lengthUnits = keep.lengthUnits
        fresh.weightUnits = keep.weightUnits
        fresh.distanceUnits = keep.distanceUnits
        fresh.bookmarkedIDs = keep.bookmarkedIDs
        fresh.highlights = keep.highlights
        fresh.showHighlights = keep.showHighlights
        fresh.seenHighlightTip = keep.seenHighlightTip
        // "Today's animal will change": kept until the next one is picked, so it isn't picked again.
        fresh.todayChain = Array(keep.todayChain.suffix(1))
        state = fresh
        rebuildQueue()
        refreshDay()
        // Anything opened on top of Today belonged to the old journal.
        todayRootRequest += 1
    }

    // MARK: - Library updates and offline use

    /// Switches to a newly published library. New animals join the end of the queue (shuffled,
    /// if they match the focus); animals that no longer exist, or that the update moved out of
    /// the focus, leave it. The journal is kept as is: entries for removed animals are simply
    /// not shown.
    func applyLibrary(_ animals: [Animal]) {
        guard !animals.isEmpty, animals != library else { return }
        // Tomorrow's promised animal stays promised (as in setFocus), whatever the update says about it.
        let reserved = isWaitingForTomorrow ? reservedNext?.id : nil
        library = animals
        byID = Dictionary(animals.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next = state
        next.queue.removeAll { id in
            guard let animal = byID[id] else { return true }
            return id != reserved && !matchesFocus(animal)
        }
        let known = Set(next.queue).union(next.journal.map(\.animalID)).union(next.todayChain)
        next.queue += animals.filter { !known.contains($0.id) && matchesFocus($0) }.map(\.id).shuffled()
        if let reserved, byID[reserved] != nil {
            next.queue = [reserved] + spread(next.queue.filter { $0 != reserved }, after: byID[reserved])
        } else {
            next.queue = spread(next.queue, after: lastShown(in: next))
        }
        next.highlights = Self.reanchoredHighlights(next.highlights, in: byID)
        state = next
        refreshDay()
    }

    /// The animals most likely to be read next, in order: today's, then the queue, then any
    /// other unmet animals. Their photos, and the first few maps, are prepared ahead so Fauna works offline.
    func upcomingForOffline(count: Int) -> [Animal] {
        var ids = Array(state.todayChain.suffix(1)) + state.queue
        let met = metIDs
        ids += library.filter { !met.contains($0.id) && matchesFocus($0) }.map(\.id)
        ids += library.filter { !met.contains($0.id) }.map(\.id)
        var seen = Set<String>()
        return ids.filter { seen.insert($0).inserted }.compactMap { byID[$0] }.prefix(count).map { $0 }
    }

    /// The animals at the head of the queue, in order. The first is tomorrow's, and the only one
    /// a reminder can name: the queue moves on one animal per day Fauna is opened, not per day.
    func upcomingDailyAnimals(count: Int) -> [Animal] {
        state.queue.prefix(count).compactMap { byID[$0] }
    }

    // MARK: - Queue

    private func rebuildQueue() {
        var next = state
        let met = metIDs.union(next.todayChain)
        next.queue = spread(library.filter { matchesFocus($0) && !met.contains($0.id) }.map(\.id).shuffled(),
                            after: lastShown(in: next))
        state = next
    }

    /// The animal met most recently: the last one today, else the newest in the journal.
    private func lastShown(in s: AppState) -> Animal? {
        if let id = s.todayChain.last, let a = byID[id] { return a }
        return s.journal.max { $0.date < $1.date }.flatMap { byID[$0.animalID] }
    }

    /// Reorders as little as possible so no animal follows one of the same kind (two ants,
    /// two bears). When only one kind is left, they have to come together.
    func spread(_ ids: [String], after previous: Animal?) -> [String] {
        var kinds: [String: (kind: String, genus: String)] = [:]
        for id in ids { if let a = byID[id] { kinds[id] = (a.kind, a.genus) } }
        func clash(_ id: String, _ prev: (kind: String, genus: String)?) -> Bool {
            guard let prev, let k = kinds[id] else { return false }
            return k.kind == prev.kind || k.genus == prev.genus
        }
        var rest = ids, out: [String] = []
        var prev = previous.map { (kind: $0.kind, genus: $0.genus) }
        out.reserveCapacity(ids.count)
        while !rest.isEmpty {
            let i = rest.firstIndex { !clash($0, prev) } ?? 0
            let id = rest.remove(at: i)
            out.append(id)
            if let k = kinds[id] { prev = k }
        }
        return out
    }

    private func popNext(in s: inout AppState, allowOutsideFocus: Bool, unmetOnly: Bool = false) -> String? {
        let met = Set(s.journal.map(\.animalID)).union(s.todayChain)
        s.queue.removeAll { met.contains($0) || byID[$0] == nil }
        // Once today's quiz is passed, the head of the queue is promised (shown blurred, named by
        // tomorrow's reminder): it stays first even where it is of today's kind.
        let promised = s.todayChain.last.map { s.quizPassedIDs.contains($0) } == true ? s.queue.first : nil
        if s.queue.isEmpty {
            let groups = Set(s.focusGroups), regions = Set(s.focusRegions)
            s.queue = library.filter { matchesFocus($0, groups: groups, regions: regions) && !met.contains($0.id) }
                .map(\.id).shuffled()
        }
        let previous = lastShown(in: s)
        if let promised {
            s.queue = [promised] + spread(Array(s.queue.dropFirst()), after: byID[promised])
        } else {
            s.queue = spread(s.queue, after: previous)
        }
        if !s.queue.isEmpty { return s.queue.removeFirst() }
        guard allowOutsideFocus else { return nil }
        let unmet = library.filter { !met.contains($0.id) }
        // With the queue empty, the animals kept ready offline are the first unmet ones in
        // library order (upcomingForOffline): pick from those, so an offline day still has photos.
        // Those whose photos are already on the device come first: offline, the window moves on
        // a place with every animal met, past what was saved while online.
        let ready = Array(unmet.prefix(OfflineLibrary.target - 1))
        let fits = { (a: Animal) in previous.map { !a.isSameKind(as: $0) } ?? true }
        let saved = ready.filter { fits($0) && WikiImages.shared.isAvailableOffline($0.wikipediaTitle) }
        if let any = saved.randomElement() ?? ready.filter(fits).randomElement()
            ?? unmet.filter(fits).randomElement() ?? unmet.randomElement() {
            return any.id
        }
        guard !unmetOnly else { return nil }
        // Every animal has been met: revisit the one seen longest ago (and still in the library:
        // the journal keeps entries for animals an update removed).
        return s.journal.sorted { $0.date < $1.date }
            .first { !s.todayChain.contains($0.animalID) && byID[$0.animalID] != nil }?.animalID
    }

    private func record(_ id: String, source: JournalEntry.Source, date: Date, in s: inout AppState) {
        if let i = s.journal.firstIndex(where: { $0.animalID == id }) {
            // A revisit moves the entry to today. The day it leaves still counts for the streak.
            let old = Self.dayKey(for: s.journal[i].date)
            if !s.visitedDays.contains(old) { s.visitedDays.append(old) }
            s.journal[i] = JournalEntry(animalID: id, date: date, source: s.journal[i].source)
        } else {
            s.journal.append(JournalEntry(animalID: id, date: date, source: source))
        }
    }
}

extension JSONEncoder {
    static let fauna: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()
}

extension JSONDecoder {
    static let fauna: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}

// MARK: - Demo data for screenshots and previews

extension AppStore {
    nonisolated static let demoAnimals = ["axolotl", "atlantic-puffin", "snow-leopard", "monarch-butterfly", "okapi",
                              "platypus", "common-loon", "whale-shark", "luna-moth", "jaguar", "kakapo"]
    /// Animals whose photos are in the public domain or under CC0. The App Store's screenshots show
    /// only these: they have no room for the credit any other photo must carry.
    nonisolated static let freePhotoAnimals = ["blue-whale", "spring-peeper", "grizzly-bear", "leatherback-sea-turtle",
                                   "leopard-gecko", "giant-pacific-octopus", "north-island-brown-kiwi", "snow-leopard",
                                   "red-panda", "west-indian-manatee", "jaguar", "orca", "arctic-fox"]

    /// An in-memory store with a few weeks of history, used by `-FaunaDemo` and previews.
    static func demo(todayID: String = "red-panda", past: [String] = AppStore.demoAnimals) -> AppStore {
        let store = AppStore(fileURL: nil)
        var s = AppState()
        s.hasOnboarded = true
        s.reminderEnabled = true
        let past = past.filter { $0 != todayID }
        let cal = Calendar.current
        for (i, id) in past.enumerated() {
            let date = cal.date(byAdding: .day, value: -(past.count - i), to: .now)!
            s.journal.append(JournalEntry(animalID: id, date: date, source: .daily))
        }
        let passed: Set = ["axolotl", "snow-leopard", "okapi", "platypus", "whale-shark", "kakapo",
                           "arctic-fox", "orca", "leopard-gecko", "north-island-brown-kiwi", "blue-whale"]
        s.quizPassedIDs = past.filter(passed.contains)
        s.dayKey = dayKey(for: .now)
        s.todayChain = [todayID]
        s.journal.append(JournalEntry(animalID: todayID, date: .now, source: .daily))
        let met = Set(s.journal.map(\.animalID))
        s.queue = store.library.map(\.id).filter { !met.contains($0) }
        store.state = s
        return store
    }
}
