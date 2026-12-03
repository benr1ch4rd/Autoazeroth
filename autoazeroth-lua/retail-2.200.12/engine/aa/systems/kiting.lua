-- aa/systems/kiting.lua -- a ranged character steps back from a slowed melee
-- mob between casts (classic flavours).
--
-- Owner, 2026-10-15: "Melee & Ranged Kiting of mobs during combat, dependant
-- on swing timers / cast timers." Report: .superpowers/sdd/w2-kiting-report.md.
--
-- === WHAT IT DOES ========================================================
--
-- A hunter, mage or warlock (a priest when switched on) fighting ONE melee mob
-- that is ON US and that cannot keep up -- rooted, or slower than we run --
-- steps back out of its reach when the next cast would not finish before the
-- mob's swing can land, and stands still to cast when it would. A hunter also
-- steps out of the classic dead zone (inside 8 yd, where Auto Shot will not
-- fire) when the mob in it is fighting the pet.
--
-- A MOB AS FAST AS US IS NOT KITED. Nothing outruns it; every step is a cast
-- not made and a free swing at our back. That is the gate that keeps this from
-- being "walk backwards all fight".
--
-- === IT MOVES NOTHING ITSELF =============================================
--
-- The quest engine owns the feet in a fight: _doDefend / _doKill face the
-- target and stop every tick it is in reach. A rotation (the classic rogue's
-- Gouge-behind) already has ONE road past that: AA.PullControl:RequestMeleeSpot
-- -- a spot within 8 yd, checked walkable (Lidar's straight-line test and a
-- floor ray), for at most 3 s, refused and ended while fleeing, dragging or
-- under the death skip. This module asks for its step on that road ("kite"),
-- so there is no second mover. The engine calls Tick from meleeSpotOwns, i.e.
-- only on its in-reach fight ticks, before it asks whether a spot is live.
--
-- WHILE A STEP IS WALKED NOTHING IS CAST OR TURNED: the step raises
-- PullControl:HoldFire for REQ_SECS at a time (re-raised each tick). That is
-- the guard Classic.Fleeing() and AA.Facing already read -- a rotation turning
-- to its target mid-step would stall the walk (Steering drives only inside its
-- 60 deg cone) and a cast-time spell cannot start while moving anyway. Both
-- the spot and the hold expire by themselves, so an engine that stops ticking
-- leaves nothing behind.
--
-- === BOUNDS ==============================================================
--
--   * one step at a time, STEP_MIN_YD .. STEP_MAX_YD, ending on arrival, after
--     STEP_SECS, or the moment the fight changes (the mob, its target, a
--     second attacker, a retreat);
--   * never further than the "max distance" setting from where the first
--     step of this fight began: a kite cannot integrate into a walk across the
--     zone (the 2026-08-11 healer drift, aa/systems/bot_move.lua _retreatFromMelee);
--   * CHAIN_MAX steps without one cast of ours in between, then it stands and
--     casts: stepping must never replace fighting;
--   * never a step INTO another mob's aggro ring (AA.Aggro:Rings, padded) nor
--     across one; never to ground more than MAX_DZ above or below our feet, or
--     under water -- and an unreadable ground, water or ring answer is a "no"
--     (a nil is a question, and the safe answer is to stand and fight).
local Host, AA = ...

local K = {}
AA.Kiting = K

-- Classes this applies to, and whether it is ON by default. A class not in
-- the table is never kited for (melee: see the report, section "Melee").
K.CLASSES = { HUNTER = true, MAGE = true, WARLOCK = true, PRIEST = false }

K.CFG_ON     = "combat.kite_melee"     -- nil = the class default above
K.CFG_MAX    = "combat.kite_max_yd"
K.DEFAULT_MAX_YD = 20
K.MAX_YD_MIN, K.MAX_YD_MAX = 8, 40

-- Distances are on the object manager's `distance` scale: SURFACE to surface,
-- 2-2.6 yd under the centres (MD/classic_beta/client-api.md [CBAPI-30.1]).
K.MOB_REACH_YD   = 5      -- a mob's swing can land inside this (melee 5 + classic's moving leeway)
K.HUNTER_MIN_YD  = 8      -- classic ranged minimum: the 5-8 yd dead zone
-- ISSUE 21 (tester, 2026-11-06): "the bot just backed a few yards, not enough to
-- start ranged." It stepped to 10 yd, i.e. 2 yd past the 8 yd minimum, and only
-- from inside 6 -- so a mob that was already at 6-8 got no step at all, and one
-- that was stepped away from re-entered the dead zone a second later (it moves,
-- the pet drags it). A hunter now steps from inside TRIGGER (2 yd OVER the
-- minimum) to WANT (6 yd over it), and the engine's approach range is raised to
-- HOLD so it never walks the hunter back to the dead-zone edge (approachRanged
-- defaults to 8 -- exactly the minimum -- see K:HoldFor).
K.HUNTER_WANT_YD = 14     -- where a hunter steps to (6 yd past the minimum)
K.HUNTER_TRIGGER_YD = 10  -- ...but only from inside this (hysteresis: no bounce at 14)
K.HUNTER_HOLD_YD = 14     -- the engine's in-reach range for a hunter: shoot from here
K.HUNTER_MAX_RATIO = 0.7  -- a mob quicker than this share of our run cannot be out-walked
K.HUNTER_CHAIN_MAX = 5    -- steps in a row (the gap to 14 yd can take two or three)
K.STANDOFF_YD    = 20     -- the engine's in-reach range for a kited mob (see HoldRange)
K.SWING_BEAT_SECS = 0.3   -- a step "beats the swing" with this much to spare
K.PROGRESS_YD    = 0.2    -- a step that has not closed this much on its spot...
K.NO_PROGRESS_SECS = 0.6  -- ...in this long has failed
K.CAUGHT_SECS    = 1.0    -- a mob still in reach this far into a step kept up: failed
K.PATH_SAMPLE_YD = 2      -- ground and water checked this often along a step
K.SPEED_PRUNE    = 60     -- remembered speeds older than this are dropped
K.SLOW_RATIO     = 0.85   -- a mob running under this share of our run speed is slower
K.SNARE_GUESS    = 0.6    -- share of our speed assumed for a snared mob whose speed will not read
K.CAST_MARGIN    = 0.4    -- seconds of slack on every timing
K.TURN_SECS      = 0.5    -- the turn back to the mob after a step
K.HUNTER_CAST    = 0.5    -- Auto Shot's wind-up
K.CAST_DEFAULT   = 2.5    -- a filler's cast time when it will not read
K.STEP_MIN_YD    = 3
K.STEP_MAX_YD    = 7.5    -- under PullControl.SPOT_MAX_YD (8)
K.STEP_SECS      = 3.0    -- one step lasts at most this long
K.REQ_SECS       = 1.0    -- each spot request / hold-fire lives this long (re-asked per tick)
K.ARRIVE_YD      = 1.0
K.SETTLE_SECS    = 1.0    -- after a step: no new one this soon unless the mob is in reach
K.CHAIN_MAX      = 3      -- steps in a row with no cast of ours between them
K.PICK_RETRY     = 1.0    -- seconds before a failed spot search is run again
K.RING_PAD       = 3
K.MAX_DZ         = 2.0
K.DRY_MAX        = 0.3    -- yd of water at a spot that still counts as dry
K.SPEED_MEMORY   = 4      -- seconds a mob's last moving speed is remembered
K.BEARINGS       = { 0, 30, -30, 60, -60, 90, -90 }   -- degrees off "straight away"
K.WHO            = "kite"

-- The hunter's BACKOFF: its bundle (gui.lua switch + slider, read by actor.lua)
-- publishes "keep at least N yd from the mob" here every tick via K:SetBackoff.
-- Nothing published for BACKOFF_TTL seconds = off, so an unloaded rotation
-- leaves nothing behind. Classic hunter only.
K.BACKOFF_DEFAULT_YD = 11   -- KEEP-GAP (owner 2026-11-08: ensure >= 11 yd): Auto Shot's 8 yd minimum plus margin
K.BACKOFF_MIN_YD, K.BACKOFF_MAX_YD = 8, 14
K.BACKOFF_CHAIN  = 2        -- (retired: the pet-less kite is PROGRESS-based, see KITE_FAIL_MAX)
K.BACKOFF_TTL    = 3

-- === THE PET-LESS KITE (owner, 2026-11-08, verbatim) =====================
-- "hunter distance - you dont get a pet straight away, so you need to KITE the
-- mobs. agro, backpedal whilst shooting." Until the taming quest (about level
-- 10) a hunter has no pet, so the early game is: pull at range (Auto Shot
-- 8-35 yd), keep shooting, and when the mob closes BACKPEDAL in short bursts
-- (stutter-step) between shots; melee only as the last resort.
--
-- Auto Shot is an auto-repeat whose 0.5 s wind-up is cancelled by moving, so a
-- burst is short (KITE_BURST_YD, ~0.9 s of backpedal at 4.5 yd/s) and is followed
-- by KITE_SHOOT_SECS standing still (wind-up 0.5 s plus margin) so a shot lands
-- between bursts. NOT measured live (no mob on hand): both are constants to tune.
-- PROGRESS decides, not a step count: a burst that opened the distance by
-- KITE_MIN_GAIN_YD keeps the kite going; KITE_FAIL_MAX bursts in a row that did
-- not (the mob keeps up) end it for that mob and the hunter fights in melee.
K.KITE_START_DEFAULT = 12     -- start backing away when the mob is inside this (PROACTIVE: not at 5 yd)
K.KITE_STOP_EXTRA = 2         -- hysteresis: a kite already on keeps bursting until start + this (12 -> 14)
K.KITE_START_MIN, K.KITE_START_MAX = 9, 20
K.KITE_BURST_YD   = 4         -- one burst of backpedal (STEP_MIN_YD is 3)
K.KITE_SHOOT_SECS = 1.2       -- stand and shoot this long between bursts
K.KITE_MIN_GAIN_YD = 1.5      -- a burst that opens at least this much made progress
K.KITE_FAIL_MAX   = 2         -- consecutive bursts without progress, then melee
K.KITE_MAX_BURSTS = 12        -- hard bound per mob (the leash also bounds the walk)
K.KITE_SLOW_WAIT  = 1.5       -- wait this long for Concussive Shot / Wing Clip to go off
K.KITE_SLOW_TRIGGER = 14      -- a SLOWED mob is out-walked: step when it is inside this...
K.KITE_SLOW_WANT  = 18        -- ...to this (under STANDOFF_YD - 1)

-- Filler per class, best first: the cast the rotation stands still for.
K.FILLER = {
    MAGE = { "Frostbolt", "Fireball" },
    WARLOCK = { "Shadow Bolt" },
    PRIEST = { "Smite", "Mind Blast" },
}

local function num(v)
    if AA.UnwrapNum then
        local ok, n = pcall(AA.UnwrapNum, v)
        if ok then v = n end
    end
    return type(v) == "number" and v or nil
end

-- === SETTINGS ============================================================

function K.ClassDefault(class)
    return K.CLASSES[class] == true
end

-- Switched on for this class? An unset key is the class default; a class not
-- in K.CLASSES never is, whatever the key says.
function K.EnabledFor(class, saved)
    if K.CLASSES[class] == nil then return false end
    if saved == nil then return K.ClassDefault(class) end
    return saved and true or false
end

function K.PlayerClass()
    local c
    pcall(function()
        local _, file = UnitClass("player")
        if AA.Unwrap then file = AA.Unwrap(file) end
        if type(file) == "string" then c = file end
    end)
    return c
end

-- ONE KEY PER CLASS (review round 1, L6): combat.kite_melee.<CLASS>, so a
-- priest switched on does not switch the mage on, and an unset key is that
-- class's own default.
function K.ConfigKey(class)
    if type(class) ~= "string" then return nil end
    return K.CFG_ON .. "." .. class
end

function K:Enabled()
    local class = K.PlayerClass()
    local key = K.ConfigKey(class)
    local saved
    if key then pcall(function() saved = AA.Config:Get(key, nil) end) end
    return K.EnabledFor(class, saved)
end

-- The panel's checkbox: writes the CURRENT class's key only.
function K:SetEnabled(on)
    local key = K.ConfigKey(K.PlayerClass())
    if not key then return end
    pcall(function() AA.Config:Set(key, on and true or false) end)
end

function K.MaxYd(v)
    v = tonumber(v) or K.DEFAULT_MAX_YD
    if v < K.MAX_YD_MIN then v = K.MAX_YD_MIN elseif v > K.MAX_YD_MAX then v = K.MAX_YD_MAX end
    return v
end

function K.KiteStartYd(v, floor)
    v = tonumber(v) or K.KITE_START_DEFAULT
    if v < K.KITE_START_MIN then v = K.KITE_START_MIN elseif v > K.KITE_START_MAX then v = K.KITE_START_MAX end
    floor = tonumber(floor)
    if floor and v < floor then v = floor end
    return v
end

function K.BackoffYd(v)
    v = tonumber(v) or K.BACKOFF_DEFAULT_YD
    if v < K.BACKOFF_MIN_YD then v = K.BACKOFF_MIN_YD elseif v > K.BACKOFF_MAX_YD then v = K.BACKOFF_MAX_YD end
    return v
end

-- Called by the hunter rotation each tick: on/off, the minimum distance, the
-- distance to START backing away at (optional) and whether a slow (Concussive
-- Shot / Wing Clip) is castable right now on an unslowed mob (optional: the
-- rotation owns its spells, this module does not guess).
function K:SetBackoff(on, yd, startYd, slowReady)
    if on == true then
        local floor = K.BackoffYd(yd)
        self._backoff = { yd = floor, start = K.KiteStartYd(startYd, floor),
                          slowReady = (slowReady == true), at = (GetTime and GetTime()) or 0 }
    else
        self._backoff = nil
    end
end

-- The published minimum distance, or nil (off, never published, or stale).
function K:_backoffYd()
    local b = self._backoff
    if not b or (((GetTime and GetTime()) or 0) - b.at) > K.BACKOFF_TTL then return nil end
    return b.yd
end

function K:_backoffInfo()
    local b = self._backoff
    if not b or (((GetTime and GetTime()) or 0) - b.at) > K.BACKOFF_TTL then return nil end
    return b
end

-- === THE DECISION (pure) =================================================
--
-- r: the reads, gathered by the caller --
--   enabled, class, inCombat, forbidden (a retreat/drag/hold owns us),
--   casting (ours), target (a live enemy), onUs (its target is us: t/f/nil),
--   attackers (on us), mobCasting, d (surface yd), rooted, disabled (stun /
--   incap / fear), snared, mobSpeed (last moving), mySpeed (our run), swing
--   (seconds to its next swing, nil unknown), castTime, chain (steps since our
--   last cast), sinceStep (seconds since the last step ended, nil = none).
-- -> "off" | "hold" | "step", why, and for "step" the step length (yd).

-- How fast can the mob close on us? (pure) -> its speed (0 = rooted),
-- "held" (stunned / incapacitated / feared), or nil: as fast as us, or it
-- cannot be told. A speed READ at 0.85-1.0x ours is not slowed, whatever a
-- snare record says (review round 1, M1); the snare guess is only for a mob
-- whose moving speed has not been seen.
function K.MobSpeed(r)
    if r.disabled == true then return "held" end
    if r.rooted == true then return 0 end
    local my = r.mySpeed
    if type(my) ~= "number" or my <= 0 then return nil end
    local ms = r.mobSpeed
    local known = type(ms) == "number" and ms > 0
    if known then
        if ms < my * K.SLOW_RATIO then return ms end
        return nil
    end
    if r.snared == true then return my * K.SNARE_GUESS end
    return nil
end

-- Is this fight one kiting is working on? (For the engine's stand-off: it is
-- not kept up for a mob that is no longer slowed -- review round 1, L1.)
function K.Kitable(r)
    if r.class == "HUNTER" and r.onUs == false then return true end
    -- A pet-less kite in progress: the engine must not walk us back in.
    if r.class == "HUNTER" and type(r.backoffYd) == "number" and r.onUs == true
        and (r.kiteFails or 0) < K.KITE_FAIL_MAX then return true end
    return K.MobSpeed(r) ~= nil
end

-- Mob names that read as casters (kept in step with the hunter bundle's own list in
-- aa/rotations/advanced/hunter/leveling/aa-classic/actor.lua).
K.CASTER_WORDS = { "apprentice", "warlock", "shaman", "acolyte", "voidwalker", "imp",
    "sorcerer", "sorceress", "conjurer", "invoker", "summoner", "mage", "necromancer",
    "witch", "enchantress" }
function K.CasterName(name)
    if type(name) ~= "string" or name == "" then return false end
    local l = " " .. name:lower() .. " "
    for i = 1, #K.CASTER_WORDS do
        if l:find("%f[%a]" .. K.CASTER_WORDS[i] .. "%f[%A]") then return true end
    end
    return false
end

function K.Decide(r)
    if not r.enabled then return "off", "switched off" end
    if K.CLASSES[r.class] == nil then return "off", "not a ranged class" end
    if r.inCombat ~= true then return "off", "not in combat" end
    if r.forbidden ~= false then return "off", "a retreat, a drag or a hold has the character" end
    if r.target ~= true then return "off", "no live enemy target" end
    local hunter = (r.class == "HUNTER")
    local kiteOn = hunter and type(r.backoffYd) == "number"
    -- A CASTER IS A RANGED FIGHT FOR A HUNTER (live 2026-11-09, Voidwalker + Apprentice at
    -- 7 yd, Raptor Strike spammed): Auto Shot cannot fire inside 8 yd, so a casting mob
    -- farther than melee reach is stepped away from like any other, bounded by the same
    -- burst/fail budget. Only with the kite on, a readable distance, and nothing else
    -- known to be in melee reach (r.meleeAdds == 0; unreadable = the old "off"). Every
    -- other class keeps "a caster is not kited".
    local casterFight = kiteOn and (r.mobCasting == true or r.casterType == true)
        and type(r.d) == "number" and r.d > K.MOB_REACH_YD and r.meleeAdds == 0
    if r.mobCasting == true and not casterFight then
        return "off", "it is casting -- a caster is not kited"
    end
    if type(r.d) ~= "number" then return "off", "its distance will not read" end
    local my = r.mySpeed
    if type(r.attackers) ~= "number" then return "off", "not exactly one attacker, or cannot tell" end
    if r.attackers > 1 and not casterFight then
        -- PER-MOB RULE for the pet-less hunter: kite only if EVERY attacker on us
        -- is slowed / rooted / held (r.allSlowed, nil = cannot tell = no); else
        -- stand, fight, nearest first. Everyone else: not kited, as before.
        if not kiteOn or r.onUs ~= true then return "off", "not exactly one attacker, or cannot tell" end
        if r.allSlowed ~= true then
            return "hold", "several attackers and not all slowed -- fighting from here, nearest first"
        end
    end
    -- HYSTERESIS: a hunter steps out of the dead zone to HUNTER_WANT_YD (10)
    -- but only from inside HUNTER_TRIGGER_YD (6), so the engine settling it
    -- back at 8 does not bounce it out again.
    local deadZone = hunter and r.d < K.HUNTER_TRIGGER_YD

    -- A HUNTER WHOSE PET HOLDS THE MOB: out of the dead zone, nothing else.
    -- (A "hold" past the dead zone, not an "off": a step out of it is walked
    -- to its end.)
    if r.onUs == false then
        if not hunter then return "off", "it is not attacking us" end
        if r.casting ~= false then return "hold", "casting" end
        if deadZone then
            local len = K.StepLength(r.d, K.HUNTER_WANT_YD, 0, my)
            if not len then return "hold", "no room for a step inside the stand-off" end
            return "step", "in the dead zone and it is not attacking us", len
        end
        return "hold", "out of the dead zone and it is not attacking us"
    end
    if r.onUs ~= true then return "off", "cannot tell whom it is attacking" end

    -- Never move mid-cast; an unreadable cast state is a cast.
    if r.casting ~= false then return "hold", "casting" end
    if type(my) ~= "number" or my <= 0 then return "off", "our run speed will not read" end

    local speed = K.MobSpeed(r)
    -- THE PET-LESS KITE (see K.KITE_*). A mob at our speed cannot be out-run, but
    -- a hunter inside Auto Shot's 8 yd minimum casts nothing, so with the
    -- rotation's published minimum it SHOOTS while the mob is farther than the
    -- start distance and BACKPEDALS in short bursts when it is not -- slow first
    -- (the rotation is not held while a slow is castable), and PROGRESS-based:
    -- KITE_FAIL_MAX bursts that did not open range hand the fight to melee. The
    -- distance is read (a number); an unreadable one never reaches here.
    if speed == nil and kiteOn then
        local start = r.backoffYd
        if type(r.startYd) == "number" and r.startYd > start then start = r.startYd end
        if r.kiteEngaged == true then start = start + K.KITE_STOP_EXTRA end
        if r.d >= start then return "hold", "at or past the start distance -- shooting" end
        if (r.kiteFails or 0) >= K.KITE_FAIL_MAX then
            return "hold", "cannot open range -- fighting from here"
        end
        if (r.bursts or 0) >= K.KITE_MAX_BURSTS then return "hold", "burst budget spent" end
        if r.slowReady == true and (r.slowWaited or 0) < K.KITE_SLOW_WAIT then
            return "hold", "slowing it first"
        end
        if type(r.sinceStep) == "number" and r.sinceStep < K.KITE_SHOOT_SECS and r.d > K.MOB_REACH_YD then
            return "hold", "shooting between bursts"
        end
        local len = K.StepLength(r.d, r.d + K.KITE_BURST_YD, 0, my)
        if not len then return "hold", "no room for a step inside the stand-off" end
        return "step", "inside the start distance -- backpedalling", len, "kite"
    end
    if speed == nil then return "off", "it is as fast as us" end
    if speed == "held" then
        -- No swing, no chase. Cast -- unless a hunter stands in the dead zone.
        if deadZone then
            local len = K.StepLength(r.d, K.HUNTER_WANT_YD, 0, my)
            if len then return "step", "it is held and we are in the dead zone", len end
        end
        return "hold", "it is held"
    end

    -- A SLOWED mob (numeric speed) on a pet-less hunter that has the kite on:
    -- it CAN be out-walked, so open a longer gap (KITE_SLOW_TRIGGER -> WANT),
    -- progress-based like the unslowed kite. Rooted keeps the rules below.
    if kiteOn and speed ~= 0 then
        if (r.kiteFails or 0) >= K.KITE_FAIL_MAX then return "hold", "cannot open range -- fighting from here" end
        if speed / my > K.HUNTER_MAX_RATIO then return "hold", "too quick to open a gap on -- fighting from here" end
        if r.d >= K.KITE_SLOW_TRIGGER then return "hold", "slowed and far enough -- shooting" end
        if (r.bursts or 0) >= K.KITE_MAX_BURSTS then return "hold", "burst budget spent" end
        if type(r.sinceStep) == "number" and r.sinceStep < K.KITE_SHOOT_SECS and r.d > K.MOB_REACH_YD then
            return "hold", "shooting between bursts"
        end
        local len = K.StepLength(r.d, K.KITE_SLOW_WANT, speed, my)
        if not len then return "hold", "no room for a step inside the stand-off" end
        return "step", "slowed -- opening the gap", len, "kite"
    end

    -- Anti-loop: stepping must never replace fighting.
    local chainMax = hunter and K.HUNTER_CHAIN_MAX or K.CHAIN_MAX
    if type(r.chain) == "number" and r.chain >= chainMax then
        return "hold", "stepped enough (or a step failed) -- casting from here"
    end

    -- A HUNTER WITH A SLOWED MOB ON HIM, INSIDE THE STEP-OUT RANGE (issue 21):
    -- the whole point is to open the gap until Auto Shot reaches, so a step that
    -- gains ground is taken even where "would one step make a cast safe" is no
    -- (Auto Shot's wind-up is 0.5 s; the generic test below would call every
    -- one of these a hold and leave the hunter swinging a bow in melee). A mob
    -- too quick to out-walk is NOT run from: fighting it where we stand
    -- (Raptor Strike / Wing Clip) beats a free swing at our back.
    if hunter and deadZone and speed ~= 0 then
        if speed / my > K.HUNTER_MAX_RATIO then
            return "hold", "too quick to open a gap on -- fighting from here"
        end
        local len = K.StepLength(r.d, K.HUNTER_WANT_YD, speed, my)
        if not len then return "hold", "no room for a step inside the stand-off" end
        return "step", "slowed, and inside shooting range's dead zone -- opening the gap", len
    end

    local cast = tonumber(r.castTime) or K.CAST_DEFAULT
    local need = cast + K.CAST_MARGIN
    local inReach = r.d <= K.MOB_REACH_YD
    local want = K.MOB_REACH_YD + speed * (need + K.TURN_SECS) + 1
    if hunter and want < K.HUNTER_WANT_YD then want = K.HUNTER_WANT_YD end
    local len = K.StepLength(r.d, want, speed, my)

    if speed == 0 then
        if not (inReach or deadZone) then return "hold", "rooted out of reach" end
        if not len then return "hold", "no room for a step inside the stand-off" end
        return "step", deadZone and "rooted, we are in the dead zone" or "rooted in reach", len
    end
    -- Settle after a step: turn and cast before thinking of another.
    if type(r.sinceStep) == "number" and r.sinceStep < K.SETTLE_SECS and not inReach then
        return "hold", "just stepped"
    end
    local reachIn = (r.d - K.MOB_REACH_YD) / speed
    if reachIn < 0 then reachIn = 0 end
    if reachIn >= need and not deadZone then return "hold", "it cannot reach us before the cast lands" end
    if inReach and type(r.swing) == "number" and r.swing >= need then
        return "hold", "its next swing is due after the cast"
    end
    if not len then return "hold", "no room for a step inside the stand-off" end

    -- ONLY A STEP THAT PAYS (review round 1, M1). After walking `len` the gap
    -- is d + len * (1 - speed/my); the step is taken when from there the cast
    -- lands before the mob can reach us -- or, in reach, when we are out of its
    -- reach before its next swing is due. Otherwise standing to cast beats a
    -- step that only buys a moving target for its swing.
    local after = r.d + len * (1 - speed / my)
    if after - K.MOB_REACH_YD >= speed * need then
        return "step", inReach and "in reach of its swing" or "it would reach us mid-cast", len
    end
    if inReach and type(r.swing) == "number" then
        local out = (K.MOB_REACH_YD - r.d + K.ARRIVE_YD) / (my - speed)
        if out + K.SWING_BEAT_SECS <= r.swing then
            return "step", "out of its reach before its next swing", len
        end
    end
    return "hold", "one step would not make the cast safe -- casting"
end

-- How far to walk to open `gap` yards from `d`, while a mob running `speed`
-- (0 = rooted) follows at our `my`: each yard we walk it closes speed/my of.
-- Clamped STEP_MIN..STEP_MAX, and never so far that we could end past the
-- engine's stand-off (STANDOFF_YD - 1, counting the mob standing still): nil
-- when not even STEP_MIN fits.
function K.StepLength(d, gap, speed, my)
    d = tonumber(d) or 0
    local need = (tonumber(gap) or 0) - d
    local ratio = 0
    if type(speed) == "number" and type(my) == "number" and my > 0 then ratio = speed / my end
    if ratio > K.SLOW_RATIO then ratio = K.SLOW_RATIO end
    local len = need / (1 - ratio)
    if len < K.STEP_MIN_YD then len = K.STEP_MIN_YD end
    if len > K.STEP_MAX_YD then len = K.STEP_MAX_YD end
    local room = K.STANDOFF_YD - 1 - d
    if room < K.STEP_MIN_YD then return nil end
    if len > room then len = room end
    return len
end

-- Does the 2D segment a->b enter ring g (tangent does not count)?
local function segHits(ax, ay, bx, by, g)
    local vx, vy = bx - ax, by - ay
    local len2 = vx * vx + vy * vy
    local t = 0
    if len2 > 0 then
        t = ((g.x - ax) * vx + (g.y - ay) * vy) / len2
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
    end
    local cx, cy = ax + t * vx - g.x, ay + t * vy - g.y
    return cx * cx + cy * cy < g.r * g.r
end

-- WHERE TO STEP (pure). o: px, py, pz (us), mx, my (the mob), len (step),
-- rings ({x,y,r} already padded; NIL = cannot tell -> nil), ax, ay, maxYd (the
-- leash; ax nil = no anchor yet, measured from us), ground(x, y) -> z or
-- nil/false (a throw is a no), bearings (degrees, default K.BEARINGS).
-- -> { x, y, z, off } or nil, why. Straight away first, then fanning out.
-- AN ESCORT QUEST (owner, 2026-11-09): a backpedal burst or a line-of-sight step
-- that would end farther than ESCORT.homeYd (10 yd) from the escort NPC fails the
-- quest, so the spot is refused (QuestEngine.EscortAllows; true with no escort
-- on, or no quest engine). We fight from where we stand instead.
function K.EscortOk(x, y, why)
    local QE = AA.QuestEngine
    if not (QE and QE.EscortAllows) then return true end
    local ok, r = pcall(QE.EscortAllows, x, y, why)
    if not ok then return true end
    return r ~= false
end

function K.PickSpot(o)
    if type(o) ~= "table" or type(o.rings) ~= "table" then return nil, "no ring reading" end
    local px, py, mx, my = o.px, o.py, o.mx, o.my
    if not (type(px) == "number" and type(py) == "number" and type(mx) == "number" and type(my) == "number") then
        return nil, "no positions"
    end
    local len = tonumber(o.len)
    if not len or len <= 0 then return nil, "no step length" end
    local ax, ay = o.ax or px, o.ay or py
    local maxYd = tonumber(o.maxYd) or K.DEFAULT_MAX_YD
    local dx0, dy0 = px - mx, py - my
    local d0 = (dx0 * dx0 + dy0 * dy0) ^ 0.5
    if d0 < 0.01 then dx0, dy0, d0 = 1, 0, 0 end   -- on top of it: any way out
    local away = math.atan2(dy0, dx0)
    local why = "every way out is refused"
    -- The FIRST bearing's refusal is the one reported: the last is nearly always
    -- "no bearing opens the gap" (a side-on step), which hid why straight away
    -- was refused (issue 21's log said exactly that and nothing else).
    local firstWhy
    for _, deg in ipairs(o.bearings or K.BEARINGS) do
        local a = away + math.rad(deg)
        local x, y = px + len * math.cos(a), py + len * math.sin(a)
        local ok = true
        local nx, ny = x - mx, y - my
        if (nx * nx + ny * ny) ^ 0.5 < d0 + len * 0.5 then ok, why = false, "no bearing opens the gap" end
        if ok then
            local lx, ly = x - ax, y - ay
            if lx * lx + ly * ly > maxYd * maxYd then ok, why = false, "past the max distance" end
        end
        if ok then
            for i = 1, #o.rings do
                local g = o.rings[i]
                if segHits(px, py, x, y, g) then ok, why = false, "another mob's aggro ring"; break end
            end
        end
        -- THE GROUND ALONG THE WAY, not only at the end (review round 1, L5):
        -- every PATH_SAMPLE_YD, then the spot itself.
        local z
        if ok then
            local ux, uy = (x - px) / len, (y - py) / len
            local s = K.PATH_SAMPLE_YD
            while ok and s < len do
                local okG, gz = pcall(o.ground, px + ux * s, py + uy * s)
                if not (okG and type(gz) == "number") then ok = false end
                s = s + K.PATH_SAMPLE_YD
            end
            if ok then
                local okG, gz = pcall(o.ground, x, y)
                if okG and type(gz) == "number" then z = gz else ok = false end
            end
            if not ok then why = "a drop, water or ground that will not read" end
        end
        -- And it must still SEE the mob (review round 1, L1): a step behind a
        -- rock is a step out of every cast. No reader = not checked; a reader
        -- that throws or says no = refused.
        if ok and o.los then
            local okL, clear = pcall(o.los, x, y, z)
            if not (okL and clear == true) then ok, why = false, "no line of sight to it from there" end
        end
        -- WALKABLE, asked of PullControl's own test (Lidar chase + floor ray):
        -- RequestMeleeSpot refuses a spot that fails it, and a refusal AFTER the
        -- pick gave up for a second. Asked here, a refused bearing just fans out.
        if ok and o.walkable then
            local okW, can = pcall(o.walkable, x, y, z)
            if not (okW and can == true) then ok, why = false, "the way there is not walkable" end
        end
        if ok and o.escortOk then
            local okE, in10 = pcall(o.escortOk, x, y)
            if okE and in10 == false then ok, why = false, "it would leave the escort" end
        end
        if ok then return { x = x, y = y, z = z, off = deg } end
        firstWhy = firstWhy or why
    end
    return nil, firstWhy or why
end

-- === NO LINE OF SIGHT TO AN ATTACKER: MOVE INTO IT (owner, 2026-11-09) ======
-- "if bot is not in LOS of enemy and its fighting me or pet, move into LOS. if
-- bot is too close, walk backwards." Pure decision. o = { engaged (it fights us
-- or our pet), los (true = blocked, false = clear, nil = unreadable), d, keepGap,
-- tries (steps taken for this mob), closing (it is coming to us), waited (s) }.
-- -> "none" | "wait" | "approach", why, len. A nil LoS is a question: try a
-- small move, but on a shorter budget. INSIDE the keep-gap we never walk toward
-- the mob for sight (the backpedal rules above run first). Bounded: after the
-- budget the normal chase / melee has it.
K.LOS_STEP_YD, K.LOS_MIN_STEP_YD = 4, 1.5
K.LOS_MAX_TRIES, K.LOS_MAX_UNKNOWN = 4, 2
K.LOS_WAIT_SECS = 3
function K.LosPlan(o)
    if type(o) ~= "table" or o.engaged ~= true then return "none", "nothing fights us or the pet" end
    if o.los == false then return "none", "line of sight is clear" end
    if type(o.d) ~= "number" then return "none", "its distance will not read" end
    local gap = tonumber(o.keepGap) or K.BACKOFF_DEFAULT_YD
    if o.d <= gap then return "none", "inside the keep-gap -- backing off, not walking in" end
    local budget = (o.los == true) and K.LOS_MAX_TRIES or K.LOS_MAX_UNKNOWN
    if (o.tries or 0) >= budget then return "none", "line-of-sight steps spent -- normal chase" end
    if o.closing == true and (o.waited or 0) < K.LOS_WAIT_SECS then return "wait", "it is coming to us" end
    local len = math.min(K.LOS_STEP_YD, o.d - gap)
    if len < K.LOS_MIN_STEP_YD then return "none", "already at the keep-gap" end
    return "approach", (o.los == true) and "no line of sight to it" or "line of sight unreadable", len
end

-- === THE DEAD ZONE: NO VALID ATTACK AT 5 < d < 8.2 YD (live 2026-11-09, death 5) ===========
-- A hunter melee abilities reach ~5 yd (Raptor Strike minRange/maxRange 0/0), its shots need
-- 8+ (minRange 8): against a STATIONARY caster at 7.9 yd the bot cast Raptor Strike 27 times with
-- no effect and died without a hit. So in the band the fix is to MOVE: back out to 8.6 yd when
-- there is room (d >= 6.5 and a spot behind), else walk into melee (<= 3.5 yd). Pure.
-- -> "back", len | "close", len | nil.
K.DZ_MIN_YD, K.DZ_MAX_YD, K.DZ_BACK_TO_YD, K.DZ_CLOSE_TO_YD = 5.0, 8.2, 8.6, 3.5
K.DZ_MAX_NUDGES, K.DZ_GAP_SECS, K.DZ_NODMG_SECS = 6, 0.6, 6
function K.DeadZonePlan(d, backBlocked)
    if type(d) ~= "number" or d <= K.DZ_MIN_YD or d >= K.DZ_MAX_YD then return nil end
    if d >= 6.5 and not backBlocked then
        local len = K.DZ_BACK_TO_YD - d
        if len < 1 then len = 1 elseif len > 3.5 then len = 3.5 end
        return "back", len
    end
    local len = d - K.DZ_CLOSE_TO_YD
    if len < 1.5 then len = 1.5 end
    return "close", len
end

-- One tick of a step in progress (pure; it keeps its progress mark on `step`).
-- -> "walk" | "done" | "abort", why, and true when the abort is a FAILED step
-- (the caller then stands and casts rather than chaining another).
function K.StepNext(step, r, now, spotDist, decision)
    if decision == "off" then return "abort", "the fight changed" end
    if r.guid == nil or r.guid ~= step.guid then return "abort", "the target changed" end
    if step.dz then
        -- a dead-zone nudge: short, ignores "it kept up" (closing in IS the point)
        local el0 = now - (step.at or now)
        if el0 > K.STEP_SECS then return "abort", "the step took too long", true end
        if type(spotDist) ~= "number" then return "abort", "our position will not read", true end
        if spotDist <= K.ARRIVE_YD then return "done", "arrived" end
        return "walk", "walking"
    end
    local el = now - (step.at or now)
    if el > K.STEP_SECS then return "abort", "the step took too long", true end
    if type(spotDist) ~= "number" then return "abort", "our position will not read", true end
    if spotDist <= K.ARRIVE_YD then return "done", "arrived" end
    -- NOT CLOSING ON THE SPOT (review round 1, M2): stuck on something.
    if step.bestD == nil or spotDist < step.bestD - K.PROGRESS_YD then
        step.bestD, step.bestAt = spotDist, now
    elseif (now - (step.bestAt or now)) > K.NO_PROGRESS_SECS then
        return "abort", "not getting anywhere", true
    end
    -- IT KEPT UP: in its reach mid-step -- caught up from outside, or still
    -- there CAUGHT_SECS in. A rooted mob in reach is being walked away from.
    if r.rooted ~= true and type(r.d) == "number" and r.d <= K.MOB_REACH_YD then
        if (type(step.d0) == "number" and step.d0 > K.MOB_REACH_YD) or el >= K.CAUGHT_SECS then
            return "abort", "it kept up", true
        end
    end
    return "walk", "walking"
end

-- === LIVE READS ==========================================================

local function now() return (GetTime and GetTime()) or 0 end

local function tri(f)
    local ok, v = pcall(f)
    if not ok then return nil end
    if v == true or v == false then return v end
    return nil
end

local function playerPos()
    local x, y, z
    pcall(function() x, y, z = AA.Host.ObjectPosition("player") end)
    x, y, z = num(x), num(y), num(z)
    if not (x and y and z) then return nil end
    return x, y, z
end

-- Our filler's cast time, cached a while (talents and ranks change slowly).
function K:_castTime(class, C)
    if class == "HUNTER" then return K.HUNTER_CAST end
    local t = now()
    local c = self._castCache
    if c and c.class == class and (t - c.at) < 30 then return c.secs end
    local secs
    local names = K.FILLER[class]
    if names and C and C.Spell then
        for i = 1, #names do
            pcall(function()
                local sp = C.Spell(names[i])
                if sp and sp:Known() then
                    local s = num(sp:CastTime())
                    if s and s > 0 then secs = s end
                end
            end)
            if secs then break end
        end
    end
    secs = secs or K.CAST_DEFAULT
    self._castCache = { class = class, at = t, secs = secs }
    return secs
end

-- The mob's last CHASING speed, remembered SPEED_MEMORY seconds. A mob
-- standing in melee reads 0, and one shuffling round us in melee reads its
-- WALK speed -- neither says how fast it chases, so only a sample taken out of
-- its reach (d > MOB_REACH_YD) is kept (review round 1, L3). A remembered slow
-- is forgotten when the snare that was on it reads gone. Entries older than
-- SPEED_PRUNE are dropped, whoever they were.
function K:_mobSpeed(guid, live, d, snared)
    local t = now()
    local m = self._speeds or {}
    self._speeds = m
    for g, e in pairs(m) do
        if (t - (e.at or 0)) > K.SPEED_PRUNE then m[g] = nil end
    end
    if type(guid) ~= "string" then return nil end
    local e = m[guid]
    if e and e.snared == true and snared == false then m[guid] = nil; e = nil end
    if type(live) == "number" and live > 0 and type(d) == "number" and d > K.MOB_REACH_YD then
        e = { s = live, at = t }
        m[guid] = e
    end
    if e then
        if snared ~= nil then e.snared = snared end
        if (t - e.at) <= K.SPEED_MEMORY then return e.s end
    end
    return nil
end

-- Is someone ELSE holding fire (a pull being opened, a drag)? Ours is not.
function K:_othersHold(PC)
    if not (PC and PC.IsHoldingFire) then return false end
    local ok, holding = pcall(PC.IsHoldingFire, PC)
    if not ok then return true end
    if not holding then return false end
    return PC._holdUntil ~= self._myHold
end

function K:_hold(PC)
    pcall(function()
        PC:HoldFire(K.REQ_SECS)
        self._myHold = PC._holdUntil
    end)
end

function K:_unhold(PC)
    if self._myHold and PC and PC._holdUntil == self._myHold then PC._holdUntil = nil end
    self._myHold = nil
end

-- Is EVERY living attacker on us slowed, rooted or held? true / false, nil when
-- the list cannot be read. A field that does not read counts as "not slowed":
-- the safe answer for a multi-mob fight is to stand and fight, never to kite.
function K:_allSlowed()
    local T = AA.Threat
    if not (T and T.GetEngagedUnits) then return nil end
    local ok, list = pcall(T.GetEngagedUnits, T)
    if not (ok and type(list) == "table") then return nil end
    local seen = false
    for i = 1, #list do
        local o = list[i]
        local dead
        pcall(function() dead = o.dead end)
        if dead ~= true then
            seen = true
            local held = false
            pcall(function()
                held = (o.rooted == true or o.stunned == true or o.incapacitated == true
                    or o.feared == true or o.snared == true)
            end)
            if not held then return false end
        end
    end
    if not seen then return nil end
    return true
end

-- Per-mob pet-less kite bookkeeping: failed bursts in a row, bursts spent, the
-- slow wait. Reset on a new mob / the fight ending; the fail count also resets
-- when the mob becomes slowed (a slow is the thing that makes a kite work).
function K:_kiteState(r, t)
    local ks = self._kite
    if ks and (ks.guid ~= r.guid or r.inCombat ~= true) then ks = nil end
    if not ks then ks = { guid = r.guid, fails = 0, bursts = 0 }; self._kite = ks end
    local slowed = type(K.MobSpeed(r)) == "number" and K.MobSpeed(r) > 0
    if slowed and not ks.slowed then ks.fails = 0; ks.announced = nil end
    ks.slowed = slowed
    if r.slowReady == true then ks.slowSince = ks.slowSince or t else ks.slowSince = nil end
    r.kiteFails, r.bursts = ks.fails, ks.bursts
    r.slowWaited = ks.slowSince and (t - ks.slowSince) or 0
    return ks
end

-- A pet-less kite burst ended: did it open range? (nil distance = no verdict.)
function K:_burstDone(step, r, failed)
    local ks = self._kite
    if not (ks and step and step.kite and ks.guid == step.guid) then return end
    ks.bursts = ks.bursts + 1
    local gain
    if type(r) == "table" and type(r.d) == "number" and type(step.d0) == "number" then gain = r.d - step.d0 end
    if gain == nil and not failed then return end
    if failed or gain < K.KITE_MIN_GAIN_YD then ks.fails = ks.fails + 1 else ks.fails = 0 end
    if ks.fails >= K.KITE_FAIL_MAX and not ks.announced then
        ks.announced = true
        if AA.Log and AA.Log.Warn then
            pcall(AA.Log.Warn, AA.Log, "Kiting", "hunter: cannot open range, meleeing")
        end
    end
end

function K:_read(C, PC, class)
    local r = { enabled = true, class = class }
    r.inCombat = AA.SafeBool and AA.SafeBool(false, UnitAffectingCombat, "player") or false
    local okF, forb = pcall(PC.SpotForbidden, PC)
    r.forbidden = not (okF and forb == false and not self:_othersHold(PC))
    local tgt, pl = C.target, C.player
    r.target = tri(function() return tgt.exists and not tgt.dead and tgt.enemy end)
    if r.target ~= true then return r end
    pcall(function() r.guid = tgt.guid end)
    if type(r.guid) ~= "string" then r.target = nil return r end
    pcall(function() r.d = num(tgt.distance) end)
    r.mobCasting = tri(function() return (tgt.casting or tgt.channeling) and true or false end)
    -- Does it fight us or our pet? (the attacker set, or the pet's own target)
    do
        local eng = false
        pcall(function()
            local set = AA.Threat and AA.Threat.AttackerSet and AA.Threat:AttackerSet() or nil
            if type(set) == "table" and set[r.guid] ~= nil then eng = true end
        end)
        if not eng then
            pcall(function()
                if AA.SafeBool(false, UnitExists, "pettarget") and AA.Unwrap(UnitGUID("pettarget")) == r.guid then
                    eng = true
                end
            end)
        end
        r.engaged = eng
        local px, py, pz = playerPos()
        local mx, my, mz
        pcall(function() mx, my, mz = tgt.position() end)
        mx, my, mz = num(mx), num(my), num(mz)
        local L = AA.Lidar
        if px and mx and mz and L and L.LosBlocked then
            local okL, bl = pcall(L.LosBlocked, L, px, py, pz, mx, my, mz)
            if okL and (bl == true or bl == false) then r.los = bl end
        end
    end
    r.casting = tri(function() return (pl.casting or pl.channeling) and true or false end)
    if class == "HUNTER" then
        pcall(function() r.casterType = K.CasterName(tgt.name) end)
        pcall(function()
            local n = C.enemies and C.enemies:Count(K.MOB_REACH_YD)
            if type(n) == "number" then r.meleeAdds = n end
        end)
    end
    pcall(function()
        local a, b = tgt.target.guid, pl.guid
        if type(a) == "string" and type(b) == "string" then r.onUs = (a == b) end
    end)
    pcall(function()
        local T = AA.Threat
        if T and T.AttackerCount then r.attackers = num(T:AttackerCount()) end
    end)
    r.rooted = tri(function() return tgt.rooted end)
    r.disabled = tri(function() return (tgt.stunned or tgt.incapacitated or tgt.feared) and true or false end)
    r.snared = tri(function() return tgt.snared end)
    local live
    pcall(function() live = num(tgt.speed) end)
    r.mobSpeed = self:_mobSpeed(r.guid, live, r.d, r.snared)
    pcall(function() r.mySpeed = num(pl.speed2) end)
    -- When we last FINISHED a cast, instants and Auto Shot included (the
    -- combat log's SPELL_CAST_SUCCESS by our guid; nil when the log is off).
    pcall(function() r.lastCastAt = num(pl.lastCastAt) end)
    pcall(function() r.swing = num(tgt.swingRemains) end)
    r.castTime = self:_castTime(class, C)
    if class == "HUNTER" then
        local b = self:_backoffInfo()
        if b then
            r.backoffYd, r.startYd, r.slowReady = b.yd, b.start, b.slowReady
            if (r.attackers or 0) > 1 then r.allSlowed = self:_allSlowed() end
        end
    end
    return r
end

-- === THE TICK ============================================================
--
-- From QuestEngine's meleeSpotOwns, on every in-reach fight tick, BEFORE it
-- asks PullControl whether a spot is live. Returns true while a step is being
-- walked (the engine then walks it instead of facing and stopping).
-- Will the kite step the character away right now? A step walking, or a "step" decision
-- (this tick or last) whose spot search has not just been refused (aggro ring, LoS, escort, no
-- walkable spot). The hunter bundle asks before it gives up melee for a caster in the dead
-- zone: a refused step must never leave the character neither shooting, swinging nor moving.
function K:WillStep()
    local t = now()
    if self._step then return true end
    if self._pickFailAt and (t - self._pickFailAt) < (K.PICK_RETRY + 1.0) then return false end
    return self._lastAct == "step" and self._lastActAt ~= nil and (t - self._lastActAt) < 1.5
end

function K:Tick()
    -- A tame in hand (QuestEngine._tameHold): no slows, no backpedal on the beast.
    do
        local QE = AA.QuestEngine
        if QE and QE.TameHoldGuid and QE.TameHoldGuid() then return false end
    end
    local PC = AA.PullControl
    if not (PC and PC.RequestMeleeSpot and PC.ReleaseMeleeSpot and PC.SpotForbidden) then return false end
    local isClassic = false
    pcall(function() isClassic = AA.Flavour:IsClassic() and true or false end)
    local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
    if not (isClassic and C and C.target and C.player) then return false end
    local class = K.PlayerClass()
    if not self:Enabled() then self:_end(PC, nil) return false end

    local t = now()
    local r = self:_read(C, PC, class)
    -- ANY cast of ours since the last step began resets the step budget
    -- (review round 1, L4): a cast-time spell in progress, or a finished
    -- cast (instants, Auto Shot) the combat log saw.
    if r.casting == true or (type(r.lastCastAt) == "number" and self._chainAt
        and r.lastCastAt > self._chainAt) then
        self._chain = 0
    end
    -- A new fight (or a new mob): a new anchor and a fresh chain.
    if self._fight and (self._fight.guid ~= r.guid or r.inCombat ~= true) then
        self._fight = nil
        self._chain = 0
        self._lastEnd = nil
    end
    r.chain = self._chain or 0
    r.sinceStep = self._lastEnd and (t - self._lastEnd) or nil
    if type(r.backoffYd) == "number" then self:_kiteState(r, t) end
    -- A kite already on against THIS mob (a burst within KITE_TTL) keeps going to the
    -- stop distance (start + KITE_STOP_EXTRA): no flicker at the start line.
    r.kiteEngaged = (self._fight and self._fight.guid == r.guid and type(r.sinceStep) == "number"
        and r.sinceStep < K.KITE_TTL) and true or nil
    local act, why, len, tag = K.Decide(r)
    self._lastAct, self._lastActAt = act, t
    if act == "hold" and why ~= self._lastHoldWhy and r.attackers and r.attackers > 1 then
        self._lastHoldWhy = why
        self:_trace("%s", tostring(why))
    end
    -- The stand-off is kept up only while this is still a mob worth kiting
    -- (slowed, rooted, held, or a hunter's pet holds it) -- review round 1, L1.
    if self._fight and act ~= "off" and K.Kitable(r) then self._fight.liveAt = t end

    local step = self._step
    if step then
        local px, py = playerPos()
        local sd
        if px then sd = ((step.x - px) ^ 2 + (step.y - py) ^ 2) ^ 0.5 end
        local nxt, nwhy, failed = K.StepNext(step, r, t, sd, step.dz and "dz" or act)
        if nxt == "walk" and step.los and r.los == false then nxt, nwhy = "done", "line of sight reached" end
        if nxt ~= "walk" then
            if not step.dz then self:_burstDone(step, r, failed) end
            self:_end(PC, nwhy, failed)
            return false
        end
        local ok, granted = pcall(PC.RequestMeleeSpot, PC, K.WHO, step.x, step.y, step.z, K.REQ_SECS)
        if not (ok and granted) then self:_end(PC, "the spot was refused", true) return false end
        self:_hold(PC)
        self:_faceMove(C, r, step.kite)
        return true
    end

    -- NO LINE OF SIGHT to something fighting us or the pet: move into it (LosPlan).
    if not step and K.CLASSES[r.class] and r.target == true and r.inCombat == true and r.forbidden == false then
        if self:_losTick(C, PC, r, t) then return true end
    end

    -- THE DEAD ZONE (hunter): no melee, no shot at 5-8.2 yd -> move (backs out / closes in).
    if not step and class == "HUNTER" and r.target == true and r.inCombat == true and r.forbidden == false then
        local okD, began = pcall(self._deadZoneTick, self, C, PC, r, t)
        if okD and began then return true end
    end

    if act ~= "step" then
        self:_unhold(PC)
        return false
    end
    if self._pickFailAt and (t - self._pickFailAt) < K.PICK_RETRY then return false end
    local px, py, pz = playerPos()
    local mx, my, mz
    pcall(function() mx, my, mz = C.target.position() end)
    mx, my, mz = num(mx), num(my), num(mz)
    if not (px and mx) then return false end
    local maxYd
    pcall(function() maxYd = AA.Config:Get(K.CFG_MAX, K.DEFAULT_MAX_YD) end)
    local fight = self._fight
    local spot, swhy = K.PickSpot({
        px = px, py = py, pz = pz, mx = mx, my = my, len = len,
        rings = self:_rings(), ax = fight and fight.ax, ay = fight and fight.ay,
        maxYd = K.MaxYd(maxYd),
        escortOk = function(x, y) return K.EscortOk(x, y, "backpedal burst") end,
        ground = function(x, y) return K.Ground(x, y, pz) end,
        los = function(x, y, z) return K.Sees(x, y, z, mx, my, mz) end,
        walkable = function(x, y, z)
            if not PC.CanStandAt then return true end
            return PC:CanStandAt(x, y, z)
        end,
    })
    if not spot then
        self._pickFailAt = t
        self:_trace("no step: %s", tostring(swhy))
        return false
    end
    local ok, granted = pcall(PC.RequestMeleeSpot, PC, K.WHO, spot.x, spot.y, spot.z, K.REQ_SECS)
    if not (ok and granted) then
        self._pickFailAt = t
        self:_trace("no step: the spot was refused")
        return false
    end
    if not self._fight then self._fight = { guid = r.guid, ax = px, ay = py, liveAt = t } end
    self._chain = (self._chain or 0) + 1
    self._chainAt = t
    self._step = { guid = r.guid, x = spot.x, y = spot.y, z = spot.z, at = t, d0 = r.d, kite = (tag == "kite") }
    self._pickFailAt = nil
    self:_hold(PC)
    self:_faceMove(C, r, tag == "kite")
    self:_trace("step %.1fyd (%+d deg) -- %s, at %.1fyd", len, spot.off, tostring(why), r.d or -1)
    return true
end

-- The dead-zone nudge. True when a step was begun. Aggro rings are ignored (we are in combat
-- already); LoS, ground (drops, water), walkability and the escort keep are respected. Bounded:
-- DZ_MAX_NUDGES per target, DZ_GAP_SECS apart; one log line per target.
function K:_deadZoneTick(C, PC, r, t)
    local dz = self._dz
    if not dz or dz.guid ~= r.guid then
        dz = { guid = r.guid, n = 0, at = -100, start = t, lastDmg = t }
        self._dz = dz
    end
    -- THE DAMAGE WATCHDOG: the target health has not dropped for DZ_NODMG_SECS of combat.
    local tgt = C.target
    local hp
    pcall(function()
        local h, hm = tgt.hp, tgt.hpMax
        if type(h) == "number" and type(hm) == "number" and hm > 0 and h > 0 then hp = h end
    end)
    if hp then
        if dz.hp == nil or hp < dz.hp then dz.lastDmg = t end
        dz.hp = hp
    end
    local noDmg = hp ~= nil and (t - dz.lastDmg) >= K.DZ_NODMG_SECS and (t - dz.start) >= K.DZ_NODMG_SECS
    if noDmg and not dz.warned and type(r.d) == "number" and r.d <= 12 then
        dz.warned = true
        if AA.Log and AA.Log.Warn then
            pcall(AA.Log.Warn, AA.Log, "Kiting", "no damage dealt in %d s: range? (%.1f yd from the target) -- "
                .. "forcing the dead-zone fix", K.DZ_NODMG_SECS, r.d)
        end
    end
    local d = r.d
    local plan, len = K.DeadZonePlan(d, false)
    if not plan then return false end
    local moving
    pcall(function() moving = tgt.moving end)
    if moving == true and not noDmg then return false end        -- it is coming to us (or running): not a stand-off
    if dz.n >= K.DZ_MAX_NUDGES or (t - dz.at) < K.DZ_GAP_SECS then return false end
    local px, py, pz = playerPos()
    local mx, my, mz
    pcall(function() mx, my, mz = tgt.position() end)
    mx, my, mz = num(mx), num(my), num(mz)
    if not (px and mx) then return false end
    local function walkable(x, y, z)
        if not PC.CanStandAt then return true end
        return PC:CanStandAt(x, y, z)
    end
    local spot
    local function closeSpot(l)
        local ux, uy = mx - px, my - py
        local n = (ux * ux + uy * uy) ^ 0.5
        if n < 0.01 then return nil end
        ux, uy = ux / n, uy / n
        local x, y = px + ux * l, py + uy * l
        local s = K.PATH_SAMPLE_YD
        while s < l do
            local okG, gz = pcall(K.Ground, px + ux * s, py + uy * s, pz)
            if not (okG and type(gz) == "number") then return nil end
            s = s + K.PATH_SAMPLE_YD
        end
        local okG, gz = pcall(K.Ground, x, y, pz)
        if not (okG and type(gz) == "number") then return nil end
        if not K.EscortOk(x, y, "dead-zone nudge") then return nil end
        local okW, can = pcall(walkable, x, y, gz)
        if not (okW and can == true) then return nil end
        return { x = x, y = y, z = gz }
    end
    if plan == "back" then
        local s2 = K.PickSpot({
            px = px, py = py, pz = pz, mx = mx, my = my, len = len, rings = {}, maxYd = 60,
            escortOk = function(x, y) return K.EscortOk(x, y, "dead-zone nudge") end,
            ground = function(x, y) return K.Ground(x, y, pz) end,
            los = function(x, y, z) return K.Sees(x, y, z, mx, my, mz) end,
            walkable = walkable,
        })
        if s2 then spot = s2 else
            plan = "close"
            len = math.max(1.5, d - K.DZ_CLOSE_TO_YD)
        end
    end
    if plan == "close" then spot = closeSpot(len) end
    if not spot then return false end
    local ok, granted = pcall(PC.RequestMeleeSpot, PC, K.WHO, spot.x, spot.y, spot.z, K.REQ_SECS)
    if not (ok and granted) then return false end
    dz.n, dz.at = dz.n + 1, t
    self._step = { guid = r.guid, x = spot.x, y = spot.y, z = spot.z, at = t, d0 = r.d, kite = (plan == "back"), dz = true }
    self:_hold(PC)
    self:_faceMove(C, r, plan == "back")
    if not dz.said and AA.Log and AA.Log.Info then
        dz.said = true
        local nm
        pcall(function() nm = tgt.name end)
        if plan == "back" then
            pcall(AA.Log.Info, AA.Log, "Kiting", "dead zone: %.1f yd from %s, stepping back %.1f yd to shoot", d, tostring(nm or "the target"), len)
        else
            pcall(AA.Log.Info, AA.Log, "Kiting", "dead zone: %.1f yd from %s, closing to melee", d, tostring(nm or "the target"))
        end
    end
    return true
end

-- One tick of the LoS reposition. True when a step was begun.
function K:_losTick(C, PC, r, t)
    local ls = self._los
    if not ls or ls.guid ~= r.guid then ls = { guid = r.guid, tries = 0 }; self._los = ls end
    if r.los == false then ls.tries, ls.waitFrom = 0, nil end
    local closing = type(ls.lastD) == "number" and type(r.d) == "number" and r.d < ls.lastD - 0.3
    ls.lastD = r.d
    if closing and r.los ~= false then ls.waitFrom = ls.waitFrom or t end
    local keep = (self:_backoffYd()) or K.BACKOFF_DEFAULT_YD
    local act, why, len = K.LosPlan({ engaged = r.engaged, los = r.los, d = r.d, keepGap = keep,
        tries = ls.tries, closing = closing or (ls.waitFrom ~= nil), waited = ls.waitFrom and (t - ls.waitFrom) or 0 })
    if act ~= "approach" then return false end
    local px, py, pz = playerPos()
    local mx, my, mz
    pcall(function() mx, my, mz = C.target.position() end)
    mx, my, mz = num(mx), num(my), num(mz)
    if not (px and mx and mz) then return false end
    local dist = ((mx - px) ^ 2 + (my - py) ^ 2) ^ 0.5
    if dist < 1 then return false end
    local base = math.atan2(my - py, mx - px)
    local pick
    for _, deg in ipairs({ 0, 40, -40, 80, -80 }) do
        local a = base + math.rad(deg)
        local x, y = px + math.cos(a) * len, py + math.sin(a) * len
        local z = K.Ground(x, y, pz)
        local ok = z ~= nil
        if ok and PC.CanStandAt then local okW, can = pcall(PC.CanStandAt, PC, x, y, z); ok = okW and can == true end
        if ok then
            -- never closer than the keep-gap after the step
            if (((mx - x) ^ 2 + (my - y) ^ 2) ^ 0.5) >= keep and K.EscortOk(x, y, "line-of-sight step") then
                local c = { x = x, y = y, z = z, deg = deg, sees = K.Sees(x, y, z, mx, my, mz) }
                if c.sees then pick = c break end
                pick = pick or c
            end
        end
    end
    if not pick then return false end
    local ok, granted = pcall(PC.RequestMeleeSpot, PC, K.WHO, pick.x, pick.y, pick.z, K.REQ_SECS)
    if not (ok and granted) then return false end
    ls.tries = ls.tries + 1
    self._step = { guid = r.guid, x = pick.x, y = pick.y, z = pick.z, at = t, d0 = r.d, kite = false, los = true }
    self:_trace("step %.1fyd (%+d deg) toward line of sight -- %s, at %.1fyd", len, pick.deg, tostring(why), r.d or -1)
    return true
end

-- === THE ENGINE'S STAND-OFF WHILE A KITE IS ON ===========================
--
-- The quest engine stands a ranged class at its approach range (8 yd by
-- default) and walks back in when the mob is further -- which would undo every
-- step. So while a kite is on against `guid` (a step was taken this fight, and
-- the decision has not been "off" for KITE_TTL), its in-reach range for that
-- mob is at least STANDOFF_YD: inside every classic filler's 30 yd (Auto Shot
-- 35). StepLength never lets a step end past STANDOFF_YD - 1 (counting the
-- mob standing still), so a step cannot carry us out of the engine's reach.
-- Kept up only while the mob is still worth kiting (K.Kitable); any other
-- mob, any other class, or no kite: `hold` unchanged.
K.KITE_TTL    = 4

function K.HoldRange(fight, guid, hold, t)
    if type(fight) ~= "table" or guid == nil or fight.guid ~= guid then return hold end
    if type(fight.liveAt) ~= "number" or (t - fight.liveAt) > K.KITE_TTL then return hold end
    if type(hold) ~= "number" or hold < K.STANDOFF_YD then return K.STANDOFF_YD end
    return hold
end

function K:HoldFor(guid, hold)
    local h = K.HoldRange(self._fight, guid, hold, now())
    return K.HunterHold(self:_hunterOn(), h)
end

-- A HUNTER'S IN-REACH RANGE IS NEVER INSIDE HIS DEAD ZONE (issue 21). The engine
-- stands a ranged character at approachRanged, which ships as 8 -- the exact
-- 8 yd Auto Shot minimum -- so every pull walked the hunter to the edge of the
-- dead zone and every mob that closed a yard put it inside. Pure: `on` is
-- "this is a hunter and the kite is on".
function K.HunterHold(on, hold)
    if on ~= true then return hold end
    if type(hold) ~= "number" or hold < K.HUNTER_HOLD_YD then return K.HUNTER_HOLD_YD end
    return hold
end

-- Class and switch, cached a few seconds: asked twice per fight tick.
function K:_hunterOn()
    local t = now()
    local c = self._hunterAt
    if c and (t - c.at) < 3 then return c.on end
    local on = false
    pcall(function()
        local isClassic = AA.Flavour and AA.Flavour:IsClassic() and true or false
        on = isClassic and K.PlayerClass() == "HUNTER" and self:Enabled() == true
    end)
    self._hunterAt = { at = t, on = on }
    return on
end

-- === FACE THE MOB WHILE STEPPING (aa/systems/face_move.lua) ==============
--
-- Each tick a step is walked: keep looking at the mob, strafing or backing
-- (Steering picks the keys). A step RACES the mob -- its length and "does it
-- pay" assume a full-speed run -- so the lease says racing: FaceMove backs
-- only from a mob that is rooted, held, or slower than a backpedal; against
-- anything quicker the step is a plain run unless it needs no back key.
-- Casting is unchanged: hold-fire stays up for the step.
function K.FaceInfo(r, kite)
    r = r or {}
    local s = K.MobSpeed(r)
    -- A pet-less kite burst BACKPEDALS (owner): not a race against the mob, a
    -- short stutter-step that keeps it in view so the next shot can fire.
    -- Against a SLOWED mob FaceMove's own race rule decides (backpedal only if the
    -- mob is slower than a backpedal can out-gain, else a plain run: a backpedal
    -- at 4.5 yd/s gains nothing on a 3.8+ yd/s mob). An unslowed mob is
    -- backpedalled from regardless; the progress test then ends the kite.
    if kite then
        local slowedNum = (type(s) == "number" and s > 0)
        return { racing = slowedNum, rooted = (s == 0), held = (s == "held"),
                 slowed = slowedNum or nil, backpedal = true,
                 speed = (type(s) == "number") and s or nil }
    end
    -- A mob that is not attacking us (a hunter's pet has it) is not racing us.
    return { racing = true, rooted = (s == 0), held = (s == "held") or r.onUs == false,
             speed = (type(s) == "number") and s or nil }
end

function K:_faceMove(C, r, kite)
    local FM = AA.FaceMove
    if not (FM and FM.Watch) then return end
    pcall(function()
        local info = K.FaceInfo(r, kite)
        pcall(function() info.name = C.target.name end)
        FM:Watch(function() return C.target.position() end, K.WHO, K.REQ_SECS, info)
    end)
end

-- `failed`: the step did not get us clear (stuck, caught, refused, too long).
-- Then no new step until we have cast (review round 1, M2): the chain is
-- spent, and only a cast of ours resets it.
function K:_end(PC, why, failed)
    if failed then self._chain = K.CHAIN_MAX end
    if self._step then
        self._step = nil
        self._lastEnd = now()
        pcall(PC.ReleaseMeleeSpot, PC, K.WHO)
        pcall(function() if AA.FaceMove then AA.FaceMove:Release(K.WHO) end end)
        if why then self:_trace("step over -- %s", why) end
    end
    self:_unhold(PC)
end

-- Rings of mobs NOT in this fight, padded. nil when they cannot be read.
function K:_rings()
    local Aggro = AA.Aggro
    if not (Aggro and Aggro.Rings) then return nil end
    local ok, rings, readable = pcall(Aggro.Rings, Aggro, 40)
    if not (ok and type(rings) == "table" and readable ~= false) then return nil end
    local set
    pcall(function() set = AA.Threat and AA.Threat.AttackerSet and AA.Threat:AttackerSet() end)
    local out = {}
    for i = 1, #rings do
        local g = rings[i]
        if type(g.x) == "number" and type(g.y) == "number" and type(g.r) == "number"
            and not (type(set) == "table" and g.guid ~= nil and set[g.guid]) then
            out[#out + 1] = { x = g.x, y = g.y, r = g.r + K.RING_PAD }
        end
    end
    return out
end

-- The floor at (x, y) nearest our feet, or nil: a drop or rise past MAX_DZ,
-- water deeper than DRY_MAX, or any reader that cannot say.
function K.Ground(x, y, pz)
    local MT = AA.MapTravel
    if not (MT and MT.GroundZNear and type(pz) == "number") then return nil end
    local okZ, gz = pcall(MT.GroundZNear, x, y, pz)
    gz = okZ and num(gz) or nil
    if not gz or math.abs(gz - pz) > K.MAX_DZ then return nil end
    local depthAt = AA.WaterDepthAt
    if type(depthAt) ~= "function" then return nil end
    local okW, depth = pcall(depthAt, x, y, gz)
    depth = okW and num(depth) or nil
    if not depth or depth > K.DRY_MAX then return nil end
    return gz
end

-- Line of sight from a spot (its ground z) to the mob, chest height both ends
-- (Lidar:LosBlocked). true only on a plain "not blocked".
function K.Sees(x, y, z, mx, my, mz)
    local L = AA.Lidar
    if not (L and L.LosBlocked) or type(z) ~= "number" or type(mz) ~= "number" then return false end
    local ok, blocked = pcall(L.LosBlocked, L, x, y, z, mx, my, mz)
    return ok and blocked == false
end

function K:_trace(fmt, ...)
    if AA.Log and AA.Log.Debug then pcall(AA.Log.Debug, AA.Log, "Kiting", fmt, ...) end
end

return K
