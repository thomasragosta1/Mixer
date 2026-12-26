import SwiftUI
import UIKit
import UniformTypeIdentifiers
import FourTrackCore

/// Home screen, Voice Memos style: a list of projects and a big record button
/// that starts a new project recording on Track 1.
struct ProjectsListView: View {
    @State private var model: ProjectsViewModel
    @State private var path: [Route] = []
    @State private var renaming: Project?
    @State private var draftName = ""
    @State private var showingSettings = false
    @State private var namingNewProject = false
    @State private var choosingAudioFile = false
    /// A project that can't be read: tapped, or about to be deleted for good.
    @State private var explaining: UnreadableProject?
    @State private var pendingDelete: UnreadableProject?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// One line of the floating New Project button.
    @ScaledMetric(relativeTo: .headline) private var newProjectLine: CGFloat = 22
    let settings: AppSettings

    enum Route: Hashable {
        case project(UUID, record: Bool)
        case bin
    }

    init(store: ProjectStore, settings: AppSettings) {
        _model = State(wrappedValue: ProjectsViewModel(store: store))
        self.settings = settings
    }

    var body: some View {
        // What can come up while another screen is open sits on the stack
        // itself, not on the list, which isn't on screen then.
        stack
            .sheet(isPresented: $showingSettings, onDismiss: {
                // In case Show Tips Again was just tapped.
                if !model.projects.isEmpty { Hints.shared.request(.renameProject) }
            }) {
                SettingsView(model: nil, settings: settings)
            }
            .fileImporter(isPresented: $choosingAudioFile, allowedContentTypes: [.audio]) { result in
                if case .success(let url) = result { model.chooseDestination(for: url) }
            }
            .sheet(isPresented: Binding(
                get: { model.pendingImport != nil && !model.isImporting },
                set: { if !$0 && !model.isImporting { model.cancelImport() } }
            )) { importSheet }
            .overlay { importingCover }
            .overlay { namingBubble }
            .alert(
                "This Song Is Already in Four-Track",
                isPresented: Binding(get: { model.alreadyHere != nil }, set: { if !$0 { model.alreadyHere = nil } }),
                presenting: model.alreadyHere
            ) { url in
                Button("Import Anyway") { model.chooseDestination(for: url) }
                Button("OK", role: .cancel) { model.dismissAlreadyHere(url) }
            } message: { _ in
                Text("It was exported from this app. To change it or share it again, open its project from the list. Import Anyway adds the finished song as one track.")
            }
            .alert("Something Went Wrong", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
            .onOpenURL { receive($0) }
    }

    private var stack: some View {
        NavigationStack(path: $path) {
            home
                .navigationTitle("All Projects")
                .navigationBarTitleDisplayMode(.large)
                .toolbar { toolbar }
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case let .project(id, record):
                        ProjectScreen(id: id, startRecording: record, list: model)
                    case .bin:
                        BinView(model: model)
                    }
                }
                .onChange(of: path) { _, newPath in
                    if newPath.isEmpty { model.reload() }
                }
                .modifier(UnreadableProjectAlerts(explaining: $explaining, pendingDelete: $pendingDelete) {
                    model.deletePermanently(id: $0.id, name: $0.displayName)
                })
                .alert("Rename Project", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                    TextField("Name", text: $draftName)
                    Button("Cancel", role: .cancel) {}
                    Button("Save") {
                        if let renaming { model.rename(renaming, to: draftName) }
                    }
                }
                .selectsName(whenRenaming: renaming != nil)
        }
    }

    /// A phone held sideways: New Project stands beside the red button, because
    /// floating over the list it would cover most of what's left of it.
    private var isSideways: Bool { verticalSizeClass == .compact }

    private var home: some View {
        VStack(spacing: 0) {
            list
                .overlay(alignment: .bottom) {
                    if !isSideways { newProjectButton.padding(.horizontal, 16).padding(.bottom, 14) }
                }
            HStack(spacing: 24) {
                if isSideways { newProjectButton }
                RecordButton(isRecording: false) { newRecording() }
                    .accessibilityLabel("New recording")
                    .accessibilityHint("Creates a project and starts recording on Track 1")
            }
            .padding(.vertical, 14)
        }
        .background(Color(uiColor: .systemBackground))
        // The keyboard slides over the list and buttons instead of pushing them up.
        // The naming bubble (an overlay) still sits above the keyboard.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .disabled(model.isImporting)
    }

    private var newProjectButton: some View {
        NewProjectButton {
            withAnimation(.easeOut(duration: 0.2)) { namingNewProject = true }
        }
    }

    /// Clears the floating New Project button, which grows with the text size.
    private var newProjectRoom: CGFloat { isSideways ? 8 : newProjectLine + 62 }

    /// The New Project bubble or an import is up: the buttons in the bar
    /// behind it don't react.
    private var isCovered: Bool { namingNewProject || model.isImporting }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button {
                showingSettings = true
            } label: {
                Image(systemName: "gear")
            }
            .accessibilityLabel("Settings")
            .disabled(isCovered)
            Button {
                show(.bin)
            } label: {
                Image(systemName: "trash")
            }
            .accessibilityLabel("Deleted Projects")
            .accessibilityValue(binValue)
            .disabled(isCovered)
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                choosingAudioFile = true
            } label: {
                Image(systemName: "square.and.arrow.down")
            }
            .accessibilityLabel("Import Audio")
            .accessibilityHint("Adds a recording from Files or Voice Memos as a track")
            .disabled(isCovered)
        }
    }

    private var binValue: String {
        switch model.binCount {
        case 0: "Empty"
        case 1: "1 item"
        default: "\(model.binCount) items"
        }
    }

    // MARK: Importing

    @ViewBuilder
    private var importSheet: some View {
        if let url = model.pendingImport {
            ImportDestinationSheet(title: ProjectsViewModel.title(for: url), projects: model.projectsWithRoom) { destination in
                Task {
                    let id = await model.importPending(into: destination)
                    // Something else may have been shared in meanwhile.
                    guard let id, model.pendingImport == nil else { return }
                    show(.project(id, record: false))
                }
            } onCancel: {
                model.cancelImport()
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(.thickMaterial)
        }
    }

    /// Covers the whole screen, so no project can be opened or changed while
    /// a recording is being added to one.
    @ViewBuilder
    private var importingCover: some View {
        if model.isImporting {
            ZStack {
                Color.black.opacity(0.2)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                ProgressView("Importing\u{2026}")
                    .padding(20)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .contentShape(Rectangle())
            .accessibilityAddTraits(.isModal)
            .transition(.opacity)
        }
    }

    /// Voice Memos (or Files) → Share → Four-Track. Whatever is open closes
    /// first (a take that's still running is kept).
    private func receive(_ url: URL) {
        guard url.isFileURL else { return }
        let isClosing = !path.isEmpty || showingSettings || choosingAudioFile || renaming != nil || explaining != nil || pendingDelete != nil
            || model.pendingImport != nil || model.alreadyHere != nil
        model.dropWaiting()
        path = []
        showingSettings = false
        choosingAudioFile = false
        namingNewProject = false
        renaming = nil
        explaining = nil
        pendingDelete = nil
        Task {
            // The question can't come up while another sheet is on its way out.
            if isClosing { try? await Task.sleep(for: .milliseconds(700)) }
            model.receiveShared(url)
        }
    }

    // MARK: Projects

    @ViewBuilder
    private var namingBubble: some View {
        if namingNewProject {
            NewProjectBubble(defaultName: model.nextDefaultName) { name, mode in
                withAnimation(.easeOut(duration: 0.15)) { namingNewProject = false }
                guard let name, let project = model.createProject(named: name, mode: mode) else { return }
                show(.project(project.id, record: false))
            }
            .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .scale(scale: 1.08)))
        }
    }

    /// Opens a screen from the list. A second tap while one is already on its
    /// way in does nothing.
    private func show(_ route: Route) {
        guard path.isEmpty else { return }
        path = [route]
    }

    private func newRecording() {
        guard path.isEmpty, let project = model.createProjectForRecording() else { return }
        show(.project(project.id, record: true))
    }

    private func rename(_ project: Project) {
        draftName = project.name
        renaming = project
    }

    private static let howToStart = "Tap the record button to start a song, or New Project to set one up first. Each project has four tracks: record a part, then layer the next one over it."

    @ViewBuilder
    private var list: some View {
        if model.projects.isEmpty && model.unreadable.isEmpty {
            if isSideways || dynamicTypeSize > .large {
                // Nothing here may depend on the height that's left. The
                // system's empty view below picks its layout by that height,
                // which changes with the large title: with large text the two
                // could go on changing each other, and the app hung when the
                // phone was turned.
                ScrollView {
                    VStack(spacing: 4) {
                        if !isSideways && !dynamicTypeSize.isAccessibilitySize {
                            Image(systemName: "waveform")
                                .font(.system(size: 48))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 12)
                                .accessibilityHidden(true)
                        }
                        Text("No Projects")
                            .font(isSideways ? .headline : .title2.bold())
                        Text(Self.howToStart)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.top, isSideways ? 0 : 16)
                    .padding(.bottom, newProjectRoom)
                }
            } else {
                ContentUnavailableView {
                    Label("No Projects", systemImage: "waveform")
                } description: {
                    Text(Self.howToStart)
                }
                .frame(maxHeight: .infinity)
                .padding(.bottom, 60)
            }
        } else {
            List {
                ForEach(model.projects) { project in
                    ProjectRow(project: project)
                        .listRowInsets(EdgeInsets(top: 9, leading: 20, bottom: 9, trailing: 20))
                        .contentShape(Rectangle())
                        .onTapGesture { show(.project(project.id, record: false)) }
                        .onLongPressGesture {
                            Haptics.hold()
                            Hints.shared.dismiss(.renameProject)
                            rename(project)
                        }
                        // Deleting only moves the project to the bin, so no confirmation here.
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                model.delete(project)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction(named: "Rename") { rename(project) }
                        .accessibilityAction(named: "Delete") { model.delete(project) }
                }
                ForEach(model.unreadable) { project in
                    UnreadableProjectRow(project: project)
                        .listRowInsets(EdgeInsets(top: 9, leading: 20, bottom: 9, trailing: 20))
                        .contentShape(Rectangle())
                        .onTapGesture { explaining = project }
                        // It can't go to the bin, so this asks first.
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button {
                                pendingDelete = project
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            .tint(.red)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction(named: "Delete") { pendingDelete = project }
                }
            }
            .listStyle(.plain)
            .hintBubble([.renameProject])
            .onAppear { Hints.shared.request(.renameProject) }
            .onDisappear { Hints.shared.screenDisappeared([.renameProject]) }
            // Room so the last row can scroll above the floating button.
            .contentMargins(.bottom, newProjectRoom, for: .scrollContent)
        }
    }

}

/// A project's screen. The project is read from disk as it opens.
private struct ProjectScreen: View {
    let id: UUID
    let startRecording: Bool
    let list: ProjectsViewModel
    @State private var opened = OpenedProject()

    var body: some View {
        Group {
            if let project = opened.project(id, from: list) {
                ProjectView(project: project, store: list.store, startRecording: startRecording) { deleted in
                    list.delete(deleted)
                }
            } else {
                ContentUnavailableView(
                    "Couldn't Open This Project",
                    systemImage: "questionmark.folder",
                    description: Text("It may have been deleted on another device. Go back to the list and try again.")
                )
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .onAppear {
            guard !opened.isOnScreen else { return }
            opened.isOnScreen = true
            list.projectScreenOpened(id)
        }
        .onDisappear {
            guard opened.isOnScreen else { return }
            opened.isOnScreen = false
            // Next turn: by then the project's own screen has closed and saved.
            Task { list.projectScreenClosed(id) }
        }
    }

    /// Reads the project once per screen, not every time the view is redrawn.
    @MainActor
    private final class OpenedProject {
        var isOnScreen = false
        private var isRead = false
        private var project: Project?

        func project(_ id: UUID, from list: ProjectsViewModel) -> Project? {
            if !isRead {
                isRead = true
                project = list.projectToOpen(id)
            }
            return project
        }
    }
}

extension UnreadableProject {
    var displayName: String { name ?? "Unnamed Project" }
}

/// A project this version of the app can't read.
struct UnreadableProjectRow: View {
    let project: UnreadableProject

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(project.displayName)
                .font(.headline)
                .lineLimit(1)
            Label("Couldn't open", systemImage: "exclamationmark.triangle")
                .font(.subheadline)
        }
        .foregroundStyle(.secondary)
    }
}

/// What a tap and a delete say about a project that can't be read.
private struct UnreadableProjectAlerts: ViewModifier {
    @Binding var explaining: UnreadableProject?
    @Binding var pendingDelete: UnreadableProject?
    let onDelete: (UnreadableProject) -> Void

    func body(content: Content) -> some View {
        content
            .alert(
                "Couldn't Open \(explaining?.displayName ?? "This Project")",
                isPresented: Binding(get: { explaining != nil }, set: { if !$0 { explaining = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("It was saved by a newer version of Four-Track, or its file is damaged. Its recordings are still on this iPhone. Update Four-Track, then try again.")
            }
            .alert(
                "Delete \(pendingDelete?.displayName ?? "this project") permanently?",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
            ) {
                Button("Delete", role: .destructive) {
                    if let project = pendingDelete { onDelete(project) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("All its tracks will be erased, also on your other devices if you sync with iCloud. This can't be undone.")
            }
    }
}

struct ProjectRow: View {
    let project: Project

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(project.name)
                    .font(.headline)
                    .lineLimit(1)
                if project.mode == .simple {
                    Text("Simple")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color(uiColor: .tertiarySystemFill)))
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Text(Self.dateLabel(project.createdAt))
                Spacer()
                Text(TimeFormat.duration(project.durationSeconds))
                    .monospacedDigit()
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }

    /// Voice Memos style: a time for today, "Yesterday", then the date.
    static func dateLabel(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}

/// Floating "New Project" pill at the bottom of the projects list.
struct NewProjectButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("New Project", systemImage: "plus")
                .font(.headline)
                // The room kept free for the button is for one line of text.
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, 8)
                .frame(minHeight: 36)
        }
        .prominentGlassButton()
        .controlSize(.large)
        .accessibilityHint("Creates an empty project without recording")
    }
}

/// Centered pop-up bubble for naming a new project, styled like an iOS
/// alert. The field starts with the default name fully selected, so typing
/// replaces it and Create keeps it. Calls back with nil on Cancel.
struct NewProjectBubble: View {
    let defaultName: String
    /// Name (nil = cancelled) and the project's mode.
    let onFinish: (String?, ProjectMode) -> Void
    @State private var name: String
    @State private var mode: ProjectMode = .simple
    /// Height of everything in the bubble; it scrolls when there's less room
    /// above the keyboard (landscape, small phones).
    @State private var contentHeight: CGFloat = 270

    init(defaultName: String, onFinish: @escaping (String?, ProjectMode) -> Void) {
        self.defaultName = defaultName
        self.onFinish = onFinish
        _name = State(initialValue: defaultName)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .onTapGesture { onFinish(nil, mode) }
                .accessibilityHidden(true)

            ScrollView {
                VStack(spacing: 0) {
                    choices
                    buttons
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: 300)
            .frame(maxHeight: contentHeight)
            .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
            .glassPanel(cornerRadius: 32)
            .padding(.vertical, 8)
            // The bubble is as wide as an alert: past XXXL the name and the
            // buttons no longer fit.
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
        }
    }

    private var choices: some View {
        VStack(spacing: 12) {
            Text("New Project")
                .font(.headline)
            SelectAllTextField(text: $name, placeholder: defaultName) { create() }
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 36)
                .padding(.horizontal, 8)
                .background(Capsule().fill(Color(uiColor: .tertiarySystemFill)))
            Picker("Mode", selection: $mode) {
                Text("Simple").tag(ProjectMode.simple)
                Text("Full").tag(ProjectMode.full)
            }
            .pickerStyle(.segmented)
            Text(modeDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 16)
    }

    private var modeDescription: String {
        mode == .full
            ? "Everything: drums, mixer and metronome."
            : "Just audio tracks, volume and Clean Up. You can switch to Full later in the project's menu."
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button { onFinish(nil, mode) } label: {
                Text("Cancel").frame(maxWidth: .infinity, minHeight: 30)
            }
            .glassButton()
            Button { create() } label: {
                Text("Create").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 30)
            }
            .prominentGlassButton()
        }
        .controlSize(.large)
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    private func create() {
        onFinish(name.isEmpty ? defaultName : name, mode)
    }
}

/// UITextField that takes focus and selects all its text when shown.
struct SelectAllTextField: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var onSubmit: () -> Void

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.text = text
        field.placeholder = placeholder
        field.accessibilityLabel = "Project name"
        field.font = Self.font(context)
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
        field.autocapitalizationType = .words
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        DispatchQueue.main.async {
            field.becomeFirstResponder()
            field.selectAll(nil)
        }
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        if field.text != text { field.text = text }
        let font = Self.font(context)
        if field.font != font { field.font = font }
    }

    /// Body text at the size the views around it use, limit included.
    private static func font(_ context: Context) -> UIFont {
        let size = UIContentSizeCategory(context.environment.dynamicTypeSize)
        return .preferredFont(forTextStyle: .body, compatibleWith: UITraitCollection(preferredContentSizeCategory: size))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SelectAllTextField
        init(_ parent: SelectAllTextField) { self.parent = parent }

        @objc func changed(_ field: UITextField) {
            parent.text = field.text ?? ""
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.onSubmit()
            return false
        }
    }
}

/// Where a shared or imported recording goes: a new project, or a new track
/// in one that has a lane free.
struct ImportDestinationSheet: View {
    let title: String
    let projects: [Project]
    let onChoose: (Project?) -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        onChoose(nil)
                    } label: {
                        Label("New Project", systemImage: "plus.square.on.square")
                    }
                } footer: {
                    Text("Starts a project called \u{201C}\(title)\u{201D} with this recording on Track 1.")
                }
                if !projects.isEmpty {
                    Section("Add as a New Track To") {
                        ForEach(projects) { project in
                            Button {
                                onChoose(project)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(project.name)
                                        .foregroundStyle(.primary)
                                    Text("\(project.tracks.filter { !$0.isEmpty }.count) of 4 tracks used")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityHint("Adds the recording as a new track")
                        }
                    }
                }
            }
            .navigationTitle("Add \u{201C}\(title)\u{201D}")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
        }
    }
}
