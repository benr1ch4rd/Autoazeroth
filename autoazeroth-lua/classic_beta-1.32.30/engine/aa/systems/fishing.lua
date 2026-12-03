-- aa/systems/fishing.lua
-- AA.Fishing -- pool-hunting fishing bot.
--
-- Ported from V1 (engine/systems/fishing.lua, 1,326 lines) with two features
-- MERGED IN from a fishing bundle, on the owner's instruction.
--
-- === WHY V1'S AND NOT the engine's ============================================
--
-- The imported fishing routine is a stand-here-and-fish
-- loop: cast, watch the bobber, click on the splash, loot. V1's is a bot -- it
-- FINDS pools by name pattern, travels to them, solves where on the shore to
-- stand, faces the water, blacklists pools it cannot reach, and takes breaks so
-- pools respawn. Nearly four times the code and the difference is all the hard
-- parts.
--
-- === WHAT WAS MERGED FROM the engine's =========================================
--
--   1. GUID fallback on bobber ownership. V1 already had ownership -- and its
--      design is the better one, because it distinguishes "ownership is
--      unreadable on this build" (fall back to nearest) from "readable and none
--      are mine" (take none, someone else is fishing here). What it lacked is
--      the engine's second comparison: creator.guid == player.guid, for when the
--      pointer/isUnit test does not match but the GUID does. See _findBobber.
--   2. Fishing NPC lookup, which V1 has no equivalent of at all. See
--      Fishing:FindFishingNpc.
--
-- === THE V2 SHAPE BUG, FIXED ON THE WAY IN ===============================
--
-- V1 read AA.ObjectManager.gameobjects entries as { object = <ptr>, distance = n }
-- -- 14 sites. V2's buckets hand back engine OBJECT TABLES, where the pointer is
-- `.pointer` and there is no `.object` at all. Porting that verbatim is exactly
-- what left the Gatherer unable to see a single node on 2026-08-03. Every native
-- call here goes through the accessors below, which handle both shapes.
-- Fishing engine, driven as a BUILT-IN SCRIPT (ScriptManager slug "__fishing__").
-- Load the Fishing script in the Scripts tab, then press the global START button:
-- it casts Fishing (131474), finds your bobber, clicks it the instant a fish bites,
-- and repeats until you STOP or your bags are full.
--
-- The loop is CHANNEL-DRIVEN: UnitChannelInfo("player") is the source of truth for
-- "am I currently fishing". This avoids the cast-spam storm of the old state machine.
--
-- Loaded at boot but NOT a member of AA.systems; a watcher frame gates the loop on
-- (active script == Fishing) + AA.running + not paused.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or Host.issecretvalue
    if f then return f(...) end
    return false
end
local function ObjectBoundingRadius(...)
    local f = (AA and AA.Native and AA.Native.ObjectBoundingRadius) or Host.ObjectBoundingRadius
    return f(...)
end

-- The slug ScriptManager derives for a FOLDER script is "<dir>/" --
-- script_manager.lua:257. V1's "__fishing__" was never reachable here, so the
-- active-script gate below could never be satisfied and the engine would have
-- refused to run no matter what.
local FISHING_SLUG = "fishing/"
-- === FISHING IS RANKED, SO ITS SPELL ID MOVES WITH THE PLAYER ============
--
-- This was a single `FISHING_SPELL_ID = 131474`, which is RETAIL's id. Owner
-- report 2026-09-26: "fishing.. depending on the players profession level, the
-- spell id changes". Correct -- vanilla fishing is FOUR separate spells, all
-- named "Fishing", and you know exactly the one matching your skill.
--
-- MEASURED on the live 1.60 client (Bigger, fishing ~75, pole equipped):
--
--     C_Spell.GetSpellInfo(131474)    -> nil        the retail id is dead here
--     _G.GetSpellInfo                 -> nil        the old global is gone
--     IsSpellKnown(7620  Apprentice)  -> false
--     IsSpellKnown(7731  Journeyman)  -> TRUE
--     IsSpellKnown(7732  Expert)      -> false
--     IsSpellKnown(18248 Artisan)     -> false
--     C_Spell.GetSpellInfo("Fishing") -> id = 7731  resolves to the KNOWN rank
--
-- Our own capture doc already held the proof and nobody spotted it: it records
-- 7620 as known on the character captured 2026-09-21 and this one knows 7731
-- (MD/classic_beta/captures/gathering-professions.md).
--
-- HIGHEST FIRST, then retail's. Ranks replace each other, so exactly one is ever
-- known -- but ordering highest-first means that if a build ever did keep the
-- lower ranks in the book we still cast the best one.
--
-- Skill level is NOT a usable route to this: GetNumSkillLines() answers 0 on
-- this client and a GetNumSpellTabs sweep finds 0 slots, both measured. Ask
-- IsSpellKnown per id instead.
local FISHING_SPELL_IDS = {
    131474,   -- retail
    18248,    -- Artisan
    7732,     -- Expert
    7731,     -- Journeyman
    7620,     -- Apprentice
}

-- === OBJECT ACCESSORS ====================================================
--
-- V2 hands back engine object TABLES; V1 handed back { object = ptr }. Natives
-- want the POINTER and reject the table silently -- ObjectName(table) is nil
-- where ObjectName(pointer) is the real name. Both shapes are accepted so this
-- file cannot be broken again by whichever one it is handed.
local function objPtr(o)
    if type(o) == "table" then return o.pointer or o.object end
    return o
end

local function objDist(o)
    if type(o) == "table" then
        local d
        pcall(function() d = o.distance end)
        d = AA.UnwrapNum and AA.UnwrapNum(d) or d
        if type(d) == "number" then return d end
    end
    return nil
end

local function objExists(o)
    local p = objPtr(o)
    if p == nil then return false end
    local ok, r = pcall(Host.ObjectExists, p)
    return ok and r and true or false
end

-- V1 had AA.ObjectManager:GetPlayer(); V2 has no such method. Every caller
-- wanted the player's OBJECT POINTER -- for ObjectCreator comparison and
-- ObjectFacing -- which is exactly what the bare native returns.
local function playerObject()
    local p
    pcall(function() p = Host.Object("player") end)
    return p
end

-- Does this gameobject match a name-substring list or an entry-id set?
--
-- Shared by the swarm scan and the fished-up-chest scan, which need exactly the
-- same test against different lists: id first (locale-proof), then lowercase
-- name substring. Both readers are pcall-guarded because ObjectName can come
-- back SECRET under ForceTaint_Strong, and a bare compare on one of those
-- throws rather than returning false.
-- THE HARVESTED TABLE IS CONSULTED FIRST, AND IT IS OPTIONAL.
--
-- aa/data/fishing_pools.lua (AA.FishingPools) carries 233 fishing-node entry ids
-- and exact names harvested from Wowhead 2026-09-12, every one tagged with the
-- expansion it was added in (P.expansion / P.byExpansion). It exists because the
-- hand-typed `swarm_names` list (11 substrings, REMOVED 2026-09-13) could never
-- have matched most pools: the real names include "Floating Debris", "Schooner
-- Wreckage", "Pure Water" and "Frenzied Fish", none of which contain "pool",
-- "school" or "swarm". Pool templates are SERVER-SIDE so they are not in the
-- client DB2 extract (build_69273: gameobjects.csv has zero TypeID 25 rows and
-- does not carry 540485/540501/547481 despite reaching id 676329).
--
-- OPTIONAL, DELIBERATELY. `AA.FishingPools` may be nil -- an older engine bundle
-- will not have the data file -- so every read is guarded and we fall through to
-- the sub-type check. It is an ADDITIONAL source, never a whitelist: its header now
-- records a COMPLETE category listing (233 rows, all type 25, one request),
-- so absent from it means NOT KNOWN YET, never NOT A POOL. Rejecting an object
-- because it is missing here would reintroduce the bug this data fixes.
--
-- FOURTH SOURCE, AND THE ONLY ONE THAT CANNOT GO STALE: the object's own
-- GameObject SUB-TYPE. The unlocker enum has FishingNode = 17 and FishingHole =
-- 25 (MD/03-api/unlocker-apis.md [UNL-3.12]), so a pool can be recognised with no
-- id table, no name list and no harvest at all -- a pool added in a patch tomorrow
-- matches on the day it ships. This is what the 211-entry harvest was a stand-in
-- for; it is kept BELOW this check because a table lookup is cheap and certain
-- where the native is available.
--
-- Guarded three ways, because getting this wrong is worse than not having it:
--   * the native may not exist on this unlocker -> type-check, no opinion if absent;
--   * "GameObjectType returns junk on anything that is not a gameobject" -- gate on
--     ObjectType == 8 first ([V2SYS-7]);
--   * it stays ADDITIVE. A type that is not 25 falls through to the id/name
--     checks; it never rejects. Same rule as the harvest: not matching here means
--     NOT KNOWN, never NOT A POOL.
--
-- *** 17 IS THE BOBBER, NOT A POOL (MEASURED LIVE 2026-09-14). ***
-- GameObject type 17 FishingNode is the FISHING BOBBER the cast spawns; 25
-- FishingHole is the pool. Accepting 17 made the bot CLAIM ITS OWN BOBBER as the
-- pool: bridge read `claim=Fishing Bobber id=35591 ot=8 gt=17 mine=true`, bobber
-- 0.00yd from "pool centre" -- so the landing check could never fail (the owner's
-- "not detecting that the bobber does not land IN the pool"), and every cast's
-- old bobber vanishing read as "pool despawned" and re-claimed the next bobber, so
-- a real pool going away was never the thing being watched ("not detecting that
-- the pool has gone"). objIsPool now rejects type 17 and anything WE created
-- before any other test.
local GO_TYPE_FISHING_NODE = 17   -- the bobber
local GO_TYPE_FISHING_HOLE = 25   -- the pool
local BOBBER_ENTRY_ID = 35591     -- "Fishing Bobber", measured live 2026-09-14

local function goType(obj)
    if type(Host.GameObjectType) ~= "function" or type(Host.ObjectType) ~= "function" then
        return nil
    end
    local ot
    if not pcall(function() ot = Host.ObjectType(obj) end) then return nil end
    if tonumber(ot) ~= 8 then return nil end            -- not a GameObject: junk follows
    local gt
    if not pcall(function() gt = Host.GameObjectType(obj) end) then return nil end
    return tonumber(gt)
end

-- A bobber -- ours or anyone's -- is never a pool. Type 17, the bobber entry id,
-- or an object whose creator is the player.
local function objIsBobber(obj, oid)
    if oid == BOBBER_ENTRY_ID then return true end
    if goType(obj) == GO_TYPE_FISHING_NODE then return true end
    local mine = false
    pcall(function()
        local me = Host.Object("player")
        local cr = Host.ObjectCreator(obj)
        mine = (me ~= nil and cr ~= nil and cr == me) and true or false
    end)
    return mine
end

local function objIsPoolByType(obj)
    return goType(obj) == GO_TYPE_FISHING_HOLE           -- 25 only; 17 is the bobber
end

-- GENERIC name-substring / explicit-id matcher. Used ONLY for fished-up chests
-- now. It used to also answer "is this a pool" (the harvest + sub-type checks
-- lived in here), which meant the CHEST scan -- which calls it with chest names
-- -- also accepted every fishing pool as a chest candidate. Split 2026-09-13
-- when the pool half moved to objIsPool below.
local function objMatches(obj, names, idSet)
    local okId, oid = pcall(Host.ObjectId, obj)
    if okId and oid and idSet and idSet[oid] then return true end
    local okName, name = pcall(Host.ObjectName, obj)
    if okName and type(name) == "string" and type(names) == "table" then
        local low = name:lower()
        for _, pat in ipairs(names) do
            if type(pat) == "string" and pat ~= "" and low:find(pat:lower(), 1, true) then
                return true
            end
        end
    end
    return false
end

-- IS THIS A FISHING POOL, and is it one the user switched OFF?
--
-- Identity (owner 2026-09-13: "fully remove swarm object ids, we have all this
-- data now in lists"): the pool is known by OBJECT ID or EXACT NAME from the
-- Fishing Pools list (AA.Lists "fishing_pools", the user's active profile) or the
-- harvest it is projected from (AA.FishingPools), or it is recognised by its
-- GameObject sub-type 25/17. The hand-typed swarm_names substrings and
-- swarm_ids are GONE. Absent from the data still means NOT KNOWN YET, never NOT
-- A POOL -- a type-matched pool nobody has catalogued is fished.
--
-- Returns isPool, objectId (nil when unreadable), resolved-by-name id.
local function objIsPool(obj)
    local oid
    local okId, v = pcall(Host.ObjectId, obj)
    if okId and type(v) == "number" then oid = v end
    if objIsBobber(obj, oid) then return false, oid end
    local FP = AA.FishingPools
    if oid then
        if type(FP) == "table" and type(FP.byId) == "table" and FP.byId[oid] then
            return true, oid
        end
        local L = AA.Lists
        if L and L.Entries then
            local rows
            pcall(function() rows = L:Entries("fishing_pools") end)
            if type(rows) == "table" and (rows[oid] or rows[tostring(oid)]) then
                return true, oid
            end
        end
    end
    if objIsPoolByType(obj) then return true, oid end
    local okName, name = pcall(Host.ObjectName, obj)
    if okName and type(name) == "string" and type(FP) == "table" and type(FP.byName) == "table" then
        local nid = FP.byName[name:lower()]
        if nid then return true, oid or nid end
    end
    return false, oid
end

-- Disabled = the per-character set the panel's Swarm Names filter writes
-- (fishing.swarm_disabled, object id -> true), OR a Fishing Pools list row the
-- user set enabled = false in the Lists panel. Both are "the user switched this
-- pool off"; neither can switch ON a pool the other switched off.
local function poolDisabled(oid)
    if not oid then return false end
    local set = AA.Config and AA.Config:Get("fishing.swarm_disabled", nil)
    if type(set) == "table" and (set[oid] or set[tostring(oid)]) then return true end
    local L = AA.Lists
    if L and L.Entries then
        local row
        pcall(function()
            local rows = L:Entries("fishing_pools")
            row = rows and (rows[oid] or rows[tostring(oid)])
        end)
        if type(row) == "table" and row.enabled == false then return true end
    end
    return false
end

local function objName(o)
    local n
    pcall(function() n = Host.ObjectName(objPtr(o)) end)
    if type(n) == "string" then return n end
    if type(o) == "table" then
        pcall(function() n = o.name end)
        if type(n) == "string" then return n end
    end
    return nil
end

-- === SWARM BLACKLIST (AA.Blacklist is OPTIONAL -- today it is always absent) =
--
-- Measured 2026-08-18: grepping "AA.Blacklist *=" across aa/, boot.lua and
-- adapters/ returns ZERO hits. Nothing in the engine ever defines it, so
-- AA.Blacklist is nil on every run. _scanForSwarm and _abandonSwarm called it
-- UNGUARDED, which is "attempt to index a nil value (field 'Blacklist')" the
-- moment swarm mode picks or releases a pool; _onUnfishableSpot below already
-- guarded it, so the nil-able shape was known and those two sites were missed.
--
-- A bare nil-guard is not enough on its own. With Add() silently no-opping, a
-- swarm we just abandoned (unreachable / ninja'd / out of miss budget) is still
-- the nearest match on the very next scan, so we re-claim it, fail the same
-- way, and loop -- exactly what the ttl exists to prevent. So: prefer an
-- engine-wide AA.Blacklist if one ever appears, otherwise fall back to this
-- file-local TTL store, which is all the swarm path needs (kind + key + expiry).
--
-- Polarity matters on the QUERY side: "no blacklist available" has to mean NOT
-- blacklisted, i.e. the pool is still a candidate. Failing closed there would
-- make _scanForSwarm reject every pool and swarm mode would find nothing.
local swarmBlacklist = {}   -- ["<kind>:<key>"] = GetTime() expiry

local function blKey(kind, key)
    return tostring(kind) .. ":" .. tostring(key)
end

local function blIsBlacklisted(kind, key)
    local bl = AA.Blacklist
    if bl and bl.IsBlacklisted then
        local ok, res = pcall(bl.IsBlacklisted, bl, kind, key)
        return (ok and res) and true or false
    end
    local k = blKey(kind, key)
    local expiry = swarmBlacklist[k]
    if not expiry then return false end
    if GetTime() >= expiry then
        swarmBlacklist[k] = nil
        return false
    end
    return true
end

local function blAdd(kind, key, ttl)
    local bl = AA.Blacklist
    if bl and bl.Add then
        pcall(bl.Add, bl, kind, key, ttl)
        return
    end
    ttl = tonumber(ttl)
    if not ttl or ttl <= 0 then return end
    local now = GetTime()
    -- Sweep on write (not on read): the store only ever holds pools seen this
    -- session, and this keeps it from growing across a long run.
    for k, expiry in pairs(swarmBlacklist) do
        if now >= expiry then swarmBlacklist[k] = nil end
    end
    swarmBlacklist[blKey(kind, key)] = now + ttl
end

-- No local fallback for the AREA blacklist: suppressing an area needs a
-- position test that nothing in this file consults (the swarm scan matches on
-- name/id, not on where we are standing), so a file-local copy would suppress
-- nothing. Absent AA.Blacklist this is a no-op and the caller just recasts
-- after the usual recast delay.
-- Stop the fishing channel. Owner 2026-09-14: "we can stop a cast, we have
-- access to protected functions using NN". Same order the other systems use
-- (copy_box.lua, bot_move.lua): the engine's protected table first, then the
-- unlocker's Unlock by name. A bare SpellStopCasting from AA code would be
-- ADDON_ACTION_FORBIDDEN, so it is never called directly.
local function stopFishingCast(why)
    local done = false
    pcall(function()
        local prot = AA.Engine and AA.Engine.protected
        if prot and type(prot.SpellStopCasting) == "function" then
            prot.SpellStopCasting()
            done = true
        end
    end)
    if not done then
        pcall(function()
            if type(Host.Unlock) == "function" and type(Host.SpellStopCasting) == "function" then
                Host.Unlock(Host.SpellStopCasting)
                done = true
            end
        end)
    end
    AA.Log:Debug("Fishing", "Stopped the cast (%s)%s.", tostring(why), done and "" or ", no stop-cast path available")
    return done
end

local function blAddArea(x, y, z, radius, ttl)
    local bl = AA.Blacklist
    if not (bl and bl.AddArea) then return false end
    pcall(bl.AddArea, bl, x, y, z, radius, ttl)
    return true
end

local Fishing = {
    _active = false,
    _state = "idle",        -- idle | casting | fishing  (for the UI readout)
    _bobber = nil,
    _restingAnim = nil,     -- bobber animation flag at rest (bite = change from this)
    _castInFlight = false,  -- a cast was issued, waiting for the channel to begin
    _castDeadline = 0,      -- give up waiting for the channel by this time
    _nextCastTime = 0,      -- earliest time we may cast again (recast cooldown)
    _failCount = 0,
    _maxFails = 8,
    _stats = { casts = 0, catches = 0, session_start = 0 },
}

local DEFAULTS = {
    stop_bags_full = true,        -- stop fishing (and the bot) when bags are full
    bags_full_threshold = 0,      -- stop when free slots <= this (0 = only when truly full)
    stop_on_combat = true,        -- pause fishing if attacked
    max_casts = 0,                -- 0 = unlimited
    recast_delay_min = 0.4,       -- min delay before recasting after a channel ends
    recast_delay_max = 1.0,       -- max delay before recasting

    -- === Humanisation: DELIBERATE misses ===
    -- Percent chance, rolled once per CAST, that we simply do not click the
    -- bobber when the fish bites -- we let the fish get away and recast. A
    -- player who never once fluffs a catch over a six-hour session is a
    -- tell; this puts a small, irregular gap in an otherwise perfect record.
    --
    -- NOT THE SAME THING as the "random miss budget" in _checkSwarmCastLanding
    -- (self._swarmMissBudget, 3-5). THAT counts casts whose BOBBER landed
    -- outside the pool and triggers a reposition. THIS is a successful,
    -- on-target cast that we choose to throw away. They are deliberately named
    -- apart -- deliberate_miss_* vs swarm miss -- so the two never get merged
    -- by someone tidying up.
    --
    -- 0.7% is the anchor from the Baneto reference, which rolls 1-in-150
    -- (~0.67%) and skips that catch entirely. Low enough to cost essentially
    -- nothing in yield, frequent enough to show up a few times an hour.
    -- A BAND, NOT A NUMBER (owner 2026-09-26: "not a gaurnteed % we miss, but it
    -- will be gaurenteed between esay 15% - 17%").
    --
    -- WHY A BAND HELD ACROSS CASTS RATHER THAN RE-ROLLED PER CAST. Re-rolling the
    -- chance before every cast would be STATISTICALLY INERT: draw p uniformly
    -- from [15,17] and then roll against it, and the long-run miss rate is 16% --
    -- indistinguishable from a fixed 16%. The band only buys anything if the
    -- chance is HELD, so one stretch of fishing runs at 15.2% and the next at
    -- 16.8%. That is what defeats "this account misses on exactly 0.7% of casts,
    -- forever", which a fixed number cannot.
    --
    -- So: pick once from the band, hold it for a randomised run of casts, then
    -- pick again. See _pickMissChance.
    --
    -- 0.7 for BOTH ends is the shipped default, which keeps today's behaviour
    -- exactly (the anchor is the Baneto reference, 1-in-150 ~= 0.67%, low enough
    -- to cost nothing in yield and frequent enough to show a few times an hour).
    -- A user who wants the owner's example sets 15 and 17.
    deliberate_miss_min_pct = 0.7,   -- low end of the miss-chance band (0 = never)
    deliberate_miss_max_pct = 0.7,   -- high end; equal to min means a fixed chance
    -- RETIRED, read only for migration -- see _missBand. Kept in DEFAULTS so
    -- cfg() has something to answer and an existing profile is not misread.
    deliberate_miss_pct = 0.7,    -- % chance per cast to let the fish get away (0 = never)

    -- === Bite detection (unlocker-agnostic Z-splash; see _watchBobber) ===
    -- The bobber jerks sharply DOWN when a fish bites. We auto-calibrate per cast
    -- from the bobber's own resting bob, so these rarely need touching.
    bobber_settle_delay = 0.4,    -- s to ignore after the bobber lands (its own splash)
    bobber_settle_time  = 0.6,    -- s spent sampling the resting bob band
    bobber_splash_floor = 0.05,   -- yd \226\128\148 minimum bite dip (guards a near-still bobber)
    bobber_splash_factor = 3.0,   -- bite threshold = max(floor, restingBob * this)
    bobber_splash_debug = false,  -- log z/base/dip/threshold each tick to tune the above
    bobber_field_dump = false,    -- DIAGNOSTIC: dump changed bobber descriptor bytes (found the
                                  -- bite offset 0x114; leave OFF unless the offset moves again)

    -- === Swarm fishing (a MODE of this same script \226\128\148 see SWARM below) ===
    swarm_enabled = false,        -- off by default; existing still-fishing behavior is unchanged
    -- REMOVED 2026-09-13 (owner): swarm_names (11 hand-typed substrings) and
    -- swarm_ids (3 ids). Pools are identified from the Fishing Pools list data
    -- and the GameObject sub-type -- see objIsPool. A profile still carrying the
    -- old keys is simply ignored.
    --
    -- Pools the user switched OFF in the panel's Swarm Names filter: object id ->
    -- true. Empty = every pool on.
    swarm_disabled = {},
    swarm_radius = 200,            -- yd search radius for swarm gameobjects
    swarm_ttl = 150,               -- s hard expiry on a claimed swarm (assume despawned/exhausted)
    swarm_ninja_range = 25,        -- yd (3D) \226\128\148 another player this close to the swarm...
    swarm_ninja_dwell = 8,         -- s  ...for this long, continuously, cedes it (2026-09-14)
    swarm_ninja_blacklist_ttl = 45,-- s blacklist after ceding (was 90; 2026-09-14, owner)
    -- swarm_cast_tolerance: FALLBACK ONLY since 2026-09-13, and no longer a panel
    -- setting. The bobber must land inside the pool's OWN measured radius with
    -- 0yd of extra slack (owner: "cast tolerance should default to 0yd"); this
    -- flat 4.5yd is used only when that radius cannot be read, so an unreadable
    -- radius degrades to Baneto's cancel-and-recast distance instead of failing
    -- every cast. It looked broken once (never succeeded) only because the
    -- STANDING distance was 4-6yd from 2026-09-02 to 2026-09-12 and threw the
    -- ~20yd bobber over the pool -- see CAST_RANGE_MIN/MAX in SWARM below.
    -- 2026-09-14, owner: pools look 3-5yd across from centre, "as long as we
    -- land within that from the centre of the pool then we know we are in". So
    -- 5yd is now the FLOOR of the in-pool test (a larger live radius read still
    -- widens it), and the pool ring draws at the same number.
    swarm_cast_tolerance = 5.0,    -- yd from pool centre that counts as IN the pool
    swarm_use_flight = true,       -- allow AA.Flight for far swarms (our improvement over ground-only)
    swarm_fly_dist = 60,           -- yd \226\128\148 beyond this, fly to the shore spot instead of walking
    swarm_break = false,           -- periodically pause swarm-hunting so pools can respawn
    swarm_break_interval = 900,    -- s between the start of swarm breaks (~15 min)
    swarm_break_duration = 180,    -- s each break lasts (~3 min)
    swarm_patrol = false,          -- walk configured waypoints looking for pools when none are in range
    swarm_patrol_points = {},      -- legacy raw {x=,y=,z=} waypoints; a recorded route (below) wins
    swarm_patrol_route = "",       -- AA.Routes key ("user:<file>.lua") recorded with the Route Recorder
    pool_draws = false,            -- draw a ring + fish icon + name/distance over every matched pool in range

    -- === Fished-up chests (see the FISHED-UP CHESTS section below) ===
    -- Fishing sometimes pulls a CONTAINER out of the water instead of a fish --
    -- it spawns as its own gameobject a few yards away rather than landing in
    -- the bags, so nothing opens it unless we walk over and interact. ON by
    -- default (owner, 2026-09-12: a chest we fished up and left behind is pure
    -- loss). Turn it off if the detour is not wanted.
    fished_chest_enabled = true,
    -- Name substrings (lowercase) that identify a fished-up container. Additive,
    -- per-server extensible (matched by objMatches, which is chest-only). This is
    -- deliberately NOT a bare "any lootable object" test -- the radius and TTL
    -- gates below do most of the filtering, but a name list keeps us from
    -- detouring to scenery the instant something spawns near the water.
    fished_chest_names = {
        "chest", "casket", "crate", "lockbox", "strongbox",
        "coffer", "trunk", "cache", "footlocker", "treasure",
    },
    -- Explicit gameobject ENTRY ids, locale-proof. 540505 = Patient Treasure,
    -- the one fished-up container confirmed live on this build (owner
    -- 2026-09-01) -- _lootFishedTreasure already interacts with it in place,
    -- which only works if it happens to spawn inside interact range; listing it
    -- here is what makes the bot WALK to one that did not.
    fished_chest_ids = { 540505 },
}

-- Read-site defaults: V2's Config has no RegisterDefaults, and a bare Get
-- returns nil -- which for an enable flag means silently off.
local function cfg(key)
    return AA.Config:Get("fishing." .. key, DEFAULTS[key])
end

-- ============================================================
-- Swarm-mode tuning, bundled into ONE table (see AA.Flight.config in
-- flight.lua for the same pattern) so functions below only ever pick up a
-- single "SWARM" upvalue no matter how many constants live here (PUC-Lua 5.1
-- caps a function at 60 distinct upvalues).
-- ============================================================
local SWARM = {
    SCAN_INTERVAL = 1.0,           -- s between swarm rescans while unclaimed
    DISCOVERY_LOG_INTERVAL = 12,   -- s between "no swarm matched, here's what's nearby" debug dumps
    DISCOVERY_LOG_MAX = 15,        -- max nearby objects listed per dump
    DESPAWN_REQUEUE_TTL = 20,      -- short blacklist so a just-vanished handle isn't re-picked from a stale list entry
    UNREACHABLE_TTL = 180,         -- blacklist duration for a spot we repeatedly can't reach/land near
    UNREACHABLE_STRIKES = 3,       -- consecutive shore-solve/travel failures before blacklisting as unreachable
    TRAVEL_STALL_SECS = 15,        -- s of no forward progress toward the shore spot before giving up on it
    MOVE_REISSUE_SECS = 2,         -- s between MoveTo re-issues while navigation is IDLE (never while a leg runs)
                                    -- (blocked flight, no ground route, off-mesh) -- prevents a permanent "traveling" hang
                                    -- (also covers "open water, no dry shore" -- that failure is deterministic,
                                    -- not flaky, so the 3 strikes resolve within a few ticks, not a long wait)
    -- === STANDING DISTANCE FROM THE POOL -- FULL HISTORY, READ BEFORE EDITING ==
    --
    -- NOT YET VERIFIED IN GAME (written 2026-09-12). Everything below is
    -- reasoned from measured logs plus the Baneto reference; nothing in this
    -- band has been observed landing a bobber in a pool on this build yet.
    --
    -- 1) ORIGINALLY 14/24. Casts from that band were REJECTED. That rejection
    --    is real and measured -- from the owner's own log the bot stood 21.2,
    --    22.8, 24.4 and 26.2yd from the pool and cast, and the server answered
    --    "not fishable / too shallow" every single time. Worse,
    --    _onUnfishableSpot BLACKLISTS on rejection, so an out-of-range cast was
    --    actively poisoning pools that were perfectly good.
    --
    -- 2) CHANGED TO 4/6 ON 2026-09-02, on the owner's "there is only a set
    --    distance we can fish at .. 5yd range... so pools must be within 5yds"
    --    (2026-09-01) and the follow-up algorithm "locate a pool, scan a
    --    5-yard radius for dry land where we can stand, path to THAT point,
    --    fish into the pool from there."
    --
    -- 3) WHY 4/6 WAS WRONG. It conflated two different distances:
    --      * INTERACT / "can I fish this water" range -- small, a few yards,
    --        which is what the ~5yd figure actually describes; and
    --      * BOBBER TRAVEL DISTANCE -- the bobber is THROWN, and it flies on
    --        the order of 20yd out in front of the character.
    --    Standing 4-6yd from the pool CENTRE does not put the bobber in the
    --    pool; it throws it clean over the far edge. That is exactly the bug
    --    the owner reports: "it casts OVER the pool and never lands in it".
    --    swarm_cast_tolerance (4.5yd, bobber-to-pool) could therefore never be
    --    satisfied -- the standing distance guaranteed the overshoot before the
    --    tolerance was ever consulted.
    --
    -- 4) EVIDENCE FOR 13-19. The Baneto reference implementation (capability
    --    reference only -- mechanism ported, no code copied) solves its landing
    --    spot by sampling concentric rings at radii 13,14,15,16,17,18,19yd from
    --    the pool centre, and never stands at the centre. That band is what
    --    makes a ~20yd throw drop the bobber inside the pool. It is also
    --    consistent with the measured rejections above rather than contradicted
    --    by them: those bound the TOP of the usable band at just over 21yd,
    --    they say nothing in favour of 5. 19 sits under that ceiling with room
    --    for arrival slack; 13 keeps us off the pool itself.
    --
    -- 5) 2026-09-14, OWNER OBSERVATION: "fishing can actually shoot your bobber
    --    13 yards out ... not 5". So the throw is ~13yd, not ~20. With the
    --    in-pool test at 5yd from centre (swarm_cast_tolerance), standing
    --    anywhere 8..18yd lands the bobber in the pool, and 13 lands it on the
    --    centre. 13..19 was therefore biased LONG: the old solver picked the
    --    candidate nearest the PLAYER across all rings, so it often stood at
    --    17-19yd and dropped the bobber 4-6yd short of the centre -- the "not
    --    always the right spot" report. The band is now THROW_DIST +-3 (10..16)
    --    and AA_DryLandNear ranks rings by closeness to THROW_DIST first (the
    --    Baneto reference also takes its innermost usable ring first), the
    --    player's walk only as the tie-break.
    THROW_DIST = 13,               -- yd -- how far the cast throws the bobber (owner, 2026-09-14)
    CAST_RANGE_MIN = 10,           -- yd -- nearest ring sampled for a stand-here spot
    CAST_RANGE_MAX = 16,           -- yd -- farthest ring
    SHORE_RINGS = 7,               -- ring radii sampled between CAST_RANGE_MIN/MAX by AA_DryLandNear:
                                   -- 7 over 10..16 is one ring per yard.
    SHORE_RING_DIRS = 12,          -- compass directions sampled per ring by AA_DryLandNear
    SHORE_Z_TOLERANCE = 1.5,       -- yd \226\128\148 "dry shore" terrain-vs-liquid slack (see systems/nav_api.lua's AA_DryLandNear)
    SNAP_SEARCH_RADIUS = 20,       -- yd passed to AA.AANavClient:RequestSnap (reachability check only, not the source of the point)
    -- SNAP_DRIFT_MAX: reject a traced dry point if the navmesh reachability
    -- snap disagrees with it by more than this. History: 4 under 14/24, then 6
    -- under 4/6 -- where 6 was NONSENSE, a drift allowance wider than the whole
    -- 2yd band it was guarding. Budget it from the measured ceiling instead:
    -- worst case we end up standing CAST_RANGE_MAX + drift from the pool, and
    -- casts were rejected from 21.2yd up, so drift must stay under ~2.2.
    SNAP_DRIFT_MAX = 2,            -- yd \226\128\148 19 + 2 = 21, still inside the measured ceiling
    -- APPROACH_DIST: where to stand when the dry-land ring search finds nothing
    -- inside the band (_solveOpenWater). Was 24 under the original band, then
    -- 3.5 to "fit comfortably inside the 5yd cast budget" -- which under the
    -- corrected model is the overshoot position, not a safe one. It belongs in
    -- the MIDDLE of the band so that arrival slack, pool drift and a navmesh
    -- snap can all push it around without leaving 13-19.
    APPROACH_DIST = 13,            -- yd -- THROW_DIST, the middle of CAST_RANGE_MIN..CAST_RANGE_MAX
    -- CAST_RANGE_GATE: the hard refuse-to-cast distance in _castFishing, which
    -- measures the LIVE player-to-pool distance. It must sit slightly ABOVE
    -- CAST_RANGE_MAX or arrival slack alone wedges the loop: we stop walking
    -- ARRIVE_DIST short of a spot solved at the 19yd ring, the gate measures
    -- 20.5 > 19, refuses, drops the cached spot, re-solves, and repeats forever.
    -- 21 is CAST_RANGE_MAX + ARRIVE_DIST rounded down to stay under the 21.2yd
    -- rejection actually observed.
    -- 2026-09-14: 19 = CAST_RANGE_MAX + ARRIVE_DIST. Past it a 13yd throw lands
    -- 6yd+ short of the centre; the landing check repositions anything that
    -- still misses.
    CAST_RANGE_GATE = 19,          -- yd \226\128\148 refuse to cast beyond this live distance
    -- 2026-09-14: 1.5 -> 3. MEASURED from the owner's session: Steering reports
    -- "arrived" at the end of its route 2-3yd short of a shore spot that sits on
    -- the water's edge (the mesh ends there), so 1.5 was never reached -- the
    -- bot re-issued MoveTo every tick ("arrived (1 waypoints)" x20/s), the
    -- 15 s stall watchdog fired "stalled (3yd)", the pool was blacklisted and
    -- the bot MOUNTED to fly to the next pool. That was the cast / mount / cast
    -- / mount loop. Baneto accepts 4yd for the same job.
    ARRIVE_DIST = 3.0,               -- yd \226\128\148 close enough to the shore spot to stop walking and start casting.
    -- ...UNLESS the water where we stopped is deeper than the stand limit: then step
    -- ONTO the spot first (2026-09-14, see the arrival branch of _swarmTick).
    DEEP_ONSPOT_DIST = 0.9,          -- yd -- within this of the spot counts as standing on it
    DEEP_STEP_TRIES = 3,             -- ClickToMove steps onto the spot before re-solving
    DEEP_STEP_INTERVAL = 1.2,        -- s between steps (lets the short walk complete)
    -- A stall this close to the spot is ARRIVAL, not unreachability: adopt where
    -- we stand (if not swimming) instead of blacklisting a perfectly good pool.
    ARRIVE_ACCEPT_ON_STALL = 6.0,    -- yd
                                     -- UNCHANGED by the 13-19 restore: it is slack on arriving at a
                                     -- POINT, not a share of a cast budget, and 1.5yd of slack against
                                     -- a 6yd-wide band is proportionally small (it was most of the
                                     -- budget only while the band itself was 2yd wide). CAST_RANGE_GATE
                                     -- above absorbs it.
    FACE_EPS = 0.12,               -- rad (~7deg) \226\128\148 body-facing "close enough" to the pool bearing
    NUDGE_DIST = 1.0,              -- yd \226\128\148 ClickToMove step toward the pool to ROTATE THE BODY
                                    -- (SetPlayerFacing is camera-only here; the cast follows the body)
    -- TURN_IN_PLACE_GRACE: seconds to let the ROTATE-IN-PLACE path (SetPlayerFacing
    -- + SendMovementHeartbeat, and FaceDirection where the unlocker exposes it)
    -- bring the BODY around before falling back to the ClickToMove walk-nudge.
    --
    -- WHY THIS EXISTS (2026-09-12). The walk-nudge was the ONLY turn mechanism, and
    -- it steps NUDGE_DIST *toward the pool* every tick until the body is aligned.
    -- That silently eats the stand-off the shore solve just computed: arrive at
    -- 16yd, spend four ticks turning, cast from 12. At the old 4-6yd band it walked
    -- straight into the water (the open "nudge walks too deep" item in [ENG-7]); at
    -- 13-19yd it under-shoots the band instead, which is the same miss wearing a
    -- different hat -- and it is why the character still ends up ON TOP of the pool.
    -- Rotating in place is Baneto's mechanism (set the angle, then a throwaway turn
    -- nudge to push the facing server-side -- BANETO_UpdateServerFacing): capability
    -- reference only, mechanism ported, no code copied. The facade this implements
    -- is AA_SyncFacing in MD/02-engine/engine-architecture.md [ENG-4.5].
    TURN_IN_PLACE_GRACE = 0.6,     -- s -- rotate in place before resorting to the walk-nudge
    -- NUDGE_FLOOR_SLACK: the walk-nudge may never carry us closer to the pool than
    -- CAST_RANGE_MIN minus this. The nudge exists to ROTATE, not to approach; a turn
    -- that costs us the band has defeated the whole shore solve.
    NUDGE_FLOOR_SLACK = 1.0,       -- yd
    -- POOL RADIUS -> BOBBER-IN-POOL CHECK (owner 2026-09-12).
    -- BOBBER_EDGE_SLACK: added to the pool's measured radius. Was 1.5yd (a bobber
    -- just past the edge counted); 0 since 2026-09-13 -- owner: tolerance "should
    -- default to 0yd", i.e. the bobber must be INSIDE the pool radius. Kept as a
    -- named constant so the draw ring and the check still share one number.
    BOBBER_EDGE_SLACK = 0,         -- yd
    -- RADIUS_SANE_MIN/MAX: an ObjectBoundingRadius outside this band is a BAD READ
    -- (0, a secret, a unit-scale value), not a small or large pool -- reject it and
    -- use the flat tolerance rather than enforce a number we do not believe.
    RADIUS_SANE_MIN = 0.5,         -- yd
    RADIUS_SANE_MAX = 15.0,        -- yd
    FACE_TIMEOUT = 1.5,            -- s \226\128\148 give up waiting for the body to face and cast anyway (the
                                    -- turn normally completes in <0.5s; frame-count caps fired mid-turn)
    BITE_TIMEOUT_MIN = 20,         -- s \226\128\148 randomized bite-timeout fallback (~24s target)
    BITE_TIMEOUT_MAX = 28,
}

-- ============================================================
-- Fished-up chest tuning. ONE table, for the same PUC-Lua 5.1 upvalue reason
-- SWARM above is one table: these could all have been top-level locals and
-- every function that touched two of them would have paid two upvalues.
--
-- The two that matter for CORRECTNESS are RADIUS and TTL. Without both, "find
-- a lootable container near me" is a licence to walk off to any world chest in
-- the zone and abandon the fishing spot. Together with APPEAR_SLACK (the
-- container must be NEW, not something that was already standing there) they
-- narrow it to "the thing this cast just pulled out of the water".
-- ============================================================
local CHEST = {
    RADIUS = 12,            -- yd from where the BOBBER was at the moment of the catch.
                            -- Fished-up containers surface next to the bobber, not next to
                            -- the player; 12 covers the spawn scatter without reaching the
                            -- far bank. NOT the pool radius and NOT a search radius.
    TTL = 10,               -- s after a catch during which a new container is attributed to
                            -- that catch. After this the window closes and we go back to
                            -- fishing, whatever is standing nearby.
    APPEAR_SLACK = 2,       -- s before the catch that still counts as "appeared because of
                            -- it" -- the gameobject can enter the OM a beat before we
                            -- register the catch. Anything first seen earlier than this was
                            -- already in the world and is NOT ours.
    ARRIVE_DIST = 2.5,      -- yd \226\128\148 close enough to stop walking and interact
    INTERACT_GAP = 1.5,     -- s between interact attempts (an interact that worked usually
                            -- despawns the object within this)
    INTERACT_TRIES = 3,     -- interacts before giving up on a chest that will not open
    TRAVEL_STALL_SECS = 10, -- s of no progress toward the chest before calling it unreachable
                            -- (same watchdog shape as SWARM.TRAVEL_STALL_SECS)
    RUN_TIMEOUT = 45,       -- s hard cap on the WHOLE detour, claim to finish. A chest must
                            -- never be able to hold the state machine; this is the backstop
                            -- behind the stall watchdog.
    BLACKLIST_TTL = 300,    -- s to blacklist a chest we could not reach or open, exactly as
                            -- SWARM.UNREACHABLE_TTL does for a pool we cannot stand near
    KNOWN_MAX = 200,        -- growth guard on the first-seen table (mirrors _cacheSpot)
}

-- Resolve the fishing spell to BOTH its localized name and its live id.
--
-- The NAME is what we cast with (CastSpellByName works on any client locale, and
-- casting by name picks the right rank for free). The ID is what the channel
-- check needs. Deriving the name from a hardcoded id is what broke: on 1.60 the
-- retail id answers nil, so the old code fell through to the English literal
-- "Fishing" -- which works on an enGB client BY ACCIDENT and fails on any
-- localised one.
--
-- CACHED WITH A SHORT TTL rather than once-for-the-session, because a rank-up
-- changes the answer mid-session -- that is the owner's actual report. Five
-- seconds is far below the ~20s cast cycle, so the cost is nothing and a rank-up
-- is picked up almost immediately. No event wiring, so there is nothing to
-- unregister and nothing to leak.
local RESOLVE_TTL = 5
local resolvedName, resolvedId, resolvedAt = nil, nil, nil

local function spellInfo(idOrName)
    local info
    pcall(function()
        if C_Spell and C_Spell.GetSpellInfo then info = C_Spell.GetSpellInfo(idOrName) end
    end)
    if type(info) ~= "table" then return nil end
    return info
end

local function isKnown(id)
    local known = false
    pcall(function()
        local f = IsSpellKnown or (C_SpellBook and C_SpellBook.IsSpellKnown)
        if f then known = f(id) and true or false end
    end)
    return known
end

local function resolveFishingSpell()
    local now = GetTime and GetTime() or 0
    if resolvedName and resolvedAt and (now - resolvedAt) < RESOLVE_TTL then
        return resolvedName, resolvedId
    end

    local name, id

    -- 1. THE RANK WE ACTUALLY HAVE. Highest first; exactly one is ever known.
    for i = 1, #FISHING_SPELL_IDS do
        local candidate = FISHING_SPELL_IDS[i]
        if isKnown(candidate) then
            local info = spellInfo(candidate)
            name, id = info and info.name, candidate
            break
        end
    end

    -- 2. NOTHING READS AS KNOWN. Do not give up on the name: ask the client for
    --    a name from whichever id it recognises, then ask it for THAT name's id
    --    -- measured live, GetSpellInfo("Fishing") answers 7731, i.e. the name
    --    lookup resolves the rank by itself.
    if not name then
        for i = 1, #FISHING_SPELL_IDS do
            local info = spellInfo(FISHING_SPELL_IDS[i])
            if info and info.name then name = info.name; break end
        end
    end
    if name and not id then
        local byName = spellInfo(name)
        id = byName and byName.spellID or nil
    end

    -- 3. LAST RESORT. The English literal, which is what the old code always
    --    used on this client. Kept so a client that answers nothing at all still
    --    casts on an enGB install rather than not fishing at all -- but it is the
    --    fallback now, not the normal path.
    if not name then name = "Fishing" end

    resolvedName, resolvedId, resolvedAt = name, id, now
    return name, id
end

-- The two existing call sites want only the name; keep them unchanged.
local function fishingSpellName()
    local name = resolveFishingSpell()
    return name
end

-- EXPORTED, because aa/systems/fishing_classic.lua needs exactly this answer and
-- a second copy of the rank list is how the two drift. It had its own
-- `FISHING_SPELL = 7620` with the comment "the id was confirmed known on this
-- character" -- true of the character it was captured on, and false for anyone
-- who has since ranked up, which is the bug the owner hit.
--
-- Safe for it to depend on: aa/core/load_engine.lua loads fishing_classic.lua
-- AFTER this file, and says so where it does.
--
-- Returns name, id. The id is nil when nothing resolved, which a caller must
-- treat as "cast by name" rather than "no fishing".
Fishing.ResolveSpell = resolveFishingSpell
Fishing.SPELL_IDS = FISHING_SPELL_IDS

-- === AND ON A NAME THE MODULE SWAP CANNOT CLOBBER ========================
--
-- AA.Fishing IS NOT A STABLE HANDLE ON CLASSIC. fishing_classic.lua:481-483
-- deliberately does `AA.Fishing = FishingClassic` so the script and panel can
-- call one name and get whichever implementation belongs to the client. It loads
-- AFTER this file, so anything reaching through AA.Fishing on classic finds the
-- classic module -- which does not have ResolveSpell.
--
-- MEASURED 2026-09-26, and it is why the first cut of this failed live:
-- AA.Fishing was a table, AA.Fishing.ResolveSpell was nil, and
-- fishing_classic's own resolver was reaching through AA.Fishing to find
-- ITSELF. The owner got "cannot resolve the Fishing spell".
--
-- So the shared resolver gets its own namespace. Neither module owns it and the
-- swap cannot touch it.
AA.FishingSpell = {
    Resolve = resolveFishingSpell,
    IDS = FISHING_SPELL_IDS,
}

-- Free inventory slots. We do NOT use AA.Inventory here because its scan only
-- runs when inventory automation is enabled, leaving its cached free-slot count
-- at 0 (which read as "always full").
--
-- Prefer `AA.Looting:FreeBagSlots()`, which is the ONE definition of this in the
-- project (looting.lua) and already excludes the reagent bag -- a bag that can
-- hold no fish. Two copies of "how full are the bags" is how they drift.
--
-- The local loop stays as the fallback for a load order where Looting is not up
-- yet, with one correction: it laundered with `tonumber`, and `tonumber` of a
-- Secret Value is **nil**, so a secret free-slot count read as 0 -- "bags full"
-- -- and this function's only caller stops the bot. That is the exact failure
-- the charter names; `AA.UnwrapNum` gets the real number.
local function bagFreeSlots()
    if AA.Looting and AA.Looting.FreeBagSlots then
        local ok, n = pcall(function() return AA.Looting:FreeBagSlots() end)
        if ok and type(n) == "number" then return n end
    end

    local free = 0
    local maxBag = AA.UnwrapNum(NUM_BAG_SLOTS)
    maxBag = (type(maxBag) == "number" and maxBag >= 0) and maxBag or 4
    for bag = 0, maxBag do
        local f
        if C_Container and C_Container.GetContainerNumFreeSlots then
            f = C_Container.GetContainerNumFreeSlots(bag)
        elseif GetContainerNumFreeSlots then
            f = GetContainerNumFreeSlots(bag)
        end
        free = free + (AA.UnwrapNum(f) or 0)
    end
    return free
end

-- === ACTIVE-SCRIPT GATE ===

function Fishing:_isActiveScript()
    -- V2 names this GetActive(); V1's GetActiveScript() does not exist here and
    -- calling it threw at load, taking the whole module with it.
    local SM = AA.ScriptManager
    if not (SM and SM.GetActive) then return false end
    local ok, act = pcall(function() return SM:GetActive() end)
    return ok and act ~= nil and act.slug == FISHING_SLUG
end

-- === PUBLIC API (matches the old AA.Fishing so the Settings UI still works) ===

function Fishing:Start()
    self._active = true
    self._patrolFlying = false
    self._state = "idle"
    self._bobber = nil
    self._restingAnim = nil
    self._castInFlight = false
    self._castDeadline = 0
    self._nextCastTime = 0
    self._failCount = 0
    self._biteDeadline = nil
    self._swarmCastChecked = false
    self._deliberateMiss = false
    -- The HELD miss chance is per-session. Carrying the last session's value
    -- over would make the band pointless across a stop/start -- the whole point
    -- is that one stretch of fishing runs at a different rate from the next.
    -- Cleared rather than re-picked, so the first cast picks it and the debug
    -- line lands next to that cast rather than at Start.
    self._missChance = nil
    self._missHoldLeft = nil
    -- Fished-up-chest state starts clean too, including the first-seen table:
    -- containers remembered from a previous session are stale "already there"
    -- evidence and would suppress a legitimate chest on the first catch.
    self._chestObj = nil
    self._chestKey = nil
    self._chestPos = nil
    self._chestWatchPos = nil
    self._chestWatchUntil = nil
    self._chestKnown = nil
    self._chestKnownN = 0
    self._stats = { casts = 0, catches = 0, session_start = GetTime() }
    -- Diagnostic: which bite-detection primitives exist in the ENGINE context
    -- (may differ from a /run addon check -- NilName injects some globals only
    -- into the engine's script env). Tells us if the original anim-flag method
    -- is actually usable here or if we must rely on the Z-splash.
    -- NOTE 2026-10-31: this file runs in env=_G, so a Nn-only name such as
    -- ObjectAnimationFlag prints nil here whatever Nn holds. It cannot tell
    -- engine context from addon context for those names.
    AA.Log:Debug("Fishing", "bite primitives: ObjectAnimationFlag=%s ObjectPosition=%s ClickToMove=%s",
        type(Host.ObjectAnimationFlag), type(Host.ObjectPosition), type(ClickToMove))
    AA.Log:Info("Fishing", "Fishing started.")
end

-- Does the character WANT to be in the water right now?
--
-- aa/systems/steering.lua's water watchdog asks this before it jumps us out.
-- Fishing deliberately parks at the edge of a pool -- we stand 13-19yd out and
-- pools sit in water -- and without this the two systems fight: measured
-- 2026-09-01, the watchdog fired every ~1.5s and interrupted every cast (8
-- casts, 0 catches, then "Cast failed 8 times").
--
-- Deliberately NARROW. True only while we are ACTIVE and ARRIVED at a claimed
-- pool. While travelling it stays false, so a bot that blunders into deep water
-- on the way is still rescued by the watchdog, and the drowning check upstream
-- of this outranks it either way.
function Fishing:WantsToBeInWater()
    if not self._active then return false end
    if AA.FishingRare and AA.FishingRare:Active() then
        return AA.FishingRare:WantsToBeInWater()
    end
    if not self._swarmObj then return false end
    return self._swarmTravelState == "arrived"
end

function Fishing:Stop()
    if not self._active then return end
    self._active = false
    self._patrolFlying = false
    self._state = "idle"
    self._bobber = nil
    self._restingAnim = nil
    self._castInFlight = false
    self._biteDeadline = nil
    self._deliberateMiss = false
    self:_abandonChest(nil)
    self:_abandonSwarm(nil)
    if AA.FishingRare then pcall(function() AA.FishingRare:End() end) end
    local duration = GetTime() - (self._stats.session_start or GetTime())
    AA.Log:Info("Fishing", "Fishing stopped: %d casts, %d catches in %.0fs.",
        self._stats.casts, self._stats.catches, duration)
end

function Fishing:IsActive()
    return self._active and AA.running == true and self:_isActiveScript()
end

function Fishing:GetState() return self._state end
function Fishing:GetStats() return self._stats end
function Fishing:IsPoolFishing() return false end  -- back-compat for the Settings readout

-- === BOBBER ===

-- Our bobber is the nearest GameObject named "...Bobber" within range, VERIFIED
-- ours by ownership when the platform supports it. gameobjects is distance-
-- sorted, so a plain name match already favors "closest = ours" when solo, but
-- in a crowd (multiple fishers at the same pool) that's a guess -- ObjectCreator
-- (when the unlocker exposes it) lets us confirm the handle instead of grabbing
-- someone else's bobber. Two-pass: prefer a CONFIRMED-ours match; if the
-- ownership read is never determinate for any candidate (unsupported on this
-- build/unlocker), fall back to the original nearest-name behavior unchanged.
function Fishing:_findBobber()
    local list = AA.ObjectManager and AA.ObjectManager.gameobjects
    if not list then return nil end
    local player = playerObject()
    local ownershipSupported = false
    local fallbackNearest = nil
    for _, entry in ipairs(list) do
        -- SKIP out-of-range, never BREAK. The gameobjects list is NOT distance-
        -- sorted (measured 2026-09-01: a 173yd Bench sat BEFORE the 13yd Fishing
        -- Bobber), so the old `break` on the first >40yd object exited before the
        -- bobber was ever reached -- _findBobber returned nil with the bobber in
        -- plain sight and correctly owned.
        if (objDist(entry) or math.huge) <= 40 and objExists(entry) then
            local name = objName(entry)
            if name and name:lower():find("bobber", 1, true) then
                if not fallbackNearest then fallbackNearest = objPtr(entry) end
                local ok, creator = pcall(Host.ObjectCreator, objPtr(entry))
                if ok and creator ~= nil then
                    ownershipSupported = true
                    local mine = false
                    -- Handle comparison, as V1 had it.
                    pcall(function() mine = player ~= nil and creator == player end)
                    -- BOBBER OWNERSHIP (isMyBobber):
                    -- a GUID comparison as a SECOND test. A handle compare can
                    -- fail where the GUIDs plainly match -- different handle for
                    -- the same unit -- and the engine carries both for that reason.
                    -- V1 had only the first, so a bobber that is provably ours
                    -- could read as someone else's and be left alone forever.
                    if not mine then
                        pcall(function()
                            local cg = Host.ObjectGUID and Host.ObjectGUID(creator)
                            local pg = Host.ObjectGUID and Host.ObjectGUID(player)
                            if cg and pg and cg == pg then mine = true end
                        end)
                    end
                    if mine then return objPtr(entry) end
                end
            end
        end
    end
    if not ownershipSupported then return fallbackNearest end
    -- Ownership IS readable on this build and no candidate matched us -- other
    -- fishers' bobbers are nearby; don't grab one of theirs.
    return nil
end

-- === FISHING NPCs (MERGED FROM the engine) ====================================
--
-- V1 has no equivalent of this at all. The engine's bundle
-- (findFishingNpcWithin / findFishingNpcInRange)
-- looks for a nearby fishing-related NPC -- the trainers and daily-quest givers
-- that sit by the water -- which is how it supports fishing dailies.
--
-- Returns the POINTER of the nearest matching NPC within `radius`, or nil.
-- Name-matched, because there is no flag for "fishing NPC": NPC_PATTERNS is the
-- list, lowercase, and it is deliberately conservative -- a false positive here
-- sends the character to the wrong NPC, which is worse than not finding one.
local NPC_PATTERNS = { "fishing trainer", "fisherman", "fishmonger", "angler", "bait" }

function Fishing:FindFishingNpc(radius)
    radius = tonumber(radius) or 60
    local OM = AA.ObjectManager
    if not OM then return nil end
    local ok, list = pcall(function() return OM:Units() end)
    if not ok or type(list) ~= "table" then return nil end

    local best, bestD
    for i = 1, #list do
        local e = list[i]
        local d = objDist(e)
        if d and d <= radius and objExists(e) then
            local n = objName(e)
            if n then
                local low = n:lower()
                for j = 1, #NPC_PATTERNS do
                    if low:find(NPC_PATTERNS[j], 1, true) then
                        if not bestD or d < bestD then best, bestD = objPtr(e), d end
                        break
                    end
                end
            end
        end
    end
    return best, bestD
end

-- Interact with the bobber, tally the catch, and clear all per-cast state.
function Fishing:_catchBobber()
    -- Snapshot the bobber's position BEFORE the handle is dropped below. A
    -- fished-up container surfaces next to the BOBBER, not next to the player
    -- (we are standing 13-19yd back), so this is the only position the chest
    -- search can legitimately be centred on. Read once, here, while the handle
    -- is still live -- after the interact the object is on its way out.
    local cx, cy, cz
    pcall(function()
        local a, b, c = Host.ObjectPosition(self._bobber)
        if type(a) == "number" then cx, cy, cz = a, b, c end
    end)

    pcall(function() Host.Unlock(Host.ObjectInteract, self._bobber) end)
    self._stats.catches = (self._stats.catches or 0) + 1
    self:_openChestWindow(cx, cy, cz)
    self._bobber = nil
    self._restingAnim = nil
    self._biteDeadline = nil
    self._bobberFoundAt = nil
    self._bobberBaseZ = nil
    self._bobberRestMin = nil
    self._bobberRestMax = nil
    self._bobberBiteThresh = nil
    self._nextCastTime = GetTime() + self:_getRecastDelay() + 0.8
end

-- While channeling, track the bobber and click it the moment a fish bites.
-- Bite detection is UNLOCKER-AGNOSTIC: primarily the Z-SPLASH (the bobber jerks
-- sharply DOWN on a bite; native ObjectPosition returns plain Z on both
-- unlockers), with Daemonic's ObjectAnimationFlag as a bonus signal where it
-- is reachable (nil from this env on NilName, see below), and a randomized bite-TIMEOUT as the ultimate
-- fallback. The splash threshold AUTO-CALIBRATES per cast from the bobber's own
-- resting bob amplitude, so no magic depth constant needs hand-tuning; a short
-- settle-in delay skips the landing splash first.
-- Fishing-bobber ANIMATION FLAG -- the original, proven bite signal. A bite flips
-- this byte from its resting value (measured on the current Midnight build:
-- offset 0x114, 17 at rest -> 19 on a bite, via the FIELDCHG diagnostic). The
-- NilName wrapper ObjectAnimationFlag is not GONE, as this said until 2026-10-31:
-- on retail 12.1.5.70575 it is Nn only, so this env reads nil (classic unmeasured).
-- Whether it moves on a bite is unmeasured. Its documented
-- 0xD6 offset moved, so read the raw byte at 0x114; try the wrapper first anyway
-- (Daemonic shims it; other builds may expose it) before falling back to the raw
-- read. NEVER call ObjectAnimationFlag bare without the type test -- it's nil here.
local BOBBER_ANIM_OFFSET, BOBBER_ANIM_BYTE = 0x114, 1
function Fishing:_bobberAnim()
    local b = self._bobber
    if not b then return nil end
    local v
    pcall(function() if type(Host.ObjectAnimationFlag) == "function" then v = Host.ObjectAnimationFlag(b) end end)
    if v == nil then
        pcall(function() if type(Host.ObjectField) == "function" then v = Host.ObjectField(b, BOBBER_ANIM_OFFSET, BOBBER_ANIM_BYTE) end end)
    end
    return v
end

function Fishing:_watchBobber()
    -- DELIBERATE MISS (humanisation -- see DEFAULTS.deliberate_miss_pct). The
    -- die was cast in _castFishing; if it came up a miss we do nothing at all
    -- for this whole channel. Not "detect the bite and skip the click" -- just
    -- stop watching, which is exactly what a distracted player does.
    --
    -- Bailing out HERE rather than inside the three bite detectors is what
    -- makes the miss clean rather than an error:
    --   * no ObjectInteract, so the fish gets away and the channel ends by
    --     itself -- update() then falls through its normal "channel ended"
    --     path and recasts;
    --   * the bite-TIMEOUT branch below is skipped too, so we never click the
    --     bobber "anyway" and accidentally catch the fish we meant to lose;
    --   * _checkSwarmCastLanding is skipped, so a deliberate miss never spends
    --     the swarm miss budget or triggers a reposition -- those count casts
    --     that landed off-pool, which this one did not;
    --   * _failCount is still reset every tick by update()'s channeling branch,
    --     so a miss can never count toward "Cast failed N times", and nothing
    --     here blacklists anything.
    if self._deliberateMiss then return end

    if not self._bobber or not Host.ObjectExists(self._bobber) then
        self._bobber = self:_findBobber()
        self._restingAnim = nil
        self._swarmCastChecked = false
        self._biteDeadline = nil
        self._bobberFoundAt = self._bobber and GetTime() or nil
        self._bobberBaseZ = nil
        self._bobberRestMin = nil
        self._bobberRestMax = nil
        self._bobberBiteThresh = nil
        self._fieldPrev = nil    -- reset the changed-bytes diagnostic baseline
        if not self._bobber then return end
    end

    -- Randomized bite-timeout fallback (also the sole detector if BOTH the Z read
    -- and the animation flag are unavailable).
    if self._biteDeadline == nil then
        local lo, hi = SWARM.BITE_TIMEOUT_MIN, SWARM.BITE_TIMEOUT_MAX
        local extra
        if AA.Humanize and AA.Humanize.Random then
            extra = AA.Humanize:Random(lo, hi)
        else
            extra = lo + math.random() * (hi - lo)
        end
        self._biteDeadline = GetTime() + extra
    elseif GetTime() >= self._biteDeadline then
        AA.Log:Debug("Fishing", "Bite timeout reached, interacting with the bobber anyway.")
        self:_catchBobber()
        return
    end

    -- Bobber Z (native ObjectPosition -> plain on both unlockers). Guarded.
    local bz
    pcall(function()
        local _, _, z = Host.ObjectPosition(self._bobber)
        if type(z) == "number" then bz = z end
    end)

    -- Animation flag (raw ObjectField(0x114,1), or the wrapper if a build has it).
    local anim = self:_bobberAnim()

    -- Wait for the bobber to land AND its descriptor to populate before trusting
    -- the flag: the raw field fills in over the first frames (0 -> 17), and
    -- capturing the resting value too early would read 0 and then false-fire when
    -- it settles to 17. Gate on the settle-in delay.
    local settledIn = (GetTime() - (self._bobberFoundAt or GetTime())) >=
        (tonumber(cfg("bobber_settle_delay")) or 0.4)
    if settledIn then
        -- Capture the resting flag once (idle value, e.g. 17 on this build).
        if self._restingAnim == nil then self._restingAnim = anim end
        -- ANIM BITE -- the PRIMARY detector: the flag changed from resting (17->19
        -- on a bite). Clicks the instant it flips.
        if anim ~= nil and self._restingAnim ~= nil and anim ~= self._restingAnim then
            AA.Log:Debug("Fishing", "Fish on (anim %s->%s), clicking bobber.",
                tostring(self._restingAnim), tostring(anim))
            self:_catchBobber()
            return
        end
    end

    -- DIAGNOSTIC (bobber_field_dump): the bite isn't in 0xB8..0xF8 (all static per
    -- cast) nor in ObjectPosition Z (static 0). Widen the search: scan 0x00..0x260
    -- and log ONLY the bytes that CHANGED since the last scan. At rest = silent; the
    -- instant a fish bites, whatever field flips gets logged (off:old->new) = the
    -- current build's bite offset. Baseline resets per bobber.
    if cfg("bobber_field_dump") then
        self._fieldDumpAt = self._fieldDumpAt or 0
        if GetTime() - self._fieldDumpAt >= 0.4 then
            self._fieldDumpAt = GetTime()
            local prev = self._fieldPrev
            local cur, changed = {}, {}
            for off = 0x00, 0x260 do
                local v
                pcall(function() if type(Host.ObjectField) == "function" then v = Host.ObjectField(self._bobber, off, 1) end end)
                cur[off] = v
                if prev and prev[off] ~= v then
                    changed[#changed + 1] = string.format("%X:%s->%s", off, tostring(prev[off]), tostring(v))
                end
            end
            self._fieldPrev = cur
            if #changed > 0 then
                AA.Log:Debug("Fishing", "FIELDCHG [%s]", table.concat(changed, " "))
            end
        end
    end

    -- === Auto-calibrating settle ===
    -- Skip a short settle-in (the bobber arcs out + lands with its own splash),
    -- then sample its natural resting bob band; the bite threshold is a multiple
    -- of that amplitude (floored) so gentle bobbing never trips it.
    local age = GetTime() - (self._bobberFoundAt or GetTime())
    local settleIn = tonumber(cfg("bobber_settle_delay")) or 0.4
    local settleDur = tonumber(cfg("bobber_settle_time")) or 0.6
    if age < settleIn then return end
    if age < settleIn + settleDur then
        if type(bz) == "number" then
            self._bobberRestMin = self._bobberRestMin and math.min(self._bobberRestMin, bz) or bz
            self._bobberRestMax = self._bobberRestMax and math.max(self._bobberRestMax, bz) or bz
        end
        return
    end

    -- Settle done: the bobber has LANDED (not mid-flight). Swarm-only: verify it
    -- landed in the pool ONCE (latched). A miss repositions to a new shore spot
    -- (clears self._bobber) or abandons after the random miss budget.
    self:_checkSwarmCastLanding()
    if not self._bobber then return end

    if self._bobberBiteThresh == nil then
        if not (self._bobberRestMin and self._bobberRestMax) then
            return  -- no Z read this cast -> rely on anim flag / bite-timeout
        end
        local amplitude = self._bobberRestMax - self._bobberRestMin
        local floor = tonumber(cfg("bobber_splash_floor")) or 0.05
        local factor = tonumber(cfg("bobber_splash_factor")) or 3.0
        self._bobberBaseZ = self._bobberRestMax
        self._bobberBiteThresh = math.max(floor, amplitude * factor)
        -- Diagnostic (Info so it shows without the debug toggle): the resting
        -- anim flag + Z baseline/threshold. If anim flips on a bite this reveals
        -- it; if the Z dip on a bite exceeds biteThresh the splash detector fires.
        AA.Log:Debug("Fishing", "Bobber ready: restAnim=%s base=%.3f bob=%.3f biteThresh=%.3f",
            tostring(self._restingAnim), self._bobberBaseZ, amplitude, self._bobberBiteThresh)
    end

    -- === Z-splash bite detection (BACKUP to the anim flag above, for a build
    -- where neither ObjectAnimationFlag nor the 0xD6 byte reads a bite) ===
    local dip = (type(bz) == "number" and self._bobberBaseZ) and (self._bobberBaseZ - bz) or 0
    local zBite = self._bobberBiteThresh and dip >= self._bobberBiteThresh

    if cfg("bobber_splash_debug") and type(bz) == "number" then
        AA.Log:Debug("Fishing", "z=%.3f base=%.3f dip=%.3f thr=%.3f",
            bz, self._bobberBaseZ or 0, dip, self._bobberBiteThresh or 0)
    end

    if zBite then
        AA.Log:Debug("Fishing", "Fish on (z-splash, dip=%.3f), clicking bobber.", dip)
        self:_catchBobber()
    end
end

-- The pool's REAL radius, read live off the object.
--
-- Owner 2026-09-12: "ensure the bobber is within the radius of the pool. we have
-- draws for pools, so its possible to know that."
--
-- ONE CORRECTION TO THAT PREMISE, recorded so nobody re-derives it: the pool DRAW
-- was not a radius. `_drawPools` passed a hardcoded 3.0 to lib:Circle -- a fixed
-- cosmetic ring that looked like a measurement and was not one. Reading it back
-- would have told us only what we had typed. So the radius is taken from the
-- object instead, via ObjectBoundingRadius (the native aa/ported/utils/objects.lua
-- already uses for UnitBoundingRadius), and the DRAW now renders THIS value -- so
-- the ring you see on screen is the ring the miss-check enforces.
--
-- Returns nil when the read is unavailable or implausible, never a guess: the
-- caller then falls back to the flat tolerance. A pool is a few yards across, so
-- anything outside RADIUS_SANE_MIN..MAX is a bad read (0, a secret, a unit-scale
-- value) and is rejected rather than trusted.
function Fishing:_poolRadius(ptr)
    if not ptr then return nil end
    local r
    if type(ObjectBoundingRadius) == "function" then
        pcall(function() r = ObjectBoundingRadius(ptr) end)
    end
    r = tonumber(r)
    if not r then return nil end
    if r < SWARM.RADIUS_SANE_MIN or r > SWARM.RADIUS_SANE_MAX then return nil end
    return r
end

-- How far from the pool CENTRE the bobber may land and still count as "in it".
--
-- Preferred: the pool's own radius plus BOBBER_EDGE_SLACK (0yd since 2026-09-13 --
-- the bobber must land inside the measured radius). Fallback when the radius is
-- unreadable: swarm_cast_tolerance (4.5yd), which is the value Baneto ships and
-- the only number here with any live history behind it -- so an unreadable radius
-- degrades to the previous behaviour exactly, never to something stricter.
--
-- 2026-09-14: the owner's pool size (3-5yd from centre) is the FLOOR. A live
-- radius read only ever WIDENS the test -- ObjectBoundingRadius on a gameobject
-- measured 7.3e-40 (garbage, rejected by RADIUS_SANE_MIN) on the bobber, so a
-- small or junk read must never shrink "in the pool" below what the owner sees.
-- An older saved 4.5 is lifted to 5 for the same reason.
function Fishing:_castTolerance(ptr)
    local flat = math.max(tonumber(cfg("swarm_cast_tolerance")) or 5.0, 5.0)
    local r = self:_poolRadius(ptr)
    if not r then return flat, false end
    return math.max(flat, r + SWARM.BOBBER_EDGE_SLACK), true
end

-- Swarm-only: compare the just-landed bobber's position to the claimed pool's
-- center; a cast that missed the pool never bites, so cancel + recast instead
-- of burning the whole cast waiting on it. Checked exactly once per cast
-- (self._swarmCastChecked latches) right after the bobber settles.
function Fishing:_checkSwarmCastLanding()
    if self._swarmCastChecked then return end
    self._swarmCastChecked = true
    if not (self._swarmObj and self._swarmPoolPos and self._swarmTravelState == "arrived") then return end
    if not self._bobber then return end
    local bx, by = Host.ObjectPosition(self._bobber)
    if not bx then return end
    -- Tolerance from the pool's OWN radius where the object will give it up,
    -- falling back to the flat 4.5yd otherwise. `measured` is carried into the log
    -- so a miss report says which of the two answered -- a run of misses against a
    -- FALLBACK tolerance is a different problem from misses against a real radius.
    local tol, measured = self:_castTolerance(self._swarmObj)
    local dx, dy = bx - self._swarmPoolPos.x, by - self._swarmPoolPos.y
    local d = (dx * dx + dy * dy) ^ 0.5
    -- THE THROW DISTANCE, logged every cast (2026-09-14). The right stand-off
    -- (13-19yd band vs the owner's "5yd range") has never been MEASURED; this
    -- line is the measurement, gathered for free on every landing.
    pcall(function()
        local px, py = AA.ObjectManager:GetPlayerPosition()
        if px then
            local tx, ty = bx - px, by - py
            local ox, oy = self._swarmPoolPos.x - px, self._swarmPoolPos.y - py
            AA.Log:Debug("Fishing", "Landing: throw %.1fyd, stand %.1fyd from pool, bobber %.1fyd from pool centre (in-pool <= %.1f)",
                (tx * tx + ty * ty) ^ 0.5, (ox * ox + oy * oy) ^ 0.5, d, tol)
        end
    end)
    if d <= tol then return end  -- landed in the pool: fish it normally

    -- Miss: the cast landed off-pool. Instead of recasting in place (which just
    -- misses again from the same angle), REPOSITION to a different shore spot and
    -- retry. After a RANDOM 3-5 misses (set per claim in _claimSwarm), give up on
    -- this swarm and move on.
    self._swarmMisses = (self._swarmMisses or 0) + 1
    local budget = self._swarmMissBudget or 4
    if self._swarmMisses >= budget then
        AA.Log:Info("Fishing", "Swarm '%s': bobber %.1fyd from pool centre (tolerance %.1fyd, %s), %d/%d misses. Abandoning.",
            tostring(self._swarmName), d, tol, measured and "pool radius" or "flat fallback",
            self._swarmMisses, budget)
        stopFishingCast("bobber landed outside the pool")
        self:_abandonSwarm(SWARM.UNREACHABLE_TTL)
        return
    end

    AA.Log:Debug("Fishing", "Bobber %.1fyd from pool centre, tolerance %.1fyd (%s) (miss %d/%d). Repositioning.",
        d, tol, measured and "pool radius" or "flat fallback", self._swarmMisses, budget)
    stopFishingCast("bobber landed outside the pool")
    -- Drop the current shore spot + re-solve a DIFFERENT one (new random search
    -- angle) and walk there before recasting. Stopping the channel happens when
    -- Navigation starts moving (fishing cancels on move).
    if self._swarmKey and self._swarmSpotCache then self._swarmSpotCache[self._swarmKey] = nil end
    self._swarmSpot = nil
    self._swarmSpotPending = false
    self._swarmSolveAngle = math.random() * 2 * math.pi
    self._swarmTravelState = "traveling"
    self._bobber = nil
    self._restingAnim = nil
    self._biteDeadline = nil
end

-- === CASTING ===

function Fishing:_ensureStationary()
    if AA.Navigation and AA.Navigation:IsNavigating() then AA.Navigation:Stop() end
    pcall(function()
        if not (type(Host.Unlock) == "function" and type(Host.MoveForwardStop) == "function") then return end
        Host.Unlock(Host.MoveForwardStop); Host.Unlock(Host.MoveBackwardStop)
        Host.Unlock(Host.StrafeLeftStop);  Host.Unlock(Host.StrafeRightStop)
    end)
end

function Fishing:_getRecastDelay()
    -- tonumber on both: `hi < lo` on the next line and the arithmetic two lines
    -- below it both throw on a string, and `or` only catches nil. The throw
    -- unwinds the recast scheduler, which is the loop fishing IS. Same shape as
    -- the bags_full_threshold read below and as every other numeric read in this
    -- file; these two were the last pair left raw.
    local lo = tonumber(cfg("recast_delay_min")) or DEFAULTS.recast_delay_min
    local hi = tonumber(cfg("recast_delay_max")) or DEFAULTS.recast_delay_max
    if hi < lo then hi = lo end
    if AA.Humanize and AA.Humanize.Random then return AA.Humanize:Random(lo, hi) end
    return lo + math.random() * (hi - lo)
end

-- Pre-cast usability check: spell known/usable and not on a REAL cooldown
-- (duration > 1.5s -- the ordinary GCD is <=1.5s and must never block a
-- recast). Mirrors Actions:UseSpell's on-cooldown gate. Fails OPEN (usable)
-- when the read is unavailable/secret -- the cast attempt itself is still the
-- ultimate probe, this just avoids a doomed cast against a known-bad state.
function Fishing:_canCastNow()
    local spellName = fishingSpellName()
    local usable = true
    pcall(function()
        local r = IsUsableSpell(spellName)
        if not issecretvalue(r) then usable = r and true or false end
    end)
    if not usable then return false, "not_usable" end

    -- Canonical: AA.Spells:GetCooldownInfo (secretunwrap-laundered start/
    -- duration) -- a raw Unlock(GetSpellCooldown) read returns Secret numbers
    -- under ForceTaint_Strong. Mirrors actions.lua:UseSpell.
    local onRealCD = false
    if AA.Spells and AA.Spells.GetCooldownInfo then
        pcall(function()
            local start, duration = AA.Spells:GetCooldownInfo(spellName)
            onRealCD = start and start > 0 and duration and duration > 1.5
        end)
    end
    if onRealCD then return false, "on_cooldown" end

    -- HARD RULE (owner, repeatedly): NEVER cast while swimming -- you cannot fish
    -- from the water. IsSwimming() is the reliable LIVE signal; trace-based dry
    -- prediction is not, so this gate -- not the shore-solve -- is the guarantee.
    if AA.IsSwimming and AA.IsSwimming() then return false, "swimming" end

    return true, nil
end

-- Roll the DELIBERATE-MISS die for the cast about to go out. See
-- DEFAULTS.deliberate_miss_pct for what this is and what it is NOT.
--
-- Rolled ONCE PER CAST, at cast time, rather than at bite time. Two reasons:
-- there is exactly one cast site so the latch cannot be set twice for one
-- bobber, and the decision is then already made before any bite signal fires,
-- so none of the three detectors (anim flag, Z-splash, bite-timeout) has to
-- carry its own copy of the check.
-- The band, laundered and ordered, with the retired single key migrated.
--
-- tonumber on every read: these come from config and a comparison against a
-- string throws -- the failure that took out looting's whole scan sweep.
function Fishing:_missBand()
    -- RAW reads, with NO default, because the migration below has to tell "the
    -- user never set this" from "the user set it to the shipped value". cfg()
    -- substitutes DEFAULTS[key] and so can never answer nil -- which made the
    -- first version of this migration branch unreachable. Caught by
    -- tools/test_fishing_miss_band.lua scenario 3, not by reading it back.
    local function raw(key)
        local v
        pcall(function() v = AA.Config:Get("fishing." .. key, nil) end)
        return tonumber(v)
    end

    local lo, hi = raw("deliberate_miss_min_pct"), raw("deliberate_miss_max_pct")

    -- Treat deliberate_miss_pct from profiles saved before 2026-09-26 as a fixed
    -- chance, preserving the user's previous value.
    --
    -- The NEW keys win when both exist: they are what the user set most recently
    -- through the control, and a migration must never walk that back.
    if not lo and not hi then
        local old = raw("deliberate_miss_pct")
        if old then lo, hi = old, old end
    end

    lo = lo or DEFAULTS.deliberate_miss_min_pct
    hi = hi or DEFAULTS.deliberate_miss_max_pct
    -- A user can drag the thumbs past each other through the config file even if
    -- the widget prevents it; order rather than refuse.
    if lo > hi then lo, hi = hi, lo end
    if lo < 0 then lo = 0 end
    if hi > 100 then hi = 100 end
    return lo, hi
end

-- How many casts one held chance survives. Randomised so the re-pick itself is
-- not a fixed period -- a chance that changed every exactly-25 casts would be its
-- own signature.
local MISS_HOLD_MIN, MISS_HOLD_MAX = 15, 40

-- Pick a chance from the band and hold it. Called when the held value has
-- expired, and reset by Start so a new session does not inherit the last one's.
function Fishing:_pickMissChance()
    local lo, hi = self:_missBand()
    local pct = (lo == hi) and lo or (lo + math.random() * (hi - lo))
    self._missChance = pct
    self._missHoldLeft = MISS_HOLD_MIN + math.random(0, MISS_HOLD_MAX - MISS_HOLD_MIN)
    if hi > lo then
        AA.Log:Debug("Fishing",
            "Deliberate-miss chance picked: %.2f%% from the %.2f-%.2f%% band, "
            .. "held for %d cast(s).", pct, lo, hi, self._missHoldLeft)
    end
    return pct
end

function Fishing:_rollDeliberateMiss()
    -- The HELD chance, re-picked when its run of casts is up. See the note on
    -- DEFAULTS.deliberate_miss_min_pct for why this is held rather than drawn
    -- fresh every cast.
    if not self._missChance or not self._missHoldLeft or self._missHoldLeft <= 0 then
        self:_pickMissChance()
    end
    self._missHoldLeft = (self._missHoldLeft or 1) - 1

    local pct = tonumber(self._missChance) or 0
    if pct <= 0 then return false end
    if pct > 100 then pct = 100 end
    if (math.random() * 100) >= pct then return false end
    AA.Log:Debug("Fishing",
        "Deliberate miss rolled (%.2f%% chance): this cast will be left to get away.", pct)
    return true
end

function Fishing:_castFishing()
    local canCast, reason = self:_canCastNow()
    if not canCast then
        AA.Log:Debug("Fishing", "Cast pre-check failed (%s), will retry.", tostring(reason))
        self._nextCastTime = GetTime() + 0.6
        return
    end

    self:_ensureStationary()

    -- Swarm: snap the CAMERA toward the pool right before casting (the BODY was
    -- turned by _faceSwarm's ClickToMove nudge), and log body-facing vs the pool
    -- bearing so a wrong cast direction is diagnosable (is the body actually
    -- facing the pool at cast time, or is ObjectFacing stale like the position?).
    if self._swarmObj and self._swarmPoolPos then
        pcall(function()
            local px, py = AA.ObjectManager:GetPlayerPosition()
            local ox, oy = self._swarmPoolPos.x, self._swarmPoolPos.y
            pcall(function()
                if Host.ObjectExists(self._swarmObj) then
                    local a, b = Host.ObjectPosition(self._swarmObj)
                    if type(a) == "number" then ox, oy = a, b end
                end
            end)
            if px then
                local goal = math.atan2(oy - py, ox - px)
                if goal < 0 then goal = goal + 2 * math.pi end
                if type(Host.SetPlayerFacing) == "function" then pcall(Host.Unlock, Host.SetPlayerFacing, goal) end
                local cur = Host.ObjectFacing(playerObject())
                local delta
                if type(cur) == "number" then delta = (goal - cur + math.pi) % (2 * math.pi) - math.pi end
                AA.Log:Debug("Fishing", "Cast facing: cur=%s goal=%.2f delta=%s (me %.1f,%.1f pool %.1f,%.1f)",
                    tostring(cur), goal, delta and string.format("%.2f", delta) or "nil", px, py, ox, oy)
            end
        end)
    end

    -- HARD RANGE GATE. Nothing above this point verified the POOL was actually
    -- within cast range -- the only distance check in the whole approach is
    -- `hDist > ARRIVE_DIST` measured to the SHORE SPOT, not to the pool. So a
    -- bad shore solve, a stale cached spot, or simply casting mid-walk fired
    -- anyway: the owner's log has a cast at 132yd (14:31:36), then four more at
    -- 21-26yd, every one rejected.
    --
    -- Rejection is not free. _onUnfishableSpot BLACKLISTS the swarm, so an
    -- out-of-range cast burns a pool that was fine. Refusing to cast is
    -- strictly better than casting and being told no.
    if self._swarmObj and self._swarmPoolPos then
        local tooFar, d = false, nil
        pcall(function()
            local px, py = AA.ObjectManager:GetPlayerPosition()
            local ox, oy = self._swarmPoolPos.x, self._swarmPoolPos.y
            pcall(function()
                if Host.ObjectExists(self._swarmObj) then
                    local a, b = Host.ObjectPosition(self._swarmObj)
                    if type(a) == "number" then ox, oy = a, b end
                end
            end)
            if px then
                local dx, dy = ox - px, oy - py
                d = (dx * dx + dy * dy) ^ 0.5
                -- CAST_RANGE_GATE, not CAST_RANGE_MAX: the shore solve aims at
                -- the band, and ARRIVE_DIST lets us stop short of the point it
                -- picked, so gating on MAX exactly would refuse a perfectly
                -- good arrival and re-solve forever. See the constant's note.
                if d > SWARM.CAST_RANGE_GATE then tooFar = true end
            end
        end)
        if tooFar then
            -- Throttled: this runs on the cast tick, and a pool we cannot reach
            -- would otherwise print every pass -- which is exactly the wall of
            -- log spam the rejection path produced.
            local now2 = GetTime()
            if not self._outOfRangeLogAt or now2 - self._outOfRangeLogAt > 3 then
                self._outOfRangeLogAt = now2
                AA.Log:Debug("Fishing", "Pool %.1fyd away (max %.1f), moving closer instead of casting.",
                    d or -1, SWARM.CAST_RANGE_GATE)
            end
            -- Drop the cached shore spot so the next tick re-solves rather than
            -- walking back to the same out-of-range point forever.
            if self._swarmKey and self._swarmSpotCache then
                self._swarmSpotCache[self._swarmKey] = nil
            end
            self._swarmTravelState = nil
            return
        end
    end

    local spellName = fishingSpellName()
    local now = GetTime()
    self._castInFlight = true
    self._castDeadline = now + 2.5    -- wait up to 2.5s for the channel to start
    self._nextCastTime = now + 0.6    -- floor between cast attempts
    self._state = "casting"
    self._bobber = nil
    self._restingAnim = nil
    self._biteDeadline = nil
    self._swarmCastChecked = false
    self._deliberateMiss = self:_rollDeliberateMiss()

    if AA.IsMounted() then
        -- Dismount, then cast a beat later.
        pcall(Host.Unlock, Host.Dismount)
        self._castDeadline = now + 3.2
        C_Timer.After(0.6, function()
            -- Same fix as _isChannelingFishing: AA.Unit.Casting is nil on this
            -- build, so use the helper (raw UnitChannelInfo) rather than a dead
            -- layer that made `channeling` always false and forced a re-cast.
            if self._active and not self:_isChannelingFishing() then
                pcall(Host.Unlock, Host.CastSpellByName, spellName)
            end
        end)
    else
        pcall(Host.Unlock, Host.CastSpellByName, spellName)
    end

    self._stats.casts = self._stats.casts + 1
end

-- === TICK ===

-- The fishing channel's spellID as UnitChannelInfo reports it.
--
-- RETAIL, measured 2026-09-01: the CAST is 131474 but the active channel's 8th
-- return is 131476 -- two different ids for one action.
--
-- CLASSIC 1.60, measured 2026-09-26 by actually casting it with a sampler armed:
-- there is NO separate channel id. Cast id == channel id == the RANK id.
--
--     Unlock(CastSpellByName, "Fishing")
--       UNIT_SPELLCAST_CHANNEL_START  spellID = 7731
--       UNIT_SPELLCAST_SUCCEEDED      spellID = 7731
--       UnitChannelInfo("player")     name = Fishing, 8th return = 7731
--
-- So the retail pair matched NOTHING on this client, and _isChannelingFishing
-- survived only on its `or name ~= nil` fallback -- which means ANY channel was
-- read as fishing. It worked, for the wrong reason, until something else
-- channels.
--
-- All four classic ranks are listed rather than the resolved one: this is a
-- static set, needs no resolution at read time, and accepting a rank the player
-- does not currently have costs nothing (they cannot be channelling it).
local FISHING_CHANNEL_IDS = {
    [131474] = true, [131476] = true,   -- retail: cast, then channel
    [18248]  = true,                    -- Artisan
    [7732]   = true,                    -- Expert
    [7731]   = true,                    -- Journeyman
    [7620]   = true,                    -- Apprentice
}

function Fishing:_isChannelingFishing()
    -- READ THE RAW API. AA.Unit.Casting is NIL on this build -- the gatherer
    -- hit the same and switched to UnitChannelInfo (aa/scripts/gatherer/
    -- script.lua:2696-2702). The old code did `AA.Unit and AA.Unit.Casting and
    -- ...`, which short-circuited to nil and made this ALWAYS return false, so
    -- the loop never saw the channel, timed out, and stopped at _maxFails casts.
    --
    -- The name can be a SECRET string under ForceTaint_Strong, so every read is
    -- pcall-guarded. Positive match on the fishing spellID/name where readable;
    -- otherwise ANY active channel here is the fishing channel (in the fishing
    -- loop the player channels nothing else).
    local channeling = false
    pcall(function()
        local name, _, _, _, _, _, _, spellID = UnitChannelInfo("player")
        if (spellID and FISHING_CHANNEL_IDS[spellID])
            or (type(name) == "string" and name:lower():find("fishing", 1, true))
            or name ~= nil then
            channeling = true
        end
    end)
    return channeling
end

-- Auto-loot the "Patient Treasure" (gameobject id 540505) that a swarm catch can
-- fish up (owner 2026-09-01). It is a SEPARATE gameobject from the bobber, so it
-- needs its own ObjectInteract. Scanned every tick while fishing (the OM already
-- tracks gameobjects); the interact is throttled per-object so a treasure that
-- lingers a few frames is not spam-interacted. Auto-loot (autoLootDefault) grabs
-- its contents on interact, same as a corpse.
local FISHED_TREASURE_ID = 540505
function Fishing:_lootFishedTreasure()
    local OM = AA.ObjectManager
    local list = OM and OM.gameobjects
    if type(list) ~= "table" then return end
    local now = GetTime()
    self._treasureLooted = self._treasureLooted or {}
    for _, en in ipairs(list) do
        local p = (type(en) == "table") and (en.pointer or en.object) or en
        local id; pcall(function() id = Host.ObjectId(p) end)
        if id == FISHED_TREASURE_ID and objExists(en) then
            local key; pcall(function() key = Host.ObjectGUID(p) end)
            key = key or tostring(p)
            if (self._treasureLooted[key] or 0) <= now - 5 then
                self._treasureLooted[key] = now
                AA.Log:Info("Fishing", "Looting fished-up Patient Treasure (%d).", FISHED_TREASURE_ID)
                pcall(function() Host.Unlock(Host.ObjectInteract, p) end)
            end
            return   -- one per tick
        end
    end
end

-- ============================================================
-- === FISHED-UP CHESTS ===
--
-- Owner report 2026-09-12: "when fishing pulls up a chest/container, the bot
-- should move to it, open it, then resume fishing. Currently nothing happens."
-- Verified before writing this: the words chest/container appeared NOWHERE in
-- this file except bag-slot counting, so there was no such path at all -- the
-- bot really did fish one up and leave it floating. The Baneto reference has no
-- equivalent either, so nothing was ported; this is designed here.
--
-- Why it needs a state machine rather than "interact with the nearby chest":
-- the container spawns out where the BOBBER was, which is 13-19yd away now that
-- the standing distance is correct -- well outside interact range. We have to
-- walk. Walking means leaving the shore spot, which means the fishing loop has
-- to be suspended and then resumed, which means every way the walk can fail
-- needs an exit. It has four:
--
--   1. the container despawns or is looted by someone -> resume
--   2. travel makes no progress for CHEST.TRAVEL_STALL_SECS -> blacklist +
--      resume, exactly like SWARM.UNREACHABLE_STRIKES/UNREACHABLE_TTL does for
--      a pool whose shore we cannot reach
--   3. INTERACT_TRIES interacts do not make it go away -> blacklist + resume
--   4. CHEST.RUN_TIMEOUT elapses for any reason at all -> blacklist + resume
--
-- RESUMING is free and deliberately so: we never release the swarm claim or the
-- solved shore spot, we only mark travel state as "traveling" again. _swarmDrive
-- then sees we are no longer at the spot and walks us back to the same one.
-- ============================================================

-- First-seen bookkeeping. Run every tick while chest handling is on, so that by
-- the time a catch happens we already know which containers were ALREADY THERE.
-- Without this the radius+TTL gates alone would happily send us to a world chest
-- that had been sitting on the bank the whole time.
function Fishing:_trackFishedContainers()
    local list = AA.ObjectManager and AA.ObjectManager.gameobjects
    if type(list) ~= "table" then return end
    local names = cfg("fished_chest_names")
    local ids = cfg("fished_chest_ids")
    local idSet = {}
    if type(ids) == "table" then
        for _, id in ipairs(ids) do idSet[tonumber(id) or id] = true end
    end
    if type(names) ~= "table" then names = {} end

    local now = GetTime()
    local known = self._chestKnown
    if not known then known = {}; self._chestKnown = known end

    -- Growth guard, same shape as _cacheSpot: a long session near a busy shore
    -- would otherwise remember every container it ever saw.
    self._chestKnownN = self._chestKnownN or 0
    if self._chestKnownN > CHEST.KNOWN_MAX then
        wipe(known)
        self._chestKnownN = 0
    end

    for _, entry in ipairs(list) do
        -- SKIP, never BREAK: gameobjects is NOT distance-sorted (measured
        -- 2026-09-01, see _findBobber) and breaking early is how the bobber
        -- search used to miss a bobber in plain sight.
        if (objDist(entry) or math.huge) <= CHEST.RADIUS * 2 and objExists(entry) then
            local p = objPtr(entry)
            local matched = false
            pcall(function() matched = objMatches(p, names, idSet) end)
            if matched then
                local key
                pcall(function() key = Host.ObjectGUID(p) end)
                key = key or tostring(p)
                if not known[key] then
                    known[key] = now
                    self._chestKnownN = self._chestKnownN + 1
                end
            end
        end
    end
end

-- Called from _catchBobber with the bobber's last position. Opens the window in
-- which a newly-appeared container counts as "this catch pulled it up".
function Fishing:_openChestWindow(x, y, z)
    if not cfg("fished_chest_enabled") then return end
    if not x then return end
    self._chestWatchPos = { x = x, y = y, z = z }
    self._chestWatchFrom = GetTime() - CHEST.APPEAR_SLACK
    self._chestWatchUntil = GetTime() + CHEST.TTL
end

-- Pick the nearest NEW container inside the window. Returns pointer, key, name,
-- or nil. Every gate here is a constraint from the design note above; dropping
-- any one of them turns this into "wander off to world chests".
function Fishing:_findFishedChest()
    local watchPos = self._chestWatchPos
    if not (watchPos and self._chestWatchUntil) then return nil end
    if GetTime() > self._chestWatchUntil then return nil end

    local list = AA.ObjectManager and AA.ObjectManager.gameobjects
    if type(list) ~= "table" then return nil end
    local names = cfg("fished_chest_names")
    local ids = cfg("fished_chest_ids")
    local idSet = {}
    if type(ids) == "table" then
        for _, id in ipairs(ids) do idSet[tonumber(id) or id] = true end
    end
    if type(names) ~= "table" then names = {} end

    local known = self._chestKnown or {}
    local opened = self._chestOpened or {}
    local bestP, bestKey, bestName, bestD

    for _, entry in ipairs(list) do
        if objExists(entry) then
            local p = objPtr(entry)
            local matched = false
            pcall(function() matched = objMatches(p, names, idSet) end)
            if matched then
                local key
                pcall(function() key = Host.ObjectGUID(p) end)
                key = key or tostring(p)
                local firstSeen = known[key]
                -- NEW means "first seen no earlier than APPEAR_SLACK before the
                -- catch". An unknown key is treated as new: the object entered
                -- the OM this very tick, which is the commonest case for a
                -- container that just surfaced.
                local isNew = (firstSeen == nil) or (firstSeen >= self._chestWatchFrom)
                if isNew and not opened[key] and not blIsBlacklisted("fishchest", key) then
                    local ox, oy, oz
                    pcall(function()
                        local a, b, c = Host.ObjectPosition(p)
                        if type(a) == "number" then ox, oy, oz = a, b, c end
                    end)
                    if ox then
                        local dx, dy = ox - watchPos.x, oy - watchPos.y
                        local d = (dx * dx + dy * dy) ^ 0.5
                        if d <= CHEST.RADIUS and (not bestD or d < bestD) then
                            bestP, bestKey, bestD = p, key, d
                            bestName = objName(entry) or "container"
                            self._chestPos = { x = ox, y = oy, z = oz }
                        end
                    end
                end
            end
        end
    end
    return bestP, bestKey, bestName
end

function Fishing:_claimChest(obj, key, name)
    self._chestObj = obj
    self._chestKey = key
    self._chestName = name or "container"
    self._chestClaimedAt = GetTime()
    self._chestTries = 0
    self._chestInteractAt = 0
    self._chestTravelBest = nil
    self._chestTravelProgressAt = nil
    -- Stop fishing cleanly. Moving cancels the channel anyway, but dropping the
    -- bobber handle here keeps _watchBobber from chasing a bobber we abandoned.
    self._bobber = nil
    self._restingAnim = nil
    self._biteDeadline = nil
    self._castInFlight = false
    -- Drop "arrived" for the duration. WantsToBeInWater() is gated on it, and
    -- that flag is what tells steering.lua's water watchdog to leave us alone
    -- while we sit at the pool edge. Walking to a chest is NOT that, so the
    -- watchdog must be live again -- if this detour puts us in deep water we
    -- want to be pulled out, not left swimming.
    self._swarmTravelState = self._swarmObj and "traveling" or self._swarmTravelState
    AA.Log:Info("Fishing", "Fished up '%s', walking over to open it.", tostring(self._chestName))
end

-- Release the chest and hand control back to the fishing loop. ttl blacklists
-- it (unreachable / would not open); nil releases without blacklisting (opened
-- successfully, despawned, or the user turned the feature off).
function Fishing:_abandonChest(ttl)
    if self._chestKey and ttl then
        blAdd("fishchest", self._chestKey, ttl)
    end
    if AA.Navigation and AA.Navigation:IsNavigating() then AA.Navigation:Stop() end
    self._chestObj = nil
    self._chestKey = nil
    self._chestName = nil
    self._chestPos = nil
    self._chestClaimedAt = nil
    self._chestTries = nil
    self._chestInteractAt = nil
    self._chestTravelBest = nil
    self._chestTravelProgressAt = nil
    self._chestWatchPos = nil
    self._chestWatchUntil = nil
    self._chestWatchFrom = nil
    -- RESUME: the swarm claim and its solved shore spot are untouched, so all
    -- that is needed is to stop claiming we are standing at it. _swarmDrive
    -- walks us back on the next tick and re-runs the face-the-pool step.
    if self._swarmObj then
        self._swarmTravelState = "traveling"
        self._swarmFaceStart = nil
        self._swarmFaceStopped = false
    end
    self._nextCastTime = GetTime() + self:_getRecastDelay()
end

-- One tick of the chest detour. Returns TRUE while it owns the character (the
-- caller must skip the fishing loop this tick), FALSE when there is nothing to
-- do or it has just finished.
function Fishing:_chestDrive(elapsed)
    -- Feature turned off mid-run: let go cleanly rather than stranding state.
    if not cfg("fished_chest_enabled") then
        if self._chestObj then self:_abandonChest(nil) end
        return false
    end

    if not self._chestObj then
        local obj, key, name = self:_findFishedChest()
        if not obj then return false end
        self:_claimChest(obj, key, name)
    end

    local now = GetTime()

    -- Backstop 4: hard cap on the whole detour, whatever went wrong.
    if (now - (self._chestClaimedAt or now)) > CHEST.RUN_TIMEOUT then
        AA.Log:Warn("Fishing", "Chest '%s' took longer than %ds. Giving up and going back to fishing.",
            tostring(self._chestName), CHEST.RUN_TIMEOUT)
        self:_abandonChest(CHEST.BLACKLIST_TTL)
        return false
    end

    -- Exit 1: gone. Either we opened it or somebody else did. Either way we are
    -- done here, and it is NOT a failure, so no blacklist.
    if not objExists(self._chestObj) then
        AA.Log:Info("Fishing", "Chest '%s' opened or gone, resuming fishing.", tostring(self._chestName))
        self._chestOpened = self._chestOpened or {}
        -- Same growth guard as _chestKnown: bounded, never unbounded.
        self._chestOpenedN = (self._chestOpenedN or 0) + 1
        if self._chestOpenedN > CHEST.KNOWN_MAX then
            wipe(self._chestOpened)
            self._chestOpenedN = 1
        end
        if self._chestKey then self._chestOpened[self._chestKey] = now end
        self:_abandonChest(nil)
        return false
    end

    -- LIVE position, not the claim snapshot -- same convention as _faceSwarm.
    local cpos = self._chestPos
    pcall(function()
        local a, b, c = Host.ObjectPosition(self._chestObj)
        if type(a) == "number" then cpos = { x = a, y = b, z = c } end
    end)
    if not cpos then
        self:_abandonChest(CHEST.BLACKLIST_TTL)
        return false
    end
    self._chestPos = cpos

    local px, py = AA.ObjectManager:GetPlayerPosition()
    if not px then return true end   -- no position read: hold, do not cast blind
    local dx, dy = px - cpos.x, py - cpos.y
    local dist = (dx * dx + dy * dy) ^ 0.5

    if dist > CHEST.ARRIVE_DIST then
        -- Exit 2: progress watchdog. Identical in shape to the swarm travel
        -- watchdog, and for the identical reason -- MoveTo's arrived=false
        -- callback does not fire for a route that engages but never advances.
        if not self._chestTravelBest or dist < self._chestTravelBest - 1 then
            self._chestTravelBest = dist
            self._chestTravelProgressAt = now
        elseif (now - (self._chestTravelProgressAt or now)) > CHEST.TRAVEL_STALL_SECS then
            AA.Log:Warn("Fishing", "Can't reach chest '%s' (%.0fyd, no progress %ds). Blacklisting it and going back to fishing.",
                tostring(self._chestName), dist, CHEST.TRAVEL_STALL_SECS)
            self:_abandonChest(CHEST.BLACKLIST_TTL)
            return false
        end

        -- Ground only. A fished-up chest is a few yards away across the water's
        -- edge; there is nothing here worth a flight, and taking off would fight
        -- the watcher frame's flight gate.
        AA.Navigation:MoveTo(cpos.x, cpos.y, cpos.z, function(arrived)
            if arrived == false then
                AA.Log:Debug("Fishing", "Nav reported no route to chest '%s'.", tostring(self._chestName))
                self:_abandonChest(CHEST.BLACKLIST_TTL)
            end
        end, nil, { groundOnly = true })
        return true
    end

    -- Arrived. Interact, spaced out -- an interact that worked normally despawns
    -- the object well inside INTERACT_GAP, and the despawn is caught by exit 1
    -- at the top of the next tick.
    self:_ensureStationary()
    if (now - (self._chestInteractAt or 0)) >= CHEST.INTERACT_GAP then
        self._chestInteractAt = now
        self._chestTries = (self._chestTries or 0) + 1
        -- Exit 3: it will not open. Blacklist so the next catch here does not
        -- immediately re-target the same stubborn object.
        if self._chestTries > CHEST.INTERACT_TRIES then
            AA.Log:Warn("Fishing", "Chest '%s' did not open in %d interacts. Blacklisting it and going back to fishing.",
                tostring(self._chestName), CHEST.INTERACT_TRIES)
            self:_abandonChest(CHEST.BLACKLIST_TTL)
            return false
        end
        AA.Log:Debug("Fishing", "Opening chest '%s' (try %d/%d).",
            tostring(self._chestName), self._chestTries, CHEST.INTERACT_TRIES)
        pcall(function() Host.Unlock(Host.ObjectInteract, self._chestObj) end)
    end
    return true
end

function Fishing:update(elapsed)
    -- Fished-up Patient Treasure: grab it whenever it appears, in any mode.
    self:_lootFishedTreasure()

    -- Stop conditions ---------------------------------------------------------
    if cfg("stop_on_combat") and AA.SafeBool(false, UnitAffectingCombat, "player") then
        if self._state ~= "combat" then
            -- === STAND AND FIGHT =====================================
            --
            -- Pausing the fishing loop is NOT enough: AA.Navigation runs
            -- on its own, so the MoveTo the patrol issued kept driving the
            -- bot down its path while a mob chewed on it. Owner, live
            -- 2026-09-20: "it kept running the path rather than killing
            -- the mob then continuing".
            --
            -- It could not fly away either -- navigation.lua gates flight
            -- on `not inCombat()` -- so what was actually observed was a
            -- GROUND run of 210yd while under attack. Both halves of that
            -- report are this one bug.
            --
            -- Stopping movement hands the fight to the loaded rotation
            -- (Combat ticks independently of which script is active) and
            -- lets the patrol issue a fresh leg once combat ends, by which
            -- time flight is ungated again.
            if AA.Navigation and AA.Navigation:IsNavigating() then
                pcall(function() AA.Navigation:Stop() end)
            end
            -- Forget the in-flight leg so _patrolTick/_swarmDrive issue a
            -- fresh MoveTo rather than treating it as still owned.
            self._patrolMoveKey, self._swarmMoveKey = nil, nil
            self._patrolFlying, self._swarmFlying = false, false
            -- Fishing with no rotation loaded is a legitimate way to run
            -- this, but a SILENT one is how "why did it just die" happens.
            -- Said once, by name, exactly as the Gatherer does it.
            local RC = AA.RotationControl
            if RC and RC.IsAvailable and not RC:IsAvailable()
                and not self._undefendedWarned then
                self._undefendedWarned = true
                AA.Log:Warn("Fishing", "No rotation loaded, so fishing will not fight back if attacked.")
            end
            AA.Log:Info("Fishing", "Combat detected, stopping to fight.")
        end
        -- Rare-drop mode keeps its trip state; it only forgets the leg in
        -- flight (re-issued once the fight ends) and drops a half-built mail.
        if AA.FishingRare and AA.FishingRare:Active() then
            pcall(function() AA.FishingRare:OnCombat() end)
        end
        self._state = "combat"
        self._bobber = nil
        self._castInFlight = false
        return
    end

    if AA.SafeBool(false, UnitIsDeadOrGhost, "player") then
        self._state = "idle"
        self._bobber = nil
        self._castInFlight = false
        -- Rare-drop mode has no corpse run: the run stops (design, Failures).
        if AA.FishingRare and AA.FishingRare:Active() then
            pcall(function() AA.FishingRare:OnDeath(self) end)
        end
        return
    end

    -- === RARE-DROP MODE (2026-10-18, retail only) =========================
    --
    -- docs/superpowers/specs/2026-10-18-fishing-rare-drops-design.md and
    -- aa/systems/fishing_rare.lua. The mode's state machine owns the tick: it
    -- answers TRUE only when we stand at a script position, facing water, with
    -- no trip due -- and only then does the normal cast/bite loop below run.
    -- Its bags/destroy TRIGGERS take the place of the destroy stand-down and the
    -- bags-full stop (Destroying is HELD while the mode runs and released only in its
    -- trip's DESTROY step), and swarm_enabled is ignored.
    local rareMode = AA.FishingRare and AA.FishingRare:Enabled()
    if rareMode then
        if self._swarmObj then self:_abandonSwarm(nil) end
        local okR, ready = pcall(AA.FishingRare.Tick, AA.FishingRare, self, elapsed)
        if not okR then
            local tn = GetTime()
            if not self._rareErrAt or tn - self._rareErrAt > 5 then
                self._rareErrAt = tn
                AA.Log:Error("Fishing", "Rare-drop tick error: %s", tostring(ready))
            end
            ready = false
        end
        if not self._active then return end
        if not ready then
            self._state = AA.FishingRare:StateLabel()
            return
        end
    elseif AA.FishingRare and AA.FishingRare:Active() then
        -- Switched off mid-run: let go of everything it holds.
        AA.FishingRare:End()
    end

    -- === STAND DOWN WHILE AUTO DESTROY DRAINS THE BAGS ===================
    --
    -- Owner, 2026-09-21: "when fishing and the destroy kicks in, the casting
    -- of fishing interrupts the destroy, can we destroy all the filtered items
    -- before continuing to fish?"
    --
    -- The two loops were both driving the character with no knowledge of each
    -- other: `destroying.lua` puts an item on the cursor and deletes it (two
    -- protected calls), and a fishing cast landing between them takes the
    -- cursor with it. Nothing here is a fix inside either loop -- they simply
    -- must not both run, and the destroy is the one that finishes.
    --
    -- ABOVE `stop_bags_full` deliberately. That check stops the BOT when the
    -- bags are full, and the whole point of a drain is that full bags are a
    -- condition we can clear. Draining first means the stop only fires if the
    -- drain could not help (nothing listed left in the bags).
    --
    -- The in-flight cast is STOPPED rather than left to finish. Letting it run
    -- keeps `_catchBobber`'s interact in play -- another protected call -- which
    -- is the same collision this gate exists to end. One lost bobber per drain
    -- is the price, and it is the right one.
    if not rareMode and AA.Destroying and AA.Destroying.HasWork and AA.Destroying:HasWork() then
        if self._castInFlight or self:_isChannelingFishing() then
            stopFishingCast("auto destroy is clearing the bags")
        end
        self._bobber = nil
        self._castInFlight = false
        self._state = "destroying"
        -- Pay the normal recast pause once the drain ends, so fishing does not
        -- resume on the very frame the last item goes.
        self._nextCastTime = GetTime() + self:_getRecastDelay()
        return
    end

    if not rareMode and cfg("stop_bags_full") then
        -- tonumber, NOT a bare `or 0`: `or` catches nil and lets a STRING
        -- through to `bagFreeSlots() <= threshold`, which throws -- the
        -- same shape that took out the loot sweep on 2026-09-26. Every
        -- other numeric read in this file already launders (see :1895).
        local threshold = tonumber(cfg("bags_full_threshold"))
            or DEFAULTS.bags_full_threshold
        if bagFreeSlots() <= threshold then
            AA.Log:Info("Fishing", "Bags full (%d free), stopping.", bagFreeSlots())
            -- AA.StopBot, not a bare `AA.running = false`: clearing the flag
            -- alone left the SCRIPT registered and the MOVERS running -- see
            -- aa/core/halt.lua's StopBot note and main_window.lua:453.
            AA.StopBot("fishing: bags full")
            self:Stop()
            return
        end
    end

    -- "Unlimited casts" toggle (panel, 2026-09-13). NOT in DEFAULTS on purpose:
    -- cfg() would then hand back true for a profile that never saw the toggle and
    -- silently discard a cap it had set on the old slider. Unset = derive from
    -- max_casts, exactly as before (0 = unlimited).
    local maxCasts = tonumber(cfg("max_casts")) or 0
    local unlimited = AA.Config:Get("fishing.max_casts_unlimited", nil)
    if unlimited == nil then unlimited = maxCasts <= 0 end
    if not unlimited and maxCasts > 0 and self._stats.casts >= maxCasts then
        AA.Log:Info("Fishing", "Max casts (%d) reached, stopping.", maxCasts)
        AA.StopBot("fishing: max casts reached")
        self:Stop()
        return
    end

    -- Fished-up chests ----------------------------------------------------------
    -- BEFORE the swarm drive, because both want to drive movement and the chest
    -- detour is the short, bounded one -- letting _swarmDrive walk us back to
    -- the shore spot while _chestDrive walks us to the chest would have the two
    -- fighting over MoveTo every tick. AFTER the stop conditions above, so
    -- combat / death / full bags still outrank a chest.
    if cfg("fished_chest_enabled") then
        self:_trackFishedContainers()
        local okC, busy = pcall(function() return self:_chestDrive(elapsed) end)
        if not okC then
            -- Never let a chest error wedge fishing: log it, drop the detour,
            -- carry on. Same fail-safe posture as the swarm drive below.
            AA.Log:Error("Fishing", "Chest drive error: %s", tostring(busy))
            pcall(function() self:_abandonChest(nil) end)
        elseif busy then
            self._state = "chest"
            return
        end
    elseif self._chestObj then
        -- User turned it off mid-detour: release cleanly.
        self:_abandonChest(nil)
    end

    -- Swarm mode ----------------------------------------------------------------
    -- Decides WHERE we should be standing and WHETHER it's OK to cast this
    -- tick. Returns true = proceed with the normal cast/bite loop below
    -- (either "still-fish right here" or "we're at the claimed swarm's shore
    -- spot, facing it"); false = we're busy traveling/solving/patrolling, so
    -- skip casting this tick (but let an already-in-flight cast/channel run
    -- to completion rather than yanking it).
    if cfg("swarm_enabled") and not rareMode then
        local ok, ready = pcall(function() return self:_swarmDrive(elapsed) end)
        if not ok then
            AA.Log:Error("Fishing", "Swarm drive error: %s", tostring(ready))
            -- FAIL CLOSED (owner 2026-09-14): with pool fishing on we ONLY cast
            -- into pools, so an error holds the cast rather than still-fishing.
            ready = false
        end
        -- Belt and braces for the same rule: whatever _swarmDrive answered, no
        -- claimed pool means no cast.
        if ready and not self._swarmObj then ready = false end
        -- A cast still channelling with NO pool claimed (the pool despawned, was
        -- ceded, or the claim was dropped mid-cast) is fishing open water: stop
        -- it. Throttled so a slow stop does not re-issue every tick.
        if not self._swarmObj and self:_isChannelingFishing() then
            local tn = GetTime()
            if not self._noClaimStopAt or tn - self._noClaimStopAt > 1.5 then
                self._noClaimStopAt = tn
                stopFishingCast("no pool claimed")
                self._bobber = nil
            end
        end
        if not ready and not self._castInFlight and not self:_isChannelingFishing() then
            self._state = "swarm"
            return
        end
    elseif self._swarmObj then
        -- User turned swarm mode off mid-hunt: release the claim cleanly.
        self:_abandonSwarm(nil)
    end

    -- Main loop ---------------------------------------------------------------
    local channeling = self:_isChannelingFishing()

    if channeling then
        -- We're fishing: clear the cast-in-flight latch and watch the bobber.
        self._castInFlight = false
        self._failCount = 0
        self._state = "fishing"
        self:_watchBobber()
        return
    end

    -- Not channeling. If a cast was in flight, give it time to start the channel.
    if self._castInFlight then
        if GetTime() < self._castDeadline then return end
        -- Channel never started in time \226\134\146 count a fail and allow a recast.
        self._castInFlight = false
        self._failCount = self._failCount + 1
        if self._failCount >= self._maxFails then
            AA.Log:Warn("Fishing", "Cast failed %d times (face the water?), stopping.", self._failCount)
            -- AA.StopBot, not a bare `AA.running = false`: clearing the flag
            -- alone left the SCRIPT registered and the MOVERS running -- see
            -- aa/core/halt.lua's StopBot note and main_window.lua:453.
            AA.StopBot("fishing: cast failed repeatedly")
            self:Stop()
            return
        end
    end

    -- Channel ended (or never cast): clear stale bobber tracking.
    self._bobber = nil
    self._restingAnim = nil
    self._biteDeadline = nil
    self._state = "idle"

    -- A deliberate miss ends here, with the fish gone and nothing clicked.
    -- Clear the latch so the NEXT cast rolls its own die, and pay the same
    -- post-catch pause _catchBobber pays -- losing a fish and instantly
    -- re-casting to the frame is more robotic than never missing at all,
    -- which would defeat the entire point of the feature.
    if self._deliberateMiss then
        self._deliberateMiss = false
        self._nextCastTime = GetTime() + self:_getRecastDelay() + 0.8
    end

    -- Recast cooldown gate (prevents per-frame spam).
    if GetTime() < (self._nextCastTime or 0) then return end

    self:_castFishing()
end

-- ============================================================
-- === SWARM FISHING (a mode of this same script) ===
--
-- Hunts Fishing Swarm/pool gameobjects instead of still-fishing a fixed
-- spot: scan -> claim -> solve a walkable shore spot near the pool -> travel
-- (walk or fly) -> face the pool and cast, recasting any cast that lands
-- outside the pool -> release on expiry/despawn/another-player's-claim.
-- ============================================================

-- Distance-sorted scan of AA.ObjectManager.gameobjects for a swarm/pool that
-- matches the configured name patterns or explicit id list, isn't currently
-- blacklisted (recently expired/ninja'd/unreachable), within fishing.swarm_radius.
function Fishing:_scanForSwarm()
    local list = AA.ObjectManager and AA.ObjectManager.gameobjects
    if not list then return nil end
    local radius = tonumber(cfg("swarm_radius")) or 200

    -- Pick the NEAREST matching, un-blacklisted pool -- NOT the first one in the
    -- list. The gameobjects list is not distance-sorted, so returning first-match
    -- (as this did) kept claiming a FAR pool that then stalled in travel or had no
    -- reachable shore, abandoning it, while a near fishable pool sat ignored --
    -- measured live 2026-09-03: it grabbed a 170yd Bubbling Bloom, stalled 15s,
    -- gave up, over and over. Nearest-first means the reachable pool wins.
    local best, bestDist
    local skipped = 0
    for _, entry in ipairs(list) do
        local d = objDist(entry) or math.huge
        if d <= radius and objExists(entry) then
            local matched = false
            pcall(function() matched = self:_isSwarmMatch(objPtr(entry)) end)
            if matched and blIsBlacklisted("swarm", tostring(objPtr(entry))) then
                skipped = skipped + 1
            elseif matched then
                if not bestDist or d < bestDist then
                    best, bestDist = objPtr(entry), d
                end
            end
        end
    end
    self._swarmSkippedBlacklisted = skipped
    return best
end

-- A pool we may fish: a known/typed pool (objIsPool) the user has not switched
-- off. Kept as a method because the swarm scan and the pool overlay both go
-- through it. Extra args from older callers are ignored.
function Fishing:_isSwarmMatch(obj)
    local isPool, oid = objIsPool(obj)
    if not isPool then return false end
    return not poolDisabled(oid)
end

-- Discovery aid: when swarm mode is on but nothing nearby matched, log the
-- nearby gameobjects (name + id + distance) at Debug so an unrecognised pool can
-- be added to the Fishing Pools list. Throttled -- one dump per
-- SWARM.DISCOVERY_LOG_INTERVAL.
-- AA_LogObjects() / AA_Inspect() (object_inspector.lua) are the general-purpose
-- version of this same aid, usable outside of a fishing session too.
function Fishing:_logNearbyObjectsForDiscovery()
    local now = GetTime()
    if now - (self._swarmDiscoveryLastLog or 0) < SWARM.DISCOVERY_LOG_INTERVAL then return end
    self._swarmDiscoveryLastLog = now

    local list = AA.ObjectManager and AA.ObjectManager.gameobjects
    if not list then return end
    local radius = tonumber(cfg("swarm_radius")) or 200
    local parts = {}
    for _, entry in ipairs(list) do
        if #parts >= SWARM.DISCOVERY_LOG_MAX then break end
        -- SKIP, never break, on distance: gameobjects is not distance-sorted.
        if (objDist(entry) or math.huge) <= radius and objExists(entry) then
            local okName, name = pcall(Host.ObjectName, objPtr(entry))
            local okId, oid = pcall(Host.ObjectId, objPtr(entry))
            if okName and name then
                parts[#parts + 1] = string.format("%s(id=%s,%.0fyd)",
                    name, tostring(okId and oid or "?"), (objDist(entry) or math.huge))
            end
        end
    end

    if #parts > 0 then
        AA.Log:Debug("Fishing",
            "Swarm mode: no enabled pool within %dyd. Nearby gameobjects (add an unrecognised pool to the Fishing Pools list): %s",
            radius, table.concat(parts, ", "))
    else
        AA.Log:Debug("Fishing", "Swarm mode: no gameobjects at all within %dyd.", radius)
    end
end

-- Has the claimed pool dropped out of the object manager while we stand at it?
--
-- Owner 2026-09-14: "its not detecting that the pool has gone". ObjectExists on
-- a stale pointer is not the only signal: a fished-out pool leaves the OM's
-- gameobject list. Only trusted once ARRIVED (we are within cast range, so the
-- pool is well inside OM range) -- while travelling a far pool can legitimately
-- be outside the list. Throttled to 1 Hz; two consecutive misses required so
-- one list rebuild cannot release a live pool.
function Fishing:_claimLeftObjectManager()
    if self._swarmTravelState ~= "arrived" then self._claimMissingN = 0; return false end
    local now = GetTime()
    if self._claimOMCheckAt and now - self._claimOMCheckAt < 1 then return false end
    self._claimOMCheckAt = now
    local list = AA.ObjectManager and AA.ObjectManager.gameobjects
    if type(list) ~= "table" or #list == 0 then return false end
    for _, e in ipairs(list) do
        if objPtr(e) == self._swarmObj then self._claimMissingN = 0; return false end
    end
    self._claimMissingN = (self._claimMissingN or 0) + 1
    return self._claimMissingN >= 2
end

-- Claim a swarm: snapshot its identity/position and reset per-claim state.
function Fishing:_claimSwarm(obj)
    local name = "?"
    local oid = nil
    pcall(function() name = Host.ObjectName(obj) or "?" end)
    pcall(function() oid = Host.ObjectId(obj) end)
    local sx, sy, sz = Host.ObjectPosition(obj)

    self._swarmObj = obj
    self._swarmKey = tostring(obj)
    self._swarmId = oid
    self._swarmName = name
    self._swarmClaimedAt = GetTime()
    self._swarmPoolPos = sx and { x = sx, y = sy, z = sz } or nil
    self._swarmSpot = nil
    self._swarmSpotPending = false
    self._swarmShoreFails = 0
    self._swarmTravelState = "traveling"
    self._swarmFlying = false
    -- Miss handling: on a cast that lands off-pool, reposition to a different
    -- shore spot and retry; after a RANDOM 3-5 misses, abandon the swarm.
    self._swarmMisses = 0
    self._claimMissingN = 0
    self._swarmMissBudget = math.random(3, 5)
    self._swarmSolveAngle = math.random() * 2 * math.pi
    self._ninjaSeen = nil   -- dwell timers belong to one claim
    self._swarmDeepSteps, self._swarmDeepStepAt = nil, nil

    if sx then
        AA.Log:Info("Fishing", "Swarm claimed: %s (id=%s) at %.0f,%.0f", tostring(name), tostring(oid), sx, sy)
    else
        AA.Log:Info("Fishing", "Swarm claimed: %s (id=%s)", tostring(name), tostring(oid))
    end
end

-- Release the current claim. ttl (seconds) blacklists it so we don't
-- immediately re-pick the same swarm; pass nil to release WITHOUT
-- blacklisting (e.g. user disabled swarm mode, or a swarm break started).
function Fishing:_abandonSwarm(ttl)
    if self._swarmKey and ttl then
        blAdd("swarm", self._swarmKey, ttl)
    end
    if AA.Navigation and AA.Navigation:IsNavigating() then AA.Navigation:Stop() end
    self._swarmObj = nil
    self._swarmKey = nil
    self._swarmId = nil
    self._swarmName = nil
    self._swarmClaimedAt = nil
    self._swarmPoolPos = nil
    self._swarmSpot = nil
    self._swarmSpotPending = false
    self._swarmShoreFails = 0
    self._swarmTravelState = nil
    self._swarmFlying = false
    self._swarmTravelBest = nil
    self._swarmTravelProgressAt = nil
    self._swarmMoveKey = nil
    self._swarmMoveAt = nil
    self._ninjaSeen = nil
    self._swarmDeepSteps, self._swarmDeepStepAt = nil, nil
end

-- Anti-ninja: has another player been within fishing.swarm_ninja_range of the
-- claimed pool CONTINUOUSLY for fishing.swarm_ninja_dwell seconds? Checked
-- against AA.ObjectManager's players list (other players only -- measured
-- 2026-09-14 that the bucket does not contain the local player).
--
-- WHY DWELL + 3D (owner report 2026-09-14: "theres still a bubbling bloom pool
-- infront of me, but bot is saying its on a temp skip ... its useable"). The old
-- check fired on a single tick with a flat 2D distance, so a player riding past
-- or FLYING OVERHEAD cost a perfectly usable pool a 90s skip, and nothing logged
-- who. Now:
--   * distance is 3D against the pool's z -- or the local player's z when the
--     pool's reads 0, which it does in some zones (nav_api.lua anchors on the
--     player for the same reason); a flyer above no longer counts;
--   * the player must STAY in range for the dwell time; leaving resets them;
--   * returns the name and distance so the cede is logged with evidence.
-- Returns name, distance of the first player past the dwell, or nil.
function Fishing:_swarmNinjaNearby()
    local pool = self._swarmPoolPos
    if not pool then return nil end
    local list = AA.ObjectManager and AA.ObjectManager.players
    if not list then return nil end
    local range = tonumber(cfg("swarm_ninja_range")) or 25
    local dwell = tonumber(cfg("swarm_ninja_dwell")) or 8
    local now = GetTime()

    local refZ = tonumber(pool.z)
    if not refZ or refZ == 0 then
        local okMe, _, _, mz = pcall(Host.ObjectPosition, "player")
        refZ = (okMe and type(mz) == "number") and mz or nil
    end

    local seen = self._ninjaSeen
    if not seen then seen = {}; self._ninjaSeen = seen end
    local present = {}
    for _, entry in ipairs(list) do
        if objExists(entry) then
            local p = objPtr(entry)
            local okPos, ox, oy, oz = pcall(Host.ObjectPosition, p)
            if okPos and type(ox) == "number" then
                local dx, dy = ox - pool.x, oy - pool.y
                local dz = (refZ and type(oz) == "number") and (oz - refZ) or 0
                local d = (dx * dx + dy * dy + dz * dz) ^ 0.5
                if d <= range then
                    local key
                    pcall(function() key = Host.ObjectGUID(p) end)
                    key = key and tostring(key) or tostring(p)
                    present[key] = true
                    local since = seen[key]
                    if not since then
                        seen[key] = now
                    elseif now - since >= dwell then
                        local nm = objName(entry) or "?"
                        return nm, d
                    end
                end
            end
        end
    end
    -- Anyone not in range THIS check starts over next time they come back.
    for key in pairs(seen) do
        if not present[key] then seen[key] = nil end
    end
    return nil
end

-- Rotate the BODY to `goal` radians WITHOUT TRANSLATING.
--
-- Three mechanisms, tried in order, all optional and all type-checked before the
-- call -- a missing native must degrade to "could not turn", never throw:
--   1. FaceDirection(goal, true) -- the unlocker's body-turn where it exists.
--   2. SetPlayerFacing(goal)     -- camera-side on this client on its own, which
--      is exactly why (3) follows it rather than standing alone.
--   3. SendMovementHeartbeat()   -- pushes the new facing SERVER-side. Documented
--      as required after SetPlayerFacing before any facing-dependent action
--      (MD/03-api/unlocker-apis.md [UNL-2.9]); without it the server still holds
--      the old heading and the cast is thrown on THAT.
-- Returns true if at least one mechanism was actually callable, so the caller can
-- tell "turned" from "no primitive available" and fall back to the walk-nudge.
function Fishing:_turnInPlace(goal)
    local acted = false
    if type(Host.FaceDirection) == "function" then
        if pcall(Host.Unlock, Host.FaceDirection, goal, true) then acted = true end
    end
    if type(Host.SetPlayerFacing) == "function" then
        if pcall(Host.Unlock, Host.SetPlayerFacing, goal) then acted = true end
    end
    if AA.SyncMovement then
        AA.SyncMovement()
    elseif type(Host.SendMovementHeartbeat) == "function" then
        pcall(Host.Unlock, Host.SendMovementHeartbeat)
    end
    return acted
end

-- Turn the CHARACTER BODY toward the pool. CRITICAL: on this client
-- SetPlayerFacing only moves the CAMERA, not the body -- and the fishing cast
-- follows the BODY heading, so a camera-only turn sent the bobber off to the
-- side ("looks like I'm facing it but it cast left"). So we turn the body
-- PHYSICALLY: ClickToMove a ~1yd step toward the pool makes the character rotate
-- to face it (and take a small step). We nudge until ObjectFacing (the real body
-- bearing) matches the pool, capped by NUDGE_MAX so we never wade into the water
-- chasing it, then stop. Returns TRUE once the BODY faces the pool; the caller
-- gates the cast on this. On read failure returns TRUE (fish blind, don't block).
function Fishing:_faceSwarm(elapsed)
    -- LIVE pool position -- the claim snapshot (_swarmPoolPos) can be stale after
    -- travelling to the spot, which would nudge us the wrong way.
    local pool = self._swarmPoolPos
    pcall(function()
        if self._swarmObj and Host.ObjectExists(self._swarmObj) then
            local ox, oy, oz = Host.ObjectPosition(self._swarmObj)
            if type(ox) == "number" then pool = { x = ox, y = oy, z = oz } end
        end
    end)
    -- No readable pool position: we cannot aim at the pool, so do not cast
    -- (pool fishing only ever casts INTO a pool -- owner 2026-09-14).
    if not pool then return false end
    local aligned = false
    pcall(function()
        local px, py, pz = AA.ObjectManager:GetPlayerPosition()
        if not px then aligned = true; return end   -- can't read pos: don't block
        local goal = math.atan2(pool.y - py, pool.x - px)
        if goal < 0 then goal = goal + 2 * math.pi end
        local player = playerObject()
        local cur = player and Host.ObjectFacing(player)
        local faced = true
        if cur then
            local delta = (goal - cur) % (2 * math.pi)
            if delta > math.pi then delta = delta - 2 * math.pi end
            faced = math.abs(delta) <= SWARM.FACE_EPS
        end -- (can't read facing => faced stays true, don't block forever)

        -- Cast ONLY once the BODY actually faces the pool (delta <= FACE_EPS) --
        -- gated on the REAL facing + a time budget, NOT a frame count. A frame cap
        -- is hit in ~3 frames, BEFORE the turn finishes, so it cast mid-turn and
        -- the bobber sailed off (log: delta ~2.0 rad). Give up after FACE_TIMEOUT
        -- so a stuck/unreadable turn can't hang; stop if we walked into water.
        self._swarmFaceStart = self._swarmFaceStart or GetTime()
        local timedOut = (GetTime() - self._swarmFaceStart) > SWARM.FACE_TIMEOUT
        local swimming = AA.IsSwimming and AA.IsSwimming()

        -- SWIMMING => back OUT toward land, and NEVER let the cast proceed (it was
        -- the old `faced or timedOut or swimming -> aligned=true` that cast from
        -- the water). Step directly AWAY from the pool until on solid ground; the
        -- _canCastNow swim-gate also refuses the cast in the meantime. Reset the
        -- face timer so we only start counting once we are actually on land.
        if swimming then
            local bx, by = px - pool.x, py - pool.y      -- vector AWAY from the pool
            local bdist = (bx * bx + by * by) ^ 0.5
            if bdist > 0.1 then
                local nx = px + bx / bdist * (SWARM.NUDGE_DIST + 1)
                local ny = py + by / bdist * (SWARM.NUDGE_DIST + 1)
                if type(ClickToMove) == "function" then
                    pcall(ClickToMove, nx, ny, pz)
                elseif AA.Navigation then
                    pcall(function() AA.Navigation:MoveTo(nx, ny, pz, nil, nil, { groundOnly = true }) end)
                end
            end
            self._swarmFaceStopped = false
            self._swarmFaceStart = nil
            aligned = false
            return
        end

        if faced or timedOut then
            if not self._swarmFaceStopped then
                if AA.Navigation then pcall(function() AA.Navigation:Stop() end) end
                self._swarmFaceStopped = true
            end
            aligned = true
            return
        end

        -- On land, not facing yet. ROTATE IN PLACE first -- walking toward the pool
        -- to turn is what destroys the stand-off the shore solve just computed.
        local turned = self:_turnInPlace(goal)
        if turned and (GetTime() - self._swarmFaceStart) <= SWARM.TURN_IN_PLACE_GRACE then
            -- Give the turn a moment to land and be read back on a later tick. Do
            -- NOT translate in the meantime.
            if not self._swarmFaceStopped then
                if AA.Navigation then pcall(function() AA.Navigation:Stop() end) end
                self._swarmFaceStopped = true
            end
            aligned = false
            return
        end

        -- Rotate-in-place is unavailable or did not take within the grace: fall
        -- back to the walk-nudge, which rotates the body by stepping toward the
        -- pool. HARD FLOOR: never step inside CAST_RANGE_MIN - NUDGE_FLOOR_SLACK.
        -- Past that the nudge would be buying facing with the cast band, and a cast
        -- from inside the band overshoots the pool -- the exact failure the 13-19yd
        -- restore was for. Below the floor we cast on the facing we have; FACE_EPS
        -- and FACE_TIMEOUT still gate that, and a genuinely bad angle reads as a
        -- bobber-off-pool miss, which repositions us to a DIFFERENT shore spot.
        local dx, dy = pool.x - px, pool.y - py
        local dist = (dx * dx + dy * dy) ^ 0.5
        local floor = SWARM.CAST_RANGE_MIN - SWARM.NUDGE_FLOOR_SLACK
        if dist > 0.1 and (dist - SWARM.NUDGE_DIST) >= floor then
            local nx = px + dx / dist * SWARM.NUDGE_DIST
            local ny = py + dy / dist * SWARM.NUDGE_DIST
            if type(ClickToMove) == "function" then
                pcall(ClickToMove, nx, ny, pz)
            elseif AA.Navigation then
                pcall(function() AA.Navigation:MoveTo(nx, ny, pz, nil, nil, { groundOnly = true }) end)
            end
            self._swarmFaceStopped = false
            aligned = false
            return
        end

        -- At the floor with the body still off-bearing: stop, and let the
        -- FACE_TIMEOUT branch above release the cast rather than creep closer.
        if not self._swarmFaceStopped then
            if AA.Navigation then pcall(function() AA.Navigation:Stop() end) end
            self._swarmFaceStopped = true
        end
        aligned = false
    end)
    return aligned
end

-- Bounded per-swarm shore-spot cache write (mirrors object_manager.lua's
-- classification-cache growth guard: a long session claiming many distinct
-- swarms shouldn't accumulate the cache forever).
function Fishing:_cacheSpot(key, spot)
    -- Never index the cache with a nil key (Lua errors on t[nil]=v). The real
    -- flow always has a _swarmKey by here (set in _claimSwarm); this guards any
    -- caller that reaches solve without a claim.
    if key == nil then return spot end
    self._swarmSpotCache = self._swarmSpotCache or {}
    self._swarmSpotCacheN = (self._swarmSpotCacheN or 0) + 1
    if self._swarmSpotCacheN > 200 then
        wipe(self._swarmSpotCache)
        self._swarmSpotCacheN = 1
    end
    self._swarmSpotCache[key] = spot
    return spot
end

-- Light reachability check on an already-traced DRY point (from
-- AA_DryLandNear -- see systems/nav_api.lua): snap it onto the navmesh so
-- Navigation can actually path there. TraceLine already confirmed the point
-- is genuinely dry (terrain surfaces above any liquid there); this call is
-- ONLY a reachability confirmation, never the source of the point. If the
-- snap result drifts materially away from the traced point
-- (SWARM.SNAP_DRIFT_MAX) -- e.g. no navmesh coverage there, or the mesh
-- pulls it back toward/into water -- the point is rejected. If
-- AA.AANavClient is unavailable, the TraceLine result is trusted as-is (no
-- server round trip is required to fish).
function Fishing:_verifyDrySpot(spot, cb)
    if not AA.AANavClient then cb(spot); return end
    local mapId = AA.GetMapID() or 0
    local ok = pcall(function()
        AA.AANavClient:RequestSnap(mapId, spot.x, spot.y, SWARM.SNAP_SEARCH_RADIUS, function(resp)
            local r = resp and resp.results and resp.results[1]
            local px = r and r.pos and (r.pos.x or r.pos[1])
            local py = r and r.pos and (r.pos.y or r.pos[2])
            if not (px and py) then cb(spot); return end -- no snap info: trust the trace
            local dx, dy = px - spot.x, py - spot.y
            local drift = (dx * dx + dy * dy) ^ 0.5
            if drift > SWARM.SNAP_DRIFT_MAX then
                cb(nil) -- navmesh disagrees materially -- reject
            else
                cb(spot) -- keep the TRACED point (ground truth), just confirmed reachable
            end
        end)
    end)
    if not ok then cb(spot) end -- snap call itself failed: trust the trace
end

-- NO DRY SHORE IN RANGE -- APPROACH ANYWAY, do not skip.
--
-- This used to refuse: if no dry land sat inside cast range it logged "skipping
-- (open water)" and abandoned the pool, on the principle that we must never
-- swim out to one. That principle was written when cast range was believed to
-- be 14-24yd, where "no dry shore in range" really did mean the pool was far
-- out to sea.
--
-- Under the (wrong) 4-6yd band it meant something completely different and much
-- more common: almost NO pool has dry land within 5yd of its centre, because
-- pools sit in water, so keeping the skip turned that range change into "the
-- bot ignores nearly every pool".
--
-- With the band restored to 13-19yd (2026-09-12 -- see the CAST_RANGE history
-- in SWARM) the original 14-24 reasoning is close to valid again and dry land
-- inside the band is common. This fallback stays anyway, as a fallback: it is
-- cheap, it is bounded by the same band, and a pool genuinely out in open water
-- is still better approached to the band edge than skipped outright.
--
-- So: walk to a point APPROACH_DIST from the pool, on the bearing from the pool
-- back toward where we already are (the nearest approach, so we cross the least
-- water), and accept standing in the shallows. Deep water is still refused, but
-- by the RIGHT test -- AA.IsSwimming() at arrival, which already exists in
-- _travelToSwarmSpot and re-solves or blacklists. Being wet is fine; swimming
-- is not.
function Fishing:_solveOpenWater(sx, sy, sz, swarmKey, cb)
    local okP, px, py, pz = pcall(function() return AA.ObjectManager:GetPlayerPosition() end)
    if not (okP and px) then
        AA.Log:Debug("Fishing", "No player position solving '%s', skipping.", tostring(self._swarmName))
        cb(nil)
        return
    end

    local dx, dy = px - sx, py - sy
    local d = (dx * dx + dy * dy) ^ 0.5

    -- ALREADY IN THE BAND: fish from right here, no walk needed.
    --
    -- The LOWER BOUND IS BACK, and it is load-bearing now. It was removed on
    -- 2026-09-02 on the reasoning that "MIN only ever meant the innermost ring
    -- the dry-land search samples; it was never a minimum casting distance" --
    -- true under the 4/6 model, false under the corrected one. The bobber is
    -- thrown ~20yd, so standing INSIDE CAST_RANGE_MIN is not "extra safe", it
    -- is the overshoot case: the closer we stand, the further past the pool the
    -- bobber lands. Too close now falls through to the approach walk below,
    -- which backs us out along the same bearing to APPROACH_DIST.
    if d >= SWARM.CAST_RANGE_MIN and d <= SWARM.CAST_RANGE_MAX then
        cb(self:_cacheSpot(swarmKey, { x = px, y = py, z = pz or sz }))
        return
    end

    -- Standing exactly on the pool centre leaves no bearing to back out along.
    -- Pick an arbitrary one rather than dividing by zero.
    if d < 0.01 then
        dx, dy, d = 1, 0, 1
    end

    -- Aim for a point APPROACH_DIST out from the pool, straight back toward us.
    -- Works in BOTH directions: too far in walks us in, too close walks us out.
    local ux, uy = dx / d, dy / d
    local ax = sx + ux * SWARM.APPROACH_DIST
    local ay = sy + uy * SWARM.APPROACH_DIST
    local approach = { x = ax, y = ay, z = pz or sz }

    if not AA.AANavClient then
        cb(self:_cacheSpot(swarmKey, approach))
        return
    end

    -- Reachability only. Unlike the dry-land path we KEEP the snapped point
    -- rather than the computed one: there is no terrain trace behind this
    -- point, so the navmesh is the better authority on where we can actually
    -- stand. Reject if the snap pushes us outside the band in EITHER direction:
    -- too far is an out-of-range cast, and (since 2026-09-12) too near is an
    -- overshoot, because the bobber is thrown ~20yd regardless of how close we
    -- stand. A snap that lands us on the pool itself is not a usable spot.
    local mapId = AA.GetMapID() or 0
    local ok = pcall(function()
        AA.AANavClient:RequestSnap(mapId, ax, ay, SWARM.SNAP_SEARCH_RADIUS, function(resp)
            if not self._swarmObj then return end -- claim released while solving
            local r = resp and resp.results and resp.results[1]
            local nx = r and r.pos and (r.pos.x or r.pos[1])
            local ny = r and r.pos and (r.pos.y or r.pos[2])
            local nz = r and r.pos and (r.pos.z or r.pos[3])
            if not (nx and ny) then
                cb(self:_cacheSpot(swarmKey, approach))
                return
            end
            local ddx, ddy = nx - sx, ny - sy
            local snapped = (ddx * ddx + ddy * ddy) ^ 0.5
            if snapped > SWARM.CAST_RANGE_MAX or snapped < SWARM.CAST_RANGE_MIN then
                AA.Log:Debug("Fishing",
                    "'%s': nearest reachable point is %.1fyd from the pool (want %d-%dyd), skipping.",
                    tostring(self._swarmName), snapped, SWARM.CAST_RANGE_MIN, SWARM.CAST_RANGE_MAX)
                cb(nil)
                return
            end
            cb(self:_cacheSpot(swarmKey, { x = nx, y = ny, z = nz or approach.z }))
        end)
    end)
    if not ok then cb(self:_cacheSpot(swarmKey, approach)) end
end

-- Shore/landing solver: given the swarm's live position, find a genuinely DRY
-- shore spot within cast range. PRIMARY = AA_DryLandNear (systems/nav_api.lua)
-- -- a native TraceLine terrain-vs-liquid ring search, NOT a navmesh snap.
-- WoW navmeshes include water as walkable/swimmable, so a snap-primary
-- approach (the old bug) can return a point IN the pool and walk the bot
-- straight into the water. The navmesh snap (_verifyDrySpot) is used ONLY
-- AFTER the fact, as a light reachability check on the already-dry point. No
-- dry shore in the band => skip rather than swim (NOTE 2026-09-12: the comment
-- has long claimed this falls through to _solveOpenWater; it does not, and has
-- not -- the no-dry branch below returns cb(nil) directly, so _solveOpenWater
-- and APPROACH_DIST are currently unreached. Left as-is, flagged rather than
-- silently rewired.) Cached per
-- swarm (swarmKey) so a re-validate doesn't re-solve every tick. cb(spot)
-- with spot={x,y,z} or nil.
function Fishing:_solveLandingSpot(swarmObj, swarmKey, cb)
    self._swarmSpotCache = self._swarmSpotCache or {}
    local cached = self._swarmSpotCache[swarmKey]
    if cached then cb(cached); return end

    local sx, sy, sz = Host.ObjectPosition(swarmObj)
    if not sx then cb(nil); return end

    local okD, dry = pcall(AA.DryLandNear, sx, sy, sz, {
        min_dist = SWARM.CAST_RANGE_MIN,
        max_dist = SWARM.CAST_RANGE_MAX,
        prefer_dist = SWARM.THROW_DIST,   -- rank rings by closeness to the throw first
        rings = SWARM.SHORE_RINGS,
        dirs = SWARM.SHORE_RING_DIRS,
        z_tolerance = SWARM.SHORE_Z_TOLERANCE,
        -- rotate the search each reposition so a retry lands a DIFFERENT shore
        -- spot (set in _claimSwarm / bumped on each miss-reposition).
        angle_offset = self._swarmSolveAngle or 0,
    })
    if not okD then dry = nil end

    if not dry then
        -- No standable DRY land anywhere in the CAST_RANGE_MIN..MAX ring band ->
        -- this pool has no dry vantage to cast from, so we do NOT wade in.
        -- Skip it: the caller counts a shore-fail and blacklists after a few
        -- tries, moving to the next pool or falling back to still-fishing.
        AA.Log:Debug("Fishing", "No dry land %d-%dyd from swarm '%s', skipping (won't fish from water).",
            SWARM.CAST_RANGE_MIN, SWARM.CAST_RANGE_MAX, tostring(self._swarmName))
        cb(nil)
        return
    end

    self:_verifyDrySpot(dry, function(verified)
        if not self._swarmObj then return end -- claim released while solving
        if verified then
            -- Say where we are going and how wet it is, so a "it walked me into
            -- deep water" report can be traced to the spot that was chosen.
            AA.Log:Debug("Fishing", "Shore spot for '%s': water %.2fyd deep (stand limit %.2fyd).",
                tostring(self._swarmName), tonumber(dry.depth) or 0, tonumber(dry.wadeMax) or -1)
            cb(self:_cacheSpot(swarmKey, { x = verified.x, y = verified.y, z = verified.z }))
        else
            -- The traced point was dry but the navmesh disagrees by more than
            -- SNAP_DRIFT_MAX, i.e. we cannot actually path there. Same outcome
            -- as no dry land at all: skip, let the caller count a shore-fail.
            AA.Log:Debug("Fishing", "No reachable dry land %d-%dyd from swarm '%s', skipping (won't fish from water).",
                SWARM.CAST_RANGE_MIN, SWARM.CAST_RANGE_MAX, tostring(self._swarmName))
            cb(nil)
        end
    end)
end

-- Fallback when no swarm is claimed and none is in range: walk configured
-- waypoints looking for pools (fishing.swarm_patrol_points). Returns false
-- while en route (don't cast while walking) AND when patrol isn't usable
-- (no points configured) -- pool fishing never still-fishes (owner 2026-09-14).
-- The patrol's points. A RECORDED ROUTE (fishing.swarm_patrol_route, a key from
-- AA.Routes -- the Route Recorder plugin writes them) wins over the legacy raw
-- swarm_patrol_points array. Loaded once per selected key, not per tick.
function Fishing:_patrolPoints()
    local key = cfg("swarm_patrol_route")
    if type(key) == "string" and key ~= "" and AA.Routes then
        if self._patrolRouteKey ~= key then
            self._patrolRouteKey = key
            self._patrolRoutePts = AA.Routes:Points(key)
            self._swarmPatrolIndex = nil     -- a new route starts at its nearest point
            if not self._patrolRoutePts then
                AA.Log:Warn("Fishing", "Patrol route '%s' could not be read.", tostring(key))
            else
                AA.Log:Info("Fishing", "Patrol route '%s': %d points.", tostring(key), #self._patrolRoutePts)
            end
        end
        if self._patrolRoutePts and #self._patrolRoutePts > 0 then return self._patrolRoutePts end
    end
    return cfg("swarm_patrol_points")
end

function Fishing:_patrolTick(elapsed)
    local points = self:_patrolPoints()
    if type(points) ~= "table" or #points == 0 then
        if not self._swarmPatrolWarned then
            self._swarmPatrolWarned = true
            AA.Log:Warn("Fishing", "Patrol is on but no patrol route is selected, waiting for a pool (pool fishing never casts into open water).")
        end
        self._patrolFlying = false          -- not patrolling: claim no flight
        return false
    end
    self._swarmPatrolWarned = false
    if not self._swarmPatrolIndex then
        -- Start at the point nearest the player, not always point 1.
        local px0, py0 = AA.ObjectManager:GetPlayerPosition()
        local best, bestD = 1, nil
        if px0 then
            for i, q in ipairs(points) do
                if q.x and q.y then
                    local d = (q.x - px0) ^ 2 + (q.y - py0) ^ 2
                    if not bestD or d < bestD then best, bestD = i, d end
                end
            end
        end
        self._swarmPatrolIndex = best
    end
    local pt = points[self._swarmPatrolIndex]
    if not (pt and pt.x and pt.y and pt.z) then
        self._swarmPatrolIndex = 1
        return false
    end

    local px, py = AA.ObjectManager:GetPlayerPosition()
    if not px then return false end
    local dx, dy = px - pt.x, py - pt.y
    if ((dx * dx + dy * dy) ^ 0.5) <= SWARM.ARRIVE_DIST then
        self._swarmPatrolIndex = (self._swarmPatrolIndex % #points) + 1
        self._patrolFlying = false          -- arrived: this leg is no longer ours
        return false
    end

    -- Issue the move ONCE per patrol point (re-issued only while navigation is
    -- idle) -- the same every-tick MoveTo flood that stranded the swarm travel
    -- on its mount (see ISSUE THE MOVE ONCE in _swarmDrive).
    local now = GetTime()
    local key = string.format("patrol:%d:%.1f,%.1f", self._swarmPatrolIndex, pt.x, pt.y)
    local navOn = AA.Navigation and AA.Navigation:IsNavigating()
    if self._patrolMoveKey == key and (navOn or (now - (self._patrolMoveAt or 0)) < SWARM.MOVE_REISSUE_SECS) then
        return false
    end
    self._patrolMoveKey, self._patrolMoveAt = key, now
    local flyDist = tonumber(cfg("swarm_fly_dist")) or 60
    local far = ((dx * dx + dy * dy) ^ 0.5) > flyDist
    local useFlight = cfg("swarm_use_flight") and AA.Flight and far
    -- MARK OUR OWN FLIGHT, exactly as _swarmDrive does for swarm travel.
    -- Without this the watcher gate at the bottom of this file reads the
    -- patrol's own take-off as somebody else's flight and stops fishing two
    -- seconds in, every time -- see _ourFlight().
    self._patrolFlying = useFlight and true or false
    local opts = useFlight and { gather = true } or { groundOnly = true }
    AA.Navigation:MoveTo(pt.x, pt.y, pt.z, nil, nil, opts)
    return false
end

-- Main swarm state driver, called once per Fishing:update() tick while swarm
-- mode is enabled. Returns true ONLY when a pool is claimed and we are arrived
-- and facing it; false otherwise (traveling / solving / patrolling / no pool /
-- on a break).
--
-- OWNER 2026-09-14: "if swarm fishing / pool fishing is enabled, then we should
-- ONLY cast into pools". Every path here used to return true -- meaning
-- "still-fish right here" -- when no pool was claimed (no pool in range, patrol
-- unusable, a swarm break), so the bot cast into whatever water it was facing
-- the moment it found some. Those paths now hold the cast and wait.
function Fishing:_swarmDrive(elapsed)
    local now = GetTime()

    -- Swarm breaks: periodically pause hunting so pools can respawn,
    -- falling back to still-fishing wherever we are meanwhile.
    if cfg("swarm_break") then
        if self._swarmBreakUntil and now < self._swarmBreakUntil then
            return false   -- on a break: rest, do not cast into open water
        elseif self._swarmBreakUntil then
            self._swarmBreakUntil = nil
            AA.Log:Info("Fishing", "Swarm break over, resuming swarm hunt.")
        end
        if not self._swarmNextBreakAt then
            self._swarmNextBreakAt = now + (tonumber(cfg("swarm_break_interval")) or 900)
        elseif now >= self._swarmNextBreakAt then
            local dur = tonumber(cfg("swarm_break_duration")) or 180
            self._swarmBreakUntil = now + dur
            self._swarmNextBreakAt = now + (tonumber(cfg("swarm_break_interval")) or 900)
            AA.Log:Info("Fishing", "Swarm break starting (%ds), not casting until it ends.", dur)
            self:_abandonSwarm(nil)
            return false
        end
    else
        self._swarmBreakUntil = nil
        self._swarmNextBreakAt = nil
    end

    -- Validate the current claim (expiry / despawn / ninja).
    if self._swarmObj then
        local claimPosOk = false
        pcall(function() claimPosOk = type((Host.ObjectPosition(self._swarmObj))) == "number" end)
        if not Host.ObjectExists(self._swarmObj) or not claimPosOk or self:_claimLeftObjectManager() then
            AA.Log:Debug("Fishing", "Swarm '%s' despawned, releasing.", tostring(self._swarmName))
            self:_abandonSwarm(SWARM.DESPAWN_REQUEUE_TTL)
        else
            local ttl = tonumber(cfg("swarm_ttl")) or 150
            if (now - (self._swarmClaimedAt or now)) > ttl then
                AA.Log:Debug("Fishing", "Swarm '%s' expired (ttl), blacklisting.", tostring(self._swarmName))
                self:_abandonSwarm(ttl)
            else
                local who, dist = self:_swarmNinjaNearby()
                if who then
                    local ninjaTtl = tonumber(cfg("swarm_ninja_blacklist_ttl")) or 45
                    AA.Log:Info("Fishing", "Player '%s' has stayed %.0fyd from swarm '%s' for %ss, ceding it for %ss.",
                        tostring(who), dist or -1, tostring(self._swarmName),
                        tostring(tonumber(cfg("swarm_ninja_dwell")) or 8), tostring(ninjaTtl))
                    self:_abandonSwarm(ninjaTtl)
                end
            end
        end
    end

    -- Acquire a swarm if we don't have one (throttled scan).
    if not self._swarmObj then
        self._swarmScanCooldown = (self._swarmScanCooldown or 0) - (elapsed or 0)
        if self._swarmScanCooldown <= 0 then
            self._swarmScanCooldown = SWARM.SCAN_INTERVAL
            local obj = self:_scanForSwarm()
            if obj then
                self:_claimSwarm(obj)
            else
                self:_logNearbyObjectsForDiscovery()
            end
        end
    end

    if not self._swarmObj then
        if cfg("swarm_patrol") then
            return self:_patrolTick(elapsed)
        end
        -- No pool, no patrol: WAIT for one. Never still-fish (owner 2026-09-14).
        local tn = GetTime()
        if not self._noPoolLogAt or tn - self._noPoolLogAt > 15 then
            self._noPoolLogAt = tn
            local sk = self._swarmSkippedBlacklisted or 0
            if sk > 0 then
                AA.Log:Info("Fishing", "Pool fishing: %d pool(s) in range are on a temporary skip (unreachable/despawned/ceded). Waiting, not casting.", sk)
            else
                AA.Log:Info("Fishing", "Pool fishing: no enabled pool in range. Waiting, not casting.")
            end
        end
        return false
    end

    -- Resolve the shore/landing spot (async on first claim, cached after).
    if not self._swarmSpot then
        if not self._swarmSpotPending then
            self._swarmSpotPending = true
            local key = self._swarmKey
            self:_solveLandingSpot(self._swarmObj, key, function(spot)
                if self._swarmKey ~= key then return end -- claim changed while solving
                self._swarmSpotPending = false
                if spot then
                    self._swarmSpot = spot
                    self._swarmTravelState = "traveling"
                else
                    self._swarmShoreFails = (self._swarmShoreFails or 0) + 1
                    AA.Log:Warn("Fishing", "No walkable shore found near swarm '%s' (%d/%d).",
                        tostring(self._swarmName), self._swarmShoreFails, SWARM.UNREACHABLE_STRIKES)
                    if self._swarmShoreFails >= SWARM.UNREACHABLE_STRIKES then
                        self:_abandonSwarm(SWARM.UNREACHABLE_TTL)
                    end
                end
            end)
        end
        return false
    end

    -- Travel to the spot (live-position authoritative -- see the "interaction
    -- uses live position" convention elsewhere in this engine, not a one-shot
    -- callback timing dependency).
    local px, py = AA.ObjectManager:GetPlayerPosition()
    if not px then return false end
    local dx, dy = px - self._swarmSpot.x, py - self._swarmSpot.y
    local hDist = (dx * dx + dy * dy) ^ 0.5

    if hDist > SWARM.ARRIVE_DIST then
        self._swarmTravelState = "traveling"

        -- PROGRESS WATCHDOG. MoveTo's arrived=false callback does not fire for a
        -- route that engages but never advances (blocked flight take-off, no
        -- ground route down to the water, an off-mesh spot) -- measured
        -- 2026-09-01: nav.IsNavigating stayed true with the character frozen
        -- 121yd out. Without this the swarm sits in "traveling" forever. If we
        -- get no closer for TRAVEL_STALL_SECS, treat the spot as unreachable and
        -- blacklist it so the next scan tries a different pool (or falls back to
        -- still-fishing), exactly like a shore-solve failure.
        local tnow = GetTime()
        if not self._swarmTravelBest or hDist < self._swarmTravelBest - 2 then
            self._swarmTravelBest = hDist
            self._swarmTravelProgressAt = tnow
        elseif (tnow - (self._swarmTravelProgressAt or tnow)) > SWARM.TRAVEL_STALL_SECS
            and hDist <= SWARM.ARRIVE_ACCEPT_ON_STALL and not (AA.IsSwimming and AA.IsSwimming()) then
            -- Stuck a few yards short (route ends at the water's edge): this IS
            -- the spot. Stand here; the range gate and the landing check decide
            -- whether the cast is good, not a 15 s timer.
            AA.Log:Debug("Fishing", "Swarm '%s': route ended %.1fyd short of the shore spot, fishing from here.",
                tostring(self._swarmName), hDist)
            self._swarmSpot = { x = px, y = py, z = self._swarmSpot.z }
            if self._swarmKey and self._swarmSpotCache then self._swarmSpotCache[self._swarmKey] = self._swarmSpot end
            self._swarmTravelBest, self._swarmTravelProgressAt = nil, nil
            if AA.Navigation and AA.Navigation:IsNavigating() then AA.Navigation:Stop() end
            return false
        elseif (tnow - (self._swarmTravelProgressAt or tnow)) > SWARM.TRAVEL_STALL_SECS then
            AA.Log:Warn("Fishing", "Travel to swarm '%s' stalled (%.0fyd, no progress %ds). Unreachable, skipping.",
                tostring(self._swarmName), hDist, SWARM.TRAVEL_STALL_SECS)
            self:_abandonSwarm(SWARM.UNREACHABLE_TTL)
            return false
        end

        -- ISSUE THE MOVE ONCE, NOT EVERY TICK (measured 2026-09-14). This ran
        -- MoveTo on every update. Navigation coalesces a same-spot re-issue only
        -- inside a 0.3s window, so every ~0.3s it started a NEW leg and bumped
        -- its generation -- and a flight leg's mount summon is async, so its
        -- callback was always stale by the time the mount finished. Log: 45x
        -- "gather flight ... dist=160" in 15s, mounted, never took off, then
        -- "stalled (160yd)" blacklisted the pool for 180s -- which is why the
        -- next scan said "no enabled pool" with Sunwell Swarm at 171yd. Now:
        -- issue when the spot changes or navigation is idle (throttled to
        -- MOVE_REISSUE_SECS); an active leg is left alone and the progress
        -- watchdog above decides if it is stuck.
        local spotKey = string.format("%.1f,%.1f", self._swarmSpot.x, self._swarmSpot.y)
        local navOn = AA.Navigation and AA.Navigation:IsNavigating()
        if self._swarmMoveKey == spotKey
            and (navOn or (tnow - (self._swarmMoveAt or 0)) < SWARM.MOVE_REISSUE_SECS) then
            return false
        end
        self._swarmMoveKey, self._swarmMoveAt = spotKey, tnow
        local flyDist = tonumber(cfg("swarm_fly_dist")) or 60
        local useFlight = cfg("swarm_use_flight") and AA.Flight and hDist > flyDist
        self._swarmFlying = useFlight and true or false
        local opts = useFlight and { gather = true } or { groundOnly = true }
        AA.Navigation:MoveTo(self._swarmSpot.x, self._swarmSpot.y, self._swarmSpot.z, function(arrived)
            if arrived == false then
                self._swarmShoreFails = (self._swarmShoreFails or 0) + 1
                if self._swarmShoreFails >= SWARM.UNREACHABLE_STRIKES then
                    self:_abandonSwarm(SWARM.UNREACHABLE_TTL)
                end
            end
        end, nil, opts)
        return false
    end

    -- Arrived.
    self._swarmFlying = false
    if self._swarmTravelState ~= "arrived" then
        -- "deepstep" = we are mid-step onto the spot (see STOPPED SHORT below);
        -- stopping movement here would cancel that very step.
        local stepping = self._swarmTravelState == "deepstep"
        self._swarmTravelState = "arrived"
        if not stepping then self:_ensureStationary() end
        self._swarmFaceStart = nil       -- restart the face-the-body timer at each arrival
        self._swarmFaceStopped = false

        -- Backstop: the shore-solve above should never land us in the water,
        -- but confirm it -- a stale cached spot from before this fix, current
        -- drift, or a navmesh/liquid edge case could still put us in the
        -- drink. If we're swimming here, the spot was bad: drop the cached
        -- spot and claim so the next tick re-solves (or blacklists) instead
        -- of sitting there fishing while submerged.
        -- A second, EARLIER test than IsSwimming: the water depth where we
        -- actually stopped. Arrival is accepted a couple of yards short or long of
        -- the solved point, which can be deeper than the point itself; swimming
        -- starts ~0.65-0.72 x character height (measured 2026-09-14, nav_api.lua
        -- wadeMax), so a spot just past the limit is caught here BEFORE we sink.
        local tooDeep, depth, limit = false, nil, nil
        if AA.WaterDepthAt and AA.WadeDepthMax then
            pcall(function()
                local qx, qy, qz = Host.ObjectPosition("player")
                depth = AA.WaterDepthAt(qx, qy, qz)
                limit = AA.WadeDepthMax()
                tooDeep = type(depth) == "number" and type(limit) == "number" and depth > limit
            end)
        end
        -- STOPPED SHORT IN DEEP WATER, NOT A BAD SPOT (measured 2026-09-14). Arrival
        -- counts anywhere within ARRIVE_DIST (3yd) of the spot, so coming in FROM the
        -- water side we stop in the deeper water before it: the log showed a spot
        -- solved at 0.67yd and the character stopping in 1.46 / 1.42yd, then
        -- re-solving the SAME spot forever. So while we are still more than
        -- DEEP_ONSPOT_DIST from the spot, walk ONTO it (ClickToMove, the same
        -- short-step primitive _faceSwarm's swim back-out uses -- this is a
        -- <=3yd step to an already-routed point, not pathfinding), throttled, a few
        -- tries; re-solve only when we are standing on the spot and it is still deep.
        if tooDeep and not AA.IsSwimming() then
            local sp = self._swarmSpot
            local onSpot = true
            if sp then
                local ox, oy = px - sp.x, py - sp.y
                onSpot = ((ox * ox + oy * oy) ^ 0.5) <= SWARM.DEEP_ONSPOT_DIST
            end
            self._swarmDeepSteps = self._swarmDeepSteps or 0
            if not onSpot and self._swarmDeepSteps < SWARM.DEEP_STEP_TRIES
                and type(ClickToMove) == "function" then
                local tn = GetTime()
                if tn - (self._swarmDeepStepAt or 0) >= SWARM.DEEP_STEP_INTERVAL then
                    self._swarmDeepStepAt = tn
                    self._swarmDeepSteps = self._swarmDeepSteps + 1
                    AA.Log:Debug("Fishing", "Stopped short in %.2fyd of water (limit %.2fyd), stepping onto the shore spot (%d/%d).",
                        depth, limit, self._swarmDeepSteps, SWARM.DEEP_STEP_TRIES)
                    pcall(ClickToMove, sp.x, sp.y, sp.z)
                end
                self._swarmTravelState = "deepstep"    -- re-evaluate arrival next tick, without stopping
                return false
            end
        end
        if AA.IsSwimming() or tooDeep then
            self._swarmDeepSteps, self._swarmDeepStepAt = nil, nil
            if tooDeep then
                AA.Log:Warn("Fishing", "Stopped in %.2fyd of water at swarm '%s' (stand limit %.2fyd), re-solving a shallower spot.",
                    depth, tostring(self._swarmName), limit)
                -- Rotate the ring search so the re-solve does not hand back the
                -- same point (same trick the miss-reposition uses).
                self._swarmSolveAngle = (self._swarmSolveAngle or 0) + math.pi / 3
            else
                AA.Log:Warn("Fishing", "Landed in water at swarm '%s' shore spot, re-solving.", tostring(self._swarmName))
            end
            if self._swarmKey and self._swarmSpotCache then
                self._swarmSpotCache[self._swarmKey] = nil
            end
            self._swarmSpot = nil
            self._swarmTravelState = "traveling"
            self._swarmShoreFails = (self._swarmShoreFails or 0) + 1
            if self._swarmShoreFails >= SWARM.UNREACHABLE_STRIKES then
                self:_abandonSwarm(SWARM.UNREACHABLE_TTL)
            end
            return false
        end

        AA.Log:Debug("Fishing", "At shore spot for swarm '%s'.", tostring(self._swarmName))
        self._swarmDeepSteps, self._swarmDeepStepAt = nil, nil
    end

    -- Gate the cast on facing the pool: return true (ready to cast) ONLY once the
    -- turn has finished, else false so update() holds the cast this tick. Casting
    -- mid-turn is what sent the bobber off to the side.
    return self:_faceSwarm(elapsed)
end

-- ============================================================
-- UI_ERROR_MESSAGE listener: react immediately to SPELL_FAILED_NOT_FISHABLE /
-- SPELL_FAILED_TOO_SHALLOW instead of waiting out the whole cast deadline.
-- Matches against the localized global strings Blizzard's own FrameXML uses
-- for these errors when present, with a locale-agnostic text fallback.
-- ============================================================

local function _isUnfishableMessage(msg)
    if not msg then return false end
    local okG, isG = pcall(function()
        return (SPELL_FAILED_NOT_FISHABLE and msg == SPELL_FAILED_NOT_FISHABLE)
            or (SPELL_FAILED_TOO_SHALLOW and msg == SPELL_FAILED_TOO_SHALLOW)
    end)
    if okG and isG then return true end
    local okL, low = pcall(function() return tostring(msg):lower() end)
    if not okL then return false end
    return low:find("too shallow", 1, true) ~= nil
        or low:find("not fishable", 1, true) ~= nil
        or low:find("can't fish", 1, true) ~= nil
        or low:find("cannot fish", 1, true) ~= nil
end

-- React to a rejected fishing spot: drop what we were doing here (bobber
-- tracking, in-flight cast state) and blacklist the spot/swarm so the next
-- attempt goes elsewhere instead of repeating the same failure.
function Fishing:_onUnfishableSpot()
    AA.Log:Warn("Fishing", "Spot rejected (not fishable / too shallow).")
    self._bobber = nil
    self._restingAnim = nil
    self._castInFlight = false
    self._biteDeadline = nil
    if AA.FishingRare and AA.FishingRare:Active() then
        -- Rare-drop mode: turn to the next water bearing (or mark the spot bad).
        pcall(function() AA.FishingRare:OnUnfishable() end)
    elseif self._swarmObj then
        self:_abandonSwarm(SWARM.UNREACHABLE_TTL)
    elseif AA.ObjectManager then
        local px, py, pz = AA.ObjectManager:GetPlayerPosition()
        if px then blAddArea(px, py, pz, 8, SWARM.UNREACHABLE_TTL) end
    end
    self._nextCastTime = GetTime() + self:_getRecastDelay()
end

local errorWatch = Host.CreateEventFrame("Frame")
pcall(function() errorWatch:RegisterEvent("UI_ERROR_MESSAGE") end)
errorWatch:SetScript("OnEvent", function(_, _, _errType, message)
    if not Fishing._active then return end
    local ok, bad = pcall(_isUnfishableMessage, message)
    if ok and bad then
        pcall(function() Fishing:_onUnfishableSpot() end)
    end
end)

-- ============================================================
-- POOL OVERLAY (toggle: pool_draws). Draws a ground ring + the fish icon + the
-- pool name and live distance over every matched pool in range, via AA.VectorDraw
-- -- a retained world-draw layer that self-paints each frame and, unlike the
-- engine DrawLib, needs no rotation loaded (fishing is not a rotation). Rebuilt
-- on a throttle from the watcher; the layer is Cleared when off / fishing stops.
-- ============================================================
local POOL_DRAW_LAYER = "fishing_pools"
local POOL_ICON = "Interface\\Icons\\Professions_Tracking_Fish_Special"

function Fishing:_drawPools()
    local lib = AA.VectorDraw
    if not (lib and lib.Available and lib:Available()) then return end
    if not cfg("pool_draws") then
        if self._poolDrawOn then pcall(function() lib:Clear(POOL_DRAW_LAYER) end); self._poolDrawOn = false end
        return
    end
    local OM = AA.ObjectManager
    if not (OM and OM.gameobjects) then return end
    -- NOT `local px, py = OM.GetPlayerPosition and OM:GetPlayerPosition()`.
    -- An `and` expression yields ONE value, so py was always nil however well
    -- the read went, and the distance label below silently read "0 yd" for
    -- every pool. Same truncation that left arena movement dead for weeks;
    -- see the scar note in arena_nav.lua.
    local px, py
    if OM.GetPlayerPosition then px, py = OM:GetPlayerPosition() end
    pcall(function() lib:Begin(POOL_DRAW_LAYER) end)
    self._poolDrawOn = true
    for _, e in ipairs(OM.gameobjects) do
        local p = objPtr(e)
        local matched = false
        pcall(function() matched = self:_isSwarmMatch(p) end)
        if matched then
            local x, y, z
            pcall(function() x, y, z = Host.ObjectPosition(p) end)
            if x then
                local nm = objName(e) or "Pool"
                local d = (px and py) and (((px - x) ^ 2 + (py - y) ^ 2) ^ 0.5) or 0
                -- THE RING IS THE CHECK. It was a hardcoded 3.0 -- a cosmetic circle
                -- that read like a measurement. It now renders the SAME tolerance
                -- _checkSwarmCastLanding enforces (pool radius + edge slack, or the
                -- flat fallback), so if the bobber lands inside the ring on screen
                -- it passes, and if it lands outside you are watching the miss that
                -- triggers the reposition. Fallback rings draw dimmer, so a ring
                -- built from a guess is visibly not a ring built from a read.
                local tol, measured = self:_castTolerance(p)
                local ra, rb = 0.22, 0.90
                if not measured then ra, rb = 0.10, 0.45 end
                pcall(function()
                    -- cyan ground ring at the enforced tolerance, fish icon above it,
                    -- label under the icon
                    lib:Circle(POOL_DRAW_LAYER, x, y, z, tol, 0.20, 0.70, 1.0, ra, rb)
                    -- === THE ICON SIZE IS A PIXEL WIDTH, NOT A WORLD RADIUS ===
                    --
                    -- It was 1.3, read as "1.3 yards" by analogy with the Circle
                    -- above. VectorDraw:Icon's size is NOT a world radius --
                    -- vector_draw.lua:222-226 and aa/systems/navigation.lua's
                    -- Draw.icon ("PINNED TO VectorDraw UNTIL THE UNITS AGREE")
                    -- both state it independently as a drawlib PIXEL width, and it
                    -- defaults to 32. drawlib then scales by width/distance
                    -- (drawlib.lua Texture: scale = width / distance-to-camera,
                    -- SetSize(max(1, width * scale))), so on-screen pixels come
                    -- out as size^2 / distance: 1.3 gives 1.69/20 = 0.08 px at
                    -- 20 yd, clamped up to a single pixel. The fish icon this
                    -- overlay promises has been one pixel on every pool since it
                    -- shipped.
                    --
                    -- 34 because that is the ONE value known to read correctly
                    -- at range on a live client: the gatherer ESP passes it
                    -- (gatherer/script.lua, Draw.icon(ip, icon, 34, 1)) at the
                    -- same z + 3.2 offset, and navigation.lua pins Draw.icon to
                    -- this same VectorDraw backend precisely to keep it. Picking
                    -- the verified number costs no new arithmetic claim.
                    --
                    -- CITED BY FUNCTION, NOT LINE RANGE. This block read
                    -- "navigation.lua:341-345" for the pixel-width statement; that
                    -- range is Draw.marker's closure comment, and the statement
                    -- lives in Draw.icon under its "PINNED TO VectorDraw UNTIL THE
                    -- UNITS AGREE" banner. The range had drifted while another lane
                    -- edited navigation.lua in the same pass, which is what a line
                    -- citation into a file someone else is editing always does.
                    -- Final review, 2026-09-26.
                    lib:Icon(POOL_DRAW_LAYER, POOL_ICON, x, y, (z or 0) + 3.2, 34, 1.0)
                    lib:Text(POOL_DRAW_LAYER, string.format("%s  %.0f yd", tostring(nm), d),
                        x, y, (z or 0) + 1.7, 1, 1, 1, 1)
                end)
            end
        end
    end
    pcall(function() lib:Finish(POOL_DRAW_LAYER) end)
end

function Fishing:_clearPoolDraws()
    if self._poolDrawOn and AA.VectorDraw then
        pcall(function() AA.VectorDraw:Clear(POOL_DRAW_LAYER) end)
        self._poolDrawOn = false
    end
end

-- ============================================================
-- Watcher frame: start/stop fishing based on the gate, run the
-- loop while active. Always-on, but cheap when idle.
-- ============================================================

-- Is the CURRENT flight one WE started?
--
-- The watcher below must pause fishing for an UNRELATED flight (the bot
-- traveling somewhere else) but never for its own travel -- doing so stops and
-- lands the very flight it just took off on.
--
-- This used to read Fishing._swarmFlying directly, which covered swarm travel
-- and nothing else. The PATROL flies too (_patrolTick -> MoveTo{gather=true}),
-- so a patrolling bot tripped the gate: measured 2026-09-20, every Stop() fired
-- with flightMode=true swarmFlying=false, on a 2s cycle -- take off, get
-- stopped, fall, restart, forever, never reaching a single route point.
--
-- Both travel paths now set their own flag and clear it on arrival, so this
-- stays a narrow "ours" test rather than a blanket exemption.
function Fishing:_ourFlight()
    if AA.FishingRare and AA.FishingRare:Active() and AA.FishingRare:OwnsFlight() then
        return true   -- a rare-drop leg, or AA.Interact walking us to its mailbox/vendor
    end
    return (self._swarmFlying or self._patrolFlying) and true or false
end

-- === WHO OWNS FISHING ON THIS CLIENT? ===================================
--
-- Owner: "we just use the same script, build differnt logic ... and show
-- differnt logic depending on the flavour we are on".
--
-- One script, one panel, two implementations. This file is RETAIL's: pools,
-- swarms, patrol routes, flight, fished-up chests. Classic gets
-- aa/systems/fishing_classic.lua, which is stand-still only.
--
-- Published on AA so the classic module and the panel ask the same question
-- exactly once, rather than each keeping its own list of flavour names.
function AA.IsClassicFlavour()
    local F = AA.Flavour
    local ok, f = pcall(function() return F and F.Get and F:Get() end)
    if not ok or type(f) ~= "string" then return false end
    return f ~= "retail"
end

local watcher = CreateFrame("Frame")
watcher:SetScript("OnUpdate", function(_, elapsed)
    -- STAND DOWN ON CLASSIC. Both watchers are frames that tick regardless of
    -- who is "in charge", so without this the retail state machine would run
    -- alongside the classic one -- two things casting, two things claiming the
    -- same bobber.
    if AA.IsClassicFlavour() then return end
    -- Pause on any UNRELATED flight (e.g. the bot traveling elsewhere), but
    -- NOT on flight we ourselves started to reach a swarm (self._swarmFlying)
    -- -- otherwise this gate would Stop() (and land) our own swarm-mode flight
    -- the instant it begins.
    local navFlying = AA.Navigation and AA.Navigation._flightMode
    local shouldRun = AA.running == true
        and not AA.paused
        and Fishing:_isActiveScript()
        and (not navFlying or Fishing:_ourFlight())

    if shouldRun and not Fishing._active then
        Fishing:Start()
    elseif not shouldRun and Fishing._active then
        Fishing:Stop()
    end

    if Fishing._active then
        local ok, err = pcall(Fishing.update, Fishing, elapsed)
        if not ok then
            AA.Log:Error("Fishing", "Tick error: %s", tostring(err))
        end
        -- Pool overlay, throttled (~10 Hz -- VectorDraw retains + replays between
        -- rebuilds, so this rate is plenty and keeps the per-frame cost off).
        Fishing._poolDrawAt = (Fishing._poolDrawAt or 0) - (elapsed or 0)
        if Fishing._poolDrawAt <= 0 then
            Fishing._poolDrawAt = 0.1
            pcall(function() Fishing:_drawPools() end)
        end
    else
        Fishing:_clearPoolDraws()
    end
end)

AA.Fishing = Fishing

-- File-local helpers aa/systems/fishing_rare.lua needs. Exposed rather than
-- copied: two "how full are the bags" definitions is how they drift.
Fishing._stopCast = stopFishingCast
Fishing._freeSlots = bagFreeSlots

-- ============================================================
-- GUI nav item: OWNED BY THE SCRIPT, NOT BY THIS SYSTEM.
--
-- aa/scripts/fishing/script.lua:65-80 registers and unregisters the Fishing
-- panel from its own OnLoad/OnUnload, and aa/scripts/fishing/panel.lua:266-267
-- publishes both AA.FishingPanel and AA._FishingPanel. That is the whole
-- mechanism; this file needs no part in it.
--
-- A DUPLICATE OF IT USED TO LIVE HERE, ported from V1, AND IT HID THE TAB WHILE
-- FISHING WAS STILL RUNNING. It listened for SCRIPT_LOADED and unregistered the
-- panel in the `else` branch -- but SCRIPT_LOADED fires for PLUGINS too
-- (script_manager.lua:804 is outside the isPlug branch), and plugins load
-- ADDITIVELY. So loading M+ Danger, M+ Route or the Rotation Test Bench while
-- fishing took the Fishing tab off screen with the script still fishing.
-- SCRIPT_UNLOADED had the mirror-image bug: unloading any plugin hid the tab.
--
-- Its panel fallback was dead too -- it required
-- "/scripts/autoazeroth/gui/panels/fishing.lua", a V1 path (autoazeroth, not
-- autoazerothV2; gui/panels/ does not exist here), swallowed by pcall.
-- ============================================================
