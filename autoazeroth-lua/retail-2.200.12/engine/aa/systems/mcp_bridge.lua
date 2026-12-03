-- aa/systems/mcp_bridge.lua -- AA.McpBridge, the CUSTOMER-SAFE local bridge.
--
-- The bot side of the customer MCP (docs/superpowers/plans/2026-11-03-
-- customer-mcp.md, contract C2). A companion app on the customer's PC (the
-- aa-mcp process) drives the bot through a FIXED command table: every command
-- is a named, argument-checked function returning plain JSON. There is NO
-- arbitrary Lua here, ever -- that is aa/core/agent.lua, which is dev only and
-- never shipped. An arbitrary-code path would make dumping the engine trivial
-- and turn any prompt injection (in-game chat, mail, a web page the model
-- read) into code on the customer's PC.
--
-- === THE WIRE (C2) =======================================================
--
--   <bot root>/mcp/READY          bot writes on arm, deletes on disarm:
--                                 {"proto":1,"flavour":"retail","version":"2.199.2"}
--   <bot root>/mcp/request.json   app writes request.tmp, then RENAMES it here:
--                                 {"id":"<uuid>","cmd":"<name>","args":{...}}
--   <bot root>/mcp/response.json  bot writes:
--                                 {"id":"<same>","ok":true,"result":<any>}
--                                 {"id":"<same>","ok":false,"error":"<text>"}
--
-- The bot root is AA.ROOT (the folder holding aa/, config/, logs/).
--
-- ONE DEVIATION, FORCED: the bot cannot rename. RenameFile is Daemonic-only
-- (MD/03-api/unlocker-apis.md, the Filesystem row) and NilName -- the only
-- unlocker AA ships on -- has no rename, move or copy. So response.json is
-- written DIRECTLY with one WriteFile, never through response.tmp. The app
-- therefore treats a response.json that does not parse, or whose id is not
-- the one it sent, as "not yet" and reads again until its 10 s timeout. The
-- REQUEST side keeps the rename (the app can do it), so the bot never reads a
-- half-written request.
--
-- === NO DIRECTORY LISTING, EVER ==========================================
--
-- A periodic ListFiles crashed the client inside the unlocker's directory
-- query (18 access violations, 2026-09-26 .. 10-06; aa/core/agent.lua,
-- PROTOCOL 3). This file only ever calls FileExists / ReadFile / WriteFile /
-- DeleteFile on the fixed names above. The commands that list scripts or
-- rotations go through ScriptManager:Discover / the Rotations panel, which DO
-- list folders -- exactly as the UI does on a click -- so they are cached and
-- rate-limited (LIST_TTL, LIST_GAP) and a model asking in a loop cannot turn
-- them into a timer.
--
-- === ARMING: THE ONE PLACE "UNKNOWN" DENIES ==============================
--
-- Everywhere else in AA an unreadable answer is a question, not a no. Here it
-- is a NO, deliberately (C2): arming exposes control of the client to a local
-- process, so the bridge is armed only when
--   * the user is logged in to AA (AA.Auth:IsAuthenticated() == true with a
--     session token), AND
--   * AA.Entitlements:Owns("mcp-addon") == true -- a KNOWN list that has it
--     (or a server-confirmed admin, the rule every sold item follows).
-- No answer yet (nil) leaves the bridge disarmed. Re-checked every RECHECK
-- seconds and on LOGIN_SUCCESS / ENTITLEMENTS_CHANGED / SESSION_EXPIRED /
-- SESSION_DISCONNECTED, and again before every single request.
--
-- === THE SWITCHBOARD (the mcp-addon plugin, 2026-11-03) ===================
--
-- aa/scripts/mcp-addon/ is the user-facing side: an Enabled switch and one
-- switch per ACTION GROUP, stored in AA.Config (per character):
--   mcp.enabled          false = never arm; switching it off disarms AT ONCE
--                        (READY removed, poller stopped) via B:SetEnabled
--   mcp.allow.<group>    false = the group's commands answer
--                        {ok:false, error:"disabled in the MCP plugin settings"}
-- Groups (B.GROUPS): control = start_bot, stop_bot; selection =
-- select_script, select_rotation; travel = go_to. Every other command is
-- READ-ONLY and always allowed. Only an explicit `false` switches anything
-- off: an absent or unreadable value is the default (ON) -- a nil is a
-- question, never "off". That does not loosen the arming rule above: ON still
-- needs a known ownership of mcp-addon. The bridge stays here in core; the
-- plugin only writes these keys and reads B:Status() for its panel.
--
-- === FAILURE IS AN ANSWER, NEVER A BROKEN POLLER =========================
--
-- Every command runs under pcall. A throw becomes {ok:false, error}; a bad
-- request becomes {ok:false, error}; the poller itself is pcall'd by its
-- ticker. Nothing a request contains can stop the next one being served.
local Host, AA = ...

local B = {
    _armed = false, _inited = false, _poller = nil, _served = 0,
    _cache = {}, _lastListAt = nil,
    _lastCmd = nil, _lastAt = nil, _lastOk = nil, _reason = "unknown",
}

-- Action groups the plugin can switch off. A command NOT listed here is
-- read-only and always allowed (auth, bot_state, character, bot_log,
-- list_scripts, list_rotations).
B.GROUPS = {
    start_bot = "control", stop_bot = "control",
    select_script = "selection", select_rotation = "selection",
    go_to = "travel",
}
B.GROUP_NAMES = { "control", "selection", "travel" }
B.DISABLED_ERROR = "disabled in the MCP plugin settings"
B.CFG_ENABLED = "mcp.enabled"
B.CFG_ALLOW = "mcp.allow."

-- Why the bridge is not armed. nil reason = armed (or about to be).
B.REASON_TEXT = {
    off           = "switched off in the MCP plugin",
    not_logged_in = "not logged in to AutoAzeroth",
    not_owned     = "the MCP add-on is not owned on this account",
    unknown       = "ownership not known yet -- waiting for the marketplace answer",
    pending       = "arming on the next check",
}

B.SLUG       = "mcp-addon"
B.PROTO      = 1
B.POLL       = 0.25   -- seconds between request polls, while ARMED only
B.RECHECK    = 5      -- seconds between arming re-checks
B.LIST_TTL   = 10     -- a list_* answer is reused for this long
B.LIST_GAP   = 5      -- at most one folder-listing command per this many seconds
B.MAX_REQ    = 65536  -- bytes; a request is a few hundred
B.LOG_MAX    = 200    -- bot_log lines cap (C2)
B.MSG_MAX    = 2000   -- one log message, chars

-- Log systems that carry CHAT TEXT. C2: chat messages are never included in
-- bot_log. ArenaCallout logs what a party member SAID; Notifications formats
-- whispers for the webhook.
B.CHAT_SYSTEMS = { arenacallout = true, notifications = true, chat = true }

local DIR = (AA.ROOT or "") .. "mcp"
B.DIR      = DIR
B.READY    = DIR .. "/READY"
B.REQUEST  = DIR .. "/request.json"
B.RESPONSE = DIR .. "/response.json"

-- ===================================================================
-- Natives. The host proxy (AA.Host) first, then
-- the chunk env the payload saved as Host.ChunkEnv (where NilName's own
-- natives can live -- see Auth.WowAccount).
-- ===================================================================
local function native(name)
    local f = AA and AA.Host and AA.Host[name]
    if f == nil and Host and Host.ChunkEnv then
        pcall(function() f = Host.ChunkEnv[name] end)
    end
    -- The loader hands the secret-value natives (and a few others) down on
    -- AA.Native rather than putting them on the real _G.
    if f == nil and AA and AA.Native then
        pcall(function() f = AA.Native[name] end)
    end
    return f
end
B._native = native

local function now()
    local t = native("GetTime")
    local ok, v = pcall(t)
    if ok and type(v) == "number" then return v end
    return 0
end

local function fileExists(path)
    local f = native("FileExists")
    if type(f) ~= "function" then return false end
    local ok, v = pcall(f, path)
    return ok and v and true or false
end

local function readFile(path)
    local f = native("ReadFile")
    if type(f) ~= "function" then return nil end
    local ok, v = pcall(f, path)
    if ok and type(v) == "string" then return v end
    return nil
end

local function writeFile(path, text)
    local f = native("WriteFile")
    if type(f) ~= "function" then return false end
    return (pcall(f, path, text, false))
end

local function deleteFile(path)
    local f = native("DeleteFile")
    if type(f) ~= "function" then return end
    pcall(f, path)
end

-- WriteFile does not create parents; AA.EnsureDir is the published helper
-- (aa/core/logging.lua), CreateDirectory the fallback, as agent.lua does.
local function ensureDir(dir)
    if AA.EnsureDir and pcall(AA.EnsureDir, dir) then return end
    local cd = native("CreateDirectory")
    if type(cd) == "function" then pcall(cd, dir) end
end

local function log(level, fmt, ...)
    local args = { ... }
    pcall(function() AA.Log[level](AA.Log, "McpBridge", fmt, unpack(args)) end)
end

-- ===================================================================
-- JSON. Our own, both ways, so the wire is exactly what C2 says on every
-- client: an empty list is [] (not {}), a missing value is null, and the
-- output is pure ASCII (non-ASCII is \u-escaped from UTF-8, bad bytes become
-- U+FFFD) whatever the unlocker's encoder would have done.
-- ===================================================================
local ARRAY_MT = {}
local NULL = setmetatable({}, { __tostring = function() return "null" end })
B.NULL = NULL

local function arr(t)
    return setmetatable(t or {}, ARRAY_MT)
end
B.Array = arr

local function hex4(n) return string.format("\\u%04x", n) end

-- Bytes >= 0x80 as UTF-8 -> \uXXXX (surrogate pairs above the BMP).
local function escapeUtf8(s, i)
    local c = s:byte(i)
    local need, cp
    if c >= 0xF0 and c <= 0xF4 then need, cp = 3, c - 0xF0
    elseif c >= 0xE0 then need, cp = 2, c - 0xE0
    elseif c >= 0xC2 and c <= 0xDF then need, cp = 1, c - 0xC0
    else return "\\ufffd", i + 1 end
    for k = 1, need do
        local b = s:byte(i + k)
        if not b or b < 0x80 or b > 0xBF then return "\\ufffd", i + 1 end
        cp = cp * 64 + (b - 0x80)
    end
    if cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then return "\\ufffd", i + need + 1 end
    if cp >= 0x10000 then
        local v = cp - 0x10000
        return hex4(0xD800 + math.floor(v / 1024)) .. hex4(0xDC00 + v % 1024), i + need + 1
    end
    return hex4(cp), i + need + 1
end

local SIMPLE_ESC = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function encodeString(s)
    if not s:find('[%c"\\\128-\255]') then return '"' .. s .. '"' end
    local out, i, n = {}, 1, #s
    while i <= n do
        local ch = s:sub(i, i)
        local c = ch:byte()
        if SIMPLE_ESC[ch] then
            out[#out + 1] = SIMPLE_ESC[ch]; i = i + 1
        elseif c < 0x20 or c == 0x7F then
            out[#out + 1] = hex4(c); i = i + 1
        elseif c >= 0x80 then
            local e, nxt = escapeUtf8(s, i)
            out[#out + 1] = e; i = nxt
        else
            out[#out + 1] = ch; i = i + 1
        end
    end
    return '"' .. table.concat(out) .. '"'
end

local function encodeNumber(v)
    if v ~= v or v == math.huge or v == -math.huge then return "null" end
    if v == math.floor(v) and v > -1e15 and v < 1e15 then return string.format("%d", v) end
    return string.format("%.14g", v)
end

local encodeValue

local function isArray(t)
    if getmetatable(t) == ARRAY_MT then return true end
    local n = #t
    if n == 0 then return false end
    local count = 0
    for _ in pairs(t) do count = count + 1 end
    return count == n
end

local function encodeTable(t, depth)
    if depth > 12 then error("JSON nesting too deep") end
    local parts = {}
    if isArray(t) then
        for i = 1, #t do parts[i] = encodeValue(t[i], depth + 1) end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    for i = 1, #keys do
        local k = keys[i]
        local v = t[k]
        if v == nil then v = t[tonumber(k)] end
        parts[i] = encodeString(k) .. ":" .. encodeValue(v, depth + 1)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

encodeValue = function(v, depth)
    if v == nil or v == NULL then return "null" end
    local t = type(v)
    if t == "string" then return encodeString(v) end
    if t == "number" then return encodeNumber(v) end
    if t == "boolean" then return v and "true" or "false" end
    if t == "table" then return encodeTable(v, depth or 0) end
    error("cannot encode a " .. t)
end

function B.Encode(v) return encodeValue(v, 0) end

-- Decoder: a plain recursive descent. null decodes to nil (an absent arg).
local decodeValue

local function skipWs(s, i)
    local _, e = s:find("^[ \t\r\n]*", i)
    return e + 1
end

local function decodeError(i, what) error(string.format("bad JSON at %d: %s", i, what), 0) end

local function utf8char(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
    end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
    end
    return string.char(0xF0 + math.floor(cp / 262144), 0x80 + math.floor(cp / 4096) % 64,
        0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
end

local UNESC = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }

local function decodeString(s, i)
    local out, j = {}, i + 1
    while true do
        local c = s:sub(j, j)
        if c == "" then decodeError(j, "unterminated string") end
        if c == '"' then return table.concat(out), j + 1 end
        if c == "\\" then
            local e = s:sub(j + 1, j + 1)
            if UNESC[e] then
                out[#out + 1] = UNESC[e]; j = j + 2
            elseif e == "u" then
                local h = s:sub(j + 2, j + 5)
                if not h:match("^%x%x%x%x$") then decodeError(j, "bad \\u escape") end
                local cp = tonumber(h, 16)
                j = j + 6
                if cp >= 0xD800 and cp <= 0xDBFF and s:sub(j, j + 1) == "\\u" then
                    local lo = tonumber(s:sub(j + 2, j + 5), 16)
                    if lo and lo >= 0xDC00 and lo <= 0xDFFF then
                        cp = 0x10000 + (cp - 0xD800) * 1024 + (lo - 0xDC00)
                        j = j + 6
                    end
                end
                out[#out + 1] = utf8char(cp)
            else
                decodeError(j, "bad escape")
            end
        else
            local stop = s:find('["\\]', j)
            if not stop then decodeError(j, "unterminated string") end
            out[#out + 1] = s:sub(j, stop - 1)
            j = stop
        end
    end
end

local function decodeArray(s, i, depth)
    local out, n = {}, 0
    i = skipWs(s, i + 1)
    if s:sub(i, i) == "]" then return arr(out), i + 1 end
    while true do
        local v
        v, i = decodeValue(s, i, depth + 1)
        n = n + 1
        out[n] = v
        i = skipWs(s, i)
        local c = s:sub(i, i)
        if c == "]" then return arr(out), i + 1 end
        if c ~= "," then decodeError(i, "expected , or ]") end
        i = skipWs(s, i + 1)
    end
end

local function decodeObject(s, i, depth)
    local out = {}
    i = skipWs(s, i + 1)
    if s:sub(i, i) == "}" then return out, i + 1 end
    while true do
        if s:sub(i, i) ~= '"' then decodeError(i, "expected a key") end
        local k
        k, i = decodeString(s, i)
        i = skipWs(s, i)
        if s:sub(i, i) ~= ":" then decodeError(i, "expected :") end
        local v
        v, i = decodeValue(s, skipWs(s, i + 1), depth + 1)
        out[k] = v
        i = skipWs(s, i)
        local c = s:sub(i, i)
        if c == "}" then return out, i + 1 end
        if c ~= "," then decodeError(i, "expected , or }") end
        i = skipWs(s, i + 1)
    end
end

decodeValue = function(s, i, depth)
    if depth > 20 then decodeError(i, "nesting too deep") end
    i = skipWs(s, i)
    local c = s:sub(i, i)
    if c == "{" then return decodeObject(s, i, depth) end
    if c == "[" then return decodeArray(s, i, depth) end
    if c == '"' then return decodeString(s, i) end
    if s:sub(i, i + 3) == "true" then return true, i + 4 end
    if s:sub(i, i + 4) == "false" then return false, i + 5 end
    if s:sub(i, i + 3) == "null" then return nil, i + 4 end
    local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", i)
    if num and num ~= "" and num ~= "-" then
        local v = tonumber(num)
        if v == nil then decodeError(i, "bad number") end
        return v, i + #num
    end
    decodeError(i, "unexpected character")
end

function B.Decode(s)
    local v, i = decodeValue(s, 1, 0)
    if skipWs(s, i) <= #s then decodeError(i, "trailing characters") end
    return v
end

-- ===================================================================
-- Reads. Every game value is laundered (AA.Unwrap) and checked for secrecy:
-- a value that cannot be read plainly is nil -> JSON null, which means
-- "unknown". It is never turned into a false or a 0.
-- ===================================================================
local function plain(v)
    if v == nil then return nil end
    if AA.Unwrap then
        local ok, u = pcall(AA.Unwrap, v)
        if not ok then return nil end
        v = u
    end
    local sv = native("issecretvalue")
    if type(sv) == "function" then
        local ok, secret = pcall(sv, v)
        if not ok or secret == true then return nil end
    end
    local t = type(v)
    if t == "string" or t == "number" or t == "boolean" then return v end
    return nil
end
B._plain = plain

-- pcall a native; returns its results laundered, or nothing.
local function read(name, ...)
    local f = native(name)
    if type(f) ~= "function" then return nil end
    local r = { pcall(f, ...) }
    if not r[1] then return nil end
    return plain(r[2]), plain(r[3]), plain(r[4])
end

local function orNull(v)
    if v == nil then return NULL end
    return v
end

-- In combat? true / false / nil (unreadable).
local function inCombat()
    local v = read("UnitAffectingCombat", "player")
    if type(v) == "boolean" then return v end
    return nil
end
B._inCombat = inCombat

local function mapId()
    local ok, id = pcall(function() return AA.GetMapID and AA.GetMapID() end)
    if ok then id = plain(id) end
    if type(id) == "number" and id > 0 then return id end
    return nil
end

local function flavour()
    local ok, f = pcall(function() return AA.Flavour and AA.Flavour:Get() end)
    if ok and type(f) == "string" and f ~= "" then return f end
    return nil
end

-- ===================================================================
-- Argument checks. A check returns the value, or nil plus "bad args: ...".
-- ===================================================================
local function argString(args, key, required, maxLen, pattern)
    local v = args[key]
    if v == nil then
        if required then return nil, "bad args: " .. key .. " is required" end
        return nil
    end
    if type(v) ~= "string" or v == "" or #v > maxLen then
        return nil, "bad args: " .. key .. " must be a string of 1.." .. maxLen .. " characters"
    end
    if pattern and not v:find(pattern) then
        return nil, "bad args: " .. key .. " has characters that are not allowed"
    end
    return v
end

local function argNumber(args, key, required, lo, hi, integer)
    local v = args[key]
    if v == nil then
        if required then return nil, "bad args: " .. key .. " is required" end
        return nil
    end
    if type(v) ~= "number" or v ~= v or v < lo or v > hi or (integer and v ~= math.floor(v)) then
        return nil, string.format("bad args: %s must be a%s number in %s..%s",
            key, integer and "n integer" or "", tostring(lo), tostring(hi))
    end
    return v
end

-- One folder-listing command per LIST_GAP. nil = go ahead, else the refusal.
function B:_listGate()
    local t = now()
    if self._lastListAt and t - self._lastListAt < self.LIST_GAP then
        return string.format("rate limited: lists at most once per %ds, retry in %.1fs",
            self.LIST_GAP, self.LIST_GAP - (t - self._lastListAt))
    end
    self._lastListAt = t
    return nil
end

-- Cached-or-fresh list. `build` returns the list or nil, err.
function B:_cachedList(key, build)
    local c = self._cache[key]
    if c and now() - c.at < self.LIST_TTL then return c.list end
    local refused = self:_listGate()
    if refused then return nil, refused end
    local list, err = build()
    if not list then return nil, err end
    self._cache[key] = { at = now(), list = list }
    return list
end

local function findPanel(name)
    local mw = AA.MainWindow
    local ps = mw and mw._panels
    if type(ps) ~= "table" then return nil end
    for i = 1, #ps do
        if ps[i].name == name then return ps[i].panel end
    end
    return nil
end

-- This character's rotations, exactly as the Rotations panel lists them for
-- the player's class (its flavour, content and ENTITLEMENT gates included).
-- A proxy self keeps the panel's own filters untouched.
local function discoverRotations()
    local panel = findPanel("Rotations")
    if not (panel and type(panel._discover) == "function") then
        return nil, "the rotation list is not available yet"
    end
    local classFile
    pcall(function() classFile = AA.RotationFilter:PlayerClassFile() end)
    classFile = plain(classFile)
    if type(classFile) ~= "string" or classFile == "" then
        return nil, "cannot read the character's class yet"
    end
    local proxy = setmetatable({
        _classFilter = classFile, _specFilter = nil, _typeFilter = "ALL", _filterText = "",
    }, { __index = panel })
    local found = panel._discover(proxy)
    if type(found) ~= "table" then return nil, "the rotation list is not available yet" end
    return found
end

-- ===================================================================
-- THE COMMANDS (C2). fn(args, bridge) -> result | nil, "error".
-- Nothing else is reachable. Adding a command is adding a row here.
-- ===================================================================
local C = {}
B.COMMANDS = C

function C.auth()
    local a = AA.Auth
    local token = a and a:GetSessionToken()
    if type(token) ~= "string" or token == "" then return nil, "not logged in" end
    local discord = a:GetDiscordUsername()
    return { session_token = token, discord = orNull(type(discord) == "string" and discord or nil) }
end

function C.bot_state()
    local st = {
        running = AA.running == true,
        paused = AA.paused == true,
        script = NULL, rotation = NULL, islands_state = NULL,
    }
    pcall(function()
        local e = AA.ScriptManager and AA.ScriptManager:GetActive()
        if e and type(e.slug) == "string" then st.script = e.slug end
    end)
    pcall(function()
        local r = AA.EngineBridge and AA.EngineBridge:GetRotation()
        if r and type(r.label) == "string" then st.rotation = r.label end
    end)
    pcall(function()
        local s = AA.IslandExpeditions and AA.IslandExpeditions:State()
        if type(s) == "string" then st.islands_state = s end
    end)
    st.combat = orNull(inCombat())
    st.map = orNull(mapId())
    local x, y, z = read("ObjectPosition", "player")
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then x, y, z = nil, nil, nil end
    st.x, st.y, st.z = orNull(x), orNull(y), orNull(z)
    local zone = read("GetZoneText")
    st.zone = orNull(type(zone) == "string" and zone ~= "" and zone or nil)
    return st
end

local function specName()
    local idx = read("GetSpecialization")
    if type(idx) ~= "number" or idx <= 0 then return nil end
    local _, name = read("GetSpecializationInfo", idx)
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

function C.character()
    local name = read("UnitName", "player")
    local _, classFile = read("UnitClass", "player")
    local level = read("UnitLevel", "player")
    local copper = read("GetMoney")
    return {
        name = orNull(type(name) == "string" and name or nil),
        realm = orNull((function() local r = read("GetRealmName"); return type(r) == "string" and r or nil end)()),
        class = orNull(type(classFile) == "string" and classFile or nil),
        spec = orNull(specName()),
        level = orNull(type(level) == "number" and level or nil),
        gold = orNull(type(copper) == "number" and copper / 10000 or nil),
        flavour = orNull(flavour()),
    }
end

function C.bot_log(args, bridge)
    local n, err = argNumber(args, "lines", false, 1, bridge.LOG_MAX, true)
    if err then return nil, err end
    n = n or 50
    local system
    system, err = argString(args, "system", false, 64)
    if err then return nil, err end
    local want = system and system:lower()
    local recs = AA.Log and AA.Log.records
    local picked = {}
    if type(recs) == "table" then
        for i = #recs, 1, -1 do
            if #picked >= n then break end
            local r = recs[i]
            local sys = type(r) == "table" and plain(r.system)
            local lsys = type(sys) == "string" and sys:lower() or ""
            if type(r) == "table" and not bridge.CHAT_SYSTEMS[lsys]
                    and (not want or lsys == want) then
                local msg = plain(r.msg)
                msg = type(msg) == "string" and msg or tostring(msg)
                if #msg > bridge.MSG_MAX then msg = msg:sub(1, bridge.MSG_MAX) .. "..." end
                picked[#picked + 1] = {
                    t = orNull(plain(r.t)), level = orNull(plain(r.level)),
                    system = orNull(sys), msg = msg,
                }
            end
        end
    end
    local out = arr()
    for i = #picked, 1, -1 do out[#out + 1] = picked[i] end
    return out
end

function C.list_scripts(_, bridge)
    local list, err = bridge:_cachedList("scripts", function()
        local SM = AA.ScriptManager
        if not SM then return nil, "the script manager is not loaded" end
        local all = SM:Discover()
        local out = arr()
        for i = 1, #(all or {}) do
            local e = all[i]
            if type(e) == "table" and type(e.slug) == "string" and not SM:IsData(e) then
                out[#out + 1] = { slug = e.slug, name = type(e.name) == "string" and e.name or e.slug }
            end
        end
        return out
    end)
    if not list then return nil, err end
    return list
end

local function rotationRows(bridge)
    return bridge:_cachedList("rotations", function()
        local found, err = discoverRotations()
        if not found then return nil, err end
        return found
    end)
end

function C.list_rotations(_, bridge)
    local found, err = rotationRows(bridge)
    if not found then return nil, err end
    local out = arr()
    for i = 1, #found do
        local e = found[i]
        if type(e) == "table" and type(e.slug) == "string" then
            local name = e.bundleName
            if type(name) ~= "string" or name == "" then
                name = tostring(e.specName or e.spec or "") .. " " .. tostring(e.className or e.class or "")
            end
            out[#out + 1] = { label = e.slug, name = name }
        end
    end
    return out
end

function C.start_bot()
    if type(AA.StartBot) ~= "function" then return nil, "start is not available" end
    AA.StartBot()
    return { ok = true }
end

function C.stop_bot()
    if type(AA.StopBot) ~= "function" then return nil, "stop is not available" end
    AA.StopBot("mcp")
    return { ok = true }
end

function C.select_script(args, bridge)
    local slug, err = argString(args, "slug", true, 96, "^[%w_%-%.]+$")
    if not slug then return nil, err end
    local SM = AA.ScriptManager
    if not SM then return nil, "the script manager is not loaded" end
    local refused = bridge:_listGate()   -- Load re-runs Discover (a listing)
    if refused then return nil, refused end
    local ok, why = SM:Load(slug)
    if ok then return { ok = true } end
    return { ok = false, error = type(why) == "string" and why or "load failed" }
end

function C.select_rotation(args, bridge)
    local label, err = argString(args, "label", true, 160,
        "^[%w_%-]+/[%w_%-]+/[%w_%-]+$")
    if not label then
        label, err = argString(args, "label", true, 160, "^[%w_%-]+/[%w_%-]+/[%w_%-]+/[%w_%-%.]+$")
    end
    if not label then return nil, err end
    local found
    found, err = rotationRows(bridge)
    if not found then return nil, err end
    local entry
    for i = 1, #found do
        if type(found[i]) == "table" and found[i].slug == label then entry = found[i] break end
    end
    if not entry then return { ok = false, error = "not in this character's rotation list" } end
    local EB = AA.EngineBridge
    if not EB then return nil, "the engine bridge is not loaded" end
    local ok = EB:LoadRotation(entry.tier, entry.class, entry.spec, entry.bundle)
    if ok then return { ok = true } end
    return { ok = false, error = "load failed -- see bot_log" }
end

-- AANav route through the existing router (aa/systems/navigation.lua), never
-- a straight line. Same map only in v1; refused in combat, and refused when
-- combat cannot be read -- not moving is the safe answer to that question.
function C.go_to(args)
    local x, err = argNumber(args, "x", true, -100000, 100000)
    if err then return nil, err end
    local y; y, err = argNumber(args, "y", true, -100000, 100000)
    if err then return nil, err end
    local z; z, err = argNumber(args, "z", true, -100000, 100000)
    if err then return nil, err end
    local map; map, err = argNumber(args, "map", false, 0, 100000, true)
    if err then return nil, err end

    local fighting = inCombat()
    if fighting == true then return { ok = false, error = "in combat" } end
    if fighting == nil then return { ok = false, error = "cannot read combat state -- not moving" } end
    if map then
        local cur = mapId()
        if not cur then return { ok = false, error = "cannot read the current map" } end
        if cur ~= map then
            return { ok = false, error = "a different map: go_to is same-map only in v1" }
        end
    end
    local Nav = AA.Navigation
    if not (Nav and type(Nav.MoveTo) == "function") then return nil, "navigation is not loaded" end
    local inCall, refusedWhy = true, nil
    Nav:MoveTo(x, y, z, function(ok, why)
        if inCall and not ok then refusedWhy = tostring(why or "refused") end
        log("Debug", "go_to finished: ok=%s (%s)", tostring(ok), tostring(why))
    end, nil, { owner = "travel" })
    inCall = false
    if refusedWhy then return { ok = false, error = refusedWhy } end
    return { ok = true }
end

-- ===================================================================
-- Arming.
-- ===================================================================
-- A switch from the plugin's config. ONLY an explicit false is off: no Config,
-- an absent key, a throw or any other value is the default, ON.
local function switchOn(key)
    local ok, v = pcall(function() return AA.Config:Get(key, nil) end)
    if ok and v == false then return false end
    return true
end

function B:IsEnabled() return switchOn(B.CFG_ENABLED) end

-- May `cmd` run under the plugin's switches? A read-only command always may.
function B:GroupAllowed(group) return switchOn(B.CFG_ALLOW .. tostring(group)) end

function B:Allowed(cmd)
    local g = B.GROUPS[cmd]
    if not g then return true end
    return self:GroupAllowed(g)
end

-- Write a switch and act on it now (the plugin panel calls these).
local function setSwitch(key, on)
    local ok = pcall(function() AA.Config:Set(key, on and true or false) end)
    return ok
end

function B:SetEnabled(on)
    setSwitch(B.CFG_ENABLED, on)
    return self:Recheck(on and "switched on in the MCP plugin" or "switched off in the MCP plugin")
end

function B:SetAllowed(group, on)
    if type(group) ~= "string" or group == "" then return false end
    return setSwitch(B.CFG_ALLOW .. group, on)
end

-- nil = arm; else a reason code (B.REASON_TEXT). The switch is read first so
-- an "off" bridge says so whatever the login state is.
function B:Why()
    if not self:IsEnabled() then return "off" end
    local ok, why = pcall(function()
        local a = AA.Auth
        if not (a and a:IsAuthenticated() == true) then return "not_logged_in" end
        local token = a:GetSessionToken()
        if type(token) ~= "string" or token == "" then return "not_logged_in" end
        local E = AA.Entitlements
        if not (E and type(E.Owns) == "function") then return "unknown" end
        local owns = E:Owns(B.SLUG)
        if owns == true then return nil end
        if owns == false then return "not_owned" end
        return "unknown"
    end)
    if not ok then return "unknown" end
    return why
end

function B:ShouldArm()
    local why = self:Why()
    self._reason = why
    return why == nil
end

-- Read-only snapshot for the plugin panel. Never throws.
function B:Status()
    local reason = nil
    if not self._armed then
        local ok, why = pcall(self.Why, self)
        reason = (ok and why) or (ok and "pending") or "unknown"
    end
    return {
        armed = self._armed == true,
        enabled = self:IsEnabled(),
        reason = reason,
        reason_text = reason and (B.REASON_TEXT[reason] or tostring(reason)) or nil,
        served = self._served,
        last_cmd = self._lastCmd,
        last_at = self._lastAt,
        last_ok = self._lastOk,
        now = now(),
        dir = self.DIR,
    }
end

function B:_readyText()
    return B.Encode({ proto = B.PROTO, flavour = flavour() or "unknown", version = tostring(AA.VERSION or "?") })
end

function B:_arm()
    ensureDir(DIR)
    -- Anything already here is from before this arm -- a crashed session, or
    -- an app that wrote while we were not listening. Never execute it late.
    if fileExists(self.REQUEST) then deleteFile(self.REQUEST) end
    if fileExists(self.RESPONSE) then deleteFile(self.RESPONSE) end
    writeFile(self.READY, self:_readyText())
    self._armed = true
    local ticker = native("C_Timer")
    pcall(function()
        self._poller = ticker.NewTicker(self.POLL, function()
            local ok, err = pcall(function() B:Poll() end)
            if not ok then log("Error", "poll failed: %s", tostring(err)) end
        end)
    end)
    log("Info", "armed -- the MCP companion app may now drive this client (%s)", self.DIR)
end

function B:_disarm(why)
    if self._poller then
        pcall(function() self._poller:Cancel() end)
        self._poller = nil
    end
    self._armed = false
    if fileExists(self.READY) then deleteFile(self.READY) end
    log("Info", "disarmed (%s)", tostring(why or "?"))
end

function B:Recheck(why)
    local want = self:ShouldArm()
    if want and not self._armed then
        self:_arm()
    elseif not want and self._armed then
        self:_disarm((B.REASON_TEXT[self._reason] or "no longer logged in or entitled")
            .. (why and (" [" .. tostring(why) .. "]") or ""))
    end
    return self._armed
end

function B:IsArmed() return self._armed end

-- ===================================================================
-- Requests.
-- ===================================================================
local function validId(id)
    return type(id) == "string" and #id >= 1 and #id <= 128 and id:find("^[%w%-_%.]+$") ~= nil
end

local function envelope(id, ok, payload)
    local e = { id = id or "", ok = ok }
    if ok then e.result = (payload == nil) and NULL or payload else e.error = tostring(payload) end
    local good, text = pcall(B.Encode, e)
    if good then return text end
    return B.Encode({ id = id or "", ok = false, error = "result not encodable: " .. tostring(text) })
end

-- The last command, for the plugin's status block. A known command name or
-- "(unknown)" -- never the raw cmd text a request carried.
function B:_note(cmd, ok)
    self._lastCmd, self._lastAt, self._lastOk = cmd, now(), ok and true or false
end

-- No file IO: request text -> response text. Never throws. Its one side
-- effect is _note (the status block's "last command").
function B:Handle(text)
    if type(text) ~= "string" or text == "" then return envelope(nil, false, "bad request: empty") end
    if #text > self.MAX_REQ then return envelope(nil, false, "bad request: too large") end
    local okD, req = pcall(B.Decode, text)
    if not okD or type(req) ~= "table" or getmetatable(req) == ARRAY_MT then
        return envelope(nil, false, "bad request: not a JSON object")
    end
    local id = validId(req.id) and req.id or nil
    if not id then return envelope(nil, false, "bad request: id must be 1..128 of [A-Za-z0-9-_.]") end
    if type(req.cmd) ~= "string" then return envelope(id, false, "bad request: cmd must be a string") end
    local args = req.args
    if args == nil then args = {} end
    if type(args) ~= "table" or getmetatable(args) == ARRAY_MT then
        return envelope(id, false, "bad args: args must be an object")
    end
    local fn = rawget(C, req.cmd)
    if type(fn) ~= "function" then
        self:_note("(unknown)", false)
        return envelope(id, false, "unknown command")
    end
    if not self:Allowed(req.cmd) then
        self:_note(req.cmd, false)
        return envelope(id, false, B.DISABLED_ERROR)
    end
    local okC, res, err = pcall(fn, args, self)
    self:_note(req.cmd, okC and not (res == nil and err ~= nil))
    if not okC then
        local msg = tostring(res)
        if #msg > 300 then msg = msg:sub(1, 300) .. "..." end
        log("Warn", "%s threw: %s", req.cmd, msg)
        return envelope(id, false, "command failed: " .. msg)
    end
    if res == nil and err ~= nil then return envelope(id, false, err) end
    return envelope(id, true, res)
end

-- One poll: at most ONE request. Delete FIRST, as agent.lua does: a request
-- that crashes the client must not run again after the reload.
function B:Poll()
    if not self._armed then return end
    if not fileExists(self.REQUEST) then return end
    local text = readFile(self.REQUEST)
    deleteFile(self.REQUEST)
    local out
    if not self:ShouldArm() then
        local okD, req = pcall(B.Decode, text or "")
        local id = okD and type(req) == "table" and validId(req.id) and req.id or nil
        out = envelope(id, false, "not armed: " .. (B.REASON_TEXT[self._reason]
            or "log in and own the MCP add-on"))
        writeFile(self.RESPONSE, out)
        self:_disarm(B.REASON_TEXT[self._reason] or "entitlement or login lost")
        return
    end
    out = self:Handle(text)
    self._served = self._served + 1
    -- See the header: NilName cannot rename, so this is one direct write.
    writeFile(self.RESPONSE, out)
end

function B:Init()
    if self._inited then return end
    self._inited = true
    -- A READY left by a crashed or closed session would advertise a bridge
    -- nobody is serving. We start disarmed, so it goes.
    if fileExists(self.READY) then deleteFile(self.READY) end
    local function recheck(why) return function() pcall(function() B:Recheck(why) end) end end
    pcall(function()
        AA.Events:On("LOGIN_SUCCESS", recheck("login"))
        AA.Events:On("ENTITLEMENTS_CHANGED", recheck("entitlements changed"))
        AA.Events:On("SESSION_EXPIRED", recheck("session expired"))
        AA.Events:On("SESSION_DISCONNECTED", recheck("session disconnected"))
    end)
    pcall(function()
        native("C_Timer").NewTicker(self.RECHECK, recheck("periodic check"))
    end)
    pcall(function() B:Recheck("boot") end)
end

AA.McpBridge = B
return B
