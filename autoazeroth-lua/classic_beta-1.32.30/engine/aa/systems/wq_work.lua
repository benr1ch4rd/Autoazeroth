-- aa/systems/wq_work.lua
-- AA.WQWork -- per-objective-type World Quest handlers.
--
-- Handles objective types 0 (Monster), 1 (Item), 2 (GameObject), 3 (TalkTo)
-- and 19 (AreaTriggerEnter) -- the full set aa/systems/world_quests.lua's
-- admission rule (SUPPORTED_OBJECTIVE_TYPES) requires every objective in a
-- queued quest to belong to.
--
-- === THIS IS THE PAYOFF OF THE OFFLINE DATA PIPELINE ======================
--
-- V1's kill handler had no target IDs: it added +100 targeting score to ANY
-- unit within 60 yards of the quest marker and hoped it counted. Its
-- collection handler said so outright in a comment -- "GetNodesByType
-- filters by an ID array, which we don't have here". aa/systems/wq_pack.lua
-- is what supplies that array now (record.o[i].id, the creature/gameobject
-- entry id that is the whole pipeline's join key), and this file is where it
-- is finally used: targeting/interaction is restricted to EXACTLY the
-- objective's ids, never widened by proximity, never falls back to "nearest
-- hostile" or "nearest object". When the wanted ids are not present, the
-- correct behaviour is to path to the objective centre and wait, not to act
-- on something else.
--
-- === ...AND THE ONE PLACE THAT PAYOFF DOES NOT APPLY =========================
--
-- aa/systems/wq_live.lua (unconditional since 2026-09-07) synthesises a
-- pack-SHAPED record from the LIVE client APIs for a quest the offline pack
-- has never heard of -- measured 2026-09-07, that is every world quest in
-- current content. The live API names objective targets in PROSE and supplies
-- no entry ids at all, so such a record's objectives carry a `name` and NO
-- `id`, and are matched by name.
--
-- THE ID RULE ABOVE IS NOT WEAKENED BY THIS. Which finder runs is decided
-- exactly once, at the top of Tick, from entry.pack.live -- the record's own
-- provenance flag -- and never from "does this objective have an id". A PACK
-- record therefore always takes the strict id path even if one of its
-- objectives has a data gap, and can never fall through to name matching.
-- See the seam comment in Tick and _findCandidateNamed's own header.
--
-- === [DNT] CREDIT TOKENS ARE NORMAL =========================================
--
-- Many modern objectives point at a kill-credit creature that never spawns
-- as an attackable unit (measured: creature 260875 is "[DNT] Kill Credit:
-- ...", 0 spawns). When an objective's ids are not found within
-- wq.target_search_sec (default 30s) that is expected, not an error: this
-- logs ONE line and lets aa/systems/world_quests.lua's own stall valve
-- (wq.stall_sec, default 90s) age the quest out. It is also reported back
-- through Tick's second return value so a caller does not have to scrape the
-- log to tell "still searching" from "this is a DNT token". The same
-- reasoning applies to type 2/3 ids that never appear -- see
-- _reportInteractSearch, which uses neutral wording since "DNT credit
-- token" is a kill-credit concept and would be misleading for an object or
-- an NPC.
--
-- === POSITIONS: ABSENT IS NORMAL, Z=0 IS NOT ELEVATION ======================
--
-- An objective legitimately carries no `c` at all (owner ruling -- a review
-- found the quest-level centre being used as a per-objective fallback and
-- producing midpoints between unrelated locations). This module falls back
-- to the quest-level centre, then AA.QuestRead:Location(questId, uiMapId);
-- if that is also empty the objective is reported unworkable. That fallback
-- chain applies to types 0, 1, 2 and 3.
--
-- Type 19 (AreaTriggerEnter) is DELIBERATELY EXCLUDED from that chain -- see
-- _resolveType19Centre. It has no target id by design (it is satisfied by
-- standing somewhere), so its centre IS the objective; the offline merge
-- stage already disqualifies any quest whose type-19 objective carries no
-- position, so a missing one here means the pipeline regressed, not that a
-- substitute position is needed. Falling back to the quest-level centre or a
-- live location would silently paper over that regression instead of
-- surfacing it, so this module refuses to.
--
-- About half of all packed centres carry z=0, because the client's quest
-- map-pins are a 2D table (verified: 5,563 of 5,564 zero centres come from
-- genuinely all-zero point sets). z=0 is treated as "no elevation
-- recorded", never as sea level: x/y are handed to the SAME ground-probe
-- technique aa/scripts/gatherer/script.lua's resolveGroundZ already uses (a
-- tall TraceLine -- the map API has no Z of its own). aa/systems/
-- navigation.lua has no height-resolution call of its own to delegate to
-- (checked: no GetHeight/TraceLine/GetGroundHeight in that file), so this
-- reproduces the gatherer's established technique rather than inventing a
-- different one. Every centre resolver in this file (types 0/1, 2, 3 via
-- _resolveCentre, and 19 via _resolveType19Centre) shares this same
-- ground-probe step -- see _resolveGroundZ -- rather than each carrying its
-- own copy.
--
-- === HOW A COMBAT TARGET ACTUALLY GETS SET, AND WHY THIS IS NOT A NEW
-- MECHANISM (types 0/1) ======================================================
--
-- aa/systems/defend.lua exists because a solo character has no acquisition
-- semantics in the vendored engine: the engine's own AutoTarget is gated off for
-- a solo fgroup, and its bestEnemyTarget requires playerFacing, which is
-- itself gated on having a target. Defend's fix -- and its ENTIRE mechanism
-- -- is writing the client target directly via the adapter's pointer-taking
-- alias (_G.__aa_TargetUnit), because that write cascades: rotation files
-- read AA.target directly, and auto-face turns the character on the first
-- cast that needs it, which lets the engine's own targeting start resolving with
-- no further help. Defend's header says it outright: "One target write
-- unblocks the whole pipeline."
--
-- Separately, aa/systems/combat.lua's no-pull supervisor (armed by
-- world_quests.lua's combat-edge handler while not yet in combat) releases
-- AA.Engine.enabled the instant ANY of three signals is true, and one of them is
-- exactly "a live hostile target the player holds" (Combat:_fightIsReal,
-- signal 3), re-checked on its own 100ms ticker. So the SAME target write
-- Defend uses reactively is what lets this module initiate a fight
-- proactively: find a matching mob, write the target, and the existing
-- supervisor + rotation take it from there.
--
-- This module reuses that exact write -- same pointer + __aa_TargetUnit
-- technique -- duplicated locally the same way aa/systems/combat.lua and
-- aa/systems/defend.lua each already carry their own copy of the "do I
-- already have a hostile target" predicate. This codebase's established
-- pattern is a small local copy per system, not a shared utility, so a
-- third copy here is consistent rather than a new mechanism. It never
-- widens WHICH mob to target beyond the pack's id set, and it never
-- overrules a target already held -- Defend's rule, "we fill a vacuum; we
-- never overrule a choice", applies here too.
--
-- === TYPES 2/3: REUSING AA.INTERACT, NOT ROLLING A SECOND ONE ===============
--
-- aa/systems/interact.lua already implements FIND -> ARRIVE -> INTERACT ->
-- CONFIRM, with two hard-won properties: a moving interact is silently
-- dropped by the client (so it stops first), and CONFIRM is a frame
-- predicate, never a timer. This module does not reimplement or bypass any
-- of that -- it hands off to AA.Interact:Run() entirely for the travel and
-- the click.
--
-- What THIS module owns instead is the id restriction that decides WHETHER
-- to hand off at all: AA.ObjectManager:Nearest is searched with a predicate
-- restricted to the pack's ids (the same technique _findCandidate already
-- uses for combat, generalised here as _findCandidateIn so both share it).
-- Only once that search finds a genuine id-matched candidate does this call
-- AA.Interact:Run, passing that candidate's own resolved name as
-- preset.name. Interact's FIND step then re-locates it: for a gameobject
-- (type 2) that resolves via OM:NearestByName("gameobjects", ...) directly;
-- for a creature (type 3) that bucket lookup correctly finds nothing (a
-- creature is not a gameobject), so Interact falls through to its own
-- OM:FindFar(name, 500) -- a RAW, bucket-unrestricted sweep of every object
-- in range matched by name only -- which does find it. That fallback
-- already exists in interact.lua for exactly this "not a gameobject" case;
-- this module relies on it rather than duplicating a second name search.
--
-- If no id-matched candidate is found at all, AA.Interact:Run is never
-- called -- the correct behaviour, matching the combat handler, is to path
-- to the objective centre and wait, never to interact with something
-- outside the pack's id set.
--
-- === NEVER INFER COMPLETION FROM A SUCCESSFUL INTERACT ======================
--
-- AA.Interact:Run reporting success means the client's ObjectInteract landed
-- and (when the target has one) its confirm frame opened -- it does NOT mean
-- the quest objective advanced. A gossip option may still need selecting, a
-- gameobject may need several interacts, or the objective may simply not
-- have registered yet. So the interact's own done-callback re-reads
-- AA.QuestRead:Objectives(questId) (via readObjectives, guarded and never
-- calling the client API directly outside quest_read.lua's laundering) and
-- compares fulfilled counts before/after; a successful interact with no
-- advancement is logged as "will retry", not treated as done. This module
-- never itself decides "quest complete" -- that stays
-- aa/systems/world_quests.lua's job (_isComplete, polling the same
-- laundered facade) -- this is purely about not treating an interact's
-- return value as if it were that decision.
--
-- === GENERATION STAMPING ====================================================
--
-- Matches aa/systems/interact.lua: self._gen increments on Reset(), and both
-- asynchronous continuations this file owns -- the AA.Navigation:MoveTo
-- callback (_moveTo) and the AA.Interact:Run done-callback (_beginInteract)
-- -- capture it and drop themselves if it no longer matches -- the same
-- defect class ("kept going after STOP") this project has already fixed
-- three times elsewhere.
local Host, AA = ...

local WQWork = { _gen = 0 }

-- All five objective types this module handles.
local SUPPORTED_TYPES = { [0] = true, [1] = true, [2] = true, [3] = true, [19] = true }

function WQWork:Supports(objectiveType)
    return SUPPORTED_TYPES[objectiveType] == true
end

-- Close enough to try the target write. Not a config key: it is an
-- implementation detail of how aggressively this module walks up to a
-- candidate before targeting it, not a behaviour the plan asks to be tuned.
local ENGAGE_RANGE = 30

local DEFAULTS = {
    target_search_sec = 30,  -- [DNT] stall path, see the file header
}

local function cfg(key)
    return AA.Config:Get("wq." .. key, DEFAULTS[key])
end

-- === TWO SMALL PREDICATES THIS FILE OWNS ITS OWN COPY OF ===================
-- Same shape as aa/systems/defend.lua and aa/systems/combat.lua's own copies
-- -- see the file header for why duplicating these few lines is this
-- codebase's established pattern rather than a shared utility.

local function playerHasHostileTarget()
    if not AA.SafeBool(false, UnitExists, "target") then return false end
    if not AA.SafeBool(false, UnitCanAttack, "player", "target") then return false end
    if AA.SafeBool(true, UnitIsDeadOrGhost, "target") then return false end
    return true
end

local function isDead(obj)
    local dead = false
    pcall(function() dead = obj.dead and true or false end)
    return dead
end

local function pointerOf(obj)
    if type(obj) ~= "table" then return nil end
    return rawget(obj, "truePointer") or rawget(obj, "pointer")
end

-- The write itself. Same primitive as Defend:_target and
-- aa/ui/panels/objects.lua's targetObject -- see the file header.
local function writeTarget(obj)
    local ptr = pointerOf(obj)
    if ptr == nil then return false end
    local native = (AA.Native and AA.Native.TargetUnit)
    if type(native) == "function" then
        local ok = pcall(native, ptr)
        return ok and true or false
    end
    local ok, done = pcall(function()
        if type(obj.setTarget) ~= "function" then return false end
        return obj.setTarget() and true or false
    end)
    return (ok and done) and true or false
end

-- === SMALL SHARED HELPERS FOR TYPES 2/3/19 ==================================
-- Kept as plain local functions (no `self`) so they add nothing to any
-- method's own local/upvalue count -- see the file header on the 200-local
-- ceiling.

local function inCombatNow()
    if not (AA.Threat and type(AA.Threat.IsInCombat) == "function") then return false end
    local ok, fighting = pcall(function() return AA.Threat:IsInCombat() end)
    return ok and fighting and true or false
end

-- "Did the objective move" between two AA.QuestRead:Objectives() reads.
-- Fulfilled going up, or finished flipping false->true, both count; anything
-- else (including a shrunk or malformed read) counts as no progress, which
-- is the fail-safe direction -- see the file header.
local function objectivesAdvanced(before, after)
    if type(after) ~= "table" then return false end
    for i = 1, #after do
        local a = after[i]
        if type(a) == "table" then
            local b = type(before) == "table" and before[i]
            local bf = (type(b) == "table" and tonumber(b.fulfilled)) or 0
            local af = tonumber(a.fulfilled) or 0
            if af > bf then return true end
            local wasFinished = type(b) == "table" and b.finished
            if a.finished and not wasFinished then return true end
        end
    end
    return false
end

-- The ONLY place this file reads quest objective progress -- always through
-- the laundered facade, never C_QuestLog directly, matching the project
-- rule ([WQ-10]) that aa/systems/quest_read.lua is the sole reader.
local function readObjectives(questId)
    if not (AA.QuestRead and type(AA.QuestRead.Objectives) == "function") then return {} end
    local ok, objs = pcall(function() return AA.QuestRead:Objectives(questId) end)
    if not ok or type(objs) ~= "table" then return {} end
    return objs
end

-- Best-effort "accept the gossip" for a TalkTo objective: if the NPC's
-- gossip offers this exact quest as an active or available option, select
-- it. Entirely best-effort and pcall-guarded throughout -- a gossip flow
-- that needs a different click, or none at all, is not an error, and this
-- module never decides quest completion from whether this ran (see the file
-- header: only AA.QuestRead:Objectives() numbers decide that).
local function attemptGossipAccept(questId)
    local gi = C_GossipInfo
    if type(gi) ~= "table" then return end
    local function trySelect(getFn, selectFn)
        if type(getFn) ~= "function" or type(selectFn) ~= "function" then return false end
        local ok, list = pcall(getFn)
        if not ok or type(list) ~= "table" then return false end
        for i = 1, #list do
            local q = list[i]
            if type(q) == "table" and tonumber(q.questID) == questId then
                pcall(selectFn, i)
                return true
            end
        end
        return false
    end
    if trySelect(gi.GetActiveQuests, gi.SelectActiveQuest) then return end
    trySelect(gi.GetAvailableQuests, gi.SelectAvailableQuest)
end

-- AA.Interact preset builders. `name` is always the EXACT name of the
-- id-verified candidate this module already found -- see the file header on
-- why that is enough to reach a creature too, via Interact's own FindFar
-- fallback.
local function gameObjectSpec(name)
    -- No frame reliably opens for an arbitrary quest gameobject (lever,
    -- device, shrine...). Same shape as interact.lua's forge/anvil presets:
    -- "arrival + a clean interact is all we can prove" -- objective progress
    -- is what actually decides success here, not a confirm frame.
    return { name = name, confirm = nil, label = "(no frame)" }
end

local function talkToSpec(name)
    return {
        name = name,
        confirm = function() return GossipFrame and GossipFrame:IsShown() end,
        label = "GossipFrame",
    }
end

function WQWork:_now()
    if type(GetTime) == "function" then
        local ok, t = pcall(GetTime)
        if ok and type(t) == "number" then return t end
    end
    return 0
end

-- === TARGET ID SETS =========================================================
-- Built once per entry and cached on it -- entry is the FSM's own per-quest
-- scratch table (world_quests.lua already stashes travelState,
-- objectivesSnapshot etc. on it the same way).

-- type 0 (Monster) and type 1 (Item) share ONE id set: type 1 objectives
-- carry a creature id too -- the item drops from the mob -- so both types
-- feed the SAME kill-target set; the item is collected by looting the
-- corpse, not by a separate acquisition step.
function WQWork:_idSet(entry)
    local cached = entry._wqIds
    if cached then return cached end
    local ids, hasItem = {}, false
    local objs = entry.pack and entry.pack.o
    if type(objs) == "table" then
        for i = 1, #objs do
            local o = objs[i]
            if type(o) == "table" and (o.t == 0 or o.t == 1) then
                local id = tonumber(o.id)
                if id then ids[id] = true end
                if o.t == 1 then hasItem = true end
            end
        end
    end
    entry._wqIds = ids
    entry._wqHasItem = hasItem
    return ids
end

-- Generalised single-type id set for types 2 and 3, cached per type on the
-- entry so a mixed-type future does not collide with the 0/1 cache above.
function WQWork:_idSetForType(entry, wantType)
    local cacheField = "_wqIdsT" .. tostring(wantType)
    local cached = entry[cacheField]
    if cached then return cached end
    local ids = {}
    local objs = entry.pack and entry.pack.o
    if type(objs) == "table" then
        for i = 1, #objs do
            local o = objs[i]
            if type(o) == "table" and o.t == wantType then
                local id = tonumber(o.id)
                if id then ids[id] = true end
            end
        end
    end
    entry[cacheField] = ids
    return ids
end

-- === LOOTING =================================================================
-- Item objectives need AA.Looting armed -- see aa/systems/looting.lua. It is
-- a standing system (its own OnUpdate ticker, gated on looting.enabled and
-- AA.running), not something this module starts or stops; "ensure active"
-- means checking it is not disabled and saying so ONCE if it is, never
-- silently overriding the user's own setting.
function WQWork:_ensureLooting(entry)
    if not AA.Looting then
        if not entry._wqLootWarned then
            entry._wqLootWarned = true
            AA.Log:Warn("WQWork", "quest %d: item objective present but "
                .. "AA.Looting is not loaded, so drops will not be collected",
                entry.questId)
        end
        return
    end
    local enabled = true
    if AA.Config and type(AA.Config.Get) == "function" then
        local ok, v = pcall(function() return AA.Config:Get("looting.enabled", true) end)
        if ok and v == false then enabled = false end
    end
    if not enabled and not entry._wqLootWarned then
        entry._wqLootWarned = true
        AA.Log:Warn("WQWork", "quest %d: item objective present but looting "
            .. "is disabled in Settings, so the drop may not be collected",
            entry.questId)
    end
end

-- === CANDIDATE SEARCH ========================================================
-- Restricted to `ids` and nothing else -- no proximity widening, no "nearest
-- hostile"/"nearest object" fallback. `bucket` picks the AA.ObjectManager
-- list to search: "enemies" for combat (the engine's hostile-and-attackable
-- bucket, which is what makes an out-of-combat, unattackable object
-- correctly invisible here), "gameobjects" for type 2, "units" (the
-- catch-all friendly-NPC bucket aa/systems/object_manager.lua's
-- NearestService also reads) for type 3.
function WQWork:_findCandidateIn(bucket, ids)
    if not (AA.ObjectManager and type(AA.ObjectManager.Nearest) == "function") then
        return nil
    end
    local ok, obj, dist = pcall(function()
        return AA.ObjectManager:Nearest(bucket, function(o)
            if type(o) ~= "table" then return false end
            local id = tonumber(o.id)
            if not id or not ids[id] then return false end
            return not isDead(o)
        end)
    end)
    if not ok then return nil end
    return obj, dist
end

function WQWork:_findCandidate(ids)
    return self:_findCandidateIn("enemies", ids)
end

-- === THE NAME-MATCHED TWIN, FOR LIVE-SYNTHESISED RECORDS ONLY ===============
--
-- READ THE SEAM RULE BEFORE TOUCHING THIS. The id restriction above is not a
-- performance detail, it is the whole reason the offline pipeline exists (see
-- the file header on V1's +100-score-within-60-yards kill handler). It is NOT
-- weakened here and must never be: a PACK record still matches on
-- record.o[i].id and on nothing else.
--
-- This second finder exists only because a record synthesised from the live
-- API (aa/systems/wq_live.lua) has no ids AT ALL to match on -- the client
-- gives objective targets as prose. Which finder runs is decided ONCE, at the
-- top of Tick, from entry.pack.live -- never from "this objective happens to
-- have no id", which would let a pack record with a data gap slide into the
-- loose path. A pack record can never reach this function.
--
-- The matching technique itself is the one already proven in this repo:
-- aa/systems/quest_engine.lua's _doClickObject matches objective text against
-- nearby object names through the same OM:Nearest predicate. WQLive.Matches
-- is where the normalisation lives, beside the extractor that produced the
-- phrase.
function WQWork:_findCandidateNamed(bucket, names)
    if not (AA.ObjectManager and type(AA.ObjectManager.Nearest) == "function") then
        return nil
    end
    if not (AA.WQLive and type(AA.WQLive.Matches) == "function") then
        return nil
    end
    local matches = AA.WQLive.Matches
    local ok, obj, dist = pcall(function()
        return AA.ObjectManager:Nearest(bucket, function(o)
            if type(o) ~= "table" then return false end
            local n = o.name
            if type(n) ~= "string" or n == "" then return false end
            if isDead(o) then return false end
            for i = 1, #names do
                if matches(n, names[i]) then return true end
            end
            return false
        end)
    end)
    if not ok then return nil end
    return obj, dist
end

-- The live counterpart of _idSet/_idSetForType: the objective NAMES for a set
-- of packed types, taken only from objectives that carry a name AND no id.
-- Returns an array (order is the objective order), cached on the entry the
-- same way the id sets are.
function WQWork:_nameSet(entry, wantTypes, cacheField)
    local cached = entry[cacheField]
    if cached then return cached end
    local names = {}
    local objs = entry.pack and entry.pack.o
    if type(objs) == "table" then
        for i = 1, #objs do
            local o = objs[i]
            if type(o) == "table" and wantTypes[o.t] and o.id == nil
               and type(o.name) == "string" and o.name ~= "" then
                names[#names + 1] = o.name
            end
        end
    end
    entry[cacheField] = names
    return names
end

function WQWork:_liveObjPos(obj)
    local x, y, z
    local ptr = pointerOf(obj)
    if ptr and type(Host.ObjectPosition) == "function" then
        local ok, a, b, c = pcall(Host.ObjectPosition, ptr)
        if ok and type(a) == "number" then x, y, z = a, b, c end
    end
    if type(x) ~= "number" then
        pcall(function() x, y, z = obj.x, obj.y, obj.z end)
    end
    if type(x) ~= "number" then return nil end
    return x, y, z
end

-- === POSITION RESOLUTION =====================================================
-- Cached on the entry: the pack is static data, so re-deriving it every tick
-- (including a TraceLine probe) buys nothing.
--
-- `types` is a set of objective-type numbers whose `.c` counts as this
-- entry's centre -- {[0]=true,[1]=true} for combat, {[2]=true}/{[3]=true}
-- for the interact types. Type 19 does NOT go through this generalised
-- resolver -- see _resolveType19Centre and the file header on why its
-- fallback chain is deliberately shorter.
local COMBAT_CENTRE_TYPES     = { [0] = true, [1] = true }
local GAMEOBJECT_CENTRE_TYPES = { [2] = true }
local TALKTO_CENTRE_TYPES     = { [3] = true }
local TYPE19_CENTRE_TYPES     = { [19] = true }

local function firstObjectiveCentreOfTypes(record, types)
    local objs = record and record.o
    if type(objs) ~= "table" then return nil end
    for i = 1, #objs do
        local o = objs[i]
        if type(o) == "table" and types[o.t] then
            local c = o.c
            if type(c) == "table" and type(c[1]) == "number" and type(c[2]) == "number" then
                return c[1], c[2], c[3]
            end
        end
    end
    return nil
end

-- Ground probe, same technique as aa/scripts/gatherer/script.lua's
-- resolveGroundZ: a tall TraceLine, since the map API and
-- aa/systems/navigation.lua both have no height-resolution call of their
-- own. The player's live z is the fallback reference, not the answer -- it
-- is only ever returned as-is when TraceLine itself is unavailable. Shared
-- by every centre resolver in this file (combat, types 2/3, and type 19).
function WQWork:_resolveGroundZ(wx, wy)
    local refZ = 0
    if AA.ObjectManager and type(AA.ObjectManager.GetPlayerPosition) == "function" then
        local ok, _, _, pz = pcall(function() return AA.ObjectManager:GetPlayerPosition() end)
        if ok and type(pz) == "number" then refZ = pz end
    end
    local gz
    local unlock, trace = (AA.Host and AA.Host.Unlock), Host.TraceLine
    if type(unlock) == "function" and type(trace) == "function" then
        local ok, _, _, hz = pcall(unlock, trace, wx, wy, refZ + 300, wx, wy, refZ - 300, 0x111)
        if ok and type(hz) == "number" then gz = hz end
    end
    return gz or refZ
end

-- Objective centre first (an objective legitimately carries none), then the
-- quest-level centre, then a live AA.QuestRead:Location read -- the same
-- three-step fallback aa/systems/world_quests.lua uses for queue ordering,
-- kept as its own copy here because this one also fixes the z=0 case that
-- module does not. Used by combat (types 0/1) and by types 2/3 -- NOT by
-- type 19, which has its own stricter resolver.
function WQWork:_resolveCentre(entry, types)
    if entry._wqCentreDone then return entry._wqCentre end
    entry._wqCentreDone = true

    local x, y, z = firstObjectiveCentreOfTypes(entry.pack, types or COMBAT_CENTRE_TYPES)
    if not x then
        local qc = entry.pack and entry.pack.c
        if type(qc) == "table" and type(qc[1]) == "number" and type(qc[2]) == "number" then
            x, y, z = qc[1], qc[2], qc[3]
        end
    end
    if not x then
        local lx, ly = AA.QuestRead:Location(entry.questId, entry.uiMapId)
        if type(lx) == "number" and type(ly) == "number" then
            x, y, z = lx, ly, nil
        end
    end
    if not x then
        entry._wqCentre = nil
        return nil
    end

    if type(z) ~= "number" or z == 0 then
        z = self:_resolveGroundZ(x, y)
    end

    entry._wqCentre = { x = x, y = y, z = z }
    return entry._wqCentre
end

-- Type 19's own resolver -- STRICT, deliberately shorter than _resolveCentre
-- above. See the file header: a type-19 objective with no `c` is a pipeline
-- regression (the merge stage guarantees one), not a normal gap, so this
-- does NOT fall back to the quest-level centre or AA.QuestRead:Location --
-- doing so would mask the regression instead of surfacing it as unworkable.
function WQWork:_resolveType19Centre(entry)
    if entry._wqCentre19Done then return entry._wqCentre19 end
    entry._wqCentre19Done = true

    local x, y, z = firstObjectiveCentreOfTypes(entry.pack, TYPE19_CENTRE_TYPES)
    if not x then
        entry._wqCentre19 = nil
        return nil
    end

    if type(z) ~= "number" or z == 0 then
        z = self:_resolveGroundZ(x, y)
    end

    entry._wqCentre19 = { x = x, y = y, z = z }
    return entry._wqCentre19
end

-- === MOVEMENT =================================================================
-- Generation-stamped, matching aa/systems/interact.lua: a Reset() between
-- issuing this move and the callback firing must not act on stale state.
function WQWork:_moveTo(x, y, z)
    if not (AA.Navigation and type(AA.Navigation.MoveTo) == "function") then return end
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return end
    local gen = self._gen
    AA.Navigation:MoveTo(x, y, z, function(ok, why)
        if self._gen ~= gen then return end
        if not ok then
            AA.Log:Debug("WQWork", "travel issue: %s", tostring(why))
        end
    end, nil, { owner = "travel" })
end

-- === [DNT] REPORTING (combat: types 0/1) =====================================
-- Logs ONCE per entry, not per tick. Returns whether the search has now run
-- long enough to call this "the stall path" -- see the file header.
function WQWork:_reportSearch(entry)
    local now = self:_now()
    entry._wqSearchStart = entry._wqSearchStart or now
    local timedOut = (now - entry._wqSearchStart) >= cfg("target_search_sec")
    if timedOut and not entry._wqSearchWarned then
        entry._wqSearchWarned = true
        AA.Log:Debug("WQWork", "quest %d: objective ids not found within %ds. "
            .. "Likely a [DNT] credit token with no attackable spawn; letting "
            .. "the FSM's stall valve handle it", entry.questId,
            cfg("target_search_sec"))
    end
    return timedOut
end

-- Same shape for types 2/3, neutral wording -- "DNT credit token" is a
-- kill-credit concept and would be a wrong label for an unfound object or
-- NPC (it may simply be out of the object manager's range yet).
function WQWork:_reportInteractSearch(entry, kindLabel)
    local now = self:_now()
    entry._wqSearchStart = entry._wqSearchStart or now
    local timedOut = (now - entry._wqSearchStart) >= cfg("target_search_sec")
    if timedOut and not entry._wqSearchWarned then
        entry._wqSearchWarned = true
        AA.Log:Debug("WQWork", "quest %d: %s objective ids not found within %ds, "
            .. "pathing to the objective centre and waiting", entry.questId,
            kindLabel, cfg("target_search_sec"))
    end
    return timedOut
end

-- === TYPES 2/3: HAND OFF TO AA.INTERACT ======================================
-- See the file header ("TYPES 2/3: REUSING AA.INTERACT") for why this is the
-- entire mechanism -- no travel, no ObjectInteract call, no confirm-frame
-- polling happens in this file; all of that is AA.Interact:Run's job.
function WQWork:_beginInteract(entry, obj, wantType, buildSpec)
    if not (AA.Interact and type(AA.Interact.Run) == "function") then
        if not entry._wqInteractWarned then
            entry._wqInteractWarned = true
            AA.Log:Warn("WQWork", "quest %d: AA.Interact not loaded, cannot interact",
                entry.questId)
        end
        return
    end
    local name
    pcall(function() name = obj.name end)
    if type(name) ~= "string" or name == "" then
        AA.Log:Debug("WQWork", "quest %d: candidate has no readable name, so it cannot be "
            .. "handed off to AA.Interact", entry.questId)
        return
    end

    local questId = entry.questId
    local before = readObjectives(questId)
    local spec = buildSpec(name)
    entry._wqInteracting = true
    local gen = self._gen

    AA.Interact:Run(spec, function(ok, why)
        -- Generation-stamped: a Reset() between issuing this and the
        -- callback firing must not act on stale state. See the file header.
        if self._gen ~= gen then return end
        entry._wqInteracting = false

        if ok and wantType == 3 then
            pcall(attemptGossipAccept, questId)
        end

        -- Never infer completion from a successful interact -- re-poll and
        -- let the numbers decide. See the file header.
        local after = readObjectives(questId)
        if ok and not objectivesAdvanced(before, after) then
            AA.Log:Debug("WQWork", "quest %d: interact confirmed but the objective "
                .. "did not advance yet, will retry (%s)", questId, tostring(why))
        elseif not ok then
            AA.Log:Debug("WQWork", "quest %d: interact failed: %s", questId, tostring(why))
        end
    end)
end

-- `names` is non-nil ONLY for a live-synthesised record -- see _tickCombat's
-- note and _findCandidateNamed's header. Nil for every pack record, which
-- keeps the id path below exactly as it was.
function WQWork:_tickInteract(entry, wantType, bucket, kindLabel, centreTypes, buildSpec, names)
    local ids
    if names then
        if #names == 0 then
            return true, "no interactable objective names"
        end
    else
        ids = self:_idSetForType(entry, wantType)
        if not next(ids) then
            return true, "no interactable objective ids"
        end
    end

    if inCombatNow() then
        entry._wqSearchStart = nil
        return true, "in combat"
    end

    -- An interact is already in flight for this entry (AA.Interact:Run is
    -- asynchronous) -- do not fire a second one on top of it.
    if entry._wqInteracting then
        return true, "interacting"
    end

    local obj
    if names then
        obj = self:_findCandidateNamed(bucket, names)
    else
        obj = self:_findCandidateIn(bucket, ids)
    end
    if not obj then
        local timedOut = self:_reportInteractSearch(entry, kindLabel)
        local centre = self:_resolveCentre(entry, centreTypes)
        if not centre then
            return false, "no position for this objective"
        end
        self:_moveTo(centre.x, centre.y, centre.z)
        if timedOut then
            return true, kindLabel .. " objective ids not found -- stalling"
        end
        return true, "searching -- path to centre and wait"
    end

    entry._wqSearchStart = nil
    entry._wqSearchWarned = false

    self:_beginInteract(entry, obj, wantType, buildSpec)
    return true, "interacting"
end

function WQWork:_tickGameObject(entry)
    return self:_tickInteract(entry, 2, "gameobjects", "gameobject",
        GAMEOBJECT_CENTRE_TYPES, gameObjectSpec)
end

function WQWork:_tickTalkTo(entry)
    return self:_tickInteract(entry, 3, "units", "talk-to",
        TALKTO_CENTRE_TYPES, talkToSpec)
end

-- === TYPE 19: AREA TRIGGER ENTER =============================================
-- No ids, by design -- see the file header. Path to the (strictly resolved)
-- centre and hold; completion is never decided here, only by
-- aa/systems/world_quests.lua polling AA.QuestRead:Objectives().
function WQWork:_tickAreaTrigger(entry)
    if inCombatNow() then
        return true, "in combat"
    end
    local centre = self:_resolveType19Centre(entry)
    if not centre then
        return false, "no position for this objective"
    end
    self:_moveTo(centre.x, centre.y, centre.z)
    return true, "traveling to area trigger centre"
end

-- === DISPATCH ================================================================
-- Which category of objective this entry's pack primarily needs worked.
-- Combat (types 0/1) is decided separately in Tick (it already has an id
-- set built for it); this only distinguishes among 2/3/19 once that set is
-- empty. Checked in a fixed order -- a quest with more than one supported
-- type present works the first one it finds, matching how types 0/1 are
-- already merged into a single combat pass rather than handled separately.
function WQWork:_primaryKind(entry)
    local objs = entry.pack and entry.pack.o
    if type(objs) ~= "table" then return nil end
    local has2, has3, has19 = false, false, false
    for i = 1, #objs do
        local o = objs[i]
        local t = type(o) == "table" and o.t
        if t == 2 then has2 = true
        elseif t == 3 then has3 = true
        elseif t == 19 then has19 = true
        end
    end
    if has2 then return "gameobject" end
    if has3 then return "talkto" end
    if has19 then return "areatrigger" end
    return nil
end

-- === COMBAT (types 0/1) ======================================================
-- `names` is non-nil ONLY for a live-synthesised record and selects the
-- name-matched finder instead of the id-matched one -- see
-- _findCandidateNamed's header and the seam in Tick. For every pack record
-- it is nil and this function is byte-for-byte the behaviour it always had.
function WQWork:_tickCombat(entry, ids, names)
    if entry._wqHasItem then self:_ensureLooting(entry) end

    -- Never drive movement or retargeting while genuinely fighting -- the
    -- rotation and aa/systems/defend.lua own that ground the instant combat
    -- is real, the same rule aa/systems/world_quests.lua's own combat edge
    -- applies to travel.
    if AA.Threat and type(AA.Threat.IsInCombat) == "function" then
        local ok, inCombat = pcall(function() return AA.Threat:IsInCombat() end)
        if ok and inCombat then
            entry._wqSearchStart = nil
            return true, "in combat"
        end
    end

    -- Never overrule a target -- ours or Defend's own vacuum fill. See the
    -- file header.
    if playerHasHostileTarget() then
        entry._wqSearchStart = nil
        return true, "target held"
    end

    local obj, dist
    if names then
        obj, dist = self:_findCandidateNamed("enemies", names)
    else
        obj, dist = self:_findCandidate(ids)
    end
    if not obj then
        local timedOut = self:_reportSearch(entry)
        local centre = self:_resolveCentre(entry)
        if not centre then
            return false, "no position for this objective"
        end
        self:_moveTo(centre.x, centre.y, centre.z)
        if timedOut then
            return true, "objective ids not found (likely a DNT credit token) -- stalling"
        end
        return true, "searching -- path to centre and wait"
    end

    entry._wqSearchStart = nil
    entry._wqSearchWarned = false

    dist = tonumber(dist)
    if dist and dist > ENGAGE_RANGE then
        local ox, oy, oz = self:_liveObjPos(obj)
        if ox then self:_moveTo(ox, oy, oz) end
        return true, "approaching"
    end

    if writeTarget(obj) then
        return true, "engaging"
    end
    return true, "target write failed -- will retry"
end

-- === LIVE-SYNTHESISED RECORDS ================================================
-- The name-matched mirror of the dispatch below, reached only from the seam
-- in Tick. Same order (combat, then gameobject, then talk-to) and the same
-- handlers -- only the candidate FINDER differs, and type 19 is absent
-- because aa/systems/wq_live.lua never synthesises one (it has no id and no
-- name; its whole meaning is a coordinate, which live data does not give
-- per-objective).
local LIVE_COMBAT_TYPES = { [0] = true, [1] = true }

function WQWork:_tickLive(entry)
    local combat = self:_nameSet(entry, LIVE_COMBAT_TYPES, "_wqNamesCombat")
    if #combat > 0 then
        return self:_tickCombat(entry, nil, combat)
    end

    local objects = self:_nameSet(entry, GAMEOBJECT_CENTRE_TYPES, "_wqNamesT2")
    if #objects > 0 then
        return self:_tickInteract(entry, 2, "gameobjects", "gameobject",
            GAMEOBJECT_CENTRE_TYPES, gameObjectSpec, objects)
    end

    local talk = self:_nameSet(entry, TALKTO_CENTRE_TYPES, "_wqNamesT3")
    if #talk > 0 then
        return self:_tickInteract(entry, 3, "units", "talk-to",
            TALKTO_CENTRE_TYPES, talkToSpec, talk)
    end

    return true, "no live objective names"
end

-- === THE TICK =================================================================
function WQWork:Tick(entry)
    if type(entry) ~= "table" or type(entry.pack) ~= "table" then
        return false, "bad entry"
    end

    -- === THE SEAM. Decided ONCE, from the record's own provenance flag, and
    -- never from whether an objective happens to carry an id. A pack record
    -- goes down the strict id path below and can never reach the name path;
    -- a live-synthesised record goes down the name path and can never reach
    -- the id path (it has no ids). Keeping the choice here, on one line and
    -- on one field, is what makes "the id rule is not weakened for pack
    -- records" checkable rather than asserted. See _findCandidateNamed's
    -- header and aa/systems/world_quests.lua's admission seam.
    if entry.pack.live == true then
        return self:_tickLive(entry)
    end

    local ids = self:_idSet(entry)
    if next(ids) then
        return self:_tickCombat(entry, ids)
    end

    local kind = self:_primaryKind(entry)
    if kind == "gameobject" then return self:_tickGameObject(entry) end
    if kind == "talkto" then return self:_tickTalkTo(entry) end
    if kind == "areatrigger" then return self:_tickAreaTrigger(entry) end

    -- Nothing this module's types can act on -- either a data gap or a
    -- quest whose only objective carries no id and is not type 19.
    return true, "no killable objective ids"
end

function WQWork:Reset()
    self._gen = (self._gen or 0) + 1
end

AA.WQWork = WQWork
return WQWork
