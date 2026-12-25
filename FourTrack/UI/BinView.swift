import SwiftUI
import FourTrackCore

/// Deleted Projects. They stay here, playable data intact, until they're
/// recovered or permanently deleted. Permanent deletes are the only ones
/// that ask for confirmation. What iCloud sync replaced on this iPhone can be
/// recovered here too.
struct BinView: View {
    @Bindable var model: ProjectsViewModel
    @State private var askingToDelete = false
    /// Kept until the next question, so its title doesn't change as it closes.
    @State private var pendingDelete: (name: String, delete: () -> Void)?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if model.binCount == 0 {
                ContentUnavailableView(
                    "No Deleted Projects",
                    systemImage: "trash",
                    description: Text("Deleted projects stay here until you delete them for good.\n\nLooking for a track? Open its project, then tap the menu and Deleted Tracks.")
                )
            } else {
                List {
                    projects
                    unreadable
                    replaced
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle("Deleted Projects")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Delete \(pendingDelete?.name ?? "this project") permanently?",
            isPresented: $askingToDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Permanently", role: .destructive) {
                pendingDelete?.delete()
                closeIfEmpty()
            }
        } message: {
            Text("All its tracks will be erased. This can't be undone.")
        }
        // Copies sync made while the list was on screen, or cleared by now.
        .onAppear { model.reload() }
    }

    private var projects: some View {
        ForEach(model.binned) { project in
            BinRow(name: project.name) {
                model.recover(project)
                closeIfEmpty()
            } onDelete: {
                askToDelete(project.name) { model.deletePermanently(id: project.id, name: project.name) }
            } info: {
                VStack(alignment: .leading, spacing: 4) {
                    ProjectRow(project: project)
                    if let deletedAt = project.deletedAt {
                        Text("Deleted \(deletedAt, format: .relative(presentation: .named))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// Deleted projects this version can't read. Recovering would mean
    /// rewriting a file it doesn't understand, so they can only be deleted.
    private var unreadable: some View {
        ForEach(model.unreadableInBin) { project in
            BinRow(name: project.displayName, onDelete: {
                askToDelete(project.displayName) { model.deletePermanently(id: project.id, name: project.displayName) }
            }, info: {
                UnreadableProjectRow(project: project)
            })
        }
    }

    @ViewBuilder
    private var replaced: some View {
        if !model.safetyCopies.isEmpty {
            Section {
                ForEach(model.safetyCopies) { copy in
                    BinRow(name: copy.projectName, onRecover: {
                        // It's a project of its own now: show it in the list.
                        if model.recover(copy) { dismiss() }
                    }, onDelete: {
                        askToDelete("this copy of \(copy.projectName)") { model.deletePermanently(copy) }
                    }, info: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(copy.projectName)
                                .font(.headline)
                                .lineLimit(1)
                            Text("Replaced by iCloud, \(copy.date, format: .relative(presentation: .named))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    })
                }
            } footer: {
                Text("What iCloud sync replaced or removed on this iPhone is kept for up to 30 days. Recover brings it back as a new project.")
            }
        }
    }

    private func askToDelete(_ name: String, delete: @escaping () -> Void) {
        pendingDelete = (name, delete)
        askingToDelete = true
    }

    private func closeIfEmpty() {
        if model.binCount == 0 { dismiss() }
    }
}
