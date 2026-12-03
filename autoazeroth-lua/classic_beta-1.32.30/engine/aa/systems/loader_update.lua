-- aa/systems/loader_update.lua -- the bot replaces its own stale loader.
--
-- Owner's requirement, stated more than once: "ship the loader ONCE and then
-- have the loader download the bot files, then the bot files can update the
-- loader if needed. ONE loader."
--
-- The engine updates itself every login. The loader does not: it is the file on
-- the customer's disk, and until now the only way to change it was to hand a
-- tester a new .nn. That is the gap this closes.
--
-- === WHY THIS FILE IS IN THE BUNDLE, NOT THE LOADER ===
--
-- It MUST be. A loader-side updater can only ever reach clients who already
-- installed a loader new enough to contain it -- which is precisely the set that
-- does not need updating. Engine 2.149.3 shipped bundle callers against a
-- loader-side provider and every client raised "attempt to call a nil value";
-- the same mistake here would be silent instead, and would strand exactly the
-- people it exists to serve.
--
-- === THE FAILURE THAT MATTERS ===
--
-- Overwriting the loader with a truncated or wrong file bricks the install: the
-- bot cannot boot, so it cannot fetch a replacement, and the customer has no way
-- back in without a manual re-download. So nothing is written until the bytes in
-- hand are proven to be a Lua 5.1 chunk of plausible size. Verify first, write
-- once, and on ANY doubt leave the working loader exactly where it is.
local Host, AA = ...

local LOG = "LoaderUpdate"

-- THE LOADER'S PRIVATE TABLE (preload, hash, trust): AA.Loader, which boot.lua
-- binds to Host.loader at boot, NOT Host.loader read now. MEASURED 2026-11-29 on
-- a shipped Daemonic loader (1a736ae5): after load AA.Host has every payload
-- field EXCEPT `loader` (raw and proxied nil), while AA.Loader.preload is the
-- table and AA.Loader.hash the baked hash. Reading Host.loader here made every
-- shipped Daemonic loader log "booted unbundled (dev install)" and never update,
-- and would have left the signature check with no trust root.
local function loaderTable()
    local L = AA and AA.Loader
    if L ~= nil then return L end
    return Host and Host.loader
end

local json = Host and Host.Utils and Host.Utils.JSON
local http = Host and Host.HTTP
local API = "https://autoazeroth.com"

-- A Lua 5.1 precompiled chunk: ESC "Lua" then version byte 0x51 ("Q"). Same
-- check tools/ship_loader.py makes on NilName's reply, for the same reason --
-- an error page or a JSON blob would otherwise be written out as a loader.
local MAGIC = string.char(27) .. "LuaQ"

-- Sanity floor. The real artifact is ~650 KB; anything under this is a
-- truncated transfer wearing the right first five bytes.
local MIN_BYTES = 100 * 1024

-- DAEMONIC SIGNED-LOADER LIMITS. tools/loader_signing.py READS THESE THREE LINES
-- (daemonic_limits) so the publish side refuses exactly what this client refuses
-- -- never edit the name or the "local NAME = <integer>" form, only the value.
-- The artifact is base64 text of the encrypted ~1 MB autoload (~1.4 MB); the cap
-- leaves >10x growth room while bounding the hashing work a bad answer can cost.
local DMC_MIN_BYTES = 102400
local DMC_MAX_BYTES = 16777216
local DMC_MAX_VERSION = 128

local Update = {}

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

-- Base64 decode. The loader is BINARY, so it cannot travel as text; the endpoint
-- stores and returns base64. Written here rather than assumed on Host.Utils
-- because this file has to work on every loader that can reach it, including
-- ones predating any such helper.
local function b64decode(data)
    if type(data) ~= "string" then return nil end
    data = data:gsub("[^" .. B64 .. "=]", "")
    local out, bits, nbits = {}, 0, 0
    for i = 1, #data do
        local c = data:sub(i, i)
        if c ~= "=" then
            local v = B64:find(c, 1, true)
            if not v then return nil end
            bits = bits * 64 + (v - 1)
            nbits = nbits + 6
            if nbits >= 8 then
                nbits = nbits - 8
                local byte = math.floor(bits / (2 ^ nbits))
                bits = bits - byte * (2 ^ nbits)
                out[#out + 1] = string.char(byte)
                -- Flush periodically: concatenating 650 KB one byte at a time at
                -- the end is what makes this look like a hang.
                if #out >= 4096 then
                    out = { table.concat(out) }
                end
            end
        end
    end
    return table.concat(out)
end

-- === WHICH GAME IS ASKING ================================================
--
-- MEASURED 2026-09-21: a retail client and a Classic Beta client ran against
-- one install, and BOTH asked for "the" loader. Each fetched it, wrote it over
-- the other's, and the other's next hash compare disagreed and wrote it back --
-- a loop, not a one-off. The bot directory is now per flavour, which stops the
-- two trampling each other on disk; this stops them asking the same question.
--
-- The SERVER MAY IGNORE IT for now, and that is fine and expected: this is the
-- client half, it costs one JSON field, and until it is sent there is nothing
-- server-side could key a per-flavour loader on. nil when the build is not
-- recognised -- an unknown flavour is not retail, and json.encode simply drops
-- the key rather than asserting a wrong answer.
local function flavour()
    local f
    pcall(function() f = AA.Flavour and AA.Flavour:Get() end)
    return (type(f) == "string" and f ~= "" and f) or nil
end

local function post(path, payload, cb)
    if not (http and json) then return cb(nil, "no transport") end
    http:POST(API .. path, json.encode(payload), function(status, data)
        if status ~= 200 then return cb(nil, "HTTP " .. tostring(status)) end
        local ok, decoded = pcall(json.decode, data or "")
        if not ok or type(decoded) ~= "table" then return cb(nil, "bad json") end
        if decoded.ok == false then return cb(nil, tostring(decoded.reason or "refused")) end
        cb(decoded)
    end)
end

-- Where the running loader lives. The name is fixed rather than discovered: the
-- file must keep the name the unlocker already auto-loads, or the replacement is
-- never run.
--
-- NilName auto-executes _-prefixed files from scripts\, so its loader is the
-- leading-slash, unlocker-base-dir form NilName's file natives expect.
--
-- Daemonic is different in BOTH respects (adapters/daemonic/payload.lua): its file
-- natives (dmc.ReadFile/WriteFile/FileExists, exposed to the engine as the bare
-- names via NATIVE_ENV) take paths RELATIVE TO THE EXE DIRECTORY -- not the
-- leading-slash "/scripts/..." form -- and its entry is an autoload file sitting
-- in the exe dir named autoload-<name>.lua (tools/bundle_loader.py's daemonic
-- out_name), not a file under scripts\. So the Daemonic target is the bare
-- exe-relative autoload name. (LIVE-CONFIRM: that FileExists/WriteFile on Daemonic
-- resolve this bare name against the exe dir -- see the report's assumptions.)
local LOADER_PATH = {
    nilname  = "/scripts/_autoazerothV2.nn",
    daemonic = "autoload-AutoAzerothV2.lua",
}

-- Scratch + backup paths for the staged write. Deliberately under logs/ and
-- NOT _-prefixed: NilName auto-executes _-prefixed files in scripts\, so a
-- scratch loader placed there would boot as a second bot. logs/ is written to
-- constantly and executed never.
local PROBE_PATH  = AA.ROOT .. "logs/loader.new"
local BACKUP_PATH = AA.ROOT .. "logs/loader.bak"

-- Write `data`, then read it back and require byte-for-byte equality. Returns
-- true only if the bytes on disk are exactly what we asked for. This is the one
-- primitive the staged write is built from: a WriteFile that returns true can
-- still have truncated at a NUL byte or short-written, and only a read-back
-- catches it. append=false is explicit -- a host defaulting to append would
-- corrupt the file and the read-back would then (correctly) fail.
local function writeVerified(p, data)
    local okW, wrote = pcall(WriteFile, p, data, false)
    if not (okW and wrote ~= false) then return false end
    local okR, back = pcall(ReadFile, p)
    return okR and type(back) == "string" and back == data
end

-- === DAEMONIC: NO "\27LuaQ" MAGIC -- VERIFY BY HASH, GATE BY SHAPE ==========
--
-- The shipped Daemonic loader is the autoload-*.lua Daemonic runs from its exe
-- dir, and it is a BASE64 ASCII TEXT blob: tools/bundle_loader.py emits the
-- plaintext autoload, then tools/encrypt_daemonic_loader.py runs it through
-- dmc.EncryptAutoLoad (the key lives in Daemonic's DLL) and the output is base64
-- ASCII -- NOT a "\27LuaQ" bytecode chunk and NOT readable Lua. tools/publish_
-- loader.py's validate_artifact states exactly this shape (B64_RE
-- ^[A-Za-z0-9+/=]+$, whitespace tolerated; rejects a Lua chunk), and this gate is
-- kept in step with it so client and server never disagree on what a loader is.
-- The blob is NEVER decrypted here: handing foreign ciphertext to a dmc decrypt
-- native crashes the client (memory dmc-decryptstring-crashes-client), and the
-- autoload decrypts itself in-client when Daemonic re-runs it on reload. So the
-- Daemonic path verifies three ways:
--
--   1. IDENTITY, BY HASH. EngineRelease.loaderHash is the digest bundle_loader.py
--      bakes into the loader as __AA_BUNDLE.hash and the Daemonic adapter carries
--      to Host.loader.hash (payload.lua: LD.hash = __AA_BUNDLE.hash; Host.loader =
--      LD). Check reads it as AA.Loader.hash, so "server hash ~= my baked hash" is
--      the entire staleness decision (Update._shouldUpdate) -- the same comparison
--      NilName makes, and host-agnostic: the digest is over the PLAINTEXT sources
--      + payload before encryption, so it is identical for both unlockers and the
--      encrypted bytes in hand cannot reproduce it. The authoritative "the RIGHT
--      loader landed" confirmation happens on the NEXT login, when the freshly
--      written loader decrypts, runs and republishes its baked hash; the two-try
--      budget in Check() bounds a wrong write exactly as it does for NilName.
--
--   2. INTEGRITY / SHAPE, BEFORE THE WRITE. A truncated transfer or an error page
--      (HTML, a JSON error) must not land on the boot loader. The artifact is pure
--      base64 text, so any byte outside the base64 alphabet (a '<', a '{', prose,
--      a NUL) proves the download is not a loader. That shape test plus a size
--      floor stands in for NilName's magic+size gate.
--
--   3. AUTHENTICITY, BY SIGNATURE, BEFORE THE WRITE. Shape and hash prove "a
--      plausible artifact", not "ours". An RSA signature under a key pinned in the
--      loader must verify over the exact bytes about to be written -- see "SIGNED,
--      LIKE THE NILNAME STUB" below (Update._verifyDaemonicSigned).

-- Does `s` look like a Daemonic encrypted loader -- base64 ASCII text? Whitespace
-- is allowed (line-wrapped base64); any other byte means it is not the artifact.
-- Matches publish_loader.py's B64_RE. Two gsubs, done in C, so it is cheap even at
-- ~1 MB.
function Update._looksAsciiBase64(s)
    if type(s) ~= "string" or s == "" then return false end
    local body = s:gsub("%s+", "")
    if body == "" then return false end
    local leftover = body:gsub("[A-Za-z0-9+/=]", "")
    return #leftover == 0
end

-- Is `bytes` a plausible loader artifact for this unlocker? PURE, no IO. Used both
-- for the freshly downloaded payload and for reading the current loader back as a
-- restore point. Returns ok(bool), reason(string).
function Update._validateLoaderBytes(unlocker, bytes)
    if type(bytes) ~= "string" then return false, "did not decode" end
    if unlocker == "daemonic" then
        -- A NilName bytecode chunk arriving on a Daemonic host is a server mix-up
        -- (publish_loader rejects the reverse) -- never write Lua bytecode as a
        -- Daemonic autoload.
        if bytes:sub(1, 5) == MAGIC then
            return false, "nilname bytecode chunk on a daemonic host"
        end
        if #bytes < DMC_MIN_BYTES then
            return false, string.format("only %d bytes, looks truncated", #bytes)
        end
        if #bytes > DMC_MAX_BYTES then
            return false, string.format("%d bytes, over the %d-byte cap", #bytes, DMC_MAX_BYTES)
        end
        if not Update._looksAsciiBase64(bytes) then
            return false, "not base64 text (error page or corrupt transfer)"
        end
        return true
    end
    -- nilname (and any other host that reaches here): the \27LuaQ chunk shape.
    if bytes:sub(1, 5) ~= MAGIC then
        return false, string.format("not a Lua chunk (%q)", bytes:sub(1, 5))
    end
    if #bytes < MIN_BYTES then
        return false, string.format("only %d bytes, looks truncated", #bytes)
    end
    return true
end

-- The staleness decision, PURE: should a loader whose baked hash is `mine` fetch
-- the server's `want`? One definition shared by Check (both unlockers) and the
-- offline test. An empty/absent server hash means "nobody has published one".
function Update._shouldUpdate(mine, want)
    if type(want) ~= "string" or want == "" then return false end
    return want ~= mine
end

-- Validate + stage-write a fetched loader, with ALL filesystem access behind the
-- injected `fs` so the decision-and-safety logic is unit-testable with no client
-- and no real IO (tools/test_loader_update_daemonic.lua). This is the same
-- "rehearse, back up, replace, restore-on-failure" dance NilName does inline in
-- Fetch; the Daemonic path routes through here so its one novel part -- shape
-- validation in place of a magic check -- is all that differs. NilName keeps its
-- proven inline body untouched.
--
-- fs = {
--   exists(path)         -> bool
--   read(path)           -> string | nil      (current loader == the restore copy)
--   writeVerified(p, d)  -> bool               (write + read-back byte equality)
--   probe, backup        -> scratch paths (never the live loader, never executed)
--   warn(fmt, ...)       -> nil                (optional)
-- }
-- Returns ok(bool), reason(string). Writes the live `path` ONLY on the happy path,
-- and never leaves it half-written: a failed real write is rolled back to the
-- bytes read at the start.
function Update._stageLoader(unlocker, path, bytes, fs)
    local warn = fs.warn or function() end

    -- EVERY GATE BEFORE ANY WRITE. Past the real write the old loader is gone, so
    -- anything doubtful is rejected here.
    local okV, why = Update._validateLoaderBytes(unlocker, bytes)
    if not okV then return false, why end

    -- REPLACE ONLY, NEVER CREATE. A wrong path would otherwise plant a second
    -- autoload that boots a second bot every login. (Same rule NilName keeps.)
    if not fs.exists(path) then
        return false, "no loader on disk, refusing to create one (dev/renamed install)"
    end

    -- The current loader is the restore copy, and reading it back as a valid
    -- artifact proves read round-trips on this host before we rely on it below.
    local old = fs.read(path)
    if not Update._validateLoaderBytes(unlocker, old) then
        return false, "cannot read the current loader as a valid artifact (no safe restore point)"
    end

    -- Rehearse on a non-executed scratch path first: if the host mangles the
    -- write we learn it here, not by destroying the boot file.
    if not fs.writeVerified(fs.probe, bytes) then
        return false, "scratch write did not verify (host may mangle writes)"
    end
    -- Best-effort backup the user could restore by hand; `old` is still in memory.
    if not fs.writeVerified(fs.backup, old) then
        warn("could not stage a backup at %s (continuing)", tostring(fs.backup))
    end
    -- The real, verified write -- FULL byte equality, so a same-length wrong write
    -- cannot pass.
    if not fs.writeVerified(path, bytes) then
        if fs.writeVerified(path, old) then
            return false, "live write did not verify, previous loader restored"
        end
        return false, "live write did not verify AND restore failed, copy logs\\loader.bak by hand"
    end
    return true, "ok"
end

-- === DAEMONIC: SIGNED, LIKE THE NILNAME STUB ===============================
--
-- Owner's requirement (2026-11-26): Daemonic loaders are signed and verified like
-- NilName's. The hash + shape gates above prove "a plausible artifact"; only a
-- signature proves "OUR artifact". So before ANY write the daemonic self-update
-- demands an RSA-2048 PKCS#1 v1.5 SHA-256 signature, under a key pinned IN THE
-- LOADER (Host.loader.trust, baked by tools/bundle_loader.py: the stub's own
-- crypto.lua + adapters/daemonic/loader_keys.lua), over
--
--     aa-loader|v1|daemonic|<version>|<sha256 lowercase hex>|<size decimal>
--
-- built from the sha256 WE compute over the decoded bytes and the byte count WE
-- measure -- never the server's claims (those are only cross-checked). The bytes
-- are exactly what gets written to the autoload: tools/publish_loader.py signs
-- the EncryptAutoLoad file it uploads, the site base64-wraps it, we decode once.
-- Same rules as adapters/nilname/bootstrap/_aa_boot.lua's reject_reason, and the
-- same one-way key rule: the first loader that verifies under the BACKUP key (and
-- not the primary) revokes the primary on this machine; from then on only the
-- backup is accepted. A missing / unreadable marker means NOT revoked.
--
-- No verifier, no keys, any error: REFUSE. There is no unsigned fallback. The
-- blob is never decrypted (dmc decrypt natives crash on foreign ciphertext).
--
-- PURE apart from the injected `rev` = { revoked() -> bool, revoke() }, so
-- tools/test_loader_update_daemonic.lua drives it with no client.
local SHA_PAT = "^" .. string.rep("[0-9a-f]", 64) .. "$"

local function daemonicRejectReason(res, bytes, trust, rev)
    if type(trust) ~= "table" or type(trust.crypto) ~= "table" or type(trust.keys) ~= "table"
            or type(trust.keys[1]) ~= "table" or type(trust.keys[2]) ~= "table" then
        return "this loader carries no signature verifier (refusing unsigned update)"
    end
    local C = trust.crypto
    if type(res) ~= "table" then return "reply is not an object" end
    if res.schema ~= 1 then return "schema is not 1" end
    if res.unlocker ~= "daemonic" then return "wrong unlocker" end
    local v = res.version
    if type(v) ~= "string" or #v > DMC_MAX_VERSION or not v:find("^[A-Za-z0-9._-]+$") then
        return "bad version"
    end
    if type(res.sha256) ~= "string" or not res.sha256:find(SHA_PAT) then return "bad sha256 field" end
    if type(res.size) ~= "number" or res.size ~= math.floor(res.size) then return "bad size field" end
    if type(res.sig) ~= "string" or res.sig == "" then return "no signature" end
    if type(bytes) ~= "string" then return "no loader bytes" end
    local n = #bytes
    if n ~= res.size then return "size mismatch" end
    local okShape, whyShape = Update._validateLoaderBytes("daemonic", bytes)
    if not okShape then return whyShape end
    local sig = C.b64decode(res.sig)
    if type(sig) ~= "string" or sig == "" then return "bad signature encoding" end
    local sha = C.sha256(bytes)
    if sha ~= res.sha256 then return "sha256 mismatch" end
    local msg = C.canonical("daemonic", v, sha, n)
    if not msg then return "could not build the signed message" end
    local revoked = false
    if type(rev) == "table" and type(rev.revoked) == "function" then
        local okR, r = pcall(rev.revoked)
        revoked = okR and r == true
    end
    if revoked then
        if not C.verify(msg, sig, { trust.keys[2] }) then
            return "signature does not verify (primary key revoked here)"
        end
        return nil
    end
    local which = C.verify_which(msg, sig, { trust.keys[1], trust.keys[2] })
    if which == nil then return "signature does not verify" end
    if which == 2 and type(rev) == "table" and type(rev.revoke) == "function" then
        pcall(rev.revoke)
    end
    return nil
end

-- ok(bool), reason(string). Fail-closed: an error anywhere is a rejection.
function Update._verifyDaemonicSigned(res, bytes, trust, rev)
    local ok, why = pcall(daemonicRejectReason, res, bytes, trust, rev)
    if not ok then return false, "verify error" end
    if why then return false, why end
    return true, "ok"
end

-- The whole daemonic apply, PURE given its injections: bound the wire size, decode
-- once, verify the signature, THEN the staged write. Nothing touches the live
-- loader unless the signature verified. b64 = the decoder (this file's).
function Update._applyDaemonic(res, path, fs, trust, rev, b64)
    if type(res) ~= "table" or type(res.loader) ~= "string" then
        return false, "no loader in the reply"
    end
    -- Cheap bound BEFORE decoding or hashing: the decoded size can never exceed
    -- 3/4 of the base64 length, so this caps the work a hostile answer costs.
    if #res.loader > math.ceil(DMC_MAX_BYTES / 3) * 4 + 1024 then
        return false, "reply too large"
    end
    local bytes = (b64 or b64decode)(res.loader)
    local okS, whyS = Update._verifyDaemonicSigned(res, bytes, trust, rev)
    if not okS then return false, "signature check failed: " .. tostring(whyS) end
    return Update._stageLoader("daemonic", path, bytes, fs)
end

-- The on-disk primary-revocation marker (see above). Under the bot root, beside
-- logs/, never executed. Missing / empty / unreadable = NOT revoked.
local REVOKED_DIR  = AA.ROOT .. "boot"
local REVOKED_PATH = REVOKED_DIR .. "/primary.revoked"
local function revocationIO()
    return {
        revoked = function()
            local ok, text = pcall(ReadFile, REVOKED_PATH)
            return ok and type(text) == "string" and text ~= ""
        end,
        revoke = function()
            pcall(CreateDirectory, REVOKED_DIR)
            pcall(WriteFile, REVOKED_PATH,
                "primary key revoked: a loader signed by the backup key verified\n", false)
            AA.Log:Warn(LOG, "a backup-signed loader verified: the primary signing key is now "
                .. "revoked on this machine")
        end,
    }
end

function Update:Check()
    -- A BOOT REQUIRED BY THE BOOTSTRAP STUB HAS NOTHING TO UPDATE. Since the
    -- owner's ruling of 2026-10-21 the stub only INSTALLS the loader: when
    -- /scripts/_autoazerothV2.nn is missing it downloads the newest signed
    -- one, writes it there and Requires it -- so on that boot the file was
    -- just written and is current. Every later boot is NilName auto-running
    -- that root file directly ("direct"), and this update keeps it current at
    -- LOADER_PATH.nilname, the same path; the stub, finding it present, never
    -- writes it, so the two never fight over the file.
    --
    -- Asked of THIS boot (Host.bootedVia, set by the payload), never of the
    -- global _G.__AA_BOOTSTRAP: a manual .nn that booted first shares the
    -- session with the stub, and reading the global made it skip ITS update
    -- too -- so an old manual loader was never replaced. nil (an older
    -- payload, another unlocker) is "not the stub": the update runs as before.
    local okV, via = pcall(function() return Host and Host.bootedVia end)
    if okV and via == "stub" then
        AA.Log:Debug(LOG, "running under the bootstrap stub, loader self-update skipped")
        return
    end

    -- NO BAKED HASH MEANS STALE, NOT "SKIP".
    --
    -- First instinct was to skip an un-hashed loader as uncomparable. That would
    -- have stranded every client already in the field: they are exactly the
    -- loaders predating this feature, so "cannot compare" would mean "never
    -- updates", and the first update would still have to be hand-delivered --
    -- the thing this exists to stop.
    --
    -- A loader with no hash is provably older than the build that started baking
    -- one, so it IS out of date. The sentinel below is never equal to any real
    -- digest, so it reads as a mismatch and updates. Every gate on the fetch
    -- path still applies, so a bad download still cannot replace a working file.
    -- The baked hash rides on the private loader table; a loader from before
    -- that put it on _G.__AA_LOADER_HASH (AA.Loader falls back to it).
    local mine = (AA.Loader and AA.Loader.hash) or __AA_LOADER_HASH
    if type(mine) ~= "string" or mine == "" then
        mine = "(none)"
    end

    local token = AA.Auth and AA.Auth._sessionToken
    if not token then return end
    local unlocker = Host.unlocker or AA.UNLOCKER

    -- NILNAME + DAEMONIC. NilName's artifact is a "\27LuaQ" bytecode chunk, gated
    -- by that magic in Update:Fetch. Daemonic's is a base64 ASCII blob with no
    -- magic, gated by hash + shape in Update:FetchDaemonic (the two paths diverge
    -- only in validation and in finishing with a reload). Any OTHER host has no
    -- published loader shape we can safely verify, so say so once and stop.
    if unlocker ~= "nilname" and unlocker ~= "daemonic" then
        AA.Log:Debug(LOG, "loader self-update supports nilname and daemonic only (host is %s)",
            tostring(unlocker))
        return
    end

    local path = LOADER_PATH[unlocker]
    if not path then
        AA.Log:Debug(LOG, "no loader path known for %s, skipping", tostring(unlocker))
        return
    end

    -- DEV / RENAMED INSTALL: no .nn on disk means we boot from the plaintext dev
    -- entry (_autoazerothV2.lua), not the shipped loader. Fetch replaces the .nn
    -- ONLY and refuses to CREATE one -- so on a dev install the update can never
    -- apply. Checking here, BEFORE the attempt counter, means a dev install skips
    -- silently instead of burning its two tries and warning "failed to apply"
    -- every session (owner asked 2026-08-10). Real clients have the .nn, so this
    -- is transparent to them; Fetch keeps its own replace-only guard as well.
    --
    -- DAEMONIC DEV: the plaintext dev entry (adapters/daemonic/autoload-
    -- AutoAzerothV2.lua) has the SAME filename as the shipped encrypted loader,
    -- so the file-presence test below cannot tell them apart and the update
    -- would try (and, correctly, refuse) to overwrite the dev stub every login:
    -- "cannot read the current loader as a valid artifact". A shipped Daemonic
    -- loader always carries tools/bundle_loader.py's __AA_BUNDLE, which the
    -- payload exposes as Host.loader.preload; the dev stub runs the on-disk
    -- payload with no bundle, so no preload means a dev install.
    if unlocker == "daemonic" then
        local okP, bundled = pcall(function() local L = loaderTable(); return L and L.preload ~= nil end)
        if not (okP and bundled) then
            AA.Log:Debug(LOG, "daemonic payload booted unbundled (dev install), self-update not applicable")
            return
        end
    end
    local okX, present = pcall(function() return FileExists(path) end)
    if not (okX and present) then
        AA.Log:Debug(LOG, "no %s on disk (dev/renamed install), self-update not applicable", path)
        return
    end

    -- GIVE UP AFTER TWO ATTEMPTS AT THE SAME TARGET.
    --
    -- Every failure mode here loops: a wrong path, a hash the artifact does not
    -- actually carry, a stale upload. Without a counter the client re-downloads
    -- 660 KB and rewrites its boot file on EVERY login, indefinitely, each
    -- iteration another chance to write a bad file. Persisted, so it survives
    -- the reload the prompt asks for.
    local MAX_TRIES = 2
    local cfgKey = "loader.update.tries"
    local tries = (AA.Config and AA.Config:Get(cfgKey)) or {}
    if type(tries) ~= "table" then tries = {} end
    self._tries, self._cfgKey = tries, cfgKey

    post("/api/engine/manifest",
        { session_token = token, unlocker = unlocker, flavour = flavour() },
        function(res, err)
            if not res then
                AA.Log:Debug(LOG, "manifest unavailable (%s)", tostring(err))
                return
            end
            local want = res.loaderHash
            if type(want) ~= "string" or want == "" then
                -- No hash recorded server-side yet. Silence is correct: it means
                -- nobody has published one, not that this client is stale.
                return
            end
            if not Update._shouldUpdate(mine, want) then
                AA.Log:Debug(LOG, "loader is current (%s)", mine)
                -- The auto-reload landed: a later update may reload again.
                if AA.Config and AA.Config:Get("loader.update.reloadedFor") ~= nil then
                    pcall(function() AA.Config:Set("loader.update.reloadedFor", nil) end)
                end
                return
            end
            local n = tonumber(tries[want]) or 0
            if n >= MAX_TRIES then
                AA.Log:Warn(LOG, "loader %s has failed to apply %d time(s), "
                    .. "giving up. Reinstall the loader by hand.", want, n)
                return
            end
            tries[want] = n + 1
            if AA.Config then pcall(function() AA.Config:Set(cfgKey, tries) end) end

            AA.Log:Info(LOG, "loader is out of date (have %s, want %s), updating "
                .. "(attempt %d/%d)", mine, want, n + 1, MAX_TRIES)
            if unlocker == "daemonic" then
                self:FetchDaemonic(token, unlocker, path, want)
            else
                self:Fetch(token, unlocker, path, want)
            end
        end)
end

function Update:Fetch(token, unlocker, path, want)
    post("/api/engine/loader",
        { session_token = token, unlocker = unlocker, flavour = flavour() },
        function(res, err)
            if not res or type(res.loader) ~= "string" then
                AA.Log:Warn(LOG, "could not fetch loader: %s", tostring(err))
                return
            end

            local bytes = b64decode(res.loader)
            if type(bytes) ~= "string" then
                AA.Log:Warn(LOG, "loader payload did not decode, keeping current loader")
                return
            end

            -- EVERY GATE BEFORE THE WRITE. Past this point the old loader is
            -- gone, so anything doubtful must be rejected here rather than
            -- discovered afterwards.
            if bytes:sub(1, 5) ~= MAGIC then
                AA.Log:Warn(LOG, "loader payload is not a Lua chunk (%q), keeping current loader",
                    bytes:sub(1, 5))
                return
            end
            if #bytes < MIN_BYTES then
                AA.Log:Warn(LOG, "loader payload is only %d bytes and looks truncated, keeping current loader",
                    #bytes)
                return
            end

            -- REPLACE ONLY. NEVER CREATE.
            --
            -- LOADER_PATH is a guess at the installed filename. If it is wrong
            -- -- a dev deploy (_autoazerothV2.lua, no .nn), a plaintext tester
            -- build, or a renamed file -- writing it CREATES A SECOND LOADER.
            -- NilName auto-executes every _-prefixed file in scripts\, so the
            -- client would then boot two complete bots: two AA trees, two auth
            -- flows, two 31 MB downloads. And the original still has no baked
            -- hash, so it repeats every single login, forever.
            --
            -- Refusing to create turns all of that into one log line.
            local okE, exists = pcall(function() return FileExists(path) end)
            if not (okE and exists) then
                AA.Log:Warn(LOG, "no loader at %s, refusing to create one "
                    .. "(dev deploy or renamed install)", path)
                return
            end

            -- === STAGED WRITE: rehearse, back up, then replace ===
            --
            -- Overwriting the live loader in place is the one operation that can
            -- brick the install: a crash mid-write (power loss, the watchdog
            -- killing the ~1s decode, a short write) leaves a corrupt boot file,
            -- the bot cannot start, so it cannot fetch a replacement, and there
            -- is nothing in-process to repair it. adapters/nilname/
            -- _autoazerothV2.lua:20-26 documents exactly this hazard. So nothing
            -- destructive happens until the write primitive has been proven on a
            -- throwaway file AND a restore copy exists.

            -- 1. Read the current loader. It is the restore copy, and reading it
            --    back as a valid chunk proves ReadFile round-trips binary on
            --    THIS host before we rely on that below.
            local okOld, old = pcall(ReadFile, path)
            if not (okOld and type(old) == "string"
                    and old:sub(1, 5) == MAGIC and #old >= MIN_BYTES) then
                AA.Log:Warn(LOG, "cannot read the current loader as a valid chunk"
                    .. ", refusing to replace it (no safe restore point)")
                return
            end

            -- 2. Rehearse on a NON-EXECUTED scratch path. If WriteFile mangles
            --    this binary on this host, we discover it on logs/loader.new,
            --    not by destroying the boot file.
            if not writeVerified(PROBE_PATH, bytes) then
                AA.Log:Warn(LOG, "scratch write did not verify (host may mangle"
                    .. " binary writes), keeping current loader")
                return
            end

            -- 3. Keep a restore copy the user could rename by hand. Best-effort:
            --    if this fails we still have `old` in memory for step 5.
            if not writeVerified(BACKUP_PATH, old) then
                AA.Log:Warn(LOG, "could not stage a backup at %s (continuing)", BACKUP_PATH)
            end

            -- 4. The real write, verified. FULL byte equality -- a same-length
            --    wrong write must not pass.
            if not writeVerified(path, bytes) then
                -- 5. Put the working loader back. We have `old` in memory.
                AA.Log:Error(LOG, "live loader write did not verify, restoring the previous loader")
                if writeVerified(path, old) then
                    AA.Log:Info(LOG, "previous loader restored; will retry next login")
                else
                    AA.Log:Error(LOG, "restore failed. If the bot does not start,"
                        .. " copy logs\\loader.bak over the loader by hand")
                end
                return
            end

            -- Clear the counter only on a VERIFIED write, so the two attempts
            -- are spent on real failures rather than on successes.
            if self._tries and self._cfgKey and AA.Config then
                self._tries[want] = nil
                pcall(function() AA.Config:Set(self._cfgKey, self._tries) end)
            end

            AA.LOADER_HASH_PENDING = want
            AA.Log:Info(LOG, "loader updated to %s (%d bytes)", want, #bytes)

            -- ONE AUTOMATIC RELOAD PER TARGET (owner, 2026-10-21: "can we force a
            -- reload after the loader has updated"). Persisted, because the
            -- danger is a loop: a published hash this artifact does not actually
            -- carry would read as stale again after the reload, update again
            -- (the counter was just cleared) and reload again, for ever. The
            -- second time round for the same `want` we only ask.
            local rKey = "loader.update.reloadedFor"
            local done
            pcall(function() done = AA.Config and AA.Config:Get(rKey) end)
            if done == want then
                pcall(print, "|cff00ff00[AutoAzeroth]|r Loader updated -- type /reload to finish.")
                return
            end
            if AA.Config then pcall(function() AA.Config:Set(rKey, want) end) end
            Update:ReloadSoon()
        end)
end

-- Reload once it is safe: never in combat or dead (a reload there is the
-- stuck-UI risk), and with a visible countdown so it is not a surprise.
local RELOAD_DELAY = 5
function Update:ReloadSoon()
    if self._reloading then return end
    self._reloading = true
    local said
    local function busy()
        local c, d = false, false
        pcall(function() c = InCombatLockdown() or UnitAffectingCombat("player") end)
        pcall(function() d = UnitIsDeadOrGhost("player") end)
        return c or d
    end
    local function reload()
        if busy() then return C_Timer.After(2, reload) end
        local H = AA.Host
        -- Hand Unlock the CLIENT'S function, never Host.ReloadUI. On NilName that is
        -- the Host's wrapper closure, and a loader from before dc0812297 (2026-11-20)
        -- passes it to Unlock as-is: the wrapper's inner call runs tainted and the
        -- client answers "ADDON_ACTION_BLOCKED: *** ForceTaint_Strong *** | Reload()"
        -- (owner screenshot 2026-11-28, fcb71b8 -> e3e73afa). This reload is the one
        -- Unlock call that by definition runs on an out-of-date loader, so it cannot
        -- rely on the loader's unwrap. A plain function passes through every loader.
        -- Each host gets the form MEASURED there first: dmc.SecureCode(ReloadUI) on
        -- Daemonic (2026-11-25), Unlock(C_UI.Reload) on NilName.
        local cui = (type(C_UI) == "table" and type(C_UI.Reload) == "function") and C_UI.Reload or nil
        local rui = (type(ReloadUI) == "function") and ReloadUI or nil
        local fn
        if H and H.name == "daemonic" then fn = rui or cui else fn = cui or rui end
        if not (H and type(H.Unlock) == "function" and fn) then
            AA.Log:Debug("LoaderUpdate", "ReloadUI refused: Unlock or the client's reload is unavailable.")
            return
        end
        pcall(H.Unlock, fn)
    end
    local function wait()
        if busy() then
            if not said then
                said = true
                pcall(print, "|cff00ff00[AutoAzeroth]|r Loader updated -- reloading once you are out of combat.")
            end
            return C_Timer.After(2, wait)
        end
        pcall(print, ("|cff00ff00[AutoAzeroth]|r Loader updated -- reloading in %d seconds."):format(RELOAD_DELAY))
        C_Timer.After(RELOAD_DELAY, reload)
    end
    wait()
end

-- The Daemonic sibling of Fetch. Same endpoint and transport as NilName; the
-- differences are validation (hash + shape, never magic, never decrypt) and that
-- the finished write ends in a real reload because Daemonic re-runs its exe-dir
-- autoloads on ReloadUI (measured 2026-11-25). The validate + staged-write safety
-- lives in Update._stageLoader, driven here with real filesystem closures and in
-- the offline test with in-memory stubs. The reload / one-reload-per-target tail
-- is the same as Fetch, so the two never differ on that hazard.
function Update:FetchDaemonic(token, unlocker, path, want)
    post("/api/engine/loader",
        { session_token = token, unlocker = unlocker, flavour = flavour() },
        function(res, err)
            if not res or type(res.loader) ~= "string" then
                AA.Log:Warn(LOG, "could not fetch loader: %s", tostring(err))
                return
            end

            -- Same transport as NilName: the artifact travels base64-wrapped (the
            -- publish side base64s the file bytes regardless of content) and is
            -- decoded once here. For Daemonic the decoded bytes are THEMSELVES the
            -- base64-ASCII encrypted autoload (dmc.EncryptAutoLoad output);
            -- _stageLoader validates them by shape, NEVER by decrypt. Writing that
            -- encrypted text to the exe-dir autoload is enough -- Daemonic decrypts
            -- and re-runs its autoloads on the reload below.
            --
            -- SIGNED: _applyDaemonic verifies the RSA signature (the reply's sig /
            -- version / sha256 / size, served beside the bytes by /api/engine/loader)
            -- under the keys THIS loader pinned, over OUR hash and length, before
            -- _stageLoader may write anything. No trust root -> no update.
            local trust
            pcall(function() local L = loaderTable(); trust = L and L.trust end)

            local fs = {
                exists = function(p)
                    local ok, r = pcall(function() return FileExists(p) end)
                    return (ok and r) and true or false
                end,
                read = function(p)
                    local ok, r = pcall(ReadFile, p)
                    if ok and type(r) == "string" then return r end
                    return nil
                end,
                writeVerified = writeVerified,
                probe  = PROBE_PATH,
                backup = BACKUP_PATH,
                warn   = function(fmt, ...) AA.Log:Warn(LOG, fmt, ...) end,
            }

            local ok, reason = Update._applyDaemonic(res, path, fs, trust, revocationIO())
            if not ok then
                AA.Log:Warn(LOG, "daemonic loader not applied (%s), keeping current loader",
                    tostring(reason))
                return
            end

            -- Clear the attempt counter only on a VERIFIED write, so the two tries
            -- are spent on real failures rather than on successes.
            if self._tries and self._cfgKey and AA.Config then
                self._tries[want] = nil
                pcall(function() AA.Config:Set(self._cfgKey, self._tries) end)
            end

            AA.LOADER_HASH_PENDING = want
            AA.Log:Info(LOG, "daemonic loader updated to %s (%d bytes, signature verified)",
                want, tonumber(res.size) or 0)

            -- ONE AUTOMATIC RELOAD PER TARGET, identical to Fetch: a published hash
            -- the artifact does not actually carry would read as stale again after
            -- the reload and loop, so the second time round for the same `want` we
            -- only ask. ReloadSoon is host-agnostic (AA.Host.Unlock + Host.ReloadUI,
            -- never ReloadGame) and waits out combat/death.
            local rKey = "loader.update.reloadedFor"
            local done
            pcall(function() done = AA.Config and AA.Config:Get(rKey) end)
            if done == want then
                pcall(print, "|cff00ff00[AutoAzeroth]|r Loader updated -- type /reload to finish.")
                return
            end
            if AA.Config then pcall(function() AA.Config:Set(rKey, want) end) end
            Update:ReloadSoon()
        end)
end

AA.LoaderUpdate = Update
return Update
