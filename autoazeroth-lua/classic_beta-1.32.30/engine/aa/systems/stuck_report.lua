-- aa/systems/stuck_report.lua -- being stuck is a state somebody is told about.
--
-- MEASURED 2026-10-10, reading the code rather than a log:
--   * "PATH_FAILED" had a listener (aa/systems/notifications.lua, the
--     "Navigation Stuck" Discord alert) and NO emitter anywhere in aa/;
--   * "Hearthstone if hard stuck" published an intent (aa/systems/state.lua)
--     that nothing acted on, off a flag (Steering._hardStuck) the next Follow
--     cleared;
--   * Steering counted its stucks in _stats.stucks and showed them nowhere.
-- So a character wedged against a fence failed the same move for an hour, and
-- the only record of it was the same Warn line a thousand times.
--
-- THIS MODULE PRESSES NO KEYS AND MAKES NO REQUESTS. It is TOLD how a move
-- ended -- Steering:_finish, the one place every move ends -- and it decides:
--
--   an EPISODE   one move that ended in a stuck-family reason ("stuck",
--                "blocked: ...", "same route from the same spot").
--                Kept in a ring of the last RING, counted for the session, and
--                said on "PATH_FAILED" at most once per NOTIFY_S per spot.
--   a STREAK     episodes in a row within SAME_YD of the first of them. An
--                arrival, or a failure further off than that, starts again.
--   TERMINAL     STREAK episodes of one streak inside WINDOW_S. Said ONCE --
--                one Warn, one notification that skips the rate limit -- and
--                then the owner's choice, nav.stuck_last_resort:
--                  "none"    (default) nothing more. It is counted and said.
--                  "stop"    the bot is stopped (AA.StopBot), with the reason.
--                  "hearth"  the hearthstone, once: out of combat, alive, not
--                            casting, cooldown reads 0, and not within
--                            HEARTH_LOCK_S of the last one. A read that does
--                            not come back is "not now, ask again" -- never a
--                            cast on a guess -- and after WAIT_S of that it
--                            falls back to "stop".
--
-- What it then DOES goes through `_env` (the bottom of this file): the reads
-- and the two actions, each one existing code -- AA.StopBot, AA.SetPaused,
-- AA.Actions:UseItem. That is what lets every rule here run offline
-- (tools/test_stuck_report.lua). The quest engine's own hearth step
-- (quest_engine.lua, "USING IT AGAIN CANCELS IT") is the model: use the item
-- ONCE, hold while the ten second cast runs, give up on a timer.
--
-- NOTHING IS DONE INSIDE Note(). It is called from inside Steering:_finish,
-- before the move's own callback: stopping the bot there would re-enter
-- _finish through Steering:Stop and the caller would hear "stopped" in place
-- of the reason it failed for. Note() only records; Tick() acts, from a short
-- ticker that exists only while something is pending.
local Host, AA = ...

local StuckReport = {}

StuckReport.RING = 20              -- episodes remembered
StuckReport.SAME_YD = 5            -- a failure this close to the streak's first is the same snag
StuckReport.STREAK = 3             -- failures in a row that make it terminal
StuckReport.WINDOW_S = 180         -- ...when they fall inside this long
StuckReport.NOTIFY_S = 600         -- one PATH_FAILED per spot per this long
StuckReport.NOTIFY_YD = 2          -- a "spot" for that purpose
StuckReport.NOTIFY_MAX = 64        -- spots remembered for it
StuckReport.HEARTH_LOCK_S = 900    -- at most one hearthstone per this long
StuckReport.WAIT_S = 30            -- how long "not now" is asked before stopping instead
StuckReport.CAST_S = 12            -- the hold for a ten second cast (quest_engine HEARTH_WAIT_SECS)
StuckReport.MOVED_YD = 30          -- further than this after the cast = it took us somewhere
StuckReport.TICK_S = 0.5

local MODES = { none = true, stop = true, hearth = true }
local KEY, OLD_KEY = "nav.stuck_last_resort", "nav.hearthstone_if_stuck"

local function now() return (GetTime and GetTime()) or 0 end

local function fresh(self)
    self._ring = {}
    self._count = 0
    self._streak, self._times, self._anchor = 0, {}, nil
    self._terminalDone = false
    self._notified = {}
    self._pending = nil
    self._lastHearthAt = nil
end
fresh(StuckReport)

function StuckReport.IsStuckFamily(reason)
    if type(reason) ~= "string" then return false end
    -- NOT "timeout": that is Steering's MAX_S (a leg still running after 120 s).
    -- A character that is not moving is ended as "stuck" within seconds, so a leg
    -- that reaches MAX_S was walking. Counted as stuck it made 139 of 259 reports
    -- on 2026-11-05/06 (137 had walked more than 15 yd), put false spots in the
    -- admin queue, and fed the hearthstone / stop last resort.
    return reason == "stuck"
        or reason == "same route from the same spot"
        or reason:find("^blocked") ~= nil
end

-- === THE OWNER'S CHOICE ==================================================
-- "none" | "stop" | "hearth". The old checkbox (nav.hearthstone_if_stuck) is
-- folded in here, ONCE: ticked and no choice made yet becomes "hearth", and the
-- old key is retired either way so a later "Do nothing" is never overwritten.
-- Done at the read, not at file load: this file loads before the character's
-- profile is the active one.
function StuckReport:Mode()
    local C = AA.Config
    if not (C and C.Get) then return "none" end
    local mode, old
    pcall(function() mode = C:Get(KEY, nil); old = C:Get(OLD_KEY, nil) end)
    if old ~= nil and C.Set then
        pcall(function()
            if mode == nil and old == true then
                mode = "hearth"
                C:Set(KEY, mode)
            end
            C:Set(OLD_KEY, nil)
        end)
    end
    if not MODES[mode] then return "none" end
    return mode
end

-- === WHAT HAPPENED =======================================================
local function resetStreak(self)
    self._streak, self._times, self._anchor = 0, {}, nil
    self._terminalDone = false
end

local function dropPending(self)
    local p = self._pending
    if not p then return end
    self._pending = nil
    if p.paused then pcall(self._env.pause, false) end
end

local function fire(reason, info)
    if AA.Events and AA.Events.Fire then
        pcall(function() AA.Events:Fire("PATH_FAILED", reason, info) end)
    end
end

local function info(ep)
    return { reason = ep.reason, x = ep.x, y = ep.y, z = ep.z, map = ep.map,
             zone = ep.zone, class = ep.class }
end

local AFTER = {
    none = "nothing is set to happen next (Settings > Navigation > Stuck Recovery)",
    stop = "stopping the bot",
    hearth = "using the hearthstone",
    pvp = "no last resort inside an arena, a battleground or a scenario",
}

function StuckReport:_terminal(ep, t)
    self._terminalDone = true
    local mode = self:Mode()
    local say = mode
    -- NOT IN AN ARENA OR A BATTLEGROUND. A gate that has not opened yet is
    -- three failed moves on one spot, and stopping the bot for it -- or
    -- reaching for a hearthstone that cannot be used there -- would be this
    -- module causing the loss. It is still counted and still said.
    if mode ~= "none" then
        local okP, pvp = pcall(self._env.pvp)
        if okP and pvp then mode, say = "none", "pvp" end
    end
    local n = self._streak
    AA.Log:Warn("StuckReport", "Stuck: %d failed moves at (%.0f, %.0f) in %s (%s); %s.",
        n, ep.x, ep.y, tostring(ep.zone or "?"), ep.reason, AFTER[say])
    local i = info(ep)
    i.terminal, i.count, i.action = true, n, mode
    fire(ep.reason, i)
    if mode == "none" then return end
    self._pending = { mode = mode, since = t, ep = ep, n = n }
    self:_arm()
end

-- One move has ended. `goal` is the destination it was for ({x,y,z} or nil),
-- `class` what AA.Blocked saw in the way (or nil). Returns the episode, or nil
-- when the reason is not a stuck.
function StuckReport:Note(reason, px, py, pz, map, goal, class)
    if not StuckReport.IsStuckFamily(reason) then return nil end
    local t = now()
    local zone
    pcall(function() zone = self._env.zone() end)
    local ep = { at = t, map = map, x = px, y = py, z = pz, reason = reason, class = class,
                 zone = zone, gx = goal and goal.x, gy = goal and goal.y, gz = goal and goal.z }
    local ring = self._ring
    ring[#ring + 1] = ep
    if #ring > StuckReport.RING then table.remove(ring, 1) end
    self._count = self._count + 1

    -- WHERE IS NOT KNOWN: the episode is counted and kept, and that is all. It
    -- cannot say we moved and it cannot say we did not, so it neither extends
    -- the streak nor ends it, and nothing is said about a spot it cannot name.
    if type(px) ~= "number" or type(py) ~= "number" then return ep end

    local a = self._anchor
    local same = false
    if a and a.map == map then
        local dx, dy = px - a.x, py - a.y
        same = (dx * dx + dy * dy) <= (StuckReport.SAME_YD * StuckReport.SAME_YD)
    end
    if same then
        self._streak = self._streak + 1
    else
        -- Somewhere else: whatever was pending was about the other place. (A
        -- cast under way is left alone -- see Arrived.)
        if not (self._pending and self._pending.phase == "casting") then dropPending(self) end
        resetStreak(self)
        self._streak, self._anchor = 1, { x = px, y = py, map = map }
    end
    local times = self._times
    times[#times + 1] = t
    while #times > StuckReport.STREAK do table.remove(times, 1) end

    -- SAID, once per spot per NOTIFY_S.
    local nk = string.format("%s:%d:%d", tostring(map),
        math.floor(px / StuckReport.NOTIFY_YD), math.floor(py / StuckReport.NOTIFY_YD))
    local seen = self._notified
    for k, at in pairs(seen) do
        if (t - at) >= StuckReport.NOTIFY_S then seen[k] = nil end
    end
    if seen[nk] == nil then
        local n = 0
        for _ in pairs(seen) do n = n + 1 end
        if n < StuckReport.NOTIFY_MAX then
            seen[nk] = t
            fire(reason, info(ep))
        end
    end

    if not self._terminalDone and #times >= StuckReport.STREAK
        and (t - times[1]) <= StuckReport.WINDOW_S then
        self:_terminal(ep, t)
    end
    return ep
end

-- A move that ARRIVED. We are not stuck.
function StuckReport:Arrived()
    local p = self._pending
    -- A cast under way is left to finish: it is why we are standing still.
    if p and p.phase ~= "casting" then dropPending(self) end
    resetStreak(self)
end

-- === THE LAST RESORT =====================================================
-- nil = go. Otherwise why not, for the log. EVERY nil read is a "why not".
function StuckReport:_hearthHeld(t)
    local e = self._env
    if self._lastHearthAt and (t - self._lastHearthAt) < StuckReport.HEARTH_LOCK_S then
        return ("the hearthstone was used %d s ago"):format(t - self._lastHearthAt)
    end
    local ok, v = pcall(e.inCombat)
    if not ok or v == nil then return "combat state unreadable" end
    if v then return "in combat" end
    ok, v = pcall(e.dead)
    if not ok or v == nil then return "alive state unreadable" end
    if v then return "dead" end
    ok, v = pcall(e.casting)
    if not ok or v == nil then return "casting state unreadable" end
    if v then return "already casting" end
    ok, v = pcall(e.cooldown)
    if not ok or type(v) ~= "number" then return "hearthstone cooldown unreadable" end
    if v > 0 then return ("hearthstone on cooldown, %d s"):format(v) end
    return nil
end

local function stopText(p, why)
    local ep = p.ep
    return ("stuck: %d failed moves at (%.0f, %.0f) in %s -- %s%s"):format(
        p.n or 0, ep.x or 0, ep.y or 0, tostring(ep.zone or "?"), tostring(ep.reason),
        why and ("; " .. why) or "")
end

-- Acts on what is pending. Returns what this call did -- "stop", "hearth",
-- "casting", "wait", "done" -- or nil when nothing is pending. Bounded: "stop"
-- is one call; "hearth" is at most WAIT_S of asking plus CAST_S of holding.
function StuckReport:Tick()
    local p = self._pending
    if not p then return nil end
    local t, e = now(), self._env

    if p.phase == "casting" then
        if (t - p.castAt) < StuckReport.CAST_S then return "casting" end
        dropPending(self)
        -- Did it take us anywhere? Unreadable = not known = no verdict.
        local moved
        pcall(function()
            local x, y = e.pos()
            if type(x) == "number" and type(y) == "number" and p.ep.x then
                moved = ((x - p.ep.x) ^ 2 + (y - p.ep.y) ^ 2) ^ 0.5
            end
        end)
        if moved ~= nil and moved < StuckReport.MOVED_YD then
            AA.Log:Warn("StuckReport", "The hearthstone did not take us anywhere (%.0f yd from "
                .. "where we were stuck), stopping the bot.", moved)
            pcall(e.stop, stopText(p, "the hearthstone did not work"))
            return "stop"
        end
        return "done"
    end

    if p.mode == "stop" then
        dropPending(self)
        pcall(e.stop, stopText(p))
        return "stop"
    end

    local why = self:_hearthHeld(t)
    if not why then
        -- PAUSED FIRST, and once. The cast is ten seconds and a single step
        -- cancels it; whatever was walking us into the wall is still asking.
        if not p.paused then p.paused = true; pcall(e.pause, true) end
        local ok, used = pcall(e.useHearth)
        if ok and used == true then
            p.phase, p.castAt = "casting", t
            self._lastHearthAt = t
            resetStreak(self)
            AA.Log:Info("StuckReport", "Hearthstone used, holding %d s for the cast.",
                StuckReport.CAST_S)
            return "hearth"
        end
        why = "the hearthstone could not be used just now"
    elseif p.paused then
        -- Not now (combat, most likely): let the bot look after itself.
        p.paused = false
        pcall(e.pause, false)
    end

    if (t - p.since) >= StuckReport.WAIT_S then
        dropPending(self)
        AA.Log:Warn("StuckReport", "The hearthstone could not be used for %d s (%s), "
            .. "stopping the bot instead.", StuckReport.WAIT_S, why)
        pcall(e.stop, stopText(p, "no hearthstone: " .. why))
        return "stop"
    end
    return "wait"
end

-- The ticker lives only while something is pending.
function StuckReport:_arm()
    if self._ticker or not (C_Timer and C_Timer.NewTicker) then return end
    local ticker
    ticker = C_Timer.NewTicker(StuckReport.TICK_S, function()
        pcall(StuckReport.Tick, StuckReport)
        if not StuckReport._pending then
            StuckReport._ticker = nil
            if ticker and ticker.Cancel then ticker:Cancel() end
        end
    end)
    self._ticker = ticker
end

-- === READING IT ==========================================================
-- aa/systems/state.lua's HEARTHSTONE state: a reason while the hearthstone is
-- the last resort in progress, nil otherwise.
function StuckReport:Intent()
    local p = self._pending
    if not (p and p.mode == "hearth") then return nil end
    return p.phase == "casting" and "hard stuck -- casting" or "hard stuck"
end

function StuckReport:Status()
    local ring = self._ring
    return { count = self._count, streak = self._streak, last = ring[#ring],
             pending = self._pending and self._pending.mode or nil }
end

-- Newest first.
function StuckReport:List()
    local out, ring = {}, self._ring
    for i = #ring, 1, -1 do out[#out + 1] = ring[i] end
    return out
end

-- The line Settings > Navigation > Stuck Recovery shows.
function StuckReport:Summary()
    local last = self._ring[#self._ring]
    if not last then return "Stucks this session: 0" end
    if type(last.x) ~= "number" or type(last.y) ~= "number" then
        return ("Stucks this session: %d (last: %s)"):format(self._count, tostring(last.reason))
    end
    return ("Stucks this session: %d (last: %s at %.0f, %.0f)"):format(
        self._count, tostring(last.reason), last.x, last.y)
end

function StuckReport:Reset() dropPending(self); fresh(self) end

-- === THE WORLD ===========================================================
-- Every read answers nil when it cannot be made: a nil is a question.
--
-- AA.SafeBool answers its DEFAULT for an unreadable value, so asking twice
-- with opposite defaults tells a real answer from no answer.
local function tri(fn, ...)
    if type(fn) ~= "function" or not AA.SafeBool then return nil end
    local a, b = AA.SafeBool(true, fn, ...), AA.SafeBool(false, fn, ...)
    if a ~= b then return nil end
    return a
end

StuckReport._env = {
    inCombat = function() return tri(UnitAffectingCombat, "player") end,
    dead = function() return tri(UnitIsDeadOrGhost, "player") end,
    casting = function()
        local A = AA.Actions
        if not (A and A.IsCasting) then return nil end
        return A:IsCasting() and true or false
    end,
    -- Seconds left on the hearthstone IN OUR BAGS; 0 = ready; nil = not known
    -- (no item found, no cooldown API, a value that would not launder).
    cooldown = function()
        local A = AA.Actions
        if not (A and A._FindItemInBags) then return nil end
        local bag, _, item = A:_FindItemInBags("Hearthstone")
        if not (bag and item and item.itemID) then return nil end
        local fn = GetItemCooldown
            or (C_Item and C_Item.GetItemCooldown)
            or (C_Container and C_Container.GetItemCooldown)
        if type(fn) ~= "function" or not AA.UnwrapNum then return nil end
        local start, duration = fn(item.itemID)
        start, duration = AA.UnwrapNum(start), AA.UnwrapNum(duration)
        if not (start and duration) then return nil end
        if start <= 0 or duration <= 0 then return 0 end
        local left = start + duration - now()
        if left < 0 then left = 0 end
        return left
    end,
    useHearth = function()
        local A = AA.Actions
        if not (A and A.UseItem) then return false end
        return A:UseItem("Hearthstone") == true
    end,
    stop = function(why)
        if AA.StopBot then AA.StopBot(why) else AA.running = false end
    end,
    -- Only ever undo OUR pause: an owner who paused the bot themselves, or
    -- stopped it in the meantime, has already said what they want.
    pause = function(on)
        if not AA.SetPaused then return end
        if on then
            if AA.running and not AA.paused then
                AA.SetPaused(true)
                StuckReport._pausedByUs = true
            end
            return
        end
        local ours = StuckReport._pausedByUs
        StuckReport._pausedByUs = nil
        if ours and AA.paused then AA.SetPaused(false) end
    end,
    -- In an arena or a battleground? Either witness says yes; neither = no.
    pvp = function()
        local AN = AA.ArenaNav
        if AN and AN.IsAvailable and AN:IsAvailable() then return true end
        if not IsInInstance then return false end
        local _, kind = IsInInstance()
        if AA.Unwrap then kind = AA.Unwrap(kind) end
        -- A scenario too (Island Expeditions, delves): the hearthstone walks
        -- out of the run. Measured 2026-10-25: 3 failed moves at a Crestfall
        -- wall -> "using the hearthstone" -> the character left the island.
        return kind == "arena" or kind == "pvp" or kind == "scenario"
    end,
    zone = function()
        local z
        if GetSubZoneText then z = GetSubZoneText() end
        if AA.Unwrap then z = AA.Unwrap(z) end
        if type(z) ~= "string" or z == "" then
            z = GetZoneText and GetZoneText() or nil
            if AA.Unwrap then z = AA.Unwrap(z) end
        end
        if type(z) ~= "string" or z == "" then return nil end
        return z
    end,
    pos = function()
        if not ObjectPosition then return nil end
        return Host.ObjectPosition("player")
    end,
}

AA.StuckReport = StuckReport
return StuckReport
