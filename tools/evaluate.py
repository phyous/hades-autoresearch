#!/usr/bin/env python3
"""Evaluate a parameter set on a list of seeds using K parallel game instances.

usage: tools/evaluate.py --name exp01 --params p.json --seeds 1000-1007 --workers 4 --sim 3
Writes runs/<name>/<seed>.json and runs/<name>/summary.json; prints the score.
Score per run: rooms reached + 15 per boss cleared + 200 for a win.
"""
import argparse, json, os, sys, time, re
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import episode

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BOSS_ROOMS = ["A_Boss", "B_Boss", "C_Boss", "D_Boss"]

def parse_seeds(s):
    out = []
    for part in s.split(","):
        if "-" in part:
            a, b = part.split("-"); out += list(range(int(a), int(b) + 1))
        else:
            out.append(int(part))
    return out

def score_run(r):
    rooms = [e["ev"].split()[1] for e in r["events"] if e["ev"].startswith("room ")]
    bosses = 0
    for i, rm in enumerate(rooms[:-1]):
        if any(rm.startswith(b) for b in BOSS_ROOMS):
            bosses += 1           # left the boss room alive
    win = r["result"] == "win"
    hits = [e for e in r["events"] if e["ev"].startswith("hit ")]
    dmg = 0
    for h in hits:
        m = re.match(r"hit \S+ (\d+)", h["ev"])
        if m: dmg += int(m.group(1))
    s = len(rooms) + 15 * bosses + (200 if win else 0)
    return {"score": s, "rooms": len(rooms), "bosses": bosses, "win": win, "last_room": rooms[-1] if rooms else None,
            "damage_taken": dmg, "result": r["result"]}

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", required=True)
    ap.add_argument("--params", default=None)
    ap.add_argument("--params-json", default=None)
    ap.add_argument("--seeds", required=True)
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--sim", type=float, default=3.0)
    ap.add_argument("--max-min", type=float, default=40)
    ap.add_argument("--inst-base", type=int, default=0)
    ap.add_argument("--bot-file", default=None, help="use this Bot.lua instead of mod/Bot.lua")
    a = ap.parse_args()
    params = {}
    if a.params: params = json.load(open(a.params))
    if a.params_json: params.update(json.loads(a.params_json))
    seeds = parse_seeds(a.seeds)
    out_dir = os.path.join(ROOT, "runs", a.name); os.makedirs(out_dir, exist_ok=True)
    json.dump({"params": params, "seeds": seeds, "sim": a.sim}, open(os.path.join(out_dir, "config.json"), "w"), indent=1)
    import subprocess, shutil
    bot_file = os.path.join(out_dir, "Bot.lua")
    shutil.copy(a.bot_file or os.path.join(ROOT, "mod", "Bot.lua"), bot_file)
    subprocess.run([os.path.join(ROOT, "tools", "install_mod.sh")], check=True, capture_output=True)
    free = list(range(a.inst_base + 1, a.inst_base + a.workers + 1))
    import threading
    lock = threading.Lock()
    def job(seed):
        with lock: inst = free.pop()
        try:
            r = episode.run(seed, params, sim=a.sim, max_min=a.max_min, quiet=True, inst=inst, install=False, bot_file=bot_file)
        finally:
            with lock: free.append(inst)
        sc = score_run(r); r["score"] = sc
        json.dump(r, open(os.path.join(out_dir, f"{seed}.json"), "w"), indent=1)
        print(f"  seed {seed}: {sc}", flush=True)
        return sc
    t0 = time.time()
    with ThreadPoolExecutor(a.workers) as ex:
        results = list(ex.map(job, seeds))
    mean = sum(r["score"] for r in results) / len(results)
    summ = {"name": a.name, "mean_score": mean, "wins": sum(r["win"] for r in results), "n": len(results),
            "mean_rooms": sum(r["rooms"] for r in results) / len(results),
            "bosses": sum(r["bosses"] for r in results), "wall_s": round(time.time() - t0), "runs": results}
    json.dump(summ, open(os.path.join(out_dir, "summary.json"), "w"), indent=1)
    print(json.dumps({k: v for k, v in summ.items() if k != "runs"}))

if __name__ == "__main__":
    main()
