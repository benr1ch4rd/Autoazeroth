-- aa/systems/object_manager.lua
-- V2's object manager: a READER over the engine's object lists, not a second scanner.
--
-- === WHY THIS IS A REBUILD AND NOT A PORT ================================
--
-- V1 scanned the world itself and bucketed the results into enemies /
-- friendlies / players / gameobjects / lootable. That model had one structural
-- hole, recorded in V1's own roadmap: `ObjectManager.enemies` is **NPC-only by
-- design**, so enemy PLAYERS scanned into a separate list with no hostility
-- classification, and targeting/threat/combat were blind to them. The whole
-- arena stack then had to be built on a parallel roster (AA.PvPRoster /
-- AA.ArenaState) to work around it.
--
-- The engine does not have that hole. Its object manager already maintains 17
-- lazily-built lists (utils/objects.lua:534), and the split is PvP-shaped:
--
--   enemies  allEnemies  friends  group  fullGroup  players  units  pets
--   enemyPets  friendlyPets  totems  friendlyTotems  areaTriggers  missiles
--   wwClones  dead  objects
--
-- Totems and areaTriggers are the ones V1 never had and PvP most wants (totem
-- stomping; standing out of a ground effect), and `missiles` is incoming
-- projectiles. So V2 reads THEIRS. Per the standing rule: where the engine and AA do
-- the same thing, the engine's version wins.
--
-- === HOW THE LISTS RESOLVE ===============================================
--
-- They are lazy. `AA.Engine.enemies` is not a field -- it hits the metatable
-- (dep/dependencies.lua:941), which routes to keyHandlers.enemies ->
-- loadUnits("enemies") -> AA.internal.enemies, cached for the frame. So
-- READING a bucket is what builds it, and reading one we do not need costs
-- nothing. Every access here is therefore behind a pcall and done on demand.
--
-- === NO SetFocus ==========================================================
--
-- V1's objects panel called SetFocus(obj) per object per refresh and then read
-- UnitLevel("focus"), UnitClassification("focus")... at 2Hz. That is the
-- SetFocus taint path the engine docs warn about, and it made the panel a
-- detection surface. The engine's objects expose .name .distance .level .hp .id
-- .position() directly off the object metatable, so this reads them straight
-- and never touches focus. That is the single biggest improvement here.
local Host, AA = ...

local OM = {
    name = "ObjectManager",
    _warned = false,
    _resolvedThisPass = 0,
}

-- Map each engine list key on the left to the public AA name on the right.
--
-- friendlies/gameobjects are V1's names, kept so the ported panels and any V1
-- muscle memory keep working. The rest are new capability V1 never had.
local BUCKETS = {
    enemies        = "enemies",        -- hostile units INCLUDING players
    allEnemies     = "allEnemies",     -- + out of combat / unattackable
    friends        = "friendlies",
    players        = "players",
    group          = "group",
    fullGroup      = "fullGroup",
    units          = "units",
    pets           = "pets",
    enemyPets      = "enemyPets",
    friendlyPets   = "friendlyPets",
    totems         = "totems",         -- PvP: stomp targets
    friendlyTotems = "friendlyTotems",
    triggers       = "areaTriggers",   -- PvP: ground effects to leave
    missiles       = "missiles",       -- PvP: incoming projectiles
    dead           = "dead",
    objects        = "gameobjects",    -- mailboxes, banks, nodes, chests
}

local function engine()
    local LN = AA.Engine
    if not LN then return nil end
    -- The lists are only meaningful once the vendored tree has loaded.
    local host = AA.EngineHost
    if host and host.IsLoaded and not host:IsLoaded() then return nil end
    return LN
end

-- === THE REFRESH, AND WHY IT IS NEEDED ===================================
--
-- MEASURED 2026-07-30: with the bot stopped, every bucket freezes. The mailbox
-- stayed at "33.7 yd" while the character stood on top of it, and calling
-- updateObjectLists() by itself made the bucket come back EMPTY.
--
-- Cause: cacheReturn (dep/dependencies.lua:340) does `AA[key] = result`. It
-- RAWSETS the answer onto the engine table, so after one read `AA.Engine.objects` is
-- a real field and the lazy __index never fires again. updateObjectLists()
-- wipes the underlying internal table, so the stale field then points at an
-- emptied list forever. Clearing the lists WITHOUT clearing the field cache is
-- strictly worse than not clearing at all.
--
-- The engine's own tick does it in the right order (utils/tick.lua:648-667), and
-- this is that sequence verbatim, at their cadences: objects every 1.25s
-- (0.5s in arena), areaTriggers every 0.25s.
--
-- Only runs while the engine's own heartbeat is NOT (AA.Engine.update returns early
-- unless _routine_loaded). With the bot running the engine refreshes these itself and
-- a second clear would throw away a frame its rotation is mid-way through
-- reading -- the same gated-clock problem as AA.Engine.time in [SEA-4.3], and the
-- same fix: the host covers the gap, and stands down the moment the engine
-- takes over.
local lastObjectUpdate, lastTriggerUpdate = 0, 0

-- How many triggers AA.Danger's live radius measurement may read in one
-- sampling pass. Small on purpose: the point is to build evidence over minutes
-- of play, not to snapshot a raid. Four reads a second is invisible next to the
-- object sweep this rides on, and a cap means a pull with forty ground effects
-- costs the same as a pull with four. See the LIVE RADIUS SAMPLING block below.
local RADIUS_SAMPLE_MAX = 4

function OM:Refresh(force)
    local LN = AA.Engine
    if not LN then return false end
    if LN._routine_loaded and not force then return false end

    local now = GetTime()
    local objEvery = LN.arena and 0.5 or 1.25

    -- Reset the per-pass SetFocus budget (see TokenInfo).
    self._resolvedThisPass = 0

    local cleared = false
    if force or (now - lastObjectUpdate) > objEvery then
        pcall(function() LN.clearObjectsCache() end)
        pcall(function() LN.updateObjectLists() end)
        lastObjectUpdate = now
        lastTriggerUpdate = now
        cleared = true
    elseif (now - lastTriggerUpdate) > 0.25 then
        pcall(function() LN.clearObjectList("areaTriggers") end)
        lastTriggerUpdate = now
        cleared = true
    end

    -- THE CACHE BUST -- and it MUST stay inside the `cleared` branch.
    --
    -- MEASURED: running it on every read instead collapsed units 70->0 and
    -- players 7->0. loadUnits() is a SINGLE pass that sorts one object sweep
    -- into many lists at once, so busting the cache between two bucket reads
    -- throws away lists that the previous read had just correctly filled --
    -- Counts(), which touches all 16 buckets in a loop, emptied nearly all of
    -- them. The engine busts once per TICK (tick.lua:664), not once per read, and
    -- that distinction is the whole bug.
    if cleared then
        pcall(function()
            local lit = LN.cacheLiteral
            if type(lit) == "table" then
                for keyName in pairs(lit) do LN[keyName] = nil end
                LN.cacheLiteral = {}
            end
            if type(LN.clearInternalCaches) == "function" then LN.clearInternalCaches() end
        end)

        -- PRIME. Without this the lists sit EMPTY between refreshes.
        --
        -- MEASURED 2026-07-30, sampling AA.Engine.players at 10Hz:
        --   with no refresh at all   -> 0 0 0 0 0 ... (never populates)
        --   with clear-only refresh  -> 0 0 10 10 10 0 0 0 0 0 10 10 10 0 0 ...
        -- i.e. a bucket only fills immediately AFTER a clear and empties again
        -- shortly after -- which is what made the Objects panel add and remove
        -- the same players over and over.
        --
        -- The engine never sees this because its tick reads every list every frame
        -- right after clearing, so the empty window is sub-frame. We read on a
        -- 0.5s panel ticker and kept landing inside it. Clearing without
        -- repopulating in the same pass is the actual defect; the read cadence
        -- was only what exposed it.
        --
        -- So: touch every bucket once, here, which is what drives loadUnits().
        -- Between refreshes every read is then a stable plain field read.
        for bucketKey in pairs(BUCKETS) do
            pcall(function() local _ = LN[bucketKey] end)
        end

        -- Note areatriggers HERE, on the refresh loop, not from the panel.
        --
        -- _noteTrigger used to be reached only through Describe(), which only
        -- runs when the Objects window is rendering. So with the window shut
        -- nothing was ever recorded -- a Blizzard was cast to settle the id
        -- question and produced no capture at all, because these live for
        -- seconds and the window happened to be closed.
        --
        -- This loop runs every 0.25s regardless of UI state, which is what a
        -- diagnostic that has to catch a transient object actually needs.
        -- Deliberately NOT Describe(): that would spend the SetFocus budget
        -- minting tokens for areatriggers, which have nothing to read.
        pcall(function()
            local trig = LN.triggers
            if type(trig) ~= "table" then return end

            -- === LIVE RADIUS SAMPLING ==================================
            --
            -- This is the ONE place triggers are already being walked with the
            -- wrapped object in hand, so AA.Danger's radius measurement rides
            -- along here rather than starting a sweep of its own.
            --
            -- IT SAMPLES AT A LOW RATE AND IT DOES NOT ALLOCATE. `due` is
            -- resolved ONCE per refresh (two numbers and a compare -- no
            -- config read, no closure) and is true roughly once a second, not
            -- on this 0.25s tick and emphatically not per frame. When it does
            -- fire, at most RADIUS_SAMPLE_MAX triggers are read, one
            -- ObjectField each, so the worst case added to a refresh is four
            -- typed reads a second.
            --
            -- The 2026-09-03 regression that cost 150MB a cycle was ALLOCATION,
            -- not call depth (aa/systems/bot_move.lua), which is why bot_move's
            -- ~7Hz cached sweep was left alone and why nothing below builds a
            -- table or a closure per object.
            local D = AA.Danger
            local due = false
            if D and D.RadiusSampleDue and D.SampleTriggerRadius then
                local okDue, want = pcall(D.RadiusSampleDue)
                due = okDue and want == true
            end
            local sampled = 0

            for i = 1, #trig do
                local o = trig[i]
                local g
                pcall(function() g = o.guid end)
                if type(g) == "string" then
                    -- `o` goes through so the name can be read off the
                    -- LIVE object before falling back to the guid join or
                    -- the learned guess. See THE LIVE READ block.
                    local label, source = OM:TriggerName(g, o)
                    if label then
                        OM:_noteTrigger(g, label, source,
                            rawget(o, "truePointer") or rawget(o, "pointer"))
                    end

                    if due and sampled < RADIUS_SAMPLE_MAX then
                        -- The GUID goes through so the store can tell twenty
                        -- reads of ONE object apart from twenty independent
                        -- castings agreeing. Only the second is evidence.
                        local ptr = rawget(o, "truePointer") or rawget(o, "pointer")
                        if type(ptr) == "number" then
                            local sid = OM:LiveTriggerSpell(o)
                            if sid then
                                sampled = sampled + 1
                                pcall(D.SampleTriggerRadius, ptr, sid, g)
                            end
                        end
                    end
                end
            end
        end)
    end

    return cleared
end

-- Read one engine list. Returns an empty table rather than nil so callers never
-- have to guard -- an absent bucket and an empty one mean the same thing to
-- everything above this.
function OM:List(bucketKey)
    local LN = engine()
    if not LN then
        if not self._warned then
            self._warned = true
            AA.Log:Debug("ObjectManager", "engine not loaded, lists are empty.")
        end
        return {}
    end
    -- NOTE: reads are PURE. Refresh runs on its own ticker (see Init).
    --
    -- It used to be called from here, which meant iterating buckets could
    -- clear the lists halfway through the iteration -- Counts() touches all 16
    -- and emptied most of them. A read must never mutate what the next read
    -- sees. The engine has the same separation: its tick refreshes, its consumers
    -- only read.
    local ok, list = pcall(function() return LN[bucketKey] end)
    if not ok or type(list) ~= "table" then return {} end
    return list
end

-- === V1-SHAPED ACCESSORS =================================================
--
-- Published as methods AND as live fields (see the metatable at the bottom), so
-- both `OM:Enemies()` and `OM.enemies` work. The ported panels use the field
-- form because that is what V1's did.
for bucketKey, aaName in pairs(BUCKETS) do
    OM[aaName:sub(1, 1):upper() .. aaName:sub(2)] = function(self)
        return self:List(bucketKey)
    end
end

-- Lootable corpses. The engine has no such bucket -- it is a gameplay concept, not
-- an object class -- so this is ours, filtered off `dead`. Kept because V1's
-- panel has a Loot row type, and load-bearing since the quest engine gates
-- "loot before you walk off" on it (aa/systems/quest_engine.lua).
--
-- === ObjectLootable DOES NOT EXIST ON EVERY CLIENT =======================
--
-- This used to be the native and only the native, with an early `return out`
-- when it was missing. MEASURED on classic_beta (1.60, build 69913),
-- 2026-09-25: `_G.ObjectLootable` is nil -- it is not among the 49 natives the
-- adapter promotes -- so this answered "no lootable corpses" ALWAYS, on every
-- Classic client, since the day it was written.
--
-- Nothing failed loudly. The quest engine simply never yielded to looting, and
-- the bot killed its mobs and walked off, which is precisely the complaint
-- logged that session ("kill mobs, then continue to run the quest path rather
-- than loot the mobs it just killed").
--
-- The fallback is the object's own `lootable` trait, which aa/systems/looting.lua
-- has always used and which is measured-good here (a dead boar reads
-- lootable=false/skinnable=true; a corpse holding loot reads true). INDEXED,
-- never rawget -- the engine's traits arrive through __index ([CBAPI-17]) -- and
-- unwrapped, because on this client a trait can be a Secret Value and
-- comparing one throws.
--
-- The native stays PREFERRED where it exists: it asks the server-side question
-- directly rather than reading a cached field.
--
-- CORRECTED 2026-10-31: a nil from _G is not absence. On retail 12.1.5.70575
-- ObjectLootable is Nn only, so this _G read is nil there too, the native arm
-- below does not run and retail takes the trait path as well. The trait itself
-- calls ObjectLootable in LNENV, so the native is still reached. Classic: Nn
-- unmeasured. The heading above is true of _G, not proven of the client.
function OM:Lootable()
    local out = {}
    local dead = self:List("dead")
    local f = Host.ObjectLootable
    local native = (type(f) == "function")
    for i = 1, #dead do
        local o = dead[i]
        -- The two branches test DIFFERENTLY on purpose. The native's return is
        -- taken as TRUTHY, exactly as before -- retail behaviour must not
        -- change as a side effect of a Classic fix, and a native that answers 1
        -- rather than true would otherwise start reading as "not lootable".
        -- The trait is tested against true, matching looting.lua's own read,
        -- because an unreadable trait unwraps to nil and nil is a question.
        local take
        if native then
            -- NEVER HAND A LUA TABLE TO A NATIVE. The `or o` arm is live: a nil
            -- truePointer caches as FALSE through the object model's "single"
            -- branch (`result or false`), so `o.pointer or o.truePointer` can
            -- answer false and drop through to the OBJECT ITSELF. Passing that
            -- table to ObjectLootable is a memory access violation, which a
            -- pcall does not catch -- the client just dies. Same guard, same
            -- reason, as the one now in threat.lua's targetsPlayer.
            take = false
            local ptr = o.pointer or o.truePointer
            if type(ptr) == "number" then
                local ok, r = pcall(f, ptr)
                take = (ok and r) and true or false
            end
        else
            local v
            pcall(function() v = AA.Unwrap(o.lootable) end)
            take = (v == true)
        end
        if take then out[#out + 1] = o end
    end
    return out
end

-- === QUERIES =============================================================
--
-- These are what the rest of the bot actually calls. Distance comes off the
-- object (`.distance`), which the engine computes from ObjectPosition -- there is no
-- native GetDistance3D on this unlocker and the source engine does not use one.

local function safeNum(v)
    return (type(v) == "number") and v or nil
end

-- Nearest entry in a bucket, optionally filtered.
-- `bucket` is an AA name ("gameobjects") or an engine key ("objects").
function OM:Nearest(bucket, predicate)
    local key = bucket
    if not BUCKETS[bucket] then
        for lk, aa in pairs(BUCKETS) do
            if aa == bucket then key = lk break end
        end
    end
    local list = (bucket == "lootable") and self:Lootable() or self:List(key)

    local best, bestDist
    for i = 1, #list do
        local o = list[i]
        local ok, d = pcall(function() return o.distance end)
        d = ok and safeNum(d) or nil
        if d and (not bestDist or d < bestDist) then
            local pass = true
            if predicate then
                local okP, res = pcall(predicate, o)
                pass = okP and res and true or false
            end
            if pass then best, bestDist = o, d end
        end
    end
    return best, bestDist
end

-- x, y, z of an OM wrapper, a pointer or a guid; nil, nil, nil when unreadable.
-- Read-only, pcall-wrapped, never throws. A wrapper answers u.position(); the
-- native ObjectPosition wants a pointer / guid and returns nil for the wrapper
-- table itself, so it is tried only on u.pointer / u.truePointer / u.guid.
function OM:PositionOf(u)
    if u == nil then return nil, nil, nil end
    local function num3(a, b, c)
        a, b = tonumber(safeNum(a)), tonumber(safeNum(b))
        c = tonumber(safeNum(c))
        if a and b then return a, b, c end
    end
    if type(u) == "table" then
        local okF, f = pcall(function() return u.position end)
        if okF and type(f) == "function" then
            local ok, x, y, z = pcall(f)
            if ok then
                local rx, ry, rz = num3(x, y, z)
                if rx then return rx, ry, rz end
            end
        end
    end
    local native = Host.ObjectPosition
    if type(native) ~= "function" then return nil, nil, nil end
    local handles = {}
    if type(u) == "table" then
        for _, k in ipairs({ "pointer", "truePointer", "guid" }) do
            local ok, v = pcall(function() return rawget(u, k) or u[k] end)
            if ok and v then handles[#handles + 1] = v end
        end
    else
        handles[1] = u
    end
    for _, h in ipairs(handles) do
        local ok, x, y, z = pcall(native, h)
        if ok then
            local rx, ry, rz = num3(x, y, z)
            if rx then return rx, ry, rz end
        end
    end
    return nil, nil, nil
end

-- Case-insensitive substring match on the object's name. This is how you find a
-- mailbox or a bank: their NAMES are stable and localised, their ids are not
-- worth hardcoding (V1 shipped guessed ids twice and reverted both times).
function OM:NearestByName(bucket, needle)
    if type(needle) ~= "string" or needle == "" then return nil end
    local want = needle:lower()
    return self:Nearest(bucket, function(o)
        local n = o.name
        return type(n) == "string" and n:lower():find(want, 1, true) ~= nil
    end)
end

-- === SCAN RANGE ==========================================================
--
-- MEASURED 2026-07-30 -- the 100-yard default is the engine's FILTER, not a client
-- ceiling, and the difference is large:
--
--   pve_object_distance=100   ->  22 objects, farthest  97 yd
--   pve_object_distance=250   -> 170 objects, farthest 216 yd
--   pve_object_distance=1000  -> 194 objects, farthest 957 yd
--   raw ObjectManager()       -> 373 objects, farthest 9327 yd
--
-- UNITS plateau around 190 yd whatever we ask for -- the client simply does
-- not track distant creatures. GAMEOBJECTS do not: mailboxes, banks, forges
-- and vendors stay in the object manager far past render range, which is
-- exactly why "go to the bank" needs more than 100 yards.
--
-- The knob is the engine's own (they expose it in their object-manager GUI), so
-- setting it is using their API, not editing their code. It is applied only
-- when NOT in PvP -- in PvP the engine deliberately does not distance-filter at all.
--
-- COST: this widens the per-sweep work for the WHOLE engine, combat included.
-- 22 -> 194 objects is ~9x the iteration in every loadUnits pass. Default stays
-- at the engine's 100 for that reason; raise it deliberately, and prefer FindFar
-- below for one-off long-range lookups.
function OM:ScanDistance()
    local LN = engine()
    if not LN then return nil end
    local ok, v = pcall(function() return LN.saved and LN.saved.pve_object_distance end)
    return (ok and tonumber(v)) or 100
end

function OM:SetScanDistance(yards)
    yards = tonumber(yards)
    if not yards or yards < 20 or yards > 2000 then
        AA.Log:Warn("ObjectManager", "scan distance must be 20-2000 yards.")
        return false
    end
    local LN = engine()
    if not LN then return false end
    pcall(function() LN.saved.pve_object_distance = yards end)
    AA.Config:Set("objects.scan_distance", yards)
    -- The raw sweep is cached separately; without clearing it we would just
    -- re-filter the same narrow sample and nothing would appear to change.
    pcall(function() LN.clearObjectsCache() end)
    self:Refresh(true)
    AA.Log:Debug("ObjectManager", "scan distance -> %d yards", yards)
    return true
end

-- === LONG-RANGE FIND =====================================================
--
-- Search the RAW unlocker sweep by name, bypassing the engine's distance filter
-- entirely. This is how to locate a bank 200 yards away WITHOUT raising the
-- global filter and making every combat sweep 9x heavier.
--
-- Returns a plain record (not an engine object) because the raw sweep hands back
-- bare pointers -- enough to navigate to and interact with, which is all a
-- "walk to the bank" needs.
function OM:FindFar(needle, maxDist)
    if type(needle) ~= "string" or needle == "" then return nil end
    local want = needle:lower()
    maxDist = tonumber(maxDist) or 500

    local sweep = Host.ObjectManager
    local getName, getPos = Host.ObjectName, Host.ObjectPosition
    if type(sweep) ~= "function" or type(getName) ~= "function" then return nil end

    local px, py, pz
    local okP, a, b, c2 = pcall(getPos, "player")
    if okP then px, py, pz = a, b, c2 end
    if type(px) ~= "number" then return nil end

    local ok, list = pcall(sweep)
    if not ok or type(list) ~= "table" then return nil end

    local best, bestD
    for i = 1, #list do
        local ptr = list[i]
        local okN, n = pcall(getName, ptr)
        if okN and type(n) == "string" and n:lower():find(want, 1, true) then
            local okX, ox, oy, oz = pcall(getPos, ptr)
            if okX and type(ox) == "number" then
                local dx, dy, dz = ox - px, oy - py, (oz or pz) - pz
                local d = math.sqrt(dx * dx + dy * dy + dz * dz)
                if d <= maxDist and (not bestD or d < bestD) then
                    best, bestD = { pointer = ptr, name = n, x = ox, y = oy, z = oz }, d
                end
            end
        end
    end
    if best then best.distance = bestD end
    return best, bestD
end

-- === GAMEOBJECT TYPE NAMES ==============================================
--
-- Blizzard's GAMEOBJECT_TYPE enum. A raw "19" tells you nothing; "Mailbox"
-- tells you everything -- and several of these are directly useful to the bot
-- (Mailbox, Chest, GatheringNode, ItemForge, BarberChair, MeetingStone).
--
-- Names are Blizzard's own. Two historical slots are genuinely called
-- DO_NOT_USE in the enum and are reproduced as such rather than invented.
OM.GAMEOBJECT_TYPES = {
    [0]  = "Door",            [1]  = "Button",         [2]  = "QuestGiver",
    [3]  = "Chest",           [4]  = "Binder",         [5]  = "Generic",
    [6]  = "Trap",            [7]  = "Chair",          [8]  = "SpellFocus",
    [9]  = "Text",            [10] = "Goober",         [11] = "Transport",
    [12] = "AreaDamage",      [13] = "Camera",         [14] = "MapObject",
    [15] = "MOTransport",     [16] = "DuelArbiter",    [17] = "FishingNode",
    [18] = "Ritual",          [19] = "Mailbox",        [20] = "DoNotUse",
    [21] = "Guardpost",       [22] = "SpellCaster",    [23] = "MeetingStone",
    [24] = "FlagStand",       [25] = "FishingHole",    [26] = "FlagDrop",
    [27] = "MiniGame",        [28] = "DoNotUse2",      [29] = "CapturePoint",
    [30] = "AuraGenerator",   [31] = "DungeonDifficulty", [32] = "BarberChair",
    [33] = "DestructibleBuilding", [34] = "GuildBank", [35] = "TrapDoor",
    [36] = "NewFlag",         [37] = "NewFlagDrop",    [38] = "GarrisonBuilding",
    [39] = "GarrisonPlot",    [40] = "ClientCreature", [41] = "ClientItem",
    [42] = "CapturePoint2",   [43] = "PhaseableMO",    [44] = "GarrisonMonument",
    [45] = "GarrisonShipment", [46] = "GarrisonMonumentPlaque",
    [47] = "ItemForge",       [48] = "UILink",         [49] = "KeystoneReceptacle",
    [50] = "GatheringNode",   [51] = "ChallengeModeReward", [52] = "Multi",
    [53] = "SiegeableMulti",  [54] = "SiegeableMO",    [55] = "PvpReward",
    [56] = "PlayerChoiceChest", [57] = "LegendaryForge",
    [58] = "WeeklyRewardChest", [59] = "ClientModel",
}

function OM:GameObjectTypeName(v)
    v = tonumber(v)
    if not v then return nil end
    -- Unknown ids keep the number rather than reading as a confident name --
    -- a new expansion adds enum members and a wrong label is worse than a raw
    -- one, which is the same rule the areatrigger naming settled on.
    return self.GAMEOBJECT_TYPES[v] or ("Type" .. v)
end

-- === DYNAMIC FLAGS -> TEXT ==============================================
--
-- MEASURED distribution (Silvermoon, 178 objects):
--   0x0     units and players, ALL of them
--   0x8000  every gameobject -- Bench, Chair, Portal Tree, ...
--   0x8200  Door
--   0x8400  The Great Vault
--   0xC204  Portal to Voidstorm
--
-- UNIT bits are the documented UNIT_DYNAMIC_FLAGS enum and are named below.
-- They all read 0 here, which is correct: nothing nearby was lootable, tapped
-- or dead.
--
-- GAMEOBJECT bits are NOT named, deliberately. 0x8000 is bit 15, well outside
-- the documented low-bit GO dynamic-flag enum, and four samples with no
-- controlled state change is not evidence of meaning. Naming them from the
-- enum anyway is precisely how the depleted-node flag shipped wrong TWICE and
-- was reverted both times -- the named accessors looked right and were not.
--
-- So unknown bits render as `b15`, which is honest and still far more readable
-- than 0x8000, and a bit earns a name only once it has been watched changing on
-- the same object across a known transition.
local UNIT_DYNFLAGS = {
    [0x0001] = "Lootable",
    [0x0002] = "Track",
    [0x0004] = "Tapped",
    [0x0008] = "TappedByMe",
    [0x0010] = "SpecialInfo",
    [0x0020] = "Dead",
    [0x0040] = "ReferAFriend",
    [0x0080] = "TappedByThreat",
}

function OM:DynamicFlagsText(v, isGameObject)
    v = tonumber(v)
    if not v or v == 0 then return nil end
    local parts = {}
    for bit = 0, 31 do
        local mask = 2 ^ bit
        if mask > v then break end
        if math.floor(v / mask) % 2 == 1 then
            local name = (not isGameObject) and UNIT_DYNFLAGS[mask] or nil
            parts[#parts + 1] = name or ("b" .. bit)
        end
    end
    if #parts == 0 then return ("0x%X"):format(v) end
    return table.concat(parts, "|")
end

-- === FLAG TRANSITION WATCHER ============================================
--
-- The ONLY honest way to name a flag bit: watch it change on the SAME object
-- across a KNOWN transition. Open a door, loot a chest, deplete a node -- then
-- whichever bit moved is the bit that means it.
--
-- This exists because guessing from an enum has failed here before. V1's
-- depleted-node flag shipped wrong TWICE from named accessors that looked
-- right; what finally settled it was diffing raw descriptors across a confirmed
-- gather, which found `0x094` bit `0x10` -- a field the named accessors never
-- touched. This is that technique, made repeatable.
--
--   AA.ObjectManager:WatchFlags()             -- nearest gameobject, 30s
--   AA.ObjectManager:WatchFlags(obj, 60)      -- a specific object
--   AA.ObjectManager:StopWatch()
--
-- It reports ONLY changes. Silence means nothing moved, which is itself a
-- result worth having.
local WATCH_READERS = { "DynamicFlags", "ObjectFlags", "UnitFlags1", "UnitFlags2",
                        "UnitFlags3", "UnitFlags4" }
-- Raw descriptor window swept alongside the named readers, because the flag
-- that mattered last time was in NONE of them.
local WATCH_FIELD_FROM, WATCH_FIELD_TO, WATCH_FIELD_STEP = 0x000, 0x140, 4

local function bitsChanged(before, after)
    local set, cleared = {}, {}
    for bit = 0, 31 do
        local mask = 2 ^ bit
        local b = math.floor((before or 0) / mask) % 2 == 1
        local a = math.floor((after or 0) / mask) % 2 == 1
        if a and not b then set[#set + 1] = ("b%d(0x%X)"):format(bit, mask) end
        if b and not a then cleared[#cleared + 1] = ("b%d(0x%X)"):format(bit, mask) end
    end
    return set, cleared
end

function OM:_snapshotFlags(ptr)
    local snap = { named = {}, fields = {} }
    for _, n in ipairs(WATCH_READERS) do
        local fn = Host[n]
        if type(fn) == "function" then
            local ok, v = pcall(fn, ptr)
            if ok then snap.named[n] = tonumber(AA.UnwrapNum and AA.UnwrapNum(v) or v) end
        end
    end
    if type(Host.ObjectField) == "function" then
        for off = WATCH_FIELD_FROM, WATCH_FIELD_TO, WATCH_FIELD_STEP do
            local ok, v = pcall(Host.ObjectField, ptr, off, 3)
            if ok then snap.fields[off] = tonumber(v) end
        end
    end
    return snap
end

function OM:WatchFlags(obj, seconds)
    self:StopWatch()

    if not obj then
        -- Nearest gameobject: the usual subject (door, chest, node, mailbox).
        local best, bestD
        for _, o in ipairs(self:List("objects")) do
            local ok, d = pcall(function() return o.distance end)
            d = ok and tonumber(d) or nil
            if d and (not bestD or d < bestD) then best, bestD = o, d end
        end
        obj = best
    end
    if not obj then
        AA.Log:Warn("Watch", "no object to watch.")
        return false
    end

    local ptr = rawget(obj, "truePointer") or rawget(obj, "pointer")
    if not ptr then AA.Log:Warn("Watch", "object has no pointer.") return false end

    local d = self:Describe(obj)
    local base = self:_snapshotFlags(ptr)
    local nFields = 0
    for _ in pairs(base.fields) do nFields = nFields + 1 end

    AA.Log:Info("Watch", "watching '%s'%s for %ds: %d named readers, %d descriptors.",
        tostring(d.name),
        d.gameObjectType and (" <" .. tostring(self:GameObjectTypeName(d.gameObjectType)) .. ">") or "",
        seconds or 30, #WATCH_READERS, nFields)
    AA.Log:Info("Watch", "Interact with it now: open it, loot it, deplete it.")

    local started, dur = GetTime(), seconds or 30
    local changes = 0

    self._watchTicker = C_Timer.NewTicker(0.1, function()
        local okAll = pcall(function()
            local now = OM:_snapshotFlags(ptr)

            for _, n in ipairs(WATCH_READERS) do
                local b, a = base.named[n], now.named[n]
                if b ~= a then
                    local set, cleared = bitsChanged(b, a)
                    changes = changes + 1
                    AA.Log:Info("Watch", "%s: 0x%X -> 0x%X   SET[%s] CLEARED[%s]",
                        n, b or 0, a or 0,
                        table.concat(set, ","), table.concat(cleared, ","))
                    base.named[n] = a
                end
            end

            for off, b in pairs(base.fields) do
                local a = now.fields[off]
                if b ~= a then
                    local set, cleared = bitsChanged(b, a)
                    changes = changes + 1
                    AA.Log:Info("Watch", "ObjectField 0x%03X: %s -> %s   SET[%s] CLEARED[%s]",
                        off, tostring(b), tostring(a),
                        table.concat(set, ","), table.concat(cleared, ","))
                    base.fields[off] = a
                end
            end
        end)
        if not okAll then OM:StopWatch() return end

        if GetTime() - started > dur then
            AA.Log:Info("Watch", "finished: %d change(s) observed.", changes)
            OM:StopWatch()
        end
    end)
    return true
end

function OM:StopWatch()
    if self._watchTicker then
        pcall(function() self._watchTicker:Cancel() end)
        self._watchTicker = nil
    end
end

-- === SERVICE NPCs ========================================================
--
-- Bankers, vendors, repairers, auctioneers, flight masters and innkeepers are
-- UNITS, not gameobjects, and their names are localised -- "Bank" matches
-- nothing in any locale, including English. Searching gameobjects for "bank"
-- returned none with a bank plainly in the city, which is what exposed this.
--
-- The reliable signal is the NPC service bitmask. Standard Blizzard values:
OM.NPC_FLAGS = {
    vendor       = 128,        -- 0x00080
    repair       = 4096,       -- 0x01000
    flightmaster = 8192,       -- 0x02000
    innkeeper    = 65536,      -- 0x10000
    banker       = 131072,     -- 0x20000
    auctioneer   = 2097152,    -- 0x200000
    trainer      = 16,         -- 0x00010
    stablemaster = 4194304,    -- 0x400000
}

-- Bit test without a bit library: PUC-Lua 5.1 has no native bitops and the
-- client's `bit` is not guaranteed in this environment.
local function hasFlag(flags, bit)
    if not flags or flags <= 0 then return false end
    return math.floor(flags / bit) % 2 == 1
end

-- NPCFlags is NilName's reader and it is Nn only, so _G cannot see it; the old
-- check asked for UnitNpcFlags, Daemonic's name, which no NilName build has.
-- Measured on retail 2026-10-31: auctioneer 0x200000, vendor 0x80. Classic is
-- unmeasured and stays on titles. Host builds a closure per read, so keep one.
local npcFlagsFn
local function npcFlagReader()
    if npcFlagsFn then return npcFlagsFn end
    if not (AA.Flavour and AA.Flavour:IsRetail()) then return nil end
    local f = Host and Host.NPCFlags
    if type(f) == "function" then npcFlagsFn = f end
    return npcFlagsFn
end

function OM:HasNpcFlags()
    return npcFlagReader() ~= nil
end

function OM:UnitNpcFlags(o)
    local f = npcFlagReader()
    if not f then return nil end
    local ptr = rawget(o, "truePointer") or rawget(o, "pointer")
    if type(ptr) ~= "number" then return nil end
    local ok, v = pcall(f, ptr)
    if not ok then return nil end
    if AA.UnwrapNum then
        local okU, u = pcall(AA.UnwrapNum, v)
        if okU then v = u end
    end
    return tonumber(v)
end

-- Nearest unit offering a service. Scans `units`, which is the catch-all
-- bucket friendly NPCs live in (enemies/friends never hold them).
-- TITLE keywords, the fallback when no flag answers: classic (unmeasured,
-- 2026-10-31) and any retail unit whose NPCFlags read is nil. The Daemonic name
-- UnitNpcFlags is absent on NilName. An NPC's <Title> carries its role: <Banker>, <Innkeeper>,
-- <Auctioneer>, <Flight Master>. Verified readable in-game via
-- C_TooltipInfo.GetUnit on a focus token (<Journey Battlemaster>, <PvP>,
-- <Tanking> all came back cleanly).
--
-- ENGLISH ONLY, and deliberately so rather than silently: titles are localised,
-- so this needs a per-locale table before it ships to anyone else. Flags are
-- locale-proof, which is why they are tried first where a reader exists.
OM.SERVICE_TITLES = {
    banker       = { "banker" },
    innkeeper    = { "innkeeper" },
    auctioneer   = { "auctioneer" },
    -- "gryphon master": a 1.x flight master is titled by the MOUNT it hands
    -- out, not by the job. Not remembered -- MEASURED, and it is in this repo:
    -- aa/data/classic_beta/service_npcs.lua:83 carries
    --   {n="Thorgrum Borrelson",id=1572,...,s="Gryphon Master"}
    -- in the `flightmaster` category, harvested from the live client. That row
    -- is the authority for this keyword and the reason it can be added at all.
    --
    -- "wind rider master" / "hippogryph master" (2026-11-29, issue #117): now
    -- in shipped data -- aa/data/classic_beta/npc_spawn_claims_c1.lua:708
    -- [3615] Devrak "Wind Rider Master" (Crossroads), and Sindrayl
    -- <Hippogryph Master> npc 10897 seen live in Moonglade (client-api.md
    -- [CBAPI-43.2]). Navigation and guide_interact also find these by the
    -- claimed npc id; the keywords cover a title read that answers first.
    flightmaster = { "flight master", "flightmaster", "gryphon master",
                     "wind rider master", "hippogryph master" },
    stablemaster = { "stable master", "stablemaster" },
    trainer      = { "trainer" },
    repair       = { "blacksmith", "armorer", "repair" },
    -- "bowyer" / "clothier": MEASURED LIVE on classic_beta in Shadowglen,
    -- 2026-09-28, with all three vendors in range at once -- Keina <Bowyer> and
    -- Janna Brightmoon <Clothier> matched NOTHING in this list, while Lyrai
    -- <General Supplies> matched on "supplies". Two of three vendors inside
    -- 51 yd were unfindable.
    --
    -- The rest of the list is retail vocabulary (vendor/merchant/goods/...) and
    -- stays: it is what works there. This is NOT a full vanilla trade
    -- vocabulary and does not pretend to be -- only the two subnames actually
    -- seen on this client are added. Weaponsmith, Leatherworker, Fruit Vendor
    -- and the rest of the trades are real and are STILL MISSING, on purpose,
    -- until something measures them.
    vendor       = { "vendor", "merchant", "supplies", "goods", "reagent",
                     "provisioner", "quartermaster", "trade",
                     "bowyer", "clothier" },
    -- === THE ONE THAT SAYS WHAT IT SELLS =================================
    --
    -- Owner, 2026-09-28: "look at tooltips of vendors to see which are the
    -- correct ones for food and drink", with a screenshot of
    --
    --     Dellylah
    --     Food & Drink Vendor
    --     Level 9
    --     Darnassus
    --
    -- The subname names the trade outright, so "does this merchant sell food"
    -- is answerable from across the room instead of only after opening the
    -- frame. That is a better answer than the learned stock book in
    -- buying.lua -- it needs no prior visit -- and the two are used together:
    -- this finds one we have never met, the book remembers one whose title did
    -- not say (an innkeeper, say).
    --
    -- ONE KEYWORD, because one is what was measured, and it is the exact
    -- spelling: the matcher is a plain lowercased substring find (no
    -- punctuation normalisation), so "food and drink" would be a DIFFERENT
    -- keyword and this repo has not seen an NPC titled that way. It goes in
    -- when a capture shows one.
    --
    -- The phrase and not bare "food", which would collect a "Fish Food" seller.
    --
    -- ~~Vanilla innkeepers and tavern keepers also sell food and drink and are
    -- deliberately NOT listed: that is real game knowledge rather than anything
    -- this repo has measured~~ -- CORRECTED 2026-09-29, AND NOW MEASURED.
    --
    -- Owner: "is it not possible for us to see what an npc sells before we get
    -- there?". Exact inventories, no -- they are server state and there is no
    -- vendor table in the client extract. But WHAT AN NPC IS is cached, and the
    -- vocabulary is far wider than the one phrase this list held.
    --
    -- Read out of the client's OWN query cache,
    -- D:\World of Warcraft\_classic_beta_\Cache\WDB\enUS\creaturecache.wdb,
    -- 1569 records, 259 distinct subnames. Every phrase below appears in it with
    -- the count shown, so none of this is typed from game knowledge -- which is
    -- the rule the struck sentence above was honouring and is now satisfied
    -- properly rather than by omission:
    --
    --   Food & Drink Vendor x1   Food and Drink x2    Food and Drinks x1
    --   Bread Merchant x1        Bread Vendor x1      Baker x1
    --   Traveling Baker x1       Meat Vendor x1       Pie Vendor x1
    --   Bartender x5             Tavernkeeper x1      Wine Vendor x1
    --
    -- The old single entry would have missed every one of those but the first --
    -- including "Food and Drink", which differs only in the ampersand.
    --
    -- STILL PHRASES, NEVER BARE "food", which would collect a "Fish Food"
    -- seller. "baker" and "bartender" are whole titles in the cache, so they are
    -- safe as-is; "wine" and "meat" are qualified for the same reason.
    foodvendor   = { "food & drink", "food and drink", "bread", "baker",
                     "bartender", "tavernkeeper", "meat vendor", "pie vendor",
                     "wine vendor" },
    -- === AMMO HAS ITS OWN VOCABULARY, ALSO MEASURED =====================
    --
    -- The gap left open when food vendors were fixed: there was no title to scan
    -- for, so an ammo-only trip walked to the nearest merchant of any kind. From
    -- the same cache, with counts:
    --
    --   Bowyer x5        Superior Bowyer x1     Gunsmith x2
    --   Guns Vendor x1   Bow & Arrow Merchant x1   Bow & Gun Merchant x1
    --
    -- "bowyer" catches "Superior Bowyer" as a substring, and Keina -- the bowyer
    -- the bot kept walking to for BREAD -- is the positive control: she is the
    -- right NPC for arrows and the wrong one for food, and these two lists now
    -- say so separately.
    ammovendor   = { "bowyer", "gunsmith", "guns vendor",
                     "bow & arrow", "bow & gun" },
    -- No NPC flag and no gameobject: the mount mailbox is a PERSON. Melanie
    -- Morten (Trader's Gilded Brutosaur) reads <Mail Courier>. MEASURED
    -- 2026-08-05. The full phrase, not bare "mail", so this cannot collect
    -- armour vendors whose title says "Mail".
    mailbox      = { "mail courier" },
}

-- === MOUNT SERVICE NPCs, MATCHED BY NAME ================================
--
-- The title fallback above is not enough for these. MEASURED 2026-08-05: with
-- the Mighty Caravan Brutosaur summoned and Merchant Maku standing 3 yards away,
-- NearestService("vendor") returned NOTHING, while ("auctioneer") found Collector
-- Unta. So some mount NPCs carry a title the keyword list matches and some do
-- not -- "Merchant" is in Maku's NAME, and the fallback reads his TITLE.
--
-- ALL FOUR MOUNTS SUMMONED AND MEASURED IN-GAME, 2026-08-05. Name, <Title>,
-- and which path actually resolves each service:
--
--   Mighty Caravan Brutosaur (1039)
--     Merchant Maku      -- vendor/repair  BY NAME
--     Collector Unta     <Auctioneer>      auction    by title
--   Trader's Gilded Brutosaur (2265)
--     Killia             <Auctioneer>      auction    by title
--     Melanie Morten     <Mail Courier>    mailbox    by title
--   Grand Expedition Yak (460)
--     Cousin Slowhands   <Traveling Trader>  vendor by title ("trade"),
--                                            repair BY NAME
--   Traveler's Tundra Mammoth (280)
--     Gnimo              <Adventurous Tinker>  vendor/repair BY NAME
--     Hakmud of Argus    <Traveling Trader>    vendor by title ("trade")
--
-- The name path is load-bearing, not belt-and-braces: Gnimo's title matches no
-- vendor OR repair keyword, and Cousin Slowhands' matches vendor but not
-- repair. Without it the Mammoth offers nothing and the Yak cannot repair.
--
-- Checked BEFORE the title path because it is free: the name is already on the
-- object, whereas resolving a title costs a focus swap per candidate.
--
-- ENGLISH ONLY, like SERVICE_TITLES, and for the same reason -- these are
-- localised NPC names. Substring match, not equality: "Hakmud of Argus" is
-- sometimes shown with a suffix, and a partial name is still unambiguous here.
OM.SERVICE_NAMES = {
    vendor = { "merchant maku", "cousin slowhands", "gnimo", "hakmud" },
    repair = { "merchant maku", "cousin slowhands", "gnimo" },
    -- "killia", not "killa" -- the substring match is literal, so the
    -- misspelling never fired. Her <Auctioneer> title was carrying it.
    auctioneer = { "collector unta", "killia" },
    mailbox = { "melanie morten" },
    -- Classic names every innkeeper "Innkeeper <Name>" (all 58 in service_claims),
    -- and classic_beta reads neither npcFlags nor a title for them (measured
    -- 2026-11-14, Farley: flags nil, title nil), so a Polestar sethome step
    -- beside the inn found "none" and never bound. The trailing space keeps
    -- "Innkeeper's Daughter" out.
    innkeeper = { "innkeeper " },
}

-- A match must end on a word boundary: "killia" (the Brutosaur auctioneer)
-- matched Killian Hagey, the Undercity skinning trainer, and "nearest Auction
-- House" walked there and failed to open an auction frame (issue #54). A suffix
-- after a space ("Hakmud of Argus ...") still matches.
local function nameMatches(name, list)
    if type(name) ~= "string" or not list then return false end
    local lower = name:lower()
    for i = 1, #list do
        -- "innkeeper " ends in a space and IS the boundary itself.
        local open = not list[i]:find("%a$")
        local s, e = lower:find(list[i], 1, true)
        while s do
            if open or not lower:sub(e + 1, e + 1):find("^%a") then return true end
            s, e = lower:find(list[i], s + 1, true)
        end
    end
    return false
end

-- === A TITLE IS A GUESS: KNOWN, REJECTED, AND CANDIDATE (2026-10-07) ======
--
-- Owner, 2026-10-07: repairers are still the gap -- five known. On a client
-- with no npcFlags a service NPC is found by its <Title>, and for REPAIR the
-- title says very little: 'Weaponsmith' and 'Armorer' are vendors as often as
-- repairers (aa/data/classic_beta/service_npcs.lua's own header).
--
-- So a title match is treated as what it is. Three per-service sets, all nil
-- until aa/systems/service_learn.lua fills them, and it only does so on
-- classic_beta -- with all three nil NearestService behaves exactly as before:
--
--   KNOWN     names of NPCs a merchant window has PROVED offer the service.
--             Looked for FIRST and by name, which costs no tooltip read.
--   REJECTED  names proved NOT to, or tried and found wanting. Never returned.
--   POLICY    { maxDist, perRun, window, maxRuns }. With a policy a title
--             match is an UNCONFIRMED CANDIDATE: only inside maxDist, at most
--             perRun different candidates per run, and NearestService answers
--             a third value "candidate" so the caller can say so.
--
-- A "run" is a window of `window` seconds from the first candidate handed
-- out. The quest engine's vendor episode is 180 s with a 300 s cooldown, so
-- 300 is one episode. A candidate handed out in more than `maxRuns` runs
-- without a merchant window ever proving it either way is rejected for the
-- session: it is not reachable, or does not open.
--
-- THE EXTRA TITLES, counted in this client's own creature cache
-- (Cache\WDB\enUS\creaturecache.wdb, 2026-10-07): Weapons Merchant x2, Mail
-- Armor Merchant x2, Weaponsmith x1, Leather Armor Merchant x1, Cloth Armor
-- Merchant x1, Armorer & Shieldsmith x1, Blacksmithing Supplies x1, Staff &
-- Mace Merchant x1, Bow & Gun Merchant x1, Bow & Arrow Merchant x1; and from
-- the earlier, larger cache recorded under `ammovendor` above: Bowyer x5,
-- Gunsmith x2. "Plate Armor Merchant" and "Armor Crafter" were asked for and
-- are in NEITHER count: the first is caught by "armor merchant" should one
-- exist, the second is left out until something measures it.
--
-- EXCLUDED: "Journeyman Blacksmith" x1 is in the same cache and is a TRAINER,
-- which the long-standing "blacksmith" keyword matches. With a policy a title
-- containing one of CANDIDATE_EXCLUDE is not a candidate.
--
-- Used ONLY with a policy. SERVICE_TITLES is left as it is because retail
-- reads it too.
OM.CANDIDATE_TITLES = {
    repair = { "weaponsmith", "weapons merchant", "armor merchant", "shieldsmith",
               "blacksmithing supplies", "staff & mace merchant",
               "bowyer", "gunsmith", "bow & gun", "bow & arrow" },
    -- Every repair candidate is a merchant, and so is an innkeeper
    -- ("Innkeeper" x2 in the cache; guide steps buy from them by npc id).
    vendor = { "weaponsmith", "weapons merchant", "armor merchant", "shieldsmith",
               "staff & mace merchant", "gunsmith", "bow & gun", "bow & arrow",
               "innkeeper", "supplier", "food & drink", "food and drink" },
}
OM.CANDIDATE_EXCLUDE = { "journeyman", "trainer" }

local function svcSet(self, field, service)
    self[field] = self[field] or {}
    self[field][service] = self[field][service] or {}
    return self[field][service]
end

function OM:ServicePolicy(service, policy)
    self._svcPolicy = self._svcPolicy or {}
    self._svcPolicy[service] = policy
end

-- Replace the KNOWN set for a service with `names` (an array). Replaced, not
-- added to: the caller rebuilds it from the capture files, and a capture that
-- was removed must stop being known.
function OM:ServiceKnown(service, names)
    self._svcKnown = self._svcKnown or {}
    local set = {}
    for i = 1, #(names or {}) do
        if type(names[i]) == "string" and names[i] ~= "" then set[names[i]:lower()] = true end
    end
    self._svcKnown[service] = set
end

-- Returns true when this is news.
function OM:ServiceReject(service, name, why)
    if type(name) ~= "string" or name == "" then return false end
    local set = svcSet(self, "_svcRejected", service)
    local key = name:lower()
    if set[key] then return false end
    set[key] = tostring(why or "rejected")
    AA.Log:Debug("ObjectManager", "%s is not offered as a %s again this session: %s.",
        name, tostring(service), tostring(why or "rejected"))
    return true
end

function OM:ServiceRejected(service, name)
    local set = self._svcRejected and self._svcRejected[service]
    return (set and type(name) == "string" and set[name:lower()]) and true or false
end

-- May this candidate be handed out now? See the banner above for "run".
function OM:_candidateAllowed(service, key, name, policy)
    local now = 0
    if type(GetTime) == "function" then
        local okT, t = pcall(GetTime)
        if okT and type(t) == "number" then now = t end
    end
    self._svcRuns = self._svcRuns or {}
    local run = self._svcRuns[service]
    if not run or (now - run.at) > (policy.window or 300) then
        run = { at = now, n = 0, ids = {} }
        self._svcRuns[service] = run
    end
    if run.ids[key] then return true end
    if run.n >= (policy.perRun or 2) then return false end

    local tried = svcSet(self, "_svcTried", service)
    tried[key] = (tried[key] or 0) + 1
    if tried[key] > (policy.maxRuns or 2) then
        self:ServiceReject(service, name or key,
            ("tried in %d runs and no window ever proved it"):format(policy.maxRuns or 2))
        return false
    end
    run.ids[key] = true
    run.n = run.n + 1
    -- Said once per candidate per run, here, because the callers that act on
    -- it (Interact, Travel) each log only that they found "a repair NPC".
    AA.Log:Debug("ObjectManager", "trying %s as a likely %s NPC by its title, not "
        .. "confirmed (candidate %d of %d this run).", tostring(name or key),
        tostring(service), run.n, policy.perRun or 2)
    return true
end

function OM:NearestService(service, maxDist)
    local bit = self.NPC_FLAGS[service]
    local titles = self.SERVICE_TITLES[service]
    local names = self.SERVICE_NAMES and self.SERVICE_NAMES[service]
    if not (bit or titles) then
        AA.Log:Warn("ObjectManager", "unknown service '%s'", tostring(service))
        return nil
    end
    maxDist = tonumber(maxDist) or 500

    local useFlags = self:HasNpcFlags() and bit
    if not useFlags and not titles then return nil end

    -- Nearest-first, so the search can stop as soon as it hits one -- resolving
    -- a title costs a focus swap, and doing that for 80 units to then discard
    -- all but the closest would be pure waste.
    local list = {}
    local units = self:List("units")
    for i = 1, #units do
        local o = units[i]
        local okD, dist = pcall(function() return o.distance end)
        dist = okD and tonumber(dist) or nil
        if dist and dist <= maxDist then list[#list + 1] = { o = o, d = dist } end
    end
    table.sort(list, function(a, b) return a.d < b.d end)

    -- KNOWN / REJECTED / POLICY -- see the banner above this function. All
    -- three are nil unless service_learn.lua set them, and then nothing below
    -- this line differs from what it always did.
    local policy = self._svcPolicy and self._svcPolicy[service]
    local known = self._svcKnown and self._svcKnown[service]
    local rejected = self._svcRejected and self._svcRejected[service]
    local extraTitles = policy and self.CANDIDATE_TITLES and self.CANDIDATE_TITLES[service]
    if known or rejected or policy then
        for i = 1, #list do
            local nm
            pcall(function() nm = list[i].o.name end)
            if type(nm) == "string" and nm ~= "" then list[i].nm = nm:lower() end
        end
    end
    if known then
        -- Nearest KNOWN one, wherever it sits in the list: a proven repairer
        -- 80 yd away is a better answer than a title guess at 10.
        for i = 1, #list do
            local nm = list[i].nm
            if nm and known[nm] and not (rejected and rejected[nm]) then
                return list[i].o, list[i].d, "known"
            end
        end
    end

    -- === THE CLICK THREAD GETS A CEILING ================================
    --
    -- Every candidate whose title is not already cached costs a mouseover swap
    -- plus a C_TooltipInfo.GetUnit, and this runs SYNCHRONOUSLY inside the Go
    -- button's OnClick. A starting zone with a warm cache measured 0-1 ms per
    -- unit; a capital with 150+ units and a cold cache would pay 150 of those
    -- in the one frame the user clicked.
    --
    -- Only FRESH resolutions are counted. A cached unit costs a table lookup,
    -- so a warm list still walks to the end and the nearest match is still the
    -- one returned. Nearest-first ordering is what makes a ceiling acceptable:
    -- the budget is spent on the closest units, which are the ones worth having.
    local FRESH_BUDGET = 40
    local MS_BUDGET = 25
    local fresh = 0
    local startMs
    if type(debugprofilestop) == "function" then
        pcall(function() startMs = debugprofilestop() end)
    end
    local function outOfBudget()
        if fresh >= FRESH_BUDGET then return true end
        if startMs then
            local now
            pcall(function() now = debugprofilestop() end)
            if type(now) == "number" and (now - startMs) > MS_BUDGET then return true end
        end
        return false
    end

    for i = 1, #list do
        local o = list[i].o
        -- Known mount NPC, by name. Checked FIRST and regardless of `useFlags`:
        -- these carry neither a reliable flag nor a matching title, and the read
        -- is free (the name is already on the object).
        if names then
            local nm
            pcall(function() nm = o.name end)
            if nameMatches(nm, names) then return o, list[i].d end
        end
        -- An unreadable flag is not a "no": that unit goes to the title path.
        local flags = useFlags and self:UnitNpcFlags(o) or nil
        if flags then
            if hasFlag(flags, bit) then return o, list[i].d end
        else
            local guid
            pcall(function() guid = o.guid end)
            local ptr = rawget(o, "truePointer") or rawget(o, "pointer")
            if type(guid) == "string" then
                -- Counted BEFORE the call, because after it the answer is
                -- cached either way and there is no telling what it cost.
                --
                -- "Cached" is NOT the same question as "free". A record whose
                -- title was never actually read is re-borrowed by the `force`
                -- path above -- that is the whole point of it -- so counting
                -- only uncached guids would let a bucket of units that never
                -- resolve pay an unbounded number of mouseover swaps per click
                -- while the budget sat at zero. The test is the same one
                -- TokenInfo uses to decide whether to do the work.
                local wasFresh = (not self:TokenCached(guid))
                    or (not self:TokenTitleTried(guid))
                -- force=true: this is an explicit lookup, not the render loop.
                local info = self:TokenInfo(ptr, guid, true)
                if wasFresh then fresh = fresh + 1 end
                local t = info and info.title
                if type(t) == "string" then
                    local lower = t:lower()
                    local matched = false
                    for _, kw in ipairs(titles) do
                        if lower:find(kw, 1, true) then matched = true break end
                    end
                    -- No policy: a title match is the answer, as it always was.
                    if matched and not policy then return o, list[i].d end
                    if policy then
                        if not matched and extraTitles then
                            for _, kw in ipairs(extraTitles) do
                                if lower:find(kw, 1, true) then matched = true break end
                            end
                        end
                        if matched and self.CANDIDATE_EXCLUDE then
                            for _, kw in ipairs(self.CANDIDATE_EXCLUDE) do
                                if lower:find(kw, 1, true) then matched = false break end
                            end
                        end
                        -- A CANDIDATE: not rejected, close enough to be worth
                        -- a guess, and inside this run's allowance.
                        local nm = list[i].nm
                        if matched and not (rejected and nm and rejected[nm])
                            and list[i].d <= (policy.maxDist or maxDist)
                            and self:_candidateAllowed(service, nm or guid, nm and o.name or nil, policy) then
                            return o, list[i].d, "candidate"
                        end
                    end
                end
                -- Checked AFTER the match test, so a hit on the last affordable
                -- candidate is still returned rather than thrown away.
                if wasFresh and outOfBudget() then
                    AA.Log:Debug("ObjectManager",
                        "nearest %s: stopped after %d of %d candidates (resolve budget), "
                        .. "so a match further out was not looked for.",
                        tostring(service), i, #list)
                    return nil
                end
            end
        end
    end
    return nil
end

function OM:NearestById(bucket, id)
    id = tonumber(id)
    if not id then return nil end
    return self:Nearest(bucket, function(o) return tonumber(o.id) == id end)
end

-- Flatten an object into plain values for logging, the agent bridge and the
-- panels. Every read is guarded: an object can despawn between two reads.
-- === TOKEN-RESOLVED ATTRIBUTES ===========================================
--
-- MEASURED 2026-07-30 on a Rogue at 3.2 yd -- and this corrects two earlier
-- wrong calls in this file's history:
--
--   UnitLevel(pointer)      -> 0        UnitClass(pointer)      -> nil
--   UnitExists(pointer)     -> false    ObjectName(pointer)     -> "Kid"
--   SetFocus(ptr); UnitLevel("focus") -> 90
--                  UnitClass("focus") -> "Rogue" / "ROGUE"
--                  UnitExists("focus") -> true
--
-- Every one of those reads is `secret=false`. So this was never a Secret
-- Values problem (an earlier note here blamed a "secret boolean" -- wrong) and
-- it is not a range problem (a second note blamed distance -- also wrong).
-- WoW's Unit* APIs simply DO NOT ACCEPT A RAW OBJECT POINTER. They need a unit
-- TOKEN, and SetFocus is how you mint one for an arbitrary object.
--
-- Which means V1's SetFocus-per-object was not legacy ugliness -- it was
-- load-bearing, and dropping it is what emptied the LV and CLASS columns.
-- V1's actual mistake was doing it for EVERY object EVERY 0.5s refresh.
--
-- So: do it once per GUID, cache forever (a level or class does not change
-- while you watch it), and budget how many resolve per refresh so the cost is
-- bounded no matter how many objects are in range. The focus is restored
-- afterwards so the player's own focus target is not stolen.
local tokenCache = {}
local RESOLVE_BUDGET = 3

-- "cache forever" above is true per GUID and WRONG per session. GUIDs are not
-- a finite set: every mob, player and gameobject that comes into scan range
-- mints a new key and nothing ever removed one, so this grew for as long as
-- the client stayed logged in.
--
-- COSTED, because a leak worth fixing has to be one worth measuring:
-- RESOLVE_BUDGET is 3 per pass on a 0.25s refresh (OM:Init), so at most 12
-- inserts a second, each a small record of 0-5 short strings -- order 350
-- bytes. That is ~4 KB/s, three orders of magnitude under the 1.4-2.4 MB/s
-- being hunted, so this is NOT that leak and must not be reported as it. But
-- it is ~14 MB an hour in an engine documented to run unattended for hours,
-- which is worth an O(1) bound.
--
-- WHY A FLUSH RATHER THAN AN LRU OR AN AGE SWEEP. Both need a timestamp per
-- record and a walk to use it, and eviction here is not free: a re-resolve
-- costs a SetFocus and comes out of the same 3-per-pass budget the negative
-- caching below exists to protect. A flush costs one comparison per insert,
-- refills only for what is actually in range now, and is self-throttling
-- because the budget caps the refill rate. At 12 inserts/s a full flush lands
-- at most every ~5.5 minutes and the working set (units on screen) is back
-- within a few passes.
local TOKEN_CACHE_MAX = 4000
local tokenCacheN = 0

-- === ACQUIRING A UNIT TOKEN WITHOUT DISTURBING THE PLAYER ================
--
-- WoW's Unit* APIs need a TOKEN and reject a raw pointer, so reading anything
-- about another unit means a token has to exist. MEASURED here: with nameplates
-- off and no target/focus/party, ZERO tokens were live -- 0 of 124 players and
-- 0 of 213 units were readable for free. So one has to be created; the only
-- real question is which, and how visibly.
--
--   SetFocus     creates a persistent FocusFrame in the player's UI. Loud.
--   SetMouseover transient, no UI element, and indistinguishable from the
--                mouse passing over a unit -- which happens constantly anyway.
--
-- MEASURED equivalent for reading: after SetMouseover(ptr) the mouseover token
-- returned name=Namyah, lv=90, class=PALADIN, auras=3 -- exactly what focus
-- gave -- and SetMouseover(0) released it cleanly with the player's focus never
-- touched. So mouseover it is.
--
-- A naturally-live token is preferred over creating one at all: if the unit
-- already happens to be the target, focus, a party member or on a nameplate,
-- that costs nothing and changes nothing.
local FREE_TOKENS
local function buildFreeTokens()
    if FREE_TOKENS then return FREE_TOKENS end
    FREE_TOKENS = { "target", "focus", "mouseover", "pet" }
    for i = 1, 4 do FREE_TOKENS[#FREE_TOKENS + 1] = "party" .. i end
    for i = 1, 5 do FREE_TOKENS[#FREE_TOKENS + 1] = "arena" .. i end
    for i = 1, 8 do FREE_TOKENS[#FREE_TOKENS + 1] = "boss" .. i end
    for i = 1, 40 do FREE_TOKENS[#FREE_TOKENS + 1] = "nameplate" .. i end
    return FREE_TOKENS
end

-- Run fn(token) with a token for this object, then put things back exactly as
-- they were. Returns whatever fn returns, or nil if no token could be had.
function OM:WithToken(ptr, guid, fn)
    if not ptr then return nil end

    -- 1. Already addressable? Then change nothing at all.
    if type(guid) == "string" then
        for _, tok in ipairs(buildFreeTokens()) do
            local ok, g = pcall(function()
                return AA.Unwrap and AA.Unwrap(UnitGUID(tok)) or UnitGUID(tok)
            end)
            if ok and g == guid then
                local okF, res = pcall(fn, tok)
                return okF and res or nil
            end
        end
    end

    -- 2. Borrow mouseover, then hand it back.
    if type(Host.SetMouseover) ~= "function" then return nil end
    local prev
    pcall(function() prev = Host.GetMouseover and Host.GetMouseover() end)

    local res
    pcall(function()
        Host.SetMouseover(ptr)
        if AA.SafeBool(false, function() return UnitExists("mouseover") end) then
            local okF, r = pcall(fn, "mouseover")
            if okF then res = r end
        end
    end)

    -- Restore unconditionally: leaving a borrowed mouseover set is exactly the
    -- kind of residue that makes a bot visible.
    pcall(function()
        if prev and prev ~= 0 then Host.SetMouseover(prev) else Host.SetMouseover(0) end
    end)
    return res
end

-- === THE <SUBNAME> IS LINE 2, AND ONLY LINE 2 ============================
--
-- A unit tooltip on this client reads:
--
--   [1] Gilshalan Windwalker
--   [2] <Flight Master>        <- the SUBNAME, when the unit has one
--   [3] Level 12 Night Elf
--   [4] Darnassus              <- the faction / home city
--
-- ...and when the unit has no subname, [2] IS the level line and everything
-- shifts up by one.
--
-- THIS USED TO WALK LINES 2..3 AND TAKE THE FIRST ONE NOT STARTING "Level".
-- MEASURED LIVE on classic_beta in Shadowglen, 2026-09-28, through this exact
-- path: Gilshalan Windwalker -- the Shadowglen FLIGHT MASTER -- came back with
-- title = "Darnassus". So did "Shadowglen Sentinel". The "^Level" skip walked
-- straight off the end of the subname slot and stored the FACTION line, which
-- can never match a SERVICE_TITLES keyword, and on this build the title is the
-- ONLY service signal in use (UnitNpcFlags is absent; NPCFlags is unmeasured on
-- classic, noted 2026-10-31) -- so Go To Nearest could not
-- find a flight master standing in front of it.
--
-- The same probe, same frame, on units that DO have a subname: Keina ->
-- "Bowyer", Janna Brightmoon -> "Clothier", Lyrai -> "General Supplies",
-- Shanda -> "Priest Trainer". Line 2 is the subname whenever there is one.
--
-- So: a "Level ..." on line 2 is the ANSWER, not a reason to keep looking --
-- it says this unit has no subname. Returning nil there is the honest read.
--
-- Line 3 is still tried for ONE case: line 2 present but EMPTY, which is a
-- blank spacer rather than a level line and therefore not an answer to
-- anything. That is the only walk this is allowed to do.
local function titleFromTooltipLines(lines)
    if type(lines) ~= "table" then return nil end
    local function textOf(ln)
        local txt = ln and (ln.leftText
            or (ln.args and ln.args[2] and ln.args[2].stringVal))
        if AA.Unwrap then txt = AA.Unwrap(txt) end
        return (type(txt) == "string") and txt or nil
    end

    local two = textOf(lines[2])
    if two ~= nil and two ~= "" then
        if two:find("^Level") then return nil end   -- no subname. Not a hint to walk on.
        return two
    end
    -- Line 2 was absent or blank. Only then is line 3 a candidate.
    local three = textOf(lines[3])
    if three and three ~= "" and not three:find("^Level") then return three end
    return nil
end
OM._titleFromTooltipLines = titleFromTooltipLines

-- Was the TITLE for this GUID ever actually READ, as opposed to never reached?
--
-- OM:WithToken can return without ever calling fn -- no free token matched the
-- guid, SetMouseover is absent, or UnitExists("mouseover") read false -- and fn
-- returns nothing either way, so TokenInfo cannot tell the two apart from the
-- return value. It used to cache `rec` regardless, and because the cache-hit
-- test is `if hit then`, an EMPTY table came back truthy forever after.
--
-- On classic_beta that is fatal rather than untidy: the title is the only
-- service signal there is, so one unlucky render-loop tick makes a banker
-- permanently invisible to NearestService with no way back short of /reload.
-- A nil is a question, and this turned it into a definite negative.
--
-- Kept OUT of `rec` on purpose -- rec flows into Describe() and the panels, and
-- a bookkeeping key in it would show up as an object attribute.
local tokenTitleTried = {}
function OM:TokenTitleTried(guid) return tokenTitleTried[guid] and true or false end
function OM:TokenCached(guid) return tokenCache[guid] ~= nil end

function OM:TokenInfo(ptr, guid, force)
    local hit = tokenCache[guid]
    -- A `force` call is an explicit user action ("find the nearest bank"), not
    -- the render loop, so it is allowed to retry a record whose title was never
    -- actually read. It is NOT allowed to retry one that was read and came back
    -- without a subname: that is a measured answer, and re-reading it every
    -- click would be the unbounded scan this budget exists to prevent.
    if hit and not (force and not tokenTitleTried[guid]) then
        -- Return nil for an empty record, exactly as the resolve path below
        -- does. These two used to disagree, which is how `{}` became a truthy
        -- "this unit offers no service".
        return next(hit) and hit or nil
    end
    -- `force` bypasses the per-pass budget. The budget exists so a continuously
    -- rendering list cannot stall the client; an explicit user action like
    -- "find the nearest bank" is not that, and waiting ~7s for a trickle of 3
    -- resolves per pass would make it feel broken.
    if not ptr or (not force and self._resolvedThisPass >= RESOLVE_BUDGET) then return nil end
    
    self._resolvedThisPass = self._resolvedThisPass + 1

    local rec = {}
    local sawTooltip = false
    -- === DID THE BORROW ACTUALLY HAPPEN? =================================
    --
    -- WithToken returns WITHOUT EVER CALLING fn on transient conditions -- no
    -- SetMouseover, or UnitExists("mouseover") reading false -- and fn returns
    -- nothing, so its return value cannot tell "ran and found nothing" apart
    -- from "never ran". Without this flag both look identical and an empty rec
    -- gets cached either way.
    --
    -- THE FORCE PATH WAS ALREADY SAFE and that is why this was not noticed:
    -- NearestService passes force=true (:943) and the tokenTitleTried escape
    -- lets it retry a record whose title was never read. The RENDER path
    -- (Describe, :1897) passes no force, so for it a single failed borrow cached
    -- `{}` and every later call returned early with nil -- that unit's level,
    -- class and race blank for the rest of the session.
    --
    -- Same shape and same fix as aa/systems/quest_engine.lua's mobQuestTitles:
    -- "Cache ONLY a confirmed answer. A borrow that never happened leaves the
    -- entry absent so the next tick tries again." The per-pass budget is what
    -- bounds the retrying.
    local ran = false
    self:WithToken(ptr, guid, function(tok)
        ran = true
        local lv = AA.UnwrapNum and AA.UnwrapNum(UnitLevel(tok))
        if type(lv) == "number" and lv > 0 then rec.level = lv end
        local _, eng = UnitClass(tok)
        eng = AA.Unwrap and AA.Unwrap(eng) or eng
        if type(eng) == "string" and eng ~= "" then rec.class = eng end
        local _, race = UnitRace(tok)
        race = AA.Unwrap and AA.Unwrap(race) or race
        if type(race) == "string" and race ~= "" then rec.race = race end
        local cl = AA.Unwrap and AA.Unwrap(UnitClassification(tok))
        if type(cl) == "string" and cl ~= "" then rec.classification = cl end

        -- TITLE -- the <Banker> / <Innkeeper> subtitle. UnitNpcFlags is absent
        -- (the boot report lists it alongside GetMapID and ObjectRawRotation).
        -- CORRECTED 2026-10-31: that does not make the bitmask unreadable. Retail
        -- reads it with NPCFlags (see OM:UnitNpcFlags), so the title is retail's
        -- fallback. Classic is unmeasured and identifies service NPCs by title.
        -- The title comes from the same token we already hold, so it costs
        -- nothing extra here.
        if C_TooltipInfo and C_TooltipInfo.GetUnit then
            local data = C_TooltipInfo.GetUnit(tok)
            if AA.Unwrap then data = AA.Unwrap(data) end
            if type(data) == "table" and type(data.lines) == "table" then
                -- The tooltip produced lines, so the title question was ASKED
                -- and answered -- even if the answer is "this unit has no
                -- subname". That is what stops `force` re-reading it forever.
                if data.lines[1] ~= nil then sawTooltip = true end
                rec.title = titleFromTooltipLines(data.lines)
            end
        end
    end)
    if sawTooltip then tokenTitleTried[guid] = true end


    -- Cache the NEGATIVE too. The comment here used to say exactly this while
    -- the code only cached when `next(rec)` was non-nil -- so anything that
    -- resolved to nothing (an areatrigger, a gameobject, anything without unit
    -- data) was retried on every single pass and quietly ate the 3-per-pass
    -- budget forever, starving the units that CAN resolve.
    if tokenCache[guid] == nil then
        tokenCacheN = tokenCacheN + 1
        if tokenCacheN > TOKEN_CACHE_MAX then
            -- See TOKEN_CACHE_MAX above. Debug, not Info: a cache generation
            -- rolling over is housekeeping, not something a paying customer
            -- mid-arena wants in chat.
            tokenCache = {}
            tokenCacheN = 1
            -- The "was the title ever read" set is keyed by the SAME guids and
            -- has to roll over with them, or it leaks for as long as the cache
            -- it shadows does not.
            tokenTitleTried = {}
            AA.Log:Debug("ObjectManager", "token cache flushed at %d entries", TOKEN_CACHE_MAX)
        end
    end
    -- A borrow that never happened is NOT an answer, so it is not remembered.
    -- A borrow that ran and found nothing IS one, and is -- see the note above
    -- about starving the budget on units that can never resolve.
    if ran then tokenCache[guid] = rec end
    return next(rec) and rec or nil
end

function OM:ClearTokenCache() tokenCache = {} tokenCacheN = 0 tokenTitleTried = {} end

-- === AREATRIGGER NAMING ==================================================
--
-- AreaTriggers carry a genuinely EMPTY `name` (measured), so every one of them
-- rendered as "?". Their `creator` is nil too, so an earlier fallback through
-- the caster was never going to work.
--
-- The identity is in the GUID. Measured live:
--
--   AreaTrigger-0-4238-0-28865-38618-00006B5CA6
--   [1]         [2] [3]  [4] [5]   [6]   [7]
--                                   ^ this is the id
--
-- Field 6 of a WoW AreaTrigger GUID is the SPELL that created it, which means
-- the client can name it -- we are not limited to a curated table.
--
-- Three sources, best first:
--   1. AA.Engine.id.trigger -- the engine's own curated map (16 PvP entries, name ->
--      spellId: CONSECRATION=26573, DEATH_AND_DECAY=43265, RING_OF_FROST=44199
--      ...). Inverted once and cached. These give the nicest labels and are the
--      ones that matter in arena.
--   2. the client's own spell name for that id -- covers everything else,
--      including ambient city triggers like 38618 which no PvP table lists.
--   3. "AreaTrigger #<id>" so a row is never a bare "?" again.
local triggerNames        -- id -> friendly name, built lazily

local function buildTriggerNames()
    if triggerNames then return triggerNames end
    triggerNames = {}
    local LN = AA.Engine
    local src = LN and LN.id and LN.id.trigger
    if type(src) == "table" then
        for constName, id in pairs(src) do
            id = tonumber(id)
            if id then
                -- CONSECRATION_2 -> "Consecration 2"
                local pretty = tostring(constName):gsub("_", " "):lower()
                pretty = pretty:gsub("(%a)([%w]*)", function(a, b) return a:upper() .. b end)
                triggerNames[id] = pretty
            end
        end
    end
    return triggerNames
end

local function spellNameFor(id)
    local hit = spellNameCache[id]
    if hit ~= nil then return (hit ~= false) and hit or nil end
    local nm
    pcall(function()
        if C_Spell and C_Spell.GetSpellName then
            nm = C_Spell.GetSpellName(id)
        elseif GetSpellInfo then
            nm = GetSpellInfo(id)
        end
        if AA.Unwrap then nm = AA.Unwrap(nm) end
    end)
    if type(nm) ~= "string" or nm == "" then nm = nil end
    spellNameCache[id] = nm or false
    return nm
end

-- === LEARNING TRIGGER NAMES AT RUNTIME -- LAST RESORT, ALWAYS A GUESS ====
--
-- HISTORY, corrected. This layer was written when the offline route looked
-- exhausted: field 6 is not a spell id (Blizzard 190356 never appeared) and not
-- an AreaTrigger.db2 id (3663 rows, 45..10527 -- 9397, 41813 and 38618 all
-- absent), and the AreaTriggerCreateProperties extract in hand at the time was
-- 146 rows of a table with thousands. That last point was an EXTRACT problem,
-- not a data problem: the SpellEffect join later produced
-- aa/data/areatrigger_names.lua (13282 entries) and it resolves field 6
-- deterministically. So the premise "nothing we hold offline can name these" is
-- no longer true, and the DB2 table is now consulted FIRST in TriggerName.
--
-- WHAT IS LEFT FOR THIS LAYER, and why it stays: ids DB2 has no row for. That
-- set shrank on 2026-09-05 when the join widened past Effect=179 to also take
-- Effect=353 and EffectAura=395 -- of the three ids named here, 9397 now
-- resolves to "Battle Pet Transform" and 38618 to "Erratic Rift", leaving only
-- 41813 unnamed. For whatever is still missing, "you cast Sunfire a moment ago"
-- is a lead worth keeping in a diagnostic dump.
--
-- WHAT IT CAN NEVER BE: an identification. It attributes a trigger to whatever
-- the PLAYER cast in a 2.5s window, so it can only ever name the player's OWN
-- casts -- never an enemy AoE, which is the case that matters. And it demonstr-
-- ably mis-fires: in the owner's live profiles the same id is stored as
-- "Sunfire" on one character and "Skyward Ascent" on another, with ambient city
-- triggers named after mounts and enchants. Everything it produces is therefore
-- marked as a guess downstream (LEARNED_MARK, below) and TriggerSpell ignores it
-- outright.
--
-- Rules kept deliberately strict, because a wrong learned name is worse than
-- no name and it would persist:
--   * only learn from the PLAYER's own casts -- we know exactly what was cast
--   * only when EXACTLY ONE cast is in the window, so a multi-cast moment
--     never guesses
--   * never overwrite an existing mapping
--   * store the spell id alongside the name so every entry is auditable
local recentCasts = {}
local LEARN_WINDOW = 2.5

local function cfgTriggerKey(id) return "objects.trigger_names." .. tostring(id) end

function OM:NoteCast(spellId, spellName)
    if type(spellName) ~= "string" or spellName == "" then return end
    local now = GetTime()
    recentCasts[#recentCasts + 1] = { id = spellId, name = spellName, at = now }
    -- Drop anything outside the window so the "exactly one" test stays honest.
    local keep = {}
    for i = 1, #recentCasts do
        if (now - recentCasts[i].at) <= LEARN_WINDOW then keep[#keep + 1] = recentCasts[i] end
    end
    recentCasts = keep
end

function OM:LearnTrigger(id)
    if AA.Config:Get(cfgTriggerKey(id), nil) then return nil end
    local now = GetTime()
    local match, count = nil, 0
    for i = 1, #recentCasts do
        if (now - recentCasts[i].at) <= LEARN_WINDOW then
            count = count + 1
            match = recentCasts[i]
        end
    end
    -- Exactly one candidate, or we do not guess.
    if count ~= 1 or not match then return nil end
    AA.Config:Set(cfgTriggerKey(id), match.name)
    AA.Config:Set(cfgTriggerKey(id) .. "_spell", match.id)
    -- Debug, not Info: this is a GUESS about a diagnostic id (see the honesty
    -- block above LEARNED_MARK). A paying customer mid-key does not want
    -- "LEARNED areatrigger 12345 = 'Sunfire'" in chat, and the structured ring
    -- keeps Debug lines regardless (aa/core/logging.lua, WHICH LEVEL header).
    AA.Log:Debug("Trigger", "learned areatrigger %d = '%s' (spell %s), a guess",
        id, match.name, tostring(match.id))
    return match.name
end

function OM:ForgetTriggerNames()
    AA.Config:Set("objects.trigger_names", {})
    AA.Log:Info("Trigger", "learned areatrigger names cleared.")
end

-- === ONE PARSER FOR GUID FIELD 6 =========================================
--
-- SETTLED 2026-07-30 (see the evidence block at the bottom of TriggerName, and
-- MD/02-engine/v2-systems.md [V2SYS-2.4]): field 6 of an AreaTrigger GUID is the
-- AreaTriggerCreateProperties id -- NOT a spell id, NOT an AreaTrigger.db2 id.
--
-- TriggerName and TriggerSpell both go through here so the two can never end up
-- reading different fields. No table is built: the old fields[] array cost one
-- allocation per call and TriggerSpell is called per in-range trigger per frame
-- (the same churn the mplus-danger plugin was profiled for on 2026-09-03,
-- aa/scripts/mplus-danger/script.lua:113-117). Iteration is byte-identical to
-- the old `for part in guid:gmatch("[^-]+")` + fields[6], empty-field skipping
-- included, so behaviour is unchanged.
local function triggerPropsId(guid)
    if type(guid) ~= "string" then return nil end
    if not guid:find("^AreaTrigger") then return nil end
    local n = 0
    for part in guid:gmatch("[^-]+") do
        n = n + 1
        if n == 6 then return tonumber(part) end
    end
    return nil
end

-- NO CreateProperties -> spell LOOKUP LIVES HERE ANY MORE.
--
-- aa/data/areatrigger_names.lua maps a CreateProperties id to {spellName,
-- spellId}, and its comment used to claim the join was "deterministic in both
-- directions". MEASURED AGAINST LIVE TRIGGERS 2026-09-05 it scored 0 right,
-- 1 WRONG, 4 absent: the id the client reports at runtime and the id in DB2's
-- Effect-179 row collide numerically WITHOUT corresponding, so f6=20401 looked
-- up as "Anima Fountain" when the object itself said "Sanctified Ground".
--
-- The lookup was removed rather than demoted (owner's ruling): the LIVE read
-- returns a SPELL ID, and every other table we own is already keyed by spell
-- id -- areatrigger_shapes, areatrigger_effects, lists_areatriggers -- while
-- C_Spell.GetSpellInfo supplies the name. The CreateProperties id was only ever
-- a broken bridge to a key we now get directly.
--
-- The FILE is still loaded: aa/systems/danger.lua:300 builds a spellId -> name
-- reverse index from it, and THAT direction is sound. The {name, spellId} pair
-- came straight out of DB2 and is correct; only which CreateProperties id it
-- was filed under was wrong.

-- === THE LEARNED LAYER IS A GUESS, AND SAYS SO ===========================
--
-- LearnTrigger attributes a trigger to whatever the PLAYER cast in the last
-- 2.5s. That is a correlation, not an identification, and it is provably wrong
-- in the owner's own saved profiles: the SAME trigger id is stored as "Sunfire"
-- on one character and "Skyward Ascent" on another, and ambient city triggers
-- came out named after mounts and enchants.
--
-- It is also structurally incapable of the job that matters: it can only ever
-- name the player's OWN casts, so it can never identify an enemy AoE.
--
-- It is NOT removed -- it only runs after the DB2 lookup missed (OM:_noteTrigger
-- learns only when source == "id-only"), and for an id DB2 does not carry a
-- plausible label still beats "AreaTrigger #12345" in a diagnostic dump. What
-- changes is that it can no longer be MISTAKEN for the deterministic answer:
--   * DB2 is consulted FIRST, so a real answer always wins over a guess.
--   * a learned label is rendered with LEARNED_MARK and reported with the
--     source "learned-guess", so every dump/panel/log line carries the caveat.
--   * TriggerSpell ignores learned data ENTIRELY. The learned spell id is the
--     player's cast, not the trigger's creator, so feeding it to the avoid list
--     would make the bot dodge its own Consecration under a wrong name.
local LEARNED_MARK = "? (guess)"

-- Spell id for an areatrigger GUID, from the deterministic DB2 join only.
-- Returns spellId, spellName -- or nil when field 6 is unparseable or absent
-- from the table.
--
-- WHY THIS EXISTS: trigger.id is NOT a spell id on this build. getIdHelper
-- (aa/ported/utils/objects.lua:1334-1347) tries ObjectID(ptr) first and only
-- falls back to AreaTriggerSpell(ptr).spellID2 when that returns 0 -- and
-- MEASURED live on this build, AreaTriggerSpell does not exist while ObjectID
-- returns a VISUAL id (135842816 came back for three different triggers). So
-- nothing keyed on trigger.id can ever match a spell-id table such as
-- aa/data/lists_areatriggers.lua. The GUID can.
-- ===========================================================================
-- THE LIVE READ -- the object carries its own spell id, and the static table
-- effectively does not work.
--
-- MEASURED IN GAME, 2026-09-05, build 12.1.0.69587, four live triggers:
--
--   GUID field 6   ObjectField(h, 0x270, 3)   name                     duration
--   9228           26573                      Consecration             12000 ms
--   10698          204019                     Blessed Hammer            5000 ms
--   10698          204019                     Blessed Hammer            5000 ms
--   41813          1266701                    Alnscorned Manifestation 12000 ms
--
--   STATIC LOOKUPS THROUGH aa/data/areatrigger_names.lua: 0 of 4.
--   LIVE READS:                                           4 of 4.
--
-- All three field-6 values MISS the 13,282-row table. The CreateProperties id
-- the client reports at RUNTIME is not the one carried in the spell's Effect
-- 179 row in DB2, which is why 12740 (Frozen Orb), 3678 (Volley) and 4744
-- (Solar Beam) were never findable and why no regeneration could have fixed
-- it. The table is kept as a FALLBACK, not as the answer.
--
-- CROSS-VALIDATED, not just plausible: the duration dword at 0x258 read 12000
-- for Consecration, and aa/data/areatrigger_effects.lua independently carries
-- dur=12 for spell 26573. Two unrelated sources agreeing.
--
-- OFFSETS ARE NOT HARDCODED. 0x270 is a SEED, not a constant -- field layout is
-- exactly what moves between builds ([DB2-10.1]: 8 tables changed layoutHash in
-- one bump). calibrateSpellOffset scans a window and accepts an offset only
-- when the dword there RESOLVES TO A REAL SPELL NAME, which is proof in a way
-- that a plausible-looking integer is not. The winning offset is cached and
-- re-derived automatically the first time it stops resolving.
--
-- Re-derive after a patch with tools/probes/areatrigger_identity_probe.lua.
-- ===========================================================================
local SPELL_OFF_SEED  = 0x270   -- measured 2026-09-05; a starting guess only
local SPELL_OFF_FROM  = 0x240   -- window searched when the seed stops working
local SPELL_OFF_TO    = 0x2A0
local SPELL_ID_MAX    = 6000000 -- above any live spell id on this build
local spellOffset     = nil     -- calibrated lazily, then reused
local spellOffsetBad  = 0       -- consecutive failures at the cached offset

-- Read a dword and, in the SAME pcall, prove it names a spell. A value that
-- merely looks like a spell id is not evidence; one that resolves is.
local function spellAt(handle, off)
    local ok, id, name = pcall(function()
        local v = Host.ObjectField(handle, off, 3)
        if type(v) ~= "number" or v <= 0 or v > SPELL_ID_MAX then return nil end
        local info = C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo(v)
        local n = info and info.name
        -- LAUNDER BEFORE COMPARING. Under ForceTaint_Strong a returned field can
        -- be a SECRET string, and `n == ""` on one THROWS. Inside this pcall that
        -- would be caught -- but the failure is then indistinguishable from "no
        -- such spell", so the identification would go SILENTLY dead rather than
        -- loudly wrong. Measured cost of getting this wrong elsewhere the same
        -- day: 3,411 errors from an unlaundered aura field
        -- (aa/scripts/mplus-danger/script.lua, the _auraId block).
        if AA.Unwrap then n = AA.Unwrap(n) end
        if type(n) ~= "string" or n == "" then return nil end
        return v, n
    end)
    if not ok then return nil end
    return id, name
end

-- TWO PASSES, and the order matters.
--
-- SpellID and SpellForVisuals sit ADJACENT on the object and carry the SAME
-- value whenever a spell has no separate visual spell. Measured 2026-09-05:
--   0x270 = 1232285 (Efflorescence)   0x274 = 1232285 (Efflorescence)
-- A pair of adjacent dwords that BOTH resolve to the same real spell is far
-- stronger evidence than a lone dword that merely resolves -- inside a 0x60
-- window plenty of values will name SOME spell by coincidence (the sweep in
-- tools/probes/areatrigger_identity_probe.lua turned up "Healing Potion",
-- "Word of Recall (OLD)" and "Attack Power 40" that way, all garbage).
--
-- So: look for the adjacent pair first, and only fall back to a single
-- resolving dword if no pair exists. Getting this backwards would let a
-- coincidence win over the real field.
local function calibrateSpellOffset(handle)
    for off = SPELL_OFF_FROM, SPELL_OFF_TO, 4 do
        local id, name = spellAt(handle, off)
        if id then
            local id2 = spellAt(handle, off + 4)
            if id2 == id then return off, id, name, "pair" end
        end
    end
    for off = SPELL_OFF_FROM, SPELL_OFF_TO, 4 do
        local id, name = spellAt(handle, off)
        if id then return off, id, name, "single" end
    end
    return nil
end

-- Live spell id for a trigger OBJECT (not a guid). nil means "could not read",
-- never "no spell" -- callers fall through to the DB2 table.
function OM:LiveTriggerSpell(obj)
    if type(ObjectField) ~= "function" then return nil end
    local handle = obj
    if type(obj) == "table" then
        handle = rawget(obj, "truePointer") or rawget(obj, "pointer")
    end
    if not handle then return nil end

    local off = spellOffset or SPELL_OFF_SEED
    local id, name = spellAt(handle, off)
    if id then
        spellOffset, spellOffsetBad = off, 0
        return id, name
    end

    -- Two strikes before rescanning: one trigger type can legitimately carry a
    -- zero there without the layout having moved.
    spellOffsetBad = spellOffsetBad + 1
    if spellOffset and spellOffsetBad < 2 then return nil end

    local found, fid, fname, how = calibrateSpellOffset(handle)
    if found then
        if found ~= spellOffset then
            -- how == "single" means no adjacent SpellID/SpellForVisuals pair was
            -- found, so this offset is a weaker inference. Logged so a bad
            -- recalibration after a patch is visible in the ring rather than
            -- silently producing confident wrong names.
            AA.Log:Debug("OM", "areatrigger spell offset calibrated to 0x%X (%d %s) via %s",
                found, fid, tostring(fname), tostring(how))
        end
        spellOffset, spellOffsetBad = found, 0
        return fid, fname
    end
    return nil
end

-- The CALIBRATED spell offset, or nil when nothing has locked one yet.
--
-- Exposed for two readers and neither of them is allowed to do arithmetic on
-- it. AA.Danger's radius calibration uses it to ANCHOR its own sweep window --
-- BoundsRadius2D sits somewhere past SpellID in the same update-field block, so
-- searching around the one offset we have actually measured is smaller and
-- build-relative rather than absolute. tools/probes/areatrigger_radius_probe.lua
-- prints it so a human can see what the runtime believes.
--
-- IT IS AN ANCHOR, NOT A BASE. Deriving the radius offset from this one by
-- adding a constant is exactly the confident-wrong-number failure the block
-- above exists to prevent: the field block is not uniform (Caster is a 16-byte
-- GUID) and update-field INDEX is not byte offset.
function OM:TriggerSpellOffset()
    return spellOffset
end

function OM:TriggerSpell(guid, obj)
    -- LIVE FIRST. Measured 4/4 against the table's 0/4 -- see the block above.
    if obj then
        local liveId, liveName = self:LiveTriggerSpell(obj)
        if liveId then return liveId, liveName, "live" end
    end

    -- NO DB2 FALLBACK. Dropped on the owner's ruling, 2026-09-05, on the
    -- measurement: against LIVE triggers the guid join scored 0 right, 1 WRONG
    -- (f6=20401 -> "Anima Fountain" when the object says "Sanctified Ground"),
    -- 4 absent. This function's consumer is AoE AVOIDANCE, where a wrong spell
    -- id keys a wrong curated radius and walks us into damage. An unidentified
    -- trigger is merely not avoided; a MISidentified one is avoided wrongly, and
    -- can be treated as a harmless zone we are happy to stand in.
    --
    -- Nothing of value is lost, and that is the structural point: the LIVE read
    -- returns a SPELL ID, and every other table we own is already keyed by
    -- spell id -- areatrigger_shapes (geometry), areatrigger_effects (damage,
    -- period, duration, school), lists_areatriggers (the curated set). The
    -- CreateProperties id was only ever a broken bridge to a key we now get
    -- directly, and the client's own C_Spell.GetSpellInfo supplies the name.
    return nil
end

function OM:TriggerName(guid, obj)
    local id = triggerPropsId(guid)
    if not id then return nil end

    -- LIVE FIRST, above both the DB2 table and the learned guess. VERIFIED in
    -- game 2026-09-05: the Silvermoon trigger with field 6 = 41813 displayed as
    -- "Medal of Conquest? (guess)" -- the learned layer's own 2.5s correlation,
    -- and WRONG. Reading the object gives 1266701 "Alnscorned Manifestation",
    -- which aa/data/areatrigger_names.lua does carry, but under a DIFFERENT
    -- CreateProperties id (40575), so the guid join could never reach it.
    -- Measured 0/4 static vs 4/4 live -- see THE LIVE READ block above.
    if obj then
        local liveId, liveName = self:LiveTriggerSpell(obj)
        if liveId and type(liveName) == "string" and liveName ~= "" then
            return liveName, "live"
        end
    end

    -- DETERMINISTIC FIRST. The DB2 join is proven both directions: 4658 ->
    -- Blizzard (190356), and the trigger that would not die, 38618 -> "Erratic
    -- Rift" (1243941) -- an ambient Silvermoon effect, which is exactly what its
    -- behaviour said it was and nothing like the "Whirlwind" the old spell-id
    -- guess produced.
    --
    -- It does NOT cover everything: 9397 and 41813 are absent, so some triggers
    -- are created by something other than a spell effect in DB2. The learned
    -- layer below fills those, and this table means it only has to.
    -- NO DB2 NAME EITHER. Same ruling, same measurement: 0 right, 1 wrong,
    -- 4 absent against live triggers. A name filed under the wrong id is not a
    -- weaker answer, it is a different trigger's answer -- "Anima Fountain" for
    -- something that is actually Sanctified Ground. Marking it as a guess was
    -- the half-measure; the owner's call is to stop showing it at all.
    --
    -- What remains below is the LEARNED layer (a live correlation, marked) and
    -- then the bare "AreaTrigger #N", which is honest. The live read above
    -- covers the real cases: 5/5 in measurement.

    -- A GUESS, and labelled as one -- see the LEARNED_MARK block above.
    local learned = AA.Config:Get(cfgTriggerKey(id), nil)
    if type(learned) == "string" and learned ~= "" then
        return learned .. LEARNED_MARK, "learned-guess"
    end

    -- AA.Engine.id.trigger maps names to SPELL ids, and field 6 is NOT a spell id
    -- (proven below), so this lookup can never legitimately hit. Kept only so
    -- the mapping table has one obvious home if a real id->name source lands.
    local curated = buildTriggerNames()[id]
    if curated then return curated, "curated" end

    -- === SETTLED 2026-07-30: FIELD 6 IS NOT A SPELL ID ===================
    --
    -- A Blizzard (spell 190356) was cast and captured. 190356 appears NOWHERE.
    -- What appeared, across the exact 6 seconds of its duration:
    --
    --   f6=41813  named "Attack Power 40"   <- this IS the Blizzard
    --   f6=38618  named "Whirlwind"         <- ambient, present before + after
    --   f6=9397   no spell name at all
    --
    -- So field 6 is NOT the creating spell, and running it through a spell-name
    -- lookup produced confident nonsense: "Attack Power 40" was Blizzard the
    -- whole time, and the "Whirlwind" that supposedly would not die was an
    -- ambient city trigger wearing a wrong label.
    --
    -- The spell-name fallback is therefore GONE rather than annotated. A name
    -- that is wrong is worse than no name -- it invites decisions based on it,
    -- and this project has already shipped twice on guessed ids and reverted
    -- both times. An honest "#41813" is a lead; "Attack Power 40" is a trap.
    --
    -- The offline DB2 join above is the real fix and it landed; this line is
    -- what is left when even that misses.
    return ("AreaTrigger #%d"):format(id), "id-only"
end

-- One line the first time each trigger GUID is seen. This is the evidence that
-- settles the question above, gathered passively while playing rather than by
-- staging a test.
local loggedTriggers = {}
local triggerFirstSeen = {}

-- Every distinct areatrigger seen this session, newest last. Kept so a cast can
-- be made and the result read afterwards, rather than needing the log open at
-- the exact moment -- these things live for seconds.
OM.triggerLog = {}

-- === THESE TABLES MUST BE SWEPT ===========================================
--
-- Every ground effect mints a FRESH areatrigger GUID -- Consecration, Death and
-- Decay, Blizzard, Ring of Frost, cast by anyone nearby -- so in a raid or a
-- battleground this is high-frequency growth with no natural ceiling, and the
-- engine is expected to run unattended for hours. Nothing here was ever
-- deleted: TriggerStale only IGNORES old entries, it does not remove them.
--
-- Swept on the same threshold TriggerStale already judges by, and the log is
-- capped, so the memory is bounded by what is recent rather than by how long
-- the session has been up.
local TRIGGER_LOG_MAX = 400
local lastTriggerSweep = 0

local function sweepTriggers(now)
    if (now - lastTriggerSweep) < 30 then return end
    lastTriggerSweep = now

    local maxAge = AA.Config:Get("objects.trigger_max_age", 60)
    if type(maxAge) ~= "number" or maxAge <= 0 then maxAge = 60 end
    -- Generous margin over the staleness threshold: this is a memory sweep,
    -- not the staleness test, and evicting something a caller is still asking
    -- about would turn a leak fix into a correctness bug.
    local cutoff = now - (maxAge * 4)

    for guid, first in pairs(triggerFirstSeen) do
        if first < cutoff then
            triggerFirstSeen[guid] = nil
            loggedTriggers[guid] = nil
        end
    end

    -- Ring the log down to the newest TRIGGER_LOG_MAX, preserving order.
    local log = OM.triggerLog
    local n = #log
    if n > TRIGGER_LOG_MAX then
        local drop = n - TRIGGER_LOG_MAX
        for i = 1, TRIGGER_LOG_MAX do log[i] = log[i + drop] end
        for i = TRIGGER_LOG_MAX + 1, n do log[i] = nil end
    end
end

function OM:_noteTrigger(guid, label, source, ptr)
    if not guid then return end
    local tnow = GetTime()
    sweepTriggers(tnow)
    if not triggerFirstSeen[guid] then triggerFirstSeen[guid] = tnow end
    if loggedTriggers[guid] then return end
    loggedTriggers[guid] = true

    -- Full field breakdown, because WHICH field carries the identity is exactly
    -- what is in question. "Attack Power 40" coming back for a real trigger is
    -- strong evidence field 6 is NOT the creating spell -- no areatrigger is
    -- made by a stat buff -- so record everything and decide from data.
    local fields = {}
    for part in tostring(guid):gmatch("[^-]+") do fields[#fields + 1] = part end
    local objId
    if ptr and type(Host.ObjectId) == "function" then
        local ok, v = pcall(Host.ObjectId, ptr)
        if ok then objId = v end
    end

    -- A trigger we cannot name is the moment to try to LEARN it: it has just
    -- appeared, so if the player cast something a moment ago, that cast made it.
    if source == "id-only" then
        local id = tonumber(fields[6])
        if id then
            local learnt = OM:LearnTrigger(id)
            if learnt then label = learnt; source = "learned" end
        end
    end

    local rec = {
        guid = guid, label = label, source = source,
        f5 = fields[5], f6 = fields[6], f7 = fields[7],
        objectId = objId, at = GetTime(),
    }
    OM.triggerLog[#OM.triggerLog + 1] = rec

    -- COMMENTED OUT 2026-07-30 -- the investigation it existed for is CLOSED.
    --
    -- It was raised to Info deliberately while working out what GUID field 6
    -- is, and it did its job: it produced the capture that proved field 6 is
    -- the AreaTriggerCreateProperties id, not a spell id. With the DB2 table
    -- and the learned layer both in, every trigger now resolves through a
    -- verified path and this line is pure noise in a city.
    --
    -- The DATA is still collected above (OM.triggerLog) and readable on demand
    -- with OM:DumpTriggers(), so re-opening the question costs nothing -- only
    -- the per-trigger chat spam is gone. Uncomment if field 6 ever needs
    -- re-deriving on a new build.
    -- AA.Log:Info("Trigger", "NEW %s | f5=%s f6=%s objectId=%s | named '%s' (%s)",
    --     tostring(fields[7] or "?"), tostring(fields[5]), tostring(fields[6]),
    --     tostring(objId), tostring(label), tostring(source))
end

-- Dump what has been seen. Call after casting a known ground AoE.
function OM:DumpTriggers()
    local out = {}
    for i = 1, #self.triggerLog do
        local r = self.triggerLog[i]
        out[#out + 1] = ("%2d. f6=%-8s objectId=%-12s '%s' [%s]")
            :format(i, tostring(r.f6), tostring(r.objectId),
                tostring(r.label), tostring(r.source))
    end
    return table.concat(out, "\n")
end

-- How long this trigger has been continuously visible, in seconds.
function OM:TriggerAge(guid)
    local t = guid and triggerFirstSeen[guid]
    return t and (GetTime() - t) or nil
end

-- === STALE AREATRIGGERS ==================================================
--
-- The engine DOES NOTHING ABOUT THIS -- checked, not assumed. Its areaTriggers list
-- is `processObjectTypes({ 11 })` (utils/unit.lua:757-766): take object type 11
-- from the unlocker's object manager, wrap each one, done. No duration, no age,
-- no liveness test. It trusts the object manager completely.
--
-- Which is fine for them, because their consumers are AoE-avoidance checks that
-- run against whatever is there right now. It is NOT fine for a browsable list,
-- where a trigger the client never evicts sits on screen forever -- observed
-- with one whose GUID was unchanged across every sample and which had long
-- since visibly dissipated, with ObjectExists still returning true.
--
-- So the age-out is OURS and is deliberately a DISPLAY heuristic, not a claim
-- about the object. Real combat ground effects are short: Consecration 12s,
-- Death and Decay 10s, Ring of Frost 10s, Blizzard 8s. 60s is well clear of
-- all of them, so anything older is either ambient world scenery or an entry
-- the client has not cleaned up -- neither of which belongs in the list.
function OM:TriggerStale(guid)
    local age = self:TriggerAge(guid)
    if not age then return false end
    local maxAge = AA.Config:Get("objects.trigger_max_age", 60)
    if maxAge <= 0 then return false end     -- 0 disables the age-out entirely
    return age > maxAge
end

function OM:Describe(o)
    if not o then return nil end
    local function get(field, default)
        local ok, v = pcall(function() return o[field] end)
        if not ok then return default end
        if AA.Unwrap then
            local okU, u = pcall(AA.Unwrap, v)
            if okU then v = u end
        end
        if v == nil then return default end
        return v
    end
    local x, y, z
    pcall(function() x, y, z = o.position() end)

    -- LEVEL and CLASS come from the TOKEN cache below, not from the pointer.
    --
    -- MEASURED 2026-07-30 on a real player at 182 yd: name="Keko", hp=100,
    -- guid valid, truePointer valid -- but `exists` reads FALSE. The engine's class
    -- handler (objects.lua:4013) returns the literal "UNKNOWN" when
    -- `not unit['exists']`, and level degrades to 0 the same way. That is why
    -- the panel showed every player as UNKNOWN / level "-".
    --
    -- `exists` is a SECRET BOOLEAN, and per the charter booleans genuinely
    -- cannot be laundered -- secretunwrap gives nothing back, so it fails to
    -- false and poisons every attribute gated on it. Numbers and strings CAN be
    -- laundered, so level and class are read natively through the pointer and
    -- run through AA.UnwrapNum / AA.Unwrap instead. This is the charter's rule
    -- applied exactly: launder what can be laundered, never scrub to a default
    -- when the real value is obtainable.
    local ptr = rawget(o, "truePointer") or rawget(o, "pointer")
    local guid = get("guid", nil)
    local info = (type(guid) == "string") and OM:TokenInfo(ptr, guid) or nil
    local level = (info and info.level) or 0
    local class = info and info.class or nil
    if level == 0 then
        local fallback = get("level", 0)
        if type(fallback) == "number" and fallback > 0 then level = fallback end
    end

    local name = get("name", nil)
    if (name == nil or name == "" or name == "?") then
        local g = get("guid", nil)
        -- `ptr` is the raw handle; LiveTriggerSpell takes either it or a
        -- wrapped object, so the live read is reachable here too.
        local label, source = OM:TriggerName(g, ptr)
        if label then
            name = label
            OM:_noteTrigger(g, label, source, ptr)
        end
    end

    -- Raw NilName readers, straight off the pointer. GameObjectType is
    -- documented as unique to GameObjects and distinct from ObjectType;
    -- DynamicFlags is the unit flag field ([UNL-1.5]: measured 0 on every unit
    -- in Silvermoon, so a non-zero here is worth seeing).
    local gameObjectType, dynFlags
    if ptr then
        -- ONLY read GameObjectType on an actual GameObject. It is documented as
        -- "unique to the GameObject objects", and called on anything else it
        -- returns junk -- measured: players came back as 2, which decodes to
        -- "QuestGiver" and is nonsense. GetObjectType is the gate: 5=NPC,
        -- 6=Player, 7=LocalPlayer, 8=GameObject.
        -- ObjectType FIRST, GetObjectType second. The NilName reference
        -- documents `GetObjectType(object)`, and from this env that name reads
        -- nil while `ObjectType` resolves and returns the documented values (8
        -- for a gameobject). CORRECTED 2026-10-31: not a doc-vs-build mismatch,
        -- as this said. GetObjectType is Nn only on retail 12.1.5.70575, so _G
        -- cannot see it; classic unmeasured. Both are tried so a build that
        -- puts the other spelling in _G still works.
        local objType
        local typeFn = Host.ObjectType or Host.GetObjectType
        if type(typeFn) == "function" then
            local ok, v = pcall(typeFn, ptr)
            if ok then objType = tonumber(AA.UnwrapNum and AA.UnwrapNum(v) or v) end
        end
        if objType == 8 and type(Host.GameObjectType) == "function" then
            local ok, v = pcall(Host.GameObjectType, ptr)
            if ok then gameObjectType = tonumber(AA.UnwrapNum and AA.UnwrapNum(v) or v) end
        end
        if type(Host.DynamicFlags) == "function" then
            local ok, v = pcall(Host.DynamicFlags, ptr)
            if ok then dynFlags = tonumber(AA.UnwrapNum and AA.UnwrapNum(v) or v) end
        end
    end

    return {
        name     = (type(name) == "string" and name ~= "") and name or "?",
        id       = get("id", 0),
        gameObjectType = gameObjectType,
        dynFlags = dynFlags,
        distance = get("distance", -1),
        hp       = get("hp", -1),
        level    = level,
        class    = class or "",
        race     = info and info.race or "",
        classification = (info and info.classification)
            or (function() local v = get("classification", "") return type(v) == "string" and v or "" end)(),
        dead     = get("dead", false),
        player   = get("player", false),
        enemy    = get("enemy", false),
        guid     = get("guid", nil),
        x = x, y = y, z = z,
    }
end

-- One-line counts of every bucket. The fastest way to answer "is the object
-- manager actually seeing the world" from the agent bridge.
function OM:Counts()
    local out, order = {}, {}
    for bucketKey, aaName in pairs(BUCKETS) do
        out[aaName] = #self:List(bucketKey)
        order[#order + 1] = aaName
    end
    table.sort(order)
    local parts = {}
    for i = 1, #order do
        parts[#parts + 1] = ("%s=%d"):format(order[i], out[order[i]])
    end
    return out, table.concat(parts, "  ")
end

-- Watch our OWN casts, so a new unnameable trigger can be attributed to the
-- spell that just went off. Channels matter as much as instants here --
-- Blizzard is a channel, and it is the case that started all of this.
function OM:_watchCasts()
    if not (Host and Host.CreateEventFrame) then return end
    local f = Host.CreateEventFrame("Frame")
    f:RegisterEvent("UNIT_SPELLCAST_SUCCEEDED")
    f:RegisterEvent("UNIT_SPELLCAST_CHANNEL_START")
    f:SetScript("OnEvent", function(_, _, unit, _, spellId)
        pcall(function()
            -- Args can be secret under ForceTaint_Strong. The unit token is a
            -- string compare, the id is numeric -- both launderable.
            local u = AA.Unwrap and AA.Unwrap(unit) or unit
            if u ~= "player" then return end
            local id = AA.UnwrapNum and AA.UnwrapNum(spellId) or tonumber(spellId)
            if not id then return end
            local nm
            if C_Spell and C_Spell.GetSpellName then nm = C_Spell.GetSpellName(id) end
            if AA.Unwrap then nm = AA.Unwrap(nm) end
            if type(nm) == "string" and nm ~= "" then OM:NoteCast(id, nm) end
        end)
    end)
end

function OM:Init()
    self:_watchCasts()
    -- The refresh loop, mirroring the engine's own tick: ONE place clears and
    -- repopulates, on a steady cadence, and everything else only reads.
    -- Ticks at 0.25s because that is the areaTrigger cadence; the 1.25s full
    -- sweep is enforced inside Refresh.
    C_Timer.NewTicker(0.25, function()
        local ok, err = pcall(function() OM:Refresh() end)
        if not ok then AA.Log:Error("ObjectManager", "refresh failed: %s", tostring(err)) end
    end)
    -- Restore a saved scan distance. Deferred: AA.Engine.saved does not exist until
    -- the engine loads, and it loads on demand.
    -- Default 250 for PvE (owner, 2026-07-30). MEASURED: 100 -> 22 objects,
    -- 250 -> 170, and banks/vendors are routinely outside 100 yd. The engine's own
    -- default is 100; we raise it deliberately.
    local saved = AA.Config:Get("objects.scan_distance", 250)
    if saved then
        -- RETRY, do not fire once. The engine loads ON DEMAND, so a single
        -- deferred attempt silently no-ops when the user has not loaded it yet
        -- -- measured exactly that: the setting read back as 100 after a
        -- reload because the one-shot at 5s ran before the engine existed.
        local tries = 0
        local t
        t = C_Timer.NewTicker(2, function()
            tries = tries + 1
            if engine() then
                pcall(function() OM:SetScanDistance(saved) end)
                t:Cancel()
            elseif tries >= 60 then
                t:Cancel()
            end
        end)
    end

    AA.Log:Debug("ObjectManager", "ready (reader over %d engine lists, 0.25s refresh)",
        (function() local n = 0 for _ in pairs(BUCKETS) do n = n + 1 end return n end)())
end

-- Live FIELD access -- OM.enemies, OM.gameobjects, OM.totems ... -- resolving
-- through the same lazy read as the methods. V1's panels index the fields, and
-- a snapshot copied at load would be permanently stale, so this stays a
-- metatable rather than a table of arrays.
setmetatable(OM, {
    __index = function(t, key)
        if key == "lootable" then return rawget(t, "Lootable")(t) end
        for bucketKey, aaName in pairs(BUCKETS) do
            if aaName == key then return rawget(t, "List")(t, bucketKey) end
        end
        return nil
    end,
})

-- Player position, as x, y, z -- or nil when unreadable.
--
-- WHY THIS EXISTS, AND WHY ITS ABSENCE WAS INVISIBLE
--
-- V1's ObjectMgr:GetPlayerPosition (core/object_manager.lua:439) returns a
-- cached self._playerPos. V2 keeps no such cache and had no equivalent method
-- at all -- FindFar reads ObjectPosition("player") inline (see above) and
-- nothing else needed it.
--
-- Ported systems very much do. The Gatherer calls it at TWELVE sites, every one
-- of them wrapped in pcall:
--
--     pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
--
-- Calling a nil method throws, pcall swallows it, px/py/pz stay nil, and the
-- script goes blind -- it reported "ESP: 0 nodes in range" forever while
-- looking perfectly healthy in the log. A guard that hides a MISSING method is
-- indistinguishable from a guard protecting a working one, which is exactly the
-- silent-failure class this project keeps paying for.
--
-- Reads live rather than caching: there is no refresh tick to hang a cache off
-- here, and a stale position is worse than a fresh read is expensive.
function OM:GetPlayerPosition()
    local getPos = Host.ObjectPosition
    if type(getPos) ~= "function" then return nil end
    local ok, x, y, z = pcall(getPos, "player")
    if not ok or type(x) ~= "number" then return nil end
    return x, y, z
end

-- `/aa pos` -- print our own world X Y Z and map to chat. Owner, 2026-10-15:
-- "what command can i print to get my own XYZ". A chat /run cannot do it: it
-- runs in the game's own environment, where the unlocker's ObjectPosition is
-- not visible and the global AA is Blizzard's ItemButtonMixin (agent.lua).
local function posCommand(input)
    local arg = tostring(input or ""):gsub("^%s+", ""):gsub("%s+$", ""):lower()
    if arg ~= "pos" and arg ~= "xyz" then return end
    local x, y, z = OM:GetPlayerPosition()
    local map
    pcall(function()
        local _, _, _, m = Host.UnitPosition("player")
        map = AA.Unwrap and AA.Unwrap(m) or m
    end)
    if map == nil then
        pcall(function() map = select(8, Host.GetInstanceInfo()) end)
    end
    local line
    if type(x) == "number" then
        line = string.format("AA pos: X %.2f  Y %.2f  Z %.2f  map %s",
            x, y, tonumber(z) or 0, tostring(map))
    else
        line = "AA pos: position unreadable (ObjectPosition answered nothing)"
    end
    local cf = DEFAULT_CHAT_FRAME
    -- print on purpose: the answer to the user's /aa pos, meant for chat.
    if cf and cf.AddMessage then pcall(cf.AddMessage, cf, line) else print(line) end
end
if AA.Commands and AA.Commands.Register then AA.Commands:Register(posCommand) end

AA.ObjectManager = OM
table.insert(AA.systems, OM)
return OM
