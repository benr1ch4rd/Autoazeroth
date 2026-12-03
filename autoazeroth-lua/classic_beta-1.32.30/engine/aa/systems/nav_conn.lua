-- aa/systems/nav_conn.lua -- text for the "Nav server connection" block on
-- Settings > Travel.
--
-- Owner: "Show Nav host IP for easy _config.lua updating". A tester whose nav
-- server moved needs two things: the address the bot is using right now, and the
-- address to type into Settings. This module only BUILDS TEXT from plain
-- values, so it runs offline (tools/test_nav_conn.lua); the panel supplies the
-- values from AA.Nav and does the drawing.
--
-- Never put a licence key in here. The inputs are a host, a port and what the
-- server's /health answer said about itself -- nothing else.
local _, AA = ...

local M = {}

-- Reachability wording. online is TRI-STATE: nil means "nobody has asked yet",
-- which is not the same as "down".
function M.Reach(online, mismatch)
    if online == true then
        if mismatch then return "reachable, but it serves a different game version", "yellow" end
        return "reachable", "green"
    end
    if online == false then return "NOT reachable (last check failed)", "red" end
    return "not checked yet -- press Test connection", "text_dim"
end

local function listText(t)
    if type(t) == "table" then
        local names = {}
        for k, v in pairs(t) do
            if type(k) == "string" and v == true then names[#names + 1] = k
            elseif type(v) == "string" then names[#names + 1] = v end
        end
        table.sort(names)
        if #names > 0 then return table.concat(names, ", ") end
    end
    return nil
end

-- info = { host, port, online, build, serverFlavour, serverFlavours, maps,
--          mismatch, https }
-- Returns the lines of the status block (no colour codes) and the colour key of
-- the reachability line.
function M.StatusLines(info)
    info = info or {}
    local out = {}
    local shown = tostring(info.host or "?")
    if info.hostIsDefault then
        out[#out + 1] = ("Using: not set -- using default %s port %s"):format(shown, tostring(info.port or "?"))
    elseif info.daemonic then
        -- Daemonic's InetRequest is HTTPS on 443 only; a port is never sent
        -- (measured 2026-11-28, see M.DAEMONIC_HINT).
        out[#out + 1] = "Using: https://" .. shown .. "  (Daemonic: always port 443)"
    elseif info.https then
        out[#out + 1] = "Using: https://" .. shown
    else
        out[#out + 1] = ("Using: %s  port %s"):format(shown, tostring(info.port or "?"))
    end
    local reach, colour = M.Reach(info.online, info.mismatch)
    out[#out + 1] = "Server: " .. reach
    if info.online == true then
        local bits = {}
        if info.build and info.build ~= "" then bits[#bits + 1] = "build " .. tostring(info.build) end
        local fl = listText(info.serverFlavours)
        if fl then bits[#bits + 1] = "serves " .. fl
        elseif info.serverFlavour and info.serverFlavour ~= "" then
            bits[#bits + 1] = "serves " .. tostring(info.serverFlavour)
        end
        if tonumber(info.maps) then bits[#bits + 1] = tostring(math.floor(tonumber(info.maps))) .. " maps loaded" end
        if #bits > 0 then out[#out + 1] = "Version: " .. table.concat(bits, ", ") end
    end
    return out, colour
end

-- Everything the panel shows, read from the Nav system. online stays
-- tri-state: an explicit false must NOT collapse to nil ("not checked yet").
function M.Snapshot(N, caps)
    caps = caps or {}
    local s = { host = "?", port = "?", https = caps.httpsOnly and true or false,
                daemonic = caps.httpsOnly and true or false }
    if not N then return s end
    if N.Resolve then
        local ok, h, p = pcall(function() return N:Resolve() end)
        if ok then s.host, s.port = h, p end
    end
    if tostring(s.port) == "443" then s.https = true end   -- = Nav:Url()
    s.hostIsDefault = N._hostIsDefault and true or false
    if N.IsOnline then
        local v = N:IsOnline()
        if v == true or v == false then s.online = v end
    end
    s.build, s.maps = N._build, N._maps
    s.serverFlavour, s.serverFlavours = N._serverFlavour, N._serverFlavours
    s.mismatch = N._flavourMismatch and true or false
    return s
end

M.HINT = "The nav server prints its own address block (\"Bot connection\") "
    .. "when it starts: look in its console window or server.log. Type the "
    .. "host and port it shows into the boxes above and press Save."

-- Daemonic can only make HTTPS requests on port 443 (measured on a live client
-- 2026-11-28: host:port and http:// both fail, an untrusted certificate is
-- refused). A plain nav server on 9920 is unreachable, wherever it runs.
M.DAEMONIC_HINT = "Daemonic only connects over HTTPS on port 443, so the Port box "
    .. "is ignored: type just the host (nav.autoazeroth.com, 127.0.0.1, or the nav "
    .. "PC's LAN address). Hosting nav yourself? Tick \"Daemonic: serve HTTPS on "
    .. "port 443\" in the AANav Manager. If nav runs on another PC, also run its "
    .. "trust file (Export trust file) on this PC."

-- The hint for this unlocker: caps is AA.Host.caps.
function M.HintFor(caps)
    if type(caps) == "table" and caps.httpsOnly then return M.DAEMONIC_HINT end
    return M.HINT
end

if AA then AA.NavConn = M end
return M
