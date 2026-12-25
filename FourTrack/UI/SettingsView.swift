import SwiftUI
import FourTrackCore

/// App settings. Developer Mode lives here, off by default.
struct SettingsView: View {
    /// Present when opened from a project, for latency tools that need the engine.
    var model: ProjectViewModel?
    @Bindable var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var calibrationResult: String?
    @State private var tipsReset = false

    /// The clicks are playing and being listened for: leaving now would let a
    /// take start in the middle of it.
    private var isCalibrating: Bool { model?.isCalibrating == true }

    /// The reason sync stopped stays readable, even when that switched it off.
    private var showsSyncStatus: Bool {
        if case .failed = CloudSync.shared.status { return true }
        return settings.iCloudSync
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Developer Mode", isOn: $settings.developerMode)
                } footer: {
                    Text("Shows detailed compressor, EQ and reverb controls, level meters, latency tools and more export options. Turning it off hides them but keeps your values.")
                }

                if CloudSync.isAvailable {
                Section {
                    Toggle("Sync with iCloud", isOn: $settings.iCloudSync)
                    if showsSyncStatus {
                        LabeledContent("Status") {
                            Text(CloudSync.shared.status.text)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                } header: {
                    Text("iCloud")
                } footer: {
                    Text("Keeps your projects on all your devices signed in to the same Apple Account. They're stored in your own iCloud, which only you can see, and count toward your iCloud storage. Turning sync off keeps everything on this iPhone.")
                }
                }

                Section {
                    Toggle("Keep Playback Out of Recordings", isOn: $settings.speakerEchoCancellation)
                } header: {
                    Text("Recording Without Headphones")
                } footer: {
                    Text("When you record through the iPhone speaker while other tracks or the click play, they're removed from the microphone so only your new part is recorded. It's made for voices and can color instruments like piano; turn it off (or use headphones) for the most natural sound. Takes with nothing playing always use the plain microphone.")
                }

                if settings.developerMode {
                    latencySection
                    exportSection
                    Section {
                        Toggle("Warmth", isOn: $settings.warmthEnabled)
                    } header: {
                        Text("Experimental")
                    } footer: {
                        Text("Adds a Warmth slider to each track in Mixing.")
                    }
                }

                Section {
                    showTipsButton
                    NavigationLink("Privacy Policy") { PrivacyPolicyView() }
                    NavigationLink("Acknowledgements") { AcknowledgementsView() }
                    LabeledContent("Version", value: Bundle.main.appVersion)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(isCalibrating)
                }
            }
        }
        .interactiveDismissDisabled(isCalibrating)
    }

    /// Nothing else on screen changes, so the button itself says it worked.
    private var showTipsButton: some View {
        Button {
            Hints.shared.resetAll()
            settings.resetFirstTimes()
            tipsReset = true
        } label: {
            if tipsReset {
                Label("Tips Will Show Again", systemImage: "checkmark")
            } else {
                Text("Show Tips Again")
            }
        }
        .disabled(tipsReset)
    }

    private var latencySection: some View {
        let route = model?.currentRoute ?? AudioSessionManager.shared.currentRoute
        let manual = Binding(
            get: { settings.latency.manualOffsetMs[route] ?? 0 },
            set: { settings.latency.manualOffsetMs[route] = ($0 * 2).rounded() / 2 }
        )
        return Section {
            LabeledContent("Route", value: route.displayName)
            if let measured = settings.latency.measured[route] {
                LabeledContent("Calibrated", value: String(format: "%.1f ms", measured * 1000))
            } else if let model {
                LabeledContent("Estimated", value: String(format: "%.1f ms", model.estimatedLatencyMs))
            }
            ParamSlider(
                title: "Manual offset",
                value: manual.wrappedValue,
                range: LatencySettings.manualRangeMs,
                centered: true,
                format: { String(format: "%+.1f ms", $0) },
                resetValue: 0
            ) { manual.wrappedValue = $0 }
            if let model {
                Button {
                    Task { calibrationResult = await model.calibrateLatency() }
                } label: {
                    HStack {
                        Text("Calibrate")
                        if model.isCalibrating {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(model.isCalibrating || model.isRecording)
            }
            if let calibrationResult {
                Text(calibrationResult).font(.footnote).foregroundStyle(.secondary)
            }
            if settings.latency.measured[route] != nil {
                Button("Clear Calibration", role: .destructive) {
                    settings.latency.measured[route] = nil
                }
            }
        } header: {
            Text("Recording Latency")
        } footer: {
            Text("Calibrate plays a few clicks and listens for them. On the speaker it just works; with headphones, hold an earbud next to the microphone. Positive offsets move new takes earlier.")
        }
    }

    private var exportSection: some View {
        Section("Export") {
            Picker("Format", selection: $settings.exportFormat) {
                ForEach(ExportOptions.Format.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("Sample Rate", selection: $settings.exportSampleRate) {
                Text("44.1 kHz").tag(44_100.0)
                Text("48 kHz").tag(48_000.0)
            }
        }
    }
}

struct AcknowledgementsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Drum Samples").font(.headline)
                Text(Acknowledgements.samples)
                    .font(.footnote)
                Text("RNNoise").font(.headline)
                Text(Acknowledgements.rnnoise)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            }
            .padding()
        }
        .navigationTitle("Acknowledgements")
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension Bundle {
    var appVersion: String {
        let version = infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }
}
