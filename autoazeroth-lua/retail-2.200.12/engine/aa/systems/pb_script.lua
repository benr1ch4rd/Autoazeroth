-- aa/systems/pb_script.lua
-- PBS / tdBattlePetScript-compatible pet battle script engine.
--
-- PORTED VERBATIM from V1 engine/petbattle/script_engine.lua (2026-08-18). It is
-- pure Lua -- a text parser and an evaluator over an injected ctx table, with no
-- client calls at all -- so it carries no taint risk and needed no rewrite. Do
-- not "modernise" it: the grammar it accepts is the grammar the shipped scripts
-- are written in.
local Host, AA = ...

local Script = {}

-- ---------------------------------------------------------------------------
-- CTX INTERFACE (what a battle-state provider must implement)
-- ---------------------------------------------------------------------------
-- owner is the string "self" (your side; "ally" is treated as "self") or
-- "enemy". idx is a pet index 1..3. When a predicate names no explicit pet the
-- engine passes the ACTIVE pet index for that owner. All numeric reads should
-- already be plain (guarded) numbers; nil is tolerated and treated as 0/false.
--
--   ctx.activeIndex(owner)            -> number 1..3
--   ctx.numPets(owner)                -> number
--   ctx.exists(owner, idx)            -> bool
--   ctx.dead(owner, idx)              -> bool
--   ctx.health(owner, idx)            -> number
--   ctx.maxHealth(owner, idx)         -> number
--   ctx.speed(owner, idx)             -> number
--   ctx.power(owner, idx)             -> number
--   ctx.level(owner, idx)             -> number
--   ctx.petType(owner, idx)           -> number 1..10  (family)
--   ctx.quality(owner, idx)           -> number 1..6
--   ctx.speciesID(owner, idx)         -> number
--   ctx.played(owner, idx)            -> bool   (has this pet acted this battle)
--   ctx.round()                       -> number (1-based)
--   ctx.trapAvailable()               -> bool
--   ctx.weather()                     -> id(number|0), duration(number)
--   ctx.aura(owner, idx, spec)        -> exists(bool), duration(number)
--   ctx.ability(owner, idx, spec)     -> tbl { slot, id, usable, cooldown, atkType, exists }
--   ctx.attackModifier(atkType,defType)-> number (1.5 strong / 1 / 0.66 weak); optional
--   ctx.collected(spec)               -> count(number), max(number); optional
-- `spec` is { name=string|nil, id=number|nil, index=number|nil }.

-- ---------------------------------------------------------------------------
-- Enums (family + quality name -> number), for `type`/`quality` comparisons.
-- ---------------------------------------------------------------------------
local PET_TYPE = {
    humanoid = 1, dragonkin = 2, dragon = 2, flying = 3, undead = 4,
    critter = 5, magic = 6, elemental = 7, beast = 8, aquatic = 9,
    mechanical = 10, mech = 10,
}
local QUALITY = {
    poor = 1, common = 2, uncommon = 3, rare = 4, epic = 5, legendary = 6,
}

-- ---------------------------------------------------------------------------
-- Small string helpers
-- ---------------------------------------------------------------------------
local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

-- Split on a single-char separator that is NOT inside (...) or [...].
local function splitTopLevel(s, sep)
    local out, depth, buf = {}, 0, {}
    for i = 1, #s do
        local c = s:sub(i, i)
        if c == "(" or c == "[" then depth = depth + 1
        elseif c == ")" or c == "]" then depth = depth - 1 end
        if c == sep and depth == 0 then
            out[#out + 1] = table.concat(buf); buf = {}
        else
            buf[#buf + 1] = c
        end
    end
    out[#out + 1] = table.concat(buf)
    return out
end

-- Parse a selector token like "Name:1234", "#2", "42", "beast" into a spec.
-- Returns { name=, id=, index=, raw= }.
local function parseSpec(tok)
    tok = trim(tok)
    local spec = { raw = tok }
    if tok == "" then return spec end
    -- split "Name:id" (id-part may itself be numeric)
    for rawpart in (tok .. ":"):gmatch("([^:]*):") do
        local part = trim(rawpart)
        if part ~= "" then
            if part:sub(1, 1) == "#" then
                spec.index = tonumber(part:sub(2))
            elseif tonumber(part) then
                -- a bare number is an id when it's large, an index when 1..3 and
                -- no other id was set; ability/pet resolvers disambiguate.
                spec.id = tonumber(part)
                spec.num = tonumber(part)
            else
                spec.name = part
            end
        end
    end
    return spec
end

-- ---------------------------------------------------------------------------
-- Value coercion for the right-hand side of a comparison.
-- ---------------------------------------------------------------------------
local function coerceValue(raw)
    raw = trim(raw)
    local n = tonumber(raw)
    if n then return n end
    local low = raw:lower()
    if PET_TYPE[low] then return PET_TYPE[low] end
    if QUALITY[low] then return QUALITY[low] end
    if low == "true" then return true end
    if low == "false" then return false end
    return raw -- string literal
end

-- ---------------------------------------------------------------------------
-- Operator application. Returns bool. Missing op => truthiness test upstream.
-- `~` / `!~` do substring / membership tests (comma or space separated list).
-- ---------------------------------------------------------------------------
local function applyOp(op, lhs, rhs)
    if op == "=" or op == "==" then return lhs == rhs end
    if op == "!=" then return lhs ~= rhs end
    if op == ">" then return (tonumber(lhs) or 0) > (tonumber(rhs) or 0) end
    if op == ">=" then return (tonumber(lhs) or 0) >= (tonumber(rhs) or 0) end
    if op == "<" then return (tonumber(lhs) or 0) < (tonumber(rhs) or 0) end
    if op == "<=" then return (tonumber(lhs) or 0) <= (tonumber(rhs) or 0) end
    if op == "~" or op == "!~" then
        local hay = tostring(lhs):lower()
        local found = false
        for needle in tostring(rhs):gmatch("[^,%s]+") do
            if hay:find(needle:lower(), 1, true) then found = true; break end
        end
        if op == "~" then return found else return not found end
    end
    return false
end

-- ---------------------------------------------------------------------------
-- Resolve the pet index a predicate targets: explicit selector index, else the
-- owner's active pet. Selectors like (#2) mean index 2.
-- ---------------------------------------------------------------------------
local function resolvePetIndex(ctx, owner, sel)
    if sel and sel.index then return sel.index end
    if sel and sel.num and sel.num >= 1 and sel.num <= 3 then return sel.num end
    return ctx.activeIndex(owner)
end

-- The opponent owner ("self" <-> "enemy").
local function foe(owner) return owner == "enemy" and "self" or "enemy" end

-- ---------------------------------------------------------------------------
-- Property readers. Each returns a value (number/bool/string). Keyed by the
-- normalized property path (lowercase, dot-joined sans the param). The reader
-- gets (ctx, owner, idx, param) where param is a parsed spec for props that
-- take one (aura/ability/collected/is).
-- ---------------------------------------------------------------------------
local READERS = {}
local function reader(path, fn) READERS[path] = fn end

reader("dead", function(ctx, o, i) return ctx.dead(o, i) and true or false end)
reader("exists", function(ctx, o, i) return ctx.exists(o, i) and true or false end)
reader("active", function(ctx, o, i) return ctx.activeIndex(o) == i end)
reader("played", function(ctx, o, i) return ctx.played(o, i) and true or false end)
reader("hp", function(ctx, o, i) return ctx.health(o, i) or 0 end)
reader("power", function(ctx, o, i) return ctx.power(o, i) or 0 end)
reader("speed", function(ctx, o, i) return ctx.speed(o, i) or 0 end)
reader("level", function(ctx, o, i) return ctx.level(o, i) or 0 end)
reader("type", function(ctx, o, i) return ctx.petType(o, i) or 0 end)
reader("quality", function(ctx, o, i) return ctx.quality(o, i) or 0 end)
reader("id", function(ctx, o, i) return ctx.speciesID(o, i) or 0 end)

reader("hpp", function(ctx, o, i)
    local mx = ctx.maxHealth(o, i) or 0
    if mx <= 0 then return 0 end
    return 100 * (ctx.health(o, i) or 0) / mx
end)
reader("hp.full", function(ctx, o, i)
    local mx = ctx.maxHealth(o, i) or 0
    return mx > 0 and (ctx.health(o, i) or 0) >= mx
end)
reader("hp.low", function(ctx, o, i) -- lower HP than the opposing active pet
    local fo = foe(o); local fi = ctx.activeIndex(fo)
    return (ctx.health(o, i) or 0) < (ctx.health(fo, fi) or 0)
end)
reader("hp.high", function(ctx, o, i)
    local fo = foe(o); local fi = ctx.activeIndex(fo)
    return (ctx.health(o, i) or 0) > (ctx.health(fo, fi) or 0)
end)
reader("hp.diff", function(ctx, o, i)
    local fo = foe(o); local fi = ctx.activeIndex(fo)
    return (ctx.health(o, i) or 0) - (ctx.health(fo, fi) or 0)
end)
reader("hpp.diff", function(ctx, o, i)
    local function pct(ow, ix)
        local mx = ctx.maxHealth(ow, ix) or 0
        if mx <= 0 then return 0 end
        return 100 * (ctx.health(ow, ix) or 0) / mx
    end
    local fo = foe(o)
    return pct(o, i) - pct(fo, ctx.activeIndex(fo))
end)
reader("speed.fast", function(ctx, o, i)
    local fo = foe(o); local fi = ctx.activeIndex(fo)
    return (ctx.speed(o, i) or 0) > (ctx.speed(fo, fi) or 0)
end)
reader("speed.slow", function(ctx, o, i)
    local fo = foe(o); local fi = ctx.activeIndex(fo)
    return (ctx.speed(o, i) or 0) < (ctx.speed(fo, fi) or 0)
end)
reader("level.max", function(ctx, o, i) return (ctx.level(o, i) or 0) >= 25 end)

reader("aura.exists", function(ctx, o, i, p)
    local exists = ctx.aura(o, i, p); return exists and true or false
end)
reader("aura.duration", function(ctx, o, i, p)
    local _, dur = ctx.aura(o, i, p); return dur or 0
end)

reader("ability.usable", function(ctx, o, i, p)
    local a = ctx.ability(o, i, p); return a and a.usable and true or false
end)
reader("ability.duration", function(ctx, o, i, p)
    local a = ctx.ability(o, i, p); return (a and a.cooldown) or 0
end)
reader("ability.type", function(ctx, o, i, p)
    local a = ctx.ability(o, i, p); return (a and a.atkType) or 0
end)
reader("ability.strong", function(ctx, o, i, p)
    local a = ctx.ability(o, i, p)
    if not (a and a.atkType and ctx.attackModifier) then return false end
    local fo = foe(o)
    return ctx.attackModifier(a.atkType, ctx.petType(fo, ctx.activeIndex(fo)) or 0) > 1
end)
reader("ability.weak", function(ctx, o, i, p)
    local a = ctx.ability(o, i, p)
    if not (a and a.atkType and ctx.attackModifier) then return false end
    local fo = foe(o)
    return ctx.attackModifier(a.atkType, ctx.petType(fo, ctx.activeIndex(fo)) or 0) < 1
end)

-- Owner-less / global properties (owner is ignored).
reader("weather", function(ctx) local id = ctx.weather(); return (id or 0) ~= 0 end)
reader("weather.exists", function(ctx) local id = ctx.weather(); return (id or 0) ~= 0 end)
reader("weather.duration", function(ctx) local _, d = ctx.weather(); return d or 0 end)
reader("round", function(ctx) return ctx.round() or 0 end)
reader("trap", function(ctx) return ctx.trapAvailable() and true or false end)
reader("collected.count", function(ctx, o, i, p)
    if not ctx.collected then return 0 end
    local c = ctx.collected(p); return c or 0
end)
reader("collected.max", function(ctx, o, i, p)
    if not ctx.collected then return 0 end
    local _, m = ctx.collected(p); return m or 0
end)
-- "collected" bare -> count > 0
reader("collected", function(ctx, o, i, p)
    if not ctx.collected then return false end
    local c = ctx.collected(p); return (c or 0) > 0
end)

-- ---------------------------------------------------------------------------
-- Compile one predicate string -> function(ctx) -> bool.
-- Forms:
--   [!]owner[(sel)].prop[(param)][.sub]  [op value]
--   round op N | trap | weather[.sub] op ...   (owner optional/ignored)
-- ---------------------------------------------------------------------------
local OPS = { "==", "!=", ">=", "<=", "!~", "=", ">", "<", "~" }

local function splitOp(s)
    -- find the first top-level operator; return lhs, op, rhs (op may be nil)
    local depth = 0
    for i = 1, #s do
        local c = s:sub(i, i)
        if c == "(" or c == "[" then depth = depth + 1
        elseif c == ")" or c == "]" then depth = depth - 1
        elseif depth == 0 then
            for _, op in ipairs(OPS) do
                if s:sub(i, i + #op - 1) == op then
                    -- avoid matching '=' inside '==','>=', etc: OPS is ordered
                    return trim(s:sub(1, i - 1)), op, trim(s:sub(i + #op))
                end
            end
        end
    end
    return trim(s), nil, nil
end

-- Parse "owner(sel).a.b(param).c" left side into { owner, sel, path, param }.
local function parseLhs(lhs)
    local negate = false
    lhs = trim(lhs)
    if lhs:sub(1, 1) == "!" then negate = true; lhs = trim(lhs:sub(2)) end

    -- Pull a leading owner token, but ONLY when it is literally self/ally/enemy.
    -- (Otherwise "ability(#1).strong" would wrongly parse "ability" as the owner
    -- and "#1" as an owner selector.)
    local function isOwner(t) return t == "self" or t == "ally" or t == "enemy" end
    local owner = "self"
    local rest = lhs
    local sel = nil
    local ow1, sel1, tail1 = lhs:match("^(%a+)%s*%(([^)]*)%)%.(.+)$")
    local ow2, tail2 = lhs:match("^(%a+)%.(.+)$")
    if ow1 and isOwner(ow1) then
        owner = (ow1 == "enemy") and "enemy" or "self"
        sel = parseSpec(sel1)
        rest = tail1
    elseif ow2 and isOwner(ow2) then
        owner = (ow2 == "enemy") and "enemy" or "self"
        rest = tail2
    end -- else: no owner prefix (global prop like round/trap/weather)

    -- rest = "a" or "a.b" or "a(param).b"; extract an optional (param) on the
    -- FIRST segment, then normalize the dotted path.
    local param = nil
    local head, hp = rest:match("^([%w_]+)%s*%(([^)]*)%)(.*)$")
    if head then
        param = parseSpec(hp)
        rest = head .. (rest:match("%)(.*)$") or "")
    end
    -- Now build the dotted path (strip any remaining "(...)" groups defensively).
    rest = rest:gsub("%b()", "")
    local path = rest:gsub("^%.", ""):lower()

    return { negate = negate, owner = owner, sel = sel, path = path, param = param }
end

local function compilePredicate(str)
    str = trim(str)
    if str == "" then return function() return true end end
    local lhs, op, rhs = splitOp(str)
    local p = parseLhs(lhs)
    local fn = READERS[p.path]
    if not fn then
        -- Unknown predicate: fail closed (never fires the guarded action) but
        -- do not error, so an unfamiliar community script degrades gracefully.
        return function() return false end, ("unknown predicate: " .. p.path)
    end
    local rhsVal = rhs and coerceValue(rhs) or nil
    return function(ctx)
        local ok, val = pcall(function()
            local idx = resolvePetIndex(ctx, p.owner, p.sel)
            return fn(ctx, p.owner, idx, p.param)
        end)
        if not ok then return false end
        local result
        if op then
            result = applyOp(op, val, rhsVal)
        else
            -- boolean/truthiness test
            result = (val ~= nil and val ~= false and val ~= 0)
            if type(val) == "number" then result = val ~= 0 end
            if type(val) == "boolean" then result = val end
        end
        if p.negate then result = not result end
        return result
    end
end

-- Compile a guard "[ pred & pred & ... ]" (brackets optional) -> fn(ctx)->bool.
local function compileGuard(guard)
    guard = trim(guard or "")
    guard = guard:gsub("^%[", ""):gsub("%]$", "")
    guard = trim(guard)
    if guard == "" then return function() return true end end
    local parts = splitTopLevel(guard, "&")
    local preds = {}
    for _, part in ipairs(parts) do
        if trim(part) ~= "" then preds[#preds + 1] = compilePredicate(part) end
    end
    return function(ctx)
        for _, pr in ipairs(preds) do
            if not pr(ctx) then return false end
        end
        return true
    end
end

-- ---------------------------------------------------------------------------
-- Action parsing. actionPart is e.g. "use(#1)", "change(next)", "standby",
-- "quit", "catch", "ability(Moonfire:595)". Returns a descriptor builder
-- fn(ctx) -> { cmd=..., ... } (resolution of a name->slot is deferred to ctx
-- so the same script works regardless of ability ordering).
-- ---------------------------------------------------------------------------
local ACTION_ALIASES = { use = "use", ability = "use", change = "change",
    swap = "change", standby = "standby", pass = "standby", quit = "quit",
    forfeit = "quit", catch = "catch", trap = "catch", test = "test" }

local function compileAction(actionPart)
    actionPart = trim(actionPart)
    local name, argstr = actionPart:match("^([%w_%-]+)%s*%((.*)%)%s*$")
    if not name then name = actionPart; argstr = nil end
    local low = name:lower()

    if low == "--" or actionPart:sub(1, 2) == "--" then
        return function() return nil end, true -- comment: no-op
    end

    local cmd = ACTION_ALIASES[low]
    if not cmd then
        -- Unknown action -> no-op (degrade gracefully).
        return function() return nil end, ("unknown action: " .. name)
    end

    if cmd == "standby" then return function() return { cmd = "standby" } end end
    if cmd == "quit" then return function() return { cmd = "quit" } end end
    if cmd == "catch" then return function() return { cmd = "catch" } end end
    if cmd == "test" then
        return function() return { cmd = "test", text = argstr or "" } end
    end

    if cmd == "change" then
        local spec = parseSpec(argstr or "")
        return function(ctx)
            if spec.raw == "next" or (spec.name and spec.name:lower() == "next") then
                -- Next LIVING pet AFTER the active one, cyclically -- matches
                -- tdBattlePetScript's change(next): scan active+1, active+2, ...
                -- wrapping, so we advance to the next carry (and pick the OTHER
                -- of two when one is dead) instead of swapping back to an earlier
                -- pet.
                local n = ctx.numPets("self") or 0
                local active = ctx.activeIndex("self") or 0
                for step = 1, n do
                    local i = ((active - 1 + step) % n) + 1
                    if i ~= active and ctx.exists("self", i) and not ctx.dead("self", i) then
                        return { cmd = "change", index = i }
                    end
                end
                return nil
            end
            local i = spec.index or spec.num
            if not i and (spec.name or spec.id) and ctx.findPet then
                i = ctx.findPet("self", spec)
            end
            if i then return { cmd = "change", index = i } end
            return nil
        end
    end

    -- cmd == "use": resolve a slot 1..3 for the active pet via ctx.ability.
    local spec = parseSpec(argstr or "")
    return function(ctx)
        local i = ctx.activeIndex("self")
        local a = ctx.ability("self", i, spec)
        if a and a.slot then
            -- Only issue a USABLE ability. If it's on cooldown/locked, FALL
            -- THROUGH (return nil) so the interpreter evaluates the next line --
            -- exactly how tdBattlePetScript's use() behaves (an unusable ability
            -- "fails" and the next scripted line is tried). Returning an
            -- unusable descriptor here made Program:Run stop on it, Execute
            -- no-op it, and the turn jam (only the first attack ever fired).
            if a.usable == false then return nil end
            return { cmd = "use", slot = a.slot }
        end
        -- fall back to the raw index if given
        if spec.index then return { cmd = "use", slot = spec.index } end
        return nil
    end
end

-- ---------------------------------------------------------------------------
-- Line compiler: produces a flat list of nodes. `if [guard] ... endif` blocks
-- are folded so the block guard AND-composes onto each inner line's own guard.
-- Node = { guard = fn(ctx)->bool, action = fn(ctx)->descriptor|nil, src = str }.
-- ---------------------------------------------------------------------------
local function compileLines(code)
    local nodes, warnings = {}, {}
    -- guard stack for nested if/endif
    local stack = {}  -- list of guard fns currently in scope

    local function currentGuard()
        if #stack == 0 then return nil end
        -- Snapshot the guards currently in scope: `stack` is mutated as blocks
        -- close, so the returned closure must capture a COPY, not the live table.
        local gs = {}
        for i = 1, #stack do gs[i] = stack[i] end
        return function(ctx)
            for _, g in ipairs(gs) do if not g(ctx) then return false end end
            return true
        end
    end

    for rawline in (code .. "\n"):gmatch("([^\n]*)\n") do
        local line = trim(rawline)
        -- strip full-line comments
        if line ~= "" and line:sub(1, 2) ~= "--" then
            local low = line:lower()
            local ifguard = line:match("^[Ii][Ff]%s*(%b[])%s*$")
            if ifguard then
                stack[#stack + 1] = compileGuard(ifguard)
            elseif low == "endif" or low == "end" then
                if #stack > 0 then stack[#stack] = nil end
            else
                -- split trailing [guard] off the action
                local actionPart, guardPart = line, nil
                local a, g = line:match("^(.-)%s*(%b[])%s*$")
                if a then actionPart, guardPart = a, g end
                local actionFn, aWarn = compileAction(actionPart)
                if aWarn then warnings[#warnings + 1] = aWarn end
                local ownGuard = compileGuard(guardPart)
                local blockGuard = currentGuard()
                local guard
                if blockGuard then
                    guard = function(ctx) return blockGuard(ctx) and ownGuard(ctx) end
                else
                    guard = ownGuard
                end
                nodes[#nodes + 1] = { guard = guard, action = actionFn, src = line }
            end
        end
    end
    return nodes, warnings
end

-- ---------------------------------------------------------------------------
-- Compiled program object.
-- ---------------------------------------------------------------------------
local Program = {}
Program.__index = Program

-- Run one turn: walk nodes top->bottom, run the first whose guard passes and
-- whose action yields a non-nil descriptor. Returns the descriptor or nil.
-- `test`/comment nodes evaluate but yield nil, so evaluation continues past
-- them (matching PBS advice that `test` be a passive last line).
function Program:Run(ctx)
    for _, node in ipairs(self.nodes) do
        local ok, pass = pcall(node.guard, ctx)
        if ok and pass then
            local ok2, desc = pcall(node.action, ctx)
            if ok2 and desc ~= nil then
                desc.src = node.src
                return desc
            end
        end
    end
    return nil
end

function Program:Warnings() return self.warnings end
function Program:IsEmpty() return #self.nodes == 0 end

-- Public: compile a script string into a Program.
function Script.Compile(code)
    local nodes, warnings = compileLines(code or "")
    return setmetatable({ nodes = nodes, warnings = warnings }, Program)
end

-- Public: expose enums + a raw predicate compiler for reuse/tests.
Script.PET_TYPE = PET_TYPE
Script.QUALITY = QUALITY
Script.CompilePredicate = compilePredicate

AA.PBScript = Script
return Script
