-- Warlock Levelling (Classic) -- spells.lua
--
-- EVERY SPELL IS NAMED, NOT NUMBERED. On Classic an id is one RANK, and this
-- character is levelling through the cap over the coming weeks. AA.Classic
-- resolves a name to the best rank the SPELLBOOK confirms, re-resolved on every
-- read, so nothing here mentions a rank and nothing goes stale.
--
-- NAMES ARE THE CLIENT'S OWN, from SpellName.db2 via
-- tools/gen_class_spells_flavour.py. Verified present under the WARLOCK class
-- mask in aa/data/classic_beta/class_spells.lua, with these chains:
--
--   Shadow Bolt    686@1 695@6 705@12 1088@20 1106@28 ...
--   Immolate       348@1 707@10 1094@20 2941@30 ...
--   Corruption     172@4 6222@14 6223@24 7648@34 ...
--   Demon Skin     687@1 696@10
--   Life Tap       1454@6 1455@16 1456@26 ...
--   Fear           5782@8 6213@32 6215@56
--   Summon Imp     688@1
--   Drain Soul     1120@10 8288@24 ...
--   Health Funnel  755@12 3698@20 ...
--
-- CURSE OF AGONY IS CALLED "BANE OF AGONY" HERE -- CORRECTED 2026-09-21.
--
-- This file used to say Curse of Agony was "deliberately absent", because
-- SkillLineAbility carries no such NAME under the Warlock class mask on build
-- 69913. That was true and the conclusion drawn from it was wrong: the spell is
-- not missing, it is RENAMED. WoW Forever ships it as **Bane of Agony**, and a
-- live spellbook walk found it sitting in the Affliction line (MARKER=WLBOOK89,
-- level 11):
--
--   [18] id=980  Bane of Agony  --  Ranks(980) = 5, IsSpellKnown = true
--
-- So the rotation had been missing a whole DoT while documenting the omission as
-- deliberate. Searching for the retail name and concluding "absent" is exactly
-- the [CBAPI-9] trap -- a nil is a question, not an answer. The name came from
-- the spellbook in the end, which is the only authority on this client.
--
-- NOTE FOR WHOEVER TUNES THIS: it is spelled BANE, not Curse, and in retail's
-- lineage that rename marks the Cataclysm split where Banes and Curses stopped
-- sharing a slot. Whether a Bane and a Curse can BOTH sit on one target here is
-- NOT VERIFIED -- it needs a live fight to settle. See actor.lua, where Curse of
-- Weakness therefore ships defaulted OFF.
local unlocker, AA, ns = ...

-- A rotation is handed the ENGINE table as AA, so AA.Classic arrives via
-- LN.Classic (published in aa/core/engine_host.lua). The second lookup is the
-- belt-and-braces path for any caller that hands us the host table instead.
local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    -- Loud, once. Without the framework every spell below would be nil and the
    -- actor would fail on its first tick with something far less obvious.
    if AA.Log then
        AA.Log:Error("Rotation", "Warlock levelling cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- === WHAT THIS CHARACTER ACTUALLY HAS ==================================
--
-- RE-WALKED LIVE AT LEVEL 11, 2026-09-21 (MARKER=WLBOOK89), by enumerating
-- C_SpellBook rather than testing a list of names we expected. That difference
-- matters: the previous walk asked "is <retail name> known?" for a fixed list,
-- so it could only ever confirm or deny names somebody had already thought of,
-- and it missed Bane of Agony entirely. Enumerating the book finds what is
-- THERE.
--
--   CASTABLE NOW   Immolate 707 (r2), Shadow Bolt 695 (r2), Corruption 172,
--                  Bane of Agony 980, Curse of Weakness 702, Fear 5782,
--                  Drain Soul 1120, Life Tap 1454, Demon Skin 696 (r2),
--                  Summon Imp 688, Summon Voidwalker 697,
--                  Create Healthstone 6201, Shoot 5019 (wand)
--   NOT PRESENT    Drain Life, Health Funnel, Searing Pain, Shadow Ward
--
-- RE-WALKED AT LEVEL 15, 2026-09-22. Three of the "NOT PRESENT" names above are
-- now learned, and the rank resolver is demonstrably tracking the chains:
--
--   Curse of Recklessness 704   chain 4
--   Drain Life            689   chain 12
--   Health Funnel         755   chain 7
--   Shadow Bolt   book 686/695/705 -> RESOLVES 705   (highest known, not first)
--   Immolate      book 348/707     -> RESOLVES 707
--   Corruption    book 172/6222    -> RESOLVES 6222
--   Curse of Weakness 702/1108     -> RESOLVES 1108
--
-- So "use the highest rank" needs no code: binding by NAME already re-resolves
-- to the best rank the spellbook confirms, on every single cast.
--
-- PET ABILITIES DO NOT RESOLVE HERE. Torment, Suffering, Consume Shadows,
-- Sacrifice, Firebolt and Blood Pact all return chain=nil / id=nil from
-- ClassicSpells -- they are not in the class table under any name, exactly like
-- the Metamorphosis pair below. Torment is therefore driven from the PET ACTION
-- BAR in actor.lua, by slot, which is also rank-proof: Torment ranks up
-- (3716/7809/7810/7811) and the bar always carries the current one.
--
-- LIFE TAP NOW EXISTS, which changes the shape of the rotation. The previous
-- version of this file was written at level 8, where it did not, and said so at
-- length -- "NO LIFE TAP IS THE FACT THAT SHAPES THE ROTATION". That is no
-- longer true. The wand still earns its place (it costs no mana and Life Tap
-- costs health), but mana is no longer a hard ceiling on pull rate.
--
-- ALSO PRESENT AND DELIBERATELY NOT BOUND: Metamorphosis : Demon Charge 412783
-- and Metamorphosis : Demonic Howl 412784. Both are known by id, but neither
-- resolves through ClassicSpells:Id -- they are not in the class table under any
-- name (measured, MARKER=WLRESOLVE44). Binding them would mean hardcoding ids
-- and giving up the rank-chain resolution every other spell here gets, so they
-- are left out until the generator carries them.
--
-- The unlearned names stay bound deliberately: each has a real rank chain and
-- starts resolving as the character levels, at which point the branches below
-- wake up on their own. Spell:Known() gates each of them, so an unlearned spell
-- is simply a branch that does not fire.
ns.spells = C.Spells({
    -- Damage over time -- the top of the priority list.
    immolate     = "Immolate",
    corruption   = "Corruption",
    -- The renamed Curse of Agony. See the note above: BANE, not Curse.
    baneAgony    = "Bane of Agony",
    -- === THE CURSES ===================================================
    --
    -- ONLY ONE CURSE CAN SIT ON A TARGET AT A TIME. That is why gui.lua offers
    -- these as a DROPDOWN rather than two toggles: two toggles both ticked would
    -- have them overwrite each other every refresh and burn a global each time,
    -- and the panel would give no hint that the combination is meaningless.
    --
    -- Whether BANE of Agony shares that slot is still NOT VERIFIED on this
    -- build -- see the note at the top of this file. If it turns out Banes and
    -- Curses are separate here (the Cataclysm lineage the rename comes from),
    -- then Bane + one Curse is the correct pair and the dropdown is already
    -- shaped for it.
    curseWeakness = "Curse of Weakness",
    -- NEW at 15. Raises the target's melee damage but drops its armour, so it
    -- is the DAMAGE curse -- better than Weakness when the pet is tanking and
    -- worse when you are. Defaults off for that reason.
    curseReckless = "Curse of Recklessness",
    -- MEASURED in this character's own spellbook 2026-09-26 (id 440892), which
    -- is worth recording because on retail's timeline Curse of the Elements is
    -- a level-24 spell and this character is 20. WoW Forever moved it. Bound by
    -- name like the rest, and Spell:Cast is gated on :Known(), so a character
    -- who does not have it yet simply never casts it.
    --
    -- !! IT CANNOT RESOLVE TODAY, AND THE MEASUREMENT IS NOT THE REASON WHY.
    -- Re-checked 2026-09-27: "Curse of the Elements" is NOT A KEY in
    -- AA.ClassSpells.WARLOCK, and aa/systems/classic_spells.lua resolves a name
    -- ONLY through that table (ClassicSpells:Id -> CS.Ranks / CS.Best). No key,
    -- no chain, no id -- so :Known() is false at every level and this is a dead
    -- branch, exactly like the four mage names the house rules cite.
    --
    -- The spell is real: aa/data/classic_beta/lists_pvp.lua:619 carries 440892
    -- "Curse of the Elements (Rank 1) [WARLOCK]" with four more ranks, and
    -- spell_data.lua:13572 names it. So this is a GENERATOR GAP (the DB2 walk
    -- reads SkillLineAbility, which evidently does not list it under the
    -- Warlock class mask), not a renamed spell like Bane of Agony was.
    --
    -- LEFT BOUND ON PURPOSE. The load-time check at the bottom of this file
    -- announces it every session, and the branch wakes up by itself the day
    -- aa/data is regenerated with the row. Fixing the data is outside this
    -- bundle. Meanwhile AUTO's group answer is Curse of Tongues below, which
    -- does resolve, so the dropdown is not left with a choice that does nothing.
    curseElements = "Curse of the Elements",
    -- The caster answer, and the one curse the level-20 guide does not mention
    -- at all: slows the target's casting by 60%. Level 26 (1714, chain 2), so it
    -- is a levelling spell rather than a level-20 one -- :Known() gates it.
    --
    -- WORTH A GLOBAL ONLY AGAINST SOMETHING THAT CASTS, which is why actor.lua
    -- asks whether the target HAS A MANA BAR before choosing it. Against a
    -- melee mob it is a wasted cast and Weakness is the right defensive curse.
    curseTongues  = "Curse of Tongues",
    -- Filler.
    shadowBolt   = "Shadow Bolt",
    -- === THE DESTRUCTION THREE, ADDED 2026-09-26 ON OWNER REQUEST ========
    --
    -- Owner: "i want to use shadowburn, searing pain, rain of fire". All three
    -- were already in the spellbook and none was bound -- confirmed by
    -- enumerating C_SpellBook rather than by assuming a level gate:
    --
    --   Shadowburn   17877    a Destruction TALENT, so knowing it proves points
    --   Searing Pain  5676
    --   Rain of Fire  5740
    --
    -- SHADOWBURN COSTS A SOUL SHARD, which is the whole reason it is not just
    -- another filler. Shards are a levelling warlock's scarcest resource (one
    -- per Drain Soul on a killing blow), so the actor spends one only to take a
    -- kill that is already close -- see the execute gate there.
    --
    -- A LEVEL NOTE ADDED 2026-09-27, because the id above does not match the
    -- authority. AA.ClassSpells.WARLOCK lists Shadowburn as 18867@24 / 18868@32
    -- / 18869@40 / 18870@48 / 18871@56 -- 17877 is in no chain at all. The
    -- resolver pre-filters on level before it asks the spellbook, so at level 20
    -- NOTHING in that chain resolves and this branch is inert until 24. That is
    -- an honest level gate rather than a defect: the toggle in gui.lua says so.
    shadowburn   = "Shadowburn",
    -- === CONFLAGRATE: 25 ON THIS BUILD, NOT 40 ==========================
    --
    -- AA.ClassSpells.WARLOCK says {25,1293817} {32,1293818} {40,17962} ... --
    -- the first two ids are WoW Forever's own (the 17962 rank 1 that retail
    -- trains at 40 sits THIRD here), so Forever moved it fifteen levels down
    -- into the levelling band. Worth binding for that reason alone.
    --
    -- IT CONSUMES IMMOLATE. That is the whole reason it needs a setting rather
    -- than a place in the priority list: firing it on a fresh Immolate throws
    -- away the dot you just paid a 2s cast for. actor.lua only spends it once
    -- Immolate is nearly done, which is when the dot is worth the least.
    conflagrate  = "Conflagrate",
    -- Level 40, and gated on Immolate being ON the target -- which is exactly
    -- what this rotation already guarantees. Cheaper per point of damage than
    -- Shadow Bolt under those conditions, so it is a filler UPGRADE rather than
    -- a new ability, and that is how actor.lua treats it.
    incinerate   = "Incinerate",
    -- Level 30 pure dot that heals you for what it ticks. The level-20 guide
    -- cannot mention it (it does not exist yet at 20) and the owner asked
    -- specifically whether it exists: it does, {30,18265} with four ranks.
    siphonLife   = "Siphon Life",
    -- Level 24. The only mana recovery a warlock has that is not paid for in
    -- health -- which is the entire point of it while levelling: Life Tap's
    -- health cost is the thing the guide warns about most.
    drainMana    = "Drain Mana",
    -- Level 40 instant AoE fear, 40s cooldown. The panic button for the case
    -- Fear cannot answer: three mobs in melee, no time for a 1.5s cast.
    howlTerror   = "Howl of Terror",
    -- Level 42. Instant, fears for 3s AND heals for the damage it deals, on a
    -- 2 minute cooldown. The closest thing a warlock has to a get-off-me.
    deathCoil    = "Death Coil",
    -- Fire, fast, and a THREAT MAGNET -- in classic it carries roughly double
    -- the threat per damage of Shadow Bolt. That is why the actor gates it on
    -- who is tanking rather than treating it as a free upgrade.
    searingPain  = "Searing Pain",
    -- Channelled AoE. Expensive and it locks you in place, so the actor asks
    -- for a real pack before it is worth the mana and the standing still.
    rainOfFire   = "Rain of Fire",
    -- Mana-free filler. `face = false` because the wand is an auto-repeat the
    -- client aims itself; asking the framework to turn us for it would fight
    -- the player for no gain.
    shoot        = { "Shoot", { face = false } },
    -- Out of combat.
    demonSkin    = "Demon Skin",
    -- === DEMON ARMOR: THE DEFECT THIS BINDING FIXES =====================
    --
    -- BOUND 2026-09-27. It was missing, and actor.lua carried a note saying so.
    -- AA.ClassSpells.WARLOCK has it as {20,706} {30,1086} {40,11733} {50,11734}
    -- {60,11735} -- a five-rank chain the bundle simply never looked up.
    --
    -- IT IS THE SAME BUFF SLOT AS DEMON SKIN, and that is what made the omission
    -- a live bug rather than a missing feature: a warlock wearing Demon Armor
    -- read as having no Demon Skin, so the out-of-combat block cast Demon Skin
    -- straight over the better buff -- the same shape as the rank-aware buff bug
    -- the framework's BuffMissing exists to prevent, one slot wider.
    --
    -- TWO NAMES, NOT ONE CHAIN. Demon Skin stops at rank 2 (687@1, 696@10) and
    -- Demon Armor starts a new chain at 20, so no single Spell object covers
    -- both: actor.lua casts Armor when it is known and Skin otherwise, and
    -- passes each as the other's same-slot `extra` to BuffMissing.
    demonArmor   = "Demon Armor",
    -- Level 18, and it costs a soul shard. Self-resurrection, which while
    -- levelling is worth more than the shard: a death without one is a corpse
    -- run, and the guide's own advice is to have one up before a pull.
    soulstone    = "Create Soulstone",
    summonImp    = "Summon Imp",
    -- The second pet. Both are known at 11, so which one gets summoned is a
    -- user choice rather than something this file can decide -- see the pet
    -- dropdown in gui.lua.
    summonVoid   = "Summon Voidwalker",
    -- NEW at 20, via a quest chain -- so unlike the other two this one is NOT
    -- guaranteed to be known even at the right level. MEASURED 2026-09-24 on a
    -- level 18 character: C_Spell.GetSpellInfo(712) resolves to "Summon
    -- Succubus" on this build (the name matches retail, unlike Bane of Agony),
    -- IsPlayerSpell(712) reads false. Spell:Cast is gated on :Known(), so
    -- choosing her before the quest is done summons nothing rather than
    -- erroring -- the same contract the dropdown already promises.
    summonSucc   = "Summon Succubus",
    -- SAME SLOT AS THE SUCCUBUS, AND THE SAME LEVEL: {20,713}. WoW Forever
    -- ships both -- the authority lists Summon Incubus and Summon Succubus side
    -- by side at 20 -- and a given character gets one of the two from the quest,
    -- not both. So the pet dropdown offers ONE choice and actor.lua falls back
    -- to whichever of the pair :Known() confirms. Without that fallback, half
    -- the characters who pick "Succubus" would summon nothing for ever and the
    -- setting would look broken.
    summonIncubus = "Summon Incubus",
    -- Level 30, free (no shard). Interrupts casters on autocast via Spell Lock,
    -- which is why it is worth a pet slot at all while levelling.
    summonFelhunter = "Summon Felhunter",
    healthstone  = "Create Healthstone",
    -- NEW at 15. A channel that heals you for the damage it deals -- the only
    -- self-heal this character has that does not cost a soul shard.
    drainLife    = "Drain Life",
    -- NEW at 15. Pours YOUR health into the pet. The counterpart to Life Tap,
    -- and the reason the Voidwalker can tank at all while levelling.
    healthFunnel = "Health Funnel",
    -- EUREKA! -- a WoW Forever spell with no retail lineage at all. The next
    -- three damage abilities cost 50% less mana; 120s cooldown, instant.
    --
    -- BOUND BY NAME like everything else here, and that is worth checking rather
    -- than assuming, because "Eureka!" appears FIVE TIMES in
    -- aa/data/classic_beta/class_spells.lua -- once per class, each with a
    -- DIFFERENT id (1259812 / 1259813 / 1259817 / 1259821 / 1259823). A plain
    -- name lookup could have resolved to another class's copy. It does not:
    -- ClassicSpells resolves under the class mask, and it was measured live
    -- returning 1259821, which is the id the warlock's own spellbook reports.
    --
    -- Found by ENUMERATING the spellbook, not by testing a name we expected --
    -- the lesson from Bane of Agony further up this file.
    eureka       = "Eureka!",

    -- All three ARE learned as of level 11 and are gated by TOGGLES in gui.lua
    -- rather than by availability -- see actor.lua for why Fear and Drain Soul
    -- default off.
    lifeTap      = "Life Tap",
    fear         = "Fear",
    drainSoul    = "Drain Soul",
})

-- === SAY WHICH NAMES HAVE NO RANK CHAIN AT ALL ==========================
--
-- A name with no chain can never resolve, at any level, and would sit in the
-- rotation as a permanently dead branch. That is worth one line at load.
--
-- This is NOT the same as "not learned yet": Life Tap has a chain and is simply
-- unavailable at level 6 (the DB2 says BaseLevel 6, IsSpellKnown says false --
-- the measurement that drove the spellbook-first resolver). Only a MISSING
-- CHAIN is reported here.
local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
if CS and CS.Ranks and AA.Log then
    local missing = {}
    for key, spell in pairs(ns.spells) do
        local ok, chain = pcall(CS.Ranks, CS, spell.name)
        if not ok or type(chain) ~= "table" or #chain == 0 then
            missing[#missing + 1] = tostring(spell.name)
        end
    end
    if #missing > 0 then
        table.sort(missing)
        AA.Log:Warn("Rotation", "Warlock levelling: no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
