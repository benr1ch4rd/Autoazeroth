-- aa/systems/vendor_hearth.lua
-- HEARTH TO THE VENDOR: when a sell / repair / restock trip is about to start
-- and the walk to the merchant is long, use the Hearthstone and shop at home.
--
-- Owner, 2026-11-08: "Option to use hearthstone when going for sell/repair/etc
-- -- we need this in Settings -> Inventory -> Vendoring (near the top)".
--
-- === THE RULE (VH.Decide, pure) ==========================================
--
-- Hearth only when EVERY one of these reads a definite yes:
--   * the switch is on (inventory.vendor_hearth, default OFF),
--   * this is a classic client (WoW: Forever) -- retail never changes,
--   * not in combat, not dead, not mounted, not on a flight path,
--   * a Hearthstone (6948) is in the bags and it is off cooldown,
--   * the bind point is known and on the map we stand on,
--   * the walk from here to the nearest merchant is longer than the user's
--     number (inventory.vendor_hearth_min_yd, default 400), AND
--   * the walk from the bind point to ITS nearest merchant is at most
--     VH.RATIO of the walk from here -- clearly shorter, not merely shorter.
-- A nil anywhere is a QUESTION, and the answer to a question is "walk": the
-- bot did exactly that before this file existed.
--
-- === DISTANCES ARE STRAIGHT LINES (2026-11-08) ===========================
--
-- Both are flat distances to a merchant row (AA.Travel:Preview from here; the
-- service table and the imported service list from the bind point). A real
-- walk is never shorter than its straight line, so "here is further than N"
-- is conservative; a town's inn-to-merchant walk is short enough that the
-- bind side's underestimate does not decide anything the ratio would not.
--
-- === WHERE THE BIND POINT IS ============================================
--
-- GetBindLocation() answers an AREA NAME ("Razor Hill"), not a position. It is
-- matched against the client-derived town list (AA.ClassicTownsData) -- one
-- exact, case-insensitive match or no answer -- and then pulled to the nearest
-- known innkeeper within VH.INN_REACH_YD of that town's anchor, because the
-- hearth lands at the inn. No match: no bind point, no hearth.
--
-- The cast itself, the wait for it and the landing are the quest engine's
-- (QuestEngine:_vendorHearth), which reuses the `.hs` arm's own reads.
local Host, AA = ...

local VH = { name = "VendorHearth" }

VH.KEY_ON = "inventory.vendor_hearth"
VH.KEY_YD = "inventory.vendor_hearth_min_yd"
VH.DEFAULT_YD = 400
VH.MIN_YD = 100
VH.MAX_YD = 3000
-- The bind walk must be at most this fraction of the walk from here.
VH.RATIO = 0.5
-- The first cast and two retries; then the trip walks.
VH.TRIES = 3
-- After the casts all failed, the option rests this long.
VH.FAIL_REST_SECS = 600
-- The whole hearth (stop, cast, land, settle) never holds the trip longer.
VH.MAX_SECS = 75
-- An innkeeper this close to the bind town's anchor is where the hearth lands.
VH.INN_REACH_YD = 250

-- The user's number, clamped. Unset or unreadable: the default.
function VH.MinYd(v)
    local n = tonumber(v)
    if not n then return VH.DEFAULT_YD end
    n = math.floor(n + 0.5)
    if n < VH.MIN_YD then n = VH.MIN_YD end
    if n > VH.MAX_YD then n = VH.MAX_YD end
    return n
end

-- Pure. f = { enabled, classic, minYd, tries, combat, dead, mounted, taxi,
-- count, cooldown, map, bindMap, hereYd, bindYd }. Returns go, reason.
function VH.Decide(f)
    if type(f) ~= "table" then return false, "no facts" end
    if f.enabled ~= true then return false, "the option is off" end
    if f.classic ~= true then return false, "not a WoW: Forever client" end
    if (tonumber(f.tries) or 0) >= VH.TRIES then
        return false, ("%d casts already failed"):format(VH.TRIES)
    end
    if f.combat ~= false then return false, "in combat (or it cannot be read)" end
    if f.dead ~= false then return false, "dead (or it cannot be read)" end
    if f.taxi ~= false then return false, "on a flight path (or it cannot be read)" end
    if f.mounted ~= false then return false, "mounted (or it cannot be read)" end
    local n = tonumber(f.count)
    if not n then return false, "the bags cannot be read" end
    if n <= 0 then return false, "no Hearthstone in the bags" end
    local cd = tonumber(f.cooldown)
    if not cd then return false, "the hearthstone's cooldown cannot be read" end
    if cd > 0 then return false, ("the hearthstone is on cooldown (%d s)"):format(cd) end
    if type(f.map) ~= "number" then return false, "the map cannot be read" end
    if type(f.bindMap) ~= "number" then return false, "the bind point is not known" end
    if f.bindMap ~= f.map then return false, "the bind point is on another map" end
    local minYd = VH.MinYd(f.minYd)
    local here = tonumber(f.hereYd)
    if not here then return false, "the walk to a merchant is not known" end
    if here <= minYd then
        return false, ("walk %d yd is not longer than %d yd"):format(here, minYd)
    end
    local bind = tonumber(f.bindYd)
    if not bind then return false, "no merchant is known near the bind point" end
    if bind > here * VH.RATIO then
        return false, ("walk %d yd vs %d yd from bind is not clearly shorter"):format(here, bind)
    end
    return true, ("walk %d yd vs %d yd from bind -> casting"):format(here, bind)
end

-- === LIVE READS (each a nil when it cannot be read) =====================

local function cfg(key, dflt)
    if not (AA.Config and AA.Config.Get) then return dflt end
    local ok, v = pcall(function() return AA.Config:Get(key, dflt) end)
    if ok then return v end
    return dflt
end

function VH:Enabled() return cfg(VH.KEY_ON, false) == true end

local function isClassic()
    local ok, v = pcall(function()
        local F = AA.Flavour
        if not (F and F.IsClassic) then return nil end
        if F.IsRetail and F:IsRetail() then return false end
        return F:IsClassic()
    end)
    return ok and v == true
end
VH._isClassic = isClassic

-- A boolean read with a fail-safe default of TRUE ("yes, in combat"), so an
-- unreadable answer never casts.
local function flag(fn, ...)
    if type(fn) ~= "function" then return nil end
    if AA.SafeBool then return AA.SafeBool(true, fn, ...) end
    local ok, v = pcall(fn, ...)
    if not ok then return nil end
    return v and true or false
end

local function lower(s) return type(s) == "string" and s:lower() or nil end

local function dist2(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return (dx * dx + dy * dy) ^ 0.5
end

-- Nearest row of `category` on `map` to (x, y): the service table first, then
-- the imported service list (classic_beta). Returns row-ish {x, y, name}, d.
function VH.NearestRow(category, map, x, y, opts)
    local best, bestD
    local data = AA.ServiceNPCData
    local list = data and type(data.categories) == "table" and data.categories[category]
    if type(list) == "table" then
        for i = 1, #list do
            local e = list[i]
            if type(e) == "table" and e.m == map and tonumber(e.x) and tonumber(e.y) then
                local d = dist2(x, y, e.x, e.y)
                if not bestD or d < bestD then best, bestD = { x = e.x, y = e.y, name = e.n }, d end
            end
        end
    end
    local SC = AA.ServiceClaims
    if SC and SC.Enabled and SC.Candidates then
        pcall(function()
            if not SC:Enabled() then return end
            local cands = SC:Candidates(category, { x = x, y = y, map = map, captured = true,
                sellTo = (category == "vendor") or nil,
                reach = opts and opts.reach or nil })
            local c = type(cands) == "table" and cands[1] or nil
            if c and tonumber(c.d) and (not bestD or c.d < bestD) then
                local r = (c.rec and c.rec.cap) or c.rec or {}
                best, bestD = { x = r.x, y = r.y, name = (c.rec and c.rec.n) or r.n }, c.d
            end
        end)
    end
    if opts and opts.reach and bestD and bestD > opts.reach then return nil end
    return best, bestD
end

-- Where the hearth lands: x, y, map, the town's name -- or nil + why.
function VH:BindPoint()
    local name
    pcall(function()
        local f = GetBindLocation
        if type(f) ~= "function" then return end
        local v = f()
        if AA.Unwrap then v = AA.Unwrap(v) end
        if type(v) == "string" and v ~= "" then name = v end
    end)
    if not name then return nil, "GetBindLocation did not answer" end
    local towns = AA.ClassicTownsData
    if type(towns) ~= "table" then return nil, "the town list is not loaded" end
    local want, hit, n = name:lower(), nil, 0
    for i = 1, #towns do
        local r = towns[i]
        if type(r) == "table" and lower(r.name) == want and tonumber(r.x) and tonumber(r.y)
            and type(r.m) == "number" then
            hit, n = r, n + 1
        end
    end
    if n ~= 1 then
        return nil, ("bound at %s, which is %s in the town list"):format(name,
            n == 0 and "not" or "ambiguous")
    end
    local x, y = hit.x, hit.y
    local inn = VH.NearestRow("innkeeper", hit.m, x, y, { reach = VH.INN_REACH_YD })
    if inn and tonumber(inn.x) and tonumber(inn.y) then x, y = inn.x, inn.y end
    return x, y, hit.m, name
end

-- The service table's category for a vendor-gate preset.
function VH.Category(preset)
    if preset == "repair" then return "repair" end
    return "vendor"
end

-- Everything VH.Decide reads. `count`, `cooldown` and `map` come from the
-- caller (the quest engine's own `.hs` reads, so there is one of each).
function VH:Facts(preset, count, cooldown, map, tries)
    local f = {
        enabled = self:Enabled(), classic = isClassic(),
        minYd = cfg(VH.KEY_YD, VH.DEFAULT_YD), tries = tries or 0,
        count = count, cooldown = cooldown, map = map,
    }
    if not (f.enabled and f.classic) then return f end
    f.combat = flag(UnitAffectingCombat, "player")
    f.dead = flag(UnitIsDeadOrGhost, "player")
    f.taxi = flag(UnitOnTaxi, "player")
    f.mounted = flag(AA.IsMounted or IsMounted)
    local cat = VH.Category(preset)
    pcall(function()
        local T = AA.Travel
        if not (T and T.Preview) then return end
        local target = T:Preview(cat)
        if type(target) == "table" then f.hereYd = tonumber(target.distance) end
    end)
    local bx, by, bmap = self:BindPoint()
    if bx then
        f.bindMap = bmap
        if bmap == map then
            local _, d = VH.NearestRow(cat, bmap, bx, by)
            f.bindYd = tonumber(d)
        end
    end
    return f
end

AA.VendorHearth = VH
return VH
