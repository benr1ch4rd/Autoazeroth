-- adapters/daemonic/json.lua -- standard JSON for the Daemonic adapter.
--
-- dmc.JsonEncode/JsonDecode are NOT faithful JSON (measured 2026-11-17 on Forever):
-- they leave backslashes unescaped, emit raw control characters, turn non-ASCII
-- into "?", drop the backslash from \uXXXX, and decode null to a table sentinel.
-- The engine sends JSON to the auth, nav and delivery servers and reads their
-- answers through this, so it has to be right. Same surface as NilName's json:
--     encode(value) -> string          (errors on a cycle or an unencodable type)
--     decode(string) -> value          (errors on invalid input; callers pcall it)
-- null decodes to nil (an object key with null is simply absent).
local M = {}

local type, pairs, ipairs, tostring, tonumber = type, pairs, ipairs, tostring, tonumber
local concat = table.concat
local floor = math.floor
local format, byte, char, sub, find, gsub = string.format, string.byte, string.char, string.sub, string.find, string.gsub

-- === encode ==============================================================

local ESC = {
    ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f',
    ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t',
}

local function escapeString(s)
    -- control characters below 0x20 other than the named ones become \u00XX;
    -- bytes >= 0x80 (UTF-8) pass through untouched.
    s = gsub(s, '[%c"\\]', function(c)
        return ESC[c] or format("\\u%04x", byte(c))
    end)
    return '"' .. s .. '"'
end

local function encodeNumber(n)
    if n ~= n or n == math.huge or n == -math.huge then return "null" end
    if n == floor(n) and n > -1e15 and n < 1e15 then
        -- %.0f, NOT %d: this Lua's %d is a 32-bit int and wraps 12345678901
        -- to -2147483648. %.0f is exact for every integer below 2^53.
        if n == 0 then return "0" end
        return format("%.0f", n)
    end
    return format("%.14g", n)
end

local encodeValue

local function isArray(t)
    local n = 0
    for k in pairs(t) do
        if type(k) ~= "number" or k < 1 or k ~= floor(k) then return false end
        if k > n then n = k end
    end
    -- a dense 1..n sequence; an empty table is an array
    local count = 0
    for _ in pairs(t) do count = count + 1 end
    return count == n, n
end

function encodeValue(v, seen, depth)
    local t = type(v)
    if t == "nil" then return "null" end
    if t == "boolean" then return v and "true" or "false" end
    if t == "number" then return encodeNumber(v) end
    if t == "string" then return escapeString(v) end
    if t ~= "table" then error("json.encode: cannot encode a " .. t, 0) end
    if seen[v] then error("json.encode: circular reference", 0) end
    if depth > 200 then error("json.encode: nesting too deep", 0) end
    seen[v] = true
    local out = {}
    local arr, n = isArray(v)
    if arr then
        for i = 1, n do out[i] = encodeValue(v[i], seen, depth + 1) end
        seen[v] = nil
        return "[" .. concat(out, ",") .. "]"
    end
    local i = 0
    for k, x in pairs(v) do
        i = i + 1
        out[i] = escapeString(type(k) == "string" and k or tostring(k)) .. ":" .. encodeValue(x, seen, depth + 1)
    end
    seen[v] = nil
    return "{" .. concat(out, ",") .. "}"
end

function M.encode(value)
    return encodeValue(value, {}, 0)
end

-- === decode ==============================================================

local function fail(s, pos, msg)
    error(format("json.decode: %s at position %d", msg, pos), 0)
end

local function skip(s, pos)
    local _, e = find(s, "^[ \t\r\n]*", pos)
    return (e or pos - 1) + 1
end

local function utf8char(cp)
    if cp < 0x80 then return char(cp) end
    if cp < 0x800 then return char(0xC0 + floor(cp / 0x40), 0x80 + cp % 0x40) end
    if cp < 0x10000 then
        return char(0xE0 + floor(cp / 0x1000), 0x80 + floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end
    return char(0xF0 + floor(cp / 0x40000), 0x80 + floor(cp / 0x1000) % 0x40,
        0x80 + floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end

local SIMPLE = { ['"'] = '"', ['\\'] = '\\', ['/'] = '/', b = '\b', f = '\f', n = '\n', r = '\r', t = '\t' }

local function parseString(s, pos)
    -- pos is on the opening quote
    local buf, n, i = {}, 0, pos + 1
    while true do
        local j = find(s, '["\\]', i)
        if not j then fail(s, pos, "unterminated string") end
        if j > i then n = n + 1; buf[n] = sub(s, i, j - 1) end
        local c = sub(s, j, j)
        if c == '"' then return concat(buf), j + 1 end
        -- backslash escape
        local e = sub(s, j + 1, j + 1)
        if SIMPLE[e] then
            n = n + 1; buf[n] = SIMPLE[e]
            i = j + 2
        elseif e == "u" then
            local hex = sub(s, j + 2, j + 5)
            if not find(hex, "^%x%x%x%x$") then fail(s, j, "bad \\u escape") end
            local cp = tonumber(hex, 16)
            i = j + 6
            if cp >= 0xD800 and cp <= 0xDBFF then
                local lo = sub(s, i, i + 5)
                if find(lo, "^\\u%x%x%x%x$") then
                    local l = tonumber(sub(lo, 3, 6), 16)
                    if l >= 0xDC00 and l <= 0xDFFF then
                        cp = 0x10000 + (cp - 0xD800) * 0x400 + (l - 0xDC00)
                        i = i + 6
                    end
                end
            end
            n = n + 1; buf[n] = utf8char(cp)
        else
            fail(s, j, "bad escape")
        end
    end
end

local parseValue

local function parseNumber(s, pos)
    local _, e = find(s, "^-?%d+%.?%d*[eE]?[+-]?%d*", pos)
    local numStr = e and sub(s, pos, e)
    local n = numStr and tonumber(numStr)
    if not n then fail(s, pos, "bad number") end
    return n, e + 1
end

function parseValue(s, pos, depth)
    if depth > 200 then fail(s, pos, "nesting too deep") end
    pos = skip(s, pos)
    local c = sub(s, pos, pos)
    if c == "{" then
        local obj = {}
        pos = skip(s, pos + 1)
        if sub(s, pos, pos) == "}" then return obj, pos + 1 end
        while true do
            if sub(s, pos, pos) ~= '"' then fail(s, pos, "expected a string key") end
            local key
            key, pos = parseString(s, pos)
            pos = skip(s, pos)
            if sub(s, pos, pos) ~= ":" then fail(s, pos, "expected ':'") end
            local val
            val, pos = parseValue(s, pos + 1, depth + 1)
            obj[key] = val   -- null -> nil: the key is simply absent
            pos = skip(s, pos)
            local d = sub(s, pos, pos)
            if d == "}" then return obj, pos + 1 end
            if d ~= "," then fail(s, pos, "expected ',' or '}'") end
            pos = skip(s, pos + 1)
        end
    elseif c == "[" then
        local arr, n = {}, 0
        pos = skip(s, pos + 1)
        if sub(s, pos, pos) == "]" then return arr, pos + 1 end
        while true do
            local val
            val, pos = parseValue(s, pos, depth + 1)
            n = n + 1
            arr[n] = val
            pos = skip(s, pos)
            local d = sub(s, pos, pos)
            if d == "]" then return arr, pos + 1 end
            if d ~= "," then fail(s, pos, "expected ',' or ']'") end
            pos = pos + 1
        end
    elseif c == '"' then
        return parseString(s, pos)
    elseif c == "-" or find(c, "^%d$") then
        return parseNumber(s, pos)
    elseif sub(s, pos, pos + 3) == "true" then
        return true, pos + 4
    elseif sub(s, pos, pos + 4) == "false" then
        return false, pos + 5
    elseif sub(s, pos, pos + 3) == "null" then
        return nil, pos + 4
    end
    fail(s, pos, "unexpected character")
end

function M.decode(s)
    if type(s) ~= "string" then error("json.decode: expected a string, got " .. type(s), 0) end
    local value, pos = parseValue(s, 1, 0)
    pos = skip(s, pos)
    if pos <= #s then fail(s, pos, "trailing characters") end
    return value
end

return M
