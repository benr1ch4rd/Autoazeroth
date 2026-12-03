-- PORTED TO AA -- aa/ported/objects/has-talent.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/has-talent.lua.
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

local GetSpellInfo = AA.dep.GetSpellInfo
local IsPlayerSpell = IsPlayerSpell

local function hasTalent(unit, talent)
    if not unit or not unit.exists then
        return false
    end

    if unit.enemy then
        return unit.used(talent, 300)
    end

    if not AA.retail then
        if AA.player.isUnit(unit) then
            local spellId = talent
            if type(talent) == "string" then
                local name, _, __2, __3, __4, __5, id = GetSpellInfo(talent)
                spellId = id or spellId
            end

            if type(spellId) == "number" then
                return IsPlayerSpell(spellId) and true or false
            end
        end

        return false
    end

    local inspectData = AA.inspectCache[unit.guid]
    if not inspectData or not inspectData.talents then
        AA.debug.object("Checking talents on not cached unit: " .. tostring(unit.name))
        AA.queueInspect(unit.guid)
        return false
    end

    local talentKey = (type(talent) == "string") and talent:lower() or talent
    return inspectData.talents[talentKey] or false
end
AA.addObjectFunction("hasTalent", hasTalent)
