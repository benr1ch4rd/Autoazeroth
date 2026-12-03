-- PORTED TO AA -- aa/ported/aura/cc-history.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/aura/cc-history.lua.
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
--
-- Updated for 12.1 (Season 2).
--
-- The default CC-history threshold stops being a hardcoded number and is
-- derived: opts.threshold 18.45 -> AA.drReset (aa/ported/dep/dr.lua). The old
-- literal never matched the drReset it was standing in for -- 18.45 against a
-- reset of 16.75 -- so this fixes a latent inconsistency as well as tracking
-- the 12.1 move of drReset to 20.75.
--
-- To verify a version change, compare the original module bodies first.
--
-- Comparing only the reconstructed source can give false positives:
-- different tools can expand the same arithmetic differently. That comparison
-- can report changes even when the module body is identical.

local unlocker, AA = ...

local pairs = pairs
local ipairs = ipairs

local ccDebuffs = AA.ccDebuffs
local NormalizeDRCategory = AA.NormalizeDRCategory

local ccHistory = {}
local HISTORY_DURATION = 120

local function cleanupHistory()
    local currentTime = AA.time
    for destGUID, sources in pairs(ccHistory) do
        for sourceGUID, spells in pairs(sources) do
            for spellID, timestamp in pairs(spells) do
                if currentTime - timestamp > HISTORY_DURATION then
                    spells[spellID] = nil
                end
            end
            
            local count = 0
            for _ in pairs(spells) do
                count = count + 1
            end
            if count == 0 then
                sources[sourceGUID] = nil
            end
        end
        
        local count_2 = 0
        for _ in pairs(sources) do
            count_2 = count_2 + 1
        end
        if count_2 == 0 then
            ccHistory[destGUID] = nil
        end
    end
end

local function addCCHistory(sourceGUID, destGUID, spellID)
    if not sourceGUID or not destGUID then
        return
    end

    if not ccHistory[destGUID] then
        ccHistory[destGUID] = {}
    end
    
    if not ccHistory[destGUID][sourceGUID] then
        ccHistory[destGUID][sourceGUID] = {}
    end
    
    ccHistory[destGUID][sourceGUID][spellID] = AA.time
end

local function buildTypeLookup(types)
    if not types then
        return nil
    end

    if type(types) == "string" then
        local lookup = {}
        lookup[NormalizeDRCategory(types)] = true
        return lookup
    end

    local lookup_2 = {}

    if types[1] ~= nil then
        for _, typeName in ipairs(types) do
            if typeName then
                lookup_2[NormalizeDRCategory(typeName)] = true
            end
        end
    else
        for typeName, enabled in pairs(types) do
            if enabled and typeName ~= "normalized" then
                lookup_2[NormalizeDRCategory(typeName)] = true
            end
        end
    end

    return lookup_2
end

AA.HasCCHistory = function(dest, opts)
    opts = opts or {}

    if not dest or not dest.exists then
        return false
    end

    local destHistory = ccHistory[dest.guid]
    if not destHistory then
        return false
    end

    local threshold = opts.threshold or HISTORY_DURATION
    local cutoff
    if threshold and threshold > 0 then
        cutoff = AA.time - threshold
    end

    local normalizedTypes = buildTypeLookup(opts.types)
    local spellFilter = opts.spellID

    local sourceFilter = opts.source
    local sourceGUIDFilter
    if sourceFilter then
        if type(sourceFilter) == "string" then
            sourceGUIDFilter = sourceFilter
        elseif type(sourceFilter) == "table" and sourceFilter.guid then
            sourceGUIDFilter = sourceFilter.guid
        end
    end

    local function matchesSpell(spellID)
        if spellFilter then
            return spellID == spellFilter
        end

        if normalizedTypes then
            local ccType = ccDebuffs[spellID]
            if not ccType then
                return false
            end

            local normalizedType = NormalizeDRCategory(ccType)
            return normalizedTypes[normalizedType] == true
        end

        return true
    end

    local function inspectSpells(spellMap, sourceGUID)
        if not spellMap then
            return false
        end

        for spellID, timestamp in pairs(spellMap) do
            if not cutoff or timestamp >= cutoff then
                if matchesSpell(spellID) then
                    return true, spellID, sourceGUID, timestamp
                end
            end
        end

        return false
    end

    if sourceGUIDFilter then
        local found, spellID, sourceGUID, timestamp = inspectSpells(destHistory[sourceGUIDFilter], sourceGUIDFilter)
        if found then
            return true, spellID, sourceGUID, timestamp
        end
    else
        for sourceGUID, spells in pairs(destHistory) do
            local found, spellID, matchedSourceGUID, timestamp = inspectSpells(spells, sourceGUID)
            if found then
                return true, spellID, matchedSourceGUID, timestamp
            end
        end
    end

    return false
end

AA.RecentCC = function(dest, options)
    if not dest or not dest.exists then
        return false
    end

    local opts = {}

    if options ~= nil then
        if type(options) ~= "table" then
            return false
        end

        for key, value in pairs(options) do
            opts[key] = value
        end
    end

    if opts.threshold == nil then
        opts.threshold = AA.drReset
    end

    local hasHistory, spellID, sourceGUID, timestamp = AA.HasCCHistory(dest, opts)
    if hasHistory then
        return true, spellID, sourceGUID, timestamp
    end

    return false
end

AA.onEvent(function(info, event, source, dest)
    if event == "SPELL_AURA_APPLIED" or event == "SPELL_AURA_REFRESH" then
        local spellID = select(12, unpack(info))
        if AA.ccDebuffs[spellID] then
            addCCHistory(source.guid, dest.guid, spellID)
        end
    end
end)

AA.onEvent(function()
    ccHistory = {}
end, "PLAYER_ENTERING_WORLD")

AA.onEvent(function()
    ccHistory = {}
end, "ARENA_PREP_OPPONENT_SPECIALIZATIONS")

local CLEANUP_INTERVAL = 180
local nextCleanupAt = AA.time + CLEANUP_INTERVAL

AA.onTick(function()
    if AA.time >= nextCleanupAt then
        cleanupHistory()
        nextCleanupAt = AA.time + CLEANUP_INTERVAL
    end
end)
