-- PORTED TO AA -- aa/ported/objects/attributes/healer-locked.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/healer-locked.lua.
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

local healerLockouts = {
    [AA.id.class.DRUID] = "nature",
    [AA.id.class.PRIEST] = "holy",
    [AA.id.class.PALADIN] = "holy",
    [AA.id.class.SHAMAN] = "nature",
    [AA.id.class.MONK] = "nature",
    [AA.id.class.EVOKER] = "nature"
}

local function healerLocked(unit)
    if not unit.exists then
        return
    end

    if not unit.healer then
        return
    end

    if not healerLockouts[unit.class3] then
        return
    end

    return unit.lockouts[healerLockouts[unit.class3]]
end

local function healerLockRemains(unit)
    if not unit.exists then
        return 0
    end

    if not unit.healer then
        return 0
    end

    if not healerLockouts[unit.class3] then
        return 0
    end

    local lockout = unit.lockouts[healerLockouts[unit.class3]]

    if not lockout or not lockout.remains then
        return 0
    end

    return lockout.remains
end

local function healerLockedHumanized(unit)
    if not unit.exists then
        return false
    end

    if not unit.healer then
        return false
    end

    if not healerLockouts[unit.class3] then
        return false
    end

    local lockout = unit.lockouts[healerLockouts[unit.class3]]
    
    if not lockout or not lockout.remains or lockout.remains <= 0 then
        return false
    end
    
    if lockout.uptime and lockout.uptime >= AA.delays.human.now then
        return true
    end
    
    return false
end

local function healerLockRemainsHumanized(unit)
    if not unit.exists then
        return 0
    end

    if not unit.healer then
        return 0
    end

    if not healerLockouts[unit.class3] then
        return 0
    end

    local lockout = unit.lockouts[healerLockouts[unit.class3]]

    if not lockout or not lockout.uptime or lockout.uptime < AA.delays.human.now then
        return 0
    end
    
    if not lockout.remains then
        return 0
    end

    return lockout.remains
end

AA.addObjectAttribute("healerLocked", healerLocked)
AA.addObjectAttribute("healerLock", healerLocked)
AA.addObjectAttribute("healerLockRemains", healerLockRemains)
AA.addObjectAttribute("healerLockedRemains", healerLockRemains)
AA.addObjectAttribute("healerLockedHumanized", healerLockedHumanized)
AA.addObjectAttribute("healerLockHumanized", healerLockedHumanized)
AA.addObjectAttribute("healerLockRemainsHumanized", healerLockRemainsHumanized)
AA.addObjectAttribute("healerLockedRemainsHumanized", healerLockRemainsHumanized)