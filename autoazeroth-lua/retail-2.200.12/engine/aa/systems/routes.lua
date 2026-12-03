-- aa/systems/routes.lua
-- AA.Routes -- the SHARED store for recorded routes (owner request 2026-09-15).
--
-- The Route Recorder plugin (aa/scripts/route-recorder/) WRITES these files;
-- Fishing, the Gatherer (Herb & Miner) and Mount Farms READ them. The store is
-- an engine system rather than part of the plugin so a script can read routes
-- whether or not the recorder is loaded.
--
-- === ONE FILE PER ROUTE, IN THE GATHERER'S EXISTING FORMAT ================
--
-- Directory: /scripts/autoazerothV2/<flavour>/user_routes -- the folder the Gatherer's
-- RouteRegistry already scans as "My Routes", OUTSIDE aa/scripts so a script
-- update can never overwrite a user's recording. Format: the Gatherer's
-- AA.HerbMinerRouteFile shape -- `-- @key value` header lines then
-- `return { {x, y, z}, ... }` in WORLD coordinates -- so a route recorded for
-- gathering is picked up by the Gatherer's route dropdown with no conversion.
-- Headers added by this store (older parsers ignore unknown keys):
--   @purpose     gathering | fishing | mount_farm | general
--   @description one line
--   @uimap       uiMap id where recording started (C_Map.GetBestMapForUnit)
--   @zone        that uiMap's name
--   @zones       every zone name the recording passed through, "|"-separated
--   @map         instance/continent map id (GetInstanceInfo 8th return) -- the
--                id AANav and the Gatherer's @map already use. ABSENT (or
--                unreadable) is UNKNOWN -- meta.map nil, never 0: 0 is a real
--                map (Eastern Kingdoms), and an unknown map must not make
--                Travel:GoToPoint refuse a slot walk on another continent.
--   @expansion   expansion name (aa/data/uimap_expansion.lua), user-overridable
--   @created     date the file was first saved
--   @vendor / @repair / @mailbox / @bank   x, y, z of an optional service
--                slot, each with @<slot>id and @<slot>name (see SLOTS below)
--   @grindcentre x, y, z   a GRINDING route's single grind centre, with
--   @grindradius N         the radius in yards (1..300),
--   @grindreturn area      (optional) wait anywhere inside the area, not only at the centre,
--   @grindarrive N         (optional) how close to the centre counts as "back" (yards)
--                WoW: Forever only (see GRIND AREA below); absent = a plain route.
--   @grindstyle radius|loop   a GRINDING route's style (Forever only): "radius" = Radius Farm
--                (the centre above, farmed to its radius), "loop" = Looped Route (the
--                route's own points, walked as a loop). Absent: a @grindcentre means
--                radius (what 1.25.8 wrote), no centre means loop (every older route).
--   @grindzone x, y, z, R | label   one line PER RADIUS ZONE of a Radius Farm, in
--                visiting order (owner, 2026-11-09: "make the lower UI the same as
--                Looped route so we can set MULTIPLE radius zones"). Zone 1 is also
--                written as @grindcentre / @grindradius so a build from before zones
--                still reads a valid one-centre farm. A file with a centre and no
--                @grindzone line is ONE zone (the migration on read).
--   @grindblacklist x, y, z, R | label   one line PER NO-GO CIRCLE of a GRINDING route
--                (Forever only, BOTH styles; the grinder never targets, pulls or paths
--                into it). R is clamped to 5..60 yards on read; a malformed line is
--                ignored; absent = no blacklist. Written after @grindstyle.
--   @grindmoveon N   (optional) seconds with nothing to fight at a zone's centre
--                before the grinder moves on to the next zone (multi-zone only)
--
-- NEVER EXECUTED. A route file is user-editable and shareable, so it is read by
-- PATTERN SCAN for numbers only -- the same rule and reason as
-- aa/scripts/gatherer/route_file.lua (an inline loop could hang the client, a
-- string bomb could OOM it, even under an empty environment).
local Host, AA = ...

local Routes = {}
AA.Routes = Routes

Routes.DIR = AA.ROOT .. "user_routes"
local LOG = "Routes"

-- What a route is FOR. `key` is what is stored; order is the dropdown order.
-- GRINDING WAS ASKED FOR AND COULD NEVER BE ANSWERED. aa/scripts/grinding.lua
-- has called AA.Routes:List("grinding") since it was written, but "grinding" was
-- not a key here -- so Serves() below could only ever match a route tagged
-- `general`, the recorder offered no way to tag one, and the Grinding panel's
-- route dropdown showed whatever the Gatherer happened to have recorded.
--
-- Owner, 2026-09-28: "route recorder plugin, can we set an option for 'Grinding'
-- too, then the grinding script feeds from these grinding routes".
--
-- Adding the key is the whole change: the recorder builds its dropdown straight
-- from this table (route-recorder/window.lua:122), Serves() is keyed on it, and
-- the Grinding panel already filters on it. Nothing else needs touching, which
-- is the point of there being one list.
Routes.PURPOSES = {
    { key = "gathering",  label = "Gathering (Herb & Miner)" },
    { key = "grinding",   label = "Grinding (kill & loot)" },
    { key = "fishing",    label = "Fishing (pool patrol)" },
    -- 2026-10-18: a rare-drop fishing script -- fixed positions plus @item /
    -- @itemid / @mailbox / @vendor headers, read by
    -- aa/systems/fishing_rare_logic.lua (which also takes the optional 4th
    -- number, the facing). It needs at least one @itemid to run, which the
    -- Route Recorder does not write: add it to the file by hand.
    { key = "fishing_rare", label = "Fishing (rare drops)" },
    { key = "mount_farm", label = "Mount Farm" },
    { key = "general",    label = "General (any script)" },
}
local PURPOSE_OK = {}
for _, p in ipairs(Routes.PURPOSES) do PURPOSE_OK[p.key] = true end

-- ---------------------------------------------------------------- text helpers

-- Header values are one line of printable ASCII: a newline would end the
-- header early, and the deploy/patch path mangles non-ASCII.
local function clean(s, maxLen)
    s = tostring(s or "")
    s = s:gsub("[\r\n\t]", " "):gsub("[^\32-\126]", "?")
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    if maxLen and #s > maxLen then s = s:sub(1, maxLen) end
    return s
end
Routes.Clean = clean

local function slugify(name)
    local s = clean(name, 48):lower():gsub("[^%w%-]+", "-"):gsub("%-+", "-")
    s = s:gsub("^%-", ""):gsub("%-$", "")
    return (s ~= "") and s or "route"
end

-- ---------------------------------------------------------------- service slots
--
-- === A ROUTE CAN NAME ITS OWN MERCHANTS (grinding v1, spec D2) ============
--
-- docs/superpowers/specs/2026-10-21-grinding-v1-design.md. Five optional
-- slots (@ammo is the ammo vendor), in display order. Each is three header lines:
--   -- @vendor      -9459.12, 45.31, 56.84
--   -- @vendorid    1247
--   -- @vendorname  Innkeeper Farley
-- The XYZ line is EXACTLY the shape aa/systems/fishing_rare_logic.lua already
-- reads for its @mailbox / @vendor (end-anchored "x, y, z"), so id and name go
-- on keys of their own: appending them to the XYZ value would break that
-- parser. The header pattern is @(%w+), so the keys cannot have underscores.
--
-- A slot exists only when its XYZ parses. An id or name without one is
-- dropped -- there is nowhere to walk to.
-- @innkeeper (2026-11-24, the Baneto grind-profile port): the route's food and
-- drink stop. Like @ammo, a set slot is the owner's say-so that it sells what a
-- food trip wants (GrindLogic.VendorSlot), so no stock record is needed.
Routes.SLOTS = { "vendor", "repair", "mailbox", "bank", "ammo", "innkeeper" }
local SLOT_OK = {}
for _, k in ipairs(Routes.SLOTS) do SLOT_OK[k] = true end

local function slotXYZ(v)
    v = tostring(v or ""):gsub("%s*%-%-.*$", "")
    local a, b, c = v:match("^%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)%s*$")
    a, b, c = tonumber(a), tonumber(b), tonumber(c)
    if a and b and c then return a, b, c end
    return nil
end

-- One header line into the raw slot table. -> true when it was a slot key.
local function readSlotKey(raw, k, v)
    local base, part = k, "xyz"
    if not SLOT_OK[base] then
        base = k:match("^(%a-)id$")
        part = "id"
        if not (base and SLOT_OK[base]) then
            base = k:match("^(%a-)name$")
            part = "name"
        end
        if not (base and SLOT_OK[base]) then return false end
    end
    local s = raw[base] or {}
    raw[base] = s
    if part == "xyz" then
        s.x, s.y, s.z = slotXYZ(v)
    elseif part == "id" then
        local n = tonumber(v)
        if n and n > 0 and n == math.floor(n) then s.id = n end
    else
        if v ~= "" then s.name = v end
    end
    return true
end

-- ---------------------------------------------------------------- grind area
--
-- A Grinding route can carry ONE grind centre instead of a waypoint trail
-- (owner, 2026-11-07). It is part of the route FILE so a shared route carries
-- it. ADDITIVE: a file without the headers loads exactly as before, and older
-- parsers skip unknown keys.
--
-- WoW: Forever only. Retail never reads the headers (ParseText leaves
-- meta.grind nil) and never writes them (Serialize), so a retail route file is
-- byte-for-byte what it was. The flavour test is the engine's own:
-- AA.Flavour:IsClassic() == true; unknown or retail is NOT Forever.
--
-- meta.grind = { x, y, z, radius, back = true|false, arrive = yards }
-- back = false is "@grindreturn area"; arrive is nil when the file has none.
--
-- meta.grindstyle = "radius" | "loop" on a Grinding route (Forever only; nil
-- anywhere else, so retail never sees it) and meta.grindstyleExplicit = true
-- when the file carried a valid @grindstyle line. Only the ACTIVE style's data
-- is written: radius writes the centre headers, loop writes none.
Routes.GRIND_MAX_RADIUS = 300      -- = AA.Grind.cfg.MAX_RADIUS (grind_centre.lua)
Routes.GRIND_ARRIVE_MIN, Routes.GRIND_ARRIVE_MAX = 3, 20

local function isForever()
    local ok, v = pcall(function()
        local F = AA.Flavour
        return F and F.IsClassic and F:IsClassic()
    end)
    return ok and v == true
end

local function finite(n) return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge end

-- The raw header values -> meta.grind, or nil when there is no usable centre.
Routes.GRIND_STYLES = { radius = true, loop = true }

local function buildGrind(raw)
    if not (raw.x and raw.y and raw.z) then return nil end
    local r = tonumber(raw.radius)
    if not (finite(r) and r > 0 and r <= Routes.GRIND_MAX_RADIUS) then return nil end
    local g = { x = raw.x, y = raw.y, z = raw.z, radius = r, back = raw.back ~= false }
    local a = tonumber(raw.arrive)
    if finite(a) then
        g.arrive = math.max(Routes.GRIND_ARRIVE_MIN, math.min(Routes.GRIND_ARRIVE_MAX, a))
    end
    return g
end

-- ---- radius zones (a Radius Farm with several areas, visited in order)
--
-- meta.grindzones = { { x, y, z, radius, label }, ... } on a Grinding route
-- (Forever only), zone 1 first. meta.grind stays zone 1 plus the route-wide
-- back / arrive, so every reader written for one centre keeps working.
Routes.GRIND_MOVEON_MIN, Routes.GRIND_MOVEON_MAX = 5, 600
Routes.GRIND_ZONE_LABEL_MAX = 40

-- "x, y, z, R | label" -> { x, y, z, radius, label } | nil (a bad line is no
-- zone, never a guess).
local function parseZone(v)
    v = tostring(v or "")
    local nums, label = v, nil
    local bar = v:find("|", 1, true)
    if bar then nums, label = v:sub(1, bar - 1), v:sub(bar + 1) end
    local a, b, c, r = nums:match("^%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)%s*,%s*([%d.]+)%s*$")
    a, b, c, r = tonumber(a), tonumber(b), tonumber(c), tonumber(r)
    if not (finite(a) and finite(b) and finite(c) and finite(r)) then return nil end
    if r <= 0 or r > Routes.GRIND_MAX_RADIUS then return nil end
    local z = { x = a, y = b, z = c, radius = r }
    label = label and clean(label, Routes.GRIND_ZONE_LABEL_MAX):gsub("|", "/") or ""
    if label ~= "" then z.label = label end
    return z
end
Routes.ParseZone = parseZone

local function zoneLine(z)
    if type(z) ~= "table" then return nil end
    local x, y, zz, r = tonumber(z.x), tonumber(z.y), tonumber(z.z), tonumber(z.radius)
    if not (finite(x) and finite(y) and finite(zz) and finite(r)) or r <= 0 or r > Routes.GRIND_MAX_RADIUS then
        return nil
    end
    local line = ("-- @grindzone %.2f, %.2f, %.2f, %d"):format(x, y, zz, math.floor(r + 0.5))
    local label = clean(z.label, Routes.GRIND_ZONE_LABEL_MAX):gsub("|", "/")
    if label ~= "" then line = line .. " | " .. label end
    return line
end

-- ---- blacklist zones (no-go circles; both grind styles)
--
-- "-- @grindblacklist x, y, z, R | label". Unlike parseZone an out-of-range radius is
-- CLAMPED to BLACKLIST_MIN..BLACKLIST_MAX (second return = true when it was), so a
-- hand-edited file never silently loses a circle; a malformed line is no zone.
Routes.BLACKLIST_MIN, Routes.BLACKLIST_MAX = 5, 60
-- At most this many @grindblacklist zones are read from one file (a hand-edited
-- file cannot make every grind walk test hundreds of circles); the rest are
-- ignored with one log line.
Routes.BLACKLIST_CAP = 64

function Routes.ParseBlacklistLine(v)
    v = tostring(v or "")
    local nums, label = v, nil
    local bar = v:find("|", 1, true)
    if bar then nums, label = v:sub(1, bar - 1), v:sub(bar + 1) end
    local a, b, c, r = nums:match("^%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)%s*,%s*([%d.]+)%s*$")
    a, b, c, r = tonumber(a), tonumber(b), tonumber(c), tonumber(r)
    if not (finite(a) and finite(b) and finite(c) and finite(r)) then return nil end
    local cr = math.max(Routes.BLACKLIST_MIN, math.min(Routes.BLACKLIST_MAX, r))
    local z = { x = a, y = b, z = c, radius = cr }
    label = label and clean(label, Routes.GRIND_ZONE_LABEL_MAX):gsub("|", "/") or ""
    if label ~= "" then z.label = label end
    return z, cr ~= r
end

local function blackLine(z)
    if type(z) ~= "table" then return nil end
    local x, y, zz, r = tonumber(z.x), tonumber(z.y), tonumber(z.z), tonumber(z.radius)
    if not (finite(x) and finite(y) and finite(zz) and finite(r)) then return nil end
    r = math.max(Routes.BLACKLIST_MIN, math.min(Routes.BLACKLIST_MAX, r))
    local line = ("-- @grindblacklist %.2f, %.2f, %.2f, %d"):format(x, y, zz, math.floor(r + 0.5))
    local label = clean(z.label, Routes.GRIND_ZONE_LABEL_MAX):gsub("|", "/")
    if label ~= "" then line = line .. " | " .. label end
    return line
end

local function clampMoveOn(v)
    v = tonumber(v)
    if not finite(v) then return nil end
    return math.max(Routes.GRIND_MOVEON_MIN, math.min(Routes.GRIND_MOVEON_MAX, math.floor(v + 0.5)))
end

-- ---------------------------------------------------------------- parse / emit

-- Text -> { meta = {...}, points = { {x, y, z}, ... } } or nil, err.
function Routes.ParseText(text)
    if type(text) ~= "string" or text == "" then return nil, "empty" end
    local meta = { name = "Route", purpose = "", description = "", uimap = 0, zone = "",
                   zones = {}, map = nil, expansion = "Other", created = "", author = "",
                   coord = "world", loop = true, slots = {} }
    local rawSlots, rawGrind, rawZones, rawBlack = {}, {}, {}, {}
    local blackOver = 0
    for k, v in text:gmatch("%-%-%s*@(%w+)[ \t]*([^\n\r]*)") do
        v = v:gsub("%s+$", "")
        if k == "name" then meta.name = v
        elseif k == "purpose" then meta.purpose = PURPOSE_OK[v] and v or ""
        elseif k == "description" then meta.description = v
        elseif k == "uimap" then meta.uimap = tonumber(v) or 0
        elseif k == "zone" then meta.zone = v
        elseif k == "zones" then
            for z in v:gmatch("[^|]+") do meta.zones[#meta.zones + 1] = z end
        elseif k == "map" then meta.map = tonumber(v)
        elseif k == "expansion" then meta.expansion = (v ~= "") and v or "Other"
        elseif k == "created" then meta.created = v
        elseif k == "author" then meta.author = v
        elseif k == "coord" then meta.coord = (v == "map") and "map" or "world"
        elseif k == "loop" then meta.loop = (v ~= "false")
        elseif k == "grindcentre" then rawGrind.x, rawGrind.y, rawGrind.z = slotXYZ(v)
        elseif k == "grindradius" then rawGrind.radius = tonumber(v)
        elseif k == "grindreturn" then rawGrind.back = (v ~= "area")
        elseif k == "grindarrive" then rawGrind.arrive = tonumber(v)
        elseif k == "grindstyle" then rawGrind.style = (v == "radius" or v == "loop") and v or nil
        elseif k == "grindzone" then rawZones[#rawZones + 1] = parseZone(v) or false
        elseif k == "grindblacklist" and #rawBlack >= Routes.BLACKLIST_CAP then
            if Routes.ParseBlacklistLine(v) then blackOver = blackOver + 1 end
        elseif k == "grindblacklist" then
            local bz, clamped = Routes.ParseBlacklistLine(v)
            if bz then
                rawBlack[#rawBlack + 1] = bz
                if clamped and AA.Log then
                    AA.Log:Info(LOG, "@grindblacklist radius clamped to %d..%d: %s",
                        Routes.BLACKLIST_MIN, Routes.BLACKLIST_MAX, v)
                end
            end
        elseif k == "grindmoveon" then rawGrind.moveon = tonumber(v)
        else readSlotKey(rawSlots, k, v)
        end
    end
    for name, s in pairs(rawSlots) do
        if s.x and s.y and s.z then
            meta.slots[name] = { x = s.x, y = s.y, z = s.z, id = s.id, name = s.name }
        end
    end
    if meta.purpose == "grinding" and isForever() then
        meta.grind = buildGrind(rawGrind)
        -- The zones: every valid @grindzone line in order; none -> the centre is the one zone.
        local zones = {}
        for _, z in ipairs(rawZones) do if z then zones[#zones + 1] = z end end
        if #zones == 0 and meta.grind then
            local g = meta.grind
            zones[1] = { x = g.x, y = g.y, z = g.z, radius = g.radius }
        end
        if #zones > 0 then
            meta.grindzones = zones
            if not meta.grind then
                local z1 = zones[1]
                meta.grind = buildGrind({ x = z1.x, y = z1.y, z = z1.z, radius = z1.radius,
                                          back = rawGrind.back, arrive = rawGrind.arrive })
            end
        end
        meta.grindmoveon = clampMoveOn(rawGrind.moveon)
        meta.grindblacklist = rawBlack
        if blackOver > 0 and AA.Log then
            AA.Log:Info(LOG, "%d @grindblacklist zone(s) past the first %d ignored (at most %d per route).",
                blackOver, Routes.BLACKLIST_CAP, Routes.BLACKLIST_CAP)
        end
        -- The header wins; else a centre means Radius Farm (1.25.8), none means Looped Route.
        meta.grindstyle = rawGrind.style or (meta.grind and "radius" or "loop")
        meta.grindstyleExplicit = rawGrind.style ~= nil
    end
    local body = text:match("return%s*(%b{})")
    if not body then return nil, "no route table" end
    local points = {}
    for x, y, z in body:gmatch("{%s*(%-?[%d.]+)%s*,%s*(%-?[%d.]+)%s*,?%s*(%-?[%d.]*)%s*}") do
        local nx, ny = tonumber(x), tonumber(y)
        if nx and ny then points[#points + 1] = { nx, ny, tonumber(z) or 0 } end
    end
    return { meta = meta, points = points }
end

function Routes.Serialize(meta, points)
    meta = meta or {}
    local purpose = PURPOSE_OK[meta.purpose] and meta.purpose or "general"
    local zones = {}
    for _, z in ipairs(meta.zones or {}) do zones[#zones + 1] = clean(z, 60):gsub("|", "/") end
    local out = {
        "-- @name " .. clean(meta.name ~= "" and meta.name or "Route", 60),
        "-- @purpose " .. purpose,
        "-- @description " .. clean(meta.description, 200),
        "-- @uimap " .. tostring(tonumber(meta.uimap) or 0),
        "-- @zone " .. clean(meta.zone, 60),
        "-- @zones " .. table.concat(zones, "|"),
        "-- @expansion " .. clean(meta.expansion ~= "" and meta.expansion or "Other", 40),
        "-- @created " .. clean(meta.created, 20),
        "-- @author " .. clean(meta.author, 40),
        "-- @version 1",
        "-- @coord world",
        "-- @loop " .. ((meta.loop == false) and "false" or "true"),
    }
    -- @map only when known (unknown is no line, read back as nil); after @zones.
    if tonumber(meta.map) then table.insert(out, 7, "-- @map " .. tostring(tonumber(meta.map))) end
    -- Service slots, only the ones that are set (spec D2).
    local slots = type(meta.slots) == "table" and meta.slots or {}
    for _, k in ipairs(Routes.SLOTS) do
        local s = slots[k]
        local x, y, z = type(s) == "table" and tonumber(s.x), type(s) == "table" and tonumber(s.y),
            type(s) == "table" and tonumber(s.z)
        if x and y and z then
            out[#out + 1] = ("-- @%s %.2f, %.2f, %.2f"):format(k, x, y, z)
            local id = tonumber(s.id)
            if id and id > 0 and id == math.floor(id) then
                out[#out + 1] = ("-- @%sid %d"):format(k, id)
            end
            local nm = clean(s.name, 60)
            if nm ~= "" then out[#out + 1] = ("-- @%sname %s"):format(k, nm) end
        end
    end
    -- A Grinding route's grind centre (Forever only; see GRIND AREA above).
    local g = purpose == "grinding" and isForever() and type(meta.grind) == "table" and meta.grind or nil
    local style
    if purpose == "grinding" and isForever() then
        style = Routes.GRIND_STYLES[meta.grindstyle] and meta.grindstyle or (g and "radius" or "loop")
        if style == "loop" then g = nil end     -- only the active style's data is written
    end
    -- The zones: meta.grindzones when given, else the one centre. Zone 1 is the
    -- @grindcentre (older builds read only that); back / arrive are route-wide.
    local zoneLines = {}
    if purpose == "grinding" and isForever() and style == "radius" then
        local zs = type(meta.grindzones) == "table" and meta.grindzones or nil
        if not (zs and #zs > 0) and g then zs = { g } end
        for _, z in ipairs(zs or {}) do
            local line = zoneLine(z)
            if line then zoneLines[#zoneLines + 1] = line end
        end
        if #zoneLines > 0 then
            local z1 = parseZone((zoneLines[1]:gsub("^%-%- @grindzone ", "")))
            local back, arrive
            if type(g) == "table" then back, arrive = g.back, g.arrive end
            g = { x = z1.x, y = z1.y, z = z1.z, radius = z1.radius, back = back, arrive = arrive }
        else
            g = nil
        end
    end
    if g then
        local gx, gy, gz = tonumber(g.x), tonumber(g.y), tonumber(g.z)
        local gr = tonumber(g.radius)
        if finite(gx) and finite(gy) and finite(gz) and finite(gr) and gr > 0 and gr <= Routes.GRIND_MAX_RADIUS then
            out[#out + 1] = "-- @grindstyle radius"
            out[#out + 1] = ("-- @grindcentre %.2f, %.2f, %.2f"):format(gx, gy, gz)
            out[#out + 1] = ("-- @grindradius %d"):format(math.floor(gr + 0.5))
            if g.back == false then out[#out + 1] = "-- @grindreturn area" end
            local ga = tonumber(g.arrive)
            if finite(ga) then out[#out + 1] = ("-- @grindarrive %d"):format(math.floor(ga + 0.5)) end
            local mo = clampMoveOn(meta.grindmoveon)
            if mo then out[#out + 1] = ("-- @grindmoveon %d"):format(mo) end
            for _, line in ipairs(zoneLines) do out[#out + 1] = line end
        end
    end
    if style == "loop" then out[#out + 1] = "-- @grindstyle loop" end
    if purpose == "grinding" and isForever() and type(meta.grindblacklist) == "table" then
        for _, z in ipairs(meta.grindblacklist) do
            local line = blackLine(z)
            if line then out[#out + 1] = line end
        end
    end
    -- The Gatherer's parser defaults these true when absent; written out so a
    -- gathering route is explicit about it.
    if purpose == "gathering" then
        out[#out + 1] = "-- @herb true"
        out[#out + 1] = "-- @ore true"
        out[#out + 1] = "-- @soil true"
        out[#out + 1] = "-- @closed " .. ((meta.loop == false) and "false" or "true")
    end
    out[#out + 1] = "return {"
    for _, p in ipairs(points or {}) do
        out[#out + 1] = string.format("  {%.2f, %.2f, %.2f},", p[1], p[2], p[3] or 0)
    end
    out[#out + 1] = "}"
    return table.concat(out, "\n") .. "\n"
end

-- ---------------------------------------------------------------- purpose

-- Does a route serve `purpose`? A "general" route serves every script. A file
-- with NO @purpose predates this store -- the only thing that ever wrote to this
-- folder was the Gatherer, so it is a gathering route.
function Routes.Serves(meta, purpose)
    if not purpose then return true end
    local p = meta and meta.purpose or ""
    if p == "" then p = "gathering" end
    return p == purpose or p == "general"
end

-- ---------------------------------------------------------------- files

local function readFile(path)
    local ok, text = pcall(ReadFile, path)
    if ok and type(text) == "string" then return text end
    return nil
end

-- ---------------------------------------------------------------- pack routes
--
-- SHIPPED GRINDING ROUTES (2026-11-24, the Baneto grind-profile port): a content
-- pack aa/packs/grinding/<slug>/ holds route files in exactly this format. They
-- are found through AA.ContentPacks:List("grinding") -- flavour and entitlement
-- applied there, and this file never names a pack's path (check_free_core.py) --
-- and read through AA.ReadSource, so a pack that arrived delivered reads the
-- same as one on disk. Key: "pack:<slug>:<file>". READ-ONLY: Save with a pack
-- key writes a NEW user copy, Delete refuses.
--
-- The slug -> dir map is cached: Load is called on every grind start and panel
-- paint, and a directory listing there is the timer-listing crash class. List()
-- (open / Refresh only) rebuilds it; a Load that misses fills it once.
local PACK_FEEDS = "grinding"
local packDirs

local function listPacks()
    packDirs = {}
    local okP, packs = pcall(function()
        return AA.ContentPacks and AA.ContentPacks:List(PACK_FEEDS) or {}
    end)
    if okP and type(packs) == "table" then
        for _, p in ipairs(packs) do
            if type(p) == "table" and type(p.slug) == "string" and type(p.dir) == "string" then
                packDirs[p.slug] = p.dir
            end
        end
    end
    return packDirs
end

local function readSource(path)
    if AA.ReadSource then
        local ok, text = pcall(AA.ReadSource, path)
        if ok and type(text) == "string" then return text end
    end
    return readFile(path)
end

local function listSource(dir)
    local ok, files
    if AA.ListSource then
        ok, files = pcall(AA.ListSource, dir)
    else
        ok, files = pcall(ListFiles, dir .. "/*")
    end
    if ok and type(files) == "table" then return files end
    return {}
end

-- "pack:<slug>:<file>" -> slug, file | nil. Both parts are bare names, never paths.
local function packOf(key)
    local slug, fn = tostring(key or ""):match("^pack:([%w%-_]+):([^:]+)$")
    if not slug or fn:find("[/\\]") or fn:find("%.%.") or not fn:match("%.lua$") then return nil end
    return slug, fn
end
Routes.PackOf = packOf

function Routes.IsPackKey(key) return packOf(key) ~= nil end

-- -> array of { key, file, path, name, purpose, description, zone, expansion,
--    points (count), meta, source ("user" | "pack"), readonly } sorted by
--    purpose, then shipped before the user's, then name. `purpose` filters via
--    Routes.Serves; nil lists everything.
function Routes:List(purpose)
    local out = {}
    local function add(fn, path, text, key, source)
        local r = self.ParseText(text or "")
        if r and Routes.Serves(r.meta, purpose) then
            out[#out + 1] = { key = key, file = fn, path = path,
                name = r.meta.name, purpose = (r.meta.purpose ~= "" and r.meta.purpose or "gathering"),
                description = r.meta.description, zone = r.meta.zone,
                expansion = r.meta.expansion, points = #r.points, meta = r.meta,
                source = source, readonly = (source == "pack") or nil }
        end
    end
    pcall(CreateDirectory, self.DIR)
    local ok, files = pcall(ListFiles, self.DIR .. "/*")
    if ok and type(files) == "table" then
        for _, fn in ipairs(files) do
            if type(fn) == "string" and fn:match("%.lua$") then
                local path = self.DIR .. "/" .. fn
                add(fn, path, readFile(path), "user:" .. fn, "user")
            end
        end
    end
    for slug, dir in pairs(listPacks()) do
        for _, fn in ipairs(listSource(dir)) do
            if type(fn) == "string" and fn:match("%.lua$") then
                local path = dir .. "/" .. fn
                add(fn, path, readSource(path), "pack:" .. slug .. ":" .. fn, "pack")
            end
        end
    end
    table.sort(out, function(a, b)
        if a.purpose ~= b.purpose then return a.purpose < b.purpose end
        local pa, pb = a.source == "pack", b.source == "pack"
        if pa ~= pb then return pa end
        return (a.name or ""):lower() < (b.name or ""):lower()
    end)
    return out
end

local function fileOf(key)
    key = tostring(key or "")
    if key:match("^pack:") then return nil end   -- a pack route is never a user file
    local fn = key:match("^user:(.+)$") or key
    -- A key is a bare file name in this folder: never a path.
    if fn == "" or fn:find("[/\\]") or fn:find("%.%.") or not fn:match("%.lua$") then return nil end
    return fn
end

-- key -> { meta, points } or nil, err.
function Routes:Load(key)
    local slug, pfn = packOf(key)
    if slug then
        local dir = packDirs and packDirs[slug]
        if not dir then dir = listPacks()[slug] end
        if not dir then return nil, "route pack not installed" end
        local text = readSource(dir .. "/" .. pfn)
        if not text then return nil, "route file not found" end
        return self.ParseText(text)
    end
    local fn = fileOf(key)
    if not fn then return nil, "bad route key" end
    local text = readFile(self.DIR .. "/" .. fn)
    if not text then return nil, "route file not found" end
    return self.ParseText(text)
end

-- Points as { {x=,y=,z=}, ... } -- the shape navigation callers use.
function Routes:Points(key)
    local r = self:Load(key)
    if not r then return nil end
    local out = {}
    for i, p in ipairs(r.points) do out[i] = { x = p[1], y = p[2], z = p[3] or 0 } end
    return out, r.meta
end

-- Save. `key` (optional) overwrites that file; otherwise a new file name is made
-- from purpose + name, never clobbering an existing one. -> key, or nil, err.
function Routes:Save(meta, points, key)
    if type(points) ~= "table" or #points == 0 then return nil, "no points to save" end
    if type(WriteFile) ~= "function" then return nil, "WriteFile unavailable" end
    pcall(CreateDirectory, self.DIR)
    -- A pack key is read-only: saving it makes a new user copy (fileOf -> nil).
    local fn = key and fileOf(key)
    if not fn then
        local purpose = PURPOSE_OK[meta and meta.purpose] and meta.purpose or "general"
        local base = purpose .. "_" .. slugify(meta and meta.name)
        fn = base .. ".lua"
        local n = 2
        while readFile(self.DIR .. "/" .. fn) do
            fn = string.format("%s_%d.lua", base, n)
            n = n + 1
        end
    end
    local text = self.Serialize(meta, points)
    local ok, err = pcall(WriteFile, self.DIR .. "/" .. fn, text, false)
    if not ok then return nil, tostring(err) end
    -- Read it back: a silent write failure must not look like a save.
    local back = readFile(self.DIR .. "/" .. fn)
    if back ~= text then return nil, "write did not verify" end
    AA.Log:Info(LOG, "saved route '%s' (%d points) -> %s", tostring(meta and meta.name), #points, fn)
    return "user:" .. fn
end

function Routes:Delete(key)
    if packOf(key) then return false, "a shipped route cannot be deleted" end
    local fn = fileOf(key)
    if not fn then return false, "bad route key" end
    if type(DeleteFile) ~= "function" then return false, "DeleteFile unavailable" end
    local ok, err = pcall(DeleteFile, self.DIR .. "/" .. fn)
    if not ok then return false, tostring(err) end
    return true
end

-- ---------------------------------------------------------------- where am I

-- -> { uimap, zone, subzone, map, expansion } for the player right now. Every
-- read is guarded and laundered; an unreadable field is 0 / "".
function Routes.CurrentLocation()
    local loc = { uimap = 0, zone = "", subzone = "", map = 0, expansion = "Other" }
    pcall(function()
        local m = C_Map.GetBestMapForUnit("player")
        m = AA.UnwrapNum and AA.UnwrapNum(m) or m
        if type(m) == "number" then
            loc.uimap = m
            local info = C_Map.GetMapInfo(m)
            local nm = info and info.name
            nm = AA.Unwrap and AA.Unwrap(nm) or nm
            if type(nm) == "string" then loc.zone = nm end
        end
    end)
    pcall(function()
        local sz = GetSubZoneText()
        sz = AA.Unwrap and AA.Unwrap(sz) or sz
        if type(sz) == "string" then loc.subzone = sz end
    end)
    pcall(function()
        local id = select(8, GetInstanceInfo())
        id = AA.UnwrapNum and AA.UnwrapNum(id) or id
        if type(id) == "number" then loc.map = id end
    end)
    local E = AA.UiMapExpansion
    local nm = E and E.NameFor and E.NameFor(loc.uimap)
    if nm then loc.expansion = nm end
    return loc
end

function Routes.ExpansionNames()
    local out = {}
    local E = AA.UiMapExpansion
    if E and E.names then
        for i = 0, 20 do if E.names[i] then out[#out + 1] = E.names[i] end end
    end
    out[#out + 1] = "Other"
    return out
end

return Routes
