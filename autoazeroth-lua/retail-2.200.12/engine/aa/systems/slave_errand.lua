-- aa/systems/slave_errand.lua
-- AA.SlaveErrand -- a slave leaves its master to do a chore, then goes back.
--
-- Owner, 2026-11-05: "bigger stabbers has 0 free inv slots, it should be going to
-- sell right now ... slaves should still be able to vendor, repair, heal, rest".
-- Slave mode is its own script, so the quest engine (the only thing that knows how
-- to run a vendor trip) is not ticking on a slave and a full bag stayed full for
-- ever. The engine's trip is welded to its own tick state, so this does not call it:
-- it takes the two primitives the engine itself uses -- AA.Interact:Run("vendor")
-- for a vendor in sight, AA.Travel:GoTo("vendor") for the nearest one we have met --
-- and lets the merchant visit that opens (aa/systems/merchant_visit.lua, which sells
-- by the owner's settings on every client) do the selling.
--
-- TWO errands, one shape (E.Kinds): vendor (bags full -> sell) and repair
-- (durability low -> repair vendor). Rest needs no errand: AA.Rest (aa/systems/
-- rest.lua) has its own 4 Hz ticker and rests any character, slave or not.
-- Spec: docs/superpowers/specs/2026-11-05-slave-party-questing-design.md.
--
-- Rules:
--  * only out of combat, and not while the party is fighting;
--  * vendor only with Auto Sell ON (inventory.auto_sell) -- with it off nothing would
--    be sold; repair only with Vendoring > Repair ON (inventory.vendor_repair);
--  * a nil reading (bags, durability, a setting) never starts a trip;
--  * bounded: MAX_SECS, and two errands of a kind in a row that gained nothing (no
--    space freed / no durability repaired, or no trip could start) back that kind off
--    for NOGAIN_BACKOFF (a bag of things the keep rules protect cannot be sold);
--  * while it runs it OWNS movement: the Slave script does not follow.
local Host, AA = ...

local E = { name = "SlaveErrand" }
E.cfg = {
    FREE_AT        = 1,     -- go when this many slots or fewer are free
    DONE_GAIN      = 2,     -- the errand worked once this many more slots are free
    COOLDOWN_SECS  = 60,    -- between two errands
    MAX_SECS       = 240,   -- one errand, start to finish
    GRACE_SECS     = 4,     -- a trip is given this long to show it is moving
    QUIET_SECS     = 8,     -- nothing moving for this long after that = the trip is over
    NOGAIN_STRIKES = 2,
    NOGAIN_BACKOFF = 600,
    REPAIR_AT      = 35,    -- go to be repaired at this durability percent or under
    REPAIR_GAIN    = 5,     -- the repair worked once durability is this many points higher
}

-- === NATIVES (swapped by the test) =========================================
function E._now() return (GetTime and GetTime()) or 0 end
function E._free()
    local L = AA.Looting
    if not (L and L.FreeBagSlots) then return nil end
    local ok, n = pcall(function() return L:FreeBagSlots() end)
    if ok and type(n) == "number" and n < 99 then return n end   -- 99 = unreadable
end
function E._autoSell()
    local ok, v = pcall(function() return AA.Config:Get("inventory.auto_sell", (AA.Selling and AA.Selling.AutoSellDefault and AA.Selling.AutoSellDefault() or false)) end)
    return ok and v == true
end
-- true when something is still driving the errand (a walk or an interaction).
function E._busy()
    local busy = false
    pcall(function() if AA.Travel and AA.Travel.Busy and AA.Travel:Busy() then busy = true end end)
    pcall(function() if AA.Interact and AA.Interact._busy then busy = true end end)
    pcall(function()
        local N = AA.Navigation
        if N and N.IsNavigating and N:IsNavigating() then busy = true end
    end)
    return busy
end
-- Start the trip: a vendor in sight, else the nearest one we have met -- the same
-- two steps QuestEngine's vendor trip takes. true when something started.
local function startTrip(preset)
    local started = false
    pcall(function()
        if not AA.Interact then return end
        started = AA.Interact:Run(preset, function(ok)
            if ok then return end
            pcall(function()
                if AA.Travel and AA.Travel.GoTo then started = (AA.Travel:GoTo(preset) and true) or started end
            end)
        end) ~= false
    end)
    if not started then
        pcall(function() if AA.Travel and AA.Travel.Busy and AA.Travel:Busy() then started = true end end)
    end
    return started
end
function E._start() return startTrip("vendor") end
function E._startRepair() return startTrip("repair") end

-- Worst worn-slot durability as a percent 0..100, or nil when it cannot be read
-- (a nil is a question, never a "fine" or a "broken"). The rule is the quest engine's
-- own and lives in AA.VendorCfg.Durability (one rule, owner 2026-10-20: the LOWEST
-- slot); this only gathers the reads, every one in a pcall (a Secret value throws on
-- arithmetic). Without VendorCfg: nil, no trip.
function E._durabilityPct()
    local VC, f = AA.VendorCfg, GetInventoryItemDurability
    if not (VC and VC.Durability) or type(f) ~= "function" then return nil end
    local reads = {}
    for slot = 0, 18 do
        local ok, cur, max = pcall(f, slot)
        if ok and cur ~= nil then
            local okp, c, m = pcall(function()
                return AA.UnwrapNum and AA.UnwrapNum(cur) or tonumber(cur),
                       AA.UnwrapNum and AA.UnwrapNum(max) or tonumber(max)
            end)
            if okp then reads[#reads + 1] = { c, m } end
        end
    end
    local okd, low = pcall(VC.Durability, reads)
    if okd and type(low) == "number" then return low * 100 end
end
-- The owner's repair switch: Settings > Inventory > Vendoring (inventory.vendor_repair,
-- via AA.VendorCfg:Get("repair"), default ON) -- what the quest engine's repair trip
-- reads. nil when unreadable.
function E._autoRepair()
    local ok, v = pcall(function() return AA.VendorCfg and AA.VendorCfg:Get("repair") end)
    if ok and type(v) == "boolean" then return v end
end
-- Repair at this percent or under: the owner's inventory.vendor_repair_pct, else REPAIR_AT.
function E._repairAt()
    local ok, v = pcall(function() return AA.VendorCfg and AA.VendorCfg:Get("repair_pct") end)
    if ok and type(v) == "number" and v >= 1 and v <= 99 then return v end
    return E.cfg.REPAIR_AT
end
function E._stop()
    pcall(function() if AA.Interact and AA.Interact.Stop then AA.Interact:Stop("slave errand over") end end)
    pcall(function() if AA.Travel and AA.Travel.Stop then AA.Travel:Stop() end end)
end

-- === PURE ==================================================================
-- c = { free, autoSell, inCombat, partyCombat, active, now, lastEnd, backoffUntil }
-- Unreadable is "no": a nil here never starts a trip.
function E.VendorDue(c)
    if type(c) ~= "table" or c.active then return false end
    if c.autoSell ~= true then return false end
    if type(c.free) ~= "number" or c.free > E.cfg.FREE_AT then return false end
    if c.inCombat ~= false or c.partyCombat == true then return false end
    local now = c.now or 0
    if c.backoffUntil and now < c.backoffUntil then return false end
    if c.lastEnd and now - c.lastEnd < E.cfg.COOLDOWN_SECS then return false end
    return true
end

-- c = { durabilityPct, autoRepair, inCombat, partyCombat, active, now, lastEnd,
--       backoffUntil, repairAt }. Unreadable (nil) never starts a trip.
function E.RepairDue(c)
    if type(c) ~= "table" or c.active then return false end
    if c.autoRepair ~= true then return false end
    if type(c.durabilityPct) ~= "number" then return false end
    -- The engine's own test (AA.VendorCfg.RepairDue, `<=`); no VendorCfg = no trip.
    local VC = AA.VendorCfg
    if not (VC and VC.RepairDue) then return false end
    local okR, due = pcall(VC.RepairDue, c.durabilityPct / 100, false, c.repairAt or E.cfg.REPAIR_AT)
    if not (okR and due == true) then return false end
    if c.inCombat ~= false or c.partyCombat == true then return false end
    local now = c.now or 0
    if c.backoffUntil and now < c.backoffUntil then return false end
    if c.lastEnd and now - c.lastEnd < E.cfg.COOLDOWN_SECS then return false end
    return true
end

-- s = the running errand { at, startFree, quietAt, doneGain }; busy = something is
-- driving it. `free` is the kind's own progress reading (free slots for a vendor
-- errand, durability percent for a repair errand); startFree is the same at the start.
-- Returns nil (carry on) or "done" | "timeout" | "combat" | "over".
function E.Verdict(s, now, free, inCombat, busy)
    if inCombat == true then return "combat" end
    if type(free) == "number" and type(s.startFree) == "number"
        and free >= s.startFree + (s.doneGain or E.cfg.DONE_GAIN) then return "done" end
    if now - s.at >= E.cfg.MAX_SECS then return "timeout" end
    if busy then s.quietAt = nil return nil end
    if now - s.at < E.cfg.GRACE_SECS then return nil end
    s.quietAt = s.quietAt or now
    if now - s.quietAt >= E.cfg.QUIET_SECS then return "over" end
    return nil
end

-- === THE ERRAND ============================================================
function E:Reset()
    self._s, self._lastEnd = nil, nil
    self._backoffUntil, self._strikes = nil, 0
    self._rBackoffUntil, self._rStrikes = nil, 0
end
function E:Active() return self._s ~= nil end

local function log(level, fmt, ...)
    if AA.Log and AA.Log[level] then pcall(AA.Log[level], AA.Log, "SlaveErrand", fmt, ...) end
end

-- One table of kinds. Each: due(c), start(), progress(read) -> the number its success
-- is judged by (nil when unreadable), and the fields its strikes / back-off live in
-- (a repair that fixes nothing must not stop the slave vendoring). The cooldown
-- (_lastEnd) and the single active errand (_s) are shared.
E.Kinds = {
    vendor = {
        name = "vendor", strikes = "_strikes", backoff = "_backoffUntil",
        due = function(c) return E.VendorDue(c) end,
        start = function() return E._start() end,
        progress = function(read) return read.free end,
        say = function(p) return ("bags are full (%s free): going to sell."):format(tostring(p)) end,
        unit = "slot(s) freed",
        warn = "two vendor errands freed no space; not trying again for %d minutes "
            .. "(is everything left in the bags protected from selling?).",
    },
    repair = {
        name = "repair", strikeOnFail = true, strikes = "_rStrikes", backoff = "_rBackoffUntil",
        doneGain = function() return E.cfg.REPAIR_GAIN end,
        due = function(c) return E.RepairDue(c) end,
        start = function() return E._startRepair() end,
        progress = function(read) return read.pct end,
        say = function(p) return ("gear is at %s percent: going to repair."):format(type(p) == "number" and ("%.0f"):format(p) or "?") end,
        unit = "point(s) of durability repaired",
        warn = "two repair errands repaired nothing; not trying again for %d minutes.",
    },
}
E.KIND_ORDER = { "vendor", "repair" }

-- ctx = { inCombat = true/false/nil, partyCombat = true/false,
--         durabilityPct = number|nil, autoRepair = bool|nil }   (the last two optional:
--         the module reads them itself when the caller does not)
-- Returns "errand" while this tick belongs to the errand, else nil.
function E:Tick(ctx)
    ctx = ctx or {}
    local now = E._now()
    local s = self._s
    if s then
        local read = {}
        if s.kind == "repair" then read.pct = ctx.durabilityPct or E._durabilityPct()
        else read.free = E._free() end
        local p = E.Kinds[s.kind].progress(read)
        local v = E.Verdict(s, now, p, ctx.inCombat, E._busy())
        if v == nil then return "errand" end
        self:_finish(v, p, now)
        return nil
    end
    local free = E._free()
    local dp = ctx.durabilityPct
    if dp == nil then dp = E._durabilityPct() end
    local ar = ctx.autoRepair
    if ar == nil then ar = E._autoRepair() end
    local read = { free = free, pct = dp }
    for _, name in ipairs(E.KIND_ORDER) do
        local K = E.Kinds[name]
        local c = { free = free, autoSell = (name == "vendor") and E._autoSell() or nil,
                    durabilityPct = dp, autoRepair = ar, repairAt = E._repairAt(),
                    inCombat = ctx.inCombat, partyCombat = ctx.partyCombat, active = false,
                    now = now, lastEnd = self._lastEnd, backoffUntil = self[K.backoff] }
        if K.due(c) then
            local p = K.progress(read)
            self._s = { at = now, startFree = p, kind = name,
                        doneGain = K.doneGain and K.doneGain() or nil }
            if K.start() then
                log("Info", "%s", K.say(p))
                return "errand"
            end
            -- Nothing could be started (no vendor known, busy): not an errand; try later.
            self._s = nil
            self._lastEnd = now
            if K.strikeOnFail then self:_strike(K, now) end
            log("Debug", "%s errand: nothing could be started.", name)
            return nil
        end
    end
    return nil
end

function E:_strike(K, now)
    self[K.strikes] = (self[K.strikes] or 0) + 1
    if self[K.strikes] >= E.cfg.NOGAIN_STRIKES then
        self[K.strikes], self[K.backoff] = 0, now + E.cfg.NOGAIN_BACKOFF
        log("Warn", K.warn, E.cfg.NOGAIN_BACKOFF / 60)
    end
end

function E:_finish(why, free, now)
    local s = self._s
    local K = E.Kinds[s.kind or "vendor"]
    self._s, self._lastEnd = nil, now
    if why ~= "done" and why ~= "over" then E._stop() end
    local readable = type(free) == "number" and type(s.startFree) == "number"
    local gain = readable and (free - s.startFree) or 0
    if why == "combat" or not readable then
        -- A fight cut it short, or the end reading is a question: neither is "gained
        -- nothing". Counters stay as they were; only the normal cooldown applies.
    elseif gain <= 0 then
        self:_strike(K, now)
    else
        self[K.strikes] = 0
    end
    log("Info", "%s errand %s: %s %s.", K.name, why, tostring(gain), K.unit)
end

function E:Init() end
AA.SlaveErrand = E
return E
