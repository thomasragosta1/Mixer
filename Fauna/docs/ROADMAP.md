# Fauna roadmap

## Done: the library has 365 animals

365 animals across all seven groups and every region, worldwide. Written in the Claude Code session from each animal's Wikipedia article (no API cost), in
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
   repository is public: stop publishing tester feedback in it. Today the `feedback` job in
   `.github/workflows/fauna.yml` prints every comment (with device and iOS version) into its public log and
   commits comments and screenshots to `Fauna/docs/feedback`; `fauna-feedback.yml` prints comments and
   screenshots into its public log and uploads them, with crash logs, as the downloadable `fauna-feedback`
   artifact. That is only the owner's feedback now; with a public link it would be strangers'. Remove the
   whole `feedback` job and `fauna-feedback.yml` (or limit both to the internal group's feedback) before
   the link goes out.
5. Submit to the App Store, after the owner approves.
6. As soon as version 1.0 is approved, raise `MARKETING_VERSION` to 1.0.1 (or 1.1) in the Fauna target's
   Debug and Release settings (`Fauna.xcodeproj/project.pbxproj`). Apple refuses new uploads for an
   approved version number, so until then every TestFlight upload from CI fails. Repeat after each
   approved version. Not before approval: a rejected 1.0 would otherwise have to be resubmitted as 1.0.1.
