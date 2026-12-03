-- adapters/nilname/bootstrap/crypto.lua
--
-- The bootstrap stub's crypto core: SHA-256, base64 decode, and RSA PKCS#1
-- v1.5 SHA-256 signature verify. Pure Lua 5.1, ASCII only, no globals written.
-- The stub (_aa_boot.lua) embeds this file verbatim and NEVER changes, so this
-- code must stay correct against every future loader we sign.
--
--   local C = <this chunk>()
--   C.sha256(bytes)            -> 64-char lowercase hex
--   C.sha256_bin(bytes)        -> 32 raw bytes
--   C.b64decode(text)          -> bytes, or nil on any malformed input
--   C.canonical(unlocker, version, sha256hex, size) -> the signed message
--   C.verify(message, sigBytes, key | {key, key, ...}) -> true / false
--   C.backend                  -> "bit" (client bit library, variadic bxor),
--                                 "bit2" (2-argument bxor) or "lua" (no bit)
--
-- A key is { alg = "rsa-pkcs1v15-sha256", e = 65537, n = "<hex modulus>" }
-- exactly as `tools/loader_signing.py pubkey-lua` prints it. verify() is true
-- only when the signature checks under AT LEAST ONE of the keys given, and it
-- never raises: anything malformed is simply false.
--
-- Why RSA and not Ed25519: with e = 65537 a verify is 17 modular multiplies
-- (16 squarings + 1), which plain Lua doubles do in a few tens of ms. Ed25519
-- verify needs ~250 point operations over a 255-bit field -- far more code to
-- get right in a file that can never be patched.
--
-- Numbers: everything is IEEE doubles (53-bit exact integers). SHA-256 words
-- live in [0, 2^32); rotations and shifts are done with exact arithmetic
-- (x % 2^n and (x - x % 2^n) / 2^n) so only XOR/AND call the bit library.
-- Big integers are little-endian arrays of 24-bit limbs, so a limb product
-- (< 2^48) plus carries stays well under 2^53.

local M = {}

local floor = math.floor
local schar, sbyte, ssub, sfmt, srep, slower = string.char, string.byte, string.sub,
    string.format, string.rep, string.lower
local concat = table.concat
local unpack = unpack or table.unpack
local pcall, type, tonumber, ipairs = pcall, type, tonumber, ipairs

local B32 = 4294967296

-- ------------------------------------------------------------------ SHA-256

local K = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}
local H0 = { 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19 }

-- Builds the block compressor over a given XOR-of-three and AND. Inputs are
-- always in [0, 2^32); results are only ever summed and reduced % 2^32, so a
-- bit library returning signed results is also fine. Where two AND results
-- are summed their bits are disjoint, so + is exactly OR.
local function make_blocks(xor3, band, bxor)
    local W = {}
    -- Compress every 64-byte block of s from byte `first` to `last` into H.
    return function(H, s, first, last)
        local h1, h2, h3, h4, h5, h6, h7, h8 = H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8]
        for p = first, last, 64 do
            for j = 1, 16 do
                local q = p + (j - 1) * 4
                local b1, b2, b3, b4 = sbyte(s, q, q + 3)
                W[j] = ((b1 * 256 + b2) * 256 + b3) * 256 + b4
            end
            for j = 17, 64 do
                local x, y = W[j - 15], W[j - 2]
                local x7, x18, x3 = x % 128, x % 262144, x % 8
                local y17, y19, y10 = y % 131072, y % 524288, y % 1024
                W[j] = (xor3((y - y17) / 131072 + y17 * 32768, (y - y19) / 524288 + y19 * 8192,
                        (y - y10) / 1024)
                    + W[j - 7]
                    + xor3((x - x7) / 128 + x7 * 33554432, (x - x18) / 262144 + x18 * 16384,
                        (x - x3) / 8)
                    + W[j - 16]) % B32
            end
            local a, b, c, d, e, f, g, h = h1, h2, h3, h4, h5, h6, h7, h8
            for j = 1, 64 do
                local e6, e11, e25 = e % 64, e % 2048, e % 33554432
                local t1 = h + K[j] + W[j]
                    + xor3((e - e6) / 64 + e6 * 67108864, (e - e11) / 2048 + e11 * 2097152,
                        (e - e25) / 33554432 + e25 * 128)
                    + band(e, f) + band(4294967295 - e, g)
                local a2, a13, a22 = a % 4, a % 8192, a % 4194304
                -- maj = (a AND b) + (c AND (a XOR b)), with a AND b taken
                -- from a + b = (a XOR b) + 2 (a AND b): one call fewer.
                local ab = bxor(a, b) % B32
                local t2 = xor3((a - a2) / 4 + a2 * 1073741824, (a - a13) / 8192 + a13 * 524288,
                        (a - a22) / 4194304 + a22 * 1024)
                    + (a + b - ab) / 2 + band(c, ab)
                h, g, f = g, f, e
                e = (d + t1) % B32
                d, c, b = c, b, a
                a = (t1 + t2) % B32
            end
            h1, h2, h3, h4 = (h1 + a) % B32, (h2 + b) % B32, (h3 + c) % B32, (h4 + d) % B32
            h5, h6, h7, h8 = (h5 + e) % B32, (h6 + f) % B32, (h7 + g) % B32, (h8 + h) % B32
        end
        H[1], H[2], H[3], H[4], H[5], H[6], H[7], H[8] = h1, h2, h3, h4, h5, h6, h7, h8
    end
end

local function make_sha(blocks)
    return function(s)
        local n = #s
        local H = { H0[1], H0[2], H0[3], H0[4], H0[5], H0[6], H0[7], H0[8] }
        local full = n - n % 64
        if full > 0 then blocks(H, s, 1, full) end
        -- Tail: the leftover bytes, 0x80, zeros, then the bit length (64-bit BE).
        local rest = ssub(s, full + 1)
        local zeros = (55 - #rest) % 64
        local bits, len = n * 8, {}
        for i = 8, 1, -1 do
            local byte = bits % 256
            len[i] = schar(byte)
            bits = (bits - byte) / 256
        end
        local tail = rest .. "\128" .. srep("\0", zeros) .. concat(len)
        blocks(H, tail, 1, #tail)
        return H
    end
end

local function words_hex(H)
    local out = {}
    for i = 1, 8 do
        local w = H[i]
        local lo = w % 65536
        out[i] = sfmt("%04x%04x", (w - lo) / 65536, lo)
    end
    return concat(out)
end

local function words_bin(H)
    local out = {}
    for i = 1, 8 do
        local w = H[i]
        local b4 = w % 256; w = (w - b4) / 256
        local b3 = w % 256; w = (w - b3) / 256
        local b2 = w % 256
        out[i] = schar((w - b2) / 256, b2, b3, b4)
    end
    return concat(out)
end

-- Pure-Lua AND/XOR, used ONLY when the client's `bit` library is missing
-- or fails the self-test below. Byte-wise via a 64K AND table.
local function pure_ops()
    local AND8 = {}
    for x = 0, 255 do
        for y = 0, 255 do
            local r, m, a, b = 0, 1, x, y
            for _ = 1, 8 do
                local ab, bb = a % 2, b % 2
                if ab == 1 and bb == 1 then r = r + m end
                a, b, m = (a - ab) / 2, (b - bb) / 2, m * 2
            end
            AND8[x * 256 + y] = r
        end
    end
    local function band(a, b)
        a, b = a % B32, b % B32
        local r, m = 0, 1
        for _ = 1, 4 do
            local x, y = a % 256, b % 256
            r = r + AND8[x * 256 + y] * m
            a, b, m = (a - x) / 256, (b - y) / 256, m * 256
        end
        return r
    end
    local function bxor(a, b)
        a, b = a % B32, b % B32
        return a + b - 2 * band(a, b)
    end
    local function xor3(a, b, c) return bxor(bxor(a, b), c) end
    return xor3, band, bxor
end

local ABC = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
local sha_words
do
    -- The client's bit library, accepted only if it hashes "abc" correctly.
    -- WoW's bxor takes extra arguments; if this one does not, wrap it.
    -- MEASURED LIVE 2026-10-20: in a NilName auto-run script the bare global
    -- `bit` is NOT visible (the stub fell back to pure Lua: 8.3 s at boot). The
    -- library is read off the Nn handle instead (Nn[name], then the game's
    -- globals): `handle` is the stub's own `local handle = ...`, in scope where
    -- this file is spliced in. Run on its own (tests) it is nil and skipped.
    local lib = bit
    if type(lib) ~= "table" and handle ~= nil then
        local ok, b = pcall(function() return handle.bit end)
        if ok then lib = b end
    end
    if type(lib) == "table" and type(lib.bxor) == "function" and type(lib.band) == "function" then
        local bxor, band = lib.bxor, lib.band
        local xor3, name = bxor, "bit"
        local ok, v = pcall(bxor, 1, 2, 4)
        if not ok or v ~= 7 then
            xor3 = function(a, b, c) return bxor(bxor(a, b), c) end
            name = "bit2"
        end
        local f = make_sha(make_blocks(xor3, band, bxor))
        local ok2, H = pcall(f, "abc")
        if ok2 and words_hex(H) == ABC then
            sha_words, M.backend = f, name
        end
    end
    if not sha_words then
        sha_words, M.backend = make_sha(make_blocks(pure_ops())), "lua"
    end
end

function M.sha256(s) return words_hex(sha_words(s)) end
function M.sha256_bin(s) return words_bin(sha_words(s)) end

-- ------------------------------------------------------------------ base64

local B64 = {}
do
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    for i = 1, 64 do B64[sbyte(alphabet, i)] = i - 1 end
end

function M.b64decode(s)
    if type(s) ~= "string" then return nil end
    s = (s:gsub("%s+", ""))
    local n = #s
    if n % 4 ~= 0 then return nil end
    if n == 0 then return "" end
    local pad = 0
    if ssub(s, -2) == "==" then pad = 2 elseif ssub(s, -1) == "=" then pad = 1 end
    if ssub(s, 1, n - pad):find("[^A-Za-z0-9%+/]") then return nil end
    local out, buf, k = {}, {}, 0
    local last = n - 4
    if pad == 0 then last = n end
    for i = 1, last, 4 do
        local a, b, c, d = sbyte(s, i, i + 3)
        local v = ((B64[a] * 64 + B64[b]) * 64 + B64[c]) * 64 + B64[d]
        local x3 = v % 256; v = (v - x3) / 256
        local x2 = v % 256
        buf[k + 1], buf[k + 2], buf[k + 3] = (v - x2) / 256, x2, x3
        k = k + 3
        if k >= 240 then
            out[#out + 1] = schar(unpack(buf, 1, k))
            k = 0
        end
    end
    if pad > 0 then
        local a, b, c = sbyte(s, n - 3, n - 1)
        local v = B64[a] * 262144 + B64[b] * 4096
        if pad == 1 then v = v + B64[c] * 64 end
        local hi = floor(v / 65536)
        k = k + 1; buf[k] = hi
        if pad == 1 then k = k + 1; buf[k] = floor(v / 256) % 256 end
    end
    if k > 0 then out[#out + 1] = schar(unpack(buf, 1, k)) end
    return concat(out)
end

-- ------------------------------------------------------------------ canonical

function M.canonical(unlocker, version, sha, size)
    if type(unlocker) ~= "string" or type(version) ~= "string" or type(sha) ~= "string"
        or type(size) ~= "number" then return nil end
    if (unlocker .. version .. sha):find("|", 1, true) then return nil end
    return "aa-loader|v1|" .. unlocker .. "|" .. version .. "|" .. slower(sha) .. "|"
        .. sfmt("%.0f", size)
end

-- ------------------------------------------------------------------ RSA

local LB = 16777216 -- limb base 2^24

-- Big-endian byte string -> L little-endian 24-bit limbs.
local function bytes_limbs(s, L)
    local t, n = {}, #s
    for i = 1, L do
        local hi = n - 3 * (i - 1)
        local v = 0
        for p = hi - 2, hi do
            v = v * 256 + ((p >= 1 and sbyte(s, p)) or 0)
        end
        t[i] = v
    end
    return t
end

local function limbs_bytes(t, k)
    local out = {}
    for i = 0, k - 1 do
        local r = i % 3
        local v = t[(i - r) / 3 + 1] or 0
        if r == 1 then v = (v - v % 256) / 256 elseif r == 2 then v = (v - v % 65536) / 65536 end
        out[k - i] = schar(v % 256)
    end
    return concat(out)
end

-- a >= b ?  (both L limbs)
local function ge(a, b, L)
    for i = L, 1, -1 do
        if a[i] ~= b[i] then return a[i] > b[i] end
    end
    return true
end

local function sub_in(a, b, L) -- a = a - b, assumes a >= b (mod B^L)
    local borrow = 0
    for i = 1, L do
        local x = a[i] - b[i] - borrow
        if x < 0 then x, borrow = x + LB, 1 else borrow = 0 end
        a[i] = x
    end
end

-- Montgomery product a*b*R^-1 mod n (CIOS), R = 2^(24L). Inputs < n.
local function mont(a, b, n, ninv, L)
    local t = {}
    for i = 1, L + 2 do t[i] = 0 end
    for i = 1, L do
        local ai, c = a[i], 0
        for j = 1, L do
            local x = t[j] + ai * b[j] + c
            local lo = x % LB
            c = (x - lo) / LB
            t[j] = lo
        end
        local x = t[L + 1] + c
        local lo = x % LB
        t[L + 1], t[L + 2] = lo, (x - lo) / LB
        local m = (t[1] * ninv) % LB
        x = t[1] + m * n[1]
        c = (x - x % LB) / LB
        for j = 2, L do
            x = t[j] + m * n[j] + c
            lo = x % LB
            c = (x - lo) / LB
            t[j - 1] = lo
        end
        x = t[L + 1] + c
        lo = x % LB
        t[L] = lo
        t[L + 1] = t[L + 2] + (x - lo) / LB
    end
    local over = t[L + 1]
    t[L + 1], t[L + 2] = nil, nil
    if over > 0 or ge(t, n, L) then sub_in(t, n, L) end
    return t
end

local KEYS = {} -- parsed-key cache, by modulus hex

local function parse_key(key)
    if type(key) ~= "table" or type(key.n) ~= "string" then return nil end
    if key.alg ~= nil and key.alg ~= "rsa-pkcs1v15-sha256" then return nil end
    local e = key.e
    if type(e) ~= "number" or e < 3 or e % 2 ~= 1 or e >= 2 ^ 53 then return nil end
    local hex = slower(key.n)
    local cached = KEYS[hex .. "|" .. e]
    if cached then return cached end
    if hex:find("[^0-9a-f]") then return nil end
    hex = hex:gsub("^0+", "")
    local k = floor((#hex + 1) / 2)
    if k < 256 then return nil end -- RSA-2048 or larger only
    local L = floor((#hex + 5) / 6)
    local n = {}
    for i = 1, L do
        local hi = #hex - 6 * (i - 1)
        local lo = hi - 5
        if lo < 1 then lo = 1 end
        n[i] = tonumber(ssub(hex, lo, hi), 16)
    end
    if n[1] % 2 == 0 then return nil end
    -- ninv = -n^-1 mod 2^24 by Newton iteration (each step doubles the bits).
    local n0, inv = n[1], 1
    for _ = 1, 5 do
        local t = (n0 * inv) % LB
        inv = (inv * ((2 - t) % LB)) % LB
    end
    local ninv = (LB - inv) % LB
    -- R^2 mod n by 2 * 24L modular doublings of 1.
    local r = {}
    for i = 1, L do r[i] = 0 end
    r[1] = 1
    for _ = 1, 48 * L do
        local c = 0
        for i = 1, L do
            local x = r[i] * 2 + c
            if x >= LB then r[i], c = x - LB, 1 else r[i], c = x, 0 end
        end
        if c == 1 or ge(r, n, L) then sub_in(r, n, L) end
    end
    local ebits, x = {}, e
    while x > 0 do
        local b = x % 2
        ebits[#ebits + 1] = b
        x = (x - b) / 2
    end
    local parsed = { n = n, L = L, k = k, ninv = ninv, r2 = r, ebits = ebits }
    KEYS[hex .. "|" .. e] = parsed
    return parsed
end

-- DER DigestInfo prefix for SHA-256 (RFC 8017 section 9.2, note 1).
local DIGESTINFO = "\48\49\48\13\6\9\96\134\72\1\101\3\4\2\1\5\0\4\32"

local function verify_one(digest, sig, pk)
    local L, n, ninv = pk.L, pk.n, pk.ninv
    if #sig ~= pk.k then return false end
    local s = bytes_limbs(sig, L)
    if ge(s, n, L) then return false end
    local sm = mont(s, pk.r2, n, ninv, L) -- s * R mod n
    local acc = sm
    local eb = pk.ebits
    for i = #eb - 1, 1, -1 do
        acc = mont(acc, acc, n, ninv, L)
        if eb[i] == 1 then acc = mont(acc, sm, n, ninv, L) end
    end
    local one = { 1 }
    for i = 2, L do one[i] = 0 end
    local m = mont(acc, one, n, ninv, L) -- out of Montgomery form
    local em = limbs_bytes(m, pk.k)
    local want = "\0\1" .. srep("\255", pk.k - 3 - #DIGESTINFO - 32) .. "\0" .. DIGESTINFO .. digest
    return em == want
end

-- The 1-based index in `keys` of the first key the signature verifies under,
-- else nil. A bare key table counts as a one-key list.
local function verify(message, sig, keys)
    if type(message) ~= "string" or type(sig) ~= "string" or type(keys) ~= "table" then
        return nil
    end
    if keys.n ~= nil then keys = { keys } end
    local digest = M.sha256_bin(message)
    for i, key in ipairs(keys) do
        local pk = parse_key(key)
        if pk and verify_one(digest, sig, pk) then return i end
    end
    return nil
end

-- Which key verified (its index in `keys`), or nil. Never raises.
function M.verify_which(message, sig, keys)
    local ok, r = pcall(verify, message, sig, keys)
    if ok and type(r) == "number" then return r end
    return nil
end

-- True when the signature verifies under any of `keys`. Never raises.
function M.verify(message, sig, keys)
    return M.verify_which(message, sig, keys) ~= nil
end

return M
