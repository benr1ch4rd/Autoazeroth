-- aa/systems/combat_auras.lua -- aura tracking that survives combat.
--
-- === WHY THIS EXISTS ====================================================
--
-- MEASURED on Classic Beta 1.60.1.69913, 32142 engine ticks sampled:
--
--     out of combat   30329 reads permitted,     0 refused
--     in combat           0 reads permitted,  1813 refused
--
--     GetAuraDataByIndex(): Auras cannot be accessed when secret while
--     tainted by '*** ForceTaint_Strong ***'
--
-- The correlation with COMBAT is total. Every C_UnitAuras path -- by index, by
-- spell id, by name -- is refused for as long as the fight lasts, which is
-- precisely when a rotation needs to know whether its dot is up.
--
-- The visible symptom was a Warlock that cast nothing but Immolate: the first
-- entry in a priority list re-applied forever, because "my dot is missing" and
-- "I am not allowed to look" were the same answer, and the Cast returned before
-- Corruption or Shadow Bolt were ever reached. One unreadable aura at the top
-- of a priority list starves everything below it.
--
-- === WHY THE COMBAT LOG ================================================
--
-- COMBAT_LOG_EVENT_UNFILTERED is not an aura read. It is an event stream, it is
-- not secret, and it keeps firing throughout combat -- so it answers the one
-- question the aura APIs refuse. It is also EXACT for our own dots: the server
-- says the moment one lands, is refreshed, is dispelled or falls off.
--
-- What it does NOT carry is DURATION, so that is learned out of combat (where
-- reads are permitted) and cached per spell id. Until a duration is known, a
-- tracked aura reports present-but-unknown rather than guessing.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function secretunwrap(...)
    local f = (AA and AA.Native and AA.Native.secretunwrap) or Host.secretunwrap
    return f(...)
end
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or Host.issecretvalue
    if f then return f(...) end
    return false
end

local CombatAuras = {
    _byGuid   = {},   -- [destGUID] = { [spellId] = { applied = t, stacks = n } }
    _dur      = {},   -- [spellId] = seconds, exact, learned from the client
    -- [spellId] = longest lifetime ever OBSERVED between applied and removed.
    -- Separate from _dur because it is an estimate: always <= the truth, and
    -- only consulted when the exact figure is unavailable.
    _durObserved = {},
    -- [spellId] = true for auras the client reports with duration 0, meaning
    -- they do not expire. Held apart from _dur because "no duration" and
    -- "lasts forever" are opposite answers that a single table would conflate.
    _permanent = {},
    _lastSeen = {},   -- [destGUID] = t, for pruning
}

-- A GUID read can be SECRET, and a secret cannot be used as a table key -- it
-- poisons the whole table permanently. Launder every one before it is stored
-- or looked up.
local function clean(v)
    if issecretvalue and issecretvalue(v) then return secretunwrap(v) end
    return v
end

local function guidOf(unit)
    local g
    pcall(function() g = clean(UnitGUID(unit)) end)
    return type(g) == "string" and g or nil
end

-- STALE ENTRIES ARE WORSE THAN MISSING ONES. Without a known duration, a dot
-- whose SPELL_AURA_REMOVED we missed would read as up forever and never be
-- re-applied. Nothing at levelling range outlasts this.
local MAX_TRACKED_LIFE = 120

local function entryFor(guid, spellId, create)
    if not guid or type(spellId) ~= "number" then return nil end
    local t = CombatAuras._byGuid[guid]
    if not t then
        if not create then return nil end
        t = {}
        CombatAuras._byGuid[guid] = t
    end
    local e = t[spellId]
    if not e and create then
        e = {}
        t[spellId] = e
    end
    return e
end

function CombatAuras:_Apply(guid, spellId, stacks, auraType)
    local e = entryFor(guid, spellId, true)
    if not e then return end
    e.applied = GetTime()
    e.stacks = stacks or 1
    -- Recorded because the combat log states it for free and nothing else on
    -- this client will tell us in combat: a caller that needs "is this a
    -- debuff" would otherwise have to make an aura read, which is refused.
    if type(auraType) == "string" then e.harmful = (auraType == "DEBUFF") end
    self._lastSeen[guid] = e.applied
end

-- `observed` means the COMBAT LOG told us it was removed, as opposed to this
-- module concluding it had expired. Only the former teaches us anything;
-- learning from our own expiry guess would be circular.
function CombatAuras:_Remove(guid, spellId, observed)
    local t = self._byGuid[guid]
    local e = t and t[spellId]

    -- === LEARNING A DURATION WITH NO API AT ALL =========================
    --
    -- The interval between SPELL_AURA_APPLIED and SPELL_AURA_REMOVED IS the
    -- duration. That matters because the client will not tell us: every
    -- C_UnitAuras path is refused for the whole of combat, and a dot on a
    -- hostile target is almost never readable out of it -- so a dot's duration
    -- was previously unknowable and Remains fell back to UNKNOWN_REMAINS
    -- forever. Without a duration there is no pandemic refresh: the dot has to
    -- fall off completely before it can be re-applied, losing uptime on every
    -- single cast.
    --
    -- MAXIMUM OBSERVED, never the mean or the latest. An aura can be removed
    -- EARLY -- dispelled, the mob died, we refreshed it -- but it can never
    -- last LONGER than its duration. So the maximum converges on the truth
    -- from below and can never over-estimate, and over-estimating is the
    -- dangerous direction: it would report a dot as still up after it had
    -- fallen off, which is the "cannot tell" inversion this module exists to
    -- avoid.
    if observed and e and e.applied then
        local lived = GetTime() - e.applied
        if lived > 1 and lived < MAX_TRACKED_LIFE then
            local best = self._durObserved[spellId]
            if not best or lived > best then
                self._durObserved[spellId] = lived
            end
        end
    end

    if t then t[spellId] = nil end
end

function CombatAuras:_Died(guid)
    if guid then
        self._byGuid[guid] = nil
        self._lastSeen[guid] = nil
    end
end

-- === THE EVENT STREAM ===================================================
local APPLY = {
    SPELL_AURA_APPLIED = true,
    SPELL_AURA_REFRESH = true,
    SPELL_AURA_APPLIED_DOSE = true,
}
local REMOVE = {
    SPELL_AURA_REMOVED = true,
    SPELL_AURA_BROKEN = true,
    SPELL_AURA_BROKEN_SPELL = true,
}

-- === SUBSCRIBING WITHOUT REGISTERING ====================================
--
-- COMBAT_LOG_EVENT_UNFILTERED cannot be registered from here. MEASURED:
--
--     ADDON_ACTION_FORBIDDEN: AddOn '*** ForceTaint_Strong ***' tried to call
--     the protected function 'Frame:RegisterEvent()'
--     ...combat_auras.lua:109: in main chunk
--
-- Ordinary events register fine from this same context (engine_settings.lua
-- does it for PLAYER_REGEN_ENABLED), so it is the combat log specifically that
-- is protected against tainted callers.
--
-- The engine already owns a registered combat log frame
-- (aa/ported/utils/combatlog.lua:441) and hands out subscriptions to it:
-- addEventCallback with NO event name appends to AA.EventCallbacks, dispatched
-- as callback(eventInfo, subevent, sourceUnit, destUnit). Subscribing costs
-- nothing and registers nothing.
-- FIELD 15 IS auraType, NOT amount.
--
-- The layout after the spell prefix is:
--     12 spellId   13 spellName   14 spellSchool   15 auraType   16 amount
--
-- An earlier cut read 15 as `amount`, which is the string "BUFF" or "DEBUFF" --
-- so the `type(amount) == "number"` guard below never passed and every aura was
-- recorded at 1 stack forever. SPELL_AURA_APPLIED_DOSE, whose entire purpose is
-- to report the new stack count, updated nothing.
--
-- Corroborated by aa/systems/kill_credit.lua:84, which reads 15 and compares it
-- against "DEBUFF" to decide whether an aura application is hostile.
local EVENT_INFO_SRC_GUID  = 4
local EVENT_INFO_DEST_GUID = 8
local EVENT_INFO_SPELL_ID  = 12
local EVENT_INFO_AURA_TYPE = 15
local EVENT_INFO_AMOUNT    = 16

local function onCombatLog(eventInfo, subevent)
    if type(eventInfo) ~= "table" then return end
    local ev = clean(subevent) or clean(eventInfo[2])
    local srcGUID = clean(eventInfo[EVENT_INFO_SRC_GUID])
    local dstGUID = clean(eventInfo[EVENT_INFO_DEST_GUID])
    local spellId = clean(eventInfo[EVENT_INFO_SPELL_ID])
    local auraType = clean(eventInfo[EVENT_INFO_AURA_TYPE])
    local amount  = clean(eventInfo[EVENT_INFO_AMOUNT])
    if type(ev) ~= "string" or type(dstGUID) ~= "string" then return end

    if ev == "UNIT_DIED" or ev == "UNIT_DESTROYED" then
        CombatAuras:_Died(dstGUID)
        return
    end
    if type(spellId) ~= "number" then return end

    -- WHOSE AURA IS IT? Only auras WE applied, plus anything on the player, are
    -- worth the memory: a rotation asks about its own dots and its own buffs,
    -- and tracking every mob in range would grow without bound.
    local me = CombatAuras._playerGUID
    local mine = (srcGUID == me) or (srcGUID == CombatAuras._petGUID)
    local onMe = (dstGUID == me)
    if not (mine or onMe) then return end

    if APPLY[ev] then
        -- A DOSE event carries the NEW stack count; a plain application does
        -- not and is one stack. Keeping the previous count on a refresh matters:
        -- SPELL_AURA_REFRESH re-arms the timer without restating the stacks, so
        -- resetting to 1 there would silently drop a built-up stack count.
        local stacks
        if type(amount) == "number" and amount > 0 then
            stacks = amount
        elseif ev == "SPELL_AURA_REFRESH" then
            local prev = entryFor(dstGUID, spellId, false)
            stacks = prev and prev.stacks or 1
        else
            stacks = 1
        end
        CombatAuras:_Apply(dstGUID, spellId, stacks, auraType)
    elseif ev == "SPELL_AURA_REMOVED_DOSE" then
        -- One stack fewer: the event's amount is the new count. The timer is
        -- untouched, and an aura we never saw land is not invented.
        local prev = entryFor(dstGUID, spellId, false)
        if prev and type(amount) == "number" and amount > 0 then
            prev.stacks = amount
        end
    elseif REMOVE[ev] then
        CombatAuras:_Remove(dstGUID, spellId, true)
    end
end

-- The engine may not be up yet when this host module loads, so the
-- subscription retries rather than being silently skipped -- a miss here is
-- invisible and would leave every dot untracked for the whole session.
-- THE NATIVE LOG FIRST (aa/classic/combatlog.lua), the vendored dispatcher as
-- the fallback.
--
-- The header above still describes the vendored route as the only one available,
-- because registering COMBAT_LOG_EVENT_UNFILTERED from here raised
-- ADDON_ACTION_FORBIDDEN. That measurement was real and THE CONCLUSION DRAWN
-- FROM IT WAS WRONG: the call that failed was a RAW one. Through the unlocker --
-- Unlock(frame.RegisterEvent, frame, event), exactly what the vendored engine
-- does -- a frame created here registers fine. Measured 2026-09-22, and the two
-- streams were then counted side by side over 25 seconds:
--
--     native=257  vendored=257  delta=0, same last subevent
--
-- so this is a like-for-like swap, not a downgrade. The fallback stays because
-- the native log is Classic-only by design; on retail the vendored dispatcher is
-- still the right and only source.
local subscribed = false
function CombatAuras:_Subscribe()
    if subscribed then return true end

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
                AA.Log:Debug("CombatAuras", "subscribed to the classic-native combat log")
            end
            return true
        end
    end

    local E = AA.Engine
    local add = E and (E.addEventCallback or E.onEvent)
    if type(add) ~= "function" then return false end
    local ok = pcall(add, function(eventInfo, subevent)
        pcall(onCombatLog, eventInfo, subevent)
    end)
    if ok then
        subscribed = true
        if AA.Log then
            AA.Log:Debug("CombatAuras", "subscribed to the engine combat log")
        end
    end
    return subscribed
end

-- Answerable from outside, because "is it subscribed?" was NOT answerable while
-- this bug was being diagnosed: `subscribed` is a file-local, the engine's
-- EventCallbacks table mixes our callbacks in with ~20 of its own, and counting
-- them cannot tell whose is whose. The only evidence available was an error
-- message that had already scrolled away. One accessor ends that.
function CombatAuras:IsSubscribed() return subscribed end

-- === WAIT FOR THE ENGINE, DO NOT RACE IT ================================
--
-- This used to poll 40 times at 0.5s and then give up. The engine loads
-- LAZILY -- on bot start, first rotation, first quest tick -- so on a healthy
-- install that deadline expires while the user is still at the character
-- screen, and the error below fired for nothing. Worse, the retry loop was
-- then FINISHED: when the engine did come up, nothing re-subscribed and dots
-- went untracked for the whole session. Owner saw both this and KillCredit's
-- twin at login (2026-09-22).
--
-- AA.EngineHost:OnReady is the event instead of the deadline. It cannot be
-- taken at file scope: load_engine.lua req()s this module at line 219 and
-- aa/core/engine_host.lua at 332, so AA.EngineHost does not exist yet. The
-- first timer tick runs after load_engine has finished, which is why the hook
-- is claimed from inside the tick and the timer then stops.
--
-- If the engine never loads, nothing is logged -- correctly. That is not a
-- failure, it is a bot that was never started.
if not CombatAuras:_Subscribe() then
    local tries = 0
    local function retry()
        if CombatAuras:_Subscribe() then return end

        local host = AA.EngineHost
        if host and host.OnReady then
            host:OnReady(function()
                if not CombatAuras:_Subscribe() and AA.Log then
                    AA.Log:Error("CombatAuras", "could not subscribe to the combat "
                        .. "log, so dots and buffs will be untracked in combat.")
                end
            end)
            return
        end

        -- No host yet (or a build without OnReady): keep the old bounded poll
        -- as the fallback so this cannot hang on forever doing nothing.
        tries = tries + 1
        if tries > 40 then
            if AA.Log then
                AA.Log:Error("CombatAuras", "could not subscribe to the combat "
                    .. "log, so dots and buffs will be untracked in combat.")
            end
            return
        end
        if C_Timer and C_Timer.After then C_Timer.After(0.5, retry) end
    end
    if C_Timer and C_Timer.After then C_Timer.After(0.5, retry) end
end

-- GUIDs are cached rather than read per event: this handler runs for every
-- combat log line in range, and a laundered UnitGUID on each would be the most
-- expensive thing in the fight.
local idFrame = CreateFrame("Frame")
idFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
idFrame:RegisterEvent("UNIT_PET")
idFrame:SetScript("OnEvent", function()
    CombatAuras._playerGUID = guidOf("player")
    CombatAuras._petGUID = guidOf("pet")
end)
CombatAuras._playerGUID = guidOf("player")
CombatAuras._petGUID = guidOf("pet")

-- === LEARNING DURATIONS =================================================
--
-- Out of combat the real APIs answer, so that is when a duration is recorded.
-- Called opportunistically from Remains; nothing polls.
function CombatAuras:_LearnDuration(unit, spellId)
    if self._dur[spellId] then return self._dur[spellId] end

    -- === THE CLIENT'S OWN TABLE ANSWERS THIS, SO ASK IT FIRST ===========
    --
    -- aa/data/<flavour>/spell_data.lua is generated from the DB2 extract for
    -- this exact build (tools/gen_spell_data_flavour.py). It needs no API, is
    -- not refused in combat, and is not an estimate -- so it outranks both the
    -- live read below and anything observed from the combat log.
    --
    -- THIS IS THE DOUBLE-CAST FIX. Durations used to be learned from the
    -- interval between SPELL_AURA_APPLIED and SPELL_AURA_REMOVED, and
    -- SPELL_AURA_REMOVED fires when the TARGET DIES exactly as it does on
    -- expiry. On a levelling character the mob dies in seconds, so the maximum
    -- observed lifetime never rose: measured 2026-09-21, Corruption learned
    -- 1.2s against a real 12s, Bane of Agony 2.3s against 24s. Every dot then
    -- read as expiring about a second after it landed and the rotation
    -- re-applied it on nearly every tick.
    --
    -- -1 means PERMANENT in that table. It is a flag, not a duration, and
    -- feeding it to the arithmetic below would make the aura read as expired
    -- one tick after it landed -- the very bug this block fixes.
    local SD = AA.SpellData
    if SD and SD.Duration then
        local d = SD.Duration(spellId)
        if type(d) == "number" then
            if d > 0 then
                self._dur[spellId] = d
                return d
            elseif d < 0 then
                self._permanent[spellId] = true
                return nil
            end
        end
    end

    -- A GUID-only question has no unit to ask the client about.
    if unit == nil then return nil end
    if UnitAffectingCombat("player") then return nil end
    local d
    pcall(function()
        local C = C_UnitAuras
        if not C then return end
        -- === THROUGH Unlock, BECAUSE A BARE AURA READ IS REFUSED ======
        --
        -- On this client a bare aura read THROWS:
        --
        --   C_UnitAuras.GetUnitAuraBySpellID(...)
        --     "Auras cannot be accessed when secret while tainted by
        --      '*** ForceTaint_Strong ***'"
        --
        -- The enclosing pcall swallowed it, so this branch -- which exists
        -- precisely to give the exact answer the combat log cannot -- had never
        -- once returned a number. Every dot therefore read as absent and was
        -- re-applied, two to four times per mob, measured live 2026-09-29.
        --
        -- MEASURED the same second, same character, through the agent bridge:
        --
        --   C_UnitAuras.GetUnitAuraBySpellID(...)          -> THROWS
        --   Unlock(C_UnitAuras.GetUnitAuraBySpellID, ...)  -> name=Well Fed
        --                                 id=1249520 dur=900 exp=650973.084
        --
        -- The same distinction this file already records for RegisterEvent --
        -- "the call that failed was a RAW one" -- and it holds for the aura API
        -- for the same reason.
        --
        -- NO Unlock, NO READ: falling back to the bare call would only restore
        -- the silent throw, and the combat-log reconstruction is the honest
        -- answer when the unlocker is not there.
        local U = Host.Unlock
        local a
        if U then
            if unit == "player" and C.GetPlayerAuraBySpellID then
                a = U(C.GetPlayerAuraBySpellID, spellId)
            end
            if not a and C.GetUnitAuraBySpellID then
                a = U(C.GetUnitAuraBySpellID, unit, spellId)
            end
        end
        if type(a) == "table" then
            local dur = clean(a.duration)
            if type(dur) == "number" then
                if dur > 0 then
                    d = dur
                else
                    -- Present, and the client says it has no duration. That is
                    -- a POSITIVE fact, not a failed read, and recording it is
                    -- what stops the staleness cap binning a permanent aura.
                    self._permanent[spellId] = true
                end
            end
        end
    end)
    if d then self._dur[spellId] = d end
    return d
end

-- === EXACT DURATIONS FROM THE CLIENT, OUT OF COMBAT =====================
--
-- MEASURED signatures (they take an auraInstanceID, NOT a spellId -- passing a
-- spell id throws "bad argument #1"):
--
--     C_UnitAuras.GetUnitAuraInstanceIDs(unit, filter) -> { instanceID, ... }
--     C_UnitAuras.GetAuraBaseDuration(unit, instanceID) -> seconds
--     C_UnitAuras.GetAuraDataByAuraInstanceID(unit, instanceID) -> AuraData
--
-- Verified against Arcane Intellect (instance 9): base duration 3600, matching
-- its aura data exactly. A permanent aura answers -0.001, hence the > 0 test.
--
-- ONLY THE PLAYER, and only out of combat: enumeration is what produces the
-- instance ids, and enumeration is refused the moment a fight starts. So this
-- seeds buff durations (Demon Skin and friends) and can do nothing for a dot on
-- a hostile target -- that is what the observed-lifetime learning above is for.
function CombatAuras:LearnFromClient()
    if UnitAffectingCombat("player") then return 0 end
    local C = C_UnitAuras
    if not (C and C.GetUnitAuraInstanceIDs and C.GetAuraBaseDuration) then return 0 end
    local learned = 0
    pcall(function()
        for _, filter in ipairs({ "HELPFUL", "HARMFUL" }) do
            local ids = C.GetUnitAuraInstanceIDs("player", filter)
            if type(ids) == "table" then
                for i = 1, #ids do
                    local inst = clean(ids[i])
                    local d = C.GetAuraDataByAuraInstanceID("player", inst)
                    if type(d) == "table" then
                        local sid = clean(d.spellId)
                        local base = clean(C.GetAuraBaseDuration("player", inst))
                        if type(sid) == "number" and type(base) == "number" then
                            if base > 0 and not self._dur[sid] then
                                self._dur[sid] = base
                                learned = learned + 1
                            elseif base <= 0 then
                                -- A permanent aura answers 0 (or the measured
                                -- -0.001). Recording it here means a tracked
                                -- permanent buff is never aged out.
                                self._permanent[sid] = true
                            end
                        end
                    end
                end
            end
        end
    end)
    return learned
end

-- Leaving combat is exactly when this becomes possible again.
local learnFrame = CreateFrame("Frame")
learnFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
learnFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
learnFrame:SetScript("OnEvent", function()
    pcall(function() CombatAuras:LearnFromClient() end)
end)

-- === THE PUBLIC QUESTIONS ===============================================

-- A tracked aura with no learned duration reports UNKNOWN_REMAINS rather than
-- 0: it IS up, we simply cannot say for how long, and reporting 0 would put the
-- Immolate loop straight back.
CombatAuras.UNKNOWN_REMAINS = 999

-- Seconds remaining, or 0 when absent.
--
-- === THE COMBAT LOG WINS FOR AURAS WE APPLIED ==========================
--
-- An earlier cut asked the live API FIRST whenever we were out of combat, and
-- returned 0 when it answered nil. That is how Immolate came to be cast twice
-- in a row: the dot was tracked and up, the API returned nil for the target
-- debuff, 0 was reported as "missing", and the actor re-applied a dot it had
-- landed two seconds earlier.
--
-- A nil from the API is NOT proof of absence -- it is the same ambiguous
-- answer that has caused every aura bug in this client. The combat log, by
-- contrast, is positive evidence: the server told us the aura was applied and
-- has not told us it was removed. So a tracked entry is believed, and the API
-- is consulted only for auras we have no record of (someone else's buff on us)
-- and to learn durations.
function CombatAuras:Remains(unit, spellId)
    if type(spellId) ~= "number" then return 0 end

    local guid = guidOf(unit)
    local tracked = self:_TrackedRemains(guid, unit, spellId)
    if tracked ~= nil then return tracked end

    -- NO RECORD OF OUR OWN. It may still be there -- a buff someone else cast
    -- on us, or one applied before the engine loaded -- so ask the client,
    -- which can answer whenever we are not in combat.
    local exact
    pcall(function()
        local C = C_UnitAuras
        if not C then return end
        -- === THROUGH Unlock, BECAUSE A BARE AURA READ IS REFUSED ======
        --
        -- On this client a bare aura read THROWS:
        --
        --   C_UnitAuras.GetUnitAuraBySpellID(...)
        --     "Auras cannot be accessed when secret while tainted by
        --      '*** ForceTaint_Strong ***'"
        --
        -- The enclosing pcall swallowed it, so this branch -- which exists
        -- precisely to give the exact answer the combat log cannot -- had never
        -- once returned a number. Every dot therefore read as absent and was
        -- re-applied, two to four times per mob, measured live 2026-09-29.
        --
        -- MEASURED the same second, same character, through the agent bridge:
        --
        --   C_UnitAuras.GetUnitAuraBySpellID(...)          -> THROWS
        --   Unlock(C_UnitAuras.GetUnitAuraBySpellID, ...)  -> name=Well Fed
        --                                 id=1249520 dur=900 exp=650973.084
        --
        -- The same distinction this file already records for RegisterEvent --
        -- "the call that failed was a RAW one" -- and it holds for the aura API
        -- for the same reason.
        --
        -- NO Unlock, NO READ: falling back to the bare call would only restore
        -- the silent throw, and the combat-log reconstruction is the honest
        -- answer when the unlocker is not there.
        local U = Host.Unlock
        local a
        if U then
            if unit == "player" and C.GetPlayerAuraBySpellID then
                a = U(C.GetPlayerAuraBySpellID, spellId)
            end
            if not a and C.GetUnitAuraBySpellID then
                a = U(C.GetUnitAuraBySpellID, unit, spellId)
            end
        end
        if type(a) ~= "table" then return end
        local dur = clean(a.duration)
        if type(dur) == "number" and dur > 0 then self._dur[spellId] = dur end
        local exp = clean(a.expirationTime)
        if type(exp) ~= "number" or exp == 0 then
            exact = self.UNKNOWN_REMAINS
        else
            exact = exp - GetTime()
        end
    end)
    if type(exact) == "number" and exact > 0 then return exact end
    return 0
end

-- The time left on OUR tracked aura on a GUID, from the combat log alone.
--
-- WHY "NO ENTRY" IS 0 HERE AND NOT nil. The tracker sees every aura we apply
-- while we are in log range, so for OUR auras no entry is good evidence of
-- absence -- which is exactly what a rotation needs to decide to cast. That is
-- FALSE for anyone else's aura (the ownership filter drops them on purpose);
-- those are what AA.ClassicAuras is for. Never asks the client, never nil.
function CombatAuras:RemainsByGuid(guid, spellId)
    if type(guid) ~= "string" or type(spellId) ~= "number" then return 0 end
    return self:_TrackedRemains(guid, nil, spellId) or 0
end

-- nil: no tracked entry (the caller decides what that means). Otherwise the
-- number Remains has always answered for a tracked entry. `unit` may be nil.
function CombatAuras:_TrackedRemains(guid, unit, spellId)
    local e = entryFor(guid, spellId, false)

    if e and e.applied then
        local age = GetTime() - e.applied

        -- PERMANENT AURAS NEVER AGE OUT. The client reports duration 0 for
        -- them (Find Herbs, tracking auras, most passives), so they can never
        -- learn a duration and would otherwise be binned by the staleness cap
        -- below and reported missing while plainly active.
        if self._permanent[spellId] then return self.UNKNOWN_REMAINS end

        -- Out of combat the API is permitted, so take the chance to learn how
        -- long this aura lasts -- but only to SHARPEN the answer, never to
        -- contradict the fact that it is present.
        -- EXACT ONLY. The observed value is deliberately NOT used here any more.
        --
        -- It is truncated by the target's death -- SPELL_AURA_REMOVED fires on
        -- death as well as on expiry -- so on a levelling character it is far
        -- too short, and using it as a duration is what made every dot read as
        -- expiring a second after it landed. It is still LEARNED, because it is
        -- genuine evidence of a lower bound and Describe reports it, but it is
        -- no longer allowed to decide that an aura has gone.
        --
        -- With no exact duration the honest answer is "up, for an unknown
        -- length of time", which is what the UNKNOWN_REMAINS path below already
        -- says -- and the house rule turns that into "leave it alone" rather
        -- than "re-apply it". The combat log still reports the real removal when
        -- it happens, so nothing is lost except early pandemic refresh on a
        -- spell missing from spell_data.lua.
        local dur = self._dur[spellId] or self:_LearnDuration(unit, spellId)

        -- === A KNOWN DURATION OUTRANKS THE STALENESS CAP ===================
        --
        -- This test used to come FIRST, before the duration was consulted, so
        -- ANY tracked aura was dropped at MAX_TRACKED_LIFE regardless of what
        -- we knew about it. A 30-minute buff (Arcane Intellect, measured at
        -- 3600s on this client) read as missing after two minutes and would be
        -- re-cast on a timer for the rest of the session.
        --
        -- The cap is a guard against a MISSED removal event, so it only applies
        -- when we have nothing better. When the duration is known, the duration
        -- decides.
        if dur then
            local left = dur - age
            if left <= 0 then
                self:_Remove(guid, spellId)
                return 0
            end
            return left
        end

        -- NOTHING KNOWN. It is up -- the combat log said so -- but a removal we
        -- never saw would otherwise leave it up forever, so cap it.
        if age > MAX_TRACKED_LIFE then
            self:_Remove(guid, spellId)
            return 0
        end
        return self.UNKNOWN_REMAINS
    end

    -- No tracked entry: the caller decides what that means.
    return nil
end

function CombatAuras:Has(unit, spellId)
    return self:Remains(unit, spellId) > 0
end

-- How many stacks, or 0 when the aura is not up.
--
-- Comes from SPELL_AURA_APPLIED_DOSE, which is the only source that still
-- works in combat -- C_UnitAuras.applications is an aura READ and is refused
-- for the whole fight, which is exactly when a stacking dot matters.
--
-- A tracked aura with no dose information reports 1, not 0: it IS up, and 0
-- would read as "not present" to any caller that tests the count -- the same
-- inversion that caused the Immolate loop.
local function stackCount(e)
    if not e then return 1 end
    return (type(e.stacks) == "number" and e.stacks > 0) and e.stacks or 1
end

function CombatAuras:Stacks(unit, spellId)
    if self:Remains(unit, spellId) <= 0 then return 0 end
    return stackCount(entryFor(guidOf(unit), spellId, false))
end

-- 0 when the aura is not up, else the count (at least 1). Our tracked auras
-- only, by GUID; never asks the client.
function CombatAuras:StacksByGuid(guid, spellId)
    if self:RemainsByGuid(guid, spellId) <= 0 then return 0 end
    return stackCount(entryFor(guid, spellId, false))
end

-- Is the tracked aura a debuff? nil when we have no record either way --
-- deliberately three-valued, because guessing "buff" for an unknown would be a
-- silent wrong answer rather than an admission of ignorance.
function CombatAuras:IsHarmful(unit, spellId)
    local e = entryFor(guidOf(unit), spellId, false)
    if not e then return nil end
    return e.harmful
end

-- Every aura we currently believe is on this unit, as
--     { { id = spellId, stacks = n, harmful = bool|nil }, ... }
--
-- WHAT THIS IS AND IS NOT. It is the TRACKED set -- what the combat log told
-- us landed and has not told us was removed -- so it is the only aura listing
-- that survives combat, and it is the answer of last resort for a caller that
-- wants a list rather than a yes/no about one spell. It can only ever
-- UNDER-report: an aura applied before the engine loaded, or by an event we
-- did not see, was never recorded and is missing from this. It never invents
-- one. A count taken from it is a floor, not a total.
--
-- `harmful` filters when it is true or false and lists everything when it is
-- nil. An entry whose harmful flag was never learned is included either way
-- rather than dropped, because "we do not know which kind it is" is not
-- grounds for claiming it is absent.
--
-- Remains() is what decides presence, so an entry that has expired or aged out
-- is removed by the same rules every other reader sees.
function CombatAuras:Active(unit, harmful)
    return self:_ActiveFor(guidOf(unit), unit, harmful)
end

-- The same listing for a GUID no token names. Our own tracked auras only.
function CombatAuras:ActiveByGuid(guid, harmful)
    return self:_ActiveFor(guid, nil, harmful)
end

-- `unit` is nil for a GUID-only question: durations are then never learned from
-- the client, so an entry of unknown duration reads as present.
function CombatAuras:_ActiveFor(guid, unit, harmful)
    local t = type(guid) == "string" and self._byGuid[guid]
    local out = {}
    if not t then return out end
    local ids = {}
    for spellId in pairs(t) do ids[#ids + 1] = spellId end
    for i = 1, #ids do
        local spellId = ids[i]
        local e = t[spellId]
        if e and (self:_TrackedRemains(guid, unit, spellId) or 0) > 0 then
            local h = e.harmful
            if harmful == nil or h == nil or h == harmful then
                out[#out + 1] = {
                    id = spellId,
                    stacks = (type(e.stacks) == "number" and e.stacks > 0) and e.stacks or 1,
                    harmful = h,
                }
            end
        end
    end
    return out
end

-- Diagnostic: what do we believe is on this unit right now? Named because
-- "why is it re-applying" is the question this module exists to answer.
function CombatAuras:Describe(unit)
    local guid = guidOf(unit)
    local t = guid and self._byGuid[guid]
    if not t then return tostring(unit) .. ": nothing tracked" end
    local out = {}
    for spellId, e in pairs(t) do
        out[#out + 1] = string.format("%d(%.1fs ago, dur=%s)", spellId,
            GetTime() - (e.applied or 0),
            tostring(self._dur[spellId] or self._durObserved[spellId]))
    end
    table.sort(out)
    return tostring(unit) .. ": " .. table.concat(out, ", ")
end

-- Prune units we have not heard about in a while, so a long session of trash
-- packs does not accumulate a table entry per mob killed.
--
-- The staleness cap guards against a MISSED removal event, so it applies only
-- where nothing better is known. An entry whose duration is known and not yet
-- over, or that is permanent, is kept however long ago it was applied (a
-- 300 s debuff on a mob we are still fighting). Entries of unknown duration
-- older than the cap, expired ones, and GUIDs left with no entries are dropped.
-- Pure data: it never asks the client.
function CombatAuras:_Prune(now)
    local SD = AA.SpellData
    for guid, t in pairs(self._byGuid) do
        for spellId, e in pairs(t) do
            local age = now - (e.applied or 0)
            local keep
            local dur = self._dur[spellId]
            local permanent = self._permanent[spellId]
            if not dur and not permanent and SD and SD.Duration then
                local okD, d = pcall(SD.Duration, spellId)
                if okD and type(d) == "number" then
                    if d > 0 then dur = d elseif d < 0 then permanent = true end
                end
            end
            if permanent then
                keep = true
            elseif dur then
                keep = age < dur
            else
                keep = age <= MAX_TRACKED_LIFE
            end
            if not keep then t[spellId] = nil end
        end
        if next(t) == nil then
            self._byGuid[guid] = nil
            self._lastSeen[guid] = nil
        end
    end
    -- A last-seen row with no entries behind it is dead weight.
    for guid in pairs(self._lastSeen) do
        if not self._byGuid[guid] then self._lastSeen[guid] = nil end
    end
end

local nextPrune = 0
local pruneFrame = CreateFrame("Frame")
pruneFrame:SetScript("OnUpdate", function()
    local now = GetTime()
    if now < nextPrune then return end
    nextPrune = now + 30
    CombatAuras:_Prune(now)
end)

AA.CombatAuras = CombatAuras
return CombatAuras
