-- aa/systems/guide_interact.lua
-- AA.GuideInteract: the parts of a RestedXP interact step the quest engine's
-- conversation arm (QuestEngine:_routeInteract) did not read. RXP fix backlog
-- integration pass (2026-10-22), Wave 3 concern 2.
--
-- The adapter (rxp_adapter.lua, interactFor) rides `interact` beside a travel /
-- done answer. Wave 2 widened it with three shapes the engine passed unread:
--
--   service = "flightmaster" | "banker", no names
--        a `.fly` or a bank visit that names nobody. The NPC is found by its
--        service (OM:NearestService), then the conversation runs exactly as for
--        a named one.
--   reason = "emote", emote = "BOW", npcId (names optional)
--        `.emote BOW,<npcId>` (functions.lua:6229-6255). RXP calls DoEmote
--        itself once the step is active and the TARGET's npc id is the
--        element's. The bot targets that NPC (it never opens it), holds
--        EMOTE_HOLD for RXP, then emotes through Unlock ([CBAPI-30.4]:
--        "DoEmote works through Unlock but a sit cannot be read back") -- so
--        the emote is never judged done by a read, only by RXP moving on or
--        by EMOTE_SETTLE after the press.
--   reason = "gossip", npcId, pages
--        `.gossip <npc>,<pages>` (functions.lua:5744-5800): RXP counts the
--        gossip PAGES shown at that NPC and completes the element at `pages`.
--        RXP presses nothing for it, so the bot pages through: the option the
--        guide's other gossip lines name, else option 1, once per new page,
--        at most `pages` presses.
--
-- === THE INTERFACE (called from QuestEngine:_routeInteract) ================
--
--   GuideInteract:Wants(it)                    -> true when one of the above
--   GuideInteract:Begin(it, idx, engine)       -> "name", <npc name>  (the
--        engine carries on with its own conversation, for that NPC)
--                                              | "running", why
--                                              | "done" | "pass", why
--   GuideInteract:Page(it, ep, idx, engine, t) -> nil (not ours) | "paging"
--        | "done" (RXP has counted the pages). Called once the NPC is open;
--        `ep` is the engine's own conversation episode.
--
-- CLASSIC_BETA ONLY. Every other flavour gets Wants() == false, so the engine
-- runs exactly as it did before this file existed.
--
-- A NIL IS A QUESTION. An unreadable flavour is "not classic_beta"; an
-- unreadable WaitingOn is not "RXP has finished"; an unreadable target or
-- position is waited on inside the episode's bound, never taken as a no.
local Host, AA = ...

-- The active Guide Provider's reader; AA.RXP itself by default (and when AA.Guide is absent).
local function guide() return (AA.Guide and AA.Guide()) or AA.RXP end

local GI = { name = "GuideInteract" }

GI.SERVICE_REACH = 120   -- yd, OM:NearestService for a nameless service NPC
GI.FIND_SECS     = 5     -- at the guide's point with nobody found -> pass
GI.EMOTE_NEAR_YD = 8     -- close enough for a targeted emote to count
GI.EMOTE_HOLD    = 2     -- seconds for RXP's own DoEmote after targeting
GI.EMOTE_SETTLE  = 2     -- seconds after our press before the step is passed
GI.EMOTE_SECS    = 90    -- the whole emote episode
GI.EPISODE_GAP   = 30    -- an episode not ticked this long is a new one
GI.GAP_CREDIT    = 2     -- a longer gap between two ticks is credited back to the episode
GI.PAGE_GAP      = 1.2   -- seconds a page is shown before the next press
GI.MAX_PAGES     = 8

-- The engine's interact field -> the object manager's service key.
GI.SERVICE_KEY  = { flightmaster = "flightmaster", banker = "banker", stablemaster = "stablemaster" }
GI.SERVICE_WORD = { flightmaster = "flight master", banker = "banker", stablemaster = "stable master" }

-- ---------------------------------------------------------------- helpers --

local function log(level, fmt, ...)
    local args = { ... }
    pcall(function()
        local L = AA and AA.Log
        if L and L[level] then L[level](L, "QuestEngine", fmt, unpack(args)) end
    end)
end

local function unwrap(v)
    if AA and AA.Unwrap then
        local ok, r = pcall(AA.Unwrap, v)
        if ok then return r end
    end
    return v
end

local function now()
    local t
    pcall(function() t = GetTime() end)
    return tonumber(t) or 0
end

local function forever()
    local F = AA and AA.Flavour
    local f
    pcall(function() f = F and F.Get and F:Get() or nil end)
    return f == "classic_beta"
end
GI.Forever = forever

local function playerXY()
    local x, y, z
    pcall(function() x, y, z = AA.Host.ObjectPosition("player") end)
    x, y, z = tonumber(unwrap(x)), tonumber(unwrap(y)), tonumber(unwrap(z))
    return x, y, z
end

local function distTo(x, y)
    local px, py = playerXY()
    if not (px and x and y) then return nil end
    return ((px - x) ^ 2 + (py - y) ^ 2) ^ 0.5
end

local function nameOf(u)
    local n
    pcall(function() n = unwrap(u.name) end)
    if type(n) == "string" and n ~= "" then return n end
    return nil
end

local function named(it)
    local n = type(it.names) == "table" and it.names[1] or nil
    if type(n) == "string" and n ~= "" then return n end
    return nil
end

local function rxpMain()
    local m
    pcall(function()
        local R = guide()
        if R and R.MainIndex then m = R:MainIndex() end
    end)
    return m
end

-- Is RXP still waiting on `tag` at step idx? true / false / nil (unreadable).
local function rxpWaits(idx, tag)
    local w
    pcall(function()
        local R = guide()
        if R and R.WaitingOn then w = R:WaitingOn(idx) end
    end)
    if type(w) ~= "table" then return nil end
    for i = 1, #w do if w[i] == tag then return true end end
    return false
end

-- The nearest unit whose creature id is `id`, or nil.
local function unitById(engine, id)
    local OM = AA.ObjectManager
    if not (OM and OM.List and engine and engine._npcIdOf) then return nil end
    local best, bd
    pcall(function()
        local units = OM:List("units") or {}
        for i = 1, #units do
            local u = units[i]
            pcall(function()
                local g = unwrap(u.guid)
                if engine._npcIdOf(g) == id then
                    local d = tonumber(unwrap(u.distance)) or 1e9
                    if not bd or d < bd then best, bd = u, d end
                end
            end)
        end
    end)
    return best
end

-- The unit the step means: by name, else by RXP's npc id.
local function findUnit(it, engine)
    local who = named(it)
    if who and engine and engine._nearestUnit then
        local ok, u = pcall(engine._nearestUnit, who, nil, false, false)
        if ok and u then return u end
    end
    local id = tonumber(it.npcId)
    if id then return unitById(engine, id) end
    return nil
end

-- A per-step memo. A step not ticked for EPISODE_GAP starts again.
function GI:_memo(idx)
    local t = now()
    local m = self._m
    if not m or m.idx ~= idx or (t - (m.last or t)) > GI.EPISODE_GAP then
        m = { idx = idx, at = t, main = rxpMain() }
        self._m = m
    else
        -- Ticks something else owned (a fight _doDefend took, a rest, a
        -- vendor errand) are not the episode's time.
        local gap = t - (m.last or t)
        if gap > GI.GAP_CREDIT then
            m.at = m.at + gap
            if m.targetAt then m.targetAt = m.targetAt + gap end
            if m.firedAt then m.firedAt = m.firedAt + gap end
            if m.lostAt then m.lostAt = m.lostAt + gap end
        end
    end
    m.last = t
    return m, t
end

function GI:Reset() self._m = nil end

-- Walk to the guide's point when it is far; true while walking.
local function walkToPoint(it, engine, reason, label)
    local wx, wy = tonumber(it.wx), tonumber(it.wy)
    if not (wx and wy and engine and engine._routeWalkTo) then return false end
    local r = tonumber(it.radius) or 10
    local d = distTo(wx, wy)
    if d and d <= r then return false end
    local ok, walking = pcall(engine._routeWalkTo, engine, wx, wy, r, reason, label)
    return ok and walking == true
end

-- ------------------------------------------------------------------ Wants --

function GI:Wants(it)
    if type(it) ~= "table" or not forever() then return false end
    if it.reason == "emote" then return true end
    if not named(it) and (GI.SERVICE_KEY[it.service or false] or tonumber(it.npcId)) then return true end
    if it.reason == "gossip" and (tonumber(it.pages) or 0) > 0 then return true end
    return false
end

-- ------------------------------------------------------------------ emote --

local function emoteTick(self, it, idx, engine, m, t)
    local token = type(it.emote) == "string" and it.emote:upper() or nil
    if not token or token == "" then return "pass", "the guide names no emote" end
    if engine and engine._yielding then
        -- A fight is not the episode's time.
        m.heldAt = m.heldAt or t
        return "running", ("holding /%s -- in combat"):format(token:lower())
    end
    if m.heldAt then
        local dt = t - m.heldAt
        m.at = m.at + dt
        if m.targetAt then m.targetAt = m.targetAt + dt end
        if m.firedAt then m.firedAt = m.firedAt + dt end
        if m.lostAt then m.lostAt = m.lostAt + dt end
        m.heldAt = nil
    end
    local who = named(it) or (it.npcId and ("npc " .. tostring(it.npcId))) or nil

    if m.firedAt then
        local main = rxpMain()
        if m.main ~= nil and main ~= nil and main ~= m.main then
            return "done", ("/%s %s -- RestedXP has moved on"):format(token:lower(),
                who and ("at " .. who) or "made")
        end
        -- RestedXP's own state decides when it reads: still waiting on the
        -- emote -> hold (a wrong-target press must not run the bot ahead of
        -- RXP), up to the episode's EMOTE_SECS; stopped waiting -> done.
        -- Unreadable -> the old settle (an emote cannot be read back).
        local waits = rxpWaits(idx, "emote")
        if waits == false then
            return "done", ("/%s %s -- RestedXP counted it"):format(token:lower(),
                who and ("at " .. who) or "made")
        end
        if waits == true then
            if (t - m.at) > GI.EMOTE_SECS then
                return "pass", ("/%s %s, but RestedXP still waits on the emote after %ds"):format(
                    token:lower(), who and ("at " .. who) or "made", GI.EMOTE_SECS)
            end
            return "running", ("waiting on RestedXP after /%s"):format(token:lower())
        end
        if (t - m.firedAt) >= GI.EMOTE_SETTLE then
            return "done", ("/%s %s (an emote cannot be read back; RestedXP judges it)"):format(
                token:lower(), who and ("at " .. who) or "made")
        end
        return "running", ("waiting on RestedXP after /%s"):format(token:lower())
    end
    if (t - m.at) > GI.EMOTE_SECS then
        return "pass", ("could not /%s %s in %ds"):format(token:lower(),
            who and ("at " .. who) or "here", GI.EMOTE_SECS)
    end

    local function press(target)
        pcall(function()
            local N = AA.Navigation
            if N and N.Stop then N:Stop() end
        end)
        pcall(function()
            local H = AA.Host
            -- Function object through Unlock, never the name ([CBAPI-16]); refuse when absent.
            if not (H and type(H.Unlock) == "function" and type(H.DoEmote) == "function") then
                log("Debug", "DoEmote refused: Unlock or Host.DoEmote is unavailable.")
                return
            end
            H.Unlock(H.DoEmote, token)
        end)
        m.firedAt = t
        log("Info", "route step %d: /%s%s, as the guide asks.", idx, token:lower(),
            target and (" at " .. target) or "")
        return "running", ("/%s"):format(token:lower())
    end

    -- An emote that names nobody: made where the guide's point is.
    if not who then
        if walkToPoint(it, engine, "walking to where the guide wants /" .. token:lower(), "the route") then
            return "running", "walking to where the guide wants /" .. token:lower()
        end
        return press(nil)
    end

    local u = findUnit(it, engine)
    local x, y, z
    if u then
        local ok, ux, uy, uz = pcall(function() return u.position() end)
        if ok then x, y, z = tonumber(unwrap(ux)), tonumber(unwrap(uy)), tonumber(unwrap(uz)) end
    end
    if not x then
        if walkToPoint(it, engine, "walking to " .. who, who) then
            m.lostAt = nil
            return "running", "walking to " .. who
        end
        m.lostAt = m.lostAt or t
        if (t - m.lostAt) >= GI.FIND_SECS then
            return "pass", ("%s is not where the guide puts them"):format(who)
        end
        return "running", "looking for " .. who
    end
    m.lostAt = nil
    local d = distTo(x, y)
    if d == nil then return "running", "reading where we are" end
    if d > GI.EMOTE_NEAR_YD then
        local walk = engine and engine._walk
        if type(walk) == "function" then
            local ok, walking, over = pcall(walk, x, y, z or 0, GI.EMOTE_NEAR_YD - 2, nil, who)
            if ok and not walking and over == "struck" then
                return "pass", ("%s cannot be reached"):format(who)
            end
        end
        m.targetAt = nil
        return "running", ("walking to %s for /%s"):format(who, token:lower())
    end
    if not m.targetAt then
        local ptr = engine and engine._ptrOf and engine._ptrOf(u) or nil
        local H = AA.Host
        if ptr ~= nil and H and type(H.Unlock) == "function" and type(H.TargetUnit) == "function" then
            pcall(H.Unlock, H.TargetUnit, ptr)
        end
        m.targetAt = t
        return "running", ("targeting %s for /%s"):format(who, token:lower())
    end
    if (t - m.targetAt) < GI.EMOTE_HOLD then
        return "running", ("waiting for RestedXP's own /%s"):format(token:lower())
    end
    return press(who)
end

-- ------------------------------------------------------------------ Begin --

function GI:Begin(it, idx, engine)
    if type(it) ~= "table" then return "pass", "no interaction" end
    local m, t = self:_memo(idx)
    if it.reason == "emote" then return emoteTick(self, it, idx, engine, m, t) end

    local who = named(it)
    if who then return "name", who end
    if m.name then return "name", m.name end

    local svc = GI.SERVICE_KEY[it.service or false]
    local word = (svc and GI.SERVICE_WORD[svc]) or ("npc " .. tostring(it.npcId))
    local u, how
    local id = tonumber(it.npcId)
    if id then
        u, how = unitById(engine, id), "by RestedXP's npc id"
    end
    if not u and svc then
        local OM = AA.ObjectManager
        if OM and OM.NearestService then
            local ok, o = pcall(function() return OM:NearestService(svc, GI.SERVICE_REACH) end)
            if ok and o then u, how = o, "by its title" end
        end
    end
    if not u and svc == "flightmaster" then
        u = GI._claimedFlightMaster(engine)
        if u then how = "by its claimed npc id" end
    end
    local name = u and nameOf(u) or nil
    if name then
        m.name = name
        log("Info", "route step %d: the guide names no %s -- %s, found %s.", idx,
            svc and word or "NPC", name, how or "here")
        return "name", name
    end
    if walkToPoint(it, engine, "walking to find the " .. word, "the " .. word) then
        m.lostAt = nil
        return "running", "walking to find the " .. word
    end
    -- A FLIGHT WITH NO POINT IS FLOWN FROM THE NEAREST KNOWN FLIGHT MASTER (issue
    -- #71, Westfall step 20: the guide's `fly Stormwind` names no NPC and no spot,
    -- the bot stood 640 yd from Thor, "no flight master found", and the guide's
    -- own hold kept the route there for ever). The guide says fly, so the bot
    -- goes to the nearest flight master the travel tables know and flies.
    if svc == "flightmaster" and not (tonumber(it.wx) and tonumber(it.wy)) then
        local fm = GI._knownFlightMaster(m, t)
        if fm then
            local d = distTo(fm.x, fm.y)
            if d and d > GI.FM_NEAR_YD and engine and engine._routeWalkTo then
                local label = fm.name or "the flight master"
                local ok, walking = pcall(engine._routeWalkTo, engine, fm.x, fm.y, GI.FM_NEAR_YD,
                    "walking to " .. label .. " for the guide's flight", label)
                if ok and walking == true then
                    m.lostAt = nil
                    if not m.fmSaid then
                        m.fmSaid = true
                        log("Info", "route step %d: the guide's flight names no flight master -- "
                            .. "walking to %s, the nearest one known (%.0f yd).", idx, label, d)
                    end
                    return "running", "walking to " .. label
                end
            end
        end
    end
    m.lostAt = m.lostAt or t
    if (t - m.lostAt) >= GI.FIND_SECS then
        return "pass", ("no %s found where the guide's step is"):format(word)
    end
    return "running", "looking for the " .. word
end

-- === A FLIGHT MASTER NO TITLE KEYWORD MATCHES (Droid, Moonglade, 2026-11-22) ===
-- Polestar step 7 g7 {t="fly", location="Rut'theran Village", node=27}: Sindrayl
-- <Hippogryph Master> stood 2 yd away, and "no flight master found where the
-- guide's step is" was said every ~90 s. OM:NearestService knows flight masters
-- by npc flags (no reader on this client) or by title ("flight master", "gryphon
-- master"), and "Hippogryph Master" is neither. The service claims
-- (aa/data/classic_beta/service_claims.lua, kind flightmaster) list Sindrayl by id
-- (10897): the nearest unit within SERVICE_REACH whose creature id is a claimed
-- flight master. The id set is built once the claims are loaded.
function GI._flightMasterIds()
    if GI._fmIds then return GI._fmIds end
    local set
    pcall(function()
        local D = AA.ServiceClaimsData
        local k = D and D.kinds and D.kinds.flightmaster
        for _, rows in pairs(type(k) == "table" and k or {}) do
            for _, r in ipairs(type(rows) == "table" and rows or {}) do
                local id = type(r) == "table" and tonumber(r[1]) or nil
                if id and id > 0 then set = set or {}; set[id] = true end
            end
        end
    end)
    GI._fmIds = set
    return set
end

function GI._claimedFlightMaster(engine)
    local set = GI._flightMasterIds()
    local OM = AA.ObjectManager
    if not (set and OM and OM.List and engine and engine._npcIdOf) then return nil end
    local best, bd
    pcall(function()
        local units = OM:List("units") or {}
        for i = 1, #units do
            local u = units[i]
            pcall(function()
                local id = engine._npcIdOf(unwrap(u.guid))
                local d = tonumber(unwrap(u.distance))
                if id and set[id] and d and d <= GI.SERVICE_REACH and (not bd or d < bd) then best, bd = u, d end
            end)
        end
    end)
    return best
end

-- The nearest flight master the travel tables know ({ x, y, name }), or nil.
-- Asked once per FM_ASK_SECS per episode (a miss is asked again later).
GI.FM_NEAR_YD, GI.FM_ASK_SECS = 10, 10
function GI._knownFlightMaster(m, t)
    if m.fm then return m.fm end
    if m.fmAskAt and (t - m.fmAskAt) < GI.FM_ASK_SECS then return nil end
    m.fmAskAt = t
    local T = AA.Travel
    if not (T and T.Resolve and T.Destinations) then return nil end
    local target
    pcall(function()
        for _, dest in ipairs(T:Destinations() or {}) do
            if dest.key == "flight" then target = T:Resolve(dest) break end
        end
    end)
    local x, y = type(target) == "table" and tonumber(target.x), type(target) == "table" and tonumber(target.y)
    if not (x and y) then return nil end
    m.fm = { x = x, y = y, name = (type(target.npcName) == "string" and target.npcName)
        or (type(target.name) == "string" and target.name) or nil }
    return m.fm
end

-- === THE FLIGHT ITSELF, WHEN NO GUIDE ADDON TAKES IT (#71) ===================
-- RestedXP presses the taxi node itself (its own automation, rxp_adapter.lua
-- interactFor). The other guide sources (Polestar, the hand guides -- a provider
-- with an `id`) do not, so with the flight master open the bot does: the taxi
-- option on the menu, then the node whose name holds the guide's location,
-- through Unlock, one press per FLY_GAP, at most FLY_TRIES. "done" once on the
-- flight. nil: not ours (RestedXP, or not a flight).
GI.FLY_GAP, GI.FLY_TRIES = 2.5, 12
function GI:_fly(it, ep, idx, t)
    local dest = type(it.fly) == "string" and it.fly or nil
    if not dest then return nil end
    local R = guide()
    if not (type(R) == "table" and R.id ~= nil) then return nil end
    local onT
    pcall(function() onT = unwrap(UnitOnTaxi("player")) end)
    if onT == true or onT == 1 then
        log("Info", "route step %d: on the flight to %s.", idx, dest)
        return "done"
    end
    if ep.flyAt and (t - ep.flyAt) < GI.FLY_GAP then return "paging" end
    ep.flyTries = (ep.flyTries or 0) + 1
    if ep.flyTries > GI.FLY_TRIES then return nil end
    ep.flyAt = t
    local n = 0
    pcall(function() n = tonumber(unwrap(NumTaxiNodes())) or 0 end)
    if n <= 0 then
        -- The menu first: its taxi option opens the map.
        local I = AA.Interact
        if I and I.PressGossip then pcall(I.PressGossip, "taxi") end
        return "paging"
    end
    local QO = AA.QuestObjectives
    local slot, ty, nm
    if QO and QO._findNode then
        pcall(function() slot, ty, nm = QO._findNode(dest, n) end)
    end
    if not slot then
        if ep.flyTries >= GI.FLY_TRIES then
            log("Warn", "Route step %d: no flight to '%s' is on the flight map (not discovered?).", idx, dest)
        end
        return "paging"
    end
    if ty ~= nil and ty ~= "REACHABLE" then return "paging" end
    pcall(function()
        local H = AA.Host
        if H and type(H.Unlock) == "function" and H.TakeTaxiNode then H.Unlock(H.TakeTaxiNode, slot) end
    end)
    log("Info", "route step %d: taking the guide's flight to %s.", idx, tostring(nm))
    return "paging"
end

-- ------------------------------------------------------------------- Page --

function GI:Page(it, ep, idx, engine, t)
    if type(it) ~= "table" or type(ep) ~= "table" then return nil end
    if type(it.fly) == "string" then
        local r = self:_fly(it, ep, idx, t or now())
        if r then return r end
    end
    local pages = tonumber(it.pages) or 0
    if it.reason ~= "gossip" or pages <= 0 then return nil end
    -- RXP's own count, read first: listed then not listed is "counted".
    local waits = rxpWaits(idx, "gossip")
    if waits == true then
        ep.giWas = true
    elseif waits == false and ep.giWas then
        return "done"
    end
    local cap = math.min(pages, GI.MAX_PAGES)
    if (ep.giPresses or 0) >= cap then
        ep.pressed = true
        return "paging"
    end
    if not (engine and engine._gossipOpen and engine._gossipPick and engine._gossipPress) then
        return nil
    end
    local okO, shown, opts = pcall(engine._gossipOpen)
    if not okO or shown ~= true or type(opts) ~= "table" or #opts == 0 then return "paging" end
    local parts = {}
    for i = 1, #opts do
        local nm
        pcall(function() nm = unwrap(opts[i].name) end)
        parts[i] = tostring(nm)
    end
    local sig = table.concat(parts, "|")
    if ep.giSig ~= sig then
        ep.giSig, ep.giAt = sig, t
        return "paging"
    end
    if (t - (ep.giAt or t)) < GI.PAGE_GAP then return "paging" end
    local npcG
    pcall(function() npcG = unwrap(UnitGUID and UnitGUID("npc")) end)
    local okP, i = pcall(engine._gossipPick, opts, it.gossipArgs, it.gossipIds,
        engine._npcIdOf and engine._npcIdOf(npcG) or nil, ep.giPresses or 0)
    if not (okP and i) then
        ep.giPresses, ep.pressed = cap, true
        log("Info", "route step %d: the menu has no option to page through -- leaving it.", idx)
        return "paging"
    end
    pcall(engine._gossipPress, opts, i)
    ep.giPresses = (ep.giPresses or 0) + 1
    ep.giSig, ep.giAt = nil, t
    -- Each page restarts the engine's after-the-interact wait, so a long
    -- conversation is not cut off part way (MAX_PAGES bounds it).
    ep.firedAt = t
    log("Info", "route step %d: gossip page %d of %d (option %d), as the guide counts them.",
        idx, ep.giPresses, pages, i)
    return "paging"
end

AA.GuideInteract = GI
return GI
