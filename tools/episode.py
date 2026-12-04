#!/usr/bin/env python3
"""Run one Hades episode with the bot and return a JSON summary.

usage: tools/episode.py --seed 123 [--params params.json] [--record out.ts] [--sim 3] [--max-min 60]
"""
import argparse, json, os, re, subprocess, sys, time, signal, pty, select

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.expanduser("~/workspace/hades-autoresearch-data")
GAME = os.path.expanduser("~/Library/Application Support/Steam/steamapps/common/Hades/Game.macOS.app/Contents/MacOS/Game.macOS")

def lua_val(v):
    if isinstance(v, bool): return "true" if v else "false"
    if isinstance(v, (int, float)): return repr(v)
    if isinstance(v, str): return json.dumps(v)
    if isinstance(v, dict): return "{" + ", ".join(f"[{json.dumps(k)}] = {lua_val(x)}" for k, x in v.items()) + "}"
    if isinstance(v, list): return "{" + ", ".join(lua_val(x) for x in v) + "}"
    raise TypeError(v)

REAL_SAVE_DIR = os.path.join(DATA, "bot-profile")   # Profile2.sjson (dev boot config) + activeProfile for instances

def prepare_instance(inst, easy_mode=False):
    """Each instance gets its own fake HOME (CFFIXED_USER_HOME) so saves/config never collide."""
    idir = os.path.join(DATA, f"inst{inst}")
    sdir = os.path.join(idir, "home", "Library", "Application Support", "Supergiant Games", "Hades")
    os.makedirs(sdir, exist_ok=True)
    for f in ("Profile2.sjson", "activeProfile"):
        subprocess.run(["cp", os.path.join(REAL_SAVE_DIR, f), sdir], check=True)
    if easy_mode:   # Hades' own God Mode accessibility option
        cfg = open(os.path.join(sdir, "Profile2.sjson")).read().rstrip().rstrip("}")
        open(os.path.join(sdir, "Profile2.sjson"), "w").write(cfg + "  EasyMode = true\n}\n")
    os.makedirs(os.path.join(idir, "repl"), exist_ok=True)
    return idir

def kill_instance(inst):
    subprocess.run(["pkill", "-9", "-f", f"HADESBOT_INST={inst} "], check=False)

LAVA_JSON = os.path.join(DATA, "lava_maps.json")
LAVA_LUA = os.path.join(DATA, "lava_maps.lua")

LAVA_COUNTS = os.path.join(DATA, "lava_counts.json")

def write_lava_lua(counts):
    """Cell is lava only with repeated evidence that outweighs safe evidence (temporary Hydra puddles,
    one-off contacts and dash-throughs must not brand whole arenas as lava)."""
    with open(LAVA_LUA + ".tmp", "w") as f:
        f.write("return {\n")
        for mp, cells in counts.items():
            lava = [c for c, (l, sf) in cells.items() if l >= 2 and l >= 2 * sf]
            safe = [c for c, (l, sf) in cells.items() if sf >= 1 and sf >= l]
            f.write(f'  [{json.dumps(mp)}] = {{ lava = {{{",".join(json.dumps(c) for c in lava)}}}, safe = {{{",".join(json.dumps(c) for c in safe)}}} }},\n')
        f.write("}\n")
    os.replace(LAVA_LUA + ".tmp", LAVA_LUA)

def merge_cells(events):
    """Persist lava/safe evidence counts learned this episode (map geometry is fixed per room)."""
    import fcntl
    new = [e["ev"].split()[1:4] for e in events if e["ev"].startswith("cell ")]
    if not new: return
    with open(LAVA_JSON + ".lock", "w") as lk:
        fcntl.flock(lk, fcntl.LOCK_EX)
        counts = json.load(open(LAVA_COUNTS)) if os.path.exists(LAVA_COUNTS) else {}
        for kind, mp, cell in new:
            c = counts.setdefault(mp, {}).setdefault(cell, [0, 0])
            c[0 if kind == "lava" else 1] += 1
        json.dump(counts, open(LAVA_COUNTS, "w"))
        write_lava_lua(counts)

def run(seed, params, record=None, sim=1.0, max_min=60, log_path=None, quiet=False, keep_on_stall=False, inst=0, install=True, bot_file=None, state_file=None, easy_mode=False):
    params = dict(params or {}); params["SimSpeed"] = sim
    flags = {"AutoStart": True, "Seed": seed, "BotParams": params}
    if record: flags["Record"] = record
    if bot_file: flags["BotFile"] = bot_file
    if state_file: flags["StateFile"] = state_file
    if os.environ.get("HB_DEBUG_INVULN"): flags["DebugInvulnerable"] = True
    idir = prepare_instance(inst, easy_mode)
    open(os.path.join(idir, "flags.lua"), "w").write("return " + lua_val(flags) + "\n")
    if install:
        subprocess.run([os.path.join(ROOT, "tools", "install_mod.sh")], check=True, capture_output=True)
    for f in os.listdir(os.path.join(idir, "repl")): os.remove(os.path.join(idir, "repl", f))
    nlog = os.path.join(idir, "native.log")
    if os.path.exists(nlog): os.remove(nlog)
    env = dict(os.environ, SteamAppId="1145360", SteamGameId="1145360",
               DYLD_INSERT_LIBRARIES=os.path.join(ROOT, "native", "hadesbot.dylib"),
               CFFIXED_USER_HOME=os.path.join(idir, "home"), HADESBOT_DIR=idir, HADESBOT_LOG=nlog,
               HADESBOT_REPL=os.path.join(idir, "repl"), HADESBOT_INST=str(inst))
    master, slave = pty.openpty()
    p = subprocess.Popen([GAME], cwd=os.path.dirname(GAME), stdout=slave, stderr=slave, stdin=subprocess.DEVNULL, env=env, start_new_session=True)
    os.close(slave)
    t0 = time.time(); buf = b""; events = []; result = None; last_ev = time.time()
    out = open(log_path or os.path.join(idir, "game.log"), "wb")
    try:
        while time.time() - t0 < max_min * 60:
            r, _, _ = select.select([master], [], [], 1.0)
            if r:
                try: chunk = os.read(master, 65536)
                except OSError: break
                if not chunk: break
                out.write(chunk); buf += chunk
                *lines, buf = buf.split(b"\n")
                for ln in lines:
                    s = ln.decode("utf-8", "replace").rstrip("\r")
                    if s.startswith("BOT EV "):
                        last_ev = time.time()
                        events.append({"t": round(time.time() - t0, 1), "ev": s[7:]})
                        if not quiet: print(f"[{time.time()-t0:6.0f}s] {s[7:]}", flush=True)
                        if s.startswith("BOT EV runend"):
                            result = s.split()[3]
                    elif not quiet and ("BotStep error" in s or "unknown screen" in s or "load error" in s):
                        print(f"[{time.time()-t0:6.0f}s] {s}", flush=True)
            if result:
                time.sleep(3 if result == "dead" else 8)
                break
            if p.poll() is not None: result = "crash"; break
            if time.time() - last_ev > 120: result = "stall"; break
    finally:
      if not (keep_on_stall and result == "stall"):
        try: os.killpg(p.pid, signal.SIGKILL)
        except Exception: p.kill()
      out.close()
    try: merge_cells(events)
    except Exception as ex: print("merge_cells failed", ex)
    rooms = [e for e in events if e["ev"].startswith("room ")]
    depth = 0
    started = False
    for e in events:
        if e["ev"].startswith("episode_start"): started = True; continue
        if not started: continue
        m = re.search(r"depth=(\d+)", e["ev"])
        if m: depth = max(depth, int(m.group(1)))
    last_room = rooms[-1]["ev"].split()[1] if rooms else None
    return {"seed": seed, "result": result or "timeout", "depth": depth, "rooms": len(rooms), "last_room": last_room,
            "wall_s": round(time.time() - t0), "events": events}

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--params", default=None)
    ap.add_argument("--record", default=None)
    ap.add_argument("--sim", type=float, default=1.0)
    ap.add_argument("--max-min", type=float, default=60)
    ap.add_argument("--out", default=None)
    ap.add_argument("--keep-on-stall", action="store_true")
    ap.add_argument("--inst", type=int, default=0)
    a = ap.parse_args()
    params = json.load(open(a.params)) if a.params else {}
    res = run(a.seed, params, a.record, a.sim, a.max_min, keep_on_stall=a.keep_on_stall, inst=a.inst)
    summary = {k: v for k, v in res.items() if k != "events"}
    print(json.dumps(summary))
    if a.out: json.dump(res, open(a.out, "w"), indent=1)
