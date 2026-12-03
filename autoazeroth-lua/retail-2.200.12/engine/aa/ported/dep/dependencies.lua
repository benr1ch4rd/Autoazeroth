-- PORTED TO AA -- aa/ported/dep/dependencies.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/dependencies.lua.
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

local setmetatable = setmetatable
local ipairs = ipairs
local pairs = pairs
local type = type
local select = select

local tinsert = table.insert
local tremove = tremove

local getfenv = getfenv
local UnitGUID = UnitGUID
local IsInRaid = IsInRaid
local IsInInstance = IsInInstance
local GetNumGroupMembers = GetNumGroupMembers
local GetSpellCharges = GetSpellCharges
local GetSpellCount = GetSpellCount
local IsPlayerSpell = IsPlayerSpell
local IsSpellKnown = IsSpellKnown
local IsSpellKnownOrOverridesKnown = IsSpellKnownOrOverridesKnown
local UnitInRaid = UnitInRaid
local UnitInParty = UnitInParty
local Missiles = Missiles
local GetAuraDataByIndex = AA.protected.GetAuraDataByIndex
local GetBuffDataByIndex = AA.protected.GetBuffDataByIndex
local GetDebuffDataByIndex = AA.protected.GetDebuffDataByIndex
local UnitAura = AA.protected.UnitAura
local UnitBuff = AA.protected.UnitBuff
local UnitDebuff = AA.protected.UnitDebuff
local UnpackAuraData = AuraUtil.UnpackAuraData

local NATIVE, _ENV = (unlocker and unlocker.NativeEnv) or getfenv(1), getfenv(1);

AA.dep = AA.dep or {}

AA.internal = {};
AA.internal.loaded = {};

AA.cache = {};
AA.cacheLiteral = {};

if not AA.retail then
    local defaultGlobalReturnValues = { UnitSpellHaste = 0 }
    for funcName, defaultValue in pairs(defaultGlobalReturnValues) do
        NATIVE[funcName] = NATIVE[funcName] or function()
            return defaultValue
        end
    end

    local specializationCompat = {
        MAX_TALENT_TIERS = 7,
        NUM_TALENT_COLUMNS = 4
    }

    local warriorClass = { ID = 1, displayName = "Warrior", name = "WARRIOR", Arms = 71, Fury = 72, Prot = 73, specs = { 71, 72, 73 } }
    local paladinClass = { ID = 2, displayName = "Paladin", name = "PALADIN", Holy = 65, Prot = 66, Ret = 70, specs = { 65, 66, 70 } }
    local hunterClass = { ID = 3, displayName = "Hunter", name = "HUNTER", BM = 253, MM = 254, SV = 255, specs = { 253, 254, 255 } }
    local rogueClass = { ID = 4, displayName = "Rogue", name = "ROGUE", Assasin = 259, Combat = 260, Sub = 261, specs = { 259, 260, 261 } }
    local priestClass = { ID = 5, displayName = "Priest", name = "PRIEST", Disc = 256, Holy = 257, Shadow = 258, specs = { 256, 257, 258 } }
    local deathKnightClass = { ID = 6, displayName = "Death knight", name = "DEATHKNIGHT", Blood = 250, Frost = 251, Unholy = 252, specs = { 250, 251, 252 } }
    local shamanClass = { ID = 7, displayName = "Shaman", name = "SHAMAN", Ele = 262, Enh = 263, Resto = 264, specs = { 262, 263, 264 } }
    local mageClass = { ID = 8, displayName = "Mage", name = "MAGE", Arcane = 62, Fire = 63, Frost = 64, specs = { 62, 63, 64 } }
    local warlockClass = { ID = 9, displayName = "Warlock", name = "WARLOCK", Affl = 265, Demo = 266, Destro = 267, specs = { 265, 266, 267 } }
    local monkSpecs = AA.retail and { 268, 269, 270 } or { 268, 270, 269 }
    local monkClass = { ID = 10, displayName = "Monk", name = "MONK", BRM = 268, WW = 269, MW = 270, specs = monkSpecs }
    local druidClass = { ID = 11, displayName = "Druid", name = "DRUID", Balance = 102, Feral = 103, Guardian = 104, Resto = 105, specs = { 102, 103, 104, 105 } }
    local demonHunterClass = { ID = 12, displayName = "Demon hunter", name = "DEMONHUNTER", Havoc = 577, Veng = 581, Devourer = 1480, specs = { 577, 581, 1480 } }

    local classesByID = {
        warriorClass,
        paladinClass,
        hunterClass,
        rogueClass,
        priestClass,
        deathKnightClass,
        shamanClass,
        mageClass,
        warlockClass,
        monkClass,
        druidClass,
        demonHunterClass
    }

    local statIDs = { Strength = 1, Agility = 2, Stamina = 3, Intellect = 4, Spirit = 5 }

    local roles = { Damager = "DAMAGER", Tank = "TANK", Healer = "HEALER" }

    local specsByClassName = {
        [warriorClass.name] = warriorClass.specs,
        [paladinClass.name] = paladinClass.specs,
        [hunterClass.name] = hunterClass.specs,
        [rogueClass.name] = rogueClass.specs,
        [priestClass.name] = priestClass.specs,
        [deathKnightClass.name] = deathKnightClass.specs,
        [shamanClass.name] = shamanClass.specs,
        [mageClass.name] = mageClass.specs,
        [warlockClass.name] = warlockClass.specs,
        [monkClass.name] = monkClass.specs,
        [druidClass.name] = druidClass.specs,
        [demonHunterClass.name] = demonHunterClass.specs
    }

    local classBySpecID = {}
    for _, classInfo in ipairs(classesByID) do
        for __2, specID in ipairs(classInfo.specs) do
            classBySpecID[specID] = classInfo
        end
    end

    local specInfoByID = {
        [warriorClass.Arms] = { ID = warriorClass.Arms, name = "Arms", role = roles.Damager, primaryStat = statIDs.Strength },
        [warriorClass.Fury] = { ID = warriorClass.Fury, name = "Fury", role = roles.Damager, primaryStat = statIDs.Strength },
        [warriorClass.Prot] = { ID = warriorClass.Prot, name = "Protection", role = roles.Tank, primaryStat = statIDs.Strength },
        [paladinClass.Holy] = { ID = paladinClass.Holy, name = "Holy", role = roles.Healer, primaryStat = statIDs.Intellect },
        [paladinClass.Prot] = { ID = paladinClass.Prot, name = "Protection", role = roles.Tank, primaryStat = statIDs.Strength },
        [paladinClass.Ret] = { ID = paladinClass.Ret, name = "Retribution", role = roles.Damager, primaryStat = statIDs.Strength },
        [hunterClass.BM] = { ID = hunterClass.BM, name = "Beast Mastery", role = roles.Damager, primaryStat = statIDs.Agility },
        [hunterClass.MM] = { ID = hunterClass.MM, name = "Marksman", role = roles.Damager, primaryStat = statIDs.Agility },
        [hunterClass.SV] = { ID = hunterClass.SV, name = "Survival", role = roles.Damager, primaryStat = statIDs.Agility },
        [rogueClass.Assasin] = { ID = rogueClass.Assasin, name = "Assasination", role = roles.Damager, primaryStat = statIDs.Agility },
        [rogueClass.Combat] = { ID = rogueClass.Combat, name = "Combat", role = roles.Damager, primaryStat = statIDs.Agility },
        [rogueClass.Sub] = { ID = rogueClass.Sub, name = "Subtlety", role = roles.Damager, primaryStat = statIDs.Agility },
        [priestClass.Disc] = { ID = priestClass.Disc, name = "Discipline", role = roles.Healer, primaryStat = statIDs.Intellect },
        [priestClass.Holy] = { ID = priestClass.Holy, name = "Holy", role = roles.Healer, primaryStat = statIDs.Intellect },
        [priestClass.Shadow] = { ID = priestClass.Shadow, name = "Shadow", role = roles.Damager, primaryStat = statIDs.Intellect },
        [shamanClass.Ele] = { ID = shamanClass.Ele, name = "Elemental", role = roles.Damager, primaryStat = statIDs.Intellect },
        [shamanClass.Enh] = { ID = shamanClass.Enh, name = "Enhancement", role = roles.Damager, primaryStat = statIDs.Strength },
        [shamanClass.Resto] = { ID = shamanClass.Resto, name = "Restoration", role = roles.Healer, primaryStat = statIDs.Intellect },
        [mageClass.Arcane] = { ID = mageClass.Arcane, name = "Arcane", role = roles.Damager, primaryStat = statIDs.Intellect },
        [mageClass.Fire] = { ID = mageClass.Fire, name = "Fire", role = roles.Damager, primaryStat = statIDs.Intellect },
        [mageClass.Frost] = { ID = mageClass.Frost, name = "Frost", role = roles.Damager, primaryStat = statIDs.Intellect },
        [warlockClass.Affl] = { ID = warlockClass.Affl, name = "Affliction", role = roles.Damager, primaryStat = statIDs.Intellect },
        [warlockClass.Demo] = { ID = warlockClass.Demo, name = "Demonology", role = roles.Damager, primaryStat = statIDs.Intellect },
        [warlockClass.Destro] = { ID = warlockClass.Destro, name = "Destruction", role = roles.Damager, primaryStat = statIDs.Intellect },
        [druidClass.Balance] = { ID = druidClass.Balance, name = "Balance", role = roles.Damager, primaryStat = statIDs.Intellect },
        [druidClass.Feral] = { ID = druidClass.Feral, name = "Feral", role = roles.Damager, primaryStat = statIDs.Strength },
        [druidClass.Guardian] = { ID = druidClass.Guardian, name = "Guardian", role = roles.Tank, primaryStat = statIDs.Strength },
        [druidClass.Resto] = { ID = druidClass.Resto, name = "Restoration", role = roles.Healer, primaryStat = statIDs.Intellect },
        [deathKnightClass.Frost] = { ID = deathKnightClass.Frost, name = "Frost", role = roles.Damager, primaryStat = statIDs.Strength },
        [deathKnightClass.Blood] = { ID = deathKnightClass.Blood, name = "Blood", role = roles.Tank, primaryStat = statIDs.Strength },
        [deathKnightClass.Unholy] = { ID = deathKnightClass.Unholy, name = "Unholy", role = roles.Damager, primaryStat = statIDs.Strength },
        [demonHunterClass.Havoc] = { ID = demonHunterClass.Havoc, name = "Havoc", role = roles.Damager, primaryStat = statIDs.Intellect },
        [demonHunterClass.Veng] = { ID = demonHunterClass.Veng, name = "Vengeance", role = roles.Tank, primaryStat = statIDs.Intellect },
        [demonHunterClass.Devourer] = { ID = demonHunterClass.Devourer, name = "Devourer", role = roles.Damager, primaryStat = statIDs.Intellect },
        [monkClass.BRM] = { ID = monkClass.BRM, name = "Brewmaster", role = roles.Tank, primaryStat = statIDs.Agility },
        [monkClass.MW] = { ID = monkClass.MW, name = "Mistweaver", role = roles.Healer, primaryStat = statIDs.Intellect },
        [monkClass.WW] = { ID = monkClass.WW, name = "Windwalker", role = roles.Damager, primaryStat = statIDs.Agility }
    }

    local roleBySpecID = {}
    for specId, specInfo in pairs(specInfoByID) do
        roleBySpecID[specId] = specInfo.role
    end

    specializationCompat.GetClassInfo = function(classId)
        local classInfo = classesByID[classId]
        if classInfo == nil then
            return nil
        end
        return classInfo.displayName, classInfo.name, classInfo.ID
    end

    specializationCompat.GetNumSpecializationsForClassID = function(classId)
        -- Class ids are SPARSE (Classic: 1-5, 7-9, 11 -- Druid is 11), so a
        -- bound of GetNumClasses() turned Druid away. Ask the table itself.
        local classInfo = classId and classesByID[classId]
        if not classInfo then
            return nil
        end
        local specList = specsByClassName[classInfo.name]
        return #specList
    end

    specializationCompat.GetInspectSpecialization = function(unit)
        return nil
    end

    specializationCompat.GetActiveSpecGroup = function()
        return 1
    end

    local druidFeralTabIndex = 2
    local druidFeralTalentIndexA = 3
    local druidFeralTalentIndexB = 5
    local druidGuardianSpecIndex = 3
    local druidRestorationSpecIndex = 4

    specializationCompat.GetSpecialization = function(useInspect, isPet, specGroupIndex)
        if useInspect or isPet then
            return nil
        end

        if UnitLevel("player") < 10 then
            return 5
        end

        -- GetPrimaryTalentTree IS NIL ON THIS CLIENT.
        --
        -- MEASURED 2026-09-21 on classic_beta 1.60.1.69913: this threw
        -- "attempt to call a nil value" 7,900 times in one session, once per
        -- engine tick from tick.lua:585, because this compat shim assumes the
        -- vanilla talent API and 1.60 does not have it. The whole function is a
        -- spec resolver, and 1.60 has no specialisations at all -- so the right
        -- answer here is not to find another API, it is to say "no spec".
        --
        -- 5 is what the level<10 branch above already returns for "no spec
        -- yet", so it is the established value for this in this file, and the
        -- classic rotations bind spec = 5 to match.
        if type(GetPrimaryTalentTree) ~= "function" then return 5 end

        local bestTab = GetPrimaryTalentTree()
        local playerClassId = select(3, UnitClass("player"))

        if playerClassId == druidClass.ID and GetTalentInfo then
            local talent1Rank = select(5, GetTalentInfo(druidFeralTabIndex, druidFeralTalentIndexA))
            local talent2Rank = select(5, GetTalentInfo(druidFeralTabIndex, druidFeralTalentIndexB))

            if talent1Rank == 5 and talent2Rank == 5 then
                return druidGuardianSpecIndex
            end

            if bestTab == druidGuardianSpecIndex then
                return druidRestorationSpecIndex
            else
                return bestTab
            end
        end

        return bestTab or 1
    end

    specializationCompat.GetSpecializationInfo = function(specIndex, isInspect, isPet, sex, unitId)
        if isInspect or isPet then
            return nil
        end

        local className, classNameInternal = UnitClass("player")
        local specId = specsByClassName[classNameInternal][specIndex]
        if not specId then
            return nil
        end

        local specInfo = specInfoByID[specId]
        return specInfo.ID, specInfo.name, "", "", specInfo.role, specInfo.primaryStat
    end

    specializationCompat.GetSpecializationInfoForClassID = function(classId, specIndex)
        local classInfo = classesByID[classId]
        if not classInfo then
            return nil
        end

        local specId = specsByClassName[classInfo.name][specIndex]
        local specInfo = specInfoByID[specId]
        if not specInfo then
            return nil
        end

        local isCurrentClass = classId == select(3, UnitClass("player"))
        return specInfo.ID, specInfo.name, "", "", specInfo.role, false, isCurrentClass
    end

    specializationCompat.GetSpecializationInfoByID = function(specId)
        local specInfo = specInfoByID[specId]
        if not specInfo then
            return nil
        end

        local classInfo = classBySpecID[specId]
        return specInfo.ID, specInfo.name, "", "", specInfo.role, classInfo.name, classInfo.displayName
    end
    AA.dep.GetSpecializationInfoByID = specializationCompat.GetSpecializationInfoByID

    specializationCompat.GetSpecializationRoleByID = function(specId)
        return roleBySpecID[specId]
    end

    specializationCompat.GetSpecializationRole = function(specIndex, isInspect, isPet)
        if isInspect or isPet then
            return nil
        end
        local className, classNameInternal = UnitClass("player")
        local specId = specsByClassName[classNameInternal][specIndex]
        return roleBySpecID[specId]
    end

    specializationCompat.GetNumClasses = function()
        return #classesByID
    end

    NATIVE.MAX_TALENT_TIERS = NATIVE.MAX_TALENT_TIERS or specializationCompat.MAX_TALENT_TIERS
    NATIVE.NUM_TALENT_COLUMNS = NATIVE.NUM_TALENT_COLUMNS or specializationCompat.NUM_TALENT_COLUMNS
    NATIVE.GetNumClasses = NATIVE.GetNumClasses or specializationCompat.GetNumClasses
    NATIVE.GetClassInfo = NATIVE.GetClassInfo or specializationCompat.GetClassInfo
    NATIVE.GetNumSpecializationsForClassID = NATIVE.GetNumSpecializationsForClassID or specializationCompat.GetNumSpecializationsForClassID
    NATIVE.GetActiveSpecGroup = NATIVE.GetActiveSpecGroup or specializationCompat.GetActiveSpecGroup
    NATIVE.GetSpecialization = NATIVE.GetSpecialization or specializationCompat.GetSpecialization
    NATIVE.GetSpecializationInfo = NATIVE.GetSpecializationInfo or specializationCompat.GetSpecializationInfo
    NATIVE.GetSpecializationInfoForClassID = NATIVE.GetSpecializationInfoForClassID or specializationCompat.GetSpecializationInfoForClassID
    NATIVE.GetSpecializationInfoByID = NATIVE.GetSpecializationInfoByID or specializationCompat.GetSpecializationInfoByID
    NATIVE.GetSpecializationRole = NATIVE.GetSpecializationRole or specializationCompat.GetSpecializationRole
    NATIVE.GetSpecializationRoleByID = NATIVE.GetSpecializationRoleByID or specializationCompat.GetSpecializationRoleByID
end

AA.auraRemains = function(auraData, now)
    if not auraData then
        return 0
    end
    local exp = auraData[6]
    if exp == 0 then
        return math.huge
    end
    if not exp or exp < 0 then
        return 0
    end
    local time = now or AA.time
    local rem = exp - time
    return rem > 0 and rem or 0
end

AA.auraUptime = function(auraData, now)
    if not auraData then
        return 0
    end
    local dur = auraData[5]
    local exp = auraData[6]
    if dur == 0 and exp == 0 then
        return math.huge
    end
    local rem = AA.auraRemains(auraData, now)
    if dur and dur > 0 then
        local up = dur - rem
        return (up > 0) and up or 0
    end
    if exp and exp > 0 then
        local time = now or AA.time
        local start = exp - (dur or 0)
        local up = time - start
        return (up > 0) and up or 0
    end
    return 0
end

local loadUnits = AA['loadUnits'];
local v21 = {};
AA['calls'] = v21;
local function cacheReturn(key, lowerKey, defaultIndex, func, returnType, ...)
    if (type(returnType) == "function") then
        local _, indexOverride = returnType(lowerKey)
        local funcToCall = ((type(func) == "string") and _ENV[func]) or func
        local idx = indexOverride or defaultIndex
        local res = select(idx, funcToCall(...))
        local result = (res ~= nil) and res or false

        AA[key] = result
        AA['cacheLiteral'][key] = result
        return result

    elseif (type(returnType) == "number") then
        local funcToCall = ((type(func) == "string") and _ENV[func]) or func
        local res = select(returnType, funcToCall(...))
        local result = (res ~= nil) and res or false

        AA[key] = result
        AA['cacheLiteral'][key] = result
        return result

    elseif (returnType == "single") then
        local funcToCall = ((type(func) == "string") and _ENV[func]) or func
        local result = funcToCall(...) or false

        AA[key] = result
        AA['cacheLiteral'][key] = result
        return result

    else
        local funcToCall = ((type(func) == "string") and _ENV[func]) or func
        local res = select(defaultIndex, funcToCall(...))
        local result = (res ~= nil) and res or false

        if (defaultIndex == 1) then
            AA[key] = result
            AA['cacheLiteral'][key] = result
        else
            AA[key .. defaultIndex] = result
            AA['cacheLiteral'][key .. defaultIndex] = result
        end

        return result
    end
end
AA.cacheReturn = cacheReturn

local v24 = { SpellQueued = true, paused = true, burst = true, releaseMovementTime = true, ttd_enabled = true, releaseFacingTime = true, enabled = true, sortPointer = true, premium = true, debugSmartAoE = true };

local keyHandlers = {}

keyHandlers.spelllimiter = function(engineMT, key, lowerKey, v163)
    if not AA.internal.spellLimiter then
        AA.internal.spellLimiter = 0
    end
    return AA.internal.spellLimiter
end

keyHandlers.preparation = function(engineMT, key, lowerKey, v163)
    if not AA.player.combat and AA.arena then
        if AA.player.buff(AA.id.spell.ARENA_PREPARATION) then
            return true
        end
        if AA.player.buff(AA.id.spell.PREPARATION) then
            return true
        end
        return false
    end
    if engineMT.prepRemains > 0 then
        return true
    end
    return false
end

local function prepRemainsTimer()
    if AA.player.combat then
        return 0
    end

    local timerValue
    if TimerTracker and TimerTracker.timerList then
        for _, timer in ipairs(TimerTracker.timerList) do
            if not timer.isFree and timer.time then
                timerValue = timer.time
                break
            end
        end
    end
    if not timerValue and DBT_Bar_1 and DBT_Bar_1.obj and DBT_Bar_1.obj.timer then
        timerValue = DBT_Bar_1.obj.timer
    end
    return timerValue or 0
end
keyHandlers.prepremains = function(engineMT, key, lowerKey, v163)
    return prepRemainsTimer()
end

keyHandlers.zoneid = function(engineMT, key, lowerKey, v163)
    return C_Map.GetBestMapForUnit("player")
end

local function isArenaHelper(engineMT)
    return engineMT.instanceType2 == "arena"
end
keyHandlers.arena = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, isArenaHelper, "single", engineMT)
end

local function isBgHelper(engineMT)
    return engineMT.instanceType2 == "pvp"
end
keyHandlers.bg = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, isBgHelper, "single", engineMT)
end

local function isDungeonHelper(engineMT)
    return engineMT.instanceType2 == "party"
end
keyHandlers.dungeon = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, isDungeonHelper, "single", engineMT)
end

local function isRaidHelper(engineMT)
    return engineMT.instanceType2 == "raid"
end
keyHandlers.raid = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, isRaidHelper, "single", engineMT)
end

keyHandlers.lastcast = function(engineMT, key, lowerKey, v163)
    return rawget(engineMT, "lastCast")
end

keyHandlers.instance = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, IsInInstance, 1)
end

local function instanceType2Helper2()
    return select(2, IsInInstance())
end
keyHandlers.instancetype2 = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, instanceType2Helper2, "single")
end

keyHandlers.ourhealer = function(engineMT, key, lowerKey, v163)
    engineMT[key] = engineMT.internal.healer
    return engineMT.internal.healer
end

keyHandlers.enemyhealer = function(engineMT, key, lowerKey, v163)
    engineMT[key] = engineMT.internal.enemyHealer
    return engineMT.internal.enemyHealer
end

keyHandlers.tank = function(engineMT, key, lowerKey, v163)
    engineMT[key] = engineMT.internal.tank
    return engineMT.internal.tank
end

local function bestHealingTargetHelper(engineMT)
    if not AA.lastTick then
        return AA.unitPrototype
    end
    return AA.getBestHealingTarget()
end
keyHandlers.besthealingtarget = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, bestHealingTargetHelper, "single", engineMT)
end

local function bestEnemyTargetHelper(engineMT)
    if not AA.lastTick then
        return nil
    end
    return AA.getBestEnemyTarget()
end
keyHandlers.bestenemytarget = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, bestEnemyTargetHelper, "single", engineMT)
end

local function bestEnemyMeleeTargetHelper(engineMT)
    if not AA.lastTick then
        return nil
    end
    return AA.getBestEnemyTarget({ requireMelee = true })
end
keyHandlers.bestenemymeleetarget = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, bestEnemyMeleeTargetHelper, "single", engineMT)
end

local function wwClonesHelper(engineMT)
    loadUnits("clones")
    return engineMT.internal.wwClones
end
keyHandlers.wwclones = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, wwClonesHelper, "single", engineMT)
end

local function petsHelper(engineMT)
    loadUnits("pets")
    return engineMT.internal.pets
end
keyHandlers.pets = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, petsHelper, "single", engineMT)
end

local function totemsHelper(engineMT)
    loadUnits("totems")
    return engineMT.internal.totems
end
keyHandlers.totems = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, totemsHelper, "single", engineMT)
end

local function friendlyTotemsHelper(engineMT)
    loadUnits("friendlyTotems")
    return engineMT.internal.friendlyTotems
end
keyHandlers.friendlytotems = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, friendlyTotemsHelper, "single", engineMT)
end

local function enemyPetsHelper(engineMT)
    loadUnits("enemyPets")
    return engineMT.internal.enemyPets
end
keyHandlers.enemypets = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, enemyPetsHelper, "single", engineMT)
end

local function unitsHelper(engineMT)
    loadUnits("units")
    return engineMT.internal.units
end
keyHandlers.units = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, unitsHelper, "single", engineMT)
end

local function deadHelper(engineMT)
    loadUnits("dead")
    return engineMT.internal.dead
end
keyHandlers.dead = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, deadHelper, "single", engineMT)
end

local function playersHelper(engineMT)
    loadUnits("players")
    return engineMT.internal.players
end
keyHandlers.players = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, playersHelper, "single", engineMT)
end

local function friendlyPetsHelper(engineMT)
    loadUnits("friendlyPets")
    return engineMT.internal.friendlyPets
end
keyHandlers.friendlypets = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, friendlyPetsHelper, "single", engineMT)
end

local function triggersHelper(engineMT)
    loadUnits("areaTriggers")
    return engineMT.internal.areaTriggers
end
keyHandlers.triggers = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, triggersHelper, "single", engineMT)
end

local function enemiesHelper(engineMT)
    loadUnits("enemies")
    return engineMT.internal.enemies
end
keyHandlers.enemies = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, enemiesHelper, "single", engineMT)
end

local function allEnemiesHelper(engineMT)
    loadUnits("allEnemies")
    return engineMT.internal.allEnemies
end
keyHandlers.allenemies = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, allEnemiesHelper, "single", engineMT)
end

-- enemies40 (enemies within 40y)
local function enemies40Helper(engineMT)
    loadUnits("enemies")

    local within = {}
    for i = 1, #engineMT.internal.enemies do
        local unit = engineMT.internal.enemies[i]
        if unit and unit.dist and unit.dist <= 40 then
            within[#within + 1] = unit
        end
    end

    return AA.immerseOL(within)
end
keyHandlers.enemies40 = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, enemies40Helper, "single", engineMT)
end

-- enemiesMelee (enemies in melee range)
local function enemiesMeleeHelper(engineMT)
    loadUnits("enemies")

    local within = {}
    for i = 1, #engineMT.internal.enemies do
        local unit = engineMT.internal.enemies[i]
        if unit and unit.meleeRange then
            within[#within + 1] = unit
        end
    end

    return AA.immerseOL(within)
end
keyHandlers.enemiesmelee = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, enemiesMeleeHelper, "single", engineMT)
end

-- enemiespluspets (helper above handler)
local function enemiesPlusPetsHelper(engineMT)
    loadUnits("enemies")
    loadUnits("enemyPets")

    local combined = {}
    local addedGuids = {}

    for i = 1, #engineMT.internal.enemies do
        local unit = engineMT.internal.enemies[i]
        if unit then
            combined[#combined + 1] = unit
            addedGuids[unit.guid] = true
        end
    end

    for i = 1, #engineMT.internal.enemyPets do
        local unit = engineMT.internal.enemyPets[i]
        if unit and not addedGuids[unit.guid] then
            combined[#combined + 1] = unit
        end
    end

    return AA.immerseOL(combined)
end
keyHandlers.enemiespluspets = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, enemiesPlusPetsHelper, "single", engineMT)
end

local function friendsHelper(engineMT)
    loadUnits("friends")
    return engineMT.internal.friends
end
keyHandlers.friends = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, friendsHelper, "single", engineMT)
end

local function dynamicObjectsHelper(engineMT)
    if AA.retail then
        local list = engineMT.internal.dynamicObjects
        if not list then
            list = AA.immerseOL({})
            engineMT.internal.dynamicObjects = list
        end
        return list
    end

    loadUnits("dynamicObjects")
    return engineMT.internal.dynamicObjects
end
keyHandlers.dynamicobjects = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, dynamicObjectsHelper, "single", engineMT)
end

local function objectsHelper(engineMT)
    loadUnits("objects")
    return engineMT.internal.objects
end
keyHandlers.objects = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, objectsHelper, "single", engineMT)
end

-- scenario (helper above handler)
local function scenarioHelper(engineMT)
    local instanceType = engineMT.instanceType2
    if instanceType == AA.id.instance.PVP or instanceType == AA.id.instance.ARENA then
        return "pvp"
    end

    if instanceType == "none" then
        if engineMT.target.exists then
            local targetID = engineMT.target.id
            if targetID == 243207 or targetID == 243214 then
                return "pvp"
            end
        end

        local foundPlayer = engineMT.enemies.find(function(enemy)
            return enemy.player
        end)

        return foundPlayer and "pvp" or "pve"
    end

    return "pve"
end
keyHandlers.scenario = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, scenarioHelper, "single", engineMT)
end

local function isPvpHelper(engineMT)
    return engineMT.scenario == "pvp"
end
keyHandlers.pvp = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, isPvpHelper, "single", engineMT)
end

local function isPveHelper(engineMT)
    return engineMT.scenario == "pve"
end
keyHandlers.pve = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, isPveHelper, "single", engineMT)
end

-- instancedifficulty (helper above handler)
local function instanceDifficultyHelper()
    local _, __2, difficultyID = GetInstanceInfo()
    return difficultyID
end
keyHandlers.instancedifficulty = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, instanceDifficultyHelper, "single")
end

-- mythicplus (helper above handler)
local function isMythicPlusHelper(engineMT)
    return engineMT.instanceDifficulty == 8
end
keyHandlers.mythicplus = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, isMythicPlusHelper, "single", engineMT)
end

keyHandlers.mouseover = function(engineMT, key, lowerKey, v163)
    engineMT[key] = engineMT.internal.mouseover
    return engineMT.internal.mouseover
end

keyHandlers.player = function(engineMT, key, lowerKey, v163)
    engineMT[key] = engineMT.internal.player
    return engineMT.internal.player
end

keyHandlers.pet = function(engineMT, key, lowerKey, v163)
    engineMT[key] = engineMT.internal.pet
    return engineMT.internal.pet
end

keyHandlers.target = function(engineMT, key, lowerKey, v163)
    engineMT[key] = engineMT.internal.target
    return engineMT.internal.target
end

keyHandlers.focus = function(engineMT, key, lowerKey, v163)
    engineMT[key] = engineMT.internal.focus
    return engineMT.internal.focus
end

local function groupHelper(engineMT)
    return engineMT.internal.group or {}
end
keyHandlers.group = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, groupHelper, "single", engineMT)
end

local function fullGroupHelper(engineMT)
    return engineMT.internal.fullGroup
end
keyHandlers.fullgroup = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, fullGroupHelper, "single", engineMT)
end

local function normalizeMissileUnit(unit)
    if not unit then
        return AA.unitPrototype
    end

    return AA.createObject(unit)
end

local function normalizeMissileEntry(missile)
    if missile.source ~= nil then
        missile.source = normalizeMissileUnit(missile.source)
    end

    if missile.target ~= nil then
        missile.target = normalizeMissileUnit(missile.target)
    end

    return missile
end
keyHandlers.missiles = function(engineMT, key, lowerKey, v163)
    local missiles = {}

    if Missiles then
        for _, missile in ipairs(Missiles()) do
            missiles[#missiles + 1] = normalizeMissileEntry(missile)
        end
    end

    return AA.immerseOL(missiles)
end

local function groupTypeHelper(engineMT)
    if engineMT.arena then
        return "party"
    elseif engineMT.bg then
        return "raid"
    elseif UnitInRaid("player") then
        return "raid"
    elseif UnitInParty("player") then
        return "party"
    elseif GetNumGroupMembers() > 5 then
        return "raid"
    end
    return "party"
end
keyHandlers.ingroup = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, groupTypeHelper, "single", engineMT)
end

local function instanceType2Helper()
    return select(2, IsInInstance())
end
keyHandlers.instancetype = function(engineMT, key, lowerKey, v163)
    return cacheReturn(key, lowerKey, v163, instanceType2Helper, "single")
end

keyHandlers.enemiesaround = function(engineMT, key, lowerKey, v163)
    return engineMT.internal.enemiesAroundPoint
end

keyHandlers.prep = keyHandlers.preparation
keyHandlers.preptimeleft = keyHandlers.prepremains
keyHandlers.gatetimer = keyHandlers.prepremains
keyHandlers.arenastarttimer = keyHandlers.prepremains
keyHandlers.pulltimer = keyHandlers.prepremains
keyHandlers.pulltime = keyHandlers.prepremains
keyHandlers.isininstance = keyHandlers.instance
keyHandlers.friendlyhealer = keyHandlers.ourhealer
keyHandlers.healer = keyHandlers.ourhealer
keyHandlers.bht = keyHandlers.besthealingtarget
keyHandlers.bet = keyHandlers.bestenemytarget
keyHandlers.bemt = keyHandlers.bestenemymeleetarget
keyHandlers.theirhealer = keyHandlers.enemyhealer
keyHandlers.areatriggers = keyHandlers.triggers
keyHandlers.dobjects = keyHandlers.dynamicobjects
keyHandlers.fgroup = keyHandlers.fullgroup
keyHandlers.grouptype = keyHandlers.ingroup
keyHandlers.enemiesaroundpoint = keyHandlers.enemiesaround
keyHandlers.enemiesaroundposition = keyHandlers.enemiesaround
keyHandlers.battleground = keyHandlers.bg
keyHandlers.battlegrounds = keyHandlers.bg

for i = 1, 5 do
    keyHandlers["arena" .. i] = function(engineMT, key, lowerKey, v163)
        engineMT[key] = engineMT.internal[lowerKey]
        return engineMT.internal[lowerKey]
    end
end
for i = 1, 4 do
    keyHandlers["party" .. i] = function(engineMT, key, lowerKey, v163)
        engineMT[key] = engineMT.internal[lowerKey]
        return engineMT.internal[lowerKey]
    end
    keyHandlers["boss" .. i] = function(engineMT, key, lowerKey, v163)
        engineMT[key] = engineMT.internal[lowerKey]
        return engineMT.internal[lowerKey]
    end
end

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

local engineAttributeCallbacks = {}
AA.AddAttribute = function(name, func)
    local isCallable = type(func) == "function" or (type(func) == "table" and getmetatable(func) and getmetatable(func).__call)
    if type(name) ~= "string" or not isCallable then
        AA.printDev("Invalid parameters for AddAttribute: expected a string and a callable (function or table with __call)")
        return
    end

    local wrappedFunc = function(engineMT)
        local function compute()
            return func(engineMT)
        end
        return cacheReturn(name, getLower(name), 1, compute, "single")
    end

    engineAttributeCallbacks[getLower(name)] = wrappedFunc
end

local engineMetaTable = { __index = function(engineMT, key)
    if ((key ~= "loadUnits") and not loadUnits) then
        loadUnits = engineMT['loadUnits'];
    end
    if not key then
        return ;
    end
    if v24[key] then
        return ;
    end
    local v163 = 1;
    local lowerKey = getLower(key);

    local handler = keyHandlers[lowerKey]
    if handler then
        return handler(engineMT, key, lowerKey, v163)
    end

    local attrCallback = engineAttributeCallbacks[lowerKey]
    if attrCallback then
        return attrCallback(engineMT)
    end

    return nil
end };

setmetatable(AA, engineMetaTable);
AA['enabledCallbacks'] = {};
AA['updateCallbacks'] = {};
AA['callbackStacks'] = {};

AA.addUpdateCallback = function(callback, isEnabledCallbackOrOptions)
    local isEnabledCallback = false
    local interval

    if type(isEnabledCallbackOrOptions) == "boolean" then
        isEnabledCallback = isEnabledCallbackOrOptions
    elseif type(isEnabledCallbackOrOptions) == "table" then
        isEnabledCallback = isEnabledCallbackOrOptions.enabled
        interval = isEnabledCallbackOrOptions.interval
    end

    local debugStack = debugstack(2, 1, 0)

    local actualCallback = callback
    if interval then
        local lastRun = 0
        actualCallback = function(...)
            local now = AA.time
            if (now - lastRun) >= interval then
                lastRun = now
                return callback(...)
            end
        end
    end

    AA.callbackStacks = AA.callbackStacks or {}
    AA.callbackStacks[actualCallback] = debugStack

    if isEnabledCallback then
        tinsert(AA.enabledCallbacks, actualCallback)
    else
        tinsert(AA.updateCallbacks, actualCallback)
    end

    return {
        cancel = function()
            if isEnabledCallback then
                for i = 1, #AA.enabledCallbacks do
                    if AA.enabledCallbacks[i] == actualCallback then
                        tremove(AA.enabledCallbacks, i)
                        AA.callbackStacks[actualCallback] = nil
                        break
                    end
                end
            else
                for i = 1, #AA.updateCallbacks do
                    if AA.updateCallbacks[i] == actualCallback then
                        tremove(AA.updateCallbacks, i)
                        AA.callbackStacks[actualCallback] = nil
                        break
                    end
                end
            end
        end
    }
end;

AA['onTick'] = AA['addUpdateCallback'];
AA['ontick'] = AA['onTick'];
AA['actualUpdateCallbacks'] = {};
AA['actualEnabledUpdateCallbacks'] = {};

AA.addActualUpdateCallback = function(v167, v168)
    if v168 then
        tinsert(AA.actualEnabledUpdateCallbacks, v167);
    else
        tinsert(AA.actualUpdateCallbacks, v167);
    end
end;

AA['onUpdate'] = AA['addActualUpdateCallback'];
AA['onupdate'] = AA['onUpdate'];

local v42 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
local v43 = "abcdefghijklmnopqrstuvwxyz";
local v44 = "0123456789";
local v45 = v42 .. v43 .. v44;
local v46 = v42 .. v43;
local sub = string['sub'];
local random = math['random'];
AA.randomVariable = function(v204)
    local v205;
    local v206;
v205 = "";
            v206 = random(#v46);
            
v205 = v205 .. sub(v46, v206, v206);
            for v508 = 1, v204 - 1 do
v206 = random(#v45);
                        v205 = v205 .. sub(v45, v206, v206);

            end
            
return v205

end;

if not AA['immerseOL'] then
    AA.immerseOL = function()
    end;
end

local function v58(v220, v221, v222)
    local v223;
    local v224;
    local v225;
v223 = type(v220);
            v224 = type(v221);
            
if (v223 ~= v224) then
                return false;
            end
            if ((v223 ~= "table") and (v224 ~= "table")) then
                return v220 == v221;
            end
            
v225 = getmetatable(v220);
            if (not v222 and v225 and v225['__eq']) then
                return v220 == v221;
            end
            
for v518, v519 in pairs(v220) do
                local v520 = v221[v518]
                        if ((v520 == nil) or not v58(v519, v520)) then
                            return false;
                        end

            end
            for v521, v522 in pairs(v221) do
                local v523 = v220[v521]
                        if ((v523 == nil) or not v58(v523, v522)) then
                            return false;
                        end

            end
            
return true

end
AA['deepCompare'] = v58;
AA['latency'] = select(4, GetNetStats()) / 1000;
AA['tickRate'] = (1) / GetFramerate();
AA['buffer'] = AA['latency'] + AA['tickRate'];

-- classic: 0x100000 (M2 hit test) crashed the client; terrain + WMO only (0x111). Retail unchanged.
local aaIsRetail = true
do
    local okF, r = pcall(function() return AA.Flavour and AA.Flavour:IsRetail() end)
    if okF and AA.Flavour then aaIsRetail = r and true or false end
end
if aaIsRetail then
    AA.losFlags = bit.bor(0x1, 0x10, 0x100, 0x100000)
    AA.collisionFlags = bit.bor(0x1, 0x10, 0x100, 0x100000)
else
    AA.losFlags = 0x111
    AA.collisionFlags = 0x111
end

local regionMap = {
    [1] = "US",
    [2] = "KR",
    [3] = "EU",
    [4] = "TW",
    [5] = "CN"
}

AA.region = regionMap[GetCurrentRegion()] or "UNK"

AA['timeCache'] = {};
AA.PathTypes = {
    PATHFIND_BLANK = 0,
    PATHFIND_NORMAL = 1,
    PATHFIND_SHORTCUT = 2,
    PATHFIND_INCOMPLETE = 4,
    PATHFIND_NOPATH = 8,
    PATHFIND_NOT_USING_PATH = 16,
    PATHFIND_SHORT = 32,
};
AA.PathTypeNames = {
    [0] = "BLANK",
    [1] = "NORMAL",
    [2] = "SHORTCUT",
    [4] = "INCOMPLETE",
    [8] = "NOPATH",
    [16] = "NOT_USING_PATH",
    [32] = "SHORT",
};
table.pack = function(...)
    return { n = select("#", ...), ... };
end;
function show(...)
    local v226;
    local v227;
v226 = "";
            v227 = table.pack(...);
            
return v227['n']

end
local v69 = function(v228)
    return (v228 and 1) or 0;
end;
AA['bin'] = v69;
AA['WARRIOR'] = {};
AA['PALADIN'] = {};
AA['HUNTER'] = {};
AA['ROGUE'] = {};
AA['PRIEST'] = {};
AA['DEATHKNIGHT'] = {};
AA['SHAMAN'] = {};
AA['MAGE'] = {};
AA['WARLOCK'] = {};
AA['MONK'] = {};
AA['DRUID'] = {};
AA['DEMONHUNTER'] = {};
AA['EVOKER'] = {};
local v84 = function()
    if not AA['noRotationPrint'] then
AA.print("No rotation loaded!", true);
                AA['noRotationPrint'] = true;

    end
end;
local v85, v86 = UnitClass("player");
AA['classRoutines'] = {};
AA['Actors'] = { WARRIOR = {}, PALADIN = {}, HUNTER = {}, ROGUE = {}, PRIEST = {}, DEATHKNIGHT = {}, SHAMAN = {}, MAGE = {}, WARLOCK = {}, MONK = {}, DRUID = {}, DEMONHUNTER = {}, EVOKER = {} };
AA.addActor = function(v229, v230)
    tinsert(AA['Actors'][v230], v229);
end;
AA.addRoutine = function(v231, v232)
table.insert(AA[v232], v231);
            if (#AA[v86] > 0) then
                for v950, v951 in ipairs(AA[v86]) do
                    for v1073 = 1, 4 do
                        if (v951[v1073] and not AA['classRoutines'][v1073]) then
                            AA['classRoutines'][v1073] = v951[v1073];
                        end
                    end
                end
            end

end;
if (#AA[v86] > 0) then
    for v873, v874 in ipairs(AA[v86]) do
        for v952 = 1, 4 do
            if (v874[v952] and not AA['classRoutines'][v952]) then
                AA['classRoutines'][v952] = v874[v952];
            end
        end
    end
end

local function v103(v252, v253)
for v531 = 1, #v253 do
                v252[#v252 + 1] = v253[v531];
            end
            return v252

end
AA['tjoin'] = v103;
AA['ManualSpellObjects'] = {};
AA['ManualSpellQueues'] = {};
local function v107(v254, v255)
result = {};
            for v534 in (v254 .. v255):gmatch("(.-)" .. v255) do
                table.insert(result, v534);
            end
            
return result

end
AA['DrawCallbacks'] = {};
AA['drawCallbackStacks'] = {};
AA.Draw = function(v256)
    local v257;
    local debugStack = debugstack(2, 1, 0)
v257 = { callback = v256, enabled = true };
            v257 = setmetatable(v257, { __call = function(v535, ...)
                if v535['enabled'] then
                    v535.callback(...);
                end
            end });
            
v257.Disable = function(v536)
                v536['enabled'] = false;
            end;
            v257.Enable = function(v538)
                v538['enabled'] = true;
            end;
            
v257.Toggle = function(v540)
                v540['enabled'] = not v540['active'];
            end;
            tinsert(AA.DrawCallbacks, v257);
            AA.drawCallbackStacks[v257] = debugStack
            
return v257

end;

AA.queueSpell = function(spellID, target, delay)
    delay = delay or 3

    if spellID == 2645 and AA.player.buff(spellID) then
        for i, buff in ipairs(AA.player.buffs) do
            if buff[10] == spellID then
                -- DELIBERATE DEVIATION (2026-11-28): CancelUnitBuff is protected in
                -- combat; called bare it is ADDON_ACTION_BLOCKED. Through Unlock, and
                -- refused (never bare) when there is none.
                if not Unlock then return end
                return Unlock(CancelUnitBuff, "player", i)
            end
        end
    end

    local spellObject
    if not AA.ManualSpellObjects[spellID] then
        spellObject = AA.Spell(spellID, { ignoreFacing = true, castableInCC = true })
        AA.ManualSpellObjects[spellID] = spellObject
    else
        spellObject = AA.ManualSpellObjects[spellID]
    end

    AA.ManualSpellQueues[spellID] = {
        time = AA.time,
        expires = AA.time + delay,
        obj = spellObject,
        target = target,
    }
end

AA.textureEscape = function(texture, size, textureCoords, isItem)
    size = size or 24

    if type(texture) == "number" then
        if isItem then
            -- GetItemIcon is gone on retail (C_Item.GetItemIconByID replaced
            -- it): shared_consumables_gui threw "attempt to call a nil value"
            -- here on every retail load (2026-10-19). Prefer the C_Item form,
            -- keep the global for classic; an unresolved icon stays the id.
            local itemId = texture
            local C = C_Item
            texture = (C and C.GetItemIconByID and C.GetItemIconByID(itemId))
                or (GetItemIcon and GetItemIcon(itemId))
                or itemId
        else
            texture = AA.dep.GetSpellIcon(texture) or texture
        end
    end

    if not texture then
        return ""
    end

    return "|T" .. texture .. ":" .. size .. ":" .. size .. ":" ..
            (textureCoords or "0:0:0:0:0:0:0:0") .. "|t|r"
end

AA.itemTextureEscape = function(texture, size, textureCoords)
    return AA.textureEscape(texture, size, textureCoords, true)
end

AA.colors = {
    white = "|cFFffffff",
    black = "|cFF050505",
    red = "|cFFf74a4a",
    blue = "|cFF5bd5eb",
    orange = "|cFFf79940",
    green = "|cFF22f248",
    purple = "|cFF8426f0",
    pink = "|cFFfa43e8",
    cyan = "|cFF8be9f7",
    gray = "|cFFc2c2c2",
    yellow = "|cFFf7f25c",

    -- classes
    mage = "|cFF3FC7EB",
    druid = "|cFFFF7C0A",
    dk = "|cFFC41E3A",
    deathknight = "|cFFC41E3A",
    dh = "|cFFA330C9",
    demonhunter = "|cFFA330C9",
    hunter = "|cFFAAD372",
    paladin = "|cFFF48CBA",
    priest = "|cFFFFFFFF",
    rogue = "|cFFFFF468",
    warlock = "|cFF8788EE",
    warrior = "|cFFC69B6D",
    shaman = "|cFF0070DD",
    monk = "|cFF00FF98",
    evoker = "|cFF33937F",

    unknown = "|cFF000000",
}

AA.parseVersion = function(v304, v305)
    local v306;
    local v307;
    local v308;
v306, v307, v308 = strsplit(".", v304);
            return v306, v307, v308

end;

local function deepCopy(original, cache)
    if (type(original) ~= "table") then
        return original;
    end

    if (cache and cache[original]) then
        return cache[original];
    end

    cache = cache or {};

    local copy = setmetatable({}, getmetatable(original));

    cache[original] = copy;

    for key, value in pairs(original) do
        copy[deepCopy(key, cache)] = deepCopy(value, cache);
    end

    return copy;
end

local function deepEquals(a, b, ignoreMetatables)
    if (a == b) then
        return true;
    end

    local typeA = type(a);
    local typeB = type(b);
    if (typeA ~= typeB) then
        return false;
    end

    if (typeA ~= "table") then
        return false;
    end

    if not ignoreMetatables then
        local meta = getmetatable(a);
        if (meta and meta['__eq']) then
            return a == b;
        end
    end

    local visitedKeys = {};
    for key, valueA in pairs(a) do
        local valueB = b[key];
        if ((valueB == nil) or (deepEquals(valueA, valueB, ignoreMetatables) == false)) then
            return false;
        end
        visitedKeys[key] = true;
    end

    for key, _ in pairs(b) do
        if not visitedKeys[key] then
            return false;
        end
    end

    return true;
end

AA.Populate = function(source, ...)
    local targets = { ... };

    if AA.__unlocker == "noname" then
        tinsert(targets, getfenv(0))
    end

    for _, target in ipairs(targets) do
        if (type(target) == "table") then
            for key, value in pairs(source) do
                target[key] = value;

                if (type(value) == "table") then
                    value['parent'] = target;
                end
            end
        end
    end
end;

AA.Sync = function(source, target)
    if deepEquals(source, target) then
        return ;
    end

    if ((type(target) ~= "table") or (type(source) ~= "table")) then
        return ;
    end

    for key, value in pairs(source) do
        target[key] = value;
    end

    return true;
end;

local SetModifiedClick = AA.protected.SetModifiedClick
local SaveBindings = AA.protected.SaveBindings
local GetCurrentBindingSet = AA.protected.GetCurrentBindingSet

if (SetModifiedClick and SaveBindings and GetCurrentBindingSet) then
    local currentBindings = GetCurrentBindingSet();
    SetModifiedClick("SELFCAST", "NONE");
    SaveBindings(currentBindings);
end

if GetSpellInfo then
    AA.dep.GetSpellInfo = GetSpellInfo;
    AA.dep.GetSpellName = GetSpellInfo;
else
    AA.dep.GetSpellInfo = function(spellId)
        if not spellId then
            return nil;
        end
        local spellData = C_Spell.GetSpellInfo(spellId);
        if spellData then
            return spellData.name, nil, spellData.iconID, spellData.castTime, spellData.minRange, spellData.maxRange, spellData.spellID, spellData.originalIconID;
        end
        return nil;
    end;
    AA.dep.GetSpellName = C_Spell.GetSpellName;
end

if GetSpellCharges then
    AA['dep']['GetSpellCharges'] = GetSpellCharges;
else
    AA['dep'].GetSpellCharges = function(v902)
        local v903;
if not v902 then
                    return nil;
                end
                v903 = C_Spell.GetSpellCharges(v902);
                
if v903 then
                    return v903['currentCharges'], v903['maxCharges'], v903['cooldownStartTime'], v903['cooldownDuration'], v903['chargeModRate'];
                end

    end;
end

if GetSpellCooldown then
    AA.dep.GetSpellCooldown = GetSpellCooldown
else
    AA.dep.GetSpellCooldown = function(spellId)
        if not spellId then
            return nil
        end

        local cooldownData = C_Spell.GetSpellCooldown(spellId)
        if cooldownData then
            return cooldownData.startTime, cooldownData.duration, cooldownData.isEnabled, cooldownData.modRate
        end

        return nil
    end
end

if GetSpellDescription then
    AA['dep']['GetSpellDescription'] = GetSpellDescription;
else
    AA['dep']['GetSpellDescription'] = C_Spell['GetSpellDescription'];
end

if IsCurrentSpell then
    AA['dep']['IsCurrentSpell'] = IsCurrentSpell;
else
    AA['dep']['IsCurrentSpell'] = C_Spell['IsCurrentSpell'];
end
AA.IsCurrentSpell = AA.dep.IsCurrentSpell

if GetSpellTexture then
    AA['dep']['GetSpellIcon'] = GetSpellTexture;
else
    AA['dep']['GetSpellIcon'] = C_Spell['GetSpellTexture'];
end

if IsUsableSpell then
    AA['dep']['IsUsableSpell'] = IsUsableSpell;
else
    AA['dep']['IsUsableSpell'] = C_Spell['IsSpellUsable'];
end

if IsUsableItem then
    AA.dep.IsUsableItem = function(item)
        local usable, _ = IsUsableItem(item)
        return usable
    end
else
    AA.dep.IsUsableItem = function(item)
        local usable, _ = C_Item.IsUsableItem(item)
        return usable
    end
end

if GetSpellPowerCost then
    AA.dep.GetSpellPowerCost = function(spell)
        return GetSpellPowerCost(spell)
    end
else
    AA.dep.GetSpellPowerCost = function(spell)
        return C_Spell.GetSpellPowerCost(spell)
    end
end

AA.dep.SpellKnown = function(spell)
    -- gcd spell
    if spell == 61304 then
        return true
    end

    -- RAIN FROM ABOVE
    if spell == 206966 and AA.player.buff(206804) then
        return true
    end

    if spell == 400254 then
        -- IsSpellKnownOrOverridesKnown was deprecated in patch 11.2.0 and will be removed in the future
        -- IsSpellKnownOrOverridesKnown(400254) returns true even if you don't have the talent learnt
        -- but I don't want to break anything so we have this check
        return IsPlayerSpell(spell)
    end

    return IsSpellKnownOrOverridesKnown(spell) or IsSpellKnown(spell, true) or IsPlayerSpell(spell)
end
AA.SpellKnown = AA.dep.SpellKnown

-- === RESOLVE THE AURA API THROUGH ITS NAMESPACE ========================
--
-- The previous fix tested the BARE globals (UnitAura / GetAuraDataByIndex).
-- That still failed:
--
--     tracker-simple.lua:52 attempt to call a nil value (filter="HELPFUL") x60
--
-- MEASURED with rawget on the engine's own chunk env:
--
--     UnitAura            nil
--     GetAuraDataByIndex  nil        <- the bare name is NOT there
--     UnpackAuraData      nil        <- nor this one
--     C_UnitAuras         table      <- the NAMESPACE is
--
-- So the engine env carries C_UnitAuras and AuraUtil but not the flattened
-- names the vendored code expects. Calling the bare name resolved when the
-- bridge called it (a different env with a different __index chain) and was nil
-- from inside the engine -- which is exactly why this looked fixed when probed
-- and stayed broken in play.
--
-- These getters are resolved ONCE, per call, through the namespace first and
-- the bare global second. Nothing here assumes a flavour: a client that has the
-- old API uses it, one that has only the new namespace uses that.
-- === AURA API BY AVAILABILITY, NOT BY FLAVOUR ==========================
--
-- These three chose their branch with `if not AA.retail then`, i.e. "Classic
-- means the old UnitAura API". That is not true of Classic Beta.
--
-- MEASURED on 1.60.1.69913:
--     UnitAura / UnitBuff / UnitDebuff   ABSENT
--     C_UnitAuras.GetAuraDataByIndex     present
--     AuraUtil.UnpackAuraData            present
--
-- 1.60 is a MODERN client wearing Classic clothes: it ships the modern aura
-- API and not the old one. So the flavour test sent it down the UnitAura path
-- and every aura read threw:
--
--     tracker-simple.lua:52 attempt to call a nil value (filter="HELPFUL") x24
--                                                        (filter="HARMFUL") x30
--
-- and through getAuraCache that took out cc, immunity, scoring and AutoTarget
-- with it.
--
-- THIS WAS MASKED BEFORE. classic_beta used to report retail=true (WOW_PROJECT_ID
-- is 1 there), so it took the modern branch by accident and worked. Correcting
-- the flavour flags exposed a test that was always wrong -- it just happened to
-- be wrong in the right direction.
--
-- Testing the API is correct for EVERY flavour and needs no flavour knowledge:
-- retail and 1.60 both take the modern path because that is what they have;
-- Classic Era 1.15 takes UnitAura because that is what IT has. The test is made
-- inside the function so it sees the engine's own chunk env, where these names
-- are injected (Boot: "C_UnitAuras absent from _G -- aura reads will use the
-- chunk env copy").
-- ORDERING CORRECTED 2026-09-21. The principle above is right and stands --
-- availability, never flavour -- but the FIRST question must be "is C_UnitAuras
-- there?", not "is UnitAura there?". A truthy `UnitAura` is not evidence on
-- retail: the unlocker injects a shim of that name over a function the client no
-- longer has. See the block above G_UnitAura for the traceback it produced.
--
-- Marker so "is the running engine actually this code?" is answerable from the
-- bridge instead of inferred. Bumped whenever these three change.
AA.dep._auraImpl = "ns-v5"

-- Aura data -> the classic UnitAura tuple, for when AuraUtil is unreachable.
local function unpackAura(d)
    if not d then return nil end
    return d.name, d.icon, d.applications, d.dispelName, d.duration,
           d.expirationTime, d.sourceUnit, d.isStealable, d.nameplateShowPersonal,
           d.spellId, d.canApplyAura, d.isBossAura, d.isFromPlayerOrPlayerPet,
           d.nameplateShowAll, d.timeMod
end

-- === THE SHAPE HERE IS THE ONE THAT WAS PROVEN TO WORK =================
--
-- An earlier cut read the getter as `(ns and ns.GetBuffDataByIndex) or
-- GetBuffDataByIndex` and returned nil in play, while replicating the same body
-- inside the engine's own env returned "Demon Skin" correctly. Swapping the
-- live function at runtime for THIS shape fixed it immediately:
--
--     before  dep.G_UnitBuff("player",1) -> nil
--     after   dep.G_UnitBuff("player",1) -> Demon Skin
--
-- The two forms should be equivalent and I cannot explain why they are not, so
-- what is written here is the one MEASURED to work, not the one that reads
-- better. Marker bumped to ns-v4 so the running engine can be identified.
-- === AURA READS ARE REFUSED FOR THE WHOLE OF COMBAT ON CLASSIC =========
--
-- MEASURED: 0 permitted / 1,813 refused in combat against 30,329 / 0 out of
-- combat, over 32,142 engine ticks (MD/classic_beta/client-api.md [CBAPI-1]).
-- It THROWS rather than returning nil:
--
--     GetAuraDataByIndex(): Auras cannot be accessed when secret while tainted
--     by '*** ForceTaint_Strong ***'
--
-- This file is vendored RETAIL-shaped code, and the object-manager walk calls it
-- for every unit every tick through cc.lua -> cache.lua -> tracker-simple.lua.
-- So on a classic client in combat it threw once per unit per tick and filled
-- the customer's BugSack -- 3,471 errors in one session, then 102 in the next.
-- The engine never got aura data from it either way, because the read is
-- refused; the only thing the call produced was the error.
--
-- Classic rotations do not depend on this path at all: they read auras through
-- AA.CombatAuras, which tracks them from the combat log precisely because this
-- is refused ([CBAPI-12]).
--
-- SO: on a classic build, in combat, do not make the call. Out of combat the
-- read is permitted and this path still works normally, so the gate is on
-- COMBAT and not merely on the flavour.
--
-- DERIVED FROM GetBuildInfo, NOT FROM AA. `AA` in aa/ported/ is the ENGINE
-- table while AA.IsClassicFlavour lives on the HOST table -- probing the wrong
-- one returns nil and means nothing, which is the most expensive confusion in
-- this codebase. GetBuildInfo needs no table at all. Same major-version rule as
-- aa/core/flavour.lua: retail is 9+, every classic line is below it.
local isClassicBuild
do
    local cached
    isClassicBuild = function()
        if cached ~= nil then return cached end
        local maj
        pcall(function()
            local version, _, _, interfaceNum = GetBuildInfo()
            if type(version) == "string" then
                maj = tonumber(version:match("^(%d+)%."))
            end
            if not maj and type(interfaceNum) == "number" and interfaceNum > 0 then
                maj = math.floor(interfaceNum / 10000)
            end
        end)
        -- UNKNOWN COUNTS AS RETAIL, matching flavour.lua and the rotation panel:
        -- on a build we cannot identify, the retail path is the only one that
        -- has ever worked, and silently disabling auras there would be far worse
        -- than a log line.
        cached = (maj ~= nil and maj < 9) or false
        return cached
    end
end

-- === READ AURAS THROUGH `Unlock`, NEVER THE BARE NAMESPACE =============
--
-- MEASURED on retail 2026-09-21, one character, minutes apart:
--
--   OUT OF COMBAT  C_UnitAuras.GetAuraDataByIndex("player",1)  -> "Find Minerals"
--   IN COMBAT      C_UnitAuras.GetAuraDataByIndex("player",1)  -> THROWS
--                    "Auras cannot be accessed when secret while tainted by
--                     '*** ForceTaint_Strong ***'"
--   IN COMBAT      Unlock(C_UnitAuras.GetAuraDataByIndex,"player",1) -> "Skyfury"
--   IN COMBAT      AA.protected.GetAuraDataByIndex("player",1)       -> "Skyfury"
--
-- Aura secrecy is CONDITIONAL (`SecretWhenInCombat`). That is what made this so
-- hard to see: a bare namespace call tests perfectly clean out of combat and
-- then throws for the whole of every fight -- which is precisely when a rotation
-- needs its auras. 79 errors in one session, and an empty aura cache behind them.
--
-- `Unlock` is what lifts it, and preferring it is THE #1 RULE of this project.
-- `AA.protected.<getter>` (aa/ported/lock/n.lua:320) is exactly that call plus
-- the retail table-unwrap, so it comes first, with a direct `Unlock(fn, ...)`
-- and finally the bare call as fallbacks for a client that has neither.
--
-- DO NOT "simplify" this back to `ns[getName](...)`. That is the regression,
-- and out of combat it looks completely fine.
--
-- Resolved at CALL time rather than file scope: n.lua and this file are both
-- engine modules, and binding `AA.protected` at load would make this depend on
-- their load order. No closure is built per call either -- this is the
-- object-manager walk's hot path, 40 indices per unit per scan.
local function fetchRaw(getName, unit, index, filter)
    local prot = AA.protected
    local f = prot and prot[getName]
    if f then return f(unit, index, filter) end

    local ns = C_UnitAuras
    local raw = ns and ns[getName]
    if not raw then return nil end
    if Unlock then return Unlock(raw, unit, index, filter) end
    return raw(unit, index, filter)
end

local function auraFetch(getName, fallbackFilter, unit, index, filter)
    if isClassicBuild() then
        local inCombat = false
        pcall(function() inCombat = UnitAffectingCombat("player") and true or false end)
        if inCombat then return nil end
    end
    local d = fetchRaw(getName, unit, index, filter)
    -- Not every build exposes the buff/debuff-specific getters; fall back to the
    -- general one with an explicit filter. Skipped when it IS the general one.
    if not d and getName ~= "GetAuraDataByIndex" then
        d = fetchRaw("GetAuraDataByIndex", unit, index, filter or fallbackFilter)
    end
    if not d then return nil end
    local up = AuraUtil and AuraUtil.UnpackAuraData
    if up then return up(d) end
    return unpackAura(d)
end

-- === MODERN FIRST, OLD API ONLY AS A FALLBACK (2026-09-21) =============
--
-- The three getters below used to ask `if UnitAura then` FIRST and treat a
-- non-nil answer as proof the old API exists. On retail Midnight it is not
-- proof, and that broke retail the moment the classic-beta fix landed:
--
--     [NnLua]:1: attempt to call a nil value
--     [tail call] x2 -> pcall -> aura/tracker-simple.lua:141
--     Locals: a = "string"
--
-- The engine's chunk env carries an UNLOCKER-INJECTED `UnitAura` on every
-- flavour -- it is an `Unlock("UnitAura", ...)` shim (see lock/n.lua:333 for
-- the same shape on AA.protected). So the name is truthy on retail, the branch
-- is taken, and the shim then calls a client function that Blizzard REMOVED in
-- 10.2.5. Two tail calls later the nil call surfaces inside [NnLua] with the
-- name string as its only local -- which is why the traceback names the
-- unlocker and not this file.
--
-- Asking the OTHER question is correct on every flavour and cannot be spoofed
-- by a shim, because a shim of a namespace function still has to work:
--     retail 12.x   C_UnitAuras present -> modern   (old API removed)
--     1.60 beta     C_UnitAuras present -> modern   (old API absent)
--     Classic Era   C_UnitAuras absent  -> UnitAura (the only one it has)
--
-- Ordering is the whole fix. Do not restore the old-API-first test.
local function hasModernAuras(getName)
    local ns = C_UnitAuras
    return (ns and (ns[getName] or ns.GetAuraDataByIndex)) and true or false
end

-- Version stamp for the in-combat aura gate above. Probed from the bridge to
-- tell "the fix is wrong" apart from "the running engine is not this file",
-- which are indistinguishable from the symptom and cost a wrong diagnosis once.
AA.dep.__auraGate = "GATE1"

-- Reports what the gate ABOVE actually sees, evaluated at call time. Without
-- this the two failure modes -- "isClassicBuild is wrong" and "the combat read
-- is wrong" -- look identical from outside and cost a guess each.
AA.dep.__auraGateState = function()
    local inC
    local okC = pcall(function()
        inC = UnitAffectingCombat("player") and true or false
    end)
    return isClassicBuild(), okC, inC
end

AA.dep.G_UnitAura = function(unit, index, filter)
    if hasModernAuras("GetAuraDataByIndex") then
        return auraFetch("GetAuraDataByIndex", "HELPFUL", unit, index, filter)
    end
    if UnitAura then return UnitAura(unit, index, filter) end
    return nil
end

AA.dep.G_UnitBuff = function(unit, index, filter)
    if hasModernAuras("GetBuffDataByIndex") then
        return auraFetch("GetBuffDataByIndex", "HELPFUL", unit, index, filter)
    end
    if UnitBuff then return UnitBuff(unit, index, filter) end
    return nil
end

AA.dep.G_UnitDebuff = function(unit, index, filter)
    if hasModernAuras("GetDebuffDataByIndex") then
        return auraFetch("GetDebuffDataByIndex", "HARMFUL", unit, index, filter)
    end
    if UnitDebuff then return UnitDebuff(unit, index, filter) end
    return nil
end

AA.dep.GetSpellCount = GetSpellCount or C_Spell.GetSpellCastCount;

if GetSpellSubtext then
    AA.dep.GetSpellSubtext = GetSpellSubtext
elseif C_Spell and C_Spell.GetSpellSubtext then
    AA.dep.GetSpellSubtext = C_Spell.GetSpellSubtext
else
    AA.dep.GetSpellSubtext = function(spellId)
        return nil
    end
end

AA.GetUnitRefByGUID = function(guid)
    if AA.player.guid == guid then
        return "player"
    end

    if UnitGUID("target") == guid then
        return "target"
    end

    local groupSize = GetNumGroupMembers()
    for i = 1, groupSize do
        local unit = IsInRaid() and ("raid" .. i) or ("party" .. i)
        if UnitGUID(unit) == guid then
            return unit
        end
    end

    return nil
end

AA.pendingTimers = AA.pendingTimers or {}
AA.After = function(seconds, callback, identifier)
    local duration = type(seconds) == "number" and seconds or 0
    duration = duration < 0 and 0 or duration

    if identifier == nil then
        return C_Timer.After(duration, callback)
    end

    local executionID = GetTime() .. "_" .. math.random(1000000)
    AA.pendingTimers[identifier] = executionID

    C_Timer.After(duration, function()
        if AA.pendingTimers[identifier] == executionID then
            AA.pendingTimers[identifier] = nil
            callback()
        end
    end)

    return identifier
end

AA.CancelAfter = function(identifier)
    if not identifier then
        return
    end

    AA.pendingTimers[identifier] = nil
end

AA.evalOption = function(option, ...)
    if type(option) == "function" then
        return option(...)
    else
        return option
    end
end
