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
- **r02_nav_combat2**: mean 23.8, 5/8 beat Fury 1 (from 3/8); all 5 then stalled at the A_PostBoss01 exit.
  Root causes found live: (a) RB press swallowed because the next tick re-issued pathing (input block);
  (b) PostBoss exit unreachable by pathing/stick. Fix: hold still 0.5s after a press; door-use fallback
  (`AttemptUseDoor`, logged) after 4 presses or 20s near the chosen door.
- **H3 (r03):** shield block vs ranged threats (hold X facing the shooter, release = Bull Rush) + fixes.
- **r04 (16 seeds):** shield 15.3 (3/16 Fury kills) vs rail 4.9 (dies ~room 5) → keep Shield (Aspect of Chaos).
- Hit-timing instrumentation (dtI/dtF): melee hits land ~0.12s *after* the estimated impact and ~0.05s after
  `AttackerFireWeapon`; our dashes fired 0.15-0.56s before the hit (i-frames over). Lava tiles killed a run
  (80 HP in 1.1s) because lava wasn't classified as a hazard.
- **H4 (r05):** dash on the enemy's actual fire event (close enemies), name-based hazards (lava radius 330),
  escape-dash after any hazard hit.
- **r05_firedash (16 seeds):** mean 20.3 (+5.0 vs r04), 7 boss kills (vs 3). Remaining top damage: grenadier lobs
  (land ~1.15s after fire at our firing-time position), slow skull projectiles (650 u/s, 0.7-1.9s flight), Alecto.
- **H5 (r06):** danger zones = our position at enemy fire time until estimated arrival (lob 1.2s; straight d/650);
  move away (perpendicular for straight shots), dash if still inside at arrival; shield block window extended
  to arrival; defensive boon priorities (Athena dash etc.).
- **r06_dangerzones:** REGRESSION 11.0 (vs 20.3): 6/16 combat stalls — danger zones + block made the bot block
  turrets forever and never attack. Fix (r07): block only in the last 0.45s before arrival, allow the shield
  throw while threatened, DangerWeight 1.6.
- **Noise check:** r05 policy re-run (r05b) scored 14.5 vs 20.3 → ±5 noise at 16 seeds (boss kills dominate).
  Switched the decision metric to **Tartarus non-boss damage taken per room** (much steadier):
  r02 13.1 → r03 (shield block added) 29.2 → r04-r07 25-30. **The block has been hurting since r03.**
  Kite params (r09, partial n=7): 13.5. 1x sim speed (r08, partial n=5): 38.6 → not better, stopped.
- **H6 (r10):** kiting + EnableBlock=false.
- **r09_kite** (block still on): 14.5, Tartarus dmg/room 15.6 but 5/16 *RoomOpening combat stalls* (kites forever,
  never finishes the last enemy). **r10_kite_noblock**: 18.9, dmg/room 15.3, no stalls; deaths now at Furies
  (A_Boss01 x4, A_Boss02 x2, A_Boss03 x1).
- **H7 (r11):** new defaults = kite + no block + aggression fallback (close in to melee if enemy HP hasn't dropped
  for 4s) + danger zones + defensive boon bonuses.
- **r11_kite_aggro:** big jump — 11/15 beat Fury 1 and reach Asphodel, 2 reach the Hydra (mean ~30).
  Asphodel damage is ~85% LAVA (LavaTile* 3100 of ~3700).
- **H8 (r12):** weapon-class threat rules for Furies (whip/spin AoE radius 480, lunges dash at fire+travel,
  lightning as lob zones; PreFireDuration added to timings) + learned lava memory (burned cells from damage,
  flee to a safe position from >=0.5s ago, dash if still burning, avoid known cells).
- **r12_furylava:** 28.3, **13/16 beat Fury 1**, Tartarus dmg/room 8.3 (from 15). Deaths now ~all in early Asphodel
  rooms from lava (lava fields span the floor; "flee to a position 0.5s ago" lands back in lava).
- Lava v2: flee to nearest *known-safe cell*; lava/safe cells are logged (`EV cell`) and merged by the
  orchestrator into `lava_maps.lua` keyed by room+flip, loaded at boot → the bot learns room geometry across
  episodes. A mapping phase uses debug-invulnerable runs (seeds 2000+, never used for evaluation) to harvest
  maps faster; lava contact registers even while invulnerable.
- **Coverage (debug-invulnerable, seed 1003):** full flow verified end to end — Tartarus → Asphodel (Hydra; fixed
  NaN-located spawns poisoning target selection) → Elysium → Styx hub/tunnels (fixed: talk to Cerberus to hand over
  the Satyr Sack) → **Hades defeated → RunClear → `runend win`**. Also fixed an infinite lava-flee loop (cap 2.5s).
  Mapping phase m01 (16 invulnerable runs, seeds 2000-2015): 67 rooms mapped, 244 lava cells, 1830 safe cells.
- **H9 (r13):** current policy + learned lava maps.
- **r13_lavamaps:** 25.8, 10/16 Fury kills; lava still ~3000 dmg in Asphodel (1900 small hits); 6 Tartarus
  "advance" stalls (encounter waiting for the hero; probably enemies with NaN coordinates now skipped).
- **H10 (r14):** NaN fallback via GetDistance/GetAngleBetween; wander after 15s of "advance"; local planner
  (16 directions, lookahead cells: known lava -3, unexplored -0.15) for movement and dash direction in lava
  rooms; shorter spacing in lava rooms (400/280). More invulnerable mapping first (m02).
- **r14_planner:** **31.3 (best)**, 13/16 Fury kills, mean 19 rooms, 2 reach the Hydra. Lava still ~3000 dmg;
  3 deaths in B_Story01 *out of combat* (engine pathing walks through lava for 45s).
- **H11 (r15):** during navigation, a lava hit switches to planner steering (known-lava-avoiding) for 0.9s.
- **r16_modes:** 28.1. Lava-by-mode breakdown is decisive: of ~3500 lava dmg, **exit-walking 1815 + out-of-combat
  flee 1254 + collect 272**, in-combat only ~185. The engine pathfinder walks straight through lava.
- **H12 (r17):** in lava rooms, out-of-combat navigation follows an A* path over cells the bot has safely stood on
  (learned maps); if it still burns on the way to the exit (6 lava hits), use the door's own handler.
- God Mode chains running in parallel (separate track). Fixed: Save() stores the bot's own globals, so continuing
  a bot-written save carried "episode ended" state → BotMain clears Bot* globals after restoring.
- **r17_astar:** **32.9 (best)**, 14/16 Fury kills, mean 19.8 rooms. Exit-walk lava eliminated; remaining lava:
  collect 1509 (mostly Eurydice's B_Story01 across lava: 4/10 deaths) + low-HP out-of-combat flee 929.
- **H13 (r18):** avoid B_Story* doors; in lava rooms only buy shop items reachable by a known-safe path.
  God Mode chains restarted on this policy (chain saves persist).
- **r18_story:** 26.3 (10 boss kills; within noise of r17) — but lava damage collapsed to 385 (combat only).
  Furies are the wall again: lightning attacks (Chase/Rage/Cardinal/Line, ~2500 dmg) land 2.6-3.7s after fire
  at the hero's *current* position. Also found: Trials of the Gods stalled (encounter waits for a boon pick).
- **H14 (r19):** keep circling at full speed for 4.5s after any lightning/chase attack; collect before
  waiting in trial rooms.
- **r19_keepmoving:** see summary; remaining stalls: exit nav >2 min without fallback, a Nectar pickup that never
  registers (blocks exits), Asphodel reprieve fountain. God Mode chain1/chain3 reached Elysium (level 6 = 32% DR).
- **H15 (r20):** use_fallback (HandleLootPickup / PurchaseConsumableItem after 5 presses within 450u) and exit
  fallback after 30s in the exit state regardless of distance.
- **r20_fallbacks:** **35.1 (best)**, 16 boss kills in 16 runs, mean 20 rooms. Deaths/stalls: B_Reprieve01 x3,
  B_Boss01 (Hydra) x3, B_Story01 x2, B_Shop01 x2.
- r21 (lava-accept for blocking objects, lava-NPC skip, Hydra Touchdown as lob, trap zones) — rerun after a
  harness bug (pkill matched its own shell) killed the first attempt.
- **r21_lavablock:** see summary; all runs beat Fury 1; new Asphodel stall: aggro vs Burrowers across lava
  (out of throw range, planner refuses lava). Fix (r22): aggro throws to 1600u; after 8s aggro stalemate at >50% HP,
  allow lava crossing for 3s.
- **r22_aggrolava:** **2 runs reached Elysium** (first in the no-assist track). Stalls: B_Reprieve01 fountain at
  33% HP (lava-accept needed >40%), Eurydice blocks exits (skipping her stalls), one unkillable Tartarus target.
- **H17 (r23):** always accept lava for exit-blocking objects (no low-HP flee meanwhile); stalemate logging.
- **r23_blocking:** 0 stalls in the first 10; 6/10 reached the Hydra and died there (enter drained; Hydra-arena lava
  445 dmg). Chains still stalled in B_Reprieve01: A* path-following had no stuck detection.
- **H18 (r24):** A* follow progress check (ban safe path for 5s after 1.5s without progress).
- **r24_astarstuck:** 16/16 finished without stalls; 6 reach the Hydra (deaths: Hydra x6, Asphodel minibosses/rooms).
- **God Mode chain3 (level 15, 50% DR) reached the Styx hub (69 rooms, 3 bosses incl. Theseus+Asterius)**, then stalled:
  kept exploring tunnels after getting the Satyr Sack, and after talking to Cerberus kept walking to him.
  Fix: hub door score ±300 on D_Boss01 by sack possession; Cerberus done after one talk or 15s.
- **r25_styx:** **36.2 (best)**, 16/16 beat Fury 1, **7/16 die at the Hydra** (the wall for both tracks). Recorded a
  Hydra death: entered at 56/150 HP with Death Defiances spent; died to ramping arena lava. HP economy is the issue.
- **H19 (r26):** HP-aware door scoring (heal drops +(1-hp)*80, reprieve +(1-hp)*70, shop +25 below 60%), special-slot
  boons first (the throw is the kiting bot's main damage).
- **Lava-map bug found:** the Hydra arena map had 1202 lava vs 157 safe cells (arena is mostly stone) — every lava
  contact permanently branded a cell, so temporary/large-area lava contacts poisoned whole rooms and the planner/A*
  degenerated exactly in the Hydra fight. Fix: persistent maps from evidence counts (lava only if >=2 episodes and
  >=2x the safe evidence; rebuilt from 532 historical episodes), and fresh in-episode burns expire after 25s.
- **r26_hpecon:**  — r27 adds the lava-map fixes.
- **God Mode chain1 reached Hades (D_Boss01)** at level 19 (58% DR), 3 bosses down, died in the fight (bident strike/
  spin, HadesAmmo, cast beam). Elysium stall: Thanatos encounter — the devotion pre-collect rule talked to Thanatos
  mid-fight, burning his interaction tries. Fix: pre-collect boons only during encounters.
- **r27_lavafix:** **39.0 (best)**, 17 boss kills in 16 runs (some past the Hydra); mean 23 rooms.
- **r28_thanatos:** see summary. God Mode chain1 reached Hades again (level 21, 62% DR).
  Eurydice room (B_Story01) deaths: she blocks the exit (non-combat story encounter) and sits past a lava pool; A* only
  used known-safe cells (sparse there) so it fell back to engine pathing through lava.
- **H20 (r29):** A* may cross unexplored cells (cost 2.5) but never known lava (bounded search box); aggro HP-progress
  ignores invulnerable enemies (Hydra phases) and never unlocks lava-crossing in boss rooms.
- **r29_astar2:** **42.9 (best)**, 19 boss kills, **one no-assist run reached Hades (D_Boss01)**.
- **God Mode track: two wins** — chain3 seed 10306 (58 rooms, level 23 = 66% DR) and chain1 seed 10308 (57 rooms).
  Both recorded; video = chain3_seed10306.
- **Locked final test (no God Mode):** seeds 20000-20031 (fresh; 9000+ were consumed by the God Mode chains), policy =
  current mod/Bot.lua (r29 + lava-safe aim nudges), all episodes recorded, losers deleted.
- **Locked final test (seeds 20000-20031, no God Mode):** 30/32 beat Fury 1, 7/32 beat the Hydra, 2/32 beat
  Theseus+Asterius (best: room 49, Styx tunnels), 0 reached Hades, 0 wins. Mean score 43.2 (train 42.9) — no
  overfit; the Hydra is the main wall.
- Cleanup: mod uninstalled from the game files, activeProfile restored to Profile1, bot profile moved to
  hades-autoresearch-data/bot-profile (episode.py reads its config from there).
