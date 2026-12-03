-- aa/systems/caravan.lua
-- Summon a vendor mount and use its crew, instead of walking to an NPC.
--
-- Owner, 2026-08-05: "use the travel to closest vendor (this should mount my
-- bruto and then interact with the repair vendor)".
--
-- === THE MOUNT TABLE WAS MEASURED, NOT LOOKED UP =========================
--
-- Each mount was summoned live and the object manager asked what appeared. The
-- first run got one row WRONG -- it credited the Trader's Gilded Brutosaur with
-- a vendor and a repairer, which it does not have. The character was already
-- mounted when the run started, so the PREVIOUS mount's crew was still
-- despawning and was read as this one's.
--
-- The tell was in the data all along: a mount's own crew reads at -3 yd (point
-- blank, distance unreadable), while the leftovers read at 5 and 13 yd. Every
-- row the owner confirmed is a -3; the two he corrected were positive numbers.
--
-- Which is also why NOTHING HERE GATES ON DISTANCE. A spawned caravan NPC is
-- standing on top of you and the distance comes back as a negative sentinel; a
-- "within 5 yards" check would reject the very thing it was written to find.
local Host, AA = ...

local LOG = "Caravan"

-- id, label, and the services that mount ACTUALLY spawns. Order is preference:
-- first match wins, so the Mighty Caravan Brutosaur is chosen for vendor and
-- repair ahead of the Mammoth and the Yak.
--
-- The Tundra Mammoth appears twice because the journal carries two collected
-- variants of it (280 and 284) and either will do -- 284 is the one measured.
local MOUNTS = {
    { id = 1039, label = "Mighty Caravan Brutosaur",
      services = { vendor = true, repair = true, auctioneer = true } },
    { id = 284,  label = "Traveler's Tundra Mammoth",
      services = { vendor = true, repair = true } },
    { id = 280,  label = "Traveler's Tundra Mammoth",
      services = { vendor = true, repair = true } },
    { id = 460,  label = "Grand Expedition Yak",
      services = { vendor = true, repair = true } },
    -- Auctioneer and MAIL only. No vendor, no repair -- corrected by the owner.
    { id = 2265, label = "Trader's Gilded Brutosaur",
      services = { auctioneer = true, mailbox = true } },
}

local SPAWN_TIMEOUT = 12     -- s to wait for the crew after the summon starts
local POLL          = 0.5    -- s between "has the NPC appeared yet" checks
local SCAN_RANGE    = 40     -- yd; generous, since the answer is 0 or nothing

local Caravan = {
    _busy = false,
    _service = nil,
    _phase = nil,        -- "summoning" | "waiting" | "interacting"
    _startedAt = nil,
}

local function cfg()
    return AA.Config:Get("travel.use_caravan_mounts", true) ~= false
end

-- Is this mount id actually collected? Actions:Mounts only ever returns
-- collected ones, so membership IS the ownership test.
-- NOTHING HERE FIRES FOR A CHARACTER WHO DOES NOT OWN THE MOUNT (owner,
-- 2026-08-05: "it only uses this code IF the user owns these mounts.. its not a
-- 100% sure thing"). MountFor returns nil, Handles returns false, Fetch declines,
-- and Travel walks there exactly as it did before this file existed.
--
-- AN EMPTY RESULT IS NEVER CACHED. The mount journal is not populated the
-- instant a session starts, and caching a momentary "you own nothing" would
-- disable the whole feature for the rest of the session -- silently, and in a
-- way that looks like the feature simply does not work. A miss costs one
-- re-scan; a wrong cache costs everything.
local ownedCache
local function owned(id)
    if not ownedCache then
        local built, n = {}, 0
        local ok, m = pcall(function() return AA.Actions:Mounts() end)
        if ok and type(m) == "table" and type(m.ground) == "table" then
            for i = 1, #m.ground do
                local mid = tonumber(m.ground[i].mountID)
                if mid then built[mid] = true n = n + 1 end
            end
        end
        if n == 0 then return false end   -- do not cache; try again next time
        ownedCache = built
    end
    return ownedCache[id] == true
end

-- The first owned mount that carries `service`, or nil.
function Caravan:MountFor(service)
    if type(service) ~= "string" then return nil end
    for i = 1, #MOUNTS do
        local m = MOUNTS[i]
        if m.services[service] and owned(m.id) then return m end
    end
    return nil
end

function Caravan:Handles(service)
    if not cfg() then return false end
    return self:MountFor(service) ~= nil
end

-- Is the service standing next to us RIGHT NOW? Used both as the fast path
-- (already on the right mount) and as the poll's success test.
local function servicePresent(service)
    local OM = AA.ObjectManager
    if not OM or not OM.NearestService then return nil end
    local ok, obj = pcall(function() return OM:NearestService(service, SCAN_RANGE) end)
    if ok and obj then return obj end
    return nil
end

function Caravan:IsBusy() return self._busy end

function Caravan:Stop(reason)
    if not self._busy then return end
    self._busy, self._phase, self._service = false, nil, nil
    if reason then AA.Log:Debug(LOG, "stopped: %s", tostring(reason)) end
end

-- The whole flow. Returns true if it TOOK the job (the caller should not start
-- a journey), false if the caller should fall back to walking there.
--
-- `interact` is the AA.Interact.TARGETS preset key, so the confirm frame and
-- retry logic are the ones every other interact already uses.
function Caravan:Fetch(service, interact, done)
    if not cfg() then return false end
    if self._busy then return false end

    local mount = self:MountFor(service)
    if not mount then return false end

    -- FAST PATH: the crew is already out -- either we are on the right mount
    -- already, or the user summoned it by hand. Summoning again would dismount
    -- and DESPAWN THEM (owner: "if you dismount the vendor vanishes"), turning a
    -- working situation into a broken one.
    local here = servicePresent(service)
    if here then
        AA.Log:Info(LOG, "%s already here (%s), interacting from the saddle.",
            service, tostring(here.name))
        self._busy, self._service, self._phase = true, service, "interacting"
        AA.Interact:Run(interact, function(ok, why)
            self:Stop(ok and "done" or ("interact failed: " .. tostring(why)))
            if done then done(ok, why) end
        end)
        return true
    end

    -- A summon needs us NOT mounted, and Actions:MountById refuses outright
    -- while mounted ("already_mounted"). Dismounting is safe HERE and only here:
    -- the check above proved no caravan crew is out, so there is nothing to
    -- despawn. Once they spawn, nothing on this path dismounts again.
    if AA.IsMounted() then
        AA.Log:Debug(LOG, "dismounting to swap to %s (no crew out to lose)", mount.label)
        pcall(function() AA.Actions:Dismount() end)
    end

    self._busy, self._service, self._phase = true, service, "summoning"
    self._startedAt = GetTime()

    -- Small delay after the dismount: summoning in the same frame is refused.
    C_Timer.After(0.6, function()
        if not self._busy then return end
        local ok, why = AA.Actions:MountById(mount.id, mount.label)
        if not ok then
            AA.Log:Warn(LOG, "could not summon %s (%s), falling back to travel.",
                mount.label, tostring(why))
            self:Stop("summon failed")
            if done then done(false, "summon failed: " .. tostring(why)) end
            return
        end
        self._phase = "waiting"
        self:_poll(service, interact, done)
    end)
    return true
end

-- Wait for the crew. The mount has a cast time and the NPCs appear a moment
-- after it lands, so this polls rather than checking once.
function Caravan:_poll(service, interact, done)
    if not self._busy then return end
    if (GetTime() - (self._startedAt or 0)) > SPAWN_TIMEOUT then
        AA.Log:Warn(LOG, "%s never appeared within %ds.", service, SPAWN_TIMEOUT)
        self:Stop("timeout")
        if done then done(false, "no crew") end
        return
    end

    local obj = servicePresent(service)
    if not obj then
        C_Timer.After(POLL, function() self:_poll(service, interact, done) end)
        return
    end

    AA.Log:Info(LOG, "%s is up (%s), interacting from the saddle.",
        service, tostring(obj.name))
    self._phase = "interacting"
    AA.Interact:Run(interact, function(ok, why)
        self:Stop(ok and "done" or ("interact failed: " .. tostring(why)))
        if done then done(ok, why) end
    end)
end

AA.Caravan = Caravan

if AA.State then
    -- Above TRAVEL (50): this REPLACES a journey rather than being part of one,
    -- so "walking to a vendor" would be the wrong thing to report.
    AA.State:Register("VENDOR MOUNT", 52, function()
        if not Caravan._busy then return nil end
        return ("%s, %s"):format(tostring(Caravan._service or "?"),
                                 tostring(Caravan._phase or "?"))
    end)
end

return Caravan
