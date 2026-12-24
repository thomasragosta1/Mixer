import Combine
import SwiftUI

/// Chips for choosing kinds of animals and places. Empty selections mean "everything".
struct FocusPicker: View {
    @Binding var groups: Set<AnimalGroup>
    @Binding var regions: Set<Region>
    var onDark = false
    @Environment(\.colorScheme) private var colorScheme
    /// How wide a row of chips can be.
    @State private var rowWidth: CGFloat = 0

    var body: some View {
        let largest = Self.largestChipText(in: rowWidth)
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                Eyebrow("Kinds of animals", color: onDark ? .white.opacity(0.7) : .secondary)
                    .accessibilityAddTraits(.isHeader)
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(AnimalGroup.allCases) { group in
                        SelectChip(title: group.title, symbol: group.symbol, tint: group.color, onTint: group.onColor,
                                   largest: largest, isOn: groups.contains(group)) { toggle(group, in: &groups) }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Eyebrow("Places", color: onDark ? .white.opacity(0.7) : .secondary)
                    .accessibilityAddTraits(.isHeader)
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(Region.allCases) { region in
                        SelectChip(title: region.title, symbol: region.symbol, tint: .faunaMoss,
                                   largest: largest, isOn: regions.contains(region)) { toggle(region, in: &regions) }
                    }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rowWidth = $0 }
        .environment(\.colorScheme, onDark ? .dark : colorScheme)
    }

    /// The text size chips stop growing at. "Invertebrates" and its wave need about 259 points at AX2
    /// in bold text, and the card in Settings has 248 on a 320-point screen: there it's a size earlier.
    static func largestChipText(in row: CGFloat) -> DynamicTypeSize {
        row > 0 && row < 262 ? .accessibility1 : .accessibility2
    }

    private func toggle<T: Hashable>(_ value: T, in set: inout Set<T>) {
        if set.contains(value) { set.remove(value) } else { set.insert(value) }
    }
}

struct FocusView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var groups: Set<AnimalGroup> = []
    @State private var regions: Set<Region> = []
    @State private var reminderTime = Date()
    @State private var notificationsDenied = false
    @State private var confirmReset = false
    @State private var offlineReady: Int?
    /// The room kept for "Length", "Weight" and "Distance", so their controls line up: 76 points
    /// at the default text size, and more as the text grows.
    @ScaledMetric(relativeTo: .subheadline) private var unitLabelWidth: CGFloat = 76

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    header
                    card {
                        FocusPicker(groups: $groups, regions: $regions)
                            matchSummary
                    }
                    card { reminderSection }
                    card { unitsSection }
                    card { aboutSection }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 40)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        saveFocus()
                        store.showSettings = false
                    }
                }
            }
            .task { offlineReady = await OfflineLibrary.readyCountInBackground(store) }
            // Tomorrow's reminder quotes its animal's tagline in the reader's units.
            .onChange(of: store.imperialKinds) { Task { await Reminders.reschedule(store) } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                saveFocus()
            }
            // Back from iOS Settings, perhaps with notifications switched on there.
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                Task { await checkNotifications() }
            }
            .confirmationDialog("Start your journal over?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Reset journal", role: .destructive) {
                    // Chips changed just now count: the fresh start is picked from them.
                    saveFocus()
                    store.resetProgress()
                    Task { await Reminders.reschedule(store) }
                }
            } message: {
                Text("Every animal you've met will be forgotten, and today's animal will change.")
            }
        }
        // On the stack, not the page: opening Sources or the Privacy Policy isn't leaving Settings.
        .onAppear(perform: load)
        // The focus is saved on the way out, not chip by chip: every save reshuffles the
        // animals still to come, so a chip tapped on and off again would change them for
        // nothing. Leaving the app counts too, in case it never comes back to this screen.
        .onDisappear(perform: saveFocus)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Focus", systemImage: "scope")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text("Narrow your daily animal to the creatures and places you care about. Want bugs in eastern Canada? Pick Insects & Bugs and Eastern North America.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
    }

    private var matchSummary: some View {
        let pool = store.library.filter { store.matchesFocus($0, groups: groups, regions: regions) }
        let unmet = pool.filter { !store.metIDs.contains($0.id) }.count
        return HStack(spacing: 10) {
            Image(systemName: pool.isEmpty ? "exclamationmark.triangle.fill" : "scope")
                .foregroundStyle(pool.isEmpty ? .orange : Color.faunaMoss)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                WholeWordsText(text: pool.isEmpty ? "No animals match yet" : pool.count == 1 ? "1 animal matches" : "\(pool.count) animals match",
                               style: .subheadline, font: .subheadline.weight(.semibold), weight: .semibold, evenly: true)
                    .contentTransition(.numericText())
                WholeWordsText(text: pool.isEmpty ? "We'll pick from everywhere until more are added." :
                        "\(unmet) you haven't met. When they run out, Creaturely picks from anywhere.",
                               style: .caption1, font: .caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .animation(.smooth, value: pool.count)
    }

    private var reminderSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: Binding(get: { store.state.reminderEnabled }, set: setReminder)) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        WholeWordsText(text: "Daily animal", style: .headline, font: .headline, weight: .semibold, evenly: true)
                        WholeWordsText(text: "A notification with the name of each new animal.", style: .caption1, font: .caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "bell.badge.fill").foregroundStyle(.red)
                }
            }
            .tint(.faunaMoss)
            if store.state.reminderEnabled {
                DatePicker("Time", selection: $reminderTime, displayedComponents: .hourAndMinute)
                    .onChange(of: reminderTime) { _, time in
                        let c = Calendar.current.dateComponents([.hour, .minute], from: time)
                        store.state.reminderHour = c.hour ?? 8
                        store.state.reminderMinute = c.minute ?? 0
                        Task { await Reminders.reschedule(store) }
                    }
            }
            if notificationsDenied {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                } label: {
                    Label {
                        WholeWordsText(text: "Notifications are off for Creaturely. Turn them on in Settings.", style: .footnote, font: .footnote)
                    } icon: {
                        Image(systemName: "gear")
                    }
                    .font(.footnote)
                }
            }
        }
        .animation(.smooth, value: store.state.reminderEnabled)
    }

    private var unitsSection: some View {
        // At the largest text sizes a kind's name sits above its control: side by side there
        // isn't the room, and one of the two would be squeezed until it couldn't be read.
        let stacked = dynamicTypeSize.isAccessibilitySize
        let row = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: 12) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Units").font(.headline).accessibilityAddTraits(.isHeader)
                    WholeWordsText(text: unitsCaption, style: .caption1, font: .caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "ruler.fill").foregroundStyle(.blue)
            }
            // Once a kind is switched on its own, no segment is selected; any tap resets all three.
            Picker("Units", selection: Binding<UnitPreference?>(
                get: { MeasureKind.allCases.contains { store.state.unitOverride($0) != nil } ? nil : store.state.units },
                set: { if let v = $0 { store.state.setAllUnits(v) } }
            )) {
                ForEach(UnitPreference.allCases) { Text($0.title).tag(Optional($0)) }
            }
            .pickerStyle(.segmented)
            // Each kind can be switched on its own, e.g. kilograms but miles.
            ForEach(MeasureKind.allCases) { kind in
                row {
                    Text(kind.title)
                        .font(.subheadline)
                        .frame(width: stacked ? nil : unitLabelWidth, alignment: .leading)
                    Picker(kind.title, selection: Binding(
                        get: { store.usesImperial(kind) },
                        set: { store.state.setUnitOverride(kind, $0 ? .imperial : .metric) }
                    )) {
                        Text(kind.label(imperial: false)).tag(false)
                        Text(kind.label(imperial: true)).tag(true)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("units.\(kind.rawValue)")
                }
            }
        }
    }

    private var unitsCaption: String {
        let shown = MeasureKind.allCases.map { $0.noun(imperial: store.usesImperial($0)) }
        let list = "\(shown[0]), \(shown[1]), \(shown[2])"
        let custom = MeasureKind.allCases.contains { store.state.unitOverride($0) != nil }
        if store.state.units == .automatic && !custom { return "Following your iPhone's setting: \(list)." }
        return list.prefix(1).uppercased() + list.dropFirst() + "."
    }

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("About Creaturely").font(.headline).accessibilityAddTraits(.isHeader)
                    WholeWordsText(text: "Articles are adapted from Wikipedia under CC BY-SA 4.0. Photos come from Wikimedia Commons, each under its own license. Donation links go straight to each organization's own website; Creaturely never handles money.",
                                   style: .caption1, font: .caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "leaf.fill").foregroundStyle(Color.faunaMoss)
            }
            if let offlineReady {
                Label(offlineReady == 1 ? "1 new animal ready to read offline, photos included."
                                        : "\(offlineReady) new animals ready to read offline, photos included.",
                      systemImage: "arrow.down.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            NavigationLink {
                SourcesView()
            } label: {
                Label {
                    WholeWordsText(text: "Sources & Licenses", style: .subheadline, font: .subheadline.weight(.semibold),
                                   weight: .semibold, evenly: true)
                } icon: {
                    Image(systemName: "doc.text.magnifyingglass")
                }
                .font(.subheadline.weight(.semibold))
            }
            NavigationLink {
                PrivacyPolicyView()
            } label: {
                Label("Privacy Policy", systemImage: "hand.raised")
                    .font(.subheadline.weight(.semibold))
            }
            // Apple asks for an easy way to reach the developer in the app itself (guideline 1.5).
            Link(destination: URL(string: "https://creaturelyapp.github.io/support/")!) {
                Label("Contact support", systemImage: "envelope")
                    .font(.subheadline.weight(.semibold))
            }
            Divider()
            Button(role: .destructive) {
                confirmReset = true
            } label: {
                Label("Reset journal", systemImage: "arrow.counterclockwise")
                    .font(.subheadline.weight(.semibold))
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 18, content: content)
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    // MARK: Actions

    private func load() {
        groups = store.focusGroups
        regions = store.focusRegions
        // Set on a day with no clock change (1 January 2001): on today's, a time inside the hour
        // the clocks skip would become the next one that exists, and be saved back as the
        // reminder time. Only the time is shown.
        reminderTime = Calendar.current.date(bySettingHour: store.state.reminderHour,
                                             minute: store.state.reminderMinute, second: 0,
                                             of: Date(timeIntervalSinceReferenceDate: 43_200)) ?? .now
        Task { await checkNotifications(askingIfNeeded: true) }
    }

    /// Shows or hides the note that notifications are switched off for Fauna in iOS Settings.
    private func checkNotifications(askingIfNeeded: Bool = false) async {
        let status = await Reminders.authorizationStatus()
        // Reminders can be on without iOS ever having been asked (a backup restored to a new
        // iPhone): nothing is scheduled and nothing says so. Opening Settings asks. Demo
        // launches (screenshots, UI tests) never do.
        if askingIfNeeded, store.state.reminderEnabled, status == .notDetermined,
           !ProcessInfo.processInfo.arguments.contains("-FaunaDemo") {
            let granted = await Reminders.requestAuthorization()
            notificationsDenied = !granted
            await Reminders.reschedule(store)
        } else {
            notificationsDenied = store.state.reminderEnabled && status == .denied
        }
    }

    private func saveFocus() {
        guard groups != store.focusGroups || regions != store.focusRegions else { return }
        store.setFocus(groups: groups, regions: regions)
        Task { await Reminders.reschedule(store) }
        // The animals still to come have changed: theirs are made ready for offline reading.
        if !ProcessInfo.processInfo.arguments.contains("-FaunaDemo") { OfflineLibrary.prepare(store) }
    }

    private func setReminder(_ on: Bool) {
        store.state.reminderEnabled = on
        Task {
            if on {
                let granted = await Reminders.requestAuthorization()
                notificationsDenied = !granted
            } else {
                notificationsDenied = false
            }
            await Reminders.reschedule(store)
        }
    }
}
