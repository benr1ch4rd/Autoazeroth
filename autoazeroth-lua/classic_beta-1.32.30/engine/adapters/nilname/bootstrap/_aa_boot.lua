-- _aa_boot -- the AutoAzeroth bootstrap for the NilName marketplace.
--
-- THIS FILE IS HANDED TO THE NILNAME ADMINS ONCE AND CAN NEVER BE CHANGED.
-- Every line here must stay correct for every loader we will ever sign. When
-- in doubt it refuses: running nothing is always better than running code we
-- did not sign.
--
-- === AN INSTALLER, NOT A PER-BOOT DOWNLOADER (owner's ruling, 2026-10-21) ===
--
-- The stub installs -- and re-installs, if it goes missing -- the NORMAL
-- AutoAzeroth layout: one encrypted loader at /scripts/_autoazerothV2.nn,
-- which NilName auto-runs like any manual install and which keeps itself
-- current through its own self-update (aa/systems/loader_update.lua). The
-- stub never re-downloads a loader that is already there.
--
-- What it does, every time NilName auto-runs it (the "_" prefix in /scripts/):
--
--   0. A bot already booted this session (ModLoadState.booted), or a second copy
--      of this stub: nothing.
--   1. /scripts/_autoazerothV2.nn is there and reads as a plausible loader
--      (> 100000 bytes, starts with ESC "LuaQ"), or is there but unreadable:
--      NOTHING -- no download, no Require. NilName auto-runs that file itself,
--      before or after us; the payload's booted guard keeps it one bot
--      in either order. (Old-design boot/loader.nn + loader.meta are deleted
--      here, if this host has DeleteFile.)
--   2. Missing (first install, or the user deleted it) or plainly damaged:
--      GET the public loader endpoint (below). No auth: the loader alone is
--      useless without a licence.
--   3. Verify the answer, in order: JSON shape -> schema 1 -> unlocker ->
--      version charset -> base64 decode -> decoded size equals the claimed
--      size and is > 100000 -> starts with ESC "LuaQ" -> the SHA-256 WE compute
--      equals the claimed one -> an RSA-2048 PKCS#1 v1.5 SHA-256 signature
--      over the canonical message, built from OUR computed sha256 and OUR
--      byte count (never the server's claims), verifies under a pinned
--      public key: primary or offline backup, or the backup ONLY once the
--      primary is revoked (below).
--   4. Write the verified bytes to /scripts/_autoazerothV2.nn, read them
--      back, and only if they read back byte-identical native-Require that
--      file, once. A write that does not read back is deleted (blanked on a
--      host without DeleteFile) so no partial loader is left for NilName to
--      auto-run; native Require runs a FILE, so nothing runs from memory
--      instead -- only a verified old cache (step 5) can still run, from its
--      own path.
--   5. Download failed, or no answer within WAIT_SECONDS: the only fallback
--      is an OLD-DESIGN cache (boot/loader.nn + loader.meta) that re-verifies
--      under exactly the same checks -- it is installed to the root and run
--      once. With none: a failed download is one clear chat line; a slow one
--      is one "still waiting" line, and the download runs when it arrives.
--
-- === ONE REQUIRE PER BOOT ===
--
-- The HTTP callback is asynchronous and may come late, twice, or never.
-- Whatever runs first -- the verified download, or a verified old cache after
-- a failed download or the timeout -- is the boot's ONE Require; `ran`
-- latches before it and nothing is Required (or written) after. With nothing
-- run yet, a late verified download is the first Require, not a second.
--
-- === NEVER FIGHTS THE SELF-UPDATE ===
--
-- The loader Required here sees ModLoadState.bootstrap as a table, so its payload
-- marks the boot "stub" and loader_update skips (the file was just written
-- and is current). Every later boot is a plain direct auto-run of the root
-- file, which self-updates it -- and the stub, finding it present, never
-- writes it.
--
-- === BACKUP KEY = COMPROMISE RECOVERY: ONE-WAY PRIMARY REVOCATION ===
--
-- The first time a loader verifies under the BACKUP key (and so not the
-- primary), boot/primary.revoked is written, and from then on only the
-- backup key is accepted. Switching our signing to the backup therefore
-- retires a leaked primary on every machine that sees one backup-signed
-- loader. It is never undone by this file. A missing or unreadable marker
-- means NOT revoked -- the direction that keeps the bot working; deleting it
-- needs local disk access, and anyone with that has already won.
--
-- === BUILT, NOT EDITED ===
--
-- tools/build_bootstrap.py replaces the two marker lines below with
-- adapters/nilname/bootstrap/crypto.lua (verbatim) and the two public keys.
-- This template, run unbuilt, has no keys and refuses to do anything.
--
-- Lua 5.1, ASCII only. Globals: reads the NilName natives and WoW API by name
-- and the shared load-state record's `booted`; writes only its `bootstrap` field
-- (false = "the stub ran", a table = "the stub is Requiring the loader now").
-- The record is a field on UIParent, never a key on _G.

local handle = ...

local ENDPOINT = "https://autoazeroth.com/api/engine/loader/public?unlocker=nilname"
local UNLOCKER = "nilname"
local BASE_DIR = "/scripts/autoazerothV2"
local BOOT_DIR = BASE_DIR .. "/boot"
-- The ONE loader file: the normal install, auto-run by NilName, self-updated
-- by aa/systems/loader_update.lua (its LOADER_PATH.nilname).
local ROOT_NN = "/scripts/_autoazerothV2.nn"
-- The old design's per-boot cache. Read only as a fallback, deleted once the
-- root loader is installed. primary.revoked stays (it is not a cache).
local CACHE_NN = BOOT_DIR .. "/loader.nn"
local CACHE_META = BOOT_DIR .. "/loader.meta"
local REVOKED = BOOT_DIR .. "/primary.revoked"
local WAIT_SECONDS = 10
local MIN_SIZE = 100000          -- the loader must be LARGER than this
-- 8 MiB cap on the loader. The loader is ~951 KB (2026-10); this leaves
-- ~8x growth room (the stub can never be raised later) while bounding the
-- work an attacker can make us do. It is enforced on the claimed size and on
-- the base64 length BEFORE any decode or hash, so an oversized answer costs
-- string-length checks only.
local MAX_SIZE = 8388608
local MAX_B64 = math.ceil(MAX_SIZE / 3) * 4 + 1024
local MAX_BODY = MAX_B64 + 1048576 -- room for every other (future) field
local MAX_VERSION = 128
local MAGIC = "\27LuaQ"

local C = (function()
--@@CRYPTO@@
end)()

local KEYS = {
--@@KEY_PRIMARY@@
--@@KEY_BACKUP@@
}

local env = getfenv(1)
local type, pcall, tostring, tonumber, floor = type, pcall, tostring, tonumber, math.floor
local sfind, ssub, srep, sfmt = string.find, string.sub, string.rep, string.format
local concat = table.concat

-- A NilName native or WoW API by name, from this chunk's environment (where
-- NilName puts its natives). Never raises; nil when absent.
local function api(name)
    local ok, f = pcall(function() return env[name] end)
    if ok then return f end
    return nil
end

local function say(msg)
    local p = api("print")
    if type(p) == "function" then pcall(p, "|cffFFD100[AutoAzeroth]|r " .. msg) end
end

local function call(name, ...)
    local f = api(name)
    if type(f) ~= "function" then return false, name .. " missing" end
    return pcall(f, ...)
end

-- Milliseconds, for the success line only. nil when no clock is reachable.
local function now_ms()
    local ok, v = call("debugprofilestop")
    if ok and type(v) == "number" then return v end
    ok, v = call("GetTime")
    if ok and type(v) == "number" then return v * 1000 end
    return nil
end

-- ------------------------------------------------------------- JSON
-- A strict parser for exactly one JSON object. The endpoint's schema-1 fields
-- are strings and integers, and the endpoint may add ANY field later, so a
-- value of any JSON type is accepted: nested objects and arrays are parsed
-- for well-formedness (at most MAX_DEPTH deep) and kept only as the NESTED
-- sentinel, so a known field that arrives nested, boolean or null fails its
-- type check in reject_reason. Duplicate top-level keys, raw control
-- characters, bad escapes, leading zeros and trailing bytes are rejected.

local NULL, NESTED = {}, {}
local MAX_DEPTH = 16
local ESC = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\8", f = "\12", n = "\n", r = "\r", t = "\t" }

local function skip_ws(s, i)
    local _, e = sfind(s, "^[ \t\r\n]*", i)
    return e + 1
end

-- s:sub(i, i) is the opening quote. Returns the string and the index after it.
local function read_string(s, i)
    local parts, p = {}, i + 1
    while true do
        local q = sfind(s, '["\\%c]', p)
        if not q then return nil end
        parts[#parts + 1] = ssub(s, p, q - 1)
        local ch = ssub(s, q, q)
        if ch == '"' then return concat(parts), q + 1 end
        if ch ~= "\\" then return nil end
        local e = ssub(s, q + 1, q + 1)
        if ESC[e] then
            parts[#parts + 1] = ESC[e]
            p = q + 2
        elseif e == "u" and sfind(s, "^%x%x%x%x", q + 2) then
            parts[#parts + 1] = "?" -- never valid in any field we check
            p = q + 6
        else
            return nil
        end
    end
end

-- Returns the index after the value and the value; nil index on failure.
-- `depth` is 1 for a top-level field's value.
local function read_value(s, i, depth)
    local c = ssub(s, i, i)
    if c == '"' then
        local v, nexti = read_string(s, i)
        return nexti, v
    end
    if c == "{" or c == "[" then
        if depth > MAX_DEPTH then return nil end
        local close = c == "{" and "}" or "]"
        i = skip_ws(s, i + 1)
        if ssub(s, i, i) == close then return i + 1, NESTED end
        while true do
            if c == "{" then
                if ssub(s, i, i) ~= '"' then return nil end
                local key
                key, i = read_string(s, i)
                if key == nil then return nil end
                i = skip_ws(s, i)
                if ssub(s, i, i) ~= ":" then return nil end
                i = skip_ws(s, i + 1)
            end
            local nexti = read_value(s, i, depth + 1)
            if not nexti then return nil end
            i = skip_ws(s, nexti)
            local d = ssub(s, i, i)
            if d == close then return i + 1, NESTED end
            if d ~= "," then return nil end
            i = skip_ws(s, i + 1)
        end
    end
    local _, e = sfind(s, "^-?0", i)
    if not e then _, e = sfind(s, "^-?[1-9]%d*", i) end
    if e then
        local _, e2 = sfind(s, "^%.%d+", e + 1)
        if e2 then e = e2 end
        _, e2 = sfind(s, "^[eE][+-]?%d+", e + 1)
        if e2 then e = e2 end
        local n = tonumber(ssub(s, i, e))
        if n == nil then return nil end
        return e + 1, n
    end
    if ssub(s, i, i + 3) == "true" then return i + 4, true end
    if ssub(s, i, i + 4) == "false" then return i + 5, false end
    if ssub(s, i, i + 3) == "null" then return i + 4, NULL end
    return nil
end

local function parse_flat(s)
    if type(s) ~= "string" then return nil end
    local i = skip_ws(s, 1)
    if ssub(s, i, i) ~= "{" then return nil end
    local obj = {}
    i = skip_ws(s, i + 1)
    if ssub(s, i, i) ~= "}" then
        while true do
            if ssub(s, i, i) ~= '"' then return nil end
            local key
            key, i = read_string(s, i)
            if key == nil or obj[key] ~= nil then return nil end
            i = skip_ws(s, i)
            if ssub(s, i, i) ~= ":" then return nil end
            local nexti, val = read_value(s, skip_ws(s, i + 1), 1)
            if not nexti then return nil end
            obj[key] = val
            i = skip_ws(s, nexti)
            local c = ssub(s, i, i)
            if c == "}" then break end
            if c ~= "," then return nil end
            i = skip_ws(s, i + 1)
        end
    end
    if skip_ws(s, i + 1) <= #s then return nil end
    return obj
end

-- ------------------------------------------------------------- verify

local SHA_PAT = "^" .. srep("[0-9a-f]", 64) .. "$"

-- True once the primary key is revoked on this machine. Missing, empty or
-- unreadable marker = NOT revoked (see the header).
local function primary_revoked()
    local ok, text = call("ReadFile", REVOKED)
    return ok and type(text) == "string" and text ~= ""
end

local function revoke_primary()
    call("CreateDirectory", BASE_DIR)
    call("CreateDirectory", BOOT_DIR)
    call("WriteFile", REVOKED, "primary key revoked: a loader signed by the backup key verified\n", false)
end

-- True when `sig` over `msg` verifies under a key still trusted here. A
-- backup-key verify revokes the primary for good.
local function signed_by_us(msg, sig)
    if primary_revoked() then return C.verify(msg, sig, { KEYS[2] }) end
    local which = C.verify_which(msg, sig, KEYS)
    if which == 2 then revoke_primary() end
    return which ~= nil
end

-- nil when every check passes, else the reason. `m` is the parsed meta (the
-- endpoint's fields or the cached loader.meta), `bytes` the loader itself.
local function reject_reason(m, bytes)
    if type(m) ~= "table" then return "meta is not an object" end
    if m.schema ~= 1 then return "schema is not 1" end
    if m.unlocker ~= UNLOCKER then return "wrong unlocker" end
    local v = m.version
    if type(v) ~= "string" or #v > MAX_VERSION or not sfind(v, "^[A-Za-z0-9._-]+$") then
        return "bad version"
    end
    if type(m.sha256) ~= "string" or not sfind(m.sha256, SHA_PAT) then return "bad sha256 field" end
    if type(m.size) ~= "number" or m.size ~= floor(m.size) then return "bad size field" end
    if type(m.sig) ~= "string" then return "no signature" end
    if type(bytes) ~= "string" then return "no loader bytes" end
    local n = #bytes
    if n ~= m.size then return "size mismatch" end
    if n <= MIN_SIZE then return "loader too small" end
    if n > MAX_SIZE then return "loader too large" end
    if ssub(bytes, 1, 5) ~= MAGIC then return "not a NilName .nn" end
    local sig = C.b64decode(m.sig)
    if not sig or sig == "" then return "bad signature encoding" end
    local sha = C.sha256(bytes)
    if sha ~= m.sha256 then return "sha256 mismatch" end
    local msg = C.canonical(UNLOCKER, v, sha, n)
    if not msg or not signed_by_us(msg, sig) then return "signature does not verify" end
    return nil
end

-- Fail-closed wrapper: an error anywhere in the checks is a rejection.
local function verified(m, bytes)
    local ok, why = pcall(reject_reason, m, bytes)
    if not ok then return false, "verify error" end
    if why then return false, why end
    return true
end

-- ------------------------------------------------------------- files

-- True when `path` holds a file. FileExists when this host answers it, else a
-- non-empty ReadFile. Never raises.
local function exists(path)
    local ok, e = call("FileExists", path)
    if ok and type(e) == "boolean" then return e end
    local ok2, text = call("ReadFile", path)
    return ok2 and type(text) == "string" and text ~= ""
end

-- What is at ROOT_NN now:
--   "present"    -- a plausible loader (size + magic), or a file that is there
--                   but this host cannot read: a nil is a question, not a
--                   "missing", so it is left alone
--   "missing"    -- no file
--   "damaged"    -- readable, but not a plausible loader (empty, truncated,
--                   not a NilName .nn): NilName cannot run it either
--   "unreadable" -- no file reported AND ReadFile itself does not work, so
--                   no install could ever be read back
local function root_state()
    local ok, bytes = call("ReadFile", ROOT_NN)
    if ok and type(bytes) == "string" and bytes ~= "" then
        if #bytes > MIN_SIZE and ssub(bytes, 1, 5) == MAGIC then return "present" end
        return "damaged"
    end
    local okx, e = call("FileExists", ROOT_NN)
    if okx and e == true then
        -- Reported there. Read as "" = an empty file (a blanked failed
        -- install, or a host whose ReadFile answers "" for nothing): damaged.
        -- Not readable at all: leave it alone.
        if ok and bytes == "" then return "damaged" end
        return "present"
    end
    if not ok then return "unreadable" end
    return "missing"
end

-- The old design's cache, once the root loader is installed. Only what is
-- there, only through DeleteFile; a host without it keeps the files (they
-- are inert: nothing auto-runs a /scripts subfolder).
local function clean_legacy()
    if type(api("DeleteFile")) ~= "function" then return end
    if exists(CACHE_NN) then call("DeleteFile", CACHE_NN) end
    if exists(CACHE_META) then call("DeleteFile", CACHE_META) end
end

-- Writes VERIFIED bytes to ROOT_NN. True only if they read back identical,
-- so what Require runs is exactly what was verified. On any failure the file
-- is deleted (when the host can), so a partial loader is never left where
-- NilName auto-runs it.
local function install_root(bytes)
    local why
    if not call("WriteFile", ROOT_NN, bytes, false) then
        why = "write failed"
    else
        local ok, back = call("ReadFile", ROOT_NN)
        if ok and back == bytes then return true end
        why = "read-back mismatch"
    end
    -- Never leave a partial loader where NilName auto-runs it: delete it, or
    -- on a host without DeleteFile blank it (an empty file runs nothing, and
    -- the next boot sees it as damaged and installs again).
    call("DeleteFile", ROOT_NN)
    if exists(ROOT_NN) then call("WriteFile", ROOT_NN, "", false) end
    return false, why
end

-- The old-design cached loader's (meta, bytes) if it verifies NOW, else nil
-- and the reason.
local function verified_cache()
    local ok, text = call("ReadFile", CACHE_META)
    if not ok or type(text) ~= "string" or text == "" then return nil, "none" end
    local m = parse_flat(text)
    if not m then return nil, "meta malformed" end
    local ok2, bytes = call("ReadFile", CACHE_NN)
    if not ok2 or type(bytes) ~= "string" then return nil, "unreadable" end
    local good, why = verified(m, bytes)
    if not good then return nil, why end
    return m, bytes
end

-- ------------------------------------------------------------- run

local ran = false          -- the boot's one Require has happened (or was attempted)
local gave_up = false      -- "nothing verified to run" was said
local said_waiting = false -- "still waiting for the server" was said
local answered = false     -- the HTTP callback has fired at least once
local t_start = now_ms()

-- The one cross-chunk record this stub and the payload share. It is a single
-- neutral-named field on UIParent (a table Blizzard owns; nothing in it or its
-- name says what wrote it): the stub, a manual /scripts .nn and the payload are
-- separate auto-executed chunks, and Blizzard's globals are all they have in
-- common. NOTHING of ours is written to the client's _G.
local function load_state()
    local ok, s = pcall(function()
        local P = UIParent
        if type(P) ~= "table" then return nil end
        local t = P.layoutState
        if type(t) ~= "table" then t = {}; P.layoutState = t end
        return t
    end)
    if ok and type(s) == "table" then return s end
    return nil   -- no UIParent: nowhere to record the boot (callers refuse, see below)
end

-- A loader already booted this session (the payload's one-bot guard).
local function bot_running()
    local ok, b = pcall(function() return load_state().booted end)
    return ok and b ~= nil and b ~= false
end

local function run(m, how, path)
    ran = true
    local okr, req = pcall(function() return handle.Require end)
    if not okr or type(req) ~= "function" then
        say("NilName Require is not available -- loader " .. m.version .. " not started")
        return
    end
    local took = ""
    local t1 = now_ms()
    if t_start and t1 then took = sfmt(", %.0f ms", t1 - t_start) end
    say("loader " .. m.version .. " verified (" .. how .. "; crypto " .. tostring(C.backend) .. took .. ")")
    load_state().bootstrap = { schema = 1, version = m.version }
    local ok, err = pcall(req, handle, path)
    if not ok then say("loader " .. m.version .. " failed: " .. tostring(err)) end
end

-- Installs a verified loader to the root and runs it from there.
-- `fallback_path` is where the same verified bytes already sit (the old
-- cache), run once when the root cannot be written; nil = nowhere.
local function install_and_run(m, bytes, how, fallback_path)
    local okw, why = install_root(bytes)
    if okw then
        clean_legacy()
        return run(m, how .. "; installed to " .. ROOT_NN, ROOT_NN)
    end
    if fallback_path then
        return run(m, how .. "; could not install to " .. ROOT_NN .. ": " .. tostring(why)
            .. " -- ran the old cached copy", fallback_path)
    end
    return nil, ROOT_NN .. " write: " .. tostring(why)
end

-- The download FAILED (it will not give us a loader): use a verified old
-- cache, else say so once.
local function fall_back(download_why)
    if ran or gave_up then return end
    if bot_running() then ran = true; return end
    local m, bytes = verified_cache()
    if m then return install_and_run(m, bytes, "old cache; " .. download_why, CACHE_NN) end
    gave_up = true
    local cache = ""
    if bytes ~= "none" then cache = "; old cache: " .. tostring(bytes) end
    say("could not install the loader -- " .. download_why .. cache
        .. ". Nothing started; /reload to try again.")
end

-- No answer YET: run a verified old cache if there is one. With none, there
-- is nothing better to do than wait -- the download runs when it arrives.
local function stop_waiting(why_now)
    if ran or gave_up then return end
    if bot_running() then ran = true; return end
    local m, bytes = verified_cache()
    if m then return install_and_run(m, bytes, "old cache; download: " .. why_now, CACHE_NN) end
    if said_waiting then return end
    said_waiting = true
    say("still waiting for the server (" .. why_now .. ") to install the loader -- "
        .. "it will start when the download arrives")
end

-- (meta, bytes) for a verified answer, else (nil, reason).
local function from_answer(status, body)
    if tonumber(status) ~= 200 then return nil, "HTTP " .. tostring(status) end
    if type(body) ~= "string" then return nil, "no body" end
    if #body > MAX_BODY then return nil, "response too large" end
    local m = parse_flat(body)
    if not m then return nil, "malformed response" end
    if type(m.size) ~= "number" or m.size > MAX_SIZE then return nil, "loader too large" end
    if type(m.loader) ~= "string" then return nil, "no loader" end
    if #m.loader > MAX_B64 then return nil, "loader too large" end
    local bytes = C.b64decode(m.loader)
    if not bytes then return nil, "bad loader encoding" end
    local good, why = verified(m, bytes)
    if not good then return nil, why end
    return m, bytes
end

local function on_answer(status, body)
    answered = true
    -- Too late: something already ran. Nothing is written after the one
    -- Require -- the root loader updates itself from the next boot on.
    if ran then return end
    local ok, m, bytes = pcall(from_answer, status, body)
    if not ok then m, bytes = nil, "verify error" end
    if not m then return fall_back("download failed: " .. tostring(bytes)) end
    -- A loader booted while we downloaded (e.g. a dev plaintext loader):
    -- install nothing beside it.
    if bot_running() then ran = true; return end
    local _, why = install_and_run(m, bytes, "download", nil)
    if not ran then return fall_back(why) end
end

local function callback(status, body)
    pcall(on_answer, status, body)
end

-- NilName documents HTTP:GET(url, headers, callback), but the live shape is
-- not yet measured and this file cannot be patched. So the header table is
-- also CALLABLE (as the callback) in case GET is really (url, callback), and
-- if GET rejects a table there it is retried as GET(url, callback). Every
-- answer goes through the one decide-once path, so a double fire is harmless.
local HEADERS = setmetatable({ "Accept: application/json" }, {
    __call = function(_, status, body) return callback(status, body) end,
})

-- Calls fn after `sec` seconds via C_Timer, else an OnUpdate frame. False
-- when neither exists.
local function after(sec, fn)
    local ok = pcall(function() env.C_Timer.After(sec, fn) end)
    if ok then return true end
    return (pcall(function()
        local f, waited = env.CreateFrame("Frame"), 0
        f:SetScript("OnUpdate", function(self, elapsed)
            waited = waited + (tonumber(elapsed) or 0)
            if waited >= sec then
                self:SetScript("OnUpdate", nil)
                fn()
            end
        end)
    end))
end

local function start()
    if #KEYS ~= 2 then
        say("bootstrap was built without its keys -- refusing to run anything")
        return
    end
    if bot_running() then return end
    local state = root_state()
    if state == "present" then
        -- The normal install. NilName runs it; it updates itself.
        clean_legacy()
        return
    end
    if state == "unreadable" then
        say("cannot read files on this host -- the loader cannot be installed")
        return
    end
    if state == "damaged" then
        say(ROOT_NN .. " is damaged -- downloading a fresh copy")
    end
    local okg, http = pcall(function() return handle.HTTP end)
    local get
    if okg and http ~= nil then
        local ok2, g = pcall(function() return http.GET end)
        if ok2 then get = g end
    end
    if type(get) ~= "function" then return fall_back("download failed: no HTTP:GET") end
    local sent = pcall(get, http, ENDPOINT, HEADERS, callback)
    if not sent and not answered then sent = pcall(get, http, ENDPOINT, callback) end
    if not sent and not answered then return fall_back("download failed: HTTP:GET raised") end
    if answered then return end
    if not after(WAIT_SECONDS, function() pcall(stop_waiting, "no answer in " .. WAIT_SECONDS .. " s") end) then
        stop_waiting("no timer to wait with")
    end
end

-- A second copy of the stub in the same session does nothing: the first
-- claims ModLoadState.bootstrap (false = "the stub ran"; only a TABLE, set just
-- before the Require, tells the payload it was Required by us).
local okb, already = pcall(function() return load_state().bootstrap end)
if not okb then
    -- No UIParent: nowhere to record the boot and no double-boot guard. Say so once.
    say("bootstrap cannot reach the shared load state -- refusing to run anything")
elseif already == nil then
    load_state().bootstrap = false
    local ok, err = pcall(start)
    if not ok then say("bootstrap error: " .. tostring(err)) end
end
