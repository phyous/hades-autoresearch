# Campaign notebook (game-autoresearch, `campaign` loop mode)

## Contract (Phase 0)
- **Environment path:** `wrap` (Path C, native game). Hades has no headless mode and its combat lives in the C++
  engine, so a bit-exact Rust port is out of scope. We wrap the real game instead: direct-load into the world,
  restore the player's save from Lua, drive the hero with a virtual SDL gamepad, read state from Lua.
- **Stopping rule:** target-bounded — one recorded winning run (Hades defeated, `CurrentRun.Cleared`) on an
  unseen seed, with a hard local wall-clock cap. Compute is local ($0): the game runs on this Mac (M4 Max),
  so the Modal L40S/H100 defaults from the skill do not apply (no GPU training in the loop).
- **Outer loop:** `campaign` (one hypothesis per round, logged here).
- **Throughput levers measured:** `AdjustSimulationSpeed` 3-4x (game sim), uncapped 120 fps, N parallel
  instances via `CFFIXED_USER_HOME` fake homes.
- **Seed partitions:** train 1000-1999, validation 5000-5099, locked final test 9000-9099.
- **Visual verifier:** instead of an HTML replay with extracted sprites we capture the game's own Metal frames
  in-process (100% original assets by construction).

## Log
- **r00_baseline** (8 train seeds, sim 3x): mean score 13; 5/7 runs *stalled* (flow bugs), not deaths.
  Damage: dodges mistimed (1297 dmg landed on telegraphs we dashed for), spike traps 250, crystal beams 322.
- **r01_flowfix** (fountain/door final approach): mean 18.1, 3/8 beat Fury 1, but 7/8 still stall on doors
  (pathing blocked by breakable rocks; PostBoss exit up stairs). Contaminated: Bot.lua edited mid-run →
  now every experiment snapshots its own Bot.lua.
- **H2 (r02):** nav unstick (sidestep + swing), shop item tracking (buy heals when <65% HP),
  combat v2 (fire-moment hook: backpedal during close windups, dash at impact, perpendicular sidestep vs
  ranged fire/beams, trap repulsion).
