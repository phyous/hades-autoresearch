#!/usr/bin/env python3
"""Ratchet random search over Bot.lua numeric parameters (outer autoresearch loop, git-ratchet style).

Each round: perturb the incumbent's parameters (log-normal, sigma), evaluate the candidate on a fixed
train-seed block, keep it if mean score beats the incumbent. Results append to runs/search_<name>.tsv.
usage: tools/search.py --name s1 --seeds 1100-1107 --rounds 10 --workers 6
"""
import argparse, json, math, os, random, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

SPACE = {  # name: (lo, hi)
    "PreferredDist": (220, 520), "MinDist": (140, 330), "CrowdRadius": (250, 600), "CrowdWeight": (0.3, 2.0),
    "CenterWeight": (0.0, 1.0), "StrafeWeight": (0.0, 1.2), "AttackRange": (180, 330), "SpecialRange": (500, 1100),
    "SpecialEvery": (0.6, 2.0), "MeleeThreatDist": (220, 450), "ThreatWeight": (0.5, 3.0), "SidestepWeight": (0.5, 2.5),
    "DangerWeight": (0.8, 3.5), "HazardWeight": (0.8, 3.5), "FireDashDist": (150, 360), "BlockHold": (0.2, 0.9),
    "BlockMinDist": (180, 450), "DashCooldown": (0.3, 0.8),
}

def evaluate(name, params, seeds, workers):
    cmd = [sys.executable, os.path.join(ROOT, "tools", "evaluate.py"), "--name", name, "--seeds", seeds,
           "--workers", str(workers), "--sim", "3", "--params-json", json.dumps(params)]
    out = subprocess.run(cmd, capture_output=True, text=True).stdout.strip().splitlines()
    return json.loads(out[-1])

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", required=True)
    ap.add_argument("--seeds", required=True)
    ap.add_argument("--rounds", type=int, default=8)
    ap.add_argument("--workers", type=int, default=6)
    ap.add_argument("--sigma", type=float, default=0.25)
    ap.add_argument("--start", default=None, help="json file with incumbent params")
    a = ap.parse_args()
    tsv = os.path.join(ROOT, "runs", f"search_{a.name}.tsv")
    inc = json.load(open(a.start)) if a.start else {}
    inc_res = evaluate(f"{a.name}_r0", inc, a.seeds, a.workers)
    best = inc_res["mean_score"]
    with open(tsv, "a") as f: f.write(f"0\t{best:.2f}\tkeep\t{json.dumps(inc)}\n")
    print("incumbent", best, flush=True)
    for r in range(1, a.rounds + 1):
        cand = dict(inc)
        keys = random.sample(list(SPACE), k=random.randint(2, 5))
        for k in keys:
            lo, hi = SPACE[k]
            cur = cand.get(k, (lo + hi) / 2)
            v = cur * math.exp(random.gauss(0, a.sigma))
            cand[k] = round(min(hi, max(lo, v)), 3)
        res = evaluate(f"{a.name}_r{r}", cand, a.seeds, a.workers)
        sc = res["mean_score"]
        keep = sc > best
        with open(tsv, "a") as f: f.write(f"{r}\t{sc:.2f}\t{'keep' if keep else 'drop'}\t{json.dumps(cand)}\n")
        print(f"round {r}: {sc:.2f} ({'KEEP' if keep else 'drop'}) {keys}", flush=True)
        if keep:
            inc, best = cand, sc
            json.dump(inc, open(os.path.join(ROOT, "runs", f"search_{a.name}_best.json"), "w"), indent=1)
    print("best", best, json.dumps(inc))

if __name__ == "__main__":
    main()
