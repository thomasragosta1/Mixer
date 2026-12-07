#!/usr/bin/env python3
"""Appends animals from scripts/new_animals/*.json (lists of full entries) to animals.json,
skipping ids that already exist. Sections of the added entries that were written as one block
are split into paragraphs; entries already in the library are left exactly as they are."""
import json, sys
from pathlib import Path
root = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
from paragraphs import split_new
path = root / "Fauna/Resources/animals.json"
animals = json.loads(path.read_text())
have = {a["id"] for a in animals}
added = 0
# Only the batch files named on the command line, so drafts still being written stay out.
files = [Path(a).resolve() for a in sys.argv[1:] if not a.startswith("--")]
if not files: sys.exit("usage: add_animals.py BATCH.json [...] [--replace]")
replace = "--replace" in sys.argv
for f in files:
    entries = json.loads(f.read_text())
    if not isinstance(entries, list):  # e.g. draft-request.json
        continue
    for a in entries:
        if a["id"] not in have:
            animals.append(split_new(a)); have.add(a["id"]); added += 1
        elif replace:
            animals[[x["id"] for x in animals].index(a["id"])] = split_new(a); added += 1
# Extensions: {id: {field: "paragraph to append"}}. They have all been merged already, and the
# repeat clean-up (scripts/dedupe) edited some of them afterwards, so re-applying them would
# bring the repeats back. Only apply them with --extensions.
import sys as _sys
_apply_extensions = "--extensions" in _sys.argv
byid = {a["id"]: a for a in animals}
extended = 0
for f in (sorted((root / "scripts/extensions").glob("*.json")) if _apply_extensions else []):
    for aid, fields in json.loads(f.read_text()).items():
        for field, text in fields.items():
            a = byid[aid]
            flat = " ".join(a.get(field, "").split())
            if " ".join(text.split()) not in flat:
                a[field] = (a.get(field, "").rstrip() + "\n\n" + text).strip()
                extended += 1
path.write_text(json.dumps(animals, ensure_ascii=False, indent=2) + "\n")
print(f"added {added}, extended {extended} sections; library now {len(animals)} animals")
