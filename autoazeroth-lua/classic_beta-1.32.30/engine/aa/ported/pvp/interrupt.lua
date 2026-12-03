-- PORTED TO AA -- aa/ported/pvp/interrupt.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/pvp/interrupt.lua.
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

local UnitGUID = UnitGUID

local activeInterrupts = {}

local trustedEvadeSpells = {
    [AA.id.spell.CYCLONE] = { dr = AA.id.dr.CYCLONE },
    [AA.id.spell.MIND_CONTROL] = { dr = AA.id.dr.MC },

    [AA.id.spell.SHADOWFURY] = { dr = AA.id.dr.STUN },
    [AA.id.spell.WAR_STOMP] = { dr = AA.id.dr.STUN },

    [AA.id.spell.MASS_POLYMORPH] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_1] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_2] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_3] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_4] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_5] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_6] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_7] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_8] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_9] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_10] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_11] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_12] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_13] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_14] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_15] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_16] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.POLYMORPH_17] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_1] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_2] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_3] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_4] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_5] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_6] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_7] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_8] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.HEX_9] = { bcc = true, dr = AA.id.dr.POLY },
    [AA.id.spell.REPENTANCE] = { bcc = true, dr = AA.id.dr.POLY },

    [AA.id.spell.SCARE_BEAST] = { bcc = true, dr = AA.id.dr.FEAR },
    [AA.id.spell.FEAR] = { bcc = true, dr = AA.id.dr.FEAR },
    [AA.id.spell.FEAR_2] = { bcc = true, dr = AA.id.dr.FEAR },
    [AA.id.spell.FEAR_3] = { bcc = true, dr = AA.id.dr.FEAR },
    [AA.id.spell.TURN_EVIL] = { bcc = true, dr = AA.id.dr.FEAR },
    [AA.id.spell.PSYCHIC_TERROR] = { bcc = true, dr = AA.id.dr.FEAR },

    [AA.id.spell.SLEEP_WALK] = { bcc = true, dr = AA.id.dr.DISORIENT },
    [AA.id.spell.SEDUCTION] = { bcc = true, dr = AA.id.dr.DISORIENT },
    [AA.id.spell.HIBERNATE] = { bcc = true, dr = AA.id.dr.DISORIENT },
    [AA.id.spell.MESMERIZE] = { bcc = true, dr = AA.id.dr.DISORIENT },
}

local function trustedPartyCanEvade(interrupt)
    local spellCfg = trustedEvadeSpells[interrupt.spellID]
    if not spellCfg then
        return
    end

    local target = interrupt.enemy.castTarget
    if not target or not target.exists then
        return
    end

    if target.isUnit(AA.player) then
        return
    end

    local trusted = AA.saved.pvp_trusted_evade_party
    if not trusted then
        return
    end

    local trustedTarget = (trusted.party1 and target.isUnit(AA.party1))
            or (trusted.party2 and target.isUnit(AA.party2))
            or (trusted.party3 and target.isUnit(AA.party3))

    if not trustedTarget then
        return
    end

    if target.ccRemains > AA.buffer then
        return
    end

    local classID = target.class3
    if classID == AA.id.class.PRIEST then
        if target.cooldown(AA.id.spell.FADE) <= 0 then
            return target
        end

        if spellCfg.bcc and target.cooldown(AA.id.spell.SHADOW_WORD_DEATH) <= 0 then
            return target
        end
    end

    if classID == AA.id.class.HUNTER then
        if target.cooldown(AA.id.spell.FEIGN_DEATH) <= 0 then
            return target
        end
    end

    if classID == AA.id.class.DRUID and spellCfg.dr == AA.id.dr.POLY then
        return target
    end

    if classID == AA.id.class.DEMON_HUNTER then
        if target.cooldown(AA.id.spell.VENGEFUL_RETREAT) <= 0 then
            return target
        end
    end
end

local function sort(interrupts)
    if not interrupts or #interrupts == 0 then
        return interrupts
    end

    table.sort(interrupts, function(a, b)
        if a.ccOnly and not b.ccOnly then
            return true
        elseif not a.ccOnly and b.ccOnly then
            return false
        end

        local aCastOnHealer = false
        local bCastOnHealer = false

        if a.type == "cc" and a.enemy.castTarget and a.enemy.castTarget.exists then
            if AA.player.healer and a.enemy.castTarget.guid == AA.player.guid then
                aCastOnHealer = true
            elseif AA.healer and AA.healer.exists and a.enemy.castTarget.guid == AA.healer.guid then
                aCastOnHealer = true
            end
        end

        if b.type == "cc" and b.enemy.castTarget and b.enemy.castTarget.exists then
            if AA.player.healer and b.enemy.castTarget.guid == AA.player.guid then
                bCastOnHealer = true
            elseif AA.healer and AA.healer.exists and b.enemy.castTarget.guid == AA.healer.guid then
                bCastOnHealer = true
            end
        end

        if aCastOnHealer and not bCastOnHealer then
            return true
        elseif not aCastOnHealer and bCastOnHealer then
            return false
        end

        if AA.fgroup.danger() then
            local aIsDamage = a.type == "damage" or a.type == "offensive"
            local bIsDamage = b.type == "damage" or b.type == "offensive"

            if aIsDamage and not bIsDamage then
                return true
            elseif not aIsDamage and bIsDamage then
                return false
            end
        end

        if a.channel and not b.channel then
            return true
        elseif not a.channel and b.channel then
            return false
        end

        if a.enemy.healer and not b.enemy.healer then
            return true
        elseif not a.enemy.healer and b.enemy.healer then
            return false
        end

        return a.enemy.castRemains < b.enemy.castRemains
    end)

    return interrupts
end

AA.PvpInterrupts = function()
    if not AA.saved.pvp_interrupts_enabled then
        return
    end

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
        local shouldRemove = false

        local generalKick = AA.saved.general_kick
        if generalKick and not generalKick[interrupt.type] then
            shouldRemove = true
            AA.debug.interrupt("[PVP INTERRUPT] Removed: " .. interrupt.spellName .. " - category '" .. interrupt.type .. "' disabled in config.")
        elseif not enemy.channel and not enemy.casting then
            shouldRemove = true
            AA.debug.interrupt("[PVP INTERRUPT] Removed: " .. interrupt.spellName .. " - not casting anymore.")
        elseif (interrupt.type == "beneficial" or interrupt.type == "heal") and not interrupt.skipHealerCheck and not enemy.healer then
            shouldRemove = true
            AA.debug.interrupt("[PVP INTERRUPT] Removed: " .. interrupt.spellName .. " - " .. interrupt.type .. " and not healer.")
        elseif interrupt.type == "damage" and enemy.healer then
            shouldRemove = true
            AA.debug.interrupt("[PVP INTERRUPT] Removed: " .. interrupt.spellName .. " - damage spell from healer.")
        else
            local trustedTarget = trustedPartyCanEvade(interrupt)
            if trustedTarget then
                shouldRemove = true
                AA.debug.interrupt("[PVP INTERRUPT] Removed: " .. interrupt.spellName .. " - trusted party can evade.")
                local casterName = trustedTarget.name or AA.t("party_member")
                AA.alert(AA.colors.green .. string.format(AA.t("alert_trusting_party"), casterName), interrupt.spellID)
            end
        end

        if not shouldRemove then
            local target = enemy.castTarget
            if target and target.exists then
                if (interrupt.type == "damage" or interrupt.type == "offensive") then
                    if enemy.damageType == "magic" and target.magicDamageImmunityRemains > (enemy.castRemains or 0) then
                        shouldRemove = true
                        AA.debug.interrupt("[PVP INTERRUPT] Removed: " .. interrupt.spellName .. " - immune magic.")
                    elseif enemy.damageType == "physical" and target.physicalDamageImmunityRemains > (enemy.castRemains or 0) then
                        shouldRemove = true
                        AA.debug.interrupt("[PVP INTERRUPT] Removed: " .. interrupt.spellName .. " - immune physical.")
                    elseif target.magicDamageImmunityRemains > (enemy.castRemains or 0)
                            or target.physicalDamageImmunityRemains > (enemy.castRemains or 0) then
                        shouldRemove = true
                        AA.debug.interrupt("[PVP INTERRUPT] Removed: " .. interrupt.spellName .. " - immune mixed.")
                    end
                end
                if interrupt.type == "cc" and not (interrupt.channel and enemy.channeling) then
                    if target.ccImmunityRemains > (enemy.castRemains or 0) then
                        shouldRemove = true
                        AA.debug.interrupt("[PVP INTERRUPT] Removed: " .. interrupt.spellName .. " - immune cc.")
                    elseif interrupt.dr and target.drImmune({ timeAhead = enemy.castRemains - AA.buffer, dr = interrupt.dr }) then
                        shouldRemove = true
                        AA.debug.interrupt("[PVP INTERRUPT] Removed: " .. interrupt.spellName .. " - DR immune.")
                    end
                end
            end
        end

        if shouldRemove then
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
        local baseDelay = AA.saved.general_interrupt_cast_delay or 0.4

        local totalCastTime = enemy.casting and enemy.castTime or (enemy.channel and enemy.channelTime or 0)

        local interruptThreshold
        if totalCastTime > 0 and totalCastTime < baseDelay + 0.1 then
            interruptThreshold = totalCastTime - AA.buffer
        else
            interruptThreshold = AA.delay(baseDelay - 0.1, baseDelay + 0.1).now
            local heldThreshold = AA.KickTiming and AA.KickTiming:Threshold(enemy, baseDelay, interrupt)
            if heldThreshold then
                interruptThreshold = heldThreshold
            end
        end

        local castingChannel = interrupt.channel and enemy.casting and not enemy.channeling or false
        local castTarget = enemy.castTarget
        AA.debug.default("[PVP INTERRUPT] Threshold: " .. interruptThreshold .. " - " .. interrupt.spellName)
        if castingChannel and interrupt.spellID == 605 and castTarget and castTarget.exists and castTarget.isUnit(AA.player) and enemy.castTimeComplete >= interruptThreshold then
            -- Special case handling for MC casting on AA.player
            table.insert(filteredInterrupts, interrupt)
        elseif interrupt.channel and not enemy.channeling then
            -- skip: channel spell not casting or channeling
        elseif interrupt.channel and enemy.channeling and enemy.channelTimeComplete >= interruptThreshold then
            table.insert(filteredInterrupts, interrupt)
        elseif enemy.castTimeComplete >= interruptThreshold then
            table.insert(filteredInterrupts, interrupt)
        end
    end

    if #filteredInterrupts == 0 then
        return false
    end

    return sort(filteredInterrupts)
end
AA.PVPInterrupts = AA.PvpInterrupts
AA.PvPInterrupts = AA.PvpInterrupts

local spellConditions = {
    [AA.id.spell.ULTIMATE_PENITENCE] = function(source)
        if source.buff(AA.id.spell.ULTIMATE_PENITENCE) then
            return false
        end
        return true
    end,
    [AA.id.spell.FLASH_HEAL] = function(source)
        return source.specID ~= AA.id.spec.DISCIPLINE
    end
}

local function handleSpellcastEndEvent(_, event, unitID, __2, spellID)
    if not unitID then
        return
    end

    local guid = UnitGUID(unitID)
    if not guid then
        return
    end

    local interrupt = activeInterrupts[guid]
    if not interrupt then
        return
    end

    if spellID and interrupt.spellID and spellID ~= interrupt.spellID then
        return
    end

    if event == "UNIT_SPELLCAST_SUCCEEDED" and (interrupt.channel or interrupt.enemy.channel) then
        return
    end

    activeInterrupts[guid] = nil
    AA.debug.interrupt("[PVP INTERRUPT] Removed: " .. (interrupt.spellName or "unknown") .. " - stopped via " .. event .. ".")
end

AA.onEvent(handleSpellcastEndEvent, "UNIT_SPELLCAST_STOP")
AA.onEvent(handleSpellcastEndEvent, "UNIT_SPELLCAST_CHANNEL_STOP")
AA.onEvent(handleSpellcastEndEvent, "UNIT_SPELLCAST_FAILED")
AA.onEvent(handleSpellcastEndEvent, "UNIT_SPELLCAST_FAILED_QUIET")
AA.onEvent(handleSpellcastEndEvent, "UNIT_SPELLCAST_INTERRUPTED")
AA.onEvent(handleSpellcastEndEvent, "UNIT_SPELLCAST_SUCCEEDED")
if AA.retail then
    AA.onEvent(handleSpellcastEndEvent, "UNIT_SPELLCAST_EMPOWER_STOP")
end

AA.onEvent(function(info, event, source, dest)
    if event == "SPELL_CAST_START" or event == "SPELL_CAST_SUCCESS" or event == "SPELL_EMPOWER_START" then
        if not source.guid then
            return
        end

        if not source.enemy then
            return
        end

        if not AA.arena
                and source.dist > AA.player.range() then
            return
        end

        local spellID, spellName = select(12, unpack(info))
        local spellInfo = AA.GetList("pvp_interrupts")[spellID]
        if not spellInfo then
            return
        end

        if event == "SPELL_CAST_SUCCESS" and not spellInfo.channel then
            return
        end

        local condition = spellConditions[spellID]
        if condition and not condition(source) then
            AA.debug.interrupt("[PVP INTERRUPT] Skipped: " .. spellName .. " - condition not met")
            return
        end

        local school = spellInfo.school
        if source.specID == AA.id.spec.DISCIPLINE
                and source.used({ 450215, 450405 })
                and spellID ~= 450215
                and spellID ~= 450405
        then
            return
        end

        activeInterrupts[source.guid] = {
            enemy = source,
            type = spellInfo.type,
            moving = spellInfo.moving,
            channel = spellInfo.channel,
            ccOnly = spellInfo.ccOnly,
            skipHealerCheck = spellInfo.skipHealerCheck,
            spellName = spellName,
            spellID = spellID,
            castTarget = false,
            castingChannel = false,
            dr = spellInfo.dr,
            school = school
        }

        AA.debug.interrupt("[PVP INTERRUPT] Detected interrupt: " .. spellName .. "-" .. tostring(source.castTarget and source.castTarget.name or "no_target"))
    end
end)
