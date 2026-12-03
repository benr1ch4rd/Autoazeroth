-- aa/data/lists_internal.lua
-- AA-OWNED COPY of the engine's default list data (was AA.Engine.defaultLists, set by
-- aa/interface/gui/tabs/lists_internal.lua).
--
-- WHY A COPY AND NOT A READ: the vendored engine is scheduled for deletion once
-- the native Lists panel is proven, so the panel must never reach into
-- AA.Engine.defaultLists at runtime. Entries, ids and per-list field shapes are
-- byte-for-byte what the vendored file had, with three mechanical rewrites:
--   * Spell, class and diminishing-return constants from the engine ID table are replaced
--     by the literal they resolve to, so nothing here needs the engine env.
--   * AA.Engine.mergeTables becomes a file-local of the same body (aa/utils/lists.lua:3).
--   * non-ASCII em dashes in comments become "--" (tools/check_ascii.py).
-- REGENERATE, do not hand-edit: if the engine ships new defaults, re-run the port.
local Host, AA = ...

AA.ListDefaults = AA.ListDefaults or {}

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
    -- Entries added in the August 27 update; existing entries were retained.
    [139110] = true, -- Spark Channeler
    [249783] = true, --Potadpole Egg
    [135406] = true, --Animated Gold
    [135761] = true, --Thundering Totem
    [135764] = true, --Explosive Totem
    [135765] = true, --Torrent Totem
    [253032] = true, --Bubblefin Shorerunner
    [269227] = true, --Temple Disruptor
    [244759] = true, --Fractured Shivercore
    [255050] = true, --Kystia Manaheart
    [261848] = true, --Trader Gebbo
    [260766] = true, --Venom Coagulation
    [260905] = true, --Burning Venom
    [261679] = true, --Clotting Venom
    [259408] = true, --Clotting Venom
    [261678] = true, --Clotting Venom
    [260895] = true, --Shrouded Venom
    [263535] = true, --Blightscale Clutch
    [253571] = true, --Bloodthorn Roots
    [264023] = true,  --Spawn of Vexhul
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

AA.ListDefaults.combatExceptions = combatExceptionsDefault
AA.ListDefaults.unitBlacklist = unitBlacklistDefault
