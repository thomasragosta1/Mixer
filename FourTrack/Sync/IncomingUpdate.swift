import Foundation
import FourTrackCore

/// What sync needs to know about, and tell, the screen a project is open on.
@MainActor
protocol OpenProjectSyncDelegate: AnyObject {
    /// Nothing has been edited since the project was opened, and nothing is
    /// recording, saving, cleaning or playing: a newer version from another
    /// device can replace what's on screen.
    var canAcceptRemoteUpdate: Bool { get }
    /// The project's files on disk were just replaced: reload them.
    func remoteUpdateApplied()
    /// A newer version from another device is waiting, but this one has edits.
    func remoteUpdateWaiting()
}

/// A copy sync made before it replaced or removed something, kept for 30 days.
struct SafetyCopy: Identifiable, Equatable {
    /// Path of the copy below the SyncBackups folder.
    let id: String
    let projectID: UUID
    let projectName: String
    let date: Date
}
