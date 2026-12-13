#!/usr/bin/env python3
"""Resolves each animal's photo to a freely licensed Wikimedia Commons file, with author and
license, and writes Fauna/Resources/photos.json for the app to bundle. Run in CI (needs network).

Mirrors WikiImages.swift: lead image if it's on Commons, else the article's first Commons image.
Also checks that the 1280px thumbnail URL the app will build actually loads."""
import html, json, re, sys, time, urllib.error, urllib.parse, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
UA = {"User-Agent": "Fauna/1.0 (iOS app build script; https://github.com/thomasragosta1/Mixer)"}

# Set once a request has used up its retries (a server error or a lost connection), and cleared by
# the next request that works: during an outage each further request fails without the backoff.
# The loops below also stop after several animals in a row fail, so a run during an outage still
# ends in minutes with the earlier entries kept, rather than running until the job times out.
gave_up = False
OUTAGE = 5  # animals in a row that fail to load before the run stops asking

def get(url, tries=6):
    global gave_up
    for i in range(tries):
        try:
            data = json.load(urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=30))
            gave_up = False
            return data
        except urllib.error.HTTPError as e:
            if e.code in (429, 500, 502, 503, 504):
                if i < tries - 1 and not gave_up:
                    time.sleep(2 ** i); continue
                gave_up = True
            raise
        except (urllib.error.URLError, TimeoutError, ConnectionError):
            # A timeout or dropped connection is as passing as a 503: try again before giving up
            # on the animal.
            if i < tries - 1 and not gave_up:
                time.sleep(2 ** i); continue
            gave_up = True
            raise
    return None

def plain(s):
    s = re.sub(r"<[^>]+>", "", s or "")
    return " ".join(html.unescape(s).split())

# Commons' author field sometimes carries notes, contact details or a whole derivation history
# rather than a name. These are the names to credit, checked on each file's Commons page.
AUTHOR_OVERRIDES = {
    # Flickr names written in lower case, with the place they were uploaded from.
    "Manta_birostris-Thailand4.jpg": "Jon Hanson",
    "Photinus_pyralis_Firefly_3.jpg": "Art Farmer",
    "Wild_shortbeak_echidna.jpg": "Fir0002/Flagstaffotos",
    "7-Spotted-Ladybug-Coccinella-septempunctata-sq1.jpg": "Dominik Stodulski",
    "Anguidae.jpg": "Marek bydg",
    "Antarctic_krill_(Euphausia_superba).jpg": "Uwe Kils",
    "Antilocapra_americana.jpg": "naturespicsonline.com",
    "Avispa_marina_cropped.png": "Guido Gautsch",
    "Bluefin-big.jpg": "NOAA",
    "Bufo_periglenes2.jpg": "Charles H. Smith",
    "Campagne_HOT_-_Vers_géants_(Riftia_pachyptila)_(Ifremer_00530-64223_-_52381).jpg": "Ifremer",
    "Calumma_Parsonii_Ste_Marie_Madagascar.jpg": "JialiangGao",
    "Crotalus_cerastes_mesquite_springs_CA-2.jpg": "Tigerhawkvok",
    "Distoleon_tetragrammicus01.jpg": "entomart",
    "Dmawsoni_Head_shot.jpg": "Pcziko",
    "Dosidicus_gigas.jpg": "NOAA/MBARI",
    "European_Common_Frog_Rana_temporaria.jpg": "Richard Bartz",
    "Fierce_Snake-Oxyuranus_microlepidotus.jpg": "XLerate",
    "Galapagos_giant_tortoise_Geochelone_elephantopus.jpg": "Matthew Field",
    "Giraffe_Mikumi_National_Park.jpg": "Muhammad Mahdi Karim",
    "Harpia_harpyja_001_800.jpg": "birdphotos.com",
    "Laughing_Kookaburra_1.jpg": "Paulweberphoto",
    "LimacinaHelicinaNOAA.jpg": "Russ Hopcroft, University of Alaska Fairbanks",
    "Monarch_Butterfly_Danaus_plexippus_Male_2664px.jpg": "Derek Ramsey",
    "Nasikabatrachus_sahyadrensis.jpg": "Karthickbala",
    "Pleorodeles_waltl_crop.jpg": "Pengo",
    "Plainfin_Midshipman.JPG": "U.S. Geological Survey",
    "Polyphemus_Moth_Antheraea_polyphemus.JPG": "Stephen Lody",
    "Portuguese_Man-O-War_(Physalia_physalis).jpg": "NOAA",
    "Poʻouli.jpg": "Paul E. Baker, U.S. Fish and Wildlife Service",
    "Pseudoryx_nghetinhensis,_b.PNG": "Silviculture",
    "Pterois_volitans_Manado-e_edit.jpg": "Jens Petersen",
    "Pycnogonida_collage.png": "Romain Sabroux and others",
    "Python_reticulatus_сетчатый_питон-2.jpg": "Mariluna",
    "Pétrel_des_neiges_-_Snow_Petrel.jpg": "Samuel Blanc",
    "Red_kangaroo_-_melbourne_zoo.jpg": "Fir0002/Flagstaffotos",
    "Rhithrogena_germanica_subimago_on_Equisetum_hyemale.jpg": "Richard Bartz",
    "Røyskatt_(Mustela_erminea_erminea),_Lista,_Norway.jpg": "Marton Berntsen",
    "SaltwaterCrocodile('Maximo').jpg": "St. Augustine Alligator Farm",
    "Silurus_glanis_02.jpg": "Dieter Florian",
    "Sockeye_salmon_swimming_right.jpg": "Milton Love",
    "Susa_group,_mountain_gorilla.jpg": "d_proffer",
    "Urania_riphaeus_engraving.jpg": "Blanchard, in d'Orbigny's Dictionnaire",
}

# Articles whose lead image isn't a photo of the animal (a range map, a size chart, another species):
# the photo to use instead, by Wikipedia title. Checked by eye on Commons.
PHOTO_OVERRIDES = {
    "Olm": "P_anguinus1.jpg",
    "Vaquita": "Vaquita5_Olson_NOAA.jpg",
    "Colossal squid": "Colossal_squid_in_Te_Papa.jpg",
    # "Lottia alveus" (extinct) has no free photo or full-size drawing on Commons: its article's
    # picture is its habitat, eelgrass. The owner decides whether that stays.
}

# File names that are almost never a photo of the animal. A run that picks one fails, so it is caught
# here rather than on a phone: add a PHOTO_OVERRIDES entry (or, if the picture is right after all,
# put the title in NOT_A_MAP).
NOT_A_PHOTO = re.compile(r"(?:^|[_ (-])(?:distribution|range[_ ]?map|size|comparison|diagram)(?:[_ .)-]|$)|\.svg$", re.I)
NOT_A_MAP = set()

def tidy(author):
    """Strips the usual extras around a name: "(c) Name, some rights reserved (CC BY)" from
    iNaturalist, "Name (https://site)" or "(name@mail)", "Name at English Wikipedia", Commons'
    "User:Name" and "Name (talk · contribs)", footnote marks, and Flickr's "Name from Place"."""
    a = re.sub(r"^(?:\(c\)|©)\s*", "", author, flags=re.I)
    # iNaturalist's "some rights reserved" (CC BY) and "no rights reserved" (CC0) after the name.
    a = re.sub(r",?\s*\b(?:some|no|all) rights reserved.*$", "", a, flags=re.I)
    a = re.sub(r"\s*\((?:[^()]*(?:https?://|www\.|@)[^()]*)\)", "", a)
    a = re.sub(r"\s+at\s+(?:[A-Z][a-z]+\s+Wikipedia|[a-z]{2,3}\.wikipedia)\b.*$", "", a)
    # Commons signatures: "User:Name", "Name (talk · contribs)" and footnote marks like "[1]".
    a = re.sub(r"^User:\s*", "", a, flags=re.I)
    a = re.sub(r"\s*\(talk(?:\s*[·•|]\s*contribs)?\)", "", a, flags=re.I)
    a = re.sub(r"\s*\[\d+\]", "", a)
    # Flickr's "Name from Place", but never "Image from NOAA", where the source is the credit.
    name = re.sub(r"\s+from\s+[A-Za-z][^,]*(?:,[^,]*){0,3}(?:\s+-\s+.*)?$", "", a)
    if not re.match(r"(?:an?\s+)?(?:image|photo|photograph|picture|courtesy|obtained|taken|uploaded)\b", name, re.I):
        a = name
    a = a.strip(" ,;")
    # Placeholders Commons shows when it doesn't know: no author is better than a fake one.
    return "" if re.fullmatch(r"(?:null|none|unknown(?: author)?)+", a, re.I) else a

def credit_author(file, raw):
    return AUTHOR_OVERRIDES.get(file.replace(" ", "_"), tidy(raw))

def short(s, limit=80):
    """A long author line is cut at a word and marked as cut (as WikiImages.shortened does)."""
    if len(s) <= limit:
        return s
    head = s[:limit]
    if " " in head:
        head = head.rsplit(" ", 1)[0]
    return head.rstrip(" ,;:") + "…"

def file_from_upload(url):
    parts = urllib.parse.urlparse(url).path.split("/")
    parts = [urllib.parse.unquote(p) for p in parts]
    if "thumb" in parts:
        i = parts.index("thumb")
        return parts[i + 3]
    return parts[-1]

def thumb(original, width, orig_width):
    original = original.split("?")[0]
    # An SVG is never loaded as it is, however small: the app can't read one. Commons draws it
    # as a PNG at any width (the ".png" below).
    if orig_width and orig_width <= width and not original.lower().endswith(".svg"):
        return original
    s = original.replace("/wikipedia/commons/", "/wikipedia/commons/thumb/", 1)
    name = urllib.parse.unquote(original.rsplit("/", 1)[1])
    enc = urllib.parse.quote(name, safe="()'!*,;=+$:@&-._~")
    suffix = ".png" if name.lower().endswith((".svg", ".tif", ".tiff")) else ""
    return f"{s}/{width}px-{enc}{suffix}"

animals = json.loads((ROOT / "Fauna/Resources/animals.json").read_text())
out_path = ROOT / "Fauna/Resources/photos.json"
existing = json.loads(out_path.read_text()) if out_path.exists() else {}
for v in existing.values():
    v["original"] = v["original"].split("?")[0]
def is_outage(e):
    """A failure that says Wikimedia isn't answering, rather than something about one animal."""
    if isinstance(e, urllib.error.HTTPError):
        return e.code in (429, 500, 502, 503, 504)
    return isinstance(e, (urllib.error.URLError, TimeoutError, ConnectionError))

files = {}
fails = 0
for a in animals:
    t = a["wikipediaTitle"]
    if t in PHOTO_OVERRIDES:
        files[t] = PHOTO_OVERRIDES[t]; continue
    path = urllib.parse.quote(t.replace(" ", "_"), safe="")
    try:
        s = get(f"https://en.wikipedia.org/api/rest_v1/page/summary/{path}")
        fails = 0
        lead = (s.get("originalimage") or {}).get("source", "")
        f = file_from_upload(lead) if "/wikipedia/commons/" in lead else None
        if f is None:
            print(f"note {a['id']}: lead image isn't on Commons, using the next Commons photo")
            m = get(f"https://en.wikipedia.org/api/rest_v1/page/media-list/{path}")
            for item in m.get("items", []):
                if item.get("type") == "image" and any("/wikipedia/commons/" in x.get("src", "") for x in item.get("srcset", [])):
                    f = item["title"].replace("File:", "", 1); break
        if f: files[t] = f
        else: print(f"WARN {a['id']}: no Commons photo")
    except Exception as e:
        print(f"WARN {a['id']}: {e}")
        fails = fails + 1 if is_outage(e) else 0
        if fails >= OUTAGE:
            print(f"WARN Wikipedia isn't answering ({fails} animals in a row): the rest keep their earlier entries")
            break
    time.sleep(0.4)

result = {}
titles = list(files.items())
for i in range(0, len(titles), 40):
    chunk = titles[i:i + 40]
    q = "|".join("File:" + f for _, f in chunk)
    try:
        data = get("https://commons.wikimedia.org/w/api.php?" + urllib.parse.urlencode({
            "action": "query", "format": "json", "formatversion": "2", "prop": "imageinfo",
            "iiprop": "url|size|extmetadata", "titles": q}))
        norm = {n["from"]: n["to"] for n in data["query"].get("normalized", [])}
        pages = {p["title"]: p for p in data["query"]["pages"]}
    except Exception as e:
        # One batch that Commons didn't answer mustn't fail the build: these animals keep the
        # entries they had (see the end).
        print(f"WARN batch {i // 40}: {e}")
        time.sleep(0.5); continue
    for t, f in chunk:
        key = norm.get("File:" + f, "File:" + f)
        p = pages.get(key)
        ii = (p or {}).get("imageinfo", [None])[0] if p else None
        if not ii:
            print(f"WARN {t}: no Commons info for {f}"); continue
        meta = ii.get("extmetadata", {})
        lic = plain(meta.get("LicenseShortName", {}).get("value"))
        if "fair use" in lic.lower() or "non-free" in lic.lower():
            print(f"WARN {t}: {f} is not free ({lic})"); continue
        # Some files name their author only in the attribution line their license asks for.
        author = plain(meta.get("Artist", {}).get("value")) or plain(meta.get("Attribution", {}).get("value"))
        author = credit_author(f, author)
        result[t] = {
            "original": ii["url"].split("?")[0], "width": ii.get("width", 0),
            "credit": {
                "file": f,
                "author": short(author),
                "license": lic,
                "licenseURL": plain(meta.get("LicenseUrl", {}).get("value")) or None,
                "pageURL": ii.get("descriptionurl") or "https://commons.wikimedia.org/wiki/File:" + urllib.parse.quote(f),
            },
        }
    time.sleep(0.5)

# Check the URLs the app will load.
bad = 0
fails = 0
for t, src in result.items():
    if fails >= OUTAGE:
        print("WARN Commons isn't answering: thumbnail check stopped"); break
    u = thumb(src["original"], 1280, src["width"])
    for i in range(4):
        try:
            urllib.request.urlopen(urllib.request.Request(u, headers=UA, method="HEAD"), timeout=30)
            fails = 0
            break
        except urllib.error.HTTPError as e:
            # Once several in a row have been refused, the wait for each retry is skipped.
            if e.code == 429 and i < 3 and fails == 0:
                time.sleep(5 * (i + 1)); continue
            # A refusal or a server error is the same outage as a lost connection.
            if is_outage(e):
                fails += 1
            bad += 1; print(f"WARN {t}: thumbnail failed {e}: {u}"); break
        except Exception as e:
            fails += 1
            bad += 1; print(f"WARN {t}: thumbnail failed {e}: {u}"); break
    time.sleep(1.0)

# Keep earlier entries for anything that failed this time, but not for an animal that has been
# renamed or removed since: its old entry would stay in the file for good.
wanted = {a["wikipediaTitle"] for a in animals}
for t, v in existing.items():
    if t in wanted:
        result.setdefault(t, v)
out_path.write_text(json.dumps(result, ensure_ascii=False, indent=1, sort_keys=True) + "\n")
print(f"{len(result)}/{len(animals)} photos resolved, {bad} thumbnail problems")
for t, v in sorted(result.items())[:5]:
    print(" ", t, "->", v["credit"]["author"][:40], "|", v["credit"]["license"])

# A photo whose license asks for credit must never ship without a name to credit: find the
# author on its Commons page and add it to AUTHOR_OVERRIDES (or pick another photo).
unnamed = [f"{t} ({v['credit']['file']}, {v['credit']['license']})" for t, v in sorted(result.items())
           if not v["credit"]["author"] and not re.match(r"public domain|cc0|pd\b", v["credit"]["license"], re.I)]
if unnamed:
    sys.exit("Photos with no author although their license requires one:\n  " + "\n  ".join(unnamed))

charts = [f"{t} ({v['credit']['file']})" for t, v in sorted(result.items())
          if t not in NOT_A_MAP and NOT_A_PHOTO.search(v["credit"]["file"])]
if charts:
    sys.exit("Photos that look like a map or a chart, not the animal (see PHOTO_OVERRIDES):\n  " + "\n  ".join(charts))

# With --require-all (the content workflow, which publishes photos.json to phones), every animal
# must have an entry: one that failed to resolve would otherwise go live with a credit read raw
# from Commons on the phone, without the overrides and checks above. The file is still written,
# so what did resolve is kept; re-run the workflow once Wikimedia answers.
missing = sorted(wanted - result.keys())
if missing:
    print("No photo entry for:\n  " + "\n  ".join(missing))
    if "--require-all" in sys.argv[1:]:
        # Exit code 3, unlike the failures above, tells the workflow the file is still fit to commit.
        print(f"{len(missing)} animal(s) have no photo entry; re-run once Wikimedia answers.", file=sys.stderr)
        sys.exit(3)
