-- Enhancement Shaman (Forever) -- spells.lua
--
-- NAMED, NOT NUMBERED. On Classic an id is one RANK; AA.Classic resolves a name to
-- the best rank the SPELLBOOK confirms and re-resolves on every read. Spell:Known()
-- gates each branch: a spell that is not learned is a branch that does not fire.
--
-- EVERY NAME below is a key in AA.ClassSpells.SHAMAN (aa/data/classic_beta/
-- class_spells.lua), checked by the offline test. THREE ARE BOUND BY ID because
-- they are talents or racials with no row in that table; each is flagged where it
-- is bound and is Known()-gated, so a wrong id is inert.
--
-- STORMSTRIKE is id 17364: the spell the client's trait table gives the Enhancement
-- talent "Stormstrike" (node 104743), and the id the sibling levelling bundle binds.
-- It is not in spell_data.lua (no duration or cast time to record), so it is
-- single-sourced in this repo.
--
-- MAELSTROM WEAPON is not a spell the player casts, it is a stacking aura, so it is
-- not bound here: the actor reads aura 408505 by id.
--
-- check_dead_spells.py cannot see this file (see the Elemental bundle's note): its
-- "clean" is VACUOUS for the classic C.Spells dialect.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Enhancement Shaman (Forever) cannot load: AA.Classic is unavailable.")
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
    earthShock           = "Earth Shock", -- 4; also the interrupt
    fireNova             = "Fire Nova", -- 12; a spell here, not a totem
    lavaLash             = "Lava Lash", -- rune; off by default
    moltenBlast          = "Molten Blast", -- rune; off by default
    rageOfTheFarseer     = "Rage of the Farseer", -- 1; id 425336 in class_spells.lua
    purge                = "Purge", -- 12

    -- === IMBUES, SHIELDS AND HEALING ===
    windfuryWeapon       = "Windfury Weapon", -- 30
    flametongueWeapon    = "Flametongue Weapon", -- 0
    rockbiter            = "Rockbiter Weapon", -- 0
    frostbrandWeapon     = "Frostbrand Weapon", -- 0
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
    stormstrike          = 17364, -- talent node 104743 spell (talent_builds.lua); not a key in class_spells.lua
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
        AA.Log:Warn("Rotation", "Enhancement Shaman (Forever): no rank chain on this build for %s, so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
