import SwiftUI
import LinkPresentation

/// The system share sheet, shown over whatever is on screen. Unlike a ShareLink it doesn't belong
/// to the button that opened it, so that button can go away (as the article's actions do once
/// one is chosen) without taking the sheet with it.
enum ShareSheet {
    /// Shares a link with a line of text ahead of it, and a subject for mail.
    @MainActor
    static func present(url: URL, subject: String, message: String) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        guard let root = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController else { return }
        // Shown from the top of whatever is already presented, or it wouldn't show at all.
        var top = root
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let sheet = UIActivityViewController(activityItems: [message, SharedLink(url: url, subject: subject)],
                                             applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.view
        top.present(sheet, animated: true)
    }

    /// Closes the share sheet if it's on top, for a tapped reminder. Left open once a mail or
    /// message is being written from it, so nothing typed is lost. Closed without animation so
    /// it's gone before SwiftUI closes anything underneath.
    @MainActor
    static func dismiss() {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for window in scene.windows {
                guard var top = window.rootViewController else { continue }
                while let next = top.presentedViewController { top = next }
                if top is UIActivityViewController, !top.isBeingDismissed {
                    top.dismiss(animated: false)
                }
            }
        }
    }
}

/// The link being shared, which also gives mail its subject.
private final class SharedLink: NSObject, UIActivityItemSource {
    let url: URL
    let subject: String

    init(url: URL, subject: String) {
        self.url = url
        self.subject = subject
    }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { url }

    func activityViewController(_ controller: UIActivityViewController,
                                itemForActivityType type: UIActivity.ActivityType?) -> Any? { url }

    func activityViewController(_ controller: UIActivityViewController,
                                subjectForActivityType type: UIActivity.ActivityType?) -> String { subject }

    /// The sheet's header: the animal's name over the link, whichever item comes first.
    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
        let metadata = LPLinkMetadata()
        metadata.originalURL = url
        metadata.url = url
        metadata.title = subject
        return metadata
    }
}
