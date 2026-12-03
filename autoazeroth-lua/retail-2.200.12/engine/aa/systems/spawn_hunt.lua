-- aa/systems/spawn_hunt.lua  (classic_beta; harmless elsewhere: no claims, no list)
--
-- SPAWN-FIRST HUNTING. A kill / collect task names its mobs; the object manager
-- only knows what the client streamed near the player, so when none of them is
-- in view the bot used to walk the guide's hunt points one by one (Durotar
-- shore, "A Solvent Spirit": 46 points, some in the sea). This module turns the
-- task's own mob NAMES into SEARCH POINTS from the spawn claims (game-file
-- derived, aa/data/classic_beta/npc_spawn_claims_c*.lua), nearest first,
-- clustered, on the player's continent. The OM stays first: _huntActiveTargets
-- runs before any point is walked.
--
-- THE TASK'S TARGET LIST is Polestar's own: the tooltip of its Target button
-- (Polestar.QoL.Buttons.TargetNames, at most 5 names, one from each open goal
-- of the CURRENT step and the "along the way" list). It changes as progress
-- changes, so it is read live (cached <= CACHE_SECS) and every memory here is
-- keyed by the list's signature: a new list forgets the old strikes.
--
--   SH.TaskNames()                 live list copy | nil (no Polestar / empty)
--   SH.Sig(names)                  stable signature of a name list
--   SH.Cluster(flat, cell)         pure: flat {x,y,..} -> {{x,y,n}} by grid cell
--   SH.Points(names, px, py, map, opts) -> points {x,y,n,names={..},kind="spawn"}
--   SH.MarkVisited / IsVisited     points given up on (unreachable), per sig
--   SH.Strike / Strikes            per-mob unreachable strikes, per sig
local Host, AA = ...

local SH = { name = "SpawnHunt" }

SH.ONE_AT_A_TIME = true   -- TaskNames answers the arrow's goal alone (see there)
SH.CACHE_SECS = 0.5
SH.CELL_YD = 40
SH.MAX_POINTS = 24
SH.TTL = 600           -- a visited / struck memory lasts this long (session-bound)
SH.STRIKE_LIMIT = 3    -- strikes after which a mob name is sorted last / not walked to

local function now()
    if type(GetTime) == "function" then
        local ok, v = pcall(GetTime)
        if ok and type(v) == "number" then return v end
    end
    return os.clock()
end
SH._now = now

-- Polestar's Target button list, live. nil = not readable / empty.
function SH.TaskNames()
    -- A CLASS QUEST'S DETOUR (QuestEngine._classPriorityStep) works the quest's OWN
    -- targets (its guide goal's names), never the live Target list of whatever
    -- step Polestar's cursor is on (owner, 2026-11-08: Taming the Beast hunted
    -- the Echo Isles list -- Durotar Tigers). nil = the hint / directive path.
    local QE = AA and AA.QuestEngine
    if QE and QE.ClassDetourOn then return nil end
    -- GRIND MODE hunts whatever its own filter accepts. Polestar's cursor is still on
    -- the guide's current step (a fresh Northshire character: "Marshal McBride"), and
    -- that list would replace the grind's "any mob" search, so no mob ever matched.
    local GM = AA and AA.GrindMode
    if GM and GM.Active and GM:Active() then return nil end
    local t = now()
    local c = SH._cache
    if c and (t - c.at) < SH.CACHE_SECS then return c.list end
    local list
    pcall(function()
        local P = Polestar
        local B = P and P.QoL and P.QoL.Buttons
        if not (B and type(B.TargetNames) == "function") then return end
        -- The button's own call (QoL/Buttons.lua refresh): (view, raw, npcs, here).
        -- With no arguments the list came back EMPTY for a step whose mobs sit in
        -- its "While you're here" rows (Fargodeep Mine: the button read Goldtooth,
        -- this read nothing, so the bot harvested a flower instead -- 2026-11-14).
        -- The addon's reused table: COPY it.
        local raw = B.TargetNames(nil, nil, true, true)
        if type(raw) ~= "table" then return end
        local out, seen = {}, {}
        for i = 1, #raw do
            local n = raw[i]
            if type(n) == "string" and n ~= "" and not seen[n:lower()] then
                seen[n:lower()] = true
                out[#out + 1] = n
            end
        end
        -- ONE GOAL AT A TIME (owner, 2026-11-14: "its killing defias bandits, its
        -- not even killed goldtooth yet"). The list is one name per open goal, the
        -- ARROW'S goal first; working them all at once took whichever was nearest
        -- and pulled the bot off the goal the arrow points at. The head only: when
        -- that goal is done it drops off the button's list and the next one leads.
        if #out > 0 then list = SH.ONE_AT_A_TIME and { out[1] } or out end
    end)
    SH._cache = { at = t, list = list }
    return list
end

function SH.Sig(names)
    local l = {}
    for i = 1, #(names or {}) do
        local n = names[i]
        if type(n) == "table" then n = n.name end
        if type(n) == "string" then l[#l + 1] = n:lower() end
    end
    table.sort(l)
    return table.concat(l, "|")
end

-- PURE. flat = {x1,y1,x2,y2,..}; -> { {x, y, n} } one per occupied grid cell.
function SH.Cluster(flat, cell)
    cell = cell or SH.CELL_YD
    local cells, order = {}, {}
    for i = 1, #(flat or {}) - 1, 2 do
        local x, y = flat[i], flat[i + 1]
        if type(x) == "number" and type(y) == "number" then
            local k = math.floor(x / cell) .. ":" .. math.floor(y / cell)
            local c = cells[k]
            if not c then c = { sx = 0, sy = 0, n = 0 }; cells[k] = c; order[#order + 1] = c end
            c.sx, c.sy, c.n = c.sx + x, c.sy + y, c.n + 1
        end
    end
    local out = {}
    for _, c in ipairs(order) do out[#out + 1] = { x = c.sx / c.n, y = c.sy / c.n, n = c.n } end
    return out
end

-- ------------------------------------------------------------- memory
SH._visited = {}   -- sig -> { {x, y, untilAt, why} }
SH._strikes = {}   -- sig .. "|" .. mob -> { n, untilAt }

function SH.Reset() SH._visited, SH._strikes, SH._cache = {}, {}, nil end

function SH.MarkVisited(sig, x, y, why)
    local l = SH._visited[sig]
    if not l then l = {}; SH._visited[sig] = l end
    l[#l + 1] = { x = x, y = y, untilAt = now() + SH.TTL, why = why }
end

function SH.IsVisited(sig, x, y)
    local l = SH._visited[sig]
    if not l then return false end
    local t, r2 = now(), (SH.CELL_YD * 0.5) ^ 2
    for i = #l, 1, -1 do
        local e = l[i]
        if t >= e.untilAt then table.remove(l, i)
        elseif (e.x - x) ^ 2 + (e.y - y) ^ 2 <= r2 then return true end
    end
    return false
end

function SH.Strike(sig, mob)
    if type(mob) ~= "string" then return 0 end
    local k = sig .. "|" .. mob:lower()
    local e = SH._strikes[k]
    if not e or now() >= e.untilAt then e = { n = 0 }; SH._strikes[k] = e end
    e.n, e.untilAt = e.n + 1, now() + SH.TTL
    return e.n
end

function SH.Strikes(sig, mob)
    if type(mob) ~= "string" then return 0 end
    local e = SH._strikes[sig .. "|" .. mob:lower()]
    if not e then return 0 end
    if now() >= e.untilAt then SH._strikes[sig .. "|" .. mob:lower()] = nil; return 0 end
    return e.n
end

-- ------------------------------------------------------------- camps
-- A CAMP is where creatures that are NOT the hunt's own live (Spitelash nagas on the
-- Surf Crawler shore, owner death 2026-11-08). Claims-based and a HEURISTIC: any
-- creature of a similar level (lo <= ours+3, hi >= ours-3) whose claimed faction is
-- not 2 (2 reads as friendly: Thotar) counts. Indexed once per continent in 60 yd cells.
SH.CAMP_CELL = 60
SH.CAMP_YD = 30        -- a point with such a creature this close is a camp point
SH.PACK_N = 3          -- this many claims within CAMP_YD is a pack = a camp
function SH._campIndex(map)
    SH._camps = SH._camps or {}
    local idx = SH._camps[map]
    if idx ~= nil then return idx or nil end
    local NS = AA.NpcSpawnClaims
    if not (NS and type(NS.AllOnMap) == "function") then SH._camps[map] = false return nil end
    local ok, list = pcall(NS.AllOnMap, NS, map)
    if not (ok and type(list) == "table") then SH._camps[map] = false return nil end
    idx = {}
    local C = SH.CAMP_CELL
    for _, r in ipairs(list) do
        if r.faction ~= 2 and type(r.pts) == "table" then
            for j = 1, #r.pts - 1, 2 do
                local x, y = r.pts[j], r.pts[j + 1]
                if type(x) == "number" and type(y) == "number" then
                    local k = math.floor(x / C) .. ":" .. math.floor(y / C)
                    local c = idx[k]
                    if not c then c = {}; idx[k] = c end
                    c[#c + 1] = { x = x, y = y, n = r.n, lo = r.lo, hi = r.hi, rank = r.rank }
                end
            end
        end
    end
    SH._camps[map] = idx
    return idx
end

-- The nearest non-hunt creature claim within `radius` of (x, y), or nil. own = set of
-- lower-case names that are the hunt's own. A nil index / level = nil (a question).
function SH.NearCamp(map, x, y, radius, level, own)
    local idx = SH._campIndex(map)
    if not idx or type(level) ~= "number" then return nil end
    radius = radius or SH.CAMP_YD
    local C = SH.CAMP_CELL
    local cx, cy = math.floor(x / C), math.floor(y / C)
    -- DANGEROUS only (ordinary roaming mobs are not a camp): an elite / rare claim, a claim
    -- of level >= ours+2, or a PACK of PACK_N claims within the radius.
    local best, bd, n, anyE = nil, nil, 0, nil
    for ix = cx - 1, cx + 1 do
        for iy = cy - 1, cy + 1 do
            for _, e in ipairs(idx[ix .. ":" .. iy] or {}) do
                local nm = type(e.n) == "string" and e.n:lower() or ""
                if not (own and own[nm]) and type(e.lo) == "number" and type(e.hi) == "number"
                    and e.lo <= level + 3 and e.hi >= level - 3 then
                    local d = math.sqrt((e.x - x) ^ 2 + (e.y - y) ^ 2)
                    if d <= radius then
                        n = n + 1
                        local bad = (type(e.rank) == "number" and e.rank > 0) or e.lo >= level + 2
                        if bad and (not bd or d < bd) then best, bd = e, d end
                        anyE = anyE or e
                    end
                end
            end
        end
    end
    if not best and n >= SH.PACK_N then best, bd = anyE, 0 end
    return best, bd
end

-- ------------------------------------------------------------- points
-- Search points for `names` on continent `map`, nearest to (px, py) first.
-- A point whose every mob is struck STRIKE_LIMIT times goes last; points near
-- a visited one are dropped. nil, why when there is nothing to search with.
-- opts.sig overrides the signature, opts.max the cap.
function SH.Points(names, px, py, map, opts)
    opts = opts or {}
    local NS = AA.NpcSpawnClaims
    if not (NS and type(NS.IdsByName) == "function" and type(NS.Get) == "function") then
        return nil, "no spawn claims"
    end
    if type(map) ~= "number" then return nil, "continent unreadable" end
    if type(px) ~= "number" or type(py) ~= "number" then return nil, "no player position" end
    local sig = opts.sig or SH.Sig(names)
    local cell = opts.cell or SH.CELL_YD
    local cells, order = {}, {}
    for i = 1, #(names or {}) do
        local nm = names[i]
        if type(nm) == "table" then nm = nm.name end
        local ids = type(nm) == "string" and NS:IdsByName(nm) or nil
        for _, id in ipairs(ids or {}) do
            for _, rec in ipairs(NS:Get(id) or {}) do
                if rec.map == map and type(rec.pts) == "table" then
                    local pts = rec.pts
                    for j = 1, #pts - 1, 2 do
                        local x, y = pts[j], pts[j + 1]
                        if type(x) == "number" and type(y) == "number" then
                            local k = math.floor(x / cell) .. ":" .. math.floor(y / cell)
                            local c = cells[k]
                            if not c then
                                c = { sx = 0, sy = 0, n = 0, names = {}, nameList = {} }
                                cells[k] = c; order[#order + 1] = c
                            end
                            c.sx, c.sy, c.n = c.sx + x, c.sy + y, c.n + 1
                            if not c.names[nm] then c.names[nm] = true; c.nameList[#c.nameList + 1] = nm end
                        end
                    end
                end
            end
        end
    end
    local out = {}
    for _, c in ipairs(order) do
        local x, y = c.sx / c.n, c.sy / c.n
        if not SH.IsVisited(sig, x, y) then
            local struck = true
            for _, nm in ipairs(c.nameList) do
                if SH.Strikes(sig, nm) < SH.STRIKE_LIMIT then struck = false end
            end
            out[#out + 1] = { x = x, y = y, n = c.n, names = c.nameList, kind = "spawn",
                              struck = struck, d = math.sqrt((x - px) ^ 2 + (y - py) ^ 2) }
        end
    end
    -- CAMP POINTS DROPPED (opts.level given): a point with a non-hunt creature of our
    -- level range within CAMP_YD is a camp; never hunted unless it is all there is.
    if type(opts.level) == "number" then
        local own = {}
        for i = 1, #(names or {}) do
            local nm = names[i]
            if type(nm) == "table" then nm = nm.name end
            if type(nm) == "string" then own[nm:lower()] = true end
        end
        local safe, camp = {}, {}
        for _, p in ipairs(out) do
            local e = SH.NearCamp(map, p.x, p.y, SH.CAMP_YD, opts.level, own)
            if e then p.camp = e.n; camp[#camp + 1] = p else safe[#safe + 1] = p end
        end
        if #safe > 0 then
            out = safe
            SH._campDropped = #camp
        elseif #camp > 0 then
            return nil, "every spawn point is in a hostile camp (" .. tostring(camp[1].camp) .. ")"
        end
    end
    if #out == 0 then return nil, "no spawn points" end
    table.sort(out, function(a, b)
        if a.struck ~= b.struck then return not a.struck end
        if math.abs(a.d - b.d) > 1 then return a.d < b.d end
        return a.n > b.n
    end)
    local max = opts.max or SH.MAX_POINTS
    while #out > max do out[#out] = nil end
    return out
end

AA.SpawnHunt = SH
return SH
