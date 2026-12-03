-- aa/systems/island_logic.lua -- AA.IslandLogic, the PURE half of the Island
-- Expeditions script.
--
-- docs/superpowers/specs/2026-10-25-island-expeditions-design.md. No client
-- reads, no config, no clock: every input is handed in, so
-- tools/test_island_logic.lua runs it offline. The runtime is
-- aa/systems/island_expeditions.lua.
--
-- A NIL IS A QUESTION. An unreadable score is "wait", never 0 (stuck) or
-- 12000 (leave); a rare with no readable position is skipped for this pick,
-- never steered at (0,0); an unknown combat state picks nothing up.
local Host, AA = ...

local L = {}
if type(AA) == "table" then AA.IslandLogic = L end

L.MAX = 12000
L.STUCK_SECONDS = 180
L.PROPOSAL_ID = 2251

-- Things worth a short detour (measured 2026-10-25 on Molten Cay, Crestfall
-- and Jorundall). Clams, sand piles, runes and buffs are left alone in v1.
L.PICKUP_IDS = {
    [289437] = "Azerite Crystal",
    [273297] = "Azerite Chunk",
    [291208] = "Broken Azerite Shard",
    [290911] = "Sack of Azerite",
    [270914] = "Reinforced Chest",   -- the "Azerite Ore" minimap marker
    [270912] = "Wooden Strongbox",
    [290913] = "Pouch of Azerite",
    [270913] = "Old Chest",
    [286985] = "Gusting Chest",
}

-- Opened after every run (owner, 2026-10-25: "open all of these when we leave
-- the expo"). The Sack of Plunder holds the dubloons.
L.REWARD_ITEMS = { 163611, 163612, 163613 }

local function num(v) return type(v) == "number" and v or nil end

local function dist2(a, b)
    local dx, dy = a.x - b.x, a.y - b.y
    return math.sqrt(dx * dx + dy * dy)
end

local function hasXY(p) return type(p) == "table" and num(p.x) ~= nil and num(p.y) ~= nil end

-- Azerite per source on MYTHIC (owner's table, 2026-10-25: Normal values, and
-- "Mythic/PvP increases these numbers by 100%").
L.PICKUP_VALUE = {
    [289437] = 270,   -- Azerite Crystal
    [273297] = 190,   -- Azerite Chunk
    [291208] = 140,   -- Broken Azerite Shard (55-85 x2)
    [290911] = 300,   -- Sack of Azerite
    [270914] = 300,   -- Reinforced Chest
    [270913] = 140,   -- Old Chest
    [286985] = 140,   -- Gusting Chest (unlisted: shard/old-chest band)
    [270912] = 90,    -- Wooden Strongbox
    [290913] = 90,    -- Pouch of Azerite
}
-- What each pickup id is, for the Islands tab's Collect toggles (owner,
-- 2026-10-28: "toggles for azerite energy, chests, sacks, fissures").
L.PICKUP_KIND = {
    [289437] = "crystals", [273297] = "crystals", [291208] = "crystals",
    [290911] = "sacks",    [290913] = "sacks",
    [270914] = "chests",   [270913] = "chests",   [286985] = "chests", [270912] = "chests",
}

-- Is this kind of target switched on? islands.collect_<kind>, default on; an
-- unreadable setting is "on" so a broken read never stops the farm.
function L.Wants(kind)
    if not kind then return true end
    local v
    pcall(function() v = AA.Config:Get("islands.collect_" .. kind, true) end)
    return v ~= false
end

-- extractor: Azerite over time, so just below fissures and chests and under
-- any kill -- taken when close or passing, not ridden across the map for
-- (owner, 2026-10-28). Was 700, the top of the table.
L.VALUE = { rare = 650, fissure = 450, energy = 150, extractor = 250, marker = 150,
            elite = 180, mob = 20 }
L.TRAVEL_COST_YD = 60   -- value / (distance + this): a few seconds of riding

function L.PackValue(members)
    local v = 0
    for _, m in ipairs(members or {}) do v = v + (m.elite and L.VALUE.elite or L.VALUE.mob) end
    return v
end

-- The candidate with the most Azerite per yard of travel. `need`, when given,
-- is what is still missing to win: no target is worth more than that, so near
-- the end the nearest one that finishes the run wins (owner, 2026-11-02: at
-- 11960/12000 it rode 349 yd for a 300 pickup).
function L.PickTarget(player, cands, need)
    if not hasXY(player) or type(cands) ~= "table" then return nil end
    need = num(need)
    if need and need <= 0 then need = nil end
    local best, bestS
    for _, c in ipairs(cands) do
        if hasXY(c) and num(c.value) then
            local v = need and math.min(c.value, need) or c.value
            local sc = v / (dist2(player, c) + L.TRAVEL_COST_YD)
            if not bestS or sc > bestS then best, bestS = c, sc end
        end
    end
    return best
end

function L.ShouldAccept(proposalId)
    return proposalId == L.PROPOSAL_ID
end

-- s = { inIsland, inBoralus, score, enemy, max, timerLeft, lastRiseAt, now }
-- -> phase, reason
function L.Phase(s)
    s = s or {}
    if not s.inIsland then
        if s.inBoralus then return "travel" end
        return "outside"
    end
    local score, max = num(s.score), num(s.max)
    if not score or not max or max <= 0 then return "wait", "score unreadable" end
    local enemy = num(s.enemy)
    if enemy and enemy >= max then return "leave", "lost" end
    if score >= max then return "leave", "won" end
    local left = num(s.timerLeft)
    if left and left > 0 then return "countdown" end
    local rise, now = num(s.lastRiseAt), num(s.now)
    if rise and now and now - rise >= L.STUCK_SECONDS then return "leave", "stuck" end
    return "farm"
end

-- Nearest rare by 2D distance; entries without a position are dropped.
function L.PickRare(player, rares)
    if not hasXY(player) or type(rares) ~= "table" then return nil end
    local best, bestD
    for _, r in ipairs(rares) do
        if hasXY(r) then
            local d = dist2(player, r)
            if not bestD or d < bestD then best, bestD = r, d end
        end
    end
    return best
end

-- Packs whose centre lies within `corridor` yd of the segment player->target
-- and between the two, ordered along the segment; the target last.
function L.PlanLeg(player, target, packs, corridor)
    corridor = num(corridor) or 60
    local out = {}
    if not hasXY(target) then return out end
    if hasXY(player) and type(packs) == "table" then
        local sx, sy = target.x - player.x, target.y - player.y
        local len2 = sx * sx + sy * sy
        if len2 > 0 then
            local len = math.sqrt(len2)
            local cand = {}
            for _, p in ipairs(packs) do
                if hasXY(p) then
                    local px, py = p.x - player.x, p.y - player.y
                    local t = (px * sx + py * sy) / len2
                    local off = math.abs(px * sy - py * sx) / len
                    if t > 0 and t < 1 and off <= corridor then
                        cand[#cand + 1] = { p = p, t = t }
                    end
                end
            end
            table.sort(cand, function(a, b) return a.t < b.t end)
            -- A 60 yd corridor is 120 yd wide, so every pack in it bent the ride
            -- into a curve of touch points whatever it was worth (tester: "to
            -- much banana walk"). A pack stays a stop only if it pays for the
            -- yards it adds at the rate the target pays, the plan's own score.
            local rate = (num(target.value) or 0) / (len + L.TRAVEL_COST_YD)
            local prev = player
            for _, c in ipairs(cand) do
                local added = dist2(prev, c.p) + dist2(c.p, target) - dist2(prev, target)
                local worth = c.p.energy and L.VALUE.energy or L.PackValue(c.p.members)
                if added <= 0 or worth / added >= rate then
                    out[#out + 1] = c.p
                    prev = c.p
                end
            end
        end
    end
    out[#out + 1] = target
    return out
end

-- Greedy clustering: each point joins the first pack whose centre is within
-- `radius`, the centre is the running mean.
function L.ClusterEnemies(enemies, radius)
    radius = num(radius) or 25
    local packs = {}
    for _, e in ipairs(enemies or {}) do
        if hasXY(e) then
            local home
            for _, p in ipairs(packs) do
                if dist2(p, e) <= radius then home = p break end
            end
            if home then
                local n = home.count + 1
                home.x = home.x + (e.x - home.x) / n
                home.y = home.y + (e.y - home.y) / n
                home.z = home.z + ((num(e.z) or home.z) - home.z) / n
                home.count = n
                home.members[#home.members + 1] = e
            else
                packs[#packs + 1] = { x = e.x, y = e.y, z = num(e.z) or 0, count = 1, members = { e } }
            end
        end
    end
    return packs
end

-- Greedy nearest-first tour of points from `start`. Mobs far below our level
-- only aggro when we stand on them (owner, 2026-10-25: "we have to stand
-- EXACTLY where they are, exact same XYZ if possible"), so a pack is toured
-- member by member.
function L.TouchOrder(start, points)
    local left, out = {}, {}
    for _, p in ipairs(points or {}) do if hasXY(p) then left[#left + 1] = p end end
    local cur = hasXY(start) and start or left[1]
    while #left > 0 do
        local bi, bd
        for i, p in ipairs(left) do
            local d = dist2(cur, p)
            if not bd or d < bd then bi, bd = i, d end
        end
        cur = table.remove(left, bi)
        out[#out + 1] = cur
    end
    return out
end

-- The cheapest pickups (a Wooden Strongbox or a Pouch, 90) are only worth the
-- after-fight sweep when they are this close; further off, the planner weighs
-- them against everything else (owner, 2026-11-02: "need to lower this
-- considerably" -- the sweep was 1m08s of a 10m05s run).
L.CHEAP_PICKUP_VALUE = 90
L.CHEAP_PICKUP_YD = 12

-- Nearest known pickup within maxDetour; nothing while in combat or when the
-- combat state is unknown. A cheap pickup (value known and at most
-- CHEAP_PICKUP_VALUE) counts only within cheapYd, when given.
function L.PickPickup(player, objects, maxDetour, combat, cheapYd)
    if combat ~= false then return nil end
    if not hasXY(player) or type(objects) ~= "table" then return nil end
    maxDetour = num(maxDetour) or 30
    cheapYd = num(cheapYd)
    local best, bestD
    for _, o in ipairs(objects) do
        if hasXY(o) and (L.PICKUP_IDS[o.id] or o.marker == true) then
            local d = dist2(player, o)
            local v = L.PICKUP_VALUE[o.id]
            local tooFar = cheapYd and v and v <= L.CHEAP_PICKUP_VALUE and d > cheapYd
            if d <= maxDetour and not tooFar and (not bestD or d < bestD) then best, bestD = o, d end
        end
    end
    return best
end

-- Seconds spent inside one AREA_R_YD area with nothing to show for it. The 5 yd
-- stuck clock restarts on every small move, so a character sliding along a shore
-- it cannot climb never trips it (measured 2026-10-31, Snowblossom (2237, -91):
-- 2m22s of 45 routes, each hop just far enough). `area` is the caller's memory;
-- `reset` is a fight, a loot or Azerite gained.
L.AREA_R_YD = 30
function L.AreaClock(area, x, y, t, reset)
    if reset or not area.at or dist2({ x = x, y = y }, area) > L.AREA_R_YD then
        area.at, area.x, area.y = t, x, y
    end
    return t - area.at
end

-- Nothing left to do: lift the benches, but each key only once a run. Wiping
-- them all sent us straight back to whatever had just failed, and a rare is
-- island-wide, so it is always there to go back to. `forgiven` is the caller's
-- memory. Returns how many were lifted.
function L.ForgetSkips(skip, forgiven, t)
    local n = 0
    for k, at in pairs(skip) do
        if at <= t then
            skip[k] = nil
        elseif not forgiven[k] then
            forgiven[k] = true
            skip[k] = nil
            n = n + 1
        end
    end
    return n
end

function L.Stats(runs, startedAt, now, dubloonsStart, dubloonsNow)
    runs = num(runs) or 0
    local elapsed = (num(now) and num(startedAt)) and (now - startedAt) or 0
    local gained = 0
    if num(dubloonsStart) and num(dubloonsNow) and dubloonsNow > dubloonsStart then
        gained = dubloonsNow - dubloonsStart
    end
    return {
        runs = runs,
        avgRun = runs > 0 and elapsed / runs or 0,
        gained = gained,
        perHour = elapsed >= 60 and gained * 3600 / elapsed or 0,
    }
end

return L
