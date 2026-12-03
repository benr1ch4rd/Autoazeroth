-- PORTED TO AA -- aa/ported/pve/interrupt.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/pve/interrupt.lua.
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

local function getPveInterrupts()
    return AA.GetList("pve_interrupts") or {}
end

local activeInterrupts = {}

AA.PveInterrupts = function()
    local hasInterrupts = false
    for _ in pairs(activeInterrupts) do
        hasInterrupts = true
        break
    end

    if not hasInterrupts then
        return false
    end

    local toRemove = {}

    for guid, interrupt in pairs(activeInterrupts) do
        local enemy = interrupt.enemy
        if not enemy.channel and not enemy.casting then
            table.insert(toRemove, guid)
        end
    end

    for _, guid in ipairs(toRemove) do
        activeInterrupts[guid] = nil
    end

    hasInterrupts = false
    for _ in pairs(activeInterrupts) do
        hasInterrupts = true
        break
    end

    if not hasInterrupts then
        return false
    end

    local filteredInterrupts = {}
    for guid, interrupt in pairs(activeInterrupts) do
        local enemy = interrupt.enemy
        local readyAt = AA.KickTiming and AA.KickTiming:Threshold(enemy, 0.3, interrupt) or 0.3
        if enemy.castTimeComplete >= readyAt and enemy.los then
            table.insert(filteredInterrupts, interrupt)
        end
    end

    if #filteredInterrupts == 0 then
        return false
    end

    return filteredInterrupts
end
AA.PVEInterrupts = AA.PveInterrupts
AA.PvEInterrupts = AA.PveInterrupts

AA.onEvent(function(info, event, source, dest)
    if event == "SPELL_CAST_START" or event == "SPELL_CAST_SUCCESS" then
        if not source.guid then
            return
        end

        if not source.enemy then
            return
        end

        if source.dist > AA.player.range() then
            return
        end

        if event == "SPELL_CAST_SUCCESS"
                and not source.channel then
            return
        end

        local spellID, spellName = select(12, unpack(info))
        local spellInfo = getPveInterrupts()[spellID]
        if not spellInfo then
            return
        end

        if spellInfo.condition and not spellInfo.condition(source) then
            AA.debug.interrupt("[PVE INTERRUPT] Skipped: " .. spellName .. " - condition not met")
            return
        end

        local isCasting = source.casting
        local isChannel = source.channel
        local castInterruptible = isCasting and source.castInterruptible
        local channelInterruptible = isChannel and source.channelInterruptible
        local canKick = (isCasting and castInterruptible) or (isChannel and channelInterruptible)

        local computedType
        if source.immuneCC then
            computedType = canKick and "kick" or nil
        else
            computedType = canKick and "all" or "cc"
        end

        if not computedType then
            return
        end

        activeInterrupts[source.guid] = {
            enemy = source,
            type = computedType,
            spellName = spellName,
            spellID = spellID,
            isChannel = isChannel
        }

        AA.debug.interrupt("[PVE INTERRUPT] Detected: " .. spellName .. "-" .. tostring(source.castTarget and source.castTarget.name or "no_target") .. "-" .. computedType)
    end
end)

local spellCastInterruptSpells = {
    -- force stop to not get interrupted for x sec
    [339415] = { stop = true },
    [427609] = { stop = true },
    [1235326] = { stop = true }, -- Disrupting Speech / Halls of Atonement
    [AA.id.spell.INTERRUPTING_ROAR] = { stop = true },


    [434252] = { stop = false },
    [272662] = { stop = false },
    [AA.id.spell.TENDERIZE_CINDERBREW] = { stop = false },
    [AA.id.spell.STATIC_PULSE] = { stop = false },
    [AA.id.spell.MASSIVE_STOMP] = { stop = false },
}

AA.onEvent(function(info, event, source, dest)
    if event == "SPELL_CAST_START" then
        if not source.guid then
            return
        end

        if not source.enemy then
            return
        end

        if source.dist > AA.player.range() then
            return
        end

        local spellID, spellName = select(12, unpack(info))
        local spellInfo = spellCastInterruptSpells[spellID]
        if not spellInfo then
            return
        end

        if spellInfo.stop then
            local after = source.castRemains - AA.buffer
            if after < 0 then
                after = 0
            end
            C_Timer.After(after, function()
                AA.StopCasting()
            end)
        end

        AA.shouldNotMidCastAt(source.castRemains)
        AA.debug.interrupt("[PVE SPELL CASTING INTERRUPT] Detected: " .. spellName .. "-" .. tostring(source.castTarget and source.castTarget.name or "no_target"))
    end
end)
