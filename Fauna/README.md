# Creaturely

One remarkable animal, every day. A native SwiftUI iPhone app that turns Wikipedia into a four-minute read, sends a daily notification naming the next animal, and makes you prove you read today's before you get another. Its working name was Fauna, and the project, targets, folders and workflows still use it.

![Screens](docs/screenshots/contact-sheet.jpg)

## What it does

- **Today.** The lead photo shown whole (tap for a zoomable full-screen view), then a condensed article: tagline and lede, four quick facts, where it lives (with a satellite map), body and senses, how it lives, family life, what makes it remarkable, a "Did you know?" card, its IUCN Red List status on a seven-step scale, people and the animal, and its relatives and origins.
- **Earn the next one.** At the end of the article, "Take the quiz" opens a full-screen quiz of up to three multiple-choice questions. Every answer has to be right. A miss explains the answer and offers "Read it again" or "Try again" (questions and choices reshuffle). Pass, and choose to meet the next animal now or save it, blurred, for tomorrow (unlock it early with two taps).
- **Focus.** Narrow the daily animal by kind (mammals, birds, reptiles, amphibians, fish, insects & bugs, sea invertebrates) and place (11 regions, including Eastern North America, so "bugs in eastern Canada" is two taps). When your focus runs dry, the app says so and picks from anywhere.
- **Daily notification.** "Meet the Okapi: the forest giraffe with zebra legs. 4-minute read." at the time you choose. The next 30 days are scheduled: tomorrow's names its animal, later days use a general reminder, and the schedule is rebuilt whenever the queue changes.
- **Units.** Automatic (follows the iPhone's Measurement System), Metric or Imperial. Content is written in metric and converted on the fly, including article text and quiz answers.
- **Help.** Each animal links to one or two real organizations working on it (Xerces Society, Red Panda Network, Snow Leopard Trust, Polar Bears International, and others). Links open the charity's own site in Safari; the app never handles money.
- **Journal.** Animals you've met as photo cards with a seal for passed quizzes, your streak, and blurred, locked tiles for everything still out there.

## Content updates and offline reading

- **The library is two JSON files**, `Fauna/Resources/animals.json` and `photos.json`. They're bundled in the app, and the app also checks for newer copies of the same files in this public repository every few hours (`Services/ContentSync.swift`). Downloads are conditional (ETag), validated before use (a truncated or broken file is ignored), and saved to Application Support. So publishing new animals is just pushing an updated `animals.json`; no App Store update needed. A plain file beats a hosted database here: the content is read-only, about three megabytes at 411 animals, and needs no server, accounts or cost.
- **Offline:** every animal's text is always on the device. Photos and range maps need the network, so `Services/OfflineLibrary.swift` keeps the next 40 animals the reader is likely to meet (today's, then the daily queue, then the rest of their focus) ready with card and hero photos saved to disk. That keeps at least 30 unmet animals readable offline with photos. Maps are fetched ahead for the first 7 only. Any saved map is used for 30 days at most, then deleted when the app next runs, because Apple's terms allow map data to be stored only temporarily. Settings (the gear in the Journal) shows how many are ready, under About Creaturely.
- Content is served by jsDelivr from this repository's `library` branch.

## Run it

1. Open `Fauna/Fauna.xcodeproj` in Xcode 16 or later (the project uses folder-synced groups, so new files in `Fauna/Fauna/` are picked up automatically).
2. Pick your team under **Signing & Capabilities** and change the bundle ID (placeholder: `com.fauna.daily`).
3. Run on an iPhone or simulator (iOS 17+). Photos need a network connection the first time; upcoming animals' photos are saved for offline reading.

Launch arguments for demos and screenshots: `-FaunaDemo` (sample history), `-FaunaTab journal|bookmarks|settings`, `-FaunaActions` (the article's menu open), `-FaunaQuiz`, `-FaunaScrollTo facts|didYouKnow|help|unlock`, `-FaunaOnboarding`.

CI (`.github/workflows/fauna.yml`) validates the content, checks every Wikipedia title still has a photo, builds for the simulator, and commits fresh screenshots to `Fauna/docs/screenshots/`.

## Layout

```
Fauna/
  App/          FaunaApp (entry, root, tabs)
  Model/        Animal and its taxonomy (groups, regions, IUCN status)
  Store/        AppStore: daily rollover, queue, unlocks, journal, streak, JSON persistence
  Services/     WikiImages (Wikipedia REST → Wikimedia thumbnails, cached), Reminders (notifications)
  Views/        Today (article), Quiz, Journal, Focus, Onboarding, Components (theme, chips, map, scale)
  Resources/    animals.json (411 animals, ~4-minute articles, 1,233 questions), assets, privacy manifest
scripts/        validate_content.py, add_animals.py, draft_animals.py (drafts new entries from Wikipedia for human review, run by fauna-draft.yml), make_icon.py, merge_longreads.py (+ longreads/: the longer sections as first written)
```

## Decisions I made without asking

- **Name:** Fauna. **Platform:** iOS 17+, iPhone, SwiftUI, no third-party code, no backend, no accounts, no analytics.
- **Look:** serif headlines and reading text with SF for interface labels, iOS system colors, flat fills (no gradients beyond photo scrims), and one calm green. The icon is an amber animal eye with a slit pupil, with dark and tinted variants (`scripts/make_icon.py`).
- **Content is bundled, photos are live.** Wikipedia articles are condensed by hand into `animals.json` (about 830 words each, plus facts, questions, and charities), because generating readable summaries and fair quiz questions on-device isn't reliable. Lead photos come from the Wikipedia REST API at a standard Wikimedia width and are cached on disk. Adding an animal is a JSON edit; `scripts/validate_content.py` checks it.
- **The quiz requires all answers right**, since the point is proving you read it. Retries are unlimited and reshuffled. Questions are written to be answerable from the article alone.
- **One daily animal, unlimited bonus animals** as long as you keep passing quizzes. Bonus animals come from the same queue, so the notification schedule is rebuilt after each unlock.
- **"Day" is the device's local calendar day.** The app rolls over at midnight, on launch, and when it returns to the foreground.
- **Donations open in Safari** rather than in-app, to stay clearly inside App Store rules for charitable giving.
- **Licensing:** article text is adapted from Wikipedia under CC BY-SA 4.0 and is shared under the same license (credited at the end of every article, with the license linked). Photos are used only if they're freely licensed files on Wikimedia Commons; each shows its author and license on the photo, in the full-screen viewer and under Settings > Sources & Licenses. Wikipedia 'fair use' lead images are skipped in favour of the article's next Commons photo. Maps are credited to Apple.

## Next steps

- A home-screen widget showing today's animal.
- More animals (the format is designed for hundreds), especially fish, insects and regional sets like the Great Lakes or the Maritimes.
