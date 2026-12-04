#!/usr/bin/env python3
"""Send Lua to the running game: tools/repl.py 'return CurrentRun.Hero.Health'  (or -f file.lua)
Waits for the REPL[n] line in /tmp/hadesbot_native.log and prints it."""
import os, sys, time, glob
args = sys.argv[1:]
inst = None
if args and args[0] == "--inst": inst = args[1]; args = args[2:]
DATA = os.path.expanduser("~/workspace/hades-autoresearch-data")
D = os.path.join(DATA, f"inst{inst}", "repl") if inst is not None else "/tmp/hbrepl"
os.makedirs(D, exist_ok=True)
code = open(args[1]).read() if args[0] == "-f" else args[0]
ns = [int(os.path.basename(p)[:-4]) for p in glob.glob(D + "/*.lua")]
n = max(ns) + 1 if ns else 1
log = os.path.join(DATA, f"inst{inst}", "native.log") if inst is not None else "/tmp/hadesbot_native.log"
start = os.path.getsize(log) if os.path.exists(log) else 0
open(f"{D}/{n}.lua.tmp", "w").write(code); os.rename(f"{D}/{n}.lua.tmp", f"{D}/{n}.lua")
t0 = time.time()
while time.time() - t0 < float(os.environ.get("REPL_TIMEOUT", "20")):
    with open(log, errors="replace") as f:
        f.seek(start); txt = f.read()
    tag = f"REPL[{n}] "
    if tag in txt:
        i = txt.index(tag); out = txt[i:]
        print(out.split("\nlua: REPL[")[0].rstrip()); sys.exit(0)
    time.sleep(0.1)
print("timeout waiting for", n); sys.exit(1)
