# hades-autoresearch

An autonomous bot that plays **Hades** (Supergiant, Steam macOS build) through a virtual gamepad,
plus the autoresearch loop used to tune it. See `WRITEUP.md` for how it works.

- `native/hadesbot.m` – dylib injected with `DYLD_INSERT_LIBRARIES`: virtual SDL game controller,
  Lua bridge, in-process capture of the game's own Metal frames (ffmpeg).
- `mod/` – Lua mod loaded by the game (`BotMain.lua` bootstrap, `Bot.lua` policy).
- `tools/` – launcher, save converter, mod installer, orchestration.

Nothing from the game (scripts, assets, saves, recordings) is committed.
