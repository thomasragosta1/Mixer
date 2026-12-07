#!/usr/bin/env python3
"""Validate Fauna/Resources/animals.json.

  python3 scripts/validate_content.py           # structure only
  python3 scripts/validate_content.py --online  # also check every Wikipedia title has a photo
"""
import json, re, sys, urllib.error, urllib.parse, urllib.request
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GROUPS = {"mammal", "bird", "reptile", "amphibian", "fish", "insect", "marineInvertebrate"}
REGIONS = {"arctic", "naEast", "naWest", "centralAmerica", "southAmerica", "europe", "africa",
           "asia", "oceania", "antarctica", "openOcean"}
STATUSES = {"LC", "NT", "VU", "EN", "CR", "EW", "EX", "DD", "NE"}
TEXT = ["name", "scientificName", "wikipediaTitle", "range", "tagline", "lede", "home", "life",
        "remarkable", "outlook", "didYouKnow", "anatomy", "family", "people", "relatives"]

def fail(msg):
    print("ERROR:", msg); fail.count += 1
fail.count = 0

def has_text(d, keys):
    """The app decodes these as required strings: one missing key stops the whole library loading."""
    return isinstance(d, dict) and all(isinstance(d.get(k), str) and d[k].strip() for k in keys)

animals = json.loads((ROOT / "Fauna/Resources/animals.json").read_text())
ids = set()
for a in animals:
    aid = a.get("id", "?")
    if aid in ids: fail(f"{aid}: duplicate id")
    ids.add(aid)
    if not isinstance(aid, str) or not re.fullmatch(r"[a-z0-9]+(-[a-z0-9]+)*", aid): fail(f"{aid}: id must be lower-case words joined by hyphens")
    for k in TEXT:
        if not isinstance(a.get(k), str) or not a[k].strip(): fail(f"{aid}: missing {k}")
    if a.get("group") not in GROUPS: fail(f"{aid}: bad group {a.get('group')}")
    if not a.get("regions") or not set(a["regions"]) <= REGIONS: fail(f"{aid}: bad regions {a.get('regions')}")
    if a.get("status") not in STATUSES: fail(f"{aid}: bad status")
    c = a.get("coordinate", {})
    if not (-90 <= c.get("latitude", 999) <= 90 and -180 <= c.get("longitude", 999) <= 180): fail(f"{aid}: bad coordinate")
    if not (0 < a.get("mapSpan", 0) <= 180): fail(f"{aid}: bad mapSpan")
    facts = a.get("facts", [])
    if len(facts) != 4: fail(f"{aid}: needs 4 facts")
    for f in facts:
        if not has_text(f, ("label", "value")): fail(f"{aid}: every fact needs a label and a value")
    q = a.get("quiz", [])
    # Exactly three, as the tests require (ContentTests.testEveryAnimalHasThreeQuestions).
    if len(q) != 3: fail(f"{aid}: needs 3 quiz questions")
    for i, qq in enumerate(q):
        ch = qq.get("choices", []) if isinstance(qq, dict) else []
        # Distinct whatever the capitals, and none of them blank: the tests compare them that way.
        if (len(ch) != 4 or any(not isinstance(x, str) or not x.strip() for x in ch)
                or len({x.strip().lower() for x in ch}) != 4):
            fail(f"{aid}: quiz {i} needs 4 distinct choices")
        if not has_text(qq, ("prompt", "explanation")): fail(f"{aid}: quiz {i} incomplete")
    ch = a.get("charities", [])
    if not ch: fail(f"{aid}: needs a charity")
    for c in ch:
        if not has_text(c, ("name", "url", "blurb")): fail(f"{aid}: every charity needs a name, a url and a blurb")
        elif not c["url"].startswith("https://"): fail(f"{aid}: charity url must be https")
    words = sum(len(a.get(k, "").split()) for k in
                ["lede", "home", "anatomy", "life", "family", "remarkable", "outlook", "people", "relatives"])
    if not 600 <= words <= 1200: fail(f"{aid}: article is {words} words; aim for 4-5 minutes (650-1100)")

# Names and Wikipedia titles are keys elsewhere (photos.json is keyed by title), so two animals
# can't share one, whatever the capitals.
for k in ("name", "wikipediaTitle"):
    seen = Counter(a[k].strip().lower() for a in animals if isinstance(a.get(k), str))
    for v in sorted(v for v, n in seen.items() if n > 1): fail(f"duplicate {k}: {v}")

# Repeated facts: a sentence whose key words mostly reappear in another sentence of the same
# article usually says the same thing twice. Warnings only, since some overlap is natural
# (an opening line that previews a fact, say); look at each one.
STOP = set("the a an and or of to in on at for with by from as is are was were be been its it their they "
           "this that these those which who can may also than then into over about up out only more most "
           "some many much very such not no but if so all each other one two three has have had do does "
           "it's just even like around while when where how what why there here because".split())
SECTIONS = ["lede", "home", "anatomy", "life", "family", "remarkable", "didYouKnow", "relatives", "people", "outlook"]
def keywords(s):
    return {w for w in re.findall(r"[a-z0-9]+", s.lower()) if w not in STOP and len(w) > 2}
repeats = 0
for a in animals:
    sents = [(k, s.strip()) for k in SECTIONS
             for s in re.split(r"(?<=[.!?])\s+", a.get(k, "").replace("\n\n", " ")) if len(s.split()) >= 5]
    for i in range(len(sents)):
        wi = keywords(sents[i][1])
        for j in range(i + 1, len(sents)):
            wj = keywords(sents[j][1])
            shared = wi & wj
            if wi and wj and len(shared) >= 5 and len(shared) / min(len(wi), len(wj)) >= 0.7:
                repeats += 1
                print(f"WARNING: {a['id']}: possible repeat\n  [{sents[i][0]}] {sents[i][1]}\n  [{sents[j][0]}] {sents[j][1]}")

print(f"{len(animals)} animals, {sum(len(a['quiz']) for a in animals)} questions, {repeats} possible repeated facts")
print("groups:", dict(Counter(a["group"] for a in animals)))
print("regions:", dict(Counter(r for a in animals for r in a["regions"])))

if "--online" in sys.argv:
    import time
    # Wikipedia rate-limits bursts: go slowly, retry 429s, and only fail on real misses.
    for a in animals:
        title = a["wikipediaTitle"].replace(" ", "_")
        url = "https://en.wikipedia.org/api/rest_v1/page/summary/" + urllib.parse.quote(title, safe="")
        req = urllib.request.Request(url, headers={"User-Agent": "Fauna content check (github actions)"})
        for attempt in range(5):
            try:
                data = json.load(urllib.request.urlopen(req, timeout=20))
                img = (data.get("originalimage") or data.get("thumbnail") or {}).get("source")
                if not img: fail(f"{a['id']}: no image for '{a['wikipediaTitle']}'")
                elif "/wikipedia/commons/" not in img:
                    print(f"WARN {a['id']}: lead image isn't on Commons (likely fair use); the app will use the next Commons photo")
                else: print(f"ok  {a['id']:28} {data.get('title')}")
                break
            except urllib.error.HTTPError as e:
                if e.code == 429 and attempt < 4:
                    time.sleep(2 ** attempt * 2); continue
                if e.code == 429: print(f"WARN {a['id']}: still rate-limited, skipped")
                else: fail(f"{a['id']}: '{a['wikipediaTitle']}' -> {e}")
                break
            except Exception as e:
                print(f"WARN {a['id']}: {e}"); break
        time.sleep(0.6)

if fail.count:
    print(f"{fail.count} problem(s)"); sys.exit(1)
print("Content OK")
