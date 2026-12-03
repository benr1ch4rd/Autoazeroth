-- PORTED TO AA -- aa/ported/objects/attributes/locked.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/locked.lua.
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

local unlocker, AA, ns = ...

local function locked(unit)
    if not unit.exists then
        return false
    end

    local lockouts = unit.lockouts
    if not lockouts then
        return false
    end

    for school, lockout in pairs(lockouts) do
        if lockout and lockout.remains and lockout.remains > 0 then
            return true
        end
    end

    return false
end

local function lockRemains(unit)
    if not unit.exists then
        return 0
    end

    local lockouts = unit.lockouts
    if not lockouts then
        return 0
    end

    local highestRemains = 0

    for school, lockout in pairs(lockouts) do
        if lockout and lockout.remains and lockout.remains > highestRemains then
            highestRemains = lockout.remains
        end
    end

    return highestRemains
end

local function lockedHumanized(unit)
    if not unit.exists then
        return false
    end

    local lockouts = unit.lockouts
    if not lockouts then
        return false
    end

    for school, lockout in pairs(lockouts) do
        if lockout and lockout.remains and lockout.remains > 0 then
            if lockout.uptime and lockout.uptime >= AA.delays.human.now then
                return true
            end
        end
    end

    return false
end

local function lockRemainsHumanized(unit)
    if not unit.exists then
        return 0
    end

    local lockouts = unit.lockouts
    if not lockouts then
        return 0
    end

    local highestRemains = 0

    for school, lockout in pairs(lockouts) do
        if lockout and lockout.uptime and lockout.uptime >= AA.delays.human.now then
            if lockout.remains and lockout.remains > highestRemains then
                highestRemains = lockout.remains
            end
        end
    end

    return highestRemains
end

AA.addObjectAttribute("locked", locked)
AA.addObjectAttribute("lock", locked)
AA.addObjectAttribute("lockRemains", lockRemains)
AA.addObjectAttribute("lockedRemains", lockRemains)
AA.addObjectAttribute("lockedHumanized", lockedHumanized)
AA.addObjectAttribute("lockHumanized", lockedHumanized)
AA.addObjectAttribute("lockRemainsHumanized", lockRemainsHumanized)
AA.addObjectAttribute("lockedRemainsHumanized", lockRemainsHumanized)