-- aa/systems/guide_source.lua
-- AA.GuideSource: which installed leveling-guide addon the quester follows.
--
-- A PROVIDER is a table exposing the reader surface the quest engine already
-- calls on AA.RXP (Available, GuideInfo, StepCount, Step, Steps, MainIndex,
-- ActiveIndex, IsActive, IsBehind, WaitingOn, Position, StepAction, Names,
-- LiveReaders, ...) plus identity:
--   id         stored config value (neutral: "rxp", "alt_a", "zygor")
--   label      user-facing, neutral (never the source addon's own name for alt_a)
--   flavours   list of flavour strings it may run on (nil = any)
--   autoEligible  may "auto" pick it (default true)
--   Detect()   -> installed(bool), version   (cheap, no side effects)
--   OnActivate() optional, called once each time it becomes the active source
--   reader     optional: the table consumers should be handed instead of the
--              provider itself (RXP hands out AA.RXP, so the default is
--              byte-identical to today)
--
-- Active() NEVER returns nil. A selected source that is absent yields an INERT
-- provider (Available() == false, why) so the engine takes its existing
-- quest-log path; it never silently switches to another source. Nil is a
-- question: an unreadable flavour or detect never selects a different source.
--
-- Consumers bind AA.Guide() (bottom of file), never AA.RXP directly.
local Host, AA = ...

local GS = { name = "GuideSource" }
local LOG = "GuideSource"

local ORDER = { "rxp", "alt_a", "zygor" } -- auto preference after AUTO_FIRST
local AUTO_FIRST = "alt_a"                -- Polestar: Auto always takes it when installed

local providers, byId = {}, {}
local listeners = {}
local lastId

local function log(level, fmt, ...)
    local L = AA.Log
    if L and L[level] then pcall(L[level], L, LOG, fmt, ...) end
end

local function flavour()
    local f
    pcall(function() f = AA.Flavour and AA.Flavour:Get() end)
    return type(f) == "string" and f or nil
end

local function flavourAllowed(p)
    if p.flavours == nil then return true end
    local f = flavour()
    if not f then return false end -- unreadable: do not enable a flavour-gated source
    for _, x in ipairs(p.flavours) do if x == f then return true end end
    return false
end

-- === INERT PROVIDER ======================================================
local function newInert(why)
    local I = { id = "none", label = "none", inert = true, why = why }
    function I.Detect() return false end
    function I:Available() return false, why end
    function I:GuideInfo() return nil, why end
    function I.RawGuide() return nil, why end
    function I:StepCount() return 0 end
    function I:Step() return nil end
    function I:Steps() return {} end
    function I:MainIndex() return nil end
    function I:ActiveIndex() return nil end
    function I:IsActive() return nil end
    function I:IsBehind() return false end
    function I:WaitingOn() return nil end
    function I:Position() return nil end
    function I:Automation() return nil end
    function I:QuestObjects() return nil end
    function I.StepAction() return nil end
    function I.Names() return nil end
    function I.First() return nil end
    function I.Describe() return nil end
    -- RXP-only extras some consumers call (all guarded there; no-ops here).
    I.DESTROY_DENY = {}
    function I.IsBuyStep() return false end
    function I.UnknownSummaryText() return nil end
    function I.LastResurrectAt() return nil end
    function I.NormaliseStep() return nil end
    function I.ServiceSteps() return {} end
    function I.CleanText(s) return s end
    function I.Init() end
    function I:CurrentIndex() return nil end
    function I.LiveReaders()
        local R = AA.RXP
        if R and R.LiveReaders then return R.LiveReaders() end
        return nil
    end
    return I
end

-- === REGISTRY ============================================================
function GS:Register(p)
    if type(p) ~= "table" or type(p.id) ~= "string" or p.id == "" then return false end
    if byId[p.id] then
        for i, q in ipairs(providers) do if q.id == p.id then providers[i] = p end end
    else
        providers[#providers + 1] = p
    end
    byId[p.id] = p
    return true
end

function GS:Get(id) return byId[id] end

local function detect(p)
    local ok, inst, ver = pcall(p.Detect or function() return false end)
    if not ok then return false end
    return inst and true or false, ver
end

local function available(p)
    local target = p.reader or p
    if not target.Available then return false, "unsupported" end
    local ok, a, why = pcall(target.Available, target)
    if not ok then return false, "read failed" end
    return a and true or false, why
end

function GS:List()
    local out = {}
    for _, p in ipairs(providers) do
        if flavourAllowed(p) then
            local inst = detect(p)
            local ready = inst and available(p) or false
            out[#out + 1] = { id = p.id, label = p.label, installed = inst, ready = ready }
        end
    end
    return out
end

function GS:Selected()
    local v
    pcall(function() v = AA.Config and AA.Config:Get("quest.guide_source", "auto") end)
    if type(v) ~= "string" then return "auto" end
    v = v:lower()
    if v == "auto" or byId[v] then return v end
    return "auto"
end

function GS:OnChange(fn)
    if type(fn) == "function" then listeners[#listeners + 1] = fn end
end

local function rxpProvider() return byId.rxp end

-- Resolve to (provider, why, selectedId).
local function resolve()
    local sel = GS:Selected()
    if flavour() == "retail" then return rxpProvider(), nil, sel end
    if sel == "auto" then
        -- POLESTAR FIRST, ALWAYS (owner 2026-11-20): installed = it is the
        -- guide, ready or not. Not ready says why (the engine's quest-log path
        -- with a reason) instead of handing Auto to RestedXP with no guide
        -- loaded, which read as "random quests".
        local ps = byId[AUTO_FIRST]
        if ps and flavourAllowed(ps) and ps.autoEligible ~= false and detect(ps) then
            local ok, why = available(ps)
            if ok then return ps, nil, sel end
            return nil, why or "no guide loaded", sel
        end
        for _, id in ipairs(ORDER) do
            local p = byId[id]
            if p and flavourAllowed(p) and p.autoEligible ~= false and detect(p) and available(p) then
                return p, nil, sel
            end
        end
        return rxpProvider(), nil, sel
    end
    local p = byId[sel]
    if not p or not flavourAllowed(p) then return nil, "this guide source is not supported here", sel end
    if not detect(p) then return nil, "not installed", sel end
    local ok, why = available(p)
    if not ok then return nil, why or "no guide loaded", sel end
    return p, nil, sel
end

function GS:Active()
    local p, why = resolve()
    local id = p and p.id or "none"
    if id ~= lastId then
        local prev = lastId
        lastId = id
        if prev ~= nil then
            log("Info", "guide source: %s", p and tostring(p.label) or "none available")
            if p and p.OnActivate then pcall(p.OnActivate, p) end
            for _, fn in ipairs(listeners) do pcall(fn, id, prev) end
        elseif p and p.OnActivate then
            pcall(p.OnActivate, p)
        end
    end
    if p and (p.reader or p.Step) then return p.reader or p end
    return newInert(why or "no guide source")
end

function GS:Status()
    local p, why, sel = resolve()
    local sp = byId[sel]
    local installed
    if sel == "auto" then installed = p ~= nil and detect(p)
    else installed = sp ~= nil and detect(sp) end
    return { selected = sel, active = p and p.id or nil, label = p and p.label or nil,
             installed = installed, why = why }
end

-- Test/reset hook (offline tests only).
function GS._Reset()
    providers, byId, listeners, lastId = {}, {}, {}, nil
end

-- === BUILT-IN: RXP, wrapping the existing reader unchanged ===============
-- Registered here (after rxp_adapter in the load order) so rxp_adapter.lua
-- needs no edit. Active() hands out AA.RXP itself, so a consumer switched to
-- the registry later sees exactly today's table.
function GS._RegisterBuiltins()
    GS:Register({
        id = "rxp", label = "RestedXP",
        Detect = function() return type(RXP) == "table" end,
        reader = nil, -- bound lazily below: AA.RXP may load after this file
    })
    -- If AA.RXP appears later, resolve it on first use.
    setmetatable(byId.rxp, { __index = function(t, k)
        if k == "reader" then return AA.RXP end
    end })
end
GS._RegisterBuiltins()

AA.GuideSource = GS

-- === AA.Guide(): the accessor every consumer binds ========================
-- Returns the active reader table, NEVER nil. Selection 'rxp' (or retail, or
-- nothing usable but not an explicit alt) hands back AA.RXP itself, so the
-- RestedXP path is byte-identical; an unavailable selected alt, or a missing
-- AA.RXP, yields the INERT provider (Available() == false).
-- The resolution is cached ~0.5 s; it is dropped at once when the stored
-- quest.guide_source value, or the AA.RXP table, changes (compared per call).
local CACHE_TTL = 0.5
local cache = { reader = nil, at = nil, sel = nil, rxp = nil }

local function now()
    local t
    if type(GetTime) == "function" then
        local ok, v = pcall(GetTime)
        if ok and type(v) == "number" then t = v end
    end
    return t or os.clock()
end

local function rawSelection()
    local v
    pcall(function() v = AA.Config and AA.Config:Get("quest.guide_source", "auto") end)
    return v
end

function GS._ResetCache() cache.reader, cache.at, cache.sel, cache.rxp = nil, nil, nil, nil end

function AA.Guide()
    local sel, rxp, t = rawSelection(), AA.RXP, now()
    local c = cache
    if c.reader and c.sel == sel and c.rxp == rxp and c.at and t >= c.at and t - c.at < CACHE_TTL then
        return c.reader
    end
    local ok, r = pcall(GS.Active, GS)
    if not (ok and type(r) == "table") then r = newInert("guide source unreadable") end
    c.reader, c.at, c.sel, c.rxp = r, t, sel, rxp
    return r
end

return GS
