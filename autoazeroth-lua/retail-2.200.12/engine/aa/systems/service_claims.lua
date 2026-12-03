-- aa/systems/service_claims.lua -- AA.ServiceClaims
--
-- THE IMPORTED SERVICE LISTS, AS CLAIMS.
--
-- Owner, 2026-10-13: "tie in the new vendor locations for repair and selling
-- and the travel -> go to nearest X: vendor, repair, mailbox, auctioneer,
-- flightmaster -- all tied in with the data we now have".
--
-- aa/data/classic_beta/service_claims.lua (tools/gen_service_claims.py) holds
-- about 2,300 rows from QuestieDB's Forever flavour, cross-checked against
-- HandyNotes NPCs: where third-party databases SAY the vendors, repairers,
-- flight masters, bankers, auctioneers, innkeepers, trainers and mailboxes of
-- WoW Forever stand. It is the one approved exception to "classic data comes
-- from the game's own files", and it is approved AS CLAIMS: Forever changed
-- some roles and some positions, and no row was confirmed in game.
--
-- So this file does three things and no more:
--
--   1. ANSWERS "which claims are near here", ranked. aa/systems/travel.lua
--      asks it as the LAST tier of the lookup it already had -- an NPC in
--      sight, a capture and a guide row all come first.
--   2. CONFIRMS a claim as the character plays. Standing within NEAR_YD of
--      one with the NPC in the object manager marks its position seen and
--      keeps the live position (and the height, which no source has). The
--      ROLE is confirmed where it always was: a merchant, trainer, taxi, bank,
--      auction or mail window writes a capture through aa/systems/
--      service_learn.lua, and a claim whose NPC has a capture stands down for
--      it.
--   3. DROPS a claim that is wrong. Standing at one on MISS_VISITS separate
--      visits with the object manager healthy and the NPC not there marks it
--      missing; a merchant window that says "cannot repair" (the vendor
--      capture's r=false) stops it being offered as a repairer.
--
-- A NIL IS A QUESTION. An unreadable position, map, faction, unit list or
-- dead/taxi state never counts as "not there" and never demotes anything.
--
-- THIS MODULE PRESSES NO KEYS AND WALKS NOWHERE. It is asked (Candidates) and
-- it watches (Tick). classic_beta ONLY: on any other flavour Enabled() is
-- false, Init does nothing and every lookup answers an empty list.
-- Runs offline: tools/test_service_claims.lua.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local SC = {
    name = "ServiceClaims",
    _missing = {},     -- [key] = when it was marked (os time, 0 when unknown)
    _seen = {},        -- [key] = { x, y, z } the NPC's own position, read live
    _misses = {},      -- [key] = { n = visits it was absent on, at = GetTime of the last }
    _visit = {},       -- [key] = { at, x, y, m, counted } a visit in progress
    _attached = {},    -- [key] = true : a flight master named on a taxi node row
    _cap = {},         -- [kind] = { ids = { [id] = { row, ... } }, names = { [lower] = { row, ... } } }
    _noRepair = { ids = {}, names = {} },   -- the same shape, from vendor captures with r=false
    _flatFor = {},     -- [map] = { { kind = , raw = }, ... }
}
AA.ServiceClaims = SC

local LOG = "ServiceClaims"

SC.cfg = {
    FLAVOUR = "classic_beta",
    -- "Arrived at a claim": this close to its spot, flat.
    NEAR_YD = 15,
    -- A visit ends when the character is this far away again.
    LEAVE_YD = 40,
    -- The NPC must have been absent this long before the visit counts: units
    -- stream in a moment after the character does.
    DWELL_S = 4,
    -- Two counted absences closer together than this are one visit.
    VISIT_GAP_S = 60,
    MISS_VISITS = 2,
    -- A lower confidence has to be NEARER to win: distance is divided by this.
    -- 0.7 is the brief's "a low-confidence claim must be at least 30% nearer
    -- than a high one"; medium sits between.
    WEIGHT = { [3] = 1.0, [2] = 0.85, [1] = 0.7 },
    -- A row of unknown faction ranks below a known one unless it is more than
    -- this much nearer (Travel.CONFIRMED_SLACK_YD is the same number and the
    -- same reasoning: preferred, but not at any price).
    UNKNOWN_FACTION_YD = 300,
    -- A flight master claim this close to a taxi node row is that node's NPC.
    -- The sources put all 63 within 12 yd of a 1.60.1.70338 node; the bot's
    -- nodes are from 1.60.1.69800 and Stormwind's moved 13.5 yd between them.
    ATTACH_YD = 30,
    -- A capture this close to a claim of the same NPC is that claim.
    SAME_YD = 40,
    MISSING_MAX = 200,
    SEEN_MAX = 400,
    TICK_S = 2.0,
    STATE = "claims",
}

SC.KINDS = { "vendor", "repair", "flightmaster", "banker", "auctioneer", "innkeeper",
             "mailbox", "class_trainer", "profession_trainer", "riding_trainer",
             "stablemaster", "battlemaster", "spirit_healer",
             -- 2026-11-08: the research merge's Weapon Master / Pet Trainer / Portal Trainer sub-names
             "weapon_master", "pet_trainer", "portal_trainer" }
SC.CONF = { [3] = "high", [2] = "medium", [1] = "low" }

-- ---------------------------------------------------------------- utilities

local function logf(level, fmt, ...)
    local L = AA.Log
    if L and L[level] then L[level](L, LOG, fmt, ...) end
end

local function isSecret(v)
    local f = issecretvalue
    if type(f) ~= "function" then return false end
    local okS, s = pcall(f, v)
    return okS and s and true or false
end

local function num(v)
    if AA.UnwrapNum then
        local okU, u = pcall(AA.UnwrapNum, v)
        if okU then v = u end
    end
    if isSecret(v) then return nil end
    return tonumber(v)
end

local function str(v)
    if AA.Unwrap then
        local okU, u = pcall(AA.Unwrap, v)
        if okU then v = u end
    end
    if isSecret(v) or type(v) ~= "string" or v == "" then return nil end
    return v
end

-- A Blizzard boolean as true / false / nil. nil is "could not tell".
local function tri(fn, ...)
    if type(fn) ~= "function" then return nil end
    local okC, v = pcall(fn, ...)
    if not okC or v == nil or isSecret(v) then return nil end
    local out
    pcall(function()
        if v == true or v == 1 then out = true elseif v == false then out = false end
    end)
    return out
end

local function now()
    local t = 0
    pcall(function() t = GetTime() end)
    return tonumber(t) or 0
end

local function stamp()
    local t = 0
    pcall(function() t = time() end)
    return tonumber(t) or 0
end

function SC:Wanted()
    local F = AA.Flavour
    local flavour = F and F.Get and F:Get() or nil
    return flavour == SC.cfg.FLAVOUR
end

function SC:Enabled()
    return self:Wanted() and type(AA.ServiceClaimsData) == "table"
        and type(AA.ServiceClaimsData.kinds) == "table"
end

-- 1 Alliance, 2 Horde, nil when it cannot be read. Remembered once read.
function SC:Faction()
    if self._faction then return self._faction end
    local g
    pcall(function() g = str(UnitFactionGroup and UnitFactionGroup("player")) end)
    if g == "Alliance" then self._faction = 1
    elseif g == "Horde" then self._faction = 2 end
    return self._faction
end

-- Does a row of faction `f` (1 A, 2 H, 3 both, 0 unknown) fit a character of
-- `mine`? true, false, or nil when the ROW does not say. When the CHARACTER'S
-- side cannot be read only a "both" row fits: which side is the opposite one
-- is exactly what is not known.
function SC.Fits(f, mine)
    if f == 3 then return true end
    if f ~= 1 and f ~= 2 then return nil end
    if mine ~= 1 and mine ~= 2 then return false end
    return f == mine
end

function SC:Rows(kind, map)
    local D = AA.ServiceClaimsData
    local k = D and D.kinds and D.kinds[kind]
    return k and k[map] or nil
end

-- The record a raw row is handed out as. Built once per row and kept on it.
-- Shaped like a service table row (n, id, x, y, z, m) so Travel's strike list,
-- its row key and its log lines read it as they read any other row.
function SC:Record(kind, map, raw)
    local rec = raw.rec
    if rec then return rec end
    local D = AA.ServiceClaimsData
    rec = {
        _claim = true, kind = kind, n = raw[2], id = (raw[1] and raw[1] > 0) and raw[1] or nil,
        x = raw[3], y = raw[4], z = raw.z, m = map,
        f = raw[5], c = raw[6], conf = SC.CONF[raw[6]] or "low", src = raw[7],
        zone = D.zones and D.zones[raw[8]] or nil,
        detail = raw.d and D.details and D.details[raw.d] or nil,
        w = raw.w,
        -- QuestieDB 1.0.11 disagreement (service_claims_1011.lua only; nil on the
        -- original list): 1 role missing from its flag word, 2 position over 25 yd
        -- from every 1.0.11 spawn, 4 id not in 1.0.11. Informational: ranking
        -- already reflects it through c (the generator lowered conf).
        mismatch = raw.f,
        -- Where the LIST puts it. x/y move to the live position once seen.
        lx = raw[3], ly = raw[4],
    }
    rec.key = ("%s:%d@%.0f,%.0f"):format(kind, raw[1] or 0, raw[3], raw[4])
    local s = self._seen[rec.key]
    if s then rec.x, rec.y, rec.z, rec.posSeen = s[1], s[2], s[3], true end
    raw.rec = rec
    return rec
end

-- ------------------------------------------------- what the captures say

local function index(into, row)
    if type(row) ~= "table" or not (tonumber(row.x) and tonumber(row.y)) then return end
    if tonumber(row.id) then
        local id = tonumber(row.id)
        into.ids[id] = into.ids[id] or {}
        into.ids[id][#into.ids[id] + 1] = row
    end
    if type(row.n) == "string" then
        local k = row.n:lower()
        into.names[k] = into.names[k] or {}
        into.names[k][#into.names[k] + 1] = row
    end
end

local function hit(set, rec)
    if not (set and set.ids and set.names) then return nil end
    local list = (rec.id and set.ids[rec.id]) or (type(rec.n) == "string" and set.names[rec.n:lower()]) or nil
    if not list then return nil end
    local lim = SC.cfg.SAME_YD * SC.cfg.SAME_YD
    for i = 1, #list do
        local r = list[i]
        if r.m == rec.m then
            local dx, dy = r.x - rec.lx, r.y - rec.ly
            local ex, ey = r.x - rec.x, r.y - rec.y
            if (dx * dx + dy * dy) <= lim or (ex * ex + ey * ey) <= lim then return r end
        end
    end
    return nil
end

-- Rebuild what is known from the capture files and the generated table: who
-- has a capture (the claim stands down for it) and which merchants answered
-- "cannot repair". Called at Init and by ServiceLearn:Sync after every window.
function SC:Sync()
    self._cap, self._noRepair = {}, { ids = {}, names = {} }
    if not self:Enabled() then return false end
    local data = AA.ServiceNPCData
    local cats = data and type(data.categories) == "table" and data.categories or {}
    for i = 1, #SC.KINDS do
        local kind = SC.KINDS[i]
        local set = { ids = {}, names = {} }
        local list = cats[kind]
        if type(list) == "table" then
            for j = 1, #list do
                local r = list[j]
                -- A capture, or a row the generated file harvested live (it
                -- carries a creature id). Not a guide row, and not a taxi NODE
                -- (a node row has no id and is named after the node).
                if type(r) == "table" and not r._guide and (r._user or r.id) then
                    -- A mailbox has only its name, and every mailbox has the
                    -- same one: a capture without an id is found by position.
                    index(set, r)
                end
            end
        end
        self._cap[kind] = set
    end
    local vend = cats.vendor
    if type(vend) == "table" then
        for j = 1, #vend do
            if type(vend[j]) == "table" and vend[j].r == false then index(self._noRepair, vend[j]) end
        end
    end
    return true
end

-- The capture of this claim's NPC in the claim's own category, or nil.
function SC:Captured(rec)
    return hit(self._cap[rec.kind], rec)
end

-- Why this claim is not offered, or nil when it is.
function SC:Out(rec)
    if self._missing[rec.key] then return "missing" end
    if rec.kind == "repair" and hit(self._noRepair, rec) then return "not a repairer" end
    if rec.kind == "flightmaster" and self._attached[rec.key] then return "attached" end
    return nil
end

-- ------------------------------------------------------------- the lookup

-- THE VENDOR-MUST-SELL-TO RULE. The research classification
-- (aa/data/classic_beta/vendor_no_sell.lua, ids only) names the vendors that do
-- not buy ordinary goods: faction quartermasters, token redeemers, other
-- special-currency vendors. false = that npc must not be picked as a junk
-- buyer. true for any other id, for an unreadable id (a nil is a question, not
-- a no), and on every flavour but classic_beta. Lazy: the file is read on the
-- first ask, once, and never off classic_beta.
function SC:CanBuyJunk(id)
    id = tonumber(id)
    if not id or not self:Wanted() then return true end
    if self._noSell == nil then
        self._noSell = false
        local ok = pcall(function()
            local path = (AA.ROOT or "") .. "aa/data/" .. SC.cfg.FLAVOUR .. "/vendor_no_sell.lua"
            Host:Require(path, AA)
        end)
        local D = ok and AA.VendorNoSellData or nil
        if type(D) == "table" and type(D.ids) == "table" then
            local set = {}
            for i = 1, #D.ids do set[D.ids[i]] = true end
            self._noSell = set
        end
    end
    return not (self._noSell and self._noSell[id])
end

-- Claims of `kind` on ctx.map, best first.
--   ctx.x, ctx.y   where the character is (required)
--   ctx.map        the map id (required)
--   ctx.faction    1 / 2 to override the character's own (tests)
--   ctx.reach      only claims within this many yards
--   ctx.detail     only claims whose detail holds this text (a class, a profession)
--   ctx.captured   true = claims whose NPC has a capture are RETURNED, each with
--                  rec.cap = the capture row; otherwise they stand down (the
--                  capture is already in the service table)
--   ctx.sellTo     true = the caller wants a JUNK BUYER: a "vendor" claim that
--                  SC:CanBuyJunk refuses (quartermasters, special-currency)
--                  stands down. A buyer of ammo or water leaves it unset.
--   ctx.skip(rec, d)  the caller's own veto; a truthy answer passes the claim over
-- Returns the list ({ rec = , d = , eff = } each) and how many were passed over
-- by ctx.skip or because AA.Unreachable holds the spot.
function SC:Candidates(kind, ctx)
    local out, passed = {}, 0
    if not (self:Enabled() and type(ctx) == "table" and tonumber(ctx.x) and tonumber(ctx.y)) then
        return out, passed
    end
    local rows = self:Rows(kind, ctx.map)
    if type(rows) ~= "table" then return out, passed end
    local mine = ctx.faction
    if mine == nil then mine = self:Faction() end
    local want = type(ctx.detail) == "string" and ctx.detail:lower() or nil

    local U = AA.Unreachable
    local held = false
    if U and U.Any and U.Check then
        pcall(function() held = U:Any() and true or false end)
    end

    local D = AA.ServiceClaimsData
    for i = 1, #rows do
        local raw = rows[i]
        local fits = SC.Fits(raw[5], mine)
        local dOk = true
        if want then
            local det = raw.d and D.details and D.details[raw.d] or nil
            dOk = type(det) == "string" and det:lower():find(want, 1, true) ~= nil
        end
        if dOk and ctx.sellTo and kind == "vendor" and not self:CanBuyJunk(raw[1]) then dOk = false end
        if fits ~= false and dOk then
            local rec = self:Record(kind, ctx.map, raw)
            local cap = self:Captured(rec)
            rec.cap = cap
            if not self:Out(rec) and (ctx.captured or not cap) then
                local x, y = rec.x, rec.y
                if cap then x, y = cap.x, cap.y end
                local dx, dy = x - ctx.x, y - ctx.y
                local d = (dx * dx + dy * dy) ^ 0.5
                local skip = false
                if held then
                    pcall(function()
                        if U:Check(nil, x, y, cap and cap.z or rec.z) then skip = true end
                    end)
                end
                if not skip and ctx.skip then skip = ctx.skip(rec, d) and true or false end
                if skip then
                    passed = passed + 1
                elseif not ctx.reach or d <= ctx.reach then
                    local w = SC.cfg.WEIGHT[rec.c] or SC.cfg.WEIGHT[1]
                    local pen = (fits == nil) and SC.cfg.UNKNOWN_FACTION_YD or 0
                    out[#out + 1] = { rec = rec, d = d, eff = (d + pen) / w }
                end
            end
        end
    end
    table.sort(out, function(a, b)
        if a.eff ~= b.eff then return a.eff < b.eff end
        if a.d ~= b.d then return a.d < b.d end
        return tostring(a.rec.key) < tostring(b.rec.key)
    end)
    return out, passed
end

-- ------------------------------------------------------ flight masters

-- The taxi NODE rows (TaxiNodes.db2, aa/data/classic_beta/service_npcs.lua)
-- stay the authority for where a flight point is. A claim adds WHO stands
-- there: row.fm = { id, n, f, key }. Travel asks for that NPC by name on
-- arrival and leaves a node of the other faction alone; a node with no claim
-- beside it is untouched and behaves as it always did.
function SC:AttachFlightNodes()
    self._attached = {}
    if not self:Enabled() then return 0 end
    local data = AA.ServiceNPCData
    local list = data and type(data.categories) == "table" and data.categories.flightmaster
    if type(list) ~= "table" then return 0 end
    local lim = SC.cfg.ATTACH_YD * SC.cfg.ATTACH_YD
    local n = 0
    for i = 1, #list do
        local e = list[i]
        if type(e) == "table" and not (e._user or e._guide or e.id)
            and tonumber(e.x) and tonumber(e.y) and tonumber(e.m) then
            e.fm = nil
            local rows = self:Rows("flightmaster", e.m)
            local best, bestD
            for j = 1, #(rows or {}) do
                local raw = rows[j]
                local dx, dy = raw[3] - e.x, raw[4] - e.y
                local d2 = dx * dx + dy * dy
                if d2 <= lim and (not bestD or d2 < bestD) then best, bestD = raw, d2 end
            end
            if best then
                local rec = self:Record("flightmaster", e.m, best)
                if not self._missing[rec.key] then
                    e.fm = { id = rec.id, n = rec.n, f = rec.f, key = rec.key }
                    self._attached[rec.key] = true
                    n = n + 1
                end
            end
        end
    end
    return n
end

-- Does a row of the SERVICE TABLE -- a capture, a harvested row, a taxi node --
-- belong to the character's side, as far as the imported list can tell?
-- false = the list says that NPC is the other faction's; nil = it does not
-- say, or the character's own side cannot be read (a nil is a question, and a
-- row the bot found for itself is not thrown away on one).
--
-- The capture files are shared by every character on the install, and a
-- generated flight row carries no faction at all: without this a Horde
-- character standing in Loch Modan is offered Thelsamar's gryphon master.
function SC:RowFits(kind, row)
    if not (self:Enabled() and type(row) == "table") then return nil end
    local mine = self:Faction()
    if not mine then return nil end
    local f
    if row.fm then
        f = row.fm.f
    elseif tonumber(row.id) and tonumber(row.m) then
        self._idFaction = self._idFaction or {}
        local key = kind .. ":" .. tostring(row.m)
        local idx = self._idFaction[key]
        if not idx then
            idx = {}
            local rows = self:Rows(kind, tonumber(row.m))
            for i = 1, #(rows or {}) do
                if rows[i][1] and rows[i][1] > 0 then idx[rows[i][1]] = rows[i][5] end
            end
            self._idFaction[key] = idx
        end
        f = idx[tonumber(row.id)]
    end
    if f == nil then return nil end
    return SC.Fits(f, mine)
end

-- ------------------------------------------------------------ persistence
--
-- Kept beside the captures, through AA.NpcCapture's own write-and-read-back
-- (user_npcs/_claims.lua). Per install and flavour, as the captures are.

local function sortedKeys(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys
end

-- Keep the `max` most recent entries of a [key] = number table.
local function trim(t, max, age)
    local keys = sortedKeys(t)
    if #keys <= max then return end
    table.sort(keys, function(a, b)
        local x, y = age(t[a]), age(t[b])
        if x ~= y then return x > y end
        return a < b
    end)
    for i = max + 1, #keys do t[keys[i]] = nil end
end

function SC:_serialize()
    trim(self._missing, SC.cfg.MISSING_MAX, function(v) return tonumber(v) or 0 end)
    trim(self._seen, SC.cfg.SEEN_MAX, function(v) return tonumber(v[4]) or 0 end)
    local out = {
        "-- aa user_npcs/_claims.lua -- written by AA.ServiceClaims.",
        "-- What the character has found out about the imported service lists:",
        "-- missing = claims whose NPC was not at its spot on two visits (not offered",
        "-- again), misses = visits counted so far, seen = the live position of a",
        "-- claim's NPC. Delete the file to forget all of it.",
        "return {",
        "  missing = {",
    }
    for _, k in ipairs(sortedKeys(self._missing)) do
        out[#out + 1] = ("    [%q] = %d,"):format(k, tonumber(self._missing[k]) or 0)
    end
    out[#out + 1] = "  },"
    out[#out + 1] = "  misses = {"
    for _, k in ipairs(sortedKeys(self._misses)) do
        local m = self._misses[k]
        if m and (m.n or 0) > 0 and not self._missing[k] then
            out[#out + 1] = ("    [%q] = %d,"):format(k, m.n)
        end
    end
    out[#out + 1] = "  },"
    out[#out + 1] = "  seen = {"
    for _, k in ipairs(sortedKeys(self._seen)) do
        local s = self._seen[k]
        out[#out + 1] = ("    [%q] = {%.2f,%.2f,%.2f,%d},"):format(k, s[1], s[2], s[3] or 0, tonumber(s[4]) or 0)
    end
    out[#out + 1] = "  },"
    out[#out + 1] = "}"
    out[#out + 1] = ""
    return table.concat(out, string.char(10))
end

function SC:_save()
    self._dirty = nil
    local NC = AA.NpcCapture
    if not (NC and NC.WriteAux) then return false, "capture store unavailable" end
    local okW, err = NC:WriteAux(SC.cfg.STATE, self:_serialize())
    if not okW and not self._saveWarned then
        self._saveWarned = true
        logf("Warn", "could not save what was learned about the service list (%s) -- it "
            .. "will be learned again next session.", tostring(err))
    end
    return okW, err
end

function SC:_load()
    self._missing, self._seen, self._misses = {}, {}, {}
    local NC = AA.NpcCapture
    if not (NC and NC.ReadAux) then return false end
    local t = NC:ReadAux(SC.cfg.STATE)
    if type(t) ~= "table" then return false end
    for k, v in pairs(type(t.missing) == "table" and t.missing or {}) do
        if type(k) == "string" then self._missing[k] = tonumber(v) or 0 end
    end
    for k, v in pairs(type(t.misses) == "table" and t.misses or {}) do
        if type(k) == "string" and tonumber(v) then self._misses[k] = { n = tonumber(v) } end
    end
    for k, v in pairs(type(t.seen) == "table" and t.seen or {}) do
        if type(k) == "string" and type(v) == "table" and tonumber(v[1]) and tonumber(v[2]) then
            self._seen[k] = { tonumber(v[1]), tonumber(v[2]), tonumber(v[3]), tonumber(v[4]) or 0 }
        end
    end
    return true
end

-- --------------------------------------------------- confirm as you play

local function objPos(o)
    local x, y, z
    pcall(function() x, y, z = o.x, o.y, o.z end)
    if not num(x) then pcall(function() x, y, z = o.position() end) end
    if not num(x) then
        pcall(function()
            local p = o.pointer
            if p ~= nil and type(p) ~= "table" and type(Host.ObjectPosition) == "function" then
                x, y, z = Host.ObjectPosition(p)
            end
        end)
    end
    x, y, z = num(x), num(y), num(z)
    if not (x and y) or (x == 0 and y == 0 and (z or 0) == 0) then return nil end
    return x, y, z
end

-- What the object manager holds right now, read once per pass.
--   ok     a unit list could be read at all
--   named  how many units had a readable name: "it sees other units"
function SC:_world()
    local OM = AA.ObjectManager
    local w = { ok = false, named = 0, ids = {}, names = {}, boxes = {}, objects = 0 }
    if not (OM and OM.List) then return w end
    for _, bucket in ipairs({ "units", "friends" }) do
        local okL, list = pcall(function() return OM:List(bucket) end)
        if okL and type(list) == "table" then
            w.ok = true
            for i = 1, #list do
                local o = list[i]
                local nm, id
                pcall(function() nm = str(o.name) end)
                pcall(function() id = num(o.id) end)
                if nm then
                    w.named = w.named + 1
                    local k = nm:lower()
                    if not w.names[k] then w.names[k] = o end
                end
                if id and id > 0 and not w.ids[id] then w.ids[id] = o end
            end
        end
    end
    local okO, objs = pcall(function() return OM:List("objects") end)
    if okO and type(objs) == "table" then
        for i = 1, #objs do
            local nm
            pcall(function() nm = str(objs[i].name) end)
            if nm then
                w.objects = w.objects + 1
                if nm:lower():find("mailbox", 1, true) then w.boxes[#w.boxes + 1] = objs[i] end
            end
        end
    end
    return w
end

-- Every claim on a map as one flat list, built the first time it is needed.
function SC:_flat(map)
    local flat = self._flatFor[map]
    if flat then return flat end
    flat = {}
    for i = 1, #SC.KINDS do
        local rows = self:Rows(SC.KINDS[i], map)
        for j = 1, #(rows or {}) do flat[#flat + 1] = { kind = SC.KINDS[i], raw = rows[j] } end
    end
    self._flatFor[map] = flat
    return flat
end

function SC:_demote(rec)
    self._missing[rec.key] = stamp()
    self._dirty = true
    -- A taxi node that named this NPC goes back to having nobody named.
    if rec.kind == "flightmaster" then
        local data = AA.ServiceNPCData
        local list = data and type(data.categories) == "table" and data.categories.flightmaster
        for i = 1, #(type(list) == "table" and list or {}) do
            if type(list[i]) == "table" and list[i].fm and list[i].fm.key == rec.key then list[i].fm = nil end
        end
    end
    logf("Info", "%s (%s%s) was not at its listed spot on %d visits -- the imported list is "
        .. "wrong about it and it is not offered again.", tostring(rec.n), tostring(rec.kind),
        rec.zone and (", " .. rec.zone) or "", SC.cfg.MISS_VISITS)
end

-- One claim the character is standing at. Returns "seen", "absent" (this pass
-- counted a visit), or nil (nothing learned).
function SC:_check(rec, w, t, canMiss)
    local fx, fy, fz, found
    if rec.kind == "mailbox" then
        local lim = (SC.cfg.NEAR_YD + 10) ^ 2
        for i = 1, #w.boxes do
            local x, y, z = objPos(w.boxes[i])
            if x then
                local dx, dy = x - rec.lx, y - rec.ly
                if (dx * dx + dy * dy) <= lim then found, fx, fy, fz = true, x, y, z break end
            end
        end
    else
        local o = (rec.id and w.ids[rec.id]) or (type(rec.n) == "string" and w.names[rec.n:lower()]) or nil
        if o then
            found = true
            fx, fy, fz = objPos(o)
        end
    end

    if found then
        self._visit[rec.key] = nil
        if self._misses[rec.key] then self._misses[rec.key] = nil self._dirty = true end
        if self._missing[rec.key] then
            self._missing[rec.key] = nil
            self._dirty = true
            logf("Info", "%s is at its listed spot after all -- offered again.", tostring(rec.n))
        end
        if fx and not rec.posSeen then
            local off = ((fx - rec.lx) ^ 2 + (fy - rec.ly) ^ 2) ^ 0.5
            rec.x, rec.y, rec.z, rec.posSeen = fx, fy, fz, true
            self._seen[rec.key] = { fx, fy, fz, stamp() }
            self._dirty = true
            logf("Debug", "%s (%s) is where the imported list says, %.0f yd off -- position seen.",
                tostring(rec.n), tostring(rec.kind), off)
        end
        return "seen"
    end

    -- NOT SEEN. Whether that means "not there" depends on everything else
    -- having been readable: a nil is a question.
    local healthy = w.ok and ((rec.kind == "mailbox") and (w.named + w.objects) > 0 or w.named > 0)
    if not (healthy and canMiss) then return nil end

    local v = self._visit[rec.key]
    if not v then
        self._visit[rec.key] = { at = t, x = rec.lx, y = rec.ly, m = rec.m }
        return nil
    end
    if v.counted or (t - v.at) < SC.cfg.DWELL_S then return nil end
    v.counted = true
    local m = self._misses[rec.key] or { n = 0 }
    if m.at and (t - m.at) < SC.cfg.VISIT_GAP_S then return nil end
    m.n, m.at = m.n + 1, t
    self._misses[rec.key] = m
    self._dirty = true
    if m.n >= SC.cfg.MISS_VISITS and not self._missing[rec.key] then self:_demote(rec) end
    return "absent"
end

-- One pass: every claim within NEAR_YD of the character is looked for.
function SC:Tick(t)
    if not self:Enabled() then return end
    if type(t) ~= "number" then t = now() end
    local OM = AA.ObjectManager
    local px, py
    if OM and OM.GetPlayerPosition then
        pcall(function() px, py = OM:GetPlayerPosition() end)
    end
    px, py = num(px), num(py)
    local map
    pcall(function() map = AA.Travel and AA.Travel.PlayerMapID and AA.Travel:PlayerMapID() end)
    map = tonumber(map)
    if not (px and py and map) then return end

    -- A visit is over once the character has walked away from it.
    local leave = SC.cfg.LEAVE_YD * SC.cfg.LEAVE_YD
    for key, v in pairs(self._visit) do
        local dx, dy = v.x - px, v.y - py
        if v.m ~= map or (dx * dx + dy * dy) > leave then self._visit[key] = nil end
    end

    local near = SC.cfg.NEAR_YD * SC.cfg.NEAR_YD
    local flat = self:_flat(map)
    local w, canMiss
    for i = 1, #flat do
        local raw = flat[i].raw
        local dx, dy = raw[3] - px, raw[4] - py
        if (dx * dx + dy * dy) <= near then
            if not w then
                w = self:_world()
                -- A ghost sees no living NPC, and a taxi passes over a town
                -- without stopping in it. Unreadable is "do not count".
                local dead = tri(UnitIsDeadOrGhost, "player")
                local taxi = tri(UnitOnTaxi, "player")
                canMiss = (dead == false) and (taxi == false)
            end
            local rec = self:Record(flat[i].kind, map, raw)
            -- A claim whose NPC already has a capture has nothing left to learn.
            if not self:Captured(rec) then self:_check(rec, w, t, canMiss) end
        end
    end
    if self._dirty then self:_save() end
end

-- What a service window just proved, in words, when it proved a claim. Used by
-- aa/systems/service_learn.lua for its "learned:" line.
function SC:NoteFor(category, row)
    if not (self:Enabled() and type(row) == "table" and tonumber(row.m)) then return nil end
    local rows = self:Rows(category, tonumber(row.m))
    for i = 1, #(rows or {}) do
        local raw = rows[i]
        if (row.id and raw[1] == row.id) or (not row.id and raw[2] == row.n) then
            return "the imported list was right"
        end
    end
    return nil
end

-- For a probe:  return AA.ServiceClaims:Report()
function SC:Report()
    local function count(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end
    local D = AA.ServiceClaimsData
    return ("enabled=%s rows=%s seen=%d missing=%d misses=%d attached=%d faction=%s")
        :format(tostring(self:Enabled()), tostring(D and D.rows), count(self._seen),
            count(self._missing), count(self._misses), count(self._attached), tostring(self:Faction()))
end

function SC:Init()
    if not self:Enabled() then return self end
    self:_load()
    local attached = self:AttachFlightNodes()
    self:Sync()
    logf("Info", "%s imported service claims loaded (%s); %d flight points now name their "
        .. "flight master. Claims, not facts: each is confirmed or dropped as you play.",
        tostring(AA.ServiceClaimsData.rows), tostring(AA.ServiceClaimsData.date), attached)

    -- Own ticker, like merchant_visit.lua: V2 has no central loop over systems.
    if not self._frame and type(CreateFrame) == "function" then
        pcall(function()
            local f = CreateFrame("Frame")
            local last = 0
            f:SetScript("OnUpdate", function()
                local t = now()
                if (t - last) < SC.cfg.TICK_S then return end
                last = t
                local okT, err = pcall(SC.Tick, SC, t)
                if not okT and not SC._tickWarned then
                    SC._tickWarned = true
                    logf("Warn", "tick failed: %s", tostring(err))
                end
            end)
            self._frame = f
        end)
    end
    return self
end

return SC
