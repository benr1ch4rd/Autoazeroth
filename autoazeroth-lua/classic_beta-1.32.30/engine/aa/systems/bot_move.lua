-- aa/systems/bot_move.lua -- execute the rotations' own PvP movement decisions.
--
-- === WHAT THIS IS ===
--
-- Advanced rotations decide where to move and call AA.BotForceMove with
-- the target, distance, reason, priority and casting policy. Those calls
-- are gated on AA.arenabot and need a movement handler in this host.
--
-- This file provides the missing half: the AA.BotForceMove contract + a small
-- executor that turns "get within N yards of unit X" into actual movement, so
-- the rotation's own tactics drive the character. It is the shared layer for
-- arena AND rated BGs -- both are rotation-driven, not mode-specific.
--
-- === Movement contract used by advanced rotations ===
--
--   AA.BotForceMove(target, dist, reason, prio, ignoreCasting)
--       target        a unit object (AA.healer, AA.ccTarget, ...) with
--                     :position() and .exists
--       dist          desired yards to be WITHIN of target
--       reason        string tag; a block cancels only its OWN move by matching it
--       prio          number; a higher-priority move is not displaced by a lower one
--       ignoreCasting bool; move even while casting (dep/control StopMoving reads this)
--   AA.BotForceMoveCancel()          clears the active move
--   AA.botForceMove = { target, reason, ignoreCasting, dist, prio }   state table
--
-- Blocks call BotForceMove EVERY tick while they want the move and Cancel (guarded
-- by reason) when satisfied. So a move that stops being refreshed is stale and is
-- expired here rather than trusted forever.
--
-- === MOVEMENT PRIMITIVE: WASD STEER, NOT CLICK-TO-MOVE ===
--
-- Owner, 2026-08-10: "I don't want to use click to move though, steer with WASD."
-- AA.Steering already drives MoveForwardStart / Strafe / TurnLeft-Right /
-- SetPlayerFacing (the key primitives), which is responsive and does not get
-- swallowed the way ClickToMove does. This executor drives Steering.
--
-- Keep the movement contract stable when tuning distances, facing and line of sight.
-- In-game observations cover steering and moving to cover to break line of sight.
local Host, AA = ...

local LOG = "BotMove"
local BotMove = { _active = false }

-- A move that has not been refreshed within this many seconds is treated as
-- abandoned (the block stopped asking without cancelling). Two-ish rotation ticks.
local STALE_SECONDS = 0.4
-- Re-evaluate movement at ~10 Hz. Slower feels laggy in a duel; faster is wasted
-- against a unit that only updates its own position each frame anyway.
local TICK = 0.1

-- === THE SLOW-TICK WATCHDOG REPORTS SIGNAL, NOT VOLUME ====================
--
-- MEASURED from one real session's log (2.187.102, 1,132 lines total):
-- **678 of them were the SAME "SLOW TICK ... reason=parked -- in position"
-- line**, i.e. 60% of everything the engine said all session, from one
-- unthrottled Warn. Combined with BotCast's 347 that left roughly 8% of the log
-- for everything else -- so a real error had to be spotted in a wall of
-- identical warnings. A diagnostic that drowns the log has stopped being a
-- diagnostic.
--
-- It is NOT deleted: this watchdog is what caught the arena backend problem
-- (see arena_nav.lua, the 1016 ms measurement), and losing it would make the
-- next perf regression invisible. Instead it is throttled and AGGREGATED, the
-- same shape BotCast already uses for repeated casts -- report the first one
-- immediately so there is never a blind spot, then at most one line per window
-- carrying the COUNT and the WORST case, which is strictly more information
-- than 678 copies of the median.
local SLOW_TICK_MS      = 30   -- warn above this many ms in one tick
local SLOW_REPORT_EVERY = 10   -- seconds between aggregated reports
-- The HEAVY positioning search (ring-sample LoS) runs at this slower cadence to
-- keep the trace load down -- the freeze suspect. Steering keeps movement/facing
-- smooth at 50Hz regardless, and survival (AA.botForceMove) is never throttled.
local HEAVY_INTERVAL = 0.2   -- ~5 Hz

local function now()
    return (GetTime and GetTime()) or 0
end

-- === THE CONTRACT ========================================================
--
-- CRITICAL: the vendored rotations bind AA to the engine table (2.145.0).
-- So a rotation's movement block calling `AA.BotForceMove(...)` / reading
-- Both BotForceMove and botForceMove are engine methods inside rotations. We
-- implement these on V2's AA, so unless we ALSO put them on AA.Engine every block
-- calls a nil value. Measured live 2026-08-10: the resto shaman's Spirit Link
-- block threw "attempt to call a nil value" 693x the moment arenabot enabled it.
-- setForceMove mirrors the STATE onto AA.Engine; _bindEngine mirrors the
-- FUNCTIONS. Both must be in place before any block can fire.
local function setForceMove(m)
    AA.botForceMove = m
    local LN = AA.Engine
    if LN then LN.botForceMove = m end
end

-- Set/refresh the active force-move. Priority-arbitrated: a lower-priority call
-- does NOT displace a higher-priority move that is still live, which is what
-- lets "Stun" (prio 5) and "restoStackSpiritLink" (prio 8) coexist without the
-- weaker one stealing the character.
function AA.BotForceMove(target, dist, reason, prio, ignoreCasting)
    prio = tonumber(prio) or 5
    dist = tonumber(dist) or 5
    local cur = AA.botForceMove
    if cur and cur.reason ~= reason and (cur._at and (now() - cur._at) < STALE_SECONDS)
        and (tonumber(cur.prio) or 0) > prio then
        return  -- a fresher, higher-priority different move holds the wheel
    end
    setForceMove({
        target = target,
        dist = dist,
        reason = reason,
        prio = prio,
        ignoreCasting = ignoreCasting and true or false,
        _at = now(),
    })
    -- === SAY WHEN THE WHEEL CHANGES HANDS, AND ONLY THEN ==================
    --
    -- The owner has now reported a sortie going wrong twice, and the log could
    -- not show the sortie lifecycle at all -- there was no line for a claim
    -- being granted or dropped, so "the rotation asked to walk in" and "nothing
    -- asked" were indistinguishable after the fact.
    --
    -- TRANSITIONS ONLY. Every movement block re-calls this EVERY tick while it
    -- wants the move (see THE CONTRACT above), so an unguarded line here would
    -- be the 678-identical-lines log the slow-tick note at the top of this file
    -- was written about. Debug, never Info: INFO+ reaches customer chat
    -- (aa/core/logging.lua).
    if not cur or cur.reason ~= reason then
        AA.Log:Debug(LOG, "force-move GRANTED: %s (within %.1fyd, prio %d)",
            tostring(reason), dist, prio)
    end
end

function AA.BotForceMoveCancel()
    -- Read BEFORE clearing, so the line can name what was dropped. Guarded on a
    -- claim actually existing: some movement blocks call Cancel unconditionally
    -- every tick, and logging those would be per-tick spam.
    local cur = AA.botForceMove
    setForceMove(nil)
    if cur then
        AA.Log:Debug(LOG, "force-move CANCELLED: %s", tostring(cur.reason))
    end
    if AA.BotMove then AA.BotMove:_stopSteer() end
end

-- Put the contract FUNCTIONS on the engine table so the vendored rotations
-- (AA is the engine handle) resolve AA.BotForceMove / AA.BotForceMoveCancel. Idempotent;
-- called at load and again on every SetActive, so load-order can never leave a
-- movement block staring at a nil.
local function bindEngineContract()
    local LN = AA.Engine
    if not LN then return end
    LN.BotForceMove = AA.BotForceMove
    LN.BotForceMoveCancel = AA.BotForceMoveCancel
end

-- === WHY DID WE NOT STOMP THAT TOTEM? ====================================
--
-- Owner, 2026-09-05: "totem stomp is still a big issue, the list of totems is
-- never put into the list so it never destroys them". That is the THIRD report,
-- after two fixes aimed at the LIST (aa/systems/lists.lua:54-80 and :500-530).
--
-- MEASURED live, build 2.187.114, 2026-09-05, and the list is no longer the
-- problem:
--     AA.Engine.GetList("pvp_totems")      28 keys, [5913] and [60561] present
--     AA.Lists:EntryCount("pvp_totems")    28, active profile Master (the
--                                          character's config file carries no
--                                          `lists` node at all, so Master IS
--                                          AA.ListDefaults.pvpTotems)
--     AA.Engine.listDefaults.pvp_totems    28
--     log, at boot: "GetList seam re-installed after the engine walk"
-- so both earlier fixes are live and doing their job.
--
-- The OM bucket is not the problem either. The GEO telemetry further down this
-- file recorded, through the whole 16:53 arena of that session:
--     totems=3 best=Earthgrab Totem hp=23099 d=3.5
-- for twenty seconds unbroken, plus Grounding Totem hp=50, Healing Stream
-- hp=127046 and Healing Tide hp=265641. AA.Engine.totems is filtered THROUGH
-- GetList("pvp_totems") (aa/ported/utils/unit.lua:881), so a populated bucket
-- re-proves the list on its own.
--
-- What is left is the BAND the rotation asks with. aa/ported/helpers/stomp.lua
-- :74-80 keeps a totem only while health <= options.below and health >=
-- options.above, and the loaded bundle asks with:
--     ShadowWordPain "stomp"                below = 5000
--     MindBlast / Smite / Penance "stomp"   above = 30000
-- and the PvP VOIDWEAVER rotation (priest_discipline_rotation_pvp-voidweaver
-- .lua:60) lists ONLY the ShadowWordPain entry -- so under Voidweaver nothing
-- above 5000 HP can be selected at all, and even under Oracle
-- 5000 < 23099 < 30000 leaves that Earthgrab unselectable by every branch.
--
-- Those bands are vendored (aa/rotations/ is byte-compared: read only) so this
-- does not touch them. It makes the next occurrence answer itself instead: one
-- Debug line naming the CALLER, the band it asked with, and the totems it
-- refused. Two live probe sessions have now been spent on a question the log
-- should have answered, which is the gap this closes.
local STOMP_TRACE_GAP = 3.0     -- seconds between lines, PER BAND
local stompTracedAt = {}

-- The bucket, as text. Every read is inside a pcall because a totem's fields can
-- come back SECRET under engine taint (MD/03-engine/midnight-secret-taint.md) --
-- tostring on a secret throws, and a throw here must cost the line, not the ask.
local function stompBucketText()
    local LN = AA.Engine
    local list = LN and LN.totems
    if type(list) ~= "table" then return 0, "bucket unreadable" end
    local n = #list
    if n == 0 then return 0, "bucket empty" end
    local parts = {}
    for i = 1, math.min(n, 6) do
        local u = list[i]
        local text
        pcall(function()
            text = string.format("%s(%s) hp=%s",
                tostring(u.name), tostring(u.id), tostring(u.health))
        end)
        -- Distance is appended separately: it is the field most likely to be
        -- secret, and losing it must not cost the id and health with it.
        pcall(function()
            if text then text = text .. string.format(" d=%.0f", u.dist or -1) end
        end)
        parts[#parts + 1] = text or "?"
    end
    return n, table.concat(parts, ", ")
end

local function stompTrace(spell, options, picked)
    options = (type(options) == "table") and options or {}
    local key = tostring(options.above) .. "/" .. tostring(options.below)
    local now = (GetTime and GetTime()) or 0
    -- Throttled PER BAND, not globally: four callbacks ask with different bands
    -- every tick, and a single gap would let the loudest one hide the rest.
    if stompTracedAt[key] and (now - stompTracedAt[key]) < STOMP_TRACE_GAP then return end

    local count, bucket = stompBucketText()
    if count == 0 then return end   -- nothing on the field: not the interesting case
    stompTracedAt[key] = now

    local asker, got = "?", "NOTHING"
    pcall(function() if spell and spell.name then asker = tostring(spell.name) end end)
    pcall(function() if picked and picked.name then got = tostring(picked.name) end end)

    AA.Log:Debug(LOG, "stomp ask: %s band above=%s below=%s -> %s | bucket %d: %s",
        asker, tostring(options.above), tostring(options.below), got, count, bucket)
end

-- Installed on the engine table, not by editing aa/ported/helpers/stomp.lua:98,
-- which is byte-compared. Same technique and the same hook as the GetList seam
-- (aa/systems/lists.lua:527) -- the vendored walk defines BestTotemToStomp, so
-- this can only run after it.
local function installStompTrace()
    local LN = AA.Engine
    if type(LN) ~= "table" then return false end
    local orig = LN.BestTotemToStomp
    if type(orig) ~= "function" then return false end
    -- RE-INSTALL SAFE. A rotation switch re-runs the walk, which re-assigns
    -- BestTotemToStomp and drops our wrapper -- so this is called again on every
    -- AA_ENGINE_LOADED. Comparing against the wrapper we last installed makes a
    -- repeat call a no-op instead of stacking one closure per load.
    if orig == LN._aaStompTrace then return false end

    local wrapped = function(spell, options)
        local picked = orig(spell, options)
        pcall(stompTrace, spell, options, picked)
        return picked
    end

    LN._aaStompTrace = wrapped
    LN.BestTotemToStomp = wrapped
    -- AA.Stomp is the SAME function under a second name (stomp.lua:98-99); leave
    -- it alone if something else has already repointed it.
    if LN.Stomp == orig then LN.Stomp = wrapped end
    return true
end

if AA.Events and AA.Events.On then
    AA.Events:On("AA_ENGINE_LOADED", function()
        local ok, installed = pcall(installStompTrace)
        if ok and installed then
            AA.Log:Debug(LOG, "stomp decision trace installed on BestTotemToStomp.")
        end
    end)
end

-- === EXECUTOR ============================================================

-- Steer toward a goal WITHOUT thrashing. Steering:Follow does ReleaseAll() and
-- restarts on every call, so re-issuing each 0.1s tick released the keys before
-- any movement could build -- the character barely moved. This re-issues only
-- when we are not already steering, or the goal has drifted far enough that the
-- current path is stale. Follow has its own driver tick; let it run.
local REISSUE_DRIFT = 3   -- yards the goal must move before we re-path
-- STUCK-ABANDON. Owner (2026-08-10): "ran off a small ledge and could not get
-- back up, it was too tall... why did we just keep running into the ledge". The
-- ring-sample picks goals at flat height, so it can pick a spot that is actually
-- up an unclimbable ledge; steering then rams the base forever. So we watch
-- progress toward the goal (_trackStuck) and, if we cannot close on it, give it
-- up and REFUSE to re-issue a goal near it for a cooldown -- otherwise the brain
-- re-picks the same unreachable spot next tick and the ramming resumes. This is
-- a stopgap until the live terrain map lets us not pick unreachable spots at all.
-- === THE OUTER WATCHDOG MUST NOT PRE-EMPT THE INNER RECOVERY ============
--
-- This was 1.5s, and at 1.5s it made steering's whole stuck ladder unreachable.
-- Derive it from steering's own constants instead of picking a number:
--
--   steering.lua:144   STUCK_S = 2.5   -- the ladder does not even BEGIN until
--                                         2.5s of no horizontal progress
--   steering.lua:1077  deadline = 2.5  -- once the WALL rung fires, the stop-
--                                         face-replan recovery gets 2.5s
--   worst case                  = 5.0s from wedge to "the ladder has had its go"
--
-- At 1.5s we abandoned first: _stopSteer -> Steering:Stop -> _finish, which
-- clears _recover (steering.lua:1121). So "we bumped a lip, jump over it" -- the
-- cheapest and most likely fix for running into geometry -- could never run
-- under BotMove. Every obstacle instead became stop -> blocklist -> re-pick ->
-- walk at the same corner again.
--
-- 6.0 = 5.0 worst case + 1.0s margin. The margin alone is not relied on: the
-- WALL rung is ALSO deferred explicitly below via Steering:IsRecovering(),
-- because a replan round trip is an async call with no fixed duration.
--
-- COST, stated plainly: a goal that really is unreachable is now given up after
-- 6.0s of no progress instead of 1.5s (and up to RECOVER_DEFER_MAX longer while
-- steering is actively recovering). We move for longer before conceding, which
-- is the right way round -- the failure being fixed is conceding too early.
local STUCK_SECONDS  = 6.0   -- no progress for this long -> treat goal unreachable
-- Ceiling on how long the deferrals below may hold the abandon off. Steering's
-- recovery is bounded (2.5s facing deadline) but the replan it hands to is an
-- async round trip, and "never give up" and "spam forever" are the same bug --
-- the same rule steering applies to its own water escape (steering.lua:256).
-- 5.0 covers one complete detour + replan cycle; a second failed detour on the
-- same goal is evidence about the GOAL, not about the recovery.
local RECOVER_DEFER_MAX = 5.0
local STUCK_PROGRESS = 1.0   -- yards of closing that counts as real progress
local BLOCK_SECONDS  = 3.0   -- how long a given-up goal stays refused
local BLOCK_NEAR     = 5.0   -- a new goal this close to a blocked one is refused
-- Returns TRUE only if we are actually steering toward this goal afterwards.
--
-- *** IT USED TO RETURN NOTHING AND _moveGated REPORTED SUCCESS REGARDLESS. ***
-- Code review 2026-08-27. Three of the exits below are silent no-ops, and the
-- blocklist one is the expensive case: _trackStuck blocklists an unreachable
-- goal for BLOCK_SECONDS = 3.0. A flee scores its candidates deterministically
-- from cached circle positions, so it re-picks the SAME blocked goal every tick,
-- _steerTo stopped and returned, and _moveGated still said true -- so
-- _positionByRole returned true and THE ARCHETYPE BRAIN WAS SKIPPED FOR THREE
-- FULL SECONDS while the character stood motionless inside the AoE, with
-- AA.moveReason nil so nothing in the log said why.
--
-- Note which exit is NOT a failure: "already steering to essentially this goal"
-- (the REISSUE_DRIFT branch) is the healthy steady state of every move. It
-- returns true, because we are steering -- returning false there would make
-- every sustained move report failure on its second tick.
function BotMove:_steerTo(x, y, z)
    local S = AA.Steering
    if not (S and S.MoveTo) then return false end
    -- Refuse a goal we just abandoned as unreachable (set by _trackStuck).
    local blk = self._goalBlock
    if blk and now() < blk.expire then
        local bx, by = x - blk.x, y - blk.y
        if (bx * bx + by * by) ^ 0.5 < BLOCK_NEAR then self:_stopSteer(); return false end
    end
    local g = self._lastGoal
    local active = S.IsActive and S:IsActive()
    -- === A CHASE IS NOT A GOAL WE ISSUED ==================================
    --
    -- Steering:Chase sets _active WITHOUT touching _lastGoal (steering.lua:649),
    -- and neither chase caller here stops the steer first -- the healer team
    -- follow and the melee glue both call S:Chase() directly. So during a chase
    -- IsActive() is true while _lastGoal is a DEAD point left by some earlier
    -- MoveTo, and the drift test below would read "already steering there" for a
    -- goal nothing is walking to: _steerTo returns true, _moveGated reports
    -- success, _positionByRole returns true, and the character carries on
    -- chasing whatever the chase point is. That is the same stale-_lastGoal
    -- hazard _trackStuck already refuses to act on for the same reason (see its
    -- "A CHASE HAS NO GOAL FOR US TO TRACK" block).
    --
    -- Cannot cause a refusal to move: this only REMOVES an early `return true`,
    -- so control falls through to the real S:MoveTo below. Handing over from a
    -- chase to a route is clean -- Steering:Follow clears _chase itself
    -- (steering.lua:1172) rather than stacking two drivers.
    local chasing = S.IsChasing and S:IsChasing()
    -- FOE AVOIDANCE (route safety, 2026-10-30): self._routeAvoid is set by
    -- the band path around one move (see _bandRouteCheck) and handed to
    -- MoveTo as opts.avoid. A goal issued WITHOUT it is not "already driving
    -- there" for a move that wants it (that route may run through the foe),
    -- and the reverse, so the drift shortcut also requires the same kind.
    local avoid = self._routeAvoid
    if active and g and not chasing and (g.avoid == (avoid ~= nil)) then
        local dx, dy = x - g.x, y - g.y
        -- Already driving at this goal: steering IS happening. True.
        if (dx * dx + dy * dy) ^ 0.5 < REISSUE_DRIFT then return true end
    end
    self._lastGoal = { x = x, y = y, z = z, avoid = (avoid ~= nil) }
    self._goalBestDist = nil       -- fresh goal -> reset progress tracking
    self._goalBestIdx = nil        -- ...including progress ALONG the path
    self._goalPathPts = nil        -- ...and which path list that index belonged to
    self._goalImproveAt = now()
    self._goalDeferSince = nil     -- ...and any recovery deferral in progress
    -- No allowStraightLine: in arena, Steering:MoveTo takes its ArenaNav branch
    -- and never reaches the fallback, so this does not need the opt-in. OUTSIDE
    -- arena it will now refuse rather than straight-line, and say so naming this
    -- owner -- which is the behaviour the owner's AANav rule asks for.
    -- MoveTo REFUSES rather than straight-lining outside arena (the owner's AANav
    -- rule), and refuses inside arena when no walkable path exists. Both are
    -- "we did not steer" and must be reported as such, or a rated BG refusal
    -- starves the archetype brain indefinitely.
    local ok, res = pcall(function()
        return S:MoveTo(x, y, z, nil, { owner = "bot_move", avoid = avoid })
    end)
    if not ok or res == false then
        -- Do not leave _lastGoal pointing at a goal we never took: the drift
        -- check above would then read it as "already steering there" next tick
        -- and return true for a move that never happened.
        self._lastGoal = nil
        return false
    end
    return true
end

-- Forward-declared: _moveGated (below) closes over it, but the definition
-- sits lower in the file next to the other unit helpers.
local playerCasting

-- Forward-declared for the SAME reason, and this one was a live bug.
-- `local function playerArchetype` sat at line ~470, but TWO callers are above
-- it: BotMove:Archetype() and _applyWiggle. In Lua 5.1 a name referenced before
-- its local declaration compiles to a GLOBAL access, so both were calling a nil
-- global and throwing -- silently, because every caller wraps them in pcall.
--
-- That is why the melee "Glue distance" slider was so often missing: the arena
-- panel gated it on `pcall(function() isMelee = AA.BotMove:Archetype() == "MELEE" end)`,
-- the call threw, isMelee stayed false, and the control was never drawn. It was
-- blamed on the archetype being read once at panel build; the read never
-- succeeded at all.
local playerArchetype

-- Forward-declared too: healerBandPath (the Psychic Scream gate) sits above
-- the definition, which stays beside _tick where it was first written.
local inArenaInstance

-- COMBAT WIGGLE. Owner 2026-08-13: "can mele caster wiggle left and right too?"
--
-- Turns the strafe shimmy on while engaged and off otherwise. Steering owns the
-- cadence (the engine's randomised 0.2-0.6s flip) and the cast suppression; this only
-- decides WHEN it is wanted.
--
-- Gated on real COMBAT, not merely having a target: shuffling on the spot while
-- riding around a city is the most obvious bot tell there is. Setting key
-- "arenapvp.wiggle", default ON -- it is a straight survivability win in PvP and
-- costs nothing when suppressed.
local WIGGLE_KEY = "arenapvp.wiggle"

function BotMove:_applyWiggle(wanted)
    local S = AA.Steering
    if not (S and S.SetWiggle) then return end
    local on = false
    -- NEVER AS A HEALER. Owner asked for this on "mele caster"; I also wired it
    -- into the healer hold path, which was scope creep, and the owner's next
    -- report was "a LOT of micro movement". A healer parked to cast is the one
    -- role where standing still beats dodging: the strafe is suppressed
    -- mid-cast, so on a healer it fills every GAP between casts instead -- which
    -- is precisely the constant fidget that got reported.
    --
    -- Melee and caster keep it: melee abilities are instant so the strafe costs
    -- them nothing, and a caster wiggles only between hardcasts.
    --
    -- ... AND NEVER AS A CASTER EITHER (owner, 2026-08-17, on a frost mage:
    -- "movement is a little weird? theres loads of micro movements?").
    --
    -- The paragraph above already contains the reason and I drew the wrong line
    -- from it. "A caster wiggles only between hardcasts" assumed the gaps between
    -- hardcasts are rare. For a frost mage they are the whole rotation: Frostbolt
    -- chains straight into instant Flurry / Ice Lance / Brain Freeze procs, so
    -- there is a gap after every single cast and the strafe fills every one of
    -- them. That is the same constant fidget the healer hold path produced, from
    -- the same cause -- suppression during the cast concentrating the movement
    -- into the gaps rather than removing it.
    --
    -- MELEE keeps it, and only melee. Melee abilities are instant, so there is no
    -- cast to suppress around and the strafe is continuous rather than stuttery --
    -- which is what "wiggle" was asked for in the first place.
    --
    -- Casters can opt back in with arenapvp.wiggleCasters; it is off by default
    -- because the observed result is worse, not better.
    local arch = playerArchetype()
    if wanted and arch == "HEALER" then wanted = false end
    if wanted and arch == "CASTER" then
        local allow = AA.Config and AA.Config:Get("arenapvp.wiggleCasters", false)
        if not allow then wanted = false end
    end
    if wanted then
        local enabled = true
        local v = AA.Config and AA.Config:Get(WIGGLE_KEY, true)
        if v == false then enabled = false end
        on = enabled and AA.SafeBool(false, function()
            return UnitAffectingCombat("player")
        end)
    end
    pcall(function() S:SetWiggle(on) end)
end

function BotMove:_stopSteer()
    -- Any full stop ends the wiggle too, or a strafe key could outlive the thing
    -- that asked for it.
    if AA.Steering and AA.Steering.SetWiggle then
        pcall(function() AA.Steering:SetWiggle(false) end)
    end
    self._lastGoal = nil
    AA.moveReason = nil
    -- Drop the held CC-assist pick (see _assistTarget's sticky note). A full stop
    -- is the one moment we know the previous approach is abandoned, so holding a
    -- unit across it would carry a dead sap target into the next match.
    if self._clearAssistSticky then self:_clearAssistSticky() end
    -- Same argument for the fear pick: a full stop means that approach is over,
    -- and holding the unit across it would carry a dead target into the next match.
    if self._clearScreamSticky then self:_clearScreamSticky() end
    if AA.Steering and AA.Steering.IsActive and AA.Steering:IsActive() then
        pcall(function() AA.Steering:Stop() end)
    end
end

-- === WHY WE MOVE: reasons, priorities, and cast protection ================
--
-- Owner (2026-08-10): a reasoning system for why we move, AND do not interrupt
-- spell casts -- except when we must (an area trigger will hurt us).
--
-- Every move is tagged with a REASON. Each reason carries a priority (so a
-- higher one wins when two want the wheel) and interruptCast: may this reason
-- cancel an in-progress cast to move?
--
--   interruptCast = false -> HOLD while casting. Most positioning (staying in
--       heal range, kiting, closing) is not worth cancelling a cast for -- a
--       resto shaman that walks out of its own Healing Surge has healed nobody.
--   interruptCast = true  -> MOVE anyway. Survival: standing in an area trigger,
--       or fleeing at low HP, is worse than losing the cast.
--
-- AA.moveReason is set to the current reason (or nil when still), so the panel /
-- a probe can always say WHY the character is moving.
-- wantSpeed: should this move pop a class movement-speed ability (Ghost Wolf,
-- Travel Form, ...)? True for real TRAVEL -- fleeing, kiting, sprinting to
-- cover. FALSE for stay_healable only because a 5-yard heal reposition is not
-- worth the Ghost Wolf GCD; the cast on arrival drops the form regardless. A
-- snare during heal-positioning is still shed -- see _engageSpeed's snare break.
BotMove.REASONS = {
    -- DRIVEN SINCE 2026-08-26 by BotMove:_escapeAoe. It was declared here from
    -- the day this file was written and never called once -- see the block above
    -- _escapeAoe for what that cost. The numbers are UNCHANGED: prio 100 (the
    -- highest reason there is) and interruptCast true were already correct, and
    -- standing in a Frozen Orb is worth any cast.
    flee_aoe      = { prio = 100, interruptCast = true,  wantSpeed = true,  label = "fleeing AoE" },
    flee_low_hp   = { prio = 90,  interruptCast = true,  wantSpeed = true,  label = "fleeing (low HP)" },
    -- PRIO LOWERED 70 -> 45, owner 2026-08-27: *"always ensure healing is the
    -- priority, then c'ing the enemy healer then avoiding LOS from enemies
    -- whilst staying healable ... team health is always prio"*.
    --
    -- So the intended movement order is  heal positioning > CC setup > LoS break,
    -- and 70 said the opposite of all three. 45 sits above stay_healable (40) and
    -- below scream_setup (50), which is the owner's order exactly.
    --
    -- *** BUT THE NUMBER IS NOT WHAT ENFORCES IT. *** Review finding 11: the
    -- winner is whichever hook is called first and returns true, so prio is
    -- documentation. "Only hide when healing is handled" is a condition, not an
    -- ordering, and no arrangement of these hooks can express it -- the archetype
    -- brain runs LAST and always returns true, so anything placed after it never
    -- runs at all. What actually enforces the owner's rule is the TEAM-HEALTH
    -- GATE inside _breakLoSFromCast. The number is corrected so it stops lying;
    -- the gate is the mechanism.
    break_los_cc  = { prio = 45,  interruptCast = true,  wantSpeed = true,  label = "breaking LoS (CC)" },
    stay_healable = { prio = 40,  interruptCast = false, wantSpeed = false, label = "staying in heal range/LoS" },
    stay_castable = { prio = 40,  interruptCast = false, wantSpeed = false, label = "staying in cast range/LoS" },
    -- wantSpeed TRUE since 2026-08-16. Owner: "why is spirit world never used in
    -- prep or running out etc?" -- because this said false.
    --
    -- Safe to flip precisely because _prepFollow only issues this move when we
    -- are MORE THAN FOLLOW_TRIGGER (15yd) from the team centre. It is never a
    -- micro-adjustment, always a real catch-up run, which is exactly when Ghost
    -- Wolf is worth the shift. _engageSpeed already no-ops when we are in the
    -- form (inMovementForm), so this cannot re-cast every tick.
    follow_team   = { prio = 20,  interruptCast = false, wantSpeed = true,  label = "following the team (prep)" },
    -- DRIVEN SINCE 2026-09-05 by BotMove:_retreatFromMelee. Declared the day this
    -- file was written and called by NOTHING until now -- the notes above
    -- _escapeSilence (:1140) and _escapeAoe (:1288) both say so in as many words
    -- ("`flee_aoe` is now driven; `kite` is still not"). This is that wiring; no
    -- new reason was invented for it.
    --
    -- PRIO CORRECTED 30 -> 42, same reasoning as break_los_cc's 70 -> 45 above:
    -- prio is DOCUMENTATION (nothing reads REASONS[].prio -- _moveFor uses only
    -- label/interruptCast/wantSpeed), and the winner is whichever hook
    -- _positionByRole calls first and gets true from. _retreatFromMelee is called
    -- after _breakLoSFromCast (45) and before the archetype brain (stay_healable,
    -- 40), so 42 is where it actually sits. 30 said it lost to heal positioning,
    -- which is the opposite of what the call order does. The number is corrected
    -- so it stops lying; the call order is the mechanism.
    --
    -- interruptCast = false IS KEPT, and it is load-bearing rather than inherited.
    -- MD/retail/04-pvp/pvp-engineering.md [PVP-12.1] measured that repositioning cost
    -- heals and lives; a healer that cancels its own Flash Heal to take two steps
    -- back has traded a certain heal for a maybe. So the retreat happens BETWEEN
    -- casts. _moveGated returns false while casting, which hands the tick to the
    -- heal brain -- the retreat resumes on the next tick that is not mid-cast.
    kite          = { prio = 42,  interruptCast = false, wantSpeed = true,  label = "kiting" },
    close_range   = { prio = 25,  interruptCast = false, wantSpeed = false, label = "closing to range" },
    -- PSYCHIC SCREAM SETUP. Owner 2026-08-26: the priest bundle already DRAWS a
    -- fear icon on a target worth screaming and rings us with the radius we would
    -- need; walk in and take it. See the block above _screamTarget.
    --
    -- prio 50 is the whole tuning knob. It sits ABOVE stay_healable/stay_castable
    -- (40) so a fear setup actually wins the wheel from heal positioning -- if it
    -- did not, it would lose every tick a teammate was out of range and never fire.
    -- It stays BELOW break_los_cc (70) and both flee reasons (90/100): a fear is
    -- never worth standing in an area trigger for. Drop this number first if it
    -- feels reckless in a match.
    --
    -- interruptCast = false is DELIBERATE, and is the one place this does not
    -- mirror the draw. The draw has no opinion on casting; the contract above says
    -- positioning is not worth cancelling a cast for, and a priest that walks out
    -- of its own Flash Heal to set up a fear has traded a heal for a maybe.
    scream_setup  = { prio = 50,  interruptCast = false, wantSpeed = true,  label = "closing to Psychic Scream" },
    -- ESCAPE A SILENCE ZONE. Owner 2026-08-26: "if i ever get solar beamed by a
    -- druid, it silences me till i move out of its radius". See the block above
    -- _escapeSilence.
    --
    -- prio 85 is BELOW flee_low_hp (90) and flee_aoe (100) -- dying beats being
    -- silenced, and running out of a beam into an area trigger is a downgrade.
    -- It is ABOVE break_los_cc (70) and scream_setup (50), so a beam takes the
    -- wheel off a fear setup rather than the other way round.
    --
    -- interruptCast TRUE, and it costs nothing: inside the zone there is no cast
    -- to protect. It matters for the frame we are silenced but the client still
    -- shows a cast we can no longer finish.
    escape_silence = { prio = 85, interruptCast = true, wantSpeed = true, label = "escaping a silence zone" },
}

-- === CLASS MOVEMENT-SPEED ABILITIES ======================================
--
-- Owner (2026-08-10): cast Ghost Wolf (2645) to move quicker -- +30% speed, and
-- it prevents movement speed dropping below 100%, so it doubles as a SNARE
-- BREAK. Per class; the pattern generalises (Druid Travel Form, etc.).
--
-- On CURRENT RETAIL there is NO cast lockout: casting a spell while in Ghost
-- Wolf simply drops the form and casts, and you do not re-cast it to exit
-- (owner, 2026-08-10 -- I had assumed the Classic-era lockout, which is wrong).
-- So there is nothing to "drop" here -- the rotation's own casts leave the form.
-- breaksSnare: worth popping even on a non-speed-wanting move to shed a root/slow.
local SPEED_ABILITY = {
    SHAMAN = { spell = 2645, breaksSnare = true },  -- Ghost Wolf
    -- DRUID  = { spell = 783,  ... },  -- Travel Form, when tuned
}
local BASE_RUN = 7.0   -- yd/s; below this (with speed > 0) means slowed

local function playerClassToken()
    local ok, _, token = pcall(function() return UnitClass("player") end)
    return ok and token or nil
end

-- Best-effort "am I in a movement form?" -- any shapeshift form counts, which is
-- correct for the classes here (Ghost Wolf is a form; caster form is 0).
local function inMovementForm()
    -- Same secret-value hazard as isSnared: keep the `> 0` comparison INSIDE the
    -- pcall so a tainted GetShapeshiftForm read degrades to false, never throws.
    local ok, inForm = pcall(function()
        local f = GetShapeshiftForm and GetShapeshiftForm()
        return type(f) == "number" and f > 0
    end)
    return ok and inForm or false
end

-- NOTE (measured in-arena 2026-08-10): on the Midnight build GetUnitSpeed
-- returns a SECRET number while the engine's execution is tainted
-- (ForceTaint_Strong, which the unlocker sets to do protected actions). Any
-- comparison against a secret value THROWS: "attempt to compare local 'sp' (a
-- secret number value...)". The old code called GetUnitSpeed inside a pcall but
-- did the `sp > 0` comparison OUTSIDE it, so the throw escaped and aborted the
-- whole movement tick every frame -- the character never moved. The comparison
-- must live INSIDE the pcall; a tainted read simply degrades to "not snared"
-- (Ghost Wolf will not auto-break a snare that tick) rather than killing the move.
local function isSnared()
    local ok, snared = pcall(function()
        local sp = GetUnitSpeed and GetUnitSpeed("player")
        return type(sp) == "number" and sp > 0 and sp < BASE_RUN - 0.2
    end)
    return ok and snared or false
end

function BotMove:_speedAbility()
    return SPEED_ABILITY[playerClassToken() or ""]
end

-- Pop the speed ability when a move wants it, or to break a snare. Instant cast,
-- so it does not fight the movement.
-- CHASE BYPASSES _moveGated, SO IT MUST ASK FOR SPEED ITSELF.
--
-- _engageSpeed is only ever reached through _moveGated, and the Chase paths
-- (melee glue, healer team-follow) call Steering:Chase directly -- so when Chase
-- replaced plant-and-path, every long run through it silently lost its Ghost
-- Wolf. That is a regression the Chase work introduced, not a pre-existing gap.
--
-- Distance-gated on purpose: shifting form for a 4-yard glue nudge would be
-- worse than not shifting at all (it costs the shift, and on a healer it blocks
-- casting). CHASE_SPEED_YD is the point where the run is long enough to be worth
-- it.
local CHASE_SPEED_YD = 20

function BotMove:_chaseSpeed(px, py, gx, gy)
    if not (px and gx) then return end

    -- *** NEVER SHIFT IN COMBAT. ***
    --
    -- Owner 2026-08-17, comparing scoreboards: "ive lost 5M healing and a few M
    -- damage". This was the cause, and it is my regression from 9e4ff3e.
    --
    -- YOU CANNOT CAST IN GHOST WOLF. _chaseSpeed fired on any chase leg over
    -- CHASE_SPEED_YD, including "staying with the team" -- which is the HEALER
    -- REPOSITION, mid-fight. Measured in the match the owner posted: 32 shifts
    -- tagged "staying with the team", and this sequence --
    --   14:45:13 Riptide / movement form / movement form / movement form ...
    --   14:45:45 Riptide          <- THIRTY-TWO SECONDS with no heal
    -- and the giveaway, "Healing Wave x6 issued, 1 landed TOTAL" for the whole
    -- match. Riptide is instant so it still landed; every cast-time heal was
    -- either blocked by the form or cancelled by the running.
    --
    -- Out of combat this is still right and stays -- catching up to the team in
    -- the prep phase costs nothing, which is what the owner asked for originally.
    -- In combat, arriving a second sooner is never worth losing the casts, and
    -- the ONE legitimate in-combat shift -- breaking a snare or root -- is
    -- handled independently by _engageSpeed's own breaksSnare clause, which does
    -- not go through wantSpeed at all. So this loses nothing real.
    -- DEFAULT TRUE, i.e. "assume in combat", and that polarity is the point.
    -- taint.lua's own rule: "AUDIT THE POLARITY at every call site". A secret or
    -- failed read here must land on the SAFE side, and safe means NOT shifting --
    -- a wrongly-suppressed shift costs a second of travel, a wrongly-allowed one
    -- costs every cast until we shift back. My first version of this guard
    -- defaulted to false, so a bad read read as "out of combat" and permitted the
    -- wolf; two shifts still got through the verification shuffle that way.
    local inCombat = AA.SafeBool(true, function()
        return UnitAffectingCombat("player")
    end)
    if inCombat then return end

    local dx, dy = gx - px, gy - py
    if (dx * dx + dy * dy) ^ 0.5 < CHASE_SPEED_YD then return end
    self:_engageSpeed(true)
end

-- Minimum seconds between shift ATTEMPTS. Defence in depth, added after a
-- measured 77 Ghost Wolf casts in one session: the rotation-move path was
-- passing m.ignoreCasting as wantSpeed (two unrelated flags -- the BotForceMove
-- contract has no speed field at all), so every tick of a "stack Spirit Link"
-- move asked for a shift. inMovementForm() should have absorbed that, and did
-- not -- because while the rotation is casting, the shift never actually lands,
-- so the form stays 0 and the next tick asks again.
--
-- The flag bug is fixed at both call sites. This floor exists so that ANY future
-- caller asking every tick costs one attempt per SHIFT_MIN_GAP instead of one
-- per tick. Shifting is a GCD-adjacent action and spamming it is both wasteful
-- and an obvious tell.
local SHIFT_MIN_GAP = 2.0

function BotMove:_engageSpeed(wantSpeed)
    local ab = self:_speedAbility()
    if not ab then return end
    if not (wantSpeed or (ab.breaksSnare and isSnared())) then return end
    -- *** THE SAME "NEVER SHIFT IN COMBAT" RULE _chaseSpeed CARRIES. ***
    --
    -- It was only ever enforced there. Code review 2026-08-27 found this door
    -- standing open: three reasons added in 2.187.62-66 (flee_aoe,
    -- escape_silence, scream_setup) all declare wantSpeed = true and all reach
    -- HERE, not through _chaseSpeed. So a resto shaman fleeing an AoE would shift
    -- every SHIFT_MIN_GAP seconds -- re-creating the exact measured 2026-08-17
    -- regression documented above (32 shifts, "Healing Wave x6 issued, 1 landed
    -- TOTAL") through a new caller rather than the old one.
    --
    -- A SNARE BREAK IS STILL ALLOWED IN COMBAT, and that is deliberate: being
    -- rooted at 20% is worse than losing a cast, and it is the one case where the
    -- form is the point rather than the travel speed. Everything else waits.
    if not (ab.breaksSnare and isSnared()) then
        local inCombat = false
        pcall(function()
            inCombat = UnitAffectingCombat and UnitAffectingCombat("player") and true or false
        end)
        if inCombat then return end
    end
    if inMovementForm() then return end   -- already in it
    if now() - (self._lastShiftAt or 0) < SHIFT_MIN_GAP then return end
    self._lastShiftAt = now()
    -- Use AA.Engine.CastByID (unit.lua:104), the GCD-guarded cast path used
    -- by rotations. Calling the protected global from this ticker raised
    -- ADDON_ACTION_FORBIDDEN.
    local LN = AA.Engine
    if LN and type(LN.CastByID) == "function" then
        pcall(function() LN.CastByID(ab.spell) end)
        -- LOG IT HERE, because nothing else can see it. The [BotCast] hooks
        -- installed through LN.Populate are per SPELL OBJECT, and this path casts
        -- a bare id through CastByID -- so Ghost Wolf never appeared in the cast
        -- log and read as "never used", when the character was demonstrably in
        -- the form (GetShapeshiftForm 1) at the time. A blind spot in the
        -- instrument, not a gap in behaviour; this closes it.
        -- Same gate as the other [BotCast] emitter (engine_host.lua): the
        -- visible Settings -> "Rotation debug" toggle, not the UI-less
        -- `arenapvp.castLog` key these both used to read. Two emitters on one
        -- log prefix must answer to one switch, or turning it off half works.
        if AA.Config and AA.Config:Get("toast.cat_rotation", false) == true then
            AA.Log:Info("BotCast", "movement form (%d) -> speed [%s]",
                ab.spell, tostring(AA.moveReason or "?"))
        end
    end
end


-- The gate every move goes through. label/interruptCast describe WHY. If the
-- move may not interrupt a cast and one is in progress, HOLD (do not steer) and
-- record that we are waiting -- the character keeps casting. Returns true if it
-- actually steered.
function BotMove:_moveGated(label, interruptCast, wantSpeed, x, y, z)
    if not interruptCast and playerCasting() then
        AA.moveReason = label .. " (holding -- casting)"
        return false
    end
    self:_engageSpeed(wantSpeed)   -- Ghost Wolf etc., if the reason wants it
    AA.moveReason = label
    -- PROPAGATE WHAT _steerTo ACTUALLY DID. Returning an unconditional true here
    -- is what let a blocked or refused move consume the tick and starve the
    -- archetype brain -- see the header above _steerTo for the measured shape.
    local steered = self:_steerTo(x, y, z)
    if not steered then
        -- No move happened, so do not leave a reason CLAIMING one -- but name the
        -- refusal rather than blanking it. A stale reason lies about why we are
        -- standing still; a nil reason refuses to say anything at all, which is
        -- only marginally better. This says which reason wanted to move and that
        -- steering declined it, which is the line that makes a log readable.
        AA.moveReason = "refused -- " .. tostring(label)
    end
    return steered
end

-- Convenience: move for a named reason from the REASONS table.
function BotMove:_moveFor(reasonKey, x, y, z)
    local r = self.REASONS[reasonKey] or { interruptCast = true, label = reasonKey }
    return self:_moveGated(r.label, r.interruptCast, r.wantSpeed, x, y, z)
end

-- *** A CLEAR RAY IS NOT A WALKABLE LINE. ***
--
-- MaintainHealPosition chases straight while Lidar:LosBlocked says the line
-- is clear. That is one ray at chest height: a low wall, a crate, a lip under
-- it reads "clear", Chase drives into it, and the stuck ladder jumps at it
-- after the fact (spec 2026-10-26: "chase stuck ... jump"). The arena grid
-- has those cells, so the line must pass it too. ArenaNav:ChaseLineOk answers
-- false only on a definite grid no, true on anything it cannot judge (EZNav,
-- no grid, off-grid), so outside a baked arena this is exactly today's
-- behaviour.
--
-- _chaseLineBlocked(rayBlocked, px, py, pz, gx, gy, gz) -> lineBlocked
--   rayBlocked: the LosBlocked answer. True passes straight through (it
--   routes anyway) and clears the grid state, so the next grid no logs.
--
-- HYSTERESIS: a line grazing the 2.0 yd clearance can pass and fail on
-- alternate ticks as the bodies shuffle, which would flip Chase <-> route
-- (StopChase, re-plan) every other tick. Once the grid says no, that no is
-- held for CHASE_GRID_HOLD_S after the last failing tick.
-- The Debug line fires once per change of answer, not per tick.
local CHASE_GRID_HOLD_S = 0.4
function BotMove:_chaseLineBlocked(rayBlocked, px, py, pz, gx, gy, gz)
    if rayBlocked then
        self._chaseGridWhy, self._chaseGridAt = nil, nil
        return true
    end
    local AN = AA.ArenaNav
    if not (AN and AN.ChaseLineOk and AN.IsAvailable and AN:IsAvailable()) then
        self._chaseGridWhy, self._chaseGridAt = nil, nil
        return false
    end
    local now = (GetTime and GetTime()) or 0
    local okG, lineOk, why = pcall(function()
        return AN:ChaseLineOk(px, py, pz, gx, gy, gz)
    end)
    local gridWhy = (okG and lineOk == false) and (why or "grid") or nil
    if gridWhy then
        self._chaseGridAt = now
    elseif self._chaseGridWhy and self._chaseGridAt
        and (now - self._chaseGridAt) < CHASE_GRID_HOLD_S then
        return true                       -- holding the last no
    end
    if gridWhy ~= self._chaseGridWhy then
        self._chaseGridWhy = gridWhy
        if gridWhy then
            AA.Log:Debug(LOG, "chase line fails the grid (%s) -- routing", gridWhy)
        end
    end
    return gridWhy ~= nil
end

-- The direct line to the team is blocked (LoS or height): route round it.
-- True when this tick is handled -- routed, OR the arena route is still being
-- searched. ArenaNav's A* is time-sliced (8 ms a call), so MoveTo answers false
-- with Steering._arenaPending set for a few ticks before a long route lands.
-- Falling through to Chase on that false drives straight down the very line
-- we just found blocked, so a pending route HOLDS instead. False (no route,
-- or holding for a cast) keeps today's Chase fall-through.
function BotMove:_routeAroundBlock(gx, gy, gz)
    local S = AA.Steering
    -- Cleared first: _moveFor may refuse without reaching MoveTo (casting),
    -- and a flag left from an earlier tick must not read as pending now.
    if S then S._arenaPending = nil end
    if self:_moveFor("stay_healable", gx, gy, gz) then return true end
    if S and S._arenaPending then
        AA.moveReason = "staying with the team (waiting for a route)"
        return true
    end
    return false
end

-- === ARENA MESH DESTINATION VALIDATION ====================================
--
-- Plan docs/superpowers/plans/2026-08-11-arena-navmesh.md, Task 8: every
-- positioning brain's chosen destination gets snapped onto the baked arena
-- mesh and rejected if it lands on a ledge lip, BEFORE it is ever handed to
-- _moveFor/steering. This is what stops the ring-samplers above (which pick
-- points by flat LoS/range math with no idea a spot is a drop) from steering
-- the character off one.
--
-- When AA.ArenaNav has no grid resident (not in an arena, or an arena that is
-- not yet baked -- 12 of 18 as of this task) this returns x,y,z UNCHANGED, so
-- every non-arena system and every unbaked arena keeps exactly today's
-- behaviour. AA.ArenaNav's own query methods are already pcall-guarded (see
-- arena_nav.lua), so this needs no pcall of its own.
--
-- === AND SINCE 2026-08-26, IT REJECTS ENEMY AoE TOO ====================
--
-- Owner: the bot is *"walking right into enemy AOE attacks, a lot"*. The root
-- cause was here. This function is the ONE choke point every positioning brain
-- passes its destination through -- the healer's hold point, the healer's ring
-- search, the caster ring, the melee glue, the silence escape, the scream
-- approach -- and it had no idea what an AoE was. MaintainHealPosition scores a
-- spot purely by how many allies it heals, so a spot in the middle of a Death
-- and Decay that heals everybody scored perfectly and the bot walked to it.
-- Adding the term HERE fixes every brain, every archetype and every spec at once
-- and needs no change in any of them. See the block above _dangerAt.
--
-- CHECKED BEFORE THE ARENA-MESH GATE, on purpose. The gate below returns x,y,z
-- unchanged when there is no baked grid, which is 12 of 18 arenas plus every
-- battleground and the entire open world. Putting the danger test after it would
-- have shipped a feature that does nothing almost everywhere.
--
-- RE-CHECKED AFTER THE SNAP, because SnapToWalkable can move the point by up to
-- 8 yards -- more than most of these radii -- so a clean destination can be
-- snapped INTO a circle. That second call is nearly free (it reads the same
-- cached scan).
--
-- allowDanger is for the flee path ONLY (_escapeAoe). If every candidate is
-- dangerous, rejecting them all leaves the character standing still in the AoE,
-- which is worse than any of them; the flee path therefore opts out of the
-- danger test while keeping the mesh and ledge checks. Every other caller passes
-- three arguments and gets the full check.
-- === PLATFORM ARENAS: FALLING OFF IS THE LOSS CONDITION ==================
--
-- Owner 2026-08-27, furious and correct: *"WHY ARE WE RUNNING OF THE EDGE AND
-- THEN NOT GETTING BACK UP? WE RUN INTO THE FUCKING WALL INSTEAD ... CAGE OF
-- CARNAGE IS A MASSIVE FUCKING ISSUE"*. Measured that match: fell off, could not
-- path back up, ate a sap, team died.
--
-- MAP ID SETTLED WHILE STOOD ON IT: GetInstanceInfo() returns "Cage of Carnage"
-- with select(8) == 2759. MD/todo.md:376 and nav.md:1472 both record the id as
-- UNCONFIRMED and circumstantial -- it is confirmed now. The 2760 in
-- MD/_vendor-source/_movement.lua:909 is the WIKI instance id, a different id
-- space, which is what made this ambiguous.
--
-- AND THE REFERENCE IMPLEMENTATION ALREADY SOLVED THIS. _movement.lua:71-75:
--     -- Platform arenas (Cage of Carnage etc.): never CTM off the edge
--     platformNoMmap = true, -- mmap paths walk off Cage of Carnage -- disabled
-- and again at :1154, "DISABLED on platform maps (Cage of Carnage walks off)".
-- So a source we vendored had already measured that MESH PATHS ROUTE YOU OFF
-- THIS PLATFORM, and we were running mesh paths on it with a ONE YARD margin.
--
-- WHY 1.0 WAS NEVER GOING TO HOLD. It is the distance from a drop we will
-- happily STAND at. Steering carries momentum, Chase glues to a moving point,
-- and the deflection ladder can push 121 degrees off course (measured, same
-- match) -- one yard of clearance survives none of that. On a normal arena a
-- lip means a stumble; here it means the round.
--
-- NOT going as far as the reference and disabling pathing outright: that is a
-- bigger behavioural change than I can test mid-match, and a fat margin fixes
-- the reported failure directly. If walk-offs survive this, disabling mesh
-- pathing on platform maps is the next step and the reference is the precedent.
local PLATFORM_MAPS = {
    [2759] = "Cage of Carnage",   -- confirmed live 2026-08-27
}
-- How much ASCENT we can clear by walking/jumping straight at it. Above this a
-- goal needs a ROUTE (which finds the ramp) rather than a straight-line chase.
-- Deliberately conservative: over-routing costs a slightly longer path, while
-- under-routing is the character stood against a wall it cannot climb, which is
-- the failure this exists to stop. ArenaNav's own A* allows CLIMB_MAX = 5.0 per
-- step, so anything up to that is still reachable BY ROUTE -- this is only the
-- threshold for "do not attempt it in a straight line".
local JUMP_ASCENT = 2.0
local LEDGE_MARGIN          = 1.0   -- yd from a drop/wall before we will stand there
local LEDGE_MARGIN_PLATFORM = 6.0   -- yd on a map where the drop is the loss condition

-- Cached: _validateDest runs per CANDIDATE, and the healer ring alone evaluates
-- dozens per tick, so GetInstanceInfo() must not be called from it.
local platformMapCache = { id = nil, isPlatform = false }
local function onPlatformMap()
    local id
    pcall(function() id = select(8, Host.GetInstanceInfo()) end)
    if id ~= platformMapCache.id then
        platformMapCache.id = id
        platformMapCache.isPlatform = (id ~= nil) and PLATFORM_MAPS[id] ~= nil or false
        if platformMapCache.isPlatform then
            AA.Log:Info(LOG, "platform arena (%s) -- ledge margin raised to %.1fyd",
                tostring(PLATFORM_MAPS[id]), LEDGE_MARGIN_PLATFORM)
        end
    end
    return platformMapCache.isPlatform
end
BotMove._onPlatformMap = onPlatformMap   -- exposed for probes

function BotMove:_validateDest(x, y, z, allowDanger, snapYd)
    if not allowDanger and self:_dangerAt(x, y, z) then return nil end
    local AN = AA.ArenaNav
    if not (AN and AN.IsAvailable and AN:IsAvailable()) then return x, y, z end
    -- The margin is per-map: a lip on a normal arena is a stumble, a lip on a
    -- platform arena is the round. See the block above PLATFORM_MAPS.
    local margin = onPlatformMap() and LEDGE_MARGIN_PLATFORM or LEDGE_MARGIN
    -- Snap radius is tightened to the margin on a platform too: SnapToWalkable
    -- MOVES the point up to its radius, and an 8-yard snap can hand back a spot
    -- 8 yards from the one we validated -- potentially straight at the edge we
    -- were trying to avoid. On a normal map that is a nudge; here it undoes the
    -- whole check.
    local snap = onPlatformMap() and 4 or 8
    -- snapYd (optional) only ever TIGHTENS it: the healer band passes its own
    -- small radius so a candidate off the floor costs a short miss, not the
    -- full spiral. Every other caller passes nothing and is unchanged.
    if snapYd and snapYd < snap then snap = snapYd end
    local nx, ny, nz = AN:SnapToWalkable(x, y, z, snap)
    if not nx then return nil end
    if AN:EdgeDist(nx, ny, nz) < margin then
        -- Right on a lip: try once more from the snapped point with a tighter
        -- radius, nudging toward the mesh interior rather than giving up flat.
        nx, ny, nz = AN:SnapToWalkable(nx, ny, nz, math.min(4, snap))
        if not nx or AN:EdgeDist(nx, ny, nz) < margin then return nil end
    end
    if not allowDanger and self:_dangerAt(nx, ny, nz) then return nil end
    return nx, ny, nz
end

-- For a panel or a probe: the current reason the character is moving, or nil.
function BotMove:WhyMoving() return AA.moveReason end

-- Public read of the archetype the positioning brain classifies the player as
-- ("HEALER"|"CASTER"|"MELEE"|"TANK"|nil). Lets a panel show only the knobs that
-- apply -- e.g. the Arena panel hides the melee glue slider off a melee spec.
function BotMove:Archetype() return playerArchetype() end

-- Position via the RAW native, like Steering does. The engine object :position()
-- returns nil outside a populated engine tick (measured 2026-08-10: standing
-- still, AA.player.position() gave nil while ObjectPosition("player") gave real
-- coords), which silently killed every move. ObjectPosition takes a unit token
-- OR an object pointer.
local function playerPos()
    local f = Host.ObjectPosition
    if type(f) ~= "function" then return nil end
    local ok, x, y, z = pcall(f, "player")
    if ok and type(x) == "number" then return x, y, z end
    return nil
end

-- Accepts an engine unit OBJECT (AA.healer, AA.ccTarget -- populated only during a
-- rotation tick) OR a raw WoW token string ("target", "arena1", "party1"). The
-- token path is what lets movement work with no rotation loaded and no engine
-- object cache -- measured 2026-08-10: with a dummy targeted, AA.target was nil
-- while ObjectPosition("target") returned real coords.
local function unitPos(u)
    local f = Host.ObjectPosition
    if type(f) ~= "function" then return nil end
    if type(u) == "string" then
        local ok, x, y, z = pcall(f, u)
        if ok and type(x) == "number" then return x, y, z end
        return nil
    end
    if type(u) ~= "table" then return nil end
    local ptr = u.truePointer or u.pointer
    if ptr then
        local ok, x, y, z = pcall(f, ptr)
        if ok and type(x) == "number" then return x, y, z end
    end
    local ok, x, y, z = pcall(function() return u.position() end)
    if ok and type(x) == "number" and type(y) == "number" and type(z) == "number" then
        return x, y, z
    end
    return nil
end

-- Does this unit (object or token) exist?
local function unitExists(u)
    if type(u) == "string" then
        return (UnitExists and UnitExists(u)) and true or false
    end
    return type(u) == "table" and u.exists ~= false
end

playerCasting = function()
    -- ignoreCasting=false blocks should not yank the character mid-cast.
    local ok, casting = pcall(function()
        return (UnitCastingInfo and UnitCastingInfo("player")) ~= nil
            or (UnitChannelInfo and UnitChannelInfo("player")) ~= nil
    end)
    return ok and casting or false
end

-- === WHICH POSITIONING BRAIN: the four archetypes ========================
--
-- Owner (2026-08-10): classify every spec into Healer / Caster / Melee / Tank
-- and position per archetype. GetSpecializationRole answers HEALER and TANK
-- directly, so those are trusted from the API. It CANNOT split DAMAGER into
-- ranged vs melee (a Mage and a Rogue both read "DAMAGER"), so the ranged specs
-- are named explicitly below; every other DAMAGER is Melee. RANGED includes
-- ranged PHYSICAL specs (BM/MM Hunter): for POSITIONING a hunter is a backliner
-- that holds LoS+range to its target exactly like a caster, so it shares that
-- brain.
--
-- Keyed by class token + spec INDEX (1..4, the talent-UI order, stable per
-- class). Refresh when a new spec or class ships.
local RANGED_DPS = {
    DRUID   = { [1] = true },                          -- Balance
    EVOKER  = { [1] = true, [3] = true },              -- Devastation, Augmentation
    HUNTER  = { [1] = true, [2] = true },              -- Beast Mastery, Marksmanship
    MAGE    = { [1] = true, [2] = true, [3] = true },  -- Arcane, Fire, Frost
    PRIEST  = { [3] = true },                          -- Shadow
    SHAMAN  = { [1] = true },                          -- Elemental
    WARLOCK = { [1] = true, [2] = true, [3] = true },  -- Affliction, Demonology, Destruction
}

-- === MISTWEAVER IS BOTH, SO IT SWITCHES ==================================
--
-- Owner 2026-08-24: "can you change mistweaver monk from ranged to melee auto
-- pathing? for arena" -- then, correcting the first attempt: "mistweaver is
-- traditionally played as a hybrid melee healer (commonly known as
-- Fistweaving), using melee attacks like Blackout Kick and Rising Sun Kick to
-- convert damage into healing. However, it retains a full set of ranged casting
-- spells... it needs a hybrid of both mele and ranged".
--
-- OWNER RULING on live mechanics. My first version reclassified MW to MELEE
-- outright, which is wrong in the other direction: it would have thrown away
-- heal-coverage positioning and LoS-to-team entirely, so a MW under real
-- pressure would glue to a kill target while its team died out of range.
--
-- So the ARCHETYPE stays HEALER -- every heal brain, LoS check and hold point
-- keeps working -- and the melee half is a switch on top of it, in
-- _positionByRole. See mwFistweaveWanted below for when it flips.
--
-- MW is the only spec that needs this. Keyed by spec INDEX to match RANGED_DPS
-- above: GetSpecialization returns an index (1-4), not a spec id, so Monk 2 is
-- Mistweaver (1 = Brewmaster, 3 = Windwalker).
local MW_CLASS, MW_SPEC_INDEX = "MONK", 2

-- Pressure thresholds for the fistweave switch. Asymmetric on purpose: drop out
-- of melee early (healing is never the thing to be late for), return only once
-- the team is comfortably back up and has STAYED there.
local MW_DROP_PCT   = 80    -- any ally at or below this -> heal positioning now
local MW_RESUME_PCT = 92    -- everyone at or above this -> melee is allowed again
local MW_SETTLE     = 2.0   -- seconds it must hold before melee resumes

local function isMistweaver()
    local ok, yes = pcall(function()
        local idx = GetSpecialization and GetSpecialization()
        idx = AA.UnwrapNum and AA.UnwrapNum(idx) or idx
        if idx ~= MW_SPEC_INDEX then return false end
        local class = playerClassToken()
        class = AA.Unwrap and AA.Unwrap(class) or class
        return class == MW_CLASS
    end)
    return ok and yes or false
end

-- === IS THIS MW ACTUALLY FISTWEAVING? ====================================
--
-- The rotation already decides this and we must not second-guess it. tick.lua
-- resolves `mistweaver.settings.aplVariant` into isFistweaver / isCastweaver /
-- isHybrid, and those flags drive the whole bundle. They live on the bundle's
-- own `ns` table though, which the host cannot reach -- MEASURED live on a
-- loaded MW: LN.isFistweaver, LN.isCastweaver, LN.isHybrid and _G.mistweaver
-- are all nil.
--
-- What IS reachable is the setting they are derived from: LN.Setting
-- ("aplVariant") answered "auto" live. So read that, and mirror tick.lua's own
-- rule for "auto" -- which its comment states plainly: without Jadefire
-- Teachings you are a castweaver, with it you are a fistweaver.
local MW_JADEFIRE_TEACHINGS = 388779

local function mwMeleeCapable()
    local variant
    pcall(function()
        local LN = AA.Engine
        if LN and LN.Setting then variant = LN.Setting("aplVariant", "auto") end
    end)
    variant = AA.Unwrap and AA.Unwrap(variant) or variant
    if variant == "fistweaver" or variant == "hybrid" then return true end
    if variant == "castweaver" or variant == "castweaver_lightning" then return false end
    -- "auto", or unreadable: derive from the talent exactly as tick.lua does.
    local ok, known = pcall(function()
        return IsPlayerSpell and IsPlayerSpell(MW_JADEFIRE_TEACHINGS) and true or false
    end)
    return ok and known or false
end

-- Lowest health percentage across the player and living party members, or nil
-- if nothing could be read. nil means "unknown", and the caller treats unknown
-- as "no pressure" rather than inventing a number -- the fistweave switch then
-- errs toward melee only when it genuinely sees a healthy team.
--
-- Health reads are laundered and the DIVISION happens inside the pcall: under
-- ForceTaint_Strong a secret reaching arithmetic throws, and reading the value
-- out to compare later is the exact mistake that class of bug keeps making.
function BotMove:_lowestAllyPct()
    local low
    local function consider(tok)
        local ok, pct = pcall(function()
            if not (UnitExists and UnitExists(tok)) then return nil end
            if UnitIsDeadOrGhost and UnitIsDeadOrGhost(tok) then return nil end
            local cur = AA.UnwrapNum and AA.UnwrapNum(UnitHealth(tok))
            local max = AA.UnwrapNum and AA.UnwrapNum(UnitHealthMax(tok))
            if not cur or not max or max <= 0 then return nil end
            return (cur / max) * 100
        end)
        if ok and pct and (not low or pct < low) then low = pct end
    end
    consider("player")
    for i = 1, 4 do consider("party" .. i) end
    return low
end

-- "HEALER" | "CASTER" | "MELEE" | "TANK", or nil when the spec cannot be read.
-- nil is the SAFE default: an unknown archetype runs no positioning brain, so a
-- bad read never steers the character on its own.
-- Assignment, NOT `local function` -- that would declare a fresh local and leave
-- the forward slot above nil, which is the whole defect being fixed here.
playerArchetype = function()
    local idx, role
    pcall(function()
        local s = GetSpecialization and GetSpecialization()
        idx = AA.UnwrapNum and AA.UnwrapNum(s) or s
        if type(idx) == "number" and idx > 0 and GetSpecializationRole then
            local r = GetSpecializationRole(idx)
            role = AA.Unwrap and AA.Unwrap(r) or r
        end
    end)
    if type(idx) ~= "number" or idx <= 0 then return nil end
    if role == "HEALER" then return "HEALER" end
    if role == "TANK"   then return "TANK" end
    if role == "DAMAGER" then
        local class = playerClassToken()
        class = AA.Unwrap and AA.Unwrap(class) or class
        local ranged = class and RANGED_DPS[class] and RANGED_DPS[class][idx]
        return ranged and "CASTER" or "MELEE"
    end
    return nil
end

-- Combat has started once ANYONE in the arena is in combat -- us, a teammate, or
-- an enemy. Before that (gates just opened, closing on the enemy) we are in the
-- PREP phase and simply follow the team. UnitAffectingCombat is truthiness-tested
-- inside the pcall, never compared, so a tainted read cannot throw.
local COMBAT_UNITS = { "player", "party1", "party2", "party3", "party4",
                       "arena1", "arena2", "arena3", "arena4", "arena5" }
local function inCombatPhase()
    for _, u in ipairs(COMBAT_UNITS) do
        local ok, c = pcall(function()
            return UnitExists and UnitExists(u)
                and UnitAffectingCombat and UnitAffectingCombat(u) and true or false
        end)
        if ok and c then return true end
    end
    return false
end

-- Do we currently have a live enemy target (the rotation's "draw")? This is the
-- MELEE engage trigger -- owner 2026-08-11: "as soon as we have a draw to the
-- enemy, stick to that enemy". Melee sticks the instant a target exists rather
-- than waiting on inCombatPhase (which can read false when the engine's combat
-- reads are tainted, leaving melee trailing the team all match). UnitCanAttack is
-- a plain boolean and read fine on a dummy, so this is the reliable signal.
local function hasHostileTarget()
    local ok, yes = pcall(function()
        return UnitExists and UnitExists("target")
            and UnitCanAttack and UnitCanAttack("player", "target")
            and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost("target")) and true or false
    end)
    return ok and yes or false
end

-- THE RED LINE ITSELF, as a boolean (owner 2026-08-18: "team follow NEEDS to stop
-- when we have a red line").
--
-- hasHostileTarget above reads the CLIENT'S HARD TARGET. The red line does not:
-- aa/ported/utility/drawings/drawings_targets.lua:85-105 draws it from
-- AA.player.position() to `AA.bestEnemyTarget.position()` in (225,50,50), gated
-- only on `draw_path_best_enemy_target`. So "we have a red line" means exactly
-- "AA.bestEnemyTarget is set" -- and the engine scores that enemy BEFORE anything
-- has hard-targeted it.
--
-- That gap is the bug this closes. Between the engine picking an enemy and a hard
-- target existing, the line was on screen and the engage gate still read false, so
-- _positionByRole fell through to _prepFollow and trailed the team while a red line
-- pointed at someone. Reading the SAME field the drawing reads is what makes the
-- two agree by construction rather than by luck.
--
-- Returns the UNIT, not a boolean, so the caller can pass it straight on -- and nil
-- rather than false, to match _assistTarget's shape at the same call site.
--
-- SECRET-SAFE: `exists`/`dead` are plain fields on an engine unit but can be SECRET
-- under taint, so the COMPARISON happens inside the pcall, not just the read. Same
-- rule as _assistTarget:1706 -- guarding the read alone still throws on the compare.
local function bestEnemyTarget()
    local LN = AA.Engine
    local u = LN and LN.bestEnemyTarget
    if not u then return nil end
    local good = false
    pcall(function() good = (u.exists and not u.dead) and true or false end)
    return good and u or nil
end

-- The default positioning brain, run each tick the rotation is NOT force-moving
-- us (AA.botForceMove nil). Only ranged backliners (HEALER, CASTER) get a brain
-- today; MELEE and TANK are recognised but not yet driven, so for them Auto only
-- carries the rotation's own movement blocks. Two phases: PREP (before first
-- combat) follows the team out of the gates; COMBAT runs the archetype anchor --
-- healer to the team, caster to the enemy target. Returns true if it steered.
-- === DO NOT TRY TO MOVE WHILE CONTROLLED ==================================
--
-- Owner 2026-08-23: *"if I am CC'd we should not try to move, its pointless
-- unless we are no longer ccd lol"*. Correct on both counts. While stunned,
-- feared, rooted or otherwise not in control, the movement keys do nothing, so
-- every repositioning decision made in that window is discarded work -- and it
-- is not free work: the healer brain costs a mesh query per candidate, which is
-- exactly what was freezing the client.
--
-- It is also a CORRECTNESS fix, not only a saving. Steering measures "am I
-- stuck" by whether the character moved while forward was held; a stun looks
-- identical to a wall from there, so driving into CC feeds the stuck ladder
-- false evidence and burns recovery attempts on a character that was never
-- stuck. The same shape as the pet-battle root, and the same rule applies: the
-- state that knows must stop the mover.
--
-- The pcall shape is lifted from trinket_assist.lua's selfControlled(): engine
-- unit fields can be SECRET under taint, so the truthiness test goes INSIDE the
-- pcall -- reading the value out and testing it later is the mistake this class
-- of bug keeps making. `silenced`/`disarm` are deliberately NOT included: they
-- stop casting, not walking.
--
-- *** hasControl IS DELIBERATELY NOT USED, unlike trinket_assist. *** MEASURED
-- live in an arena, 2026-08-23, sampling every 3 s:
--     10:53:15  cc=false  hasControl=true
--     10:53:21  cc=210873 hasControl=false      <- real CC
--     10:53:25  cc=false  hasControl=false      <- NOT CC'd, no control flag
--     10:53:44  cc=false  hasControl=false      <- again
--     10:53:47  cc=false  hasControl=true
-- It flaps to false with no CC present. Gating movement on `hasControl == false`
-- would have parked the healer at random for the rest of the match -- a far worse
-- bug than the one this gate fixes. It is tolerable in trinket_assist because a
-- false positive there only costs an early trinket; here it costs all movement.
--
-- The other four are live and clean: `cc` reads plain false when free and the
-- CC's spell id when not (8122 Psychic Scream, 210873 Hex), and stunned/rooted/
-- feared read false throughout. Truthiness is the right test -- a spell id is
-- truthy, false is not -- so this must never be "== true".
local function selfCCd()
    local LN = AA.Engine
    local p = LN and LN.player
    if not p then return false end          -- unknown: do not freeze movement
    local bad = false
    pcall(function()
        bad = (p.cc or p.stunned or p.rooted or p.feared) and true or false
    end)
    return bad
end

-- === WALK OUT OF A SILENCE ZONE ==========================================
--
-- Owner 2026-08-26: *"if i ever get solar beamed by a druid, it silences me till
-- i move out of its radius... can we add this to settings -> combat 'move out of
-- interupts'"*.
--
-- This is documented counterplay, not a guess. MD/retail/04-pvp/classes/druid.md:462,
-- writing about OUR OWN Balance druid's rootbeam combo: *"The rootbeam combo
-- must be issued as a unit. Split it across other casts and THE HEALER WALKS OUT
-- OF THE BEAM."* And :591 -- our beam logic hard-refuses against a Druid healer
-- precisely because they shift out of the silence. We already model walking out
-- as the thing that beats us; this is the other half.
--
-- *** THIS IS THE FIRST MOVEMENT-BASED AoE ESCAPE IN V2. *** REASONS has carried
-- `flee_aoe` (prio 100) and `kite` (30) since it was written and NOTHING HAS EVER
-- CALLED EITHER -- only six reasons are actually driven. So there was no AoE
-- avoider to extend here, and this is deliberately NOT one: it is scoped to
-- silence zones, where the escape is trivially correct (leave a circle) and the
-- payoff is unambiguous (a silenced healer heals nobody). General AoE avoidance
-- is a harder problem -- it needs to weigh damage against position -- and it is
-- not being smuggled in under this.
--
-- LATER THE SAME DAY (2026-08-26): general AoE avoidance was then written, and
-- THIS function is the template it was generalised from -- see _escapeAoe below.
-- `flee_aoe` is now driven; `kite` is still not. This one stays as it is rather
-- than being folded into it: a silence field is not damage, it is gated on
-- `player.silenced` (which is far cheaper and far more certain than any circle
-- scan), and it must keep firing when the AoE toggle is off. _positionByRole
-- tests _escapeAoe first, because 100 outranks 85.
--
-- RADIUS IS CARRIED IN THE TABLE, NOT READ OFF THE OBJECT. I intended to read it
-- from the areatrigger so a Blizzard tuning pass could not silently invalidate a
-- constant. The engine does not expose one: `objects.lua` has `boundingradius`
-- for UNITS and nothing for triggers, and the engine's own evade config
-- (aa/ported/evade/triggers.lua:39 `triggersToEvade`) hardcodes a `radius` per
-- entry for exactly this reason. Copying the authoritative shape beats inventing
-- a worse one, so the number lives here and is the tunable.
--
-- === HOW A LIVE AREATRIGGER IS IDENTIFIED (CORRECTED 2026-09-05) ========
--
-- `t.id` IS NOT USABLE FOR AN AREATRIGGER ON THIS BUILD, and every table in this
-- file that keys off it was therefore DEAD for triggers. getIdHelper
-- (aa/ported/utils/objects.lua:1334-1347) returns ObjectID(ptr) and only falls
-- back to AreaTriggerSpell(ptr).spellID2 when ObjectID returns 0 -- but
-- AreaTriggerSpell does not exist on this build (probed live 2026-09-05:
-- type == nil) and ObjectID hands back a VISUAL id: 135842816 came back for
-- three DIFFERENT triggers. So `SILENCE_ZONES[t.id]` and `danger[t.id]` could
-- never hit, no matter what the tables were keyed by.
--
-- The GUID does carry it. Field 6 is the AreaTriggerCreateProperties id, and
-- aa/data/areatrigger_names.lua (7,958 rows) joins that to the CREATING SPELL
-- offline via SpellEffect Effect=179. OM:TriggerSpell does exactly that lookup
-- -- deterministic, DB2 only, no learned/guessed data
-- (aa/systems/object_manager.lua:1179).
--
-- Non-capturing and module-level on purpose: this runs per in-range object per
-- scan (~7Hz), and an inline `pcall(function() ... end)` allocates a fresh
-- closure every call -- the exact GC churn measured on the danger plugin
-- 2026-09-03 (aa/scripts/mplus-danger/script.lua:113-117).
--
-- Reads are pcall'd WITH THE COMPARISON INSIDE, because a unit property under
-- engine taint can be a SECRET that throws when touched, not when read
-- (MEMORY: midnight-secret-value-taint). Unreadable -> nil -> the caller falls
-- back to t.id, and an unidentifiable trigger is simply not dangerous. Fail open.
local function _trigGuid(t)
    local g = t.guid
    if type(g) == "string" and g ~= "" then return g end
    return nil
end

-- Spell id for an object, or nil. Areatriggers resolve through the GUID; every
-- other object type has no AreaTrigger GUID prefix, so triggerPropsId rejects it
-- and this returns nil, leaving `t.id` (a real npc/object id there) untouched.
local function triggerSpellOf(t)
    local OM = AA.ObjectManager
    if not (OM and OM.TriggerSpell) then return nil end
    local okg, g = pcall(_trigGuid, t)
    if not (okg and g) then return nil end
    -- `t` is passed so TriggerSpell can read the spell id off the LIVE
    -- object first. Measured 2026-09-05: 4/4 live reads resolved while
    -- 0/4 of the same triggers resolved through the DB2 table, because the
    -- CreateProperties id the client reports at runtime is not the one in
    -- the spell's Effect 179 row (object_manager.lua, THE LIVE READ block).
    local oks, sid = pcall(OM.TriggerSpell, OM, g, t)
    if oks and type(sid) == "number" and sid > 0 then return sid end
    return nil
end

-- KEYED BY SPELL ID since 2026-09-05. These were the AreaTriggerCreateProperties
-- ids (983/29830/29945, aa/data/areatrigger_names.lua:361/5673/5695) matched
-- against `t.id` -- which is a visual id, so this table never matched anything
-- and _escapeSilence has never once fired on a real Solar Beam. The spell ids
-- were already recorded in the `spell` field of each row; they are now the key,
-- and triggerSpellOf above is what produces the value looked up.
local SILENCE_ZONES = {
    [78675]  = { name = "Solar Beam", props = 983,   radius = 8 },
    [420235] = { name = "Solar Beam", props = 29830, radius = 8 },
    [421399] = { name = "Solar Beam", props = 29945, radius = 8 },
}
local SILENCE_MARGIN = 2   -- yards CLEAR of the edge, so drift does not re-silence
local SILENCE_KEY    = "pvp.move_out_of_interrupts"

-- Walk straight out of the nearest silence zone we are standing in.
--
-- SELF-CANCELLING like the scream approach: once we are outside the radius the
-- silence drops, the pre-gate reads false and the archetype brain takes the tick
-- straight back. No arrival flag, no sticky -- unlike the fear pick there is
-- nothing to flicker between, because a circle has one correct answer.
function BotMove:_escapeSilence()
    if not (AA.Config and AA.Config:Get(SILENCE_KEY, true)) then return false end
    local LN = AA.Engine
    if not LN then return false end

    -- CHEAP PRE-GATE FIRST. `player.silenced` is a plain boolean on this build
    -- (measured live 2026-08-26: reads false, not nil, when free). It is also
    -- true for a Counterspell school lock, where there is no zone to leave -- the
    -- trigger scan below then finds nothing and we return false, which is the
    -- right answer. Truthiness, not `== true`: this can be SECRET under taint,
    -- so the test goes inside the pcall.
    local silenced = false
    pcall(function() silenced = LN.player.silenced and true or false end)
    if not silenced then return false end

    local px, py, pz = playerPos()
    if not px then return false end

    -- Nearest zone we are actually INSIDE. Nearest rather than first: standing in
    -- two overlapping beams, leaving the one whose edge is closest gets us out of
    -- that one soonest, and the next tick re-runs this for the other.
    local zx, zy, zz, zr, zname, zbest
    pcall(function()
        LN.triggers.loop(function(t)
            -- Spell id from the GUID, NOT t.id -- see the block above
            -- SILENCE_ZONES for why t.id can never match.
            local sid = triggerSpellOf(t)
            local cfg = sid and SILENCE_ZONES[sid] or nil
            if not cfg then return end
            if not t.exists then return end
            -- Our own team's beam cannot silence us; skip it rather than fleeing
            -- a friendly cast. Same check the engine's evadeTrigger makes.
            if t.creator and t.creator.friend then return end
            local tx, ty, tz = t.position()
            if not tx then return end
            local dx, dy = px - tx, py - ty
            local d = math.sqrt(dx * dx + dy * dy)
            if d > cfg.radius then return end          -- not inside this one
            if zbest and d >= zbest then return end
            zx, zy, zz, zr, zname, zbest = tx, ty, tz, cfg.radius, cfg.name, d
        end)
    end)
    if not zx then return false end

    -- Straight out. The shortest way out of a circle is radial, so unlike
    -- BreakLoS this needs no ring search and no LoS traces.
    local dx, dy = px - zx, py - zy
    local d = math.sqrt(dx * dx + dy * dy)
    if d < 0.1 then
        -- Dead centre: the outward vector is undefined. Any direction is equally
        -- correct, so take one rather than dividing by ~zero and steering to NaN.
        dx, dy, d = 1, 0, 1
    end
    local want = zr + SILENCE_MARGIN
    local t = want / d
    local gx, gy, gz = zx + dx * t, zy + dy * t, pz
    -- allowDanger = true -- SAME REASON AS THE FLEE PATH (:2188 / :2378), and it
    -- became load-bearing on 2026-09-05. Before this batch _dangerAt could never
    -- see an areatrigger at all (the id it matched was a VISUAL id, never a spell
    -- id -- see the block above SILENCE_ZONES), so this validate could not reject
    -- for danger. It can now, and the failure is concrete: a Solar Beam dropped
    -- ON TOP of a Consecration or a Death and Decay puts the radial exit point
    -- inside the other circle, _validateDest returns nil, we return false and we
    -- STAY SILENCED FOR THE FULL DURATION. _escapeAoe does not rescue us either,
    -- because Consecration and D&D are `flee = false` in AOE_STATIC, so
    -- worthFleeing is false and nothing else moves us out.
    --
    -- The trade is explicit: getting out of a silence outranks avoiding a damage
    -- circle. Standability is still fully enforced (allowDanger skips ONLY the
    -- _dangerAt test, not the mesh snap or the ledge check, :950-971), and a
    -- circle that IS genuinely worth fleeing still wins the tick outright --
    -- flee_aoe is prio 100 and _escapeAoe is called ahead of this function
    -- (:3424, the line above the call to this one). So this can only ever put us in a circle nothing else was going
    -- to move us out of anyway.
    local vx, vy, vz = self:_validateDest(gx, gy, gz, true)
    if not vx then return false end
    AA.Log:Debug("BotMove", "escaping %s: %.1fyd from centre, running to %.1f",
        tostring(zname), d, want)
    return self:_moveFor("escape_silence", vx, vy, vz)
end

-- === ENEMY AoE: STOP WALKING INTO IT, AND LEAVE IT WHEN CAUGHT ===========
--
-- Owner 2026-08-26: the bot is *"walking right into enemy AOE attacks, a lot"*.
--
-- There were TWO defects and the second is the bigger one:
--
--   1. `flee_aoe` (prio 100) and `kite` (30) have sat in BotMove.REASONS since
--      the file was written and NOTHING HAS EVER CALLED EITHER -- only six of
--      the eight reasons were driven. _escapeSilence's own comment says so. So
--      there was no "get out of it" behaviour at all, at any priority.
--   2. The destination scorer is AoE-BLIND. Every positioning brain routes its
--      chosen spot through _validateDest, which snapped to the arena mesh,
--      rejected ledge lips and checked NOTHING ELSE; MaintainHealPosition scores
--      candidates purely by how many allies they heal. So the bot did not merely
--      fail to flee -- it actively PATHED INTO one, because the thing choosing
--      where to stand could not see it.
--
-- (2) is fixed inside _validateDest -- ONE change that covers every brain, every
-- archetype and every spec at once. (1) is _escapeAoe below, driven from
-- _positionByRole ahead of _escapeSilence because 100 outranks 85.
--
-- === WHERE THE CIRCLES COME FROM, AND WHY NOT FROM WHERE YOU EXPECT =====
--
-- MEASURED live in a 3v3, priest/holy loaded, arena+pvp true, 2026-08-26:
--     AA.GetList("aoe_drawings")     = 0 entries, 0 carrying a radius
--     objects matching that list     = 0
--     live AA.triggers               = 1, and its fields read
--         id=135327744  name=""  spellID=nil  radius=nil  dist=4859yd  creator=nil
--
-- Three conclusions, and they set the entire design:
--
-- * `aoe_drawings` IS GENUINELY EMPTY, not empty-because-no-rotation. It is a
--   user-populated GUI list that ships with nothing in it, which also means
--   drawings_aoe.lua currently draws nothing for this user. It CANNOT be the
--   primary source. It is read below as optional ENRICHMENT, and this code is
--   correct if it stays empty forever.
-- * AREATRIGGERS CARRY NO RADIUS (`radius = nil`, confirmed on the live object).
--   There is nothing to read off the object, so a radius TABLE is mandatory --
--   the same conclusion the engine reached (aa/ported/evade/triggers.lua hardcodes a
--   radius per entry) and the same one _escapeSilence reached above.
-- * `AA.triggers` CONTAINS NON-AREATRIGGER JUNK. That 9-digit id is not an
--   areatrigger: every id in aa/core/data/id_trigger.lua is 4-6 digits and every
--   id in aa/data/areatrigger_names.lua is 3-5, and the object was 4859 yards
--   away with no name and no creator. Membership of the list proves nothing. So
--   an entry only counts when its id MATCHES the table, it reports `exists`, it
--   resolves as NOT ours, and it is inside AOE_SCAN_RANGE.
--
-- The primary source is therefore a static id -> radius table, and it is NOT
-- invented: it is the DEFAULT `aoe_drawings` table that ships inside the
-- vendored engine at aa/ported/utility/drawings/drawings_gui.lua:163-419 -- id,
-- radius and name per entry, the exact numbers the engine WOULD draw if the list
-- were populated. That is the same data the player is meant to see, taken from
-- the one place it actually exists.
--
-- Where a radius also appears in aa/ported/evade/triggers.lua the LARGER of the
-- two is used, because this is an avoidance radius and over-avoiding is the safe
-- error: Ring of Frost 8 (drawings) over 6.5 (evade); Song of Chi'ji 6 (evade)
-- over 4 (drawings). Every other overlap agrees exactly.
--
-- === WHAT IS DELIBERATELY LEFT OUT =====================================
--
-- The vendored table is a DRAWING list, not a danger list. Most of it is
-- friendly utility that is harmless to stand in even when an enemy owns it, and
-- avoiding those would move the character for nothing -- and moving is the
-- expensive thing a healer does. Excluded on purpose, with the reason:
--   Power Word: Barrier, Anti-Magic Zone, Darkness   -- buff THEIR side; being
--       inside costs us nothing.
--   Spirit Link / Earthen Wall / Tremor / Grounding  -- totems that help their
--       owner; standing near an enemy one is not a threat (killing it is the
--       counterplay, and that is aa/systems/lists.lua's job, not movement's).
--   Efflorescence, Wild Mushroom                     -- friendly ground heals.
--   Demonic Gateway / Circle, Soulwell, Refreshment Table, Port -- objects, not
--       effects. Radius 1-2. Walking around them is pure noise.
--   Flare                                            -- reveals stealth, does no
--       damage, and its 15yd ring is the LARGEST in the table. Treating it as
--       danger would have shoved the character around the map for free.
-- Anything on that list can be re-enabled by the user through the aoe_drawings
-- GUI list with `draw = "enemy"`, which the enrichment path honours.
local AOE_KEY        = "pvp.avoid_enemy_aoe"
local AOE_CLEAR_KEY  = "pvp.aoe_clearance"
local AOE_CLEAR_DEF  = 2      -- yards of clearance demanded OUTSIDE the edge
local AOE_TTL        = 0.15   -- seconds one scan is reused for (~7Hz rebuild)
local AOE_SCAN_RANGE = 45     -- yards; past this a circle cannot reach us
local AOE_MAX        = 24     -- hard cap on circles tracked by one scan
local AOE_BUDGET_MS  = 2      -- hard ceiling for ONE scan, in ms
local AOE_Z_TOL      = 8      -- yards of height before a circle is another floor
local AOE_FLEE_EXTRA = 1      -- overshoot past the clearance ring when fleeing
-- Give-up guard for a flee that is not working (rooted, walled in, or the circle
-- is following us). See the block in _escapeAoe for the measured case.
local FLEE_GIVEUP   = 1.0     -- s of trying before we judge whether it is working
local FLEE_PROGRESS = 0.75    -- yd shallower that counts as "it is working"
local FLEE_BLOCK    = 2.5     -- s of not trying after we stand down
local AOE_FLEE_TRIES = 4      -- mesh validations ONE flee decision may spend

-- === FRONTAL CONES AND RECTANGLES ======================================
--
-- *** A CONE IS NOT AN AREATRIGGER, WHICH IS WHY NONE OF THEM HAS EVER BEEN
-- AVOIDED. *** Measured on DB2 build_69273: 4,747 spells select through a cone
-- implicit target, 13,892 create an areatrigger, and the intersection is 22
-- (0.46%). Dragon's Breath (31661), Cone of Cold (120), Breath of Fire (115181)
-- and Cleave (845) have no CREATE_AREATRIGGER effect and no areatrigger aura at
-- all. A cone is resolved AT CAST TIME, server-side, against the caster's live
-- position and orientation (TrinityCore Spell.cpp:1273
-- SelectImplicitConeTargets) and spawns NO OBJECT. aoeCircles() below sweeps
-- four OBJECT lists, so every frontal cone in the game has been invisible to
-- this feature since it shipped. The fix is a NEW SOURCE -- hostile units
-- CURRENTLY CASTING -- not a new shape bolted onto the object path.
--
-- Geometry comes from AA.SpellShapes (aa/data/spell_shapes.lua, generated by
-- tools/gen_spell_shapes.py). Read that file's header before touching any of
-- this: `half` is RADIANS and ALREADY HALVED, and `back` -- not a sign on the
-- angle -- says the arc is centred on facing + pi.
--
-- ONE TABLE RATHER THAN SEVEN FILE-SCOPE LOCALS: bot_move.lua's main chunk
-- already declares 164 top-level locals and Lua 5.1 PUC allows 200 per
-- function, so new constants are grouped instead of spent one at a time.
local CONE = {
    -- Hostile casters examined per rebuild. Matches the ENEMIES_SCAN_CAP used
    -- by the per-candidate enemy scans further down (:2113 there, 8) with a
    -- little headroom, because this one runs ONCE per rebuild (~7 Hz) rather
    -- than once per candidate destination, and a rated BG can field more than
    -- three enemies worth looking at. Still a hard cap: an unbounded loop over
    -- every enemy is how a positioning tick becomes a frame hitch.
    MAX_CASTERS = 12,
    -- AA.Config key. DEFAULT FALSE -- see the gate in _escapeAoe. A hostile
    -- PLAYER re-aims continuously, so sidestepping their cone is answered by
    -- them simply turning; an NPC's cast is the case the sidestep is sound for.
    -- EASY TO FLIP: this is the only place the key is named, and the only
    -- behaviour behind it is whether a player-cast cone sets flee = true.
    SIDESTEP_PLAYERS_KEY = "move.coneSidestepPlayers",
    -- Arc length (yards) past which we walk the CHORD to the exit point instead
    -- of thinking of it as an arc. Steering walks straight lines anyway
    -- (AA.Steering drives WASD, see the header), so the chord is the same
    -- destination by a shorter path.
    ARC_CHORD_YD = 20,
    -- We may consider leaving through the FAR END of a cone only when this
    -- little of its length is left in front of us. Deliberately small: running
    -- along a cone's axis keeps theta constant and therefore keeps you inside
    -- it for its whole length, which is the exact bug this batch fixes.
    BACKOUT_SLACK_YD = 5,
    -- Clamp for the cone depth measure. sin() is not monotonic past a quarter
    -- turn, so a >180-degree cone would report a SMALLER depth at dead centre
    -- than at its edge without this. See aoeHit.
    QUARTER = math.pi * 0.5,
}

-- id -> { r = radius, name }. Numeric ids and radii copied verbatim from
-- drawings_gui.lua:163-419 (see the block above); no id here is invented and
-- none is derived. Trigger, npc and object ids all live in the same keyspace
-- because drawings_aoe.lua matches `unit.id` across four different lists.
local AOE_STATIC = {
    [102793] = { r = 8,   name = "Ursol's Vortex" },
    -- *** flee = false MEANS "DO NOT RUN OUT OF THIS, JUST DO NOT WALK INTO IT". ***
    --
    -- The distinction, from code review 2026-08-27. Consecration and Death and
    -- Decay are PERMANENT and CENTRED ON A MELEE WHO IS CHASING YOU. Treating
    -- them as flee triggers produced a guaranteed treadmill: flee out -> clear ->
    -- archetype brain glues/repositions back in -> flee out, forever, with the
    -- archetype brain starved every tick and no ability ever landing. A Ret
    -- paladin or DK simply has one of these up for the entire match.
    --
    -- They are still full danger for _validateDest, which is the half that
    -- matters: we will not CHOOSE to stand in one. We just will not chase our own
    -- tail once we are there. Standing in a Consecration is chip damage; standing
    -- still because we are busy fleeing it is losing the game.
    --
    -- Blizzard deliberately KEEPS flee = true: a mage casts it at a location and
    -- it does not follow you, so leaving it works and stays left.
    [26573]  = { r = 8,   name = "Consecration", flee = false },
    [382484] = { r = 8,   name = "Consecration", flee = false },
    [190356] = { r = 12,  name = "Blizzard" },
    [84714]  = { r = 10,  name = "Frozen Orb" },
    [45322]  = { r = 10,  name = "Frozen Orb" },
    [43265]  = { r = 8,   name = "Death and Decay", flee = false },
    [376081] = { r = 5,   name = "Champion's Spear" },
    [187651] = { r = 3,   name = "Freezing Trap" },
    [187699] = { r = 3,   name = "Tar Trap" },
    -- *** BINDING SHOT: MOVING IS WHAT TRIGGERS IT. *** Fleeing this does not
    -- escape it, it ARMS it -- the stun fires when you move too far from the
    -- centre. A flee trigger here is the single most self-defeating entry the
    -- table could have carried. Avoid standing in it; never run out of it.
    [109248] = { r = 5,   name = "Binding Shot", flee = false },
    [207684] = { r = 8,   name = "Sigil of Misery" },
    [353082] = { r = 8.5, name = "Ring of Fire" },
    -- *** EARTHGRAB ROOTS YOU, SO YOU CANNOT FLEE IT. *** MEASURED LIVE
    -- 2026-08-27, rated arena, and it is the exact treadmill the review warned
    -- about, at the edge rather than the centre:
    --     11:16:00  fleeing Earthgrab Totem (r=8.0): 0.2yd inside, running out
    --     ... eleven times in two seconds, 0.1-0.8yd inside each time ...
    --     11:16:04  goal unreachable (no progress 1.5s) -- abandoning
    -- We sat pinned at the rim, re-issuing a flee we could not act on, and every
    -- one of those ticks returned true and starved the healer brain -- so we were
    -- neither escaping NOR healing while rooted.
    --
    -- selfCCd() does test p.rooted and runs first, so this should have been
    -- unreachable. It was not, which means the root was not being read at that
    -- moment. Rather than chase that, the entry stops being a flee trigger: you
    -- cannot outrun a root, and the destination filter still keeps us from
    -- CHOOSING to stand in one.
    [60561]  = { r = 8,   name = "Earthgrab Totem", flee = false },
    [44199]  = { r = 8,   name = "Ring of Frost" },
    [61245]  = { r = 8,   name = "Capacitor Totem" },
    [212182] = { r = 8,   name = "Smoke Bomb" },
    -- Freezing Trap (MoP) is in evade/triggers.lua but NOT in the drawings
    -- default, so it comes in by name below rather than as a literal.
}

-- Resolved from AA.Engine.id.<domain>.<KEY> at first use rather than hardcoded,
-- because these are the entries the vendored default table itself expresses as
-- `AA.id.*` lookups. Anything that fails to resolve is SKIPPED and logged --
-- a missing id makes one circle invisible, never an error.
local AOE_BY_NAME = {
    { "spell",   "RING_OF_PEACE",      8, "Ring of Peace" },
    { "spell",   "SMOKE_BOMB_DEBUFF",  8, "Smoke Bomb" },
    { "spell",   "SMOKE_BOMB_2",       8, "Smoke Bomb" },
    { "npc",     "STATIC_FIELD_TOTEM", 8, "Static Field Totem" },
    { "trigger", "SONG_OF_CHI_JI",     6, "Song of Chi'ji" },
    { "trigger", "FREEZING_TRAP_MOP",  3, "Freezing Trap" },
}

-- Built once the engine id tables exist. Nil until then, which simply means no
-- danger is known yet -- every caller treats that as "clear", so a pre-engine
-- tick behaves exactly as it did before this change.
local aoeTable
local function aoeDangerTable()
    if aoeTable then return aoeTable end
    local LN = AA.Engine
    local ids = LN and LN.id
    if type(ids) ~= "table" then return nil end
    local t = {}
    for id, cfg in pairs(AOE_STATIC) do t[id] = cfg end
    local missing
    for i = 1, #AOE_BY_NAME do
        local e = AOE_BY_NAME[i]
        local dom = ids[e[1]]
        local id = type(dom) == "table" and dom[e[2]] or nil
        if type(id) == "number" then
            t[id] = { r = e[3], name = e[4] }
        else
            missing = (missing and (missing .. ", ") or "") .. e[1] .. "." .. e[2]
        end
    end
    -- Silence fields are hazards to WALK INTO as well as to leave, and their ids
    -- and radii are already attested above (_escapeSilence, from
    -- aa/data/areatrigger_names.lua). `t[id] or` so an entry that somehow
    -- appears in both keeps the danger table's radius.
    for id, cfg in pairs(SILENCE_ZONES) do
        t[id] = t[id] or { r = cfg.radius, name = cfg.name }
    end
    if missing then
        AA.Log:Warn(LOG, "AoE avoid: these ids did not resolve -- %s", missing)
    end
    aoeTable = t
    return t
end

-- The user's aoe_drawings list, if there is one. MEASURED EMPTY (see above), so
-- this is enrichment and nothing depends on it. Host implementation first: it is
-- the one that resolves rotation-declared lists correctly (aa/systems/lists.lua
-- "ours is right"); the engine's own GetList is the fallback.
local function aoeUserList()
    local L = AA.Lists
    if L and type(L.GetList) == "function" then
        local ok, r = pcall(function() return L:GetList("aoe_drawings") end)
        if ok and type(r) == "table" then return r end
    end
    local LN = AA.Engine
    if LN and type(LN.GetList) == "function" then
        local ok, r = pcall(LN.GetList, "aoe_drawings")
        if ok and type(r) == "table" then return r end
    end
    return nil
end

-- === THE CURATED AVOID SET, KEYED BY SPELL ID ==========================
--
-- aa/data/lists_areatriggers.lua is the hand-tuned, USER-EDITABLE set of
-- damaging enemy ground AoE, surfaced through AA.Lists as the "Area Triggers"
-- list on both the PvP and PvE tabs (aa/data/lists_catalog.lua:740/780). It is
-- keyed by SPELL ID -- Frozen Orb is [84714] radius 15 -- which is precisely
-- what triggerSpellOf now produces, so it can finally be consulted from here.
--
-- WHY IT IS CONSULTED FIRST. Its radii are hand-tuned for avoidance and the user
-- can edit them; AOE_STATIC is a copy of a DRAWING table. Where both carry an
-- id (Frozen Orb: curated 15, drawings 10) the curated number is the one the
-- owner tuned and the one the panel shows, so a user changing the slider and
-- seeing nothing happen would be the bug.
--
-- WHY AA.AreaTriggerShapes IS ONLY A RADIUS FALLBACK, NEVER A SOURCE. It has
-- 9,165 rows -- every areatrigger in the game, friendly utility and ambient
-- city decoration included. Treating membership as danger would have the bot
-- dodging Efflorescence and doorway triggers, which is the "shoved around the
-- map for free" failure the WHAT IS DELIBERATELY LEFT OUT block above exists to
-- prevent. DB2 cannot say which triggers HURT, so the SET stays curated and the
-- shapes table only answers "how big" for an id the curated set already named
-- (aa/data/lists_areatriggers.lua header says the same).
local AOE_LIST_PVP = "pvp_area_triggers"
local AOE_LIST_PVE = "pve_area_triggers"

-- PvP and PvE are SEPARATE profiles on purpose (editing one must never touch the
-- other -- lists_areatriggers.lua header), so the CONTEXT picks which one is
-- authoritative. Resolved once per rebuild, not per object.
local function aoeTriggerList()
    local kind
    pcall(function() local _, k = IsInInstance(); kind = k end)
    local var = (kind == "arena" or kind == "pvp") and AOE_LIST_PVP or AOE_LIST_PVE
    local out
    local L = AA.Lists
    if L and type(L.GetList) == "function" then
        pcall(function() out = L:GetList(var) end)
    end
    if type(out) ~= "table" then out = nil end
    return out
end

-- Radius for a curated spell id: the user's slider, else the real DB2 geometry,
-- else the table default. Returns nil when the entry says it does not damage us
-- (the "Damages us" checkbox, lists_catalog.lua:656) -- an unticked row is an
-- explicit "harmless, do not move for it" and must not become danger.
local AOE_LIST_DEFAULT_R = 8
local function aoeListRadius(entry, spell)
    if type(entry) ~= "table" then return nil end
    if entry.damagesUs == false then return nil end
    local r = tonumber(entry.radius)
    if r and r > 0 then return r end
    local shapes = AA.AreaTriggerShapes
    local g = shapes and spell and shapes[spell]
    if type(g) == "table" then
        local sr = tonumber(g.radius)
        -- Some rows carry shape but no radius (84714 Frozen Orb is one), so this
        -- is checked rather than assumed.
        if sr and sr > 0 then return sr end
    end
    return AOE_LIST_DEFAULT_R
end

-- A LABEL for a curated id, for the log line and nothing else. The list's own
-- rows carry no name column (aa/data/lists_catalog.lua areaTriggersFields is
-- instance/radius/damagesUs/damage), and "fleeing AoE (r=8.0)" is a much worse
-- log line than "fleeing Defile". Called only for an id that MATCHED, so a
-- handful of times per rebuild, never per object.
local function aoeListName(spell)
    local n
    pcall(function()
        if C_Spell and C_Spell.GetSpellName then n = C_Spell.GetSpellName(spell) end
        if type(n) ~= "string" or n == "" then n = nil end
    end)
    return n
end

-- Who owns this circle? Returns TWO values: `friendly, known`.
--
-- Adapted from drawings_aoe.lua's ownership resolution -- fleeing our own Healing
-- Rain is a bug, and that file is what decides friendly-green vs enemy-red for the
-- circle the player is looking at. Caller must run this inside a pcall: every
-- field here can be SECRET under taint.
--
-- *** THE SECOND RETURN VALUE IS THE FIX, AND IT EXISTS BECAUSE "UNKNOWN" AND
-- "HOSTILE" ARE NOT THE SAME ANSWER. *** (code review 2026-09-05)
--
-- This path had NEVER run against an areatrigger before this batch, because no
-- trigger id ever matched (see the block above SILENCE_ZONES). MEASURED live on
-- the Midnight build, read-only, against a real trigger:
--     ObjectCreator=function | target=table | creator=table | creator.friend=nil
-- so `.creator` can hand back a TABLE whose `.friend` is nil -- the unitPrototype
-- empty-object shell, not a resolved unit. The old code traced that input as:
-- creator.friend misses, creator.enemy misses, fall through to unit.friend (nil),
-- and the final line collapses it to `S = false` -- i.e. NOT FRIENDLY, i.e.
-- HOSTILE. Our own Consecration, Death and Decay or Entropic Rift (a PRIEST
-- spell, r=15, aa/data/lists_areatriggers.lua) would become a hostile circle we
-- flee from and refuse to stand in -- centred on our own target.
--
-- SO IT FAILS OPEN. Unknown ownership means "ignore this circle", never "treat it
-- as hostile". The asymmetry is deliberate and it is not close: a missed enemy
-- circle costs some avoidable damage and the player can still stand anywhere,
-- while a false hostile circle sitting on our own target breaks positioning
-- outright and is unrecoverable in-fight -- _dangerAt would reject every
-- destination near it, for every brain, for as long as it is on the ground.
--
-- Ownership is only ever POSITIVE evidence here. Every branch below requires a
-- field to read TRUE; nothing infers hostility from an absence.
local function aoeFriendly(LN, unit)
    local creator = unit.creator
    if creator then
        if creator.friend then return true, true end
        if LN.player and LN.player.isUnit and LN.player.isUnit(creator) then return true, true end
        if creator.enemy then return false, true end
    end
    -- No usable creator: ask the object itself. Real units answer this; the empty
    -- shell and most gameobjects do not, and those are exactly the ones we drop.
    if unit.friend then return true, true end
    if unit.enemy then return false, true end
    return false, false
end

-- The scanned set. Entries are REUSED in place rather than reallocated: this
-- rebuilds ~7 times a second for as long as movement is active, and churning 24
-- tables each time is garbage the arena does not need.
-- `unk` counts circles DROPPED THIS SWEEP for unresolvable ownership, and
-- `lastUnk` is the transition latch for its one Debug line. See aoeFriendly.
-- `cones` counts the non-circle entries this sweep (the fifth pass), `lastCones`
-- is its transition latch -- same shape as unk/lastUnk.
local aoeCache = { at = -1, n = 0, lastN = -1, unk = 0, lastUnk = -1,
                   cones = 0, lastCones = -1, coneSidestepPlayers = false,
                   list = {}, enabled = false, margin = AOE_CLEAR_DEF }

-- `flee` false marks a circle we avoid when CHOOSING a spot but never run out of
-- -- see the note in AOE_STATIC. Defaults true, so a user-list entry or any new
-- table row behaves as a normal flee trigger unless it opts out explicitly.
--
-- === THE RECORD CARRIES A SHAPE ========================================
--
-- `shape` DEFAULTS TO "circle" WHEN ABSENT, so every existing caller passes six
-- arguments exactly as before and gets exactly the behaviour it had. The extra
-- fields are for the cone/rect source (see the CONE block above):
--     cone   f = axis in RADIANS (already resolved through SpellShapes.back, so
--                nothing downstream ever adds pi), half = HALF angle in radians,
--                len = length in yards
--     rect   f = axis in radians, halfw = half-width in yards, len = length
-- `player` marks a caster that re-aims, and is read only by _escapeAoe.
--
-- *** EVERY FIELD IS ASSIGNED ON EVERY CALL, INCLUDING THE nil ONES. *** These
-- records are REUSED IN PLACE across rebuilds (see aoeCache above). A record
-- that held a cone last sweep and a circle this sweep would otherwise keep a
-- stale `f`/`half`/`len` alongside shape = "circle", and _escapeAoe would build
-- a sidestep against an axis nobody set this tick.
local function aoeAdd(x, y, z, r, name, flee, shape, f, half, halfw, len, player)
    if aoeCache.n >= AOE_MAX then return end
    local n = aoeCache.n + 1
    local c = aoeCache.list[n]
    if not c then c = {}; aoeCache.list[n] = c end
    c.x, c.y, c.z, c.r, c.name = x, y, z, r, name
    c.flee = (flee ~= false)
    c.shape = shape or "circle"
    c.f, c.half, c.halfw, c.len = f, half, halfw, len
    c.player = player and true or false
    if c.shape ~= "circle" then aoeCache.cones = aoeCache.cones + 1 end
    aoeCache.n = n
end

-- ONE object. Called through pcall PER OBJECT, not per list: a single secret
-- value must cost us that one circle, not the rest of the sweep.
local function aoeConsider(LN, danger, user, curated, isTrigger, px, py, over, unit)
    if aoeCache.n >= AOE_MAX then return end
    -- BUDGET FIRST. This used to sit AFTER the `danger[id]` hit, so it was never
    -- reached for a non-matching object -- which is every object in the sweep bar
    -- a handful. The stated "abandoned mid-sweep when it runs long" behaviour
    -- therefore never happened, and one full sweep of LN.objects always ran to
    -- completion. Arena scale (22 objects) is fine; a rated BG is an order of
    -- magnitude larger and this rebuilds ~7 times a second. Code review
    -- 2026-08-27.
    if over() then return end
    -- LAUNDER THE ID BEFORE INDEXING. `type(id) ~= "number"` is the known-broken
    -- guard: aa/core/taint.lua:60 records that type() returns "number" FOR A
    -- SECRET, which is how 723 errors got through in the Assassination bundle. A
    -- secret then reaches `danger[id]`, and taint.lua:100 states the consequence
    -- -- "a secret used as a table key forbids the whole table PERMANENTLY".
    -- Because aoeTable is memoised, that would poison every later lookup, drop
    -- aoeCache.n to 0 forever, and silently turn the entire AoE feature off for
    -- the session while the panel toggle still read "on". No log line, no error.
    --
    -- *** THE AREATRIGGER ID, AND WHY IT COMES FROM THE GUID (2026-09-05). ***
    --
    -- This used to read `unit.id` and nothing else, which meant this ENTIRE
    -- feature was dead for areatriggers -- the exact objects it was written for.
    -- getIdHelper returns ObjectID(ptr) for a trigger, which is a VISUAL id
    -- (135842816, measured against three different triggers), so `danger[id]`
    -- and the user list could never match a spell-id table. The bot has been
    -- walking into every Frozen Orb, Blizzard and Death and Decay since the
    -- feature shipped. See the block above SILENCE_ZONES for the full evidence.
    --
    -- triggerSpellOf is tried FIRST and `unit.id` is the fallback, not the
    -- reverse: an areatrigger's real identity is its creating spell. `unit.id`
    -- stays the answer for the units/objects lists, where it is a real npc /
    -- object id -- so nothing off those lists changes.
    --
    -- GATED ON isTrigger, and that gating is a COST decision, not a correctness
    -- one. triggerSpellOf would return nil for a non-trigger anyway (the GUID
    -- has no "AreaTrigger" prefix), but it costs a `unit.guid` string read per
    -- object -- and the cost shape this loop is built around is "an object that
    -- is not in the table costs a table index and nothing else" (see the
    -- COST SHAPE note in aoeCircles). A rated BG sweeps an order of magnitude
    -- more objects than the 22 measured in a 3v3, ~7 times a second, and the
    -- triggers list was measured at ONE entry. So only that list pays.
    local id
    if isTrigger then id = triggerSpellOf(unit) end
    if type(id) ~= "number" then
        id = AA.UnwrapNum and AA.UnwrapNum(unit.id) or nil
    end
    if type(id) ~= "number" then return end
    local cfg = danger[id]
    -- CURATED SET, ahead of the drawings copy -- see the block above
    -- AOE_LIST_PVP. `curated` is nil until AA.Lists is up, and a nil entry here
    -- simply leaves the old AOE_STATIC answer standing.
    local lcfg = curated and curated[id] or nil
    if type(lcfg) == "table" then
        local lr = aoeListRadius(lcfg, id)
        if lr then
            -- `flee` is carried from AOE_STATIC when we already knew this id, so
            -- enriching a Consecration from the list cannot silently turn it
            -- back into a flee trigger and restore the treadmill (the same trap
            -- the aoe_drawings path documents below).
            cfg = { r = lr,
                    name = lcfg.name or (cfg and cfg.name) or aoeListName(id) or "AoE",
                    flee = (cfg and cfg.flee) }
        else
            -- Explicitly marked harmless by the user ("Damages us" unticked).
            -- That is a deliberate choice about THIS id, so it wins outright --
            -- it must not fall through to a stale AOE_STATIC row and keep
            -- shoving the character around after the user turned it off.
            return
        end
    end
    local ucfg = user and user[id]
    if type(ucfg) == "table" and (cfg or ucfg.draw == "enemy") then
        -- ENRICHMENT. A user entry overrides our radius for something we already
        -- know, and ADDS anything they marked `draw = "enemy"` -- an effect you
        -- asked to be shown only when an enemy owns it is by definition one you
        -- care about when an enemy owns it. `draw = "always"` entries we do not
        -- already know are NOT added: that is where the soulwells and the
        -- friendly totems live, and adding them is the bug this avoids.
        local ur = tonumber(ucfg.radius)
        -- CARRY `flee` FORWARD. This rebuilds cfg as a fresh table, so without
        -- this an enriched Consecration silently became a flee trigger again and
        -- the treadmill came back only for users who had touched the list.
        cfg = { r = ur or (cfg and cfg.r) or 8,
                name = ucfg.name or (cfg and cfg.name) or "AoE",
                flee = (cfg and cfg.flee) }
    end
    if not cfg then return end
    if not unit.exists then return end
    -- OWNERSHIP, AND "UNKNOWN" IS TREATED AS "NOT OURS TO WORRY ABOUT". See the
    -- header on aoeFriendly for the measurement and the reasoning. Counted so a
    -- log can prove how often it happens; the count is reported once per change,
    -- at the bottom of aoeCircles, never per object.
    local friendly, knownOwner = aoeFriendly(LN, unit)
    if friendly then return end
    if not knownOwner then
        aoeCache.unk = aoeCache.unk + 1
        return
    end
    local x, y, z = unit.position()
    if type(x) ~= "number" or type(y) ~= "number" then return end
    local dx, dy = x - px, y - py
    if (dx * dx + dy * dy) > (AOE_SCAN_RANGE * AOE_SCAN_RANGE) then return end
    aoeAdd(x, y, z, cfg.r, cfg.name, cfg.flee)
end

-- The four lists drawings_aoe.lua unions with .plus(). Looped separately here
-- rather than combined, so one unavailable list cannot take the others with it,
-- and so no union table is allocated per scan.
local AOE_LISTS = { "triggers", "dynamicObjects", "units", "objects" }

-- === THE CASTER'S AXIS, READ RAW ========================================
--
-- *** DO NOT REPLACE THIS WITH unit.facingdir. *** That handler
-- (aa/ported/utils/objects.lua:3710-3719) is:
--     local value = rotationFunc(unit.truePointer)
--     if type(value) ~= "number" then return 0 end
-- i.e. IT RETURNS 0 ON A FAILED READ. Zero radians is due north -- a perfectly
-- plausible facing -- so a failed read would be indistinguishable from a real
-- one, and we would build a cone, a membership test and an escape vector around
-- a fabricated axis. That is strictly worse than not seeing the cone at all:
-- the sidestep would push the character INTO the real cone as often as out of
-- it. Geometry.UnitFacing:118 makes the same point ("nil means not readable
-- from here, never a substituted default").
--
-- So the native is read here and a non-number is REJECTED. nil propagates all
-- the way out and the cast is skipped -- one missed cone, never a wrong axis.
--
-- Name order matches objects.lua:3711 (ObjectRawRotation first, ObjectRotation
-- second). steering.lua:186 records that ObjectRawRotation is not a NilName name
-- on this build, so in practice ObjectRotation answers; the order is kept so the
-- two files cannot disagree if that changes.
local function casterAxis(unit)
    local fn = Host.ObjectRawRotation or Host.ObjectRotation or Host.ObjectFacing
    if type(fn) ~= "function" then return nil end
    local ptr
    if type(unit) == "table" then ptr = unit.truePointer or unit.pointer else ptr = unit end
    if not ptr then return nil end
    local ok, r = pcall(fn, ptr)
    if not ok then return nil end
    if AA.UnwrapNum then r = AA.UnwrapNum(r) end
    if type(r) ~= "number" then return nil end
    return r
end

-- The spell id a hostile unit is CASTING or CHANNELLING right now, or nil.
--
-- RAW NATIVES ON THE UNIT HANDLE, deliberately. AA.Unit.Casting is nil on this
-- build (it does not exist in the vendored corpus), so anything routed through
-- it silently reads "never casting" -- which for this feature means the whole
-- pass quietly does nothing. aa/core/taint.lua already wraps UnitCastingInfo and
-- UnitChannelInfo for laundering AND performs the handle -> token substitution
-- (taint.lua:130-186), so a handle for a token-backed unit (arena1-5, boss1-5,
-- target, ...) resolves; an untargeted object-manager unit outside that set
-- reads nil, which is a MISS, never a wrong id.
--
-- spellID position differs between the two natives and that is not cosmetic:
--     UnitCastingInfo  -> name, text, texture, startMS, endMS, isTrade, castID,
--                         notInterruptible, spellID          (9th)
--     UnitChannelInfo  -> name, text, texture, startMS, endMS, isTrade,
--                         notInterruptible, spellID          (8th)
-- Reading the 9th off a channel would hand us isEmpowered, not an id.
local function castingSpell(unit)
    local ptr
    if type(unit) == "table" then ptr = unit.truePointer or unit.pointer else ptr = unit end
    if not ptr then return nil end
    local id, label
    -- Laundering INSIDE the pcall, and the id is unwrapped before it is ever
    -- used as a table key: taint.lua:100 -- a secret used as a key forbids the
    -- whole table permanently, and AA.SpellShapes is loaded once per session.
    pcall(function()
        local fn = UnitCastingInfo
        if type(fn) == "function" then
            local n, _, _, _, _, _, _, _, s = fn(ptr)
            local u = AA.UnwrapNum and AA.UnwrapNum(s) or nil
            if type(u) == "number" then
                id = u
                label = AA.Unwrap and AA.Unwrap(n) or nil
            end
        end
    end)
    if not id then
        pcall(function()
            local fn = UnitChannelInfo
            if type(fn) == "function" then
                local n, _, _, _, _, _, _, s = fn(ptr)
                local u = AA.UnwrapNum and AA.UnwrapNum(s) or nil
                if type(u) == "number" then
                    id = u
                    label = AA.Unwrap and AA.Unwrap(n) or nil
                end
            end
        end)
    end
    if type(label) ~= "string" or label == "" then label = nil end
    return id, label
end

-- ONE hostile unit. Called through pcall PER UNIT, exactly like aoeConsider:
-- a single secret value must cost us that one cone, not the rest of the sweep.
--
-- WHAT MAKES A CONE "DANGEROUS" HERE, and why this is not the "membership means
-- danger" mistake the block above AOE_LIST_PVP warns about. That warning is
-- about AA.AreaTriggerShapes: 9,165 STANDING OBJECTS, most of them friendly
-- utility and city decoration, which would have the bot dodging Efflorescence
-- for the whole match. A cone is a different kind of thing entirely -- it exists
-- only while a HOSTILE unit is actively casting, it is gone the instant the cast
-- ends, and the record self-expires with it. So the cost of a false positive is
-- bounded by one cast bar rather than being permanent, and the failure the
-- warning describes (shoved around the map for free, forever) is not reachable.
--
-- The user's explicit "this does not damage us" is still honoured: an entry in
-- the curated Area Triggers list with damagesUs unticked drops the cast. That is
-- the one direction where the curated set can speak about a cast id.
local function aoeCastConsider(shapes, curated, sidestepPlayers, px, py, over, unit)
    if aoeCache.n >= AOE_MAX then return end
    if over() then return end                       -- budget first, as aoeConsider
    local id, castName = castingSpell(unit)
    if type(id) ~= "number" then return end
    local g = shapes[id]
    if type(g) ~= "table" then return end
    local shape = g.shape
    if shape ~= "cone" and shape ~= "rect" then return end
    local len = tonumber(g.len)
    if not len or len <= 0 then return end
    -- Explicit user opt-out only. A MISSING curated entry means nothing here --
    -- the curated list is keyed on areatrigger ids and will not carry cast ids.
    local lcfg = curated and curated[id] or nil
    if type(lcfg) == "table" and lcfg.damagesUs == false then return end
    if not unit.exists then return end
    local x, y, z = unitPos(unit)
    if type(x) ~= "number" or type(y) ~= "number" then return end
    local dx, dy = x - px, y - py
    if (dx * dx + dy * dy) > (AOE_SCAN_RANGE * AOE_SCAN_RANGE) then return end
    -- THE AXIS, and the whole feature is worthless without it -- see casterAxis.
    local f = casterAxis(unit)
    if not f then return end
    -- `back` is resolved HERE, once, so no code below aoeAdd ever has to know
    -- the rear-cone encoding exists. spell_shapes.lua's header derives why the
    -- rear arc's width is abs(ConeDegrees) and not its complement.
    if g.back then f = f + math.pi end
    -- FAIL-SAFE POLARITY ON "IS THIS A PLAYER". `unit.player` is ObjectType-based
    -- (objects.lua:4470) and works on handles, so this normally answers. When it
    -- cannot, UNKNOWN COUNTS AS PLAYER, i.e. avoid but do not flee -- the same
    -- fail-open direction aoeFriendly takes: an unresolvable read must never be
    -- the thing that makes the character move.
    local isPlayer = true
    pcall(function() isPlayer = (unit.player == true) end)
    -- flee = false for a player caster unless the gate is on. See the gate note
    -- in _escapeAoe: _dangerAt still refuses to CHOOSE a spot in the cone, we
    -- just do not chase a sidestep that the caster answers by turning.
    local flee = (not isPlayer) or sidestepPlayers
    -- The cast bar's own name, which we already have -- no second engine read
    -- just to make the Debug line readable.
    local label = castName or aoeListName(id) or ("Cone " .. id)
    if shape == "cone" then
        local half = tonumber(g.half)
        if not half or half <= 0 then return end
        aoeAdd(x, y, z, len, label, flee, "cone", f, half, nil, len, isPlayer)
    else
        local halfw = tonumber(g.halfw)
        if not halfw or halfw < 0 then return end
        aoeAdd(x, y, z, len, label, flee, "rect", f, nil, halfw, len, isPlayer)
    end
end

-- Rescan, at most every AOE_TTL. This is the ONLY expensive part of the feature
-- and it is paid once per ~0.15s, never per candidate destination.
--
-- COST SHAPE: O(objects) cheap `unit.id` lookups plus O(matches) position reads.
-- The id test is FIRST on purpose -- an object that is not in the table costs a
-- table index and nothing else. Measured scale in a live 3v3: 22 objects, 38
-- units. A battleground is far larger, which is what AOE_BUDGET_MS is for: the
-- scan is abandoned mid-sweep when it runs long, keeping whatever it already
-- found. Fewer circles means less avoidance, never a freeze -- and freezing the
-- client is exactly what the unbounded ring searches in this file did (see the
-- HARD TIME BUDGET note in _teamHoldPoint).
local function aoeCircles()
    local t = now()
    if (t - aoeCache.at) >= 0 and (t - aoeCache.at) < AOE_TTL then return aoeCache end
    aoeCache.at = t
    aoeCache.n = 0
    aoeCache.unk = 0
    aoeCache.cones = 0
    -- Config read ONCE per rebuild, not once per candidate: MaintainHealPosition
    -- evaluates dozens of destinations per tick and each one calls _dangerAt.
    -- Cost of that choice: toggling the setting takes up to AOE_TTL to bite.
    aoeCache.enabled = (AA.Config and AA.Config:Get(AOE_KEY, true)) and true or false
    aoeCache.margin = tonumber(AA.Config and AA.Config:Get(AOE_CLEAR_KEY, AOE_CLEAR_DEF))
        or AOE_CLEAR_DEF
    if not aoeCache.enabled then return aoeCache end
    local LN = AA.Engine
    local danger = aoeDangerTable()
    if not (LN and danger) then return aoeCache end
    local px, py = playerPos()
    if not px then return aoeCache end
    local user = aoeUserList()
    -- ONCE PER REBUILD, not per object: AA.Lists:GetList caches its built index
    -- but still resolves the active profile on every call (aa/systems/lists.lua
    -- :471), and this loop runs over every object in range.
    local curated = aoeTriggerList()
    local t0 = debugprofilestop and debugprofilestop() or nil
    local function over()
        if not t0 then return false end
        return (debugprofilestop() - t0) > AOE_BUDGET_MS
    end
    for li = 1, #AOE_LISTS do
        local name = AOE_LISTS[li]
        local L = LN[name]
        -- Only the areatrigger lists pay for GUID -> spell resolution. See the
        -- isTrigger note in aoeConsider. dynamicObjects is included because a
        -- persistent-area-aura effect (Rain of Fire, [5740] in the curated list)
        -- surfaces there rather than on `triggers`.
        local isTrigger = (name == "triggers" or name == "dynamicObjects")
        if type(L) == "table" and type(L.loop) == "function" and not over() then
            pcall(function()
                L.loop(function(unit)
                    pcall(aoeConsider, LN, danger, user, curated, isTrigger, px, py, over, unit)
                end)
            end)
        end
    end

    -- === FIFTH PASS: HOSTILE UNITS CURRENTLY CASTING =====================
    --
    -- The four lists above are OBJECT lists, and a frontal cone is not an
    -- object -- see the CONE block at :1583 for the 0.46% intersection
    -- measurement. This pass is the only place a cone can be seen at all.
    --
    -- LAST, and after the object sweep on purpose: the object lists are the
    -- proven source and must keep first claim on the AOE_MAX slots and on the
    -- AOE_BUDGET_MS window. If the budget is already spent, over() ends this
    -- pass immediately and we simply do not see cones this rebuild -- fewer
    -- circles, never a freeze, exactly as documented above.
    --
    -- COST SHAPE: LN.enemies is already swept once per _escapeAoe tick (the foe
    -- snapshot below), so the iteration cost is known and small -- 3 in an
    -- arena. Per unit this costs one UnitCastingInfo, and only a unit that IS
    -- casting something in AA.SpellShapes goes on to pay for a position and a
    -- rotation read. Capped at CONE.MAX_CASTERS regardless.
    do
        local shapes = AA.SpellShapes
        local E = LN.enemies
        if type(shapes) == "table" and type(E) == "table"
            and type(E.loop) == "function" and not over() then
            -- Read ONCE per rebuild, like aoeCache.enabled above, not once per
            -- unit. Default FALSE: see CONE.SIDESTEP_PLAYERS_KEY.
            local sidestepPlayers = (AA.Config
                and AA.Config:Get(CONE.SIDESTEP_PLAYERS_KEY, false)) and true or false
            -- Parked on the cache so _escapeAoe reads it per rebuild rather than
            -- per candidate, the same trade aoeCache.enabled documents above.
            aoeCache.coneSidestepPlayers = sidestepPlayers
            local seen = 0
            pcall(function()
                E.loop(function(unit)
                    if seen >= CONE.MAX_CASTERS then return end
                    seen = seen + 1
                    pcall(aoeCastConsider, shapes, curated, sidestepPlayers,
                        px, py, over, unit)
                end)
            end)
        end
    end
    -- OBSERVABILITY, THROTTLED. Until 2026-09-05 this scan found zero circles off
    -- the triggers list no matter what was on the ground (the id could not
    -- match -- see aoeConsider), and nothing said so: the toggle read "on", the
    -- feature did nothing, and there was no line to prove it either way. One
    -- Debug line when the SET CHANGES makes the fix falsifiable in a log.
    --
    -- Debug, not Info: INFO+ reaches the customer's chat (aa/core/logging.lua).
    -- Gated on a CHANGE in count, so a stable fight logs once, not 7x/second.
    --
    -- The CONE COUNT is reported separately for the same reason the count line
    -- exists at all: cones have never been tracked before, they come from a
    -- different source (a cast, not an object), and "0 cones" while a boss is
    -- mid-Breath is the one line that would prove the fifth pass is not firing.
    if aoeCache.n ~= aoeCache.lastN or aoeCache.cones ~= aoeCache.lastCones then
        aoeCache.lastN, aoeCache.lastCones = aoeCache.n, aoeCache.cones
        if aoeCache.n > 0 then
            local first = aoeCache.list[1]
            AA.Log:Debug(LOG,
                "AoE avoid: tracking %d hostile zone(s), %d cone/rect, e.g. %s (%s) r=%.1f",
                aoeCache.n, aoeCache.cones, tostring(first and first.name),
                tostring(first and first.shape), tonumber(first and first.r) or 0)
        else
            AA.Log:Debug(LOG, "AoE avoid: no hostile zones in range")
        end
    end
    -- FALSIFIABILITY FOR THE FAIL-OPEN. aoeFriendly drops a matched circle when
    -- it cannot positively establish an owner, which is the right trade but is
    -- invisible from the outside: the feature just looks like it is not tracking
    -- anything. This says so, on a CHANGE in the count only, so a steady state
    -- logs once rather than 7x/second. Debug -- INFO+ reaches the customer's chat
    -- frame (aa/core/logging.lua). If the fail-open is ever suspected of hiding
    -- real enemy AoE, this line is the evidence, and it names the sweep it came
    -- from by pairing with the count line above.
    if aoeCache.unk ~= aoeCache.lastUnk then
        aoeCache.lastUnk = aoeCache.unk
        AA.Log:Debug(LOG, "AoE avoid: %d matched circle(s) dropped -- owner unresolved",
            aoeCache.unk)
    end
    return aoeCache
end

-- === ONE ZONE, ONE POINT: INSIDE? AND HOW DEEP? =========================
--
-- 2D only -- the caller owns the height test. Returns nil when the point is
-- clear of THIS zone, else a depth in YARDS.
--
-- *** THERE IS EXACTLY ONE MEMBERSHIP TEST IN THIS FILE, AND THIS IS IT. ***
-- _dangerAt (choose a spot), the worthFleeing gate and the escape candidate
-- builder all call it. They used to hand-roll the same squared-distance
-- comparison, which was harmless while every zone was a circle and is not
-- harmless now: a cone that _dangerAt rejects but worthFleeing thinks we are
-- clear of would mean "refuse every destination, never move" -- the standing
-- still IN the damage failure the _escapeAoe header exists to prevent.
--
-- *** DEPTH IS ALWAYS YARDS, FOR EVERY SHAPE. *** _escapeAoe scores candidates
-- as `depth * 100 + contested * 10 + distance` (see that loop). A depth
-- returned on any other scale -- radians, most obviously -- would let a single
-- cone outweigh every circle in the fight and pick a destination on the
-- strength of a unit mismatch.
--
-- SHAPES:
--   circle  inside iff d < r + margin.        depth = (r + margin) - d
--   cone    inside iff d < len + margin AND |theta| < half, where theta is the
--           signed wrapped angle between the cone AXIS and the bearing from the
--           caster to the point (TrinityCore Position::HasInArc, Position.cpp
--           :173-190, is the same test written as arc/2).
--           depth = d * sin(half - |theta|), the PERPENDICULAR distance from
--           the point to the nearer edge ray -- i.e. how far sideways we must
--           travel to leave. Yards, and it falls to 0 exactly at the edge.
--           The angle is clamped to a quarter turn before sin(): sin is not
--           monotonic past that, so a >180 degree cone would otherwise report
--           LESS depth dead centre than at its edge and the scorer would prefer
--           the middle of it.
--           NO ANGULAR MARGIN. The margin widens the LENGTH only, deliberately:
--           the escape overshoots the angular edge by CONE.margin-equivalent
--           itself (Mang below), so adding one here as well would make the
--           escape's own destination still test as "inside" and the flee would
--           re-issue forever.
--   rect    Position::HasInLine (Position.cpp:192-200) is
--               HasInArc(pi) and |sin(angle)| * dist2d < width + objSize
--           i.e. in the forward half-plane, and within halfw sideways. objSize
--           is the TARGET's combat reach, which the margin stands in for.
--           along = cos(theta) * d must be within [0, len + margin) -- the
--           forward-half test and the length test in one.
--           depth = (halfw + margin) - |sin(theta)| * d. Yards.
local function aoeHit(c, x, y, margin)
    local dx, dy = x - c.x, y - c.y
    local shape = c.shape
    if shape == nil or shape == "circle" then
        local edge = c.r + margin
        local q = dx * dx + dy * dy
        if q >= (edge * edge) then return nil end
        return edge - q ^ 0.5
    end
    local f, len = c.f, c.len
    if type(f) ~= "number" or type(len) ~= "number" then return nil end
    local d = (dx * dx + dy * dy) ^ 0.5
    -- Dead on the caster: every direction is inside, and atan2(0,0) is not a
    -- bearing. Report the deepest this zone can be so the scorer never prefers
    -- standing on top of the caster, and let the escape's own dead-centre guard
    -- (below) choose the direction.
    if d < 0.1 then return len end
    local theta = math.atan2(dy, dx) - f
    theta = (theta + math.pi) % (math.pi * 2) - math.pi
    local at = theta < 0 and -theta or theta
    if shape == "cone" then
        local half = c.half
        if type(half) ~= "number" then return nil end
        if d >= (len + margin) then return nil end
        if at >= half then return nil end
        local a = half - at
        if a > CONE.QUARTER then a = CONE.QUARTER end
        local depth = d * math.sin(a)
        if depth > len then depth = len end
        if depth <= 0 then return nil end
        return depth
    end
    if shape == "rect" then
        local halfw = c.halfw
        if type(halfw) ~= "number" then return nil end
        local along = math.cos(theta) * d
        if along < 0 or along >= (len + margin) then return nil end
        local side = math.abs(math.sin(theta)) * d
        local edge = halfw + margin
        if side >= edge then return nil end
        return edge - side
    end
    return nil
end

-- === IS THIS WORLD POINT INSIDE A HOSTILE AoE? =========================
--
-- Returns nil when the point is clear -- so `if self:_dangerAt(x,y,z) then` is
-- the reject test. When it is NOT clear it returns
--     depth   yards INSIDE the danger edge of the worst circle covering it
--             (bigger = worse), which is what lets "nowhere is safe" pick the
--             least-bad option instead of giving up
--     radius  that circle's radius
--     name    that circle's name, for the log line
--
-- HOT PATH. This is called once per candidate destination and the healer's ring
-- search evaluates up to 72 of them per tick, so it does NO engine reads at all:
-- everything it touches is the pre-scanned cache above. One squared-distance
-- test per tracked circle, capped at AOE_MAX = 24, so the absolute worst case is
-- 72 x 24 = 1728 float compares -- roughly the cost of a SINGLE LoS trace, and
-- that ring already fires one trace per teammate per candidate.
--
-- Height is compared with a generous tolerance rather than ignored: a
-- Consecration on the floor below Mugambala's bridge is not our problem, and
-- treating it as ours would reject the bridge. Skipped entirely when either z is
-- not a number, because a bad height must never HIDE a circle.
-- How many enemies are within `radius` of an ARBITRARY POINT, and how close is
-- the nearest? Returns count, nearestDistance -- or 0, nil when none are found
-- or the enemy list cannot be read.
--
-- WHY A POINT AND NOT A UNIT. The engine already answers "enemies around a
-- UNIT" (LN.enemies.around, used at :2283). What positioning code needs is the
-- same question about a CANDIDATE point it is considering standing on, before
-- it goes there. _dangerAt answers "is this point inside a telegraph"; this
-- answers "how contested is this point" -- related, different, and both needed
-- to choose between candidate spots.
--
-- Identified as a genuine gap in MD/07-navigation/movement-api-comparison.md
-- [MAC-3]: a competitor engine exposes the same query and builds its position
-- policy on it, and we had no equivalent.
--
-- Capped at ENEMIES_SCAN_CAP because callers evaluate this per candidate in a
-- ring search -- FindCoverSpot alone tries up to 60 points -- and an uncapped
-- loop over every enemy per candidate is how a positioning tick becomes a
-- frame hitch. The cap matches the one the diagnostics path at :2461 uses.
local ENEMIES_SCAN_CAP = 8

function BotMove:EnemiesAround(x, y, z, radius)
    if type(x) ~= "number" or type(y) ~= "number" then return 0, nil end
    radius = tonumber(radius) or 0
    if radius <= 0 then return 0, nil end

    local LN = AA.Engine
    if type(LN) ~= "table" or type(LN.enemies) ~= "table"
        or type(LN.enemies.loop) ~= "function" then
        return 0, nil
    end

    local count, nearest, seen = 0, nil, 0
    pcall(function()
        LN.enemies.loop(function(u)
            if seen >= ENEMIES_SCAN_CAP then return end
            seen = seen + 1
            local ex, ey = unitPos(u)
            if not ex then return end
            local dx, dy = ex - x, ey - y
            local d = (dx * dx + dy * dy) ^ 0.5
            if d <= radius then
                count = count + 1
                if not nearest or d < nearest then nearest = d end
            end
        end)
    end)
    return count, nearest
end

function BotMove:_dangerAt(x, y, z)
    local cache = aoeCircles()
    if not cache.enabled or cache.n == 0 then return nil end
    if type(x) ~= "number" or type(y) ~= "number" then return nil end
    local margin = cache.margin
    local worst, wr, wn
    for i = 1, cache.n do
        local c = cache.list[i]
        local okz = true
        if type(z) == "number" and type(c.z) == "number" then
            local dz = z - c.z
            if dz < 0 then dz = -dz end
            okz = dz <= AOE_Z_TOL
        end
        if okz then
            -- The circle branch inside aoeHit is the old test verbatim; a cone
            -- or a rect takes its own branch there. Every shape hands back a
            -- depth in YARDS, so `worst` still means the same thing and the
            -- callers below are untouched.
            --
            -- The second return is called `radius` by this function's contract
            -- and is only ever used for a log line. For a cone/rect it is `len`
            -- (aoeCastConsider passes len as `r` for exactly this reason), so
            -- "fleeing Breath of Fire (r=12.0)" reads correctly.
            local depth = aoeHit(c, x, y, margin)
            if depth and (not worst or depth > worst) then
                worst, wr, wn = depth, c.r, c.name
            end
        end
    end
    return worst, wr, wn
end

-- Public read, for a probe or a panel: are we standing in one right now?
function BotMove:DangerHere()
    local px, py, pz = playerPos()
    if not px then return nil end
    return self:_dangerAt(px, py, pz)
end

-- Eight compass directions, same shape as HOLD_DIRS further down (which is not
-- in scope here). Deliberately coarse: this runs while we are taking damage, so
-- a fast decent answer beats a slow optimal one.
local AOE_FLEE_DIRS = {
    { 1, 0 }, { 0.7071, 0.7071 }, { 0, 1 }, { -0.7071, 0.7071 },
    { -1, 0 }, { -0.7071, -0.7071 }, { 0, -1 }, { 0.7071, -0.7071 },
}
local aoeFleeScratch = {}

-- === RUN OUT OF THE ONE WE ARE STANDING IN =============================
--
-- Generalised from _escapeSilence, which is the proven shape: find the circle
-- you are inside, run radially out past its radius plus a margin, self-cancel by
-- simply no longer being inside, and guard the dead-centre case rather than
-- dividing by ~zero and steering to NaN.
--
-- What is GENERAL here that was not there: a silence field is one circle with
-- one correct answer, but ordinary AoE overlaps. So this builds candidates --
-- the radial exit of every circle we are inside, plus eight compass points --
-- scores each with _dangerAt, and takes the best. Score is
-- `depth * 100 + distance`, i.e. SAFETY DOMINATES ABSOLUTELY and distance only
-- breaks ties among equally safe spots, so it never trades standing in a Frozen
-- Orb for a shorter walk.
--
-- *** WHEN EVERYWHERE IS DANGEROUS *** -- the trap this whole feature had to
-- avoid. _validateDest rejects a dangerous destination by returning nil, and if
-- every candidate is dangerous every brain gets nil and the character stands
-- still IN the AoE, which is the worst possible outcome. Two things stop that:
--   * this function passes allowDanger = true, so the flee path is never blocked
--     by its own danger test. It still gets the mesh/ledge validation.
--   * a LEAST-BAD candidate is chosen when no safe one exists. Being 2 yards
--     inside the edge beats being dead centre, and next tick re-runs from the
--     better spot, so the character walks out of overlapping fields in steps
--     rather than declaring the problem unsolvable.
-- The remaining "everything is dangerous" case -- we are CLEAR and every place
-- we might reposition to is not -- correctly resolves to standing still, because
-- where we are standing is by definition safe.
--
-- AOE_FLEE_TRIES caps the mesh validations one decision may spend. _validateDest
-- is ~3ms on a hit and can spiral on a miss (see _teamHoldPoint), so an
-- unbounded walk of ten candidates is a 30ms+ tick while we are being hit.
function BotMove:_escapeAoe()
    local cache = aoeCircles()
    if not cache.enabled or cache.n == 0 then return false end
    local px, py, pz = playerPos()
    if not px then return false end
    local depth, radius, name = self:_dangerAt(px, py, pz)
    if not depth then
        -- Clear of everything: the flee worked (or there was nothing). Reset the
        -- give-up tracker so the next circle starts from a clean slate rather
        -- than inheriting a stale stand-down.
        self._aoeFlee = nil
        return false
    end
    local tnow0 = now()

    local margin = cache.margin
    -- ARE WE INSIDE ANYTHING WORTH RUNNING FROM? _dangerAt answers for every
    -- circle, because _validateDest must refuse to CHOOSE any of them. Fleeing is
    -- the narrower question, and a Consecration or Death and Decay answers it
    -- "no" -- see the flee=false note in AOE_STATIC for why running out of a
    -- permanent circle centred on the melee chasing you is a treadmill.
    --
    -- Checked HERE rather than inside _dangerAt so the destination filter keeps
    -- its full picture: we still will not walk into one, we just will not flee
    -- one we are already standing in.
    do
        -- SAME membership test as _dangerAt, via aoeHit -- see the header there
        -- for why the two must not be allowed to disagree. Before cones this was
        -- a hand-rolled circle comparison; with a cone in the cache it would have
        -- answered "inside" for any point within `len` of the caster, in every
        -- direction including behind them.
        local worthFleeing = false
        for i = 1, cache.n do
            local c = cache.list[i]
            if c.flee and aoeHit(c, px, py, margin) then worthFleeing = true break end
        end
        if not worthFleeing then return false end
    end

    -- *** IF FLEEING IS NOT WORKING, STOP FLEEING. ***
    --
    -- The two flee=false entries above fix the two effects I know root you. This
    -- fixes the ones I do not, and it is the general form of the same lesson:
    -- MEASURED live 2026-08-27, eleven flee attempts in two seconds against an
    -- Earthgrab Totem, depth never improving past 0.1-0.8yd inside, every tick
    -- returning true and starving the healer brain. We were neither escaping nor
    -- healing.
    --
    -- So: remember how deep we were when this flee started. If we have not got
    -- MEASURABLY shallower within FLEE_GIVEUP seconds, the flee is not working --
    -- rooted, walled in, or the circle is following us -- and continuing to
    -- return true is strictly worse than handing the tick back to the archetype
    -- brain, which can at least heal. Give up for a cooldown, then allow a retry
    -- in case the situation changed.
    --
    -- Deliberately measured on DEPTH, not on position: a circle centred on a
    -- melee who is chasing us moves, so "did I move" is the wrong question and
    -- "am I less inside it" is the right one.
    do
        local st = self._aoeFlee
        if st and (tnow0 - st.at) < FLEE_BLOCK then
            return false                            -- gave up recently; let the brain work
        end
        if not st or st.done or (tnow0 - st.at) > FLEE_GIVEUP * 3 then
            self._aoeFlee = { at = tnow0, depth0 = depth, done = false }
        else
            local elapsed = tnow0 - st.at
            if elapsed >= FLEE_GIVEUP then
                if depth >= (st.depth0 - FLEE_PROGRESS) then
                    AA.Log:Debug(LOG,
                        "flee not working on %s (%.1fyd inside after %.1fs) -- standing down",
                        tostring(name), depth, elapsed)
                    self._aoeFlee = { at = tnow0, done = true }
                    return false
                end
                self._aoeFlee = { at = tnow0, depth0 = depth, done = false }
            end
        end
    end
    local cand, nc = aoeFleeScratch, 0
    -- Radial exits FIRST -- the shortest way out of a circle is straight out,
    -- and the scorer prefers the nearest safe candidate, so these win whenever
    -- they are actually clear.
    --
    -- *** RUNNING RADIALLY OUT OF A CONE IS THE BUG, NOT THE FIX. ***
    -- E = P + normalize(P - O) * k holds theta EXACTLY constant: the bearing
    -- from the caster to us does not change when we move directly away from the
    -- caster. So the radial exit -- correct and shortest for a circle -- keeps
    -- us inside a cone for its entire length, and against a 40yd Breath that is
    -- 40 yards of standing in the fire while believing we are escaping. A cone
    -- is left SIDEWAYS, across the arc, so it gets its own branch.
    --
    -- === WHY THE SIDESTEP IS NOT THE 2026-08-11 DISTANCE GRADIENT =========
    --
    -- Read the doctrine block above MELEE_FLOOR and the `nearest` rationale on
    -- _backOffSpot before changing any of this. On 2026-08-11 an enemy-distance
    -- SCORING TERM made the healer drift backwards forever chasing a number.
    -- The four properties that keep a step on the FLOOR side of that line are
    -- preserved here exactly, and they are the design:
    --
    --   1. MEMBERSHIP IS A BOOLEAN TEST, NOT A SCORE. The gate is
    --      `aoeHit(c, px, py, margin)` -- am I inside the arc, yes or no. There
    --      is no angle or distance value that makes this WANT more clearance;
    --      it can only rule the spot we are standing on illegal. `depth` is
    --      used to RANK candidates once we have already decided to move, which
    --      is the same role it has played for circles since this shipped, and
    --      it is never a reason to move in the first place.
    --   2. IT SWITCHES ITSELF OFF ONCE CLEAR. One degree outside the arc,
    --      aoeHit returns nil, worthFleeing is false and _escapeAoe returns
    --      false on its first branch. Two degrees clear and two radians clear
    --      are identical to it -- the doctrine block's own test for a floor.
    --   3. THE STEP IS THE SMALLEST SUFFICIENT ONE. `need` is the angular
    --      DEFICIT (half - |theta|) plus ONE fixed margin (Mang, the angular
    --      width of `margin` yards at our current range), and the destination
    --      is placed at exactly that angle. It is never "get as far from the
    --      axis as possible" -- that is the maximiser shape the `nearest`
    --      rationale identifies as the gradient, and it is what would walk the
    --      healer to the far side of the arena to dodge a 10yd Cleave.
    --   4. IT CANNOT INTEGRATE. theta and d are recomputed FROM THE LIVE
    --      POSITIONS every tick; nothing here is accumulated, remembered or
    --      compared against a previous step. d is deliberately HELD CONSTANT by
    --      the sidestep -- the exit point sits on the SAME arc radius we are on
    --      -- so repeated evaluation cannot ratchet us outward. The only state
    --      is self._aoeFlee, which exists to STOP fleeing, never to continue it.
    local function addCand(ex, ey)
        nc = nc + 1
        local e = cand[nc]; if not e then e = {}; cand[nc] = e end
        e.x, e.y = ex, ey
    end
    for i = 1, cache.n do
        local c = cache.list[i]
        local dx, dy = px - c.x, py - c.y
        local d = (dx * dx + dy * dy) ^ 0.5
        local shape = c.shape
        if shape == "cone" or shape == "rect" then
            -- === THE SIDESTEP =============================================
            --
            -- Only built when we are actually inside (aoeHit), so this is the
            -- same boolean gate the destination filter uses -- never a score.
            --
            -- *** THE PLAYER GATE. *** A hostile PLAYER re-aims continuously, so
            -- stepping out of their Dragon's Breath is answered by them turning
            -- and the sidestep becomes a treadmill of the kind AOE_STATIC's
            -- flee = false entries already document. aoeCastConsider therefore
            -- sets flee = false for a player caster unless
            -- CONE.SIDESTEP_PLAYERS_KEY is on, and this skips building a
            -- candidate for one. We still never CHOOSE to stand in it
            -- (_dangerAt does not consult flee), and the cheaper answer to a
            -- player's cast -- break line of sight -- is BotMove:BreakLoS /
            -- FindCoverSpot further down, which this returning false hands the
            -- tick back to.
            --
            -- WHETHER RETAIL BOSSES LOCK FACING AT CAST START is a live-mechanics
            -- question for the owner. If they do not, flip the default of
            -- CONE.SIDESTEP_PLAYERS_KEY's sibling behaviour by treating NPCs the
            -- same way; the gate is one boolean in aoeCastConsider and nothing
            -- else in this file depends on the distinction.
            local allowed = (not c.player) or cache.coneSidestepPlayers
            local f, len = c.f, c.len
            if allowed and aoeHit(c, px, py, margin)
                and type(f) == "number" and type(len) == "number" then
                -- theta: signed, wrapped, from the AXIS to our bearing. d is
                -- read live and is NOT accumulated anywhere.
                local theta, dd = 0, d
                if dd < 0.1 then
                    -- Standing on the caster. The bearing is undefined; take the
                    -- axis itself and let the deterministic s below pick a side,
                    -- exactly as the circle path takes (1,0) at dead centre.
                    dd = 1
                else
                    theta = math.atan2(dy, dx) - f
                    theta = (theta + math.pi) % (math.pi * 2) - math.pi
                end
                local at = theta < 0 and -theta or theta
                -- SHORTER WAY OUT. On theta == 0 (dead on the axis) both sides
                -- cost the same, so +1 is taken deterministically -- the same
                -- choice, for the same reason, as the circle branch's (1,0).
                local s = (theta >= 0) and 1 or -1
                -- ANGULAR WIDTH OF `margin` YARDS AT OUR RANGE, not a constant.
                -- At 3yd from the caster 2 yards of clearance is ~34 degrees; at
                -- 30yd it is ~4. A fixed angular pad would either overshoot
                -- wildly up close or fail to clear the edge far out.
                local Mang = math.atan2(margin, dd > 1.0 and dd or 1.0)
                local Geo = AA.Geometry
                if shape == "cone" then
                    local half = c.half or 0
                    -- SMALLEST SUFFICIENT STEP: the angular DEFICIT plus one
                    -- fixed margin. Never "as far as possible" -- see the
                    -- anti-gradient note below.
                    local need = (half - at) + Mang
                    if need < 0 then need = 0 end
                    local phi = f + s * (half + Mang)
                    local ex, ey
                    if Geo and Geo.PointFrom then
                        ex, ey = Geo.PointFrom(c.x, c.y, nil, dd, phi)
                    else
                        ex, ey = c.x + math.cos(phi) * dd, c.y + math.sin(phi) * dd
                    end
                    -- WALK THE CHORD, NOT THE ARC. Steering drives WASD in
                    -- straight lines (file header), so the destination is
                    -- already the chord's far end -- this only decides whether
                    -- the sideways answer is affordable at all.
                    local arcLen = dd * need
                    local chordLen = 2 * dd * math.sin(need * 0.5)
                    if arcLen <= CONE.ARC_CHORD_YD or chordLen <= CONE.ARC_CHORD_YD then
                        addCand(ex, ey)
                    else
                        -- Both too long: leave PERPENDICULAR to the axis
                        -- instead of following the arc round. Shorter, and it
                        -- still crosses the edge ray. (-sin f, cos f) is the
                        -- left-hand normal; s puts us on the near side.
                        local k = dd * math.sin(half) - dd * math.sin(at) + margin
                        if k < 0 then k = 0 end
                        k = k + AOE_FLEE_EXTRA
                        addCand(px + (-math.sin(f)) * s * k, py + math.cos(f) * s * k)
                    end
                else
                    -- RECT: there is no arc, the exit is perpendicular by
                    -- definition. Same smallest-sufficient shape -- the sideways
                    -- deficit plus one margin.
                    local halfw = c.halfw or 0
                    local side = math.abs(math.sin(theta)) * dd
                    local k = (halfw + margin) - side
                    if k < 0 then k = 0 end
                    k = k + AOE_FLEE_EXTRA
                    addCand(px + (-math.sin(f)) * s * k, py + math.cos(f) * s * k)
                end
                -- BACK-OUT THROUGH THE FAR END, and ONLY here. This is the
                -- forbidden radial move (theta stays constant), so it is
                -- permitted solely when there is almost no cone left in front of
                -- us -- we can be out of it in under CONE.BACKOUT_SLACK_YD
                -- yards. It is added ALONGSIDE the sidestep and scored against
                -- it by the same _dangerAt scorer, never as the primary.
                local along = (shape == "rect") and (math.cos(theta) * dd) or dd
                local left = (len + margin) - along
                if left > 0 and left < CONE.BACKOUT_SLACK_YD and d >= 0.1 then
                    local k = (left + AOE_FLEE_EXTRA) / d
                    addCand(px + dx * k, py + dy * k)
                end
            end
        else
            local edge = c.r + margin
            if d < edge then
                if d < 0.1 then
                    -- Dead centre: the outward vector is undefined. Any
                    -- direction is equally correct, so take one instead of
                    -- dividing by ~zero.
                    dx, dy, d = 1, 0, 1
                end
                local k = (edge + AOE_FLEE_EXTRA) / d
                addCand(c.x + dx * k, c.y + dy * k)
            end
        end
    end
    -- Compass fallback, far enough to clear the deepest thing we are in. Bounded
    -- both ways: under 5yd is not worth a move, over 20yd walks us out of the
    -- fight to dodge a Consecration.
    local step = depth + AOE_FLEE_EXTRA
    if step < 5 then step = 5 elseif step > 20 then step = 20 end
    for i = 1, #AOE_FLEE_DIRS do
        local d = AOE_FLEE_DIRS[i]
        nc = nc + 1
        local e = cand[nc]; if not e then e = {}; cand[nc] = e end
        e.x, e.y = px + d[1] * step, py + d[2] * step
    end

    -- === ENEMY PROXIMITY IS A SCORE TERM, NEVER A GATE ====================
    --
    -- Fleeing an AoE into the middle of the enemy team is a bad escape, and
    -- until now nothing here could see bodies -- only telegraphs. So candidates
    -- now carry an enemy count.
    --
    -- IT MUST NOT BE A REJECT. The header of this function documents the trap:
    -- _validateDest rejects by returning nil, and if every candidate is refused
    -- the character stands still IN the AoE, which is the worst outcome
    -- available. In a busy arena every point is near somebody, so a hard enemy
    -- gate would reproduce that exactly. Scoring keeps least-bad selection
    -- intact -- this loop still always yields a best candidate.
    --
    -- WEIGHTING, and the order is deliberate:
    --     danger depth  x100   -- dominates absolutely, unchanged
    --     enemies       x10    -- one enemy is worth about ten yards of walking
    --     distance      x1     -- breaks ties, unchanged
    -- So it will never trade standing in a Frozen Orb for a spot away from a
    -- rogue, but among equally safe spots it prefers the emptier one.
    local ENEMY_NEAR   = 8    -- yards; "in someone's face"
    local ENEMY_WEIGHT = 10   -- score cost per nearby enemy

    -- Snapshot the enemy positions ONCE. BotMove:EnemiesAround would be the
    -- natural call, but it iterates the engine's enemy list per invocation and
    -- this loop runs over every candidate every tick -- see the cost note at
    -- :1501, which is why _dangerAt itself had to be throttled. One pass, then
    -- cheap arithmetic per candidate.
    local foeX, foeY, nFoe = {}, {}, 0
    pcall(function()
        local LN = AA.Engine
        if LN and LN.enemies and type(LN.enemies.loop) == "function" then
            LN.enemies.loop(function(u)
                if nFoe >= 8 then return end
                local fx, fy = unitPos(u)
                if fx then
                    nFoe = nFoe + 1
                    foeX[nFoe], foeY[nFoe] = fx, fy
                end
            end)
        end
    end)

    for i = 1, nc do
        local e = cand[i]
        local dep = self:_dangerAt(e.x, e.y, pz)
        local dx, dy = e.x - px, e.y - py
        local contested = 0
        for j = 1, nFoe do
            local ex2, ey2 = foeX[j] - e.x, foeY[j] - e.y
            if (ex2 * ex2 + ey2 * ey2) ^ 0.5 <= ENEMY_NEAR then
                contested = contested + 1
            end
        end
        e.score = (dep or 0) * 100
                + contested * ENEMY_WEIGHT
                + (dx * dx + dy * dy) ^ 0.5
        e.used = false
    end

    for _ = 1, AOE_FLEE_TRIES do
        local best
        for i = 1, nc do
            local e = cand[i]
            if not e.used and (not best or e.score < best.score) then best = e end
        end
        if not best then break end
        best.used = true
        -- allowDanger = true: see the "everywhere is dangerous" note above. The
        -- mesh and ledge checks still apply, so this cannot run us off a drop.
        local vx, vy, vz = self:_validateDest(best.x, best.y, pz, true)
        if vx then
            AA.Log:Debug(LOG, "fleeing %s (r=%.1f): %.1fyd inside, running out",
                tostring(name), tonumber(radius) or 0, depth)
            return self:_moveFor("flee_aoe", vx, vy, vz)
        end
    end
    -- Nothing standable anywhere. Deliberately NOT falling back to an
    -- unvalidated goal: _validateDest only rejects at all inside a BAKED arena
    -- (6 of 18), and inside one the thing it is rejecting is a ledge -- running
    -- off a ledge to dodge a Consecration is a worse trade than eating it. The
    -- archetype brain takes the tick and its own destinations are danger-checked.
    return false
end

-- === BREAK LINE OF SIGHT ON AN INCOMING CAST =============================
--
-- Owner 2026-08-27: *"when we have the incoming cast draw on ourselves, can we
-- use that to try and break LOS with the person casting at us?"* -- and the rule
-- that shapes the whole thing: *"always ensure healing is the priority, then
-- c'ing the enemy healer then avoiding LOS from enemies whilst staying healable,
-- even if we only hide for a few seconds, team health is always prio"*.
--
-- *** THE MOVER ALREADY EXISTED AND NOTHING CALLED IT. *** BotMove:BreakLoS and
-- BotMove:FindCoverSpot are complete -- 5 radii x 12 angles, nearest-first,
-- requiring the spot both breaks the enemy's line AND is straight-line walkable,
-- committing to a spot instead of re-picking (the documented zig-zag fix). Their
-- ONLY caller was ToggleLosTest(), a manual `/run` dev toggle. Same story as
-- flee_aoe: built, reasoned about, never wired. This wires it.
--
-- LOS-BREAKING IS THE EXPENSIVE ANSWER, so it is the LAST one tried. A cast
-- aimed at us has cheaper answers and they are checked first:
--     our kick up      -> the rotation kicks it, no movement at all
--     teammate can kick-> hold, they take it
--     grounding up     -> the rotation reflects it
--     otherwise        -> hide
-- Moving costs position, and position is heals. Only spend it when nothing else
-- can answer the cast.
--
-- THE THREE GATES, in the order they are cheap to evaluate:
--
--  1. TEAM HEALTH. This is the owner's "team health is always prio", and it is a
--     GATE rather than a priority number because no ordering of these hooks can
--     express it -- see the note above break_los_cc in REASONS. Anyone below the
--     floor and we do not hide, full stop; we heal.
--  2. TIME. endTime - now must exceed the time to walk to cover. Arriving late
--     means eating the cast AND being out of position -- strictly worse than
--     standing still and taking it where we are.
--  3. HEAL COVERAGE. "whilst staying healable". A pillar that drops two
--     teammates out of range is a bad trade even when it dodges the cast.
--
-- COST DISCIPLINE. FindCoverSpot is up to 120 LoS traces (2 per candidate x 60).
-- That must never run per tick -- the same mistake the scream scan just had
-- fixed, on the same unthrottled 10Hz healer path. It runs only when a real
-- incoming cast has passed gates 1 and 2, and BreakLoS commits to its spot
-- afterwards rather than re-searching.
-- OUR OWN interrupt, keyed by class. Numeric because this is a HOST module and
-- AA.id lives on the engine table; every id verified present in
-- aa/core/data/id_spell.lua on 2026-08-26 and nothing here is invented.
--
-- Keyed by class rather than a flat list for the reason the resto bundle
-- documents: unit.cooldown(id) returns 0 for a spell the unit does NOT KNOW
-- exactly as it does for a ready one, so a flat list reports kicks nobody has.
-- Warlock is absent -- Spell Lock is a PET ability and the cooldown is not on us.
local OUR_KICKS = {
    WARRIOR      = { 6552 },            -- Pummel
    PALADIN      = { 96231 },           -- Rebuke
    HUNTER       = { 147362, 187707 },  -- Counter Shot, Muzzle
    ROGUE        = { 1766 },            -- Kick
    PRIEST       = { 15487 },           -- Silence
    DEATHKNIGHT  = { 47528 },           -- Mind Freeze
    SHAMAN       = { 57994 },           -- Wind Shear
    MAGE         = { 2139 },            -- Counterspell
    MONK         = { 116705 },          -- Spear Hand Strike
    DRUID        = { 106839, 78675 },   -- Skull Bash, Solar Beam
    DEMONHUNTER  = { 183752 },          -- Disrupt
    EVOKER       = { 351338 },          -- Quell
}

local LOS_BREAK_KEY   = "pvp.break_los_on_cast"
local LOS_TEAM_FLOOR  = 80    -- nobody below this % or we heal instead
local LOS_RUN_SPEED   = 7.0   -- yd/s, BASE_RUN; deliberately not optimistic
local LOS_TIME_MARGIN = 0.3   -- s of slack on the arrival estimate
-- Cover-search throttle. Shorter than the scream scan's 0.5s because a cast is a
-- closing window and half a second of a 1.5s cast is a third of it -- but never
-- unthrottled, because the search is 120 traces. See the note at the call site.
local LOS_SEARCH_TTL  = 0.25

-- The enemy casting something at US right now, plus how long is left, or nil.
-- Shape lifted from the priest bundle's own interrupt branch (castTarget guid vs
-- ours). Every read AND its comparison inside the pcall -- secret under taint.
function BotMove:_castAtUs()
    local LN = AA.Engine
    if not LN then return nil end
    local found, remains
    pcall(function()
        local me = LN.player and LN.player.guid
        if not me then return end
        found = LN.enemies and LN.enemies.find(function(u)
            if not (u.casting or u.channel) then return end
            local t = u.castTarget
            if not (t and t.guid and t.guid == me) then return end
            return true
        end)
        -- Laundered once here, so every caller compares a plain number (a
        -- secret castRemains under taint would throw at the comparison).
        if found then
            -- UnwrapNum first; tonumber when it gives nil, so a value the old
            -- tonumber() read (a numeric string) still reads the same.
            local v = found.castRemains
            if AA.UnwrapNum then remains = AA.UnwrapNum(v) end
            if type(remains) ~= "number" then
                local ok, n = pcall(tonumber, v)
                remains = (ok and type(n) == "number") and n or nil
            end
        end
    end)
    if not found then return nil end
    return found, remains
end

-- The max range of the spell `caster` is casting, or nil when it cannot be
-- read. C_Spell.GetSpellInfo(id).maxRange, laundered (the id and the range
-- can both be secret under taint). The engine names the field castID; castId
-- is read too. Nil, or a non-positive range (melee / self), is "unknown" and
-- the caller falls back to the LoS test alone -- never "out of range".
function BotMove:_castRangeOf(caster)
    local r
    pcall(function()
        local C = _G.C_Spell
        if not (C and C.GetSpellInfo) then return end
        local id = caster.castID or caster.castId or caster.channelID
        id = AA.UnwrapNum and AA.UnwrapNum(id) or tonumber(id)
        if not id then return end
        local info = C.GetSpellInfo(id)
        local mr = info and info.maxRange
        mr = AA.UnwrapNum and AA.UnwrapNum(mr) or tonumber(mr)
        if type(mr) == "number" and mr > 0 then r = mr end
    end)
    return r
end

-- === SHARED MOVEMENT CONSTS, HOISTED ABOVE THEIR FIRST USER ===============
--
-- *** FORWARD-REFERENCE BUG FIX, 2026-08-27. *** Reported live:
-- "botmove lua 1966 attempt to compare a nil with number". _backOffSpot (below)
-- and _keepsTeamHealable and _logGeometry all read HEAL_RANGE and
-- FRIENDLY_TOKENS -- but those `local`s were declared ~1200 lines further down,
-- with the healer-brain block. In Lua a local is only in scope AFTER its
-- declaration line, so up here the names resolved to GLOBALS (nil), and
-- `dist > HEAL_RANGE` threw the moment the back-off path first ran.
--
-- These are plain config literals with no dependency, so the fix is simply to
-- declare them before the earliest function that uses them. The healer brain
-- further down still sees them (a local is in scope for everything after its
-- declaration), so nothing below needs to change. Same class of bug the file
-- already documents for playerArchetype/playerCasting.
local HEAL_RANGE = 27                                   -- yards; owner wants 25-29 (was 30/40)
local FRIENDLY_TOKENS = { "party1", "party2", "party3", "party4" }
local ENEMY_TOKENS = { "arena1", "arena2", "arena3", "arena4", "arena5" }

-- === BACK OFF OUT OF THEIR REACH WHILE STAYING IN OURS ===================
--
-- Owner 2026-08-27: *"the second part to this is distance... if we can move out
-- of range but still heal? its a win win! this is why i say we run in, scream,
-- THEN run away!"*
--
-- And they are right that it beats hiding. Ducking behind a pillar stops their
-- cast, but it also stops US seeing our team -- LoS cuts both ways, and a healer
-- behind a rock is a healer not healing. Backing out of range costs nothing on
-- our side: their cast fails, ours still land, and we keep eyes on the fight.
-- So this is tried FIRST and BreakLoS is the fallback for when the geometry does
-- not allow it.
--
-- WHEN THE GEOMETRY DOES NOT ALLOW IT, which is often and worth stating plainly:
-- HEAL_RANGE is 27 and a caster training our team is standing ON our team, so
-- "outside their 30-40yd range" and "within 27yd of our team" have no overlap.
-- The window opens when the caster is chasing US rather than the team -- which is
-- exactly the post-scream situation the owner describes. That is the case this
-- exists for.
--
-- IT ALSO IMPROVES EVEN WHEN IT CANNOT WIN OUTRIGHT. By default the spot chosen
-- is the one that MAXIMISES distance from the caster subject to keeping heal
-- coverage, so when it cannot get us fully out of reach it still gets us as far
-- as healing allows. A partial retreat is strictly better than standing still.
-- (That default is now opt-out -- see opts.nearest below, which a caller whose
-- trigger is a FLOOR rather than a one-shot must use instead.)
--
-- COST. The naive version -- LoS-check heal coverage for all 60 candidates -- is
-- ~360 traces and would freeze the client. So: filter geometrically first (pure
-- distance math, no traces), sort by distance from the caster, and only verify
-- the best few. Same shape as every other search in this file.
local BACKOFF_RADII    = { 6, 10, 14, 18, 22 }
local BACKOFF_ANGLES   = 12
local BACKOFF_VERIFY   = 3     -- how many of the best candidates get LoS-verified

-- *** THE THROTTLE LIVES IN HERE, NOT IN THE CALLERS. ***
--
-- This is the THIRD time tonight the same bug has been written: an expensive
-- search dropped onto the unthrottled 10Hz healer path. First the scream scan,
-- then the cover search, now this. Two of those were caught by review and one by
-- re-reading my own diff. Patching call sites plainly is not working, so the cost
-- control moves into the function that owns the cost -- a new caller cannot
-- forget what it never has to remember.
--
-- The bill without it: up to 3 x _keepsTeamHealable, each 2 traces per teammate,
-- so ~18 traces plus 3 _validateDest per call. On the healer path that is ~180
-- traces a second for as long as Scream is on cooldown with the target inside
-- 20yd -- which, after a scream, is most of the time.
--
-- THE CACHE MATTERS AS MUCH AS THE THROTTLE. Returning nil during the window
-- would make the caller return false, hand the tick to the archetype brain, and
-- have it issue a DIFFERENT goal -- so the retreat and the home position would
-- fight each other every other tick. Returning the LAST ANSWER keeps the retreat
-- pointed at one place, which is the same "commit, do not recompute" rule
-- FindCoverSpot already documents.
local BACKOFF_TTL = 0.3

-- `slot` NAMES THE CACHE FIELD, and it exists because there are now TWO callers.
--
-- The cache above is keyed `c.from == caster`, which is right for one caller and
-- quietly pathological for two: _screamApproach's retreat and
-- _retreatFromMelee's can be live in the same tick pointed at DIFFERENT units, so
-- each call would find the other's entry, miss, and run a full search -- turning
-- one throttled search per 0.3s into two per TICK, which is the exact cost this
-- throttle was written to prevent. A second named slot gives each caller its own
-- independent TTL and makes the collision structurally impossible.
-- _screamApproach's retreat keeps the ORIGINAL (default) field name, so the three
-- callers hold three separate slots.
--
-- `opts` IS ALL OPT-IN. With no opts this behaves exactly as it did before either
-- parameter existed. Note that NO caller in this file takes that path any more --
-- see the sort note below.
--
--   opts.cover    -- prefer a spot the caster CANNOT SEE over a further one.
--                    MD/retail/04-pvp/pvp-engineering.md [PVP-12.1] measured that line
--                    of sight, not distance, is what decided a lost round --
--                    foesSeeMe was 3/3 for 89% of it, INCLUDING at 40yd. "Far
--                    away" was not safe; "not visible" was.
--   opts.minClear -- reject any candidate that does not put at least this much
--                    distance between us and the caster. Turns the search from
--                    "get further" into "clear a specific floor", which is the
--                    only form a FLOOR-driven caller may ask for.
--   opts.nearest  -- verify the SMALLEST steps first instead of the largest.
--   opts.breakLosFrom -- the CC dodge (healer band path, _breakLoSBand). A spot
--                    counts ONLY if Lidar says this unit CANNOT see it, or it
--                    is beyond the range of the spell the unit is casting
--                    (_castRangeOf; unknown = the LoS test alone). No
--                    "further but still visible" fallback: that was the 6-yd
--                    shuffle the Polymorph landed through (spec 2026-10-26).
--                    _keepsTeamHealable is skipped -- LoS to allies may drop
--                    during a break_los_cc move, range may not (opts.allyR).
--   opts.allyR    -- the ally range filter, in 3D, instead of HEAL_RANGE in 2D
--                    (the band's profile.healRange - ALLY_MARGIN_YD).
--
-- *** WHY `nearest` EXISTS, AND IT IS THE ANTI-GRADIENT CONTROL. *** The default
-- sort is furthest-from-the-caster-first, and it is WRONG for every caller here.
-- It was defended for _screamApproach's retreat as "a one-shot disengage bounded
-- by Scream's cooldown"; that defence was WRONG TWICE (code review 2026-09-05) --
-- the bound is the ~30s cooldown, not the fear, and a retreat re-evaluated every
-- tick for 30s is not one-shot. That caller now passes `nearest` + `minClear`
-- like the others, and the default path is kept only so the parameter stays
-- opt-in. "Always take the biggest available
-- retreat" is a distance MAXIMISER, and a distance maximiser evaluated repeatedly
-- is the 2026-08-11 gradient the doctrine block above MELEE_FLOOR records as
-- deleted -- it would walk the healer to the 22yd ring for a threat that only
-- needed 3 more yards of clearance, and pay for it in heal uptime. With
-- `minClear` + `nearest` the answer is instead "the SMALLEST step that satisfies
-- the floor", which has a fixed stopping point by construction: once the floor is
-- satisfied the caller stops asking.
function BotMove:_backOffSpot(caster, slot, opts)
    opts = opts or {}
    local Lidar = AA.Lidar
    if not (Lidar and Lidar.LosBlocked) then return nil end
    local px, py, pz = playerPos()
    if not px then return nil end
    -- ez IS READ AND DEFAULTED. [PVP-12.3]: the heal-from-cover crash was
    -- precisely this -- a foes table built {x,y} only, a nil z handed to
    -- Lidar:LosBlocked, and `arithmetic on local 'ez'` EVERY tick until the
    -- config gate killed it live. opts.cover below traces from a candidate to
    -- this unit, so the same nil would be the same crash.
    local ex, ey, ez = unitPos(caster)
    if not ex then return nil end
    ez = ez or pz

    slot = slot or "_backoffCache"
    local tnow = now()
    local c = self[slot]
    if c and (tnow - c.at) < BACKOFF_TTL and c.from == caster then
        if not c.x then return nil end
        return c.x, c.y, c.z, c.d
    end
    -- Stamp BEFORE the search, so a search that finds nothing is also rate
    -- limited. "There was no spot a moment ago" is an expensive thing to re-prove
    -- ten times a second, and it is the common case in a corner.
    self[slot] = { at = tnow, from = caster }

    -- Where the team is, so a candidate can be range-filtered without traces.
    local mates = {}
    do
        local LN = AA.Engine
        pcall(function()
            LN.fgroup.loop(function(u)
                local ux, uy, uz = u.position()
                if type(ux) == "number" then mates[#mates + 1] = { x = ux, y = uy, z = uz } end
            end)
        end)
    end
    if #mates == 0 then return nil end

    local hereD = ((px - ex) ^ 2 + (py - ey) ^ 2) ^ 0.5
    local cands, nc = {}, 0
    for _, r in ipairs(BACKOFF_RADII) do
        for i = 0, BACKOFF_ANGLES - 1 do
            local a = (i / BACKOFF_ANGLES) * (math.pi * 2)
            local cx, cy = px + math.cos(a) * r, py + math.sin(a) * r
            local d = ((cx - ex) ^ 2 + (cy - ey) ^ 2) ^ 0.5
            -- Must be FURTHER from the caster than we already are, or it is not
            -- a retreat. Cheap reject, and it kills roughly half the ring.
            -- opts.minClear ADDS a hard floor on top: a floor-driven caller wants
            -- a spot that actually solves the floor, and "further than now" alone
            -- would accept 5.1yd when the floor is 8. Nil for the default caller,
            -- so its filter is unchanged.
            if d > hereD and (not opts.minClear or d >= opts.minClear) then
                -- Must keep every teammate inside heal range. Pure distance here;
                -- the LoS half is verified later on the survivors only.
                local ok = true
                for j = 1, #mates do
                    local mx, my = mates[j].x - cx, mates[j].y - cy
                    if opts.allyR then
                        local mz = (mates[j].z or pz) - pz
                        if (mx * mx + my * my + mz * mz) ^ 0.5 > opts.allyR then ok = false break end
                    elseif (mx * mx + my * my) ^ 0.5 > HEAL_RANGE then ok = false break end
                end
                if ok then
                    nc = nc + 1
                    -- `step` = how far WE have to walk (the ring radius), as
                    -- distinct from `d` = how far the spot is from the caster.
                    -- opts.nearest sorts on the first; the default sorts on the
                    -- second. Conflating them is what makes a retreat look like a
                    -- gradient, so they are stored separately.
                    cands[nc] = { x = cx, y = cy, z = pz, d = d, step = r }
                end
            end
        end
    end
    if nc == 0 then return nil end

    if opts.nearest then
        -- SMALLEST WALK FIRST. Every survivor already clears opts.minClear, so
        -- they are all correct answers and the cheapest one is the best one --
        -- yards walked are heal uptime not spent. Tie-break by distance from the
        -- caster so that among equally cheap steps we still take the safer one.
        table.sort(cands, function(p, q)
            if p.step ~= q.step then return p.step < q.step end
            return p.d > q.d
        end)
    else
        table.sort(cands, function(p, q) return p.d > q.d end)   -- furthest from them first
    end

    -- Cache the WIN so the next BACKOFF_TTL of ticks steer at this same point
    -- instead of re-deriving it. See the header.
    local function keep(vx, vy, vz, d)
        local cc = self[slot]
        if cc then cc.x, cc.y, cc.z, cc.d = vx, vy, vz, d end
        return vx, vy, vz, d
    end

    local checked = 0
    local fallbackX, fallbackY, fallbackZ, fallbackD
    -- The dodge's range escape: beyond this from the caster its spell cannot
    -- reach us, seen or not. Read once, not per candidate.
    local breakFrom = opts.breakLosFrom
    local castRange = breakFrom and self:_castRangeOf(breakFrom)
    for i = 1, nc do
        local cand = cands[i]
        if checked >= BACKOFF_VERIFY then break end
        checked = checked + 1
        if breakFrom then
            -- ONE trace per verified candidate, same cap and TTL as opts.cover.
            local vx, vy, vz = self:_validateDest(cand.x, cand.y, cand.z)
            if vx then
                local gx, gy, gz = vx - ex, vy - ey, vz - ez
                if castRange and (gx * gx + gy * gy + gz * gz) ^ 0.5 > castRange then
                    return keep(vx, vy, vz, cand.d)   -- out of its reach
                end
                -- == true: a nil trace is a question, not a hiding place.
                if Lidar:LosBlocked(vx, vy, vz, ex, ey, ez) == true then
                    return keep(vx, vy, vz, cand.d)   -- out of its sight
                end
            end
        elseif self:_keepsTeamHealable(cand.x, cand.y, cand.z) then
            local vx, vy, vz = self:_validateDest(cand.x, cand.y, cand.z)
            if vx then
                -- FAST PATH UNCHANGED: without opts.cover the first valid
                -- candidate wins, exactly as it did before opts existed.
                if not opts.cover then return keep(vx, vy, vz, cand.d) end
                -- ONE trace per verified candidate, capped at BACKOFF_VERIFY (3)
                -- and behind the same 0.3s TTL as the search itself -- ~10/sec
                -- worst case, against the ~180/sec the header above was written
                -- to prevent. It is NOT in the _teamHoldPoint sweep and adds
                -- nothing to that 6ms budget.
                if Lidar:LosBlocked(vx, vy, vz, ex, ey, ez) then
                    return keep(vx, vy, vz, cand.d)   -- out of reach AND out of sight
                end
                -- The first valid candidate is already the best one under whichever
                -- sort is in force, and every candidate here has passed the same
                -- hard constraints -- so this is a legal answer, not a compromise.
                -- Hold it in case nothing in the verified set breaks LoS.
                if not fallbackX then
                    fallbackX, fallbackY, fallbackZ, fallbackD = vx, vy, vz, cand.d
                end
            end
        end
    end
    if fallbackX then return keep(fallbackX, fallbackY, fallbackZ, fallbackD) end
    -- Cache the MISS too -- the stamp is already set, and leaving .x nil is what
    -- the read path tests. A corner with no retreat available stays a corner.
    return nil
end

function BotMove:_breakLoSFromCast()
    -- THE HEALER BAND PATH (retail arena healers, spec 2026-10-26) dodges by
    -- _breakLoSBand's rules -- lethal ally instead of the 80% floor, a spot
    -- that really breaks LoS, our own cast time counted -- and publishes
    -- AA.HealerCC for the rotation's Fade timing, before any gate, so Fade
    -- keeps its timing even with LoS-breaking switched off. Off the band
    -- path everything below runs exactly as before.
    --
    -- CC CASTS ONLY on the band path (_ccCastAtUs): _castAtUs matches ANY
    -- cast at us, and a Frostbolt chain would duck the healer behind a pillar
    -- every LOS_SEARCH_TTL. The old path still uses _castAtUs, unchanged.
    local band = self:_bandActive()
    local bandCaster, bandRemains, bandFrom
    if band then
        local state
        bandCaster, bandRemains, bandFrom, state = self:_ccCastAtUs()
        self:_publishHealerCC(bandCaster, bandRemains, bandFrom, state)
    else
        self:_clearHealerCC()
    end
    if not (AA.Config and AA.Config:Get(LOS_BREAK_KEY, true)) then return false end
    local LN = AA.Engine
    if not LN then return false end
    local pvp = false
    pcall(function() pvp = LN.pvp and true or false end)
    if not pvp then return false end
    if band then return self:_breakLoSBand(bandCaster, bandRemains, bandFrom) end

    -- GATE 1 -- TEAM HEALTH. The owner's rule, first because it is one loop and
    -- it is the one that must never be bypassed.
    local floor = tonumber(AA.Config:Get("pvp.break_los_team_floor", LOS_TEAM_FLOOR)) or LOS_TEAM_FLOOR
    local lowest = 100
    pcall(function()
        LN.fgroup.loop(function(u)
            local h = u.hpa
            if type(h) == "number" and h < lowest then lowest = h end
        end)
    end)
    if lowest < floor then return false end

    local caster, remains = self:_castAtUs()
    if not caster then return false end
    if type(remains) ~= "number" then return false end

    -- CHEAPER ANSWERS FIRST. If the cast is interruptible and our own kick is
    -- ready, the rotation takes it this tick and moving would be pure waste.
    local kickable = false
    pcall(function()
        kickable = (caster.castInterruptible and not caster.immuneInterrupt) and true or false
    end)
    if kickable and self:_ownKickReady() then return false end

    -- GATE 2 -- TIME. Estimate against the cover we would pick, not a guess.
    --
    -- THROTTLED, and this is not optional. FindCoverSpot is up to 120 LoS traces
    -- (2 per candidate x 60 candidates) and everything above this line is cheap,
    -- so without a throttle it would run on EVERY tick that a cast is aimed at us
    -- with our kick down -- which during a real cast is most of them, on the
    -- unthrottled 10Hz healer path. That is precisely the mistake the scream scan
    -- had, in the same file, fixed an hour ago.
    --
    -- A failed search is cached too: if there was no cover a moment ago there is
    -- almost certainly none now, and re-proving it 10 times a second is the
    -- expensive way to learn nothing.
    local tnow = now()
    if (tnow - (self._losSearchAt or 0)) < LOS_SEARCH_TTL then return false end
    self._losSearchAt = tnow

    -- DISTANCE BEFORE COVER -- owner 2026-08-27, "if we can move out of range but
    -- still heal? its a win win". Backing off keeps us seeing our team; a pillar
    -- does not, and LoS cuts both ways. So try the retreat first and only hide if
    -- the geometry refuses it. See the block above _backOffSpot.
    -- OWN CACHE SLOT. This and _screamApproach's retreat both call _backOffSpot
    -- with DIFFERENT units -- the enemy casting at us versus the fear sticky --
    -- and the shared cache is keyed `from == caster`, so each was invalidating the
    -- other's entry and forcing a full re-search. Only the ORDERING hid it (the
    -- scream retreat runs first and short-circuits this when it wins), so it
    -- surfaced exactly when the scream retreat had found nothing -- the case where
    -- the cached MISS is the expensive thing to keep re-proving. Behaviour is
    -- unchanged; this only stops the two throttles cancelling each other out.
    local bx, by, bz, bdist = self:_backOffSpot(caster, "_losBackoffCache")
    if bx then
        AA.Log:Debug(LOG, "backing off from %s to %.1fyd (still healing)",
            tostring(caster.name), bdist or -1)
        return self:_moveFor("break_los_cc", bx, by, bz)
    end

    local ex, ey, ez = unitPos(caster)
    if not ex then return false end
    local cx, cy, cz = self:FindCoverSpot(ex, ey, ez)
    if not cx then return false end
    local px, py = playerPos()
    if not px then return false end
    local dx, dy = cx - px, cy - py
    local travel = ((dx * dx + dy * dy) ^ 0.5) / LOS_RUN_SPEED
    if travel + LOS_TIME_MARGIN > remains then return false end

    -- GATE 3 -- STAY HEALABLE. "whilst staying healable" -- a spot that costs
    -- coverage is refused even though it would dodge the cast.
    if not self:_keepsTeamHealable(cx, cy, cz) then return false end

    local vx, vy, vz = self:_validateDest(cx, cy, cz)
    if not vx then return false end
    AA.Log:Debug(LOG, "breaking LoS on %s (%.1fs left, %.1fyd to cover)",
        tostring(caster.name), remains, (dx * dx + dy * dy) ^ 0.5)
    return self:_moveFor("break_los_cc", vx, vy, vz)
end

-- Is our own interrupt off cooldown? Cheap class-keyed read, same map the
-- resto bundle's trust-kicks uses -- asking only the interrupts that belong to
-- OUR class, because unit.cooldown reads 0 for a spell we do not know.
function BotMove:_ownKickReady()
    local LN = AA.Engine
    if not LN then return false end
    local list = OUR_KICKS[playerClassToken() or ""]
    if not list then return false end
    local ready = false
    pcall(function()
        for i = 1, #list do
            local cd = LN.player.cooldown and LN.player.cooldown(list[i])
            if type(cd) == "number" and cd <= (LN.gcd or 1.5) then ready = true return end
        end
    end)
    return ready
end

-- Would standing at (x,y,z) still cover as many of the team as we cover now?
-- Reuses the same rule the healer brain and pvp.healer_enemy_los already follow:
-- a spot that heals FEWER than where we stand is never chosen.
function BotMove:_keepsTeamHealable(x, y, z)
    if playerArchetype() ~= "HEALER" then return true end
    local Lidar = AA.Lidar
    local LN = AA.Engine
    if not (Lidar and Lidar.LosBlocked and LN) then return true end
    local px, py, pz = playerPos()
    if not px then return true end
    local hereN, thereN = 0, 0
    pcall(function()
        LN.fgroup.loop(function(u)
            local ux, uy, uz = u.position()
            if type(ux) ~= "number" then return end
            local a1, b1 = ux - px, uy - py
            if (a1 * a1 + b1 * b1) ^ 0.5 <= HEAL_RANGE
                and not Lidar:LosBlocked(px, py, pz, ux, uy, uz) then hereN = hereN + 1 end
            local a2, b2 = ux - x, uy - y
            if (a2 * a2 + b2 * b2) ^ 0.5 <= HEAL_RANGE
                and not Lidar:LosBlocked(x, y, z, ux, uy, uz) then thereN = thereN + 1 end
        end)
    end)
    return thereN >= hereN
end

-- === PSYCHIC SCREAM SETUP: WALK TO THE FEAR THE DRAW ALREADY PICKED ======
--
-- Move into range of the enemy healer for Psychic Scream.
--
-- The draw is real and it is ours -- the bottom of
-- aa/rotations/advanced/priest/{holy,discipline}/priest__spells_cc_psychic-scream.lua.
-- It scans **20 yards** for a screamable enemy, puts a fear icon on the ones
-- worth screaming, and when one is inside 20yd draws a 5.5yd filled circle on
-- the player. Psychic Scream is **8 yards** -- every cast callback in that file
-- gates on `distLiteral > 8`. So the draw marks a target the rotation cannot
-- reach and rings you with the radius you would need. It is a prompt to walk in,
-- and the rotation fires the instant you arrive (`pvp_enemy_healer` et al).
--
-- WHY THE PREDICATE IS COPIED RATHER THAN CALLED. The established route for
-- this is ASSIST_SIGNALS: the rotation exposes a `*DrawTarget` function on `ns`
-- and we read it (that is how the Outlaw sap opener works). Nothing exposes the
-- fear predicate today, and the scream file ships in EIGHT priest bundles --
-- holy and discipline roots plus their aa-pvp/aa-mplus/aa-raid splits. Editing
-- all eight to add one accessor is eight chances to drift; copying the predicate
-- once here covers every priest bundle, present and future, and leaves the
-- vendored code byte-faithful. If a ninth bundle ever changes the predicate this
-- goes stale -- that is the accepted cost, and it is why the source is named
-- above rather than left for the next reader to find.
--
-- ONE DELIBERATE DEVIATION, and it is a bug fix. The draw's third branch reads
--     if not unit.losOf(AA.enemyHealer) and AA.arena then J = true end
-- with no existence check. When there is NO enemy healer -- a healerless 2s, or
-- theirs is dead -- `losOf(<nonexistent>)` is falsey, `not` makes it true, and
-- EVERY enemy becomes "worth screaming". Harmless for a draw (a few extra icons);
-- as a movement trigger it would march the priest at whoever happened to be
-- nearest for the rest of the match. Gated on enemyHealer.exists here.
local SCREAM_ID   = 8122   -- Psychic Scream
local SCREAM_SCAN = 20     -- yards -- the DRAW's scan radius, not the cast range
local SCREAM_STOP = 6      -- yards we stop at. NOT 8 (the cast range): arriving
                           -- exactly at max range means any drift by the target
                           -- puts us back out. The draw's own ring is 5.5.
local SCREAM_KEY  = "pvp.move_psychic_scream"
-- Retreat only while the screamed target is still this close. Past it the
-- ordinary home position already has us where we should be, and a second mover
-- fighting the doctrine over the same character is how oscillation starts.
local SCREAM_RETREAT_FROM = 20

-- Held pick, for exactly the reason _assistTarget holds one -- owner 2026-08-18,
-- "it flicks between all enemies really quickly". With several enemies matching,
-- a from-scratch scan every tick picks a different winner every tick and the bot
-- fans across all of them instead of walking to one. Cleared on any full stop.
local stickyScream

function BotMove:_clearScreamSticky() stickyScream = nil end

-- The draw's predicate, verbatim apart from the existence gate noted above.
-- Every read AND its comparison happen inside the pcall: engine unit fields are
-- SECRET under taint, and reading one out to test it later is the mistake this
-- class of bug keeps making (same rule as selfCCd/_assistTarget).
-- *** A HEALER CHASES THE ENEMY HEALER AND NOTHING ELSE. ***
--
-- Owner 2026-08-27, watching it play: *"it seems the bot is chasing the draws a
-- little too much ... as a healer we should only chase draws on the enemy healer
-- rather than the enemy dps ... as a dps, then sure we can chase all draws. but
-- again, as a healer our main focus is healing, nothing else."*
--
-- The predicate below is copied from the rotation's own fear draw, and the draw
-- is written for EVERY priest spec. Two of its three branches mark an enemy DPS
-- -- one with cooldowns up on a teammate, one cut off from their healer -- and
-- both are correct targets for a Shadow priest and wrong for a Holy one. Walking
-- a healer at an enemy DPS trades heal uptime for a fear on somebody who was not
-- the problem.
--
-- So the archetype decides how much of the draw we act on. This is NOT a
-- narrowing of the draw itself (the icons still appear on all three, and a human
-- reading them is right to) -- it is a narrowing of what MOVEMENT will spend
-- position on.
--
-- WHY unit.healer STAYS FOR A HEALER: their healer is the one target where a fear
-- converts directly into our own job. Every second their healer cannot heal is a
-- second our damage sticks, and it is the setup for the chain the owner wants --
-- see the note above _screamTarget on keeping tabs on their CC state.
local function screamWorthIt(u)
    local healerMe = (playerArchetype() == "HEALER")
    local want = false
    pcall(function()
        if u.hasAttackers({ bcc = true }) then return end
        if u.healer then want = true return end
        -- Everything past here marks an enemy DPS. A healer stops at the line.
        if healerMe then return end
        local t = u.target
        if t and t.friend and (u.cooldowns()).total > 0 then want = true return end
        local LN = AA.Engine
        local eh = LN and LN.enemyHealer
        if LN and LN.arena and eh and eh.exists and not u.losOf(eh) then want = true end
    end)
    return want
end

-- The nearest enemy the fear draw is currently marking, or nil.
-- Throttle for the SCAN, not the held pick. Deliberately the same 0.5s as
-- LOS_CHECK_EVERY next door, and for the same reason.
--
-- screamWorthIt calls u.losOf(enemyHealer) -- a LINE OF SIGHT TRACE -- per
-- candidate enemy, and the healer path is UNTHROTTLED at 10Hz (see `cheap` in
-- _tick). So with Psychic Scream off cooldown, which is most of a match, this ran
-- a full ring scan plus a trace per enemy ten times a second. MaintainHealPosition's
-- own comments record that unthrottled per-tick LoS traces on this exact path are
-- what froze the client, which is why the LoS-to-team check beside it is throttled
-- to 0.5s. This had no throttle at all -- code review 2026-08-27.
--
-- The sticky short-circuits only AFTER a pick is held, and a healer park/unpark
-- clears it, so the sticky alone was not the answer. A fear target appearing up
-- to half a second late costs nothing; a frozen client costs the match.
local SCREAM_SCAN_TTL = 0.5

function BotMove:_screamTarget()
    local LN = AA.Engine
    if not LN then return nil end

    -- Held pick first. Re-scanning and THEN comparing would still let another
    -- unit steal the approach mid-walk, which is the flicker itself.
    if stickyScream then
        local good = false
        pcall(function()
            good = (stickyScream.exists and not stickyScream.dead) and true or false
        end)
        if good and screamWorthIt(stickyScream) then return stickyScream end
        stickyScream = nil
    end

    -- THROTTLE THE SCAN. Placed AFTER the sticky on purpose: a held pick must
    -- still be re-validated every tick (that is what makes the approach
    -- self-cancelling the moment the target stops being worth screaming), and
    -- that costs one unit's worth of reads, not a ring scan plus a trace per
    -- enemy. Only the expensive rebuild is rate-limited.
    local tnow = now()
    if (tnow - (self._screamScanAt or 0)) < SCREAM_SCAN_TTL then
        return nil
    end
    self._screamScanAt = tnow

    local best, bestDist
    local ok = pcall(function()
        local n, _, found = LN.enemies.around(LN.player, SCREAM_SCAN, function(u)
            return u.screamable({ timeAhead = LN.gcd })
        end)
        if n == 0 or not found then return end
        found.loop(function(u)
            -- The draw's own first filter: in PvP, players only.
            if LN.pvp and not u.player then return end
            if not screamWorthIt(u) then return end
            local d
            pcall(function() d = u.dist end)
            if type(d) == "number" and (not bestDist or d < bestDist) then
                best, bestDist = u, d
            end
        end)
    end)
    if not ok then return nil end
    stickyScream = best
    return best
end

-- Is any enemy OTHER than `target` within SCREAM_CROWD_YD of it (2D)?
--
-- 10 yd is the plan's value (2026-10-26 healer positioning, Task 2): a little
-- over Scream's own 8 yd radius, so "their DPS is standing on their healer"
-- reads as crowded and "their DPS is across the pillar" does not. Arriving
-- SCREAM_STOP (6) short of a target with a DPS beside it puts that DPS in our
-- face, which is the walk into the enemy team this exists to stop.
--
-- Same sweep shape as _meleeOnMe: capped at ENEMIES_SCAN_CAP, a pcall PER UNIT
-- so one secret read costs one unit and never the sweep, no LoS traces. The
-- target is excluded by POINTER (enemies.loop hands out fresh tables, so the
-- object never compares equal); a unit whose pointer cannot be read is taken as
-- the target only when it stands within 0.5 yd of the target's own position.
--
-- FAIL CLOSED. No readable enemy list answers "crowded": the walk-in is the
-- optional half of this function, so an unknown crowd costs a fear, never a
-- healer standing in their team (a nil is a question -- and here the safe
-- answer to it is "do not walk").
local SCREAM_CROWD_YD = 10

-- THE HEALER PATH: retail, in an arena, archetype HEALER. The healer-positioning
-- work (spec 2026-10-26) changes behaviour ONLY here; off it -- Shadow, any
-- non-arena or classic_beta priest -- every path runs exactly as before. A
-- flavour that cannot be read is "not retail", so an unknown answers with the
-- legacy behaviour rather than the new one.
local function healerBandPath()
    local fl
    pcall(function() fl = AA.Flavour and AA.Flavour:Get() end)
    if fl ~= "retail" then return false end
    if not inArenaInstance() then return false end
    return playerArchetype() == "HEALER"
end

function BotMove:_screamCrowded(target, tx, ty)
    local LN = AA.Engine
    if type(LN) ~= "table" or type(LN.enemies) ~= "table"
        or type(LN.enemies.loop) ~= "function" then return true end
    local tptr
    pcall(function() tptr = target.pointer end)
    local crowded, seen = false, 0
    local ok = pcall(function()
        LN.enemies.loop(function(u)
            if crowded or seen >= ENEMIES_SCAN_CAP then return end
            seen = seen + 1
            pcall(function()
                if u.dead then return end
                local ex, ey = unitPos(u)
                if not ex then return end
                local dx, dy = ex - tx, ey - ty
                local d = (dx * dx + dy * dy) ^ 0.5
                local ptr = u.pointer
                if ptr and tptr then
                    if ptr == tptr then return end
                elseif d < 0.5 then
                    return
                end
                if d <= SCREAM_CROWD_YD then crowded = true end
            end)
        end)
    end)
    if not ok then return true end
    return crowded
end

-- Steer to scream range on that target. Returns true if it took the wheel.
--
-- SELF-CANCELLING BY CONSTRUCTION, like the sap opener: once we are inside
-- SCREAM_STOP the rotation's own callbacks are castable, so this returns false
-- and the ordinary archetype brain takes the tick back. There is no state to
-- unwind and no "arrived" flag to get stuck on.
function BotMove:_screamApproach()
    if not (AA.Config and AA.Config:Get(SCREAM_KEY, true)) then return false end
    if playerClassToken() ~= "PRIEST" then return false end
    local LN = AA.Engine
    if not LN then return false end

    -- All PvP content (owner's call, 2026-08-26), not arena-only. The draw's
    -- third branch self-gates on AA.arena, so in a BG or the world only the
    -- healer and cooldowns branches can fire -- that falls out of the predicate
    -- rather than needing a rule here.
    local pvp = false
    pcall(function() pvp = LN.pvp and true or false end)
    if not pvp then return false end

    -- === IS PSYCHIC SCREAM ACTUALLY OFF COOLDOWN? =========================
    --
    -- *** THIS READ IS WHY THE BOT CHASED THE ENEMY HEALER. *** Owner, twice,
    -- most recently 2026-09-05: *"after we scream on the enemy healer, we are
    -- still chasing the healer for some reason lol?"*
    --
    -- It used to read
    --     ((LN.player.cooldowns(SCREAM_ID)).total or 0) <= (LN.gcd or 1.5)
    -- and `unit.cooldowns()` IS NOT A SPELL-COOLDOWN QUERY. It is the engine's
    -- "which MAJOR cooldowns has this unit popped" tracker
    -- (aa/ported/objects/cooldowns.lua:41): `.total` is a COUNT of active
    -- cooldown buffs/debuffs/recent casts, never seconds remaining. Two further
    -- reasons the spell id did nothing at all:
    --   * `checkSpellIds` filters ONLY the third (recently-cast) section of that
    --     function -- the buff and debuff totals it starts from ignore it;
    --   * Psychic Scream is not in the cooldowns list in the first place. The
    --     whole PRIEST set is aa/ported/interface/gui/tabs/lists_general.lua
    --     :84-94 (Power Infusion, Voidform, Apotheosis, ...); 8122 is absent.
    --
    -- So `.total` was 0 whenever the priest had no major cooldown up, 0 <= gcd
    -- is TRUE, and `ready` therefore read TRUE ALL MATCH -- on cooldown or not.
    -- Two consequences, and together they are the reported bug:
    --   * the "run in, scream, THEN run away" retreat below is guarded by
    --     `if not ready`, so IT HAS NEVER ONCE EXECUTED -- dead code since it
    --     shipped in 2.187.71;
    --   * the approach kept firing every tick forever. _screamTarget short-
    --     circuits on its sticky, and for a HEALER screamWorthIt reduces to
    --     `u.healer`, which is permanent -- so the pick never self-cancels and
    --     the priest glued itself to the enemy healer for the rest of the match.
    -- The only time it read false was with TWO major cooldowns up (2 <= 1.5),
    -- which is unrelated to Psychic Scream in every direction.
    --
    -- AA.Spells:GetCooldownRemaining goes through AA.Secrets.SpellCooldown
    -- (aa/core/secrets.lua:24), which does the C_Spell.GetSpellCooldown read AND
    -- the comparison inside one pcall -- the rule for SECRET values under engine
    -- taint. The GCD grace is kept: Psychic Scream triggers the GCD, so a spell
    -- that is genuinely ready still reads ~1.5s left during the swing.
    --
    -- FAIL OPEN. An unreadable cooldown yields 0 -> ready -> we approach, which
    -- is exactly the behaviour this file already had, so a bad read can never
    -- leave the character standing still; the worst it costs is the retreat.
    local ready = true
    pcall(function()
        if not (AA.Spells and AA.Spells.GetCooldownRemaining) then return end
        local left = AA.Spells:GetCooldownRemaining(SCREAM_ID)
        ready = (tonumber(left) or 0) <= (tonumber(LN.gcd) or 1.5)
    end)
    -- TRANSITION ONLY. The owner has reported this symptom twice and nothing in
    -- the log could say which half of the sortie we were in. Never per tick.
    --
    -- *** THE FALLING EDGE IS WHAT ARMS THE RETREAT, AND IT IS THE ONLY THING
    -- THAT DOES. *** `ready` is false for the WHOLE Psychic Scream cooldown --
    -- about 30 seconds -- so "not ready" is NOT "the seconds after the fear".
    -- The retreat block below used to be written as though it were (its old
    -- header claimed "self-limiting by construction, no timer"), which was only
    -- ever harmless because the broken cooldown read made `ready` permanently
    -- true and the branch dead. Correcting the read woke a 30-second retreat up,
    -- and _screamApproach is called at :3486 -- ABOVE _breakLoSFromCast (:3493)
    -- and ABOVE _retreatFromMelee (:3520) -- so for those 30 seconds it would
    -- have owned the tick and masked both, including the melee retreat in the
    -- exact fight that feature exists for.
    --
    -- 3.0s: long enough to be worth the walk (BASE_RUN is 7 yd/s and the step
    -- taken below is a single ring radius, ~6yd, so ~1s of movement plus slack
    -- for a re-path), short enough that it expires inside the fear rather than
    -- outliving it. Stamped from the moment the cooldown starts, which is the
    -- moment the scream landed.
    if self._screamReadyWas ~= ready then
        self._screamReadyWas = ready
        if not ready then self._screamRetreatUntil = now() + 3.0 end
        AA.Log:Debug(LOG, "psychic scream %s",
            ready and "ready -- approach armed" or "on cooldown -- 3s retreat window")
    end

    -- === "RUN IN, SCREAM, THEN RUN AWAY" -- THE RUN AWAY ==================
    --
    -- Owner 2026-08-27: *"this is why i say we run in, scream, THEN run away!"*,
    -- and the reason it is worth doing: *"if we can move out of range but still
    -- heal? its a win win"*.
    --
    -- Scream going ON COOLDOWN while we still hold the sticky target IS the
    -- signal that it fired. Better than watching for the fear debuff, which is
    -- absent if they trinketed or were immune -- and in exactly those cases we
    -- want to leave MORE, not less.
    --
    -- The retreat is _backOffSpot, and it asks for the SMALLEST SUFFICIENT STEP,
    -- never the largest available one. It used to call _backOffSpot with no opts,
    -- which is the DEFAULT furthest-from-the-caster-first sort -- a distance
    -- MAXIMISER. Read the doctrine block above MELEE_FLOOR (:4388) and the
    -- anti-gradient note in _backOffSpot's header (:2593): enemy distance is a
    -- FLOOR, never a term to maximise, because the 2026-08-11 version that
    -- maximised it drifted the healer backwards forever and dropped allies out of
    -- heal range. The maximiser was only ever survivable here because the branch
    -- was dead. Now it takes the same opts _retreatFromMelee takes (:4608).
    --
    -- If no spot satisfies the floor we simply do not retreat -- standing in
    -- place healing beats walking out of range of the people we are healing,
    -- which is the same trade the doctrine's coverage rule makes everywhere else.
    --
    -- TWO BOUNDS, not one. The sticky drops when the target stops being worth
    -- screaming, AND the window above expires after 3s. The second bound is the
    -- load-bearing one: the sticky can outlive the fear, and `not ready` lasts
    -- the entire ~30s cooldown.
    if not ready then
        -- WINDOW FIRST, before any engine read. Past it this whole function is
        -- done for the cooldown: it returns false, and _positionByRole carries on
        -- to _breakLoSFromCast (:3493), _retreatFromMelee (:3520) and then the
        -- archetype brain, which always issues a goal. Handing the tick back is
        -- not standing still.
        if now() >= (self._screamRetreatUntil or 0) then return false end
        local held = stickyScream
        if not held then return false end
        local alive = false
        pcall(function() alive = (held.exists and not held.dead) and true or false end)
        if not alive then stickyScream = nil return false end
        local hx, hy = unitPos(held)
        local px2, py2 = playerPos()
        if not (hx and px2) then return false end
        -- Only worth retreating while they are still close enough to matter.
        -- Beyond this the doctrine's ordinary home position already has us right.
        local d = ((hx - px2) ^ 2 + (hy - py2) ^ 2) ^ 0.5
        if d > SCREAM_RETREAT_FROM then return false end
        -- nearest = true -- the anti-gradient control; smallest walk that clears
        --   the floor, so the step has a stopping point by construction.
        -- minClear = 10 -- MELEE_FLOOR (8) + 2, byte-identical to the floor and
        --   margin _retreatFromMelee asks for at :4608. Written as a LITERAL only
        --   because MELEE_FLOOR is declared at :4388, BELOW this function, and a
        --   Lua local is not visible before its declaration (the same reason
        --   inMeleeOfFoe carries a forward declaration at :4394). If MELEE_FLOOR
        --   ever moves, this moves with it.
        -- cover = true -- [PVP-12.1]: out of sight beats further away. It only
        --   re-ranks candidates that already passed every hard constraint, so it
        --   can never turn a legal spot into no spot.
        local bx, by, bz, bdist = self:_backOffSpot(held, nil,
            { cover = true, nearest = true, minClear = 10 })
        if not bx then return false end
        -- Throttled: this runs every tick of the 3s window (measured 2026-11-01,
        -- 8 identical lines in about a second).
        local tl = now()
        if (tl - (self._screamRetreatLogAt or 0)) >= 2 then
            self._screamRetreatLogAt = tl
            AA.Log:Debug(LOG, "post-scream retreat from %s: %.1f -> %.1fyd, still healing",
                tostring(held.name), d, bdist or -1)
        end
        return self:_moveFor("scream_setup", bx, by, bz)
    end

    -- === ON THE HEALER PATH, THE WALK-IN NEEDS THE ROTATION'S SAY-SO =======
    --
    -- SCOPE FIRST. Everything in this block and the crowd refusal below applies
    -- ONLY on healerBandPath() -- retail, arena, archetype HEALER. Off it (Shadow,
    -- a priest in a BG or the world, classic_beta) neither check runs and the
    -- walk-in is exactly what it was before: screamWorthIt picks the target and
    -- we close on it. The copied-predicate argument in the header above still
    -- holds for that legacy path.
    --
    -- Spec 2026-10-26 (healer positioning, d720e2fb): for a healer this walked
    -- to 6 yd of the enemy healer whenever Scream was off cooldown -- no team-HP
    -- gate, no burst gate, no DR gate. The Holy aa-pvp rotation almost never
    -- casts Scream there: its "setup" is opt-in and OFF by default, and it also
    -- wants burst, fear DR >= 50% and everyone above 90%. So Scream never went on
    -- cooldown and the healer orbited the enemy healer all match.
    --
    -- So the approach now asks the rotation, the way ASSIST_SIGNALS does: the
    -- bundle exposes ns.screamApproachWanted, true only when its own Scream
    -- would fire once we are in range. On the healer path ABSENT MEANS NEVER
    -- APPROACH -- a healer bundle that has not opted in gets no walk-in
    -- (screamWorthIt still picks WHO). An erroring predicate is the same
    -- answer: the walk-in is optional, and standing still healing is never the
    -- wrong fallback.
    --
    -- Asked BEFORE _screamTarget, because the predicate is a few field reads and
    -- the scan is a ring sweep plus a LoS trace per enemy. The retreat branch
    -- above does not ask: the scream already fired, and leaving is always fine.
    local healerPath = healerBandPath()
    if healerPath then
        local ns = LN.__ns
        local wanted = type(ns) == "table" and ns.screamApproachWanted
        if type(wanted) ~= "function" then return false end
        local okW, yes = pcall(wanted)
        if not (okW and yes) then return false end
    end

    local u = self:_screamTarget()
    if not u then return false end
    local ux, uy, uz = unitPos(u)
    if not ux then return false end
    local px, py, pz = playerPos()
    if not px then return false end

    local dx, dy = px - ux, py - uy
    local d = math.sqrt(dx * dx + dy * dy)
    if d <= SCREAM_STOP then return false end   -- already there: let the rotation cast

    -- NEVER INTO A CROWD (healer path only, as above). A fear on their healer is
    -- worth one global; walking a healer into their DPS to land it is not. Any
    -- OTHER live enemy within SCREAM_CROWD_YD of the target refuses the walk-in.
    -- Checked after the in-range return above, so this only ever refuses a
    -- WALK, never a cast. Logged on the change only, never per tick (the same
    -- rule as the cooldown edge above).
    local crowded = healerPath and self:_screamCrowded(u, ux, uy) or false
    if crowded ~= (self._screamCrowdWas or false) then
        self._screamCrowdWas = crowded
        if crowded then
            AA.Log:Debug(LOG, "scream walk-in refused: another enemy within %dyd of the target",
                SCREAM_CROWD_YD)
        end
    end
    if crowded then return false end

    -- Stop SCREAM_STOP yards short, on the line between us -- walking to the
    -- unit's own position would bury us in their hitbox for no extra range.
    local t = SCREAM_STOP / d
    local gx, gy, gz = ux + dx * t, uy + dy * t, uz
    local vx, vy, vz = self:_validateDest(gx, gy, gz)
    if not vx then return false end
    return self:_moveFor("scream_setup", vx, vy, vz)
end

-- === POSITIONAL TELEMETRY ================================================
--
-- Owner 2026-08-27: *"no, look at how close their healer is the entire game, not
-- just one instance lol???"* -- and they are right. I had been probing single
-- frames and arguing from them, which is how I ended up telling them their healer
-- was the more exposed one off ONE reading taken at a round boundary.
--
-- A snapshot cannot answer a question about a match. This writes one line every
-- SAMPLE_EVERY seconds so a whole game produces a distribution instead of an
-- anecdote: where we stand relative to our own team, relative to theirs, and what
-- movement thought it was doing at the time.
--
-- Debug level, so it costs nothing when logging is at INFO. Everything here is
-- either already computed this tick or a plain distance -- no LoS traces, no
-- object-manager sweeps. It must stay that way: this is diagnostics, and
-- diagnostics that change the thing they measure are worse than none.
local GEO_SAMPLE_EVERY = 2.0

function BotMove:_logGeometry()
    if AA.Log.level > 1 then return end          -- Debug off; do not even gather
    local tnow = now()
    if (tnow - (self._geoAt or 0)) < GEO_SAMPLE_EVERY then return end
    self._geoAt = tnow

    local LN = AA.Engine
    if not LN then return end
    local px, py = playerPos()
    if not px then return end

    pcall(function()
        -- Enemy players, and our own party -- same token sources the healer brain
        -- uses, so the numbers here describe the same world it decided from.
        -- *** EVERY ONE OF THESE READS CAN BE SECRET, AND ONE THROW KILLED THE
        -- WHOLE SAMPLE. *** The first version wrote
        --     if UnitExists(tok) and not UnitIsDeadOrGhost(tok) then
        -- inside this single outer pcall. UnitIsDeadOrGhost is a WoW API and can
        -- return a secret under taint; `not <secret>` throws; the throw aborted
        -- the entire function before it ever logged. MEASURED: 2.187.76 ran for
        -- eighteen minutes with BotMove active through a whole arena and produced
        -- ZERO samples, while _geoAt was stamped -- proving it was entered every
        -- tick and dying inside.
        --
        -- AA.SafeBool (core/taint.lua:350) is the right tool: booleans genuinely
        -- cannot be laundered, so it takes a fail-safe default. Defaulting "is it
        -- dead" to TRUE means an unreadable unit is skipped rather than
        -- poisoning the sample -- diagnostics should lose a row, never a match.
        local live = function(tok)
            if not (UnitExists and UnitExists(tok)) then return false end
            return not AA.SafeBool(true, function() return UnitIsDeadOrGhost(tok) end)
        end
        -- *** ENEMIES COME FROM THE ENGINE, NOT FROM arenaN TOKENS. ***
        --
        -- MEASURED 2026-08-27 inside one live arena, minutes apart:
        --     0 arena tokens exist          (between rounds)
        --     arena1=false arena2=true arena3=true   (2 of 3, mid-round)
        --     3 tokens exist                (later)
        -- while GetNumArenaOpponents() said 3 throughout and the engine's own
        -- LN.enemies listed them consistently. The tokens FLICKER; the engine
        -- list does not.
        --
        -- That flicker is why this sampler produced nothing for a whole match:
        -- every natural call landed in a window with zero tokens and took the
        -- `#foes == 0` early return, which is correct behaviour fed bad input.
        --
        -- WORTH KNOWING BEYOND THIS FUNCTION: MaintainHealPosition builds its own
        -- `foes` from the same tokens, so the melee floor, the enemy centroid and
        -- forwardOfTeam are all reading a list that intermittently empties. That
        -- is a far more serious version of the same bug and it is NOT fixed here
        -- -- this is diagnostics; changing the brain's enemy source needs its own
        -- change and its own testing. Flagged rather than silently half-fixed.
        local foes, mates = {}, {}
        pcall(function()
            LN.enemies.loop(function(u)
                if #foes >= 8 then return end
                local x, y = unitPos(u)
                if x then foes[#foes + 1] = { x = x, y = y } end
            end)
        end)
        for _, tok in ipairs(FRIENDLY_TOKENS) do
            if live(tok) then
                local x, y = unitPos(tok)
                if x then mates[#mates + 1] = { x = x, y = y } end
            end
        end
        if #foes == 0 or #mates == 0 then return end

        local nearFoe = 1e9
        for i = 1, #foes do
            local d = ((foes[i].x - px) ^ 2 + (foes[i].y - py) ^ 2) ^ 0.5
            if d < nearFoe then nearFoe = d end
        end
        local ex, ey = 0, 0
        for i = 1, #foes do ex, ey = ex + foes[i].x, ey + foes[i].y end
        ex, ey = ex / #foes, ey / #foes
        local cx, cy = 0, 0
        for i = 1, #mates do cx, cy = cx + mates[i].x, cy + mates[i].y end
        cx, cy = cx / #mates, cy / #mates

        -- The number the owner actually asked about: how far forward of our own
        -- team are we? Positive = we are the front line. This is the series worth
        -- reading across a whole match.
        local mineToEnemy = ((px - ex) ^ 2 + (py - ey) ^ 2) ^ 0.5
        local teamToEnemy = ((cx - ex) ^ 2 + (cy - ey) ^ 2) ^ 0.5
        local forwardBy   = teamToEnemy - mineToEnemy

        -- And THEIR healer, for the direct comparison.
        local ehToOurTeam, ehToUs = -1, -1
        -- `eh.exists` is an ENGINE field and can be secret too -- same throw, same
        -- silent loss of the whole line. Tested in its own guard so a bad read
        -- costs the two healer columns, not the sample.
        local eh = LN.enemyHealer
        local ehLive = eh and AA.SafeBool(false, function() return eh.exists end)
        if ehLive then
            local hx, hy = unitPos(eh)
            if hx then
                ehToUs = ((hx - px) ^ 2 + (hy - py) ^ 2) ^ 0.5
                local best = 1e9
                for i = 1, #mates do
                    local d = ((hx - mates[i].x) ^ 2 + (hy - mates[i].y) ^ 2) ^ 0.5
                    if d < best then best = d end
                end
                if best < 1e9 then ehToOurTeam = best end
            end
        end

        local atk = 0
        pcall(function() atk = (LN.player.attackers() or {}).total or 0 end)

        -- TOTEM STOMP STATE, on the same cadence.
        --
        -- Owner 2026-08-27: *"im noticing that we dont attack any totems either?
        -- should this not be the case with totem stomping lol?"* -- and probing
        -- it by hand kept missing the window, because totems come and go inside
        -- seconds. Two hand-probes ten seconds apart caught two totems and then
        -- none, which answers nothing.
        --
        -- ENGINE-SIDE FACTS ONLY. This deliberately does not reach into
        -- ns.priest.spells to test the rotation's own Castable filter: that is
        -- bundle-specific and this file is generic. What it records is whether a
        -- stompable totem EXISTED and for how long. A totem sitting on the field
        -- for fifteen seconds while we never stomp it localises the fault to the
        -- rotation's gates without any guesswork -- which is the whole point of
        -- logging it rather than asking about it.
        local tot, totN = nil, 0
        pcall(function()
            LN.totems.stomp(function(t) totN = totN + 1; if not tot then tot = t end end)
        end)
        local totStr = "none"
        if tot then
            totStr = string.format("%s hp=%s d=%.1f", tostring(tot.name),
                tostring(tot.health), tot.distLiteral or -1)
        end

        AA.Log:Debug(LOG,
            "GEO fwd=%+.1f nearFoe=%.1f team=%.1f | theirHealer us=%.1f ourTeam=%.1f | atk=%s why=%s | totems=%d best=%s",
            forwardBy, nearFoe, teamToEnemy, ehToUs, ehToOurTeam,
            tostring(atk), tostring(AA.moveReason), totN, totStr)
    end)
end

function BotMove:_positionByRole(combat)
    self:_logGeometry()
    -- Cheapest possible early-out, before any archetype or mesh work.
    if selfCCd() then
        self:_stopSteer()
        if AA.Steering and AA.Steering.StopChase then
            pcall(function() AA.Steering:StopChase() end)
        end
        -- NOT nil. "held -- controlled" instead, and the difference is the whole
        -- point of this line.
        --
        -- MEASURED 2026-08-27, live arena: a melee at 4.6 yards -- inside both
        -- floors -- with WhyMoving reading nil. That is ambiguous between "the
        -- doctrine failed to react" and "we are stunned and correctly not trying
        -- to move", and there was no way to tell them apart from a probe. It cost
        -- a diagnosis I could not finish.
        --
        -- A nil reason is not an answer, it is a missing one. Every path that
        -- deliberately does not move now SAYS SO, so WhyMoving() is never
        -- ambiguous again. Nothing outside this file reads AA.moveReason
        -- (grepped), so a descriptive string breaks no consumer.
        AA.moveReason = "held -- controlled"
        return true
    end
    -- SILENCE ESCAPE, ahead of EVERYTHING including the archetype split -- see the
    -- block above _escapeSilence. Being stood in a beam is archetype-independent:
    -- a silenced melee is as stuck as a silenced healer, and gating this behind
    -- the HEALER/CASTER/MELEE branches below would have left TANK unable to leave
    -- one at all.
    --
    -- Deliberately NOT gated on `combat`: if we are silenced we are in a fight by
    -- definition, and the phase read is the one that was measured unreliable under
    -- taint (see the MELEE note below).
    --
    -- Placed AFTER the selfCCd early-out on purpose. selfCCd excludes `silenced`
    -- and `disarm` by design -- they stop casting, not walking -- so a silenced but
    -- mobile character reaches this line, while a feared one correctly does not
    -- (there is no point steering a character the keys cannot move).
    -- ENEMY AoE ESCAPE, ahead of EVERYTHING including the silence escape. The
    -- ordering is not a preference, it is what REASONS already says: flee_aoe is
    -- prio 100 and escape_silence is 85, so a beam must never hold the wheel
    -- while we are stood in a Frozen Orb. Testing it second would have inverted
    -- that, because whichever of these returns true first takes the tick.
    --
    -- Same placement rules as the silence escape below it: after the selfCCd
    -- early-out (steering a stunned character is discarded work), and NOT gated
    -- on `combat` (if hostile AoE is on top of us we are in a fight by
    -- definition, and the phase read is the one measured unreliable under taint).
    --
    -- Self-cancelling: it returns false the moment we are clear, and the
    -- archetype brain takes the very next tick back.
    if self:_escapeAoe() then return true end
    if self:_escapeSilence() then return true end
    local arch = playerArchetype()
    -- Clear stale facing each tick, so moving, an undriven archetype, or "no team"
    -- never leaves steering turning toward a stale point. MELEE is the exception:
    -- it pre-arms its OWN face goal (at the target) inside MaintainMeleePosition
    -- every tick it is in range, so wiping it here would fight that -- leave melee's
    -- facing to melee.
    if arch ~= "MELEE" and AA.Steering and AA.Steering.StopFacing then
        AA.Steering:StopFacing()
    end
    if arch ~= "HEALER" and arch ~= "CASTER" and arch ~= "MELEE" then
        self:_stopSteer()
        return false
    end
    -- MELEE engages on the DRAW, not the combat phase: stick to a live enemy
    -- target the instant we have one; only trail the team while there is no
    -- target yet (owner 2026-08-11). This sidesteps inCombatPhase reading false
    -- under engine taint, which had melee following teammates the whole match.
    if arch == "MELEE" then
        -- ORDER, owner 2026-08-14: "follow team, til we get that draw, then
        -- target that enemy" -- then DPS.
        --
        -- A CC-assist draw OUTRANKS having a target, and is checked first because
        -- the sap opener fires during the PREP phase when there is no hostile
        -- target at all (it self-gates on `not player.combat`). Checking
        -- hasHostileTarget first would send us trailing the team right through
        -- the only window sap is castable in.
        --
        -- Once the gates open the sap predicate stops returning a unit, so this
        -- falls through to the ordinary target glue by itself -- that is the
        -- "then DPS" step, and it needs no state of its own.
        -- bestEnemyTarget() is THE RED LINE (owner 2026-08-18: "team follow NEEDS
        -- to stop when we have a red line"). It is checked alongside the hard
        -- target rather than instead of it: the engine scores an enemy before
        -- anything hard-targets it, so this fires FIRST and closes the window
        -- where the line was drawn and we were still trailing the team. Once a
        -- hard target does exist, hasHostileTarget keeps holding the engage, so
        -- neither signal alone has to cover the whole fight.
        if self:_assistTarget() or bestEnemyTarget() or hasHostileTarget() then
            return self:MaintainMeleePosition()
        end
        if AA.Steering and AA.Steering.StopFacing then AA.Steering:StopFacing() end
        return self:_prepFollow()
    end
    -- PSYCHIC SCREAM SETUP SITS ABOVE THE PREP CHECK, not below it.
    --
    -- It used to sit after `if not combat then return self:_prepFollow() end`,
    -- and _prepFollow returns UNCONDITIONALLY -- so during the whole prep phase
    -- the fear approach was unreachable even though scream_setup's priority (50)
    -- is two and a half times follow_team's (20). Code review 2026-08-27 called
    -- this out as the clearest case of REASONS.prio being decorative: the winner
    -- is whichever function is called first and returns true, so the numbers only
    -- mean anything if the CALL ORDER matches them.
    --
    -- It matters concretely for a priest: a priest resolves to HEALER or CASTER,
    -- never MELEE, so prep is exactly the window where a scream setup is free --
    -- nobody is casting, nobody is taking damage, and the gates are shut.
    --
    -- Cheap to have here: _screamApproach's first three gates are a settings
    -- read, a class-token compare and an AA.pvp read, so on every non-priest it
    -- costs three comparisons before returning false.
    if self:_screamApproach() then return true end
    -- BREAK LOS ON AN INCOMING CAST -- BELOW the fear setup, ABOVE the archetype
    -- brains. That is the owner's stated order (2026-08-27): healing, then CC'ing
    -- their healer, then avoiding LoS. See the block above _breakLoSFromCast --
    -- and note that its position here does NOT enforce "healing first"; the
    -- team-health gate inside it does, because the archetype brain runs last and
    -- always returns true, so nothing placed after it could ever run.
    if self:_breakLoSFromCast() then return true end
    -- RETREAT FROM A MELEE THAT IS ON US -- see the block above _meleeOnMe.
    --
    -- BELOW _screamApproach, and that ordering is the single most important
    -- decision here. Psychic Scream is the priest's actual PEEL, and
    -- pvp-engineering.md [PVP-12.4] #1 is explicit that positioning alone does not
    -- create space -- "nothing creates space when a melee trains the healer". If
    -- this were tested FIRST it would return true on every tick a melee was in our
    -- face, which is precisely when Scream is worth casting, and would therefore
    -- suppress the one tool that solves the problem for good. Walking in and
    -- fearing beats walking away; this is the fallback for when Scream is on
    -- cooldown, which is the gap [PVP-12.4] #1 is describing. _screamApproach's
    -- own retreat branch then covers the seconds straight after the fear lands.
    --
    -- BELOW _breakLoSFromCast too, because that carries the owner's TEAM-HEALTH
    -- gate internally (see its GATE 1) and this does not; letting an ungated
    -- behaviour pre-empt a gated one would route around the owner's rule.
    --
    -- ABOVE the `not combat` early-out, NOT below it -- same reason _escapeAoe and
    -- _escapeSilence sit where they do. inCombatPhase was MEASURED unreliable
    -- under engine taint (see the MELEE note above, which is why melee engages on
    -- the draw instead), and a warrior in swing range with us as his target IS
    -- combat by definition. Gating this behind a phase read that can be false
    -- would leave it inert in exactly the fight it exists for.
    --
    -- Cheap on every non-healer: a settings read and an archetype compare before
    -- it returns false.
    if self:_retreatFromMelee() then return true end
    -- A COMMITTED CC DODGE holds here too: this tick reaches past the dodge
    -- only when steering refused the dodge move, and neither the prep follow
    -- (a `combat` misread under taint) nor the MW fistweave chase may walk us
    -- out of cover with the CC in the air. Bounded by _dodgeUntil.
    if self:_dodgeCommitted() then
        self:_stopSteer()
        AA.moveReason = "holding (dodge committed)"
        return true
    end
    if not combat then
        return self:_prepFollow()
    end
    if arch == "HEALER" then
        -- === MISTWEAVER: FISTWEAVE WHILE IT IS SAFE TO ====================
        --
        -- Owner: "it needs a hybrid of both mele and ranged". So neither brain
        -- owns MW outright -- it fistweaves in melee while the team is healthy,
        -- and drops back to heal positioning the moment someone actually needs
        -- healing, which is the same judgement a human MW makes.
        --
        -- HYSTERESIS IS THE WHOLE DESIGN. These are two different positioning
        -- brains driving the same character; a threshold crossed at tick rate
        -- would hand the wheel back and forth and produce exactly the thrash
        -- that made melee "very clunky" before Steering:Chase existed. So:
        -- leave melee the instant pressure appears (healing is never the thing
        -- to be late for), but require the team to be BACK above a higher mark
        -- for MW_SETTLE seconds before returning to it.
        if isMistweaver() and mwMeleeCapable() then
            local now2 = now()
            local low = self:_lowestAllyPct()
            if low and low <= MW_DROP_PCT then
                self._mwMeleeSince = nil
                self._mwHealAt = now2
            elseif not low or low >= MW_RESUME_PCT then
                if not self._mwHealAt or (now2 - self._mwHealAt) >= MW_SETTLE then
                    self._mwMeleeSince = self._mwMeleeSince or now2
                end
            end
            if self._mwMeleeSince then
                -- Same engage rule melee uses: stick to a live draw, otherwise
                -- there is nothing to fistweave and holding with the team is
                -- the better place to be.
                if self:_assistTarget() or bestEnemyTarget() or hasHostileTarget() then
                    AA.moveReason = "fistweaving"
                    return self:MaintainMeleePosition()
                end
            end
        end
        return self:MaintainHealPosition()
    end
    return self:MaintainCasterPosition()
end

-- Give up a goal we cannot close on (an unclimbable ledge/wall) and blocklist it,
-- so the brain's re-pick does not just resume ramming. Runs every tick we hold a
-- steer goal. Reads position via the same raw native as everything else.
function BotMove:_trackStuck()
    local g = self._lastGoal
    if not g then return end
    local St = AA.Steering
    if not (St and St.IsActive and St:IsActive()) then return end

    -- === A CHASE HAS NO GOAL FOR US TO TRACK =============================
    --
    -- IsActive() is TRUE during Chase (Steering:Chase sets _active, steering.lua
    -- :653), and neither chase caller stops the steer first -- the melee glue at
    -- bot_move.lua:5357 and the healer team-follow at :4636 both call S:Chase()
    -- directly. So _lastGoal is whatever the LAST _steerTo left behind: a dead
    -- point we are no longer walking to. Tracking it produced two wrongs at
    -- once -- a blocklist entry for a goal nobody asked for, and _stopSteer ->
    -- Steering:Stop -> _finish, which clears _chase (steering.lua:1126) and so
    -- KILLS A LIVE GLUE.
    --
    -- Steering makes the same call for the same reason: it runs no goal tracking
    -- during chase (steering.lua:907-909) because the goal moves every tick.
    -- Chase has its own stuck ladder (_chaseTick, steering.lua:788+).
    if St.IsChasing and St:IsChasing() then
        -- Keep the clock fresh so the first tick AFTER the chase ends is not
        -- read as "no progress for the whole chase".
        self._goalImproveAt = now()
        return
    end

    -- === A DELIBERATE STOP IS NOT A STUCK ================================
    --
    -- Steering YIELDS whenever an external gate is set -- AA.paused, the engine's
    -- movementLocked (a hardcast), facingBlocked, dead (_blockedBy,
    -- steering.lua:488). It releases the keys and holds ITS OWN stuck clock open
    -- while yielded, with the comment at steering.lua:884-888 saying exactly
    -- why: "standing still was the correct behaviour, not a stuck".
    --
    -- This watchdog had no equivalent, so a hardcast longer than STUCK_SECONDS
    -- mid-reposition blocklisted a perfectly reachable goal; the brain re-picked,
    -- _steerTo refused it against the blocklist, and the character stood still.
    -- That is the measured failure state exactly: waypoint index pinned at its
    -- starting value, healthy grid corridor, nearest foe 116 yards, nobody in
    -- LoS. Mirror steering's rule.
    --
    -- Unbounded on purpose, unlike the recovery deferral below: while a gate is
    -- set we are not ALLOWED to move, so there is nothing to conclude about the
    -- goal, and a gate is released by game state (the cast ends, the pause ends).
    if St.IsYielded and St:IsYielded() then
        self._goalImproveAt = now()
        self._goalDeferSince = nil
        return
    end

    -- === LET THE INNER RECOVERY FINISH ===================================
    --
    -- Steering's WALL rung stops, turns to face an opening and replans
    -- (_beginRecovery/_endRecovery). During it we are deliberately not closing
    -- on the goal, and abandoning mid-turn destroys the recovery before it can
    -- produce the new corridor (_finish clears _recover, steering.lua:1121).
    -- The STUCK_SECONDS margin above covers the jump/jiggle rungs; this covers
    -- the one rung with an async round trip in it, whose duration is not fixed.
    --
    -- BOUNDED. Held off for at most RECOVER_DEFER_MAX in one stretch, so a
    -- recovery that never resolves cannot postpone the abandon forever.
    if St.IsRecovering and St:IsRecovering() then
        local since = self._goalDeferSince
        if not since then
            self._goalDeferSince = now()
            since = self._goalDeferSince
        end
        if (now() - since) < RECOVER_DEFER_MAX then
            self._goalImproveAt = now()
            return
        end
        -- Deferral budget spent: fall through and judge the goal normally.
    else
        self._goalDeferSince = nil
    end

    local px, py = playerPos()
    if not px then return end

    -- === WALKING THE CORRIDOR IS PROGRESS ================================
    --
    -- MEASURED, arena on map 572 (2.187.111 instrumentation): all four
    -- abandoned goals happened while following a HEALTHY grid corridor
    -- (src=grid, grid=true, decoding=false, navAvail=true), and every one of
    -- them wedged in the first two or three waypoints. The clearest:
    --
    --   goal d=6.5 | src=grid | 33 waypoints, index 2 | nearestFoe=116.1
    --   | foesSeeMe=0/3 | teamLoS=3/3
    --
    -- A 33-waypoint corridor to a point 6.5 yards away is a DETOUR around
    -- geometry -- which is precisely what a pathfinder is for. Its first
    -- waypoints lead sideways, or briefly away from the goal, so the
    -- straight-line distance below does not close by STUCK_PROGRESS, and after
    -- STUCK_SECONDS this declared a perfectly good route "unreachable" and
    -- blocklisted the goal for BLOCK_SECONDS. The bot then re-picked, set off,
    -- and was killed again at the same corner.
    --
    -- That is the "runs into walls" the owner reported three times: not a
    -- pathing failure, a WATCHDOG failure. Nothing was wrong with the path.
    --
    -- So advancing through the waypoints counts as progress in its own right.
    -- The distance test stays for the case it was written for -- a straight
    -- line into an unclimbable ledge, where there are only two waypoints and no
    -- detour to confuse it.
    local idx = St._index or 0
    if not self._goalBestIdx or idx > self._goalBestIdx then
        self._goalBestIdx = idx
        self._goalPathPts = St._points
        self._goalImproveAt = now()
        return
    end

    -- === A NEW PATH FOR THE SAME GOAL IS A REPLAN, NOT A STALL ===========
    --
    -- Without this the old high-water mark could never be beaten again, the
    -- waypoint test would be dead for the rest of the goal, and the distance
    -- test alone would resurrect exactly the bug above.
    --
    -- IT USED TO TEST `idx < _goalBestIdx` ONLY, ON A WRONG PREMISE. The comment
    -- claimed "a fresh path starts at waypoint 1". It does NOT: Follow starts at
    -- 2 whenever it is given two or more points, because waypoint 1 is AANav's
    -- snapped entry onto the mesh and not the player (steering.lua:1231,
    -- `self._index = (#points >= 2) and 2 or 1`). Only the recovery replan sets
    -- index 1 (steering.lua:1108). So for the most common wedge value -- a high-
    -- water mark of exactly 2, which is what every measured abandon showed -- a
    -- fresh path came back at 2 as well, the index did NOT go backwards, and
    -- this branch never fired.
    --
    -- Compare the PATH ITSELF instead. Every new route is a new table (Follow
    -- assigns the caller's list, steering.lua:1218; the replan assigns its own,
    -- steering.lua:1107), so table identity answers "is this the route we were
    -- measuring?" without depending on where the index happens to start. Plain
    -- table references, no engine values, so nothing here can be SECRET.
    local pts = St._points
    if pts ~= self._goalPathPts or idx < self._goalBestIdx then
        self._goalBestIdx = idx
        self._goalPathPts = pts
        -- Reset the DISTANCE high-water mark too. It was left stale from the
        -- previous path, and a stale best distance can never be beaten by
        -- STUCK_PROGRESS again -- which makes the distance test unrefreshable
        -- for the rest of the goal. Same reset the goal change does at
        -- bot_move.lua:230-234.
        self._goalBestDist = nil
        self._goalImproveAt = now()
        return
    end

    local dx, dy = g.x - px, g.y - py
    local d = (dx * dx + dy * dy) ^ 0.5
    if not self._goalBestDist or d < self._goalBestDist - STUCK_PROGRESS then
        self._goalBestDist = d
        self._goalImproveAt = now()
        return
    end
    if now() - (self._goalImproveAt or now()) > STUCK_SECONDS then
        self._goalBlock = { x = g.x, y = g.y, expire = now() + BLOCK_SECONDS }
        -- THE WALL REPORT.
        --
        -- This is the moment the bot gives up on a goal, and it is the single
        -- best place to answer "why did it run into a wall". It used to say only
        -- that it had abandoned -- which records the SYMPTOM and none of the
        -- state needed to diagnose it, so three separate reports of running into
        -- walls could not be settled from the log and cost two speculative
        -- fixes.
        --
        -- Stays at Debug: it is diagnostic detail, not a customer-facing
        -- warning, and the structured ring records Debug even when the chat gate
        -- suppresses it -- so the trail is always there without spending a line
        -- of anyone's chat. Bounded by construction: it fires once per abandoned
        -- goal, behind a 1.5s no-progress test.
        local why = "?"
        pcall(function()
            if AA.Arena and AA.Arena.Forensics then
                why = AA.Arena.Forensics(g.x, g.y, g.z)
            end
        end)
        AA.Log:Debug(LOG, "goal unreachable (no progress %.1fs) -- abandoning | %s",
            STUCK_SECONDS, why)
        self:_stopSteer()
    end
end

-- Owner (2026-08-10): "dismount as soon as combat starts from anyone". Being
-- mounted when combat lands locks you out of casting -- the character just sat
-- there. Uses the engine's own AA.Dismount / AA.IsMounted.
function BotMove:_ensureDismounted()
    local mounted = false
    pcall(function() mounted = AA.IsMounted and AA.IsMounted() and true or false end)
    if mounted then pcall(function() if AA.Dismount then AA.Dismount() end end) end
end

-- Same detection idiom as aa/scripts/arena-pvp.lua:410-411 (the unlocker's
-- IsActiveBattlefieldArena, falling back to IsInInstance's instance type).
-- Truthiness-tested inside the pcall so a tainted read degrades to "not an
-- arena" rather than throwing and killing the whole tick.
inArenaInstance = function()
    local ok, isArena = pcall(function()
        if IsActiveBattlefieldArena and IsActiveBattlefieldArena() then return true end
        return IsInInstance and (select(2, IsInInstance()) == "arena") and true or false
    end)
    return ok and isArena and true or false
end

function BotMove:_tick()
    if not self._active then return end
    -- ARENA MESH (plan Task 8): as soon as we are in an arena, make sure the
    -- baked grid for THIS map is resident -- LoadForMap is a cheap no-op once
    -- it already is, and re-decodes on a map change (leaving a previous match's
    -- grid resident would make _validateDest and Steering:MoveTo answer with
    -- the wrong arena's geometry). Also feeds the passive unbaked-arena logger
    -- so the owner's ordinary play seeds crop centres for the next offline
    -- bake -- see ArenaNav:NoteUnbaked.
    if AA.ArenaNav and inArenaInstance() then
        local mapId = AA.GetMapID and AA.GetMapID()
        -- SKIP THE PRE-BAKE DECODE WHEN EZNAV IS THE BACKEND. LoadForMap decodes
        -- a ~1MB RLE Lua grid on every map change; with EZNav answering the
        -- queries that work is thrown away. This is the likeliest source of the
        -- 189ms SLOW TICK seen with EZNav on (reason=nil, i.e. not attributable
        -- to a positioning brain).
        --
        -- Still loaded when EZNav is OFF, and still loaded as the FALLBACK path
        -- inside ArenaNav's own routing -- this only skips the eager decode.
        local ez = AA.Config and AA.Config:Get("arenapvp.eznav", false) == true
                   and AA.EZNav and type(AA.EZNav.SnapToMesh) == "function"

        -- === LOAD THE GRID WHENEVER ONE EXISTS, NOT WHEN THE TOGGLE IS OFF ===
        --
        -- This used to read `not ez`, i.e. skip the decode whenever the EZNav
        -- toggle was set. That was correct while the toggle MEANT "EZNav answers
        -- everything" -- decoding a grid nobody will query is wasted work.
        --
        -- It stopped being correct on 2026-09-05, when arena_nav's eznavOn() was
        -- changed to prefer a RESIDENT pre-baked grid and fall through to EZNav
        -- only where none exists (the behaviour the plan recorded as done in
        -- August but which was never implemented). Together the two made a
        -- CIRCULAR DEADLOCK:
        --
        --     toggle on  -> this skips LoadForMap
        --                -> no grid is ever resident
        --                -> eznavOn() finds none and returns true
        --                -> EZNav answers -> grid still never loads
        --
        -- MEASURED live, map 572, mid-arena: gridMap=nil, gridWalk=false,
        -- decoding=false, while availHit climbed on the EZNav path -- with a
        -- cropped 41 KB grid for that exact map sitting on disk. Calling
        -- LoadForMap(572) by hand returned true and logged "grid ready for map
        -- 572 (86112 cells)" instantly. So the pre-bake was never being used in
        -- play at all, on any map, and every arena ran on the 3.27 ms-per-query
        -- backend instead of the 0.0 ms one. That is the real source of the
        -- SLOW TICK freezes, and it predates the toggle work entirely.
        --
        -- So the condition is now DATA AVAILABILITY, not configuration: if a
        -- grid exists for this map, load it and let eznavOn() prefer it. The
        -- decode cost the old comment worried about is bounded by the same
        -- async machinery it always had (_startDecode / PumpDecode / decodeFailed),
        -- and 572 decoded in one frame.
        local haveGrid = AA.ArenaNavData and mapId and AA.ArenaNavData[mapId] ~= nil

        if mapId and mapId > 0 and haveGrid then
            pcall(function() AA.ArenaNav:LoadForMap(mapId) end)
        end

        -- NOT an `elseif`. The grid decode is ASYNC and takes up to ~250 ms
        -- (map 1825) spread over frames, and until it lands eznavOn() answers
        -- "no resident grid" and every query routes through EZNav. Chained to
        -- the branch above, the warm was skipped on exactly the maps that have
        -- a grid -- so the whole decode window ran on cold tiles, paying the
        -- disk read on the movement path during prep, which is the stall
        -- PreWarmTiles exists to prevent.
        --
        -- Independent, and gated on the grid not being RESIDENT rather than on
        -- it not EXISTING: once it is decoded, eznavOn prefers it and there is
        -- nothing to warm. _ezWarmedFor still makes this once per map.
        local gridResident = false
        pcall(function()
            gridResident = AA.ArenaNav.IsLoadedFor
                and AA.ArenaNav:IsLoadedFor(mapId) or false
        end)
        if ez and mapId and mapId > 0 and not gridResident
            and self._ezWarmedFor ~= mapId then
            -- PRE-WARM EZNAV'S TILES ON ARENA ENTRY.
            --
            -- EZNav loads a .mmtile from DISK on first touch, and SnapToWalkable
            -- sits on the movement path -- Steering:MoveTo calls it whenever
            -- PathTo returns nothing, which under EZNav is every time. So the
            -- reads were happening DURING prep movement: 12 slow ticks in one
            -- session, up to 479ms, all tagged "following the team (prep)".
            --
            -- PreWarmTiles pulls the tiles around a point up front so the first
            -- reposition does not pay for them. Once per map -- _ezWarmedFor
            -- guards it, or this would re-read every tick and be worse than the
            -- problem it fixes.
            self._ezWarmedFor = mapId
            local wx, wy = playerPos()
            if wx and AA.EZNav and type(AA.EZNav.LoadTile) == "function" then
                -- ONE TILE, NOT NINE.
                --
                -- PreWarmTiles pulls a 3x3 block (eznav.lua:1210, dx/dy -1..1).
                -- On Mugambala a single .mmtile is 2.2 MB, so that is ~20 MB of
                -- reading and parsing inside ONE tick -- which trips WoW's
                -- "script ran too long" watchdog, the same wall the pre-baked
                -- decode hits. When it throws, the tick dies before anything
                -- reaches the EZNav query path, which is why EZStats showed
                -- avail=0 on a map where EZNav demonstrably works.
                --
                -- The tile under the player is the one the movement path
                -- actually queries; neighbours load lazily on first touch, which
                -- is a few ms once rather than 20 MB up front. Wrapped and
                -- reported so a failure is visible rather than silent.
                local ts = AA.EZNav.Config and AA.EZNav.Config.TileSize
                if ts then
                    local tx, ty = math.floor(32 - wx / ts), math.floor(32 - wy / ts)
                    local ok = pcall(function() AA.EZNav.LoadTile(mapId, tx, ty) end)
                    if ok then
                        AA.Log:Debug(LOG, "EZNav tile %d_%02d_%02d warmed", mapId, tx, ty)
                    else
                        AA.Log:Warn(LOG, "EZNav tile %d_%02d_%02d failed to load", mapId, tx, ty)
                    end
                end
            end
        end
        if mapId and mapId > 0 then
            local px, py = playerPos()
            if px then
                pcall(function() AA.ArenaNav:NoteUnbaked(mapId, px, py) end)
                -- Record where the match is actually played, for the grid crop.
                -- NoteUnbaked only fires for maps with no bake at all; this runs
                -- for every arena, which is the point -- the BAKED maps are the
                -- ones baked over the whole instance and needing a crop centre.
                pcall(function() AA.ArenaNav:NotePlayed(mapId, px, py) end)
            end
        end
    end
    -- Watch the goal from last tick BEFORE the brain recomputes, so an abandon +
    -- blocklist lands before this tick's re-pick can ram the same spot again.
    self:_trackStuck()
    local combat = inCombatPhase()
    if combat then self:_ensureDismounted() end   -- off the mount the instant a fight starts
    local m = AA.botForceMove
    if not m then
        -- The rotation has no opinion right now -> run the role positioning brain.
        -- PREP follows the team; COMBAT runs the archetype anchor.
        --
        -- FREEZE FIX (throttle): the positioning brain fires many LoS traces, so
        -- run it at ~5Hz, not the full 10Hz tick. Movement and facing stay smooth --
        -- steering drives the goal and the turn on its own 50Hz loop, and _steerTo
        -- only re-paths past REISSUE_DRIFT anyway. Survival moves arrive via
        -- AA.botForceMove (the branch below) and stay full-rate, never throttled.
        -- THE THROTTLE IS FOR THE EXPENSIVE BRAINS ONLY. Owner 2026-08-15:
        -- "did we roll back PRE slowtick holding to heal?" -- the LOGIC was
        -- restored in 86692d6, but this throttle was not, and it exists solely
        -- because the coverage brain fired hundreds of LoS traces per decision.
        -- The simple healer fires NONE: one distance test against the team
        -- centre. Leaving it at 5Hz added up to 200ms of latency to "am I still
        -- in range of my team" for no reason -- half the rollback, which is what
        -- the owner was asking about.
        --
        -- Narrow on purpose: only the simple healer is unthrottled. The coverage
        -- brain (healerSimple off) and the caster ring search still do real LoS
        -- work per tick and keep the 5Hz cap. Melee stays throttled too --
        -- Chase itself is cheap, but _assistTarget calls into rotation
        -- predicates whose cost is not ours to assume.
        local cheap = false
        if AA.Config and AA.Config:Get("arenapvp.healerSimple", true) ~= false then
            cheap = (playerArchetype() == "HEALER")
        end
        if cheap then
            self:_positionByRole(combat)
        elseif now() - (self._lastHeavy or 0) >= HEAVY_INTERVAL then
            self._lastHeavy = now()
            self:_positionByRole(combat)
        end
        return
    end
    -- Abandoned move -- the block stopped refreshing without cancelling.
    -- Logged separately from the CANCELLED line the call below prints: "the
    -- rotation let go" and "we expired it because nobody re-asked" are different
    -- diagnoses, and the priest scream block reaches this one every sortie (it
    -- stops refreshing the instant it is inside 7yd but only cancels once the
    -- spell is spent). Fires once per claim, not per tick -- the next tick has
    -- no claim to expire.
    if m._at and (now() - m._at) > STALE_SECONDS then
        AA.Log:Debug(LOG, "force-move stale: %s (not refreshed for %.2fs)",
            tostring(m.reason), now() - m._at)
        AA.BotForceMoveCancel()
        return
    end
    local target = m.target
    if type(target) ~= "table" or target.exists == false then
        AA.BotForceMoveCancel()
        return
    end
    if not m.ignoreCasting and playerCasting() then
        return  -- let the cast finish; the block will re-issue next tick
    end

    local tx, ty, tz = unitPos(target)
    if not tx then return end

    -- distLiteral is the engine's own player->unit distance; prefer it, fall
    -- back to a flat planar distance from positions.
    local dist = tonumber(target.distLiteral)
    local px, py, pz
    if not dist then
        px, py, pz = playerPos()
        if not px then return end
        local dx, dy = tx - px, ty - py
        dist = (dx * dx + dy * dy) ^ 0.5
    end

    if dist <= m.dist then
        -- At the ring. Stop closing; the rotation keeps casting and will cancel
        -- when it no longer wants the position.
        self:_stopSteer()
        return
    end

    -- Aim for a point on the ring: `dist` short of the target, on the line from
    -- the target toward us, so we stop at the requested range instead of on top.
    px = px or select(1, playerPos())
    if not px then
        self:_moveGated(m.reason or "rotation move", m.ignoreCasting, false, tx, ty, tz)  -- no player pos: head straight in
        return
    end
    py = py or select(2, playerPos())
    pz = pz or tz
    local vx, vy = px - tx, py - ty
    local len = (vx * vx + vy * vy) ^ 0.5
    local gx, gy, gz
    if len > 0.01 then
        gx = tx + (vx / len) * m.dist
        gy = ty + (vy / len) * m.dist
        gz = tz
    else
        gx, gy, gz = tx, ty, tz
    end
    self:_moveGated(m.reason or "rotation move", m.ignoreCasting, false, gx, gy, gz)
end

-- Turn the whole layer on/off. ON: set AA.arenabot so the rotations' movement
-- blocks run at all, switch Steering to WASD mode, and start the executor. OFF:
-- clear arenabot, cancel any move, stop the ticker. The arena script decides
-- WHEN (Auto selected AND in an arena AND running).
-- STOP. Added 2026-08-21 so aa/core/halt.lua can actually halt this.
--
-- BotMove was NOT in halt.lua's mover list and had no Stop at all, so
-- AA.HaltMovement -- the STOP button, Logout, SESSION_EXPIRED and the anti-AFK
-- KILL SWITCH -- stopped Steering and this re-issued a move within 100ms off
-- its own ticker. **The kill switch did not stop arena movement.**
--
-- That is exactly the defect halt.lua was written for, one system later: its
-- header says "adding a movement system meant remembering all five [stop
-- paths]. Nobody does." Nobody did.
--
-- SetActive(false) rather than just releasing steering, because the ticker is
-- what re-issues: dropping the goal without deactivating leaves the next tick
-- free to pick a new one. Idempotent, so repeated halts are free.
function BotMove:Stop()
    self:SetActive(false)
    self:_stopSteer()
    -- Drop any force-move the rotation asked for, or it would be honoured again
    -- the moment something reactivates us.
    AA.botForceMove = nil
    AA.moveReason = nil
    -- Drop the melee-retreat hysteresis latch. It holds a raw POINTER, and the
    -- whole point of the latch is that the unit it names gets the LOOSE 8yd radius
    -- instead of the tight 5yd one -- so carrying it across a halt or a match
    -- boundary would mean the first enemy whose pointer happened to match started
    -- life inside the wrong half of the dead band. Same argument the scream and
    -- assist stickies are cleared for in _stopSteer.
    self._retreatPtr = nil
end

function BotMove:SetActive(on)
    on = on and true or false
    if on == self._active then return end
    self._active = on

    -- The rotation movement blocks resolve AA.BotForceMove as AA.Engine.BotForceMove
    -- -- bind it BEFORE arenabot lets any block fire.
    bindEngineContract()

    -- arenabot ONLY for the archetypes we actually steer (healer/caster). It
    -- gates the rotation's movement blocks, but vendored Spell.lua:3669 also makes
    -- it FORCE auto-facing regardless of the user's Auto Face toggle -- so setting
    -- it for melee/tank (which we do not drive) silently overrode that toggle.
    -- Owner 2026-08-10: "auto-facing doesnt turn off (ww monk)... toggle should
    -- win, stop setting arenabot for melee". Always clear it on OFF so a mid-session
    -- spec change cannot leave it stuck on.
    -- MELEE NOW GETS arenabot TOO (2026-08-13). This REVERSES the line above, and
    -- the reason the original held no longer applies.
    --
    -- arenabot was withheld from melee purely to stop the auto-face, because the
    -- engine's face SNAPPED (AA.FaceDirection -> SetPlayerFacing, one call, one
    -- frame). aa/core/engine_host.lua now wraps FaceDirection and routes it
    -- through AA.Steering:FaceAngle, the same rate limiter as every other turn --
    -- so the face is a human-looking sweep and the WW-monk complaint is answered
    -- at its source rather than by disabling the flag.
    --
    -- What withholding it ALSO did, unintentionally, was cripple melee target
    -- selection -- which is what "slow to attack" actually was. arenabot gates
    -- the engine's SCORING, not just facing:
    --   score.lua:671  skips enemies the player is not facing entirely
    --   score.lua:593  a melee-ONLY scoring branch that never ran
    --   score.lua:662  LoS threshold 4 vs 2 -- far stricter without it
    --   Spell.lua:1723 cast-while-moving allowed only when arenabot is set
    -- A melee constantly repositioning fails those gates almost continuously, so
    -- it kept declining to pick a target.
    --
    -- TANK is still excluded: it has no positioning brain, so setting the flag
    -- would let the engine face and chase for a spec we do not otherwise drive.
    local LN = AA.Engine
    if LN then
        if on then
            local arch = playerArchetype()
            LN.arenabot = (arch == "HEALER" or arch == "CASTER" or arch == "MELEE")
                and true or false
        else
            LN.arenabot = false
        end
    end

    if on then
        if AA.Steering and AA.Steering.SetMode then
            pcall(function() AA.Steering:SetMode("steer") end)
        end
        if not self._ticker and C_Timer and C_Timer.NewTicker then
            -- The ticker runs on a fine 20 ms grain and a gate lets _tick through
            -- every 85-130 ms. A fixed input grid is visible in the key timeline;
            -- breathing the interval scatters it without perceptible lag. (A gate
            -- on a TICK-period ticker would quantise to 100 or 200 ms and halve
            -- the control rate, so the grain has to be finer than the gap.)
            self._ticker = C_Timer.NewTicker(0.02, function()
                local nt = (GetTime and GetTime()) or 0
                local gate = BotMove._tickGateAt
                if gate and nt >= gate - 0.5 and nt < gate then return end
                BotMove._tickGateAt = nt + TICK * (0.85 + math.random() * 0.45)
                -- WATCHDOG. A crash 2026-08-10 looked like the engine froze
                -- mid-combat while WoW kept running (orderly EditMode save 33s
                -- later, no dump). The positioning fires many LoS traces per tick,
                -- so a tick that runs long is the prime suspect for a client
                -- stutter/freeze. Time each tick; a long one gets logged red-handed
                -- with the reason, instead of vanishing. debugprofilestop() is a
                -- high-res millisecond timer (GetTime() is only per-frame).
                local t0 = debugprofilestop and debugprofilestop()
                local ok, err = pcall(function() BotMove:_tick() end)
                if not ok then AA.Log:Error(LOG, "tick failed: %s", tostring(err)) end
                if t0 then
                    local dt = debugprofilestop() - t0
                    if dt > SLOW_TICK_MS then
                        -- Accumulate; emit on the window. See SLOW_TICK_MS above.
                        local sw = BotMove._slow
                        if not sw then
                            sw = { n = 0, worst = 0, why = nil, at = 0 }
                            BotMove._slow = sw
                        end
                        sw.n = sw.n + 1
                        if dt > sw.worst then
                            sw.worst = dt
                            sw.why = tostring(AA.moveReason)
                        end

                        local now = (GetTime and GetTime()) or 0
                        -- at == 0 is "never reported", so the first slow tick of
                        -- the session goes out immediately rather than waiting
                        -- out a window we would be blind for.
                        if (now - sw.at) >= SLOW_REPORT_EVERY then
                            if sw.n == 1 then
                                AA.Log:Warn(LOG,
                                    "SLOW TICK %.0f ms (over %d) -- reason=%s; heavy LoS/positioning?",
                                    sw.worst, SLOW_TICK_MS, tostring(sw.why))
                            else
                                AA.Log:Warn(LOG,
                                    "SLOW TICK x%d in %.0fs, worst %.0f ms (over %d) -- reason=%s; heavy LoS/positioning?",
                                    sw.n, now - sw.at, sw.worst, SLOW_TICK_MS, tostring(sw.why))
                            end
                            sw.n, sw.worst, sw.why, sw.at = 0, 0, nil, now
                        end
                    end
                end
            end)
        end
        AA.Log:Info(LOG, "movement ON (WASD steer, rotation-driven)")
    else
        if self._ticker then self._ticker:Cancel(); self._ticker = nil end
        AA.BotForceMoveCancel()
        if AA.Steering and AA.Steering.StopFacing then AA.Steering:StopFacing() end
        AA.Log:Info(LOG, "movement OFF (manual -- you steer)")
    end
end

function BotMove:IsActive() return self._active end

-- === LINE-OF-SIGHT BREAK (cover-finder) ==================================
--
-- Owner's algorithm (2026-08-10), refined: to break LoS from an enemy, sample
-- candidate points AROUND US, nearest-first, and pick the closest one that is
--   (a) BLOCKED from the enemy  -- LosBlocked(enemy -> candidate) true, and
--   (b) CLEAR from us           -- LosBlocked(us -> candidate) false,
-- so we can actually walk there in a straight line rather than into the pillar.
-- Sampling around US (not firing from the enemy) is what keeps the spot NEARBY
-- instead of across the map.
--
-- COMMIT, DO NOT RECOMPUTE. Once a spot is chosen we run to it and only re-pick
-- when it is reached or the enemy has moved enough that it no longer breaks LoS.
-- Re-picking every tick is exactly the zig-zag the owner flagged.
local COVER_RADII  = { 4, 7, 10, 13, 16 }   -- yards out, nearest-first
local COVER_ANGLES = 12                       -- every 30 degrees
-- A candidate with an enemy this close is "contested" -- breaking LoS from one
-- caster is no win if it parks us inside someone else's melee. 8y is a melee
-- swing plus a little; it is a preference, never a hard reject (see FindCoverSpot).
local COVER_CONTEST_RADIUS = 8
local REACHED      = 2.5                      -- yards; "at the cover spot"

-- Find the nearest point that breaks LoS from (ex,ey,ez) and is reachable.
-- Returns x, y, z or nil. Flat-z: candidates use the player's z, which holds on
-- the near-level arena floor around us; a full ground-height query is a later
-- refinement.
function BotMove:FindCoverSpot(ex, ey, ez, accept)
    local Lidar = AA.Lidar
    if not (Lidar and Lidar.LosBlocked) then return nil end
    local px, py, pz = playerPos()
    if not px then return nil end

    -- Ring maths via AA.Geometry.PointFrom rather than inline cos/sin. Same
    -- arithmetic, one definition -- this loop was the third copy of it in the
    -- tree (steering.lua and lidar.lua carry the other two as private locals).
    -- Flat-z is preserved deliberately: PointFrom passes z through untouched,
    -- which is the behaviour the comment above depends on.
    local Geo = AA.Geometry
    -- Best LoS-valid candidate seen so far, used only if EVERY option is
    -- contested -- see the two-pass note below.
    local fbX, fbY, fbZ

    -- ENEMY POSITIONS, SNAPSHOTTED ONCE.
    --
    -- The first version of the contested-cover check called
    -- BotMove:EnemiesAround per candidate, and that helper walks the engine's
    -- enemy list on every call. This sweep tries up to 60 candidates, and it
    -- runs on the positioning path the SLOW TICK warnings blame -- the same path
    -- where _validateDest was measured at 88.95 ms and _teamHoldPoint at 97.49 ms
    -- per tick (arena_nav.lua:818). Adding a per-candidate list walk there was
    -- the wrong shape, and _escapeAoe had already solved it the right way.
    -- One pass, then arithmetic.
    local foeX, foeY, nFoe = {}, {}, 0
    pcall(function()
        local LN = AA.Engine
        if LN and LN.enemies and type(LN.enemies.loop) == "function" then
            LN.enemies.loop(function(u)
                if nFoe >= 8 then return end
                local fx, fy = unitPos(u)
                if fx then
                    nFoe = nFoe + 1
                    foeX[nFoe], foeY[nFoe] = fx, fy
                end
            end)
        end
    end)
    for _, r in ipairs(COVER_RADII) do
        for i = 0, COVER_ANGLES - 1 do
            local a = (i / COVER_ANGLES) * (math.pi * 2)
            local cx, cy, cz = Geo.PointFrom(px, py, pz, r, a)
            -- Enemy must NOT see it, and we MUST be able to walk straight to it.
            if accept then
                -- accept (optional, _pillarKiteSpot): the caller's own test
                -- of a hidden, walkable candidate -> x, y, z (possibly
                -- snapped) or nil. It owns the "contested" question too, so
                -- the two-pass preference below is skipped. Absent, this
                -- branch never runs and the function is exactly what it was.
                if Lidar:LosBlocked(ex, ey, ez, cx, cy, cz)
                    and not Lidar:LosBlocked(px, py, pz, cx, cy, cz) then
                    local ax, ay, az = accept(cx, cy, cz)
                    if ax == false then return nil end   -- the caller's budget is spent
                    if ax then return ax, ay, az end
                end
            elseif Lidar:LosBlocked(ex, ey, ez, cx, cy, cz)
                and not Lidar:LosBlocked(px, py, pz, cx, cy, cz) then
                -- PREFER COVER THAT IS NOT SOMEBODY ELSE'S MELEE RANGE.
                --
                -- The two LoS tests above only ask about the caster we are
                -- hiding from. A spot can break line of sight from them and put
                -- us on top of a different enemy -- which is how "get behind the
                -- pillar" turns into standing in the rogue. EnemiesAround asks
                -- the question the LoS tests cannot: how contested is this point.
                --
                -- TWO PASS, so this can never do worse than before: an
                -- uncontested candidate returns immediately; the first
                -- LoS-valid candidate is remembered and returned if every
                -- option turns out to be contested. Where the old code found a
                -- spot, this still finds one.
                local contested = 0
                for j = 1, nFoe do
                    local ddx, ddy = foeX[j] - cx, foeY[j] - cy
                    if (ddx * ddx + ddy * ddy) ^ 0.5 <= COVER_CONTEST_RADIUS then
                        contested = contested + 1
                    end
                end
                if contested == 0 then return cx, cy, cz end
                if not fbX then fbX, fbY, fbZ = cx, cy, cz end
            end
        end
    end
    if fbX then
        AA.Log:Debug("BotMove", "cover: every candidate contested -- taking nearest")
        return fbX, fbY, fbZ
    end
    return nil
end

-- One tick of "get behind cover from enemyUnit". Call repeatedly. Returns true
-- while it is actively working a spot, false when there is nothing to do.
function BotMove:BreakLoS(enemyUnit)
    if not unitExists(enemyUnit) then self._cover = nil; return false end
    local ex, ey, ez = unitPos(enemyUnit)
    if not ex then self._cover = nil; return false end
    local px, py, pz = playerPos()
    if not px then return false end

    -- Is the committed spot still good? (exists, still breaks LoS from the enemy)
    local spot = self._cover
    if spot then
        local Lidar = AA.Lidar
        local stillCover = Lidar and Lidar.LosBlocked
            and Lidar:LosBlocked(ex, ey, ez, spot.x, spot.y, spot.z)
        if not stillCover then
            spot = nil
            self._cover = nil
        end
    end

    -- No valid spot -> find one and commit.
    if not spot then
        local cx, cy, cz = self:FindCoverSpot(ex, ey, ez)
        if not cx then
            -- No cover anywhere in range. Nothing to do this tick; the caller
            -- (or the positioning brain) decides the fallback.
            return false
        end
        spot = { x = cx, y = cy, z = cz }
        self._cover = spot
    end

    -- Reached it? We are in cover -- stop and hold.
    local dx, dy = spot.x - px, spot.y - py
    if (dx * dx + dy * dy) ^ 0.5 <= REACHED then
        self:_stopSteer()
        return true
    end

    self:_moveFor("break_los_cc", spot.x, spot.y, spot.z)
    return true
end

-- DEV TEST HARNESS. /run AA.BotMove:ToggleLosTest() -- targets your current
-- target and keeps breaking LoS from it so you can watch the cover-finder on a
-- dummy or a duelling partner. Not part of the arena flow; purely for tuning.
function BotMove:ToggleLosTest()
    if self._losTest then
        self._losTest:Cancel()
        self._losTest = nil
        self._cover = nil
        if AA.Steering then pcall(function() AA.Steering:Stop() end) end
        AA.Log:Info(LOG, "LoS-break test OFF")
        return false
    end
    if AA.Steering and AA.Steering.SetMode then
        pcall(function() AA.Steering:SetMode("steer") end)
    end
    self._losTest = C_Timer.NewTicker(TICK, function()
        -- Prefer the engine object (has the richer data) but fall back to the
        -- raw "target" token, which works with no rotation loaded -- the whole
        -- point of a standalone dummy test.
        -- AA.Engine.target, not AA.target: `target` is an ENGINE-table field
        -- (resolved by dependencies.lua's metatable), and this is a HOST file,
        -- where a bare AA.target is always nil. The preferred branch was
        -- therefore dead -- it silently always took the token fallback below.
        -- Found by tools/check_aa_table.py, which exists for exactly this.
        local LN = AA.Engine
        local eng = LN and LN.target
        local enemy = (type(eng) == "table" and eng.exists ~= false)
            and eng or "target"
        if not (UnitExists and UnitExists("target")) then return end
        pcall(function() BotMove:BreakLoS(enemy) end)
    end)
    AA.Log:Info(LOG, "LoS-break test ON -- target an enemy; AA.BotMove:ToggleLosTest() from the agent bridge to stop")
    return true
end

-- === HEALER POSITIONING: stay in LoS + castable range of friendlies =========
--
-- Owner (healer, 2026-08-10): "stay within LoS of friendlies to heal and be in
-- castable range." The inverse of LoS-break -- MAINTAIN line of sight to allies
-- and keep them inside heal range, rather than break LoS from an enemy. Same
-- ring-sample + reachability technique, scored on "how many friendlies can I
-- heal from here" instead of "does this hide me".
--
-- TWO-CONSTRAINT, HEAL-FIRST (owner, 2026-08-10): keep the team in heal range,
-- and secondarily sit outside enemy cast range -- but "ALWAYS prefer healing over
-- running away from enemies". So this is LEXICOGRAPHIC, not a weighted blend: a
-- spot's heal-target count is the ONLY thing that decides a move; enemy distance
-- only breaks a TIE between spots that heal exactly the same number. It will
-- never step to a spot that heals fewer of the team to dodge, in any team size.
-- Among equally-healable spots it takes the one furthest from enemies (capped at
-- "just outside cast range" so it sits at the team, not fleeing to the far wall).
-- HEAL_RANGE / FRIENDLY_TOKENS / ENEMY_TOKENS are declared UP HERE, not with the
-- healer-brain block below, deliberately -- see the hoist note above _backOffSpot.
-- === THE RANGED-HEALER DOCTRINE ==========================================
--
-- *** 2026-10-27: SUPERSEDED ON THE BAND PATH. *** On retail arena healers
-- (healerBandPath + arenapvp.healerBand + Lidar, see BotMove:_bandActive)
-- MaintainHealPosition no longer uses this block: no _healerHome, no
-- forward-of-team test, no FLOOR_PARK / MELEE_FLOOR park rule. Distance from
-- the nearest enemy IS the primary score there (owner 2026-10-26: "far away
-- from the enemy, in healing range of team"; spec 2026-10-26 decision 7). The
-- 2026-08-11 failure below is prevented differently: the score is only taken
-- among spots that pass a HARD filter -- every live ally within the profile's
-- heal range - 4 in 3D with Lidar LoS -- so a spot that costs a heal is not a
-- lower-scoring candidate, it is not a candidate; and the 2-yd bucket plus
-- the one-bucket park rule stop it drifting for a yard. Everywhere else
-- (classic_beta, open world, dungeons, battlegrounds, or the band unable to
-- tell) every word below still holds and still runs.
--
-- Owner, 2026-08-27: *"as holy priest we should always stay behind our dps team
-- .. within healable range, never stand within mele range of the enemies too,
-- ranged healing"*, and *"we run away from their healer until we get draws to go
-- back again"*.
--
-- *** THE FLOOR / GRADIENT DISTINCTION IS THE WHOLE DESIGN. *** Read this before
-- touching any of it, because the obvious implementation is one the owner already
-- deleted once.
--
-- On 2026-08-11 the enemy-DISTANCE term was REMOVED from this brain (see the note
-- above enemyBlocked) because "repositioning for distance cost heals and lives".
-- That term was a GRADIENT: more distance scored better, so the healer drifted
-- backwards forever chasing a number and dropped people out of range doing it.
--
-- MELEE_FLOOR is NOT that. It is a FLOOR: inside it a spot is illegal, outside it
-- distance stops mattering entirely -- 9 yards and 30 yards score identically. It
-- can only ever rule out the worst spots; it can never make us move to improve a
-- number. Confirmed with the owner 2026-08-27 as the intended reading. If someone
-- later "improves" this into a scoring term, they have reintroduced the 2026-08-11
-- bug and this paragraph is the evidence it was deliberate.
--
-- The other two terms are TIE-BREAKS in the same spirit: they choose between spots
-- that already heal equally well, and heal coverage still wins outright.
--
-- WHY THE RETREAT NEEDS NO CODE. The first design for "back off after screaming"
-- was a bespoke reason with a timer. It is unnecessary: if HOME is defined
-- correctly, the sortie ends (scream goes on cooldown, _screamApproach stops
-- firing), this brain takes the wheel back and walks us home by itself. The cycle
-- the owner described -- go in, cast the CC the draw asked for, run out, return
-- when the draw is back -- falls out of a correct home position and a
-- self-cancelling approach. No state machine, no timer, nothing to get stuck in.
local MELEE_FLOOR      = 8    -- yd. HARD REJECT for a GOAL. Never send us this close.
-- FORWARD DECLARATION. inMeleeOfFoe is defined further down, next to the goal
-- adjuster that was its only caller -- but _teamHoldPoint sits ABOVE that and
-- needs the identical test, and a Lua local is not visible before its
-- declaration. Declared here so there is ONE floor test rather than a second
-- copy of the loop that could drift from it.
local inMeleeOfFoe
-- The PARK test's floor, deliberately tighter than MELEE_FLOOR. Standing still
-- is only refused when we are genuinely in swing range; above this we accept
-- where we are and heal. The gap between the two IS the hysteresis band, and it
-- is why the healer can park at all -- see the note at the park test.
local FLOOR_PARK       = 5    -- yd.
local ENEMY_HEALER_PREF = 20  -- yd. TIE-BREAK ONLY. Owner's number: "about 20 yards".
local BEHIND_STANDOFF  = 6    -- yd behind the DPS centroid, on the far side from the enemy.
local HEALER_DOCTRINE_KEY = "pvp.healer_doctrine"
local ENEMY_CAST_RANGE = 40                             -- safety caps at "just outside" this
local SAFE_MARGIN = 0.15                                 -- safer-by-this to move for a TIE (anti-jitter)
local HEAL_RADII = { 5, 8, 11, 14, 18, 22 }
-- How often the healer re-checks line of sight to the team, in seconds. Cached
-- between checks. 2Hz is ~6 traces/sec with a full group -- negligible against
-- the ~2000-3600/sec that caused the original freeze, and LoS to teammates does
-- not change faster than this in practice.
local LOS_CHECK_EVERY = 0.5

-- === RETREAT FROM AN ENEMY MELEE THAT IS ACTUALLY ON US ===================
--
-- Owner: *"we should have logic to retreat away from enemy mele if too close to
-- us"*, and earlier *"i should always play from behind my team"*.
--
-- MD/retail/04-pvp/pvp-engineering.md [PVP-12.4] #1 ranks this the NUMBER ONE survival
-- gap and names the concrete cost: the one LoS-tracked round that was LOST was
-- lost with an enemy melee glued to the healer at 5-8yd continuously until a
-- teammate died under it. [PVP-12.1] from the same session: *"no amount of good
-- parking helps once a melee is on you"*.
--
-- *** WHY THIS IS NOT THE 2026-08-11 DISTANCE GRADIENT. ***
--
-- Read the doctrine block above MELEE_FLOOR (:3950) before touching this. The
-- term deleted on 2026-08-11 was an enemy-distance SCORING TERM: more distance
-- always scored better, so the healer drifted backwards forever chasing a number
-- and dropped allies out of range doing it. That block's closing warning is that
-- turning the floor back into a scoring term reintroduces the bug. Four
-- properties keep this on the FLOOR side of that line, and they are the design:
--
--   1. THE TRIGGER IS A BOOLEAN FLOOR TEST, NOT A SCORE. "Is a committed melee
--      inside FLOOR_PARK." At FLOOR_PARK + 0.1 yards it is false and this returns
--      false. There is no distance value that makes it WANT more distance -- it
--      can only ever rule the current spot illegal, which is exactly what the
--      doctrine says a floor may do.
--   2. IT SWITCHES ITSELF OFF AT MELEE_FLOOR. Past 8 yards this is not running,
--      so 9 yards and 30 yards are identical to it -- the doctrine block's own
--      words for what distinguishes a floor from a gradient.
--   3. HEAL COVERAGE IS A HARD CONSTRAINT, NOT A COMPETING TERM. _backOffSpot
--      rejects outright any candidate that puts a single teammate outside
--      HEAL_RANGE, then _keepsTeamHealable refuses any spot that heals FEWER
--      allies than where we already stand. A spot that costs a heal is not a
--      lower-scoring candidate; it is not a candidate. That is the 2026-08-11
--      failure mode ("repositioning for distance cost heals and lives") made
--      unrepresentable rather than merely discouraged.
--   4. IT CANNOT INTEGRATE. Every tick re-asks "is a melee in my face RIGHT NOW"
--      against the CURRENT position, and the search ring is bounded (BACKOFF_RADII
--      tops out at 22yd). There is no accumulator and no memory of how far we have
--      already moved, so there is nothing for a drift to build up in.
--
-- *** WHY IT CANNOT MAKE THE BOT REFUSE TO MOVE. *** There is no hold path in
-- here. Every exit is either a _moveFor (which issues a goal) or `return false`,
-- and `return false` hands the tick straight to MaintainHealPosition exactly as
-- today -- including the case where no legal retreat spot exists. It never sets
-- AA.moveReason to a "holding" string and never returns true without steering.
--
-- *** "ONLY KITE WHEN ACTUALLY CHASED" *** -- pvp-engineering.md :378-379, the
-- gate the V1 engine's `_kite` already carries: do not run from a threat that is
-- not targeting or meleeing us. In a 3v3 the enemy melee is inside 5 yards of
-- SOMEBODY almost continuously, and most of that time it is on our DPS. Retreating
-- from a warrior who is training our rogue is pure loss: it costs heal uptime to
-- solve a problem we do not have, which is the 2026-08-11 bug wearing a different
-- hat. So proximity alone is NEVER sufficient here -- see _meleeOnMe.
local MELEE_RETREAT_KEY = "pvp.retreat_from_melee"
-- How long a melee must have been SUSTAINEDLY closing on us before movement alone
-- counts as commitment. The engine's movingToward duration means sustained (see
-- MD/02-engine/awful-framework.md [AWF-6] and aa/ported/utils/objects.lua:5488 --
-- it returns `timeMoving > duration`). 0.4s is long enough that a melee merely
-- strafing through our space on the way to our DPS does not read as a chase, and
-- short enough to catch a real target swap before the swap itself is visible.
local RETREAT_COMMIT = 0.4

-- The nearest enemy MELEE that is committed to us, plus its distance -- or nil.
--
-- HYSTERESIS IS THE SAME 5..8 DEAD BAND THE PARK TEST USES, deliberately, and
-- that is what stops the two from fighting. The park test (search `floorRadius`)
-- refuses to park inside FLOOR_PARK and, once parked, tolerates drift out to
-- MELEE_FLOOR; its comment records that a single boundary flipped park/unpark
-- every tick on the UNTHROTTLED 10Hz healer path and that the dead band is what
-- killed the oscillation. Reusing the identical pair means the retreat engages at
-- the same radius the park test already calls "genuinely in swing range" and
-- disengages at the same radius the park test already tolerates, so there is no
-- window where one wants to move and the other wants to stand still.
--
-- COST: position reads plus a couple of attribute reads on at most
-- ENEMIES_SCAN_CAP units. NO LINE-OF-SIGHT TRACES -- deliberately, because this
-- runs on the healer path that _tick leaves UNTHROTTLED at 10Hz. The expensive
-- half (the ring search) lives in _backOffSpot behind its own 0.3s TTL.
function BotMove:_meleeOnMe()
    local LN = AA.Engine
    if type(LN) ~= "table" or type(LN.enemies) ~= "table"
        or type(LN.enemies.loop) ~= "function" then return nil end
    local px, py = playerPos()
    if not px then return nil end

    local held = self._retreatPtr
    local best, bestD, bestPtr, seen = nil, nil, nil, 0
    pcall(function()
        LN.enemies.loop(function(u)
            if seen >= ENEMIES_SCAN_CAP then return end
            seen = seen + 1
            -- PER-UNIT pcall, not one around the whole sweep. Engine unit
            -- attributes can arrive SECRET under taint, and a throw out of the
            -- callback aborts the ENTIRE loop -- so one unreadable enemy would
            -- silently hide every enemy after it. Same reasoning as the
            -- enemyHealer guard in _logGeometry: a bad read costs one unit, never
            -- the sweep. Reads AND their comparisons are both inside it, because
            -- it is the comparison that throws, not the read.
            pcall(function()
                local ex, ey = unitPos(u)
                if not ex then return end
                local dx, dy = ex - px, ey - py
                local d = (dx * dx + dy * dy) ^ 0.5

                -- The unit we are ALREADY retreating from keeps the LOOSE radius;
                -- anyone else has to cross the TIGHT one to start a new retreat.
                -- Pointer identity, not the object: enemies.loop hands out a fresh
                -- table per tick, so holding the object would never compare equal.
                local ptr = u.pointer
                local r = (held and ptr and ptr == held) and MELEE_FLOOR or FLOOR_PARK
                if d > r then return end

                if u.dead then return end
                -- objects.lua:4389 -- `melee` is role == "melee" or "tank". A
                -- caster standing next to us is not a melee train and running from
                -- one buys nothing: their range follows us.
                if not u.melee then return end

                -- COMMITMENT. Targeting us is the strong signal; sustained closing
                -- is the early one that catches a swap onto the healer before the
                -- target read shows it. Either alone is enough; neither being true
                -- means this melee is somebody else's problem and we keep healing.
                local chasing = false
                local t = u.target
                if t and t.isUnit and t.isUnit(LN.player) then
                    chasing = true
                elseif u.movingToward
                    and u.movingToward(LN.player, { duration = RETREAT_COMMIT }) then
                    chasing = true
                end
                if not chasing then return end

                if not bestD or d < bestD then best, bestD, bestPtr = u, d, ptr end
            end)
        end)
    end)
    if not best then return nil end
    return best, bestD, bestPtr
end

-- Take the wheel and back off. Returns true only if it issued a goal.
function BotMove:_retreatFromMelee()
    -- CONFIG GATE FIRST, and it is the kill switch, not a preference.
    -- pvp-engineering.md [PVP-12.3]: the heal-from-cover change shipped
    -- unvalidated, threw every tick live, and the ONLY reason it was survivable is
    -- that `arenapvp.healFromCover=false` could be set live with no reload. Its
    -- recorded lesson is "gate every arena movement change so it can be disabled
    -- live without a reload". AA.Config:Get is read per call, never cached into an
    -- upvalue, so flipping this off stops the behaviour on the very next tick.
    if not (AA.Config and AA.Config:Get(MELEE_RETREAT_KEY, true)) then
        self._retreatPtr = nil
        return false
    end
    -- HEALER ONLY, on purpose. The owner's request is about a Discipline priest
    -- being trained in 3v3, and _backOffSpot's constraint is "every teammate stays
    -- inside HEAL_RANGE" -- which is the healer's job description and merely a
    -- guess for a caster. Extending it to CASTER is a separate, separately
    -- validated change; a ranged DPS wanting the same thing is UNVERIFIED.
    if playerArchetype() ~= "HEALER" then return false end
    local LN = AA.Engine
    if not LN then return false end
    local pvp = false
    pcall(function() pvp = LN.pvp and true or false end)
    if not pvp then self._retreatPtr = nil return false end

    local u, d, ptr = self:_meleeOnMe()
    if not u then
        -- SELF-CANCELLING, with nothing to unwind. The melee died, peeled off,
        -- got CC'd, switched to our DPS, or simply fell outside MELEE_FLOOR --
        -- all one condition, all handled by handing the tick back. No timer, no
        -- "arrived" flag, no state machine to get stuck in, which is the same
        -- shape _screamApproach's header argues for.
        if self._retreatPtr then
            AA.Log:Debug(LOG, "melee retreat: released")
            self._retreatPtr = nil
        end
        self._pillarKite = nil
        return false
    end

    -- Latch BEFORE the move, and independently of whether the move happens. The
    -- dead band describes the THREAT, so it must not be reset by _moveGated
    -- declining mid-cast -- otherwise finishing one heal would collapse the
    -- hysteresis back to the tight radius and reintroduce the boundary flicker.
    local was = self._retreatPtr
    self._retreatPtr = ptr

    -- THE BAND PATH (retail arena healers, spec 2026-10-26, Task 6): kite to
    -- the band's pick (_bandKiteSpot) with reason `kite`, which has
    -- interruptCast = false -- _moveGated holds while we cast, so a kite
    -- never cancels a heal; it waits for the heal to land, then walks.
    --
    -- A COMMITTED CC DODGE WINS (_dodgeCommitted). _breakLoSFromCast runs
    -- first in the tick, but its _dodgeStep can still hand the tick on when
    -- steering refuses the dodge move; a kite issued then would walk us back
    -- out from behind the pillar the dodge chose, with the CC still in the
    -- air. So the kite stands down, and returning false here is safe only
    -- because MaintainHealPosition's band branch HOLDS for the same
    -- commitment (controller ruling 2026-10-27) -- neither the kite nor the
    -- band chase steers until the dodge lapses or the next tick's dodge
    -- step gets through.
    --
    -- A band that cannot answer (nil) falls through to the old back-off
    -- below, unchanged -- including its "no spot -> keep healing" exit.
    if self:_bandActive() then
        if self:_dodgeCommitted() then return false end
        -- PILLAR FIRST (2026-10-30, see _pillarKiteSpot): out of the melee's
        -- sight with the team still healable beats out in the open furthest
        -- from everyone, where the melee just follows. Held = we are already
        -- there: stand and heal. No pillar answer falls to the band kite.
        local sx, sy, sz, held, pfoes = self:_pillarKiteSpot(u)
        if sx then
            if held then
                self:_stopSteer()
                AA.moveReason = "kiting (behind cover)"
                return true
            end
            if not was then
                local who = "?"
                pcall(function() who = tostring(u.name) end)
                AA.Log:Debug(LOG, "melee kite: %s at %.1fyd -> behind cover, team still healable",
                    who, d or -1)
            end
            local ppx, ppy = playerPos()
            return self:_avoidMove("kite", sx, sy, sz, pfoes, ppx, ppy)
        end
        local kx, ky, kz, _, kfoes = self:_bandKiteSpot(u)
        if kx then
            if not was then
                local who = "?"
                pcall(function() who = tostring(u.name) end)
                AA.Log:Debug(LOG, "melee kite: %s at %.1fyd -> band spot, team still healable",
                    who, d or -1)
            end
            -- Routed WITH the foes to avoid (route safety): any route steering
            -- plans for this kite keeps off them, as the check above did.
            local kpx, kpy = playerPos()
            return self:_avoidMove("kite", kx, ky, kz, kfoes, kpx, kpy)
        end
    end

    -- minClear = MELEE_FLOOR + 2. The floor is 8; asking for exactly 8 would land
    -- us on the boundary, and inMeleeOfFoe uses <=, so a spot at 8.0 is still
    -- "in melee". The park test's own note records that a melee sitting at exactly
    -- 8.0 flipped park/unpark every tick -- the 2yd margin is the same defence
    -- against the same boundary, and it is the same +2 _healerHome already uses
    -- when it places the home goal 10yd off the nearest foe.
    --
    -- nearest = true: take the SMALLEST step that clears the floor, not the
    -- biggest one available. See the anti-gradient note in _backOffSpot's header.
    -- cover = true: [PVP-12.1] -- out of sight beats further away.
    local bx, by, bz, bd = self:_backOffSpot(u, "_retreatCache",
        { cover = true, nearest = true, minClear = MELEE_FLOOR + 2 })
    -- ON THE BAND PATH (review fix 2026-10-30, WARNING 3): this back-off is
    -- what runs when the band and pillar answers were refused -- often
    -- because their way crossed a foe -- so it gets the same route guard and
    -- moves with the foes to avoid. A back-off whose way crosses a foe hands
    -- the tick to MaintainHealPosition, whose band branch holds or re-picks.
    --
    -- STRAIGHT LINE ONLY (re-review WARNING A): the back-off is a short step,
    -- and asking the A* here shared _bandRouteCheck's single pending slot and
    -- ArenaNav's single job with the band's own goal in the same tick -- each
    -- reset the other's clock and replaced the other's search, so neither
    -- finished and the band held under the melee indefinitely.
    local bandFoes
    if bx and self:_bandActive() then
        local px, py, pz = playerPos()
        local _, fo = self:_bandUnits(u, pz)
        if px and fo then
            if not self:_wayKeepsOff({ { x = px, y = py }, { x = bx, y = by } }, fo, px, py) then
                return false
            end
            bandFoes = fo
        end
    end
    if not bx then
        -- NO LEGAL SPOT -- a corner, or the team is spread so wide that every
        -- retreat drops somebody out of heal range. Standing here and healing
        -- beats walking out of range of the people we are healing: the same trade
        -- the doctrine's coverage rule makes everywhere else, and the same one
        -- _screamApproach's retreat branch already makes. Returning false hands
        -- the tick to MaintainHealPosition, which still moves us -- it just will
        -- not move us HERE. This is why "no spot" can never become "will not move".
        return false
    end

    -- TRANSITIONS ONLY, at Debug. Per aa/core/logging.lua anything INFO or above
    -- reaches the customer's chat, and this path can fire ten times a second.
    if not was then
        -- `name` is an ENGINE field and can come back SECRET like any other, so
        -- it is read inside its own guard. A log line must never be able to throw
        -- on the movement path -- that is [PVP-12.3]'s crash shape exactly.
        local who = "?"
        pcall(function() who = tostring(u.name) end)
        AA.Log:Debug(LOG, "melee retreat: %s at %.1fyd -> spot %.1fyd out, team still healable",
            who, d or -1, bd or -1)
    end
    if bandFoes then
        local px, py = playerPos()
        return self:_avoidMove("kite", bx, by, bz, bandFoes, px, py)
    end
    return self:_moveFor("kite", bx, by, bz)
end

-- === A HOLD POINT THAT KEEPS THE WHOLE TEAM IN RANGE ======================
--
-- Owner 2026-08-23: *"it always goes back to being in range of a single team
-- mate, meaning im running away potentialy from my other team mate... float
-- around only to stay within healing range"*.
--
-- The healer aims at the team CENTROID, which is a computed point with no
-- guarantee of being standable. When it failed validation the old code fell back
-- to `near` -- the NEAREST ALLY -- which is the one destination that actively
-- works against the goal: it closes on whoever is already closest and drags the
-- healer away from whoever is furthest, i.e. away from the ally most likely to
-- need the range. Measured live (map 1134): allies at 11.0 and 20.8 yd, centroid
-- rejected, so the goal became the ally at 11.0.
--
-- The right fallback is not "an ally" but "the nearest STANDABLE point that
-- still covers everyone". Try the centroid; failing that, walk outward in rings
-- and keep the candidate with the smallest WORST ally distance -- minimising the
-- maximum is what "everyone stays in heal range" means. Nearest-ally survives
-- only as a genuine last resort, when nothing standable was found at all.
--
-- Bounded on purpose: the simple healer path is unthrottled, so this searches
-- only when the centroid actually fails, exits the moment a candidate covers the
-- team, and never exceeds 16 validations.
local HOLD_DIRS = {
    { 1, 0 }, { 0.7071, 0.7071 }, { 0, 1 }, { -0.7071, 0.7071 },
    { -1, 0 }, { -0.7071, -0.7071 }, { 0, -1 }, { 0.7071, -0.7071 },
}
local HOLD_RINGS = { 4, 8 }

-- CACHED, because this path is unthrottled and every candidate costs a mesh
-- query. MEASURED 2026-08-23: `_validateDest` is ~3 ms at best (one
-- SnapToWalkable), so a full ring sweep every tick is tens of ms on its own --
-- and with the first EdgeDist implementation it was 97 ms per tick, which froze
-- the client (see arena_nav.lua "WHY EZNAV DOES NOT MEASURE EDGE DISTANCE").
--
-- A hold point does not need recomputing at tick rate: it is a function of where
-- the team is standing, and a team does not teleport. Recompute when the
-- centroid has actually moved, or when the answer is stale -- otherwise reuse.
-- The ring search additionally only runs when the centroid itself fails.
local HOLD_TTL = 0.5      -- seconds before a cached hold point is stale
local HOLD_MOVE = 3.0     -- yards of centroid drift that forces a recompute
local HOLD_BUDGET_MS = 6  -- hard ceiling for ONE hold-point search, in ms
-- Seconds between hold-point diagnostic lines. See remember() for why this is
-- throttled rather than logged on every recompute.
local HOLD_LOG_EVERY = 3
local holdCache = { at = 0, cx = nil, cy = nil, x = nil, y = nil, z = nil }

-- === HYSTERESIS: KEEP THE HOLD POINT UNLESS A NEW ONE IS CLEARLY BETTER ====
--
-- MEASURED live (arena-nav Task 7 live run 2, 04:55): replans burst 2-4 a
-- second while only one route was kept, because the hold point jumped more
-- than 3 yd between candidates that scored almost the same -- every recompute
-- (HOLD_TTL, or 3 yd of centroid drift) re-ran the sweep and took whichever
-- of two near-equal spots a fraction of a yard of ally movement favoured, so
-- the goal BotMove steers at flipped and Steering replanned to it.
--
-- So the last chosen point (holdKeep) is re-scored with the SAME scoring and
-- kept unless the new pick is clearly better:
--   * the kept point is inside enemy melee and the new pick is not;
--   * the kept point is in a live ground AoE (_dangerAt), as consider()'s
--     validation would reject it;
--   * cover mode: the kept point no longer sees half the team (unhealable),
--     or the new pick is seen by fewer enemies -- and a pick MORE enemies
--     can see never replaces it on coverage (consider()'s ranking);
--   * its worst ally distance is past HEAL_RANGE (unhealable) and the new
--     pick's is not, or is more than HOLD_MARGIN_YD worse than the pick's.
-- A team that walks away makes the kept point's worst distance grow until
-- the margin is crossed, so the point still follows the team -- in steps,
-- not in a jitter. The kept point was validated when it was chosen and the
-- terrain does not move, so it is not re-validated (that is the expensive
-- snap). Forgotten after HOLD_KEEP_S without being chosen, and never kept
-- with no allies to score it against.
local HOLD_MARGIN_YD = 2.0   -- worst-ally-distance edge a new pick needs
local HOLD_SAME_YD   = 1.0   -- a pick this close to the kept point IS it
local HOLD_KEEP_S    = 5.0   -- forget a kept point not chosen for this long
local holdKeep = nil         -- { x, y, z, at }

-- THE HYSTERESIS, as a file-local so both searches use it: the hold point
-- (_teamHoldPoint, p from consider()) and the healer band (_bandHoldStep,
-- 2026-10-27). Returns the kept point `kept` ({x, y, z, at}) unless the new
-- pick p is clearly better, else p.
--
-- The shared half is the part that is about the KEPT SPOT, not the scoring:
-- expiry, "the same spot", a live ground AoE on it, and the melee floor. The
-- scoring half differs because the two searches rank differently. A pick that
-- carries its own p.keeps(k) (the band) answers "is k still good enough" with
-- the band's rule; without one, the hold point's consider() ranking below.
local function holdHysteresis(self, p, kept, friends, foes)
    local k = kept
    if not (p and k and #friends > 0 and (now() - k.at) <= HOLD_KEEP_S) then return p end
    if ((k.x - p.x) * (k.x - p.x) + (k.y - p.y) * (k.y - p.y)) <= HOLD_SAME_YD * HOLD_SAME_YD then
        return p
    end
    -- Live ground AoE. consider() rejects a candidate standing in one
    -- (_validateDest -> _dangerAt); the kept point is not re-validated,
    -- so this is its half of that check -- or an effect landing on the
    -- kept spot would keep sending the healer back into it.
    if self:_dangerAt(k.x, k.y, k.z) then return p end
    local safe = not inMeleeOfFoe(k.x, k.y, foes)
    if p.safe and not safe then return p end
    if p.keeps then
        if p.keeps(k) then return { x = k.x, y = k.y, z = k.z } end
        return p
    end
    local Lidar = AA.Lidar
    -- The hold search's cover mode, the same expression as _teamHoldPoint's
    -- HEAL FROM COVER (not a shared helper: bot_move.lua's main chunk is 3
    -- locals short of Lua 5.1's 200-local ceiling -- see the band do-block).
    local cover = Lidar and Lidar.LosBlocked and Lidar.Available and Lidar:Available()
        and not (AA.Config and AA.Config:Get("arenapvp.healFromCover", true) == false)
    local worst, allyLos = 0, 0
    for _, f in ipairs(friends) do
        local dx, dy = f.x - k.x, f.y - k.y
        local d = (dx * dx + dy * dy) ^ 0.5
        if d > worst then worst = d end
        if cover and not Lidar:LosBlocked(k.x, k.y, k.z, f.x, f.y, f.z or k.z) then allyLos = allyLos + 1 end
    end
    if cover then
        if allyLos * 2 < #friends then return p end
        local seen = 0
        for _, e in ipairs(foes) do
            if not Lidar:LosBlocked(k.x, k.y, k.z, e.x, e.y, e.z or k.z) then seen = seen + 1 end
        end
        if p.seen and p.seen < seen then return p end
        -- consider()'s ranking is fewest-enemies-see FIRST: never trade
        -- the kept point for one more enemies can see on coverage alone
        -- (an unsafe kept point was already handled above).
        if p.seen and p.seen > seen then return { x = k.x, y = k.y, z = k.z } end
    end
    if worst > HEAL_RANGE and p.worst and p.worst <= HEAL_RANGE then return p end
    if p.worst and worst > p.worst + HOLD_MARGIN_YD then return p end
    return { x = k.x, y = k.y, z = k.z }
end

function BotMove:_teamHoldPoint(friends, foes, cx, cy, cz)
    foes = foes or {}
    local tnow = now()
    if holdCache.cx and (tnow - holdCache.at) < HOLD_TTL then
        local ddx, ddy = holdCache.cx - cx, holdCache.cy - cy
        if (ddx * ddx + ddy * ddy) < (HOLD_MOVE * HOLD_MOVE) then
            return holdCache.x, holdCache.y, holdCache.z
        end
    end

    -- === HARD TIME BUDGET, NOT A COST ESTIMATE ============================
    --
    -- The 0.5s cache was supposed to make this affordable and did not: it caps
    -- how OFTEN the sweep runs, not how LONG one sweep takes. MEASURED live,
    -- map 2759, 2026-08-23 -- `bot_move.lua:1357: script ran too long` and
    -- SLOW TICKs of 4262 ms and 4530 ms, all tagged `staying with the team`.
    -- The owner lost rounds to it.
    --
    -- Why one sweep can take seconds: every candidate calls _validateDest, which
    -- calls SnapToWalkable at radius 8. A HIT is ~3 ms; a MISS spirals 0.5 yd
    -- rings x 8 angles out to 8 yd, i.e. ~128 polygon lookups. Sixteen misses is
    -- seconds. I fixed EdgeDist (80 ms -> 0.013 ms) and assumed that was the
    -- whole cost without ever timing a snap MISS -- the same mistake twice.
    --
    -- So this is now a CEILING, checked between candidates and enforced
    -- regardless of what any individual query costs. If the budget runs out we
    -- return the best candidate found so far (or nil) rather than a better
    -- answer nobody can afford. A worse hold point is recoverable; a 4-second
    -- client freeze in an arena is not.
    local t0 = debugprofilestop and debugprofilestop() or nil
    local function overBudget()
        if not t0 then return false end
        return (debugprofilestop() - t0) > HOLD_BUDGET_MS
    end

    local best, bestWorst, bestSeen
    -- THE SAME THREE, RESTRICTED TO SPOTS OUTSIDE ENEMY MELEE.
    --
    -- Owner, 2026-09-05: "if both team are split far apart the teather pulls me
    -- to the centre of them, which sometimes lands me directly in range of
    -- enemies and the enemy mele teams."
    --
    -- Exactly right, and this is where it happened: consider() ranked candidates
    -- on team COVERAGE alone (and, in cover mode, on how many enemies could see
    -- the spot). Enemy DISTANCE was never a term. With the team split, the
    -- tightest-coverage point is the midpoint between them -- which is where the
    -- enemy melee is standing.
    --
    -- MELEE_FLOOR already existed as the "HARD REJECT for a GOAL" radius and was
    -- simply never applied here. It is a PREFERENCE rather than a rejection: if
    -- no spot outside the floor exists (a small arena, or enemies spread across
    -- every candidate) we still return the best unsafe one, because refusing to
    -- produce a hold point at all means the healer stops moving entirely -- the
    -- refuse-to-move failure this project keeps re-learning.
    local bestSafe, bestSafeWorst, bestSafeSeen
    local target = HEAL_RANGE - 4

    -- HEAL FROM COVER (owner 2026-09-02, from the arena logging: staying in the
    -- OPEN -- foesSeeMe=3/3 -- lost; the win is LoS to team + no LoS to enemies).
    -- When Lidar is up and the toggle is on, score every candidate by how many
    -- ENEMIES can see it (fewer = better, 0 = fully behind cover), and require it
    -- to still see enough of the TEAM to heal. Coverage (worst distance) becomes
    -- the tiebreak. Falls back to pure coverage when Lidar is down / toggle off.
    local Lidar = AA.Lidar
    local cover = Lidar and Lidar.LosBlocked and Lidar.Available and Lidar:Available()
        and not (AA.Config and AA.Config:Get("arenapvp.healFromCover", true) == false)

    local function remember(x, y, z)
        holdCache.at, holdCache.cx, holdCache.cy = tnow, cx, cy
        holdCache.x, holdCache.y, holdCache.z = x, y, z
        holdKeep = { x = x, y = y, z = z, at = tnow }

        -- WHY THIS SPOT. The owner's report is that the tether parks him in the
        -- enemy melee, and the log recorded the destination without any of the
        -- danger context that would prove or disprove it. Now it names the
        -- nearest foe and how many are within 10y of the CHOSEN point, plus
        -- whether it had to fall back to an unsafe one.
        --
        -- THROTTLED, and deliberately so. remember() runs on every recompute --
        -- up to twice a second -- and an unthrottled rich line here is exactly
        -- the mistake that produced 678 identical slow-tick warnings. One line
        -- per HOLD_LOG_EVERY seconds, and only when the point actually moved.
        local hl = self._holdLog
        if not hl then hl = { at = 0, x = nil, y = nil }; self._holdLog = hl end
        local moved = (not hl.x)
            or ((hl.x - x) * (hl.x - x) + (hl.y - y) * (hl.y - y)) > (HOLD_MOVE * HOLD_MOVE)
        if moved and (tnow - hl.at) >= HOLD_LOG_EVERY then
            hl.at, hl.x, hl.y = tnow, x, y
            pcall(function()
                local A = AA.Arena
                if not (A and A.NearestEnemyTo) then return end
                local nearest = A.NearestEnemyTo(x, y, z)
                local n = A.EnemiesAround(x, y, z, MELEE_FLOOR)
                AA.Log:Debug(LOG, "hold point (%.0f,%.0f) safe=%s nearestFoe=%s within%dy=%d",
                    x, y, tostring(bestSafe ~= nil),
                    nearest and string.format("%.1f", nearest) or "?",
                    MELEE_FLOOR, n)
            end)
        end
        return x, y, z
    end

    local function consider(x, y, z)
        local vx, vy, vz = self:_validateDest(x, y, z)
        if not vx then return false end
        -- Pure 2D against an array we already hold: no engine reads, no traces,
        -- so this costs nothing on a path with a 6ms ceiling.
        local safe = not inMeleeOfFoe(vx, vy, foes)
        local worst, allyLos = 0, 0
        for _, f in ipairs(friends) do
            local dx, dy = f.x - vx, f.y - vy
            local d = (dx * dx + dy * dy) ^ 0.5
            if d > worst then worst = d end
            if cover and not Lidar:LosBlocked(vx, vy, vz, f.x, f.y, f.z or vz) then allyLos = allyLos + 1 end
        end

        if not cover then
            -- Original behaviour: best = tightest team coverage.
            if not bestWorst or worst < bestWorst then
                bestWorst, best = worst, { x = vx, y = vy, z = vz, worst = worst, safe = safe }
            end
            if safe and (not bestSafeWorst or worst < bestSafeWorst) then
                bestSafeWorst, bestSafe = worst, { x = vx, y = vy, z = vz, worst = worst, safe = safe }
            end
            -- Stop early only on a SAFE spot. Stopping on an unsafe one is how
            -- the sweep used to settle into the enemy melee and never look at
            -- the rings further out.
            return safe and worst <= target
        end

        -- COVER MODE. Must be able to heal from here -- LoS to at least half the
        -- team; a spot hidden from everyone including our own allies is useless.
        if allyLos * 2 < #friends then return false end
        local seen = 0
        for _, e in ipairs(foes) do
            if not Lidar:LosBlocked(vx, vy, vz, e.x, e.y, e.z or vz) then seen = seen + 1 end
        end
        -- Rank: FEWEST enemies-that-see first, then tightest team coverage.
        if (not best) or seen < bestSeen or (seen == bestSeen and worst < bestWorst) then
            bestSeen, bestWorst, best = seen, worst, { x = vx, y = vy, z = vz, worst = worst, safe = safe, seen = seen }
        end
        if safe and ((not bestSafe) or seen < bestSafeSeen
            or (seen == bestSafeSeen and worst < bestSafeWorst)) then
            bestSafeSeen, bestSafeWorst, bestSafe = seen, worst,
                { x = vx, y = vy, z = vz, worst = worst, safe = safe, seen = seen }
        end
        -- Perfect spot: outside melee, hidden from every enemy, covers the team.
        return safe and seen == 0 and worst <= target
    end

    -- The kept point, scored as consider() scores a candidate minus the
    -- validation (see HYSTERESIS above, and holdHysteresis).
    local function hysteresis(p) return holdHysteresis(self, p, holdKeep, friends, foes) end

    -- Outside-melee wins whenever one exists; otherwise the old answer stands.
    -- Then the kept point, unless that answer is clearly better.
    local function pick() return hysteresis(bestSafe or best) end

    if consider(cx, cy, cz) then
        local p = pick()
        if p then return remember(p.x, p.y, p.z) end
    end
    for _, r in ipairs(HOLD_RINGS) do
        for _, d in ipairs(HOLD_DIRS) do
            if overBudget() then
                -- Out of time. Cache whatever we have so the next tick does not
                -- immediately re-enter the same sweep and spend the budget again.
                local p = pick()
                if p then return remember(p.x, p.y, p.z) end
                holdCache.at, holdCache.cx, holdCache.cy = tnow, cx, cy
                holdCache.x, holdCache.y, holdCache.z = nil, nil, nil
                return nil
            end
            if consider(cx + d[1] * r, cy + d[2] * r, cz) then
                local p = pick()
                if p then return remember(p.x, p.y, p.z) end
            end
        end
    end
    local p = pick()
    if p then
        if not bestSafe then
            -- Worth knowing: every candidate was inside enemy melee, so the
            -- healer is being parked somewhere it will be hit. Usually means the
            -- team is split around the enemy, which is the case the owner
            -- reported.
            AA.Log:Debug(LOG, "hold point: no spot outside %dy of a foe -- using the best unsafe one",
                MELEE_FLOOR)
        end
        return remember(p.x, p.y, p.z)
    end
    -- Cache the failure too: without this, "nothing standable here" re-runs the
    -- whole sweep every tick, which is the worst case paying full price.
    holdCache.at, holdCache.cx, holdCache.cy = tnow, cx, cy
    holdCache.x, holdCache.y, holdCache.z = nil, nil, nil
    return nil
end

-- === THE HEALER BAND (arena healer positioning, spec 2026-10-26) ==========
--
-- Owner 2026-10-26, Holy and Disc in Solo Shuffle: "it was running into the
-- enemy team and standing with all the dps, not standing back like a healer
-- should, no LOS covers". _teamHoldPoint answers "where covers the team best";
-- the band answers the healer's real question: the spot FURTHEST from the
-- nearest enemy (melee AND casters/hunters -- both are threats) under the HARD
-- constraint that every living ally stays healable from it.
--
--   healable = within profile.healRange - ALLY_MARGIN_YD in 3D, with Lidar LoS.
--
-- Ranking, in order: nearest-foe distance (bucketed to BAND_BUCKET_YD, so a
-- yard of noise never outranks cover), then a LoS blocker within COVER_NEAR_YD
-- on the line to the nearest foe, then the tightest worst-ally distance.
--
-- A PURE SEARCH: it issues no move and does not check healerBandPath() --
-- gating is MaintainHealPosition's (Task 4). It returns nil only when it
-- CANNOT TELL (no Lidar, no profile, no allies, no player position): a nil is
-- a question, never "there is no spot". When it can tell, it always answers,
-- relaxing in this order rather than refusing to move (the refuse-to-move
-- failure this project keeps re-learning):
--   relaxed = "enemy" -- Disc only: no in-range spot reaches a foe, so keep
--                        the allies and drop Atonement's enemy need;
--   relaxed = "split" -- no spot reaches every ally: the most urgent ally in
--                        range + LoS, and as many others as possible.
--
-- COST. Candidates are pre-scored with pure 2D arithmetic and SORTED BEST
-- FIRST, then checked cheap-to-expensive (2D range, melee, _validateDest's
-- snap, region connectivity, then the ally traces last). The sort is what
-- makes the HOLD_BUDGET_MS ceiling cheap to live with: when the budget runs
-- out, what is left unchecked is the worst of the list. Every trace goes
-- through one counter, capped at BAND_MAX_TRACES independent of the clock.
local ALLY_MARGIN_YD        = 4    -- yd inside heal range, room to move (controller's call)
local COVER_NEAR_YD         = 6    -- yd: a blocker this close toward the nearest foe is cover
-- Mirrors healer_profiles.lua's PROFILE_DEFAULT_RANGE: the shortest healer
-- range, so a nil (unmeasured) profile range never puts an ally out of reach.
local PROFILE_DEFAULT_RANGE = 30
local BAND_BUCKET_YD        = 2    -- nearest-foe distances within this tie
local BAND_RING_STEP_YD     = 6    -- centroid rings at 0, 6, 12, ... < allyR
local BAND_BEHIND_FRAC      = 0.75 -- per-ally ring at allyR * this: BEHIND an ally
local BAND_MAX_TRACES       = 300  -- hard trace ceiling for one search
local BAND_SNAP_YD          = 3    -- yd: a band candidate's snap radius (see standable)
local BAND_MEMO_MAX         = 512  -- standable memo entries before it is cleared
local BAND_MEMO_S           = 30   -- seconds a memoised terrain answer is trusted

-- === STANDABLE MEMO, ACROSS TICKS =========================================
--
-- MEASURED (see _teamHoldPoint's HARD TIME BUDGET note): a snap HIT is ~3 ms
-- and a MISS spirals to ~128 lookups. The best-first sort puts the furthest
-- spots first -- the likeliest misses -- so one miss can spend the whole
-- HOLD_BUDGET_MS on candidate 1. Terrain does not move, so the snap answer for
-- a spot (rounded to the yard) is kept across ticks: the next search skips it
-- for free and spends its budget on the candidates not yet tried. Keyed per
-- map; trusted for BAND_MEMO_S (an EZNav tile that loads late can turn a miss
-- into a hit); cleared whole at BAND_MEMO_MAX entries rather than tracking an
-- LRU on a 10 Hz path.
local bandMemo = { n = 0, map = nil, e = {} }

-- x/y to the yard, plus a coarse z band (BAND_MEMO_Z_YD): a spot on one level
-- of a multi-level arena is not the spot above or below it.
local BAND_MEMO_Z_YD = 4
local function bandMemoKey(x, y, z)
    return math.floor(x + 0.5) .. ":" .. math.floor(y + 0.5)
        .. ":" .. math.floor((z or 0) / BAND_MEMO_Z_YD + 0.5)
end

local function bandMapId()
    local ok, id = pcall(function() return (select(8, GetInstanceInfo())) end)
    if ok then return id end
    return nil
end

-- nil = not known; false = not standable; {x, y, z} = the snapped spot.
local function bandMemoGet(key, t)
    local id = bandMapId()
    if id ~= bandMemo.map then bandMemo = { n = 0, map = id, e = {} } end
    local m = bandMemo.e[key]
    if not m or (t - m.at) > BAND_MEMO_S then return nil end
    return m.v
end

local function bandMemoPut(key, v, t)
    if bandMemo.n >= BAND_MEMO_MAX then bandMemo = { n = 0, map = bandMemo.map, e = {} } end
    if not bandMemo.e[key] then bandMemo.n = bandMemo.n + 1 end
    bandMemo.e[key] = { v = v, at = t }
end
-- 12 directions round the centroid, every 30 degrees from east, counter-
-- clockwise. Exact zeros on the axes so mirror-image spots score identically.
local BAND_DIRS = {}
do
    local exact = { [0] = { 1, 0 }, [3] = { 0, 1 }, [6] = { -1, 0 }, [9] = { 0, -1 } }
    for i = 0, 11 do
        local a = i * math.pi / 6
        BAND_DIRS[#BAND_DIRS + 1] = exact[i] or { math.cos(a), math.sin(a) }
    end
end

-- The same cache idiom as holdCache (HOLD_TTL / HOLD_MOVE), but its own table:
-- a band point and a hold point answer different questions, and sharing one
-- slot would hand _teamHoldPoint a band point or the reverse. Keyed on EVERY
-- unit, not a centroid -- the band is a function of where each foe stands, and
-- one foe walking 5 yd changes the answer while leaving any centroid in place.
local bandCache = { at = -1e9 }

local function bandSnapshot(list)
    local out = {}
    for i = 1, #list do out[i] = { x = list[i].x, y = list[i].y } end
    return out
end

local function bandSameUnits(a, b)
    if not a or #a ~= #b then return false end
    local mm = HOLD_MOVE * HOLD_MOVE
    for i = 1, #b do
        local dx, dy = a[i].x - b[i].x, a[i].y - b[i].y
        if (dx * dx + dy * dy) >= mm then return false end
    end
    return true
end

-- === THREAT RANGES: NOT EVERY FOE IS AN 8-YD MELEE (2026-10-30) ==========
--
-- The band scored every foe alike -- distance, against MELEE_FLOOR -- and the
-- live Resto Shaman spent about half of each Solo Shuffle round CC'd, mostly
-- within seconds of contact. A foe's threat radius is how far its
-- crowd control reaches WITHOUT a cast bar the dodge (_breakLoSFromCast) can
-- see coming: point-blank AoE CC, and targeted CC the repo gives a range for.
-- Cast-time CC (Cyclone, Polymorph, Fear) is the dodge's job and is left out
-- -- Cyclone is "1.7 sec cast, 20 yd" (MD/retail/04-pvp/classes/druid.md:939).
--
-- NEVER INVENTED. Every number below is cited to the repo; a class with no
-- documented number has NO entry and keeps the MELEE_FLOOR default. Not in
-- the repo today, so default: Warrior Storm Bolt and Charge (warrior.md:119
-- "Ranged stun", no range), Mage Dragon's Breath / Ring of Frost (a placed
-- ring), Hunter traps, Shaman Capacitor Totem (placed), Evoker.
BotMove.THREAT_YD_BY_CLASS = {
    PRIEST      = 8,   -- Psychic Scream "8yd AoE fear", MD/retail/04-pvp/classes/priest.md:225
    MONK        = 9,   -- Leg Sweep "9 yd AoE stun", MD/retail/04-pvp/classes/monk.md:173 (also :544, :923)
    WARLOCK     = 10,  -- Howl of Terror "Instant 10yd AoE fear", MD/retail/04-pvp/classes/warlock.md:536
    DRUID       = 10,  -- Incapacitating Roar "within 10 yards", MD/retail/04-pvp/classes/druid.md:938
    PALADIN     = 10,  -- Hammer of Justice "repo range 10", MD/retail/04-pvp/classes/paladin.md:636;
                       -- Blinding Light range 10, aa/rotations/advanced/paladin/holy/<bundle>/paladin_spells.lua:33
    ROGUE       = 15,  -- Blind "Disorient, 15 yd", MD/retail/04-pvp/classes/rogue.md:949
    DEMONHUNTER = 20,  -- Imprison range 20, aa/rotations/advanced/demon_hunter/vengeance/aa-pvp/spells.lua:172
                       -- and devourer/aa-pvp/spells.lua:293 (Chaos Nova radius 8, havoc/aa-pvp/spells.lua:156)
    DEATHKNIGHT = 8,   -- Blinding Sleet range 8, aa/rotations/advanced/death_knight/blood/<bundle>/deathknight_blood_spells.lua:30
}
BotMove.THREAT_YD_BY_SPEC = {
    [250] = 20,        -- Blood DK: Asphyxiate range 20, .../death_knight/blood/<bundle>/deathknight_blood_spells.lua:26
}
BotMove.THREAT_SLOTS_S = 5   -- s the arena slot map is trusted (specs are fixed for a round)

-- arenaN token -> the threat radius in yd, or nil = not documented / cannot
-- tell (the MELEE_FLOOR default then applies). Spec and class come from
-- AA.ArenaCallout:_buildSlots -- GetArenaOpponentSpec, which answers from
-- prep on, laundered and pcall'd there -- re-read at most every
-- THREAT_SLOTS_S. The whole read, and every comparison of what it returns,
-- runs inside pcall: under taint a slot field can be a secret, and a nil is a
-- question (no threat assumed), never a throw on the movement path.
function BotMove:_foeThreatYd(tok)
    local r
    pcall(function()
        local slot = tonumber(string.match(tok, "^arena(%d)$"))
        if not slot then return end
        local c = self._threatSlots
        local t = now()
        if not c or (t - c.at) > BotMove.THREAT_SLOTS_S then
            c = { at = t, by = {} }
            self._threatSlots = c
            local AC = AA.ArenaCallout
            if AC and AC._buildSlots then
                local okS, slots = pcall(AC._buildSlots, AC)
                if okS and type(slots) == "table" then
                    for i = 1, #slots do
                        pcall(function()
                            local e = slots[i]
                            local yd = BotMove.THREAT_YD_BY_SPEC[e.specID] or BotMove.THREAT_YD_BY_CLASS[e.class]
                            if type(e.slot) == "number" and type(yd) == "number" then c.by[e.slot] = yd end
                        end)
                    end
                end
            end
        end
        r = c.by[slot]
    end)
    return r
end

-- How far foe f's threat reaches past MELEE_FLOOR (0 for an unknown or
-- melee-range foe). The band scores distance MINUS this, so a 15-yd Blind
-- rogue at 22 yd ranks like a melee at 15 -- and with no threat known the
-- score is exactly the old nearest distance.
function BotMove:_foeExtraYd(f)
    local t = type(f) == "table" and tonumber(f.threat)
    if t and t > MELEE_FLOOR then return t - MELEE_FLOOR end
    return 0
end

function BotMove:_healerBand(friends, foes, profile)
    local Lidar = AA.Lidar
    if not (profile and Lidar and Lidar.LosBlocked and Lidar.Available and Lidar:Available()) then
        return nil
    end
    friends, foes = friends or {}, foes or {}
    local nfr, nfo = #friends, #foes
    if nfr == 0 then return nil end
    local px, py, pz = playerPos()
    if not px then return nil end

    local tnow = now()
    local c = bandCache
    if (tnow - c.at) < HOLD_TTL and c.spec == profile.specId
        and bandSameUnits(c.me, { { x = px, y = py } })
        and bandSameUnits(c.friends, friends) and bandSameUnits(c.foes, foes) then
        if not c.x then return nil end
        return c.x, c.y, c.z, c.meta
    end
    -- A search the budget cut off before ANY answer is NOT cached: caching
    -- that nil for HOLD_TTL would make the next recompute walk into the same
    -- slow snaps and starve again, so live the band would almost never answer.
    -- Uncached, the next tick resumes -- the cross-tick standable memo below
    -- makes every candidate already tried cost nothing the second time.
    local starved = false
    -- Spots _bandRouteCheck rejected (no way there keeps off the foes): skipped
    -- by both passes until BAND_REJECT_S, so the search answers the NEXT-best
    -- candidate. Pruned here, so an expired reject costs nothing.
    local rej = self:_bandRejectList(tnow)
    local rejR2 = BotMove.BAND_REJECT_YD * BotMove.BAND_REJECT_YD
    local function rejected(cd)
        for i = 1, #rej do
            local dx, dy = cd.x - rej[i].x, cd.y - rej[i].y
            if dx * dx + dy * dy <= rejR2 then return true end
        end
        return false
    end
    local function remember(x, y, z, meta)
        if starved and not x then return nil end
        bandCache = { at = tnow, spec = profile.specId, me = { { x = px, y = py } },
            friends = bandSnapshot(friends), foes = bandSnapshot(foes),
            x = x, y = y, z = z, meta = meta }
        if not x then return nil end
        return x, y, z, meta
    end

    local allyR = (profile.healRange or PROFILE_DEFAULT_RANGE) - ALLY_MARGIN_YD
    local allyRR = allyR * allyR
    -- Disc's enemy reach. enemyRange is UNMEASURED today (healer_profiles.lua),
    -- so it takes the same PROFILE_DEFAULT_RANGE fallback as the heal range,
    -- for the same reason: no new number is invented here, and the measured
    -- value replaces it at Task 7.
    local needEnemy = profile.needsEnemyInRange == true and nfo > 0
    local enemyR = profile.enemyRange or PROFILE_DEFAULT_RANGE
    local enemyRR = enemyR * enemyR

    -- THE CLOCK AND THE TRACE COUNTER. Same ceiling as _teamHoldPoint, but
    -- checked before every TRACE as well as every candidate: one candidate can
    -- cost a trace per ally plus one per foe, and over-running the ceiling by
    -- a whole candidate is exactly what a ceiling is for preventing.
    local t0 = debugprofilestop and debugprofilestop() or nil
    local traces = 0
    local function overBudget()
        if starved then return true end
        if traces >= BAND_MAX_TRACES or (t0 and (debugprofilestop() - t0) > HOLD_BUDGET_MS) then
            starved = true
        end
        return starved
    end
    -- true = proven clear, false = blocked, nil = UNKNOWN (trace failed, or
    -- out of budget). Callers treat unknown as not-clear: a spot we cannot
    -- confirm heals the team is not a spot we send the healer to.
    local function clear(ax, ay, az, bx, by, bz)
        if overBudget() then return nil end
        traces = traces + 1
        local b = Lidar:LosBlocked(ax, ay, az, bx, by, bz)
        if b == nil then return nil end
        return not b
    end

    -- Team centroid (2D), at OUR feet's z for the same multi-level reason as
    -- the simple brain's centre (see MaintainHealPosition).
    local cx, cy = 0, 0
    for i = 1, nfr do cx, cy = cx + friends[i].x, cy + friends[i].y end
    cx, cy = cx / nfr, cy / nfr

    -- === CANDIDATES ======================================================
    -- Where we stand; the centroid rings out to allyR; and a ring round EACH
    -- ally at allyR * BAND_BEHIND_FRAC -- the only candidates that can sit
    -- BEHIND an ally, away from the enemy, which is where an overextended DPS
    -- leaves the healer (spec goal 1: stay at the edge of range behind them).
    local cands = {}
    local function add(x, y)
        cands[#cands + 1] = { x = x, y = y, i = #cands + 1 }
    end
    add(px, py)
    add(cx, cy)
    local r = BAND_RING_STEP_YD
    while r < allyR do
        for d = 1, #BAND_DIRS do
            add(cx + BAND_DIRS[d][1] * r, cy + BAND_DIRS[d][2] * r)
        end
        r = r + BAND_RING_STEP_YD
    end
    local behind = allyR * BAND_BEHIND_FRAC
    for i = 1, nfr do
        for d = 1, #HOLD_DIRS do
            add(friends[i].x + HOLD_DIRS[d][1] * behind, friends[i].y + HOLD_DIRS[d][2] * behind)
        end
    end

    -- === PRE-SCORE: PURE 2D, NO ENGINE READS =============================
    -- THREAT RANGES: with any foe's threat past MELEE_FLOOR, "nearest foe" is
    -- the smallest distance-minus-extra (_foeExtraYd); with none, the loop
    -- below is the old one exactly, so the ranking cannot move.
    local extra, threatOn = {}, false
    for i = 1, nfo do
        extra[i] = self:_foeExtraYd(foes[i])
        if extra[i] > 0 then threatOn = true end
    end
    for k = 1, #cands do
        local cd = cands[k]
        local m, nf = math.huge, nil
        if threatOn then
            for i = 1, nfo do
                local dx, dy = foes[i].x - cd.x, foes[i].y - cd.y
                local e = (dx * dx + dy * dy) ^ 0.5 - extra[i]
                if e < m then m, nf = e, foes[i] end
            end
            cd.minFoe = m
        else
            for i = 1, nfo do
                local dx, dy = foes[i].x - cd.x, foes[i].y - cd.y
                local dd = dx * dx + dy * dy
                if dd < m then m, nf = dd, foes[i] end
            end
            cd.minFoe = (m == math.huge) and math.huge or m ^ 0.5
        end
        cd.nearFoe = nf
        cd.bucket = (nfo > 0) and math.floor(cd.minFoe / BAND_BUCKET_YD) or 0
        cd.melee = nfo > 0 and inMeleeOfFoe(cd.x, cd.y, foes) or false
        local w, fit = 0, true
        for i = 1, nfr do
            local dx, dy = friends[i].x - cd.x, friends[i].y - cd.y
            local dd = dx * dx + dy * dy
            if dd > allyRR then fit = false end
            if dd > w then w = dd end
        end
        cd.fit2d = fit            -- 2D in range of every ally (3D is never shorter)
        -- Rounded so mirror-image spots tie exactly and the index decides.
        cd.w2d = math.floor(w ^ 0.5 * 1000 + 0.5)
        local dx, dy = cd.x - cx, cd.y - cy
        cd.dC = math.floor((dx * dx + dy * dy) ^ 0.5 * 1000 + 0.5)
    end
    -- Best first. Outside enemy melee before inside it (MELEE_FLOOR is the
    -- hard-reject radius for a goal: an in-melee spot is only ever used when no
    -- other passes); then the furthest bucket; then the tightest team coverage.
    -- With no foes there is nothing to be far from: nearest the centroid first.
    table.sort(cands, function(a, b)
        if nfo == 0 then
            if a.dC ~= b.dC then return a.dC < b.dC end
            return a.i < b.i
        end
        if a.melee ~= b.melee then return b.melee end
        if a.bucket ~= b.bucket then return a.bucket > b.bucket end
        if a.w2d ~= b.w2d then return a.w2d < b.w2d end
        return a.i < b.i
    end)
    -- The early exit's target: the best bucket a candidate that can actually
    -- reach every ally holds. cands[1] may sit out of range of an ally (where
    -- we stand now, say), and a top bucket nobody in range can hold would
    -- switch the early exit off for the whole search.
    local topBucket
    for k = 1, #cands do
        if cands[k].fit2d then topBucket = cands[k].bucket; break end
    end

    -- Standable, out of AoE, and on the player's side of every gap.
    local AN = AA.ArenaNav
    local anOn = AN and AN.IsAvailable and AN:IsAvailable()
    local reachOk = anOn and AN.RegionReachable
    -- The baked grid's own byte lookup, when a grid is resident: a cell the
    -- grid calls unwalkable is rejected with no snap at all. Only a resident
    -- grid can say NO -- with none (EZNav-only, no bake) there is no cheap
    -- answer and the snap decides, because "cannot tell" is not "a wall".
    local gridNo = anOn and AN._walk ~= nil and AN._g ~= nil
        and type(AN._walkable) == "function" and type(AN.CellOf) == "function"
    local function standable(cd)
        if cd.v == nil then
            local key = bandMemoKey(cd.x, cd.y, pz)
            local m = bandMemoGet(key, tnow)
            if m == nil then
                if gridNo then
                    local okc, walk = pcall(function() return AN:_walkable(AN:CellOf(cd.x, cd.y)) end)
                    if okc and walk == false then m = false end
                end
                if m == nil then
                    -- Terrain only (allowDanger): AoE moves, so it is checked
                    -- fresh below and never memoised. The snap radius is the
                    -- band's own, small: a band candidate is one of ~80 ring
                    -- samples, so one that is not on the floor is dropped, not
                    -- searched for -- an 8-yd spiral miss is the cost being cut.
                    local vx, vy, vz = self:_validateDest(cd.x, cd.y, pz, true, BAND_SNAP_YD)
                    m = vx and { vx, vy, vz } or false
                end
                -- ONLY with nav up. With nav down _validateDest hands the
                -- point back untouched -- "cannot tell", not "standable" --
                -- and memoised it would skip the snap and the ledge margin
                -- for BAND_MEMO_S after nav comes up: on a platform arena,
                -- the exact fall _validateDest exists to prevent.
                if anOn then bandMemoPut(key, m, tnow) end
            end
            -- _validateDest's own AoE test, both ends, as it does it.
            if m and (self:_dangerAt(cd.x, cd.y, pz) or self:_dangerAt(m[1], m[2], m[3])) then m = false end
            if m and reachOk and AN:RegionReachable(px, py, m[1], m[2]) == false then m = false end
            if m then cd.v, cd.vx, cd.vy, cd.vz = true, m[1], m[2], m[3] else cd.v = false end
        end
        return cd.v
    end
    local function dist3(cd, f)
        local dx, dy, dz = f.x - cd.vx, f.y - cd.vy, (f.z or cd.vz) - cd.vz
        return (dx * dx + dy * dy + dz * dz) ^ 0.5
    end
    -- One trace along the line to the nearest foe, COVER_NEAR_YD long (or to
    -- the foe, if nearer): blocked = a pillar or wall right beside us, between
    -- us and THAT foe. One ray toward one foe only: it says a blocker is close
    -- by, not that we are hidden from every foe.
    local function coverAt(cd)
        local f = cd.nearFoe
        if not f then return false end
        local dx, dy = f.x - cd.vx, f.y - cd.vy
        local d = (dx * dx + dy * dy) ^ 0.5
        if d < 0.1 then return false end
        local s = math.min(COVER_NEAR_YD, d) / d
        local ok = clear(cd.vx, cd.vy, cd.vz, cd.vx + dx * s, cd.vy + dy * s,
            cd.vz + ((f.z or cd.vz) - cd.vz) * s)
        return ok == false
    end
    local function metaOf(cd, cover, worst, relaxed)
        return { minFoe = cd.minFoe, cover = cover, worstAlly = worst, relaxed = relaxed }
    end

    -- === MAIN PASS: EVERY ALLY HEALABLE ==================================
    local best, relaxedEnemy
    for k = 1, #cands do
        local cd = cands[k]
        if overBudget() then break end
        -- Sorted best-first: once a candidate falls below the best's bucket,
        -- or into melee with an answer in hand, nothing later can win.
        if best and (cd.melee or cd.bucket < best.cd.bucket) then break end
        if relaxedEnemy and cd.melee then break end
        if cd.fit2d and not rejected(cd) and standable(cd) then
            local worst, ok = 0, true
            for i = 1, nfr do
                local d = dist3(cd, friends[i])
                if d > allyR then ok = false; break end
                if d > worst then worst = d end
            end
            -- The expensive part, last: LoS to every ally.
            if ok then
                for i = 1, nfr do
                    local f = friends[i]
                    if not clear(cd.vx, cd.vy, cd.vz, f.x, f.y, f.z or cd.vz) then ok = false; break end
                end
            end
            if ok and needEnemy then
                local reach = false
                for i = 1, nfo do
                    local e = foes[i]
                    local dx, dy, dz = e.x - cd.vx, e.y - cd.vy, (e.z or cd.vz) - cd.vz
                    if (dx * dx + dy * dy + dz * dz) <= enemyRR
                        and clear(cd.vx, cd.vy, cd.vz, e.x, e.y, e.z or cd.vz) then
                        reach = true; break
                    end
                end
                if not reach then
                    -- Sorted, so the first such spot is the furthest one.
                    if not relaxedEnemy and not starved then relaxedEnemy = { cd = cd, worst = worst } end
                    ok = false
                end
            end
            if ok and not starved then
                local cover = coverAt(cd)
                local better = (not best) or cd.bucket > best.cd.bucket
                    or (cd.bucket == best.cd.bucket and cover and not best.cover)
                    or (cd.bucket == best.cd.bucket and cover == best.cover and worst < best.worst)
                if better then best = { cd = cd, cover = cover, worst = worst } end
                -- Nothing beats the top bucket with cover; with no foes the
                -- first spot nearest the centroid IS the answer.
                if nfo == 0 or (cover and cd.bucket == topBucket) then break end
            end
        end
    end
    if best then
        return remember(best.cd.vx, best.cd.vy, best.cd.vz, metaOf(best.cd, best.cover, best.worst, nil))
    end
    if relaxedEnemy then
        local cd = relaxedEnemy.cd
        return remember(cd.vx, cd.vy, cd.vz, metaOf(cd, coverAt(cd), relaxedEnemy.worst, "enemy"))
    end

    -- === SPLIT FALLBACK: NO SPOT HEALS EVERYONE ==========================
    --
    -- The team is wider than one spot can cover. Anchor on the ally who needs
    -- healing MOST (the same reasoning as the simple brain's split-team block)
    -- and, among spots with them in range + LoS, cover as many others as
    -- possible. _mostUrgentAlly reading nil (secret HP) leaves no anchor: then
    -- it is simply "as many allies as possible".
    -- excludeSelf: the anchor is the most urgent OTHER ally. We heal ourselves
    -- from anywhere, so the healer being lowest must not cost the team its anchor.
    local urgent = self:_mostUrgentAlly(true)
    if urgent and not urgent.x then urgent = nil end
    local split
    for k = 1, #cands do
        local cd = cands[k]
        if overBudget() then break end
        if split and cd.melee then break end
        local near = true
        if urgent then
            local dx, dy = urgent.x - cd.x, urgent.y - cd.y
            near = (dx * dx + dy * dy) <= allyRR
        end
        if near and not rejected(cd) and standable(cd) then
            local ok = true
            if urgent then
                ok = dist3(cd, urgent) <= allyR
                    and clear(cd.vx, cd.vy, cd.vz, urgent.x, urgent.y, urgent.z or cd.vz) == true
            end
            if ok and not starved then
                local n, worst = 0, 0
                for i = 1, nfr do
                    local f = friends[i]
                    local d = dist3(cd, f)
                    if d > worst then worst = d end
                    if d <= allyR and clear(cd.vx, cd.vy, cd.vz, f.x, f.y, f.z or cd.vz) then n = n + 1 end
                end
                if not starved and ((not split) or n > split.n
                    or (n == split.n and cd.bucket > split.cd.bucket)) then
                    split = { cd = cd, n = n, worst = worst }
                end
            end
        end
    end
    if split then
        local cd = split.cd
        return remember(cd.vx, cd.vy, cd.vz, metaOf(cd, coverAt(cd), split.worst, "split"))
    end
    -- Nothing standable, or out of budget before the first answer. Cached too,
    -- so the next tick does not pay the whole sweep again for the same nothing.
    return remember(nil)
end

-- === THE BAND DRIVES MaintainHealPosition (spec 2026-10-26, Task 4) =======
--
-- On the healer path (healerBandPath: retail, arena, HEALER), with the
-- arenapvp.healerBand toggle on and Lidar able to trace, the simple brain's
-- goal comes from _healerBand instead of the DPS centroid. Off it, every
-- line of the old path runs exactly as before. No Lidar = the band cannot
-- check a single ally line, so it cannot tell -- and cannot-tell runs the
-- old path, never a band guess.
--
-- Scoped in a do-block: its helpers are locals of nothing but _bandHoldStep,
-- and bot_move.lua's main chunk is near Lua 5.1's 200-local ceiling (197
-- file-level locals after this, measured 2026-10-27 with luac -p: 4 more and
-- the file stops compiling).
do
function BotMove:_bandActive()
    if not healerBandPath() then return false end
    if AA.Config and AA.Config:Get("arenapvp.healerBand", true) == false then return false end
    local Lidar = AA.Lidar
    local ok, on = pcall(function()
        return Lidar and Lidar.LosBlocked and Lidar.Available and Lidar:Available()
    end)
    return (ok and on) and true or false
end

-- The band's HARD FILTER for a spot the band did not just search: where we
-- stand (the park test), the kept goal (hysteresis), and the band's own pick
-- when it may have come out of bandCache. The cache tolerates 3 yd of unit
-- drift and compares 2D only, so for up to HOLD_TTL a cached pick can have
-- lost LoS to an ally that walked behind a pillar -- this re-traces every
-- time we are about to stand on, or steer at, a spot.
--
--   every live ally within ctx.allyR in 3D, with Lidar LoS PROVEN clear (a
--   nil trace is a question, not a yes); Disc also one foe within
--   ctx.enemyR with LoS; and no live ground AoE on the spot.
--
-- relaxed = "split" checks only what the split pass promised: the most
-- urgent ally (or, unreadable, any one ally). relaxed = "enemy" drops Disc's
-- enemy need, as the band did. Cost: at most one trace per ally (two in a
-- 3v3), plus Disc's foe traces -- against the band search's 300-trace ceiling.
local function bandSpotOk(self, x, y, z, friends, foes, ctx, relaxed)
    if self:_dangerAt(x, y, z) then return false end
    local Lidar = AA.Lidar
    local rr = ctx.allyR * ctx.allyR
    local function heals(f)
        local dx, dy, dz = f.x - x, f.y - y, (f.z or z) - z
        if (dx * dx + dy * dy + dz * dz) > rr then return false end
        return Lidar:LosBlocked(x, y, z, f.x, f.y, f.z or z) == false
    end
    if relaxed == "split" then
        if ctx.urgent then return heals(ctx.urgent) end
        for i = 1, #friends do
            if heals(friends[i]) then return true end
        end
        return false
    end
    for i = 1, #friends do
        if not heals(friends[i]) then return false end
    end
    if ctx.needEnemy and relaxed ~= "enemy" and #foes > 0 then
        local er = ctx.enemyR * ctx.enemyR
        for i = 1, #foes do
            local e = foes[i]
            local dx, dy, dz = e.x - x, e.y - y, (e.z or z) - z
            if (dx * dx + dy * dy + dz * dz) <= er
                and Lidar:LosBlocked(x, y, z, e.x, e.y, e.z or z) == false then
                return true
            end
        end
        return false
    end
    return true
end

-- === ROUTE SAFETY: THE WAY TO A SPOT MUST KEEP OFF THE FOES (2026-10-30) ===
--
-- Live, Resto Shaman in Solo Shuffle vs Fire Mage / Fury Warrior / MW Monk:
-- a hold goal 32 yd away walked the healer from 27 yd to 12 yd of a foe, and
-- it spent about half of each round crowd-controlled, mostly within seconds
-- of contact. bandSpotOk validates the SPOT; the way there was a straight
-- Chase, or an ArenaNav route planned with no idea where the enemy stood, so
-- a safe spot on the far side of the enemy team was reached through them.
--
-- _bandRouteCheck(px, py, pz, x, y, z, foes) ->
--   "line"    -- the straight line keeps off every foe: Chase, as before.
--               Pure 2D arithmetic, no trace, no search -- the common case.
--   "route"   -- it does not, but ArenaNav found a route WITH foe avoidance
--               (PathTo opts.avoid) that does: walk that, with the same
--               avoid list (self._routeAvoid -> _steerTo -> MoveTo).
--   "pending" -- that route is still being searched (sliced A*): hold. A
--               search pending past ROUTE_PEND_S for one goal counts as no.
--   false     -- no way there keeps off the foes (or no grid to route round
--               them with): the caller rejects the spot and holds.
--
-- "KEEPS OFF" a foe: the way never comes nearer to it than
-- min(ROUTE_FOE_YD, where we stand now - ROUTE_SLACK_YD). ROUTE_FOE_YD is
-- MELEE_FLOOR -- the band's own hard radius for a goal. The min is what lets
-- a healer with a melee already on it move at all: it may walk AWAY, it may
-- not walk closer (a kite past the melee is exactly the walk this stops).
--
-- COST. The line test is a few multiplications a foe. A route search is
-- PathTo's own sliced budget (PATH_SLICE_MS a call, PATH_TOTAL_MS a search),
-- at most once a tick, and its verdict is memoised for HOLD_TTL while the
-- goal, we and every foe stay within the band cache's tolerances
-- (bandSameUnits) -- and ArenaNav keeps the finished route, so Steering's
-- MoveTo for the same move gets it without a second search.
--
-- Module fields, not file locals: the main chunk is at 199 of 200.
BotMove.ROUTE_FOE_YD    = MELEE_FLOOR  -- 8 yd
BotMove.ROUTE_SLACK_YD  = 1.0          -- yd: "no closer than now" tolerance
BotMove.ROUTE_PEND_S    = 1.0          -- s a route search may stay pending for one goal
BotMove.BAND_REJECT_S   = 1.5          -- s a rejected spot is skipped (foes move; it may come good)
BotMove.BAND_REJECT_YD  = 3            -- yd: candidates this near a rejected spot are skipped too
BotMove.BAND_REJECT_MAX = 8            -- rejects remembered at once, oldest dropped

-- The radius a way must keep from foe f.
-- max(ROUTE_FOE_YD, its threat radius): a Blind rogue's 15 yd is kept on the
-- way there too, not only at the spot.
function BotMove:_routeFoeR(f)
    local t = type(f) == "table" and tonumber(f.threat)
    if t and t > BotMove.ROUTE_FOE_YD then return t end
    return BotMove.ROUTE_FOE_YD
end

-- True when the polyline pts ({x, y} ...) keeps off every foe, judged from
-- where we stand (px, py) -- see "KEEPS OFF" above.
--
-- CAPPED AT THE DESTINATION TOO (review fix 2026-10-30, CRITICAL): the
-- band's spot rule keeps a spot out of MELEE_FLOOR only, while a foe's
-- threat radius can be 15-20 yd. Uncapped, a legal band spot 12 yd from a
-- Blind rogue failed this test by construction (its own endpoint is inside
-- 15), every candidate near the team was rejected in turn and the healer
-- held out of heal range for good -- the threat beating heal range, which the
-- relaxation order forbids. So the way need keep no further off than the
-- destination itself is (less ROUTE_SLACK_YD): it may not pass CLOSER to a
-- foe than where it ends, nor than where it starts.
function BotMove:_wayKeepsOff(pts, foes, px, py)
    local last = pts[#pts]
    for i = 1, #foes do
        local f = foes[i]
        local ndx, ndy = f.x - px, f.y - py
        local gdx, gdy = f.x - last.x, f.y - last.y
        local need = math.min(self:_routeFoeR(f), (ndx * ndx + ndy * ndy) ^ 0.5 - BotMove.ROUTE_SLACK_YD,
            (gdx * gdx + gdy * gdy) ^ 0.5 - BotMove.ROUTE_SLACK_YD)
        if need > 0 then
            local nn = need * need
            for k = 1, #pts - 1 do
                local a, b = pts[k], pts[k + 1]
                local sx, sy = b.x - a.x, b.y - a.y
                local len2 = sx * sx + sy * sy
                local t = 0
                if len2 > 1e-9 then
                    t = ((f.x - a.x) * sx + (f.y - a.y) * sy) / len2
                    if t < 0 then t = 0 elseif t > 1 then t = 1 end
                end
                local qx, qy = a.x + sx * t - f.x, a.y + sy * t - f.y
                if qx * qx + qy * qy < nn then return false end
            end
        end
    end
    return true
end

-- The foes as ArenaNav's opts.avoid wants them: hard = the radius the way
-- must keep (_routeFoeR); near = ArenaNav's own ~10 yd default, or hard
-- when that is larger.
function BotMove:_avoidList(foes)
    if not foes or #foes == 0 then return nil end
    local out = {}
    for i = 1, #foes do
        local r = self:_routeFoeR(foes[i])
        out[i] = { x = foes[i].x, y = foes[i].y, hard = r, near = (r > 10) and r or nil }
    end
    return out
end

-- The route Steering is walking for our last avoid goal, judged against
-- the foes as they stand now: "ok", "bad" (it now passes a foe -- re-plan),
-- or nil (we are not walking an avoid route to (x, y)). Review fix 2026-10-30
-- (WARNING 2): _steerTo does not re-issue a goal that moved < REISSUE_DRIFT,
-- so the route planned at the first issue was walked to the end however the
-- foes moved, while _bandRouteCheck vetted a different, fresh one. From
-- where we stand through the points still ahead -- the same test, no trace.
function BotMove:_walkedRouteState(x, y, foes, px, py)
    local S, g = AA.Steering, self._lastGoal
    if not (S and g and g.avoid and S.IsActive and S:IsActive()) then return nil end
    if ((g.x - x) ^ 2 + (g.y - y) ^ 2) > REISSUE_DRIFT * REISSUE_DRIFT then return nil end
    local pts, i = S._points, S._index
    if type(pts) ~= "table" or type(i) ~= "number" or i < 1 or i > #pts then return nil end
    local way = { { x = px, y = py } }
    for k = i, #pts do
        if not (pts[k] and pts[k].x) then return nil end
        way[#way + 1] = pts[k]
    end
    return self:_wayKeepsOff(way, foes, px, py) and "ok" or "bad"
end

-- A routed band/kite move, with the foes to avoid. When the route being
-- walked to this goal no longer keeps off them, the last goal is forgotten so
-- _steerTo issues MoveTo again (re-planned with avoidance) instead of
-- treating it as "already driving there".
function BotMove:_avoidMove(reasonKey, x, y, z, foes, px, py)
    if px and self:_walkedRouteState(x, y, foes, px, py) == "bad" then self:_dropBadRoute() end
    self._routeAvoid = self:_avoidList(foes)
    local ok, moved = pcall(self._moveFor, self, reasonKey, x, y, z)
    self._routeAvoid = nil
    if not ok then error(moved, 0) end
    return moved
end

-- A walked route that now crosses a foe: STOP walking it, then forget the
-- goal so the next move re-plans. Forgetting alone (re-review WARNING B) left
-- the old Follow running toward the foe while the re-plan was "pending" --
-- a pending MoveTo stops nothing. Steering:Stop only, not _stopSteer: that
-- also drops the CC-assist and scream picks, which a re-route is not.
function BotMove:_dropBadRoute()
    local S = AA.Steering
    if S and S.Stop then pcall(function() S:Stop() end) end
    self._lastGoal = nil
end

function BotMove:_bandRejectList(tnow)
    local list, out = self._bandRejects, {}
    if list then
        for i = 1, #list do
            if (tnow - list[i].at) < BotMove.BAND_REJECT_S then out[#out + 1] = list[i] end
        end
    end
    self._bandRejects = out
    return out
end

function BotMove:_bandReject(x, y, tnow)
    local list = self:_bandRejectList(tnow)
    if #list >= BotMove.BAND_REJECT_MAX then table.remove(list, 1) end
    list[#list + 1] = { x = x, y = y, at = tnow }
    AA.Log:Debug(LOG, "band: the way to (%.0f, %.0f) crosses the enemy -- spot rejected", x, y)
end

function BotMove:_bandRouteCheck(px, py, pz, x, y, z, foes)
    if not foes or #foes == 0 then return "line" end
    if self:_wayKeepsOff({ { x = px, y = py }, { x = x, y = y } }, foes, px, py) then return "line" end
    local AN = AA.ArenaNav
    local okA, on = pcall(function() return AN and AN.IsAvailable and AN:IsAvailable() and AN.PathTo and true end)
    if not (okA and on) then return false end
    local tnow = now()
    local m = self._routeMemo
    if m and (tnow - m.at) < HOLD_TTL
        and ((m.x - x) ^ 2 + (m.y - y) ^ 2) <= 4 and ((m.px - px) ^ 2 + (m.py - py) ^ 2) <= 4
        and bandSameUnits(m.foes, foes) then
        return m.v
    end
    local okP, pts, st = pcall(function()
        return AN:PathTo(px, py, pz, x, y, z, { avoid = self:_avoidList(foes) })
    end)
    local v
    if okP and type(pts) == "table" and #pts >= 1 then
        v = self:_wayKeepsOff(pts, foes, px, py) and "route" or false
    elseif okP and st == "pending" then
        local pd = self._routePend
        if pd and ((pd.x - x) ^ 2 + (pd.y - y) ^ 2) <= 36 and (tnow - pd.last) <= 0.5 then
            pd.last = tnow
            if (tnow - pd.since) <= BotMove.ROUTE_PEND_S then return "pending" end
            v = false
        else
            self._routePend = { x = x, y = y, since = tnow, last = tnow }
            return "pending"
        end
    else
        v = false
    end
    self._routePend = nil
    self._routeMemo = { x = x, y = y, px = px, py = py, foes = bandSnapshot(foes), v = v, at = tnow }
    return v
end

-- Nearest-foe distance (2D, as the band scores it), bucketed the band's way.
-- Threat-adjusted the same way (_foeExtraYd), so the park test compares like
-- with like against meta.minFoe.
local function bandBucketAt(x, y, foes)
    if #foes == 0 then return math.huge end
    local m = math.huge
    for i = 1, #foes do
        local dx, dy = foes[i].x - x, foes[i].y - y
        local e = (dx * dx + dy * dy) ^ 0.5 - BotMove:_foeExtraYd(foes[i])
        if e < m then m = e end
    end
    return math.floor(m / BAND_BUCKET_YD)
end

-- The band's own kept goal. NOT holdKeep: a hold point and a band point
-- answer different questions (see bandCache), and the tick falls back to the
-- hold search whenever the band cannot tell -- sharing one slot would hand
-- each the other's spot to keep.
local bandKeep = nil   -- { x, y, z, at }

-- One band decision for MaintainHealPosition. Returns:
--   "park"    -- where we stand is good enough: hold here;
--   {x, y, z} -- the goal to steer at (the band's pick, or the kept goal);
--   nil       -- cannot tell: no profile, or the band gave no usable pick
--                AND neither where we stand nor the kept goal passes the
--                hard filter (see fallback below): run the old path.
--
-- PARKING. Stay put when where we stand passes the hard filter and its
-- nearest-foe bucket is within ONE bucket (BAND_BUCKET_YD = 2 yd) of the
-- band's best. That margin is the whole anti-jitter: without it a foe
-- stepping a yard re-ranks two near-equal spots and the healer walks between
-- them instead of casting. No melee floor and no forward-of-team test here:
-- the bucket comparison already prices distance from every foe, and the old
-- 8/5-yd park rule exists to patch a goal search that did not.
--
-- SPLIT. _healerBand's split pass cannot tell "nothing heals everyone" from
-- "the budget ran out before the main pass found it". So a split answer is
-- never a reason to leave a spot that passes the full hard filter: that spot
-- heals EVERYONE, which no split pick can beat.
function BotMove:_bandHoldStep(friends, foes, px, py, pz)
    local profile
    pcall(function() profile = AA.HealerProfiles and AA.HealerProfiles:Current() end)
    if not profile then return nil end
    local ctx = {
        allyR = (profile.healRange or PROFILE_DEFAULT_RANGE) - ALLY_MARGIN_YD,
        needEnemy = profile.needsEnemyInRange == true,
        enemyR = profile.enemyRange or PROFILE_DEFAULT_RANGE,
    }
    local function urgentFor(meta)
        ctx.urgent = nil
        if meta.relaxed == "split" then
            local u = self:_mostUrgentAlly(true)
            if u and u.x then ctx.urgent = u end
        end
    end

    local tnow = now()

    -- NO USABLE PICK THIS TICK, BUT THE BAND IS NOT UNKNOWN. Controller
    -- ruling 2026-10-27: "nil -> old path" is for UNKNOWN only (no profile,
    -- no Lidar -- both checked before we get here). A STARVED search (the
    -- budget ran out before any answer) or a stale cached pick is not that:
    -- handing those ticks to the centroid hold point would flip the goal
    -- between two searches that answer different questions, every time the
    -- budget runs short -- route churn. So hold what we already know is good:
    -- where we stand if it passes the full hard filter, else the kept goal
    -- if it is fresh (HOLD_KEEP_S, not refreshed here, so a starved run
    -- cannot hold a spot forever) and still passes. Only with neither does
    -- the old path get the tick.
    local function fallback()
        if bandSpotOk(self, px, py, pz, friends, foes, ctx, nil) then
            bandKeep = { x = px, y = py, z = pz, at = tnow }
            return "park"
        end
        local k = bandKeep
        if k and (tnow - k.at) <= HOLD_KEEP_S
            and bandSpotOk(self, k.x, k.y, k.z, friends, foes, ctx, nil) then
            return self:_bandGuardGoal(px, py, pz, k, foes, tnow)
        end
        return nil
    end

    local x, y, z, meta = self:_healerBand(friends, foes, profile)
    if not x then
        -- Review fix 2026-10-30 (WARNING 7): when the band answers nothing
        -- because the spots near the team are REJECTED (no way there keeps
        -- off the foes), the old path's centroid Chase is the walk through
        -- them. Hold until the rejects expire (BAND_REJECT_S) instead.
        local fb = fallback()
        if fb == nil and #self:_bandRejectList(tnow) > 0 then
            self._bandHoldWhy = "holding -- the way to the band spot crosses the enemy"
            return "hold"
        end
        return fb
    end
    urgentFor(meta)
    if not bandSpotOk(self, x, y, z, friends, foes, ctx, meta.relaxed) then
        -- A cached pick that has gone stale (see bandSpotOk). Drop the cache
        -- so the NEXT tick searches fresh, and use the fallback this tick: a
        -- second full search here would cost up to 2 x HOLD_BUDGET_MS in one
        -- tick (plus _teamHoldPoint's if that one starved too).
        bandCache = { at = -1e9 }
        return fallback()
    end

    local split = meta.relaxed == "split"
    -- Disc with no spot reaching a foe: the band dropped the enemy need, so
    -- the park and keep tests must too, or Disc in that state never parks.
    local relaxedKeep = (meta.relaxed == "enemy") and "enemy" or nil
    local best = (#foes == 0) and math.huge or math.floor(meta.minFoe / BAND_BUCKET_YD)
    local function keeps(k)
        if not bandSpotOk(self, k.x, k.y, k.z, friends, foes, ctx, relaxedKeep) then return false end
        if split then return true end
        return bandBucketAt(k.x, k.y, foes) >= best - 1
    end

    if keeps({ x = px, y = py, z = pz }) then
        bandKeep = { x = px, y = py, z = pz, at = tnow }
        return "park"
    end
    -- The kept goal, through the shared hysteresis (expiry, same spot, AoE,
    -- melee floor), scored by keeps().
    local p = { x = x, y = y, z = z, safe = not inMeleeOfFoe(x, y, foes), keeps = keeps }
    local g = holdHysteresis(self, p, bandKeep, friends, foes)
    local r = self:_bandGuardGoal(px, py, pz, g, foes, tnow)
    if type(r) == "table" then bandKeep = { x = g.x, y = g.y, z = g.z, at = tnow } end
    return r
end

-- The route guard on a goal _bandHoldStep is about to hand back: the goal
-- (with .route = true when only a foe-avoiding route keeps off them), or
-- "hold". A goal no way keeps off the foes to is REJECTED -- the next search
-- skips it and answers the next-best candidate -- and the band cache and a
-- kept goal there are dropped. Holding one tick costs a step; walking through
-- the enemy team cost half of every round live. self._bandHoldWhy says which.
function BotMove:_bandGuardGoal(px, py, pz, g, foes, tnow)
    local rc = self:_bandRouteCheck(px, py, pz, g.x, g.y, g.z, foes)
    if rc == "line" or rc == "route" then
        return { x = g.x, y = g.y, z = g.z, route = (rc == "route") or nil }
    end
    -- PENDING WHILE ALREADY WALKING A ROUTE THERE (review fix, WARNING 5):
    -- on a long detour we outrun the route memo and ArenaNav's cache every
    -- ~0.5 s, and a re-check that needs a second slice answered "pending" ->
    -- hold -> stop, every half second. If the route Steering is walking to
    -- this goal still keeps off the foes as they stand NOW, keep walking it.
    if rc == "pending" and self:_walkedRouteState(g.x, g.y, foes, px, py) == "ok" then
        return { x = g.x, y = g.y, z = g.z, route = true }
    end
    if rc == "pending" then
        self._bandHoldWhy = "holding -- routing round the enemy"
        return "hold"
    end
    self:_bandReject(g.x, g.y, tnow)
    bandCache = { at = -1e9 }
    local k = bandKeep
    if k and ((k.x - g.x) ^ 2 + (k.y - g.y) ^ 2) <= 1 then bandKeep = nil end
    self._bandHoldWhy = "holding -- the way to the band spot crosses the enemy"
    return "hold"
end

-- === THE KITE'S GOAL ON THE BAND PATH (spec 2026-10-26, Task 6) ===========
--
-- _retreatFromMelee off the band path takes _backOffSpot's SMALLEST step
-- that clears MELEE_FLOOR + 2 of the one melee on us. That clears the melee
-- and nothing else: it can step toward their caster, or out from behind the
-- pillar the band had us at, and the next MaintainHealPosition tick walks
-- straight back. Here the kite goes where MaintainHealPosition would go
-- anyway -- the band's pick, the spot furthest from EVERY foe that still
-- heals every ally -- so the kite and the hold agree on one goal.
--
-- THE ATTACKER IS THE NEAREST THREAT BY CONSTRUCTION. It is inside
-- FLOOR_PARK (5 yd) of us, and the band scores every candidate by its
-- nearest foe, so no weighting knob is needed -- it only has to be IN the
-- list. The foes are built exactly as MaintainHealPosition builds them
-- (arena1-5, players only), so the common case is the same list and the
-- band's 0.5 s cache serves both callers. The attacker is appended only if
-- it is a player the list does not already hold (an arena token whose read
-- failed this tick, so the list is short of the bracket): a melee PET stays out, per the owner's "do not run
-- away from enemy pets" (see MaintainHealPosition's foe list).
--
-- Returns x, y, z, meta, or nil = "kite the old way": no profile, nothing
-- to heal, the band cannot tell, the pick is under 3 yd away (the brief's
-- rule: a shuffle that small is the old back-off's job), the pick is still
-- inside a foe's MELEE_FLOOR, or a cached pick fails the hard filter
-- (bandSpotOk, as _bandHoldStep re-checks it).
--
-- THE ATTACKER IS APPENDED ONLY WHEN THE LIST IS SHORT. When arena1-5 hold
-- the whole bracket, the attacker is one of them already, the list is
-- identical to MaintainHealPosition's and the two share one cached search.
-- The band's friends and foes, built exactly as MaintainHealPosition builds
-- them (party1-4; arena1-5 players with their threat), plus the attacker
-- when the arena list is short of the bracket (see _bandKiteSpot). nil when
-- no ally is readable. Shared by _bandKiteSpot and _pillarKiteSpot so both
-- hand the band the same list -- one cached search serves the tick.
function BotMove:_bandUnits(attacker, pz)
    local friends, foes = {}, {}
    for _, tok in ipairs(FRIENDLY_TOKENS) do
        local alive = UnitExists and UnitExists(tok)
            and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost(tok))
        if alive then
            local fx, fy, fz = unitPos(tok)
            if fx then friends[#friends + 1] = { x = fx, y = fy, z = fz } end
        end
    end
    if #friends == 0 then return nil end
    for _, tok in ipairs(ENEMY_TOKENS) do
        local live = UnitExists and UnitExists(tok)
            and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost(tok))
        local isPlayer = (not UnitIsPlayer) or UnitIsPlayer(tok)
        if live and isPlayer then
            local ex, ey, ez = unitPos(tok)
            if ex then foes[#foes + 1] = { x = ex, y = ey, z = ez, threat = self:_foeThreatYd(tok) } end
        end
    end
    -- The bracket: GetNumArenaOpponents (measured steady at 3 through a 3v3
    -- while the arenaN tokens flickered -- see the note in the arena
    -- sampler), else our own group size, else the token count. A FULL list
    -- already holds every enemy player, so appending would only change the
    -- band's cache key and cost MaintainHealPosition a second search.
    local bracket
    pcall(function()
        local n = GetNumArenaOpponents and GetNumArenaOpponents()
        if AA.UnwrapNum then n = AA.UnwrapNum(n) end
        if type(n) == "number" and n > 0 then bracket = n end
    end)
    if not bracket then
        pcall(function()
            local n = GetNumGroupMembers and GetNumGroupMembers()
            if AA.UnwrapNum then n = AA.UnwrapNum(n) end
            if type(n) == "number" and n > 0 then bracket = n end
        end)
    end
    bracket = bracket or #ENEMY_TOKENS
    local isPl = false
    pcall(function() isPl = attacker.player and true or false end)
    local ax, ay, az = unitPos(attacker)
    if ax and isPl and #foes < bracket then
        local have = false
        for i = 1, #foes do
            local dx, dy = foes[i].x - ax, foes[i].y - ay
            if (dx * dx + dy * dy) < 1 then have = true; break end
        end
        if not have then foes[#foes + 1] = { x = ax, y = ay, z = az or pz } end
    end

    return friends, foes
end

function BotMove:_bandKiteSpot(attacker)
    local profile
    pcall(function() profile = AA.HealerProfiles and AA.HealerProfiles:Current() end)
    if not profile then return nil end
    local px, py, pz = playerPos()
    if not px then return nil end

    local friends, foes = self:_bandUnits(attacker, pz)
    if not friends then return nil end

    local x, y, z, meta = self:_healerBand(friends, foes, profile)
    if not x then return nil end
    local dx, dy = x - px, y - py
    if (dx * dx + dy * dy) < 3 * 3 then return nil end
    if inMeleeOfFoe(x, y, foes) then return nil end

    local ctx = {
        allyR = (profile.healRange or PROFILE_DEFAULT_RANGE) - ALLY_MARGIN_YD,
        needEnemy = profile.needsEnemyInRange == true,
        enemyR = profile.enemyRange or PROFILE_DEFAULT_RANGE,
    }
    if meta and meta.relaxed == "split" then
        local u = self:_mostUrgentAlly(true)
        if u and u.x then ctx.urgent = u end
    end
    -- A stale cached pick: kite the old way this tick. The cache is NOT
    -- dropped here -- _bandHoldStep's own stale check does that, so the kite
    -- never forces a second search into the tick it shares with it.
    if not bandSpotOk(self, x, y, z, friends, foes, ctx, meta and meta.relaxed) then
        return nil
    end
    -- ROUTE SAFETY: a kite across a foe is the walk _bandRouteCheck exists
    -- to stop. Anything but a way that keeps off them kites the old way.
    local rc = self:_bandRouteCheck(px, py, pz, x, y, z, foes)
    if rc ~= "line" and rc ~= "route" then return nil end
    return x, y, z, meta, foes
end
-- === PILLAR KITING UNDER MELEE PRESSURE (2026-10-30) ======================
--
-- The band kite (_bandKiteSpot) walks to the band pick -- the spot furthest
-- from every foe -- once, usually in the open, and a melee simply follows:
-- live, the Resto Shaman spent about half of each round CC'd, mostly within
-- seconds of contact. The answer a human plays is the pillar: stand where the
-- melee cannot see you, keep the team in sight, and step round again when
-- the melee comes round.
--
-- _pillarKiteSpot(attacker) -> x, y, z, held, foes | nil
--   held = true: where we stand is hidden from the attacker and still heals
--   the team -- hold. Otherwise x, y, z is the spot to kite to. nil = no
--   pillar answer; the band kite and then the old back-off run as before.
--
-- REUSE, NOT A PARALLEL SYSTEM. The search is FindCoverSpot's ring scan
-- round US, nearest-first, keeping spots hidden from the melee and walkable
-- straight from us (so the nearest blocker between it and us),
-- with an accept test that holds a spot to the band's own rules: standable
-- and out of AoE (_validateDest), still hidden after the snap, outside every
-- OTHER foe's MELEE_FLOOR (the attacker is behind the pillar by definition),
-- every ally in heal range + LoS by bandSpotOk under the band's current
-- relaxation (split keeps only the urgent ally -- heal range is never traded
-- for cover), and a way there that keeps off the foes (_bandRouteCheck).
--
-- HYSTERESIS. A spot is committed (self._pillarKite) and kept, with no new
-- search, while it stays hidden from the attacker and passes the accept
-- rules; it is dropped the moment the melee can see it (it came round:
-- re-pick) or after PILLAR_KEEP_S without reaching it (steering could not).
-- Reaching it refreshes the clock. A fresh search runs at most once per
-- LOS_SEARCH_TTL, as _breakLoSFromCast's does.
--
-- COST. One trace to test the commitment, plus bandSpotOk's (one per ally).
-- A search is FindCoverSpot's up to 120 LoS traces plus at most
-- PILLAR_MAX_ACCEPT accept tests (each a snap, ~3 traces, a 2D route test),
-- throttled as above. None of it runs while we cast with nothing committed:
-- the kite reason may not move us then anyway.
--
-- NEVER CANCELS A CAST: the caller moves with reason `kite`
-- (interruptCast = false), so _moveGated holds until the heal lands.
BotMove.PILLAR_KEEP_S     = 4.0  -- s a commitment we have not reached is kept
BotMove.PILLAR_MAX_ACCEPT = 4    -- accept tests per cover search; then the ring scan stops
BotMove.PILLAR_SEARCH_S   = 0.5  -- s between cover searches with nothing committed
BotMove.PILLAR_AT_YD      = 1.5  -- yd: "at the spot" (BAND_BUCKET_YD * 0.75, the band's stop radius)

function BotMove:_pillarKiteSpot(attacker)
    local Lidar = AA.Lidar
    if not (Lidar and Lidar.LosBlocked) then return nil end
    if AA.Config and AA.Config:Get("arenapvp.healFromCover", true) == false then return nil end
    local profile
    pcall(function() profile = AA.HealerProfiles and AA.HealerProfiles:Current() end)
    if not profile then return nil end
    local px, py, pz = playerPos()
    if not px then return nil end
    local ex, ey, ez = unitPos(attacker)
    if not ex then return nil end
    ez = ez or pz
    local friends, foes = self:_bandUnits(attacker, pz)
    if not friends then return nil end
    -- Every foe but the attacker (its own entry sits on its position).
    local others = {}
    for i = 1, #foes do
        local dx, dy = foes[i].x - ex, foes[i].y - ey
        if (dx * dx + dy * dy) >= 1 then others[#others + 1] = foes[i] end
    end
    -- The band's current relaxation (cached search: the same list as the
    -- band kite's), so cover never asks for more of the team than the band
    -- could give -- nor less.
    local _, _, _, meta = self:_healerBand(friends, foes, profile)
    local relaxed = meta and meta.relaxed
    local ctx = {
        allyR = (profile.healRange or PROFILE_DEFAULT_RANGE) - ALLY_MARGIN_YD,
        needEnemy = profile.needsEnemyInRange == true,
        enemyR = profile.enemyRange or PROFILE_DEFAULT_RANGE,
    }
    if relaxed == "split" then
        local u = self:_mostUrgentAlly(true)
        if u and u.x then ctx.urgent = u end
    end
    local function hidden(x, y, z)
        local okL, b = pcall(function() return Lidar:LosBlocked(ex, ey, ez, x, y, z) end)
        return okL and b == true
    end
    local function good(x, y, z)
        return not inMeleeOfFoe(x, y, others) and bandSpotOk(self, x, y, z, friends, foes, ctx, relaxed)
    end
    local tnow = now()
    local atR2 = BotMove.PILLAR_AT_YD * BotMove.PILLAR_AT_YD

    local c = self._pillarKite
    -- A commitment is re-vetted every tick: still hidden, still good, and
    -- the straight way there still keeps off the foes (pure arithmetic).
    if c and (tnow - c.at) <= BotMove.PILLAR_KEEP_S and hidden(c.x, c.y, c.z) and good(c.x, c.y, c.z)
        and self:_wayKeepsOff({ { x = px, y = py }, { x = c.x, y = c.y } }, foes, px, py) then
        if ((c.x - px) ^ 2 + (c.y - py) ^ 2) <= atR2 then
            c.at = tnow
            return px, py, pz, true, foes
        end
        return c.x, c.y, c.z, false, foes
    end
    self._pillarKite = nil
    -- Already behind cover where we stand: hold it.
    if hidden(px, py, pz) and good(px, py, pz) then
        self._pillarKite = { x = px, y = py, z = pz, at = tnow }
        return px, py, pz, true, foes
    end
    if playerCasting() then return nil end
    if self._pillarSearchAt and (tnow - self._pillarSearchAt) < BotMove.PILLAR_SEARCH_S then return nil end
    self._pillarSearchAt = tnow
    local tried = 0
    -- pcall: a throw out of the ring scan (an engine read gone secret, a
    -- missing AA.Geometry) must cost the pillar answer, never the kite.
    local okC, sx, sy, sz = pcall(self.FindCoverSpot, self, ex, ey, ez, function(cx, cy, cz)
        -- false = stop the ring scan: the accept budget is spent.
        if tried >= BotMove.PILLAR_MAX_ACCEPT then return false end
        tried = tried + 1
        local vx, vy, vz = self:_validateDest(cx, cy, cz)
        if not vx then return nil end
        if not (hidden(vx, vy, vz) and good(vx, vy, vz)) then return nil end
        -- STRAIGHT LINE ONLY (review fix, WARNING 6): a pillar spot is 4-16
        -- yd off and walkable straight by FindCoverSpot's own test; asking
        -- the A* per candidate replaced the one ArenaNav job (Steering's too)
        -- every accept, and a route needing a second slice was never taken.
        if not self:_wayKeepsOff({ { x = px, y = py }, { x = vx, y = vy } }, foes, px, py) then return nil end
        return vx, vy, vz
    end)
    if not (okC and sx) then return nil end
    self._pillarKite = { x = sx, y = sy, z = sz, at = tnow }
    AA.Log:Debug(LOG, "pillar kite: (%.0f, %.0f) is hidden from the melee, team still healable", sx, sy)
    return sx, sy, sz, false, foes
end
end -- the band do-block

-- === THE CC DODGE ON THE BAND PATH (spec 2026-10-26, Task 5) ==============
--
-- What was wrong with the old dodge, on the healer path specifically:
--   * GATE 1 skipped it whenever ANY teammate was under 80% -- in an arena,
--     most of the time. The owner's rule (decision 4) is narrower: only a
--     teammate in LETHAL danger beats the dodge. LETHAL_ALLY_PCT = 40, the
--     same floor TrinketAssist breaks CC at, so "take the CC and heal" is
--     always the case the trinket then answers.
--   * _backOffSpot accepted any spot "further than now". A 6-yd shuffle still
--     in the caster's sight counted as success and the Polymorph landed. With
--     opts.breakLosFrom a spot counts only if it is hidden from the caster or
--     beyond its spell's range.
--   * The time gate ignored OUR cast. break_los_cc may interrupt a cast, but
--     a heal is never cancelled to reposition (spec): we finish it, THEN go.
--     So the walk only counts as in time if own + travel + margin fits.
--   * The time and coverage gates applied to the cover-search spot only; the
--     back-off spot was taken on the strength of being further. Here one
--     rule covers both.
--
-- COMMIT, DO NOT RECOMPUTE. Once a dodge is chosen it is held until
-- _dodgeUntil (the cast's landing + DODGE_HOLD_S) or until the cast at us
-- ends or changes caster. Without it the LOS_SEARCH_TTL throttle would hand
-- every tick between searches to MaintainHealPosition, whose band goal
-- points back OUT from behind the pillar -- the two would alternate. When the
-- commitment lapses this returns false and the next MaintainHealPosition
-- tick takes the band goal again (test dodge_returns_to_band_after_cast).
--
-- Scoped in a do-block for the same reason as the band's: the main chunk is
-- 3 locals short of Lua 5.1's 200 ceiling.
do
local LETHAL_ALLY_PCT = 40    -- at or below: the heal beats the dodge (TrinketAssist's floor)
local DODGE_HOLD_S    = 0.3   -- s the commitment outlives the cast's landing

-- A unit's guid, laundered, or nil. _ccCastAtUs keys AA.HealerCC.from and
-- the commitment on it: engine unit tables are not guaranteed to be the
-- same table from tick to tick, a guid is.
local function guidOf(u)
    local g
    pcall(function()
        g = u.guid
        if AA.Unwrap then g = AA.Unwrap(g) end
        if type(g) ~= "string" then g = nil end
    end)
    return g
end

-- Any live teammate (party1-4, not us) at or below LETHAL_ALLY_PCT. Same
-- laundered HP read as _mostUrgentAlly, without its position requirement:
-- a lethal ally whose position we cannot read is still lethal.
--
-- UNREADABLE PARTY HP falls back to the engine group's hpa (the field the
-- old 80% gate read), laundered, for every group member that is not us.
-- If that is unreadable too the ally stays NOT lethal: an HP we cannot read
-- anywhere is a question this cannot answer, and answering it "lethal"
-- would switch the dodge off for a whole match on a read failure. That is
-- the old gate's answer to a missing hpa as well.
local function groupLethal()
    local LN = AA.Engine
    local hit = false
    pcall(function()
        local me = LN.player
        LN.fgroup.loop(function(u)
            if u == me or u.dead then return end
            if me and me.guid and u.guid == me.guid then return end
            local h = u.hpa
            if AA.UnwrapNum then h = AA.UnwrapNum(h) end
            if type(h) == "number" and h <= LETHAL_ALLY_PCT then hit = true; return true end
        end)
    end)
    return hit
end

local function lethalAlly()
    local unread = false
    for i = 1, #FRIENDLY_TOKENS do
        local tok = FRIENDLY_TOKENS[i]
        local live = UnitExists and UnitExists(tok)
            and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost(tok))
        if live then
            local lethal, read = false, false
            pcall(function()
                local cur = AA.UnwrapNum and AA.UnwrapNum(UnitHealth(tok))
                local max = AA.UnwrapNum and AA.UnwrapNum(UnitHealthMax(tok))
                if type(cur) == "number" and type(max) == "number" and max > 0 then
                    read = true
                    if (cur / max) * 100 <= LETHAL_ALLY_PCT then lethal = true end
                end
            end)
            if lethal then return true end
            if not read then unread = true end
        end
    end
    if unread then return groupLethal() end
    return false
end

-- Our own cast's remaining seconds: AA.Engine.player.castRemains, laundered.
-- Nil (not casting, or unreadable) is 0 -- the brief's rule, and the safe
-- direction here because _dodgeStep separately refuses to steer while
-- playerCasting() says we are casting, whatever this read said.
local function ownCastRemains()
    local r = 0
    pcall(function()
        local LN = AA.Engine
        local v = LN and LN.player and LN.player.castRemains
        v = AA.UnwrapNum and AA.UnwrapNum(v) or tonumber(v)
        if type(v) == "number" and v > 0 then r = v end
    end)
    return r
end

-- For the rotations: when the CC cast aimed at us lands, and whose it is.
--   AA.HealerCC = { at = <GetTime the cast lands>, from = <caster guid>, seen = <GetTime> }
-- Sourced from _ccCastAtUs (the engine's CC-cast events), so a Frostbolt
-- never times Fade. { seen } alone (no at/from) ONLY when _ccCastAtUs
-- conclusively found nothing ("none"). A CC event whose caster or landing
-- time cannot be read ("unknown"), or no readable event source at all,
-- publishes no entry (nil): unknown is never "nothing coming". `seen` stamps the
-- tick that wrote it so a reader can drop a stale entry. Off the band path
-- AA.HealerCC is nil. Either way the priest actors fall back to their old
-- incoming-CC Fade rule whenever there is no `at` -- the engine's
-- incoming() is a different source and may see a CC _castAtUs missed.
--
-- MIRRORED ONTO AA.Engine, like botForceMove (see THE CONTRACT at the top):
-- a vendored rotation's `AA` IS the engine table, so the actors' read of
-- AA.HealerCC is AA.Engine.HealerCC from here.
local function setHealerCC(v)
    AA.HealerCC = v
    local LN = AA.Engine
    if LN then pcall(function() LN.HealerCC = v end) end
end

function BotMove:_publishHealerCC(caster, remains, from, state)
    local t = now()
    if caster and from and type(remains) == "number" and remains > 0 then
        setHealerCC({ at = t + remains, from = from, seen = t })
    elseif not caster and state == "none" then
        setHealerCC({ seen = t })                -- conclusively nothing aimed at us
    else
        self:_clearHealerCC()                    -- unknown: no entry
    end
end

-- THE CC CAST AIMED AT US, from the engine's own CC-cast data:
-- AA.EvadeCasting (aa/ported/evade/casting.lua), the list player.incoming()
-- itself reads (aa/ported/objects/incoming.lua). Each event is a cast START
-- the engine matched against its evadeCastingSpells table and still running,
-- with dest (the unit it lands on), source (the caster), endTime (when it
-- lands) and config. That table's "cc spells" section is prio 1 and 2
-- (Cyclone, Mind Control, Shadowfury... prio 1; Polymorph, Hex, Fear,
-- Repentance... prio 2); prio 3 is "dmg spells" (Chaos Bolt, Aimed Shot)
-- and prio 4 PvE. So CC = config.prio <= 2. No spell-id list of our own.
-- The one filter incoming() applies is copied: a Druid target does not
-- count a Polymorph (it shifts out).
--
-- Returns caster, remains, fromGuid, state:
--   state "cc"      -- a CC cast at us: the one landing FIRST, tie broken by
--                      the smaller guid, so two casters never swap between
--                      ticks.
--   state "none"    -- the event source answered and nothing CC is at us.
--   state "unknown" -- no event source, it threw, or a CC event at us whose
--                      caster guid or landing time cannot be read. Unknown
--                      means no dodge (a nil is a question), and Fade keeps
--                      today's incoming-CC rule.
function BotMove:_ccCastAtUs()
    local LN = AA.Engine
    if not (LN and type(LN.EvadeCasting) == "function") then return nil, nil, nil, "unknown" end
    local okList, list = pcall(LN.EvadeCasting, { any = true })
    if not okList then return nil, nil, nil, "unknown" end
    if type(list) ~= "table" then return nil, nil, nil, "none" end   -- false = no events
    local me
    pcall(function()
        me = LN.player and LN.player.guid
        if AA.Unwrap then me = AA.Unwrap(me) end
    end)
    if type(me) ~= "string" then return nil, nil, nil, "unknown" end
    local tnow = now()
    pcall(function()
        local t = LN.time
        if AA.UnwrapNum then t = AA.UnwrapNum(t) end
        if type(t) == "number" then tnow = t end
    end)
    local best, bestR, bestG
    local unknown = false
    for i = 1, #list do
        local ev = list[i]
        local atUs, cc = false, false
        pcall(function()
            local dg = ev.dest and ev.dest.guid
            if AA.Unwrap then dg = AA.Unwrap(dg) end
            atUs = (dg == me)
            local cfg = ev.config
            cc = (cfg and type(cfg.prio) == "number" and cfg.prio <= 2) and true or false
            if cc and LN.id and LN.id.class and LN.id.dr
                and ev.dest.class3 == LN.id.class.DRUID and cfg.dr == LN.id.dr.POLY then
                cc = false
            end
        end)
        if atUs and cc then
            local src, r = ev.source or ev.enemy, nil
            local g = src and guidOf(src)
            pcall(function()
                local e = ev.endTime
                if AA.UnwrapNum then e = AA.UnwrapNum(e) end
                if type(e) == "number" then r = e - tnow end
            end)
            if not (src and g and r) then
                unknown = true
            elseif r > 0 and (not bestR or r < bestR or (r == bestR and g < bestG)) then
                best, bestR, bestG = src, r, g
            end
        end
    end
    if best then return best, bestR, bestG, "cc" end
    return nil, nil, nil, unknown and "unknown" or "none"
end

function BotMove:_clearHealerCC()
    if AA.HealerCC ~= nil then setHealerCC(nil) end
end

-- Is the committed caster (d.from) still casting at us? For the ticks where
-- the CC EVENT is gone but the CAST is not: casting.lua (~241) drops an
-- EvadeCasting event "enemy not in LoS" from evadeTime - 0.1 on, i.e. the
-- moment the dodge WORKED, ~0.5-0.7 s before the cast lands (handover
-- 2026-10-27). Reading that as "cast over" released the commitment and the
-- band walked the healer back into the caster's sight as the CC landed.
--
-- So this reads the caster itself, found by guid in AA.Engine.enemies (unit
-- tables are not stable tick to tick, guids are). FALSE only on a READ that
-- says so: the caster is listed and casts/channels nothing, or its cast
-- target reads as a guid that is not ours (it switched to a teammate).
-- Anything unreadable -- no engine, caster not listed, a cast target or a
-- guid that does not read, a read that throws (secret under taint) -- keeps
-- the commitment: a nil is a question, and the caller bounds the hold by
-- _dodgeUntil (the cast's landing + DODGE_HOLD_S) whatever this answers.
-- Every read and comparison inside the pcall.
function BotMove:_committedCastLive(d)
    local LN = AA.Engine
    if not (d and d.from and LN) then return true end
    local live = true
    pcall(function()
        local enemies = LN.enemies
        if not (enemies and enemies.find) then return end
        local u = enemies.find(function(e) return guidOf(e) == d.from end)
        if not u then return end
        if not (u.casting or u.channel) then live = false; return end
        -- The same caster on a DIFFERENT spell (the CC landed, a Frostbolt
        -- followed): released, when both ids read.
        if d.spell then
            local id = u.castID or u.castId or u.channelID
            if AA.UnwrapNum then id = AA.UnwrapNum(id) end
            if type(id) == "number" and id ~= d.spell then live = false; return end
        end
        local me = LN.player and LN.player.guid
        if AA.Unwrap then me = AA.Unwrap(me) end
        local t = u.castTarget
        local tg = t and t.guid
        if AA.Unwrap then tg = AA.Unwrap(tg) end
        if type(tg) == "string" and type(me) == "string" and tg ~= me then live = false end
    end)
    return live
end

-- Is a CC dodge committed RIGHT NOW? The commitment is live (_dodgeUntil
-- not passed) AND either this tick's AA.HealerCC names the same caster with
-- a cast landing, or no CC event names any caster this tick and the
-- committed caster is still casting at us (_committedCastLive -- the event
-- is dropped once we are hidden, the cast is not). _publishHealerCC
-- rewrites AA.HealerCC at the top of every band-path _breakLoSFromCast, so
-- a cast that ended or changed caster reads false here even on a tick where
-- _breakLoSBand never reached its own check (the LoS-break toggle off, say).
-- A nil guid on either side is "not the same". The kite and
-- MaintainHealPosition's band branch both stand down on true.
function BotMove:_dodgeCommitted()
    local d = self._dodgeSpot
    if not d or now() >= (self._dodgeUntil or 0) then return false end
    local cc = AA.HealerCC
    if cc and cc.at and cc.from and d.from and cc.from == d.from then return true end
    -- No event names our caster this tick (dropped once we are hidden), or a
    -- different CC caster is named and _breakLoSBand kept our commitment
    -- because ours lands first: read the committed caster itself. The
    -- lands-first test is repeated here for a tick where _breakLoSBand did
    -- not run (LoS toggle switched off, pvp read failed mid-dodge): a
    -- different caster's CC landing first never keeps the old hold.
    if cc and cc.at and cc.from and d.from and cc.from ~= d.from then
        local at = type(cc.at) == "number" and cc.at or 0
        if (self._dodgeUntil or 0) > at + DODGE_HOLD_S then return false end
    end
    return self:_committedCastLive(d)
end

-- One tick of a committed dodge. Never steers while we cast (our heal
-- finishes first -- the time gate already budgeted for it), and stops on
-- arrival like BreakLoS does.
function BotMove:_dodgeStep(d)
    local r = self.REASONS and self.REASONS.break_los_cc
    local label = (r and r.label) or "break_los_cc"
    if ownCastRemains() > 0 or playerCasting() then
        AA.moveReason = label .. " (holding -- casting)"
        return true
    end
    local px, py = playerPos()
    if px then
        local dx, dy = d.x - px, d.y - py
        if (dx * dx + dy * dy) ^ 0.5 <= REACHED then
            self:_stopSteer()
            AA.moveReason = label .. " (in cover)"
            return true
        end
    end
    return self:_moveFor("break_los_cc", d.x, d.y, d.z)
end

function BotMove:_breakLoSBand(caster, remains, fromGuid)
    -- LETHAL ALLY FIRST, and it also drops a dodge already under way: an ally
    -- crossing 40% mid-walk gets the heal, not a healer behind a pillar.
    if lethalAlly() then
        self._dodgeSpot, self._dodgeUntil = nil, nil
        return false
    end
    -- No CC cast at us we can name this tick. A live commitment whose caster
    -- is still casting at us HOLDS (to _dodgeUntil at most): casting.lua
    -- drops the event once we are hidden, ~0.5-0.7 s before the cast lands
    -- (see _committedCastLive). Otherwise (ended, interrupted, retargeted,
    -- or past _dodgeUntil): drop any commitment and do not dodge.
    if not caster or type(remains) ~= "number" or not fromGuid then
        local d = self._dodgeSpot
        if d and now() < (self._dodgeUntil or 0) and self:_committedCastLive(d) then
            return self:_dodgeStep(d)
        end
        self._dodgeSpot, self._dodgeUntil = nil, nil
        return false
    end
    local tnow = now()
    local from = fromGuid

    local d = self._dodgeSpot
    -- A nil guid on EITHER side counts as a different caster: nil == nil
    -- would let a commitment survive a caster change it cannot see.
    if d and (tnow >= (self._dodgeUntil or 0) or not from or not d.from) then
        self._dodgeSpot, self._dodgeUntil = nil, nil
        d = nil
    end
    -- A DIFFERENT CC caster is the one this tick names. Common arena line:
    -- the mage's Polymorph is dodged, its event drops once we are hidden,
    -- and a visible warlock starts Fear. Dropping the mage's commitment
    -- here would re-search for a spot hidden from the warlock only (or,
    -- finding none, hand the tick to the band) and walk us into the mage's
    -- sight as the Poly lands. So the old commitment HOLDS while its caster
    -- still casts at us AND it lapses no later than the new cast lands; the
    -- next tick after it lapses dodges the new caster if there is time.
    -- A new cast landing FIRST takes over.
    if d and d.from ~= from then
        if not (self:_committedCastLive(d)
                and (self._dodgeUntil or 0) <= tnow + remains + DODGE_HOLD_S) then
            self._dodgeSpot, self._dodgeUntil = nil, nil
            d = nil
        end
    end
    if d then return self:_dodgeStep(d) end

    -- CHEAPER ANSWER FIRST, as on the old path: our kick takes it.
    local kickable = false
    pcall(function()
        kickable = (caster.castInterruptible and not caster.immuneInterrupt) and true or false
    end)
    if kickable and self:_ownKickReady() then return false end

    -- Same search throttle as the old path (see its note): the cover search
    -- is up to 120 traces.
    if (tnow - (self._losSearchAt or 0)) < LOS_SEARCH_TTL then return false end
    self._losSearchAt = tnow

    local px, py, pz = playerPos()
    if not px then return false end
    local profile
    pcall(function() profile = AA.HealerProfiles and AA.HealerProfiles:Current() end)
    local allyR = ((profile and profile.healRange) or PROFILE_DEFAULT_RANGE) - ALLY_MARGIN_YD

    -- Back off first (we keep seeing the team), then the cover search. Both
    -- answers are hidden from the caster (or out of its range); the cover
    -- search's spot is validated here, as the old path did.
    local sx, sy, sz = self:_backOffSpot(caster, "_losBackoffCache",
        { breakLosFrom = caster, nearest = true, allyR = allyR })
    if not sx then
        local ex, ey, ez = unitPos(caster)
        if not ex then return false end
        local cx, cy, cz = self:FindCoverSpot(ex, ey, ez or pz)
        if cx then sx, sy, sz = self:_validateDest(cx, cy, cz) end
    end
    if not sx then return false end   -- nowhere to hide in time: keep healing

    local dx, dy = sx - px, sy - py
    local walk = (dx * dx + dy * dy) ^ 0.5
    local own = ownCastRemains()
    if own + walk / LOS_RUN_SPEED + LOS_TIME_MARGIN > remains then return false end

    -- Every live ally within allyR of the spot, RANGE ONLY: LoS to them may
    -- drop for the dodge (spec), being out of reach may not. An ally whose
    -- position cannot be read is left to the band, which skips it the same way.
    local rr = allyR * allyR
    for i = 1, #FRIENDLY_TOKENS do
        local tok = FRIENDLY_TOKENS[i]
        local live = UnitExists and UnitExists(tok)
            and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost(tok))
        if live then
            local fx, fy, fz = unitPos(tok)
            if fx then
                local ax, ay, az = fx - sx, fy - sy, (fz or sz) - sz
                if ax * ax + ay * ay + az * az > rr then return false end
            end
        end
    end

    self._dodgeSpot = { x = sx, y = sy, z = sz, from = from }
    -- The CC's spell id, laundered, so _committedCastLive can tell the CC
    -- from the caster's next cast. Unreadable stays nil (no id check).
    pcall(function()
        local id = caster.castID or caster.castId or caster.channelID
        if AA.UnwrapNum then id = AA.UnwrapNum(id) end
        if type(id) == "number" then self._dodgeSpot.spell = id end
    end)
    self._dodgeUntil = tnow + remains + DODGE_HOLD_S
    AA.Log:Debug(LOG, "dodging %s's cast (%.1fs left, own %.1fs, %.1fyd to a hidden spot)",
        tostring(caster.name), remains, own, walk)
    return self:_dodgeStep(self._dodgeSpot)
end
end -- the dodge do-block

-- One tick of the healer position. Returns true while managing.
-- Are we (or would we be) inside MELEE_FLOOR of any live enemy PLAYER?
--
-- THE FLOOR, not a gradient -- see the doctrine note above MELEE_FLOOR. This
-- answers a yes/no question and returns no magnitude on purpose: nothing may
-- score a spot by "how far outside melee" it is, because that is the 2026-08-11
-- term the owner deleted.
--
-- `foes` is already enemy PLAYERS only (arena1-5 with a UnitIsPlayer guard), so
-- pets and guardians cannot push the healer around -- owner 2026-08-10, "do not
-- run away from enemy pets!". Pure 2D distance against an array we already built:
-- no engine reads, no traces, safe on the hot path.
-- `radius` defaults to MELEE_FLOOR. The park test passes a TIGHTER one, and a
-- looser one once parked, to get a dead band -- see the note at that call site
-- for why a single radius made the parked branch dead and oscillated at the
-- boundary on an unthrottled 10Hz path.
function inMeleeOfFoe(x, y, foes, radius)
    local r = radius or MELEE_FLOOR
    local rr = r * r
    for i = 1, #foes do
        local dx, dy = foes[i].x - x, foes[i].y - y
        if (dx * dx + dy * dy) <= rr then return true end
    end
    return false
end

-- Move a goal to satisfy the ranged-healer doctrine, without ever trading away
-- heal coverage. Returns an ADJUSTED goal; the caller still validates it.
--
-- Step 1 BEHIND OUR DPS. `friends` is built from FRIENDLY_TOKENS = party1..party4,
-- which does NOT include the player -- so the friendly centroid IS our DPS's
-- centroid and needs no role detection. Owner 2026-08-27, asked what "behind"
-- means: "on the opposite side of our DPS from the enemy centroid". So the goal
-- moves BEHIND_STANDOFF yards along the vector pointing from the enemy centroid
-- through our team's centre.
--
-- Step 2 THE MELEE FLOOR. If that lands inside melee of anyone, push straight out
-- from the nearest foe until it is clear. Push, not re-search: this runs on the
-- hot path and the nearest-foe direction is the shortest way out of a circle,
-- the same argument _escapeSilence uses.
--
-- Step 3 THEIR HEALER, as a TIE-BREAK ONLY. Owner: "about 20 yards", and "we run
-- away from their healer until we get draws to go back again". It only nudges
-- along the same behind-vector, and only when that does not re-enter melee -- it
-- can never override step 2 and never pulls us out of heal range, because the
-- caller's own range test still has the final say.
--
-- WHAT THIS DOES NOT DO: it does not score, rank or compare candidates. Coverage
-- is decided entirely by the caller. This only relocates a goal the caller has
-- already chosen, which is what keeps heal coverage dominant by construction.
-- Are we FORWARD of our own team, i.e. stood between them and the enemy?
--
-- *** THIS EXISTS BECAUSE THE DOCTRINE COULD NEVER START A MOVE. *** Owner,
-- watching it live 2026-08-27: *"look at how close we are to the fight though
-- compared to the enemy healer? we are just stood dead centre and getting
-- smacked about"*. Measured at that moment: parked, 11yd from their DPS, 11-12yd
-- from our own allies -- dead level with the team, not behind it.
--
-- The cause is structural, not a tuning miss. _healerHome is called INSIDE the
-- Chase branch, which sits AFTER the park test. So the doctrine could only ever
-- improve a goal we were ALREADY moving to; it could never initiate a move. The
-- park test asked three questions -- is the team in heal range, can I see them,
-- is anything inside 5yd -- and NONE of them is about whether this is a good
-- place to stand. Answer yes three times in the middle of the fight and the
-- healer parks in the middle of the fight.
--
-- FLOOR, NOT GRADIENT -- the 2026-08-11 rule still holds. This does not score
-- distance and it does not reposition to increase one. It answers one binary
-- question: are we in FRONT of our own team? Being 5 yards behind them and 25
-- yards behind them are equally fine. It can only ever fire when we are on the
-- wrong side of our own DPS, which is not a preference, it is a mistake.
--
-- The margin is the hysteresis: we must be meaningfully forward before it
-- unparks us, so a teammate drifting a yard cannot start a treadmill.
local FORWARD_MARGIN = 3   -- yd forward of the team centroid before it counts

local function forwardOfTeam(px, py, friends, foes)
    local nf, nfr = #foes, #friends
    if nf == 0 or nfr == 0 then return false end
    local ex, ey = 0, 0
    for i = 1, nf do ex, ey = ex + foes[i].x, ey + foes[i].y end
    ex, ey = ex / nf, ey / nf
    local cx, cy = 0, 0
    for i = 1, nfr do cx, cy = cx + friends[i].x, cy + friends[i].y end
    cx, cy = cx / nfr, cy / nfr
    -- Distance from the enemy centroid: ours versus our team's. Closer than they
    -- are, by more than the margin, means we are the front line.
    local mine = ((px - ex) ^ 2 + (py - ey) ^ 2) ^ 0.5
    local team = ((cx - ex) ^ 2 + (cy - ey) ^ 2) ^ 0.5
    return mine < (team - FORWARD_MARGIN)
end

-- === THE PARK TEST HAS A DEAD BAND (retail) ================================
--
-- Measured 2026-10-31, Resto Shaman in arena: 8 "path / following / stopped"
-- cycles in 2 s and 7 stops in 3 s. The range limit and forwardOfTeam were single
-- lines, so an ally drifting across one flipped park and walk tick by tick.
-- Parked: the limit loosens, and the doctrine waits out a dwell. Walking: a walk
-- that just began is not cancelled. Other flavours keep the single limit.
local PARK_SLACK_YD = 2
local PARK_DWELL_S = 2.0
local WALK_COMMIT_S = 0.6

function BotMove:_parkBand(t)
    local limit = HEAL_RANGE - 4
    if not (AA.Flavour and AA.Flavour:IsRetail()) or not self._healerParked then
        return limit, false
    end
    return limit + PARK_SLACK_YD, (t - (self._healerParkedAt or 0)) < PARK_DWELL_S
end

function BotMove:_parkVerdict(parkOK, t)
    if not (AA.Flavour and AA.Flavour:IsRetail()) then return parkOK end
    if parkOK then
        if self._healerParked then return true end
        if self._healerWalkAt and (t - self._healerWalkAt) < WALK_COMMIT_S then return false end
        self._healerParkedAt = t
        return true
    end
    if self._healerParked then
        if (t - (self._healerParkedAt or 0)) < WALK_COMMIT_S then return true end
        self._healerWalkAt = t
    end
    return false
end

function BotMove:_healerHome(gx, gy, gz, friends, foes)
    if not (AA.Config and AA.Config:Get(HEALER_DOCTRINE_KEY, true)) then return gx, gy, gz end
    local nf = #foes
    if nf == 0 or #friends == 0 then return gx, gy, gz end

    -- Enemy centroid, players only.
    local ex, ey = 0, 0
    for i = 1, nf do ex, ey = ex + foes[i].x, ey + foes[i].y end
    ex, ey = ex / nf, ey / nf

    -- Unit vector enemy -> team. Degenerate case (we are standing on top of them)
    -- has no meaningful "behind", so leave the goal alone rather than steer to NaN.
    local vx, vy = gx - ex, gy - ey
    local vlen = (vx * vx + vy * vy) ^ 0.5
    if vlen < 0.1 then return gx, gy, gz end
    vx, vy = vx / vlen, vy / vlen

    local nx, ny = gx + vx * BEHIND_STANDOFF, gy + vy * BEHIND_STANDOFF

    -- Step 3 first, so step 2 always gets the last word on the melee floor.
    local eh = self:_enemyHealerPos()
    if eh then
        local hx, hy = nx - eh.x, ny - eh.y
        local hd = (hx * hx + hy * hy) ^ 0.5
        if hd < ENEMY_HEALER_PREF then
            local tx, ty = nx + vx * (ENEMY_HEALER_PREF - hd), ny + vy * (ENEMY_HEALER_PREF - hd)
            if not inMeleeOfFoe(tx, ty, foes) then nx, ny = tx, ty end
        end
    end

    if inMeleeOfFoe(nx, ny, foes) then
        local bd, bi = 1e9, nil
        for i = 1, nf do
            local dx, dy = nx - foes[i].x, ny - foes[i].y
            local d = (dx * dx + dy * dy) ^ 0.5
            if d < bd then bd, bi = d, i end
        end
        if bi then
            local dx, dy = nx - foes[bi].x, ny - foes[bi].y
            local d = (dx * dx + dy * dy) ^ 0.5
            if d < 0.1 then dx, dy, d = vx, vy, 1 end
            local need = (MELEE_FLOOR + 2) / d
            nx, ny = foes[bi].x + dx * need, foes[bi].y + dy * need
        end
    end
    return nx, ny, gz
end

-- Their healer's position, or nil. Read through the ENGINE table (this is a host
-- module), comparison inside the pcall -- these are SECRET under taint.
function BotMove:_enemyHealerPos()
    local LN = AA.Engine
    if not LN then return nil end
    local out
    pcall(function()
        local h = LN.enemyHealer
        if not (h and h.exists and not h.dead) then return end
        local x, y, z = h.position()
        if type(x) == "number" then out = { x = x, y = y, z = z } end
    end)
    return out
end

-- The living ally who needs healing MOST (lowest HP%), WITH position -- so the
-- positioner can anchor on the one dying rather than the team centroid. Same
-- laundered HP read as _lowestAllyPct. Returns {tok,x,y,z,pct} or nil. Defined
-- here (not next to _lowestAllyPct) so HEAL_RANGE and friends are in scope.
function BotMove:_mostUrgentAlly(excludeSelf)
    local best
    local function consider(tok)
        if not (UnitExists and UnitExists(tok)) then return end
        if UnitIsDeadOrGhost and UnitIsDeadOrGhost(tok) then return end
        local pct
        pcall(function()
            local cur = AA.UnwrapNum and AA.UnwrapNum(UnitHealth(tok))
            local max = AA.UnwrapNum and AA.UnwrapNum(UnitHealthMax(tok))
            if cur and max and max > 0 then pct = (cur / max) * 100 end
        end)
        if not pct or (best and pct >= best.pct) then return end
        local x, y, z
        pcall(function() x, y, z = Host.ObjectPosition(tok) end)
        if x then best = { tok = tok, x = x, y = y, z = z, pct = pct } end
    end
    if not excludeSelf then consider("player") end
    for i = 1, 4 do consider("party" .. i) end
    return best
end

-- A standable spot solidly in heal range of `ally`, on the side AWAY from the
-- enemy centroid -- i.e. BEHIND the ally we are saving, out of the crossfire.
-- Used for the split-team case (see MaintainHealPosition). Validates for
-- STANDABILITY only (allowDanger) -- being in range of the dying ally beats a
-- safe spot out of range; _escapeAoe (prio 100) handles acute danger. Returns
-- {x,y,z} or nil.
function BotMove:_safeSpotBehindAlly(ally, foes, standYd)
    if not ally then return nil end
    local nf = foes and #foes or 0
    local ex, ey
    if nf > 0 then
        ex, ey = 0, 0
        for i = 1, nf do ex, ey = ex + foes[i].x, ey + foes[i].y end
        ex, ey = ex / nf, ey / nf
    end
    local gx, gy = ally.x, ally.y
    if ex then
        local vx, vy = ally.x - ex, ally.y - ey     -- enemies -> ally = "behind the ally"
        local vlen = (vx * vx + vy * vy) ^ 0.5
        if vlen >= 0.1 then
            vx, vy = vx / vlen, vy / vlen
            local stand = standYd or (HEAL_RANGE - 8)   -- solidly in range, well back
            gx, gy = ally.x + vx * stand, ally.y + vy * stand
        end
    end
    local vgx, vgy, vgz = self:_validateDest(gx, gy, ally.z, true)
    if not vgx then return nil end
    return { x = vgx, y = vgy, z = vgz }
end

function BotMove:MaintainHealPosition()
    local Lidar = AA.Lidar
    if not (Lidar and Lidar.LosBlocked) then return false end
    local px, py, pz = playerPos()
    if not px then return false end

    -- Living friendlies with a readable position.
    local friends = {}
    for _, tok in ipairs(FRIENDLY_TOKENS) do
        local alive = UnitExists and UnitExists(tok)
            and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost(tok))
        if alive then
            local fx, fy, fz = unitPos(tok)
            if fx then friends[#friends + 1] = { x = fx, y = fy, z = fz } end
        end
    end
    local nfr = #friends
    if nfr == 0 then self:_stopSteer(); return false end

    -- Living enemy PLAYERS only (arena1-5). Owner 2026-08-10: "do not run away
    -- from enemy pets!" -- so pets/guardians never count toward the avoidance
    -- term; only the real players do. arena1-5 are players by definition, and the
    -- UnitIsPlayer guard makes that explicit and survives any future broadening of
    -- the enemy source.
    local foes = {}
    for _, tok in ipairs(ENEMY_TOKENS) do
        local live = UnitExists and UnitExists(tok)
            and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost(tok))
        local isPlayer = (not UnitIsPlayer) or UnitIsPlayer(tok)
        if live and isPlayer then
            local ex, ey, ez = unitPos(tok)
            -- z is REQUIRED now: the heal-from-cover search calls Lidar:LosBlocked
            -- with each foe's z (lidar.lua does arithmetic on it). Without z it was
            -- nil -> "arithmetic on local 'ez' (a nil value)" every tick.
            -- threat: the band's per-foe CC reach (_foeThreatYd); nothing
            -- off the band path reads it.
            if ex then foes[#foes + 1] = { x = ex, y = ey, z = ez, threat = self:_foeThreatYd(tok) } end
        end
    end

    -- How many of the team are healable (in range AND in LoS) from a point.
    local function healCount(sx, sy, sz)
        local c = 0
        for _, f in ipairs(friends) do
            local dx, dy = f.x - sx, f.y - sy
            if (dx * dx + dy * dy) ^ 0.5 <= HEAL_RANGE
                and not Lidar:LosBlocked(sx, sy, sz, f.x, f.y, f.z) then
                c = c + 1
            end
        end
        return c
    end

    -- Hold in place and face the FIGHT (not the wall we last walked toward -- owner
    -- 2026-08-10). Nearest enemy player if any, else the team centre. Shared by the
    -- freeze-fix early-out and the normal "found nothing better" path.
    local function holdAndFace()
        self:_stopSteer()
        -- _stopSteer blanks moveReason. Standing still ON PURPOSE is a decision
        -- and deserves to say so -- see the note at the selfCCd branch for the
        -- live diagnosis a nil reason cost. Set AFTER _stopSteer, or it clears it.
        AA.moveReason = "parked -- in position"
        local fx, fy
        if #foes > 0 then
            local nd = 1e9
            for _, e in ipairs(foes) do
                local dx, dy = e.x - px, e.y - py
                local d = dx * dx + dy * dy
                if d < nd then nd, fx, fy = d, e.x, e.y end
            end
        else
            local cx, cy = 0, 0
            for _, f in ipairs(friends) do cx, cy = cx + f.x, cy + f.y end
            fx, fy = cx / nfr, cy / nfr
        end
        if fx and AA.Steering and AA.Steering.HoldFacing then
            AA.Steering:HoldFacing(fx, fy)   -- steering's 50Hz loop turns smoothly
        end
    end

    -- === STAY IN RANGE OF THE TEAM -- THE SIMPLE BRAIN, RESTORED ===========
    --
    -- Owner 2026-08-14: "before we added the healer slowtick thing, when we FIRST
    -- got arena movement working where we just stayed in range of team thats it,
    -- that had better results than we do now... we need that back, with smooth
    -- turning."
    --
    -- The coverage-optimising ring search below (kept, but now only reachable
    -- with the toggle off) samples 6 radii x 12 angles = 72 candidate spots, and
    -- healCount() runs an LoS trace PER TEAMMATE at every one of them. That is
    -- the "slowtick thing": hundreds of traces per decision, and the earlier
    -- freeze needed a 5Hz throttle and an early-out just to make it survivable.
    --
    -- It also optimises the wrong thing. Maximising instantaneous heal COVERAGE
    -- moves the healer every time a teammate drifts, and every move is time not
    -- spent casting -- so the bot heals less while looking busier. Standing with
    -- the team and casting beats standing in the theoretically optimal spot.
    --
    -- This restores that: if everyone is already reachable, hold and face. If not,
    -- walk toward the team centre until they are. Steering:Chase drives it, so the
    -- approach and the turn are the same smooth rate-limited motion the melee glue
    -- uses -- which is the "with smooth turning" half of the ask, and the one
    -- thing the original version did NOT have.
    --
    -- Cost: ONE healCount for the hold test, versus 72. No ring, no per-candidate
    -- traces, so the 5Hz throttle stops mattering here.
    local simple = true
    do
        local v = AA.Config and AA.Config:Get("arenapvp.healerSimple", true)
        if v == false then simple = false end
    end

    if simple then
        local S = AA.Steering
        -- Team centre, and the ally we are furthest from. The centre is the goal;
        -- the furthest ally decides WHETHER we need to move at all.
        local cx, cy, worst, near, nearD = 0, 0, 0, nil, 1e9
        for _, f in ipairs(friends) do
            cx, cy = cx + f.x, cy + f.y
            local dx, dy = f.x - px, f.y - py
            local d = (dx * dx + dy * dy) ^ 0.5
            if d > worst then worst = d end
            if d < nearD then nearD, near = d, f end
        end
        cx, cy = cx / nfr, cy / nfr
        -- z from OUR OWN feet, not from whichever ally happened to be furthest.
        -- That old choice was arbitrary for a centroid and actively wrong on a
        -- multi-level map -- it could hand Chase a goal one floor up or down.
        local cz = pz

        -- === THE HEALER BAND (retail arena healers, 2026-10-27) ============
        --
        -- Owner 2026-10-26: "running into the enemy team and standing with all
        -- the dps". Everything below anchors on the DPS centroid, so it goes
        -- where they go. On the band path the goal is the spot furthest from
        -- the enemy that still heals every ally (_healerBand), and the band
        -- decides parking too -- so the centroid hold point, _healerHome, the
        -- forward-of-team test and the 8/5-yd floor park rule are all skipped
        -- (see _bandHoldStep). bandGoal nil = the band is off or cannot tell:
        -- the old path runs untouched, exactly as on classic_beta.
        local bandGoal
        if self:_bandActive() then
            -- A COMMITTED CC DODGE HOLDS THE BAND (controller ruling
            -- 2026-10-27). This tick reaches here with a dodge committed
            -- only when steering refused the dodge move; the band goal
            -- would walk us back into the caster's sight with the CC in
            -- the air. Stand still behind what we have; the next tick's
            -- dodge step tries again, and the band resumes when it lapses.
            if self:_dodgeCommitted() then
                if S and S.StopChase then pcall(function() S:StopChase() end) end
                holdAndFace()
                AA.moveReason = "holding (dodge committed)"
                return true
            end
            local r = self:_bandHoldStep(friends, foes, px, py, pz)
            -- ROUTE SAFETY: no way to the band's spot keeps off the foes yet
            -- (rejected -- the next search answers the next-best spot -- or
            -- the avoiding route is still being searched). Stand and heal;
            -- never fall to the old path, whose centroid goal knows even less
            -- about where the enemy stands.
            if r == "hold" then
                if S and S.StopChase then pcall(function() S:StopChase() end) end
                holdAndFace()
                AA.moveReason = self._bandHoldWhy or "holding -- routing round the enemy"
                return true
            end
            if r == "park" then
                self._healerParked = true
                if S and S.StopChase then pcall(function() S:StopChase() end) end
                holdAndFace()
                self:_applyWiggle(true)
                return true
            end
            bandGoal = r
        end

        -- === SPLIT-TEAM AWARENESS (owner 2026-09-02) =======================
        -- When the team is spread wider than one spot can cover, the centroid is
        -- the contested MIDDLE -- one DPS diving the enemy healer, the other on
        -- the enemy DPS, and the average is right where we get trained. So detect
        -- the split (max pairwise ally distance > HEAL_RANGE) and, instead of the
        -- centroid, anchor on the ally who needs healing MOST and hold BEHIND
        -- them relative to the enemies -- in range of the one dying, out of the
        -- crossfire. Clustered team => splitGoal stays nil and the centroid logic
        -- below is unchanged. Config-gated so it can be turned off.
        local splitGoal, urgent
        if not bandGoal
            and not (AA.Config and AA.Config:Get("arenapvp.splitTeamAware", true) == false) then
            local spread = 0
            for i = 1, nfr do
                for j = i + 1, nfr do
                    local sdx, sdy = friends[i].x - friends[j].x, friends[i].y - friends[j].y
                    local sd = (sdx * sdx + sdy * sdy) ^ 0.5
                    if sd > spread then spread = sd end
                end
            end
            if spread > HEAL_RANGE then
                urgent = self:_mostUrgentAlly()
                if urgent then splitGoal = self:_safeSpotBehindAlly(urgent, foes) end
            end
        end

        -- === THE FRONT ALLY IS IN MELEE: HOLD BEHIND THEM, DO NOT FOLLOW IN ====
        --
        -- Owner 2026-10-31, arena, down to a healer and one DPS against three:
        -- "the movement keeps pathing me INTO the fight, INTO the enemy team".
        -- Measured: party1 stood 3yd from two enemies, we were 1-2yd from one, the
        -- log said `hold point: no spot outside 8y of a foe -- using the best
        -- unsafe one`. The hold point is a ring around the team centroid, and
        -- with one ally left the centroid IS that ally, so every candidate is
        -- inside the melee and the "best unsafe" fallback walks us in with them.
        --
        -- So when the ally closest to the enemy is inside enemy melee, anchor on
        -- THEM and hold behind them, as the split-team case does. The spot must
        -- still cover EVERY living ally (coverage dominates, as in the doctrine
        -- block below); if it cannot, nothing changes and the old logic runs.
        if not splitGoal and #foes > 0
            and AA.Flavour and AA.Flavour:IsRetail()
            and AA.Config and AA.Config:Get("arenapvp.holdBehindEngaged", true) ~= false then
            local ex, ey = 0, 0
            for i = 1, #foes do ex, ey = ex + foes[i].x, ey + foes[i].y end
            ex, ey = ex / #foes, ey / #foes
            local front, frontD = nil, 1e9
            for _, f in ipairs(friends) do
                local d = ((f.x - ex) ^ 2 + (f.y - ey) ^ 2) ^ 0.5
                if d < frontD then frontD, front = d, f end
            end
            if front and inMeleeOfFoe(front.x, front.y, foes) then
                -- CACHED like _teamHoldPoint: this runs on the unthrottled tick
                -- and the snap behind the ally is a mesh query (a miss is many).
                local t = now()
                local c = self._engagedCache
                local goal
                if c and (t - c.at) < HOLD_TTL
                    and ((c.fx - front.x) ^ 2 + (c.fy - front.y) ^ 2) < (HOLD_MOVE * HOLD_MOVE) then
                    goal = c.goal
                else
                    goal = false
                    local function covers(p)
                        for _, f in ipairs(friends) do
                            local sdx, sdy = f.x - p.x, f.y - p.y
                            if (sdx * sdx + sdy * sdy) ^ 0.5 > (HEAL_RANGE - 4) then return false end
                        end
                        return true
                    end
                    local spot = self:_safeSpotBehindAlly(front, foes, MELEE_FLOOR + 4)
                    if spot then
                        -- Pillars: the normal hold-point search already prefers a
                        -- spot the enemy cannot see (heal from cover) and one
                        -- outside melee. Run it AROUND the behind-ally spot rather
                        -- than skipping it, so cover still counts here.
                        local cand = spot
                        local hx, hy, hz = self:_teamHoldPoint(friends, foes, spot.x, spot.y, spot.z)
                        if hx and not inMeleeOfFoe(hx, hy, foes) then
                            local h = { x = hx, y = hy, z = hz }
                            if covers(h) then cand = h end
                        end
                        if covers(cand) then goal = cand end
                    end
                    self._engagedCache = { at = t, fx = front.x, fy = front.y, goal = goal }
                end
                if goal then
                    splitGoal, urgent = goal, front
                    if (t - (self._engagedLogAt or 0)) >= HOLD_LOG_EVERY then
                        self._engagedLogAt = t
                        AA.Log:Debug(LOG, "front ally is in enemy melee -- holding behind them at (%.0f,%.0f)",
                            goal.x, goal.y)
                    end
                end
            end
        end

        -- === LINE OF SIGHT TO THE TEAM =====================================
        --
        -- (Band path, 2026-10-27: this still runs but nothing reads its
        -- answer there -- the band's hard filter traces every ally itself.
        -- Left in place: 2 Hz, one trace per ally, harmless.)
        --
        -- Owner 2026-08-17: "ive just seen my character stood infront of a
        -- wall... in wolf form.. doing nothing". Measured at the time:
        -- archetype HEALER, moveReason "staying with the team", IsChasing true.
        --
        -- Cause: the parked test below was pure DISTANCE. A wall between us and
        -- the team still satisfies "furthest ally within HEAL_RANGE - 4", so the
        -- healer declared itself in position and stopped -- and because it was
        -- parked rather than driving, neither the deflection nor the chase stuck
        -- detection could fire (both sit after the driving check). Hence
        -- "standing still doing nothing" with no log line.
        --
        -- Being in RANGE of a teammate is not the same as being able to HEAL
        -- them. Now it must also see at least half the team.
        --
        -- Throttled to LOS_CHECK_EVERY and cached: the healer path is unthrottled
        -- since 969424e, so an unthrottled trace per ally per tick would be ~30
        -- traces/sec on its own. At 2Hz it is ~6/sec, which is noise next to the
        -- ~2000-3600/sec that caused the original freeze.
        local Lidar = AA.Lidar
        if Lidar and Lidar.LosBlocked and Lidar.Available and Lidar:Available() then
            local now2 = now()
            if (now2 - (self._teamLosAt or 0)) >= LOS_CHECK_EVERY then
                self._teamLosAt = now2
                local seen = 0
                for _, f in ipairs(friends) do
                    if not Lidar:LosBlocked(px, py, pz, f.x, f.y, f.z) then
                        seen = seen + 1
                    end
                end
                self._teamSeen = seen
            end
        else
            self._teamSeen = nfr   -- no Lidar: fall back to distance-only
        end
        local seeEnough = (self._teamSeen or nfr) * 2 >= nfr

        -- Margin so we do not sit exactly on the range boundary and drop out the
        -- moment someone steps away -- the same reasoning as the melee glue's
        -- stop radius being inside melee range rather than on it.
        -- THE MELEE FLOOR, applied to WHERE WE ALREADY STAND -- but at a TIGHTER
        -- radius than the goal-side floor, and with hysteresis.
        --
        -- *** THE FIRST VERSION OF THIS MADE THE PARKED BRANCH DEAD. *** It tested
        -- `not inMeleeOfFoe(px, py, foes)` at the full MELEE_FLOOR of 8. In arena a
        -- melee is glued inside 8 yards of the healer essentially all match, so the
        -- test was false permanently and the healer NEVER parked. A healer that
        -- re-issues Chase every tick cannot finish a cast-time heal, and every
        -- park/unpark cycle runs holdAndFace -> _stopSteer, which clears the scream
        -- sticky and re-runs the whole fear scan -- the exact flicker that sticky
        -- exists to prevent. Found by code review 2026-08-27, not in game.
        --
        -- Its defence was also arithmetically false. It claimed the Chase goal is
        -- "outside the floor by construction": _healerHome puts the GOAL 10yd from
        -- the nearest foe, but S:Chase's stop radius is 8, so Chase legitimately
        -- parks us 2 yards from an enemy. Refusing to park at 8 while the mover
        -- happily stops at 2 is not a floor, it is a treadmill.
        --
        -- So: refuse to park only when we are GENUINELY in swing range
        -- (FLOOR_PARK), and once parked tolerate drift out to MELEE_FLOOR before
        -- moving again. The dead band is what kills the boundary oscillation --
        -- inMeleeOfFoe uses <=, so a melee sitting at exactly 8.0 flipped
        -- park/unpark every tick on an UNTHROTTLED 10Hz path.
        --
        -- The goal-side floor in _healerHome is unchanged and still does the real
        -- work: it is what walks us out. This test only decides whether standing
        -- still is acceptable right now.
        local floorRadius = self._healerParked and MELEE_FLOOR or FLOOR_PARK
        local floorOK = not inMeleeOfFoe(px, py, foes, floorRadius)
        -- AND ARE WE ACTUALLY IN A SENSIBLE PLACE? The three tests above ask only
        -- whether we can HEAL from here. None of them asks whether here is a good
        -- place to stand, which is why the healer parked dead centre -- see the
        -- header above forwardOfTeam. Refusing to park while we are in FRONT of
        -- our own team is what finally lets the doctrine start a move, because
        -- falling through to Chase is the only path that calls _healerHome.
        --
        -- Doctrine-gated: with the toggle off this reads false and the park test
        -- behaves exactly as it did before.
        local doctrineOn = AA.Config and AA.Config:Get(HEALER_DOCTRINE_KEY, true)
        local parkT = now()
        local parkLimit, dwelling = self:_parkBand(parkT)
        local badSpot = doctrineOn and not bandGoal and not dwelling and forwardOfTeam(px, py, friends, foes) or false

        -- Parking test. Split team: "covered" means the URGENT ally is in range +
        -- LoS from here (ignore the far ally we deliberately are not covering) --
        -- otherwise `worst` (the far ally) would keep us moving forever. Normal
        -- team: the whole team must be in range and half of it visible.
        -- Band path: the band already refused to park (_bandHoldStep).
        local parkOK
        if bandGoal then
            parkOK = false
        elseif splitGoal and urgent then
            local udx, udy = urgent.x - px, urgent.y - py
            local uInRange = (udx * udx + udy * udy) ^ 0.5 <= parkLimit
            local uLos = not (Lidar and Lidar.LosBlocked
                and Lidar:LosBlocked(px, py, pz, urgent.x, urgent.y, urgent.z))
            parkOK = uInRange and uLos and floorOK and not badSpot
        else
            parkOK = worst <= parkLimit and seeEnough and floorOK and not badSpot
        end
        if self:_parkVerdict(parkOK, parkT) then
            self._healerParked = true
            if S and S.StopChase then pcall(function() S:StopChase() end) end
            holdAndFace()
            -- AFTER holdAndFace: it calls _stopSteer, which switches the wiggle
            -- off by design. A parked healer is exactly who should be strafing,
            -- and holdAndFace has just set the face goal the wiggle anchors to.
            self:_applyWiggle(true)
            return true
        end
        -- Not parked this tick, so the hysteresis band closes: the next park test
        -- uses the TIGHT radius again. Latching this the other way would let one
        -- park hold the loose radius forever and quietly restore the treadmill.
        self._healerParked = false

        if S and S.Chase then
            -- Stop radius 8yd from the team centre: close enough that the whole
            -- team is inside HEAL_RANGE, far enough that we are not shoving into
            -- our own melee. Facing is handled by holdAndFace once parked; while
            -- moving, Chase faces where we are going.
            -- VALIDATE THE GOAL. The centroid of several allies is a COMPUTED
            -- point with no guarantee of being standable -- three teammates
            -- spread around a pillar average to a spot inside it. Everything
            -- else that moves goes through _validateDest (snap onto walkable
            -- mesh, refuse a ledge lip); this did not, because Chase replaced
            -- plant-and-path and _validateDest lived on that route.
            --
            -- This is also the first time it can actually WORK on a large map:
            -- until 4f4031a the mesh was unreachable on Mugambala and Nagrand,
            -- so validation would have been a no-op there.
            --
            -- If the centroid is unreachable, aim at the NEAREST ALLY instead.
            -- An ally's real position is standable by definition, so it is a
            -- strictly better fallback than either chasing into geometry or
            -- holding still -- and it still moves us toward the group.
            local gx, gy, gz = cx, cy, cz
            local hx, hy, hz
            if not (splitGoal or bandGoal) then hx, hy, hz = self:_teamHoldPoint(friends, foes, cx, cy, cz) end
            if bandGoal then
                -- Already validated by the band (snap, AoE, region) and
                -- re-traced to every ally this tick by _bandHoldStep.
                gx, gy, gz = bandGoal.x, bandGoal.y, bandGoal.z
            elseif splitGoal then
                -- SPLIT: hold BEHIND the urgent ally, NOT at the team centroid.
                -- Skip _teamHoldPoint -- it optimises covering ALL allies (the one
                -- thing impossible on a split team) and its 72-candidate trace
                -- sweep is wasted here.
                gx, gy, gz = splitGoal.x, splitGoal.y, splitGoal.z
            elseif hx then
                gx, gy, gz = hx, hy, hz
            elseif near then
                -- LAST RESORT ONLY. This closes on whoever is already nearest
                -- and pulls away from whoever is furthest, which is the opposite
                -- of staying in range of the team -- so it now fires only when
                -- nothing standable was found anywhere near the group.
                gx, gy, gz = near.x, near.y, near.z
                AA.Log:Debug(LOG, "no standable hold point covers the team -- nearest ally")
                -- *** VALIDATE THE FALLBACK. *** Code review 2026-08-27, and the
                -- AoE feature turned this from a latent gap into an active bug.
                --
                -- _teamHoldPoint's consider() now rejects candidates inside enemy
                -- AoE. When a Blizzard (r=12, +2 clearance = a 14yd reject) or a
                -- big Death and Decay sits on the team, the centroid AND all 16
                -- ring points are inside it, so _teamHoldPoint returns nil and
                -- CACHES that failure for HOLD_TTL. Control lands here -- and the
                -- nearest ally is standing in the same Blizzard.
                --
                -- Unvalidated, that Chased the healer INTO the circle, _escapeAoe
                -- (prio 100) ran it back out, the hold point still failed, and
                -- round it went: the AoE feature defeating its own destination
                -- filter. Fleeing toward the thing you are fleeing is worse than
                -- the bug the feature was written to fix.
                --
                -- An ally's real position is standable by definition, so the only
                -- thing that can reject it here is danger.
                --
                -- OLD behaviour HELD when the ally's spot was in AoE, claiming
                -- "standing still heals more than walking into a Blizzard." That
                -- is WRONG on this path: we only reach the `near` fallback because
                -- worst > HEAL_RANGE-4, i.e. we are OUT of heal range -- so holding
                -- heals NOBODY and the team dies safe (owner 2026-09-02, losing
                -- arena rating to exactly this: "its too far away to cast at that
                -- team, so they die"). Being in range inside some AoE still lets
                -- us cast, and _escapeAoe (prio 100) pulls us back out between
                -- heals. So when the danger-checked validate fails, CLOSE INTO
                -- RANGE ANYWAY: re-validate for STANDABILITY only (allowDanger),
                -- and hold only if the spot is genuinely unstandable (off-mesh /
                -- a ledge), which no cast could fix.
                local nvx, nvy, nvz = self:_validateDest(gx, gy, gz)
                if not nvx then
                    nvx, nvy, nvz = self:_validateDest(gx, gy, gz, true)
                    if not nvx then
                        AA.Log:Debug(LOG, "nearest ally unstandable (off-mesh/ledge) -- holding")
                        holdAndFace()
                        self:_applyWiggle(true)
                        return true
                    end
                    AA.Log:Debug(LOG, "out of heal range + only spots are in AoE -- closing to cast range anyway (dodge between casts)")
                end
                gx, gy, gz = nvx, nvy, nvz
            end
            -- THE RANGED-HEALER DOCTRINE, applied LAST -- after coverage has
            -- already chosen the goal.
            --
            -- *** THIS BLOCK EXISTS BECAUSE THE FIRST VERSION WAS WRONG. *** It
            -- carried a comment claiming "_validateDest below then has the final
            -- say". THERE IS NO _validateDest BELOW. Code review 2026-08-27
            -- traced every call site: this path runs _healerHome -> _moveFor /
            -- S:Chase with the adjusted goal NEVER revalidated and NEVER
            -- range-checked. A comment asserting a safety property that does not
            -- exist is worse than no comment, which is why the check is now real
            -- and the claim is not made anywhere it is not enforced.
            --
            -- What the relocation can move by: BEHIND_STANDOFF (6) always, plus
            -- up to ENEMY_HEALER_PREF (20) from the healer nudge, plus the melee
            -- push. Unchecked, the measured worst case is a STABLE FIXED POINT --
            -- the healer walks ~18yd behind the team centroid, `worst` exceeds
            -- HEAL_RANGE - 4, the parked branch never fires, and it sits there
            -- out of range of its own team reporting "staying with the team".
            --
            -- So the doctrine is now ADVISORY: it may improve a goal, never
            -- damage one. Three ways to be refused, and any refusal keeps the
            -- coverage goal exactly as chosen.
            --
            -- Not on the band path (2026-10-27): the band's goal IS the
            -- far-from-the-enemy spot, and nudging it 6 yd "behind the DPS"
            -- could only cost the range the band just proved.
            if not bandGoal then
                local ax, ay, az = self:_healerHome(gx, gy, gz, friends, foes)
                if ax and (ax ~= gx or ay ~= gy) then
                    -- 1. It must not cost heal coverage. Same bar _teamHoldPoint
                    --    validated its own answer against, so the doctrine can
                    --    never take us somewhere coverage would have rejected.
                    local worstFrom = 0
                    for i = 1, #friends do
                        local dx, dy = friends[i].x - ax, friends[i].y - ay
                        local d = (dx * dx + dy * dy) ^ 0.5
                        if d > worstFrom then worstFrom = d end
                    end
                    if worstFrom <= (HEAL_RANGE - 4) then
                        -- 2. It must survive the mesh/ledge/AoE gate, which is
                        --    what the original comment wrongly assumed happened
                        --    for free. az is deliberately the ORIGINAL z --
                        --    _healerHome moves x/y only, and on a multi-level map
                        --    an unvalidated z is how Chase gets a goal one floor
                        --    up. _validateDest snaps it onto real mesh.
                        local vx, vy, vz = self:_validateDest(ax, ay, az)
                        if vx then gx, gy, gz = vx, vy, vz end
                    end
                end
            end
            -- === POSITIONING NEVER CANCELS A CAST =========================
            --
            -- Owner 2026-08-23: *"if we are mid cast, SHOULD we move or should
            -- we not? healing is always the priority over damage"*.
            --
            -- BotMove.REASONS already encodes exactly that policy -- and its own
            -- comment is *"a resto shaman that walks out of its own Healing
            -- Surge has healed nobody"* -- with `stay_healable.interruptCast =
            -- false`, enforced by _moveFor. Only survival reasons (flee_aoe,
            -- flee_low_hp, break_los_cc) are allowed to cancel a cast.
            --
            -- This branch never got any of it. It sets AA.moveReason by hand to
            -- the string "staying with the team", which is not even a key in
            -- REASONS, and calls Chase DIRECTLY -- so it bypassed _moveFor and
            -- the interruptCast gate entirely. Steering does not cover for it
            -- either: castingNow() is consulted only by _wiggleKey (the strafe
            -- jitter), never by _chaseTick. So the healer would walk out of its
            -- own heal, which is the single most expensive thing a healer can do.
            --
            -- Hold instead: stop the chase, keep facing the team, let the cast
            -- land. The wiggle is left armed because _wiggleKey already refuses
            -- to strafe mid-cast, and strafing is what would clip it.
            if playerCasting() then
                if S.StopChase then pcall(function() S:StopChase() end) end
                holdAndFace()
                self:_applyWiggle(true)
                AA.moveReason = "staying with the team (holding -- casting)"
                return true
            end

            -- ROUTE SAFETY: the straight line to the band goal crosses a
            -- foe, and only a foe-avoiding route keeps off them
            -- (_bandRouteCheck "route"). ROUTE, with the foes to avoid -- and
            -- if steering refuses, HOLD: the Chase fall-through below is the
            -- straight line through them.
            if bandGoal and bandGoal.route then
                if S.StopChase then pcall(function() S:StopChase() end) end
                self:_applyWiggle(false)
                if self:_walkedRouteState(gx, gy, foes, px, py) == "bad" then self:_dropBadRoute() end
                self._routeAvoid = self:_avoidList(foes)
                local okR, routed = pcall(self._routeAroundBlock, self, gx, gy, gz)
                self._routeAvoid = nil
                if not okR then error(routed, 0) end
                if routed then return true end
                holdAndFace()
                AA.moveReason = "holding -- no route to the band spot keeps off the enemy"
                return true
            end

            -- === WHEN THE LINE IS BLOCKED, ROUTE INSTEAD OF DEFLECTING ====
            --
            -- Owner 2026-08-23, on Mugambala: "i just got stuck on the stairs
            -- and my team member died".
            --
            -- Chase does NOT use the navmesh. It drives straight at the point,
            -- and when its LiDAR says the line is blocked it picks a sideways
            -- detour (Steering:_chaseTick "PROACTIVE DEFLECTION"). Against a
            -- pillar that works -- go around. Against STAIRS it is exactly
            -- wrong: the rays read the steps as a wall, so it slides along the
            -- bottom instead of going up, which is the reported symptom.
            --
            -- The A* can climb them. Measured live from the owner's position on
            -- 1911 at the moment he was stuck: 6 of 7 walkable directions routed
            -- at 15 and 30 yd, up to 16 waypoints, and the team centre 13 yd
            -- away routed in 6. The route existed; nothing asked for it.
            --
            -- So: straight line while the line is CLEAR (cheap, responsive, and
            -- what makes the glue feel immediate), routed path when it is not.
            -- _moveFor also puts this through the REASONS gate, so the cast-hold
            -- applies to the routed branch for free.
            local lineBlocked = false
            if Lidar and Lidar.LosBlocked then
                local okL, b = pcall(function()
                    return Lidar:LosBlocked(px, py, pz, gx, gy, gz)
                end)
                lineBlocked = okL and b and true or false
            end

            -- A clear ray is not a walkable line: the arena grid gets a say
            -- too (see _chaseLineBlocked). A no-op outside a baked arena.
            lineBlocked = self:_chaseLineBlocked(lineBlocked, px, py, pz, gx, gy, gz)

            -- *** A RAMP YOU CANNOT CLIMB IS NOT LINE-OF-SIGHT BLOCKED. ***
            --
            -- Owner 2026-08-27: *"the issue isnt falling off a ledge. the issue
            -- is the bot doesnt knoww the height of the ramps and trys to jump up
            -- a ramp that its not possible... the wall is too tall for the jump.
            -- we should path to the lower point of the eldge then jump up"*.
            --
            -- The branch above decides Chase-vs-route on LosBlocked alone, and
            -- that is exactly why this failed: you can SEE the top of a ramp
            -- perfectly. The line is clear, so it Chased -- and Chase is glue with
            -- "no list, no arrival, no stuck tracking" (steering.lua:882), so it
            -- drove straight into a wall too tall to jump and stayed there.
            --
            -- The obstacle is HEIGHT, and nothing in that decision looked at
            -- height. ArenaNav:FloorZ has been able to answer this the whole time,
            -- and the A* already carries CLIMB_MAX = 5.0 -- so routing finds the
            -- ramp by itself. We simply never asked it to route, because LoS said
            -- everything was fine.
            --
            -- That IS "path to the lower point then jump up": the A* walks the
            -- reachable cells, so the route it returns goes round via wherever the
            -- ascent is actually climbable.
            --
            -- FloorZ returns nil on the coarse grid's 0-sentinel blocks (12-35% of
            -- every map, see its own header) -- nil means "no data", never "same
            -- height", so an unknown reads as not-blocked and we keep today's
            -- behaviour rather than routing on a guess.
            local heightBlocked = false
            do
                local AN = AA.ArenaNav
                if AN and AN.IsAvailable and AN:IsAvailable() and AN.FloorZ then
                    local myZ  = AN:FloorZ(px, py, pz)
                    local goZ  = AN:FloorZ(gx, gy, gz)
                    if type(myZ) == "number" and type(goZ) == "number"
                        and (goZ - myZ) > JUMP_ASCENT then
                        heightBlocked = true
                        AA.Log:Debug(LOG,
                            "goal is %.1fyd above us (jump clears %.1f) -- routing, not chasing",
                            goZ - myZ, JUMP_ASCENT)
                    end
                end
            end

            if lineBlocked or heightBlocked then
                if S.StopChase then pcall(function() S:StopChase() end) end
                self:_applyWiggle(false)
                -- Band path: the straight line keeps off the foes, but the
                -- route round this block need not -- plan it avoiding them.
                if bandGoal then self._routeAvoid = self:_avoidList(foes) end
                local okR, routed = pcall(self._routeAroundBlock, self, gx, gy, gz)
                self._routeAvoid = nil
                if not okR then error(routed, 0) end
                if routed then
                    return true
                end
                -- Routing refused (no path, or holding for a cast). Fall through
                -- to Chase rather than standing still: a deflected approach is
                -- worse than a route and better than nothing.
            end

            AA.moveReason = "staying with the team"
            -- Band path: stop BAND_BUCKET_YD * 0.75 (1.5 yd) short, not 8. The
            -- band parks only within ONE 2-yd bucket of its best spot, and we
            -- approach from wherever we were -- usually the foe side. An 8-yd
            -- stop left the healer ~8 yd short on that side: four buckets out,
            -- so the park test failed every tick and it never parked. 1.5 yd
            -- lands inside the window from any direction.
            local stopR = bandGoal and (BAND_BUCKET_YD * 0.75) or 8
            pcall(function() S:Chase(gx, gy, gz, stopR) end)
            -- Ghost Wolf on a long catch-up -- to where we are actually going.
            if bandGoal then self:_chaseSpeed(px, py, gx, gy)
            else self:_chaseSpeed(px, py, cx, cy) end
            self:_applyWiggle(true)
            return true
        end
        -- No Chase available: fall through to the old brain rather than freeze.
    end

    local curHeal = healCount(px, py, pz)

    -- === ENEMY LoS FOR HEALERS (Settings -> Combat, toggle) ================
    --
    -- Owner, on a resto shaman: "ive been stood infront of a coffin and cant
    -- cast over it / through it, but bot didnt move?"
    --
    -- The healer brain scores a spot by heal COUNT and nothing else, and the
    -- early-out below holds without a single trace once everyone is healable.
    -- Standing at that coffin the team was fully coverable, so the bot was in a
    -- spot it considered perfect -- it never asked whether we could HIT
    -- anything, because nothing in this path ever asked.
    --
    -- WHAT THIS DELIBERATELY IS NOT. The owner removed the enemy-DISTANCE term
    -- on 2026-08-11 because repositioning for distance cost heals and lives.
    -- This is a LoS term, not a distance term, and heal count still dominates
    -- absolutely: a candidate that heals FEWER than where we stand can never be
    -- chosen for LoS, and a strictly better HEALING spot always outranks a
    -- LoS-recovering one. So this can only ever break a tie in our favour.
    --
    -- Returns the enemy position only when there is a real, actionable gap:
    -- toggle on, a live hostile target, and no LoS to it from here.
    local function enemyBlocked()
        if not (AA.Config and AA.Config:Get("pvp.healer_enemy_los", true)) then return end
        local hostile = false
        pcall(function()
            hostile = UnitExists and UnitExists("target")
                and UnitCanAttack and UnitCanAttack("player", "target")
                and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost("target")) and true or false
        end)
        if not hostile then return end
        local ex, ey, ez = unitPos("target")
        if not ex then return end
        if not Lidar:LosBlocked(px, py, pz, ex, ey, ez) then return end
        return ex, ey, ez
    end
    local ex, ey, ez = enemyBlocked()

    -- FREEZE FIX (early-out): if we already heal EVERYONE from here, the ring search
    -- below can only ever return "hold" -- so skip its ~72 LoS traces entirely and
    -- just hold and heal. This is the COMMON healer state (positioned, holding) and
    -- it drops per-tick cost from hundreds of traces to zero. The heavy search still
    -- runs the instant a teammate drops out of heal range/LoS.
    -- `not ex` added: when we are blocked from our target, the ring search
    -- below is the only thing that can fix it, so we must not early-out past it.
    if curHeal >= nfr and not ex then
        holdAndFace()
        return true
    end

    -- Ring-sample for a spot that heals MORE of the team than where we stand.
    -- HEAL COUNT is the ONLY criterion (owner 2026-08-11: no enemy-distance term) --
    -- a candidate that heals fewer than, or the same as, where we already stand can
    -- never be chosen, so we never move just to gain distance. The ring reaches
    -- ~22yd, so a big move happens over several ticks.
    local best, bestHeal = nil, curHeal
    local bestLos      -- heals no worse than here AND can see the target
    for _, r in ipairs(HEAL_RADII) do
        for i = 0, 11 do
            local a = (i / 12) * (math.pi * 2)
            local cx, cy = px + math.cos(a) * r, py + math.sin(a) * r
            if not Lidar:LosBlocked(px, py, pz, cx, cy, pz) then   -- reachable
                local h = healCount(cx, cy, pz)
                if h > bestHeal then
                    best, bestHeal = { x = cx, y = cy, z = pz }, h
                end
                -- `h >= curHeal` is the guard that keeps healing dominant: a
                -- spot that heals fewer people is never taken for LoS, however
                -- good the angle. First acceptable candidate wins -- the radii
                -- are walked smallest-first, so that is also the nearest.
                if ex and not bestLos and h >= curHeal
                        and not Lidar:LosBlocked(cx, cy, pz, ex, ey, ez) then
                    bestLos = { x = cx, y = cy, z = pz }
                end
            end
        end
    end

    -- A strictly better HEALING spot always wins. Only when there is none do we
    -- spend the move on regaining sight of the target.
    local intent = "stay_healable"
    if not best and bestLos then
        best, intent = bestLos, "stay_castable"
    end

    -- Arena mesh validation (plan Task 8): snap the chosen spot onto the grid
    -- and refuse a ledge lip before it is ever handed to _moveFor. No-op
    -- outside a meshed arena (_validateDest returns x,y,z unchanged then).
    if best then
        local vx, vy, vz = self:_validateDest(best.x, best.y, best.z)
        if vx then best.x, best.y, best.z = vx, vy, vz else best = nil end
    end

    if best then
        -- Heal COVERAGE is the only thing that moves a healer now. Owner 2026-08-11:
        -- removed the "stay away from enemies" term entirely -- it made us heal less
        -- and die more (constantly repositioning for distance instead of casting).
        -- We move ONLY to a spot that heals MORE of the team, and otherwise hold and
        -- heal. Real survival still runs via the SEPARATE reasons flee_aoe /
        -- flee_low_hp / break_los_cc; this is just positioning-for-healing.
        self:_moveFor(intent, best.x, best.y, best.z)
    else
        holdAndFace()
    end
    return true
end

-- DEV harness. /run AA.BotMove:ToggleHealTest() -- keeps you in LoS+range of your
-- party. Needs actual party members (a skirmish/arena); solo it finds none.
function BotMove:ToggleHealTest()
    if self._healTest then
        self._healTest:Cancel(); self._healTest = nil
        self:_stopSteer()
        AA.Log:Info(LOG, "heal-position test OFF")
        return false
    end
    if AA.Steering and AA.Steering.SetMode then
        pcall(function() AA.Steering:SetMode("steer") end)
    end
    self._healTest = C_Timer.NewTicker(TICK, function()
        pcall(function() BotMove:MaintainHealPosition() end)
    end)
    AA.Log:Info(LOG, "heal-position test ON -- needs party members; "
        .. "AA.BotMove:ToggleHealTest() from the agent bridge to stop")
    return true
end

-- === PREP-PHASE FOLLOW: move out of the gates with the team ===============
--
-- Owner (2026-08-10): before combat, stay within ~15yd of the team and follow
-- them. Shared by every backliner (healer and caster). We follow the CENTROID of
-- the living teammates, not any one of them, so a single teammate peeling off
-- does not drag us across the map. A move triggers only past FOLLOW_TRIGGER and
-- then closes to FOLLOW_CLOSE, so it does not re-fire right at the boundary.
local FOLLOW_TOKENS  = { "party1", "party2", "party3", "party4" }
local FOLLOW_TRIGGER = 15   -- yards; past this from the team centre, catch up
local FOLLOW_CLOSE   = 8    -- yards; settle back to here (hysteresis)

function BotMove:_prepFollow()
    local px, py, pz = playerPos()
    if not px then return false end
    local cx, cy, cz, n = 0, 0, 0, 0
    for _, tok in ipairs(FOLLOW_TOKENS) do
        local alive = UnitExists and UnitExists(tok)
            and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost(tok))
        if alive then
            local fx, fy, fz = unitPos(tok)
            if fx then cx, cy, cz, n = cx + fx, cy + fy, cz + fz, n + 1 end
        end
    end
    if n == 0 then self:_stopSteer(); return false end   -- solo: nobody to follow
    cx, cy, cz = cx / n, cy / n, cz / n
    local dx, dy = cx - px, cy - py
    local d = (dx * dx + dy * dy) ^ 0.5
    if d <= FOLLOW_TRIGGER then self:_stopSteer(); return true end   -- close enough
    -- Aim to a point FOLLOW_CLOSE short of the centre, on the line from us to it,
    -- so we settle inside the group instead of running to its exact middle.
    local gx, gy, gz
    if d > 0.01 then
        gx, gy, gz = cx - (dx / d) * FOLLOW_CLOSE, cy - (dy / d) * FOLLOW_CLOSE, cz
    else
        gx, gy, gz = cx, cy, cz
    end
    -- FOE GUARD (healer only). MEASURED 2026-10-30, Solo Shuffle: the gates
    -- opened, the DPS charged, and this follow kept the healer 3-5 yd behind
    -- them while the nearest foe closed 77 -> 35 -> 11 yd -- the combat flag
    -- flipped only on contact, and the healer was CC'd on arrival. The team
    -- may go in; the healer does not take a step that brings it closer to a
    -- seen foe AND lands inside PREP_FOE_GUARD of it. A foe we cannot see reads
    -- (0,0) from ObjectPosition (measured, same session) and is skipped.
    if playerArchetype() == "HEALER" then
        for _, tok in ipairs(ENEMY_TOKENS) do
            local ex, ey = unitPos(tok)
            if ex and not (ex == 0 and ey == 0)
                and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost(tok)) then
                local gdx, gdy = ex - gx, ey - gy
                local pdx, pdy = ex - px, ey - py
                local toGoal = (gdx * gdx + gdy * gdy) ^ 0.5
                if toGoal < BotMove.PREP_FOE_GUARD
                    and toGoal < (pdx * pdx + pdy * pdy) ^ 0.5 then
                    self:_stopSteer()
                    AA.moveReason = "holding back -- enemy ahead (prep)"
                    return true
                end
            end
        end
    end
    self:_moveFor("follow_team", gx, gy, gz)
    return true
end
-- Yards. A field, not a file-level local: this chunk is at the 200-local cap.
BotMove.PREP_FOE_GUARD = 30

-- === CASTER POSITIONING: hold LoS + cast range to the ENEMY target ========
--
-- Owner (2026-08-10): a caster keeps LoS and casting range to its ENEMY target
-- so it can keep a cast rolling -- the damage mirror of the healer staying in
-- range of friendlies. Anchored on the current target when it is hostile and
-- alive; the rotation is what chooses that target. Same ring-sample +
-- reachability as the healer, scored on "can I cast the target from here"
-- (in range AND in LoS). UnitCanAttack is truthiness-tested inside the pcall.
local CAST_RANGE = 40   -- yards; typical caster range
local CAST_RADII = { 5, 8, 11, 14, 18, 22 }

function BotMove:MaintainCasterPosition()
    local Lidar = AA.Lidar
    if not (Lidar and Lidar.LosBlocked) then return false end
    local hostile = false
    pcall(function()
        hostile = UnitExists and UnitExists("target")
            and UnitCanAttack and UnitCanAttack("player", "target")
            and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost("target")) and true or false
    end)
    if not hostile then self:_stopSteer(); return false end
    local tx, ty, tz = unitPos("target")
    if not tx then self:_stopSteer(); return false end
    local px, py, pz = playerPos()
    if not px then return false end

    local function castableFrom(sx, sy, sz)
        local dx, dy = tx - sx, ty - sy
        return (dx * dx + dy * dy) ^ 0.5 <= CAST_RANGE
            and not Lidar:LosBlocked(sx, sy, sz, tx, ty, tz)
    end

    -- Already in a good spot: stop moving, but HOLD FACING on the target and
    -- wiggle. Two reasons the face goal is set here rather than left to the
    -- engine: a caster should look at what it is casting at anyway, and the
    -- wiggle only runs while a face goal exists (that is what distinguishes
    -- "deliberately holding" from "idle", so an out-of-combat bot does not
    -- shuffle on the spot). It cannot fight the engine's own facing any more --
    -- since engine_host wraps FaceDirection, both go through the same
    -- rate-limited turn and agree.
    -- _applyWiggle AFTER _stopSteer, which switches the wiggle off by design.
    if castableFrom(px, py, pz) then
        self:_stopSteer()
        if AA.Steering and AA.Steering.HoldFacing then
            pcall(function() AA.Steering:HoldFacing(tx, ty) end)
        end
        self:_applyWiggle(true)
        return true
    end

    -- Out of LoS or range: nearest reachable spot we CAN cast the target from.
    local best
    for _, r in ipairs(CAST_RADII) do
        for i = 0, 11 do
            local a = (i / 12) * (math.pi * 2)
            local sx, sy = px + math.cos(a) * r, py + math.sin(a) * r
            if not Lidar:LosBlocked(px, py, pz, sx, sy, pz) and castableFrom(sx, sy, pz) then
                best = { x = sx, y = sy, z = pz }; break
            end
        end
        if best then break end
    end

    -- Arena mesh validation (plan Task 8): same snap-or-reject as the healer
    -- brain above. No-op outside a meshed arena.
    if best then
        local vx, vy, vz = self:_validateDest(best.x, best.y, best.z)
        if not vx then
            -- DANGER MUST NOT COST US THE CAST. Added 2026-09-05 with the
            -- areatrigger id fix, for the same reason as the melee plant point
            -- and the healer's out-of-range branch: we only reach here because
            -- the target is OUT of LoS or range, so holding casts NOTHING. The
            -- ring above takes the FIRST castable spot and breaks, so one
            -- rejected candidate used to end the whole search and stop us dead.
            -- Standing in a circle we can cast from beats standing safe and
            -- silent, and _escapeAoe (prio 100) outranks this brain and pulls us
            -- out between casts. Standability is still required.
            vx, vy, vz = self:_validateDest(best.x, best.y, best.z, true)
        end
        if vx then best.x, best.y, best.z = vx, vy, vz else best = nil end
    end

    if best then self:_moveFor("stay_castable", best.x, best.y, best.z) else self:_stopSteer() end
    return true
end

-- DEV harness. /run AA.BotMove:ToggleCasterTest() -- target an enemy (a dummy)
-- and it keeps you in LoS + cast range of it. The caster counterpart of
-- ToggleHealTest; combat-phase logic only, not gated on real combat.
function BotMove:ToggleCasterTest()
    if self._casterTest then
        self._casterTest:Cancel(); self._casterTest = nil
        self:_stopSteer()
        AA.Log:Info(LOG, "caster-position test OFF")
        return false
    end
    if AA.Steering and AA.Steering.SetMode then
        pcall(function() AA.Steering:SetMode("steer") end)
    end
    self._casterTest = C_Timer.NewTicker(TICK, function()
        pcall(function() BotMove:MaintainCasterPosition() end)
    end)
    AA.Log:Info(LOG, "caster-position test ON -- target an enemy; "
        .. "AA.BotMove:ToggleCasterTest() from the agent bridge to stop")
    return true
end

-- === MELEE POSITIONING: glue to the enemy target (rogue stays BEHIND) =======
--
-- Owner (2026-08-11): "build the melee brain. All melee can just be glued to the
-- target -- EXCEPT rogues, who need to be BEHIND the enemy for their abilities."
-- The melee counterpart of the caster brain: anchored on the current hostile
-- target (the rotation chooses it), close to melee range and hold.
--
-- WHY WE DON'T set arenabot for melee (unlike heal/caster): vendored Spell.lua
-- force-faces whenever arenabot is set, which the owner did NOT want on melee
-- (the WW-monk auto-face complaint). So this brain drives movement through OUR
-- steering path (never the rotation's arenabot-gated BotForceMove blocks) and
-- manages facing itself -- HoldFacing only while STOPPED in melee, so the
-- character faces the target to land abilities without a global face-lock.
--
-- ROGUE BEHIND: reuses the ENGINE'S OWN behind geometry (subtlety/draws.lua):
-- "behind" is the 180-degree half-disc opposite the target's facing, i.e. the
-- bearing target.rotation + pi. We plant just inside melee on that bearing, and
-- treat "already behind AND in melee" as good enough so a spinning target does
-- not send us chasing an exact point. ObjectFacing can be a tainted SECRET on
-- this build, so the whole behind computation runs inside a pcall and degrades
-- to a plain glue if the facing read is unusable.
--
-- The Outlaw GAP-CLOSER (Grappling Hook) is NOT cast here -- the Outlaw rotation
-- already ground-casts it via grapplingHook:SmartAoE when its "Auto Hook Chase"
-- setting is on (rogue/outlaw/auto-hook-chase.lua), independent of arenabot. On
-- foot we just keep closing; the hook, when it fires, simply gets there faster.
local MELEE_RANGE = 5      -- yd; within this of the target counts as "in melee"
-- HYSTERESIS. Owner 2026-08-13: melee "very clunky, slow to attack". The log
-- showed steering starting and stopping about once a second for a whole match:
--   following 2 waypoints / stopped: stopped / following 3 waypoints / stopped
-- Cause: a SINGLE threshold. `if inMelee then holdOnTarget()` stopped steering
-- the instant the target was within MELEE_RANGE, and the next heavy tick (5Hz)
-- found it just outside again and re-pathed. An arena target crosses a 5yd line
-- constantly, so the brain flip-flopped between _stopSteer and _moveFor forever.
--
-- Each re-issue is not free: Steering:MoveTo rebuilds a path and calls Follow(),
-- which resets the follow state machine INCLUDING the progress tracker -- which
-- is why the same log also shows "goal unreachable (no progress 1.5s)" against a
-- target we were plainly chasing.
--
-- Two radii instead of one: stop when we get inside SETTLE, and do not move
-- again until the target is beyond REENGAGE. The gap is the dead band, so normal
-- target jitter cannot restart movement.
local MELEE_SETTLE   = 3.5   -- yd; close enough -- stop moving
local MELEE_REENGAGE = 7.0   -- yd; only start moving again beyond this

-- === MELEE REACH IS NOT A FLAT 5 YARDS ====================================
--
-- The three radii above are compared against a CENTRE-TO-CENTRE distance, but
-- WoW measures melee reach edge-to-edge: roughly 5 yards PLUS the combat reach
-- of both units. On arena players the difference is well under a yard and
-- nobody notices, which is why this went unseen -- these numbers were tuned in
-- arena. On a large PvE model it is not small: a boss can carry several yards
-- of combat reach, so a flat 5 reports "not in melee" while we are already
-- swinging, and the brain keeps walking us further into the model.
--
-- The framework this engine implements draws exactly this distinction: its
-- `unit.distance` SUBTRACTS combat reach and bounding radius, and
-- `distanceLiteral` is the raw value. Everything here was comparing the
-- literal distance against thresholds meant for the adjusted one.
-- See MD/02-engine/awful-framework.md, [AWF-17] finding 1.
--
-- SECRET-SAFE, and defaults to 0: an absent, unreadable or nonsense reach
-- reproduces the previous behaviour exactly, so the worst case of this change
-- is the code we had before. The comparison is inside the pcall with the read,
-- because comparing a SECRET is what throws.
local function combatReachOf(unit)
    local r = 0
    if unit == nil then return r end
    pcall(function()
        local v = tonumber(unit.combatReach)
        -- Sanity bound: a bad read must not push the stop distance out to
        -- somewhere the bot would never close on.
        if v and v > 0 and v < 15 then r = v end
    end)
    return r
end

-- Total reach bonus for a melee engagement: theirs plus ours.
local function meleeReachBonus(unit)
    local LN = AA.Engine
    return combatReachOf(unit) + combatReachOf(LN and LN.player)
end
local STICK_DIST  = 3.0    -- yd; DEFAULT plant distance (Arena "Glue distance" slider overrides)
local BEHIND_TOL  = 1.5    -- yd; close enough to the behind spot -> hold
-- BEHIND ARC HYSTERESIS + RE-PLANT FLOOR. Measured from a full Outlaw skirmish
-- (2026-08-13, 22:45-22:47): even after the distance hysteresis landed, steering
-- still churned ~1.7 events/sec, and the shape gives the cause away --
--   22:46:37 following 3 waypoints / arrived (3 waypoints)
--   22:46:38 following 3 waypoints / arrived (3 waypoints)
-- It REACHES the plant, then a new one appears immediately. The behind point is
-- derived from the target's facing, so it orbits every time the target turns --
-- and arena players spin constantly, precisely to deny a rogue their back.
--
-- A single arc test cannot settle: at exactly pi/2 a spinning target flips us in
-- and out of "behind" every tick. So entering and leaving use DIFFERENT arcs --
-- claim behind at the rear half, only give it up once clearly out toward the
-- front -- and a re-plant cannot be issued more often than the floor below.
--
-- The floor is the important half. Chasing an exact spot behind a spinning
-- target is unwinnable by construction; being in melee and roughly behind is
-- what actually lands abilities, and the rotation does not care about the rest.
local BEHIND_ARC_ENTER = math.pi * 0.5    -- rad; rear half-disc -> we are behind
local BEHIND_ARC_EXIT  = math.pi * 0.34   -- rad; only concede once clearly front
local BEHIND_REPLANT_S = 0.75             -- s; minimum between behind re-plants
-- Owner-tunable glue distance (Arena panel, melee only). Same namespace the arena
-- script writes: CFG "arenapvp." .. "meleeGlue".
local MELEE_GLUE_KEY = "arenapvp.meleeGlue"

-- The target's facing angle (radians) via the raw native, or nil. Kept separate
-- so a tainted/secret read is contained by the caller's pcall.
local function targetFacing()
    local f = Host.ObjectFacing
    if type(f) ~= "function" then return nil end
    local ok, r = pcall(f, "target")
    if ok and type(r) == "number" then return r end
    return nil
end

-- === CC-ASSIST TARGET: go where the rotation's DRAW says to go ============
--
-- Owner 2026-08-13: "the rogue rotation has draws for when we should get behind
-- someone to kidney... the bot doesnt target those enemies when those draws are
-- live for that enemy."
--
-- The rotation computes a CC opportunity, draws a marker on the unit, and will
-- cast at that unit directly -- Outlaw's Kidney-on-healer is `ns.kidneyHealerPrimed()`
-- and it casts on `enemyHealer` (rogue/outlaw/spells.lua:2392), NOT on our
-- current target. So the cast is willing; what was missing is that the glue kept
-- us parked on a different unit, out of range, and the window closed unused.
--
-- HOW THIS READS THE ROTATION WITHOUT EDITING IT. aa/rotations/** is re-vendored
-- by tools/vendor_rotation.py, so an edit there is silently overwritten -- the
-- same trap as aa/ported. But the rotation namespace is OURS: the loader passes
-- it as the third vararg and keeps it at LN.__ns (aa/core/engine_bridge.lua:637),
-- so the predicates the rotation defines on `ns` are readable from here. Host
-- side, survives re-vendoring, no rotation file touched.
--
-- Deliberately POSITIONING ONLY -- it does not change the player's target. The
-- rotation already casts these at the unit directly, so range was the whole gap,
-- and force-targeting would fight the engine's own auto-target (score.lua) for
-- no gain.
--
-- Each entry: a predicate name on ns, and where the unit comes from. Extend as
-- other specs expose their own; an absent predicate is simply skipped, so a
-- rotation that has never heard of this costs nothing.
-- Two shapes, because the rotation uses both:
--   kind="bool"  predicate returns true/false; the unit is LN[<unit>].
--   kind="unit"  predicate RETURNS the unit itself (or nil).
--
-- Order matters -- first live signal wins. The sap opener is first because it
-- only exists during the prep phase (it self-gates on `not player.combat`), so it
-- can never contend with the in-combat entries below it.
local ASSIST_SIGNALS = {
    -- Outlaw: the SAP OPENER. Owner 2026-08-14: "at the start of arena, we should
    -- go and sap the person that the engine draws a sap icon for". This is the very
    -- function behind that icon (rogue/outlaw/spells.lua:4227), and it returns
    -- the unit the icon is drawn on, so we are guaranteed to walk to whoever the
    -- draw points at rather than guessing at our own opener target.
    { pred = "sapOpenerDrawTarget", kind = "unit", prep = true },
    -- Outlaw / Subtlety: kidney the enemy healer.
    { pred = "kidneyHealerDrawReady", kind = "bool", unit = "enemyHealer" },
    -- Outlaw: blind. Same shape.
    { pred = "blindDrawReadyNoRange", kind = "bool", unit = "enemyHealer" },
}

-- STICKY PICK -- the cure for "it flicks between all enemies really quickly"
-- (owner 2026-08-18, seen on the stealth/sap opener).
--
-- The scan below returns the FIRST predicate that matches, rebuilt from scratch
-- every tick. Nothing remembered the previous answer, so with several enemies
-- satisfying a predicate -- exactly the stealth opener case, where every enemy is
-- sappable -- the winner changed tick to tick and the bot fanned across all of
-- them instead of walking to one.
--
-- So the answer is HELD: once a unit is picked, keep returning it while it still
-- validates, and only re-scan when it stops. This is deliberately the weakest form
-- of hysteresis -- no timer, no score, no cooldown -- because the flicker is not a
-- close-scores problem that needs a margin; it is the absence of any memory at all.
--
-- Cleared on stop (see _stopSteer) so a new match never inherits a dead unit.
local stickyAssist, stickyAssistPred, stickyAssistPrep

-- Is the held pick still worth holding? It must still exist, be alive, AND its own
-- predicate must still say yes -- the last part matters because the sap window
-- CLOSES when the gates open (the predicate stops returning a unit), and without
-- re-asking it we would hold a sap target into a fight we should already be DPSing.
local function stickyStillGood(ns)
    if not stickyAssist then return false end
    local good = false
    pcall(function()
        good = (stickyAssist.exists and not stickyAssist.dead) and true or false
    end)
    if not good then return false end
    local fn = stickyAssistPred and ns[stickyAssistPred]
    if type(fn) ~= "function" then return false end
    local ok, res = pcall(fn)
    return (ok and res) and true or false
end

function BotMove:_clearAssistSticky()
    stickyAssist, stickyAssistPred, stickyAssistPrep = nil, nil, nil
end

function BotMove:_assistTarget()
    local LN = AA.Engine
    local ns = LN and LN.__ns
    if type(ns) ~= "table" then return nil end
    -- Held pick first: re-scanning and THEN comparing would still let a
    -- higher-priority signal steal the unit mid-approach, which is the flicker.
    if stickyStillGood(ns) then
        return stickyAssist, stickyAssistPred, stickyAssistPrep
    end
    self:_clearAssistSticky()
    for i = 1, #ASSIST_SIGNALS do
        local sig = ASSIST_SIGNALS[i]
        local fn = ns[sig.pred]
        if type(fn) == "function" then
            local ok, res = pcall(fn)
            if ok and res then
                -- kind="unit" hands back the unit; kind="bool" names it instead.
                local u = (sig.kind == "unit") and res or LN[sig.unit]
                -- `exists` is a plain field on an engine unit but can be a SECRET
                -- under taint, so the comparison happens inside the pcall, not
                -- just the read (see the midnight-secret-value rule).
                local good = false
                pcall(function() good = (u and u.exists and not u.dead) and true or false end)
                if good then
                    -- Hold it, so the next tick returns this same unit rather than
                    -- re-running the scan and possibly landing elsewhere.
                    stickyAssist, stickyAssistPred, stickyAssistPrep = u, sig.pred, sig.prep
                    return u, sig.pred, sig.prep
                end
            end
        end
    end
    return nil
end

function BotMove:MaintainMeleePosition()
    local hostile = false
    pcall(function()
        hostile = UnitExists and UnitExists("target")
            and UnitCanAttack and UnitCanAttack("player", "target")
            and not (UnitIsDeadOrGhost and UnitIsDeadOrGhost("target")) and true or false
    end)
    local px, py, pz = playerPos()
    if not px then return false end

    -- CC-ASSIST OVERRIDE, resolved BEFORE the target requirement.
    --
    -- A live draw means the rotation is ready to act on a unit that is NOT our
    -- target, so glue to THAT unit while the window is open. It must come first
    -- because the SAP OPENER runs in the prep phase, when there is no hostile
    -- target at all -- requiring one would skip the only window sap is castable
    -- in, which is exactly the reported problem.
    --
    -- The override is self-cancelling: once the predicate stops naming a unit
    -- (sap: the moment combat starts) the next tick falls straight back to the
    -- ordinary target glue. That is the "then DPS" step and it needs no state.
    --
    -- Rogue-behind is skipped while assisting -- Sap, Kidney and Blind have no
    -- behind requirement, and orbiting for one would burn the window.
    local assistUnit, assistWhy
    local tx, ty, tz
    -- The object the distance is measured to, kept alongside the position so
    -- its combat reach can be read below. Every branch that sets tx sets this.
    local tunit
    do
        local u, why, isPrep = self:_assistTarget()
        if u then
            local ax, ay, az = unitPos(u)
            if ax then
                tx, ty, tz = ax, ay, az
                tunit = u
                assistUnit, assistWhy = u, why
            end
        end

        -- TARGET IT TOO, but only for a PREP-phase signal (the sap opener).
        -- Owner: "then target that enemy".
        --
        -- The rotation does not need this -- it casts at the unit directly
        -- (spells.lua:4321 `spell_2:Cast(sapOpenerDrawTarget, ...)`) -- so this is
        -- for the player's benefit: the unit frame matches what the bot is about
        -- to open on.
        --
        -- PREP ONLY, deliberately. In combat the engine's own auto-target
        -- (score.lua) is actively choosing a target, and setting it from here
        -- every tick would fight it and flap. Out of combat nothing else is
        -- contending. Guarded so it fires once per unit rather than every tick --
        -- TargetUnit is a protected call and re-issuing it 5x/sec is both wasteful
        -- and a detectable pattern.
        if assistUnit and isPrep and self._assistTargeted ~= assistUnit then
            local prot = AA.Engine and AA.Engine.protected
            -- POINTER, not the unit object: protected.TargetUnit passes straight
            -- through to the raw TargetUnit, and the engine's own callers hand it
            -- a pointer (objects.lua:4730, Spell.lua:2611). Passing the table
            -- would silently do nothing.
            local ptr = assistUnit.pointer or assistUnit.truePointer
            if prot and type(prot.TargetUnit) == "function" and ptr then
                local ok = pcall(function() prot.TargetUnit(ptr) end)
                -- Latch on success OR failure: retrying a refused target every
                -- tick would spam a protected call for the whole prep phase.
                self._assistTargeted = assistUnit
                if not ok then
                    AA.Log:Debug(LOG, "assist target failed for %s", tostring(assistWhy))
                end
            end
        elseif not assistUnit then
            self._assistTargeted = nil   -- window closed; allow a fresh set later
        end
    end

    -- No assist: fall back to the real target, which must exist and be attackable.
    --
    -- THE RED LINE IS THE THIRD SIGNAL, and it has to be honoured HERE as well as
    -- at the gate. _positionByRole enters this function on
    -- `_assistTarget() or bestEnemyTarget() or hasHostileTarget()`; if this
    -- re-derived only `hostile`, the one case the bestEnemyTarget trigger exists
    -- for -- engine has scored an enemy, red line drawn, nothing hard-targeted
    -- yet -- would fall straight through to _stopSteer() and return false. The
    -- bot would stop trailing the team and still not engage, which is the fix
    -- looking like it works while doing nothing.
    --
    -- Caught by sweeping for this exact shape (one rule encoded in two places)
    -- after the HEALING livelock, which was the same mistake in petbattle.lua.
    -- A gate and the code it hands off to must agree by CONSTRUCTION.
    if not assistUnit then
        if hostile then
            tx, ty, tz = unitPos("target")
            tunit = AA.Engine and AA.Engine.target
        else
            -- Walk to whoever the line points at until the hard target catches up.
            local bet = bestEnemyTarget()
            if bet then tx, ty, tz = unitPos(bet); tunit = bet end
        end
        if not tx then self:_stopSteer(); return false end
    end

    local isRogue = (playerClassToken() == "ROGUE") and not assistUnit
    local tdx, tdy = tx - px, ty - py
    local dist = (tdx * tdx + tdy * tdy) ^ 0.5

    -- Shift all three radii out by the pair's combat reach. The BAND WIDTH is
    -- preserved, so the hysteresis tuned in arena still behaves identically
    -- there (reach ~0); only the centre of the band moves, and only on models
    -- big enough for it to matter.
    local reach     = meleeReachBonus(tunit)
    local meleeRange = MELEE_RANGE + reach
    local settleAt   = MELEE_SETTLE + reach
    local reengageAt = MELEE_REENGAGE + reach

    local inMelee = dist <= meleeRange

    -- Hysteresis latch (see MELEE_SETTLE/MELEE_REENGAGE). _meleeHold is "we are
    -- parked on the target"; it only clears when the target genuinely runs away,
    -- not when it steps a few inches past a single radius.
    if dist <= settleAt then
        self._meleeHold = true
    elseif dist > reengageAt then
        self._meleeHold = false
    end
    -- Deliberately NOT reset anywhere else: a target swap changes tx/ty, so the
    -- distance test re-evaluates on the very next tick and the latch follows it.

    -- GLUE DISTANCE in yards, owner-tunable (Arena panel "Glue distance" slider,
    -- melee only). Under Chase this is the STOP RADIUS -- we drive forward until
    -- inside it and hold there -- so the setting means literally what it says.
    --
    -- The old `clamp to MELEE_RANGE - 0.5` is GONE. It existed because the
    -- previous plant-and-path approach needed its plant point to land inside
    -- melee range or the arrive test never settled and the character jittered.
    -- Chase has no plant point and no arrive test, so the clamp only served to
    -- silently cap the slider at 4.5 -- which would have made the widened
    -- 1-15yd range a lie. Clamped to a sane band instead.
    local stickDist = STICK_DIST
    do
        local v = AA.Config and AA.Config:Get(MELEE_GLUE_KEY, STICK_DIST)
        if type(v) == "number" and v > 0 then stickDist = v end
    end
    if stickDist < 1 then stickDist = 1 end
    if stickDist > 15 then stickDist = 15 end
    -- A player does not stand at an exact glue distance. Re-roll a small offset
    -- every few seconds so the melee dance does not trace the same circle twice.
    do
        local nowS = (GetTime and GetTime()) or 0
        if nowS >= (self._stickJitAt or 0) then
            self._stickJit = (math.random() * 2 - 1) * 0.8
            self._stickJitAt = nowS + 2.5 + math.random() * 5.0
        end
        stickDist = stickDist + (self._stickJit or 0)
        if stickDist < 1 then stickDist = 1 elseif stickDist > 15 then stickDist = 15 end
    end

    -- FACING NUDGE (safety). Keep the face goal pointed at the LIVE target on every
    -- tick we are in melee range -- not only when we settle. Steering:FacePoint
    -- no-ops while a MoveTo is active, so this NEVER drags the reposition off
    -- course; it only pre-arms the turn, so the instant steering goes idle (arrival,
    -- or between reposition reissues) the character is already turning to face the
    -- target and abilities land. Out of melee we are closing from range -> face the
    -- travel, so clear it. This is the only facing driver for melee (arenabot, and
    -- thus the vendored force-face, stays OFF), so it must run every tick.
    if AA.Steering then
        if inMelee and AA.Steering.HoldFacing then
            pcall(function() AA.Steering:HoldFacing(tx, ty) end)
        elseif AA.Steering.StopFacing then
            pcall(function() AA.Steering:StopFacing() end)
        end
    end

    -- Hold in melee and keep facing the target (pre-armed above).
    local function holdOnTarget()
        self:_stopSteer()
        if AA.Steering and AA.Steering.HoldFacing then
            pcall(function() AA.Steering:HoldFacing(tx, ty) end)
        end
        return true
    end

    -- === GLUE ============================================================
    --
    -- Owner 2026-08-13: "we need to GLUE, the target we have, we need to be
    -- within 5 yards of them at ALL times."
    --
    -- Continuous pursuit of the LIVE target via Steering:Chase -- no path, no
    -- plant point, no arrival. The plant-and-path approach this replaces could
    -- not do glue by construction: it pathed to where the target WAS, arrived,
    -- found it had moved, and re-planted, which is the arrive/re-plant churn the
    -- 22:45-22:47 skirmish log is full of.
    --
    -- stickDist (the Arena "Glue distance" slider, yards) is the stop radius, so
    -- the setting now means exactly what it says.
    local S = AA.Steering
    if S and S.Chase then
        local cx, cy, cz = tx, ty, tz
        local fx, fy                      -- optional separate face point

        -- ROGUE: prefer the back, but ONLY once already glued. Glue is the
        -- requirement; being behind is a bonus, and chasing a behind point from
        -- range just means never closing. Facing stays on the TARGET.
        if isRogue and dist <= meleeRange then
            pcall(function()
                local rot = targetFacing()
                if not rot then return end
                local bearing = math.atan2(py - ty, px - tx)
                local dd = math.abs(rot - bearing)
                if dd > math.pi then dd = (math.pi * 2) - dd end
                local wasBehind = self._behindLatch
                local arc = wasBehind and BEHIND_ARC_EXIT or BEHIND_ARC_ENTER
                self._behindLatch = (dd >= arc)
                if not self._behindLatch then
                    local a = rot + math.pi
                    cx = tx + math.cos(a) * (stickDist * 0.75)
                    cy = ty + math.sin(a) * (stickDist * 0.75)
                    cz = tz
                    fx, fy = tx, ty       -- walk to the back, keep looking at them
                end
            end)
        end

        AA.moveReason = assistWhy and ("CC assist: " .. assistWhy) or "glued to target"
        pcall(function() S:Chase(cx, cy, cz, stickDist, fx, fy) end)
        self:_chaseSpeed(px, py, cx, cy)   -- Ghost Wolf when closing from range
        self:_applyWiggle(true)
        return true
    end

    -- FALLBACK: no Chase available (older steering). Keep the previous
    -- plant-and-path behaviour so melee still functions rather than standing still.
    local gx, gy   -- desired stand point
    if isRogue then
        -- Behind = opposite the target's facing (engine's own definition). If we
        -- are ALREADY behind and in melee, hold; else plant on the behind bearing.
        local behindOK = pcall(function()
            local rot = targetFacing()
            if not rot then error("no facing") end
            -- Are we already in the behind half-disc? bearing target->player vs facing.
            local bearing = math.atan2(py - ty, px - tx)
            local d = math.abs(rot - bearing)
            if d > math.pi then d = (math.pi * 2) - d end
            -- Arc hysteresis: it takes BEHIND_ARC_ENTER to CLAIM behind, but only
            -- falling inside BEHIND_ARC_EXIT to lose it. A target spinning across
            -- a single boundary would otherwise flip this every tick.
            local wasBehind = self._behindLatch
            local arc = wasBehind and BEHIND_ARC_EXIT or BEHIND_ARC_ENTER
            local behindNow = (d >= arc)
            self._behindLatch = behindNow

            -- `self._meleeHold or inMelee`: once parked, the distance latch keeps
            -- us parked while still behind, so a rogue does not re-path every
            -- time a spinning target nudges us past MELEE_RANGE.
            if (self._meleeHold or inMelee) and behindNow then
                gx, gy = px, py        -- already behind & in range: stay put
            elseif self._behindPlantAt
                    and (now() - self._behindPlantAt) < BEHIND_REPLANT_S then
                -- Planted recently -- hold rather than issue another path. This
                -- is the guard that actually stops the orbit: a spinning target
                -- invalidates the plant faster than we can ever walk to it, so
                -- without a time floor we re-path forever and arrive nowhere.
                --
                -- Deliberately NOT gated on wasBehind: that would expire after a
                -- single tick (the latch is updated just above), which is exactly
                -- no cooldown at all.
                gx, gy = px, py
            else
                local a = rot + math.pi
                gx = tx + math.cos(a) * stickDist
                gy = ty + math.sin(a) * stickDist
                self._behindPlantAt = now()
            end
        end)
        if not behindOK then gx, gy = nil, nil end   -- facing unreadable -> glue
    end

    if not gx then
        -- Glue: hold while the hysteresis latch says we are parked; else plant
        -- stickDist from the target on our own approach line so we stop at the
        -- edge, not inside the model. The latch replaces a bare `if inMelee`,
        -- which is what made this start/stop every tick.
        if self._meleeHold then return holdOnTarget() end
        local d = dist
        local ux, uy = (px - tx), (py - ty)
        if d < 0.01 then ux, uy, d = 1, 0, 1 end
        gx = tx + (ux / d) * stickDist
        gy = ty + (uy / d) * stickDist
    end

    -- Reached the stand point? (rogue behind spot, or the glue plant.)
    local ddx, ddy = gx - px, gy - py
    if (ddx * ddx + ddy * ddy) ^ 0.5 <= BEHIND_TOL then return holdOnTarget() end

    -- Arena mesh validation (plan Task 8): snap the plant point onto the grid
    -- and refuse a ledge lip -- hold on the target rather than steer to an
    -- invalid spot. No-op outside a meshed arena.
    local vx, vy, vz = self:_validateDest(gx, gy, pz)
    if not vx then
        -- *** A MELEE THAT WILL NOT CLOSE IS A MELEE THAT DOES NOTHING. ***
        --
        -- Added 2026-09-05 with the areatrigger id fix. Until then the danger
        -- test inside _validateDest could not see an areatrigger at all (t.id is
        -- a visual id -- see aoeConsider), so it never rejected a plant point for
        -- danger and this `hold` branch only ever meant "off-mesh or a ledge".
        -- The moment triggers became visible, the common case became a DK or Ret
        -- standing in his OWN Death and Decay / Consecration: the plant point is
        -- inside the circle by definition, every tick rejects it, and the melee
        -- stands at range hitting nothing for the whole round.
        --
        -- Same resolution as the healer's out-of-range branch above (see "out of
        -- heal range + only spots are in AoE"): being inside a circle still lets
        -- us attack, and _escapeAoe (prio 100) outranks this brain and pulls us
        -- back out between swings. So re-validate for STANDABILITY ONLY and
        -- close; hold only when the spot is genuinely unstandable, which is the
        -- one thing no amount of damage output can fix.
        local dvx, dvy, dvz = self:_validateDest(gx, gy, pz, true)
        if not dvx then return holdOnTarget() end
        -- THROTTLED: this branch is re-entered every tick for as long as the
        -- target stands in his own Consecration, and an unthrottled line here is
        -- the mistake that produced 678 identical slow-tick warnings.
        local tnow = now()
        if (tnow - (self._meleeAoeLogAt or 0)) >= 3 then
            self._meleeAoeLogAt = tnow
            AA.Log:Debug(LOG, "melee plant point is in enemy AoE -- closing anyway (escape has priority)")
        end
        vx, vy, vz = dvx, dvy, dvz
    end

    self:_moveFor("close_range", vx, vy, vz)
    return true
end

-- DEV harness. /run AA.BotMove:ToggleMeleeTest() -- target an enemy (a dummy or a
-- duelling partner) and it keeps you glued in melee; on a rogue it keeps you
-- behind. Combat-phase logic only, not gated on real combat -- mirrors the caster
-- and heal test harnesses.
function BotMove:ToggleMeleeTest()
    if self._meleeTest then
        self._meleeTest:Cancel(); self._meleeTest = nil
        self:_stopSteer()
        if AA.Steering and AA.Steering.StopFacing then pcall(function() AA.Steering:StopFacing() end) end
        AA.Log:Info(LOG, "melee-position test OFF")
        return false
    end
    if AA.Steering and AA.Steering.SetMode then
        pcall(function() AA.Steering:SetMode("steer") end)
    end
    self._meleeTest = C_Timer.NewTicker(TICK, function()
        pcall(function() BotMove:MaintainMeleePosition() end)
    end)
    AA.Log:Info(LOG, "melee-position test ON -- target an enemy; "
        .. "AA.BotMove:ToggleMeleeTest() from the agent bridge to stop")
    return true
end

AA.BotMove = BotMove
bindEngineContract()   -- in case the engine is already up at load time
pcall(installStompTrace)   -- ditto: AA_ENGINE_LOADED has already fired by now
return BotMove
