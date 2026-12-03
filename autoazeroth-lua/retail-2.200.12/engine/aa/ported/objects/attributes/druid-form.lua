-- PORTED TO AA -- aa/ported/objects/attributes/druid-form.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/druid-form.lua.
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

local druidForm = function(unit)
    if unit.class3 ~= AA.id.class.DRUID then
        return false
    end

    if unit.form then
        if not AA.retail then
            if unit.form == 1 then
                return "bear"
            elseif unit.form == 2 then
                return "aquatic"
            elseif unit.form == 3 then
                return "cat"
            elseif unit.form == 4 then
                return "travel"
            elseif unit.form == 5 then
                return "swift"
            end

            return false
        end

        if unit.form == 1 then
            return "bear"
        elseif unit.form == 2 then
            return "cat"
        elseif unit.form == 3 then
            return "travel"
        elseif unit.form == 4 then
            return AA.player.healer and "tree" or "moonkin"
        elseif unit.form == 5 then
            return "moonkin"
        end

        if AA.player.buff(AA.id.spell.ANCIENT_OF_LORE) then
            return "tree"
        end

        return false
    end

    if unit.buff(768) then
        return "cat"
    elseif unit.buff(5487) then
        return "bear"
    elseif unit.buff(24858) or unit.buff(197625) then
        return "moonkin"
    elseif unit.buff(114282) then
        return "treant"
    elseif unit.buff(117679) or unit.buff(33891) then
        return "tree"
    elseif unit.buff(783) then
        return "travel"
    end

    return false
end
AA.addObjectAttribute("druidForm", druidForm)
