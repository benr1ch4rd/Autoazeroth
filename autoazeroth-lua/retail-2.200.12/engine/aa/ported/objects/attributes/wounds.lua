-- PORTED TO AA -- aa/ported/objects/attributes/wounds.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/wounds.lua.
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

local pairs = pairs
local tostring = tostring
local max = math.max

local woundsDebuffs = {
    [AA.id.spell.SLAUGHTERHOUSE] = { name = "Slaughterhouse", reduction = 3, maxStacks = 12, stacking = true, class = AA.id.class.WARRIOR },

    [AA.id.spell.WOUND_POISON] = { name = "Wound Poison", reduction = 4, maxStacks = 5, stacking = true, class = AA.id.class.ROGUE },
    [AA.id.spell.SHIV] = { name = "Shiv", reduction = 30, class = AA.id.class.ROGUE },
    [AA.id.spell.SHIV_2] = { name = "Shiv 2", reduction = 30, class = AA.id.class.ROGUE },
    [AA.id.spell.BLACKJACK] = { name = "Blackjack", reduction = 30, class = AA.id.class.ROGUE },

    [AA.id.spell.MORTAL_DANCE] = { name = "Mortal Dance", reduction = 50, class = AA.id.class.DEMON_HUNTER },

    [AA.id.spell.VIPER_VENOM] = { name = "Viper Venom", reduction = 20, class = AA.id.class.HUNTER },

    [AA.id.spell.LEGION_STRIKE] = { name = "Legion Strike", reduction = 20, class = AA.id.class.WARLOCK },
    [AA.id.spell.FEL_FISSURE] = { name = "Fel Fissure", reduction = 25, class = AA.id.class.WARLOCK },
    [AA.id.spell.SOUL_RIP] = { name = "Soul Rip", reduction = 25, class = AA.id.class.WARLOCK },

    [AA.id.spell.PSYFIEND] = { name = "Psyfiend", reduction = 50, class = AA.id.class.PRIEST },

    [AA.id.spell.MORTAL_WOUNDS] = { name = "Mortal Wounds", reduction = 25 },
}

local function wounds(unit)
    if not unit or not unit.player then
        return { total = 0, reduction = 0, debuff = nil, remains = 0 }
    end

    local result = {
        total = 0,
        reduction = 0,
        remains = 0,
        spellID = nil,
        spellName = nil,
    }

    for spellID, debuffInfo in pairs(woundsDebuffs) do
        if not debuffInfo.class or (debuffInfo.class and AA.player.fightingWith(debuffInfo.class)) then
            local debuffRemains = unit.debuffRemains(spellID)
            if debuffRemains > 0 then
                result.total = result.total + 1

                local stacks = debuffInfo.stacking and unit.debuffStacks(spellID) or 1
                local effectiveReduction = debuffInfo.reduction * stacks

                AA.debug.spell("[HRD] Class debuff on: " .. unit.name .. " - " .. debuffInfo.name ..
                        " - Reduction: " .. tostring(effectiveReduction) ..
                        (debuffInfo.stacking and " (" .. tostring(debuffInfo.reduction) .. " x " .. tostring(stacks) .. " stacks)" or ""))

                if effectiveReduction > result.reduction then
                    result.reduction = effectiveReduction
                    result.spellID = spellID
                    result.spellName = debuffInfo.name
                    result.remains = debuffRemains
                elseif effectiveReduction == result.reduction and debuffRemains > result.remains then
                    result.spellID = spellID
                    result.spellName = debuffInfo.name
                    result.remains = debuffRemains
                end
            end
        end
    end

    return result
end
local woundsCache = AA.cch:new(10, wounds)
AA.addObjectAttribute("wounds", woundsCache)

local function shouldWaitWounds(unit)
    if not unit or unit.hpa < 25 then
        return false
    end

    local healingReduction = unit.wounds
    if not healingReduction or healingReduction.reduction <= 0 then
        return false
    end

    local maxWaitTime = 0

    if healingReduction.reduction >= 50 then
        maxWaitTime = max(0, (unit.hpa - 25) / 75 * 8)
    elseif healingReduction.reduction >= 25 then
        maxWaitTime = max(0, (unit.hpa - 40) / 60 * 5)
    else
        maxWaitTime = max(0, (unit.hpa - 60) / 40 * 3)
    end

    if AA.fgroup.danger() then
        maxWaitTime = maxWaitTime * 0.7
    end

    if unit.hpa < 70 and healingReduction.remains > 0 and healingReduction.remains <= maxWaitTime then
        AA.debug.spell("[HRD] waitTime: " .. maxWaitTime)
        AA.alert("Waiting for " .. healingReduction.spellName .. " to expire!",
                healingReduction.spellID)
        return true
    end

    return false
end
AA.addObjectFunction("shouldWaitWounds", shouldWaitWounds)
