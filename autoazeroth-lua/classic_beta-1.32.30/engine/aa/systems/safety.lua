-- aa/systems/safety.lua
-- AUTO-STOP CONDITIONS: limits and goals that stop the bot on their own.
--
-- Owner 2026-08-16, asking for a Settings -> Safety tab: "stop at arena rating
-- X, Stop at level X, Stop after Item(s) X, that kind of shit".
--
-- Two families, and the distinction matters for how they read:
--   LIMITS -- runtime, deaths. "Something is going wrong, or has gone on too
--             long." A long unbroken session is one of the clearer botting
--             signals, and a death loop is both wasteful and very visible.
--   GOALS  -- rating, level, items. "The thing you set it running for is done."
--             Stopping on success is the point; leaving it grinding past the
--             goal is pure downside.
--
-- === THE STOP PATH IS NOT OPTIONAL ======================================
--
-- aa/systems/anti_afk.lua states the rule and it applies here verbatim: EVERY
-- path that clears AA.running MUST also stop the script and halt the movers.
-- Clearing the flag alone gates the rotation, but a SCRIPT is not gated on
-- anything -- it drives movement from its own hooks and only stops when told,
-- and a mover already handed a destination outlives its OnStop. Skipping either
-- leaves the character walking around with the bot believing it is stopped.
-- The four pre-existing paths are main_window's STOP and Logout,
-- bootstrap's SESSION_EXPIRED, and anti_afk's kill switch. This is the fifth.
--
-- Every condition is OFF at its default (0 / disabled) so this file changes
-- nothing until the owner sets a threshold.
local Host, AA = ...

local Safety = { name = "Safety" }

local CFG = "safety."
local TICK_SECONDS = 5     -- none of these need finer resolution than this
local CLOSE_DELAY = 3      -- s for the webhook to leave before the game closes
local CLOSE_COMBAT_WAIT = 60   -- s a fight may hold the close back

local function cfgNum(key, default)
    local v = AA.Config and AA.Config:Get(CFG .. key, default)
    v = tonumber(v)
    if not v then return default end
    return v
end

-- === THE STOP =============================================================

function Safety:Stop(reason)
    if not AA.running then return end
    AA.Log:Warn("Safety", "Stopping: %s", tostring(reason))

    -- This function WAS the reference implementation of the stop sequence --
    -- script first (it keeps acting if left alone), then the movers (they
    -- outlive the script's own stop), then the flags. It is now one call:
    -- aa/core/halt.lua:AA.StopBot is that same sequence, lifted out so the six
    -- stop paths cannot drift apart again. The order is unchanged.
    AA.StopBot("safety: " .. tostring(reason))

    -- Tell the owner out-of-game if they have a webhook configured. This is
    -- exactly the case notifications exist for -- the bot stopping itself while
    -- nobody is watching is only useful if somebody finds out.
    -- SendRaw, not Send: Send(eventType, ...) gates on a per-event
    -- notifications.on_<eventType> flag that does not exist for this, so it
    -- would silently never fire. SendRaw is the ad-hoc path and only needs a
    -- webhook to be configured.
    pcall(function()
        if AA.Notifications and AA.Notifications.SendRaw then
            AA.Notifications:SendRaw("Bot stopped (safety)", tostring(reason), nil)
        end
    end)
end

-- === CLOSING THE GAME =====================================================
--
-- The runtime limit exists because a long unbroken session is a botting signal,
-- and a character left standing logged in is still that session. So this limit
-- closes the client. A tester asked for it: stopping or logging out left WoW
-- open. The other limits and goals keep the client open, on purpose.
--
-- ForceQuit, because Quit counts down for 20 s outside a rest area and is what
-- is left only if a build has no ForceQuit. Never tested live: the test is the
-- client closing. tools/test_safety_close_game.lua runs it against a counter.
function Safety:_closeGame()
    if self._closing then return end
    self._closing = true
    AA.Log:Warn("Safety", "closing the game")
    pcall(function() AA.Config:Save() end)

    local startedAt = GetTime()
    local ticker
    ticker = C_Timer.NewTicker(1, function()
        local waited = GetTime() - startedAt
        if waited < CLOSE_DELAY then return end
        local fighting = AA.SafeBool(true, UnitAffectingCombat, "player")
        if fighting and waited < CLOSE_COMBAT_WAIT then return end
        ticker:Cancel()
        local fn = Host.ForceQuit or Host.Quit
        if type(fn) ~= "function" then return end
        local H = AA.Host
        if not (H and type(H.Unlock) == "function") then return end
        pcall(H.Unlock, fn)
    end)
end

-- === WHAT A STOP DOES NEXT (owner-approved 2026-11-23) ====================
--
-- safety.on_stop picks it:
--   "stop"   -- stop only. The DEFAULT, and exactly what this file did before:
--               the runtime limit still closes the game, everything else stops.
--   "logout" -- stop, wait out of combat, dismount, Hearthstone (6948), wait for
--               the cast and the loading screen, then log out and stay out.
--   "relog"  -- the same, then log back in after safety.relog_after_min minutes
--               and start the bot again with the same script.
-- No Hearthstone, or one on cooldown, or a dead character: log out in place.
--
-- "relog" is the swap glue (aa/scripts/task-manager/glue/aa_swap.lua) entering
-- THIS character, held back by the request's notBefore until the break is over,
-- plus a resume record (AA.TaskHandoff.BeginRelog) that _resumeAfterRelog reads
-- on the next login. It needs the swap glue installed (Task Manager, "Install
-- swap glue") and a glue new enough to honour notBefore (AA_SWAP_NOTBEFORE);
-- without either it logs out and stays out, and says why. A GOAL (level,
-- rating) would fire again the moment the bot restarted, so a goal never
-- relogs: it logs out and stays out.
--
-- Logout goes through AA.Host.Unlock with the Logout function reference --
-- the same Nn path _closeGame uses. No Unlock: refused, never called plainly.
--
-- Client reads and actions are on Safety.io so tools/test_safety_exit.lua drives
-- the whole sequence with fakes. They borrow FlaggedResponse's reads (loaded
-- later; resolved at call time).
Safety.MODES = { stop = true, logout = true, relog = true }
Safety.cfg = {
    HEARTH_ITEM = 6948,
    COMBAT_WAIT_S = 180,      -- a fight this long abandons the exit (the bot stays stopped)
    DISMOUNT_TRIES = 3,
    HEARTH_START_S = 3,       -- no cast seen this long after the use = it did not start
    HEARTH_CAST_S = 15,       -- longest a cast may read as running
    HEARTH_LAND_S = 20,       -- after the cast, how long to wait for the jump to show
    HEARTH_TRIES = 2,
    HEARTH_JUMP_YD = 200,
    HEARTH_LANDED_CD = 60,    -- a cooldown this long means the cast completed
    LOGOUT_WAIT_S = 35,       -- still in the world this long after Logout = it was cancelled
    LOGOUT_TRIES = 2,
    RELOG_MIN = 5, RELOG_MAX = 120, RELOG_DEFAULT = 30,
    RELOG_JITTER_S = 90,
    RESUME_FIRST_S = 15,      -- s after load before the resume is first looked for
    RESUME_POLL_S = 5,
    RESUME_MAX_S = 180,       -- give up starting after this long (rotation / script never came)
}

local function frio(name, ...)
    local FR = AA.FlaggedResponse
    local f = FR and FR.io and FR.io[name]
    if type(f) ~= "function" then return nil end
    return f(...)
end

local io = {}
Safety.io = io
function io.inCombat() return frio("inCombat") end          -- true / false / nil (unreadable)
function io.pos() return frio("pos") end
function io.moving() return frio("moving") end
function io.stopMove() return frio("stopMove") end
function io.casting() return frio("casting") end
function io.hearthCount() return frio("hearthCount") end
function io.hearthCd() return frio("hearthCd") end
function io.useItem(id) return frio("useItem", id) end
function io.dead() return AA.SafeBool(false, UnitIsDeadOrGhost, "player") end
function io.mounted()
    local m = false
    pcall(function() m = AA.IsMounted and AA.IsMounted() and true or false end)
    return m
end
function io.dismount() pcall(function() AA.Actions:Dismount() end) end
function io.now() return GetTime() end
function io.epoch() return time() end
function io.rand(lo, hi) return lo + math.random() * (hi - lo) end
function io.logout()
    local H = AA.Host
    local fn = Host and Host.Logout
    if not (H and type(H.Unlock) == "function") then return false, "no Unlock" end
    if type(fn) ~= "function" then return false, "no Logout" end
    local ok = pcall(H.Unlock, fn)
    return ok, ok and nil or "the Logout call threw"
end
function io.handoff() return AA.TaskHandoff end
function io.scriptSlug()
    local SM = AA.ScriptManager
    return SM and SM._active and SM._active.slug or nil
end
function io.rotationLoaded() return (AA.EngineBridge and AA.EngineBridge._rotation) and true or false end
function io.notify(title, msg)
    pcall(function()
        if AA.Notifications and AA.Notifications.SendRaw then AA.Notifications:SendRaw(title, msg, nil) end
    end)
end
function io.ticker(secs, fn) return C_Timer.NewTicker(secs, fn) end
function io.after(secs, fn) return C_Timer.After(secs, fn) end

function Safety:Mode()
    local m = AA.Config and AA.Config:Get(CFG .. "on_stop", "stop")
    return Safety.MODES[m] and m or "stop"
end

function Safety:RelogMinutes()
    local C = self.cfg
    local n = cfgNum("relog_after_min", C.RELOG_DEFAULT)
    return math.max(C.RELOG_MIN, math.min(C.RELOG_MAX, math.floor(n + 0.5)))
end

-- Begin the exit. `kind` "limit" | "goal". -> the mode actually run.
function Safety:BeginExit(mode, reason, kind, slug, hadRotation)
    if self._exit then return self._exit.mode end
    if mode == "relog" and kind == "goal" then
        AA.Log:Info("Safety", "a goal was reached: logging out and staying out (a relog would only stop again)")
        mode = "logout"
    end
    local t = io.now()
    self._exit = { mode = mode, reason = reason, phase = "settle", since = t, combatFor = 0,
                   lastT = t, slug = slug, hadRotation = hadRotation, tries = 0,
                   dismounts = 0, logouts = 0 }
    AA.Log:Warn("Safety", "after the stop: %s", mode == "relog"
        and ("hearth, log out, back in after " .. self:RelogMinutes() .. " min") or "hearth and log out")
    if not self._exitTicker then
        self._exitTicker = io.ticker(1, function() pcall(function() Safety:_exitTick() end) end)
    end
    return mode
end

function Safety:_endExit(why, failed)
    local e = self._exit
    self._exit = nil
    if self._exitTicker then pcall(function() self._exitTicker:Cancel() end); self._exitTicker = nil end
    if not e then return end
    if e.requested then
        local H = io.handoff()
        if H and H.CancelRelog then pcall(H.CancelRelog, why) end
    end
    if failed then
        AA.Log:Warn("Safety", "log out abandoned: %s -- the bot stays stopped", tostring(why))
        io.notify("Safety: logout abandoned", tostring(why) .. " -- the bot is stopped, still logged in.")
    else
        AA.Log:Info("Safety", "exit cancelled: %s", tostring(why))
    end
end

-- Write the relog request + resume record. -> ok, why
function Safety:_requestRelog(e)
    local H = io.handoff()
    if not (H and H.BeginRelog and H.GlueInstalled) then return false, "AA.TaskHandoff unavailable" end
    if H.UpdateGlue then pcall(H.UpdateGlue, AA.ROOT .. "aa/scripts/task-manager/glue/") end
    if not H.GlueInstalled() then
        return false, "the swap glue is not installed (Task Manager: 'Install swap glue')"
    end
    if not (H.GlueSupportsDelay and H.GlueSupportsDelay()) then
        return false, "the installed swap glue is too old to wait before logging back in"
    end
    local C = self.cfg
    local notBefore = math.floor(io.epoch() + self:RelogMinutes() * 60 + io.rand(0, C.RELOG_JITTER_S))
    return H.BeginRelog(notBefore, { script = e.slug, rotation = e.hadRotation, reason = e.reason })
end

-- Has the Hearthstone visibly landed? (a jump, or the long cooldown it leaves)
local function landed(e, C)
    local px, py = io.pos()
    local moved = (px and e.fromX) and ((px - e.fromX) ^ 2 + (py - e.fromY) ^ 2) ^ 0.5 or 0
    local cd = io.hearthCd()
    return moved > C.HEARTH_JUMP_YD or (cd ~= nil and cd > C.HEARTH_LANDED_CD)
end

function Safety:_exitTick()
    local e = self._exit
    if not e then return end
    local C, t = self.cfg, io.now()
    if AA.running then return self:_endExit("the bot was started again") end

    -- A fight (or an unreadable combat flag) holds everything before the logout
    -- call, and a fight during the cast sends it back to the start.
    if e.phase ~= "loggingOut" then
        local fighting = io.inCombat()
        if fighting ~= false then
            e.combatFor = e.combatFor + (t - e.lastT)
            e.lastT = t
            if e.combatFor >= C.COMBAT_WAIT_S then
                return self:_endExit(("still in combat after %d s"):format(C.COMBAT_WAIT_S), true)
            end
            if e.phase == "cast" then e.phase = "settle" end
            return
        end
    end
    e.lastT = t

    if e.phase == "settle" then
        if io.dead() then e.phase = "logout"; e.why = "dead"; return end
        if io.mounted() and e.dismounts < C.DISMOUNT_TRIES then
            e.dismounts = e.dismounts + 1
            io.dismount()
            return
        end
        if io.moving() then io.stopMove(); return end
        e.phase = "hearth"
    end

    if e.phase == "hearth" then
        local n, cd = io.hearthCount(), io.hearthCd()
        if n == 0 then e.phase, e.why = "logout", "no Hearthstone in the bags"
        elseif cd and cd > 0 then e.phase, e.why = "logout", "the Hearthstone is on cooldown"
        elseif e.tries >= C.HEARTH_TRIES then e.phase, e.why = "logout", "the Hearthstone did not land"
        else
            local used, why = io.useItem(C.HEARTH_ITEM)
            if used == false then
                e.phase, e.why = "logout", "the Hearthstone use was refused (" .. tostring(why) .. ")"
            else
                e.tries = e.tries + 1
                e.phase, e.castAt, e.saw, e.gone = "cast", t, nil, nil
                e.fromX, e.fromY = io.pos()
                return
            end
        end
        AA.Log:Info("Safety", "logging out in place: %s", tostring(e.why))
    end

    if e.phase == "cast" then
        if landed(e, C) then e.phase = "logout"; e.why = "hearthed"
        else
            local busy = io.casting()
            if busy then e.saw = true; e.gone = nil
                if (t - e.castAt) < C.HEARTH_CAST_S + C.HEARTH_START_S then return end
            elseif not e.saw then
                if (t - e.castAt) < C.HEARTH_START_S then return end
            else
                e.gone = e.gone or t
                if (t - e.gone) < C.HEARTH_LAND_S then return end
            end
            e.phase = "hearth"   -- did not start / did not land: try again, then log out in place
            return
        end
    end

    if e.phase == "logout" then
        if e.mode == "relog" and not e.requested then
            local ok, why = self:_requestRelog(e)
            if ok then e.requested = true
            else
                AA.Log:Warn("Safety", "cannot log back in later (%s): logging out and staying out", tostring(why))
                io.notify("Safety: no relog", tostring(why) .. " -- logging out and staying out.")
                e.mode = "logout"
            end
        end
        local ok, why = io.logout()
        if not ok then return self:_endExit("the logout was refused: " .. tostring(why), true) end
        e.logouts = e.logouts + 1
        e.phase, e.logoutAt = "loggingOut", t
        AA.Log:Warn("Safety", "logging out (%s)", tostring(e.why or "hearthed"))
        return
    end

    if e.phase == "loggingOut" then
        -- Still ticking = still in the world: the countdown was cancelled
        -- (combat, movement) or the call did nothing.
        if (t - e.logoutAt) < C.LOGOUT_WAIT_S then return end
        if e.logouts >= C.LOGOUT_TRIES then
            return self:_endExit(("still in the world %d s after %d logout calls"):format(C.LOGOUT_WAIT_S, e.logouts), true)
        end
        e.phase, e.combatFor = "settle", 0
    end
end

-- === RESUME AFTER A RELOG ================================================
-- On the login the glue made: load the script the exit saved, wait for the
-- rotation if one was loaded then, and START. Bounded; anything missing
-- leaves the bot stopped and says so. The record is consumed first, so a
-- /reload never starts the bot a second time.
function Safety:_resumeAfterRelog()
    local H = io.handoff()
    if not (H and H.PendingRelogForMe) then return end
    local rec = H.PendingRelogForMe()
    if not rec then
        -- the character's name can read nil this early
        self._resumeLooks = (self._resumeLooks or 0) + 1
        if not (H.MyName and H.MyName()) and self._resumeLooks < 12 then
            io.after(self.cfg.RESUME_POLL_S, function() pcall(function() Safety:_resumeAfterRelog() end) end)
        end
        return
    end
    H.ConsumeRelog()
    AA.Log:Info("Safety", "logged back in after a safety break: resuming %s", tostring(rec.script or "the bot"))
    local C, startedAt = self.cfg, io.now()
    local ticker, loads, lastErr = nil, 0, nil
    local function giveUp(why)
        if ticker then ticker:Cancel() end
        AA.Log:Warn("Safety", "not resuming after the relog: %s", why)
        io.notify("Safety: not resumed", why)
    end
    ticker = io.ticker(C.RESUME_POLL_S, function()
        pcall(function()
            if AA.running then ticker:Cancel(); return end   -- someone already started it
            local waited = io.now() - startedAt
            if AA.Auth and AA.Auth.IsAuthenticated and not AA.Auth:IsAuthenticated() then
                if waited > C.RESUME_MAX_S then giveUp("not signed in to AutoAzeroth") end
                return
            end
            local SM = AA.ScriptManager
            if rec.script and io.scriptSlug() ~= rec.script then
                local ok, err = false, "no ScriptManager"
                loads = loads + 1
                if SM and loads <= 3 then ok, err = SM:Load(rec.script) end
                if not ok then
                    lastErr = err or lastErr
                    if loads >= 3 or waited > C.RESUME_MAX_S then
                        giveUp("could not load " .. tostring(rec.script) .. ": " .. tostring(lastErr))
                    end
                    return
                end
            end
            if rec.rotation and not io.rotationLoaded() then
                if waited > C.RESUME_MAX_S then giveUp("the rotation did not load (star it to auto-load)") end
                return
            end
            ticker:Cancel()
            AA.StartBot()
            io.notify("Bot resumed (safety)", "logged back in after the break and started again")
        end)
    end)
end

-- === CONDITIONS ===========================================================
-- Each returns a reason string when it should stop, or nil.

-- LIMIT: wall-clock minutes since START. AA._startTime is set by the START
-- button and cleared by every stop path, so "running for N minutes" is exactly
-- what it measures.
function Safety:_checkRuntime()
    local maxMin = cfgNum("max_runtime_min", 0)
    if maxMin <= 0 then return nil end
    local t0 = AA._startTime
    if not t0 then return nil end
    local mins = ((GetTime and GetTime() or 0) - t0) / 60
    if mins < maxMin then return nil end
    return string.format("session runtime %.0f min reached the %d min limit", mins, maxMin)
end

-- LIMIT: deaths this session. Counted here rather than read from Stats because
-- Stats has no death counter -- PLAYER_DEAD is the honest source and it is one
-- event.
function Safety:_checkDeaths()
    local maxD = cfgNum("max_deaths", 0)
    if maxD <= 0 then return nil end
    local n = self._deaths or 0
    if n < maxD then return nil end
    return string.format("%d deaths this session reached the limit of %d", n, maxD)
end

-- GOAL: stop once ANY rated bracket reaches the target. Uses the same
-- GetPersonalRatedInfo read the arena script's ratingSummary uses, laundered --
-- it can return a SECRET under engine taint, so the comparison happens inside
-- the pcall.
local RATED_BRACKETS = { 1, 2, 3, 4, 7 }   -- 2v2, 3v3, 5v5/RBG, RBG, solo shuffle

function Safety:_checkRating()
    local target = cfgNum("stop_rating", 0)
    if target <= 0 then return nil end
    local hit, at = false, 0
    pcall(function()
        for _, b in ipairs(RATED_BRACKETS) do
            local r = AA.UnwrapNum and AA.UnwrapNum(GetPersonalRatedInfo(b))
            r = tonumber(r) or 0
            if r >= target and r > 0 then hit, at = true, r; return end
        end
    end)
    if not hit then return nil end
    return string.format("arena rating %d reached the target of %d", at, target)
end

-- GOAL: stop at a character level.
function Safety:_checkLevel()
    local target = cfgNum("stop_level", 0)
    if target <= 0 then return nil end
    local lvl = 0
    pcall(function() lvl = tonumber(AA.UnwrapNum and AA.UnwrapNum(UnitLevel("player"))) or 0 end)
    if lvl < target or lvl <= 0 then return nil end
    return string.format("character level %d reached the target of %d", lvl, target)
end

-- GOAL: stop after N items looted this session. AA.Stats already counts these
-- from CHAT_MSG_LOOT, so this reads its number rather than keeping a second one
-- that could disagree.
function Safety:_checkItems()
    local target = cfgNum("stop_items", 0)
    if target <= 0 then return nil end
    local n = 0
    pcall(function() n = tonumber(AA.Stats and AA.Stats._itemsLooted) or 0 end)
    if n < target then return nil end
    return string.format("%d items looted reached the target of %d", n, target)
end

-- === TICK =================================================================

function Safety:_tick()
    if not AA.running then return end
    local checks = {
        self._checkRuntime, self._checkDeaths,
        self._checkRating,  self._checkLevel, self._checkItems,
    }
    for i = 1, #checks do
        local ok, reason = pcall(checks[i], self)
        if ok and reason then
            -- What to resume with is read BEFORE the stop clears anything.
            local mode = self:Mode()
            local slug, hadRot
            if mode == "relog" then
                pcall(function() slug, hadRot = io.scriptSlug(), io.rotationLoaded() end)
            end
            self:Stop(reason)
            if mode ~= "stop" then
                local kind = (checks[i] == self._checkRuntime or checks[i] == self._checkDeaths) and "limit" or "goal"
                self:BeginExit(mode, reason, kind, slug, hadRot)
            elseif checks[i] == self._checkRuntime then
                self:_closeGame()
            end
            return
        end
    end
end

-- === INIT =================================================================

function Safety:Init()
    if self._init then return end
    self._init = true
    self._deaths = 0

    -- PLAYER_DEAD is the death counter's only source. Deliberately NOT reset on
    -- stop/start: "deaths this session" means since the client loaded, which is
    -- what makes a death-loop limit meaningful -- resetting it on every restart
    -- would let a loop restart forever.
    local f = CreateFrame("Frame")
    f:RegisterEvent("PLAYER_DEAD")
    f:SetScript("OnEvent", function()
        Safety._deaths = (Safety._deaths or 0) + 1
        if AA.running then
            AA.Log:Debug("Safety", "death %d this session", Safety._deaths)
        end
    end)
    self._frame = f

    self._ticker = C_Timer.NewTicker(TICK_SECONDS, function()
        pcall(function() Safety:_tick() end)
    end)
    -- A relog this module asked for lands here on the next login.
    pcall(function()
        io.after(self.cfg.RESUME_FIRST_S, function() pcall(function() Safety:_resumeAfterRelog() end) end)
    end)
    AA.Log:Debug("Safety", "auto-stop conditions armed (all default OFF)")
end

function Safety:DeathCount() return self._deaths or 0 end

AA.Safety = Safety
return Safety
