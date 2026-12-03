-- aa/systems/fishing_rare.lua
-- AA.FishingRare -- rare-drop fishing, a MODE of AA.Fishing (retail only).
--
-- Design (binding): docs/superpowers/specs/2026-10-18-fishing-rare-drops-design.md
--
-- Some spots are worth farming for one rare catch -- the first is Strange Goop
-- in Zereth Mortis. Plain fishing stops the bot when the bags fill, so a farm
-- like that lasts one bag. This mode fishes a script's fixed positions, and when
-- the bags fill: remembers the spot, mails the whitelisted items to the
-- script's recipient, vendors, lets Auto Destroy drain, then picks the next
-- position and goes back to fishing.
--
--   FISH --trigger--> LEAVE -> TO_VENDOR -> VENDOR -> DESTROY -> TO_MAILBOX -> MAIL
--        -> AFTERTRIP -> PICK -> TRAVEL -> FISH
--   Owner, 2026-10-18: "go to XYZ, find the water, fish, vendor / destroy, mail
--   any strange goop we get, go back rinse repeat" -- vendor and destroy FIRST,
--   then the mail (the mailed items are vetoed from both, so the order is safe).
--   (the rotate timer and the player trigger go FISH -> LEAVE -> PICK, no trip)
--
-- THE SPLIT
--   aa/systems/fishing_rare_logic.lua   pure: parser, Pick, triggers, recipient
--   aa/systems/mailer.lua               the mail send itself
--   this file                           the state machine, client reads, travel
--   aa/systems/fishing.lua              calls Tick() from Fishing:update and
--                                       runs the normal cast/bite/loot loop
--                                       whenever Tick answers "ready"
--   aa/scripts/fishing/panel.lua        the "Fishing Rare Drops" section
--
-- Every state owns the tick. Tick returns TRUE only in FISH, at the position,
-- facing, with no trigger due -- that is the one moment the normal loop may
-- cast. Triggers are checked only BETWEEN casts; a running channel is left
-- alone, and LEAVE stops it and waits for the channel to end before any travel
-- (anti-goal: never leave a bobber in the water).
--
-- Gaps in the design filled here, each with the reason, are listed at the
-- bottom of this file ("DECISIONS NOT IN THE DESIGN").
local Host, AA = ...

local L = AA.FishingRareLogic

local R = {
    _st = nil,          -- the run in hand (nil when the mode is not running)
    _refusal = nil,     -- why the last start was refused, for the panel
    _scripts = nil,     -- cached script list
    _flying = false,    -- a flight leg we started (AA.Fishing:_ourFlight)
}

R.cfg = {
    ARRIVE = 2.0,             -- yd: "arrive within 2 yd of the position"
    ARRIVE_ASK = 1.2,         -- yd handed to Navigation as arriveWithin
    ACCEPT_ON_STALL = 4.0,    -- yd: a stalled leg this close IS arrival (fishing.lua's lesson)
    SERVICE_ARRIVE = 4.0,     -- yd from a script @mailbox / @vendor before interacting
    STALL = 20,               -- s with no progress before a leg counts as failed
    REISSUE = 2,              -- s between MoveTo re-issues while navigation is idle
    -- FACING (owner, 2026-10-18: "when we go to 1 of the 7 spots, it needs to
    -- turn to the water too"). The big turn is AA.Steering:FaceAngle's
    -- rate-limited sweep; inside FACE_FINISH it lands EXACTLY on the goal with
    -- fishing.lua's _turnInPlace (a sub-10-degree set, not a visible snap) --
    -- FaceAngle itself stops at its 8-degree deadzone. Fishing gets the
    -- character only once the BODY reads within FACE_EPS of the goal (or the
    -- turn timed out, which is logged: a cast thrown the wrong way comes back
    -- "not fishable" and moves to the next bearing).
    FACE_EPS = 0.12,          -- rad: accepted once _turnInPlace has had FACE_SETTLE
    FACE_EXACT = 0.03,        -- rad: on the goal
    FACE_FINISH = 0.16,       -- rad: inside this, set the goal exactly
    FACE_SETTLE = 0.3,        -- s for the exact set to read back
    FACE_TIMEOUT = 4.0,       -- s: turn budget before casting on what we have
    UNFISHABLE_MAX = 3,       -- "not fishable" answers per visit before the spot is skipped
    BEARINGS = 16,            -- water ring search: bearings probed
    PROBE_DIST = 13,          -- yd: the cast throw (fishing.lua SWARM.THROW_DIST)
    -- A probe point is WATER when a liquid surface is traced there, at or above
    -- the ground under it (less this slack), and within LIQUID_Z_BAND of our
    -- feet (not a waterfall overhead, not a pool far below a cliff). NOT a
    -- depth test: measured 2026-10-18 at Dimensional Falls spot 1 -- a spot
    -- that fishes -- the water is 0.1yd deep over the ground on every bearing
    -- (liquid -84.4, ground -84.5), so any useful minimum depth rejects it.
    LIQUID_SLACK = 0.2,
    LIQUID_Z_BAND = 6,
    DWELL = 8,                -- s a player must stay near the position
    LEAVE_WAIT = 4,           -- s to wait for the channel to end after stopping it
    USER_MAIL_WAIT = 60,      -- s to wait for a mail frame the user opened by hand
    VENDOR_MAX = 120,         -- s for the merchant visit
    DESTROY_GRACE = 1.5,      -- s for Auto Destroy to arm once released
    DESTROY_MAX = 120,        -- s for the drain
    START_WAIT = 10,          -- s an unreadable map / name may be retried before refusing
    SHIPPED_DIR = "aa/scripts/fishing/rare_drops",
}

local HOLD = "fishing_rare"
local LOG = "Fishing"

AA.FishingRare = R

-- ---------------------------------------------------------------- reads

local function now()
    local t = 0
    pcall(function() t = GetTime() end)
    return t
end

local function rcfg(key, default)
    return AA.Config:Get("fishing.rare." .. key, default)
end

local function playerPos()
    local OM = AA.ObjectManager
    if not (OM and OM.GetPlayerPosition) then return nil end
    local ok, x, y, z = pcall(OM.GetPlayerPosition, OM)
    if ok and type(x) == "number" then return x, y, z end
    return nil
end

local function dist2(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return (dx * dx + dy * dy) ^ 0.5
end

local function playerFacing()
    local f
    pcall(function() f = Host.ObjectFacing(Host.Object("player")) end)
    f = tonumber(f)
    return f
end

local function frameShown(name)
    local s = false
    pcall(function()
        local f = Host[name]
        s = f and f.IsShown and f:IsShown() and true or false
    end)
    return s
end

local function freeSlots(F)
    local n
    pcall(function() n = F._freeSlots and F._freeSlots() end)
    return tonumber(n)
end

local function myNameRealm()
    local name, realm
    pcall(function()
        local n = UnitName("player")
        if AA.Unwrap then n = AA.Unwrap(n) end
        if type(n) == "string" then name = n end
    end)
    pcall(function()
        local f = GetNormalizedRealmName or GetRealmName
        local r = f and f()
        if AA.Unwrap then r = AA.Unwrap(r) end
        if type(r) == "string" then realm = r end
    end)
    return name, realm
end

local function currentMap()
    local loc = AA.Routes and AA.Routes.CurrentLocation and AA.Routes.CurrentLocation()
    local m = loc and tonumber(loc.map)
    if m and m > 0 then return m end
    return nil
end

function R:IsRetail()
    return not (AA.IsClassicFlavour and AA.IsClassicFlavour())
end

-- Switched on, and on retail. Classic never runs this mode (non-goal).
--
-- Never explicitly set (nil) means "on when a script is picked": 2026-10-18 the
-- owner picked Strange Goop in the panel, never ticked the box, and plain
-- stand-still fishing ran instead (measured live: enabled nil, script set).
-- An explicit false still wins.
function R:Enabled()
    if not self:IsRetail() then return false end
    local e = rcfg("enabled", nil)
    if e == nil then
        local s = rcfg("script", "")
        return type(s) == "string" and s ~= ""
    end
    return e == true
end

function R:Active() return self._st ~= nil end

-- ---------------------------------------------------------------- scripts

local function readText(path)
    if AA.ReadSource then
        local ok, t = pcall(AA.ReadSource, path)
        if ok and type(t) == "string" then return t end
    end
    local ok, t = pcall(ReadFile, path)
    if ok and type(t) == "string" then return t end
    return nil
end

-- Three sources: marketplace items (aa/scripts/<slug>/ whose header says
-- @purpose fishing_rare -- HOW CUSTOMERS GET THEM: tools/pack_engine.py keeps
-- aa/scripts/fishing/rare_drops/ out of every customer build), the shipped dir
-- (aa/scripts/fishing/rare_drops/, present only on a dev checkout), and the
-- user's own (user_routes/ tagged @purpose fishing_rare). Built on demand -- the panel
-- opening, its Refresh button, a run starting -- NEVER on a timer: a periodic
-- directory listing crashed the client inside the loader (2026-10-06).
function R:Scripts(refresh)
    if self._scripts and not refresh then return self._scripts end
    local out = {}
    local dir = AA.ROOT .. self.cfg.SHIPPED_DIR
    local names
    if AA.ListSource then
        local ok, l = pcall(AA.ListSource, dir)
        if ok and type(l) == "table" then names = l end
    end
    if not names then
        local ok, l = pcall(ListFiles, dir .. "/*")
        names = (ok and type(l) == "table") and l or {}
    end
    for _, fn in ipairs(names) do
        if type(fn) == "string" and fn:match("%.lua$") then
            local path = dir .. "/" .. fn
            local parsed, err = L.ParseScript(readText(path) or "")
            out[#out + 1] = { key = "builtin:" .. fn, source = "builtin", path = path,
                              name = parsed and parsed.meta.name or fn, parsed = parsed, err = err }
        end
    end
    if AA.Routes and AA.Routes.List then
        local ok, list = pcall(AA.Routes.List, AA.Routes, "fishing_rare")
        if ok and type(list) == "table" then
            for _, r in ipairs(list) do
                -- Serves() also passes "general" routes; a rare-drop script must
                -- say so itself.
                if r.purpose == "fishing_rare" then
                    local parsed, err = L.ParseScript(readText(r.path) or "")
                    out[#out + 1] = { key = r.key, source = "user", path = r.path,
                                      name = parsed and parsed.meta.name or r.name,
                                      parsed = parsed, err = err }
                end
            end
        end
    end
    -- Marketplace items. AA.ScriptManager:Discover() lists them (and hides
    -- them from the runnable Scripts list -- Manager:IsData); the file is still
    -- DATA, read and parsed here, never executed. The manifest says nothing
    -- about purpose, so the file's own header decides.
    local SM = AA.ScriptManager
    if SM and SM.Discover then
        local ok, list = pcall(SM.Discover, SM)
        if ok and type(list) == "table" then
            for _, e in ipairs(list) do
                if type(e) == "table" and e.owner == "marketplace" and e.mpSlug and e.path then
                    local parsed, err = L.ParseScript(readText(e.path) or "")
                    if parsed and parsed.meta.purpose == "fishing_rare" then
                        out[#out + 1] = { key = "mp:" .. e.mpSlug, source = "marketplace", path = e.path,
                                          name = parsed.meta.name or e.name, parsed = parsed, err = err }
                    end
                end
            end
        end
    end
    local RANK = { builtin = 1, marketplace = 2, user = 3 }
    table.sort(out, function(a, b)
        if a.source ~= b.source then return (RANK[a.source] or 9) < (RANK[b.source] or 9) end
        return tostring(a.name):lower() < tostring(b.name):lower()
    end)
    self._scripts = out
    return out
end

-- SAVED-PICK MIGRATION. Strange Goop used to ship in the engine bundle
-- (key "builtin:strange_goop.lua"); it now reaches customers through the
-- marketplace. A saved pick of the old key whose file is gone moves to the
-- marketplace copy (same @itemid / @name), carrying the per-script recipient
-- and mail-after boxes with it, so the user's setup survives.
local LEGACY_PICK = { ["builtin:strange_goop.lua"] = { itemId = 187662, name = "strange goop" } }

function R:_migratePick()
    local k = rcfg("script", "")
    local want = (type(k) == "string") and LEGACY_PICK[k]
    if not want then return end
    local list = self:Scripts()
    for _, s in ipairs(list) do
        if s.key == k then return end   -- still here (a dev checkout): keep it
    end
    for _, s in ipairs(list) do
        if s.source == "marketplace" and s.parsed then
            local m = s.parsed.meta
            local hit = tostring(m.name or ""):lower() == want.name
            for _, id in ipairs(m.itemIds or {}) do if id == want.itemId then hit = true end end
            if hit then
                local oldK, newK = L.ConfigKey(k), L.ConfigKey(s.key)
                for _, f in ipairs({ "recipient", "mail_after" }) do
                    local v = AA.Config:Get("fishing.rare." .. f .. "." .. oldK, nil)
                    if v ~= nil and AA.Config:Get("fishing.rare." .. f .. "." .. newK, nil) == nil then
                        AA.Config:Set("fishing.rare." .. f .. "." .. newK, v)
                    end
                end
                AA.Config:Set("fishing.rare.script", s.key)
                AA.Log:Info(LOG, "Rare-drop fishing: saved pick '%s' is now the marketplace copy '%s'.", k, s.key)
                return
            end
        end
    end
end

function R:Script(key)
    if key == nil then self:_migratePick() end
    key = key or rcfg("script", "")
    if type(key) ~= "string" or key == "" then return nil end
    for _, s in ipairs(self:Scripts()) do
        if s.key == key then return s end
    end
    return nil
end

function R:SelectedKey()
    self:_migratePick()
    local k = rcfg("script", "")
    return (type(k) == "string") and k or ""
end

-- Recipient for a script: the user's per-script box, else the script's own
-- @recipient default.
function R:Recipient(key)
    key = key or self:SelectedKey()
    local v = AA.Config:Get("fishing.rare.recipient." .. L.ConfigKey(key), nil)
    if type(v) == "string" and v:gsub("%s", "") ~= "" then return (v:gsub("^%s+", ""):gsub("%s+$", "")) end
    local s = self:Script(key)
    local d = s and s.parsed and s.parsed.meta.recipient
    return (type(d) == "string") and d or ""
end

function R:SetRecipient(key, v)
    AA.Config:Set("fishing.rare.recipient." .. L.ConfigKey(key), tostring(v or ""))
end

-- "Mail after N" (owner, 2026-10-18): a trip starts once the bags hold this
-- many of the script's own items. Per script, typed by the user, default 1.
function R:MailAfter(key)
    key = key or self:SelectedKey()
    local n = tonumber(AA.Config:Get("fishing.rare.mail_after." .. L.ConfigKey(key), 1))
    if not n or n < 1 then return 1 end
    return math.floor(n)
end

function R:SetMailAfter(key, n)
    n = math.floor(tonumber(n) or 1)
    if n < 1 then n = 1 end
    AA.Config:Set("fishing.rare.mail_after." .. L.ConfigKey(key), n)
end

-- The count the mail-after-N trigger sees: items NEW since the last trip.
-- Whatever a trip could not mail (st.mailFloor, set in AFTERTRIP) is not
-- counted again, or one stack that will not attach would start a trip every
-- cast. The floor drops when the bags do.
function R:_mailCount(st)
    local n = self:_scriptItemCount(st)
    if not n then return nil end
    local floor = st.mailFloor or 0
    if n < floor then st.mailFloor = n floor = n end
    return n - floor
end

-- How many of the script's items (stack counts summed) are in the bags; nil
-- when a slot could not be read -- an unreadable count is not "none".
function R:_scriptItemCount(st)
    local set = L.Whitelist(nil, st.meta.itemIds)
    local nb = AA.UnwrapNum and AA.UnwrapNum(NUM_BAG_SLOTS) or 4
    nb = (type(nb) == "number") and nb or 4
    local total, clean = 0, true
    for bag = 0, nb do
        local n
        pcall(function() n = AA.UnwrapNum(C_Container.GetContainerNumSlots(bag)) end)
        if type(n) ~= "number" then clean = false n = 0 end
        for slot = 1, n do
            pcall(function()
                local info = C_Container.GetContainerItemInfo(bag, slot)
                if type(info) ~= "table" then return end
                local id = AA.UnwrapNum(info.itemID)
                if type(id) == "number" and set[id] then
                    total = total + (tonumber(AA.UnwrapNum(info.stackCount)) or 1)
                end
            end)
        end
    end
    if not clean and total == 0 then return nil end
    return total
end

-- The running (or selected, while the mode is on) script's @itemid set. Read by
-- AA.Selling:MailVeto -- these items are never sold or destroyed while the
-- mode is on. Not written into the user's Mail Items list.
function R:ScriptItemSet()
    if not self:Enabled() then return {} end
    local s = (self._st and self._st.script) or self:Script()
    local ids = s and s.parsed and s.parsed.meta.itemIds
    if self._idSetFor ~= ids then
        self._idSetFor = ids
        self._idSet = L.Whitelist(nil, ids)
    end
    return self._idSet or {}
end

-- Effective whitelist: the Mail Items list (when "Enable Mail Items" is on)
-- plus the script's @itemid.
function R:Whitelist()
    local user
    if AA.Config:Get("inventory.mail_items", false) == true and AA.Selling and AA.Selling.List then
        user = AA.Selling:List("mail")
    end
    local s = (self._st and self._st.script) or self:Script()
    return L.Whitelist(user, s and s.parsed and s.parsed.meta.itemIds)
end

-- Can the mode start? -> true, or false, reason, retryable.
function R:CheckStart()
    local s = self:Script()
    if not s then return false, "no rare-drop script selected" end
    if not s.parsed then return false, ("script '%s' could not be read (%s)"):format(tostring(s.name), tostring(s.err)) end
    local m = s.parsed.meta
    if #m.itemIds == 0 then return false, ("script '%s' has no @itemid"):format(m.name) end
    if #s.parsed.positions == 0 then return false, ("script '%s' has no positions"):format(m.name) end
    local here = currentMap()
    if not here then return false, "cannot read which map you are on", true end
    if m.map ~= 0 and m.map ~= here then
        return false, ("script '%s' is for map %d (%s); you are on map %d"):format(m.name, m.map, m.zone, here)
    end
    local myName, myRealm = myNameRealm()
    local okR, why = L.ValidRecipient(self:Recipient(s.key), myName, myRealm)
    if not okR then return false, why, (myName == nil or myRealm == nil) end
    return true
end

-- ---------------------------------------------------------------- lifecycle

function R:_stop(F, why)
    self._refusal = why
    AA.Log:Warn(LOG, "Rare-drop fishing stopped: %s.", tostring(why))
    pcall(function() AA.StopBot("fishing rare drops: " .. tostring(why)) end)
    pcall(function() F:Stop() end)
end

function R:Begin(F)
    local ok, why, retry = self:CheckStart()
    if not ok then
        if retry then
            self._waitSince = self._waitSince or now()
            if now() - self._waitSince < self.cfg.START_WAIT then return false end
        end
        self._waitSince = nil
        self:_stop(F, why)
        return false
    end
    self._waitSince = nil
    self._refusal = nil
    local s = self:Script()
    self._st = {
        script = s, meta = s.parsed.meta, pos = s.parsed.positions,
        state = "pick", idx = nil, first = true,
        bad = {}, busy = {}, facingMem = {}, seen = {},
        mailFailTrips = 0, mailOpenFails = 0, travelFails = 0,
        recipient = self:Recipient(s.key),
    }
    if AA.Destroying and AA.Destroying.Hold then AA.Destroying:Hold(HOLD) end
    AA.Log:Info(LOG, "Rare-drop fishing: '%s', %d position(s), mailing to %s.",
        s.parsed.meta.name, #s.parsed.positions, self._st.recipient)
    return true
end

-- Fishing:Stop calls this. Releases everything this mode holds.
function R:End()
    local st = self._st
    self._st = nil
    self._flying = false
    self._waitSince = nil
    if AA.Destroying and AA.Destroying.Release then AA.Destroying:Release(HOLD) end
    if AA.Mailer and AA.Mailer:Busy() then pcall(function() AA.Mailer:Abort("fishing stopped") end) end
    if st and st.interacting and AA.Interact then pcall(function() AA.Interact:Stop("fishing stopped") end) end
end

-- Does a flight in progress belong to this mode? (AA.Fishing:_ourFlight)
function R:OwnsFlight()
    local st = self._st
    return (self._flying or (st and st.interacting)) and true or false
end

function R:WantsToBeInWater()
    local st = self._st
    return st ~= nil and st.state == "fish" and st.arrivedAt ~= nil
end

-- ---------------------------------------------------------------- status

local LABEL = {
    pick = "Picking a spot", travel = "Travelling to spot %d/%d", fish = "Fishing spot %d/%d",
    leave = "Leaving the spot", to_mailbox = "Going to the mailbox", mail = "Mailing",
    to_vendor = "Going to the vendor", vendor = "Vendoring", destroy = "Destroying",
    aftertrip = "Checking the bags",
}

function R:StateLabel()
    local st = self._st
    if not st then return self._refusal and ("Refused: " .. self._refusal) or "idle" end
    local l = LABEL[st.state] or st.state
    if l:find("%%d") then return l:format(st.idx or 0, #st.pos) end
    return l
end

-- ---------------------------------------------------------------- travel

-- One leg to point p. -> "arrived" | "moving" | "failed". A leg is retried once
-- from where we are (a second MoveTo) before it reports "failed".
function R:_leg(st, name, p, arrive, allowFly)
    local px, py = playerPos()
    if not px then return "moving" end   -- a nil is a question: ask again next tick
    local d = dist2(px, py, p.x, p.y)
    local t = now()
    local leg = st.leg
    if not leg or leg.name ~= name then
        leg = { name = name, best = d, at = t, issuedAt = 0, issued = false, fails = 0 }
        st.leg = leg
    end
    local function done(result)
        st.leg = nil
        self._flying = false
        if AA.Navigation and AA.Navigation:IsNavigating() then pcall(function() AA.Navigation:Stop() end) end
        return result
    end
    if d <= arrive then return done("arrived") end

    local failedNow = false
    if leg.navFailed then leg.navFailed = nil; failedNow = true end
    if d < leg.best - 2 then
        leg.best, leg.at = d, t
    elseif t - leg.at > self.cfg.STALL then
        if d <= math.max(arrive, self.cfg.ACCEPT_ON_STALL) and not (AA.IsSwimming and AA.IsSwimming()) then
            return done("arrived")
        end
        failedNow = true
        leg.best, leg.at = d, t
    end
    if failedNow then
        leg.fails = leg.fails + 1
        leg.issued = false
        if leg.fails >= 2 then return done("failed") end
        AA.Log:Debug(LOG, "Rare-drop fishing: leg to %s failed (%.0fyd), retrying from here.", name, d)
    end

    local navOn = AA.Navigation and AA.Navigation:IsNavigating()
    if leg.issued and (navOn or (t - leg.issuedAt) < self.cfg.REISSUE) then return "moving" end
    leg.issued, leg.issuedAt = true, t
    local flyDist = tonumber(AA.Config:Get("fishing.swarm_fly_dist", 60)) or 60
    local fly = allowFly and AA.Config:Get("fishing.swarm_use_flight", true) and AA.Flight and d > flyDist
    self._flying = fly and true or false
    local opts = fly and { gather = true } or { groundOnly = true }
    opts.arriveWithin = (arrive <= self.cfg.ARRIVE) and self.cfg.ARRIVE_ASK or nil
    AA.Navigation:MoveTo(p.x, p.y, p.z, function(arrived)
        if arrived == false and st.leg == leg then leg.navFailed = true end
    end, nil, opts)
    return "moving"
end

-- ---------------------------------------------------------------- players

-- Players (others; the OM bucket excludes us) within `range` of p, by key.
local function playersNear(p, range)
    local out = {}
    local list = AA.ObjectManager and AA.ObjectManager.players
    if type(list) ~= "table" then return nil end   -- unreadable, not "nobody"
    for _, e in ipairs(list) do
        local ptr = (type(e) == "table") and (e.pointer or e.object) or e
        local ok, x, y, z = pcall(Host.ObjectPosition, ptr)
        if ok and type(x) == "number" then
            local dz = (type(z) == "number" and type(p.z) == "number") and (z - p.z) or 0
            local d = (dist2(x, y, p.x, p.y) ^ 2 + dz * dz) ^ 0.5
            if d <= range then
                local key
                pcall(function() key = Host.ObjectGUID(ptr) end)
                out[key and tostring(key) or tostring(ptr)] = d
            end
        end
    end
    return out
end

-- Has someone stood within player_yd of p for DWELL seconds? (the
-- _swarmNinjaNearby test, measured from the position instead of a pool)
function R:_dwell(st, p)
    local range = tonumber(rcfg("player_yd", 40)) or 40
    if range <= 0 then return false end
    local near = playersNear(p, range)
    if not near then return false end
    local t = now()
    for key in pairs(st.seen) do if not near[key] then st.seen[key] = nil end end
    for key in pairs(near) do
        if not st.seen[key] then st.seen[key] = t
        elseif t - st.seen[key] >= self.cfg.DWELL then return true end
    end
    return false
end

local function countKeys(t) local n = 0 for _ in pairs(t or {}) do n = n + 1 end return n end

-- ---------------------------------------------------------------- bags

-- Is there anything a trip could do about the bags? Whitelisted items to mail
-- (when mailing works) or destroy-listed items. Without this the destroy
-- trigger fires again the moment we are back, with nothing changed.
function R:_tripHelps(st)
    local wl = self:Whitelist()
    if not st.mailBroken and not st.mailOff and AA.Mailer and AA.Mailer:CountWhitelisted(wl) > 0 then
        return true
    end
    local D = AA.Destroying
    if not (D and D._listed) then return false end
    local nb = AA.UnwrapNum and AA.UnwrapNum(NUM_BAG_SLOTS) or 4
    nb = (type(nb) == "number") and nb or 4
    for bag = 0, nb do
        local n = 0
        pcall(function() n = AA.UnwrapNum(C_Container.GetContainerNumSlots(bag)) or 0 end)
        for slot = 1, n do
            local id
            pcall(function()
                local info = C_Container.GetContainerItemInfo(bag, slot)
                id = info and AA.UnwrapNum(info.itemID)
            end)
            if type(id) == "number" and D._listed(id) then return true end
        end
    end
    return false
end

-- ---------------------------------------------------------------- facing

-- Ground (0x111) and liquid (0x10000) z under x,y -- the two masks
-- aa/systems/nav_api.lua measured and uses live. nil = no hit / unreadable.
local function traceZ(x, y, topZ, botZ, flags)
    local ok, _, _, hz = pcall(Host.TraceLine, x, y, topZ, x, y, botZ, flags)
    if ok and type(hz) == "number" then return hz end
    return nil
end

function R:_probeBearings(st)
    local px, py, pz = playerPos()
    if not (px and pz) or type(Host.TraceLine) ~= "function" then return {} end
    local c = self.cfg
    return L.OrderBearings(c.BEARINGS, playerFacing(), function(b)
        local x, y = px + c.PROBE_DIST * math.cos(b), py + c.PROBE_DIST * math.sin(b)
        local lq = traceZ(x, y, pz + 50, pz - 100, 0x10000)
        if not lq then
            -- No liquid hit. Only an answer if the ground itself traced.
            if traceZ(x, y, pz + 50, pz - 100, 0x111) then return false end
            return nil
        end
        if math.abs(lq - pz) > c.LIQUID_Z_BAND then return false end
        local g = traceZ(x, y, pz + 50, pz - 100, 0x111)
        if g and lq < g - c.LIQUID_SLACK then return false end
        return true
    end)
end

-- The bearing to face at the current position, or nil when none is left.
function R:_goal(st)
    if st.goal then return st.goal end
    local p = st.pos[st.idx]
    if st.bearingI == nil then
        if p.facing then st.goal = p.facing return st.goal end
        if st.facingMem[st.idx] then st.goal = st.facingMem[st.idx] return st.goal end
        st.bearings = self:_probeBearings(st)
        st.bearingI = 1
    end
    st.goal = st.bearings and st.bearings[st.bearingI] or nil
    return st.goal
end

-- Turn toward the goal; true once the body faces it (or the turn timed out).
-- Until this answers true, R:Tick answers false and Fishing:update never
-- reaches its cast -- this is the gate between "arrived" and "fishing".
function R:_face(F, st, goal)
    if st.faced then return true end
    local c = self.cfg
    local t = now()
    if not st.faceStart then
        st.faceStart = t
        st.finishAt = nil
        -- Stop once, at the start of the turn: a nav leg still winding down
        -- would otherwise own the facing.
        pcall(function() F:_ensureStationary() end)
    end
    local cur = playerFacing()
    local d = cur and math.abs(L.AngleDelta(goal, cur)) or nil
    local function done()
        st.faced = true
        AA.Log:Debug(LOG, "Rare-drop fishing: facing %.2f at spot %d, fishing.", goal, st.idx or 0)
        return true
    end
    if d and d <= c.FACE_EXACT then return done() end
    if d and st.finishAt and d <= c.FACE_EPS and t - st.finishAt >= c.FACE_SETTLE then return done() end
    if t - st.faceStart > c.FACE_TIMEOUT then
        AA.Log:Warn(LOG, "Rare-drop fishing: could not turn to %.2f at spot %d (body reads %s), casting on the facing we have.",
            goal, st.idx or 0, cur and ("%.2f"):format(cur) or "unreadable")
        st.faced = true
        return true
    end
    if d and d > c.FACE_FINISH then
        -- The big turn: a rate-limited sweep, not a snap.
        local S = AA.Steering
        local okS, handled = false, false
        if S and S.FaceAngle then okS, handled = pcall(S.FaceAngle, S, goal, c.PROBE_DIST) end
        if okS and handled then return false end
    end
    -- Inside FACE_FINISH, or no smooth turn to hand (facing unreadable,
    -- no Steering): set the goal exactly.
    st.finishAt = st.finishAt or t
    pcall(function() F:_turnInPlace(goal) end)
    return false
end

-- fishing.lua's UI_ERROR_MESSAGE watcher calls this on "not fishable": turn to
-- the next water bearing; when none is left the position is bad for the session.
function R:OnUnfishable()
    local st = self._st
    if not (st and st.state == "fish" and st.idx) then return end
    st.facingMem[st.idx] = nil
    st.unfish = (st.unfish or 0) + 1
    if st.unfish > self.cfg.UNFISHABLE_MAX then
        AA.Log:Warn(LOG, "Rare-drop fishing: spot %d answered 'not fishable' %d times, so it is marked bad for this session. Moving on.",
            st.idx, st.unfish)
        st.bad[st.idx] = true
        st.goal, st.faced, st.faceStart = nil, false, nil
        st.state = "leave"
        st.trip = false
        return
    end
    if st.bearingI == nil then
        st.bearings = self:_probeBearings(st)
        st.bearingI = 1
        -- The listed facing (or a remembered one) just failed; skip a bearing
        -- that is effectively the same direction.
        local g = st.goal
        if g and st.bearings[1] and math.abs(L.AngleDelta(st.bearings[1], g)) < 0.2 then st.bearingI = 2 end
    else
        st.bearingI = st.bearingI + 1
    end
    st.goal, st.faced, st.faceStart = nil, false, nil
    if not (st.bearings and st.bearings[st.bearingI]) then
        AA.Log:Warn(LOG, "Rare-drop fishing: no fishable bearing left at spot %d, marking it bad for this session.", st.idx)
        st.bad[st.idx] = true
        st.state = "leave"
        st.trip = false
    end
end

-- ---------------------------------------------------------------- combat / death

-- fishing.lua's stand-and-fight branch calls this. The trip state is kept; the
-- leg in flight is re-issued from wherever the fight ends.
function R:OnCombat()
    local st = self._st
    if not st then return end
    if st.leg then st.leg.issued = false end
    self._flying = false
    -- The fight turned us: face the water again before the next cast.
    st.faced, st.faceStart = false, nil
    if AA.Mailer and AA.Mailer:Busy() then pcall(function() AA.Mailer:Abort("combat") end) end
    if st.state == "mail" then
        st.state, st.mailing, st.mailResult = "to_mailbox", nil, nil
    end
    if st.interacting then
        pcall(function() AA.Interact:Stop("combat") end)
        st.interacting = false
    end
end

-- ---------------------------------------------------------------- states

local S = {}

function S.pick(self, F, st)
    local n = #st.pos
    local idx
    if st.first then
        -- The first pick of a run is the position nearest the player: the user
        -- is usually standing at one already.
        st.first = false
        local px, py = playerPos()
        if not px then return false end
        local bestD
        for i, p in ipairs(st.pos) do
            local d = dist2(px, py, p.x, p.y)
            if not bestD or d < bestD then idx, bestD = i, d end
        end
    elseif st.afterTrip and st.spot and (n == 1 or rcfg("rotate_after_trip", true) ~= true)
        and not st.bad[st.spot.idx] then
        idx = st.spot.idx
    else
        idx = L.Pick(n, st.idx, st.bad, function(i) return st.busy[i] end)
    end
    st.afterTrip = false
    if not idx then return self:_stop(F, "every position is marked bad") end
    st.idx = idx
    st.anchor = nil
    st.arrivedAt, st.goal, st.bearingI, st.bearings = nil, nil, nil, nil
    st.faced, st.faceStart, st.seen = false, nil, {}
    st.unfish = 0
    st.state = "travel"
    return false
end

function S.travel(self, F, st)
    local p = st.pos[st.idx]
    local r = self:_leg(st, "spot " .. st.idx, p, self.cfg.ARRIVE, true)
    if r == "arrived" then
        st.travelFails = 0
        -- Where we actually stopped is the spot from here on: a leg accepted
        -- on a stall a couple of yards short must not read as "not there yet"
        -- in FISH and walk again forever.
        local px, py = playerPos()
        st.anchor = px and { x = px, y = py } or { x = p.x, y = p.y }
        st.state = "fish"
        return false
    end
    if r == "failed" then
        st.travelFails = st.travelFails + 1
        if st.travelFails >= 2 then
            return self:_stop(F, ("could not reach fishing spot %d"):format(st.idx))
        end
        AA.Log:Warn(LOG, "Rare-drop fishing: could not reach spot %d, trying the next one.", st.idx)
        st.busy[st.idx] = (st.busy[st.idx] or 0) + 10
        st.state = "pick"
    end
    return false
end

function S.fish(self, F, st)
    local p = st.pos[st.idx]
    local channeling = F:_isChannelingFishing()
    -- A fished-up chest owns the character for its short detour (fishing.lua
    -- _chestDrive); we walk back to the position once it lets go.
    if F._chestObj then return true end
    local px, py = playerPos()
    if not px then return channeling end
    local a = st.anchor or p
    if dist2(px, py, a.x, a.y) > self.cfg.ARRIVE + 1.0 and not channeling and not F._castInFlight then
        st.state = "travel"
        st.arrivedAt = nil
        -- Walked off the spot (a chest detour, a shove): face again on return.
        st.faced, st.faceStart = false, nil
        return false
    end
    local t = now()
    if not st.arrivedAt then
        st.arrivedAt = t
        st.fishSince = t
        -- Someone already here when we arrive: skip it (unless every spot is
        -- taken, which Pick answered by handing back the least busy one).
        local range = tonumber(rcfg("player_yd", 40)) or 40
        if range > 0 and not st.forceStay then
            local near = playersNear(p, range)
            local c = near and countKeys(near) or 0
            if c > 0 then
                st.busy[st.idx] = c
                local allBusy = true
                for i = 1, #st.pos do
                    if not st.bad[i] and not st.busy[i] then allBusy = false break end
                end
                if not allBusy then
                    AA.Log:Info(LOG, "Rare-drop fishing: %d player(s) at spot %d, trying the next.", c, st.idx)
                    st.state = "pick"
                    return false
                end
                st.forceStay = true
            end
        end
        -- This spot is ours: start the next round of busy-counting afresh.
        st.busy = {}
        st.forceStay = false
        AA.Log:Info(LOG, "Rare-drop fishing: at spot %d/%d.", st.idx, #st.pos)
    end

    -- Dwell is tracked every tick, cast or not, so 8 s means 8 s.
    local dwelled = self:_dwell(st, p)

    if channeling then
        -- The cast went out on this bearing: it is a facing that works.
        if st.goal then st.facingMem[st.idx] = st.goal end
        return true
    end
    if F._castInFlight then return true end

    -- BETWEEN CASTS: triggers first, then facing.
    local mins = tonumber(rcfg("rotate_minutes", 0)) or 0
    local trig = L.Trigger({
        free = freeSlots(F),
        bagsThreshold = tonumber(AA.Config:Get("fishing.bags_full_threshold", 0)) or 0,
        destroyOn = AA.Config:Get("inventory.auto_destroy", false) == true and self:_tripHelps(st),
        destroyFree = tonumber(AA.Config:Get("inventory.destroy_free_slots", 2)) or 2,
        -- Mail-after-N only while mailing works: with it off the items stay in
        -- the bags and the trigger would loop.
        mailCount = (not st.mailBroken and not st.mailOff) and self:_mailCount(st) or nil,
        mailAfter = self:MailAfter(st.script.key),
        rotateDue = mins > 0 and #st.pos > 1 and (t - (st.fishSince or t)) >= mins * 60,
        playerDwell = dwelled and #st.pos > 1,
    })
    if trig then
        AA.Log:Info(LOG, "Rare-drop fishing: %s, leaving spot %d.", ({
            bags = "bags full", destroy = "destroy threshold reached",
            mail = "enough items to mail",
            timer = "rotate timer", player = "a player is fishing here" })[trig], st.idx)
        st.trip = (trig == "bags" or trig == "destroy" or trig == "mail")
        if trig == "player" then st.busy[st.idx] = 1 end
        st.state = "leave"
        return false
    end

    local goal = self:_goal(st)
    if not goal then
        AA.Log:Warn(LOG, "Rare-drop fishing: no water found around spot %d, marking it bad for this session.", st.idx)
        st.bad[st.idx] = true
        st.trip = false
        st.state = "leave"
        return false
    end
    return self:_face(F, st, goal)
end

function S.leave(self, F, st)
    local t = now()
    if F:_isChannelingFishing() or F._castInFlight then
        if not st.leaveAt or t - st.leaveAt > 1.5 then
            if not st.leaveAt then st.leaveFirst = t end
            st.leaveAt = t
            pcall(function() F._stopCast("rare-drop fishing is moving on") end)
        end
        F._castInFlight = false
        -- Re-stopped every 1.5 s until the channel ends. Never travel with a
        -- bobber out, however long that takes (a channel ends on its own).
        if t - (st.leaveFirst or t) > self.cfg.LEAVE_WAIT and not st.leaveWarned then
            st.leaveWarned = true
            AA.Log:Warn(LOG, "Rare-drop fishing: the cast did not stop, waiting for it to end.")
        end
        return false
    end
    st.leaveWarned = nil
    st.leaveAt, st.leaveFirst = nil, nil
    F._bobber = nil
    local p = st.pos[st.idx]
    local px, py, pz = playerPos()
    st.spot = { idx = st.idx, x = px or p.x, y = py or p.y, z = pz or p.z, facing = st.goal }
    if st.trip then
        st.state = "to_vendor"
        st.extraPass = false
    else
        st.state = "pick"
    end
    st.arrivedAt = nil
    return false
end

-- Ask AA.Interact to open `kind` ("mailbox" / "vendor"). On the answer,
-- st.svcResult = { ok, why }.
function R:_interact(st, kind)
    if st.interacting then return end
    st.interacting = true
    st.svcResult = nil
    local fn = (kind == "mailbox") and AA.Interact.Mailbox or AA.Interact.Vendor
    local okC = pcall(fn, AA.Interact, function(ok, why)
        st.interacting = false
        st.svcResult = { ok = ok and true or false, why = why }
    end)
    if not okC then st.interacting = false; st.svcResult = { ok = false, why = "interact error" } end
end

function S.to_mailbox(self, F, st)
    local wl = self:Whitelist()
    if st.mailBroken or st.mailOff or not AA.Mailer or AA.Mailer:CountWhitelisted(wl) == 0 then
        st.state = "aftertrip"
        return false
    end
    -- A mail frame the user opened by hand is not ours to touch.
    if frameShown("MailFrame") and not st.interacting and not st.svcResult then
        st.userMailSince = st.userMailSince or now()
        if now() - st.userMailSince > self.cfg.USER_MAIL_WAIT then
            AA.Log:Warn(LOG, "Rare-drop fishing: a mailbox is open by hand, skipping mail this trip.")
            st.userMailSince = nil
            st.state = "aftertrip"
        end
        return false
    end
    st.userMailSince = nil

    local mode = st.mailNearest and "nearest" or L.ResolveMode(rcfg("mailbox_mode", nil), st.meta.mailbox ~= nil)
    if mode == "script" and not st.atMailbox then
        local r = self:_leg(st, "the mailbox", st.meta.mailbox, self.cfg.SERVICE_ARRIVE, true)
        if r == "arrived" then st.atMailbox = true
        elseif r == "failed" then
            AA.Log:Warn(LOG, "Rare-drop fishing: could not reach the script's mailbox, trying the nearest one.")
            st.mailNearest = true
        end
        return false
    end
    if st.svcResult then
        local res = st.svcResult
        st.svcResult = nil
        if res.ok then
            st.mailOpenFails = 0
            st.state = "mail"
            return false
        end
        st.mailOpenFails = st.mailOpenFails + 1
        st.atMailbox = false
        if st.mailOpenFails >= 2 then
            AA.Log:Warn(LOG, "Rare-drop fishing: the mailbox did not open (%s). Mailing is off for this session; whitelisted items stay in the bags.",
                tostring(res.why))
            st.mailBroken = true
            st.state = "aftertrip"
        end
        return false
    end
    self:_interact(st, "mailbox")
    return false
end

function S.mail(self, F, st)
    if not st.mailing then
        st.mailing = true
        st.mailResult = nil
        local okB, why = AA.Mailer:Begin({
            recipient = st.recipient, subject = st.meta.name, whitelist = self:Whitelist(),
            onDone = function(ok, why2, sent) st.mailResult = { ok = ok, why = why2, sent = sent } end,
        })
        if not okB then st.mailResult = { ok = false, why = why, sent = 0 } end
        return false
    end
    local res = st.mailResult
    if not res then return false end
    st.mailing, st.mailResult = nil, nil
    if res.ok then
        st.mailFailTrips = 0
        st.state = "aftertrip"
        return false
    end
    st.mailFailTrips = st.mailFailTrips + 1
    AA.Log:Warn(LOG, "Rare-drop fishing: mail to %s failed (%s). Items kept; mailing is off until the recipient is changed.",
        st.recipient, tostring(res.why))
    if st.mailFailTrips >= 2 then
        return self:_stop(F, "two mail trips in a row failed: " .. tostring(res.why))
    end
    st.mailOff = st.recipient
    st.state = "aftertrip"
    return false
end

function S.to_vendor(self, F, st)
    if AA.Config:Get("inventory.auto_sell", (AA.Selling and AA.Selling.AutoSellDefault and AA.Selling.AutoSellDefault() or false)) ~= true then
        st.state = "destroy"
        return false
    end
    local mode = st.vendorNearest and "nearest" or L.ResolveMode(rcfg("vendor_mode", nil), st.meta.vendor ~= nil)
    if mode == "script" and not st.atVendor then
        local r = self:_leg(st, "the vendor", st.meta.vendor, self.cfg.SERVICE_ARRIVE, true)
        if r == "arrived" then st.atVendor = true
        elseif r == "failed" then
            AA.Log:Warn(LOG, "Rare-drop fishing: could not reach the script's vendor, trying the nearest one.")
            st.vendorNearest = true
        end
        return false
    end
    if st.svcResult then
        local res = st.svcResult
        st.svcResult = nil
        if res.ok then
            st.vendorFails = 0
            st.vendorAt = now()
            st.state = "vendor"
            return false
        end
        st.vendorFails = (st.vendorFails or 0) + 1
        st.atVendor = false
        if st.vendorFails >= 2 then
            AA.Log:Warn(LOG, "Rare-drop fishing: the vendor did not open (%s), skipping the vendor this trip.", tostring(res.why))
            st.vendorFails = 0
            st.state = "destroy"
        end
        return false
    end
    self:_interact(st, "vendor")
    return false
end

function S.vendor(self, F, st)
    local MV = AA.MerchantVisit
    if MV and MV.Active and MV:Active() and now() - (st.vendorAt or now()) < self.cfg.VENDOR_MAX then
        return false
    end
    st.state = "destroy"
    return false
end

function S.destroy(self, F, st)
    local D = AA.Destroying
    local t = now()
    if not st.destroyAt then
        st.destroyAt = t
        if D and D.Release then D:Release(HOLD) end
    end
    local free = freeSlots(F)
    local th = tonumber(AA.Config:Get("inventory.destroy_free_slots", 2)) or 2
    local criteria = AA.Config:Get("inventory.auto_destroy", false) == true and free and free <= th
    local working = D and D.HasWork and D:HasWork()
    local within = (t - st.destroyAt) < self.cfg.DESTROY_MAX
    if within and (working or (criteria and (t - st.destroyAt) < self.cfg.DESTROY_GRACE)) then
        return false
    end
    st.destroyAt = nil
    if D and D.Hold then D:Hold(HOLD) end
    st.state = "to_mailbox"
    return false
end

function S.aftertrip(self, F, st)
    st.atMailbox, st.atVendor, st.mailNearest, st.vendorNearest = false, false, false, false
    local free = freeSlots(F)
    local th = tonumber(AA.Config:Get("fishing.bags_full_threshold", 0)) or 0
    if free and free <= th then
        local wl = self:Whitelist()
        local left = AA.Mailer and AA.Mailer:CountWhitelisted(wl) or 0
        local mailOk = not st.mailBroken and not st.mailOff
        if left > 0 and mailOk and not st.extraPass then
            st.extraPass = true
            st.state = "to_mailbox"
            return false
        end
        if left > 0 and not mailOk then
            return self:_stop(F, "cannot mail, bags full")
        end
        return self:_stop(F, "bags full of unlisted items")
    end
    st.extraPass = false
    st.mailFloor = self:_scriptItemCount(st) or 0
    if st.mailFloor > 0 then
        AA.Log:Info(LOG, "Rare-drop fishing: %d of the script's item(s) are still in the bags after the trip.", st.mailFloor)
    end
    st.afterTrip = true
    st.trip = false
    st.state = "pick"
    return false
end

-- ---------------------------------------------------------------- tick

-- Called from Fishing:update after the combat and death checks. -> true when
-- the normal cast loop may run this tick.
function R:Tick(F, elapsed)
    if not self._st then
        if not self:Begin(F) then return false end
    end
    local st = self._st
    -- The recipient box changed: mailing comes back on for the new name.
    local rcp = self:Recipient(st.script.key)
    if rcp ~= st.recipient then
        local myName, myRealm = myNameRealm()
        local okR, why = L.ValidRecipient(rcp, myName, myRealm)
        if not okR then return self:_stop(F, why) end
        st.recipient = rcp
        st.mailOff = nil
        st.mailFailTrips = 0
        AA.Log:Info(LOG, "Rare-drop fishing: recipient is now %s.", rcp)
    end
    for _ = 1, 4 do
        local before = st.state
        local fn = S[before]
        if not fn then return self:_stop(F, "bad state " .. tostring(before)) end
        local ready = fn(self, F, st)
        if not self._st then return false end
        if ready then return true end
        if st.state == before then return false end
    end
    return false
end

function R:OnDeath(F)
    if not self._st then return end
    self:_stop(F, "the character died")
end

-- === DECISIONS NOT IN THE DESIGN (2026-10-18) =============================
--
--  1. Recipient config key: Config:Get splits on ".", so the per-script key is
--     fishing.rare.recipient.<script key with non-alphanumerics as "_">.
--  2. "Enable Mail Items" OFF means the user's Mail Items list is not MAILED;
--     the script's own @itemid always is (that is the script's purpose). The
--     sell/destroy VETO applies to the Mail Items list whether or not the
--     toggle is on, because keeping is the safe direction.
--  3. The destroy trigger only fires when a trip could help -- whitelisted
--     items to mail, or destroy-listed items in the bags. Otherwise the bags
--     sit at the threshold after a trip and the trigger loops.
--  4. Destroying is held for the whole run (not just while a trip is pending):
--     it would otherwise drain in place at the threshold before the trigger is
--     even checked. It is released only in DESTROY. Owner, 2026-10-18 (open
--     question 1): use Auto Destroy's own threshold as configured, and keep
--     the order mail -> vendor/destroy -> return (REVISED the same day: vendor/destroy, then mail -- see 12).
-- 11. Mail after N (owner, 2026-10-18, open question 2): a per-script typed
--     number, default 1 (fishing.rare.mail_after.<key>). Items a trip could
--     not mail are a floor that is not counted again (R:_mailCount).
--  5. The first pick is the position nearest the player, not position 1.
--  6. Travel uses AA.Navigation:MoveTo for every leg (it has a callback;
--     Travel:GoToPoint does not). The map check is done once, at start.
--     "Nearest" mailbox/vendor is AA.Interact:Mailbox()/Vendor(), which finds
--     and walks to the nearest itself.
-- 12. Trip order is vendor -> destroy -> mail (owner, 2026-10-18). An extra
--     mail pass after a trip (bags still at the threshold) goes straight to
--     the mailbox again, without a second vendor visit.
-- 13. "Not fishable" is answered UNFISHABLE_MAX times per visit (each a new
--     bearing) before the spot is skipped for the session.
--  7. A failed leg to the script's mailbox/vendor falls back to the nearest;
--     if THAT fails, the mailbox rules (mailing off) or skip-the-vendor apply,
--     rather than stopping the bot.
--  8. Death stops the bot (AA.StopBot), with the reason shown in the panel.
--  9. A water bearing counts when a liquid surface is traced 13yd out, not
--     under the ground and within 6yd of our feet -- NOT a depth test (see
--     R.cfg.LIQUID_SLACK: the Dimensional Falls water is 0.1yd deep). An
--     unreadable trace never counts as water.
-- 10. A start whose map or own name cannot be read is retried for 10 s before
--     it is refused.

return R
