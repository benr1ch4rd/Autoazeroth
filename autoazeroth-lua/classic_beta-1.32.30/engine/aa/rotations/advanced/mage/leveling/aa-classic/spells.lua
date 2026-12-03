-- Mage Levelling (Classic) -- spells.lua
--
-- EVERY SPELL IS NAMED, NOT NUMBERED. On Classic an id is one RANK, and this
-- character is levelling from 1. AA.Classic resolves a name to the best rank the
-- SPELLBOOK confirms, re-resolved on every read, so nothing here mentions a rank
-- and nothing goes stale. It also means a spell learned at level 20 simply
-- starts working the moment it is trained -- Spell:Known() gates each branch, so
-- an unlearned spell is a branch that does not fire, not an error.
--
-- === EVERY NAME BELOW WAS CHECKED AGAINST THIS BUILD ====================
--
-- Not assumed from retail, and not from memory. ClassicSpells:Ranks was asked
-- for a rank chain for all 39 candidates under the MAGE class mask, live on
-- 1.60.1.69913. 35 came back with a real chain and are bound here.
--
-- FOUR HAVE NO CHAIN AT ALL and are deliberately NOT bound, because a name with
-- no chain can never resolve at any level and would sit in the rotation as a
-- permanently dead branch:
--
--   Evocation          Presence of Mind
--   Arcane Power       Detect Magic
--
-- EVOCATION'S ABSENCE IS WORTH A SECOND LOOK by whoever picks this up. It is the
-- mage's mana button in every other version of the game, so "not on this build"
-- is a surprising answer rather than an obvious one. The warlock bundle hit the
-- same shape and the conclusion there was wrong: Curse of Agony was not missing,
-- it was RENAMED to Bane of Agony, and searching for the retail name found
-- nothing. The honest position is that no name we tried resolves -- which is a
-- question about the name, not proof the ability is gone. A spellbook walk at
-- the level it would be trained will settle it.
--
-- Presence of Mind and Arcane Power are TALENTS, so their absence at level 1 is
-- expected and means nothing yet.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Mage levelling cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

ns.spells = C.Spells({
    -- === NUKES ==========================================================
    -- Chain lengths measured on this build, so the arc is known in advance:
    -- Fireball 12 ranks, Frostbolt 11, Fire Blast 14, Arcane Missiles 8.
    fireball        = "Fireball",
    frostbolt       = "Frostbolt",
    -- A CHANNEL. It keeps firing on its own once started, so the actor must not
    -- re-issue it -- see the note on the branch in actor.lua.
    arcaneMissiles  = "Arcane Missiles",
    -- Instant, short cooldown. The only damage available while moving.
    fireBlast       = "Fire Blast",
    -- Cheap and instant-ish; the classic "finish it off" and pull-back spell.
    scorch          = "Scorch",
    -- Long cast, big hit. An OPENER only -- casting it mid-fight is how a mage
    -- eats a full melee rotation standing still.
    pyroblast       = "Pyroblast",

    -- === AOE ============================================================
    -- `face = false` on the two that are centred on the CASTER, not aimed: the
    -- framework would otherwise turn the character for a spell that does not
    -- care where it is pointed, fighting the player for nothing.
    arcaneExplosion = { "Arcane Explosion", { face = false } },
    coneOfCold      = "Cone of Cold",
    blastWave       = { "Blast Wave", { face = false } },
    -- Ground-targeted. AoECast, not Cast -- see actor.lua.
    blizzard        = "Blizzard",
    flamestrike     = "Flamestrike",

    -- === CONTROL AND ESCAPE =============================================
    frostNova       = { "Frost Nova", { face = false } },
    blink           = { "Blink", { face = false } },
    counterspell    = "Counterspell",
    polymorph       = "Polymorph",
    coldSnap        = { "Cold Snap", { face = false } },

    -- === SURVIVAL =======================================================
    iceBlock        = { "Ice Block", { face = false } },
    manaShield      = { "Mana Shield", { face = false } },
    fireWard        = { "Fire Ward", { face = false } },
    frostWard       = { "Frost Ward", { face = false } },

    -- === BUFFS ==========================================================
    -- Three armours, one slot. actor.lua picks the best KNOWN one rather than
    -- offering three toggles that would overwrite each other.
    frostArmor      = "Frost Armor",
    iceArmor        = "Ice Armor",
    mageArmor       = "Mage Armor",
    -- Same shape: Brilliance is the group version and supersedes Intellect.
    arcaneIntellect = "Arcane Intellect",
    arcaneBrilliance = "Arcane Brilliance",
    dampenMagic     = "Dampen Magic",
    amplifyMagic    = "Amplify Magic",

    -- === CONJURING ======================================================
    -- The whole reason a mage never has to sit and vendor for water.
    conjureWater    = "Conjure Water",
    conjureFood     = "Conjure Food",
    conjureAgate    = "Conjure Mana Agate",
    conjureJade     = "Conjure Mana Jade",

    -- === UTILITY ========================================================
    removeCurse     = "Remove Lesser Curse",
    slowFall        = "Slow Fall",
    combustion      = { "Combustion", { face = false } },

    -- Mana-free filler. `face = false` because the wand is an auto-repeat the
    -- client aims itself.
    shoot           = { "Shoot", { face = false } },
})

-- === SAY WHICH NAMES HAVE NO RANK CHAIN AT ALL ==========================
--
-- Everything above was verified at authoring time, but the client is what it is
-- at RUN time -- a patch can rename a spell under us, which is exactly what
-- happened to Curse of Agony. One line at load costs nothing and turns a silent
-- dead branch into a visible one.
local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
if CS and CS.Ranks and AA.Log then
    local missing = {}
    for _, spell in pairs(ns.spells) do
        local ok, chain = pcall(CS.Ranks, CS, spell.name)
        if not ok or type(chain) ~= "table" or #chain == 0 then
            missing[#missing + 1] = tostring(spell.name)
        end
    end
    if #missing > 0 then
        table.sort(missing)
        AA.Log:Warn("Rotation", "Mage levelling: no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
