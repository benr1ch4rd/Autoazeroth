-- PORTED TO AA -- aa/ported/objects/attributes/school-lockouts.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/school-lockouts.lua.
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

local schools = {
    -- Single Schools
    "physical",
    "holy",
    "fire",
    "nature",
    "frost",
    "shadow",
    "arcane",

    -- Double Schools
    "holystrike",
    "flamestrike",
    "holyfire",
    "stormstrike",
    "holystorm",
    "firestorm",
    "froststrike",
    "holyfrost",
    "frostfire",
    "froststorm",
    "shadowstrike",
    "shadowlight",
    "shadowflame",
    "shadowstorm",
    "shadowfrost",
    "spellstrike",
    "divine",
    "spellfire",
    "astral",
    "spellfrost",
    "spellshadow",

    -- Triple and Multi Schools
    "elemental",
    "chromatic",
    "magic",
    "chaos",
}

for _, school in ipairs(schools) do
    AA.addObjectAttribute(school .. "Lock", function(unit)
        local lockout = unit.lockouts and unit.lockouts[school]
        return lockout and lockout.remains and lockout.remains > 0 or false
    end)

    AA.addObjectAttribute(school .. "Locked", function(unit)
        local lockout = unit.lockouts and unit.lockouts[school]
        return lockout and lockout.remains and lockout.remains > 0 or false
    end)

    AA.addObjectAttribute(school .. "LockRemains", function(unit)
        local lockout = unit.lockouts and unit.lockouts[school]
        return (lockout and lockout.remains) or 0
    end)

    AA.addObjectAttribute(school .. "LockedRemains", function(unit)
        local lockout = unit.lockouts and unit.lockouts[school]
        return (lockout and lockout.remains) or 0
    end)
    
    AA.addObjectAttribute(school .. "LockHumanized", function(unit)
        local lockout = unit.lockouts and unit.lockouts[school]
        if not lockout or not lockout.remains or lockout.remains <= 0 then
            return false
        end
        if lockout.uptime and lockout.uptime >= AA.delays.human.now then
            return true
        end
        return false
    end)
    
    AA.addObjectAttribute(school .. "LockedHumanized", function(unit)
        local lockout = unit.lockouts and unit.lockouts[school]
        if not lockout or not lockout.remains or lockout.remains <= 0 then
            return false
        end
        if lockout.uptime and lockout.uptime >= AA.delays.human.now then
            return true
        end
        return false
    end)
    
    AA.addObjectAttribute(school .. "LockRemainsHumanized", function(unit)
        local lockout = unit.lockouts and unit.lockouts[school]
        if not lockout or not lockout.uptime or lockout.uptime < AA.delays.human.now then
            return 0
        end
        return lockout.remains or 0
    end)
    
    AA.addObjectAttribute(school .. "LockedRemainsHumanized", function(unit)
        local lockout = unit.lockouts and unit.lockouts[school]
        if not lockout or not lockout.uptime or lockout.uptime < AA.delays.human.now then
            return 0
        end
        return lockout.remains or 0
    end)
end