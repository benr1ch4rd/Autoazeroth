-- PORTED TO AA -- aa/ported/aura/defensives.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/aura/defensives.lua.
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

local unlocker, AA = ...

local tinsert = table.insert
local ipairs = ipairs
local pairs = pairs
local type = type
local next = next
local max = math.max
local auraRemains = AA.auraRemains

-- Function to get the defensives list from the GUI
local function getDefensivesList()
    return AA.GetList("defensives") or {}
end

-- Spell conditions extracted from the list
local spellConditions = {
    [5487] = function(unit, caster)
        -- Bear Form - not a defensive for druids
        if unit.class3 == AA.id.class.DRUID then
            return false
        end
        return true
    end,
    [117679] = function(unit, caster)
        -- Tree of Life
        if unit.cc then
            return false
        end
        return true
    end,
    [586] = function(unit, caster)
        if AA.pvp then
            return false
        end
        return true
    end,
    [114052] = function(unit, caster)
        -- Ascendance
        if unit.cc then
            return false
        end
        return true
    end,
    [98007] = function(unit)
        -- Spirit Link Totem
        local list = AA.fgroup
        if not unit.friend then
            list = AA.enemies
        end

        local count = list.around(unit, 10, function(friendOfUnit)
            return friendOfUnit.buff(98007)
        end)

        return count > 0
    end,
    [AA.id.spell.LIFE_COCOON] = function(unit, caster)
        if unit.ap <= 20 then
            return false
        end
        return true
    end,
    [AA.id.spell.DARK_PACT] = function(unit, caster)
        if unit.ap <= 20 then
            return false
        end
        return true
    end
}

-- Best spell conditions for special handling
local bestSpellConditions = {
    [AA.id.spell.GUARDIAN_SPIRIT] = function(unit, caster)
        if caster and caster.exists and caster.ccRemains > 0.5 then
            return false
        end
        return true
    end,
    [AA.id.spell.GUARDIAN_SPIRIT_2] = function(unit, caster)
        if caster and caster.exists and caster.ccRemains > 0.5 then
            return false
        end
        return true
    end
}

local function createBlacklistPredicate(blacklist)
    if type(blacklist) ~= "table" then
        return nil
    end

    local lookup

    local function addEntry(value)
        if type(value) ~= "number" then
            return
        end
        lookup = lookup or {}
        lookup[value] = true
    end

    for key, value in pairs(blacklist) do
        if value == true then
            addEntry(key)
        else
            addEntry(value)
        end
    end

    if not lookup or next(lookup) == nil then
        return nil
    end

    return function(spellId)
        return lookup[spellId] == true
    end
end

local function processDefensives(auraData, defensivesCache, unit, isDebuff)
    if isDebuff then
        return
    end

    local spellId = auraData[10]
    local defensivesList = getDefensivesList()
    local defensiveData = defensivesList[spellId]

    if not defensiveData then
        return
    end

    local remains = auraRemains(auraData)
    if remains <= 0 then
        return
    end

    tinsert(defensivesCache, auraData)
end

AA.processDefensives = processDefensives

local debug = AA.debug

-- Dynamic, context-aware overrides for defensive values
-- Use this to adjust list defaults based on spec, expansion flags, etc.
local dynamicDefensiveOverrides = {
    -- Diffuse Magic: 90% in MoP; otherwise 40% (Mistweaver) / 60% (Windwalker)
    [122783] = function(unit, caster, data)
        if AA.mop then
            return { damageReduction = 90, damageType = "magic" }
        end

        local spec = unit and unit.specID or AA.player.specID
        if spec == AA.id.spec.MISTWEAVER then
            return { damageReduction = 40, damageType = "magic" }
        elseif spec == AA.id.spec.WINDWALKER then
            return { damageReduction = 60, damageType = "magic" }
        end
        -- Default to whatever the list provides
    end,

    -- Blessing of Sacrifice: 30% for Holy/Protection, 20% for Retribution
    [6940] = function(unit, caster, data)
        if not caster or not caster.specID then return end
        if caster.specID == AA.id.spec.HOLY_PALADIN or caster.specID == AA.id.spec.PROTECTION_PALADIN then
            return { damageReduction = 30 }
        elseif caster.specID == AA.id.spec.RETRIBUTION then
            return { damageReduction = 20 }
        end
    end,
}

local function applyDynamicOverrides(unit, auraData, data)
    local overrideFn = dynamicDefensiveOverrides[auraData[10]]
    if not overrideFn then return data end

    -- shallow copy original data to avoid mutating list defaults
    local out = {}
    for k, v in pairs(data) do out[k] = v end

    local caster = AA.GetObjectWithRef(auraData[7])
    local patch = overrideFn(unit, caster, data)
    if patch then
        for k, v in pairs(patch) do out[k] = v end
    end
    return out
end

local function isEffective(unit, auraData, data)
    local spellId = auraData[10]
    local condition = spellConditions[spellId]
    if condition then
        local caster = AA.GetObjectWithRef(auraData[7])
        if not condition(unit, caster) then
            return
        end
    end

    if AA.pve then
        return true
    end

    local damageType = data.damageType
    if not damageType then
        return true
    end

    if data.selfOnly then
        if unit.enemy and not AA.player.healer then
            return damageType == AA.player.damageType
        end
    end

    local attackers = unit.attackers()
    local hasPhysicalAttackers = attackers.physical.total > 0
    if damageType == "magic" and hasPhysicalAttackers then
        return
    end

    local hasMagicAttackers = attackers.magic.total > 0
    if damageType == "physical" and hasMagicAttackers then
        return
    end

    return true
end

local function isBestEffective(unit, auraData, data)
    local bestType = data.best
    if not bestType then
        return false
    end

    -- Check if there's a special best condition for this spell
    local spellId = auraData[10]
    local bestCondition = bestSpellConditions[spellId]
    if bestCondition then
        local caster = AA.GetObjectWithRef(auraData[7])
        if not bestCondition(unit, caster) then
            return false
        end
    end

    if bestType == true then
        return true
    elseif bestType == "no_danger" and unit.hpa >= 30 then
        return true
    end

    return false
end

local function getDefensives(unit, blacklist)
    if not unit.player then
        return {
            total = 0,
            best = 0,
            bestSpellIds = {},
            spellIds = {},
            details = {},
            bestRemains = 0,
            remains = 0
        }
    end

    local cache = AA.getAuraCache(unit)
    if not cache or not cache.defensives then
        return {
            total = 0,
            best = 0,
            bestSpellIds = {},
            spellIds = {},
            details = {},
            bestRemains = 0,
            remains = 0
        }
    end

    local result = {
        total = 0,
        best = 0,
        bestSpellIds = {},
        spellIds = {},
        details = {},
        bestRemains = 0,
        remains = 0
    }
    local defensivesList = getDefensivesList()
    local isBlacklisted = createBlacklistPredicate(blacklist)

    for _, auraData in ipairs(cache.defensives) do
        local spellId = auraData[10]
        if not isBlacklisted or not isBlacklisted(spellId) then
            local data = defensivesList[spellId]

            -- Convert boolean true to empty table for consistent handling
            if data == true then
                data = {}
            end

            if data and isEffective(unit, auraData, data) then
                -- Apply dynamic overrides (spec-aware, MoP variants, etc.)
                data = applyDynamicOverrides(unit, auraData, data)
                debug.cd("[DEF] Buff on: " .. unit.name .. " - " .. auraData[1] .. " - Best: " .. tostring(data.best))
                result.total = result.total + 1

                local remains = auraRemains(auraData)

                -- Store defensive details indexed by spell ID
                result.details[spellId] = {
                    spellId = spellId,
                    name = auraData[1],
                    damageReduction = data.damageReduction,
                    aoeDamageReduction = data.aoeDamageReduction,
                    healthIncrease = data.healthIncrease,
                    damageType = data.damageType,
                    best = data.best,
                    remains = remains,
                    damageReductionCap = data.damageReductionCap,
                    damageReductionCapType = data.damageReductionCapType,
                }

                if isBestEffective(unit, auraData, data) then
                    result.best = result.best + 1
                    tinsert(result.bestSpellIds, spellId)
                    result.bestRemains = max(result.bestRemains, remains)
                else
                    tinsert(result.spellIds, spellId)
                    result.remains = max(result.remains, remains)
                end
            end
        end
    end

    return result
end

AA.getDefensives = getDefensives
