import SwiftUI
import FourTrackCore

/// One row in a list of deleted things: what it is, and what can be done with it.
struct BinRow<Info: View>: View {
    /// For VoiceOver, which can land on a button without passing its row.
    let name: String
    var onRecover: (() -> Void)?
    var onDelete: (() -> Void)?
    @ViewBuilder let info: () -> Info

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            info()
            HStack(spacing: 10) {
                if let onRecover {
                    Button(action: onRecover) {
                        Label("Recover", systemImage: "arrow.uturn.backward")
                            .frame(maxWidth: .infinity)
                    }
                    .glassButton()
                    .accessibilityLabel("Recover \(name)")
                }
                if let onDelete {
                    Button(role: .destructive, action: onDelete) {
                        Label("Delete", systemImage: "trash")
                            .frame(maxWidth: .infinity)
                    }
                    .glassButton()
                    .tint(.red)
                    .accessibilityLabel("Delete \(name)")
                }
            }
            .controlSize(.regular)
            // In a list the symbols would take the list's blue instead.
            .labelStyle(.titleAndIcon)
        }
        .padding(.vertical, 6)
    }
}

/// A project's own bin (3 dots → Deleted Tracks). Tracks dragged to it wait
/// here with their audio until recovered or deleted for good.
struct TrackBinView: View {
    @Bindable var model: ProjectViewModel
    @State private var askingToDelete = false
    /// Kept until the next question, so its title doesn't change as it closes.
    @State private var pendingDelete: DeletedTrack?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if model.project.deletedTracks.isEmpty {
                    ContentUnavailableView(
                        "No Deleted Tracks",
                        systemImage: "trash",
                        description: Text("Press and hold a track to delete it. It waits here until you recover it or delete it for good.")
                    )
                } else {
                    List {
                        ForEach(model.project.deletedTracks.reversed()) { row($0) }
                    }
                    // Neither works while a take is still being saved.
                    .disabled(!model.canEditTracks)
                    .listStyle(.plain)
                }
            }
            .navigationTitle("Deleted Tracks")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert(
                "Delete \(pendingDelete?.track.name ?? "this track") permanently?",
                isPresented: $askingToDelete
            ) {
                Button("Delete", role: .destructive) {
                    if let entry = pendingDelete { model.deleteTrackPermanently(entry.id) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its audio is erased for good, and the space freed, when you leave this project. Until then, Undo brings it back.")
            }
            .alert("Something Went Wrong", isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
    }

    private func row(_ entry: DeletedTrack) -> some View {
        BinRow(name: entry.track.name) {
            model.recoverTrack(entry.id)
        } onDelete: {
            pendingDelete = entry
            askingToDelete = true
        } info: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: entry.track.isDrums ? "square.grid.3x2" : "waveform")
                        .foregroundStyle(.secondary)
                    Text(entry.track.name).font(.headline)
                    Spacer()
                    Text(TimeFormat.duration(entry.track.durationSeconds))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Text("Deleted \(entry.deletedAt, format: .relative(presentation: .named))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
