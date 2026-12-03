-- aa/systems/delves.lua
-- AA.Delves -- read-only Delve catalogue for the Delves script's dropdown
-- (aa/scripts/delves/panel.lua).
--
-- === WHY THIS DISCOVERS RATHER THAN SHIPS A LIST =========================
--
-- Owner request, 2026-08-20: "add a dropdown list of all delves in Midnight".
-- There is no delve name table anywhere in this repo to draw from --
-- aa/core/data/id_instance.lua only tags the DELVE instance TYPE (the string
-- "delve"), never any individual delve's name or id -- and typing in a list
-- from memory would be exactly the unverified retail-mechanics claim this
-- project's own rule says not to make ("Retail mechanics: owner
-- authoritative -- defer to owner on live WoW mechanics"). A wrong or stale
-- hardcoded list is worse than an empty one: it looks correct and is not.
--
-- So this reads the client instead, the same way AA.Travel builds its own
-- destination list (aa/systems/travel.lua): it walks the current continent's
-- map tree with C_Map.GetMapChildrenInfo (already proven working elsewhere
-- in this codebase -- see aa/scripts/gatherer/script.lua:1726) and asks each
-- zone for its area POIs via C_AreaPoiInfo, keeping only the ones whose
-- atlas name starts with "delves-". That prefix is not a guess: it is the
-- same atlas family as "delves-bountiful", the icon the owner just gave the
-- Delves script itself (aa/scripts/delves/script.lua), so the filter is at
-- least self-consistent with one confirmed-real delve atlas name.
--
-- === UNVERIFIED ON THIS BUILD =============================================
--
-- C_Map is proven (gatherer/script.lua, travel.lua, world_quests.lua all
-- call it live). C_AreaPoiInfo is NOT -- nothing else in this repo calls it,
-- so its exact shape here (GetAreaPOIForMap / GetAreaPOIInfo, the
-- .atlasName / .name fields) is this project's best-effort recollection of a
-- long-standing retail namespace, not a probed fact about Midnight. Every
-- call is feature-detected AND pcall-guarded so a wrong guess degrades to an
-- empty list rather than an error, and AA.Log:Debug names exactly what was
-- scanned and found at every step -- check logs/aa.log if the dropdown comes
-- back empty in-game; that log line says which assumption to fix.
local Host, AA = ...

local LOG = "Delves"

local Delves = {}

-- Recursive: `local function` self-recursion is the one case PUC-Lua 5.1
-- hoists (the sugar expands to `local collectMapIds; collectMapIds =
-- function...`), so this may call itself before the file finishes loading.
-- `seen` stops a cycle or a diamond in the map tree from recursing forever
-- or double-counting a zone.
local function collectMapIds(mapId, seen, out)
    if not mapId or seen[mapId] then return end
    seen[mapId] = true
    out[#out + 1] = mapId
    if type(C_Map) ~= "table" or type(C_Map.GetMapChildrenInfo) ~= "function" then
        return
    end
    local ok, children = pcall(C_Map.GetMapChildrenInfo, mapId)
    if not ok or type(children) ~= "table" then return end
    for i = 1, #children do
        local child = children[i]
        local childId = child and child.mapID
        if childId then collectMapIds(childId, seen, out) end
    end
end

-- Every map on the player's current continent (walk UP from the player's
-- map to the top, then back DOWN through every descendant), so the scan
-- covers the whole current expansion area rather than just one zone. No
-- hardcoded map ids anywhere -- the root is wherever the player is standing
-- right now.
local function continentMapIds()
    local out, seen = {}, {}
    if type(C_Map) ~= "table" or type(C_Map.GetBestMapForUnit) ~= "function" then
        AA.Log:Debug(LOG, "C_Map.GetBestMapForUnit not visible, no scan root.")
        return out
    end
    local ok, here = pcall(C_Map.GetBestMapForUnit, "player")
    if not ok or not here then
        AA.Log:Debug(LOG, "GetBestMapForUnit(player) returned nothing, no scan root.")
        return out
    end

    local top = here
    if type(C_Map.GetMapInfo) == "function" then
        local guard = 0
        while guard < 8 do
            local okI, info = pcall(C_Map.GetMapInfo, top)
            if not okI or type(info) ~= "table" then break end
            local parent = info.parentMapID
            if not parent or parent == 0 then break end
            top = parent
            guard = guard + 1
        end
    end

    collectMapIds(top, seen, out)
    AA.Log:Debug(LOG, "delve scan: %d map(s) under root %s.", #out, tostring(top))
    return out
end

-- One area POI -> one dropdown option, or nil if it is not a delve POI (no
-- "delves-" atlas) or is missing a field this needs. `key` prefers the
-- POI's own id (stable, unique); a POI without one falls back to a
-- map+name composite so two delves never collide in the dropdown.
local function poiToOption(mapId, poi)
    if type(poi) ~= "table" then return nil end
    local atlas = poi.atlasName
    if type(atlas) ~= "string" or not atlas:lower():find("^delves%-") then return nil end
    local name = poi.name
    if type(name) ~= "string" or name == "" then return nil end
    local key = poi.areaPoiID
    if key == nil then key = tostring(mapId) .. ":" .. name end
    return {
        key   = tostring(key),
        text  = name,
        mapId = mapId,
        poiId = poi.areaPoiID,
        atlas = atlas,
    }
end

-- Options for Widgets.Dropdown / Theme:CreateDropdown: { {key=,text=,...}, ... }.
-- Always returns a table, even on total failure (empty), never nil -- a
-- caller that forgets to guard the return should still get "no delves"
-- rather than a crash.
function Delves:List()
    local out = {}
    if type(C_AreaPoiInfo) ~= "table"
        or type(C_AreaPoiInfo.GetAreaPOIForMap) ~= "function"
        or type(C_AreaPoiInfo.GetAreaPOIInfo) ~= "function" then
        AA.Log:Debug(LOG, "C_AreaPoiInfo not visible on this build, returning an empty list.")
        return out
    end

    local ok, maps = pcall(continentMapIds)
    if not ok or type(maps) ~= "table" then
        AA.Log:Warn(LOG, "map scan threw, returning an empty delve list.")
        return out
    end

    for i = 1, #maps do
        local mapId = maps[i]
        local okIds, ids = pcall(C_AreaPoiInfo.GetAreaPOIForMap, mapId)
        if okIds and type(ids) == "table" then
            for j = 1, #ids do
                local okInfo, poi = pcall(C_AreaPoiInfo.GetAreaPOIInfo, mapId, ids[j])
                if okInfo then
                    local opt = poiToOption(mapId, poi)
                    if opt then out[#out + 1] = opt end
                end
            end
        end
    end

    AA.Log:Debug(LOG, "delve scan complete: %d delve POI(s) across %d map(s).", #out, #maps)
    return out
end

AA.Delves = Delves
return Delves
