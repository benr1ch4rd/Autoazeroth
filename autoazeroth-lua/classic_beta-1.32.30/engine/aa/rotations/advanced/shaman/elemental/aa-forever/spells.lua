-- Elemental Shaman (Forever) -- spells.lua
--
-- NAMED, NOT NUMBERED. On Classic an id is one RANK; AA.Classic resolves a name to
-- the best rank the SPELLBOOK confirms and re-resolves on every read, so nothing
-- here names a rank and nothing goes stale. Spell:Known() gates each branch: a
-- spell that is not learned is a branch that does not fire, never an error.
--
-- EVERY NAME below is a key in AA.ClassSpells.SHAMAN (aa/data/classic_beta/
-- class_spells.lua, generated from the client's own DB2), checked by the offline
-- test; the level it unlocks is beside it. THREE ARE BOUND BY ID because they are
-- talents or racials and so have no row in that table; each is flagged where it is
-- bound and is Known()-gated, so a wrong id is inert rather than a wedged rotation.
--
-- NOT BOUND, ON PURPOSE: Stormstrike, Riptide, Maelstrom Weapon and the rest of the
-- other two specs (not Elemental's); Fire Nova TOTEM (there is none -- Fire Nova is a
-- spell here and needs a fire totem on the bar); Tremor and the resistance totems and
-- Cure Poison / Cure Disease (answer a debuff TYPE this spec does not drive).
--
-- check_dead_spells.py cannot see this file: its declaration regex wants a CALL on
-- the right-hand side (`Foo = spell(123)`), and this is the classic dialect, a bare
-- string inside C.Spells({...}). Its "clean" is VACUOUS here; the declared-vs-
-- dispatched check was done by the author's offline script instead.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Elemental Shaman (Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end

-- NO { face = false } ANYWHERE: every self-centred spell here (totems, imbues,
-- shields, Fire Nova, racials) is cast with Cast(player), which the framework
-- never turns the character for.
ns.spells = C.Spells({
    -- === DAMAGE ===
    lightningBolt        = "Lightning Bolt", -- 1
    chainLightning       = "Chain Lightning", -- 32
    flameShock           = "Flame Shock", -- 10
    fireNova             = "Fire Nova", -- 12; a spell here, not a totem
    lavaBurst            = "Lava Burst", -- 30, rune; off by default
    earthShock           = "Earth Shock", -- 4; the interrupt
    purge                = "Purge", -- 12

    -- === SHIELDS AND HEALING ===
    lightningShield      = "Lightning Shield", -- 8
    waterShield          = "Water Shield", -- 20
    healingWave          = "Healing Wave", -- 1
    lesserHealingWave    = "Lesser Healing Wave", -- 20

    -- === TOTEMS ===
    searingTotem         = "Searing Totem", -- 10, fire
    magmaTotem           = "Magma Totem", -- 26, fire
    flametongueTotem     = "Flametongue Totem", -- 28, fire
    strengthOfEarthTotem = "Strength of Earth Totem", -- 10, earth
    stoneskinTotem       = "Stoneskin Totem", -- 4, earth
    manaSpringTotem      = "Mana Spring Totem", -- 26, water
    healingStreamTotem   = "Healing Stream Totem", -- 20, water
    windfuryTotem        = "Windfury Totem", -- 32, air
    graceOfAirTotem      = "Grace of Air Totem", -- 42, air
    groundingTotem       = "Grounding Totem", -- 30, air

    -- === BY ID (SINGLE-SOURCED, KNOWN()-GATED) ===
    lightningMastery     = 16166, -- talent node 104758 spell; spell_data.lua names it Elemental Mastery, 15 s
    bloodFury            = 20572, -- racial; id_spell.lua classic_beta BLOODFURY, spell_data.lua
    berserking           = 20554, -- racial; id_spell.lua classic_beta BERSERKING, spell_data.lua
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
        AA.Log:Warn("Rotation", "Elemental Shaman (Forever): no rank chain on this build for %s, so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
