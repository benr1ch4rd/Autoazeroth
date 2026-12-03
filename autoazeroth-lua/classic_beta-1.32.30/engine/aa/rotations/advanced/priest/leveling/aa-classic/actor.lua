-- Priest Levelling (Classic) -- actor.lua
--
-- A LEVELLING rotation, not a raid one. A Classic priest kills slowly and
-- survives easily, so the priority is: stay alive, keep the dot up, let the WAND
-- do the killing, and spend the bar on a nuke only when there is bar to spend --
-- which is the real limit on how many pulls you get between drinks.
--
-- Written against AA.Classic (aa/classic/framework.lua). See
-- MD/classic_beta/client-api.md for why: aura reads are REFUSED for the whole of
-- combat on this client (AA.CombatAuras answers from the combat log instead),
-- spell ids are RANKS, and UnitHealth is a SECRET number that throws on
-- arithmetic.
--
-- === WHAT THE GUIDE SAID, AND WHERE IT IS IN HERE =======================
--
-- wowhead.com/forever/guide/classes/priest/holy/level-20-healer-overview, read
-- 2026-09-27. Its open-world priority is: buffs up (Power Word: Fortitude, Inner
-- Fire) -> Power Word: Shield before the pull -> Touch of Weakness if Undead ->
-- open with Holy Fire if trained, else Smite -> Mind Blast -> Shadow Word: Pain
-- -> "finish off the enemy with Wand attacks".
--
-- THE TWO THINGS IT INSISTS ON, both of which are settings below:
--
--   * THE WAND IS THE DAMAGE. "Using a Wand to deal most of your damage is
--     essential to minimizing downtime while leveling", because of the
--     five-second rule -- Spirit regen only starts 5s after your last cast, so
--     every extra Smite is mana you then have to sit down for. That is why the
--     wand is started as soon as the dots are up, above the nuke, and why the
--     nuke has a mana floor under it.
--
--     THE MAGE/WARLOCK canAffordCast RULE IS DELIBERATELY NOT COPIED HERE, and
--     this paragraph exists so the next reviewer of all seven bundles can tell
--     that from an oversight. mage actor.lua gates its wand on `not
--     canAffordCast`, because for a mage the wand is what you do INSTEAD of
--     casting; for a levelling priest the guide makes the wand the primary
--     damage source, so it is started whenever it is not already swinging.
--     What WAS an oversight, reported 2026-09-27, is that the branch then
--     RETURNED: Shoot costs no global cooldown, so a tick that starts the wand
--     must still be allowed to cast. With the return, the first tick of a pull
--     started the wand and ate the tick, the mob dropped under the 80%
--     fresh-pull gate, and the Holy Fire opener -- a default-ON checkbox --
--     never fired on any pull. It now falls through.
--   * DO NOT SPAM POWER WORD: SHIELD. "Weakened Soul will prevent another shield
--     for 15 seconds, so do not spam it." Nothing on this client can see
--     Weakened Soul (it is not one of our own spells, so it has no entry to
--     resolve), so we remember our own cast instead -- SHIELD_LOCK below.
--
-- === WHAT THIS DELIBERATELY DOES NOT DO =================================
--
--   * NO PARTY HEALING, and this is the one omission that costs real capability,
--     so here is the mechanism rather than an apology. Spell:Cast(unit) calls
--     protected.TargetUnit when the unit is not already your target
--     (framework.lua, in Cast). Healing party1 therefore SELECTS party1 -- and
--     the next tick finds `target` friendly, falls through the enemy guard, and
--     the rotation stops attacking anything for ever. Fixing that needs a
--     remembered enemy and a re-target, i.e. the party model the header of this
--     file has always said is missing. Every party-shaped spell is bound or
--     named in spells.lua so the next person starts from the list, not from
--     scratch.
--   * NO DOWNRANKING. Casting a cheaper rank of Heal to save mana is the classic
--     priest's real skill, and the framework resolves to the HIGHEST known rank
--     by design. Doing it properly needs a per-rank cost model; doing it badly
--     wastes more mana than it saves. The Greater Heal toggle is the crude
--     version of the same question: it lets you refuse the expensive heal.
--   * NO SHADOWFORM, no self-dispel, no Shackle. spells.lua says why for each.
--   * No out-of-combat drinking or eating. That belongs to the script driving
--     this rotation.
--
-- Stating these is the point: an empty branch is easy to mistake for a bug.
--
-- === THE ORDER ==========================================================
--
--   out of combat   Fortitude -> Inner Fire -> Divine Spirit -> Shadow
--                   Protection -> Fear Ward -> racial self buff -> pre-shield
--   in combat       Desperate Prayer -> Power Word: Shield -> Fade -> Psychic
--                   Scream -> racial defensive cooldown -> Renew -> heal ->
--                   Holy Nova -> (target) Chastise -> Hex of Weakness -> Shadow
--                   Word: Pain -> wand -> (mana floor) Starshards -> Devouring
--                   Plague -> Holy Fire opener -> Mind Blast -> Mana Burn -> nuke
--
-- Survival sits above damage and above the target guard, because being beaten on
-- with nothing selected is exactly when it matters.
--
-- HOLY NOVA IS ABOVE THE TARGET GUARD, as of 2026-09-27. It is Cast(player) --
-- caster-centred, no target, no facing -- and it used to sit sixty lines BELOW
-- the guard, so the one moment it is the right button (three adds on you, the
-- last target just died to a dot tick, nothing selected yet) returned early
-- instead, and priest_aoe_min_adds was dead in the case it exists for. It
-- carries its OWN copy of the mana-floor test rather than hoisting the floor,
-- because Shadow Word: Pain and Hex of Weakness below the guard are deliberately
-- ABOVE that floor.
--
-- STARSHARDS IS BELOW THE MANA FLOOR AND BEHIND ITS OWN HEALTH GATE, also as of
-- 2026-09-27, and here is the whole reason: aa/data/classic_beta/lists_pvp.lua
-- line 1024 types it `channel = true`, and framework.lua's Spell:Cast opens by
-- refusing while `Classic.player.channeling`. So for the duration of a
-- Starshards channel NOTHING in this file can be cast -- not the shield, not
-- Renew, not Flash Heal, not Desperate Prayer. It used to sit ABOVE the mana
-- floor with no health gate at all, on a default-ON checkbox it shared with Hex
-- of Weakness, which is how a level-20 Night Elf at 30% health spent six seconds
-- channelling with a full mana bar and a page full of health thresholds that
-- never got a global. The warlock bundle already ships Drain Soul OFF for
-- exactly this mechanism.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Priest levelling cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

-- This bundle reads through framework functions added in classic_beta 1.14
-- (C.ShouldInterrupt, C.GroupSize, C.EquippedItem ...). Rotations can be
-- published separately from the engine, so a newer bundle can meet an older
-- framework; without this it would throw inside the tick on every pass.
-- Refusing to load says so once, in the log, instead.
if type(C.ShouldInterrupt) ~= "function" or type(C.GroupSize) ~= "function"
    or type(C.EquippedItem) ~= "function" then
    if AA.Log and AA.Log.Error then
        AA.Log:Error("Rotation", "Priest levelling (aa-classic) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target = C.player, C.target

-- Spec is a STUB on Classic: 1.60 has no specialisations at all.
local CLASSIC_SPEC = 1

local priest = C.Actor:New({ spec = CLASSIC_SPEC, class = "priest" })

-- === SETTINGS ===========================================================
--
-- READ AT CALL TIME, NEVER AT FILE SCOPE. A file-scope read captures the default
-- for the life of the session and the user's control then silently does nothing.
-- Same three helpers as the mage and warlock bundles, so the bijection gate
-- recognises them (it looks for `local function f(key, ...)` whose body indexes
-- `settings[key]`).
local function setting(key, fallback)
    local value = ns.settings and ns.settings[key]
    if value == nil then return fallback end
    return value
end
local function number(key, fallback)
    return tonumber(setting(key, fallback)) or fallback
end
local function enabled(key)
    return setting(key, true) and true or false
end
-- ...and its opposite, for the controls that ship OFF. Absent must mean the
-- SHIPPED default, not true: a rotation that behaves differently from the box
-- the user is looking at is the worst of both. KEEP IN STEP WITH gui.lua.
local function enabledOff(key)
    return setting(key, false) and true or false
end

-- === CONSTANTS THAT ARE RULES, NOT PREFERENCES ==========================
--
-- These are not settings because they are not opinions. DOT_REFRESH is "how
-- early may we clip a dot"; SHIELD_LOCK is the game's own Weakened Soul timer;
-- OPENER_HP is "is this mob still fresh". A slider on any of them would only let
-- the user break something.
local DOT_REFRESH = 1.5     -- re-apply a dot when this little remains
local SHIELD_LOCK = 15      -- Weakened Soul, per the guide
local OPENER_HP   = 80      -- a target above this much health is a fresh pull

-- === "CANNOT TELL" MUST NEVER MEAN "NOT THERE" =========================
--
-- The framework's two accessors fail in deliberately opposite directions:
--
--   unit.buff(id) / unit.debuff(id)             -> TRUE  when unknown
--   unit.buffRemains(id) / debuffRemains(id)    -> 0     when unknown
--
-- Presence is asked with the SAFE one; the timer is only consulted once presence
-- is established. Reading the timer first turns "unknown" into 0 into "missing"
-- into a re-cast every tick -- the inversion that made a Warlock spam Immolate
-- and starve every spell below it in the priority list.
local UNKNOWN_DURATION = 900

-- === MANA FLOORS FAIL OPEN =============================================
--
-- player.mana is Unit.power, and framework.lua:460-467 launders it exactly the
-- way Unit.hp is laundered: `Unit.powerMax = safeNum(UnitPowerMax, token) or 0`
-- and Unit.power returns 0 when max <= 0. SO A REFUSED POWER READ AND AN EMPTY
-- BAR ARE THE SAME 0, and a raw `player.mana >= floor` reads "cannot tell" as
-- "empty" -- the house rule's own trap, and the same one targetUsesMana was
-- rewritten for eighty lines below. Every floor in this file compared raw.
--
-- THE DIRECTION IS CHOSEN, AND WRITTEN DOWN. Unreadable counts as ABOVE the
-- floor: the alternative stops every nuke, Holy Nova and Mind Blast at once and
-- presents as a rotation that does nothing. The sibling druid bundle states the
-- same choice in the same words (aa/rotations/advanced/druid/leveling/aa-classic/
-- actor.lua:200-208, "Mana floors FAIL OPEN"), and hpOk twelve lines down does
-- the identical thing for health.
local function manaAbove(floor)
    local m, max = player.mana, player.powerMax
    if type(m) ~= "number" or type(max) ~= "number" or max <= 0 then
        return true                     -- a nil is a question, not an empty bar
    end
    return m >= floor
end

-- AND THE TARGET SIDE HAS TO COUNT EVERY RANK TOO.
--
-- This read `target.debuff(spell:Id())`, and Id() is the ONE rank THIS character
-- casts -- the same defect as the mage's Arcane Intellect, on the debuff side.
-- Every dot this bundle applies is rank-graded on this build, read off
-- aa/data/classic_beta/class_spells.lua: Shadow Word: Pain 589@4, 594@10, 970@18,
-- 992@26, 2767@34, 10892@42, 10893@50, 10894@58; Devouring Plague 2944@20 through
-- 19280@60; Hex of Weakness 9035@10, 19281@20, 19282@30, 19283@40, 19284@50,
-- 19285@60. Level beside a higher priest
-- and the dot on the mob is an id this check never asked about: it read missing,
-- the server refused the downgrade, Spell:Cast still returned true (it only
-- pcalls CastSpellByID and never learns the server refused) and the branch
-- RETURNED -- re-casting for ever and starving everything below it. Reported
-- 2026-09-27; the shape and the fix are the druid bundle's, verbatim.
--
-- Spell:BuffRemains answers nil for "no rank is present anywhere" (BuffPresent
-- walks RankIds, and anyFrom counts an unreadable read as PRESENT, so nil really
-- does mean absent) and 0 for "up, with no clock we could read" -- which keeps
-- the old rule that unknown must never become a re-cast every tick.
local function dotNeeded(spell)
    if not spell then return false end
    local id = spell:Id()
    if not id then return false end            -- unresolvable: not trained

    if spell.BuffRemains then
        local left = spell:BuffRemains(target)
        if left == nil then return true end              -- confirmed absent
        if type(left) ~= "number" then return false end
        if left <= 0 then return false end               -- present, no clock
        if left >= UNKNOWN_DURATION then return false end
        return left < DOT_REFRESH
    end

    -- NO RANK-AWARE AURA IN THE FRAMEWORK: the narrow read is better than no dot
    -- at all, and auraMissing below says so out loud, once.
    if not target.debuff(id) then return true end    -- confirmed absent

    local left = target.debuffRemains(id)
    if left <= 0 then return false end               -- present but unreadable
    if left >= UNKNOWN_DURATION then return false end
    return left < DOT_REFRESH
end

-- COUNTS EVERY RANK, not just the one we would cast.
--
-- This used to be `player.buff(spell:Id())`, and Id() is the ONE rank this
-- character casts. Reported 2026-09-27 on the MAGE bundle, and every classic
-- bundle had the same narrow check: a tester's mage span Arcane Intellect for
-- ever because another mage had cast a HIGHER RANK on him. The aura present was
-- not the id being checked, so the check said missing; the cast could not replace
-- a stronger buff, so nothing ever changed. Any ranked self-buff can do this --
-- a stranger's Fortitude, Spirit or Shadow Protection is the same shape, which is
-- why all three are checked with the raid Prayer version as `extra` below.
--
-- Spell:BuffMissing walks the whole rank chain and keeps the "unknown means leave
-- it alone" rule (see aa/classic/framework.lua).
local function buffMissing(spell, extra)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(player, extra)
end

-- The first of these the spellbook confirms. The race-specific kit is eleven
-- dead names and one real button on any given character (see spells.lua), so the
-- list is walked rather than branched on race -- Known() already knows.
local function firstKnown(list)
    for i = 1, #list do
        local s = list[i]
        if s and s:Known() then return s end
    end
    return nil
end

-- The two racial quest abilities that are SELF BUFFS, cast on us before the
-- pull. They are NOT both level 10, and this comment said they were until
-- 2026-09-27 -- class_spells.lua is the authority and it gives:
--
--   Touch of Weakness  2652@10   (Undead, level 10, procs damage reduction)
--   Shadowguard        18137@20  (Troll,  level 20, charge-based damage shield)
--
-- The grouping is by SHAPE (a self buff with an aura), not by level, which is
-- why they share one toggle. Both leave an aura, so BuffMissing can see them and
-- the branch cannot loop. spells.lua's header table had the levels right all
-- along; gui.lua's tooltip repeated this file's error to the user.
local RACIAL_BUFFS = { S.touchOfWeakness, S.shadowguard }

-- Level 20, all four typed `cooldownType = "buff", importance = "big"` in
-- aa/data/classic_beta/lists_general.lua. Cooldown-gated, so even if one of them
-- leaves no aura we can read, it cannot be re-cast in a loop.
local RACIAL_COOLDOWNS = { S.elunesGrace, S.feedback, S.contingencyPlan,
    S.darkSacrifice }

-- THERE IS NO RACIAL_OFFENCE TABLE, deliberately. One stood here until
-- 2026-09-27 with no reader anywhere in the file -- it sat between the two
-- tables that ARE walked by firstKnown(), so it read as though the offensive
-- racials were picked first-known too, when they were dispatched directly and
-- unconditionally. Nothing gates an unused local. They now have a branch and a
-- checkbox each (Hex of Weakness above the mana floor, Starshards below it and
-- health-gated), so a first-known list would be actively wrong: the two are not
-- interchangeable and no character has both.

-- === WEAKENED SOUL, REMEMBERED RATHER THAN READ =========================
--
-- Spell:LastCastAt() cannot serve here: the framework keeps ONE `_lastCast` slot
-- for the whole rotation, so the moment we Smite, the shield's own timestamp is
-- gone. So this file keeps its own.
local shieldAt = -1

local function shieldReady()
    if shieldAt < 0 then return true end
    return (((GetTime and GetTime()) or 0) - shieldAt) >= SHIELD_LOCK
end

local function castShield()
    if not S.powerWordShield:Cast(player) then return false end
    shieldAt = (GetTime and GetTime()) or 0
    return true
end

-- How many hostiles are actually on top of us? Same shape as the mage bundle: an
-- enemy whose distance cannot be read is NOT counted, so this can only ever
-- under-count and never invent a mob that would trigger Holy Nova into nothing.
local function meleeAdds()
    local ok, n = pcall(function()
        return C.enemies:Count(number("priest_aoe_range", 10))
    end)
    if not ok or type(n) ~= "number" then return 0 end
    return n
end

-- Fade drops THREAT, and threat only matters when somebody else can take the
-- mob. Solo, a faded mob keeps hitting you and you have spent a global for
-- nothing, so the branch is gated on actually being in a group.
local function inGroup()
    -- The count comes from the framework (laundered, nil = unreadable); an
    -- unreadable count reads as solo, as it always did here.
    local n = C.GroupSize() or 0
    return n > 1
end

-- Mana Burn is only a spell against something that HAS mana. UnitPowerType 0 is
-- mana; anything else (rage, energy, focus) makes the channel pure waste.
-- Unreadable counts as "it has a bar", which is the fail-open direction -- the
-- alternative silently disables a toggle the user switched on.
--
-- AND THE FIRST LINE HAS TO FAIL OPEN TOO. It used to be
-- `if target.powerMax <= 0 then return false end`, which is the opposite of what
-- the paragraph above promises: framework.lua's Unit.powerMax is
-- `safeNum(UnitPowerMax, ...) or 0`, so a REFUSED read and a genuinely bar-less
-- mob both arrive as 0 and are indistinguishable -- a nil answered as an answer.
-- Classic.call is the framework's three-valued reader, written for exactly this
-- trap: it reports WHETHER the call was allowed as well as what it said, so a
-- refused read falls through to the UnitPowerType branch (which fails open)
-- instead of short-circuiting to "no mana".
local function targetUsesMana()
    if C.call then
        local allowed, maxPower = C.call(UnitPowerMax, target.token)
        if allowed and type(maxPower) == "number" and maxPower <= 0 then
            return false                    -- a REAL zero: no power bar at all
        end
    end
    -- The power type now comes from the framework (target.powerType, laundered;
    -- nil = the client would not say), which fails open exactly as before.
    local kind = target.powerType
    if type(kind) ~= "number" then return true end
    return kind == 0
end

-- === THE HEAL LADDER ====================================================
--
-- Flash Heal costs more but lands sooner, and at panic health the extra mana is
-- cheaper than a corpse run -- so the panic threshold picks it and everything
-- above uses the efficient heal. Greater Heal (level 40) is OFF by default: it
-- is the raid heal, it costs roughly twice what Heal does, and while levelling
-- the thing you run out of is mana, not healing per cast.
--
-- A CAST-TIME HEAL CANNOT LAND WHILE RUNNING, so this refuses outright while
-- moving and the Renew branch below is what heals on the move.
local function healSpell(hp)
    if player.moving then return nil end
    if hp <= number("priest_flash_hp", 35) and S.flashHeal:Known() then
        return S.flashHeal
    end
    if enabledOff("priest_greater_heal") and S.greaterHeal:Known() then
        return S.greaterHeal
    end
    if S.heal:Known() then return S.heal end
    if S.lesserHeal:Known() then return S.lesserHeal end
    -- Nothing else trained is not a reason to stand there and die.
    if S.flashHeal:Known() then return S.flashHeal end
    return nil
end

-- The nuke the user picked, falling back down the list rather than casting
-- nothing when their pick is not trained yet. Smite is the default because it is
-- the cheapest per cast of the three and the guide's own filler; Holy Fire hits
-- harder for a long cast, and Mind Flay is a channel, which on a levelling mob
-- means a lot of standing still.
local function mainNuke()
    local want = setting("priest_nuke", "smite")
    -- "none": the user chose the wand as the whole of the damage. Every nuke
    -- interrupts the wand, so "none" means none, not a fall back to Smite.
    if want == "none" then return nil end
    if want == "holyfire" and S.holyFire:Known() then return S.holyFire end
    if want == "mindflay" and S.mindFlay:Known() then return S.mindFlay end
    if want == "smite" and S.smite:Known() then return S.smite end
    if S.smite:Known() then return S.smite end
    if S.holyFire:Known() then return S.holyFire end
    if S.mindFlay:Known() then return S.mindFlay end
    return nil
end

-- Shoot is in the spellbook whether or not a wand is equipped, so Known() does not
-- say there is one. Only a ranged slot read as positively EMPTY answers no; an
-- unreadable slot is a question, not an empty one.
local function wandEquipped()
    local readable, id = C.EquippedItem(C.SLOT.RANGED)
    if readable == false then return true end
    return id ~= nil
end

-- THE WAND IS AN AUTO-REPEAT. Re-issuing Shoot every tick CANCELS and restarts
-- it, so it would never land a shot -- the mage bundle pays for this check too.
local function startWand()
    if not S.shoot:Known() or not wandEquipped() then return false end
    if player.channeling or player.casting then return false end
    -- Read from the framework (Spell:AutoRepeating); anything but an explicit
    -- true, nil included, means "not repeating".
    local repeating = S.shoot:AutoRepeating() == true
    if repeating then return false end
    return S.shoot:Cast(target)
end

-- THIS BUNDLE'S OWN SWITCHES for the spells on AA.FleeStop's lists
-- (aa/systems/flee_stop.lua): a spell switched off in this panel stays off
-- when the target runs. A spell with no switch here is allowed.
local FLEE_SWITCH = { Shoot = "priest_wand" }
local function fleeAllow(name)
    local key = FLEE_SWITCH[name]
    if key == nil then return true end
    return enabled(key)
end

-- OPEN ON A TARGET WE ARE CLOSING ON (issues 16 and 18: "it waits for the mob
-- to attack first, and for 20 s does nothing"). Out of combat the tick only did
-- its buffs and returned, so a caster never cast at the mob it was walking up
-- to; the fight began when the mob reached it. A live hostile within
-- OPEN_RANGE_YD skips the housekeeping and falls to the damage list. A distance
-- that will not read (nil, or 999) is not "close": the buffs run as before.
local OPEN_RANGE_YD = 30   -- issue 27: the engine stands a caster off at its opener's range (30 yd), see QuestEngine._standOff
local function closingOnFoe()
    if not (target.exists and target.enemy) or target.dead then return false end
    local d = target.distance
    -- ISSUE 84: the object manager's distance (by guid) can miss and read 999 for a
    -- live target; then measure from the two positions (token pointer, reaches off).
    -- A real reading is never overruled, and an unmeasurable one is still 999.
    if not (type(d) == "number" and d < 999) then
        local ok, d2 = pcall(function() return target.distanceTo(player) end)
        d = ok and d2 or nil
    end
    return type(d) == "number" and d < 999 and d <= OPEN_RANGE_YD
end

priest:Init(function()
    -- === OUT OF COMBAT FIRST ============================================
    --
    -- Before the combat gate, not behind it -- an earlier bundle in this repo put
    -- its buffs behind the gate and made them unreachable.
    if not player.combat and not closingOnFoe() then
        -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a
        -- definite not-mounted lets upkeep through (nil counts as mounted).
        if player.mounted ~= false then return end
        -- A RAID'S PRAYER SATISFIES OUR SINGLE-TARGET VERSION. Same buff slot, and
        -- the server will not let the weaker one replace it, so without `extra`
        -- this re-casts for ever under a raid buff.
        if enabled("priest_fortitude")
            and buffMissing(S.fortitude, { S.prayerFortitude }) then
            if S.fortitude:Cast(player) then return end
        end
        if enabled("priest_inner_fire") and buffMissing(S.innerFire) then
            if S.innerFire:Cast(player) then return end
        end
        if enabled("priest_divine_spirit")
            and buffMissing(S.divineSpirit, { S.prayerSpirit }) then
            if S.divineSpirit:Cast(player) then return end
        end
        if enabledOff("priest_shadow_protection")
            and buffMissing(S.shadowProtect, { S.prayerShadowProt }) then
            if S.shadowProtect:Cast(player) then return end
        end
        if enabledOff("priest_fear_ward") and buffMissing(S.fearWard) then
            if S.fearWard:Cast(player) then return end
        end

        local racial = firstKnown(RACIAL_BUFFS)
        if enabled("priest_racial_buff") and racial and buffMissing(racial) then
            if racial:Cast(player) then return end
        end

        -- PRE-SHIELD. The guide calls this "one of the best things you can do"
        -- before a pull, and it also stops pushback on your first cast.
        --
        -- ONLY WITH SOMETHING NEARBY TO PULL. A shield lasts 30 seconds and
        -- locks you out for 15, so shielding on an empty road is a mana leak
        -- that runs all day. An unreadable enemy count therefore does NOT
        -- pre-shield -- the cost of guessing wrong here is paid every tick,
        -- while the cost of not pre-shielding is one shield cast slightly later,
        -- in combat, on the branch below.
        if enabled("priest_preshield") and shieldReady()
            and meleeAdds() > 0 and buffMissing(S.powerWordShield) then
            if castShield() then return end
        end
        return
    end

    -- === IN COMBAT ======================================================
    local hp = player.hp
    local hpOk = type(hp) == "number" and player.hpMax > 0

    -- DESPERATE PRAYER (Dwarf, level 10): instant, free, and on a long
    -- cooldown, so it is strictly better than a heal cast at the same moment --
    -- no cast time to be pushed back and no mana. First, and on its own gate.
    if enabled("priest_racial_panic") and hpOk
        and hp <= number("priest_racial_panic_hp", 25)
        and S.desperatePrayer:Cooldown() <= 0 then
        if S.desperatePrayer:Cast(player) then return end
    end

    -- POWER WORD: SHIELD. Damage PREVENTED costs less mana than the same damage
    -- healed, so this sits above the heals -- and behind the Weakened Soul lock,
    -- because a shield we cannot cast yet must not stall the list.
    if enabled("priest_shield") and hpOk and shieldReady()
        and hp <= number("priest_shield_hp", 85)
        and buffMissing(S.powerWordShield) then
        if castShield() then return end
    end

    -- FADE. Threat, not damage: in a group it hands the mob back to the tank,
    -- which is the actual fix. Solo it does nothing, so inGroup() gates it.
    if enabled("priest_fade") and hpOk and inGroup()
        and hp <= number("priest_fade_hp", 50)
        and S.fade:Cooldown() <= 0 then
        if S.fade:Cast(player) then return end
    end

    -- PSYCHIC SCREAM. The reason it was left out of this bundle for so long is
    -- real and has not gone away: feared mobs RUN, often into more mobs, and
    -- come back. It is here as a panic button because at low health a mob that
    -- is running is a mob not hitting you, and eight seconds is a heal and a
    -- half. Two gates, either of which is enough: health, or being surrounded.
    if enabled("priest_psychic_scream") and S.psychicScream:Cooldown() <= 0 then
        local screamHp = number("priest_scream_hp", 30)
        local screamAdds = number("priest_scream_min_adds", 3)
        if (hpOk and hp <= screamHp) or meleeAdds() >= screamAdds then
            if S.psychicScream:Cast(player) then return end
        end
    end

    -- THE LEVEL-20 RACIAL COOLDOWN. What these four do differs by race and this
    -- repo cannot measure it; what it CAN measure is that all four are typed as
    -- big self-buff cooldowns, so they are spent the way a defensive cooldown is
    -- spent -- once, when health says the fight has gone wrong.
    local racialCd = firstKnown(RACIAL_COOLDOWNS)
    if enabled("priest_racial_cooldown") and hpOk and racialCd
        and hp <= number("priest_racial_cooldown_hp", 40)
        and racialCd:Cooldown() <= 0 then
        if racialCd:Cast(player) then return end
    end

    -- RENEW BEFORE THE BIG HEAL, and above it on purpose. Renew is the cheapest
    -- healing per point of mana the class has at this level, it ticks while you
    -- keep attacking, and its threshold is the highest of the three -- so the
    -- usual shape of a fight is Renew at 70, heal only if that was not enough.
    if enabled("priest_renew") and hpOk and hp <= number("priest_renew_hp", 70) then
        -- WHILE MOVING RENEW IS THE ONLY HEAL AT ALL, so this toggle decides
        -- whether a priest running away heals or just runs.
        if (not player.moving) or enabled("priest_renew_moving") then
            if buffMissing(S.renew) then
                if S.renew:Cast(player) then return end
            end
        end
    end

    if hpOk and hp <= number("priest_heal_hp", 55) then
        local h = healSpell(hp)
        if h and h:Cast(player) then return end
    end

    -- HOLY NOVA. Caster-centred: Cast(player), so no target is needed and no
    -- facing matters -- which is why it is HERE, above the target guard, and not
    -- with the rest of the damage below it. Being surrounded with nothing
    -- selected is precisely when it is the right button.
    --
    -- It is also expensive and pulls everything that hears it, hence a real add
    -- count rather than "more than one" -- and it repeats the mana floor rather
    -- than being moved under it, because the two branches between here and the
    -- floor (Hex of Weakness, Shadow Word: Pain) belong above the floor and must
    -- not be dragged below it.
    if enabled("priest_holy_nova")
        and manaAbove(number("priest_mana_floor", 25))
        and meleeAdds() >= number("priest_aoe_min_adds", 3) then
        if S.holyNova:Cast(player) then return end
    end

    if not target.exists or target.dead or not target.enemy then return end

    -- A RUNNER IS STOPPED BEFORE IT FETCHES ITS FRIENDS: stun / root / snare,
    -- else a ranged finisher (Settings > Combat "Stop fleeing enemies";
    -- aa/systems/flee_stop.lua). Absent on an older engine, then skipped.
    if C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    -- CHASTISE (Dwarf, level 20). dr_corrections.lua records it as an
    -- INCAPACITATE, which means our own dot ticking will break it -- so it is
    -- not crowd control here, it is a stun-shaped panic button that buys the one
    -- heal the branches above could not fit in. Health-gated for that reason.
    if enabledOff("priest_chastise") and hpOk
        and hp <= number("priest_chastise_hp", 40)
        and S.chastise:Cooldown() <= 0 then
        if S.chastise:Cast(target) then return end
    end

    -- HEX OF WEAKNESS (Troll, level 10). A one-cast debuff: applied once per mob
    -- and then left alone, cheap, and it blocks nothing -- so it stays above the
    -- mana floor and keeps its default-ON checkbox.
    --
    -- ITS OWN CHECKBOX, since 2026-09-27. It used to share one with Starshards,
    -- which is a channel that stalls every heal in the file, so a Night Elf who
    -- wanted the safe half could not drop the dangerous half and a Troll who
    -- unticked the dangerous half lost a debuff that was never the problem. They
    -- are different abilities on different races and they get different controls.
    if enabled("priest_hex_of_weakness") and dotNeeded(S.hexOfWeakness) then
        if S.hexOfWeakness:Cast(target) then return end
    end

    -- SHADOW WORD: PAIN. Cast once, tick for the rest of the fight -- the best
    -- damage per mana the class has, which is why it is above the mana floor and
    -- not below it.
    --
    -- BUT NOT INTO A DYING MOB. A full-price dot on something that will be dead
    -- in two ticks is the most common way a levelling priest wastes mana, and
    -- the target-health floor is what stops it.
    local dotFloor = number("priest_dot_min_hp", 25)
    local targetHp = target.hp
    local targetHpOk = type(targetHp) == "number" and target.hpMax > 0
    local worthDotting = (not targetHpOk) or targetHp >= dotFloor

    if enabled("priest_swp") and worthDotting and dotNeeded(S.shadowWordPain) then
        if S.shadowWordPain:Cast(target) then return end
    end

    -- THE WAND, and it is ABOVE the nuke rather than a last resort. It costs no
    -- mana, it does not reset the five-second rule, and the guide is blunt about
    -- it: without a wand "killing enemies does begin to slow down dramatically".
    -- Starting it early means it is already swinging while the dots tick.
    --
    -- AND IT DOES NOT RETURN. Shoot costs no global cooldown, so starting the
    -- wand is not a turn spent: the tick carries on into the opener and the nuke.
    -- Returning here meant a wand start on the first tick of a pull skipped the
    -- Holy Fire opener, the mob then fell under the 80% fresh-pull gate, and a
    -- default-ON setting never fired on any pull in the session. See the header
    -- for why the mage's canAffordCast gate is not what this branch wants.
    if enabled("priest_wand") then
        startWand()
    end

    -- Below the mana floor, stop spending on nukes. Everything above this line
    -- still fires; everything past here is discretionary, and arriving at the
    -- next pull empty costs more than this pull's last Smite gains.
    if not manaAbove(number("priest_mana_floor", 25)) then return end

    -- STARSHARDS (Night Elf, level 10), and every gate on it is load-bearing.
    --
    -- IT IS A CHANNEL: aa/data/classic_beta/lists_pvp.lua:1024 is
    -- `[10797] = { school = "arcane", type = "damage", channel = true, ... }`,
    -- and the same for every rank. framework.lua's Spell:Cast refuses outright
    -- while the player is channelling, so for the whole of a Starshards channel
    -- this file can cast NOTHING -- shield, Renew, Flash Heal and Desperate
    -- Prayer all return false. That makes it the one damage button here whose
    -- cost is measured in heals, not in mana.
    --
    -- So: OFF by default (the warlock's Drain Soul precedent), below the mana
    -- floor, and above an OWN-HEALTH floor at the Renew threshold -- the moment
    -- the heal ladder starts wanting globals, this may not take one. An
    -- unreadable health bar refuses too, which is the fail-SAFE direction here
    -- and the opposite of the dot branches: guessing wrong costs one channel,
    -- guessing wrong the other way costs the character.
    if enabledOff("priest_starshards") and hpOk
        and hp > number("priest_renew_hp", 70)
        and S.starshards:Known() and S.starshards:Cooldown() <= 0 then
        if S.starshards:Cast(target) then return end
    end

    -- DEVOURING PLAGUE. Big dot, big cost, 24-second cooldown, and Shadow rather
    -- than Holy -- so it is on its own toggle and shares the dying-mob floor.
    if enabled("priest_devouring_plague") and worthDotting
        and dotNeeded(S.devouringPlague) then
        if S.devouringPlague:Cast(target) then return end
    end

    -- HOLY FIRE AS THE OPENER, which is what the guide leads with. It leaves a
    -- burn, so the dot check is what stops it being re-cast -- and the fresh-pull
    -- health gate is the braces to that belt: if this build's Holy Fire leaves no
    -- aura we can read, the worst case is that it replaces Smite for the first
    -- fifth of the fight instead of spamming all the way down.
    --
    -- A TARGET WHOSE HEALTH CANNOT BE READ IS NOT A FRESH PULL here, so the
    -- opener sits it out. That is the one place on this page where "cannot tell"
    -- refuses rather than proceeds, and it is deliberate: the cost of guessing
    -- wrong is paid on every tick of every fight, while the cost of not opening
    -- with Holy Fire is one Smite instead.
    if enabled("priest_holy_fire_opener") and targetHpOk and targetHp >= OPENER_HP
        and dotNeeded(S.holyFire) then
        if S.holyFire:Cast(target) then return end
    end

    -- MIND BLAST. The biggest single hit available and the most expensive thing
    -- in the kit per point of damage, with a cooldown to match -- so it gets its
    -- own, higher, mana gate on top of the floor above. It also makes threat you
    -- cannot shed, which is the other reason not to lead on it in a group.
    if enabled("priest_mind_blast")
        and manaAbove(number("priest_mind_blast_mana", 40)) then
        if S.mindBlast:Cast(target) then return end
    end

    -- MANA BURN. Off by default: it is a three-second channel that deals no
    -- damage worth counting, and the only thing it buys is a caster that cannot
    -- nuke you. Against anything without a mana bar it is pure waste, which is
    -- what targetUsesMana refuses.
    if enabledOff("priest_mana_burn") and targetUsesMana() then
        if S.manaBurn:Cast(target) then return end
    end

    -- THE NUKE, last. Everything above either costs nothing, saves the pull, or
    -- pays for itself over the whole fight; this is the branch that just spends
    -- mana for damage, so it is the one the mana floor is protecting you from.
    local nuke = mainNuke()
    if nuke then
        if nuke:Cast(target) then return end
    end
end)

return priest
