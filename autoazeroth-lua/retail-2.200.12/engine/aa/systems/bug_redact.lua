-- aa/systems/bug_redact.lua -- AA.BugRedact: strip secrets from text BEFORE a bug
-- report leaves the machine. The site scrubs again; both layers are mandatory.
--
--   AA.BugRedact.Scrub(text, secrets) -> string
--
-- `secrets` is an array of exact strings (session token, email, password...).
-- They are removed by PLAIN find, longest first, so a secret holding Lua magic
-- characters is removed literally. Then the shapes we know: tok_<hex>, emails,
-- GitHub tokens, Discord bot tokens and BattleTags. Every hit becomes
-- "[redacted]". Never throws: a non-string text returns "".
--
-- PERFORMANCE IS A REQUIREMENT. A 200 KB line with no spaces must finish at once.
-- The obvious email pattern "[%w%.%-_+]+@[%w%.%-]+" re-expands greedily from every
-- start position and is QUADRATIC on a long run of word characters. So no rule
-- here begins with a greedy repeat. Each one finds a LITERAL ("tok_", "@", "#",
-- ".", "ghp_") with a plain find and expands a bounded distance from it (or, for
-- an anchored "^" find, over a run that is then consumed, so it is never re-read).
local Host, AA = ...

local B = {}

B.MARKER = "[redacted]"
B.MAX_LOCAL = 64        -- email local part
B.MAX_DOMAIN = 255      -- email domain
B.MAX_TAGNAME = 12      -- BattleTag name

-- Inside a scrub the hit is a one-byte sentinel, swapped for the marker at the
-- end, so a later (shorter) secret can never chew the marker text itself.
local MARK = "\1"

local byte, sub, find = string.byte, string.sub, string.find

local function classOf(chars)
    local t = {}
    for i = 1, #chars do t[byte(chars, i)] = true end
    return t
end
local ALNUM = classOf("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
local LOCAL = classOf("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._%+-\1")
local DOMAIN = classOf("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
local TOKEN64 = classOf("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
local LETTER = classOf("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")

-- Walk `s` for each plain occurrence of `lit`. matcher(s, p, floor) is handed
-- the position of the literal and the first byte it may still claim (bytes
-- before it were already replaced); it returns the range a..b to redact, or nil.
local function scan(s, lit, matcher)
    local out, pos, init = {}, 1, 1
    while true do
        local p = find(s, lit, init, true)
        if not p then break end
        local a, b = matcher(s, p, pos)
        if a then
            out[#out + 1] = sub(s, pos, a - 1)
            out[#out + 1] = MARK
            pos = b + 1
            init = (b >= p) and (b + 1) or (p + 1)
        else
            init = p + 1
        end
    end
    if pos == 1 then return s end
    out[#out + 1] = sub(s, pos)
    return table.concat(out)
end

-- tok_ + 8 or more hex characters.
local function tokMatcher(s, p)
    local _, e = find(s, "^%x+", p + 4)
    if e and e - (p + 3) >= 8 then return p, e end
end

-- A literal prefix followed by 20 or more word characters (ghp_, github_pat_...).
local function prefixMatcher(lit)
    local n = #lit
    return function(s, p)
        local _, e = find(s, "^[%w_]+", p + n)
        if e and e - (p + n - 1) >= 20 then return p, e end
    end
end

-- Walk left from `from` over bytes in `class`, at most `cap`, not below `floor`.
local function walkLeft(s, from, floor, class, cap)
    local i, n = from, 0
    while i >= floor and n < cap and class[byte(s, i)] do
        i = i - 1
        n = n + 1
    end
    return i, n
end

-- local@domain, local capped at 64, domain at 255, domain needs a dot and a
-- 2+ letter ending. Anchored on the "@".
local function emailMatcher(s, p, floor)
    local i, n = walkLeft(s, p - 1, floor, LOCAL, B.MAX_LOCAL)
    if n < 1 then return end
    local len = #s
    local j, m = p + 1, 0
    while j <= len and m < B.MAX_DOMAIN and DOMAIN[byte(s, j)] do
        j = j + 1
        m = m + 1
    end
    local e = j - 1                       -- last domain byte
    while e > p and (byte(s, e) == 46 or byte(s, e) == 45) do e = e - 1 end   -- trailing . or -
    if e <= p + 2 then return end
    local k = e                           -- last dot
    while k > p and byte(s, k) ~= 46 do k = k - 1 end
    if k <= p + 1 or e - k < 2 then return end      -- dot not first, 2+ chars after it
    for q = k + 1, e do
        if not LETTER[byte(s, q)] then return end
    end
    return i + 1, e
end

-- Discord bot token: three dot-separated base64url segments, the first 23-28
-- characters, the second 6, the third 27+. Anchored on the first dot.
local function discordMatcher(s, p, floor)
    local i, n = walkLeft(s, p - 1, floor, TOKEN64, 29)
    if n < 23 or n > 28 then return end
    if i >= floor and TOKEN64[byte(s, i)] then return end
    for q = p + 1, p + 6 do
        if not TOKEN64[byte(s, q)] then return end
    end
    if byte(s, p + 7) ~= 46 then return end
    local _, e = find(s, "^[%w_%-]+", p + 8)
    if not e or e - (p + 7) < 27 then return end
    return i + 1, e
end

-- BattleTag: 3+ letters/digits (up to 12), "#", then 4 or 5 digits. Anchored on "#".
local function tagMatcher(s, p, floor)
    local _, e = find(s, "^%d+", p + 1)
    if not e or e - p < 4 or e - p > 5 then return end
    local i, n = p - 1, 0
    while i >= floor and n < B.MAX_TAGNAME do
        local c = byte(s, i)
        if not (ALNUM[c] or c >= 128) then break end
        i = i - 1
        n = n + 1
    end
    if n < 3 then return end
    return i + 1, e
end

local GH_PREFIXES = { "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_" }

local function removeSecrets(s, secrets)
    local list, seen = {}, {}
    local top = 0
    for k in pairs(secrets) do
        if type(k) == "number" and k > top then top = k end
    end
    for i = 1, top do
        local v = secrets[i]
        if type(v) == "string" and v ~= "" and not seen[v] then
            seen[v] = true
            list[#list + 1] = v
        end
    end
    table.sort(list, function(a, b)
        if #a ~= #b then return #a > #b end
        return a < b
    end)
    for _, secret in ipairs(list) do
        local out, pos, init = {}, 1, 1
        while true do
            local a, b = find(s, secret, init, true)
            if not a then break end
            out[#out + 1] = sub(s, pos, a - 1)
            out[#out + 1] = MARK
            pos = b + 1
            init = b + 1
        end
        if pos > 1 then
            out[#out + 1] = sub(s, pos)
            s = table.concat(out)
        end
    end
    return s
end

local function scrub(text, secrets)
    local s = text:gsub("\1", "")
    if type(secrets) == "table" then s = removeSecrets(s, secrets) end
    s = scan(s, "@", emailMatcher)
    s = scan(s, "tok_", tokMatcher)
    for _, lit in ipairs(GH_PREFIXES) do s = scan(s, lit, prefixMatcher(lit)) end
    s = scan(s, ".", discordMatcher)
    s = scan(s, "#", tagMatcher)
    return (s:gsub("\1", B.MARKER))
end

function B.Scrub(text, secrets)
    if type(text) ~= "string" then return "" end
    local okc, out = pcall(scrub, text, secrets)
    if okc and type(out) == "string" then return out end
    return ""       -- never throw, and never hand back text we could not scrub
end

AA.BugRedact = B
return B
