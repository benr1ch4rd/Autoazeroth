-- aa/systems/low_recovery.lua -- AA.LowRecovery
--
-- POST-FIGHT RECOVERY AT LOW HEALTH (classic_beta). Live 2026-11-09, Idont, L13 troll
-- hunter, Burning Blade camp: two L11 casters took health 95 -> 21%, the hunter won,
-- then for 30 s the Session timeline read "att 0 fighting" at 22-30% -- and a SECOND
-- pair arrived and killed it.
--
-- Root cause: Rest.decide refuses to start while UnitAffectingCombat is up ("threatened"),
-- and the flag lingers after the last attacker dies (the pet is still flagged, or a mob
-- near the camp). The only thing that moved us was Rest:LeaveRings, once per episode,
-- and only out of a mob's aggro RING (5-20 yd), never away from the camp; and nothing
-- owned the tick, so the next arriving mob was opened on at 30%.
--
-- This module owns the tick, below the retreat and above the defend arm, while ALL hold:
--   * classic_beta, not an escort (QuestEngine.EscortKeep), not a death-skip step
--   * health DEFINITELY <= HP_ENTER (45); unreadable health = no action
--   * nobody on us or the pet (Threat attackers 0 AND pet attackers 0, both KNOWN)
-- Then (an "episode", ended at health >= HP_DONE (85) and mana >= MANA_DONE (70), or
-- EPISODE_MAX seconds):
--   1. a hostile not-fighting mob within SAFE_YD (40) -> walk to the nearest clear spot
--      (Aggro.ClearSpot, the trail we came by first), at most WALKS_MAX walks of
--      WALK_SECS each; the pet is called to heel once (a pet still fighting is what
--      holds the combat flag up)
--   2. clear -> Rest:RequestFirst each tick, and the tick stays ours while the flag
--      lingers or a rest runs (no new pull, no engage on an arriving mob), for at most
--      IDLE_MAX seconds without a rest actually running (then the normal rules resume)
-- Anyone on us ends our hold at once: defend / Fleeing own a fight.
--
-- Pure rule: LR.Decide(s). Live: LR:Tick(opts) -> reason string while it owns the tick.
local Host, AA = ...

local LR = { name = "LowRecovery" }
AA.LowRecovery = LR

local LOG = "LowRecovery"

LR.HP_ENTER   = 45
LR.HP_DONE    = 85
LR.MANA_DONE  = 70
LR.SAFE_YD    = 40
LR.WALKS_MAX  = 3
LR.WALK_SECS  = 15
LR.WALK_ARRIVE = 3
LR.IDLE_MAX   = 25
LR.EPISODE_MAX = 240

local function now() return (GetTime and GetTime()) or 0 end
local function num(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return tonumber(v)
end
local function isNum(v) return type(v) == "number" and v == v end

-- === THE RULE (pure) =====================================================
-- s: classic, escort (true), ds (death-skip step), fleeing, hp, mana (nil = no bar),
--    attackers, petAttackers (numbers, nil = cannot tell), active (episode on),
--    nearestHostile (yd to the nearest not-fighting hostile, nil = none known),
--    walksLeft.
-- -> "off" | "yield" | "done" | "retreat" | "rest", why
function LR.Decide(s)
    if s.classic ~= true then return "off", "not classic" end
    if s.escort == true then return "off", "escort" end
    if s.ds == true then return "off", "death-skip step" end
    if s.fleeing == true then return "yield", "a retreat has the character" end
    if not isNum(s.hp) then return "off", "health unreadable" end
    -- A NIL IS A QUESTION: an uncounted attacker set is not "nobody on us".
    if not isNum(s.attackers) or not isNum(s.petAttackers) then return "off", "attackers unknown" end
    if s.attackers > 0 or s.petAttackers > 0 then return "yield", "a fight is on" end
    if s.active then
        if s.hp >= LR.HP_DONE and (not isNum(s.mana) or s.mana >= LR.MANA_DONE) then
            return "done", "recovered"
        end
    elseif s.hp > LR.HP_ENTER then
        return "off", "health fine"
    end
    local near = s.nearestHostile
    if isNum(near) and near < LR.SAFE_YD and (s.walksLeft or 0) > 0 then
        return "retreat", "hostiles within " .. LR.SAFE_YD .. " yd"
    end
    return "rest", "clear"
end

-- === LIVE READS ===========================================================
local function playerPos()
    local ok, x, y, z = pcall(function() return AA.Host.ObjectPosition("player") end)
    if ok and isNum(x) and isNum(y) then return x, y, z end
end

local function playerHp()
    local v
    pcall(function() if AA.HpPct then v = num(AA.HpPct("player")) end end)
    if isNum(v) then return v end
    pcall(function()
        local p = AA.Engine and AA.Engine.player
        if p then v = num(p.hp) end
    end)
    if isNum(v) then return v end
end

local function playerMana()
    local v
    pcall(function()
        local p = AA.Engine and AA.Engine.player
        -- The client first (issue #67: the engine's cache can sit at a stale value).
        if p and (num(p.manamax) or 0) > 0 then
            v = (AA.Rest and AA.Rest.ClientManaPct and AA.Rest.ClientManaPct()) or num(p.manaPct)
        end
    end)
    if isNum(v) then return v end
end

local function flagUp()
    if AA.SafeBool then return AA.SafeBool(false, UnitAffectingCombat, "player") end
    return false
end

local function isClassic()
    local ok, c = pcall(function() return AA.Flavour and AA.Flavour:IsClassic() end)
    return ok and c == true
end

local function escortOn()
    local QE = AA.QuestEngine
    if QE and QE.EscortKeep then
        local ok, r = pcall(QE.EscortKeep, "low health recovery")
        if ok and r == true then return true end
    end
    return false
end

local function attackers()
    local a, p
    pcall(function() if AA.Threat and AA.Threat.AttackerCount then a = AA.Threat:AttackerCount() end end)
    pcall(function() if AA.Threat and AA.Threat.GetPetAttackerCount then p = AA.Threat:GetPetAttackerCount() end end)
    if not isNum(a) then a = nil end
    if not isNum(p) then p = nil end
    return a, p
end

-- Hostile mobs not fighting (Aggro rings), as { x, y, r } at SAFE_YD, and the nearest.
local function hostiles()
    local rings, nearest = {}, nil
    local px, py = playerPos()
    local A = AA.Aggro
    if not (A and A.Rings and px) then return rings, nil end
    local ok, list = pcall(A.Rings, A, LR.SAFE_YD + 30)
    if not ok or type(list) ~= "table" then return rings, nil end
    for i = 1, #list do
        local g = list[i]
        if type(g) == "table" and isNum(g.x) and isNum(g.y) then
            rings[#rings + 1] = { x = g.x, y = g.y, r = LR.SAFE_YD }
            local d = ((g.x - px) ^ 2 + (g.y - py) ^ 2) ^ 0.5
            if not nearest or d < nearest then nearest = d end
        end
    end
    return rings, nearest
end

local function navReset()
    local QE = AA.QuestEngine
    if QE then pcall(function() QE._lastNav = nil end) end
end

local function petToHeel(self)
    if self._ep and self._ep.petCalled then return end
    self._ep.petCalled = true
    pcall(function()
        local H = AA.Host
        if AA.SafeBool(false, UnitExists, "pet") and H and type(H.PetFollow) == "function" then
            if type(H.Unlock) == "function" then H.Unlock(H.PetFollow) end
        end
    end)
end

local function walkSpot(rings)
    local px, py, pz = playerPos()
    local A, Nav = AA.Aggro, AA.Navigation
    if not (px and A and A.ClearSpot and Nav and Nav.MoveTo) then return nil end
    local trail
    pcall(function() if AA.Recovery and AA.Recovery.Trail then trail = AA.Recovery:Trail() end end)
    -- A grind run's blacklist zones (grown past a walk's stop, Rest._blackRings;
    -- nil outside a grind) are rings too: a hurt bot never retreats into one.
    -- (final review I-2.) A copy: the caller's list is not written to.
    local black
    pcall(function() if AA.Rest and AA.Rest._blackRings then black = AA.Rest._blackRings(pz) end end)
    if type(black) == "table" and #black > 0 then
        local all = {}
        for i = 1, type(rings) == "table" and #rings or 0 do all[i] = rings[i] end
        for i = 1, #black do all[#all + 1] = black[i] end
        rings = all
    end
    local okS, spot = pcall(A.ClearSpot, {
        cx = px, cy = py, z = pz, reach = LR.SAFE_YD + 25, rings = rings, trail = trail,
        accept = function(x, y)
            if AA.MapTravel and AA.MapTravel.GroundZNear and pz then
                local z = AA.MapTravel.GroundZNear(x, y, pz)
                if type(z) == "number" then return z end
            end
            return true
        end,
    })
    if not okS or type(spot) ~= "table" then return nil end
    return spot
end

function LR:IsActive() return self._ep ~= nil end

function LR:Reset() self._ep = nil end

local function endEpisode(self, why)
    local ep = self._ep
    self._ep = nil
    if ep and not ep.silent then
        pcall(function() AA.Log:Info(LOG, "recovery: over (%s)", tostring(why)) end)
    end
end

-- One engine tick. opts: { ds = bool }. Returns a reason string while it owns the tick.
function LR:Tick(opts)
    opts = opts or {}
    local t = now()
    local ep = self._ep
    local s = {
        classic = isClassic(), escort = escortOn(), ds = opts.ds == true,
        hp = playerHp(), mana = playerMana(), active = ep ~= nil,
        walksLeft = LR.WALKS_MAX - (ep and ep.walks or 0),
    }
    pcall(function() s.fleeing = (AA.Fleeing and AA.Fleeing:IsFleeing()) and true or false end)
    s.attackers, s.petAttackers = attackers()
    local rings, nearest = hostiles()
    s.nearestHostile = nearest
    local act, why = LR.Decide(s)

    if act == "off" then
        if ep and (why == "escort" or why == "not classic") then self._ep = nil end
        -- Unreadable health / attackers is a question: keep the episode, hold nothing.
        return nil
    end
    if act == "done" then
        endEpisode(self, "health back to " .. math.floor(s.hp) .. "%")
        return nil
    end
    if act == "yield" then
        -- A walk in flight is the fight's to cancel; we only stop owning the tick.
        if ep then ep.walk = nil end
        return nil
    end

    if not ep then
        ep = { at = t, walks = 0, idle = 0, last = t }
        self._ep = ep
        if act == "retreat" or flagUp() then
            AA.Log:Info(LOG, "recovery: health %d%%, retreating from the camp to rest", math.floor(s.hp))
        else
            AA.Log:Info(LOG, "recovery: health %d%%, resting before the next pull", math.floor(s.hp))
        end
    end
    if (t - ep.at) > LR.EPISODE_MAX then
        ep.silent = true
        endEpisode(self, "episode cap")
        self._capUntil = t + 60
        return nil
    end
    if self._capUntil and t < self._capUntil then return nil end

    petToHeel(self)

    local Rest = AA.Rest
    local resting = false
    pcall(function() resting = (Rest and Rest.IsResting and Rest:IsResting()) and true or false end)
    if AA.ConsumableUpkeep and AA.ConsumableUpkeep.IsBusy and AA.ConsumableUpkeep:IsBusy() then return "waiting for a weapon stone to go on" end

    -- A walk in flight keeps the tick until it ends.
    local w = ep.walk
    if w then
        local px, py = playerPos()
        local arrived = px and (((px - w.x) ^ 2 + (py - w.y) ^ 2) ^ 0.5) <= LR.WALK_ARRIVE
        local moving = false
        pcall(function() moving = AA.Navigation and AA.Navigation:IsNavigating() and true or false end)
        if arrived or not moving or (t - w.at) > LR.WALK_SECS then
            if moving and not arrived then pcall(function() AA.Navigation:Stop() end) end
            ep.walk = nil
        else
            return "low health -- leaving the camp before resting"
        end
    end

    if act == "retreat" then
        local spot = walkSpot(rings)
        if spot then
            ep.walks = ep.walks + 1
            ep.walk = { x = spot.x, y = spot.y, at = t }
            pcall(function()
                AA.Navigation:MoveTo(spot.x, spot.y, spot.z, function() end, nil, { owner = "travel", rest = true })
            end)
            navReset()
            return "low health -- leaving the camp before resting"
        end
        ep.walks = LR.WALKS_MAX   -- nowhere to go: rest here
    end

    -- Rest phase: ask for the rest every tick; keep the tick while a rest runs or the
    -- combat flag lingers, bounded by IDLE_MAX seconds without a rest running.
    pcall(function() if Rest and Rest.RequestFirst then Rest:RequestFirst("recovering from a fight") end end)
    local dt = t - (ep.last or t)
    ep.last = t
    if resting then
        ep.idle = 0
    elseif dt > 0 and dt <= 2 then
        ep.idle = ep.idle + dt
    end
    if ep.idle >= LR.IDLE_MAX then
        if not ep.gaveUp then
            ep.gaveUp = true
            AA.Log:Info(LOG, "recovery: no rest started in %ds (health %d%%), normal rules resume", LR.IDLE_MAX, math.floor(s.hp))
        end
        return nil
    end
    if ep.gaveUp then return nil end
    if resting then
        local rw
        pcall(function() rw = Rest.Reason and Rest:Reason() or nil end)
        return "resting -- " .. tostring(rw or "regenerating")
    end
    return "low health -- waiting for the combat flag to drop, then resting"
end

return LR
