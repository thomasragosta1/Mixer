#!/usr/bin/env python3
"""print_crashes.py <folder>: the crash logs among a UI test's exported attachments, short enough for the build log."""
import json
import os
import sys


def crashes(folder):
    manifest = os.path.join(folder, "manifest.json")
    if not os.path.exists(manifest):
        return
    for test in json.load(open(manifest)):
        for attachment in test.get("attachments", []):
            if attachment["exportedFileName"].endswith(".ips"):
                yield os.path.join(folder, attachment["exportedFileName"])


def frame(f, images):
    image = images[f["imageIndex"]].get("name", "?") if f.get("imageIndex", -1) < len(images) else "?"
    line = f"{image}  {f.get('symbol', hex(f.get('imageOffset', 0)))} + {f.get('symbolLocation', 0)}"
    if f.get("sourceFile"):
        line += f"  ({f['sourceFile']}:{f.get('sourceLine', '?')})"
    return line


for path in crashes(sys.argv[1]):
    text = open(path, errors="replace").read()
    try:
        # The first line is a summary, the rest is the report.
        report = json.loads(text.split("\n", 1)[1])
    except (IndexError, ValueError):
        print("CRASH (can't be parsed)", text[:3000].replace("\n", "\nCRASH "))
        continue
    images = report.get("usedImages", [])
    for key in ("procName", "captureTime", "procLaunch", "exception", "termination", "asi", "ktriageinfo"):
        if key in report:
            print(f"CRASH {key}: {json.dumps(report[key])[:1500]}")
    for f in report.get("lastExceptionBacktrace", [])[:45]:
        print("CRASH thrown at", frame(f, images))
    threads = report.get("threads", [])
    for i, thread in enumerate(threads):
        if thread.get("triggered") or i == 0:
            print(f"CRASH thread {i} {thread.get('queue', thread.get('name', ''))}{' (crashed)' if thread.get('triggered') else ''}")
            for f in thread.get("frames", [])[:45]:
                print("CRASH   ", frame(f, images))
