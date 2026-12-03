-- aa/systems/grind_logic.lua -- AA.GrindLogic, the PURE half of Grinding v1.
--
-- docs/superpowers/specs/2026-10-21-grinding-v1-design.md. No client reads, no
-- config, no clock: every input is handed in, so tools/test_grind_logic.lua
-- runs it offline. The runtime is aa/systems/grind_mode.lua.
--
-- A NIL IS A QUESTION. Every function here treats an unreadable fact as "no":
-- a mob whose level, reaction, classification or creature type could not be
-- read is not a pull target (anything that attacks us is still fought --
-- that is the quest engine's _doDefend, which never asks this filter).
local Host, AA = ...

local G = {}
if type(AA) == "table" then AA.GrindLogic = G end

-- Creature types this client names (UnitCreatureType, English). The panel
-- offers these; the default is all but Critter (owner, 2026-10-21).
G.CREATURE_TYPES = { "Beast", "Humanoid", "Undead", "Demon", "Dragonkin", "Elemental",
                     "Giant", "Mechanical", "Not specified", "Totem", "Critter" }

-- === UnitCreatureType ANSWERS IN THE CLIENT'S LANGUAGE ====================
--
-- Bug #92 (2026-11-21): a deDE tester's Grind Current Area found "no valid mobs"
-- in a cemetery full of undead -- UnitCreatureType said "Untoter", and every key
-- above is English. CanonType maps the client's word back to the English one by
-- creature-type ID: C_CreatureInfo.GetCreatureTypeInfo(id).name is the client's
-- localised word (measured on Forever 2026-11-21: present, enUS answers match
-- this table), and the IDs and English names are CreatureType.db2
-- (AANav-data game-data/wowf/build_70532/creatures/creaturetype.csv). A word the
-- client does not list, or a client without the API, comes back unchanged.
G.TYPE_BY_ID = { [1] = "Beast", [2] = "Dragonkin", [3] = "Demon", [4] = "Elemental", [5] = "Giant",
                 [6] = "Undead", [7] = "Humanoid", [8] = "Critter", [9] = "Mechanical",
                 [10] = "Not specified", [11] = "Totem", [12] = "Non-combat Pet", [14] = "Wild Pet" }

local aliases
local function buildAliases()
    local map = {}
    pcall(function()
        local CI = C_CreatureInfo
        if type(CI) ~= "table" or type(CI.GetCreatureTypeInfo) ~= "function" then return end
        for id, en in pairs(G.TYPE_BY_ID) do
            local ok, info = pcall(CI.GetCreatureTypeInfo, id)
            local name = ok and type(info) == "table" and info.name
            if type(name) == "string" and name ~= "" then map[name] = en end
        end
    end)
    return map
end

function G.CanonType(t)
    if type(t) ~= "string" then return t end
    if not aliases then aliases = buildAliases() end
    return aliases[t] or t
end
if type(AA) == "table" then AA.CanonCreatureType = G.CanonType end

function G.Defaults()
    local types = {}
    for _, t in ipairs(G.CREATURE_TYPES) do
        if t ~= "Critter" then types[t] = true end
    end
    return {
        neutral = true, grey = false, below = 3, above = 2,
        skipElites = true, prioRares = true, types = types,
        allow = {}, block = {}, leash = 60, rangedBonus = 15,
        ladder = {},
    }
end

-- ------------------------------------------------------------- ranged leash

-- Tester: "increase the range it selects targets, currently it's running into melee as a ranged
-- class while grinding". A ranged class opens from 25-30 yd, so a mob that melee would have to
-- close on can be pulled from well outside the leash circle. The leash a RANGED character grinds
-- with is the setting plus the ranged bonus (grinding.ranged_bonus, default 15 yd, 0 = off),
-- capped at 200. Pure; `ranged` is QuestMover:Mode() == "ranged" (the repo's own classifier).
-- Anything but a definite `true` is melee: a nil is a question, and the answer for a question is
-- the old, smaller circle.
G.RANGED_BONUS_MAX = 60
G.LEASH_MAX = 200
function G.EffectiveLeash(leash, bonus, ranged)
    local l = tonumber(leash) or 60
    if ranged ~= true then return l end
    local b = tonumber(bonus)
    if b == nil then b = 15 end
    if b < 0 then b = 0 elseif b > G.RANGED_BONUS_MAX then b = G.RANGED_BONUS_MAX end
    local out = l + b
    if out > G.LEASH_MAX then out = G.LEASH_MAX end
    return out
end

-- ------------------------------------------------------------- the filter

-- The highest mob level that is grey to a player of `L` (classic's own
-- table). A mob AT or BELOW this level gives no experience.
function G.GreyLevel(L)
    L = tonumber(L)
    if not L then return nil end
    L = math.floor(L)
    if L <= 5 then return 0 end
    if L <= 39 then return L - 5 - math.floor(L / 10) end
    if L <= 59 then return L - 1 - math.floor(L / 5) end
    return L - 9
end

function G.IsRare(facts)
    local c = type(facts) == "table" and facts.classification
    return c == "rare" or c == "rareelite"
end

local ELITE = { elite = true, rareelite = true, worldboss = true }

-- One list entry against a mob: true (it is this mob), false (it is not), or
-- nil (could not tell: the entry names an id and the mob's id is unreadable,
-- with no name to fall back on). An entry with an id is matched by id; one
-- without, by name, case-insensitive and EXACT.
local function entryHit(e, facts)
    if type(e) ~= "table" then return false end
    local id = tonumber(e.id)
    if id and type(facts.id) == "number" then return facts.id == id end
    local nm = type(e.name) == "string" and e.name ~= "" and e.name:lower() or nil
    if nm then
        if type(facts.name) ~= "string" then return nil end
        return facts.name:lower() == nm
    end
    if id then return nil end
    return false
end

local function listHit(list, facts)
    local unknown = false
    for _, e in ipairs(type(list) == "table" and list or {}) do
        local h = entryHit(e, facts)
        if h == true then return true end
        if h == nil then unknown = true end
    end
    if unknown then return nil end
    return false
end

-- facts = { name, id, level, playerLevel, reaction, classification, ctype };
-- any field may be nil. -> ok, why. Order (spec D4): block, allow, reaction,
-- grey, window, elite, type.
function G.Accept(facts, cfg)
    if type(facts) ~= "table" then return false, "no facts" end
    cfg = cfg or G.Defaults()
    local b = listHit(cfg.block, facts)
    if b ~= false then return false, b and "on the block list" or "block list: could not tell" end
    if type(cfg.allow) == "table" and #cfg.allow > 0 then
        -- A non-empty allow list is the ONLY set pulled (owner ruling 2).
        if listHit(cfg.allow, facts) ~= true then return false, "not on the allow list" end
    end
    local r = tonumber(facts.reaction)
    if not r then return false, "reaction unreadable" end
    if r >= 5 then return false, "friendly" end
    if r == 4 and not cfg.neutral then return false, "neutral" end
    local L, ml = tonumber(facts.playerLevel), tonumber(facts.level)
    if not L then return false, "our level unreadable" end
    if not ml or ml < 1 then return false, "level unreadable" end
    -- AN EXPLICIT LEVEL RANGE (cfg.minLevel / cfg.maxLevel, Grind Current Area; 0 or nil = that end is
    -- open) is the user's own word for what to pull, so it REPLACES the window around our level and the
    -- grey rule: they asked for exactly these levels.
    local lo, hi = tonumber(cfg.minLevel) or 0, tonumber(cfg.maxLevel) or 0
    if lo > 0 or hi > 0 then
        if lo > 0 and ml < lo then return false, "below the level range" end
        if hi > 0 and ml > hi then return false, "above the level range" end
    else
        if not cfg.grey and ml <= G.GreyLevel(L) then return false, "grey" end
        local below, above = tonumber(cfg.below) or 3, tonumber(cfg.above) or 2
        if ml < L - below or ml > L + above then return false, "outside the level window" end
    end
    local c = facts.classification
    if type(c) ~= "string" or c == "" then return false, "classification unreadable" end
    if cfg.skipElites and ELITE[c] then return false, "elite" end
    local t = facts.ctype
    if type(t) ~= "string" or t == "" then return false, "creature type unreadable" end
    if type(cfg.types) ~= "table" or not cfg.types[t] then return false, "creature type " .. t end
    return true
end

-- ------------------------------------------------------------- the cursor

local function pxy(p)
    if type(p) ~= "table" then return nil end
    return tonumber(p.x or p[1]), tonumber(p.y or p[2])
end

-- Index of the route point nearest (x, y), or nil.
function G.Nearest(points, x, y)
    x, y = tonumber(x), tonumber(y)
    if not (x and y) or type(points) ~= "table" then return nil end
    local best, bd
    for i = 1, #points do
        local px, py = pxy(points[i])
        if px and py then
            local d = (px - x) ^ 2 + (py - y) ^ 2
            if not bd or d < bd then best, bd = i, d end
        end
    end
    return best
end

-- The next waypoint. A loop route wraps; an open one ping-pongs, `dir` being
-- +1 / -1. -> i, dir.
function G.NextIndex(i, n, loop, dir)
    i, n = tonumber(i) or 1, tonumber(n) or 0
    dir = (dir == -1) and -1 or 1
    if n <= 1 then return 1, dir end
    if loop ~= false then return i % n + 1, 1 end
    local j = i + dir
    if j > n then dir = -1; j = n - 1
    elseif j < 1 then dir = 1; j = 2 end
    return j, dir
end

-- Where to rejoin the route after a fight took us off it (owner, 2026-11-23:
-- going back to the point the mob was seen from "runs back and forth after
-- every kill"). The point nearest (x, y) among the cursor and the points AHEAD
-- of it -- up to half the route, so a route that crosses itself does not jump
-- to its far side, and never behind the cursor, so the sequence is not walked
-- twice. When we already stand past that point along its leg to the next one,
-- the next one: no step back. -> i, dir (the cursor itself on bad input).
function G.Rejoin(points, cursor, dir, loop, x, y)
    cursor = tonumber(cursor) or 1
    dir = (dir == -1) and -1 or 1
    x, y = tonumber(x), tonumber(y)
    local n = type(points) == "table" and #points or 0
    if n < 2 or not (x and y) or cursor < 1 or cursor > n then return cursor, dir end
    local best, bestDir, bd = cursor, dir, nil
    local i, d = cursor, dir
    for _ = 0, math.floor(n / 2) do
        local px, py = pxy(points[i])
        if px and py then
            local dd = (px - x) ^ 2 + (py - y) ^ 2
            if not bd or dd < bd then best, bestDir, bd = i, d, dd end
        end
        i, d = G.NextIndex(i, n, loop, d)
    end
    local ax, ay = pxy(points[best])
    local ni, nd = G.NextIndex(best, n, loop, bestDir)
    local bx, by = pxy(points[ni])
    if ax and bx and ((x - ax) * (bx - ax) + (y - ay) * (by - ay)) > 0 then
        return ni, nd
    end
    return best, bestDir
end

-- ------------------------------------------------------------- blacklist circles
-- A circle is { x, y, z, r, label }. 2D distance plus a 15 yd vertical gate, so
-- a circle on a cliff top does not claim the cave floor beneath it.
G.CIRCLE_Z = 15

-- The first circle holding (x, y, z) (r grown by `pad`), or nil.
function G.InCircle(circles, x, y, z, pad)
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not (x and y and z) or type(circles) ~= "table" then return nil end
    pad = tonumber(pad) or 0
    for i = 1, #circles do
        local c = circles[i]
        local r = c and tonumber(c.r)
        if r and tonumber(c.x) and tonumber(c.y) then
            local cz = tonumber(c.z) or z
            if math.abs(z - cz) <= G.CIRCLE_Z then
                local dx, dy = x - c.x, y - c.y
                local rr = r + pad
                if dx * dx + dy * dy <= rr * rr then return c end
            end
        end
    end
    return nil
end

-- InCircle, but an unreadable z is not "clear": with no z the circle is tested
-- in 2D alone (the z gate is skipped), so nil never reads as a definite no.
local function holds(circles, x, y, z)
    if tonumber(z) then return G.InCircle(circles, x, y, z) end
    if type(circles) ~= "table" then return nil end
    for k = 1, #circles do
        local c = circles[k]
        if c and G.InCircle(circles, x, y, tonumber(c.z) or 0) == c then return c end
    end
    return nil
end

-- First route point index at or after `from`, stepping like NextIndex but
-- forward only, that no circle covers. nil if none in one pass.
function G.NextOutside(points, from, dir, loop, circles)
    if type(points) ~= "table" then return nil end
    local n = #points
    if n == 0 then return nil end
    local i = tonumber(from) or 1
    if i < 1 or i > n then return nil end
    dir = (dir == -1) and -1 or 1
    local z = nil
    -- forward only: an open route walked backwards (dir -1) checks `from`
    -- itself and nothing behind it.
    if loop == false and dir == -1 then n = 1 end
    for _ = 1, n do
        local px, py = pxy(points[i])
        if px and py then
            local p = points[i]
            z = tonumber(p.z or p[3])
            local hit = holds(circles, px, py, z)
            if not hit then return i end
        end
        local j, nd = G.NextIndex(i, n, loop, dir)
        if loop == false and (nd ~= dir or (dir == 1 and j <= i) or (dir == -1 and j >= i)) then
            return nil
        end
        i, dir = j, nd
    end
    return nil
end

-- Where to stand to be clear of every circle holding (x, y, z): the nearest
-- point on the edge of the circle it is in, just outside (r + 2), pushed on
-- out of any circle it lands in. -> ox, oy (the position itself if clear).
function G.NearestOutside(circles, x, y, z)
    x, y = tonumber(x), tonumber(y)
    if not (x and y) then return x, y end
    local n = type(circles) == "table" and #circles or 0
    for _ = 1, n + 1 do
        local c = holds(circles, x, y, z)
        if not c then return x, y end
        local dx, dy = x - c.x, y - c.y
        local d = math.sqrt(dx * dx + dy * dy)
        if d < 0.001 then dx, dy, d = 1, 0, 1 end
        local k = (c.r + 2) / d
        x, y = c.x + dx * k, c.y + dy * k
    end
    -- overlapping circles can bounce the push back and forth: walk straight
    -- away from the middle of the ones still holding us until clear.
    local sx, sy, m = 0, 0, 0
    for i = 1, n do
        local c = circles[i]
        if c and holds({ c }, x, y, z) then sx, sy, m = sx + c.x, sy + c.y, m + 1 end
    end
    if m > 0 then
        local dx, dy = x - sx / m, y - sy / m
        local d = math.sqrt(dx * dx + dy * dy)
        if d < 0.001 then dx, dy, d = 1, 0, 1 end
        for _ = 1, 200 do
            if not holds(circles, x, y, z) then break end
            x, y = x + dx / d * 2, y + dy / d * 2
        end
    end
    return x, y
end

-- ------------------------------------------------------------- town trips
--
-- OWNER RULINGS 2026-10-21 (spec, top). The trip itself is the quest engine's
-- existing vendor gate -- grinding adds no bag or durability threshold. What
-- grinding adds is WHERE: the route's slots.

-- The stops that ride along BEFORE the merchant, in order. Mailbox first, then
-- the bank, so nothing mailed or banked can be sold first. A stop exists only
-- with its route slot set: grinding never goes looking for the nearest
-- mailbox or banker (rulings 1 and 3).
-- facts = { slots, mailOn, recipientOk, mailItems, gold, bankItems }; an
-- unreadable count is "nothing to do", never "something".
function G.PreStops(facts)
    local out = {}
    if type(facts) ~= "table" then return out end
    local slots = type(facts.slots) == "table" and facts.slots or {}
    local mailN, gold = tonumber(facts.mailItems), tonumber(facts.gold)
    if slots.mailbox and facts.mailOn == true and facts.recipientOk == true
        and ((mailN and mailN > 0) or (gold and gold > 0)) then
        out[#out + 1] = { kind = "mailbox", slot = slots.mailbox }
    end
    local bankN = tonumber(facts.bankItems)
    if slots.bank and bankN and bankN > 0 then
        out[#out + 1] = { kind = "bank", slot = slots.bank }
    end
    return out
end

-- The route's NPC for one of the vendor gate's presets, and the
-- AA.Interact.TARGETS key to open it with -- or nil, which leaves the gate's
-- own nearest-NPC behaviour (ruling 4). A repairer also buys, so a vendor
-- errand takes the Repair slot when no Vendor slot is set; a repair errand
-- never takes a Vendor slot (it may not repair). A buy-only food / ammo
-- errand takes the Vendor slot only when `stocks(slot, preset)` says that NPC
-- has been SEEN to stock it -- otherwise the gate's search for a merchant who
-- does stock it runs, which is the "bowyer for bread" fix (quest_engine).
function G.VendorSlot(preset, slots, stocks)
    slots = type(slots) == "table" and slots or {}
    if preset == "repair" then
        if slots.repair then return slots.repair, "repair" end
        return nil
    end
    if preset == "vendor" then
        if slots.vendor then return slots.vendor, "vendor" end
        if slots.repair then return slots.repair, "vendor" end
        return nil
    end
    -- The route's own Ammo Vendor slot is the owner's say-so that it sells ammo:
    -- no stock record needed.
    if preset == "ammovendor" and slots.ammo then return slots.ammo, preset end
    -- Likewise the Innkeeper slot is the route's food and drink stop.
    if preset == "foodvendor" and slots.innkeeper then return slots.innkeeper, preset end
    if preset == "foodvendor" or preset == "ammovendor" then
        if slots.vendor and type(stocks) == "function" then
            local okS, yes = pcall(stocks, slots.vendor, preset)
            if okS and yes == true then return slots.vendor, preset end
        end
        return nil
    end
    return nil
end

local CLASS_TRADE = 7
local CLASS_QUEST, CLASS_KEY = 12, 13
local DEFAULT_NEVER = { [6948] = true }

local function neverIds()
    local D = type(AA) == "table" and AA.Destroying
    if D and type(D.SACRIFICE_NEVER_IDS) == "table" then return D.SACRIFICE_NEVER_IDS end
    return DEFAULT_NEVER
end

-- The anti-goal vetoes shared by mail and bank. nil = no veto, else why.
-- `it` is a Destroying._readSlot shape. An unreadable id, bound flag or quest
-- flag is a veto: it can be asked again next trip.
local function veto(it)
    if type(it) ~= "table" or type(it.id) ~= "number" then return "unreadable id" end
    if it.locked ~= false then return "locked or unreadable" end
    if it.bound ~= false then return "bound or unreadable" end
    if it.quest ~= false then return "quest item or unreadable" end
    if type(it.questID) == "number" and it.questID > 0 then return "quest item" end
    if it.classID == CLASS_QUEST or it.classID == CLASS_KEY then return "quest item" end
    if neverIds()[it.id] or DEFAULT_NEVER[it.id] then return "hearthstone / profession tool" end
    return nil
end
G._veto = veto

-- Settings > Inventory's Mail Items (`whitelist`, {[id]=true}) after the
-- vetoes -> {[id]=true} for AA.Mailer.
function G.MailPick(items, whitelist)
    local out = {}
    if type(whitelist) ~= "table" then return out end
    for _, it in ipairs(type(items) == "table" and items or {}) do
        if not veto(it) and whitelist[it.id] == true then out[it.id] = true end
    end
    return out
end

-- Ruling 3's fixed deposit set: Trade Goods (class 7, which holds Cloth),
-- after the vetoes. Food/drink (class 0), ammo (class 6) and gear are not
-- class 7, so the class test is the whole allow side; an unreadable class
-- is not 7. -> array of { bag, slot, id }.
function G.BankPick(items)
    local out = {}
    for _, it in ipairs(type(items) == "table" and items or {}) do
        if not veto(it) and it.classID == CLASS_TRADE then
            out[#out + 1] = { bag = it.bag, slot = it.slot, id = it.id }
        end
    end
    return out
end

-- Copper to attach: what is above the keep, less the postage. 0 whenever any
-- input is unreadable -- a nil is never a zero balance to spend from.
function G.MoneyToSend(money, keepCopper, postageCopper)
    money, keepCopper, postageCopper = tonumber(money), tonumber(keepCopper), tonumber(postageCopper)
    if not (money and keepCopper and postageCopper) then return 0 end
    if money <= 0 or keepCopper < 0 or postageCopper < 0 then return 0 end
    local n = math.floor(money - keepCopper - postageCopper)
    if n <= 0 then return 0 end
    return n
end

-- ------------------------------------------------------------- stops / ladder

-- The highest level an until-level may name (classic's cap). Not a default:
-- every until-level is the user's, this only clamps a typo.
G.MAX_LEVEL = 60

-- s = { ladderDone }. -> "ladder finished" or nil.
-- GRINDING'S ONLY STOP OF ITS OWN (owner, 2026-10-21): "we already have all
-- this in settings". Stop at level, a time limit and a death limit are
-- Settings > Safety's (aa/systems/safety.lua: stop_level, max_runtime_min,
-- max_deaths), which tick on AA.running whatever script runs. Extra arguments
-- (the old cfg and clock) are ignored.
function G.StopReason(s)
    if type(s) ~= "table" then return nil end
    if s.ladderDone == true then return "ladder finished" end
    return nil
end

-- THE LADDER IS AN ORDERED LIST OF GRINDING ROUTES (owner, 2026-10-21: "grind
-- each route until its level, then move to the next"). A step is
-- { target = route key, untilLevel = L }: "grind <target> UNTIL level L".
-- untilLevel 0 (blank) = keep going forever. A blank target is kept (the
-- panel row is being filled in): entering it switches nothing.
--
-- SCRIPT STEPS ARE GONE (same day: "only show grinding scripts in this
-- dropdown"). A saved step of kind "script" is dropped on read; a saved route
-- step is kept, its old `kind` field ignored.

local function untilOf(r)
    local u = type(r) == "table" and tonumber(r.untilLevel) or nil
    if not u or u <= 0 then return 0 end
    u = math.floor(u)
    if u > G.MAX_LEVEL then u = G.MAX_LEVEL end
    return u
end

-- Saved steps, cleaned. A row that is not a table, or a script step, is
-- dropped; anything else is coerced, never thrown on.
function G.LadderSteps(raw)
    local out = {}
    for _, r in ipairs(type(raw) == "table" and raw or {}) do
        if type(r) == "table" and r.kind ~= "script" then
            out[#out + 1] = {
                target = type(r.target) == "string" and r.target or "",
                untilLevel = untilOf(r),
            }
        end
    end
    return out
end

-- The step to run on start: the FIRST whose until-level is above ours.
-- -> i, or nil + "unknown" (level unreadable: ask again), "empty" (no
-- steps) or "finished" (every until-level is at or below ours).
function G.LadderStart(steps, level)
    level = tonumber(level)
    if not level then return nil, "unknown" end
    if type(steps) ~= "table" or #steps == 0 then return nil, "empty" end
    for i, r in ipairs(steps) do
        if type(r) == "table" then
            local u = untilOf(r)
            if u == 0 or u > level then return i end
        end
    end
    return nil, "finished"
end

-- On step `cur`: has its until-level been reached? -> cur + 1 (the NEXT step
-- only -- never a skip ahead, never back), "finished" (it was the last), or
-- nil (stay; also for an unreadable level or a step that does not exist).
function G.LadderAdvance(steps, cur, level)
    level, cur = tonumber(level), tonumber(cur)
    if not (level and cur) or type(steps) ~= "table" then return nil end
    local r = steps[cur]
    if type(r) ~= "table" then return nil end
    local u = untilOf(r)
    if u == 0 or level < u then return nil end
    if steps[cur + 1] ~= nil then return cur + 1 end
    return "finished"
end

-- The old ladder, { level, kind, target } = "AT level X switch to target",
-- as steps. Sorted by level (two rules at one level: the later one, which is
-- the one that fired). `priorRoute`, the route selected before the first
-- rule, becomes step 1 until that rule's level; each rule's target runs until
-- the next rule's level; the last one has none. A SCRIPT rule is dropped once
-- the levels are laid out, so the route before it runs until the level it
-- would have switched at and the ladder finishes there. Best effort: a
-- malformed rule is dropped.
function G.LadderMigrate(rules, priorRoute)
    local byLevel, levels = {}, {}
    for _, r in ipairs(type(rules) == "table" and rules or {}) do
        local lv = type(r) == "table" and tonumber(r.level) or nil
        if lv and lv >= 1 and type(r.target) == "string" and r.target ~= ""
            and (r.kind == "route" or r.kind == "script") then
            lv = math.floor(lv)
            if not byLevel[lv] then levels[#levels + 1] = lv end
            byLevel[lv] = r
        end
    end
    table.sort(levels)
    local out = {}
    if #levels == 0 then return out end
    if type(priorRoute) == "string" and priorRoute ~= "" and priorRoute ~= "none" then
        out[1] = { kind = "route", target = priorRoute, untilLevel = untilOf({ untilLevel = levels[1] }) }
    end
    for i, lv in ipairs(levels) do
        local r = byLevel[lv]
        out[#out + 1] = { kind = r.kind, target = r.target,
                          untilLevel = untilOf({ untilLevel = levels[i + 1] }) }
    end
    return G.LadderSteps(out)
end

-- ------------------------------------------------------------- the settings
--
-- The Grinding settings (every grinding.* key, spec D4) as one GrindLogic cfg
-- table. ONE reader for both scripts that grind: Grinding (aa/scripts/
-- grinding.lua, Grind.Cfg adds its ladder) and Grind Current Area (aa/scripts/
-- grind-current-area.lua), so "what to pull" is the same answer in both.
-- `get(key, default)` reads the config (a function, so this stays testable
-- without AA.Config). The ladder is NOT read here: c.ladder = {}.
do
    local function bool(v, def)
        if v == true or v == false then return v end
        return def
    end
    local function clampNum(v, def, lo, hi)
        v = tonumber(v) or def
        if lo and v < lo then v = lo end
        if hi and v > hi then v = hi end
        return v
    end
    local function mobList(list)
        local out = {}
        for _, e in ipairs(type(list) == "table" and list or {}) do
            if type(e) == "table" then
                local id = tonumber(e.id)
                local name = type(e.name) == "string" and e.name ~= "" and e.name or nil
                if id or name then out[#out + 1] = { id = id, name = name } end
            end
        end
        return out
    end

    function G.ReadSettings(get)
        local function cfgGet(k, d)
            local v
            pcall(function() v = get(k, d) end)
            if v == nil then return d end
            return v
        end
        local d = G.Defaults()
        local c = {}
        c.neutral = bool(cfgGet("grinding.neutral"), d.neutral)
        c.grey = bool(cfgGet("grinding.grey"), d.grey)
        c.below = clampNum(cfgGet("grinding.lvl_below"), d.below or 3, 0, 10)
        c.above = clampNum(cfgGet("grinding.lvl_above"), d.above or 2, 0, 10)
        c.skipElites = bool(cfgGet("grinding.skip_elites"), d.skipElites)
        c.prioRares = bool(cfgGet("grinding.prio_rares"), d.prioRares)
        -- A missing type reads as the default; a stored false switches it off.
        c.types = {}
        for k, v in pairs(d.types or {}) do c.types[k] = v end
        local stored = cfgGet("grinding.types")
        if type(stored) == "table" then
            for k, v in pairs(stored) do
                if type(k) == "string" then c.types[k] = (v == true) or nil end
            end
        end
        c.allow = mobList(cfgGet("grinding.allow"))
        c.block = mobList(cfgGet("grinding.block"))
        -- ALL MOBS (grinding.targets_mode = "all", default "filters" = as before):
        -- pull any attackable hostile mob, not only the listed ones. The allow
        -- list and the creature-type ticks stop narrowing the pull; everything
        -- else Accept applies is untouched -- the block list, the level window,
        -- grey, neutral, skip-elites, and Critter (which keeps its own setting).
        -- Reaction and classification unreadable still mean "no".
        c.allMobs = (cfgGet("grinding.targets_mode") == "all")
        if c.allMobs then
            c.allow = {}
            for _, t in ipairs(G.CREATURE_TYPES or {}) do
                if t ~= "Critter" then c.types[t] = true end
            end
        end
        c.leash = clampNum(cfgGet("grinding.leash"), d.leash or 60, 20, 150)
        c.rangedBonus = clampNum(cfgGet("grinding.ranged_bonus"), d.rangedBonus or 15, 0, G.RANGED_BONUS_MAX)
        -- The old "Another player nearby" (safety.player_nearby.* / grinding.dwell.*)
        -- is retired: the PvP-flagged enemy player response (Settings > Combat,
        -- safety.flagged.*, AA.FlaggedResponse) replaced it 2026-11-10, and its
        -- saved values are not read, so every install comes up OFF.
        c.ladder = {}
        return c
    end
end

return G
