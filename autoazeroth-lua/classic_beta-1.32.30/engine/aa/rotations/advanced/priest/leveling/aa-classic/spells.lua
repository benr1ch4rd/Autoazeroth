-- Priest Levelling (Classic) -- spells.lua
--
-- EVERY SPELL IS NAMED, NOT NUMBERED. On Classic an id is one RANK, and this
-- character is levelling through the cap over the coming weeks. AA.Classic
-- resolves a name to the best rank the SPELLBOOK confirms, re-resolved on every
-- read, so nothing here mentions a rank and nothing goes stale.
--
-- NAMES ARE THE CLIENT'S OWN, verified present under the PRIEST class mask in
-- aa/data/classic_beta/class_spells.lua (generated from build_69913's own DB2).
-- The chains, with the level each rank unlocks:
--
--   Smite                 585@1  591@6  598@14 984@22 1004@30 ...
--   Lesser Heal           2050@1 2052@4 2053@10
--   Power Word: Fortitude 1243@1 1244@12 1245@24 2791@36 ...
--   Prayer of Fortitude   21562@48 21564@60
--   Shadow Word: Pain     589@4  594@10 970@18 992@26 ...
--   Power Word: Shield    17@6   592@12 600@18 3747@24 ...
--   Fade                  586@8  9578@20 9579@30 ...
--   Mind Blast            8092@10 8102@16 8103@22 8104@28 ...
--   Inner Fire            588@12 7128@20 602@30 1006@40 ...
--   Psychic Scream        8122@14 8124@28 10888@42 10890@56
--   Heal                  2054@16 2055@22 6063@28 6064@34
--   Flash Heal            2061@20 9472@26 9473@32 9474@38 ...
--   Holy Fire             14914@20 15262@24 15263@30 ...
--   Holy Nova             15237@20 15430@28 15431@36 ...
--   Mind Flay             15407@20 17311@28 17312@36 ...
--   Devouring Plague      2944@20 19276@28 19277@36 ...
--   Fear Ward             6346@20
--   Mana Burn             8129@24 8131@32 10874@40 ...
--   Shadow Protection     976@30 10957@42 10958@56
--   Prayer of Shadow Prot 27683@56
--   Divine Spirit         14752@30 14818@40 14819@50 27841@60
--   Prayer of Spirit      27681@60
--   Greater Heal          2060@40 10963@46 10964@52 ...
--   Shoot                 5019@0    (the wand; see LEVEL 0 below)
--   Renew                 139@8 6074@14 6075@20 ...  (and a 425268+ block @0)
--
-- === THE RACE-SPECIFIC KIT IS REAL AND IS BOUND =========================
--
-- The Wowhead level-20 Holy overview ends with a table this bundle would
-- otherwise have missed: on WoW Forever every priest learns a QUEST ability at
-- level 10 and another at level 20, and which one you get is your RACE.
--
--   level 10   Human Divine Grace | Dwarf Desperate Prayer |
--              Night Elf Starshards | Gnome Confounding Flash |
--              Undead Touch of Weakness | Troll Hex of Weakness
--   level 20   Human Feedback | Dwarf Chastise | Night Elf Elune's Grace |
--              Gnome Contingency Plan | Undead Dark Sacrifice |
--              Troll Shadowguard
--
-- All twelve names resolve in class_spells.lua, so all of them would be ONE
-- character's real level-20 button and eleven other characters' dead branch.
-- Spell:Known() sorts that out at run time: the branch belongs to whoever can
-- actually cast it. Nine are bound below; the three left out are named in the
-- DELIBERATELY ABSENT list with the reason.
--
--   Desperate Prayer   13908@10 19236@18 ...   (Dwarf, instant free self heal)
--   Starshards         10797@10 19296@18 ...   (Night Elf, channelled damage)
--   Touch of Weakness  2652@10 2943@10 ...     (Undead, self buff, procs on hit)
--   Hex of Weakness    9035@10 19281@20 ...    (Troll, target debuff)
--   Chastise           1277331@20 1277332@30 ...  (Dwarf)
--   Feedback           13896@20 19271@30 ...      (Human)
--   Elune's Grace      2651@20                    (Night Elf)
--   Contingency Plan   1277462@20 1277634@30 ...  (Gnome)
--   Dark Sacrifice     1277324@20 1277325@30 ...  (Undead)
--   Shadowguard        18137@20 19308@28 ...      (Troll)
--
-- WHAT THE CLIENT'S OWN DATA SAYS ABOUT THE LEVEL-20 FOUR, which is all this
-- bundle claims to know about them: aa/data/classic_beta/lists_general.lua types
-- Elune's Grace, Feedback, Contingency Plan and Dark Sacrifice identically --
-- `cooldownType = "buff", importance = "big"` -- i.e. each is a self buff on a
-- real cooldown. Chastise is typed `cooldownType = "debuff"`, and
-- aa/core/data/dr_corrections.lua records Chastise as an INCAPACITATE for
-- diminishing-returns purposes. That is why the four share one HP-gated toggle
-- and Chastise gets its own: they are four defensive cooldowns and one CC.
--
-- === LEVEL 0 IS NOT "AVAILABLE AT LEVEL 0" ==============================
--
-- Renew carries a block of BaseLevel 0 rows (425268+), which the generator emits
-- when the DB2 has no level row rather than guessing one. It says nothing about
-- when the spell is learned -- and the vanilla chain (139@8, 6074@14, ...) is
-- right there in the same list, so Forever has BOTH. Shoot is the same shape:
-- 5019@0 is the wand attack, which needs a wand equipped rather than a level.
-- Every cast goes through Spell:Known(), which asks the SPELLBOOK; that is the
-- measurement that drove the spellbook-first resolver (Life Tap: BaseLevel 6,
-- IsSpellKnown false).
--
-- === DELIBERATELY ABSENT ================================================
--
--   * SHADOWFORM resolves (0@15473) but is NOT bound. It is a stance-like
--     toggle that blocks Holy casts including every heal -- switching it from a
--     priority list re-evaluated ten times a second would thrash it, and a
--     levelling priest needs its heals.
--   * CURE DISEASE (528@14), ABOLISH DISEASE (552@32) and DISPEL MAGIC (527@18)
--     resolve, and are still not bound, because NOTHING ON THIS CLIENT TELLS US
--     THEY ARE NEEDED. Classic.auraList returns { id, stacks, name } per aura
--     and no dispel school, and the dispel data in
--     aa/data/classic_beta/lists_pvp.lua is generated from PLAYER spells
--     ("gen = db2:dispel"), so it cannot classify a mob's debuff. A cure with no
--     way to know a disease is on you either fires every tick or never, and both
--     are worse than leaving the button to the player. The guide's dungeon
--     advice ("Dispel Magic comes online at 18. Use it.") is right and is aimed
--     at a human.
--   * SHACKLE UNDEAD (9484@20) and MIND SOOTHE (453@20) resolve and are not
--     bound: both need a SECOND target the rotation does not model, and Shackle
--     breaks on damage, so an automatic cast would be broken by our own dot one
--     tick later. Same reason the mage bundle binds Polymorph and never fires it.
--   * CONFOUNDING FLASH (1277455@10, Gnome) is not bound for the same reason:
--     lists_general types it as a big-cooldown DEBUFF, i.e. crowd control, and
--     this bundle has no model for not breaking its own CC.
--   * DIVINE GRACE (1277370@10, Human) is not bound because nothing measurable
--     in the repo says what it does -- it is absent from lists_general, so it is
--     not a tracked cooldown, and a self buff with no aura we can see is the one
--     shape that would loop for ever out of combat. Named here so the next
--     person knows it was considered rather than missed.
--   * RESURRECTION, LEVITATE, MIND VISION and MIND CONTROL resolve and are
--     utility, not a combat priority. They belong to a script.
--   * POWER INFUSION (10060@40), PRAYER OF HEALING (596@30), VAMPIRIC EMBRACE
--     (15286@30) and LIGHTWELL (724@40) are all real on this build and all want
--     a PARTY model -- a friendly unit to point at, and a way to get the enemy
--     target back afterwards. See actor.lua for why this bundle heals only
--     itself; adding them without that is how a rotation ends up targeting a
--     hunter and standing there.
local unlocker, AA, ns = ...

-- A rotation is handed the ENGINE table as AA, so AA.Classic arrives via
-- LN.Classic (published in aa/core/engine_host.lua).
local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Priest levelling cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

ns.spells = C.Spells({
    -- damage
    smite           = "Smite",
    holyFire        = "Holy Fire",
    mindFlay        = "Mind Flay",
    mindBlast       = "Mind Blast",
    shadowWordPain  = "Shadow Word: Pain",
    devouringPlague = "Devouring Plague",
    holyNova        = "Holy Nova",
    manaBurn        = "Mana Burn",
    shoot           = "Shoot",

    -- healing and mitigation
    lesserHeal      = "Lesser Heal",
    heal            = "Heal",
    greaterHeal     = "Greater Heal",
    flashHeal       = "Flash Heal",
    renew           = "Renew",
    powerWordShield = "Power Word: Shield",
    desperatePrayer = "Desperate Prayer",

    -- buffs. The Prayer variants are the RAID versions of the same buff slot and
    -- are bound so they can be passed as `extra` to Spell:BuffMissing -- a raid's
    -- Prayer of Fortitude has to satisfy our Power Word: Fortitude check, or we
    -- re-cast a weaker buff that the server will not let us apply, for ever.
    fortitude       = "Power Word: Fortitude",
    prayerFortitude = "Prayer of Fortitude",
    innerFire       = "Inner Fire",
    shadowProtect   = "Shadow Protection",
    prayerShadowProt = "Prayer of Shadow Protection",
    divineSpirit    = "Divine Spirit",
    prayerSpirit    = "Prayer of Spirit",
    fearWard        = "Fear Ward",

    -- panic buttons
    psychicScream   = "Psychic Scream",
    fade            = "Fade",

    -- the race-specific kit (see the header table)
    touchOfWeakness = "Touch of Weakness",
    shadowguard     = "Shadowguard",
    starshards      = "Starshards",
    hexOfWeakness   = "Hex of Weakness",
    chastise        = "Chastise",
    feedback        = "Feedback",
    elunesGrace     = "Elune's Grace",
    contingencyPlan = "Contingency Plan",
    darkSacrifice   = "Dark Sacrifice",
})

-- === SAY WHICH NAMES HAVE NO RANK CHAIN AT ALL ==========================
--
-- A name with no chain can never resolve, at any level, and would sit in the
-- rotation as a permanently dead branch. NOT the same as "not learned yet".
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
        AA.Log:Warn("Rotation", "Priest levelling: no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
