#!/usr/bin/env python3
"""Finds a side-view silhouette for each animal on PhyloPic (phylopic.org), by scientific name:
the species, else its genus, else the nearest ancestor a few steps up that has one. Only
licences that allow use in a free app are kept (public domain, CC0, CC BY, CC BY-SA; never NC).
After adding one, look at it and record its pose in Fauna/Resources/silhouette-poses.json if its
length doesn't run straight across the picture (see SizeComparison.Measure).
Writes Fauna/Resources/Silhouettes/sil-<id>.png and Fauna/Resources/silhouettes.json (credits).
Animals measured by wingspan also get a second, wings-open picture, sil-<id>-wings.png (see WINGS).
Usage: fetch_silhouettes.py [--refresh | --check]"""
import json, sys, time, urllib.error, urllib.parse, urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "Fauna/Resources"
OUT = RES / "Silhouettes"
API = "https://api.phylopic.org"
UA = {"User-Agent": "silhouette-fetcher/1.0"}
MAX_STEPS_UP = 3   # genus, then up to two more ranks; beyond that the shape may be misleading

def get(url, raw=False):
    for i in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=30) as r:
                data = r.read()
                return data if raw else json.loads(data)
        except urllib.error.HTTPError as e:
            if 400 <= e.code < 500 and e.code != 429: return None   # not found: don't retry
            time.sleep(1.5 * (i + 1))
        except Exception:
            time.sleep(1.5 * (i + 1))
    return None

# Animals PhyloPic has nothing for (or nothing close): a similar-shaped relative to stand in.
STAND_INS = {
    "blandings-turtle": "Emys orbicularis", "indian-star-tortoise": "Testudo graeca",
    "peacock-mantis-shrimp": "Squilla mantis", "pistol-shrimp": "Alpheus",
    "thorny-devil": "Phrynosoma cornutum", "madagascan-sunset-moth": "Actias luna",
    "orange-oakleaf": "Vanessa atalanta", "orchid-mantis": "Mantis religiosa",
    "christmas-island-red-crab": "Carcinus maenas", "red-king-crab": "Lithodes maja",
    "boomslang": "Natrix natrix", "gaboon-viper": "Vipera berus", "banded-archerfish": "Perca fluviatilis",
    "desert-locust": "Locusta migratoria", "humboldt-squid": "Loligo vulgaris",
    "bigfin-reef-squid": "Loligo vulgaris", "giant-pacific-octopus": "Octopus vulgaris",
    "burchells-army-ant": "Formica rufa", "asian-weaver-ant": "Formica rufa",
    "wandering-glider": "Anax imperator", "giant-oarfish": "Trachipterus",
    "devils-hole-pupfish": "Cyprinodon variegatus", "mekong-giant-catfish": "Silurus glanis",
    "red-bellied-piranha": "Colossoma macropomum", "indri": "Propithecus verreauxi",
    "philippine-eagle": "Aquila chrysaetos", "harpy-eagle": "Aquila chrysaetos", "saola": "Oryx gazella",
    "takahe": "Porphyrio porphyrio", "giant-isopod": "Ligia oceanica", "darwins-frog": "Rana temporaria",
    "andean-flamingo": "Phoenicopterus roseus", "arctic-woolly-bear-moth": "Lymantria dispar",
    "colossal-squid": "Architeuthis dux", "snow-petrel": "Fulmarus glacialis",
    "bogong-moth": "Agrotis ipsilon", "blackfin-icefish": "Champsocephalus gunnari",
    "common-basilisk": "Basiliscus plumifrons", "jerusalem-cricket": "Gryllus campestris",
    "parsons-chameleon": "Chamaeleo calyptratus", "plainfin-midshipman": "Opsanus tau",
    "kereru": "Columba palumbus", "red-billed-quelea": "Passer domesticus",
    "andean-cock-of-the-rock": "Cotingidae", "sea-angel": "Gymnosomata", "plain-tiger": "Danaus plexippus",
}

# Animals whose node's main picture is the wrong life stage or pose: use this PhyloPic image instead.
PINNED = {
    "green-darner": ("2ef6d810-dc60-4dd2-aaba-bc0313c66ff6", "genus"),
    "wandering-glider": ("68d2529c-c53f-46b2-b38c-0ff5ead23227", "relative (Libellulidae)"),
    # The node's main picture is an Iberian lynx with its head turned and tail curled up: it reads as a dog.
    "eurasian-lynx": ("27a2173a-5903-46fc-83c5-29ed7f421046", "species"),
    # From the December 2026 review of every size-comparison silhouette: pictures that read as
    # another animal, are cut off, blurred, half-transparent, or posed so the length is mis-measured.
    "alligator-snapping-turtle": ("f31a74b5-45d1-4ab3-93d5-0507414d251e", "relative (Chelydridae)"),
    "american-eel": ("a3104d25-d759-46c5-b01a-f7103ede445f", "genus"),
    "american-marten": ("8f846edb-fa41-41a9-ae7a-dba9598bfe87", "species"),
    "asian-arowana": ("d1a5d7f9-2a16-465b-bb8f-f4039d77f9de", "species"),
    "atlas-moth": ("d20cc767-2a6d-4b33-a098-21b7e898f1c1", "relative (Attacini)"),
    "australian-green-tree-frog": ("5d4291f2-9dae-43c8-b17b-5fb97f3a3a0e", "stand-in (Trachycephalus resinifictrix)"),
    "bald-eagle": ("80064052-3255-4b19-9125-5a0c79dec5bf", "species"),
    "bee-eaters": ("37df7041-de35-461d-bf1a-aec5b6f6ba8b", "genus"),
    "bengal-tiger": ("2d866913-d59f-4e48-93d8-19a0ce8201cb", "species"),
    "black-mamba": ("f8674c18-e271-4302-8d3c-8df9aa6de619", "stand-in (Zamenis longissimus)"),
    "blue-wildebeest": ("10e283ad-5f6b-4e14-8e1a-a3476b992474", "species"),
    "bongo": ("540d58bc-d82f-4cfc-a63b-2c37d083edec", "genus"),
    "bonobo": ("9cc16c5e-cba4-43ce-93d2-0e042139dcd2", "species"),
    "bush-dog": ("20515d65-1b91-4e61-bcf3-b06eb9009829", "species"),
    "chinese-alligator": ("eefc0a4d-24b5-4c91-b687-8bd28c414295", "genus"),
    "chinese-giant-salamander": ("44ae7508-bc8e-42c7-9270-925a1d3be65a", "genus"),
    "coelacanth": ("9785c4ca-e881-4e42-b359-212dd9c38aee", "species"),
    "cougar": ("ee40e166-219a-48bf-bdfb-3ec97d67661d", "species"),
    "electric-eel": ("1f4b4ecb-208a-41ca-a6ac-7bbf7b7ecbc7", "genus"),
    "eurasian-beaver": ("be8670c2-a5bd-4b44-88e8-92f8b0c7f4c6", "genus"),
    "eurasian-eagle-owl": ("d7d457c1-4c08-4e7e-9af4-f537020c2775", "species"),
    "eurasian-otter": ("4766f41d-c5a4-47d8-a4c1-abd9d9cd4d2a", "genus"),
    "european-hedgehog": ("110f5421-a5ae-44bc-9417-1d62b751fe90", "species"),
    "fisher": ("622e05d2-1cd9-46cd-b3ff-6f4a236855d3", "species"),
    "fishing-cat": ("efb7c00a-16f0-4311-9af8-3fe37e73f514", "species"),
    "frilled-shark": ("1cb3acc0-9365-40ba-9e5e-770d9b7fbad4", "species"),
    "giant-oceanic-manta-ray": ("0c459848-4b59-46ce-b5aa-ff0aa265c07f", "species"),
    "giant-squid": ("3a709c3d-8d4c-41d4-a8d5-b5c3b6b014c3", "species"),
    "goliath-frog": ("28e237f7-9fcd-47be-8a4c-94c0ad057455", "relative (Petropedetidae)"),
    "great-bustard": ("b46a2d4a-d45f-4d7b-b243-9da2c7153f2b", "relative (Otidinae)"),
    "great-hornbill": ("6c6ccca8-64e1-4cf0-914b-992ba77de847", "genus"),
    "greater-roadrunner": ("7c79c082-17ab-4a3f-ae27-48c8e46a8a1a", "stand-in (Guira guira)"),
    "green-anaconda": ("3bc382f7-f157-4462-b28d-2d30f5a6ba96", "species"),
    "grey-wolf": ("5036f260-5a0d-42c5-a0bd-9eb0729e54e0", "species"),
    "hercules-beetle": ("d3aeb55a-28e2-4685-9906-2a2a3a40735d", "stand-in (Allomyrina dichotoma)"),
    "honduran-white-bat": ("f83ca112-7d67-4852-acb0-c10ada610e66", "relative (Phyllostomidae)"),
    "humphead-wrasse": ("01d4e7a1-be96-428b-9a25-8cb9ed4715fa", "stand-in (Chlorurus microrhinos)"),
    "inland-taipan": ("b294378c-0b6c-426e-aed4-999b90ad4ee9", "relative (Elapidae)"),
    "jaguar": ("c5362c8a-0c93-41f5-9d4d-674dbe231318", "species"),
    "japanese-giant-salamander": ("ae9d3ddc-b36e-4e2b-9f92-a01b409dbb7f", "species"),
    "japanese-macaque": ("3e308720-cd3e-4329-a079-d295a1046fa0", "genus"),
    "koala": ("0904270e-b105-46e0-b81f-c4911d47d467", "species"),
    "leatherback-sea-turtle": ("574846f0-48ac-4e37-ae0b-dbe00d37f21e", "species"),
    "leopard-seal": ("9344d62d-b882-4f2e-b416-f9101752ab32", "species"),
    "lion": ("76a5e7ce-53fa-46ae-af9e-fabd8b863dcf", "species"),
    "little-brown-bat": ("70d2cfe4-9639-4c8a-9e1a-71d76d50a16d", "genus"),
    "malayan-tapir": ("7950e979-6738-45b3-a7c6-c573ef5559d1", "species"),
    "mayfly": ("2757cb60-acda-422d-a318-85b812a658c2", "genus"),
    "moose": ("94397ceb-67dc-4dcd-93bf-1a5bf38bba61", "species"),
    "ocellaris-clownfish": ("ca160bcf-f2b8-4d2d-80bd-426f1f51be72", "genus"),
    "oilbird": ("648f58de-8491-46ce-9254-0b5a74daa0bf", "species"),
    "pallas-cat": ("70f67694-edd6-415c-a3ff-72a2ff836f2c", "relative (Felina)"),
    "peregrine-falcon": ("1d5f26b6-4a9a-48ad-b799-a83eadb078ca", "species"),
    "philippine-tarsier": ("9f7961c1-4974-4c01-9ab5-01d6854aac4d", "species"),
    "plains-zebra": ("2adcd232-33de-4f81-9c2a-a0ff6054102d", "species"),
    "polyphemus-moth": ("2529b2ba-ac5a-438c-b4cc-f93fbfe75057", "relative (Saturniidae)"),
    "quokka": ("09d67876-90f7-4db2-a8ca-b786701f4c4e", "relative (Macropodinae)"),
    "razorbill": ("1eb2195d-8035-4d59-bfe2-ee7af9ca0132", "relative (Alcini)"),
    "red-lionfish": ("ce8b864d-36cc-4fa3-a6f5-1d07a75c9a10", "species"),
    "reticulated-python": ("0376a292-2e17-4978-b859-6fbf9bea6c67", "relative (Pythonidae)"),
    "rhinoceros-beetle": ("c27bd9c4-6a3e-46bf-bf7a-81198b7e03cd", "genus"),
    "rough-skinned-newt": ("aa3110d9-958b-4638-9175-ee0a2bfbc984", "relative (Salamandridae)"),
    "saltwater-crocodile": ("f704ed1c-c2a9-46b1-af01-83e12b2c9171", "species"),
    "sea-otter": ("d1e9b847-ab06-4663-8095-c65c08bfe21e", "species"),
    "sea-spider": ("e833c594-101b-4df9-b8fe-017904d81a53", "genus"),
    "shingleback-lizard": ("83ba27dd-ad53-45e4-acf4-d75bf74105a6", "species"),
    "snapping-turtle": ("f31a74b5-45d1-4ab3-93d5-0507414d251e", "species"),
    "spotted-hyena": ("f1b665ae-8fe9-42e4-b03a-4e9ae8213244", "species"),
    "spring-peeper": ("fc825b89-97d0-420f-a912-de059a4e4350", "relative (Hylidae)"),
    "stellers-sea-eagle": ("e41bc511-d544-4dee-a813-ba5912d31d0e", "genus"),
    "sugar-glider": ("fa9c205c-196a-4706-9798-e628289be4f7", "species"),
    "sunda-slow-loris": ("24a5d2d8-3471-4600-bca6-7da162729989", "relative (Lorisidae)"),
    "toco-toucan": ("67313839-58ff-4e3f-a841-9ccb85fca532", "genus"),
    "tuatara": ("bb16d7af-7d0b-43db-b44e-22a1a564bf49", "species"),
    "viviparous-lizard": ("71803828-c754-49dc-b2c8-70364e94baae", "species"),
    "wandering-albatross": ("7eff436d-7eb6-425a-bfd8-514a63e9e7f5", "relative (Diomedeidae)"),
    # Nothing on PhyloPic for Agrotis: a moth of the same subfamily, wings spread.
    "bogong-moth": ("ab97ecab-edd7-471d-b384-a84ffa85ecf1", "relative (Noctuidae)"),
    "western-honey-bee": ("b199a5f5-20c4-4cc9-9c54-1b51578c2487", "species"),
    # Round 18 of the size-comparison review. A frigatebird seen from below that faces left, so
    # the wingspan's quarter turn stands it head-up (the bundled one faced right and is CC BY-SA,
    # so it couldn't simply be flipped).
    "great-frigatebird": ("44dcfdfc-6879-42ef-ae02-8df23a174efd", "genus"),
    # Every shoebill on PhyloPic is in flight, which can't show its height: a standing stork of
    # the same build. Its own flying picture is kept for the wingspan (see WINGS).
    "shoebill": ("4945a90e-fe64-4688-b7d3-14df890e390f", "stand-in (Leptoptilos dubius)"),
    # The node's picture turns its head to face the viewer and reads as a puppy (as the lynx did).
    "arctic-fox": ("8e5dfa51-961d-48be-acda-fd7a00f0e565", "species"),
    # The node's picture has a blunt, box-fronted head and reads as a sperm whale.
    "beluga-whale": ("f1367ab1-40cf-4e9a-a84b-37508f11a7c7", "species"),
    # The node's picture walks on its knuckles, which can't show a standing height: a bonobo standing.
    "chimpanzee": ("9cc16c5e-cba4-43ce-93d2-0e042139dcd2", "genus"),
}

# A second picture with the wings spread, for the wingspan comparison: a perched or folded bird
# beside a wingspan reads as a length (beta feedback, 13 Dec 2026). Credited as "<id>-wings".
# id -> (PhyloPic image uuid, how it matches the animal).
WINGS = {
    "andean-flamingo": ("749b9110-4fb3-43c8-aaea-086f1c203c3a", "relative (Phoenicopteridae)"),   # Phoenicopterus chilensis
    "arctic-tern": ("80d26dd5-8ad7-4917-af3a-d204f04c737a", "genus"),   # Sterna hirundo
    "bar-tailed-godwit": ("fd5fd283-2d98-41e0-8639-2e319988c8cc", "relative (Charadriiformes)"),   # Recurvirostra avosetta
    "barn-swallow": ("26c55043-54c5-4d88-9478-1f2073fe5e71", "species"),   # Hirundo rustica
    "blue-footed-booby": ("7475dfb2-0d03-4f59-8509-de425542f3c1", "genus"),   # Sula sula
    "burrowing-owl": ("f73736a2-f7c2-43ca-93a6-dba2c08fcb1d", "relative (Strigidae)"),   # Asio flammeus
    "california-condor": ("4d8c62f3-f57e-45e7-85e2-8cb9265e62d8", "species"),   # Gymnogyps californianus
    "canada-jay": ("1f3bf322-4ca3-402f-80c9-0260843de5e4", "relative (Corvidae)"),   # Pica pica
    "common-hoopoe": ("d387a6d0-1d08-4b09-b6e3-c03154cfa6b3", "species"),   # Upupa epops
    "common-raven": ("7dfe5440-d9f7-4bb3-83c6-8ed9f3b174e8", "species"),   # Corvus corax
    "eurasian-eagle-owl": ("f73736a2-f7c2-43ca-93a6-dba2c08fcb1d", "relative (Strigidae)"),   # Asio flammeus
    "great-bustard": ("3ccd1ac3-ec46-42e7-a646-b35d5b3f32d9", "relative (Otididae)"),   # Ardeotis kori
    "great-grey-owl": ("f73736a2-f7c2-43ca-93a6-dba2c08fcb1d", "relative (Strigidae)"),   # Asio flammeus
    "great-hornbill": ("e318619b-981d-4a83-a428-801cbbc08de4", "species"),   # Buceros bicornis
    "harpy-eagle": ("7779e472-9159-4219-8e8e-68197bb73557", "relative (Accipitridae)"),   # Aquila chrysaetos
    "kereru": ("3f75b867-68d4-4777-8106-2db9cda770f9", "relative (Columbidae)"),   # Columba livia domestica
    "mandarin-duck": ("53717b91-e221-436d-866b-d3b7595a0078", "relative (Anatinae)"),   # Mareca strepera
    "monarch-butterfly": ("281ee51c-f772-4ebc-b58c-469122406a78", "relative (Danaina)"),   # Amauris niavius
    "northern-bald-ibis": ("6e8b1b34-5e81-475a-93d9-0613255964cd", "relative (Threskiornithinae)"),   # Plegadis falcinellus
    "peregrine-falcon": ("2a94bd08-2911-4173-a6b8-11ec42594b77", "species"),   # Falco peregrinus
    "philippine-eagle": ("7779e472-9159-4219-8e8e-68197bb73557", "relative (Accipitridae)"),   # Aquila chrysaetos
    "plain-tiger": ("281ee51c-f772-4ebc-b58c-469122406a78", "relative (Danaina)"),   # Amauris niavius
    "snow-bunting": ("a7c18cef-c5d8-4cf9-95b3-83c166ac8259", "relative (Passeroidea)"),   # Passer domesticus
    "red-knot": ("6069d0d3-178d-4f85-b08a-eeb318b6ebdf", "relative (Scolopacidae)"),   # Phalaropus lobatus
    "shoebill": ("93851bd5-c8fd-4e56-a193-235611066cde", "species"),   # Balaeniceps rex
    # The main picture dives head-down with its wings folded into a V.
    "northern-gannet": ("220bd016-a556-4c57-835c-271abcc1bdda", "species"),   # Morus bassanus
}

# Drawn as an outline with a hollow body, which reads as loose scraps once tinted one colour:
# filled in solid after download (all CC0 or public domain, so they may be altered). Needs Pillow and numpy.
SOLID = {"american-white-pelican", "sooty-shearwater", "devils-hole-pupfish", "tecopa-pupfish",
         "stalk-eyed-flies"}   # its wings and eye bulbs are half-transparent grey

# Stray specks of a few pixels away from the drawing, which make the picture taller or wider than
# the animal (CC0 or public domain only, so they may be erased).
SPECKS = {"moose", "fossa", "giant-isopod",
          "glasswing-butterfly", "luna-moth", "madagascan-sunset-moth"}

# A larger stray mark to erase (id -> the most pixels it may cover): a hairline down the whole
# height just past the tail tip. The licence asks for changes to be marked, so the credit says
# "edited" (see Silhouettes.credit).
EDITS = {"japanese-giant-salamander": 80}

def fill_outline(path):
    import numpy as np
    from PIL import Image, ImageDraw
    pixels = np.array(Image.open(path).convert("LA"))
    opaque = pixels[:, :, 1] > 40
    # Flood the transparent area from outside the picture; whatever it can't reach is inside.
    padded = Image.fromarray((np.pad(opaque, 1) * 255).astype(np.uint8)).convert("L").copy()
    ImageDraw.floodfill(padded, (0, 0), 128, thresh=0)
    inside = np.array(padded)[1:-1, 1:-1] != 128
    pixels[:, :, 0][inside & ~opaque] = 0
    pixels[:, :, 1][inside] = 255
    Image.fromarray(pixels, "LA").save(path, optimize=True)

def drop_specks(path, largest=40):
    import numpy as np
    from PIL import Image, ImageDraw
    pixels = np.array(Image.open(path).convert("LA"))
    seen = pixels[:, :, 1] > 8   # as in trim: fainter pixels are invisible, but would join specks up
    mask = Image.fromarray((seen * 255).astype(np.uint8)).copy()   # a copy: floodfill can't write to a view
    for y, x in zip(*np.nonzero(seen)):
        if mask.getpixel((int(x), int(y))) != 255: continue   # already part of a blob seen
        ImageDraw.floodfill(mask, (int(x), int(y)), 100, thresh=0)
        blob = np.array(mask) == 100
        if blob.sum() <= largest: pixels[:, :, 1][blob] = 0
        mask = Image.fromarray(np.where(blob, 50, np.array(mask)).astype(np.uint8)).copy()
    Image.fromarray(pixels, "LA").save(path, optimize=True)

def trim(path):
    """Crops empty margins: the app measures the whole picture, so a margin shrinks the animal and
    leaves the arrow's guides short of it. Only transparent pixels go; the drawing is untouched."""
    from PIL import Image
    image = Image.open(path)
    box = image.getchannel("A").point(lambda a: 255 if a > 8 else 0).getbbox()
    if box and box != (0, 0) + image.size:
        image.crop(box).save(path, optimize=True)

def licence_ok(href):
    h = (href or "").lower()
    return "/nc" not in h and ("publicdomain" in h or "/by/" in h or "/by-sa/" in h)

def licence_name(href):
    h = href.lower()
    if "publicdomain/zero" in h: return "CC0"
    if "publicdomain" in h: return "Public domain"
    v = h.rstrip("/").split("/")[-1]
    return ("CC BY-SA " if "/by-sa/" in h else "CC BY ") + v

def node_by_name(build, name):
    q = urllib.parse.urlencode({"build": build, "filter_name": name.lower(), "embed_items": "true",
                                "embed_primaryImage": "true", "page": 0})
    d = get(f"{API}/nodes?{q}")
    items = ((d or {}).get("_embedded") or {}).get("items") or []
    # The search also matches old synonyms. For a species that's right ("Bison bison" finds
    # Bos bison), but genus names get reused: "Rupicola" (a bird) finds a snail genus that once
    # shared the name. So a one-word name must be the node's own current name.
    def scientific(n): return " ".join(part["text"] for part in n if part.get("class") == "scientific").lower()
    species = " " in name.strip()
    for item in items:
        names = item.get("names") or []
        if names and scientific(names[0]) == name.lower(): return item
    if species:
        for item in items:
            if any(scientific(n) == name.lower() for n in item.get("names") or []): return item
    return None

def usable(image):
    if not image: return None
    lic = image.get("_links", {}).get("license", {}).get("href", "")
    if not licence_ok(lic): return None
    raster = image["_links"].get("rasterFiles") or []
    if not raster: return None
    # Largest raster up to 512 px wide (plenty for a phone, and keeps the app small).
    def width(f): return int(f["sizes"].split("x")[0])
    pick = sorted((f for f in raster if width(f) <= 512), key=width)[-1] if any(width(f) <= 512 for f in raster) else raster[-1]
    return {"url": pick["href"], "license": licence_name(lic), "licenseURL": lic,
            "author": image.get("attribution") or image["_links"].get("contributor", {}).get("title", "Unknown"),
            "page": "https://www.phylopic.org" + image["_links"]["self"]["href"].split("?")[0],
            "taxon": image["_links"].get("specificNode", {}).get("title", ""),
            "node": image["_links"].get("specificNode", {}).get("href", "").split("/nodes/")[-1].split("?")[0]}

# A silhouette must at least be drawn from the animal's own class: a genus name reused in
# another kingdom once gave the Japanese macaque a fish. Checked on the picture's own taxon.
GROUP_CLADES = {
    "mammal": {"Mammalia"}, "bird": {"Aves"}, "amphibian": {"Amphibia", "Lissamphibia"},
    "reptile": {"Reptilia", "Squamata", "Testudines", "Crocodylia", "Rhynchocephalia", "Lepidosauria"},
    "fish": {"Actinopterygii", "Chondrichthyes", "Actinistia", "Dipnoi", "Cyclostomi", "Myxini", "Hyperoartia"},
}
NOT_IN = {"fish": {"Tetrapoda"}, "insect": {"Vertebrata", "Craniata"}, "marineInvertebrate": {"Vertebrata", "Craniata"}}

def lineage_names(build, node_uuid):
    names = set()
    for page in range(4):
        q = urllib.parse.urlencode({"build": build, "embed_items": "true", "page": page})
        d = get(f"{API}/nodes/{node_uuid}/lineage?{q}")
        items = ((d or {}).get("_embedded") or {}).get("items") or []
        for n in items:
            for name in n.get("names") or []:
                names.add(" ".join(p["text"] for p in name if p.get("class") == "scientific"))
        if not items or not (d.get("_links") or {}).get("next"): break
    return names

def in_group(build, node_uuid, group):
    names = lineage_names(build, node_uuid)
    if not names: return True   # can't tell: don't drop a picture over a network hiccup
    if names & NOT_IN.get(group, set()): return False
    need = GROUP_CLADES.get(group)
    return bool(names & need) if need else True

def find(build, sci):
    words = sci.split()
    candidates = [sci] if len(words) > 1 else []
    candidates.append(words[0])
    for name in candidates:
        node = node_by_name(build, name)
        if not node: continue
        hit = usable(node.get("_embedded", {}).get("primaryImage"))
        if hit: return hit, ("species" if name == sci and len(words) > 1 else "genus")
        # Walk up the lineage a few steps for the nearest relative with a usable silhouette.
        uuid = node["_links"]["self"]["href"].split("/nodes/")[1].split("?")[0]
        q = urllib.parse.urlencode({"build": build, "embed_items": "true", "embed_primaryImage": "true", "page": 0})
        lin = get(f"{API}/nodes/{uuid}/lineage?{q}")
        for step, anc in enumerate(((lin or {}).get("_embedded") or {}).get("items", [])[1:MAX_STEPS_UP + 1], 1):
            hit = usable(anc.get("_embedded", {}).get("primaryImage"))
            if hit: return hit, f"relative ({anc['names'][0][0]['text'] if anc.get('names') else '?'})"
        return None, "no usable image near " + name
    return None, "not on PhyloPic"

def check():
    """--check: lists bundled silhouettes whose picture comes from outside the animal's class."""
    animals = {a["id"]: a for a in json.loads((RES / "animals.json").read_text())}
    credits = json.loads((RES / "silhouettes.json").read_text())
    build = get(API + "/")["build"]
    bad = 0
    for key, c in sorted(credits.items()):
        aid = key.removesuffix("-wings")
        image = get(f"{API}/images/{c['page'].rstrip('/').split('/')[-1]}?build={build}")
        href = ((image or {}).get("_links") or {}).get("specificNode", {}).get("href", "")
        node = href.split("/nodes/")[-1].split("?")[0]
        if node and aid in animals and not in_group(build, node, animals[aid]["group"]):
            bad += 1
            print(f"OUTSIDE CLASS  {key:32} {animals[aid]['group']:18} picture of {c['taxon']} ({c['match']})")
    print(f"{bad} silhouette(s) outside their animal's class")

def main():
    from concurrent.futures import ThreadPoolExecutor
    if "--check" in sys.argv: return check()
    refresh = "--refresh" in sys.argv
    animals = json.loads((RES / "animals.json").read_text())
    path = RES / "silhouettes.json"
    credits = json.loads(path.read_text()) if path.exists() and not refresh else {}
    OUT.mkdir(parents=True, exist_ok=True)
    build = get(API + "/")["build"]
    todo = [a for a in animals if not (a["id"] in credits and (OUT / f"sil-{a['id']}.png").exists())]

    def one(a):
        hit, how = None, ""
        if a["id"] in PINNED:
            uuid, how = PINNED[a["id"]]
            hit = usable(get(f"{API}/images/{uuid}?build={build}"))
            # Never fall back quietly to the picture the pin was there to replace.
            if not hit: return a["id"], None, f"pinned image {uuid} unavailable"
        if not hit: hit, how = find(build, a["scientificName"])
        if not hit and a["id"] in STAND_INS:
            hit, how2 = find(build, STAND_INS[a["id"]])
            how = f"stand-in ({STAND_INS[a['id']]})" if hit else how
        if not hit: return a["id"], None, f"{a['scientificName']}: {how}"
        node = hit.pop("node", "")
        if node and not in_group(build, node, a["group"]):
            return a["id"], None, f"{a['scientificName']}: found {hit['taxon']} ({how}), outside its class"
        png = get(hit.pop("url"), raw=True)
        if not png: return a["id"], None, "download failed"
        (OUT / f"sil-{a['id']}.png").write_bytes(png)
        if a["id"] in SOLID: fill_outline(OUT / f"sil-{a['id']}.png")
        if a["id"] in SPECKS: drop_specks(OUT / f"sil-{a['id']}.png")
        if a["id"] in EDITS:
            drop_specks(OUT / f"sil-{a['id']}.png", largest=EDITS[a["id"]])
            hit["edited"] = True
        trim(OUT / f"sil-{a['id']}.png")
        hit["match"] = how
        return a["id"], hit, None

    missing = []
    with ThreadPoolExecutor(max_workers=6) as pool:
        for aid, hit, err in pool.map(one, todo):
            if hit:
                credits[aid] = hit
                path.write_text(json.dumps(credits, ensure_ascii=False, indent=1, sort_keys=True) + "\n")
                print(f"ok  {aid:32} {hit['match'][:28]:28} {hit['license']:12} {hit['author'][:30]}", flush=True)
            else:
                missing.append(f"{aid}: {err}")
    by_id = {a["id"]: a for a in animals}
    for aid, (uuid, how) in sorted(WINGS.items()):
        key = aid + "-wings"
        if aid not in by_id or (key in credits and (OUT / f"sil-{key}.png").exists()): continue
        hit = usable(get(f"{API}/images/{uuid}?build={build}"))
        if not hit: missing.append(f"{key}: pinned image {uuid} unavailable"); continue
        node = hit.pop("node", "")
        if node and not in_group(build, node, by_id[aid]["group"]):
            missing.append(f"{key}: {hit['taxon']} is outside its class"); continue
        png = get(hit.pop("url"), raw=True)
        if not png: missing.append(f"{key}: download failed"); continue
        (OUT / f"sil-{key}.png").write_bytes(png)
        if key in SOLID: fill_outline(OUT / f"sil-{key}.png")
        if key in SPECKS: drop_specks(OUT / f"sil-{key}.png")
        trim(OUT / f"sil-{key}.png")
        hit["match"] = how
        credits[key] = hit
        print(f"ok  {key:32} {how[:28]:28} {hit['license']:12} {hit['author'][:30]}", flush=True)
    known = set(by_id) | {aid + "-wings" for aid in WINGS if aid in by_id}
    credits = {k: v for k, v in credits.items() if k in known}
    path.write_text(json.dumps(credits, ensure_ascii=False, indent=1, sort_keys=True) + "\n")
    print(f"{sum(1 for k in credits if k in by_id)}/{len(animals)} silhouettes, "
          f"{sum(1 for k in credits if k not in by_id)} wings-open")
    for m in missing: print("MISSING", m)

if __name__ == "__main__":
    main()
