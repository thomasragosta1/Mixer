import SwiftUI
import FourTrackCore

/// "Export Mix" or "Export Track…"; Developer Mode adds all-tracks export and
/// the format. Results go to the system share sheet.
struct ExportSheet: View {
    @Bindable var model: ProjectViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var choosingTrack = false
    @State private var name = NameDraft()
    @FocusState private var editingName: Bool

    private var isExporting: Bool { model.exportProgress != nil }

    var body: some View {
        NavigationStack {
            List {
                if let progress = model.exportProgress {
                    progressSection(progress)
                } else if choosingTrack {
                    trackSection
                } else {
                    nameSection
                    mixSection
                    tracksSection
                    if model.developerMode { formatSection }
                }
            }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
        }
        // Solid enough that the red record button doesn't glow through the text.
        .presentationBackground(.thickMaterial)
        .interactiveDismissDisabled(isExporting)
        .onAppear { name.load(model.project.name) }
        .onChange(of: model.project.name) { _, new in name.follow(new) }
        .onDisappear { saveName() }
        .onChange(of: editingName) { _, editing in
            if !editing { saveName() }
        }
        .alert("Something Went Wrong", isPresented: Binding(
            get: { model.exportError != nil },
            set: { if !$0 { model.exportError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.exportError ?? "")
        }
        // After the message, if there is one ("Clean Up didn't work on…").
        .sheet(isPresented: Binding(
            get: { !model.exportedURLs.isEmpty && model.exportError == nil },
            set: { presented in
                if !presented {
                    model.exportedURLs = []
                    dismiss()
                }
            }
        )) {
            ShareSheet(items: model.exportedURLs)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            if isExporting {
                Button("Cancel") { model.cancelExport() }
            } else if choosingTrack {
                Button("Back") { choosingTrack = false }
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }
                .disabled(isExporting)
        }
    }

    private func progressSection(_ progress: Double) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.exportStatus ?? "Exporting…").font(.subheadline)
                ProgressView(value: progress)
            }
            .padding(.vertical, 4)
        }
    }

    /// The exported file is named after the project, so this renames it.
    private var nameSection: some View {
        Section {
            LabeledContent("Name") {
                TextField("Project Name", text: $name.text)
                    .multilineTextAlignment(.trailing)
                    .submitLabel(.done)
                    .focused($editingName)
            }
        }
    }

    private var mixSection: some View {
        Section {
            Button {
                start(.mix)
            } label: {
                Label("Export Mix", systemImage: "square.and.arrow.up")
            }
        } footer: {
            if let note = Exporter.mixNote(model.project) {
                Text(note)
            }
        }
    }

    private var tracksSection: some View {
        Section {
            Button {
                saveName()
                choosingTrack = true
            } label: {
                Label("Export Track…", systemImage: "waveform")
            }
            if model.developerMode {
                Button {
                    start(.allTracks)
                } label: {
                    Label("Export All Tracks", systemImage: "square.stack.3d.up")
                }
            }
        } footer: {
            if !model.developerMode { Text("\(formatDescription) For WAV, turn on Developer Mode in Settings.") }
        }
    }

    /// Developer Mode: the same choices as in Settings, where they're needed.
    private var formatSection: some View {
        let settings = Bindable(model.settings)
        return Section {
            Picker("Format", selection: settings.exportFormat) {
                ForEach(ExportOptions.Format.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("Sample Rate", selection: settings.exportSampleRate) {
                Text("44.1 kHz").tag(44_100.0)
                Text("48 kHz").tag(48_000.0)
            }
        } footer: {
            Text(formatDescription)
        }
    }

    private var trackSection: some View {
        Section("Choose a Track") {
            ForEach(model.visibleLanes.map { model.project.tracks[$0] }) { track in
                Button {
                    start(.track(track.index))
                } label: {
                    HStack {
                        Text(track.name)
                        Spacer()
                        // `.secondary` would be a faded accent colour inside a button.
                        Text(track.isEmpty ? "Empty" : TimeFormat.duration(track.durationSeconds))
                            .foregroundStyle(Color(uiColor: .secondaryLabel))
                            .monospacedDigit()
                    }
                }
                .disabled(track.isEmpty)
            }
        }
    }

    private var formatDescription: String {
        let o = model.settings.exportOptions
        let rate = o.sampleRate == 44_100 ? "44.1 kHz" : "48 kHz"
        switch o.format {
        case .aac: return "AAC (.m4a), 256 kbps, \(rate)."
        case .wav: return "WAV, 24-bit, \(rate)."
        }
    }

    private func start(_ kind: ProjectViewModel.ExportKind) {
        saveName()
        model.export(kind)
    }

    /// An empty name isn't a name: the project keeps the one it had.
    private func saveName() {
        if name.isTyped { model.renameProject(to: name.text) }
        name.load(model.project.name)
    }
}

/// What's in the Name field. Until something is typed it follows the project,
/// which another device can rename while the sheet is open: writing back the
/// name it opened with would undo that.
struct NameDraft {
    var text = ""
    private var loaded = ""

    var isTyped: Bool { text != loaded }

    mutating func load(_ name: String) {
        text = name
        loaded = name
    }

    /// The project's name changed.
    mutating func follow(_ name: String) {
        if !isTyped { load(name) }
    }
}
