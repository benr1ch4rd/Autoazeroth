-- aa/systems/service_learn.lua -- AA.ServiceLearn
--
-- EVERY SERVICE WINDOW THAT OPENS TEACHES THE BOT WHO OPENED IT.
--
-- Owner, 2026-10-07, after the guide rows shipped: repairers are still the
-- gap -- five known. The guides CLAIM two; the client will not say (no
-- npcFlags); a title is a guess. One thing does know: the merchant window.
-- While it is open CanMerchantRepair() answers for the NPC it belongs to.
--
-- aa/systems/buying.lua already captured a merchant -- but only from inside
-- Buying:Tick, so only when Buying was enabled, the merchant stocked something,
-- the bot had opened it AND the NPC was targeted. This file does it on the
-- EVENT, for a window the player opened as much as one the bot did:
--
--   MERCHANT_SHOW    vendor; and repair when CanMerchantRepair() is true
--   TRAINER_SHOW     class_trainer / profession_trainer (IsTradeskillTrainer)
--   TAXIMAP_OPENED   flightmaster
--   CONFIRM_BINDER,  innkeeper
--   HEARTHSTONE_BOUND
--   BANKFRAME_OPENED    banker        } added 2026-10-13, so a claim from the
--   AUCTION_HOUSE_SHOW  auctioneer    } imported service list can be confirmed
--   MAIL_SHOW           mailbox       } in these roles too. See below.
--
-- Rows go through AA.NpcCapture -- the existing user_npcs/ writer, which reads
-- back what it wrote and compares -- so they are CAPTURES: they persist, they
-- win ties with guide rows, and nothing generated is ever touched.
--
-- === THREE ANSWERS, NOT TWO ==============================================
--
-- CanMerchantRepair() is a Blizzard boolean. MEASURED 2026-10-07 on
-- 1.60.1.70245 through the bridge, with NO merchant window open: a plain
-- boolean `false`, not secret. So the API answers `false`, not nil, when there
-- is nothing to repair at, and a `false` read while a window is open is taken
-- as a definite "this merchant does not repair". NOT MEASURED: the read at an
-- open non-repairer's window, and whether the value turns secret there. A
-- throw, a secret or a nil is "unknown" and changes nothing: the vendor row is
-- written without an answer and no claim is refuted.
--
-- A definite false is REMEMBERED on the vendor row (`r=false` in
-- user_npcs/vendor.lua). guide_services.lua reads it and stops claiming that
-- NPC repairs, in this session and after a reload; the object manager is told
-- not to offer it as a repair candidate.
--
-- === WHO IS IT ===========================================================
--
-- The window does not say whose it is. The interaction token "npc" is asked
-- first and the player's target second; the unit is then matched into the
-- object manager -- by GUID, else by name among units within NEAR_YD of the
-- player -- because the position and the creature id come from there, not
-- from a Unit API. Nobody found, nothing written: a row with an invented
-- position walks the character somewhere real.
--
-- NOT MEASURED: whether "npc" resolves on this client (it read as absent with
-- no window open, which proves nothing), and whether each event reaches a
-- host-registered frame. MERCHANT_SHOW was verified REGISTERED on the frame
-- guide_services.lua used to own (IsEventRegistered true); none has been seen
-- to fire. ServiceLearn._seen counts every event received, so one probe after
-- a vendor visit answers it:  return AA.ServiceLearn:Report()
--
-- classic_beta ONLY. On any other flavour Init does nothing at all.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local SL = {
    name = "ServiceLearn",
    _seen = {},      -- [event] = how many times it reached us
    _last = nil,     -- the last thing learned, for a probe
}
AA.ServiceLearn = SL

local LOG = "ServiceLearn"

SL.cfg = {
    FLAVOUR = "classic_beta",
    -- How long after MERCHANT_SHOW the NPC is identified. Our frame can be
    -- handed the event before the merchant frame has shown itself and written
    -- its title; CanMerchantRepair() is read AT the event and carried across.
    SETTLE = 0.2,
    -- An NPC whose window is open is within interaction range; this is that,
    -- with room for the object manager's reach-adjusted distances.
    NEAR_YD = 20,
    -- When all we have is the player's TARGET (the interaction unit did not
    -- answer), it has to be this close to be believed. A bot-opened window does
    -- not move the target, and a stale target across the room is a different
    -- NPC; inside interaction range it is very probably the one.
    TARGET_YD = 10,
    -- What a TITLE MATCH is allowed to do (object_manager.lua, "A TITLE IS A
    -- GUESS"). Owner brief: at most 2 candidate attempts per run, within 150 yd.
    POLICY = {
        repair = { maxDist = 150, perRun = 2, window = 300, maxRuns = 2 },
        vendor = { maxDist = 150, perRun = 2, window = 300, maxRuns = 2 },
    },
}

SL.EVENTS = { "MERCHANT_SHOW", "TRAINER_SHOW", "TAXIMAP_OPENED",
              "CONFIRM_BINDER", "HEARTHSTONE_BOUND",
              -- NOT MEASURED ON THIS CLIENT: MD/classic_beta/client-api.md does
              -- not record any of these three. They are 1.x events and are
              -- asked for; each is registered on its own (Init), a refused one
              -- is Warned once and that role simply stays unconfirmed. Nothing
              -- is inferred from a window that was never announced.
              "BANKFRAME_OPENED", "AUCTION_HOUSE_SHOW", "MAIL_SHOW" }

-- What the log calls each category: "learned: <name> <this> (<place>)".
SL.VERB = {
    repair             = "repairs",
    vendor             = "is a vendor",
    class_trainer      = "is a class trainer",
    profession_trainer = "is a profession trainer",
    flightmaster       = "is a flight master",
    innkeeper          = "is an innkeeper",
    banker             = "is a banker",
    auctioneer         = "is an auctioneer",
    mailbox            = "is a mailbox",
}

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

local function str(v)
    if AA.Unwrap then
        local okU, u = pcall(AA.Unwrap, v)
        if okU then v = u end
    end
    if isSecret(v) or type(v) ~= "string" or v == "" then return nil end
    return v
end

local function num(v)
    if AA.UnwrapNum then
        local okU, u = pcall(AA.UnwrapNum, v)
        if okU then v = u end
    end
    if isSecret(v) then return nil end
    return tonumber(v)
end

-- A Blizzard boolean as true / false / nil. nil is "could not tell": the call
-- is missing, it threw, it answered a secret, or it answered nothing.
local function tri(fn, ...)
    if type(fn) ~= "function" then return nil end
    local okC, v = pcall(fn, ...)
    if not okC or v == nil or isSecret(v) then return nil end
    local out
    -- The comparison is inside a pcall as well: issecretvalue may be absent,
    -- and comparing a secret throws.
    pcall(function()
        if v == true or v == 1 then out = true elseif v == false then out = false end
    end)
    return out
end
SL._tri = tri

function SL.ReadCanRepair() return tri(CanMerchantRepair) end

local function playerPos()
    local OM = AA.ObjectManager
    local x, y, z
    if OM and OM.GetPlayerPosition then
        pcall(function() x, y, z = OM:GetPlayerPosition() end)
    end
    return num(x), num(y), num(z)
end

-- "Auberdine", else "Darkshore", else nil. For the log line only.
local function place()
    local s
    pcall(function() s = str(GetSubZoneText and GetSubZoneText()) end)
    if not s then pcall(function() s = str(GetZoneText and GetZoneText()) end) end
    return s
end

-- --------------------------------------------------------------- who is it

local function entryPos(o)
    local x, y, z
    pcall(function() x, y, z = o.x, o.y, o.z end)
    if not num(x) then
        pcall(function() x, y, z = o.position() end)
    end
    if not num(x) then
        pcall(function()
            local p = o.pointer
            if p ~= nil and type(p) ~= "table" and type(Host.ObjectPosition) == "function" then
                x, y, z = Host.ObjectPosition(p)
            end
        end)
    end
    return num(x), num(y), num(z)
end

-- The creature id: the entry's own field, then the native, then the GUID.
-- "Creature-0-<server>-<map>-<zone>-<ID>-<spawn>" -- the sixth field.
local function entryId(o, guid)
    local id
    pcall(function() id = num(o.id) end)
    if not (id and id > 0) then
        pcall(function()
            local p = o.pointer
            local f = Host.ObjectID or Host.ObjectId
            if p ~= nil and type(p) ~= "table" and type(f) == "function" then id = num(f(p)) end
        end)
    end
    if not (id and id > 0) and type(guid) == "string" then
        local kind, gid = guid:match("^(%a+)%-%d+%-%d+%-%d+%-%d+%-(%d+)%-")
        if (kind == "Creature" or kind == "Vehicle") and tonumber(gid) then id = tonumber(gid) end
    end
    if id and id > 0 then return id end
    return nil
end

-- Match the unit behind an open window into the object manager.
-- Returns { n, id, x, y, z, m, s } or nil + why.
--
-- ORDER OF TRUST: the interaction unit "npc" (it IS the NPC the window belongs
-- to); then `expect`, a name the window itself shows (the merchant frame's
-- title), which outranks the target -- a target of another name is a
-- bystander, and with no target of that name the title alone is matched into
-- the object manager; then the bare target, inside TARGET_YD only.
function SL:Identify(expect)
    local name, guid
    local limit = SL.cfg.NEAR_YD
    for _, unit in ipairs({ "npc", "target" }) do
        local exists = tri(UnitExists, unit)
        -- The target is only believed when it is an NPC. "npc" always is.
        local player = (unit == "target") and tri(UnitIsPlayer, unit) or false
        if exists ~= false and player ~= true then
            pcall(function() name = str(UnitName and UnitName(unit)) end)
            if name and unit == "target" and expect and name ~= expect then name = nil end
            if name then
                pcall(function() guid = str(UnitGUID and UnitGUID(unit)) end)
                if unit == "target" and not expect then limit = SL.cfg.TARGET_YD end
                break
            end
        end
    end
    if not name then name = expect end
    if not name then return nil, "neither the interaction unit nor the target has a readable name" end

    local OM = AA.ObjectManager
    if not (OM and OM.List) then return nil, "object manager unavailable" end
    local px, py = playerPos()
    if not px then return nil, "player position unreadable" end

    local best, bestD, bx, by, bz
    for _, bucket in ipairs({ "units", "friends" }) do
        local okL, list = pcall(function() return OM:List(bucket) end)
        if okL and type(list) == "table" then
            for i = 1, #list do
                local o = list[i]
                local og, on
                pcall(function() og = str(o.guid) end)
                pcall(function() on = str(o.name) end)
                local same = (guid and og and og == guid) or ((not guid or not og) and on == name)
                if same then
                    local x, y, z = entryPos(o)
                    if x and y and z and not (x == 0 and y == 0 and z == 0) then
                        local d = ((x - px) ^ 2 + (y - py) ^ 2) ^ 0.5
                        -- NEAR_YD applies to a GUID match too: a window is
                        -- only open at an NPC we are standing next to, and a
                        -- stale token must not place a row across the zone.
                        if d <= limit and (not bestD or d < bestD) then
                            best, bestD, bx, by, bz = o, d, x, y, z
                        end
                    end
                end
            end
        end
        if best then break end
    end
    if not best then
        return nil, ("'%s' is not within %d yd in the object manager"):format(name, limit)
    end

    local mapId = AA.Travel and AA.Travel.PlayerMapID and AA.Travel:PlayerMapID()
    if not tonumber(mapId) then return nil, "map id unreadable" end

    if not guid then pcall(function() guid = str(best.guid) end) end
    local row = { n = name, x = bx, y = by, z = bz, m = tonumber(mapId), id = entryId(best, guid) }

    -- The <Title>, when the tooltip gives one. It is what makes a row readable
    -- later, and it is the evidence the candidate keyword list is built from.
    pcall(function()
        if guid and OM.TokenInfo then
            local p = best.pointer
            if type(p) == "table" then p = nil end
            local info = OM:TokenInfo(p, guid, true)
            row.s = info and str(info.title) or nil
        end
    end)
    return row
end

-- ------------------------------------------------------------------- learn

local function existing(category, row)
    local NC = AA.NpcCapture
    local okL, rows = pcall(function() return NC:List(category) end)
    if not okL or type(rows) ~= "table" then return nil end
    for i = 1, #rows do
        local r = rows[i]
        if r.m == row.m then
            if row.id and r.id == row.id then return r end
            if type(r.n) == "string" and r.n == row.n
                and math.abs((r.x or 0) - row.x) < 10 and math.abs((r.y or 0) - row.y) < 10 then
                return r
            end
        end
    end
    return nil
end

-- Write one row to one category. Returns "new", "updated", "same" or nil+why.
-- "same" writes nothing: opening the same vendor every ten minutes must not
-- rewrite the file every ten minutes.
function SL:Learn(category, row, note)
    local NC = AA.NpcCapture
    if not (NC and NC.Add and NC.IsCategory and NC.IsCategory(category)) then
        return nil, "capture store unavailable"
    end
    local old = existing(category, row)
    -- A window that proved a row of the imported service list says so.
    if note == nil and AA.ServiceClaims and AA.ServiceClaims.NoteFor then
        pcall(function() note = AA.ServiceClaims:NoteFor(category, row) end)
    end
    local rec = { n = row.n, id = row.id or (old and old.id), x = row.x, y = row.y, z = row.z,
                  m = row.m, s = row.s or (old and old.s), r = row.r }
    -- An unreadable answer does not erase one we already had.
    if rec.r == nil and old then rec.r = old.r end

    if old and old.r == rec.r and old.s == rec.s and old.id == rec.id
        and math.abs((old.x or 0) - rec.x) < 3 and math.abs((old.y or 0) - rec.y) < 3 then
        return "same"
    end
    -- NpcCapture:Add replaces a row with the same id; a row it would not
    -- recognise as the same (the old one had no id) is replaced here, by
    -- position, so the file does not grow a second copy.
    if old and not (old.id and rec.id and old.id == rec.id) then
        for k, v in pairs(rec) do old[k] = v end
        local okS, err = NC:Save(category)
        if not okS then return nil, err end
        NC:Merge()
    else
        local okA, err = NC:Add(category, rec)
        if not okA then return nil, err end
    end

    if not old then
        local where = place()
        logf("Info", "learned: %s %s%s%s", tostring(rec.n),
            SL.VERB[category] or ("is a " .. category),
            where and (" (" .. where .. ")") or "",
            note and (" -- " .. note) or "")
        self._last = { category = category, name = rec.n, id = rec.id }
        return "new"
    end
    return "updated"
end

-- Tell the object manager and the guide rows what the capture files now say.
function SL:Sync()
    local NC, OM, GS = AA.NpcCapture, AA.ObjectManager, AA.GuideServices
    if not (NC and NC.List) then return false end
    local function names(category, pred)
        local out = {}
        local okL, rows = pcall(function() return NC:List(category) end)
        if okL and type(rows) == "table" then
            for i = 1, #rows do
                if type(rows[i].n) == "string" and (not pred or pred(rows[i])) then
                    out[#out + 1] = rows[i].n
                end
            end
        end
        return out
    end
    if OM and OM.ServiceKnown and OM.ServiceReject then
        OM:ServiceKnown("repair", names("repair"))
        OM:ServiceKnown("vendor", names("vendor"))
        -- A merchant whose window said "cannot repair" is never a repair
        -- candidate again, this session or the next.
        local no = names("vendor", function(r) return r.r == false end)
        for i = 1, #no do OM:ServiceReject("repair", no[i], "its merchant window said it cannot repair") end
    end
    -- Guide rows stand down for a capture of the same NPC; re-evaluate.
    if GS and GS.Merge then pcall(function() GS:Merge() end) end
    -- So do rows of the imported service list, and a "cannot repair" answer
    -- ends a repair claim there.
    if AA.ServiceClaims and AA.ServiceClaims.Sync then
        pcall(function() AA.ServiceClaims:Sync() end)
    end
    return true
end

-- ------------------------------------------------------------------ events

-- The merchant window names its owner in its title bar. buying.lua has read
-- it as a fallback since 2026-09-29.
--
-- Believed only while the merchant frame is SHOWN: a hidden frame still
-- carries the last merchant's name.
local function merchantTitle()
    local s
    pcall(function()
        local mf, t = MerchantFrame, MerchantFrameTitleText
        if mf and mf.IsShown and mf:IsShown() and t and t.GetText then s = str(t:GetText()) end
    end)
    return s
end

-- `haveCan` true means `canAtEvent` IS the answer (read when the event fired),
-- nil included; false means read it now.
function SL:OnMerchant(canAtEvent, haveCan)
    local row, why = self:Identify(merchantTitle())
    if not row then
        logf("Debug", "merchant window: %s -- nothing recorded.", tostring(why))
        return nil, why
    end
    local can = canAtEvent
    if not haveCan then can = SL.ReadCanRepair() end
    local GS = AA.GuideServices

    -- Was the guide claiming this one repairs? Asked BEFORE anything is
    -- written, because the write is what makes the claim stand down.
    local claimed = false
    pcall(function()
        local list = AA.ServiceNPCData.categories.repair
        for i = 1, #list do
            local e = list[i]
            if e._guide and e.claimed and e.m == row.m and type(e.n) == "string"
                and e.n:lower() == row.n:lower() then claimed = true end
        end
    end)

    row.r = can
    local res = { vendor = self:Learn("vendor", row) }
    if can == true then
        res.repair = self:Learn("repair", row, claimed and "the guide was right" or nil)
        if GS and GS.NoteMerchant then pcall(function() GS:NoteMerchant(row.n, true, row.m) end) end
    elseif can == false then
        if claimed then
            logf("Info", "learned: %s does NOT repair%s -- the guide said it did; kept as a vendor.",
                row.n, place() and (" (" .. place() .. ")") or "")
        end
        if GS and GS.NoteMerchant then pcall(function() GS:NoteMerchant(row.n, false, row.m) end) end
        res.repair = "no"
    else
        logf("Debug", "%s: CanMerchantRepair() was unreadable -- recorded as a vendor, "
            .. "repair left unknown.", row.n)
    end
    -- The window is also the check on the item -> sellers claims (vendor_items.lua):
    -- a claimed item this merchant does not list is demoted. Needs the npc id.
    if row.id and AA.VendorItems and AA.VendorItems.OnMerchant then
        pcall(function() AA.VendorItems:OnMerchant(row.id) end)
    end
    self:Sync()
    return res, row
end

function SL:OnTrainer()
    local row, why = self:Identify()
    if not row then return nil, why end
    -- IsTradeskillTrainer() is present on this client and answered a plain
    -- `false` with no window open (measured 2026-10-07). Unreadable: do not
    -- guess which kind of trainer this is.
    local trade = tri(IsTradeskillTrainer)
    if trade == nil then
        logf("Debug", "%s: could not tell a class trainer from a profession trainer "
            .. "-- nothing recorded.", row.n)
        return nil, "trainer kind unreadable"
    end
    local category = trade and "profession_trainer" or "class_trainer"
    local res = { [category] = self:Learn(category, row) }
    self:Sync()
    return res, row
end

function SL:OnTaxi()
    local row, why = self:Identify()
    if not row then return nil, why end
    local res = { flightmaster = self:Learn("flightmaster", row) }
    self:Sync()
    return res, row
end

function SL:OnBind()
    local row, why = self:Identify()
    if not row then return nil, why end
    local res = { innkeeper = self:Learn("innkeeper", row) }
    self:Sync()
    return res, row
end

function SL:OnBank()
    local row, why = self:Identify()
    if not row then return nil, why end
    local res = { banker = self:Learn("banker", row) }
    self:Sync()
    return res, row
end

function SL:OnAuction()
    local row, why = self:Identify()
    if not row then return nil, why end
    local res = { auctioneer = self:Learn("auctioneer", row) }
    self:Sync()
    return res, row
end

-- A mailbox is a GAMEOBJECT: there is no interaction unit and no target. The
-- nearest object named "Mailbox" inside NEAR_YD is the one whose window is
-- open; none in the object manager, nothing written.
function SL:IdentifyMailbox()
    local OM = AA.ObjectManager
    if not (OM and OM.List) then return nil, "object manager unavailable" end
    local px, py = playerPos()
    if not px then return nil, "player position unreadable" end
    local okL, list = pcall(function() return OM:List("objects") end)
    if not okL or type(list) ~= "table" then return nil, "object list unreadable" end
    local best, bestD, bx, by, bz
    for i = 1, #list do
        local o = list[i]
        local on
        pcall(function() on = str(o.name) end)
        if on and on:lower():find("mailbox", 1, true) then
            local x, y, z = entryPos(o)
            if x and y and z and not (x == 0 and y == 0 and z == 0) then
                local d = ((x - px) ^ 2 + (y - py) ^ 2) ^ 0.5
                if d <= SL.cfg.NEAR_YD and (not bestD or d < bestD) then
                    best, bestD, bx, by, bz = o, d, x, y, z
                end
            end
        end
    end
    if not best then
        return nil, ("no mailbox within %d yd in the object manager"):format(SL.cfg.NEAR_YD)
    end
    local mapId = AA.Travel and AA.Travel.PlayerMapID and AA.Travel:PlayerMapID()
    if not tonumber(mapId) then return nil, "map id unreadable" end
    local name
    pcall(function() name = str(best.name) end)
    local id
    pcall(function() id = num(best.id) end)
    return { n = name or "Mailbox", x = bx, y = by, z = bz, m = tonumber(mapId),
             id = (id and id > 0) and id or nil }
end

function SL:OnMail()
    local row, why = self:IdentifyMailbox()
    if not row then return nil, why end
    local res = { mailbox = self:Learn("mailbox", row) }
    self:Sync()
    return res, row
end

SL.HANDLER = {
    MERCHANT_SHOW     = "OnMerchant",
    TRAINER_SHOW      = "OnTrainer",
    TAXIMAP_OPENED    = "OnTaxi",
    CONFIRM_BINDER    = "OnBind",
    HEARTHSTONE_BOUND = "OnBind",
    BANKFRAME_OPENED   = "OnBank",
    AUCTION_HOUSE_SHOW = "OnAuction",
    MAIL_SHOW          = "OnMail",
}

function SL:OnEvent(event)
    self._seen[event] = (self._seen[event] or 0) + 1
    local h = SL.HANDLER[event]
    if not h then return end
    -- The guide rows may not have been merged yet (RXP parses late).
    pcall(function()
        if AA.GuideServices and AA.GuideServices.Refresh then AA.GuideServices:Refresh() end
    end)
    local run
    if event == "MERCHANT_SHOW" then
        -- THE ANSWER IS READ NOW AND THE NPC IDENTIFIED A BEAT LATER. Now,
        -- because CanMerchantRepair() answers `false` once the window has
        -- closed, and a late read after a quick close would record a repairer
        -- as "cannot repair". Later, because the frame may not have shown
        -- itself or written its title yet.
        local can = SL.ReadCanRepair()
        run = function() return self:OnMerchant(can, true) end
    else
        run = function() return self[h](self) end
    end
    local function guarded()
        local okH, err = pcall(run)
        if not okH then logf("Warn", "%s handler failed: %s", event, tostring(err)) end
    end
    local T = C_Timer
    if event == "MERCHANT_SHOW" and T and type(T.After) == "function" then
        local okT = pcall(T.After, SL.cfg.SETTLE, guarded)
        if okT then return end
    end
    guarded()
end

-- For a probe: which events have reached this frame, and what was learned.
function SL:Report()
    local parts = {}
    for i = 1, #SL.EVENTS do
        parts[#parts + 1] = SL.EVENTS[i] .. "=" .. tostring(self._seen[SL.EVENTS[i]] or 0)
            .. (self._registered and self._registered[SL.EVENTS[i]] and "" or "(not registered)")
    end
    local last = self._last
    return table.concat(parts, " ") .. " last="
        .. (last and (tostring(last.name) .. "/" .. tostring(last.category)) or "none")
end

function SL:Enabled()
    local flavour = AA.Flavour and AA.Flavour.Get and AA.Flavour:Get() or nil
    return flavour == SL.cfg.FLAVOUR
end

function SL:Init()
    if not self:Enabled() then return self end

    local OM = AA.ObjectManager
    if OM and OM.ServicePolicy then
        for service, policy in pairs(SL.cfg.POLICY) do OM:ServicePolicy(service, policy) end
    end
    self:Sync()

    if not self._frame and type(CreateFrame) == "function" then
        self._registered = {}
        pcall(function()
            local f = CreateFrame("Frame")
            for i = 1, #SL.EVENTS do
                -- Each on its own: one refused event must not cost the others.
                local okR = pcall(function() f:RegisterEvent(SL.EVENTS[i]) end)
                self._registered[SL.EVENTS[i]] = okR and true or false
                if not okR then
                    logf("Warn", "could not register %s -- that source of learning is off.",
                        SL.EVENTS[i])
                end
            end
            f:SetScript("OnEvent", function(_, event) SL:OnEvent(event) end)
            self._frame = f
        end)
    end
    return self
end

return SL
