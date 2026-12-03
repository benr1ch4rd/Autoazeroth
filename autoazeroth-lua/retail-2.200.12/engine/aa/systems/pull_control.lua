-- aa/systems/pull_control.lua -- how many mobs a pull would bring, and what to
-- do about it.
--
-- Spec: docs/superpowers/specs/2026-10-07-pull-control-design.md (part 3 of
-- rings -> avoidance -> pull control). Owner:
--
--   2026-10-05  "really we should have a max mobs to pull setting ... default
--               be 2 ... and if there are more than 2 mobs on the quest
--               objective we have to go into a 'clear objective area' state,
--               where we pick 2 mobs at a time to kill and try NOT to agro the
--               rest instantly."
--   2026-10-06  "overpulling or standing too close to an agrod mob can then
--               make the agro chain".
--   2026-10-07  "its killed something and went down to 30%HP, then attacked
--               something else close by"; "do it all".
--
-- The evidence (live logs, 2026-10-06/07): in the Longshore murloc camp the
-- next mob 3-26 yd away was opened on after every kill, with Charge, into the
-- pack -- five deaths; in Ameth'Aran the character fought where the mob stood,
-- inside two or three other rings, and the next one walked into the fight.
--
-- === WHAT IS HERE ========================================================
--
-- THE RULES, PURE. Every function below the live layer takes its world as
-- arguments -- a target, and `mobs`, the list AA.Aggro:Mobs() gives: hostile,
-- living mobs that are NOT in combat, as { guid, x, y, r, elite, grey }.
--
-- GREY MOBS ARE IN IT (2026-10-08), flagged grey = true. A grey mob does not
-- aggro from range, so its `r` is no ring: it never "covers the fight spot",
-- is not stepped around by EdgePoint and does not block a FightSpot. But it
-- JOINS WHEN ITS PACK-MATE IS PULLED, so it is a pack member like any other.
-- Live, 16:24 that day, level 18: the Den Mother (19) and four Thistle Cubs
-- (9-10, grey) were sized 1 from the ring list -- Charge, five attackers, dead.
-- The quest engine (aa/systems/quest_engine.lua) and the warrior bundle call
-- them; nothing here moves the character.
--
-- === UNKNOWN IS NEVER "CLEAR" ============================================
--
-- `mobs == nil` means the rings could not be had (no engine, no object
-- manager). Every rule then answers nil -- "cannot tell" -- and each caller
-- falls back to what it did before pull control existed FOR THAT DECISION. It
-- never answers "alone" or "safe" on a nil.
local Host, AA = ...

local PC = { name = "PullControl" }

-- A PACK (owner, 2026-10-07): "if we pull a mob in a pack, then we end up
-- pulling the entire pack... a pack we can say, 2-3 mobs within 15 - 20yds of
-- eachother". Two mobs this close, mob to mob in 2D, are linked; a pack is
-- everything reachable through such links. (It was LINK_YD = 10, neighbours of
-- the target only -- a loose line of three read as three pulls of 1.)
PC.PACK_LINK_YD   = 18
PC.PACK_CAP       = 8      -- the walk stops counting here: a huge camp costs nothing
PC.DEFAULT_MAX    = 2
PC.FIGHT_REACH_YD = 35     -- how far back a fight spot may be
PC.FIGHT_MIN_YD   = 15     -- ...and how far it must be, or nothing was drawn out
PC.RING_PAD_YD    = 3
PC.EDGE_INSET_YD  = 2      -- how far inside the target's ring we step to be noticed
PC.CLEAR_WAIT     = 20     -- s to wait for a smaller pull to open
PC.PACK_MEMORY_SECS = 120  -- s a pack judged over the slider is remembered (so it is not re-sized in a ping-pong)

local function num(v) return type(v) == "number" end

-- === 1. PULL SIZE ========================================================
--
-- THE PACK. Every OTHER mob in `mobs` reachable from the target through links
-- of PACK_LINK_YD or less -- transitive: T-A 15 yd and A-B 15 yd puts B in T's
-- pack though it stands 30 yd from T. `mobs` is already "hostile, living, not
-- fighting" (see the head of this file) and a GREY mob links, and is counted,
-- exactly as any other -- as a target too. The walk stops once the
-- pack (the target included) reaches PACK_CAP: past any slider value the
-- answer is the same, and a forty-mob camp must not cost forty passes.
--
-- Returns members, elite, taken:
--   members  the other mobs of the pack (never the target itself)
--   elite    an elite is in it (the target included)
--   taken    [index into mobs] = true for members and the target's own entry
-- nil when it cannot be told (no ring list, no target position): NEVER "a
-- pack of 1".
function PC.Pack(target, mobs)
    if type(mobs) ~= "table" or type(target) ~= "table" then return nil end
    if not (num(target.x) and num(target.y)) then return nil end
    local elite = target.elite == true
    local taken = {}
    for i = 1, #mobs do
        local m = mobs[i]
        if type(m) ~= "table" or not (num(m.x) and num(m.y)) then
            taken[i] = true
            if type(m) == "table" and m.guid ~= nil and m.guid == target.guid and m.elite == true then elite = true end
        elseif m.guid ~= nil and m.guid == target.guid then
            taken[i] = true
            if m.elite == true then elite = true end
        end
    end
    local members = {}
    local link2 = PC.PACK_LINK_YD * PC.PACK_LINK_YD
    local fx, fy, at = { target.x }, { target.y }, 1     -- the frontier
    while at <= #fx and (1 + #members) < PC.PACK_CAP do
        local ax, ay = fx[at], fy[at]
        at = at + 1
        for i = 1, #mobs do
            if not taken[i] then
                local m = mobs[i]
                local dx, dy = m.x - ax, m.y - ay
                if (dx * dx + dy * dy) <= link2 then
                    taken[i] = true
                    members[#members + 1] = m
                    if m.elite == true then elite = true end
                    fx[#fx + 1], fy[#fy + 1] = m.x, m.y
                    if (1 + #members) >= PC.PACK_CAP then break end
                end
            end
        end
    end
    return members, elite, taken
end

-- The size of the pull: the PACK, plus every mob outside it whose own aggro
-- ring covers the spot we would fight at (`spot`, default where the target
-- stands -- a melee character fights there). A GREY mob has no such ring: it
-- is counted through the pack link or not at all. Second return: is an elite
-- in that group (the target included)?
function PC.PullSize(target, mobs, spot)
    local members, elite, taken = PC.Pack(target, mobs)
    if members == nil then return nil end
    local sx, sy = target.x, target.y
    if type(spot) == "table" and num(spot.x) and num(spot.y) then sx, sy = spot.x, spot.y end
    local n = 1 + #members
    for i = 1, #mobs do
        if not taken[i] then
            local m = mobs[i]
            if num(m.r) and m.grey ~= true then
                local dx, dy = m.x - sx, m.y - sy
                if (dx * dx + dy * dy) < m.r * m.r then
                    n = n + 1
                    if m.elite == true then elite = true end
                end
            end
        end
    end
    return n, elite
end

-- === 2. CHOOSING THE TARGET ===============================================
--
-- `cands` are the mobs that satisfy the objective, as the engine found them:
-- { unit, guid, x, y, d, elite, named }. The pick is the SMALLEST pull, the
-- nearer on a tie -- clearTarget's least-linked rule, now for kill objectives.
--
-- NO ELITE REFUSAL (owner, 2026-11-19: "THE BOT SHOULD JUST QUEST"). An elite, or
-- elite company, is not a reason to refuse a candidate: the guide names the
-- target and the bot does what the guide says. The pick is the smallest pull.
--
-- Returns pick, size, info:
--   info.over      the smallest pull is above opts.maxPull (the CLEAR state)
--   info.smallest  that size
--   info.unknown   no ring data, or the pick could not be sized: the pick is
--                  the NEAREST candidate, exactly as before pull control
function PC.Choose(cands, mobs, opts)
    if type(cands) ~= "table" or #cands == 0 then return nil, nil, {} end
    local maxPull = tonumber(opts and opts.maxPull) or PC.DEFAULT_MAX
    local function nearest(list)
        local best
        for i = 1, #list do
            local c = list[i]
            if num(c.d) and (not best or c.d < best.d) then best = c end
        end
        return best or list[1]
    end
    if type(mobs) ~= "table" then
        return nearest(cands), nil, { unknown = true }
    end
    local best, bestSize, unsized = nil, nil, {}
    for i = 1, #cands do
        local c = cands[i]
        local size = PC.PullSize(c, mobs)
        if size == nil then
            unsized[#unsized + 1] = c
        else
            if not best or size < bestSize
                or (size == bestSize and (c.d or math.huge) < (best.d or math.huge)) then
                best, bestSize = c, size
            end
        end
    end
    if not best then
        if #unsized > 0 then return nearest(unsized), nil, { unknown = true } end
        return nil, nil, {}
    end
    return best, bestSize, { over = bestSize > maxPull, smallest = bestSize }
end

-- === 4. NO GAP CLOSER INTO A PACK ========================================
--
-- Charge lands us where the target stands. true = it is a pack of one on
-- ground no other mob's ring covers; false = it does not; nil = cannot tell, and the
-- caller holds the ability (the same rule as war_aoe_safe).
function PC.GapCloserSafe(target, mobs)
    local size = PC.PullSize(target, mobs)
    if size == nil then return nil end
    return size == 1
end

-- === 3. PULL BACK ========================================================
--
-- Fighting the target where it stands would bring company (its pull is more
-- than 1 -- which also covers "it stands inside another mob's ring"). A pack
-- comes wherever we fight; the pull-back still takes the fight out of the
-- rings of everything that is NOT in it.
function PC.NeedsPullBack(target, mobs)
    local size = PC.PullSize(target, mobs)
    if size == nil then return nil end
    return size > 1
end

local EDGE_BEARINGS = 16

-- Where to stand so the target notices us and nobody else does: a point just
-- inside the target's OWN ring, on the side with the fewest other rings over
-- it, the nearest such point to us. nil when the target has no ring of its own
-- (a neutral mob never notices anyone) or the data is missing.
--
-- `inset` (optional, default EDGE_INSET_YD): how far inside the ring to stand.
-- The engine steps it up when the mob has not noticed us at the edge (the
-- ring is an estimate) -- nearer on the same rule, never a run to melee.
function PC.EdgePoint(target, px, py, mobs, inset)
    if type(mobs) ~= "table" or type(target) ~= "table" then return nil end
    if not (num(target.x) and num(target.y) and num(px) and num(py)) then return nil end
    local r = target.r
    if not num(r) then
        for i = 1, #mobs do
            if mobs[i].guid ~= nil and mobs[i].guid == target.guid and num(mobs[i].r) then r = mobs[i].r end
        end
    end
    if not num(r) then return nil end
    local R = math.max(r - (num(inset) and inset or PC.EDGE_INSET_YD), 1)
    local best, bestRings, bestD
    for k = 0, EDGE_BEARINGS - 1 do
        local a = k * 2 * math.pi / EDGE_BEARINGS
        local x, y = target.x + R * math.cos(a), target.y + R * math.sin(a)
        local rings = 0
        for i = 1, #mobs do
            local m = mobs[i]
            if type(m) == "table" and num(m.x) and num(m.y) and num(m.r) and m.grey ~= true
                and not (m.guid ~= nil and m.guid == target.guid) then
                local dx, dy = x - m.x, y - m.y
                if dx * dx + dy * dy < m.r * m.r then rings = rings + 1 end
            end
        end
        local d = (x - px) ^ 2 + (y - py) ^ 2
        if not best or rings < bestRings or (rings == bestRings and d < bestD) then
            best, bestRings, bestD = { x = x, y = y, rings = rings }, rings, d
        end
    end
    return best
end

-- === THE WAY THERE, NOT ONLY THE SPOT (2026-10-20) ======================
--
-- How many of `rings` the straight walk from (px, py) to (x, y) ENTERS -- a
-- ring that already covers the start does not count: we are in it now, and
-- walking out of it is the point. PURE. nil when the positions do not read (a
-- question, never "clear").
--
-- Why: the fight spot and the out-of-sight spot were each tested for where
-- they ARE -- outside every ring -- and never for the walk to them. That walk
-- is a combat-owned move, and combat-owned moves never route round rings
-- (aa/systems/navigation.lua, "self._avoid is nil for a leg that must never
-- avoid"), so it goes more or less straight -- through whatever stands between
-- us and the clear ground. Today's deaths (2026-10-20), adds by what the bot
-- was doing in the seconds before: 6 of 29 came during or just after a drag
-- or a step out of a caster's sight -- 08:10:06 (stepping out of Fizzle
-- Darkstorm's sight, a Burning Blade Fanatic joined), 08:22:08/09 and
-- 08:26:16 (two each), 13:12:10 (dragging a Dustwind Storm Witch, a Dustwind
-- Savage joined) and 13:27:42 (dragging a Venomtail Scorpid 25 yd, a second
-- scorpid joined one second in).
function PC.PathRings(px, py, x, y, rings)
    if not (num(px) and num(py) and num(x) and num(y)) or type(rings) ~= "table" then return nil end
    local n = 0
    local vx, vy = x - px, y - py
    local len2 = vx * vx + vy * vy
    for i = 1, #rings do
        local g = rings[i]
        if type(g) == "table" and num(g.x) and num(g.y) and num(g.r) then
            local r2 = g.r * g.r
            local sx, sy = px - g.x, py - g.y
            if sx * sx + sy * sy >= r2 then
                local t = 0
                if len2 > 0 then
                    t = ((g.x - px) * vx + (g.y - py) * vy) / len2
                    if t < 0 then t = 0 elseif t > 1 then t = 1 end
                end
                local cx, cy = px + t * vx - g.x, py + t * vy - g.y
                if cx * cx + cy * cy < r2 then n = n + 1 end
            end
        end
    end
    return n
end

-- The un-padded rings of every mob in `mobs` that has one (never a grey mob's:
-- it does not come for walking past), less `skipGuid`'s own.
local function ringsOf(mobs, skipGuid)
    local out = {}
    if type(mobs) ~= "table" then return out end
    for i = 1, #mobs do
        local m = mobs[i]
        if type(m) == "table" and num(m.x) and num(m.y) and num(m.r) and m.grey ~= true
           and not (skipGuid ~= nil and m.guid == skipGuid) then
            out[#out + 1] = { x = m.x, y = m.y, r = m.r }
        end
    end
    return out
end
PC._ringsOf = ringsOf

-- Where to fight: clear ground within FIGHT_REACH_YD of us -- outside every
-- ring by RING_PAD_YD, and at least FIGHT_MIN_YD from where we stand, or the
-- mob has not been drawn out of anything. Back along the way we came first
-- (`trail`, oldest first). AA.Aggro.ClearSpot chooses: the same function the
-- ghost, the rest walk-out and the retreat use. nil = nowhere, or no data:
-- fight where we stand.
--
-- AND THE WALK THERE ENTERS NO OTHER RING (PC.PathRings, 2026-10-20): a spot
-- whose straight line from us crosses a mob we are not standing beside is not
-- clear ground, it is the next pull. The caller's own `accept` still runs
-- after this test.
function PC.FightSpot(px, py, pz, mobs, trail, accept)
    if type(mobs) ~= "table" or not (num(px) and num(py)) then return nil end
    local Aggro = AA.Aggro
    if not (Aggro and Aggro.ClearSpot) then return nil end
    local rings = {}
    for i = 1, #mobs do
        local m = mobs[i]
        -- (Not a grey mob's: it will not come for standing near it.)
        if type(m) == "table" and num(m.x) and num(m.y) and num(m.r) and m.grey ~= true then
            rings[#rings + 1] = { x = m.x, y = m.y, r = m.r + PC.RING_PAD_YD }
        end
    end
    local bare = ringsOf(mobs, nil)
    local function pathOk(x, y)
        if PC.PathRings(px, py, x, y, bare) ~= 0 then return false end
        if accept then return accept(x, y) end
        return true
    end
    return Aggro.ClearSpot({
        cx = px, cy = py, z = pz, reach = PC.FIGHT_REACH_YD, minOut = PC.FIGHT_MIN_YD,
        rings = rings, trail = trail, accept = pathOk,
    })
end

-- === 3b. THE DRAG ========================================================
--
-- Owner, 2026-10-09: "can we also look at Kiting mobs too please? turn away
-- from the mob, dont select them to attack, move away (kite) then re-target
-- and attack when in a safe place".
--
-- That is the walk back of a pull, done properly: once the mob is tagged the
-- quest engine DROPS THE TARGET (nothing auto-attacks or casts; hold-fire, at
-- the foot of this file, stays up as the second guard), runs forward to the
-- fight spot, and takes the mob up again when it gets there. These are the
-- rules for when that run ends and whether the mob is taken up again; the
-- engine (QuestEngine:_pullBackTick) does the reads and the moving.
--
-- THE MOB BEING CLOSE DOES NOT END IT (2026-10-10). It did: "the mob, or any
-- engaged unit, within 5 yd -> stop and fight". Live, a level 18 warrior in
-- the Greymist camp:
--
--   00:37:28 pull: walking Greymist Netter back 18yd to clear ground ...
--   00:37:28 pull: drag over (it reached us) -- re-targeted, fighting
--
-- the same second -- a melee mob we have just tagged IS within 5 yd -- and
-- the fight was had inside the camp, where a second Netter joined. Owner:
-- "bot tried to pull and move back to ensure not pulling more mobs..". So we
-- run to the fight spot WITH IT IN TOW; it hits our back for a few seconds,
-- which is the accepted cost of not fighting in the camp. An add already on us
-- is more reason to go, not less (more attackers than combat.max_pull is the
-- retreat's to judge -- aa/systems/fleeing.lua -- and it outranks the drag).
-- What ends it early instead: we CANNOT MOVE (the Netter's net roots for
-- five seconds; a wall; a snare to nothing), or the beating is too much.
PC.DRAG = {
    SECS        = 8,    -- the run is over after this long, wherever we are
    ARRIVE_YD   = 3,    -- this close to the fight spot is "there"
    MELEE_YD    = 5,    -- a chasing mob trails this far behind: the floor "not following" is measured from
    FOLLOW_SECS = 2,    -- after this long...
    FOLLOW_YD   = 3,    -- ...a mob this much FURTHER away than when it was tagged is not following
    RECLEAR     = 1,    -- s between drops of a target the client handed back
    STUCK_YD    = 1,    -- less progress than this...
    STUCK_SECS  = 1,    -- ...in this long, with something on us: we cannot move -- fight here
    HURT_PCT    = 25,   -- this many points of max health lost on the way: stop and fight
}

-- ctx = { elapsed, toSpot, mobD, mobD0, mobDead, onUs, still, rooted, hp, hp0 }:
--   elapsed  s since the drag began          toSpot  yd to the fight spot
--   mobD     the dragged mob's distance now  mobD0   ...when it was tagged
--   mobDead  it reads dead                   onUs    something is still fighting us
--   still    s since we last covered STUCK_YD (PC.DragProgress)
--   rooted   the client says we cannot move (only a plain true counts)
--   hp       health percent now              hp0     ...when the drag began
-- Answers nil to keep dragging, or why it is over: "arrived"; "stuck" (rooted
-- or blocked, with something on us); "hurt" (HURT_PCT lost since it began);
-- "notFollowing" (a caster stands and casts: nothing is being drawn out);
-- "over" (SECS); "dead"; "lost" (nothing is on us any more).
--
-- A NIL IS A QUESTION: an unreadable distance, position or health is never
-- "we are there", "it is not following", "we cannot move" or "we are hurt".
-- The SECS bound ends the drag whatever reads -- and no context at all is
-- "lost", never an endless drag.
function PC.DragStep(ctx)
    if type(ctx) ~= "table" then return "lost" end
    local D = PC.DRAG
    local elapsed = num(ctx.elapsed) and ctx.elapsed or math.huge
    if num(ctx.toSpot) and ctx.toSpot <= D.ARRIVE_YD then return "arrived" end
    if ctx.onUs == true then
        if ctx.rooted == true then return "stuck" end
        if num(ctx.still) and ctx.still >= D.STUCK_SECS then return "stuck" end
    end
    if num(ctx.hp) and num(ctx.hp0) and (ctx.hp0 - ctx.hp) > D.HURT_PCT then return "hurt" end
    -- A melee mob tagged at 1 yd trails a few yards behind a running
    -- character: "further away than when it was tagged" is measured from
    -- melee reach at least, or every such drag would end as "a caster".
    if elapsed >= D.FOLLOW_SECS and num(ctx.mobD) and num(ctx.mobD0)
        and ctx.mobD > math.max(ctx.mobD0, D.MELEE_YD) + D.FOLLOW_YD then
        return "notFollowing"
    end
    if elapsed > D.SECS then return "over" end
    if ctx.mobDead == true then return "dead" end
    if ctx.onUs ~= true then return "lost" end
    return nil
end

-- How long since the character last got anywhere: `st` is the caller's table
-- for ONE drag ({ x, y, at }), an anchor that moves once STUCK_YD has been
-- covered from it. Position, not a debuff read -- so a root, a snare to
-- nothing, a wall and a route that never came all read the same. nil when the
-- position does not read (a question: never "stuck").
function PC.DragProgress(st, x, y, now)
    if type(st) ~= "table" or not (num(x) and num(y) and num(now)) then return nil end
    if not (num(st.x) and num(st.y) and num(st.at)) then
        st.x, st.y, st.at = x, y, now
        return 0
    end
    local dx, dy = x - st.x, y - st.y
    if (dx * dx + dy * dy) >= PC.DRAG.STUCK_YD * PC.DRAG.STUCK_YD then
        st.x, st.y, st.at = x, y, now
        return 0
    end
    return now - st.at
end

-- THE DEFEND PATH (2026-10-10): a mob is already on us when the engine first
-- decides -- there is no edge to pull it from. Is the place we stand, where a
-- melee mob will be fought, in company: an idle mob within pack reach of it,
-- or one whose ring covers it? true -> drag it out; false -> fight here;
-- nil -> cannot tell (fight here, as before).
function PC.FightHasCompany(px, py, mobs)
    if not (num(px) and num(py)) then return nil end
    local size = PC.PullSize({ x = px, y = py }, mobs)
    if size == nil then return nil end
    return size > 1
end

-- At the end of a drag: is the remembered mob taken up again? m = { dead,
-- here, combat } -- it reads dead; its position still reads; its own combat
-- flag. Gone, dead or evaded (the flag reads FALSE: it dropped the fight) ->
-- false, and the engine releases everything and lets the defend path choose.
-- An unreadable flag on a living mob that is still there is not "evaded".
function PC.DragRetarget(m)
    if type(m) ~= "table" then return false end
    if m.dead == true then return false end
    if m.here ~= true then return false end
    if m.combat == false then return false end
    return true
end

-- === 3c. A CASTER THAT WILL NOT COME: BREAK ITS LINE OF SIGHT ============
--
-- Owner, 2026-10-14: "the pull away.. if the mob doesnt move, its a caster
-- most likely, we have to LOS their spells to make them move". A caster tagged
-- from a pack stands where it is and casts; the drag saw that ("notFollowing")
-- and used to give up and walk back to it -- into the pack it was pulled from.
-- A caster with no line of sight to its target has to walk to get one. So:
-- the nearest point within LOS.REACH_YD of us where it cannot see us, and the
-- engine walks there and waits for it to come round.
--
-- `blocked(ax, ay, az, bx, by, bz)` answers the line between two points: true
-- blocked, false clear, nil unknown (AA.Lidar:LosBlocked). Only a plain TRUE is
-- a hiding place -- an unknown sight line is a question, never cover.
PC.LOS = {
    REACH_YD = 14,      -- look this far from us
    RADII    = { 4, 7, 10, 14 },
    BEARINGS = 16,
    EYE_YD   = 1.8,     -- the caster's eye and our chest above the ground
    WAIT_SECS = 10,     -- at the spot, for it to come round
    CAME_YD  = 4,       -- this much nearer than when we hid: it is coming
    HURT_PCT = 15,      -- this much health lost while hiding: stop, fight
}

-- mx,my,mz the caster; px,py,pz us; mobs as PC:Mobs (the caster's own ring is
-- skipped by `guid`). Returns { x, y, z } or nil (nowhere, or nothing reads).
function PC.LosSpot(mx, my, mz, px, py, pz, mobs, blocked, guid)
    if not (num(mx) and num(my) and num(px) and num(py)) or type(blocked) ~= "function" then return nil end
    -- (num() here is "is a number", not a conversion.)
    if not num(pz) then pz = num(mz) and mz or 0 end
    if not num(mz) then mz = pz end
    local L = PC.LOS
    local rings = {}
    if type(mobs) == "table" then
        for i = 1, #mobs do
            local m = mobs[i]
            if type(m) == "table" and num(m.x) and num(m.y) and num(m.r) and m.grey ~= true
               and not (guid ~= nil and m.guid == guid) then
                rings[#rings + 1] = { x = m.x, y = m.y, r = m.r + PC.RING_PAD_YD }
            end
        end
    end
    local bareRings = ringsOf(mobs, guid)
    local dMob = math.sqrt((px - mx) ^ 2 + (py - my) ^ 2)
    local best, bestD
    for _, rad in ipairs(L.RADII) do
        for b = 0, L.BEARINGS - 1 do
            local a = b * (2 * math.pi / L.BEARINGS)
            local cx, cy = px + math.cos(a) * rad, py + math.sin(a) * rad
            local ok = true
            -- Never toward it: walking at a caster's pack is what this avoids.
            if math.sqrt((cx - mx) ^ 2 + (cy - my) ^ 2) < dMob - 2 then ok = false end
            for i = 1, #rings do
                local g = rings[i]
                if ok and (cx - g.x) ^ 2 + (cy - g.y) ^ 2 < g.r * g.r then ok = false end
            end
            -- ...nor THROUGH one on the way (PC.PathRings, 2026-10-20: the
            -- 08:10:06 step out of Fizzle Darkstorm's sight brought a Burning
            -- Blade Fanatic with it).
            if ok and PC.PathRings(px, py, cx, cy, bareRings) ~= 0 then ok = false end
            if ok then
                local okB, hid = pcall(blocked, mx, my, mz + L.EYE_YD, cx, cy, pz + L.EYE_YD)
                if okB and hid == true and (not bestD or rad < bestD) then
                    best, bestD = { x = cx, y = cy, z = pz }, rad
                end
            end
        end
        if best then return best end       -- the nearest ring of points wins
    end
    return best
end

-- === 7. PULL WITH RANGED =================================================
--
-- Owner, 2026-10-09: "can we add a 'pull with ranged' toggle in combat too
-- please? this would use ranged spells / attacks to pull mobs (specially when
-- we pick one mob out of a pack and pull back to kill it)".
--
-- And, the same day: "actually.. ranged pull for mele (such as warrior) should
-- be in the rotation settings!!!! not combat". So the switch is a box in the
-- melee bundle's own panel, default OFF, handed to this module by the bundle
-- (PC:RotationPullRanged, in the live layer below) -- there is no bot-wide key.
-- With it on, the quest engine (QuestEngine:_rangedPull) walks to the opener's
-- reach instead of to melee, stops, faces, targets and casts it ONCE; in a
-- pull-back that replaces the walk to the ring's edge and the drag follows.
--
-- THE OPENERS: A FIRST CUT, AND DATA. Per class, in order, the spells worth
-- opening with from range. Every name is in aa/data/classic_beta/
-- class_spells.lua for that class -- the game's own files; tools/
-- test_pull_control.lua checks each one. Edit the lists here and nowhere else.
--
--   * WHICH ROWS ARE LIVE TODAY: WARRIOR and ROGUE -- the two levelling
--     bundles that have the box. The others are the same first cut, kept as
--     data for a bundle that takes the box up later: the casters and the
--     hunter open from range through their own rotation already, a paladin and
--     a shaman through their own pull settings (pal_pull, sha_pull), and a
--     druid opens as a caster.
--   * An entry is a name, or { name, weapon = kind } for a shot that needs
--     that kind of weapon in the ranged slot (bow / gun / crossbow / thrown).
--   * NO GAP CLOSER belongs here. Charge is the warrior bundle's, under its
--     own war_charge_safe rule, and is never how a pull is opened from range.
--   * Paladin has little: Exorcism (undead and demons only -- on anything else
--     the client's range read answers nil and it is passed over), Holy Shock
--     (a talent) and Judgement (10 yd, and only with a Seal up).
--
-- The opener USED is the first that is KNOWN, USABLE and RANGED right now, as
-- the client says. A NIL IS A QUESTION: a read that does not answer is never
-- "usable" and never "in range" -- that spell is passed over, and with none
-- left the pull is made the way it was before this existed.
PC.OPENER_MIN_YD   = 8     -- a reach under this is melee, whatever the spell is called
PC.OPENER_INSET_YD = 3     -- stand this far inside the spell's reach
PC.OPENERS = {
    HUNTER  = { "Auto Shot", "Serpent Sting", "Arcane Shot" },
    MAGE    = { "Frostbolt", "Fireball" },
    WARLOCK = { "Shadow Bolt", "Immolate", "Corruption" },
    PRIEST  = { "Smite", "Shadow Word: Pain", "Mind Blast" },
    DRUID   = { "Wrath", "Moonfire" },
    SHAMAN  = { "Lightning Bolt", "Earth Shock" },
    PALADIN = { "Exorcism", "Holy Shock", "Judgement" },
    WARRIOR = { { "Shoot Bow", weapon = "bow" }, { "Shoot Gun", weapon = "gun" },
                { "Shoot Crossbow", weapon = "crossbow" }, { "Throw", weapon = "thrown" } },
    ROGUE   = { { "Shoot Bow", weapon = "bow" }, { "Shoot Gun", weapon = "gun" },
                { "Shoot Crossbow", weapon = "crossbow" }, { "Throw", weapon = "thrown" } },
}

-- The first opener of `class` the client will fire. read(name, entry) answers
-- for ONE spell: { id, known, usable, range, weapon } -- weapon being the kind
-- in the ranged slot. Only an explicit true counts for known and usable; the
-- range must read, and be a ranged one; a shot needs its own kind of weapon.
-- Returns { name, id, range, weapon } or nil (nothing ranged to pull with).
function PC.PickOpener(class, read)
    local list = type(class) == "string" and PC.OPENERS[class] or nil
    if type(list) ~= "table" or type(read) ~= "function" then return nil end
    for i = 1, #list do
        local e = list[i]
        local name, need = e, nil
        if type(e) == "table" then name, need = e[1], e.weapon end
        local ok, s = pcall(read, name, e)
        if ok and type(s) == "table" and s.known == true and s.usable == true
            and num(s.range) and s.range >= PC.OPENER_MIN_YD
            and (need == nil or s.weapon == need) then
            return { name = name, id = s.id, range = s.range, weapon = need }
        end
    end
    return nil
end

-- How far from the target to stand: the spell's reach less OPENER_INSET_YD.
function PC.OpenerStand(range)
    if not num(range) then return nil end
    return range - PC.OPENER_INSET_YD
end

-- IN A PULL-BACK: where to open from. A point within the opener's reach of the
-- target and outside every OTHER mob's ring (by RING_PAD_YD) -- the target's
-- own ring is no danger, it is the one we want; a grey mob has none. Where we
-- stand, when that already qualifies ({ here = true }); else the point on the
-- stand circle nearest our side (AA.Aggro.ClearSpot, the same chooser as the
-- fight spot). nil = no such point, or no data: the edge pull, as before.
function PC.OpenerSpot(target, px, py, pz, mobs, range)
    local stand = PC.OpenerStand(range)
    if not stand or stand <= 0 then return nil end
    if type(mobs) ~= "table" or type(target) ~= "table" then return nil end
    if not (num(target.x) and num(target.y) and num(px) and num(py)) then return nil end
    local Aggro = AA.Aggro
    if not (Aggro and Aggro.ClearSpot) then return nil end
    local rings = {}
    for i = 1, #mobs do
        local m = mobs[i]
        if type(m) == "table" and num(m.x) and num(m.y) and num(m.r) and m.grey ~= true
            and not (m.guid ~= nil and m.guid == target.guid) then
            rings[#rings + 1] = { x = m.x, y = m.y, r = m.r + PC.RING_PAD_YD }
        end
    end
    local dx, dy = px - target.x, py - target.y
    if (dx * dx + dy * dy) <= stand * stand then
        local clear = true
        for i = 1, #rings do
            local g = rings[i]
            if (px - g.x) ^ 2 + (py - g.y) ^ 2 < g.r * g.r then clear = false; break end
        end
        if clear then return { x = px, y = py, z = pz, here = true } end
    end
    return Aggro.ClearSpot({
        cx = target.x, cy = target.y, z = pz, reach = stand, radii = { stand },
        rings = rings, prefer = math.atan2(dy, dx),
    })
end

-- === 5. THE CLEAR STATE ==================================================
--
-- Every objective mob in range would bring more than max_pull. `st` is the
-- caller's table for ONE objective area; ctx = { smallest, maxPull, hp,
-- restUntil }. Answers:
--
--   "pull"     the smallest pull is within the limit (or unknown): go on
--   "wait"     it is not: hold for up to CLEAR_WAIT seconds for a patrol to
--              move or a respawn to shift the groups (st.say is true on the
--              first such answer -- the caller logs once)
--   "take"     the wait is over: take the smallest pull (st.tookSay is true
--              the first time). Nothing is given up, deferred or set aside --
--              resting to rest-until health is the caller's own pull gate.
function PC.ClearStep(st, now, ctx)
    local smallest, maxPull = ctx.smallest, tonumber(ctx.maxPull) or PC.DEFAULT_MAX
    if not num(smallest) or smallest <= maxPull then
        st.waitAt, st.say, st.took, st.tookSay = nil, false, nil, false
        return "pull"
    end
    if not st.waitAt then
        st.waitAt, st.say = now, true
        return "wait"
    end
    st.say = false
    if (now - st.waitAt) <= PC.CLEAR_WAIT then return "wait" end
    -- st.tookSay is true on the FIRST take of a wait only (the caller logs
    -- once); st.took is its latch, cleared wherever waitAt is.
    st.tookSay = not st.took
    st.took = true
    return "take"
end

-- === THE LIVE LAYER ======================================================

-- The mobs that are not in the fight: AA.Aggro:Mobs(range) -- the rings PLUS
-- the grey mobs, see the head of this file -- less AA.Threat:AttackerSet().
-- nil when they cannot be had. (An Aggro with no Mobs is an older one: its
-- Rings, as before.)
function PC:Mobs(range)
    local Aggro = AA.Aggro
    local read = Aggro and (Aggro.Mobs or Aggro.Rings)
    if not read then return nil end
    -- It answers an EMPTY list when it cannot look at all; its second return
    -- says whether this is a reading. false -> unknown, not "nobody".
    -- (nil -- an older Aggro, or a stub -- is taken as a reading.)
    local ok, rings, readable = pcall(read, Aggro, range or 60)
    if not ok or type(rings) ~= "table" or readable == false then return nil end
    local set
    pcall(function() set = AA.Threat and AA.Threat.AttackerSet and AA.Threat:AttackerSet() or nil end)
    if type(set) ~= "table" then return rings end
    local out = {}
    for i = 1, #rings do
        local g = rings[i]
        if not (g.guid ~= nil and set[g.guid]) then out[#out + 1] = g end
    end
    return out
end

function PC:MaxPull()
    local v
    pcall(function() v = tonumber(AA.Config:Get("combat.max_pull", PC.DEFAULT_MAX)) end)
    -- The Grinding profile's override (Forever, grinder running, set): else v as read.
    pcall(function() if AA.GrindOverrides then v = AA.GrindOverrides:Get("combat.max_pull", v) end end)
    if not v or v < 1 then return PC.DEFAULT_MAX end
    return math.floor(v)
end

-- For a rotation bundle: may a gap closer be used on the unit at (x, y)?
-- true / false / nil (cannot tell -- the bundle holds the ability).
function PC:GapCloserSafeAt(guid, x, y)
    if not (num(x) and num(y)) then return nil end
    return PC.GapCloserSafe({ guid = guid, x = x, y = y }, self:Mobs(60))
end

-- === THE RANGED OPENER, LIVE =============================================
--
-- What the client says, for PC.PickOpener. Every read is pcall'd and
-- laundered, and answers nil when it does not answer.
--
-- NOT MEASURED LIVE (2026-10-09, the bridge did not answer): whether Shoot Bow
-- / Shoot Gun / Shoot Crossbow / Throw read as known spells on this client,
-- what the ranged slot and its weapon subclass read, and whether
-- C_Spell.IsSpellUsable says no without ammunition. So ammunition is NOT read
-- here at all: the client's own "usable" must be an explicit true, and that
-- is the only word on it. If any of those reads comes back nil the answer is
-- "nothing ranged", and the pull is made as before.
local WEAPON_KIND = { [2] = "bow", [3] = "gun", [16] = "thrown", [18] = "crossbow", [19] = "wand" }
local OPENER_CACHE_SECS = 2

local function unum(v)
    local f = AA.UnwrapNum
    if f then return f(v) end
    return tonumber(v)
end

-- true / false / nil. A number is the old API's 1 / 0.
local function triBody(fn, ...)
    local v = fn(...)
    if AA.Unwrap then v = AA.Unwrap(v) end
    if v == nil then return nil end
    if v == 0 then return false end
    return v and true or false
end
local function tri(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, out = pcall(triBody, fn, ...)
    if not ok then return nil end
    return out
end

local function playerClass()
    local token
    pcall(function()
        local _, t = UnitClass("player")
        token = AA.Unwrap and AA.Unwrap(t) or t
    end)
    return type(token) == "string" and token:upper() or nil
end

-- THE SWITCH IS THE ROTATION'S. Owner, 2026-10-09: "ranged pull for mele (such
-- as warrior) should be in the rotation settings!!!! not combat". So there is
-- no bot-wide key: a melee bundle declares the box in its own panel
-- (war_pull_ranged, rgc_pull_ranged) and its actor.lua hands THIS module a
-- reader for it -- the road war_charge_safe takes to PullControl
-- (GapCloserSafeAt), in the other direction. A reader and not a value, because
-- the no-pull supervisor stops a bundle's actor ticking between fights, which
-- is exactly when the quest engine asks.
--
-- No bundle has spoken, the reader belongs to another class's bundle, it
-- throws, or it answers anything but a plain true -> OFF.
function PC:RotationPullRanged(class, fn)
    if type(fn) ~= "function" then
        self._pullRanged = nil
        return
    end
    local r = self._pullRanged
    if r and r.fn == fn and r.class == class then return end     -- every tick: nothing new
    self._pullRanged = { class = class, fn = fn }
end

function PC:PullRangedOn()
    local r = self._pullRanged
    if not r then return false end
    if r.class ~= nil and r.class ~= playerClass() then return false end
    local ok, v = pcall(r.fn)
    return (ok and v == true) and true or false
end

-- === THE CHARGE OPENER, THE SAME ROAD (2026-11-22) =======================
--
-- Owner, 2026-11-22: "warriors should CHARGE their targes to generate rage".
-- The quest engine stops a warrior's approach inside Charge's reach so the
-- rotation can open with it (QuestEngine:_chargeStand) -- but only when the
-- BUNDLE says Charge is its opener and is ready, because the switches
-- (war_charge, the one-opener rule, war_charge_safe, war_charge_min_range) and
-- the rank-aware spell reads all live there. A reader, for the same reason as
-- RotationPullRanged's: the actor may not be ticking between fights.
--
-- ChargeOpener() -> { on, guard, minRange, ready } or nil. nil -- no bundle has
-- spoken, another class's reader, a throw, a non-table -- means "walk in as
-- before": a stop nobody asked for would stand the character off its target.
function PC:RotationCharge(class, fn)
    if type(fn) ~= "function" then
        self._charge = nil
        return
    end
    local r = self._charge
    if r and r.fn == fn and r.class == class then return end
    self._charge = { class = class, fn = fn }
end

function PC:ChargeOpener()
    local r = self._charge
    if not r then return nil end
    if r.class ~= nil and r.class ~= playerClass() then return nil end
    local ok, v = pcall(r.fn)
    if not ok or type(v) ~= "table" then return nil end
    return v
end

-- The kind of weapon in the ranged slot: "bow" / "gun" / "crossbow" /
-- "thrown" / "wand", or nil (empty, or it would not read).
function PC:RangedWeapon()
    local kind
    pcall(function()
        local id = unum(GetInventoryItemID("player", INVSLOT_RANGED or 18))
        if type(id) ~= "number" then return end
        local _, _, _, _, _, classId, subId = C_Item.GetItemInfoInstant(id)
        if unum(classId) == 2 then kind = WEAPON_KIND[unum(subId)] end
    end)
    return kind
end

-- One spell, as the client reads it now: { id, known, usable, range, weapon }.
-- The id is AA.ClassicSpells' -- the best rank the SPELLBOOK confirms.
function PC:OpenerState(name, weapon)
    local s = { weapon = weapon }
    pcall(function()
        local CS = AA.ClassicSpells
        if not (CS and CS.Id and CS.Known) then return end
        local id = CS:Id(name)
        if type(id) ~= "number" then s.known = false; return end
        s.id = id
        s.known = CS:Known(id) == true
        local CSp = C_Spell
        if type(CSp) ~= "table" then return end
        s.usable = tri(CSp.IsSpellUsable, id)
        pcall(function()
            local info = CSp.GetSpellInfo(id)
            if type(info) == "table" then s.range = unum(info.maxRange) end
        end)
    end)
    return s
end

-- The opener this character would pull with right now, or nil. Kept for
-- OPENER_CACHE_SECS: the engine asks on every tick of an approach.
function PC:Opener()
    local now = (GetTime and GetTime()) or 0
    if self._openerAt and (now - self._openerAt) < OPENER_CACHE_SECS and self._opener ~= nil then
        return self._opener or nil
    end
    local weapon = self:RangedWeapon()
    local op = PC.PickOpener(playerClass(), function(name) return self:OpenerState(name, weapon) end)
    self._opener, self._openerAt = op or false, now
    return op
end

-- Is the CURRENT TARGET in the opener's range, by the client's own measure?
-- true / false / nil -- and nil is not "in range".
function PC:OpenerInRange(op)
    if type(op) ~= "table" or type(op.id) ~= "number" then return nil end
    local CSp = C_Spell
    if type(CSp) ~= "table" then return nil end
    return tri(CSp.IsSpellInRange, op.id, "target")
end

-- CAST IT, ONCE, AT THE TARGET -- through the Classic framework's own cast
-- path (Spell:Cast: spellbook rank, facing, never over a cast in flight, the
-- unlocker's protected cast). The engine has hold-fire up so the ROTATION
-- casts nothing and no gap closer fires while the pull is being opened; that
-- same flag refuses every cast at an enemy, so it is lifted for exactly this
-- one call and put back. True when the cast was issued (or the auto-repeat is
-- already going -- casting Auto Shot / Shoot again would CANCEL it).
function PC:CastOpener(op)
    local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
    if not (C and C.Spell and C.target and type(op) == "table" and type(op.name) == "string") then
        return false
    end
    local sp = self._openerSpell
    if not sp or sp.name ~= op.name then
        local ok, made = pcall(C.Spell, op.name)
        if not (ok and type(made) == "table") then return false end
        sp = made
        self._openerSpell = sp
    end
    local repeating
    pcall(function() repeating = sp.AutoRepeating and sp:AutoRepeating() end)
    if repeating == true then return true end
    local held = self._holdUntil
    self._holdUntil = nil
    local ok, cast = pcall(sp.Cast, sp, C.target)
    self._holdUntil = held
    return (ok and cast) and true or false
end

-- === NOBODY ATTACKS WHILE WE WALK A PULL BACK ============================
--
-- The quest engine sets this for the few seconds it walks an aggroed mob back
-- to a clear fight spot (QuestEngine:_pullBackTick). The Classic framework's
-- Classic.Fleeing() and AA.Facing read it next to AA.Fleeing:IsFleeing(), so
-- the same guards apply -- no cast at an enemy, no swing, no turn -- WITHOUT
-- the retreat's own state being touched: a pull-back is not a retreat and ends
-- in a fight. (Since 2026-10-09 the engine drops the target for the walk as
-- well -- see THE DRAG above -- and this is the second guard: the client hands
-- an attacker straight back as the target when we are hit.) It EXPIRES by itself (`secs`), so
-- an engine that stops ticking cannot leave the rotation switched off.
function PC:HoldFire(secs)
    local now = (GetTime and GetTime()) or 0
    self._holdUntil = now + (tonumber(secs) or 1)
end
function PC:ReleaseFire() self._holdUntil, self._dragUntil = nil, nil end
function PC:IsHoldingFire()
    local u = self._holdUntil
    if not u then return false end
    local now = (GetTime and GetTime()) or 0
    if now >= u then
        self._holdUntil = nil
        return false
    end
    return true
end

-- === A DRAG IS IN PROGRESS ===============================================
--
-- For whatever hands the character a target when it holds none: AA.Defend
-- (10 Hz) and AA.PvETargeting. Live, 2026-10-10, twice in two seconds of one
-- drag: "[Defend] attacked (in_combat) and holding no target -- targeting
-- Greymist Seer at 100% HP" -- the target the engine had just dropped, handed
-- straight back. They ask this and stand down.
--
-- Hold-fire alone is not it: a ranged pull being opened holds fire WITH a
-- target, deliberately. A drag raises both; ReleaseFire ends both, so every
-- place that ends a drag already ends this; and it expires by itself like
-- hold-fire, for an engine that stopped ticking. DragId is a new number for
-- each drag -- a helper says it is standing down once per drag, not per tick.
function PC:BeginDrag(secs)
    local now = (GetTime and GetTime()) or 0
    self._dragUntil = now + (tonumber(secs) or 1)
    self._dragId = (self._dragId or 0) + 1
    self:HoldFire(secs)
end
function PC:DragId() return self._dragId or 0 end
function PC:IsDragging()
    local u = self._dragUntil
    if not u then return false end
    local now = (GetTime and GetTime()) or 0
    if now >= u then
        self._dragUntil = nil
        return false
    end
    return true
end

-- === A ROTATION MAY ASK FOR A MELEE SPOT, FOR A MOMENT ====================
--
-- Owner, 2026-10-15, of the rogue: "we gouge to stun the target, move behind
-- then backstab." The rotation knows WHEN it wants to stand somewhere else in
-- melee (the target is Gouged, the back is free); the quest engine owns WHERE
-- the character stands in a fight -- _doDefend and _engage turn us onto the
-- target and stop every movement (faceStop) on every tick it is in reach. A
-- rotation that walked the character itself would be stopped again 0.4 s later.
--
-- So the rotation ASKS, here, and the engine yields: "a rotation may ask for a
-- melee spot for N seconds". RequestMeleeSpot(who, x, y, z, secs, faceX, faceY)
--   * only a spot within SPOT_MAX_YD of where we stand, and only one this
--     module can call walkable (SpotWalkable: Lidar's straight-chase test from
--     us to it, and floor under it) -- checked again when the spot moves more
--     than SPOT_RECHECK_YD. Anything it cannot tell is a refusal;
--   * a request lives at most SPOT_MAX_SECS (the asker re-asks every tick it
--     still wants it), and it EXPIRES BY ITSELF, like hold-fire, so a rotation
--     that stops ticking cannot leave the character parked;
--   * it walks there with Steering:Chase, looking at (faceX, faceY) -- the
--     target -- so the melee swing is still pointed the right way on arrival.
--   * the chase carries the request's end time, so Steering ends it ITSELF on
--     its own tick when nobody re-asks (Steering:Chase untilAt);
--   * never while fleeing, dragging or held off fighting (SpotForbidden):
--     refused, and a live one ended.
-- The quest engine asks MeleeSpot() before its face-and-stop in a fight and,
-- while one is live, DriveMeleeSpot() instead. ReleaseMeleeSpot(who) ends it.
--
-- RETAIL AND EVERY OTHER CLASS: nothing asks, so MeleeSpot() is nil and the
-- engine does exactly what it did. Today's only asker is the classic rogue
-- bundle (rgc_gouge_behind).
PC.SPOT_MAX_SECS    = 3      -- one request lives at most this long
PC.SPOT_MAX_YD      = 8      -- and is never further than this from us
PC.SPOT_STOP_YD     = 0.6    -- the chase's stop radius at the spot
PC.SPOT_RECHECK_YD  = 0.75   -- re-test walkability when the spot moves this far
PC.SPOT_FLOOR_UP    = 2.0    -- the floor ray: from this far above the spot...
PC.SPOT_FLOOR_DOWN  = 3.0    -- ...to this far below it
PC.SPOT_TRACE_FLAGS = 0x111  -- the one flag set measured safe live (Lidar's)

local function livePlayerPos()
    local x, y, z
    pcall(function() x, y, z = Host.ObjectPosition("player") end)
    x, y, z = unum(x), unum(y), unum(z)
    if not (x and y and z) then return nil end
    return x, y, z
end

-- Pure, for the tests: can we walk from (px, py, pz) to (x, y, z) and stand
-- there? `lidar` is AA.Lidar, `traceLine` the native. ONLY A PLAIN YES IS YES:
-- no Lidar, no TraceLine, a straight line it will not call clear, or no floor
-- found under the spot -> false.
function PC.SpotWalkable(px, py, pz, x, y, z, lidar, traceLine)
    if not (num(px) and num(py) and num(pz) and num(x) and num(y) and num(z)) then return false end
    local dx, dy = x - px, y - py
    if (dx * dx + dy * dy) > PC.SPOT_MAX_YD * PC.SPOT_MAX_YD then return false end
    if type(lidar) ~= "table" or type(lidar.ChaseClear) ~= "function" then return false end
    if type(traceLine) ~= "function" then return false end
    local okC, clear = pcall(lidar.ChaseClear, lidar, px, py, pz, x, y, z, PC.SPOT_MAX_YD)
    if not (okC and clear == true) then return false end
    -- Floor under the spot: a ray straight down, as Steering's groundBehind
    -- reads one. NilName answers the hit position, the Daemonic shim a boolean.
    local okT, a = pcall(traceLine, x, y, z + PC.SPOT_FLOOR_UP, x, y, z - PC.SPOT_FLOOR_DOWN,
        PC.SPOT_TRACE_FLAGS)
    if not okT then return false end
    if type(a) == "boolean" then return a end
    return type(a) == "number"
end

-- Could the character stand at (x, y, z) from where it is now? For an asker
-- deciding whether to start something that will need the spot.
function PC:CanStandAt(x, y, z)
    local px, py, pz = livePlayerPos()
    if not px then return false end
    return PC.SpotWalkable(px, py, pz, unum(x), unum(y), unum(z), AA.Lidar, Host.TraceLine)
end

local function endSpot(self)
    local s = self._spot
    self._spot = nil
    if not (s and s.driven) then return end
    if s.fx and AA.FaceMove and AA.FaceMove.Release then pcall(AA.FaceMove.Release, AA.FaceMove, "spot") end
    -- Stop OUR chase only: somebody else may have taken Steering since.
    local St = AA.Steering
    if not (St and St.StopChase) then return end
    pcall(function()
        local c = St._chase
        if c and c.x == s.cx and c.y == s.cy then St:StopChase() end
    end)
end

-- === A RETREAT, A DRAG OR A COMBAT HOLD ALWAYS WINS ====================
--
-- A melee spot is a step INTO a fight. While the character is running away
-- (AA.Fleeing), dragging a pull to clear ground (IsDragging) or held off
-- fighting altogether (AA.combatHold: the death skip), no spot is granted, and
-- one already live is ended -- its chase with it. A Fleeing that throws is not
-- "not fleeing" here: a step into a fight is refused on the doubt.
function PC:SpotForbidden()
    if AA.combatHold then return true end
    if self:IsDragging() then return true end
    local F = AA.Fleeing
    if F and F.IsFleeing then
        local ok, fleeing = pcall(F.IsFleeing, F)
        if not ok or fleeing then return true end
    end
    return false
end

-- true when the request was taken (the walk has started), false when refused.
function PC:RequestMeleeSpot(who, x, y, z, secs, faceX, faceY)
    if self:SpotForbidden() then
        endSpot(self)
        return false
    end
    x, y, z = unum(x), unum(y), unum(z)
    secs = tonumber(secs)
    if type(who) ~= "string" or not (x and y and z and secs and secs > 0) then return false end
    if secs > PC.SPOT_MAX_SECS then secs = PC.SPOT_MAX_SECS end
    local cur = self._spot
    if cur and cur.who ~= who then
        -- One asker at a time; the other one's request stands until it ends.
        if self:MeleeSpot() then return false end
        cur = nil
    end
    local px, py, pz = livePlayerPos()
    if not px then return false end
    local moved = true
    if cur then
        local dx, dy = x - cur.x, y - cur.y
        moved = (dx * dx + dy * dy) > PC.SPOT_RECHECK_YD * PC.SPOT_RECHECK_YD
    end
    if moved and not PC.SpotWalkable(px, py, pz, x, y, z, AA.Lidar, Host.TraceLine) then
        return false
    end
    local now = (GetTime and GetTime()) or 0
    local s = cur or { who = who }
    s.x, s.y, s.z, s.fx, s.fy, s.untilAt = x, y, z, unum(faceX), unum(faceY), now + secs
    self._spot = s
    self:DriveMeleeSpot()
    return true
end

-- The live request ({ who, x, y, z, fx, fy, untilAt }) or nil. An expired one
-- is ended here, chase and all.
function PC:MeleeSpot()
    local s = self._spot
    if not s then return nil end
    if self:SpotForbidden() then
        endSpot(self)
        return nil
    end
    local now = (GetTime and GetTime()) or 0
    if now >= (s.untilAt or 0) then
        endSpot(self)
        return nil
    end
    return s
end

-- Walk to the live spot (re-issued every call: anything that stopped Steering
-- in between is overruled). true when it is driving.
function PC:DriveMeleeSpot()
    local s = self:MeleeSpot()
    if not s then return false end
    local St = AA.Steering
    if not (St and St.Chase) then return false end
    local Nav = AA.Navigation
    if Nav and Nav.IsNavigating then
        pcall(function() if Nav:IsNavigating() then Nav:Stop() end end)
    end
    local ok = pcall(function() St:Chase(s.x, s.y, s.z, PC.SPOT_STOP_YD, s.fx, s.fy, s.untilAt) end)
    if not ok then return false end
    s.driven, s.cx, s.cy = true, s.x, s.y
    -- A spot with a face point (the rogue's Gouge-behind): walk it LOOKING at
    -- that point -- strafing or backing round the target, not turning away
    -- from it (aa/systems/face_move.lua; the lease ends with the request).
    if s.fx and s.fy and AA.FaceMove and AA.FaceMove.Watch then
        local now = (GetTime and GetTime()) or 0
        pcall(function()
            AA.FaceMove:Watch({ x = s.fx, y = s.fy }, "spot", (s.untilAt or now) - now, { name = s.who })
        end)
    end
    return true
end

-- End the request -- only `who`'s (nil: whoever's).
function PC:ReleaseMeleeSpot(who)
    local s = self._spot
    if not s then return end
    if who ~= nil and s.who ~= who then return end
    endSpot(self)
end

AA.PullControl = PC
return PC
