import SwiftUI

/// Fauna's privacy policy. The App Store needs it inside the app as well as at a web address:
/// after changing the text, run `python3 scripts/privacy_html.py` to rebuild `docs/privacy.html`,
/// the copy to publish at the address given to App Store Connect.
enum PrivacyPolicy {
    static let lastUpdated = "24 December 2026"

    struct Part: Identifiable {
        let title: String
        let paragraphs: [String]
        var id: String { title }
    }

    static let parts: [Part] = [
        Part(title: "In short", paragraphs: [
            "Creaturely collects no personal data. There are no accounts, no ads, no analytics and no tracking, and nothing you do in the app is sent to the developer or anyone else.",
        ]),
        Part(title: "What stays on your iPhone", paragraphs: [
            "Your journal (the animals you've met and when), quiz results, bookmarks, highlights, focus, units and reminder time are saved only in Creaturely's own storage on your device. Like any app's data, they are included in your iPhone's backups, which you control.",
            "Reset journal in Settings clears your progress. Deleting Creaturely deletes everything it saved.",
        ]),
        Part(title: "Reminders", paragraphs: [
            "If you turn on the daily reminder, iOS schedules it on your iPhone. Creaturely has no server and sends no push notifications.",
        ]),
        Part(title: "What Creaturely downloads", paragraphs: [
            "To show new animals, photos and maps, Creaturely downloads them from: jsDelivr (cdn.jsdelivr.net), for the animal library; Wikipedia and Wikimedia Commons (en.wikipedia.org, commons.wikimedia.org, upload.wikimedia.org), for photos and their credits; and Apple Maps, for range maps.",
            "These requests carry no information about you, but like any internet request they reach those services with your device's IP address, which they handle under their own privacy policies. Creaturely never asks for or uses your location: maps show where the animal lives.",
        ]),
        Part(title: "Links and sharing", paragraphs: [
            "Links to Wikipedia, photo pages, licenses and conservation organizations open in your browser, where those websites' own policies apply. Donations go straight to each organization's website; Creaturely never handles money.",
            "When you share an animal, you choose what to send and to whom. Creaturely doesn't see it.",
        ]),
        Part(title: "Crash reports", paragraphs: [
            "If you choose to share analytics with app developers in your iPhone's settings, Apple may pass anonymous crash reports from Creaturely to its developer. You can turn this off at any time in Settings, Privacy & Security, Analytics & Improvements.",
        ]),
        Part(title: "Children", paragraphs: [
            "Creaturely is suitable for all ages and collects no data from anyone, including children.",
        ]),
        Part(title: "Changes and questions", paragraphs: [
            "If this policy changes, the new version appears here with a new date. For questions, use the support link on Creaturely's App Store page.",
        ]),
    ]
}

struct PrivacyPolicyView: View {
    var body: some View {
        List {
            Section {
                Text("Last updated \(PrivacyPolicy.lastUpdated)")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(PrivacyPolicy.parts) { part in
                Section {
                    ForEach(part.paragraphs, id: \.self) { paragraph in
                        WholeWordsText(text: paragraph, style: .subheadline, font: .subheadline)
                    }
                } header: {
                    // Not at the very largest size, where a heading's long word breaks on a 320-point screen.
                    Text(part.title).dynamicTypeSize(...DynamicTypeSize.accessibility4)
                }
            }
        }
        .navigationTitle("Privacy Policy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
