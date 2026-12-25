import SwiftUI

/// One short line that says what just happened ("Undid Recording",
/// "Guitar muted") and fades by itself.
struct BriefNoteView: View {
    let note: ProjectViewModel.BriefNote

    var body: some View {
        Text(note.text)
    }
}
