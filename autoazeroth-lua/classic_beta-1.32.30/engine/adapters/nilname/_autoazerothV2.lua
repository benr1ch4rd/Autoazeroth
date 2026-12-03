-- adapters/nilname/_autoazerothV2.lua -- THE STUB. Shipped once, never updated.
--
-- NilName auto-executes any `_`-prefixed file in scripts/, so THIS is the file a
-- customer installs, and the only one they ever install. It does four things:
--
--   1. read the loader payload from disk
--   2. verify it against a hash baked in below
--   3. execute it, handing over the raw unlocker handle
--   4. on any failure, fall back to the previous known-good payload
--
-- Everything else -- the proxy Host, the CLEU reader, the Require override, the
-- engine boot -- lives in the PAYLOAD, which is replaceable. See
-- docs/superpowers/specs/2026-08-08-engine-delivery-pipeline-design.md [4a].
--
-- === WHY A STUB AT ALL ===
--
-- Owner: "we want to ship the loader ONCE ... then the bot files can update the
-- loader if needed? ONE loader." Making that safe needs the file the unlocker
-- EXECUTES to be the one file nothing ever rewrites.
--
-- RenameFile is DAEMONIC-ONLY (MD/03-api/unlocker-apis.md :145). On NilName the
-- only way to replace a file is a non-atomic WriteFile, so overwriting the live
-- entry means a crash mid-write leaves a corrupt entry, no bot, and nothing
-- running that could repair it. Splitting stub from payload makes the
-- interruptible write land on a file that is NOT the entry point, and a
-- half-written payload simply fails verification and boots the previous one.
--
-- === EDITING THIS FILE ===
--
-- Don't, except to fix a defect in these ~70 lines. Every customer carries their
-- own copy and updating it means asking them to reinstall. That constraint is
-- the reason it is this small: it is meant to be auditable in one screen and
-- correct forever.
--
-- ONE DEFECT HAS BEEN FIXED SINCE: the bot directory is now chosen per GAME
-- FLAVOUR. See the block below for what that cost and why it had to happen here.
--
-- PAYLOAD_FINGERPRINT is stamped by tools/stamp_loader.py -- do not hand-edit it.

local rawHandle = ...

-- === DEV-ONLY PROOF: SNAPSHOT THE CLIENT'S _G BEFORE ANYTHING OF OURS RUNS ===
--
-- This is the plaintext DEV stub; the shipped .nn is built from the payload and
-- never carries this. It keeps a shallow copy of the real _G (key -> value, so
-- both the key set and each value's identity can be compared later) and of the
-- two slash tables, and hands it to the engine ONLY through the loader's private
-- table (LOADER.preG ...), never as a global. tools/probes/global_diff.lua reads
-- it back through AA.Loader.preG and lists what has been added, removed or
-- replaced on the client's _G since.
local PRE_G, PRE_SLASH, PRE_HASH = {}, {}, {}
pcall(function()
    local G = getfenv(0)
    for k, v in pairs(G) do PRE_G[k] = v end
    if type(G.SlashCmdList) == "table" then for k, v in pairs(G.SlashCmdList) do PRE_SLASH[k] = v end end
    if type(G.hash_SlashCmdList) == "table" then for k, v in pairs(G.hash_SlashCmdList) do PRE_HASH[k] = v end end
end)

-- === ONE BOT DIRECTORY PER FLAVOUR =======================================
--
-- Retail and Classic Beta can be installed side by side, and BOTH auto-execute
-- this file out of the same scripts\ folder. With one shared bot directory they
-- fought over everything on it -- measured 2026-09-21:
--
--   * the LOADER: each client fetched "the" loader and wrote it over the
--     other's, whose hash compare then disagreed and wrote it back. A loop.
--   * logs/aa.log: one file, two writers.
--   * agent/: one directory, two pollers -- six identical probes, four answered
--     by Classic and two by retail.
--
-- So the tree is per flavour:  /scripts/autoazerothV2/<flavour>/...
-- and logs/, config/ and agent/ follow it automatically.
--
-- THE FLAVOUR IS DERIVED HERE rather than read from aa/core/flavour.lua,
-- because nothing is loaded yet -- this file is what loads it. The rules below
-- are a copy of that file's RULES table; aa/core/flavour.lua stays the
-- authority and the two must be kept in step.
local BASE = "/scripts/autoazerothV2"

-- `min`/`max` are INCLUSIVE minor bounds within that major, first match wins.
-- Retail is a floor rather than a list so a new expansion needs no edit here --
-- which matters more in this file than anywhere else, since editing it means
-- asking every customer to reinstall.
local FLAVOUR_RULES = {
    { flavour = "classic_era",  major = 1, min = 0,  max = 30 },
    { flavour = "classic_beta", major = 1, min = 31, max = 99 },
    { flavour = "anniversary",  major = 2 },
    { flavour = "classic",      major = 5 },
    { flavour = "retail",       major = 9, open = true },
}

-- nil when the build cannot be recognised, and NIL IS NOT RETAIL: the caller
-- falls back to the flat layout rather than guessing a directory. Everything is
-- pcall'd because GetBuildInfo may not even be resolvable from this chunk
-- environment, and "I could not ask" must not be a boot failure.
local function detectFlavour()
    local ok, version, _, _, iface = pcall(GetBuildInfo)
    if not ok then return nil end
    local maj, min
    if type(version) == "string" then
        maj, min = version:match("^(%d+)%.(%d+)")
        maj, min = tonumber(maj), tonumber(min)
    end
    -- Same arithmetic as the version string, so the two always agree:
    -- interface == major*10000 + minor*100 + patch.
    iface = tonumber(iface)
    if not maj and iface and iface > 0 then
        maj = math.floor(iface / 10000)
        min = math.floor((iface % 10000) / 100)
    end
    if not maj then return nil end
    for i = 1, #FLAVOUR_RULES do
        local r = FLAVOUR_RULES[i]
        if r.open then
            if maj >= r.major then return r.flavour end
        elseif maj == r.major then
            if not r.min then return r.flavour end
            if min and min >= r.min and min <= r.max then return r.flavour end
        end
    end
    return nil
end

local FLAVOUR = detectFlavour()

-- Candidate roots, most specific first. THE FLAT LAYOUT IS ALWAYS THE LAST
-- CANDIDATE and that is not optional: a half-migrated install, an unrecognised
-- build, and every customer still on the old one-directory layout must still
-- boot. It is also what makes this change reversible -- redeploy flat and the
-- next login finds it.
local ROOTS = {}
if FLAVOUR then ROOTS[#ROOTS + 1] = BASE .. "/" .. FLAVOUR end
ROOTS[#ROOTS + 1] = BASE

-- STAMP:BEGIN -- generated, do not edit by hand
local PAYLOAD_FINGERPRINT = "52878:3116889501"
-- STAMP:END

-- ReadFile is the client's own global function: read off the real global table with getfenv(0),
-- the same handle the dev snapshot above uses (no `_G` name), with the chunk-env name as the
-- fallback. Identical result to the lookup this replaces.
local readFile = rawget(getfenv(0), "ReadFile") or ReadFile

-- === INTEGRITY: ADLER-32 + EXACT LENGTH, NOT A CRYPTOGRAPHIC HASH ===
--
-- This is a deliberate DOWNGRADE from the sha256 the first version attempted,
-- and the reasoning matters more than the code.
--
-- WHAT WAS TRIED: <ns>.Utils.sha per unlocker-apis.md [UNL-2.12], under both
-- documented namespace spellings (`NoName` and `Nn`), on _G and as a chunk-env
-- global -- four lookups. Measured on a live client 2026-08-08: unreachable
-- from the auto-exec chunk environment in every combination. The verification
-- was therefore DECORATIVE -- it fell through to "unverifiable" and booted
-- unchecked every single time, while the file's own comments claimed to be a
-- trust anchor.
--
-- WHY NOT SHIP A PURE-LUA SHA-256 INSTEAD: because it would defend against a
-- threat this file cannot defend against anyway. The stub is PLAINTEXT ON THE
-- USER'S OWN DISK. Anyone able to rewrite payload.lua can rewrite the stub's
-- expected hash in the same breath. Anti-tamper needs a trust anchor the
-- attacker cannot edit; there isn't one here, and adding 80 lines of bit
-- manipulation would have bought the APPEARANCE of one.
--
-- WHAT THIS ACTUALLY DEFENDS AGAINST, which is the threat that motivated the
-- whole stub/payload split: a HALF-WRITTEN PAYLOAD. RenameFile is
-- Daemonic-only, so a NilName self-update is a non-atomic WriteFile; interrupt
-- it and the payload is truncated or partial. Length plus Adler-32 catches
-- that completely, and catches accidental corruption besides.
--
-- Adler-32 specifically: two running sums mod 65521, additions only. No bitops,
-- no 32-bit multiply, so it cannot lose precision in Lua's doubles -- which a
-- naive FNV-1a would, since 32-bit * 16777619 overruns the 53-bit mantissa.
local MOD_ADLER = 65521

local function adler32(s)
    local a, b = 1, 0
    -- Chunked so the inner sums cannot approach 2^53 before the modulo. 5552 is
    -- the standard bound: the largest n where 255*n*(n+1)/2 + (n+1)*(65520) still
    -- fits comfortably.
    local i, n = 1, #s
    while i <= n do
        local stop = math.min(i + 5551, n)
        for j = i, stop do
            a = a + s:byte(j)
            b = b + a
        end
        a = a % MOD_ADLER
        b = b % MOD_ADLER
        i = stop + 1
    end
    return b * 65536 + a
end

-- The stamp is "<length>:<adler32>". Both, because a checksum alone can collide
-- and a length alone misses in-place corruption; together they make a truncated
-- or partially-written file essentially impossible to pass.
local function fingerprint(s)
    return tostring(#s) .. ":" .. tostring(adler32(s))
end

local function report(msg)
    pcall(print, "|cffFFD100[AutoAzeroth]|r " .. msg)
end

-- === LEAVE A RECORD OF WHAT THIS FILE DECIDED ===
--
-- The stub runs BEFORE the engine exists, so it has no logger: report() is a
-- bare print into the chat frame, which leaves nothing on disk. That made the
-- verification result unobservable after the fact -- and on 2026-08-08 I
-- mistook "no message in aa.log" for "the hash check passed", when aa.log
-- could not have contained a stub message under any circumstances.
--
-- So the outcome is parked in LOADER, a private table handed to the payload as
-- vararg #3 and carried to the engine on Host.loader (AA.Loader there), where
-- it is put in the log properly. Support question "did your loader verify?"
-- becomes answerable instead of a guess.
--
-- It used to be _G.AA_LOADER, because the stub's chunk env is not reachable from
-- the engine. The payload IS reachable (it is Required with the handle and this
-- table), so nothing AA-named needs to sit on the client's globals any more.
local LOADER = {}
LOADER.preG, LOADER.preSlash, LOADER.preHash = PRE_G, PRE_SLASH, PRE_HASH
local function record(state, detail, path)
    LOADER.verified, LOADER.detail, LOADER.path = state, detail, path
    LOADER.recorded = true
end

-- === THE FAILURE POLICY, AND IT IS THE WHOLE DESIGN OF THIS FILE ===
--
--   hash MISMATCH        -> REFUSE. Real evidence the payload is not ours.
--   compile failure      -> REFUSE. Definitely broken.
--   unreadable           -> REFUSE. Nothing to run.
--   NO HASHER AVAILABLE  -> BOOT ANYWAY, loudly.
--
-- That last line is the one that matters, and it is a correction. The first
-- version of this stub refused to boot when it could not obtain a sha256 --
-- and on 2026-08-08 it did exactly that on a live client, mid-session, because
-- the hash function was resolved from the wrong environment. The bot went down
-- with nothing running to say why, which is the single worst outcome this file
-- can produce.
--
-- "I cannot verify" is an environment limitation. It is NOT evidence that
-- anything is wrong, and treating the two the same converts every unknown into
-- a brick. A tampering-proof bot that will not start protects nobody.
local function loadVerified(path, expect)
    local src = readFile and readFile(path)
    if type(src) ~= "string" or src == "" then return nil, "unreadable" end

    if expect and expect ~= "0:0" then
        local got = fingerprint(src)
        if got ~= expect then
            return nil, "fingerprint mismatch (have " .. got .. ", want " .. expect .. ")"
        end
    end

    local chunk, err = loadstring(src, "@" .. path)
    if not chunk then return nil, "compile failed: " .. tostring(err) end
    if expect and not LOADER.recorded then record("ok", "length+adler32 matched", path) end

    -- === THE PAYLOAD MUST INHERIT THIS FILE'S ENVIRONMENT ===
    --
    -- loadstring gives the new chunk _G, and on NilName the natives -- Unlock,
    -- ObjectPosition, ReadFile, all 51 of them -- are CHUNK-ENV globals of the
    -- auto-executed file, NOT _G entries. So a plain loadstring'd payload sees
    -- none of them.
    --
    -- Measured 2026-08-08, and it is unmistakable in the boot log:
    --     natives: 0/51 promoted from the chunk env     (was 49/51)
    -- followed by taint.lua:56 calling a nil native.
    --
    -- The payload's own header said so all along -- "the only one that runs in
    -- the unlocker's own chunk environment" -- and splitting stub from payload
    -- is precisely what broke that property. setfenv hands it back.
    setfenv(chunk, getfenv(1))
    return chunk
end

-- === PICK THE ROOT BY TRYING TO LOAD FROM IT =============================
--
-- The test for "is this layout installed?" is the payload read itself, so there
-- is no second thing to keep in sync and no dependency on FileExists being
-- reachable from this chunk environment.
--
-- EVERY CANDIDATE IS STILL FINGERPRINT-CHECKED, so moving on after a failure
-- gives nothing away: whatever finally boots matched the stamp exactly. The
-- earlier version of this loop refused outright on a mismatch, reasoning that a
-- bad payload is evidence rather than an absence -- but with two candidate trees
-- the OVERWHELMINGLY likely cause of a mismatch is a STALE directory left beside
-- a good one, and refusing there turns "one tree is out of date" into "no bot,
-- and nothing running to say why". That is the single worst outcome this file
-- can produce, and it has already happened once (2026-08-08).
--
-- So: keep looking, but SAY SO. A payload that is present and wrong is reported
-- every time; only a directory that is simply not there passes in silence,
-- because that is the ordinary case on any install with one flavour deployed.
local BOT, chunk, why
for i = 1, #ROOTS do
    local p = ROOTS[i] .. "/adapters/nilname/payload.lua"
    local got, reason = loadVerified(p, PAYLOAD_FINGERPRINT)
    if got then
        BOT, chunk = ROOTS[i], got
        break
    end
    why = reason
    if reason ~= "unreadable" then
        report("loader payload at " .. p .. " rejected (" .. tostring(reason) .. ")")
    end
end

-- Nothing verified anywhere. Last resort: the previous known-good payload, in
-- the same order, and unverified by design -- at this point a bot that boots
-- old code beats a bot that does not boot.
if not chunk then
    report("no verified loader payload -- trying previous")
    for i = 1, #ROOTS do
        local prev = ROOTS[i] .. "/adapters/nilname/payload.previous.lua"
        local got, reason = loadVerified(prev, nil)
        if got then
            BOT, chunk = ROOTS[i], got
            record("fallback", tostring(why), prev)
            report("booted the PREVIOUS loader payload. Update as soon as you can.")
            break
        end
        why = reason
    end
end

if not chunk then
    report("|cffFF4545no usable loader payload|r (" .. tostring(why) .. "). "
        .. "Reinstall from the install channel.")
    return
end

-- Which tree actually answered, and what this file thought the client was.
-- Support question "why is my Classic client running retail's files?" becomes
-- one probe instead of a guess.
LOADER.root = BOT
LOADER.flavour = FLAVOUR or "(unrecognised build)"
LOADER.layout = (BOT == BASE) and "flat" or "per-flavour"

-- BOT is vararg #2: the payload is the only other code that runs before the
-- engine exists, so it is where the root has to be published from.
return chunk(rawHandle, BOT, LOADER)
