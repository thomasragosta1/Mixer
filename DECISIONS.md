# Decisions

Choices made where `CLAUDE.md` left room, or where the spec offered options. Each one picks the simplest option that keeps the Voice Memos feel.

## Open decisions from §13 (defaults taken, owner to confirm)

| Question | Default shipped | Where to change |
|---|---|---|
| Live cleanup at launch? | **Post-record polish only.** | `CleanupPipeline` is offline-only. |
| Minimum iPhone / iOS | **iOS 17.0**, iPhone only, portrait. No API needed iOS 18. | `project.yml` → `deploymentTarget`, `TARGETED_DEVICE_FAMILY` |
| Warmth in v1? | **First update.** The code ships behind a flag (Settings → Developer Mode → Experimental → Warmth), off by default. | `AppSettings.warmthEnabled` |
| App name and icon | Display name **"Four-Track"**, placeholder icon (four waveform lanes + red playhead). | `project.yml` → `CFBundleDisplayName`; `FourTrack/Resources/Assets.xcassets/AppIcon.appiconset` |
| Bundle ID / team | Placeholder `com.fourtrack.app`, no team. | `project.yml` → `PRODUCT_BUNDLE_IDENTIFIER`, `DEVELOPMENT_TEAM` |

## Architecture

- **Two layers.** `Packages/FourTrackCore` is a Swift package with no AVFoundation or SwiftUI imports: data model, JSON project store, CAF reader/writer, splicer, macro curves, waveform peaks, latency math, click synthesis and the Cleanup DSP. It builds and tests on Linux and macOS. The iOS app (`FourTrack/`) holds everything that touches AVFoundation or SwiftUI. Spec file names were kept; some files from §9 live in the package (`MacroCurves`, `Splicer`, `PeakGenerator`, `DeEsser`, `CleanupProcessor`, models).
- **Persistence: Codable JSON, not SwiftData.** One `project.json` per project folder next to its audio. It's simpler, testable without a simulator, and atomic writes come free (`Data.write(options: .atomic)`). Dates are stored as seconds since 1970.
- **Track audio: hand-written CAF writer/reader** (48 kHz mono Float32 little-endian, which AVAudioFile reads natively). Owning the bytes makes the splice path, the part that must never corrupt a take, fully unit-testable. The scratch recording is written with data-chunk size `-1` until finished, so a file cut off by a crash still reads.
- **Effects run in stereo.** Files and players are mono (as specified); the per-track sub-mixer upmixes to stereo before the EQ so the reverb has width. Tracks stay centered and pan isn't exposed.
- **Master peak limiter.** Every track feeds `master mixer → Apple PeakLimiter → main mixer`. This is what guarantees "no clipping at any macro position" even with four tracks at +6 dB and maximum compressor makeup. The bounce goes through the same limiter.
- **Microphone enabled lazily.** The input node is only touched on the first recording, so opening and playing a project never turns on the mic indicator.

## Drum tracks (owner request)

- **A track is either Audio or Drums.** The + under the lanes offers "Audio Track" or "Drum Track". A drum lane shows its kit in a pill under M/S (tap it to change); Cleanup doesn't apply to drums.
- **Three kits, eight pads each, each with its own pad colours:**
  - **Studio has two sounds, switched with a "Tight | Roomy" toggle under the kit picker (owner request).**
    - **Tight** (default for new drum tracks): *DRSKit* by the DrumGizmo team and Jes Eiler of DRSDrums, **CC BY 4.0** (commercial use allowed with credit; the credit, license link and list of changes are in Settings → Acknowledgements, and the license ships next to the samples). Built only from the close mics (kick in/out, snare top and bottom, hi-hat, ride and tom mics) with a little overhead for the cymbals, no ambience mics. Every mic is time- and polarity-aligned to the close mic before mixing (no flam or phasing), the kick takes the "beater stays on the head" articulation, and a short decay envelope damps the rings. Snare gets +4 dB above 3.5 kHz (the DRSKit snare is warm). Result vs Roomy: snare dies away 40 dB in about 130 ms instead of 330 ms, hats and high tom roughly half as long, cymbals about 1.3 s instead of 3.4 s. `DrumKit.studioTight`, folder `Drums/studio-tight`.
    - **Roomy**: the earlier kit, below. Its raw value stays `studio`, so existing tracks keep their sound.
    - Picking Studio from another kit starts on Tight; switching the sound re-renders the track like any kit change. A kit name this version doesn't know (from a newer build) falls back to Tight instead of failing the project.
  - **Studio · Roomy: real acoustic drums** from *Big Rusty Drums* (Karoryfer Samples, **CC0 1.0**: public domain, fine for a paid App Store app, no attribution required). Pads: kick, snare, closed hat, open hat, low tom, high tom, ride, crash. The close mics and overheads are pre-mixed into one mono sound per hit.
  - **Hand Percussion: real recordings** from the *Versilian Community Sample Library* (**CC0 1.0**): cajón bass and slap, bongo low and high, conga, shaker, tambourine, woodblock.
  - **808: synthesized** (an 808 is itself a synthesizer, so synthesis is the authentic sound).
  - Sampled pads carry **two recorded takes** that alternate on repeated hits (live and in the rendered track), so fast patterns don't sound machine-gunned. Samples are 48 kHz mono 16-bit CAF, trimmed to start within 1 ms of the hit and normalized; about 3.6 MB in total. Both licenses ship next to the samples and are credited in Settings → Acknowledgements. The samples ship as a plain `Drums` folder in the app (`FourTrack/Resources/Drums`), not as a Swift package resource bundle: a missing package bundle makes `Bundle.module` crash, which is what crashed build 25 when a drum track was created. If a sample is ever missing, that pad falls back to its synthesized sound. CI fails the upload if the folder isn't in the app.
  - Paid libraries were not used: their licenses allow use in your own music, not redistribution of the raw samples inside another app.
- **Drum layout (owner request).** Arming a drum track rearranges Record mode around playing:
  - **Lanes shrink to slim rows** (name, small waveform, armed dot). Tap a row to arm it (an audio lane brings the normal layout back), drag sideways to scrub, press and hold for Rename, Mute and Delete Track (with the usual confirmation). "+" stays available as a slim row.
  - **The pads fill the rest of the screen** (up to 150 pt tall). They fire on touch-down, play polyphonically through the drum track's chain, flash, and give a light haptic.
  - **Pad placement is the same in every kit,** like a finger-drumming controller: the groove sits on the bottom row under the thumbs (kick bottom-left, then snare, then hats or shaker/tambourine), with toms and cymbals or colour sounds on top, low on the left and high on the right. Pads are coloured by what they are, the same across kits: kick red, snare/clap orange, hats/shakers yellow, toms purple, cymbals teal, other accents blue. `DrumKit.padLayout` and `family(of:)` hold this; a test checks every pad appears once with kick and snare bottom-left.
  - **One-row transport:** time (and BPM when the click is on), return to start, play, a smaller record button in the middle, and a **metronome** toggle (press and hold for tempo and count-in). The metronome is shown for drum tracks even with Developer Mode off, because a click is essential for drums; it still never ends up in an export.
- **Drum takes start at the playhead (owner request),** even on an empty drum track; the rendered track is silent before the first hit. (Audio tracks still start an empty track at 0:00.)
- **Recording drums records hits, not the microphone.** Each hit is stored with its timeline time, shifted earlier by the output latency so it lands where the player heard it. On stop, hits in the recorded span replace the old ones (the same overwrite-anywhere rule as audio), and the whole track is rendered to its audio file. Mixing, export, mute/solo and waveforms then work exactly as for audio tracks.
- **Changing a kit re-renders every existing hit** with the new kit.
- **Play along without recording (owner request).** The pads always sound, whether the song is stopped or playing; tapping a drum track during playback brings up the pads without stopping the song. Hits are only recorded after pressing record. The line above the record button says what Record will do. An in-app test plays the song, switches to the drum track and checks the pads are heard and nothing is recorded.
- **Drum screen track row (owner request):** the armed drum track's name with **M**, **S** and **Q** above the kit picker.
- **Quantize (owner request), non-destructive.** Drum tracks already store hits (like MIDI), so quantize snaps them only when they are rendered and played; the hits keep their played timing. **Q** tap: on (1/16 by default) or off; press and hold Q to pick 1/4, 1/8, 1/16, 1/32, 1/8T or 1/16T. The grid is built from the tempo and beat unit at the moment quantize is turned on (stored with the track), so a later tempo change doesn't drag the drums away from the audio tracks; turn Q off and on to re-grid at a new tempo. Two hits of the same pad landing on one grid line merge into the louder one. New hits recorded while Q is on are snapped too.
- **Swing grids and Strength (owner: 1/8T felt off on the Pink Panther groove).** A triplet grid has three slots per beat, but a swing groove only plays the first and last, so hits near the middle got pulled onto a spot the groove never uses. Press and hold Q now also offers **1/8 Swing** and **1/16 Swing**: two slots per beat (or per eighth), the second on the last third (triplet / shuffle swing, 2:1). **Strength** (100% exact, 75%, 50%) moves hits only part of the way to the grid so the played feel survives. Older projects open at 100%.
- **Per-pad sound settings (owner request).** Press and hold any pad (0.55 s, not while recording) to open its settings bubble: **Volume** (same curve and unity detent as the track fader), **Tune** (±12 semitones, sampler-style so pitch and length move together), **Decay** (Natural down to a tight 25 ms damping, attack untouched) and **Tone** (darker/brighter shelf at 3 kHz). Each slider plays the pad when released, and there's a Play button.
  - The bubble's background is the pad's own colour (the same tint the pad uses), and its sliders and buttons take that colour too.
  - **Hold to Compare (owner request, replaces the Original | Yours switch, which wasn't intuitive):** one wide button under the pad's name. Press and hold it: the pad plays the kit's original sound at once, the button fills with the pad colour and reads "Original", and the sliders fade back to show they aren't what you're hearing. The pads on screen play the original while it's held. Let go: the pad plays your version again. It only appears once the sound has been changed.
  - **Apply (big, bottom) / Revert (small, top) (owner request).** Slider moves are heard on the pads straight away but only saved by **Apply**, which also re-renders the track's hits and closes the bubble (it reads "Done" when nothing changed). Swiping the bubble away discards the draft. **Revert** at the top: the first tap turns it into "Are you sure?" (red); a second tap goes back to the kit's own sound and saves that. Tapping anywhere else, moving a slider or Play cancels it.
  - Settings are stored per drum track and pad (`Track.padSettings`) as slider values. The live pads and the rendered track use the same processing (`PadProcessor`), so what you hear while playing is what gets recorded. Pads with adjustments show a small slider icon. Changes re-render the track's existing hits about half a second after the last move.

## Compressor (owner request)

- **In-house compressor replaces Apple's DynamicsProcessor.** The owner found 30% did nothing. It's a feed-forward design from Giannoulis, Massberg & Reiss (JAES 2012): soft knee, real ratio, smooth attack/release on the gain reduction, stereo-linked. Our own code, so there's no license to worry about. It runs as an in-process Audio Unit (`CompressorAU`), so the same code processes playback and export. If the unit ever fails to register, the chain falls back to DynamicsProcessor.
- **Retuned curve (replaces the spec's table):**

  | Slider | Threshold | Ratio | Knee | Attack | Release | Makeup |
  |---|---|---|---|---|---|---|
  | 0 | 0 dB | 1:1 (off) | 6 dB | 10 ms | 150 ms | 0 dB |
  | 0.3 | -20 dB | 2.5:1 | 8 dB | 10 ms | 120 ms | +4 dB |
  | 0.6 | -26 dB | 4:1 | 6 dB | 6 ms | 100 ms | +7 dB |
  | 1.0 | -34 dB | 8:1 | 4 dB | 2 ms | 70 ms | +11 dB |

  At the default, a -10 dBFS tone gets about 5 dB of gain reduction: clearly audible, still natural on voice and guitar. Makeup never exceeds the threshold depth, so a steady 0 dBFS input can't leave the compressor above full scale (tested at every slider position). Fast transients can overshoot by the makeup amount for a few milliseconds; the master limiter catches those.
- **Default is 0 (owner request).** New tracks start uncompressed, so what you hear is what you recorded; existing tracks keep their value. The spec's 0.3 default was dropped.
- Developer Mode's compressor section now shows Threshold, Ratio, Knee, Attack, Release and Makeup (Headroom is gone). Saved overrides from older builds load with a 4:1 ratio.

## Simple and Full mode (owner request)

- **Simple is the default (owner request).** The New Project bubble has a **Simple | Full** switch (Simple selected); the big record button makes a Simple project. Projects saved before modes existed open as Full. Projects in Simple mode show a small "Simple" tag in the list.
- **Simple mode:** record, play, scrub, name/reorder/delete audio tracks, a volume bar per track, Clean Up, undo/redo and export. No drum tracks (see "Simple mode: audio only" below). Hidden: the Record/Mixing switch and mixer, M/S, the metronome (and its project settings) and quantize.
- **⋯ → Simple Mode is a toggle, both ways, any time.** Turning it off goes straight to Full. Turning it on when the project uses something Simple hides first asks, then resets those settings (tone and effects to defaults, mute/solo off, metronome off; volume and Clean Up stay) as one undo step, so no hidden setting keeps changing the sound. Older projects open in Full mode.

## Top bar (owner request)

- The top bar holds only undo/redo (left), the project name and the ⋯ menu (right). **Share / Export** is the first item in the ⋯ menu, to keep the bar uncluttered.

## Undo / redo (owner request)

- **Undo and redo buttons at the top left of every project screen** (record, drums and mixing). The history is 1,000 steps per project and covers every edit: mixer and Developer Mode sliders, mute/solo, names, track type and order, adding and deleting tracks (including permanent deletes in the project's bin), recordings (audio and drums), kits, pad sounds, quantize and metronome settings. Playhead moves, arming and switching screens are not steps.
- **How audio comes back.** Each step stores the project as it was. Steps that rewrite audio also keep the affected files (takes, Cleanup renders, waveform caches, binned takes) as clones in the project's `.undo` folder; on iOS a clone costs no space until the original is overwritten, so only audio that really changed uses storage. Moves of the same slider within a second merge into one step.
- Undo and redo wait while recording, saving or a Cleanup render is running. The history lasts while the project is open and is deleted when it closes (or on next open after a crash). Undo never brings a project back out of Recently Deleted.
- Not covered: the projects list (deleting projects already goes through the bin), and app-wide Settings like Developer Mode.

## Haptics

- **Every press-and-hold gives a light buzz (owner request):** lifting a track to drag it, holding a drum pad, the slim drum-screen lanes, holding a tempo arrow (when repeats start), the time signature and Q hold menus, and renaming a project from the list.

## Sliders

- **Sliders only move for drags along their axis (owner request).** A vertical swipe that starts on a horizontal slider scrolls the page and leaves the value alone. Implemented with a UIKit pan recognizer that only begins when movement follows the slider's axis, and makes the enclosing scroll views (the mixer page and the track pager) wait for it to fail.

## Look (owner request)

- **Current iOS design (iOS 26 Liquid Glass).** The app builds with the iOS 26 SDK, so navigation bars, toolbars, menus, segmented controls and sheets use Liquid Glass automatically. On top of that, floating controls are glass: the transport is a floating glass panel, the "New Project" pill and the Cleanup banner use glass buttons, and the New Project bubble is a glass card with capsule buttons, like iOS 26 alerts. Content cards use larger continuous corners (22 pt). iOS 17–25 get a translucent material instead. Values live in `Theme.swift`.
- **The projects page is plain white,** like Voice Memos: list, bottom record area and background all use the system background, with no gray band or divider.

## Mixing page

- **Mixing shows only Solo (owner request).** The M button is gone from the pinned track card; Mute stays in Record view.

## Recording and timing

- **Alignment uses host time, not buffer counting.** Players start at a shared host time `T`. The recorder notes the host time of the first captured sample, and the splice skips `(T − firstSample + latency) × 48 kHz` frames of the scratch file. This removes tap-start jitter and pre-roll, and makes count-in work for free (the count-in audio is skipped).
- **Latency default** is the spec formula: `inputNode.presentationLatency + outputNode.presentationLatency + 2 × ioBufferDuration`. A calibrated value replaces it per route; the manual Developer Mode offset is added on top. **This still has to be verified on device** (acceptance: ≤ 5 ms on wired headphones). If takes land consistently early or late, either the formula double-counts or the tap timestamp is already compensated; run Calibrate and compare with the estimate shown in Settings.
- **Crossfades** are 5 ms equal-power fades *inside* the replaced region (the new take fades in over its first 5 ms and out over its last 5 ms, while the old take does the opposite). They shrink for takes shorter than 10 ms.
- **Crash safety.** A `.recording.json` marker is written when recording starts and refined with exact timing once audio arrives. If the app dies before the splice, the next open of that project splices the scratch file in. Splices write to a temp file and `rename(2)` over the take.
- **Stopping during a count-in** records nothing; an empty track stays empty.
- **Re-recording a track** deletes its Cleanup render (it no longer matches). If the Cleanup slider is above 0, the new take is re-rendered automatically.

## Cleanup

- **Engine (updated, owner found RNNoise too weak on vocals): Apple's Voice Isolation first, RNNoise as fallback.** Cleanup now runs the take offline through Apple's `AUSoundIsolation` Audio Unit. It's the on-device ML model behind FaceTime's "Voice Isolation" mic mode: built into iOS 16+, free to use in App Store apps, nothing to bundle, and far stronger on noise, room and backing-track bleed. It is set to 95% wet (a trace of the original stays under it), its reported latency is removed so the render lines up with the take, and our de-esser and tail suppressor run after it. If the unit is missing, rejects the format or returns silence, Cleanup falls back to RNNoise automatically. It is speech-trained: on guitar it will remove a lot, which is why Cleanup stays off by default. DeepFilterNet (MIT/Apache) remains a future option if an open-source model is ever preferred.
- **Speed (owner found Clean Up too slow):** the Voice Isolation model is the slow part, so a take is split into up to four segments (one per spare CPU core, each at least 8 s) rendered in parallel, each with its own engine and unit. Each segment starts 1 s early (discarded) so the model has settled by the join, and runs 20 ms past its end for a crossfade into the next, so joins are inaudible. The job also runs at user-initiated priority instead of utility, so iOS doesn't park it on the efficiency cores.
- **Original engine: RNNoise** (BSD-3-Clause), vendored at **v0.1.1** because that version bundles its model weights in source. The newer release downloads its model from a server at build time. DeepFilterNet would need ONNX Runtime or a Core ML conversion plus a large model, and couldn't be built or verified in this environment. RNNoise is tiny, runs far faster than real time, and is also the natural candidate for a later live path. The BSD notice is shown in Settings → Acknowledgements, as the license requires.
- RNNoise works well on real-world (colored) noise: about −30 dB in tests. It barely touches synthetic white noise, which is expected from a model trained on recorded noise.
- **Blend model.** The offline pass renders one full-strength copy (denoise, then de-ess, then a tail suppressor for de-reverb), time-aligned with the original. RNNoise's one-frame delay is removed. The slider is a linear crossfade between the original and that render, using two player nodes per track, so slider moves are instant and non-destructive. Simplification vs. §5: de-ess and de-reverb are part of the render rather than "scaling in above 0.5"; they arrive proportionally with the blend. Revisit if it sounds wrong on guitar.
- About 5% of the original is kept under the denoised signal so the 100% position never sounds hollow.
- **De-reverb** is an in-house downward expander (`TailSuppressor`) that pulls down decaying room tails between phrases. It is not a true dereverberation model.
- **Cleanup defaults to 0 on every track.** There is no "Clean up this take?" prompt after recording (owner request: it appeared after every speaker-route take); the Clean Up pill on each track does the job. A track with Clean Up on re-renders new takes automatically.

## UI

- **Tracks are revealed one at a time (owner request).** A new project shows one lane. A dashed **+** under the last lane reveals the next, up to four. Adding a lane arms it and rewinds to 0:00. The data model still holds four tracks; `Project.visibleTrackCount` controls how many lanes show, and a lane with audio is never hidden.
- **New Project (owner request).** A floating "New Project" pill sits at the bottom of the projects list, above the record bar. It opens a centered pop-up bubble (alert-style) with the name field focused and the default name ("New Project N") fully selected, so typing replaces it and Create keeps it. The project opens without recording. The big red button still creates a project and starts recording straight away.
- **Recently Deleted bin (owner request).** Deleting a project (swipe, or the project's menu) moves it to the bin with no confirmation. The bin is a trash icon next to Settings at the top of the projects list. Each binned project has two buttons, **Recover** and **Delete**; Delete is the only action that asks for confirmation. Nothing expires automatically. Stored as `Project.deletedAt`.
- **Deleting tracks (owner request).** Press and hold a track card: it lifts, and a bin rises at the bottom of the screen. Drag up or down to reorder, or onto the bin to delete. Dropping on the bin always asks "Are you sure you want to delete this track?". A deleted track goes to the project's own **Recently Deleted** (⋯ menu → Recently Deleted), keeping its audio, Cleanup render, drum hits and all settings, with the same Recover / Delete buttons. The lane disappears; the last remaining lane stays, empty. Recover puts the track into an empty lane, or reveals a new one; if all four lanes hold audio it asks you to delete one first. Audio waits on disk as `deleted-<id>.caf` in the project folder. The custom press-and-hold drag replaces the earlier `List.onMove` reordering (whose system drag lifted the whole row with its background and couldn't be dropped on a bin). Only the card lifts; it tracks the finger 1:1, the other cards spring out of its way with a selection tick per slot, it shrinks over the bin, and it settles into place with one spring on release.
- **Cleanup on/off button (owner request).** A thin "Clean up" pill under M/S in each lane turns Cleanup on (at the last level used, 60% the first time) or off. The Cleanup slider in the mixer still sets the amount.
- **A new track starts at 0:00 when recording from a stop (owner request).** Recording onto an empty track from a stop rewinds to the start first. Once a track has a take, overwrite-anywhere from the playhead applies as in the spec.
- **Punch-in while playing (owner request).** Pressing record while the song plays records the armed track from the live spot, without stopping or restarting anything: the other tracks and the click keep going, the armed track goes quiet, and the take starts where you pressed (placed exactly using the input's timestamps and latency compensation, as for any take). There's no count-in for a punch-in. Works for audio and drum tracks. The one exception is the very first recording in a session: turning the microphone on briefly stops the audio engine, so the song stops and recording starts right there (still no rewind, no count-in); after that, punch-ins are seamless.
- **Adding a track while the song plays (owner request)** shows and arms the new lane without stopping or rewinding; from a stop it still rewinds to 0:00.

- **Waveform matches Voice Memos (owner request).** Rounded bars on a fixed time grid, redrawn every display frame from a playhead clock (`PlayheadClock`) anchored to the engine's host time, so scrolling is smooth rather than stepping at the model's 30 Hz tick. While recording, the "now" point is the right edge of every lane: new audio enters from the right and moves left, with no playhead line. During playback and when stopped, the playhead is a thin line at the center.
- **Lanes are iOS cards** (owner request): fixed-height rounded cards on the grouped background, separated by spacing, each with its own centered playhead. Dragging a waveform sideways scrubs every lane together; tapping a card arms it.
- **Press and hold to reorder lanes** (owner request), via `List.onMove`, disabled while recording. Track indices and their audio files never change. `Project.laneOrder` stores only the display order, which the mixer and export list also follow.
- **Mixing mode (owner request) replaces the side-by-side strips.** A segmented **Record | Mixing** switch sits under the nav bar. Mixing shows one track per page: swipe sideways, or tap the ‹ › arrows; the title and dots show where you are. The current track (compact card with M/S and a scrubbable waveform) and a one-line transport stay pinned at the top, so you can play and rewind while adjusting. Controls are native-style horizontal sliders in grouped sections: Clean Up (toggle + amount), Tone (High/Mid/Low), Character (Compressor, Space, Warmth when enabled), Level (Volume, meter in Developer Mode). Developer Mode adds a Master page and an "Advanced Controls…" row. This replaces the spec's "vertical sliders in mix strips"; every slider is now horizontal.
- **"Custom" macros.** Editing a section in Developer Mode stores an override. The macro then shows "Custom" (dimmed fill) while the override differs from its curve. Moving the macro slider again drops that section's override (the macro takes back control); a Tone slider drops only its own band's. "Reset to Mixing Sliders" (called "Reset to Macros" before) clears all of them.
- **Developer Mode off:** overrides, input gain and metronome settings are kept and overrides still apply (they're visible as "Custom"), but input gain doesn't, because nothing on screen shows it, and the master volume returns to unity and the metronome, meters, Warmth and export options switch off. The master volume has no visible indicator outside Developer Mode, so it shouldn't silently stay attenuated.
- **Metronome for everyone (owner request), one row in the transport** (and on top of the drum transport):
  - **Mode button:** tap cycles **Click** (audible) → **Silent** (no sound, the beat lights still pulse; bigger lights) → **Off**. Silent mode runs the same click track at zero volume, so count-in and timing are identical.
  - **Time signature:** tap cycles 4/4 → 3/4 → 2/4; press and hold for 5/4, 6/4, 6/8, 7/8, 9/8, 12/8. In x/8 meters the BPM counts eighth notes.
  - **Changes never restart the click (owner request).** Tempo, time signature, volume and Click/Silent apply while it keeps playing: the click carries on from the beat it's on and just speeds up or slows down, within about 0.4 s (it's rendered in 0.2 s chunks). The beat lights follow the moved grid. Only turning the metronome on or off mid-song restarts it, to line it up with the tracks; the next play starts again on the timeline-0 grid.
  - **Tempo:** starts at **120 BPM** (the usual DAW default). ‹ › change it by the project's step (10 BPM by default); press and hold an arrow for 1 BPM steps that speed up the longer you hold. While playing, the click restarts once the tempo settles rather than on every step.
  - **Always starts Off (owner request).** Opening a project turns the metronome off; tempo, time signature, tempo step, count-in and volume are kept.
  - **First click was silent (fixed).** Turning the click on is often what first starts the audio engine; the first hardware render can come later than the 50 ms start lead, and a player whose start time has already passed silently skips everything queued after it. The engine now waits (up to 0.6 s, only on a fresh start) until the output has rendered before anything is scheduled.
  - **No separate play button (owner request; it replaced the earlier click-preview button).** Turning the metronome on (Click or Silent) starts it keeping time at once: on its own if the song isn't playing, or joining the song on the right beat if it is. It runs on the song's beat grid from the playhead, so when you press play or record it carries straight on, and after you pause or stop (once a take has saved) it keeps going from where the song stopped. Moving the playhead re-aligns it. Off stops it. Silent runs the same click at zero volume so the lights keep time.
  - **Beat lights:** one dot per beat, the current one pulses (downbeat in red), including during a count-in.
  - **No headphones pop-up (owner request; it was removed after first shipping as a once-per-install tip).** Recording with the click on the speaker just records; the click is taken out of the take afterwards.
  - **Metronome sheet (tap the tempo number):** tempo wheel and Tap, time signature, count-in (none / 1 / 2 bars, default 1), click volume and tempo-arrow step (1–40 BPM). Kept per project. It used to be a section in Settings.
  - The click grid is anchored to timeline 0, the count-in plays the bars before the playhead, and the click is never part of an export.
  - **Usable while recording (owner request).** The metronome row stays live during a take: switch the click on (it joins on the beat of what's playing, no count-in), off, Click/Silent, or change tempo and signature. Only the stand-alone click preview is disabled while the song plays or records.
  - **Beat lines behind the waveforms (owner request, may be removed):** whenever the metronome is Click or Silent, every lane (record, drum and mixing screens) draws a faint hairline per bar and a fainter, shorter one per beat, scrolling with the audio. Beat lines drop out below 9 pt spacing so fast tempos stay calm. Turning the metronome Off removes them; simple projects never show them. While playing they follow the click's live grid (so tempo changes bend them), and when stopped they show the timeline-0 grid the next play starts on.
- **Single-track export** renders that track with its own processing and fader, ignoring mute and solo. **Mix export** respects mute and solo, so it matches playback.
- Exports are stereo. AAC 256 kbps 48 kHz by default; Developer Mode adds 24-bit WAV, 44.1 kHz and "Export All Tracks".

## Drum pads balanced by loudness (owner: some drums far too loud by default)

- Every sample shipped peak-normalized (all peaks at 0.89), which made long and bright sounds far louder than kicks: in Studio Tight the crash measured ~6 dB over the kick, in the 808 kit the kick ~10 dB over the rim. Pads are now balanced by measured loudness (`DrumLevels`): ITU-R BS.1770 K-weighting (the LUFS curve) over each one-shot's loudest 150 ms, then a gain to a target for its role, relative to the kit's kick: snare -1 dB, clap -3, toms/congas/bongos -3, rim -6, crash -6, open hat -7, cowbell/woodblock -7, closed hat -8, ride -8, tambourine -8, shaker -9. Every kit's kick aims at the same loudness, so switching kits doesn't jump in level. Peaks stay at or under 0.9, so a quiet sample is only raised as far as its peak allows (and the rest of that kit follows it); since "Drums play louder" below, 6 dB further with rounded-off tips. Each recorded take is balanced on its own, so alternating takes match.
- Applied where samples are loaded, so the live pads and the recorded track match. Pad Volume in the hold bubble still adjusts from there. Existing drum takes re-render once (renderer version 2).

- **808 kick (owner: hard to hear).** It was a pure sine sliding to 44 Hz, almost all below what a phone speaker plays. It's now synthesized like the 808s used on records: a 160 → 48 Hz drop driven into soft saturation (tanh, drive 4) so its harmonics carry on small speakers, plus a 6 ms beater click; and the 808 kick sits 5 dB above the rest of its kit (`DrumLevels.kickEmphasis`). Above 150 Hz (roughly what a phone speaker reproduces) it now measures level with the 808 snare. Existing drum takes re-render once (renderer version 3).

## Drums play louder (owner, on build 124: "the drums are super quiet when I'm playing them")

- **The kits were quiet on their own.** With the peaks of kick and snare at full scale, their first milliseconds held the whole kit down: a snare hit measured about -19 LUFS over its loudest 150 ms, hats and rides -26 to -28, and a kick has little left on a phone speaker anyway. Now a hit may be raised until its peak would be 6 dB over the ceiling, and what is above half of full scale is rounded off (`DrumLevels.rounded`, tanh). That only touches the first milliseconds of loud hits, and the long 808 kick slightly. Every kit is 4 to 6 dB louder, live and on the track. The balance inside a kit is the one from "balanced by loudness" above, and it is still measured after the rounding.
- Existing drum takes re-render once (renderer version 4), so **drum tracks in existing songs get 4 to 6 dB louder against the other tracks**, as in earlier changes of the drum levels. That doesn't count as an edit of the song, so it can't win over a take another device has recorded. The song is dated a thousandth of a second later, so with iCloud sync it replaces the same song with the old drums once. With exactly the same date, two devices kept putting their own version back.
- **The other cause is gone with voice processing:** after an overdub through the speaker everything the app played was quiet, the pads too (see "Recording through the speaker").
- **Looked at, not changed: the session category.** An Apple engineer says on the developer forums (thread 820613) that the category "Playback" is louder than "PlayAndRecord", which this app always uses. How much that is on an iPhone speaker isn't said anywhere we found. Changing it for playback would stop the song at every punch-in and when switching between drum and audio tracks, which has to be seamless. Worth measuring on a phone if the level still disappoints.
- **Live pads were another 3 dB quieter than the same hits on the track**, on every kit: the pads' own mixer had a mono output, and Apple's mixer turns mono into mono down by 3 dB (mono into stereo it doesn't; measured in the simulator, not documented). It is stereo now. An app test plays the same hits live and from the track for every kit and compares their level.
- **Tracks lose nothing on their way:** a test checks that a track at 0 dB comes out of an export as loud as it was recorded, less the 1 dB of headroom.

## Drum voices choke like real drums (owner report: 808 kick distorting on repeats)

- Repeated hits used to stack: every hit rang out in full on its own voice, so a quick run of 808 kicks (long sine tails) piled up, phased against each other and drove the clipper. Now, live and in the recorded track alike (`DrumVoicing`), **hitting a drum again fades out its previous ring over 4 ms** (no click), finishing just before the new hit starts so the two never overlap (an 808 tail and a new attack in phase would otherwise peak far above either; live, the new note waits those 4 ms), the way a re-struck drum or a drum machine behaves, and **the closed and open hi-hat choke each other**. Different drums still overlap freely.
- The live pads are now a small sampler inside one `AVAudioSourceNode` (16 voices, the oldest-to-finish is reused when all are busy). A tap only queues a note for the audio thread; no player is started or stopped from the main thread, so taps can never block on the audio hardware (the cause of the build-25 freeze report).

## Deleting a track: press, hold and drag to the bin (owner request; the edge swipe was tried and dropped)

- Press and hold a card for 0.2 s (it lifts with a tap of haptics), then drag: up or down reorders, onto the bin that rises at the bottom deletes it after the "Are you sure you want to delete this track?" confirmation. The drum screen's slim rows keep press-and-hold → Delete.
- Made faster and tighter after the owner found the first version slow and laggy: the hold is 0.2 s instead of 0.3 s, and the held card's position lives in its own small observable object read only by that card (`LaneMotion` / `FollowsFinger`). Before, every finger movement redrew the whole project screen, every waveform included, so the card trailed the finger. Now per-frame work is one offset; the rest of the screen only updates when the card crosses into another slot or reaches the bin. On drop, the reorder happens without animation while the card stays exactly under the finger, then it springs into its slot.

## Recording through the speaker: playback is taken out after the take (owner request)

- Voice Memos can play a recording out loud while you record over it without capturing the playback. The owner wants this as the normal behaviour, so it replaces spec §4.5's "Developer Mode toggle only". **Settings → Recording Without Headphones → Keep Playback Out of Recordings**, on by default, available in every project (Simple too).
- **Apple's voice processing is no longer used (owner, on build 124: "echo cancellation is eating a bit into the newer recordings", and both tracks played back quietly after a second take).** `setVoiceProcessingEnabled` is made for calls. It gates and suppresses while both sides sound, which cuts into a performance. It also puts the audio session in voice chat mode by itself; Apple's documentation says that this mode without the voice processing unit gives "a lower playback level", which is what was left once the app went back to its normal engine after the take. That explains why the third take sounded loud again while it was being recorded. Nothing switches it on any more.
- **What happens instead.** The take is always the plain microphone. During a take through the speaker, a second tap on the engine's main mixer writes exactly what is played (tracks, pads, click, reverb, master and limiter included) to `.recording-<id>.played`. After Stop, `PlaybackRemover` learns from the take itself how that playback reached the microphone, and subtracts it before the take is spliced into its track.
- **Nothing is ever turned down, gated or filtered.** The result is microphone minus estimated playback, and there is deliberately no "residual suppressor" after it, because that is the part of echo cancellers that eats performances. If some playback is left, it's quiet and in time with the same track in the mix.
- **The first method took part of the person's sound away, so it was replaced before it shipped.** It fitted every frequency by itself. When both tracks held the same notes, a frequency of the person's note was taken for playback: in simulated takes of a doubled part up to half of it was gone. The new method keeps those notes.
- **The method** (`PlaybackRemover.swift`, arithmetic in `Sources/CPlayback`, all in-house, no new dependency): find the delay; then learn **one path** from the speaker to the microphone (a third of a second long) for the whole take, which has to explain every frequency at once. It is learned in frames of 2.7 s, in which a held note is a few frequencies among thousands and counts as little as that; and each frequency of each frame counts less the louder the person is there. How loud the room is and how fast it fades is learned as well, which keeps the path from explaining what the person played. A phone's speaker turns itself down when it gets loud, and that is learned with it; so is a volume that changes during the take.
- **One half of the take has to confirm the other.** What was learned from one half must make the other half likelier, or nothing is taken out.
- **How low and how high.** From 300 or 150 Hz, whichever explains the take better (phones differ, and below what the speaker plays only the person's own low notes could be hit), up to 18 kHz. What the path says above that is thrown away at every step: nothing is learned there, and after a phone was moved early in a take a path that was free to do anything once filled the take with sound a hundred times too loud around 20 kHz.
- **A safety net:** if the result has peaks more than twice as high as the recording, something went wrong, and the recording is kept.
- **If the phone was moved during the take,** what comes before and after is learned like two takes, with a 0.1 s crossfade where one takes over. This is noticed in takes of about 20 seconds and more, once, and not in the first or last 11 seconds. In takes over about three minutes only some moments are learned from; the moment of the move is then looked for in everything between the last one before it and the first one after it. Moving all the time leaves more of the playback in.
- **If the volume was all the way down for a while,** nothing is taken out there, because that would add the other track upside down, and nothing is learned from it: a quiet microphone while the song plays would say that nothing gets from the speaker to the microphone, and those moments count most. It's noticed by the estimate making those moments louder, not quieter, in every take, for gaps from about a second and a half. A silence needs the same evidence at the start or the end of the take, or for all of it, as in the middle; otherwise chance would leave a whole take as recorded where the other track is far below what the person plays. The volume itself is followed over the whole take, silent or not; only the path is learned without those moments. Where it was turned down a lot but not off, or a hand was over the microphone, the other track is still found in those moments by themselves, and is taken out at the lower volume. If silent moments hide the playback in the take as a whole, it's looked for in each part of 5.5 seconds, and at least two have to show it at the same delay. Where nothing tells when exactly the volume changed, as between two clicks, the middle is taken. Moments the microphone missed are left out too. A loud note that only sounds while the volume is off could make the arithmetic for the path break down in a long take; it notices that and does it again more carefully, and a take without a path stays as recorded.
- **It leaves a take alone** when the speaker was silent, when the playback can't be found in it or isn't confirmed, when both only hold the same chord, when the take is under about a second and a quarter (too little to learn from), and when more than 2 % of the person's sound could be mistaken for playback. The last one takes a few seconds of the same notes at the same moments on the same electronic sound.
- **If it can't be done, the take is saved as it was recorded.** Only a full iPhone makes the take wait. If the app dies twice in the middle of it, the third time the take is saved with the playback in it (`PendingRecording.removals`). Only while the app is in front: in the background iOS can end it for reasons of its own. It needs room for one more copy of the recording, which the storage checks include.
- **Simulated results** (763 made-up takes: speakers, rooms, voices, instruments, distortion, moved phones, volume turned down for a while; `PlaybackRemoverTests` keeps a part of them that way): on average 22 dB less playback under singing and 17 dB over all of them. In 1 of 16 cleaned takes one band (a third of an octave) of what the person played or sang ends up more than 1 dB quieter, 4 dB in the worst one. These are mostly very short takes and parts doubled on the same instrument. About 1 take in 9 is left as recorded, mostly held organ or pad sounds and very quiet playback.
- Because the microphone path is now the same for every take, there's no fresh engine before and after a speaker take, punching in through the speaker is seamless, and a latency calibration made on the speaker applies.
- **Looked at and not used:** `AVAudioSession.setPrefersEchoCancelledInput` (iOS 18.2, "certain 2024 or later iPhone models") is Apple's option for music rather than calls. It would leave older phones with another method anyway, Apple says nothing about its effect on sound or volume, and it can't be undone after the take.
- **Known limits:** a playback clock and a microphone clock that drift apart (not on one iPhone, possible with an external microphone) leave most of the playback in. A speaker that distorts strongly leaves its distortion in. Two parts on the very same electronic sound in unison can lose up to about 3 dB in a third of an octave, and so can takes under about 4 seconds (4 dB in the worst one seen); over the whole take that was about 1 dB, with 11 to 17 dB less playback. With the volume off for less than about a second and a half, a trace of the other track can be left upside down in that gap. If the volume is nearly turned off after a few loud seconds, those seconds keep more of the playback than usual. If it jumps by about 24 dB at once, a bit of the other track can be heard for a quarter of a second beside the jump. Moments in which the other track is more than about 17 dB down can be left as recorded. Headphones stay the cleanest way to record.
- **Needs checking on a device:** how much playback is left at medium and full speaker volume with singing, guitar and piano; that playback stays at full volume after a take; how long the wait after Stop is for a long take. To tune it, record a speaker overdub with the setting off and export both tracks as WAV: that is exactly what the method gets.

## Simple mode: audio only (owner request)

- Simple projects have **only audio tracks**. Each track card shows its name, Clean Up and a **volume bar along the bottom** (same fader as the mixer: unity detent at 0 dB, double tap resets). Nothing else: no drums, mixer, mute/solo, metronome or quantize.
- "+" adds an audio track straight away (no Audio/Drum menu), and ⋯ has no "Make a Drum Track".
- **Switching to Simple** resets the hidden settings (tone, compressor, space, warmth, mute/solo, metronome, master volume) after a confirmation, keeps volume and Clean Up, and turns empty drum tracks into audio tracks. If a drum track has a take, the switch is refused with "Delete Drum Tracks First", rather than silently deleting a part.
- Drum tracks in the project's Recently Deleted can't be recovered while the project is Simple (the message points to Full mode).
- **Older Simple projects that already have drum takes open as Full** so nothing is lost; their empty drum tracks become audio tracks otherwise.

## Feel and intuitiveness pass

- **Tapping a track's name arms it** when it isn't armed (the same as tapping anywhere on its card); tapping the armed track's name renames it. Before, the name was the one spot on a card that renamed instead of arming, which is where people tap first.
- **A light tick when arming a different track,** on both the lane cards and the slim drum-screen rows.
- **Scrubbing ticks on every bar line** while the beat lines are showing, and at the start and end of the song, so you can feel your place without looking.
- **Renaming a track to the same name** no longer adds an undo step.
- Removed the leftover "Clean up this take?" banner code (the pop-up was already switched off).

## CI minutes

- This was written when the repository was to stay private. It is public now; which one it should be is the owner's choice (`docs/app-store.md` has what each needs).

- GitHub counts macOS minutes ten times against the plan's 2,000 free minutes. To stretch them: the core package tests run on Linux (1x); the app tests, archive and upload share one macOS job (one runner, one checkout, no separate build step); and pushes that only touch Markdown don't build at all. Pushes still ship to TestFlight automatically, so changes are batched into fewer pushes.

## Testing on the simulator

- CI runs app tests inside the real app on an iOS Simulator before every TestFlight upload: creating a drum track and playing every kit, drawing the drum screen, and rendering a track through the full chain (EQ → compressor → reverb) at several compressor settings. A UI test taps through New Project → + → Drum Track → pads exactly as a person would. Crash reports are printed in the CI log if anything fails.
- These tests caught the in-house compressor's render block rejecting its input (error -50, "cannot play"). It now pulls its input straight into the output buffers and processes in place.

## Not verified here

The app is built and tested in CI (core tests on Linux, app and UI tests on an iOS Simulator), not on a phone. Everything in §11 that needs a device is still to be checked: latency ≤ 5 ms, no dropouts while playing three tracks and recording a fourth, a phone call during recording, how Cleanup sounds on guitar, and how well playback is taken out of speaker takes.

## Live pads ignore mute and solo (owner request)

- Mute and solo silence a track's recorded take (its players), not its whole channel, so live drum pads routed through the armed drum track's chain are always heard, even with another track soloed or the drum track muted. Faders keep their value either way, and a muted track's reverb tail now rings out naturally instead of cutting.

## Lock screen controls (owner request)

- The open project shows on the lock screen and in Control Center (title = project name; "Four-Track", or "Recording" during a take). Play, pause, skip back / forward 15 s and dragging the progress bar drive the transport while the phone is locked; the app already keeps playing in the background (audio background mode). Pause during a take stops recording, keeping the take. Skips and scrubbing are ignored while recording. The controls are registered when a project opens and removed when it closes.

## iPhone Duo (owner request, following Apple's "Prepare for iPhone Duo")

- Audit: the app uses none of the patterns Apple asks to remove (`UIScreen.main`, device orientation or idiom checks, hard-coded screen sizes, `UIWindow(frame:)`, fill-only media). Layout already comes from available space.
- **Resizable and rotatable:** removed `UIRequiresFullScreen` and allowed portrait and both landscapes, so the app can fill the inner display and resize when the device folds or unfolds instead of running letterboxed.
- **Wide layouts:** whenever the space is clearly wider than tall (landscape, the unfolded inner display), measured live with `onGeometryChange`:
  - the record screen puts the transport in a 360 pt column beside the track cards;
  - the drum screen puts the slim lanes, kit and transport in a 380 pt scrolling column on the left and the pads fill the rest.
  - The pad sound bubble scrolls when it's short.
- **SDK:** full iPhone Duo resizing needs apps built with the iOS 27 SDK. CI builds on `macos-26` with Xcode 26. Xcode 27 is only on a separate GitHub runner, `xcode-27`, which the iOS workflow can be run on by hand; the default has to change before April 2027, when Apple requires the iOS 27 SDK. Not tested on an iPhone Duo or its simulator (needs Xcode 27.1).

## Hide the drum pads (owner request, reworked twice)

- **Handles never move.** A small grabber sits centred at the very top of the drum header (name and M / S / Q just below). Swipe down anywhere on that header, or tap the grabber, and the pads go away: every track shows as a full-size card with the normal transport. With the pads away, a bare grabber (no label) sits above the transport; swipe up on it or tap it to bring them back. Pressing record on a drum track also brings them back.
- **Smooth by design.** Earlier versions tracked the finger live (the pads and the tab moved with it), which felt laggy and the owner disliked the tab dragging. Now the gesture is recognised (a 20 pt swipe or a flick) and a single damped spring (response 0.42, damping 0.92) moves the pads in or out; nothing follows the finger. Hidden stays hidden while switching tracks in a session; it isn't saved.

## Play after a take (owner request)

- When a recording (audio or drums) finishes, the playhead shows where it stopped, but the next Play starts from the beginning of the song. Moving the playhead yourself first (scrub, skip, return to start) cancels that, and Play starts from where you put it.

## Playhead on open (owner request)

- The first time a project is opened after the app was launched fresh (killed, or the phone restarted), the playhead starts at 0:00. Reopening a project while the app is still running (it was only in the background, or you went back to the list) returns to where you left off.

## Drum pad multitouch (owner: inconsistent)

Audit of the old design (a SwiftUI `DragGesture(minimumDistance: 0)` on each pad) found:
1. Separate SwiftUI gestures on sibling pads don't reliably start together, so a second finger during fast two-handed playing was sometimes late or dropped.
2. Each pad tracked one touch: a second finger on a pad already held didn't retrigger it (no rolls).
3. The navigation swipe-back edge gesture could delay touches on the left-hand pads.
4. Press-and-hold fired whenever a finger rested 0.55 s, even while other fingers were drumming.
5. Recorded hit times used the moment the main thread handled the touch, adding jitter when it was busy.

Now one UIKit surface (`PadTouchSurface` / `PadTouchView`, multitouch on) covers the whole grid and tracks every finger independently: a pad sounds on touch-down, including a second finger on a held pad; sliding doesn't retrigger; a pad stays pressed until its last finger lifts; the gaps between pads go to the nearest pad. Hold-for-settings only fires for a single, unmoved finger (any new finger cancels it). The swipe-back gesture is off while the pads are on screen. Each hit carries how long ago the finger actually landed (`UITouch.timestamp`), which is taken off the recorded hit time (capped at 100 ms). The SwiftUI pads only draw (pressed while held, a flash on every hit) and keep their VoiceOver actions.

## The click stops with the song (owner request)

- Turning the metronome on while nothing plays still starts it ticking on its own. Once Play or Record takes over, pausing or stopping silences it again; it doesn't keep going after the song. One tap on the resting metronome starts it again.

## Press-and-hold tips (owner request)

- Four hidden gestures get a one-line tip, each shown once ever, the first time the thing it explains is on screen: hold a project to rename it; hold a track and drag it to the bin; hold a drum pad for its sound; hold the time signature or a tempo arrow. Only one tip at a time, at least 25 s apart, never while recording or mixing. A tip fades after 6 s, goes on tap, and is marked seen when it appears or when the gesture is used. VoiceOver announces it. Settings → Show Tips Again brings them back. UI tests launch with `-hintsDisabled YES`.

## Pinch zoom (owner request, Full mode)

- Pinch the track list to zoom the waveforms from 0.25× to 4× (12.5–200 points per second), with a detent and tick at the standard 1×. Scrubbing follows the zoom, and so do the slim lanes on the drum screen and the waveform in Mixing. The zoom isn't saved; Simple mode always uses 1×. VoiceOver users can use the zoom rotor action.

## Importing audio (owner request)

- **Share from Voice Memos:** Four-Track declares that it opens audio files (`CFBundleDocumentTypes`, rank Alternate, copied into the app rather than opened in place), so it appears in the share sheet for Voice Memos and Files. That avoids a Share Extension, which would need a second bundle ID, App ID and provisioning profile in CI for the same result.
- **Import Audio** (the arrow-into-tray button on the projects list) opens the Files picker for any audio.
- Either way, a sheet asks: **New Project** (named after the recording, Simple mode, recording on Track 1) or **add as a new track** to a project that has a lane free (projects with all four tracks used aren't listed). The file is converted to the app's track format (48 kHz mono, stereo folded down) next to the destination and then moved into place, so a failed import leaves nothing half-written; a failed import into a new project removes that project. The shared copy is deleted after import.

## Privacy policy, support page, store listing

- The policy lives in the app (Settings → Privacy Policy, readable offline) and as a web page for App Store Connect: `docs/privacy.html`, generated from the same text by `scripts/privacy_html.py`, served by GitHub Pages with `docs/index.html` as the Support page. Contact is GitHub Issues rather than a personal email address. CLAUDE.md §14 makes updating it part of any change that affects data.
- Store text, keywords, App Privacy and age rating answers (4+) are in `docs/app-store.md`.
- Screenshots come from a UI test (`ScreenshotTests`, run only by the Screenshots workflow) on a 6.9-inch simulator. `-demoContent YES` swaps in a separate, freshly seeded store (DemoProjects) with synthesized audio, so screenshots never show or touch real projects.

## Accessibility pass

- VoiceOver: every control has a label; added Move Up / Move Down actions on track cards (the drag-to-reorder equivalent), swipe up/down on the playhead time to move 5 s, and the zoom rotor for waveform zoom. Tips are announced.
- Large text: lists, sheets, settings and the policy scale to the largest accessibility sizes. The recording/mixing screen (fixed-size track cards, channel strips, pads) caps at XXXL; its transport buttons support the Large Content Viewer (long-press shows them enlarged).

## Drum pads: one touch area per pad (owner: pads not working, hits going to the wrong pad)

- The previous single touch surface found the pad under a finger from a table of pad frames reported by SwiftUI. Anything that left that table out of step with the drawn pads (a layout change, a kit switch, the drawer animating) sent touches to the wrong pad or to none.
- Now each pad has its own UIKit touch view, extended 5 pt into the gaps so a finger between pads plays the nearer one. UIKit routes every finger to the view it landed on, so there's no table to drift. Everything else stays: each finger is independent, a second finger on a held pad hits again, sliding doesn't retrigger, the touch timestamp corrects recorded timing, press-and-hold only with a single unmoved finger, and the swipe-back gesture is off while the pads show.
- A UI test taps every pad of every kit in the middle, near two opposite corners and in the gaps, and checks that exactly that pad registered one hit (`-padHitCounts YES` exposes each pad's hit count to the test).

## iCloud sync (owner request)

- **What:** projects sync through the person's own iCloud, in the CloudKit **private database** (only they can read it; the developer has no access, and nothing runs on a server of ours). Built on `CKSyncEngine` (iOS 17), which handles scheduling, retries, resuming after the app is killed, and account changes.
- **Shape in iCloud:** one zone ("Projects"). Each project is a `Project` record (its project.json as an asset, a manifest of its audio files, and its last-edited time). Each audio file is its own immutable `AudioFile` record named `<project>.<remoteID>`. A file that changes gets a new remote ID and record, and the old one is deleted. So a slider change sends a few KB, and re-recording sends only that track. Tracks, Clean Up renders and binned tracks sync. Waveform caches, scratch recordings and splice temps don't sync; waveforms are rebuilt from the audio.
- **Audio format in transit:** Apple Lossless at 24 bits (about half the 32-bit float file, exact to 24 bits). A take with samples beyond full scale, which 24-bit can't hold, travels as the original CAF.
- **Change detection:** saves to the project store trigger a scan, 1.5 s after the last save. A scan compares each project.json hash and each audio file's size and modification time with the ledger of what iCloud has. Opening and closing a project without editing no longer bumps its last-edited time.
- **Conflicts:** per project, the newest edit wins. An update for a project that's open is applied when nothing is playing or being saved, if the project hasn't been edited; if it has, the person is asked which version to keep. An update is applied only once all of its audio has arrived. Missing audio is fetched directly; audio that no longer exists is dropped, so an update can't wait forever.
- **Deletes:** deleting a project for good from Deleted Projects deletes it, and its audio, in iCloud and then on the other devices. Moving a project to the bin syncs as a normal edit.
- **Off by default** while it's tested on real devices (Settings → Sync with iCloud). Signing out of iCloud stops sync; signing in to a different Apple Account turns it off and says why. Projects on the device are never touched. If the person deletes the app's iCloud data in iOS Settings, sync turns itself off instead of uploading everything again.
- **No push notifications yet:** another device's changes are picked up when the app comes to the front and when a project is opened. Push would need the Push Notifications capability; it can be added later for instant updates.
- **Environment:** the entitlements file says Development, which is what a run from Xcode uses. Signing for TestFlight and the App Store changes it to **Production** (seen in build 124), where record types are never created by themselves. So sync in TestFlight only works once the types are deployed: CloudKit Console → Deploy Schema Changes to Production. The steps are in `docs/app-store.md`.
- **Signing:** the CI archive is unsigned, so the workflow signs the entitlements in ad hoc before export (export re-signs for distribution and keeps them). It also enables iCloud on the App ID through the App Store Connect API. The container `iCloud.<bundle ID>` is created by automatic signing, or once by hand in the developer portal.
- Privacy policy, support page and listing were updated (CLAUDE.md §14). App Privacy stays "Data Not Collected". The privacy manifest now declares the file-timestamp API (reason C617.1), which is used to spot changed audio files.
- **Until the iCloud container is set up** on the App ID (a one-time step in the developer portal; the App Store Connect API key can't create containers), a build without iCloud can be exported by ticking `allow_without_icloud` on a manual run (a failed export otherwise fails the run). In that build `FTCloudSyncAvailable = false` in Info.plist hides the switch, so a build is never blocked and never crashes for lack of the entitlement.
- **Safety review (owner: "I care about the projects on my phone").** Hardened before device testing:
  - A project already on the device is replaced only by a strictly newer edit from another device. Ties and older copies (including the device's own upload echoing back) leave the local version alone and re-send it.
  - Before sync replaces or removes anything (a project deleted on another device, audio replaced by a newer take, a dropped track), the old project.json and files are copied to Application Support/SyncBackups/<date>/<project>/ and kept for 30 days.
  - Only audio files this device knows were already in iCloud can be removed by an incoming update. Audio that never uploaded is never deleted.
  - A project that's missing from disk without having been deleted by the person is never passed on to iCloud as a deletion, even a single one, and the status says so.

## Track list scrolling (owner: couldn't scroll to the bottom of the last track)

- A vertical drag that started on a waveform didn't scroll the list. On iOS 18 and later, SwiftUI's drag and magnify gestures inside a ScrollView stop it scrolling. On iOS 18+ the waveform scrub and the pinch zoom are now UIKit recognizers (`UIGestureRecognizerRepresentable`): the scrub pan only begins on a sideways movement, and the pinch needs two fingers, so vertical drags always reach the list. The list holds still while a scrub is in progress. iOS 17 keeps the SwiftUI gestures. A UI test with four tracks drags up on a waveform and checks that the last track comes into view (it failed before this fix).
- **Root cause, found by a UI test reporting the list's frame:** the list had `.scrollBounceBehavior(.basedOnSize)`. SwiftUI compared the cards' height (592 pt for four Simple tracks) with the scroll view's full frame (626 pt, which includes the area under the navigation bar), decided they fit, and disabled scrolling, though the last card ran ~70 pt past the visible area. The list now always scrolls. The UIKit scrub and pinch stay, since they keep vertical drags on waveforms going to the list.
- **Actual root cause, found by a diagnostic UI test that switched each gesture off in turn:** the cards' press-and-hold to move or delete (a SwiftUI `LongPressGesture` sequenced with a drag) stopped the ScrollView from scrolling at all on iOS 26. Switching off only that gesture made the list scroll; switching off the scrub, the tap or `scrollDisabled` didn't. On iOS 18+ the hold is now a UIKit long press (`HoldAndDrag`: 0.2 s within 12 pt, then follows the finger), which fails as soon as the finger moves first, so the list scrolls. Moving and deleting tracks work as before. `.basedOnSize` was removed as well, so the list can always scroll.

## Audit fixes

- **Opening a project doesn't start the audio hardware.** The engine used to be connected to the output and prepared while the project screen was being built. In one walkthrough on a simulated iPhone SE the app died right there, after the red button was tapped on an empty list. iOS ends an app whose audio service doesn't answer in time, and Swift code can't catch that. The engine is now connected to the output by the first play, take, click or pad, once the audio session is active, so a service that isn't there shows the usual "couldn't start" message. A phone without a usable output, or a microphone whose sample rate just changed with the headphones, gives that message or a fresh engine too, instead of an exception that ends the app. It also cured a first take that failed: in the stress sessions, where echo cancellation is on, every full run so far had said "The microphone couldn't start" at the first take and made no microphone takes after that. They now make real ones in all 500 sessions, which is why they take about twice as long.
- **The audio hardware rests when nothing plays.** After 30 s with nothing playing, recording or clicking (and at once when the app goes to the background), the engine stops; if the microphone had been set up, the engine is rebuilt without it so the microphone indicator goes off. Closing a project deactivates the audio session, so other apps' music can resume. The cost: the first punch-in after a rest isn't seamless (the microphone is set up again, as for the very first take).
- **Export matches playback.** With Developer Mode off the master plays at unity, and the export now does too.
- **Storage.** A take won't start with under 50 MB free, and a take stops with a message (keeping what was captured) if a write fails. Undo keeps audio for the last 20 audio steps (takes, drum renders, deleted tracks); older ones are dropped with everything before them. The privacy manifest declares the disk-space API (reason E174.1).
- **Long takes.** Clean Up renders in batches of up to four 8–60 s segments and writes each batch out, instead of holding the whole take in memory. Drum tracks are still rendered in memory.
- **The click can't end up late.** If the main thread stalls long enough for the click to run dry, the missed chunks are skipped and the next one is placed at its exact time.
- **Closing mid-save.** A screen that closes while a take is being saved only saves it; a screen opened on the same project meanwhile waits for that save instead of saving the same take twice. Opening a project no longer deletes temp files in its initializer (SwiftUI can build a model it never shows); temp files are cleaned when the screen appears, and only if older than a minute.
- **Stopping during a count-in** leaves no undo step and keeps the track's Clean Up render.
- **iCloud sync:**
  - A project record is sent only after all the audio it lists is in iCloud, and replaced audio is deleted from iCloud only after the project record that stops using it is saved.
  - Audio missing from iCloud never causes anything to be removed on a device; the update waits (dropped after a day if the project already exists there).
  - Only projects permanently deleted on a device are deleted from iCloud; a project merely missing from disk never is.
  - A delete arriving from another device doesn't remove a project that has edits iCloud never received.
  - Send errors show in Settings instead of "Syncing…".
- **CI:** only pushes to the default branch ship to TestFlight; other branches run the tests.
- **Store listing:** the subtitle and keywords no longer use "Voice Memos" (an Apple trademark).

## Crash at the start of speaker takes (found by the stress tests)

History: voice processing is gone since, see "Recording through the speaker".

- The 500-session stress run crashed in every batch at the same place: `AVAudioInputNode.setVoiceProcessingEnabled` called from `MixerEngine.prepareInput`, when a take needed echo cancellation switched on an engine that had already been used. The engine's input and output are torn down inside that call while parts of them are still referenced.
- Echo cancellation is now only ever switched on, and only on an engine that has never run. Any change (on for a speaker overdub, off again afterwards) starts from a fresh engine, and the project's audio and settings are loaded into it again. The cost is a slightly longer pause before a speaker overdub starts and after it ends.

## Export and Clean Up stuck "in progress" (found by the stress tests)

- The task that copies progress to the screen wrote one last value after the job had finished and cleared it. Export then stayed on "Exporting…" (the sheet's Done button is disabled while exporting, and further exports are refused), and a track stayed on "Cleaning…", which also blocks undo. Both now stop as soon as they're cancelled.
- If the microphone has no usable format (just after a route change), the take is recorded on a fresh engine instead of failing with "No microphone is available".

## Stress tests

- `FourTrackAppTests/StressTests.swift` runs up to 500 seeded random sessions against the project model (every fifth with the real screen drawn). They take about half an hour, so CI skips them unless the iOS workflow is run by hand with `only` set to `FourTrackTests/StressTests`.
- Finding: "export didn't finish" (88 of 486 sessions in the full run) was the test, not the app. The stress test runs as an async test, so it executes as a main-queue job, and a run loop spun inside a main-queue job doesn't drain the main queue: the app's main-actor work (an export clearing its progress, a save finishing) waited until the test next suspended. The test's waits now also suspend. Two real bugs were found on the way and fixed: the progress poll wrote one last value after an export or Clean Up finished (the next export then did nothing, and Clean Up stayed on "Cleaning…", blocking undo), and long background jobs shared Swift's small thread pool (they now run on GCD queues).

## Full audit, fixed December 2026

What changed in behaviour after the full code audit and usability walkthrough. Where an older entry above says something else, this section is what the app does.


### Recording and saving

- **The end of a take is kept.** Stop ends playback and shows the take as stopped at once, but the microphone runs on for the route's delay plus a moment (at most 1 s), because the last note arrives late. The take then ends exactly where Stop was pressed. A call, unplugged headphones or closing the project ends it immediately.
- **Every take has its own scratch and marker files** (`.recording-<id>.caf` and `.json`, plus `.played` and `.dry` for a take through the speaker), so saving one can't touch another. The old single names are still recovered.
- **A take that can't be saved is never lost.** Pressing record saves it first and says so, and that press does no more: the next one records. If that would replace the take that was just saved, the record-over question comes again. Without enough storage, recording is refused with a message; if it fails for another reason, it's set aside (`.kept-recording-<id>`), recording goes on, and it's tried again when the project next opens.
- **Recovery never replaces anything newer.** If the track's audio changed since the take, or its marker is missing, the take gets a free track named "Recovered Take". If all four tracks are in use, it's kept and a message says so.
- **The recovery copy goes only after the project is saved.** If the app dies in between, the take that is already in its track is attached, not added a second time.
- **Storage check (replaces the plain 50 MB check):** saving a take copies the whole track, so a take needs room for that copy plus 50 MB. It's checked before recording and every 5 s during it.
- **Missing microphone audio becomes silence.** If the iPhone drops microphone audio, the same length of silence is written, so the rest of the take stays in time, and a short note says the microphone cut out.
- **Interfaces with several inputs are recorded as the sum of all their inputs**, so an instrument is heard whichever socket it's in.
- **The line above the record button always says what it will do:** "Records on Track 2", "Replaces Guitar from 0:00", "Adds to Guitar from 0:19".
- **"Record over?" is asked once ever**, the first time Record from a stop would replace audio. Punching in while the song plays never asks. "New Track" isn't offered when all four tracks are in use. Drum takes ask too, because a second pass replaces the first; "New Track" then records on a drum track that is still empty, with its own kit, or adds one with the same kit and pad sounds. A drum take whose sound couldn't be made yet (no storage, say) counts as a take, so its track is never used or switched to audio as if it were empty.
- **Undo of a take goes back to where it began.** Undoing a take (microphone or drums) from a stop puts the playhead where that take started, so undo and record does it over in the same place. Redo, and undo of anything else, leave the playhead alone.
- **Double tap on record:** a second tap within 0.4 s of the take starting doesn't stop it.
- **Muted tracks run along silently during a take**, so unmuting one or clearing a solo mid-take brings it in on time.
- **Calibration can't be disturbed:** play, record and seeking wait while the clicks are measured.
- **A newer version from another device** replaces an open project that hasn't been changed. If it has been changed, the app asks which version to keep. It never happens while playing, recording or saving.

### Drums, undo, Clean Up and mixing state

- **Drum takes survive a crash too.** While drums are recorded, the hits so far are written to `.drum-take-<id>.json` in the project folder about once a second (it never syncs). If the app dies, the next open puts them into their track as one undo step, or into a new track called "Recovered Take" if that track has changed since. At Stop the project is saved right away with the hits marked as not rendered, so a render that didn't finish is done again on the next open.
- **A pad played just before the first beat counts.** Hits in the last 150 ms of the count-in (at most half a beat) are recorded on the first beat. Earlier ones only sound. On Bluetooth headphones with a longer delay than that, hits up to that delay ahead of the beat (as heard) are kept too: a strict limit would drop the first hits of a take without a count-in.
- **Recording over drums goes by what you hear.** With Quantize on, old hits stay or go by where they are heard, not where they were played, and the take ends with what the headphones had played when Stop was pressed.
- **Picking another quantize grid keeps the drums' own tempo.** Only turning Quantize off and on moves them to the metronome's current tempo.
- **Drum changes can follow each other.** Kit, pad sound and quantize can change while the last render still runs; renders take turns. While a take is being saved, those changes, track type, Add Track and permanent deletes wait.
- **A drum take that changes nothing is no undo step** (stopped in the count-in, or nothing played where nothing was), and redo still works after it.
- **Undo of a step without audio never touches audio.** A take or Clean Up that finished after a slider move or a mute stays when that move is undone.
- **Undo is all or nothing.** If the current audio can't be kept (no storage), undo changes nothing and says so. If the audio before a change can't be kept, the change still happens and the history starts over after it.
- **Undo and redo delete audio only after the project is saved.** Until then the project on disk may still list it, so being killed right after an undo loses nothing.
- **Undo and redo count as new edits** for iCloud sync, so other devices get the audio that came back. An edit is always dated later than the one before it, even if the device's clock is behind.
- **Undo and redo say what they did** for a moment ("Undid Recording"). Metronome changes stay in the history.
- **M, S and Q explain themselves once,** in one line the first time each is used. Show Tips Again brings the lines back.
- **Clean Up that is on always gets finished.** If the app closed before it was done, or undo went back to before it was, it's made again when the project opens. If it finishes while a take is recorded, the track you play along with doesn't change until the take stops.
- **Finishing Clean Up is not an edit.** Clean Up that is made again when a project opens, after an undo or for an export keeps the project's last-edited time, so opening a project never makes it look newer than a take recorded on another device. Clean Up the person switches on, or that follows a new take, belongs to that edit.
- **Leaving Mixing on another track's page arms that track,** so Record goes onto the track you were working on. Not if the armed track is empty and that one has a take: Record then stays on the empty track. The master page doesn't count.
- **When the track shown in Mixing goes away** (deleted, or its lane undone), Mixing shows the armed track, and the ⋯ menu and Record are about that one too.
- **The drum pads come back** when a drum track is added or the drum track that's already armed is tapped. Otherwise hidden stays hidden while switching tracks.
- **Drum tracks are numbered:** "Drums", then "Drums 2".
- **A resting metronome starts again with one tap.** After the song stopped the click, a tap turns it back on instead of moving to Silent. (Replaces "Turning it off and on restarts it".)
- **Moving a Tone slider only takes back its own band.** The other two keep their Developer Mode values. (Changes "drops that section's override" for Tone; the other sections are unchanged.)
- **Input gain only counts while Developer Mode is on.** The value is kept for when it's turned on again. (Changes "overrides, input gain and metronome settings are kept and overrides still apply": nothing on screen shows an input gain.)
- **A track recovered in Simple Mode comes back without mute, solo or effects** that Simple Mode has no control for.
- **With Developer Mode on, the meters rest** about a second after everything has gone quiet, so an open project doesn't keep redrawing.

### Projects, bins and importing

- **The two bins have their own names.** The home screen's bin is "Deleted Projects" and a project's own is "Deleted Tracks" (both were "Recently Deleted"). The empty home bin says where to look for a deleted track.
- **What iCloud sync replaced can be recovered.** Deleted Projects also lists the 30-day safety copies ("Replaced by iCloud, 2 days ago"). Recover brings one back as a new project called "<name> (Recovered)" next to the current version. Delete erases it, after asking.
- **Projects that can't be read are shown, not hidden.** A project.json that is damaged, or has a track type this version doesn't know, appears as a "Couldn't open" row. It can't be opened or changed, only deleted after a question. Unknown settings (audio route, Developer Mode values, metronome) fall back to their defaults. A deleted track this version can't read is kept in the file as it is.
- **Deleting or recovering a track never leaves audio unreachable.** The audio gets its new name as a hard link, project.json is saved, and only then does the old name go. The store saves the project itself; if that fails, nothing has changed.
- **Imports go through a temporary file.** The list is covered while a recording is converted. The project is then read from disk again and the first free lane chosen, all in one step.
- **The red button's empty projects clean up after themselves.** Backing out before anything was recorded (a refused microphone, say) removes the project it made, unless it was renamed or holds any audio. Never while its screen hasn't opened yet. Projects made with New Project stay. One that was still open when the app closed goes at the next launch (iOS closes the app when its microphone access is changed in Settings). Sync dates such a removal at the project's last change, so a take recorded into it on another device brings it back.
- **A song shared from Four-Track back into Four-Track** gets "This Song Is Already in Four-Track" instead of the import question. Import Anyway still adds the finished mix as one track.
- **No recording into temporary storage.** If the projects folder can't be created, the app says so and doesn't record. Projects that earlier versions put in temporary storage are moved back at launch.
- **Shared-in copies older than a day are cleared at launch**, if the import was never finished.
- **The New Project bubble's text stops growing at XXXL**, because the bubble is as wide as an alert. It scrolls when the keyboard leaves little room.

### iCloud sync

- **Sync and the open project** (replaces 'waits until it's closed' under Conflicts): an update for a project that's open but not edited is applied right away, or as soon as playback stops, and the screen reloads. If it has edits, the person is asked. 'Use Newer Version' keeps a copy of this one; 'Keep This One' counts at once: this version is saved as the newest edit and sent, even if this device's clock is behind. While the question is open, neither version replaces the other in iCloud. Closing the project without answering lets the newest edit win, with a copy of the other version kept.
- **'Use Newer Version' while it's still downloading** is remembered. The person is asked again once the audio is here. If they close the project first, the chosen version replaces the one it was chosen over, even if that was edited later. Anything changed or binned here after the choice stays.
- **Another device finishing Clean Up on a take from here is not a newer version,** so nobody is asked about it.
- **Updates and deletes from other devices wait while a take or drum render is still being saved**, also when its project is closed and another one is open. What's changed in that project meanwhile (its name from the list, or names, mute, sliders and the mode after opening it again) goes on top once the save is done, in the order it was changed, also if the project has been left again by then.
- **A drum take that was cut short counts as unsent work**, like a microphone take: a delete from another device doesn't take the project away.
- **Sync deletes are dated.** A permanent delete is sent only right after a look at iCloud. If the project was edited on another device after the delete, it comes back instead of being deleted.
- **Sync and missing projects** (replaces the '3 or more, and over half' rule): projects the person deleted for good are always deleted from iCloud, however many. A project that's missing from disk without having been deleted, even one, is never passed on as a deletion, and Settings says so.
- **A different Apple Account turns sync off** and says why, so one person's projects are never copied into another account without being asked. Turning the switch on again copies them. Signing out and back in to the same account carries on without uploading everything again.
- **iCloud data gone:** sync turns itself off, whatever the reason CloudKit gives, when a fetch says the zone was deleted. Uploading again what someone may have deleted on purpose would be worse; the projects are still on the device, and switching sync on again uploads them. Whenever sync turns itself off, Settings keeps the reason, also after a restart, until the switch is used again. If a send finds the zone missing without the person having deleted it, every project is uploaded again with its audio.
- **Missing takes in sync:** a project that isn't on this device yet is made after ten minutes with the takes that are in iCloud, and the status names it until the rest arrives. A project that's already here is never changed for lack of audio; that update is dropped after a day.
- **Lost audio comes back:** if a track's file disappears from this device while the project still uses it, iCloud's copy is kept and downloaded again.
- **Same edit, other audio:** if iCloud has the same edit of a project with a different audio file behind it, that audio is downloaded and applied (this device's goes to the safety copies) instead of being taken for the same take.
- **Projects saved by a newer version** of the app that this one can't read are never overwritten. This device stops sending that project and asks for an update; other projects keep syncing.
- **Safety copies are whole projects.** They're made before anything is replaced or removed; if a copy can't be made, nothing changes and the update waits. Every version that differs in more than the playhead, the edit time or being in the bin is copied, also when only its mix or names changed. They can be recovered as a new project from Deleted Projects, and go after 30 days, checked every time the app is opened, whether sync is on or not. When another device sends many changes, only the newest 10 versions that merely passed through this device are kept, plus every one with a take that is in no newer copy.
- **Edit times never go backwards** on a project (`Project.markEdited()`), so a phone whose clock is behind can't lose an edit made on top of a newer-dated version. Two devices edited at the same time, one with a clock that runs ahead, still go by the clock; the losing version stays in the safety copies.
- **Leaving the app** asks iOS for background time to compress and send a take that was just recorded.
- **Audio in transit:** if the Apple Lossless copy can't be written (no space, or the take can't be converted), the original CAF is sent instead.

### Export and sound

- **Output sits 1 dB below the limiter.** The main mixer runs at -1 dB in playback and export, so converting to 44.1 kHz or AAC has room for peaks the limiter can't see. The metronome click is 1 dB quieter too. The master meter still reads the limiter.
- **Reverb rings out in exports.** The tail is rendered until it falls below -70 dBFS, at most 8 s, with a short fade, instead of a fixed 2 s. Without Space, an export ends 0.1 s after the last take.
- **Export waits for the finished sound.** It first waits for a take that's still saving and for Clean Up, and starts Clean Up on tracks that have it on but were never cleaned. If Clean Up fails, the export goes ahead with the original sound and says which track.
- **A damaged or missing take stops the export** with a message naming the track, instead of leaving it out. A muted track isn't checked for a mix.
- **Exported tracks with the same name are numbered** ("Song - Drums 2"), and Export All Tracks goes in lane order.
- **An export can be cancelled.** Whatever was written is deleted, and nothing is shared.
- **Export screen: Name row.** Editing it renames the project; the exported file takes that name. Until something is typed it follows the project, also when another device renames it.
- **Export screen: a line under Export Mix names what is left out** (muted tracks, or everything but the soloed ones). It shows only when something is.
- **Export format in the export screen.** With Developer Mode on, Format and Sample Rate can be changed there too (same settings as before). With it off, the line about the format also says that WAV is in Developer Mode.
- **Songs shared back into Four-Track are recognised.** The app keeps the name, size and a checksum of its last 50 exports on the device, so its own file isn't offered as an import.

### Project screen

- **The transport says what Record will do.** One quiet line sits above the red button ("Replaces Guitar from 0:00") and keeps its room while recording, so nothing moves. The first time Record would replace a part, a question offers New Track (default), Record Over or Cancel.
- **Song position bar.** Under the time readout is a thin bar with the song's length. Drag anywhere on the readout or bar, sideways, to move through the whole song. It is hidden while the project is empty and while recording. The transport is no taller than before: the play row and gaps gave up the space. Mixing and the drum screen show the same bar without the readout (not on the drum screen of short phones or in landscape, where the pads need the room).
- **Tips moved to the bottom of the screen** (above New Project, above the transport, beside it in landscape; over the slim lanes on the drum screen), and only the bubble takes taps. They stay until dismissed with VoiceOver, Switch Control or accessibility text sizes, and VoiceOver has its own wording. New tips: add a second part (first after the first take), try a take again, Clean Up is for voices, Bluetooth delay, bring the pads back, pinch to zoom. The hold-to-move-or-delete tip waits until two tracks have takes. The Clean Up and Bluetooth tips skip the 25 s spacing because they only help at that moment.
- **A screen that goes away only takes its own tips along,** so a tip the next screen has just asked for still appears.
- **The Bluetooth pop-up is now a tip**, shown before recording along with another part instead of over the first take.
- **The project title is the system's own**, so it shortens to the room between the buttons. Tapping it opens a small menu with Rename Project, one tap more than before.
- **The ⋯ menu can move and delete tracks.** A section named after the armed track (or the one shown in Mixing) has Move Up, Move Down and Delete, for anyone who can't or doesn't know to hold and drag. The Clean Up entry is gone; the button on the track does the same.
- **Recently Deleted inside a project is now called Deleted Tracks**, to tell it apart from Deleted Projects on the home screen.
- **Simple Mode stays one two-way switch** in the ⋯ menu, now with a second line that says what the other mode has.
- **Touch areas on the track cards fill the left column.** M, S, Clean Up and the name look the same, but their touch areas reach the card's edge and halfway to each other. Tapping the name of a track that isn't armed arms it, as before; so does the rest of the card.
- **The armed track is always on screen.** The list scrolls to it when a project opens, the phone turns, a track is added or armed, and a take starts. When it's the last one, Add Track below it is shown too.
- **Record and Mixing can't be switched while a take is starting,** recording or being saved, because Mixing has no Stop button.
- **While a tip is up, the track list has extra room at its end**, so the last card can be scrolled clear of it. A tip that waits to be dismissed shows an x.
- **With VoiceOver on, the red button on the home screen waits two seconds** after the project opens before it records, so the microphone doesn't hear the new screen being read out.
- **In landscape the delete bin rises over the transport**, not over the lower track cards.
- **Half-height sheets have a thick material background** (Export, Deleted Tracks, Import), because the record button and transport showed through thinner glass.

### Mixing, metronome and drum screen

- **Metronome settings live with the metronome.** Tapping the tempo number opens a small sheet, which stays open when the phone is turned: tempo wheel, Tap (tap tempo), time signature, count-in, click volume and the arrows' step. They are still kept per project. The "Metronome (This Project)" section is gone from Settings, which now holds only app-wide choices. (Replaces the Project Settings line under the metronome.)
- **Holding a tempo arrow** still steps 1 BPM at a time, but the first steps come about a third of a second apart so you can stop on a number, then it speeds up. With VoiceOver, swiping on the tempo changes it by 1 BPM and the arrows take the big step.
- **The tempo and time signature are not faded when the metronome is off**, since they still work. While Click is on but resting after the song stops, the metronome button goes quiet instead, and one tap starts it again.
- **Metronome in Mixing:** its button appears in Mixing's transport while the metronome is on, so the click can be turned off there.
- **Mixing pages start with Level.** Volume is the control used most, so it comes first instead of last. The other sections keep their order.
- **A silent track says why in Mixing.** The card at the top shows "Muted. Tap to unmute" or "Silent: Vocal is soloed. Tap to turn solo off" only when the track can't be heard. There is still no permanent M button in Mixing.
- **Track screen in landscape:** the red button gets smaller (70 pt, then 50 pt) when the full transport doesn't fit: mostly with a drum track selected, whose tab needs room. It was partly off the screen.
- **The keyboard never changes the project screen's layout.** On an iPhone SE it left an area wider than tall, so the screen turned to its landscape layout and the rename box closed at once: tracks couldn't be renamed there.
- **The project screen shows the rename box, not the track's card,** which is rebuilt when the phone turns: the box closed and what had been typed was gone.
- **M, S, Q and the kit on the drum screen, and S in Mixing, have larger touch areas** than they look, as on the track cards. A tap just above M used to put the pads away.
- **A pad's sound sheet has a Cancel button in landscape on a phone,** where it fills the screen and there's nothing to swipe away.
- **An empty projects list in landscape** shows its text without the symbol. **New Project stands beside the red button in landscape** (with or without projects): floating over the list it covered most of what was left of it with large text.
- **An empty projects list with text above the default size** is laid out by the app instead of the system's empty view. That view picks its layout by the height it gets, which depends on the large title: with large text, turning the phone sideways and back hung the app, every time in the walkthrough.
- **Turning the phone in Mixing starts the sliders at the top again.** Keeping the pages alive across the turn is known to leave them between two tracks on older iOS versions, which is worse.
- **Mixing in landscape:** the track card and transport sit in a column on the left (350 pt) and the slider pages on the right. On an iPhone SE that leaves too little width for three kit names side by side, so the kit is a menu there.
- **Drum screen in landscape:** the handle, name, kit (as a menu), M, S and Q sit in one line that stays put above the transport; only the track rows scroll. Below the rows they were out of sight with four tracks.
- **Nothing to revert, no Revert button.** In the pad sound sheet it appears once the sound differs from the kit's, like Hold to Compare.
- **Drum screen on short phones (iPhone SE and mini):** with under 650 pt of height the track rows, gaps and transport get slimmer and pads can shrink to 56 pt, so four tracks fit. If there is still too little room, only the track rows scroll.
- **Drum screen in landscape:** the transport stays pinned below the scrolling left column, so play and record are always on screen, with a slightly smaller record button on phones. Swiping down on the drum header still puts the pads away; inside that column it counts only when the column is scrolled to its top, except on the handle, where it always works.
- **Slim track rows on the drum screen:** press and hold gives Rename, Mute or Unmute, and Delete Track (it was Delete Track only). Tapping the drum track's name in the header renames it, but not during a take.
- **Swipe back stays off while pads are on screen**, now also for iOS 26's swipe from anywhere, not just the edge.
- **Pads with VoiceOver:** a touch plays the pad straight away (direct touch, silent on touch). "Adjust sound" is still an action on each pad.
- **"Custom" is shown per EQ band**, only on the bands whose Developer Mode values differ from their slider.
- **Text on light pad colours** (yellow, orange, teal) is black, as M and S are when lit.
- **The Developer Mode setting is called "Warmth"** (it was "Warmth Macro").
- **Settings can't be closed while latency calibration is running.**

### CI, tests and policy

- **CI runner:** the workflows run on `macos-26` (Xcode 26). GitHub keeps one major Xcode per macOS version, so Xcode 27 never appears there; it is on a separate runner, `xcode-27`. The iOS workflow has a `runner` choice to try it by hand, and the default has to change before April 2027, when Apple requires the iOS 27 SDK. (Corrects the 'SDK' entry that says CI switches by itself.)
- **Only the default branch ships.** Pushes to it go to TestFlight as before. A manual run uploads only from that branch, with the upload box ticked and every test run.
- **A failed export fails the run.** A build without iCloud is exported only when signing names iCloud as the reason and `allow_without_icloud` is ticked by hand. (Replaces the automatic fallback in 'Until the iCloud container is set up'.)
- **Workflow logs hold no private details:** the crash workflow prints counts, app version and exception type only, and the app-record check asks about one bundle ID and prints found or not found. Read the reports themselves in App Store Connect.
- **App Store Connect calls use no installed packages:** `scripts/asc.py` signs the token with `openssl`. Secrets are set only on the steps that need them, and only the Screenshots workflow may write to the repository.
- **The microphone test runs with every push** and fails if recording doesn't start or comes out empty. It is skipped only where the simulator has no microphone or isn't allowed to use it, and CI warns about a skip.
- **Product → Test runs the core tests too.** The stress sessions and the screenshots skip themselves unless `STRESS=1` or `SCREENSHOTS=1` is set. A stress batch that runs out of time now fails, and screenshots are committed only when all six were taken.
- **Privacy policy, December 25, 2026:** says the microphone can stay on while a take is played back and for up to 30 seconds after everything stops, and describes the 30-day safety copies sync makes, including the limit of ten. The support page and review notes match.
- **iCloud environment:** CI prints which CloudKit environment the exported app uses. The 'Environment' entry, which says TestFlight uses Development, may be wrong, because Apple sets this again at export: correct it once the first notice is in.
