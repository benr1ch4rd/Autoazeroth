-- Paladin Retribution (Forever) -- spells.lua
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
--   1310735  Unsealed Wrath (talent spell). Sources: Method Ret pages link spell=1310735;
--            aa/data/classic_beta/talent_builds.lua node 105692 (spell = 1310735);
--            class_spells.lua lists the id as "Twist of Light". Whether the STACK AURA has
--            this same id is UNVERIFIED: if not, stacks read 0 and the swap never fires.
-- Source for the rotation itself: Method WoW Forever Retribution Paladin guide, https://www.method.gg/wow-forever/class-guides/retribution-paladin (+ /talents, /rotation-and-playstyle, /bis-gear-and-stats), fetched 2026-11-16, patch 1.60.1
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
        AA.Log:Error("Rotation", "Paladin Retribution (Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end

ns.spells = C.Spells({
    sealCommand          = "Seal of Command",  -- talent (Ret row 3); chain 20375/20915/20918-20920
    sealRighteousness    = "Seal of Righteousness",  -- chain ends 20293, matches Method
    sealWisdom           = "Seal of Wisdom",  -- L38; Method uses it for mana
    sealLight            = "Seal of Light",  -- L30
    sealMartyrdom        = "Seal of Martyrdom",  -- rune seal
    judgement            = "Judgement",  -- L4, 20271 as Method links it
    swiftJudgement       = "Swift Judgement",  -- chain 1310994 = the talent id Method links
    holyStrike           = "Holy Strike",  -- L6; chain ends 10333, matches Method
    holyShock            = "Holy Shock",  -- chain starts 1311606, the id Method links
    exorcism             = "Exorcism",  -- chain contains 415073 and 10314 (Method links 415073)
    hammerOfWrath        = "Hammer of Wrath",  -- L44; chain 24275/24274/24239
    consecration         = "Consecration",  -- L20; chain ends 20924, matches Method
    divineStorm          = "Divine Storm",  -- rune, chain 407778/407784
    hammerOfRighteous    = "Hammer of the Righteous",  -- L40 rune 407632
    holyWrath            = "Holy Wrath",  -- L50
    avengingWrath        = "Avenging Wrath",  -- rune 407788
    rebuke               = "Rebuke",  -- rune 425609
    hammerOfJustice      = "Hammer of Justice",  -- L8
    layOnHands           = "Lay on Hands",  -- L10
    divineShield         = "Divine Shield",  -- L34, chain 642/1020
    divineProtection     = "Divine Protection",  -- L6
    holyLight            = "Holy Light",  -- PAIRED-RANK twins, see top of file
    flashOfLight         = "Flash of Light",  -- PAIRED-RANK twins, see top of file
    righteousFury        = "Righteous Fury",  -- chain 407627 / 25780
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
    unsealedWrath        = 1310735,  -- ID-BOUND, single-sourced: Unsealed Wrath, the Ret capstone talent; Method links spell=1310735. class_spells.lua names the same id "Twist of Light"; talent_builds.lua names the trait "Unsealed Wrath". Used for Known() only.
})

-- Ids that are NOT spell objects: aura / talent ids read by actor.lua through the
-- framework's aura accessors. Single-sourced; see the notes at the top.
ns.ids = {
    unsealedWrath    = 1310735,  -- aura id the stack read uses. UNVERIFIED that the stack aura shares the talent id; inert if it does not.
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
        AA.Log:Warn("Rotation", "Paladin Retribution (Forever): no rank chain on this build for %s, so those branches can never fire.",
            table.concat(missing, ", "))
    end
end

return ns.spells
