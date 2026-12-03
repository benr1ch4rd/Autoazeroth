-- PORTED TO AA -- aa/ported/utils/objects.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utils/objects.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...;

local Object = AA.Object or Object
local _ENV = getfenv(1);

local tonumber, type, tinsert, tremove, tableSort, unpack, rawget, select = tonumber, type, tinsert, tremove, table['sort'], unpack, rawget, select;
local target, player, bin, UnitIsUnit = AA['target'], AA['player'], AA['bin'], AA['UnitIsUnit'];
local bitBand, bitBor, pi, huge, tContains, tostring = bit['band'], bit['bor'], math['pi'], math['huge'], tContains, tostring;
local setmetatable = setmetatable;
local ObjectType = AA.ObjectType or ObjectType
local min, max, pairs, ipairs = math['min'], math['max'], pairs, ipairs;
local abs = math['abs']
local wipe = wipe

-- Restore local aliases for WoW/Object APIs (faster global access).
local UnitIsVisible, UnitCastingInfo, UnitChannelInfo = UnitIsVisible, UnitCastingInfo, UnitChannelInfo

-- Workaround: UnitChannelInfo returns stale data after channel ends (Blizzard bug).
-- Track real channeling state via events and gate the API for player.
local RawUnitChannelInfo = UnitChannelInfo
local playerChanneling = false

if AA.retail then
    AA.onEvent(function(_, __2, unit)
        if unit == "player" then playerChanneling = true end
    end, "UNIT_SPELLCAST_EMPOWER_START")

    AA.onEvent(function(_, __2, unit)
        if unit == "player" then playerChanneling = false end
    end, "UNIT_SPELLCAST_EMPOWER_STOP")
end

AA.onEvent(function(_, __2, unit)
    if unit == "player" then playerChanneling = true end
end, "UNIT_SPELLCAST_CHANNEL_START")

AA.onEvent(function(_, __2, unit)
    if unit == "player" then playerChanneling = false end
end, "UNIT_SPELLCAST_CHANNEL_STOP")

AA.onEvent(function(_, __2, unit)
    if unit == "player" then playerChanneling = false end
end, "UNIT_SPELLCAST_INTERRUPTED")

UnitChannelInfo = function(unitToken, ...)
    if not playerChanneling and (unitToken == "player" or unitToken == rawget(AA.player, "truePointer")) then
        return
    end
    return RawUnitChannelInfo(unitToken, ...)
end

local UnitIsPlayer, UnitCanAttack, UnitIsFriend = UnitIsPlayer, UnitCanAttack, UnitIsFriend
local UnitGUID, GetUnitSpeed, UnitHealth, UnitHealthMax = UnitGUID, GetUnitSpeed, UnitHealth, UnitHealthMax
--local UnitReaction, UnitDetailedThreatSituation = UnitReaction, UnitDetailedThreatSituation
local GetArenaOpponentSpec, GetNumArenaOpponents = GetArenaOpponentSpec, GetNumArenaOpponents
local GetSpecializationInfoByID = GetSpecializationInfoByID
local GetPowerRegen = GetPowerRegen
local UnitClass = UnitClass
local UnitName = UnitName
local ObjectName = ObjectName or UnitName
local ObjectGUID = AA.ObjectGUID or ObjectGUID or UnitGUID
local ObjectBoundingRadius = AA.ObjectBoundingRadius or ObjectBoundingRadius
local ObjectPosition = AA.ObjectPosition or ObjectPosition
local ObjectInteract = AA.ObjectInteract or ObjectInteract
local Interact = AA.Interact or Interact
local InteractUnit = AA.InteractUnit or InteractUnit
--local IsFalling = IsFalling
local UnitGetTotalAbsorbs = UnitGetTotalAbsorbs
local UnitGetTotalHealAbsorbs = UnitGetTotalHealAbsorbs
--local UnitAttackSpeed = UnitAttackSpeed
local ObjectID = AA.ObjectID or ObjectID
local ObjectRotation = AA.ObjectRotation or ObjectRotation
local ObjectRawRotation = AA.ObjectRawRotation or ObjectRawRotation
local UnitLevel = UnitLevel
--local UnitClassification = UnitClassification
--local UnitEffects = UnitEffects

-- Frequently used WoW API locals for perf (they will become upvalues of handlers)
local UnitIsGhost, UnitIsDeadOrGhost = UnitIsGhost, UnitIsDeadOrGhost
local UnitIsAFK, UnitInRaid, UnitInParty = UnitIsAFK, UnitInRaid, UnitInParty
--local UnitThreatSituation = UnitThreatSituation
--local UnitGetIncomingHeals = UnitGetIncomingHeals
local UnitAffectingCombat = UnitAffectingCombat
local UnitIsCharmed = UnitIsCharmed
local UnitInVehicle = UnitInVehicle
--local UnitRace = UnitRace
--local GetWeaponEnchantInfo = GetWeaponEnchantInfo
local GetShapeshiftForm = GetShapeshiftForm
local ObjectRawPosition = AA.ObjectRawPosition or ObjectRawPosition
local ObjectHeight = AA.ObjectHeight or ObjectHeight
local ObjectCreator = AA.ObjectCreator or ObjectCreator
local CreatureType = AA.CreatureType
local GameObjectType = AA.GameObjectType or GameObjectType

-- Dep-provided object helpers
local ObjectSpecializationID = ObjectSpecializationID
local ObjectCastingTarget = AA.ObjectCastingTarget
local ObjectTarget = AA.ObjectTarget

local TargetUnit = AA.protected.TargetUnit
local FocusUnit = AA.protected.FocusUnit

local TraceLine = AA.TraceLine

AA['formHeights'] = { DRUID = { 2.1731694030762, 1.7891782156326, 1.359416 } };
local longTermCache = {};
local shortTermCache = {};
local rotationCache = {};

local collectionMethods = {
    filter = function(array, predicate)
        local result = {}
        for i = 1, #array do
            if predicate(array[i]) then
                result[#result + 1] = array[i]
            end
        end
        AA.immerseOL(result)
        return result
    end,

    rect = function(objects, x1, y1, z1, x2, y2, z2, radius, filter)
        local result = {};
        for i = 1, #objects do
            if (not filter or filter(objects[i])) then
                local ox, oy, oz = objects[i].position();
                if (ox and oy and oz and AA.inRect(x1, y1, z1, ox, oy, oz, x2, y2, z2)) then
                    result[#result + 1] = objects[i];
                end
            end
        end
        AA.immerseOL(result);
        return result;
    end,

    arc = function(objects, x, y, z, radius, angle, facing, filter)
        local result = {};
        for i = 1, #objects do
            if (not filter or filter(objects[i])) then
                local ox, oy, oz = objects[i].position();
                if (ox and oy and oz and AA.inArc(x, y, z, ox, oy, oz, radius, angle, facing)) then
                    result[#result + 1] = objects[i];
                end
            end
        end
        AA.immerseOL(result);
        return result;
    end,

    arcAngle = function(objects, radius, angle, segments, mainTarget)
        if not player then
            player = AA['player'];
        end
        local bestAngle, bestCount = 0, 0;
        local px, py, pz = player.position();
        local targets = {};

        for i = 1, #objects do
            if (not segments or segments(objects[i])) then
                local ox, oy, oz = objects[i].position();
                local dist = AA.Distance(px, py, pz, ox, oy, oz);
                local angleTo = AA.AnglesBetween(px, py, pz, ox, oy, oz);
                local combatReach = (not objects[i]['player'] and objects[i]['combatReach']) or 0;
                tinsert(targets, {
                    dist = dist,
                    angleTo = angleTo,
                    mainObject = (mainTarget and objects[i].isUnit(mainTarget)) or false,
                    combatreach = combatReach
                });
            end
        end

        for testAngle = 0, pi * 2, (pi * 2) / segments do
            local count = 0;
            local hasMain = false;

            for j = 1, #targets do
                if ((targets[j]['dist'] - targets[j]['combatreach']) <= radius) then
                    local targetAngle = targets[j]['angleTo'];
                    local diff = ((testAngle > targetAngle) and (testAngle - targetAngle)) or (targetAngle - testAngle);
                    local actualDiff = ((diff < pi) and diff) or ((pi * 2) - diff);
                    local degrees = actualDiff / (pi / 180);

                    if (degrees < (angle / 2)) then
                        if (mainTarget and targets[j]['mainObject']) then
                            hasMain = true;
                        end
                        count = count + 1;
                    end
                end
            end

            if ((count > bestCount) and (not mainTarget or hasMain)) then
                bestCount = count;
                bestAngle = testAngle;
            end
        end

        return bestAngle, bestCount;
    end,

    within = function(objects, range)
        local result = {};
        if not player then
            player = AA['player'];
        end

        for i = 1, #objects do
            local obj = objects[i];
            local distance = obj['distance'];
            if ((distance and (distance <= range)) or ((range == 0) and obj['meleeRange'])) then
                result[#result + 1] = obj;
            end
        end

        AA.immerseOL(result);
        return result;
    end,

    around = function(entities, reference, range, filter)
        local resultEntities = {}
        local filterExists = (filter and type(filter) == "function")
        local countAdded, countInRange = 0, 0
        range = range or 5

        local isPlayerReference = (reference.pointer == AA.player.pointer)
        if (isPlayerReference or reference.exists or (#reference == 3)) then
            if (#reference == 3) then
                local x, y, z = unpack(reference)
                for i = 1, #entities do
                    local entity = entities[i]
                    if entity.distanceToLiteral(x, y, z) <= range then
                        if filterExists then
                            if filter(entity) then
                                countAdded = countAdded + 1
                                table.insert(resultEntities, entity)
                            end
                            countInRange = countInRange + 1
                        else
                            countAdded = countAdded + 1
                            table.insert(resultEntities, entity)
                        end
                    end
                end
            else
                for i = 1, #entities do
                    local entity = entities[i]
                    if entity and (reference.pointer ~= entity.pointer) then
                        local inRange
                        if isPlayerReference and entity.initDist then
                            inRange = (entity.initDist - 4) <= range
                        elseif reference.distanceToLiteral(entity) <= range then
                            inRange = true
                        end

                        if inRange then
                            if filterExists then
                                if filter(entity) then
                                    countAdded = countAdded + 1
                                    table.insert(resultEntities, entity)
                                end
                                countInRange = countInRange + 1
                            else
                                countAdded = countAdded + 1
                                table.insert(resultEntities, entity)
                            end
                        end
                    end
                end
            end
        end

        AA.immerseOL(resultEntities)
        return countAdded, countInRange, resultEntities
    end,

    aroundPredict = function(entities, reference, range, time, filter)
        local resultEntities = {}
        local filterExists = (filter and type(filter) == "function")
        local countAdded, countInRange = 0, 0
        range = range or 5
        time = time or 0

        local isPlayerReference = (reference.pointer == AA.player.pointer)
        if (isPlayerReference or reference.exists or (#reference == 3)) then
            if (#reference == 3) then
                local x, y, z = unpack(reference)
                for i = 1, #entities do
                    local entity = entities[i]
                    local entX, entY, entZ = entity.predictPosition(time)
                    if AA.Distance(entX, entY, entZ, x, y, z) <= range then
                        if filterExists then
                            if filter(entity) then
                                countAdded = countAdded + 1
                                table.insert(resultEntities, entity)
                            end
                            countInRange = countInRange + 1
                        else
                            countAdded = countAdded + 1
                            table.insert(resultEntities, entity)
                        end
                    end
                end
            else
                local refX, refY, refZ = reference.predictPosition(time)
                for i = 1, #entities do
                    local entity = entities[i]
                    if entity and (reference.pointer ~= entity.pointer) then
                        local entX, entY, entZ = entity.predictPosition(time)
                        local predictedDist = AA.Distance(refX, refY, refZ, entX, entY, entZ)
                        if predictedDist <= range then
                            if filterExists then
                                if filter(entity) then
                                    countAdded = countAdded + 1
                                    table.insert(resultEntities, entity)
                                end
                                countInRange = countInRange + 1
                            else
                                countAdded = countAdded + 1
                                table.insert(resultEntities, entity)
                            end
                        end
                    end
                end
            end
        end

        AA.immerseOL(resultEntities)
        return countAdded, countInRange, resultEntities
    end,

    canDispelMagic = function(entities)
        for i = 1, #entities do
            local entity = entities[i]
            if entity.canDispelMagic then
                return true
            end
        end
        return false
    end,

    near = function(objects, x, y, z, radius)
        if (type(x) == "table") then
            radius = y;
            x, y, z = x.position();
        end

        local result = {};
        for i = 1, #objects do
            local obj = objects[i];
            local ox, oy, oz = obj.position();
            if (AA.Distance(ox, oy, oz, x, y, z) <= radius) then
                result[#result + 1] = obj;
            end
        end

        AA.immerseOL(result);
        return result;
    end,

    iterate = function(collection, callback, options)
        local currentTime = AA.time
        options = options or {};

        if (type(callback) ~= "function") then
            AA.printDev("error: invalid callback function in .loop method", true);
            return false;
        end

        for index = 1, #collection do
            local item = collection[index];
            local itemKey = item.guid or tostring(item.truePointer);

            if not longTermCache[itemKey] then
                longTermCache[itemKey] = currentTime;
                if callback(item, index, 0) then
                    return true;
                end
            elseif (not options['delay'] or ((currentTime - longTermCache[itemKey]) > options['delay'])) then
                shortTermCache[itemKey] = currentTime;
                if callback(item, index, currentTime - longTermCache[itemKey]) then
                    return true;
                end
            end
        end
    end,

    targeting = function(objects, target_2, filter)
        local checkFilter = true;
        if not filter then
            checkFilter = false;
        elseif (type(filter) == "string") then
            local role = filter;
            function filter(unit)
                return (unit['role'] == role) or ((role == "cds") and unit['cds']);
            end
        elseif (type(filter) == "table") then
            local roles = filter;
            function filter(unit)
                for _, role in ipairs(roles) do
                    if ((unit['role'] == role) or ((role == "cds") and unit['cds'])) then
                        return true;
                    end
                end
            end
        end

        local count = 0;
        local total = 0;

        for _, obj in ipairs(objects) do
            if (target_2['exists'] and obj['target'].isUnit(target_2)) then
                if checkFilter then
                    if filter(obj) then
                        count = count + 1;
                    end
                    total = total + 1;
                else
                    count = count + 1;
                end
            end
        end

        return count, total;
    end,

    stomp = function(targets, callback, options)
        local currentTime = AA.time
        options = options or {}

        if not callback then
            AA.printDev("No callback function was passed to .stomp()!", true)
            return false
        end

        for _, target_2 in ipairs(targets) do
            local hpCurrent = target_2.health
            local hpMax = target_2.hpMax

            if hpCurrent > 1 then
                local cacheKey = target_2.guid

                if not longTermCache[cacheKey] then
                    longTermCache[cacheKey] = currentTime
                elseif not options.delay or ((currentTime - longTermCache[cacheKey]) > options.delay) then
                    shortTermCache[cacheKey] = currentTime

                    -- void tendrils
                    if target_2.id == 65282 and (target_2.dist > 10 or (target_2.dist < 10 and not player.rooted)) then
                        -- Skip this target
                    else
                        if callback(target_2, currentTime - longTermCache[cacheKey]) then
                            return true
                        end
                    end
                end
            end
        end

        return
    end,

    priority = function(collection, priorityFunc)
        local isCallable = type(priorityFunc) == "function" or
                (type(priorityFunc) == "table"
                        and getmetatable(priorityFunc)
                        and getmetatable(priorityFunc).__call)

        if not isCallable then
            AA.printDev("error: priority function must be a function or callable object", true)
            return nil
        end

        if #collection == 0 then
            return nil
        end

        local bestEntity
        local bestScore

        for i = 1, #collection do
            local entity = collection[i]
            local score = priorityFunc(entity)

            if score ~= nil and (bestScore == nil or score > bestScore) then
                bestScore = score
                bestEntity = entity
            end
        end

        return bestEntity, bestScore
    end,

    track = function(objects, callback, options)
        local currentTime = AA['time'];
        options = options or {};

        if not callback then
            AA.printDev("No callback function passed to .track()!", true);
            return false;
        end

        for i = 1, #objects do
            local obj = objects[i];
            local key = obj.guid or tostring(obj.pointer);

            if not longTermCache[key] then
                longTermCache[key] = currentTime;
                if callback(obj, 0) then
                    return true;
                end
            elseif (not options['delay'] or ((currentTime - longTermCache[key]) > options['delay'])) then
                shortTermCache[key] = currentTime;
                if callback(obj, currentTime - longTermCache[key]) then
                    return true;
                end
            end
        end
    end,

    plus = function(list1, list2)
        local result = {};
        for i = 1, #list1 do
            result[#result + 1] = list1[i];
        end
        for i = 1, #list2 do
            result[#result + 1] = list2[i];
        end
        AA.immerseOL(result);
        return result;
    end
};

local objectListNames = {
    "objects",
    "group",
    "fullGroup",
    "friends",
    "enemies",
    "allEnemies",
    "missiles",
    "enemyPets",
    "friendlyPets",
    "areaTriggers",
    "totems",
    "friendlyTotems",
    "units",
    "players",
    "pets",
    "wwClones",
    "dead"
}

if not AA.retail then
    tinsert(objectListNames, 2, "dynamicObjects")
end

local unitTypes = {
    player = true,
    target = true,
    focus = true,
    mouseover = true,
    pet = true
}

local function getSpecialUnit(unitName)
    if unitTypes[unitName] then
        return Object(unitName);
    elseif (unitName == "healer") then
        if AA.internal.fullGroup then
            for _, unit in ipairs(AA.internal.fullGroup) do
                if (unit['role'] == "healer") then
                    return unit['pointer'];
                end
            end
        end
    elseif (unitName == "tank") then
        if AA.internal.fullGroup then
            for _, unit in ipairs(AA.internal.fullGroup) do
                if (unit['role'] == "tank") then
                    return unit['pointer'];
                end
            end
        end
    elseif (unitName == "enemyHealer") then
        if (AA['instanceType2'] ~= "none") then
            if AA.internal.enemies then
                for _, unit in ipairs(AA.internal.enemies) do
                    if ((unit['role'] == "healer") and not unit['dead']) then
                        return unit['pointer'];
                    end
                end
            end
        end
    end

    return false;
end

local objectFunctionCallbacks = {};
AA.addObjectFunction = function(name, func)
    objectFunctionCallbacks[name:lower()] = func;
end;
AA['objectFunctionCallbacks'] = objectFunctionCallbacks;

local objectAttributeCallbacks = {};
AA.addObjectAttribute = function(name, func)
    local wrappedFunc = function(unit)
        local function compute()
            return func(unit)
        end
        return unit.cacheReturn(name, name, 1, compute, "single")
    end
    objectAttributeCallbacks[name:lower()] = wrappedFunc;
end;
AA['objectAttributeCallbacks'] = objectAttributeCallbacks;

local listFunctionCallbacks = {};
AA.addListFunction = function(name, func)
    listFunctionCallbacks[name:lower()] = func;
end;
AA['listFunctionCallbacks'] = listFunctionCallbacks;

-- Cache for key names and number extraction
local keyNameCache = {};
local keyNumberCache = {};

-- Cache for lowercase string conversions
local lowerCache = {};
local function getLower(str)
    local lower = lowerCache[str];
    if not lower then
        lower = str:lower();
        lowerCache[str] = lower;
    end
    return lower;
end

-- Unit prototype
local unitPrototype = {
    isUnit = function()
        return false;
    end,
    hp = 100
};
AA['unitPrototype'] = unitPrototype;

local function cacheTemplateFunction(cacheKey, funcArg, index, cacheObj, targetFunc, mode, ...)
    if (type(mode) == "function") then
        local _, idx = mode(funcArg)
        local actualFunc = ((type(targetFunc) == "string") and _ENV[targetFunc]) or targetFunc
        local res = select(idx or index, actualFunc(...))
        local resultValue = (res ~= nil) and res or false

        cacheObj[cacheKey] = resultValue
        cacheObj['cacheLiteral'][cacheKey] = resultValue
        return resultValue
    elseif (type(mode) == "number") then
        local actualFunc = ((type(targetFunc) == "string") and _ENV[targetFunc]) or targetFunc
        local res = select(mode, actualFunc(...))
        local resultValue = (res ~= nil) and res or false

        cacheObj[cacheKey] = resultValue
        cacheObj['cacheLiteral'][cacheKey] = resultValue
        return resultValue
    elseif (mode == "single") then
        local actualFunc = ((type(targetFunc) == "string") and _ENV[targetFunc]) or targetFunc
        local result = actualFunc(...)
        local resultValue = result or false

        cacheObj[cacheKey] = resultValue
        cacheObj['cacheLiteral'][cacheKey] = resultValue
        return resultValue
    else
        local actualFunc = ((type(targetFunc) == "string") and _ENV[targetFunc]) or targetFunc
        local res = select(index, actualFunc(...))
        local resultValue = (res ~= nil) and res or false

        if (index == 1) then
            cacheObj[cacheKey] = resultValue
            cacheObj['cacheLiteral'][cacheKey] = resultValue
        else
            cacheObj[cacheKey .. index] = resultValue
            cacheObj['cacheLiteral'][cacheKey .. index] = resultValue
        end
        return resultValue
    end
end
AA['objectCacheReturnTemplate'] = cacheTemplateFunction

local objectsByGUID = {};
AA['objectsByGUID'] = objectsByGUID;
AA['total'] = 0;

-- Create property handlers lookup table
local propertyHandlers = {};

-- Initialize all property handlers
local function initializePropertyHandlers()
    local handlers = propertyHandlers;

    -- Helper to create simple cache handlers
    local function simpleCacheHandler(func, mode, ...)
        local args = { ... }
        return function(unit, key, numberPart, cacheReturn)
            -- A pointerless unit (a stale/empty AA.target with no live object)
            -- would pass nil as the pointer, and a native like UnitLevel throws
            -- "bad argument #1" rather than returning nil -- which crashed an imported
            -- Elemental rotation 353x when isBossHelper read AA.target.level on a
            -- dead target. Any property of a unit with no pointer is simply nil.
            local ptr = unit.truePointer
            if ptr == nil then return nil end
            return cacheReturn(key, key, numberPart or 1, func, mode or "single", ptr, unpack(args));
        end
    end

    -- Generic small helpers to avoid per-call closures
    -- (Kept adjacent to their primary handlers below for readability.)
    local function identity(x)
        return x
    end
    local function rawPositionForPointer(pointer)
        return ObjectRawPosition(pointer)
    end

    -- Distance handlers
    handlers.distance = function(unit, key, numberPart, cacheReturn)
        if not player then
            player = AA['player'];
        end
        return cacheReturn(key, key, 1, unit.distanceTo, "single", player);
    end
    handlers.dist = handlers.distance;

    -- Position handlers
    handlers.x = function(unit, key)
        local x, y, z = unit.position();
        return x;
    end

    handlers.y = function(unit, key)
        local x, y, z = unit.position();
        return y;
    end

    handlers.z = function(unit, key)
        local x, y, z = unit.position();
        return z;
    end

    -- Pointer/unit handlers
    handlers.pointer = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, identity, "single", unit.truePointer);
    end
    handlers.unit = handlers.pointer;

    -- Raw position handler
    handlers.rawposition = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, rawPositionForPointer, "single", unit.pointer);
    end

    -- Position method handler
    handlers.position = function(unit)
        return unit['position'];
    end

    local function dummyCorpsePosition() return 0, 0, 0 end
    handlers.corpseposition = function(unit)
        if not player.isUnit(unit) then return dummyCorpsePosition end
        return AA.GetCorpsePosition
    end

    -- Transport handler
    handlers.ontransport = function(unit, key, numberPart, cacheReturn)
        return (ObjectMover and cacheReturn(key, key, numberPart or 1, ObjectMover, "single", unit.truePointer))
                or false;
    end

    -- TTD handler
    handlers.ttd = function(unit)
        if not unit.TimeToDie then
            return 8888;
        end
        return unit.TimeToDie();
    end

    -- Status handlers
    handlers.charmed = function(unit, key, numberPart, cacheReturn)
        if not unit.truePointer then
            return false;
        end
        return cacheReturn(key, key, numberPart or 1, UnitIsCharmed, "single", unit.truePointer);
    end

    local function cooldownsTotalPositive(unit)
        return unit.cooldowns().total > 0
    end
    handlers.cds = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, cooldownsTotalPositive, "single", unit);
    end
    handlers.bursting = handlers.cds;

    local function attackersTotalPositive(unit)
        return unit.attackers().total > 0
    end
    handlers.attacked = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, attackersTotalPositive, "single", unit);
    end

    local function cooldownsMaxRemains(unit)
        return unit.cooldowns().maxRemains or 0
    end
    handlers.cdsremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, cooldownsMaxRemains, "single", unit);
    end
    handlers.cooldownsremains = handlers.cdsremains;

    local function cooldownsMaxUptime(unit)
        return unit.cooldowns().maxUptime or 0
    end
    handlers.cdsuptime = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, cooldownsMaxUptime, "single", unit);
    end
    handlers.cooldownsuptime = handlers.cdsUptime;

    local carryingFlagCached = AA.cch:new(50, function(unit)
        if AA.flagMaps[AA.mapID] then
            local flags = unit.buffFrom(AA.pvpFlags);
            if flags and flags[1] then
                return flags[1];
            end
        end

        if AA.mapID == AA.id.map.TEMPLE_OF_KOTMOGU then
            local debuffs = unit.debuffFrom(AA.pvpFlags);
            return debuffs and debuffs[1] or false;
        end

        return false;
    end)
    handlers.carryingflag = function(unit, key, numberPart, cacheReturn)
        local result = carryingFlagCached(unit)
        return cacheReturn(key, key, numberPart or 1, identity, "single", result)
    end
    handlers.hasflag = handlers.carryingflag;

    handlers.movingtoward = function(unit)
        return unit['movingToward'];
    end
    handlers.movingtowards = handlers.movingtoward;

    handlers.classliteral = function(unit)
        return unit['class2'];
    end

    handlers.mindgamesremains = function(unit)
        local remains = 0;
        for _, debuff in ipairs(unit.debuffs) do
            if (debuff[10] == 375901) then
                remains = remains + debuff[13];
            end
        end
        return remains;
    end
    handlers.mgr = handlers.mindgamesremains;

    local function isDeadHelper(unit)
        if not unit.truePointer or not unit['exists'] then
            return false
        end
        return UnitIsDeadOrGhost(unit.truePointer)
    end
    handlers.dead = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, isDeadHelper, "single", unit);
    end

    local function isGhostHelper(unit)
        if not unit.truePointer or not unit['exists'] then
            return false
        end
        return UnitIsGhost(unit.truePointer)
    end
    handlers.ghost = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, isGhostHelper, "single", unit);
    end

    local function UnitFallingHelper(unit)
        if (unit.truePointer == AA['player']['pointer']) then
            return IsFalling("player");
        end
        if not unit['exists'] then
            return false;
        end
        return false
    end
    handlers.falling = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 0.1, UnitFallingHelper, "single", unit)
    end
    handlers.isfalling = handlers.falling;

    handlers.race = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, UnitRace, "single", unit.pointer);
    end

    local function UnitRaceIdHelper(pointer)
        return select(3, UnitRace(pointer))
    end
    handlers.raceid = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, UnitRaceIdHelper, "single", unit.pointer);
    end

    local function UnitNameHelper(unit)
        if not unit or not unit.truePointer then
            return nil
        end
        return ObjectName(unit.truePointer)
    end
    handlers.name = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, UnitNameHelper, "single", unit)
    end

    local function UnitGUIDHelper(unit)
        if not unit then
            return nil
        end

        if unit.truePointer then
            return ObjectGUID(unit.truePointer)
        end

        if unit.ref == "player" then
            return UnitGUID("player")
        end

        return nil
    end
    handlers.guid = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, UnitGUIDHelper, "single", unit)
    end

    handlers.visible = function(unit, key, numberPart, cacheReturn)
        if not unit.truePointer then
            return false
        end

        local unitType = unit['type']
        if unitType and unitType ~= 5 and unitType ~= 6 then
            return true
        end

        return cacheReturn(key, key, numberPart or 1, UnitIsVisible, "single", unit.truePointer)
    end
    handlers.exists = handlers.visible;

    handlers.phased = function(unit, key, numberPart, cacheReturn)
        if not UnitPhaseReason or not unit.truePointer then
            return false
        end

        local ok, phaseReason = pcall(UnitPhaseReason, unit.truePointer)
        return ok and phaseReason ~= nil and phaseReason == 0
    end

    handlers.dragonspeed = function(unit)
        local horizontal, vertical = nil;
        if GetDragonridingSpeed then
            horizontal, vertical = GetDragonridingSpeed(unit.truePointer);
        else
            local C_PlayerInfo_GetGlidersInfo = C_PlayerInfo and C_PlayerInfo.GetGlidersInfo
            horizontal = C_PlayerInfo_GetGlidersInfo and select(3, C_PlayerInfo_GetGlidersInfo()) or 0;
            vertical = 0;
        end
        return { horizontal = horizontal, vertical = vertical };
    end
    handlers.dspeed = handlers.dragonspeed;

    handlers.classification = simpleCacheHandler(UnitClassification);

    handlers.effects = function(unit)
        if not unit['exists'] then
            return {};
        end
        if UnitEffects then
            local effects = UnitEffects(unit.truePointer);
            for _, effect in ipairs(effects) do
                effect.position = function()
                    return effect['x'], effect['y'], effect['z'];
                end;
            end
            AA.immerseOL(effects);
            return effects;
        end
        return {};
    end

    -- Spec helpers (adjacent)
    local function getSpecHelper(unit)
        local inspectData = AA.inspectCache[unit.guid]
        if inspectData and inspectData.specName then
            return inspectData.specName
        end

        if not unit.enemy then
            if not AA.retail and unit.distLiteral > 25 then
                return
            end
            AA.queueInspect(unit.guid)
        end

        if GetArenaOpponentSpec then
            for i = 1, AA.ArenaOpponentCount() do
                if unit.isUnit(AA["arena" .. i]) then
                    local arenaSpec = GetArenaOpponentSpec(i)
                    if arenaSpec and (not AA.retail or AA.ArenaSpecKnown(arenaSpec)) then
                        return select(2, GetSpecializationInfoByID(arenaSpec))
                    end
                    break
                end
            end
        end

        if ObjectSpecializationID then
            return AA.specIdToString[ObjectSpecializationID(unit.pointer)]
        end

        return "unknown"
    end

    handlers.spec = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getSpecHelper, "single", unit)
    end
    handlers.specialization = handlers.spec;

    local function getSpecIdHelper(unit)
        local inspectData = AA.inspectCache[unit.guid]
        if inspectData and inspectData.specID then
            return inspectData.specID
        end

        if unit.pointer and not UnitCanAttack("player", unit.pointer) then
            if not AA.retail and unit.distLiteral > 25 then
                return
            end
            AA.queueInspect(unit.guid)
        end

        if GetArenaOpponentSpec then
            for i = 1, AA.ArenaOpponentCount() do
                if unit.isUnit(AA["arena" .. i]) then
                    local arenaSpec = GetArenaOpponentSpec(i)
                    if arenaSpec and (not AA.retail or AA.ArenaSpecKnown(arenaSpec)) then
                        return arenaSpec
                    end
                    break
                end
            end
        end

        if ObjectSpecializationID then
            return ObjectSpecializationID(unit.pointer)
        end

        return 0
    end

    handlers.specid = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getSpecIdHelper, "single", unit)
    end

    handlers.inspect = function(unit)
        return AA.inspectCache[unit.guid] or false
    end
    handlers.inspectinfo = handlers.inspect;

    handlers.distanceto = function(unit)
        return unit['distanceTo'];
    end
    handlers.distancefrom = handlers.distanceto;
    handlers.distancetounit = handlers.distanceto;
    handlers.distancefromunit = handlers.distanceto;

    -- Time since direction change helper (adjacent)
    local function timeSinceDirectionChangeHelper(unit)
        local currentTime = AA['time']
        local defaultTime = 999
        local guid = unit['guid']
        if not guid then
            return defaultTime
        end

        local rotation = unit['rotation']
        if not rotation then
            return defaultTime
        end

        if not rotationCache[guid] then
            rotationCache[guid] = {}
        end
        local cache = rotationCache[guid]
        cache[#cache + 1] = { dir = rotation, time = currentTime }

        for i = 1, #cache do
            if (abs(cache[i]['dir'] - rotation) > 0.03) then
                return currentTime - cache[i]['time']
            end
        end
        return defaultTime
    end
    handlers.timesincedirectionchange = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, timeSinceDirectionChangeHelper, "single", unit);
    end

    -- Helpers for buff/debuff counts (adjacent for visibility)
    local function countBuffsHelper(unit)
        local buffs = unit['buffs'] or {}
        local n = 0
        for i = 1, #buffs do
            if buffs[i] then
                n = n + 1
            end
        end
        return n
    end
    local function countDebuffsHelper(unit)
        local debuffs = unit['debuffs'] or {}
        local n = 0
        for i = 1, #debuffs do
            if debuffs[i] then
                n = n + 1
            end
        end
        return n
    end

    handlers.buffcount = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, countBuffsHelper, "single", unit);
    end

    handlers.debuffcount = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, countDebuffsHelper, "single", unit);
    end

    -- Enchant helpers (adjacent)
    local function getMainEnchant()
        return select(4, GetWeaponEnchantInfo())
    end
    local function getOffEnchant()
        return select(8, GetWeaponEnchantInfo())
    end
    local function getMainEnchantRemainsSec()
        local remains = select(2, GetWeaponEnchantInfo())
        return remains and (remains / 1000) or 0
    end
    local function getOffEnchantRemainsSec()
        local remains = select(6, GetWeaponEnchantInfo())
        return remains and (remains / 1000) or 0
    end

    handlers.mainhandenchant = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getMainEnchant, "single");
    end

    handlers.mainhandenchantremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getMainEnchantRemainsSec, "single");
    end

    handlers.offhandenchant = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getOffEnchant, "single");
    end

    handlers.offhandenchantremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getOffEnchantRemainsSec, "single");
    end

    handlers.buffs = function(unit)
        return AA.UnitBuffs(unit)
    end

    handlers.debuffs = function(unit)
        return AA.UnitDebuffs(unit)
    end

    -- Magic/enrage count helpers (adjacent)
    local function magicDebuffCountHelper(unit)
        local debuffs = unit['debuffs'] or {}
        local count = 0
        for i = 1, #debuffs do
            if debuffs[i] and debuffs[i][4] == "Magic" then
                count = count + 1
            end
        end
        return count
    end
    local function magicBuffCountHelper(unit)
        local buffs = unit['buffs'] or {}
        local count = 0
        for i = 1, #buffs do
            if buffs[i] and buffs[i][4] == "Magic" then
                count = count + 1
            end
        end
        return count
    end
    local function enrageBuffCountHelper(unit)
        local buffs = unit['buffs'] or {}
        local count = 0
        for i = 1, #buffs do
            if buffs[i] and buffs[i][4] == "" then
                count = count + 1
            end
        end
        return count
    end

    handlers.magicdebuffcount = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, magicDebuffCountHelper, "single", unit);
    end

    handlers.magicbuffcount = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, magicBuffCountHelper, "single", unit);
    end
    handlers.purgecount = handlers.magicbuffcount;

    handlers.enragebuffcount = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, enrageBuffCountHelper, "single", unit);
    end
    handlers.enragecount = handlers.enragebuffcount;

    local function channelTimeLeftHelper(unit)
        if not unit['channel'] then
            return 0
        end
        local endTime = unit['channel5']
        if not endTime then
            return 0
        end
        local remains = ((endTime - (AA['time'] * 1000)) / 1000) - AA['latency']
        return (remains and (remains > 0) and remains) or 0
    end
    handlers.channeltimeleft = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, channelTimeLeftHelper, "single", unit);
    end
    handlers.channelremains = handlers.channeltimeleft;

    handlers.type = function(unit)
        return ObjectType(unit.truePointer);
    end

    handlers.attackspeed = simpleCacheHandler(UnitAttackSpeed);

    local function getSwingTimerHelper(unit)
        local attackSpeed = unit['attackspeed'];
        if not attackSpeed then
            return 0, 0;
        end

        local guid = unit['guid'];
        if not guid then
            return 0, 0;
        end

        local currentTime, swingTracker = AA['time'], AA['swingTracker'];
        local mainTimer, offTimer = 0, 0;
        local parryHasted = false;
        local isPaladin = unit['class2'] == "PALADIN";
        local hasCrusader = isPaladin and unit.buff("Seal of the Crusader");
        local crusaderMultiplier = 1.6666666666666667;

        for i = 1, #swingTracker do
            local swing = AA['swingTracker'][i];
            if (swing['guid'] == guid) then
                local timeSince = currentTime - swing['time'];
                local swingSpeed = attackSpeed;
                local wasCrusader = swing['crusader'] or false;

                if isPaladin then
                    if (wasCrusader and not hasCrusader) then
                        swingSpeed = swingSpeed * 1.6;
                        AA.debug.object("|cFFaeff45Adjusted for Seal of Crusader", "swing");
                    end
                    if ((wasCrusader == false) and hasCrusader) then
                        swingSpeed = swingSpeed * crusaderMultiplier;
                    end
                end

                if (swing['miss'] == "PARRY") then
                    swingSpeed = swingSpeed * 0.2;
                    if (timeSince <= (swingSpeed + 0.2)) then
                        AA.debug.object("|cFFaeff45Adjusted for Parry Hasting", "swing");
                        parryHasted = true;
                        mainTimer = swingSpeed - timeSince;
                        break ;
                    end
                elseif ((timeSince <= swingSpeed) and (not parryHasted or (timeSince > (swingSpeed * 0.2)))) then
                    if swing['isOffhand'] then
                        if (offTimer == 0) then
                            offTimer = swingSpeed - timeSince;
                        end
                    elseif (mainTimer == 0) then
                        mainTimer = swingSpeed - timeSince;
                    end
                end
            end
        end

        return mainTimer, offTimer;
    end
    handlers.swingtimer = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getSwingTimerHelper, "multi", unit);
    end

    local function getIdHelper(unit)
        local id;
        local success, result = pcall(ObjectID, unit.truePointer);
        id = (success and result) or 0;

        if AreaTriggerSpell and id == 0 and unit.type == 11 then
            local triggerData = AreaTriggerSpell(unit.truePointer);
            if triggerData and triggerData.spellID2 and triggerData.spellID2 ~= 0 then
                return triggerData.spellID2;
            end
        end

        return id;
    end
    handlers.id = function(unit, key, numberPart, cacheReturn)
        if not unit.truePointer then
            return 0;
        end
        if not unit['exists'] then
            return 0;
        end

        return cacheReturn(key, key, numberPart or 1, getIdHelper, "single", unit);
    end
    handlers.objectid = handlers.id;

    handlers.immunemagicinfo = function(unit)
        return function()
            return AA.ImmuneMagic(unit);
        end;
    end

    handlers.immunephysicalinfo = function(unit)
        return function()
            return AA.ImmunePhysical(unit);
        end;
    end

    -- Effects-only immunity flags (adjacent)
    local function effectsImmunityFlagHelper(unit, kind)
        if kind == "magic" then
            local _, info = AA.ImmuneMagic(unit)
            return info['spell'] and true or false
        else
            local _, info = AA.ImmunePhysical(unit)
            return info['spell'] and true or false
        end
    end

    handlers.immunephysicaleffects = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return false;
        end

        return cacheReturn(key, key, numberPart or 1, effectsImmunityFlagHelper, "single", unit, "physical");
    end

    handlers.immunemagiceffects = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return false;
        end

        return cacheReturn(key, key, numberPart or 1, effectsImmunityFlagHelper, "single", unit, "magic");
    end

    -- Shared helpers for CC immunity lookups
    local function ccImmunitySpellHelper(unit, ccType)
        return (select(1, AA.ImmuneCC(unit, ccType)))
    end
    local function ccImmunityRemainsHelper(unit, ccType)
        local _, remains = AA.ImmuneCC(unit, ccType)
        return remains
    end

    handlers.immuneknockback = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "knockback")
    end

    handlers.knockbackimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "knockback")
    end

    handlers.immunepoly = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "poly")
    end

    handlers.polyimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "poly")
    end

    handlers.immuneincapacitate = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "incapacitate")
    end

    handlers.incapacitateimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "incapacitate")
    end

    handlers.immunefear = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "fear")
    end

    handlers.fearimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "fear")
    end

    handlers.immunemc = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "mc")
    end

    handlers.mcimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "mc")
    end

    handlers.immunedisorient = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "disorient")
    end

    handlers.disorientimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "disorient")
    end

    handlers.immunecyclone = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "cyclone")
    end

    handlers.cycloneimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "cyclone")
    end

    handlers.immunehorror = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "horror")
    end

    handlers.horrorimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "horror")
    end

    handlers.immunesilence = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "silence")
    end

    handlers.silenceimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "silence")
    end

    handlers.immunedisarm = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "disarm")
    end
    handlers.immunedisarms = handlers.immunedisarm;

    handlers.disarmimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "disarm")
    end

    handlers.immunestun = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "stun")
    end
    handlers.immunestuns = handlers.immunestun;

    handlers.stunimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "stun")
    end

    handlers.immunesleep = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "disorient")
    end
    handlers.immunesleeps = handlers.immunesleep;

    handlers.sleepimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "disorient")
    end

    handlers.immuneslow = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "slow")
    end
    handlers.immuneslows = handlers.immuneslow;

    handlers.slowimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "slow")
    end
    handlers.slowsimmunityremains = handlers.slowimmunityremains;

    handlers.immuneroot = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunitySpellHelper, "single", unit, "root")
    end

    handlers.rootimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsHelper, "single", unit, "root")
    end

    local function ccImmunityRemainsGeneric(unit)
        local _, remains = AA.ImmuneCC(unit)
        return remains
    end

    handlers.ccimmunityremains = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return 0
        end
        return cacheReturn(key, key, numberPart or 1, ccImmunityRemainsGeneric, "single", unit);
    end

    local function immuneCCHelper(unit)
        local immune = (select(1, AA.ImmuneCC(unit)))
        return immune
    end

    handlers.immunecc = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return false
        end
        return cacheReturn(key, key, numberPart or 1, immuneCCHelper, "single", unit);
    end

    -- Interrupt/healing immunity helpers
    local function interruptImmunitySpell(unit)
        return (select(1, AA.ImmuneInterrupt(unit)))
    end
    local function interruptImmunityRemains(unit)
        return (select(2, AA.ImmuneInterrupt(unit)))
    end
    local function healingImmunitySpell(unit)
        return (select(1, AA.ImmuneHealing(unit)))
    end
    local function healingImmunityRemains(unit)
        return (select(2, AA.ImmuneHealing(unit)))
    end

    handlers.immuneinterrupt = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, interruptImmunitySpell, "single", unit)
    end
    handlers.immunekick = handlers.immuneinterrupt;
    -- Arms and Fury rotations check unit.immuneInterrupts in the plural. Without
    -- the alias the lookup returns nil and an immune target can consume a kick
    -- and GCD. Register the plural alongside the singular, as for immunedisarms.
    handlers.immuneinterrupts = handlers.immuneinterrupt;

    handlers.interruptimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, interruptImmunityRemains, "single", unit)
    end
    handlers.kickimmunityremains = handlers.interruptimmunityremains;

    handlers.immunehealing = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, healingImmunitySpell, "single", unit)
    end
    handlers.immuneheal = handlers.immunehealing;

    handlers.healimmunityremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, healingImmunityRemains, "single", unit)
    end
    handlers.healingimmunityremains = handlers.healimmunityremains;

    local function damageImmunityRemainsHelper(unit, kind)
        if kind == "magic" then
            local immune = (select(1, AA.ImmuneMagic(unit)))
            return max(immune.remains, immune['targeted'].remains)
        else
            local immune = (select(1, AA.ImmunePhysical(unit)))
            return max(immune.remains, immune['targeted'].remains)
        end
    end

    handlers.magicdamageimmunityremains = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return 0
        end
        return cacheReturn(key, key, numberPart or 1, damageImmunityRemainsHelper, "single", unit, "magic");
    end
    handlers.mdir = handlers.magicdamageimmunityremains;

    handlers.physicaldamageimmunityremains = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return 0
        end
        return cacheReturn(key, key, numberPart or 1, damageImmunityRemainsHelper, "single", unit, "physical");
    end

    local function effectsImmunityRemainsHelper(unit, kind)
        if kind == "magic" then
            local _, effects = AA.ImmuneMagic(unit)
            return max(effects.remains, effects['targeted'].remains)
        else
            local _, effects = AA.ImmunePhysical(unit)
            return max(effects.remains, effects['targeted'].remains)
        end
    end

    handlers.magiceffectimmunityremains = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return 0
        end
        return cacheReturn(key, key, numberPart or 1, effectsImmunityRemainsHelper, "single", unit, "magic");
    end

    handlers.physicaleffectimmunityremains = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return 0
        end
        return cacheReturn(key, key, numberPart or 1, effectsImmunityRemainsHelper, "single", unit, "physical");
    end

    local function damageImmunityFlagHelper(unit, kind)
        if kind == "magic" then
            local immune = (select(1, AA.ImmuneMagic(unit)))
            return immune['spell'] and true or false
        else
            local immune = (select(1, AA.ImmunePhysical(unit)))
            return immune['spell'] and true or false
        end
    end

    handlers.immunemagicdamage = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return false
        end
        return cacheReturn(key, key, numberPart or 1, damageImmunityFlagHelper, "single", unit, "magic");
    end

    handlers.immunephysicaldamage = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return false
        end
        return cacheReturn(key, key, numberPart or 1, damageImmunityFlagHelper, "single", unit, "physical");
    end

    local function anyImmunityFlagHelper(unit, kind)
        if kind == "magic" then
            local damage, effects = AA.ImmuneMagic(unit)
            return (damage['spell'] or effects['spell']) and true or false
        else
            local damage, effects = AA.ImmunePhysical(unit)
            return (damage['spell'] or effects['spell']) and true or false
        end
    end

    handlers.immunemagic = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return false
        end
        return cacheReturn(key, key, numberPart or 1, anyImmunityFlagHelper, "single", unit, "magic");
    end

    handlers.immunephysical = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return false
        end
        return cacheReturn(key, key, numberPart or 1, anyImmunityFlagHelper, "single", unit, "physical");
    end

    -- GENERIC IMMUNITY (2.187.46). "Nothing I do will land on this target."
    --
    -- MEASURED: 107 read sites across the shipped AA bundles say
    -- `if target.immune then return end`, and there was NO handlers.immune -- so
    -- the key lowercased to "immune", found nothing, and returned nil. Every one
    -- of those guards was a no-op, FAIL-OPEN: the bot happily kept attacking a
    -- target under Divine Shield / Ice Block. (The neighbouring `.immuneMagic`
    -- and `.immunePhysical` reads were fine all along -- immunemagic and
    -- immunephysical DO exist -- which is exactly why the gap went unnoticed.)
    --
    -- Defined as BOTH schools immune, because that is the state the callers are
    -- testing for: a full damage immunity, not a school-specific one. Anything
    -- narrower already has its own handler and callers should use that. The two
    -- sub-reads pass the SUB-KEYS to cacheReturn so they share cache entries with
    -- a direct unit.immuneMagic / unit.immunePhysical read rather than computing
    -- the same flags twice.
    handlers.immune = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['totem'] then
            return false
        end
        local magic = cacheReturn("immunemagic", "immunemagic", numberPart or 1,
                                  anyImmunityFlagHelper, "single", unit, "magic")
        if not magic then return false end
        return cacheReturn("immunephysical", "immunephysical", numberPart or 1,
                           anyImmunityFlagHelper, "single", unit, "physical")
    end

    local function beastHelper(unit)
        return unit.buffFrom(AA.beastBuffs, { uptime = AA.delays.human.now })
    end
    handlers.beast = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, beastHelper, "single", unit);
    end

    local function beastRemainsHelper(unit)
        return unit.buffFromRemains(AA.beastBuffs)
    end
    handlers.beastremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, beastRemainsHelper, "single", unit);
    end

    local function bloodlustIDsHelper(unit)
        return AA.getDynamicCached(unit, "bloodlust", false)
    end
    handlers.bloodlust = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, bloodlustIDsHelper, "single", unit)
    end

    local function bloodlustRemainsHelper(unit)
        return AA.getDynamicRemains(unit, "bloodlust", false)
    end
    handlers.bloodlustremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, bloodlustRemainsHelper, "single", unit)
    end

    local function powerTimeToMaxHelper(unit, powerType)
        if not unit.truePointer then
            return 0
        end
        local current = UnitPower(unit.truePointer, powerType)
        local maxPower = UnitPowerMax(unit.truePointer, powerType)
        if not current or not maxPower then
            return 0
        end
        local deficit = maxPower - current
        if deficit <= 0 then
            return 0
        end

        local r1, r2 = 0, 0
        if GetPowerRegen then
            r1, r2 = GetPowerRegen(unit.truePointer)
        end
        local regen = 0
        if r1 and r1 > 0 then
            regen = r1
        end
        if r2 and r2 > 0 then
            regen = r2
        end
        if regen <= 0 then
            return math.huge
        end
        return deficit / regen
    end

    handlers.energytimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.energy)
    end
    handlers.manatimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.mana)
    end
    handlers.ragetimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.rage)
    end
    handlers.focustimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.focus)
    end
    handlers.runicpowertimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.runicpower)
    end
    handlers.soulshardstimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.soulshards)
    end
    handlers.shardstimetomax = handlers.soulshardstimetomax;
    handlers.astralpowertimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes["\108unarpower"])
    end
    handlers.aptimetomax = handlers.astralpowertimetomax;
    handlers["\108unarpowertimetomax"] = handlers.astralpowertimetomax;
    handlers.holypowertimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.holypower)
    end
    handlers.maelstromtimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.maelstrom)
    end
    handlers.chitimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.chi)
    end
    handlers.insanitytimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.insanity)
    end
    handlers.arcanechargestimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.arcanecharges)
    end
    handlers.furytimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.fury)
    end
    handlers.paintimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.pain)
    end
    handlers.essencetimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.essence)
    end
    handlers.alternatepowertimetomax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, powerTimeToMaxHelper, "single", unit, AA.powerTypes.alternatepower)
    end

    -- Cooldown handlers
    handlers.cd = function(unit)
        return function(spellIdOrName)
            if (type(spellIdOrName) == "string") then
                spellIdOrName = getLower(spellIdOrName);
                local cooldown = 0;

                local cdTracker = AA['CooldownTracker'][unit.guid];
                if cdTracker then
                    for spellId, expireTime in pairs(cdTracker) do
                        local spellName = AA['dep'].GetSpellInfo(spellId);
                        if (spellName and (getLower(spellName) == spellIdOrName)) then
                            return expireTime - AA['time'];
                        end
                    end
                end

                return cooldown;
            else
                local cooldown = 0;
                local cdTracker = AA['CooldownTracker'][unit.guid];

                if cdTracker then
                    local linkedIds = AA.linkedSpellIds[spellIdOrName]
                    if linkedIds then
                        for _, linkedId in ipairs(linkedIds) do
                            if cdTracker[linkedId] then
                                local linkedCd = cdTracker[linkedId] - AA['time']
                                if linkedCd > cooldown then
                                    cooldown = linkedCd
                                end
                            end
                        end
                    elseif cdTracker[spellIdOrName] then
                        cooldown = cdTracker[spellIdOrName] - AA['time'];
                    end
                end

                return cooldown;
            end
        end;
    end
    handlers.cooldown = handlers.cd;
    handlers.spellcd = handlers.cd;
    handlers.spellcooldown = handlers.cd;
    handlers.getcooldown = handlers.cd;
    handlers.getspellcooldown = handlers.cd;

    handlers.gcdremains = function(unit)
        if unit.ref == "player" then
            return AA.gcdRemains
        end

        local gcdRemains = 0;
        local gcdExpire = AA['GCDTracker'][unit.guid];
        if gcdExpire then
            gcdRemains = gcdExpire - AA['time'];
        end
        return gcdRemains;
    end
    handlers.gcdduration = handlers.gcdremains;

    handlers.resting = function(unit)
        if unit.ref == "player" then
            return IsResting();
        end
        return false;
    end

    handlers.facing = function(unit)
        return unit['facingUnit'];
    end
    handlers.facingunit = handlers.facing;
    handlers.isfacing = handlers.facing;
    handlers.facingtowards = handlers.facing;

    handlers.faction = simpleCacheHandler(UnitFactionGroup);

    handlers.amifacing = function(unit, key, numberPart, cacheReturn)
        local angle = numberPart or 180;
        return AA['player'].facingUnit(unit, angle);
    end
    handlers.iamfacing = handlers.amifacing;
    handlers.imfacing = handlers.amifacing;
    handlers.playerfacing = handlers.amifacing;
    handlers.playerisfacing = handlers.amifacing;

    handlers.facingunit = function(unit)
        return unit['facingUnit'];
    end
    handlers.facingobject = handlers.facingunit;

    handlers.meleerangeof = function(unit)
        return unit['meleeRangeOf'];
    end
    handlers.meleerangeto = handlers.meleerangeof;
    handlers.meleerangefrom = handlers.meleerangeof;

    handlers.prevgcd = function(unit)
        local pointerStr = unit.guid
        local tracker = AA['SpellUseTracker'][pointerStr];
        if tracker then
            for _, spell in ipairs(tracker) do
                return spell['id'];
            end
        end
    end
    handlers.previousgcd = handlers.prevgcd;
    handlers.lastcast = handlers.prevgcd;

    local function getSpeedHelper(unit)
        if unit['exists'] then
            return GetUnitSpeed(unit.truePointer)
        else
            return 0, 0, 0, 0, 0, 0, 0, 0
        end
    end
    handlers.speed = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getSpeedHelper, "multi", unit);
    end
    handlers.movespeed = handlers.speed;
    handlers.movementspeed = handlers.speed;
    handlers.getspeed = handlers.speed;

    handlers.tapped = simpleCacheHandler(UnitIsTapDenied);

    handlers.los = function(unit, key, numberPart, cacheReturn)
        if (unit.ref == "player") then
            return true;
        end

        return cacheReturn(key, key, numberPart or 1, unit.losOf, "single");
    end
    handlers.islos = handlers.los;
    handlers.loscheck = handlers.los;

    local function getCastTargetHelper(pointer)
        local target_2 = ObjectCastingTarget(pointer)
        if target_2 then
            return AA.createObject(target_2)
        else
            return { isUnit = function()
                return false
            end }
        end
    end
    handlers.casttarget = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getCastTargetHelper, "single", unit.truePointer);
    end
    handlers.spelltarget = handlers.casttarget;
    handlers.castingtarget = handlers.casttarget;
    handlers.channeltarget = handlers.casttarget;

    handlers.losliteral = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, unit.losOfLiteral, "single");
    end

    handlers.started = function(unit)
        return function(spellIdOrName, duration)
            duration = duration or 1;
            local pointerStr = tostring(unit.truePointer);
            local tracker = AA['CastStartedTracker'][pointerStr];

            if tracker then
                local currentTime = AA['time'];

                if (type(spellIdOrName) == "string") then
                    local spellName = AA['dep'].GetSpellInfo(spellIdOrName);
                    if spellName then
                        spellName = getLower(spellName);
                        for i = 1, #tracker do
                            local spellId = tracker[i]['id'];
                            if (((currentTime - tracker[i]['time']) <= duration) and spellId) then
                                local trackedName = AA['dep'].GetSpellInfo(spellId);
                                if (trackedName and (getLower(trackedName) == spellName)) then
                                    return spellId;
                                end
                            end
                        end
                    end
                elseif (type(spellIdOrName) == "table") then
                    for _, spellId in ipairs(spellIdOrName) do
                        for i = 1, #tracker do
                            local entry = tracker[i];
                            if ((entry['id'] == spellId) and ((currentTime - entry['time']) <= duration)) then
                                return spellId;
                            end
                        end
                    end
                else
                    for i = 1, #tracker do
                        local entry = tracker[i];
                        if ((entry['id'] == spellIdOrName) and ((currentTime - entry['time']) <= duration)) then
                            return entry['id'];
                        end
                    end
                end
            end
        end;
    end

    handlers.recentlyused = function(unit)
        return function(spellInput, duration, targetFilter)
            if not targetFilter
                    and type(duration) == "table"
                    and duration.isEngineObject then
                targetFilter = duration
                duration = nil
            end
            local unitKey = unit.guid
            local unitTracker = AA.SpellUseTracker[unitKey]
            if unitTracker then
                local currentTime = AA.time
                if type(spellInput) == "string" then
                    local spellName = AA.dep.GetSpellInfo(spellInput)
                    if spellName then
                        spellName = getLower(spellName)
                        for i = 1, #unitTracker do
                            local entry = unitTracker[i]
                            local spellId = entry.id
                            local timeAgo = currentTime - entry.time
                            if (not duration or timeAgo <= duration) and spellId then
                                local trackedName = AA.dep.GetSpellInfo(spellId)
                                if trackedName and (getLower(trackedName) == spellName) then
                                    if not targetFilter or entry.target.equals(targetFilter) then
                                        return { target = entry.target, timeAgo = timeAgo }
                                    end
                                end
                            end
                        end
                    end
                elseif type(spellInput) == "table" then
                    local allSpellIds = {}
                    for _, spellId in ipairs(spellInput) do
                        allSpellIds[spellId] = true
                        local linkedIds = AA.linkedSpellIds[spellId]
                        if linkedIds then
                            for __2, linkedId in ipairs(linkedIds) do
                                allSpellIds[linkedId] = true
                            end
                        end
                    end

                    for j = 1, #unitTracker do
                        local entry = unitTracker[j]
                        local timeAgo = currentTime - entry.time
                        if allSpellIds[entry.id] and (not duration or timeAgo <= duration) then
                            if not targetFilter or entry.target.equals(targetFilter) then
                                return { target = entry.target, timeAgo = timeAgo }
                            end
                        end
                    end
                else
                    local linkedIds = AA.linkedSpellIds[spellInput]
                    if linkedIds then
                        local earliestUsage
                        for _, linkedId in ipairs(linkedIds) do
                            for k = 1, #unitTracker do
                                local entry = unitTracker[k]
                                local timeAgo = currentTime - entry.time
                                if (entry.id == linkedId) and (not duration or timeAgo <= duration) then
                                    if not targetFilter or entry.target.equals(targetFilter) then
                                        if not earliestUsage or timeAgo < earliestUsage.timeAgo then
                                            earliestUsage = { target = entry.target, timeAgo = timeAgo }
                                        end
                                    end
                                end
                            end
                        end
                        if earliestUsage then
                            return earliestUsage
                        end
                    else
                        for k = 1, #unitTracker do
                            local entry = unitTracker[k]
                            local timeAgo = currentTime - entry.time
                            if (entry.id == spellInput) and (not duration or timeAgo <= duration) then
                                if not targetFilter or entry.target.equals(targetFilter) then
                                    return { target = entry.target, timeAgo = timeAgo }
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    handlers.usedrecently = handlers.recentlyused;
    handlers.recentlycast = handlers.recentlyused;
    handlers.recentcast = handlers.recentlyused;
    handlers.recent = handlers.recentlyused;
    handlers.used = handlers.recentlyused;

    handlers.role = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.GetUnitRole, "single", unit);
    end
    handlers.getrole = handlers.role;

    local function checkStealthHelper(unit)
        local unitBuffs = unit['buffs']
        if not unitBuffs then
            return false
        end
        local stealthBuffs = AA.stealthBuffs
        for i = 1, #unitBuffs do
            local buff = unitBuffs[i]
            if buff then
                local buffId = buff[10]
                if stealthBuffs[buffId] then
                    return buffId
                end
            end
        end
        return false
    end
    handlers.stealth = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, checkStealthHelper, "single", unit)
    end
    handlers.isstealth = handlers.stealth;
    handlers.isstealthed = handlers.stealth;
    handlers.stealthed = handlers.stealth;
    handlers.stealthcheck = handlers.stealth;

    local function getCreatorHelper(unit)
        local creator = ObjectCreator(unit.truePointer)
        if not creator then
            return unitPrototype
        end
        return AA.createObject(creator)
    end
    handlers.creator = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getCreatorHelper, "single", unit);
    end

    local function getCreatureTypeHelper(unit)
        local ctype = select(1, CreatureType(unit.truePointer))
        if AA.retail then
            local id = UnitCreatureTypeId and type(unit.truePointer) == "number" and UnitCreatureTypeId(unit.truePointer)
            return AA.CreatureTypeName(id, ctype)
        end
        return (ctype and AA.creatureTypes[ctype]) or "None"
    end
    handlers.creaturetype = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getCreatureTypeHelper, "single", unit)
    end
    handlers.ctype = handlers.creaturetype;

    local goTypes = AA.gameObjectTypes
    handlers.gameobjecttype = function(unit)
        return GameObjectType(unit.truePointer)
    end
    handlers.gameobjecttypename = function(unit)
        local id = GameObjectType(unit.truePointer)
        if not id then return false end
        return goTypes[id] or "Unknown"
    end

    local SLOW_TAG = { slow = true }
    local DISARM_TAG = { disarm = true }
    local STUN_TAG = { stun = true }
    local INCAPACITATE_TAG = { incapacitate = true }
    local DISORIENT_TAG = { disorient = true }
    local ROOT_TAG = { root = true }
    local SILENCE_TAG = { silence = true }
    local FEAR_TAG = { fear = true }
    local RNDSTUN_TAG = { rndstun = true }
    local CYCLONE_TAG = { cyclone = true }
    local RNDROOT_TAG = { rndroot = true }
    local HORROR_TAG = { horror = true }
    local MC_TAG = { mc = true }
    local CHARGE_TAG = { charge = true }
    local SLEEP_TAG = { sleep = true }

    -- Shared fixed-index mappers to avoid tiny closures
    -- These mappers are only used for the numeric index override.
    -- Accept the key and echo it back for readability; cacheReturn ignores it.
    local function idx1(k)
        return k, 1
    end
    local function idx2(k)
        return k, 2
    end

    handlers.slowremains = function(unit, key, numberPart, cacheReturn)
        local _, remains = AA.IsInCC(unit, SLOW_TAG)
        if remains <= 0 and unit.slowed then
            return 9999
        end
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, SLOW_TAG);
    end
    handlers.slowr = handlers.slowremains;

    handlers.slowedhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, SLOW_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.slowremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, SLOW_TAG, { minUptime = AA.delays.human.now });
    end

    local function isSlowedHelper(unit)
        if unit.player and unit.movementFlag == 2 then
            return false
        end
        if unit.falling then
            return false
        end
        local speed = unit.speed
        if speed == 0 then
            return false
        end
        return speed < 6.3
    end
    handlers.slowed = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, isSlowedHelper, "single", unit)
    end
    handlers.isslowed = handlers.slowed;
    handlers.slow = handlers.slowed;
    handlers.slowcheck = handlers.slowed;
    -- SNARED (2.187.46). 54 read sites across the shipped AA bundles use
    -- `player.snared` / `unit.snared`, which had no handler and so answered nil,
    -- leaving every kite and gap-close decision gated on it permanently false. A
    -- snare IS a movement slow, so this is an alias in the same shape as the
    -- three above it, not a new concept. (handlers.slowed is defined twice in
    -- this file; the alias is attached to both so it cannot depend on which
    -- definition wins.)
    handlers.snared = handlers.slowed;

    local function rootBeamedHelper(unit)
        if not unit.rootedhumanized then
            return false
        end
        if unit.debuffUptime(AA.id.spell.SOLAR_BEAM) < AA.delays.human.now then
            return false
        end
        return true
    end
    handlers.rootbeamed = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, rootBeamedHelper, "single", unit)
    end
    handlers.rootbeam = handlers.rootbeamed;

    local function rootBeamRemainsHelper(unit)
        local rootRemains = unit.rootremainshumanized
        if rootRemains == 0 then
            return 0
        end
        if unit.debuffUptime(AA.id.spell.SOLAR_BEAM) < AA.delays.human.now then
            return 0
        end
        local beamRemains = unit.debuffRemains(AA.id.spell.SOLAR_BEAM)
        if beamRemains == 0 then
            return 0
        end
        return rootRemains > beamRemains and beamRemains or rootRemains
    end
    handlers.rootbeamedremains = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, rootBeamRemainsHelper, "single", unit)
    end
    handlers.rootbeamremains = handlers.rootbeamedremains;

    handlers.slowed = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, isSlowedHelper, "single", unit)
    end
    handlers.isslowed = handlers.slowed;
    handlers.slow = handlers.slowed;
    handlers.slowcheck = handlers.slowed;
    -- SNARED (2.187.46). 54 read sites across the shipped AA bundles use
    -- `player.snared` / `unit.snared`, which had no handler and so answered nil,
    -- leaving every kite and gap-close decision gated on it permanently false. A
    -- snare IS a movement slow, so this is an alias in the same shape as the
    -- three above it, not a new concept. (handlers.slowed is defined twice in
    -- this file; the alias is attached to both so it cannot depend on which
    -- definition wins.)
    handlers.snared = handlers.slowed;

    -- Pre-define disarm mapper to avoid function creation
    local DISARM_MAP = {
        disarmr = 2, disarmremains = 2,
        disarminfo = 3,
        disarm = 1, disarmed = 1, isdisarmed = 1, disarmcheck = 1,
    }
    local function disarmMapper(key)
        local n = DISARM_MAP[key]
        if n then
            return "disarm", n
        end
    end

    handlers.disarm = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, disarmMapper, unit, DISARM_TAG);
    end
    handlers.disarmed = handlers.disarm;
    handlers.isdisarmed = handlers.disarm;
    handlers.disarmcheck = handlers.disarm;
    handlers.disarmr = handlers.disarm;
    handlers.disarmremains = handlers.disarm;
    handlers.disarminfo = handlers.disarm;

    handlers.disarmedhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, DISARM_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.disarmremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, DISARM_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.predictlos = function(unit)
        return unit['predictLoS'];
    end

    handlers.lockoutdetails = function(unit)
        return function()
            return false;
        end;
    end

    local function UnitLootableHelper(unit)
        if not unit or not unit.truePointer then
            return false
        end
        return ObjectLootable(unit.truePointer)
    end

    handlers.loot = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 0.5, UnitLootableHelper, "single", unit)
    end
    handlers.canloot = handlers.loot;
    handlers.lootable = handlers.loot;

    handlers.skinnable = function(unit)
        return ObjectSkinnable(unit.truePointer);
    end

    handlers.castpct = function(unit)
        if unit['casting'] then
            local _, __2, __3, startTime, endTime = UnitCastingInfo(unit.truePointer);
            if startTime then
                local pct = ((GetTime() - (startTime / 1000)) / ((endTime / 1000) - (startTime / 1000))) * 100;
                return pct;
            else
                AA.debug.object("obj.casting was true but UnitCastingInfo(pointer) was not in castpct check?", "debug");
            end
        end
        return 0;
    end
    handlers.castpctcomplete = handlers.castpct;
    handlers.castpctcompeted = handlers.castpct;
    handlers.castpctdone = handlers.castpct;

    handlers.channelpct = function(unit)
        if unit['channel'] then
            local _, __2, __3, startTime, endTime = UnitChannelInfo(unit.truePointer);
            if startTime then
                local pct = ((GetTime() - (startTime / 1000)) / ((endTime / 1000) - (startTime / 1000))) * 100;
                return pct;
            else
                AA.debug.object("obj.channeling was true but UnitChannelInfo(pointer) was not in channelpct check?", "debug");
            end
        end
        return 0;
    end
    handlers.channelpctcomplete = handlers.channelpct;
    handlers.channelpctdone = handlers.channelpct;

    handlers.casttime = function(unit)
        if unit['casting'] then
            local _, __2, __3, startTime, endTime = UnitCastingInfo(unit.truePointer);
            if startTime and endTime then
                return ((endTime / 1000) - (startTime / 1000));
            end
        end
        if unit['channel'] then
            local _, __2, __3, startTime, endTime = UnitChannelInfo(unit.truePointer);
            if startTime and endTime then
                return ((endTime / 1000) - (startTime / 1000));
            end
        end
        return 0;
    end
    handlers.casttimetotal = handlers.casttime;
    handlers.casttotal = handlers.casttime;

    handlers.channeltime = function(unit)
        if unit['channel'] then
            local _, __2, __3, startTime, endTime = UnitChannelInfo(unit.truePointer);
            if startTime and endTime then
                return ((endTime / 1000) - (startTime / 1000));
            end
        end
        return 0;
    end
    handlers.channeltimetotal = handlers.channeltime;
    handlers.channeltotal = handlers.channeltime;

    handlers.buffremains = function(unit)
        return unit['buffRemains'];
    end
    handlers.br = handlers.buffremains;

    handlers.level = simpleCacheHandler(UnitLevel);
    handlers.lvl = handlers.level;

    local function getMaxLevel()
        local xpac = AA.__xpac
        if xpac == "retail" then
            return 80
        end
        if xpac == "mop" then
            return 90
        end
        return nil
    end
    local function isBossHelper(unit)
        local lvl = unit.level
        if lvl == -1 then
            return true
        end

        if unit.player or unit.dummy then
            return true
        end

        local playerLvl = AA.player.level or 0
        if not (playerLvl > 0 and lvl) then
            return false
        end

        local maxLvl = getMaxLevel()
        local atMax = (maxLvl and playerLvl >= maxLvl)
        if atMax then
            return lvl >= (playerLvl + 2)
        end
        return false
    end
    handlers.boss = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, isBossHelper, "single", unit);
    end
    handlers.isboss = handlers.boss;

    local BCC_MAP = {
        bcc = 1, breakablecc = 1, isinbcc = 1, isbcc = 1, bcccheck = 1,
        bccr = 2, bccremains = 2,
        bccinfo = 3,
    }
    local function bccMapper(key)
        local n = BCC_MAP[key]
        if n then
            return "bcc", n
        end
    end

    handlers.bcc = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInBreakableCC, bccMapper, unit);
    end
    handlers.bcccheck = handlers.bcc;
    handlers.bccinfo = handlers.bcc;
    handlers.breakablecc = handlers.bcc;
    handlers.breakablecccheck = handlers.bcc;
    handlers.isinbcc = handlers.bcc;
    handlers.isbcc = handlers.bcc;
    handlers.bccr = handlers.bcc;
    handlers.bccremains = handlers.bcc;

    handlers.bcchumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInBreakableCC, idx1, unit, { minUptime = AA.delays.human.now });
    end

    handlers.bccremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInBreakableCC, idx2, unit, { minUptime = AA.delays.human.now });
    end

    handlers.buffsfrom = function(unit)
        return unit['buffsFrom'];
    end
    handlers.buffsfromtable = handlers.buffsfrom;

    handlers.debuffsfrom = function(unit)
        return unit['debuffsFrom'];
    end
    handlers.debuffsfromtable = handlers.debuffsfrom;

    handlers.bufffrom = function(unit)
        return unit['buffFrom'];
    end
    handlers.bufffromtable = handlers.bufffrom;

    handlers.debufffrom = function(unit)
        return unit['debuffFrom'];
    end
    handlers.debufffromtable = handlers.debufffrom;

    local CC_MAP = {
        cc = 1, cccheck = 1, isincc = 1, iscc = 1,
        ccr = 2, ccremains = 2, ccrem = 2, ccdur = 2, ccduration = 2,
        ccinfo = 3,
    }
    local function ccMapper(key)
        local n = CC_MAP[key]
        if n then
            return "cc", n
        end
    end

    handlers.cc = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, ccMapper, unit);
    end
    handlers.cccheck = handlers.cc;
    handlers.isincc = handlers.cc;
    handlers.iscc = handlers.cc;
    handlers.ccinfo = handlers.cc;
    handlers.ccr = handlers.cc;
    handlers.ccremains = handlers.cc;

    handlers.cchumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, nil, { minUptime = AA.delays.human.now });
    end

    handlers.ccremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, nil, { minUptime = AA.delays.human.now });
    end
    handlers.ccrem = handlers.cc;
    handlers.ccdur = handlers.cc;
    handlers.ccduration = handlers.cc;

    local CCHARD_EXCLUSIONS = { silence = true, disarm = true }
    local CCHARD_MAP = {
        cchard = 1, cchardcheck = 1, isincchard = 1, iscchard = 1,
        cchardr = 2, cchardremains = 2, cchardrem = 2, ccharddur = 2, cchardduration = 2,
        cchardinfo = 3,
    }
    local function cchardMapper(key)
        local n = CCHARD_MAP[key]
        if n then
            return "cchard", n
        end
    end

    handlers.cchard = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, cchardMapper, unit, nil, CCHARD_EXCLUSIONS);
    end
    handlers.cchardcheck = handlers.cchard;
    handlers.isincchard = handlers.cchard;
    handlers.iscchard = handlers.cchard;
    handlers.cchardinfo = handlers.cchard;
    handlers.cchardr = handlers.cchard;
    handlers.cchardremains = handlers.cchard;
    handlers.cchardrem = handlers.cchard;
    handlers.ccharddur = handlers.cchard;
    handlers.cchardduration = handlers.cchard;

    handlers.cchardhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, nil, { exclusions = CCHARD_EXCLUSIONS, minUptime = AA.delays.human.now });
    end

    handlers.cchardremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, nil, { exclusions = CCHARD_EXCLUSIONS, minUptime = AA.delays.human.now });
    end

    -- DR handlers
    local STUNDR_MAP = { stundr = 1, sdr = 1, stundrr = 2, sdrr = 2, stundrremains = 2, stundrleft = 2 }
    local function stundrMapper(key)
        local n = STUNDR_MAP[key]
        if n then
            return "stundr", n
        end
    end
    handlers.stundr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, stundrMapper, unit, "stun");
    end
    handlers.sdr = handlers.stundr;
    handlers.stundrr = handlers.stundr;
    handlers.sdrr = handlers.stundr;
    handlers.stundrremains = handlers.stundr;
    handlers.stundrleft = handlers.stundr;

    local DISORIENTDR_MAP = { disorientdr = 1, ddr = 1, disorientdrr = 2, disorientdrremains = 2, ddrr = 2, ddrremains = 2 }
    local function disorientdrMapper(key)
        local n = DISORIENTDR_MAP[key]
        if n then
            return "disorientdr", n
        end
    end
    handlers.disorientdr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, disorientdrMapper, unit, "disorient");
    end
    handlers.ddr = handlers.disorientdr;
    handlers.disorientdrr = handlers.disorientdr;
    handlers.disorientdrremains = handlers.disorientdr;
    handlers.ddrr = handlers.disorientdr;
    handlers.ddrremains = handlers.disorientdr;

    local INCAPDR_MAP = {
        incapdr = 1, idr = 1, incapacitatedr = 1,
        incapdrr = 2, idrr = 2, incapdrremains = 2, incapacitatedrremains = 2, idrremains = 2
    }
    local function incapdrMapper(key)
        local n = INCAPDR_MAP[key]
        if n then
            return "incapdr", n
        end
    end
    handlers.incapdr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, incapdrMapper, unit, "incapacitate");
    end
    handlers.idr = handlers.incapdr;
    handlers.incapacitatedr = handlers.incapdr;
    handlers.incapdrr = handlers.incapdr;
    handlers.incapacitatedrr = handlers.incapdr;
    handlers.idrr = handlers.incapdr;
    handlers.incapdrremains = handlers.incapdr;
    handlers.incapacitatedrremains = handlers.incapdr;
    handlers.idrremains = handlers.incapdr;

    local ROOTDR_MAP = { rootdr = 1, rdr = 1, rootdrr = 2, rdrr = 2, rootdrremains = 2, rdrremains = 2 }
    local function rootdrMapper(key)
        local n = ROOTDR_MAP[key]
        if n then
            return "rootdr", n
        end
    end
    handlers.rootdr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, rootdrMapper, unit, "root");
    end
    handlers.rdr = handlers.rootdr;
    handlers.rootdrr = handlers.rootdr;
    handlers.rootdrremains = handlers.rootdr;
    handlers.rdrr = handlers.rootdr;
    handlers.rdrremains = handlers.rootdr;

    local SILENCEDR_MAP = { silencedr = 1, silencedrr = 2, silencedrremains = 2 }
    local function silencedrMapper(key)
        local n = SILENCEDR_MAP[key]
        if n then
            return "silencedr", n
        end
    end
    handlers.silencedr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, silencedrMapper, unit, "silence");
    end
    handlers.silencedrr = handlers.silencedr;
    handlers.silencedrremains = handlers.silencedr;

    local FEARDR_MAP = { feardr = 1, feardrr = 2, feardrremains = 2 }
    local function feardrMapper(key)
        local n = FEARDR_MAP[key]
        if n then
            return "feardr", n
        end
    end
    handlers.feardr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, feardrMapper, unit, "fear");
    end
    handlers.feardrr = handlers.feardr;
    handlers.feardrremains = handlers.feardr;

    local POLYDR_MAP = { polydr = 1, polydrr = 2, polydrremains = 2 }
    local function polydrMapper(key)
        local n = POLYDR_MAP[key]
        if n then
            return "polydr", n
        end
    end
    handlers.polydr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, polydrMapper, unit, "incapacitate");
    end
    handlers.polydrr = handlers.polydr;
    handlers.polydrremains = handlers.polydr;

    local DISARMDR_MAP = { disarmdr = 1, disarmdrr = 2, disarmdrremains = 2 }
    local function disarmdrMapper(key)
        local n = DISARMDR_MAP[key]
        if n then
            return "disarmdr", n
        end
    end
    handlers.disarmdr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, disarmdrMapper, unit, "disarm");
    end
    handlers.disarmdrr = handlers.disarmdr;
    handlers.disarmdrremains = handlers.disarmdr;

    local KNOCKBACKDR_MAP = { knockbackdr = 1, knockbackdrr = 2, knockbackdrremains = 2 }
    local function knockbackdrMapper(key)
        local n = KNOCKBACKDR_MAP[key]
        if n then
            return "knockbackdr", n
        end
    end
    handlers.knockbackdr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, knockbackdrMapper, unit, "knockback");
    end
    handlers.knockbackdrr = handlers.knockbackdr;
    handlers.knockbackdrremains = handlers.knockbackdr;

    -- Additional DR handlers
    local RNDSTUNDR_MAP = { rndstundr = 1, rndstundrr = 2, rndstundrremains = 2 }
    local function rndstundrMapper(key)
        local n = RNDSTUNDR_MAP[key]
        if n then
            return "rndstundr", n
        end
    end
    handlers.rndstundr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, rndstundrMapper, unit, "rndstun");
    end
    handlers.rndstundrr = handlers.rndstundr;
    handlers.rndstundrremains = handlers.rndstundr;

    local CYCLONEDR_MAP = { cyclonedr = 1, cyclonedrr = 2, cyclonedrremains = 2 }
    local function cyclonedrMapper(key)
        local n = CYCLONEDR_MAP[key]
        if n then
            return "cyclonedr", n
        end
    end
    handlers.cyclonedr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, cyclonedrMapper, unit, "cyclone");
    end
    handlers.cyclonedrr = handlers.cyclonedr;
    handlers.cyclonedrremains = handlers.cyclonedr;

    local RNDROOTDR_MAP = { rndrootdr = 1, rndrootdrr = 2, rndrootdrremains = 2 }
    local function rndrootdrMapper(key)
        local n = RNDROOTDR_MAP[key]
        if n then
            return "rndrootdr", n
        end
    end
    handlers.rndrootdr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, rndrootdrMapper, unit, "rndroot");
    end
    handlers.rndrootdrr = handlers.rndrootdr;
    handlers.rndrootdrremains = handlers.rndrootdr;

    local HORRORDR_MAP = { horrordr = 1, horrordrr = 2, horrordrremains = 2 }
    local function horrordrMapper(key)
        local n = HORRORDR_MAP[key]
        if n then
            return "horrordr", n
        end
    end
    handlers.horrordr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, horrordrMapper, unit, "horror");
    end
    handlers.horrordrr = handlers.horrordr;
    handlers.horrordrremains = handlers.horrordr;

    local MCDR_MAP = { mcdr = 1, mcdrr = 2, mcdrremains = 2 }
    local function mcdrMapper(key)
        local n = MCDR_MAP[key]
        if n then
            return "mcdr", n
        end
    end
    handlers.mcdr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, mcdrMapper, unit, "mc");
    end
    handlers.mcdrr = handlers.mcdr;
    handlers.mcdrremains = handlers.mcdr;

    local CHARGEDR_MAP = { chargedr = 1, chargedrr = 2, chargedrremains = 2 }
    local function chargedrMapper(key)
        local n = CHARGEDR_MAP[key]
        if n then
            return "chargedr", n
        end
    end
    handlers.chargedr = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.dr, chargedrMapper, unit, "charge");
    end
    handlers.chargedrr = handlers.chargedr;
    handlers.chargedrremains = handlers.chargedr;

    local STUN_MAP = {
        stunr = 2, stunremains = 2, stunnedremains = 2,
        stuninfo = 3,
        stun = 1, stunned = 1, isstunned = 1,
    }
    local function stunMapper(key)
        local n = STUN_MAP[key]
        if n then
            return "stun", n
        end
    end

    handlers.stun = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, stunMapper, unit, STUN_TAG);
    end
    handlers.stunned = handlers.stun;
    handlers.isstunned = handlers.stun;
    handlers.stunr = handlers.stun;
    handlers.stunremains = handlers.stun;
    handlers.stunnedremains = handlers.stun;
    handlers.stuninfo = handlers.stun;

    handlers.stunnedhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, STUN_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.stunremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, STUN_TAG, { minUptime = AA.delays.human.now });
    end

    local INCAP_MAP = {
        incapr = 2, incapremains = 2, incapacitateremains = 2, incapacitatedremains = 2, incapacitater = 2,
        incapinfo = 3, incapacitateinfo = 3,
        incap = 1, incapped = 1, incapacitated = 1,
    }
    local function incapMapper(key)
        local n = INCAP_MAP[key]
        if n then
            return "incap", n
        end
    end

    handlers.incap = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, incapMapper, unit, INCAPACITATE_TAG);
    end
    handlers.incapped = handlers.incap;
    handlers.incapacitated = handlers.incap;
    handlers.incapr = handlers.incap;
    handlers.incapremains = handlers.incap;
    handlers.incapacitateremains = handlers.incap;
    handlers.incapacitatedremains = handlers.incap;
    handlers.incapacitater = handlers.incap;
    handlers.incapinfo = handlers.incap;

    handlers.incappedhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, INCAPACITATE_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.incapremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, INCAPACITATE_TAG, { minUptime = AA.delays.human.now });
    end
    handlers.incapacitateinfo = handlers.incap;

    local DISORIENT_MAP = {
        disorientremains = 2, disorientedremains = 2, disorientr = 2,
        disorientinfo = 3,
        disorient = 1, disoriented = 1, isdisoriented = 1,
    }
    local function disorientMapper(key)
        local n = DISORIENT_MAP[key]
        if n then
            return "disorient", n
        end
    end

    handlers.disorient = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, disorientMapper, unit, DISORIENT_TAG);
    end
    handlers.disoriented = handlers.disorient;
    handlers.isdisoriented = handlers.disorient;
    handlers.disorientremains = handlers.disorient;
    handlers.disorientedremains = handlers.disorient;
    handlers.disorientr = handlers.disorient;
    handlers.disorientinfo = handlers.disorient;

    handlers.disorientedhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, DISORIENT_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.disorientremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, DISORIENT_TAG, { minUptime = AA.delays.human.now });
    end

    local ROOT_MAP = {
        rootremains = 2, rootr = 2,
        rootinfo = 3,
        root = 1, rooted = 1, isrooted = 1,
    }
    local function rootMapper(key)
        local n = ROOT_MAP[key]
        if n then
            return "root", n
        end
    end

    handlers.root = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, rootMapper, unit, ROOT_TAG);
    end
    handlers.rooted = handlers.root;
    handlers.isrooted = handlers.root;
    handlers.rootremains = handlers.root;
    handlers.rootr = handlers.root;
    handlers.rootinfo = handlers.root;

    handlers.rootedhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, ROOT_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.rootremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, ROOT_TAG, { minUptime = AA.delays.human.now });
    end

    local SILENCE_MAP = {
        silenceremains = 2, silencer = 2,
        silenceinfo = 3,
        silence = 1, silenced = 1, issilenced = 1,
    }
    local function silenceMapper(key)
        local n = SILENCE_MAP[key]
        if n then
            return "silence", n
        end
    end

    handlers.silence = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, silenceMapper, unit, SILENCE_TAG);
    end
    handlers.silenced = handlers.silence;
    handlers.issilenced = handlers.silence;
    handlers.silenceremains = handlers.silence;
    handlers.silencer = handlers.silence;
    handlers.silenceinfo = handlers.silence;

    handlers.silencedhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, SILENCE_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.silenceremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, SILENCE_TAG, { minUptime = AA.delays.human.now });
    end

    local FEAR_MAP = {
        fearr = 2, fearremains = 2,
        fearinfo = 3,
        fear = 1, feared = 1, isfeared = 1,
    }
    local function fearMapper(key)
        local n = FEAR_MAP[key]
        if n then
            return "fear", n
        end
    end

    handlers.fear = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, fearMapper, unit, FEAR_TAG);
    end
    handlers.feared = handlers.fear;
    handlers.isfeared = handlers.fear;
    handlers.fearr = handlers.fear;
    handlers.fearremains = handlers.fear;
    handlers.fearinfo = handlers.fear;

    handlers.fearedhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, FEAR_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.fearremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, FEAR_TAG, { minUptime = AA.delays.human.now });
    end

    local RNDSTUN_MAP = {
        rndstunr = 2, rndstunremains = 2,
        rndstuninfo = 3,
        rndstun = 1, rndstunned = 1, isrndstunned = 1,
    }
    local function rndstunMapper(key)
        local n = RNDSTUN_MAP[key]
        if n then
            return "rndstun", n
        end
    end

    handlers.rndstun = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, rndstunMapper, unit, RNDSTUN_TAG);
    end
    handlers.rndstunned = handlers.rndstun;
    handlers.isrndstunned = handlers.rndstun;
    handlers.rndstunr = handlers.rndstun;
    handlers.rndstunremains = handlers.rndstun;
    handlers.rndstuninfo = handlers.rndstun;

    handlers.rndstunnedhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, RNDSTUN_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.rndstunremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, RNDSTUN_TAG, { minUptime = AA.delays.human.now });
    end

    local CYCLONE_MAP = {
        cycloner = 2, cycloneremains = 2,
        cycloneinfo = 3,
        cyclone = 1, cycloned = 1, iscycloned = 1,
    }
    local function cycloneMapper(key)
        local n = CYCLONE_MAP[key]
        if n then
            return "cyclone", n
        end
    end

    handlers.cyclone = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, cycloneMapper, unit, CYCLONE_TAG);
    end
    handlers.cycloned = handlers.cyclone;
    handlers.iscycloned = handlers.cyclone;
    handlers.cycloner = handlers.cyclone;
    handlers.cycloneremains = handlers.cyclone;
    handlers.cycloneinfo = handlers.cyclone;

    handlers.cyclonedhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, CYCLONE_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.cycloneremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, CYCLONE_TAG, { minUptime = AA.delays.human.now });
    end

    local RNDROOT_MAP = {
        rndrootr = 2, rndrootremains = 2,
        rndrootinfo = 3,
        rndroot = 1, rndrooted = 1, isrndrooted = 1,
    }
    local function rndrootMapper(key)
        local n = RNDROOT_MAP[key]
        if n then
            return "rndroot", n
        end
    end

    handlers.rndroot = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, rndrootMapper, unit, RNDROOT_TAG);
    end
    handlers.rndrooted = handlers.rndroot;
    handlers.isrndrooted = handlers.rndroot;
    handlers.rndrootr = handlers.rndroot;
    handlers.rndrootremains = handlers.rndroot;
    handlers.rndrootinfo = handlers.rndroot;

    handlers.rndrootedhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, RNDROOT_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.rndrootremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, RNDROOT_TAG, { minUptime = AA.delays.human.now });
    end

    local HORROR_MAP = {
        horrorr = 2, horrorremains = 2,
        horrorinfo = 3,
        horror = 1, horrored = 1, ishorrored = 1, horrord = 1, ishorrord = 1, -- old naming too
    }
    local function horrorMapper(key)
        local n = HORROR_MAP[key]
        if n then
            return "horror", n
        end
    end

    handlers.horror = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, horrorMapper, unit, HORROR_TAG);
    end
    handlers.horrored = handlers.horror;
    handlers.ishorrored = handlers.horror;
    handlers.horrorr = handlers.horror;
    handlers.horrorremains = handlers.horror;
    handlers.horrorinfo = handlers.horror;

    handlers.horroredhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, HORROR_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.horrorremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, HORROR_TAG, { minUptime = AA.delays.human.now });
    end
    handlers.horrord = handlers.horror;  -- Old naming
    handlers.ishorrord = handlers.horror;  -- Old naming



    local MC_MAP = {
        mcr = 2, mcremains = 2, mcdremains = 2,
        mcinfo = 3, mcdinfo = 3,
        mc = 1, mcd = 1, ismcd = 1,
    }
    local function mcMapper(key)
        local n = MC_MAP[key]
        if n then
            return "mc", n
        end
    end

    handlers.mc = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, mcMapper, unit, MC_TAG);
    end
    handlers.mcd = handlers.mc;
    handlers.ismcd = handlers.mc;
    handlers.mcr = handlers.mc;
    handlers.mcremains = handlers.mc;
    handlers.mcinfo = handlers.mc;
    handlers.mcdinfo = handlers.mc;  -- Old naming

    handlers.mcdhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, MC_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.mcremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, MC_TAG, { minUptime = AA.delays.human.now });
    end
    handlers.mcdremains = handlers.mc;  -- Old naming



    local CHARGE_MAP = {
        charger = 2, chargeremains = 2,
        chargeinfo = 3,
        charge = 1, charged = 1, ischarged = 1,
    }
    local function chargeMapper(key)
        local n = CHARGE_MAP[key]
        if n then
            return "charge", n
        end
    end

    handlers.charge = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, chargeMapper, unit, CHARGE_TAG);
    end
    handlers.charged = handlers.charge;
    handlers.ischarged = handlers.charge;
    handlers.charger = handlers.charge;
    handlers.chargeremains = handlers.charge;
    handlers.chargeinfo = handlers.charge;

    handlers.chargedhumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, CHARGE_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.chargeremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, CHARGE_TAG, { minUptime = AA.delays.human.now });
    end

    local SLEEP_MAP = {
        sleepr = 2, sleepremains = 2,
        sleepinfo = 3,
        sleep = 1, slept = 1, isslept = 1,
    }
    local function sleepMapper(key)
        local n = SLEEP_MAP[key]
        if n then
            return "sleep", n
        end
    end

    handlers.sleep = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, sleepMapper, unit, SLEEP_TAG);
    end
    handlers.slept = handlers.sleep;
    handlers.isslept = handlers.sleep;
    handlers.sleepr = handlers.sleep;
    handlers.sleepremains = handlers.sleep;
    handlers.sleepinfo = handlers.sleep;

    handlers.slepthumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx1, unit, SLEEP_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.sleepremainshumanized = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, AA.IsInCC, idx2, unit, SLEEP_TAG, { minUptime = AA.delays.human.now });
    end

    handlers.stance = function(unit, key, numberPart, cacheReturn)
        if unit.ref == "player" then
            return cacheReturn(key, key, 1, GetShapeshiftForm, "single");
        end

        return 0;
    end
    handlers.form = handlers.stance;

    handlers.runes = function(unit, key, numberPart, cacheReturn)
        local function getRunes()
            local count = 0;
            for i = 1, 6 do
                if (select(3, GetRuneCooldown(i)) == true) then
                    count = count + 1;
                end
            end
            return count;
        end
        return cacheReturn(key, key, 1, getRunes, "single");
    end

    handlers.combopoints = function(unit, key, numberPart, cacheReturn)
        local function getTotalCP()
            local baseCP = UnitPower(unit.truePointer, AA.powerTypes.combopoints)

            return baseCP
            --local overflowStacks = unit.buffStacks(405189) or 0
            --return baseCP + overflowStacks
        end
        return cacheReturn(key, key, 1, getTotalCP, "single");
    end
    handlers.cp = handlers.combopoints;

    handlers.combopointsmax = function(unit, key, numberPart, cacheReturn)
        local function getTotalCPMax()
            local baseCPMax = UnitPowerMax(unit.truePointer, AA.powerTypes.combopoints)

            if AA.player.specID ~= AA.id.spec.FERAL then
                return baseCPMax
            end

            local hasIncarnBuff = unit.buff(AA.id.spell.INCARNATION_AVATAR_OF_ASHAMANE)
            return hasIncarnBuff and (baseCPMax + 3) or baseCPMax
        end
        return cacheReturn(key, key, 1, getTotalCPMax, "single");
    end
    handlers.cpmax = handlers.combopointsmax;

    -- Power type handlers
    handlers.mana = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.mana);
    end

    handlers.energy = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.energy);
    end

    handlers.rage = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.rage);
    end

    handlers.focus = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.focus);
    end

    handlers.runicpower = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.runicpower);
    end

    handlers.soulshards = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.soulshards);
    end
    handlers.shards = handlers.soulshards;

    handlers["\108unarpower"] = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes["\108unarpower"]);
    end
    handlers.astralpower = handlers["\108unarpower"];
    handlers.ap = handlers["\108unarpower"];

    handlers.holypower = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.holypower);
    end

    handlers.maelstrom = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.maelstrom);
    end

    handlers.chi = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.chi);
    end

    handlers.insanity = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.insanity);
    end

    handlers.arcanecharges = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.arcanecharges);
    end

    handlers.fury = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.fury);
    end

    handlers.pain = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.pain);
    end

    handlers.essence = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.essence);
    end

    handlers.alternatepower = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPower, "single", unit.truePointer, AA.powerTypes.alternatepower);
    end

    -- Max power handlers
    handlers.manamax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.mana);
    end

    handlers.energymax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.energy);
    end

    handlers.ragemax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.rage);
    end

    handlers.focusmax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.focus);
    end

    handlers.runicpowermax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.runicpower);
    end

    handlers.soulshardsmax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.soulshards);
    end
    handlers.shardsmax = handlers.soulshardsmax;

    handlers["\108unarpowermax"] = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes["\108unarpower"]);
    end
    handlers.astralpowermax = handlers["\108unarpowermax"];
    handlers.apmax = handlers["\108unarpowermax"];

    handlers.holypowermax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.holypower);
    end

    handlers.maelstrommax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.maelstrom);
    end

    handlers.chimax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.chi);
    end

    handlers.insanitymax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.insanity);
    end

    handlers.arcanechargesmax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.arcanecharges);
    end

    handlers.furymax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.fury);
    end

    handlers.painmax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.pain);
    end

    handlers.essencemax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.essence);
    end

    handlers.alternatepowermax = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, UnitPowerMax, "single", unit.truePointer, AA.powerTypes.alternatepower);
    end

    -- Shared helpers for power math
    local function powerPctHelper(unit, powerField, maxField)
        local power = unit[powerField] or 0
        local maxPower = unit[maxField] or 0
        if maxPower == 0 then
            return 0
        end
        return (power / maxPower) * 100
    end
    local function powerDeficitHelper(unit, powerField, maxField)
        local power = unit[powerField] or 0
        local maxPower = unit[maxField] or 0
        return maxPower - power
    end

    -- Power percentage handlers
    handlers.manapct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "mana", "manamax");
    end

    handlers.energypct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "energy", "energymax");
    end

    handlers.ragepct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "rage", "ragemax");
    end

    handlers.focuspct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "focus", "focusmax");
    end

    handlers.runicpowerpct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "runicpower", "runicpowermax");
    end

    handlers.soulshardspct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "soulshards", "soulshardsmax");
    end
    handlers.shardspct = handlers.soulshardspct;

    handlers["\108unarpowerpct"] = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "\108unarpower", "\108unarpowermax");
    end
    handlers.astralpowerpct = handlers["\108unarpowerpct"];
    handlers.appct = handlers["\108unarpowerpct"];

    handlers.holypowerpct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "holypower", "holypowermax");
    end

    handlers.maelstrompct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "maelstrom", "maelstrommax");
    end

    handlers.chipct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "chi", "chimax");
    end

    handlers.insanitypct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "insanity", "insanitymax");
    end

    handlers.arcanechargespct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "arcanecharges", "arcanechargesmax");
    end

    handlers.furypct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "fury", "furymax");
    end

    handlers.painpct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "pain", "painmax");
    end

    handlers.essencepct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "essence", "essencemax");
    end

    handlers.alternatepowerpct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerPctHelper, "single", unit, "alternatepower", "alternatepowermax");
    end

    -- Power deficit handlers
    handlers.manadeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "mana", "manamax");
    end

    handlers.energydeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "energy", "energymax");
    end

    handlers.ragedeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "rage", "ragemax");
    end

    handlers.focusdeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "focus", "focusmax");
    end

    handlers.runicpowerdeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "runicpower", "runicpowermax");
    end

    handlers.soulshardsdeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "soulshards", "soulshardsmax");
    end
    handlers.shardsdeficit = handlers.soulshardsdeficit;

    handlers["\108unarpowerdeficit"] = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "\108unarpower", "\108unarpowermax");
    end
    handlers.astralpowerdeficit = handlers["\108unarpowerdeficit"];
    handlers.apdeficit = handlers["\108unarpowerdeficit"];

    handlers.holypowerdeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "holypower", "holypowermax");
    end

    handlers.maelstromdeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "maelstrom", "maelstrommax");
    end

    handlers.chideficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "chi", "chimax");
    end

    handlers.insanitydeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "insanity", "insanitymax");
    end

    handlers.arcanechargesdeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "arcanecharges", "arcanechargesmax");
    end

    handlers.furydeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "fury", "furymax");
    end

    handlers.paindeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "pain", "painmax");
    end

    handlers.essencedeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "essence", "essencemax");
    end

    handlers.alternatepowerdeficit = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, 1, powerDeficitHelper, "single", unit, "alternatepower", "alternatepowermax");
    end

    -- Lookup-based casting mapper (avoids per-call closures)
    local CASTING_MAP = {
        castint = 8, castinterruptible = 8, castinterruptable = 8,
        castid = 9, castingid = 9,
        cast = 0, casting = 0, castinginfo = 0,
    }
    local function castingMapper(key)
        local n = CASTING_MAP[key]
        if n ~= nil then
            if n > 0 then
                return "casting", n
            else
                return "casting"
            end
        end
    end

    handlers.casting = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, UnitCastingInfo, castingMapper, unit.truePointer);
    end
    handlers.cast = handlers.casting;
    handlers.castinginfo = handlers.casting;
    handlers.castid = handlers.casting;
    handlers.castingid = handlers.casting;
    handlers.castint = handlers.casting;

    local function castInterruptibleHelper(unit)
        if not unit.truePointer then
            return false
        end

        local castInfo = { UnitCastingInfo(unit.truePointer) }
        if #castInfo == 0 then
            return false
        end

        local notInterruptible = castInfo[8]
        return not notInterruptible
    end

    handlers.castinterruptible = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, castInterruptibleHelper, "single", unit)
    end
    handlers.castinterruptable = handlers.castinterruptible;
    --handlers["interruptable"] = handlers["casting"];  -- Old alias

    -- Lookup-based channel mapper
    local CHANNEL_MAP = {
        channelint = 7, channelinterruptible = 7, channelinterruptable = 7,
        channelid = 8, channelingid = 8,
        -- Removed channelempowered from map, mapped to custom handler instead
        channel = 0, channeling = 0, channelinginfo = 0,
    }
    local function channelMapper(key)
        local n = CHANNEL_MAP[key]
        if n ~= nil then
            if n > 0 then
                return "channeling", n
            else
                return "channeling"
            end
        end
    end

    handlers.channel = function(unit, key, numberPart, cacheReturn)
        if not unit.truePointer then
            return false;
        end

        return cacheReturn(key, key, numberPart or 1, UnitChannelInfo, channelMapper, unit.truePointer);
    end
    handlers.channeling = handlers.channel;
    handlers.channelinginfo = handlers.channel;
    handlers.channelid = handlers.channel;
    handlers.channelingid = handlers.channel;
    handlers.channelint = handlers.channel;

    local function channelInterruptibleHelper(unit)
        if not unit.truePointer then
            return false
        end

        local channelInfo = { UnitChannelInfo(unit.truePointer) }
        if #channelInfo == 0 then
            return false
        end

        local notInterruptible = channelInfo[7]
        return not notInterruptible
    end

    handlers.channelinterruptible = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, channelInterruptibleHelper, "single", unit)
    end
    handlers.channelinterruptable = handlers.channelinterruptible;
    local function channelEmpoweredHelper(unit)
        if not unit.truePointer then
            return false
        end

        local channelInfo = { UnitChannelInfo(unit.truePointer) }
        if #channelInfo == 0 then
            return false
        end

        local startTimeMs = channelInfo[4]
        local isEmpowered = channelInfo[9]
        local numStages = channelInfo[10]

        if isEmpowered then
            local currentTime = GetTime() * 1000
            local progress = currentTime - startTimeMs
            local stageStart = 0
            local currentStage = 0

            for i = 1, numStages do
                local stageDuration = GetUnitEmpowerStageDuration(unit.truePointer, i - 1)
                stageStart = stageStart + stageDuration
                if progress >= stageStart then
                    currentStage = i
                end
            end
            return currentStage
        end

        return false
    end

    handlers.channelempowered = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, channelEmpoweredHelper, "single", unit)
    end

    -- Helper function for cast time calculations
    local function getCastRemains(unit, key)
        if (key == "channeltimecomplete" or key == "casttimecomplete") then
            if unit['casting'] then
                local _, __2, __3, startTime, endTime = UnitCastingInfo(unit.truePointer);
                if startTime then
                    local complete = GetTime() - (startTime / 1000);
                    return complete;
                else
                    AA.debug.object("no 4th return from UnitCastingInfo in castTimeComplete even though obj.casting = true", "debug");
                end
            elseif unit['channeling'] then
                local _, __2, __3, startTime, endTime = UnitChannelInfo(unit.truePointer);
                if startTime then
                    local complete = GetTime() - (startTime / 1000);
                    return complete;
                else
                    AA.debug.object("no 4th return from UnitChannelInfo in channelTimeComplete even though obj.channeling = true", "debug");
                end
            end
            return 0;
        else
            if not unit['casting'] then
                return 0
            end
            local endTime = unit['casting5']
            if not endTime then
                return 0
            end
            local remains = ((endTime - (AA['time'] * 1000)) / 1000) - AA['latency']
            return (remains and (remains > 0) and remains) or 0
        end
    end

    handlers.casttimeleft = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getCastRemains, "single", unit, key);
    end
    handlers.casttimeremains = handlers.casttimeleft;
    handlers.casttimerem = handlers.casttimeleft;
    handlers.castrem = handlers.casttimeleft;
    handlers.castremains = handlers.casttimeleft;
    handlers.casttimecomplete = handlers.casttimeleft;
    handlers.channeltimecomplete = handlers.casttimeleft;

    handlers.druidrootremains = function(unit, key, numberPart, cacheReturn)
        local function getDruidRootRemains()
            return ((unit['class2'] ~= "DRUID") and unit['rootr']) or 0;
        end
        return cacheReturn(key, key, numberPart or 1, getDruidRootRemains, "single");
    end
    handlers.drootr = handlers.druidrootremains;

    handlers.facingdir = function(unit, key, numberPart, cacheReturn)
        local rotationFunc = ObjectRawRotation or ObjectRotation
        local value = rotationFunc(unit.truePointer)
        if type(value) ~= "number" then
            -- Zero is a real bearing, so on retail another unit's failed read is
            -- nil. Every caller already handles that. The player keeps 0: the
            -- cast paths at Spell.lua use it directly.
            if AA.retail and unit.ref ~= "player" then
                return nil
            end
            return 0
        end
        return value
    end
    handlers.facingdirection = handlers.facingdir;
    handlers.rotation = handlers.facingdir;

    local function incomingHealsHelper(pointer)
        if not pointer then
            return 100
        end
        return UnitGetIncomingHeals(pointer) or 0
    end
    handlers.incomingheals = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, incomingHealsHelper, "single", unit.truePointer);
    end

    local function predictHPHelper(unit)
        local pointer = unit.truePointer
        if not pointer then
            return 100
        end
        local maxHealth = UnitHealthMax(pointer)
        if not maxHealth or maxHealth <= 0 then
            return 100
        end
        return min(100, (100 * (UnitHealth(pointer) + unit['incomingheals'])) / maxHealth)
    end
    handlers.predicthp = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, predictHPHelper, "single", unit);
    end
    handlers.hppredict = handlers.predicthp;
    handlers.php = handlers.predicthp;

    local function predictPercentHelper(unit)
        local pointer = unit.truePointer
        if not pointer then return 0 end
        local maxHealth = UnitHealthMax(pointer)
        if not maxHealth or maxHealth <= 0 then return 0 end
        return (100 * (unit['incomingheals'])) / maxHealth
    end
    handlers.predictpercent = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, predictPercentHelper, "single", unit);
    end
    handlers.pp = handlers.predictpercent;

    local function predictHealthHelper(unit)
        local pointer = unit.truePointer
        if not pointer then
            return 100
        end
        return min(UnitHealth(pointer), UnitHealth(pointer) + unit['incomingheals'])
    end
    handlers.predicthealth = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, predictHealthHelper, "single", unit);
    end

    local function predictHealthMissingHelper(unit)
        if not unit.truePointer then
            return 100
        end
        return (unit['hpmax'] - unit['health']) - unit['incomingheals']
    end
    handlers.predicthealthmissing = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, predictHealthMissingHelper, "single", unit);
    end
    handlers.missinghealthpredict = handlers.predicthealthmissing;

    -- Health/HP handlers
    local function hpCheckHelper(pointer, unit, reqKey)
        if not pointer then
            AA.debug.object("no object in hp check", "debug")
            return 100
        end

        local currentHealth = UnitHealth(pointer)
        local maxHealth = currentHealth and UnitHealthMax(pointer)
        -- 100 reads as healthy, so a healer would skip this unit. On retail ask
        -- the other ways first, and count what is left: AA.hpReadMisses is how a
        -- raid or BG shows whether this ever really happens.
        if AA.retail and (not maxHealth or maxHealth <= 0) then
            local fallbackHealth, fallbackMax = AA.ReadHealthFallback(pointer)
            if fallbackHealth then
                currentHealth, maxHealth = fallbackHealth, fallbackMax
            else
                AA.hpReadMisses = (AA.hpReadMisses or 0) + 1
            end
        end
        if not currentHealth then
            AA.debug.object("object health returned nil in hp check", "debug")
            return 100
        end

        if not maxHealth or maxHealth <= 0 then
            AA.debug.object("object healthMax returned no usable value in hp check", "debug")
            return 100
        end

        local healAbsorb = 0
        local effectiveHealth = currentHealth

        if reqKey ~= "hpliteral" then
            healAbsorb = UnitGetTotalHealAbsorbs(pointer) or 0
            effectiveHealth = currentHealth - healAbsorb
        end

        local baseHP = (100 * effectiveHealth) / maxHealth

        return baseHP
    end

    handlers.hp = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, hpCheckHelper, "single", unit.truePointer, unit, key)
    end
    handlers.hpliteral = handlers.hp;

    local function aggroThresholdHelper(unit)
        return unit['threat'] >= 2
    end
    handlers.aggro = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, aggroThresholdHelper, "single", unit);
    end

    -- Threat helper (adjacent)
    local function threatHelper(unit)
        return UnitThreatSituation("player", unit.truePointer) or -1
    end
    handlers.threat = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, threatHelper, "single", unit);
    end

    handlers.reaction = simpleCacheHandler(UnitReaction, nil, "player");

    local function isAggressiveHelper(unit)
        if not unit.truePointer then
            return false
        end
        local reaction = UnitReaction(unit.truePointer, "player")
        return reaction and reaction <= 2 or false
    end
    handlers.aggressive = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, isAggressiveHelper, "single", unit);
    end

    -- In-raid/party helpers (adjacent)
    local function inRaidHelper(unit)
        if not unit.truePointer then
            return false
        end
        return UnitInRaid(unit.truePointer) ~= nil
    end
    local function inPartyHelper(unit)
        if not unit.truePointer then
            return false
        end
        return UnitInParty(unit.truePointer) == true
    end

    handlers.inraid = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, inRaidHelper, "single", unit);
    end

    handlers.inparty = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, inPartyHelper, "single", unit);
    end

    local function inGroupHelper(unit)
        if not unit.truePointer then
            return false
        end
        return UnitInRaid(unit.truePointer) ~= nil or UnitInParty(unit.truePointer) == true
    end
    handlers.ingroup = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, inGroupHelper, "single", unit);
    end

    handlers.threatwith = function(unit)
        return function(target_2)
            if not target_2 then
                return -1;
            end
            if not target_2['exists'] then
                return -1;
            end
            if not target_2['pointer'] then
                return -1;
            end

            return select(3, UnitDetailedThreatSituation(unit.truePointer, target_2.pointer)) or
                    (target_2['target'].isUnit(unit.truePointer) and 255) or -1;
        end;
    end

    local function calcAbsorbPercentagePointer(pointer)
        if not pointer then
            AA.debug.object("no object in ap check", "debug")
            return 0
        end
        local maxHealth = UnitHealthMax(pointer)
        if not maxHealth or maxHealth <= 0 then
            AA.debug.object("object healthMax returned no usable value in ap check", "debug")
            return 0
        end
        local absorbs = UnitGetTotalAbsorbs(pointer) or 0
        return (100 * absorbs) / maxHealth
    end
    handlers.ap = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, calcAbsorbPercentagePointer, "single", unit.truePointer)
    end
    handlers.absorbpct = handlers.ap;

    local function calcHealthWithAbsorbsHelper(pointer, unit, reqKey)
        if not pointer then
            AA.debug.object("no object in hp check")
            return 100
        end
        local health = UnitHealth(pointer)
        if not health then
            AA.debug.object("object health returned nil in hp check")
            return 100
        end
        local maxHealth = UnitHealthMax(pointer)
        if not maxHealth or maxHealth <= 0 then
            AA.debug.object("object healthMax returned no usable value in hp check")
            return 100
        end
        local shieldAbsorb = UnitGetTotalAbsorbs(pointer) or 0
        local healAbsorb = 0
        local effectiveHealth = health
        if reqKey ~= "hpaliteral" then
            healAbsorb = UnitGetTotalHealAbsorbs(pointer) or 0
            effectiveHealth = health - healAbsorb
        end
        local baseHPA = (100 * (effectiveHealth + shieldAbsorb)) / maxHealth
        return baseHPA
    end
    handlers.hpplusabsorbs = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, calcHealthWithAbsorbsHelper, "single", unit.truePointer, unit, key)
    end
    handlers.hpwithabsorbs = handlers.hpplusabsorbs;
    handlers.hpa = handlers.hpplusabsorbs;
    handlers.hpaliteral = handlers.hpplusabsorbs;

    local function getHPDeficitHelper(pointer)
        if not pointer then
            AA.debug.object("no object in hp check", "debug");
            return 100;
        end
        local health = UnitHealth(pointer);
        if not health then
            AA.debug.object("object health returned nil in hp check", "debug");
            return 100;
        end
        local maxHealth = UnitHealthMax(pointer);
        if not maxHealth then
            AA.debug.object("object healthMax returned nil in hp check", "debug");
            return 100;
        end
        return maxHealth - health;
    end
    handlers.hpdeficit = function(unit, key, numberPart, cacheReturn)
        if not unit['exists'] then
            return 100;
        end
        return cacheReturn(key, key, numberPart or 1, getHPDeficitHelper, "single", unit.truePointer);
    end
    handlers.missinghealth = handlers.hpdeficit;

    local function getMaxHPWrapper(pointer)
        return UnitHealthMax(pointer) or AA.debug.object("healthmax returned 0 to fail gracefully, unit did not exist!", "debug") or 0
    end
    handlers.hpmax = function(unit, key, numberPart, cacheReturn)
        if not unit['exists'] then
            return 100
        end
        return cacheReturn(key, key, numberPart or 1, getMaxHPWrapper, "single", unit.truePointer);
    end
    handlers.maxhp = handlers.hpmax;
    handlers.healthmax = handlers.hpmax;
    handlers.maxhealth = handlers.hpmax;

    handlers.health = simpleCacheHandler(UnitHealth);

    -- Armor handler
    local function getArmorHelper(unit)
        if not unit.truePointer then
            return 0
        end
        local _, effectiveArmor = UnitArmor(unit.truePointer)
        return effectiveArmor or 0
    end
    handlers.armor = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getArmorHelper, "single", unit);
    end

    -- Versatility handler (returns as percentage, e.g., 10 for 10%)
    local function getVersatilityHelper(unit)
        if not unit.truePointer then
            return 0
        end
        local versatility = GetCombatRatingBonus and GetCombatRatingBonus(29) or 0
        if unit.buff(1126) then
            versatility = versatility + 3
        end
        return versatility
    end
    handlers.versatility = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getVersatilityHelper, "single", unit);
    end
    handlers.vers = handlers.versatility;

    -- Avoidance handler (returns as percentage, e.g., 5 for 5%)
    local function getAvoidanceHelper(unit)
        if not unit.truePointer then
            return 0
        end
        return GetCombatRatingBonus and GetCombatRatingBonus(21) or 0
    end
    handlers.avoidance = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getAvoidanceHelper, "single", unit);
    end

    -- Stagger handlers for Brewmaster Monks
    local function getStaggerHelper(unit)
        if not unit.truePointer then
            return 0
        end
        local ref = unit.ref
        if type(ref) ~= "string" then
            return
        end
        if ref == "player" then
            return UnitStagger("player")
        end
        return UnitStagger(unit.truePointer)
    end
    handlers.stagger = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getStaggerHelper, "single", unit);
    end

    local function getStaggerPercentageHelper(unit)
        if not UnitStagger or not unit.truePointer then
            return 0
        end
        local ref = unit.ref
        local pointer = ref == "player" and "player" or unit.truePointer
        local staggerAmount = UnitStagger(pointer)
        local maxHealth = UnitHealthMax(pointer)
        if maxHealth and maxHealth > 0 then
            return (staggerAmount / maxHealth) * 100
        end
        return 0
    end
    handlers.staggerpct = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getStaggerPercentageHelper, "single", unit);
    end
    handlers.staggerpercentage = handlers.staggerpct;

    local function getStaggerHealthHelper(unit)
        if not unit.truePointer then
            return 0
        end
        local pointer = unit.ref == "player" and "player" or unit.truePointer
        return UnitStagger and UnitStagger(pointer) or 0
    end
    handlers.staggerhealth = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getStaggerHealthHelper, "single", unit);
    end

    local function uptimeHelper(unit)
        local pointerStr = unit.guid
        local cacheTime = longTermCache[pointerStr]
        if not cacheTime then
            return 0
        end
        return AA.time - cacheTime
    end
    handlers.uptime = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, uptimeHelper, "single", unit);
    end

    handlers.absorb = simpleCacheHandler(UnitGetTotalAbsorbs);
    handlers.absorbs = handlers.absorb;
    handlers.absorbsremain = handlers.absorb;

    local function classMapper(key)
        if key == "classliteral" then
            return "class", 2
        elseif key:match("class") then
            return "class"
        end
    end

    handlers.class = function(unit, key, numberPart, cacheReturn)
        if (not unit.truePointer or not unit['exists']) then
            return "UNKNOWN";
        end
        return cacheReturn(key, key, numberPart or 1, UnitClass, classMapper, unit.truePointer);
    end
    handlers.unitclass = handlers.class;
    handlers.getclass = handlers.class;
    handlers.classid = function(unit, key, numberPart, cacheReturn)
        if (not unit.truePointer or not unit['exists']) then
            return 0;
        end
        return cacheReturn(key, key, 3, UnitClass, 3, unit.truePointer);
    end

    -- Hoisted, argument-based class string builder
    local function buildClassString(unit)
        local class2 = unit['class2']
        if not class2 then
            return ""
        end

        class2 = getLower(class2)
        local classString = class2
        if classString == "demonhunter" then
            classString = "demon hunter"
        end
        if classString == "deathknight" then
            classString = "death knight"
        end

        classString = " " .. classString
        classString = classString:gsub("%W%l", string.upper):sub(2)

        return AA['colors'][class2] .. classString .. "|r"
    end

    handlers.classstring = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, buildClassString, "single", unit)
    end

    local classColorCache = {}
    handlers.classcolor = function(unit)
        local class2 = unit['class2']
        if not class2 then
            return nil
        end

        if classColorCache[class2] then
            return classColorCache[class2]
        end

        local colorHex = AA['colors'][getLower(class2)]
        if not colorHex then
            return nil
        end

        local r, g, b = AA.hexToRgb(colorHex)
        classColorCache[class2] = { r, g, b }
        return classColorCache[class2]
    end

    local function UnitBoundingRadiusHelper(unit)
        if not unit or not unit.truePointer then
            return 0
        end
        return ObjectBoundingRadius(unit.truePointer)
    end
    handlers.boundingradius = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, UnitBoundingRadiusHelper, "single", unit)
    end

    handlers.lockouts = function(unit, key, numberPart, cacheReturn)
        local function getLockouts()
            AA.lockouts = AA.lockouts or {}
            local lockouts = {}

            local guid = unit.guid
            if not guid then
                return lockouts
            end

            local lockoutData = AA.lockouts[guid]
            if lockoutData then
                for _, lockout in pairs(lockoutData) do
                    lockouts[getLower(lockout.school)] = {
                        remains = lockout.expires - AA.time,
                        interrupt = lockout.interrupt,
                        start = lockout.start,
                        uptime = lockout.start and (AA.time - lockout.start) or 0,
                    }
                end
            end

            return lockouts
        end

        return cacheReturn(key, key, numberPart or 1, getLockouts, "single")
    end

    local function UnitCombatReachHelper(unit)
        if not unit or not unit.truePointer then
            return 0
        end

        local combatReach = AA.CombatReach(unit.truePointer)

        combatReach = combatReach or 0

        if type(combatReach) ~= "number" then
            local originalType = type(combatReach)
            local originalValue = tostring(combatReach)

            AA.debug.object("combatReach is not a number for unit [" .. tostring(unit and unit.name or "unknown") ..
                    "]! Got " .. originalType .. " (" .. originalValue .. ")")

            return 0
        end

        return combatReach
    end
    handlers.reach = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, UnitCombatReachHelper, "single", unit)
    end
    handlers.combatreach = handlers.reach;

    handlers.unitpower = simpleCacheHandler(UnitPower);
    handlers.power = handlers.unitpower;

    handlers.unitpowermax = simpleCacheHandler(UnitPowerMax);
    handlers.powermax = handlers.unitpowermax;

    handlers.timetorunes = function(unit)
        return unit['timeToRunes'];
    end
    handlers.timetorune = handlers.timetorunes;

    local MovementFlag = AA.MovementFlag;
    local function UnitMovementFlagHelper(unit)
        if not unit or not unit.truePointer then
            -- 1 is "moving forward". A unit that is not there is not moving.
            return AA.retail and 0 or 1
        end

        return MovementFlag(unit.truePointer)
    end

    handlers.movementflag = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 0.1, UnitMovementFlagHelper, "single", unit)
    end
    handlers.movementflags = handlers.movementflag;

    handlers.mounted = function(unit, key, numberPart, cacheReturn)
        if unit.ref == "player" then
            return cacheReturn(key, key, numberPart or 1, IsMounted, "single");
        end
        return false;
    end
    handlers.ismounted = handlers.mounted;

    handlers.flying = function(unit, key, numberPart, cacheReturn)
        if unit.ref == "player" then
            return cacheReturn(key, key, numberPart or 1, IsFlying, "single");
        end
        return false;
    end
    handlers.isflying = handlers.flying;

    -- Player control helper (adjacent)
    local function hasControlHelper()
        if not player then
            player = AA['player']
        end
        return not (not HasFullControl() or player.ccHard or player.dead)
    end
    handlers.hascontrol = function(unit, key, numberPart, cacheReturn)
        if unit.ref == "player" then
            return cacheReturn(key, key, numberPart or 1, hasControlHelper, "single");
        end
        return false;
    end

    -- In-vehicle helper (adjacent)
    local function inVehicleHelper(pointer)
        if not UnitInVehicle then
            return false
        end
        return UnitInVehicle(pointer)
    end
    handlers.invehicle = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, inVehicleHelper, "single", unit.truePointer);
    end

    handlers.enemyof = function(unit)
        return function(target_2)
            if ((type(target_2) == "string") or (type(target_2) == "userdata")) then
                return (unit.ref and UnitCanAttack(unit.ref, target_2)) or (unit.truePointer and UnitCanAttack(unit.truePointer, target_2));
            elseif (type(target_2) == "table") then
                return unit.truePointer and target_2['pointer'] and UnitCanAttack(unit.truePointer, target_2.pointer);
            end
        end;
    end

    -- Moving direction helper (adjacent)
    local function getMovingDirectionHelper(unit)
        local rotation = unit.rotation
        if not rotation then
            AA.debug.object("invalid rotation from movingdirection check. returned a default value.", "debug")
            return 0
        end
        local movementFlags = unit.movementFlags
        if not movementFlags then
            AA.debug.object("invalid movement flags from movingdirection check. returned a default value.", "debug")
            return 0
        end
        local directionFlags = bitBand(movementFlags, 15)
        local directionOffset = 0
        if (directionFlags == 2) then
            directionOffset = pi
        elseif (directionFlags == 4) then
            directionOffset = pi * 0.5
        elseif (directionFlags == 8) then
            directionOffset = pi * 1.5
        elseif (directionFlags == 5) then
            directionOffset = pi * (1 / 8) * 2
        elseif (directionFlags == 9) then
            directionOffset = pi * (7 / 8) * 2
        elseif (directionFlags == 6) then
            directionOffset = pi * (3 / 8) * 2
        elseif (directionFlags == 10) then
            directionOffset = pi * (5 / 8) * 2
        end
        return (rotation + directionOffset) % (pi * 2)
    end
    handlers.direction = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getMovingDirectionHelper, "single", unit)
    end
    handlers.movingdirection = handlers.direction;
    handlers.movingdir = handlers.direction;
    handlers.dir = handlers.direction;

    local function isMovingHelper(unit)
        return unit['speed'] and (unit['speed'] > 0)
    end
    handlers.moving = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, isMovingHelper, "single", unit);
    end
    handlers.ismoving = handlers.moving;

    local function isEnemyHelper(unit)
        if not unit then
            return
        end
        local pointer = unit.pointer
        if not pointer then
            return false
        end
        local canAttack = UnitCanAttack("player", pointer)
        if not canAttack then
            return false
        end
        if AA.pvp and unit.specID == AA.id.spec.HOLY_PRIEST then
            return not unit.buff(AA.id.spell.SPIRIT_OF_REDEMPTION)
        end
        return true
    end
    handlers.hostile = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions.enemy then
            return unit.initOptions.enemy
        else
            return cacheReturn(key, key, numberPart or 1, isEnemyHelper, "single", unit)
        end
    end
    handlers.enemy = handlers.hostile;

    local function isFriendHelper(pointer)
        return pointer and UnitIsFriend("player", pointer)
    end
    handlers.friend = function(unit, key, numberPart, cacheReturn)
        if unit.initOptions['friend'] then
            return unit.initOptions['friend'];
        else
            return cacheReturn(key, key, numberPart or 1, isFriendHelper, "single", unit.truePointer);
        end
    end
    handlers.friendly = handlers.friend;
    handlers.isfriend = handlers.friend;
    handlers.isfriendly = handlers.friend;

    local function roleEqualsHelper(unit, role)
        return unit['role'] == role
    end

    local function isMeleeHelper(unit)
        return unit['role'] == "melee" or unit['role'] == "tank"
    end

    handlers.isranged = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, roleEqualsHelper, "single", unit, "ranged");
    end
    handlers.ranged = handlers.isranged;
    handlers.israngeddps = handlers.isranged;

    handlers.ismelee = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, isMeleeHelper, "single", unit);
    end
    handlers.melee = handlers.ismelee;
    handlers.ismeleedps = handlers.ismelee;

    handlers.ishealer = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, roleEqualsHelper, "single", unit, "healer");
    end
    handlers.healer = handlers.ishealer;

    handlers.istank = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, roleEqualsHelper, "single", unit, "tank");
    end
    handlers.tank = handlers.istank;

    handlers.distancetoliteral = function(unit)
        return unit['distanceToLiteral'];
    end
    handlers.distancefromliteral = handlers.distancetoliteral;

    handlers.meleerange = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, unit.meleeRangeOf, "single");
    end

    handlers.distliteral = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, unit.distanceToLiteral, "single", AA.player);
    end
    handlers.distanceliteral = handlers.distliteral;

    handlers.dist = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, unit.distanceTo, "single", AA.player);
    end
    handlers.distance = handlers.dist;

    handlers.distpath = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, unit.distanceToPath, "single", AA.player);
    end
    handlers.distancepath = handlers.distpath;

    -- Target object helper (adjacent)
    local function targetObjectHelper(unit)
        local targetObject = ObjectTarget(unit.truePointer)
        if targetObject then
            return AA.createObject(targetObject)
        end
        return unitPrototype
    end
    handlers.target = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, targetObjectHelper, "single", unit)
    end
    handlers.tar = handlers.target;

    handlers.pet = function(unit, key, numberPart, cacheReturn)
        if AA.pet.isUnit(unit) then
            return true
        end

        if not unit.exists then
            return
        end

        return cacheReturn(key, key, numberPart or 1, UnitIsOtherPlayersPet, "single", unit.truePointer);
    end
    handlers.ispet = handlers.pet;
    handlers.isotherplayerspet = handlers.pet;

    -- Is-player helper (adjacent)
    local function isPlayerHelper(unit)
        if not unit.truePointer then
            return false
        end
        if ObjectType then
            local objType = ObjectType(unit.truePointer)
            if objType then
                return (objType == 6) or (objType == 7)
            end
        end
        return UnitIsPlayer(unit.truePointer)
    end
    handlers.player = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, isPlayerHelper, "single", unit);
    end
    handlers.isplayer = handlers.player;
    handlers.playercheck = handlers.player;

    local function isCombatException(unit)
        local id = unit.id
        if not id or id == 0 then
            return false
        end

        local combatExceptions = AA.GetList('combat_exceptions') or {}
        return combatExceptions[id] == true
    end

    local function combatHelper(unit)
        if unit.dummy then
            return true
        end

        if isCombatException(unit) then
            return true
        end

        local pointer = unit.truePointer
        if not pointer then
            return false
        end

        return UnitAffectingCombat(pointer) == true
    end
    handlers.combat = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, combatHelper, "single", unit);
    end
    handlers.affectingcombat = handlers.combat;
    handlers.incombat = handlers.combat;
    handlers.isincombat = handlers.combat;

    -- AFK helper (adjacent)
    local function isAFKHelper(unit)
        if not unit.truePointer then
            return false
        end
        return UnitIsAFK(unit.truePointer) == true
    end
    handlers.afk = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, isAFKHelper, "single", unit);
    end

    handlers.settarget = function(unit)
        return unit.setTarget();
    end

    -- Haste helper (adjacent)
    local function getHasteHelper(unit)
        if not unit.truePointer then
            return 0
        end
        local haste = UnitSpellHaste and UnitSpellHaste(unit.truePointer)
        return (haste and (haste / 100)) or 0
    end
    handlers.haste = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getHasteHelper, "single", unit);
    end

    local function getSpellHasteMultiplier(unit)
        if not unit.truePointer then
            return 1
        end
        local haste = UnitSpellHaste and UnitSpellHaste(unit.truePointer)
        local pct = (haste and (haste / 100)) or 0
        return 1 / (1 + pct)
    end
    handlers.spellhaste = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getSpellHasteMultiplier, "single", unit);
    end

    handlers.setfocus = function(unit)
        return unit.setFocus();
    end

    handlers.buffuptime = function(unit)
        return unit['buffUptime'];
    end

    handlers.debuffuptime = function(unit)
        return unit['debuffUptime'];
    end

    handlers.buffduration = function(unit)
        return unit['buffDuration'];
    end

    handlers.debuffduration = function(unit)
        return unit['debuffDuration'];
    end

    handlers.buffstacks = function(unit)
        return unit['buffStacks'];
    end
    handlers.buffcharges = handlers.buffstacks;

    handlers.debuffstacks = function(unit)
        return unit['debuffStacks'];
    end
    handlers.debuffcharges = handlers.debuffstacks;

    handlers.debuffremains = function(unit)
        return unit['debuffRemains'];
    end
    handlers.debuffr = handlers.debuffremains;
    handlers.debuffrem = handlers.debuffremains;
    handlers.dbr = handlers.debuffremains;

    -- Height helper (adjacent)
    local function getHeightHelper(unit)
        local class2 = unit.class2
        if not class2 then
            return 2.1
        end

        local formHeights = AA.formHeights
        if (class2 == "DRUID") then
            local shapeshiftForm = GetShapeshiftForm(nil)
            if (shapeshiftForm ~= 0) and formHeights['DRUID'][shapeshiftForm] then
                return formHeights['DRUID'][shapeshiftForm]
            end
        end

        local objectHeight = ObjectHeight(unit.pointer)
        local realHeight = AA.realHeight(objectHeight)
        return realHeight or objectHeight
    end

    handlers.height = function(unit, key, numberPart, cacheReturn)
        return cacheReturn(key, key, numberPart or 1, getHeightHelper, "single", unit)
    end

    local function isDummyHelper(unit)
        local id = unit['id']
        if not id then
            return false
        end
        if AA['ObjectIDs']['Dummies'][id] then
            return true
        end
        return false
    end
    handlers.dummy = function(unit, key, numberPart, cacheReturn)
        return unit.initOptions['dummy'] or cacheReturn(key, key, numberPart or 1, isDummyHelper, "single", unit);
    end
    handlers.isdummy = handlers.dummy;
end

-- Initialize all property handlers
initializePropertyHandlers();

-- Main create object function
AA.createObject = function(pointer, unitRef, initOptions)
    if (not pointer and (type(unitRef) ~= "string")) then
        return unitPrototype;
    end

    if (pointer == true) then
        return
    end

    initOptions = initOptions or {};
    local pointerType = type(pointer);

    local guid = initOptions['guid']
            or (((pointerType ~= "nil") and (pointerType ~= "boolean"))
            and ((ObjectGUID and ObjectGUID(pointer)) or UnitGUID(pointer)))
            or "????"

    if (type(unitRef) ~= "string") then
        local existingObject = objectsByGUID[guid];
        if existingObject then
            existingObject['initOptions'] = initOptions;
            wipe(existingObject.cache)
            for k, v in pairs(existingObject.cacheLiteral) do
                existingObject[k] = nil;
            end
            wipe(existingObject.cacheLiteral)

            if unitRef then
                if not AA['inserted'][unitRef][existingObject] then
                    unitRef[#unitRef + 1] = existingObject;
                    AA['inserted'][unitRef][existingObject] = true;
                end
            end
            return existingObject;
        end
    end

    local objectMetatable = {
        __index = function(unit, keyName)
            local cacheReturn = unit['cacheReturn'];
            local truePointer = rawget(unit, "truePointer");

            -- Keep mouseover pointer in sync before resolving any property
            if (unitRef == "mouseover") then
                local mouseoverPointer = Object("mouseover");
                if (truePointer ~= mouseoverPointer) then
                    unit['truePointer'] = mouseoverPointer;
                    truePointer = mouseoverPointer;
                end
            end

            local lowerKey = getLower(keyName);
            local handler = propertyHandlers[lowerKey];
            if handler then
                return handler(unit, lowerKey, nil, cacheReturn);
            end

            local numberPart = keyNumberCache[keyName];
            if numberPart == nil then
                numberPart = keyName and keyName:match("%d+");
                if numberPart then
                    numberPart = tonumber(numberPart);
                    keyNumberCache[keyName] = numberPart;
                    local baseKey = keyName:gsub(tostring(numberPart), "");
                    keyNameCache[keyName] = getLower(baseKey);
                else
                    keyNumberCache[keyName] = false;
                    keyNameCache[keyName] = lowerKey;
                end
            end

            if numberPart then
                local baseKey = keyNameCache[keyName] or getLower(keyName:gsub(tostring(numberPart), ""));
                handler = propertyHandlers[baseKey];
                if handler then
                    return handler(unit, baseKey, numberPart, cacheReturn);
                end
            end

            local funcCallback = objectFunctionCallbacks[lowerKey];
            if funcCallback then
                local cached = unit.methodCache[keyName];
                if cached then
                    return cached;
                end

                local method = function(...)
                    return funcCallback(unit, ...);
                end;
                unit.methodCache[keyName] = method;
                return method;
            end

            local attrCallback = objectAttributeCallbacks[lowerKey];
            if attrCallback then
                return attrCallback(unit);
            end

            return nil;
        end
    };

    local objectInstance = {
        isEngineObject = true,
        truePointer = pointer,
        cache = { position = {} },
        cacheLiteral = {},
        methodCache = {},
        scripts = {},
        ref = unitRef,
        initDist = (initOptions['dist'] or ((unitRef == "player") and 0))
    };

    setmetatable(objectInstance, objectMetatable);
    objectInstance['initOptions'] = initOptions;

    objectInstance.castingInfo = function()
        if not objectInstance['pointer'] then
            return nil;
        end
        return UnitCastingInfo(objectInstance.pointer);
    end;
    objectInstance['CastingInfo'] = objectInstance['castingInfo'];

    objectInstance.channelInfo = function()
        if not objectInstance['pointer'] then
            return nil;
        end
        return UnitChannelInfo(objectInstance.pointer);
    end;
    objectInstance['ChannelInfo'] = objectInstance['channelInfo'];

    objectInstance.cacheReturn = function(key, key2, index, ...)
        return cacheTemplateFunction(key, key2, index, objectInstance, ...);
    end;

    objectInstance.setFocus = function()
        if not objectInstance['pointer'] then
            return
        end
        if AA.focus.isUnit(objectInstance) then
            return true;
        end
        FocusUnit(objectInstance.pointer);
        return true;
    end;

    objectInstance.setTarget = function()
        if not objectInstance.pointer then
            return
        end
        if AA.target.isUnit(objectInstance) then
            return true
        end
        TargetUnit(objectInstance.pointer)
        return true
    end

    objectInstance.interact = function(self)
        local unit = self
        if unit == nil or unit == false then
            unit = objectInstance
        end
        local interactFunc = ObjectInteract or Interact or InteractUnit;
        return interactFunc(unit.pointer);
    end;

    objectInstance.position = function()
        if not objectInstance['pointer'] then
            return
        end
        local x, y, z = ObjectPosition(objectInstance.pointer)
        return x, y, z
    end;

    objectInstance.auraRemains = function(auraId, auraType, source)
        local filter = auraType == "buff" and "HELPFUL" or "HARMFUL"
        local auraData = AA.AuraInfo(objectInstance, auraId, filter, source)
        if not auraData then
            return 0
        end
        local expirationTime = auraData[6]
        if expirationTime then
            if expirationTime == 0 then
                return math.huge
            elseif expirationTime > 0 then
                local remain = expirationTime - GetTime()
                return remain > 0 and remain or 0
            end
        end
        return 0
    end;

    objectInstance.auraUptime = function(auraId, auraType, source)
        local filter = auraType == "buff" and "HELPFUL" or "HARMFUL"
        local auraData = AA.AuraInfo(objectInstance, auraId, filter, source);
        return AA.auraUptime(auraData)
    end;

    objectInstance.auraDuration = function(auraId, auraType, source)
        local filter = auraType == "buff" and "HELPFUL" or "HARMFUL"
        local auraData = AA.AuraInfo(objectInstance, auraId, filter, source);
        if auraData then
            local duration = auraData[5]
            if duration then
                return duration;
            end
        end
        return 0;
    end;

    objectInstance.isUnit = function(unit)
        local unitStr = tostring(unit)
        if unitStr then
            local cached = objectInstance.cache["UnitIsUnit" .. unitStr]
            if cached == nil then
                objectInstance.cache["UnitIsUnit" .. unitStr] = UnitIsUnit(objectInstance, unit)
            end
            return cached or objectInstance.cache["UnitIsUnit" .. unitStr]
        end
    end

    objectInstance.buff = function(buffId, source)
        return AA.AuraInfo(objectInstance, buffId, "HELPFUL", source);
    end;

    objectInstance.buffSource = function(buffId)
        local auraData = AA.AuraInfo(objectInstance, buffId, "HELPFUL")
        if not auraData then
            return AA.unitPrototype
        end
        return AA.GetObjectWithRef(auraData[7])
    end;

    objectInstance.buffRemains = function(buffId, source)
        local auraData = AA.AuraInfo(objectInstance, buffId, "HELPFUL", source)
        if not auraData then
            return 0
        end
        return AA.auraRemains(auraData)
    end;

    objectInstance.buffStacks = function(buffId, source)
        local auraData = AA.AuraInfo(objectInstance, buffId, "HELPFUL", source)
        if not auraData then
            return 0
        end
        return auraData[3] or 0
    end;

    objectInstance.buffUptime = function(buffId, source)
        return objectInstance.auraUptime(buffId, "buff", source);
    end;

    objectInstance.buffDuration = function(buffId, source)
        return objectInstance.auraDuration(buffId, "buff", source);
    end;

    objectInstance.buffRefreshable = function(buffId, source)
        local auraData = AA.AuraInfo(objectInstance, buffId, "HELPFUL", source)
        if not auraData then
            return true  -- Buff is down, so it's refreshable
        end

        local duration = auraData[5]
        local expirationTime = auraData[6]

        if not duration or duration == 0 then
            return false  -- Permanent buff, not refreshable
        end

        if not expirationTime or expirationTime == 0 then
            return false  -- Permanent buff, not refreshable
        end

        local remains = expirationTime - GetTime()
        if remains <= 0 then
            return true  -- Expired, refreshable
        end

        local threshold = 0.3 * duration  -- 30% pandemic window
        return remains < threshold
    end;

    objectInstance.buffDescription = function(buffId)
        return AA.GetActiveBuffDescription(objectInstance, buffId)
    end;

    objectInstance.debuffDescription = function(debuffId)
        return AA.GetActiveDebuffDescription(objectInstance, debuffId)
    end;

    objectInstance.debuff = function(debuffId, source)
        return AA.AuraInfo(objectInstance, debuffId, "HARMFUL", source);
    end;

    objectInstance.debuffSource = function(debuffId)
        local auraData = AA.AuraInfo(objectInstance, debuffId, "HARMFUL")
        if not auraData then
            return AA.unitPrototype
        end
        return AA.GetObjectWithRef(auraData[7])
    end;

    objectInstance.debuffRemains = function(debuffId, source)
        local auraData = AA.AuraInfo(objectInstance, debuffId, "HARMFUL", source)
        if not auraData then
            return 0
        end
        return AA.auraRemains(auraData)
    end;

    objectInstance.debuffStacks = function(debuffId, source)
        local auraData = AA.AuraInfo(objectInstance, debuffId, "HARMFUL", source)
        if not auraData then
            return 0
        end
        return auraData[3] or 0
    end;

    objectInstance.debuffUptime = function(debuffId, source)
        local auraData = AA.AuraInfo(objectInstance, debuffId, "HARMFUL", source)
        return AA.auraUptime(auraData)
    end;

    objectInstance.debuffDuration = function(debuffId, source)
        local auraData = AA.AuraInfo(objectInstance, debuffId, "HARMFUL", source)
        if auraData then
            local duration = auraData[5]
            if duration then
                return duration;
            end
        end
        return 0;
    end;

    objectInstance.debuffRefreshable = function(debuffId, source)
        local auraData = AA.AuraInfo(objectInstance, debuffId, "HARMFUL", source)
        if not auraData then
            return true  -- Debuff is down, so it's refreshable
        end

        local duration = auraData[5]
        local expirationTime = auraData[6]

        if not duration or duration == 0 then
            return false  -- Permanent debuff, not refreshable
        end

        if not expirationTime or expirationTime == 0 then
            return false  -- Permanent debuff, not refreshable
        end

        local remains = expirationTime - GetTime()
        if remains <= 0 then
            return true  -- Expired, refreshable
        end

        local threshold = 0.3 * duration  -- 30% pandemic window
        return remains < threshold
    end;

    objectInstance.buffFrom = function(buffList, config)
        config = config or {}

        if config.cache then
            AA.registerDynamicCache(config.cache, buffList, config)
            return AA.getDynamicCached(objectInstance, config.cache, false)
        end

        local results = {}
        local source = config.source
        local globalMin, globalMax, globalUptime = config.min, config.max, config.uptime

        if #buffList == 0 then
            for buffId, buffConfig in pairs(buffList) do
                if type(buffConfig) == "table" then
                    local auraMin = buffConfig.min or globalMin
                    local auraMax = buffConfig.max or globalMax
                    local auraUptime = buffConfig.uptime or globalUptime
                    if objectInstance.buff(buffId) then
                        if (not auraMin or objectInstance.buffRemains(buffId, source) >= auraMin) and
                                (not auraMax or objectInstance.buffRemains(buffId, source) <= auraMax) and
                                (not auraUptime or objectInstance.buffUptime(buffId, source) >= auraUptime) then
                            results[#results + 1] = buffId
                        end
                    end
                elseif type(buffConfig) == "function" then
                    if objectInstance.buff(buffId) and buffConfig(objectInstance) then
                        results[#results + 1] = buffId
                    end
                elseif buffConfig and objectInstance.buff(buffId) then
                    if (not globalMin or objectInstance.buffRemains(buffId, source) >= globalMin) and
                            (not globalMax or objectInstance.buffRemains(buffId, source) <= globalMax) and
                            (not globalUptime or objectInstance.buffUptime(buffId, source) >= globalUptime) then
                        results[#results + 1] = buffId
                    end
                end
            end
        else
            for i = 1, #buffList do
                local buffId = buffList[i]
                if objectInstance.buff(buffId, source) then
                    if (not globalMin or objectInstance.buffRemains(buffId, source) >= globalMin) and
                            (not globalMax or objectInstance.buffRemains(buffId, source) <= globalMax) and
                            (not globalUptime or objectInstance.buffUptime(buffId, source) >= globalUptime) then
                        results[#results + 1] = buffId
                    end
                end
            end
        end

        return #results > 0 and results or false
    end;

    objectInstance.debuffFrom = function(debuffList, config)
        config = config or {}

        if config.cache then
            AA.registerDynamicCache(config.cache, debuffList, config)
            return AA.getDynamicCached(objectInstance, config.cache, true)
        end

        local results = {}
        local source = config.source
        local globalMin, globalMax, globalUptime = config.min, config.max, config.uptime

        if #debuffList == 0 then
            for debuffId, debuffConfig in pairs(debuffList) do
                if type(debuffConfig) == "table" then
                    local auraMin = debuffConfig.min or globalMin
                    local auraMax = debuffConfig.max or globalMax
                    local auraUptime = debuffConfig.uptime or globalUptime
                    if objectInstance.debuff(debuffId) then
                        if (not auraMin or objectInstance.debuffRemains(debuffId, source) >= auraMin) and
                                (not auraMax or objectInstance.debuffRemains(debuffId, source) <= auraMax) and
                                (not auraUptime or objectInstance.debuffUptime(debuffId, source) >= auraUptime) then
                            results[#results + 1] = debuffId
                        end
                    end
                elseif type(debuffConfig) == "function" then
                    if objectInstance.debuff(debuffId) and debuffConfig(objectInstance) then
                        results[#results + 1] = debuffId
                    end
                elseif debuffConfig and objectInstance.debuff(debuffId) then
                    if (not globalMin or objectInstance.debuffRemains(debuffId, source) >= globalMin) and
                            (not globalMax or objectInstance.debuffRemains(debuffId, source) <= globalMax) and
                            (not globalUptime or objectInstance.debuffUptime(debuffId, source) >= globalUptime) then
                        results[#results + 1] = debuffId
                    end
                end
            end
        else
            for i = 1, #debuffList do
                local debuffId = debuffList[i]
                if objectInstance.debuff(debuffId, source) then
                    if (not globalMin or objectInstance.debuffRemains(debuffId, source) >= globalMin) and
                            (not globalMax or objectInstance.debuffRemains(debuffId, source) <= globalMax) and
                            (not globalUptime or objectInstance.debuffUptime(debuffId, source) >= globalUptime) then
                        results[#results + 1] = debuffId
                    end
                end
            end
        end

        return #results > 0 and results or false
    end;

    objectInstance.buffFromRemains = function(buffList, config)
        config = config or {}

        if config.cache then
            AA.registerDynamicCache(config.cache, buffList, config)
            return AA.getDynamicRemains(objectInstance, config.cache, false)
        end

        local source = config.source
        local globalMin, globalMax, globalUptime = config.min, config.max, config.uptime
        local maxRemains = 0

        if #buffList == 0 then
            for buffId, buffConfig in pairs(buffList) do
                if type(buffConfig) == "table" then
                    local auraMin = buffConfig.min or globalMin
                    local auraMax = buffConfig.max or globalMax
                    local auraUptime = buffConfig.uptime or globalUptime
                    if objectInstance.buff(buffId) then
                        local remains = objectInstance.buffRemains(buffId, source) or 0
                        if (not auraMin or remains >= auraMin) and
                                (not auraMax or remains <= auraMax) and
                                (not auraUptime or objectInstance.buffUptime(buffId, source) >= auraUptime) then
                            if remains > maxRemains then
                                maxRemains = remains
                            end
                        end
                    end
                elseif type(buffConfig) == "function" then
                    if objectInstance.buff(buffId) and buffConfig(objectInstance) then
                        local remains = objectInstance.buffRemains(buffId, source) or 0
                        if remains > maxRemains then
                            maxRemains = remains
                        end
                    end
                elseif buffConfig and objectInstance.buff(buffId) then
                    local remains = objectInstance.buffRemains(buffId, source) or 0
                    if (not globalMin or remains >= globalMin) and
                            (not globalMax or remains <= globalMax) and
                            (not globalUptime or objectInstance.buffUptime(buffId, source) >= globalUptime) then
                        if remains > maxRemains then
                            maxRemains = remains
                        end
                    end
                end
            end
        else
            for i = 1, #buffList do
                local buffId = buffList[i]
                if objectInstance.buff(buffId, source) then
                    local remains = objectInstance.buffRemains(buffId, source) or 0
                    if (not globalMin or remains >= globalMin) and
                            (not globalMax or remains <= globalMax) and
                            (not globalUptime or objectInstance.buffUptime(buffId, source) >= globalUptime) then
                        if remains > maxRemains then
                            maxRemains = remains
                        end
                    end
                end
            end
        end

        return maxRemains
    end;

    objectInstance.debuffFromRemains = function(debuffList, config)
        config = config or {}

        if config.cache then
            AA.registerDynamicCache(config.cache, debuffList, config)
            return AA.getDynamicRemains(objectInstance, config.cache, true)
        end

        local source = config.source
        local globalMin, globalMax, globalUptime = config.min, config.max, config.uptime
        local maxRemains = 0

        if #debuffList == 0 then
            for debuffId, debuffConfig in pairs(debuffList) do
                if type(debuffConfig) == "table" then
                    local auraMin = debuffConfig.min or globalMin
                    local auraMax = debuffConfig.max or globalMax
                    local auraUptime = debuffConfig.uptime or globalUptime
                    if objectInstance.debuff(debuffId) then
                        local remains = objectInstance.debuffRemains(debuffId, source) or 0
                        if (not auraMin or remains >= auraMin) and
                                (not auraMax or remains <= auraMax) and
                                (not auraUptime or objectInstance.debuffUptime(debuffId, source) >= auraUptime) then
                            if remains > maxRemains then
                                maxRemains = remains
                            end
                        end
                    end
                elseif type(debuffConfig) == "function" then
                    if objectInstance.debuff(debuffId) and debuffConfig(objectInstance) then
                        local remains = objectInstance.debuffRemains(debuffId, source) or 0
                        if remains > maxRemains then
                            maxRemains = remains
                        end
                    end
                elseif debuffConfig and objectInstance.debuff(debuffId) then
                    local remains = objectInstance.debuffRemains(debuffId, source) or 0
                    if (not globalMin or remains >= globalMin) and
                            (not globalMax or remains <= globalMax) and
                            (not globalUptime or objectInstance.debuffUptime(debuffId, source) >= globalUptime) then
                        if remains > maxRemains then
                            maxRemains = remains
                        end
                    end
                end
            end
        else
            for i = 1, #debuffList do
                local debuffId = debuffList[i]
                if objectInstance.debuff(debuffId, source) then
                    local remains = objectInstance.debuffRemains(debuffId, source) or 0
                    if (not globalMin or remains >= globalMin) and
                            (not globalMax or remains <= globalMax) and
                            (not globalUptime or objectInstance.debuffUptime(debuffId, source) >= globalUptime) then
                        if remains > maxRemains then
                            maxRemains = remains
                        end
                    end
                end
            end
        end

        return maxRemains
    end;

    objectInstance.buffOrDebuffFrom = function(auraList, config)
        config = config or {}
        local results = {}
        local source = config.source
        local globalMin, globalMax, globalUptime = config.min, config.max, config.uptime

        if #auraList == 0 then
            for auraId, auraConfig in pairs(auraList) do
                if type(auraConfig) == "table" then
                    local auraMin = auraConfig.min or globalMin
                    local auraMax = auraConfig.max or globalMax
                    local auraUptime = auraConfig.uptime or globalUptime
                    if objectInstance.buff(auraId) or objectInstance.debuff(auraId) then
                        local remainsTime = math.max(objectInstance.buffRemains(auraId, source), objectInstance.debuffRemains(auraId, source))
                        local uptimeValue = math.max(objectInstance.buffUptime(auraId, source), objectInstance.debuffUptime(auraId, source))
                        if (not auraMin or remainsTime >= auraMin) and
                                (not auraMax or remainsTime <= auraMax) and
                                (not auraUptime or uptimeValue >= auraUptime) then
                            results[#results + 1] = auraId
                        end
                    end
                elseif type(auraConfig) == "function" then
                    if (objectInstance.buff(auraId) or objectInstance.debuff(auraId)) and auraConfig(objectInstance) then
                        results[#results + 1] = auraId
                    end
                elseif auraConfig and (objectInstance.buff(auraId) or objectInstance.debuff(auraId)) then
                    local remainsTime = math.max(objectInstance.buffRemains(auraId, source), objectInstance.debuffRemains(auraId, source))
                    local uptimeValue = math.max(objectInstance.buffUptime(auraId, source), objectInstance.debuffUptime(auraId, source))
                    if (not globalMin or remainsTime >= globalMin) and
                            (not globalMax or remainsTime <= globalMax) and
                            (not globalUptime or uptimeValue >= globalUptime) then
                        results[#results + 1] = auraId
                    end
                end
            end
        else
            for i = 1, #auraList do
                local auraId = auraList[i]
                if objectInstance.buff(auraId, source) or objectInstance.debuff(auraId, source) then
                    local remainsTime = math.max(objectInstance.buffRemains(auraId, source), objectInstance.debuffRemains(auraId, source))
                    local uptimeValue = math.max(objectInstance.buffUptime(auraId, source), objectInstance.debuffUptime(auraId, source))
                    if (not globalMin or remainsTime >= globalMin) and
                            (not globalMax or remainsTime <= globalMax) and
                            (not globalUptime or uptimeValue >= globalUptime) then
                        results[#results + 1] = auraId
                    end
                end
            end
        end

        return #results > 0 and results or false
    end;

    objectInstance.buffsFrom = function(buffList, unit)
        local results = {};
        for i, buffId in ipairs(buffList) do
            if objectInstance.buff(buffId, unit) then
                results[#results + 1] = buffId;
            end
        end
        return #results;
    end;

    objectInstance.debuffsFrom = function(debuffList, unit)
        local results = {};
        for i, debuffId in ipairs(debuffList) do
            if objectInstance.debuff(debuffId, unit) then
                results[#results + 1] = debuffId;
            end
        end
        return #results;
    end;

    objectInstance.rect = function(width, height, ...)
        local args = { ... };
        if (#args == 1) then
            local target_2 = args[1];
            local targetRot = target_2['rotation'];
            if not targetRot then
                return false;
            end
            local tx, ty, tz = target_2.position();
            local sx, sy, sz = objectInstance.position();
            if not tx then
                return false;
            end
            return AA.inRect(tx, ty, tz, sx, sy, sz, width, height, targetRot);
        elseif (#args == 2) then
            local target_2 = args[1];
            local rotation = args[2];
            local tx, ty, tz = target_2.position();
            local sx, sy, sz = objectInstance.position();
            if not tx then
                return false;
            end
            return AA.inRect(tx, ty, tz, sx, sy, sz, width, height, rotation);
        elseif (#args >= 4) then
            local x, y, z = args[1], args[2], args[3];
            local rotation = args[4];
            local sx, sy, sz = objectInstance.position();
            if not x then
                return false;
            end
            return AA.inRect(x, y, z, sx, sy, sz, width, height, rotation);
        end
        return "invalid arguments";
    end;

    objectInstance.arc = function(radius, angle, ...)
        local args = { ... };
        if (#args == 1) then
            local target_2 = args[1];
            local targetRot = target_2['rotation'];
            if not targetRot then
                return false;
            end
            local tx, ty, tz = target_2.position();
            local sx, sy, sz = objectInstance.position();
            if not tx then
                return false;
            end
            return AA.inArc(tx, ty, tz, sx, sy, sz, radius, angle, targetRot);
        elseif (#args == 2) then
            local target_2 = args[1];
            local rotation = args[2];
            local tx, ty, tz = target_2.position();
            local sx, sy, sz = objectInstance.position();
            if not tx then
                return false;
            end
            return AA.inArc(tx, ty, tz, sx, sy, sz, radius, angle, rotation);
        elseif (#args >= 4) then
            local x, y, z = args[1], args[2], args[3];
            local rotation = args[4];
            local sx, sy, sz = objectInstance.position();
            if not x then
                return false;
            end
            return AA.inArc(x, y, z, sx, sy, sz, radius, angle, rotation);
        end
    end;

    objectInstance.movingAwayFrom = function(target_2, options)
        local unitToCheck = objectInstance;
        if not target_2 then
            target_2 = objectInstance;
            unitToCheck = AA['player'];
        end
        if (type(target_2) ~= "table") then
            AA.printDev("Non engine object passed to .movingAwayFrom");
            return false;
        end

        options = options or {};
        local angleThreshold = options['angle'] or 30;
        local movementFlags = unitToCheck['movementFlags'];
        local ux, uy, uz = unitToCheck.position();
        local tx, ty, tz = target_2.position();

        if (not ux or not tx) then
            return false;
        end

        local movingDir = unitToCheck['movingDirection'];
        local distance = AA.Distance(ux, uy, uz, tx, ty, tz);
        local unitPointer = unitToCheck['pointer'];
        local targetPointer = target_2['pointer'];

        if (unitToCheck['speed'] == 0) then
            AA.TimeMovingAwayFrom(unitPointer, targetPointer, { isMovingAway = false });
            return false;
        end

        local predX, predY, predZ = ux + (distance * math.cos(movingDir)), uy + (distance * math.sin(movingDir)), uz;
        local angleToPredict = AA.AnglesBetween(ux, uy, uz, predX, predY, predZ);
        local angleToTarget = AA.AnglesBetween(ux, uy, uz, tx, ty, tz);

        local angleDiff = ((angleToPredict > angleToTarget) and (angleToPredict - angleToTarget)) or (angleToTarget - angleToPredict);
        local actualDiff = ((angleDiff < math['pi']) and angleDiff) or ((math['pi'] * 2) - angleDiff);
        local angleDegrees = actualDiff / (math['pi'] / 180);
        local isMovingAway = angleDegrees > (angleThreshold / 2);

        if AA.saved.debug_drawings then
            AA['DrawPredPos'] = { predX, predY, predZ };
            AA['DrawUnitPos'] = { tx, ty, tz };
        end

        if AA.retail then
            movementFlags = AA.MovementMatchFlags(movementFlags);
        end
        local validFlags = { 1, 5, 9, 4, 8, 2049, 2053, 2049, 2056, 2052 };
        local flagData = { flags = movementFlags, isMovingAway = isMovingAway, angleDiff = angleDegrees };

        if not options['duration'] then
            AA.TimeMovingAwayFrom(unitPointer, targetPointer, flagData);
            return isMovingAway and ((not options['flags'] and tContains(validFlags, movementFlags)) or (options['flags'] and tContains(options.flags, movementFlags)));
        else
            local timeMoving = AA.TimeMovingAwayFrom(unitPointer, targetPointer, flagData, options);
            if AA.saved.debug_drawings then
                if AA.Log then AA.Log:Debug("Engine", "moving away for %s", timeMoving) end
            end
            return timeMoving > options['duration'];
        end
    end;

    objectInstance.movingToward = function(target_2, options)
        local unitToCheck = objectInstance;
        if not target_2 then
            target_2 = objectInstance;
            unitToCheck = AA['player'];
        end
        if (type(target_2) ~= "table") then
            AA.debug.object("Non engine object passed to .movingToward");
            return false;
        end

        options = options or {};
        local angleThreshold = options['angle'] or 30;
        local movementFlags = unitToCheck['movementFlags'];

        local ux, uy, uz = unitToCheck.position();
        local tx, ty, tz = target_2.position();
        local movingDir = unitToCheck['movingDirection'];

        local distance = AA.Distance(ux, uy, uz, tx, ty, tz);
        local unitPointer = unitToCheck['pointer'];
        local targetPointer = target_2['pointer'];

        if (unitToCheck['speed'] == 0) then
            AA.TimeMovingToward(unitPointer, targetPointer, { isMovingToward = false });
            return false;
        end

        local predX, predY, predZ = ux + (distance * math.cos(movingDir)), uy + (distance * math.sin(movingDir)), uz;
        local angleToPredict = AA.AnglesBetween(ux, uy, uz, predX, predY, predZ);

        local angleToTarget = AA.AnglesBetween(ux, uy, uz, tx, ty, tz);
        local angleDiff = ((angleToPredict > angleToTarget) and (angleToPredict - angleToTarget)) or (angleToTarget - angleToPredict);
        local actualDiff = ((angleDiff < pi) and angleDiff) or ((pi * 2) - angleDiff);

        local angleDegrees = actualDiff / (pi / 180);
        local isMovingToward = angleDegrees < (angleThreshold / 2);

        if AA.saved.debug_drawings then
            AA['DrawPredPos'] = { predX, predY, predZ };
            AA['DrawUnitPos'] = { tx, ty, tz };
        end

        if AA.retail then
            movementFlags = AA.MovementMatchFlags(movementFlags);
        end
        local validFlags = { 1, 5, 9, 2057, 2053, 2049 };
        local flagData = { flags = movementFlags, isMovingToward = isMovingToward, angleDiff = angleDegrees };

        if not options['duration'] then
            AA.TimeMovingToward(unitPointer, targetPointer, flagData);
            return isMovingToward and ((not options['flags'] and tContains(validFlags, movementFlags)) or (options['flags'] and tContains(options.flags, movementFlags)));
        else
            local timeMoving = AA.TimeMovingToward(unitPointer, targetPointer, flagData, options);
            return timeMoving > options['duration'];
        end
    end;

    objectInstance.friendOf = function(target_2)
        local pointer_2 = objectInstance['pointer'];
        if (type(target_2) == "string") then
            local targetPointer = Object(target_2)
            return pointer_2 and targetPointer and UnitIsFriend(pointer_2, targetPointer);
        elseif (type(target_2) == "table") then
            return pointer_2 and target_2['pointer'] and UnitIsFriend(pointer_2, target_2.pointer);
        elseif (type(target_2) == "userdata") then
            return pointer_2 and target_2 and UnitIsFriend(pointer_2, target_2);
        end
    end;

    -- LOS methods
    objectInstance.losCoords = function(x, y, z)
        return AA.losCoords(objectInstance, x, y, z);
    end;

    objectInstance.losCoordsLiteral = function(x, y, z)
        return AA.losCoords(objectInstance, x, y, z, true);
    end;

    objectInstance.losOf = function(target_2)
        return AA.los(objectInstance, target_2);
    end;
    objectInstance['losUnit'] = objectInstance['losOf'];
    objectInstance['LoSUnit'] = objectInstance['losOf'];
    objectInstance['LoSOf'] = objectInstance['losOf'];

    objectInstance.losOfLiteral = function(target_2)
        return AA.los(objectInstance, target_2, true);
    end;
    objectInstance['losUnitLiteral'] = objectInstance['losOfLiteral'];
    objectInstance['LoSUnitLiteral'] = objectInstance['losOfLiteral'];
    objectInstance['LoSOfLiteral'] = objectInstance['losOfLiteral'];

    -- Prediction methods
    objectInstance.predictPosition = function(timeAhead)
        timeAhead = timeAhead or 1

        local x, y, z = objectInstance.position()
        local direction = objectInstance.movingDirection

        if not x then
            AA.debug.object("no position for object in predictposition. object probably not visible.", "debug")
            return x, y, z
        end

        if not direction then
            AA.debug.object("invalid object direction in predictposition.", "debug")
            if not x then
                AA.debug.object("object must not exist in predictposition check? no coords found.", "debug")
            end
            return x, y, z
        end

        local distance = (objectInstance.speed or 0) * timeAhead

        if objectInstance.speed == 0 then
            return x, y, z
        end

        if not distance or not direction then
            AA.debug.object("no distance or direction for predictposition. object probably not visible.", "debug")
            return x, y, z
        end

        local predictedX = x + (distance * math.cos(direction))
        local predictedY = y + (distance * math.sin(direction))
        local predictedZ = z

        local hitX, hitY, hitZ = TraceLine(x, y, z + 1.7, predictedX, predictedY, predictedZ + 1.7, AA.collisionFlags)

        if hitX == 0 then
            return AA.GroundZ(predictedX, predictedY, predictedZ)
        else
            local safeX, safeY, safeZ = AA.PositionBetween(hitX, hitY, hitZ, x, y, z, 0.25)
            return AA.GroundZ(safeX, safeY, safeZ)
        end
    end

    objectInstance.predictDistanceTo = function(param1, param2)
        local target_2, time

        if type(param1) == "number" then
            time = param1
            target_2 = param2 or AA.player
        else
            target_2 = param1 or AA.player
            time = param2 or 0
        end

        local targetX, targetY, targetZ = target_2.predictPosition(time)
        local selfX, selfY, selfZ = objectInstance.predictPosition(time)
        return (AA.Distance(targetX, targetY, targetZ, selfX, selfY, selfZ) - objectInstance.combatReach) - target_2.combatReach
    end
    objectInstance.predictDistance = objectInstance.predictDistanceTo
    objectInstance.predictDist = objectInstance.predictDistanceTo;

    objectInstance.predictDistanceLiteral = function(param1, param2)
        local target_2, time

        if type(param1) == "number" then
            time = param1
            target_2 = param2 or AA.player
        else
            target_2 = param1 or AA.player
            time = param2 or 0
        end

        local targetX, targetY, targetZ = target_2.predictPosition(time)
        local selfX, selfY, selfZ = objectInstance.predictPosition(time)
        return AA.Distance(targetX, targetY, targetZ, selfX, selfY, selfZ)
    end
    objectInstance.predictDistLiteral = objectInstance.predictDistanceLiteral

    objectInstance.predictDistanceToPosition = function(param1, param2, param3, param4)
        local x, y, z = param1, param2, param3
        local time = param4 or 0

        local selfX, selfY, selfZ = objectInstance.predictPosition(time)
        return AA.Distance(selfX, selfY, selfZ, x, y, z)
    end

    objectInstance.predictLoS = function(time)
        local playerX, playerY, playerZ = AA.player.predictPosition(time)
        local selfX, selfY, selfZ = objectInstance.predictPosition(time)

        if not selfX or not selfY or not selfZ then
            AA.debug.object("no obj coords in LoS prediction, obj probably not visible", "debug")
            return false
        end

        return TraceLine(playerX, playerY, playerZ + 1.7, selfX, selfY, selfZ + 1.7, AA.losFlags) == 0
    end

    objectInstance.predictLoSOf = function(param1, param2)
        local target_2, time

        if type(param1) == "number" then
            time = param1
            target_2 = param2
        else
            target_2 = param1
            time = param2 or 0
        end

        local targetX, targetY, targetZ = target_2.predictPosition(time)
        local selfX, selfY, selfZ = objectInstance.predictPosition(time)

        if not selfX or not selfY or not selfZ then
            AA.debug.object("no self coords in predictLoSOf, obj probably not visible", "debug")
            return false
        end

        if not targetX or not targetY or not targetZ then
            AA.debug.object("no target coords in predictLoSOf, target probably not visible", "debug")
            return false
        end

        return TraceLine(selfX, selfY, selfZ + 1.7, targetX, targetY, targetZ + 1.7, AA.losFlags) == 0
    end

    objectInstance.predictLoSOfCoords = function(param1, param2, param3, param4)
        local x, y, z, time

        if param4 ~= nil and type(param1) == "number" and type(param2) == "number" and type(param3) == "number" then
            x, y, z, time = param1, param2, param3, param4
        elseif type(param1) == "number" and type(param2) ~= "number" then
            time = param1
            x, y, z = param2, param3, param4
        else
            x, y, z, time = param1, param2, param3, param4 or 0
        end

        local selfX, selfY, selfZ = objectInstance.predictPosition(time)
        return TraceLine(selfX, selfY, selfZ + 1.7, x, y, z + 1.7, AA.losFlags) == 0
    end

    objectInstance.distanceTo = function(target_2, y, z)
        if not player then
            player = AA['player'];
        end
        if not target_2 then
            return (AA.Distance(player, objectInstance) - objectInstance['combatReach']) - player['combatReach'];
        elseif y then
            return AA.Distance(objectInstance, target_2, y, z) - objectInstance['combatReach'];
        elseif target_2['visible'] then
            return (AA.Distance(objectInstance, target_2) - objectInstance['combatReach']) - target_2['combatReach'];
        end

        AA.debug.object("object didn't exist in distance check? returned a bunch of 9's.", "debug");
        return 999999;
    end;

    objectInstance.distanceTo2 = function(target_2, absoluteDistance, playerCenteredAoE)
        if not player then
            player = AA['player'];
        end
        if not target_2 then
            target_2 = player;
        end
        if not target_2 or not target_2['visible'] then
            return 100;
        end

        local realDistance = AA.Distance(objectInstance, target_2);
        if not realDistance then
            return 100;
        end

        if absoluteDistance then
            return realDistance;
        end

        if playerCenteredAoE then
            return realDistance - (target_2['combatReach'] or 0);
        end

        local reach1 = objectInstance['combatReach'] or 0;
        local reach2 = target_2['combatReach'] or 0;
        local meleeRange = max(
            reach1 + reach2 + (4 / 3) + ((objectInstance['moving'] and target_2['moving'] and 2.6666666666666665) or 0),
            5
        );

        local distanceMelee = realDistance / meleeRange * 5;
        if distanceMelee <= 5 then
            return distanceMelee;
        end

        local distanceReach = realDistance - (reach1 + reach2);
        local weirdZone = min(meleeRange + 0.1, 7.9);
        if distanceReach <= weirdZone then
            return weirdZone;
        end

        return distanceReach;
    end;

    objectInstance.distanceToLiteral = function(target_2, arg2, arg3)
        if not target_2 then
            return AA.Distance(player, objectInstance)
        elseif arg2 then
            return AA.Distance(objectInstance, target_2, arg2, arg3)
        elseif target_2.visible then
            return AA.Distance(objectInstance, target_2)
        else
            AA.debug.object("object didn't exist in distanceLiteral check? returned a bunch of 9's.", "debug")
            return 999999
        end
    end

    objectInstance.distanceToPath = function(fromArg, fromY, fromZ)
        if not objectInstance.exists then
            return 999999
        end

        local fromUnit, startX, startY, startZ, pathSource

        if fromY then
            fromUnit = player or AA.player
            startX, startY, startZ = fromArg, fromY, fromZ
            pathSource = { x = startX, y = startY, z = startZ }
        elseif fromArg then
            fromUnit = fromArg
            startX, startY, startZ = fromArg.position()
            pathSource = fromUnit
        else
            fromUnit = player or AA.player
            startX, startY, startZ = fromUnit.position()
            pathSource = fromUnit
        end

        if not startX then
            return 999999
        end

        local pathToTarget = AA.path(pathSource, objectInstance)
        if not pathToTarget or #pathToTarget <= 1 then
            if fromY then
                return AA.Distance(startX, startY, startZ, objectInstance)
            else
                return objectInstance.distanceToLiteral(fromUnit)
            end
        end

        local totalDistance = 0
        local lastX, lastY, lastZ = startX, startY, startZ

        for i = 2, #pathToTarget do
            local waypoint = pathToTarget[i]

            if waypoint and waypoint.x and waypoint.y and waypoint.z then
                local dx = waypoint.x - lastX
                local dy = waypoint.y - lastY
                local dz = waypoint.z - lastZ
                local segmentDist = sqrt(dx * dx + dy * dy + dz * dz)

                if segmentDist > 0.5 then
                    totalDistance = totalDistance + segmentDist
                    lastX, lastY, lastZ = waypoint.x, waypoint.y, waypoint.z
                end
            end
        end

        local tx, ty, tz = objectInstance.position()
        if tx then
            local dx = tx - lastX
            local dy = ty - lastY
            local dz = tz - lastZ
            local finalSegment = sqrt(dx * dx + dy * dy + dz * dz)
            if finalSegment > 0.1 then
                totalDistance = totalDistance + finalSegment
            end
        end

        return totalDistance > 0 and totalDistance or objectInstance.distanceToLiteral(fromUnit)
    end

    objectInstance.meleeRangeOf = function(target_2)
        target_2 = target_2 or AA['player'];
        local sx, sy, sz = objectInstance.position();
        local tx, ty, tz = target_2.position();

        if (not sx or not tx) then
            return false;
        end

        local baseRange = 5;
        local hasTalent1 = AA['player'].hasTalent(196924);
        if hasTalent1 then
            baseRange = baseRange + 3;
        end

        local hasTalent2 = AA['player'].hasTalent(381878);
        if hasTalent2 then
            if AA['player'].buff(13877) then
                baseRange = baseRange + 2;
            end
        end

        local meleeRange = 5;
        if (target_2['player'] and objectInstance['player']) then
            meleeRange = (max(target_2['combatReach'] + objectInstance['combatReach'] + (4 / 3) + ((target_2['moving'] and objectInstance['moving'] and 2.6666666666666665) or 0), baseRange));
        else
            meleeRange = max(target_2['combatReach'] + objectInstance['combatReach'] + 1.3333, baseRange);
        end

        if AA.retail then
            meleeRange = meleeRange + 1;
        end

        local distance = AA.Distance(sx, sy, sz, tx, ty, tz);
        if not distance then
            AA.debug.object("couldn't get distance in meleerange check? returned false to avoid math on bool values and fail gracefully.", "debug");
            return false;
        end

        return distance <= meleeRange;
    end;

    objectInstance.face = function(targetOrAngle)
        if (type(targetOrAngle) == "table") then
            local playerX, playerY, playerZ = AA.player.position()
            local targetX, targetY, targetZ = targetOrAngle.position()

            if (targetX and playerX) then
                local angle = AA.AnglesBetween(playerX, playerY, playerZ, targetX, targetY, targetZ)
                local rotation = AA.delays.short.now * 0.1

                if (math.random(1, 2) == 2) then
                    rotation = -rotation
                end

                angle = AA.rotate(angle, rotation)
                AA.FaceDirection(angle)
            end
        elseif (type(targetOrAngle) == "number") then
            AA.FaceDirection(targetOrAngle)
        else
            local playerX, playerY, playerZ = AA.player.position()
            local targetX, targetY, targetZ = objectInstance.position()

            if (targetX and playerX) then
                local angle = AA.AnglesBetween(playerX, playerY, playerZ, targetX, targetY, targetZ)
                AA.FaceDirection(angle)
            end
        end
    end

    objectInstance.Face = objectInstance.face

    objectInstance.facingUnit = function(target_2, angle)
        if (type(target_2) == "number") then
            local x, y, z = objectInstance.position();
            x = x + (math.cos(target_2) * 7);
            y = y + (math.sin(target_2) * 7);
            return AA.UnitIsFacingPosition(objectInstance, x, y, z, angle);
        end

        if not target_2['position'] then
            return false;
        end

        local tx, ty, tz = target_2.position();
        return tx and AA.UnitIsFacingPosition(objectInstance, tx, ty, tz, angle);
    end;

    objectInstance.facingPosition = function(x, y, z, angle)
        return AA.UnitIsFacingPosition(x, y, z, angle);
    end;

    objectInstance.ClearCache = function(self)
        wipe(self.cache)
        for k, v in pairs(self.cacheLiteral) do
            objectInstance[k] = nil;
        end
        wipe(self.cacheLiteral)
    end;

    objectInstance.Delete = function(self)
        self = nil;
    end;

    objectInstance.recentCC = function(options)
        return AA.RecentCC(objectInstance, options)
    end;

    if (type(unitRef) == "string") then
        AA['internal'][unitRef] = objectInstance;

        if unitRef ~= "player" then
            local function updatePointer()
                if (((unitRef == "arena1") or (unitRef == "arena2") or (unitRef == "arena3") or (unitRef == "arena4") or (unitRef == "arena5"))
                        and not AA.pvp) then
                    return
                end

                objectInstance:ClearCache();

                if ((unitRef ~= "player") and not UnitIsVisible(unitRef)) then
                    objectInstance['truePointer'] = nil;
                    return ;
                end

                local newPointer = Object(unitRef) or ((unitRef == "player") and objectInstance['truePointer']);
                objectInstance['truePointer'] = newPointer;
            end

            if (unitRef == "target") then
                AA.onEvent(updatePointer, "PLAYER_TARGET_CHANGED");
            elseif (unitRef == "focus") then
                AA.onEvent(updatePointer, "PLAYER_FOCUS_CHANGED");
            elseif (unitRef == "pet") then
                AA.onEvent(updatePointer, "UNIT_PET");
            elseif (unitRef == "mouseover") then
                AA.onEvent(updatePointer, "UPDATE_MOUSEOVER_UNIT");
            elseif ((unitRef == "healer") or (unitRef == "tank") or (unitRef == "enemyHealer")) then
                C_Timer.NewTicker(0.2, function()
                    local specialPointer = getSpecialUnit(unitRef);
                    objectInstance['truePointer'] = specialPointer;
                    objectInstance:ClearCache();
                end);
            elseif (unitRef ~= "player") then
                C_Timer.NewTicker(0.1, updatePointer);
            else
                C_Timer.NewTicker(0.2, updatePointer);
            end
        end

        AA.onTick(function()
            objectInstance:ClearCache();
        end);
    elseif (unitRef and AA['inserted'][unitRef]) then
        AA['inserted'][unitRef][objectInstance] = true;
        unitRef[#unitRef + 1] = objectInstance;
        objectsByGUID[guid] = objectInstance;
    elseif guid then
        objectsByGUID[guid] = objectInstance;
    end

    return objectInstance;
end;

local createObject = AA['createObject'];

createObject(Object("player"), "player");
createObject(Object("target"), "target");
createObject(Object("focus"), "focus");
createObject(Object("mouseover"), "mouseover");
createObject(Object("pet"), "pet");
createObject(Object("arena1"), "arena1");
createObject(Object("arena2"), "arena2");
createObject(Object("arena3"), "arena3");
createObject(Object("arena4"), "arena4");
createObject(Object("arena5"), "arena5");
createObject(Object("party1"), "party1");
createObject(Object("party2"), "party2");
createObject(Object("party3"), "party3");
createObject(Object("party4"), "party4");
createObject(Object("boss1"), "boss1");
createObject(Object("boss2"), "boss2");
createObject(Object("boss3"), "boss3");
createObject(Object("boss4"), "boss4");
createObject(getSpecialUnit("healer"), "healer");
createObject(getSpecialUnit("tank"), "tank");
createObject(getSpecialUnit("enemyHealer"), "enemyHealer");

local objectsListMT = {
    __index = function(entities, key)
        if (type(key) == "number") then
            return rawget(entities, key);
        end

        local specialProperties = {
            lowest = function()
                local lowestHp = 101
                local lowestEntity = nil

                for i = 1, #entities do
                    local currentHp = entities[i]['hp']
                    if (currentHp and currentHp > 0 and currentHp < lowestHp) then
                        lowestEntity = entities[i]
                        lowestHp = currentHp
                    end
                end

                lowestHp = lowestEntity or unitPrototype
                entities['lowest'] = lowestHp
                return lowestHp
            end,

            lowestLoS = function()
                local lowestHp = 101
                local lowestEntity

                for i = 1, #entities do
                    local currentEntity = entities[i]
                    local currentHp = currentEntity['hp']
                    local hasLineOfSight = currentEntity['los']

                    if (currentHp and currentHp > 0 and hasLineOfSight and currentHp < lowestHp and currentEntity.dist <= 40) then
                        lowestEntity = currentEntity
                        lowestHp = currentHp
                    end
                end

                lowestHp = lowestEntity or unitPrototype
                entities['lowest'] = lowestHp
                return lowestHp
            end,

            closestLoS = function()
                local closestDist = math.huge
                local closestEntity

                for i = 1, #entities do
                    local currentEntity = entities[i]
                    local currentHp = currentEntity['hp']
                    local hasLineOfSight = currentEntity['los']
                    local currentDist = currentEntity['dist'] or math.huge

                    if (currentHp and currentHp > 0 and hasLineOfSight and currentDist < closestDist) then
                        closestEntity = currentEntity
                        closestDist = currentDist
                    end
                end

                closestEntity = closestEntity or unitPrototype
                entities['closestLoS'] = closestEntity
                return closestEntity
            end,

            offdps = function()
                for i = 1, #entities do
                    local enemy = entities[i]
                    if enemy.exists and not enemy.healer and not enemy.isUnit(AA.target) then
                        return enemy
                    end
                end
                return unitPrototype
            end,

            averageHPA = function()
                local totalHPA = 0
                local minHPA = 100
                local maxHPA = 0
                local count = 0

                for i = 1, #entities do
                    local entity = entities[i]
                    local hpa = entity['hpa']
                    if hpa and hpa > 0 and entity.exists then
                        totalHPA = totalHPA + hpa
                        minHPA = math.min(minHPA, hpa)
                        maxHPA = math.max(maxHPA, hpa)
                        count = count + 1
                    end
                end

                local average = count > 0 and (totalHPA / count) or 100
                minHPA = count > 0 and minHPA or 100
                maxHPA = count > 0 and maxHPA or 100

                return average, minHPA, maxHPA
            end,

            around = function()
                return function(reference, range, filter)
                    return collectionMethods.around(entities, reference, range, filter);
                end;
            end,

            aroundPredict = function()
                return function(reference, range, time, filter)
                    return collectionMethods.aroundPredict(entities, reference, range, time, filter);
                end;
            end,

            plus = function()
                return function(list2)
                    return collectionMethods.plus(entities, list2);
                end;
            end,

            canDispelMagic = function()
                return function()
                    return collectionMethods.canDispelMagic(entities);
                end;
            end,

            near = function()
                return function(x, y, z, radius)
                    return collectionMethods.near(entities, x, y, z, radius);
                end;
            end,

            targeting = function()
                return function(target_2, filter)
                    return collectionMethods.targeting(entities, target_2, filter);
                end;
            end,

            rect = function()
                return function(x1, y1, z1, x2, y2, z2, radius, filter)
                    return collectionMethods.rect(entities, x1, y1, z1, x2, y2, z2, radius, filter);
                end;
            end,

            arcAngle = function()
                return function(radius, angle, segments, mainTarget, excludeTarget)
                    return collectionMethods.arcAngle(entities, radius, angle, segments, mainTarget, excludeTarget);
                end;
            end,

            arc = function()
                return function(x, y, z, radius, angle, facing, filter)
                    return collectionMethods.arc(entities, x, y, z, radius, angle, facing, filter);
                end;
            end,

            sort = function()
                return function(sortFunc)
                    tableSort(entities, sortFunc);
                    return entities;
                end;
            end,

            stomp = function()
                return function(callback, options)
                    return collectionMethods.stomp(entities, callback, options);
                end;
            end,

            loop = function()
                return function(callback)
                    return collectionMethods.iterate(entities, callback);
                end;
            end,

            priority = function()
                return function(priorityFunc)
                    return collectionMethods.priority(entities, priorityFunc);
                end;
            end,

            track = function()
                return function(callback, options)
                    return collectionMethods.track(entities, callback, options);
                end;
            end,

            within = function()
                return function(range)
                    return collectionMethods.within(entities, range);
                end;
            end,

            filter = function()
                return function(predicate)
                    return collectionMethods.filter(entities, predicate);
                end;
            end,

            find = function()
                return function(callback)
                    for i = 1, #entities do
                        local entity = entities[i];
                        local result, reason = callback(entity)
                        if result then
                            return entity, reason;
                        end
                    end
                end;
            end,

            byid = function()
                return function(idFilter)
                    local isTable = type(idFilter) == "table";
                    local results = {};

                    for i = 1, #entities do
                        local entity = entities[i];
                        if isTable then
                            if (tContains(idFilter, entity['id'] or "") or tContains(idFilter, entity['spellId'] or "")) then
                                results[#results + 1] = entity;
                            end
                        elseif ((entity['id'] == idFilter) or (entity['spellId'] == idFilter)) then
                            results[#results + 1] = entity;
                        end
                    end

                    AA.immerseOL(results);
                    return results;
                end;
            end,

            simplify = function()
                return function(tolerance, includeZ)
                    local simplified = AA.simplifyPath(entities, tolerance, includeZ);
                    return simplified;
                end;
            end,

            follow = function()
                return function()
                    if (#entities < 1) then
                        return ;
                    end
                    local lastPoint;
                    local x, y, z;

                    entities.loop(function(point, index)
                        local px, py, pz = point['x'], point['y'], point['z'];
                        if (px and py and pz) then
                            player = player or AA['player'];
                            local dist = player.distanceToLiteral(px, py, pz);

                            if (dist > 0.5) then
                                if not AA['lastMoveToCall'] then
                                    AA['lastMoveToCall'] = GetTime();
                                elseif ((GetTime() - AA['lastMoveToCall']) < 0.055) then
                                    return true;
                                else
                                    AA['lastMoveToCall'] = GetTime();
                                end

                                local threshold = 0.35 + (player['speed2'] / 7);

                                if ((dist < (1 + threshold)) and (index < #entities)) then
                                    local playerX, playerY, playerZ = player.position();
                                    local nextPoint = entities[index + 1];
                                    local nextX, nextY, nextZ;

                                    if nextPoint then
                                        nextX, nextY, nextZ = nextPoint['x'], nextPoint['y'], nextPoint['z'];
                                    else
                                        nextX, nextY, nextZ = px, py, pz;
                                    end

                                    local angleBetween = AA.anglesBetween(playerX, playerY, playerZ, nextX, nextY, nextZ);
                                    px, py, pz = px + (math.cos(angleBetween) * threshold), py + (math.sin(angleBetween) * threshold), pz;
                                    x, y, z = px, py, pz;
                                else
                                    MoveTo(px, py, pz);
                                    lastPoint = true;
                                    return true;
                                end
                            end
                        end
                    end);

                    if (not lastPoint and x and y and z) then
                        MoveTo(x, y, z);
                    end
                end;
            end,

            reasonableAngleChange = function()
                return function(point1, point2)
                    local px, py, pz = player.position();
                    local angle1 = AA.anglesBetween(px, py, pz, point1.x, point1.y, point1.z);
                    local angle2 = AA.anglesBetween(point1.x, point1.y, point1.z, point2.x, point2.y, point2.z);
                    local angleDiff = AA.angleDist(angle1, angle2, true);
                    return angleDiff < 1.5;
                end;
            end,

            draw = function()
                return function()
                    AA:DrawPath(entities);
                end;
            end
        };

        -- Check special properties first
        local specialHandler = specialProperties[key];
        if specialHandler then
            return specialHandler();
        end

        -- Handle aliases
        if key == "lowestLR" then
            return specialProperties.lowestLoS();
        elseif key == "iterate" or key == "forEach" or key == "foreach" then
            return specialProperties.loop();
        elseif key == "score" then
            return specialProperties.priority();
        elseif key == "byID" or key == "byId" then
            return specialProperties.byid();
        end

        -- Check list function callbacks
        local listFunc = listFunctionCallbacks[getLower(key)];
        if listFunc then
            return function(...)
                return listFunc(entities, ...);
            end;
        end

        return nil;
    end
};

-- Apply immersion to object lists
AA.immerseOL = function(table)
    return setmetatable(table, objectsListMT);
end;

AA.clearInternalCaches = function()
    local processedGUIDs = {}
    local existsByGUID = {}

    for i = 1, #objectListNames do
        local cacheGroup = AA.internal[objectListNames[i]]
        if cacheGroup then
            local lastIndex = #cacheGroup
            for j = lastIndex, 1, -1 do
                local entry = cacheGroup[j]
                if entry then
                    local guid = entry.guid

                    if guid then
                        processedGUIDs[guid] = true
                    end

                    local exists
                    if guid then
                        exists = existsByGUID[guid]
                        if exists == nil then
                            entry.exists = nil
                            entry.cacheLiteral['exists'] = nil
                            exists = entry.exists
                            existsByGUID[guid] = exists
                        end
                    else
                        entry.exists = nil
                        entry.cacheLiteral['exists'] = nil
                        exists = entry.exists
                    end

                    if not exists then
                        cacheGroup[j] = cacheGroup[lastIndex]
                        cacheGroup[lastIndex] = nil
                        lastIndex = lastIndex - 1
                        if guid then
                            objectsByGUID[guid] = nil
                        end
                    else
                        for key, _ in pairs(entry.cacheLiteral) do
                            if key ~= 'exists' and key ~= 'guid' then
                                entry[key] = nil
                            end
                        end
                        entry.cacheLiteral = { exists = true }
                        if guid then
                            entry.cacheLiteral.guid = true
                        else
                            entry.guid = nil
                        end
                        wipe(entry.cache)
                    end
                else
                    cacheGroup[j] = cacheGroup[lastIndex]
                    cacheGroup[lastIndex] = nil
                    lastIndex = lastIndex - 1
                end
            end
        end
    end

    for guid, obj in pairs(objectsByGUID) do
        if obj and not processedGUIDs[guid] then
            local exists = existsByGUID[guid]

            if exists == nil then
                obj.exists = nil
                obj.cacheLiteral['exists'] = nil
                exists = obj.exists
                existsByGUID[guid] = exists
            end

            if not exists then
                objectsByGUID[guid] = nil
            else
                for key, _ in pairs(obj.cacheLiteral) do
                    if key ~= 'exists' and key ~= 'guid' then
                        obj[key] = nil
                    end
                end
                obj.cacheLiteral = { exists = true }
                if guid then
                    obj.cacheLiteral.guid = true
                else
                    obj.guid = nil
                end
                wipe(obj.cache)
            end
        end
    end
end

-- Initialize object lists
for _, listName in ipairs(objectListNames) do
    if not AA['internal'][listName] then
        AA['internal'][listName] = setmetatable({}, objectsListMT);
    else
        local list = AA['internal'][listName];
        for k, v in pairs(list) do
            list[k] = nil;
        end
    end
end

AA['inserted'] = {};

local function clearObjectList(listName)
    if AA.internal.loaded then
        AA.internal.loaded[listName] = nil
    end

    if not AA['internal'][listName] then
        AA['internal'][listName] = setmetatable({}, objectsListMT)
    else
        local list = AA['internal'][listName]
        wipe(list)
    end

    AA['inserted'][AA['internal'][listName]] = {}
end

AA.clearObjectList = clearObjectList

AA.updateObjectLists = function()
    local currentTime = AA['time'] or GetTime()

    for key, timestamp in pairs(shortTermCache) do
        if ((currentTime - timestamp) > 0.6) then
            longTermCache[key] = nil
            shortTermCache[key] = nil
        end
    end

    for key, timestamp in pairs(longTermCache) do
        if ((currentTime - timestamp) > 600) then
            longTermCache[key] = nil
            shortTermCache[key] = nil
        end
    end

    for guid, entries in pairs(rotationCache) do
        local newEntries = {}
        for i = 1, #entries do
            if entries[i] and ((currentTime - entries[i].time) <= 10) then
                newEntries[#newEntries + 1] = entries[i]
            end
        end
        if #newEntries > 0 then
            rotationCache[guid] = newEntries
        else
            rotationCache[guid] = nil
        end
    end

    AA.internal.loaded = {}

    for _, listName in ipairs(objectListNames) do
        clearObjectList(listName)
    end

    for i = 1, GetNumGroupMembers() do
        local unitId = AA['groupType'] .. i
        if (UnitIsVisible(unitId) and not UnitIsUnit(unitId, "player")) then
            local object = createObject(Object(unitId), AA['internal'].group)
            object['tag'] = unitId
        end
    end

    for i = 1, GetNumGroupMembers() do
        local unitId = AA['groupType'] .. i
        if UnitIsVisible(unitId) then
            local object = createObject(Object(unitId), AA['internal'].fullGroup)
            object['tag'] = unitId
        end
    end

    if (AA['groupType'] ~= "raid") then
        local fg = AA['internal'].fullGroup
        fg[#fg + 1] = AA.player
    end

    do
        local group = AA['internal'].group
        local write = 1
        for read = 1, #group do
            local obj = group[read]
            if not obj['dead'] then
                if write ~= read then
                    group[write] = obj
                end
                write = write + 1
            end
        end
        for i = write, #group do
            group[i] = nil
        end
    end

    do
        local fullGroup = AA['internal'].fullGroup
        local write = 1
        for read = 1, #fullGroup do
            local obj = fullGroup[read]
            if not obj['dead'] then
                if write ~= read then
                    fullGroup[write] = obj
                end
                write = write + 1
            end
        end
        for i = write, #fullGroup do
            fullGroup[i] = nil
        end
    end
end

-- Set player tag and add rune handling for DKs
AA['player']['tag'] = "player";
AA['player'].timeToRunes = function(runeCount)
    if (runeCount == 0) then
        return 0;
    end
    if (runeCount > 6) then
        return huge;
    end
    if (AA['player']['runes'] >= runeCount) then
        return 0;
    end

    local runeCooldowns = {};
    for i = 1, 6 do
        local cooldownInfo = {};
        local start, duration, runeReady = GetRuneCooldown(i);
        if not runeReady then
            cooldownInfo['cd'] = (start + duration) - GetTime();
            tinsert(runeCooldowns, cooldownInfo);
        end
    end

    table.sort(runeCooldowns, function(a, b)
        return a['cd'] < b['cd'];
    end);

    local neededRunes = runeCount - AA['player']['runes'];
    if (neededRunes <= #runeCooldowns) then
        return runeCooldowns[neededRunes]['cd'];
    end

    local extraNeeded = neededRunes - #runeCooldowns;
    return runeCooldowns[extraNeeded]['cd'];
end;

-- Initialize object lists
AA.updateObjectLists();
