#!/usr/bin/env python3
"""Reads a stress run on stdin and says how long each kind of step took.

    xcodebuild test ... 2>&1 | python3 -u scripts/stress_times.py <name>

A step's time is the gap between its line and the next one. On a Mac, a step
that takes over 3 seconds gets the app's main thread written to the output, to
tell a wait from a freeze.
"""
import collections
import re
import shutil
import subprocess
import sys
import threading
import time

name = sys.argv[1] if len(sys.argv) > 1 else "run"
total = collections.defaultdict(float)
count = collections.Counter()
slow = []
last = None


def main_thread(pid):
    out = subprocess.run(["sample", pid, "1", "-mayDie"], capture_output=True, text=True).stdout
    lines = out[out.find("com.apple.main-thread"):].splitlines()[1:]
    end = next((i for i, l in enumerate(lines) if re.match(r"\s*\d+ Thread_", l)), len(lines))
    return [re.sub(r"^[\s+!:|]*", "", l)[:150] for l in lines[:end]]


def watch():
    seen = None
    while True:
        time.sleep(0.5)
        step = last
        if not step or step is seen or time.monotonic() - step[2] < 3:
            continue
        seen = step
        pids = subprocess.run(["pgrep", "-f", "FourTrack.app/FourTrack"], capture_output=True, text=True).stdout.split()
        if pids:
            print("%s LONG STEP %s" % (name, step[1]), flush=True)
            for line in main_thread(pids[0])[:90]:
                print("%s LONG   %s" % (name, line), flush=True)


if shutil.which("sample"):
    threading.Thread(target=watch, daemon=True).start()
for line in sys.stdin:
    now = time.monotonic()
    if re.search(r"STRESS batch|error:|FAIL|TEST (EXECUTE )?(SUCCEEDED|FAILED)|Test Case.*(passed|failed)", line):
        print(name, line.rstrip()[:220], flush=True)
    step = re.search(r"STRESS s=(\d+) (?:i=(\d+) )?(.*)", line)
    if not step:
        continue
    if last:
        kind, where, start = last
        total[kind] += now - start
        count[kind] += 1
        slow.append((now - start, where))
    words = [w for w in step[3].split() if not re.search(r"[\d.=]", w)]
    last = (" ".join(words[:3]), "s=%s i=%s %s" % (step[1], step[2], step[3][:60]), now)
print("%s TOTAL %.1f s" % (name, sum(total.values())))
for kind, seconds in sorted(total.items(), key=lambda x: -x[1])[:25]:
    print("%s %7.1f s %5d x %6.3f  %s" % (name, seconds, count[kind], seconds / count[kind], kind))
for seconds, where in sorted(slow, reverse=True)[:12]:
    print("%s slowest %.2f s %s" % (name, seconds, where))
