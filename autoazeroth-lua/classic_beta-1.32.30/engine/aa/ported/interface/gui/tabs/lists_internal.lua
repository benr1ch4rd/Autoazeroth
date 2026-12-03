-- PORTED TO AA -- aa/ported/interface/gui/tabs/lists_internal.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/gui/tabs/lists_internal.lua.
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

local combatExceptionsDefault = {
    [250615] = true, -- Midnight Crystal
    [259569] = true, -- Mana Battery
    [255078] = true, -- Enduring Void
    [250615] = true, -- Midnight Crystal
    [242589] = true, -- Void Manifestation

    [230739] = true, -- Soul Scribe
    [234935] = true, -- Soul Scribe
    [239058] = true, -- Soul Scribe
    [249507] = true, -- Soul Scribe

    [242586] = true, -- Arcane Manifestation

    [115406] = true,
    [144249] = true,
    [164267] = true,
    [164558] = true,
    [166473] = true,
    [166608] = true,
    [168326] = true,
    [168969] = true,
    [171887] = true,
    [175861] = true,
    [176581] = true,
    [176605] = true,
    [176920] = true,
    [177594] = true,
    [178008] = true,
    [179733] = true,
    [179963] = true,
    [183745] = true,
    [331618] = true,
    [77803] = true,
    [381470] = true,
    [186696] = true,
    [190381] = true,
    [193352] = true,
    [195138] = true,
    [199368] = true,
    [192955] = true,
    [190187] = true,
    [194897] = true,
    [193799] = true,
    [196043] = true,
    [195821] = true,
    [195580] = true,
    [195820] = true,
    [196642] = true,
    [104822] = true,
    [102019] = true,
    [101326] = true,
    [76518] = true,
    [75966] = true,
    [75899] = true,
    [190174] = true,
    [188026] = true,
    [199790] = true,
    [44566] = true,
    [44752] = true,
    [203230] = true,
    [100818] = true,
    [125828] = true,
    [240905] = true,
    [243208] = true,
    [243167] = true,
    [243168] = true,
    [243166] = true,
    [243207] = true,
    [243206] = true,
    [243205] = true,
    [122716] = true,
    [248769] = true,
    [240387] = true,
}

local unitBlacklistDefault = {
    [200948] = true,
    [200944] = true,
    [200945] = true,
    [127019] = true,

    -- Dawnbreaker
    [223994] = true,
    [223995] = true,
    [214016] = true,
}

AA.defaultLists = AA.defaultLists or {}
AA.defaultLists.combatExceptions = combatExceptionsDefault
AA.defaultLists.unitBlacklist = unitBlacklistDefault
