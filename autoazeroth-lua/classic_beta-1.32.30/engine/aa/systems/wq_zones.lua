-- aa/systems/wq_zones.lua
-- AA.WQZones -- the MAP side of World Quest scanning: which uiMapIds to scan,
-- what they are called, which game INSTANCE each one sits on, and therefore
-- which of them the bot can actually walk to right now.
--
-- === WHY THIS IS A MODULE AND NOT A TABLE OF ZONE IDS =====================
--
-- The reference addon (WorldQuestsList) hardcodes its zone lists:
--
--     ZonesList = { Midnight = {2437, 2395, 2424, 2393, 2405, 2413} }
--
-- MEASURED 2026-09-07: deriving the list instead BEATS that. Asking the client
-- for Quel'Thalas's (2537) zone children returns 20 maps, 8 of which carry
-- world quests and 22 unique quests total; the hardcoded six find 19 and miss
-- Slayer's Rise (2444, 5 quests), Val (2599, 3) and The Coiled Isle (2512, 3).
-- A hardcoded list is also wrong the day a patch adds a zone, silently, with no
-- error -- the same staleness failure aa/systems/wq_pack.lua already suffers.
--
-- So exactly ONE thing is hardcoded here: expansion -> continent uiMapId. That
-- mapping is a naming decision ("what does the word Midnight mean"), not data
-- the client will change under us, and there is no API that answers it. Every
-- zone under those continents is DERIVED live.
--
-- === WHY C_MAP CALLS LIVE HERE AND NOT IN quest_read.lua ==================
--
-- The project rule is that every C_TaskQuest/C_QuestLog call goes through
-- aa/systems/quest_read.lua. C_Map is not a quest read -- it answers questions
-- about the world map hierarchy that have nothing to do with quest state, and
-- aa/scripts/world-quests/panel.lua already documents that boundary for its own
-- C_Map.GetBestMapForUnit call. What was NOT acceptable was leaving those calls
-- scattered: the panel and the engine both need the same zone list, the same
-- zone names and the same reachability answer, and two copies would drift and
-- would each pay for their own uncached lookups. This file is the one place
-- C_Map is consulted for World Quests, with one cache behind it.
--
-- === EVERYTHING IS CACHED FOR THE SESSION =================================
--
-- The map hierarchy does not change while the client is running, and neither
-- does a zone's name or the instance it belongs to. A scan that re-derived 20
-- zone lists on every panel refresh would burn a client call per zone per
-- second for an answer that is constant. Caches are plain tables, never
-- invalidated, because there is nothing that could invalidate them short of a
-- patch (which means a new session).
--
-- === REACHABILITY IS THE HONEST PART ======================================
--
-- Scanning wider surfaces quests the bot CANNOT currently reach. Cross-INSTANCE
-- travel is broken today (docs/superpowers/plans/2026-09-07-wq-live-fallback.md:
-- a world-graph portal node carries z=-3 where the floor is z=21.7, so the walk
-- leg fails). Voidstorm (2405) and Harandar (2413) sit on instances 2771 and
-- 2694; Silvermoon (2393) is on 0. A UI that listed those as workable would be
-- promising something the engine fails at, so IsReachable exists and both the
-- admission rule and the panel readout state the answer plainly.
--
-- POLARITY: only a POSITIVE mismatch reports unreachable. If either instance id
-- is unreadable the answer is "reachable", because the alternative is a read
-- failure silently switching the whole feature off -- and in the single-zone
-- case the two ids are the same map by construction, so the gate cannot fire
-- where today's behaviour lives.
local Host, AA = ...

-- Enum.UIMapType.Zone. The literal is the FALLBACK, not the primary: Enum is a
-- client global and is absent in the offline harness, and a nil here would make
-- GetMapChildrenInfo return every descendant type (dungeons, micro-maps) rather
-- than zones. Measured values: Cosmic=0, World=1, Continent=2, Zone=3,
-- Dungeon=4, Micro=5, Orphan=6.
local UI_MAP_TYPE_ZONE = 3

-- === THE ONE HARDCODED TABLE ==============================================
--
-- expansion -> continent uiMapId(s). VERIFIED LIVE 2026-09-07 by deriving each
-- continent's zone children and confirming the known zones parent to it:
--
--   Midnight      2537  Quel'Thalas    (all 6 of the reference addon's zones)
--   War Within    2274  Khaz Algar     14 zones
--   Dragonflight  1978  Dragon Isles   10 zones
--   Shadowlands   1550                  5 zones
--   BfA            875  Zandalar  +  876 Kul Tiras   (two continents, one expansion)
--   Legion         619  Broken Isles   10 zones
--
-- Ordered newest-first: current content is what a customer scans, so it is the
-- first thing in the dropdown rather than something to scroll past.
local EXPANSIONS = {
    { key = "midnight", label = "Midnight",            continents = { 2537 } },
    { key = "tww",      label = "The War Within",      continents = { 2274 } },
    { key = "df",       label = "Dragonflight",        continents = { 1978 } },
    { key = "sl",       label = "Shadowlands",         continents = { 1550 } },
    { key = "bfa",      label = "Battle for Azeroth",  continents = { 875, 876 } },
    { key = "legion",   label = "Legion",              continents = { 619 } },
}

-- === SCOPE, THE PERSISTED SELECTION =======================================
--
-- One dropdown, four modes, exactly as the owner described them ("all
-- expansion world quests, or all in the current zone, or select a expansion or
-- zone"). The mode lives in wq.scope; the two modes that need an argument read
-- wq.expansion (a key from EXPANSIONS) and wq.zone (a uiMapId, 0 meaning "the
-- whole expansion").
--
-- DEFAULT IS "current", NOT "none". The owner's flow is "once the user selects,
-- we unhide the list" -- and a default that scans nothing would mean an
-- existing customer's World Quests script silently stopped working after an
-- update until they visited a panel they had no reason to visit. "Current zone"
-- IS a selection, it is the behaviour every previous build had, and the list is
-- therefore populated the moment the tab opens.
local SCOPE = { NONE = "none", CURRENT = "current", ALL = "all", EXPANSION = "expansion" }

local DEFAULTS = {
    scope     = SCOPE.CURRENT,
    expansion = "midnight",
    zone      = 0,   -- 0 = every zone of the selected expansion
}

local WQZones = {
    SCOPE     = SCOPE,
    _zones    = {},   -- expansion key -> array of uiMapIds
    _names    = {},   -- uiMapId -> display name
    _instance = {},   -- uiMapId -> continent/instance id (false = asked, unreadable)
}

local function cfg(key)
    return AA.Config:Get("wq." .. key, DEFAULTS[key])
end

local function mapApi(name)
    if type(C_Map) ~= "table" then return nil end
    local fn = C_Map[name]
    if type(fn) ~= "function" then return nil end
    return fn
end

-- Laundered like every other client read: a uiMapId or a name can be a Secret
-- Value under ForceTaint_Strong exactly like a quest id can.
local function num(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    return (type(v) == "number") and v or nil
end

-- ---------------------------------------------------------------------------
-- The expansion list, for the panel's dropdown. A copy, not the live table --
-- same reasoning as AA.WorldQuests:Queue(): a caller must not be able to edit
-- the expansion map by holding this reference.
-- ---------------------------------------------------------------------------
function WQZones:Expansions()
    local out = {}
    for i = 1, #EXPANSIONS do
        local e = EXPANSIONS[i]
        out[i] = { key = e.key, label = e.label }
    end
    return out
end

function WQZones:ExpansionLabel(key)
    for i = 1, #EXPANSIONS do
        if EXPANSIONS[i].key == key then return EXPANSIONS[i].label end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- ZONE DERIVATION. C_Map.GetMapChildrenInfo(continentId, Zone, true) -- the
-- third argument is `allDescendants`, which is what reaches zones nested under
-- a sub-continent rather than only the direct children.
--
-- Returns a NEW array every call (callers sort and splice it), but the derived
-- ids are computed once per expansion per session.
-- ---------------------------------------------------------------------------
function WQZones:Zones(expansionKey)
    local cached = self._zones[expansionKey]
    if cached then
        local copy = {}
        for i = 1, #cached do copy[i] = cached[i] end
        return copy
    end

    local ids, seen = {}, {}
    local fn = mapApi("GetMapChildrenInfo")
    for i = 1, #EXPANSIONS do
        local e = EXPANSIONS[i]
        if e.key == expansionKey and fn then
            for c = 1, #e.continents do
                local ok, kids = pcall(fn, e.continents[c], UI_MAP_TYPE_ZONE, true)
                if ok and type(kids) == "table" then
                    for k = 1, #kids do
                        local child = kids[k]
                        local id = (type(child) == "table") and num(child.mapID) or nil
                        if id and id > 0 and not seen[id] then
                            seen[id] = true
                            ids[#ids + 1] = id
                        end
                    end
                end
            end
        end
    end

    -- Cached even when empty. An expansion whose continent id the client does
    -- not know answers the same way every time, and retrying it once a second
    -- would be a client call per refresh for a permanent nil.
    self._zones[expansionKey] = ids
    local copy = {}
    for i = 1, #ids do copy[i] = ids[i] end
    return copy
end

-- uiMapId -> display name. Cached because a zone name never changes and the
-- quest list would otherwise re-resolve one per row per rebuild. Returns ""
-- rather than nil so a caller can SetText it without a guard.
function WQZones:ZoneName(uiMapId)
    if type(uiMapId) ~= "number" then return "" end
    local cached = self._names[uiMapId]
    if cached ~= nil then return cached end

    local name = ""
    local fn = mapApi("GetMapInfo")
    if fn then
        local ok, info = pcall(fn, uiMapId)
        if ok and type(info) == "table" then
            -- A name string can be a Secret Value like any other client return.
            local n = AA.Unwrap and AA.Unwrap(info.name) or info.name
            if type(n) == "string" then name = n end
        end
    end
    self._names[uiMapId] = name
    return name
end

-- ---------------------------------------------------------------------------
-- NO :SubzoneName HERE ANY MORE. It wrapped C_Map.GetMapInfoAtPosition for
-- exactly one caller -- the World Quests panel's "location" column, deleted
-- by the owner on 2026-09-07 ("can we remove loaction") -- and is removed
-- with it rather than left as an unused cache-less client call. The zone
-- column, which is what the panel still draws, goes through :ZoneName above.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- INSTANCE IDENTITY. C_Map.GetWorldPosFromMapPos(uiMapId, {x,y}) returns the
-- continent/instance id FIRST and the world position second -- the same call
-- aa/systems/quest_read.lua:Location uses for its conversion, read for its
-- other return. The map centre (0.5, 0.5) is used because every map has one.
--
-- `false` is cached for "asked and unreadable", so an unmapped id is not
-- re-probed on every refresh; nil would be indistinguishable from "not asked".
-- ---------------------------------------------------------------------------
function WQZones:Instance(uiMapId)
    if type(uiMapId) ~= "number" then return nil end
    local cached = self._instance[uiMapId]
    if cached ~= nil then
        if cached == false then return nil end
        return cached
    end

    local id
    local fn = mapApi("GetWorldPosFromMapPos")
    if fn then
        -- Through Unlock only: called directly it throws (Vector2DMixin).
        local unlock = AA.Host and AA.Host.Unlock
        local ok, continent = pcall(unlock, fn, uiMapId, { x = 0.5, y = 0.5 })
        if ok then id = num(continent) end
    end
    self._instance[uiMapId] = (id ~= nil) and id or false
    return id
end

-- The player's own instance. aa/systems/travel.lua:PlayerMapID is the engine's
-- existing answer to this question (GetMapID with a GetInstanceInfo fallback)
-- and is deliberately reused rather than re-derived -- a second implementation
-- would agree today and drift the first time one of them is fixed. NOT cached:
-- this is the one value here that changes, every time the player zones.
function WQZones:PlayerInstance()
    if not (AA.Travel and type(AA.Travel.PlayerMapID) == "function") then return nil end
    local ok, id = pcall(function() return AA.Travel:PlayerMapID() end)
    if not ok then return nil end
    return num(id)
end

-- TRUE unless BOTH ids read and they differ -- see the header's polarity note.
-- Second return is the player's instance and third the zone's, so a caller that
-- wants to say "on instance 2771, you are on 0" does not have to re-read them.
function WQZones:IsReachable(uiMapId)
    local here = self:PlayerInstance()
    local there = self:Instance(uiMapId)
    if here == nil or there == nil then return true, here, there end
    return here == there, here, there
end

-- ---------------------------------------------------------------------------
-- THE SCAN SET. Resolves the persisted scope into the list of uiMapIds both
-- the engine's queue builder and the panel's quest list iterate. ONE function,
-- so the two can never disagree about what "Midnight" means.
--
-- The player's CURRENT map is always sorted first when it is in the set. That
-- is not cosmetic: a quest that appears on several maps (measured: 92195 is on
-- both Eversong and Silvermoon) is admitted against the FIRST map that carries
-- it, and admitting it against the map the player is standing on is the one
-- that resolves a centre and a reachable instance.
-- ---------------------------------------------------------------------------
function WQZones:ScanMaps(currentUiMapId)
    local scope = cfg("scope")
    local maps = {}

    if scope == SCOPE.NONE then
        return maps
    elseif scope == SCOPE.ALL then
        local seen = {}
        for i = 1, #EXPANSIONS do
            local zones = self:Zones(EXPANSIONS[i].key)
            for z = 1, #zones do
                if not seen[zones[z]] then seen[zones[z]] = true; maps[#maps + 1] = zones[z] end
            end
        end
    elseif scope == SCOPE.EXPANSION then
        local one = num(cfg("zone")) or 0
        if one > 0 then
            maps[1] = one
        else
            maps = self:Zones(cfg("expansion"))
        end
    else
        -- SCOPE.CURRENT, and also the fallback for a scope string this build
        -- does not recognise (a profile written by a newer version). Falling
        -- back to today's single-zone behaviour is the failure that costs a
        -- narrower scan; falling back to "all" would silently scan 60 maps.
        if type(currentUiMapId) == "number" then maps[1] = currentUiMapId end
        return maps
    end

    -- Current map first, if it is in the set at all.
    if type(currentUiMapId) == "number" then
        for i = 1, #maps do
            if maps[i] == currentUiMapId then
                table.remove(maps, i)
                table.insert(maps, 1, currentUiMapId)
                break
            end
        end
    end
    return maps
end

-- A one-line description of what is currently being scanned, for the panel's
-- readout. Lives here rather than in the panel because it has to stay in step
-- with ScanMaps, and the two drifting is exactly how a UI starts lying.
function WQZones:ScopeLabel()
    local scope = cfg("scope")
    if scope == SCOPE.NONE then return "Nothing selected" end
    if scope == SCOPE.ALL then return "All expansions" end
    if scope == SCOPE.EXPANSION then
        local one = num(cfg("zone")) or 0
        if one > 0 then return self:ZoneName(one) end
        return self:ExpansionLabel(cfg("expansion")) or "Expansion"
    end
    return "Current zone"
end

AA.WQZones = WQZones
return WQZones
