-- aa/ui/panels/license.lua
-- License / session identity, the AANav server binding, and a live health test.
--
-- READ ONLY with respect to config. This panel must NEVER write the resolved
-- nav host or port back into the config profile. V1 shipped exactly that bug:
-- Init() wrote the resolved value into config/default.json, which then
-- permanently shadowed _config.lua so editing the file did nothing. See V1
-- aanav_client.lua:28-35.
local Host, AA = ...

local Theme = AA.Theme
local http = Host and Host.HTTP
local json = Host and Host.Utils and Host.Utils.JSON

local License = { name = "License" }

-- Same precedence as the engine's nav client: the plaintext _config.lua the
-- user edits wins, then a saved profile value, then the built-in fallback.
local FALLBACK_HOST = "127.0.0.1"
local FALLBACK_PORT = 9920

-- How long to wait before calling a health check dead. A wrong IP or a firewall
-- drop may never invoke the callback at all, so without this the label would sit
-- on "Testing..." forever and look like a UI bug rather than a nav problem.
local HEALTH_TIMEOUT = 10

-- Where the nav server is, per AA.Nav -- the ONE resolver.
--
-- This file used to carry its own copy of the read-every-_G-path helper and its
-- own copy of the global-then-saved-then-fallback precedence, mirroring
-- aa/systems/nav.lua. Two copies of one rule is how the panel and the client
-- come to disagree about which server they are talking to, which nav.lua's own
-- comment warned about while nothing enforced it.
--
-- It also stopped being merely duplicated on 2026-09-10 and became WRONG:
-- Nav:Resolve now CONSUMES AANAV_HOST/AANAV_PORT and clears the globals, so a
-- second reader looking them up directly finds nil and silently falls back to
-- 127.0.0.1 -- the panel would have reported a different server than the one
-- actually in use. See the CONSUME AND SCRUB block in aa/systems/nav.lua.
--
-- Read LATE (at panel refresh) is preserved: this calls through on each refresh
-- rather than caching at load, which is what the ordering demands -- NilName
-- auto-executes _-prefixed files and _autoazerothV2.lua sorts BEFORE
-- _config.lua, so at loader time the value does not exist yet.
local function resolveNav()
    if AA.Nav and AA.Nav.Resolve then
        local ok, host, port = pcall(function() return AA.Nav:Resolve() end)
        if ok and host and port then return tostring(host), tostring(port) end
    end
    -- AA.Nav absent (nav.lua failed to load): show the fallback it would use.
    return FALLBACK_HOST, tostring(FALLBACK_PORT)
end

local function navUrl()
    local host, port = resolveNav()
    return ("http://%s:%s"):format(host, port), host, port
end

function License:Create(parent)
    local scroll, content, setHeight = Theme:CreateScrollFrame(parent)
    self.frame = scroll
    self.content = content

    local y = -6

    local function section(title)
        local h = Theme:SectionHeader(content, title, "gold")
        h:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
        y = y - 20
    end

    local function row(label)
        local l = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(l, 11, "text_secondary")
        l:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
        l:SetText(label)
        local v = content:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(v, 11, "text_primary")
        v:SetPoint("TOPLEFT", content, "TOPLEFT", 150, y)
        v:SetJustifyH("LEFT")
        y = y - 18
        return v
    end

    section("License")
    self._account = row("Account")
    self._expires = row("Expires")
    self._session = row("Session")

    y = y - 10
    section("Navigation server")
    self._navHost = row("Host")
    self._navPort = row("Port")

    y = y - 6
    -- NO TEST CONNECTION BUTTON (owner, 2026-07-30). A health check you have to
    -- remember to press tells you the server was up whenever you last pressed
    -- it, which is not the question anyone is asking. It polls every 30s now and
    -- the label is always current.
    local navLabel = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(navLabel, 11, "text_secondary")
    navLabel:SetPoint("TOPLEFT", content, "TOPLEFT", 6, y)
    navLabel:SetText("Nav server")
    navLabel:SetWidth(110); navLabel:SetJustifyH("LEFT")

    local result = content:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(result, 11, "text_dim")
    result:SetPoint("LEFT", navLabel, "RIGHT", 8, 0)
    result:SetJustifyH("LEFT")
    result:SetText("Checking...")
    self._testResult = result
    y = y - 26

    License:_startHealthPolling()

    setHeight(-y + 12)
    self:Refresh()
    return scroll
end

function License:_setResult(text, colorKey)
    if self._testResult then
        self._testResult:SetText(text)
        self._testResult:SetTextColor(Theme.c(colorKey or "text_dim"))
    end
end

-- Poll the nav server every 30s and keep the label current.
--
-- Routed through AA.Nav:CheckHealth rather than re-issuing the HTTP call here.
-- This panel used to own a second, near-identical copy of the request; two
-- copies means two places to fix when the protocol moves, and they can disagree
-- about which host they are talking to. One client, one truth.
local HEALTH_POLL = 30

function License:_startHealthPolling()
    if self._healthTicker then return end
    local function poll()
        if not AA.Nav then
            License:_setResult("No nav client", "red")
            return
        end
        AA.Nav:CheckHealth(function(ok, resp)
            if ok then
                -- resp.version is the PROTOCOL version (always 2, do not
                -- repurpose -- aanav-server/src/main.cpp:1464-1465);
                -- build_version is the human build that identifies the server.
                local build = type(resp) == "table" and resp.build_version
                if type(build) == "string" and build ~= "" then
                    if build:sub(1, 1) ~= "v" then build = "v" .. build end
                    License:_setResult("Healthy  -  " .. build, "green")
                else
                    License:_setResult("Healthy", "green")
                end
            else
                License:_setResult("Offline  -  " .. tostring(resp), "red")
            end
        end)
    end
    poll()
    self._healthTicker = C_Timer.NewTicker(HEALTH_POLL, poll)
end


function License:Refresh()
    if not self.frame then return end

    local discord = AA.Auth and AA.Auth:GetDiscordUsername()
    self._account:SetText(discord and tostring(discord) or "-")

    -- Expiry METADATA (an ISO-8601 date string), never a credential. Date part
    -- only; the time adds nothing here.
    local exp = AA.Auth and AA.Auth:GetLicenseExpiresAt()
    self._expires:SetText(exp and tostring(exp):sub(1, 10) or "-")

    -- NOTE: Theme.c() returns FOUR values (r,g,b,a). It must be the sole
    -- argument to SetTextColor -- putting it inside an and/or expression
    -- truncates it to ONE value, and SetTextColor(r) throws for missing
    -- arguments. That bug aborted this function before it reached the nav rows
    -- below, which is why Host and Port rendered blank.
    local authed = AA.Auth and AA.Auth:IsAuthenticated()
    if authed then
        self._session:SetText("Active")
        self._session:SetTextColor(Theme.c("green"))
    else
        self._session:SetText("Not authenticated")
        self._session:SetTextColor(Theme.c("red"))
    end

    local host, port = resolveNav()
    self._navHost:SetText(host)
    self._navPort:SetText(port)
end

AA.Panels = AA.Panels or {}
AA.Panels.License = License
if AA.MainWindow then AA.MainWindow:RegisterPanel("License", License) end
return License
