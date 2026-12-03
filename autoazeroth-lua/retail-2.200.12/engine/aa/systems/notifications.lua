-- aa/systems/notifications.lua
-- AA.Notifications -- Discord webhook alerts for an unattended bot.
--
-- Ported from V1 (engine/systems/notifications.lua, 630 lines) on the owner's
-- instruction to re-adopt V1's Notifications tab rather than the engine's
-- req/discord.lua. They are not equivalent: the engine's is 69 lines firing a DM on
-- one event (queue pop) through THEIR webhook. V1's is a full channel -- rich
-- embeds, per-event toggles, rate limiting, a periodic session report -- pointed
-- at the USER'S OWN webhook, which is the only version a de-merged product can
-- ship.
--
-- V2 HAS NEEDED THIS ALREADY: aa/systems/recovery.lua calls
-- AA.Notifications:Send("death_recovery", ...) at three points, and every one has
-- been a guarded no-op since it landed because the module did not exist.
--
-- CHANGED ON THE WAY ACROSS:
--   * AA.Config:RegisterDefaults does not exist in V2. Defaults live in a table
--     and are supplied at the READ site via cfg() -- the same fix three other
--     ported modules needed, where a Get with no default silently disabled the
--     whole system.
--   * Host.HTTP:POST(url, body, callback) is identical in both, so the transport
--     needed nothing.
local Host, AA = ...
-- These natives are on AA.Native, not on the real _G (boot.lua). Resolved at call time,
-- so an absent one behaves as before: issecretvalue -> false, the others raise.
local function issecretvalue(...)
    local f = (AA and AA.Native and AA.Native.issecretvalue) or (AA and AA.Host and AA.Host.issecretvalue)
    if f then return f(...) end
    return false
end

local json = Host.Utils.JSON
local http = Host.HTTP

local Notifications = {
    name = "Notifications",
    _lastSendTimes = {},   -- per-event-type timestamps
    _lastGlobalSend = 0,   -- global rate limit timestamp
    _lastRunningState = nil,
    _reportTimer = nil,
    _targetingTracked = {}, -- {guid = firstSeenTime}
    _authExpiringFired = false, -- edge-trigger latch for the auth_expiring check
    _session = {
        startTime = 0,
        questsCompleted = 0,
        goldEarned = 0,
        itemsLooted = 0,
        deaths = 0,
        pvpDeaths = 0,
        whispers = {},
        currentTask = "",
    },
}

local DEFAULTS = {
    discord_webhook_url = "",
    enabled = false,
    report_interval = 60,
    bot_name = "",
    -- Per-event toggles (all default false)
    on_script_complete = false,
    on_plugin_error = false,
    on_player_targeting = false,
    on_inventory_full = false,
    on_wq_complete = false,
    on_threat_detected = false,
    on_wq_queue_done = false,
    on_watchdog = false,
    on_auth_expiring = false,
    on_pvp_death = false,
    on_custom = false,   -- script/plugin notifications via AA.NotifAdd (opt-in)
    on_pve_death = false,
    on_periodic_report = false,
    on_stuck = false,
    on_disconnect = false,
    on_gold_threshold = false,
    on_whisper = false,
    on_death_recovery = false,
    on_notable_loot = false,
    on_bot_start_stop = false,
    -- A HARD QUEST STUCK: a timed quest that failed twice (the first failure is
    -- retried without telling anyone), a retry that could not go on, or an
    -- untimed quest that failed (an escort). Each HOLDS the bot until a human
    -- sorts it (QuestEngine:_failedHoldTick), so this one is ON by default: an
    -- unattended bot standing still with nobody told is the failure it exists
    -- to prevent. Still needs the master switch and a webhook.
    on_quest_failed = true,
    -- Thresholds for the edge-triggered checks below (not per-event on/off
    -- switches -- those are the on_* keys above).
    gold_threshold_amount = 100000,  -- copper (10g); fires when GetMoney() drops below this
    auth_expiring_hours = 72,        -- fires once when the license has <= this many hours left
}

-- Read-site defaults: V2's Config has no RegisterDefaults, and a Get with no
-- default returns nil -- which for an `enabled` flag means silently off.
local function cfg(key)
    return AA.Config:Get("notifications." .. key, DEFAULTS[key])
end

-- Severity colors (Discord embed color integers)
local COLORS = {
    success = 65280,     -- 0x00FF00 green
    warning = 16776960,  -- 0xFFFF00 yellow
    danger  = 16711680,  -- 0xFF0000 red
    info    = 3447003,   -- 0x3498DB blue
}

-- Local-vs-UTC offset in seconds (local minus UTC), computed at the current
-- instant. Used to convert the license's UTC "expiresAt" ISO string (from the
-- auth backend) into an epoch comparable with time()/GetServerTime(). Coarse
-- by design (day/hour-granularity warning, not a precise deadline) so DST
-- edge cases are acceptable.
local function _localUtcOffsetSeconds()
    local now = time()
    local ok, utcT = pcall(date, "!*t", now)
    if not ok or type(utcT) ~= "table" then return 0 end
    local ok2, utcEpoch = pcall(time, utcT)
    if not ok2 or type(utcEpoch) ~= "number" then return 0 end
    return now - utcEpoch
end

-- Parse an ISO-8601 UTC timestamp ("2026-08-01T12:00:00.000Z") into an epoch
-- second comparable with time(). Metadata-only (a plain date string) -- never
-- touches credentials.
local function _parseIsoToEpoch(iso)
    if type(iso) ~= "string" then return nil end
    local y, mo, d, h, mi, s = iso:match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
    if not y then return nil end
    local ok, t = pcall(time, {
        year = tonumber(y), month = tonumber(mo), day = tonumber(d),
        hour = tonumber(h), min = tonumber(mi), sec = tonumber(s),
    })
    if not ok or type(t) ~= "number" then return nil end
    return t + _localUtcOffsetSeconds()
end

local function getCharFooter()
    local name = AA.Unwrap(UnitName("player"))
    if type(name) ~= "string" or name == "" then name = "Unknown" end
    local realm = GetRealmName() or ""
    local timeStr = date("%H:%M", GetServerTime())
    return string.format("%s-%s | %s", name, realm, timeStr)
end

local function buildEmbed(title, color, fields, description)
    return {
        embeds = {{
            title = title,
            color = color,
            description = description,
            fields = fields or {},
            footer = { text = getCharFooter() },
        }}
    }
end

local function posText(x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" then return nil end
    return string.format("%.1f, %.1f%s", x, y,
        type(z) == "number" and string.format(", %.1f", z) or "")
end

-- One line per attacker: "Kolkar Wrangler (level 12) at -1203.4, -2755.1, 91.8".
-- A level that did not read is "?", and a skull (-1) is "??" as the client
-- shows it. No attacker at all is "Unknown" -- a fall or a drowning has none.
local function killedByText(data)
    local list = data.attackers
    if type(list) ~= "table" or #list == 0 then return data.attacker or "Unknown" end
    local lines = {}
    for i = 1, #list do
        local a = list[i]
        local level = "?"
        if type(a.level) == "number" then level = a.level > 0 and tostring(a.level) or "??" end
        local line = string.format("%s (level %s)", type(a.name) == "string" and a.name or "Unknown", level)
        local at = posText(a.x, a.y, a.z)
        if at then line = line .. " at " .. at end
        lines[#lines + 1] = line
    end
    return table.concat(lines, "\n")
end

-- What both death embeds share: our level, the zone, where we died, and why.
local function deathFields(data, fields)
    if data.playerLevel then
        fields[#fields + 1] = { name = "Your Level", value = tostring(data.playerLevel), inline = true }
    end
    fields[#fields + 1] = { name = "Zone", value = data.zone or "?", inline = true }
    fields[#fields + 1] = { name = "Died At", value = posText(data.x, data.y, data.z) or "?", inline = true }
    fields[#fields + 1] = { name = "Reason", value = data.reason or "?", inline = false }
    return fields
end

local FORMATTERS = {
    wq_complete = function(data)
        return buildEmbed("World Quest Complete", COLORS.success, {
            { name = "Quest",  value = data.quest  or "?", inline = true },
            { name = "Reward", value = data.reward or "?", inline = true },
            { name = "Zone",   value = data.zone   or "?", inline = true },
        })
    end,
    wq_queue_done = function(data)
        return buildEmbed("WQ Queue Complete", COLORS.success, {
            { name = "Quests Done", value = tostring(data.count or 0), inline = true },
            { name = "Time",        value = data.elapsed or "?",       inline = true },
        })
    end,
    script_complete = function(data)
        return buildEmbed("Script Complete", COLORS.success, {
            { name = "Script", value = data.script or "?", inline = true },
        })
    end,
    periodic_report = function(data)
        return buildEmbed("Periodic Report", COLORS.info, {
            { name = "Quests Done",  value = tostring(data.questsCompleted or 0), inline = true },
            { name = "Gold Earned",  value = data.goldStr or "0g",                inline = true },
            { name = "Deaths",       value = tostring(data.deaths or 0),          inline = true },
            { name = "Running Time", value = data.runTime or "?",                 inline = true },
            { name = "Current Task", value = data.currentTask or "Idle",          inline = false },
        })
    end,
    pvp_death = function(data)
        return buildEmbed("PvP Death", COLORS.danger, deathFields(data, {
            { name = "Killed By", value = data.attacker or "Unknown", inline = true },
            { name = "Class",     value = data.class    or "?",       inline = true },
            { name = "Level",     value = tostring(data.level or "?"),inline = true },
        }))
    end,
    -- `data.attackers` is AA.SessionReport's list ({ name, level, hp, x, y, z }
    -- each): everything that was on us, because with two mobs up nothing here
    -- can say which landed the last hit -- the combat log that could is
    -- protected (client-api.md [CBAPI-4]).
    pve_death = function(data)
        return buildEmbed("PvE Death", COLORS.danger, deathFields(data, {
            { name = "Killed By", value = killedByText(data), inline = false },
        }))
    end,
    -- `data` is AA.StuckReport's (aa/systems/stuck_report.lua): where, in which
    -- zone, why -- and for a TERMINAL one how many moves failed there and what
    -- the bot is set to do about it. A caller that passes only a reason gets
    -- the one-field alert this always was.
    stuck = function(data)
        local fields = {
            { name = "Reason", value = tostring(data.reason or "Path failed"), inline = false },
        }
        if type(data.x) == "number" and type(data.y) == "number" then
            fields[#fields + 1] = { name = "Where", inline = true,
                value = string.format("%.0f, %.0f%s", data.x, data.y,
                    type(data.z) == "number" and string.format(", %.0f", data.z) or "") }
        end
        if type(data.zone) == "string" and data.zone ~= "" then
            fields[#fields + 1] = { name = "Zone", value = data.zone, inline = true }
        end
        if data.terminal then
            fields[#fields + 1] = { name = "Failed moves here", value = tostring(data.count or "?"),
                                    inline = true }
            local doing = ({ none = "Nothing (no last resort set)", stop = "Stopping the bot",
                             hearth = "Using the hearthstone" })[data.action]
            if doing then fields[#fields + 1] = { name = "Now", value = doing, inline = false } end
        end
        return buildEmbed(data.terminal and "Hard Stuck" or "Navigation Stuck",
            data.terminal and COLORS.danger or COLORS.warning, fields)
    end,
    disconnect = function(data)
        return buildEmbed("Unexpected Disconnect", COLORS.danger, {
            { name = "Last State", value = data.state or "Unknown", inline = true },
        })
    end,
    whisper = function(data)
        return buildEmbed("Whisper Received", COLORS.warning, {
            { name = "From",    value = data.sender  or "?", inline = true },
            { name = "Message", value = data.message or "",  inline = false },
        })
    end,
    player_targeting = function(data)
        return buildEmbed("Player Targeting You", COLORS.warning, {
            { name = "Player",   value = data.name  or "?",              inline = true },
            { name = "Duration", value = (data.duration or "?") .. "s",  inline = true },
        })
    end,
    -- Two shapes. The chat-driven epic+ alert passes item + quality, as it
    -- always did. A Notable Loot LIST gain (see _scanNotable) passes `gained`
    -- and the rest instead, and has no quality to show.
    notable_loot = function(data)
        if data.gained then
            return buildEmbed("Notable Loot", COLORS.success, {
                { name = "Item",      value = data.item or "?",                inline = true },
                { name = "Gained",    value = "+" .. tostring(data.gained),    inline = true },
                { name = "Now Held",  value = tostring(data.total or "?"),     inline = true },
                { name = "Character", value = data.character or "?",           inline = true },
                { name = "Zone",      value = data.zone or "?",                inline = true },
            })
        end
        return buildEmbed("Notable Loot", COLORS.success, {
            { name = "Item",    value = data.item    or "?", inline = true },
            { name = "Quality", value = data.quality or "?", inline = true },
        })
    end,
    inventory_full = function(data)
        return buildEmbed("Inventory Full", COLORS.warning, {})
    end,
    gold_threshold = function(data)
        return buildEmbed("Gold Threshold Reached", COLORS.info, {
            { name = "Total Gold", value = data.gold or "?", inline = true },
        })
    end,
    bot_start_stop = function(data)
        local action = data.running and "Started" or "Stopped"
        return buildEmbed("Bot " .. action, COLORS.info, {})
    end,
    plugin_error = function(data)
        return buildEmbed("Plugin Error", COLORS.danger, {
            { name = "Plugin", value = data.plugin or "?",  inline = true },
            { name = "Error",  value = data.error  or "?",  inline = false },
        })
    end,
    auth_expiring = function(data)
        return buildEmbed("Auth Expiring", COLORS.warning, {
            { name = "Expires In", value = data.timeLeft or "?", inline = true },
        })
    end,
    threat_detected = function(data)
        return buildEmbed("Threat Detected \226\128\148 Bot Stopped", COLORS.danger, {
            { name = "Reason", value = data.reason or "?", inline = true },
            { name = "Detail", value = data.detail or "?", inline = false },
        })
    end,
    watchdog = function(data)
        return buildEmbed("Watchdog Alert", COLORS.warning, {
            { name = "Reason", value = data.reason or "?", inline = true },
            { name = "Detail", value = data.detail or "?", inline = false },
        })
    end,
    -- QuestEngine:_failedNotify: the quest, the guide step, why it is stuck
    -- (failed twice / the retry could not go on / an untimed quest failed),
    -- and where the character is standing waiting.
    quest_failed = function(data)
        local fields = {
            { name = "Quest",     value = tostring(data.quest or "?"),     inline = true },
            { name = "Why",       value = tostring(data.why or "?"),       inline = true },
            { name = "Guide",     value = string.format("%s, step %s", tostring(data.guide or "?"),
                                      tostring(data.step or "?")),        inline = false },
            { name = "Character", value = tostring(data.character or "?"), inline = true },
            { name = "Zone",      value = tostring(data.zone or "?"),      inline = true },
            { name = "Where",     value = tostring(data.where or "?"),     inline = true },
            { name = "Now",       value = tostring(data.now or ("Holding in place (defending if attacked) until you "
                                      .. "abandon + re-accept it, or press Start.")), inline = false },
        }
        return buildEmbed("Hard Quest Stuck -- Needs You", COLORS.danger, fields, data.message)
    end,
    death_recovery = function(data)
        return buildEmbed("Death Recovery", COLORS.info, {
            { name = "Stage", value = data.stage or "?", inline = true },
        })
    end,
}

-- (A JSON_HEADERS constant lived here and was never sendable -- HTTP:POST takes
-- no headers. Removed rather than left as decoration: a header table sitting
-- beside a POST reads as "the content type is handled", which is the assumption
-- that let the 50006 failure below go unnoticed.)

-- Percent-encode for the form body below. Byte-wise, so the multi-byte UTF-8 in
-- an emoji or a non-ASCII character name survives intact.
local function urlEncode(s)
    return (s:gsub("[^%w%-%._~]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

-- *** FORM-ENCODED, NOT RAW JSON. ***
--
-- MEASURED 2026-08-26 against a live webhook: posting the JSON body directly --
-- which is what this function did -- returns
--
--   status=400 {"message": "Cannot send an empty message", "code": 50006}
--
-- for EVERY payload, including a bare {"content":"hi"}. So no notification this
-- module has ever sent has arrived. The cause is one line below the old body:
-- HTTP:POST is (url, postdata, callback) with NO header parameter -- the note
-- that used to live here recorded that discovery but drew the wrong conclusion
-- from it. Without Content-Type: application/json, Discord will not parse the
-- body, sees no content, and rejects it as empty.
--
-- Discord's webhook API accepts the form field `payload_json`, which needs no
-- JSON content type. Same client, same URL, same moment: status=204.
local function doPost(url, payload)
    local body = "payload_json=" .. urlEncode(json.encode(payload))
    http:POST(url, body, function(status, response)
        if status ~= 200 and status ~= 204 then
            AA.Log:Warn("Notifications", "Webhook POST failed: status=%s body=%s", tostring(status), tostring(response):sub(1, 200))
        end
    end)
end

local RATE_LIMIT_SEC = 10  -- hardcoded: safe for Discord webhook limits

function Notifications:_isRateLimited(eventType)
    local now = GetTime()

    -- Global floor
    if (now - self._lastGlobalSend) < RATE_LIMIT_SEC then
        return true
    end
    -- Per-event
    if self._lastSendTimes[eventType] and (now - self._lastSendTimes[eventType]) < RATE_LIMIT_SEC then
        return true
    end
    return false
end

function Notifications:_recordSend(eventType)
    local now = GetTime()
    self._lastGlobalSend = now
    self._lastSendTimes[eventType] = now
end

function Notifications:Send(eventType, data, opts)
    if not cfg("enabled") then return end
    -- Read through cfg() so an event's DEFAULTS entry applies (on_quest_failed
    -- defaults on); every other on_* default is false, as the bare read was.
    if not cfg("on_" .. eventType) then return end
    -- opts.bypassRate lets safety-critical callers (e.g. Sentinel threat alerts,
    -- which are already debounced by their own cooldown) skip the 10s webhook
    -- floor so they aren't dropped when racing routine notifications.
    if not (opts and opts.bypassRate) and self:_isRateLimited(eventType) then return end

    local url = cfg("discord_webhook_url")
    if not url or url == "" then return end

    local formatter = FORMATTERS[eventType]
    if not formatter then
        AA.Log:Warn("Notifications", "No formatter for event: %s", eventType)
        return
    end

    local payload = formatter(data or {})

    -- Override bot name if configured
    local botName = cfg("bot_name")
    if botName and botName ~= "" then
        payload.username = botName
    end

    self:_recordSend(eventType)
    doPost(url, payload)
end

function Notifications:SendRaw(title, message, color, fields)
    if not cfg("enabled") then return end
    local url = cfg("discord_webhook_url")
    if not url or url == "" then return end
    if self:_isRateLimited("_raw") then return end

    local payload = buildEmbed(title, color or COLORS.info, fields, message)
    local botName = cfg("bot_name")
    if botName and botName ~= "" then
        payload.username = botName
    end

    self:_recordSend("_raw")
    doPost(url, payload)
end

-- Public API for script/plugin authors (mirrors AA.StatsAdd): fire a Discord
-- notification through the same pipeline the built-in events use. Gated by the
-- dedicated "on_custom" toggle (default OFF -> opt-in) on top of SendRaw's own
-- enabled/webhook/rate-limit checks. level: "info"|"success"|"warning"|"danger"
-- (color); title/message strings. Auto-scoped: prefixes the title with the
-- source (a plugin's name if called during plugin load, else the passed source
-- or none) so the user knows which addon fired it.
function Notifications:AddCustom(title, message, level, source)
    if not cfg("on_custom") then return end
    title = (type(title) == "string" and title ~= "") and title or "Notification"
    if type(source) == "string" and source ~= "" then
        title = "[" .. source .. "] " .. title
    end
    self:SendRaw(title, (type(message) == "string") and message or "", COLORS[level] or COLORS.info)
end

function Notifications:TestWebhook()
    local url = cfg("discord_webhook_url")
    if not url or url == "" then
        AA.Log:Warn("Notifications", "No webhook URL configured.")
        return false
    end

    local payload = buildEmbed("Test Notification", COLORS.info, {
        { name = "Status", value = "Webhook is working!", inline = false },
    })
    local botName = cfg("bot_name")
    if botName and botName ~= "" then
        payload.username = botName
    end

    doPost(url, payload)
    return true
end

-- AA.SessionReport samples once a second, so its report of a death exists
-- within about one second of PLAYER_DEAD. Two leaves room for the dead flag
-- lagging the event.
local DEATH_REPORT_WAIT = 2

-- pcall(ObjectPosition, unit) answers ok, x, y, z -- FOUR values
-- (client-api.md [CBAPI-10]).
local function unitPosition(unit)
    if type(ObjectPosition) ~= "function" then return nil end
    local ok, x, y, z = pcall(ObjectPosition, unit)
    if ok and type(x) == "number" and type(y) == "number" then return x, y, z end
    return nil
end

-- GetSubZoneText() is "" (not nil) outside a named subzone, so `or` alone
-- never reached the zone name.
local function deathZone()
    local sub, zone = GetSubZoneText(), GetZoneText()
    if type(sub) == "string" and sub ~= "" then return sub end
    if type(zone) == "string" and zone ~= "" then return zone end
    return "?"
end

-- The second half of a death notification: add what AA.SessionReport made of
-- it. Its report is only OURS if it was written for this death -- the sampler
-- runs only while the bot does, so a death with the bot stopped has none, and
-- an older report must not be passed off as this one's reason.
function Notifications:_sendDeath(eventType, data, diedAt)
    local rep
    local SR = AA.SessionReport
    if SR and SR.Deaths then
        local okD, list = pcall(SR.Deaths, SR)
        local last = okD and type(list) == "table" and list[#list] or nil
        if type(last) == "table" and type(last.t) == "number" and last.t >= diedAt - 3 then rep = last end
    end
    if rep then
        data.reason = tostring(rep.verdict or "unknown")
        local f = rep.fight
        if type(f) == "table" then
            data.reason = data.reason .. string.format("\nFight: %ds, began at %s%% health, max %s attackers",
                math.floor((tonumber(f.secs) or 0) + 0.5),
                type(f.startHp) == "number" and tostring(math.floor(f.startHp + 0.5)) or "?",
                type(f.maxAtt) == "number" and tostring(f.maxAtt) or "?")
        end
        if type(rep.doing) == "string" then data.reason = data.reason .. "\nWas: " .. rep.doing end
        -- The last LIVING sample saw the attackers where they stood as we
        -- died; the list read at PLAYER_DEAD may already have dropped them.
        if type(rep.attackers) == "table" and #rep.attackers > 0 then data.attackers = rep.attackers end
        if data.x == nil then data.x, data.y, data.z = rep.x, rep.y, rep.z end
        data.playerLevel = data.playerLevel or rep.level
    else
        data.reason = "Not recorded (no session report for this death -- bot stopped or paused)"
    end
    -- Two literal sends, not Send(eventType): tools/test_settings_controls.lua
    -- finds an event's emitter by its self:Send("...") call.
    if eventType == "pvp_death" then
        self:Send("pvp_death", data)
    else
        self:Send("pve_death", data)
    end
end

function Notifications:_registerListeners()
    -- Death events
    local deathFrame = Host.CreateEventFrame("Frame")
    deathFrame:RegisterEvent("PLAYER_DEAD")
    deathFrame:SetScript("OnEvent", function()
        self._session.deaths = self._session.deaths + 1
        -- Check last attacker. UnitExists/UnitIsPlayer/UnitIsEnemy can be
        -- SECRET BOOLEANS under ForceTaint_Strong -- bare truthiness on a
        -- secret boolean THROWS, so gate each one through AA.SafeBool
        -- (fail-safe default: assume "no" so we fall through to the pve_death
        -- branch rather than risk misreporting a pvp kill).
        local attacker = nil
        local attackerIsPlayer = false
        local targetExists = AA.SafeBool(false, UnitExists, "target")
        if targetExists then
            local targetIsPlayer = AA.SafeBool(false, UnitIsPlayer, "target")
            local targetIsEnemy = AA.SafeBool(false, UnitIsEnemy, "player", "target")
            if targetIsPlayer and targetIsEnemy then
                local n = AA.Unwrap(UnitName("target"))
                attacker = (type(n) == "string") and n or nil
                attackerIsPlayer = true
            end
        end

        -- Everything below is read NOW, at the death, and sent a moment later:
        -- the reason is AA.SessionReport's verdict, and its 1 Hz sampler has
        -- not seen this death yet.
        local data = { zone = deathZone(), playerLevel = AA.UnwrapNum(UnitLevel("player")) }
        data.x, data.y, data.z = unitPosition("player")
        local eventType = "pve_death"

        if attackerIsPlayer then
            eventType = "pvp_death"
            self._session.pvpDeaths = self._session.pvpDeaths + 1
            local _, class = UnitClass("target")
            class = AA.Unwrap(class)
            if type(class) ~= "string" then class = nil end
            data.attacker = attacker or "Unknown"
            data.class = class or "?"
            data.level = AA.UnwrapNum(UnitLevel("target")) or "?"
        else
            -- THE "Killed By: Unknown" BUG: this branch never named anyone --
            -- `attacker` above is only ever set for an enemy PLAYER. Who was on
            -- us comes from the threat list (the session report's copy of it
            -- when it has one, see _sendDeath), and failing that a hostile
            -- target.
            local SR = AA.SessionReport
            if SR and SR.Attackers then
                local okA, list = pcall(SR.Attackers)
                if okA and type(list) == "table" and #list > 0 then data.attackers = list end
            end
            if not data.attackers and targetExists
                and AA.SafeBool(false, UnitCanAttack, "player", "target") then
                local n = AA.Unwrap(UnitName("target"))
                local a = { name = (type(n) == "string") and n or nil,
                            level = AA.UnwrapNum(UnitLevel("target")) }
                a.x, a.y, a.z = unitPosition("target")
                data.attackers = { a }
            end
        end

        local diedAt = GetTime()
        if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
            C_Timer.After(DEATH_REPORT_WAIT, function() self:_sendDeath(eventType, data, diedAt) end)
        else
            self:_sendDeath(eventType, data, diedAt)
        end
    end)

    -- Path failed
    -- Fired by AA.StuckReport: (reason, info). It already says an ordinary
    -- failure at most once per spot per ten minutes, and a TERMINAL one exactly
    -- once per streak -- so that one skips the webhook floor rather than be
    -- dropped behind a routine alert sent a few seconds earlier.
    AA.Events:On("PATH_FAILED", function(reason, info)
        local data = { reason = reason or "Path failed" }
        if type(info) == "table" then
            data.x, data.y, data.z, data.zone = info.x, info.y, info.z, info.zone
            data.terminal, data.count, data.action = info.terminal, info.count, info.action
        end
        self:Send("stuck", data, data.terminal and { bypassRate = true } or nil)
    end)

    -- Whisper
    local whisperFrame = Host.CreateEventFrame("Frame")
    whisperFrame:RegisterEvent("CHAT_MSG_WHISPER")
    whisperFrame:SetScript("OnEvent", function(_, _, msg, sender)
        -- Chat payloads can be SECRET under ForceTaint_Strong; launder both
        -- before they reach table storage / json.encode (a secret flowing
        -- into json.encode throws on the encode's string ops).
        local umsg = AA.Unwrap(msg)
        if type(umsg) ~= "string" then umsg = "" end
        local usender = AA.Unwrap(sender)
        if type(usender) ~= "string" then usender = "Unknown" end
        table.insert(self._session.whispers, { sender = usender, message = umsg, time = GetTime() })
        self:Send("whisper", { sender = usender, message = umsg })
    end)

    -- Plugin error
    AA.Events:On("PLUGIN_ERROR", function(plugin, err)
        self:Send("plugin_error", { plugin = plugin or "?", error = err or "?" })
    end)

    -- Notable loot (listen to CHAT_MSG_LOOT for epic+ items)
    local lootFrame = Host.CreateEventFrame("Frame")
    lootFrame:RegisterEvent("CHAT_MSG_LOOT")
    lootFrame:SetScript("OnEvent", function(_, _, msg)
        -- Chat strings can be SECRET in restricted instances (:match throws).
        if issecretvalue(msg) then return end
        self._session.itemsLooted = self._session.itemsLooted + 1
        -- Check for epic+ quality in the loot message
        local itemLink = msg:match("|c%x+|Hitem:.+|h%[(.-)%]|h|r")
        -- An item on the Notable Loot list is reported by the bag-gain path
        -- below (with count and zone); reporting it here too would be two
        -- messages for one catch.
        local lootId = tonumber(msg:match("|Hitem:(%d+)"))
        if lootId and self:_notableSet()[lootId] then itemLink = nil end
        if itemLink then
            local _, _, quality = GetItemInfo(itemLink)
            if quality and quality >= 4 then -- 4 = Epic
                self:Send("notable_loot", {
                    item = itemLink,
                    quality = quality == 4 and "Epic" or "Legendary",
                })
            end
        end
    end)

    -- Notable Loot LIST: a listed item entering the bags. See _scanNotable.
    -- BAG_UPDATE is registered as well as BAG_UPDATE_DELAYED for a client that
    -- lacks the latter; both only ARM a short one-shot timer, so a burst of
    -- either is one scan. Each registration is pcall'd -- an unknown event
    -- name throws on some builds, and one failing must not lose the other.
    local bagFrame = Host.CreateEventFrame("Frame")
    pcall(bagFrame.RegisterEvent, bagFrame, "BAG_UPDATE_DELAYED")
    pcall(bagFrame.RegisterEvent, bagFrame, "BAG_UPDATE")
    -- Entering the world, and any notifications setting changing (the master
    -- switch, the toggle, the list itself -- all live under "notifications."),
    -- take a baseline straight away, so the FIRST catch after a login or a
    -- toggle is a gain against it rather than the read that sets it.
    pcall(bagFrame.RegisterEvent, bagFrame, "PLAYER_ENTERING_WORLD")
    bagFrame:SetScript("OnEvent", function() self:_armNotableScan() end)
    AA.Events:On("CONFIG_CHANGED", function(path)
        if type(path) == "string" and path:sub(1, 14) == "notifications." then
            self:_armNotableScan()
        end
    end)
end

-- === NOTABLE LOOT LIST ====================================================
--
-- Owner, 2026-10-18: "can we add Strange Goop to notable loot? so if we get one
-- in bags, we send discord notif ... the notable loot should have its own list".
-- The list is AA.Selling's "notable" list (the shared item-id list plumbing and
-- the settings list editor; retail default { 187662 }, Classic empty). It is
-- ADDITIVE to the epic+ chat alert above: a listed item notifies whatever its
-- quality.
--
-- DETECTION IS A COUNT DIFF, not a loot message: per listed id, GetItemCount
-- (bags only) against the count last seen. So a stack moved between bags, or
-- split, changes nothing and sends nothing; a catch raises the total and sends
-- one message with the gain. The scan runs off the bag events through a 0.5s
-- one-shot timer, never on a polling ticker, and BAG_UPDATE_DELAYED already
-- arrives once per batch -- so one catch is one scan is one message.
--
-- No baseline is invented: the first count read for an id (login, a newly
-- listed id, the toggle just switched on) is recorded, not reported -- what
-- was already in the bags is not news. A count that did not read is not zero
-- (a nil is a question): that id keeps its old baseline and is asked again
-- next scan. While the master switch or the Notable Loot toggle is off the
-- baselines are DROPPED, so switching it back on does not report everything
-- gained in the meantime.
--
-- A gain while the bank, mailbox, trade window or a merchant is open is the
-- user moving their own items about (a withdrawal, collected mail, a buyback),
-- not loot: the baseline follows it silently.
local NOTABLE_SCAN_DELAY = 0.5

function Notifications:_notableSet()
    local S = AA.Selling
    if not (S and S.List) then return {} end
    local ok, arr = pcall(S.List, S, "notable")
    if not ok or type(arr) ~= "table" then return {} end
    local set = {}
    for i = 1, #arr do
        local id = tonumber(arr[i])
        if id then set[id] = true end
    end
    return set
end

function Notifications:_armNotableScan()
    if self._notableArmed then return end
    local T = C_Timer
    if not (T and T.After) then self:_scanNotable(); return end
    self._notableArmed = true
    T.After(NOTABLE_SCAN_DELAY, function()
        self._notableArmed = false
        local ok, err = pcall(self._scanNotable, self)
        if not ok then AA.Log:Error("Notifications", "Notable scan failed: %s", tostring(err)) end
    end)
end

local function bagCount(id)
    local n
    pcall(function()
        local get = GetItemCount or (C_Item and C_Item.GetItemCount)
        if get then n = AA.UnwrapNum(get(id)) end
    end)
    if type(n) == "number" then return n end
    return nil
end

local function itemName(id)
    local name
    pcall(function()
        local get = GetItemInfo or (C_Item and C_Item.GetItemInfo)
        if get then name = AA.Unwrap(get(id)) end
    end)
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

local MOVING_FRAMES = { "BankFrame", "MailFrame", "TradeFrame", "MerchantFrame" }
local function movingOwnItems()
    for i = 1, #MOVING_FRAMES do
        local ok, shown = pcall(function()
            local f = AA.Host[MOVING_FRAMES[i]]
            return f and f:IsShown()
        end)
        -- 1/nil on the older clients, true/false on retail.
        if ok then
            local v = AA.Unwrap(shown)
            if v ~= nil and v ~= false then return true end
        end
    end
    return false
end

local function notableZone()
    local zone, sub
    pcall(function() zone = AA.Unwrap(GetZoneText()) end)
    pcall(function() sub = AA.Unwrap(GetSubZoneText()) end)
    if type(zone) ~= "string" or zone == "" then zone = nil end
    if type(sub) ~= "string" or sub == "" or sub == zone then sub = nil end
    if zone and sub then return zone .. " / " .. sub end
    return zone or sub or "?"
end

local function characterText()
    local name, realm
    pcall(function() name = AA.Unwrap(UnitName("player")) end)
    pcall(function() realm = AA.Unwrap(GetRealmName()) end)
    if type(name) ~= "string" or name == "" then return "Unknown" end
    if type(realm) == "string" and realm ~= "" then return name .. "-" .. realm end
    return name
end

function Notifications:_scanNotable()
    if not (cfg("enabled") and AA.Config:Get("notifications.on_notable_loot") == true) then
        self._notableSeen = nil
        return
    end
    local seen = self._notableSeen or {}
    self._notableSeen = seen
    local set = self:_notableSet()
    for id in pairs(seen) do
        if not set[id] then seen[id] = nil end
    end
    local quiet = movingOwnItems()
    for id in pairs(set) do
        local n = bagCount(id)
        if n then
            local before = seen[id]
            seen[id] = n
            if before and n > before and not quiet then
                local name = itemName(id)
                -- Its own debounce is the scan above, so the 10s webhook floor
                -- would only drop a real catch that landed near another alert.
                self:Send("notable_loot", {
                    item = name and string.format("%s (%d)", name, id) or ("item " .. id),
                    gained = n - before,
                    total = n,
                    character = characterText(),
                    zone = notableZone(),
                }, { bypassRate = true })
            end
        end
    end
end

function Notifications:_resetSession()
    self._session = {
        startTime = GetTime(),
        questsCompleted = 0,
        goldEarned = 0,
        itemsLooted = 0,
        deaths = 0,
        pvpDeaths = 0,
        whispers = {},
        currentTask = "",
    }
end

function Notifications:_startReportTimer()
    if self._reportTimer then return end
    local interval = (cfg("report_interval") or 60) * 60 -- convert min to sec
    self._reportTimer = C_Timer.NewTicker(interval, function()
        if not AA.running then return end
        local elapsed = GetTime() - self._session.startTime
        local mins = math.floor(elapsed / 60)
        local hrs = math.floor(mins / 60)
        mins = mins % 60
        local runTime = hrs > 0 and string.format("%dh %02dm", hrs, mins) or string.format("%dm", mins)
        local gold = self._session.goldEarned
        local goldStr = gold >= 10000 and string.format("%dg", math.floor(gold / 10000)) or "0g"
        self:Send("periodic_report", {
            questsCompleted = self._session.questsCompleted,
            goldStr = goldStr,
            deaths = self._session.deaths,
            runTime = runTime,
            currentTask = self._session.currentTask,
        })
    end)
end

function Notifications:_stopReportTimer()
    if self._reportTimer then
        self._reportTimer:Cancel()
        self._reportTimer = nil
    end
end

local _pollAccum = 0
local _targetPollAccum = 0
local _lastStopTime = 0
local _disconnectFired = false
local _authCheckAccum = 0

function Notifications:update(elapsed)
    _pollAccum = _pollAccum + elapsed

    -- Poll AA.running every 1s for edge-change
    if _pollAccum >= 1 then
        _pollAccum = 0
        local running = AA.running
        local prevState = self._lastRunningState
        if prevState ~= nil and running ~= prevState then
            if running then
                self:_resetSession()
                self:_startReportTimer()
                _disconnectFired = false
            else
                _lastStopTime = GetTime()
                self:_stopReportTimer()
            end
            self:Send("bot_start_stop", { running = running })
        end
        self._lastRunningState = running

        -- Disconnect detection: was running, now stopped, and not a user-initiated stop
        if not _disconnectFired and prevState == true and not running then
            -- Check if this was NOT a user-initiated stop (no bot_start_stop within 2s)
            if not IsLoggedIn() or (GetTime() - _lastStopTime) > 2 then
                self:Send("disconnect", { state = "Logged out" })
                _disconnectFired = true
            end
        end
    end

    -- Player targeting poll every 5s
    if AA.running then
        _targetPollAccum = _targetPollAccum + elapsed
        if _targetPollAccum >= 5 then
            _targetPollAccum = 0
            self:_pollPlayerTargeting()
        end
    end

    -- License-expiry poll every 5 minutes -- independent of AA.running, since
    -- the license can lapse whether or not the bot is currently active.
    _authCheckAccum = _authCheckAccum + elapsed
    if _authCheckAccum >= 300 then
        _authCheckAccum = 0
        self:_checkAuthExpiring()
    end
end

-- Edge-triggered "license expiring soon" check. Reads ONLY the expiry-time
-- metadata cached on AA.Auth (an ISO date string persisted from the bot-login
-- response) -- never credentials. Fires once when the remaining time crosses
-- below the configured threshold, and re-arms if it goes back above (e.g. the
-- session resumes with a freshly-renewed license).
function Notifications:_checkAuthExpiring()
    local getter = AA.Auth and AA.Auth.GetLicenseExpiresAt
    if not getter then return end
    local ok, iso = pcall(getter, AA.Auth)
    if not ok or not iso or iso == "" then return end

    local epoch = _parseIsoToEpoch(iso)
    if not epoch then return end

    local hoursLeft = (epoch - time()) / 3600
    local threshold = cfg("auth_expiring_hours") or 72

    if hoursLeft <= threshold then
        if not self._authExpiringFired then
            self._authExpiringFired = true
            local timeLeft
            if hoursLeft <= 0 then
                timeLeft = "Expired"
            elseif hoursLeft < 24 then
                timeLeft = string.format("%dh", math.max(1, math.floor(hoursLeft)))
            else
                timeLeft = string.format("%dd", math.floor(hoursLeft / 24))
            end
            self:Send("auth_expiring", { timeLeft = timeLeft })
        end
    else
        self._authExpiringFired = false
    end
end

-- === THIS WAS DEAD FOR ITS ENTIRE LIFE ====================================
--
-- It guarded on `AA.ObjectManager.GetPlayersInRange` and called
-- `AA.ObjectManager:GetPlayer()`. NEITHER METHOD HAS EVER EXISTED. The object
-- manager exposes list accessors generated from BUCKETS -- `OM:Players()`,
-- `OM:List("players")` -- so the guard returned on the very first line of
-- every poll, every 5 seconds, silently. A customer could switch
-- `on_player_targeting` on and nothing would happen: no error, no log, no
-- notification. Caught in review 2026-09-05.
--
-- The entry shape was wrong too: bucket entries are the engine's own objects
-- (`.distance`, `.pointer`), not `{ object = ..., distance = ... }`.
--
-- Targeting is now asked through `Threat:TargetsPlayer`, which is the same
-- hardened check threat.lua already runs on every enemy -- object model first,
-- native UnitTarget + GUID normalisation as the fallback, never throws.
function Notifications:_pollPlayerTargeting()
    local OM = AA.ObjectManager
    if not (OM and OM.Players) then return end
    local now = GetTime()
    local range = cfg("player_targeting_range") or 40
    local players = OM:Players()
    local seen = {}

    for i = 1, #(players or {}) do
        local obj = players[i]
        local key = obj and tostring(obj.guid or obj.pointer or obj)

        -- Distance comes off the object, as everywhere else in the OM -- and
        -- the RANGE TEST HAPPENS INSIDE THE PCALL WITH THE READ. Under this
        -- build a unit read can be SECRET, and it is the comparison that
        -- throws, not the read.
        local inRange = false
        pcall(function()
            local d = tonumber(obj.distance)
            inRange = (d ~= nil and d <= range)
        end)

        if key and inRange then
            seen[key] = true
            local isTargeting = false
            pcall(function()
                if AA.Threat and AA.Threat.TargetsPlayer then
                    isTargeting = AA.Threat:TargetsPlayer(obj) and true or false
                end
            end)

            if isTargeting then
                if not self._targetingTracked[key] then
                    self._targetingTracked[key] = now
                elseif (now - self._targetingTracked[key]) > 10 then
                    local duration = math.floor(now - self._targetingTracked[key])
                    local nm = "A player"
                    pcall(function() nm = tostring(obj.name or nm) end)
                    self:Send("player_targeting", { name = nm, duration = duration })
                    self._targetingTracked[key] = now -- reset to avoid spam
                end
            else
                self._targetingTracked[key] = nil
            end
        end
    end

    -- Clean up players no longer nearby
    for key in pairs(self._targetingTracked) do
        if not seen[key] then
            self._targetingTracked[key] = nil
        end
    end
end

-- Initialize listeners
Notifications:_registerListeners()

-- Register as system
AA.Notifications = Notifications

-- Convenience global for script/plugin authors (parallels AA.StatsAdd):
--   AA.NotifAdd("Rare spawn!", "Time-Lost Proto-Drake is up", "success")
-- Best-effort auto-scope: if called while a plugin is loading, the title is
-- prefixed with that script's name (same source as AA.Stats:AddStat:
-- ScriptManager._loadingScript, falling back to the active script).
function AA.NotifAdd(title, message, level)
    if not AA.Notifications then return end
    local source
    pcall(function()
        local sm = AA.ScriptManager
        local s = sm and (sm._loadingScript or sm._active)
        if type(s) == "table" then source = s.name end
    end)
    AA.Notifications:AddCustom(title, message, level, source)
end
-- V2 has no central loop over AA.systems (see the note above the flight ticker
-- in aa/core/bootstrap.lua), so the insert is kept only so the module is
-- enumerable. Everything here is event-driven -- _registerListeners above hooks
-- the events it cares about -- plus one timer for the periodic report, so there
-- is nothing that needs a per-frame tick.
if AA.systems then table.insert(AA.systems, Notifications) end

return Notifications
