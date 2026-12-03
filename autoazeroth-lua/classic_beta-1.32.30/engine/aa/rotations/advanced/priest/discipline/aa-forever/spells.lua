-- Priest Discipline (Forever) -- spells.lua
--
-- EVERY SPELL IS NAMED, NOT NUMBERED, except the four marked FIXED ID below. On
-- Classic an id is one RANK; AA.Classic resolves a name to the best rank the
-- SPELLBOOK confirms and re-resolves it on every read.
--
-- === DISCIPLINE HAS NO METHOD PAGE =======================================
--
-- https://www.method.gg/wow-forever/class-guides/ lists "Discipline Priest" with
-- no link (checked 2026-11-16), so this bundle is NOT a copy of a Method guide.
-- Its basis, said plainly:
--
--   * Method's HOLY guide (rotation-and-playstyle + talents, patch 1.60.1,
--     10 Nov 2026) describes a "Disc/Holy Penance & Soul Warding" 21/30/0 build
--     for 5-mans and gives the Discipline-relevant priorities: Penance is "an
--     instant tick of healing", Improved Healing cuts its mana cost, Power Word:
--     Shield is cast proactively on damage dealers, Soul Warding removes the
--     shield's cooldown. Those are bound below.
--   * Method's PRIEST LEVELING guide (updated 14 Nov 2026): Discipline is the
--     1-39 levelling tree, with Power Word: Shield pre-cast, Mind Blast, Shadow
--     Word: Pain and the wand as damage. That is the idle-damage branch here.
--   * Everything about Power Infusion, Divine Aegis and Pain Suppression is NOT
--     from Method. Power Infusion (10060) and the talent ids come from the
--     client's own data; see the list of single-sourced ids below.
--
-- === NAMES (all verified by loading class_spells.lua, 2026-11-16) ========
--
-- Chain lengths under the PRIEST mask: Smite 8, Holy Fire 8, Shadow Word: Pain
-- 8, Mind Blast 9, Mana Burn 5, Shoot 1, Lesser Heal 3, Heal 4, Flash Heal 7,
-- Greater Heal 5, Renew 20, Power Word: Shield 10, Penance 12 (three ids per
-- rank step, which the resolver walks highest first), Power Infusion 1 (10060@40),
-- Pain Suppression 1 (402004), Prayer of Healing 5, Prayer of Mending 4, Dispel
-- Magic 2, Cure Disease 1, Abolish Disease 1, Resurrection 5, Fade 6, Desperate
-- Prayer 7, Psychic Scream 4, Fear Ward 1, Inner Fire 6, Power Word: Fortitude 6,
-- Prayer of Fortitude 2, Divine Spirit 4, Prayer of Spirit 1, Shadow Protection
-- 3, Prayer of Shadow Protection 1.
--
-- === SINGLE-SOURCED, Known()-GATED, AND WHAT IS NOT KNOWN ================
--
--   Penance 402174..  The Discipline talent (talent_builds.lua node 105834). Its
--                     effect on an ENEMY is not documented anywhere this repo can
--                     see; Method only says it heals. It is therefore cast at
--                     friends by default, and at enemies only behind
--                     dpr_penance_enemy (OFF).
--   Pain Suppression 402004  A rune ability in class_spells.lua ("Engrave Boots
--                     - Pain Suppression"). Method's Forever pages never mention
--                     runes, so whether it exists for a player is UNKNOWN. It is
--                     bound, OFF by default, throttled, and dark without
--                     Spell:Known().
--
-- FIXED IDS (class_spells.lua chains unless noted; all Known()-gated):
--   greaterHealR1  2060   Greater Heal rank 1 (2060@40)
--   healR2         2055   Heal rank 2 (2055@22)
--   healR4         6064   Heal rank 4 (6064@34)
--   innerFocus     14751  the Inner Focus TALENT: talent_builds.lua node 105844,
--                         checked by its generator against the client's
--                         TraitDefinition table; it has no class_spells name chain.
--
-- === DELIBERATELY ABSENT =================================================
--
--   * Divine Aegis, Renewed Hope, Twin Disciplines, Soul Warding, Meditation,
--     Mental Strength: passives, nothing to cast.
--   * Power Word: Barrier (425207), Shadowfiend (401977), Dispersion (425294):
--     rune abilities, no Method source, ground-placed or unverifiable.
--   * Mind Control, Shackle Undead, Levitate: utility, not a priority.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Discipline Priest (Forever) cannot load: AA.Classic is unavailable, and this "
            .. "bundle needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- A helpful spell does not care where we are pointed.
local FRIEND = { face = false }

ns.spells = C.Spells({
    -- the Discipline core
    powerWordShield = { "Power Word: Shield", FRIEND },
    penance         = { "Penance", FRIEND },
    powerInfusion   = { "Power Infusion", FRIEND },
    painSuppression = { "Pain Suppression", FRIEND },

    -- healing
    lesserHeal      = { "Lesser Heal", FRIEND },
    heal            = { "Heal", FRIEND },
    flashHeal       = { "Flash Heal", FRIEND },
    greaterHeal     = { "Greater Heal", FRIEND },
    renew           = { "Renew", FRIEND },
    prayerOfHealing = { "Prayer of Healing", FRIEND },
    prayerOfMending = { "Prayer of Mending", FRIEND },
    desperatePrayer = { "Desperate Prayer", FRIEND },

    -- FIXED IDS (see the header)
    greaterHealR1   = { 2060, FRIEND },
    healR2          = { 2055, FRIEND },
    healR4          = { 6064, FRIEND },
    innerFocus      = { 14751, FRIEND },

    -- dispels and utility
    dispelMagic     = { "Dispel Magic", FRIEND },
    cureDisease     = { "Cure Disease", FRIEND },
    abolishDisease  = { "Abolish Disease", FRIEND },
    resurrection    = { "Resurrection", FRIEND },
    fearWard        = { "Fear Ward", FRIEND },
    fade            = { "Fade", FRIEND },
    psychicScream   = "Psychic Scream",

    -- damage, for the idle branch
    smite           = "Smite",
    holyFire        = "Holy Fire",
    shadowWordPain  = "Shadow Word: Pain",
    mindBlast       = "Mind Blast",
    manaBurn        = "Mana Burn",
    shoot           = { "Shoot", { face = false } },

    -- buffs; the Prayer variants satisfy the single-target check (same slot)
    fortitude        = { "Power Word: Fortitude", FRIEND },
    prayerFortitude  = { "Prayer of Fortitude", FRIEND },
    innerFire        = { "Inner Fire", FRIEND },
    divineSpirit     = { "Divine Spirit", FRIEND },
    prayerSpirit     = { "Prayer of Spirit", FRIEND },
    shadowProtect    = { "Shadow Protection", FRIEND },
    prayerShadowProt = { "Prayer of Shadow Protection", FRIEND },
})

-- === SAY WHICH NAMES HAVE NO RANK CHAIN AT ALL ==========================
local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
if CS and CS.Ranks and AA.Log then
    local missing = {}
    for _, spell in pairs(ns.spells) do
        if not rawget(spell, "_fixedId") then
            local ok, chain = pcall(CS.Ranks, CS, spell.name)
            if not ok or type(chain) ~= "table" or #chain == 0 then
                missing[#missing + 1] = tostring(spell.name)
            end
        end
    end
    if #missing > 0 then
        table.sort(missing)
        AA.Log:Warn("Rotation", "Discipline Priest (Forever): no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
