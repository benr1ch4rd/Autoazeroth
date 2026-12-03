-- aa/systems/travel_hearth.lua
-- HEARTH WHEN IT IS CLEARLY FASTER: a long walk to a quest point is a hearth
-- first, when the stone is ready and the bind point is much nearer the goal.
--
-- Owner, 2026-11-08 23:33: Polestar showed "Hearth to Razor Hill: saves 5 min |
-- Kill Voodoo Troll" with the bot standing in Orgrimmar, the stone ready and
-- bound to Razor Hill; the bot WALKED. "Its telling us to save 5m use
-- hearthstone instead".
--
-- === WHERE POLESTAR'S TIP COMES FROM ======================================
--
-- Polestar/Nav/Travel.lua, Nav.PlanRoute: the route planner may pick a leg of
-- kind "hearth" (leg.item = 6948); the plan is then re-run with noHearth and
-- kept only when that walk takes >= HEARTH_MIN_TRIP (480 s) and the hearth saves
-- >= HEARTH_MARGIN (300 s) after HEARTH_SECONDS (15 s). The label gets
-- "...: saves N min" appended. The saving itself is NOT exposed (only inside
-- the label, in the player's locale), so it is computed here from the same
-- model: straight line * 1.25 (Polestar's WALK_DETOUR) / run speed.
-- Polestar's live leg (Polestar.Nav.GetRoute() -> legs, ci; legs[ci].kind ==
-- "hearth") is used ONLY as a fallback when the bind point cannot be placed on
-- this map (TH.PolestarAdvises, pcall'd, nil = no advice): it is the planner's
-- own verdict that the hearth beats the walk by at least 300 s.
--
-- === THE RULE (TH.Decide, pure) ===========================================
--
-- Hearth only when EVERY one of these reads a definite yes:
--   * the switch is on (travel.hearth_saves_time, default ON), classic client,
--   * not in combat, not dead, not mounted, not on a flight path,
--   * a Hearthstone (6948) in the bags and OFF cooldown (a nil read = walk),
--   * the guide has no hearth step of its own within a few steps (that step
--     needs the cooldown: this would eat it),
--   * the goal is at least TH.MIN_YD away in a straight line,
--   * the bind point is known on this map and
--       walk seconds - (15 s + walk seconds from the bind point)
--     >= travel.hearth_min_saved_secs (default 120).
-- A nil anywhere is a QUESTION, and the answer to a question is "walk".
--
-- Only HOW we travel changes: the quest step, its hand-ins and accepts are the
-- engine's own; the cast is QuestEngine:_travelHearth, which reuses the `.hs`
-- arm's reads (HEARTH.count/cooldown/landed/settled) and never advances a step.
local Host, AA = ...

local TH = { name = "TravelHearth" }

TH.KEY_ON = "travel.hearth_saves_time"
TH.KEY_SECS = "travel.hearth_min_saved_secs"
TH.DEFAULT_SECS = 120
TH.MIN_SECS, TH.MAX_SECS_SETTING = 30, 1800
-- Straight-line distance to the goal below which the rule is never asked.
TH.MIN_YD = 600
-- Polestar's own model: a straight line is not walkable (WALK_DETOUR), 7 yd/s.
TH.DETOUR = 1.25
TH.DEFAULT_SPEED = 7
-- 10 s cast plus the loading screen (Polestar's HEARTH_SECONDS).
TH.CAST_SECS = 15
-- Polestar's HEARTH_MARGIN: what its planner guarantees when it picks a hearth.
TH.POLESTAR_SAVED = 300
-- The first cast and one retry: interrupted twice -> walk.
TH.TRIES = 2
-- After a give-up the rule rests this long (a fight: FIGHT_REST_SECS).
TH.FAIL_REST_SECS = 600
TH.FIGHT_REST_SECS = 120
-- Stop, cast, land: never holds the leg longer (the settle beat has its own bound).
TH.MAX_SECS = 45

-- The user's number, clamped. Unset or unreadable: the default.
function TH.MinSaved(v)
    local n = tonumber(v)
    if not n then return TH.DEFAULT_SECS end
    n = math.floor(n + 0.5)
    if n < TH.MIN_SECS then n = TH.MIN_SECS end
    if n > TH.MAX_SECS_SETTING then n = TH.MAX_SECS_SETTING end
    return n
end

-- Pure. f = { enabled, classic, minSaved, tries, combat, dead, mounted, taxi,
-- count, cooldown, guideHearth, map, bindMap, goalYd, bindYd, speed, polestar }.
-- Returns go, reason, savedSecs.
function TH.Decide(f)
    if type(f) ~= "table" then return false, "no facts" end
    if f.enabled ~= true then return false, "the option is off" end
    if f.classic ~= true then return false, "not a WoW: Forever client" end
    if (tonumber(f.tries) or 0) >= TH.TRIES then
        return false, ("%d casts already failed"):format(TH.TRIES)
    end
    if f.combat ~= false then return false, "in combat (or it cannot be read)" end
    if f.dead ~= false then return false, "dead (or it cannot be read)" end
    if f.taxi ~= false then return false, "on a flight path (or it cannot be read)" end
    if f.mounted ~= false then return false, "mounted (or it cannot be read)" end
    local n = tonumber(f.count)
    if not n then return false, "the bags cannot be read" end
    if n <= 0 then return false, "no Hearthstone in the bags" end
    local cd = tonumber(f.cooldown)
    if not cd then return false, "the hearthstone's cooldown cannot be read" end
    if cd > 0 then return false, ("the hearthstone is on cooldown (%d s)"):format(cd) end
    if f.guideHearth ~= false then
        return false, "the guide has a hearth step of its own coming (or it cannot be read)"
    end
    local goal = tonumber(f.goalYd)
    if not goal then return false, "the distance to the goal is not known" end
    if goal < TH.MIN_YD then
        return false, ("goal %d yd is nearer than %d yd"):format(goal, TH.MIN_YD)
    end
    local need = TH.MinSaved(f.minSaved)
    local speed = tonumber(f.speed)
    if not speed or speed < 4 or speed > 14 then speed = TH.DEFAULT_SPEED end

    local sameMap = type(f.map) == "number" and type(f.bindMap) == "number" and f.map == f.bindMap
    local bind = tonumber(f.bindYd)
    if sameMap and bind then
        local walk = goal * TH.DETOUR / speed
        local viaHearth = TH.CAST_SECS + bind * TH.DETOUR / speed
        local saved = walk - viaHearth
        if saved < need then
            return false, ("hearthing saves %d s, under %d s"):format(math.floor(saved), need), saved
        end
        return true, ("walk %d s vs hearth %d s (saves %d s) -> casting"):format(math.floor(walk), math.floor(viaHearth), math.floor(saved)), saved
    end
    -- The bind point cannot be placed on this map: only Polestar's own plan
    -- (a hearth leg it chose because it saves >= 300 s) can say yes.
    if f.polestar == true and TH.POLESTAR_SAVED >= need then
        return true, ("Polestar's route hearths (saves at least %d s) -> casting"):format(TH.POLESTAR_SAVED),
            TH.POLESTAR_SAVED
    end
    if type(f.map) ~= "number" then return false, "the map cannot be read" end
    if type(f.bindMap) ~= "number" then return false, "the bind point is not known" end
    if not sameMap then return false, "the bind point is on another map and Polestar does not hearth" end
    return false, "no walk from the bind point is known"
end

-- === LIVE READS (each a nil when it cannot be read) =====================

local function cfg(key, dflt)
    if not (AA.Config and AA.Config.Get) then return dflt end
    local ok, v = pcall(function() return AA.Config:Get(key, dflt) end)
    if ok then return v end
    return dflt
end

-- `~= false`: an unset key is ON.
function TH:Enabled() return cfg(TH.KEY_ON, true) ~= false end

local function flag(fn, ...)
    if type(fn) ~= "function" then return nil end
    if AA.SafeBool then return AA.SafeBool(true, fn, ...) end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    return v and true or false
end

-- Polestar's current route leg is a Hearthstone leg: its planner chose it
-- because it beats walking by >= 300 s. nil/false = no advice.
function TH.PolestarAdvises()
    local yes = false
    pcall(function()
        local P = Polestar
        local N = type(P) == "table" and P.Nav
        if type(N) ~= "table" or type(N.GetRoute) ~= "function" then return end
        local legs, ci = N.GetRoute()
        local leg = type(legs) == "table" and legs[tonumber(ci) or 1]
        if type(leg) == "table" and leg.kind == "hearth" and leg.item == 6948 then yes = true end
    end)
    return yes
end

-- Run speed, mounted or not, or nil (the default is used then).
local function runSpeed()
    local v
    pcall(function()
        local f = GetUnitSpeed
        if type(f) ~= "function" then return end
        local _, run = f("player")
        if AA.UnwrapNum then run = AA.UnwrapNum(run) else run = tonumber(run) end
        if type(run) == "number" and run > 0 then v = run end
    end)
    return v
end

-- Everything TH.Decide reads. `count`, `cooldown`, `map`, `guideHearth` and
-- the player's position come from the caller (the quest engine's own reads).
function TH:Facts(px, py, gx, gy, count, cooldown, map, tries, guideHearth)
    local f = {
        enabled = self:Enabled(), classic = AA.VendorHearth and AA.VendorHearth._isClassic
            and AA.VendorHearth._isClassic() or false,
        minSaved = cfg(TH.KEY_SECS, TH.DEFAULT_SECS), tries = tries or 0,
        count = count, cooldown = cooldown, map = map, guideHearth = guideHearth,
    }
    if not (f.enabled and f.classic) then return f end
    f.combat = flag(UnitAffectingCombat, "player")
    f.dead = flag(UnitIsDeadOrGhost, "player")
    f.taxi = flag(UnitOnTaxi, "player")
    f.mounted = flag(AA.IsMounted or IsMounted)
    f.speed = runSpeed()
    if type(px) == "number" and type(py) == "number" and type(gx) == "number" and type(gy) == "number" then
        local dx, dy = gx - px, gy - py
        f.goalYd = (dx * dx + dy * dy) ^ 0.5
    end
    local VH = AA.VendorHearth
    if VH and VH.BindPoint then
        local bx, by, bmap = VH:BindPoint()
        if bx then
            f.bindMap = bmap
            if bmap == map and type(gx) == "number" and type(gy) == "number" then
                local dx, dy = gx - bx, gy - by
                f.bindYd = (dx * dx + dy * dy) ^ 0.5
            end
        end
    end
    -- Only asked when the bind point could not be measured.
    if not f.bindYd then f.polestar = TH.PolestarAdvises() end
    return f
end

AA.TravelHearth = TH
return TH
