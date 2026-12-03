-- PORTED TO AA -- aa/ported/helpers/lockouts.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/helpers/lockouts.lua.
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

local tinsert = table.insert
local select = select

local lockouts = {}
AA.lockouts = lockouts

local interruptDurations = {
    [AA.id.spell.DISRUPT] = 3,
    [AA.id.spell.QUELL] = 4,
    [AA.id.spell.PUMMEL] = 4,
    [AA.id.spell.COUNTER_SHOT] = 3,
    [AA.id.spell.COUNTERSPELL] = 5,
    [AA.id.spell.KICK] = 5,
    [AA.id.spell.SPELL_LOCK] = 5,
    [AA.id.spell.REBUKE] = 4,
    [AA.id.spell.SKULL_BASH] = 4,
    [AA.id.spell.WIND_SHEAR] = 3,
    [AA.id.spell.SPEAR_HAND_STRIKE] = 4,
    [AA.id.spell.MIND_FREEZE] = 3,
    [AA.id.spell.SOLAR_BEAM_SPELL] = 5,
    [AA.id.spell.SOLAR_BEAM_SPELL_2] = 5,
}

AA.addUpdateCallback(function()
    local now = AA.time
    
    for guid, lockList in pairs(lockouts) do
        local activeLockouts = {}
        for i = 1, #lockList do
            if lockList[i].expires > now then
                activeLockouts[#activeLockouts + 1] = lockList[i]
            end
        end
        
        if #activeLockouts > 0 then
            lockouts[guid] = activeLockouts
        else
            lockouts[guid] = nil
        end
    end
end)

local schoolMapping = {
    -- Single Schools
    [1]  = "Physical",   -- 0x1: Physical
    [2]  = "Holy",       -- 0x2: Holy
    [4]  = "Fire",       -- 0x4: Fire
    [8]  = "Nature",     -- 0x8: Nature
    [16] = "Frost",      -- 0x10: Frost
    [32] = "Shadow",     -- 0x20: Shadow
    [64] = "Arcane",     -- 0x40: Arcane

    -- Double Schools
    [3]  = "Holystrike",           -- 0x3: Holy + Physical
    [5]  = "Flamestrike",          -- 0x5: Fire + Physical
    [6]  = "Holyfire",             -- 0x6: Fire + Holy
    [9]  = "Stormstrike",          -- 0x9: Nature + Physical
    [10] = "Holystorm",            -- 0xA: Nature + Holy
    [12] = "Firestorm",            -- 0xC: Nature + Fire
    [17] = "Froststrike",          -- 0x11: Frost + Physical
    [18] = "Holyfrost",            -- 0x12: Frost + Holy
    [20] = "Frostfire",            -- 0x14: Frost + Fire
    [24] = "Froststorm",           -- 0x18: Frost + Nature
    [33] = "Shadowstrike",         -- 0x21: Shadow + Physical
    [34] = "Shadowlight",          -- 0x22: Shadow + Holy
    [36] = "Shadowflame",          -- 0x24: Shadow + Fire
    [40] = "Shadowstorm",          -- 0x28: Shadow + Nature
    [48] = "Shadowfrost",          -- 0x30: Shadow + Frost
    [65] = "Spellstrike",          -- 0x41: Arcane + Physical
    [66] = "Divine",               -- 0x42: Arcane + Holy
    [68] = "Spellfire",            -- 0x44: Arcane + Fire
    [72] = "Astral",                -- 0x48: Arcane + Nature (Astral for druids, formerly Spellstorm)
    [80] = "Spellfrost",           -- 0x50: Arcane + Frost
    [96] = "Spellshadow",          -- 0x60: Arcane + Shadow

    -- Triple and Multi Schools
    [28]  = "Elemental",          -- 0x1C: Frost + Nature + Fire
    [124] = "Chromatic",          -- 0x7C: Arcane + Shadow + Frost + Nature + Fire
    [126] = "Magic",              -- 0x7E: Arcane + Shadow + Frost + Nature + Fire + Holy
    [127] = "Chaos",              -- 0x7F: Arcane + Shadow + Frost + Nature + Fire + Holy + Physical
}

AA.onEvent(function(info, event, source, dest)
    if event ~= "SPELL_INTERRUPT" then
        return
    end

    if not dest or not dest.visible or not dest.player then
        return
    end

    local interruptSpellID, interruptSpellName, interruptSpellSchool, interruptedSpellID, interruptedSpellName, interruptedSpellSchool = select(12, unpack(info))
    local duration = interruptDurations[interruptSpellID] or 3.33
    if not duration then
        return
    end

    local schoolName = schoolMapping[interruptedSpellSchool] or "Unknown"

    if not lockouts[dest.guid] then
        lockouts[dest.guid] = {}
    end

    tinsert(lockouts[dest.guid], {
        expires = AA.time + duration,
        start = AA.time,
        interrupt = interruptSpellID,
        school = schoolName,
        spell = interruptSpellName,
    })
end)
