-- aa/systems/island_nuke.lua -- AA.IslandNuke, the PURE half of Island
-- Expeditions nuke mode.
--
-- docs/superpowers/specs/2026-11-02-island-nuke-mode-design.md, section 2.
-- No client calls, no clock: every input is handed in, so
-- tools/test_island_nuke.lua runs it offline.
--
-- A NIL IS A QUESTION. An unknown cast time is skipped, never treated as an
-- instant; an enemy with no readable position is skipped, never put at 0,0.
local Host, AA = ...

local N = {}
if type(AA) == "table" then AA.IslandNuke = N end

N.MAX_CAST_MS = 2000
N.MAX_COOLDOWN = 1.5      -- seconds; anything longer is a real cooldown
N.MAX_DZ = 12             -- yards above/below before a mob is unreachable

local function num(v) return type(v) == "number" and v or nil end

-- Flat x/y yards, like dist2 in island_logic.lua.
local function dist2(a, b)
    local ax, ay, bx, by = num(a.x), num(a.y), num(b.x), num(b.y)
    if not (ax and ay and bx and by) then return nil end
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end

-- Spec list, then racial list, de-duplicated. Empty when the spec is unknown.
function N.Candidates(specId, raceFile, spells)
    local out = {}
    if type(specId) ~= "number" or type(spells) ~= "table" then return out end
    local specs = type(spells.Specs) == "table" and spells.Specs[specId]
    if type(specs) ~= "table" then return out end
    local seen = {}
    local function add(list)
        if type(list) ~= "table" then return end
        for _, id in ipairs(list) do
            if not seen[id] then seen[id] = true; out[#out + 1] = id end
        end
    end
    add(specs)
    if type(raceFile) == "string" and type(spells.Racials) == "table" then
        add(spells.Racials[raceFile])
    end
    return out
end

-- First eligible instant in list order, else first eligible cast within
-- MAX_CAST_MS, else nil. Returns spellId, castMs.
function N.PickSpell(ids, probe)
    if type(ids) ~= "table" or type(probe) ~= "table" then return nil end
    local cast, castMs
    for _, id in ipairs(ids) do
        if probe.known(id) then
            local cd = num(probe.cooldown(id))
            local ms = num(probe.castMs(id))
            if cd and cd <= N.MAX_COOLDOWN and ms and ms >= 0
                and probe.harmful(id) and probe.usable(id) and probe.inRange(id) then
                if ms == 0 then return id, 0 end
                if not cast and ms <= N.MAX_CAST_MS then cast, castMs = id, ms end
            end
        end
    end
    return cast, castMs
end

function N.PickTarget(me, enemies, opts)
    if type(me) ~= "table" or type(enemies) ~= "table" then return nil end
    opts = opts or {}
    local range = num(opts.rangeYd) or 0
    local ignore = opts.ignore or {}
    local now = num(opts.now)
    local mz = num(me.z)

    local hit = type(opts.hit) == "table" and opts.hit or nil
    local rare, rareD, eng, engD, engH, far, farD, any, anyD, anyH
    -- Oldest last cast first (never hit = oldest of all), then nearest.
    local function better(h, d, bestH, bestD)
        if bestD == nil then return true end
        if hit and h ~= bestH then return h < bestH end
        return d < bestD
    end
    for _, e in ipairs(enemies) do
        local skip = false
        local until_ = e.guid ~= nil and ignore[e.guid] or nil
        if until_ and (now == nil or until_ > now) then skip = true end
        local ez = num(e.z)
        if not skip and mz and ez and math.abs(ez - mz) > N.MAX_DZ then skip = true end
        if not skip and opts.mounted and not e.engaged then skip = true end
        local d = not skip and dist2(me, e) or nil
        local h = d and hit and (e.guid ~= nil and num(hit[e.guid]) or -math.huge) or nil
        if d then
            if (e.rare or (opts.rareGuid ~= nil and e.guid == opts.rareGuid)) and d <= range
                and (not rareD or d < rareD) then
                rare, rareD = e, d
            end
            if e.engaged and d <= range and better(h, d, engH, engD) then eng, engD, engH = e, d, h end
            if e.engaged and (not farD or d < farD) then far, farD = e, d end
            if d <= range and better(h, d, anyH, anyD) then any, anyD, anyH = e, d, h end
        end
    end
    return rare or eng or far or any
end

function N.Decide(ctx)
    if ctx.casting then return { act = "stand" } end
    if not ctx.target then return { act = "travel" } end
    local spell, castMs = N.PickSpell(ctx.ids, ctx.probe)
    if spell then
        return { act = "cast", spell = spell, castMs = castMs, target = ctx.target }
    end
    return { act = "melee", target = ctx.target }
end

-- Fight watchdog: a fight can never stall. Pure; `now` is passed in.
-- Observe returns "ok", "drop-target" (same guid, no HP drop for targetStallS;
-- nil guid or nil hp is no progress) or "abort-fight" (no kill for fightMaxS
-- since Begin or the last kill, target or not).
local Watch = {}
Watch.__index = Watch

function N.NewWatch(opts)
    opts = type(opts) == "table" and opts or {}
    local w = setmetatable({
        targetStallS = num(opts.targetStallS) or 6,
        fightMaxS = num(opts.fightMaxS) or 45,
    }, Watch)
    w:Reset()
    return w
end

function Watch:Reset()
    self.fightT = nil     -- start of the fight / time of the last kill
    self.kills = nil      -- kill baseline, learned on the first Observe
    self.guid, self.hp, self.since = nil, nil, nil
end

function Watch:Begin(now)
    self:Reset()
    self.fightT = now
end

function Watch:Observe(now, guid, hp, kills)
    if self.fightT == nil then self.fightT = now end
    if num(kills) then
        if self.kills ~= nil and kills > self.kills then self.fightT = now end
        self.kills = kills
    end
    if now - self.fightT >= self.fightMaxS then return "abort-fight" end

    if guid == nil then
        self.guid, self.hp, self.since = nil, nil, nil
        return "ok"
    end
    if guid ~= self.guid then
        self.guid, self.hp, self.since = guid, num(hp), now
        return "ok"
    end
    hp = num(hp)
    if hp and (self.hp == nil or hp < self.hp) then
        if self.hp ~= nil then self.since = now end
        self.hp = hp
    end
    if now - self.since >= self.targetStallS then
        self.guid, self.hp, self.since = nil, nil, nil
        return "drop-target"
    end
    return "ok"
end

return N
