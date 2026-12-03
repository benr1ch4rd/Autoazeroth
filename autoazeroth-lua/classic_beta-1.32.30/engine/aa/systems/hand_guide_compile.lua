-- aa/systems/hand_guide_compile.lua
-- AA.HandGuideCompile: one validated hand-authored quest (HandGuideFile norm)
-- -> ONE engine step, in the shape polestar_adapter.NormaliseStep returns
-- (QuestingV2, Task 3). Pure Lua: no client globals, loadable offline.
-- Tests: tools/test_hand_guide_compile.lua.
--
--   C.Step(norm, index) -> step   { index, src = "hand", lines, directives, kinds, text, unknown?,
--                                   group?, dungeon?, optional?, objects? }
--
-- Coordinates: a quest file holds WoW WORLD coordinates (x = north), the same
-- frame as directive wx/wy, so x -> wx and y -> wy with no conversion.
-- Directive field names are copied from polestar_adapter (D.accept, D.turnin,
-- D.kill, D.collect, D.use, D.interact, D.talk, D.explore, D.train, buyLike,
-- D.sethome, D.hearth, D.getfp, D.fly, D.level, D.enter, addGoto, addTarget)
-- and rxp_adapter (gossip, emote, aura, usespell); a field that exists in
-- neither is a NEW field and is listed in the spec's directive contract table
-- (docs/superpowers/specs/2026-11-12-questing-v2-objective-types.md).
-- The step order is: pickup, each objective in file order, hand-in.
local Host, AA = ...
local C = {}
if type(AA) == "table" then AA.HandGuideCompile = C end

local function num(v) return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge and v or nil end
local function str(v) return type(v) == "string" and v ~= "" and v or nil end
local function ids1(v) return num(v) and { v } or nil end

-- Types with NO quest-log entry (waypoints). A copy of HandGuideFile.TYPES
-- (this file loads without it); tools/test_hand_guide_file.lua keeps them equal.
local NONLOG = { ["goto"] = true, level = true, hearth = true, sethome = true,
                 flightpoint = true, fly = true, vendor = true }
C.NONLOG = NONLOG

local function add(ctx, d)
    ctx.ds[#ctx.ds + 1] = d
    ctx.kinds[d.kind] = (ctx.kinds[d.kind] or 0) + 1
    return d
end

-- File z is not carried (no wz). `zone` (a uiMap id) is set only when the point
-- is on another map (a quest file's pickup.map / handin.map).
local function addGoto(ctx, t, radius)
    local wx, wy = num(t.x), num(t.y)
    if not (wx and wy) then return nil end
    return add(ctx, { kind = "goto", wx = wx, wy = wy, zone = num(t.map), radius = num(t.radius) or radius or 8 })
end

local function addTarget(ctx, name, id)
    name = str(name)
    if not (name or num(id)) then return end
    add(ctx, { kind = "target", names = name and { name } or nil, ids = ids1(id) })
end

local function note(ctx, line)
    ctx.lines[#ctx.lines + 1] = { text = line }
end

local function unknown(ctx, tag)
    ctx.unknown = ctx.unknown or {}
    ctx.unknown[tag] = (ctx.unknown[tag] or 0) + 1
end

-- The log entry this objective completes (log types only: `i` is nil otherwise).
local function complete(ctx, q, i, count)
    if i then add(ctx, { kind = "complete", questId = num(q.questID), objective = i, count = num(count) }) end
end

-- A list of ids from `npc` and `npcs`, in that order, without repeats. An npcs
-- entry is an id or a { npc, x, y, z } point (talk).
local function npcIds(o)
    local out, seen = {}, {}
    local function put(v) if num(v) and not seen[v] then seen[v] = true; out[#out + 1] = v end end
    put(o.npc)
    if type(o.npcs) == "table" then
        for _, v in ipairs(o.npcs) do put(type(v) == "table" and v.npc or v) end
    end
    return #out > 0 and out or nil
end

local function spotsOf(o)
    if type(o.spots) ~= "table" then return nil end
    local spots = {}
    for _, s in ipairs(o.spots) do
        if type(s) == "table" and num(s.x) and num(s.y) then
            spots[#spots + 1] = { wx = s.x, wy = s.y, radius = num(s.radius) }
        end
    end
    return #spots > 0 and spots or nil
end

-- === POINTS ==============================================================
-- A pickup / handin point: an NPC, an object or an item (HandGuideFile makes
-- it exactly one). A point on another map first names the map (D.enter's
-- `zone` directive); its goto carries `zone` too, and HandGuide.StepAction
-- answers the engine's zonewalk action for it.
local function pickup(ctx, q)
    local p = q.pickup
    if type(p) ~= "table" then return end
    local isItem = num(p.item) and not num(p.npc) and not num(p.object)
    if num(p.map) then add(ctx, { kind = "zone", map = p.map }) end
    if isItem then
        -- Polestar's item-started accept: have it, use it, accept.
        add(ctx, { kind = "collect", itemId = p.item, qty = 1, optional = true })
        add(ctx, { kind = "use", itemId = p.item, itemIds = ids1(p.item) })
    end
    addTarget(ctx, p.name, p.npc or p.object)
    add(ctx, { kind = "accept", questId = num(q.questID), npcId = num(p.npc), objectId = num(p.object),
        itemId = isItem and p.item or nil, optional = q.optional and true or nil })
    if num(p.object) and str(p.name) then ctx.objects[#ctx.objects + 1] = p.name end
    addGoto(ctx, p)
    note(ctx, "accept: " .. (str(p.name) or ((isItem and "item #" or num(p.object) and "object #" or "npc #")
        .. tostring(p.item or p.object or p.npc))))
end

local function handin(ctx, q)
    local h = q.handin
    if type(h) ~= "table" then return end
    local isItem = num(h.item) and not num(h.npc) and not num(h.object)
    if num(h.map) then add(ctx, { kind = "zone", map = h.map }) end
    if isItem then add(ctx, { kind = "use", itemId = h.item, itemIds = ids1(h.item) }) end
    addTarget(ctx, h.name, h.npc or h.object)
    -- rewardIndex only: rewardChoices holds item ids in the engine's shape and the
    -- file has an index. The engine does not read rewardIndex yet (quest_interaction
    -- ChooseReward picks the reward).
    add(ctx, { kind = "turnin", questId = num(q.questID), npcId = num(h.npc), objectId = num(h.object),
        itemId = isItem and h.item or nil, rewardIndex = num(h.reward) })
    if num(h.object) and str(h.name) then ctx.objects[#ctx.objects + 1] = h.name end
    addGoto(ctx, h)
    note(ctx, "turnin: " .. (str(h.name) or ((isItem and "item #" or num(h.object) and "object #" or "npc #")
        .. tostring(h.item or h.object or h.npc))))
end

-- === OBJECTIVES (verb -> function(ctx, q, o, i)) =========================
-- `i` is the quest-LOG objective index: goto and the other non-log types do not
-- count (see C.Step) and get i = nil.
local O = {}

O.kill = function(ctx, q, o, i)
    complete(ctx, q, i)
    local spots = spotsOf(o)
    add(ctx, { kind = "mob", names = str(o.name) and { o.name } or nil, ids = npcIds(o),
        count = num(o.count), spots = spots, questId = num(q.questID) })
    -- Walk to the first spot so the mobs are in sight.
    if spots then add(ctx, { kind = "goto", wx = spots[1].wx, wy = spots[1].wy, radius = spots[1].radius or 8 }) end
    note(ctx, "kill: " .. (str(o.name) or ("npc #" .. tostring(o.npc or (o.npcs and o.npcs[1])))) .. " x" .. tostring(o.count))
end

-- Polestar D.collect: complete, collect{itemId, qty, questId, fromObjectId}, and
-- a mob directive for the creatures it drops from (npc / npcs / from.npc).
O.collect = function(ctx, q, o, i)
    complete(ctx, q, i)
    local from = type(o.from) == "table" and o.from or {}
    add(ctx, { kind = "collect", itemId = num(o.item), itemName = str(o.itemName), qty = num(o.count) or 1,
        questId = num(q.questID), fromObjectId = num(from.object) })
    local src = npcIds({ npc = o.npc or from.npc, npcs = o.npcs })
    local spots = spotsOf(o)
    if src or spots then
        add(ctx, { kind = "mob", names = str(o.name) and { o.name } or nil, ids = src, spots = spots })
    end
    if spots then add(ctx, { kind = "goto", wx = spots[1].wx, wy = spots[1].wy, radius = spots[1].radius or 8 }) end
    note(ctx, "collect: item #" .. tostring(o.item) .. " x" .. tostring(o.count))
end

-- The goto comes BEFORE the use: an item cast while out of range goes nowhere.
-- The file position (o.x,o.y,o.z, or o.on.x,y,z for a point) is where to stand.
O.use_item = function(ctx, q, o, i)
    local on = type(o.on) == "table" and o.on or {}
    local at = (num(o.x) and num(o.y)) and o or on
    if not (num(at.x) and num(at.y)) then return unknown(ctx, "use_no_position") end
    complete(ctx, q, i)
    addGoto(ctx, at)
    if num(on.npc) then addTarget(ctx, on.name, on.npc) end
    add(ctx, { kind = "use", itemId = num(o.item), itemIds = ids1(o.item) })
    note(ctx, "use: item #" .. tostring(o.item))
end

-- count (repeat until the log objective is complete) is carried on the
-- complete directive's step line only: the log, not a counter here, ends it.
O.interact = function(ctx, q, o, i)
    complete(ctx, q, i)
    addGoto(ctx, o)
    note(ctx, "interact: object #" .. tostring(o.object) .. (num(o.count) and (" x" .. o.count) or ""))
end

O["goto"] = function(ctx, q, o, i)
    addGoto(ctx, o, 8)
    note(ctx, "goto")
end

-- Polestar D.talk (complete, target, goto) + rxp's gossip directive for the
-- option: { kind = "gossip", gossip = "skipgossip", args = { npc, option } }.
-- Several NPCs for one credit (`npcs`, `count`): the target directive carries
-- every id, the goto is the objective's point (or the first NPC's point), and
-- `count` rides on the complete directive (NEW field). Each NPC is visited and
-- clicked by the provider until the quest log says the objective is done.
O.talk = function(ctx, q, o, i)
    complete(ctx, q, i, o.count)
    local ids = npcIds(o)
    if type(o.npcs) == "table" then
        add(ctx, { kind = "target", names = str(o.name) and { o.name } or nil, ids = ids })
        local at = (num(o.x) and num(o.y)) and o or nil
        if not at then
            for _, e in ipairs(o.npcs) do
                if type(e) == "table" and num(e.x) and num(e.y) then at = e break end
            end
        end
        if at then addGoto(ctx, at) end
    else
        addTarget(ctx, o.name, o.npc)
        addGoto(ctx, o)
    end
    if num(o.gossip) then
        add(ctx, { kind = "gossip", gossip = "skipgossip", args = { o.npc or (ids and ids[1]), o.gossip } })
    end
    note(ctx, "talk: " .. (str(o.name) or ("npc #" .. tostring(ids and ids[1] or o.npc)))
        .. (type(o.npcs) == "table" and (" +" .. (#o.npcs) .. " npcs") or "")
        .. (num(o.count) and (" x" .. o.count) or ""))
end

-- Polestar D.explore: a goto with explore = true and the radius.
O.explore = function(ctx, q, o, i)
    complete(ctx, q, i)
    local d = addGoto(ctx, o, 30)
    if d then d.explore = true; d.radius = num(o.radius) or 30 end
    note(ctx, "explore" .. (str(o.area) and (": " .. o.area) or ""))
end

-- Polestar D.craft's usespell { spellIds, spellId }. The target is NEW fields on
-- it (onNpcId / onObjectId / onWx,onWy / self); an npc target also gets a
-- target directive, and the bot walks to where it stands first.
O.cast = function(ctx, q, o, i)
    complete(ctx, q, i)
    local on = type(o.on) == "table" and o.on or {}
    local at = (num(o.x) and num(o.y)) and o or on
    addGoto(ctx, at)
    if num(on.npc) then addTarget(ctx, on.name, on.npc) end
    -- `spells`: one usespell per spell, in order (the log credits them together).
    local list = (type(o.spells) == "table" and #o.spells > 0) and o.spells or { o.spell }
    for _, sp in ipairs(list) do
        add(ctx, { kind = "usespell", spellIds = ids1(sp), spellId = num(sp),
            onNpcId = num(on.npc), onObjectId = num(on.object),
            onWx = (num(on.x) and num(on.y)) and on.x or nil, onWy = (num(on.x) and num(on.y)) and on.y or nil,
            self = (on.self == true or next(on) == nil) and true or nil, questId = num(q.questID) })
    end
    note(ctx, "cast: spell #" .. table.concat((function() local t = {} for _, sp in ipairs(list) do t[#t + 1] = tostring(sp) end return t end)(), ", #"))
end

-- rxp's emote { emote, npcId }; NEW fields for what it is done near
-- (nearObjectId / nearWx,nearWy); the aura to wait for is rxp's aura directive.
O.emote = function(ctx, q, o, i)
    complete(ctx, q, i)
    local near = type(o.near) == "table" and o.near or {}
    addGoto(ctx, o)
    if num(near.npc) then addTarget(ctx, nil, near.npc) end
    add(ctx, { kind = "emote", emote = str(o.emote), npcId = num(near.npc),
        nearObjectId = num(near.object),
        nearWx = (num(near.x) and num(near.y)) and near.x or nil,
        nearWy = (num(near.x) and num(near.y)) and near.y or nil })
    if num(o.buff) then add(ctx, { kind = "aura", spellId = o.buff, unit = "player", reverse = false }) end
    note(ctx, "emote: " .. tostring(o.emote))
end

-- Polestar buyLike: target, goto, vendor { npcId }, collect { itemId, qty }.
O.buy = function(ctx, q, o, i)
    ctx.buy = true
    complete(ctx, q, i)
    addTarget(ctx, o.name, o.npc)
    addGoto(ctx, o)
    add(ctx, { kind = "vendor", npcId = num(o.npc) })
    add(ctx, { kind = "collect", itemId = num(o.item), itemName = str(o.itemName), qty = num(o.count) or 1 })
    note(ctx, "buy: item #" .. tostring(o.item) .. " x" .. tostring(o.count))
end

-- Polestar D.train: target, goto, train { spellId, text, title (skill), npcId }.
O.train = function(ctx, q, o, i)
    complete(ctx, q, i)
    addTarget(ctx, o.name, o.npc)
    addGoto(ctx, o)
    local text
    if str(o.skill) then text = "Train [" .. o.skill .. "]"
    elseif num(o.spell) then text = "Train"
    else text = "Train your class spells" end
    add(ctx, { kind = "train", spellId = num(o.spell), text = text, title = str(o.skill),
        npcId = num(o.npc), textOnly = false, reverse = false })
    note(ctx, "train: " .. (str(o.skill) or (num(o.spell) and ("spell #" .. o.spell)) or "class spells"))
end

-- The existing escort mechanism: target + goto to the NPC, then a complete
-- directive with escort = true (and escortNames, polestar D.complete). NEW
-- fields on it: escortNpcId, escortToWx / escortToWy (the destination).
O.escort = function(ctx, q, o, i)
    addTarget(ctx, o.name, o.npc)
    addGoto(ctx, o)
    local to = type(o.to) == "table" and o.to or {}
    add(ctx, { kind = "complete", questId = num(q.questID), objective = i or ctx.seqObjective, escort = true,
        escortNames = str(o.name) and { o.name } or nil, escortNpcId = num(o.npc),
        escortToWx = num(to.x), escortToWy = num(to.y) })
    note(ctx, "escort: " .. (str(o.name) or ("npc #" .. tostring(o.npc))))
end

-- NEW kind `duel` { npcId, names }.
O.duel = function(ctx, q, o, i)
    complete(ctx, q, i)
    addTarget(ctx, o.name, o.npc)
    addGoto(ctx, o)
    add(ctx, { kind = "duel", npcId = num(o.npc), names = str(o.name) and { o.name } or nil })
    note(ctx, "duel: " .. (str(o.name) or ("npc #" .. tostring(o.npc))))
end

-- usespell on the player (self = true is a NEW field on usespell).
O.summon = function(ctx, q, o, i)
    complete(ctx, q, i)
    addGoto(ctx, o)
    add(ctx, { kind = "usespell", spellIds = ids1(o.spell), spellId = num(o.spell), self = true,
        questId = num(q.questID) })
    note(ctx, "summon: spell #" .. tostring(o.spell))
end

-- NEW kind `follow` { npcId, names }.
O.follow = function(ctx, q, o, i)
    complete(ctx, q, i)
    addTarget(ctx, o.name, o.npc)
    addGoto(ctx, o)
    add(ctx, { kind = "follow", npcId = num(o.npc), names = str(o.name) and { o.name } or nil })
    note(ctx, "follow: " .. (str(o.name) or ("npc #" .. tostring(o.npc))))
end

-- NEW kind `wait` { seconds, auraId }.
O.wait = function(ctx, q, o, i)
    complete(ctx, q, i)
    addGoto(ctx, o)
    add(ctx, { kind = "wait", seconds = num(o.seconds), auraId = num(o.aura) })
    note(ctx, "wait" .. (num(o.seconds) and (": " .. o.seconds .. "s") or ""))
end

-- --- non-log types: waypoints, no `complete` directive ---------------------
-- Polestar D.level: an xp gate.
O.level = function(ctx, q, o)
    add(ctx, { kind = "gate", gate = "xp", level = num(o.level), xp = 0 })
    note(ctx, "level " .. tostring(o.level))
end

O.hearth = function(ctx, q, o)
    addGoto(ctx, o)
    add(ctx, { kind = "hearth" })
    note(ctx, "hearth")
end

-- Polestar D.sethome without an area: target, sethome, goto.
O.sethome = function(ctx, q, o)
    addTarget(ctx, o.name, o.npc)
    add(ctx, { kind = "sethome" })
    addGoto(ctx, o)
    note(ctx, "set home: npc #" .. tostring(o.npc))
end

-- Polestar D.getfp: target, flightpoint { npcId }, goto.
O.flightpoint = function(ctx, q, o)
    addTarget(ctx, o.name, o.npc)
    add(ctx, { kind = "flightpoint", npcId = num(o.npc) })
    addGoto(ctx, o)
    note(ctx, "flight point: npc #" .. tostring(o.npc))
end

-- Polestar D.fly { location, node, area }: `to` as a name is the location; the
-- npc ids / names ride in NEW fields (fromNpcId, fromName, toNpcId, toName).
O.fly = function(ctx, q, o)
    -- A flight master point (x,y,z, map): walked to BEFORE the flight. On
    -- another map the engine's zone directive comes first and the goto carries
    -- `zone` (the same shape as a pickup on another map).
    if num(o.x) and num(o.y) then
        if num(o.map) then add(ctx, { kind = "zone", map = o.map }) end
        addGoto(ctx, o, 12)
    end
    add(ctx, { kind = "fly", location = str(o.to),
        fromNpcId = num(o.from), fromName = str(o.from), toNpcId = num(o.to), toName = str(o.to) })
    note(ctx, "fly: " .. tostring(o.from) .. " to " .. tostring(o.to))
end

-- Polestar buyLike without an item: target, goto, vendor { npcId }.
O.vendor = function(ctx, q, o)
    addTarget(ctx, o.name, o.npc)
    addGoto(ctx, o)
    add(ctx, { kind = "vendor", npcId = num(o.npc) })
    note(ctx, "vendor: npc #" .. tostring(o.npc))
end

-- ONE log objective, several ordered actions: a single `complete` for the whole
-- sequence, then every sub-step's directives in order (the sub-steps are not
-- log objectives: they get no index and no `complete` of their own).
O.sequence = function(ctx, q, o, i)
    complete(ctx, q, i)
    ctx.seqObjective = i
    local n = 0
    for _, s in ipairs(type(o.steps) == "table" and o.steps or {}) do
        local fn = type(s) == "table" and s.type ~= "sequence" and O[s.type] or nil
        if fn then
            n = n + 1
            if not pcall(fn, ctx, q, s, nil) then unknown(ctx, tostring(s.type)) end
        else
            unknown(ctx, type(s) == "table" and tostring(s.type) or "?")
        end
    end
    ctx.seqObjective = nil
    note(ctx, "sequence: " .. n .. " step(s)")
end

-- === STEP ================================================================
function C.Step(norm, index)
    local ctx = { ds = {}, kinds = {}, lines = {}, objects = {} }
    local step = { index = index, src = "hand", lines = ctx.lines, directives = ctx.ds, kinds = ctx.kinds }
    if type(norm) ~= "table" then
        step.unknown = { quest = 1 }
        return step
    end
    -- group / optional ride on the step, as Polestar's step.dungeon does: the
    -- engine can decline or warn, and nothing is dropped here. dungeon / raid
    -- also set step.dungeon (the key the engine reads for RXP-27).
    if norm.group == "elite" or norm.group == "dungeon" or norm.group == "raid" then
        step.group = norm.group
        if norm.group ~= "elite" then step.dungeon = norm.group end
    end
    if norm.optional == true then step.optional = true end
    pcall(pickup, ctx, norm)
    if type(norm.objectives) == "table" then
        local logIdx = 0
        for _, o in ipairs(norm.objectives) do
            local fn = type(o) == "table" and O[o.type] or nil
            if fn then
                local isLog = not NONLOG[o.type]
                if isLog then logIdx = logIdx + 1 end
                if not pcall(fn, ctx, norm, o, isLog and logIdx or nil) then unknown(ctx, tostring(o.type)) end
            else
                unknown(ctx, type(o) == "table" and tostring(o.type) or "?")
            end
        end
    end
    pcall(handin, ctx, norm)
    local parts = {}
    for _, l in ipairs(ctx.lines) do parts[#parts + 1] = l.text end
    step.text = table.concat(parts, "; ")
    if step.text == "" then step.text = nil end
    if #ctx.objects > 0 then step.objects = ctx.objects end
    step.buy = ctx.buy
    step.unknown = ctx.unknown
    return step
end

return C
