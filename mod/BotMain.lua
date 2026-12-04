-- HadesBot entry point (imported at the end of RoomManager.lua by tools/install_mod.sh)
BotRoot = "/Users/py/workspace/hades-autoresearch"
BotDataRoot = "/Users/py/workspace/hades-autoresearch-data"
BotReplDir = "/tmp/hbrepl"

local function blog(s) if BotNative_Log then BotNative_Log(s) end print("BOT " .. s) end
BotLog = blog

-- 1) native bridge
local okInit = loadfile("/hadesbot/init")
blog("native init: " .. tostring(okInit ~= nil) .. " pad=" .. tostring(BotNative_Pad ~= nil))

-- runtime flags (written by the orchestrator); per-instance overrides via env
BotInstanceDir = (BotNative_Env and BotNative_Env("HADESBOT_DIR")) or BotDataRoot
BotReplDir = (BotNative_Env and BotNative_Env("HADESBOT_REPL")) or BotReplDir
local fchunk = loadfile(BotInstanceDir .. "/flags.lua")
BotFlags = (fchunk and fchunk()) or {}

-- 2) restore the player's save state (equivalent of Main Menu -> Continue)
if GameState == nil and not BotFlags.NoRestore then
  local chunk, err = loadfile(BotFlags.StateFile or (BotDataRoot .. "/profile1_state.lua"))
  if chunk then
    local wt, st = _worldTime, _screenTime
    local keep = { BotRoot = BotRoot, BotDataRoot = BotDataRoot, BotReplDir = BotReplDir, BotLog = BotLog,
                   BotFlags = BotFlags, BotInstanceDir = BotInstanceDir }
    Load(chunk())
    _worldTime, _screenTime = wt, st   -- the engine re-syncs its clock after a real load; do the same
    -- saves written during bot play contain the bot's own globals (Save() stores all non-function
    -- globals); drop them so a continued save starts a fresh episode, then restore this boot's config
    for k, v in pairs(_G) do
      if type(k) == "string" and k:sub(1, 3) == "Bot" and type(v) ~= "function" then _G[k] = nil end
    end
    for k, v in pairs(keep) do _G[k] = v end
    blog("restored save: runs=" .. tostring(GameState and #GameState.RunHistory))
  else
    blog("save restore failed: " .. tostring(err))
  end
end

-- 3) live REPL: executes /tmp/hbrepl/<n>.lua in order (screen-time poll, survives pauses)
BotReplNext = BotReplNext or 1
function BotReplPoll()
  while true do
    local chunk, err = loadfile(BotReplDir .. "/" .. BotReplNext .. ".lua")
    if chunk then
      local n = BotReplNext
      BotReplNext = BotReplNext + 1
      local ok, res = pcall(chunk)
      blog("REPL[" .. n .. "] " .. (ok and "ok " or "ERR ") .. tostring(res))
    elseif err and not string.find(err, "cannot open") then
      blog("REPL[" .. BotReplNext .. "] syntax " .. tostring(err))
      BotReplNext = BotReplNext + 1
    end
    waitScreenTime(0.2)
  end
end
if not BotReplStarted then BotReplStarted = true thread(BotReplPoll) end

-- 4) bot logic (hot-reloadable via REPL: BotReload())
function BotReload()
  local botChunk, berr = loadfile(BotFlags.BotFile or (BotRoot .. "/mod/Bot.lua"))
  if botChunk then botChunk() blog("Bot.lua (re)loaded") return true else blog("Bot.lua load error: " .. tostring(berr)) return false end
end
BotReload()
