-- aa/systems/fleeing.lua
-- Run away before dying, without pulling anything else on the way out.
--
-- === WHY THIS EXISTS =====================================================
--
-- Owner, 2026-09-28: "flee - health is low, our own TTD is likely unless we run
-- away. we run back to road avoiding pulling any extra mobs!!!!!"
--
-- === WHAT WAS ALREADY HERE, AND WHY IT IS NOT ENOUGH ======================
--
-- aa/systems/threat.lua has ShouldFlee(), and it has NO CALLERS anywhere in the
-- codebase -- dead since it was ported. It is also purely a COUNT: "are N or
-- more things hitting me". That is a real signal and this file uses it, but on
-- its own it is the wrong question. Three level-appropriate mobs are survivable;
-- one that has taken you to 12% is not.
--
-- So the decision is health AND rate AND count, not any one of them.
--
-- === TIME TO DEATH IS MEASURED, NOT GUESSED ==============================
--
-- The owner asked for TTD specifically. There is no damage-taken API to read, so
-- it comes from watching the health bar: keep a short ring of (time, health%)
-- samples and fit the slope. That is honest about what it is -- a projection
-- from the last few seconds -- and it degrades to "no opinion" rather than to a
-- confident wrong number when the bar has not moved or cannot be read.
--
-- === RUNNING AWAY IS NOT RUNNING ANYWHERE ================================
--
-- "avoiding pulling any extra mobs" is the hard half and it is what makes this
-- more than "move backwards". The escape point is chosen by scoring candidate
-- bearings on how far the WHOLE path stays from every known hostile, not just
-- how far it is from the ones currently hitting us -- fleeing into a fresh camp
-- is how a survivable fight becomes a corpse run.
--
-- === IT SHIPS OFF ========================================================
--
-- This moves the character, at low health, away from where the operator left
-- it. That is the most disruptive thing anything in this project does on its
-- own, and it has never been run on a live character. It defaults OFF and the
-- Questing page says why.
local Host, AA = ...

local Fleeing = { name = "Fleeing" }

local LOG = "Fleeing"
local CFG = "flee."

local DEF = {
    enabled    = false,  -- see the header: this moves the character. Off until proven.
    healthPct  = 25,     -- below this, consider running
    ttdSecs    = 6,      -- ...or if we are this close to dying at the current rate
    minEngaged = 1,      -- and something is actually hitting us
    distance   = 45,     -- how far to run
    safeYards  = 18,     -- a candidate must clear every hostile by this much
    maxSecs    = 20,     -- give up on one escape after this long
}

local function cfg(key)
    if not AA.Config then return DEF[key] end
    local v = AA.Config:Get(CFG .. key, DEF[key])
    if v == nil then return DEF[key] end
    return v
end
local function num(key) return tonumber(cfg(key)) or DEF[key] end
local function bool(key)
    local v = cfg(key)
    if v == nil then return DEF[key] and true or false end
    return v and true or false
end

-- === THE PURE CORE =======================================================

-- Seconds until health reaches zero at the rate of the last few samples, or nil
-- when there is no opinion to give.
--
-- `samples` is a list of { t = <seconds>, hp = <percent> }, oldest first.
--
-- NIL RATHER THAN A BIG NUMBER when health is flat or rising. "We will die in
-- 9999 seconds" reads as a number and invites arithmetic; nil reads as what it
-- is, which is no opinion, and every caller here treats it that way.
function Fleeing._ttd(samples)
    if type(samples) ~= "table" or #samples < 2 then return nil end
    local first, last = samples[1], samples[#samples]
    if not (type(first) == "table" and type(last) == "table") then return nil end
    local dt = (tonumber(last.t) or 0) - (tonumber(first.t) or 0)
    local dhp = (tonumber(first.hp) or 0) - (tonumber(last.hp) or 0)
    -- Too short a window is noise, not a trend.
    if dt <= 0.5 then return nil end
    if dhp <= 0 then return nil end          -- flat or healing: no opinion
    local rate = dhp / dt                     -- percent per second
    if rate <= 0 then return nil end
    return (tonumber(last.hp) or 0) / rate
end

-- === THE RACE: THE TARGETS' TIME TO DIE AGAINST OURS (2026-10-14) ========
--
-- Owner, after three deaths in ten minutes in the Dark Enforcer camp: "we
-- should look at the targets TTD before we flee too, and how many mobs we have
-- agro on us, we need to calculate should we flee, should we stay and fight
-- then rest" -- and: "we need to look at our targets time to die, TTD".
--
-- The third death is the case: 10% health against a Dark Enforcer on 3%; the
-- health line said flee, it chased us down and we died nine seconds into the
-- run. Its TTD was under a second.
--
-- `mobs` is a list of { hp = <percent>, ttd = <seconds or nil> } for every
-- living attacker; `rate` is our damage on the target in percent per second
-- (what turns an un-hit attacker's health into a TTD -- same-level mobs, same
-- health pool); `ourTtd` is ours (Fleeing._ttd), nil when health is not falling.
-- Returns the seconds to kill them ALL (one after another: the sum), or nil
-- when any of it cannot be told -- a nil is a question, never "easy".
function Fleeing._killTime(mobs, rate)
    if type(mobs) ~= "table" or #mobs == 0 then return nil end
    local total = 0
    for i = 1, #mobs do
        local m = mobs[i]
        local t = type(m) == "table" and tonumber(m.ttd) or nil
        if not t then
            local hp = type(m) == "table" and tonumber(m.hp) or nil
            if not (hp and type(rate) == "number" and rate > 0) then return nil end
            t = hp / rate
        end
        total = total + t
    end
    return total
end

Fleeing.RACE = {
    WIN    = 0.8,   -- kill time under this share of our TTD: stay and win
    LOSE   = 1.25,  -- kill time over this multiple of our TTD: we are losing
    EARLY_HP = 50,  -- ...and at or under this health, leave while we can
    LOW_HP_UNKNOWN = 10, -- at or under this, a flat hp window says nothing: no "stay"
    LOW_HP_TOP_MOB = 50, -- at or under 5%, never "stay" against an attacker above this %
    LOW_HP_FLOOR = 5,
    -- A run needs TIME. Live, 23:21 the same evening: "losing the race: need
    -- 6.6s to kill, we last 5.0s at 35% -- leaving" and dead two seconds into
    -- a 480 yd run -- a melee mob runs as fast as we do and hits our back all
    -- the way, and the flee dropped the target, so the rotation's Evasion (35%)
    -- never went off. Under ESCAPE_SECS of life, the fight is the better bet
    -- whenever it is anywhere near (NEAR x our TTD).
    ESCAPE_SECS = 10,
    NEAR   = 1.5,
}

-- "stay" (the targets die first -- fight on, then rest), "lose" (they will
-- outlast us -- leave now), or nil (cannot tell, or too close to call: the
-- health rules decide as before).
--
-- `ourKnown` says our health HAS been read over the window: only then is a nil
-- ourTtd "not falling". Unread health is a question -- never "stay".
function Fleeing._race(killTime, ourTtd, ourKnown, ctx)
    if type(killTime) ~= "number" then return nil end
    do
        local hp = type(ctx) == "table" and tonumber(ctx.hp) or nil
        local top = type(ctx) == "table" and tonumber(ctx.topMobHp) or nil
        if hp and top and hp <= Fleeing.RACE.LOW_HP_FLOOR and top > Fleeing.RACE.LOW_HP_TOP_MOB then
            return nil      -- never "we last" at <= 5% with a healthy attacker on us
        end
    end
    if type(ourTtd) ~= "number" then
        if ourKnown ~= true then return nil end
        -- A FLAT SAMPLE AT VERY LOW HEALTH IS NOT A TREND (live 2026-11-08,
        -- "not fleeing at 1% health ... we last (health not falling)" and dead
        -- seconds later: mobs hit every ~2s, the 3s window just fell between
        -- two hits). At <= LOW_HP_UNKNOWN with someone on us it is a question.
        local hp = type(ctx) == "table" and tonumber(ctx.hp) or nil
        if hp and hp <= Fleeing.RACE.LOW_HP_UNKNOWN then return nil end
        -- Our health is not falling: nothing is winning a race against us.
        return "stay"
    end
    local R = Fleeing.RACE
    if killTime <= ourTtd * R.WIN then return "stay" end
    if ourTtd < R.ESCAPE_SECS then
        -- Too late to run: fight it out if it is close at all.
        if killTime <= ourTtd * R.NEAR then return "stay" end
        return nil
    end
    if killTime >= ourTtd * R.LOSE then return "lose" end
    return nil
end

-- Should we run? Returns a reason string, or nil.
--
-- BOTH GATES, not either. Something must actually be hitting us -- a character
-- at 10% standing in a field is not fleeing, it is resting, and that is
-- aa/systems/resting.lua's job. And then EITHER health is below the floor OR the
-- projection says we are about to die anyway.
function Fleeing._wants(hpPct, ttd, engaged, c)
    c = c or {}
    local floor = c.healthPct or DEF.healthPct
    local ttdFloor = c.ttdSecs or DEF.ttdSecs
    local minEngaged = c.minEngaged or DEF.minEngaged
    if (tonumber(engaged) or 0) < minEngaged then return nil end
    if type(hpPct) == "number" and hpPct <= floor then
        return ("health %d%% with %d on us"):format(hpPct, engaged)
    end
    if type(ttd) == "number" and ttd <= ttdFloor then
        return ("dead in %.0fs at this rate"):format(ttd)
    end
    return nil
end

-- How safe is a candidate escape point? Higher is better; nil means REFUSED.
--
-- The score is the distance to the NEAREST hostile, because the nearest one is
-- what decides whether we get away -- averaging would let a candidate that runs
-- straight past one mob outscore a slightly shorter one that passes none.
--
-- REFUSED when anything is inside `safe`. A destination that pulls a fresh mob
-- is not an escape, and the owner was emphatic about that half.
function Fleeing._score(cx, cy, threats, safe)
    safe = tonumber(safe) or DEF.safeYards
    if type(threats) ~= "table" then return nil end
    local nearest
    for i = 1, #threats do
        local th = threats[i]
        local tx, ty = tonumber(th.x), tonumber(th.y)
        if tx and ty then
            local dx, dy = cx - tx, cy - ty
            local d = math.sqrt(dx * dx + dy * dy)
            if not nearest or d < nearest then nearest = d end
        end
    end
    -- Nothing known to avoid: any direction is as good as any other, and a
    -- neutral score lets the caller fall back on its own ordering.
    if not nearest then return 0 end
    if nearest < safe then return nil end
    return nearest
end

-- Candidate bearings, in radians, as a ring. Deterministic so the same situation
-- always produces the same escape -- a bot that picks a different direction each
-- tick oscillates on the spot.
function Fleeing._bearings(n)
    n = tonumber(n) or 12
    if n < 1 then n = 1 end
    local out = {}
    for i = 0, n - 1 do out[#out + 1] = (i / n) * 2 * math.pi end
    return out
end

-- The best escape point, or nil when every direction is refused.
--
-- Ties break toward running AWAY from the threats rather than across them: with
-- two equally safe bearings, the one pointing away from the centroid wins.
function Fleeing._best(px, py, threats, distance, safe, bearings)
    distance = tonumber(distance) or DEF.distance
    bearings = bearings or Fleeing._bearings(12)
    -- Where the trouble is, on average, so a tie can be broken sensibly.
    local cx, cy, n = 0, 0, 0
    for i = 1, #(threats or {}) do
        local th = threats[i]
        if tonumber(th.x) and tonumber(th.y) then
            cx, cy, n = cx + th.x, cy + th.y, n + 1
        end
    end
    local hasCentroid = n > 0
    if hasCentroid then cx, cy = cx / n, cy / n end

    local best
    for i = 1, #bearings do
        local b = bearings[i]
        local x = px + math.cos(b) * distance
        local y = py + math.sin(b) * distance
        local s = Fleeing._score(x, y, threats or {}, safe)
        if s then
            -- Away-ness: how much further from the centroid this lands us.
            local away = 0
            if hasCentroid then
                local d0 = math.sqrt((px - cx) ^ 2 + (py - cy) ^ 2)
                local d1 = math.sqrt((x - cx) ^ 2 + (y - cy) ^ 2)
                away = d1 - d0
            end
            if not best or s > best.score or (s == best.score and away > best.away) then
                best = { x = x, y = y, score = s, away = away, bearing = b }
            end
        end
    end
    return best
end

-- === THE LIVE LAYER ======================================================

local SAMPLE_WINDOW = 5      -- seconds of health history to keep

local function pct(cur, max)
    local c = AA.UnwrapNum and AA.UnwrapNum(cur) or tonumber(cur)
    local m = AA.UnwrapNum and AA.UnwrapNum(max) or tonumber(max)
    if not (c and m) or m <= 0 then return nil end
    return (c / m) * 100
end

function Fleeing:_sample(t)
    local hp
    pcall(function() hp = pct(UnitHealth("player"), UnitHealthMax("player")) end)
    if not hp then return nil end
    self._hist = self._hist or {}
    self._hist[#self._hist + 1] = { t = t, hp = hp }
    -- Drop anything older than the window. A long history would smooth away the
    -- burst that matters -- the last two seconds are what kill you.
    while #self._hist > 1 and (t - self._hist[1].t) > SAMPLE_WINDOW do
        table.remove(self._hist, 1)
    end
    return hp
end

-- Everything hostile we can see, as flat { x, y } -- not just what is on us.
-- The whole point is to avoid what is NOT hitting us yet.
local function hostiles()
    local out = {}
    local OM = AA.ObjectManager
    if not OM then return out end
    pcall(function()
        for _, u in ipairs(OM:List("enemies")) do
            if not u.dead then
                local okP, x, y = pcall(function() return u.position() end)
                if okP and x and y then out[#out + 1] = { x = x, y = y } end
            end
        end
    end)
    return out
end

-- === THE FLAG IS ONLY AS FRESH AS THE LAST TICK =========================
--
-- Review, 2026-10-08, CRITICAL. This was `return self._fleeing`, a flag the
-- questing retreat (QuestTick, below) raises and only QuestTick lowers. Half
-- the bot stands down on it -- the Classic framework refuses every cast at an
-- enemy, every swing and every turn; AA.Defend, AA.Facing, PvETargeting and
-- looting do nothing -- so a flag nobody is left to lower is a character that
-- is hit and does not answer, for as long as the session lasts. And QuestTick
-- stops being called the moment the operator presses Stop or Pause, the
-- character dies, or the tick throws.
--
-- So a questing retreat that has not been ticked for RETREAT_STALE seconds IS
-- NOT a retreat: this answers false and forgets it. The quest engine ticks at
-- 0.1-0.4 s, so two seconds is five missed ticks at the slowest setting, not a
-- hiccup. Fleeing:EndRetreat is the same thing done at once, by name, for the
-- callers that know they are stopping.
local RETREAT_STALE = 2

-- ...BUT "FIVE MISSED TICKS" IS ONLY TRUE AT THE SHIPPED TICK (review N3,
-- 2026-10-07). The slider (aa/scripts/questing.lua) lets quest.engine.tick go
-- up to 2.0 s, and QuestTick asks IsFleeing() BEFORE it stamps _tickAt -- so at
-- a 2 s tick every tick found its own retreat "stale", dropped it and started
-- another. Stale is THREE of the engine's own ticks, never under 2 s. The
-- interval is the one the running ticker was created with
-- (QuestEngine._tickSecs), else the setting; when neither reads, the bound is
-- the longest it could be (3 x 2.0 s) -- an unreadable tick is not a fast one.
-- Stop, pause and death do not wait for any of this: they end the retreat by
-- name (EndRetreat, from the engine's _releaseGuards).
local RETREAT_STALE_TICKS   = 3
local RETREAT_STALE_UNKNOWN = 6
local function retreatStale()
    local tick
    pcall(function()
        local QE = AA.QuestEngine
        tick = QE and tonumber(QE._tickSecs) or nil
        if not tick and AA.Config and AA.Config.Get then
            tick = tonumber(AA.Config:Get("quest.engine.tick", nil))
        end
    end)
    if type(tick) ~= "number" or not (tick > 0) then return RETREAT_STALE_UNKNOWN end
    return math.max(RETREAT_STALE, RETREAT_STALE_TICKS * tick)
end
Fleeing._retreatStale = retreatStale

function Fleeing:IsFleeing()
    if not self._fleeing then return false end
    local r = self._retreat or self._feign
    if r then
        local now = (GetTime and GetTime()) or 0
        if (now - (self._tickAt or r.at or now)) > retreatStale() then
            self._retreat, self._fleeing, self._feign = nil, nil, nil
            AA.Log:Info(LOG, "fleeing: over, the quest engine stopped ticking (stopped, paused, or dead)")
            return false
        end
    end
    return true
end

-- End a questing retreat NOW. For whoever stops the engine (QuestEngine:Stop,
-- its pause and dead branches). No rest is asked for and no cooldown is left:
-- this is not the retreat's own verdict on anything. Quiet when there is none.
-- ASK FOR A RETREAT. For a rotation that knows better than the health rules:
-- Classic.Flee("reason") lands here. The NEXT questing tick that is in combat
-- starts the same retreat the rules would (same run, same guards, same ending
-- when combat drops), skipping the health / attacker / race tests and the
-- cooldown left by an earlier one. It is a request, not an order: boxed in
-- (nowhere clear to run) it still fights on, and one made out of combat lapses
-- after `secs` (default 5) without starting anything. Returns true when taken.
function Fleeing:Force(why, secs)
    if self._retreat then return false end   -- already running
    local now = (GetTime and GetTime()) or 0
    local ttl = tonumber(secs)
    if not ttl or ttl <= 0 then ttl = 5 end
    self._forced = { why = tostring(why or "asked"), untilT = now + ttl }
    return true
end

function Fleeing:EndRetreat(why)
    if self._feign then
        self._feign, self._fleeing = nil, nil
        AA.Log:Info(LOG, "feign death: over, %s", tostring(why or "ended"))
    end
    if not self._retreat then return end
    self._retreat, self._fleeing = nil, nil
    AA.Log:Info(LOG, "fleeing: over, %s", tostring(why or "ended"))
end

function Fleeing:Stop(why)
    if self._fleeing then AA.Log:Info(LOG, "stopped fleeing: %s", tostring(why)) end
    self._fleeing, self._fleeAt, self._dest = nil, nil, nil
end

-- One tick. Returns a reason string while it owns the tick, nil otherwise.
function Fleeing:Tick()
    if not bool("enabled") then return nil end
    local t = (GetTime and GetTime()) or 0
    local hp = self:_sample(t)

    local engaged = 0
    pcall(function()
        if AA.Threat and AA.Threat.GetEngagedCount then engaged = AA.Threat:GetEngagedCount() end
    end)

    -- --- already running ---------------------------------------------------
    if self._fleeing then
        if (t - (self._fleeAt or t)) > num("maxSecs") then
            self:Stop("ran for long enough")
            return nil
        end
        if engaged == 0 then
            self:Stop("nothing on us any more")
            return nil
        end
        return ("running -- health %d%%"):format(hp or 0)
    end

    -- A tame in hand (QuestEngine._tameHold) is aborted by the engine at low
    -- health; no retreat is started on the beast being tamed before that.
    do
        local QE = AA.QuestEngine
        if QE and QE.TameHoldGuid and QE.TameHoldGuid() then return nil end
    end
    -- --- should we start? --------------------------------------------------
    local why = Fleeing._wants(hp, Fleeing._ttd(self._hist), engaged, {
        healthPct = num("healthPct"), ttdSecs = num("ttdSecs"),
        minEngaged = num("minEngaged"),
    })
    if not why then return nil end

    local px, py, pz
    pcall(function() px, py, pz = Host.ObjectPosition("player") end)
    if not (px and py) then return nil end

    local dest = Fleeing._best(px, py, hostiles(), num("distance"), num("safeYards"))
    if not dest then
        -- SURROUNDED. Every direction runs past something, so running is not an
        -- escape -- say so once and let the fight play out rather than sprinting
        -- into a second camp with 20% health.
        if not self._warnedBoxedIn then
            self._warnedBoxedIn = true
            AA.Log:Warn(LOG, "%s but every direction runs past something, standing and fighting.", why)
        end
        return nil
    end
    self._warnedBoxedIn = nil

    local z = pz
    -- Nearest layer to our own height: in a city GroundZ answers the buried
    -- terrain under the streets (map_travel.lua GroundZNear).
    if AA.MapTravel and AA.MapTravel.GroundZNear then
        pcall(function() z = AA.MapTravel.GroundZNear(dest.x, dest.y, pz) or pz end)
    end
    if not z then return nil end

    self._fleeing, self._fleeAt, self._dest = true, t, dest
    AA.Log:Warn(LOG, "%s: running %d yards, clearing everything by %d.",
        why, num("distance"), math.floor(dest.score))
    pcall(function()
        if AA.Navigation and AA.Navigation.MoveTo then
            AA.Navigation:MoveTo(dest.x, dest.y, z, function() end, nil,
                { owner = "combat", avoidInFlight = true })
        end
    end)
    return why
end

-- === THE QUESTING RETREAT ================================================
--
-- Owner, 2026-10-06, five deaths in one murloc camp in an evening: "identify
-- ways to keep the bot alive ... overpulling or standing too close to an agrod
-- mob can then make the agro chain". The last of them, off the client's log:
--
--   22:24:25 Threat Add detected! 2 -> 3 mobs
--   22:24:26 Threat Add detected! 3 -> 4 mobs
--   22:24:49 dead
--
-- Twenty-three seconds with four on a level 15 warrior, and nothing in the bot
-- considered leaving. Tick() above could have -- and NOTHING CALLS IT. It was
-- written, tested and never wired to a script (grep 2026-10-06: no caller in
-- aa/), and it ships off behind flee.enabled.
--
-- WHY THIS IS A SECOND ENTRY AND NOT A CALL TO Tick(). The contract differs in
-- every part that matters here, and bending Tick() to fit would change a tested
-- surface nobody has run live:
--
--   * WHEN. Tick: health under a floor OR a projected time to death, with one
--     attacker enough. Here: health under quest.flee_hp (30) AND at least
--     quest.flee_attackers (2) on us -- one mob at a third health is a fight,
--     not a rout -- or under 15 % with anything on us, or under the floor
--     with ONE attacker that is still at 60 % or more of its own health (a
--     fresh mob on a nearly dead character). The count comes from
--     AA.Threat:AttackerCount(), which answers nil for "cannot tell"; then only
--     the health-alone rule applies.
--   * WHERE. Tick scores twelve bearings against hostiles() -- the `enemies`
--     bucket, which is mobs already IN COMBAT. That steers round the fight and
--     is blind to the idle camp next door, the one thing a retreat must not
--     run into. Here: one long run to a known friendly hub, else back along
--     the ground we walked in over, else a hop to clear ground. See "THE RUN,
--     REDESIGNED" below.
--   * HOW IT ENDS. When combat DROPS (then AA.Rest is asked to rest and its
--     pull floor goes up to rest-until). Not on a timer: the first cut turned
--     to fight after 20 s and that killed the character.
--
-- THE TWO CANNOT BOTH RUN: QuestTick does not read flee.enabled and Tick() has
-- no caller. If Tick() is ever wired to a script, that script must not also be
-- the quest engine.
--
-- WHILE IT RUNS IsFleeing() is true. The quest engine returns before it picks,
-- targets or faces anything, and AA.Defend does not re-target (defend.lua). The
-- target is DROPPED on the way out: the Classic framework's Spell:Cast turns
-- the character to face its target before casting, and a rotation left holding
-- one would turn us round to look at what we are running from.
local RETREAT_CLEAR_YD = 40
local RETREAT_COOLDOWN = 30
local RETREAT_LAST_DITCH = 15
local RETREAT_FRESH_HP = 60    -- an attacker at or above this is "fresh"
local RETREAT_REACH    = 100   -- how far back along the trail a point may be
local RETREAT_RING_PAD = 3     -- yd past a ring's edge
local RETREAT_RECLEAR  = 0.5   -- s between dropping a target that came back
local RETREAT_DEF      = { hp = 30, attackers = 2 }

-- OVERPULLED: BAIL OUT EARLY. Live, 2026-10-08, a level 18 warrior that
-- Charged the Den Mother and got her four cubs with her:
--
--   16:24:34 combat: hp 87% attackers 4
--   16:24:40 attackers 5
--   16:24:54 fleeing: 27% health, 5 attackers
--   16:25:09 died while running
--
-- Twenty seconds with four and five on it before the floor (quest.flee_hp,
-- 30) said go -- and 27 % does not outrun five mobs. A fight with
-- combat.max_pull + OVERPULL_OVER_MAX or more on us (4 at the default) is not
-- the fight that was planned; at OVERPULL_HP or less it is left while there is
-- still the health to leave on. The SAME retreat: same run, same guards, same
-- cooldowns -- only the moment differs. The count is AA.Threat:AttackerCount()
-- and a count that will not read never triggers it (a nil is a question).
-- Constants, not settings: the slider this follows is combat.max_pull.
Fleeing.OVERPULL_HP       = 60
Fleeing.OVERPULL_OVER_MAX = 2
local MAX_PULL_DEF = 2     -- combat.max_pull's default (pull_control.lua DEFAULT_MAX)

-- === ADDS ARRIVING: DECIDE WHILE THERE IS HEALTH TO DECIDE WITH (2026-10-20)
--
-- Owner, 2026-10-20, after a day where deaths were 18% of a 5 h session:
-- "flee earlier when adds are arriving ... decide early whether to fight or
-- flee based on total incoming (count, levels, health %), not only at a fixed
-- hp threshold". The day's numbers (quest recorder + aa.log): 21 of the 24
-- deaths began with a retreat, and the retreat started at 15-43 % health in
-- every one but the four "overpulled" ones (56-58 %); the character was dead
-- 2 to 13 s later, every time. 12:08:05 Dustwind Cave: 3 -> 4 on us at 57 %,
-- dead nine seconds later. A run started at a quarter health is a corpse run
-- with extra steps.
--
-- So an ADD -- more on us than the pull was sized for (combat.max_pull) --
-- is a reason to leave EARLY, decided on what is coming in:
--
--   * ADDS_HP_LOSING: more than max_pull on us and the race (Fleeing._race)
--     says we are LOSING -- leave at this health or under, not at 30 %.
--   * ADDS_HP: more than max_pull on us and the race cannot tell yet (it needs
--     a second of falling health) -- leave at this health or under. A race
--     that says "stay" still wins: three mobs that die first are a fight.
--   * LEVELS COUNT: the count the rules read is the attackers WEIGHED by level
--     (Fleeing._weighed) when that is more than the head count -- a mob two
--     levels over us is more than one mob. Never less: a grey add still swings.
Fleeing.ADDS_HP_LOSING = 75
Fleeing.ADDS_HP        = 60
Fleeing.LEVEL_STEP     = 0.2   -- weight per level an attacker is above us
Fleeing.LEVEL_MAX      = 2     -- one attacker never weighs more than this

-- PURE. The attackers weighed by level: each 1 + LEVEL_STEP per level it is
-- above `playerLevel` (capped at LEVEL_MAX); a mob at or below our level, or
-- one whose level will not read, weighs 1. `levels` is a list of numbers (or
-- nils). nil when there is nothing to weigh or our level is unknown.
function Fleeing._weighed(levels, playerLevel)
    if type(levels) ~= "table" or #levels == 0 or type(playerLevel) ~= "number" then return nil end
    local w = 0
    for i = 1, #levels do
        local l = tonumber(levels[i])
        local one = 1
        if l and l > playerLevel then
            one = math.min(Fleeing.LEVEL_MAX, 1 + Fleeing.LEVEL_STEP * (l - playerLevel))
        end
        w = w + one
    end
    return w
end

-- PURE. (health %, attacker count or nil, { hp, attackers, fresh, overpull })
-- -> reason or nil. c.overpull is the attacker count at which the fight is an
-- overpull; nil -- not given -- and that rule is not applied.
function Fleeing._wantsRetreat(hp, attackers, c)
    c = c or RETREAT_DEF
    local floor = tonumber(c.hp) or RETREAT_DEF.hp
    local need = tonumber(c.attackers) or RETREAT_DEF.attackers
    if type(hp) ~= "number" then return nil end       -- a nil is a question
    -- The last-ditch line never sits ABOVE the floor the operator chose, which
    -- is also what makes a floor of 0 mean "never flee": nothing is under 0.
    local lastDitch = math.min(RETREAT_LAST_DITCH, floor)
    if attackers == nil then
        -- Cannot count them. Health alone, at the line where the count stops
        -- mattering.
        if hp < lastDitch then return "health alone" end
        return nil
    end
    if attackers < 1 then return nil end              -- nobody on us: that is resting
    if hp < lastDitch then return "last ditch" end
    if hp < floor and attackers >= need then return "outnumbered" end
    -- The count the pull rules read: heads, or heads weighed by level when
    -- that is more (ADDS ARRIVING, above).
    local n = attackers
    if type(c.weighed) == "number" and c.weighed > n then n = c.weighed end
    -- OVERPULLED (see OVERPULL_HP above). Not with a floor of 0: that is the
    -- operator saying "never flee", and it covers this too.
    local over = tonumber(c.overpull)
    if over and floor > 0 and n >= over and hp <= Fleeing.OVERPULL_HP then
        return "overpulled"
    end
    -- ADDS ARRIVING (above): more on us than the pull was sized for. The race
    -- decides how early: losing -> ADDS_HP_LOSING; cannot tell -> ADDS_HP;
    -- "stay" is the caller's to honour (it outranks every reason here).
    local adds = tonumber(c.adds)
    if adds and floor > 0 and n >= adds then
        if c.race == "lose" and hp <= Fleeing.ADDS_HP_LOSING then return "adds" end
        if c.race == nil and hp <= Fleeing.ADDS_HP then return "adds" end
    end
    -- A FRESH MOB ON A NEARLY DEAD CHARACTER (owner, 2026-10-07: "its killed
    -- something and went down to 30%HP, then attacked something else close
    -- by"). One attacker is not outnumbered, but one at RETREAT_FRESH_HP or
    -- more of its health against us under the floor is a fight already lost.
    -- c.fresh is the health % of the freshest thing on us; nil -- it would not
    -- read -- is not "fresh".
    if hp < floor and type(c.fresh) == "number" and c.fresh >= RETREAT_FRESH_HP then
        return "fresh"
    end
    return nil
end

-- === A RUN THAT CANNOT SUCCEED IS NOT A RETREAT (2026-11-08, classic_beta) ===
--
-- Measured live twice the same day on a Troll Hunter L9: "fleeing (running along
-- the road)" from Kul Tiras Sailors/Marines, hp 70 -> 0 in 12 s with four
-- attackers still adjacent at full health; and 48 -> 0 in 21 s from TWO, one of
-- them on 49% and never finished. A melee mob runs as fast as we do and swings
-- at our back the whole way; a road, a trail or "clear ground" is not a place
-- where it stops. Only a friendly hub ends a chase, and only if we live to
-- reach it. So the start of a run is judged on whether it can work:
--
--   * slowed: every attacker rooted / snared / held -> we do outrun them. Run.
--   * FINISH: the quickest kill among them is within FINISH_SECS (and at most
--     half the time we last) -> finish it, the fight is the shorter road.
--   * a HUB within reach: seconds to get there (dist / RUN_SPEED) against our
--     own measured time to die. Not in time (HUB_MARGIN) -> fight on.
--   * anything else (road, trail, clear ground): nothing safe is within reach
--     and they keep pace -> fight on.
--
-- Unknowns are questions: our TTD unread -> a hub run is allowed as before; a
-- mob time unread is not "finishable". PURE. c = { dest = {kind, dist, name},
-- ourTtd, mobs = {{hp, ttd}}, rate, slowed }. -> reason string (REFUSE) or nil.
Fleeing.FINISH_SECS = 4
Fleeing.RUN_SPEED   = 7
Fleeing.HUB_MARGIN  = 0.9
function Fleeing._futile(c)
    if type(c) ~= "table" then return nil end
    if c.slowed == true then return nil end
    local ourTtd = tonumber(c.ourTtd)
    local rate = tonumber(c.rate)
    local quickest
    if type(c.mobs) == "table" then
        for i = 1, #c.mobs do
            local m = c.mobs[i]
            local t = type(m) == "table" and tonumber(m.ttd) or nil
            if not t and type(m) == "table" and tonumber(m.hp) and rate and rate > 0 then
                t = tonumber(m.hp) / rate
            end
            if t and (not quickest or t < quickest) then quickest = t end
        end
    end
    if quickest and quickest <= Fleeing.FINISH_SECS and (not ourTtd or quickest <= ourTtd * 0.5) then
        return ("one of them dies in %.1fs -- finishing it"):format(quickest)
    end
    -- A SPEED ESCAPE READY TO GO (Sprint, see SPEED_ESCAPES): we do outrun them.
    if c.boost == true then return nil end
    -- OUTCLASSED (owner, 2026-11-20, issue #80: "yes flee"): an attacker far above
    -- us, or an elite, is a fight we lose by standing in it. Run even with nowhere
    -- safe in reach. (Finishing a dying mob, above, still wins.)
    if c.outclassed == true then return nil end
    local d = type(c.dest) == "table" and c.dest or nil
    if d and d.kind == "hub" and tonumber(d.dist) then
        local secs = tonumber(d.dist) / Fleeing.RUN_SPEED
        if ourTtd and secs >= ourTtd * Fleeing.HUB_MARGIN then
            return ("%s is %.0fs away and we last %.0fs"):format(tostring(d.name or "the hub"), secs, ourTtd)
        end
        return nil
    end
    return "nowhere safe within reach and they keep pace on foot"
end

-- Is this guard on? classic_beta only, switch combat.flee_guard (default on).
local function futileGuardOn()
    local fl
    pcall(function() fl = AA.Flavour and AA.Flavour.Get and AA.Flavour:Get() end)
    if fl ~= "classic_beta" then return false end
    local v = true
    pcall(function() if AA.Config then v = AA.Config:Get("combat.flee_guard", true) end end)
    return v ~= false
end
Fleeing._futileGuardOn = futileGuardOn

-- True when every living attacker is rooted, snared or held (nil reads = no).
local function attackersSlowed()
    local n, slow = 0, 0
    pcall(function()
        local list = AA.Threat and AA.Threat.GetEngagedUnits and AA.Threat:GetEngagedUnits() or {}
        for i = 1, #list do
            local u = list[i]
            pcall(function()
                if u.dead == true then return end
                n = n + 1
                if u.rooted == true or u.snared == true or u.stunned == true
                   or u.incapacitated == true or u.feared == true then slow = slow + 1 end
            end)
        end
    end)
    return n > 0 and slow == n
end

-- Health % of the freshest living unit on us, or nil when none reads.
local function freshestAttacker()
    local best
    pcall(function()
        local list = AA.Threat and AA.Threat.GetEngagedUnits and AA.Threat:GetEngagedUnits() or {}
        for i = 1, #list do
            local u = list[i]
            pcall(function()
                if u.dead == true then return end
                local hp = (AA.UnwrapNum or tonumber)(u.hp)
                if type(hp) == "number" and (not best or hp > best) then best = hp end
            end)
        end
    end)
    return best
end

-- The living attackers weighed by level (Fleeing._weighed), or nil when our
-- level or the list will not read -- then the head count stands alone.
local function attackersWeighed()
    local levels, pl = {}, nil
    pcall(function() pl = (AA.UnwrapNum or tonumber)(UnitLevel("player")) end)
    if type(pl) ~= "number" or pl <= 0 then return nil end
    local okL = pcall(function()
        local list = AA.Threat and AA.Threat.GetEngagedUnits and AA.Threat:GetEngagedUnits() or {}
        for i = 1, #list do
            local u = list[i]
            pcall(function()
                if u.dead == true then return end
                local l = (AA.UnwrapNum or tonumber)(u.level)
                -- An unreadable level is kept as false: it weighs one, like a
                -- mob at our level -- never nothing.
                levels[#levels + 1] = (type(l) == "number" and l > 0) and l or false
            end)
        end
    end)
    if not okL then return nil end
    -- (false, not nil, for an unread level: a nil would cut #levels short.
    -- _weighed weighs anything that is not a number as one.)
    return Fleeing._weighed(levels, pl)
end

-- === OUTCLASSED: TOO STRONG TO STAND AND FIGHT (issue #80, 2026-11-20) =====
--
-- The same line the quest engine draws for "too strong to pull out of the way"
-- (QuestEngine._wayInStrongWhy, issue #46): OUTCLASS_LEVELS or more above us,
-- or an elite class. PURE. units = { {level, classification, dead} }; an
-- unreadable level or class is no verdict (a nil is a question). -> why or nil.
Fleeing.OUTCLASS_LEVELS = 5
Fleeing.OUTCLASS_CLS = { elite = true, rareelite = true, worldboss = true }
function Fleeing._outclassedWhy(units, playerLevel, over, strongCls)
    if type(units) ~= "table" then return nil end
    over = tonumber(over) or Fleeing.OUTCLASS_LEVELS
    strongCls = type(strongCls) == "table" and strongCls or Fleeing.OUTCLASS_CLS
    for i = 1, #units do
        local u = units[i]
        if type(u) == "table" and u.dead ~= true then
            local l = tonumber(u.level)
            if l and type(playerLevel) == "number" and playerLevel > 0
                and (l < 0 or l >= playerLevel + over) then
                return l < 0 and "level ??" or ("level %d against our %d"):format(l, playerLevel)
            end
            if type(u.classification) == "string" and strongCls[u.classification] == true then
                return u.classification
            end
        end
    end
    return nil
end

-- Live: the engaged attackers, judged by Fleeing._outclassedWhy with the quest
-- engine's own thresholds when it is loaded. nil when nothing reads.
local function attackersOutclass()
    local units, pl = {}, nil
    pcall(function() pl = (AA.UnwrapNum or tonumber)(UnitLevel("player")) end)
    pcall(function()
        local list = AA.Threat and AA.Threat.GetEngagedUnits and AA.Threat:GetEngagedUnits() or {}
        for i = 1, #list do
            local u = list[i]
            pcall(function()
                local cls = u.classification
                if AA.Unwrap then cls = AA.Unwrap(cls) end
                units[#units + 1] = { level = (AA.UnwrapNum or tonumber)(u.level),
                                      classification = cls, dead = u.dead == true }
            end)
        end
    end)
    local over, strong
    pcall(function()
        local W = AA.QuestEngine and AA.QuestEngine.WAYIN
        if W then over, strong = W.maxOverLevels, W.strongCls end
    end)
    local ok, why = pcall(Fleeing._outclassedWhy, units, pl, over, strong)
    return ok and why or nil
end
Fleeing._attackersOutclass = attackersOutclass

-- Every living attacker's health over the last SAMPLE_WINDOW seconds, kept
-- on `self._mobHist` by guid. Returns the race's inputs: { {hp, ttd}, ... } and
-- our damage rate (percent per second on whatever is falling fastest).
function Fleeing:_sampleMobs(t)
    local hist = self._mobHist or {}
    self._mobHist = hist
    local seen, mobs, rate = {}, {}, nil
    pcall(function()
        local list = AA.Threat and AA.Threat.GetEngagedUnits and AA.Threat:GetEngagedUnits() or {}
        for i = 1, #list do
            local u = list[i]
            pcall(function()
                if u.dead == true then return end
                local g = (AA.Unwrap or function(v) return v end)(u.guid)
                local hp = (AA.UnwrapNum or tonumber)(u.hp)
                if g == nil or type(hp) ~= "number" then return end
                seen[g] = true
                local h = hist[g] or {}
                hist[g] = h
                h[#h + 1] = { t = t, hp = hp }
                while #h > 1 and (t - h[1].t) > SAMPLE_WINDOW do table.remove(h, 1) end
                local ttd = Fleeing._ttd(h)
                if ttd then
                    local r = (h[1].hp - h[#h].hp) / (h[#h].t - h[1].t)
                    if not rate or r > rate then rate = r end
                end
                mobs[#mobs + 1] = { hp = hp, ttd = ttd }
            end)
        end
    end)
    for g in pairs(hist) do if not seen[g] then hist[g] = nil end end
    return mobs, rate
end

-- HEALTH FROM THE CLIENT, NOT FROM THE ENGINE'S CACHE. Tester, 2026-10-15:
-- "keeps fleeing thinking 0% health although full" -- `fleeing: 0% health, 1
-- attackers`. AA.Engine.player.hp is a cached value only the engine's own tick
-- clears (aa/systems/rest.lua hit the same thing on 2026-10-13). So the client
-- is asked first (AA.HpPct: UnitHealth / UnitHealthMax, laundered); the cache
-- is the fallback only. A 0 on a character that is not dead is a bad read, and
-- a bad read is a question, not a reason to run.
local function playerHp()
    local hp
    pcall(function() if AA.HpPct then hp = AA.HpPct("player") end end)
    if type(hp) ~= "number" then
        pcall(function()
            local p = AA.Engine and AA.Engine.player
            if p then hp = (AA.UnwrapNum or tonumber)(p.hp) end
        end)
    end
    if type(hp) ~= "number" then return nil end
    if hp <= 0 then
        local dead
        pcall(function() dead = AA.SafeBool(nil, UnitIsDeadOrGhost, "player") end)
        if dead ~= true then return nil end
    end
    return hp
end
Fleeing._playerHp = playerHp

-- Where to run from (px, py): { x, y, z } or nil.
-- `veto(x, y)` true refuses a spot (one a judge has already turned down).
local function retreatPoint(px, py, pz, veto)
    local Aggro = AA.Aggro
    if not (Aggro and Aggro.ClearSpot and Aggro.Rings) then return nil end
    local okR, rings = pcall(Aggro.Rings, Aggro, RETREAT_REACH)
    if not okR or type(rings) ~= "table" then return nil end
    local padded = {}
    for i = 1, #rings do
        local g = rings[i]
        if type(g.x) == "number" and type(g.y) == "number" and type(g.r) == "number" then
            padded[#padded + 1] = { x = g.x, y = g.y, r = g.r + RETREAT_RING_PAD }
        end
    end
    local avoid, sx, sy = {}, 0, 0
    pcall(function()
        local list = AA.Threat and AA.Threat.GetEngagedUnits and AA.Threat:GetEngagedUnits() or {}
        for i = 1, #list do
            local u = list[i]
            local okP, x, y = pcall(function() return u.position() end)
            if okP and type(x) == "number" and type(y) == "number" then
                avoid[#avoid + 1] = { x = x, y = y }
                sx, sy = sx + x, sy + y
            end
        end
    end)
    local prefer
    if #avoid > 0 then
        local dx, dy = px - sx / #avoid, py - sy / #avoid
        if dx * dx + dy * dy >= 0.01 then prefer = math.atan2(dy, dx) end
    end
    -- NO TRAIL HERE. The trail is tried before this (nextDest),
    -- in one go; by the time a hop is wanted we are standing on that end, and
    -- "the newest clear breadcrumb" would be back toward the fight.
    return Aggro.ClearSpot({
        cx = px, cy = py, z = pz, reach = RETREAT_REACH,
        rings = padded, prefer = prefer,
        avoid = avoid, avoidYd = RETREAT_CLEAR_YD,
        radii = { RETREAT_CLEAR_YD + 5, RETREAT_CLEAR_YD + 20 },
        accept = function(x, y)
            if veto and veto(x, y) then return false end
            -- The nearest floor to our own height, as Tick() does.
            if AA.MapTravel and AA.MapTravel.GroundZNear and pz then
                local z = AA.MapTravel.GroundZNear(x, y, pz)
                if type(z) == "number" then return z end
            end
            return true
        end,
    })
end

-- === THE RUN, REDESIGNED 2026-10-07 AFTER IT KILLED THE CHARACTER ========
--
-- The first cut hopped: the nearest clear spot 40 yd back, then another, and
-- after 20 s it "turned to fight". Darkshore, two Twilight Disciples (casters):
--
--   19:29:13 fleeing: 27% health, 2 attackers, a fresh one at 100% -> 4552,329
--   19:29:24 arrived   19:29:25 following 14 waypoints   19:29:30 arrived ...
--   19:29:32 [Steering] forward held but not moving -- re-pressing forward.
--   19:29:33 fleeing: over -- still in combat, turning to fight after 20s (22% health)
--
-- and it died. Forty yards does not leash anything, least of all a caster; each
-- hop stopped and started the feet; and a timer that ends a retreat at 22 %
-- health with both mobs alive is a timer that kills. Owner: "it should run to
-- road and run along the road until we are out of combat, if we hit a target
-- every 10 seconds we then keep that enemy in combat with us... so we need to
-- run to road, keep running along the road or to a safe place with no enemies
-- till combat drops ... then we can return".
--
--   WHERE     ONE destination, far enough to leash. THE ROAD FIRST (corrected
--             by the owner the same evening: "the safe place is the road...
--             no enemies on the road" -- see RoadTarget and roadDest below):
--             the nearest road, then along it. With no road in reach, the
--             best known friendly hub (hubFor), else the far end of the
--             ground we walked in over, else a hop to clear ground
--             (retreatPoint -- all that is left when nothing is known). ONE Navigation:MoveTo, owner "combat";
--             aa/systems/nav.lua asks the server for road_weight 6 on every
--             route for as long as IsFleeing(), so it runs to the road and
--             along it. Re-asked ONLY on arrival (a hop or the trail's end,
--             with them still on us) or when stuck.
--   HOW LONG  Until combat DROPS: the flag down and nobody counted on us for
--             RETREAT_CALM seconds running. There is no "turn and fight"
--             timer any more. ARRIVING STILL IN COMBAT DOES NOT END IT: at a
--             road target the next leg goes further along the road; at a
--             hub the flee state is kept among the guards for
--             RETREAT_HUB_LINGER seconds and then the run goes on. The only
--             hand-backs are "cornered" and RETREAT_CAP (a Warn), and only
--             those two carry the no-flee cooldown.
--   STUCK     RETREAT_STALL seconds without RETREAT_STALL_YD of movement: jump
--             (not in water) and ask for the route again from where we are --
--             Steering's own ladder waits 2.5 s and escalates over tens of
--             seconds, which is a death sentence here. RETREAT_CORNER_N
--             recoveries inside RETREAT_CORNER_SECS that did not help is
--             CORNERED, and only then do we turn and fight.
--   NOTHING HITS  while it runs: see IsFleeing()'s readers -- the quest engine,
--             AA.Defend, AA.Facing, PvETargeting, looting, and the Classic
--             framework's Cast / AoECast / StartAttack / Face. A hit keeps the
--             mob in combat with us, which is the opposite of the point.
local RETREAT_HUB_MIN     = 150    -- yd: nearer than this will not leash anything
local RETREAT_HUB_MAX     = 1500   -- yd
local RETREAT_TRAIL_MIN   = 40     -- yd: the trail's far end must be at least this far off
local RETREAT_ARRIVE_YD   = 8
local RETREAT_HUB_ARRIVE  = 15     -- yd: a hub's point is an NPC, often indoors; near is there
local RETREAT_CALM        = 2      -- s out of combat, running, before it is over
local RETREAT_HUB_LINGER  = 15     -- s the flee state is kept at a hub
local RETREAT_CAP         = 180    -- s: the last resort
-- RECOVERED (issue 37): a run that has gone on this long, with health back
-- above the floor by RETREAT_RECOVER_MARGIN, is handed back to the fight even
-- though combat has not dropped. flee.recover_secs (0 = never).
local RETREAT_RECOVER_SECS   = 25
local RETREAT_RECOVER_MARGIN = 10   -- % above quest.flee_hp
local RETREAT_STALL       = 1.5    -- s without progress
local RETREAT_STALL_YD    = 2
local RETREAT_CORNER_N    = 3
local RETREAT_CORNER_SECS = 10
local RETREAT_FREED_YD    = 10     -- yd of running after a recovery that proves it worked
-- The categories aa/systems/guide_services.lua reads from the RestedXP guides
-- that count as somewhere to run TO. (A trainer is often a lone NPC in a hut.)
local HUB_CATEGORY = { innkeeper = true, flightmaster = true, vendor = true }

-- The hub to run to, or nil.
--
-- GUIDE ROWS ONLY -- AA.GuideServices:Rows(), read from the RestedXP guides
-- registered for THIS character, so they are this faction's. The generated
-- table (AA.ServiceNPCData) is not used: its 73 flight masters carry no faction
-- at all -- Auberdine and the Crossroads sit in the same list -- and running a
-- quarter-health Alliance character into a Horde town is not a retreat.
--
-- ON OUR MAP (the instance id; unreadable -> no hub, coordinates mean nothing
-- on the wrong continent), between RETREAT_HUB_MIN and RETREAT_HUB_MAX away.
-- PREFER BEHIND US: `bx, by` is the unit vector back along the breadcrumb
-- trail, and a hub's cost is its distance times (1.5 - cos) -- half price dead
-- behind, two and a half times dead ahead -- so a hub the way we came beats a
-- nearer one on the far side of the fight. No trail: plain distance.
local function hubFor(px, py, pz, trail)
    local rows, mapId
    pcall(function()
        local G = AA.GuideServices
        if G and G.Refresh then G:Refresh() end
        rows = G and G.Rows and G:Rows() or nil
    end)
    pcall(function()
        if AA.Travel and AA.Travel.PlayerMapID then mapId = AA.Travel:PlayerMapID() end
    end)
    if type(rows) ~= "table" or type(mapId) ~= "number" then return nil end
    local bx, by
    if type(trail) == "table" and trail[1] then
        local dx, dy = trail[1].x - px, trail[1].y - py
        local len = (dx * dx + dy * dy) ^ 0.5
        if len >= 5 then bx, by = dx / len, dy / len end
    end
    local best, bestCost, bestD
    for i = 1, #rows do
        local r = rows[i]
        if type(r) == "table" and HUB_CATEGORY[r.category] and r.map == mapId
            and type(r.x) == "number" and type(r.y) == "number" then
            local dx, dy = r.x - px, r.y - py
            local d = (dx * dx + dy * dy) ^ 0.5
            if d >= RETREAT_HUB_MIN and d <= RETREAT_HUB_MAX then
                local cost = d
                if bx then cost = d * (1.5 - (dx * bx + dy * by) / d) end
                if not best or cost < bestCost then best, bestCost, bestD = r, cost, d end
            end
        end
    end
    if not best then return nil end
    -- A guide row has no height. Ask the ground probe nearest our own; far out
    -- it may not answer, and then our own z is the routing hint (as
    -- Travel:_fromTable does for the same rows).
    local z
    if AA.MapTravel and AA.MapTravel.GroundZNear and pz then
        pcall(function() z = tonumber(AA.MapTravel.GroundZNear(best.x, best.y, pz)) end)
    end
    return { x = best.x, y = best.y, z = z or pz, kind = "hub", dist = bestD,
             name = (type(best.name) == "string" and best.name ~= "") and best.name
                 or ("the " .. tostring(best.category)) }
end

-- === THE ROAD IS THE SAFE PLACE ==========================================
--
-- Owner, 2026-10-07, correcting the hub-first run above: "the safe place is the
-- road... no enemies on the road"; "just run to the road, then run along the
-- road in any direction, but pref stay close enough to the quest area"; "if a
-- town is close to a road then sure, go to the town ... just anything away
-- from the enemies killing us, and not into more enemies".
--
-- The road network comes from the navigation server (AA.Nav:Roads -- the
-- road polys' adjacency edges round us, a flat array of x1,y1,z1,x2,y2,z2).
-- RoadTarget turns that into ONE point to run to. PURE and deterministic: the
-- same inputs always pick the same node (ties go to the lower node index, and
-- node indices follow the order of the array).
--
--   segments   the flat array
--   px, py     where we stand
--   threats    { { x, y }, ... } -- what is attacking us
--   opts       a number (minRun), or { minRun, anchor = { x, y },
--              heading = { x, y }, rings = { { x, y, r }, ... },
--              hubs = { { x, y, name }, ... } }
--
-- THE RULES, IN THE ORDER THEY DECIDE:
--
--   1. NEVER WITHIN ROAD_THREAT_YD OF AN ATTACKER. Edges that pass that close
--      are cut out of the graph -- which also means a node that close has no
--      edges left and cannot be the entry.
--      This is the only hard rule: direction along the road is otherwise free.
--   2. FEWEST FOREIGN RINGS CROSSED. `rings` are the aggro rings of mobs that
--      are NOT in the fight; each one an edge passes through costs more than
--      any length of road, so the walk goes round them when it can and through
--      the fewest when it cannot. Never refused for them -- running through
--      one idle mob's ring beats standing with three on us.
--   3. A HUB BESIDE THE ROAD. A known friendly hub within ROAD_HUB_YD of a
--      reachable road node, with no more rings on the way than the best plain
--      choice, is where the run goes -- and there it stops (the caller's hub
--      handling).
--   4. NEAREST THE ANCHOR -- the quest area (the caller passes the engine's
--      aim, or where the retreat began). Among road nodes at least `minRun`
--      of ROAD away, the one closest to it: run far enough to leash, and no
--      further from the work than that takes.
--   5. FARTHER FROM THE ATTACKERS' CENTRE breaks what is left.
--
-- `heading` (a continuation leg: we arrived and are still in combat) excludes
-- nodes BEHIND us, so the run keeps going the way it was going instead of
-- swinging back toward the anchor -- unless nothing ahead is far enough, a
-- dead end, and then turning back along the road beats leaving it.
--
-- The entry is the nearest usable road node within ROAD_ENTRY_YD. If the
-- connected road from there is shorter than minRun, its far end is taken when
-- that is at least ROAD_FRAGMENT_YD of road, and nil otherwise -- a ten-yard
-- scrap of road poly is not a road. Returns
--   { x, y, z, entry = { x, y, z }, roadYards, rings, hub = <row or nil> }
-- or nil.
--
-- ROAD_MIN_RUN IS A GUESS. How far a classic mob chases before it leashes has
-- not been measured on this client; 150 yd of road is the owner's figure for a
-- leg, and a leg that ends still in combat is simply followed by another.
local ROAD_MIN_RUN     = 150
local ROAD_ENTRY_YD    = 250
local ROAD_THREAT_YD   = 30
local ROAD_FRAGMENT_YD = 80
local ROAD_JOIN_YD     = 1.5
local ROAD_HUB_YD      = 60
local ROAD_RING_COST   = 1e6   -- one ring outweighs any length of road in the box

-- Squared distance from point (px,py) to segment a-b.
local function segDist2(px, py, ax, ay, bx, by)
    local vx, vy = bx - ax, by - ay
    local len2 = vx * vx + vy * vy
    local t = 0
    if len2 > 0 then
        t = ((px - ax) * vx + (py - ay) * vy) / len2
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
    end
    local cx, cy = ax + t * vx - px, ay + t * vy - py
    return cx * cx + cy * cy
end

function Fleeing.RoadTarget(segments, px, py, threats, opts)
    if type(segments) ~= "table" or type(px) ~= "number" or type(py) ~= "number" then return nil end
    if type(opts) == "number" then opts = { minRun = opts } end
    opts = opts or {}
    threats = type(threats) == "table" and threats or {}
    local minRun = tonumber(opts.minRun) or ROAD_MIN_RUN
    local rings = type(opts.rings) == "table" and opts.rings or {}

    -- --- nodes: end points joined within ROAD_JOIN_YD ----------------------
    local nodes, grid = {}, {}
    local cell = ROAD_JOIN_YD
    local function nodeAt(x, y, z)
        local gx, gy = math.floor(x / cell), math.floor(y / cell)
        for ix = gx - 1, gx + 1 do
            local col = grid[ix]
            if col then
                for iy = gy - 1, gy + 1 do
                    local bucket = col[iy]
                    if bucket then
                        for k = 1, #bucket do
                            local n = nodes[bucket[k]]
                            local dx, dy = n.x - x, n.y - y
                            if dx * dx + dy * dy <= ROAD_JOIN_YD * ROAD_JOIN_YD then return bucket[k] end
                        end
                    end
                end
            end
        end
        local id = #nodes + 1
        nodes[id] = { x = x, y = y, z = z, adj = {} }
        grid[gx] = grid[gx] or {}
        grid[gx][gy] = grid[gx][gy] or {}
        local b = grid[gx][gy]
        b[#b + 1] = id
        return id
    end

    -- --- edges: cut near an attacker, priced by the rings they cross -------
    local T2 = ROAD_THREAT_YD * ROAD_THREAT_YD
    for i = 1, #segments - 5, 6 do
        local x1, y1, z1 = tonumber(segments[i]), tonumber(segments[i + 1]), tonumber(segments[i + 2])
        local x2, y2, z2 = tonumber(segments[i + 3]), tonumber(segments[i + 4]), tonumber(segments[i + 5])
        if x1 and y1 and x2 and y2 then
            local a, b = nodeAt(x1, y1, z1), nodeAt(x2, y2, z2)
            if a ~= b then
                local cut = false
                for k = 1, #threats do
                    local t = threats[k]
                    if type(t.x) == "number" and type(t.y) == "number"
                        and segDist2(t.x, t.y, x1, y1, x2, y2) < T2 then
                        cut = true
                        break
                    end
                end
                if not cut then
                    -- A ring is paid for ONCE, on the edge that ENTERS it: a
                    -- road runs through a 20 yd ring on four or five edges,
                    -- and counting each would make one mob look like five. So
                    -- the price is directional -- into the ring costs, along
                    -- inside it and out of it do not -- and an edge that clips
                    -- a ring with both ends outside pays either way.
                    local intoB, intoA = 0, 0
                    for k = 1, #rings do
                        local g = rings[k]
                        if type(g.x) == "number" and type(g.y) == "number" and type(g.r) == "number"
                            and segDist2(g.x, g.y, x1, y1, x2, y2) < g.r * g.r then
                            local r2 = g.r * g.r
                            local aIn = (x1 - g.x) ^ 2 + (y1 - g.y) ^ 2 < r2
                            local bIn = (x2 - g.x) ^ 2 + (y2 - g.y) ^ 2 < r2
                            if not aIn then intoB = intoB + 1 end
                            if not bIn then intoA = intoA + 1 end
                        end
                    end
                    local len = ((x2 - x1) ^ 2 + (y2 - y1) ^ 2) ^ 0.5
                    local na, nb = nodes[a], nodes[b]
                    na.adj[#na.adj + 1] = { to = b, len = len, rings = intoB }
                    nb.adj[#nb.adj + 1] = { to = a, len = len, rings = intoA }
                end
            end
        end
    end
    if #nodes == 0 then return nil end

    -- --- entries: usable nodes within reach, nearest first ----------------
    local entries = {}
    for id = 1, #nodes do
        local n = nodes[id]
        if #n.adj > 0 then
            local dx, dy = n.x - px, n.y - py
            local d2 = dx * dx + dy * dy
            -- (A node within ROAD_THREAT_YD of an attacker needs no test of its
            -- own: every edge that touches it passes that close and was cut,
            -- so it has no edges and is not here.)
            if d2 <= ROAD_ENTRY_YD * ROAD_ENTRY_YD then
                entries[#entries + 1] = { id = id, d2 = d2 }
            end
        end
    end
    table.sort(entries, function(a, b)
        if a.d2 ~= b.d2 then return a.d2 < b.d2 end
        return a.id < b.id
    end)

    -- The attackers' centre, for rule 5.
    local tcx, tcy, tn = 0, 0, 0
    for k = 1, #threats do
        local t = threats[k]
        if type(t.x) == "number" and type(t.y) == "number" then
            tcx, tcy, tn = tcx + t.x, tcy + t.y, tn + 1
        end
    end
    if tn > 0 then tcx, tcy = tcx / tn, tcy / tn end
    local ax, ay = px, py
    if type(opts.anchor) == "table" and type(opts.anchor.x) == "number"
        and type(opts.anchor.y) == "number" then
        ax, ay = opts.anchor.x, opts.anchor.y
    end
    local hx, hy
    if type(opts.heading) == "table" and type(opts.heading.x) == "number"
        and type(opts.heading.y) == "number" then
        hx, hy = opts.heading.x, opts.heading.y
    end

    local seen = {}          -- nodes already walked from an earlier entry
    for e = 1, #entries do
        local start = entries[e].id
        if not seen[start] then
            -- Dijkstra on (rings crossed, road yards) through a binary heap.
            local cost, dist, rc = { [start] = 0 }, { [start] = 0 }, { [start] = 0 }
            local heap, hn = { { c = 0, id = start } }, 1
            local done = {}
            while hn > 0 do
                local top = heap[1]
                heap[1] = heap[hn]; heap[hn] = nil; hn = hn - 1
                local i = 1
                while true do
                    local l, r, s = i * 2, i * 2 + 1, i
                    if l <= hn and heap[l].c < heap[s].c then s = l end
                    if r <= hn and heap[r].c < heap[s].c then s = r end
                    if s == i then break end
                    heap[i], heap[s] = heap[s], heap[i]
                    i = s
                end
                local u = top.id
                if not done[u] and top.c <= cost[u] then
                    done[u] = true
                    seen[u] = true
                    local adj = nodes[u].adj
                    for k = 1, #adj do
                        local ed = adj[k]
                        local c = cost[u] + ed.len + ed.rings * ROAD_RING_COST
                        if cost[ed.to] == nil or c < cost[ed.to] then
                            cost[ed.to] = c
                            dist[ed.to] = dist[u] + ed.len
                            rc[ed.to] = rc[u] + ed.rings
                            hn = hn + 1
                            heap[hn] = { c = c, id = ed.to }
                            local j = hn
                            while j > 1 do
                                local p = math.floor(j / 2)
                                if heap[p].c <= heap[j].c then break end
                                heap[p], heap[j] = heap[j], heap[p]
                                j = p
                            end
                        end
                    end
                end
            end

            -- better(a, b): is node a a better place to run to than node b?
            local function better(a, b)
                if b == nil then return true end
                if rc[a] ~= rc[b] then return rc[a] < rc[b] end                    -- rule 2
                local na, nb = nodes[a], nodes[b]
                local da = (na.x - ax) ^ 2 + (na.y - ay) ^ 2
                local db = (nb.x - ax) ^ 2 + (nb.y - ay) ^ 2
                if math.abs(da - db) > 1 then return da < db end                   -- rule 4
                if tn > 0 then
                    local ta = (na.x - tcx) ^ 2 + (na.y - tcy) ^ 2
                    local tb = (nb.x - tcx) ^ 2 + (nb.y - tcy) ^ 2
                    if math.abs(ta - tb) > 1 then return ta > tb end               -- rule 5
                end
                return a < b
            end
            local function ahead(id)
                if not hx then return true end
                return (nodes[id].x - px) * hx + (nodes[id].y - py) * hy >= 0
            end

            local best, bestAny, farAhead, farAny
            for id = 1, #nodes do
                if done[id] then
                    if dist[id] >= minRun then
                        if better(id, bestAny) then bestAny = id end
                        if ahead(id) and better(id, best) then best = id end
                    end
                    if not farAny or dist[id] > dist[farAny] then farAny = id end
                    if ahead(id) and (not farAhead or dist[id] > dist[farAhead]) then farAhead = id end
                end
            end
            -- Nothing far enough AHEAD is a dead end: turn back along the road.
            local pick = best or bestAny
            if not pick then
                -- The whole connected road is shorter than minRun: its far end,
                -- if that is a road at all.
                local far = farAhead
                if not far or dist[far] < ROAD_FRAGMENT_YD then far = farAny end
                if far and dist[far] >= ROAD_FRAGMENT_YD then pick = far end
            end

            -- Rule 3: a hub beside this road, no worse for rings than `pick`.
            local hubPick, hubRow
            if type(opts.hubs) == "table" then
                for h = 1, #opts.hubs do
                    local row = opts.hubs[h]
                    if type(row) == "table" and type(row.x) == "number" and type(row.y) == "number"
                        and (row.x - px) ^ 2 + (row.y - py) ^ 2 >= ROAD_HUB_YD * ROAD_HUB_YD then
                        local near, nearD
                        for id = 1, #nodes do
                            if done[id] then
                                local d2 = (nodes[id].x - row.x) ^ 2 + (nodes[id].y - row.y) ^ 2
                                if d2 <= ROAD_HUB_YD * ROAD_HUB_YD and (not near or d2 < nearD) then
                                    near, nearD = id, d2
                                end
                            end
                        end
                        if near and (pick == nil or rc[near] <= rc[pick])
                            and (hubPick == nil or dist[near] < dist[hubPick]) then
                            hubPick, hubRow = near, row
                        end
                    end
                end
            end

            local en = nodes[start]
            if hubPick then
                return { x = hubRow.x, y = hubRow.y, z = nodes[hubPick].z, hub = hubRow,
                         entry = { x = en.x, y = en.y, z = en.z },
                         roadYards = dist[hubPick], rings = rc[hubPick] }
            end
            if pick then
                local n = nodes[pick]
                return { x = n.x, y = n.y, z = n.z,
                         entry = { x = en.x, y = en.y, z = en.z },
                         roadYards = dist[pick], rings = rc[pick] }
            end
            -- This entry's road was a scrap: try the next nearest one.
        end
    end
    return nil
end

-- === ASKING FOR THE ROADS, AND USING THE ANSWER ==========================
--
-- ASYNC, AND THE RETREAT NEVER WAITS FOR IT. The roads are asked for when a
-- retreat starts; the character sets off AT ONCE on whatever it already knows
-- (a hub, the trail, a hop) and SWITCHES to the road when the answer lands --
-- one re-issue. A slow server, a dead server and "no road within reach" all
-- look the same from the character's side: it is already running.
--
-- CACHED per ROAD_CELL_YD cell for ROAD_CACHE_SECS, so a second retreat in the
-- same camp a minute later starts on the road with no request at all. Only a
-- real answer is cached (an empty list is one: "no roads here"); nil -- no
-- answer -- is a question, and is asked again next time.
local ROAD_BOX_YD     = 350
local ROAD_CELL_YD    = 200
local ROAD_CACHE_SECS = 60

-- cb(segments or nil). Fires synchronously on a cache hit.
local function askRoads(self, px, py, cb)
    local Nav = AA.Nav
    local mapId
    pcall(function() if Nav and Nav.ResolveMapId then mapId = Nav:ResolveMapId() end end)
    if not (Nav and Nav.Roads and type(mapId) == "number") then return cb(nil) end
    local now = (GetTime and GetTime()) or 0
    local key = mapId .. ":" .. math.floor(px / ROAD_CELL_YD) .. ":" .. math.floor(py / ROAD_CELL_YD)
    self._roadCache = self._roadCache or {}
    local hit = self._roadCache[key]
    if hit and (now - hit.at) <= ROAD_CACHE_SECS then return cb(hit.seg) end
    local okA = pcall(Nav.Roads, Nav, mapId, px - ROAD_BOX_YD, py - ROAD_BOX_YD,
        px + ROAD_BOX_YD, py + ROAD_BOX_YD, function(seg)
            if type(seg) == "table" then
                self._roadCache[key] = { at = (GetTime and GetTime()) or 0, seg = seg }
                cb(seg)
            else
                cb(nil)
            end
        end)
    if not okA then cb(nil) end
end

-- Where the attackers stand: { { x, y }, ... }.
local function attackerPoints()
    local out = {}
    pcall(function()
        local list = AA.Threat and AA.Threat.GetEngagedUnits and AA.Threat:GetEngagedUnits() or {}
        for i = 1, #list do
            local u = list[i]
            local okP, x, y = pcall(function() return u.position() end)
            if okP and type(x) == "number" and type(y) == "number" then
                out[#out + 1] = { x = x, y = y }
            end
        end
    end)
    return out
end

-- The aggro rings of mobs that are NOT in the fight, padded. An empty list
-- when the rings cannot be had: RoadTarget does not price what it cannot see.
local function foreignRings()
    local out = {}
    pcall(function()
        local Aggro = AA.Aggro
        if not (Aggro and Aggro.Rings) then return end
        local rings = Aggro:Rings(ROAD_BOX_YD)
        local set = AA.Threat and AA.Threat.AttackerSet and AA.Threat:AttackerSet() or nil
        for i = 1, #rings do
            local g = rings[i]
            if type(g.x) == "number" and type(g.y) == "number" and type(g.r) == "number"
                and not (type(set) == "table" and g.guid ~= nil and set[g.guid]) then
                out[#out + 1] = { x = g.x, y = g.y, r = g.r + RETREAT_RING_PAD }
            end
        end
    end)
    return out
end

-- Friendly hubs on our map, for "a town beside the road" (same source and the
-- same faction argument as hubFor).
local function hubRows()
    local out = {}
    pcall(function()
        local G = AA.GuideServices
        local rows = G and G.Rows and G:Rows() or nil
        local mapId = AA.Travel and AA.Travel.PlayerMapID and AA.Travel:PlayerMapID() or nil
        if type(rows) ~= "table" or type(mapId) ~= "number" then return end
        for i = 1, #rows do
            local r = rows[i]
            if type(r) == "table" and HUB_CATEGORY[r.category] and r.map == mapId
                and type(r.x) == "number" and type(r.y) == "number" then
                out[#out + 1] = r
            end
        end
    end)
    return out
end

-- The road destination from (px, py), or nil. `heading` on a continuation.
local function roadDest(self, segments, px, py, pz, heading)
    if type(segments) ~= "table" or #segments < 6 then return nil end
    local r = self._retreat
    -- "Pref stay close enough to the quest area": the quest engine's current
    -- aim when it has one, else where this retreat began.
    local ax, ay = r and r.startX or px, r and r.startY or py
    pcall(function()
        local Q = AA.QuestEngine
        if Q and type(Q._aimX) == "number" and type(Q._aimY) == "number" then ax, ay = Q._aimX, Q._aimY end
    end)
    local okT, t = pcall(Fleeing.RoadTarget, segments, px, py, attackerPoints(), {
        minRun = ROAD_MIN_RUN, anchor = { x = ax, y = ay }, heading = heading,
        rings = foreignRings(), hubs = hubRows(),
    })
    if not okT or type(t) ~= "table" then return nil end
    local ex, ey = t.entry.x - px, t.entry.y - py
    local toRoad = (ex * ex + ey * ey) ^ 0.5
    if t.hub then
        return { x = t.x, y = t.y, z = t.z or pz, kind = "hub", dist = toRoad + t.roadYards,
                 name = (type(t.hub.name) == "string" and t.hub.name ~= "") and t.hub.name
                     or ("the " .. tostring(t.hub.category)) }
    end
    return { x = t.x, y = t.y, z = t.z or pz, kind = "road", toRoad = toRoad, along = t.roadYards }
end

-- === EVERY WAY OUT AVOIDS EVERY CAMP (2026-10-20) ========================
--
-- Ruling 9fd0a507: "fleeing still avoids every ring whatever the setting".
-- What the retreat actually did, measured on 2026-10-20 (quest recorder deaths
-- and aa.log): it picked ONE destination, asked for it round the rings, and
-- when that came back PARTIAL (or with no path) it was asked again WITHOUT the
-- rings and run -- through the camps. 17 of the day's 21 retreat deaths have
-- "asking again without them" in their last log lines. 12:08:05, Dustwind
-- Cave: "route round 16 aggro ring(s) came back PARTIAL -- asking again
-- without them", then 4 -> 5 -> 6 on us and dead at 12:08:14. And a complete
-- ringed route that the server said still crossed rings was walked as it was:
-- 13:12:23 the run switched from a clean route (crossed 0) to the road, whose
-- route "crosses 2 aggro ring(s) -- no way round", and picked up a third mob.
-- From 13:02 to 13:46 seven retreats started; six ended in a death.
--
-- So the rings are never dropped. Every leg is asked round them, and its
-- answer is JUDGED (Fleeing._judge, via nav.lua's spec.judge):
--
--   no path              refused
--   PARTIAL              WALKED when its corridor enters no camp, is at least
--                        PARTIAL_MIN_YD long and ends PARTIAL_AWAY_YD further
--                        from the attackers than we stand -- a short clean run
--                        away beats a long one through a camp; at its end the
--                        retreat goes on from there. Otherwise refused
--   complete, crossing   refused while another way out is left to try; with
--                        none left, walked only if its first stretch enters
--                        no camp (the look-ahead re-plans before the ring)
--
-- A refused leg fails at once (nav.lua REFUSED; Travel:Route "refused") and
-- the retreat tries the NEXT WAY OUT (nextDest), each one asked round the
-- rings in turn:
--
--   the road (or a hub beside it) -> a friendly hub -> the trail we walked in
--   on, farthest point first (the ground we came over is the ground we know is
--   clear) -> clear ground (Aggro.ClearSpot, outside every padded ring, away
--   from the attackers; a different spot each time)
--
-- Nothing inside a ring of a mob not yet in the fight is ever a destination.
-- When every way out has been refused (RETREAT_TRIES of them in a row), the
-- retreat ENDS: "every way out runs through another camp -- fighting on". The
-- fight we are in is smaller than the one a camp would add, and standing
-- still lets the rotation heal (a running shaman cast nothing: 13:27:52 to
-- 13:28:03, "cast Healing Wave" eleven times while running, mana 78 -> 98 %).
local PARTIAL_MIN_YD     = 20    -- yd a walked PARTIAL must cover
local PARTIAL_AWAY_YD    = 10    -- yd further from the attackers' centre it must end
local JUDGE_RING_SHRINK  = 0.85  -- grazing a rim is the way round working (navigation LOOK_EXIT)
local JUDGE_RING_RANGE   = 120   -- yd of rings a judge reads
local REFUSED_NEAR_YD    = 12    -- a destination this close to a refused one is the same one
local RETREAT_TRIES      = 6     -- refused ways out in a row before turning to fight
local RETREAT_BOXED_COOL = 5     -- s before a new retreat may start after that
Fleeing.RETREAT_TRIES = RETREAT_TRIES

-- GitHub #24 / #36 (2026-11-10): a retreat whose ways out were ALL refused ends
-- "fighting on" after one bounded tour (RETREAT_TRIES requests, none repeated).
-- That is the hand-back, and it is right -- but a fresh retreat 5 s later made the
-- same tour again and again while the character stayed boxed in. So the cool-off
-- after a boxed retreat doubles for each one inside BOXED_WINDOW (5, 10, 20, 30 s):
-- PURE. prev = { n, at } or nil. Returns the cool-off in seconds and the new state.
-- The emergency escape is not held by the cool-off (see _retreatCool / _wantedOut
-- below), so this never costs a character that must run its one way out.
local BOXED_WINDOW = 120
local BOXED_COOL_MAX = 30
function Fleeing._boxedCool(prev, now)
    local n = 1
    if type(prev) == "table" and type(prev.n) == "number" and type(prev.at) == "number"
       and (now - prev.at) >= 0 and (now - prev.at) <= BOXED_WINDOW then
        n = prev.n + 1
    end
    local cool = RETREAT_BOXED_COOL * (2 ^ (n - 1))
    if cool > BOXED_COOL_MAX then cool = BOXED_COOL_MAX end
    return cool, { n = n, at = now }
end

-- PURE. How many of `rings` ({ x, y, r }) the polyline from (px, py) through
-- `points` ({ x, y }, in order) walks INTO, each ring at `shrink` of its
-- radius. A ring we already stand in is not counted -- leaving it is the point.
function Fleeing._pathRings(points, px, py, rings, shrink)
    if type(points) ~= "table" or type(rings) ~= "table" or type(px) ~= "number" or type(py) ~= "number" then
        return 0
    end
    shrink = tonumber(shrink) or 1
    local live = {}
    for i = 1, #rings do
        local g = rings[i]
        if type(g) == "table" and type(g.x) == "number" and type(g.y) == "number" and type(g.r) == "number" then
            local r = g.r * shrink
            if (px - g.x) ^ 2 + (py - g.y) ^ 2 >= r * r then live[#live + 1] = { x = g.x, y = g.y, r = r } end
        end
    end
    local hit, n = {}, 0
    local ax, ay = px, py
    for i = 1, #points do
        local p = points[i]
        if type(p) == "table" and type(p.x) == "number" and type(p.y) == "number" then
            local vx, vy = p.x - ax, p.y - ay
            local len2 = vx * vx + vy * vy
            for k = 1, #live do
                if not hit[k] then
                    local g = live[k]
                    local t = 0
                    if len2 > 0 then
                        t = ((g.x - ax) * vx + (g.y - ay) * vy) / len2
                        if t < 0 then t = 0 elseif t > 1 then t = 1 end
                    end
                    local cx, cy = ax + t * vx - g.x, ay + t * vy - g.y
                    if cx * cx + cy * cy < g.r * g.r then hit[k] = true; n = n + 1 end
                end
            end
            ax, ay = p.x, p.y
        end
    end
    return n
end

-- PURE. The verdict on a ringed retreat answer that is not a clean way round
-- (see the head of this section). kind "nopath" | "partial" | "crossed";
-- `points` the corridor (first batch); ctx = { px, py, threats = { {x,y} },
-- rings = { {x,y,r} } (mobs NOT in the fight), more = another way out is
-- left to try }. Returns "accept" or "refuse" -- never "bare".
function Fleeing._judge(kind, points, ctx)
    ctx = type(ctx) == "table" and ctx or {}
    local px, py = ctx.px, ctx.py
    if kind == "nopath" then return "refuse" end
    if type(points) ~= "table" or #points == 0 or type(px) ~= "number" or type(py) ~= "number" then
        return "refuse"
    end
    local enters = Fleeing._pathRings(points, px, py, ctx.rings or {}, JUDGE_RING_SHRINK)
    -- DESPERATE (see Fleeing.DESPERATE): a route through a camp is walked rather
    -- than refused. Fargodeep Mine, 2026-11-05: three Miners on us at 24%, every
    -- way out crossed a camp, six were refused, the retreat ended "fighting on"
    -- and the character died on the spot, twice.
    if kind == "crossed" then
        if ctx.desperate then return "accept" end
        if ctx.more then return "refuse" end
        return enters == 0 and "accept" or "refuse"
    end
    if kind ~= "partial" then return "refuse" end
    if enters > 0 and not ctx.desperate then return "refuse" end
    local last = points[#points]
    if type(last) ~= "table" or type(last.x) ~= "number" or type(last.y) ~= "number" then return "refuse" end
    local run = ((last.x - px) ^ 2 + (last.y - py) ^ 2) ^ 0.5
    if run < PARTIAL_MIN_YD then return "refuse" end
    local th = type(ctx.threats) == "table" and ctx.threats or {}
    local cx, cy, n = 0, 0, 0
    for i = 1, #th do
        local t = th[i]
        if type(t) == "table" and type(t.x) == "number" and type(t.y) == "number" then
            cx, cy, n = cx + t.x, cy + t.y, n + 1
        end
    end
    if n > 0 then
        cx, cy = cx / n, cy / n
        local d0 = ((px - cx) ^ 2 + (py - cy) ^ 2) ^ 0.5
        local d1 = ((last.x - cx) ^ 2 + (last.y - cy) ^ 2) ^ 0.5
        if d1 - d0 < PARTIAL_AWAY_YD then return "refuse" end
    end
    return "accept"
end

-- WHEN A CAMP IS THE LESSER EVIL. "Every way out avoids every camp" (2026-10-20)
-- holds while there is health to spare. At or under DESPERATE.hp with
-- DESPERATE.attackers on us, or under DESPERATE.hp3 with DESPERATE.attackers3,
-- running through a camp beats dying on the spot, and the judge accepts a route
-- that crosses one.
Fleeing.DESPERATE = { hp = 40, attackers = 3, hp3 = 60, attackers3 = 4 }

-- PURE. hp (percent) and attacker count -> true when the judge may accept a
-- route through a camp. Unknown health or count is not desperate.
function Fleeing._desperateAt(hp, n)
    local D = Fleeing.DESPERATE
    if type(hp) ~= "number" or type(n) ~= "number" then return false end
    return (hp <= D.hp and n >= D.attackers) or (hp <= D.hp3 and n >= D.attackers3)
end

function Fleeing._desperate()
    local hp, n
    pcall(function() hp = playerHp() end)
    pcall(function() if AA.Threat and AA.Threat.AttackerCount then n = AA.Threat:AttackerCount() end end)
    return Fleeing._desperateAt(hp, n)
end

-- The rings a judge reads: mobs NOT in the fight, as navigation sends them
-- (unpadded). nil when they cannot be read -- and then the judge does not
-- guess: see judgeFor.
local function judgeRings()
    local out
    pcall(function()
        local Aggro = AA.Aggro
        if not (Aggro and Aggro.Rings) then return end
        local rings, readable = Aggro:Rings(JUDGE_RING_RANGE)
        if readable ~= true or type(rings) ~= "table" then return end
        local set = AA.Threat and AA.Threat.AttackerSet and AA.Threat:AttackerSet() or nil
        local list = {}
        for i = 1, #rings do
            local g = rings[i]
            if type(g.x) == "number" and type(g.y) == "number" and type(g.r) == "number"
                and not (type(set) == "table" and g.guid ~= nil and set[g.guid]) then
                list[#list + 1] = { x = g.x, y = g.y, r = g.r }
            end
        end
        out = list
    end)
    return out
end

local function sameSpot(a, x, y)
    return type(a) == "table" and type(a.x) == "number" and type(a.y) == "number"
        and (a.x - x) ^ 2 + (a.y - y) ^ 2 <= REFUSED_NEAR_YD * REFUSED_NEAR_YD
end

local function refusedNear(r, x, y)
    local list = r and r.refused
    if type(list) ~= "table" then return false end
    for i = 1, #list do
        if sameSpot(list[i], x, y) then return true end
    end
    return false
end

local function inRing(x, y, rings)
    for i = 1, #(rings or {}) do
        local g = rings[i]
        if (x - g.x) ^ 2 + (y - g.y) ^ 2 < g.r * g.r then return true end
    end
    return false
end

-- THE NEXT WAY OUT from (px, py): the first candidate, in the order at the
-- head of this section, that has not been refused on this retreat and does not
-- stand in a ring of a mob not yet in the fight. `o.heading` / `o.hopOnly`
-- as for an arrival (the road onward, else clear ground); `o.except` a
-- destination to leave out (the one being judged). nil when there is none.
local function nextDest(self, r, px, py, pz, o)
    o = o or {}
    local rings = foreignRings()
    local function veto(x, y)
        return refusedNear(r, x, y) or (o.except ~= nil and sameSpot(o.except, x, y))
    end
    local function usable(d)
        if type(d) ~= "table" or type(d.x) ~= "number" or type(d.y) ~= "number" then return false end
        if veto(d.x, d.y) then return false end
        if inRing(d.x, d.y, rings) then return false end
        return true
    end
    local d = roadDest(self, r and r.roads, px, py, pz, o.heading)
    if usable(d) then return d end
    local trail
    pcall(function()
        if AA.Recovery and AA.Recovery.Trail then trail = AA.Recovery:Trail() end
    end)
    if not o.hopOnly then
        d = hubFor(px, py, pz, trail)
        if usable(d) then return d end
        -- The trail, oldest (farthest back) point first: the ground we came
        -- in over, as far back as it goes and no nearer than RETREAT_TRAIL_MIN.
        if type(trail) == "table" then
            for i = 1, #trail do
                local p = trail[i]
                if type(p) == "table" and type(p.x) == "number" and type(p.y) == "number" then
                    local dd = ((p.x - px) ^ 2 + (p.y - py) ^ 2) ^ 0.5
                    if dd >= RETREAT_TRAIL_MIN then
                        local c = { x = p.x, y = p.y, z = p.z or pz, kind = "trail", dist = dd }
                        if usable(c) then return c end
                    end
                end
            end
        end
    end
    local hop = retreatPoint(px, py, pz, veto)
    if hop and usable(hop) then
        local dx, dy = hop.x - px, hop.y - py
        return { x = hop.x, y = hop.y, z = hop.z or pz, kind = "hop", dist = (dx * dx + dy * dy) ^ 0.5 }
    end
    return nil
end
Fleeing._nextDest = nextDest

-- A destination, in words, for the log.
local function destText(d)
    if type(d) ~= "table" then return "nowhere" end
    if d.kind == "road" then
        return ("the road (%.0f yd, then %.0f yd along it)"):format(d.toRoad or 0, d.along or 0)
    end
    if d.kind == "hub" then return tostring(d.name) end
    if d.kind == "trail" then return ("back along our trail (%.0f yd)"):format(d.dist or 0) end
    return ("clear ground %.0f yd away"):format(d.dist or 0)
end
Fleeing._destText = destText

-- The judge for one leg (nav.lua spec.judge, through Navigation:MoveTo's
-- opts.ringJudge). Reads where we stand, the attackers and the rings at the
-- moment the answer lands. Rings it cannot read: it does not guess -- a
-- partial or crossing route is walked, no path is refused (the old re-ask
-- without rings is never made).
local function judgeFor(self, r, dest)
    return function(kind, points)
        if self._retreat ~= r then return "refuse" end
        local px, py, pz
        pcall(function() px, py, pz = Host.ObjectPosition("player") end)
        local rings = judgeRings()
        if not rings then return kind == "nopath" and "refuse" or "accept" end
        local more = false
        if kind == "crossed" and type(px) == "number" then
            local okN, alt = pcall(nextDest, self, r, px, py, pz, { except = dest })
            more = okN and alt ~= nil
        end
        local v = Fleeing._judge(kind, points, { px = px, py = py, threats = attackerPoints(),
            rings = rings, more = more, desperate = Fleeing._desperate() })
        if v == "refuse" then
            r.refused = r.refused or {}
            r.refused[#r.refused + 1] = { x = dest.x, y = dest.y }
        elseif kind == "partial" and not r.partialSaid then
            r.partialSaid = true
            AA.Log:Debug(LOG, "fleeing: no whole way round the rings to %s, running the part that is clear of "
                .. "every camp, then on from there", destText(dest))
        end
        return v
    end
end

-- THE ROUTE GOES ROUND THE CAMPS WE ARE NOT FIGHTING (tester, 2026-10-09:
-- "when fleeing, bot does not avoid agro rings"). Still the COMBAT owner --
-- nothing may take the feet from a retreat -- but avoidInFlight asks
-- navigation.lua to arm this leg with AA.Aggro:Rings (mobs NOT in combat; the
-- ones chasing us are never in it) and to look ahead on it. A cost on the nav
-- server, never a wall -- and since 2026-10-20 never dropped either: the leg's
-- answers are judged (judgeFor, EVERY WAY OUT AVOIDS EVERY CAMP above) and a
-- refused one fails the leg, so QuestTick tries the next way out.
local function retreatMove(self, dest)
    local r = self._retreat
    r.dest = dest
    pcall(function()
        if AA.Navigation and AA.Navigation.MoveTo then
            AA.Navigation:MoveTo(dest.x, dest.y, dest.z, function(ok)
                -- "No route" to a hub half a zone away is not the same as
                -- being stuck: remember it, and the next tick runs somewhere
                -- nearer instead of jumping on the spot until "cornered".
                if ok == false and self._retreat == r and r.dest == dest then r.failed = dest end
            end, nil, { owner = "combat", avoidInFlight = true,
                ringJudge = judgeFor(self, r, dest),
                -- Said once per RETREAT, not per leg or per re-plan.
                onAvoidSent = function(n)
                    if self._retreat ~= r or r.ringsSaid then return end
                    r.ringsSaid = true
                    AA.Log:Debug(LOG, "fleeing: routing round %s aggro ring(s)", tostring(n))
                end })
        end
    end)
end

-- What the run is doing, in words: the quest engine shows it as its reason.
function Fleeing:Describe()
    local r = self._retreat
    local d = r and r.dest
    if not d then return nil end
    if d.kind == "hub" then return "running to " .. tostring(d.name) end
    if d.kind == "road" then return "running along the road" end
    if d.kind == "trail" then return "running back the way we came" end
    return "running to clear ground"
end

-- `opts.stop` stops the route, `opts.rest` raises Rest's pull floor and asks
-- for a rest, `opts.cool` forbids a new retreat for RETREAT_COOLDOWN.
local function retreatEnd(self, why, now, opts)
    local r = self._retreat
    self._retreat, self._fleeing = nil, nil
    opts = opts or {}
    if opts.stop then
        pcall(function()
            if AA.Navigation and AA.Navigation.Stop then AA.Navigation:Stop() end
        end)
    end
    if opts.cool then self._retreatCool = now + RETREAT_COOLDOWN end
    if opts.coolSecs then self._retreatCool = now + opts.coolSecs end
    AA.Log:Info(LOG, "fleeing: over, %s after %.0fs, %.0f yd run (%s%% health)", why,
        now - ((r and r.at) or now), (r and r.ran) or 0, tostring(math.floor(playerHp() or -1)))
    if opts.rest then
        -- We got away at low health: rest before anything else, and no new pull
        -- until rest-until (the quest engine's pull gate reads the floor).
        pcall(function()
            if AA.Rest and AA.Rest.RaisePullFloor then AA.Rest:RaisePullFloor("fled") end
            if AA.Rest and AA.Rest.Request then AA.Rest:Request("after fleeing") end
        end)
    end
end

-- Jump, as Steering does it (press + release). NEVER WHILE SWIMMING:
-- JumpOrAscendStart does not jump there, it swims up (steering.lua).
local function retreatJump()
    if AA.SafeBool and AA.SafeBool(false, IsSwimming) then return end
    -- ...NOR OVER A CAST IN FLIGHT (Forever, AA.CastHold): the jump breaks it.
    local held = false
    pcall(function() held = type(AA.CastHold) == "function" and AA.CastHold() == true end)
    if held then return end
    pcall(function()
        if not (type(Host.Unlock) == "function" and type(Host.JumpOrAscendStart) == "function") then return end
        Host.Unlock(Host.JumpOrAscendStart)
        local release = function()
            pcall(function() if type(Host.AscendStop) == "function" then Host.Unlock(Host.AscendStop) end end)
        end
        if C_Timer and C_Timer.After then C_Timer.After(0.1, release) else release() end
    end)
end

-- === THE EMERGENCY ESCAPE: FEIGN DEATH, THEN DISENGAGE (2026-11-09, classic_beta) ===
--
-- Live: a L12 troll hunter went from 100% to 17% in 18 s under two casters, then
-- "not running at 25% health (outnumbered): nowhere safe within reach and they keep
-- pace on foot. Fighting on." -- and died. A hunter has no self-heal; what it has is
-- Feign Death (5384, level 30 in this client's class_spells.lua), which drops every
-- mob's aggro, and Disengage (781, level 20). Neither is known at 12: both are read
-- from the spellbook (IsPlayerSpell / IsSpellKnown), and an unreadable book or
-- cooldown is "not now", never a guess. Not in an escort (QuestEngine.EscortKeep),
-- not for a rotation's own request, classic_beta only, one try per EMERGENCY.cd s.
--
-- After a Feign Death the tick is held (the same flag a retreat raises: no target, no
-- face, no swing) until combat drops for calmSecs (then Rest is asked for and the
-- attackers are shunned) or holdMax passes / the mobs are back (the feign failed:
-- the normal rules go on, the cooldown stops a second try).
Fleeing.EMERGENCY = { hp = 25, attackers = 2, cd = 30, holdMax = 20, calmSecs = 3, failSecs = 4,
                      spells = { { id = 5384, name = "Feign Death", feign = true },
                                 { id = 781, name = "Disengage" } } }

-- === A SPEED ESCAPE MAKES THE RUN WORK (2026-11-20, classic_beta) ==============
--
-- Live: a L15 rogue in the Westfall gnoll camp, five Riverpaw on it, "not running at
-- 64% health (adds): nowhere safe within reach and they keep pace on foot. Fighting
-- on." -- dead 12 s later, with Sprint known and ready. The futile judge assumes
-- same-speed melee at our back; under Sprint they are not. So a ready Sprint is
-- passed to _futile as `boost` (finishing a dying mob still wins), and it is cast as
-- the run starts. Highest rank first; an unreadable book or cooldown is "not now".
Fleeing.SPEED_ESCAPES = { ROGUE = { { id = 11305, name = "Sprint" }, { id = 8696, name = "Sprint" },
                                    { id = 2983, name = "Sprint" } } }

-- PURE. c = { class, known(id), ready(id) } -> { id, name } or nil.
function Fleeing._speedPick(c)
    if type(c) ~= "table" then return nil end
    local list = Fleeing.SPEED_ESCAPES[c.class]
    if not list then return nil end
    for _, sp in ipairs(list) do
        if type(c.known) == "function" and c.known(sp.id) == true then
            if type(c.ready) == "function" and c.ready(sp.id) == true then return sp end
            return nil      -- the best rank known is on cooldown (ranks share it)
        end
    end
    return nil
end

-- PURE. c = { classic, class, hp, attackers, escort, now, lastAt, known(id), ready(id) }
-- -> { id, name, feign } or nil.
function Fleeing._emergencyPick(c)
    local K = Fleeing.EMERGENCY
    if type(c) ~= "table" or c.classic ~= true or c.class ~= "HUNTER" then return nil end
    if c.escort == true then return nil end
    if type(c.hp) ~= "number" or c.hp > K.hp then return nil end
    if type(c.attackers) ~= "number" or c.attackers < K.attackers then return nil end
    if c.lastAt and type(c.now) == "number" and (c.now - c.lastAt) < K.cd then return nil end
    for _, sp in ipairs(K.spells) do
        if type(c.known) == "function" and c.known(sp.id) == true
            and type(c.ready) == "function" and c.ready(sp.id) == true then
            return sp
        end
    end
    return nil
end

local function emTri(fn, ...)
    if type(fn) ~= "function" then return nil end
    local args, n = { ... }, select("#", ...)
    local ok, v = pcall(function()
        local x = fn(unpack(args, 1, n))
        if AA.Unwrap then x = AA.Unwrap(x) end
        return x
    end)
    if not ok then return nil end
    if v == true or v == false then return v end
    return nil
end

local function emSpellKnown(id)
    for _, nm in ipairs({ "IsPlayerSpell", "IsSpellKnown" }) do
        local t = emTri(Host[nm], id)
        if t ~= nil then return t end
    end
    return nil
end

-- true = off cooldown, false = on it, nil = cannot read.
local function emSpellReady(id)
    local start, dur
    pcall(function()
        if C_Spell and type(C_Spell.GetSpellCooldown) == "function" then
            local cd = C_Spell.GetSpellCooldown(id)
            -- LAUNDERED (2026-11-20, live): in combat these come back SECRET, and the
            -- compare below threw "attempt to compare ... a secret number value" --
            -- which aborted QuestTick half-way through starting a retreat (no Sprint,
            -- no _fleeing flag, Defend turning us back to fight).
            if type(cd) == "table" then
                start = tonumber(AA.UnwrapNum and AA.UnwrapNum(cd.startTime) or cd.startTime)
                dur = tonumber(AA.UnwrapNum and AA.UnwrapNum(cd.duration) or cd.duration)
            end
        end
        if start == nil and type(GetSpellCooldown) == "function" then
            local s, d = GetSpellCooldown(id)
            start, dur = tonumber(AA.Unwrap and AA.Unwrap(s) or s), tonumber(AA.Unwrap and AA.Unwrap(d) or d)
        end
    end)
    if start == nil or dur == nil then return nil end
    -- The compare inside a pcall too: a value that is still secret is "cannot read".
    local okC, ready = pcall(function() return start == 0 or dur <= 1.5 end)  -- (<= 1.5: only the GCD)
    if not okC then return nil end
    return ready
end

-- The ready speed escape for our class (SPEED_ESCAPES), or nil.
local function speedEscape()
    local cls
    pcall(function()
        local _, c = UnitClass("player")
        c = AA.Unwrap and AA.Unwrap(c) or c
        if type(c) == "string" then cls = c end
    end)
    if not cls then return nil end
    return Fleeing._speedPick({ class = cls, known = emSpellKnown, ready = Fleeing._speedReady })
end

-- === WHEN THE COOLDOWN WILL NOT READ, OUR OWN MEMORY OF THE LAST CAST (2026-11-20) ===
--
-- Live, in combat: Sprint's C_Spell.GetSpellCooldown stays SECRET even laundered, so
-- emSpellReady answers nil ("cannot read") and the run was judged futile at 47% with
-- Sprint ready -- dead 12 s later. The player's own UNIT_SPELLCAST_SUCCEEDED for a
-- speed escape is recorded; with the cooldown unreadable, ready = never cast since
-- load, or SPEED_CD_SECS gone since (the untalented cooldown: a talent only makes us
-- wait longer than needed, never cast early).
Fleeing.SPEED_CD_SECS = 300
Fleeing._speedCastAt = Fleeing._speedCastAt or {}
function Fleeing._speedReady(id, now, castAt)
    local r = emSpellReady(id)
    if r ~= nil then return r end
    castAt = castAt or Fleeing._speedCastAt
    now = now or ((type(GetTime) == "function" and GetTime()) or 0)
    local last
    for _, c in pairs(Fleeing.SPEED_ESCAPES) do
        for _, sp in ipairs(c) do
            local t = castAt[sp.id]
            if t and (not last or t > last) then last = t end
        end
    end
    return last == nil or (now - last) >= Fleeing.SPEED_CD_SECS
end
pcall(function()
    local f = CreateFrame("Frame")
    f:RegisterUnitEvent("UNIT_SPELLCAST_SUCCEEDED", "player")
    f:SetScript("OnEvent", function(_, _, _, _, spellId)
        local id = AA.UnwrapNum and AA.UnwrapNum(spellId) or spellId
        if type(id) ~= "number" then return end
        for _, c in pairs(Fleeing.SPEED_ESCAPES) do
            for _, sp in ipairs(c) do
                if sp.id == id then Fleeing._speedCastAt[id] = GetTime() end
            end
        end
    end)
end)

-- Cast one emergency spell when the rules above say so. true = the tick is ours.
function Fleeing:_emergency(hp, count, now)
    local K = Fleeing.EMERGENCY
    if not futileGuardOn() then return false end          -- classic_beta only (and the guard switch)
    local cls
    pcall(function()
        local _, c = UnitClass("player")
        c = AA.Unwrap and AA.Unwrap(c) or c
        if type(c) == "string" then cls = c end
    end)
    if cls ~= "HUNTER" then return false end
    local escort = false
    pcall(function()
        local QE = AA.QuestEngine
        if QE and QE.EscortKeep then escort = QE.EscortKeep("an emergency escape") == true end
    end)
    -- Mid-cast: try again next tick (an instant spell would cancel it).
    local busy = false
    pcall(function()
        if type(UnitCastingInfo) == "function" and UnitCastingInfo("player") ~= nil then busy = true end
    end)
    local sp = Fleeing._emergencyPick({ classic = true, class = cls, hp = hp, attackers = count,
        escort = escort, now = now, lastAt = self._emergencyAt, known = emSpellKnown, ready = emSpellReady })
    if not sp or busy then return false end
    self._emergencyAt = now
    local okC = pcall(function()
        if not (type(Host.Unlock) == "function" and type(Host.CastSpellByID) == "function") then
            error("Host.Unlock/CastSpellByID unavailable", 0)
        end
        Host.Unlock(Host.CastSpellByID, sp.id)
    end)
    if not okC then return false end
    AA.Log:Info(LOG, "%s at %d%% health with %d on us (nowhere safe to run, no heal): cast %s.",
        sp.feign and "emergency" or "escape", math.floor(hp), count, sp.name)
    if not sp.feign then return false end                  -- Disengage: the normal rules go on
    pcall(function()
        local QE = AA.QuestEngine
        local set = AA.Threat and AA.Threat.AttackerSet and AA.Threat:AttackerSet()
        if QE and QE.NoteFledFrom and type(set) == "table" then QE.NoteFledFrom(set) end
    end)
    -- The pet keeps the mobs busy otherwise: called to heel, once.
    pcall(function()
        if emTri(UnitExists, "pet") == true and type(Host.PetFollow) == "function" then
            if type(Host.Unlock) == "function" then Host.Unlock(Host.PetFollow) end
        end
    end)
    self._feign = { at = now, id = sp.id }
    self._fleeing = true
    return true
end

-- The held tick after a Feign Death. true = still ours.
function Fleeing:_feignTick(inCombat, now)
    local fz, K = self._feign, Fleeing.EMERGENCY
    local count
    pcall(function()
        if AA.Threat and AA.Threat.AttackerCount then count = AA.Threat:AttackerCount() end
    end)
    if type(count) ~= "number" then count = nil end
    local function over(why, rest)
        self._feign, self._fleeing = nil, nil
        self._retreatCool = now + RETREAT_COOLDOWN
        AA.Log:Info(LOG, "feign death: over, %s after %.0fs (%s%% health)", why, now - fz.at,
            tostring(math.floor(playerHp() or -1)))
        if rest then
            pcall(function()
                if AA.Rest and AA.Rest.RaisePullFloor then AA.Rest:RaisePullFloor("fled") end
                if AA.Rest and AA.Rest.Request then AA.Rest:Request("after feigning death") end
            end)
        end
        return false
    end
    if not inCombat and (count == nil or count == 0) then
        fz.calmAt = fz.calmAt or now
        if (now - fz.calmAt) >= K.calmSecs then return over("combat dropped", true) end
        return true
    end
    fz.calmAt = nil
    if (now - fz.at) >= K.holdMax then return over("held " .. K.holdMax .. " s and combat never dropped") end
    if (now - fz.at) >= K.failSecs and inCombat and type(count) == "number" and count >= 1 then
        return over(("it did not hold, %d still on us"):format(count))
    end
    return true
end

-- One quest-engine tick. TRUE while the retreat owns the character: the caller
-- must not pick a target, face, approach or travel on that tick.
function Fleeing:QuestTick(inCombat)
    local now = (GetTime and GetTime()) or 0
    -- A retreat that went stale (see IsFleeing) is dropped before it is looked
    -- at: it must not resume, minutes later, from where a stopped engine left it.
    self:IsFleeing()
    self._tickAt = now
    local r = self._retreat
    -- A Feign Death in hand holds the tick until combat drops (see _feignTick).
    if self._feign and not r then
        if self:_feignTick(inCombat, now) then return true end
        return false
    end

    -- A bundle's `AA` is the ENGINE table and this module lives on the host
    -- one. Put there from here -- a delivered file -- for the same reason
    -- threat.lua does it: engine_host.lua is in the LOADER_SET.
    do
        local LN = AA.Engine
        if LN and LN.Fleeing ~= self then pcall(function() LN.Fleeing = self end) end
    end

    if r then
        local px, py, pz
        pcall(function() px, py, pz = Host.ObjectPosition("player") end)
        local count
        pcall(function()
            if AA.Threat and AA.Threat.AttackerCount then count = AA.Threat:AttackerCount() end
        end)
        if type(count) ~= "number" then count = nil end

        -- A run that still has two on us at 25%: Feign Death beats a death in the back.
        if inCombat and count then
            local h = playerHp()
            if type(h) == "number" then
                local okE, owned = pcall(self._emergency, self, h, count, now)
                if okE and owned then
                    self._retreat = nil
                    pcall(function() if AA.Navigation and AA.Navigation.Stop then AA.Navigation:Stop() end end)
                    return true
                end
            end
        end

        -- === OVER: COMBAT HAS DROPPED ===================================
        -- The flag down AND nobody counted on us (a count that will not read
        -- is not "an attacker"), for RETREAT_CALM seconds RUNNING -- the flag
        -- flickers, and stopping on one quiet sample is how a mob catches up.
        if not inCombat and (count == nil or count == 0) then
            r.calmAt = r.calmAt or now
            if (now - r.calmAt) >= RETREAT_CALM then
                retreatEnd(self, "combat dropped", now, { stop = true, rest = true })
                return false
            end
        else
            r.calmAt = nil
        end

        -- === THE LAST RESORT ============================================
        if (now - r.at) > RETREAT_CAP then
            AA.Log:Warn(LOG, "fled for %ds and combat never dropped, giving the character back.",
                RETREAT_CAP)
            retreatEnd(self, RETREAT_CAP .. " s cap", now, { stop = true, cool = true })
            return false
        end

        -- === RECOVERED: THE REASON TO RUN IS GONE ========================
        -- Issue 37 (a warlock at 10% mana, one Kolkar at 100%, fled 485 yd at
        -- 39% health and ran 100 s while mana went to 100% and health to 76%):
        -- combat does not drop while chasers or new aggro keep it up, and the
        -- cap is 180 s. So after RETREAT_RECOVER_SECS, with health a margin
        -- above the floor and the start rules (hp, count) no longer asking for
        -- a retreat, the run is over and the fight is ours again. No long
        -- cooldown: if health falls under the floor again a new run may start.
        -- A health or count that will not read is a question, not a recovery.
        do
            local secs = tonumber(AA.Config and AA.Config:Get("flee.recover_secs", RETREAT_RECOVER_SECS))
                or RETREAT_RECOVER_SECS
            local hpNow = playerHp()
            local floor = tonumber(AA.Config and AA.Config:Get("quest.flee_hp", RETREAT_DEF.hp))
                or RETREAT_DEF.hp
            if secs > 0 and (now - r.at) >= secs and type(hpNow) == "number" and count ~= nil
               and floor > 0 and hpNow >= floor + RETREAT_RECOVER_MARGIN
               and Fleeing._wantsRetreat(hpNow, count, {
                    hp = floor,
                    attackers = AA.Config and AA.Config:Get("quest.flee_attackers", RETREAT_DEF.attackers)
                        or RETREAT_DEF.attackers,
                    fresh = count > 0 and freshestAttacker() or nil,
               }) == nil then
                retreatEnd(self, ("recovered (%d%% health, %d on us) -- turning to fight"):format(
                    math.floor(hpNow), count), now, { stop = true, coolSecs = RETREAT_BOXED_COOL })
                return false
            end
        end

        -- THE TARGET COMES BACK, AND IS DROPPED AGAIN. Measured live
        -- 2026-10-07 10:40:07, one second after a retreat started:
        --
        --   fleeing: 29% health, 2 attackers -> 5948,323
        --   combat: inCombat=true engaged=2 target=false
        --   combat: inCombat=true engaged=2 target=true      <- same second
        --
        -- and again every second of the 19:29 run. The client selects your
        -- attacker when you are hit with nothing selected, so the retreat does
        -- not rely on the target STAYING gone: it drops it again, at most
        -- every RETREAT_RECLEAR seconds. An unreadable "have I a target?" is
        -- treated as yes.
        if (now - (r.clearedAt or 0)) >= RETREAT_RECLEAR
            and AA.SafeBool(true, UnitExists, "target") then
            r.clearedAt = now
            pcall(function()
                if type(Host.Unlock) == "function" and type(Host.ClearTarget) == "function" then Host.Unlock(Host.ClearTarget) end
            end)
        end

        if not (px and py) or not r.dest then return true end

        -- How far we have run, and whether we are moving at all.
        if r.lastX then
            local dx, dy = px - r.lastX, py - r.lastY
            r.ran = (r.ran or 0) + (dx * dx + dy * dy) ^ 0.5
        end
        r.lastX, r.lastY = px, py
        do
            local dx, dy = px - (r.ancX or px), py - (r.ancY or py)
            if not r.ancX or (dx * dx + dy * dy) >= RETREAT_STALL_YD * RETREAT_STALL_YD then
                r.ancX, r.ancY, r.ancAt = px, py, now
            end
            -- A recovery that got us RUNNING again is not a failed one: the
            -- cornered count is of recoveries that did not help.
            if r.recovX then
                local fx, fy = px - r.recovX, py - r.recovY
                if (fx * fx + fy * fy) >= RETREAT_FREED_YD * RETREAT_FREED_YD then
                    r.recov, r.recovX, r.recovY = nil, nil, nil
                end
            end
        end

        -- === THE ROUTE WAS REFUSED, OR THERE IS NONE =====================
        -- Any way out, not just a hub (2026-10-20): a leg whose ringed route
        -- its judge refused (it ran through a camp), or that found no route
        -- at all, is crossed off and the NEXT WAY OUT is asked for -- round
        -- the rings, like every leg (EVERY WAY OUT AVOIDS EVERY CAMP). When
        -- RETREAT_TRIES ways out in a row have gone, every way out runs
        -- through somebody else's camp: the retreat ends and we fight here.
        if r.failed and r.failed == r.dest then
            r.failed = nil
            local was = r.dest
            if not refusedNear(r, was.x, was.y) then
                r.refused = r.refused or {}
                r.refused[#r.refused + 1] = { x = was.x, y = was.y }
            end
            r.tries = (r.tries or 0) + 1
            local alt
            if r.tries < RETREAT_TRIES then
                local okN, d = pcall(nextDest, self, r, px, py, pz, {})
                alt = okN and d or nil
            end
            if alt then
                AA.Log:Debug(LOG, "fleeing: no clean way to %s, %s instead", destText(was), destText(alt))
                retreatMove(self, alt)
                r.legX, r.legY = px, py
                r.ancX, r.ancY, r.ancAt = px, py, now
                return true
            end
            local boxedCool
            boxedCool, self._boxed = Fleeing._boxedCool(self._boxed, now)
            retreatEnd(self, ("every way out runs through another camp (%d tried) -- fighting on"):format(r.tries),
                now, { stop = true, coolSecs = boxedCool })
            return false
        end

        -- === ARRIVED ====================================================
        local dx, dy = px - r.dest.x, py - r.dest.y
        local arriveYd = (r.dest.kind == "hub") and RETREAT_HUB_ARRIVE or RETREAT_ARRIVE_YD
        if (dx * dx + dy * dy) <= arriveYd * arriveYd then
            if r.dest.kind == "hub" and not r.hubLeft then
                -- AMONG FRIENDS. Stay in the flee state -- nothing targets,
                -- faces or hits -- until combat drops (above) or the linger
                -- runs out. And then RUN ON: arriving somewhere still in
                -- combat does not end a retreat (2026-10-07; it used to hand
                -- the character back here with a 30 s no-flee cooldown, which
                -- was the 20 s "turn and fight" again by another door).
                r.arrivedAt = r.arrivedAt or now
                r.ancAt = now
                if (now - r.arrivedAt) <= RETREAT_HUB_LINGER then return true end
                r.hubLeft = true
                AA.Log:Info(LOG, "fleeing: still in combat at %s after %ds, running on",
                    tostring(r.dest.name), RETREAT_HUB_LINGER)
            end
            -- ARRIVED AND THEY ARE STILL ON US: KEEP GOING. Along the road if
            -- there is one -- the same way we were heading, never swinging
            -- back toward the quest area (RoadTarget's `heading`) -- else a
            -- hop to clear ground. Owner: "keep running along the road ...
            -- till combat drops".
            local heading
            if r.legX then
                local hx, hy = r.dest.x - r.legX, r.dest.y - r.legY
                if hx * hx + hy * hy >= 1 then heading = { x = hx, y = hy } end
            end
            -- A fresh box round where we are now, if the cache has one; if it
            -- has to be asked for, this leg uses the box we already hold (it
            -- reaches 350 yd and a leg is 150) and the answer serves the next.
            askRoads(self, px, py, function(seg) if seg and self._retreat == r then r.roads = seg end end)
            -- A leg that got us somewhere: the count of refused ways out
            -- starts again from here.
            r.tries = 0
            local okN, dest = pcall(nextDest, self, r, px, py, pz, { heading = heading, hopOnly = true })
            if not okN then dest = nil end
            if dest and dest.kind == "road" then
                AA.Log:Debug(LOG, "fleeing: still in combat at the road, %.0f yd further along", dest.along)
            end
            if not dest then
                -- NOWHERE FURTHER TO RUN. Review, 2026-10-08, CRITICAL: this
                -- used to `return true` without moving. Every later tick then
                -- arrived again, the stuck / cornered logic below was never
                -- reached, and the character stood in flee state -- attacking
                -- nothing, being hit -- until the 180 s cap. It is the same
                -- situation as a retreat that cannot START ("nowhere clear to
                -- run"), and gets the same answer: the fight we are in is the
                -- smaller one.
                retreatEnd(self, "nowhere further to run -- turning to fight", now,
                    { stop = true, cool = true })
                return false
            end
            retreatMove(self, dest)
            r.legX, r.legY = px, py
            r.ancX, r.ancY, r.ancAt = px, py, now
            return true
        end

        -- === STUCK ======================================================
        if (now - (r.ancAt or now)) >= RETREAT_STALL then
            local recov = r.recov or {}
            for i = #recov, 1, -1 do
                if (now - recov[i]) > RETREAT_CORNER_SECS then table.remove(recov, i) end
            end
            r.recov = recov
            if #recov >= RETREAT_CORNER_N then
                -- CORNERED. Three jumps and three fresh routes in ten seconds
                -- and we have not moved two yards: there is no way out, and
                -- being hit in the back is worse than fighting.
                retreatEnd(self, "cornered (stuck " .. #recov .. " times in "
                    .. RETREAT_CORNER_SECS .. "s) -- turning to fight", now, { stop = true, cool = true })
                return false
            end
            recov[#recov + 1] = now
            r.recovX, r.recovY = px, py
            r.ancAt = now
            retreatJump()
            retreatMove(self, r.dest)
        end
        return true
    end

    if not inCombat then
        -- The fight is over: its race is over with it.
        self._stayLogged, self._hist, self._mobHist = nil, nil, nil
        self._futileLogged, self._outclassLogged = nil, nil
        return false
    end
    local forced = self._forced
    if forced and now > forced.untilT then forced, self._forced = nil, nil end
    if self._retreatCool and now < self._retreatCool and not forced then
        -- A refused run leaves a 3 s cool-off; the emergency escape is not held by it
        -- while the rules last wanted out (self._wantedOut, below).
        if self._wantedOut and (now - self._wantedOut) <= 6 then
            local h, n = playerHp(), nil
            pcall(function() if AA.Threat and AA.Threat.AttackerCount then n = AA.Threat:AttackerCount() end end)
            if type(h) == "number" and type(n) == "number" then
                local okE, owned = pcall(self._emergency, self, h, n, now)
                if okE and owned then return true end
            end
        end
        return false
    end
    local hp = playerHp()
    local count
    pcall(function()
        if AA.Threat and AA.Threat.AttackerCount then count = AA.Threat:AttackerCount() end
    end)
    if type(count) ~= "number" then count = nil end
    local C = AA.Config
    -- combat.max_pull as pull_control.lua's MaxPull reads it: a whole number of
    -- 1 or more, else the default.
    local maxPull
    pcall(function() maxPull = tonumber(C:Get("combat.max_pull", MAX_PULL_DEF)) end)
    -- The Grinding profile's override (Forever, grinder running, set): else as read.
    pcall(function() if AA.GrindOverrides then maxPull = AA.GrindOverrides:Get("combat.max_pull", maxPull) end end)
    if not maxPull or maxPull < 1 then maxPull = MAX_PULL_DEF end
    maxPull = math.floor(maxPull)
    local fleeFloor = C and C:Get("quest.flee_hp", RETREAT_DEF.hp) or RETREAT_DEF.hp
    -- === THE RACE (see Fleeing._race) =================================
    -- Sampled every tick of the fight, so the TTDs have a window to read.
    -- Run FIRST since 2026-10-20: the adds rule (ADDS ARRIVING) reads it.
    local race, mobs, kill, ourTtd, ourRate
    do
        -- Our health, from the same read as the rules below.
        local h = self._hist or {}
        self._hist = h
        if type(hp) == "number" then
            h[#h + 1] = { t = now, hp = hp }
            while #h > 1 and (now - h[1].t) > SAMPLE_WINDOW do table.remove(h, 1) end
        end
        local ourKnown = #h >= 2 and (h[#h].t - h[1].t) >= 1
        local rate
        mobs, rate = self:_sampleMobs(now)
        ourRate = rate
        ourTtd = Fleeing._ttd(h)
        kill = Fleeing._killTime(mobs, rate)
        local top
        for i = 1, #(mobs or {}) do
            local mh = tonumber(mobs[i] and mobs[i].hp)
            if mh and (not top or mh > top) then top = mh end
        end
        race = Fleeing._race(kill, ourTtd, ourKnown, { hp = hp, topMobHp = top })
    end
    local why = Fleeing._wantsRetreat(hp, count, {
        hp = fleeFloor,
        attackers = C and C:Get("quest.flee_attackers", RETREAT_DEF.attackers) or RETREAT_DEF.attackers,
        fresh = count and freshestAttacker() or nil,
        overpull = maxPull + Fleeing.OVERPULL_OVER_MAX,
        adds = maxPull + 1,
        weighed = count and attackersWeighed() or nil,
        race = race,
    })
    -- A rotation asked (Fleeing:Force): that is the reason, whatever the health
    -- rules said, and the race does not talk it out of it.
    if forced then
        self._forced = nil
        why = "asked"
    end
    -- A floor of 0 is "never flee" and the race does not add a reason to.
    if why and why ~= "asked" and race == "stay" then
        if not self._stayLogged then
            self._stayLogged = true
            AA.Log:Info(LOG, "not fleeing at %d%% health: %d on us, dead in %.1fs, we last %s. Fighting on, "
                .. "resting after.", math.floor(hp or 0), #mobs, kill,
                ourTtd and ("%.1fs"):format(ourTtd) or "(health not falling)")
        end
        return false
    end
    if not why and race == "lose" and type(hp) == "number" and hp <= Fleeing.RACE.EARLY_HP
       and (tonumber(fleeFloor) or 0) > 0 then
        why = "losing"
        AA.Log:Info(LOG, "losing the race: %d on us need %.1fs to kill, we last %.1fs at %d%%, leaving "
            .. "while we can.", #mobs, kill, ourTtd, math.floor(hp))
    end
    if not why then
        self._boxedLogged = nil
        return false
    end

    self._wantedOut = now
    -- NO HEAL, NOWHERE SAFE: a hunter's Feign Death (see EMERGENCY) comes before the
    -- run, which two same-speed casters would only turn into a death in the back.
    if why ~= "asked" and type(hp) == "number" and count then
        local okE, owned = pcall(self._emergency, self, hp, count, now)
        if okE and owned then return true end
    end

    local px, py, pz
    pcall(function() px, py, pz = Host.ObjectPosition("player") end)
    if not (px and py) then return false end
    -- THE ROAD FIRST -- if we already know it. askRoads answers at once from
    -- its cache; otherwise the answer comes later and onRoads below switches
    -- the run to it. Either way nothing here waits.
    local r = { at = now, clearedAt = now, ran = 0, lastX = px, lastY = py,
                ancX = px, ancY = py, ancAt = now, startX = px, startY = py, legX = px, legY = py }
    local sync, roadsNow = true, nil
    local function onRoads(seg)
        if sync then roadsNow = seg return end
        -- LATE. Only for the retreat that asked, only if it is not already on
        -- a road (or standing in a hub), and only once.
        if not seg or self._retreat ~= r or r.switched then return end
        r.roads = seg
        if r.dest and (r.dest.kind == "road" or r.arrivedAt) then return end
        local qx, qy, qz
        pcall(function() qx, qy, qz = Host.ObjectPosition("player") end)
        if not (qx and qy) then return end
        local d = roadDest(self, seg, qx, qy, qz, nil)
        if not d then return end
        -- Not a way out already refused on this retreat (EVERY WAY OUT
        -- AVOIDS EVERY CAMP), and the switch is judged like any leg.
        if refusedNear(r, d.x, d.y) then return end
        r.switched = true
        if d.kind == "road" then
            AA.Log:Debug(LOG, "fleeing: -> the road, %.0f yd away, then %.0f yd along it", d.toRoad, d.along)
        else
            AA.Log:Debug(LOG, "fleeing: -> %s, %.0f yd by the road", tostring(d.name), d.dist)
        end
        retreatMove(self, d)
        r.legX, r.legY = qx, qy
        r.ancX, r.ancY, r.ancAt = qx, qy, (GetTime and GetTime()) or now
    end
    -- _retreat is set BEFORE asking: roadDest reads the start position off it.
    self._retreat = r
    askRoads(self, px, py, onRoads)
    sync = false
    r.roads = roadsNow
    local dest
    do
        local okN, d = pcall(nextDest, self, r, px, py, pz, {})
        dest = okN and d or nil
    end
    local countText = count and tostring(count) or "?"
    if not dest then
        -- BOXED IN. No hub, no trail, and every way out runs into somebody
        -- else's ring: that is not an escape. Said once.
        if not self._boxedLogged then
            self._boxedLogged = true
            AA.Log:Info(LOG, "fleeing: %d%% health, %s attackers, nowhere clear to run, fighting on",
                math.floor(hp), countText)
        end
        self._retreatCool = now + 3
        self._retreat = nil          -- (a late road answer finds no retreat and does nothing)
        return false
    end
    self._boxedLogged = nil

    -- A RUN THAT CANNOT SUCCEED (see Fleeing._futile). Not for a rotation's
    -- own request ("asked"). Re-judged every 3 s while the reason stands.
    local okB, boost = pcall(speedEscape)
    if not okB then boost = nil end
    if why ~= "asked" and futileGuardOn() then
        local outclass = attackersOutclass()
        local okG, no = pcall(Fleeing._futile, { dest = dest, ourTtd = ourTtd, mobs = mobs,
            rate = ourRate, slowed = attackersSlowed(), boost = boost ~= nil,
            outclassed = outclass ~= nil })
        if okG and not no and outclass and not self._outclassLogged then
            self._outclassLogged = true
            AA.Log:Info(LOG, "running at %d%% health (%s) although nowhere safe may be in reach: "
                .. "an attacker is too strong to fight (%s).", math.floor(hp or 0), tostring(why), outclass)
        end
        if okG and no then
            if not self._futileLogged then
                self._futileLogged = true
                AA.Log:Info(LOG, "not running at %d%% health (%s): %s. Fighting on.",
                    math.floor(hp or 0), tostring(why), no)
            end
            self._retreatCool = now + 3
            self._retreat = nil
            return false
        end
    end

    self._fleeing = true
    -- The pack we are running from is not pulled again for a while: the kill
    -- pickers skip these guids (QuestEngine._shunnedAfterFlee) unless they are on
    -- us. Bigger fled the same Princess pack three times and died on the third.
    pcall(function()
        local QE = AA.QuestEngine
        local set = AA.Threat and AA.Threat.AttackerSet and AA.Threat:AttackerSet()
        if QE and QE.NoteFledFrom and type(set) == "table" then QE.NoteFledFrom(set) end
    end)
    if why == "fresh" then
        countText = countText .. " attackers, a fresh one at "
            .. tostring(math.floor(freshestAttacker() or -1)) .. "%"
    else
        countText = countText .. " attackers"
    end
    local where
    if dest.kind == "road" then
        where = ("the road, %.0f yd away, then %.0f yd along it"):format(dest.toRoad, dest.along)
    elseif dest.kind == "hub" then
        where = ("%s %.0f yd along the road"):format(tostring(dest.name), dest.dist)
    elseif dest.kind == "trail" then
        where = ("back along our trail %.0f yd"):format(dest.dist)
    else
        where = ("clear ground %.0f yd away"):format(dest.dist)
    end
    if why == "asked" then
        AA.Log:Info(LOG, "fleeing: asked by the rotation (%s): %s at %d%% -> %s",
            forced.why, countText, math.floor(hp or 0), where)
    elseif why == "overpulled" then
        AA.Log:Info(LOG, "fleeing: overpulled: %s at %d%% -> %s", countText, math.floor(hp), where)
    elseif why == "adds" then
        AA.Log:Info(LOG, "fleeing: adds arriving: %s, more than the pull of %d, at %d%% (%s) -> %s",
            countText, maxPull, math.floor(hp),
            race == "lose" and "losing the race" or "the race cannot tell yet", where)
    else
        AA.Log:Info(LOG, "fleeing: %d%% health, %s -> %s", math.floor(hp), countText, where)
    end
    -- Pass the FUNCTION to Unlock, never the name (engine_host.lua, 2026-09-26).
    -- StopAttack too: a swing that lands keeps the mob in combat with us.
    pcall(function()
        if type(Host.Unlock) == "function" and type(Host.StopAttack) == "function" then Host.Unlock(Host.StopAttack) end
    end)
    pcall(function()
        if type(Host.Unlock) == "function" and type(Host.ClearTarget) == "function" then Host.Unlock(Host.ClearTarget) end
    end)
    retreatMove(self, dest)
    -- THE SPRINT THE JUDGE COUNTED ON (SPEED_ESCAPES), cast once the run is under way.
    if boost then
        local okS = pcall(function()
            if not (type(Host.Unlock) == "function" and type(Host.CastSpellByID) == "function") then
                error("Host.Unlock/CastSpellByID unavailable", 0)
            end
            Host.Unlock(Host.CastSpellByID, boost.id)
        end)
        AA.Log:Info(LOG, "fleeing: %s %s", tostring(boost.name), okS and "cast" or "could not be cast")
    end
    return true
end

function Fleeing:Init()
    AA.Log:Debug(LOG, "ready (enabled=%s)", tostring(bool("enabled")))
end

AA.Fleeing = Fleeing
return Fleeing
