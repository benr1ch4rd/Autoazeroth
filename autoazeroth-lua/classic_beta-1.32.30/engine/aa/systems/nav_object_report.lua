-- aa/systems/nav_object_report.lua -- AA.NavObjectReport: the report buffer for
-- "I was stuck on this gameobject". Steering queues one report per stuck
-- episode per object; this sends them to the website in batches, once a minute
-- and on logout, so the nav servers can learn the object.
--
-- Fire-and-forget by design: the buffer is cleared BEFORE the POST, every call
-- is in pcall, nothing retries, nothing is written to disk and nothing ever
-- raises. A lost batch costs a report that will be sent again next time the bot
-- gets stuck there. Reports are open to every licensed user, so this file ships
-- to customers and does not use aa/systems/nav_fix.lua (dev-only).
local Host, AA = ...

local json = Host.Utils.JSON
local http = Host.HTTP

local R = {}

R.URL = "https://autoazeroth.com/api/nav/objects/report"
R.MAX_BUFFER = 50       -- also the site's per-POST cap; oldest kept when full
R.FLUSH_MIN = 180       -- seconds between sends: random 180-300, re-rolled each send
R.FLUSH_MAX = 300
R.FLUSH_EVERY = R.FLUSH_MIN
R._nextWait = nil

local function rollWait()
    local ok, now = pcall(GetTime)
    local frac = (ok and type(now) == "number") and (now * 1000) % 1 or 0
    local r = (math.random() + frac) % 1
    return R.FLUSH_MIN + r * (R.FLUSH_MAX - R.FLUSH_MIN)
end
R.TICK = 15
R.DEDUPE_YD = 2

R._buf = {}
R._lastFlush = nil
R._seen = {}            -- entries queued this episode (survives a flush)
R._seenEpisode = nil

local function finite(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function near(a, b)
    local dx, dy = a.x - b.x, a.y - b.y
    return dx * dx + dy * dy <= R.DEDUPE_YD * R.DEDUPE_YD
end

local function dup(list, rep)
    for i = 1, #list do
        local e = list[i]
        if e.entry == rep.entry and near(e, rep) then return true end
    end
    return false
end

-- rep = { map, entry, name, x, y, z, yaw, h, r, type, px, py, pz, reason,
-- episode }. episode is optional: Steering's _followSeq. Returns true if queued.
function R:Queue(rep)
    if type(rep) ~= "table" then return false end
    if not (finite(rep.map) and finite(rep.entry)) then return false end
    -- The site rejects a report with no finite radius (bad_radius); never send one.
    if not (finite(rep.r) and finite(rep.x) and finite(rep.y) and finite(rep.z)) then return false end
    if #self._buf >= R.MAX_BUFFER then return false end
    if rep.episode == nil then
        -- No episode id: all we can do is drop a repeat still in the buffer.
        if dup(self._buf, rep) then return false end
    else
        -- _seen survives a flush on purpose (a repeat after a send is still the
        -- same episode); a new episode id resets it, so a later, separate stuck
        -- on the same object is a new report even inside one buffer.
        if self._seenEpisode ~= rep.episode then self._seen, self._seenEpisode = {}, rep.episode end
        if dup(self._seen, rep) then return false end
        self._seen[#self._seen + 1] = { entry = rep.entry, x = rep.x, y = rep.y }
    end
    local out = {}
    for k, v in pairs(rep) do
        if k ~= "episode" and (type(v) == "string" or finite(v)) then out[k] = v end
    end
    self._buf[#self._buf + 1] = out
    return true
end

function R:Flush(now)
    if #self._buf == 0 then return false end
    local logout = now == "logout"
    if not logout then
        if not finite(now) then return false end
        if not self._nextWait then self._nextWait = rollWait() end
        if self._lastFlush and now - self._lastFlush < self._nextWait then return false end
    end
    local token
    pcall(function() token = AA.Auth:GetSessionToken() end)
    if type(token) ~= "string" or token == "" then return false end
    local flavour
    pcall(function() flavour = AA.Flavour:Get() end)

    local batch = self._buf
    self._buf = {}
    if finite(now) then self._lastFlush = now; self._nextWait = rollWait() end
    pcall(function()
        local body = json.encode({ session_token = token, flavour = flavour, reports = batch })
        http:POST(R.URL, body, function() end)
    end)
    return true
end

function R:Init()
    if self._inited then return end
    self._inited = true
    local T = C_Timer
    if type(T) == "table" and type(T.NewTicker) == "function" then
        pcall(function()
            self._ticker = T.NewTicker(R.TICK, function()
                local t
                pcall(function() t = GetTime() end)
                pcall(R.Flush, R, t)
            end)
        end)
    end
    local mk = (type(Host.CreateEventFrame) == "function" and Host.CreateEventFrame) or CreateFrame
    if type(mk) == "function" then
        local okF, f = pcall(mk, "Frame")
        if okF and f then
            pcall(f.RegisterEvent, f, "PLAYER_LOGOUT")
            pcall(f.SetScript, f, "OnEvent", function() pcall(R.Flush, R, "logout") end)
            self._frame = f
        end
    end
end

pcall(R.Init, R)

AA.NavObjectReport = R
return R
