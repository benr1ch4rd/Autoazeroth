-- PORTED TO AA -- aa/ported/objects/set-pieces.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/set-pieces.lua.
--
-- The body is the vendored one with ONE mechanical change: the second vararg is
-- named `AA`, not the vendor's name (2.145.0, owner: "can we flip all to local
-- unlocker, AA"). That is a LOCAL PARAMETER rename and nothing else -- proven
-- rather than asserted, because renaming a local cannot change stripped bytecode
-- and `luac -s` output is byte-identical before and after.
--
-- Nothing else is rewritten, deliberately. A perfect port is behaviour-identical
-- by definition, so every further deviation would be a regression and never an
-- improvement. What changed is ownership -- this file is AA's now, maintained
-- here, and no longer replaced by the next vendor drop.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA, ns = ...

-- Tier set item IDs by classID (1=Warrior, 2=Paladin, ..., 13=Evoker).
--
-- SEASON UPDATE 2026-09-04 -- these were TWW season 3 ids (237xxx) and this
-- file therefore returned 0 pieces for every player wearing CURRENT tier. All
-- 25 `has2set`/`has4set` call sites in the rotation tree were silently false,
-- which matters because the Midnight Season 2 bonuses change rotations (e.g.
-- Resto Shaman 2pc spawns a Healing Rain off Healing Wave / Chain Heal; Ele 2pc
-- buffs Earth Shock / Elemental Blast / Earthquake; Enh 2pc keys Fire Nova off
-- the primary Voltaic Blaze target -- see MD/retail/04-pvp/classes/shaman.md).
--
-- DERIVED, NOT TYPED. Taken from the client's own DB2 extract at
-- AA/game-data/build_69273:
--   items/itemset.csv     -> sets 2055-2067, 5 ItemIDs each
--   items/itemsparse.csv  -> AllowableClass, a bitmask of classIDs
--                            (bit 0 = Warrior = classID 1)
-- The classID on every row below is the resolved bitmask, not a reading of the
-- set's name; all 13 resolved to exactly one class. Set names are recorded so a
-- future season's diff is checkable by eye:
--   2067 Jade Warlord's Dominion             2062 Radiance of the Consecrated Flame
--   2059 Skulking Viper's Ambush             2064 Chosen Bloodslayer's Hexweave
--   2063 Cosmic Penitent's Raiment           2055 Baleful Grave-Knight's Crucible
--   2065 Ophidian Oracle's Prophecy          2060 Primal Leywarden's Attire
--   2066 Damned Necrolyte's Shattered Restraints
--   2061 Guile of the Monkey King            2057 Bark of the Enigmatic Dreamwatcher
--   2056 Abyssal Doomhound's Pursuit         2058 Echo of Calamity
--
-- Regenerate for a new season by re-reading those two tables; do NOT hand-type
-- ids. The previous TWW3 table is in git history at the commit before this one.
local TIER_ITEMS_BY_CLASS = {
    [1] = { 271454, 271455, 271456, 271457, 271459 },  -- Warrior
    [2] = { 271463, 271464, 271465, 271466, 271468 },  -- Paladin
    [3] = { 271490, 271491, 271492, 271493, 271495 },  -- Hunter
    [4] = { 271508, 271509, 271510, 271511, 271513 },  -- Rogue
    [5] = { 271553, 271554, 271555, 271556, 271558 },  -- Priest
    [6] = { 271472, 271473, 271474, 271475, 271477 },  -- Death Knight
    [7] = { 271481, 271482, 271483, 271484, 271486 },  -- Shaman
    [8] = { 271562, 271563, 271564, 271565, 271567 },  -- Mage
    [9] = { 271544, 271545, 271546, 271547, 271549 },  -- Warlock
    [10] = { 271517, 271518, 271519, 271520, 271522 }, -- Monk
    [11] = { 271526, 271527, 271528, 271529, 271531 }, -- Druid
    [12] = { 271535, 271536, 271537, 271538, 271540 }, -- Demon Hunter
    [13] = { 271499, 271500, 271501, 271502, 271504 }, -- Evoker
}

-- MEASURED LIVE IN ARENA, 2026-09-04, and this -- not the stale item ids -- is
-- the reason setPieces read 0 for everyone:
--
--   C_Item.IsEquippedItemByID(271483) -> THROWS
--   IsEquippedItem(271483)            -> true
--
-- The old body was `return ok and equipped or false`. `C_Item.IsEquippedItemByID`
-- EXISTS, so the first branch was always taken; when the call threw, `ok` was
-- false and the function answered a confident **"not equipped"** and never
-- reached the fallback -- which works. A thrown call was being reported as a
-- negative answer.
--
-- So each method now FALLS THROUGH on failure instead of answering false, and
-- only a genuine "every method failed" returns false.
--
-- The `== true` comparison is done INSIDE each pcall on purpose: under
-- ForceTaint_Strong these can return a Secret Value, and boolean-testing a
-- secret boolean throws. Comparing inside the pcall means a secret answer is
-- caught here rather than propagating. See MD/CLAUDE.md -> Secret Values.
local function isEquippedById(itemID)
    if C_Item and C_Item.IsEquippedItemByID then
        local ok, equipped = pcall(function()
            return C_Item.IsEquippedItemByID(itemID) == true
        end)
        if ok then
            return equipped
        end
    end
    if IsEquippedItem then
        local ok, equipped = pcall(function()
            return IsEquippedItem(itemID) == true
        end)
        if ok then
            return equipped
        end
    end
    return false
end

-- Raw computation (player-only reliable)
local function setPiecesRaw(unit)
    if not AA.player.isUnit(unit) then
        return 0
    end

    local effectiveClass = unit.class3
    if not effectiveClass then
        return 0
    end

    -- Prefer the GENERATED table when it is loaded, so there is one source of
    -- truth per season and the copy below cannot drift. Read lazily, here at
    -- call time rather than at load, because this file runs during the engine
    -- walk and aa/core/data/tier_sets.lua is required by bootstrap -- resolving
    -- it at load would depend on an ordering that is not guaranteed.
    local items
    local data = AA.Data and AA.Data.tier_sets
    if data and data.ItemsForClass then
        items = data.ItemsForClass(effectiveClass)
    end
    items = items or TIER_ITEMS_BY_CLASS[effectiveClass]
    if not items then
        return 0
    end

    local count = 0
    for i = 1, #items do
        if isEquippedById(items[i]) then
            count = count + 1
        end
    end

    return count
end

-- Simple local cache (player-only)
local _cache = { count = nil }

local function clearCache()
    _cache.count = nil
end

AA.onEvent(clearCache, "PLAYER_EQUIPMENT_CHANGED")
AA.onEvent(clearCache, "UNIT_INVENTORY_CHANGED")
AA.onEvent(clearCache, "PLAYER_ENTERING_WORLD")
AA.onEvent(clearCache, "PLAYER_SPECIALIZATION_CHANGED")

local function getCount(unit)
    if not AA.player.isUnit(unit) then
        return 0
    end
    if _cache.count == nil then
        _cache.count = setPiecesRaw(unit)
    end
    return _cache.count
end

AA.addObjectAttribute("setPieces", function(unit)
    return getCount(unit)
end)

AA.addObjectAttribute("has2set", function(unit)
    return getCount(unit) >= 2
end)

AA.addObjectAttribute("has4set", function(unit)
    return getCount(unit) >= 4
end)
