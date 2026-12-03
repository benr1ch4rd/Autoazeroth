-- PORTED TO AA -- aa/ported/lock/n.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/lock/n.lua.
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
-- C_Ping.SendMacroPing changed signature in 12.1: it now takes ONE table,
-- { type = ..., targetToken = ... }, instead of two positional arguments. The
-- wrapper follows -- Unlock(C_Ping.SendMacroPing, type, ref) becomes
-- Unlock(<closure>) where the closure calls C_Ping.SendMacroPing with the
-- table. Unlock is handed a function to run rather than a function plus
-- arguments, because the argument shape is no longer expressible positionally.
-- Params renamed by the vendor to pingType/targetToken; our old local was
-- `type_2` (the vendor's `type` shadowed the Lua builtin), and that divergence
-- disappears with the rename.
--
-- To verify a version change, compare the original module bodies first.
--
-- Comparing only the reconstructed source can give false positives:
-- different tools can expand the same arithmetic differently. That comparison
-- can report changes even when the module body is identical.

local unlocker, AA = ...

if AA.__unlocker ~= "noname" then
    return
end

local NATIVE = (unlocker and unlocker.NativeEnv) or getfenv(1)
local type = type
local unpack = unpack
local math = math
local string = string
local table = table
local bit = bit

local UnlockObject = UnlockObject
local Unlock = Unlock
local UnitAuras = C_UnitAuras
local TooltipInfo = C_TooltipInfo
local C_Macro = C_Macro
local RunMacroText = RunMacroText or C_Macro.RunMacroText
local CastSpellByID = CastSpellByID
local CastSpellByName = CastSpellByName

local TraceLine = TraceLine
local UnitMovementFlag = UnitMovementFlag
local UnitTarget = UnitTarget
local CastTarget = CastTarget
local ObjectManager = ObjectManager
local Objects = Objects
local TargetUnit = TargetUnit
local GetBattlefieldStatus = GetBattlefieldStatus
local GetMaxBattlefieldID = GetMaxBattlefieldID
local HasFullControl = HasFullControl
local SetPlayerFacing = SetPlayerFacing
local SendMovementHeartbeat = SendMovementHeartbeat
local CombatReach = CombatReach
local C_Spell = C_Spell
local C_Ping = C_Ping
local C_PvP = C_PvP
local HTTP = HTTP

AA._PCALLS = AA._PCALLS or {}
AA._REGISTER = function(funcName)
    if NATIVE[funcName] and not AA._PCALLS[funcName] then
        AA._PCALLS[funcName] = NATIVE[funcName]
    end
end
AA._OVERRIDE = function(funcName, newFunc)
    AA._REGISTER(funcName)
    if type(newFunc) == "string" then
        NATIVE[funcName] = NATIVE[newFunc]
    else
        NATIVE[funcName] = newFunc or function() end
    end
end
AA._RESTORE = function(funcName)
    if AA._PCALLS[funcName] then
        NATIVE[funcName] = AA._PCALLS[funcName]
        return true
    end
    return false
end

AA.base64 = {
    encode = function(data)
        local b64chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
        local bytes = {}
        local padding = (3 - (#data % 3)) % 3

        data = data .. string.rep('\0', padding)

        for i = 1, #data, 3 do
            local b1, b2, b3 = string.byte(data, i, i + 2)

            local bor = bit.bor(
                    bit.lshift(b1, 16),
                    bit.bor(bit.lshift(b2, 8), b3)
            )

            local c1 = bit.band(bit.rshift(bor, 18), 0x3F)
            local c2 = bit.band(bit.rshift(bor, 12), 0x3F)
            local c3 = bit.band(bit.rshift(bor, 6), 0x3F)
            local c4 = bit.band(bor, 0x3F)

            table.insert(bytes, string.sub(b64chars, c1 + 1, c1 + 1))
            table.insert(bytes, string.sub(b64chars, c2 + 1, c2 + 1))
            table.insert(bytes, string.sub(b64chars, c3 + 1, c3 + 1))
            table.insert(bytes, string.sub(b64chars, c4 + 1, c4 + 1))
        end

        if padding == 1 then
            bytes[#bytes] = '='
        elseif padding == 2 then
            bytes[#bytes - 1] = '='
            bytes[#bytes] = '='
        end

        return table.concat(bytes)
    end,
    decode = function(str)
        local b64chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
        local b64decode = {}
        for i = 1, #b64chars do
            local char = string.sub(b64chars, i, i)
            b64decode[char] = i - 1
        end

        local padding = 0
        if string.sub(str, -1) == '=' then
            padding = padding + 1
        end
        if string.sub(str, -2, -2) == '=' then
            padding = padding + 1
        end

        local result = {}
        local i_2 = 1

        while i_2 <= #str - (padding > 0 and 4 or 0) do
            local c1 = b64decode[string.sub(str, i_2, i_2)] or 0
            local c2 = b64decode[string.sub(str, i_2 + 1, i_2 + 1)] or 0
            local c3 = b64decode[string.sub(str, i_2 + 2, i_2 + 2)] or 0
            local c4 = b64decode[string.sub(str, i_2 + 3, i_2 + 3)] or 0

            local bor = bit.bor(
                    bit.lshift(c1, 18),
                    bit.bor(
                            bit.lshift(c2, 12),
                            bit.bor(
                                    bit.lshift(c3, 6),
                                    c4
                            )
                    )
            )

            table.insert(result, string.char(bit.band(bit.rshift(bor, 16), 0xFF)))
            table.insert(result, string.char(bit.band(bit.rshift(bor, 8), 0xFF)))
            table.insert(result, string.char(bit.band(bor, 0xFF)))

            i_2 = i_2 + 4
        end

        if padding >= 1 then
            local c1 = b64decode[string.sub(str, i_2, i_2)] or 0
            local c2 = b64decode[string.sub(str, i_2 + 1, i_2 + 1)] or 0
            local c3 = b64decode[string.sub(str, i_2 + 2, i_2 + 2)] or 0

            local bor = bit.bor(
                    bit.lshift(c1, 18),
                    bit.bor(bit.lshift(c2, 12), bit.lshift(c3, 6))
            )

            table.insert(result, string.char(bit.band(bit.rshift(bor, 16), 0xFF)))
            if padding == 1 then
                table.insert(result, string.char(bit.band(bit.rshift(bor, 8), 0xFF)))
            end
        end

        for j = #result, 1, -1 do
            if result[j] == '\0' then
                table.remove(result, j)
            else
                break
            end
        end

        return table.concat(result)
    end
}

AA.ReadFile = ReadFile
AA.WriteFile = WriteFile
AA.FileExists = FileExists
AA.DirectoryExists = DirectoryExists
AA.CreateDirectory = CreateDirectory
AA.DeleteDirectory = DeleteDirectory
AA.DeleteFile = DeleteFile
AA.GetCorpsePosition = GetCorpsePosition

AA.MovementFlag = function(unit)
    return UnitMovementFlag(unit)
end

AA.CreatureType = function(unit)
    return UnitCreatureType(unit)
end

AA.ObjectTarget = function(unit)
    return UnitTarget(unit)
end

AA.ObjectCastingTarget = function(unit)
    return CastTarget(unit)
end

AA.ObjectManager = function(objectType)
    return ObjectManager(objectType)
end

AA.call = function(funcName, ...)
    if type(funcName) ~= "string" then
        return AA.printDev("call: func must be a string")
    end

    local args = { ... }
    local flagLargeNumber

    for i = 1, #args do
        if type(args[i]) == "number" then
            if args[i] > 10000000 or args[i] < -10000000 then
                flagLargeNumber = true
                break
            end
        end
    end

    local result
    if flagLargeNumber then
        result = { UnlockObject(funcName, unpack(args)) }
    else
        result = { Unlock(funcName, unpack(args)) }
    end

    if not result then
        return AA.printDev("call: failed to call " .. funcName)
    end

    return unpack(result)
end

AA.unlock = function(funcName)
    if type(funcName) ~= "string" then
        return AA.printDev("unlock: func must be a string")
    end

    local unlockedFunction = function(...)
        return AA.call(funcName, ...)
    end

    return unlockedFunction
end
AA['callProtectedFunction'] = AA['unlock'];
AA['callProtectedApi'] = AA['unlock'];
AA['callProtected'] = AA['unlock'];

AA.RegisterFrameEvent = function(frame, eventName)
    return Unlock(frame.RegisterEvent, frame, eventName)
end

local unwrapTable

-- DELIBERATE DEVIATION (2026-11-28): the vendored body unwrapped aura results on
-- retail only. On WoW Forever an Unlock'd aura read can hand back a table whose
-- FIELDS are secret (MD/classic_beta/client-api.md, "The returned TABLE is plain;
-- its FIELDS are secret values"), and tracker-simple's probe then saw a secret
-- `points` table, switched the aura cache off and told the customer in chat
-- (owner screenshot 2026-11-28). unwrapTable is defined below the retail return
-- now, for every flavour that has secretunwrap; on a plain table it is a copy.
local function unwrapProtectedAuraResult(value)
    if unwrapTable then
        return unwrapTable(value)
    end
    return value
end

local function protectedUnitAura(method)
    return function(...)
        return unwrapProtectedAuraResult(Unlock(UnitAuras[method], ...))
    end
end

local function protectedTooltipAura(method)
    return function(...)
        return unwrapProtectedAuraResult(Unlock(TooltipInfo[method], ...))
    end
end

AA.protected = {
    ReloadUI = function()
        return Unlock('ReloadUI', 'ClearTarget')
    end,

    DoesAuraHaveExpirationTime = protectedUnitAura("DoesAuraHaveExpirationTime"),
    GetAuraApplicationDisplayCount = protectedUnitAura("GetAuraApplicationDisplayCount"),
    GetAuraBaseDuration = protectedUnitAura("GetAuraBaseDuration"),
    GetAuraDataByAuraInstanceID = protectedUnitAura("GetAuraDataByAuraInstanceID"),
    GetAuraDataByIndex = protectedUnitAura("GetAuraDataByIndex"),
    GetAuraDataBySlot = protectedUnitAura("GetAuraDataBySlot"),
    GetAuraDispelTypeColor = protectedUnitAura("GetAuraDispelTypeColor"),
    GetBuffDataByIndex = protectedUnitAura("GetBuffDataByIndex"),
    GetDebuffDataByIndex = protectedUnitAura("GetDebuffDataByIndex"),
    GetRefreshExtendedDuration = protectedUnitAura("GetRefreshExtendedDuration"),
    GetUnitAuras = protectedUnitAura("GetUnitAuras"),
    GetUnitAura = protectedTooltipAura("GetUnitAura"),
    GetUnitAuraByAuraInstanceID = protectedTooltipAura("GetUnitAuraByAuraInstanceID"),
    GetUnitBuff = protectedTooltipAura("GetUnitBuff"),
    GetUnitBuffByAuraInstanceID = protectedTooltipAura("GetUnitBuffByAuraInstanceID"),
    GetUnitDebuff = protectedTooltipAura("GetUnitDebuff"),
    GetUnitDebuffByAuraInstanceID = protectedTooltipAura("GetUnitDebuffByAuraInstanceID"),
    UnitAura = function(...)
        return Unlock("UnitAura", ...)
    end,
    UnitBuff = function(...)
        return Unlock("UnitBuff", ...)
    end,
    UnitDebuff = function(...)
        return Unlock("UnitDebuff", ...)
    end,

    CopyToClipboard = function(text)
        return Unlock('CopyToClipboard', text)
    end,

    TargetUnit = function(unit)
        return TargetUnit(unit)
    end,

    SetModifiedClick = function(action, key)
        return Unlock('SetModifiedClick', action, key)
    end,

    SaveBindings = function(bindingSet)
        return Unlock('SaveBindings', bindingSet)
    end,

    Click = function(frame)
        return Unlock(frame.Click, frame)
    end,

    TargetLastTarget = function()
        return Unlock('TargetLastTarget')
    end,

    ClearTarget = function()
        return Unlock('ClearTarget')
    end,

    ClearFocus = function()
        return Unlock('ClearFocus')
    end,

    UseItemByName = function(name, target)
        -- *** LOCAL EDIT 2026-10-26. *** The flat UseItemByName global is gone
        -- on retail 12.1.5 as well as classic_beta, so the STRING form below
        -- reaches [NnLua]:1 and throws "attempt to call a nil value" (84x in one
        -- Solo Shuffle, Trinket2 inside the Disc APL). engine_host.lua rebinds
        -- prot.UseItemByName after the walk, but utils/Spell.lua:86 hoists THIS
        -- function at load, before that rebind. The FUNCTION form of Unlock is
        -- the one measured to work (engine_host.lua, ITEM USE ON CLASSIC).
        if C_Item and C_Item.UseItemByName then
            return Unlock(C_Item.UseItemByName, name, target)
        end
        return Unlock('UseItemByName', name, target)
    end,

    CameraOrSelectOrMoveStart = function()
        return Unlock('CameraOrSelectOrMoveStart')
    end,

    CameraOrSelectOrMoveStop = function()
        return Unlock('CameraOrSelectOrMoveStop')
    end,

    MoveAndSteerStart = function()
        return Unlock('MoveAndSteerStart')
    end,

    MoveAndSteerStop = function()
        return Unlock('MoveAndSteerStop')
    end,

    StopAutoRun = function()
        return Unlock('StopAutoRun')
    end,

    TurnOrActionStart = function()
        return Unlock('TurnOrActionStart')
    end,

    TurnOrActionStop = function()
        return Unlock('TurnOrActionStop')
    end,

    MoveForwardStart = function()
        return Unlock('MoveForwardStart')
    end,

    MoveForwardStop = function()
        return Unlock('MoveForwardStop')
    end,

    TurnLeftStart = function()
        return Unlock('TurnLeftStart')
    end,

    TurnRightStart = function()
        return Unlock('TurnRightStart')
    end,

    MoveBackwardStart = function()
        return Unlock('MoveBackwardStart')
    end,

    MoveBackwardStop = function()
        return Unlock('MoveBackwardStop')
    end,

    JumpOrAscendStart = function()
        return Unlock('JumpOrAscendStart')
    end,

    AscendStop = function()
        return Unlock('AscendStop')
    end,

    MoveTo = function()
        return Unlock('MoveTo')
    end,

    StrafeLeftStart = function()
        return Unlock('StrafeLeftStart')
    end,

    StrafeRightStop = function()
        return Unlock('StrafeRightStop')
    end,

    StrafeLeftStop = function()
        return Unlock('StrafeLeftStop')
    end,

    TurnLeftStop = function()
        return Unlock('TurnLeftStop')
    end,

    TurnRightStop = function()
        return Unlock('TurnRightStop')
    end,

    StrafeRightStart = function()
        return Unlock('StrafeRightStart')
    end,

    CancelShapeshiftForm = function()
        return Unlock('CancelShapeshiftForm')
    end,

    SpellStopCasting = function()
        return Unlock('SpellStopCasting')
    end,

    SpellStopTargeting = function()
        return Unlock('SpellStopTargeting')
    end,

    SpellCancelQueuedSpell = function()
        return Unlock('SpellCancelQueuedSpell')
    end,

    StartAttack = function()
        return Unlock('StartAttack', 'target')
    end,

    CastSpellByName = function(spell, target)
        if not target or target == "" then
            return CastSpellByName(spell)
        end
        return CastSpellByName(spell, target)
    end,

    CastSpellByID = function(spell, target)
        if not target or target == "" then
            return CastSpellByID(spell)
        end
        return CastSpellByID(spell, target)
    end,

    CancelSpellByName = function(spell)
        return Unlock('CancelSpellByName', spell)
    end,

    TogglePetAutocast = function(index)
        return Unlock('TogglePetAutocast', index)
    end,

    FocusUnit = function(unit)
        return Unlock('FocusUnit', unit)
    end,

    EnableSpellAutocast = function(spell)
        return Unlock('EnableSpellAutocast', spell)
    end,

    DisableSpellAutocast = function(spell)
        return Unlock('DisableSpellAutocast', spell)
    end,

    ToggleSpellAutocast = function(spell)
        return Unlock('ToggleSpellAutocast', spell)
    end,

    SetSpellAutoCastEnabled = function(spellID, enabled)
        return Unlock(C_Spell.SetSpellAutoCastEnabled, spellID, enabled and true or false)
    end,

    PetAttack = function(target)
        target = target or "target"
        return Unlock('PetAttack', target)
    end,

    PetFollow = function()
        return Unlock('PetFollow')
    end,

    PetMoveTo = function()
        return Unlock('PetMoveTo')
    end,

    PetWait = function()
        return Unlock('PetWait')
    end,

    PetAssistMode = function()
        return Unlock('PetAssistMode')
    end,

    PetPassiveMode = function()
        return Unlock('PetPassiveMode')
    end,

    PetDefensiveMode = function()
        return Unlock('PetDefensiveMode')
    end,

    SendMacroPing = function(pingType, targetToken)
        return Unlock(function()
            return C_Ping.SendMacroPing({ type = pingType, targetToken = targetToken })
        end)
    end,

    ApplyToGroup = function(resultID, tankOK, healerOK, damageOK)
        return Unlock('C_LFGList.ApplyToGroup', resultID, tankOK, healerOK, damageOK)
    end,

    RunMacroText = function(macroText)
        RunMacroText(macroText, 'LeftButton')
    end,

    JoinBattlefield = function(queueID, asGroup)
        return Unlock(C_PvP.JoinBattlefield, queueID, asGroup or false)
    end,

    AcceptQueue = function()
        local queuePop
        for i = 1, GetMaxBattlefieldID() do
            if GetBattlefieldStatus(i) == "confirm" then
                queuePop = i
                break
            end
        end

        if queuePop then
            if not AA.queuePopStart then
                AA.queuePopStart = AA.time
            elseif AA.time - AA.queuePopStart > 5 then
                return Unlock('AcceptBattlefieldPort', queuePop, 1)
            end
        else
            AA.queuePopStart = nil
        end

        if AA.queuePopStart and AA.time - AA.queuePopStart > 30 then
            AA.queuePopStart = nil
        end
    end,

    AcceptProposal = function()
        return Unlock('AcceptProposal')
    end,

    ABP = function(queueID, flag)
        return Unlock('AcceptBattlefieldPort', queueID, flag)
    end,

    JoinArena = function()
        return Unlock('JoinArena')
    end,

    JoinSkirmish = function(arenaID)
        return Unlock('JoinSkirmish', arenaID)
    end,

    JoinRatedSoloShuffle = function()
        return Unlock('JoinRatedSoloShuffle')
    end,

    JoinRatedBGBlitz = function()
        return Unlock(C_PvP.JoinRatedBGBlitz)
    end,

    JoinRatedBattlefield = function()
        return Unlock('JoinRatedBattlefield')
    end,

    JoinRandomTrainingGround = function()
        return Unlock('C_PvP.JoinRandomTrainingGround')
    end,

    GetPlayerMapPosition = function(mapID, unitToken)
        return Unlock(C_Map.GetPlayerMapPosition, mapID, unitToken)
    end,

    GetWorldPosFromMapPos = function(mapID, position)
        return Unlock(C_Map.GetWorldPosFromMapPos, mapID, position)
    end,

    Objects = Objects
}

AA.http = function(options)
    HTTP:Request(options)
end

-- classic_beta: only 0x111 is safe live; any other bit (0x100000 = M2 hit test) crashed the client (CBAPI-39).
local clampSeen = {}
AA.ClampTraceFlags = function(flags)
    if type(flags) ~= "number" then return flags end
    local okF, isRetail = pcall(function() return AA.Flavour and AA.Flavour:IsRetail() end)
    if not okF or isRetail or AA.Flavour == nil then return flags end
    local masked = bit.band(flags, 0x111)
    if masked ~= flags and not clampSeen[flags] then
        clampSeen[flags] = true
        pcall(function() if AA.Log then AA.Log("TraceLine flags " .. string.format("0x%X", flags) .. " masked to 0x111 (classic)") end end)
    end
    return masked
end

AA.TraceLine = function(x1, y1, z1, x2, y2, z2, flags)
    flags = AA.ClampTraceFlags(flags)
    local result, collisionX, collisionY = TraceLine(x1, y1, z1, x2, y2, z2, flags)

    if not result then
        return 0, 0, 0
    end

    return result, collisionX, collisionY
end

AA.FaceDirection = function(direction)
    local player = AA.player

    local canExecute = not (
            not HasFullControl() or
                    player.ccHard or
                    player.buff(45438) or
                    player.dead or
                    player.buff(320224)
    )

    if not canExecute then
        return
    end

    local originalDirection = direction
    local twoPi = 2 * math.pi

    if direction < 0 or direction >= twoPi then
        direction = direction % twoPi
        if direction < 0 then
            direction = direction + twoPi
        end

        AA.debug.spell("FaceDirection: Normalized angle from", originalDirection, "to", direction)
    end

    SetPlayerFacing(direction)
    if AA.SyncMovement then
        AA.SyncMovement(true)
    else
        SendMovementHeartbeat()
    end
end

AA.CombatReach = function(object)
    return CombatReach(object) or 0
end;

AA.CombatLogGetCurrentEventInfo = function()
    return CombatLogGetCurrentEventInfo()
end

local secretunwrap = secretunwrap
local pairs = pairs

-- Above the retail return since 2026-11-28: the aura getters use it on every
-- flavour (see unwrapProtectedAuraResult). No secretunwrap -> no unwrapping,
-- exactly the old non-retail behaviour.
if type(secretunwrap) == "function" then
unwrapTable = function(value)
    value = secretunwrap(value)
    if type(value) ~= "table" then
        return value
    end

    local clean = {}
    for key, child in pairs(value) do
        local cleanKey = secretunwrap(key)
        local cleanValue = secretunwrap(child)
        if type(cleanKey) == "table" then
            cleanKey = unwrapTable(cleanKey)
        end
        if type(cleanValue) == "table" then
            cleanValue = unwrapTable(cleanValue)
        end
        clean[cleanKey] = cleanValue
    end
    return clean
end
end

if not AA.retail then
    return
end

local function makeUnwrapTableProxy(orig)
    return function(...)
        return unwrapTable(orig(...))
    end
end

local UNIT_APIS = {
    "UnitName", "UnitLevel", "UnitHealth", "UnitHealthMax", "UnitPower", "UnitPowerMax",
    "UnitClass", "UnitRace", "UnitExists", "UnitIsDead", "UnitIsDeadOrGhost", "UnitIsPlayer",
    "UnitIsEnemy", "UnitIsFriend", "UnitCanAttack", "UnitAffectingCombat", "UnitIsVisible",
    "UnitIsGhost", "UnitCastingInfo", "UnitChannelInfo", "UnitSpellHaste", "UnitInRaid",
    "UnitInParty", "UnitCreatureType", "GetUnitSpeed", "UnitIsUnit", "UnitIsOtherPlayersPet",
    "UnitIsCharmed", "UnitDetailedThreatSituation", "GetComboPoints",
    "GetUnitEmpowerStageDuration", "UnitArmor", "UnitAttackPower", "UnitDamage",
    "UnitRangedAttackPower", "UnitRangedDamage", "UnitStat", "UnitWeaponAttackPower",
    "UnitStagger", "UnitReaction",
    "UnitThreatSituation", "UnitGetIncomingHeals", "UnitGetTotalAbsorbs",
    "UnitGetTotalHealAbsorbs", "UnitIsAFK", "GetPowerRegen", "UnitClassification",
    "UnitFactionGroup", "UnitGroupRolesAssigned", "UnitIsTapDenied", "UnitInVehicle",
    "UnitAttackSpeed", "UnitBuff", "UnitDebuff", "UnitAura", "UnitGUID",
    "UnitPhaseReason", "GetCombatRatingBonus"
}

local env = getfenv(1)

for _, name in ipairs(UNIT_APIS) do
    local orig = env[name]
    if orig then
        env[name] = function(...)
            return secretunwrap(orig(...))
        end
    end
end

AA.CreatureType = function(unit)
    return UnitCreatureType(unit)
end

local orig_GetTotemInfo = env.GetTotemInfo
local orig_GetTotemTimeLeft = env.GetTotemTimeLeft
if orig_GetTotemInfo then
    env.GetTotemInfo = function(...)
        return secretunwrap(orig_GetTotemInfo(...))
    end
end
if orig_GetTotemTimeLeft then
    env.GetTotemTimeLeft = function(...)
        return secretunwrap(orig_GetTotemTimeLeft(...))
    end
end

local orig_GetSpellCount = env.GetSpellCount
local orig_GetSpellCooldown = env.GetSpellCooldown
local orig_GetSpellCharges = env.GetSpellCharges
if orig_GetSpellCount then
    env.GetSpellCount = function(...)
        return secretunwrap(orig_GetSpellCount(...))
    end
end
if orig_GetSpellCooldown then
    env.GetSpellCooldown = function(...)
        return secretunwrap(orig_GetSpellCooldown(...))
    end
end
if orig_GetSpellCharges then
    env.GetSpellCharges = function(...)
        return secretunwrap(orig_GetSpellCharges(...))
    end
end

local orig_C_Spell_GetSpellCastCount = C_Spell and C_Spell.GetSpellCastCount
local orig_C_Spell_GetSpellCooldown = C_Spell and C_Spell.GetSpellCooldown
local orig_C_Spell_GetSpellCharges = C_Spell and C_Spell.GetSpellCharges
if orig_C_Spell_GetSpellCastCount or orig_C_Spell_GetSpellCooldown or orig_C_Spell_GetSpellCharges then
    local proxy_C_Spell = setmetatable({}, {__index = C_Spell})
    if orig_C_Spell_GetSpellCastCount then
        proxy_C_Spell.GetSpellCastCount = function(...)
            return secretunwrap(orig_C_Spell_GetSpellCastCount(...))
        end
    end
    if orig_C_Spell_GetSpellCooldown then
        proxy_C_Spell.GetSpellCooldown = function(...)
            return unwrapTable(orig_C_Spell_GetSpellCooldown(...))
        end
    end
    if orig_C_Spell_GetSpellCharges then
        proxy_C_Spell.GetSpellCharges = function(...)
            return unwrapTable(orig_C_Spell_GetSpellCharges(...))
        end
    end
    env.C_Spell = proxy_C_Spell
end

local C_EncounterTimeline = C_EncounterTimeline
if C_EncounterTimeline then
    local orig_GetEventInfo = C_EncounterTimeline.GetEventInfo
    local orig_GetEventState = C_EncounterTimeline.GetEventState
    local orig_GetEventTimer = C_EncounterTimeline.GetEventTimer
    local orig_GetEventTrack = C_EncounterTimeline.GetEventTrack
    local orig_GetEventList = C_EncounterTimeline.GetEventList
    local orig_GetSortedEventList = C_EncounterTimeline.GetSortedEventList
    local orig_GetEventTimeElapsed = C_EncounterTimeline.GetEventTimeElapsed
    local orig_IsEventBlocked = C_EncounterTimeline.IsEventBlocked
    local proxy_C_EncounterTimeline = setmetatable({}, {__index = C_EncounterTimeline})
    proxy_C_EncounterTimeline.GetEventInfo = function(...)
        return unwrapTable(orig_GetEventInfo(...))
    end
    proxy_C_EncounterTimeline.GetEventState = function(...)
        return secretunwrap(orig_GetEventState(...))
    end
    proxy_C_EncounterTimeline.GetEventTimer = function(...)
        return secretunwrap(orig_GetEventTimer(...))
    end
    proxy_C_EncounterTimeline.GetEventTrack = function(...)
        return secretunwrap(orig_GetEventTrack(...))
    end
    proxy_C_EncounterTimeline.GetEventList = function(...)
        return unwrapTable(orig_GetEventList(...))
    end
    proxy_C_EncounterTimeline.GetSortedEventList = function(...)
        return unwrapTable(orig_GetSortedEventList(...))
    end
    proxy_C_EncounterTimeline.GetEventTimeElapsed = function(...)
        return secretunwrap(orig_GetEventTimeElapsed(...))
    end
    proxy_C_EncounterTimeline.IsEventBlocked = function(...)
        return secretunwrap(orig_IsEventBlocked(...))
    end
    env.C_EncounterTimeline = proxy_C_EncounterTimeline
end

local C_UNIT_AURAS_APIS = {
    "DoesAuraHaveExpirationTime",
    "GetAuraApplicationDisplayCount",
    "GetAuraBaseDuration",
    "GetAuraDataByAuraInstanceID",
    "GetAuraDataByIndex",
    "GetAuraDataBySlot",
    "GetAuraDataBySpellName",
    "GetAuraDispelTypeColor",
    "GetBuffDataByIndex",
    "GetDebuffDataByIndex",
    "GetPlayerAuraBySpellID",
    "GetRefreshExtendedDuration",
    "GetUnitAuraBySpellID",
    "GetUnitAuras",
}

if C_UnitAuras then
    local proxy_C_UnitAuras = setmetatable({}, {__index = C_UnitAuras})
    local wrapped = false
    for _, methodName in ipairs(C_UNIT_AURAS_APIS) do
        local orig = C_UnitAuras[methodName]
        if orig then
            proxy_C_UnitAuras[methodName] = makeUnwrapTableProxy(orig)
            wrapped = true
        end
    end
    if wrapped then
        env.C_UnitAuras = proxy_C_UnitAuras
    end
end

local C_TOOLTIP_INFO_APIS = {
    "GetUnitAura",
    "GetUnitAuraByAuraInstanceID",
    "GetUnitBuff",
    "GetUnitBuffByAuraInstanceID",
    "GetUnitDebuff",
    "GetUnitDebuffByAuraInstanceID",
}

if C_TooltipInfo then
    local proxy_C_TooltipInfo = setmetatable({}, {__index = C_TooltipInfo})
    local wrapped = false
    for _, methodName in ipairs(C_TOOLTIP_INFO_APIS) do
        local orig = C_TooltipInfo[methodName]
        if orig then
            proxy_C_TooltipInfo[methodName] = makeUnwrapTableProxy(orig)
            wrapped = true
        end
    end
    if wrapped then
        env.C_TooltipInfo = proxy_C_TooltipInfo
    end
end
