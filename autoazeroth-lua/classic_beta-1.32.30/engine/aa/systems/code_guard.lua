-- aa/systems/code_guard.lua
-- Shadow-mode reporting of runtime introspection against the AA namespace.
--
-- Owner 2026-08-26: "i dont want someone to load my bot and then type
-- /dump aa****" -- then, choosing the shape: shadow mode first, Discord
-- webhook, and "report back what they tried to dump with their username".
--
-- === WHAT THIS IS, AND WHAT IT IS NOT =====================================
--
-- The engine ships as AES-encrypted AAENC1 bundles (tools/pack_engine.py), so a
-- customer never receives plaintext Lua on disk. That makes the LIVE `AA` table
-- the softest target by a wide margin, and `_G.AA` is a real global -- MEASURED
-- 2026-08-25, `/dump AA` reaches the whole engine including AA.Engine.
--
-- This module is NOT tamper-proof and must never be described as such. It runs
-- in the same Lua VM, at the same privilege, as the person it is watching. A
-- determined reader defeats it -- by calling pairs() directly, by loading their
-- own addon, by replacing SlashCmdList after us. It raises the cost of casual
-- extraction and, far more usefully, it tells you WHO tried.
--
-- === WHAT IT DOES ON A HIT ================================================
--
-- Owner 2026-08-26, escalating from the original shadow-only build: "rather
-- than allowing the dump to go ahead.. can we reload their game?"
--
-- It BLOCKS and reports. On a namespace hit the original handler is never
-- called, so the dump does not execute and nothing is printed.
--
-- NO RELOAD. Considered and rejected with the owner: reloading is disruption,
-- not protection -- refusing to call through is the thing that actually stops
-- the dump, and the reload only adds a way to brick a customer. A trigger that
-- recurs at load time would reload forever, and the user could not escape it
-- without deleting the addon. (`AA.Engine.protected.ReloadUI` exists and is the
-- call that would be used -- issecure() is false here, so a bare ReloadUI()
-- from this tainted context risks ADDON_ACTION_FORBIDDEN. Recorded so the next
-- person does not rediscover it and reach the opposite conclusion.)
--
-- It still does NOT error, log anyone out, or touch a license. Enforcement
-- beyond the block is a SERVER decision, made where the accused does not
-- control the code -- see docs/superpowers/specs/2026-08-26-code-guard-design.md.
--
-- Anything that is NOT a namespace hit is passed straight through untouched.
-- Blocking `/dump AchievementFrame` breaks legitimate use for no gain.
--
-- === EVERY ATTEMPT IS REPORTED, THE PATTERN ONLY SETS THE TAG =============
--
-- An earlier draft filtered to the AA namespace and discarded the rest. The
-- owner's call, and it is the better one: report EVERYTHING and tag it, because
-- a filter can only ever drop what the author failed to predict. NAMESPACE_HITS
-- decides the HIT / other tag, never whether the report is sent.
local Host, AA = ...

local json = Host.Utils.JSON
local http = Host.HTTP

local LOG = "CodeGuard"

-- === THE REPORTING URL ====================================================
--
-- Injected at PACK TIME by tools/pack_engine.py from tools/security.config.json
-- (gitignored, exactly as tools/ship.config.json already is). The repo holds
-- only this placeholder, so the URL never enters git history.
--
-- A dev build via deploy.ps1 does not run pack_engine, so the placeholder
-- survives and reportUrl() returns nil -- the guard still detects and still
-- writes to aa.log, and sends nothing. That is the correct dev behaviour.
--
-- *** IT IS A FILE-LOCAL UPVALUE AND MUST STAY ONE. *** Never assign it onto
-- AA, Guard, or any reachable table. The entire point of this module is that
-- someone is dumping our tables; putting the reporting URL inside one would
-- hand it to the first person who triggers the thing.
local REPORT_URL = "@@AA_SECURITY_WEBHOOK@@"

local function reportUrl()
    if type(REPORT_URL) ~= "string" then return nil end
    if REPORT_URL == "" then return nil end
    -- Unsubstituted placeholder -> this is a dev build, not a shipped bundle.
    if REPORT_URL:find("@@", 1, true) then return nil end
    return REPORT_URL
end

-- === WHAT COUNTS AS OURS ==================================================
--
-- Tag only -- see the header. Widen or narrow here and nothing else changes.
-- `%f[%w]aa` is a Lua frontier pattern: an "aa" at a word start, so it catches
-- AA, AA_LOADER, AAStatusBar, AANAV_HOST, AANAV_PORT and any AA* global added
-- later, plus the "AA." inside print(AA.VERSION). Matched lowercased.
--
-- All of those were MEASURED as live globals on 2026-08-25; AANAV_HOST and
-- AANAV_PORT in particular leak the nav server's address to a bare /dump.
local NAMESPACE_HITS = {
    "%f[%w]aa",
    "autoazeroth",
}

local function isNamespaceHit(text)
    local hit = false
    pcall(function()
        local t = tostring(text):lower()
        for _, pat in ipairs(NAMESPACE_HITS) do
            if t:find(pat) then hit = true return end
        end
    end)
    return hit
end

-- === RATE LIMITING ========================================================
--
-- Same 10s floor notifications.lua uses (notifications.lua:268 -- "hardcoded:
-- safe for Discord webhook limits"). Someone leaning on /dump must not be able
-- to flood the channel, and Discord will drop us if we try.
local RATE_LIMIT_SEC = 10
local DEDUP_SEC = 60        -- identical text inside this window reports once
local MAX_TEXT = 300        -- Discord field ceiling is 1024; be well under it

local Guard = {
    name = "CodeGuard",
    _ours = {},             -- slash key -> the wrapper WE installed
    _lastSend = 0,
    _lastSeen = {},         -- text -> time last reported
    _lastSlashAt = 0,       -- suppresses the DevTools_Dump double-report
}

local function now()
    local t = 0
    pcall(function() t = (GetTime and GetTime()) or 0 end)
    return t
end

-- Who is this? Laundered: unit reads can be SECRET under engine taint, and a
-- report is never worth throwing inside someone's slash command.
local function whoami()
    local discord, char, realm = "?", "?", "?"
    pcall(function()
        local d = AA.Auth and AA.Auth.GetDiscordUsername and AA.Auth:GetDiscordUsername()
        if type(d) == "string" and d ~= "" then discord = d end
    end)
    pcall(function()
        local n = AA.Unwrap and AA.Unwrap(UnitName("player")) or UnitName("player")
        if type(n) == "string" and n ~= "" then char = n end
    end)
    pcall(function()
        local r = GetRealmName and GetRealmName()
        r = AA.Unwrap and AA.Unwrap(r) or r
        if type(r) == "string" and r ~= "" then realm = r end
    end)
    return discord, char, realm
end

function Guard:_send(source, text, isHit)
    local url = reportUrl()
    if not url then
        -- Dev build. Still visible locally, which is how this gets tested.
        AA.Log:Debug(LOG, "[%s] %s %s (no report URL, dev build)",
                     source, isHit and "HIT" or "other", tostring(text))
        return
    end

    local discord, char, realm = whoami()
    local tag = isHit and "\240\159\148\180 HIT" or "\226\154\170 other"

    local payload = {
        embeds = { {
            title = "Introspection attempt",
            color = isHit and 15158332 or 9807270,   -- red / grey
            fields = {
                { name = "Account", value = discord, inline = true },
                { name = "Character", value = char .. "-" .. realm, inline = true },
                { name = "Via", value = source, inline = true },
                { name = "Tag", value = tag, inline = true },
                { name = "Version", value = tostring(AA.VERSION), inline = true },
                { name = "Typed", value = "```" .. tostring(text) .. "```", inline = false },
            },
        } },
    }

    -- *** FORM-ENCODED, NOT RAW JSON. THIS IS NOT A STYLE CHOICE. ***
    --
    -- MEASURED 2026-08-26. Posting the JSON body directly, exactly as
    -- notifications.lua does, gets:
    --
    --   status=400 {"message": "Cannot send an empty message", "code": 50006}
    --
    -- and it does so for a bare {"content":"hi"} too -- so the payload was never
    -- the problem. Host.HTTP:POST is (url, postdata, callback) with NO header
    -- parameter (notifications.lua:256 documents that discovery), so it cannot
    -- send Content-Type: application/json. Discord will not parse an unlabelled
    -- body, sees no content, and answers "empty message".
    --
    -- Discord's webhook API also accepts the form field `payload_json`, which
    -- needs no JSON content type. Same measurement, same client, same URL:
    --
    --   payload_json -> status=204
    --
    -- So the body is url-encoded into that field. Do NOT "simplify" this back to
    -- a raw json.encode -- it fails silently, at Debug, which is exactly how it
    -- went unnoticed the first time.
    local function urlEncode(s)
        return (s:gsub("[^%w%-%._~]", function(c)
            return string.format("%%%02X", string.byte(c))
        end))
    end

    pcall(function()
        local body = "payload_json=" .. urlEncode(json.encode(payload))
        http:POST(url, body, function(status, response)
            if status ~= 200 and status ~= 204 then
                AA.Log:Warn(LOG, "report POST failed: status=%s body=%s",
                            tostring(status), tostring(response):sub(1, 120))
            end
        end)
    end)
end

-- === THE TAUNT ============================================================
--
-- Owner 2026-08-26: a toast reading "Congrats {their username}, you have
-- dumped.... nothing."
--
-- It also fixes something the block introduced. A /dump that prints absolutely
-- nothing reads as a broken addon, and the first thing anyone does with a
-- broken addon is open a ticket. Saying it out loud costs nothing -- they
-- already know the dump failed, and the block, not the secrecy, is what
-- protects the code.
--
-- Named from the DISCORD account, not the character: it is the licensed
-- identity, it is what the Discord report will say, and it tells them we know
-- exactly who they are rather than which toon they happen to be on.
--
-- FOUR CHANNELS, because any one of them can be off or missing:
--   RaidWarningFrame  the big centre-screen text -- the "big warning" asked
--                     for, and it obeys none of OUR settings
--   UIErrorsFrame     the red line above the action bars
--   AA.Toasts         big + force, so it shows even with toasts switched off
--                     (force bypasses the enable gate -- toasts.lua:328)
--   print             the chat frame, which survives when frames are hidden
--
-- Every one is pcall'd separately: a failure in any channel must not stop the
-- others, and none of them may throw into the slash handler we hijacked.
function Guard:_taunt()
    local discord, char, realm = whoami()
    local who = discord
    if who == "?" or who == "" then who = char end
    if who == "?" or who == "" then who = "friend" end

    local msg = ("Congrats %s, you have dumped.... nothing."):format(who)

    pcall(function()
        if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo then
            RaidNotice_AddMessage(RaidWarningFrame, msg, ChatTypeInfo["RAID_WARNING"])
        end
    end)

    pcall(function()
        if UIErrorsFrame and UIErrorsFrame.AddMessage then
            UIErrorsFrame:AddMessage(msg, 1.0, 0.1, 0.1, 1.0, 6)
        end
    end)

    pcall(function()
        if AA.Toasts and AA.Toasts.Post then
            AA.Toasts:Post({
                -- "combat" because it is allowlisted for the SCREEN
                -- (toasts.lua ALLOWED_CATEGORIES); force covers the case where
                -- the user has that category switched off.
                category = "combat",
                title    = "Nice try",
                message  = msg,
                level    = "warn",
                big      = true,
                force    = true,
                spam     = true,   -- never collapse into a previous toast
            })
        end
    end)

    -- print on purpose: the chat channel of the four above, meant for the user.
    pcall(function() print("|cffff2020" .. msg .. "|r") end)
end

-- The one place a detection turns into a decision.
--
-- RETURNS TRUE TO BLOCK. The caller refuses to run the original handler on
-- true, and runs it normally on false or on any error -- see the wrapper.
--
-- *** THE BLOCK DECISION IS COMPUTED BEFORE, AND INDEPENDENTLY OF, EVERY
-- THROTTLE. *** The first version returned early on the dedup and rate-limit
-- paths, which are about not flooding Discord -- so a second `/dump AA` inside
-- the 60s dedup window would have been ALLOWED THROUGH. The throttles may
-- silence a report. They must never un-block a hit.
function Guard:_observe(source, raw)
    -- ADMINS ARE EXEMPT. An owner/admin dumping their own bot for dev work is not
    -- an extraction attempt -- pass straight through with no block, no taunt and
    -- no report. IsAdmin() (aa/core/admins.lua) is now SERVER-AUTHORITATIVE:
    -- AA.Auth:IsAdminEntitled() decides first, and a boolean answer wins EITHER
    -- WAY (including an explicit false denying exemption even to a name in the
    -- local list). The local Discord-name allow-list is consulted only when the
    -- server is silent (nil, e.g. not logged in yet or an old backend), and the
    -- gate fails closed -- no exemption -- when neither answers. pcall-guarded:
    -- a failure here must never turn into blocking a legitimate admin OR
    -- throwing into their slash handler.
    local admin = false
    pcall(function() admin = (AA.Admins and AA.Admins:IsAdmin()) and true or false end)
    if admin then return false end

    local text = tostring(raw or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if text == "" then return false end
    if #text > MAX_TEXT then text = text:sub(1, MAX_TEXT) .. " [...]" end

    local isHit = isNamespaceHit(text)
    local t = now()

    -- Everything from here to the send is REPORT throttling only.
    local report = true

    -- SlashCmdList.DUMP calls DevTools_Dump itself, so one /dump would other-
    -- wise report twice with two different renderings of the same act. The
    -- slash line is the useful one (it has what they actually TYPED), so it
    -- wins and the inner call is dropped. (With blocking on, a hit never
    -- reaches the inner call at all -- this still matters for a direct
    -- DevTools_Dump from another addon.)
    if source == "DevTools_Dump" and (t - self._lastSlashAt) < 1 then report = false end
    if source ~= "DevTools_Dump" then self._lastSlashAt = t end

    if self._lastSeen[text] and (t - self._lastSeen[text]) < DEDUP_SEC then report = false end
    if (t - self._lastSend) < RATE_LIMIT_SEC then report = false end

    if report then
        self._lastSeen[text] = t
        self._lastSend = t
        self:_send(source, text, isHit)
    end

    return isHit
end

-- === HOOKS ================================================================
--
-- MEASURED 2026-08-25, and the second line is why this list is not the obvious
-- one: SlashCmdList["RUN"] is NIL. /run is an alias of /script and both land on
-- ["SCRIPT"], so hooking "RUN" -- which the first draft of this did -- would
-- have been a silent no-op that looked installed and covered nothing.
local WATCHED_SLASH = {
    { key = "DUMP",   label = "/dump" },
    { key = "SCRIPT", label = "/script or /run" },
}

function Guard:_wrapSlash(key, label)
    pcall(function()
        local list = SlashCmdList
        if type(list) ~= "table" then return end

        -- Still ours from a previous install? Nothing to do.
        if self._ours[key] and rawequal(list[key], self._ours[key]) then return end

        local orig = list[key]
        if type(orig) ~= "function" then return end

        local wrapper = function(...)
            local args = { ... }
            -- FAIL OPEN. If _observe throws, ok is false, block stays false and
            -- the command runs exactly as it always did. A bug in the guard
            -- must never break /dump for a legitimate user -- the guard is
            -- worth less than the client working.
            local ok, blocked = pcall(function() return Guard:_observe(label, args[1]) end)
            if ok and blocked == true then
                pcall(function() Guard:_taunt(args[1]) end)
                return   -- original never called: the dump does not execute
            end
            return orig(...)
        end

        self._ours[key] = wrapper
        list[key] = wrapper
    end)
end

-- DevTools_Dump is NOT replaced any more: swapping a Blizzard global for a
-- function of ours is a visible change to the client's _G (the owner's rule is
-- that nothing of ours goes on _G). The /dump slash handler is still observed
-- through SlashCmdList.DUMP above, which is where a typed /dump lands; only a
-- direct DevTools_Dump call from another addon is no longer seen.
function Guard:_wrapDevTools()
end

-- Re-asserted on a slow ticker because addon load order is not ours to control:
-- anything loading after us can overwrite SlashCmdList entries, and a hook that
-- was silently replaced is worse than no hook at all -- it reports nothing while
-- looking installed.
local REASSERT_SEC = 30

function Guard:_install()
    for _, w in ipairs(WATCHED_SLASH) do
        self:_wrapSlash(w.key, w.label)
    end
    self:_wrapDevTools()
end

function Guard:Init()
    if self._init then return end
    self._init = true

    self:_install()

    if C_Timer and C_Timer.NewTicker then
        self._ticker = C_Timer.NewTicker(REASSERT_SEC, function()
            pcall(function() Guard:_install() end)
        end)
    end

    AA.Log:Debug(LOG, "shadow mode armed (%s)",
                 reportUrl() and "reporting" or "local log only")
end

AA.CodeGuard = Guard
return Guard
