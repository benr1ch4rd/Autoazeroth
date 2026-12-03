-- Druid Levelling (Classic) -- spells.lua
--
-- EVERY SPELL IS NAMED, NOT NUMBERED. On Classic an id is one RANK, and this
-- character is levelling from 1. AA.Classic resolves a name to the best rank the
-- SPELLBOOK confirms, re-resolved on every read, so nothing here mentions a rank
-- and nothing goes stale. It also means a spell learned at level 20 simply
-- starts working the moment it is trained -- Spell:Known() gates each branch, so
-- an unlearned spell is a branch that does not fire, not an error.
--
-- === EVERY NAME BELOW IS A KEY IN aa/data/classic_beta/class_spells.lua =====
--
-- Not from retail, not from memory. AA.ClassSpells.DRUID was parsed and each
-- name matched as an EXACT table key, with its rank chain printed, before it was
-- written here. The chains are quoted beside each group so the level each branch
-- wakes up at is visible without opening the data file.
--
-- === WHAT IS DELIBERATELY NOT BOUND, AND THE EVIDENCE =======================
--
-- AA.ClassSpells.DRUID has 130 entries and a dozen of them are SEASON OF
-- DISCOVERY RUNE ABILITIES that this client inherited in its DB2 and does not
-- hand out. Binding one would put a permanently dead branch in the rotation --
-- exactly the mistake the warlock ("Curse of Agony") and mage bundles paid for,
-- in the opposite direction. The tell is the id range crossed with BaseLevel:
--
--   Starsurge     417157@0                      SoD id,  BaseLevel 0, no chain
--   Sunfire       414684@0 414687@0 414689@0     SoD ids, BaseLevel 0
--   Starfall      439748@0 439753@0 439756@0     SoD ids, BaseLevel 0
--   Berserk       417141@0     Skull Bash  410176@0
--   Nourish       408247@0     Lifebloom   408124@0 408245@0
--   Survival Instincts 408024@0   Living Seed 414683@0   Efflorescence 417148@0
--
-- All 41xxxx/43xxxx ids, all BaseLevel 0, and NONE of them has a single
-- Forever-authored rank. Compare the ones that do -- Revive 1237948@24,
-- Feral Charge 1238122@20, Mangle 1238069@36, Lacerate 1235826@50, Wild Growth
-- 1238214@50 -- whose 1.23M ids are this build's own new content and which
-- therefore ARE bound below. The 51 "Engrave <slot> - <rune>" entries in the
-- same table are the same inheritance.
--
-- THE GUIDE AGREES, which is why this is a conclusion and not a hunch. The
-- Wowhead Forever level-20 Balance overview gives an eleven-point 11/0/0 build
-- out of three classic talent trees, and its rotation is "Wrath, Moonfire,
-- Entangling Roots, Wrath until it dies". No runes, no engraving, no Starsurge
-- and no Sunfire anywhere on the page.
--
-- INNERVATE DOES NOT EXIST ON THIS BUILD. It is not a key in the table at all,
-- under any spelling -- so the druid's mana button is genuinely absent here and
-- the mana management in actor.lua has to be thresholds rather than a cooldown.
-- Barkskin does exist, at 44. Both were checked rather than assumed.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Druid levelling cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

ns.spells = C.Spells({
    -- === BALANCE: THE CASTER KIT ========================================
    -- Wrath      5176@1 5177@6 5178@14 5179@22 5180@30 6780@38 8905@46 9912@54
    -- Moonfire   8921@4 8924@10 ... 9835@58        (ten ranks)
    -- Starfire   2912@20 8949@26 ... 25298@60      (seven ranks)
    -- Insect Swarm 5570@20 24974@30 ... 24977@60
    wrath           = "Wrath",
    -- INSTANT, so it is the only damage available while moving, and a dot on
    -- top. The guide's step two.
    moonfire        = "Moonfire",
    -- The guide measures its spell coefficient at 100% against Wrath's 57.1%,
    -- which makes it the hardest single hit available -- and a long cast, so
    -- actor.lua uses it as an OPENER and nothing else.
    starfire        = "Starfire",
    insectSwarm     = "Insect Swarm",
    -- Hurricane 16914@40. Ground-targeted and CHANNELLED: AoECast, not Cast.
    hurricane       = "Hurricane",

    -- === CONTROL ========================================================
    -- Entangling Roots 339@8 1062@18 5195@28 5196@38 9852@48 9853@58
    -- IT BREAKS ON DAMAGE, and the guide still puts it in the middle of the
    -- rotation: "hold the target at range ... recasting Entangling Roots if it
    -- breaks free". That is a kite, not crowd control, and actor.lua treats it
    -- as one.
    entanglingRoots = "Entangling Roots",
    -- Nature's Grasp 16689@10 ... 17329@58. A SELF buff that roots the next
    -- thing to hit you, so `face = false` -- it is not aimed at anything.
    naturesGrasp    = { "Nature's Grasp", { face = false } },
    -- Faerie Fire 770@18 778@30 9749@42 9907@54. Armour reduction, so it helps
    -- the melee forms far more than it helps Wrath.
    faerieFire      = "Faerie Fire",
    -- Hibernate 2637@18 18657@38 18658@58. BOUND, NOT DRIVEN -- see actor.lua.
    hibernate       = "Hibernate",
    soothe          = "Soothe Animal",

    -- === HEALING ========================================================
    -- Rejuvenation  774@4 1058@10 ... 25299@60     (eleven ranks)
    -- Healing Touch 5185@1 5186@8 ... 25297@60     (eleven ranks)
    -- Regrowth      8936@12 8938@18 ... 9858@60
    -- Rejuvenation is INSTANT and therefore castable while moving; Healing
    -- Touch is the long, mana-efficient one; Regrowth is the middle.
    rejuvenation    = { "Rejuvenation", { face = false } },
    healingTouch    = { "Healing Touch", { face = false } },
    regrowth        = { "Regrowth", { face = false } },
    -- Tranquility 740@30, Revive 437138@12, Rebirth 20484@20. Bound so they
    -- resolve; none is driven -- see actor.lua.
    tranquility     = { "Tranquility", { face = false } },
    revive          = "Revive",
    rebirth         = "Rebirth",
    curePoison      = { "Cure Poison", { face = false } },
    abolishPoison   = { "Abolish Poison", { face = false } },
    removeCurse     = { "Remove Curse", { face = false } },

    -- === BUFFS ==========================================================
    -- Mark of the Wild 1126@1 5232@10 6756@20 5234@30 8907@40 9884@50 9885@60
    -- Gift of the Wild 21849@50 21850@60 -- the SAME SLOT, group version, so it
    -- is passed to BuffMissing as `extra` rather than being a second toggle.
    markOfTheWild   = { "Mark of the Wild", { face = false } },
    giftOfTheWild   = { "Gift of the Wild", { face = false } },
    thorns          = { "Thorns", { face = false } },
    barkskin        = { "Barkskin", { face = false } },

    -- === FORMS ==========================================================
    --
    -- A FORM IS THE BIGGEST DECISION IN THIS BUNDLE. Bear (10) and Cat (20)
    -- block spellcasting outright; Moonkin (40) blocks healing only; Travel
    -- (30) and Aquatic (16) block combat. Every one of them is cast on the
    -- player, so `face = false` on all of them, and casting the form you are
    -- already in CANCELS it -- which is how actor.lua leaves a form, there
    -- being no CancelShapeshiftForm on the protected surface.
    bearForm        = { "Bear Form", { face = false } },
    direBearForm    = { "Dire Bear Form", { face = false } },
    catForm         = { "Cat Form", { face = false } },
    moonkinForm     = { "Moonkin Form", { face = false } },
    travelForm      = { "Travel Form", { face = false } },
    aquaticForm     = { "Aquatic Form", { face = false } },
    moonglade       = { "Teleport: Moonglade", { face = false } },

    -- === BEAR ===========================================================
    -- Maul     6807@10 6808@18 6809@26 8972@34 9745@42 9880@50 9881@58
    -- Mangle   407995@25 1238069@36 1238070@48 1238073@60 -- this build's OWN
    --          ids from rank 2 up, so it is real content and a direct Maul
    --          upgrade in the same slot. actor.lua prefers whichever is known
    --          rather than asking the user to pick; if Mangle turns out to be
    --          cat-only here, IsSpellUsable refuses it and Maul takes over.
    -- Swipe    411128@0 779@16 780@24 769@34 9754@44 9908@54 -- note the
    --          leading SoD duplicate; the real chain starts at 16.
    -- Lacerate 414647@1 414644@42 1235826@50 1235827@58 -- same shape, real
    --          from 42 on this build's own ranks.
    -- Frenzied Regeneration 22845@0 22842@36 -- real from 36.
    maul            = "Maul",
    mangle          = "Mangle",
    -- NOT `face = false`, unlike Demoralizing Roar one line down. Swipe hits
    -- what is IN FRONT of you; the roar does not care. Getting that backwards
    -- would swing the bear's only AoE at empty air.
    swipe           = "Swipe",
    lacerate        = "Lacerate",
    growl           = "Growl",
    demoralizingRoar = { "Demoralizing Roar", { face = false } },
    enrage          = { "Enrage", { face = false } },
    bash            = "Bash",
    frenziedRegen   = { "Frenzied Regeneration", { face = false } },
    challengingRoar = { "Challenging Roar", { face = false } },
    -- Feral Charge 1238122@20 -- one of this build's own spells, and at 20 it
    -- is in range of a level-20 character, which the vanilla level was not.
    feralCharge     = "Feral Charge",

    -- === CAT ============================================================
    -- Claw 1082@20 ... 9850@58, Rake 1822@24 ... 9904@54,
    -- Rip 1079@20 ... 9896@60, Ferocious Bite 22568@32 ... 31018@60
    -- Tiger's Fury 417045@1 5217@24 -- the @1 row is the SoD id; the trainer
    -- rank is 5217 at 24, and Known() is what decides which you have.
    claw            = "Claw",
    rake            = "Rake",
    rip             = "Rip",
    ferociousBite   = "Ferocious Bite",
    tigersFury      = { "Tiger's Fury", { face = false } },
    prowl           = { "Prowl", { face = false } },
    -- Shred 5221@22 and Cower 8998@28. BOUND, NOT DRIVEN -- see actor.lua.
    shred           = "Shred",
    cower           = "Cower",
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
        AA.Log:Warn("Rotation", "Druid levelling: no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
