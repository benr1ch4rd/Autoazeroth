-- PORTED TO AA -- aa/ported/helpers/pickup-flag.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/pickup-flag.lua.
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

local objectsToInteract = {
    [187432] = {
        condition = function()
            return true
        end
    },
    [187433] = {
        condition = function()
            return true
        end
    },
    [227740] = {
        condition = function()
            return true
        end
    },
    [227741] = {
        condition = function()
            return true
        end
    },
    [328419] = {
        condition = function()
            return true
        end
    },
    [328417] = {
        condition = function()
            return true
        end
    },
    [367129] = {
        condition = function()
            return true
        end
    },
}

local interact = function()
    AA.objects.loop(function(object)
        local data = objectsToInteract[object.id]
        if not data then
            return
        end

        if data.condition and not data.condition() then
            return
        end

        if object.distLiteral > 8 then
            return
        end

        object:interact()
        AA.alert("Pick up " .. object.name .. "!", 203808)
    end)
end

AA.onTick(function()
    if not AA.Setting("misc_auto_pickup_flag", false) then
        return
    end

    if not AA.bg then
        return
    end

    if AA.bgbot or AA.arenabot then
        return
    end

    if AA.player.mounted then
        return
    end

    interact()
end, true)