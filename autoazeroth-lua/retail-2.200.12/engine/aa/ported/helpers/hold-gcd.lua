-- PORTED TO AA -- aa/ported/helpers/hold-gcd.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/hold-gcd.lua.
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

local type = type
local ipairs = ipairs

local defaultMaxAttempts = 2
local defaultWindow = 5
local defaultCooldown = 5

local holdGCDAttempts = 0
local holdGCDWindowStart = 0
local holdGCDDisabledUntil = 0

local perSpellAttempts = {}
local perSpellWindowStart = {}
local perSpellDisabledUntil = {}

local holdGCD_mainSpellId
local holdGCD_mainSpellHoldFor
local holdGCD_otherSpellIds

AA.holdGCD = function(mainSpellId, seconds, otherSpellIds, options)
    if not seconds or seconds <= 0 then
        AA.printDev("Cannot hold GCD. 'seconds' param is invalid function(mainSpellId, seconds, otherSpellIds).")
        return
    end

    local cachedSpell = AA.Spell(mainSpellId, { cache = true })
    if not cachedSpell.known then
        cachedSpell = AA.Item(mainSpellId, { cache = true })
    end

    if not cachedSpell then
        AA.printDev("Cannot hold GCD for a spell that you don't have an object for.")
        return
    elseif cachedSpell.gcd == 0 then
        return
    elseif cachedSpell.cd > AA.gcd then
        return
    end

    if holdGCD_mainSpellId then
        if (holdGCD_mainSpellHoldFor <= AA.spellCastBuffer * 2 and seconds <= AA.spellCastBuffer * 2)
                or holdGCD_mainSpellHoldFor > AA.spellCastBuffer * 2 then
            return
        end
    end

    if cachedSpell.spell then
        mainSpellId = cachedSpell.spell
    end

    options = options or {}

    defaultMaxAttempts = AA.player.healer and 3 or 2
    local maxAttempts = options.maxAttempts or defaultMaxAttempts
    local window = options.window or defaultWindow
    local cooldown = options.cooldown or defaultCooldown

    if seconds > AA.spellCastBuffer * 2 then
        local now = AA.time
        local usePerSpell = options.perSpellAttempts or false

        if usePerSpell then
            perSpellAttempts[mainSpellId] = perSpellAttempts[mainSpellId] or 0
            perSpellWindowStart[mainSpellId] = perSpellWindowStart[mainSpellId] or 0
            perSpellDisabledUntil[mainSpellId] = perSpellDisabledUntil[mainSpellId] or 0

            if now < perSpellDisabledUntil[mainSpellId] then
                AA.debug.spell("[PS] Hold GCD for " .. cachedSpell.name .. " is on cooldown until " .. perSpellDisabledUntil[mainSpellId])
                return
            end

            if now - perSpellWindowStart[mainSpellId] > window then
                perSpellAttempts[mainSpellId] = 0
                perSpellWindowStart[mainSpellId] = now
            end

            if perSpellAttempts[mainSpellId] >= maxAttempts then
                AA.debug.spell("[PS] Maximum hold GCD attempts reached for " .. cachedSpell.name .. ". Disabling hold GCD for cooldown period.")
                perSpellDisabledUntil[mainSpellId] = now + cooldown
                return
            end

            perSpellAttempts[mainSpellId] = perSpellAttempts[mainSpellId] + 1
            AA.debug.spell("[PS] Hold GCD for " .. cachedSpell.name .. " (" .. tostring(seconds) .. "s) - attempt " .. perSpellAttempts[mainSpellId] .. "/" .. maxAttempts)
        else
            if now < holdGCDDisabledUntil then
                AA.debug.spell("Hold GCD is on cooldown until " .. holdGCDDisabledUntil)
                return
            end

            if now - holdGCDWindowStart > window then
                holdGCDAttempts = 0
                holdGCDWindowStart = now
            end

            if holdGCDAttempts >= maxAttempts then
                AA.debug.spell("Maximum hold GCD attempts reached. Disabling hold GCD for cooldown period.")
                holdGCDDisabledUntil = now + cooldown
                return
            end

            holdGCDAttempts = holdGCDAttempts + 1
            AA.debug.spell("Hold GCD for " .. tostring(seconds) .. " - attempt " .. holdGCDAttempts .. "/" .. maxAttempts)
        end
    end

    holdGCD_mainSpellId = mainSpellId
    holdGCD_mainSpellHoldFor = seconds
    holdGCD_otherSpellIds = {}

    if otherSpellIds then
        if type(otherSpellIds) == "table" then
            for _, id in ipairs(otherSpellIds) do
                holdGCD_otherSpellIds[id] = true
            end
        else
            holdGCD_otherSpellIds[otherSpellIds] = true
        end
    end

    AA.debug.spell("Holding GCD for spell: " .. cachedSpell.name)

    AA.After(seconds, function()
        AA.cancelHoldGCD(mainSpellId)
    end, "holdGCD_" .. mainSpellId)
end

AA.cancelHoldGCD = function(spellId)
    if not holdGCD_mainSpellId then
        return
    end

    if spellId and holdGCD_mainSpellId ~= spellId then
        return
    end

    holdGCD_mainSpellId = nil
    holdGCD_otherSpellIds = nil
    holdGCD_mainSpellHoldFor = nil
    AA.debug.spell("Hold GCD cancelled")
end

AA.holdGCD_canCast = function(spellId)
    if not holdGCD_mainSpellId then
        return true
    end

    if spellId == holdGCD_mainSpellId then
        return true
    end

    if holdGCD_otherSpellIds and holdGCD_otherSpellIds[spellId] then
        return true
    end

    return false
end

AA.onTick(function()
    if not holdGCD_mainSpellId then
        return true
    end

    if AA.player.used(holdGCD_mainSpellId, 2)
            or AA.player.castID == holdGCD_mainSpellId
            or AA.player.channelID == holdGCD_mainSpellId then
        AA.cancelHoldGCD()
    end
end)
