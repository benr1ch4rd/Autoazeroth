-- aa/systems/threat.lua
-- Who is actually attacking the player, and how many of them.
--
-- PORTED FROM V1 engine/systems/threat.lua (292 lines). The engagement-config
-- half of that file (SetEngage / SetAutoEngagePolicy / SetMaxPull / level-diff
-- windows / SetMode) is Get/Set wrappers over V1's combat.lua and targeting.lua
-- config keys -- systems V2 does not have, because V2 drives rotations through
-- the engine rather than through a targeting system of its own. Porting
-- those would create twenty knobs nothing reads, which is exactly the kind of
-- "looks tested, never was" surface this port is being redone to remove.
--
-- What IS here is the part with a live consumer and a real measurement behind
-- it, ported faithfully:
--
--   Threat:GetEngagedCount()  threat.lua:163   <- the gatherer, script.lua:3605
--   Threat:GetEngagedUnits()  threat.lua:167
--   Threat:IsInCombat()       threat.lua:171
--   Threat:ShouldFlee()       threat.lua:175
--   Threat:SetFleeThreshold() threat.lua:153
--   Threat:update()           threat.lua:179   (rescan, 10Hz throttle)
--
-- === HOW "ENGAGED" IS MEASURED ===========================================
--
-- V1 walks AA.ObjectManager.enemies and asks UnitTarget(mob), then compares
-- that against the player through AA.GUIDKey -- because a raw handle-to-GUID
-- comparison is always-false on NilName and silently zeroed the count (V1's
-- own comment at threat.lua:196 records the two attempts it took to get that
-- right).
--
-- Use the same comparison that the engine's object model uses internally:
--
--     enemy.target            aa/utils/objects.lua:4363 -> ObjectTarget()
--     obj.isUnit(otherObj)    the engine's own identity compare
--
-- Verified live 2026-08-01 in Silvermoon: 11 enemies in the list, `.target`
-- resolves to a table for each, and `.isUnit(AA.player)` answers false for
-- all of them without throwing. The UnitTarget + AA.GUIDKey path is kept as a
-- FALLBACK for the case where the engine is not loaded at all.
--
-- === SECRET VALUES =======================================================
--
-- Every read is pcall-guarded. `.exists` and `.isUnit` come out of the engine's
-- laundering layer already plain, but the fallback's UnitTarget return does not
-- and goes through AA.GUIDKey (aa/core/compat.lua), which normalises both sides
-- with ObjectGUID before comparing.
local Host, AA = ...

local Threat = {
    name = "Threat",
    _engaged = {},
    _engagedCount = 0,
    _lastUpdate = nil,
}

local CFG_FLEE = "threat.flee_threshold"
local DEFAULT_FLEE = 4

local function clampNum(v, lo, hi, fallback)
    v = tonumber(v)
    if not v then return fallback end
    if v < lo then v = lo end
    if v > hi then v = hi end
    return v
end

-- === READS ===============================================================

-- V1 threat.lua:163. Served from the cached rescan, so calling it every tick
-- costs nothing.
function Threat:GetEngagedCount()
    return self._engagedCount or 0
end

function Threat:GetEngagedUnits()
    return self._engaged
end

-- Enemies whose target is the player's PET (not the player). See update().
function Threat:GetPetAttackers() return self._onPet or {} end
function Threat:GetPetAttackerCount() return self._onPetCount or 0 end

function Threat:IsInCombat()
    return (self._engagedCount or 0) > 0
end

function Threat:ShouldFlee()
    return (self._engagedCount or 0) >= self:GetFleeThreshold()
end

-- V1 threat.lua:153. Clamped 1..20, same window.
function Threat:SetFleeThreshold(n)
    n = math.floor(clampNum(n, 1, 20, DEFAULT_FLEE))
    AA.Config:Set(CFG_FLEE, n)
    return n
end

function Threat:GetFleeThreshold()
    return tonumber(AA.Config:Get(CFG_FLEE, DEFAULT_FLEE)) or DEFAULT_FLEE
end

-- === THE RESCAN ==========================================================

-- Is this enemy object targeting `who` -- "player" or "pet"? The engine's object
-- model first (AA.Engine.player / AA.Engine.pet), the native UnitTarget + GUID
-- normalisation second. Returns true/false, never throws.
local function targetsUnit(obj, who)
    local LN = AA.Engine
    local mine = LN and LN[who]
    if mine then
        local hit = false
        local ok = pcall(function()
            local t = obj.target
            if not t then return end
            if t.isUnit then hit = t.isUnit(mine) and true or false end
        end)
        if ok then return hit end
    end

    -- Fallback: the engine is not loaded (so `obj` is whatever the caller
    -- had), or the object model refused. This is V1's original path.
    local hit = false
    pcall(function()
        local getTarget = Host.UnitTarget
        if type(getTarget) ~= "function" then return end
        -- NEVER HAND A LUA TABLE TO A NATIVE. The `or obj` arm is live: when
        -- truePointer is nil, `obj.pointer` does not answer nil either --
        -- handlers.pointer runs identity(unit.truePointer) through the object
        -- model's "single" cache branch, which stores `result or false`, so a
        -- nil pointer caches as FALSE. That drops straight through to the table
        -- itself, and UnitTarget(<table>) is a memory access violation, not a
        -- Lua error -- the pcall around this block does NOT protect a native
        -- call, and the client dies.
        local handle = obj.truePointer or obj.pointer or obj
        if type(handle) ~= "number" then return end
        local target = getTarget(handle)
        if not target then return end
        local a = AA.GUIDKey and AA.GUIDKey(target)
        local b = AA.GUIDKey and AA.GUIDKey(who)
        hit = (a ~= nil and a == b)
    end)
    return hit
end

local function targetsPlayer(obj) return targetsUnit(obj, "player") end

-- Public wrapper. Notifications needs exactly this question ("is that unit
-- targeting me?") and had grown its own copy against ObjectManager methods
-- that do not exist -- see the note in notifications.lua. One hardened
-- implementation is better than two, and this one already handles both the
-- object-model and the native path without throwing.
function Threat:TargetsPlayer(obj)
    if obj == nil then return false end
    return targetsPlayer(obj)
end

-- === WHEN THE TARGET WILL NOT READ (classic_beta) ========================
--
-- Owner, 2026-10-06, after three deaths in one murloc camp: every fight had
-- logged `combat: inCombat=true engaged=0`. The rescan ran, and listed the
-- right bucket; what failed is the read it is built on. MEASURED on classic_beta
-- (client-api.md [CBAPI-27], build 70124; re-measured 2026-10-06 on 70235 with
-- two Murloc Raiders that were mid-fight with another player):
--
--     obj.target            the EMPTY unit prototype -- .exists nil, .guid nil,
--                           .isUnit(player) false (objects.lua targetObjectHelper
--                           returns the prototype when ObjectTarget gives nothing)
--     UnitTarget(handle)    false
--     obj.combat            true      <- reads
--     obj.distance          23.7      <- reads
--     UnitThreatSituation("player", handle)   nil, no throw (we were not in
--                           that fight; a NUMBER has not been observed yet)
--
-- and the same probe showed WHY "in combat" alone cannot be the test: both of
-- those mobs sat in the `enemies` bucket, 24 and 64 yd away, fighting someone
-- else. So an attacker whose target will not read is INFERRED, from the two
-- things that do read, and only while the player's own combat flag is up:
--
--   * the client says we are on its threat table (a number), at any range; or
--   * it is in combat within INFER_YD of us (`distance` is surface to
--     surface, [CBAPI-30.1], so a mob in melee reads 0-3).
--
-- A target that DOES read is believed as it always was -- a mob two yards away
-- that reads as targeting the tank is the tank's.
local INFER_YD = 8
-- A scan older than this is no evidence about now (the ticker is 10 Hz).
local STALE_SECS = 2

local function fieldOf(obj, k)
    local v
    pcall(function() v = obj[k] end)
    if v ~= nil and AA.Unwrap then
        local okU, plain = pcall(AA.Unwrap, v)
        if not okU then return nil end
        v = plain
    end
    return v
end

local function distOf(obj)
    local d = fieldOf(obj, "distance")
    return type(d) == "number" and d or nil
end

-- Does this unit's target read at all? True only on positive evidence.
local function targetReads(obj)
    local seen = false
    pcall(function()
        local t = obj.target
        if type(t) ~= "table" then return end
        if t.exists == true or t.guid ~= nil or type(t.pointer) == "number" then seen = true end
    end)
    if seen then return true end
    pcall(function()
        local getTarget = Host.UnitTarget
        if type(getTarget) ~= "function" then return end
        -- Numbers only: see the note in targetsUnit about handing a table to a native.
        local handle = obj.truePointer or obj.pointer
        if type(handle) ~= "number" then return end
        local target = getTarget(handle)
        if target ~= nil and target ~= false then seen = true end
    end)
    return seen
end

-- Three-valued: true = the client puts us on this unit's threat table,
-- false = it answered and we are not, nil = it would not say.
local function onThreatTable(obj)
    local fn = UnitThreatSituation
    if type(fn) ~= "function" then return nil end
    local handle
    pcall(function() handle = obj.truePointer or obj.pointer end)
    if type(handle) ~= "number" then return nil end
    local okc, v = pcall(fn, "player", handle)
    if not okc then return nil end
    local n
    if AA.UnwrapNum then
        local okU, plain = pcall(AA.UnwrapNum, v)
        n = okU and plain or nil
    else
        n = tonumber(v)
    end
    return type(n) == "number"
end

-- An enemy whose target does not read: is it fighting us?
local function inferredOnPlayer(obj, playerInCombat)
    if not playerInCombat then return false end
    if fieldOf(obj, "dead") == true then return false end
    if fieldOf(obj, "combat") ~= true then return false end
    if targetReads(obj) then return false end
    if onThreatTable(obj) == true then return true end
    local d = distOf(obj)
    return d ~= nil and d <= INFER_YD
end

local function engineUp()
    if not AA.Engine then return false end
    local EH = AA.EngineHost
    if EH and EH.IsLoaded then
        local okc, v = pcall(EH.IsLoaded, EH)
        if okc and v == false then return false end
    end
    return AA.ObjectManager ~= nil
end

-- V1 threat.lua:179. Throttled to 10Hz for V1's measured reason: this loops
-- every enemy calling a target read each frame (~300 reads/sec in a pack), and
-- 100ms is well inside human reaction time for add detection.
function Threat:update()
    local now = GetTime()
    if self._lastUpdate and (now - self._lastUpdate) < 0.1 then return end
    self._lastUpdate = now

    -- === A BUNDLE'S `AA` IS THE ENGINE TABLE ============================
    --
    -- The warrior levelling bundle asks AA.Threat:BystanderCount before an
    -- area ability, and a bundle is handed the engine table, not this one.
    -- aa/core/engine_host.lua is where host modules are normally copied
    -- across (ClassicSpells, CombatAuras, ...) -- but that file is in the
    -- LOADER_SET, which an engine ship does not deliver, so a tester on an
    -- older loader would never get the copy and the bundle's guard would read
    -- "cannot tell" for ever. So this module puts itself there, from here.
    -- Same table, two names. Re-checked each rescan because a reloaded engine
    -- is a new table.
    local LN = AA.Engine
    if LN and LN.Threat ~= self then pcall(function() LN.Threat = self end) end
    -- Pull control too (aa/systems/pull_control.lua): the warrior bundle asks
    -- it before Charge. It has no ticker of its own to do this from.
    if LN and AA.PullControl and LN.PullControl ~= AA.PullControl then
        pcall(function() LN.PullControl = AA.PullControl end)
    end

    local list = AA.ObjectManager and AA.ObjectManager:List("enemies") or {}

    -- A MOB ON THE PET IS KEPT SEPARATE (2026-09-30). Owner: "if our pet is
    -- being attacked then we must assist the pet". Measured live on a
    -- classic_beta warlock: player in combat with no target, pet fighting alone
    -- -- this list counted only mobs on the PLAYER, so Defend targeted nothing,
    -- the mob never died and combat never ended. Pet attackers get their OWN
    -- list rather than joining `engaged`, because the engaged count also drives
    -- the flee threshold and add detection, and a pet tanking two mobs is not
    -- the player being swarmed.
    local engaged, count = {}, 0
    local onPet, petCount = {}, 0
    local playerInCombat = AA.SafeBool(false, UnitAffectingCombat, "player")
    for i = 1, #list do
        local obj = list[i]
        if obj ~= nil then
            if targetsPlayer(obj) then
                count = count + 1
                engaged[count] = obj
            elseif targetsUnit(obj, "pet") then
                petCount = petCount + 1
                onPet[petCount] = obj
            elseif inferredOnPlayer(obj, playerInCombat) then
                -- Target unreadable (classic): see the block above update().
                count = count + 1
                engaged[count] = obj
            end
        end
    end
    -- === FALLBACK: THE PET'S OWN TARGET (2026-10-01) =====================
    --
    -- MEASURED live on classic_beta 1.60: every mob reads target=nil through
    -- BOTH the object model and UnitTarget(handle) -- a Mangy Wolf 1 yd away,
    -- mid-fight, included -- so the loop above finds nothing on that client,
    -- ever. What DOES read there: UnitAffectingCombat("pet") and the
    -- "pettarget" token. A pet in combat with a live, attackable target is a
    -- fight on the pet; that target is matched to its enemy object by GUID
    -- (by name, the nearest one, when the GUID is unreadable) so Defend can
    -- target it. Counted even when no object matches, because the count is
    -- what keeps the gatherer and AA.Rest from walking off mid-fight.
    if petCount == 0 and AA.SafeBool(false, UnitAffectingCombat, "pet")
       and AA.SafeBool(false, UnitExists, "pettarget")
       and AA.SafeBool(false, UnitCanAttack, "player", "pettarget")
       and not AA.SafeBool(true, UnitIsDeadOrGhost, "pettarget") then
        petCount = 1
        local guid, name
        pcall(function() guid = AA.Unwrap(UnitGUID("pettarget")) end)
        pcall(function() name = AA.Unwrap(UnitName("pettarget")) end)
        local all = AA.ObjectManager and AA.ObjectManager:List("allEnemies") or {}
        local match, byName, byNameDist
        for i = 1, #all do
            local obj = all[i]
            local og
            pcall(function() og = obj.guid end)
            if guid and og == guid then match = obj break end
            if name then
                local on, d
                pcall(function() on = AA.Unwrap(obj.name) end)
                pcall(function() d = AA.UnwrapNum(obj.distance) end)
                d = d or math.huge
                -- The pet fights beside us, so the nearest same-named mob is
                -- the best guess at which one it is on.
                if on == name and (byNameDist == nil or d < byNameDist) then
                    byName, byNameDist = obj, d
                end
            end
        end
        match = match or (not guid and byName) or nil
        if match then onPet[1] = match end
    end
    self._onPet, self._onPetCount = onPet, petCount

    -- V1 fires MOB_ADDED on a rising edge from a non-zero count, and skips it
    -- while an arena/PvP script is active (enemy players swapping targets is
    -- normal play, not a pack of adds). V2's equivalent of that gate is the
    -- engine bot flag, which the arena/BG scripts set.
    local prev = self._engagedCount or 0
    if count > prev and prev > 0 then
        local pvp = false
        pcall(function()
            local LN = AA.Engine
            pvp = (LN and (LN.arenabot or LN.bgbot or LN.arena)) and true or false
        end)
        if not pvp then
            AA.Events:Fire("MOB_ADDED", count - prev)
            AA.Log:Debug("Threat", "add detected, %d -> %d mobs", prev, count)
        end
    end

    self._engaged = engaged
    self._engagedCount = count

    -- What the trusted accessors below serve. Living attackers only, and
    -- nothing at all when the engine was not there to be asked.
    if engineUp() then
        local set, alive = {}, 0
        for i = 1, count do
            local obj = engaged[i]
            if fieldOf(obj, "dead") ~= true then
                alive = alive + 1
                local g = fieldOf(obj, "guid")
                if g ~= nil then set[g] = true end
            end
        end
        for i = 1, #onPet do
            local obj = onPet[i]
            if fieldOf(obj, "dead") ~= true then
                local g = fieldOf(obj, "guid")
                if g ~= nil then set[g] = true end
            end
        end
        self._attackers, self._attackerSet, self._scanAt = alive, set, now
    else
        self._attackers, self._attackerSet, self._scanAt = nil, nil, nil
    end
end

-- === THE ANSWERS THE REST OF THE BOT MAY TRUST ===========================
--
-- GetEngagedCount() answers 0 when it does not know, and its callers were
-- written to that. These three do not: nil means "I cannot tell" -- the engine
-- or object manager is not loaded, no rescan has run, or the last one is
-- stale -- and a caller must treat nil as UNKNOWN, never as zero.

local function fresh(self)
    local at = self._scanAt
    if not at or not engineUp() then return false end
    return (GetTime() - at) <= STALE_SECS
end

-- Living hostile units fighting the PLAYER (target on us, or inferred when
-- the target does not read). A mob on the pet is not counted here.
function Threat:AttackerCount()
    if not fresh(self) then return nil end
    return self._attackers
end

-- { [guid] = true } for everything fighting us OR our pet. For "is this unit
-- already in the fight?" -- the answer an area ability needs.
function Threat:AttackerSet()
    if not fresh(self) then return nil end
    return self._attackerSet
end

-- Living, attackable units within `range` yd (object-manager `distance`, so
-- surface to surface) that are NOT in AttackerSet: the ones an area ability
-- would drag into the fight. Reads `allEnemies`, which also holds the idle and
-- the neutral ([CBAPI-27]) -- a yellow mob hit by Thunder Clap fights back.
-- Grey mobs are left out (critters read level 1; AA.Aggro.IsGrey). A unit
-- whose distance will not read IS counted: unknown is not "clear".
function Threat:BystanderCount(range)
    local set = self:AttackerSet()
    if not set then return nil end
    local OM = AA.ObjectManager
    local okL, all = pcall(OM.List, OM, "allEnemies")
    if not okL or type(all) ~= "table" then return nil end
    range = tonumber(range) or 12
    local pl
    pcall(function() pl = tonumber(UnitLevel("player")) end)
    local isGrey = AA.Aggro and AA.Aggro.IsGrey
    local n = 0
    for i = 1, #all do
        local obj = all[i]
        if obj ~= nil and fieldOf(obj, "dead") ~= true then
            local g = fieldOf(obj, "guid")
            if not (g ~= nil and set[g]) then
                local lvl = tonumber(fieldOf(obj, "level"))
                if not (isGrey and isGrey(lvl, pl)) then
                    local d = distOf(obj)
                    if d == nil or d <= range then n = n + 1 end
                end
            end
        end
    end
    return n
end

-- V1 drove every system from one central OnUpdate over AA.systems. V2 has no
-- such loop -- each system owns its own ticker (see aa/systems/interact.lua,
-- aa/systems/travel.lua) -- so this is that ticker, at the same 10Hz the
-- throttle above already enforces.
--
-- Runs unconditionally, not only while the bot is running: "how many mobs are
-- on me" is a question that must be answerable the moment a script starts,
-- not 100ms afterwards. It is a pure read and costs one target lookup per
-- enemy in the list.
function Threat:Init()
    if self._ticker then return end
    self._ticker = C_Timer.NewTicker(0.1, function()
        local ok, err = pcall(function() Threat:update() end)
        if not ok then AA.Log:Error("Threat", "tick error: %s", tostring(err)) end
    end)
    AA.Log:Debug("Threat", "ready (10Hz engaged-unit rescan)")
end

AA.Threat = Threat
return Threat
