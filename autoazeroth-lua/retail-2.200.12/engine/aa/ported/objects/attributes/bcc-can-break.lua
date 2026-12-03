-- PORTED TO AA -- aa/ported/objects/attributes/bcc-can-break.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/bcc-can-break.lua.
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

local function hasAttackers(unit, options)
    options = options or {}

    local bcc = options.bcc
    local dontCountSelf = options.dontCountSelf

    if bcc then
        if unit.specID == AA.id.spec.HOLY_PALADIN
                and (unit.used(AA.id.spell.BLESSING_OF_SACRIFICE, 12) or unit.used(AA.id.spell.ULTIMATE_SACRIFICE, 6)) then
            return true
        end

        if unit.class3 == AA.id.class.PRIEST
                and unit.used(AA.id.spell.SHADOW_WORD_DEATH, 1) then
            return true
        end

        if unit.inAoEDamage() then
            return true
        end
    end

    local attackers = unit.attackers({ shallow = true, dontCountSelf = dontCountSelf })
    if attackers.total >= 2 then
        return true
    end

    if not dontCountSelf
            and not AA.player.healer
            and AA.target.isUnit(unit)
            and AA.target.isUnit(AA.bet) then
        return true
    end

    if attackers.cds > 0 then
        return true
    end

    if #AA.fgroup >= 3 then
        if attackers.total > 0 and unit.damageReceived(3) > 40 then
            return true
        end

        local foundMelee = AA.group.find(function(friend)
            if not AA.arena
                    and friend.dist > 40 then
                return
            end

            return friend.melee
        end)
        if foundMelee then
            return attackers.melee > 0 or attackers.total > 1
        end
    end

    return attackers.total > 0
end

local function hasAttackersKeyFunc(unit, options)
    local key = unit.guid or "unknown"
    if options and type(options) == "table" then
        if options.bcc then
            key = key .. "_bcc"
        end
        if options.dontCountSelf then
            key = key .. "_dcs"
        end
    end
    return key
end

local hasAttackersCache = AA.cch:new(3, hasAttackers, hasAttackersKeyFunc)
AA.addObjectFunction("hasAttackers", hasAttackersCache)
