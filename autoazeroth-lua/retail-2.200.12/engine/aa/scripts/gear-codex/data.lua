-- aa/scripts/gear-codex/data.lua -- HTTP client, disk cache and refresh clock.
--
-- Host.HTTP has NO headers parameter, so every value -- session token included
-- -- travels in the JSON body. That is not a style choice; header auth is
-- unimplementable on this transport.
--
-- There is also no HTTP timeout anywhere in the stack. A call that never calls
-- back would wedge the panel forever (the nav server's /next was measured
-- hanging 40s with no callback at all), so every request races a C_Timer
-- against its own callback with a one-shot latch.
local Host, AA = ...

AA.GearCodex = AA.GearCodex or {}
local GC = AA.GearCodex
local Data = {}
GC.Data = Data

local LOG = "Gear Advisor"
local API = "https://autoazeroth.com/api/gear/build"
local CACHE_DIR = AA.ROOT .. "data/gear-codex"
local TIMEOUT = 30
local http = Host and Host.HTTP
local json = Host and Host.Utils and Host.Utils.JSON

local mem = {}      -- key -> build table
-- key -> the server's FRESHNESS TOKEN, which is its crawledAt (when the site
-- last stored the build), NOT murlok's generatedAt. A forced re-crawl does not
-- move generatedAt, so keying on it made the server answer "unchanged" after
-- the payload had genuinely changed -- and the only cure was deleting this
-- cache by hand. The server falls back to generatedAt for builds written
-- before it started sending a stamp.
local stamps = {}   -- key -> stamp (crawledAt, or generatedAt on an old build)
local ticker

-- TIMER GENERATION. Init schedules a C_Timer.After up to 3600s out whose job is
-- to CREATE the hourly ticker, so cancelling the ticker is not enough: unloading
-- inside the first hour used to leave that pending timer alive to spawn an
-- orphan ticker that called Refresh forever with no owner. Every scheduled
-- callback re-checks this counter and Data._down before doing anything.
local gen = 0

function Data:Key(cls, spec, content, heroTree)
    return table.concat({ cls or "?", spec or "?", content or "?", heroTree or "all" }, ":")
end

-- A key becomes a filename, so keep it to characters a path can hold. Same
-- reasoning as script_manager's isSafeSlug: never let an outside string shape
-- a path we build by concatenation.
local function cacheFile(key)
    return CACHE_DIR .. "/" .. key:gsub("[^%w%-_]", "_") .. ".json"
end

function Data:Cached(key)
    if mem[key] then return mem[key] end
    local raw
    local ok = pcall(function() raw = ReadFile(cacheFile(key)) end)
    if not ok or type(raw) ~= "string" or raw == "" then return nil end
    local okD, decoded = pcall(json.decode, raw)
    if not okD or type(decoded) ~= "table" then return nil end
    -- A cache file WITHOUT a usable build is a cache MISS, not a hit with a nil
    -- payload. Adopting its generatedAt would make us send `since` for a build
    -- we do not hold, the server would answer `unchanged`, and the panel would
    -- report "Could not load: nil" forever with no way to self-heal.
    if type(decoded.build) ~= "table" then return nil end
    mem[key] = decoded.build
    stamps[key] = decoded.stamp or decoded.generatedAt
    return mem[key]
end

local function writeCache(key, build, generatedAt)
    mem[key] = build
    stamps[key] = generatedAt
    pcall(function() AA.EnsureDir(CACHE_DIR) end)
    local okE, encoded = pcall(json.encode, { build = build, generatedAt = generatedAt })
    if not okE then return end
    -- WriteFile can fail by RETURNING false, not only by throwing.
    local okCall, wrote = pcall(WriteFile, cacheFile(key), encoded)
    if not (okCall and wrote) then
        AA.Log:Warn(LOG, "Cache write failed for %s.", key)
    end
end

-- `_retry` is internal: it marks the ONE re-request we allow after an
-- `unchanged` we cannot honour, so a misbehaving server cannot loop us.
function Data:Fetch(cls, spec, content, heroTree, cb, _retry)
    heroTree = heroTree or "all"
    local key = self:Key(cls, spec, content, heroTree)
    local cached = self:Cached(key)

    if not http or not json then
        if cb then cb(cached, cached and nil or "no HTTP transport") end
        return
    end
    local token = AA.Auth and AA.Auth.GetSessionToken and AA.Auth:GetSessionToken()
    if not token then
        if cb then cb(cached, cached and nil or "not authenticated") end
        return
    end

    -- One-shot latch: exactly one of the callback and the timeout may deliver.
    local done = false
    local function finish(build, err)
        if done then return end
        done = true
        if cb then cb(build, err) end
    end

    local body = json.encode({
        sessionToken = token, cls = cls, spec = spec,
        content = content, heroTree = heroTree, since = stamps[key],
    })

    C_Timer.After(TIMEOUT, function()
        if done then return end
        -- The only failure path that used to say nothing at all.
        AA.Log:Warn(LOG, "Fetch %s timed out after %ds (cache kept).", key, TIMEOUT)
        finish(cached, cached and nil or "request timed out")
    end)

    http:POST(API, body, function(status, data)
        if done then return end
        if status ~= 200 then
            AA.Log:Warn(LOG, "Fetch %s failed with HTTP %s (cache kept).", key, tostring(status))
            return finish(cached, "HTTP " .. tostring(status))
        end
        local okD, decoded = pcall(json.decode, data or "")
        if not okD or type(decoded) ~= "table" then
            AA.Log:Warn(LOG, "Fetch %s returned an unparseable response (cache kept).", key)
            return finish(cached, "bad json")
        end
        if decoded.ok == false then
            AA.Log:Warn(LOG, "Fetch %s refused: %s.", key, tostring(decoded.reason))
            return finish(cached, tostring(decoded.reason or "refused"))
        end
        if decoded.unchanged then
            if type(cached) ~= "table" then
                -- `unchanged` against a build we do not hold. finish(nil, nil)
                -- would land the panel in its error branch with err == nil and
                -- print "Could not load: nil" -- and it would never recover,
                -- because `since` keeps being sent. Treat it as a cache miss:
                -- drop the stamp and ask again WITHOUT `since`.
                stamps[key] = nil
                mem[key] = nil
                if _retry then
                    AA.Log:Warn(LOG, "Fetch %s came back unchanged twice with no cached build.", key)
                    return finish(nil, "no build available")
                end
                AA.Log:Debug(LOG, "Fetch %s came back unchanged with no cached build, refetching without since.", key)
                done = true  -- neutralise THIS attempt's timeout; the retry has its own
                return self:Fetch(cls, spec, content, heroTree, cb, true)
            end
            stamps[key] = decoded.stamp or decoded.generatedAt or stamps[key]
            return finish(cached, nil)
        end
        if type(decoded.build) ~= "table" then
            AA.Log:Warn(LOG, "Fetch %s returned 200 with no build table.", key)
        end
        writeCache(key, decoded.build, decoded.stamp or decoded.generatedAt)
        finish(decoded.build, nil)
    end)
end

-- Aligned to the wall clock, not to load time, so every install refreshes on
-- the same boundary and the server sees a predictable pattern.
function Data:SecondsToNextHour(now)
    now = now or (time and time()) or 0
    local rem = now % 3600
    if rem == 0 then return 3600 end
    return 3600 - rem
end

local function inCombat()
    local c = false
    pcall(function() c = InCombatLockdown and InCombatLockdown() and true or false end)
    return c
end

function Data:Refresh()
    if self._down then return end
    -- Never re-render mid-fight. Mutating our OWN frame in combat is safe
    -- (ClassCodex does it unguarded and ships), so this is not a taint fix --
    -- it is that a panel relaying out during a pull is a distraction.
    --
    -- But deferring is NOT dropping. The clock ticks once an hour, so a tick
    -- that lands during a pull used to cost the user a full hour of staleness.
    -- The flag is cleared by OnCombatEnd, which the PLAYER_REGEN_ENABLED frame
    -- below drives.
    if inCombat() then
        self._deferred = true
        return
    end
    if GC.Panel and GC.Panel.CurrentSelection then
        local s = GC.Panel:CurrentSelection()
        if s then
            self:Fetch(s.cls, s.spec, s.content, s.heroTree, function()
                if GC.Panel.OnDataChanged then pcall(function() GC.Panel:OnDataChanged() end) end
            end)
        end
    end
end

-- Combat ended: flush everything that was held back. Panel and Dock each hold
-- their own deferred work; this is the single place that releases it.
function Data:OnCombatEnd()
    if self._down then return end
    if GC.Panel and GC.Panel.FlushDeferred then
        pcall(function() GC.Panel:FlushDeferred() end)
    end
    if GC.Dock and GC.Dock.OnCombatEnd then
        pcall(function() GC.Dock:OnCombatEnd() end)
    end
    if self._deferred then
        self._deferred = false
        self:Refresh()
    end
end

-- ONE event frame for the whole plugin, created at most once per session and
-- stashed on AA.GearCodex rather than on Data. Host:Require re-executes this
-- chunk on every load, so `Data` is a fresh table each time and a per-table
-- flag would let a load/unload/load cycle register a second frame. The handler
-- resolves GC.Data at CALL time, so it always drives the CURRENT Data table --
-- and an unloaded one is inert because Shutdown sets _down.
--
-- Host.CreateEventFrame, never _G.CreateFrame: RegisterEvent on a frame created
-- from our own code path is the documented taint-flood root cause.
local function ensureEventFrame()
    if GC._eventFrame then return end
    if not (Host and Host.CreateEventFrame) then return end
    local ef = Host.CreateEventFrame("Frame")
    if not ef then return end
    GC._eventFrame = ef
    pcall(function() ef:RegisterEvent("PLAYER_REGEN_ENABLED") end)
    -- The player's own spec can change mid-session (talent swap, dual-spec
    -- toggle) and can be unavailable yet at PLAYER_ENTERING_WORLD -- panel.lua
    -- re-resolves class+spec on both rather than erroring or staying stale.
    pcall(function() ef:RegisterEvent("PLAYER_SPECIALIZATION_CHANGED") end)
    pcall(function() ef:RegisterEvent("PLAYER_ENTERING_WORLD") end)
    ef:SetScript("OnEvent", function(_, event)
        -- Guard the WHOLE dispatcher, not each branch: the frame outlives
        -- OnUnload (WoW frames cannot be destroyed), and GC.Data is resolved
        -- HERE rather than closed over, so a reload's fresh Data table is what
        -- gets asked -- same reasoning as the module-level comment above.
        -- Panel has no _down of its own on purpose; Data._down (set by
        -- Data:Shutdown, which OnUnload already calls) is the one signal that
        -- means "this plugin is unloaded," and it now covers every branch here,
        -- present and future, instead of leaving the next one to remember.
        local d = GC.Data
        if not d or d._down then return end
        if event == "PLAYER_REGEN_ENABLED" then
            if d.OnCombatEnd then pcall(function() d:OnCombatEnd() end) end
        elseif event == "PLAYER_SPECIALIZATION_CHANGED" or event == "PLAYER_ENTERING_WORLD" then
            local p = GC.Panel
            if p and p.OnSpecEvent then pcall(function() p:OnSpecEvent() end) end
        end
    end)
end

function Data:Init()
    if ticker then return end
    self._down = false
    ensureEventFrame()
    gen = gen + 1
    local myGen = gen
    -- C_Timer, not AA.systems: this must keep working while the bot is
    -- stopped, the same reasoning toasts.lua records for itself.
    C_Timer.After(self:SecondsToNextHour(), function()
        if myGen ~= gen or Data._down then return end
        pcall(function() Data:Refresh() end)
        if myGen ~= gen or Data._down then return end
        ticker = C_Timer.NewTicker(3600, function()
            if myGen ~= gen or Data._down then return end
            pcall(function() Data:Refresh() end)
        end)
    end)
end

function Data:Shutdown()
    self._down = true
    self._deferred = false
    -- Bump the generation so the pending Init timer (which may still be up to
    -- an hour out) finds itself stale and never creates the orphan ticker.
    gen = gen + 1
    if ticker and ticker.Cancel then pcall(function() ticker:Cancel() end) end
    ticker = nil
end
