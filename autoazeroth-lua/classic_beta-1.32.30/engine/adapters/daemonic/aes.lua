-- adapters/daemonic/aes.lua -- pure-Lua AES-256-CBC decrypt for the Daemonic adapter.
--
-- WHY PURE LUA. The engine-delivery bundle is AES-256-CBC / PKCS7 produced offline
-- by tools/pack_engine.py (Python's `cryptography`). NilName exposes a native AES
-- whose format happens to interoperate with that, so aa/core/engine_delivery.lua
-- decrypts bundles with `Host.Utils.AES`. Daemonic's own crypto natives
-- (dmc.DecryptString / *Enc) use Daemonic's private framing and are NOT
-- interoperable -- feeding them foreign ciphertext threw an uncatchable C++
-- exception and crashed WoW (memory dmc-decryptstring-crashes-client, 2026-11-17).
-- So the Daemonic adapter decrypts the SAME pack_engine bundle here, in Lua, and
-- never hands it to a dmc native.
--
-- CONTRACT. Mirrors exactly what engine_delivery.lua:142 calls on NilName, so that
-- file runs unchanged:
--     M.AES256, M.CBCMODE                                  -- opaque constants
--     M.decrypt(password, data, M.AES256, M.CBCMODE, iv)   -- iv = 16-byte table
-- `password` is the 32-character engine key (32 bytes = AES-256). `data` is the
-- raw ciphertext byte-string (the AAENC1 body, already unframed). `iv` is a
-- 16-element table of byte values (NOT the hex string -- see engine_delivery's
-- unframe). Returns the plaintext byte-string with PKCS7 padding stripped, or
-- `nil, reason` on any malformed input (unframe treats a non-string as failure).
--
-- The S-box, inverse S-box and round constants are COMPUTED from the field
-- definition (multiplicative inverse in GF(2^8) + the AES affine map), never
-- transcribed, so there is no table-typo failure mode. Correctness is pinned by
-- tools/test_daemonic_aes.lua against vectors produced by pack_engine.py's own
-- frame(). PERFORMANCE on a live client is a separate, measured question (the
-- spec's work item 1): decryptAll already slices via C_Timer.

local bit = _G.bit or bit
local band, bor, bxor, lshift, rshift =
    bit.band, bit.bor, bit.bxor, bit.lshift, bit.rshift
local sbyte, schar, floor = string.byte, string.char, math.floor

-- xor several bytes without relying on a varargs-capable bxor (Lua 5.1 bitlib and
-- LuaJIT's bit differ on that), so chain the two-arg form.
local function x2(a, b) return bxor(a, b) end
local function x4(a, b, c, d) return bxor(bxor(bxor(a, b), c), d) end

-- === GF(2^8) ============================================================
local function xtime(a)
    a = lshift(a, 1)
    if band(a, 0x100) ~= 0 then a = bxor(a, 0x11b) end
    return band(a, 0xff)
end

local function gmul(a, b)
    local p = 0
    for _ = 1, 8 do
        if band(b, 1) ~= 0 then p = bxor(p, a) end
        a = xtime(a)
        b = rshift(b, 1)
    end
    return band(p, 0xff)
end

-- === S-box / inverse S-box / round constants (computed) =================
local inv = { [0] = 0 }
for a = 1, 255 do
    for b = 1, 255 do
        if gmul(a, b) == 1 then inv[a] = b; break end
    end
end

local function rotl8(x, n) return band(bor(lshift(x, n), rshift(x, 8 - n)), 0xff) end

local sbox, inv_sbox = {}, {}
for a = 0, 255 do
    local b = inv[a]
    sbox[a] = bxor(bxor(bxor(bxor(bxor(b, rotl8(b, 1)), rotl8(b, 2)), rotl8(b, 3)), rotl8(b, 4)), 0x63)
end
for a = 0, 255 do inv_sbox[sbox[a]] = a end

local rcon = { [1] = 1 }
for i = 2, 10 do rcon[i] = xtime(rcon[i - 1]) end

-- === key schedule (AES-256: Nk=8, Nr=14, 60 words) ======================
-- Returns a flat 240-byte round-key array `rk[0..239]`, column-major per round:
-- rk[round*16 + (r + 4*c)] is the byte at state row r, column c for that round.
local function expandKey(keyBytes)   -- keyBytes: array k[0..31]
    local w = {}   -- w[i] = {b0,b1,b2,b3}, i = 0..59
    for i = 0, 7 do
        w[i] = { keyBytes[4 * i], keyBytes[4 * i + 1], keyBytes[4 * i + 2], keyBytes[4 * i + 3] }
    end
    for i = 8, 59 do
        local t = { w[i - 1][1], w[i - 1][2], w[i - 1][3], w[i - 1][4] }
        local m = i % 8
        if m == 0 then
            t = { sbox[t[2]], sbox[t[3]], sbox[t[4]], sbox[t[1]] }   -- RotWord then SubWord
            t[1] = bxor(t[1], rcon[i / 8])
        elseif m == 4 then
            t = { sbox[t[1]], sbox[t[2]], sbox[t[3]], sbox[t[4]] }   -- SubWord
        end
        local p = w[i - 8]
        w[i] = { bxor(p[1], t[1]), bxor(p[2], t[2]), bxor(p[3], t[3]), bxor(p[4], t[4]) }
    end
    local rk = {}
    for round = 0, 14 do
        for c = 0, 3 do
            local word = w[round * 4 + c]
            for r = 0, 3 do
                rk[round * 16 + r + 4 * c] = word[r + 1]
            end
        end
    end
    return rk
end

-- === inverse cipher on one 16-byte block ================================
-- st[0..15] in place; column-major (st[r + 4c] = byte at row r, col c).
--
-- SPEED (2026-11-27). The first cut called gmul (an 8-step loop) 16 times per
-- round and allocated a table per block in invShiftRows; a shipped Daemonic
-- login spent ~2.5 min decrypting 103 MB. The four InvMixColumns products are
-- now 256-entry tables (computed from gmul, so still no transcription), and
-- InvShiftRows + InvSubBytes are one pass through a fixed index map into a
-- reused scratch table. Same arithmetic, same order, pinned by the vectors.
local m9, m11, m13, m14 = {}, {}, {}, {}
for a = 0, 255 do
    m9[a], m11[a], m13[a], m14[a] = gmul(a, 9), gmul(a, 11), gmul(a, 13), gmul(a, 14)
end

-- InvShiftRows: row r shifted RIGHT by r, so destination (r, c) takes source
-- column (c - r) mod 4.
local SHIFT = {}
for r = 0, 3 do
    for c = 0, 3 do SHIFT[r + 4 * c] = r + 4 * ((c - r) % 4) end
end

local tmp = {}
local function decryptBlock(st, rk)
    for k = 0, 15 do st[k] = bxor(st[k], rk[224 + k]) end          -- round 14
    for round = 13, 1, -1 do
        local base = round * 16
        for k = 0, 15 do tmp[k] = bxor(inv_sbox[st[SHIFT[k]]], rk[base + k]) end
        for c = 0, 12, 4 do
            local a0, a1, a2, a3 = tmp[c], tmp[c + 1], tmp[c + 2], tmp[c + 3]
            st[c]     = bxor(bxor(bxor(m14[a0], m11[a1]), m13[a2]), m9[a3])
            st[c + 1] = bxor(bxor(bxor(m9[a0], m14[a1]), m11[a2]), m13[a3])
            st[c + 2] = bxor(bxor(bxor(m13[a0], m9[a1]), m14[a2]), m11[a3])
            st[c + 3] = bxor(bxor(bxor(m11[a0], m13[a1]), m9[a2]), m14[a3])
        end
    end
    for k = 0, 15 do tmp[k] = inv_sbox[st[SHIFT[k]]] end
    for k = 0, 15 do st[k] = bxor(tmp[k], rk[k]) end               -- round 0
end

-- === public API =========================================================
local M = {}
M.AES256 = "aes256"     -- opaque; only identity matters to callers
M.CBCMODE = "cbc"

-- RESUMABLE DECRYPT. decryptBegin validates and returns a job (or nil, reason);
-- decryptStep(job, maxBlocks) does at most maxBlocks 16-byte blocks and returns
-- nil while there is more, then true, plaintext -- or false, reason. On Daemonic
-- engine_delivery runs one big file across many frames with these, so a 5 MB
-- file no longer freezes the window for seconds. decrypt() is begin + one
-- unbounded step, so the NilName-shaped contract above is unchanged.
function M.decryptBegin(password, data, _keysize, _mode, iv)
    if type(password) ~= "string" or #password ~= 32 then
        return nil, "key must be a 32-character string"
    end
    if type(data) ~= "string" then return nil, "data must be a string" end
    if #data % 16 ~= 0 then return nil, "ciphertext not a multiple of 16 (" .. #data .. ")" end
    if type(iv) ~= "table" or #iv ~= 16 then return nil, "iv must be a 16-byte table" end

    local keyBytes = {}
    for i = 0, 31 do keyBytes[i] = sbyte(password, i + 1) end
    -- CBC: previous ciphertext block (IV for the first) XORs the decrypted block.
    local prev = {}
    for k = 0, 15 do prev[k] = iv[k + 1] end
    return { data = data, rk = expandKey(keyBytes), prev = prev, off = 1,
             out = {}, n = 0, st = {}, cipher = {}, ob = {} }
end

function M.decryptStep(job, maxBlocks)
    local data = job.data
    local len = #data
    if len == 0 then return true, "" end
    local rk, prev, out, st, cipher, ob = job.rk, job.prev, job.out, job.st, job.cipher, job.ob
    local off, n = job.off, job.n
    local stop = len
    if maxBlocks then stop = math.min(len, off + maxBlocks * 16 - 1) end
    while off <= stop do
        for k = 0, 15 do
            local b = sbyte(data, off + k)
            cipher[k] = b
            st[k] = b
        end
        decryptBlock(st, rk)
        for k = 0, 15 do
            ob[k + 1] = bxor(st[k], prev[k])
            prev[k] = cipher[k]
        end
        n = n + 1
        out[n] = schar(ob[1], ob[2], ob[3], ob[4], ob[5], ob[6], ob[7], ob[8],
                       ob[9], ob[10], ob[11], ob[12], ob[13], ob[14], ob[15], ob[16])
        off = off + 16
    end
    job.off, job.n = off, n
    if off <= len then return nil end

    local plain = table.concat(out)
    job.out, job.data = nil, nil
    -- PKCS7: last byte is the pad length (1..16); strip and validate.
    local pad = sbyte(plain, #plain)
    if not pad or pad < 1 or pad > 16 or pad > #plain then
        return false, "bad PKCS7 padding"
    end
    for i = #plain - pad + 1, #plain do
        if sbyte(plain, i) ~= pad then return false, "bad PKCS7 padding bytes" end
    end
    return true, plain:sub(1, #plain - pad)
end

-- decrypt(password, data, keysize, mode, iv) -> plaintext | nil, reason
function M.decrypt(password, data, keysize, mode, iv)
    if type(data) == "string" and #data == 0 and type(password) == "string"
        and #password == 32 then
        return ""
    end
    local job, why = M.decryptBegin(password, data, keysize, mode, iv)
    if not job then return nil, why end
    local done, res = M.decryptStep(job, nil)
    if done then return res end
    return nil, res
end

return M
