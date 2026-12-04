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
  PreferredDist = 330,     -- desired distance to current target
  MinDist = 210,           -- closer than this to any enemy -> back off
  CrowdRadius = 420,       -- enemies within this push us away
  CrowdWeight = 1.0,
  CenterWeight = 0.35,     -- pull toward the arena centroid (avoid corners)
  StrafeWeight = 0.55,     -- circle the target when in band
  -- attacks
  AttackRange = 260,       -- melee reach for X
  SpecialRange = 900,      -- ranged special (shield throw / spear throw / rail bomb)
  SpecialEvery = 1.1,      -- seconds between specials
  CastEvery = 2.0,
  AttackPulse = 0.12,
  -- dodging
  DodgeOnTelegraph = true,
  TelegraphDodgeDist = 650, -- consider windups from enemies within this distance
  DashLead = 0.18,          -- dash this long before estimated impact
  DashCooldown = 0.45,
  ContactDashDist = 120,
  MeleeThreatDist = 330,   -- telegraphs from enemies closer than this are treated as melee lunges
  ThreatWeight = 1.6,      -- backpedal strength during a close windup
  SidestepTime = 0.7,      -- seconds to sidestep after a ranged enemy fires at us
  SidestepWeight = 1.4,
  HazardRadius = 170,
  HazardWeight = 2.0,
  -- misc
  StuckTime = 0.6,
}

local P = {}
function BotApplyParams()
  P = {}
  for k, v in pairs(BotDefaultParams) do P[k] = v end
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
local function isHazard(e)
  if e == nil or e.IsDead or e.ObjectId == nil then return false end
  if e.AIDisabled then return false end
  return e.DamageType == "Neutral" and e.GenusName ~= "Breakable" and not e.RequiredKill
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
        table.insert(list, { id = id, e = e, x = l.X, y = l.Y, dx = dx, dy = dy, d = d,
          boss = e.IsBoss, hp = e.Health or 0 })
      end
    end
  end
  table.sort(list, function(a, b) return a.d < b.d end)
  return list, hl
end
BotScanEnemies = scanEnemies

------------------------------------------------------------------------------------------
-- Telegraph hook: wrap the game's enemy attack routine so the bot "sees" windups.
------------------------------------------------------------------------------------------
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
    local tg = BotTelegraphs[enemy.ObjectId]
    if tg then tg.impact = math.min(tg.impact or 1e9, _worldTime + ((weaponAIData and weaponAIData.PreFireDuration) or 0)) end
  end
  return BotOrigAttackerFireWeapon(enemy, weaponAIData, currentRun, targetId, ...)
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

  -- target: nearest (bosses preferred when nothing is very close)
  local target = enemies[1]
  for _, en in ipairs(enemies) do
    if en.boss and target.d > P.MinDist then target = en break end
  end

  -- movement vector (world coords, +y down)
  local mx, my = 0, 0
  -- repulsion from crowd
  for _, en in ipairs(enemies) do
    if en.d < P.CrowdRadius and en.d > 1 then
      local w = P.CrowdWeight * (P.CrowdRadius - en.d) / P.CrowdRadius
      mx = mx - en.dx / en.d * w
      my = my - en.dy / en.d * w
    end
  end
  -- target spacing
  if target.d > P.PreferredDist then
    mx = mx + target.dx / target.d
    my = my + target.dy / target.d
  elseif target.d < P.MinDist then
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
      if en.d < P.MeleeThreatDist then
        -- close windup: back away now, dash at impact
        mx = mx - en.dx / en.d * P.ThreatWeight
        my = my - en.dy / en.d * P.ThreatWeight
        if not tg.dodged and (tg.impact - now) < P.DashLead and en.d < (tg.range or 300) + 120 then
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
  -- hazards (traps, lava, blast cubes)
  for id, e in pairs(ActiveEnemies or {}) do
    if isHazard(e) then
      local l = loc(id)
      if l and l.X then
        local dx, dy = hl.X - l.X, hl.Y - l.Y
        local d = math.sqrt(dx * dx + dy * dy) + 1e-3
        if d < P.HazardRadius then
          local w = P.HazardWeight * (P.HazardRadius - d) / P.HazardRadius
          mx, my = mx + dx / d * w, my + dy / d * w
        end
      end
    end
  end
  if enemies[1].d < P.ContactDashDist then wantDash, dashFrom = true, enemies[1] end
  if now - C.lastDash < P.DashCooldown then wantDash = false end

  local attackAngle = angleTo(target.dx, target.dy)
  local threatened = math.abs(mx) + math.abs(my) > 1.6
  if wantDash then
    local src = dashFrom or target
    -- dash perpendicular-away from the attacker (lunges are straight lines)
    local a = angleTo(-src.dx, -src.dy) + (C.strafeSign or 1) * 60
    stickAngle(a, 1)
    press(BTN.A, 0.08)
    C.lastDash = now
  elseif not threatened and target.d < P.AttackRange and now - C.lastAttack > P.AttackPulse * 1.5 then
    stickAngle(attackAngle, 0.35)        -- face target (small step) then strike
    press(BTN.X, P.AttackPulse)
    C.lastAttack = now
  elseif not threatened and target.d < P.SpecialRange and now - C.lastSpecial > P.SpecialEvery then
    stickAngle(attackAngle, 0.35)
    press(BTN.Y, P.AttackPulse)
    C.lastSpecial = now
  elseif target.d < P.SpecialRange and now - C.lastCast > P.CastEvery then
    stickAngle(attackAngle, 0.35)
    press(BTN.B, P.AttackPulse)
    C.lastCast = now
  else
    stick(mx, my)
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
BotSlotScore = BotSlotScore or { Attack = 14, Special = 12, Dash = 9, Cast = 8, Call = 4 }
BotGodScore = BotGodScore or { ZeusUpgrade = 8, AresUpgrade = 8, AthenaUpgrade = 7, PoseidonUpgrade = 6,
  ArtemisUpgrade = 6, AphroditeUpgrade = 6, DemeterUpgrade = 5, DionysusUpgrade = 6 }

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
local function useTarget(id, dist)
  dist = dist or 105
  local h = heroId()
  local U2 = BotUseState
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

function BotCollectTick()
  local h = heroId()
  local best, bestD = nil, 1e9
  local function consider(id, obj)
    if not alive(id) then return end
    if (U.tries[id] or 0) > 6 then return end
    if obj and Ign[obj.Name or ""] then return end
    local d = GetDistance({ Id = h, DestinationId = id })
    if d < bestD then best, bestD = id, d end
  end
  for id, obj in pairs(ActivatedObjects or {}) do
    if not (obj and obj.Cost and obj.Cost > 0) then consider(id, obj) end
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
      if id and alive(id) and it.Cost and it.Cost <= CurrentRun.Money and (U.tries[id] or 0) <= 3 then
        local v = shopValue(id) - it.Cost * 0.05
        if v > bv and v > 10 then best, bv = id, v end
      end
    end
  end
  if not best then return false end
  if useTarget(best, 100) then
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
  if t == "Shop" then s = s + math.min(CurrentRun.Money, 300) / 10 + (hp < 0.5 and 15 or 0) end
  if t == "Story" and hp < 0.5 then s = s + 10 end
  if t == "RoomRewardMaxHealthDrop" and hp < 0.5 then s = s + 10 end
  if r.Name and string.find(r.Name, "Fountain") and hp < 0.7 then s = s + 30 end
  if BotP.DoorBonus and BotP.DoorBonus[t] then s = s + BotP.DoorBonus[t] end
  return s, t
end

function BotExitTick()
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
  local enc = CurrentRun.CurrentRoom.Encounter
  if enc and enc.InProgress and not enc.Completed then
    -- encounter waiting for the hero to advance: walk toward the exits through the arena
    U.waitSince = U.waitSince or _worldTime
    if _worldTime - U.waitSince > 1.0 then
      local far, fd = nil, -1
      for id, door in pairs(OfferedExitDoors or {}) do
        local d = GetDistance({ Id = hero.ObjectId, DestinationId = id })
        if d > fd then far, fd = id, d end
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
        U.chosenDoor = nil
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
  local dmg = args.DamageAmount or 0
  if dmg <= 0 or args.IsInvulnerable then return end
  local tg = args.AttackerId and BotTelegraphs[args.AttackerId]
  BotRunLog("hit", tostring(args.AttackerName or "?") .. "/" .. tostring(args.SourceWeapon or "?"),
    string.format("%d tg=%s dodged=%s", dmg, tostring(tg ~= nil), tostring(tg and tg.dodged)))
end
