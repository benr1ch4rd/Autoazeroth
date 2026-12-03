-- aa/systems/guide_route_advisor.lua
-- AA.GuideRouteAdvisor: which RestedXP guide comes next, and the choices RXP
-- will not make for the player (parallel series, the Horde Mage AoE chain,
-- orphan guides, the Dwarf/Gnome start-guide ambiguity). ADVICE ONLY -- it
-- never loads a guide, marks a step, or changes a setting (owner O-10): every
-- read of RXP here is a plain table read under pcall.
--
-- === THE INTERFACE =======================================================
--
--   GuideRouteAdvisor:Advice(info, ctx) -> string | nil
--       The name of the guide RXP will load after `info`, or nil when that
--       cannot be worked out (the engine then names info.nextGuides[1]).
--       info = AA.RXP:GuideInfo(). ctx (optional) = { engine, at = "end",
--       guides = <test registry>, char = <test character> }.
--   GuideRouteAdvisor:Lines(info, ctx) -> { { kind, text }, ... }
--       The panel's advice lines, worst first. kind = "next" | "chain" |
--       "orphan" | "parallel" | "start"; "orphan" and "start" are warnings.
--   GuideRouteAdvisor:Current() -> lines, info
--       Lines() for the loaded guide and the logged-in character, cached.
--   GuideRouteAdvisor.Analyse(guides, info, char) -> lines   (pure)
--
-- WHAT IT CAN SEE: RXP.guides holds only the guides RXP registered for this
-- character (a wrong-faction file is never registered), each with name, group,
-- subgroup, next, defaultfor, enabledFor. It cannot see RXP's profile (xprate,
-- season), so "the guide RXP will load" assumes its default profile; the line
-- says "should".
--
-- A NIL IS A QUESTION: a character field that cannot be read (class, race,
-- faction) suppresses the lines that depend on it. It never produces "no
-- dedicated chain" or "not a start guide".
local Host, AA = ...

-- The active Guide Provider's reader; AA.RXP itself by default (and when AA.Guide is absent).
local function guide() return (AA.Guide and AA.Guide()) or AA.RXP end

local GuideRouteAdvisor = { name = "GuideRouteAdvisor" }

local BS = string.char(92)

local function str(v)
    if type(v) == "string" and v ~= "" then return v end
    return nil
end

-- RXP pads a single-digit band ("1-6 Northshire" -> "01-06 Northshire") before
-- keying a guide, and pads every `#next` name the same way.
local function affix(name)
    if type(name) ~= "string" then return name end
    return (name:gsub("^(%d)-(%d%d?)", function(smin, smax)
        if #smax == 1 then smax = "0" .. smax end
        return "0" .. smin .. "-" .. smax
    end))
end

local function band(name)
    if type(name) ~= "string" then return nil end
    local lo, hi = name:match("^(%d+)%s*-%s*(%d+)")
    lo, hi = tonumber(lo), tonumber(hi)
    if lo and hi then return lo, hi end
    return nil
end

local function keyOf(g)
    return tostring(g.group or "") .. "||" .. tostring(g.name or "")
end

-- RXP's `<< condition` matcher (GuideLoader.lua:36-104), reduced to what a
-- guide header carries: space = AND, "/" = OR, "!" = NOT, race / class /
-- faction / level words. nil cond = true.
local function applies(cond, char)
    if not cond or cond == "" then return true end
    local class, race, faction = char.class, char.race, char.faction
    local level = char.level or 1
    local function parse(text)
        local isMatch = false
        text = text:gsub("(!?)%(%s*(.-)%s*%)", function(op, m)
            if parse(m) ~= (op == "!") then return class or "NULL" else return "NULL" end
        end)
        for s in text:gmatch("[^/]+") do
            local v = true
            for entry in s:gmatch("!?[%w%d]+") do
                local state = false
                if entry:sub(1, 1) == "!" then entry = entry:sub(2); state = true end
                local lvl = tonumber(entry) or 0xfff
                local up = entry:upper()
                if entry == "Undead" then entry = "Scourge" end
                local hit = up == class or entry == race or entry == faction
                    or level >= lvl or up == "FOREVER" or up == "CLASSIC"
                v = ((not hit) == state)
                if not v then break end
            end
            if v then isMatch = true; break end
        end
        return isMatch
    end
    return parse(cond)
end

local function splitNext(s)
    local out = {}
    if type(s) ~= "string" then return out end
    for part in s:gmatch("[^;]+") do
        local p = part:gsub("^%s+", ""):gsub("%s+$", "")
        if p ~= "" then out[#out + 1] = p end
    end
    return out
end

-- The registry as a list plus a by-key map. A guide with no name is not one.
local function index(guides)
    local idx = { list = {}, byKey = {}, preds = {} }
    if type(guides) ~= "table" then return idx end
    local keys = {}
    for k, g in pairs(guides) do
        if type(g) == "table" and str(g.name) then keys[#keys + 1] = k end
    end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do
        local g = guides[k]
        idx.list[#idx.list + 1] = g
        idx.byKey[keyOf(g)] = g
    end
    return idx
end

-- The guides one `next` string names that exist in the registry, in order.
local function nextTargets(idx, g)
    local out = {}
    for _, part in ipairs(splitNext(g.next)) do
        local grp, name = g.group, part
        local pg, nm = part:match("^%s*(.-)" .. BS .. "%s*(.+)$")
        if pg then grp, name = pg, nm end
        out[#out + 1] = { name = affix(name), group = grp,
                          guide = idx.byKey[tostring(grp or "") .. "||" .. affix(name)] }
    end
    return out
end

local function charKnown(char)
    return type(char) == "table" and str(char.class) and str(char.race) and str(char.faction)
end

local function shown(g, char)
    if not charKnown(char) then return true end
    return applies(str(g.enabledFor), char)
end

-- addon.functions.next (functions.lua:3845-3945) as far as a registry shows:
-- the first named guide that exists and is enabled for this character; when
-- none is, the LAST part's guide.
local function resolveNext(idx, g, char)
    local targets = nextTargets(idx, g)
    local last
    for _, t in ipairs(targets) do
        last = t
        if t.guide and shown(t.guide, char) then return t.guide, t.name end
    end
    if last then return last.guide, last.name end
    return nil, nil
end

-- Every guide reachable from `g` through ANY of its `next` alternatives.
local function reach(idx, g)
    local seen, queue, qi = {}, { g }, 1
    seen[keyOf(g)] = true
    while queue[qi] do
        local cur = queue[qi]; qi = qi + 1
        for _, t in ipairs(nextTargets(idx, cur)) do
            if t.guide and not seen[keyOf(t.guide)] then
                seen[keyOf(t.guide)] = true
                queue[#queue + 1] = t.guide
            end
        end
    end
    return seen
end

local function predecessors(idx)
    local linked = {}
    for _, g in ipairs(idx.list) do
        for _, t in ipairs(nextTargets(idx, g)) do
            if t.guide and t.guide ~= g then linked[keyOf(t.guide)] = true end
        end
    end
    return linked
end

local function startsFor(idx, char)
    local out = {}
    for _, g in ipairs(idx.list) do
        local d = str(g.defaultfor) or str(g.defaultFor)
        if d and not (g.lowPrio or g.lowprio) and applies(d, char) then out[#out + 1] = g end
    end
    return out
end

local function names(list, max)
    local out = {}
    for i = 1, math.min(#list, max) do out[#out + 1] = "'" .. tostring(list[i].name) .. "'" end
    local s = table.concat(out, ", ")
    if #list > max then s = s .. (" and %d more"):format(#list - max) end
    return s
end

-- === THE ANALYSIS ========================================================

function GuideRouteAdvisor.Analyse(guides, info, char)
    local lines = {}
    if type(info) ~= "table" then return lines end
    local curName = str(info.name)
    if not curName then return lines end
    char = type(char) == "table" and char or {}
    local idx = index(guides)
    local cur = idx.byKey[tostring(info.group or "") .. "||" .. curName]
    if not cur then
        -- The registry does not hold the loaded guide under that key (or could
        -- not be read): fall back to the facts GuideInfo carries.
        cur = { name = curName, group = info.group, subgroup = info.subgroup,
                next = table.concat(info.nextGuides or {}, ";"),
                defaultfor = info.defaultFor, enabledFor = info.enabledFor }
        for _, g in ipairs(idx.list) do
            if g.name == curName then cur = g break end
        end
    end
    local lo, hi = band(curName)
    local known = charKnown(char)
    -- An empty or unreadable registry says nothing about the route: a nil is a
    -- question, never "no next guide".
    if #idx.list == 0 then return lines end

    -- 1. THE GUIDE RXP LOADS NEXT.
    local nxt, nxtName = resolveNext(idx, cur, known and char or {})
    if nxt or nxtName then
        local nm = nxt and nxt.name or nxtName
        local alts = #splitNext(cur.next)
        local text = ("RXP should load '%s' after this guide"):format(tostring(nm))
        if alts > 1 then text = text .. (" (first usable of %d listed)"):format(alts) end
        if not nxt then text = text .. " -- that guide is not registered, check the RXP window" end
        lines[#lines + 1] = { kind = "next", text = text }
    elseif #splitNext(cur.next) == 0 and #idx.list > 0 then
        lines[#lines + 1] = { kind = "next", text = "This guide names no next guide -- the series ends here" }
    end

    if #idx.list == 0 then return lines end

    -- 2. A DEDICATED CHAIN FOR THIS CLASS THAT NO GUIDE LEADS INTO.
    if known then
        local mine = reach(idx, cur)
        local classWord = char.class:lower()
        local heads = {}
        for _, g in ipairs(idx.list) do
            local d = str(g.defaultfor) or str(g.defaultFor)
            if d and d:lower():find(classWord, 1, true) and applies(d, char)
                and not (g.lowPrio or g.lowprio) and not mine[keyOf(g)]
                and shown(g, char) then
                local glo, ghi = band(g.name)
                local fits = glo and ghi
                if fits and char.level and ghi < char.level then fits = false end
                if fits and hi and glo > hi + 1 then fits = false end
                if fits and lo and ghi < lo then fits = false end
                if fits then heads[#heads + 1] = g end
            end
        end
        -- Not already on such a chain (the current guide is itself class-specific).
        local onChain = false
        do
            local d = str(cur.defaultfor) or str(cur.defaultFor)
            if d and d:lower():find(classWord, 1, true) then onChain = true end
        end
        if #heads > 0 and not onChain then
            table.sort(heads, function(a, b)
                local al, bl = band(a.name), band(b.name)
                if al ~= bl then return al < bl end
                return tostring(a.name) < tostring(b.name)
            end)
            lines[#lines + 1] = { kind = "chain", text = ("This class has a dedicated guide chain at %s "
                .. "that no guide leads into -- select it in the RXP window to use it. "
                .. "The bot never switches guides."):format(names(heads, 2)) }
        end
    end

    -- 3. ORPHAN: nothing links here and it is nobody's start guide.
    do
        local linked = predecessors(idx)
        local d = str(cur.defaultfor) or str(cur.defaultFor)
        local isStart = d ~= nil and (not known or applies(d, char))
        if not linked[keyOf(cur)] and not isStart then
            lines[#lines + 1] = { kind = "orphan", text = ("'%s' is an orphan guide: no other guide leads "
                .. "to it, so RXP only shows it when picked by hand%s."):format(curName,
                (nxt and (" -- it continues to '" .. nxt.name .. "'")) or "") }
        end
    end

    -- 4. PARALLEL SERIES covering the same levels.
    if lo and hi then
        local twins, nextSet = {}, {}
        for _, t in ipairs(nextTargets(idx, cur)) do
            if t.guide then nextSet[keyOf(t.guide)] = true end
        end
        for _, g in ipairs(idx.list) do
            if keyOf(g) ~= keyOf(cur) and not nextSet[keyOf(g)] and shown(g, char) then
                local glo, ghi = band(g.name)
                if glo == lo and ghi == hi then twins[#twins + 1] = g end
            end
        end
        if #twins > 0 then
            lines[#lines + 1] = { kind = "parallel", text = ("Parallel series: %d other guide%s cover levels %d-%d "
                .. "(%s). RXP follows the series it was started on."):format(#twins,
                #twins == 1 and "" or "s", lo, hi, names(twins, 2)) }
        end
    end

    -- 5. MORE THAN ONE START GUIDE FITS THIS CHARACTER.
    if known and lo then
        local starts, onStart = {}, false
        for _, g in ipairs(startsFor(idx, char)) do
            local glo = band(g.name)
            -- Same guide product only: the Dungeon and Survival guides also
            -- have a start guide per race but are never what a new character
            -- is dropped into.
            if glo == 1 and shown(g, char) and (cur.group == nil or g.group == cur.group) then
                starts[#starts + 1] = g
                if g.name == curName then onStart = true end
            end
        end
        if #starts > 1 and (onStart or lo == 1) then
            lines[#lines + 1] = { kind = "start", text = ("%d start guides fit your race (%s). RXP picks one on "
                .. "a new character and it is not always the one you meant -- check the RXP "
                .. "window shows the series you want."):format(#starts, names(starts, 3)) }
        end
    end

    return lines
end

-- === LIVE READS (all pcall'd, all read-only) =============================

local function readChar()
    local c = {}
    pcall(function()
        if UnitClass then c.class = select(2, UnitClass("player")) end
    end)
    pcall(function()
        if UnitRace then c.race = select(2, UnitRace("player")) end
    end)
    pcall(function()
        if UnitFactionGroup then c.faction = (UnitFactionGroup("player")) end
    end)
    pcall(function()
        if UnitLevel then c.level = UnitLevel("player") end
    end)
    for _, k in ipairs({ "class", "race", "faction" }) do
        if type(c[k]) ~= "string" or c[k] == "" then c[k] = nil end
    end
    if type(c.level) ~= "number" then c.level = nil end
    return c
end

local function readGuides()
    local G = RXP
    local out
    pcall(function()
        if type(G) == "table" and type(G.guides) == "table" then out = G.guides end
    end)
    return out
end

function GuideRouteAdvisor:Lines(info, ctx)
    ctx = type(ctx) == "table" and ctx or {}
    local guides = ctx.guides or readGuides()
    if type(guides) ~= "table" then return {} end
    local ok, lines = pcall(GuideRouteAdvisor.Analyse, guides, info, ctx.char or readChar())
    if ok and type(lines) == "table" then return lines end
    return {}
end

function GuideRouteAdvisor:Advice(info, ctx)
    ctx = type(ctx) == "table" and ctx or {}
    if type(info) ~= "table" then return nil end
    local guides = ctx.guides or readGuides()
    if type(guides) ~= "table" then return nil end
    local out
    pcall(function()
        local idx = index(guides)
        local cur
        for _, g in ipairs(idx.list) do
            if g.name == info.name and (info.group == nil or g.group == info.group) then cur = g break end
        end
        cur = cur or { name = info.name, group = info.group,
                       next = table.concat(info.nextGuides or {}, ";") }
        local char = ctx.char or readChar()
        local g, name = resolveNext(idx, cur, charKnown(char) and char or {})
        out = g and g.name or nil
    end)
    return out
end

-- Cached for the panel, which asks on every refresh: the registry is a few
-- hundred guides and the answer only changes with the guide or the level.
local CACHE_SECS = 20

function GuideRouteAdvisor:Current()
    local R = guide()
    if not (R and R.GuideInfo) then return {}, nil end
    local info
    pcall(function() info = R:GuideInfo() end)
    if type(info) ~= "table" or not str(info.name) then return {}, nil end
    local now = (GetTime and GetTime()) or 0
    local char = readChar()
    local key = table.concat({ tostring(info.group), tostring(info.name), tostring(char.class),
        tostring(char.race), tostring(char.faction), tostring(char.level) }, "|")
    local c = self._cache
    if c and c.key == key and (now - c.at) < CACHE_SECS then return c.lines, info end
    local lines = self:Lines(info, { char = char })
    self._cache = { key = key, at = now, lines = lines }
    return lines, info
end

AA.GuideRouteAdvisor = GuideRouteAdvisor
return GuideRouteAdvisor
