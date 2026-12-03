-- PORTED TO AA -- aa/ported/dep/pet.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/pet.lua.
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

AA.PetAttack = function(unit)
    local ref = 'target'
    if unit and unit.ref then
        if type(unit.ref) == "table" then
            ref = unit.pointer
        else
            ref = unit.ref
        end
    end

    AA.protected.PetAttack(ref)
end

AA.PetFollow = function()
    AA.protected.PetFollow()
end

AA.PetWait = function()
    AA.protected.PetWait()
end

AA.PetAssist = function()
    AA.protected.PetAssistMode()
end

AA.PetPassive = function()
    AA.protected.PetPassiveMode()
end

AA.PetDefensive = function()
    AA.protected.PetDefensiveMode()
end

local ClickFunction = Click or ClickPosition;
AA.PetMoveTo = function(a, b, c)
    local x, y, z, unit

    if type(a) == "table" then
        unit = a
        if not unit.ref then
            return
        end
        if not unit.exists then
            return
        end

        x, y, z = unit.position()
        if not x or not y or not z then
            return
        end
    elseif type(a) == "number" and type(b) == "number" and type(c) == "number" then
        x, y, z = a, b, c
    else
        return
    end

    if not ClickFunction then
        AA.printDev("Click function not found for PetMoveTo")
        return
    end

    AA.protected.PetMoveTo()
    ClickFunction(x, y, z)
end
