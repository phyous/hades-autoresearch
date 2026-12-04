-- v0 smoke test: drive the virtual pad, log weapon events, record a short clip
local blog = BotLog
local B = { A=0, B=1, X=2, Y=3, BACK=4, GUIDE=5, START=6, LS=7, RS=8, LB=9, RB=10, UP=11, DOWN=12, LEFT=13, RIGHT=14 }
BotButtons = B

function BotPad(lx, ly, rx, ry, lt, rt, mask)
  BotNative_Pad(lx or 0, ly or 0, rx or 0, ry or 0, lt or -1, rt or -1, mask or 0)
end

OnWeaponFired{ function(args)
  if args.OwnerTable == CurrentRun.Hero then blog("fired " .. tostring(args.name)) end
end }

local function heroXY()
  local id = CurrentRun.Hero.ObjectId
  local loc = GetLocation and GetLocation({ Id = id })
  return loc
end

function BotSmoke()
  wait(3.0)
  local id = CurrentRun.Hero.ObjectId
  blog("smoke start map=" .. GetMapName({}) .. " hero=" .. tostring(id))
  BotNative_Record("start", BotDataRoot .. "/smoke.mp4", 30, 2)
  for _, dir in ipairs({ {1,0}, {0,1}, {-1,0}, {0,-1} }) do
    BotPad(dir[1], dir[2])
    wait(1.0)
    local l = GetLocation({ Id = id }) or {}
    blog(string.format("stick %d,%d -> loc x=%s y=%s", dir[1], dir[2], tostring(l.X), tostring(l.Y)))
  end
  BotPad(0, 0)
  for name, bit in pairs(B) do
    BotPad(0, 0, 0, 0, -1, -1, 2 ^ bit) wait(0.15)
    BotPad(0, 0) wait(0.6)
    blog("pressed " .. name)
  end
  BotPad(0,0,0,0, 1, -1) wait(0.3) BotPad(0,0) wait(0.5) blog("pressed LT")
  BotPad(0,0,0,0, -1, 1) wait(0.3) BotPad(0,0) wait(0.5) blog("pressed RT")
  BotNative_Record("stop")
  wait(0.5)
  blog("smoke done frames=" .. tostring(BotNative_RecFrames()))
end

OnAnyLoad{ function(args)
  blog("onload " .. tostring(args.name))
  if args.name == "RoomPreRun" and not BotSmokeStarted then
    BotSmokeStarted = true
    thread(BotSmoke)
  end
end }
BotNative_Record("start", BotDataRoot .. "/boot.ts", 10, 6)
thread(function()
  for i = 1, 20 do
    waitScreenTime(1.0)
    blog(string.format("tick world=%.2f screen=%.2f", _worldTime or -1, _screenTime or -1))
  end
end)
blog("Bot.lua loaded (smoke)")
