#!/usr/bin/env python3
"""Reads a stress run on stdin and says how long each kind of step took.

    xcodebuild test ... 2>&1 | python3 -u scripts/stress_times.py <name>

A step's time is the gap between its line and the next one.
"""
import collections
import re
import sys
import time

name = sys.argv[1] if len(sys.argv) > 1 else "run"
total = collections.defaultdict(float)
count = collections.Counter()
slow = []
last = None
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
