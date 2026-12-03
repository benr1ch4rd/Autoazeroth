-- aa/scripts/esp/list.lua -- the watch list, and its JSON import/export.
--
-- Owner, 2026-09-25: "can we make it a add to list instead of search for, then
-- users can expand their own list ... i want an import feature too, json
-- format."
--
-- === WHY A LIST BEATS A SEARCH BOX ======================================
--
-- The box was one comma-separated string. It works, and it is wrong for the
-- job it grew into: there is nowhere to record WHAT an entry was (a name you
-- typed, or a creature id you clicked), no way to mute one entry without
-- deleting it, and no way to hand your list to somebody else. Every one of
-- those is a property of a LIST and none is a property of a string.
--
-- === TWO KINDS OF ENTRY, AND WHY BOTH EXIST =============================
--
--   { id = 1860, label = "Thograth" }   an exact object id
--   { match = "boar", label = "boar" }  a case-insensitive name substring
--
-- An ID is exact and survives a rename or a localisation, and it is what the
-- Objects panel's "Add to ESP" button records -- there the object is in front
-- of you and its id is known. A SUBSTRING is what a person types, and it is
-- the only thing that can match something not currently in the world.
--
-- Neither is a superset of the other, so both stay. `enabled = false` mutes an
-- entry without losing it, which is the thing a search box could never do.
--
-- === ORDERING IS THE USER'S, NOT OURS ===================================
--
-- Entries keep insertion order and are never sorted. A list somebody has
-- arranged is a document; re-ordering it on their behalf discards information
-- they put there deliberately.
local Host, AA = ...

local ESP = AA.ESP
if not ESP then return end

local List = {}
ESP.List = List

local LOG = "ESP"
local CFG = "esp.watch"

-- A ceiling, not a target. The scan walks this list per object per bucket, so
-- an accidental 10,000-entry import must not turn a 5Hz scan into a freeze.
-- Reported when it bites rather than silently truncating.
local MAX_ENTRIES = 500

-- === STORAGE ============================================================
--
-- The profile holds the array directly. AA.Config serialises tables, so there
-- is no second encoding here: JSON is the IMPORT format, not the storage
-- format, and conflating the two is how a hand-edited profile stops loading.
function List:All()
    local v = AA.Config and AA.Config:Get(CFG, nil)
    if type(v) ~= "table" then return {} end
    return v
end

function List:Count()
    return #self:All()
end

local function save(entries)
    if AA.Config then AA.Config:Set(CFG, entries) end
    -- The scan caches a compiled form; tell it the source changed rather than
    -- have it re-read and re-lower every name on every pass.
    if ESP.Core and ESP.Core.InvalidateList then ESP.Core:InvalidateList() end
end

-- === NORMALISE ==========================================================
--
-- ONE shape out, whatever came in. Import data is user-supplied and arrives
-- from a text box, so every field is treated as untrusted: an id that is a
-- string of digits is accepted as a number, and anything unreadable is dropped
-- rather than stored as nil and indexed later.
--
-- Returns nil for an entry with NEITHER an id nor a match. An entry that can
-- never match anything is not a thing to store, it is a typo.
function List:Normalise(e)
    if type(e) ~= "table" then
        -- A bare string in the array is the obvious shorthand and costs one
        -- branch to honour: ["boar", "chest"] is two substring entries.
        if type(e) == "string" and e ~= "" then
            return { match = e, label = e, enabled = true }
        end
        return nil
    end
    local id = tonumber(e.id)
    local match = e.match or e.name
    if type(match) ~= "string" or match == "" then match = nil end
    if not (id or match) then return nil end
    return {
        id      = id,
        match   = match,
        label   = tostring(e.label or e.name or match or ("id " .. tostring(id))),
        cat     = (type(e.cat) == "string" and e.cat ~= "") and e.cat or nil,
        enabled = e.enabled ~= false,
    }
end

-- === MUTATION ===========================================================

-- True when this entry is already present. Compared on the MATCHING fields
-- only: two entries with the same id are the same watch however they were
-- labelled, and silently storing a duplicate makes the list look broken.
local function sameEntry(a, b)
    if a.id and b.id then return a.id == b.id end
    if a.id or b.id then return false end
    return tostring(a.match or ""):lower() == tostring(b.match or ""):lower()
end

-- Returns true, entry on success; false, reason otherwise.
function List:Add(spec)
    local e = self:Normalise(spec)
    if not e then return false, "needs a name or an id" end
    local all = self:All()
    for i = 1, #all do
        if sameEntry(all[i], e) then return false, "already in the list" end
    end
    if #all >= MAX_ENTRIES then
        return false, string.format("the list is full (%d entries)", MAX_ENTRIES)
    end
    all[#all + 1] = e
    save(all)
    return true, e
end

function List:RemoveAt(i)
    local all = self:All()
    if type(i) ~= "number" or i < 1 or i > #all then return false end
    table.remove(all, i)
    save(all)
    return true
end

function List:ToggleAt(i)
    local all = self:All()
    local e = all[i]
    if not e then return false end
    e.enabled = not (e.enabled ~= false)
    save(all)
    return true, e.enabled
end

function List:Clear()
    save({})
    return true
end

-- === JSON ===============================================================
--
-- ACCEPTS THREE SHAPES, because somebody pasting a list should not have to
-- guess which one we prefer:
--
--   [ {...}, {...} ]            a bare array
--   { "entries": [ {...} ] }    an object wrapping one
--   [ "boar", "chest" ]         bare strings, the obvious shorthand
--
-- REPORTS WHAT IT DID, always. A silent import cannot be told apart from a
-- failed one, and the failure people actually hit is a trailing comma -- so
-- the added/duplicate/rejected counts go back to the caller and onto the
-- panel, not into a log nobody is reading at the time.
local function json()
    return Host and Host.Utils and Host.Utils.JSON
end

function List:Import(text, replace)
    local J = json()
    if not J then return false, "no JSON decoder is available" end
    if type(text) ~= "string" or text:match("^%s*$") then
        return false, "nothing to import"
    end

    local ok, decoded = pcall(J.decode, text)
    if not ok or type(decoded) ~= "table" then
        return false, "that is not valid JSON"
    end

    local src = decoded
    if type(decoded.entries) == "table" then src = decoded.entries end
    if #src == 0 then return false, "no entries found in that JSON" end

    -- REPLACE IS DESTRUCTIVE, so it happens only after the decode has proven
    -- the input is usable. Clearing first and then failing to parse would lose
    -- the user's list to a typo.
    if replace then self:Clear() end

    local added, dupe, bad = 0, 0, 0
    for i = 1, #src do
        local okAdd, why = self:Add(src[i])
        if okAdd then added = added + 1
        elseif why == "already in the list" then dupe = dupe + 1
        else bad = bad + 1 end
    end

    AA.Log:Debug(LOG, "Import: %d added, %d duplicate, %d rejected.", added, dupe, bad)
    return true, string.format("%d added, %d already there, %d rejected", added, dupe, bad)
end

-- === THE OLD SEARCH BOX, CARRIED OVER ===================================
--
-- Before 2026-09-25 this plugin had one comma-separated `esp.filter` string.
-- Replacing a feature is not a licence to throw away what the user put into
-- it: somebody with "chair, grunt, bobber" typed in should find three list
-- entries, not an empty panel and no explanation.
--
-- ONCE, AND ONLY INTO AN EMPTY LIST. Running on every load would resurrect
-- entries the user had deliberately deleted, which is a worse bug than the one
-- this avoids. The filter key is cleared afterwards so the migration cannot
-- fire twice even if the list is later emptied by hand.
function List:MigrateLegacyFilter()
    if not AA.Config then return false end
    local raw = AA.Config:Get("esp.filter", nil)
    if type(raw) ~= "string" or raw:match("^%s*$") then return false end
    if #self:All() > 0 then
        -- A list already exists, so the user has moved on. Drop the old key
        -- rather than merge into a list they have curated.
        AA.Config:Set("esp.filter", "")
        return false
    end
    local n = 0
    for word in raw:gmatch("[^,]+") do
        word = word:match("^%s*(.-)%s*$")
        if word ~= "" and self:Add({ match = word }) then n = n + 1 end
    end
    AA.Config:Set("esp.filter", "")
    if n > 0 then
        AA.Log:Info(LOG, "Moved %d search term(s) from the old box into the watch list.", n)
    end
    return n > 0
end

-- The list as JSON, for handing to somebody else. Round-trips through Import.
function List:Export()
    local J = json()
    if not J then return nil end
    local all = self:All()
    local out = {}
    for i = 1, #all do
        local e = all[i]
        -- Only the fields that MEAN something. Writing enabled=true and a
        -- label identical to the match makes a shared list three times the
        -- size and no more useful.
        local o = { id = e.id, match = e.match }
        if e.label and e.label ~= e.match then o.label = e.label end
        if e.enabled == false then o.enabled = false end
        if e.cat then o.cat = e.cat end
        out[#out + 1] = o
    end
    local okEnc, s = pcall(J.encode, out)
    if not okEnc then return nil end
    return s
end

return List
