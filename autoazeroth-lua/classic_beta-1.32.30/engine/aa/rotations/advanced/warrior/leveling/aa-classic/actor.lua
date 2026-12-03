-- Warrior Levelling (Classic) -- actor.lua
--
-- A LEVELLING rotation, not a raid one. A Classic warrior's whole problem is
-- RAGE: you start a fight with none, you generate it by being hit and hitting,
-- and anything you press is competing with Heroic Strike for the same pool.
--
-- Written against AA.Classic (aa/classic/framework.lua). See
-- MD/classic_beta/client-api.md for why: aura reads are REFUSED for the whole
-- of combat on this client, spell ids are RANKS, and UnitHealth is a SECRET
-- number that throws on arithmetic.
--
-- === EVERY THRESHOLD BELOW IS A SETTING =================================
--
-- Added 2026-09-27 with gui.lua. Before that every number in this file was a
-- constant and the rotation was take-it-or-leave-it; the bijection gate
-- (tools/check_bijection.py) now holds both directions, so a box in the panel
-- means a branch here and a branch here means a box in the panel.
--
-- READ AT CALL TIME, NEVER AT FILE SCOPE. A file-scope read captures the
-- default for the life of the session and the user's control then silently does
-- nothing -- the exact defect the warlock bundle documents at length.
--
-- === RAGE IS READ AS AN ABSOLUTE, NOT A PERCENTAGE ======================
--
-- player.mana / player.power give a PERCENTAGE. For rage that is nearly the
-- same number (base max rage is 100) but not guaranteed to stay so, and every
-- ability cost in this file is an absolute rage figure. player.powerCur is the
-- laundered absolute, so that is what the gates below use -- mixing the two
-- would make every threshold wrong by whatever the max rage happens to be.
--
-- === THE ORDER, AND WHERE IT LEAVES THE GUIDE ===========================
--
-- The level 20 Arms guide (wowhead.com/forever, Shoop, 2026/09/26) gives:
--
--   Battle Shout -> Rend -> Slam (only just after a swing) -> Thunder Clap
--   -> Victory Rush -> Heroic Strike        (Cleave instead of Heroic Strike on
--                                            a pack)
--
-- and says the standard levelling pull is Charge, Rend, Thunder Clap, then
-- Sunder Armor until it dies. Two deliberate departures:
--
--   * THUNDER CLAP SITS ABOVE SLAM here, not below it. The guide's own reason
--     for ranking Thunder Clap highly is the 20 percent attack speed cut
--     (double Vanilla's), and our Thunder Clap branch only fires when the
--     DEBUFF IS ACTUALLY MISSING -- roughly once per mob. Ordering a
--     once-per-mob maintenance cast above a filler costs at most one clipped
--     swing every 30 seconds and guarantees the slow is up.
--   * VICTORY RUSH SITS NEAR THE TOP, not fifth. It is free, it heals, and it
--     EXPIRES: a heal that vanishes if you press something else first does not
--     belong below two rage spends.
--
-- Reactive abilities (Overpower, Revenge) go above everything because they are
-- 5 rage, appear without warning, and cannot be held.
--
-- === WHAT THIS DELIBERATELY DOES NOT DO =================================
--
--   * NO STANCE DANCING. A stance swap costs the rage bar, so the panel offers
--     "keep me in this stance" and nothing swaps per ability. See keepStance.
--   * No taunting a mob off a party member: that needs the nameplate attacker
--     model the mage bundle carries and this bundle does not.
--   * No Shield Block, and no automatic targeting -- see spells.lua.
--
-- Stating these is the point: an empty branch is easy to mistake for a bug.
--
-- === THIS FILE HAS OFFLINE COVERAGE =====================================
--
--     tools\lua51\lua.exe tools\test_classic_warrior.lua .
--
-- tools/test_classic_warrior.lua LOADS THIS FILE, with setfenv, against stub
-- spells that record every cast attempt and refuse it -- so a whole priority
-- pass is observable. Added 2026-09-27 because no test suite loaded any classic
-- levelling bundle at all, and four defects in this one were found by reading it
-- rather than by running it. Every fix below that the tests pin was mutated and
-- watched go red; if you change a gate here and that suite still passes, the
-- assertion was weaker than it looked -- fix the test too.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Warrior levelling cannot load: AA.Classic is unavailable, and this bundle "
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
        AA.Log:Error("Rotation", "Warrior levelling (aa-classic) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target = C.player, C.target

-- Spec is a STUB on Classic: 1.60 has no specialisations at all.
local CLASSIC_SPEC = 1

local warrior = C.Actor:New({ spec = CLASSIC_SPEC, class = "warrior" })

-- === SETTINGS ===========================================================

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
-- ...and its opposite, for the controls that ship OFF (in-combat stance
-- correction, Intimidating Shout). KEEP THIS IN STEP WITH gui.lua: the default
-- lives in two places -- the declaration the panel paints and the fallback read
-- here when no settings table was ever built -- and a rotation that behaves
-- differently from the box the user is looking at is the worst of both.
local function enabledOff(key)
    return setting(key, false) and true or false
end

-- === FIXED FACTS, NOT PREFERENCES =======================================
--
-- These are the game's numbers, so they are constants rather than sliders. A
-- slider for "how much rage does Rend cost" would only let the user be wrong.
local COST_SHOUT     = 10
local COST_REND      = 10
local COST_HAMSTRING = 10
local COST_INTERCEPT = 10
local COST_DEMO      = 10
local COST_SUNDER    = 15
local COST_SLAM      = 15
local COST_TCLAP     = 20
local COST_WHIRLWIND = 25
local COST_BIG       = 30    -- Mortal Strike / Bloodthirst
local SLAM_CAST      = 1.5   -- seconds; what the swing guard has to fit in
local DOT_REFRESH    = 1.5
local MELEE_REACH    = 8     -- Intercept below this is pointless; we are there
local GAP_MAX        = 30    -- Charge and Intercept reach 25; beyond 30 is an
                             -- UNREAD distance (999), not a far-away mob

-- The proc Victory Rush needs, from this build's OWN table: class_spells.lua:140
-- carries "Victorious State (DND)" = 402974 under the warrior mask, alongside
-- Victory Rush 402927 at level 20. A fixed id and not a name, because it is not
-- a spell we cast -- ns.spells only binds castable names -- and it is single
-- rank, so there is no chain to walk.
local VICTORIOUS_STATE = 402974
local VR_BLIND_RETRY   = 3   -- seconds; see victoryRushDue

-- === "CANNOT TELL" MUST NEVER MEAN "NOT THERE" =========================
--
-- unit.debuff(id) answers TRUE when unknown, debuffRemains answers 0.
-- Presence is asked with the SAFE one and the timer only consulted after.
-- The reverse turns "unknown" into a re-cast every tick, which is what made a
-- Warlock spam Immolate and starve every spell below it in its priority list.
local UNKNOWN_DURATION = 900

-- ONE RANK-AWARE TEST FOR EVERY TARGET DEBUFF THIS FILE MAINTAINS.
--
-- This used to read target.debuff(spell:Id()) and target.debuffRemains(spell:Id()),
-- and Id() is the ONE rank this character casts. That is the 2026-09-27 Arcane
-- Intellect bug on the TARGET side, and a warrior meets it constantly because
-- every debuff here is ranked AND castable by any other warrior on the same mob:
-- Rend has four ranks, Thunder Clap four, Sunder Armor four, Demoralizing Shout
-- four, Hamstring three (see the chains in spells.lua). A stranger's HIGHER rank
-- is a different id, so the narrow check read "missing"; the server then refuses
-- our weaker rank with "a more powerful spell is already active" -- but
-- Spell:Cast answers true merely because CastSpellByID was issued
-- (aa/classic/framework.lua:1474-1497), so the actor RETURNS and every branch
-- below this one starves for the whole fight. CombatAuras:Remains answers 0, not
-- nil, for an id it has no record of (aa/systems/combat_auras.lua:594-596), so
-- there was no "cannot tell" to save it either.
--
-- Spell:BuffRemains walks the whole rank chain and reports about whichever rank
-- is actually present, so the presence test and the refresh timer read the SAME
-- aura. Its three-way answer is what the branches need:
--
--   nil   every rank positively confirmed absent -> apply it
--   0     up, but the duration cannot be read    -> leave it alone
--   > 0   seconds remaining                      -> refresh inside the window
--
-- `window` nil means "only when absent", which is what Hamstring and
-- Demoralizing Shout want: they are applied once and never refreshed.
local function debuffNeeded(spell, window)
    if not spell then return false end
    if not spell:Id() then return false end        -- not trained yet
    if not spell.BuffRemains then return false end

    local left = spell:BuffRemains(target)
    if left == nil then return true end
    if left <= 0 then return false end
    if left >= UNKNOWN_DURATION then return false end
    return left < (window or 0)
end

-- COUNTS EVERY RANK, not just the one we would cast.
--
-- This used to be `player.buff(spell:Id())`, and Id() is the ONE rank this
-- character casts. Reported 2026-09-27 on the MAGE bundle, and every classic
-- bundle had the same narrow check: a tester's mage span Arcane Intellect for
-- ever because another mage had cast a HIGHER RANK on him. The aura present was
-- not the id being checked, so the check said missing; the cast could not replace
-- a stronger buff, so nothing ever changed. Any ranked self-buff can do this --
-- a stranger's Battle Shout, Fortitude or Aspect is the same shape.
--
-- Spell:BuffMissing walks the whole rank chain and keeps the "unknown means leave
-- it alone" rule (see aa/classic/framework.lua). `extra` names other spells that
-- occupy the SAME SLOT and therefore also satisfy the buff.
local function buffMissing(spell, extra)
    if not spell or not spell.BuffMissing then return false end
    return spell:BuffMissing(player, extra)
end

-- === MAY WE TRY VICTORY RUSH THIS TICK? ================================
--
-- Victory Rush sits at the TOP of the in-combat list, above the interrupts, the
-- generators and every rage spend. It has no cooldown and no rage cost, so the
-- only thing that stops Cast() returning true on every tick is Spell:Usable()
-- -> C_Spell.IsSpellUsable modelling the missing Victorious State proc. That API
-- is present on this client (MD/classic_beta/client-api.md:134) but whether it
-- models THIS proc is UNVERIFIED IN GAME, and the cost of being wrong is not one
-- wasted cast -- it is every branch below this line, for the whole session.
--
-- So the proc is asked about directly. The awkward part, and why this is not a
-- bare `if player.buff(id)`: CombatAuras:Remains answers 0 both for "gone" and
-- for "no record at all" (aa/systems/combat_auras.lua:566-596), so
-- player.buff(402974) reads FALSE in both cases and a bare gate would DELETE
-- Victory Rush outright on any build where the proc never reaches the tracker.
-- The combat log should reach it -- onCombatLog keeps every aura applied to the
-- player, not only ones we applied (combat_auras.lua:206-212) -- but "should"
-- is not "measured", and this file does not get to guess in the direction that
-- silently removes an ability.
--
-- Hence: cast when the proc reads present, and when it reads absent try anyway
-- every VR_BLIND_RETRY seconds. A blind attempt with the proc genuinely down
-- costs nothing at all -- Spell:Cast refuses when Castable is false and the
-- priority list simply continues -- while the throttle means that even if BOTH
-- signals are wrong the list below stalls on one tick in thirty rather than all
-- of them, and a real proc (a 20 second window) is still taken within 3s.
local lastVictoryRushTryAt = nil

local function victoryRushDue()
    -- TRUE here also covers an unreadable aura, which is the house rule: buff()
    -- answers true when it cannot tell (aa/classic/framework.lua:590-596).
    if player.buff(VICTORIOUS_STATE) then return true end
    local t = GetTime()
    if type(t) ~= "number" then return true end
    if lastVictoryRushTryAt and (t - lastVictoryRushTryAt) < VR_BLIND_RETRY then
        return false
    end
    lastVictoryRushTryAt = t
    return true
end

local function rage()
    local r = player.powerCur
    return type(r) == "number" and r or 0
end

-- Can we pay for this ability AND still have the reserve left?
--
-- The reserve is what keeps Overpower and Revenge castable: both are 5 rage,
-- both appear without warning, and a rotation that has spent the bar on Sunder
-- cannot take either. Overpower and Revenge themselves do NOT go through here --
-- they are what the reserve is for.
local function canSpend(cost)
    return rage() >= (cost + number("war_rage_reserve", 15))
end

local function addsInMelee()
    local ok, n = pcall(function()
        return C.enemies:Count(number("war_aoe_range", 8))
    end)
    if not ok or type(n) ~= "number" then return 0 end
    return n
end

-- === IS AN AREA ABILITY SAFE TO PRESS? =================================
--
-- Owner, 2026-10-06, after three deaths in one murloc camp: "overpulling or
-- standing too close to an agrod mob can then make the agro chain". The log of
-- the third: Thunder Clap (6343) and Demoralizing Shout (1160) cast in every
-- fight. On Classic both land on EVERY enemy in range, fighting us or not, and
-- whatever they touch joins the fight. addsInMelee() above cannot see the
-- problem -- it counts the `enemies` bucket, which is units already in combat.
--
-- So the question goes to the host's attacker bookkeeping:
-- AA.Threat:BystanderCount(yd) is the number of living, attackable units within
-- that range that are NOT already fighting us or our pet (aa/systems/threat.lua;
-- object-manager distance, so surface to surface). Thunder Clap reaches 8-10 yd
-- and Demoralizing Shout 10; 12 leaves a step of slack for a mob walking in.
--
-- A bundle's `AA` is the ENGINE table, and AA.Threat lives on the host one. It
-- puts itself on the engine table from its own rescan (threat.lua, update) --
-- NOT from aa/core/engine_host.lua, which is in the LOADER_SET and so is not
-- delivered by an engine ship. READ AT CALL TIME, like the settings: it lands
-- a tenth of a second after the engine does, not at file scope.
--
-- CANNOT TELL MEANS HOLD. nil from BystanderCount (engine not up, scan stale), a
-- throw, or no AA.Threat at all is not "nobody there". This is the opposite of
-- most gates in this file, on purpose: a held Thunder Clap costs a fifth of one
-- mob's swings, a wrong one costs the camp. war_aoe_safe turns the guard off.
local AOE_BYSTANDER_YD = 12

local function aoeSafe()
    if not enabled("war_aoe_safe") then return true end
    local T = AA.Threat or (AA.Engine and AA.Engine.Threat)
    if not (T and T.BystanderCount) then return false end
    local ok, n = pcall(T.BystanderCount, T, AOE_BYSTANDER_YD)
    if not ok or type(n) ~= "number" then return false end
    return n == 0
end

-- === IS A GAP CLOSER SAFE TO PRESS? ====================================
--
-- Spec docs/superpowers/specs/2026-10-07-pull-control-design.md, behaviour 4.
-- The Longshore murloc camp, 2026-10-06: after every kill a new mob 20-26 yd
-- away was picked "and the rotation casts Charge (id 100) into it" -- five
-- deaths. Charge (and Intercept) land us where the TARGET stands: beside its
-- friends, inside their aggro range, with no way to pull it out first.
--
-- AA.PullControl:GapCloserSafeAt(guid, x, y) (aa/systems/pull_control.lua, put
-- on the engine table by threat.lua's rescan) answers true when the target
-- stands alone on ground no other idle mob's ring covers, false when it does
-- not, and nil when it cannot tell.
--
-- CANNOT TELL MEANS HOLD -- the same rule, for the same reason, as aoeSafe
-- above: walking the last twenty yards costs two seconds, a Charge into a pack
-- costs the character. war_charge_safe turns the guard off.
local function gapCloserSafe()
    if not enabled("war_charge_safe") then return true end
    local PC = AA.PullControl or (AA.Engine and AA.Engine.PullControl)
    if not (PC and PC.GapCloserSafeAt) then return false end
    local ok, safe = pcall(function()
        local x, y = target.position()
        return PC:GapCloserSafeAt(target.guid, x, y)
    end)
    return ok and safe == true
end

-- === PULL WITH A RANGED WEAPON =========================================
--
-- Owner, 2026-10-09: "can we add a 'pull with ranged' toggle ... this would use
-- ranged spells / attacks to pull mobs (specially when we pick one mob out of a
-- pack and pull back to kill it)" -- and, the same day: "ranged pull for mele
-- (such as warrior) should be in the rotation settings!!!! not combat".
--
-- THE SHOT IS NOT CAST FROM THIS FILE. Opening a pull is a walk as much as a
-- cast -- stop at range, shoot once, and in a pack drag the mob out -- so the
-- quest engine does it (aa/systems/quest_engine.lua, _rangedPull) with this
-- rotation held, and AA.PullControl picks the shot (Shoot Bow / Gun / Crossbow,
-- Throw) from what is in the ranged slot. This bundle's part is the SWITCH: it
-- hands PullControl a reader for war_pull_ranged -- the road war_charge_safe
-- takes to PullControl just above, in the other direction.
--
-- A READER, NOT A VALUE: the no-pull supervisor stops this actor ticking
-- between fights, which is exactly when the engine asks. Handed over at file
-- scope when PullControl is already on the engine table, and again from the
-- tick -- it lands there a moment after the engine does (see aoeSafe above).
-- An engine too old to know RotationPullRanged is simply not told.
--
-- === ONE OPENER, NEVER TWO: CHARGE OR THE RANGED PULL ====================
--
-- Owner, 2026-10-09: "if charge is enabled for pulling then throw must be
-- disabled, if throw is enabled, charge is disabled... force that....".
--
-- Both boxes are ways of OPENING a fight and they cannot both happen: the shot
-- puts us in combat and Charge cannot be used there, and a Charge leaves
-- nothing to shoot at. So the pair is reconciled HERE, every time either of
-- them is read -- by the tick, and by the reader the engine calls between
-- fights when this actor is not ticking at all.
--
-- THE RULE, when both read on:
--   * the one turned on MOST RECENTLY wins and the other is switched off. We
--     know which that is from the pair as we last left it: ranged was on and
--     Charge was not -> Charge is the new one.
--   * NO HISTORY (first look at this table -- an old profile -- or both came on
--     between two looks) -> RANGED wins. Charge is on by DEFAULT, so a user who
--     has just ticked ranged for the first time is exactly this case; ranged is
--     only ever on because somebody chose it.
--
-- THREE LAYERS, each good without the others:
--   1. the LIVE table is corrected, so every later read agrees and the panel
--      paints the corrected value the next time it draws the tab;
--   2. gui.lua's ns.saveSetting puts it on disk (AA.UI:Persist -- the same road
--      the panel's own clicks take), so it survives a reload;
--   3. the ANSWER returned here is exclusive whatever became of 1 and 2. A
--      table that refuses the write still reads both-on next time; that is
--      recognised (we left it both-on ourselves) and the last verdict HOLDS,
--      rather than flip-flopping the winner on every look.
--
-- THE PANEL HAS NO CHANGE HOOK. aa/core/ui_declarative.lua emitElement carries
-- no callback for a checkbox, and the rotation page (aa/ui, the file named
-- rotation_settings -- spelled out because tools/check_bijection.py reads the
-- dotted form as a setting) paints a box once from the table
-- (cb:SetChecked(saved[el.var])) and keeps no handle to it -- so
-- nothing here can untick the other box while the user is looking at it. The
-- VALUE is corrected within a tick; the BOX catches up on the next draw of the
-- tab. Both tooltips say that the other one is switched off.
--
-- INTERCEPT IS NOT PART OF THIS: the owner said Charge "for pulling", and
-- Intercept is the in-combat gap closer. war_charge_safe and
-- war_charge_min_range are untouched.
local opener = { tbl = nil, rawCharge = false, rawRanged = false, charge = true, ranged = false }

-- The two boxes as the store has them. The ONLY place either is read.
local function openerBoxes()
    return enabled("war_charge"), enabledOff("war_pull_ranged")
end

-- Switch one of the two off: live table, then disk. Neither may throw into the
-- tick or into the engine's reader -- a failed write costs the write, and
-- layer 3 above still holds.
local function switchOpenerOff(name, because)
    local live = ns.settings
    if type(live) == "table" then
        pcall(function() live[name] = false end)
    end
    local save = ns.saveSetting
    if type(save) == "function" then pcall(save, name, false) end
    if AA.Log and AA.Log.Info then
        pcall(AA.Log.Info, AA.Log, "Rotation",
            "%s switched off: %s (only one of the two can open a fight).", name, because)
    end
end

-- -> chargeOpener, rangedPull. Never both true.
local function openerPair()
    local live = ns.settings
    local charge, ranged = openerBoxes()
    local same = opener.tbl ~= nil and opener.tbl == live
    if charge and ranged then
        local keepCharge
        if same and opener.rawCharge and opener.rawRanged then
            -- We left this table both-on: it refused the write. Hold the verdict.
            keepCharge = opener.charge
        else
            keepCharge = (same and opener.rawRanged and not opener.rawCharge) and true or false
            if keepCharge then
                switchOpenerOff("war_pull_ranged", "Charge was turned on")
            else
                switchOpenerOff("war_charge", "the ranged pull is on")
            end
        end
        -- What the store says NOW -- both-on again means the write was refused.
        opener.rawCharge, opener.rawRanged = openerBoxes()
        if keepCharge then ranged = false else charge = false end
    else
        opener.rawCharge, opener.rawRanged = charge, ranged
    end
    opener.tbl, opener.charge, opener.ranged = live, charge, ranged
    return charge, ranged
end

local function pullRangedOn()
    local _, ranged = openerPair()
    return ranged
end
-- An old profile with both ticked is put right as the bundle loads, before the
-- engine is ever handed the reader.
openerPair()
local function publishPullRanged()
    local PC = AA.PullControl or (AA.Engine and AA.Engine.PullControl)
    if PC and PC.RotationPullRanged then
        pcall(PC.RotationPullRanged, PC, "WARRIOR", pullRangedOn)
    end
end
publishPullRanged()

-- === TELL THE QUEST ENGINE WHEN CHARGE IS THE OPENER (2026-11-22) ======
--
-- Owner, 2026-11-22 18:25: "warriors should CHARGE their targes to generate
-- rage". Targeting the mob on the way in (quest_engine.lua, _engage) left the
-- Charge branch below a moving window: the walk ran on to 1 yd. So the quest
-- engine now stops the approach inside Charge's reach -- when THIS reader says
-- Charge is the opener (war_charge after the one-opener rule), whether the pack
-- guard is on, the minimum range, and whether Charge is ready (trained, off
-- cooldown -- a global cooldown does not count -- and usable: Battle Stance,
-- out of combat). The guard itself is asked by the engine at the mob's own
-- spot (AA.PullControl:GapCloserSafeAt), the same question gapCloserSafe asks.
-- One table, refilled on each read: the engine asks every tick of an approach.
local CHARGE_GCD = 1.5
local chargeState = { on = false, guard = true, minRange = 10, ready = false }
local function chargeOpenerState()
    local st = chargeState
    st.on = openerPair() and true or false
    st.guard = enabled("war_charge_safe")
    st.minRange = number("war_charge_min_range", 10)
    local sp, ready = S.charge, false
    -- IN COMBAT CHARGE IS NO OPENER (owner, 2026-11-29: "warrior cant charge if in
    -- combat, so if we are in combat we drop charge from opener"). Charge cannot be
    -- cast in combat, and a "ready" here would stop the approach at Charge range for
    -- a cast that never comes. Only a DEFINITE out-of-combat counts.
    if player.combat ~= false then
        st.ready = false
        return st
    end
    if sp and sp:Known() then
        local cd = sp:Cooldown()
        ready = type(cd) == "number" and cd <= CHARGE_GCD and sp:Usable() == true
    end
    st.ready = ready
    return st
end
local function publishCharge()
    local PC = AA.PullControl or (AA.Engine and AA.Engine.PullControl)
    if PC and PC.RotationCharge then
        pcall(PC.RotationCharge, PC, "WARRIOR", chargeOpenerState)
    end
end
publishCharge()

-- === WHICH STANCE ARE WE IN? ===========================================
--
-- NOT an aura read. The stance bar answers out of combat and in, where
-- C_UnitAuras is refused for the whole fight, and GetShapeshiftFormInfo hands
-- back the stance's SPELL ID -- which for a stance is the whole story, because
-- all three are single-rank (Battle 2457, Defensive 71, Berserker 2458).
--
-- The signature note is V1's and is load-bearing (see AA.Unit.Form in
-- aa/core/compat.lua): the returns are icon, active, castable, spellID -- the
-- spell id is LAST, not the icon. nil here means "cannot tell", and neither
-- function is MEASURED on this build -- MD/classic_beta/client-api.md does not
-- list them either way -- which is the other reason the caller treats nil as a
-- question rather than an answer.
--
-- Fetched as `_G.Name` rather than read as bare globals:
-- tools/check_undefined_globals.py carries a curated list of API names, and
-- GetShapeshiftFormInfo is not on it, so a direct read reports as the
-- `ambuknown` shape -- a typo'd global that silently reads nil.
--
-- AN INDEXED READ, NEVER rawget(_G, ...). It was rawget until 2026-10-01, copied
-- from aa/classic/combatlog.lua, which runs in a different environment. In a
-- bundle `_G` is the unlocker's proxy -- measured live in AA.EngineHost.ENV:
--
--   rawget(_G, "GetShapeshiftForm")   nil       (so is rawget(_G, "UnitHealth"))
--   _G.GetShapeshiftForm              function
--
-- Nothing is stored raw on it; everything arrives through its metatable. So the
-- stance read answered nil for ever, and keepStance below re-cast the stance
-- blind every STANCE_BLIND_RETRY seconds. Owner: "warrior rotation keps casting
-- battle stance?"
-- ALL THREE RETURN SHAPES, because compat.lua handles three and this copied
-- one. AA.Unit.Form (aa/core/compat.lua:256-280) deliberately accepts a NAME
-- STRING in r2 ("Very old clients put a name string 2nd"), a spell id in r4, and
-- a spell id in r3 as the fallback. Taking r4 alone means that on the older
-- (icon, name, isActive, isCastable) shape the 4th return is a BOOLEAN,
-- type(spellId) ~= "number", and this answered nil for ever -- which out of
-- combat had keepStance re-casting the stance on every single tick and starving
-- Battle Shout and Charge behind it. Neither function is MEASURED on this build,
-- so the shape is not knowable from here and all three are accepted.
--
-- The name path resolves through our OWN bound stances rather than through
-- C_Spell.GetSpellName: all three stances are single-rank, so the name is the
-- whole story, and it keeps this comparable with wanted:Id() either way.
local STANCE_KEYS = { "battleStance", "defensiveStance", "berserkerStance" }

local function stanceIdByName(name)
    local want = name:lower()
    for i = 1, #STANCE_KEYS do
        local s = S[STANCE_KEYS[i]]
        if s and type(s.name) == "string" and s.name:lower() == want then
            return s:Id()
        end
    end
    return nil
end

-- THE READ NOW COMES FROM THE FRAMEWORK (player.formId / player.formName),
-- which accepts the same three GetShapeshiftFormInfo shapes described above.
-- formId is 0 for a confirmed "no stance" and nil for unreadable; both stay nil
-- HERE, as before. When the client hands back only a NAME (the oldest shape,
-- no id), the name is still resolved through our own bound stances.
local function currentStanceId()
    local id
    pcall(function()
        local f = player.formId
        if type(f) == "number" then
            if f > 0 then id = f end
            return
        end
        local nm = player.formName
        if type(nm) == "string" and nm ~= "" then
            id = stanceIdByName(nm)
        end
    end)
    return id
end

local function wantedStance()
    local want = setting("war_stance", "auto")
    if want == "battle" then return S.battleStance end
    if want == "defensive" then return S.defensiveStance end
    if want == "berserker" then return S.berserkerStance end
    return nil       -- "auto" means leave the player where they are
end

-- Put us back in the chosen stance. Returns true when it spent the global.
--
-- THIS IS THE ONE PLACE IN THE FILE THAT FAILS CLOSED ON "CANNOT TELL", and
-- only in combat. Everywhere else an unreadable value falls through to acting,
-- because the cost of acting is a wasted cast. Here the cost is the whole rage
-- bar: a stance change dumps everything Tactical Mastery does not hold, so
-- swapping on a guess can empty a full bar mid-fight. Out of combat rage is
-- decaying to zero anyway, so there the same unreadable answer is allowed to
-- try -- which is also what makes the setting work at all on a client where the
-- stance bar cannot be read.
--
-- AND AN UNREADABLE STANCE MAY NOT HOLD THE OPENER HOSTAGE. Out of combat the
-- blind case used to cast and return TRUE on every tick, and the caller returns
-- on a true -- so Battle Shout and Charge never ran at all for as long as a
-- non-auto stance was selected. Now a blind attempt happens at most once every
-- STANCE_BLIND_RETRY seconds; between attempts the opener below gets its turn.
-- A real (readable) mismatch is not throttled, because then we KNOW.
local STANCE_BLIND_RETRY = 5
local lastBlindStanceAt = nil

local function keepStance(inCombat)
    local wanted = wantedStance()
    if not wanted or not wanted:Known() then return false end
    local now = currentStanceId()
    if now == nil then
        if inCombat then return false end
        local t = GetTime()
        if type(t) ~= "number" then return false end
        if lastBlindStanceAt and (t - lastBlindStanceAt) < STANCE_BLIND_RETRY then
            return false
        end
        lastBlindStanceAt = t
    elseif now == wanted:Id() then
        return false
    end
    return wanted:Cast(player) and true or false
end

-- === IS THERE A SHIELD IN THE OFF HAND? ================================
--
-- Shield Bash and Shield Wall need one, and the point of asking is honesty:
-- without this they are branches that fail silently on a two-handed leveller
-- for ever. FAILS OPEN -- nil means "cannot tell" and the caller tries the cast
-- and lets the client refuse it, because refusing on an unreadable inventory
-- would delete Shield Wall from a character who actually has a shield.
-- The read is C.EquippedItem(C.SLOT.OFFHAND) (framework): readable, itemId,
-- classId, subclassId, equipLoc.
local function hasShield()
    local readable, itemId, loc
    local ok = pcall(function()
        local r, id, _, _, l = C.EquippedItem(C.SLOT.OFFHAND)
        readable, itemId, loc = r, id, l
    end)
    if not ok or not readable then return nil end
    -- An empty off hand is readable with no item id, which is a real "no
    -- shield" rather than an unreadable one.
    if type(itemId) ~= "number" then return false end
    if type(loc) ~= "string" then return nil end
    return loc == "INVTYPE_SHIELD"
end

-- === WHEN DID WE LAST SWING? ===========================================
--
-- Slam stops the swing timer while it casts, so the guide's condition is "cast
-- it if you JUST swung". The read is now player.swingRemains (the framework
-- times the swing from the combat log and UnitAttackSpeed, launders both, and
-- answers nil when either half is unknown). This bundle used to subscribe to the
-- log itself; it no longer does.
--
-- A handle left on `ns` by an earlier load of this file is still unsubscribed
-- once, so a reload does not leave the old handler running beside the
-- framework's.
do
    local CL = AA.ClassicCombatLog
    if ns.swingHandle and CL and CL.Unsubscribe then
        pcall(function() CL:Unsubscribe(ns.swingHandle) end)
    end
    ns.swingHandle = nil
end

-- Seconds until the next main-hand swing, or nil for "cannot tell".
local function swingRoom()
    local left
    -- Inside a pcall: a trait read is laundered by the framework, but nothing
    -- below may be allowed to throw out of the priority list.
    pcall(function()
        local v = player.swingRemains
        if type(v) == "number" then left = v end
    end)
    return left
end

-- Is there room for a Slam before the swing it would clip?
--
-- UNREADABLE MEANS YES. A guard that deletes the ability whenever the combat
-- log is quiet is worse than an occasionally clipped swing, and the box in the
-- panel says so.
local function slamHasRoom()
    if not enabled("war_slam_swing_guard") then return true end
    local left = swingRoom()
    if left == nil then return true end
    return left >= SLAM_CAST
end

-- The level 40 talent strike, whichever tree was taken. Known() asks the
-- SPELLBOOK, so this is nil until the talent point is actually spent.
local function bigStrike()
    if S.mortalStrike:Known() then return S.mortalStrike end
    if S.bloodthirst:Known() then return S.bloodthirst end
    return nil
end

-- === AUTO ATTACK =======================================================
--
-- Owner, 2026-10-01: "spell 'attack' is not being used to engage combat and
-- generate rage?". It was not. The paladin, shaman and druid bundles each carry
-- an attackIfNeeded; this one never got it, so the only thing that ever started
-- the swing was the quest engine, once per mob. A warrior with no swing has no
-- rage, and every branch below is gated on rage.
--
-- NOT A CAST AND NOT A GLOBAL, so this returns nothing and never stops the
-- priority list -- it is called on the way past, in combat and out.
--
-- The whole decision is now C.StartAttack(target) (aa/classic/framework.lua).
-- It applies every guard this function used to carry: no swing while a retreat
-- is running (a swing that lands keeps the mob in combat with us and the
-- retreat only ends when combat drops), a living enemy target, not known to be
-- out of melee range (only an explicit false refuses), not while
-- IsCurrentSpell(6603) is explicitly true (an unreadable answer falls through
-- to starting it: a missed start costs the fight, a spare one nothing), and
-- once per target per 2 seconds.
local function attackIfNeeded()
    C.StartAttack(target)
end

-- THIS BUNDLE'S OWN SWITCHES for the spells on AA.FleeStop's lists
-- (aa/systems/flee_stop.lua): a spell switched off in this panel stays off
-- when the target runs. A spell with no switch here is allowed.
local FLEE_SWITCH = { Hamstring = "war_hamstring" }
local function fleeAllow(name)
    local key = FLEE_SWITCH[name]
    if key == nil then return true end
    return enabled(key)
end

warrior:Init(function()
    -- The "pull with a ranged weapon" box, handed to AA.PullControl (no cast,
    -- no read of the client: one table lookup when nothing has changed).
    publishPullRanged()
    publishCharge()

    -- Charge OR the ranged pull, never both (see ONE OPENER, NEVER TWO). Read
    -- here, in combat and out, so a box ticked mid-fight is put right within
    -- this tick rather than at the next pull. Two table reads when nothing
    -- changed.
    local chargeOpener = openerPair()

    -- Free, so first: it costs no global and never stops the list.
    attackIfNeeded()

    -- === OUT OF COMBAT FIRST ============================================
    --
    -- Before the combat gate, not behind it.
    if not player.combat then
        -- Stance first: out of combat the swap costs rage that was decaying to
        -- zero anyway, and every branch below cares which stance we are in.
        -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a
        -- definite not-mounted lets the stance and the shout through (nil counts
        -- as mounted). Charge below is engagement, not upkeep, and stays.
        local mountedNow = player.mounted ~= false
        if not mountedNow and keepStance(false) then return end

        if not mountedNow and enabled("war_battle_shout") and buffMissing(S.battleShout) then
            if S.battleShout:Cast(player) then return end
        end

        -- Charge is the opener: it closes the gap AND generates rage, which is
        -- the warrior's whole opening problem. Only at range, only out of
        -- combat -- both are requirements of the ability itself.
        --
        -- chargeOpener is war_charge AFTER the one-opener rule: it is false
        -- whenever the ranged pull is the opener, whatever the box says.
        if chargeOpener and target.exists and target.enemy
            and not target.dead then
            -- Upper bound for the same reason Intercept has one: an unreadable
            -- distance answers 999, and charging a mob we cannot locate is a
            -- refused cast once per tick rather than an opener.
            local d = target.distance
            if d >= number("war_charge_min_range", 10) and d <= GAP_MAX and gapCloserSafe() then
                if S.charge:Cast(target) then return end
            end
        end
        return
    end

    -- === IN COMBAT ======================================================

    -- Correcting the stance in combat throws the rage bar away, so it is opt-in
    -- and it happens FIRST -- doing it after spending rage would waste the
    -- spend as well as the bar.
    if enabledOff("war_stance_combat") and keepStance(true) then return end

    -- PANIC BUTTONS sit before the target guard: being beaten on with nothing
    -- selected is exactly when they matter.
    local hp = player.hp
    local hpOk = type(hp) == "number" and player.hpMax > 0
    -- `hp > 0` IS NOT REDUNDANT. Unit.hp divides a laundered current by a
    -- laundered max, and an unreadable CURRENT health launders to 0 while the
    -- max still reads fine -- so a refused read looks exactly like being dead.
    -- A living warrior is never at 0, so this is the cheapest way to tell an
    -- emergency from a failed read, and it costs a five-minute cooldown to get
    -- wrong.
    if hpOk and hp > 0 and hp <= number("war_panic_hp", 25) then
        -- Shield Wall first where there is a shield: 75 percent of the incoming
        -- damage gone beats anything else a warrior owns.
        if enabled("war_shield_wall") and hasShield() ~= false then
            if S.shieldWall:Cast(player) then return end
        end
        if enabled("war_retaliation") then
            if S.retaliation:Cast(player) then return end
        end
        -- Intimidating Shout ships OFF: it makes the pack run through the next
        -- camp and back, and a fleeing mob cannot be hit.
        if enabledOff("war_intimidating_shout") and target.exists
            and target.enemy and not target.dead then
            if S.intimidatingShout:Cast(target) then return end
        end
    end

    if not target.exists or target.dead or not target.enemy then return end

    -- A RUNNER IS STOPPED BEFORE IT FETCHES ITS FRIENDS: stun / root / snare,
    -- else a ranged finisher (Settings > Combat "Stop fleeing enemies";
    -- aa/systems/flee_stop.lua). Absent on an older engine, then skipped.
    if C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    -- TARGET HEALTH, READ ONCE, WITH THE SAME VALIDITY FLAG AS THE PLAYER'S.
    --
    -- The argument at the player gate above applies here word for word and this
    -- file used to apply it only to itself: Unit.hp divides a laundered current
    -- by a laundered max and an unreadable CURRENT launders to 0 while the max
    -- still reads (aa/classic/framework.lua:452-458), so a refused read on the
    -- target looks exactly like a corpse at 0 percent. Untreated that SILENTLY
    -- DELETES REND -- `0 > 25` is false, and Rend is the guide's number two
    -- priority -- and it makes Execute and Hamstring fire at a full-health mob.
    -- A fail-closed on "cannot tell" inverts the rule the rest of the file
    -- follows, so each caller below decides its own direction explicitly.
    local thp = target.hp
    local thpOk = type(thp) == "number" and target.hpMax > 0 and thp > 0

    -- Victory Rush: free healing after a kill, and it EXPIRES. Taken early for
    -- that reason -- see the header on where this leaves the guide's order.
    --
    -- THE PROC GATE IS BELT AND BRACES against Usable() not modelling
    -- Victorious State on this build -- see victoryRushDue for why it is not a
    -- bare aura test and what each answer costs.
    if enabled("war_victory_rush") and victoryRushDue() then
        if S.victoryRush:Cast(target) then return end
    end

    -- INTERRUPTS. A caster silenced is a caster not hitting you. Shield Bash
    -- wants a shield, Pummel wants Berserker Stance; whichever is available
    -- wins, and neither costs the reserve because the window is one cast long.
    -- C.ShouldInterrupt: casting OR channelling, not known un-interruptible.
    -- (target.casting alone is nil during a channel, so channels were never hit.)
    if enabled("war_interrupt") and C.ShouldInterrupt(target) then
        if hasShield() ~= false and S.shieldBash:Cast(target) then return end
        if S.pummel:Cast(target) then return end
    end

    -- RAGE GENERATORS, only while genuinely starved.
    if rage() <= number("war_rage_starved", 20) then
        -- Bloodrage is PAID FOR IN HEALTH, and it keeps taking health for ten
        -- seconds after. An unreadable health read blocks it: this is the one
        -- gate in the file that refuses on "cannot tell", because the cost of
        -- being wrong is the character's life total rather than a wasted cast.
        if enabled("war_bloodrage") and hpOk
            and hp >= number("war_bloodrage_hp", 50) then
            if S.bloodrage:Cast(player) then return end
        end
        -- Berserker Rage costs nothing and breaks fear on top. Berserker Stance
        -- only, so it is simply refused in the other two.
        if enabled("war_berserker_rage") then
            if S.berserkerRage:Cast(player) then return end
        end
    end

    -- Battle Shout is worth re-applying mid-fight, but not at the cost of the
    -- reserve -- an Overpower is worth more than a lapsed shout.
    if enabled("war_battle_shout") and enabled("war_battle_shout_combat")
        and canSpend(COST_SHOUT) and buffMissing(S.battleShout) then
        if S.battleShout:Cast(player) then return end
    end

    -- Overpower: cheap, cannot be dodged, and only procs off a dodge. Nothing
    -- here can READ the proc -- the framework has no "usable because of a proc"
    -- signal beyond Usable() -- so this leans on Cast() refusing when it is not
    -- actually castable. It is first among the rage spends because when it IS
    -- up it is the best 5 rage a levelling warrior can spend. BATTLE STANCE.
    if enabled("war_overpower") then
        if S.overpower:Cast(target) then return end
    end

    -- Revenge, same reasoning: reactive, cheap, gated by the client rather than
    -- by us. DEFENSIVE STANCE.
    if enabled("war_revenge") then
        if S.revenge:Cast(target) then return end
    end

    -- Execute consumes ALL remaining rage, so it goes ahead of every other rage
    -- spend once the target is nearly dead: 15 rage spent on Heroic Strike
    -- first is 15 rage of Execute thrown away.
    -- thpOk, not a raw compare: an unreadable health reads 0 percent, which is
    -- inside every execute window there is. Usable() would refuse the cast out
    -- of range anyway, but guessing at a health we were refused is not a gate.
    if enabled("war_execute") and thpOk
        and thp <= number("war_execute_hp", 20) then
        if S.execute:Cast(target) then return end
    end

    -- The level 40 talent strike. Hardest 30 rage in the kit once it exists,
    -- and the one spend that does NOT go through canSpend: like Overpower it is
    -- worth more than whatever the reserve was being held for.
    if enabled("war_big_strike") and rage() >= COST_BIG then
        local big = bigStrike()
        if big and big:Cast(target) then return end
    end

    local adds = addsInMelee()
    local packed = adds >= number("war_aoe_min_adds", 3)
    -- Asked ONCE a tick, for all four area branches below. See aoeSafe.
    local areaOk = aoeSafe()

    -- WHIRLWIND: a real cooldown rather than a dump, so it goes above the
    -- maintenance casts. Level 36 and Berserker Stance only.
    if enabled("war_aoe") and packed and enabled("war_whirlwind") and areaOk
        and canSpend(COST_WHIRLWIND) then
        if S.whirlwind:Cast(target) then return end
    end

    -- REND. Cheap, and it ticks for the rest of a levelling mob's short life --
    -- but only if the mob lives long enough to take the ticks, which is what
    -- the health floor is for.
    if enabled("war_rend") and canSpend(COST_REND)
        and ((not thpOk) or thp > number("war_rend_min_hp", 25))
        and debuffNeeded(S.rend, DOT_REFRESH) then
        if S.rend:Cast(target) then return end
    end

    -- THUNDER CLAP. 20 percent attack speed off everything in front of you on
    -- this build -- double Vanilla's -- which is the best mitigation a warrior
    -- has while levelling, and the guide's reason for ranking it high. Only
    -- when the debuff is actually missing, so about one cast per mob.
    -- NOT beside a mob that is not in the fight: it would be after this.
    if enabled("war_thunder_clap") and (packed or enabled("war_tclap_single"))
        and areaOk and canSpend(COST_TCLAP) and debuffNeeded(S.thunderClap, DOT_REFRESH) then
        if S.thunderClap:Cast(target) then return end
    end

    -- HAMSTRING a runner. A mob fleeing at low health is the classic levelling
    -- disaster -- it aggros the next camp and brings it back. Gated on the
    -- DEBUFF rather than a timer, which is what stops it being re-applied every
    -- tick, and through debuffNeeded with NO refresh window: any rank of
    -- Hamstring already on the mob -- including one somebody else applied --
    -- satisfies it, and an unreadable aura still reads as present.
    --
    -- HONEST LIMIT: `moving` does not say which DIRECTION, so this can also
    -- fire at something walking toward us. The health gate plus the debuff gate
    -- keep that to one wasted cast, not a loop.
    if enabled("war_hamstring") and target.moving and thpOk
        and thp <= number("war_hamstring_hp", 30)
        and canSpend(COST_HAMSTRING) and debuffNeeded(S.hamstring) then
        if S.hamstring:Cast(target) then return end
    end

    -- INTERCEPT: the in-combat gap closer, for the caster kiting us or the
    -- runner we failed to hamstring. Level 30, Berserker Stance, and pointless
    -- inside melee reach.
    --
    -- THE UPPER BOUND IS THE UNREADABLE CASE, not a range check. Unit.distance
    -- answers 999 when the object manager has no entry for the unit -- "cannot
    -- tell" wearing the shape of "very far away" -- and Spell:InRange answers
    -- true on an unreadable range, so without this the rotation would fire the
    -- gap closer while standing in the mob's face.
    local dist = target.distance
    if enabled("war_intercept") and canSpend(COST_INTERCEPT)
        and dist > MELEE_REACH and dist <= GAP_MAX and gapCloserSafe() then
        if S.intercept:Cast(target) then return end
    end

    -- DEMORALIZING SHOUT reduces incoming damage for the whole fight. One cast,
    -- and it is mitigation rather than damage, so it wants a real count. Same
    -- rank-aware presence test as Rend: a stranger's higher rank is the reason
    -- this branch could otherwise re-shout for ever and eat the rage.
    if enabled("war_demo_shout")
        and adds >= number("war_demo_min_adds", 2) and areaOk
        and canSpend(COST_DEMO) and debuffNeeded(S.demoShout) then
        if S.demoShout:Cast(target) then return end
    end

    -- SUNDER ARMOR. More valuable the longer the fight, so it sits below the
    -- burst abilities and above the filler.
    --
    -- The stack cap stops the rotation paying 30 rage for the last two stacks on
    -- a mob that dies first. An UNREADABLE stack count reads 0 (which is the
    -- framework's contract: 0 means both "none" and "cannot tell"), so it
    -- counts as not capped -- an unreadable aura never silently stops sundering.
    --
    -- THE STACKS ARE COUNTED ON THE RANK THAT IS ACTUALLY THERE, not on our own
    -- Id(). Sunder Armor has four ranks and any warrior in the party can be the
    -- one who applied the stack, so counting our own id read 0 stacks against a
    -- mob wearing five -- 15 rage per tick for an armour debuff already capped.
    -- BuffPresent is highest-rank-first and counts an unreadable aura as
    -- present, so present[1] is the aura to ask about.
    if enabled("war_sunder") and canSpend(COST_SUNDER) then
        local present = S.sunderArmor:BuffPresent(target)
        local capped = false
        if present and present[1] then
            capped = target.debuffStacks(present[1])
                >= number("war_sunder_stacks", 5)
        end
        if not capped and S.sunderArmor:Cast(target) then return end
    end

    -- SLAM: a real hit, but it stops the swing timer while it casts, which on a
    -- slow two-hander is a genuine loss. The guide's condition is "just after a
    -- swing", which is what slamHasRoom measures off the combat log.
    if enabled("war_slam") and canSpend(COST_SLAM) and slamHasRoom() then
        if S.slam:Cast(target) then return end
    end

    -- THE RAGE DUMP, and the last thing in the list on purpose: everything
    -- above buys more with the same rage. Heroic Strike is queued onto the next
    -- swing rather than cast, so with SPARE rage it is free damage -- the guide
    -- is blunt that at low level it is overused, because it costs rage and the
    -- swing it replaces generates none. Cleave replaces it on a pack.
    --
    -- !! ALREADY QUEUED MEANS LEAVE IT. Heroic Strike and Cleave are
    -- "next melee swing" abilities: pressing one that is already queued CANCELS it,
    -- and this list runs many times a second, so re-issuing it every tick flickered
    -- the queue on and off and the rage was spent (or not) on whichever state the
    -- swing happened to land in. Spell:Current() is true while it is queued; only a
    -- definite true skips -- nil ("cannot tell") still casts, as before.
    if rage() >= number("war_hs_rage", 45) then
        if enabled("war_aoe") and packed and enabled("war_cleave") and areaOk then
            if S.cleave:Current() == true then return end
            if S.cleave:Cast(target) then return end
        end
        if enabled("war_heroic_strike") then
            if S.heroicStrike:Current() == true then return end
            if S.heroicStrike:Cast(target) then return end
        end
    end
end)

return warrior
