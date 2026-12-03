-- Priest Holy (Forever) -- spells.lua
--
-- EVERY SPELL IS NAMED, NOT NUMBERED, except the four marked FIXED ID below. On
-- Classic an id is one RANK; AA.Classic resolves a name to the best rank the
-- SPELLBOOK confirms and re-resolves it on every read, so nothing here goes
-- stale as the character levels.
--
-- === WHERE THE NAMES COME FROM ===========================================
--
-- Every name was checked present under the PRIEST mask in
-- aa/data/classic_beta/class_spells.lua (the client's own DB2, build 69913)
-- with these chain lengths (verified by loading that file, 2026-11-16):
-- Smite 8, Holy Fire 8, Shadow Word: Pain 8, Mind Blast 9, Shoot 1, Lesser
-- Heal 3, Heal 4, Flash Heal 7, Greater Heal 5, Renew 20, Power Word: Shield
-- 10, Prayer of Healing 5, Prayer of Mending 4, Holy Nova 12, Dispel Magic 2,
-- Cure Disease 1, Abolish Disease 1, Resurrection 5, Fade 6, Desperate Prayer
-- 7, Psychic Scream 4, Fear Ward 1, Inner Fire 6, Power Word: Fortitude 6,
-- Prayer of Fortitude 2, Divine Spirit 4, Prayer of Spirit 1, Shadow
-- Protection 3, Prayer of Shadow Protection 1.
--
-- THE GUIDE: Method's WoW Forever Holy Priest pages (rotation-and-playstyle,
-- talents; patch 1.60.1, updated 10 Nov 2026). Its Raid and Dungeon priority
-- lists are Prayer of Mending on cooldown, Power Word: Shield on spikes, Inner
-- Focus + Prayer of Healing for group burst, Flash Heal (with Holy Binding),
-- and downranked Greater Heal / Heal alternated with Renew and Prayer of
-- Mending to proc Litany of Light. Every one of those is bound below.
--
-- === FIXED IDS (single-sourced, Known()-gated) ===========================
--
--   greaterHealR1  2060     Greater Heal rank 1, 2060@40 in class_spells.lua. The guide
--                           asks for "Greater Heal (Rank 1) for main
--                           tank-healing with Inspiration". Cast by id so the
--                           framework does not up-rank it.
--   healR2         2055     Heal rank 2 (2055@22), guide: "Heal (Rank 2 / Rank 4)".
--   healR4         6064     Heal rank 4 (6064@34).
--   innerFocus     14751    The Inner Focus TALENT: aa/data/classic_beta/
--                           talent_builds.lua node 105844, spell 14751, which its
--                           generator checked against the client's
--                           TraitDefinition table. It is NOT in class_spells.lua,
--                           so it has no name chain and must be bound by id.
--   (none of the four is cast unless Spell:Known() says the spellbook has it.)
--
-- === DELIBERATELY ABSENT =================================================
--
--   * RUNE ABILITIES -- Circle of Healing (401946), Binding Heal (401937...),
--     Pain Suppression, Power Word: Barrier, Shadowfiend, Dispersion, Mind
--     Sear/Spike, Vampiric Touch. They resolve in class_spells.lua, but Method's
--     Forever guides never mention a rune, and no id below is guessed at: they
--     are not bound rather than bound on faith.
--   * SPIRIT OF REDEMPTION is a passive that plays while DEAD; nothing here runs
--     when the character is dead.
--   * LIGHTWELL (724@40) places an object; the framework has no model for it.
--   * HOLY BINDING is a talent passive ("Flash Heal heals you for 50%").
--   * RACIAL QUEST ABILITIES (Starshards, Chastise ...) are not healing.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Holy Priest (Forever) cannot load: AA.Classic is unavailable, and this "
            .. "bundle needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- A helpful spell does not care where we are pointed, so the framework must not
-- turn the character toward the friend every tick.
local FRIEND = { face = false }

ns.spells = C.Spells({
    -- healing
    lesserHeal      = { "Lesser Heal", FRIEND },
    heal            = { "Heal", FRIEND },
    flashHeal       = { "Flash Heal", FRIEND },
    greaterHeal     = { "Greater Heal", FRIEND },
    renew           = { "Renew", FRIEND },
    prayerOfHealing = { "Prayer of Healing", FRIEND },
    prayerOfMending = { "Prayer of Mending", FRIEND },
    holyNova        = { "Holy Nova", FRIEND },
    powerWordShield = { "Power Word: Shield", FRIEND },
    desperatePrayer = { "Desperate Prayer", FRIEND },

    -- FIXED IDS (see the header)
    greaterHealR1   = { 2060, FRIEND },
    healR2          = { 2055, FRIEND },
    healR4          = { 6064, FRIEND },
    innerFocus      = { 14751, FRIEND },

    -- dispels and utility
    dispelMagic     = { "Dispel Magic", FRIEND },
    -- the same spell aimed at an ENEMY buff: that one needs facing, so it is its own object
    purge           = "Dispel Magic",
    cureDisease     = { "Cure Disease", FRIEND },
    abolishDisease  = { "Abolish Disease", FRIEND },
    resurrection    = { "Resurrection", FRIEND },
    fearWard        = { "Fear Ward", FRIEND },
    fade            = { "Fade", FRIEND },
    psychicScream   = "Psychic Scream",

    -- damage, for the idle-healer branch
    smite           = "Smite",
    holyFire        = "Holy Fire",
    shadowWordPain  = "Shadow Word: Pain",
    shoot           = { "Shoot", { face = false } },

    -- buffs. The Prayer variants are the raid versions of the same buff slot and
    -- are bound so they can satisfy the single-target check: a raid's Prayer of
    -- Fortitude must not make us re-cast a weaker Power Word: Fortitude for ever.
    fortitude        = { "Power Word: Fortitude", FRIEND },
    prayerFortitude  = { "Prayer of Fortitude", FRIEND },
    innerFire        = { "Inner Fire", FRIEND },
    divineSpirit     = { "Divine Spirit", FRIEND },
    prayerSpirit     = { "Prayer of Spirit", FRIEND },
    shadowProtect    = { "Shadow Protection", FRIEND },
    prayerShadowProt = { "Prayer of Shadow Protection", FRIEND },
})

-- === SAY WHICH NAMES HAVE NO RANK CHAIN AT ALL ==========================
--
-- A name with no chain can never resolve and would sit in the rotation as a
-- permanently dead branch. Fixed-id spells have no name chain by design.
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
        AA.Log:Warn("Rotation", "Holy Priest (Forever): no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
