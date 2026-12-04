#!/usr/bin/env python3
"""God Mode track (clearly separate from the main no-assist evaluation).

Hades' God Mode starts at 20% damage resistance and adds 2% per death (cap 80%), *persisting in the save*.
To use it as designed, each chain plays consecutive runs in its own persistent save: after every episode
the instance's new Profile2.sav is decoded and becomes the next episode's starting state (exactly like a
player continuing from the House). Every episode is recorded; the first win is kept.
usage: tools/godmode_chain.py --chains 4 --sim 3
"""
import argparse, json, os, shutil, subprocess, sys, threading, time, importlib.util
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import episode, evaluate
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA = os.path.expanduser("~/workspace/hades-autoresearch-data")
OUT = os.path.join(DATA, "godmode")

def save_to_state(sav, out_lua):
    r = subprocess.run(["uv", "run", "-q", "--with", "lz4", os.path.join(ROOT, "tools", "save_to_lua.py"), sav, out_lua],
                       capture_output=True, text=True)
    return r.returncode == 0

def easy_level(sav):
    code = ("import sys,importlib.util;sys.path.insert(0,'%s');spec=importlib.util.spec_from_file_location('s','%s');"
            "s=importlib.util.module_from_spec(spec);spec.loader.exec_module(s);import lz4.block,luabins;"
            "h,c=s.parse(open(sys.argv[1],'rb').read());g=luabins.load(lz4.block.decompress(c,uncompressed_size=2**25))[0];"
            "print(g['GameState'].get('EasyModeLevel'),len(g['GameState']['RunHistory']))") % (os.path.join(ROOT, "tools"), os.path.join(ROOT, "tools", "save_to_lua.py"))
    r = subprocess.run(["uv", "run", "-q", "--with", "lz4", "python", "-c", code, sav], capture_output=True, text=True)
    return r.stdout.strip()

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--chains", type=int, default=4)
    ap.add_argument("--sim", type=float, default=3.0)
    ap.add_argument("--max-episodes", type=int, default=60)
    ap.add_argument("--inst-base", type=int, default=100)
    ap.add_argument("--seed-base", type=int, default=9000)
    a = ap.parse_args()
    os.makedirs(OUT, exist_ok=True)
    bot_file = os.path.join(OUT, "Bot.lua"); shutil.copy(os.path.join(ROOT, "mod", "Bot.lua"), bot_file)
    subprocess.run([os.path.join(ROOT, "tools", "install_mod.sh")], check=True, capture_output=True)
    stop = threading.Event(); lock = threading.Lock(); counter = [0]
    log = open(os.path.join(OUT, "chains.tsv"), "a")
    def chain(k):
        inst = a.inst_base + k
        state = os.path.join(OUT, f"chain{k}_state.lua")
        if not os.path.exists(state): shutil.copy(os.path.join(DATA, "profile1_state.lua"), state)
        sav = os.path.join(DATA, f"inst{inst}", "home", "Library", "Application Support", "Supergiant Games", "Hades", "Profile2.sav")
        while not stop.is_set():
            with lock:
                if counter[0] >= a.max_episodes: return
                counter[0] += 1; seed = a.seed_base + counter[0]
            rec = os.path.join(OUT, f"chain{k}_seed{seed}.ts")
            if os.path.exists(sav): os.remove(sav)
            r = episode.run(seed, {}, record=rec, sim=a.sim, max_min=90, quiet=True, inst=inst, install=False,
                            bot_file=bot_file, state_file=state, easy_mode=True)
            sc = evaluate.score_run(r); r["score"] = sc
            json.dump(r, open(os.path.join(OUT, f"chain{k}_seed{seed}.json"), "w"), indent=1)
            lvl = easy_level(sav) if os.path.exists(sav) else "?"
            with lock:
                log.write(f"{time.strftime('%H:%M:%S')}\tchain{k}\t{seed}\t{sc['result']}\t{sc['rooms']}\t{sc['bosses']}\t{sc['last_room']}\teasy_level/runs={lvl}\n"); log.flush()
            print(f"chain{k} seed {seed}: {sc} level/runs={lvl}", flush=True)
            if sc["win"]:
                stop.set(); print("WIN", rec, flush=True); return
            if os.path.exists(rec): os.remove(rec)
            if os.path.exists(sav) and r["result"] == "dead":
                save_to_state(sav, state)      # continue from the House like a player
    ts = [threading.Thread(target=chain, args=(k,)) for k in range(1, a.chains + 1)]
    for t in ts: t.start(); time.sleep(20)
    for t in ts: t.join()

if __name__ == "__main__":
    main()
