-- Paladin Holy (Forever) -- spells.lua
-- TIER 0. Spell objects and ids ONLY.
--
-- EVERY SPELL IS NAMED, NOT NUMBERED, where a name exists. On Classic an id is one
-- RANK and the character levels through the cap, so AA.Classic resolves a name to
-- the best rank the SPELLBOOK confirms, re-resolved on every read. Every name below
-- is a key in AA.ClassSpells.PALADIN (aa/data/classic_beta/class_spells.lua,
-- generated from the client's own DB2, build_70532) -- checked by script at
-- authoring time, 0 missing.
--
-- NUMERIC IDS (single-sourced, each flagged where it is used):
--   20216    Divine Favor     (Method + talent_builds.lua node 105325)
--   1328548  Oath of Light    (Method + talent_builds.lua node 105330)
--   437063   Infusion of Light PROC buff (measured live 2026-11-21; 426065 is the talent)
-- Both cast ids are Known()-gated, and both were confirmed live on 2026-11-21.
-- Source for the rotation itself: Method WoW Forever Holy Paladin guide, https://www.method.gg/wow-forever/class-guides/holy-paladin (+ /talents, /rotation-and-playstyle, /bis-gear-and-stats), fetched 2026-11-16, patch 1.60.1
--
-- NO { face = false } ANYWHERE: the framework only turns the character for a cast
-- aimed at something other than "player", and every self-centred spell here is cast
-- with Cast(player).
--
-- THE PAIRED-RANK HAZARD: Holy Light, Flash of Light and Holy Shock pair real ranks
-- with ZERO-COST twins at the same level (aa-classic/spells.lua, measured 2026-09-30),
-- and the framework resolves from the END of the chain. actor.lua carries the same
-- self-disabling pin the aa-classic paladin uses.

local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Paladin Holy (Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end

ns.spells = C.Spells({
    sealWisdom           = "Seal of Wisdom",  -- L38; Method uses it for mana
    sealLight            = "Seal of Light",  -- L30
    sealRighteousness    = "Seal of Righteousness",  -- chain ends 20293, matches Method
    judgement            = "Judgement",  -- L4, 20271 as Method links it
    holyLight            = "Holy Light",  -- PAIRED-RANK twins, see top of file
    flashOfLight         = "Flash of Light",  -- PAIRED-RANK twins, see top of file
    divineLight          = "Divine Light",  -- rune 458856
    holyShock            = "Holy Shock",  -- chain starts 1311606, the id Method links
    lightsVigil          = "Light's Vigil",  -- chain 1310911/1311590/1311595, 1310911 is the id Method links
    layOnHands           = "Lay on Hands",  -- L10
    divineShield         = "Divine Shield",  -- L34, chain 642/1020
    divineProtection     = "Divine Protection",  -- L6
    devotionAura         = "Devotion Aura",  -- L1
    retributionAura      = "Retribution Aura",  -- L16
    concentrationAura    = "Concentration Aura",  -- L22
    blessingOfMight      = "Blessing of Might",  -- L4
    blessingOfKings      = "Blessing of Kings",  -- L20
    blessingOfWisdom     = "Blessing of Wisdom",  -- L14
    blessingOfLight      = "Blessing of Light",  -- L40
    greaterMight         = "Greater Blessing of Might",  -- read as `extra` only, never cast
    greaterKings         = "Greater Blessing of Kings",  -- read as `extra` only, never cast
    greaterWisdom        = "Greater Blessing of Wisdom",  -- read as `extra` only, never cast
    greaterLight         = "Greater Blessing of Light",  -- read as `extra` only, never cast
    cleanse              = "Cleanse",  -- L42
    purify               = "Purify",  -- L8
    redemption           = "Redemption",  -- resurrection
    divineFavor          = 20216,  -- ID-BOUND, single-sourced: Divine Favor, a Holy talent; Method links spell=20216; talent_builds.lua node 105325 (spell = 20216). NOT a key in class_spells.lua, so it cannot be bound by name.
    oathOfLight          = 1328548,  -- ID-BOUND, single-sourced: Oath of Light, a new Forever Holy talent; Method links spell=1328548; talent_builds.lua node 105330 (spell = 1328548). NOT in class_spells.lua. MEASURED LIVE 2026-11-21: CastSpellByID(1328548) casts it (the 300 s buff refreshed).
})

-- Ids that are NOT spell objects: aura / talent ids read by actor.lua through the
-- framework's aura accessors. Single-sourced; see the notes at the top.
ns.ids = {
    -- Infusion of Light. 426065 is the TALENT (talent_builds.lua node 110873): a dummy
    -- aura (EffectAura 4), never the buff that procs. The proc is 437063 (15 s, next
    -- Holy Light 1.0 s faster): MEASURED LIVE 2026-11-21, a Flash of Light crit on a
    -- level 60 Forever paladin put 437063 on the player. 53672 (the older 15 s Holy
    -- Light cast-time variant, spell_data.lua) is kept as a harmless second read.
    infusionOfLight  = { 437063, 53672 },
    oathOfLight      = 1328548,  -- Oath of Light buff id read on the target. MEASURED LIVE 2026-11-21: the buff carries the spell id 1328548.
}

-- One log line at load for any name with no rank chain on this build (a patch can
-- rename a spell under us). Only on a paladin: on another class every name would
-- read as broken, which is noise.
local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
local okClass, myClass = pcall(function()
    return C.player and C.player.class
end)
if okClass and myClass == "PALADIN" and CS and CS.Ranks and AA.Log then
    local missing = {}
    for _, spell in pairs(ns.spells) do
        if type(spell.name) == "string" then
            local ok, chain = pcall(CS.Ranks, CS, spell.name)
            if not ok or type(chain) ~= "table" or #chain == 0 then
                missing[#missing + 1] = spell.name
            end
        end
    end
    if #missing > 0 then
        table.sort(missing)
        AA.Log:Warn("Rotation", "Paladin Holy (Forever): no rank chain on this build for %s, so those branches can never fire.",
            table.concat(missing, ", "))
    end
end

return ns.spells
