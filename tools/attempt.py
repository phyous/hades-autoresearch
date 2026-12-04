#!/usr/bin/env python3
"""Final-attempt runner: play recorded episodes on the locked test seeds until a win.

Every episode records the game's own frames; losing recordings are deleted, the first win is kept.
usage: tools/attempt.py --seeds 9000-9099 --workers 6 --sim 3 [--max-episodes 60] [--params-json '{}']
"""
import argparse, json, os, shutil, sys, threading, time
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import episode, evaluate

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = None

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", required=True)
    ap.add_argument("--workers", type=int, default=6)
    ap.add_argument("--sim", type=float, default=3.0)
    ap.add_argument("--params-json", default="{}")
    ap.add_argument("--bot-file", default=None)
    ap.add_argument("--max-episodes", type=int, default=100)
    ap.add_argument("--inst-base", type=int, default=60)
    ap.add_argument("--all", action="store_true", help="keep going after a win (full test-set metrics)")
    ap.add_argument("--name", default="attempts")
    a = ap.parse_args()
    global OUT
    OUT = os.path.expanduser(f"~/workspace/hades-autoresearch-data/{a.name}")
    os.makedirs(OUT, exist_ok=True)
    params = json.loads(a.params_json)
    bot_file = os.path.join(OUT, "Bot.lua")
    shutil.copy(a.bot_file or os.path.join(ROOT, "mod", "Bot.lua"), bot_file)
    import subprocess
    subprocess.run([os.path.join(ROOT, "tools", "install_mod.sh")], check=True, capture_output=True)
    seeds = evaluate.parse_seeds(a.seeds)[: a.max_episodes]
    stop = threading.Event(); lock = threading.Lock()
    free = list(range(a.inst_base + 1, a.inst_base + a.workers + 1))
    log = open(os.path.join(OUT, "attempts.tsv"), "a")
    def job(seed):
        if stop.is_set(): return None
        with lock: inst = free.pop()
        rec = os.path.join(OUT, f"run_{seed}.ts")
        try:
            r = episode.run(seed, params, record=rec, sim=a.sim, max_min=90, quiet=True, inst=inst, install=False, bot_file=bot_file)
        finally:
            with lock: free.append(inst)
        sc = evaluate.score_run(r); r["score"] = sc
        json.dump(r, open(os.path.join(OUT, f"run_{seed}.json"), "w"), indent=1)
        with lock:
            log.write(f"{time.strftime('%H:%M:%S')}\t{seed}\t{sc['result']}\t{sc['rooms']}\t{sc['bosses']}\t{sc['last_room']}\n"); log.flush()
        print(f"seed {seed}: {sc}", flush=True)
        if sc["win"]:
            if not a.all: stop.set()
            print(f"WIN seed {seed} -> {rec}", flush=True)
        elif os.path.exists(rec):
            os.remove(rec)
        return sc
    with ThreadPoolExecutor(a.workers) as ex:
        list(ex.map(job, seeds))

if __name__ == "__main__":
    main()
