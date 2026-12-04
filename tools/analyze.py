#!/usr/bin/env python3
"""Aggregate damage sources / death rooms for an experiment: tools/analyze.py runs/<name>"""
import json, glob, os, re, sys, collections
d = sys.argv[1]
by_src = collections.Counter(); n_src = collections.Counter(); tg = collections.Counter(); deaths = collections.Counter()
by_room = collections.Counter()
for f in glob.glob(os.path.join(d, "[0-9]*.json")):
    r = json.load(open(f))
    for e in r["events"]:
        m = re.match(r"hit (\S+) (\d+) tg=(\w+) dodged=(\w+).* room=(\S+)", e["ev"])
        if m:
            src, dmg = m.group(1).split("/")[0], int(m.group(2))
            by_src[src] += dmg; n_src[src] += 1
            tg[(m.group(3), m.group(4))] += dmg
            by_room[re.sub(r"\d+$", "", m.group(5))] += dmg
    deaths[r["score"]["last_room"]] += 1
print("damage by source:")
for s, v in by_src.most_common(20): print(f"  {s:40s} {v:5d} ({n_src[s]} hits)")
print("telegraph status (tg,dodged):", dict(tg))
print("damage by room type:", by_room.most_common(10))
print("last rooms:", deaths.most_common())
