-- aa/systems/npc_capture.lua -- AA.NpcCapture
--
-- USER-CAPTURED SERVICE NPCs: target one, press a button, and its id and world
-- position are written down and merged into AA.ServiceNPCData so Travel can
-- walk to it.
--
-- === WHY THIS HAS TO EXIST, AND IT IS NOT A CONVENIENCE =================
--
-- aa/data/classic_beta/service_npcs.lua is generated from CLIENT FILES ONLY,
-- and its own header records what that cannot reach. Two categories matter
-- here and both are quoted from it verbatim:
--
--   repair : "NOT DERIVABLE from client data. Repair is an npcFlag
--            (UNIT_NPC_FLAG_REPAIR), and npcFlags are server state:
--            UnitNpcFlags is nil on this client and ObjectFlags(o) measured 0
--            for every creature. The WDB subname does not carry it either --
--            'Weaponsmith' and 'Armorer' are vendors as often as repairers.
--            Left EMPTY rather than guessed."
--   banker : "nothing harvested yet"
--
-- NOTE 2026-10-31: the quote stands for client FILES, and UnitNpcFlags is still
-- nil, but neither reader it names is NilName's NPCFlags, which does read service
-- flags on retail. NPCFlags is unmeasured on classic, so "the client refuses"
-- below is the state of what has been tried, not a proven limit.
--
-- So repair has ZERO rows and no scraper run will ever add one. The only thing
-- that knows a given NPC repairs is a PLAYER STANDING IN FRONT OF IT. That is
-- what this system is: the human supplies the fact the client refuses to.
--
-- ADDED 2026-10-07: there is now a second, weaker source. The RestedXP guides
-- the user has installed name merchants, and say "repair" at some of them;
-- aa/systems/guide_services.lua merges those in beside the captures. A guide's
-- repair row is a CLAIM (`claimed = true`) and Travel ranks it below every row
-- from this file. A capture is still the only CONFIRMED repairer that survives
-- a reload.
--
-- === IT ADDS, IT NEVER OVERWRITES =======================================
--
-- Captures are merged into AA.ServiceNPCData.categories at load, APPENDED to
-- whatever the generated table already holds. Nothing generated is edited or
-- removed, so re-running the scraper cannot lose a capture and a capture
-- cannot mask a scraped row. Travel picks the NEAREST of the combined list,
-- which is the behaviour it already had.
--
-- === STORAGE =============================================================
--
-- One Lua file per category under user_npcs/, written and read the same way
-- AA.Routes does it: WriteFile, then READ IT BACK AND COMPARE, because a
-- silent write failure must never look like a save. AA.ROOT is already
-- per-flavour (scripts/autoazerothV2/<flavour>/), so a classic capture cannot
-- leak into retail's table -- the exact fault that had a classic client
-- navigating to retail coordinates before service_npcs.lua was split.
local Host, AA = ...

local NpcCapture = {}
AA.NpcCapture = NpcCapture

local LOG = "NpcCapture"

NpcCapture.DIR = AA.ROOT .. "user_npcs"

-- The categories a user can capture into. Deliberately a WHITELIST that
-- mirrors the generated table's own category names -- Travel looks its
-- destinations up by these exact strings (see travel.lua's `service` mapping),
-- so a free-text category would write a file nothing ever reads.
NpcCapture.CATEGORIES = {
    { key = "repair",             label = "Repair",            hint = "Anvil icon on the vendor -- the one that can fix your gear. NOT derivable from client data, so this is the only way it is ever known." },
    { key = "innkeeper",          label = "Innkeeper",         hint = "Sets your hearthstone and sells food. Capture the one you actually bind to." },
    { key = "vendor",             label = "Vendor",            hint = "General goods / sells and buys junk." },
    { key = "banker",             label = "Banker",            hint = "Bank access. The generated table has none of these yet." },
    { key = "auctioneer",         label = "Auctioneer",        hint = "Auction house." },
    { key = "flightmaster",       label = "Flight Master",     hint = "Taxi node. The generated table has these from TaxiNodes.db2, but those are flight-POINT positions -- measured 2.96 yd from the NPC at Thelsamar. A capture is the NPC itself." },
    { key = "stable_master",      label = "Stable Master",     hint = "Hunter pet stabling." },
    { key = "class_trainer",      label = "Class Trainer",     hint = "Your own class's trainer." },
    { key = "profession_trainer", label = "Profession Trainer",hint = "Any profession trainer." },
    { key = "guild_master",       label = "Guild Master",      hint = "Guild registration." },
    { key = "mailbox",            label = "Mailbox",           hint = "A GameObject rather than a creature -- target is not possible, so this one is captured from the nearest mailbox instead." },
}

local VALID = {}
for i = 1, #NpcCapture.CATEGORIES do VALID[NpcCapture.CATEGORIES[i].key] = true end

function NpcCapture.IsCategory(key) return VALID[key] == true end

-- ---------------------------------------------------------------- utilities

local function readFile(path)
    if type(ReadFile) ~= "function" then return nil end
    local ok, text = pcall(ReadFile, path)
    if ok and type(text) == "string" and text ~= "" then return text end
    return nil
end

-- Laundered string read. Every WoW-API return here can be a Secret on this
-- client ([CBAPI-3]), and a secret used as a table key forbids the whole table
-- permanently -- so nothing reaches storage without going through AA.Unwrap.
local function str(v)
    local out = v
    if AA.Unwrap then local ok, u = pcall(AA.Unwrap, v) if ok then out = u end end
    if type(out) ~= "string" or out == "" then return nil end
    return out
end

local function num(v)
    if AA.UnwrapNum then local ok, u = pcall(AA.UnwrapNum, v) if ok then v = u end end
    return tonumber(v)
end

-- ------------------------------------------------------------------ capture

-- Read the player's CURRENT TARGET as a capturable row, or nil + why.
--
-- EVERY FAILURE IS NAMED. "Nothing happened" on a button press is the worst
-- possible outcome here, because the user cannot tell a missing target from a
-- broken button -- so each guard returns a sentence the window prints.
function NpcCapture.FromTarget()
    if not AA.SafeBool(false, UnitExists, "target") then
        return nil, "no target -- click the NPC first"
    end
    if AA.SafeBool(false, UnitIsDead, "target") then
        return nil, "that target is dead"
    end
    if AA.SafeBool(false, UnitIsPlayer, "target") then
        return nil, "that is a player, not an NPC"
    end

    local name = str(UnitName and UnitName("target"))
    if not name then return nil, "could not read the target's name" end

    local guid = str(UnitGUID and UnitGUID("target"))

    -- POSITION AND ID COME FROM THE OBJECT MANAGER, not from a Unit API.
    -- ObjectPosition needs a pointer and the Unit APIs reject one ([V2SYS-2.2]),
    -- so the target is matched into the OM by GUID -- exact -- and only falls
    -- back to a name match when the GUID is unreadable.
    local entry = NpcCapture._findUnit(guid, name)
    if not entry then
        return nil, ("'%s' is not in the object manager right now -- step closer and retry"):format(name)
    end

    local x, y, z = num(entry.x), num(entry.y), num(entry.z)
    if not (x and y and z) then return nil, "the target's position is unreadable" end
    if x == 0 and y == 0 and z == 0 then
        -- The (0,0,0) read that sent V1 flying at the map centre. Never store it.
        return nil, "the target's position read as (0,0,0) -- not storing that"
    end

    local mapId = AA.Travel and AA.Travel.PlayerMapID and AA.Travel:PlayerMapID()
    if not tonumber(mapId) then return nil, "map id unreadable" end

    local row = { n = name, x = x, y = y, z = z, m = tonumber(mapId) }
    local id = num(entry.id)
    if id and id > 0 then row.id = id end
    -- The subname ("Innkeeper", "Weaponsmith") is what makes a row readable
    -- later. Optional: absent is fine, wrong is not.
    local sub = str(entry.subname)
    if sub then row.s = sub end
    return row
end

-- The mailbox the player is STANDING AT, as a capturable row, or nil + why.
--
-- A mailbox is a gameobject: it cannot be targeted, so FromTarget can never
-- capture one. The Route Recorder's Services window (grinding v1, spec D3)
-- sets a route's Mailbox slot from this. `maxYd` defaults to 10 -- "Set
-- nearest" means the box beside you, not one across the square that the
-- object manager happens to rank first.
function NpcCapture.FromNearestMailbox(maxYd)
    maxYd = tonumber(maxYd) or 10
    local OM = AA.ObjectManager
    if not (OM and OM.NearestByName) then return nil, "the object manager is not loaded" end
    local okN, obj, d = pcall(function() return OM:NearestByName("gameobjects", "mailbox") end)
    if not okN or not obj then return nil, "no mailbox in sight -- stand next to one" end
    d = num(d)
    if not d then return nil, "the distance to the mailbox is unreadable" end
    if d > maxYd then
        return nil, ("the nearest mailbox is %.0f yd away -- stand within %d yd of it"):format(d, maxYd)
    end
    local e = NpcCapture._row(obj)
    local x, y, z = num(e.x), num(e.y), num(e.z)
    if not (x and y and z) then return nil, "the mailbox's position is unreadable" end
    if x == 0 and y == 0 and z == 0 then
        return nil, "the mailbox's position read as (0,0,0) -- not storing that"
    end
    local mapId = AA.Travel and AA.Travel.PlayerMapID and AA.Travel:PlayerMapID()
    if not tonumber(mapId) then return nil, "map id unreadable" end
    local name
    pcall(function() name = str(obj.name) end)
    local row = { n = name or "Mailbox", x = x, y = y, z = z, m = tonumber(mapId) }
    local id = num(e.id)
    if id and id > 0 then row.id = id end
    return row
end

-- Match the target into the object manager. GUID first because it is exact;
-- name second because a GUID that will not launder must not make capture
-- impossible.
function NpcCapture._findUnit(guid, name)
    local OM = AA.ObjectManager
    if not OM then return nil end
    for _, bucket in ipairs({ "units", "friends", "allEnemies" }) do
        local ok, list = pcall(function() return OM:List(bucket) end)
        if ok and type(list) == "table" then
            for i = 1, #list do
                local o = list[i]
                if guid then
                    local og; pcall(function() og = str(o.guid) end)
                    if og and og == guid then return NpcCapture._row(o) end
                end
            end
        end
    end
    if not name then return nil end
    for _, bucket in ipairs({ "units", "friends", "allEnemies" }) do
        local ok, list = pcall(function() return OM:List(bucket) end)
        if ok and type(list) == "table" then
            for i = 1, #list do
                local o = list[i]
                local on; pcall(function() on = str(o.name) end)
                if on and on == name then return NpcCapture._row(o) end
            end
        end
    end
    return nil
end

function NpcCapture._row(o)
    local r = {}
    pcall(function() r.x, r.y, r.z = o.x, o.y, o.z end)
    if not r.x then
        pcall(function()
            local p = o.pointer or o
            r.x, r.y, r.z = ObjectPosition(p)
        end)
    end
    pcall(function() r.id = ObjectId(o.pointer or o) end)
    pcall(function() r.subname = o.subname end)
    return r
end

-- ------------------------------------------------------------------ storage

NpcCapture._data = NpcCapture._data or {}

local function fileFor(category) return NpcCapture.DIR .. "/" .. category .. ".lua" end

-- Serialised as a Lua table literal, one row per line, matching the generated
-- file's own row shape exactly ({n=,id=,x=,y=,z=,m=,s=}) so the two lists are
-- interchangeable to every reader.
local function serialize(category, rows)
    local out = {
        "-- aa user_npcs/" .. category .. ".lua -- CAPTURED IN GAME by AA.NpcCapture.",
        "-- Written by the Route Recorder's NPC window. Safe to hand-edit, but",
        "-- the coordinates came from the object manager and a typo here walks",
        "-- the character somewhere real.",
        "return {",
    }
    for i = 1, #rows do
        local r = rows[i]
        local parts = { ("n=%q"):format(tostring(r.n or "?")) }
        if r.id then parts[#parts + 1] = ("id=%d"):format(r.id) end
        parts[#parts + 1] = ("x=%.2f"):format(r.x or 0)
        parts[#parts + 1] = ("y=%.2f"):format(r.y or 0)
        parts[#parts + 1] = ("z=%.2f"):format(r.z or 0)
        parts[#parts + 1] = ("m=%d"):format(r.m or 0)
        if r.s then parts[#parts + 1] = ("s=%q"):format(tostring(r.s)) end
        -- `r`: what a merchant window answered to CanMerchantRepair() at this
        -- NPC (service_learn.lua). Written only when it was a definite true or
        -- false; absent means nobody has asked, which is not "no".
        if r.r == true then parts[#parts + 1] = "r=true"
        elseif r.r == false then parts[#parts + 1] = "r=false" end
        out[#out + 1] = "  {" .. table.concat(parts, ",") .. "},"
    end
    out[#out + 1] = "}"
    out[#out + 1] = ""
    return table.concat(out, "\n")
end

function NpcCapture:Load(category)
    if not VALID[category] then return {} end
    if self._data[category] then return self._data[category] end
    local rows = {}
    local text = readFile(fileFor(category))
    if text then
        local chunk = loadstring or load
        local ok, fn = pcall(chunk, text, category)
        if ok and type(fn) == "function" then
            local okRun, res = pcall(fn)
            if okRun and type(res) == "table" then rows = res end
        end
        if #rows == 0 then
            AA.Log:Warn(LOG, "user_npcs/%s.lua did not parse into rows, ignoring it rather than starting "
                .. "from empty, so nothing is silently lost.", category)
        end
    end
    self._data[category] = rows
    return rows
end

function NpcCapture:List(category) return self:Load(category) end

function NpcCapture:Save(category)
    if not VALID[category] then return false, "unknown category" end
    if type(WriteFile) ~= "function" then return false, "WriteFile unavailable" end
    pcall(CreateDirectory, self.DIR)
    local rows = self:Load(category)
    local text = serialize(category, rows)
    local path = fileFor(category)
    local ok, err = pcall(WriteFile, path, text, false)
    if not ok then return false, tostring(err) end
    -- Read back and compare: a silent write failure must not look like a save.
    if readFile(path) ~= text then return false, "write did not verify" end
    return true
end

-- Add a captured row. Returns ok, message.
function NpcCapture:Add(category, row)
    if not VALID[category] then return false, "unknown category" end
    if type(row) ~= "table" then return false, "nothing to add" end
    local rows = self:Load(category)

    -- Dedupe on id+map when there is an id, on position otherwise. Capturing
    -- the same innkeeper twice should update it, not grow the file forever.
    for i = 1, #rows do
        local r = rows[i]
        local sameId  = row.id and r.id and r.id == row.id and r.m == row.m
        local samePos = (not row.id) and r.m == row.m
            and math.abs((r.x or 0) - row.x) < 2 and math.abs((r.y or 0) - row.y) < 2
        if sameId or samePos then
            rows[i] = row
            local ok, err = self:Save(category)
            if not ok then return false, err end
            self:Merge()
            return true, ("updated %s in %s"):format(tostring(row.n), category)
        end
    end

    rows[#rows + 1] = row
    local ok, err = self:Save(category)
    if not ok then return false, err end
    self:Merge()
    return true, ("saved %s to %s (%d total)"):format(tostring(row.n), category, #rows)
end

function NpcCapture:Remove(category, index)
    local rows = self:Load(category)
    if not rows[index] then return false, "no such row" end
    local gone = rows[index].n
    table.remove(rows, index)
    local ok, err = self:Save(category)
    if not ok then return false, err end
    self:Merge()
    return true, ("removed %s"):format(tostring(gone))
end

-- ------------------------------------------------------------------- merge

-- Splice every captured row into AA.ServiceNPCData.categories.
--
-- APPEND ONLY, and idempotent: rows already spliced carry `_user = true` and
-- are stripped before re-adding, so calling this repeatedly (every capture
-- does) cannot duplicate them into the live table.
function NpcCapture:Merge()
    local data = AA.ServiceNPCData
    if not (data and type(data.categories) == "table") then return false end
    for key in pairs(VALID) do
        local rows = self:Load(key)
        local list = data.categories[key]
        if type(list) ~= "table" then
            -- A category the generated file OMITTED (repair is the whole point
            -- of this system). Creating it here is what makes a captured
            -- repair NPC reachable at all.
            list = {}
            data.categories[key] = list
        end
        for i = #list, 1, -1 do
            if list[i] and list[i]._user then table.remove(list, i) end
        end
        for i = 1, #rows do
            local r = rows[i]
            list[#list + 1] = { n = r.n, id = r.id, x = r.x, y = r.y, z = r.z,
                                m = r.m, s = r.s, r = r.r, _user = true }
        end
    end
    return true
end

function NpcCapture:Count(category) return #self:Load(category) end

-- ---------------------------------------------------------------- side files
--
-- A small Lua file kept BESIDE the captures (user_npcs/_<name>.lua), for a
-- system that learns something about service NPCs which is not itself a
-- capture -- AA.ServiceClaims keeps "this listed NPC was not there" here. Same
-- storage and the same rule as Save: write, READ IT BACK AND COMPARE. Not a
-- category: nothing here is merged into AA.ServiceNPCData or shown in the
-- Route Recorder's list.
local function auxFile(name) return NpcCapture.DIR .. "/_" .. tostring(name) .. ".lua" end

-- The table the file returns, or nil when there is none or it does not parse.
function NpcCapture:ReadAux(name)
    local text = readFile(auxFile(name))
    if not text then return nil end
    local chunk = loadstring or load
    local ok, fn = pcall(chunk, text, tostring(name))
    if not (ok and type(fn) == "function") then return nil end
    local okRun, res = pcall(fn)
    if okRun and type(res) == "table" then return res end
    return nil
end

function NpcCapture:WriteAux(name, text)
    if type(text) ~= "string" then return false, "nothing to write" end
    if type(WriteFile) ~= "function" then return false, "WriteFile unavailable" end
    pcall(CreateDirectory, self.DIR)
    local path = auxFile(name)
    local ok, err = pcall(WriteFile, path, text, false)
    if not ok then return false, tostring(err) end
    if readFile(path) ~= text then return false, "write did not verify" end
    return true
end

function NpcCapture:Init()
    -- Merge once at load so a capture from a previous session is live without
    -- the Route Recorder plugin ever being opened.
    local ok = self:Merge()
    if ok then
        local total = 0
        for key in pairs(VALID) do total = total + self:Count(key) end
        if total > 0 then
            AA.Log:Info(LOG, "%d captured service NPC(s) merged into the travel table.", total)
        end
    end
    return self
end

return NpcCapture
