# Fauna roadmap

## Done: the library has 411 animals

411 animals across all seven groups and every region, worldwide. Written in the Claude Code session from each animal's Wikipedia article (no API cost), in
batches, using `scripts/plan/plan.json` (species chosen and checked by `scripts/plan/verify.py`).
Each batch: write `scripts/new_animals/batch_NN.json`, run `scripts/add_animals.py BATCH.json` and
`scripts/validate_content.py`, push. Phones pick new animals up via ContentSync.

## Next: release to everyone

1. Serve content through a free CDN (jsDelivr) from a stable branch, not the working branch.
2. Host the privacy policy (Fauna collects no personal data). Written: it is in the app (Settings › About ›
   Privacy Policy) and as `docs/privacy.html`, which `scripts/privacy_html.py` regenerates from the app's text
   (CI fails if the two differ). Still to do: publish `docs/privacy.html` at a public URL (for example GitHub
   Pages) and paste that URL into App Store Connect. jsDelivr serves HTML as plain text, so it is not suitable.
3. Prepare the App Store listing: description, keywords, Education category, age rating, screenshots.
4. Public TestFlight link (up to 10,000 people; Apple beta review, usually a day). First, since this
   repository is public: stop publishing tester feedback in it. The build workflow no longer fetches or
   commits feedback (removed on 23 December 2026). Still to do: `fauna-feedback.yml` prints comments and
   screenshots into its public log and uploads them, with crash logs, as the downloadable `fauna-feedback`
   artifact, and earlier comments and 13 screenshots are still in `Fauna/docs/feedback`. That is only the
   owner's feedback now; with a public link it would be strangers'. Remove `fauna-feedback.yml` (or limit it
   to the internal group's feedback) and the files in `Fauna/docs/feedback` before the link goes out.
5. Submit to the App Store, after the owner approves.
6. As soon as version 1.0 is approved, raise `MARKETING_VERSION` to 1.0.1 (or 1.1) in the Fauna target's
   Debug and Release settings (`Fauna.xcodeproj/project.pbxproj`). Apple refuses new uploads for an
   approved version number, so until then every TestFlight upload from CI fails. Repeat after each
   approved version. Not before approval: a rejected 1.0 would otherwise have to be resubmitted as 1.0.1.

Deadline to keep in mind: from April 2027 Apple only accepts uploads built with the iOS 27 SDK (Xcode 27 or
later), as its warning on build 100 says (code 90725). The workflows build with Xcode 26.3 on `macos-15`.
Before then, move `fauna.yml` and `fauna-tests.yml` to a runner that has Xcode 27 (their "Select Xcode"
steps already prefer it), then look the whole app over: a new SDK can change how standard controls look.
