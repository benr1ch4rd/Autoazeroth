-- aa/systems/slave_link.lua
-- AA.SlaveLink -- the Slave script's only line between bots: hidden addon
-- messages, PARTY/RAID only, payload encoded with the group key.
--
-- Owner, 2026-10-15: "we need a way of communicating correctly, not using in
-- game chats or whispers", "addon messages with encoded payload", and "lets use
-- less sus statements... H = hello, T = trade, TD = trade done, TF = trade
-- failed". The channel is the one most addons sync on; what we put on it is a
-- key-derived prefix and a keystream-encoded payload, so nothing on the wire
-- names the bot, the code or the key. Commands only -- never a position.
local Host, AA = ...

local L = { name = "SlaveLink" }
L.CODES = { H = true, T = true, TD = true, TF = true, I = true, P = true, G = true, GOK = true, GNO = true, S = true, R = true, Q = true, QD = true, W = true, K = true }

local function hash(s)                  -- 32-bit FNV-1a, Lua 5.1 safe
    local h = 2166136261
    for i = 1, #s do
        h = (h ~= nil) and h or 0
        local b = s:byte(i)
        -- xor without bit ops: (h + b) - 2 * band(h, b); keep within 2^32
        local x, y, r, p = h, b, 0, 1
        while x > 0 or y > 0 do
            local a1, b1 = x % 2, y % 2
            if a1 ~= b1 then r = r + p end
            x, y, p = (x - a1) / 2, (y - b1) / 2, p * 2
        end
        h = ((r * 16777216) % 4294967296 + r * 403) % 4294967296
    end
    return h
end
L._hash = hash

local ALPHA = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"

function L.Prefix(key)
    local h, out = hash("p:" .. tostring(key)), {}
    for i = 1, 8 do
        local k = h % 62
        out[i] = ALPHA:sub(k + 1, k + 1)
        h = math.floor(h / 62) + (i * 7919)
    end
    return table.concat(out)
end

-- keystream byte i for a key and a sequence number
local function ks(key, seq, i) return hash(key .. ":" .. seq .. ":" .. i) % 256 end

local function xorb(a, b)
    local r, p = 0, 1
    while a > 0 or b > 0 do
        local x, y = a % 2, b % 2
        if x ~= y then r = r + p end
        a, b, p = (a - x) / 2, (b - y) / 2, p * 2
    end
    return r
end

local function tohex(s) return (s:gsub(".", function(c) return ("%02x"):format(c:byte()) end)) end
local function fromhex(s)
    if #s % 2 ~= 0 or s:find("[^%x]") then return nil end
    return (s:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end))
end

function L.Encode(key, seq, code, arg)
    if not L.CODES[code] then return nil end
    local plain = code .. "|" .. (arg ~= nil and tostring(arg) or "")
    plain = plain .. "|" .. (hash(key .. plain .. seq) % 65536)          -- check
    local out = {}
    for i = 1, #plain do out[i] = string.char(xorb(plain:byte(i), ks(key, seq, i))) end
    return ("%x"):format(seq) .. "." .. tohex(table.concat(out))
end

function L.Decode(key, text)
    if type(text) ~= "string" then return nil end
    local sh, body = text:match("^(%x+)%.(%x+)$")
    if not sh then return nil end
    local seq = tonumber(sh, 16)
    local raw = fromhex(body)
    if not raw then return nil end
    local out = {}
    for i = 1, #raw do out[i] = string.char(xorb(raw:byte(i), ks(key, seq, i))) end
    local plain = table.concat(out)
    local code, arg, chk = plain:match("^([%u]+)|(.-)|(%d+)$")
    if not code or not L.CODES[code] then return nil end
    if tonumber(chk) ~= hash(key .. code .. "|" .. arg .. seq) % 65536 then return nil end
    return seq, code, (arg ~= "" and arg or nil)
end

-- === NATIVES (swapped by the test) =========================================
function L._register(prefix)
    local C = C_ChatInfo
    return C and C.RegisterAddonMessagePrefix and C.RegisterAddonMessagePrefix(prefix) and true or false
end
-- true only when the send went: the call did not throw AND its own answer is not
-- a refusal. Newer clients answer Enum.SendAddonMessageResult (Success = 0),
-- older ones a boolean; no answer at all (nil) cannot be told from success and
-- is kept as sent, which is what this did before.
function L._send(prefix, text, channel)
    local C = C_ChatInfo
    if not (C and C.SendAddonMessage) then return false end
    local ok, r = pcall(C.SendAddonMessage, prefix, text, channel)
    if not ok then return false end
    if AA.Unwrap then r = AA.Unwrap(r) end
    if r == nil or r == true then return true end
    if type(r) == "number" then
        local E = Enum and Enum.SendAddonMessageResult
        local success = (type(E) == "table" and type(E.Success) == "number") and E.Success or 0
        return r == success
    end
    return false
end
function L._channel()
    local raid = AA.SafeBool and AA.SafeBool(false, IsInRaid) or false
    if raid then return "RAID" end
    local grp = AA.SafeBool and AA.SafeBool(false, IsInGroup) or false
    return grp and "PARTY" or nil
end
function L._me()
    return UnitName and UnitName("player") or nil
end

-- === THE CHANNEL ===========================================================
function L:Start(key, onMessage)
    self._key, self._on = tostring(key or ""), onMessage
    self._prefix = L.Prefix(self._key)
    self._seq = math.floor((GetTime and GetTime() or 0) * 10) % 1000000
    self._seen = {}
    pcall(L._register, self._prefix)
    -- ONE frame ever, kept on AA (a reload re-executes this chunk and would
    -- otherwise add a second listener). Host.CreateEventFrame, never _G.CreateFrame,
    -- when it exists: RegisterEvent on our own frame is the taint-flood root cause
    -- (see aa/scripts/gear-codex/data.lua). The handler resolves AA.SlaveLink at
    -- CALL time so it drives the current module table.
    if not AA._slaveLinkFrame then
        local mk = (Host and Host.CreateEventFrame) or CreateFrame
        local ok, f = false, nil
        if mk then ok, f = pcall(mk, "Frame") end
        if ok and f then
            f:RegisterEvent("CHAT_MSG_ADDON")
            f:SetScript("OnEvent", function(_, _, ...)
                local cur = AA.SlaveLink
                if cur then cur:OnAddonMessage(...) end
            end)
            AA._slaveLinkFrame = f
        end
    end
end

function L:Stop() self._key, self._on = nil, nil end

function L:Send(code, arg)
    if not self._key then return false end
    local ch = L._channel()
    if not ch then return false end
    self._seq = (self._seq + 1) % 16777216
    local text = L.Encode(self._key, self._seq, code, arg)
    if not text then return false end
    local ok = L._send(self._prefix, text, ch)
    return ok == true
end

function L:OnAddonMessage(prefix, text, channel, sender)
    if not self._key or prefix ~= self._prefix then return end
    if channel ~= "PARTY" and channel ~= "RAID" then return end
    local me = L._me()
    local senderName = tostring(sender):gsub("%-.*$", "")
    if me and senderName == me then return end
    local seq, code, arg = L.Decode(self._key, text)
    if not seq then return end
    local id = tostring(sender) .. ":" .. seq
    if self._seen[id] then return end
    self._seen[id] = true
    if self._on then pcall(self._on, code, arg, senderName) end
end

function L:Init() end
AA.SlaveLink = L
return L
