-- aa/data/island_nuke_spells.lua -- default damage spells per retail spec, for
-- Island Expeditions nuke mode.
--
-- docs/superpowers/specs/2026-11-02-island-nuke-mode-design.md, section 3.
-- Specs[specId] = { spellId, ... } and Racials[raceFile] = { spellId, ... }.
-- specId is GetSpecializationInfo's id; raceFile is the second return of
-- UnitRace("player"). Each list is ordered cheapest/fastest first: instants,
-- then short cast-time fillers (the character stands still only for that cast
-- bar). The runtime checks every entry (known, usable, harmful, off cooldown,
-- in range), so a wrong or unlearned id falls through to the next entry, and
-- finally to melee -- it never does nothing.
--
-- SOURCES. Names, cast times (SpellCasttimes) and ranges were checked against
-- the DB2 extract for build 69587 (the one tools/gen_spell_classification.py
-- reads). The extract cannot say "baseline for the spec" (class-tree free nodes
-- look like talents in it), so the choice of spells is from the class design;
-- anything doubtful carries a trailing comment saying so.
--
-- Cast time in the comments is the DB2 base value, before haste.
local Host, AA = ...

local T = {}

T.Specs = {
    -- WARRIOR: Heroic Throw is the ranged baseline (30 yd, instant).
    [71]  = { 57755 },                        -- Arms: Heroic Throw
    [72]  = { 57755 },                        -- Fury: Heroic Throw
    [73]  = { 57755 },                        -- Protection: Heroic Throw

    -- PALADIN
    [65]  = { 20473, 275773 },                -- Holy: Holy Shock (40 yd), Judgment (Holy's id)
    [66]  = { 275779, 31935 },                -- Protection: Judgment (Prot's id), Avenger's Shield
    [70]  = { 20271 },                        -- Retribution: Judgment (30 yd)

    -- HUNTER
    [253] = { 34026, 193455, 56641 },         -- Beast Mastery: Kill Command (needs pet), Cobra Shot, Steady Shot (1.7 s)
    [254] = { 185358, 56641 },                -- Marksmanship: Arcane Shot, Steady Shot (1.7 s)
    [255] = { 259491, 259489 },               -- Survival: Serpent Sting, Kill Command (needs pet)

    -- ROGUE
    [259] = { 185565 },                       -- Assassination: Poisoned Knife (30 yd)
    [260] = { 185763 },                       -- Outlaw: Pistol Shot (20 yd)
    [261] = { 114014 },                       -- Subtlety: Shuriken Toss (30 yd)

    -- PRIEST
    [256] = { 589, 585 },                     -- Discipline: Shadow Word: Pain, Smite (1.5 s)
    [257] = { 589, 585 },                     -- Holy: Shadow Word: Pain, Smite (1.5 s)
    [258] = { 589, 8092, 34914 },             -- Shadow: Shadow Word: Pain, Mind Blast (1.5 s), Vampiric Touch (1.5 s)

    -- DEATH KNIGHT: Death Coil (30 yd, instant) is class-wide.
    [250] = { 47541 },                        -- Blood: Death Coil
    [251] = { 47541 },                        -- Frost: Death Coil
    [252] = { 77575, 47541 },                 -- Unholy: Outbreak (baseline for Unholy, not confirmed from DB2), Death Coil

    -- SHAMAN
    [262] = { 188389, 188196 },               -- Elemental: Flame Shock, Lightning Bolt (2.5 s DB2 base; Elemental is faster)
    [263] = { 188389, 188196 },               -- Enhancement: Flame Shock, Lightning Bolt (2.5 s)
    [264] = { 188389, 188196 },               -- Restoration: Flame Shock, Lightning Bolt (2.5 s)

    -- MAGE
    [62]  = { 44425, 30451 },                 -- Arcane: Arcane Barrage, Arcane Blast (2.25 s)
    [63]  = { 108853, 2948, 133 },            -- Fire: Fire Blast, Scorch (1.5 s), Fireball (1.75 s)
    [64]  = { 30455, 116 },                   -- Frost: Ice Lance, Frostbolt (1.75 s)

    -- WARLOCK
    [265] = { 980, 172, 686 },                -- Affliction: Agony, Corruption, Shadow Bolt (2 s)
    [266] = { 172, 686 },                     -- Demonology: Corruption, Shadow Bolt (2 s)
    [267] = { 17962, 348, 29722 },            -- Destruction: Conflagrate, Immolate (1.5 s), Incinerate (2 s)

    -- MONK: Crackling Jade Lightning is the only ranged baseline (a channel:
    -- its cast bar is the permitted stand-still). Melee kit is left to melee.
    [268] = { 117952 },                       -- Brewmaster
    [269] = { 117952 },                       -- Windwalker
    [270] = { 117952 },                       -- Mistweaver

    -- DRUID: Moonfire is baseline for every spec.
    [102] = { 8921, 93402, 5176 },            -- Balance: Moonfire, Sunfire, Wrath (1.5 s)
    [103] = { 8921 },                         -- Feral: Moonfire
    [104] = { 8921 },                         -- Guardian: Moonfire
    [105] = { 8921, 93402, 5176 },            -- Restoration: Moonfire, Sunfire, Wrath (1.5 s)

    -- DEMON HUNTER
    [577]  = { 185123 },                      -- Havoc: Throw Glaive (30 yd)
    [581]  = { 204157 },                      -- Vengeance: Throw Glaive (30 yd)
    [1480] = { 473662 },                      -- Devourer (Midnight): Consume, 2 s hard cast, 25 yd. Spec added after training data; id from the vendored Devourer rotation, name and cast time match DB2, baseline not confirmed

    -- EVOKER: 25 yd, Azure Strike instant, Living Flame 2 s.
    [1467] = { 362969, 361469 },              -- Devastation: Azure Strike, Living Flame
    [1468] = { 362969, 361469 },              -- Preservation: Azure Strike, Living Flame
    [1473] = { 362969, 361469 },              -- Augmentation: Azure Strike, Living Flame
}

-- Damaging ranged racials, tried by the runtime after the spec list's instants.
-- Only those with a real target range; self-only pulses (Earthen's Azerite
-- Surge) and utility racials are left out.
T.Racials = {
    Goblin             = { 69041 },           -- Rocket Barrage (30 yd, instant)
    LightforgedDraenei = { 255647 },          -- Light's Judgment (40 yd, instant, ground-targeted: not confirmed it accepts a unit target)
}

if type(AA) == "table" then AA.IslandNukeSpells = T end

return T
