-- Restoration Shaman (Forever) -- spells.lua
--
-- NAMED, NOT NUMBERED. On Classic an id is one RANK; AA.Classic resolves a name to
-- the best rank the SPELLBOOK confirms and re-resolves on every read. Spell:Known()
-- gates each branch: a spell that is not learned is a branch that does not fire.
--
-- EVERY NAME below is a key in AA.ClassSpells.SHAMAN (aa/data/classic_beta/
-- class_spells.lua), checked by the offline test. TWO ARE BOUND BY ID: Nature's
-- Swiftness (the Restoration talent node's spell, 16188) and Healing Wave rank 1
-- (331, the first row of the Healing Wave chain, used downranked on purpose for the
-- Ancestral Healing primer). Both are Known()-gated.
--
-- RIPTIDE has three ids in its chain (408521, 1239242, 1239243: one per rank);
-- Spell:BuffMissing walks all of them. EARTH SHIELD has two ids at level 0 (the rune
-- variants); the same walk covers both.
--
-- check_dead_spells.py cannot see this file (see the Elemental bundle's note): its
-- "clean" is VACUOUS for the classic C.Spells dialect.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Restoration Shaman (Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end

-- NO { face = false } ANYWHERE: every self-centred spell here (totems, imbues,
-- shields, Fire Nova, racials) is cast with Cast(player), which the framework
-- never turns the character for.
ns.spells = C.Spells({
    -- === HEALS ===
    healingWave          = "Healing Wave", -- 1
    lesserHealingWave    = "Lesser Healing Wave", -- 20
    chainHeal            = "Chain Heal", -- 40
    riptide              = "Riptide", -- 40; 408521 / 1239242 / 1239243

    -- === SHIELDS ===
    lightningShield      = "Lightning Shield", -- 8
    waterShield          = "Water Shield", -- 20
    earthShield          = "Earth Shield", -- rune; two ids in the chain

    -- === CURES AND RESURRECTION ===
    curePoison           = "Cure Poison", -- 16
    cureDisease          = "Cure Disease", -- 22
    ancestralSpirit      = "Ancestral Spirit", -- 12

    -- === TOTEMS ===
    manaTideTotem        = "Mana Tide Totem", -- talent spell 16190, first chain row
    flametongueTotem     = "Flametongue Totem", -- 28, fire
    strengthOfEarthTotem = "Strength of Earth Totem", -- 10, earth
    stoneskinTotem       = "Stoneskin Totem", -- 4, earth
    manaSpringTotem      = "Mana Spring Totem", -- 26, water
    healingStreamTotem   = "Healing Stream Totem", -- 20, water
    windfuryTotem        = "Windfury Totem", -- 32, air
    graceOfAirTotem      = "Grace of Air Totem", -- 42, air

    -- === BY ID (SINGLE-SOURCED, KNOWN()-GATED) ===
    natureSwiftness      = 16188, -- talent node 104726 spell; spell_data.lua "Nature's Swiftness"
    healingWaveRank1     = 331, -- Healing Wave rank 1, class_spells.lua {1,331}: the Ancestral Healing primer
})

-- Say which names have no rank chain on this build at all, once, at load: a
-- patch can rename a spell under us, and a silent dead branch is the worst
-- way to find out. Fixed-id spells have no name chain and are skipped.
local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
if CS and CS.Ranks and AA.Log then
    local missing = {}
    for key, spell in pairs(ns.spells) do
        if not spell._fixedId then
            local ok, chain = pcall(CS.Ranks, CS, spell.name)
            if not ok or type(chain) ~= "table" or #chain == 0 then
                missing[#missing + 1] = tostring(spell.name)
            end
        end
    end
    if #missing > 0 then
        table.sort(missing)
        AA.Log:Warn("Rotation", "Restoration Shaman (Forever): no rank chain on this build for %s, so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
