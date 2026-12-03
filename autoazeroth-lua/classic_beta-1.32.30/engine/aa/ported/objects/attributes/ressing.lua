-- PORTED TO AA -- aa/ported/objects/attributes/ressing.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/attributes/ressing.lua.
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

local resSpells = {
    2006,   -- Resurrection (Priest)
    212036, -- Mass Resurrection (Priest)
    2008,   -- Ancestral Spirit (Shaman)
    212048, -- Ancestral Vision (Shaman)
    7328,   -- Redemption (Paladin)
    212056, -- Absolution (Paladin)
    50769,  -- Revive (Druid)
    212040, -- Revitalize (Druid)
    20484,  -- Rebirth (Druid battle res)
    361227, -- Return (Evoker)
    361178, -- Mass Return (Evoker)
    115178, -- Resuscitate (Monk)
    212051, -- Reawaken (Monk)
    61999,  -- Raise Ally (Death Knight battle res)
    20707,  -- Soulstone (Warlock battle res)
}

local ressing = function(unit)
    if not unit or not unit.exists then
        return false
    end
    
    return unit.castID and resSpells[unit.castID] ~= nil
end
AA.addObjectAttribute("ressing", ressing)
AA.addObjectAttribute("resurrecting", ressing)