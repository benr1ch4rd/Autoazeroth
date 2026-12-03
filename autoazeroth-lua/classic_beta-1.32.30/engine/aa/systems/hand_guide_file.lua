-- aa/systems/hand_guide_file.lua
-- AA.HandGuideFile: validation and JSON encoding of hand-authored quest files
-- (QuestingV2, Task 1). Pure Lua: no client globals, loadable offline.
-- Tests: tools/test_hand_guide_file.lua.
--
--   HG.Validate(q) -> ok, errors[], norm|nil   errors name the field: "objectives[2].count"
--   HG.ENCODE(q)   -> JSON string (keys sorted, so output is stable)
--   HG.DECODE(txt) -> table | nil, err          never throws, never runs code
local Host, AA = ...
local HG = {}
if type(AA) == "table" then AA.HandGuideFile = HG end

local floor = math.floor

local function isNum(v) return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge end

local function copy(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = copy(x) end
    return t
end

-- ---------------------------------------------------------------- validation

local function pos(t, path, errs, req)
    for _, k in ipairs({ "x", "y", "z" }) do
        if t[k] == nil then
            if req then errs[#errs + 1] = path .. "." .. k .. " is missing" end
        elseif not isNum(t[k]) then
            errs[#errs + 1] = path .. "." .. k .. " must be a number"
        end
    end
end

local function numField(t, k, path, errs, req)
    if t[k] == nil then
        if req then errs[#errs + 1] = path .. "." .. k .. " is missing" end
        return false
    end
    if not isNum(t[k]) then errs[#errs + 1] = path .. "." .. k .. " must be a number"; return false end
    return true
end

-- An id (quest, NPC, item, object): a positive integer, never 0, a fraction
-- or a negative -- the client's ids are all >= 1.
local function isId(v) return isNum(v) and v >= 1 and v == floor(v) end
local function idField(t, k, path, errs, req)
    if t[k] == nil then
        if req then errs[#errs + 1] = path .. "." .. k .. " is missing" end
        return false
    end
    if not isId(t[k]) then errs[#errs + 1] = path .. "." .. k .. " must be a positive integer id"; return false end
    return true
end

-- The closed list of objective types. Value = does it have an entry in the
-- QUEST LOG (counts in HandGuideLookup.Mismatch and in the log-objective
-- index)? goto is a waypoint, and so are the "no" rows of the spec.
-- Spec: docs/superpowers/specs/2026-11-12-questing-v2-objective-types.md.
-- hand_guide_lookup / _compile / hand_guide keep a copy of the non-log set
-- (they load without this file); tools/test_hand_guide_file.lua asserts the
-- copies agree with this table.
HG.TYPES = {
    kill = true, use_item = true, interact = true, ["goto"] = false,
    talk = true, collect = true, explore = true, cast = true, emote = true,
    buy = true, train = true, escort = true, duel = true, summon = true,
    follow = true, wait = true, sequence = true,
    level = false, hearth = false, sethome = false, flightpoint = false,
    fly = false, vendor = false,
}
HG.TYPE_NAMES = { "kill", "use_item", "interact", "goto", "talk", "collect", "explore", "cast",
    "emote", "buy", "train", "escort", "duel", "summon", "follow", "wait",
    "sequence", "level", "hearth", "sethome", "flightpoint", "fly", "vendor" }
function HG.IsLog(ty) return HG.TYPES[ty] == true end

local function isStr(v) return type(v) == "string" and v ~= "" end

-- A positive-integer field that may be absent.
local function countField(t, k, path, errs, req)
    if t[k] == nil then
        if req then errs[#errs + 1] = path .. "." .. k .. " is missing" end
        return
    end
    if not isNum(t[k]) or t[k] < 1 or t[k] ~= floor(t[k]) then
        errs[#errs + 1] = path .. "." .. k .. " must be a positive integer"
    end
end

-- A list of ids ("npcs"). Absent is fine; present means a non-empty list of ids.
local function idList(t, k, path, errs)
    if t[k] == nil then return end
    if type(t[k]) ~= "table" or #t[k] == 0 then
        errs[#errs + 1] = path .. "." .. k .. " must be a non-empty list of ids"
        return
    end
    for i, v in ipairs(t[k]) do
        if not isId(v) then errs[#errs + 1] = path .. "." .. k .. "[" .. i .. "] must be a positive integer id" end
    end
end

local function mapField(t, path, errs)
    -- `map` and `zone` name the same thing (a uiMap id); both given must agree.
    local m, z = t.map, t.zone
    if m ~= nil and not isId(m) then errs[#errs + 1] = path .. ".map must be a positive integer uiMap id" end
    if z ~= nil and not isId(z) then errs[#errs + 1] = path .. ".zone must be a positive integer uiMap id" end
    if m ~= nil and z ~= nil and isId(m) and isId(z) and m ~= z then
        errs[#errs + 1] = path .. ".map and " .. path .. ".zone disagree"
    end
end

-- pickup / handin: an NPC (id, or a name as fallback), an object or an item
-- (exactly one), standing at x,y,z. An item starts / completes the quest from
-- the bags, so it needs no point. map/zone: the point is on another map.
local function questPoint(t, path, errs)
    if type(t) ~= "table" then errs[#errs + 1] = path .. " is missing"; return end
    local kinds = 0
    for _, k in ipairs({ "npc", "object", "item" }) do
        if t[k] ~= nil then kinds = kinds + 1; idField(t, k, path, errs, false) end
    end
    if kinds > 1 then
        errs[#errs + 1] = path .. " must have exactly one of npc, object or item"
    elseif kinds == 0 and not isStr(t.name) then
        errs[#errs + 1] = path .. " needs npc (id) or name"
    end
    if t.name ~= nil and type(t.name) ~= "string" then errs[#errs + 1] = path .. ".name must be a string" end
    pos(t, path, errs, t.item == nil)
    numField(t, "reward", path, errs, false)
    mapField(t, path, errs)
end

-- x,y,z + optional radius spots shared by kill and collect.
local function spotList(o, path, errs)
    if o.spots == nil then return end
    if type(o.spots) ~= "table" then
        errs[#errs + 1] = path .. ".spots must be a list"
        return
    end
    for i, s in ipairs(o.spots) do
        local sp = path .. ".spots[" .. i .. "]"
        if type(s) ~= "table" then
            errs[#errs + 1] = sp .. " must be a table"
        else
            pos(s, sp, errs, true)
            numField(s, "radius", sp, errs, false)
        end
    end
end

-- Exactly one of the named id keys, true-flags or an x,y,z point.
local function oneOf(t, path, errs, what, ids, flags)
    local n = 0
    for _, k in ipairs(ids) do
        if t[k] ~= nil then n = n + 1; idField(t, k, path, errs, false) end
    end
    for _, k in ipairs(flags or {}) do
        if t[k] ~= nil then
            n = n + 1
            if t[k] ~= true then errs[#errs + 1] = path .. "." .. k .. " must be true" end
        end
    end
    if t.x ~= nil or t.y ~= nil or t.z ~= nil then n = n + 1; pos(t, path, errs, true) end
    if n ~= 1 then errs[#errs + 1] = path .. " must be exactly one of " .. what end
    return n
end

-- Types that may stand BEFORE the last step of a sequence: the provider can
-- judge each from live state (item used / spell cast / point reached / item in
-- the bags / the engine's errand done / time waited). A kill, talk, interact,
-- emote, escort, duel or follow has no live judge of its own -- only the quest
-- log credits them -- so one in the middle could never be known done: such a
-- step is the LAST step (judged by the log) or the file is refused.
local MID_OK = { use_item = true, cast = true, summon = true, ["goto"] = true, collect = true,
    buy = true, train = true, explore = true, level = true, hearth = true, sethome = true,
    flightpoint = true, fly = true, vendor = true }

local objective

-- One entry of talk.npcs: an npc id, or { npc, x, y, z, name? }.
local function npcEntry(e, path, errs)
    if isNum(e) or e == nil then
        if not isId(e) then errs[#errs + 1] = path .. " must be a positive integer id or a table { npc, x, y, z }" end
        return false
    end
    if type(e) ~= "table" then
        errs[#errs + 1] = path .. " must be a positive integer id or a table { npc, x, y, z }"
        return false
    end
    idField(e, "npc", path, errs, true)
    pos(e, path, errs, true)
    if e.name ~= nil and not isStr(e.name) then errs[#errs + 1] = path .. ".name must be a non-empty string" end
    return true
end

-- A sequence: ONE quest-log objective, several ordered actions.
local function sequence(o, path, errs)
    if type(o.steps) ~= "table" or #o.steps == 0 then
        errs[#errs + 1] = path .. ".steps must list at least one step"
        return
    end
    for j, st in ipairs(o.steps) do
        local sp = path .. ".steps[" .. j .. "]"
        if type(st) == "table" and st.type == "sequence" then
            errs[#errs + 1] = sp .. ".type a sequence cannot contain a sequence"
        else
            objective(st, sp, errs)
            if type(st) == "table" and j < #o.steps and HG.TYPES[st.type] ~= nil and not MID_OK[st.type]
                and not (st.type == "wait" and st.seconds ~= nil) then
                errs[#errs + 1] = sp .. ".type " .. tostring(st.type) .. " can only be the LAST step of a sequence "
                    .. "(only the quest log can tell it is done)"
            end
        end
    end
end

objective = function(o, path, errs)
    if type(o) ~= "table" then errs[#errs + 1] = path .. " must be a table"; return end
    local ty = o.type
    if ty == "sequence" then
        sequence(o, path, errs)
    elseif ty == "kill" then
        -- npc, or npcs (a list of alternate sources), at least one.
        if o.npc == nil and o.npcs == nil then
            errs[#errs + 1] = path .. ".npc is missing"
        else
            idField(o, "npc", path, errs, false)
            idList(o, "npcs", path, errs)
        end
        local c = o.count
        if not isNum(c) or c < 1 or c ~= floor(c) then
            errs[#errs + 1] = path .. ".count must be a positive integer"
        end
        spotList(o, path, errs)
    elseif ty == "collect" then
        idField(o, "item", path, errs, true)
        countField(o, "count", path, errs, true)
        idField(o, "npc", path, errs, false)
        idList(o, "npcs", path, errs)
        if o.from ~= nil then
            if type(o.from) ~= "table" then
                errs[#errs + 1] = path .. ".from must be a table"
            else
                local f = o.from
                local n = 0
                if f.npc ~= nil then n = n + 1; idField(f, "npc", path .. ".from", errs, false) end
                if f.object ~= nil then n = n + 1; idField(f, "object", path .. ".from", errs, false) end
                if f.any ~= nil then
                    n = n + 1
                    if f.any ~= true then errs[#errs + 1] = path .. ".from.any must be true" end
                end
                if n ~= 1 then errs[#errs + 1] = path .. ".from must be exactly one of npc, object or any" end
            end
        end
        spotList(o, path, errs)
    elseif ty == "use_item" then
        idField(o, "item", path, errs, true)
        local on = o.on
        if type(on) ~= "table" then
            errs[#errs + 1] = path .. ".on is missing (npc, object or x,y,z)"
        else
            local kinds = 0
            if on.npc ~= nil then kinds = kinds + 1; idField(on, "npc", path .. ".on", errs, false) end
            if on.object ~= nil then kinds = kinds + 1; idField(on, "object", path .. ".on", errs, false) end
            if on.x ~= nil or on.y ~= nil or on.z ~= nil then
                kinds = kinds + 1
                pos(on, path .. ".on", errs, true)
            end
            if kinds ~= 1 then
                errs[#errs + 1] = path .. ".on must be exactly one of npc, object or x,y,z"
            end
            -- Where to stand to use it: the objective's own x,y,z (npc/object), or
            -- the point itself. Without one the compiler would cast into nothing.
            if on.x == nil and on.y == nil and on.z == nil then pos(o, path, errs, true) end
        end
    elseif ty == "interact" then
        idField(o, "object", path, errs, true)
        pos(o, path, errs, true)
        countField(o, "count", path, errs, false)
    elseif ty == "goto" then
        pos(o, path, errs, true)
        numField(o, "radius", path, errs, false)
    elseif ty == "talk" then
        -- npc, or npcs (several NPCs for ONE log credit: each clicked in turn
        -- until the log objective is complete), at least one. count = the log's
        -- numRequired. The point may be absent when every npcs entry has its own.
        local allPts = false
        if o.npcs ~= nil then
            if type(o.npcs) ~= "table" or #o.npcs == 0 then
                errs[#errs + 1] = path .. ".npcs must be a non-empty list of npc ids or { npc, x, y, z } points"
            else
                allPts = true
                for i, e in ipairs(o.npcs) do
                    if not npcEntry(e, path .. ".npcs[" .. i .. "]", errs) then allPts = false end
                end
            end
        end
        if o.npc == nil and o.npcs == nil then
            errs[#errs + 1] = path .. ".npc is missing"
        else
            idField(o, "npc", path, errs, false)
        end
        if o.name ~= nil and not isStr(o.name) then errs[#errs + 1] = path .. ".name must be a non-empty string" end
        pos(o, path, errs, not allPts)
        countField(o, "gossip", path, errs, false)
        countField(o, "count", path, errs, false)
    elseif ty == "explore" then
        pos(o, path, errs, true)
        if numField(o, "radius", path, errs, false) and o.radius <= 0 then
            errs[#errs + 1] = path .. ".radius must be greater than 0"
        end
        if o.area ~= nil and not (isId(o.area) or isStr(o.area)) then
            errs[#errs + 1] = path .. ".area must be an area id or a name"
        end
    elseif ty == "cast" then
        -- spell, or spells (cast in order; the log credits them together).
        if o.spells ~= nil then
            if o.spell ~= nil then errs[#errs + 1] = path .. " takes spell or spells, not both" end
            idList(o, "spells", path, errs)
        else
            idField(o, "spell", path, errs, true)
        end
        local on = o.on
        if on ~= nil then
            if type(on) ~= "table" then
                errs[#errs + 1] = path .. ".on must be a table"
            else
                oneOf(on, path .. ".on", errs, "npc, object, x,y,z or self", { "npc", "object" }, { "self" })
            end
        end
        -- Where to stand: needed for a target the bot must walk to; a point
        -- is its own position and a self cast can happen anywhere.
        local at = type(on) == "table" and (on.npc ~= nil or on.object ~= nil)
        pos(o, path, errs, at)
    elseif ty == "emote" then
        if not isStr(o.emote) then errs[#errs + 1] = path .. ".emote must be a non-empty string" end
        if o.near ~= nil then
            if type(o.near) ~= "table" then
                errs[#errs + 1] = path .. ".near must be a table"
            else
                oneOf(o.near, path .. ".near", errs, "object, npc or x,y,z", { "object", "npc" }, nil)
            end
        end
        pos(o, path, errs, true)
        idField(o, "buff", path, errs, false)
    elseif ty == "buy" then
        idField(o, "item", path, errs, true)
        countField(o, "count", path, errs, true)
        idField(o, "npc", path, errs, true)
        pos(o, path, errs, true)
    elseif ty == "train" then
        idField(o, "npc", path, errs, true)
        pos(o, path, errs, true)
        if o.skill ~= nil and not isStr(o.skill) then errs[#errs + 1] = path .. ".skill must be a skill name" end
        idField(o, "spell", path, errs, false)
        if o.skill ~= nil and o.spell ~= nil then errs[#errs + 1] = path .. " takes skill or spell, not both" end
    elseif ty == "escort" then
        idField(o, "npc", path, errs, true)
        if type(o.to) ~= "table" then
            errs[#errs + 1] = path .. ".to is missing (x,y,z)"
        else
            pos(o.to, path .. ".to", errs, true)
        end
        pos(o, path, errs, true)
    elseif ty == "duel" or ty == "follow" or ty == "sethome" or ty == "flightpoint" or ty == "vendor" then
        idField(o, "npc", path, errs, true)
        pos(o, path, errs, true)
    elseif ty == "summon" then
        idField(o, "spell", path, errs, true)
        pos(o, path, errs, true)
    elseif ty == "wait" then
        if o.seconds == nil and o.aura == nil then
            errs[#errs + 1] = path .. " needs seconds or aura"
        end
        if numField(o, "seconds", path, errs, false) and o.seconds <= 0 then
            errs[#errs + 1] = path .. ".seconds must be greater than 0"
        end
        idField(o, "aura", path, errs, false)
        pos(o, path, errs, false)
    elseif ty == "level" then
        countField(o, "level", path, errs, true)
    elseif ty == "hearth" then
        pos(o, path, errs, false)
    elseif ty == "fly" then
        -- Optional flight master point: walked to BEFORE the flight (map = a
        -- uiMap id when it is on another map). Without it the character must
        -- already stand at the flight master.
        if o.x ~= nil or o.y ~= nil or o.z ~= nil then pos(o, path, errs, true) end
        if o.map ~= nil then
            if not isId(o.map) then
                errs[#errs + 1] = path .. ".map must be a positive integer uiMap id"
            elseif o.x == nil then
                errs[#errs + 1] = path .. ".map needs x,y,z (the flight master's point)"
            end
        end
        for _, k in ipairs({ "from", "to" }) do
            if o[k] == nil then
                errs[#errs + 1] = path .. "." .. k .. " is missing"
            elseif not (isId(o[k]) or isStr(o[k])) then
                errs[#errs + 1] = path .. "." .. k .. " must be an npc id or a name"
            end
        end
    else
        errs[#errs + 1] = path .. ".type must be one of " .. table.concat(HG.TYPE_NAMES, ", ")
    end
end

function HG.Validate(q)
    local errs = {}
    if type(q) ~= "table" then return false, { "quest file is not a table" }, nil end
    if q.questID == nil then errs[#errs + 1] = "questID is missing"
    elseif not isId(q.questID) then errs[#errs + 1] = "questID must be a positive integer id" end
    questPoint(q.pickup, "pickup", errs)
    questPoint(q.handin, "handin", errs)
    if q.group ~= nil and q.group ~= "elite" and q.group ~= "dungeon" and q.group ~= "raid" then
        errs[#errs + 1] = "group must be elite, dungeon or raid"
    end
    if q.optional ~= nil and type(q.optional) ~= "boolean" then
        errs[#errs + 1] = "optional must be true or false"
    end
    if type(q.objectives) ~= "table" or #q.objectives == 0 then
        errs[#errs + 1] = "objectives must list at least one objective"
    else
        for i, o in ipairs(q.objectives) do objective(o, "objectives[" .. i .. "]", errs) end
    end
    local g = q.gossip
    if g ~= nil then
        if type(g) ~= "table" then
            errs[#errs + 1] = "gossip must be a table"
        else
            numField(g, "pickup", "gossip", errs, false)
            numField(g, "handin", "gossip", errs, false)
        end
    end
    if #errs > 0 then return false, errs, nil end
    local norm = copy(q)
    norm.gossip = norm.gossip or {}
    -- `zone` is an alias of `map` (a uiMap id): the norm carries `map` only.
    for _, k in ipairs({ "pickup", "handin" }) do
        local p = norm[k]
        if p.map == nil and p.zone ~= nil then p.map = p.zone end
        p.zone = nil
    end
    return true, errs, norm
end

-- ---------------------------------------------------------------------- JSON
-- Encoding and decoding go through the host's JSON helper (Host.Utils.JSON),
-- resolved at call time. No code is ever executed on decode.

local function json() return Host and Host.Utils and Host.Utils.JSON end

function HG.ENCODE(q)
    local j = json()
    if not (j and j.encode) then return nil, "no JSON helper" end
    local ok, r = pcall(j.encode, q)
    if not ok then return nil, tostring(r) end
    return r
end

function HG.DECODE(text)
    if type(text) ~= "string" then return nil, "not a string" end
    local j = json()
    if not (j and j.decode) then return nil, "no JSON helper" end
    local ok, r = pcall(j.decode, text)
    if not ok then return nil, tostring(r) end
    if r == nil then return nil, "invalid JSON" end
    return r
end

return HG
