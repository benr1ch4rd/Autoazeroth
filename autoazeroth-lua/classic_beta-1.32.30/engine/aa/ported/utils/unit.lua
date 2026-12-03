-- PORTED TO AA -- aa/ported/utils/unit.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utils/unit.lua.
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

local unlocker, AA = ...;

local Object = AA.Object or Object

local type = type
local select = select
local ipairs, pairs = ipairs, pairs;
local pi, band, atan2, atan, sqrt, pow, sin, cos, bor, floor = math['pi'], bit['band'], math['atan2'], math['atan'], math['sqrt'], math['pow'], math['sin'], math['cos'], bit['bor'], math['floor'];
local max = math['max']
local tinsert, tremove, tsort = tinsert, tremove, table['sort'];
local tostring = tostring
local lAfter = AA.After

local UnitAffectingCombat = UnitAffectingCombat;
local UnitExists = UnitExists
local UnitIsUnit = UnitIsUnit
local UnitIsPlayer = UnitIsPlayer;

local GetSpecializationInfoByID = GetSpecializationInfoByID
local GetArenaOpponentSpec = GetArenaOpponentSpec
local GetNumArenaOpponents = GetNumArenaOpponents
local UnitGroupRolesAssigned = UnitGroupRolesAssigned

local GetSpellInfo, GetSpellBaseCooldown, GetTime = AA['dep']['GetSpellInfo'], GetSpellBaseCooldown, GetTime;

local tContains = tContains;
local UnitIsFriend = UnitIsFriend;

local CastSpellByID = AA.protected.CastSpellByID
local CastSpellByName = AA.protected.CastSpellByName

local TraceLine = AA.TraceLine;
local ObjectManager = AA.ObjectManager;
local MovementFlag = AA.MovementFlag;
local PathTypes = AA.PathTypes;

local ObjectTarget = AA.ObjectTarget
local ObjectPosition = AA.ObjectPosition or ObjectPosition
local ObjectGUID = AA.ObjectGUID or ObjectGUID
local ObjectID = AA.ObjectID or ObjectID
local ObjectRotation = AA.ObjectRotation or ObjectRotation

local player = AA.player

local MAX_UNIT_DISTANCE = 100

C_Timer.NewTicker(0, function(v133)
    if not player then
        player = AA.player
    else
        v133:Cancel();
    end
end);

local ObjectIDs = AA['ObjectIDs'] or {};

AA.IsSpellOnGCD = function(spellID)
    if spellID == 215769 then
        return 1.5 / (1 + player.haste)
    end

    local spellInfo = GetSpellInfo(spellID)
    if spellInfo then
        local v454, v455 = GetSpellBaseCooldown(spellInfo)
        return v455 and (v455 > 0)
    end
end

local IsSpellOnGCD = AA['IsSpellOnGCD']
local castHistory = {};
local lastKeySimTime = {};

AA.CastSpellByName = function(spellName, target)
    local _, __2, __3, __4, __5, __6, spellID = GetSpellInfo(spellName)
    if not spellID then
        return
    end

    AA.CastByID(spellID, target, true)
end

AA.CastByID = function(spellID, target, useSpellName)
    target = ((type(target) == "table") and target['pointer']) or target;

    if (IsSpellOnGCD(spellID) or not castHistory[spellID] or ((AA.time - castHistory[spellID]) > (AA['buffer'] + 0.225))) then
        if useSpellName then
            CastSpellByName(GetSpellInfo(spellID), target or "");
        else
            CastSpellByID(spellID, target or "");
        end

        castHistory[spellID] = AA.time;

        if SimulateKeyPress then
            local bind = AA.GetKeybind(spellID)
            if bind and (not lastKeySimTime[spellID] or (AA.time - lastKeySimTime[spellID]) > 0.04 + math.random() * 0.08) then
                lastKeySimTime[spellID] = AA.time
                SimulateKeyPress(bind.cmd, bind.keyCode, true)
                if bind.keyCode then
                    lAfter(0.05 + math.random() * 0.1, function()
                        SimulateKeyPress(nil, bind.keyCode, false)
                    end)
                end
            end
        end
    end
end

AA.UnitIsUnit = function(unit1, unit2)
    if type(unit1) == "table" then
        if type(unit2) == "table" then
            return unit2.pointer == unit1.pointer
        end
        unit1 = unit1.pointer
    elseif type(unit1) == "string" then
        unit1 = Object(unit1)
    end

    if type(unit2) == "table" then
        unit2 = unit2.pointer
    elseif type(unit2) == "string" then
        unit2 = Object(unit2)
    end

    if not unit1 or not unit2 or not UnitExists(unit1) or not UnitExists(unit2) then
        return false
    end

    return UnitIsUnit(unit1, unit2)
end

local function losCoords(unit, x, y, z, ignoreBuff)
    if type(unit) ~= "table" then
        AA.debug.unit("Invalid object passed to LoSCoords")
        return
    end

    if not unit.exists then
        return false
    end

    if not x or not y or not z then
        AA.debug.unit("Invalid coords passed to to LoSCoords")
        return
    end

    local unitX, unitY, unitVisible = unit.position()

    if not unitVisible then
        AA.debug.unit("primary unit not visible in losCoords check, returning false")
        return false
    end

    if not ignoreBuff and AA.pvp then
        if AA.fightingWithClass(AA.id.class.ROGUE)
                or AA.alliedWithClass(AA.id.class.ROGUE)
                or AA.player.class3 == AA.id.class.ROGUE
        then
            local auraData = unit.debuff(212183)
            if auraData then
                local debuffCaster = auraData[7]
                if debuffCaster and not unit.friendOf(debuffCaster) then
                    return true
                end
            end
        end
    end

    local losFlags
    if AA.encounterID == 2684 or AA.mapID == 617 then
        losFlags = AA.collisionFlags
    else
        losFlags = AA.losFlags
    end

    local hitX, hitY, hitZ = TraceLine(unitX, unitY, unitVisible + 1.8, x, y, z + 1.8, losFlags)
    return (hitX == 0) and (hitY == 0) and (hitZ == 0)
end

AA.losCoords = AA.cch:new(3, losCoords, function(unit, x, y, z, ignoreBuff)
    local key = unit and unit.guid or "nil"
    local rx = floor(x * 10 + 0.5) / 10
    local ry = floor(y * 10 + 0.5) / 10
    local rz = floor(z * 10 + 0.5) / 10
    return key .. "_" .. rx .. "_" .. ry .. "_" .. rz .. "_" .. tostring(ignoreBuff)
end)

local losExceptions = ObjectIDs['LosExceptions'];
local los = function(unit1, unit2, ignoreDebuffs)
    if not unit1.exists then
        return false
    end

    if unit2 and not unit2.exists then
        return false
    end

    unit2 = unit2 or AA.player

    if unit1.id and losExceptions[unit1.id] then
        return true
    end
    if unit2.id and losExceptions[unit2.id] then
        return true
    end

    local x1, y1, z1 = unit1.position()
    local x2, y2, z2 = unit2.position()

    if not z1 then
        AA.debug.unit("primary unit not visible in los check, returning false")
        return false
    elseif not z2 then
        AA.debug.unit("secondary unit not visible in los check, returning false")
        return false
    end

    if not ignoreDebuffs and AA.pvp then
        if AA.fightingWithClass(AA.id.class.ROGUE)
                or AA.alliedWithClass(AA.id.class.ROGUE)
                or AA.player.class3 == AA.id.class.ROGUE then
            local auraData1 = unit1.debuff(212183)
            local auraData2 = unit2.debuff(212183)
            local controllingUnit1 = auraData1 and auraData1[7]
            local controllingUnit2 = auraData2 and auraData2[7]

            local isCaster1FriendlyToUs = controllingUnit1 and unit2.friendOf(controllingUnit1)
            local isCaster2FriendlyToUs = controllingUnit2 and unit2.friendOf(controllingUnit2)

            if controllingUnit1 and not isCaster1FriendlyToUs then
                if not auraData2 then
                    return false
                end
                if controllingUnit2 ~= controllingUnit1 then
                    return false
                end
            end

            if controllingUnit2 and not isCaster2FriendlyToUs then
                if not auraData1 then
                    return false
                end
                if controllingUnit1 ~= controllingUnit2 then
                    return false
                end
            end
        end

        -- performance disable for now I guess
        --if unit2.class2 == "HUNTER" then
        --    return unit1.debuff(393480, unit2) ~= nil
        --end
    end

    local traceResult, collisionX, collisionY = 0, 0, 0
    traceResult, collisionX, collisionY = TraceLine(x1, y1, z1 + 1.68, x2, y2, z2 + 1.68, AA.losFlags)

    return (traceResult == 0) and (collisionX == 0) and (collisionY == 0)
end
AA.los = AA.cch:new(3, los, function(unit1, unit2, ignoreDebuffs)
    local key1 = unit1 and unit1.guid or "nil"
    local key2
    if not unit2 then
        key2 = "player"
    elseif not unit2.exists then
        key2 = "nonexistent"
    else
        key2 = unit2.guid or "nil"
    end
    return key1 .. "_" .. key2 .. "_" .. tostring(ignoreDebuffs)
end)

AA.GetUnitCooldown = function(v155, v156)
    return (AA['CooldownTracker'][v155] and AA['CooldownTracker'][v155][v156]) or 0;
end;

AA.Distance = function(arg1, arg2, arg3, arg4, arg5, arg6)
    local type1, type2 = type(arg1), type(arg2)

    if type1 == "table" and type2 == "number" then
        local x1, y1, z1 = arg1.position()
        if not x1 or not arg2 then
            AA.debug.unit("object didn't exist for distance check against set coords, coords were given but no object exists")
            return 9999
        end
        local dx, dy, dz = x1 - arg2, y1 - arg3, z1 - arg4
        return sqrt(dx * dx + dy * dy + dz * dz)

    elseif type1 == "number" and type2 == "number" then
        if not (arg3 and arg4 and arg5 and arg6) then
            return 9999
        end
        local dx, dy, dz = arg4 - arg1, arg5 - arg2, arg6 - arg3
        return sqrt(dx * dx + dy * dy + dz * dz)

    else
        if not arg1 then
            AA.debug.unit("'false' received by distance check (sx)")
            return 9999
        end
        arg2 = arg2 or player
        local x1, y1, z1 = arg1.position()
        local x2, y2, z2 = arg2.position()
        if not (x1 and y1 and z1 and x2 and y2 and z2) then
            return 9999
        end
        if not x1 then
            AA.debug.unit("object1 not visible in distance check")
            return 9999
        end
        if arg2 and not x2 then
            AA.debug.unit("object2 not visible in distance check")
            return 9999
        end
        local dx, dy, dz = x2 - x1, y2 - y1, z2 - z1
        return sqrt(dx * dx + dy * dy + dz * dz)
    end
end
AA.distance = AA.Distance

AA.PositionFromPosition = function(x, y, z, distance, horizontalAngle, verticalAngle)
    local newX = (cos(horizontalAngle) * distance) + x
    local newY = (sin(horizontalAngle) * distance) + y
    local newZ = (sin(0) * distance) + z

    return newX, newY, newZ
end;

AA.AnglesBetween = function(x1, y1, z1, x2, y2, z2)
    local horizontalAngle = math.atan2(y2 - y1, x2 - x1) % (math.pi * 2)
    local horizontalDistance = math.sqrt(math.pow(x1 - x2, 2) + math.pow(y1 - y2, 2))
    local verticalAngle
    if horizontalDistance == 0 then
        verticalAngle = (z1 ~= z2) and (math.pi / 2) or 0
    else
        verticalAngle = math.atan((z1 - z2) / horizontalDistance) % math.pi
    end

    return horizontalAngle, verticalAngle
end

AA.anglesBetween = AA.AnglesBetween

local v57 = {};
C_Timer.NewTicker(8, function()
    wipe(v57);
end);
AA['rolesCachedByPointer'] = v57;

local v61 = {};
C_Timer.NewTicker(120, function()
    v61 = {};
end);

local tankSpecIds = {
    [AA.id.spec.BLOOD] = true,
    [AA.id.spec.VENGEANCE] = true,
    [AA.id.spec.GUARDIAN] = true,
    [AA.id.spec.PROTECTION_PALADIN] = true,
    [AA.id.spec.PROTECTION_WARRIOR] = true,
    [AA.id.spec.BREWMASTER] = true
}

local meleeSpecIds = {
    [AA.id.spec.FROST_DK] = true,
    [AA.id.spec.UNHOLY] = true,
    [AA.id.spec.HAVOC] = true,
    [AA.id.spec.FERAL] = true,
    [AA.id.spec.SURVIVAL] = true,
    [AA.id.spec.WINDWALKER] = true,
    [AA.id.spec.RETRIBUTION] = true,
    [AA.id.spec.ASSASSINATION] = true,
    [AA.id.spec.OUTLAW] = true,
    [AA.id.spec.SUBTLETY] = true,
    [AA.id.spec.ENHANCEMENT] = true,
    [AA.id.spec.ARMS] = true,
    [AA.id.spec.FURY] = true
}

local rangedSpecIds = {
    [AA.id.spec.FROST_MAGE] = true,
    [AA.id.spec.FIRE] = true,
    [AA.id.spec.ARCANE] = true,
    [AA.id.spec.BEAST_MASTERY] = true,
    [AA.id.spec.MARKSMANSHIP] = true,
    [AA.id.spec.SHADOW] = true,
    [AA.id.spec.ELEMENTAL] = true,
    [AA.id.spec.AFFLICTION] = true,
    [AA.id.spec.DESTRUCTION] = true,
    [AA.id.spec.DEMONOLOGY] = true,
    [AA.id.spec.BALANCE] = true,
    [AA.id.spec.DEVOURER] = true,
    [AA.id.spec.DEVASTATION] = true,
    [AA.id.spec.AUGMENTATION] = true
}

local healerSpecIds = {
    [AA.id.spec.HOLY_PRIEST] = true,
    [AA.id.spec.HOLY_PALADIN] = true,
    [AA.id.spec.RESTORATION_DRUID] = true,
    [AA.id.spec.RESTORATION_SHAMAN] = true,
    [AA.id.spec.MISTWEAVER] = true,
    [AA.id.spec.DISCIPLINE] = true,
    [AA.id.spec.PRESERVATION] = true
}

local function getRoleBySpecId(specId)
    if tankSpecIds[specId] then
        return "tank"
    elseif healerSpecIds[specId] then
        return "healer"
    elseif meleeSpecIds[specId] then
        return "melee"
    elseif rangedSpecIds[specId] then
        return "ranged"
    end

    return "unknown"
end

local function getUnitRole(unit, pointer)
    local assignedRole = UnitGroupRolesAssigned(pointer)

    if assignedRole == "HEALER" then
        return "healer"
    elseif assignedRole == "TANK" then
        return "tank"
    end

    local inspectData = AA.inspectCache[unit.guid]
    if inspectData and inspectData.specID then
        local cachedRole = getRoleBySpecId(inspectData.specID)
        if cachedRole ~= "unknown" then
            return cachedRole
        end
    end

    if not unit.enemy then
        if not AA.retail and unit.distLiteral > 25 then
            return
        end
        AA.queueInspect(unit.guid)
    end

    if AA.player.guid ~= unit.guid and GetArenaOpponentSpec then
        for i = 1, AA.ArenaOpponentCount() do
            if AA.UnitIsUnit("arena" .. i, unit) then
                local specID = GetArenaOpponentSpec(i)
                if specID and (not AA.retail or AA.ArenaSpecKnown(specID)) then
                    local role = select(5, GetSpecializationInfoByID(specID))

                    if role == "HEALER" then
                        return "healer"
                    end

                    if role == "TANK" then
                        return "tank"
                    end

                    return getRoleBySpecId(specID)
                end
            end
        end
    end

    if ObjectSpecializationID then
        return getRoleBySpecId(ObjectSpecializationID(unit.pointer))
    end

    return "unknown"
end

AA.GetUnitRole = function(unit)
    if type(unit) ~= "table" or not unit.exists then
        return
    end

    if unit.initOptions and unit.initOptions.dummy then
        return "dummy"
    end

    if not unit.player then
        return "pet"
    end

    local guid = unit.guid
    if not guid then
        return "unknown"
    end

    return getUnitRole(unit, unit.pointer)
end

AA.UnitMovingDirection = function(unit)
    local rotation = ObjectRotation(unit);
    local movementFlags = MovementFlag(unit);
    local dirFlags = band(movementFlags, 15);
    local offset = 0;

    if (dirFlags == 2) then
        offset = pi;
    elseif (dirFlags == 4) then
        offset = pi * 0.5;
    elseif (dirFlags == 8) then
        offset = pi * 1.5;
    elseif (dirFlags == bor(1, 4)) then
        offset = pi * 0.25;
    elseif (dirFlags == bor(1, 8)) then
        offset = pi * 1.75;
    elseif (dirFlags == bor(2, 4)) then
        offset = pi * 0.75;
    elseif (dirFlags == bor(2, 8)) then
        offset = pi * 1.25;
    end

    return (rotation + offset) % (pi * 2);
end;

AA.PositionBetween = function(x1, y1, z1, x2, y2, z2, distance)
    local horizontalAngle, verticalAngle = AA.AnglesBetween(x1, y1, z1, x2, y2, z2)
    return AA.PositionFromPosition(x1, y1, z1, distance, horizontalAngle, verticalAngle)
end;
AA['positionBetween'] = AA['PositionBetween'];

AA.GroundZ = function(x, y, z)
    if not y then
        x, y, z = x.position()
    end

    local hitX, hitY, hitZ = TraceLine(x, y, z + 4, x, y, -1000, AA.collisionFlags)

    if (hitX == 0) then
        return x, y, z
    end

    return hitX, hitY, hitZ
end

AA.enemiesAroundPoint = function(centerX, centerY, centerZ, range, excludeUnit)
    local countInRange = 0
    local countWithin1_5Range = 0
    local totalDistance = 1e-5

    local enemies = AA.enemies
    local distance_2 = AA.Distance

    enemies.loop(function(enemy)
        if enemy.isUnit(excludeUnit) then
            return
        end

        local ex, ey, ez = enemy.position()
        local distance = distance_2(centerX, centerY, centerZ, ex, ey, ez)

        if distance < range then
            countInRange = countInRange + 1
            totalDistance = totalDistance + range
        end

        if distance < range * 1.5 then
            countWithin1_5Range = countWithin1_5Range + 1
            totalDistance = totalDistance + distance
        end
    end)

    local averageDistance = totalDistance / countWithin1_5Range
    return countInRange, 0, averageDistance
end
AA['EnemiesAroundPoint'] = AA['enemiesAroundPoint'];
AA['EnemiesAroundPosition'] = AA['enemiesAroundPoint'];
AA['enemiesAroundPosition'] = AA['enemiesAroundPoint'];

local ObjectType = AA.ObjectType or ObjectType;
local Objects = Objects;

AA.GetObjectWithGUID = function(guid)
    if not guid or guid == "" then
        return AA.unitPrototype
    end

    if type(guid) == "table" and guid.guid then
        guid = guid.guid
    end

    if AA.objectsByGUID[guid] then
        AA.objectsByGUID[guid]:ClearCache()
        return AA.objectsByGUID[guid]
    end

    if AA.player and guid == AA.player.guid then
        return AA.player
    end

    local obj = Object(guid)
    if obj then
        return AA.createObject(obj, nil, { guid = guid })
    end

    return AA.unitPrototype
end

AA.GetObjectWithRef = function(unitRef)
    if not unitRef then
        return AA.unitPrototype
    end

    local guid = UnitGUID(unitRef)
    if guid then
        return AA.GetObjectWithGUID(guid)
    end

    return AA.unitPrototype
end

local createObject;
local _ENV = getfenv(1);
local twipe = table['wipe'];

local unitAPICache = {};
C_Timer.NewTicker(0.33, function()
    twipe(unitAPICache);
end);

local memoizedEnvCall = function(useFlag, funcName, ...)
    if not useFlag then
        return
    end

    local cache = unitAPICache
    local key = funcName
    local args = { ... }

    for i = 1, #args do
        local part = tostring(args[i])
        if part then
            key = key .. part
        end
    end

    if cache then
        local cached = cache[key]
        if cached ~= nil then
            return cached
        end
    end

    local fn = _ENV[funcName]
    local result = fn(...)
    if cache then
        cache[key] = result
    end
    return result
end;

local function unitCreationFunction(object, sourceObj, list, extraData)
    if object then
        local inserted = AA.inserted;
        if (inserted and inserted[list] and not inserted[list][object]) then
            list[#list + 1] = object;
            inserted[list][object] = true;
        end
        return object;
    end
    return createObject(sourceObj, list, extraData);
end

local objectsCache = {}

AA.clearObjectsCache = function()
    for k in pairs(objectsCache) do
        objectsCache[k] = nil
    end
end

local function processObjectTypes(objectTypes, callback)
    local isPvp = AA.pvp
    local px, py, pz
    local maxObjectDistanceSq

    if not isPvp then
        player = player or AA.player
        px, py, pz = player.position()
        if px and py and pz then
            local maxDist = AA.saved.pve_object_distance or MAX_UNIT_DISTANCE
            maxObjectDistanceSq = maxDist * maxDist
        end
    end

    for _, objType in ipairs(objectTypes) do
        local objects = objectsCache[objType]
        if not objects then
            objects = ObjectManager(objType)
            objectsCache[objType] = objects
        end

        for j = 1, #objects do
            local obj = objects[j]
            local process = true

            if maxObjectDistanceSq then
                local ox, oy, oz = ObjectPosition(obj)
                if ox and oy and oz then
                    local dx = ox - px
                    local dy = oy - py
                    local dz = oz - pz
                    if (dx * dx) + (dy * dy) + (dz * dz) > maxObjectDistanceSq then
                        process = false
                    end
                end
            end

            if process then
                local guid = (ObjectGUID and ObjectGUID(obj)) or UnitGUID(obj)
                callback(obj, objType, guid)
            end
        end
    end
end

AA.loadUnits = function(unitType)
    player = player or AA.player;
    local arena = AA.arena;
    local instanceType2 = AA.instanceType2;
    local isPvP = instanceType2 == "pvp";
    local internalLoaded = AA.internal.loaded;
    local internal = AA.internal;
    createObject = createObject or AA.createObject;

    local objectsByGUID = AA.objectsByGUID;
    local arenaBlacklist = ObjectIDs.ArenaUnitBlacklist or {};
    if not internalLoaded then
        internalLoaded = {};
    end

    if unitType == "objects" then
        if internalLoaded.objects then
            return
        end
        processObjectTypes({ 8 }, function(obj, objType, guid)
            unitCreationFunction(objectsByGUID[guid], obj, AA.internal.objects, { guid = guid });
        end);
        internalLoaded.objects = true;
        return
    end

    if unitType == "dynamicObjects" then
        if internalLoaded.dynamicObjects then
            return
        end
        processObjectTypes({ 9 }, function(obj, objType, guid)
            unitCreationFunction(objectsByGUID[guid], obj, AA.internal.dynamicObjects);
        end);
        internalLoaded.dynamicObjects = true;
        return
    end

    if unitType == "areaTriggers" then
        if internalLoaded.areaTriggers then
            return
        end
        processObjectTypes({ 11 }, function(obj, objType, guid)
            unitCreationFunction(guid and objectsByGUID[guid], obj, AA.internal.areaTriggers);
        end);
        internalLoaded.areaTriggers = true;
        return
    end

    if internalLoaded[unitType] then
        return
    end

    local objectTypes = {};

    if ((unitType ~= "friends") and (unitType ~= "players")) then
        objectTypes[#objectTypes + 1] = 5;
        internalLoaded.units = true;
        internalLoaded.friendlyTotems = true;
    end

    if ((unitType ~= "units") and (unitType ~= "totems") and (unitType ~= "friendlyTotems")
            and (unitType ~= "pets") and (unitType ~= "enemyPets")
            and (unitType ~= "friendlyPets") and (unitType ~= "clones")) then

        objectTypes[#objectTypes + 1] = 6;
        internalLoaded.players = true;
    end

    if (unitType == "pets") then
        internalLoaded.pets = true;
    elseif (unitType == "friends") then
        internalLoaded.friends = true;
    elseif (unitType ~= "friendlyPets") then
        internalLoaded.totems = true;
        internalLoaded.clones = true;

        if ((internalLoaded.units or tContains(objectTypes, 5)) and
                (internalLoaded.players or tContains(objectTypes, 6))) then
            internalLoaded.enemies = true;
            internalLoaded.allEnemies = true;
        end
    end

    processObjectTypes(objectTypes, function(obj, objType, guid)
        if not obj then
            return
        end
        if not guid then
            return
        end

        local existingObj = objectsByGUID[guid];

        local isPlayer = UnitIsPlayer(obj)
        local isDead = memoizedEnvCall(guid, "UnitIsDeadOrGhost", obj);

        if isDead then
            unitCreationFunction(existingObj, obj, internal.dead);
            return
        end

        local canAttack = (unitType ~= "friends") and (unitType ~= "friendlyPets") and
                memoizedEnvCall(guid, "UnitCanAttack", "player", obj);
        local objectId = ObjectID(obj);

        local combatExceptions = AA.GetList('combat_exceptions') or {}
        local unitBlacklist = AA.GetList('unit_blacklist') or {}
        local isFriend, isCharmed, isOtherPet, isTotemAny

        if (objType == 6) then
            unitCreationFunction(existingObj, obj, internal.players, { type = 6 });
        elseif ((objType == 5) and (not arena or not objectId or (objectId and not arenaBlacklist[objectId]))) then
            unitCreationFunction(existingObj, obj, internal.units);
        end

        if ((objectId == 59271) or (objectId == 59262)) then
            unitCreationFunction(existingObj, obj, AA.internal.objects);
            return
        end

        if (((unitType == "pets") or (unitType == "friendlyPets") or (unitType == "enemyPets")) and not isPlayer) then
            if isOtherPet == nil then
                isOtherPet = memoizedEnvCall(guid, "UnitIsOtherPlayersPet", obj) and true or false
            end
            if isOtherPet then
                unitCreationFunction(existingObj, obj, internal.pets);
                if canAttack then
                    unitCreationFunction(existingObj, obj, internal.enemyPets);
                else
                    if isFriend == nil then
                        isFriend = memoizedEnvCall(guid, "UnitIsFriend", "player", obj) and true or false
                    end
                    if isFriend then
                        unitCreationFunction(existingObj, obj, internal.friendlyPets);
                    end
                end
            end
        end

        local totemList = AA.GetList("pvp_totems") or {}
        if isTotemAny == nil then
            isTotemAny = (objectId ~= nil and totemList[objectId]) and true or false
        end
        if isFriend == nil then
            isFriend = memoizedEnvCall(guid, "UnitIsFriend", "player", obj) and true or false
        end
        if isTotemAny and isFriend then
            unitCreationFunction(existingObj, obj, internal.friendlyTotems);
        end

        if canAttack then
            if isCharmed == nil then
                isCharmed = memoizedEnvCall(guid, "UnitIsCharmed", obj) and true or false
            end
            if not isCharmed then
                unitCreationFunction(existingObj, obj, internal.allEnemies);
            end

            if ((objectId == 69791) or (objectId == 69792)) then
                unitCreationFunction(existingObj, obj, internal.wwClones);
            end

            if isTotemAny then
                unitCreationFunction(existingObj, obj, internal.totems);
            end

            if (arena or isPvP) then
                if (isPlayer or (AA.mapID == 2177)) then
                    if isCharmed == nil then
                        isCharmed = memoizedEnvCall(guid, "UnitIsCharmed", obj) and true or false
                    end
                    if (not isCharmed and not totemList[objectId]) then
                        unitCreationFunction(existingObj, obj, internal.enemies);
                    end
                else
                    if isOtherPet == nil then
                        isOtherPet = memoizedEnvCall(guid, "UnitIsOtherPlayersPet", obj) and true or false
                    end
                    if isOtherPet then
                        unitCreationFunction(existingObj, obj, internal.enemyPets);
                    end
                end
            else
                if isOtherPet == nil then
                    isOtherPet = memoizedEnvCall(guid, "UnitIsOtherPlayersPet", obj) and true or false
                end
                if isOtherPet then
                    unitCreationFunction(existingObj, obj, internal.enemyPets);
                end

                if (objectId and ObjectIDs['Dummies'][objectId]) then
                    unitCreationFunction(existingObj, obj, internal.enemies, { dummy = true });
                elseif isPlayer then
                    if (UnitIsUnit(obj, "target") or UnitIsUnit(obj, "focus")) then
                        unitCreationFunction(existingObj, obj, internal.enemies);
                    else
                        local target = ObjectTarget(obj);
                        if (target and UnitIsUnit("player", target)) then
                            unitCreationFunction(existingObj, obj, internal.enemies);
                        end
                    end
                elseif ((objectId and combatExceptions[objectId]) or
                        (UnitAffectingCombat(obj) and objectId and not unitBlacklist[objectId])) then
                    unitCreationFunction(existingObj, obj, internal.enemies);
                else
                    local target = ObjectTarget(obj);
                    if target then
                        local targetType = ObjectType(target);
                        if ((targetType == 6) or (targetType == 7)) then
                            unitCreationFunction(existingObj, obj, internal.enemies);
                        end
                    end
                end
            end
        elseif (isPlayer and not isDead and (arena or isPvP)) then
            if isFriend == nil then
                isFriend = memoizedEnvCall(guid, "UnitIsFriend", "player", obj) and true or false
            end
            if not isFriend then
                if isCharmed == nil then
                    isCharmed = memoizedEnvCall(guid, "UnitIsCharmed", obj) and true or false
                end
                if not isCharmed then
                    unitCreationFunction(existingObj, obj, internal.enemies);
                end
            end
        end

        if (unitType == "friends") then
            if (isPlayer and UnitIsFriend("player", obj)) then
                unitCreationFunction(existingObj, obj, internal.friends);
            end
        end
    end);
end;

AA.UnitIsFacingPosition = function(unit, targetX, targetY, targetZ, angleTolerance, ignoreDistance)
    if not unit.exists then
        AA.debug.unit("invalid object passed to UnitIsFacingPosition")
        return false
    end

    if not targetX or not targetY or not targetZ then
        AA.debug.unit("invalid position passed to UnitIsFacingPosition")
        return false
    end

    angleTolerance = angleTolerance or 180

    local unitPosX, unitPosY, unitPosZ = unit.position()

    local unitRotation = unit.rotation
    if type(unitRotation) ~= "number" then
        AA.debug.unit("unit.rotation is not a number: " .. tostring(unitRotation))
        return false
    end

    local targetAngle = AA.AnglesBetween(unitPosX, unitPosY, unitPosZ, targetX, targetY, targetZ)
    local angleDiff = (unitRotation > targetAngle) and (unitRotation - targetAngle) or (targetAngle - unitRotation)
    local minAngleDiff = (angleDiff < math.pi) and angleDiff or ((math.pi * 2) - angleDiff)
    local normalizedAngleDiff = minAngleDiff / (math.pi / 180)

    if normalizedAngleDiff < (angleTolerance / 2) then
        return true
    end

    local distance = unit.distanceToLiteral(targetX, targetY, targetZ)
    if (not ignoreDistance) and (distance < 1.5) then
        return true
    end

    return false
end

AA.UnitIsFacingUnit = function(unit, unit_2, v307)
    local v308;
    local v309;
    local v310;
    local v311;
    local v312;
    local v313;
    local v314;
    local v315;
    local v316;
    local v317;
    local v318;
    local v319;
if (not unit['exists'] or not unit_2['exists']) then
                return false;
            end
            v307 = v307 or 180;
            v308, v309, v310 = unit.position();
            
v311, v312, v313 = unit_2.position();
            v314 = unit['rotation'];
            v315 = AA.AnglesBetween(v308, v309, v310, v311, v312, v313);
            
v316 = ((v314 > v315) and (v314 - v315)) or (v315 - v314);
            v317 = ((v316 < pi) and v316) or ((pi * 2) - v316);
            v318 = v317 / (pi / 180);
            
if (v318 < (v307 / 2)) then
                return true;
            end
            v319 = unit.distanceToLiteral(unit_2);
            if (v319 < 1.5) then
                return true;
            end

end;

AA['MovingAwayHistory'] = {};
AA.TimeMovingAwayFrom = function(v320, v321, v322, v323)
    local v324;
    local v325;
    local v327;
v324 = AA['time'];
            v325 = 0;
            
AA['MovingAwayHistory'][#AA['MovingAwayHistory'] + 1 + 0] = { status = v322, pointer = v320, otherPointer = v321, time = v324 };
            v327 = { 1, 5, 9, 4, 8, 2057, 2053, 2049, 2056, 2052 };
            
for v413, v414 in ipairs(AA.MovingAwayHistory) do
                if (v414 and ((v324 - v414['time']) > 10)) then
                    tremove(AA.MovingAwayHistory, v413);
                end
            end
            v323 = v323 or {};
            
for v415, v416 in ipairs(AA.MovingAwayHistory) do
                if ((v416['pointer'] == v320) and (v416['otherPointer'] == v321)) then
                    if v416['status']['isMovingAway'] then
                        if ((v323['flags'] and tContains(v323.flags, v416['status'].flags)) or (not v323['flags'] and tContains(v327, v416['status'].flags))) then
                            local time = v324 - v416['time']
                                    if (time > v325) then
                                        v325 = time;
                                    end

                        end
                    else
                        v325 = 0;
                    end
                end
            end
            return v325

end;

AA['MovingTowardHistory'] = {};
AA.TimeMovingToward = function(v328, v329, v330, v331)
    local v332;
    local v333;
    local v335;
v332 = AA['time'];
            v333 = 0;
            
AA['MovingTowardHistory'][#AA['MovingTowardHistory'] + 1] = { status = v330, pointer = v328, otherPointer = v329, time = v332 };
            v335 = { 1, 5, 9, 2057, 2053, 2049 };
            
for v417, v418 in ipairs(AA.MovingTowardHistory) do
                if (v418 and ((v332 - v418['time']) > 10)) then
                    tremove(AA.MovingTowardHistory, v417);
                end
            end
            v331 = v331 or {};
            
for v419, v420 in ipairs(AA.MovingTowardHistory) do
                if ((v420['pointer'] == v328) and (v420['otherPointer'] == v329)) then
                    if v420['status']['isMovingToward'] then
                        if ((v331['flags'] and tContains(v331.flags, v420['status'].flags)) or (not v331['flags'] and tContains(v335, v420['status'].flags))) then
                            local time = v332 - v420['time']
                                    if (time > v333) then
                                        v333 = time;
                                    end

                        end
                    else
                        v333 = 0;
                    end
                end
            end
            return v333

end;

AA.IsPositionBetweenPositions = function(x1, y1, z1, x2, y2, z2, objX, objY, objZ, objRadius)
    local lineX = x2 - x1
    local lineY = y2 - y1
    local lineZ = z2 - z1

    local toObjX = objX - x1
    local toObjY = objY - y1
    local toObjZ = objZ - z1

    local lineLength2 = lineX * lineX + lineY * lineY + lineZ * lineZ

    if lineLength2 < 0.0001 then
        local dist2 = toObjX * toObjX + toObjY * toObjY + toObjZ * toObjZ
        return dist2 <= objRadius * objRadius
    end

    local t = (toObjX * lineX + toObjY * lineY + toObjZ * lineZ) / lineLength2

    t = math.max(0, math.min(1, t))

    local closestX = x1 + t * lineX
    local closestY = y1 + t * lineY
    local closestZ = z1 + t * lineZ

    local distX = objX - closestX
    local distY = objY - closestY
    local distZ = objZ - closestZ
    local distSquared = distX * distX + distY * distY + distZ * distZ

    return distSquared <= objRadius * objRadius
end

local function hasDirectGroundPath(fromX, fromY, fromZ, toX, toY, toZ)
    if not AA.path then
        return false
    end

    local path, pathType = AA.path(
            { x = fromX, y = fromY, z = fromZ },
            { x = toX, y = toY, z = toZ },
            { smooth = false }
    )

    if not path or #path < 2 then
        return false
    end

    if PathTypes and (pathType == PathTypes.PATHFIND_NOPATH or pathType == PathTypes.PATHFIND_INCOMPLETE) then
        return false
    end

    local directDistance = AA.Distance(fromX, fromY, fromZ, toX, toY, toZ)
    local pathDistance = 0
    local previousX, previousY, previousZ = fromX, fromY, fromZ

    for i = 1, #path do
        local point = path[i]
        pathDistance = pathDistance + AA.Distance(previousX, previousY, previousZ, point.x, point.y, point.z)
        previousX, previousY, previousZ = point.x, point.y, point.z
    end

    pathDistance = pathDistance + AA.Distance(previousX, previousY, previousZ, toX, toY, toZ)

    local allowedDistance = max(directDistance + 2, directDistance * 1.15)
    return pathDistance <= allowedDistance
end

AA.GetBestPosition = function(options, filterFunction)
    options = options or {}

    local range = options.range
    local minRange = options.minRange
    local maxRange = options.maxRange
    local rangeStep = options.rangeStep or 5

    if not range and not (minRange and maxRange) then
        AA.printDev("Hey dumb dumb put either 'range' or both 'minRange' and 'maxRange' in options dummy head dumbass.")
        return
    end

    local units = options.units or AA.enemies

    local searchRanges = {}
    if minRange and maxRange then
        for currentRange = minRange, maxRange, rangeStep do
            local rangePadding = 1
            local searchRadius = currentRange - rangePadding
            if searchRadius <= 0 then
                searchRadius = currentRange
            end
            searchRanges[#searchRanges + 1] = searchRadius
        end
    else
        local rangePadding = 1
        local searchRadius = range - rangePadding
        if searchRadius <= 0 then
            searchRadius = range
        end
        searchRanges[1] = searchRadius
    end

    if not filterFunction and type(options.filterFunction) == "function" then
        filterFunction = options.filterFunction
    end

    filterFunction = filterFunction or function()
        return true
    end

    local positionFilter = options.positionFilter
    local scoreFunction = options.scoreFunction
    local requirePlayerLoS = options.requirePlayerLoS ~= false
    local requireGroundPath = options.requireGroundPath == true
    local segments = options.segments or 20

    if segments <= 0 then
        segments = 20
    end

    local fullCircle = pi * 2
    local segmentAngle = fullCircle / segments

    local playerX, playerY, playerZ = player.position()
    local validPositions = {}
    local unitsLoop = units.loop

    for _, searchRadius in ipairs(searchRanges) do
        for i = 0, segments do
            local angle = i * segmentAngle
            local posX, posY, posZ = AA.GroundZ(
                    playerX + (searchRadius * cos(angle)),
                    playerY + (searchRadius * sin(angle)),
                    playerZ
            )

            if posX and posY and posZ then
                local hasRequiredLoS = not requirePlayerLoS or player.losCoords(posX, posY, posZ)
                local hasRequiredGroundPath = not requireGroundPath
                        or hasDirectGroundPath(playerX, playerY, playerZ, posX, posY, posZ)

                if hasRequiredLoS and hasRequiredGroundPath then
                    local totalDistance = 0
                    local unitCount = 0
                    local losBlockedCount = 0
                    local losVisibleCount = 0
                    local unitData = {}

                    unitsLoop(function(unit)
                        if filterFunction(unit) then
                            local unitX, unitY, unitZ = unit.position()
                            if unitX and unitY and unitZ then
                                local distance = AA.Distance(posX, posY, posZ, unitX, unitY, unitZ)
                                unitCount = unitCount + 1
                                totalDistance = totalDistance + distance

                                local hasLoS = unit.losCoords(posX, posY, posZ)
                                if hasLoS then
                                    losVisibleCount = losVisibleCount + 1
                                else
                                    losBlockedCount = losBlockedCount + 1
                                end

                                unitData[#unitData + 1] = {
                                    unit = unit,
                                    distance = distance,
                                    hasLineOfSight = hasLoS
                                }
                            end
                        end
                    end)

                    local averageRange = (unitCount > 0) and (totalDistance / unitCount) or 0
                    local context = {
                        pos = { posX, posY, posZ },
                        x = posX,
                        y = posY,
                        z = posZ,
                        avgRange = averageRange,
                        enemyCount = unitCount,
                        unitCount = unitCount,
                        losCount = losBlockedCount,
                        losBlockedCount = losBlockedCount,
                        losVisibleCount = losVisibleCount,
                        units = unitData
                    }

                    local keep = true
                    if positionFilter then
                        keep = positionFilter(posX, posY, posZ, context) ~= false
                    end

                    if keep then
                        local score
                        if scoreFunction then
                            score = scoreFunction(context)
                        end
                        context.score = score or averageRange
                        validPositions[#validPositions + 1] = context
                    end
                end
            end
        end
    end

    if #validPositions == 0 then
        return
    end

    table.sort(validPositions, function(a, b)
        return (a.score or 0) > (b.score or 0)
    end)

    local best = validPositions[1]
    return best.pos[1], best.pos[2], best.pos[3]
end

AA.GetBestPositionAwayFromEnemies = function(options, filterFunction, customEnemyList)
    local enemies = customEnemyList or AA.enemies
    local validPositions = {}
    local range = options.range or AA.printDev("Hey dumb dumb put range in options dummy head dumbass.")

    if not range then
        return
    end

    range = range - 1

    local checkLineOfSightPriority = options.losPrio
    local positionFilter = options.positionFilter
    local targetPrio = options.targetPrio and options.targetPrio.exists and options.targetPrio or nil
    local targetPrioRange = options.targetPrioRange or 40

    if not filterFunction and type(options.filterFunction) == "function" then
        filterFunction = options.filterFunction
    end

    filterFunction = filterFunction or function()
        return true
    end

    local fullCircle = math.pi * 2
    local numSegments = 20
    local segmentAngle = fullCircle / numSegments

    local playerX, playerY, playerZ = AA.player.position()
    local collisionFlags = AA.collisionFlags

    for i = 0, numSegments do
        local posX, posY, posZ = AA.GroundZ(
                playerX + (range * math.cos(i * segmentAngle)),
                playerY + (range * math.sin(i * segmentAngle)),
                playerZ
        )

        if posX and posY and posZ and
                (TraceLine(posX, posY, posZ + 1.7, playerX, playerY, playerZ + 1.7, collisionFlags) == 0) then

            local totalDistance = 0
            local enemyCount = 0
            local losCount = 0
            local skipPosition = false
            local targetGood = false

            -- Check target distance AND LOS if targetPrio is enabled
            if targetPrio then
                local targetX, targetY, targetZ = targetPrio.position()
                if targetX and targetY and targetZ then
                    local targetDistance = AA.Distance(posX, posY, posZ, targetX, targetY, targetZ)
                    if targetDistance < targetPrioRange then
                        targetGood = TraceLine(posX, posY, posZ + 1.7, targetX, targetY, targetZ + 1.7, collisionFlags) == 0
                    end
                end
            end

            for _, enemy in ipairs(enemies) do
                if filterFunction(enemy) then
                    local enemyX, enemyY, enemyZ = enemy.position()

                    if enemyX and enemyY and enemyZ then
                        local distance = AA.Distance(posX, posY, posZ, enemyX, enemyY, enemyZ)
                        enemyCount = enemyCount + 1
                        totalDistance = totalDistance + distance

                        if checkLineOfSightPriority then
                            local losBlocked = TraceLine(posX, posY, posZ + 1.7, enemyX, enemyY, enemyZ + 1.7, collisionFlags) ~= 0

                            if losBlocked then
                                losCount = losCount + 1
                            end
                        end
                    end
                end
            end
            if not skipPosition and positionFilter then
                local keepPosition = positionFilter(posX, posY, posZ, {
                    enemyCount = enemyCount,
                    losCount = losCount,
                    totalDistance = totalDistance,
                    targetGood = targetGood,
                    collisionFlags = collisionFlags,
                    playerX = playerX,
                    playerY = playerY,
                    playerZ = playerZ,
                    range = range,
                    options = options
                })

                if not keepPosition then
                    skipPosition = true
                end
            end

            if not skipPosition then
                local averageRange = (enemyCount > 0) and (totalDistance / enemyCount) or 0

                table.insert(validPositions, {
                    avgRange = averageRange,
                    losCount = losCount,
                    targetGood = targetGood,
                    pos = { posX, posY, posZ }
                })
            end
        end
    end

    if #validPositions > 0 then
        table.sort(validPositions, function(a, b)
            -- If target priority is enabled, prioritize positions with target in range AND LOS
            if targetPrio then
                if a.targetGood ~= b.targetGood then
                    return a.targetGood
                end
                -- If both have good target positioning or both don't, continue with normal sorting
            end

            -- Default sorting: prioritize enemy LOS blocks, then distance
            return (a.losCount > b.losCount) or
                    ((a.losCount == b.losCount) and (a.avgRange > b.avgRange))
        end)

        local x, y, z = unpack(validPositions[1].pos)
        return x, y, z
    end
end

local function findCenter()
    local centerX, centerY, centerZ = 0, 0, 0
    local count = 0

    AA.fgroup.loop(function(friend)
        local fx, fy, fz = friend.position()
        centerX = centerX + fx
        centerY = centerY + fy
        centerZ = centerZ + fz
        count = count + 1
    end)

    AA.enemies.loop(function(enemy)
        if AA.pve and not enemy.combat then
            return
        end

        local ex, ey, ez = enemy.position()
        centerX = centerX + ex
        centerY = centerY + ey
        centerZ = centerZ + ez
        count = count + 1
    end)

    if count == 0 then
        local px, py, pz = player.position()
        return px, py, pz
    end

    centerX = centerX / count
    centerY = centerY / count
    centerZ = centerZ / count

    local groundX, groundY, groundZ = AA.GroundZ(centerX, centerY, centerZ)
    return groundX, groundY, groundZ + 0.2
end
local findCenterCache = AA.cch:new(10, findCenter)
AA.ArenaCenter = findCenterCache
AA.FindCenter = findCenterCache
