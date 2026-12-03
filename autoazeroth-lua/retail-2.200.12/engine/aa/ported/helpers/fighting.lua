-- PORTED TO AA -- aa/ported/helpers/fighting.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/fighting.lua.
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

local GetNumArenaOpponents = GetNumArenaOpponents
local GetArenaOpponentSpec = GetArenaOpponentSpec
local GetSpecializationInfoByID = GetSpecializationInfoByID

local enemyClasses = {}
local enemySpecs = {}
local enemyCombatIds = {}
local friendClasses = {}
local friendSpecs = {}
local friendCombatIds = {}
local lastUpdateTime = 0
local updateInterval = 0.5

local arenaClassTokenToId = {}

for classKey, classId in pairs(AA.id.class) do
    if classKey:sub(-5) ~= "_ICON" then
        arenaClassTokenToId[classKey:gsub("_", "")] = classId
    end
end

local function normalizeArenaClassToken(value)
    return value and value:gsub("%s+", ""):gsub("_", ""):upper()
end

local function getArenaClassId(specID)
    local _, __2, __3, __4, v5, v6, v7 = GetSpecializationInfoByID(specID)
    return arenaClassTokenToId[normalizeArenaClassToken(v5)]
            or arenaClassTokenToId[normalizeArenaClassToken(v6)]
            or arenaClassTokenToId[normalizeArenaClassToken(v7)]
end

local function updateCombatData()
    local currentTime = AA.time
    if currentTime - lastUpdateTime < updateInterval then
        return
    end

    lastUpdateTime = currentTime

    AA.enemies.loop(function(enemy)
        if not AA.arena and not enemy.combat then
            return
        end

        if enemy.player then
            enemyClasses[enemy.class3] = currentTime
            enemySpecs[enemy.specID] = currentTime
        else
            enemyCombatIds[enemy.id] = currentTime
        end
    end)

    AA.group.loop(function(friend)
        if friend.player then
            friendClasses[friend.class3] = currentTime
            friendSpecs[friend.specID] = currentTime
        else
            if friend.combat then
                friendCombatIds[friend.id] = currentTime
            end
        end
    end)

    if AA.arena then
        for i = 1, AA.ArenaOpponentCount() do
            local specID = GetArenaOpponentSpec(i)
            if specID and (not AA.retail or AA.ArenaSpecKnown(specID)) then
                enemySpecs[specID] = currentTime

                local classID = getArenaClassId(specID)
                if classID then
                    enemyClasses[classID] = currentTime
                end
            end
        end
    end

    for id, time in pairs(enemyClasses) do
        if currentTime - time > 10 then
            enemyClasses[id] = nil
        end
    end

    for id, time in pairs(enemySpecs) do
        if currentTime - time > 10 then
            enemySpecs[id] = nil
        end
    end

    for id, time in pairs(enemyCombatIds) do
        if currentTime - time > 10 then
            enemyCombatIds[id] = nil
        end
    end

    for id, time in pairs(friendClasses) do
        if currentTime - time > 10 then
            friendClasses[id] = nil
        end
    end

    for id, time in pairs(friendSpecs) do
        if currentTime - time > 10 then
            friendSpecs[id] = nil
        end
    end

    for id, time in pairs(friendCombatIds) do
        if currentTime - time > 10 then
            friendCombatIds[id] = nil
        end
    end
end

AA.fightingWithClass = function(class_ids)
    if not AA.pvp then
        return
    end
    updateCombatData()

    if type(class_ids) ~= "table" then
        class_ids = { class_ids }
    end
    for _, id in ipairs(class_ids) do
        if enemyClasses[id] then
            return true
        end
    end
    return false
end

AA.fightingWithSpec = function(spec_ids)
    if not AA.pvp then
        return
    end
    updateCombatData()

    if type(spec_ids) ~= "table" then
        spec_ids = { spec_ids }
    end
    for _, id in ipairs(spec_ids) do
        if enemySpecs[id] then
            return true
        end
    end
    return false
end

AA.fightingWithId = function(ids)
    updateCombatData()

    if type(ids) ~= "table" then
        ids = { ids }
    end
    for _, id in ipairs(ids) do
        if enemyCombatIds[id] then
            return true
        end
    end
    return false
end

AA.fightingWith = function(ids)
    updateCombatData()

    if type(ids) ~= "table" then
        ids = { ids }
    end
    for _, id in ipairs(ids) do
        if enemyClasses[id] or enemySpecs[id] or enemyCombatIds[id] then
            return true
        end
    end
    return false
end

AA.fighting = function(ids)
    updateCombatData()

    if type(ids) ~= "table" then
        ids = { ids }
    end
    for _, id in ipairs(ids) do
        if enemyClasses[id] or enemySpecs[id] or enemyCombatIds[id] then
            return true
        end
    end
    return false
end

AA.alliedWithClass = function(class_ids)
    updateCombatData()
    
    if type(class_ids) ~= "table" then
        class_ids = { class_ids }
    end
    for _, id in ipairs(class_ids) do
        if friendClasses[id] then
            return true
        end
    end
    return false
end

AA.alliedWithSpec = function(spec_ids)
    updateCombatData()
    
    if type(spec_ids) ~= "table" then
        spec_ids = { spec_ids }
    end
    for _, id in ipairs(spec_ids) do
        if friendSpecs[id] then
            return true
        end
    end
    return false
end

AA.alliedWith = function(ids)
    updateCombatData()
    
    if type(ids) ~= "table" then
        ids = { ids }
    end
    for _, id in ipairs(ids) do
        if friendClasses[id] or friendSpecs[id] or friendCombatIds[id] then
            return true
        end
    end
    return false
end

local fightingWithClass = function(unit, class_ids)
    if unit.friend and not AA.pvp then
        return
    end
    updateCombatData()

    local classes = unit.enemy and friendClasses or enemyClasses

    if type(class_ids) ~= "table" then
        class_ids = { class_ids }
    end
    for _, id in ipairs(class_ids) do
        if classes[id] then
            return true
        end

        if unit.enemy and AA.player.class3 == id then
            return true
        end
    end
    return false
end
AA.addObjectFunction("fightingWithClass", fightingWithClass)

local fightingWithSpec = function(unit, spec_ids)
    if unit.friend and not AA.pvp then
        return
    end
    updateCombatData()

    local specs = unit.enemy and friendSpecs or enemySpecs

    if type(spec_ids) ~= "table" then
        spec_ids = { spec_ids }
    end
    for _, id in ipairs(spec_ids) do
        if specs[id] then
            return true
        end

        if unit.enemy and AA.player.specID == id then
            return true
        end
    end
    return false
end
AA.addObjectFunction("fightingWithSpec", fightingWithSpec)

local fightingWithId = function(unit, ids)
    updateCombatData()

    local combatIds = unit.enemy and friendCombatIds or enemyCombatIds

    if type(ids) ~= "table" then
        ids = { ids }
    end
    for _, id in ipairs(ids) do
        if combatIds[id] then
            return true
        end
    end
    return false
end
AA.addObjectFunction("fightingWithId", fightingWithId)

local fightingWith = function(unit, ids)
    updateCombatData()

    local classes = unit.enemy and friendClasses or enemyClasses
    local specs = unit.enemy and friendSpecs or enemySpecs
    local combatIds = unit.enemy and friendCombatIds or enemyCombatIds

    if type(ids) ~= "table" then
        ids = { ids }
    end
    for _, id in ipairs(ids) do
        if classes[id] or specs[id] or combatIds[id] then
            return true
        end

        if unit.enemy and (AA.player.class3 == id or AA.player.specID == id) then
            return true
        end
    end
    return false
end
AA.addObjectFunction("fightingWith", fightingWith)

local alliedWithClass = function(unit, class_ids)
    if unit.enemy and not AA.pvp then
        return
    end
    updateCombatData()
    
    local classes = unit.enemy and enemyClasses or friendClasses
    
    if type(class_ids) ~= "table" then
        class_ids = { class_ids }
    end
    for _, id in ipairs(class_ids) do
        if classes[id] then
            return true
        end
        
        if not unit.enemy and not unit.isUnit(AA.player) and AA.player.class3 == id then
            return true
        end
    end
    return false
end
AA.addObjectFunction("alliedWithClass", alliedWithClass)

local alliedWithSpec = function(unit, spec_ids)
    if unit.enemy and not AA.pvp then
        return
    end
    updateCombatData()
    
    local specs = unit.enemy and enemySpecs or friendSpecs
    
    if type(spec_ids) ~= "table" then
        spec_ids = { spec_ids }
    end
    for _, id in ipairs(spec_ids) do
        if specs[id] then
            return true
        end
        
        if not unit.enemy and not unit.isUnit(AA.player) and AA.player.specID == id then
            return true
        end
    end
    return false
end
AA.addObjectFunction("alliedWithSpec", alliedWithSpec)

local alliedWithId = function(unit, ids)
    updateCombatData()
    
    local combatIds = unit.enemy and enemyCombatIds or friendCombatIds
    
    if type(ids) ~= "table" then
        ids = { ids }
    end
    for _, id in ipairs(ids) do
        if combatIds[id] then
            return true
        end
    end
    return false
end
AA.addObjectFunction("alliedWithId", alliedWithId)

local alliedWith = function(unit, ids)
    updateCombatData()
    
    local classes = unit.enemy and enemyClasses or friendClasses
    local specs = unit.enemy and enemySpecs or friendSpecs
    local combatIds = unit.enemy and enemyCombatIds or friendCombatIds
    
    if type(ids) ~= "table" then
        ids = { ids }
    end
    for _, id in ipairs(ids) do
        if classes[id] or specs[id] or combatIds[id] then
            return true
        end
        
        if not unit.enemy and not unit.isUnit(AA.player) and (AA.player.class3 == id or AA.player.specID == id) then
            return true
        end
    end
    return false
end
AA.addObjectFunction("alliedWith", alliedWith)
