-- aa/systems/rotation_trace.lua -- a rotation sitting idle in a fight says why.
--
-- Spell.lua already words every refusal for AA.debug.spell. Nothing kept those
-- words, so when a rotation stood still they were gone. Note() keeps the latest
-- one; Tick() says it once the bot has been enabled, in combat, on an enemy and
-- not casting for IDLE_S.
--
-- Same switch as Classic.Trace, Settings > Combat > "Rotation debug": on it
-- reaches chat, off it reaches the log file and the in-game viewer.
--
-- A read that does not come back is "do not know", so it says nothing. Tick runs
-- inside the engine tick, so nothing here may throw into it.
local Host, AA = ...

local RotationTrace = {}

RotationTrace.IDLE_S = 2.0      -- longer than a GCD, so a normal gap never reports
RotationTrace.EVERY_S = 3.0     -- one line per this long while it lasts
RotationTrace.REASON_S = 5.0    -- a refusal older than this explains nothing now

function RotationTrace:Reset()
    self._reason = nil
    self._reasonAt = nil
    self._idleSince = nil
    self._saidAt = nil
end

function RotationTrace:Note(msg)
    if type(msg) ~= "string" then return end
    self._reason = msg
    self._reasonAt = self._env.now()
end

function RotationTrace:OnCast()
    self._idleSince = nil
    self._saidAt = nil
end

function RotationTrace:_why(state, now)
    if state.paused then return "paused" end
    if self._reasonAt and (now - self._reasonAt) <= self.REASON_S then
        return self._reason
    end
    -- NO REFUSAL WAS RECORDED: say WHY nothing was attempted, from the live
    -- state (owner, 2026-11-09, a hunter's pet fighting: "Idle 20s: no spell
    -- attempted" gave nothing to go on). A read that fails says the old words.
    local d = self._env.diagnose and self._env.diagnose(state)
    if type(d) == "string" and d ~= "" then return "no spell attempted: " .. d end
    return "no spell attempted"
end

function RotationTrace:_step()
    local now = self._env.now()
    local state = self._env.read()
    if not state then return end

    -- state.petCombat: only the pet is fighting (the player is not flagged yet) and
    -- we hold no enemy target -- that is an idle worth naming too.
    local fighting = state.combat or state.petCombat
    if not (state.enabled and fighting and (state.target or state.petCombat)) or state.casting then
        self:OnCast()
        return
    end

    self._idleSince = self._idleSince or now
    local idle = now - self._idleSince
    if idle < self.IDLE_S then return end
    if self._saidAt and (now - self._saidAt) < self.EVERY_S then return end

    self._saidAt = now
    self._env.say(state.debugOn, string.format("Idle %.1fs in combat: %s",
        idle, self:_why(state, now)))
end

function RotationTrace:Tick()
    pcall(self._step, self)
end

RotationTrace._env = {
    now = function() return (GetTime and GetTime()) or 0 end,

    read = function()
        local E = AA.Engine
        local target = E and E.target
        local player = E and E.player
        if not (target and player) then return nil end
        -- Runs every engine tick: a bot switched off pays for nothing below.
        if not E.enabled then return { enabled = false } end
        return {
            enabled = true,
            paused = E.pause > GetTime(),
            combat = player.combat == true,
            petCombat = AA.SafeBool(false, UnitAffectingCombat, "pet"),
            target = (target.exists and target.enemy) and true or false,
            -- A secret name still answers truthiness. Unreadable reads as casting,
            -- which says nothing rather than reporting an idle that may be false.
            casting = AA.SafeBool(true, function()
                return (UnitCastingInfo("player") or UnitChannelInfo("player")) and true or false
            end),
            debugOn = AA.Config:Get("combat.rotation_debug", false) and true or false,
        }
    end,

    -- One short reason from the live state, or nil. Every read is a question: an
    -- unreadable value names nothing rather than a wrong thing.
    diagnose = function(state)
        local E = AA.Engine
        local C = AA.Classic
        local t = E and E.target
        local out
        pcall(function()
            if not (t and t.exists) then out = "target nil (nothing selected)"; return end
            if not t.enemy then out = "target is not hostile (friendly or unattackable)"; return end
            if t.dead then out = "target is dead"; return end
            if AA.combatHold then out = "hold: combatHold"; return end
            if C and C.Fleeing and C.Fleeing() then out = "hold: retreat or pull hold-fire"; return end
            if C and C.TameRefused and C.TameRefused("target") then out = "hold: tame target"; return end
            if C and C.LosBlocked and C.LosBlocked("target") then out = "target out of line of sight"; return end
            local d = t.distance
            -- The shot dead zone is a HUNTER's (issue #80 printed it for a paladin in melee).
            -- An unreadable class keeps the old wording.
            local cls
            pcall(function() local _, c = UnitClass("player"); cls = c end)
            if type(d) == "number" and d < 8 and type(cls) == "string" and cls ~= "HUNTER" then
                out = string.format("target in melee (%.0f yd), nothing castable", d)
                return
            end
            if type(d) == "number" and d < 8 then
                local Kt = AA.Kiting or E.Kiting
                local stepping = false
                if Kt and Kt.WillStep then pcall(function() stepping = Kt:WillStep() == true end) end
                if not stepping then
                    out = string.format("dead zone (%.0f yd, shots need 8+), no backpedal step available, melee path did nothing", d)
                    return
                end
            end
            if type(d) == "number" and d < 999 and d > 40 then
                out = string.format("target out of range (%.0f yd)", d); return
            end
        end)
        return out
    end,

    say = function(on, text)
        local L = AA.Log
        if not (L and L.Info and L.Debug) then return end
        if on then L:Info("Rotation", "%s", text) else L:Debug("Rotation", "%s", text) end
    end,
}

RotationTrace:Reset()

AA.RotationTrace = RotationTrace
if AA.Engine then AA.Engine.RotationTrace = RotationTrace end

if CreateFrame then
    local frame = CreateFrame("Frame")
    frame:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
    frame:SetScript("OnEvent", function() RotationTrace:OnCast() end)
end
