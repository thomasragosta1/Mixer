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
            "Creaturely has no accounts, no ads, no analytics and no tracking. The app sends the developer nothing about what you do in it.",
            "The developer only learns something about you if you write to support, review the app on the App Store, test a beta version, or have chosen in your iPhone's settings to share analytics with app developers. App Store reviews are public; the others are explained below.",
        ]),
        Part(title: "What stays on your iPhone", paragraphs: [
            "The app saves the animals you've met and when, the days you opened it, your quiz results, bookmarks and highlights, and your focus, units and reminder settings. They are kept only on your device and, like any app's data, in your iPhone's backups, which you control.",
            "It also keeps downloaded articles, photos and maps, so you can read offline. Those are left out of backups. Maps are deleted after 30 days, or when you next open the app if that's later.",
        ]),
        Part(title: "Keeping and deleting it", paragraphs: [
            "Apart from the maps, this information stays until you delete it. Reset journal, in Settings, clears the animals you've met, your quiz results and your streak. Bookmarks, highlights, settings and downloads stay.",
            "Deleting the app deletes everything it saved on your iPhone. Copies in your backups last as long as you keep those backups.",
        ]),
        Part(title: "Notifications", paragraphs: [
            "If you turn on the daily reminder, your iPhone schedules it itself. Creaturely has no server and sends no push notifications. You can turn the reminder off at any time in the app or in your iPhone's settings.",
        ]),
        Part(title: "Services the app downloads from", paragraphs: [
            "jsDelivr, a content delivery network, provides the animal library (cdn.jsdelivr.net).",
            "Wikipedia and Wikimedia Commons, run by the Wikimedia Foundation, provide photos and their credits (en.wikipedia.org, commons.wikimedia.org and upload.wikimedia.org).",
            "Apple Maps provides the pictures of where each animal lives.",
            "Like any internet request, a download shows the service your IP address, which file is wanted, and basic details such as the app's name and version, your language and your iOS version. Maps are requested by Apple's own software, which may also tell Apple your iPhone model.",
            "This can show which animal is being loaded. Most photos and maps are loaded in advance. The larger photo you see full screen is downloaded when you open it, and so is any map that isn't saved.",
            "The app adds no name, account or identifier to these requests, and never sends back Wikimedia's cookies. It contains no advertising, analytics or other third-party code.",
            "Each service handles this under its own privacy policy: jsdelivr.com/terms/privacy-policy, foundation.wikimedia.org/wiki/Policy:Privacy_policy and apple.com/legal/privacy.",
            "The app never asks for your location. Maps show where the animal lives, not where you are.",
        ]),
        Part(title: "Links and sharing", paragraphs: [
            "Links to Wikipedia, photo and silhouette pages, licenses and conservation organizations open in your browser, or in that website's own app if you have it. Their own policies apply there. Donations are made on each organization's own website; Creaturely never handles money.",
            "When you share an animal, you choose what to send and to whom. The developer doesn't see it.",
        ]),
        Part(title: "Crash reports and beta testing", paragraphs: [
            "If you've chosen to share analytics with app developers, Apple gives the developer crash reports and usage statistics that don't identify you. They are used to fix and improve the app. You can turn this off in your iPhone's settings, under Privacy & Security, Analytics & Improvements.",
            "If you test a beta version through TestFlight, Apple gives the developer your crash reports, how often you use the beta, and any comments or screenshots you send, with details such as your iPhone model, iOS version, battery level, mobile carrier and time zone. If you were invited by email, the developer also sees your name and email address. If you joined through a public link, you are anonymous unless you add your email address to your feedback.",
            "All of this is used to fix and improve the app. The developer uses GitHub and an AI assistant to help sort the feedback. Testers can't turn this sharing off; to end it, choose Stop Testing in the TestFlight app. To ask for your feedback to be deleted, write to creaturelyapp@gmail.com.",
        ]),
        Part(title: "When you contact support", paragraphs: [
            "If you write to creaturelyapp@gmail.com, the developer receives your email address and whatever you include. Google provides the mailbox. Your message is used only to help you and to fix problems. It stays in that mailbox until it is deleted; to ask for that, write to the same address.",
        ]),
        Part(title: "Children", paragraphs: [
            "Creaturely is suitable for all ages. The app sends the developer no personal information about anyone, including children. What the download services can see is described above.",
        ]),
        Part(title: "This policy's web page", paragraphs: [
            "A copy of this policy is at creaturelyapp.github.io/privacy. GitHub hosts that website and records visitors' IP addresses for security. The pages themselves set no cookies and use no analytics.",
        ]),
        Part(title: "Changes and questions", paragraphs: [
            "If this policy changes, the new version appears on that page and in the next update of the app, with a new date. Questions are welcome at creaturelyapp@gmail.com.",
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
