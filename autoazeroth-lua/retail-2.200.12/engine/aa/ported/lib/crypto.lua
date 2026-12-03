-- PORTED TO AA -- aa/ported/lib/crypto.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/lib/crypto.lua.
--
-- The body is the vendored one with ONE mechanical change: the second vararg is
-- named `AA`, not the vendor's name (2.145.0, owner: "can we flip all to local
-- unlocker, AA"). That is a LOCAL PARAMETER rename and nothing else -- proven
-- rather than asserted, because renaming a local cannot change stripped bytecode
-- and `luac -s` output is byte-identical before and after.
--
-- Nothing else is rewritten, deliberately. A perfect port is behaviour-identical
-- by definition, so every further deviation would be a regression and never an
-- improvement. What changed is ownership -- this file is AA's now, maintained
-- here, and no longer replaced by the next vendor drop.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...

local band, bor_2, bxor = bit.band, bit.bor, bit.bxor
local lshift, rshift = bit.lshift, bit.rshift
local byte, char = string.byte, string.char
local random = math.random
local unpack = unpack

local KEY = {73, 201, 47, 189, 92, 214, 38, 157}
local KEY_LEN = #KEY

local PREFIX = "\030L2"

local BASE64_DECODE = {}
do
    local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    for i = 1, #alphabet do
        local ch = alphabet:sub(i, i)
        BASE64_DECODE[ch] = i - 1
    end
end

local function base64Decode(str)
    if not str or #str == 0 then
        return ""
    end

    if (#str % 4) ~= 0 then
        return nil
    end

    local result = {}
    local len = #str
    local i = 1
    local outIndex = 1

    while i <= len do
        local c1 = str:sub(i, i)
        local c2 = str:sub(i + 1, i + 1)
        local c3 = str:sub(i + 2, i + 2)
        local c4 = str:sub(i + 3, i + 3)
        i = i + 4

        local v1 = BASE64_DECODE[c1]
        local v2 = BASE64_DECODE[c2]
        if v1 == nil or v2 == nil then
            return nil
        end

        local v3 = c3 == "=" and 0 or BASE64_DECODE[c3]
        local v4 = c4 == "=" and 0 or BASE64_DECODE[c4]
        if v3 == nil or v4 == nil then
            return nil
        end

        local bor = bor_2(lshift(v1, 18), lshift(v2, 12), lshift(v3, 6), v4)
        result[outIndex] = char(band(rshift(bor, 16), 0xFF))
        outIndex = outIndex + 1

        if c3 ~= "=" then
            result[outIndex] = char(band(rshift(bor, 8), 0xFF))
            outIndex = outIndex + 1
        end

        if c4 ~= "=" then
            result[outIndex] = char(band(bor, 0xFF))
            outIndex = outIndex + 1
        end
    end

    return table.concat(result)
end

local KEY_ORDERS = {}
local KEY_ORDER_MAPS = {}

do
    local xorMap = {}
    for i = 1, KEY_LEN do
        local keyByte = KEY[i]
        local map
        if table.create then
            map = table.create(256)
        else
            map = {}
        end
        for value = 0, 255 do
            map[value + 1] = bxor(value, keyByte)
        end
        xorMap[i] = map
    end

    for offset = 1, KEY_LEN do
        local order = {}
        local orderMaps = {}
        local idx = offset
        for j = 1, KEY_LEN do
            order[j] = idx
            orderMaps[j] = xorMap[idx]
            idx = idx + 1
            if idx > KEY_LEN then
                idx = 1
            end
        end
        KEY_ORDERS[offset] = order
        KEY_ORDER_MAPS[offset] = orderMaps
    end
end

local function xorPayload(data, orderIndex, startIndex)
    local orderMaps = KEY_ORDER_MAPS[orderIndex]
    local len = #data
    local start = startIndex or 1
    if len < start then
        return ""
    end

    local count = len - start + 1
    local chunkStrings = {}
    local chunkIndex = 1
    local i = start
    local orderLen = KEY_LEN
    local remainder = count % orderLen
    local limit = len - remainder

    if orderLen == 8 then
        local m1 = orderMaps[1]
        local m2 = orderMaps[2]
        local m3 = orderMaps[3]
        local m4 = orderMaps[4]
        local m5 = orderMaps[5]
        local m6 = orderMaps[6]
        local m7 = orderMaps[7]
        local m8 = orderMaps[8]

        while i + 7 <= limit do
            local b1, b2, b3, b4, b5, b6, b7, b8 = byte(data, i, i + 7)
            chunkStrings[chunkIndex] = char(
                m1[b1 + 1],
                m2[b2 + 1],
                m3[b3 + 1],
                m4[b4 + 1],
                m5[b5 + 1],
                m6[b6 + 1],
                m7[b7 + 1],
                m8[b8 + 1]
            )
            chunkIndex = chunkIndex + 1
            i = i + 8
        end
    else
        while i + orderLen - 1 <= limit do
            local chunk = {}
            for j = 1, orderLen do
                chunk[j] = orderMaps[j][byte(data, i) + 1]
                i = i + 1
            end
            chunkStrings[chunkIndex] = char(unpack(chunk, 1, orderLen))
            chunkIndex = chunkIndex + 1
        end
    end

    local processed = i - start
    local remaining = count - processed
    if remaining > 0 then
        local tail = {}
        for j = 1, remaining do
            tail[j] = orderMaps[j][byte(data, i) + 1]
            i = i + 1
        end
        chunkStrings[chunkIndex] = char(unpack(tail, 1, remaining))
    end

    return table.concat(chunkStrings)
end

AA.encrypt2 = function(data)
    if not data or #data == 0 then
        return ""
    end

    local salt = random(0, 0xFF)
    local startIdx = (salt % KEY_LEN) + 1
    local encoded = xorPayload(data, startIdx, 1)
    return PREFIX .. char(salt) .. encoded
end

AA.decrypt2 = function(data)
    if not data or #data == 0 then
        return ""
    end

    if #data > #PREFIX and data:sub(1, #PREFIX) == PREFIX then
        local salt = byte(data, #PREFIX + 1)
        local startIdx = (salt % KEY_LEN) + 1
        return xorPayload(data, startIdx, #PREFIX + 2)
    end

    local decoded = base64Decode(data)
    if decoded and #decoded >= 1 then
        local salt = byte(decoded, 1)
        local startIdx = (salt % KEY_LEN) + 1
        return xorPayload(decoded, startIdx, 2)
    end

    return nil, "Invalid payload"
end
