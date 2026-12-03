-- aa/systems/kill_credit.lua -- did WE do this to it?
--
-- Owner: "autoloot should only work for things WE kill".
--
-- The looting system had no way to answer that. Its ownership setting
-- (only_own_mobs) was applied to SKINNING only, and its own comment admitted
-- the gap: "We have no pulled-list of our own yet, so the nearest honest
-- equivalent is 'we can loot it'". Tap ownership is not the same question --
-- a corpse can be lootable by us without us having touched it (a group
-- member's kill, a tagged mob that reset, a gift from a passing player) and
-- the bot would happily walk over and open it.
--
-- === HOW ================================================================
--
-- The combat log already tells us everything needed: every swing, spell and
-- dot tick carries a source and a destination. Anything we (or our pet) dealt
-- damage to is ours. Nothing else is.
--
-- === WHERE THE EVENTS COME FROM =========================================
--
-- The CLASSIC-NATIVE log (aa/classic/combatlog.lua) is preferred, with the
-- vendored engine's dispatcher kept as the retail fallback. Identical shape to
-- aa/systems/combat_auras.lua:_Subscribe, deliberately -- two files doing the
-- same job two different ways is how one of them silently stops.
--
-- This file used to carry the opposite claim, and it was WRONG:
--
--     "Subscribed through the ENGINE's combat log frame rather than
--      registering COMBAT_LOG_EVENT_UNFILTERED here -- that event is protected
--      against tainted callers and the registration is refused outright:
--      ADDON_ACTION_FORBIDDEN ... 'Frame:RegisterEvent()'"
--
-- The measurement behind it was real; the conclusion was not. The call that was
-- refused was a RAW frame:RegisterEvent. Routed through the unlocker
-- (Unlock(frame.RegisterEvent, frame, "COMBAT_LOG_EVENT_UNFILTERED")) it
-- registers fine -- see aa/classic/combatlog.lua for the full measurement, and
-- note that a failed raw call is a question about the call, not a fact about
-- the client.
--
-- WHAT DID NOT CHANGE, AND MUST NOT: everything below the subscription. The
-- handler, the offensive-subevent test, the DEBUFF gate on aura claims, the
-- self-claim refusal, CLAIM_LIFE, IsOurs and IsReady are untouched. This file
-- gates LOOTING through looting.lua's only_own_mobs, and IsReady() is what lets
-- that gate fail OPEN when the tracker is not up -- so a change here that
-- looked harmless could either stop all looting or claim every corpse in the
-- zone, and neither would show up in a log.
--
-- Both paths deliver the SAME callback shape, fn(eventInfo, subevent), and the
-- native log fills its eventInfo table with the same 1-based payload indices
-- (4 srcGUID, 8 dstGUID, 15 auraType), so onCombatLog reads identically from
-- either. Only ONE is ever subscribed: _Subscribe returns on the first that
-- takes, because two subscriptions would double every claim -- harmless for a
-- set, but it would hide a dead path behind a working one.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function secretunwrap(...)
    local f = (AA and AA.Native and AA.Native.secretunwrap) or (AA and AA.Host and AA.Host.secretunwrap)
    return f(...)
end
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local KillCredit = {
    _ours = {},      -- [destGUID] = last time we damaged it
}

-- A GUID read can be SECRET, and a secret cannot be used as a table key -- it
-- poisons the table permanently. Launder before storing or looking up.
local function clean(v)
    if issecretvalue and issecretvalue(v) then return secretunwrap(v) end
    return v
end

local function guidOf(unit)
    local g
    pcall(function() g = clean(UnitGUID(unit)) end)
    return type(g) == "string" and g or nil
end

-- How long a claim lasts. Long enough to walk to a corpse and loot it, short
-- enough that a session of grinding does not grow a table entry per mob
-- forever. Corpses despawn well inside this.
local CLAIM_LIFE = 600

local EVENT_INFO_SRC_GUID  = 4
local EVENT_INFO_DEST_GUID = 8

-- WHAT COUNTS AS "OURS". Damage and swings we landed, and misses -- a parry or
-- a dodge still means we attacked it, and a mob that dodged our opener and was
-- then finished by our dot is unambiguously ours.
--
-- Healing and buffs are deliberately NOT here: they have a source and a
-- destination like anything else, and counting them would claim every friendly
-- unit we ever touched.
local function isOffensive(ev)
    if type(ev) ~= "string" then return false end
    if ev:find("DAMAGE", 1, true) then return true end
    if ev:find("MISSED", 1, true) then return true end
    if ev == "SPELL_AURA_APPLIED" or ev == "SPELL_AURA_REFRESH" then
        -- Only useful as a claim when it is a debuff, which the aura type in
        -- field 15 states outright.
        return true
    end
    return false
end

local function onCombatLog(eventInfo, subevent)
    if type(eventInfo) ~= "table" then return end
    local ev = clean(subevent) or clean(eventInfo[2])
    if not isOffensive(ev) then return end

    local srcGUID = clean(eventInfo[EVENT_INFO_SRC_GUID])
    local dstGUID = clean(eventInfo[EVENT_INFO_DEST_GUID])
    if type(dstGUID) ~= "string" or type(srcGUID) ~= "string" then return end

    -- A debuff claim only counts when it is actually harmful.
    if ev == "SPELL_AURA_APPLIED" or ev == "SPELL_AURA_REFRESH" then
        local auraType = clean(eventInfo[15])
        if auraType ~= "DEBUFF" then return end
    end

    if srcGUID ~= KillCredit._playerGUID and srcGUID ~= KillCredit._petGUID then
        return
    end
    -- Never claim ourselves: our own dots and self-damage are not loot.
    if dstGUID == KillCredit._playerGUID then return end

    KillCredit._ours[dstGUID] = GetTime()
end

-- === SUBSCRIPTION =======================================================
local subscribed = false
function KillCredit:_Subscribe()
    if subscribed then return true end

    -- === PREFERRED: THE CLASSIC-NATIVE LOG ==============================
    --
    -- IsRunning() is tested, not just presence. The module exists on retail
    -- too (it is simply inert there) and its frame can fail to register, and
    -- subscribing to a log that never fires would record no claims at all --
    -- which reads exactly like a player who has killed nothing.
    local CL = AA.ClassicCombatLog
    if CL and CL.IsRunning and CL:IsRunning() and CL.Subscribe then
        local okNative = pcall(function()
            CL:Subscribe(function(eventInfo, subevent)
                pcall(onCombatLog, eventInfo, subevent)
            end)
        end)
        if okNative then
            subscribed = true
            if AA.Log then
                AA.Log:Debug("KillCredit", "subscribed to the classic-native combat log")
            end
            return true
        end
    end

    -- === FALLBACK: THE VENDORED ENGINE DISPATCHER =======================
    --
    -- Retail, and any Classic session where the native registration was
    -- refused. Unchanged from what shipped.
    local E = AA.Engine
    local add = E and (E.addEventCallback or E.onEvent)
    if type(add) ~= "function" then return false end
    local ok = pcall(add, function(eventInfo, subevent)
        pcall(onCombatLog, eventInfo, subevent)
    end)
    if ok then
        subscribed = true
        if AA.Log then
            AA.Log:Debug("KillCredit", "subscribed to the engine combat log")
        end
    end
    return subscribed
end

-- Same reason as CombatAuras:IsSubscribed -- see the note there. It matters
-- more here: looting.lua asks IsReady() and fails OPEN when the tracker is not
-- up, so an unsubscribed KillCredit is invisible in behaviour. Without this
-- there is no way to tell "ownership is being enforced" from "ownership was
-- quietly abandoned and everything is being looted".
function KillCredit:IsSubscribed() return subscribed end

-- Same shape, same reason as aa/systems/combat_auras.lua -- read the long note
-- there. In one line: the engine loads LAZILY, so a 40-try deadline expired on
-- a healthy install at the character screen, logged an error for nothing, and
-- then never subscribed when the engine actually came up.
--
-- The consequence here was worse than untracked dots. With no claims recorded
-- IsOurs answers false for everything, and looting.lua's only_own_mobs gate
-- (default ON since 2026-09-21) would have stopped looting outright -- except
-- that gate fails OPEN on an unready tracker precisely for this case. So the
-- error was loud, the effect was invisible, and the cause was impatience.
if not KillCredit:_Subscribe() then
    local tries = 0
    local function retry()
        if KillCredit:_Subscribe() then return end

        local host = AA.EngineHost
        if host and host.OnReady then
            host:OnReady(function()
                if not KillCredit:_Subscribe() and AA.Log then
                    AA.Log:Error("KillCredit", "could not subscribe to the combat log, so kill ownership is unknown and loot "
                        .. "ownership cannot be enforced.")
                end
            end)
            return
        end

        tries = tries + 1
        if tries > 40 then
            if AA.Log then
                AA.Log:Error("KillCredit", "could not subscribe to the combat log, so kill ownership is unknown and loot "
                    .. "ownership cannot be enforced.")
            end
            return
        end
        if C_Timer and C_Timer.After then C_Timer.After(0.5, retry) end
    end
    if C_Timer and C_Timer.After then C_Timer.After(0.5, retry) end
end

local idFrame = CreateFrame("Frame")
idFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
idFrame:RegisterEvent("UNIT_PET")
idFrame:SetScript("OnEvent", function()
    KillCredit._playerGUID = guidOf("player")
    KillCredit._petGUID = guidOf("pet")
end)
KillCredit._playerGUID = guidOf("player")
KillCredit._petGUID = guidOf("pet")

-- === THE QUESTION =======================================================

-- Did we damage this thing? Returns false when we have no record.
function KillCredit:IsOurs(guid)
    if type(guid) ~= "string" then return false end
    local t = self._ours[guid]
    if not t then return false end
    if GetTime() - t > CLAIM_LIFE then
        self._ours[guid] = nil
        return false
    end
    return true
end

-- Is the tracker in a position to answer at all? Callers use this to decide
-- whether a `false` from IsOurs is MEANINGFUL or merely uninformed -- refusing
-- to loot everything because a subscription failed would be worse than looting
-- a stranger's corpse.
function KillCredit:IsReady()
    return subscribed == true
end

function KillCredit:Count()
    local n = 0
    for _ in pairs(self._ours) do n = n + 1 end
    return n
end

-- Prune on a slow timer; the table is small but a long grind should not keep
-- every corpse of the session.
local nextPrune = 0
local pruneFrame = CreateFrame("Frame")
pruneFrame:SetScript("OnUpdate", function()
    local now = GetTime()
    if now < nextPrune then return end
    nextPrune = now + 60
    for guid, t in pairs(KillCredit._ours) do
        if now - t > CLAIM_LIFE then KillCredit._ours[guid] = nil end
    end
end)

AA.KillCredit = KillCredit
return KillCredit
