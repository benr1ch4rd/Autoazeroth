-- aa/scripts/object-recorder/model.lua -- the Object Recorder's BUFFER: pure
-- logic, no WoW calls, no HTTP. Tested offline by tools/test_object_recorder.lua.
--
-- Owner request 2026-11-09: every object a session meets goes to the website for
-- staff review, so the ones AANav should route round can be approved.
--
--   key      (map, entry, x, y, z rounded to whole yards). One object, one key:
--            a session sends each object ONCE however often it walks past it.
--   caps     SESSION_CAP distinct objects per session (the rest are counted in
--            `dropped`, never queued), BATCH_MAX per upload.
--   timing   a batch is due FLUSH_EVERY s after the last attempt; a failed one
--            goes back to the FRONT of the queue and the next try waits
--            FLUSH_EVERY * 2^fails, capped at BACKOFF_MAX. Never raises.
--
-- whitelist  M.Whitelist (set by script.lua from whitelist.lua) names the objects the bot NEEDS to touch --
--            quest objects, ores, herbs. They are never queued, never counted, never sent: the site would
--            only throw them away.
--
-- A record holds only what navigation needs: map, entry (the game object id),
-- name, type, x/y/z and the footprint r/h. Nothing about the character.
local _, AA = ...

local M = {}

M.SESSION_CAP = 5000
M.BATCH_MAX = 500
M.FLUSH_EVERY = 180      -- s between uploads
M.BACKOFF_MAX = 1800     -- s, the longest a failure makes the next try wait
M.NAME_MAX = 64

-- The text test as well: tools/lua51 compares NaN as equal to itself (and
-- inside the range), so `v == v` alone lets one through there.
local function finite(v)
    return type(v) == "number" and v == v and v > -1e7 and v < 1e7
        and not tostring(v):find("[nN]")
end

local function round(v) return math.floor(v + 0.5) end
local function tenth(v) return math.floor(v * 10 + 0.5) / 10 end

function M.Key(map, entry, x, y, z)
    return string.format("%d:%d:%d:%d:%d", map, entry, round(x), round(y), round(z or 0))
end

function M.New()
    return {
        seen = {},          -- key -> true, for the whole session
        seenN = 0,
        queue = {},         -- records waiting to go, oldest first
        dropped = 0,        -- distinct objects refused by SESSION_CAP
        sent = 0,           -- records the site accepted
        fails = 0,          -- consecutive failed uploads
        lastAttempt = nil,  -- clock of the last upload attempt
        inflight = nil,     -- the batch being uploaded, until its answer
    }
end

-- o = { map, entry|id, name, t|type, x, y, z, r, h }. Returns true when queued.
function M.Observe(st, o)
    if type(st) ~= "table" or type(o) ~= "table" then return false end
    local map, entry = o.map, o.entry or o.id
    if not (finite(map) and map >= 0 and map == math.floor(map)) then return false end
    if not (finite(entry) and entry > 0 and entry == math.floor(entry)) then return false end
    if not (finite(o.x) and finite(o.y)) then return false end
    if o.x == 0 and o.y == 0 then return false end
    local z = finite(o.z) and o.z or nil
    if z == nil then return false end     -- no height: cannot be placed on a floor
    -- Keyed on the tenths that are SENT, so Clear can rebuild the same key.
    local W = M.Whitelist
    if W and W.Has(o.flavour, entry, o.name, o.type or o.t) then return false end
    local key = M.Key(map, entry, tenth(o.x), tenth(o.y), tenth(z))
    if st.seen[key] then return false end
    if st.seenN >= M.SESSION_CAP then
        st.dropped = st.dropped + 1
        return false
    end
    st.seen[key] = true
    st.seenN = st.seenN + 1
    local rec = { map = map, entry = entry, x = tenth(o.x), y = tenth(o.y), z = tenth(z) }
    if type(o.name) == "string" and o.name ~= "" then rec.name = o.name:sub(1, M.NAME_MAX) end
    local t = o.type or o.t
    if finite(t) and t >= 0 and t == math.floor(t) then rec.type = t end
    if finite(o.r) and o.r > 0 then rec.r = tenth(o.r) end
    if finite(o.h) and o.h > 0 then rec.h = tenth(o.h) end
    st.queue[#st.queue + 1] = rec
    return true
end

-- How long after the last attempt the next one may go.
function M.Wait(st)
    if st.fails <= 0 then return M.FLUSH_EVERY end
    local w = M.FLUSH_EVERY * (2 ^ st.fails)
    if w > M.BACKOFF_MAX then w = M.BACKOFF_MAX end
    return w
end

-- Is an upload due at `now`? `force` (logout / unload) skips the clock but not
-- an upload already in flight or an empty queue.
function M.Due(st, now, force)
    if st.inflight or #st.queue == 0 then return false end
    if force then return true end
    if not finite(now) then return false end
    if st.lastAttempt == nil then
        -- The first batch waits one interval too, so a short session that
        -- meets a town's objects sends them once, not in dribs.
        st.lastAttempt = now
        return false
    end
    return now - st.lastAttempt >= M.Wait(st)
end

-- Take the next batch (at most BATCH_MAX, oldest first) and mark it in flight.
function M.Take(st, now)
    if st.inflight or #st.queue == 0 then return nil end
    local n = math.min(M.BATCH_MAX, #st.queue)
    local batch, rest = {}, {}
    for i = 1, #st.queue do
        if i <= n then batch[#batch + 1] = st.queue[i] else rest[#rest + 1] = st.queue[i] end
    end
    st.queue = rest
    st.inflight = batch
    if finite(now) then st.lastAttempt = now end
    return batch
end

-- The answer to the batch in flight. ok = the site took it; anything else puts
-- it back at the front for a later, slower retry.
function M.Done(st, ok)
    local batch = st.inflight
    st.inflight = nil
    if not batch then return end
    if ok then
        st.fails = 0
        st.sent = st.sent + #batch
        return
    end
    st.fails = st.fails + 1
    local q = {}
    for i = 1, #batch do q[#q + 1] = batch[i] end
    for i = 1, #st.queue do q[#q + 1] = st.queue[i] end
    st.queue = q
end

-- Turn the switch off: drop what is waiting (it is never sent). Those objects
-- leave the seen set too, so switching back on records them again.
function M.Clear(st)
    for i = 1, #st.queue do
        local r = st.queue[i]
        local key = M.Key(r.map, r.entry, r.x, r.y, r.z)
        if st.seen[key] then st.seen[key] = nil; st.seenN = st.seenN - 1 end
    end
    st.queue = {}
end

if AA then AA.ObjectRecorderModel = M end
return M
