import SwiftUI

/// One short line that says what just happened ("Undid Recording",
/// "Guitar muted") and fades by itself. Touches go through it, and VoiceOver
/// gets it as an announcement (see `ProjectView`) instead of something to find.
struct BriefNoteView: View {
    let note: ProjectViewModel.BriefNote

    var body: some View {
        Text(note.text)
            .font(.footnote.weight(.semibold))
            .multilineTextAlignment(.center)
            .lineLimit(2)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
            .padding(.horizontal, 16)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
