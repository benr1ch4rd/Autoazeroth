-- aa/classic/combatlog.lua -- the Classic-native combat log.
--
-- Owner: "i want awful engine, remade for classic beta. simple as that."
--
-- === WHY THIS EXISTS ====================================================
--
-- The combat log is the only honest source of combat state on this client.
-- Every C_UnitAuras path is REFUSED for the whole of combat (0 permitted /
-- 1,813 refused in combat, against 30,329 / 0 out of it, over 32,142 ticks), so
-- auras, immunities, crowd control, diminishing returns and threat all have to
-- be inferred from the event stream instead of read.
--
-- Until now the Classic side borrowed the VENDORED engine's dispatcher
-- (aa/ported/utils/combatlog.lua). That worked, but it made every Classic-native
-- system depend on a retail file we do not own and re-vendor on every drop.
--
-- === THE THING THAT WAS BELIEVED IMPOSSIBLE =============================
--
-- aa/systems/combat_auras.lua carried this comment, and it was WRONG:
--
--     "COMBAT_LOG_EVENT_UNFILTERED cannot be registered from here. MEASURED:
--      ADDON_ACTION_FORBIDDEN ... tried to call the protected function
--      'Frame:RegisterEvent()' ... so it is the combat log specifically that is
--      protected against tainted callers."
--
-- The measurement was real; the conclusion drawn from it was not. The call that
-- failed was a RAW one:
--
--     frame:RegisterEvent("COMBAT_LOG_EVENT_UNFILTERED")        -- FORBIDDEN
--
-- The vendored engine never does that. It goes through the unlocker
-- (aa/ported/lock/n.lua: AA.RegisterFrameEvent = Unlock(frame.RegisterEvent,
-- frame, eventName)), and that is why ITS frame registers. A failed raw call is
-- a question about the call, not a fact about the client -- the same trap as a
-- nil.
--
-- MEASURED LIVE 2026-09-22 on 1.60.1.69913, from a frame created here:
--
--     Unlock(f.RegisterEvent, f, "COMBAT_LOG_EVENT_UNFILTERED")  -> ok, no error
--     ... 167 events in 12 seconds
--
-- === READING THE PAYLOAD NEEDS UNLOCKING TOO, AND DIFFERENTLY ===========
--
-- Registering is only half of it. Inside the handler, measured the same way:
--
--     CombatLogGetCurrentEventInfo()            raw       -> THROWS
--     Unlock(CombatLogGetCurrentEventInfo)                -> ok, returns 0 values
--     AA.CombatLogGetCurrentEventInfo()         unlocker  -> 14 values, correct
--
-- so neither the raw global nor Unlock-on-the-global is usable, and the
-- unlocker's own accessor is. The vendored engine reaches the same conclusion at
-- aa/ported/utils/combatlog.lua:37 (`AA.CombatLogGetCurrentEventInfo or
-- CombatLogGetCurrentEventInfo`). Sample from a native frame here:
--
--     n=14  ev=SPELL_CAST_START  src=Karnar  spell=Firebolt(7799)
--
-- RESOLVED LAZILY, not at file scope: this module loads before the point where
-- the unlocker's accessor is guaranteed published, and capturing a nil upvalue
-- at load would leave the frame firing into nothing for the rest of the session.
local Host, AA = ...

local ClassicCombatLog = {}
AA.ClassicCombatLog = ClassicCombatLog

-- === ONLY ON CLASSIC ====================================================
--
-- Inert on retail, where the vendored engine already owns a registered frame and
-- a second one would double every callback. Derived from the build rather than
-- from AA.IsClassicFlavour for the reason engine_host.lua gives: that helper is
-- on the HOST table while parts of this stack hold the ENGINE table, and reading
-- the wrong one returns nil and means nothing. UNKNOWN COUNTS AS RETAIL, so an
-- unrecognised build keeps the old behaviour.
local function classicBuild()
    local maj
    pcall(function()
        local version, _, _, interfaceNum = GetBuildInfo()
        if type(version) == "string" then
            maj = tonumber(version:match("^(%d+)%."))
        end
        if not maj and type(interfaceNum) == "number" and interfaceNum > 0 then
            maj = math.floor(interfaceNum / 10000)
        end
    end)
    return (maj ~= nil and maj < 9) or false
end

-- === SUBSCRIBERS ========================================================
--
-- A plain list. Each is called as fn(info, subevent, srcGuid, dstGuid), which is
-- the shape aa/systems/combat_auras.lua and kill_credit.lua already expect from
-- the vendored dispatcher, so they can move across without changing their
-- handlers.
local subscribers = {}

-- ONE REUSABLE TABLE, refilled per event. The combat log fires hundreds of times
-- a second in a group fight -- measured 167 events in 12s solo, and that is the
-- quiet case -- so allocating a fresh table per event would be the single
-- largest source of garbage in the addon.
--
-- THE COST OF REUSE IS REAL AND CALLERS MUST KNOW: the table is valid only for
-- the duration of the callback. A subscriber that stashes it keeps a reference
-- that the next event overwrites. Copy what you need.
local info = {}

-- Trim beyond the last real value. Without this, a short event (SWING_DAMAGE)
-- following a long one (SPELL_PERIODIC_DAMAGE) would read the previous event's
-- tail as its own -- stale values that look completely plausible.
local function fill(...)
    local n = select("#", ...)
    for i = 1, n do
        info[i] = (select(i, ...))
    end
    local i = n + 1
    while info[i] ~= nil do
        info[i] = nil
        i = i + 1
    end
    return n
end

ClassicCombatLog.count = 0
ClassicCombatLog.errors = 0
ClassicCombatLog.started = false

local getEventInfo

-- === A BUNDLE'S `AA` IS THE ENGINE TABLE ================================
--
-- The warrior bundle subscribes to this log for its swing timer and the
-- warlock bundle asks AA.ClassicCC whether it is rooted -- and a bundle is
-- handed the ENGINE table, not this host one. MEASURED 2026-10-06 on 1.10.6:
-- AA.Engine.ClassicCC, .ClassicImmunity and .ClassicCombatLog were all nil
-- while AA.Engine.Classic and .CombatAuras were present, so both checks had
-- been silently dead.
--
-- aa/core/engine_host.lua is where host modules are normally copied across,
-- but that file is in the LOADER_SET, which an engine ship does NOT deliver: a
-- tester on an older loader would never get the copy. So the three log
-- modules are put on the engine table from here, a file every engine ship
-- carries. Same tables, two names. Done from the event handler because
-- immunity.lua and cc.lua load after this file, and re-checked per event (one
-- comparison) because a reloaded engine is a new table. The log runs
-- constantly, so this lands long before a rotation is loaded.
local function publish(LN)
    pcall(function()
        LN.ClassicCombatLog = ClassicCombatLog
        if AA.ClassicImmunity then LN.ClassicImmunity = AA.ClassicImmunity end
        if AA.ClassicCC then LN.ClassicCC = AA.ClassicCC end
        if AA.ClassicCasts then LN.ClassicCasts = AA.ClassicCasts end
        if AA.ClassicAuras then LN.ClassicAuras = AA.ClassicAuras end
    end)
end
ClassicCombatLog._publish = publish

local function handler()
    local LN = AA.Engine
    if LN and LN.ClassicCombatLog ~= ClassicCombatLog then publish(LN) end

    -- Resolve the accessor on first use. AA here is the HOST table; the
    -- unlocker publishes onto the ENGINE table, so both are tried -- the same
    -- belt-and-braces lookup the rotation bundles use for AA.Classic.
    if not getEventInfo then
        getEventInfo = (AA.Engine and AA.Engine.CombatLogGetCurrentEventInfo)
            or AA.CombatLogGetCurrentEventInfo
            or CombatLogGetCurrentEventInfo
        if type(getEventInfo) ~= "function" then return end
    end

    local ok, n = pcall(function() return fill(getEventInfo()) end)
    if not ok or not n or n < 2 then
        ClassicCombatLog.errors = ClassicCombatLog.errors + 1
        return
    end

    ClassicCombatLog.count = ClassicCombatLog.count + 1

    local subevent = info[2]
    local srcGuid, dstGuid = info[4], info[8]

    -- EACH SUBSCRIBER IN ITS OWN pcall. One bad handler must not stop the
    -- others, and must not take the frame down -- a throw inside an OnEvent
    -- script is swallowed by the client, so a broken subscriber would otherwise
    -- silently stop everything registered after it.
    for i = 1, #subscribers do
        local fn = subscribers[i]
        if fn then pcall(fn, info, subevent, srcGuid, dstGuid) end
    end
end

-- Subscribe. Returns a handle for Unsubscribe, or nil when the log is not
-- running (retail, or registration refused).
function ClassicCombatLog:Subscribe(fn)
    if type(fn) ~= "function" then return nil end
    subscribers[#subscribers + 1] = fn
    return #subscribers
end

function ClassicCombatLog:Unsubscribe(handle)
    if type(handle) == "number" and subscribers[handle] then
        -- Blanked, not removed: the handles of every later subscriber are their
        -- INDEX, so removing would silently re-point them at their neighbour.
        subscribers[handle] = false
        return true
    end
    return false
end

function ClassicCombatLog:IsRunning()
    return ClassicCombatLog.started and true or false
end

-- === START ==============================================================
if classicBuild() then
    local frame = CreateFrame("Frame")
    local H = AA.Host
    local unlock = H and H.Unlock
    local registered = false

    if type(unlock) == "function" then
        registered = pcall(function()
            unlock(frame.RegisterEvent, frame, "COMBAT_LOG_EVENT_UNFILTERED")
        end)
    end

    if registered then
        frame:SetScript("OnEvent", handler)
        ClassicCombatLog.started = true
        ClassicCombatLog.frame = frame
        if AA.Log then
            AA.Log:Debug("ClassicCL", "native combat log registered.")
        end
    elseif AA.Log then
        -- NOT silent. If this ever stops working, everything derived from the
        -- combat log -- auras, immunities, CC -- goes quiet at once, and a
        -- rotation that simply stops is the hardest thing in this codebase to
        -- diagnose from the outside.
        AA.Log:Warn("ClassicCL", "could not register the combat log "
            .. "(Unlock=%s) -- auras and immunities will not update.",
            type(unlock))
    end
end

return ClassicCombatLog
