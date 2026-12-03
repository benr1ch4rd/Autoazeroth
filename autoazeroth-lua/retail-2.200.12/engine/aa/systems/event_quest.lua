-- aa/systems/event_quest.lua
-- AA.EventQuest: event fights the guide gives no usable `.mob` for -- stand on
-- the step's point (or click the trigger) and fight what comes: The Affray
-- (1719, waves then Big Will), The Summoning (1713, Cyclonian) and Ulag the
-- Cleaver (1819, Mausoleum Trigger). RXP fix backlog Wave 4, package P4-G,
-- RXP-45 (2026-10-22).
--
-- === THE INTERFACE (called by AA.QuestArms -- see quest_arms.lua) =========
--
--   EventQuest:Wants(act, ctx) -> true | false
--       Asked for every `work` / `kill` route action that carries neither
--       pickpocket nor castOn. Table lookups only; moves nothing.
--   EventQuest:Handle(act, ctx) -> "running" | "done" | "pass", why
--       ctx = { idx, key = "event", engine, memo (per step+key episode),
--               first, since, now }
--       "pass" = the old work arm runs. A GIVE-UP is different: the step
--       itself is passed through engine:_routePassThrough (one attempt, O-9).
--
-- === WHAT IT DOES =========================================================
--
--   1. READY?  Never starts while in combat, hurt (health < 90 %), low on
--      mana (< 70 %, mana users only), under the quest's level, or with a
--      hostile that is not part of the event near the stand point.
--      Hurt / low mana ask AA.Rest and hold. A value that cannot be read is a
--      question, not a "no": it does not hold the fight (hp / mana / quest
--      level); an unreadable mob list does not either.
--   2. TRIGGER. kind "step": walk onto the step's point (the grate; Bath'rah's
--      circle). kind "object": walk to the point and click the trigger object
--      (_doClickObject).
--   3. STAND. Hold the point and let combat fight what comes (the engine
--      yields to combat before the route; the arm clock excludes fights).
--   4. DONE = the quest objective. The adapter stops answering work/kill for
--      the step once RXP's element is complete, so this arm is simply not
--      asked again.
--   5. ONE ATTEMPT (owner rule O-9). The step is passed -- not retried -- when
--      we died on it, when nothing came within the wait, or when the fight
--      ended and the objective is still open. The engine's own step-death skip
--      (QuestEngine._STEP_DEATH_CAP) stays behind this as it is.
local Host, AA = ...

local EventQuest = { name = "EventQuest" }

-- One row per event. Keyed by the quest id; EventQuest.BY_NAME finds the same
-- row from the boss name a mob directive carries (a guide edition with another
-- quest id). Fields:
--   kind      "step" (walk onto the step's point) | "object" (click a trigger)
--   boss      the elite the fight ends on        adds   the wave mobs
--   trigger   world-object names to click (kind "object")
--   waitSecs  how long to stand before anything comes before giving up
--   gapSecs   how long calm (no fight, nothing to loot) after a fight started
--             means the fight is over
--   slack     levels under the quest's level the attempt is still allowed at
--   radius    stand radius in yards
EventQuest.EVENTS = {
    [1719] = { name = "The Affray", kind = "step", boss = "Big Will",
               adds = { "Affray Challenger" }, waitSecs = 90, gapSecs = 40,
               slack = 2, radius = 2 },
    [1713] = { name = "The Summoning", kind = "step", boss = "Cyclonian",
               waitSecs = 90, gapSecs = 15, slack = 0, radius = 3 },
    [1819] = { name = "Ulag the Cleaver", kind = "object", boss = "Ulag the Cleaver",
               trigger = { "Mausoleum Trigger", "Skull" },
               waitSecs = 40, gapSecs = 15, slack = 0, radius = 2 },
}

-- Gates.
EventQuest.MIN_HP = 90
EventQuest.MIN_MANA = 70
EventQuest.ADD_RANGE = 30
EventQuest.ADD_WAIT_SECS = 60
EventQuest.CLICK_SECS = 25

EventQuest.BY_NAME = {}
for q, ev in pairs(EventQuest.EVENTS) do
    ev.questId = q
    if ev.boss then EventQuest.BY_NAME[ev.boss] = ev end
end

local function num(v)
    local f = AA and AA.UnwrapNum
    if f then
        local ok, r = pcall(f, v)
        if ok then return r end
    end
    return tonumber(v)
end

-- === THE READERS (overridable: tools/test_event_quest.lua) ================
-- Each answers true / false / a number, or nil for "could not read".
local R = {}
EventQuest.R = R

function R.inCombat()
    local n
    pcall(function()
        if AA.Threat and AA.Threat.AttackerCount then n = num(AA.Threat:AttackerCount()) end
    end)
    if type(n) == "number" and n > 0 then return true end
    local c
    pcall(function()
        if AA.SafeBool and UnitAffectingCombat then
            c = AA.SafeBool(false, UnitAffectingCombat, "player")
        end
    end)
    if c == true then return true end
    if type(n) == "number" then return false end
    return c
end

function R.hpPct()
    local v
    pcall(function()
        local p = AA.Engine and AA.Engine.player
        v = (AA.HpPct and num(AA.HpPct("player"))) or (p and num(p.hp))
    end)
    return type(v) == "number" and v or nil
end

-- nil for a character with no mana (nothing to wait for) or unreadable.
function R.manaPct()
    local v
    pcall(function()
        local p = AA.Engine and AA.Engine.player
        -- The client first (issue #67: the engine's cache can sit at a stale value).
        if p and (num(p.manamax) or 0) > 0 then
            v = (AA.Rest and AA.Rest.ClientManaPct and AA.Rest.ClientManaPct()) or num(p.manaPct)
        end
    end)
    return type(v) == "number" and v or nil
end

function R.level()
    local v
    pcall(function() v = num(UnitLevel("player")) end)
    return type(v) == "number" and v or nil
end

function R.questLevel(qid)
    if not qid then return nil end
    local lvl
    pcall(function()
        local C = C_QuestLog
        if C and C.GetLogIndexForQuestID and C.GetInfo then
            local i = num(C.GetLogIndexForQuestID(qid))
            if i and i > 0 then
                local info = C.GetInfo(i)
                if type(info) == "table" then lvl = num(info.level) end
            end
        end
    end)
    if type(lvl) == "number" and lvl > 0 then return lvl end
    return nil
end

-- Hostile mobs that are not in the fight, or nil when they cannot be had.
function R.mobs(range)
    local PC = AA.PullControl
    if not (PC and PC.Mobs) then return nil end
    local ok, m = pcall(PC.Mobs, PC, range)
    if ok and type(m) == "table" then return m end
    return nil
end

function R.lootWork()
    local L = AA.Looting
    if not (L and L.HasWork) then return false end
    local ok, w = pcall(L.HasWork, L)
    return ok and w and true or false
end

function R.requestRest(why)
    local Rest = AA.Rest
    if Rest and Rest.Request then pcall(Rest.Request, Rest, why) end
end

-- === WANTS ================================================================
local function rowFor(act)
    if type(act) ~= "table" then return nil end
    if act.action ~= "work" and act.action ~= "kill" then return nil end
    local ev = act.questId and EventQuest.EVENTS[act.questId]
    if ev then return ev end
    local n = type(act.names) == "table" and act.names[1]
    if n then return EventQuest.BY_NAME[n] end
    return nil
end

function EventQuest:Wants(act, ctx)
    return rowFor(act) ~= nil
end

-- === HANDLE ===============================================================
local function giveUp(ctx, act, memo, why)
    memo.gaveUp = why
    local E = ctx and ctx.engine
    if E and type(E._routePassThrough) == "function" then
        local ok = pcall(E._routePassThrough, E, act, ctx.idx, "event", why)
        if ok then return "running", why end
    end
    return "pass", why
end

local function isEventMob(ev, name)
    if type(name) ~= "string" then return false end
    if name == ev.boss then return true end
    if ev.adds then
        for i = 1, #ev.adds do if ev.adds[i] == name then return true end end
    end
    return false
end

-- Hostiles near the STAND POINT that the event does not own. nil = unknown.
-- The mob list is centred on the player, so each mob is measured against the
-- point itself; a mob whose position cannot be read counts only once the bot
-- stands at the point (atPoint), where the player's ring IS the point's.
local function strangers(ev, point, atPoint)
    local range = EventQuest.ADD_RANGE
    local mobs = R.mobs(range)
    if type(mobs) ~= "table" then return nil end
    local px, py = point and tonumber(point.wx), point and tonumber(point.wy)
    local n = 0
    for i = 1, #mobs do
        local m = mobs[i]
        if not m.grey and not isEventMob(ev, m.name) then
            local mx, my = tonumber(m.x), tonumber(m.y)
            if mx and my and px and py then
                local dx, dy = mx - px, my - py
                if dx * dx + dy * dy <= range * range then n = n + 1 end
            elseif atPoint then
                n = n + 1
            end
        end
    end
    return n
end
EventQuest._strangers = strangers

local function bossInSight(ev)
    local mobs = R.mobs(60)
    if type(mobs) ~= "table" then return nil end
    for i = 1, #mobs do
        if mobs[i].name == ev.boss then return true end
    end
    return false
end

function EventQuest:Handle(act, ctx)
    local ev = rowFor(act)
    if not ev then return "pass", "not an event step" end
    ctx = ctx or {}
    local memo = ctx.memo or {}
    local E = ctx.engine
    local t = ctx.now or (GetTime and GetTime()) or 0
    if memo.gaveUp then return giveUp(ctx, act, memo, memo.gaveUp) end

    -- No death-based give-up: a death on the step is not a reason to pass it (owner,
    -- 2026-11-19, "THERE SHOULD BE NO DEATH BASED DEFERRAL"). The O-9 death check read
    -- E._stepDeaths, which 235645967 deleted with every deferral, so it never fired.

    local point = E and type(E._routeStepPoint) == "function" and E:_routeStepPoint(ctx.idx) or nil
    if not point then
        -- No place to stand: nothing to trigger from. The old arm still works.
        return "pass", ev.name .. ": the step has no point to stand on"
    end
    local radius = ev.radius or 2

    local combat = R.inCombat()
    if combat == true then
        -- A fight once the trigger is clicked (or while standing) IS the
        -- attempt: the trigger is never clicked again after it (O-9, one try).
        if memo.state == "standing" or memo.state == "click" then
            memo.fought = true; memo.calmSince = nil
            if memo.state == "click" then memo.state, memo.standAt = "standing", t end
        end
        return "running", ev.name .. ": fighting"
    end

    -- ---- BEFORE THE TRIGGER --------------------------------------------
    if not memo.state then
        -- Level: definite shortfall only.
        local lvl, ql = R.level(), R.questLevel(act.questId)
        if lvl and ql and lvl < ql - (ev.slack or 0) then
            return giveUp(ctx, act, memo, ("%s: level %d is under the quest's %d -- left for later")
                :format(ev.name, lvl, ql))
        end
        local hp, mana = R.hpPct(), R.manaPct()
        if hp and hp < EventQuest.MIN_HP then
            R.requestRest(ev.name .. ": full health first")
            return "running", ("%s: resting to full health first (%d%%)"):format(ev.name, hp)
        end
        if mana and mana < EventQuest.MIN_MANA then
            R.requestRest(ev.name .. ": mana first")
            return "running", ("%s: resting for mana first (%d%%)"):format(ev.name, mana)
        end
        if R.lootWork() then return "running", ev.name .. ": looting first" end
        local n = strangers(ev, point, false)
        if n and n > 0 then
            memo.addsSince = memo.addsSince or t
            if (t - memo.addsSince) > EventQuest.ADD_WAIT_SECS then
                return giveUp(ctx, act, memo, ev.name .. ": other mobs stay near the spot")
            end
            return "running", ("%s: %d other mob(s) near the spot -- waiting"):format(ev.name, n)
        end
        memo.addsSince = nil
        memo.state = "approach"
    end

    -- ---- WALK TO THE POINT ---------------------------------------------
    if memo.state == "approach" then
        local walking, over = E:_routeWalkTo(point.wx, point.wy, radius, ev.name, ev.name)
        if walking then return "running", ev.name .. ": walking to the spot" end
        if over == "struck" then
            return giveUp(ctx, act, memo, ev.name .. ": cannot reach the spot")
        end
        -- At the spot: look again, now that the player's ring is the point's.
        local n = strangers(ev, point, true)
        if n and n > 0 then
            memo.addsSince = memo.addsSince or t
            if (t - memo.addsSince) > EventQuest.ADD_WAIT_SECS then
                return giveUp(ctx, act, memo, ev.name .. ": other mobs stay near the spot")
            end
            return "running", ("%s: %d other mob(s) at the spot -- waiting"):format(ev.name, n)
        end
        memo.addsSince = nil
        if ev.kind == "object" then
            memo.state, memo.clickAt = "click", t
        else
            memo.state, memo.standAt = "standing", t
        end
    end

    -- ---- CLICK THE TRIGGER ---------------------------------------------
    if memo.state == "click" then
        local clicked = false
        if type(E._doClickObject) == "function" and ev.trigger then
            for i = 1, #ev.trigger do
                local okC, r = pcall(E._doClickObject, E, ev.trigger[i], ev.name, nil, act.questId)
                if okC and r then clicked = true; break end
            end
        end
        if clicked then
            memo.clicked = true
            return "running", ev.name .. ": clicking the trigger"
        end
        if memo.clicked or bossInSight(ev) == true then
            memo.state, memo.standAt = "standing", t
        elseif (t - (memo.clickAt or t)) > EventQuest.CLICK_SECS then
            return giveUp(ctx, act, memo, ev.name .. ": the trigger object was not found")
        else
            return "running", ev.name .. ": looking for the trigger"
        end
    end

    -- ---- STAND AND LET COMBAT WORK -------------------------------------
    memo.standAt = memo.standAt or t
    if memo.fought then
        if R.lootWork() then memo.calmSince = nil; return "running", ev.name .. ": looting" end
        memo.calmSince = memo.calmSince or t
        if (t - memo.calmSince) >= (ev.gapSecs or 15) then
            return giveUp(ctx, act, memo, ev.name .. ": the fight is over and the objective is still open")
        end
    elseif (t - memo.standAt) > (ev.waitSecs or 60) then
        return giveUp(ctx, act, memo, ev.name .. ": nothing came to the spot")
    end
    -- Hold the point (a pull may have dragged us off it).
    local walking = E:_routeWalkTo(point.wx, point.wy, radius, ev.name, ev.name)
    if walking then return "running", ev.name .. ": back to the spot" end
    return "running", ev.name .. ": waiting at the spot"
end

AA.EventQuest = EventQuest
return EventQuest
