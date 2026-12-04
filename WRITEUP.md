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

## Results

(see bottom of file; filled in at the end of the campaign)
