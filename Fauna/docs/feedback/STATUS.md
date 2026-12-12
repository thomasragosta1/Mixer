# Status of TestFlight feedback

Updated 12 December 2026 (checked against App Store Connect: 13 items, no crash reports). Newest first, matching `README.md` (which CI regenerates; this file is kept by hand).

"Live" means the change is in `animals.json`, which the app downloads from this branch, so testers already see it. "Next build" means it's in the app itself and reaches testers with the next TestFlight build.

| Date | Feedback | Status |
|---|---|---|
| 11 Dec | Lynx silhouette "looks like a puppy" | **Fixed, next build.** Replaced with a real lynx side view (PhyloPic, pinned). 77 other silhouettes were also replaced in the same review, and empty margins were trimmed so every animal is drawn at its true size. |
| 8 Dec | The 3 dots in the top right should be vertical | **Fixed, next build.** The menu button shows three vertical dots. Check how it looks on the iOS 26 glass button. |
| 6 Dec | Nile crocodile: "one of which measured… that's the wrong tense" | **Fixed, live.** Now reads "young crocodiles may dig tunnels up to about 3.7 metres long" (12 ft in US units). |
| 6 Dec | Nile crocodile size picture "obviously the wrong way" | **Fixed, next build.** Silhouettes drawn from above (the crocodile, frogs, beetles and others) are turned on their side for length, and the measurement follows the picture as drawn. |
| 5 Dec | "The image gets so blocked" (toolbar buttons over the hero photo) | **Partly fixed, next build.** The four buttons are now one menu button at the top right. **Owner decision:** the photo credit pill and the expand button still sit on the photo. They could move below it, but that adds a line under every hero. |
| 2 Dec | Leafcutter ants: are nurses mentioned earlier? | **Fixed, live.** Now says "nurses caring for the young (the eggs, larvae and pupae)". |
| 2 Dec | Red List scale: sliding across should move between steps, not drag the screen, and stay lit when the finger drifts down | **Fixed, in builds since 2 Dec.** Touching anywhere on the row and sliding lights the step under the finger, and the row never scrolls the page. **Check on a device:** iOS 26's swipe-back from the screen edge may still take a slide that starts on the left-most step. |
| 2 Dec | Grey bar cutting the photo when the app opens | **Fixed, in builds since 2 Dec.** The grey title bar shows only after the photo has scrolled away. |
| 2 Dec | Holding a Red List step should change the heading to that category, in its colour | **Fixed, in builds since 2 Dec.** The heading shows the held step's name in its colour, then returns to the animal's own category on release. VoiceOver users get the same by swiping up or down. |
| 1 Dec | "Special Concern" should be in Least Concern green | **Fixed, live.** Category names in the text are no longer coloured (your 1 Dec request below), so the outlook now says plainly that the IUCN lists the species as Least Concern and that Special Concern is Canada's own listing. Every outlook that quotes a national listing also gives the worldwide category, so the two cannot be confused. |
| 1 Dec | Platypus: "How do they navigate with closed eyes, ears, nostrils?" | **Fixed, live.** Explains that underwater it finds its way and its food with its bill alone, sweeping it from side to side to feel the riverbed and to pick up the faint electric signals of moving prey. |
| 1 Dec | Colour "Near Threatened" (and later category names) in the scale's colours | **Replaced** by your own later request that day: the category is written out above the scale in its colour, and category names in the text stay plain. |
| 21 Nov | Axolotl: what is Nahuatl? | **Fixed, live.** "Nahuatl, the language of the Aztecs, still spoken by more than a million people in Mexico today." |

## Related fixes found while reviewing the feedback

- Across all 411 animals, terms a reader may not know (anatomy, behaviour, place names, other languages) now get a short explanation the first time they appear. 78 glosses and 132 explained terms. Live.
- The quiz's wrong answers were rewritten so the right answer can no longer be picked out by length alone. A test now guards this. Live.
