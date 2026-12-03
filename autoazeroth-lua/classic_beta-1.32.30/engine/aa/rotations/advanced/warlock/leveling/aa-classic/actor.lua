-- Warlock Levelling (Classic) -- actor.lua
--
-- Owner: "look at all spells I can cast right now and build the perfected
-- rotation around them.. DoTs first, then filler.."
--
-- === BUILT FOR THIS CHARACTER, MEASURED ================================
--
-- Spellbook ENUMERATED live at level 11, 2026-09-21 (MARKER=WLBOOK89). Castable
-- right now:
--
--   Immolate 707      dot + direct damage       Bane of Agony 980   pure dot
--   Corruption 172    pure dot                  Curse of Weakness 702
--   Shadow Bolt 695   filler                    Shoot 5019  wand, no mana
--   Life Tap 1454     health -> mana            Demon Skin 696      self buff
--   Fear 5782         Drain Soul 1120           Create Healthstone 6201
--   Summon Imp 688    Summon Voidwalker 697
--
-- Still absent: Drain Life, Health Funnel, Searing Pain, Shadow Ward.
--
-- TWO CORRECTIONS THIS FILE USED TO GET WRONG, both from enumerating the book
-- instead of testing a list of names we already expected:
--
--   * "Curse of Agony" does not exist here; it is **Bane of Agony** (980) and
--     is known. The rotation was missing a whole DoT while its own comment
--     called the omission deliberate.
--   * Life Tap EXISTS now. This file was written at level 8 and said at length
--     that it did not, and shaped the whole priority around that absence.
--
-- === WHY THE WAND IS STILL IN THE PRIORITY LIST ========================
--
-- It costs NO mana and no health, where Life Tap is paid for in health. So the
-- wand remains the right answer under the mana floor and Life Tap is the answer
-- when it is safe to trade health for mana -- they are not redundant. What has
-- changed is that mana is no longer a hard ceiling on pull rate.
--
-- === THE ORDER =========================================================
--
--   always          engage whatever is attacking me or my party
--                   + keep every pet autocast matching its box
--   out of combat   pet -> Demon Armor / Demon Skin -> Create Healthstone
--                   -> Create Soulstone (+ use it) -> Life Tap
--   in combat       Use Healthstone -> Escape Artist -> Sacrifice
--                   -> Howl of Terror -> Death Coil
--                   -> Life Tap -> Drain Mana -> Eureka!
--                   -> Bane of Agony -> Corruption -> Siphon Life -> Immolate
--                   -> the curse -> Fear
--                   -> Health Funnel -> Drain Life
--                   -> Drain Soul (for the shard / the mana window)
--                   -> Rain of Fire -> Conflagrate -> Shadowburn
--                   -> Searing Pain -> Incinerate / Shadow Bolt -> wand
--
-- === WHAT 2026-09-27 ADDED, AND THE TWO DEFECTS IT FIXED ===============
--
-- Read the level-20 Affliction guide (wowhead.com/forever, patch 1.60.1) and
-- then this bundle. The guide's own rotation is "Send in Succubus / Bane of
-- Agony / Corruption / Immolate / Wand", which this file already matched -- so
-- the work was the rest of the kit, plus two diagnosed defects:
--
--   FIXED  the Searing Pain tank-aware gate tested the pet's NAME, and pet
--          names are randomly generated (Zepnar, on an Imp). It could never
--          match, so the box did nothing. It reads the FAMILY now.
--   FIXED  Demon ARMOR was not bound at all, so the level-20 upgrade read as
--          "no Demon Skin" and got Demon Skin cast over it.
--   FIXED  the Fear presence test read `debuffRemains(id) == 0`, which is both
--          "not feared" and "cannot tell", one rank wide. needs() answers both
--          now, across the whole chain.
--
-- ADDED, all gated by :Known() and all off-by-default where they cost something
-- the user may not want to spend: Siphon Life (30), Conflagrate (25 on this
-- build, not 40), Incinerate (40), Drain Mana (24), Curse of Tongues (26),
-- Howl of Terror (40), Death Coil (42), Create Soulstone (18), the Felhunter
-- and the Incubus, an AUTO pet choice, one autocast manager for every demon's
-- bar, "finish every kill with Drain Soul" and the guide's wand-first filler.
--
-- DoTs first, ORDERED BY THREAT (owner, 2026-09-24): Bane of Agony leads
-- because it ramps and so lands the least up-front threat while the pet is
-- still taking hold; Immolate goes last because its initial hit is the largest
-- single lump of threat in the opening sequence.
--
-- That REVERSED the original order, which led with Immolate on the grounds that
-- its direct damage makes it "never a dead cast". Still true, and still why
-- Immolate carries no time-to-die gate -- but that is an argument about the
-- VALUE of the cast, not about when to spend it. Corruption and Bane of Agony
-- are PURE dots and are the ones that check time-to-die, because on a dying mob
-- their damage lands after the corpse does.
--
-- !! NOT VERIFIED: whether a Bane and a Curse share a debuff slot on this
-- build. If they do, running Bane of Agony and Curse of Weakness together makes
-- them overwrite each other every tick. That is why Curse of Weakness ships
-- defaulted OFF -- the default cannot be the combination that might loop.
--
-- === EVERY BRANCH BELOW IS TOGGLEABLE ==================================
--
-- gui.lua declares one control per ability and this file reads every one of
-- them at call time. The toggle and :Known() are SEPARATE gates and both stay:
-- :Known() asks what the spellbook has, the toggle asks what the user wants.
--
-- === WHAT THE FRAMEWORK FIXES FOR THIS FILE ============================
--
--   * Auras route through AA.CombatAuras. Direct aura reads are REFUSED for
--     the whole of combat on this client (0 permitted / 1813 refused in
--     combat, against 30329 / 0 out of combat, over 32142 ticks).
--   * Spells resolve by NAME to the best rank the SPELLBOOK confirms.
--   * hp / mana arithmetic is laundered -- UnitHealth is a SECRET number and
--     doing maths on one throws.
--   * Spell:Cast refuses while a cast is in flight, which is what made an
--     earlier cut cast Immolate twice back to back.
--   * Spell:Cast faces the target first and skips that tick, so a cast is
--     never wasted on "you are facing the wrong way".
--
-- === WHAT THIS DELIBERATELY DOES NOT DO ================================
--
--   * NO "SEND IN THE PET" COMMAND, which is the first line of the guide's own
--     rotation, and the gap is deliberate rather than forgotten. Autocasts are
--     managed (see PET_AUTOCAST below) because the pet ACTION BAR is a measured,
--     working seam on this client. A pet ATTACK is not: AA.protected.PetAttack
--     exists in the vendored lock (n.lua:529) but goes through Unlock's STRING
--     form against a flat global, which is exactly the shape that silently did
--     nothing for UseItemByName until the host rebound it -- and nothing on this
--     client has measured it. Shipping it unmeasured is how a dead feature gets
--     a settings box. The pet is assumed to be on Defensive and to engage by
--     itself; if it stands still, that is this gap.
--   * No Curse of Agony -- this build calls it Bane of Agony, which IS cast.
--   * No Curse of the Elements. The name resolves to nothing here (see
--     spells.lua): it is missing from the generated class table, which is the
--     only thing a name resolves through. Fixing that is a data regeneration.
--   * No Hellfire, no Banish, no Shadow Ward, no Soul Fire. Each needs a signal
--     this client will not give: Hellfire damages YOU and needs a "safe to burn
--     myself" judgement, Banish needs a second target, Shadow Ward needs to know
--     the school of the damage coming in, and Soul Fire spends a shard on a 6
--     second cast that the wand beats while levelling.
--   * No fleeing, no drinking, no pulling. This file decides what to CAST.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Warlock levelling cannot load: AA.Classic is unavailable, and this bundle "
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
        AA.Log:Error("Rotation", "Warlock levelling (aa-classic) needs engine 1.14 or newer, so it was not loaded.")
    end
    return
end

local S = ns.spells
if not S then return end

local player, target, pet = C.player, C.target, C.pet

-- Spec is a STUB: 1.60 has no specialisations at all. A constant meaning
-- "the only Warlock actor", not a real spec index.
local warlock = C.Actor:New({ spec = 5, class = "warlock" })

-- === TUNING ============================================================
--
-- Every value below is now a CONTROL in gui.lua; the numbers here are only the
-- fallbacks for when the settings table has not been built yet (gui.lua runs
-- between spells.lua and actor.lua, but a bundle can be loaded without it).
--
-- READ AT CALL TIME, NEVER AT FILE SCOPE. A file-scope read would capture the
-- default forever and the user's control would then silently do nothing -- the
-- exact defect aa/rotations/advanced/warlock/affliction/aa/actor.lua:54 warns
-- about, and the reason `setting` exists there too.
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
-- ...and its opposite, for a control that ships OFF. Same reasoning in reverse:
-- absent must mean the SHIPPED default, not true. The ones that ship OFF are the
-- ones that SPEND something the user may not want spent, or that can pull: Rain
-- of Fire, Howl of Terror and Fear (a mistimed one pulls a whole pack onto a
-- levelling warlock), Conflagrate (it eats your own Immolate), Drain Mana and the
-- wand-first filler (both trade damage for mana), Sacrifice (it kills the pet),
-- Suffering (it taunts everything), using a Soulstone (a shard per application)
-- and finishing every kill with Drain Soul (a slower kill unless you took the
-- talent).
--
-- KEEP THIS IN STEP WITH gui.lua. The default lives in two places -- the
-- declaration the panel paints and the fallback the rotation reads when no
-- settings table was ever built -- and a rotation that behaves differently from
-- the box the user is looking at is the worst of both.
local function enabledOff(key)
    return setting(key, false) and true or false
end

-- Mana floor for casting. Below this we wand and let regen work.
local function manaFloor()      return number("wlc_mana_floor", 25) end
-- Curse of Weakness is a luxury at this level: a GCD and mana to reduce
-- incoming melee. Worth it only when the bar is healthy.
local function curseManaFloor() return number("wlc_curse_mana_floor", 60) end

-- === A MANA BAR THAT CANNOT BE READ ====================================
--
-- player.mana is Unit.power and framework.lua:460-467 launders it exactly as
-- Unit.hp is laundered: `powerMax = safeNum(UnitPowerMax, token) or 0`, and
-- Unit.power returns 0 when max <= 0. SO A REFUSED READ AND AN EMPTY BAR ARRIVE
-- AS THE SAME 0, and every raw `player.mana >= floor` in this file read "cannot
-- tell" as "empty". lifeTapAllowed above already knows this -- "a nil is a
-- question, not permission to spend health" -- and these two put the same rule on
-- the other six comparisons.
--
-- THE TWO DIRECTIONS ARE OPPOSITE, AND THAT IS THE POINT.
--
-- manaAtLeast is a SPEND floor: "do I have enough to be worth casting this?".
-- Unreadable counts as YES, because reading it as no stops the curse, Rain of
-- Fire, the filler and the nuke at once -- and it is also what made the wand fire
-- at a full bar, which is the owner's own complaint ("i feel like im wanding far
-- too much") arriving by a second route.
--
-- manaAtMost is a SCARCITY test: "am I low enough that this is worth a channel?".
-- Unreadable counts as NO, because the only caller is Drain Mana -- a multi-second
-- channel that pins the character in place. Starting one on a guess is the
-- dangerous half, as that block's own comment says; not starting one costs
-- nothing but a tick.
local function manaReadable()
    local m, max = player.mana, player.powerMax
    return type(m) == "number" and type(max) == "number" and max > 0
end

local function manaAtLeast(floor)
    if not manaReadable() then return true end
    return player.mana >= floor
end

local function manaAtMost(ceiling)
    if not manaReadable() then return false end
    return player.mana <= ceiling
end
-- Expected seconds of life below which a PURE dot is wasted.
local function dotMinTtd()      return number("wlc_dot_ttd", 6) end
-- Re-apply when this little is left, so a dot never actually drops off.
local function dotRefresh()     return number("wlc_dot_refresh", 1.5) end

-- Is the target worth spending a pure dot on?
--
-- ttd is an ESTIMATE and may be unreadable. Unknown is treated as "long
-- enough": an unreadable ttd must not silently disable every dot, which is the
-- failure that looks like the bot doing nothing at all.
-- === WHICH SPEC'S PRIORITY IS THIS? ====================================
--
-- This bundle was built against the level-20 AFFLICTION guide -- its own header
-- says so at the top of this file -- and its order follows that guide exactly:
-- three pure dots, then Immolate, then the filler. On a fresh mob that spends
-- the first four globals before Shadow Bolt is ever cast.
--
-- The level-20 DESTRUCTION guide asks for the opposite shape:
--
--   "hard-casting direct damage rather than waiting on DoTs. Shadow Bolt and
--    Immolate before finishing with Shadowburn"
--   "Corruption STILL HAS A CAST TIME in this build, so applying it to every
--    enemy is not always worth the time or Mana."
--
-- Both are right for their own spec, so this is a CHOICE rather than a
-- correction. Nothing is deleted: affliction reproduces the old order exactly,
-- so a character levelling that way is unaffected.
local function priorityStyle()
    local v = ns.settings and ns.settings["wlc_priority"]
    if type(v) ~= "string" or v == "" then return "affliction" end
    return v
end

local function destroStyle() return priorityStyle() == "destruction" end

local function worthDotting()
    if not (target.exists and target.enemy) or target.dead then return false end
    local ttd = target.ttd
    if type(ttd) ~= "number" then return true end
    return ttd >= dotMinTtd()
end

-- === AND THE SHORTER ONE, FOR A HARD CAST ==============================
--
-- A SEPARATE THRESHOLD FROM THE DOT ONE, deliberately. A dot needs time to tick
-- out and is wasted on a mob dying in six seconds; a hard cast lands now and is
-- only wasted when the mob dies before the cast finishes. Sharing wlc_dot_ttd
-- would stop nuking far too early.
--
-- A FUNCTION RATHER THAN AN INLINE BLOCK, and that is not style. The filler
-- block is LIFTED OUT OF THIS SOURCE BY tools/test_classic_warlock.lua, from
-- `local fillerWanted` to the matching `end)` -- so a local computed above that
-- line is an undefined global inside the lifted chunk, and the whole filler
-- silently stops. Caught by five red assertions the first time it was written
-- inline. Beside worthDotting it is stubbed the same way dotRemains is.
local function worthNuking()
    if not (target.exists and target.enemy) or target.dead then return false end
    local ttd = target.ttd
    -- Unreadable means CAST, exactly as worthDotting fails open: an unreadable
    -- ttd must not silently disable the filler, which looks like the bot doing
    -- nothing at all.
    if type(ttd) ~= "number" then return true end
    return ttd >= number("wlc_nuke_ttd", 2)
end

-- === IS THERE A WAND IN THE RANGED SLOT ================================
--
-- Shoot is in every warlock's spellbook from level 1 whether or not a wand is
-- equipped, so S.shoot:Known() says nothing about it. Wand-first (default ON) skips
-- the mana filler ENTIRELY, so a warlock with an empty ranged slot cast no filler
-- at all and stood there failing Shoot. Both the wand and wand-first now ask this.
--
-- A NIL IS A QUESTION: a ranged slot that could not be read counts as "has one"
-- (the old behaviour); only a slot read as positively EMPTY answers no.
local function wandEquipped()
    local readable, id = C.EquippedItem(C.SLOT.RANGED)
    if readable == false then return true end
    return id ~= nil
end

-- Wand-first is only in force when the wand can actually be fired: the Wand box
-- is on, Shoot is known and a wand is equipped. Otherwise the slot falls through
-- to the Shadow Bolt / Incinerate filler (Bane > Corruption > Immolate > filler).
local function wandFirstActive()
    return enabled("wlc_wand_first") and enabled("wlc_wand")
        and S.shoot:Known() and wandEquipped()
end

-- === HOW LONG IS MY DOT ACTUALLY GOING TO RUN, ANY RANK ================
--
-- ACROSS THE WHOLE RANK CHAIN, added 2026-09-27. This used to ask
-- target.debuff(spell:Id()) -- one id, the best rank THIS character would cast
-- -- which is the narrow check the framework's own header calls out: the aura
-- present may be a different rank, so a rank-up re-applied a dot that was
-- already ticking and a party warlock's higher rank read as nothing at all.
--
-- Unit.debuffFrom IS Unit.buffFrom (framework.lua defines both from the same
-- anyFrom) because AA.CombatAuras is keyed by unit and spell id and does not
-- care which side of the frame an aura is drawn on. So the rank-aware reader
-- the mage bundle uses for buffs is the right reader for a dot as well.
--
-- Returns:
--   nil  every rank in the chain POSITIVELY confirmed absent -> (re)apply
--   0    a rank is up but its duration cannot be read -> leave it alone
--   n    seconds left on the longest-lived rank present
local function dotRemains(spell)
    if not (spell and spell.RankIds) then return nil end
    local ids = spell:RankIds()
    if not ids then return nil end
    local present = target.debuffFrom(ids)
    if not present or #present == 0 then return nil end
    -- anyFrom counts an UNREADABLE aura as present, so reaching here with every
    -- remains unreadable leaves best at 0 -- which needs() reads as "up, cannot
    -- tell" rather than as expired. That inversion is the entire history of this
    -- bundle: treating "cannot tell" as "missing" re-applied Immolate every tick
    -- and starved Corruption and Shadow Bolt beneath it, because a priority list
    -- returns on a successful cast.
    local best = 0
    for i = 1, #present do
        local r = target.debuffRemains(present[i])
        if type(r) == "number" and r > best then best = r end
    end
    return best
end

-- === WE REMEMBER WHAT WE CAST, BECAUSE THE CLIENT WILL NOT TELL US =====
--
-- MEASURED LIVE 2026-09-29, recording every cast with the aura state the
-- rotation saw at that moment:
--
--   25.6s Immolate  Son of Arugal  aura=0
--   29.0s Immolate  Son of Arugal  aura=0   <- same mob, 3.4s later
--   30.7s Immolate  Son of Arugal  aura=0
--   47.6s Immolate  Son of Arugal  aura=0
--
-- Every dot went out two to four times per mob. Six of thirty-four casts in
-- one sample were redundant -- globals and mana spent on a debuff already
-- ticking -- and the Life Taps to pay for them followed.
--
-- WHY THE ROTATION IS BLIND. AA.CombatAuras is fed by the COMBAT LOG alone. It
-- never reads the client's aura list, because on this build it cannot: a bare
-- C_UnitAuras.GetAuraDataByIndex answers
--
--   "Auras cannot be accessed when secret while tainted"
--
-- and GetUnitAuraInstanceIDs throws the same. So anything the log misses, or
-- anything applied before the tracker started, is invisible to us -- and
-- debuffFrom then answers nil, which needs() correctly reads as "not applied".
-- The decider is right; its input is empty.
--
-- THIS IS NOT THE FIX FOR THAT. Repairing the aura source is a change to a file
-- every classic rotation shares and it needs the one unlocked read path that
-- works, which is not yet established. This is the local half: we know exactly
-- what we cast and when, so a dot we applied a moment ago is not reapplied on
-- the strength of a reading we already know to be unreliable.
--
-- KEYED ON THE TARGET, so moving to a new mob dots it immediately -- the window
-- only ever suppresses a REPEAT on the same unit.
--
-- CONSERVATIVE BY DESIGN: the window is far shorter than any of these dots
-- actually last, so a genuinely expired dot is re-applied a little late rather
-- than a live one being refreshed early. If the aura source starts working, the
-- real remaining time takes over and this only ever trims the first seconds.
local DOT_ECHO_SECS = 6

local castAt = {}       -- "guid:spellName" -> when we last landed it

local function castKey(spell)
    local g = target.guid
    local u = AA.Unwrap and AA.Unwrap(g) or g
    if type(u) ~= "string" then return nil end
    local nm = spell and spell.name
    if type(nm) ~= "string" then return nil end
    return u .. ":" .. nm
end

-- Did we land this on THIS target within the echo window?
local function justCast(spell)
    local k = castKey(spell)
    if not k then return false end
    local at = castAt[k]
    if type(at) ~= "number" then return false end
    local now = GetTime and GetTime() or 0
    if now - at > DOT_ECHO_SECS then
        castAt[k] = nil
        return false
    end
    return true
end

-- Record a landed cast. Bounded: entries are dropped as they age out above, and
-- the table is cleared wholesale if it ever grows past a sane size, so a long
-- session cannot accumulate one entry per mob killed.
local function noteCast(spell)
    local k = castKey(spell)
    if not k then return end
    local n = 0
    for _ in pairs(castAt) do n = n + 1 end
    if n > 200 then castAt = {} end
    castAt[k] = GetTime and GetTime() or 0
end

-- === OWN-CAST STAMP: THE WAND WAITS FOR THE CAST WE JUST STARTED ===========
--
-- GitHub issue 58 (warlock L14, Silverpine, engine 1.26.2), 2026-11-09.
-- MEASURED (the user's log): within one second `cast Immolate -> cast Shoot ->
-- cast Corruption`, and `cast Drain Soul -> cast Shoot -> cast Corruption`;
-- Immolate and Corruption were recast every ~6 s on a mob that never died, so
-- the DoTs never stuck, and Shoot was re-issued every 2-6 s. MEASURED (the
-- owner): with wand Shoot turned OFF the rotation is normal.
--
-- !! THE MECHANISM IS UNCONFIRMED. Nobody has probed it live. Two candidates:
--   (a) `player.casting` (the only thing the wand branch asks) reads FALSE for
--       a tick or two after a hard cast has gone out, so Shoot is issued over
--       the DoT and cancels it;
--   (b) something else cancels the DoT and Shoot merely restarts afterwards.
-- This stamp is correct under (a) and harmless under (b): it does not trust the
-- casting read alone. When a rotation cast goes out we remember WHAT, WHEN and
-- HOW LONG it takes, and the wand waits until cast time + a latency allowance
-- has passed, IN ADDITION to the existing casting/channelling guards.
--
-- BOUNDED, so a stale stamp can never starve the wand: the hold is capped
-- (OWN_CAST_CAP), a clock that went backwards drops the stamp, and an early
-- release needs a POSITIVE read -- the casting flag was seen TRUE after the
-- stamp and has since read false (the cast ended). A flag that never read true
-- releases nothing early: a nil/false is a question, not a "finished".
-- An UNREADABLE cast time uses a conservative default; it never skips the hold.
local OWN_CAST_DEFAULT_SECS = 2.5   -- when Spell:CastTime() does not read
local OWN_CAST_CAP = 4              -- longest total hold, whatever is claimed
local OWN_CAST_LATENCY = (C and tonumber(C.CAST_GRACE)) or 0.3   -- framework's grace
local ownCast = { name = nil, at = nil, hold = 0, seen = false, logged = false }

local function noteOwnCast(spell)
    local now = GetTime and GetTime()
    if type(now) ~= "number" then return end
    local ct
    if spell and type(spell.CastTime) == "function" then
        local ok, v = pcall(spell.CastTime, spell)
        if ok and type(v) == "number" and v >= 0 then ct = v end
    end
    if ct == nil then ct = OWN_CAST_DEFAULT_SECS end
    ownCast.name = (spell and spell.name) or "?"
    ownCast.at = now
    ownCast.hold = math.min(ct + OWN_CAST_LATENCY, OWN_CAST_CAP)
    ownCast.seen, ownCast.logged = false, false
end

-- True while our own last cast is still inside its window. Logs (Debug, once per
-- cast) only when the casting read would NOT have held the wand by itself --
-- that line is the live signature of candidate (a).
local function ownCastHeld()
    local at = ownCast.at
    if type(at) ~= "number" then return false end
    local now = GetTime and GetTime()
    if type(now) ~= "number" then return false end
    local age = now - at
    if age < 0 or age >= ownCast.hold then ownCast.at = nil; return false end
    local flag = player.casting == true or player.channeling == true
    if flag then
        ownCast.seen = true
    elseif ownCast.seen then
        ownCast.at = nil            -- positively seen casting, now not: it ended
        return false
    end
    if not flag and not ownCast.logged and AA and AA.Log and AA.Log.Debug then
        ownCast.logged = true
        AA.Log:Debug("Rotation", "wand held: %s cast %.1f s ago", tostring(ownCast.name), age)
    end
    return true
end
-- /OWN-CAST

-- Cast a dot and remember it. Every dot in the priority goes through this, so
-- there is one place that knows a dot was applied.
local DOT_GCD_SECS = 1.6        -- global cooldown (1.5) + a little latency
local dotGcdUntil = 0

local function castDot(spell)
    if not (spell and spell.Cast) then return false end
    if not spell:Cast(target) then return false end
    noteCast(spell)
    noteOwnCast(spell)
    dotGcdUntil = (GetTime and GetTime() or 0) + DOT_GCD_SECS
    return true
end

-- "One dot at a time" (wlc_dot_serial). The previous cast is still going (its cast
-- time) OR the global cooldown it started has not run out. The cooldown read does
-- not catch the GCD of a spell cast a moment ago, so the next dot was sent into it
-- and the client refused it (tester log 2026-11-11: Corruption after Bane of
-- Agony FAILED 4 times out of 4, 0.17 s after issue). BOTH reads are taken every
-- tick: ownCastHeld() has to see the casting flag to know a cast has ended.
local function serialDotHeld()
    local held = ownCastHeld()
    if held then return true end
    local now = GetTime and GetTime()
    return type(now) == "number" and now < dotGcdUntil
end


-- Does this debuff need (re)applying?
local function needs(spell)
    if not spell then return false end
    if not spell:Id() then return false end
    -- WHAT WE JUST CAST BEATS WHAT WE CANNOT SEE. See DOT_ECHO_SECS above: the
    -- aura source is blind on this build, so a nil from dotRemains means "no
    -- information", not "not applied", and acting on it re-dots a live target.
    if justCast(spell) then return false end
    local left = dotRemains(spell)
    if left == nil then return true end
    -- Present, duration unknown. Unit.debuffRemains is `remains(token, id) or 0`
    -- (framework.lua) and so can never answer nil -- 0 is what an untracked aura
    -- reads as. With AA.CombatAuras absent every id read 0, and the old
    -- `0 < dotRefresh()` was true, so Bane of Agony was re-issued every GCD with
    -- nothing below it ever running. Hence: 0 means leave it be.
    if left <= 0 then return false end
    if left >= 900 then return false end        -- up, duration unknown
    return left < dotRefresh()
end

-- "Dots before the wand / filler" (wlc_dots_first): is an enabled dot still to be
-- applied? Bounded per target so a dot that can never land (immune, out of reach)
-- cannot keep the wand off for the whole fight.
local DOTS_FIRST_MAX_SECS = 5
local baneWanted                -- assigned after chosenCurse (see there)
local dotsFirstGuid, dotsFirstSince

local function dotsPending()
    if priorityStyle() == "destruction" then return false end   -- hard-casts first
    if not (target.exists and target.enemy) or target.dead then return false end
    local pending = false
    local function want(key, spell, pure)
        if pending or not enabled(key) then return end
        if not (spell and spell.Known and spell:Known()) then return end
        if pure and not worthDotting() then return end
        if needs(spell) then pending = true end
    end
    if baneWanted() then want("wlc_bane_agony", S.baneAgony, true) end
    want("wlc_corruption", S.corruption, true)
    want("wlc_siphon_life", S.siphonLife, true)
    want("wlc_immolate", S.immolate, false)
    if not pending then dotsFirstGuid, dotsFirstSince = nil, nil; return false end
    local now = GetTime and GetTime() or 0
    local g = target.guid
    if g ~= dotsFirstGuid or not dotsFirstSince then dotsFirstGuid, dotsFirstSince = g, now end
    return (now - dotsFirstSince) < DOTS_FIRST_MAX_SECS
end

-- === THE BAGS: ONE THROTTLED WALK, THREE ANSWERS =======================
--
-- Do we hold a healthstone, which exact item id is it, and how many soul shards
-- have we got? All three come out of the same 52-slot walk, so it happens once
-- every half second instead of three times a tick.
--
-- THREE-VALUED ON PURPOSE: `readable` is false when not one slot could be read,
-- and every caller must treat that as "cannot tell" rather than "none". An
-- unreadable bag treated as empty re-casts Create Healthstone forever -- that is
-- the defect this shape exists to prevent.
--
-- C_Container.GetContainerItemInfo returns a TABLE on this client, not the
-- vanilla tuple (measured, captures/interaction-world.md section 6), so the name
-- is info.itemName rather than a positional return. The record also carries
-- itemID and stackCount -- fields MEASURED live 2026-09-22: hasLoot, hasNoValue,
-- hyperlink, iconFileID, isBound, isFiltered, isLocked, isReadable, itemID,
-- itemName, quality, stackCount.
--
-- BOTH ARE MATCHED BY NAME, NOT BY A HARDCODED ID. The stone comes in ranks
-- (Minor / Lesser / Greater / ...), so an id would be one rank and would go
-- stale the way a spell id does on this client. The walk hands back the ACTUAL
-- itemID of the stone it found, so the use call still addresses an exact item.
--
-- Soul Shard is item 6265 here -- measured, GetItemInfo(6265) == "Soul Shard" --
-- but it is counted by NAME from this same walk, so there is one source of truth
-- and no second API that can disagree with it.
local BAG_CACHE_SECONDS = 0.5
local bagCache, bagCacheAt = nil, -1

local function scanBags()
    local now = (GetTime and GetTime()) or 0
    if bagCache and (now - bagCacheAt) < BAG_CACHE_SECONDS then
        return bagCache
    end

    -- `soul` is the Soulstone, added 2026-09-27, and it rides this same walk for
    -- the reason the walk exists: a fourth answer costs nothing here and a
    -- separate bag scan would triple the work. Matched by NAME like the
    -- healthstone, because it ranks up too (Minor / Lesser / plain / Major).
    local out = { readable = false, shards = 0, stone = nil, soul = nil }
    local CC = C_Container
    if CC and CC.GetContainerNumSlots and CC.GetContainerItemInfo then
        for bag = 0, 4 do
            local ok, slots = pcall(CC.GetContainerNumSlots, bag)
            if ok and type(slots) == "number" then
                for slot = 1, slots do
                    local ok2, info = pcall(CC.GetContainerItemInfo, bag, slot)
                    if ok2 then
                        out.readable = true
                        local nm = type(info) == "table" and info.itemName
                        if type(nm) == "string" then
                            if nm:find("Soul Shard") then
                                -- === A STACK IS NOT ONE SHARD =============
                                --
                                -- Owner, live, 2026-09-27: the rotation "is
                                -- going over the requested number of soul
                                -- shards in settings and not using shadowburn".
                                -- ONE BUG, BOTH SYMPTOMS, and it is this line.
                                --
                                -- tonumber(secret) is NIL on this build, so
                                -- `or 1` turned an unreadable stack of five
                                -- shards into ONE. Every reader then saw a
                                -- count far below the truth:
                                --
                                --   the shard CAP never tripped, so it kept
                                --   making more -- "going over the requested
                                --   number";
                                --   and `shards > wlc_shadowburn_keep` was
                                --   false, so Shadowburn never fired -- "not
                                --   using shadowburn".
                                --
                                -- AA.UnwrapNum launders a Secret Value
                                -- properly. The fallback is now 1 only when the
                                -- stack size is genuinely absent, which for an
                                -- item that IS in the bag means a single shard
                                -- -- the one case where 1 is the right answer.
                                local n = AA.UnwrapNum and AA.UnwrapNum(info.stackCount)
                                            or tonumber(info.stackCount)
                                out.shards = out.shards + (n or 1)
                            elseif nm:find("Healthstone") and not out.stone then
                                out.stone = {
                                    id   = tonumber(info.itemID),
                                    name = nm,
                                }
                            elseif nm:find("Soulstone") and not out.soul then
                                out.soul = {
                                    id   = tonumber(info.itemID),
                                    name = nm,
                                }
                            end
                        end
                    end
                end
            end
        end
    end

    bagCache, bagCacheAt = out, now
    return out
end

-- Force the next scanBags() to walk the bags again. Called after we spend
-- something, so a stale cache cannot claim we still hold it.
local function invalidateBags() bagCacheAt = -1 end

-- true / false / nil, nil meaning the bags could not be read.
local function hasHealthstone()
    local bags = scanBags()
    if not bags.readable then return nil end
    return bags.stone ~= nil
end

-- Same three-valued contract for the Soulstone. nil is NOT "you have none":
-- treating it as none would re-cast Create Soulstone, and every cast of that
-- spends a soul shard.
local function hasSoulstone()
    local bags = scanBags()
    if not bags.readable then return nil end
    return bags.soul ~= nil
end

-- Soul shards held, or nil when the bags could not be read. Callers must not
-- turn that nil into a number.
local function shardCount()
    local bags = scanBags()
    if not bags.readable then return nil end
    return bags.shards
end

-- === USING AN ITEM =====================================================
--
-- EXACTLY THE WAY RETAIL DOES IT (owner, 2026-09-22: "how does retail use
-- items... it should be the same way"). Retail's engine calls
-- aa/ported/utils/Spell.lua:3794 / :3913:
--
--     UseItemByName(item.id or item.name, <target pointer or "">)
--
-- and that is the call below. TWO ARGUMENTS -- the empty string is the
-- no-target form, not a placeholder to be tidied away.
--
-- This works on Classic only because aa/core/engine_host.lua rebinds
-- LN.protected.UseItemByName at load. The vendored binding (aa/ported/lock/n.lua:375)
-- uses Unlock's STRING form against a flat global, and _G.UseItemByName does not
-- exist on 1.60 -- only C_Item.UseItemByName does -- so it threw inside [NnLua]
-- and used nothing. The host seam rebinds it to Unlock(C_Item.UseItemByName, ...),
-- the function-reference form n.lua uses everywhere else. See that block for the
-- four-arm measurement.
--
-- THE POINT OF FIXING IT THERE RATHER THAN HERE is that no call site needs to
-- know. This file, drink.lua, trinket.lua and the AA.Item path all keep calling
-- the same protected name with retail's shape, and no line carries its own
-- Unlock.
local function useItemById(id)
    if type(id) ~= "number" then return false end
    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    if not (P and P.UseItemByName) then return false end
    local fired = false
    pcall(function()
        P.UseItemByName(id, "")
        fired = true
    end)
    return fired
end

-- Swallow a healthstone.
--
-- GATED ON THE REAL ITEM COOLDOWN, not on health alone. The stone shares a
-- cooldown with health potions, and re-issuing `/use` into that cooldown does
-- nothing while making the rotation look like it is trying. C_Item.GetItemCooldown
-- returns start, duration, enable as three values on this client; the bare global
-- GetItemCooldown is nil here, so it has to be the C_Item one.
--
-- The local throttle on top of that is NOT redundant. The cooldown does not
-- appear in the same frame as the use, so without it the next several ticks
-- would each fire another `/use` and eat the whole stack the instant we crossed
-- the line.
local lastStoneUseAt = -1

local function useHealthstone()
    if not enabled("wlc_use_healthstone") then return false end

    -- An unreadable health value is NOT an emergency. player.hp is a percentage
    -- and the framework returns 0 from it when the maximum cannot be read, which
    -- would otherwise read as "about to die" and burn the stone on the first
    -- unreadable tick. hpMax > 0 is what separates the two.
    local hp = player.hp
    if type(hp) ~= "number" or player.hpMax <= 0 then return false end

    -- A BAND, NOT A CEILING (owner, 2026-09-22: "healthstone needs a 2 thumb
    -- slider for what HP range to use it"). The high thumb is the trigger --
    -- do not waste the stone at 70%. The low thumb is a floor: below it you are
    -- being hit harder than the stone heals and it is not going to save you.
    --
    -- THE FLOOR HAS A REAL COST AND IT IS NOT OBVIOUS: a single big hit can take
    -- you from ABOVE the high thumb to BELOW the low one in one tick, and the
    -- stone is then skipped entirely. That is the trade a band makes. Drop the
    -- low thumb to 0 to get the old single-threshold behaviour back.
    local lo = number("wlc_healthstone_hp_min", 15)
    local hi = number("wlc_healthstone_hp_max", 40)
    if hp < lo or hp > hi then return false end

    local stone = scanBags().stone
    if not (stone and stone.id) then return false end

    local now = (GetTime and GetTime()) or 0
    if (now - lastStoneUseAt) < 3 then return false end

    -- C_Item is indexed BEFORE the pcall, so it has to be checked first: a nil
    -- namespace would throw outside the protection, not inside it. It exists on
    -- both clients today; this is the cheap version of not relying on that.
    local cd = C_Item and C_Item.GetItemCooldown
    if cd then
        local ok, start, duration = pcall(cd, stone.id)
        if ok and type(start) == "number" and type(duration) == "number"
            and duration > 0 and (start + duration - now) > 0 then
            return false
        end
    end

    if not useItemById(stone.id) then return false end
    lastStoneUseAt = now
    invalidateBags()
    return true
end

-- === THE SOULSTONE: A DEATH THAT COSTS A SHARD INSTEAD OF A CORPSE RUN ==
--
-- The level-20 guide's own advice is to have one up before a pull ("Create
-- Soulstone on the healer before the pull.. While it won't prevent a wipe, it
-- will significantly speed up recovery"). Solo it is better than that: it is the
-- difference between dying and running back from a graveyard, for one shard.
--
-- IS IT ALREADY ON ME? Two independent answers, both required, because neither
-- is trustworthy alone:
--
--   * THE BUFF. player.buffs is readable OUT OF COMBAT on this client (measured
--     30329 permitted / 0 refused out of combat, against 0 / 1813 in combat), and
--     this branch only ever runs out of combat. It answers nil when the scan is
--     refused and CAN answer a list without names when it falls back to
--     AA.CombatAuras, so a "no" from it is not proof.
--   * A TIME THROTTLE. The buff lasts 30 minutes, so re-applying at most every
--     `wlc_soulstone_minutes` bounds the waste at one stone per interval even if
--     the buff read is useless.
--
-- Matched by NAME ("Minor Soulstone" / "Lesser Soulstone" / ...) for the same
-- reason the healthstone is: the item ranks up and an id would be one rank.
local function soulstoneBuffUp()
    local list = player.buffs
    if type(list) ~= "table" then return nil end
    for i = 1, #list do
        local entry = list[i]
        local nm = type(entry) == "table" and entry.name
        if type(nm) == "string" and nm:find("Soulstone") then return true end
    end
    return false
end

local lastSoulstoneUseAt = -1

local function useSoulstone()
    if not enabledOff("wlc_soulstone_use") then return false end
    local mins = number("wlc_soulstone_minutes", 25)
    if mins <= 0 then return false end

    -- POSITIVELY UP -> nothing to do. nil (cannot tell) falls through to the
    -- throttle, which is what stops "cannot tell" from becoming a stone a tick.
    if soulstoneBuffUp() == true then return false end

    local soul = scanBags().soul
    if not (soul and soul.id) then return false end

    local now = (GetTime and GetTime()) or 0
    if lastSoulstoneUseAt > 0 and (now - lastSoulstoneUseAt) < (mins * 60) then
        return false
    end

    -- The item's own cooldown, read the same way the healthstone reads it.
    -- C_Item.GetItemCooldown is the only form on this client (the bare global is
    -- nil), and it is indexed before the pcall so a nil namespace cannot throw
    -- outside the protection.
    local cd = C_Item and C_Item.GetItemCooldown
    if cd then
        local ok, start, duration = pcall(cd, soul.id)
        if ok and type(start) == "number" and type(duration) == "number"
            and duration > 0 and (start + duration - now) > 0 then
            return false
        end
    end

    if not useItemById(soul.id) then return false end
    lastSoulstoneUseAt = now
    invalidateBags()
    return true
end

-- Are we short of soul shards?
--
-- Owner, 2026-09-22: keep ONE shard at all times. The shard is what Create
-- Healthstone spends -- MEASURED, not assumed: at zero shards
-- IsSpellUsable(6201) is false while the Shadow Bolt control reads true, so the
-- reagent is real on this build.
--
-- An unreadable bag is NOT a deficit. Guessing "we are short" would channel
-- Drain Soul on every execute-range mob forever.
local function shardsWanted()
    local have = shardCount()
    if have == nil then return false end
    return have < number("wlc_shard_target", 1)
end

-- Does the QUEST GUIDE want shards right now (RXP-42)? aa/systems/warlock_quest.lua
-- answers true only while a guide step collects Soul Shards, the count is
-- definitely short and a bag slot is free. Anything else -- false, nil (a
-- question), no module, a throw -- is "no": the rotation behaves exactly as it
-- did before. Read through _G.AA so a missing module costs nothing.
local function questWantsShards()
    local W = AA and AA.WarlockQuest
    if type(W) ~= "table" or type(W.WantsShards) ~= "function" then return false end
    local ok, v = pcall(W.WantsShards, W)
    return ok and v == true
end

-- Do we have a live imp?
--
-- AA.player.pet is the BOOLEAN false on this client, not a table, so the
-- engine's own pet field cannot be trusted -- that is what made an earlier cut
-- re-summon the imp on every single tick. C.pet reads the client directly.
local function hasPet()
    return pet.exists and not pet.dead
end

-- Summon holds the feet (issue 29): see the out-of-combat block in advance().
local SUMMON_HOLD = 3
local SUMMON_MOVE_WAIT = 4        -- s the summon waits for the feet to stop
local SUMMON_EPISODE_MAX = 15     -- s of holding the feet for ONE missing pet, then give up
local SUMMON_BACKOFF = 45         -- s without holding after giving up
-- A summon whose cast bar has just ended has not produced its pet yet (UNIT_PET lands a
-- round trip later). Re-casting in that gap is the second summon of issue #61 (and a
-- second Soul Shard for the Voidwalker).
local SUMMON_ARRIVE_GRACE = 2
local summonMovingSince, summonEpisodeSince, summonBackoffUntil, summonCastSeenAt
local function summonHoldFeet()
    if AA.movementLocked then return end
    if type(AA.controlMovement) == "function" then pcall(AA.controlMovement, SUMMON_HOLD) end
end

-- A CAST THAT NEEDS THE FEET STILL, for the stones (Create Healthstone / Soulstone).
-- The framework refuses a hard cast while moving, so something has to stop the
-- walk or the stone is never made. Returns "cast" (standing still: go), "wait"
-- (the feet were stopped, or a cast is in flight: take the tick) or "skip"
-- (not castable, or backing off). One episode holds the feet for STAND_EPISODE_MAX
-- seconds at most, then the key backs off STAND_BACKOFF seconds -- the lesson of
-- issue 40: a hold taken for a cast that cannot happen froze the character.
local STAND_EPISODE_MAX, STAND_BACKOFF = 12, 45
local standState = {}
local function standStillFor(key, spell)
    local t = GetTime and GetTime() or 0
    local st = standState[key]
    if not st then st = {}; standState[key] = st end
    if st.backoffUntil and t < st.backoffUntil then return "skip" end
    if not (spell:Known() and spell:Castable(player)) then st.since = nil; return "skip" end
    st.since = st.since or t
    if t - st.since > STAND_EPISODE_MAX then
        st.since, st.backoffUntil = nil, t + STAND_BACKOFF
        if AA.Log then
            AA.Log:Warn("Rotation", "%s has not been cast for %ds; not stopping for it again for %ds.",
                tostring(key), STAND_EPISODE_MAX, STAND_BACKOFF)
        end
        return "skip"
    end
    if player.casting then return "wait" end
    if player.moving == true then
        if AA.movementLocked then return "wait" end
        if type(AA.controlMovement) == "function" then pcall(AA.controlMovement, 3) end
        return "wait"
    end
    return "cast"
end

-- Is Life Tap allowed right now?
--
-- THE HEALTH BAND AND THE MANA TRIGGER ANSWER DIFFERENT QUESTIONS. The band says
-- it is SAFE to pay health; the trigger says it is WORTH paying. Both must hold,
-- and the band is a genuine two-sided test -- the high thumb stops a full-health
-- top-up loop out of combat, the low thumb stops us killing ourselves for a
-- Shadow Bolt.
--
-- hp and mana are laundered by the framework (UnitHealth is a SECRET number on
-- this client and arithmetic on one throws), but an unreadable value still
-- arrives as a non-number. That must NOT be treated as "in band": a nil is a
-- question, not permission to spend health. So it refuses instead.
local function lifeTapAllowed()
    if not enabled("wlc_lifetap") then return false end
    local hp, mana = player.hp, player.mana
    if type(hp) ~= "number" or type(mana) ~= "number" then return false end
    local lo = number("wlc_lifetap_hp_min", 50)
    local hi = number("wlc_lifetap_hp_max", 95)
    if hp < lo or hp > hi then return false end
    return mana < number("wlc_lifetap_mana", 30)
end

-- === WHO IS ATTACKING US ===============================================
--
-- Owner, 2026-09-22: "only use auto face when i am being attacked" and "we
-- should auto attack IF myself or anyone in my party is being attacked".
--
-- BOTH QUESTIONS NEED THE SAME ANSWER -- which hostile is currently targeting
-- me or one of my party -- so it is computed once here and used by both.
--
-- READ FROM NAMEPLATES, because they are the only thing on this client that
-- hands out a real UNIT TOKEN for an arbitrary nearby mob. Object-manager
-- entries carry guid and pointer but no token and no target field (fields
-- enumerated live), and ObjectTarget does not exist here (measured, nil), so
-- there is no way to ask an OM entry who it is hitting. With a token, the plain
-- APIs answer it: UnitIsUnit(<token>target, "player") and UnitThreatSituation.
--
-- MEASURED LIVE 2026-09-22 while a mob was on him:
--   nameplate3  Harvest Watcher  canAttack=true  targetIsMe=false  threat=0
--   nameplate4  Harvest Watcher  canAttack=true  targetIsMe=true   threat=3
--
-- THE FIELD IS `unitToken` ON THIS CLIENT, not retail's `namePlateUnitToken` --
-- that one is nil here, which is why the first version of this probe enumerated
-- three plates and reported nothing at all. Both names are read below so the
-- same code works on either.
local function platesReadable()
    -- Nameplates can be switched OFF, and then "no plates" means "cannot tell",
    -- NOT "nothing is attacking me". Getting that backwards would suppress
    -- facing permanently and the rotation would look dead with no error. The
    -- CVar is what separates the two.
    local v
    pcall(function() v = GetCVar and GetCVar("nameplateShowEnemies") end)
    return v == "1" or v == 1
end

local function plateTokens()
    local out = {}
    local NP = C_NamePlate
    if not (NP and NP.GetNamePlates) then return out end
    local ok, plates = pcall(NP.GetNamePlates)
    if not ok or type(plates) ~= "table" then return out end
    for i = 1, #plates do
        local plate = plates[i]
        if type(plate) == "table" then
            local t = rawget(plate, "unitToken")
                or rawget(plate, "namePlateUnitToken")
            if type(t) == "string" then out[#out + 1] = t end
        end
    end
    return out
end

-- The units worth defending: me, and the party if the user wants it.
local function defendTokens()
    local out = { "player" }
    -- THE PET IS DEFENDED TOO (issue 35: "just standing around IDLEing, expected
    -- it to attack mobs or assist the Imp"). A mob the Imp pulled targets the
    -- IMP, not me, so findAttacker found nothing, engageMob stayed nil and the
    -- tick returned with a live fight going on beside us. A mob on ME still
    -- wins (findAttacker returns it at once); the pet only adds a fallback.
    if hasPet() then out[#out + 1] = "pet" end
    if not enabled("wlc_engage_party") then return out end
    -- Group size comes from the framework (laundered); unreadable reads as solo.
    local n = C.GroupSize() or 0
    if n > 1 then
        local members = n - 1
        if members > 4 then members = 4 end
        for i = 1, members do out[#out + 1] = "party" .. i end
    end
    return out
end

-- Find a hostile that is attacking one of `tokens`.
--
-- Returns  token, true   -- found one, and we could see
--          nil,   true   -- nothing is attacking, and we could see
--          nil,   false  -- CANNOT TELL (nameplates off / unreadable)
--
-- The third case is the one that matters. Callers must not collapse it into
-- "nothing is attacking me": that is the nil-is-an-answer trap, and here it
-- would freeze the rotation by refusing every turn.
local function findAttacker(tokens)
    if not platesReadable() then return nil, false end
    local plates = plateTokens()
    local fallback
    for i = 1, #plates do
        local t = plates[i]
        local hostile, dead = false, true
        pcall(function()
            hostile = UnitCanAttack("player", t) and true or false
            dead = UnitIsDead(t) and true or false
        end)
        -- NEVER A GREY MOB. The rule AND its toggle live in the framework
        -- (Classic.MayTarget, backed by Settings -> Combat) rather than here:
        -- it is bot-wide policy, not a warlock preference, and duplicating it
        -- per rotation is how six bundles end up disagreeing about it.
        if hostile and not dead and C.MayTarget(t) then
            for j = 1, #tokens do
                local onUs = false
                pcall(function()
                    onUs = UnitIsUnit(t .. "target", tokens[j]) and true or false
                end)
                if onUs then
                    -- SOMETHING ON ME OUTRANKS SOMETHING ON A PARTY MEMBER.
                    -- Returning immediately rather than collecting a "best" is
                    -- the whole priority: my own survival first, and only then
                    -- whatever is chewing on somebody else.
                    if tokens[j] == "player" then return t, true end
                    fallback = fallback or t
                end
            end
        end
    end
    return fallback, true
end

-- Is anything attacking ME specifically? true / false / nil, nil meaning the
-- nameplates could not answer.
local function beingAttacked()
    local mob, sawAnything = findAttacker({ "player" })
    if not sawAnything then return nil end
    return mob ~= nil
end

-- === THE FACING SEAM ===================================================
--
-- aa/classic/framework.lua calls Classic.ShouldFace before it turns the player,
-- and only an explicit `false` stops the turn. So this returns:
--
--   false  only when the toggle is ON and we POSITIVELY know nothing is on us
--   nil    when the toggle is off, or when we could not tell
--
-- meaning every uncertain case keeps the old always-face behaviour and the
-- rotation cannot silently stall.
--
-- IT IS A GLOBAL SEAM on the shared Classic table, so the last Classic bundle
-- loaded wins. That is acceptable because the gate reads THIS bundle's toggle at
-- call time: switch "only face when attacked" off and it returns nil, which is
-- indistinguishable from the seam never having been installed.
C.ShouldFace = function()
    if not enabled("wlc_face_when_attacked") then return nil end
    local attacked = beingAttacked()
    if attacked == nil then return nil end
    if attacked then return true end
    return false
end

-- === RESPECTING A MANUAL TARGET CLEAR ==================================
--
-- Owner, 2026-09-22: "if i want to run away from an enemy attacking me, bot
-- wants to stop and fight, need to make sure if i try to remove target it lets
-- me".
--
-- This is a defect the engage branch INTRODUCED. Engage re-acquires whatever is
-- hitting you on the very next tick, so pressing Escape cleared the target and
-- the bot put it straight back -- about a tenth of a second later. Fleeing was
-- impossible by construction.
--
-- TELLING A MANUAL CLEAR FROM A NATURAL ONE, without an event handler:
--
-- When a mob dies the target does NOT vanish -- it stays selected as a corpse,
-- so `target.dead` goes true first and only later does the unit disappear. A
-- player pressing Escape clears a target that was ALIVE. So the discriminator
-- is what the target looked like on the tick before it went away:
--
--   had a target, now none, and it was DEAD last tick   -> natural, ignore
--   had a target, now none, and it was ALIVE last tick  -> the player did it
--
-- Switching to a different mob is neither: the guid changes rather than going
-- nil, so nothing is suppressed and the "do not steal a target you already
-- have" rule below covers it instead.
local manualClearAt, prevGuid, prevDead = -1, nil, false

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
    -- ISSUE 84: `distance` is the object manager's (looked up by guid); when that
    -- lookup misses it reads 999 and a live hostile 7 yd away was "not close" --
    -- the tick fell into the out-of-combat block (it cast Demon Skin at a target
    -- it never attacked). The same answer measured from the two positions (the
    -- target's TOKEN pointer, reaches taken off) is asked before giving up; it
    -- reads 999 too when it cannot be measured, so nothing is invented.
    if not (type(d) == "number" and d < 999) then
        local ok, d2 = pcall(function() return target.distanceTo(player) end)
        d = ok and d2 or nil
    end
    return type(d) == "number" and d < 999 and d <= OPEN_RANGE_YD
end

local function noteTargetChange()
    local cur = (target.exists and target.guid) or nil
    if prevGuid and not cur and not prevDead then
        manualClearAt = (GetTime and GetTime()) or 0
    end
    prevGuid = cur
    prevDead = (target.exists and target.dead) or false
end

local function engageSuppressed()
    local secs = number("wlc_engage_respect_clear", 5)
    if secs <= 0 then return false end
    local now = (GetTime and GetTime()) or 0
    return (now - manualClearAt) < secs
end

-- === THE PET'S TORMENT ==================================================
--
-- Owner, 2026-09-22: "i want to start using Torment from my void walker if I am
-- using the void walker pet".
--
-- DRIVEN FROM THE PET ACTION BAR, BY SLOT. Torment does not resolve through
-- ClassicSpells at all -- measured, chain=nil and id=nil, the same as the
-- Metamorphosis pair -- so there is no name to bind. Addressing the SLOT is
-- also rank-proof: Torment ranks up (3716 / 7809 / 7810 / 7811) and the bar
-- always carries whichever rank the pet currently has, so nothing here goes
-- stale as the character levels.
--
-- IT IS AN AUTOCAST, NOT A CAST WE ISSUE. Measured live with the Voidwalker
-- out: slot 4, spellID 3716, autoCastAllowed=true, autoCastEnabled=true. The
-- pet casts it on its own; re-issuing it per tick would fight the pet's own AI
-- and the global cooldown for nothing. So this only ensures the toggle MATCHES
-- what the user asked for -- it turns autocast on, or off, and otherwise leaves
-- the pet alone.
--
-- VOIDWALKER ONLY, as asked. The Imp has Firebolt in that slot instead, so
-- matching on the NAME rather than the slot number is what keeps this from
-- toggling the wrong ability when the pet changes.
local function petActionSlot(want)
    if type(GetPetActionInfo) ~= "function" then return nil end
    for i = 1, (NUM_PET_ACTION_SLOTS or 10) do
        local ok, name, _, _, _, autoAllowed, autoOn = pcall(GetPetActionInfo, i)
        if ok and name == want then
            return i, (autoAllowed and true or false), (autoOn and true or false)
        end
    end
    return nil
end

-- What the pet family we have out is actually called. Its OWN reader because
-- four separate branches ask it and the pet NAME is useless -- names are
-- randomly generated (measured: UnitName("pet") -> "Zepnar" on an Imp).
--
-- IT IS A LOCALISED STRING. Every comparison against it in this file ("Voidwalker",
-- "Imp", "Succubus", "Incubus", "Felhunter") is therefore an enUS test, no
-- different from the pet-bar ability names petSlotNamed matches. That is stated
-- here rather than glossed, because the earlier comments claimed the family read
-- "cannot be defeated by a locale" and only the first half of that is true: it
-- beats a random NAME, not a translation. Every consumer fails open on a
-- non-match, so a non-enUS client loses the family gate rather than misfiring.
local function petFamily()
    local family
    pcall(function() family = UnitCreatureFamily("pet") end)
    if AA.Unwrap then family = AA.Unwrap(family) end
    if type(family) ~= "string" then return nil end
    return family
end

-- === DOES THE TARGET ACTUALLY HAVE A MANA BAR? =========================
--
-- ADDED 2026-09-27. Two branches asked `target.powerMax > 0` and called the
-- answer "has a mana bar". It is not: aa/classic/framework.lua:460 is
-- `Unit.powerMax(u) return safeNum(UnitPowerMax, u.token) or 0 end`, and
-- UnitPowerMax with NO powerType argument returns the max of whichever power the
-- unit currently uses -- so a rage, energy or focus mob answers > 0 too. The two
-- call sites were therefore wrong in the two ways that matter:
--
--   * autoCurse picked Curse of Tongues (60% slower CASTS) against a melee mob,
--     which is a wasted global AND displaces Curse of Weakness, the right answer;
--   * Drain Mana -- a CHANNEL, the dangerous half of that branch -- was started
--     against a target with no mana at all and returned nothing for its whole
--     duration.
--
-- UnitPowerType's first return is the power ENUM; 0 is mana. That is the actual
-- question. The sibling priest bundle written in the same wave already does it
-- this way (aa/rotations/advanced/priest/leveling/aa-classic/actor.lua,
-- targetUsesMana) for Mana Burn, which is the same channel-on-a-mana-bar problem.
--
-- UNREADABLE STAYS TRUE, which is the fail-open rule the rest of this file
-- follows: an unreadable power TYPE must not silently disable a toggle the user
-- switched on. A zero powerMax is still a hard false -- there is no bar at all,
-- so there is nothing to slow and nothing to drain. Note powerMax is laundered
-- to 0 for "cannot read", so that case falls out here as false rather than
-- reaching the type read; that is deliberate, because both the curse and the
-- channel are better skipped than spent on a guess.
local function targetUsesMana()
    if target.powerMax <= 0 then return false end
    -- The power type now comes from the framework (target.powerType, laundered
    -- there; nil = the client would not say), failing open exactly as before.
    local kind = target.powerType
    if type(kind) ~= "number" then return true end
    return kind == 0
end

-- === ONE AUTOCAST MANAGER FOR EVERY DEMON ==============================
--
-- GENERALISED FROM manageTorment 2026-09-27. Torment was the only pet ability
-- the bundle touched, and the mechanism it proved -- find the ability by NAME on
-- the pet bar, toggle autocast when it does not match the box -- applies
-- unchanged to every other autocastable pet ability. None of them resolve
-- through ClassicSpells (measured: Torment, Suffering, Firebolt, Sacrifice all
-- answer chain=nil), so the bar is the only authority and it always carries
-- whichever RANK the pet currently has.
--
-- THE `want` IS A CLOSURE ROUND A LITERAL KEY, not a key stored in the table.
-- `setting(row.key, ...)` would read the setting perfectly well and hide it from
-- tools/check_bijection.py, which can only see literal names at call sites --
-- and a setting the gate cannot see is how this project ships a dead box.
local PET_AUTOCAST = {
    Voidwalker = {
        { name = "Torment", want = function() return enabled("wlc_torment") end },
        -- AoE taunt. OFF by default: it grabs everything nearby, which is
        -- exactly what you do NOT want while levelling past a camp.
        { name = "Suffering", want = function() return enabledOff("wlc_pet_suffering") end },
    },
    Imp = {
        { name = "Firebolt", want = function() return enabled("wlc_pet_autocast_damage") end },
        -- Party-wide Stamina. Free, permanent, and switched off by default by
        -- the client on a fresh summon often enough to be worth asserting.
        { name = "Blood Pact", want = function() return enabled("wlc_pet_blood_pact") end },
    },
    Succubus = {
        { name = "Lash of Pain", want = function() return enabled("wlc_pet_autocast_damage") end },
    },
    -- WoW Forever's other half of the level-20 demon. Same ability set.
    Incubus = {
        { name = "Lash of Pain", want = function() return enabled("wlc_pet_autocast_damage") end },
    },
    Felhunter = {
        -- A free interrupt on a 24s cooldown, cast by the pet's own AI. The
        -- single best reason to bring a Felhunter at 30.
        { name = "Spell Lock", want = function() return enabled("wlc_pet_spell_lock") end },
    },
}

-- Flip the autocast on one pet action slot.
--
-- TogglePetAutocast(slot) IS THE ONLY ONE THAT WORKS HERE.
--
-- The obvious choice was the explicit pair, because a toggle flips whatever
-- is there and an explicit call cannot be driven the wrong way by a stale
-- read. MEASURED 2026-09-22 with the Voidwalker out and Torment in slot 4:
--
--   DisableSpellAutocast(4)          pcall ok, autoOn true -> true   NO-OP
--   TogglePetAutocast(4)             pcall ok, autoOn true -> FALSE  WORKS
--
-- The first returns cleanly and does nothing, which is exactly the shape
-- that ships a dead feature -- the same trap as UseItemByName. (The WoW API
-- takes a spell NAME for Enable/DisableSpellAutocast and a pet action SLOT
-- for TogglePetAutocast; the slot was being passed to the name-based call.)
--
-- The stale-read worry the explicit pair was meant to solve is handled by
-- the `want ~= on` guard in the caller plus the fact that this runs every
-- tick: if a flip ever lands the wrong way round, the next tick reads the
-- new state and corrects it. It is self-correcting rather than one-shot.
local function setPetAutocast(slot)
    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    if not (P and P.TogglePetAutocast) then return end
    pcall(P.TogglePetAutocast, slot)
end

-- Make every autocast this pet family owns match the boxes in gui.lua. Cheap:
-- one pet-bar walk per named ability, and it only calls the protected toggle
-- when the bar disagrees with the setting.
local function managePetAutocast()
    if not hasPet() then return end
    -- The family read is the gate, not the pet's name: names are random.
    local rows = PET_AUTOCAST[petFamily() or ""]
    if not rows then return end

    for i = 1, #rows do
        local row = rows[i]
        local slot, allowed, on = petActionSlot(row.name)
        -- `allowed` false means this ability cannot be autocast at all (or the
        -- bar could not be read). Either way there is nothing to assert.
        if slot and allowed then
            local want = row.want() and true or false
            if want ~= on then setPetAutocast(slot) end
        end
    end
end

-- === WHICH DEMON TO SUMMON =============================================
--
-- A TABLE, not a chain of ternaries: the two-pet version was
-- `(want == "void") and S.summonVoid or S.summonImp`, which silently turns every
-- unrecognised value into the imp. That is still the fallback, but stated once
-- instead of hidden in operator precedence -- and a ternary chain is exactly
-- where that idiom starts picking the wrong demon once there are five.
--
-- === TWO THINGS THE LEVEL-20 GUIDE CHANGES HERE ========================
--
-- Wowhead's level-20 Affliction overview (read 2026-09-27) is blunt about the
-- pets, and it disagrees with this bundle's old default:
--
--   * "It appears that the Imp has moved back a bit. Instead of dealing a lot of
--     damage at lower levels, it now seems to do less damage and goes OOM
--     quickly" -- so the Imp is the WEAKEST of the three on this build, not the
--     safe default it is on retail's timeline.
--   * "at level 20 we can obtain our third demon, the Succubus, which deals
--     considerably more damage and makes her an excellent pet, since her high
--     DPS lets her hold threat herself", and the guide's own rotation opens
--     "Send in Succubus".
--   * The Voidwalker "can actually maintain threat" from 10, with rank 2 of
--     Torment at 20.
--
-- The stored default is still "imp" and is NOT silently changed -- a default
-- that moves under an existing user is worse than a default they disagree with.
-- What is new is AUTO, which encodes the guide: bring the best damage pet that
-- can hold its own threat, and fall back down the list as levels allow.
--
-- INCUBUS IS THE SAME CHOICE AS SUCCUBUS. The authority lists Summon Incubus
-- {20,713} beside Summon Succubus {20,712}: a character gets one of the pair,
-- not both, so "succ" tries whichever :Known() confirms. Without the fallback,
-- half of all characters would pick Succubus and summon nothing for ever.
local function knownDemon(...)
    local n = select("#", ...)
    for i = 1, n do
        local spell = select(i, ...)
        if spell and spell:Known() then return spell end
    end
    return nil
end

local function chosenDemon()
    local want = setting("wlc_pet", "imp")

    -- AUTO: best damage first, then the tank, then the imp. Each step is gated
    -- on :Known(), so this walks DOWN to whatever the character actually has
    -- rather than summoning nothing at level 12.
    if want == "auto" then
        return knownDemon(S.summonSucc, S.summonIncubus,
            S.summonFelhunter, S.summonVoid, S.summonImp)
    end

    -- An explicit pick, with the pair-fallback for the level-20 demon and
    -- nothing else: choosing the Voidwalker at level 8 summons nothing, which is
    -- the honest answer rather than quietly summoning a different pet.
    local demon = ({
        imp   = S.summonImp,
        void  = S.summonVoid,
        succ  = knownDemon(S.summonSucc, S.summonIncubus) or S.summonSucc,
        fel   = S.summonFelhunter,
    })[want] or S.summonImp
    return demon
end

-- === SACRIFICE (Voidwalker) =============================================
--
-- Owner, 2026-09-22: "pet has sacrafice spell which shields me 305 damage, but
-- voidwalker vanishes / dies".
--
-- THE PRICE IS HIGHER THAN THE PET, and that is the whole reason this defaults
-- OFF. Measured at level 16 with an empty shard pouch:
--
--   shards = 0
--   IsSpellUsable(697 Summon Voidwalker) = false
--   IsSpellUsable(688 Summon Imp)        = true      <- control
--
-- So Summon Voidwalker spends a SOUL SHARD on this build while the Imp is free.
-- Sacrificing therefore costs the pet AND a shard to undo, and if the shard
-- pouch is empty when you cast it you are petless until Drain Soul earns one
-- back. A shield is still worth that when the alternative is dying -- but it is
-- the user's call, not a default.
--
-- READ OFF THE PET ACTION BAR, like Torment, and for a stronger reason than
-- convenience. aa/data/classic_beta/spell_data.lua lists a Sacrifice chain
-- (7812 / 19438 / 19440 / 19441 / 19442 / 19443) and it would have been easy to
-- bind rank 1. But that same table lists Torment as 20317/20377/20378/20379
-- while the LIVE pet bar reports 3716 -- so the data's pet-spell ids do not
-- match this client. The bar is the authority, it carries whichever rank the
-- pet actually has, and it needs no hardcoded id at all.
local function petSlotNamed(want)
    if type(GetPetActionInfo) ~= "function" then return nil end
    for i = 1, (NUM_PET_ACTION_SLOTS or 10) do
        local ok, name, _, isToken, _, _, _, spellID = pcall(GetPetActionInfo, i)
        -- isToken marks the built-in commands (Attack / Follow / stances), which
        -- carry no spellID. A real ability is the non-token case.
        if ok and name == want and not isToken then
            return i, tonumber(spellID)
        end
    end
    return nil
end

local function sacrificePet()
    -- enabledOff, NOT enabled. FIXED 2026-09-27. gui.lua ships this box
    -- `default = false` ("DEFAULTS OFF. This is the only branch in the file that
    -- destroys one of your own resources to fire"), but the read here was
    -- `enabled` -- fallback TRUE. aa/core/engine_bridge.lua sets ns.settings = {}
    -- at LoadRotation and only Gui:_declare (aa/core/ui_declarative.lua) materialises
    -- the gui defaults into it, so on any path where gui.lua returns early
    -- (AA.UI:New answering nil, or the class guard) the actor ran with Sacrifice
    -- ON: the pet killed at 20% health, a soul shard owed to get it back, and the
    -- box in the panel unticked the whole time. See the enabledOff header above --
    -- "a rotation that behaves differently from the box the user is looking at is
    -- the worst of both".
    if not enabledOff("wlc_sacrifice") then return false end
    if not player.combat then return false end
    if not hasPet() then return false end

    -- Voidwalker only: it is the only demon with this ability, and matching on
    -- the FAMILY rather than the slot keeps a pet swap from firing something
    -- else that happens to sit in the same place.
    if petFamily() ~= "Voidwalker" then return false end

    local hp = player.hp
    if type(hp) ~= "number" or player.hpMax <= 0 then return false end
    if hp > number("wlc_sacrifice_hp", 20) then return false end

    local slot, spellID = petSlotNamed("Sacrifice")
    if not (slot and spellID) then return false end

    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    if not (P and P.CastSpellByID) then return false end
    local fired = false
    pcall(function()
        P.CastSpellByID(spellID)
        fired = true
    end)
    return fired
end

-- Which curse does the user want on the target?
--
-- ONLY ONE CURSE FITS ON A TARGET, so this is a choice, not two toggles. A
-- dropdown makes the exclusivity visible in the panel; two checkboxes would let
-- the user tick both and watch them overwrite each other every refresh.
-- === AUTO IS THE DEFAULT, AND THE ARITHMETIC SAYS WHY ==================
--
-- Owner, 2026-09-26: "is it possible to select which is the best curse based on
-- what pet we are using and the fight itself?"
--
-- Yes, and the interesting part is that the obvious answer is wrong SOLO.
--
-- Curse of the Elements adds a PERCENTAGE to the shadow and fire damage the
-- target takes. Bane of Agony adds a FLAT amount over 24s. Against a mob that
-- lives ~15s while one levelling warlock does on the order of 600 damage to it,
-- the percentage is worth tens of damage and the flat dot is worth a couple of
-- hundred. Agony wins, and it is not close.
--
-- Elements only overtakes it when the amplification is multiplied across
-- SEVERAL casters -- i.e. in a group. So party size is a real input, not a
-- nicety, and it is the one the naive "always use the debuff curse" answer
-- gets backwards.
--
-- The other two are situational and both are about who is being hit:
--   * Weakness cuts the target's melee. Worth a global only when the damage is
--     landing on YOU -- no pet, a dead pet, or an Imp rather than a Voidwalker.
--   * Recklessness raises the target's damage and drops its armour. Pure
--     upside when a Voidwalker holds it, a liability when you are tanking, and
--     its real draw (mobs stop fleeing) is a preference rather than a dps
--     decision -- so it stays OPT-IN and never auto-selected.
--
-- Returns spell, name, or nil for "no curse is worth a global here".
local function autoCurse()
    -- SHORT FIGHTS GET NOTHING. A curse costs a global and mana; on something
    -- that dies in two casts both are better spent on the casts. worthDotting
    -- already encodes "lives long enough to be worth a damage-over-time", which
    -- is the same question.
    if not worthDotting() then return nil end

    -- === ASK THE MOB WHO IT IS HITTING, NOT THE PET WHAT IT IS ==========
    --
    -- The first cut of this read pet.name and looked for "voidwalker" in it.
    -- That branch was DEAD ON ARRIVAL and measuring it is what found out:
    --
    --     UnitName("pet")           -> "Zepnar"
    --     UnitCreatureFamily("pet") -> "Imp"
    --
    -- Warlock pets get RANDOMLY GENERATED demon names. A Voidwalker is called
    -- something like Kruulmog, never "Voidwalker", so the match could never
    -- succeed on any client in any language and `tanking` was always false.
    --
    -- The deeper mistake was the question. "Which pet is out" is a proxy; what
    -- the curse choice actually turns on is WHO IS TAKING THE DAMAGE -- and a
    -- Voidwalker that has lost aggro is not tanking however it was summoned.
    --
    -- UnitIsUnit("targettarget", ...) asks the mob directly. It is exact, it
    -- needs no name, and -- comparing two unit TOKENS, never a string -- it is
    -- genuinely locale-proof. Measured working on this client the same session.
    --
    -- UNREADABLE LEAVES BOTH FALSE, which falls through to the group/solo
    -- branches below rather than forcing a defensive curse -- the same
    -- fail-open rule the rest of this file follows.
    local petTanking, onMe = false, false
    pcall(function()
        if UnitIsUnit("targettarget", "pet") then petTanking = true end
    end)
    pcall(function()
        if UnitIsUnit("targettarget", "player") then onMe = true end
    end)

    -- === IS IT A CASTER? THE QUESTION THE OLD AUTO NEVER ASKED ==========
    --
    -- ADDED 2026-09-27 with Curse of Tongues (26). A mob with a MANA BAR spends
    -- the fight casting, and against that Weakness -- which cuts melee -- is
    -- close to worthless while Tongues adds 60% to every cast time it makes.
    --
    -- ASK targetUsesMana(), NOT powerMax. FIXED 2026-09-27: this read
    -- `target.powerMax > 0`, which is "has ANY power bar" -- a rage, energy or
    -- focus mob answered yes and was classified as a caster, so Tongues was cast
    -- at a melee mob and displaced Weakness, the correct answer. See the reader's
    -- own header for the UnitPowerMax detail. An unreadable bar is still false
    -- (powerMax launders to 0), so it falls through to the melee answer below --
    -- the worst case is the curse this rotation already chose before today.
    --
    -- IT IS A PROXY, and worth saying so. A mana bar is not proof of casting
    -- (some melee mobs carry one), but it is the only signal readable for an
    -- arbitrary mob before it has cast anything -- UnitCastingInfo only answers
    -- mid-cast, which is too late to be worth a global.
    local caster = targetUsesMana()

    -- IT IS HITTING ME -> slow its casts if it has any, else cut its melee.
    if onMe and not petTanking then
        if caster and S.curseTongues and S.curseTongues:Known() then
            return S.curseTongues, "Curse of Tongues"
        end
        if S.curseWeakness and S.curseWeakness:Known() then
            return S.curseWeakness, "Curse of Weakness"
        end
    end

    -- === THE TARGET'S OWN TYPE, WHICH IS THE OTHER HALF OF THE ASK ======
    --
    -- Owner: "based on what pet we are using AND the fight itself".
    --
    -- UnitCreatureType("target") reads "Humanoid" / "Beast" / "Undead" /
    -- "Elemental" and so on -- measured returning "Humanoid" on this client.
    -- Humanoids and beasts FLEE at low health and pull their friends; undead,
    -- elementals and demons do not.
    --
    -- Recklessness stops the fleeing, and its downside -- the target hits
    -- HARDER -- lands on whoever is tanking. So it is only ever offered when
    -- the PET is holding it, which is precisely the combination of pet and
    -- target the question was about. Still opt-in, because trading incoming
    -- damage for a shorter chase is a preference.
    if petTanking and enabledOff("wlc_curse_runners")
        and S.curseReckless and S.curseReckless:Known() then
        local ct
        pcall(function() ct = UnitCreatureType("target") end)
        if AA.Unwrap then ct = AA.Unwrap(ct) end
        if type(ct) == "string" then
            local t = ct:lower()
            if t:find("humanoid", 1, true) or t:find("beast", 1, true) then
                return S.curseReckless, "Curse of Recklessness"
            end
        end
    end

    -- GROUPED -> ELEMENTS. See the header: the percentage only beats the flat
    -- dot once more than one caster is multiplying it.
    local n = C.GroupSize() or 0    -- framework read; unreadable reads as solo
    if n > 1 and S.curseElements and S.curseElements:Known() then
        return S.curseElements, "Curse of the Elements"
    end

    -- ...AND WHEN IT CANNOT. Curse of the Elements does not resolve on this
    -- build at all: the name is not a key in AA.ClassSpells.WARLOCK, which is
    -- the only table ClassicSpells resolves through (see spells.lua for the
    -- evidence and for why the binding stays). So the branch above is inert
    -- today and AUTO would have had NO group answer.
    --
    -- Tongues is the one that resolves, and against a caster-heavy pull it is
    -- the better of the two anyway -- 60% added cast time on the mob beating on
    -- the group, where Elements adds a percentage to our own shadow and fire.
    if n > 1 and caster and S.curseTongues and S.curseTongues:Known() then
        return S.curseTongues, "Curse of Tongues"
    end

    -- SOLO -> the flat dot. Bane of Agony is applied by the dot block above
    -- rather than here, so returning Elements as a fallback would fight it for
    -- the one curse slot. Nothing is the right answer: the dot block has it.
    if not enabled("wlc_bane_agony") and S.curseElements and S.curseElements:Known() then
        -- ...unless the user turned Agony off, in which case the slot is free
        -- and a smaller gain beats an empty slot.
        return S.curseElements, "Curse of the Elements"
    end
    return nil
end

-- Which curse goes on the target?
--
-- ONLY ONE CURSE FITS ON A TARGET, so this is a choice, not several toggles. A
-- dropdown makes the exclusivity visible in the panel; checkboxes would let the
-- user tick two and watch them overwrite each other every refresh.
local function chosenCurse()
    local want = setting("wlc_curse", "auto")
    if want == "auto" then return autoCurse() end
    if want == "weakness" then return S.curseWeakness, "Curse of Weakness" end
    if want == "recklessness" then return S.curseReckless, "Curse of Recklessness" end
    if want == "elements" then return S.curseElements, "Curse of the Elements" end
    if want == "tongues" then return S.curseTongues, "Curse of Tongues" end
    return nil
end

-- === ESCAPE ARTIST (Gnome racial) ======================================
--
-- Breaks a root. This character is a Gnome -- measured, UnitRace returns
-- "Gnome" -- and Escape Artist is the only movement-impairment break a warlock
-- will ever have.
--
-- CAST BY ID, NOT BY NAME, and that is forced rather than chosen. Escape Artist
-- (20589) does NOT resolve through ClassicSpells: a spellbook walk returns
-- chain=nil / id=nil for it, exactly like Torment and the Metamorphosis pair.
-- There is no name to bind, so this is the one branch in the file that carries
-- a hardcoded id -- acceptable here because a racial has a single rank and no
-- chain to go stale.
--
-- ROOTS ONLY, NOT SNARES, and that is a measured limit rather than an oversight.
-- aa/classic/cc.lua classifies true roots and refuses to classify snares:
--
--   122  Frost Nova        -> state=root   dr=root
--   339  Entangling Roots  -> state=root   dr=root
--   5116 Concussive Shot   -> state=nil    dr=nil
--   1715 Hamstring         -> state=nil    dr=nil
--   3409 Crippling Poison  -> state=nil    dr=nil
--
-- That is correct of the CC module -- a snare is not diminishing-returns crowd
-- control -- but it means there is no honest snare signal to read. The obvious
-- substitute, "run speed is below base", false-positives the moment the owner
-- toggles walk, and firing a 105-second racial because somebody pressed the
-- walk key is worse than not firing it at all. Roots are also the case that
-- actually strands you; a snare only slows you down.
-- === ONE CURSE PER MOB: BANE OF AGONY YIELDS TO THE CHOSEN CURSE ===========
--
-- Bane of Agony IS a curse, and a warlock keeps one curse per mob. The dot block
-- cast Bane and the curse block cast whatever chosenCurse picked (Curse of
-- Weakness when the mob is on me and the pet is not tanking it), so each
-- overwrote the other every few seconds: measured live 2026-12-01 on the GM
-- server, CoW -> Bane -> CoW -> Bane on one Riverpaw Scout. When a DIFFERENT
-- curse is chosen for the target, Bane stands aside there. Multi-dot still puts
-- Bane on the adds, which carry no other curse of ours.
baneWanted = function()
    if not enabled("wlc_bane_agony") then return false end
    local curse = chosenCurse()
    if curse and curse ~= S.baneAgony then return false end
    return true
end

local ESCAPE_ARTIST = 20589

local function escapeArtist()
    if not enabled("wlc_escape_artist") then return false end
    if not player.combat then return false end

    -- player.rooted is the framework's read of the CC module (true / false /
    -- nil). false means "no record, or the record ran out" -- never "definitely
    -- free" -- and nil means the module or the guid was unavailable. That is the
    -- right way round for us: we only ever act on a POSITIVE root, so an unknown
    -- costs us nothing but a root we never saw.
    if player.rooted ~= true then return false end

    -- The racial's own cooldown, read directly: there is no Spell object to ask.
    --
    -- LAUNDERED, AND THE WHOLE READ INSIDE ONE pcall -- the same shape as
    -- Spell:Cooldown, whose comment states it for this exact API:
    -- "C_Spell.GetSpellCooldown returns a table of SECRET numbers and
    -- subtracting one throws". The old form protected only the CALL: it
    -- compared cd.duration and subtracted it outside the pcall, and it indexed
    -- C_Spell.GetSpellCooldown before pcall could run, so a nil C_Spell threw
    -- there too. A throw here escapes into the tick body, where
    -- framework.lua's `pcall(a.fn)` aborts the WHOLE tick -- so a rooted
    -- warlock would cast nothing at all, logged once and then silent.
    if C_Spell and C_Spell.GetSpellCooldown and C and C.num then
        local left = 0
        pcall(function()
            local info = C_Spell.GetSpellCooldown(ESCAPE_ARTIST)
            if type(info) ~= "table" then return end
            local start, dur = C.num(info.startTime), C.num(info.duration)
            if not start or not dur or dur <= 0 or start <= 0 then return end
            local r = (start + dur) - ((GetTime and GetTime()) or 0)
            if r > 0 then left = r end
        end)
        if left > 0 then return false end
    end

    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    if not (P and P.CastSpellByID) then return false end
    local fired = false
    pcall(function()
        P.CastSpellByID(ESCAPE_ARTIST)
        fired = true
    end)
    return fired
end

-- Target something, without stealing a target we already have.
local function targetUnit(token)
    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    if not (P and P.TargetUnit and token) then return false end

    -- A second gate on grey, deliberately belt-and-braces. findAttacker already
    -- filters them, but this is the only function in the file that actually
    -- CHANGES the player's target, so the check belongs here too -- any future
    -- caller gets it for free rather than having to remember.
    if not C.MayTarget(token) then return false end
    local already = false
    pcall(function()
        already = UnitIsUnit("target", token) and true or false
    end)
    if already then return false end
    local ok = false
    pcall(function()
        P.TargetUnit(token)
        ok = true
    end)
    return ok
end


-- === A FEARED TARGET IS NOT CHASED WHILE ANOTHER ENEMY STANDS NEARBY ================
--
-- Tester: "stop trying to chase after feared enemies when there is another enemy nearby that
-- you can attack instead". A feared mob runs blind; the quest engine walks after the held
-- target, so the fix is to MOVE THE TARGET to a hostile that is not running. The decision is
-- AA.TargetPriority.FearSwitch (pure, tools/test_warlock_fear_switch.lua): only a target that
-- reads feared == true (the framework's combat-log trait) ever switches; an unreadable fear
-- state keeps the target (a nil is a question). Candidates come from the nameplates (the only
-- source of unit TOKENS here), through the same MayTarget gate as every other target change.
-- With nobody else near, nothing happens and the existing behaviour stands.
local fearSwitchSaid
local function fearSwitch()
    local TP = AA.TargetPriority
    if not (TP and TP.FearSwitch and platesReadable()) then return false end
    -- NOT target.feared ALONE (live: it chased feared mobs anyway). That trait is the
    -- combat-log record, which misses Death Coil (horror), a fear the log never
    -- showed and a mob running at low health. FleeStop:ReadFeared adds our own fear
    -- cast timer, the flee emote and the heading / distance behaviour.
    local FS = C.FleeStop
    local feared, why
    pcall(function() feared = target.feared end)
    if feared ~= true and FS and FS.ReadFeared then
        local ok, v, w = pcall(FS.ReadFeared, FS, target)
        if ok then feared, why = v, w end
    end
    if feared ~= true then return false end
    local curGuid
    pcall(function() curGuid = target.guid end)
    local others = {}
    local plates = plateTokens()
    for i = 1, #plates do
        local t = plates[i]
        pcall(function()
            if UnitIsUnit("target", t) then return end
            local u = C.Unit(t)
            local e = { token = t }
            e.hostile = UnitCanAttack("player", t) and true or false
            e.attackable = e.hostile and C.MayTarget(t) and true or false
            e.dead = UnitIsDead(t) and true or false
            e.d = u and u.distance or nil
            e.guid = u and u.guid or t
            e.feared = u and u.feared or nil
            if e.feared ~= true and u and FS and FS.ReadFeared then
                local okR, v = pcall(FS.ReadFeared, FS, u)
                if okR and v == true then e.feared = true end
            end
            others[#others + 1] = e
        end)
    end
    local pick = TP.FearSwitch({ guid = curGuid, feared = true }, others)
    if not pick then return false end
    if targetUnit(pick.token) then
        local nm
        pcall(function() nm = UnitName(pick.token) end)
        if fearSwitchSaid ~= pick.guid then
            fearSwitchSaid = pick.guid
            if AA.Log then
                AA.Log:Info("Rotation", "target feared (%s): switching to %s (%.0f yd) instead of chasing it",
                    tostring(why or "log"), tostring(nm or "?"), pick.d or -1)
            end
        end
        return true
    end
    return false
end
-- THIS BUNDLE'S OWN SWITCHES for the spells on AA.FleeStop's lists
-- (aa/systems/flee_stop.lua): a spell switched off in this panel stays off
-- when the target runs. A spell with no switch here is allowed.
local FLEE_SWITCH = { Shoot = "wlc_wand" }
local function fleeAllow(name)
    local key = FLEE_SWITCH[name]
    if key == nil then return true end
    return enabled(key)
end

-- === MULTI-DOT: KEEP THE DOTS ON MORE THAN ONE MOB =========================
--
-- Owner, 2026-12-01: "a slider with how many mobs we should apply DoTs to".
-- Slider wlc_multidot_count counts the CURRENT TARGET as one, so 1 (the default)
-- is the old single-target behaviour and this whole block returns at once.
--
-- ONLY MOBS ALREADY FIGHTING US. A candidate must be hostile, alive, MayTarget,
-- in combat AND either aiming at me / my pet / my party or holding threat from
-- me or my pet. Dotting a passer-by would pull it, which is the opposite of what
-- a levelling warlock wants.
--
-- CANDIDATES COME FROM THE NAMEPLATES, the only source of unit tokens on this
-- client (see platesReadable above). Plates switched off = cannot tell = no
-- multi-dot, never a guess.
--
-- THE TARGET IS PUT BACK. Spell:Cast at a non-target token selects that mob to
-- cast (framework.lua: "Only retarget when we genuinely must"). Right after the
-- cast is issued the player's original target is selected again through its own
-- plate token, in the same tick, so nothing that reads the target per tick ever
-- sees the add selected. No plate for the original target = no way back = no
-- multi-dot.
--
-- SLOTS GO TO MOBS ALREADY DOTTED FIRST, then the nearest new ones, so the bot
-- keeps refreshing the mobs it started on instead of hopping to a fresh one.
local MULTIDOT_MEMORY_SECS = 30
local multiDotted = {}          -- guid -> when we last landed a dot on it
local multiDotSaid = {}         -- guid -> logged once
local multiDotErr               -- last error logged, so each is said once
local MULTIDOT_TURN_SECS = 1.5      -- longest the tick is held turning to one add
local MULTIDOT_TURN_BACKOFF = 10    -- s an add we could not face is skipped
local multiTurnGuid, multiTurnSince
local multiTurnGaveUp = {}          -- guid -> when we gave up turning to it

local function unwrapGuid(g)
    local u = AA.Unwrap and AA.Unwrap(g) or g
    if type(u) == "string" then return u end
    return nil
end

local function dotRemainsOn(u, spell)
    if not (spell and spell.RankIds) then return nil end
    local ids = spell:RankIds()
    if not ids then return nil end
    local present = u.debuffFrom(ids)
    if not present or #present == 0 then return nil end
    local best = 0
    for i = 1, #present do
        local r = u.debuffRemains(present[i])
        if type(r) == "number" and r > best then best = r end
    end
    return best
end

-- needs() for a unit other than the target; same contract, same echo window.
local function needsOn(c, spell)
    if not (spell and spell:Id()) then return false end
    local nm = spell.name
    if type(nm) ~= "string" then return false end
    local at = castAt[c.guid .. ":" .. nm]
    if type(at) == "number" and ((GetTime and GetTime() or 0) - at) <= DOT_ECHO_SECS then
        return false
    end
    local left = dotRemainsOn(c.unit, spell)
    if left == nil then return true end
    if left <= 0 or left >= 900 then return false end
    return left < dotRefresh()
end

local function engagedWithUs(t, guid)
    local yes = false
    pcall(function()
        if not UnitAffectingCombat(t) then return end
        local tokens = defendTokens()
        for i = 1, #tokens do
            if UnitIsUnit(t .. "target", tokens[i]) then yes = true; return end
        end
        if UnitThreatSituation("player", t) ~= nil then yes = true; return end
        if hasPet() and UnitThreatSituation("pet", t) ~= nil then yes = true; return end
    end)
    if yes then return true end
    -- A mob we dotted a moment ago is in this fight by definition.
    local at = multiDotted[guid]
    return type(at) == "number" and ((GetTime and GetTime() or 0) - at) < MULTIDOT_MEMORY_SECS
end

local function multiDotSpells()
    local out = {}
    local function add(spell, on)
        if on and spell and spell.Known and spell:Known() then out[#out + 1] = spell end
    end
    add(S.baneAgony, enabled("wlc_bane_agony"))
    add(S.corruption, enabled("wlc_corruption"))
    add(S.siphonLife, enabled("wlc_siphon_life"))
    add(S.immolate, enabled("wlc_immolate") and enabledOff("wlc_multidot_immolate"))
    return out
end

local function multiDot()
    local maxMobs = math.floor(number("wlc_multidot_count", 1))
    if maxMobs <= 1 then return false end
    if not platesReadable() then return false end
    -- NO MANA FLOOR, deliberately: that floor is the FILLER's (Shadow Bolt), and the
    -- target's own dots never had one. Gated on it, multi-dot never ran on a low bar
    -- while the target's dots kept going out (owner, live 2026-12-01: "its only
    -- casting on one mob till it dies"). Spell:Cast still refuses an unaffordable cast.
    local spells = multiDotSpells()
    if #spells == 0 then return false end

    local now = GetTime and GetTime() or 0
    for g, at in pairs(multiDotted) do
        if now - at >= MULTIDOT_MEMORY_SECS then multiDotted[g] = nil; multiDotSaid[g] = nil end
    end
    for g, at in pairs(multiTurnGaveUp) do
        if now - at >= MULTIDOT_TURN_BACKOFF then multiTurnGaveUp[g] = nil end
    end

    local mainTok
    local cands = {}
    local plates = plateTokens()
    for i = 1, #plates do
        local t = plates[i]
        local isMain = false
        pcall(function() isMain = UnitIsUnit(t, "target") and true or false end)
        if isMain then
            mainTok = t
        else
            local ok = false
            local guid
            pcall(function()
                ok = UnitCanAttack("player", t) and not UnitIsDead(t) and C.MayTarget(t) and true or false
                guid = unwrapGuid(UnitGUID(t))
            end)
            if ok and guid and not multiTurnGaveUp[guid] and engagedWithUs(t, guid) then
                local u = C.Unit(t)
                local d, ttd
                pcall(function() d = u.distance; ttd = u.ttd end)
                -- The same time-to-die gate as a pure dot on the target.
                if type(ttd) ~= "number" or ttd >= dotMinTtd() then
                    cands[#cands + 1] = { token = t, unit = u, guid = guid,
                        d = type(d) == "number" and d or 999,
                        held = multiDotted[guid] ~= nil }
                end
            end
        end
    end
    if not mainTok or #cands == 0 then return false end

    table.sort(cands, function(a, b)
        if a.held ~= b.held then return a.held end
        return a.d < b.d
    end)

    local P = AA.protected or (AA.Engine and AA.Engine.protected)
    local slots = maxMobs - 1
    for i = 1, #cands do
        if slots <= 0 then break end
        local c = cands[i]
        slots = slots - 1
        for j = 1, #spells do
            local spell = spells[j]
            if needsOn(c, spell) and spell:Cast(c.unit, "multi-dot") then
                -- Put the player's own target back (see the header).
                pcall(function()
                    if P and P.TargetUnit and not UnitIsUnit("target", mainTok) then
                        P.TargetUnit(mainTok)
                    end
                end)
                castAt[c.guid .. ":" .. spell.name] = now
                multiTurnGuid, multiTurnSince = nil, nil
                multiDotted[c.guid] = now
                noteOwnCast(spell)
                dotGcdUntil = now + DOT_GCD_SECS
                if not multiDotSaid[c.guid] and AA.Log then
                    multiDotSaid[c.guid] = true
                    local nm
                    pcall(function() nm = UnitName(c.token) end)
                    AA.Log:Info("Rotation", "multi-dot: %s on %s (up to %d mobs)",
                        tostring(spell.name), tostring(nm or "?"), maxMobs)
                end
                return true
            end
            -- REFUSED BECAUSE WE ARE STILL TURNING TO IT. Spell:Cast has just
            -- turned us toward the add; returning false let the filler below turn
            -- us straight back to the target in the same tick, so an add that was
            -- not already in front never got a dot (live 2026-12-01: "its only
            -- casting on one mob till it dies"). So the tick is HELD for the turn
            -- -- bounded: an add we cannot face within MULTIDOT_TURN_SECS is left
            -- alone for MULTIDOT_TURN_BACKOFF, and the next mob is tried.
            local facing = true
            pcall(function() facing = C.IsFacing(c.unit) ~= false end)
            if not facing then
                if multiTurnGuid ~= c.guid then multiTurnGuid, multiTurnSince = c.guid, now end
                if now - multiTurnSince < MULTIDOT_TURN_SECS then return true end
                multiTurnGaveUp[c.guid] = now
                multiTurnGuid, multiTurnSince = nil, nil
                break
            end
        end
    end
    return false
end

-- THE CURSE, whichever one was chosen. Applied once, then left alone. Last
-- of the debuffs and gated on a healthy bar -- a curse is worth less than
-- having the mana to keep casting at all. Then MULTI-DOT: the target's own dots
-- are up, so spread them to the other mobs already fighting us (slider; 1 = off).
-- A FUNCTION, not inline: the Init closure sits at Lua 5.1's 60-upvalue limit.
local function curseThenSpread()
    local curse = chosenCurse()
    if curse and manaAtLeast(curseManaFloor())
        and worthDotting() and needs(curse) then
        if castDot(curse) then return true end
    end
    local okMd, dotted = pcall(multiDot)
    if not okMd then
        if multiDotErr ~= tostring(dotted) and AA.Log then
            multiDotErr = tostring(dotted)
            AA.Log:Warn("Rotation", "multi-dot failed: %s", multiDotErr)
        end
        return false
    end
    return dotted == true
end

warlock:Init(function()
    -- NO MASTER SWITCH HERE, deliberately (owner, 2026-09-21): loading the
    -- rotation is what enables it. A second gate that can disagree with the
    -- loaded state is a bot that looks broken while being switched off.

    -- === ENGAGE =========================================================
    --
    -- Acquire whatever is attacking me or my party.
    --
    -- BEFORE THE COMBAT GATE, and that is the point of it. When a party member
    -- pulls, I am not in combat yet -- that is exactly the moment I should be
    -- picking a target, not standing still buffing. Once engageMob is set the
    -- out-of-combat block below is skipped, so the priority list runs on it
    -- immediately rather than waiting for something to hit me first.
    --
    -- targetUnit refuses when we already have that unit targeted, so this does
    -- not re-issue TargetUnit every tick and does not fight the player for
    -- control of their own target.
    --
    -- Must run EVERY tick and before anything else, because it works by
    -- comparing this tick against the last one. Skipping it on a tick that
    -- returns early would lose the transition it exists to catch.
    noteTargetChange()

    -- Keep every pet autocast matching its toggle. Cheap, and outside the combat
    -- gate because a re-summon resets them.
    managePetAutocast()

    local engageMob
    if enabled("wlc_auto_engage") then
        engageMob = findAttacker(defendTokens())

        -- TWO SEPARATE WAYS THE PLAYER STAYS IN CHARGE, and they cover different
        -- moves:
        --
        --   * already have a live enemy selected -> do not re-target. This is
        --     what lets you pick a DIFFERENT mob from the one hitting you and
        --     keep it.
        --   * just cleared the target -> do not re-acquire for a few seconds.
        --     This is what lets you run away.
        --
        -- engageMob is still computed in both cases, because it also gates the
        -- out-of-combat block below: something is attacking us, so this is not
        -- the moment to stand still casting Demon Skin.
        local haveFoe = target.exists and target.enemy and not target.dead
        if engageMob and not haveFoe and not engageSuppressed() then
            if targetUnit(engageMob) then return end
        end
    end

    -- === OUT OF COMBAT ==================================================
    --
    -- Before the combat gate, never behind it. An earlier cut opened with
    -- `if not player.combat then return end` and then gated the summon on
    -- `not player.combat`, making it unreachable -- the imp was never summoned.
    if not player.combat and not engageMob and not closingOnFoe() then
        -- BUG #93 (Forever): a cast out of combat while mounted dismounts; only a
        -- definite not-mounted lets upkeep through (nil counts as mounted). Covers
        -- the summon, armour, stones and Life Tap below.
        if player.mounted ~= false then return end
        -- WHICH DEMON is the user's choice, not ours -- both Summon Imp 688 and
        -- Summon Voidwalker 697 are known on this character. The dropdown value
        -- picks the spell; :Known() still gates it, so a choice the character
        -- cannot cast summons nothing rather than erroring, and an unrecognised
        -- stored value falls back to the imp rather than to nil.
        --
        -- SUMMONING IS A LONG CAST, SO THE FEET STAND STILL FOR IT (issue 29).
        -- Tester: "if the imp dies it tries summoning it, but it gets cancelled
        -- because it wants to move". The quest engine walks on between ticks and
        -- any step cancels the cast. Same rule as the rogue's poisons: stop, cast,
        -- then move. The lock (AA.controlMovement) lapses by itself, so a rotation
        -- that stops ticking never leaves the character rooted.
        if enabled("wlc_summon_pet") and not hasPet() then
            local demon = chosenDemon()
            -- ONLY A SUMMON THAT CAN HAPPEN HOLDS THE FEET (issue 40, tester 1.25.6:
            -- "moving one w-tap every 5-10 seconds, can't manual override, I have to
            -- reload to move again"). The hold was taken every tick for a pet that
            -- was missing even when the summon could not be cast (no Soul Shard for
            -- the Voidwalker, no mana, on cooldown), so the character was frozen for
            -- good. Castable = known, off cooldown, usable (mana / reagent). And one
            -- missing pet may hold the feet for SUMMON_EPISODE_MAX seconds at most.
            local tNow = GetTime and GetTime() or 0
            local canNow = demon and demon:Known() and demon:Castable(player)
            if not canNow then
                summonEpisodeSince = nil
            elseif summonBackoffUntil and tNow < summonBackoffUntil then
                canNow = false
            else
                summonBackoffUntil = nil
                summonEpisodeSince = summonEpisodeSince or tNow
                if tNow - summonEpisodeSince > SUMMON_EPISODE_MAX then
                    summonBackoffUntil, summonEpisodeSince = tNow + SUMMON_BACKOFF, nil
                    canNow = false
                    if AA.Log then
                        AA.Log:Warn("Rotation", "The pet summon has not worked for %ds; not holding "
                            .. "still for it again for %ds.", SUMMON_EPISODE_MAX, SUMMON_BACKOFF)
                    end
                end
            end
            if canNow then
                summonHoldFeet()
                if player.casting then                   -- the summon is under way
                    summonCastSeenAt = tNow
                    return
                end
                if summonCastSeenAt and tNow - summonCastSeenAt >= 0
                    and tNow - summonCastSeenAt < SUMMON_ARRIVE_GRACE then return end
                if player.moving == true then
                    local t = GetTime and GetTime() or 0
                    summonMovingSince = summonMovingSince or t
                    if t - summonMovingSince <= SUMMON_MOVE_WAIT then return end
                else
                    summonMovingSince = nil
                end
                if demon:Cast(player) then return end
            end
        end

        -- ACROSS THE WHOLE RANK CHAIN, not just the rank we would cast.
        --
        -- This read `player.buff(S.demonSkin:Id())`. Reported 2026-09-27 on the
        -- mage bundle and the same shape here: rank up to Demon Skin 2 while
        -- rank 1 is still on you and the new id is not the aura present, so it
        -- reads as absent and is re-cast for ever. Spell:BuffMissing walks the
        -- chain and keeps "unknown means leave it alone".
        --
        -- === DEMON ARMOR, THE FIX THAT NOTE ASKED FOR =================
        --
        -- DONE 2026-09-27. The note that stood here said Demon ARMOR was not
        -- bound in spells.lua at all, so this branch could not see it and a
        -- warlock wearing Demon Armor got Demon Skin cast straight over the
        -- better buff. It is bound now ({20,706}, five ranks).
        --
        -- TWO SPELLS, ONE SLOT, AND THEY ARE NOT ONE CHAIN. Demon Skin stops at
        -- rank 2 (687@1, 696@10); Demon Armor starts fresh at 20. So:
        --
        --   * WHICH to cast: Armor whenever it is known, because it is a strict
        --     upgrade -- more armour and it adds health regeneration. Skin is
        --     the answer only below 20.
        --   * WHETHER to cast: each counts as the other, passed as the
        --     same-slot `extra` to BuffMissing -- the Arcane Brilliance over
        --     Arcane Intellect case, one slot wider. Without that, a fresh
        --     Demon Armor reads as "no Demon Skin" and vice versa.
        --
        -- BuffMissing returns FALSE for a spell that is not known, so the
        -- pairing cannot resurrect an unlearnable branch: below 20 the Armor
        -- half contributes nothing but its (absent) rank ids.
        if enabled("wlc_demon_skin") then
            local armour = S.demonArmor:Known() and S.demonArmor or S.demonSkin
            local other = (armour == S.demonArmor) and S.demonSkin or S.demonArmor
            if armour:BuffMissing(player, { other }) then
                if armour:Cast(player) then return end
            end
        end

        -- Healthstone: only when we do not already hold one.
        --
        -- MATCHED BY NAME, NOT BY ITEM ID, and deliberately. The stone comes in
        -- ranks (Minor / Lesser / Greater / ...), so an id would be one rank and
        -- would go stale exactly the way a spell id does on this client -- the
        -- same reason nothing in spells.lua is numbered. No healthstone item id
        -- has been measured on this build, and hardcoding an unverified one is
        -- how a check silently never matches.
        --
        -- hasHealthstone() returns nil when the bags cannot be read, and nil is
        -- NOT "you have none": treating it as none would re-cast forever.
        --
        -- IT SPENDS A SOUL SHARD on this build. Measured rather than assumed:
        -- with zero shards IsSpellUsable(6201) reads false while the Shadow Bolt
        -- control reads true. Casting it with none would put a red "you require
        -- Soul Shard" on the owner's screen every tick, so the shard check is a
        -- real gate. shardCount() is nil when the bags cannot be read, and that
        -- nil must not become a number here either.
        if enabled("wlc_healthstone") and S.healthstone:Known() then
            local shards = shardCount()
            if hasHealthstone() == false and shards and shards >= 1 then
                local act = standStillFor("Create Healthstone", S.healthstone)
                if act == "wait" then return end
                if act == "cast" and S.healthstone:Cast(player) then return end
            end
        end

        -- === THE SOULSTONE, SAME CONTRACT AS THE HEALTHSTONE ==========
        --
        -- Level 18, one shard, and it buys back a corpse run. Both halves are
        -- separate settings because they have different costs: CREATING one is
        -- a shard, USING one is a shard plus the chance it was already up.
        --
        -- BELOW the healthstone deliberately. If the pouch holds exactly one
        -- shard, the stone that heals you mid-fight is worth more than the one
        -- that saves you a run after it -- so the healthstone gets first claim.
        --
        -- hasSoulstone() is nil when the bags cannot be read, and `== false` is
        -- what keeps that nil from meaning "you have none" and re-casting (and
        -- re-spending a shard) every tick.
        if enabled("wlc_soulstone") and S.soulstone:Known() then
            local shards = shardCount()
            if hasSoulstone() == false and shards
                and shards > number("wlc_soulstone_keep", 0) then
                local act = standStillFor("Create Soulstone", S.soulstone)
                if act == "wait" then return end
                if act == "cast" and S.soulstone:Cast(player) then return end
            end
        end

        -- ...and put it on ourselves, if asked. Off the global cooldown, but it
        -- is an item use and it returns true when it fires, so it takes the tick.
        if useSoulstone() then return end

        -- Free health-for-mana before a pull. Same band as in combat -- the
        -- high thumb is what stops this becoming a top-up loop while standing
        -- still, which the old hardcoded `hp > 70 and mana < 80` did not.
        if lifeTapAllowed() then
            if S.lifeTap:Cast(player) then return end
        end
        return
    end

    -- === IN COMBAT ======================================================
    --
    -- THE HEALTHSTONE COMES BEFORE THE TARGET GUARD, deliberately. Being beaten
    -- on with nothing selected is exactly when you need it, and gating it behind
    -- "we have something to cast at" would skip it in the one case that matters.
    -- It is off the global cooldown, so it costs the rotation no casting time.
    if useHealthstone() then return end

    -- Break a root before anything else that needs us mobile. Off the global
    -- cooldown, so like the healthstone it costs the rotation no casting time.
    if escapeArtist() then return end

    -- LAST RESORT, below the healthstone on purpose. The stone is instant, free
    -- and repeatable; this one ends the pet and costs a shard to undo, so it
    -- only earns its place once the cheaper option has already been spent or is
    -- on cooldown. Its own threshold is separate and lower for that reason.
    if sacrificePet() then return end

    if not (target.exists and target.enemy) or target.dead then return end

    -- A FEARED TARGET IS LEFT FOR ANOTHER ENEMY NEARBY, not chased (tester).
    local okFs, switched = pcall(fearSwitch)
    if okFs and switched then return end

    -- A RUNNER IS STOPPED BEFORE IT FETCHES ITS FRIENDS: stun / root / snare,
    -- else a ranged finisher (Settings > Combat "Stop fleeing enemies";
    -- aa/systems/flee_stop.lua). Absent on an older engine, then skipped.
    if C.FleeStop and C.FleeStop.Act(target, fleeAllow) then return end

    -- === GET IT OFF ME: DEATH COIL AND HOWL OF TERROR ===================
    --
    -- Both are level-40-plus (Howl 40, Death Coil 42) so neither exists at the
    -- level this bundle's guide covers, and both are gated by :Known() -- they
    -- wake up on their own. They are here because this file levels to 60 and
    -- because at 40 they are the first real answers a warlock has to "something
    -- is in melee and I am losing".
    --
    -- ABOVE THE DAMAGE AND BELOW THE HEALTHSTONE. The stone is instant, free and
    -- repeatable; these are on 40s and 2min cooldowns, so they are what you spend
    -- once the cheap answer has been spent.
    --
    -- HOWL FIRST, because it is the one that answers a PACK. Death Coil is one
    -- target; Howl is everything within 10 yards, which is precisely the case
    -- where fearing one mob leaves you being hit by two.
    if enabledOff("wlc_howl_terror") and S.howlTerror:Known() then
        local hp = player.hp
        local n = 0
        pcall(function() n = C.enemies:Count(10) or 0 end)
        -- The count can only ever UNDER-count (an enemy whose distance will not
        -- read is not counted), so this can fail to fire but cannot fire at
        -- nothing. hpMax > 0 separates "hurt" from "health unreadable", which
        -- reads as 0 and would otherwise fire this on the first bad tick.
        if type(hp) == "number" and player.hpMax > 0
            and hp <= number("wlc_howl_hp", 40)
            and n >= number("wlc_howl_count", 2) then
            if S.howlTerror:Cast(player) then return end
        end
    end

    -- Death Coil: instant, fears for three seconds AND heals us for the damage
    -- it deals. Cast at the TARGET -- it is a damage spell, not a self buff.
    if enabled("wlc_death_coil") and S.deathCoil:Known() then
        local hp = player.hp
        if type(hp) == "number" and player.hpMax > 0
            and hp <= number("wlc_death_coil_hp", 35) then
            if S.deathCoil:Cast(target) then return end
        end
    end

    -- !! NOTHING NEW WHILE OUR OWN CAST IS STILL GOING (tester log, 2026-11-11:
    -- Corruption cast 55x, confirmed 6x; Bane 52/15; Immolate 44/19). The dots
    -- below were issued every tick the casting read said "idle", and that read lags
    -- the cast start, so Corruption was cancelled by Immolate, Immolate by Shoot
    -- and so on: mana never dropped, the dots never landed, the 6 s echo re-issued
    -- them, and the wand was all that was left. ownCastHeld() already guarded the
    -- wand (issue 58); the dots need the same wait. It sits BELOW the emergency
    -- answers above (stone, Howl, Death Coil) so those still fire, and it is
    -- bounded (cast time + latency, never more than OWN_CAST_CAP).
    -- "One dot at a time" setting (default ON): also waits out the global cooldown
    -- the last dot started, which ownCastHeld() alone does not cover for an instant.
    if enabled("wlc_dot_serial") then
        if serialDotHeld() then return end
    elseif ownCastHeld() then
        return
    end

    -- Emergency mana. Health-gated by the band so it can never kill us to pay
    -- for a cast.
    if lifeTapAllowed() then
        if S.lifeTap:Cast(player) then return end
    end

    -- --- DRAIN MANA: THE TAP THAT IS NOT PAID FOR IN HEALTH -------------
    --
    -- Level 24, and the answer to the one case Life Tap cannot cover: mana empty
    -- AND health too low to trade. The guide is blunt about why that case comes
    -- up on this build -- "it also uses a lot of health right now, which makes it
    -- riskier to use when you're leveling and don't have extra Stamina".
    --
    -- THREE GATES, and each one is there because without it this is a trap:
    --   * our mana is actually low -- otherwise it is a channel spent on nothing;
    --   * the target HAS MANA to take -- targetUsesMana(), not powerMax. FIXED
    --     2026-09-27: `target.powerMax > 0` is "has any power bar", so this
    --     channel was started on rage, energy and focus mobs and drained nothing
    --     for its whole duration. No bar at all (or an unreadable one, which
    --     launders to 0) still fails closed;
    --   * the target is not hitting US. It is a channel: standing still draining
    --     mana while being chewed on is how a warlock dies at full mana.
    if enabledOff("wlc_drain_mana") and S.drainMana:Known()
        and not player.channeling then
        local onMe = false
        pcall(function()
            if UnitIsUnit("targettarget", "player") then onMe = true end
        end)
        if not onMe and targetUsesMana()
            and manaAtMost(number("wlc_drain_mana_mana", 20)) then
            if S.drainMana:Cast(target) then return end
        end
    end


    -- --- EUREKA! --------------------------------------------------------
    --
    -- Owner, 2026-09-22: "a toggle for using Eureka! on cooldown, this makes my
    -- next 3 dmg abilities cost 50% reduced mana".
    --
    -- ABOVE THE DAMAGE, NOT BELOW IT. The discount applies to the next three
    -- damage abilities, so it has to land before Immolate / Corruption / Shadow
    -- Bolt rather than after them -- exactly the same ordering argument as Drain
    -- Soul sitting above the filler. Below the dots it would still fire, and
    -- still be useless, and nothing would look wrong.
    --
    -- NO BUFF CHECK, DELIBERATELY. The cooldown is 120s (measured) while the
    -- buff is three casts long, so the cooldown alone already prevents a
    -- re-cast over a live buff -- and reading our own buff in combat is refused
    -- on this client anyway, so a check there would answer nil and gate nothing.
    -- Spell:Cast returns false while it is on cooldown, so this costs one
    -- comparison a tick.
    --
    -- Cast at the PLAYER: it is a self-buff, so it needs no target and no
    -- facing.
    if enabled("wlc_eureka") and S.eureka:Known() then
        if S.eureka:Cast(player) then return end
    end

    -- --- DOTS FIRST, ORDERED BY THREAT ----------------------------------
    --
    -- Owner, 2026-09-24: "Bane of Agony first: it deals the least upfront
    -- damage, so it's the least threat and requires time to build up to full
    -- damage. Immolate last; its initial Hit generates direct threat, so it's
    -- the worst opener."
    --
    -- THIS REVERSED THE PREVIOUS ORDER, DELIBERATELY. Immolate used to lead on
    -- the argument that its direct damage makes it "never a dead cast". That is
    -- still true and is still why it carries no time-to-die gate below -- but it
    -- is an argument about the VALUE of the cast, not about when to spend it.
    -- While the pet is still taking hold of the target, the opener is a threat
    -- decision, and Immolate's up-front hit is the largest single lump of threat
    -- in the opening sequence. Bane of Agony ramps, so it lands the least.
    --
    -- The gates are unchanged by the reorder: Bane and Corruption are PURE dots
    -- and keep worthDotting(), Immolate does not.

    -- Bane of Agony -- this client's Curse of Agony (980). A RAMPING pure dot:
    -- its damage builds over the duration, so it is both the softest opener and
    -- the one worth least on something about to die.
    -- DESTRUCTION DEFERS THE PURE DOTS. Bane of Agony ramps, so it is worth
    -- least of all on a levelling mob, and it is the single biggest reason the
    -- opener is four globals long. In destruction the hard casts go first and
    -- this is picked up further down, only when the filler declines.
    if not destroStyle()
        and baneWanted() and worthDotting() and needs(S.baneAgony) then
        if castDot(S.baneAgony) then return end
    end

    -- Corruption is PURE dot, so this one checks time-to-die too.
    -- Same for Corruption, and the guide is explicit about why: it still has a
    -- CAST TIME on this build, so it competes directly with a Shadow Bolt for
    -- the same global and the same mana.
    if not destroStyle()
        and enabled("wlc_corruption") and worthDotting() and needs(S.corruption) then
        if castDot(S.corruption) then return end
    end

    -- --- SIPHON LIFE: THE DOT THAT ANSWERED THE OWNER'S QUESTION --------
    --
    -- Asked for by name, with "if it exists". IT DOES: AA.ClassSpells.WARLOCK
    -- lists {30,18265} {38,18879} {48,18880} {58,18881}. It is a LEVEL 30 spell,
    -- so it cannot appear in a level-20 guide and cannot fire in a level-20
    -- rotation -- :Known() keeps it inert until the character trains it, which is
    -- the honest way to carry a spell from the back half of the levelling curve.
    --
    -- A PURE DOT, so it takes the same time-to-die gate as Corruption and Bane:
    -- every point of its damage lands over 30 seconds, and on a dying mob that
    -- means after the corpse.
    --
    -- THE HEALING IS WHY IT SITS HERE RATHER THAN WITH THE SURVIVAL BRANCHES.
    -- It heals for what it ticks whether you need it or not, which makes it a
    -- damage spell with a rider, not a heal -- there is no threshold to hang it
    -- on, and gating it on low health would throw away the half of its value
    -- that is free.
    if enabled("wlc_siphon_life") and S.siphonLife:Known()
        and worthDotting() and needs(S.siphonLife) then
        if castDot(S.siphonLife) then return end
    end

    -- Immolate last: direct damage plus the dot. No time-to-die gate, because
    -- the direct half pays for itself even on a target that will not live out
    -- the duration -- it is the THREAT that puts it last, not the value.
    if enabled("wlc_immolate") and needs(S.immolate) then
        if castDot(S.immolate) then return end
    end
    -- THE DEFERRED PURE DOTS, in destruction only. Reached after Immolate and
    -- the curse, and -- because every cast above returns -- only on a tick
    -- where nothing better was available. They keep worthDotting(), so a mob
    -- dying inside the threshold still gets neither.
    --
    -- This is the guide's "not ALWAYS worth the time or Mana", not "never":
    -- Corruption remains one of the five sources it names for early damage.
    if destroStyle() then
        if enabled("wlc_corruption") and worthDotting() and needs(S.corruption) then
            if castDot(S.corruption) then return end
        end
        if baneWanted() and worthDotting() and needs(S.baneAgony) then
            if castDot(S.baneAgony) then return end
        end
    end

    -- THE CURSE, then MULTI-DOT (see curseThenSpread above the Init).
    if curseThenSpread() then return end

    -- Fear and Drain Soul are OFF by default -- Fear pulls the zone, Drain Soul
    -- is a channel that stops the rest of the list. Both are opt-in, and both
    -- are still gated on :Known() by Spell:Cast, so switching one on before the
    -- character learns it simply does nothing.
    --
    -- !! THE PRESENCE TEST HERE WAS THE NARROW ONE, AND IT WAS BACKWARDS.
    -- FIXED 2026-09-27. It read:
    --
    --     target.debuffRemains(S.fear:Id()) == 0
    --
    -- and Unit.debuffRemains is `remains(token, id) or 0` -- so 0 means BOTH
    -- "no Fear on it" AND "cannot tell", which framework.lua says in as many
    -- words. With AA.CombatAuras unable to answer, every tick read 0, Fear was
    -- re-cast on a target already feared, and re-casting Fear on a running mob is
    -- worse than not casting it: the cast lands, breaks nothing, and the mob is
    -- still running with a fresh 1.5s of our time spent on it.
    --
    -- It was also ONE RANK (5782 / 6213 / 6215), so a Fear cast before a rank-up
    -- read as absent.
    --
    -- needs() now answers both: it walks the whole chain and treats "present but
    -- unreadable" as leave-it-alone. dotRefresh() is a fine refresh window for a
    -- fear as well -- re-feared at the tail of the duration is what keeps a
    -- kited mob away rather than letting it turn round mid-cast.
    --
    -- !! AND THE READ ITSELF WAS THE WRONG ONE. FIXED 2026-09-27. The comment
    -- four lines up, the gui tooltip ("hence off by default") and gui.lua:859
    -- (`var = "wlc_fear", default = false`) all agree Fear ships OFF -- but this read was
    -- `enabled`, whose fallback is TRUE. With no settings table ever built
    -- (gui.lua returning early, or a bundle loaded without it) the bot feared
    -- runners and scattered them through the zone while the box showed unticked.
    if enabledOff("wlc_fear") and S.fear:Known() and needs(S.fear) then
        -- FEAR IS A CROWD-CONTROL COST, NOT A DAMAGE GAIN, so it is gated on
        -- how many things are actually on us. Both numbers are settings because
        -- the right answer depends entirely on where you are levelling: one
        -- runner in open country is free, one runner through a camp is a wipe.
        local n = 0
        pcall(function() n = C.enemies:Count(number("wlc_fear_range", 10)) or 0 end)
        if n >= number("wlc_fear_min_adds", 2) then
            if S.fear:Cast(target) then return end
        end
    end

    -- --- HEALTH FUNNEL: KEEP THE PET ALIVE ------------------------------
    --
    -- Pours OUR health into the pet, so it is gated from both ends: the pet has
    -- to be hurt enough to be worth it, and we have to be healthy enough to
    -- afford it. Without the second gate this is how a warlock and its
    -- Voidwalker die together.
    --
    -- A CHANNEL, so it sits above the filler rather than below: started from
    -- underneath Shadow Bolt it would never get a tick in edgeways.
    if enabled("wlc_health_funnel") and hasPet() and S.healthFunnel:Known() then
        local php, hp = pet.hp, player.hp
        if type(php) == "number" and pet.hpMax > 0
            and type(hp) == "number" and player.hpMax > 0
            and php <= number("wlc_funnel_pet_hp", 50)
            and hp >= number("wlc_funnel_my_hp", 60) then
            if S.healthFunnel:Cast(player) then return end
        end
    end

    -- --- DRAIN LIFE: THE ONLY FREE SELF-HEAL ----------------------------
    --
    -- Costs mana and a channel, but no shard and no health -- which makes it the
    -- counterpart to the healthstone rather than a competitor: the stone is
    -- instant and finite, this is slow and repeatable.
    --
    -- Below the healthstone in the priority on purpose. If we are low enough to
    -- want the stone, we are too low to stand still channelling for it.
    if enabled("wlc_drain_life") and S.drainLife:Known() then
        local hp = player.hp
        if type(hp) == "number" and player.hpMax > 0
            and hp <= number("wlc_drain_life_hp", 40) then
            if S.drainLife:Cast(target) then return end
        end
    end

    -- --- DRAIN SOUL, FOR THE SHARD --------------------------------------
    --
    -- Owner, 2026-09-22: "use Drain Soul to get ONE shard at all times".
    --
    -- A SHARD IS ONLY AWARDED IF THE TARGET DIES WHILE THE CHANNEL IS RUNNING,
    -- so this is an execute-range branch, not a filler. It sits ABOVE Shadow
    -- Bolt deliberately: below it, the bolt would keep landing the killing blow
    -- first and the shard would never drop. That ordering IS the feature -- this
    -- branch used to sit under the filler, where it could only ever have farmed
    -- a shard by accident.
    --
    -- It is a CHANNEL, so once it starts Spell:Cast refuses every other branch
    -- (it returns false while player.channeling) and the channel runs through to
    -- the kill on its own. The wand branch checks player.channeling too, so
    -- nothing below here interrupts it either.
    --
    -- target.hp is a percentage and reads 0 when the maximum cannot be read, so
    -- hpMax > 0 has to be checked or every unreadable target looks like it is
    -- one hit from death.
    --
    -- === FINISH EVERY KILL WITH IT? THE GUIDE SAYS YES =================
    --
    -- Wowhead's level-20 Affliction overview, read 2026-09-27: "Finish kills with
    -- Drain Soul. One point in Soul Harvesting turns every killing blow into a
    -- 50% mana-regen window for 10 seconds, and keeps your shards topped up at
    -- the same time."
    --
    -- That is a DIFFERENT REASON from the shard, and it does not care whether the
    -- pouch is full -- which is why it needs its own switch rather than a bigger
    -- shard target. It is OFF by default because the mana window only exists if
    -- you actually spent the talent point (Soul Harvesting, 437032, is a talent
    -- and nothing here can read a talent), and without it a full pouch makes
    -- this a slower kill for nothing.
    --
    -- ...OR THE QUEST GUIDE IS COLLECTING SHARDS (RXP-42): a step that says
    -- "have at least 2 Soul Shards before Redridge" turns the same execute-range
    -- finish on, whatever the shard target slider says. questWantsShards() is
    -- false by default and false whenever the guide cannot be read.
    --
    -- The user's Drain Soul switch gates ALL of it, the guide's wish included:
    -- OFF means OFF. And the target-HP test runs FIRST: the reasons are only
    -- asked about a target already in execute range, so the guide read (cached
    -- in AA.WarlockQuest, but still a pcall) is not paid on every combat tick.
    if S.drainSoul:Known()
        and enabled("wlc_drain_soul") then
        local thp = target.hp
        if type(thp) == "number" and target.hpMax > 0
            and thp <= number("wlc_drain_soul_hp", 25)
            and (shardsWanted() or enabledOff("wlc_drain_soul_always")
                or questWantsShards()) then
            if S.drainSoul:Cast(target) then noteOwnCast(S.drainSoul) return end
        end
    end

    -- --- RAIN OF FIRE: ONLY ON A REAL PACK ------------------------------
    --
    -- Owner asked for it. It is a CHANNEL and it is expensive, so it has two
    -- costs a single-target nuke does not: the mana, and standing still for the
    -- duration while everything in the pack hits you.
    --
    -- So it wants a genuine pack, not two mobs. The count is
    -- C.enemies:Count(range) -- the same reader the mage, hunter and warrior
    -- bundles use, and one whose own comment notes it can only ever UNDER-count
    -- (an enemy whose distance will not read is not counted, because inventing
    -- one triggers AoE that hits nothing).
    --
    -- Placed ABOVE the single-target chain on purpose: once three mobs are on
    -- you, area damage beats another Shadow Bolt into one of them. Below the
    -- dots, though -- Immolate and the Agony already ticking keep working while
    -- the channel runs.
    --
    -- OFF BY DEFAULT. A levelling warlock with a Voidwalker usually wants the
    -- pack held and killed one at a time, and a mistimed channel pulls the lot
    -- onto the character. This is opt-in for the player who knows they want it.
    if enabledOff("wlc_rain_of_fire") and S.rainOfFire:Known()
        and manaAtLeast(number("wlc_rof_mana", 40))
        and not player.channeling then
        local n = 0
        pcall(function() n = C.enemies:Count(number("wlc_rof_range", 10)) or 0 end)
        if n >= number("wlc_rof_count", 3) then
            if S.rainOfFire:Cast(target) then return end
        end
    end

    -- --- CONFLAGRATE: SPEND THE TAIL OF IMMOLATE ------------------------
    --
    -- LEVEL 25 ON THIS BUILD, not 40. AA.ClassSpells.WARLOCK has
    -- {25,1293817} {32,1293818} {40,17962} ... -- the first two ids are WoW
    -- Forever's own and retail's rank 1 (17962) sits THIRD, so Forever moved it
    -- fifteen levels down into the levelling band. That is the only reason it is
    -- worth a branch in a bundle whose guide stops at 20.
    --
    -- IT CONSUMES IMMOLATE, and that is the whole design problem. Fired on a
    -- fresh Immolate it throws away a dot we paid a 2s cast for; fired at the end
    -- of one it costs nothing but the global. So the gate is the DOT'S OWN CLOCK:
    -- only once Immolate has less than `wlc_conflag_left` seconds to run.
    --
    -- dotRemains answers nil for "no Immolate at all" (nothing to consume) and 0
    -- for "up but the duration cannot be read". Both must refuse: spending a
    -- cooldown to eat a dot we cannot see the end of is the same gamble as
    -- spending it on a fresh one. A dot whose duration is unreadable is common
    -- enough on this client that failing open here would mean Conflagrate on
    -- cooldown, which is exactly what the setting is meant to prevent.
    if enabledOff("wlc_conflagrate") and S.conflagrate:Known() then
        local left = dotRemains(S.immolate)
        if type(left) == "number" and left > 0
            and left <= number("wlc_conflag_left", 4) then
            if S.conflagrate:Cast(target) then return end
        end
    end

    -- --- SHADOWBURN: AN EXECUTE, NOT A FILLER ---------------------------
    --
    -- Owner, 2026-09-26: "i want to use shadowburn". It is a Destruction talent
    -- and this character has the point in it (11 in Destruction -- Destructive
    -- Reach 2, Bane 5, Aftermath 3, Shadowburn 1).
    --
    -- IT COSTS A SOUL SHARD, and that is the whole design constraint. A
    -- levelling warlock earns one shard per Drain Soul on a killing blow and
    -- spends them on Healthstones and summons. Treating an instant nuke as
    -- filler empties the bag in a dozen pulls.
    --
    -- So it is spent only where a shard buys something a Shadow Bolt cannot:
    -- taking a kill NOW. Below the execute threshold the mob is about to die,
    -- and finishing it instantly ends the fight a global early and -- the real
    -- value while levelling -- catches a runner before it pulls its friends.
    --
    -- Gated on a shard FLOOR as well, so it never eats the last shard the
    -- character is saving for a summon.
    if enabled("wlc_shadowburn") and S.shadowburn:Known() then
        local thp = target.hp
        -- shardCount() answers NIL when the bags cannot be read, and `nil > 1`
        -- THROWS rather than reading false. Read it once, into a local, and
        -- type-check before comparing.
        --
        -- UNREADABLE FAILS CLOSED HERE, which is the opposite of this file's
        -- usual rule, and deliberately so: everywhere else an unreadable value
        -- must not disable a feature, but this branch SPENDS a scarce
        -- consumable. Not knowing how many shards are left is a reason not to
        -- burn one, not a reason to guess.
        local shards = shardCount()
        if type(thp) == "number" and target.hpMax > 0
            and thp <= number("wlc_shadowburn_hp", 20)
            and type(shards) == "number"
            and shards > number("wlc_shadowburn_keep", 1) then
            if S.shadowburn:Cast(target) then return end
        end
    end

    -- --- SEARING PAIN: FAST, AND A THREAT MAGNET ------------------------
    --
    -- Owner asked for it. In classic it carries roughly double the threat per
    -- point of damage that Shadow Bolt does, which is why it is NOT simply a
    -- better filler: with a Voidwalker tanking, leaning on it pulls the mob off
    -- the pet and onto the character, which is the opposite of what the pet is
    -- for.
    --
    -- So the default is "only when nothing is holding threat for me" -- solo,
    -- or with an Imp or Succubus out. A user who wants it regardless can say so
    -- with the toggle, and one who never wants it can turn it off.
    --
    -- Note it is NOT helped by this build's Bane 5 (that shortens Shadow Bolt
    -- and Immolate only), so its edge is the shorter base cast, not talents.
    --
    -- !! THE TANK-AWARE GATE READ THE PET'S NAME AND WAS DEAD ON ARRIVAL.
    -- FIXED 2026-09-27. It tested pet.name:lower():find("voidwalker"), and
    -- warlock pets get RANDOMLY GENERATED demon names on this client -- measured
    -- the same way autoCurse's own note records it:
    --
    --     UnitName("pet")           -> "Zepnar"
    --     UnitCreatureFamily("pet") -> "Imp"
    --
    -- A Voidwalker is called something like Kruulmog, never "Voidwalker", so the
    -- match could never succeed in any locale, safeToThreat was ALWAYS true, and
    -- the box labelled "not while the Voidwalker tanks" did nothing at all.
    -- autoCurse already had this fixed; this call site still had the old shape,
    -- which is what you get when the same question is asked twice in one file.
    --
    -- THE FAMILY IS THE GATE, and here is exactly how far that goes. It is the
    -- demon's TYPE, so it is stable across every pet of that kind and cannot be
    -- defeated by a random pet NAME -- which is the bug above. It is NOT
    -- locale-proof: UnitCreatureFamily returns a LOCALISED string, so
    -- `petFamily() == "Voidwalker"` is an enUS test, exactly like the pet-bar
    -- ability names this file already matches (PET_AUTOCAST, petSlotNamed).
    -- Corrected 2026-09-27 -- the comment used to claim locale-proof, and a
    -- comment that claims more than the code does is how the next reader stops
    -- checking. On a non-enUS client the unreadable-family direction below applies
    -- and safeToThreat stays true, which is the safe answer.
    if enabledOff("wlc_searing_pain") and S.searingPain:Known()
        and manaAtLeast(manaFloor()) then
        local safeToThreat = true
        if setting("wlc_searing_tank_aware", true) ~= false and hasPet() then
            -- UNREADABLE LEAVES IT TRUE, on purpose: an unreadable pet family
            -- must not silently disable a damage ability. The cost of being
            -- wrong here is threat on a mob the pet may be holding; the cost of
            -- failing closed is a filler that never fires and no way to tell.
            if petFamily() == "Voidwalker" then safeToThreat = false end
        end
        if safeToThreat and S.searingPain:Cast(target) then return end
    end

    -- --- THEN FILLER ----------------------------------------------------
    --
    -- The framework re-resolves the rank on every cast, so this is always the
    -- best Shadow Bolt the spellbook has.
    --
    -- === WAND-FIRST, AND WHY IT IS A SETTING (DEFAULT ON) ================
    --
    -- The level-20 guide is emphatic that the wand is not a fallback on this
    -- build: "You'll use your wand more for damage because it now scales with
    -- Spell Power; it has almost as much, if not more, DPS than Shadow Bolt, and
    -- it's also mana-free. So you can DoT up targets, then wand to conserve mana
    -- between enemies." Its own rotation list ends in "Wand", with no Shadow Bolt
    -- in it at all.
    --
    -- IT IS STILL A SETTING (wlc_wand_first, gui default ON), because of two
    -- reasons that are specific to this bundle:
    --   * this file levels to 60, and Shadow Bolt is the one that keeps scaling
    --     with talents (Bane, Improved Shadow Bolt) while the wand does not;
    --   * this bundle has already shipped one wand defect in the other direction
    --     -- "i feel like im wanding far too much", caused by the wand branch
    --     being reachable during the global cooldown -- so a default that wands
    --     MORE needed care; the gui now ships it ON, and the wand gate (a wand
    --     equipped, off the global cooldown) is what keeps it honest.
    --
    -- When it is on, the mana filler is skipped entirely rather than
    -- mana-gated: that is what "DoT up, then wand" means, and it leaves the
    -- whole bar for dots. Searing Pain keeps its own box.
    --
    -- !! THE TWO NUKE BOXES ARE INDEPENDENT NOW. FIXED 2026-09-27. The Incinerate
    -- branch used to be NESTED inside `if boltWanted`, where boltWanted included
    -- `enabled("wlc_shadowbolt")` -- so unticking the Shadow Bolt box also
    -- silenced Incinerate, which at 40+ is the stronger of the two and has its own
    -- separate, default-ON checkbox. A user who unticked Shadow Bolt at 40 got no
    -- nuke at all while a ticked box promised one, and check_bijection.py could not
    -- see it because the var IS read. Two independent checkboxes must be
    -- independent.
    --
    -- WHAT THEY STILL SHARE is the mana floor and the wand-first switch, and both
    -- belong to the SLOT rather than to either spell: wand-first means "skip the
    -- mana filler ENTIRELY and leave the bar for dots" (its tooltip's own words),
    -- and Incinerate is a mana filler too.
    -- === DO NOT OVERCAST INTO A DYING MOB ==============================
    --
    -- The Destruction guide calls this out by name: "If your demon and
    -- existing damage will finish the enemy, stop spending Mana and move
    -- toward the next target", and names it "a large part of efficient
    -- Destruction levelling".
    --
    -- ONE CONDITION DOES BOTH HALVES, because canAffordCast below is built
    -- FROM fillerWanted: dropping it here stops the hard cast and, in the
    -- same step, makes the wand branch reachable. That is exactly the
    -- guide's instruction -- "Wand attacks... let you finish weakened
    -- enemies without spending Mana on another Shadow Bolt" -- rather than
    -- simply standing there.
    --
    -- A SEPARATE, SHORTER THRESHOLD FROM THE DOT ONE. A dot needs time to
    -- tick out and is wasted on a mob dying in six seconds; a nuke lands now
    -- and is only wasted when the mob dies before the cast finishes. Sharing
    -- wlc_dot_ttd would stop nuking far too early.
    --
    -- UNREADABLE ttd MEANS CAST, like worthDotting above and for the same
    -- reason: an unreadable ttd must not silently disable the filler, which
    -- would look like the bot doing nothing at all.
    -- "Dots before the wand / filler" (wlc_dots_first, default ON): while an enabled
    -- dot is still to be applied, neither the filler nor the wand starts. Bounded by
    -- DOTS_FIRST_MAX_SECS per target.
    if enabled("wlc_dots_first") and dotsPending() then return end

    -- The time-to-die brake hands a dying mob to the WAND. With no wand equipped nothing would
    -- finish it (a warlock does not melee): measured live 2026-11-21, a level 1-3 warlock stood
    -- 10 s beside a boar at 2% HP taking its swings. So without a wand the brake does not apply.
    local fillerWanted = not wandFirstActive() and (worthNuking() or not wandEquipped())

    if fillerWanted and manaAtLeast(manaFloor()) then
        -- INCINERATE IS THE SAME SLOT AS SHADOW BOLT, not a new ability: level
        -- 40, and it hits harder while Immolate is on the target -- which is a
        -- condition this rotation already guarantees, since Immolate leads the
        -- dot block. So it is tried first and Shadow Bolt is what happens when
        -- it is not known or Immolate is genuinely absent.
        --
        -- dotRemains answers nil ONLY when every rank of Immolate was positively
        -- confirmed absent. Unreadable counts as present here, and failing open
        -- is right: without the dot Incinerate is still a perfectly good nuke,
        -- it just loses the bonus. The game does not gate the cast.
        if enabled("wlc_incinerate") and S.incinerate:Known()
            and dotRemains(S.immolate) ~= nil then
            if S.incinerate:Cast(target) then noteOwnCast(S.incinerate) return end
        end
        if enabled("wlc_shadowbolt") and S.shadowBolt:Cast(target) then
            noteOwnCast(S.shadowBolt)
            return
        end
    end

    -- --- THEN THE WAND --------------------------------------------------
    --
    -- Free damage while mana refills.
    --
    -- !! THE WAND IS GATED ON MANA, NOT ON "EVERYTHING ABOVE FAILED".
    --
    -- Owner, 2026-09-21: "i feel like im wanding far too much". MEASURED, and
    -- the cause was this branch being reachable during the GLOBAL COOLDOWN
    -- (MARKER=GCDCHECK18, live at 95.7% mana):
    --
    --     Cooldown()=1.389  raw start=18812.008 dur=1.5  => Castable=false
    --     Shoot: known=true castable=true autorepeat=true
    --
    -- dur=1.5 is the GCD, not a Shadow Bolt cooldown. So on every tick inside
    -- the GCD, Shadow Bolt's Cast returned false, the list fell through, and
    -- this branch STARTED THE WAND -- with a nearly full mana bar. In Classic
    -- wanding and casting are mutually exclusive, so the wand then ate the time
    -- Shadow Bolt should have had, and a 40-mana nuke was traded for a wand
    -- swing roughly every global.
    --
    -- "Shadow Bolt is not castable THIS TICK" and "we cannot afford to cast"
    -- are completely different statements, and only the second is a reason to
    -- wand. Waiting out a GCD is not a reason to do anything at all.
    --
    -- THE FILLER'S OWN GATES, not the raw toggle: with "wand instead of Shadow
    -- Bolt" on there is no cast we are saving mana for, so the wand must not be
    -- blocked by a full bar. That is the same distinction one level up -- "cannot
    -- afford to cast" versus "not casting by choice" -- and collapsing them would
    -- make the new setting do nothing at all, since the wand branch below is the
    -- only thing left to run.
    --
    -- !! IT MUST ASK ABOUT BOTH NUKES. Caught by tools/check_undefined_globals.py
    -- while splitting Incinerate out of the Shadow Bolt toggle: this read
    -- `boltWanted`, the variable that used to combine the two, and leaving it
    -- behind would have made canAffordCast nil -- so `not canAffordCast` was
    -- always true and the wand fired at a full bar again, which is the exact
    -- defect ("i feel like im wanding far too much") this block exists to fix.
    -- Now that the two nuke boxes are independent, EITHER of them being live is a
    -- cast we are saving mana for.
    local nukeWanted = (enabled("wlc_shadowbolt") and S.shadowBolt:Known())
        or (enabled("wlc_incinerate") and S.incinerate:Known())
    local canAffordCast = fillerWanted
        and nukeWanted
        and manaAtLeast(manaFloor())
    --
    -- Shoot is an AUTO-REPEAT: once started it keeps firing on its own, so
    -- re-issuing it every tick would cancel and restart it and the wand would
    -- never actually land a shot. Only start it when nothing is already
    -- casting, channelling or repeating.
    -- !! ownCastHeld() (issue 58, 2026-11-09; mechanism UNCONFIRMED live, see the
    -- OWN-CAST banner) is asked FIRST and on purpose: it must observe the casting
    -- flag every tick to know a cast has ended. It adds to the two guards below,
    -- it does not replace them.
    if enabled("wlc_wand") and not canAffordCast
        and S.shoot:Known() and wandEquipped() and not ownCastHeld()
        and not player.channeling and not player.casting then
        -- Read from the framework (Spell:AutoRepeating); anything but an
        -- explicit true, nil included, means "not repeating".
        local repeating = S.shoot:AutoRepeating() == true
        if not repeating and S.shoot:Cast(target) then return end
    end
end)

return warlock
