-- PORTED TO AA -- aa/ported/objects/safe-to-charge.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/safe-to-charge.lua.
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

local ipairs = ipairs
local next = next
local tostring = tostring
local tconcat = table.concat
local tsort = table.sort
local type = type

local dangerousObjects = {
    -- Triggers
    [187651] = {
        radius = 3,
        name = "Freezing Trap"
    },
    [102793] = {
        radius = 8,
        name = "Ursol's Vortex"
    },
    [AA.id.trigger.RING_OF_PEACE] = {
        radius = 8,
        name = "Ring of Peace"
    },
    [84714] = {
        name = "Frozen Orb",
        radius = 15,
        stealth = true,
    },
    [132950] = {
        name = "Flare",
        radius = 15,
        stealth = true,
    },
    [26573] = {
        name = "Consecration",
        radius = 8,
        stealth = true,
    },
    [382484] = {
        name = "Consecration",
        radius = 8,
        stealth = true,
    },
    [190356] = {
        name = "Blizzard",
        radius = 8,
        stealth = true,
    },
    [43265] = {
        name = "Death and Decay",
        radius = 8,
        stealth = true,
    },
    [109248] = {
        name = "Binding Shot",
        radius = 5,
        dr = AA.id.dr.STUN,
        short = true,
        recentCCSpellID = AA.id.spell.BINDING_SHOT_STUN_DEBUFF,
    },
    [207684] = {
        name = "Sigil of Misery",
        radius = 8,
        dr = AA.id.dr.FEAR,
    },
    [AA.id.trigger.SONG_OF_CHI_JI] = {
        name = "Song of Chi'ji",
        radius = 4,
        dr = AA.id.dr.POLY,
        recentCCSpellID = AA.id.spell.SONG_OF_CHI_JI,
    },
    [376081] = {
        name = "Champion Spear",
        radius = 5,
    },
    -- Units
    [AA.id.npc.STATIC_FIELD_TOTEM] = {
        radius = 8,
        name = "Static Field Totem"
    },
    [61245] = {
        radius = 8,
        name = "Capacitor Totem",
        dr = AA.id.dr.STUN,
        short = true,
    },
    [60561] = {
        radius = 8,
        name = "Earthgrab Totem",
        dr = AA.id.dr.ROOT,
    },
    [45322] = {
        radius = 10,
        name = "Frozen Orb"
    },
    [AA.id.trigger.RING_OF_FROST] = {
        radius = 8,
        name = "Ring of Frost",
        dr = AA.id.dr.POLY,
        recentCCSpellID = AA.id.spell.RING_OF_FROST_DEBUFF,
    },
}

local dangerousBuffs = {
    -- Evoker
    [AA.id.spell.DEEP_BREATH_BUFF] = {
        name = "Deep Breath",
        class = AA.id.class.EVOKER,
        radius = 5
    },
    [AA.id.spell.DEEP_BREATH] = {
        name = "Deep Breath",
        class = AA.id.class.EVOKER,
        radius = 5
    },
    [AA.id.spell.BREATH_OF_EONS] = {
        name = "Deep Breath",
        class = AA.id.class.EVOKER,
        radius = 5
    },
    -- Warrior
    [AA.id.spell.BLADESTORM_1] = {
        name = "Bladestorm",
        class = AA.id.class.WARRIOR,
        radius = 8,
        stealth = true,
    },
    [AA.id.spell.BLADESTORM_2] = {
        name = "Bladestorm",
        class = AA.id.class.WARRIOR,
        radius = 8,
        stealth = true,
    },
    [AA.id.spell.BLADESTORM_3] = {
        name = "Bladestorm",
        class = AA.id.class.WARRIOR,
        radius = 8,
        stealth = true,
    },
    [AA.id.spell.BLADESTORM_4] = {
        name = "Bladestorm",
        class = AA.id.class.WARRIOR,
        radius = 8,
        stealth = true,
    },
    [AA.id.spell.BLADESTORM_5] = {
        name = "Bladestorm",
        class = AA.id.class.WARRIOR,
        radius = 8,
        stealth = true,
    },
    -- Death Knight
    [AA.id.spell.ABOMINATION_LIMB_1] = {
        name = "Abomination Limb",
        class = AA.id.class.DEATH_KNIGHT,
        radius = 8,
        stealth = true,
    },
    [AA.id.spell.ABOMINATION_LIMB_2] = {
        name = "Abomination Limb",
        class = AA.id.class.DEATH_KNIGHT,
        radius = 8,
        stealth = true,
    },
    [AA.id.spell.REMORSELESS_WINTER] = {
        name = "Remorseless Winter",
        class = AA.id.class.DEATH_KNIGHT,
        radius = 8,
        stealth = true,
    },
}

local dangerousChannels = {
    -- Monk
    [AA.id.spell.FISTS_OF_FURY] = {
        name = "Fists of Fury",
        class = AA.id.class.MONK,
        radius = 8,
        stealth = true,
    },
    [AA.id.spell.SPINNING_CRANE_KICK] = {
        name = "Spinning Crane Kick",
        class = AA.id.class.MONK,
        radius = 8,
        stealth = true,
    },
    -- Mage
    [AA.id.spell.SHIFTING_POWER] = {
        name = "Shifting Power",
        class = AA.id.class.MAGE,
        radius = 18,
        stealth = true,
    },
}

local function isOptionsArg(value)
    return type(value) == "table" and value.exists == nil
end

local function resolveOptionsArg(arg1, arg2, arg3, arg4)
    if arg1 == nil then
        return nil
    end

    if isOptionsArg(arg1) then
        return arg1
    end

    if type(arg1) == "table" then
        return arg2
    end

    if type(arg1) == "number" and type(arg2) == "number" and type(arg3) == "number" then
        return arg4
    end

    return nil
end

local function buildBlacklistSet(options)
    local blacklist = options and options.blacklist
    if type(blacklist) ~= "table" then
        return nil
    end

    local blacklistSet = {}

    for _, id in ipairs(blacklist) do
        if type(id) == "number" then
            blacklistSet[id] = true
        end
    end

    if next(blacklistSet) == nil then
        return nil
    end

    return blacklistSet
end

local function buildBlacklistKey(options)
    local blacklist = options and options.blacklist
    if type(blacklist) ~= "table" then
        return ""
    end

    local parts = {}
    local seen = {}

    for _, id in ipairs(blacklist) do
        if type(id) == "number" then
            local part = tostring(id)
            if not seen[part] then
                parts[#parts + 1] = part
                seen[part] = true
            end
        end
    end

    if #parts == 0 then
        return ""
    end

    tsort(parts)
    return tconcat(parts, "_")
end

local function isStealthDangerActive()
    if AA.player.class3 == AA.id.class.ROGUE then
        return false
    end

    return AA.player.stealth
end

local function shouldEvaluateDanger(dangerInfo, target)
    if dangerInfo.stealth and not isStealthDangerActive() then
        return false
    end

    if dangerInfo.condition and not dangerInfo.condition(target) then
        return false
    end

    return true
end

local function shouldIgnoreDangerId(dangerId, blacklistSet, ignoreKnockbackHazards)
    if blacklistSet and blacklistSet[dangerId] then
        return true
    end

    if ignoreKnockbackHazards and AA.knockbackSpells[dangerId] then
        return true
    end

    return false
end

local function shouldIgnoreConfiguredDanger(source, obj, dangerousObj, target)
    if dangerousObj.dr and source.drImmune({ dr = dangerousObj.dr, short = dangerousObj.short }) then
        return true
    end

    if dangerousObj.recentCCSpellID
            and obj.creator
            and obj.creator.exists
            and source.recentCC({ source = obj.creator, spellID = dangerousObj.recentCCSpellID }) then
        return true
    end

    return dangerousObj.ignore and dangerousObj.ignore(source, obj, target)
end

local function checkObjectsInPath(objectCollection, dangerousObjectsList, source, target, blacklistSet, ignoreKnockbackHazards)
    local foundDanger = objectCollection.find(function(obj)
        if shouldIgnoreDangerId(obj.id, blacklistSet, ignoreKnockbackHazards) then
            return
        end

        local dangerousObj = dangerousObjectsList[obj.id]
        if not dangerousObj then
            return
        end

        if obj.creator and obj.creator.exists then
            if obj.creator.friend then
                return
            end
        else
            if obj.friend then
                return
            end
        end

        if shouldIgnoreConfiguredDanger(source, obj, dangerousObj, target) then
            return
        end

        if not shouldEvaluateDanger(dangerousObj, target) then
            return
        end

        if not obj.isBetween(source, target, dangerousObj.radius + 3) then
            return
        end

        return true
    end)

    return foundDanger ~= nil
end

local function checkEnemiesInPath(source, target, blacklistSet, ignoreKnockbackHazards)
    local foundDanger = AA.enemies.find(function(enemy)
        for buffId, buffInfo in pairs(dangerousBuffs) do
            if not shouldIgnoreDangerId(buffId, blacklistSet, ignoreKnockbackHazards) then
                local hasCorrectClass = not buffInfo.class or enemy.class3 == buffInfo.class
                local conditionMet = shouldEvaluateDanger(buffInfo)

                if hasCorrectClass
                        and conditionMet
                        and enemy.buff(buffId) then
                    return enemy.isBetween(source, target, buffInfo.radius)
                end
            end
        end

        return false
    end)

    return foundDanger ~= nil
end

local function checkEnemyChannelsInPath(source, target, blacklistSet, ignoreKnockbackHazards)
    local foundDanger = AA.enemies.find(function(enemy)
        local channelID = enemy.channelID
        if not channelID then
            return false
        end

        if shouldIgnoreDangerId(channelID, blacklistSet, ignoreKnockbackHazards) then
            return false
        end

        local channelInfo = dangerousChannels[channelID]
        if not channelInfo then
            return false
        end

        local hasCorrectClass = not channelInfo.class or enemy.class3 == channelInfo.class
        local conditionMet = shouldEvaluateDanger(channelInfo)

        if hasCorrectClass and conditionMet then
            return enemy.isBetween(source, target, channelInfo.radius)
        end

        return false
    end)

    return foundDanger ~= nil
end

local function isDangerousInPath(source, target, blacklistSet)
    if type(target) == "table" and target.exists == nil then
        -- coordinate target {x, y, z} -- no existence check needed
    elseif not target or not target.exists then
        return false
    end

    local ignoreKnockbackHazards = source.drImmune({ dr = AA.id.dr.KNOCKBACK })
    local everything = AA.triggers.plus(AA.units).plus(AA.dynamicObjects)
    if checkObjectsInPath(everything, dangerousObjects, source, target, blacklistSet, ignoreKnockbackHazards) then
        return true
    end

    if checkEnemiesInPath(source, target, blacklistSet, ignoreKnockbackHazards) then
        return true
    end

    if checkEnemyChannelsInPath(source, target, blacklistSet, ignoreKnockbackHazards) then
        return true
    end

    return false
end

local safeToCharge = function(unit, arg1, arg2, arg3, arg4)
    local options = resolveOptionsArg(arg1, arg2, arg3, arg4)
    local blacklistSet = buildBlacklistSet(options)

    if arg1 == nil or isOptionsArg(arg1) then
        if AA.player.rooted then
            return false, "Player rooted"
        end

        if isDangerousInPath(AA.player, unit, blacklistSet) then
            return false, "Danger between player and target"
        end

        return true
    end

    if type(arg1) == "table" then
        if unit.rooted then
            return false, "Source rooted"
        end

        if not arg1.exists then
            return false, "Target does not exist"
        end

        if isDangerousInPath(unit, arg1, blacklistSet) then
            return false, "Danger between source and target"
        end

        return true
    end

    if type(arg1) == "number" and type(arg2) == "number" and type(arg3) == "number" then
        if unit.rooted then
            return false, "Source rooted"
        end

        local target = { x = arg1, y = arg2, z = arg3 }
        if isDangerousInPath(unit, target, blacklistSet) then
            return false, "Danger between source and coordinates"
        end

        return true
    end

    return false, "Invalid arguments"
end

local safeToChargeCache = AA.cch:new(5, safeToCharge, function(unit, arg1, arg2, arg3, arg4)
    local sourceKey = tostring(unit.guid)
    local options = resolveOptionsArg(arg1, arg2, arg3, arg4)
    local blacklistKey = buildBlacklistKey(options)
    local key

    if arg1 == nil or isOptionsArg(arg1) then
        key = sourceKey
    elseif type(arg1) == "table" then
        key = sourceKey .. "_u_" .. tostring(arg1.guid)
    elseif type(arg1) == "number" then
        key = sourceKey .. "_c_" .. arg1 .. "," .. arg2 .. "," .. arg3
    else
        key = sourceKey .. "_unknown"
    end

    if blacklistKey ~= "" then
        key = key .. "_b_" .. blacklistKey
    end

    return key
end)
AA.addObjectFunction("safeToCharge", safeToChargeCache)
