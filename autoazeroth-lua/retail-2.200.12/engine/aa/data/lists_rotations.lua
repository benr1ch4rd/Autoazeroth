-- aa/data/lists_rotations.lua
-- Defaults for lists a ROTATION declares, which the rotation's own declaration
-- fails to register.
--
-- === WHY THIS FILE EXISTS ================================================
--
-- Owner 2026-08-23: "totems to stomp list seems to be empty too? this shouldnt
-- be the case? should be full of all totems and banners".
--
-- MEASURED live with the Resto Shaman bundle loaded (11/11 files):
--
--     AA.ListDefaults.pvpTotems              28   <- the GLOBAL list is fine
--     LN.GetList("pvp_totems")               28
--     LN.GetList("resto_stomp_totems")        0   <- what Resto actually reads
--     LN.listDefaults.resto_stomp_totems    nil   <- never registered
--     AA.settings.global_lists               16   <- INCLUDING resto_stomp_totems
--
-- aa/rotations/advanced/shaman/restoration/damage-callbacks.lua:12 reads
-- `O.GetList("resto_stomp_totems")`, so with that empty the spec never stomps a
-- totem at all -- no Capacitor, no Spirit Link, no Grounding, nothing.
--
-- The rotation DOES declare the list, at gui.lua:662, with a 17-entry
-- defaultList. The vendored GUI's List() writes the saved container
-- (AA.settings.global_lists[var], gui.lua:1660) and then the defaults
-- (AA.listDefaults[var], gui.lua:1683). Live, the first happened and the second
-- did not -- and NOT ONE rotation-declared list appears in listDefaults, only
-- the 15 built-ins, so this is systemic to rotation lists rather than specific
-- to Resto. The registration path is worth chasing separately; it is in
-- vendored code that gets regenerated, so the fix does not belong there.
--
-- What belongs HERE is the data, in host code that survives re-vendoring. The
-- entries below are the rotation's own defaultList, copied verbatim with the
-- npc-id constants resolved to literals (their values read live from
-- LN.id.npc), plus its comments about how the ids were traced. Lists:Defaults
-- falls back to AA.ListDefaults[var] by name when the catalog has no entry, so
-- these are picked up with no catalog row and no change to the rotation.
--
-- If the rotation is later re-vendored with a different list, THIS FILE WINS
-- only while the rotation's own registration stays broken -- Lists:Defaults
-- prefers the engine's registration when it exists. So fixing the registration
-- upstream retires this file silently rather than fighting it.
local Host, AA = ...

AA.ListDefaults = AA.ListDefaults or {}

-- aa/rotations/advanced/shaman/restoration/gui.lua:673-707, verbatim.
-- Constants resolved from LN.id.npc live: PSYFIEND 101398, CAPACITOR_TOTEM
-- 61245, TREMOR_TOTEM 5913, SPIRIT_LINK_TOTEM 53006, GROUNDING_TOTEM 5925,
-- EARTHGRAB_TOTEM 60561, STATIC_FIELD_TOTEM 179867, HEALING_TIDE_TOTEM 59764,
-- SURGING_TOTEM 225409.
AA.ListDefaults.resto_stomp_totems = {
    [101398] = { spell = 211522 },   -- Psyfiend (Priest)
    [61245]  = { spell = 192058 },   -- Capacitor Totem
    [5913]   = { spell = 8143 },     -- Tremor Totem
    [53006]  = { spell = 98008 },    -- Spirit Link Totem
    -- 8177 does not exist in SpellName for build 69273, so that entry rendered
    -- with NO ICON. The live Grounding Totem is 204336 -- which is also what its
    -- own SUMMON effect points at (204336 -> creature 5925).
    [5925]   = { spell = 204336 },   -- Grounding Totem
    [60561]  = { spell = 51485 },    -- Earthgrab Totem
    [179867] = { spell = 355580 },   -- Static Field Totem
    [59764]  = { spell = 108280 },   -- Healing Tide Totem
    [225409] = { spell = 444995 },   -- Surging Totem
    [59717]  = { spell = 108273 },   -- Windwalk Totem
    [105427] = { spell = 204330 },   -- Skyfury / Totem of Wrath
    [105451] = { spell = 204331 },   -- Counterstrike Totem
    -- NPC ids traced from each spell's own SUMMON effect (SpellEffect
    -- Effect=28, creature id in EffectMiscValue) against build_69273 --
    -- creature.csv is a 23k-row partial extract and does not contain these, so
    -- name lookup there is useless. The method cross-checks against entries
    -- that were already correct: Grounding Totem 204336 -> 5925 and
    -- Counterstrike Totem 204331 -> 105451. Both agree.
    [119052] = { spell = 236320 },   -- War Banner (Warrior)
    [191473] = { spell = 375956 },   -- Vesper Totem (Paladin)
    [105690] = { spell = 204332 },   -- Windfury Totem (Shaman PvP talent)
    [194117] = { spell = 383017 },   -- Stoneskin Totem (Shaman)
    [179193] = { spell = 353601 },   -- Fel Obelisk (Warlock)
}

-- === movementEscapeDebuffList ==========================================
--
-- Read by shared_rotation_common.lua:920 (AA.GetList) in all 37 corresponding
-- bundles, and declared NOWHERE -- no ui:List, no defaultList, no
-- ListDefaults key -- so GetList answered nil on every call.
--
-- NOT a dead feature, and the difference matters: og_2 (:917) merges the
-- GetList result with a file-local preset of 12 ids, so
-- unit_has_movement_escape_root kept working -- on those 12 and nothing
-- else, with no way to add a 13th. This table is the missing half.
--
-- ROWS 1-12 are that preset, copied verbatim from `local B`
-- (shared_rotation_common.lua:35-47) rather than re-derived: 4 of the 12
-- carry mechanic 11 (snared), one carries 12 (stunned) and 2 carry no
-- mechanic at all. The list's subject is 'cannot usefully move', not
-- 'rooted', so no mechanic filter reproduces it -- a generated-only list
-- would have silently dropped 6 of the 12 that are known to work.
--
-- THE REST are spellcategories.Mechanic in {7 rooted, 13 frozen, 20
-- shackled} with id >= 1200000 (the Midnight range). Keyed on the AURA
-- id, which is where Mechanic lives -- the Encounter Journal keys CAST
-- ids and joins only 3 of these, the same key-space split that
-- lists_generated.lua documents for pve_debuffs. Two filters:
--   * dev/test rows out by name (AI Brain, Generic -, [DNT], Test Spell,
--     SpellVisual, Hufton): 9 dropped.
--   * spellclassoptions.SpellClassSet non-zero out, i.e. PLAYER class
--     spells: 1 dropped (Encasing Cold). The Entangling Roots / Imprison
--     / Freezing Trap rows that REMAIN are the NPC-cast copies -- new
--     ids in the Midnight range carrying no class set.
--
-- `name` is the ONLY field emitted because it is the only one read: Yg
-- (:1329) falls back to unit.debuff(f.name) when the id misses, and Dg
-- (:310) shallow-copies the entry and consults nothing else.
--
-- Source: build_69273 -- spellname.csv, spellcategories.csv, spellclassoptions.csv.
AA.ListDefaults.movementEscapeDebuffList = {
    -- shared_rotation_common.lua:35-47, verbatim (its mechanic in comment)
    [1278147]  = { name = "Plungedrop" },         -- stunned, preset said "Pluggedrop Gargoyle"
    [1262509]  = { name = "Chains of Subjugation" }, -- snared
    [1259794]  = { name = "Ritual Sacrifice" },   -- rooted
    [1258997]  = { name = "Plungegrip" },         -- rooted, preset said "Plaguegrip"
    [1282055]  = { name = "Ethereal Shackles" },  -- rooted
    [249081]   = { name = "Suppression Field" },  -- snared
    [1269283]  = { name = "Suppression Field" },  -- snared
    [1237330]  = { name = "Bloodthorn Roots" },   -- no mechanic
    [1258814]  = { name = "Bloodthorn Roots" },   -- no mechanic
    [1259365]  = { name = "Bloodthorn Roots" },   -- rooted
    [1294569]  = { name = "Paralyzing Shots" },   -- snared
    [1241464]  = { name = "Glacial Tomb" },       -- rooted
    -- build 69273: mechanic 7/13/20, id >= 1200000, dev + player rows filtered
    [1214038]  = { name = "Ethereal Shackles" },  -- rooted
    [1215096]  = { name = "Death Nova" },         -- rooted
    [1215237]  = { name = "Blue Nova - Transmitting" }, -- rooted
    [1216466]  = { name = "Trapped" },            -- rooted
    [1217635]  = { name = "Flesh Feast" },        -- rooted
    [1224387]  = { name = "Electric Sapper" },    -- rooted
    [1224674]  = { name = "Frostshatter Spear" }, -- frozen
    [1227880]  = { name = "Entangling Roots" },   -- rooted
    [1231016]  = { name = "Frozen Shackles" },    -- rooted
    [1233620]  = { name = "Imprison" },           -- rooted
    [1233633]  = { name = "Imprison" },           -- rooted
    [1233651]  = { name = "Strangling Roots" },   -- rooted
    [1236658]  = { name = "Bloodthorn Roots" },   -- rooted
    [1236987]  = { name = "Bloodthorn Roots" },   -- rooted
    [1242061]  = { name = "Warp Strike" },        -- rooted
    [1243741]  = { name = "Freezing Trap" },      -- frozen
    [1247716]  = { name = "Entangling Roots" },   -- rooted
    [1250189]  = { name = "Barbed Net" },         -- rooted
    [1252891]  = { name = "Forest Roots" },       -- rooted
    [1253267]  = { name = "Rootburst" },          -- rooted
    [1254240]  = { name = "Burstbind" },          -- rooted
    [1254241]  = { name = "Burstbind" },          -- rooted
    [1254834]  = { name = "Earthgrab" },          -- rooted
    [1256934]  = { name = "Bristle Burst" },      -- rooted
    [1257355]  = { name = "Bristle Barrage" },    -- rooted
    [1258488]  = { name = "Muckmire Grasp" },     -- rooted
    [1263720]  = { name = "Wildroot Weave" },     -- rooted
    [1263741]  = { name = "Wildroot Weave" },     -- rooted
    [1264187]  = { name = "Shackling Darkness" }, -- rooted
    [1266381]  = { name = "Hooked Snare" },       -- rooted
    [1269631]  = { name = "Entropy Orb" },        -- rooted
    [1270432]  = { name = "Vice Grip" },          -- rooted
    [1271225]  = { name = "Freezing Trap" },      -- frozen
    [1271260]  = { name = "Mighty Knockback" },   -- frozen
    [1271265]  = { name = "Quick Polymorph: Sheep" }, -- frozen
    [1271760]  = { name = "Harpoon" },            -- rooted
    [1278787]  = { name = "Arcane Torment" },     -- rooted
    [1282889]  = { name = "Grasping Tendrils" },  -- rooted
    [1287741]  = { name = "Earth Tomb" },         -- rooted
    [1293536]  = { name = "Chill Touched" },      -- frozen
    [1301118]  = { name = "Grasping Fangs" },     -- rooted
}

-- === dispelBlacklist + mouseoverDispelList ==============================
--
-- The same hole as movementEscapeDebuffList above, in the dispel path.
-- shared_pve_dispels.lua:325-326 reads both through a_3(), which merges
-- AA.GetList(var) with a file-local preset (m = m_3(Z) :252, m_2 = m_3(l)
-- :253). Neither var is declared anywhere -- no ui:List, no defaultList --
-- so GetList answered nil and only the presets were ever in play, with no
-- way to add to either.
--
-- Copied verbatim from Z (:34-46) and l (:48-62). NOTHING is derived onto
-- these two: 'do not dispel this' and 'dispel this by mouseover only' are
-- judgements about play, and no client table carries either. A generated
-- row here would be an invention wearing a provenance tag.
--
-- `name` re-resolved against build_69273, for the same reason as
-- movementEscapeDebuffList: Yg-style name fallbacks look the string up
-- live, so a preset name that has gone stale silently stops matching.
AA.ListDefaults.dispelBlacklist = {
    -- shared_pve_dispels.lua Z (:34-46), verbatim
    [425974]   = { name = "Ground Pound" },
    [328664]   = { name = "Chilled" },
    [443437]   = { name = "Shadows of Doubt" },
    [448561]   = { name = "Shadows of Doubt" }, -- preset said "Shadow of Doubt"
    [1294845]  = { name = "Corrosive Fangs" },
}
AA.ListDefaults.mouseoverDispelList = {
    -- shared_pve_dispels.lua l (:48-62), verbatim
    [1235060]  = { name = "Anima Tainted Armor" },
    [429493]   = { name = "Unstable Corruption" },
    [473713]   = { name = "Kinetic Explosive Gel" },
    [462737]   = { name = "Black Blood Wound" },
    [1257087]  = { name = "Consuming Miasma" },
    [389011]   = { name = "Overwhelming Power" },
    [1287434]  = { name = "Essence Rend" },
}

-- === aoe_drawings + cast_circles_on_player ==============================
--
-- The last two lists that answered empty. Both are declared in
-- aa/ported/utility/drawings/drawings_gui.lua as `defaultList = <local>`
-- and both measured 0 live -- the same registration hole as every other
-- list in this file.
--
-- WHY THE DATA IS COPIED RATHER THAN REFERENCED. drawings_gui.lua takes
-- the ENGINE table (`local unlocker, AA, ns, ns2 = ...`, :34), so its
-- `AA.ListDefaults` would be the engine's, not the host's -- the two-table
-- trap. And its keys are AA.id.* constants, which do not exist yet when
-- this file loads: aa/core/load_engine.lua runs the lists long before
-- engine_host.lua:189 sets AA.Engine. So the bodies are lifted verbatim
-- with every constant replaced by the value it resolves to on a loaded
-- client, its name kept in a --[[comment]] so the substitution stays
-- checkable. Same method lists_rotations.lua used for resto_stomp_totems.
--
-- Probed 2026-09-08 off AA.Engine.id; re-probe before trusting these after
-- a patch that reissues ids.
AA.ListDefaults.aoe_drawings = {
    -- drawings_gui.lua `local d`, verbatim
    [198898 --[[SONG_OF_CHI_JI]]] = { spell = 198898 --[[SONG_OF_CHI_JI]], name = "Song of Chi'ji", radius = 4, draw = "always" },
    [102793] = { spell = 102793, name = "Ursol's Vortex", radius = 8, draw = "always" },
    [26573] = { spell = 26573, name = "Consecration", radius = 8, draw = "enemy" },
    [382484] = { spell = 26573, name = "Consecration", radius = 8, draw = "enemy" },
    [190356] = { spell = 190356, name = "Blizzard", radius = 12, draw = "enemy" },
    [84714] = { spell = 84714, name = "Frozen Orb", radius = 10, draw = "enemy" },
    [43265] = { spell = 43265, name = "Death and Decay", radius = 8, draw = "enemy" },
    [376081] = { spell = 376079 --[[CHAMPIONS_SPEAR]], name = "Champion's Spear", radius = 5, draw = "always" },
    [187651] = { spell = 187650, name = "Freezing Trap", radius = 3, draw = "always" },
    [187699] = { spell = 187698, name = "Tar Trap", radius = 3, draw = "enemy" },
    [132950] = { spell = 1543, name = "Flare", radius = 15, draw = "always" },
    [109248] = { spell = 109248, name = "Binding Shot", radius = 5, draw = "always" },
    [207684] = { spell = 207684, name = "Sigil of Misery", radius = 8, draw = "always" },
    [196718] = { spell = 196718, name = "Darkness", radius = 8, draw = "always" },
    [62618] = { spell = 62618, name = "Power Word: Barrier", radius = 8, draw = "always" },
    [116844 --[[RING_OF_PEACE]]] = { spell = 116844 --[[RING_OF_PEACE]], name = "Ring of Peace", radius = 8, draw = "always" },
    [51052] = { spell = 51052, name = "Anti-Magic Zone", radius = 10, draw = "always" },
    [212182] = { spell = 212182, name = "Smoke Bomb", radius = 8, draw = "always" },
    [212183 --[[SMOKE_BOMB_DEBUFF]]] = { spell = 212182 --[[SMOKE_BOMB]], name = "Smoke Bomb", radius = 8, draw = "always" },
    [359053 --[[SMOKE_BOMB_2]]] = { spell = 359053 --[[SMOKE_BOMB_2]], name = "Smoke Bomb", radius = 8, draw = "always" },
    [353082] = { spell = 353082, name = "Ring of Fire", radius = 8.5, draw = "enemy" },
    [60561] = { spell = 51485, name = "Earthgrab Totem", radius = 8, draw = "enemy" },
    [179867 --[[STATIC_FIELD_TOTEM]]] = { spell = 355580 --[[STATIC_FIELD_TOTEM]], name = "Static Field Totem", radius = 8, draw = "enemy" },
    [45322] = { spell = 84714, name = "Frozen Orb", radius = 10, draw = "always" },
    [44199] = { spell = 82691, name = "Ring of Frost", radius = 8, draw = "always" },
    [54569] = { spell = 101643, name = "Port", radius = 3, draw = "always" },
    [61245] = { spell = AA.mop and 108269 or 192058, name = "Capacitor Totem", radius = 8, draw = "always" },
    [100943] = { spell = 198838, name = "Earthen Wall Totem", radius = 10, draw = "always" },
    [53006] = { spell = 98008, name = "Spirit Link Totem", radius = 10, draw = "always" },
    [5913] = { spell = 8143, name = "Tremor Totem", radius = 1, draw = "always" },
    [5925] = { spell = 204336, name = "Grounding Totem", radius = 1, draw = "always" },
    [59271] = { spell = 111771, name = "Demonic Gateway", radius = 1, draw = "always" },
    [47649] = { spell = 145205 --[[WILD_MUSHROOM]], name = "Wild Mushroom", radius = 1, draw = "always" },
    [59262] = { spell = 111771, name = "Demonic Gateway", radius = 1, draw = "always" },
    [182892] = { spell = 145205 --[[EFFLORESCENCE]], name = "Efflorescence", radius = 10, draw = "friend" },
    [181621 --[[SOULWELL_MOP]]] = { spell = 6262, name = "Soulwell", radius = 2, draw = "always" },
    [303148 --[[SOULWELL]]] = { spell = 6262, name = "Soulwell", radius = 2, draw = "always" },
    [207387 --[[REFRESHMENT_TABLE_MOP]]] = { spell = 42955, name = "Refreshment Table", radius = 2, draw = "always" },
    [211363 --[[REFRESHMENT_TABLE_2]]] = { spell = 42955, name = "Refreshment Table", radius = 2, draw = "always" },
    [233282 --[[REFRESHMENT_TABLE]]] = { spell = 42955, name = "Refreshment Table", radius = 2, draw = "always" },
    [59262 --[[DEMONIC_GATEWAY]]] = { spell = 111771, name = "Demonic Gateway", radius = 2, draw = "always" },
    [191083 --[[DEMONIC_CIRCLE]]] = { spell = 237559, name = "Demonic Circle", radius = 2, draw = "always" },
}
AA.ListDefaults.cast_circles_on_player = {
    -- drawings_gui.lua `local S`, verbatim
    [1513 --[[SCARE_BEAST]]] = true,
    [118 --[[POLYMORPH_1]]] = true,
    [161372 --[[POLYMORPH_2]]] = true,
    [460392 --[[POLYMORPH_3]]] = true,
    [28272 --[[POLYMORPH_4]]] = true,
    [161355 --[[POLYMORPH_5]]] = true,
    [161354 --[[POLYMORPH_6]]] = true,
    [61780 --[[POLYMORPH_7]]] = true,
    [61721 --[[POLYMORPH_8]]] = true,
    [161353 --[[POLYMORPH_9]]] = true,
    [277792 --[[POLYMORPH_10]]] = true,
    [321395 --[[POLYMORPH_11]]] = true,
    [321395 --[[POLYMORPH_12]]] = true,
    [61305 --[[POLYMORPH_13]]] = true,
    [126819 --[[POLYMORPH_14]]] = true,
    [277787 --[[POLYMORPH_15]]] = true,
    [28271 --[[POLYMORPH_16]]] = true,
    [391622 --[[POLYMORPH_17]]] = true,
    [33786 --[[CYCLONE]]] = true,
    [605 --[[MIND_CONTROL]]] = true,
    [51514 --[[HEX_1]]] = true,
    [210873 --[[HEX_2]]] = true,
    [211015 --[[HEX_3]]] = true,
    [211004 --[[HEX_4]]] = true,
    [211010 --[[HEX_5]]] = true,
    [277778 --[[HEX_6]]] = true,
    [277784 --[[HEX_7]]] = true,
    [269352 --[[HEX_8]]] = true,
    [309328 --[[HEX_9]]] = true,
    [20066 --[[REPENTANCE]]] = true,
    [360806 --[[SLEEP_WALK]]] = true,
    [5782 --[[FEAR]]] = true,
    [6358 --[[SEDUCTION]]] = true,
    [2637 --[[HIBERNATE]]] = true,
    [145067 --[[TURN_EVIL]]] = true,
    [113792 --[[PSYCHIC_TERROR]]] = true,
    [115268 --[[MESMERIZE]]] = true,
    [116858 --[[CHAOS_BOLT]]] = true,
    [19434 --[[AIMED_SHOT]]] = true,
    [365350 --[[ARCANE_SURGE]]] = true,
    [370965 --[[THE_HUNT]]] = true,
}

return true
