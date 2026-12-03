-- PORTED TO AA -- aa/ported/objects/is-between.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/is-between.lua.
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

local function isBetween(unit, objectA, objectB, radius)
    local objX, objY, objZ = unit.position()
    if not objX then
        return false
    end

    local x1, y1, z1
    if type(objectA) == "table" and objectA.position then
        x1, y1, z1 = objectA.position()
    elseif type(objectA) == "table" and objectA.x then
        x1, y1, z1 = objectA.x, objectA.y, objectA.z
    else
        return false
    end

    local x2, y2, z2
    if type(objectB) == "table" and objectB.position then
        x2, y2, z2 = objectB.position()
    elseif type(objectB) == "table" and objectB.x then
        x2, y2, z2 = objectB.x, objectB.y, objectB.z
    else
        return false
    end

    if not x1 or not x2 then
        return false
    end

    radius = radius or 2

    return AA.IsPositionBetweenPositions(x1, y1, z1, x2, y2, z2, objX, objY, objZ, radius)
end

local isBetweenCache = AA.cch:new(10, isBetween, function(unit, objectA, objectB, radius)
    local key1 = tostring(unit.guid)
    
    local key2
    if type(objectA) == "table" then
        if objectA.guid then
            key2 = tostring(objectA.guid)
        elseif objectA.x then
            key2 = objectA.x .. "," .. objectA.y .. "," .. objectA.z
        else
            key2 = tostring(objectA)
        end
    else
        key2 = tostring(objectA)
    end
    
    local key3
    if type(objectB) == "table" then
        if objectB.guid then
            key3 = tostring(objectB.guid)
        elseif objectB.x then
            key3 = objectB.x .. "," .. objectB.y .. "," .. objectB.z
        else
            key3 = tostring(objectB)
        end
    else
        key3 = tostring(objectB)
    end
    
    return key1 .. "_" .. key2 .. "_" .. key3 .. "_" .. tostring(radius or 2)
end)
AA.addObjectFunction("isBetween", isBetweenCache)