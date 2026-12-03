-- aa/systems/entitlements.lua -- AA.Entitlements, "may this item be listed/loaded".
--
-- Fetches the user's entitlements from the site, caches them per Discord
-- account, and ANSWERS. It never unloads anything itself: revocation of a SOLD
-- item takes effect at the next check (login / reload), never mid-session.
--
-- ONE EXCEPTION, the global MODULE KILL SWITCH. The same reply carries
-- `disabled = [{path, reason}]`: relative path prefixes (trailing "/" = folder)
-- or exact files an admin switched off on the site -- free modules included. A
-- non-admin is refused those at list/load (AllowsPath / ReasonFor), and a
-- module already running is stopped: this module only fires
-- MODULES_DISABLED_CHANGED, and the owners do the unloading
-- (ScriptManager:EnforceDisabled, RotationPrefs:EnforceDisabled). Admins are
-- exempt. A reply without a proper `disabled` table keeps the last known set.
-- Refresh repeats every ~300 s (+ up to 30 s jitter) while a session exists.
--
-- === A NIL ANSWER IS A QUESTION, NOT "NO" ===
--
-- A reply that is not a 200 with ok == true and a table `owned` (a 503, a
-- timeout, stale_session, malformed JSON) is "unknown". It keeps the last known
-- list untouched; it never means "owns nothing". With no cache at all, a SOLD
-- item is ALLOWED: the server already decided what was delivered to this
-- client, so the local check is a second lock, never the only one.
--
-- === CONTRACT ===
--
-- Allows(slug, status) ALWAYS returns a boolean and never throws. If the check
-- itself throws inside, the answer is TRUE (allow) with one Warn -- an
-- unreadable answer is a question, not a "no". (content_packs still treats a
-- throw or a non-true from its own call as deny.) With `status` omitted, the slug's
-- status is looked up in AA.Catalogue; an unknown slug is free.
local Host, AA = ...

local json = Host and Host.Utils and Host.Utils.JSON
local http = Host and Host.HTTP

local URL = "https://autoazeroth.com/api/marketplace/entitlements"

-- _isAdmin is INFORMATIONAL only (what the site last said). Dev/unlisted
-- decisions read AA.Admins:IsAdmin(), the server-authoritative bot login.
local E = { _owned = nil, _isAdmin = false, _asOf = nil, _user = nil, _pending = false }

-- Config splits its paths on ".", and a Discord name can contain one
-- ("babboon."). Every byte outside [a-z0-9-] becomes "_xx" (hex), so the account
-- is always exactly one path segment AND the mapping is collision-free
-- ("babboon." -> babboon_2e, "babboon_" -> babboon_5f).
local function cacheKey(name)
    if type(name) ~= "string" or name == "" then return nil end
    local k = name:lower():gsub("[^%w%-]", function(c) return string.format("_%02x", c:byte()) end)
    return "entitlements." .. k
end

local function currentName()
    local ok, n = pcall(function() return AA.Auth and AA.Auth:GetDiscordUsername() end)
    if ok and type(n) == "string" and n ~= "" then return n end
    return nil
end

-- Reload the cache when the account changed (or on first use). A different
-- account never sees another's list.
local function sync(self)
    local name = currentName()
    if name == self._user then return end
    self._user = name
    self._owned, self._isAdmin, self._asOf, self._disabled = nil, false, nil, nil
    local key = name and cacheKey(name)
    if not key then return end
    local ok, rec = pcall(function() return AA.Config:Get(key, nil) end)
    if ok and type(rec) == "table" then
        if type(rec.owned) == "table" then
            self._owned = rec.owned
            self._isAdmin = rec.isAdmin == true
            self._asOf = rec.asOf
        end
        if type(rec.disabled) == "table" then self._disabled = rec.disabled end
    end
end

-- The kill list as a set of paths (for the changed test) -- nil = unknown.
local function disabledKeys(list)
    if type(list) ~= "table" then return nil end
    local s = {}
    for _, d in ipairs(list) do
        if type(d) == "table" and type(d.path) == "string" then s[d.path] = d.reason or "" end
    end
    return s
end

local function sameSet(a, b)
    if a == nil or b == nil then return a == b end
    for k in pairs(a) do if not b[k] then return false end end
    for k in pairs(b) do if not a[k] then return false end end
    return true
end

function E:Known()
    sync(self)
    return self._owned ~= nil
end

-- Longest matching prefix of AA.Catalogue.items. `rel` may carry AA.ROOT.
-- nil = free engine code.
-- `rel` as the catalogue and the kill list spell it: AA.ROOT stripped,
-- backslashes to "/".
local function normPath(rel)
    rel = rel:gsub("\\", "/")
    local root = AA.ROOT
    if type(root) == "string" and root ~= "" then
        root = root:gsub("\\", "/")
        if rel:sub(1, #root) == root then rel = rel:sub(#root + 1) end
    end
    return rel
end

-- Kill-switch prefix or exact match, the same rule as the catalogue's.
local function pathHit(p, rel)
    if p:sub(-1) == "/" then return rel:sub(1, #p) == p end
    return rel == p
end

function E:StatusFor(rel)
    if type(rel) ~= "string" then return nil, nil end
    rel = normPath(rel)
    local items = AA.Catalogue and AA.Catalogue.items
    if type(items) ~= "table" then return nil, nil end
    local best
    for i = 1, #items do
        local it = items[i]
        local p = it.prefix
        if type(p) == "string" then
            local hit
            if p:sub(-1) == "/" then hit = rel:sub(1, #p) == p else hit = rel == p end
            if hit and (not best or #p > #best.prefix) then best = it end
        end
    end
    if not best then return nil, nil end
    return best.status, best.slug
end

local function statusOfSlug(slug)
    local items = AA.Catalogue and AA.Catalogue.items
    if type(items) ~= "table" then return nil end
    for i = 1, #items do
        if items[i].slug == slug then return items[i].status end
    end
    return nil
end

-- One Warn per session per entry point when a check throws, not one per call
-- (Discover asks for every file on every list rebuild).
local function warnThrow(self, what, err)
    self._threw = self._threw or {}
    if self._threw[what] then return end
    self._threw[what] = true
    pcall(function()
        AA.Log:Warn("Entitlements", "%s threw (%s), allowing it: an unreadable answer is not a no",
            what, tostring(err))
    end)
end

function E:Allows(slug, status)
    local ok, res = pcall(function()
        if status == nil then status = statusOfSlug(slug) end
        -- Deliberate: free, nil AND any status we do not recognise ALLOW. This
        -- is a second lock; an unknown future status must not hide delivered code.
        if status == nil or status == "free" then return true end
        if status == "dev" or status == "unlisted" then
            return AA.Admins ~= nil and AA.Admins:IsAdmin() == true
        end
        if status == "sold" then
            sync(self)
            if self._owned == nil then return true end
            if self._owned[slug] == true then return true end
            -- A server-confirmed admin may load every sold item (rollout R12:
            -- admins are granted all of them anyway). Without this the owner's
            -- dev client lost Arena, Islands, BGs, WQ, AH and Professions the
            -- moment the gate shipped, before the site had listings to grant
            -- (2026-10-29). Not a hole: the server never delivers a sold file
            -- to anyone who may not have it, so a non-admin has nothing to load.
            return AA.Admins ~= nil and AA.Admins:IsAdmin() == true
        end
        return true
    end)
    if ok then return res == true end
    -- The check itself broke: that is a question, not a "no" (see the header).
    -- Allow -- the server already chose what was delivered -- and say so once.
    warnThrow(self, "Allows", res)
    return true
end

-- STRICT ownership, for the one gate where "unknown" must DENY: arming the
-- customer MCP bridge (aa/systems/mcp_bridge.lua, plan C2), which hands
-- control of the client to a local process. Allows() is the wrong call there
-- on purpose -- it allows an unknown slug, no answer and its own throw.
--   true  = the last known list owns `slug`, or a server-confirmed admin
--           (the same admin rule Allows applies to a sold item)
--   false = a known list without it
--   nil   = no answer yet, or the check threw (a question, never a yes)
function E:Owns(slug)
    local ok, res = pcall(function()
        if type(slug) ~= "string" or slug == "" then return false end
        sync(self)
        if self._owned == nil then return nil end
        if self._owned[slug] == true then return true end
        return AA.Admins ~= nil and AA.Admins:IsAdmin() == true
    end)
    if ok then return res end
    return nil
end

-- The refusal messages, ONE spelling for every gate (scripts, plugins,
-- rotations). A dev/unlisted item is an admin gate, not a purchase.
E.NOT_OWNED  = "not owned -- buy it on the marketplace"
E.ADMIN_ONLY = "admin only -- this session is not an admin"
E.DISABLED   = "disabled by the administrators"

-- Kill switch: the site's reason (a string, "" when none) if `rel` is under a
-- disabled path AND this session is not an admin; nil otherwise. nil also for
-- an unknown list (a question, not a "no"). Never throws; a throw is nil.
function E:DisabledReason(rel)
    local ok, res = pcall(function()
        if type(rel) ~= "string" then return nil end
        sync(self)
        local list = self._disabled
        if type(list) ~= "table" or #list == 0 then return nil end
        rel = normPath(rel)
        local hit
        for _, d in ipairs(list) do
            if type(d) == "table" and type(d.path) == "string" and pathHit(d.path, rel) then
                hit = d.reason or ""
                break
            end
        end
        if hit == nil then return nil end
        if AA.Admins ~= nil and AA.Admins:IsAdmin() == true then return nil end
        return hit
    end)
    if ok then return res end
    warnThrow(self, "DisabledReason", res)
    return nil
end

function E:AllowsPath(rel)
    if self:DisabledReason(rel) ~= nil then return false end
    local status, slug = self:StatusFor(rel)
    return self:Allows(slug, status)
end

-- Why `rel` would be refused: DISABLED (+ the site's reason) for a killed
-- module, ADMIN_ONLY for dev/unlisted, NOT_OWNED otherwise. Only meaningful
-- after AllowsPath said false.
function E:ReasonFor(rel)
    local off = self:DisabledReason(rel)
    if off ~= nil then
        if off ~= "" then return self.DISABLED .. ": " .. off end
        return self.DISABLED
    end
    local ok, status = pcall(function() return (self:StatusFor(rel)) end)
    if ok and (status == "dev" or status == "unlisted") then return self.ADMIN_ONLY end
    return self.NOT_OWNED
end

-- THE rotation path, built in one place: a file inside the bundle folder, so
-- both a bundle prefix (".../arms/aa-pvp/") and a spec prefix (".../arms/")
-- match it. A spelling drift between call sites would silently allow or refuse.
function E:RotationPath(tier, class, spec, bundle)
    return (AA.ROOT or "") .. "aa/rotations/" .. tostring(tier) .. "/" .. tostring(class)
        .. "/" .. tostring(spec)
        .. ((bundle and bundle ~= "") and ("/" .. tostring(bundle)) or "") .. "/x.lua"
end

-- May this rotation be listed / loaded? -> boolean, reason|nil. Never throws;
-- an internal throw allows (true, nil) with one Warn, like Allows.
-- A free rotation (no catalogue prefix) is always true, reason nil.
function E:AllowsRotation(tier, class, spec, bundle)
    local ok, yes, why = pcall(function()
        local path = self:RotationPath(tier, class, spec, bundle)
        if self:AllowsPath(path) then return true, nil end
        return false, self:ReasonFor(path)
    end)
    if not ok then
        warnThrow(self, "AllowsRotation", yes)
        return true, nil
    end
    return yes == true, why
end

-- AA.Config is per character and only bound once the unit resolves; a write
-- before that lands in the "default" profile and is then replaced by Load() of
-- the real one. So: unbound -> hold in memory (_pending) and persist on
-- CONFIG_PROFILE_CHANGED.
local function persist(self)
    if not ((self._owned or self._disabled) and self._user) then return end
    local key = cacheKey(self._user)
    if not key then return end
    local c = AA.Config
    if c and type(c.BoundCharacter) == "function" and c:BoundCharacter() == nil then
        self._pending = true
        return
    end
    self._pending = false
    pcall(function()
        c:Set(key, { owned = self._owned, isAdmin = self._isAdmin, asOf = self._asOf,
            disabled = self._disabled })
    end)
end

local function finish(cb, ok)
    if type(cb) == "function" then pcall(cb, ok) end
end

-- === USAGE REPORT ========================================================
--
-- Every Refresh also tells the site WHICH modules this session has loaded, so the
-- admin view can count users per module. `loaded` = relative path prefixes in the
-- kill switch's own spelling (AA.ROOT stripped, "/" separators):
--   script file    aa/scripts/foo.lua
--   script/plugin  aa/scripts/foo/            (folder form, trailing "/")
--   rotation       aa/rotations/<tier>/<class>/<spec>/<bundle>/
--                  aa/rotations/<tier>/<class>/<spec>/        (a spec-level bundle)
-- The owners build them (ScriptManager:LoadedPaths, RotationPrefs:RunningPath)
-- from exactly what they hand AllowsPath. An EMPTY set is sent as `[]` so the
-- server clears this user; nil (a gatherer threw / is missing) OMITS the field --
-- an unreadable set is a question, not "nothing loaded". Max 50, sorted.
E.USAGE_CAP = 50

function E:LoadedPaths()
    local ok, res = pcall(function()
        local SM, RP = AA.ScriptManager, AA.RotationPrefs
        if not (SM and SM.LoadedPaths and RP and RP.RunningPath) then return nil end
        local list, seen = {}, {}
        local function add(p)
            if type(p) ~= "string" or p == "" then return end
            p = normPath(p)
            if not seen[p] then seen[p] = true; list[#list + 1] = p end
        end
        for _, p in ipairs(SM:LoadedPaths() or {}) do add(p) end
        add(RP:RunningPath())
        table.sort(list)
        while #list > E.USAGE_CAP do list[#list] = nil end
        return list
    end)
    if ok and type(res) == "table" then return res end
    if not ok then warnThrow(self, "LoadedPaths", res) end
    return nil
end

-- The request body. A Lua encoder may print an empty table as {}, which is not a
-- list: splice the literal `[]` in instead of trusting it.
-- The game flavour rides along so the site can apply a disable to ONE flavour.
-- An unreadable flavour is simply left out (the site then applies only the
-- all-flavour disables): nil is a question, not a "retail".
local function flavourName()
    local ok, f = pcall(function() return AA.Flavour and AA.Flavour:Get() end)
    if ok and type(f) == "string" and f ~= "" then return f end
    return nil
end

local function usageBody(self, token)
    local loaded = self:LoadedPaths()
    local flavour = flavourName()
    if loaded and #loaded > 0 then
        self._sentSig = table.concat(loaded, "|")
        return json.encode({ sessionToken = token, flavour = flavour, loaded = loaded })
    end
    local base = json.encode({ sessionToken = token, flavour = flavour })
    if loaded and type(base) == "string" and base:sub(-1) == "}" then
        self._sentSig = ""
        return base:sub(1, -2) .. ',"loaded":[]}'
    end
    return base
end

-- Module loaded/unloaded: one EXTRA refresh, debounced to USAGE_DEBOUNCE seconds
-- (a single pending timer, never stacked), so the count is current without
-- waiting for the poll -- and only when the loaded set differs from what the
-- last request carried, which keeps well inside the site's per-session limit.
E.USAGE_DEBOUNCE = 20
function E:NoteUsageChange()
    if self._usagePending or not (C_Timer and C_Timer.After) then return end
    self._usagePending = true
    C_Timer.After(E.USAGE_DEBOUNCE, function()
        self._usagePending = false
        pcall(function()
            local token = AA.Auth and AA.Auth:GetSessionToken()
            if not (token and token ~= "") then return end
            local cur = self:LoadedPaths()
            if cur == nil or table.concat(cur, "|") == self._sentSig then return end
            self:Refresh()
        end)
    end)
end

function E:Refresh(cb)
    sync(self)
    local token = AA.Auth and AA.Auth:GetSessionToken()
    if not (http and json and token and token ~= "") then
        return finish(cb, false)
    end
    local asked = self._user
    local posted, perr = pcall(function()
        local body = usageBody(self, token)
        http:POST(URL, body, function(status, data)
            local why
            local okDec, resp = pcall(json.decode, data or "")
            if status ~= 200 then
                why = "status " .. tostring(status)
            elseif not okDec or type(resp) ~= "table" then
                why = "malformed response"
            elseif resp.ok ~= true then
                why = tostring(resp.reason or "not ok")
            elseif type(resp.owned) ~= "table" then
                why = "no owned list"
            end
            if why then
                AA.Log:Warn("Entitlements", "refresh failed (%s), keeping the last known list", why)
                return finish(cb, false)
            end

            local owned = {}
            for _, s in ipairs(resp.owned) do
                if type(s) == "string" then owned[s] = true end
            end
            -- The account may have changed while the request was in flight (any
            -- Allows/Known call in between re-syncs self._user). Drop a reply
            -- that belongs to someone else.
            if currentName() ~= asked or self._user ~= asked then
                AA.Log:Warn("Entitlements", "refresh dropped (%s), keeping the last known list", "account changed in flight")
                return finish(cb, false)
            end
            local changed = not sameSet(self._owned, owned)
            self._owned = owned
            self._isAdmin = resp.isAdmin == true
            self._asOf = resp.asOf
            -- Kill list: ONLY a proper table replaces it. Absent / not a table
            -- is "unknown" and leaves the last known set alone.
            local offChanged = false
            if type(resp.disabled) == "table" then
                local list = {}
                for _, d in ipairs(resp.disabled) do
                    if type(d) == "string" and d ~= "" then
                        list[#list + 1] = { path = normPath(d), reason = "" }
                    elseif type(d) == "table" and type(d.path) == "string" and d.path ~= "" then
                        list[#list + 1] = { path = normPath(d.path),
                            reason = type(d.reason) == "string" and d.reason or "" }
                    end
                end
                -- No known list yet and an empty reply is no change.
                local old, new = disabledKeys(self._disabled) or {}, disabledKeys(list)
                offChanged = not sameSet(old, new)
                if not offChanged and old and new then
                    for k, v in pairs(new) do if old[k] ~= v then offChanged = true end end
                end
                self._disabled = list
            end
            persist(self)
            local n = 0
            for _ in pairs(owned) do n = n + 1 end
            AA.Log:Debug("Entitlements", "%d owned, admin=%s, %d disabled", n, tostring(self._isAdmin),
                self._disabled and #self._disabled or 0)
            if (changed or offChanged) and AA.Events then
                pcall(function() AA.Events:Fire("SCRIPT_LIST_CHANGED") end)
                pcall(function() AA.Events:Fire("ROTATION_LIST_CHANGED") end)
                pcall(function() AA.Events:Fire("ENTITLEMENTS_CHANGED") end)
            end
            -- Enforcement (the owners unload): on a change, and once after the
            -- first good reply of the session so a list restored from the cache
            -- also reaches something loaded before this reply.
            if AA.Events and (offChanged or (not self._enforced and self._disabled and #self._disabled > 0)) then
                self._enforced = true
                pcall(function() AA.Events:Fire("MODULES_DISABLED_CHANGED") end)
            end
            finish(cb, true)
        end)
    end)
    if not posted then
        AA.Log:Warn("Entitlements", "refresh failed (%s), keeping the last known list", tostring(perr))
        finish(cb, false)
    end
end

-- Refresh on LOGIN_SUCCESS, and once 2 s after an auto-login (which never fires
-- LOGIN_SUCCESS) -- the ScriptManager:Init pattern.
E.POLL_SECONDS, E.POLL_JITTER = 300, 30

-- ONE repeating chain (guarded), jittered so a fleet does not stampede. The
-- next tick is scheduled BEFORE the work, from a fixed interval, so a failed
-- refresh never shortens it. No session token: that tick is skipped.
function E:StartPolling()
    if self._polling or not (C_Timer and C_Timer.After) then return end
    self._polling = true
    local function tick()
        local d = E.POLL_SECONDS + math.random() * E.POLL_JITTER
        C_Timer.After(d, tick)
        pcall(function()
            local token = AA.Auth and AA.Auth:GetSessionToken()
            if token and token ~= "" then E:Refresh() end
        end)
    end
    C_Timer.After(E.POLL_SECONDS + math.random() * E.POLL_JITTER, tick)
end

function E:Init()
    local function go()
        pcall(function() E:Refresh() end)
        pcall(function() E:StartPolling() end)
    end
    local function schedule()
        if C_Timer and C_Timer.After then C_Timer.After(2.0, go) else go() end
    end
    AA.Events:On("LOGIN_SUCCESS", go)
    AA.Events:On("CONFIG_PROFILE_CHANGED", function()
        if E._pending then persist(E) end
    end)
    for _, ev in ipairs({ "SCRIPT_LOADED", "SCRIPT_UNLOADED", "ROTATION_PREFS_CHANGED" }) do
        AA.Events:On(ev, function() pcall(function() E:NoteUsageChange() end) end)
    end
    if AA.Auth and AA.Auth:IsAuthenticated() then schedule() end
end

AA.Entitlements = E
return E
