# App Store listing

Paste these into App Store Connect → your app → the version page (and App Information / App Privacy / Age Rating). Character limits are noted; everything below fits. Do the steps under [Before the release](#before-the-release) first.

## App Information

| Field | Value |
|---|---|
| Name (30) | Four-Track (if taken: **Four-Track Recorder**) |
| Subtitle (30) | Four tracks. Record in layers. |
| Primary category | Music |
| Secondary category | (none) |
| Privacy Policy URL | https://thomasragosta1.github.io/mixer/privacy.html |
| Support URL | https://thomasragosta1.github.io/mixer/ |
| Marketing URL | (leave empty) |
| Copyright | 2026 Thomas Ragosta |

## Promotional text (170, can change any time without review)

Record a guitar part, sing over it, add drums with your fingers, and send the mix to a friend. Four tracks, a few faders, nothing to learn.

## Description (4000)

Four-Track is a multitrack recorder that feels like Voice Memos. Press record, play your part, then layer the next one over it. That's the whole idea.

RECORD IN LAYERS
• Four tracks per song. Record a guitar part, then sing over it while it plays back.
• Scrub to any point and record over just that section. Everything before and after stays put.
• Hear every other track while you record, so new parts land in time.
• Live waveforms, a shared playhead, and auto-save. No save dialogs, ever.

SOUNDS GOOD WITHOUT TRYING
• Clean Up takes room noise and harshness out of phone-mic takes with one switch.
• Speaker playback is kept out of your recording when you're not wearing headphones.
• Every control is a slider tuned so any position sounds right. No knobs, no menus of plug-ins.

SIMPLE OR FULL
• Simple Mode: tracks, a volume bar on each, Clean Up, export. Done.
• Full Mode adds a mixer with EQ, compression and reverb per track, mute and solo, a metronome with count-in, and pinch-to-zoom waveforms.

DRUMS UNDER YOUR FINGERS
• Turn a track into drum pads: studio kit, 808 or hand percussion.
• Play them live over your song, then tidy the timing with quantize and swing.
• Hold a pad to tweak its sound.

BRING IN VOICE MEMOS
• Share a recording from Voice Memos or Files straight to Four-Track and start a new song from it, or add it as a track to one you're working on.

SHARE THE RESULT
• Export the full mix or a single track as a high-quality AAC file and send it anywhere.
• Play and pause from the lock screen.

ON ALL YOUR DEVICES
• Turn on iCloud sync and your songs follow you to your other iPhone, stored in your own iCloud.

PRIVATE BY DESIGN
• No account, no ads, no tracking, no data collected. Your songs live on your device and, if you choose, in your own iCloud, never on our servers.

## Keywords (100, comma-separated, no spaces after commas)

multitrack,recorder,overdub,songwriting,demo,4 track,guitar,vocal,drum pads,metronome,layers

## What's New (first release)

First release.

## Screenshots

- Required: **6.9-inch iPhone** (1320 × 2868 or 1290 × 2796). App Store Connect scales these down for smaller iPhones, so one set is enough. iPad isn't needed (the app is iPhone-only).
- Captured automatically: Actions → **Screenshots** → Run workflow. It runs the app on a 6.9-inch simulator with demo projects (synthesized audio, not your real projects) and commits the images to `docs/screenshots/`:
  1. `01-projects.png` – the projects list
  2. `02-tracks.png` – a song with three tracks and the metronome
  3. `03-mixing.png` – the mixer
  4. `04-drums.png` – drum pads
  5. `05-simple.png` – a Simple Mode song
  6. `06-export.png` – export
- Suggested order on the store: 02, 04, 03, 05, 01, 06 (lead with the recording screen).

## App Privacy (the "nutrition label")

- "Do you or your third-party partners collect data from this app?" → **No, we do not collect data from this app.**
- Result shown on the store: **Data Not Collected**.
- Matches `FourTrack/Resources/PrivacyInfo.xcprivacy` (no tracking, no collected data types).
- iCloud sync doesn't change this: projects go to the person's own iCloud private database (CloudKit), which the developer can't access, so Apple doesn't count it as data collection. Neither do the safety copies sync keeps for 30 days: they stay on the device.

## Age Rating

Answer the questionnaire as follows. The result is **4+**.

| Question | Answer |
|---|---|
| Parental controls | No |
| Age assurance | No |
| Unrestricted web access | No |
| User-generated content (shared with other users in the app) | No |
| Messaging and chat | No |
| Advertising | No |
| Cartoon or fantasy violence | None |
| Realistic violence | None |
| Prolonged graphic or sadistic realistic violence | None |
| Profanity or crude humor | None |
| Mature or suggestive themes | None |
| Horror or fear themes | None |
| Medical or treatment information | None |
| Alcohol, tobacco or drug use or references | None |
| Sexual content or nudity | None |
| Graphic sexual content and nudity | None |
| Gambling (simulated) | None |
| Gambling (real money) | No |
| Contests | None |
| Loot boxes | No |
| Health or wellness topics | No |
| Guns or other weapons | None |

Why no user-generated content: what people record stays on their device, and exporting goes through the iOS share sheet to apps they choose; nobody sees anyone else's content inside Four-Track.

## Export compliance

Already answered in the build (`ITSAppUsesNonExemptEncryption = NO`): the app uses no encryption beyond what iOS provides.

## Review notes (App Review Information → Notes)

No account or login is needed. To try it: tap the red record button on the projects list, play or sing for a few seconds, tap stop, then tap "+" (Add Track 2) and record a second part while the first plays. Export is in the ⋯ menu. Drum pads: tap New Project on the projects list, choose Full, then "+" → Drum Track. The microphone is used only to record. It can stay on while a new take is saved and played back, and for up to 30 seconds after everything stops, so the next take starts at once; nothing is stored then.

## Before the release

Only the account owner can do these.

### iCloud, before the release

The store build must use CloudKit's Production environment, and record types are never created there by themselves.

1. See which environment the uploaded build uses: open the latest **iOS** run on GitHub and read the notice "iCloud environment of the exported app".
2. On a phone, run the app from Xcode (this uses Development), turn on Settings → Sync with iCloud, and record something. That creates the record types in Development.
3. Open the [CloudKit Console](https://icloud.developer.apple.com) → `iCloud.<bundle ID>` → Development → Schema → Record Types. Check that both are there with these fields:
   - `Project`: `json` (Asset), `files` (List of String), `updatedAt` (Date/Time)
   - `AudioFile`: `audio` (Asset), `codec` (String), `project` (String)
4. Choose **Deploy Schema Changes…** and deploy to Production. Do this again whenever a record type gets a new field.
5. If the notice in step 1 said Development, change `com.apple.developer.icloud-container-environment` in `FourTrack/Resources/FourTrack.entitlements` to `Production` before building the release.
6. Install the TestFlight build on two phones with the same Apple Account, turn sync on, record a new song on one, and check that it opens and plays on the other. Use a new song: ones that a Development build already synced may not be sent again.

### Public or private repository

The support page, the privacy policy page and GitHub Issues (the contact route) only work for other people while they are public. Pick one:

- **Keep this repository public.** Nothing to change.
- **Make it private.** First create a small public repository with the files in `docs/` and turn on Pages there. Then change the two URLs above, the Issues links in `docs/index.html` and the Contact section of `FourTrack/UI/PrivacyPolicyView.swift`, and run `python3 scripts/privacy_html.py`.

Either way, open both URLs and the Issues page in a private browser window before submitting.

### Old workflow logs

Runs of **iOS** and **TestFlight crash reports** from before December 25, 2026 logged account details that the workflows no longer print. Delete them: Actions → pick the workflow → open a run → ⋯ → **Delete all logs** (or delete the run). Or, for each workflow, with the GitHub command line:

```sh
gh run list --workflow crash-logs.yml --created "<2026-12-25" --limit 500 --json databaseId -q '.[].databaseId' | xargs -n1 gh run delete
gh run list --workflow ios.yml --created "<2026-12-25" --limit 500 --json databaseId -q '.[].databaseId' | xargs -n1 gh run delete
```

### Xcode 27, before April 2027

From April 2027 Apple only accepts apps built with the iOS 27 SDK. The workflows run on GitHub's `macos-26` runner, which stays on Xcode 26; Xcode 27 is on the `xcode-27` runner. Try it with Actions → **iOS** → Run workflow → runner `xcode-27`. When it passes, change the default in `ios.yml` (both places), `screenshots.yml` and `ux-audit.yml`.
