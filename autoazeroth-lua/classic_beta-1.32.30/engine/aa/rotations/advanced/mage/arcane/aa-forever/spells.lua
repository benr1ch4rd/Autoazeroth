-- Mage Arcane (Forever) -- spells.lua
-- LOADS FIRST. Class guard, namespace, spell objects, ids. Nothing else.
--
-- EVERY SPELL IS NAMED, NOT NUMBERED, except the few listed under "named by id"
-- below. On Classic an id is one RANK; AA.Classic resolves a name to the best rank
-- the SPELLBOOK confirms, re-resolved on every read, so nothing here mentions a
-- rank and nothing goes stale. Spell:Known() gates every branch in actor.lua, so
-- an unlearned spell is a branch that does not fire, never an error.
--
-- === WHERE EVERY NAME AND ID COMES FROM ==================================
--
-- Names: aa/data/classic_beta/class_spells.lua, MAGE table (the client's own
-- SkillLineAbility + SpellName for build_70532). Fixed ids: the file named next to
-- each one. NOTHING IS FROM TRINITYCORE OR FROM THE RETAIL DATA FILES.
--
-- WoW Forever's mage is not the 1.12 mage: Arcane Blast, Arcane Wrath, Ice Lance,
-- Frostfire Bolt, Heating Up, Missile Barrage and Fingers of Frost exist here
-- (class_spells.lua and talent_builds.lua, tree 1112). The rotation is Method's
-- Forever guide for the spec (patch 1.60.1, updated 9 Nov 2026).
--
-- UNTESTED IN GAME.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Mage Arcane (Forever) cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- Class guard: another class's character must not build mage objects.
local okClass, class = pcall(function() return C.player and C.player.class end)
if okClass and type(class) == "string" and class ~= "MAGE" then return end

ns.spells = C.Spells({
    -- === THE ARCANE CORE ================================================
    -- Arcane Blast is a rune/talent spell: class_spells.lua chain 400574@20 1239696@30
    -- 1239697@40 1239699@50 1239700@60. Arcane Wrath 1326079@25 .. 1326082@60.
    arcaneBlast     = "Arcane Blast",
    arcaneWrath     = "Arcane Wrath",
    -- A CHANNEL. With Missile Barrage it is "fast and free"; the rotation never
    -- starts it without the proc (see actor.lua).
    arcaneMissiles  = "Arcane Missiles",

    -- === THE FIRE DIP ====================================================
    pyroblast       = "Pyroblast",
    fireBlast       = "Fire Blast",

    -- === AOE ============================================================
    -- Caster-centred, so `face = false`: the framework would otherwise turn the
    -- character for a spell that does not care where it points.
    arcaneExplosion = { "Arcane Explosion", { face = false } },
    -- Ground-targeted: AoECast, not Cast.
    flamestrike     = "Flamestrike",

    -- === CONTROL AND SURVIVAL ============================================
    -- `face = false` on the caster-centred ones: the framework would otherwise
    -- turn the character for a spell that does not care where it is pointed.
    frostNova       = { "Frost Nova", { face = false } },
    counterspell    = "Counterspell",
    iceBlock        = { "Ice Block", { face = false } },
    manaShield      = { "Mana Shield", { face = false } },
    evocation       = { "Evocation", { face = false } },

    -- === BUFFS ===========================================================
    -- Three armours, one slot: actor.lua picks the best KNOWN one by the setting.
    mageArmor       = { "Mage Armor", { face = false } },
    iceArmor        = { "Ice Armor", { face = false } },
    frostArmor      = { "Frost Armor", { face = false } },
    -- Brilliance is the group version and supersedes Intellect.
    arcaneIntellect = { "Arcane Intellect", { face = false } },
    arcaneBrilliance = { "Arcane Brilliance", { face = false } },

    -- === CONJURING ======================================================
    conjureWater    = { "Conjure Water", { face = false } },
    conjureFood     = { "Conjure Food", { face = false } },
    conjureAgate    = { "Conjure Mana Agate", { face = false } },
    conjureJade     = { "Conjure Mana Jade", { face = false } },
    conjureCitrine  = { "Conjure Mana Citrine", { face = false } },
    conjureRuby     = { "Conjure Mana Ruby", { face = false } },

    -- Mana-free filler. `face = false` because the wand is an auto-repeat the
    -- client aims itself.
    shoot           = { "Shoot", { face = false } },
})

-- === SPELLS NAMED BY ID, AND WHY ========================================
--
-- Presence of Mind and Arcane Power are TALENT-GRANTED spells with NO row in
-- class_spells.lua (the levelling bundle found "no rank chain" for both), so a
-- name cannot resolve them. They are bound by id:
--
--   12043  Presence of Mind   SINGLE-SOURCED: aa/data/classic_beta/talent_builds.lua
--                              node 105801 `spell` field (client TraitDefinition),
--                              and spell_data.lua row [12043] n="Presence of Mind".
--   12042  Arcane Power       SINGLE-SOURCED: same file, node 105798, and
--                              spell_data.lua row [12042] n="Arcane Power" (d=15).
--
-- Both are .Known()-gated by every use in actor.lua, so a wrong id is an inert
-- branch, not a wedged rotation. NOT verified in game that Known(12043) turns
-- true once the talent is bought.
ns.ids = {
    presenceOfMind = 12043,
    arcanePower    = 12042,
}
ns.spells.presenceOfMind = C.Spell(ns.ids.presenceOfMind, { face = false })
ns.spells.arcanePower    = C.Spell(ns.ids.arcanePower, { face = false })


-- === MANA GEMS, BY ITEM ID ================================================
--
-- Method has every Mage use Mana Ruby as a core mana tool ("Mana Ruby at <80%").
-- The four gems, best first, with ids and names from
-- aa/data/classic_beta/consumables.lua (the client's own item data):
--
--   8008  Mana Ruby     (reqLevel 58)    8007  Mana Citrine (reqLevel 48)
--   5513  Mana Jade     (reqLevel 38)    5514  Mana Agate   (reqLevel 23)
--
-- Item objects, not spells: using one is Item:Use(), which goes through the
-- engine's rebound UseItemByName (the only item-use path that works here).
-- The CONJURE spells that make them are named above (class_spells.lua MAGE:
-- Conjure Mana Agate 759@28, Jade 3552@38, Citrine 10053@48, Ruby 10054@58).
ns.gems = {
    C.Item(8008),   -- Mana Ruby
    C.Item(8007),   -- Mana Citrine
    C.Item(5513),   -- Mana Jade
    C.Item(5514),   -- Mana Agate
}

-- === SAY WHICH NAMES HAVE NO RANK CHAIN AT ALL ==========================
--
-- Everything above was verified at authoring time, but the client is what it is
-- at RUN time: a patch can rename a spell under us (Curse of Agony became Bane
-- of Agony). One line at load turns a silent dead branch into a visible one.
-- Spells bound by id are skipped: they have no chain by construction.
local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
if CS and CS.Ranks and AA.Log then
    local missing = {}
    for _, spell in pairs(ns.spells) do
        if spell._fixedId == nil then
            local ok, chain = pcall(CS.Ranks, CS, spell.name)
            if not ok or type(chain) ~= "table" or #chain == 0 then
                missing[#missing + 1] = tostring(spell.name)
            end
        end
    end
    if #missing > 0 then
        table.sort(missing)
        AA.Log:Warn("Rotation", "Mage Arcane (Forever): no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
