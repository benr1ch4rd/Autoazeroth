-- Rogue Levelling (Classic) -- actor.lua
--
-- Written against AA.Classic (aa/classic/framework.lua) rather than the
-- vendored retail Awful. See MD/classic_beta/client-api.md for why, and for
-- the measurements behind every default in this file.
--
-- === THE LEVELLING PRIORITY =============================================
--
-- Kill the mob before it kills you, and do not sit down afterwards. That means
-- Slice and Dice is worth a finisher early (it is a damage INCREASE over its
-- duration, not a spend), and Eviscerate is what the points are actually for.
--
-- === APIS CONFIRMED BEFORE USE ==========================================
--
-- GetComboPoints and UnitPower are both present as global functions on build
-- 69913 -- checked against the full API capture
-- (MD/classic_beta/captures/api-capture.md), not assumed. The whole rotation
-- is built on them, so assuming would have been the wrong kind of cheap.
-- (Combo points, energy, stealth and the main-hand weapon are now read through
-- the framework's player traits and C.EquippedItem, which wrap those same APIs.)
--
-- === WHAT THIS DELIBERATELY DOES NOT DO =================================
--
--   * No Sap, and the guide does recommend it for dungeons. Sap is CC aimed at
--     a mob you are NOT about to fight, and nothing here knows which mob that
--     is -- it would sap the thing it is about to hit, which is strictly worse
--     than not sapping. That needs a pull plan, not a toggle.
--   * Poisons ARE handled since 2026-11-06 -- see POISONS below. They are items,
--     applied through the framework's item path, not spells.
--   * No Feint and no Kidney Shot. Feint sheds threat and there is no threat
--     model to point it at; Kidney Shot is a third interrupt that spends combo
--     points, and Kick plus Gouge already stop the cast for free.
--   * No ranged pull FROM THIS FILE. Since 2026-10-09 the quest engine opens
--     with Throw / Shoot when rgc_pull_ranged is ticked -- see PULL WITH A
--     RANGED WEAPON below; the pull plan Sap is still waiting for lives there.
--
-- Each is a real gap, not an oversight -- an empty branch is easy to mistake
-- for a bug. The spells stay bound so adding the logic later is a small edit.
--
-- === WHAT ARRIVED 2026-09-27: STEALTH, BACKSTAB, RUPTURE, VANISH, SPRINT ==
--
-- The list above used to open with "no opener" and "no Sprint", both blamed on
-- models this bundle did not have. Re-reading the framework, two of the three
-- models were already there and the third turned out not to be needed:
--
--   * FACING. Unit.facing(other, coneDegrees) already answers "is that unit
--     pointed at me", which is the behind-the-target question Backstab, Ambush
--     and Garrote all ask. It answers nil for "cannot tell" -- so every
--     positional branch here falls through to Sinister Strike on an unknown
--     rather than throwing the global at a cast the server will refuse.
--   * STEALTH STATE. IsStealthed is a plain global on this build (confirmed in
--     MD/classic_beta/captures/api-capture.md), so "am I hidden" is one read
--     rather than a state machine. GetInventoryItemID and GetItemInfoInstant
--     are there too, which is how the dagger test for Backstab and Ambush is
--     measured instead of assumed.
--   * SPRINT needed a flee model to decide WHEN. It does not, for the case that
--     matters while levelling: a mob at low health runs away and takes the kill
--     with it, and "the target is moving and neither of us is in melee reach"
--     identifies that without knowing anything about fleeing.
--
-- And RUPTURE was simply missing: a level-20 finisher, i.e. exactly this
-- bundle's level, absent from spells.lua entirely. It ships OFF, because its
-- damage arrives over eight seconds and a levelling mob dies before collecting
-- it -- but that is now the user's call rather than the bundle's.
--
-- === ONE BUG FIXED IN THE SAME PASS =====================================
--
-- EXPOSE ARMOR'S PRESENCE TEST WAS NARROW. It read target.debuff(S.exposeArmor
-- :Id()) -- the one rank this character casts -- which is the identical defect
-- that made a tester's mage re-cast Arcane Intellect for ever and that Slice
-- and Dice was fixed for earlier today. Expose Armor has FIVE ranks (14, 26,
-- 36, 46, 56), so the first time the rogue trains a new one over a debuff that
-- is still ticking, the old rank is the aura present, the new rank's id is not
-- on the target, the check reads "absent", and a whole finisher's worth of
-- combo points is spent re-applying a debuff that was already up. Both debuffs
-- now go through Spell:BuffRemains, which walks the entire rank chain.
--
-- The same read was also using the SLICE AND DICE refresh slider as its refresh
-- window -- two unrelated timers on one control, so tightening a self-buff
-- silently re-timed a thirty-second debuff. Debuffs have their own slider now.
--
-- === WHAT WAS ADDED WHEN THE GUI LANDED =================================
--
-- Kick, Gouge, Expose Armor and Evasion were all previously in the list above.
-- They came out of it because the framework turned out to answer the questions
-- that were missing, and a gap that has closed should stop being advertised:
--
--   * Kick needed "what is worth kicking". It does NOT -- Unit.interruptible
--     reads the cast's own not-interruptible flag and treats UNREADABLE as
--     yes, so "interrupt what can be interrupted" is answerable without a
--     per-spell list. A levelling rogue wants every cast stopped anyway.
--   * Gouge is the guide's own backup for a Kick on cooldown, and is gated on
--     exactly that so the two cannot both fire.
--   * Evasion needed a "threat model". Health IS the signal -- a long-cooldown
--     defensive fired on a health floor is the standard levelling trigger, and
--     it is now a slider rather than a guess.
--   * Expose Armor needed a reason to compete with Eviscerate, and the guide
--     supplies it: a physical-heavy group. That is a judgement only the user
--     can make, so it stays a toggle -- but it now ships ON, because a
--     levelling rogue IS the physical-heavy group, and its time-to-die bar
--     already keeps it off anything that dies too fast to repay the points.
--
-- === WHAT ARRIVED 2026-10-15: GOUGE, STEP BEHIND, BACKSTAB ==============
--
-- Solo, with the mob facing us: Gouge it, walk round its back, Backstab
-- (rgc_gouge_behind, ON). The walk is the quest engine's to make, so the
-- bundle ASKS for the spot (AA.PullControl:RequestMeleeSpot). See the section
-- of that name below the interrupts. The interrupt Gouge (rgc_gouge) is
-- untouched and still ships OFF.
--
-- === HARD DEPENDENCY ON A FRAMEWORK CHANGE FROM THE SAME SESSION =========
--
-- Spell:BuffPresent, Spell:BuffMissing and Spell:BuffRemains are NOT in HEAD:
-- `git show HEAD:aa/classic/framework.lua | grep -c BuffRemains` answers 0. All
-- three were added to aa/classic/framework.lua on 2026-09-27, as the tree-wide
-- fix for the narrow single-rank aura check described above, and sliceNeeded and
-- debuffNeeded below are the ONLY aura reads this bundle has -- so Slice and
-- Dice, Expose Armor and Rupture all depend on that framework change.
--
-- THE TWO CHANGES HAVE TO TRAVEL TOGETHER. Stage this bundle without
-- aa/classic/framework.lua and Spell:BuffRemains is a nil method: both helpers
-- throw on the first tick and those three branches go with them. There is
-- nothing else in the bundle that points at the coupling, which is why it is
-- said here.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Rogue levelling cannot load: AA.Classic is unavailable, and this bundle "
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
        AA.Log:Error("Rotation", "Rogue levelling (aa-classic) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

-- A Vanish is the last-ditch escape (see "VANISH IS THE ROGUE'S ICE BLOCK" in
-- the priority list): the moment it goes out, ask the bot to leave the fight
-- (C.Flee, aa/systems/fleeing.lua) so the hold-and-open logic below does not
-- turn straight round and re-pull what we just vanished from.
if S.vanish and S.vanish.ThenFlee then S.vanish:ThenFlee("vanished") end

local player, target = C.player, C.target

-- Spec is a STUB on Classic: 1.60 has no specialisations. The framework wants
-- a number; this means "the only Rogue actor", not a real spec.
local CLASSIC_SPEC = 5

local rogue = C.Actor:New({ spec = CLASSIC_SPEC, class = "rogue" })

-- === TUNING ============================================================
--
-- Every value below is a CONTROL in gui.lua; the numbers here are only the
-- fallbacks for when the settings table has not been built yet (gui.lua runs
-- between spells.lua and actor.lua, but a bundle can be loaded without it).
--
-- READ AT CALL TIME, NEVER AT FILE SCOPE. A file-scope read would capture the
-- default forever and the user's control would then silently do nothing --
-- the defect the Warlock bundle's actor warns about at the same spot.
local function setting(key, fallback)
    local value = ns.settings and ns.settings[key]
    if value == nil then return fallback end
    return value
end
local function number(key, fallback)
    return tonumber(setting(key, fallback)) or fallback
end
-- A toggle is TRUE unless the user actually unticked it. `setting` already
-- distinguishes "absent" from "false", so an unbuilt settings table leaves the
-- rotation behaving exactly as it did before the GUI existed.
local function enabled(key)
    return setting(key, true) and true or false
end
-- ...and its opposite, for the one control that ships OFF (Gouge). Same
-- reasoning in reverse: absent must mean the shipped default, not true.
-- KEEP THIS IN STEP WITH gui.lua. The default lives in two places -- the
-- declaration the panel paints and the fallback the rotation reads when no
-- settings table was ever built -- and a rotation that behaves differently
-- from the box the user is looking at is the worst of both.
local function enabledOff(key)
    return setting(key, false) and true or false
end
-- Dropdowns. A STRING, and anything that is not one falls back to the shipped
-- default rather than to nil: a corrupted saved variable must not make the
-- builder or the opener vanish, it must make them behave as they do on a fresh
-- install. Same first-parameter name as the other readers so the bijection gate
-- resolves its call sites.
local function choice(key, fallback)
    local value = setting(key, fallback)
    if type(value) ~= "string" then return fallback end
    return value
end

-- === PULL WITH A RANGED WEAPON =========================================
--
-- Owner, 2026-10-09: "can we add a 'pull with ranged' toggle ... this would use
-- ranged spells / attacks to pull mobs (specially when we pick one mob out of a
-- pack and pull back to kill it)" -- and, the same day: "ranged pull for mele
-- (such as warrior) should be in the rotation settings!!!! not combat".
--
-- This is the "pull plan" the header above says Throw was waiting for, and it
-- is NOT in this file: opening a pull is a walk as much as a cast -- stop at
-- range, shoot once, and in a pack drag the mob out -- so the quest engine
-- does it (aa/systems/quest_engine.lua, _rangedPull) with this rotation held,
-- and AA.PullControl picks the shot (Shoot Bow / Gun / Crossbow, Throw) from
-- what is in the ranged slot. This bundle's part is the SWITCH: it hands
-- PullControl a reader for rgc_pull_ranged.
--
-- A READER, NOT A VALUE: the no-pull supervisor stops this actor ticking
-- between fights, which is exactly when the engine asks. Handed over at file
-- scope when PullControl is already on the engine table, and again from the
-- tick -- it is put there a moment after the engine loads. An engine too old
-- to know RotationPullRanged is simply not told.
--
-- === ONE OPENER, NEVER TWO: STEALTH OR THE RANGED PULL ===================
--
-- Owner, 2026-10-09, of the warrior: "if charge is enabled for pulling then
-- throw must be disabled, if throw is enabled, charge is disabled... force
-- that....", and then: "push to testers THEN do it for rogue". The warrior's
-- reconciler is openerPair() in its own actor; this is the same shape.
--
-- The rogue has no Charge. Its competing opener is the STEALTH one, and the box
-- that makes it happen on a pull is "Stealth before a pull" (rgc_stealth, ON by
-- default): without it this rotation never enters Stealth, and the opener
-- dropdown has nothing to open from. The two cannot both happen -- the shot
-- ends Stealth, from 27 yards, and a rogue that stealthed for it paid the
-- movement penalty for nothing. So the pair is reconciled HERE, every time
-- either of them is read -- by the tick, and by the reader the engine calls
-- between fights when this actor is not ticking at all.
--
-- THE RULE, when both read on:
--   * the one turned on MOST RECENTLY wins and the other is switched off. We
--     know which that is from the pair as we last left it: ranged was on and
--     Stealth was not -> Stealth is the new one.
--   * NO HISTORY (first look at this table -- an old profile -- or both came on
--     between two looks) -> RANGED wins. Stealth is on by DEFAULT, so a user
--     who has just ticked ranged for the first time is exactly this case;
--     ranged is only ever on because somebody chose it.
-- Unticking the winner later does NOT tick the loser again: nothing here ever
-- switches a box ON.
--
-- THREE LAYERS, each good without the others:
--   1. the LIVE table is corrected, so every later read agrees, and the
--      settings page unticks the box itself a moment later (it compares every
--      checkbox it has drawn with the stored value, a few times a second);
--   2. gui.lua's ns.saveSetting puts it on disk (AA.UI:Persist -- the same road
--      the panel's own clicks take), so it survives a reload;
--   3. the ANSWER returned here is exclusive whatever became of 1 and 2. A
--      table that refuses the write still reads both-on next time; that is
--      recognised (we left it both-on ourselves) and the last verdict HOLDS,
--      rather than flip-flopping the winner on every look.
--
-- ONLY THE PULL. The opener DROPDOWN is not part of the pair and is never
-- written: it also decides what breaks the hold after a Vanish, which is not a
-- pull. Pick Pocket, the stealth range and the hold are untouched too -- but
-- with the ranged pull on nothing ENTERS Stealth, so there are no pockets to
-- pick on the way in either. A rogue that is ALREADY hidden (a Vanish, or the
-- player's own key) is not un-hidden by this, and still opens from stealth if
-- it is in reach first.
local pullPair = { tbl = nil, rawStealth = false, rawRanged = false, stealth = true, ranged = false }

-- The two boxes as the store has them. The ONLY place either is read.
local function pullBoxes()
    return enabled("rgc_stealth"), enabledOff("rgc_pull_ranged")
end

-- Switch one of the two off: live table, then disk. Neither may throw into the
-- tick or into the engine's reader -- a failed write costs the write, and
-- layer 3 above still holds.
local function switchPullOff(name, because)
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

-- -> stealthOpener, rangedPull. Never both true.
local function openerPair()
    local live = ns.settings
    local stealth, ranged = pullBoxes()
    local same = pullPair.tbl ~= nil and pullPair.tbl == live
    if stealth and ranged then
        local keepStealth
        if same and pullPair.rawStealth and pullPair.rawRanged then
            -- We left this table both-on: it refused the write. Hold the verdict.
            keepStealth = pullPair.stealth
        else
            keepStealth = (same and pullPair.rawRanged and not pullPair.rawStealth) and true or false
            if keepStealth then
                switchPullOff("rgc_pull_ranged", "Stealth before a pull was turned on")
            else
                switchPullOff("rgc_stealth", "the ranged pull is on")
            end
        end
        -- What the store says NOW -- both-on again means the write was refused.
        pullPair.rawStealth, pullPair.rawRanged = pullBoxes()
        if keepStealth then ranged = false else stealth = false end
    else
        pullPair.rawStealth, pullPair.rawRanged = stealth, ranged
    end
    pullPair.tbl, pullPair.stealth, pullPair.ranged = live, stealth, ranged
    return stealth, ranged
end

local function pullRangedOn()
    local _, ranged = openerPair()
    -- NEVER SHOOT OUT OF STEALTH. The pair stops the rotation ENTERING Stealth
    -- for a pull, but a rogue can be hidden anyway (after a Vanish, or by the
    -- player's own key): a shot from there throws the Stealth away from 27
    -- yards. While we are definitely stealthed the answer is no, and the
    -- rotation's own from-stealth opener has the pull. Only a plain true
    -- counts; an unreadable stealth state leaves the box's answer alone.
    if ranged then
        local okS, hidden = pcall(function() return player.stealthed end)
        if okS and hidden == true then return false end
    end
    return ranged
end
-- An old profile with both ticked is put right as the bundle loads, before the
-- engine is ever handed the reader.
openerPair()
local function publishPullRanged()
    local PC = AA.PullControl or (AA.Engine and AA.Engine.PullControl)
    if PC and PC.RotationPullRanged then
        pcall(PC.RotationPullRanged, PC, "ROGUE", pullRangedOn)
    end
end
publishPullRanged()

-- Finisher thresholds. 5 points is optimal for Eviscerate in a vacuum, but
-- levelling is not a vacuum: a mob dies in three or four globals, and waiting
-- for the fifth point on something already at 20% wastes the whole builder.
-- These ship LOW for that reason (owner's measured levelling profile,
-- 2026-09-25) and the bar drops again when the target is nearly dead.
local function finishCp()       return number("rgc_finish_cp", 5) end
local function finishCpLow()    return number("rgc_finish_cp_low", 1) end
local function lowTtd()         return number("rgc_low_ttd", 4) end

-- Slice and Dice is only worth a finisher on something that will live long
-- enough to benefit from the attack-speed window.
local function sndMinCp()       return number("rgc_snd_min_cp", 1) end
local function sndMinTtd()      return number("rgc_snd_min_ttd", 5) end
local function sndRefresh()     return number("rgc_snd_refresh", 2) end

-- Expose Armor is also a finisher, so its time-to-die bar is deliberately
-- higher than Slice and Dice's -- see the gui tooltip.
--
-- AND IT HAS ITS OWN COMBO-POINT BAR, higher than Eviscerate's. The armour
-- reduction scales with points and then lasts thirty seconds, so the points are
-- amortised across the fight; Eviscerate's damage is all in the moment, so a
-- cheap Eviscerate is still an Eviscerate while a cheap Expose is nearly
-- nothing.
local function exposeMinTtd()   return number("rgc_expose_min_ttd", 15) end
local function exposeCp()       return number("rgc_expose_cp", 3) end

-- Rupture: the same shape as Expose Armor, with the bars turned up again. Its
-- damage AND its duration both scale with combo points, and all of it arrives
-- over time, so it is the one finisher where waiting genuinely pays and the one
-- that is worthless on a mob that dies first.
local function ruptureCp()      return number("rgc_rupture_cp", 4) end
local function ruptureMinTtd()  return number("rgc_rupture_min_ttd", 20) end

-- ONE WINDOW FOR BOTH DEBUFFS, and not the Slice and Dice window. Expose Armor
-- used to refresh on sndRefresh(), which meant the self-buff slider quietly
-- re-timed a thirty-second debuff as well -- a control doing something the user
-- did not ask of it.
local function debuffRefresh()  return number("rgc_debuff_refresh", 2) end

-- How far round the back counts as behind. Degrees of the TARGET's front arc:
-- 180 is its front half, which is the arc the client itself enforces for the
-- positional attacks. Shared by Backstab, Ambush and Garrote because the server
-- requirement behind all three is the same one.
local function behindCone()     return number("rgc_behind_cone", 180) end

-- Stealth only within this distance of the selected enemy. Stealth costs
-- movement speed, so keeping it up across a levelling route is a real cost.
local function stealthRange()   return number("rgc_stealth_range", 30) end

-- Health floor for Vanish, well under Evasion's -- see the gui tooltip and the
-- ordering note in Init.
local function vanishHp()       return number("rgc_vanish_hp", 12) end

-- Health floor for OPENING A PULL FROM STEALTH, which is a different question
-- from either defensive and needs its own number.
--
-- REPORTED 2026-09-27: Vanish was undone on the very next tick. Vanish drops you
-- OUT of combat, so the tick after it lands player.combat is false and control
-- goes to the out-of-combat branch in Init -- still stealthed, same mob still
-- selected, still alive and hostile. That branch opened on it immediately, at
-- whatever health had just triggered the Vanish (12% by default), so the panic
-- button was a re-pull.
--
-- A SEPARATE SLIDER RATHER THAN REUSING THE EVASION BAR, because overloading one
-- control with a second unrelated job is the exact defect the debuff-refresh
-- slider below was split out to fix. It ships AT the Evasion floor so the two
-- agree out of the box: below the health where we would be defending, we do not
-- start a new fight. 0 disables the gate.
local function reengageHp()     return number("rgc_reengage_hp", 35) end

-- Do not spend to empty: the next finisher would then be delayed by a full
-- regen tick, which at low level is most of a global. 30 rather than 45
-- because a levelling rogue is energy-capped far more often than starved.
local function builderEnergy()  return number("rgc_builder_energy", 30) end

-- Interrupt at this much cast remaining, and the health floor for Evasion.
local function kickAt()         return number("rgc_kick_at", 0.4) end
local function evasionHp()      return number("rgc_evasion_hp", 35) end

-- Enum.PowerType.Energy. The index is passed explicitly rather than relying on
-- UnitPower's default, so the read cannot quietly return a different resource.
local ENERGY = 3

-- The combo-point ceiling, used as the builder's cap when no finisher is asking
-- for points at all. Five on every classic build; it is a named constant rather
-- than a literal so the one place it is assumed is findable.
local MAX_COMBO_POINTS = 5

-- === UNREADABLE MUST NOT STOP THE ROTATION =============================
--
-- Energy returns nil when the read cannot be laundered, and nil is treated as
-- "enough" rather than zero. Returning 0 would look like a permanently starved
-- rogue and stop the builder forever; letting the cast proceed costs at worst
-- one refused cast, which C_Spell.IsSpellUsable catches anyway.
local shankSaidAt = nil   -- GetTime of the last "Shank not cast" line; it speaks every 30 s at most
local shankPinAt = nil    -- GetTime of the last re-pin of Shank's rank
local SHANK_RANKS = { 1329283, 1329549 }   -- rank 1, rank 2

-- SHANK HAS RANKS (owner, 2026-11-11: a tester's level 44 rogue "has level 2 shank now") and
-- no rank chain in the data, so the one id in spells.lua is rank 1 -- which the spellbook drops
-- once rank 2 is learned: Known() goes false and the branch never fires. Asking the client for
-- the spell BY NAME answers with the rank this character has; pin that id (the framework's
-- `_fixedId` seam, as the paladin bundle does). Nothing readable leaves the pin where it was.
local function pinShankRank()
    local t = GetTime and GetTime() or 0
    if shankPinAt and t - shankPinAt < 5 then return end
    shankPinAt = t
    local spell = ns.spells and ns.spells.shank
    if not spell then return end
    local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
    local id
    -- The ranks the owner read off the spellbook (2026-11-11), highest first.
    for i = #SHANK_RANKS, 1, -1 do
        if CS and CS.Known and CS:Known(SHANK_RANKS[i]) then id = SHANK_RANKS[i]; break end
    end
    -- A rank not listed here yet: the client's own answer for the name.
    if not id then
        pcall(function()
            local info = C_Spell and C_Spell.GetSpellInfo and C_Spell.GetSpellInfo("Shank")
            id = info and (AA.UnwrapNum and AA.UnwrapNum(info.spellID) or info.spellID)
        end)
        if type(id) ~= "number" or id <= 0 or (CS and CS.Known and not CS:Known(id)) then return end
    end
    if id == spell._fixedId then return end
    if AA.Log and AA.Log.Info then
        pcall(AA.Log.Info, AA.Log, "Rotation", "Shank: using rank id %s (was %s)", tostring(id), tostring(spell._fixedId))
    end
    spell._fixedId = id
end
local function energy()
    local e = player.powerOf(ENERGY)         -- the framework's read, by bar type
    if type(e) ~= "number" then return nil end
    return e
end

-- Combo points, defaulting to 0 when unreadable.
--
-- THE OPPOSITE DEFAULT TO ENERGY, on purpose. An unknown that reads high would
-- fire finishers with no points behind them -- a wasted global every tick. An
-- unknown that reads low just keeps building, which still does damage. Building
-- is the safe wrong answer here; finishing is not.
local function comboPoints()
    local cp = player.comboPoints            -- the framework's read
    if type(cp) ~= "number" then return 0 end
    return cp
end

-- === "CANNOT TELL" MUST NEVER MEAN "NOT THERE" =========================
--
-- The framework gives two accessors with deliberately different failure modes:
--
--   unit.buff(id)        -> TRUE when the read is unknown
--   unit.buffRemains(id) -> 0    when the read is unknown
--
-- So presence is asked with the SAFE one and the timer consulted only once
-- presence is established. Reading the timer first turns "unknown" into 0 into
-- "missing" into a re-cast every tick -- the bug that made the Warlock bundle
-- spam Immolate and starve everything below it.
local UNKNOWN_DURATION = 900

-- ACROSS THE WHOLE RANK CHAIN, not just the rank we would cast.
--
-- This read `player.buff(S.slice:Id())` -- the ONE rank this character casts.
-- Reported 2026-09-27 on the mage bundle and the same shape here: rank up to
-- Slice and Dice 2 while rank 1 is still ticking and the new id is not the aura
-- present, so it reads as absent and gets re-applied for a whole finisher's worth
-- of combo points. Spell:BuffRemains finds whichever rank is actually up and
-- answers its remaining time, so both the presence check and the refresh timer
-- read the same aura.
local function sliceNeeded()
    if not S.slice:Id() then return false end   -- level 10 spell; may not exist yet

    local left = S.slice:BuffRemains(player)
    if left == nil then return true end         -- no rank present: confirmed absent
    if left <= 0 then return false end          -- present but unreadable
    if left >= UNKNOWN_DURATION then return false end
    return left < sndRefresh()
end

-- ONE RANK-AWARE TEST FOR BOTH DEBUFFS, on the TARGET.
--
-- This replaced a per-spell copy that read target.debuff(spell:Id()) -- the ONE
-- rank this character casts. Expose Armor has five ranks and Rupture six, so the
-- first pull after training a new rank over a debuff that is still ticking read
-- the old aura as absent and spent a whole finisher's worth of combo points
-- re-applying something already up. Exactly the mage's Arcane Intellect bug, and
-- exactly what Slice and Dice was fixed for earlier today.
--
-- Spell:BuffRemains walks the whole chain and answers about whichever rank is
-- actually present, so the presence test and the refresh timer read the same
-- aura. The three-way answer it gives is what the branches below need:
--
--   nil   every rank positively confirmed absent -> apply it
--   0     up, but the duration cannot be read    -> leave it alone
--   > 0   seconds remaining                      -> refresh inside the window
local function debuffNeeded(spell, window)
    if not spell:Id() then return false end     -- not trained yet

    local left = spell:BuffRemains(target)
    if left == nil then return true end
    if left <= 0 then return false end
    if left >= UNKNOWN_DURATION then return false end
    return left < window
end

-- A time-to-die that cannot be read counts as LONG ENOUGH, everywhere it is
-- used for a "will this live long enough to be worth it" gate. The house rule
-- that an unreadable value must not become a definite negative: an unknown
-- here would silently disable Slice and Dice and Expose Armor outright.
local function livesAtLeast(secs)
    local ttd = target.ttd
    if type(ttd) ~= "number" then return true end
    return ttd > secs
end

-- === POSITION AND WEAPON ================================================
--
-- Three of the rogue's best buttons -- Backstab, Ambush, Garrote -- are refused
-- by the server unless you are behind the target, and two of them also want a
-- dagger. Both questions are READ here rather than assumed, and both answer nil
-- for "cannot tell".
--
-- A NIL FALLS THROUGH TO SINISTER STRIKE, never to "try it anyway". That is the
-- one place in this bundle where an unknown becomes a definite no, and it is the
-- right way round for a specific reason: the alternative is not a missed buff,
-- it is a global thrown at a cast the server refuses, every single tick, for as
-- long as the read stays broken. Sinister Strike needs no position and no
-- particular weapon, so falling back to it costs a little damage and nothing
-- else -- which is also the guide's own recommended levelling build anyway.

-- Behind = the target is NOT pointed at us. Unit.facing's angle argument is the
-- FULL cone, so 180 means "within 90 degrees either side", the arc the client
-- enforces. nil means a position or a rotation could not be read.
local function behindTarget()
    local faces = target.facing(player, behindCone())
    if faces == nil then return nil end
    return not faces
end

-- INVENTORY_SLOT main hand.
--
-- THE ITEM LOOKUP IS A NAMESPACE CALL, NOT A GLOBAL, and that distinction was
-- caught by tools/check_undefined_globals.py rather than guessed at. In the
-- capture (MD/classic_beta/captures/api-capture.md) GetInventoryItemID IS a
-- plain global -- it is in the top-level column list -- but GetItemInfoInstant
-- is NOT: the global list jumps straight from GetItemCount to
-- GetItemInfoFromHyperlink, and the only GetItemInfoInstant on this build lives
-- inside the C_Item namespace. Calling the bare global would have made this
-- function answer "cannot tell" for ever, which fails soft -- Backstab and
-- Ambush would simply never have fired in Auto and nothing would have said why.
local MAINHAND_SLOT = 16
-- Item classID 2 is Weapon, subclassID 15 is Dagger. NUMBERS, not the localised
-- itemSubType string GetItemInfoInstant also returns -- comparing that against
-- "Dagger" would answer false on every non-English client and silently cost
-- those users Backstab and Ambush for ever.
local WEAPON_CLASS, DAGGER_SUBCLASS = 2, 15

local function mainHandIsDagger()
    -- The read is C.EquippedItem(C.SLOT.MAINHAND) (framework), which does the
    -- C_Item.GetItemInfoInstant lookup described above and launders both
    -- numbers. readable, itemId, classId, subclassId.
    local readable, id, cls, sub = C.EquippedItem(C.SLOT.MAINHAND)
    if not readable then return nil end         -- unreadable
    if not id then return nil end               -- empty hand
    if type(cls) ~= "number" or type(sub) ~= "number" then return nil end
    return cls == WEAPON_CLASS and sub == DAGGER_SUBCLASS
end

-- Are we hidden? true / false / nil, and nil matters more here than anywhere
-- else in the file: casting Stealth while stealthed TOGGLES IT OFF, so an
-- unknown that we treat as "not hidden" does not merely waste a global, it
-- undoes the exact thing the branch was trying to achieve. Unknown means leave
-- it alone.
local function stealthed()
    -- The read is player.stealthed (framework): true / false / nil, passed
    -- straight through.
    return player.stealthed
end

-- === STEALTH, PICK POCKET AND THE OPENER ================================

-- MAY WE START A FIGHT AT THIS HEALTH? Takes player.hp (a PERCENTAGE) and
-- answers the out-of-combat opener's one missing gate.
--
-- AN UNREADABLE HEALTH SAYS YES, which is the OPPOSITE default from the two
-- defensives in Init, and the asymmetry is the point. Unit.hp launders a bar it
-- cannot read to 0, not nil, so "hp is 0" and "hp is unreadable" are the same
-- answer here -- and a defensive that fires on that wastes a long cooldown,
-- while an opener that refuses on it would switch the whole Stealth tab off for
-- as long as the read stayed broken, silently. The cost of being wrong is one
-- pull, so this one fails open.
--
-- A FLOOR OF 0 MEANS NO GATE, matching every other health slider in the bundle:
-- the user set it to zero to turn the behaviour off, not to mean "always".
local function reengageOk(hp)
    local floor = reengageHp()
    if floor <= 0 then return true end
    if type(hp) ~= "number" or hp <= 0 then return true end
    return hp >= floor
end

-- Enter Stealth out of combat, but only with a mob close enough to be worth it.
--
-- AN UNREADABLE DISTANCE DOES NOT STEALTH, which is the opposite default from
-- most of this file and is deliberate. Stealth costs movement speed, so "cannot
-- tell" resolving to yes means a bot crossing a zone at seventy per cent speed
-- with nothing on screen to explain why. Unit.distance answers 999 for "no
-- object manager entry", which is above this slider's ceiling, so that case
-- falls out of the comparison without a special branch.
--
-- AND NOT WITHOUT A PAYOFF. `payoff` is stealthPayoff(opener) below, computed by
-- the caller because it needs openerPossible, which is declared further down.
-- Reported 2026-09-27: at this bundle's own nominal level 20 with the shipped
-- defaults (stealth on, opener auto) Garrote and Ambush both need to be behind
-- the mob and Cheap Shot is not trained until 26, so a rogue approaching from
-- the front had NO opener that could exist -- and stealthed anyway at 30 yards,
-- paying the movement penalty on every approach for a branch that could only
-- return doing nothing. Stealth we cannot cash in is pure cost.
--
-- AND NOT INTO A SHOT. The box is asked through openerPair -- "Stealth before a
-- pull" AFTER the one-opener rule -- so it is false whenever the ranged pull is
-- the opener, whatever the box itself says (see ONE OPENER, NEVER TWO).
--
-- AND NOT BELOW THE RE-ENGAGE FLOOR. The out-of-combat branch refuses to OPEN from
-- stealth under rgc_reengage_hp, so entering Stealth there only bought a
-- seventy-per-cent-speed rogue that then held still with nothing to do. `hp` is the
-- fourth argument; omitted (nil) means no health gate, as before.
-- AND NOT WHILE GRINDING HIDES FROM A PVP-FLAGGED ENEMY PLAYER (Settings > Combat, off
-- by default; aa/systems/flagged_response.lua). It casts the Stealth itself; a second
-- cast in the same moment, before the aura shows, would toggle it straight off.
local function flaggedHold()
    local held = false
    pcall(function()
        local FR = AA and AA.FlaggedResponse
        held = (FR and FR.HoldsStealth and FR:HoldsStealth() == true) and true or false
    end)
    return held
end

local function stealthWanted(hidden, haveFoe, payoff, hp)
    if flaggedHold() then return false end
    local stealthOpener = openerPair()
    if not stealthOpener then return false end
    if hp ~= nil and not reengageOk(hp) then return false end
    if hidden ~= false then return false end    -- hidden already, or cannot tell
    if not haveFoe then return false end
    if not payoff then return false end
    local d = target.distance
    if type(d) ~= "number" then return false end
    return d <= stealthRange()
end

-- Pick Pocket: ONE ATTEMPT PER MOB, remembered by GUID.
--
-- Only Humanoids have pockets, and the obvious gate -- UnitCreatureType ==
-- "Humanoid" -- cannot be written safely: that API answers a LOCALISED string,
-- so the test would fail on every non-English client and the feature would be
-- dead there with nothing to show why. Attempting once and remembering instead
-- is locale-proof: a boar costs one refused cast and is then never asked again.
--
-- MARKED ONLY WHEN THE CAST ACTUALLY WENT OUT. Marking on the attempt would
-- burn the mob's one try while we were still walking into range, because
-- Spell:Cast answers false for out-of-range. The opener below is melee-range
-- too, so a tick where neither fires simply waits, which is correct.
local pocketed, pocketedCount = {}, 0
local POCKET_MEMORY = 200

local function tryPickPocket()
    if not enabledOff("rgc_pickpocket") then return false end
    -- Unit.guid is laundered by the framework, so this is a plain string or nil.
    -- nil means we cannot tell whose pockets these are, and a nil table key
    -- throws, so there is nothing safe to do but skip.
    local guid = target.guid
    if type(guid) ~= "string" then return false end
    if pocketed[guid] then return false end

    if not S.pickPocket:Cast(target) then return false end

    -- Bounded, because a levelling session meets thousands of mobs and an
    -- unbounded table here would be a slow leak. Forgetting everything after
    -- 200 costs at worst one extra attempt on a mob met again much later.
    if pocketedCount >= POCKET_MEMORY then
        pocketed, pocketedCount = {}, 0
    end
    pocketed[guid] = true
    pocketedCount = pocketedCount + 1
    return true
end

-- The opener. ONE per pull, which is why the setting is a dropdown: three
-- checkboxes would mean "whichever branch happened to be tested first".
--
-- An EXPLICIT choice trusts the user about the weapon and only tests position,
-- because that is a thing they can see and we might not; AUTO measures both and
-- takes the first opener it can genuinely land, in damage order.
local function openFromStealth(opener)
    if opener == "none" then return false end

    local behind = behindTarget()

    if opener == "ambush" then
        if behind ~= true then return false end
        return S.ambush:Cast(target) and true or false
    end
    if opener == "garrote" then
        if behind ~= true then return false end
        return S.garrote:Cast(target) and true or false
    end
    if opener == "cheapshot" then
        -- No positional requirement at all, which is the whole point of it.
        return S.cheapShot:Cast(target) and true or false
    end

    -- AUTO. Ambush is the biggest hit but wants a dagger the guide tells
    -- levelling rogues not to carry, so the dagger read decides rather than
    -- hope; Garrote only wants the angle; Cheap Shot wants nothing.
    if behind == true then
        if mainHandIsDagger() == true and S.ambush:Cast(target) then return true end
        if S.garrote:Cast(target) then return true end
    end
    if S.cheapShot:Cast(target) then return true end
    return false
end

-- COULD the configured opener land at all, on what we can read right now?
--
-- This exists for exactly one decision: whether holding stealth after a failed
-- open is safe. A failed open has two completely different causes. Either we are
-- simply not in melee reach yet -- transient, and holding is right, because
-- breaking stealth a moment before the opener would throw it away -- or the
-- opener can never fire here, and holding then means returning every tick,
-- casting nothing, and looking switched off for the rest of the fight.
--
-- THE STALL THIS PREVENTS IS CONCRETE: a level-20 rogue, Auto opener, standing
-- in FRONT of the mob after a Vanish. Ambush and Garrote both need the angle,
-- Cheap Shot is not trained until 26, so nothing can open -- and without this
-- the rotation would hold stealth and stand still until combat dropped.
local function openerPossible(opener)
    if opener == "none" then return false end
    if opener == "cheapshot" then return S.cheapShot:Known() end

    local behind = behindTarget()
    if opener == "ambush" then return behind == true and S.ambush:Known() end
    if opener == "garrote" then return behind == true and S.garrote:Known() end

    -- AUTO. Behind, with either positional opener trained, or Cheap Shot, which
    -- needs no angle. An unreadable angle counts as not behind here for the same
    -- reason openFromStealth skips the positional branches on it.
    if behind == true and (S.ambush:Known() or S.garrote:Known()) then return true end
    return S.cheapShot:Known()
end

-- IS THERE ANYTHING TO SPEND THE STEALTH ON? The gate for ENTERING stealth, as
-- opposed to openerPossible's job of deciding whether to HOLD it.
--
-- PICK POCKET COUNTS ON ITS OWN, and that is not a detail: Pick Pocket REQUIRES
-- stealth and requires no angle, no weapon and no trained opener. Gating stealth
-- on the opener alone would have silently taken the pockets away from every user
-- who set the opener to None or had not trained one -- swapping one dead feature
-- for another.
local function stealthPayoff(opener)
    if enabledOff("rgc_pickpocket") then return true end
    return openerPossible(opener)
end

-- === THE BUILDER ========================================================
--
-- The guide's own rotation line is "Sinister Strike / Backstab (depending on
-- what build you've opted to take)" -- one or the other, per build, which is
-- why this is a dropdown and not two toggles.
local function castBuilder()
    local mode = choice("rgc_builder", "auto")

    if mode == "sinister" then
        return S.sinisterStrike:Cast(target) and true or false
    end

    local behind = behindTarget()

    if mode == "backstab" then
        -- User asserted the weapon; only the angle is tested. Front-on still
        -- falls through rather than wasting the global.
        if behind == true and S.backstab:Cast(target) then return true end
        return S.sinisterStrike:Cast(target) and true or false
    end

    -- AUTO: both measured, either unknown means Sinister Strike.
    if behind == true and mainHandIsDagger() == true
        and S.backstab:Cast(target) then return true end
    return S.sinisterStrike:Cast(target) and true or false
end

-- === SPRINT =============================================================
--
-- A mob that runs at low health takes the kill with it and a rogue has no
-- ranged finisher to stop it. The trigger is "the target is moving, and it is
-- out of melee reach, and so are we, AND it looks like it is fleeing" -- true of
-- a fleeing mob, false of anything we are successfully hitting, and (since
-- 2026-11-08) false of a FRESHLY PULLED mob running at us, which used to burn the
-- five-minute Sprint on the way in.
--
-- "LOOKS LIKE IT IS FLEEING" IS TARGET HEALTH <= SPRINT_FLEE_HP (35%), the
-- health a mob flees at (Classic mobs flee near 15-20%; 35 leaves margin for the
-- time Sprint needs to land). UNREADABLE HEALTH KEEPS THE OLD BEHAVIOUR: a nil is
-- a question, and Unit.hp launders an unreadable max to 0, so this reads
-- hpMax/hpCur itself and treats a max it cannot read as "cannot tell" = allow.
--
-- UNREADABLE RANGE COUNTS AS IN REACH. Unit.meleeRange answers nil when a
-- position could not be read, and its own header says callers must not read
-- that as yes -- but here the safe reading is the other one: a bad position read
-- must not burn a five-minute cooldown on a mob standing in front of us.
local SPRINT_FLEE_HP = 35

local function targetLooksFleeing()
    local mx, cur = target.hpMax, target.hpCur
    if type(mx) ~= "number" or mx <= 0 or type(cur) ~= "number" then return true end
    return (cur / mx) * 100 <= SPRINT_FLEE_HP
end

-- NOT IN A CAMP (2026-11-20, Westfall gnolls, L15): Sprint was spent chasing a Riverpaw
-- Scout at 2%, and 77 s later five gnolls were on us with no Sprint for the retreat
-- (aa/systems/fleeing.lua SPEED_ESCAPES) -- dead at 9% on the way to the road. With any
-- other living hostile within SPRINT_RESERVE_YD the five-minute cooldown is kept for the
-- way out. A list that will not read keeps it too: the safe wrong answer here.
local SPRINT_RESERVE_YD = 30
local function othersNear()
    local list = AA.allEnemies
    if type(list) ~= "table" then return nil end
    local tg = target.guid
    local n = 0
    for i = 1, #list do
        local u = list[i]
        if u ~= nil then
            pcall(function()
                local d = u.distance
                if u.dead ~= true and type(d) == "number" and d <= SPRINT_RESERVE_YD
                    and (tg == nil or u.guid ~= tg) then
                    n = n + 1
                end
            end)
        end
    end
    return n
end

local function sprintChase()
    if not enabled("rgc_sprint") then return false end
    if not player.moving then return false end
    if target.meleeRange ~= false then return false end
    if not target.moving then return false end
    if not targetLooksFleeing() then return false end
    local others = othersNear()
    if others == nil or others > 0 then return false end
    return S.sprint:Cast(player) and true or false
end

-- === INTERRUPTS =========================================================
--
-- Kick first, Gouge only as its backup -- the guide's own "rotate between Kick
-- and Gouge", and the gate is literally "Kick cannot fire right now" so the
-- two can never both go out at the same cast.
--
-- GOUGE IS NOT A FREE INTERRUPT and is default-OFF for that reason: it
-- incapacitates, breaks on damage, and stops your own attacks for the moment
-- it is up. That is a good trade in a dungeon and a bad one solo.
local function interrupt()
    -- C.ShouldInterrupt: casting OR channelling (target.castRemains alone is
    -- nil during a channel, so channels were never kicked), not known to be
    -- un-interruptible (an unreadable flag counts as interruptible,
    -- deliberately: spending a Kick we did not need beats never kicking), and
    -- a cast has at most kickAt() seconds left -- not yet means let the cast
    -- run down. A channel, or a cast of unknown length, is not held back.
    if not C.ShouldInterrupt(target, { at = kickAt() }) then return false end

    if enabled("rgc_kick") and S.kick:Cast(target) then return true end
    if enabledOff("rgc_gouge") and S.gouge:Cast(target) then return true end
    return false
end

-- === GOUGE, STEP BEHIND, BACKSTAB =======================================
--
-- Owner, 2026-10-15: "Backstab all ranks... can only be used when we are
-- BEHIND the mob ... so 2 ways we can do this. 1) someone else is tanking the
-- mob and facing someone else so we can backstab, or 2) we gouge to stun the
-- target, move behind then backstab."
--
-- WAY 1 NEEDS NOTHING NEW. castBuilder reads behindTarget() every tick, so a
-- mob turned to somebody else is Backstabbed (Auto + a dagger) the tick it is.
--
-- WAY 2 IS THE PLAY BELOW, for a rogue fighting alone with the mob's face on
-- it. Gouge (Classic: "incapacitating the opponent for 4 sec, and turns off
-- your attack ... Target must be facing you. Any damage caused will revive the
-- target") -> walk to a point GB_BEHIND_YD behind the target -> turn round to
-- it -> Backstab. Backstab's own swing restarts the auto attack.
--
-- STARTS ONLY WHEN EVERY ONE OF THESE IS A PLAIN YES (gougeBehindMayStart):
-- rgc_gouge_behind on; the builder wants a point and is not "Sinister Strike
-- always"; Backstab and Gouge trained; a dagger in the main hand (or the
-- "Backstab always" builder, which trusts the user about it); the target faces
-- us (behindTarget() false -- nil is "cannot tell", and starts nothing); in
-- melee of it (target.meleeRange true); the target's target is us; exactly one
-- thing attacking us (AA.Threat); the target not already Gouged; no Rupture or
-- Garrote of ours on it and no damage-over-time the combat log has seen
-- ticking (any of them would revive it at once); energy at
-- rgc_gouge_behind_energy (95: Gouge 45 + Backstab 60, less the ~10 regenerated
-- during the step); Gouge off cooldown; and a spot behind it that
-- AA.PullControl can call walkable (asked LAST: it costs three traces).
--
-- AND NOT TOO OFTEN (gbMayTry): never on the tick a play ended, never within
-- GB_RESTART_SECS of one, never twice on the same mob, and after GB_FAILS_MAX
-- failed plays in a row not at all for GB_BACKOFF_SECS.
--
-- MOVEMENT IS THE QUEST ENGINE'S, so the walk is ASKED FOR, not done: the
-- engine faces the target and stops every move on every tick of a fight, and
-- AA.PullControl:RequestMeleeSpot is the one road a rotation has to a melee
-- spot for a moment (see aa/systems/pull_control.lua, A ROTATION MAY ASK FOR A
-- MELEE SPOT). The request is re-made every tick and lives GB_SPOT_SECS, so a
-- rotation that stops ticking leaves nothing behind.
--
-- THE WALK IS MADE FACING WHERE WE GO, and only then do we turn round. Steering
-- drives forward only while the character faces within its MOVE_CONE (60 deg)
-- of the walk; asked to look at the target while walking to a point on the far
-- side of it, it stalls as it draws level with the mob. So the spot is asked
-- for with NO face point until we are within GB_ARRIVE_YD of it (or already
-- behind), and WITH the target as face point after that. The turn (up to 180
-- deg at Steering's 240 deg/s) is budgeted: the walk must arrive by
-- GB_STEP_SECS - GB_TURN_SECS, and GB_CONFIRM_SECS + GB_STEP_SECS fits inside
-- the Gouge's GB_GOUGE_SECS. tools/test_gouge_behind_walk.lua drives the REAL
-- Steering module round a mob to prove both halves.
--
-- WHILE IT RUNS NOTHING ELSE IS CAST at the target: the play's tick returns
-- before the interrupt, Sprint, the finishers and the builder, so neither a
-- damage ability nor the interrupt Gouge can wake the mob -- and the interrupt
-- Gouge cannot START the play either (the target then reads Gouged).
--
-- ABORTED, back to the ordinary rotation that same tick, when: a retreat or a
-- drag has the character (Classic.Fleeing), the target changes or dies, a
-- second attacker joins, something is seen ticking on it, it turns more than
-- GB_TURN_RAD, the Gouge does not read landed within GB_CONFIRM_SECS, it reads
-- ended during the step, we are not at its back in time to turn, the step takes
-- longer than GB_STEP_SECS, or the spot is refused. A Gouge whose debuff read
-- is UNKNOWN (no aura tracker) counts as landed once GB_UNKNOWN_SECS have
-- passed since the cast went out -- the cast did go out; the read is the
-- question. AFTER AN ABORT the auto attack is put back on (Gouge switched it
-- off): Classic.StartAttack, which starts it unless it reads plainly on.
local GB_WHO          = "rogue-gouge-behind"
local GB_BEHIND_YD    = 1.75   -- yd behind the target's centre
local GB_SPOT_SECS    = 0.5    -- each request of the spot lives this long
local GB_UNKNOWN_SECS = 0.3    -- cast out, debuff unreadable -> treat as landed
local GB_CONFIRM_SECS = 1.0    -- cast out, debuff still reads absent -> it missed
local GB_STEP_SECS    = 2.5    -- the walk round the back AND the turn, at most
local GB_TURN_SECS    = 0.75   -- the turn back to the target (180 deg at 240/s)
local GB_ARRIVE_YD    = 1.0    -- this close to the spot: stop walking, turn
local GB_GOUGE_SECS   = 4      -- Gouge's incapacitate, every rank
local GB_TURN_RAD     = math.rad(30)
local GB_RESTART_SECS = 1.0    -- no new play this soon after one ended
local GB_FAILS_MAX    = 2      -- failed plays in a row ...
local GB_BACKOFF_SECS = 60     -- ... switch it off for this long
local GB_TRIED_MAX    = 200    -- mobs remembered as tried (then forgotten)

-- The slider's floor is 85 (Gouge 45 + Backstab 60, less one regen tick); a
-- value saved below it by an older panel is read as 85, never lower.
local GB_ENERGY_FLOOR = 85
local function gougeBehindEnergy()
    local v = number("rgc_gouge_behind_energy", 95)
    if v < GB_ENERGY_FLOOR then v = GB_ENERGY_FLOOR end
    return v
end

-- nil = idle, else { phase = "landing" | "step", guid, castAt, stepAt, rot0 }.
local gb = nil
-- The backoff: failed plays in a row, off until, when the last one ended, and
-- the mobs a play was ever started on.
local gbBack = { fails = 0, offUntil = nil, endedAt = nil, tried = {}, triedN = 0 }

-- MAY A PLAY BE TRIED ON THIS MOB NOW? Pure on `bo` (the backoff) and `now`.
local function gbMayTry(bo, guid, now)
    if type(guid) ~= "string" then return false, "the target's guid will not read" end
    if bo.tried[guid] then return false, "already tried on this mob" end
    if bo.offUntil and now < bo.offUntil then return false, "backing off after failed plays" end
    if bo.endedAt and (now - bo.endedAt) < GB_RESTART_SECS then return false, "a play just ended" end
    return true
end

-- A play was started on `guid`. Bounded memory, like Pick Pocket's.
local function gbNoteStart(bo, guid)
    if bo.triedN >= GB_TRIED_MAX then bo.tried, bo.triedN = {}, 0 end
    bo.tried[guid] = true
    bo.triedN = bo.triedN + 1
end

-- A play ended: outcome "ok" (Backstab went out), "fail" (aborted), or
-- anything else (the fight ended under it -- neither).
local function gbNoteEnd(bo, outcome, now)
    bo.endedAt = now
    if outcome == "ok" then
        bo.fails = 0
    elseif outcome == "fail" then
        bo.fails = bo.fails + 1
        if bo.fails >= GB_FAILS_MAX then
            bo.offUntil = now + GB_BACKOFF_SECS
            bo.fails = 0
        end
    end
end

-- MAY THE PLAY START? Pure: `r` is the reads, gathered by the caller. Answers
-- true, or false and the reason. The walkable spot is asked separately, last,
-- because it costs three traces and everything here is free.
local function gougeBehindMayStart(r)
    if not enabled("rgc_gouge_behind") then return false, "switched off" end
    if r.backstabKnown ~= true or r.gougeKnown ~= true then return false, "not trained" end
    if r.dagger ~= true then return false, "no dagger in the main hand" end
    if r.behind ~= false then return false, "not in front of it, or cannot tell" end
    if r.melee ~= true then return false, "not in melee of it, or cannot tell" end
    if r.onUs ~= true then return false, "it is not attacking us" end
    if r.attackers ~= 1 then return false, "not exactly one attacker" end
    if r.gouged ~= false then return false, "already gouged" end
    if r.dot ~= false then return false, "a damage-over-time would wake it" end
    if type(r.energy) ~= "number" or r.energy < gougeBehindEnergy() then
        return false, "not enough energy"
    end
    if type(r.gougeCd) ~= "number" or r.gougeCd > 0 then return false, "Gouge on cooldown" end
    if r.hook ~= true then return false, "no way to ask for the spot" end
    return true
end

-- WHAT NOW, MID-PLAY? Pure. `st` is the play, `r` the reads, `now` the clock.
-- -> "hold" (wait, cast nothing) | "walk" (to the spot, facing the way) |
--    "face" (at the spot: turn to the target) | "backstab" | "abort", and why.
local function gougeBehindNext(st, r, now)
    if r.fleeing == true then return "abort", "a retreat or a drag has the character" end
    if r.guid == nil or r.guid ~= st.guid then return "abort", "the target changed" end
    if r.dead == true then return "abort", "the target died" end
    if type(r.attackers) == "number" and r.attackers > 1 then
        return "abort", "a second attacker joined"
    end
    if r.dotted == true then return "abort", "something is ticking on it" end
    if type(r.rot) == "number" and type(st.rot0) == "number" then
        local d = math.abs(r.rot - st.rot0) % (2 * math.pi)
        if d > math.pi then d = 2 * math.pi - d end
        if d > GB_TURN_RAD then return "abort", "the target turned" end
    end
    if st.phase == "landing" then
        local age = now - (st.castAt or now)
        if r.gouged == true then return "walk", "gouged" end
        if r.gouged == nil and age >= GB_UNKNOWN_SECS then
            return "walk", "gouge cast and the debuff unreadable"
        end
        if age >= GB_CONFIRM_SECS then return "abort", "the gouge did not land" end
        return "hold", "waiting for the gouge to land"
    end
    if r.gouged == false then return "abort", "the gouge ended" end
    local el = now - (st.stepAt or now)
    if el > GB_STEP_SECS then return "abort", "the step took too long" end
    -- In melee: an UNREADABLE range is left to Spell:Cast, which checks it.
    if r.behind == true and r.melee ~= false then return "backstab", "behind it" end
    if type(r.spotDist) == "number" and r.spotDist <= GB_ARRIVE_YD then
        return "face", "at its back, turning to it"
    end
    if el > GB_STEP_SECS - GB_TURN_SECS then
        return "abort", "not at its back in time to turn"
    end
    return "walk", "walking round"
end

-- The point GB_BEHIND_YD behind the target, opposite its facing, at its own
-- height: x, y, z, then the target's own x, y to look at. nil when its facing
-- or position will not read.
local function behindSpot()
    local rot = target.rotation
    if type(rot) ~= "number" then return nil end
    local x, y, z = target.position()
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return nil end
    local a = rot + math.pi
    return x + math.cos(a) * GB_BEHIND_YD, y + math.sin(a) * GB_BEHIND_YD, z, x, y
end

-- Yards from us to (x, y), flat. nil when either side will not read.
local function spotDistance(x, y)
    if type(x) ~= "number" or type(y) ~= "number" then return nil end
    local px, py = player.position()
    if type(px) ~= "number" or type(py) ~= "number" then return nil end
    local dx, dy = x - px, y - py
    return math.sqrt(dx * dx + dy * dy)
end

-- Is a retreat or a pull-back drag running? Classic.Fleeing (the framework's
-- own guard for Cast / Face / StartAttack). nil when there is no such guard to
-- ask. A read that THROWS counts as fleeing -- the same doubt
-- PullControl:SpotForbidden resolves the same way: a step into a fight is not
-- taken on it.
local function fleeingNow()
    if type(C.Fleeing) ~= "function" then return nil end
    local ok, v = pcall(C.Fleeing)
    if not ok then return true end
    return v == true
end

-- AA.PullControl with the melee-spot road, or nil (an engine older than it).
local function spotRoad()
    local PC = AA.PullControl or (AA.Engine and AA.Engine.PullControl)
    if PC and type(PC.RequestMeleeSpot) == "function"
        and type(PC.ReleaseMeleeSpot) == "function"
        and type(PC.CanStandAt) == "function" then
        return PC
    end
    return nil
end

-- Things fighting US, by AA.Threat (on the engine table from its own rescan).
-- nil when it cannot tell.
local function attackersOnUs()
    local T = AA.Threat or (AA.Engine and AA.Engine.Threat)
    if not (T and T.AttackerCount) then return nil end
    local ok, n = pcall(T.AttackerCount, T)
    if not ok or type(n) ~= "number" then return nil end
    return n
end

-- Living enemies fighting us AND within melee reach (Blade Flurry's second
-- victim has to be one of these). AA.Threat's engaged list is the "in combat
-- with us" half; the object manager's surface-to-surface `distance` is the
-- reach half. nil when the list cannot be had -- never 0, so "cannot tell" is
-- not "alone". A unit whose distance will not read is NOT counted: that errs
-- toward not casting a 2-minute cooldown, the safe wrong answer here.
local MELEE_REACH_YD = 5
local function meleeEnemyCount()
    local T = AA.Threat or (AA.Engine and AA.Engine.Threat)
    if not (T and T.GetEngagedUnits) then return nil end
    local okU, list = pcall(T.GetEngagedUnits, T)
    if not okU or type(list) ~= "table" then return nil end
    local n = 0
    for i = 1, #list do
        local obj = list[i]
        if obj ~= nil then
            local okD, dead, d = pcall(function() return obj.dead, obj.distance end)
            if okD and dead ~= true and type(d) == "number" and d <= MELEE_REACH_YD then
                n = n + 1
            end
        end
    end
    return n
end

-- Is the target's target us? true / false / nil.
local function targetOnUs()
    local tt = target.target
    if not tt then return nil end
    local a, b = tt.guid, player.guid
    if type(a) ~= "string" or type(b) ~= "string" then return nil end
    return a == b
end

-- Is our Gouge on the target? true / false, or nil when there is no aura
-- tracker to ask -- the framework would read that as "present", which here
-- must stay a question (GB_UNKNOWN_SECS above).
local function gougeRead()
    local CA = AA.CombatAuras or (AA.Engine and AA.Engine.CombatAuras)
    if not CA then return nil end
    return S.gouge:BuffRemains(target) ~= nil
end

-- A Rupture or Garrote of ours (any rank; an unreadable one counts as up), or
-- a damage-over-time the combat log saw ticking on it. Either wakes a Gouged
-- mob. Deadly Poison ticks are a damage-over-time the combat log sees, so
-- `target.dotted` below covers a poisoned weapon as well as the two bleeds.
local function dotOnTarget()
    if S.rupture:BuffRemains(target) ~= nil then return true end
    if S.garrote:BuffRemains(target) ~= nil then return true end
    if target.dotted == true then return true end
    return false
end

local function gbTrace(fmt, ...)
    if AA.Log and AA.Log.Debug then
        pcall(AA.Log.Debug, AA.Log, "Rotation", fmt, ...)
    end
end

-- End the play (no-op when idle), give the spot back, and book the outcome
-- ("ok", "fail", or anything else for "the fight ended under it"). A FAILED
-- play leaves the auto attack switched off -- Gouge did that -- so it is put
-- back on; Classic.StartAttack starts it unless it reads plainly on.
local function gbEnd(why, outcome)
    if not gb then return end
    gb = nil
    local PC = spotRoad()
    if PC then pcall(PC.ReleaseMeleeSpot, PC, GB_WHO) end
    gbNoteEnd(gbBack, outcome, GetTime())
    if outcome == "fail" and type(C.StartAttack) == "function" then
        pcall(C.StartAttack, target)
    end
    gbTrace("gouge-behind: ended (%s)", tostring(why))
end

-- One tick of a play in progress. true = the tick is the play's (Init returns);
-- false = idle, or just aborted (the ordinary rotation takes this tick).
local function gougeBehindTick()
    if not gb then return false end
    local now = GetTime()
    local x, y, z, tx, ty = behindSpot()
    local r = {
        fleeing = fleeingNow(),
        guid = target.guid, dead = target.dead, attackers = attackersOnUs(),
        dotted = target.dotted, rot = target.rotation, gouged = gougeRead(),
        behind = behindTarget(), melee = target.meleeRange,
        spotDist = spotDistance(x, y),
    }
    local act, why = gougeBehindNext(gb, r, now)
    if act == "abort" then gbEnd(why, "fail") return false end
    if act == "hold" then return true end
    if gb.phase == "landing" then
        gb.phase, gb.stepAt = "step", now
        gbTrace("gouge-behind: %s, walking round", tostring(why))
    end
    local face = (act == "face")
    if act == "backstab" then
        if S.backstab:Cast(target) then
            gbEnd("Backstab went out", "ok")
            return true
        end
        face = true          -- refused (facing, energy): turn to it, try again
    end
    local PC = spotRoad()
    if not (PC and x) then gbEnd("no spot behind it", "fail") return false end
    local fx, fy
    if face then fx, fy = tx, ty end
    local ok, granted = pcall(PC.RequestMeleeSpot, PC, GB_WHO, x, y, z, GB_SPOT_SECS, fx, fy)
    if not (ok and granted) then gbEnd("the spot was refused", "fail") return false end
    return true
end

-- Start the play: every gate, then the spot, then Gouge. true when Gouge went
-- out (the play is now running and this tick is spent).
local function gougeBehindStart()
    if gb then return false end
    if not enabled("rgc_gouge_behind") then return false end
    local mode = choice("rgc_builder", "auto")
    if mode == "sinister" then return false end
    local now = GetTime()
    if not gbMayTry(gbBack, target.guid, now) then return false end
    -- Two cheap reads first: on most ticks of a fight one of them already says
    -- no, and the rest (auras, Threat, the target's target) need not be read.
    local e = energy()
    if type(e) ~= "number" or e < gougeBehindEnergy() then return false end
    if behindTarget() ~= false then return false end
    local r = {
        backstabKnown = S.backstab:Known(), gougeKnown = S.gouge:Known(),
        dagger = (mode == "backstab") or mainHandIsDagger(),
        behind = behindTarget(), melee = target.meleeRange,
        onUs = targetOnUs(), attackers = attackersOnUs(),
        gouged = gougeRead(), dot = dotOnTarget(), energy = e,
        gougeCd = S.gouge:Cooldown(), hook = spotRoad() ~= nil,
    }
    if not gougeBehindMayStart(r) then return false end
    local x, y, z = behindSpot()
    if not x then return false end
    local PC = spotRoad()
    -- A spot PullControl would refuse (a retreat, a drag, a combat hold) must
    -- not cost a Gouge: asked BEFORE the cast, and a throw is a refusal.
    if type(PC.SpotForbidden) == "function" then
        local okF, forbidden = pcall(PC.SpotForbidden, PC)
        if not okF or forbidden then return false end
    end
    local okW, walkable = pcall(PC.CanStandAt, PC, x, y, z)
    if not (okW and walkable == true) then return false end
    local guid = target.guid
    if not S.gouge:Cast(target) then return false end
    gbNoteStart(gbBack, guid)
    gb = { phase = "landing", guid = guid, castAt = now, rot0 = target.rotation }
    gbTrace("gouge-behind: Gouge out at %d energy, waiting for it to land", e)
    return true
end

-- === WHO GETS THE COMBO POINTS ==========================================
--
-- Four finishers, one pool. The ORDERING lives here rather than as a chain of
-- ifs inside Init for one reason: it is pure -- combo count in, a list of
-- permitted finishers out -- so tools/test_classic_rogue.lua can lift this
-- function and the setting readers above it and run the REAL decision against
-- the shipped defaults. The starvation below was found by reading, and is proved
-- fixed by that test rather than argued about in a comment.
--
-- A LIST, NOT A SINGLE CHOICE, because Spell:Cast answers false for out of
-- range, out of energy or on cooldown. Init walks the list and takes the first
-- one that actually goes out, which is exactly the fall-through the if-chain had.
--
-- EVISCERATE YIELDS TO A DUE FINISHER STILL SHORT OF ITS OWN, HIGHER BAR. Traced
-- 2026-09-27 with the shipped defaults (finish_cp 2, expose_cp 3, both ticked):
--
--   cp 0 -> build -> 1; Slice and Dice fires and spends it
--   cp 0 -> build -> 1 -> build -> 2
--   cp 2:  Expose Armor wants 3, skipped. Eviscerate wants 2, FIRES. cp -> 0.
--
-- cp is therefore never observed at 3 and Expose Armor -- which ships ON -- can
-- never cast at all. Eviscerate is last in the list but has the LOWEST bar, and
-- combo points arrive one at a time, so being tested last does not save the
-- others. The builder's cap below already builds to 3; it simply never got a
-- tick at 2. Holding Eviscerate for the one or two globals it takes to reach the
-- higher bar is what gives the tick back.
--
-- THE HOLD IS BOUNDED BY THE BUILDER, WHICH IS A TOGGLE -- so it is gated on the
-- builder being on. It only applies while cp is below the other finisher's bar,
-- and the only thing that raises cp from there is the builder; with rgc_sinister
-- unticked (gui.lua:104) combo points arrive from the opener alone, one or two,
-- and finisherQueue returned an EMPTY LIST every tick for ever -- a stall where
-- before this hold Eviscerate at least spent the points. "Bounded by
-- construction" was therefore not true, and the honest fix is to say what the
-- bound actually is and require it.
--
-- AND IT CAN STILL DELAY A KILL ON AN UNREADABLE TIME-TO-DIE. The earlier claim
-- here was that "on a target that is dying, exposeDue and ruptureDue are already
-- false through their time-to-die gates" -- true only for a READABLE ttd.
-- livesAtLeast answers TRUE for an unreadable one on purpose, and `dying` is
-- false for the same unreadable one, so on such a target exposeDue stays true,
-- finishAt stays at the higher bar, and Eviscerate is held at cp 2 on a mob that
-- may be one hit from death. Both unreadable-value defaults are individually
-- right; it is their combination under this hold that costs the global, and the
-- cost is bounded by one builder cast.
local function finisherQueue(cp, finishAt, sliceDue, exposeDue, ruptureDue)
    local q = {}

    -- SLICE AND DICE FIRST, once, early. It is an uptime increase rather than a
    -- spend -- a rogue with SnD running kills faster than one banking points.
    if sliceDue and cp >= sndMinCp() then q[#q + 1] = "slice" end

    -- EXPOSE ARMOR, ahead of Eviscerate. Both are finishers spending the same
    -- points, so this is a real trade and not a free extra -- which is exactly
    -- why it is a toggle. Once the debuff is up, exposeDue goes false and
    -- Eviscerate takes the points back.
    if exposeDue and cp >= exposeCp() then q[#q + 1] = "expose" end

    -- RUPTURE, the second bleed finisher, OFF by default. Its damage arrives
    -- over eight seconds, so on a mob that dies in four globals it is worse than
    -- Eviscerate -- but on an elite it is the better spend.
    if ruptureDue and cp >= ruptureCp() then q[#q + 1] = "rupture" end

    -- SLICE AND DICE IS HELD FOR TOO, and it was the one bar-holding finisher
    -- left out. builderCap below already raises the cap for sndMinCp(), so the two
    -- disagreed: with rgc_snd_min_cp = 5 and rgc_finish_cp = 2 the cap said 5 while
    -- the queue handed the points to Eviscerate at 2, and the trace was
    -- `build build eviscerate build build eviscerate ...` for ever -- Slice and Dice
    -- never fired, exactly as Expose Armor never fired before this hold existed.
    -- The slider runs to 5 (gui.lua:213), so every value above rgc_finish_cp was
    -- unreachable: a setting that could not change behaviour.
    --
    -- THE WHOLE HOLD NEEDS THE BUILDER. See the header: without it nothing raises
    -- cp to the bar being waited for and an empty queue is a permanent stall.
    local holdOk = enabled("rgc_sinister")

    -- === WITHOUT THE BUILDER THERE IS NO BAR TO WAIT FOR ===============
    --
    -- The hold-offs above are already gated on holdOk for this reason: with
    -- rgc_sinister off nothing raises cp, so waiting is not a one-global pause,
    -- it is a permanent stall. Eviscerate's own threshold had the same problem
    -- and did not have the same guard -- it was simply masked while the
    -- threshold shipped at 2, because the opener alone reaches 2.
    --
    -- Raising the bar to the guide's 5 unmasks it: an opener grants one point,
    -- nothing builds, `cp >= 5` is never true, and the rotation deadlocks
    -- holding a point it will never spend. So when nothing can build, spend
    -- what we have rather than wait for a number that cannot arrive.
    --
    -- This is why the threshold change is TWO edits and not one. The suite
    -- models the builder-off case deliberately (see its simulate loop), and it
    -- caught the deadlock before it shipped.
    local bar = holdOk and finishAt or 1

    if enabled("rgc_eviscerate") and cp >= bar
        and not (holdOk and sliceDue and cp < sndMinCp())
        and not (holdOk and exposeDue and cp < exposeCp())
        and not (holdOk and ruptureDue and cp < ruptureCp()) then
        q[#q + 1] = "eviscerate"
    end

    return q
end

-- THE BUILDER'S CAP: the highest bar any DUE finisher is waiting for, not
-- Eviscerate's alone. This used to be `cp < finishAt`, which was correct while
-- one slider governed every finisher and became a trap the moment Expose Armor
-- and Rupture got their own -- with Eviscerate at 2 and Expose Armor at 3 the
-- builder stopped at 2 and Expose Armor sat permanently one point short of a
-- threshold nothing was ever going to build to.
--
-- NOTHING DUE AT ALL means keep building to the ceiling: with every finisher
-- switched off -- a test configuration -- a cap of zero would stop the builder
-- outright and leave the rogue on auto attacks, which is not what unticking a
-- finisher asks for.
local function builderCap(finishAt, sliceDue, exposeDue, ruptureDue)
    local buildTo = 0
    if enabled("rgc_eviscerate") and finishAt > buildTo then buildTo = finishAt end
    if sliceDue and sndMinCp() > buildTo then buildTo = sndMinCp() end
    if exposeDue and exposeCp() > buildTo then buildTo = exposeCp() end
    if ruptureDue and ruptureCp() > buildTo then buildTo = ruptureCp() end
    if buildTo <= 0 then buildTo = MAX_COMBO_POINTS end
    return buildTo
end

-- === POISONS ============================================================
--
-- Owner, 2026-11-06: apply poisons to the main hand AND the off hand (they can
-- differ) as soon as the poison buff is gone, and keep it up. One dropdown per
-- hand, each with None (gui.lua, Poisons tab).
--
-- A POISON IS AN ITEM, NOT A SPELL. class_spells.lua lists the poisons at
-- BaseLevel 0 because an item teaches them; what is applied is the ITEM, so this
-- is built on the framework's item path (C.FindItem, C.Item:Use) -- the
-- "framework has no item API" objection the header used to make is gone.
--
-- HOW AN APPLICATION GOES (three phases, one per tick, so nothing blocks):
--   idle   -> read each wanted hand; the first one due gets its poison USED
--   await  -> the client is waiting for a weapon (SpellIsTargeting); click the
--             slot with PickupInventoryItem
--   settle -> the application is a ~3 s cast; hold the tick until it ends, read
--             the hand back, and judge the outcome BY WHAT THE HAND SHOWS.
-- Both the use and the click are in guide_craft.lua's weapon-enchant arm, which
-- documents them as NOT YET MEASURED live (rxp-live-test-checklist.md item 33).
--
-- WHAT THE HAND HOLDS IS READ TWO WAYS, and a nil from either is a QUESTION:
--   1. GetWeaponEnchantInfo, trusted only when it answers a plain TRUE. Measured
--      2026-10-19 on a shaman (see the shaman bundle's WEAPON IMBUES): this
--      client answers `false` for a hand whose tooltip shows an imbue, so a
--      false is not believed. Its 4th / 8th return is the enchant id, which
--      names the poison family (ids from aa/data/classic_beta/enchant_data.lua).
--   2. The weapon's own tooltip line, "<Poison name> (<n> min)", read from a
--      private hidden GameTooltip. A secret line or a throw is "cannot tell".
-- An unreadable hand is NEVER applied to. An enchant that is not one of our five
-- poisons (a sharpening stone) is left alone until it is about to lapse.
--
-- NEVER SPAM: a try is spent at each use; a poison that fails rgc_poison_tries
-- times ON ONE HAND is set aside for that hand (and the next rank down is
-- tried); a bag read that is a question is never reported as "none"; the hand waits
-- rgc_poison_retry seconds between tries; every give-up logs one line. A change
-- of either dropdown clears the lot.
--
-- ITEM IDS are from aa/data/classic_beta/item_names.lua (the client's own
-- itemsparse), highest rank first. WOUND POISON V DOES NOT EXIST in that table
-- (only I-IV: 10918 10920 10921 10922), so it is not bound.
local poisonTick
do
    local MAIN, OFF = 16, 17
    local ORDER = { "instant", "deadly", "crippling", "mindnumbing", "wound" }
    local FAMILIES = {
        instant = { norm = "instantpoison", label = "Instant Poison", ranks = {
            { 8928, "Instant Poison VI" }, { 8927, "Instant Poison V" },
            { 8926, "Instant Poison IV" }, { 6950, "Instant Poison III" },
            { 6949, "Instant Poison II" }, { 6947, "Instant Poison" } } },
        deadly = { norm = "deadlypoison", label = "Deadly Poison", ranks = {
            { 20844, "Deadly Poison V" }, { 8985, "Deadly Poison IV" },
            { 8984, "Deadly Poison III" }, { 2893, "Deadly Poison II" },
            { 2892, "Deadly Poison" } } },
        crippling = { norm = "cripplingpoison", label = "Crippling Poison", ranks = {
            { 3776, "Crippling Poison II" }, { 3775, "Crippling Poison" } } },
        mindnumbing = { norm = "mindnumbingpoison", label = "Mind-numbing Poison", ranks = {
            { 9186, "Mind-numbing Poison III" }, { 6951, "Mind-numbing Poison II" },
            { 5237, "Mind-numbing Poison" } } },
        wound = { norm = "woundpoison", label = "Wound Poison", ranks = {
            { 10922, "Wound Poison IV" }, { 10921, "Wound Poison III" },
            { 10920, "Wound Poison II" }, { 10918, "Wound Poison" } } },
    }
    -- Weapon-enchant id -> family, from enchant_data.lua (names read there).
    local ENCHANT_FAMILY = {
        [323] = "instant", [324] = "instant", [325] = "instant",
        [623] = "instant", [624] = "instant", [625] = "instant",
        [7] = "deadly", [8] = "deadly", [626] = "deadly", [627] = "deadly", [2630] = "deadly",
        [22] = "crippling", [603] = "crippling",
        [23] = "mindnumbing", [35] = "mindnumbing", [643] = "mindnumbing",
        [703] = "wound", [704] = "wound", [705] = "wound", [706] = "wound",
    }
    local UNIT_SECS = { sec = 1, secs = 1, min = 60, mins = 60,
        hr = 3600, hrs = 3600, hour = 3600, hours = 3600 }
    local UNKNOWN_SECS = 99999     -- an enchant is present, its timer is not readable
    local CHECK_EVERY = 2          -- s between reads of one hand
    local TARGET_WAIT = 2          -- s for item-targeting to begin after the use
    local SETTLE_MIN = 0.7         -- s after the click before the cast can be judged
    local SETTLE_MAX = 8           -- s a cast is waited on at most
    local UNREADABLE_WAIT = 30     -- s left alone after an outcome that cannot be read

    local pz = { phase = "idle", cfg = nil, fails = {}, black = {}, retryAt = {},
        checkAt = {}, said = {}, items = {} }
    local tipFrame = nil           -- nil = not built yet, false = cannot build

    local function plog(fmt, ...)
        if AA.Log and AA.Log.Info then pcall(AA.Log.Info, AA.Log, "Rotation", fmt, ...) end
    end
    -- One line per tag until the state is cleared.
    local function say(tag, fmt, ...)
        if pz.said[tag] then return end
        pz.said[tag] = true
        plog(fmt, ...)
    end

    -- A secret value laundered to its real one; nil when it cannot be.
    local function plain(v)
        local iss = issecretvalue
        if type(iss) == "function" then
            local ok, secret = pcall(iss, v)
            if not ok then return nil end
            if secret then
                local un = secretunwrap
                if type(un) ~= "function" then return nil end
                local ok2, real = pcall(un, v)
                if not ok2 then return nil end
                return real
            end
        end
        return v
    end

    local function handName(slot) return slot == MAIN and "main hand" or "off hand" end

    -- A poison family key for an enchant NAME, "other" for any other enchant.
    local function familyOfName(name)
        if type(name) ~= "string" then return "other" end
        local flat = (name:lower():gsub("[^%a]", ""))
        for i = 1, #ORDER do
            if flat:find("^" .. FAMILIES[ORDER[i]].norm) then return ORDER[i] end
        end
        return "other"
    end

    -- One tooltip line -> seconds left, family; nil when it is not an enchant
    -- timer. Use:/Equip: lines are skipped so an item's own text is never read
    -- as an enchant; "(1.1 damage per second)" does not match.
    local function enchantLine(text)
        if type(text) ~= "string" then return nil end
        if text:find("^Use:") or text:find("^Equip:") or text:find("^Chance on hit") then
            return nil
        end
        local name, n, unit = text:match("^(.-) %((%d+) (%a+)%)")
        local mult = unit and UNIT_SECS[unit:lower()]
        if not mult then return nil end
        local secs = (tonumber(n) or 0) * mult
        -- A line with a 0 timer is still an enchant; 0 would re-apply every tick.
        if secs <= 0 then secs = UNKNOWN_SECS end
        return secs, familyOfName(name)
    end

    local function tooltip()
        if tipFrame ~= nil then return tipFrame or nil end
        local tip
        pcall(function()
            -- Blizzard's own tooltip: a GameTooltipTemplate frame of ours writes ~36 TopTextureN globals into _G.
            tip = GameTooltip
        end)
        tipFrame = tip or false
        return tip
    end

    -- secs (0 = scanned, no enchant line; nil = cannot tell), family.
    local function tipState(slot)
        local tip = tooltip()
        if not tip then return nil end
        local secs, fam, scanned, borrowed = nil, nil, false, false
        pcall(function()
            if tip:IsShown() then return end       -- the shared tooltip is in use: cannot tell, retry next tick
            borrowed = true
            tip:SetOwner(UIParent, "ANCHOR_NONE")
            tip:ClearLines()
            tip:SetInventoryItem("player", slot)
            local n = plain(tip:NumLines())
            if type(n) ~= "number" or n < 1 then return end
            local regions = { tip:GetRegions() }
            local lines = 0
            for i = 1, #regions do
                local r = regions[i]
                if r and r.GetObjectType and r:GetObjectType() == "FontString" then
                    lines = lines + 1
                    local raw = r:GetText()
                    if raw ~= nil then
                        local t = plain(raw)
                        if t == nil then return end         -- a secret line: cannot tell
                        local s, f = enchantLine(t)
                        if s then secs, fam = s, f return end
                    end
                end
            end
            if lines < n then return end            -- fewer lines readable than the tooltip holds: cannot tell
            scanned = true
        end)
        if borrowed then pcall(function() tip:Hide() end) end
        if secs then return secs, fam end
        if scanned then return 0 end
        return nil
    end

    -- GetWeaponEnchantInfo: ONLY a plain true is used (see the header).
    local function apiState(slot)
        local fn = GetWeaponEnchantInfo
        if type(fn) ~= "function" then return nil end
        local secs, fam
        pcall(function()
            local a, b, _c, d, e, f, _g, h = fn()
            local has, exp, id = a, b, d
            if slot == OFF then has, exp, id = e, f, h end
            if plain(has) ~= true then return end
            local ms = plain(exp)
            if type(ms) == "number" and ms > 0 then secs = ms / 1000 else secs = UNKNOWN_SECS end
            local eid = plain(id)
            fam = (type(eid) == "number") and (ENCHANT_FAMILY[eid] or "other") or nil
        end)
        return secs, fam
    end

    -- secs, family of what is on the hand. secs 0 = none, nil = cannot tell.
    local function handState(slot)
        local secs, fam = apiState(slot)
        if secs then return secs, fam end
        return tipState(slot)
    end

    -- Is there a WEAPON in the slot? Class 2 is Weapon; a shield is Armor, and
    -- cannot take a poison. nil = cannot tell, and nothing is applied on it.
    local function weaponIn(slot)
        local readable, id, cls = C.EquippedItem(slot)
        if not readable then return nil end
        if id == nil then return false end
        if type(cls) ~= "number" then return nil end
        return cls == WEAPON_CLASS
    end

    local function playerLevel()
        local l = player.level
        if type(l) == "number" and l > 0 then return l end
        return nil
    end

    -- Tries and set-asides are PER HAND (slot..":"..id): a poison that would not
    -- go on the main hand is still tried on the off hand.
    local function handKey(slot, id) return tostring(slot) .. ":" .. tostring(id) end

    local function blacklisted(slot, id)
        local at = pz.black[handKey(slot, id)]
        return at ~= nil and at == (playerLevel() or 0)   -- a level-up gives it another go
    end

    -- item id -> family key, for the bag dump.
    local FAMILY_OF_ID = {}
    for key, fam in pairs(FAMILIES) do
        for i = 1, #fam.ranks do FAMILY_OF_ID[fam.ranks[i][1]] = key end
    end

    -- The item's required level; nil when the client has not cached the item.
    local function minLevel(id)
        local out
        pcall(function()
            local _n, _l, _q, _i, req = C_Item.GetItemInfo(id)
            req = plain(req)
            if type(req) == "number" then out = req end
        end)
        return out
    end

    -- The highest rank of the family that is in the bags, not set aside for this
    -- hand, and not known to need a higher level than ours: id, name. When there
    -- is none: nil, why, detail. why is one of
    --   "unread"  a rank's bag read was a question (FindItem nil): NOT "none"
    --   "aside"   detail = the name set aside for this hand after failed tries
    --   "higher"  detail = { name, required level } of the lowest such rank
    --   "none"    every rank was read and none is in the bags
    local function bestPoison(fam, slot)
        local lvl = playerLevel()
        local unread, aside, higher = false, nil, nil
        for i = 1, #fam.ranks do
            local id, name = fam.ranks[i][1], fam.ranks[i][2]
            local have = C.FindItem(id)
            if have == true then
                if blacklisted(slot, id) then
                    aside = aside or name
                else
                    local req = minLevel(id)
                    if not (req and lvl and req > lvl) then return id, name end
                    higher = { name, req }      -- ranks run high to low: lowest wins
                end
            elseif have == nil then
                unread = true
            end
        end
        if unread then return nil, "unread" end
        if aside then return nil, "aside", aside end
        if higher then return nil, "higher", higher end
        return nil, "none"
    end

    -- ONE line naming every poison stack in bags 0-4: id, count, required
    -- level, family, set aside for this hand. Read with the same C_Container
    -- calls the framework's bag scan makes; a slot that will not read is
    -- counted, not guessed.
    local function bagDump(slot)
        local parts, unreadable = {}, 0
        local byId, order = {}, {}
        local CC = C_Container
        if not (CC and type(CC.GetContainerNumSlots) == "function"
            and type(CC.GetContainerItemInfo) == "function") then
            return "the bag API is missing"
        end
        for bag = 0, 4 do
            local n
            local okN = pcall(function() n = plain(CC.GetContainerNumSlots(bag)) end)
            if not okN or type(n) ~= "number" then
                unreadable = unreadable + 1
            else
                for s = 1, n do
                    local ok = pcall(function()
                        local info = plain(CC.GetContainerItemInfo(bag, s))
                        if type(info) ~= "table" then return end
                        local id = plain(info.itemID)
                        local nm = plain(info.itemName)
                        if type(id) ~= "number" then unreadable = unreadable + 1 return end
                        local poison = FAMILY_OF_ID[id] ~= nil
                            or (type(nm) == "string" and nm:find("Poison", 1, true) ~= nil)
                        if not poison then return end
                        local cnt = plain(info.stackCount)
                        local row = byId[id]
                        if not row then
                            row = { name = nm, count = 0 }
                            byId[id] = row
                            order[#order + 1] = id
                        end
                        row.count = row.count + ((type(cnt) == "number") and cnt or 1)
                    end)
                    if not ok then unreadable = unreadable + 1 end
                end
            end
        end
        for i = 1, #order do
            local id = order[i]
            local row = byId[id]
            parts[#parts + 1] = ("%s %d x%d req %s fam %s aside %s"):format(
                tostring(row.name or "?"), id, row.count, tostring(minLevel(id) or "?"),
                tostring(FAMILY_OF_ID[id] or "other"), blacklisted(slot, id) and "yes" or "no")
        end
        return ("level %s; %s; unreadable %d"):format(tostring(playerLevel() or "?"),
            (#parts > 0) and table.concat(parts, ", ") or "no poison stacks", unreadable)
    end

    -- A protected client call by name: the engine's protected table, then the
    -- engine's Unlock wrapper. NOT proof it ran -- the hand is read afterwards.
    local function protectedCall(name, ...)
        local P = AA.protected or (AA.Engine and AA.Engine.protected)
        local fn = P and P[name]
        if type(fn) == "function" then return (pcall(fn, ...)) end
        if type(AA.unlock) == "function" then
            local wrapped = AA.unlock(name)
            if type(wrapped) == "function" then return (pcall(wrapped, ...)) end
        end
        return false
    end

    local function isTargeting()
        local fn = SpellIsTargeting
        if type(fn) ~= "function" then return nil end
        local ok, v = pcall(fn)
        if not ok then return nil end
        v = plain(v)
        if v == nil then return nil end
        return v and true or false
    end

    local function stopTargeting()
        protectedCall("SpellStopTargeting")
        protectedCall("ClearCursor")
    end

    -- The replace-enchant popup is never accepted: it means the hand held
    -- something we could not see. true when it was showing (and is now hidden).
    local function refuseReplace()
        local vis, hide = StaticPopup_Visible, StaticPopup_Hide
        if type(vis) ~= "function" then return false end
        local shown = false
        for _, which in ipairs({ "REPLACE_ENCHANT", "TRADE_REPLACE_ENCHANT" }) do
            local ok, v = pcall(vis, which)
            if ok and v then shown = true end
        end
        if shown and type(hide) == "function" then
            pcall(hide, "REPLACE_ENCHANT")
            pcall(hide, "TRADE_REPLACE_ENCHANT")
        end
        return shown
    end

    -- THE FEET. A poison is a cast: moving cancels it, and a bot that starts
    -- walking mid-application (questing, looting, travel) loses the poison and
    -- the try. Owner, 2026-11-06: "apply, then move. never apply whilst moving,
    -- never start moving when applying". The engine's own movement lock
    -- (AA.controlMovement: stops the character and makes Steering drop its keys,
    -- the road Spell:Use's stopMoving takes) is held from the moment a poison is
    -- due until the hand has been read. It lapses by itself after HOLD_SECS, so
    -- a rotation that stops ticking can never leave the character rooted.
    local HOLD_SECS = 3
    local MOVE_WAIT = 4            -- s a due poison waits for the feet to stop
    local function holdFeet()
        if AA.movementLocked then return end
        if type(AA.controlMovement) == "function" then pcall(AA.controlMovement, HOLD_SECS) end
    end
    local function releaseFeet()
        if AA.movementLocked and type(AA.releaseMovement) == "function" then
            pcall(AA.releaseMovement)
        end
    end

    local function reset()
        pz.phase, pz.slot, pz.id, pz.name, pz.famKey = "idle", nil, nil, nil, nil
        pz.movingSince = nil
        releaseFeet()
    end

    -- A try that did not take. Spends one of the poison's tries, arms the retry
    -- wait, and sets the poison aside at the limit.
    local function fail(why, now)
        local id, slot = pz.id, pz.slot
        local tries = math.max(1, math.floor(number("rgc_poison_tries", 3)))
        local key = handKey(slot, id)
        local n = (pz.fails[key] or 0) + 1
        pz.fails[key] = n
        pz.retryAt[slot] = now + number("rgc_poison_retry", 3)
        if n >= tries then
            pz.black[key] = playerLevel() or 0
            plog("poison: giving up on %s for the %s after %d tries (%s)",
                tostring(pz.name), handName(slot), n, why)
        else
            plog("poison: %s did not take on the %s (%s), try %d of %d",
                tostring(pz.name), handName(slot), why, n, tries)
        end
        reset()
    end

    -- Everything that must be quiet before a poison goes on. A nil read is not
    -- a reason to act; `~= true` / `== true` below are chosen accordingly.
    local function mayApply()
        if player.dead then return false end
        -- Moving is NOT a refusal: tryHand holds the feet and waits for them.
        -- BUG #93 (Forever): mounted or UNREADABLE refuses -- applying a poison
        -- dismounts, so only a definite not-mounted lets it through.
        if player.mounted ~= false then return false end
        if player.casting or player.channeling then return false end
        if player.cc == true then return false end
        if fleeingNow() == true then return false end
        -- A pull from stealth is the stealth tab's business, not ours.
        if stealthed() == true and target.exists and not target.dead and target.enemy then
            return false
        end
        return true
    end

    local function tryHand(slot, famKey, now)
        local fam = FAMILIES[famKey]
        if not fam then return false end
        if (pz.retryAt[slot] or 0) > now then return false end
        if (pz.checkAt[slot] or 0) > now then return false end
        pz.checkAt[slot] = now + CHECK_EVERY
        if weaponIn(slot) ~= true then return false end
        local secs, have = handState(slot)
        if secs == nil then return false end           -- a question, not a "no"
        local due = secs < number("rgc_poison_refresh", 60)
        -- A different poison of ours is on it: the dropdown rules.
        if not due and have ~= nil and have ~= "other" and have ~= famKey then due = true end
        if not due then return false end

        local id, name, detail = bestPoison(fam, slot)
        if not id then
            local why, hand = name, handName(slot)
            if why == "unread" then
                -- A question, not a "none": no try is spent, the next check asks again.
                say("unread-bags" .. slot, "poison: cannot read the bags for %s (%s), "
                    .. "asking again at the next check", fam.label, hand)
            elseif why == "aside" then
                say("aside" .. slot, "poison: %s is set aside for the %s after failed tries "
                    .. "(a level-up or a dropdown change gives it another go)",
                    tostring(detail), hand)
            elseif why == "higher" then
                say("higher" .. slot, "poison: only %s in the bags for the %s (needs level %s)",
                    tostring(detail[1]), hand, tostring(detail[2]))
            else
                say("none" .. slot, "poison: no %s in the bags (%s)", fam.label, hand)
            end
            -- The truth behind the line above, once: what the bags really hold.
            local tag = "dump" .. tostring(why) .. slot
            if not pz.said[tag] then
                say(tag, "poison: bag check for the %s (%s): %s", hand, fam.label, bagDump(slot))
            end
            return false
        end
        -- A poison is due: stop the feet and let nothing start them. The use
        -- waits (up to MOVE_WAIT) until the character is standing still.
        holdFeet()
        if player.moving == true then
            pz.movingSince = pz.movingSince or now
            if now - pz.movingSince > MOVE_WAIT then
                pz.movingSince = nil
                pz.retryAt[slot] = now + 10
                releaseFeet()
                say("move" .. slot, "poison: the character would not stand still for the %s, "
                    .. "trying again later", handName(slot))
                return false
            end
            pz.checkAt[slot] = 0
            return true
        end
        pz.movingSince = nil
        pz.slot, pz.id, pz.name, pz.famKey, pz.before = slot, id, name, famKey, secs
        pz.usedAt = now
        local item = pz.items[id]
        if not item then item = C.Item(id, { throttle = 1 }); pz.items[id] = item end
        if not item:Use() then
            fail("the item would not use", now)
            return false
        end
        pz.phase = "await"
        return true
    end

    -- A use is out: click the weapon, then wait the cast out and read the hand.
    local function advance(now)
        holdFeet()
        if pz.phase == "await" then
            local age = now - pz.usedAt
            local targeting = isTargeting()
            if targeting == true or (targeting == nil and age >= 0.3) then
                protectedCall("PickupInventoryItem", pz.slot)
                pz.phase, pz.clickedAt = "settle", now
                return true
            end
            if age >= TARGET_WAIT then
                stopTargeting()
                fail("the client never asked for a weapon", now)
                return false
            end
            return true
        end
        -- settle
        local age = now - pz.clickedAt
        if refuseReplace() then
            stopTargeting()
            fail("the client asked to replace an enchant", now)
            return false
        end
        if age < SETTLE_MIN then return true end
        if (player.casting or player.channeling) and age < SETTLE_MAX then return true end
        local secs, have = handState(pz.slot)
        local slot, id, name, famKey = pz.slot, pz.id, pz.name, pz.famKey
        if secs == nil then
            -- The outcome cannot be read. Not a failure and not a reason to go
            -- again at once: leave the hand alone for a while.
            pz.retryAt[slot] = now + UNREADABLE_WAIT
            say("unread" .. slot, "poison: cannot read the %s after applying %s, leaving it",
                handName(slot), tostring(name))
            reset()
            return false
        end
        if secs > 0 and secs >= number("rgc_poison_refresh", 60)
            and (have == nil or have == famKey) then
            pz.fails[handKey(slot, id)] = nil
            pz.said = {}
            plog("poison: %s applied to the %s", tostring(name), handName(slot))
            if type(C.InvalidateBags) == "function" then C.InvalidateBags() end
            reset()
            return false
        end
        fail("the hand does not show it", now)
        return false
    end

    -- Called every tick, in and out of combat. true = this tick is spoken for.
    poisonTick = function()
        -- Anything that is not one of the five families (including "none") is none.
        local mh = choice("rgc_poison_mh", "instant")
        if not FAMILIES[mh] then mh = "none" end
        local oh = choice("rgc_poison_oh", "deadly")
        if not FAMILIES[oh] then oh = "none" end
        local cfg = mh .. "|" .. oh
        if pz.cfg ~= cfg then
            pz.cfg = cfg
            pz.fails, pz.black, pz.retryAt, pz.checkAt, pz.said = {}, {}, {}, {}, {}
            if pz.phase ~= "idle" then stopTargeting(); reset() end
        end

        -- Never leave the client waiting for a weapon once a fight starts.
        if player.combat then
            if pz.phase ~= "idle" then
                stopTargeting()
                plog("poison: combat began mid-application, stopped")
                reset()
            end
            return false
        end

        local now = GetTime()
        if pz.phase ~= "idle" then return advance(now) end
        if mh == "none" and oh == "none" then return false end
        if not mayApply() then return false end
        if mh ~= "none" and tryHand(MAIN, mh, now) then return true end
        if oh ~= "none" and tryHand(OFF, oh, now) then return true end
        return false
    end
end

rogue:Init(function()
    -- The "pull with a ranged weapon" box, handed to AA.PullControl (no cast,
    -- no read of the client: one table lookup when nothing has changed).
    publishPullRanged()

    -- Stealth before a pull OR the ranged pull, never both (see ONE OPENER,
    -- NEVER TWO). Looked at here, in combat and out, so a box ticked mid-fight
    -- is put right within this tick rather than at the next pull; stealthWanted
    -- below asks the same function. Two table reads when nothing changed.
    openerPair()

    -- POISONS: out of combat only, and the tick is held while an application is
    -- in flight so nothing (Stealth) interrupts the cast. A throw in the poison
    -- code must cost the poisons, never the rotation.
    local okPoison, holdTick = pcall(poisonTick)
    if okPoison and holdTick then return end

    -- READ THE STEALTH STATE ONCE, at the top, because three different branches
    -- below have to know about it and each of them would otherwise be free to
    -- break it.
    local hidden = stealthed()
    local opener = choice("rgc_opener", "auto")
    local haveFoe = target.exists and not target.dead and target.enemy

    -- HEALTH, READ ONCE, ABOVE BOTH BRANCHES -- the out-of-combat opener needs
    -- it now too, and one read serves both.
    --
    -- hp is a PERCENTAGE and the framework launders an unreadable bar to 0, not
    -- nil, so the `> 0` half is doing real work: without it an unreadable health
    -- would burn Evasion instantly, every pull, and the mistake would be
    -- invisible because the spell really did go out. reengageOk deliberately
    -- reads that same 0 the other way round -- see its header.
    local hp = player.hp
    local hpOk = type(hp) == "number" and hp > 0

    -- === OUT OF COMBAT ==================================================
    --
    -- THIS WHOLE BRANCH IS NEW. The actor used to return on the first line when
    -- out of combat, so a rogue walked up to every mob in the open world and
    -- opened with Sinister Strike from the front -- the single thing the guide's
    -- kit does that this rotation could not be configured to do at all.
    if not player.combat then
        -- A Gouge-behind play cannot outlive the fight (no-op when idle).
        gbEnd("combat ended", "over")
        if hidden == true and haveFoe then
            -- POCKETS BEFORE THE OPENER, because the opener breaks stealth and
            -- Pick Pocket needs it. Neither can fire out of melee range, so a
            -- tick that does nothing here is just waiting for the approach.
            --
            -- PICK POCKET IS NOT HEALTH-GATED: it neither breaks stealth nor
            -- pulls the mob, so there is nothing for a health floor to protect.
            if tryPickPocket() then return end

            -- THE OPENER IS. This is where a Vanish used to be undone on the
            -- very next tick -- Vanish drops you out of combat, so control
            -- arrives HERE, still stealthed, with the same live mob selected,
            -- and re-pulled it at the 12% that triggered the Vanish. Below the
            -- floor we stay hidden and stay out of the fight, which also gives
            -- the recovery system a character it can eat on.
            if reengageOk(hp) and openFromStealth(opener) then return end

            -- Still hidden and nothing landed: hold position rather than
            -- falling through into a Sinister Strike that would throw the
            -- opener away. Nothing below this can fire out of combat anyway --
            -- unlike the in-combat hold, which has a whole rotation underneath
            -- it and therefore needs openerPossible to decide whether waiting
            -- costs anything.
            return
        end

        if stealthWanted(hidden, haveFoe, stealthPayoff(opener), hp) then
            if S.stealth:Cast(player) then return end
        end
        return
    end

    -- === IN COMBAT ======================================================
    --
    -- DEFENSIVE FIRST. A cooldown that fires one global too late has not
    -- fired.
    --
    -- hp and hpOk are read at the top of the tick -- see the note there for why
    -- the `> 0` half is load-bearing.
    --
    -- BOTH DEFENSIVES SIT BEFORE THE TARGET GUARD, matching the mage bundle:
    -- being beaten on with nothing selected is exactly when they matter.
    -- ...or on a PACK: this many things on us at once, whatever the health.
    -- attackersOnUs() is nil when it cannot tell, and that never counts as a pack.
    if enabled("rgc_evasion") then
        local low = hpOk and hp < evasionHp()
        local n = enabled("rgc_evasion_pack") and attackersOnUs() or nil
        local pack = type(n) == "number" and n >= number("rgc_evasion_attackers", 3)
        if low or pack then
            if S.evasion:Cast(player) then return end
        end
    end

    -- VANISH IS THE ROGUE'S ICE BLOCK: it ends the incoming damage rather than
    -- reducing it, and ends our damage with it.
    --
    -- ORDERING IS THE MECHANISM, not a separate gate. Evasion is tested first
    -- and returns if it fires, so Vanish is only ever reached on a tick where
    -- Evasion did not go out -- spent, not trained, or switched off. A Vanish
    -- that could have been an Evasion has thrown away a kill, and the health
    -- floor being well below Evasion's is the second half of that.
    if enabled("rgc_vanish") and hpOk and hp < vanishHp() then
        if S.vanish:Cast(player) then return end
    end

    if not haveFoe then gbEnd("no target", "over") return end

    -- STAY HIDDEN AFTER A VANISH. Stealthed and still flagged for combat means
    -- in practice that the Vanish above just landed, and falling through here
    -- would break it with a Sinister Strike on the very next tick.
    --
    -- IGNORED WHEN THE OPENER IS "none": holding the rotation back with nothing
    -- permitted to end the hold would leave the character standing still in
    -- combat, which is a worse failure than breaking stealth.
    if hidden == true and opener ~= "none" and enabled("rgc_stealth_hold") then
        if openFromStealth(opener) then return end
        -- HELD ONLY WHILE THE OPENER IS STILL ON THE CARDS. See openerPossible:
        -- a failed open because we are not in reach yet is worth waiting for, a
        -- failed open because nothing can fire is a rotation standing still.
        if openerPossible(opener) then return end
    end

    -- A GOUGE-BEHIND PLAY IN PROGRESS OWNS THE TICK, above the interrupt (whose
    -- own Gouge or Kick would wake the mob) and everything that does damage.
    -- An abort answers false and the rotation below takes this same tick.
    if gougeBehindTick() then return end

    -- A RUNNER IS STOPPED BEFORE IT FETCHES ITS FRIENDS: stun / root / snare,
    -- else a ranged finisher (Settings > Combat "Stop fleeing enemies";
    -- aa/systems/flee_stop.lua). Absent on an older engine, then skipped.
    if C.FleeStop and C.FleeStop.Act(target) then return end

    if interrupt() then return end

    -- CHASE BEFORE ATTACKING. A mob running away is not in range to hit, so
    -- there is nothing this displaces -- and by the time it is in range again
    -- the window to catch it has gone.
    if sprintChase() then return end

    -- NO EXPLICIT MELEE-RANGE GATE. The framework's distance trait answers 999
    -- when the object manager has no entry for the unit, which would block the
    -- whole rotation on a bad lookup. Spell:Cast already checks range through
    -- C_Spell.IsSpellInRange and treats an unreadable answer as "try it", so
    -- range is enforced where it can fail safely.

    -- BLADE FLURRY: a pack in reach. No movement lock, no feet: it is an instant
    -- self buff. Never from stealth, never on a lone target, never while its
    -- buff is up (BuffRemains: nil is confirmed absent, 0 is up-but-unreadable
    -- and counts as up, so an unreadable aura cannot re-cast it every tick).
    -- An unreadable enemy count is a question and never casts.
    if enabled("rgc_blade_flurry") and hidden ~= true and S.bladeFlurry:Known() then
        local e0 = energy()
        if e0 == nil or e0 >= 25 then
            local n = meleeEnemyCount()
            if type(n) == "number" and n >= number("rgc_flurry_min_targets", 2) and n >= 2
                and S.bladeFlurry:BuffRemains(player) == nil
                and S.bladeFlurry:Castable() then
                if S.bladeFlurry:Cast(player) then return end
            end
        end
    end

    local cp = comboPoints()
    local ttd = target.ttd
    -- UNREADABLE ttd is NOT dying. The opposite of livesAtLeast's default, and
    -- deliberately so: there the unknown must not disable a buff, here it must
    -- not make us dump finishers early. Both resolve to "carry on as normal".
    local dying = (type(ttd) == "number") and ttd <= lowTtd() or false
    local finishAt = dying and finishCpLow() or finishCp()

    -- WHICH FINISHERS WANT POINTS THIS TICK, decided before any of them casts,
    -- because the builder's cap below has to know the answer too.
    local sliceDue = enabled("rgc_slice")
        and livesAtLeast(sndMinTtd())
        and sliceNeeded()
    local exposeDue = enabled("rgc_expose")
        and livesAtLeast(exposeMinTtd())
        and debuffNeeded(S.exposeArmor, debuffRefresh())
    local ruptureDue = enabledOff("rgc_rupture")
        and livesAtLeast(ruptureMinTtd())
        and debuffNeeded(S.rupture, debuffRefresh())

    -- SPEND, in the order finisherQueue decided. Ships ON since 2026-09-25 for
    -- Expose Armor (owner's levelling profile); since 2026-09-27 it spends
    -- against its OWN combo-point bar rather than Eviscerate's, and since the
    -- starvation trace in finisherQueue's header, Eviscerate waits for it.
    --
    -- FIRST ONE THAT ACTUALLY GOES OUT WINS. A Cast that answers false was
    -- refused for range, energy or cooldown, so the next entry gets the tick --
    -- the same fall-through the if-chain this replaced had.
    local queue = finisherQueue(cp, finishAt, sliceDue, exposeDue, ruptureDue)
    for i = 1, #queue do
        local which = queue[i]
        if which == "slice" then
            if S.slice:Cast(player) then return end
        elseif which == "expose" then
            if S.exposeArmor:Cast(target) then return end
        elseif which == "rupture" then
            if S.rupture:Cast(target) then return end
        elseif which == "eviscerate" then
            if S.eviscerate:Cast(target) then return end
        end
    end

    -- BUILDER: Sinister Strike or Backstab, per the dropdown. See builderCap.
    local buildTo = builderCap(finishAt, sliceDue, exposeDue, ruptureDue)

    local e = energy()
    -- RIPOSTE: the client only calls it castable for a moment after a parry, so
    -- Castable IS the trigger. Above the builder, below everything else.
    if enabled("rgc_riposte") and S.riposte:Known() and (e == nil or e >= 10)
        and S.riposte:Castable(target) then
        if S.riposte:Cast(target) then return end
    end
    -- SHANK: +15 energy. Low energy only (a nil read is a question, not low).
    if enabled("rgc_shank") then pinShankRank() end
    if enabled("rgc_shank") and type(e) == "number" and e <= number("rgc_shank_energy", 25) then
        if S.shank:Cast(target) then return end
        -- The combat trace stays silent for a spell the client calls unlearned, so say it here
        -- (tester log, 2026-11-11: a rogue who has Shank never once tried it).
        local t = GetTime and GetTime() or 0
        if t - (shankSaidAt or -1e9) >= 30 and AA.Log and AA.Log.Info then
            shankSaidAt = t
            pcall(AA.Log.Info, AA.Log, "Rotation",
                "Shank not cast at energy %d: id %s known=%s castable=%s inRange=%s",
                e, tostring(S.shank:Id()), tostring(S.shank:Known()),
                tostring(S.shank:Castable(target)), tostring(S.shank:InRange(target)))
        end
    end
    local wantBuild = enabled("rgc_sinister") and cp < buildTo
    -- GOUGE, STEP BEHIND, BACKSTAB: only when the builder wants a point, and
    -- in front of a mob that is on us alone (see gougeBehindMayStart).
    if wantBuild and gougeBehindStart() then return end
    if wantBuild and (e == nil or e >= builderEnergy()) then
        if castBuilder() then return end
    end
end)

return rogue
