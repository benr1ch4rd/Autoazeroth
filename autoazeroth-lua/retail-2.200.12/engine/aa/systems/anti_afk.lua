-- aa/systems/anti_afk.lua
-- Keeps the character from being logged out for inactivity.
--
-- FIRST FEATURE MIGRATED OUT OF the engine's UI INTO AA'S. Recoded from
-- aa/cmds/afk.lua in our conventions -- AA.Config for persistence, AA.Log for
-- output, C_Timer rather than AA.Engine.onTick, and unlocker selection through the
-- Host contract instead of reading AA.Engine.__unlocker. The behaviour is theirs;
-- only the plumbing is ours. Once this is confirmed working, the toggle can be
-- removed from the engine's own GUI.
--
-- Two details from their implementation are deliberately preserved, because
-- both are the point of the feature:
--
--   1. THE INTERVAL IS RANDOMISED, 45-120s (was 20-40s). A fixed heartbeat is a
--      machine-regular pattern and is the thing most worth not emitting. V1
--      used a fixed 35s; the engine's random(20, 40) costs nothing and removes it.
--
--   2. AFK-DETECTED KILL SWITCH. If the client ever flags us AFK, the anti-AFK
--      has already failed -- and continuing to bot while visibly flagged is the
--      single most conspicuous thing a bot can do. Their version disables the
--      rotation; ours stops the bot outright.
local Host, AA = ...

local AntiAFK = {
    name = "AntiAFK",
    _enabled = false,
    _nextPingAt = nil,
    _warnedNoPrimitive = false,
    _flaggedAfk = false,
}

-- Randomised, not fixed. See note 1 above.
local DELAY_MIN, DELAY_MAX = 45, 120

-- === THE CLIENT'S IDLE TIMER COUNTS HARDWARE INPUT, NOT BOT ACTIVITY ========
--
-- MEASURED 2026-11-20 (Sash, classic_beta, NilName): the owner's last key press
-- was 07:01:40; the bot walked a corpse run with Steering the whole time and at
-- 07:06:53 (5 min 13 s later) UnitIsAFK("player") read true and the kill switch
-- stopped the bot. Started again at 07:09:11, killed again at 07:09:13 with the
-- flag still up from before. Everything this module counted as "activity"
-- (Steering, speed > 0, dead) is invisible to the client's auto-AFK clock: a
-- MoveForwardStart through the unlocker is an API call, not a hardware action,
-- so the key tap below never reset that clock either, and `_busy` kept the tap
-- from going out at all while the bot moved. Unattended, the bot was flagged
-- about five minutes after the last human touch and then stopped for good.
--
-- The client's clock is reset by the unlocker's LastHardwareAction() -- the same
-- variable a real mouse move writes, and the only thing the server ever learns
-- about it is that no "/afk" was sent. It is called on the randomised cadence
-- whenever the bot is running, busy or not, and ONLY then (a stopped bot is a
-- person at the keyboard, or nobody, and either way not our business). The
-- visible tap stays for the idle case. Owner-visible decision, flagged in the
-- 2026-11-20 dev-loop report: the earlier comment here preferred the tap over
-- this write on the grounds that an idle audit could tell them apart; measured,
-- the tap did not prevent a single flag.
--
-- The kill switch keeps its meaning (flagged while running = stop) but gets a
-- grace: the server clears its AFK flag on the next movement it sees (measured
-- 2026-11-20: "AFK cleared" two seconds after each stop), so a flag that is
-- stale from before a Start, or one we are already clearing, must not stop the
-- bot within two seconds of starting it. The reset is sent at once; if the
-- flag is still up after AFK_GRACE_S the stop happens as before.
local AFK_GRACE_S = 8

local function resetIdleClock()
    local f = Host and Host.LastHardwareAction
    if type(f) ~= "function" then return false end
    local ok = pcall(f)
    return ok
end
AntiAFK._resetIdleClock = resetIdleClock   -- test seam (replaced by tests)
-- Only tap once the character has been genuinely idle this long: no movement,
-- combat, casting, or bot-driven walking. While it is doing anything, the
-- idle clock keeps resetting and anti-AFK stays out of the way.
local IDLE_S = 120
local TICK_SECONDS = 2

local function now()
    local ok, t = pcall(GetTime)
    return (ok and t) or 0
end

function AntiAFK:_scheduleNext()
    self._nextPingAt = now() + math.random(DELAY_MIN, DELAY_MAX)
end

-- Send the activity ping: a short REAL key tap, not a synthetic timestamp.
--
-- Writing LastHardwareAction / SetLastHardwareActionTime / ClearAFK clears the
-- idle timer with no input behind it, which is the one thing an idle audit can
-- tell apart from a person. A brief forward tap is real movement. Taps ALTERNATE
-- forward / backward, so the character steps off its spot and then back onto it
-- on the next ping instead of creeping away over hours. The back tap is held
-- longer, because backpedalling is slower than running (4.5 vs 7 yd/s), so the
-- two land on about the same ground.
--
-- Only when nothing else is steering the character; a busy tick leaves the ping
-- due and tries again on the next 2 s tick (see _tick), so a ping is delayed,
-- never dropped.
local TAP_MIN_S, TAP_MAX_S = 0.18, 0.45
local BACK_RATIO = 7.0 / 4.5

local function protectedCall(name, ...)
    -- `protected` lives on the ENGINE table (AA.Engine), not on the host AA this
    -- module is bound to (see aa/systems/copy_box.lua: an `AA.protected` read here
    -- is nil on every unlocker).
    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    local f = type(P) == "table" and P[name]
    if type(f) ~= "function" then return false end
    return pcall(f, ...)
end

-- true = something else owns the character, or a tap could do harm. An unreadable
-- state counts as busy (the default argument): a delayed ping costs nothing.
function AntiAFK:_busy()
    local SB = AA.SafeBool
    if type(SB) ~= "function" then return true end
    if SB(true, UnitAffectingCombat, "player") then return true end
    if SB(true, UnitIsDeadOrGhost, "player") then return true end
    if type(IsFlying) == "function" and SB(true, IsFlying) then return true end
    if type(IsFalling) == "function" and SB(true, IsFalling) then return true end
    if type(IsSwimming) == "function" and SB(true, IsSwimming) then return true end
    if type(UnitCastingInfo) == "function" and SB(true, function() return UnitCastingInfo("player") ~= nil end) then return true end
    if type(UnitChannelInfo) == "function" and SB(true, function() return UnitChannelInfo("player") ~= nil end) then return true end
    -- Moving at all (walking, mounted, knocked back, a pet-less drift...) is activity.
    if type(GetUnitSpeed) == "function" then
        local ok, sp = pcall(GetUnitSpeed, "player")
        if not ok or (issecretvalue and issecretvalue(sp)) or type(sp) ~= "number" or sp > 0 then return true end
    end
    local ST = AA.Steering
    if ST and ST.IsActive then
        local ok, v = pcall(ST.IsActive, ST)
        if not ok or v then return true end
    end
    local BM = AA.BotMove
    if BM and BM._active then return true end
    local CTM = AA.ClickToMove
    if CTM and CTM.Destination then
        local ok, d = pcall(CTM.Destination, CTM)
        if not ok or d then return true end
    end
    return false
end

-- Release a held tap key; safe to call when none is held.
function AntiAFK:_releaseTap()
    local key = self._tapKey
    if not key then return end
    self._tapKey, self._tapUntil = nil, nil
    protectedCall(key == "fwd" and "MoveForwardStop" or "MoveBackwardStop")
end

-- Returns true when a tap was started.
function AntiAFK:_ping()
    if self:_busy() then return false end
    local fwd = self._nextTapForward ~= false
    local hold = TAP_MIN_S + math.random() * (TAP_MAX_S - TAP_MIN_S)
    if fwd then
        self._lastFwdHold = hold
    else
        -- Come back the way we went: the forward hold scaled for the slower back
        -- speed, a few percent off so it is not an exact mirror.
        hold = (self._lastFwdHold or hold) * BACK_RATIO * (0.95 + math.random() * 0.10)
    end
    if not protectedCall(fwd and "MoveForwardStart" or "MoveBackwardStart") then
        if not self._warnedNoPrimitive then
            self._warnedNoPrimitive = true
            AA.Log:Warn("AntiAFK", "No movement primitive (AA.protected.MoveForwardStart), so anti-AFK cannot work here.")
        end
        return false
    end
    self._nextTapForward = not fwd
    self._tapKey = fwd and "fwd" or "back"
    self._tapUntil = now() + hold
    -- Our own tap is not "activity": do not let it restart the idle clock.
    self._ignoreUntil = self._tapUntil + 1.5
    if C_Timer and C_Timer.After then
        pcall(C_Timer.After, hold, function() AntiAFK:_releaseTap() end)
    end
    return true
end

-- Is the client flagging us AFK?
--
-- MEASURED on NilName: UnitIsAFK("player") returns a PLAIN boolean, not a
-- Secret Value, so it can be read directly. Still guarded, because a read that
-- starts returning a secret after a patch must degrade rather than throw --
-- and the polarity of that degradation is chosen deliberately below.
function AntiAFK:_isFlaggedAfk()
    if type(UnitIsAFK) ~= "function" then return false end
    -- Default FALSE on an unreadable value, not true. "Stop the bot" is the
    -- safer outcome in principle, but an unreadable read would then stop the
    -- bot on every tick forever, which breaks the feature outright rather than
    -- protecting anything. An unreadable value is reported instead, once.
    return AA.SafeBool(false, function() return UnitIsAFK("player") end)
end

-- THE USER'S SWITCH (owner, 2026-11-21: "we need to allow users to disable antiafk").
-- Its own key, not anti_afk.enabled: the battleground bot's toggle calls Disable,
-- which writes anti_afk.enabled = false, and a boot that read that key would turn
-- anti-AFK off for anyone who ever switched the BG bot off. Only the Settings
-- checkbox writes anti_afk.allowed. While it is off, Enable refuses -- so the BG
-- bot and the rotations that ask for anti-AFK at load cannot switch it back on.
function AntiAFK:Allowed()
    return AA.Config:Get("anti_afk.allowed", true) ~= false
end

function AntiAFK:SetAllowed(on)
    AA.Config:Set("anti_afk.allowed", on and true or false)
    if on then self:Enable() else self:Disable() end
end

function AntiAFK:Enable(silent)
    if not self:Allowed() then return end
    self._enabled = true
    self._flaggedAfk = false
    self._lastActive = nil
    self:_scheduleNext()
    AA.Config:Set("anti_afk.enabled", true)
    if not silent then AA.Log:Info("AntiAFK", "Enabled.") end
end

function AntiAFK:Disable(silent)
    self._enabled = false
    self._nextPingAt = nil
    AA.Config:Set("anti_afk.enabled", false)
    if not silent then AA.Log:Info("AntiAFK", "Disabled.") end
end

function AntiAFK:Toggle()
    if self._enabled then self:Disable() else self:Enable() end
    return self._enabled
end

function AntiAFK:IsEnabled() return self._enabled end

function AntiAFK:_tick()
    -- Backstop for the C_Timer release: never leave a tap key held.
    if self._tapKey and self._tapUntil and now() >= self._tapUntil then
        self:_releaseTap()
    end
    -- The AFK check runs only while anti-AFK is on: a user who switched it off
    -- has said the bot may go AFK, so no idle-clock resets or key taps then.
    if AA.running and self._enabled and self:_isFlaggedAfk() then
        local t = now()
        if not self._afkSeenAt then
            -- First sight of the flag: reset the client's idle clock at once and
            -- give the server's flag AFK_GRACE_S to clear on the bot's own
            -- movement (see the note above the constant).
            self._afkSeenAt = t
            self._sawEngineAfkDisable = true
            local reset = self._resetIdleClock()
            AA.Log:Info("AntiAFK", "AFK flag is up; idle clock %s, waiting %ds for it to clear before stopping.",
                reset and "reset" or "NOT resettable here", AFK_GRACE_S)
        elseif (t - self._afkSeenAt) >= AFK_GRACE_S then
            -- BREAK THE AFK, DO NOT STOP (owner, 2026-11-20: "if the player is AFK then the bot
            -- can just break the afk"). The kill switch below stopped the bot every time the
            -- client flagged it, which cancelled the corpse run's route and left the bot standing
            -- until a person pressed Start. Keep resetting the client's idle clock on every
            -- tick while the flag is up, and tap a key when nothing else is moving the
            -- character; log once per minute so it is visible. The bot keeps running.
            self._resetIdleClock()
            if not self._lastBreakLogAt or (t - self._lastBreakLogAt) >= 60 then
                self._lastBreakLogAt = t
                AA.Log:Warn("AntiAFK", "AFK flag still up after %.0fs; breaking it (idle clock reset), bot keeps running.",
                    t - self._afkSeenAt)
            end
            if not self._tapKey and not self:_busy() and (not self._nextBreakTapAt or t >= self._nextBreakTapAt) then
                self._nextBreakTapAt = t + 5 + math.random() * 5
                pcall(function() self:_ping() end)
            end
        end
        return
    end
    if self._afkSeenAt and not self._flaggedAfk then
        AA.Log:Info("AntiAFK", "AFK flag cleared after %.0fs; carrying on.", now() - self._afkSeenAt)
    end
    self._afkSeenAt = nil
    self._flaggedAfk = false

    -- === THE ENGINE'S OWN AFK KILL SWITCH HAS NO WAY BACK ================
    --
    -- Owner, 2026-08-06: "i loaded in the resto sham, it did not heal anyone
    -- in that arena LOL" / "it didnt even use a single rotation".
    --
    -- MEASURED, straight from the log:
    --
    --   21:48:41 [Engine] AFK detected. Rotation has been disabled.
    --   21:57:17 Arena started - enabling mana tracking
    --   21:58:23 Arena ended -- Skyfury 1 cast, Lightning Shield 1 cast
    --
    -- Flagged AFK NINE MINUTES before the arena, and the whole match was
    -- fought with the rotation switched off.
    --
    -- aa/ported/cmds/afk.lua does this, and only this:
    --
    --     if UnitIsAFK("player") then AA.enabled = false ... end
    --
    -- One way. Nothing anywhere sets it back when the flag clears, so a single
    -- AFK moment disables the rotation for the rest of the session. Confirmed
    -- live afterwards: AA.Engine.enabled = false while UnitIsAFK = false.
    --
    -- That file is byte-compared against its origin and must not be edited, so
    -- the missing half lives here. Restored ONLY on the AFK->not-AFK
    -- transition we ourselves observed, never unconditionally: a user who
    -- turned the rotation off deliberately would not thank us for switching it
    -- back on every two seconds.
    if self._sawEngineAfkDisable then
        self._sawEngineAfkDisable = false
        local LN = AA.Engine
        if type(LN) == "table" and LN.enabled == false then
            LN.enabled = true
            AA.Log:Info("AntiAFK",
                "AFK cleared, re-enabling the rotation the engine disabled.")
        end
    end

    -- Rotations write `AA.AntiAFK.enabled = true` at load (frost-actor.lua:7
    -- and a dozen others). This system's real flag is `_enabled`, so every one
    -- of those writes has been landing on an unrelated field and doing
    -- nothing. Honour the intent rather than editing fourteen bundles.
    if rawget(self, "enabled") == true and not self._enabled then
        self.enabled = nil
        if self:Allowed() then
            self:Enable(true)
            AA.Log:Info("AntiAFK", "Enabled by the loaded rotation.")
        end
    end

    if not self._enabled then return end
    local t = now()
    -- The client's own idle clock, while the bot runs (see the note above
    -- AFK_GRACE_S). Same randomised cadence as the tap, drawn separately.
    if AA.running then
        if not self._nextClockAt then
            self._nextClockAt = t + math.random(DELAY_MIN, DELAY_MAX)
        elseif t >= self._nextClockAt then
            self._nextClockAt = t + math.random(DELAY_MIN, DELAY_MAX)
            self._resetIdleClock()
        end
    else
        self._nextClockAt = nil
    end
    -- Idle clock: reset by anything busy (see _busy), except our own tap.
    if self._tapKey or (self._ignoreUntil and t < self._ignoreUntil) then
        -- own tap in flight: leave the clock alone
    elseif self:_busy() then
        self._lastActive = t
    end
    if not self._lastActive then self._lastActive = t end
    if t - self._lastActive < IDLE_S then return end
    if not self._nextPingAt then self:_scheduleNext(); return end
    if now() < self._nextPingAt then return end

    -- Busy (in combat, steering, casting...): leave the ping due and retry on the
    -- next tick. Rescheduled only once a tap actually went out.
    if self:_ping() then self:_scheduleNext() end
end

function AntiAFK:Init()
    -- ALWAYS ON. The toggle was removed (owner, 2026-08-10: "remove the anti-afk
    -- toggle ... just have antiafk enabled anyway by default"). With no control
    -- left to re-enable it, it is forced on rather than read from config -- a
    -- stored disable from before the toggle was removed is deliberately ignored,
    -- so nobody is stranded off with no way back on. Enable/Disable still exist
    -- for a power user via /run, but boot no longer consults the saved value.
    -- The toggle came back on 2026-11-21 as Settings > General "Anti-AFK"; it
    -- writes anti_afk.allowed (see Allowed), default on.
    if self:Allowed() then self:Enable(true) else self:Disable(true) end
    C_Timer.NewTicker(TICK_SECONDS, function()
        local ok, err = pcall(function() AntiAFK:_tick() end)
        if not ok then AA.Log:Error("AntiAFK", "Tick failed: %s", tostring(err)) end
    end)
end

AA.AntiAFK = AntiAFK
table.insert(AA.systems, AntiAFK)
return AntiAFK
