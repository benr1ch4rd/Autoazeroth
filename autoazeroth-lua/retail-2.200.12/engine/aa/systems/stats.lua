-- aa/systems/stats.lua
-- AA.Stats -- per-session counters, and a registry scripts can add their own to.
--
-- Owner, 2026-08-06: "can we start building a stats menu similar to V1 with
-- some basic stats and then the scripts can add stats using
-- AA.StatsAdd(label,function)? this will then let scripts report stats to the
-- panel" -- and for the generic set: "session time (how long the bot has been
-- active), how much xp earned this session, xp till next level (only if the
-- player is not level 90 already), gold earned this session? total gold? items
-- looted? items sold?"
--
-- PORTED FROM V1 (AzerothAuto/AA/engine/systems/stats.lua), which already had
-- this shape including AA.StatsAdd. What changed is the plumbing, not the idea:
--
--   * V1 scoped custom stats to the loading PLUGIN
--     (AA.PluginManager._loadingPlugin). V2 has no plugin manager -- it has
--     scripts -- so registration scopes to the loading SCRIPT instead.
--   * V1 relied on a central AA.systems loop for its update(). V2 has no such
--     loop (bootstrap.lua:312 records that AA.systems exists but nothing
--     iterates it, which is how a ported system can silently never tick), so
--     this owns its ticker.
--
-- === WHEN COUNTERS RESET ================================================
--
-- On a new bot session (AA._startTime changes, which the START button sets)
-- and on a new script being loaded. NOT on a rotation change -- swapping
-- rotations mid-farm should not wipe an hour of totals.
--
-- Runtime and the counters only advance while the bot is RUNNING and not
-- paused, so they freeze when you stop rather than quietly inflating while the
-- character stands in a city.
local Host, AA = ...

local LOG = "Stats"

local Stats = {
    name = "Stats",
    _sessionToken = nil,
    _runtime      = 0,
    _goldStart    = 0,
    _itemsLooted  = 0,
    _itemsSold    = 0,
    _xpGained     = 0,
    _lastXP       = nil,
    _lastLevel    = nil,
    _lastXPMax    = nil,

    -- Arena match tracking (AA.Stats:AddMatch / :GetArena). Ported from V1's
    -- stats.lua, same session-reset boundary as every counter above.
    _matches      = 0,
    _wins         = 0,
    _losses       = 0,
    _honorEarned  = 0,
    _conquestEarned = 0,

    -- Registration-time data (label -> valueFn), NOT session counters, so it
    -- deliberately survives _reset: the function itself decides what it
    -- reports and when.
    _custom = {
        scripts = { order = {}, fns = {} },   -- registered outside a script load
        ownerOrder = {},                      -- script names, first-registration order
        owners = {},                          -- script name -> { order, fns }
    },
}

local TICK_SECONDS = 1

-- Every one of these is a Secret Value under the taint layer, so each read is
-- laundered. A bare `UnitXP("player") or 0` does not throw HERE -- it stores
-- the secret, which then throws on the first subtraction and leaves the
-- counter permanently dead. V1 carries the same warning for the same reason.
-- One optional argument rather than `...` ON PURPOSE: Lua 5.1 forbids `...`
-- inside a nested closure ("cannot use '...' outside a vararg function"), and
-- the pcall wrapper here is exactly that. Every caller passes zero or one
-- argument, so this costs nothing and compiles.
local function num(fn, a)
    local v
    local ok = pcall(function() v = AA.UnwrapNum(fn(a)) end)
    if not ok or type(v) ~= "number" then return nil end
    return v
end

function Stats:_reset()
    self._runtime     = 0
    self._goldStart   = num(GetMoney) or 0
    self._itemsLooted = 0
    self._itemsSold   = 0
    self._xpGained    = 0
    self._lastXP      = num(UnitXP, "player") or 0
    self._lastLevel   = num(UnitLevel, "player") or 1
    self._lastXPMax   = num(UnitXPMax, "player") or 0
    self._matches     = 0
    self._wins        = 0
    self._losses      = 0
    self._honorEarned = 0
    self._conquestEarned = 0
    AA.Log:Debug(LOG, "session counters reset.")
end

-- === MAX LEVEL ==========================================================
--
-- "xp till next level (only if the player is not level 90 already)". The 90 is
-- read, not hardcoded: GetMaxLevelForPlayerExpansion() returns 90 on this
-- account today and will return the right number after the next expansion
-- without anyone remembering to edit this file.
function Stats:IsMaxLevel()
    local lvl = num(UnitLevel, "player")
    local max = num(GetMaxLevelForPlayerExpansion)
    if not (lvl and max) then return false end
    return lvl >= max
end

function Stats:_pollXP()
    local lvl   = num(UnitLevel, "player")
    local xp    = num(UnitXP, "player")
    local xpMax = num(UnitXPMax, "player")
    if not (lvl and xp and xpMax) then return end

    if self._lastLevel == nil then
        self._lastLevel, self._lastXP, self._lastXPMax = lvl, xp, xpMax
        return
    end
    if lvl > self._lastLevel then
        -- Levelled: the remainder of the old bar plus what is on the new one.
        self._xpGained = self._xpGained
            + math.max(0, (self._lastXPMax or 0) - (self._lastXP or 0)) + xp
    else
        local d = xp - self._lastXP
        if d > 0 then self._xpGained = self._xpGained + d end
    end
    self._lastLevel, self._lastXP, self._lastXPMax = lvl, xp, xpMax
end

-- === COUNTERS OWNED BY OTHER SYSTEMS ====================================
--
-- Looting and Selling call these; Stats does not poll bags to infer them.
-- A bag-delta guess cannot tell a looted item from a crafted one, or a sold
-- item from a destroyed one, and would report confident nonsense.
function Stats:CountLooted(n)
    if not AA.running or AA.paused then return end
    self._itemsLooted = self._itemsLooted + (tonumber(n) or 1)
end

function Stats:CountSold(n)
    if not AA.running or AA.paused then return end
    self._itemsSold = self._itemsSold + (tonumber(n) or 1)
end

function Stats:_tick(elapsed)
    if AA._startTime and AA._startTime ~= self._sessionToken then
        self._sessionToken = AA._startTime
        self:_reset()
    end
    if not AA.running or AA.paused then return end
    self._runtime = self._runtime + (elapsed or 0)
    self:_pollXP()
end

-- One table with everything the panel draws. Rebuilt per call -- these are
-- cheap reads and a cached summary is a stale summary.
function Stats:GetSummary()
    local runtime = self._runtime or 0
    local hours = runtime / 3600
    local function perHr(n) return (hours > 0.0001) and (n / hours) or 0 end

    local money = num(GetMoney) or 0
    local goldEarned = money - (self._goldStart or 0)   -- copper, may be negative

    local xpToLevel
    if not self:IsMaxLevel() then
        local xp, xpMax = num(UnitXP, "player"), num(UnitXPMax, "player")
        if xp and xpMax and xpMax > 0 then xpToLevel = math.max(0, xpMax - xp) end
    end

    return {
        runtime      = runtime,
        running      = (AA.running and not AA.paused) and true or false,
        xpGained     = self._xpGained,
        xpToLevel    = xpToLevel,          -- nil at max level; the panel hides the row
        xpPerHour    = perHr(self._xpGained),
        goldEarned   = goldEarned,
        goldTotal    = money,
        goldPerHour  = perHr(goldEarned),
        itemsLooted  = self._itemsLooted,
        itemsSold    = self._itemsSold,
        itemsPerHour = perHr(self._itemsLooted),
        maxLevel     = self:IsMaxLevel(),
    }
end

-- === ARENA MATCHES ======================================================
--
-- Called by the arena script when a match ends. `won` may be nil, and that is
-- a real third state rather than a loss: if the winner cannot be read we still
-- know a match happened, and recording it as a loss would quietly invent a
-- defeat. The panel shows matches, wins and losses separately for exactly that
-- reason -- wins + losses need not equal matches.
function Stats:AddMatch(won, honorDelta, conquestDelta)
    self._matches = self._matches + 1
    if won == true then self._wins = self._wins + 1
    elseif won == false then self._losses = self._losses + 1 end
    self._honorEarned = self._honorEarned + (tonumber(honorDelta) or 0)
    self._conquestEarned = self._conquestEarned + (tonumber(conquestDelta) or 0)
    AA.Log:Info(LOG, "match recorded: %s (honor +%d, conquest +%d), %dW/%dL of %d.",
        (won == true and "WIN") or (won == false and "LOSS") or "result unknown",
        tonumber(honorDelta) or 0, tonumber(conquestDelta) or 0,
        self._wins, self._losses, self._matches)
end

function Stats:GetArena()
    local m = self._matches or 0
    return {
        matches  = m,
        wins     = self._wins or 0,
        losses   = self._losses or 0,
        honor    = self._honorEarned or 0,
        conquest = self._conquestEarned or 0,
        winRate  = (m > 0) and ((self._wins or 0) / m * 100) or 0,
    }
end

-- === DEVELOPER API: AA.StatsAdd(label, valueFn) =========================
--
-- valueFn is called on every panel refresh and returns what to display --
-- a string or a number. Registration scopes to whichever SCRIPT is loading
-- right now, so a script's stats group under its own heading without the
-- script having to say who it is. Registered outside a load, it lands in the
-- flat bucket instead.
--
-- Re-registering the same (scope, label) REPLACES the function rather than
-- adding a second row, so a script that reloads does not accumulate duplicates.
function Stats:AddStat(label, valueFn)
    if type(label) ~= "string" or label == "" then
        AA.Log:Warn(LOG, "AddStat: label must be a non-empty string.")
        return false
    end
    if type(valueFn) ~= "function" then
        AA.Log:Warn(LOG, "AddStat: valueFn must be a function (label=%s).", tostring(label))
        return false
    end

    -- TWO SOURCES, IN THIS ORDER, AND THE ORDER IS THE WHOLE POINT.
    --
    -- 1. _loadingScript -- the script whose load is executing RIGHT NOW. This
    --    is V1's AA.PluginManager._loadingPlugin (V1 plugin_manager.lua:330-332,
    --    stats.lua:192), added to V2 for this. It spans the chunk AND the
    --    OnLoad hook, so a script registering at file scope or from OnLoad is
    --    attributed to itself.
    -- 2. _active -- fallback for a registration made later, at runtime, by
    --    whatever script is currently loaded. V1 had no such fallback: outside
    --    a plugin load everything went to the flat bucket.
    --
    -- CORRECTION, 2026-08-08. This comment previously said `_active` "is set
    -- BEFORE the load completes, so a script registering during its own load
    -- sees itself", and that there was no `_loadingScript` to use. Both halves
    -- were wrong: _active was assigned AFTER OnLoad fired (script_manager.lua),
    -- so a load-time registration saw nil on a cold load and the OUTGOING
    -- script on a switch. Measured: the Arena PvP script's seven rows landed in
    -- the flat unowned bucket. V1 had the right shape all along.
    local owner
    pcall(function()
        local sm = AA.ScriptManager
        local s = sm and (sm._loadingScript or sm._active)
        if type(s) == "table" then owner = s.name end
    end)

    local bucket
    if owner then
        bucket = self._custom.owners[owner]
        if not bucket then
            bucket = { order = {}, fns = {} }
            self._custom.owners[owner] = bucket
            table.insert(self._custom.ownerOrder, owner)
        end
    else
        bucket = self._custom.scripts
    end

    if not bucket.fns[label] then table.insert(bucket.order, label) end
    bucket.fns[label] = valueFn
    return true
end

-- Snapshot for the panel. Rebuilt each call so a stat registered a moment ago
-- appears without a reload.
function Stats:GetCustomStats()
    local out = { scripts = {}, owners = {} }
    local c = self._custom
    if not c then return out end

    for _, label in ipairs(c.scripts.order) do
        out.scripts[#out.scripts + 1] = { label = label, fn = c.scripts.fns[label] }
    end
    for _, name in ipairs(c.ownerOrder) do
        local bucket = c.owners[name]
        if bucket then
            local rows = {}
            for _, label in ipairs(bucket.order) do
                rows[#rows + 1] = { label = label, fn = bucket.fns[label] }
            end
            out.owners[#out.owners + 1] = { name = name, stats = rows }
        end
    end
    return out
end

-- Evaluate one registered stat safely. A script's stat function is
-- third-party code called every refresh; one that throws must not take the
-- panel down with it, and must say so in its own row rather than vanishing.
function Stats:Eval(fn)
    local ok, v = pcall(fn)
    if not ok then return "error" end
    if type(v) == "number" then
        if v == math.floor(v) then return tostring(v) end
        return ("%.2f"):format(v)
    end
    if v == nil then return "-" end
    return tostring(v)
end

-- === ITEMS LOOTED, FROM THE LOOT MESSAGE ================================
--
-- CHAT_MSG_LOOT is the only source that counts ITEMS. The obvious alternative
-- -- hooking Looting:_finish -- counts CORPSES, and labelling corpses as
-- "items looted" would be a number that looks right and is not: one corpse
-- routinely yields three items, and a herb node yields several.
--
-- The quantity is parsed out of "xN" when present; a message without one is a
-- single item. Both the English patterns are matched because a self-loot reads
-- "You receive loot:" while some sources read "You receive item:".
function Stats:_onLootMessage(msg)
    if type(msg) ~= "string" then return end
    if not (msg:find("You receive loot:") or msg:find("You receive item:")) then
        return
    end
    local qty = tonumber(msg:match("|?r?%s*x(%d+)%s*%.?$") or msg:match("x(%d+)")) or 1
    self:CountLooted(qty)
end

function Stats:Init()
    if self._ticker then return end
    self._ticker = C_Timer.NewTicker(TICK_SECONDS, function()
        local ok, err = pcall(function() Stats:_tick(TICK_SECONDS) end)
        if not ok then AA.Log:Error(LOG, "tick failed: %s", tostring(err)) end
    end)
    -- A new script means a new job; totals from the last one are not this
    -- one's. Rotations deliberately do NOT reset (see the header).
    if AA.Events then
        AA.Events:On("SCRIPT_LOADED", function()
            Stats:_reset()
        end)
    end

    -- Host.CreateEventFrame, the same constructor bootstrap.lua uses for its
    -- own PLAYER_ENTERING_WORLD frame -- not a bare CreateFrame, which is not
    -- the contract this host exposes for event frames.
    do
        -- Fallback included for the same reason as the arena script's listener:
        -- gated on Host.CreateEventFrame alone, a host without it would leave
        -- "items looted" permanently at zero and never say why.
        local f = (Host and Host.CreateEventFrame and Host.CreateEventFrame("Frame"))
                  or CreateFrame("Frame")
        f:RegisterEvent("CHAT_MSG_LOOT")
        f:SetScript("OnEvent", function(_, _, msg)
            pcall(function() Stats:_onLootMessage(msg) end)
        end)
    end
    AA.Log:Debug(LOG, "ready.")
end

AA.Stats = Stats

-- The global form the owner asked for by name.
function AA.StatsAdd(label, valueFn)
    if AA.Stats then return AA.Stats:AddStat(label, valueFn) end
    return false
end

return Stats
