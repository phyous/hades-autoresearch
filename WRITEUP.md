# A Hades bot built with the game-autoresearch workflow

This is a bot that plays **Hades** (Supergiant Games, the Steam macOS build) from start to finish.
It plays as Zagreus through a **virtual gamepad**, sees the game through its own Lua state, and was
tuned by an automated research loop that ran on the Mac. This document covers how it works, what
was tried, and what was measured.

> Status and results are in the **Results** section at the bottom (updated as the campaign runs).

---

## 1. Getting the game running with nobody at the keyboard

The session had no screen-control tools and no Screen Recording or Accessibility permission. Every
step therefore had to work through files, processes and the game's own code.

| Step | How |
|---|---|
| Install | The account already owned Hades. I wrote a Steam app manifest (`appmanifest_1145360.acf`, `StateFlags 1026`) into the library folder and restarted Steam with `steam://exit`. Steam then downloaded the game (10.7 GB). No clicks were needed. |
| Skip the menu | The engine reads developer config keys from `Profile*.sjson`. Disassembling `LaunchScreen::OnExit` showed that `DirectLoadShell = false` bypasses the main menu and calls `World::Start()`, which loads `DirectLoad = "RoomPreRun"` (the courtyard before a run). |
| Keep the player's progress | `.sav` files are `SGB1` header + LZ4 block + [luabins](https://github.com/agladysh/luabins). `tools/save_to_lua.py` decodes the save into a Lua chunk. At boot the mod calls the game's own `Load(data)` (`Main.lua`), which is what "Continue" does. The save keeps 34 runs, the Mirror upgrades, all weapons and Lucky Tooth. The real save slot (Profile1) is never written; the bot plays in Profile2 and in throwaway fake homes. |
| Run unfocused | `RequireFocusToUpdate = false`, uncapped frame rate (`SwapInterval = 0`): about 120 fps under Rosetta on an M4 Max. |

## 2. The bridge: `native/hadesbot.dylib`

The game is an ad-hoc-signed x86_64 binary without the hardened runtime, so a dylib can be loaded
into it with `DYLD_INSERT_LIBRARIES`. The dylib does three things:

1. **Lua bridge.** It interposes `fopen`. When the mod calls `loadfile("/hadesbot/init")`, the dylib
   finds the game's `lua_State` (`sgg::ScriptManager::LUA_INTERFACE`, a symbol in the unstripped
   binary). It then registers C functions into Lua: `BotNative_Pad`, `BotNative_Log`,
   `BotNative_Record`, `BotNative_Snap`, `BotNative_Env`. The game's Lua has `io`/`os` stripped,
   so this is the only way out of the sandbox, together with `print` to stdout and `loadfile` for
   input.
2. **Virtual gamepad.** It calls `SDL_JoystickAttachVirtual` from the game's own SDL2. The engine
   sees a real game controller. The bot's only combat actions are stick axes and buttons:
   A = dash, X = attack, Y = special, B = cast, RB = interact.
3. **Recording.** It swizzles `-[CAMetalLayer nextDrawable]`. For each presented frame it blits the
   drawable into a shared buffer and pipes raw BGRA into `ffmpeg` (`h264_videotoolbox`). This is
   the game recording itself, so no screen-capture permission is involved. It also means the
   "visual replay verifier" from the skill uses 100% original in-game assets.

## 3. The bot (`mod/Bot.lua`, hot-reloadable through a file-based REPL)

**What the bot can see** (only information a player has on screen):
- the hero's and enemies' positions, health and invulnerability (`ActiveEnemies`, `GetLocation`);
- enemy **windups**: the bot wraps the game's `AttackOnce`, so it learns that an enemy is starting
  a telegraphed attack, with what weapon, and the windup length;
- enemy **fire moments**: it wraps `AttackerFireWeapon`;
- hazards: traps, lava tiles and mines, classified by unit name.

**Combat** (a hand-written controller with about 30 tunable parameters):
- Movement is a sum of vectors: keep a preferred distance to the target, push away from crowds,
  pull toward the arena centroid (to avoid corners), strafe, and push away from hazards.
- Dodging dashes **at the enemy's actual fire moment**. Instrumentation showed that hits land about
  0.05 s after `AttackerFireWeapon` and about 0.12 s after the estimated impact. The first version
  dashed about 0.3 s too early, so its invulnerability frames ended before the hit.
- Shield of Chaos specifics: the special throw (Y) is used at range, the bash (X) up close. Holding
  X blocks frontal projectiles; releasing it fires a Bull Rush.

**Everything outside combat:**
- Rewards and doors: walk there with engine pathfinding (the same `Move` the game uses for
  cutscenes), finish the approach with the stick, then press RB.
- Menus: the bot injects the chosen button into the screen's own input loop
  (`NotifyResultsTable` + `notifyExistingWaiters`), which is exactly what a click does.
- Boons are scored by rarity, slot, and a preference for defensive boons. Doors are scored by
  reward. The shop buys healing below 65% HP, plus hearts, Poms and hammers.
- One fallback: if the bot is next to a cleared room's chosen exit and four presses have not
  worked (for example the post-Fury staircase), it calls the door's own `AttemptUseDoor`. This
  is logged as `door_fallback`.

## 4. The research loop (adapted from the game-autoresearch skill)

| Skill default | What I did, and why |
|---|---|
| Decompile → clean-room Rust sim | Not feasible. Hades' combat (physics, projectiles, AI movement) lives in the C++ engine. I took **Path C "wrap"** and drove the real game as the environment. |
| Modal L40S/H100 benchmarking | There is no GPU training in the loop, so compute is local and costs $0. Throughput came from the game itself: `AdjustSimulationSpeed` at 3x, uncapped fps, and **6–10 parallel game instances** (each one gets a fake `$HOME` via `CFFIXED_USER_HOME`, so saves never collide). |
| HTML replay verifier with extracted sprites | Replaced by in-process capture of the real frames. |
| 3-tier seeds | Train 1000–1999, validation 5000–5099, locked final test 9000+ (`NextSeeds[1]` set before `StartOver`). |
| Campaign loop + `NOTES.md` | One hypothesis per round, each evaluated on 16 seeds with the policy file snapshotted per experiment. Every hit is attributed by attacker, weapon and timing, so each hypothesis was chosen from data. |

Tooling: `tools/episode.py` (one episode → JSON), `tools/evaluate.py` (N seeds × K instances),
`tools/analyze.py` (damage by source, timing), `tools/search.py` (ratchet random search),
`tools/repl.py` (live Lua REPL into a running game).

## 5. What the research loop found (selected rounds; full log in `NOTES.md`)

Every round was evaluated on the same 16 training seeds (1000–1015) at 3x sim speed. Score per run =
rooms reached + 15 per boss cleared + 200 for a win. A rerun of an identical policy (r05 vs r05b) showed
roughly ±5 points of noise, so decisions also used a steadier metric: damage taken per room.

| Round | Change (hypothesis) | Mean score | Notes |
|---|---|---|---|
| r00 | baseline: walk/fight/collect/doors | 13 | 5/7 runs *stalled* (navigation and menu bugs) |
| r02 | interact-press timing, nav unstick | 24 | 5/8 beat the 1st Fury, then all stalled at the stairs exit |
| r04 | Rail vs Shield, 16 seeds | 4.9 vs 15.3 | Shield (Aspect of Chaos) kept |
| r05 | dash at the enemy's *fire* moment (measured: hits land ~0.05 s after fire) | 20 | first big combat gain |
| r10 | **block removed** (it had doubled Tartarus damage/room, 13 → 29) + kiting | 19 | Tartarus damage/room 15 |
| r12 | weapon-class threat rules for the Furies | 28 | 13/16 beat the 1st Fury |
| r14–r17 | learned lava maps + A* over cells the hero has safely stood on | 31–33 | out-of-combat lava damage eliminated |
| r20 | interaction / exit fallbacks | 35 | 16 boss kills in 16 runs |
| r22 | aggro stalemate fixes | 31 | **first no-assist runs reach Elysium** |
| r25 | Styx hub logic (Satyr Sack → Cerberus) | 36 | 7/16 die at the Bone Hydra |

Things that only showed up through instrumentation:
- **Dash timing.** Logging every hit's time relative to the enemy's windup and fire showed the bot
  dashed about 0.3 s too early, so its invulnerability frames had ended before the hit landed.
- **The Shield block hurt more than it helped.** Standing still to block let melee enemies hit from
  behind.
- **Asphodel lava damage was mostly taken outside combat** (1,815 of about 3,500 damage came from
  walking to the exit), because the engine's pathfinder walks straight through lava. That led to the
  A* planner over learned safe cells.
- **A lava-map bug.** Every lava contact permanently branded a cell, so the Hydra arena ended up
  "1,202 lava, 157 safe" even though its floor is mostly stone. The maps now use evidence counts.
- **Saves carry the bot's own state.** `Save()` stores every non-function Lua global, so continuing
  a save the bot itself wrote resumed with "episode ended". The bot now clears its own globals after
  a restore.

| r27 | lava maps from evidence counts (the Hydra arena had been branded "all lava") | 39 | 2 runs reach Theseus & Asterius |
| r29 | A* through unexplored cells (never known lava); Hydra aggro fixes | **42.9** | 19 boss kills in 16 runs; **one run reached Hades** |

## Results

### The winning run (video)
- **Run:** God Mode chain 3, seed 10306.
- **Result:** Hades defeated after 58 rooms, about 62 minutes of game time (21 minutes of wall time at 3x simulation).
- **Route:** Tartarus (Tisiphone) → Asphodel (Bone Hydra) → Elysium (Theseus & Asterius) → Styx
  (13 tunnel rooms, Satyr Sack, Cerberus) → Hades. Weapon: Shield of Chaos.
- **Controls:** the bot played every fight and every dash through the virtual gamepad.
- **Fallback used:** the door-use fallback 12 times (stairs and exits it couldn't walk into exactly).
- **Videos** (in `~/workspace/hades-autoresearch-data/deliverables/`):
  - `hades_bot_winning_run_12x.mp4`: the whole run, 5:12 at 12x game speed;
  - `hades_bot_final_fight_3x.mp4`: the Hades fight, 2:34 at 3x.
- A second God Mode chain also won (seed 10308, 57 rooms).

**About God Mode.** Both winning runs had Hades' built-in **God Mode** accessibility option on. It gives 20%
damage resistance, plus 2% per death, capped at 80%, and the counter persists in the save. I used it the way
the game intends: each God Mode "chain" kept playing consecutive runs in its own save (death → House →
new run), so resistance grew with deaths, exactly as it would for a player. The winning run started at
level 23, which is **66% damage resistance**. Nothing else was modified: no stat edits, no invulnerability,
no skipped fights.

### Without God Mode
On the 16 training seeds the best policy (r29) averages **25 rooms and 1.2 boss kills per run**. Every run
beats the first Fury. About a third reach Elysium, and one reached Hades. It has **not** won a run without
God Mode yet. The remaining gap is mostly HP economy: the bot arrives at the Hydra and later bosses with its
Death Defiances already spent.

Locked final test (fresh seeds 20000–20031, never used for tuning, current policy, no God Mode):


| Milestone | Runs (of 32) |
|---|---|
| Beat the 1st Fury (Tartarus) | 30 |
| Beat the Bone Hydra (Asphodel) | 7 |
| Beat Theseus & Asterius (Elysium) | 2 (the best run reached the Styx tunnels, room 49) |
| Reached Hades | 0 |
| **Won** | **0** |

Mean score 43.2 and 24.9 rooms per run, matching the training-seed numbers (42.9 / 25.1), so the policy
did not overfit the 16 training seeds. The Bone Hydra is where most runs end.

### Honest list of non-gamepad actions
| What | Why |
|---|---|
| Menus (boon choice, the run-clear screen) | The bot injects the chosen button into the game's own screen-input loop, which is equivalent to a click. Dialogue is advanced with the gamepad's A button. |
| Out-of-combat walking | Engine `Move` pathfinding or the bot's own A* over learned safe cells, then a final approach with the stick and RB to interact. |
| Door / pickup fallbacks | After 4–5 failed presses next to an object, the bot calls that object's own use handler (`AttemptUseDoor`, `HandleLootPickup`, `PurchaseConsumableItem`). This is logged as `door_fallback` / `use_fallback`. |
| Starting a run | The courtyard exit's own `StartOver()` at 0 Heat. |
| Debug invulnerability | Used **only** in separate mapping and coverage runs, never in evaluations or the winning runs. |

### How to run it
```sh
tools/install_mod.sh                                         # adds Import "BotMain.lua" to RoomManager.lua
python3 tools/episode.py --seed 123 --sim 3 --record out.ts  # one recorded episode
python3 tools/evaluate.py --name exp --seeds 1000-1015 --workers 5 --sim 3
python3 tools/godmode_chain.py --chains 4 --sim 3            # God Mode track
python3 tools/make_video.py out.ts out.mp4 --speed 4 --caption "..."
```
`tools/uninstall_mod.sh` puts everything back: it restores the vanilla scripts, points the save back
at Profile1, and moves the bot's Profile2 files into `hades-autoresearch-data/bot-profile`. It has
already been run. Steam's "Verify integrity of game files" also restores the vanilla scripts. Your own save (Profile1) was never
written: it was backed up first, and the bot only ever played in Profile2 or in throwaway homes.
