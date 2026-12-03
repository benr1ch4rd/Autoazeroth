-- Priest Shadow (Forever) -- spells.lua
--
-- EVERY SPELL IS NAMED, NOT NUMBERED. On Classic an id is one RANK; AA.Classic
-- resolves a name to the best rank the SPELLBOOK confirms and re-resolves it on
-- every read, so nothing here goes stale as the character levels. The one fixed
-- number in this bundle is SHADOWFORM_ID in actor.lua (15473), used only to read
-- the form bar; both its sources are listed there.
--
-- === WHERE THE NAMES COME FROM ===========================================
--
-- Every name was verified by loading aa/data/classic_beta/class_spells.lua (the
-- client's own DB2, build 69913) on 2026-11-16. Chain lengths under the PRIEST
-- mask: Smite 8, Mind Blast 9, Shadow Word: Pain 8, Devouring Plague 6 (2944@20
-- ... 19280@60), Shadow Word: Death 5 (401955@0 then 1309595@32 ...), Mind Flay 6
-- (15407@20 ...), Vampiric Embrace 1 (15286@30), Shadowform 1 (15473@0, a
-- talent), Silence 1 (15487, a talent), Shoot 1, Power Word: Shield 10, Fade 6,
-- Psychic Scream 4, Desperate Prayer 7, Lesser Heal 3, Heal 4, Flash Heal 7,
-- Renew 20, Fear Ward 1, Inner Fire 6, Power Word: Fortitude 6, Prayer of
-- Fortitude 2, Divine Spirit 4, Prayer of Spirit 1, Shadow Protection 3, Prayer of
-- Shadow Protection 1, Touch of Weakness 12, Shadowguard 12, Hex of Weakness 6.
--
-- THE GUIDE: Method's WoW Forever Shadow Priest pages (rotation-and-playstyle and
-- talents, patch 1.60.1, updated 4 Nov 2026). The spells it names are all bound:
-- Mind Blast, Shadow Word: Pain, Devouring Plague, Shadow Word: Death, Mind Flay,
-- Vampiric Embrace, Shadowform, Power Word: Shield (castable in Shadowform), Power
-- Word: Fortitude, Divine Spirit, Shadow Protection, Fear Ward.
--
-- Method also says four spells became BASELINE in Forever: Shadow Word: Death,
-- Fear Ward, Devouring Plague and Divine Spirit. class_spells.lua agrees for the
-- last three (levels 20 / 20 / 30) and carries Shadow Word: Death at level 0 for
-- its first rank, then 32 ... -- the Method leveling table says level 32.
--
-- === DELIBERATELY ABSENT =================================================
--
--   * RUNE ABILITIES -- Vampiric Touch (402668), Mind Sear (413259), Mind Spike
--     (431655), Shadowfiend (401977), Dispersion (425294), Void Plague (425204).
--     They resolve in class_spells.lua, but Method's Forever pages never mention
--     a rune, so none is bound on faith. A character that has one will find it
--     simply not used; adding it is one line here plus one branch.
--   * Mind Control, Mind Vision, Levitate, Shackle Undead, Dispel Magic: utility.
--   * Resurrection and any party heal: Shadowform blocks Holy spells.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Shadow Priest (Forever) cannot load: AA.Classic is unavailable, and this "
            .. "bundle needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- A helpful spell does not care where we are pointed.
local FRIEND = { face = false }

ns.spells = C.Spells({
    -- Method's single-target and cleave priority
    mindBlast        = "Mind Blast",
    shadowWordPain   = "Shadow Word: Pain",
    devouringPlague  = "Devouring Plague",
    shadowWordDeath  = "Shadow Word: Death",
    mindFlay         = "Mind Flay",
    vampiricEmbrace  = "Vampiric Embrace",
    shadowform       = { "Shadowform", FRIEND },
    silence          = "Silence",

    -- filler before Mind Flay exists, and the wand
    smite            = "Smite",
    shoot            = { "Shoot", { face = false } },

    -- survival. Power Word: Shield is the one Holy-school spell Shadowform keeps.
    powerWordShield  = { "Power Word: Shield", FRIEND },
    fade             = { "Fade", FRIEND },
    psychicScream    = "Psychic Scream",
    desperatePrayer  = { "Desperate Prayer", FRIEND },
    lesserHeal       = { "Lesser Heal", FRIEND },
    heal             = { "Heal", FRIEND },
    flashHeal        = { "Flash Heal", FRIEND },
    renew            = { "Renew", FRIEND },

    -- buffs. The Prayer variants share the buff slot and satisfy the check.
    fortitude        = { "Power Word: Fortitude", FRIEND },
    prayerFortitude  = { "Prayer of Fortitude", FRIEND },
    innerFire        = { "Inner Fire", FRIEND },
    divineSpirit     = { "Divine Spirit", FRIEND },
    prayerSpirit     = { "Prayer of Spirit", FRIEND },
    shadowProtect    = { "Shadow Protection", FRIEND },
    prayerShadowProt = { "Prayer of Shadow Protection", FRIEND },
    fearWard         = { "Fear Ward", FRIEND },

    -- the race-specific kit (see the levelling bundle's header for the table)
    touchOfWeakness  = { "Touch of Weakness", FRIEND },
    shadowguard      = { "Shadowguard", FRIEND },
    hexOfWeakness    = "Hex of Weakness",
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
        AA.Log:Warn("Rotation", "Shadow Priest (Forever): no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
