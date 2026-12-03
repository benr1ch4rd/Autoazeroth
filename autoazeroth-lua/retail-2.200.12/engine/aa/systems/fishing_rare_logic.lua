-- aa/systems/fishing_rare_logic.lua
-- AA.FishingRareLogic -- the PURE half of rare-drop fishing.
--
-- Design: docs/superpowers/specs/2026-10-18-fishing-rare-drops-design.md.
--
-- Everything here is a function of its arguments: no client reads, no config,
-- no clock. That is what lets tools/test_fishing_rare.lua run it offline
-- against PUC-Lua 5.1 (the charter's "pure-logic Lua CAN be tested offline").
-- The runtime that reads the client and drives the character is
-- aa/systems/fishing_rare.lua; the mail send is aa/systems/mailer.lua.
--
-- What lives here:
--   ParseScript     a rare-drop script file -> { meta, positions }   NEVER EXECUTED
--   ValidRecipient  "Name-Realm", not the player, a nil is a refusal
--   Whitelist       Mail Items list + the script's @itemid -> id set
--   Trigger         bags full / destroy criteria / rotate timer / player dwell
--   Pick            the next position, skipping bad and busy ones
--   OrderBearings   water bearings, nearest to the current facing first
--   ResolveMode     "script" or "nearest" for the mailbox / vendor
local Host, AA = ...

local L = {}
if AA then AA.FishingRareLogic = L end

local TWO_PI = 2 * math.pi

-- ---------------------------------------------------------------- parsing

-- A header value with its trailing "-- comment" removed and trimmed.
--   "-- @itemid      0            -- TO FILL"  ->  "0"
--   "-- @recipient                -- optional" ->  ""
local function headerValue(v)
    v = tostring(v or "")
    v = v:gsub("%s*%-%-.*$", "")
    v = v:gsub("^%s+", ""):gsub("%s+$", "")
    return v
end

-- "x, y, z" -> {x=,y=,z=} or nil.
local function xyz(v)
    local a, b, c = tostring(v or ""):match("^%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)%s*$")
    a, b, c = tonumber(a), tonumber(b), tonumber(c)
    if a and b and c then return { x = a, y = b, z = c } end
    return nil
end

-- Text -> { meta = {...}, positions = { {x=,y=,z=,facing=}, ... } } or nil, err.
--
-- Read by PATTERN SCAN, never executed -- the same rule and the same reasons as
-- aa/systems/routes.lua:27-30. A script is a data file a user can edit or be
-- handed, and running it even under an empty environment could hang or OOM the
-- client.
--
-- @itemid 0 (the spec's "TO FILL" placeholder) and any non-positive id are
-- DROPPED, not kept: an id of 0 matches nothing in the bags, and the runtime
-- refuses to start a script whose id list ends up empty.
function L.ParseScript(text)
    if type(text) ~= "string" or text == "" then return nil, "empty" end
    local meta = { name = "Rare drop", purpose = "", description = "", zone = "",
                   map = 0, items = {}, itemIds = {}, mailbox = nil, vendor = nil,
                   recipient = "" }
    local seenId = {}
    for k, v in text:gmatch("%-%-%s*@(%w+)[ \t]*([^\n\r]*)") do
        v = headerValue(v)
        if k == "name" then if v ~= "" then meta.name = v end
        elseif k == "purpose" then meta.purpose = v
        elseif k == "description" then meta.description = v
        elseif k == "zone" then meta.zone = v
        elseif k == "map" then meta.map = tonumber(v) or 0
        elseif k == "item" then if v ~= "" then meta.items[#meta.items + 1] = v end
        elseif k == "itemid" then
            local n = tonumber(v)
            if n and n > 0 and n == math.floor(n) and not seenId[n] then
                seenId[n] = true
                meta.itemIds[#meta.itemIds + 1] = n
            end
        elseif k == "mailbox" then meta.mailbox = xyz(v)
        elseif k == "vendor" then meta.vendor = xyz(v)
        elseif k == "recipient" then meta.recipient = v
        end
    end

    -- Comments OUT of the body before the brace match: a comment holding an
    -- unbalanced brace would break %b{}, and one holding "{1,2,3}" would read
    -- as a position. Header lines are comments too; they are already parsed.
    local code = text:gsub("%-%-[^\r\n]*", "")
    local body = code:match("return%s*(%b{})")
    if not body then return nil, "no position table" end
    -- Strip the outer braces so the inner {..} entries are what is matched.
    body = body:sub(2, -2)
    local positions = {}
    for inner in body:gmatch("%b{}") do
        local nums = {}
        for n in inner:gmatch("%-?[%d.]+") do
            local v = tonumber(n)
            if v == nil then nums = nil break end
            nums[#nums + 1] = v
        end
        if nums and (#nums == 3 or #nums == 4) then
            positions[#positions + 1] = { x = nums[1], y = nums[2], z = nums[3], facing = nums[4] }
        end
    end
    if #positions == 0 then return nil, "no positions" end
    return { meta = meta, positions = positions }
end

-- ---------------------------------------------------------------- recipient

-- Is `recipient` a usable Name-Realm for a player whose own name is
-- myName / myRealm? -> true or false, reason.
--
-- A NIL IS A REFUSAL, NOT A PASS (CLAUDE.md, "a nil is a question"): if the
-- player's own name cannot be read, "not the same as the player" is unknown,
-- and an unknown is not a valid name.
--
-- Realm comparison ignores case and spaces and apostrophes, because the client
-- writes "Argent Dawn" where mail wants "ArgentDawn".
local function realmKey(s) return (tostring(s or ""):gsub("[%s']", ""):lower()) end

function L.ValidRecipient(recipient, myName, myRealm)
    if type(recipient) ~= "string" then return false, "no recipient set" end
    local r = recipient:gsub("^%s+", ""):gsub("%s+$", "")
    if r == "" then return false, "no recipient set" end
    local name, realm = r:match("^([^%-%s%d]+)%-([^%s%-][^%s]*)$")
    if not name then return false, "recipient must be Name-Realm" end
    if #name < 2 then return false, "recipient name is too short" end
    if type(myName) ~= "string" or myName == "" or type(myRealm) ~= "string" or myRealm == "" then
        return false, "cannot read your own name to check the recipient"
    end
    if name:lower() == myName:lower() and realmKey(realm) == realmKey(myRealm) then
        return false, "recipient is this character"
    end
    return true
end

-- ---------------------------------------------------------------- whitelist

-- userIds: the Mail Items list (array of ids, or nil when that list is off).
-- scriptIds: the running script's @itemid list. -> { [id] = true }.
function L.Whitelist(userIds, scriptIds)
    local set = {}
    for _, src in ipairs({ userIds or {}, scriptIds or {} }) do
        for i = 1, #src do
            local n = tonumber(src[i])
            if n and n > 0 then set[n] = true end
        end
    end
    return set
end

-- ---------------------------------------------------------------- triggers

-- f = { free, bagsThreshold, destroyOn, destroyFree, mailCount, mailAfter,
--       rotateDue, playerDwell }
-- -> "bags" | "destroy" | "mail" | "timer" | "player" | nil
--
-- Bags first, then destroy, then mail-after-N (all three start a TRIP), then
-- the two that only move us (no trip). mail: the owner's answer 2026-10-18 --
-- "mail after N Goops", a per-script number the user types, default 1. An
-- unreadable count (nil) never fires it. An unreadable free-slot count is not "full": the bag triggers stay
-- silent and are asked again next tick, while the two position triggers do not
-- depend on the bags and may still fire.
function L.Trigger(f)
    f = f or {}
    local free = tonumber(f.free)
    if free then
        local th = tonumber(f.bagsThreshold) or 0
        if free <= th then return "bags" end
        if f.destroyOn == true then
            local dth = tonumber(f.destroyFree)
            if dth and free <= dth then return "destroy" end
        end
    end
    local mc, ma = tonumber(f.mailCount), tonumber(f.mailAfter)
    if mc and ma and ma >= 1 and mc >= ma then return "mail" end
    if f.rotateDue == true then return "timer" end
    if f.playerDwell == true then return "player" end
    return nil
end

-- ---------------------------------------------------------------- pick

-- n positions; cur = the current index (or nil); bad[i] = true for a position
-- marked bad this session; busy(i) -> a count of players seen there (0 = free,
-- nil = could not tell, which is treated as FREE: no evidence of a player is
-- not a reason to skip a spot, and the arrival check looks again).
--
-- Takes the next index AFTER cur in list order, wrapping. Skips bad and busy
-- ones. When every usable one is busy, returns the least busy (ties to list
-- order from cur). Returns nil only when every position is bad.
function L.Pick(n, cur, bad, busy)
    n = tonumber(n) or 0
    if n <= 0 then return nil end
    bad = bad or {}
    cur = tonumber(cur) or 0
    local leastI, leastC
    for step = 1, n do
        local i = ((cur + step - 1) % n) + 1
        if not bad[i] then
            local c = busy and busy(i) or 0
            c = tonumber(c) or 0
            if c <= 0 then return i end
            if not leastC or c < leastC then leastI, leastC = i, c end
        end
    end
    return leastI
end

-- ---------------------------------------------------------------- bearings

-- Signed smallest angle a - b in (-pi, pi].
function L.AngleDelta(a, b)
    local d = (a - b) % TWO_PI
    if d > math.pi then d = d - TWO_PI end
    return d
end

-- Probe `count` evenly spaced bearings with isWater(bearing) -> true / false /
-- nil, and return the ones that answered TRUE, ordered by closeness to
-- `facing` (nil facing keeps the probe order). nil from the probe is "could not
-- tell" and is never counted as water.
function L.OrderBearings(count, facing, isWater)
    count = math.max(1, math.floor(tonumber(count) or 16))
    local hits = {}
    for i = 0, count - 1 do
        local b = (i / count) * TWO_PI
        if isWater(b) == true then hits[#hits + 1] = b end
    end
    local f = tonumber(facing)
    if f then
        table.sort(hits, function(a, b)
            return math.abs(L.AngleDelta(a, f)) < math.abs(L.AngleDelta(b, f))
        end)
    end
    return hits
end

-- ---------------------------------------------------------------- modes

-- mode: the saved "nearest" / "script" (or nil = never set). hasScriptPoint:
-- the script gave an exact XYZ. Default: the script's if it has one, else the
-- nearest. "script" with no point falls back to nearest -- there is nothing
-- else it could mean.
function L.ResolveMode(mode, hasScriptPoint)
    if mode == "nearest" then return "nearest" end
    if hasScriptPoint then return "script" end
    return "nearest"
end

-- Config-safe key for a script key: Config:Get splits paths on ".", so
-- "builtin:strange_goop.lua" cannot be a path segment as it stands.
function L.ConfigKey(scriptKey)
    return (tostring(scriptKey or ""):gsub("[^%w]", "_"))
end

return L
