-- Hunter Levelling (Classic) -- spells.lua
--
-- EVERY SPELL IS NAMED, NOT NUMBERED. On Classic an id is one RANK, and this
-- character is levelling through the cap over the coming weeks. AA.Classic
-- resolves a name to the best rank the SPELLBOOK confirms, re-resolved on every
-- read, so nothing here mentions a rank and nothing goes stale.
--
-- NAMES ARE THE CLIENT'S OWN, verified present under the HUNTER class mask in
-- aa/data/classic_beta/class_spells.lua, with these chains:
--
--   Auto Shot            75@1
--   Arcane Shot          3044@6  14281@12 14282@20 14283@28 ...
--   Hunter's Mark        1130@6  14323@22 14324@40 14325@58
--   Concussive Shot      5116@8
--   Wing Clip            2974@12 14267@38 14268@60
--   Aspect of the Monkey 13163@4
--   Aspect of the Hawk   13165@10 14318@18 14319@28 14320@38 ...
--   Aspect of the Cheetah 5118@20
--   Aspect of the Pack   13159@40
--   Aspect of the Viper  415423@0                      (rune -- see LEVEL 0)
--   Mend Pet             136@12  3111@20  3661@28  3662@36 ...
--   Revive Pet           982@10
--   Call Pet             883@0
--   Multi-Shot           2643@18
--   Summon Hawk          1293241@25 1293525@36 1293526@48 1293527@60
--   Scorpid Sting        3043@22
--   Viper Sting          3034@36 14279@46 14280@56
--   Rapid Fire           3045@26
--   Counterattack        19306@30 20909@42 20910@54
--   Freezing Trap        1499@20 14310@40 14311@60
--   Mongoose Bite        1495@16 14269@30 14270@44 14271@58
--   Kill Command         409379@0                      (rune -- see LEVEL 0)
--   Chimera Shot         409433@0                      (rune -- see LEVEL 0)
--   Carve                425711@0                      (rune -- see LEVEL 0)
--   Flanking Strike      415320@0                      (rune -- see LEVEL 0)
--   Raptor Strike        409691@0 409693@0 ... 2973@1   (see LEVEL 0 below)
--   Serpent Sting        425728@0 425729@0 ... 1978@4   (see LEVEL 0 below)
--
-- === LEVEL 0 IS NOT "AVAILABLE AT LEVEL 0" ==============================
--
-- BaseLevel 0 is what the generator emits when the DB2 has no level row, rather
-- than guessing one. Two different things wear it here:
--
--   * Serpent Sting and Raptor Strike, whose modern ids (425728, 409691) sit
--     ahead of vanilla's 1978 and 2973 -- WoW Forever has reworked both, and
--     the vanilla rows with real levels are still in the same chain.
--   * The RUNE abilities -- Kill Command, Chimera Shot, Carve, Flanking Strike,
--     Aspect of the Viper. These are not trained at a level at all; they arrive
--     when the matching rune is engraved, which is exactly the case Spell:Known()
--     answers correctly and a level table cannot.
--
-- Everything goes through Spell:Known(), which asks the SPELLBOOK; that is the
-- measurement that drove the spellbook-first resolver (Life Tap: BaseLevel 6,
-- IsSpellKnown false).
--
-- === WHAT THE WOWHEAD LEVEL-20 GUIDE ASKS FOR AND THIS BUILD LACKS ======
--
-- The Forever level-20 Beast Mastery overview (wowhead.com/forever, Docoda,
-- updated 2026-09-26) leads its rotation with AIMED SHOT, "being a baseline
-- ability". THERE IS NO "Aimed Shot" KEY ANYWHERE IN class_spells.lua -- not
-- under the hunter mask, not under any other class. It is therefore NOT BOUND:
-- a rotation referencing a name this client's own DB2 does not carry is a branch
-- that can never fire, and the project has paid for that twice already (the
-- warlock's retail-named "Curse of Agony", four rank-chainless mage names).
--
-- If a later build adds it, the fix is one line here plus one branch in the
-- actor, gated on Known() like everything else.
--
-- The same guide's other two asks are honoured: Summon Hawk (which it calls the
-- level-20 legacy-system ability, and which the DB2 dates at 25) is bound and
-- driven on cooldown, and so are Hunter's Mark, Serpent Sting, Multi-Shot and
-- Arcane Shot.
--
-- === DELIBERATELY ABSENT ================================================
--
--   * TAME BEAST and DISMISS PET are not bound. Taming is a multi-step channel
--     that a ten-times-a-second priority list would break, and dismissing a pet
--     is never something a levelling rotation should decide for you. CALL PET
--     *is* bound: re-summoning the pet you already own is part of fighting.
--   * PET ATTACK, STANCE, FEED PET (6991) and BEAST TRAINING (5149) are not
--     bound as spells here: they are protected calls and bag clicks made by
--     AA.HunterPetCare (aa/systems/hunter_pet_care.lua), which actor.lua calls.
--   * Immolation Trap, Frost Trap and Explosive Trap resolve but are not bound.
--     They are PULL tools -- laid before the fight, on ground this rotation does
--     not choose -- and this bundle has no pull model. Freezing Trap IS bound,
--     for the one case that needs no pull model: something is already beating on
--     you and the trap goes down at your feet to break contact.
--   * Volley (1510@40) resolves but is not bound: it is ground-targeted and
--     CHANNELLED, so it would need Spell:AoECast plus a channel model that knows
--     not to clip itself. Neither exists here yet.
--   * Tranquilizing Shot (19801) is LEVEL 60 on this build -- a single rank at
--     the cap. Nothing in a levelling bundle should be built around it.
--   * Distracting Shot resolves but is not bound: it ADDS threat, and pulling a
--     mob off the pet and onto a mail-wearing hunter is the opposite of what
--     this rotation is for.
--   * Feign Death (30@5384) IS bound since 2026-11-23, behind a switch that
--     ships OFF (Control tab). It drops combat, which the rest of the bot reads
--     as "fight won" -- so the actor publishes a hold (AA.Feign, in
--     aa/classic/framework.lua) that looting, rest, defend, PvE targeting and
--     the quest engine honour until it stands up again. No hold API (an older
--     engine) = no Feign Death.
--   * Disengage (781@20) resolves but is not bound: on this build it is a threat
--     dump rather than retail's leap, and a threat dump with no distance model
--     behind it does not solve the dead zone.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Hunter levelling cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

ns.spells = C.Spells({
    -- Shots
    autoShot       = "Auto Shot",
    arcaneShot     = "Arcane Shot",
    multiShot      = "Multi-Shot",
    rapidFire      = "Rapid Fire",
    summonHawk     = "Summon Hawk",
    chimeraShot    = "Chimera Shot",
    killCommand    = "Kill Command",
    huntersMark    = "Hunter's Mark",
    concussiveShot = "Concussive Shot",

    -- Stings. ONE AT A TIME per hunter -- see the actor's stingSpell().
    serpentSting   = "Serpent Sting",
    scorpidSting   = "Scorpid Sting",
    viperSting     = "Viper Sting",

    -- Melee, for the dead zone
    raptorStrike   = "Raptor Strike",
    mongooseBite   = "Mongoose Bite",
    counterattack  = "Counterattack",
    wingClip       = "Wing Clip",
    carve          = "Carve",
    flankingStrike = "Flanking Strike",

    -- Aspects. ONE BUFF SLOT between all of them.
    aspectHawk     = "Aspect of the Hawk",
    aspectMonkey   = "Aspect of the Monkey",
    aspectCheetah  = "Aspect of the Cheetah",
    aspectPack     = "Aspect of the Pack",
    aspectViper    = "Aspect of the Viper",

    -- Pet
    callPet        = "Call Pet",
    revivePet      = "Revive Pet",
    mendPet        = "Mend Pet",

    -- Control
    freezingTrap   = "Freezing Trap",
    feignDeath     = "Feign Death",
})

-- Trueshot Aura is a TALENT, so the class rank table has no chain for it and a
-- by-name Spell would never resolve. Fixed ids instead, preference order, the
-- same list the beast_mastery/aa-forever bundle binds: 1299346 is the Forever
-- talent node spell (aa/data/classic_beta/talent_builds.lua node 105004);
-- 19506/20905/20906 are the vanilla ranks in aa/data/classic_beta/spell_data.lua.
-- Kept OUT of ns.spells so the no-rank-chain warning below does not name it.
-- The actor casts the first one the spellbook confirms (Known); an untalented
-- character knows none and the branch never fires.
ns.trueshotRanks = {}
for i, id in ipairs({ 1299346, 20906, 20905, 19506 }) do
    ns.trueshotRanks[i] = C.Spell(id)
end

-- === SAY WHICH NAMES HAVE NO RANK CHAIN AT ALL ==========================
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
        AA.Log:Warn("Rotation", "Hunter levelling: no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
