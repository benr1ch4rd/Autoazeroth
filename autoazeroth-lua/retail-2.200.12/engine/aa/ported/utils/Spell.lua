-- PORTED TO AA -- aa/ported/utils/Spell.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utils/Spell.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Updated for 12.1 (Season 2).
--
-- Interrupts no longer wait in the cast-queue window. The existing
-- castRemains / channelRemains if-elseif that computes inQueueWindow is now
-- wrapped in `if not spell.isInterrupt then ... end`, so an interrupt leaves
-- inQueueWindow false and is not held behind an active cast. Vendor's reason,
-- carried across verbatim as the inline comment: WoW executes interrupts
-- immediately instead of queueing them. Nothing else in the block moved -- the
-- two branches are byte-identical, only re-indented one level.
--
-- To verify a version change, compare the original module bodies first.
--
-- Comparing only the reconstructed source can give false positives:
-- different tools can expand the same arithmetic differently. That comparison
-- can report changes even when the module body is identical.
--
-- Deliberate deviation, 2026-10-31: ShouldCast refuses a spell a Reaction has just
-- fired, from AA.reactionHolds, which aa/systems/reactions.lua owns. It is an engine
-- table field because AA.Spell is at the 60-upvalue limit
-- (tools/test_reaction_hold.lua).

local unlocker, AA = ...;

-- UseAction is PROTECTED: called bare from engine (tainted) code it raises
-- ADDON_ACTION_FORBIDDEN and nothing is cast, while pcall still reports ok. The
-- RAW function goes through Host.Unlock (`unlocker` is the Host); no Unlock = no
-- call, never a bare fallback. An engine table field, not a local, because the
-- AA.Spell function that calls it is at Lua 5.1's 60-upvalue limit (see above).
AA.UseActionProtected = function(slot)
    local H = unlocker
    if not (H and type(H.Unlock) == "function" and type(H.UseAction) == "function") then
        if AA.Log then AA.Log:Debug("Engine", "UseAction refused: no Host.Unlock / Host.UseAction") end
        return false
    end
    return (pcall(H.Unlock, H.UseAction, slot))
end

local setmetatable = setmetatable
local ipairs = ipairs
local pairs = pairs
local type = type
local select = select

local ceil = math.ceil
local minFunc = math.min
local maxFunc = math.max
local abs = math.abs
local cos = math.cos
local sin = math.sin
local twoPI = math.pi * 2
local max = math.max
local random = math.random

local stringMatch = string.match
local stringGsub = string.gsub
local tinsert = table.insert
local tonumberFunc = tonumber

local CastByID = AA.CastByID
local player = AA.player
local pet = AA.pet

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

local GetSpellDescription = AA.dep.GetSpellDescription
local IsUsableSpell = AA.dep.IsUsableSpell
local GetSpellCharges = AA.dep.GetSpellCharges
local GetSpellInfo = AA.dep.GetSpellInfo
local IsCurrentSpell = AA.dep.IsCurrentSpell

local collisionFlags = AA.collisionFlags

local SpellStopTargeting = AA.protected.SpellStopTargeting
local UseItemByName = AA.protected.UseItemByName
local TurnOrActionStart = AA.protected.TurnOrActionStart
local TurnOrActionStop = AA.protected.TurnOrActionStop
local TargetUnit = AA.protected.TargetUnit

local TraceLine = AA.TraceLine

local getEnvironment = getfenv(1)

local tremove = tremove
local WOW_PROJECT_ID = WOW_PROJECT_ID
local SpellIsTargeting = SpellIsTargeting
local GetSpellBaseCooldown = GetSpellBaseCooldown
local UnitIsVisible = UnitIsVisible
local GetActionInfo = GetActionInfo
local IsMouseButtonDown = IsMouseButtonDown
local HasAction = HasAction
local GetMacroSpell = GetMacroSpell
local GetItemInfo = GetItemInfo
local HasVehicleActionBar = HasVehicleActionBar
local HasOverrideActionBar = HasOverrideActionBar
local UnitHasVehicleUI = UnitHasVehicleUI
local ClickFunction = Click or ClickPosition

local spellsByID = {};
AA.spellsByID = spellsByID;
AA.SpellObjects = {};
AA.ItemObjects = {};
local itemsByKey = {};
AA.ItemCache = itemsByKey;

local interruptSpellIds = {
    2139,
    19647,
    106839,
    6552,
    147362,
    187707,
    1766,
    96231,
    78675,
    57994,
    116705,
    183752,
    47528,
    351338
};

local allowedCelestialSpells = {
    [AA.id.spell.PARALYSIS] = true,
    [AA.id.spell.RING_OF_PEACE] = true,
    [AA.id.spell.LEG_SWEEP] = true,
    [AA.id.spell.GRAPPLE_WEAPON] = true,
    [AA.id.spell.CLASH] = true,
    [AA.id.spell.SPEAR_HAND_STRIKE] = true,
    [AA.id.spell.DETOX] = true,
    [AA.id.spell.FORTIFYING_BREW] = true,
    [AA.id.spell.DIFFUSE_MAGIC] = true,
    [AA.id.spell.EXPEL_HARM] = true,
    [AA.id.spell.ROLL] = true,
    [AA.id.spell.TRANSCENDENCE] = true,
    [AA.id.spell.TRANSCENDENCE_TRANSFER] = true,
}

local tostring = tostring
local concat = table.concat

local function shouldCastCacheKey(spell, target, options)
    local parts = {}

    parts[#parts + 1] = tostring(spell.id)

    if target and target.guid then
        parts[#parts + 1] = "t" .. tostring(target.guid)
    end

    if options then
        if options.spam then
            parts[#parts + 1] = "s1"
        end
        if options.ignoreGCD then
            parts[#parts + 1] = "ig1"
        end
        if options.manual then
            parts[#parts + 1] = "m1"
        end
        if options.damage then
            parts[#parts + 1] = "d1"
        end
        if options.effect then
            parts[#parts + 1] = "e1"
        end
        if options.interrupt then
            parts[#parts + 1] = "i1"
        end
        if options.cc then
            parts[#parts + 1] = "c1"
        end
        if options.face then
            parts[#parts + 1] = "f1"
        end
        if options.stopCasting then
            parts[#parts + 1] = "sc1"
        end
        if options.stopMoving then
            parts[#parts + 1] = "sm1"
        end
        if options.castableWhileCasting then
            parts[#parts + 1] = "wc1"
        end
        if options.castableWhileChanneling then
            parts[#parts + 1] = "ch1"
        end
        if options.ignoreChanneling then
            parts[#parts + 1] = "ic1"
        end
        if options.ignoreCasting then
            parts[#parts + 1] = "ica1"
        end
    end

    return concat(parts, "_")
end

local function findActionButton_2(spellIdentifier)
    local actionButtonPrefixes = {
        "Action",
        "MultiBarBottomLeft",
        "MultiBarBottomRight",
        "MultiBarRight",
        "MultiBarLeft"
    };

    -- === DELIBERATE DEVIATION FROM THE VENDORED BODY ======================
    --
    -- The engine can read a secret value here during combat.
    --
    -- The vendored loop walked Blizzard's action button FRAMES:
    --
    --     local button = _G[barPrefix .. "Button" .. buttonIndex]
    --     local actionID = button:GetPagedID()
    --                   or button:CalculateAction()
    --                   or button:GetAttribute("action")
    --
    -- Calling a method on a Blizzard frame from insecure code TAINTS THAT FRAME.
    -- This ran over 5 bars x 12 buttons = 60 frames per lookup, and the lookup is
    -- on the cast path (spellObj.Release, and every cast with options.useAction),
    -- so the whole action bar was re-tainted continuously during combat.
    --
    -- The consequence is Blizzard's own UI failing against itself. Measured live
    -- in BugGrabber, climbing from 1526 to 3022 in ~20 minutes of arena:
    --
    --     ActionButton.lua:847: bad argument #1 to 'SetCooldown'
    --       (Secret values are only allowed during untainted execution)
    --       start = <secret number>, duration = <secret number>
    --
    -- ActionButton_UpdateCooldown reads Blizzard's own GetActionCooldown, gets
    -- secret values back, and can no longer hand them to Blizzard's own
    -- SetCooldown because we tainted the frame. The frames named in the owner's
    -- errors -- ActionButton1Cooldown and MultiBarLeftButton2 -- are exactly the
    -- ones this loop touched, since "Action" and "MultiBarLeft" are both in the
    -- prefix list above.
    --
    -- THE FRAME WALK WAS NEVER NECESSARY. GetActionInfo/HasAction take an action
    -- SLOT NUMBER, not a frame; the frames were only ever being used to recover a
    -- slot id that the slot scan already gives us. Slots 1-120 cover the six
    -- standard bars this list was enumerating, so scanning them directly is
    -- equivalent for "which slot holds this spell", touches no frame at all, and
    -- is cheaper -- 120 slot reads instead of 60 _G lookups plus up to 180 frame
    -- method calls.
    --
    -- actionButtonPrefixes is left defined above so the vendored shape stays
    -- recognisable on the next port diff, and so this comment has something to
    -- point at. Re-prove with: python tools/port_module.py --bytecode <ref>
    for actionID = 1, 120 do
        if HasAction(actionID) then
            local actionType, actionValue = GetActionInfo(actionID);
            if actionType == "macro" then
                _, _, actionValue = GetMacroSpell(actionValue);
            end
            local info;
            if actionType == "item" then
                info = GetItemInfo(actionValue);
            elseif (actionType == "spell") or (actionType == "macro" and actionValue) then
                info = GetSpellInfo(actionValue);
            end
            if info == spellIdentifier then
                return actionID;
            end
        end
    end

    if HasVehicleActionBar() or HasOverrideActionBar() or UnitHasVehicleUI("player") then
        local specialButtonFrames = {
            "OverrideActionBarButton",

            "VehicleMenuBarActionButton",
            "PetActionButton",
            "PossessButton",
            "PossessActionButton",

            "BonusActionButton",
            "ExtraActionButton"
        }

        for _, framePrefix in ipairs(specialButtonFrames) do
            for buttonIndex = 1, 12 do
                local button = getfenv(1)[framePrefix .. buttonIndex]
                if button then
                    local actionID = button:GetAttribute("action")
                            or (button.action)
                            or (button.GetAction and button:GetAction())
                            or buttonIndex

                    if actionID and HasAction(actionID) then
                        local actionType, actionValue = GetActionInfo(actionID)
                        if actionType == "spell" then
                            local spellName = GetSpellInfo(actionValue)
                            if spellName == spellIdentifier then
                                return actionID
                            end
                        end
                    end
                end
            end
        end

        return nil
    end
end

for formIndex = 1, 10 do
    local formValue = select(4, GetShapeshiftFormInfo(formIndex))
    if formValue then
        AA.activeShapeshiftForms[formValue] = true
    end
end

AA.addEventCallback(function()
    for formIndex = 1, 10 do
        local formValue = select(4, GetShapeshiftFormInfo(formIndex))
        if formValue then
            AA.activeShapeshiftForms[formValue] = true
        end
    end
end, "PLAYER_SPECIALIZATION_CHANGED")

AA.fired_this_frame = {};

local generalSpellCallbacks = {};
local specificSpellHooks = {};

AA.hookSpellCallbacks = function(callback, spellList)
    if spellList then
        for i = 1, #spellList do
            specificSpellHooks[spellList[i]] = callback;
        end
    else
        tinsert(generalSpellCallbacks, callback);
    end
end;
AA.hookCallbacks = AA.hookSpellCallbacks;

local spellCastCallbacks = {};
AA.hookSpellCasts = function(callback)
    tinsert(spellCastCallbacks, callback);
end;

local spellFunctionCallbacks = {};
AA.addSpellFunction = function(name, func)
    spellFunctionCallbacks[name:lower()] = func;
end;
AA.spellFunctionCallbacks = spellFunctionCallbacks;

local customSpellAttributes = {};
AA.addSpellAttribute = function(name, func)
    local wrappedFunc = function(spell)
        local function compute()
            return func(spell)
        end
        return spell.cacheReturn(name, name, 1, compute, "single")
    end
    customSpellAttributes[name:lower()] = wrappedFunc;
end;
AA.customSpellAttributes = customSpellAttributes;

local customItemAttributes = {};
AA.addItemAttribute = function(name, func)
    local wrappedFunc = function(item)
        local function compute()
            return func(item)
        end
        return item.cacheReturn(name, name, 1, compute, "single")
    end
    customItemAttributes[name:lower()] = wrappedFunc;
end;
AA.customItemAttributes = customItemAttributes;

AA.addItemAttribute("hasUseBuff", function(item)
    local _, spellID = C_Item.GetItemSpell(item['id'])
    if not spellID then
        return false
    end
    return SpellIsSelfBuff(spellID) or false
end)

local itemFunctionCallbacks = {};
AA.addItemFunction = function(itemName, func)
    itemFunctionCallbacks[itemName:lower()] = func;
end;
AA.itemFunctionCallbacks = itemFunctionCallbacks;

local function parseSpellDescriptionNumbers(spell)
    if not spell then
        return
    end
    local description = GetSpellDescription(spell);
    local tokens = {};
    for token in description:gmatch("%S+") do
        tinsert(tokens, token);
    end
    local cleanedTokens = {};
    for i = 1, #tokens do
        local tokenWithoutCommas = stringGsub(tokens[i], ",", "");
        tinsert(cleanedTokens, tokenWithoutCommas);
    end
    local numbers = {};
    for i = 1, #cleanedTokens do
        local num = tonumberFunc(cleanedTokens[i]);
        if num then
            tinsert(numbers, num);
        end
    end
    table.sort(numbers, function(a, b)
        return a > b;
    end);
    return numbers[1] or 0;
end

local spellQueue = {};

local function getFakeCastWindow(spell)
    local castWindow = spell.castTime or 0
    if (spell.options and spell.options.channel) or AA.channelSpells[spell.id] then
        return maxFunc(castWindow, 3)
    end
    return castWindow
end

local function getActivePlayerSpellID()
    return player.castID or player.channelID
end

local function getActivePlayerSpellProgress(spell)
    if player.channelID == spell.id then
        local complete = player.channelTimeComplete or 0
        return complete, complete + (player.channelRemains or 0)
    end

    local complete_2 = player.castTimeComplete or 0
    return complete_2, complete_2 + (player.castRemains or 0)
end

local propertyHandlers = {
    flying = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, AA.spellFlying, "single", spell.id)
    end,
    known = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            return AA.SpellKnown(spell.id)
        end, "single")
    end,
    usable = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, IsUsableSpell, "single", spell.id)
    end,
    casttime = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, AA.castTime, "single", spell.id, true)
    end,
    charges = function(spell, originalKey, lowerKey, numValue)
        if not spell.known then
            return 0
        end
        return spell.cacheReturn(originalKey, lowerKey, numValue, GetSpellCharges, "multi", spell.id) or 1
    end,
    nextchargecd = function(spell, originalKey, lowerKey, numValue)
        if spell.charges == spell.maxcharges then
            return 0
        end
        return (ceil(spell.chargesFrac) - spell.chargesFrac) * spell.baseCD
    end,
    name = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, GetSpellInfo, "multi", spell.id)
    end,
    rank = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            local subtext = AA.dep.GetSpellSubtext(spell.id)
            if subtext then
                local rankNum = subtext:match("Rank (%d+)")
                if rankNum then
                    return tonumber(rankNum)
                end
            end
            return 1
        end, "single")
    end,
    count = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, AA.dep.GetSpellCount, "single", spell.id)
    end,
    gcd = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            if spell.id == 215769 then
                return 1.5 / (1 + player.haste)
            end
            if spell.id == AA.id.spell.MANGLE then
                return 1.5 / (1 + player.haste)
            end
            local baseCooldown = select(2, GetSpellBaseCooldown(spell.id))
            if baseCooldown then
                baseCooldown = baseCooldown / 1000
                return baseCooldown / (1 + player.haste)
            else
                return 0
            end
        end, "single")
    end,
    cd = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, AA.cooldown, "single", spell.id)
    end,
    cdn = function(spell, originalKey, lowerKey, numValue)
        if not spell.known then
            return 0
        end
        return spell.cacheReturn(originalKey, lowerKey, numValue, AA.cooldown, "single", spell.id)
    end,
    id = function(spell)
        return spell.pointer
    end,
    damage = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            local damageValue = parseSpellDescriptionNumbers(spell.id)
            local cpCost = spell.cost.cp
            if cpCost ~= 0 then
                local ratio = damageValue / player.cpmax
                local missingCP = player.cpMax - player.cp
                return damageValue - (ratio * missingCP)
            else
                return damageValue
            end
        end, "single")
    end,
    frac = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            local currentTime = AA.time
            local cdDuration = spell.cdDuration or 0
            if cdDuration <= 0 then
                return spell.charges
            end
            local elapsed = currentTime - spell.cdStart
            if elapsed <= 0 then
                return spell.charges
            end
            return spell.charges + (elapsed / cdDuration)
        end, "single")
    end,
    cdstart = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            return spell.charges3
        end, "single")
    end,
    maxcharges = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            return spell.charges2
        end, "single")
    end,
    cdduration = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            return spell.charges4
        end, "single")
    end,
    range = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            -- disrupt still shows 0 even with talent
            if spell.id == 183752 and AA.player.hasTalent(320361) then
                return 10
            end
            return spell.info6 or 0
        end, "single")
    end,
    queued = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            if IsCurrentSpell(spell.id) then
                if (spell.castTime > 0 and player.castRemains <= (AA.spellCastBuffer + AA.tickRate)) then
                    return false
                end
                return true
            elseif spellQueue[spell.id] then
                if (AA.time - spellQueue[spell.id]) < (AA.tickRate * 4) then
                    return true
                end
            end
            return false
        end, "single")
    end,
    recentlyused = function(spell)
        return function(arg)
            if spell.queued then
                return true
            end
            return player.recentlyUsed(spell.pointer, arg)
        end
    end,
    whilecasting = function(spell)
        return spell.options.castableWhileCasting
    end,
    whilechanneling = function(spell)
        return spell.options.castableWhileChanneling
    end,
    fullrechargetime = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            local charges = spell.charges or 0
            local maxCharges = spell.maxCharges or 0
            if maxCharges > 0 and charges >= maxCharges then
                return 0
            end
            local baseCD = spell.baseCD or 0
            local frac = spell.frac or 0
            local totalCD_2 = spell.totalCD or (baseCD * (maxCharges > 0 and maxCharges or 1))
            local totalCD = totalCD_2 - (frac * baseCD)
            if not totalCD or totalCD < 0 or totalCD ~= totalCD or totalCD == math.huge or totalCD == -math.huge then
                return 0
            end
            return totalCD
        end, "single")
    end,
    channeling = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            return player.channelID == spell.id
        end, "single")
    end,
    casting = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            return player.castID == spell.id
        end, "single")
    end,
    totalcd = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            return spell.baseCD * spell.maxCharges
        end, "single")
    end,
    basecd = function(spell, originalKey, lowerKey, numValue)
        return spell.cacheReturn(originalKey, lowerKey, numValue, function()
            local baseCooldown = GetSpellBaseCooldown(spell.id)
            local extra = select(4, GetSpellCharges(spell.id))
            if extra then
                return maxFunc(baseCooldown / 1000, extra)
            else
                return baseCooldown / 1000
            end
        end, "single")
    end
}

propertyHandlers.isflying = propertyHandlers.flying
propertyHandlers.casttimeraw = propertyHandlers.casttime
propertyHandlers.stacks = propertyHandlers.charges
propertyHandlers.info = propertyHandlers.name
propertyHandlers.cooldown = propertyHandlers.cd
propertyHandlers.spellid = propertyHandlers.id
propertyHandlers.effect = propertyHandlers.damage
propertyHandlers.chargesfrac = propertyHandlers.frac
propertyHandlers.chargesfractional = propertyHandlers.frac
propertyHandlers.fractional = propertyHandlers.frac
propertyHandlers.fractionalcharges = propertyHandlers.frac
propertyHandlers.fraccharges = propertyHandlers.frac
propertyHandlers.maxcharge = propertyHandlers.maxcharges
propertyHandlers.max = propertyHandlers.maxcharges
propertyHandlers.chargesmax = propertyHandlers.maxcharges
propertyHandlers.cap = propertyHandlers.maxcharges
propertyHandlers.isqueued = propertyHandlers.queued
propertyHandlers.current = propertyHandlers.queued
propertyHandlers.iscurrent = propertyHandlers.queued
propertyHandlers.usedrecently = propertyHandlers.recentlyused
propertyHandlers.recentlycast = propertyHandlers.recentlyused
propertyHandlers.recentcast = propertyHandlers.recentlyused
propertyHandlers.recent = propertyHandlers.recentlyused
propertyHandlers.used = propertyHandlers.recentlyused
propertyHandlers.castablewhilecasting = propertyHandlers.whilecasting
propertyHandlers.usablewhilecasting = propertyHandlers.whilecasting
propertyHandlers.castablewhilechanneling = propertyHandlers.whilechanneling
propertyHandlers.usablewhilechanneling = propertyHandlers.whilechanneling
propertyHandlers.fullchargecd = propertyHandlers.fullrechargetime
propertyHandlers.fullchargescd = propertyHandlers.fullrechargetime
propertyHandlers.maxchargecd = propertyHandlers.fullrechargetime
propertyHandlers.timetofull = propertyHandlers.fullrechargetime
propertyHandlers.timetomax = propertyHandlers.fullrechargetime
propertyHandlers.timetomaxcharges = propertyHandlers.fullrechargetime
propertyHandlers.maxrecharge = propertyHandlers.fullrechargetime
propertyHandlers.maxrechargetime = propertyHandlers.fullrechargetime
propertyHandlers.maxcd = propertyHandlers.fullrechargetime
propertyHandlers.maxtime = propertyHandlers.fullrechargetime
propertyHandlers.capcd = propertyHandlers.fullrechargetime
propertyHandlers.captime = propertyHandlers.fullrechargetime
propertyHandlers.capcooldown = propertyHandlers.fullrechargetime
propertyHandlers.timetocap = propertyHandlers.fullrechargetime
propertyHandlers.basecooldown = propertyHandlers.basecd

local function runSpellCastCallbacks(...)
    for i = 1, #spellCastCallbacks do
        spellCastCallbacks[i](...);
    end
end
local function runCallbacks(callbackList, ...)
    for i = 1, #callbackList do
        callbackList[i](...);
    end
end

local spellsFacingNotRequired = AA.spells.facingNotRequired
local spellsCastableWhileMoving = AA.spells.castableWhileMoving
local spellsCastableWhileDrinking = AA.spells.castableWhileDrinking
local castWhileMovingBuffs = { 79206, 12042, 108839, 329543, 110806 };
local spellsIgnoreCastingChanneling = { [108853] = "Fire Blast", [257541] = "Phoenix Flames" };
local stupidChannels = {};

local scheduledDelayedCasts = {}
AA.drawCast = {}

local function ValidateTarget(spell, target, options)
    if not target then
        return true
    end

    if not target.exists then
        return false, "Target doesn't exist"
    end

    local ignoreDead = options.ignoreDead
    if ignoreDead == nil then
        ignoreDead = options.resurrect
    end

    if target.dead and not ignoreDead then
        return false, "Target is dead"
    end

    if target.phased then
        return false, "Target is in another phase"
    end

    if (spell.id == 605 or spell.id == 33786)
            and target.dummy then
        return false, "Cannot mind control dummy target"
    end

    local castTime = spell.castTime or spell.castTimeRaw or 0
    local immunityThreshold = options.immunityThreshold or max(0, (castTime + AA.latency) - 0.03)

    if (options.heal or options.beneficial) and target.friend and target.debuff(AA.id.spell.MIND_CONTROL) then
        return false, "Target is mind controlled"
    end

    if spell.isSpell then
        if (spellsIgnoreCastingChanneling[spell.id] or (spell.id == 2948 and player.buff(190319))) and target.buff(53480) then
            return false, "Target has Roar of Sacrifice and we're trying to cast a critical spell"
        end
    end

    if options.bleed and target.buff(330752) then
        return false, "Target immune to bleeds"
    end

    if options.slow and target.slowImmunityRemains > immunityThreshold then
        return false, "Target immune to slows"
    end

    if (options.damage or options.effect) then
        if not target or target.id == 5925 or (target.friend and not target.enemy) then
            return true
        end

        local magicDamageInfo, magicEffectInfo
        local physicalDamageInfo, physicalEffectInfo

        if options.damage == "magic" or options.effect == "magic" then
            magicDamageInfo, magicEffectInfo = target.immuneMagicInfo()
        end

        if options.damage == "physical" or options.effect == "physical" then
            physicalDamageInfo, physicalEffectInfo = target.immunePhysicalInfo()
        end

        if options.damage == "magic" and magicDamageInfo then
            if magicDamageInfo.spell and magicDamageInfo.remains > immunityThreshold then
                return false, "Target immune to magic damage"
            end
            if options.targeted then
                if type(options.targeted) ~= "function" or options.targeted(target, spell) then
                    if magicDamageInfo.targeted and magicDamageInfo.targeted.spell and magicDamageInfo.targeted.remains > immunityThreshold then
                        return false, "Target immune to targeted magic damage"
                    end
                end
            end
        elseif options.damage == "physical" and physicalDamageInfo then
            if physicalDamageInfo.unavoidable and physicalDamageInfo.unavoidable.spell and physicalDamageInfo.unavoidable.remains > immunityThreshold then
                return false, "Target immune to physical damage (unavoidable)"
            end

            if not options.unavoidable then
                if physicalDamageInfo.spell and physicalDamageInfo.remains > immunityThreshold then
                    return false, "Target immune to physical damage"
                end

                if options.targeted then
                    if physicalDamageInfo.targeted and physicalDamageInfo.targeted.spell and physicalDamageInfo.targeted.remains > immunityThreshold then
                        return false, "Target immune to targeted physical damage"
                    end
                end
            end
        end

        if options.effect == "magic" and magicEffectInfo then
            if magicEffectInfo.spell and magicEffectInfo.remains > immunityThreshold then
                return false, "Target immune to magic effects"
            end
            if options.targeted then
                if magicEffectInfo.targeted and magicEffectInfo.targeted.spell and magicEffectInfo.targeted.remains > immunityThreshold then
                    return false, "Target immune to targeted magic effects"
                end
            end
        elseif options.effect == "physical" and physicalEffectInfo then
            if physicalEffectInfo.unavoidable and physicalEffectInfo.unavoidable.spell and physicalEffectInfo.unavoidable.remains > immunityThreshold then
                return false, "Target immune to physical effects (unavoidable)"
            end

            if not options.unavoidable then
                if physicalEffectInfo.spell and physicalEffectInfo.remains > immunityThreshold then
                    return false, "Target immune to physical effects"
                end

                if options.targeted then
                    if physicalEffectInfo.targeted and physicalEffectInfo.targeted.spell and physicalEffectInfo.targeted.remains > immunityThreshold then
                        return false, "Target immune to targeted physical effects"
                    end
                end
            end
        end
    end

    if options.cc then
        if type(options.cc) == "string" then
            local immunityRemainsKey = options.cc .. "immunityremains"
            local immunityRemains = target[immunityRemainsKey]
            if not immunityRemains then
                AA.printDev("Immunity remains command does not exist for: " .. immunityRemainsKey)
                immunityRemains = 0
            end
            if immunityRemains > immunityThreshold then
                return false, "Target immune to " .. options.cc
            end
        elseif type(options.cc) == "table" then
            for _, ccType in ipairs(options.cc) do
                local immunityRemainsKey = ccType .. "immunityremains"
                local immunityRemains = target[immunityRemainsKey]
                if not immunityRemains then
                    AA.printDev("Immunity remains command does not exist for: " .. immunityRemainsKey)
                    immunityRemains = 0
                end
                if immunityRemains > immunityThreshold then
                    return false, "Target immune to " .. ccType
                end
            end
        end
    end

    if (options.heal or options.beneficial) and target.friend and target.healingImmunityRemains > immunityThreshold then
        return false, "Target immune to healing"
    end

    if (options.interrupt or spell.isInterrupt) and target.interruptImmunityRemains > immunityThreshold then
        return false, "Target immune to interrupts"
    end

    if (AA.arenabot or AA.bgbot) and not options.losNotRequired and not options.ignoreLoS then
        if not target.los and not (target.id and AA.ignoreLoS[target.id]) then
            return false, "Lost line of sight"
        end
    end

    return true
end

local function computeCachedSpellValue(cacheKey, subCacheKey, indexOrDefault, cacheTable, funcOrKey, extraction, ...)
    local cache = cacheTable.cache;
    if type(extraction) == "function" then
        local key, subKey = extraction(subCacheKey);
        local cachedResult = cache[key];
        local func = (type(funcOrKey) == "string" and getEnvironment[funcOrKey]) or funcOrKey;
        local resultTable = cachedResult or { func(...) };
        local value = (resultTable and resultTable[subKey or indexOrDefault]) or false;
        cacheTable[cacheKey] = value;
        cacheTable.cacheLiteral[cacheKey] = value;
        return value;
    elseif type(extraction) == "number" then
        local cacheEntry = cache[subCacheKey];
        local func = (type(funcOrKey) == "string" and getEnvironment[funcOrKey]) or funcOrKey;
        local resultTable = cacheEntry or { func(...) };
        if cacheEntry == nil then
            cache[subCacheKey] = resultTable;
        end
        local value = (resultTable and resultTable[extraction]) or false;
        cacheTable[cacheKey] = value;
        cacheTable.cacheLiteral[cacheKey] = value;
        return value;
    elseif extraction == "single" then
        local cacheEntry = cache[subCacheKey];
        local func = (type(funcOrKey) == "string" and getEnvironment[funcOrKey]) or funcOrKey;
        local result = cacheEntry or func(...);
        if cacheEntry == nil then
            cache[subCacheKey] = result;
        end
        cacheTable[cacheKey] = result or false;
        cacheTable.cacheLiteral[cacheKey] = result or false;
        return result or false;
    else
        local cacheEntry = cache[subCacheKey];
        local func = (type(funcOrKey) == "string" and getEnvironment[funcOrKey]) or funcOrKey;
        local resultTable = cacheEntry or { func(...) };
        if cacheEntry == nil then
            cache[subCacheKey] = resultTable;
        end
        local value = (resultTable and resultTable[indexOrDefault]) or false;
        if indexOrDefault == 1 then
            cacheTable[cacheKey] = value;
            cacheTable.cacheLiteral[cacheKey] = value;
        else
            cacheTable[cacheKey .. indexOrDefault] = value;
            cacheTable.cacheLiteral[cacheKey .. indexOrDefault] = value;
        end
        return value;
    end
end

local function handleRightClickTargeting()
    if IsMouseButtonDown("RightButton") then
        local initialTarget = AA.target.pointer

        TurnOrActionStop()
        TurnOrActionStart()

        C_Timer.After(0.01, function()
            if initialTarget and initialTarget ~= AA.target.pointer and UnitIsVisible(initialTarget) then
                TargetUnit(initialTarget)
            end
        end)
        local tickerRunning = true

        C_Timer.NewTicker(0.1, function(ticker)
            if not IsMouseButtonDown("RightButton") and tickerRunning then
                TurnOrActionStop()
                tickerRunning = false
                ticker:Cancel()
            end
        end)
    end
end

local function cancelSpellTargeting()
    if SpellIsTargeting() then
        SpellStopTargeting();
    end
end

local function evaluateValue(val)
    local result = AA.evalOption(val)
    return result or 0
end

local function doubleValue(val)
    local result = AA.evalOption(val)
    return (result and (result * 2)) or 0
end

local tjoin = AA.tjoin;

AA.onTick(function()
    local now = AA.time

    for spell, timestamp in pairs(spellQueue) do
        if ((now - timestamp) >= (AA.tickRate * 2)) and
                (not IsCurrentSpell(spell) or ((now - timestamp) > (AA.tickRate * 4))) then
            spellQueue[spell] = nil
        end
    end
end)

AA.OverlapSpells = {}
AA.onTick(function()
    for category, spellData in pairs(AA.OverlapSpells) do
        if (AA.time - spellData.timestamp) >= 0.5 then
            AA.OverlapSpells[category] = nil
        end
    end
end)

AA.CastingSpell = nil
AA.CastingSpellObject = nil

local castingSpell
local castingSpellObject
local faceEnd

-- True only when the cast in progress and the new request are readably on two
-- different units. A guid that does not read is "do not know", and false here
-- keeps preventDouble blocking as it always has. A field on AA, not a local:
-- AA.Spell is at Lua 5.1's limit of 60 upvalues.
AA.isDifferentCastTarget = function(target)
    local different = false
    pcall(function()
        local current = player.castTarget.guid
        local wanted = target.guid
        local unwrap = secretunwrap
        if type(unwrap) == "function" then
            current = unwrap(current)
            wanted = unwrap(wanted)
        end
        if current and wanted then
            different = current ~= wanted
        end
    end)
    return different
end

local function clearCastingState()
    castingSpell = nil
    castingSpellObject = nil
    faceEnd = nil
    AA.CastingSpell = nil
    AA.CastingSpellObject = nil
end

AA.onTick(function()
    local currentSpellID = player.castID or player.channelID

    if not currentSpellID and AA.CastingSpell then
        AA.After(AA.buffer, function()
            clearCastingState()
        end)
        return
    end

    if AA.CastingSpell then
        return
    end

    if not currentSpellID then
        return
    end

    castingSpell = currentSpellID
    castingSpellObject = spellsByID[currentSpellID]
    AA.CastingSpell = currentSpellID
    AA.CastingSpellObject = castingSpellObject

    local castRemains = player.castRemains + player.channelRemains + AA.buffer
    AA.After(castRemains, function()
        clearCastingState()
    end)
end)

AA.onTick(function()
    if not faceEnd then
        return
    end

    local target = player.castTarget
    if player.castID ~= faceEnd then
        return
    end

    if not target.exists then
        return
    end

    if player.castRemains > AA.spellCastBuffer * 2 then
        return
    end

    if not target.playerFacing then
        AA.controlFacing()
        target.face()
        faceEnd = nil
    end
end)

AA.IsSpellQueued = function(spellID)
    if not spellID then
        AA.printDev("Calling IsSpellQueued with nil spell ID")
        return
    end

    if type(spellID) == "table" then
        AA.printDev("Calling IsSpellQueued with a table instead of spell ID")
        return
    end

    if IsCurrentSpell(spellID) then
        return true
    elseif spellQueue[spellID] then
        if (AA.time - spellQueue[spellID]) < (AA.tickRate * 4) then
            return true
        end
    end

    return false
end

-- === AN EXPLICIT RANK STAYS EXPLICIT (classic flavours) ===================
--
-- On a ranked client (every classic line: GetBuildInfo major < 9) one spell id
-- is one RANK. The cast below goes through CastSpellByName(GetSpellInfo(id))
-- unless castByID is set -- and a name with no "(Rank N)" casts the HIGHEST
-- rank known. So AA.Spell(2054) (Heal rank 1, declared on purpose to downrank)
-- silently cast the top rank. Marketplace authors downrank heals for mana
-- (Root_, 2026-11-09), so on a ranked client the default is cast-by-id. An
-- explicit castByID = false still wins. Retail is untouched: there one id is
-- one spell and the by-name path is what overrides rely on.
--
-- Same rule as aa/ported/dep/dependencies.lua isClassicBuild: derived from
-- GetBuildInfo, unknown counts as retail. Kept on AA, not as a file local, so
-- this file's local count does not move.
AA.__rankedClient = function()
    local cached = rawget(AA, "__rankedClientCached")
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
    cached = (maj ~= nil and maj < 9) or false
    rawset(AA, "__rankedClientCached", cached)
    return cached
end

-- Every rank of `name` this character KNOWS, as ids lowest rank first; nil when
-- the client has no rank data (retail) or the name has no chain. Read it at
-- cast time, not at file scope: a rank trained later is not in a list taken at
-- load. For a fixed downrank, declare the rank's id directly instead.
AA.SpellRanks = function(name, includeUnknown)
    local CS = AA.ClassicSpells
    if type(CS) ~= "table" or type(CS.RankIds) ~= "function" then return nil end
    local ok, ids = pcall(CS.RankIds, CS, name, not includeUnknown)
    if ok and type(ids) == "table" then return ids end
    return nil
end

AA.Spell = function(spellID, initOptions)
    initOptions = initOptions or {}
    if initOptions.castByID == nil and AA.__rankedClient() then
        initOptions.castByID = true
    end
    if initOptions.targeted == nil
            and not initOptions.radius
            and not initOptions.diameter then
        initOptions.targeted = true
    end

    if initOptions.cache and spellsByID[spellID] then
        return spellsByID[spellID]
    end

    local isSpellTable = type(spellID) == "table"
    local isInterruptSpell = false
    local spellIDs = isSpellTable and spellID or { spellID }
    for _, id in ipairs(spellIDs) do
        if initOptions.stupidChannel then
            stupidChannels[id] = true
        end

        if initOptions.drawCast then
            AA.drawCast[id] = initOptions.drawCast
        end

        if tContains(interruptSpellIds, id) then
            isInterruptSpell = true
        end
    end

    local methods = {}
    local traits = {}

    local function SpellIndex(spell, key)
        if traits[key] then
            return traits[key](spell)
        end

        if methods[key] then
            return methods[key]
        end

        local originalKey = key
        local numPart = key:match("%d+")
        if numPart then
            key = stringGsub(key, numPart, "")
        end
        local numValue = (numPart and tonumberFunc(numPart)) or 1
        local lowerKey = getLower(key)

        local callback = spellFunctionCallbacks[lowerKey]
        if callback then
            return function(...)
                return callback(spell, ...)
            end
        end

        local customAttribute = customSpellAttributes[lowerKey]
        if customAttribute then
            return customAttribute(spell)
        end

        local handler = propertyHandlers[lowerKey]
        if handler then
            return handler(spell, originalKey, lowerKey, numValue)
        end

        return rawget(spell, originalKey)
    end

    local spellMetatable = {
        __index = SpellIndex,
        __call = function(self)
            AA.printDev("No __call method for Spell ['Name: " ..
                    (self.name or "No spell name, likely incorrect SpellID.") ..
                    " ID: " .. (self.id or "No spell ID?") ..
                    "'], please use the :Update or :Callback method to assign a function to be invoked upon calling this spell object.", true)
        end,
    }

    local spellObj = setmetatable({
        cache = {},
        cacheLiteral = {},
        smartAoECache = {},
        options = initOptions,
        isInterrupt = isInterruptSpell,
    }, spellMetatable)

    if not isSpellTable then
        spellObj.pointer = spellID
    else
        local foundValidSpell = false
        for _, id in ipairs(spellID) do
            if AA.SpellKnown(id) then
                spellObj.pointer = id
                foundValidSpell = true
                break
            end
        end
        if not foundValidSpell then
            spellObj.pointer = spellID[1]
        end
    end

    spellObj.cacheReturn = function(key, lowerKey, numValue, func, mode, ...)
        return computeCachedSpellValue(key, lowerKey, numValue, spellObj, func, mode, ...)
    end

    local function lookupCost(_, costType)
        local costData = AA.dep.GetSpellPowerCost(spellObj.id) or {}
        for __2, costInfo in ipairs(costData) do
            local costName = costInfo.name:lower():gsub("_", "")
            if costName and type(costInfo.cost) == "number" then
                if costName:match(costType:lower()) or (costType:lower() == "cp" and costName:match("combo")) then
                    return costInfo.cost
                end
                spellObj.cost[costName] = costInfo.cost
            end
        end
        return 0
    end

    local costMetatable = { __index = lookupCost }
    local costTable = setmetatable({}, costMetatable)
    spellObj.cost = costTable

    local spellCostData = AA.dep.GetSpellPowerCost(spellObj.id) or {}
    if type(spellCostData) == "table" then
        for _, costInfo in ipairs(spellCostData) do
            local costName = costInfo.name
            if costName and type(costInfo.cost) == "number" then
                spellObj.cost[costName] = costInfo.cost
            end
        end
    end

    spellObj.IsInRange = function(self, target)
        return AA.spellInRange(spellObj.id, target)
    end
    spellObj.inRange = spellObj.IsInRange
    spellObj.InRange = spellObj.IsInRange
    spellObj.isInRange = spellObj.IsInRange

    spellObj.callbackHooks = {}
    spellObj.HookCallback = function(self, callback)
        self.callbackHooks[#self.callbackHooks + 1] = callback
    end

    spellObj.castCallbacks = {}
    spellObj.CastCallback = function(self, callback)
        spellObj.castCallbacks[#spellObj.castCallbacks + 1] = callback
    end

    spellObj.castHooks = {}
    spellObj.HookCast = function(self, callback)
        self.castHooks[#self.castHooks + 1] = callback
    end

    spellObj.Trait = function(self, traitName, traitFunction)
        traits[traitName] = traitFunction
    end

    spellObj.Method = function(self, methodName, methodFunction)
        methods[methodName] = function(...)
            return methodFunction(self, ...)
        end
    end

    spellObj.OnCastStarted = function(self, callback, callbackID)
        callbackID = callbackID or "default"

        self.startedCallbacks = self.startedCallbacks or {}

        if self.startedCallbacks[callbackID] then
            for i, cb in ipairs(AA.spellCastStartedCallbacks) do
                if cb == self.startedCallbacks[callbackID] then
                    table.remove(AA.spellCastStartedCallbacks, i)
                    break
                end
            end
        end

        local wrapper = function(eventSpellID, ...)
            if (eventSpellID == self.id) or (spellsByID[eventSpellID] == self) then
                callback(self, ...)
            end
        end

        self.startedCallbacks[callbackID] = wrapper

        AA.spellCastStartedCallbacks[#AA.spellCastStartedCallbacks + 1] = wrapper
        self.onCastStartedHooked = true
    end

    spellObj.OnCastSuccess = function(self, callback, callbackID)
        callbackID = callbackID or "default"

        self.successCallbacks = self.successCallbacks or {}

        if self.successCallbacks[callbackID] then
            for i, cb in ipairs(AA.spellCastSuccessCallbacks) do
                if cb == self.successCallbacks[callbackID] then
                    table.remove(AA.spellCastSuccessCallbacks, i)
                    break
                end
            end
        end

        local wrapper = function(eventSpellID, ...)
            if (eventSpellID == self.id) or (spellsByID[eventSpellID] == self) then
                callback(self, ...)
            end
        end

        self.successCallbacks[callbackID] = wrapper

        AA.spellCastSuccessCallbacks[#AA.spellCastSuccessCallbacks + 1] = wrapper
        self.onCastSuccessHooked = true
    end

    spellObj.ClearCache = function(self)
        for key, _ in pairs(self.cacheLiteral) do
            self[key] = nil
        end
        self.cacheLiteral = {}

        if isSpellTable then
            self.pointer = nil
            local found = false
            for _, id in ipairs(spellID) do
                if AA.SpellKnown(id) then
                    rawset(self, "pointer", id)
                    found = true
                    break
                end
            end
            if not found then
                rawset(self, "pointer", spellID[1])
            end
        end

        self.cache = {}
        for i = #self.smartAoECache, 1, -1 do
            local cacheItem = self.smartAoECache[i]
            if (AA.time - cacheItem.time) > 0.5 then
                tremove(self.smartAoECache, i)
            end
        end
    end

    spellObj.Callbacks = function(spell, callbacks)
        for key, callback in pairs(callbacks) do
            spell:Callback(key, callback)
        end
    end

    spellObj.Callback = function(spell, keyOrFunc, callbackFunc)
        spell.callbacks = spell.callbacks or {}

        if not spell.__call then
            setmetatable(spell, {
                __index = SpellIndex,
                __call = function(self, key, ...)
                    local call = function(self_2, key_2, ...)
                        local defaultCallback, cooldownActive, opts, fired
                        if type(key_2) ~= "string" then
                            defaultCallback = self_2.callbacks.DEFAULT_CALLBACK
                            if type(defaultCallback) ~= "function" then
                                AA.debug.spell("empty key passed to spell callback label...")
                                return false
                            end
                        elseif not self_2.callbacks[key_2] then
                            AA.debug.spell("invalid key '" .. key_2 .. "' passed to spell callback label...")
                            return false
                        end

                        if AA.SpellQueued and AA.SpellQueued ~= self_2.id and self_2.gcd > 0 then
                            return false
                        end

                        if not self_2.known then
                            return false
                        end

                        opts = self_2.options
                        if not self_2:ShouldCast(nil, opts) then
                            return false
                        end

                        fired = AA.fired_this_frame
                        for i = 1, #self_2.callbackHooks do
                            local hookKey = self_2.id .. i
                            if not fired[hookKey] then
                                spellObj.callbackHooks[i](self_2)
                                fired[hookKey] = true
                            end
                        end
                        for i = 1, #generalSpellCallbacks do
                            if not fired[i] then
                                generalSpellCallbacks[i](self_2, key_2)
                                fired[i] = true
                            end
                        end
                        if key_2 then
                            for hookKey, hookFunc in pairs(specificSpellHooks) do
                                if key_2 == hookKey and not fired[hookKey] then
                                    hookFunc(self_2)
                                    fired[hookKey] = true
                                end
                            end
                        end

                        if defaultCallback then
                            if key_2 then
                                return defaultCallback(self_2, key_2, ...)
                            else
                                return defaultCallback(self_2, ...)
                            end
                        else
                            local restoreAfter = (#spellCastCallbacks > 0)
                            local result = self_2.callbacks[key_2](self_2, ...)
                            if restoreAfter then
                                self_2:restoreCast()
                                self_2:restoreAoECast()
                            end
                            return result
                        end
                    end

                    local result_2
                    if AA.SpellProfiler then
                        local startTime = debugprofilestart()
                        result_2 = call(self, key, ...)
                        local elapsed = debugprofilestop()

                        local debugKey = "no_key"
                        if type(key) == "string" then
                            debugKey = key
                        end
                        AA.ProfileSpell(spell.name .. "-" .. debugKey, elapsed)
                    else
                        result_2 = call(self, key, ...)
                    end

                    if result_2 then
                        local category = initOptions.category or 'default'

                        local args = { ... }
                        local castTarget = args[1]

                        if type(key) ~= "string" then
                            if key and key.name and not castTarget then
                                castTarget = key
                            end
                            key = "no_key"
                        end

                        if AA.debug[category] then
                            local msg = spell.name .. " || " .. key

                            if castTarget and type(castTarget) == "table" and castTarget.name then
                                msg = msg .. " | " .. castTarget.name
                            end

                            if initOptions.debug then
                                msg = msg .. " | " .. initOptions.debug
                            end
                            AA.debug[category](msg, spell.id)
                            initOptions.debug = nil
                        end
                    end

                    return result_2
                end,
            })
        end

        local parentEnv = spellObj.parent or {}
        local function makeEnv()
            return setmetatable({}, {
                __index = function(_, k)
                    return getEnvironment[k] or parentEnv[k] or AA[k]
                end
            })
        end

        if type(keyOrFunc) == "function" and not callbackFunc then
            setfenv(keyOrFunc, makeEnv())
            spell.callbacks.DEFAULT_CALLBACK = keyOrFunc
        else
            if not keyOrFunc then
                AA.debug.spell("no key given to spell callback")
                return false
            end
            if type(callbackFunc) ~= "function" then
                AA.debug.spell("invalid callback passed to spell:Callback")
                return false
            end
            setfenv(callbackFunc, makeEnv())
            spell.callbacks[keyOrFunc] = callbackFunc
        end
    end

    spellObj.ValidateTarget = function(spell, target, options)
        options = setmetatable(options or {}, { __index = spell.options })
        spell.isSpell = true
        return ValidateTarget(spell, target, options)
    end

    spellObj.ShouldFakeCast = function(spell, target, options)
        if not options or not options.fake then
            return true
        end

        if not AA._FakeAttempts then
            AA._FakeAttempts = {}
        end

        local fake = options.fake

        if type(fake) == "boolean" or type(fake) == "number" then
            fake = { attempts = type(fake) == "number" and fake or 1 }
            options.fake = fake
        end

        if type(fake) ~= "table" then
            fake = { attempts = 1 }
            options.fake = fake
        end

        local fakeCastWindow = getFakeCastWindow(spell)
        if fakeCastWindow == 0 then
            if fake.fakeOnly then
                return false, "Cannot fake cast instant spells"
            else
                options.fake = nil
                return true
            end
        end

        local interrupters = player.interruptable(fakeCastWindow + AA.buffer, {
            interruptedBefore = fake.interruptedBefore,
            targetedOnly = fake.targetedOnly
        })
        local hasInterrupters = interrupters and #interrupters > 0

        if not hasInterrupters then
            if fake.fakeOnly then
                return false, "No interrupters found for fake-only cast"
            else
                options.fake = nil
                return true
            end
        end

        if not AA._FakeAttempts then
            AA._FakeAttempts = {}
        end

        local spellKey = spell.id
        local now = AA.time
        local cooldownDuration = fake.cooldown or (fake.attempts and 10 or 0)

        if AA._FakeAttempts[spellKey] then
            for i = #AA._FakeAttempts[spellKey], 1, -1 do
                local attemptTime = AA._FakeAttempts[spellKey][i]
                if (now - attemptTime) >= cooldownDuration then
                    tremove(AA._FakeAttempts[spellKey], i)
                end
            end

            if #AA._FakeAttempts[spellKey] == 0 then
                AA._FakeAttempts[spellKey] = nil
            end
        end

        local currentAttempts = AA._FakeAttempts[spellKey] and #AA._FakeAttempts[spellKey] or 0
        local maxAttempts = fake.attempts
        if type(maxAttempts) ~= "number" or maxAttempts <= 0 then
            maxAttempts = 1
        end

        if cooldownDuration <= 0 or currentAttempts < maxAttempts then
            return true, "Fake cast should proceed"
        elseif fake.fakeOnly then
            return false, "Fake cast attempts exhausted and fakeOnly is true"
        else
            options.fake = nil
            return true
        end
    end

    spellObj.ShouldCast = function(spell, target, options)
        if not options and target and type(target) == "table" and not target.isEngineObject then
            options = target
            target = nil
        end

        if not spell.known then
            return false, "Spell not learned"
        end

        -- Nil unless a Reaction fired, so with combat.reactions off this is one read.
        local reactionHolds = AA.reactionHolds
        if reactionHolds and not options.reactionCast and not options.manual then
            local heldUntil = reactionHolds[spell.id]
            if heldUntil and heldUntil > AA.time then
                return false, "Reaction holds this spell"
            end
        end

        if not options.ignoreUsable and not spell.usable and not (spell.id == 205448 and player.buff(194249)) then
            return false, "Spell not usable"
        end

        if (spell.cd > AA.spellCastBuffer) and not options.spam and (not options.ignoreGCD or (spell.cd > AA.gcdRemains)) then
            return false, "Spell on cooldown"
        end

        if not options.manual and AA.ManualSpellQueues
                and (spell.castTime > 0 or (spell.gcd > 0 and not options.ignoreGCD)) then
            local hasManualQueue = false
            for spellKey, queueData in pairs(AA.ManualSpellQueues) do
                if queueData.expires and queueData.expires > AA.time then
                    hasManualQueue = true
                    break
                end
            end
            if hasManualQueue then
                return false, "Manual spell in queue"
            end
        end

        if AA.drink then
            return false, "Drink macro active"
        end

        if AA.ChannelQueued and AA.ChannelQueued ~= spell.id and not (options.ignoreChanneling or options.castableWhileChanneling) then
            return false, "Another channel is queued"
        end

        if not AA.player.moving
                and AA.player.manaPct < 90
                and AA.player.drinking
                and not spellsCastableWhileDrinking[spell.id] then
            return false, "Drinking"
        end

        if options.preventOverlap then
            if options.preventOverlap == true then
                local category = "$global_prevention$"

                for existingCategory, spellData in pairs(AA.OverlapSpells) do
                    if spellData.id ~= spell.id then
                        AA.debug.spell("Not casting [" .. spell.name .. "] because prevent overlap logic (global prevention).")
                        return false, "Global prevention overlap"
                    end
                end

                AA.OverlapSpells[category] = {
                    id = spell.id,
                    timestamp = AA.time
                }
            elseif type(options.preventOverlap) == "table" then
                local categories = options.preventOverlap

                for _, category in ipairs(categories) do
                    if AA.OverlapSpells[category] and AA.OverlapSpells[category].id ~= spell.id then
                        AA.debug.spell("Not casting [" .. spell.name .. "] because prevent overlap logic in category: " .. category)
                        return false, "Category overlap: " .. category
                    end
                end

                if AA.OverlapSpells["$global_prevention$"] and AA.OverlapSpells["$global_prevention$"].id ~= spell.id then
                    AA.debug.spell("Not casting [" .. spell.name .. "] because global prevention is active.")
                    return false, "Global prevention active"
                end

                for _, category in ipairs(categories) do
                    AA.OverlapSpells[category] = {
                        id = spell.id,
                        timestamp = AA.time
                    }
                end
            else
                local category = options.preventOverlap

                if AA.OverlapSpells[category] and AA.OverlapSpells[category].id ~= spell.id then
                    AA.debug.spell("Not casting [" .. spell.name .. "] because prevent overlap logic in category: " .. category)
                    return false, "Category overlap: " .. category
                end

                if AA.OverlapSpells["$global_prevention$"] and AA.OverlapSpells["$global_prevention$"].id ~= spell.id then
                    AA.debug.spell("Not casting [" .. spell.name .. "] because global prevention is active.")
                    return false, "Global prevention active"
                end

                AA.OverlapSpells[category] = {
                    id = spell.id,
                    timestamp = AA.time
                }
            end
        end

        local isPetSpell = AA.evalOption(options.pet)

        if not isPetSpell then
            if castingSpell == AA.id.spell.CELESTIAL_CONDUIT then
                if not allowedCelestialSpells[spell.id] then
                    return false, "Not allowed during Celestial Conduit"
                end
            else
                if player.channelEmpowered then
                    return false, "Channel empowered"
                end

                local castableWhileCasting = options.castableWhileCasting or options.ignoreCasting
                local castableWhileChanneling = options.castableWhileChanneling or options.ignoreChanneling

                if AA.ChannelQueued and AA.ChannelQueued ~= spell.id and not castableWhileChanneling then
                    return false, "Another channel is queued"
                end

                local inQueueWindow = false
                -- WoW executes interrupts immediately instead of queueing them behind an active cast.
                if not spell.isInterrupt then
                    if player.castRemains > 0 then
                        inQueueWindow = player.castRemains <= AA.spellCastBuffer
                    elseif castingSpellObject and AA.evalOption(castingSpellObject.options.queueOverChannel, castingSpellObject, spell) then
                        inQueueWindow = player.channelRemains <= AA.spellCastBuffer
                    end
                end

                if castingSpellObject then
                    if castingSpellObject == spell then
                        -- preventDouble = "target" only stops a repeat on the same
                        -- unit. Everything else stays target-blind: many of the
                        -- `true` sites guard a proc or resource, not a target.
                        local preventDouble = AA.evalOption(options.preventDouble, spell)
                        if preventDouble and not castableWhileCasting and not castableWhileChanneling
                                and not (preventDouble == "target" and AA.isDifferentCastTarget(target)) then
                            AA.debug.spell("[PREVENT DOUBLE] Blocking " .. spell.name or spell.id .. " has preventDouble!")
                            return false, "Prevent double casting same spell"
                        end
                    end

                    if castingSpellObject.options then
                        local blockQueue = AA.evalOption(castingSpellObject.options.blockQueue, spell)
                        if blockQueue and not castableWhileCasting and not castableWhileChanneling then
                            AA.debug.spell("[BLOCK QUEUE] Blocking spells because " .. castingSpellObject.name or castingSpellObject.id .. " has blockQueue!")
                            return false, "Currently casting spell has blockQueue"
                        end
                    end
                end

                if castingSpell
                        and not options.manual
                        and not castableWhileCasting
                        and not castableWhileChanneling
                        and not stupidChannels[castingSpell]
                        and not inQueueWindow
                then
                    return false, "Already casting"
                end

                local isCastingAndNotAllowed = player.casting
                        and not castableWhileCasting
                        and not inQueueWindow

                local isChannelingAndNotAllowed = player.channeling
                        and not castableWhileChanneling
                        and not stupidChannels[castingSpell]
                        and not inQueueWindow

                if isCastingAndNotAllowed then
                    return false, "Player is casting"
                end

                if isChannelingAndNotAllowed then
                    return false, "Player is channeling"
                end
            end
        end

        local movingOption = options.ignoreMoving or options.whileMoving or options.castableWhileMoving
        local canCastWhileMoving = movingOption and (type(movingOption) ~= "function" or movingOption(spell))

        if AA.player.moving
                and not AA.bgbot
                and not AA.arenabot
                and options.stopMoving == false
                and canCastWhileMoving then
            return false, "Cannot cast while moving"
        end

        if spell.castTimeRaw > 0
                and (player.moving or player.falling)
                and not canCastWhileMoving
                and not spellsCastableWhileMoving[spell.id]
                and not AA.bgbot
                and not AA.arenabot
                and not player.buffFrom(castWhileMovingBuffs) then
            return false, "Spell has cast time but player is moving"
        end

        if isPetSpell then
            if not options.ignoreControl and pet.ccHard then
                return false, "Pet is crowd controlled"
            end
        elseif not AA.player.hasControl and not AA.player.inVehicle
                and not options.castableInCC and not options.usableInCC and not options.whileInCC
                and not options.ignoreControl and not options.ignoreCC then
            if not options.ignoreStuns or (not player.stunned or player.incap or player.disorient) then
                return false, "Player lacks control"
            end
        end

        local realCastTime = ((spell.options and spell.options.channel) or AA.channelSpells[spell.id]) and 3 or spell.castTime

        if options.requiresGrounding and player.falling then
            return false, "Player is falling"
        end

        if options.validate and not options.validate(spell, target, options) then
            return false, "Custom validation failed"
        end

        if options.requiresBuff then
            for _, buffID in ipairs(options.requiresBuff) do
                if not player.buff(buffID) then
                    return false, "Missing required buff: " .. buffID
                end
            end
        end

        if options.requiresStance and player.stance ~= options.requiresStance then
            return false, "Wrong stance"
        end

        if (spell.castTime > 0 or (spell.gcd > 0 and not options.ignoreGCD)) and not AA.holdGCD_canCast(spell.id) then
            return false, "GCD hold active"
        end

        local isBlocked, blockReason = AA.isCastBlockedForSpell(spell.id, realCastTime, spell.channel)
        if isBlocked then
            AA.debug.spell("Not casting because " .. blockReason)
            return false, blockReason
        end

        if realCastTime > 0 and not AA.canCastFinishAt(AA.time + realCastTime) then
            AA.debug.spell("Not casting [" .. spell.name .. "] because finish time matches a blocking window!")
            return false, "Cast finish time in blocking window"
        end

        if AA.isSpellBlocked(spell.id) then
            AA.debug.spell("Not casting [" .. spell.name .. "] because the spell is specifically blocked!")
            return false, "Spell specifically blocked"
        end

        if AA.pvp then
            local scorpidRemains = AA.player.debuffRemains(AA.id.spell.SCORPID_VENOM)
            if scorpidRemains > 0 and scorpidRemains < realCastTime then
                AA.debug.spell("Not casting spell because we have SCORPID VENOM debuff and not enough time to cast!")
                return false, "Scorpid Venom debuff"
            end
        end

        if AA.stealthBuffs[spell.id] and AA.player.debuff(770) then
            return false, "Cannot stealth while having Faerie Fire debuff"
        end

        if options.damage or options.heal then
            if AA.player.debuff(AA.id.spell.SMOOTHERING_SHADOWS) then
                AA.debug.spell("Not casting harmful or healing because we have SEARING GLARE debuff!")
                return false, "Smothering Shadows debuff"
            end
        end

        if options.damage or options.effect or options.interrupt or options.cc or spell.isInterrupt or (target and target.exists and target.enemy) then
            if AA.player.debuffRemains(AA.id.spell.SEARING_GLARE_DEBUFF) > max(0, (spell.castTime + AA.latency) - 0.03) then
                AA.debug.spell("Not casting harmful because we have SEARING GLARE debuff!")
                return false, "Searing Glare debuff"
            end

            if AA.pvp and AA.player.healer then
                if AA.player.debuffRemains(140023) > max(0, (spell.castTime + AA.latency) - 0.03) then
                    AA.debug.spell("Not casting harmful spells because we have Ring of Peace debuff!")
                    return false, "Ring of Peace debuff"
                end
            end
        end

        if not target then
            return true
        end

        local ignoreRange = options.ignoreRange
        local validIgnoreRange = ignoreRange and (type(ignoreRange) ~= "function" or ignoreRange(spell))

        local effectiveRange = options.range or spell.range
        local effectiveDiameter = evaluateValue(options.diameter)
        local effectiveRadius = effectiveDiameter > 0 and 0 or doubleValue(options.radius)
        local effectiveDistance = options.targeted and target.dist or target.distLiteral

        local inRange = validIgnoreRange
                or (target.id and AA.ignoreRange and AA.ignoreRange[target.id])
                or (isPetSpell and AA.pet.exists and ((effectiveRange == 0 and pet.meleeRangeOf(target)) or (AA.pet.distanceTo(target) <= effectiveRange)))
                or (effectiveRange == 0 and target.meleeRange)
                or (effectiveRange ~= 0 and (effectiveDistance < (effectiveRange + effectiveDiameter + effectiveRadius)))

        if not inRange then
            return false, "Target not in range"
        end

        local hasLoS = options.losNotRequired or options.ignoreLoS
                or (target.id and AA.ignoreLoS[target.id])
                or (options.targeted and target.los or target.losLiteral)

        if not hasLoS then
            return false, "No line of sight to target"
        end

        if (AA.arenabot or AA.bgbot) and spell.castTime > 0 and not options.ignoreLoS and not options.losNotRequired then
            if not target.predictLoS(spell.castTime) then
                return false, "Target will break LoS during cast"
            end
        end

        local targetValid, reason = spell:ValidateTarget(target, options)
        if not targetValid then
            return false, reason
        end

        return true
    end

    spellObj.Castable = function(spell, target, options)
        if not options and target and type(target) == "table" and not target.isEngineObject then
            options = target
            target = nil
        end
        options = setmetatable(options or {}, { __index = spell.options })

        local castable, reason = spell:ShouldCast(target, options)
        if not castable then
            return false, reason
        end

        if options.fake then
            local shouldFake, fakeReason = spell:ShouldFakeCast(target, options)
            if not shouldFake then
                return false, fakeReason
            end
        end

        if not target then
            return true
        end

        local isPetSpell = AA.evalOption(options.pet)
        local faceOption = AA.bgbot
                or AA.arenabot
                or (AA.saved.auto_face_enabled and (options.face or options.alwaysFace or options.autoFace))

        if ((options.heal or options.beneficial) and not options.requiresFacing)
                or options.facingNotRequired
                or options.ignoreFacing
                or spellsFacingNotRequired[spell.name]
                or isPetSpell
                or player.facing(target) then
            return true
        elseif faceOption then
            if faceOption == "oneWay" then
                return "oneWay"
            end

            return "face"
        end

        return false, "Not facing target"
    end

    spellObj.Queue = function(spell, params)
        params = params or {}
        local unit = params.unit
        local options = params.options
        local duration = params.duration or 3

        local spellId = spell.id

        if spellId == 2645 and player.buff(spellId) then
            AA.CancelAura(2645)
            return
        end

        AA.ManualSpellQueues[spellId] = {
            time = AA.time,
            expires = AA.time + duration,
            obj = spell,
            options = setmetatable(options or {}, { __index = spell.options }),
            target = unit
        }
    end

    spellObj.Release = function(spell)
        local findActionButton = findActionButton_2(spell.name)
                if findActionButton then
ReleaseAction(findActionButton);
                            return true

                end

    end;

    spellObj.restoreCast = function(spell, castArg)
        spellObj.Cast = function(spell_2, target, options)
            if not options and target and type(target) == "table" and not target.isEngineObject then
                options = target
                target = nil
            end

            options = options or {}

            local castable, reason = spell_2:Castable(target, options)
            if not castable then
                return false, reason
            end

            if options.debug then
                initOptions.debug = options.debug
            end

            if options.delay and options.delay > 0 then
                local delay = options.delay
                local spellKey = spell_2.id .. "_" .. (target and target.guid or "notarget")

                if scheduledDelayedCasts[spellKey] then
                    return true
                end

                options.delay = nil

                if spell_2.gcd > 0 then
                    delay = delay + AA.gcdRemains
                    AA.holdGCD(spell_2.id, delay + AA.spellCastBuffer)
                else
                    AA.blockCast(delay, spell_2.id)
                end

                scheduledDelayedCasts[spellKey] = AA.time + delay

                AA.After(delay, function()
                    scheduledDelayedCasts[spellKey] = nil
                    spell_2:Cast(target, options)
                end)

                return true
            end

            if (options.stopMoving or ((AA.bgbot or AA.arenabot) and spell_2.castTimeRaw > 0)) and not AA.movementLocked then
                local controlTime = AA.spellCastBuffer + minFunc(spell_2.castTime / 4, 0.30)
                if spell_2.id == AA.id.spell.SHADOWMELD then
                    controlTime = 0.05
                end
                if spell_2.id == AA.id.spell.TRANQUILITY then
                    controlTime = 1
                end
                if spell_2.id == AA.id.spell.CRACKLING_JADE_LIGHTNING then
                    controlTime = 1
                end
                if AA.bgbot or AA.arenabot then
                    controlTime = spell_2.castTime + AA.spellCastBuffer * 2
                end
                AA.controlMovement(controlTime)
                AA.SpellQueued = spell_2.id
                options.stopMoving = nil
                runSpellCastCallbacks(spell_2, castArg)

                C_Timer.After(0.05, function()
                    runCallbacks(spell_2.castCallbacks, spell_2)
                    spell_2:Cast(target, options)
                end)

                return true
            end

            if options.stopCasting and castingSpell then
                AA.StopCasting()
                options.stopCasting = nil
                runSpellCastCallbacks(spell_2, castArg)

                C_Timer.After(0.05, function()
                    runCallbacks(spell_2.castCallbacks, spell_2)
                    spell_2:Cast(target, options)
                end)

                return true
            end

            local facingRotation
            if (castable == "face" or castable == "oneWay") and not AA.pauseFacing then
                facingRotation = player.rotation
                if target and type(target.face) == "function" then
                    target.face()
                end
            end

            runCallbacks(spell_2.castHooks, spell_2, target)
            runCallbacks(spell_2.castCallbacks, spell_2)
            runSpellCastCallbacks(spell_2, castArg)

            spellQueue[spell_2.id] = AA.time

            if initOptions
                    and initOptions.damage
                    and player.class3 ~= AA.id.class.WARLOCK
                    and player.class3 ~= AA.id.class.HUNTER
                    and target and target.isUnit(AA.target) then
                AA.After(AA.spellCastBuffer, function()
                    AA.StartAttack()
                end, "aa.spell.start_attack")
            end

            if options.stage then
                if type(options.stage) ~= "number" then
                    options.stage = 9999
                end

                AA.StageNo = options.stage
                AA.StageSpell = spell_2.id
            end

            if (AA.bgbot or AA.arenabot or (AA.saved.auto_face_end_enabled and options.faceEnd)) and spell_2.castTime > 0 then
                faceEnd = spell_2.id

                AA.After(spell_2.castTime + AA.buffer, function()
                    faceEnd = nil
                end, "aa.spell.fend")
            end

            if ((AA.arenabot or AA.bgbot) or options.recheckEnd) and not options.fake and spell_2.castTime > 0 then
                local recheckCallback

                local function performRecheck()
                    AA.debug.spell("Started recheck")

                    if player.castID ~= spell_2.id then
                        if recheckCallback then
                            if not player.castID then
                                AA.debug.spell("Cancel recheck, no active cast")
                            else
                                AA.debug.spell(string.format("Cancel recheck, swapped from %d to %d", spell_2.id, player.castID))
                            end
                            recheckCallback.cancel()
                            recheckCallback = nil
                        end

                        return
                    end

                    local castTarget = player.castTarget
                    if castTarget and castTarget.exists then
                        local valid, reason_2

                        if type(options.recheckEnd) == "function" then
                            valid, reason_2 = options.recheckEnd()
                        else
                            if player.castRemains > 0 then
                                options.immunityThreshold = player.castRemains
                            end

                            valid, reason_2 = spell_2:ValidateTarget(castTarget, options)
                        end

                        if not valid then
                            local remainingCastTime = player.castRemains
                            local delayTime = AA.delay(0.25, 0.4).now  -- Human-like delay for all classes
                            local minBufferTime = AA.buffer + 0.1  -- Extended buffer for safer interrupts

                            if remainingCastTime <= minBufferTime then
                                -- Too close to completion, stop instantly
                                AA.debug.spell("Interrupting cast instantly - too close to completion (" .. remainingCastTime .. "s remaining)")
                                if player.castID == spell_2.id then
                                    AA.StopCasting()
                                end
                            elseif remainingCastTime >= (delayTime + minBufferTime) then
                                -- Enough time for full delay
                                -- Ensure we interrupt at least minBufferTime before cast completes
                                local actualDelay = minFunc(delayTime, remainingCastTime - minBufferTime)
                                AA.debug.spell("Delaying cast interruption by " .. actualDelay .. "s (cast remaining: " .. remainingCastTime .. "s)")
                                AA.After(actualDelay, function()
                                    if player.castID == spell_2.id then
                                        AA.debug.spell("Interrupting cast due to recheckEnd: " .. tostring(reason_2))
                                        AA.StopCasting()
                                    end
                                end, "aa.spell.delayed_interrupt")
                            else
                                -- Not enough time for full delay, use shorter delay
                                local shortDelay = minFunc(0.1, remainingCastTime - minBufferTime)
                                if shortDelay > 0 then
                                    AA.debug.spell("Using short delay of " .. shortDelay .. "s (cast remaining: " .. remainingCastTime .. "s)")
                                    AA.After(shortDelay, function()
                                        if player.castID == spell_2.id then
                                            AA.debug.spell("Interrupting cast due to recheckEnd: " .. tostring(reason_2))
                                            AA.StopCasting()
                                        end
                                    end, "aa.spell.delayed_interrupt")
                                else
                                    AA.debug.spell("Interrupting cast instantly - not enough time for delay")
                                    if player.castID == spell_2.id then
                                        AA.StopCasting()
                                    end
                                end
                            end

                            if recheckCallback then
                                recheckCallback.cancel()
                                recheckCallback = nil
                            end

                            return
                        end
                    end
                end

                AA.After(spell_2.castTime / 4 + AA.buffer, function()
                    if recheckCallback then
                        recheckCallback.cancel()
                        recheckCallback = nil
                    end

                    recheckCallback = AA.onTick(performRecheck, {
                        interval = 0.1
                    })
                end, "aa.spell.recheck")

                spell_2:OnCastSuccess(function()
                    if recheckCallback then
                        recheckCallback.cancel()
                        recheckCallback = nil
                    end
                end, "aa.spell.recheck")
            end

            if options.channel then
                AA.ChannelQueued = spell_2.id

                AA.After(spell_2.castTime + AA.buffer + 0.5, function()
                    AA.ChannelQueued = false
                end, "aa.spell.channel")

                spell_2:OnCastSuccess(function()
                    AA.After(0.5, function()
                        AA.ChannelQueued = false
                    end, "aa.spell.channel")
                end, "aa.spell.channel")
            end

            local shouldCastByID = (options.castByID or initOptions.castByID) and true or false

            if options.useAction then
                local actionButton = findActionButton_2(spell_2.name)
                if actionButton then
                    -- PROTECTED: never a bare UseAction (see AA.UseActionProtected above).
                    if not AA.UseActionProtected(actionButton) then
                        AA.debug.spell("Cast by action: refused, no Host.Unlock / Host.UseAction")
                    end
                else
                    AA.debug.spell("Cast by action: could not find action button for " .. spell_2.name);
                    CastByID(spell_2.id, target or "", not shouldCastByID)
                end
            else
                local retarget = false

                if options.forceTarget
                        and target
                        and target.exists
                        and target.guid ~= AA.target.guid then

                    if AA.target.exists then
                        retarget = AA.target.guid
                    end

                    target.setTarget()
                end

                -- combat.target_cast_unit: the visible target is who this cast is
                -- for, and it stays there.
                if AA.castTargetOn
                        and not retarget
                        and not options.forceTarget
                        and not options.cursor
                        and type(target) == "table"
                        and target.isEngineObject
                        and target.exists
                        and target.setTarget then
                    target.setTarget()
                end

                if options.cursor then
                    target = "cursor"
                end

                CastByID(spell_2.id, target or "", not shouldCastByID)

                if retarget then
                    local previousTarget = AA.GetObjectWithGUID(retarget)
                    if previousTarget.exists then
                        previousTarget.setTarget()
                    end
                end
            end

            if castable == "face"
                    and AA.saved.auto_face_back_enabled
                    and not player.casting
                    and not AA.pauseFacing then
                player.face(facingRotation)
            end

            if not AA.SpellQueued then
                AA.SpellQueued = spell_2.id
            end

            local fake = options.fake
            if fake then
                local function setupFakeCasting()
                    if not AA._FakeAttempts[spell_2.id] then
                        AA._FakeAttempts[spell_2.id] = {}
                    end
                    tinsert(AA._FakeAttempts[spell_2.id], AA.time)

                    local maxAttempts = fake.attempts
                    if type(maxAttempts) ~= "number" or maxAttempts <= 0 then
                        maxAttempts = 1
                    end

                    AA.debug.fake(string.format("Recorded fake cast attempt on cast start. Total attempts now: %d/%d",
                            #AA._FakeAttempts[spell_2.id], maxAttempts))

                    local stopTime = AA.getFakeCastStopTime(spell_2.id)
                    local _, activeCastDuration = getActivePlayerSpellProgress(spell_2)
                    local maxStopTime = (activeCastDuration > 0 and activeCastDuration or getFakeCastWindow(spell_2)) - AA.buffer
                    if stopTime > maxStopTime then
                        AA.debug.fake(string.format("Capping stop time from %.2fs to %.2fs",
                                stopTime, maxStopTime))
                        stopTime = maxStopTime
                    end

                    AA.debug.fake(string.format("Setting up fake cast stop ticker for %.2fs", stopTime))

                    local fakeCastStopCallback
                    fakeCastStopCallback = AA.onTick(function()
                        local activeSpellID = getActivePlayerSpellID()
                        if activeSpellID ~= spell_2.id then
                            AA.debug.fake(string.format("Active spell changed before stop, expected %d but got %d",
                                    spell_2.id, activeSpellID or 0))
                            if fakeCastStopCallback then
                                fakeCastStopCallback.cancel()
                                fakeCastStopCallback = nil
                            end
                            return
                        end

                        local castTimeComplete = getActivePlayerSpellProgress(spell_2)
                        if castTimeComplete >= stopTime then
                            AA.debug.fake(string.format("Fake casting stopped at %.2fs (scheduled: %.2fs) for %s (%d)",
                                    castTimeComplete, stopTime, spell_2.name, spell_2.id))
                            AA.StopCasting()
                            AA.CancelQueuedSpell()
                            AA.blockCast(0.25)

                            if AA.ChannelQueued == spell_2.id then
                                AA.ChannelQueued = false
                            end

                            if fake.fakeOnly then
                                AA.debug.fake("Fake-only mode, no real cast will follow")
                            end

                            if fakeCastStopCallback then
                                fakeCastStopCallback.cancel()
                                fakeCastStopCallback = nil
                            end
                        end
                    end, {
                        interval = 0.05,
                        id = "aa.spell.fake_cast_stop_" .. spell_2.id
                    })
                end

                local fakeCastCallback
                local startTime = AA.time
                local maxWaitTime = AA.spellCastBuffer * 2

                local function pollForCastStart()
                    local elapsed = AA.time - startTime

                    if elapsed > maxWaitTime then
                        AA.debug.fake(string.format("Timeout waiting for cast to start after %.2fs", elapsed))
                        if fakeCastCallback then
                            fakeCastCallback.cancel()
                            fakeCastCallback = nil
                        end
                        return
                    end

                    local activeSpellID = getActivePlayerSpellID()
                    if activeSpellID == spell_2.id then
                        local spellType = player.channelID == spell_2.id and "Channel" or "Cast"
                        AA.debug.fake(string.format("%s detected after %.2fs, setting up fake casting", spellType, elapsed))
                        if fakeCastCallback then
                            fakeCastCallback.cancel()
                            fakeCastCallback = nil
                        end
                        setupFakeCasting()
                        return
                    end
                end

                AA.After(AA.spellCastBuffer, function()
                    fakeCastCallback = AA.onTick(pollForCastStart, {
                        interval = 0.1
                    })
                end, "aa.spell.setup_fake_cast_" .. spell_2.id)
            end

            return true, fake and "fake" or nil
        end
    end;

    spellObj:restoreCast();

    spellObj.CastAlert = function(spell, ...)
        local cast = spell:Cast(...)
                if cast then
                    AA.alert(spell.name, spell.id);
                end
                
return cast

    end;

    spellObj.restoreAoECast = function(spell, castArg)
        spellObj.AoECast = function(spell_2, targetOrX, optionsOrY, z, opts)
            if not opts
                    and targetOrX
                    and type(targetOrX) == "table"
                    and targetOrX.isEngineObject then
                opts = optionsOrY
            end
            opts = setmetatable(opts or {}, { __index = spell_2.options })

            if opts.debug then
                initOptions.debug = opts.debug
            end

            if opts.fake then
                local shouldFake, fakeReason = spell_2:ShouldFakeCast(nil, opts)
                if shouldFake and opts.fake then
                    return spell_2:Cast(AA.player, opts)
                elseif opts.fake and opts.fake.fakeOnly then
                    return false, fakeReason
                end
            end

            local playerX, playerY, playerZ = player.position();
            local targetX, targetY, targetZ;
            local adjustPosition;

            if (targetOrX and optionsOrY and z) then
                local castable, reason = spell_2:ShouldCast(nil, opts)
                if not castable then
                    return false, reason;
                end

                targetX, targetY, targetZ = targetOrX, optionsOrY, z;
            elseif targetOrX['hp'] then
                adjustPosition = true;
                local castable, reason = spell_2:ShouldCast(targetOrX, opts)
                if not castable then
                    return false, reason;
                end

                targetX, targetY, targetZ = targetOrX.position();

                if (targetOrX['id'] == 166608) then
                    targetZ = playerZ + 3.5;
                elseif (targetOrX['id'] == 190496) then
                    local angle = AA.AnglesBetween(targetX, targetY, targetZ, playerX, playerY, playerZ);
                    local distance = 25;
                    local newX, newY = targetX + (distance * cos(angle)), targetY + (distance * sin(angle));
                    targetX, targetY, targetZ = AA.GroundZ(newX, newY, playerZ);
                elseif (targetOrX['id'] == 187967) then
                    local angle = AA.AnglesBetween(targetX, targetY, targetZ, playerX, playerY, playerZ);
                    local distance = 35;
                    local newX, newY = targetX + (distance * cos(angle)), targetY + (distance * sin(angle));
                    targetX, targetY, targetZ = AA.GroundZ(newX, newY, playerZ);
                elseif ((targetOrX['id'] == 75452) or (targetOrX['id'] == 76057) or (targetOrX['id'] == 200035)) then
                    local angle = AA.AnglesBetween(targetX, targetY, targetZ, playerX, playerY, playerZ);
                    local distance = 9;
                    local newX, newY = targetX + (distance * cos(angle)), targetY + (distance * sin(angle));
                    targetX, targetY, targetZ = AA.GroundZ(newX, newY, playerZ);
                elseif (targetOrX['id'] == 208478) then
                    local angle = AA.AnglesBetween(targetX, targetY, targetZ, playerX, playerY, playerZ);
                    local distance = 58;
                    local newX, newY = targetX + (distance * cos(angle)), targetY + (distance * sin(angle));
                    targetX, targetY, targetZ = AA.GroundZ(newX, newY, playerZ);
                end
            elseif targetOrX['unit'] then
                adjustPosition = true;

                local castable, reason = spell_2:ShouldCast(targetOrX.unit, opts)
                if not castable then
                    return false, reason;
                end

                targetX, targetY, targetZ = targetOrX['unit'].position();

                if (targetOrX['unit']['id'] == 166608) then
                    targetZ = playerZ + 3.5;
                elseif (targetOrX['unit']['id'] == 190496) then
                    local angle = AA.AnglesBetween(targetX, targetY, targetZ, playerX, playerY, playerZ);
                    local distance = 25;
                    local newX, newY = targetX + (distance * cos(angle)), targetY + (distance * sin(angle));
                    targetX, targetY, targetZ = AA.GroundZ(newX, newY, playerZ);
                elseif (targetOrX['unit']['id'] == 187967) then
                    local angle = AA.AnglesBetween(targetX, targetY, targetZ, playerX, playerY, playerZ);
                    local distance = 35;
                    local newX, newY = targetX + (distance * cos(angle)), targetY + (distance * sin(angle));
                    targetX, targetY, targetZ = AA.GroundZ(newX, newY, playerZ);
                elseif ((targetOrX['unit']['id'] == 75452) or (targetOrX['unit']['id'] == 76057) or (targetOrX['unit']['id'] == 200035)) then
                    local angle = AA.AnglesBetween(targetX, targetY, targetZ, playerX, playerY, playerZ);
                    local distance = 9;
                    local newX, newY = targetX + (distance * cos(angle)), targetY + (distance * sin(angle));
                    targetX, targetY, targetZ = AA.GroundZ(newX, newY, playerZ);
                elseif (targetOrX['unit']['id'] == 208478) then
                    local angle = AA.AnglesBetween(targetX, targetY, targetZ, playerX, playerY, playerZ);
                    local distance = 58;
                    local newX, newY = targetX + (distance * cos(angle)), targetY + (distance * sin(angle));
                    targetX, targetY, targetZ = AA.GroundZ(newX, newY, playerZ);
                end
            elseif targetOrX['position'] then
                adjustPosition = true;

                local castable, reason = spell_2:ShouldCast(nil, opts)
                if not castable then
                    return false, reason;
                end

                targetX, targetY, targetZ = unpack(targetOrX.position);
            end

            if (targetX and targetY and targetZ) then
                if adjustPosition then
                    targetX = targetX + 0.2;
                    targetY = targetY + 0.2;
                end

                local distance = AA.Distance(playerX, playerY, playerZ, targetX, targetY, targetZ);

                if not distance then
                    AA.debug.spell("Invalid distance check in AoECast, spell or object likely doesn't exist");
                    return false, "Invalid distance calculation";
                end

                local spellRange = spell_2['range'];
                if not spellRange then
                    AA.debug.spell("Invalid range check in AoECast, spell likely doesn't exist");
                    return false, "Spell has no range value";
                end

                -- For PvE scenario, if Boss combatReach is too big (> 10) we need to consider the spell range along with combat reach
                if AA.pve then
                    local targetUnit = nil
                    if type(targetOrX) == "table" and targetOrX.combatReach then
                        targetUnit = targetOrX
                    elseif type(targetOrX) == "table" and targetOrX.unit and targetOrX.unit.combatReach then
                        targetUnit = targetOrX.unit
                    elseif opts and opts.target and opts.target.combatReach then
                        targetUnit = opts.target
                    end
                    if targetUnit and targetUnit.combatReach > 10 then
                        spellRange = spellRange + targetUnit.combatReach
                    end
                end

                if distance >= spellRange then
                    return false, "Target out of spell range";
                end

                local groundX, groundY, groundZ = AA.GroundZ(targetX, targetY, targetZ + 1);
                if not groundX or not groundY or not groundZ then
                    return false, "Invalid ground position";
                end

                local zDiff = abs(targetZ - groundZ);
                if zDiff > 3.5 then
                    if AA.pve then
                        local targetUnit = nil
                        if type(targetOrX) == "table" and targetOrX.combatReach then
                            targetUnit = targetOrX
                        elseif type(targetOrX) == "table" and targetOrX.unit and targetOrX.unit.combatReach then
                            targetUnit = targetOrX.unit
                        end

                        if targetUnit and targetUnit.enemy then
                            local angle = AA.AnglesBetween(targetX, targetY, targetZ, playerX, playerY, playerZ)
                            local distance_2 = targetUnit.combatReach or 1.5
                            local newX = targetX + (distance_2 * cos(angle))
                            local newY = targetY + (distance_2 * sin(angle))
                            groundX, groundY, groundZ = newX, newY, playerZ
                            zDiff = 0
                        elseif opts and opts.target and opts.target.enemy then
                            local angle = AA.AnglesBetween(targetX, targetY, targetZ, playerX, playerY, playerZ)
                            local distance_2 = opts.target.combatReach or 1.5
                            local newX = targetX + (distance_2 * cos(angle))
                            local newY = targetY + (distance_2 * sin(angle))
                            groundX, groundY, groundZ = newX, newY, playerZ
                            zDiff = 0
                        else
                            return false, "Position not on valid ground (height difference: " .. zDiff .. ")";
                        end
                    else
                        return false, "Position not on valid ground (height difference: " .. zDiff .. ")";
                    end
                end

                targetX, targetY, targetZ = groundX, groundY, groundZ;

                if (TraceLine(playerX, playerY, playerZ + 1.7, targetX, targetY, targetZ + 1.7, collisionFlags) ~= 0) then
                    return false, "Line of sight blocked to target position"
                end

                if opts.delay and opts.delay > 0 then
                    local delay = opts.delay
                    local spellKey = spell_2.id .. "_aoe_" .. (targetOrX or "")

                    if scheduledDelayedCasts[spellKey] then
                        return true
                    end

                    opts.delay = nil
                    scheduledDelayedCasts[spellKey] = AA.time + delay

                    if spell_2.gcd > 0 then
                        AA.holdGCD(spell_2.id, delay + AA.spellCastBuffer)
                    else
                        AA.blockCast(delay, spell_2.id)
                    end

                    AA.After(delay, function()
                        scheduledDelayedCasts[spellKey] = nil
                        spell_2:AoECast(targetOrX, optionsOrY, z, opts)
                    end)

                    return true
                end

                runCallbacks(spellObj.castHooks, spellObj, targetOrX);
                runCallbacks(spellObj.castCallbacks, spellObj);
                runSpellCastCallbacks(spellObj, castArg);
                spellQueue[spellObj['id']] = AA.time;

                if (opts.stopMoving or ((AA.bgbot or AA.arenabot) and spell_2.castTimeRaw > 0)) and not AA.movementLocked then
                    local controlTime = AA.spellCastBuffer + max(spell_2.castTime / 4, 0.30)
                    AA.controlMovement(controlTime)
                    AA.SpellQueued = spell_2.id
                    opts.stopMoving = nil
                    runSpellCastCallbacks(spell_2, castArg)

                    C_Timer.After(0.05, function()
                        runCallbacks(spell_2.castCallbacks, spell_2)
                        spell_2:AoECast(targetX, targetY, targetZ, opts)
                    end)

                    return true
                end

                CastByID(spell_2.id, "", not spell_2['options'] or not spell_2['options']['castByID']);

                if SpellIsTargeting() then
                    local previousPointer = AA.target['pointer'];
                    local previousGuid = AA.target['guid'];

                    local function restorePreviousTarget()
                        if previousGuid and (AA.target['guid'] == previousGuid) then
                            return
                        end

                        if previousGuid then
                            local previousUnit = AA.GetObjectWithGUID(previousGuid);
                            if previousUnit and previousUnit.exists and previousUnit.pointer then
                                TargetUnit(previousUnit.pointer);
                                return
                            end
                        end

                        if previousPointer and (previousPointer ~= AA.target['pointer']) then
                            TargetUnit(previousPointer);
                        end
                    end

                    spellQueue[spellObj['id']] = AA.time;

                    ClickFunction(targetX, targetY, targetZ);

                    restorePreviousTarget();
                    C_Timer.After(0, restorePreviousTarget);

                    cancelSpellTargeting();
                    C_Timer.After(AA.buffer, function()
                        cancelSpellTargeting();
                        restorePreviousTarget();
                    end);
                    C_Timer.After(3 / GetFramerate(), handleRightClickTargeting);
                end

                return true;
            end

            return false, "Invalid target coordinates";
        end
    end;

    spellObj:restoreAoECast();

    -- CastAOE is an alias for AoECast (same ground-targeted AoE
    -- cast; takes a unit or x,y,z). The elemental shaman
    -- bundle calls spell:CastAOE(target) and crashed 584x with "attempt to call a
    -- nil value" because our Spell object only exposed AoECast. Delegate at call
    -- time so it always tracks the current AoECast even after restoreAoECast
    -- redefines it on the fake-cast path.
    spellObj.CastAOE = function(...) return spellObj.AoECast(...) end

    spellObj.SmartAoEPosition = function(spell, target, options)
        options = setmetatable(options or {}, { __index = spell.options });

        if (not options.radius and not options.diameter) then
            return false, "You need to define either diameter or radius for SmartAoE";
        end

        local targetX, targetY, targetZ;

        if target.truePointer then
            if not target.exists then
                return false, (spell.name or "unknown") .. " unit didn't exist in SmartAoE call";
            end
            targetX, targetY, targetZ = target.predictPosition(options.movePredTime or 0);
        elseif (#target == 3) then
            targetX, targetY, targetZ = unpack(target);
        elseif target.x then
            targetX, targetY, targetZ = target.x, target.y, target.z;
        end

        if not targetX then
            return false, "Invalid target position"
        end

        local playerX, playerY, playerZ = player.position();

        for i = 1, #spell.smartAoECache do
            local cache = spell.smartAoECache[i];
            if (AA.Distance(cache.ux, cache.uy, cache.uz, targetX, targetY, targetZ) < 0.3) and
                    (TraceLine(playerX, playerY, playerZ + 1.7, cache.x, cache.y, cache.z + 1.7, collisionFlags) == 0) then
                return cache.x, cache.y, cache.z, cache.hitList;
            end
        end

        local positions = {};
        local isRadius;
        local diameter = options.diameter;

        if not diameter then
            diameter = options.radius;
            isRadius = true;
        end

        if (type(diameter) == "function") then
            diameter = diameter(spell);
        end

        if isRadius then
            diameter = diameter * 2;
        end

        if (type(diameter) ~= "number") then
            return AA.debug.spell((spell.name or "unknown") .. " received invalid diameter / radius in SmartAoE", "debug");
        end

        local reduceDiameter = options.reduceDiameter or 0;
        reduceDiameter = reduceDiameter - (options.increaseDiameter or 0);
        local effectiveDiameter = diameter - reduceDiameter;
        effectiveDiameter = minFunc(diameter, maxFunc(effectiveDiameter, 0)) / 2;

        local rangeIncrease = options.rangeIncrease or 0;
        local range = (options.range or spell.range) + rangeIncrease;
        local circleStep = twoPI / (options.circleSteps or 48);
        local minDist = options.minDist or options.offsetMin or ((random() * 0.5) + 0.25);
        local maxDist = options.maxDist or options.offsetMax or effectiveDiameter;
        local distSteps = options.distChecks or options.distanceSteps or 8;

        local units = {};
        if options.filter then
            if options.units then
                units = options.units;
            else
                units = tjoin((not options.ignoreFriends and AA.friends) or {},
                        (not options.ignoreEnemies and AA.enemies) or {});
                units = tjoin(units, (not options.ignoreEnemies and AA.wwClones) or {});
            end
        end

        if (options.useCase == "Towards Target" and
                target.target and target.target.exists and
                target.target.enemy and target.target.losOf(target) and
                (target.target.distanceTo(target) > (diameter / 2)) and
                target.movingTowards(target.target)) then

            local targetTargetX, targetTargetY, targetTargetZ = target.target.position();
            if (target.speed >= 14) then
                return AA.GroundZ(targetTargetX, targetTargetY, targetTargetZ);
            end

            local angle = AA.anglesBetween(targetX, targetY, targetZ, targetTargetX, targetTargetY, targetTargetZ);
            local resultX = targetX + ((cos(angle) * diameter) / 2);
            local resultY = targetY + ((sin(angle) * diameter) / 2);
            local resultZ = targetZ;

            return AA.GroundZ(resultX, resultY, resultZ);
        end

        local distRange = maxDist - minDist;
        local distStep = distRange / distSteps;

        while (distStep < 0.5) and ((distStep * 2) <= distRange) do
            distStep = distStep * 2;
        end

        for dist = minDist, maxDist, distStep do
            for angle = 0, twoPI, circleStep do
                local posX, posY, posZ = AA.GroundZ(
                        targetX + (dist * cos(angle)),
                        targetY + (dist * sin(angle)),
                        targetZ + 1
                );

                if (posX and posY and posZ and
                        (AA.Distance(posX, posY, posZ, playerX, playerY, playerZ) < range) and
                        (TraceLine(posX, posY, posZ + 1.7, playerX, playerY, playerZ + 1.7, collisionFlags) == 0) and
                        (TraceLine(posX, posY, posZ + 1.7, targetX, targetY, targetZ + 1.7, collisionFlags) == 0)) then

                    if (options.useCase == "Hit Only One") then
                        local enemies, enemyCount, avgDist = AA.EnemiesAroundPoint(posX, posY, posZ, diameter, target);
                        if (enemyCount == 0) then
                            local zDiff = posZ - targetZ;
                            zDiff = abs(zDiff);

                            if ((dist + zDiff) <= effectiveDiameter) and (zDiff < 3.5) then
                                tinsert(positions, { x = posX, y = posY, z = posZ, hit = enemies, avg = avgDist });
                            end
                        end
                    elseif options.filter then
                        local hitCount = 0;
                        local hitList = { target };
                        local avgCount = 0.000001;
                        local avgTotal = 1E-06;
                        local skipPos = false;

                        for i = 1, #units do
                            local unit = units[i];
                            if (unit.visible and not unit.isUnit(target)) then
                                local unitDist = unit.predictDistanceToPosition(posX, posY, posZ, options.movePredTime);
                                local filterResult = options.filter(unit, unitDist, { posX, posY, posZ });

                                if (filterResult == true) then
                                    hitCount = hitCount + 1;
                                    hitList[#hitList + 1] = unit;
                                elseif filterResult then
                                    if (unitDist < (effectiveDiameter * 2)) then
                                        avgCount = avgCount + 1;
                                        avgTotal = avgTotal + unitDist;
                                    end
                                elseif (filterResult == false) then
                                    skipPos = true;
                                    break ;
                                end
                            end
                        end

                        local avgDistance = avgTotal / avgCount;
                        if not skipPos then
                            local zDiff = posZ - targetZ;
                            zDiff = abs(zDiff);

                            if ((dist + zDiff) <= maxDist) and (zDiff < 3.5) then
                                tinsert(positions, { x = posX, y = posY, z = posZ, hit = hitCount, avg = avgDistance, hitList = hitList });
                            end
                        end
                    else
                        local zDiff = posZ - targetZ;
                        zDiff = abs(zDiff);
                        tinsert(positions, { x = posX, y = posY, z = posZ, dist = (dist + zDiff), zdif = zDiff });
                    end
                end
            end
        end

        if ((options.useCase == "Hit Only One") or options.filter) then
            if (#positions == 0) then
                return false, "No valid positions found when HOO or filter.";
            end

            if options.presort then
                options.presort();
            end

            if options.sort then
                table.sort(positions, options.sort);
            elseif options.minHit then
                table.sort(positions, function(a, b)
                    return (a.hit > b.hit) or ((a.hit == b.hit) and (a.avg < b.avg));
                end);
            else
                table.sort(positions, function(a, b)
                    return (a.hit < b.hit) or ((a.hit == b.hit) and (a.avg > b.avg));
                end);
            end

            local resultX, resultY, resultZ = positions[1].x, positions[1].y, positions[1].z;

            if ((options.sort and not options.maxHit and not options.minHit) or
                    ((options.maxHit or not options.minHit) and (positions[1].hit == 0)) or
                    (options.maxHit and (positions[1].hit < options.maxHit)) or
                    (options.minHit and (positions[1].hit >= (options.minHit - 1)))) then

                if (options.minHit and options.maxHit) then
                    if ((positions[1].hit < options.minHit) or (positions[1].hit > options.maxHit)) then
                        return false, "Best position doesn't meet hit requirements (" .. positions[1].hit ..
                                " hits, required " .. options.minHit .. "-" .. options.maxHit .. ")";
                    end
                end

                AA.pointsDraw = positions;
                tinsert(spell.smartAoECache, {
                    x = resultX, y = resultY, z = resultZ,
                    ux = targetX, uy = targetY, uz = targetZ,
                    time = AA.time, hitList = positions[1].hitList
                });

                return resultX, resultY, resultZ, positions[1].hitList;
            end
        elseif options.sort then
            if (#positions == 0) then
                return false, "No valid positions found after sorting";
            end

            if options.presort then
                options.presort();
            end

            options.sort(positions);
            local resultX, resultY, resultZ = positions[1].x, positions[1].y, positions[1].z;

            tinsert(spell.smartAoECache, {
                x = resultX, y = resultY, z = resultZ,
                ux = targetX, uy = targetY, uz = targetZ,
                time = AA.time
            });

            return resultX, resultY, resultZ;
        else
            if (#positions == 0) then
                return false, "No valid positions found";
            end

            table.sort(positions, function(a, b)
                return (a.dist <= maxDist) and (a.dist >= minDist) and (a.dist < b.dist);
            end);

            if ((positions[1].dist > maxDist) or (positions[1].dist < minDist)) then
                return false, "Best position distance " .. positions[1].dist ..
                        " outside acceptable range (" .. minDist .. "-" .. maxDist .. ")";
            end

            local resultX, resultY, resultZ = positions[1].x, positions[1].y, positions[1].z;

            tinsert(spell.smartAoECache, {
                x = resultX, y = resultY, z = resultZ,
                ux = targetX, uy = targetY, uz = targetZ,
                time = AA.time
            });

            return resultX, resultY, resultZ;
        end
    end;

    spellObj['CastEdgePosition'] = spellObj['SmartAoEPosition'];

    spellObj.SmartAoE = function(spell, target, options)
        options = setmetatable(options or {}, { __index = spell.options })

        if options.debug then
            initOptions.debug = options.debug
        end

        if options.fake then
            local shouldFake, fakeReason = spell:ShouldFakeCast(target, options)
            if shouldFake and options.fake then
                return spell:Cast(AA.player, options)
            elseif options.fake and options.fake.fakeOnly then
                return false, fakeReason
            end
        end

        local castable, reason = spell:ShouldCast(target, options)
        if not castable then
            return false, reason
        end

        local x, y, z, additionalData = spell:SmartAoEPosition(target, options)
        if x and y and z then
            options.target = target
            local success, aoeReason = spell:AoECast(x, y, z, options)
            return success, aoeReason or additionalData
        else
            if AA.pve and target and target.enemy then
                return spell:AoECast(target, options)
            end
            return false, y or "Failed to calculate AoE position"
        end
    end
    spellObj.CastEdge = spellObj.SmartAoE;

    tinsert(AA.SpellObjects, spellObj);

    if isSpellTable then
        for _, id in ipairs(spellID) do
            spellsByID[id] = spellObj
        end
    else
        spellsByID[spellObj.id] = spellObj
    end

    return spellObj;
end;

AA.Item = function(itemID, initOptions)
    initOptions = initOptions or {}

    local cacheKey
    local useCache = initOptions.cache
    if useCache then
        if type(itemID) == "table" then
            local keyParts = {}
            for i = 1, #itemID do
                keyParts[#keyParts + 1] = tostring(itemID[i] or "")
            end
            table.sort(keyParts)
            cacheKey = table.concat(keyParts, ":")
        else
            cacheKey = tostring(itemID or "")
        end

        if cacheKey then
            local cachedItem = itemsByKey[cacheKey]
            if cachedItem then
                return cachedItem
            end
        end
    end

    local itemIDs, selectedItemID

    local function initializeItemIDs()
        if type(itemID) == "number" or type(itemID) == "string" then
            selectedItemID = itemID
            itemIDs = { itemID }
        elseif type(itemID) == "table" then
            itemIDs = itemID

            for _, id in ipairs(itemIDs) do
                if id and IsEquippedItem(id) then
                    selectedItemID = id
                    break
                end
            end

            if not selectedItemID then
                for _, id in ipairs(itemIDs) do
                    if GetItemCount(id) > 0 then
                        selectedItemID = id
                        break
                    end
                end
            end

            if not selectedItemID then
                selectedItemID = itemIDs[1]
            end
        else
            AA.printDev("Invalid item(s) info passed to NewItem")
            return false
        end
    end

    initializeItemIDs()

    local function getItemProperty(obj, propName)
        propName = stringGsub(propName, "_", "")
        local index = stringMatch(propName, "%d+")
        if index then
            propName = stringGsub(propName, index, "")
        end
        index = (index and tonumberFunc(index)) or 1

        local function getCachedValue(func, propertyRef, ...)
            if type(propertyRef) == "function" then
                local cacheKey_2 = propertyRef()
                local cachedValue = obj['cache'][cacheKey_2]
                local actualFunc = ((type(func) == "string") and getfenv(1)[func]) or func

                local result = cachedValue or { actualFunc(...) }
                if cachedValue == nil then
                    obj['cache'][cacheKey_2] = result
                end

                return result and result[select(2, propertyRef()) or index]
            elseif type(propertyRef) == "number" then
                local cachedValue = obj['cache'][propName]
                local actualFunc = ((type(func) == "string") and getfenv(1)[func]) or func

                local result = cachedValue or { actualFunc(...) }
                if cachedValue == nil then
                    obj['cache'][propName] = result
                end

                return result and result[propertyRef]
            elseif strmatch(propertyRef, "single") then
                local cachedValue = obj['cache'][propName]
                local actualFunc = ((type(func) == "string") and getfenv(1)[func]) or func

                local result = cachedValue or actualFunc(...)
                if cachedValue == nil then
                    obj['cache'][propName] = result
                end

                return result
            else
                local cachedValue = obj['cache'][propName]
                local actualFunc = ((type(func) == "string") and getfenv(1)[func]) or func

                local result = cachedValue or { actualFunc(...) }
                if cachedValue == nil then
                    obj['cache'][propName] = result
                end

                return result and result[index]
            end
        end

        local lowerProp = strlower(propName)

        if lowerProp == "casttimeraw" then
            local spellID = obj['spell']
            if not spellID then
                return 0
            end
            return getCachedValue(AA.castTime, "singleReturn", spellID, true)
        elseif lowerProp == "casttime" then
            local spellID = obj['spell']
            if not spellID then
                return 0
            end
            return getCachedValue(AA.castTime, "singleReturn", spellID)
        elseif lowerProp == "name" or lowerProp == "info" then
            return getCachedValue(GetItemInfo, "multiReturn", obj.id)
        elseif lowerProp == "spell" then
            local _, spellID = C_Item.GetItemSpell(obj.id)
            return spellID
        elseif lowerProp == "usable" then
            return getCachedValue(AA.dep.IsUsableItem, "singleReturn", obj.id)
        elseif lowerProp == "count" then
            local function getMaxItemCount()
                local maxCount = 0
                for i = 1, #itemIDs do
                    local count = GetItemCount(itemIDs[i])
                    if count > maxCount then
                        maxCount = count
                    end
                end
                return maxCount
            end
            return getCachedValue(getMaxItemCount, "singleReturn")
        elseif lowerProp == "charges" then
            local function getMaxItemCharges()
                local maxCharges = 0
                for i = 1, #itemIDs do
                    local charges = GetItemCount(itemIDs[i], nil, true)
                    if charges > maxCharges then
                        maxCharges = charges
                    end
                end
                return maxCharges
            end
            return getCachedValue(getMaxItemCharges, "singleReturn")
        elseif lowerProp == "numequipped" then
            local function getEquippedCount()
                local count = 0
                if type(itemIDs) == "table" then
                    for _, id in ipairs(itemIDs) do
                        local name = GetItemInfo(id)
                        if name and IsEquippedItem(name) then
                            count = count + 1
                        end
                    end
                end
                return count
            end
            return getCachedValue(getEquippedCount, "singleReturn")
        elseif lowerProp == "equipped" then
            return getCachedValue(IsEquippedItem, "singleReturn", obj.id)
        elseif lowerProp == "range" then
            local spellID = obj['spell']
            if not spellID then
                return 40
            end
            return select(6, GetSpellInfo(spellID))
        elseif lowerProp == "gcd" then
            local function getItemGCD()
                local _, spellID = C_Item.GetItemSpell(obj.id)
                if spellID then
                    local baseCooldown = select(2, GetSpellBaseCooldown(spellID))
                    if baseCooldown and baseCooldown > 0 then
                        local adjusted = baseCooldown / 1000
                        return adjusted / (1 + player.haste)
                    end
                end
                return 0
            end
            return getCachedValue(getItemGCD, "singleReturn")
        elseif lowerProp == "cd" or lowerProp == "cooldown" then
            return AA.GetItemCD(itemIDs or obj.id)
        elseif lowerProp == "id" or lowerProp == "itemid" then
            return obj['pointer']
        elseif lowerProp == "allids" then
            local function getAllEquippedItemIDs()
                local equippedIds = {}
                if type(itemIDs) == "table" then
                    for _, id in ipairs(itemIDs) do
                        if id and IsEquippedItem(id) then
                            equippedIds[id] = true
                        end
                    end
                end
                return equippedIds
            end
            return getCachedValue(getAllEquippedItemIDs, "singleReturn")
        end

        local callback = itemFunctionCallbacks[lowerProp]
        if callback then
            return function(...)
                return callback(obj, ...)
            end
        end

        local customAttribute = customItemAttributes[lowerProp]
        if customAttribute then
            return customAttribute(obj)
        end
    end

    local itemMetatable = {
        __index = getItemProperty,
        __call = function(self)
            AA.printDev("No __call method for Item ['Name: " .. (self['name'] or "No item name, likely incorrect ItemID.") .. " ID: " .. (self['id'] or "No item ID?") .. "'], please use the :Update or :Callback method to assign a function to be invoked upon calling this item object.", true)
        end
    }

    local itemObj = setmetatable({
        pointer = selectedItemID,
        cache = {},
        cacheLiteral = {},
        options = initOptions,
        callbackHooks = {},
        castCallbacks = {},
        castHooks = {},
    }, itemMetatable)

    local function resolveOptions(opts)
        if opts == nil or opts == itemObj.options then
            return setmetatable({}, { __index = itemObj.options })
        end

        local meta = getmetatable(opts)
        if not meta or meta.__index ~= itemObj.options then
            setmetatable(opts, { __index = itemObj.options })
        end

        return opts
    end

    itemObj.inRange = function(target, opts)
        if not target then
            return true
        end

        local options = resolveOptions(opts)

        local ignoreRange = options.ignoreRange
        if ignoreRange then
            if type(ignoreRange) ~= "function" or ignoreRange(itemObj) then
                return true
            end
        end

        local effectiveRange = options.range or itemObj['range']
        local effectiveDiameter = evaluateValue(options.diameter)
        local effectiveRadius = effectiveDiameter > 0 and 0 or doubleValue(options.radius)
        local effectiveDistance = options.targeted and target.dist or target.distLiteral or 0

        if options.pet and pet.exists then
            if effectiveRange == 0 then
                return pet.meleeRangeOf(target)
            end

            local petDistance = effectiveDistance or pet.distanceTo(target)
            return petDistance <= (effectiveRange + effectiveDiameter + effectiveRadius)
        end

        if effectiveRange == 0 then
            return player.meleeRangeOf(target)
        end

        local distance = effectiveDistance or player.distanceTo(target)
        if not distance then
            return false
        end

        return distance < (effectiveRange + effectiveDiameter + effectiveRadius)
    end

    itemObj.forceUpdate = function(self)
        if itemIDs then
            local function compareItemCooldowns(id1, id2)
                local remainingCD1 = AA.GetItemCD(id1)
                local remainingCD2 = AA.GetItemCD(id2)

                return remainingCD1 < remainingCD2
            end

            table.sort(itemIDs, compareItemCooldowns)

            selectedItemID = nil

            for _, id in ipairs(itemIDs) do
                if id and IsEquippedItem(id) then
                    selectedItemID = id
                    self['pointer'] = id
                    break
                end
            end

            if not selectedItemID then
                for _, id in ipairs(itemIDs) do
                    if GetItemCount(id) > 0 then
                        selectedItemID = id
                        self['pointer'] = id
                        break
                    end
                end
            end

            if not selectedItemID then
                selectedItemID = itemIDs[1]
                self['pointer'] = selectedItemID
            end

            self['cache'] = {}
        end
    end

    itemObj.ClearCache = function(self)
        for key, _ in pairs(self.cacheLiteral) do
            self[key] = nil
        end
        self.cacheLiteral = {}
        self.cache = {}
    end

    itemObj.cacheReturn = function(key, lowerKey, numValue, func, mode, ...)
        local cache = itemObj.cache

        if type(mode) == "function" then
            local cacheKey_2, subKey = mode(lowerKey)
            local cachedResult = cache[cacheKey_2]
            local actualFunc = (type(func) == "string" and getEnvironment[func]) or func
            local resultTable = cachedResult or { actualFunc(...) }
            if cachedResult == nil then
                cache[cacheKey_2] = resultTable
            end
            local value = (resultTable and resultTable[subKey or numValue]) or false
            itemObj[key] = value
            itemObj.cacheLiteral[key] = value
            return value
        elseif type(mode) == "number" then
            local cacheEntry = cache[lowerKey]
            local actualFunc = (type(func) == "string" and getEnvironment[func]) or func
            local resultTable = cacheEntry or { actualFunc(...) }
            if cacheEntry == nil then
                cache[lowerKey] = resultTable
            end
            local value = (resultTable and resultTable[mode]) or false
            itemObj[key] = value
            itemObj.cacheLiteral[key] = value
            return value
        elseif mode == "single" then
            local cacheEntry = cache[lowerKey]
            local actualFunc = (type(func) == "string" and getEnvironment[func]) or func
            local result = cacheEntry or actualFunc(...)
            if cacheEntry == nil then
                cache[lowerKey] = result
            end
            itemObj[key] = result or false
            itemObj.cacheLiteral[key] = result or false
            return result or false
        else
            local cacheEntry = cache[lowerKey]
            local actualFunc = (type(func) == "string" and getEnvironment[func]) or func
            local resultTable = cacheEntry or { actualFunc(...) }
            if cacheEntry == nil then
                cache[lowerKey] = resultTable
            end
            local value = (resultTable and resultTable[numValue]) or false
            if numValue == 1 then
                itemObj[key] = value
                itemObj.cacheLiteral[key] = value
            else
                itemObj[key .. numValue] = value
                itemObj.cacheLiteral[key .. numValue] = value
            end
            return value
        end
    end

    itemObj.HookCallback = function(self, callback)
        tinsert(self.callbackHooks, callback)
    end

    itemObj.CastCallback = function(self, callback)
        tinsert(self.castCallbacks, callback)
    end

    itemObj.HookCast = function(self, callback)
        tinsert(self.castHooks, callback)
    end

    itemObj.Callbacks = function(item, callbacks)
        for key, callback in pairs(callbacks) do
            item:Callback(key, callback)
        end
    end

    itemObj.Callback = function(item, keyOrFunc, callbackFunc)
        item.callbacks = item.callbacks or {}

        if not item.__call then
            setmetatable(item, {
                __index = getItemProperty,
                __call = function(item_2, key, ...)
                    local call = function(self, key_2, ...)
                        local defaultCallback, opts, fired

                        if type(key_2) ~= "string" then
                            defaultCallback = self.callbacks.DEFAULT_CALLBACK
                            if type(defaultCallback) ~= "function" then
                                AA.debug.spell("empty key passed to item callback label...")
                                return false
                            end
                        elseif not self.callbacks[key_2] then
                            AA.debug.spell("invalid key '" .. key_2 .. "' passed to item callback label...")
                            return false
                        end

                        if not (self.equipped or self.usable) then
                            return false, "Item not usable"
                        end

                        if AA.SpellQueued and AA.SpellQueued ~= self.id and self.gcd > 0 then
                            return false, "Something else queued already"
                        end

                        local usableResult, usableReason = self:Usable(nil, self.options)
                        if not usableResult then
                            return false, usableReason
                        end

                        fired = AA.fired_this_frame
                        for i = 1, #self.callbackHooks do
                            local hookKey = self.id .. i
                            if not fired[hookKey] then
                                self.callbackHooks[i](self)
                                fired[hookKey] = true
                            end
                        end

                        for i = 1, #generalSpellCallbacks do
                            if not fired[i] then
                                generalSpellCallbacks[i](self, key_2)
                                fired[i] = true
                            end
                        end

                        if key_2 then
                            for hookKey, hookFunc in pairs(specificSpellHooks) do
                                if key_2 == hookKey and not fired[hookKey] then
                                    hookFunc(self)
                                    fired[hookKey] = true
                                end
                            end
                        end

                        if defaultCallback then
                            if key_2 then
                                return defaultCallback(self, key_2, ...)
                            end

                            return defaultCallback(self, ...)
                        end

                        return self.callbacks[key_2](self, ...)
                    end

                    local result
                    if AA.SpellProfiler then
                        local startTime = debugprofilestart()
                        result = call(item_2, key, ...)
                        local elapsed = debugprofilestop()

                        local debugKey = "no_key"
                        if type(key) == "string" then
                            debugKey = key
                        end
                        AA.ProfileSpell(tostring(item_2.name or item_2.id) .. "-" .. debugKey, elapsed)
                    else
                        result = call(item_2, key, ...)
                    end

                    if result then
                        local opts = resolveOptions(item_2.options)
                        local category = opts.category or 'item'
                        local args = { ... }
                        local useTarget = args[1]

                        if type(key) ~= "string" then
                            if key and key.name and not useTarget then
                                useTarget = key
                            end

                            key = "no_key"
                        end

                        if AA.debug[category] then
                            local msg = item_2.name .. " || " .. key

                            if useTarget and type(useTarget) == "table" and useTarget.name then
                                msg = msg .. " | " .. useTarget.name
                            end

                            if opts.debug then
                                msg = msg .. " | " .. opts.debug
                            end
                            AA.debug[category](msg, item_2.spell)
                            opts.debug = nil
                            item_2.options.debug = nil
                        end
                    end
                end
            })
        end

        local parentEnv = itemObj.parent or {}
        local function makeEnv()
            return setmetatable({}, {
                __index = function(_, k)
                    return getEnvironment[k] or parentEnv[k] or AA[k]
                end
            })
        end

        if type(keyOrFunc) == "function" and not callbackFunc then
            setfenv(keyOrFunc, makeEnv())
            item.callbacks.DEFAULT_CALLBACK = keyOrFunc
        else
            if not keyOrFunc then
                AA.debug.spell("no key given to item callback")
                return false
            end
            if type(callbackFunc) ~= "function" then
                AA.debug.spell("invalid callback passed to item:Callback")
                return false
            end
            setfenv(callbackFunc, makeEnv())
            item.callbacks[keyOrFunc] = callbackFunc
        end
    end

    itemObj.Update = function(object, callback)
        object.cache = {}

        if callback then
            setmetatable(object, {
                __index = getItemProperty,
                __call = function(self, ...)
                    if self.spam or self.options.spam or (self.cd < AA.spellCastBuffer) then
                        return callback(self, ...)
                    end
                end
            })
        end
    end

    itemObj.Usable = function(item, target, opts)
        opts = resolveOptions(opts)

        if opts.requiresEquipped and not item.equipped then
            return false, "Item must be equipped"
        end

        if item.cd > AA.spellCastBuffer then
            return false, "Item on cooldown"
        end

        if AA.ChannelQueued and not (opts.ignoreChanneling or opts.castableWhileChanneling) then
            return false, "Another channel is queued"
        end

        if opts.preventOverlap then
            if opts.preventOverlap == true then
                local category = "$global_prevention$"

                for _, spellData in pairs(AA.OverlapSpells) do
                    if spellData.id ~= item.id then
                        AA.debug.spell("Not using [" .. item.name .. "] because prevent overlap logic (global prevention).")
                        return false, "Global prevention overlap"
                    end
                end

                AA.OverlapSpells[category] = {
                    id = item.id,
                    timestamp = AA.time
                }
            elseif type(opts.preventOverlap) == "table" then
                local categories = opts.preventOverlap

                for _, category in ipairs(categories) do
                    if AA.OverlapSpells[category] and AA.OverlapSpells[category].id ~= item.id then
                        AA.debug.spell("Not using [" .. item.name .. "] because prevent overlap logic in category: " .. category)
                        return false, "Category overlap: " .. category
                    end
                end

                if AA.OverlapSpells["$global_prevention$"] and AA.OverlapSpells["$global_prevention$"].id ~= item.id then
                    AA.debug.spell("Not using [" .. item.name .. "] because global prevention is active.")
                    return false, "Global prevention active"
                end

                for _, category in ipairs(categories) do
                    AA.OverlapSpells[category] = {
                        id = item.id,
                        timestamp = AA.time
                    }
                end
            else
                local category = opts.preventOverlap

                if AA.OverlapSpells[category] and AA.OverlapSpells[category].id ~= item.id then
                    AA.debug.spell("Not using [" .. item.name .. "] because prevent overlap logic in category: " .. category)
                    return false, "Category overlap: " .. category
                end

                if AA.OverlapSpells["$global_prevention$"] and AA.OverlapSpells["$global_prevention$"].id ~= item.id then
                    AA.debug.spell("Not using [" .. item.name .. "] because global prevention is active.")
                    return false, "Global prevention active"
                end

                AA.OverlapSpells[category] = {
                    id = item.id,
                    timestamp = AA.time
                }
            end
        end

        if not opts.pet then
            if player.channelEmpowered then
                return false, "Channel empowered"
            end

            if castingSpell
                    and not opts.manual
                    and not opts.castableWhileCasting
                    and not opts.ignoreCasting
                    and not opts.castableWhileChanneling
                    and not opts.ignoreChanneling then
                return false, "Already casting"
            end

            local isCastingAndNotAllowed = player.casting
                    and not opts.castableWhileCasting
                    and not opts.ignoreCasting

            local isChannelingAndNotAllowed = player.channeling
                    and not opts.castableWhileChanneling
                    and not opts.ignoreChanneling

            if isCastingAndNotAllowed then
                return false, "Player is casting"
            end

            if isChannelingAndNotAllowed then
                return false, "Player is channeling"
            end
        end

        if (not AA.player.hasControl)
                and (not opts.castableInCC)
                and (not opts.usableInCC)
                and (not opts.ignoreControl)
        then
            return false, "Player lacks control"
        end

        local hasUseSpell = item.spell
        if not hasUseSpell and not opts.ignoreSpell then
            return false, "Item has no usable spell"
        end

        local isUsable = item.usable
        if not item.equipped and not isUsable then
            return false, "Item not usable"
        end

        if not isUsable then
            return false, "Item not usable"
        end

        if not target then
            return true
        end

        item.isItem = true
        local valid, reason = ValidateTarget(item, target, opts)
        if not valid then
            return false, reason
        end

        local movingOption = opts.ignoreMoving or opts.whileMoving or opts.castableWhileMoving
        local canUseWhileMoving = (item.castTimeRaw <= 0)
                or (movingOption and (type(movingOption) ~= "function" or movingOption(item)))
                or AA.spells.castableWhileMoving[item.id]
                or not player.moving
                or player.buffFrom(castWhileMovingBuffs)

        if not canUseWhileMoving then
            return false, "Item has cast time but player is moving"
        end

        local inRange = item.inRange(target, opts)
        if not inRange then
            return false, "Target out of range"
        end

        local hasLoS = opts.ignoreLoS or target.los
        if not hasLoS then
            return false, "Target not in line of sight"
        end

        local faceCheck = AA.bgbot or AA.arenabot or (AA.saved.auto_face_enabled and (opts.face or opts.alwaysFace or opts.autoFace))
        if opts.ignoreFacing
                or spellsFacingNotRequired[item.name]
                or player.facing(target)
        then
            return true
        end

        if faceCheck then
            if faceCheck == "oneWay" then
                return "oneWay"
            end

            return "face"
        end

        return false, "Not facing target"
    end

    itemObj.Use = function(item, target, opts)
        if not opts and target and type(target) == "table" and not target.isEngineObject then
            opts = target
            target = nil
        end

        opts = resolveOptions(opts)

        for i = 1, #item.castHooks do
            item.castHooks[i](item, target)
        end

        for i = 1, #item.castCallbacks do
            item.castCallbacks[i](item)
        end

        local usable, reason = item:Usable(target, opts)
        if not usable then
            return false, reason
        end

        if (opts.stopMoving or ((AA.bgbot or AA.arenabot) and (item.castTimeRaw or 0) > 0)) and not AA.movementLocked then
            local controlTime = AA.spellCastBuffer + minFunc((item.castTime or 0) / 4, 0.30)
            if AA.bgbot or AA.arenabot then
                controlTime = (item.castTime or 0) + AA.spellCastBuffer * 2
            end
            AA.controlMovement(controlTime)
            if not opts.ignoreGCD and item.gcd > 0 then
                AA.SpellQueued = item.id
            end
            opts.stopMoving = nil

            C_Timer.After(0.05, function()
                item:Use(target, opts)
            end)

            return true
        end

        local rotationValue
        if usable == "face" or usable == "oneWay" then
            rotationValue = player.rotation
            target.face()
        end

        UseItemByName(item.id or item.name, (type(target) == "table" and target.pointer or target or ""))
        if usable == "face" then
            player.face(rotationValue)
        end

        if not opts.ignoreGCD and item.gcd > 0 then
            AA.SpellQueued = item.id
        end

        return true
    end

    itemObj.UseAoE = function(item, targetOrX, optionsOrY, z, opts)
        if not opts and type(optionsOrY) == "table" and (z == nil or type(z) ~= "number") then
            opts = optionsOrY
            optionsOrY = nil
        end

        if not opts and targetOrX and type(targetOrX) == "table" and targetOrX.isEngineObject then
            opts = optionsOrY
        end

        local options = resolveOptions(opts)

        local targetUnit
        local targetX, targetY, targetZ

        if targetOrX and optionsOrY and z then
            targetX, targetY, targetZ = targetOrX, optionsOrY, z
        elseif type(targetOrX) == "table" then
            if targetOrX.hp then
                targetUnit = targetOrX
                targetX, targetY, targetZ = targetUnit.position()
            elseif targetOrX.unit then
                targetUnit = targetOrX.unit
                targetX, targetY, targetZ = targetUnit.position()
            elseif targetOrX.position then
                targetX, targetY, targetZ = unpack(targetOrX.position)
            elseif targetOrX.x then
                targetX, targetY, targetZ = targetOrX.x, targetOrX.y, targetOrX.z
            end
        elseif type(targetOrX) == "number" and type(optionsOrY) == "number" and type(z) == "number" then
            targetX, targetY, targetZ = targetOrX, optionsOrY, z
        end

        if not targetX or not targetY or not targetZ then
            return false, "Invalid target coordinates"
        end

        local usable, usableReason = item:Usable(targetUnit, options)
        if not usable then
            return false, usableReason
        end

        if (options.stopMoving or ((AA.bgbot or AA.arenabot) and (item.castTimeRaw or 0) > 0)) and not AA.movementLocked then
            local controlTime = AA.spellCastBuffer + minFunc((item.castTime or 0) / 4, 0.30)
            if AA.bgbot or AA.arenabot then
                controlTime = (item.castTime or 0) + AA.spellCastBuffer * 2
            end
            AA.controlMovement(controlTime)
            if not options.ignoreGCD and item.gcd > 0 then
                AA.SpellQueued = item.id
            end
            options.stopMoving = nil

            C_Timer.After(0.05, function()
                item:UseAoE(targetOrX, optionsOrY, z, options)
            end)

            return true
        end

        local playerX, playerY, playerZ = player.position()
        local distance = AA.Distance(playerX, playerY, playerZ, targetX, targetY, targetZ)
        if not distance then
            AA.debug.spell("invalid distance check in UseAoE, item or object likely doesn't exist", "debug")
            return false, "Invalid distance calculation"
        end

        local range = item['range']
        if not range then
            AA.debug.spell("invalid range check in UseAoE, item likely doesn't exist", "debug")
            return false, "Item has no range value"
        end

        if not options.ignoreRange and distance >= range then
            return false, "Target out of item range"
        end

        local groundX, groundY, groundZ = AA.GroundZ(targetX, targetY, targetZ + 1)
        if not groundX or not groundY or not groundZ then
            return false, "Invalid ground position"
        end

        local zDiff = abs(targetZ - groundZ)
        if zDiff > 3.5 then
            return false, "Position not on valid ground (height difference: " .. zDiff .. ")"
        end

        targetX, targetY, targetZ = groundX, groundY, groundZ

        if not options.ignoreLoS and TraceLine(playerX, playerY, playerZ + 1.7, targetX, targetY, targetZ + 1.7, collisionFlags) ~= 0 then
            return false, "Line of sight blocked to target position"
        end

        for i = 1, #item.castHooks do
            item.castHooks[i](item, targetOrX)
        end

        for i = 1, #item.castCallbacks do
            item.castCallbacks[i](item)
        end

        local rotationValue
        if targetUnit and targetUnit.face and (usable == "face" or usable == "oneWay") then
            rotationValue = player.rotation
            targetUnit.face()
        end

        UseItemByName(item.id or item.name, "")

        if SpellIsTargeting() then
            ClickFunction(targetX, targetY, targetZ)

            if usable == "face" and rotationValue then
                player.face(rotationValue)
            end

            --if not options.ignoreGCD then
            --    AA.SpellQueued = item.id
            --end

            return true
        end

        if usable == "face" and rotationValue then
            player.face(rotationValue)
        end

        --if not options.ignoreGCD then
        --    AA.SpellQueued = item.id
        --end

        return false, "Failed to initiate ground targeting"
    end

    itemObj.SmartAoEPosition = function(item, target, options)
        options = resolveOptions(options)

        if not target then
            return false, "No target provided"
        end

        local diameter = options.diameter or (options.radius and (options.radius * 2))
        if not diameter or diameter <= 0 then
            return false, "No diameter provided for SmartAoE"
        end

        local baseRange = options.range or item.range
        if not baseRange then
            return false, "No range provided for SmartAoE"
        end

        local targetX, targetY, targetZ
        if type(target) == "table" then
            if target.predictPosition then
                if target.exists == false then
                    return false, "Target unit does not exist"
                end
                targetX, targetY, targetZ = target.predictPosition(options.movePredTime or 0)
            elseif target.position then
                targetX, targetY, targetZ = unpack(target.position)
            elseif target.x then
                targetX, targetY, targetZ = target.x, target.y, target.z
            end
        elseif type(target) == "number" then
            return false, "Numeric targets require full coordinate set"
        end

        if not targetX or not targetY or not targetZ then
            return false, "Invalid target position"
        end

        local playerX, playerY, playerZ = player.position()
        local positions = {}

        local diameterModifier = options.reduceDiameter or 0
        diameterModifier = diameterModifier - (options.increaseDiameter or 0)
        local effectiveDiameter = diameter - diameterModifier
        effectiveDiameter = minFunc(diameter, maxFunc(effectiveDiameter, 0)) / 2

        local rangeIncrease = options.rangeIncrease or 0
        local effectiveRange = baseRange + rangeIncrease

        local angleIncrement = twoPI / 16
        local minDist = options.minDist or 0
        local distChecks = options.distChecks or 8

        local entities
        if options.filter then
            entities = {}
            for i = 1, #AA.enemyPets do
                entities[#entities + 1] = AA.enemyPets[i]
            end
            for i = 1, #AA.friends do
                entities[#entities + 1] = AA.friends[i]
            end
        end

        for dist = minDist, effectiveDiameter, (effectiveDiameter - minDist) / distChecks do
            for angle = 0, twoPI, angleIncrement do
                local x, y, z = AA.GroundZ(
                        targetX + (dist * cos(angle)),
                        targetY + (dist * sin(angle)),
                        targetZ + 2
                )

                if x and y and z
                        and (TraceLine(x, y, z + 1.7, playerX, playerY, playerZ + 1.7, collisionFlags) == 0)
                        and (TraceLine(x, y, z + 1.7, targetX, targetY, targetZ + 1.7, collisionFlags) == 0)
                        and (AA.Distance(x, y, z, playerX, playerY, playerZ) < effectiveRange) then

                    if options.useCase == "Hit Only One" then
                        local hitEntities, hitCount, avgDist = AA.EnemiesAroundPoint(x, y, z, diameter, target)
                        if hitCount == 0 then
                            local heightDiff = abs(z - targetZ)
                            if (dist + heightDiff) <= effectiveDiameter then
                                positions[#positions + 1] = { x = x, y = y, z = z, hit = hitEntities, avg = avgDist }
                            end
                        end
                    elseif options.filter and entities then
                        local hitCount = 0
                        local entityCount = 0.000001
                        local totalDist = 0.000001

                        for i = 1, #entities do
                            local entity = entities[i]
                            if entity['visible'] then
                                local entityDist = entity.predictDistanceToPosition(x, y, z, options.movePredTime)
                                local filterResult = options.filter(entity, entityDist, { x, y, z })

                                if filterResult == true then
                                    hitCount = hitCount + 1
                                elseif filterResult then
                                    if entityDist < (effectiveDiameter * 2) then
                                        entityCount = entityCount + 1
                                        totalDist = totalDist + entityDist
                                    end
                                end
                            end
                        end

                        local avgDist = totalDist / entityCount
                        positions[#positions + 1] = { x = x, y = y, z = z, hit = hitCount, avg = avgDist }
                    else
                        positions[#positions + 1] = { x = x, y = y, z = z, dist = dist }
                    end
                end
            end
        end

        if #positions == 0 then
            return false, "No valid positions found"
        end

        local best
        if options.useCase == "Hit Only One" or options.filter then
            if options.sort then
                options.sort(positions)
            elseif options.minHit then
                table.sort(positions, function(a, b)
                    return (a.hit > b.hit) or ((a.hit == b.hit) and (a.avg < b.avg))
                end)
            else
                table.sort(positions, function(a, b)
                    return (a.hit < b.hit) or ((a.hit == b.hit) and (a.avg > b.avg))
                end)
            end

            best = positions[1]

            if options.minHit and options.maxHit then
                if (best.hit < options.minHit) or (best.hit > options.maxHit) then
                    return false, "Best position does not meet hit constraints"
                end
            end
        elseif options.sort then
            options.sort(positions)
            best = positions[1]
        else
            table.sort(positions, function(a, b)
                return a.dist < b.dist
            end)
            best = positions[1]
        end

        if not best then
            return false, "No suitable position selected"
        end

        return best.x, best.y, best.z, best.hit
    end

    itemObj.UseEdgePosition = function(item, target, options)
        return item:SmartAoEPosition(target, options)
    end

    itemObj.SmartAoE = function(item, target, options)
        options = resolveOptions(options)

        if options.debug then
            initOptions.debug = options.debug
        end

        local usable, usableReason = item:Usable(target, options)
        if not usable then
            return false, usableReason
        end

        local x, y, z, additional = item:SmartAoEPosition(target, options)
        if not x then
            return false, y or "Failed to calculate AoE position"
        end

        local success, reason = item:UseAoE(x, y, z, options)
        if success then
            return success, reason or additional
        end

        return false, reason or additional
    end

    itemObj.UseEdge = itemObj.SmartAoE

    tinsert(AA.ItemObjects, itemObj)
    if useCache and cacheKey then
        itemsByKey[cacheKey] = itemObj
    end
    return itemObj
end

AA.MagicSpell = AA.Spell(61304, {
    damage = "magic",
    ignoreFacing = true,
    range = 45,
    ignoreCasting = true,
    ignoreChanneling = true,
    ignoreGCD = true,
    ignoreControl = true,
    targeted = false
})

AA.PhysicalSpell = AA.Spell(61304, {
    damage = "physical",
    ignoreFacing = true,
    range = 45,
    ignoreCasting = true,
    ignoreChanneling = true,
    ignoreGCD = true,
    ignoreControl = true,
    targeted = false
})

AA.clearSpellCaches = function()
    for _, spell in ipairs(AA.SpellObjects or {}) do
        spell:ClearCache()
    end

    for _, item in ipairs(AA.ItemObjects or {}) do
        item:ClearCache()
    end
end

AA.updateItemPointers = function()
    for _, item in ipairs(AA.ItemObjects or {}) do
        item:forceUpdate()
    end
end

AA.onEvent(AA.updateItemPointers, "PLAYER_EQUIPMENT_CHANGED")
AA.onEvent(AA.updateItemPointers, "BAG_UPDATE_DELAYED")
