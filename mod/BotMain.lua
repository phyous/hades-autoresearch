-- HadesBot entry point (imported at the end of RoomManager.lua by tools/install_mod.sh)
BotRoot = "/Users/py/workspace/hades-autoresearch"
BotDataRoot = "/Users/py/workspace/hades-autoresearch-data"

local function blog(s) if BotNative_Log then BotNative_Log(s) end print("BOT " .. s) end
BotLog = blog

-- 1) native bridge
local okInit = loadfile("/hadesbot/init")
blog("native init: " .. tostring(okInit ~= nil) .. " pad=" .. tostring(BotNative_Pad ~= nil))

-- runtime flags (written by the orchestrator)
local fchunk = loadfile(BotDataRoot .. "/flags.lua")
BotFlags = (fchunk and fchunk()) or {}

-- 2) restore the player's save state (equivalent of Main Menu -> Continue)
if GameState == nil and not BotFlags.NoRestore then
  local chunk, err = loadfile(BotDataRoot .. "/profile1_state.lua")
  if chunk then
    local wt, st = _worldTime, _screenTime
    Load(chunk())
    _worldTime, _screenTime = wt, st   -- engine re-syncs its clock after a real load; do the same
    blog("restored save: runs=" .. tostring(GameState and #GameState.RunHistory) .. " cleared=" .. tostring(GetNumRunsCleared and GetNumRunsCleared()))
  else
    blog("save restore failed: " .. tostring(err))
  end
end

-- 3) bot logic (reloadable)
local botChunk, berr = loadfile(BotRoot .. "/mod/Bot.lua")
if botChunk then botChunk() else blog("Bot.lua load error: " .. tostring(berr)) end
