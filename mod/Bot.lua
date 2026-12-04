-- HadesBot policy (hot-reloadable). The bot acts ONLY through the virtual gamepad for
-- movement/combat/interaction; menus (boon choice, door choice confirmations) call the same
-- Lua handlers that the UI buttons call. Perception reads game state (positions, health,
-- enemy telegraphs) that a human would see on screen.
local blog = BotLog

------------------------------------------------------------------------------------------
-- Parameters (tuned by the outer autoresearch loop; overridable via flags.lua BotParams)
------------------------------------------------------------------------------------------
BotDefaultParams = {
  Weapon = "ShieldWeapon",
  SimSpeed = 1.0,
  -- spacing
  PreferredDist = 620,     -- desired distance to current target (kiting; shield throw does the work)
  MinDist = 420,           -- closer than this to any enemy -> back off
  CrowdRadius = 550,       -- enemies within this push us away
  CrowdWeight = 1.0,
  CenterWeight = 0.35,     -- pull toward the arena centroid (avoid corners)
  StrafeWeight = 0.9,      -- circle the target when in band
  -- attacks
  AttackRange = 150,       -- melee reach for X (only when cornered)
  SpecialRange = 1100,     -- ranged special (shield throw / spear throw / rail bomb)
  SpecialEvery = 0.75,     -- seconds between specials
  CastEvery = 2.0,
  AttackPulse = 0.12,
  -- dodging
  DodgeOnTelegraph = true,
  TelegraphDodgeDist = 650, -- consider windups from enemies within this distance
  DashLead = 0.18,          -- dash this long before estimated impact
  DashCooldown = 0.45,
  ContactDashDist = 120,
  ImpactDash = false,      -- old rule (dash before estimated impact) - measured ~0.3s too early
  FireDashDist = 260,      -- dash when an enemy this close actually fires at us
  FireDashDelay = 0.0,
  AoeThreatDist = 480,     -- whips/spins/slams: back off during windup, dash at fire inside this
  LungeThreatDist = 700,   -- lunges: back off during windup inside this
  LungeDashDist = 1000,    -- lunges: dash at fire + travel time when fired from inside this
  LungeSpeed = 1400,
  KeepMovingTime = 4.5,    -- after a lightning/chase attack keep circling (strikes track our position)
  MeleeThreatDist = 330,   -- telegraphs from enemies closer than this are treated as melee lunges
  ThreatWeight = 1.6,      -- backpedal strength during a close windup
  SidestepTime = 0.7,      -- seconds to sidestep after a ranged enemy fires at us
  SidestepWeight = 1.4,
  DangerWeight = 1.6,
  DangerDash = true,
  ProjSpeed = 650,
  HazardRadius = 170,
  HazardWeight = 2.0,
  -- shield block (hold Attack = frontal block, release = Bull Rush)
  EnableBlock = false,     -- measured: blocking raised Tartarus dmg/room 13 -> 29
  BlockWindow = 0.55,      -- block ranged shots fired within this window
  BlockHold = 0.5,         -- keep blocking this long after the last threat
  BlockMinDist = 280,
  -- misc
  StuckTime = 0.6,
}

BotWeaponProfiles = {
  ShieldWeapon = {},
  GunWeapon = { PreferredDist = 520, MinDist = 330, AttackRange = 900, SpecialRange = 800, SpecialEvery = 1.6,
                HoldAttack = true, AttackBurst = 0.45, EnableBlock = false, StrafeWeight = 0.8 },
  BowWeapon = { PreferredDist = 560, MinDist = 330, AttackRange = 1000, SpecialRange = 700, SpecialEvery = 1.5,
                ChargeAttack = 0.42, EnableBlock = false, StrafeWeight = 0.8 },
  SpearWeapon = { PreferredDist = 260, MinDist = 170, AttackRange = 300, SpecialRange = 800, SpecialEvery = 2.0, EnableBlock = false },
}
local P = {}
function BotApplyParams()
  P = {}
  for k, v in pairs(BotDefaultParams) do P[k] = v end
  local w = ((BotFlags and BotFlags.BotParams) or {}).Weapon or BotDefaultParams.Weapon
  for k, v in pairs(BotWeaponProfiles[w] or {}) do P[k] = v end
  for k, v in pairs((BotFlags and BotFlags.BotParams) or {}) do P[k] = v end
  BotP = P
end
BotApplyParams()

------------------------------------------------------------------------------------------
-- Pad
------------------------------------------------------------------------------------------
local BTN = { A = 0, B = 1, X = 2, Y = 3, BACK = 4, START = 6, LS = 7, RS = 8, LB = 9, RB = 10 }
BotBTN = BTN
local pad = { lx = 0, ly = 0, held = {}, pulses = {} }
BotPadState = pad

local function padFlush()
  local mask = 0
  local now = _screenTime or 0
  for b, untilT in pairs(pad.pulses) do
    if untilT > now then mask = mask + 2 ^ b else pad.pulses[b] = nil end
  end
  for b, on in pairs(pad.held) do
    if on and not pad.pulses[b] then mask = mask + 2 ^ b end
  end
  BotNative_Pad(pad.lx, pad.ly, 0, 0, -1, -1, mask)
end
BotPadFlush = padFlush

local function stick(x, y)
  local m = math.sqrt(x * x + y * y)
  if m > 1 then x, y = x / m, y / m end
  pad.lx, pad.ly = x, y
end
local function stickAngle(deg, mag)
  local a = math.rad(deg)
  stick(math.cos(a) * (mag or 1), -math.sin(a) * (mag or 1))
end
local function press(b, dur)
  pad.pulses[b] = (_screenTime or 0) + (dur or 0.1)
end
local function release()
  pad.lx, pad.ly = 0, 0
  pad.held = {}
  pad.pulses = {}
  padFlush()
end
BotPress, BotStick, BotStickAngle, BotRelease = press, stick, stickAngle, release

------------------------------------------------------------------------------------------
-- Perception
------------------------------------------------------------------------------------------
local function heroId() return CurrentRun and CurrentRun.Hero and CurrentRun.Hero.ObjectId end
local function loc(id) return GetLocation({ Id = id }) end

local function isHostile(e)
  if e == nil or e.IsDead or e.ObjectId == nil then return false end
  if e.Charmed or e.IsAlly or e.AlwaysTraitor then return false end
  if e.Health ~= nil and e.Health <= 0 then return false end
  if e.RequiredKill then return true end
  -- dangerous non-required units worth killing
  if e.Name == "HydraTooth" or e.Name == "HadesAmmo" then return true end
  return false
end
local HazardNames = { "Lava", "Trap", "BlastCube", "BloodMine", "ImpulseMine", "HazardPoint", "Spike" }
local function hazardRadius(e)
  local n = e.Name or ""
  if string.find(n, "Lava") then return 330 end
  return nil
end
local function isHazard(e)
  if e == nil or e.IsDead or e.ObjectId == nil then return false end
  if e.RequiredKill or e.GenusName == "Breakable" then return false end
  local n = e.Name or ""
  for _, k in ipairs(HazardNames) do if string.find(n, k) then return true end end
  if e.AIDisabled then return false end
  return e.DamageType == "Neutral"
end
BotIsHazard = isHazard
BotIsHostile = isHostile

-- Enemy windups (telegraphs): filled by the FireWeaponFromUnit / AI hooks below
BotTelegraphs = BotTelegraphs or {}

local function scanEnemies(h)
  local hl = loc(h)
  local list = {}
  for id, e in pairs(ActiveEnemies or {}) do
    if isHostile(e) then
      local l = loc(id)
      if l and l.X then
        local dx, dy = l.X - hl.X, l.Y - hl.Y
        local d = math.sqrt(dx * dx + dy * dy)
        if d ~= d or d > 1e6 then
          d = GetDistance({ Id = h, DestinationId = id })
          if d ~= d or d == nil or d > 1e6 then goto continue end
          local a = math.rad(GetAngleBetween({ Id = h, DestinationId = id }) or 0)
          dx, dy = d * math.cos(a), -d * math.sin(a)
        end
        local inv = IsInvulnerable({ Id = id }) or (e.InvulnerableFlags and not IsEmpty(e.InvulnerableFlags))
        table.insert(list, { id = id, e = e, x = l.X, y = l.Y, dx = dx, dy = dy, d = d,
          boss = e.IsBoss, hp = e.Health or 0, inv = inv })
      end
    end
    ::continue::
  end
  table.sort(list, function(a, b) return a.d < b.d end)
  return list, hl
end
BotScanEnemies = scanEnemies

------------------------------------------------------------------------------------------
-- Telegraph hook: wrap the game's enemy attack routine so the bot "sees" windups.
------------------------------------------------------------------------------------------
local function wclass(wn)
  wn = wn or ""
  for _, k in ipairs({ "Lunge", "Charge", "Rush", "Leap", "Ram", "Dash" }) do if string.find(wn, k) then return "lunge" end end
  for _, k in ipairs({ "Whirl", "Whip", "Slam", "Spin", "Swipe", "Melee", "Combo", "Smash" }) do if string.find(wn, k) then return "aoe" end end
  if string.find(wn, "Touchdown") or string.find(wn, "Lightning") or string.find(wn, "Splash") or string.find(wn, "Spit") or string.find(wn, "Grenad") or string.find(wn, "Lob") or string.find(wn, "Mortar") or string.find(wn, "Bomb") then return "lob" end
  if string.find(wn, "Beam") then return "beam" end
  return "shot"
end
BotWClass = wclass
if not BotOrigAttackOnce then BotOrigAttackOnce = AttackOnce end
function AttackOnce(enemy, currentRun, targetId, weaponAIData, ...)
  if enemy and enemy.ObjectId and weaponAIData then
    local pre = weaponAIData.PreAttackDuration
    if pre == nil and weaponAIData.PreAttackDurationMin then
      pre = (weaponAIData.PreAttackDurationMin + (weaponAIData.PreAttackDurationMax or weaponAIData.PreAttackDurationMin)) / 2
    end
    pre = (pre or 0.5) + (weaponAIData.StopDuration or 0) + (weaponAIData.PreFireDuration or 0)
    local sm = enemy.SpeedMultiplier or 1
    BotTelegraphs[enemy.ObjectId] = { t = _worldTime, impact = _worldTime + pre / sm, weapon = weaponAIData.WeaponName or enemy.WeaponName,
      range = weaponAIData.AIAttackDistance or 300, target = targetId }
  end
  return BotOrigAttackOnce(enemy, currentRun, targetId, weaponAIData, ...)
end

BotFires = BotFires or {}
if not BotOrigAttackerFireWeapon then BotOrigAttackerFireWeapon = AttackerFireWeapon end
function AttackerFireWeapon(enemy, weaponAIData, currentRun, targetId, ...)
  if enemy and enemy.ObjectId then
    local l = GetLocation({ Id = enemy.ObjectId })
    BotFires[enemy.ObjectId] = { t = _worldTime, x = l and l.X, y = l and l.Y, weapon = weaponAIData and weaponAIData.WeaponName,
      target = targetId, dur = (weaponAIData and (weaponAIData.FireDuration or 0)) or 0 }
    local hid = CurrentRun and CurrentRun.Hero and CurrentRun.Hero.ObjectId
    if hid and (targetId == nil or targetId == hid) and l and l.X then
      local hl = GetLocation({ Id = hid })
      local dx, dy = hl.X - l.X, hl.Y - l.Y
      local wn = (weaponAIData and weaponAIData.WeaponName) or enemy.WeaponName or ""
      local dd = math.sqrt(dx * dx + dy * dy)
      local wc = wclass(wn)
      if string.find(wn, "Lightning") or string.find(wn, "Chase") then BotCombatState.keepMovingUntil = _worldTime + (BotP.KeepMovingTime or 4.5) end
      local lob = (wc == "lob")
      local pre = (weaponAIData and weaponAIData.PreFireDuration) or 0
      if wc == "lunge" and dd < (BotP.LungeDashDist or 1000) then
        BotCombatState.dashAt = _worldTime + pre + math.max(0, math.min(0.5, (dd - 120) / (BotP.LungeSpeed or 1400)))
        BotCombatState.dashFromXY = { l.X, l.Y }
      elseif wc == "aoe" and dd < (BotP.AoeThreatDist or 480) then
        BotCombatState.dashAt = _worldTime + pre
        BotCombatState.dashFromXY = { l.X, l.Y }
      end
      local arrive = lob and ((string.find(wn, "Spit") or string.find(wn, "Splash")) and 3.0 or 1.2) or math.min(2.3, dd / (BotP.ProjSpeed or 650) + 0.1)
      if dd > (BotP.MeleeThreatDist or 330) * 0.8 then
        BotDangers = BotDangers or {}
        table.insert(BotDangers, { x = hl.X, y = hl.Y, r = lob and 230 or 140, t0 = _worldTime, t1 = _worldTime + pre + arrive,
          sx = l.X, sy = l.Y, lob = lob and true or false, id = enemy.ObjectId })
      end
      if math.sqrt(dx * dx + dy * dy) < (BotP.FireDashDist or 260) then
        BotCombatState.dashAt = _worldTime + pre + (BotP.FireDashDelay or 0)
        BotCombatState.dashFromXY = { l.X, l.Y }
      end
    end
    local tg = BotTelegraphs[enemy.ObjectId]
    if tg then tg.impact = math.min(tg.impact or 1e9, _worldTime + ((weaponAIData and weaponAIData.PreFireDuration) or 0)) end
  end
  return BotOrigAttackerFireWeapon(enemy, weaponAIData, currentRun, targetId, ...)
end

------------------------------------------------------------------------------------------
-- Lava memory: learn burned cells from damage, remember safe positions, flee back to safety
------------------------------------------------------------------------------------------
BotLava = BotLava or { cells = {}, safe = {}, lastHit = -10, fleeUntil = -10 }
local LCELL = 70
local function lkey(x, y) return math.floor(x / LCELL) .. ":" .. math.floor(y / LCELL) end
local function mapKey()
  local r = CurrentRun and CurrentRun.CurrentRoom
  return (r and r.Name or "?") .. ((r and r.Flipped) and "F" or "")
end
-- persistent maps learned in earlier episodes (written by the orchestrator from EV lava/safe events)
if BotLavaMaps == nil then
  local ch = loadfile(BotDataRoot .. "/lava_maps.lua")
  BotLavaMaps = (ch and ch()) or {}
end
function BotLavaReset()
  BotLava.cells, BotLava.safeCells, BotLava.logged, BotLava.fresh = {}, {}, {}, {}
  BotLava.lastHit, BotLava.fleeUntil = -10, -10
  local m = BotLavaMaps[mapKey()]
  if m then
    for _, k in ipairs(m.lava or {}) do BotLava.cells[k] = true end
    for _, k in ipairs(m.safe or {}) do BotLava.safeCells[k] = true end
  end
end
local function logCell(kind, k)
  BotLava.logged = BotLava.logged or {}
  local key = kind .. k
  if not BotLava.logged[key] then BotLava.logged[key] = true BotRunLog("cell", kind .. " " .. mapKey(), k) end
end
local function lavaAt(k)
  if BotLava.cells[k] then return true end
  local t = BotLava.fresh and BotLava.fresh[k]
  return t ~= nil and _worldTime - t < 25
end
BotLavaAt = lavaAt
function BotOnLavaHit()
  local h = CurrentRun.Hero.ObjectId
  local l = GetLocation({ Id = h })
  if not (l and l.X) then return end
  local k = lkey(l.X, l.Y)
  BotLava.fresh = BotLava.fresh or {}
  BotLava.fresh[k] = _worldTime            -- fresh burns expire (temporary puddles), see lavaAt()
  if BotLava.safeCells then BotLava.safeCells[k] = nil end
  logCell("lava", k)
  BotLava.lastHit = _worldTime
  -- flee to the nearest known-safe cell
  local cx, cy = math.floor(l.X / LCELL), math.floor(l.Y / LCELL)
  local best, bd = nil, 1e9
  for sk in pairs(BotLava.safeCells or {}) do
    if not lavaAt(sk) then
      local sx, sy = sk:match("(-?%d+):(-?%d+)")
      sx, sy = tonumber(sx), tonumber(sy)
      local d = (sx - cx) ^ 2 + (sy - cy) ^ 2
      if d < bd then best, bd = { x = (sx + 0.5) * LCELL, y = (sy + 0.5) * LCELL }, d end
    end
  end
  if best then BotLava.fleeTo, BotLava.fleeUntil = best, _worldTime + 0.8 end
end
function BotLavaTrack(hl)
  local now = _worldTime
  BotLava.safeCells = BotLava.safeCells or {}
  local k = lkey(hl.X, hl.Y)
  if now - BotLava.lastHit > 0.7 and not lavaAt(k) then
    if BotLava.pendingSafe == k then
      if now - BotLava.pendingT > 0.5 and not BotLava.safeCells[k] then BotLava.safeCells[k] = true logCell("safe", k) end
    else
      BotLava.pendingSafe, BotLava.pendingT = k, now
    end
  end
end
-- returns stick vector to flee lava (or nil), and a repulsion vector from known lava cells
function BotLavaSteer(hl)
  local now = _worldTime
  local fx, fy = nil, nil
  -- don't get trapped in a flee loop: after ~2.5s of continuous fleeing, ignore lava for 3s
  if now < (BotLava.suppressUntil or -1) then return nil, nil, 0, 0 end
  if now < BotLava.fleeUntil then
    BotLava.fleeStart = BotLava.fleeStart or now
    if now - BotLava.fleeStart > 2.5 then BotLava.suppressUntil = now + 3 BotLava.fleeStart = nil return nil, nil, 0, 0 end
  else
    BotLava.fleeStart = nil
  end
  if now < BotLava.fleeUntil and BotLava.fleeTo then
    local dx, dy = BotLava.fleeTo.x - hl.X, BotLava.fleeTo.y - hl.Y
    local d = math.sqrt(dx * dx + dy * dy)
    if d > 25 then fx, fy = dx / d, dy / d end
  end
  local rx, ry = 0, 0
  local cx, cy = math.floor(hl.X / LCELL), math.floor(hl.Y / LCELL)
  for ix = cx - 2, cx + 2 do
    for iy = cy - 2, cy + 2 do
      if lavaAt(ix .. ":" .. iy) then
        local px, py = (ix + 0.5) * LCELL, (iy + 0.5) * LCELL
        local dx, dy = hl.X - px, hl.Y - py
        local d = math.sqrt(dx * dx + dy * dy) + 1
        if d < 170 then rx, ry = rx + dx / d * (170 - d) / 170, ry + dy / d * (170 - d) / 170 end
      end
    end
  end
  return fx, fy, rx, ry
end

-- A* over known-safe cells (8-connected). Returns list of world waypoints or nil.
function BotSafePath(hx, hy, tx, ty)
  local safe = BotLava.safeCells or {}
  local function cell(x, y) return math.floor(x / LCELL), math.floor(y / LCELL) end
  local sx, sy = cell(hx, hy)
  local gx, gy = cell(tx, ty)
  -- known lava is forbidden; known-safe cells cost 1, unexplored cells cost 2.5 (may be walls: the
  -- follower's stuck detection bans the path and falls back to engine pathing)
  local bx0, bx1 = math.min(sx, gx) - 8, math.max(sx, gx) + 8
  local by0, by1 = math.min(sy, gy) - 8, math.max(sy, gy) + 8
  local function ok(cx, cy)
    if cx < bx0 or cx > bx1 or cy < by0 or cy > by1 then return false end
    local k = cx .. ":" .. cy
    if lavaAt(k) and not ((cx == sx and cy == sy) or (math.abs(cx - gx) <= 1 and math.abs(cy - gy) <= 1)) then return false end
    return true
  end
  local function cost(cx, cy) return safe[cx .. ":" .. cy] and 1 or 2.5 end
  local function h(cx, cy) return math.sqrt((cx - gx) ^ 2 + (cy - gy) ^ 2) end
  local open, came, g = {}, {}, {}
  local sk = sx .. ":" .. sy
  g[sk] = 0
  open[sk] = { sx, sy, h(sx, sy) }
  local iter = 0
  while next(open) and iter < 1500 do
    iter = iter + 1
    local bk, bv = nil, nil
    for k, v in pairs(open) do if not bv or v[3] < bv[3] then bk, bv = k, v end end
    open[bk] = nil
    local cx, cy = bv[1], bv[2]
    if math.abs(cx - gx) <= 1 and math.abs(cy - gy) <= 1 then
      local path, k = {}, bk
      while k do
        local px, py = k:match("(-?%d+):(-?%d+)")
        table.insert(path, 1, { x = (tonumber(px) + 0.5) * LCELL, y = (tonumber(py) + 0.5) * LCELL })
        k = came[k]
      end
      return path
    end
    for dx = -1, 1 do for dy = -1, 1 do
      if dx ~= 0 or dy ~= 0 then
        local nx, ny = cx + dx, cy + dy
        if ok(nx, ny) then
          local nk = nx .. ":" .. ny
          local ng = g[bk] + ((dx ~= 0 and dy ~= 0) and 1.414 or 1) * cost(nx, ny)
          if g[nk] == nil or ng < g[nk] then
            g[nk] = ng
            came[nk] = bk
            open[nk] = { nx, ny, ng + h(nx, ny) }
          end
        end
      end
    end end
  end
  return nil
end

-- does this room have known lava?
function BotRoomHasLava()
  return next(BotLava.cells or {}) ~= nil or next(BotLava.fresh or {}) ~= nil
end
-- local planner: pick the direction closest to (vx,vy) whose lookahead point is not known lava
function BotSafeDirection(hl, vx, vy, look)
  if not BotRoomHasLava() then return vx, vy end
  local m = math.sqrt(vx * vx + vy * vy)
  if m < 1e-3 then return vx, vy end
  local ux, uy = vx / m, vy / m
  local best, bs = nil, -1e9
  for i = 0, 15 do
    local a = i * math.pi / 8
    local cx, cy = math.cos(a), math.sin(a)
    local score = cx * ux + cy * uy
    for _, dist in ipairs({ look * 0.5, look }) do
      local k = lkey(hl.X + cx * dist, hl.Y + cy * dist)
      if lavaAt(k) then score = score - 3 elseif not (BotLava.safeCells or {})[k] then score = score - 0.15 end
    end
    if score > bs then best, bs = { cx, cy }, score end
  end
  return best[1] * m, best[2] * m
end

-- traps (arrow/phalanx/dart) fire through RemoteAttack -> FireWeaponFromUnit, bypassing AttackerFireWeapon
if not BotOrigFWFU then BotOrigFWFU = FireWeaponFromUnit end
function FireWeaponFromUnit(args)
  local e = args and args.Id and ActiveEnemies and ActiveEnemies[args.Id]
  if e and e.Name and string.find(e.Name, "Trap") and CurrentRun and CurrentRun.Hero and CurrentRun.Hero.ObjectId then
    local hid = CurrentRun.Hero.ObjectId
    local l, hl = GetLocation({ Id = args.Id }), GetLocation({ Id = hid })
    if l and hl and l.X and hl.X then
      local dd = math.sqrt((hl.X - l.X) ^ 2 + (hl.Y - l.Y) ^ 2)
      if dd < 1600 then
        BotDangers = BotDangers or {}
        table.insert(BotDangers, { x = hl.X, y = hl.Y, r = 160, t0 = _worldTime, t1 = _worldTime + math.min(1.5, dd / 900 + 0.1),
          sx = l.X, sy = l.Y, lob = false, id = args.Id })
      end
    end
  end
  return BotOrigFWFU(args)
end

------------------------------------------------------------------------------------------
-- Combat controller (one tick)
------------------------------------------------------------------------------------------
local C = BotCombatState or { lastDash = -10, lastSpecial = -10, lastCast = -10, lastAttack = -10,
  lastPos = nil, lastMoveT = 0, stuckDir = nil, stuckUntil = 0, centroid = nil, nCentroid = 0 }
BotCombatState = C

function BotResetRoomState()
  C.centroid = nil
  C.nCentroid = 0
  C.lastHpSum = nil
  C.lastDmgT = nil
  C.stuckUntil = 0
  BotTelegraphs = {}
end

local function updateCentroid(x, y)
  if C.centroid == nil then C.centroid = { x = x, y = y } C.nCentroid = 1 return end
  C.nCentroid = math.min(C.nCentroid + 1, 400)
  local w = 1 / C.nCentroid
  C.centroid.x = C.centroid.x * (1 - w) + x * w
  C.centroid.y = C.centroid.y * (1 - w) + y * w
end

local function angleTo(dx, dy) return math.deg(math.atan2(-dy, dx)) end

function BotCombatTick(dt)
  local h = heroId()
  if not h then return false end
  local enemies, hl = scanEnemies(h)
  if #enemies == 0 then return false end
  local now = _worldTime
  updateCentroid(hl.X, hl.Y)
  for _, en in ipairs(enemies) do updateCentroid(en.x, en.y) end

  -- aggression fallback: if enemies' total HP hasn't dropped for a while, close in and melee
  local hpSum = 0
  for _, en in ipairs(enemies) do if not en.inv then hpSum = hpSum + (en.hp or 0) end end
  if C.lastHpSum == nil or hpSum < C.lastHpSum - 0.5 then C.lastDmgT = now end
  C.lastHpSum = hpSum
  local aggro = now - (C.lastDmgT or now) > (P.AggroAfter or 4.0)
  local prefD, minD, atkR = P.PreferredDist, P.MinDist, P.AttackRange
  if BotRoomHasLava() then prefD, minD = P.LavaPreferredDist or 400, P.LavaMinDist or 280 end
  local specR = P.SpecialRange
  if aggro and now - (C.lastDmgT or now) > 20 and now - (C.stalemateLogT or -99) > 20 then
    C.stalemateLogT = now
    BotRunLog("stalemate", tostring(target.e.Name), string.format("d=%.0f inv=%s n=%d", target.d, tostring(target.inv), #enemies))
  end
  if aggro then
    prefD, minD, atkR, specR = 140, 60, 260, 1600
    -- long stalemate (targets across lava): allow crossing lava while healthy
    local inBoss = string.find(CurrentRun.CurrentRoom.Name or "", "Boss") ~= nil
    if not inBoss and now - (C.lastDmgT or now) > 8 and CurrentRun.Hero.Health / CurrentRun.Hero.MaxHealth > 0.5 then C.lavaOkUntil = now + 3 end
  end

  -- target: nearest (bosses preferred when nothing is very close)
  local target = nil
  for _, en in ipairs(enemies) do if not en.inv then target = en break end end
  target = target or enemies[1]
  for _, en in ipairs(enemies) do
    if en.boss and not en.inv and target.d > minD then target = en break end
  end

  -- movement vector (world coords, +y down)
  local mx, my = 0, 0
  -- repulsion from crowd
  for _, en in ipairs(enemies) do
    if en.d < P.CrowdRadius and en.d > 1 then
      local w = P.CrowdWeight * (P.CrowdRadius - en.d) / P.CrowdRadius * (aggro and 0.2 or 1)
      mx = mx - en.dx / en.d * w
      my = my - en.dy / en.d * w
    end
  end
  -- target spacing
  if target.d > prefD then
    mx = mx + target.dx / target.d
    my = my + target.dy / target.d
  elseif target.d < minD then
    mx = mx - target.dx / target.d * 1.2
    my = my - target.dy / target.d * 1.2
  else
    -- strafe (perpendicular), direction flips occasionally
    C.strafeSign = C.strafeSign or 1
    if math.random() < 0.01 then C.strafeSign = -C.strafeSign end
    mx = mx + (-target.dy / target.d) * P.StrafeWeight * C.strafeSign
    my = my + (target.dx / target.d) * P.StrafeWeight * C.strafeSign
  end
  -- pull toward centroid
  if C.centroid then
    local cx, cy = C.centroid.x - hl.X, C.centroid.y - hl.Y
    local cd = math.sqrt(cx * cx + cy * cy)
    if cd > 150 then
      mx = mx + cx / cd * P.CenterWeight
      my = my + cy / cd * P.CenterWeight
    end
  end

  -- chasing lightning strikes: never stand still, circle at full speed
  if C.keepMovingUntil and now < C.keepMovingUntil then
    C.strafeSign = C.strafeSign or 1
    local tx, ty = target.dx / target.d, target.dy / target.d
    mx = mx + (-ty) * 1.2 * C.strafeSign
    my = my + (tx) * 1.2 * C.strafeSign
    local mm = math.sqrt(mx * mx + my * my)
    if mm < 1 and mm > 1e-3 then mx, my = mx / mm, my / mm end
  end

  -- stuck handling
  if C.lastPos then
    local moved = math.abs(hl.X - C.lastPos.X) + math.abs(hl.Y - C.lastPos.Y)
    local wanted = math.abs(mx) + math.abs(my)
    if moved > 4 or wanted < 0.2 then C.lastMoveT = now end
    if now - C.lastMoveT > P.StuckTime and now > C.stuckUntil then
      local a = math.random() * 2 * math.pi
      C.stuckDir = { math.cos(a), math.sin(a) }
      C.stuckUntil = now + 0.5
      C.lastMoveT = now
    end
  end
  C.lastPos = hl
  if now < C.stuckUntil and C.stuckDir then
    mx, my = C.stuckDir[1], C.stuckDir[2]
  end

  -- threats ---------------------------------------------------------------------------
  local wantDash, dashFrom = false, nil
  for _, en in ipairs(enemies) do
    local tg = BotTelegraphs[en.id]
    if tg and tg.impact and now < tg.impact + 0.35 and (tg.target == nil or tg.target == h) then
      local wc = wclass(tg.weapon)
      local thr = (wc == "aoe" and P.AoeThreatDist) or (wc == "lunge" and P.LungeThreatDist) or P.MeleeThreatDist
      if en.d < thr then
        -- close windup: back away now, dash at impact
        mx = mx - en.dx / en.d * P.ThreatWeight
        my = my - en.dy / en.d * P.ThreatWeight
        if P.ImpactDash and not tg.dodged and (tg.impact - now) < P.DashLead and en.d < (tg.range or 300) + 120 then
          wantDash, dashFrom = true, en
          tg.dodged = true
        end
      end
    end
    local f = BotFires[en.id]
    if f and f.x and now - f.t < P.SidestepTime + (f.dur or 0) and en.d >= P.MeleeThreatDist * 0.8 then
      -- ranged shot/beam toward us: step perpendicular to the line of fire, away from it
      local lx, ly = hl.X - f.x, hl.Y - f.y
      local ld = math.sqrt(lx * lx + ly * ly) + 1e-3
      local px, py = -ly / ld, lx / ld
      f.side = f.side or ((math.random() < 0.5) and 1 or -1)
      mx = mx + px * P.SidestepWeight * f.side
      my = my + py * P.SidestepWeight * f.side
      if not f.dashed and en.d < 280 and now - f.t < 0.15 then wantDash, dashFrom, f.dashed = true, en, true end
    end
  end
  -- danger zones: where we stood when a ranged enemy fired at us (until the shot arrives)
  local keep = {}
  for _, dz in ipairs(BotDangers or {}) do
    if now < dz.t1 + 0.15 then
      table.insert(keep, dz)
      local dx, dy = hl.X - dz.x, hl.Y - dz.y
      local d = math.sqrt(dx * dx + dy * dy) + 1e-3
      if d < dz.r + 60 then
        if not dz.lob then
          -- straight shot: step perpendicular to its line of travel
          local lx, ly = dz.x - dz.sx, dz.y - dz.sy
          local ll = math.sqrt(lx * lx + ly * ly) + 1e-3
          local px, py = -ly / ll, lx / ll
          if px * dx + py * dy < 0 then px, py = -px, -py end
          dx, dy, d = px, py, 1
        end
        mx = mx + dx / d * P.DangerWeight
        my = my + dy / d * P.DangerWeight
        if dz.t1 - now < 0.12 and d < dz.r and not dz.dashed and P.DangerDash then
          dz.dashed = true
          wantDash = true
          dashFrom = { dx = -dx, dy = -dy }
        end
      end
    end
  end
  BotDangers = keep

  -- hazards (traps, lava, blast cubes)
  for id, e in pairs(ActiveEnemies or {}) do
    if isHazard(e) then
      local l = loc(id)
      if l and l.X then
        local dx, dy = hl.X - l.X, hl.Y - l.Y
        local d = math.sqrt(dx * dx + dy * dy) + 1e-3
        local hr = hazardRadius(e) or P.HazardRadius
        if d < hr then
          local w = P.HazardWeight * (hr - d) / hr
          mx, my = mx + dx / d * w, my + dy / d * w
        end
      end
    end
  end
  BotLavaTrack(hl)
  local lfx, lfy, lrx, lry = BotLavaSteer(hl)
  mx, my = mx + lrx * (P.LavaWeight or 2.5), my + lry * (P.LavaWeight or 2.5)
  if lfx then
    -- standing in lava: get out first (dash if we keep burning)
    mx, my = lfx * 3, lfy * 3
    if now - BotLava.lastHit < 0.05 and now - C.lastDash > P.DashCooldown and (BotLava.hits or 0) >= 0 then
      wantDash = true
      dashFrom = { dx = -lfx, dy = -lfy, straight = true }
    end
  end
  if C.dashAt and now >= C.dashAt and now - C.dashAt < 0.12 then
    wantDash = true
    local fx, fy = C.dashFromXY[1], C.dashFromXY[2]
    dashFrom = { dx = fx - hl.X, dy = fy - hl.Y }
    C.dashAt = nil
  end
  -- hazard damage just taken: get out (dash away from it)
  if C.hazardHitT and now - C.hazardHitT < 0.1 and C.hazardXY then
    wantDash = true
    dashFrom = { dx = C.hazardXY[1] - hl.X, dy = C.hazardXY[2] - hl.Y }
  end
  if enemies[1].d < P.ContactDashDist then wantDash, dashFrom = true, enemies[1] end
  if now - C.lastDash < P.DashCooldown then wantDash = false end

  -- shield block against ranged threats
  if P.EnableBlock and P.Weapon == "ShieldWeapon" and not wantDash then
    local bf = nil
    for _, en in ipairs(enemies) do
      if en.d > P.BlockMinDist and en.d < 1500 then
        local f = BotFires[en.id]
        if f and (f.target == nil or f.target == h) and now - f.t < P.BlockWindow + (f.dur or 0) then bf = en break end
        for _, dz in ipairs(BotDangers or {}) do
          if dz.id == en.id and not dz.lob and dz.t1 - now < 0.45 and now < dz.t1 + 0.1 then bf = en break end
        end
        if bf then break end
        local tg = BotTelegraphs[en.id]
        if tg and tg.impact and (tg.target == nil or tg.target == h) and tg.impact - now < 0.4 and tg.impact - now > -0.25 then bf = en break end
      end
    end
    if bf then C.blockUntil, C.blockFrom = now + P.BlockHold, bf end
    if C.blockUntil and now < C.blockUntil and C.blockFrom then
      local bfrom = C.blockFrom
      local bl = loc(bfrom.id)
      if bl and bl.X then
        stickAngle(angleTo(bl.X - hl.X, bl.Y - hl.Y), 0.25)
        pad.held[BTN.X] = true
        padFlush()
        return true
      end
    end
    if pad.held[BTN.X] then pad.held[BTN.X] = nil end   -- release -> Bull Rush toward the shooter
  end

  local attackAngle = angleTo(target.dx, target.dy)
  -- aiming nudges the hero toward the target; in lava rooms only nudge if the cells ahead are not lava
  local function aim(mag)
    if BotRoomHasLava() then
      local ar = math.rad(attackAngle)
      for _, dd in ipairs({ 50, 110 }) do
        if BotLavaAt(lkey(hl.X + math.cos(ar) * dd, hl.Y - math.sin(ar) * dd)) then stick(0, 0) return end
      end
    end
    stickAngle(attackAngle, mag)
  end
  local threatened = math.abs(mx) + math.abs(my) > 1.6
  if now < C.lastAttack and not wantDash then
    aim(0.3)   -- keep aiming during a burst / charge
    padFlush()
    return true
  end
  C.mode = aggro and "aggro" or (lfx and "lavaflee" or "kite")
  if wantDash then
    C.mode = "dash"
    local src = dashFrom or target
    -- dash perpendicular-away from the attacker (lunges are straight lines)
    local a = angleTo(-src.dx, -src.dy) + (src.straight and 0 or (C.strafeSign or 1) * 60)
    local ar = math.rad(a)
    local sx, sy = BotSafeDirection(hl, math.cos(ar), -math.sin(ar), 320)
    stick(sx, sy)
    press(BTN.A, 0.08)
    C.lastDash = now
  elseif not threatened and target.d < atkR and now - C.lastAttack > P.AttackPulse * 1.5 then
    aim(0.35)        -- face target (small step) then strike
    if P.HoldAttack then
      press(BTN.X, P.AttackBurst)          -- rail: hold to fire a burst
      C.lastAttack = now + P.AttackBurst
    elseif P.ChargeAttack then
      press(BTN.X, P.ChargeAttack)         -- bow: charge then release
      C.lastAttack = now + P.ChargeAttack
    else
      press(BTN.X, P.AttackPulse)
      C.lastAttack = now
    end
  elseif target.d < specR and now - C.lastSpecial > P.SpecialEvery then
    aim(0.35)
    press(BTN.Y, P.AttackPulse)
    C.lastSpecial = now
  elseif target.d < P.SpecialRange and now - C.lastCast > P.CastEvery then
    aim(0.35)
    press(BTN.B, P.AttackPulse)
    C.lastCast = now
  else
    local sx, sy = mx, my
    if not (C.lavaOkUntil and now < C.lavaOkUntil) then sx, sy = BotSafeDirection(hl, mx, my, 160) end
    stick(sx, sy)
  end
  padFlush()
  return true
end

blog("Bot.lua v1 combat core loaded")

------------------------------------------------------------------------------------------
-- Navigation (out of combat only): engine pathfinding, same as the game's own cutscene walks
------------------------------------------------------------------------------------------
local N = BotNavState or { active = false }
BotNavState = N
function BotNavStop()
  if N.active then
    local h = heroId()
    if h then Stop({ Id = h }) end
    RemoveInputBlock({ Name = "BotNav" })
    N.active = false
  end
end
-- returns true when within dist of target
function BotNavTo(id, dist)
  local h = heroId()
  local d = GetDistance({ Id = h, DestinationId = id })
  if d <= dist then BotNavStop() N.unstickUntil = nil return true end
  local now = _worldTime
  -- lava rooms: follow an A* path over cells we have safely stood on (engine pathing ignores lava)
  if BotRoomHasLava() and not (N.safeBanUntil and now < N.safeBanUntil and N.safeBanId == id) then
    local hl = GetLocation({ Id = h })
    local tl = GetLocation({ Id = id })
    if hl and tl and hl.X and tl.X then
      -- progress check for path following (waypoints can sit behind walls the hero never crossed)
      if N.safeProgId ~= id then N.safeProgId, N.safeBestD, N.safeProgT = id, d, now end
      if d < N.safeBestD - 10 then N.safeBestD, N.safeProgT = d, now end
      if now - N.safeProgT > 1.5 then
        N.safeBanUntil, N.safeBanId = now + 5, id
        N.safeProgId = nil
        N.safePath = nil
        return false
      end
      if not N.safePath or N.safeTarget ~= id or now - (N.safePathT or 0) > 2.0 then
        N.safePath = BotSafePath(hl.X, hl.Y, tl.X, tl.Y)
        N.safeTarget, N.safePathT, N.safeIdx = id, now, 1
      end
      local path = N.safePath
      if path and #path > 1 then
        BotNavStop()
        -- advance along waypoints
        while N.safeIdx < #path do
          local wp = path[N.safeIdx]
          if (wp.x - hl.X) ^ 2 + (wp.y - hl.Y) ^ 2 < 60 * 60 then N.safeIdx = N.safeIdx + 1 else break end
        end
        local wp = path[math.min(N.safeIdx + 1, #path)]
        if N.safeIdx >= #path - 1 then wp = { x = tl.X, y = tl.Y } end
        local dx, dy = wp.x - hl.X, wp.y - hl.Y
        local m = math.sqrt(dx * dx + dy * dy) + 1e-3
        stick(dx / m, dy / m)
        padFlush()
        return false
      end
    end
  end
  -- engine pathing walks straight through lava: on a lava hit, steer with the lava-aware planner instead
  if BotLava and now - (BotLava.lastHit or -10) < 0.3 and not BotNavAcceptLava then N.lavaSteerUntil = now + 0.9 end
  if N.lavaSteerUntil and now < N.lavaSteerUntil then
    BotNavStop()
    local hl = GetLocation({ Id = h })
    local a = math.rad(GetAngleBetween({ Id = h, DestinationId = id }))
    local sx, sy = BotSafeDirection(hl, math.cos(a), -math.sin(a), 200)
    stick(sx, sy)
    padFlush()
    return false
  end
  -- unstick phase: manual stick sidestep (+ a swing to break pots/rocks) after pathing stalls
  if N.unstickUntil and now < N.unstickUntil then
    stickAngle(N.unstickAngle, 1)
    padFlush()
    return false
  end
  if not N.active or N.target ~= id or now - N.started > 6 then
    BotNavStop()
    pad.lx, pad.ly = 0, 0
    padFlush()
    AddInputBlock({ Name = "BotNav" })
    Move({ Id = h, DestinationId = id, SuccessDistance = math.max(30, dist * 0.6) })
    N.active, N.target, N.started, N.lastD, N.lastProg = true, id, now, d, now
  end
  if d < N.lastD - 5 then N.lastD, N.lastProg = d, now end
  -- blocked by the target's own collision (fountains, doors): close enough counts as arrived
  if d < dist + 160 and now - N.lastProg > 0.6 then BotNavStop() return true end
  if now - N.lastProg > 0.9 then
    BotNavStop()
    N.failures = (N.failures or 0) + 1
    local toward = GetAngleBetween({ Id = h, DestinationId = id })
    N.unstickAngle = toward + ((N.failures % 2 == 0) and 75 or -75) + (math.random() - 0.5) * 40
    N.unstickUntil = now + 0.35 + math.random() * 0.3
    stickAngle(toward, 0.4)
    press(BTN.X, 0.08)   -- break whatever breakable is in the way
    padFlush()
  end
  return false
end

------------------------------------------------------------------------------------------
-- Menus
------------------------------------------------------------------------------------------
local M = BotMenuState or { lastConfirm = -10, choosing = false }
BotMenuState = M
local RarityScore = { Common = 0, Rare = 10, Epic = 20, Heroic = 25, Legendary = 30, Duo = 35 }
BotSlotScore = BotSlotScore or { Special = 16, Dash = 10, Cast = 10, Attack = 7, Call = 4 }  -- kiting bot: the throw (special) is the main damage
BotGodScore = BotGodScore or { ZeusUpgrade = 8, AresUpgrade = 8, AthenaUpgrade = 7, PoseidonUpgrade = 6,
  ArtemisUpgrade = 6, AphroditeUpgrade = 6, DemeterUpgrade = 5, DionysusUpgrade = 6 }

-- defensive boons are worth more to a bot than raw damage
BotBoonBonus = { AthenaRushTrait = 22, AthenaWeaponTrait = 6, AthenaSecondaryTrait = 6, AthenaShieldTrait = 10,
  ZeusWeaponTrait = 6, ZeusSecondaryTrait = 6, ZeusRushTrait = 4, PoseidonRushTrait = 4, AresWeaponTrait = 4,
  HealthRewardBonusTrait = 6, LastStandHealTrait = 8, LastStandDurationTrait = 6 }
local function slotOf(traitName)
  local td = TraitData[traitName]
  if not td then return nil end
  if td.Slot == "Melee" then return "Attack" end
  if td.Slot == "Secondary" then return "Special" end
  if td.Slot == "Ranged" then return "Cast" end
  if td.Slot == "Rush" then return "Dash" end
  if td.Slot == "Shout" then return "Call" end
  return nil
end

function BotScoreChoice(button, lootName)
  local data = button.Data or {}
  local name = data.Name or button.UpgradeName or "?"
  local s = 0
  s = s + (RarityScore[data.Rarity or "Common"] or 0)
  if data.IsDuoBoon then s = s + 35 end
  local slot = slotOf(name)
  if slot then
    local have = false
    for _, t in pairs(CurrentRun.Hero.Traits or {}) do if slotOf(t.Name) == slot then have = true end end
    s = s + (BotSlotScore[slot] or 0) * (have and 0.3 or 1)
  end
  s = s + (BotGodScore[lootName or ""] or 0) * 0.3
  if data.TraitToReplace then s = s - 6 end
  if BotBoonBonus[name] then s = s + BotBoonBonus[name] end
  if BotP.BoonBonus and BotP.BoonBonus[name] then s = s + BotP.BoonBonus[name] end
  return s, name
end

function BotHandleBoonMenu()
  local screen = ScreenAnchors.ChoiceScreen
  if not screen or not screen.Components or M.choosing then return end
  local best, bestS, names = nil, -1e9, {}
  local lootName = screen.LootName or (screen.Source and screen.Source.Name)
  for i = 1, 3 do
    local b = screen.Components["PurchaseButton" .. i]
    if b and b.Data then
      local sc, nm = BotScoreChoice(b, lootName)
      table.insert(names, string.format("%s(%.0f)", nm, sc))
      if sc > bestS then best, bestS = b, sc end
    end
  end
  if best and screen.KeepOpen then
    M.choosing = true
    M.chooseT = _screenTime
    blog("BOON pick " .. tostring(best.Data and best.Data.Name) .. " from " .. table.concat(names, " "))
    BotRunLog("boon", (best.Data and best.Data.Name) or "?")
    BotScreenPress(screen, best)
  end
end

-- inject a button press into the game's own screen-input loop (same path as clicking)
function BotScreenPress(screen, comp)
  local n = "ScreenInput" .. (screen.Name or "")
  NotifyResultsTable[n] = (type(comp) == "table") and comp.Id or comp
  notifyExistingWaiters(n)
end

function BotHandleScreens()
  BotNavStop()
  pad.lx, pad.ly = 0, 0
  local now = _screenTime
  if M.choosing and (not ActiveScreens.BoonMenu or now - (M.chooseT or 0) > 3) then M.choosing = false end
  if ActiveScreens.BoonMenu then
    BotHandleBoonMenu()
  elseif ActiveScreens.RunClear and ScreenAnchors.RunClear then
    if now - M.lastConfirm > 1.0 then BotRunLog("runclear") BotScreenPress(ScreenAnchors.RunClear, "Cancel") M.lastConfirm = now end
  elseif ActiveScreens.Dialog then
    if now - M.lastConfirm > 0.35 then press(BTN.A, 0.08) M.lastConfirm = now end
  elseif BotHandleOtherScreen and BotHandleOtherScreen(now) then
    -- handled
  else
    if now - M.lastConfirm > 1.0 then
      local names = {}
      for k in pairs(ActiveScreens) do table.insert(names, k) end
      blog("unknown screen(s): " .. table.concat(names, ","))
      press(BTN.B, 0.08) M.lastConfirm = now
    end
  end
  padFlush()
end

------------------------------------------------------------------------------------------
-- Run log (for the orchestrator): one line per event
------------------------------------------------------------------------------------------
function BotRunLog(kind, a, b)
  blog(string.format("EV %s %s %s depth=%s room=%s hp=%s/%s", kind, tostring(a or ""), tostring(b or ""),
    tostring(CurrentRun and CurrentRun.RunDepthCache), tostring(CurrentRun and CurrentRun.CurrentRoom and CurrentRun.CurrentRoom.Name),
    tostring(CurrentRun and CurrentRun.Hero and CurrentRun.Hero.Health), tostring(CurrentRun and CurrentRun.Hero and CurrentRun.Hero.MaxHealth)))
end

------------------------------------------------------------------------------------------
-- Collecting rewards / using room objects
------------------------------------------------------------------------------------------
local Ign = { ChallengeSwitch = true, WellShop = true, SellTraitShop = true }
local function alive(id) return IsAlive({ Id = id }) end
local function useTarget(id, dist, acceptLava)
  dist = dist or 105
  -- exit-blocking objects (fountains etc.) must be reached even across lava while healthy
  BotNavAcceptLava = acceptLava or nil
  local h = heroId()
  local U2 = BotUseState
  -- let a just-sent press register before any new pathing (pathing adds an input block)
  if _screenTime - (U2.lastPress or -10) < 0.5 then
    pad.lx, pad.ly = 0, 0
    padFlush()
    return false
  end
  if U2.finalId ~= id then U2.finalId, U2.finalT = nil, nil end
  if U2.finalId == nil then
    if not BotNavTo(id, dist) then return false end
    U2.finalId, U2.finalT = id, _screenTime
  end
  -- final approach with the stick (pathfinding stops at the object's collision edge)
  local d = GetDistance({ Id = h, DestinationId = id })
  if d > dist * 0.85 and _screenTime - U2.finalT < 0.6 then
    stickAngle(GetAngleBetween({ Id = h, DestinationId = id }), 0.7)
    padFlush()
    return false
  end
  pad.lx, pad.ly = 0, 0
  local now = _screenTime
  if now - (U2.lastPress or -10) > 0.8 then
    U2.lastPress = now
    press(BTN.RB, 0.1)
    padFlush()
    U2.finalId = nil
    return true
  end
  padFlush()
  return false
end

BotShopPrefs = BotShopPrefs or { RoomRewardMaxHealthDrop = 55, StackUpgradeDrop = 45, StackUpgradeDropRare = 60,
  WeaponUpgradeDrop = 50, Boon = 45, RandomLoot = 35, BlindBoxLoot = 30, HermesUpgradeDrop = 30, StoreRewardRandomStack = 35,
  StoreTrialUpgradeDrop = 25, RoomRewardHealDrop = 8 }

-- remember what each shop item is as it spawns
BotStoreItems = BotStoreItems or {}
if not BotOrigSpawnStoreItemInWorld then BotOrigSpawnStoreItemInWorld = SpawnStoreItemInWorld end
function SpawnStoreItemInWorld(itemData, kitId, ...)
  local store = CurrentRun.CurrentRoom.Store
  local n0 = (store and store.SpawnedStoreItems and #store.SpawnedStoreItems) or 0
  local r = BotOrigSpawnStoreItemInWorld(itemData, kitId, ...)
  store = CurrentRun.CurrentRoom.Store
  if store and store.SpawnedStoreItems and #store.SpawnedStoreItems > n0 then
    local it = store.SpawnedStoreItems[#store.SpawnedStoreItems]
    BotStoreItems[it.ObjectId] = { name = itemData.Name, type = itemData.Type, cost = it.Cost }
  end
  return r
end

local function shopValue(id)
  local info = BotStoreItems[id] or {}
  local nm = info.name or ""
  local hp = CurrentRun.Hero.Health / CurrentRun.Hero.MaxHealth
  if nm == "RoomRewardHealDrop" then return hp < 0.65 and 90 or (hp < 0.85 and 20 or 0) end
  if info.type == "Boon" then return BotShopPrefs.Boon end
  return BotShopPrefs[nm] or 0
end

local U = BotUseState or { tries = {} }
BotUseState = U
function BotResetUse() U.tries = {} end

function BotCollectTick(lootOnly)
  local h = heroId()
  local best, bestD = nil, 1e9
  local function consider(id, obj)
    if not alive(id) then return end
    if (U.tries[id] or 0) > 6 then return end
    if obj and Ign[obj.Name or ""] then return end
    if U.fallbackDone and U.fallbackDone[id] then return end
    local d = GetDistance({ Id = h, DestinationId = id })
    if d < bestD then best, bestD = id, d end
  end
  for id, obj in pairs(ActivatedObjects or {}) do
    if not (obj and obj.Cost and obj.Cost > 0) and not (lootOnly and not (LootObjects and LootObjects[id])) then consider(id, obj) end
  end
  for id, obj in pairs(LootObjects or {}) do
    if not obj.Cost or obj.Cost <= 0 then consider(id, obj) end
  end
  -- shop purchases
  local store = CurrentRun.CurrentRoom.Store
  if not best and store and store.SpawnedStoreItems then
    local bv = 0
    for _, it in pairs(store.SpawnedStoreItems) do
      local id = it.ObjectId
      local reachable = true
      if id and BotRoomHasLava() and alive(id) then
        local hl, tl = GetLocation({ Id = h }), GetLocation({ Id = id })
        reachable = (hl and tl and BotSafePath(hl.X, hl.Y, tl.X, tl.Y)) ~= nil
      end
      if reachable and id and alive(id) and it.Cost and it.Cost <= CurrentRun.Money and (U.tries[id] or 0) <= 3 then
        local v = shopValue(id) - it.Cost * 0.05
        if v > bv and v > 10 then best, bv = id, v end
      end
    end
  end
  if not best then return false end
  -- interaction fallback: after repeated presses next to a pickup that won't register (ledges, odd
  -- collision), invoke the same handler the Use button triggers (logged as use_fallback)
  if (U.tries[best] or 0) >= 5 and not U.fallbackDone then U.fallbackDone = {} end
  if (U.tries[best] or 0) >= 5 and not U.fallbackDone[best] then
    local obj = (ActivatedObjects or {})[best] or (LootObjects or {})[best]
    local d = GetDistance({ Id = h, DestinationId = best })
    if obj and d < 450 then
      U.fallbackDone[best] = true
      BotNavStop()
      if LootObjects and LootObjects[best] and obj.UpgradeOptions then
        BotRunLog("use_fallback", "loot", tostring(obj.Name))
        thread(HandleLootPickup, CurrentRun, obj)
        return true
      elseif obj.Name and not string.find(obj.Name, "Fountain") and not string.find(obj.Name, "NPC") then
        BotRunLog("use_fallback", "consumable", tostring(obj.Name))
        thread(PurchaseConsumableItem, CurrentRun, obj, { triggeredById = best, AttachedTable = obj })
        return true
      end
    end
  end
  local blocking = (ActivatedObjects or {})[best] ~= nil
  if useTarget(best, 100, blocking) then
    U.tries[best] = (U.tries[best] or 0) + 1
    BotRunLog("use", tostring(best), tostring(((ActivatedObjects or {})[best] or (LootObjects or {})[best] or {}).Name or (BotStoreItems[best] or {}).name))
  end
  return true
end

------------------------------------------------------------------------------------------
-- Exit choice
------------------------------------------------------------------------------------------
BotDoorPrefs = BotDoorPrefs or { Boon = 50, StackUpgrade = 42, WeaponUpgrade = 48, RoomRewardMaxHealthDrop = 40,
  Shop = 30, RoomRewardHealDrop = 10, HermesUpgrade = 30, TrialUpgrade = 35, Devotion = 30, Story = 15,
  RoomRewardMoneyDrop = 18, RoomRewardMetaPointDrop = 5, GemDrop = 4, LockKeyDrop = 4, GiftDrop = 6 }

function BotDoorScore(door)
  local r = door.Room or {}
  local t = r.ChosenRewardType or "?"
  local s = BotDoorPrefs[t] or 10
  local hp = CurrentRun.Hero.Health / CurrentRun.Hero.MaxHealth
  if t == "Shop" then s = s + math.min(CurrentRun.Money, 300) / 10 + (hp < 0.6 and 25 or 0) end
  -- HP economy: the bot reaches bosses drained; value healing much more as HP drops
  if t == "RoomRewardHealDrop" then s = s + (1 - hp) * 80 end
  if t == "RoomRewardMaxHealthDrop" then s = s + (1 - hp) * 20 end
  if r.Name and string.find(r.Name, "Reprieve") then s = s + (1 - hp) * 70 end
  if t == "Story" and hp < 0.5 then s = s + 10 end
  if t == "RoomRewardMaxHealthDrop" and hp < 0.5 then s = s + 10 end
  if r.Name and string.find(r.Name, "Fountain") and hp < 0.7 then s = s + 30 end
  if BotP.DoorBonus and BotP.DoorBonus[t] then s = s + BotP.DoorBonus[t] end
  -- Styx hub: with the Satyr Sack in hand go straight to Hades; without it, keep exploring tunnels
  if CurrentRun.CurrentRoom.Name == "D_Hub" and r.Name == "D_Boss01" then
    local hasSack = CurrentRun.RoomCountCache and CurrentRun.RoomCountCache["D_Reprieve01"]
    s = s + (hasSack and 300 or -300)
  end
  -- Eurydice's room in Asphodel: the NPC sits behind lava (4/10 deaths in r17); avoid unless forced
  if r.Name and string.find(r.Name, "^B_Story") then s = s - 100 end
  return s, t
end

function BotExitTick()
  BotNavAcceptLava = nil
  local best, bestS, info = nil, -1e9, {}
  for id, door in pairs(OfferedExitDoors or {}) do
    if door.ReadyToUse and not door.HealthCost and not door.ShrinePointReq and alive(id) then
      local sc, t = BotDoorScore(door)
      table.insert(info, t .. "=" .. sc)
      if sc > bestS then best, bestS = id, sc end
    end
  end
  if not best then return false end
  if U.chosenDoor ~= best then
    U.chosenDoor = best
    BotRunLog("door", tostring(OfferedExitDoors[best].Room and OfferedExitDoors[best].Room.Name), table.concat(info, ","))
  end
  local door = OfferedExitDoors[best]
  -- Styx hub: Cerberus blocks the bridge to Hades; give him the Satyr Sack (talk to him) first
  if CurrentRun.CurrentRoom.Name == "D_Hub" and door.Room and door.Room.Name == "D_Boss01" and not U.cerberusDone then
    U.cerberusSince = U.cerberusSince or _worldTime
    local cid = GetClosestUnitOfType({ Id = heroId(), DestinationNames = { "NPC_Cerberus_Field_01" } })
    -- one conversation hands over the sack (he then moves aside); cap the attempt at 15s
    if (U.cerberusTries or 0) >= 1 or _worldTime - U.cerberusSince > 15 then U.cerberusDone = true end
    if not U.cerberusDone and cid and cid > 0 and IsAlive({ Id = cid }) then
      if useTarget(cid, 100) then
        U.cerberusTries = (U.cerberusTries or 0) + 1
        BotRunLog("use", tostring(cid), "Cerberus")
      end
      return true
    end
    U.cerberusDone = true
  end
  -- navigation fallback: some exits (stairs, PostBoss halls) are hard to reach exactly; after repeated
  -- presses near the door, invoke the door's own use handler (same as the Use button on it).
  U.doorSince = U.doorSince or _worldTime
  -- burning on the way to the exit (path crosses lava and no safe path is known): use the door directly
  if BotLava and BotLava.lastHit and BotLava.lastHit > (U.lastBurnHit or -1) and _worldTime - BotLava.lastHit < 0.2 then
    U.lastBurnHit = BotLava.lastHit
    U.exitBurn = (U.exitBurn or 0) + 1
  end
  if (U.exitBurn or 0) >= 6 then U.tries[best] = math.max(U.tries[best] or 0, 4) end
  if (U.tries[best] or 0) >= 4 or (_worldTime - U.doorSince > 20 and GetDistance({ Id = heroId(), DestinationId = best }) < 900)
     or _worldTime - U.doorSince > 30 then
    if not U.fallbackT or _worldTime - U.fallbackT > 8 then
      U.fallbackT = _worldTime
      BotNavStop()
      release()
      BotRunLog("door_fallback", tostring(door.Room and door.Room.Name), tostring(U.tries[best]))
      thread(AttemptUseDoor, door)
    end
    return true
  end
  if useTarget(best, math.max(120, (door.InteractDistance or 0) * 0.7)) then
    U.tries[best] = (U.tries[best] or 0) + 1
  end
  return true
end

------------------------------------------------------------------------------------------
-- Main loop
------------------------------------------------------------------------------------------
BotEnabled = (BotFlags.Autopilot ~= false) and not (BotFlags.AutoStart and not BotEpisodeRun)
BotLoopGen = (BotLoopGen or 0) + 1
local myGen = BotLoopGen

function BotStep()
  if not CurrentRun or not CurrentRun.Hero or not CurrentRun.Hero.ObjectId then return "nohero" end
  local hero = CurrentRun.Hero
  if hero.IsDead or hero.HandlingDeath then BotNavStop() release() return "dead" end
  if next(ActiveScreens or {}) then BotHandleScreens() return "menu" end
  if not N.active and not IsInputAllowed({}) then release() return "blocked" end
  local enemies = scanEnemies(hero.ObjectId)
  if #enemies > 0 then
    BotNavStop()
    BotCombatTick()
    return "combat"
  end
  do
    local hl = GetLocation({ Id = hero.ObjectId })
    if hl and hl.X then
      BotLavaTrack(hl)
      -- out of combat only flee lava when low; exits/rewards often sit across a lava crossing
      if hero.Health / hero.MaxHealth < 0.3 and not BotNavAcceptLava then
        local lfx, lfy = BotLavaSteer(hl)
        if lfx then BotNavStop() stick(lfx, lfy) padFlush() return "lavaflee" end
      end
    end
  end
  local enc = CurrentRun.CurrentRoom.Encounter
  -- Trials of the Gods (Devotion) only start after a boon is picked: collect before waiting for spawns
  if enc and enc.InProgress and not enc.Completed and BotCollectTick(true) then return "collect" end
  if enc and enc.InProgress and not enc.Completed then
    -- encounter waiting for the hero to advance: walk toward the exits through the arena
    U.waitSince = U.waitSince or _worldTime
    if _worldTime - U.waitSince > 1.0 then
      local far, fd = nil, -1
      for id, door in pairs(OfferedExitDoors or {}) do
        local d = GetDistance({ Id = hero.ObjectId, DestinationId = id })
        if d > fd then far, fd = id, d end
      end
      if _worldTime - U.waitSince > 15 then
        -- spawn trigger not reached via the door path: wander to random known-safe spots
        if not U.wanderT or _worldTime > U.wanderT then
          U.wanderT = _worldTime + 2.5
          U.wanderA = math.random() * 360
        end
        BotNavStop() stickAngle(U.wanderA, 1) padFlush()
        return "wander"
      end
      if far then BotNavTo(far, 250) return "advance" end
    end
    release()
    return "waitspawn"
  end
  U.waitSince = nil
  if BotCollectTick() then return "collect" end
  if BotExitTick() then return "exit" end
  BotNavStop()
  release()
  return "idle"
end

function BotMainLoop(gen)
  local lastState, lastRoom = nil, nil
  while gen == BotLoopGen do
    if BotEnabled then
      local room = CurrentRun and CurrentRun.CurrentRoom and CurrentRun.CurrentRoom.Name
      if room ~= lastRoom then
        lastRoom = room
        BotNavStop()
        BotResetRoomState()
        BotResetUse()
        BotDangers = {}
        BotLavaReset()
        U.chosenDoor = nil
        U.doorSince = nil
        U.fallbackT = nil
        U.cerberusDone, U.cerberusTries, U.cerberusSince = nil, nil, nil
        U.exitBurn = nil
        U.fallbackDone = nil
        BotRunLog("room", room)
      end
      if _screenTime - (U.lastProgT or 0) > 10 then
        U.lastProgT = _screenTime
        local en = (CurrentRun and CurrentRun.Hero and CurrentRun.Hero.ObjectId) and scanEnemies(CurrentRun.Hero.ObjectId) or {}
        local sig = #en .. ":" .. tostring(CurrentRun and CurrentRun.Hero and CurrentRun.Hero.Health) .. ":" .. tostring(lastState)
        if en[1] then sig = sig .. ":" .. tostring(en[1].hp) end
        if sig ~= U.lastSig then U.lastSig = sig BotRunLog("prog", lastState, #en) end
      end
      local ok, st = pcall(BotStep)
      BotLastStep = st
      if not ok then blog("BotStep error: " .. tostring(st)) st = "error" BotNavStop() release() end
      if st ~= lastState then lastState = st end
    end
    waitScreenTime(0.016)
  end
end
thread(BotMainLoop, myGen)
blog("Bot main loop started gen=" .. myGen .. " enabled=" .. tostring(BotEnabled))

------------------------------------------------------------------------------------------
-- Episode control: courtyard setup (weapon, seed, sim speed, recording) and run end
------------------------------------------------------------------------------------------
if not BotOrigAdjustSim then BotOrigAdjustSim = AdjustSimulationSpeed end
function AdjustSimulationSpeed(args)
  local a = {}
  for k, v in pairs(args or {}) do a[k] = v end
  a.Fraction = (a.Fraction or 1) * (BotP.SimSpeed or 1)
  return BotOrigAdjustSim(a)
end

function BotEquipWeapon(name)
  if CurrentRun.Hero.Weapons[name] then return true end
  for id, obj in pairs(MapState.ActiveObstacles or {}) do
    if obj.Name == name then
      blog("equipping " .. name)
      PickupWeaponKit(obj)
      return true
    end
  end
  blog("weapon kit not found: " .. tostring(name))
  return false
end

function BotStartEpisode()
  if BotEpisodeStarted then return end
  BotEpisodeStarted = true
  wait(1.0)
  -- any input releases death-loop camera waits
  BotEquipWeapon(BotP.Weapon)
  wait(1.5)
  if BotFlags.Seed then
    NextSeeds = NextSeeds or {}
    NextSeeds[1] = BotFlags.Seed
  end
  if BotFlags.Record then BotNative_Record("start", BotFlags.Record, BotFlags.RecordFps or 30, BotFlags.RecordEvery or 2) end
  BotRunLog("episode_start", BotP.Weapon, tostring(BotFlags.Seed))
  BotEpisodeT0 = BotNative_Time()
  local oldRun = CurrentRun
  thread(StartOver)
  while CurrentRun == oldRun do wait(0.1) end
  BotEpisodeRun = CurrentRun
  BotEnabled = true
  if BotFlags.DebugInvulnerable then   -- debugging flow only; never used for evaluation or the final run
    thread(function() while true do if CurrentRun.Hero.ObjectId then SetPlayerInvulnerable("BotDebug") end wait(1) end end)
  end
  wait(3.0)
  AdjustSimulationSpeed({ Fraction = 1.0, LerpTime = 0 })
end

OnAnyLoad{ function(args)
  if args.name == "RoomPreRun" and BotFlags.AutoStart then thread(BotStartEpisode) end
  if args.name == "DeathArea" and BotEpisodeRun and not BotEpisodeEnded then
    BotEpisodeEnded = true
    BotRunLog("runend", "dead", string.format("%.0f", BotNative_Time() - (BotEpisodeT0 or 0)))
  end
  if BotEpisodeStarted then AdjustSimulationSpeed({ Fraction = 1.0, LerpTime = 0 }) end
end }

-- win detection
thread(function()
  while true do
    if BotEpisodeRun and not BotEpisodeEnded and CurrentRun == BotEpisodeRun and CurrentRun.Cleared then
      BotEpisodeEnded = true
      BotRunLog("runend", "win", string.format("%.0f", BotNative_Time() - (BotEpisodeT0 or 0)))
    end
    waitScreenTime(0.5)
  end
end)

-- damage attribution (for research): which attacks hurt us
if not BotHitHooked then
  BotHitHooked = true
  OnHit{ function(args)
    if BotHitLogger then BotHitLogger(args) end
  end }
end
function BotHitLogger(args)
  if not (CurrentRun and CurrentRun.Hero) then return end
  if args.TriggeredByTable ~= CurrentRun.Hero then return end
  if args.AttackerTable == CurrentRun.Hero or args.AttackerName == "_PlayerUnit" then return end
  -- lava contact is mapped even when it does no damage (e.g. while dashing or in debug mapping runs)
  if args.AttackerName and string.find(args.AttackerName, "Lava") then BotOnLavaHit() end
  local dmg = args.DamageAmount or 0
  if dmg <= 0 or args.IsInvulnerable then return end
  local ae = args.AttackerId and ActiveEnemies and ActiveEnemies[args.AttackerId]
  if ae and isHazard(ae) then
    local l = GetLocation({ Id = args.AttackerId })
    if l and l.X then BotCombatState.hazardHitT, BotCombatState.hazardXY = _worldTime, { l.X, l.Y } end
  end
  local tg = args.AttackerId and BotTelegraphs[args.AttackerId]
  local f = args.AttackerId and BotFires[args.AttackerId]
  local dtI = tg and tg.impact and (_worldTime - tg.impact) or 99
  local dtF = f and (_worldTime - f.t) or 99
  local dist = -1
  if args.AttackerId and IsAlive({ Id = args.AttackerId }) then dist = GetDistance({ Id = CurrentRun.Hero.ObjectId, DestinationId = args.AttackerId }) end
  BotRunLog("hit", tostring(args.AttackerName or "?") .. "/" .. tostring(args.SourceWeapon or "?"),
    string.format("%d step=%s mode=%s tg=%s dodged=%s dtI=%.2f dtF=%.2f dist=%.0f dash=%.2f", dmg, tostring(BotLastStep), tostring(BotCombatState.mode), tostring(tg ~= nil), tostring(tg and tg.dodged), dtI, dtF, dist,
      _worldTime - (BotCombatState.lastDash or -99)))
end
