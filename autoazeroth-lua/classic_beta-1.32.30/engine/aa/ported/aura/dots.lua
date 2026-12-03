-- PORTED TO AA -- aa/ported/aura/dots.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/aura/dots.lua.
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

local playerDots = {
    -- Death Knight
    [55078] = true, -- Blood Plague
    [55095] = true, -- Frost Fever
    [191587] = true, -- Virulent Plague
    [441277] = true, -- Virulent Plague

    -- Demon Hunter
    [391191] = true, -- Burning Wound
    [247456] = true, -- Frailty
    [207771] = true, -- Fiery Brand

    -- Druid
    [164812] = true, -- Moonfire
    [164815] = true, -- Sunfire
    [202347] = true, -- Stellar Flare
    [155722] = true, -- Rake
    [1079] = true, -- Rip
    [192090] = true, -- Thrash (Bear)
    [405233] = true, -- Thrash (Cat)

    -- Hunter
    [259491] = true, -- Serpent Sting
    [194599] = true, -- Black Arrow
    [259496] = true, -- Wildfire Bomb
    [270323] = true, -- Pheromone Bomb

    -- Mage
    [12654] = true, -- Ignite
    [44457] = true, -- Living Bomb
    [44461] = true, -- Living Bomb
    [114923] = true, -- Nether Tempest

    -- Monk
    [214326] = true, -- Exploding Keg
    [196608] = true, -- Eye of the Tiger
    [322109] = true, -- Touch of Death
    [115080] = true, -- Touch of Death

    -- Paladin
    [81297] = true, -- Consecration
    [383346] = true, -- Expurgation

    -- Priest
    [589] = true, -- Shadow Word: Pain
    [34914] = true, -- Vampiric Touch
    [335467] = true, -- Devouring Plague
    [14914] = true, -- Holy Fire
    [452850] = true, -- Shadow Crash

    -- Rogue
    [703] = true, -- Garrote
    [1943] = true, -- Rupture
    [121411] = true, -- Crimson Tempest
    [2818] = true, -- Deadly Poison
    [67710] = true, -- Deadly Poison

    -- Shaman
    [188389] = true, -- Flame Shock
    [335582] = true, -- Lashing Flames

    -- Warlock
    [146739] = true, -- Corruption
    [980] = true, -- Agony
    [316099] = true, -- Unstable Affliction
    [342938] = true, -- Unstable Affliction (Multi)
    [35183] = true, -- Unstable Affliction (Legacy)
    [1219045] = true, -- Unstable Affliction (Mythic)
    [233490] = true, -- Unstable Affliction (Stack)
    [348] = true, -- Immolate
    [603] = true, -- Doom
    [63106] = true, -- Siphon Life
    [205246] = true, -- Phantom Singularity
    [27243] = true, -- Seed of Corruption

    -- Warrior
    [772] = true, -- Rend
    [262115] = true, -- Deep Wounds
    [450238] = true, -- Gushing Wound

    -- Evoker
    [357209] = true, -- Fire Breath
    [356995] = true, -- Disintegrate
}

local function processDots(auraData, dotsCache, unit, isDebuff)
    if not isDebuff then
        return
    end

    local spellId = auraData[10]
    if not spellId or not playerDots[spellId] then
        return
    end

    dotsCache[spellId] = auraData
end

AA.processDots = processDots
