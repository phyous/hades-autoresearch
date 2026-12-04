# hades-autoresearch

## Videos — a full winning run

Click a thumbnail to play it on GitHub.

| Full winning run (12x speed, 5:12) | Final fight vs Hades (3x speed, 2:34) |
|---|---|
| [![Full winning run](media/thumb_winning_run.jpg)](media/hades_bot_winning_run_12x.mp4) | [![Final fight vs Hades](media/thumb_final_fight.jpg)](media/hades_bot_final_fight_3x.mp4) |

<video src="media/hades_bot_winning_run_12x.mp4" controls width="100%"></video>

<video src="media/hades_bot_final_fight_3x.mp4" controls width="100%"></video>

Seed 10306, 58 rooms: Tartarus → Asphodel → Elysium → Styx → Hades defeated. The bot plays every fight
through a virtual gamepad. **Hades' God Mode setting was on** (66% damage resistance, earned over earlier
deaths in that save). Without God Mode the bot hasn't won yet. On a locked test of 32 seeds, 30 beat the
first Fury, 7 beat the Bone Hydra, and 2 beat Theseus & Asterius. Details are in [WRITEUP.md](WRITEUP.md).

An autonomous bot that plays **Hades** (Supergiant, Steam macOS build) through a virtual gamepad,
plus the autoresearch loop used to tune it. See `WRITEUP.md` for how it works.

- `native/hadesbot.m` – dylib injected with `DYLD_INSERT_LIBRARIES`: virtual SDL game controller,
  Lua bridge, in-process capture of the game's own Metal frames (ffmpeg).
- `mod/` – Lua mod loaded by the game (`BotMain.lua` bootstrap, `Bot.lua` policy).
- `tools/` – launcher, save converter, mod installer, orchestration.

Nothing from the game (scripts, assets, saves, recordings) is committed.
