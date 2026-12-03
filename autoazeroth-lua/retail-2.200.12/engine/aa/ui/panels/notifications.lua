-- aa/ui/panels/notifications.lua
-- The "Notifs" tab -- Discord webhook alert settings.
--
-- Ported from V1 (engine/gui/panels/notifications.lua) on the owner's
-- instruction to reuse V1's original layout rather than design a new one:
-- enable toggle, webhook URL with a Test button, bot name, report interval, then
-- the per-event checkboxes in two labelled columns ("Progress & Completion" /
-- "Danger & Alerts").
--
-- Every Theme method V1 used exists in V2 with the same name -- CreateScrollFrame,
-- CreateCheckbox, CreateDivider, CreateInput, CreateButton, SetFont -- so the
-- layout code needed no translation. Only two things changed:
--
--   * Registered as "Notifs" rather than V1's "Alerts", per the owner's naming.
--   * Every AA.Config:Get carries an explicit DEFAULT. V1 relied on
--     RegisterDefaults having seeded them; V2 has no such call, so a bare Get
--     returns nil -- which for a checkbox reads as unchecked and for the report
--     interval renders an empty box. Same fix four other ported modules needed.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

-- === WHICH GAME ARE WE ON? ==============================================
--
-- The one question the pages below ask before drawing a retail-only control.
--
-- SAME MECHANISM AS THE PLUGIN LIST, not a new one: aa/systems/script_manager
-- .lua's flavourAllows (the @flavours tag that hid Bloodlust Caller, Gear
-- Advisor and the two Mythic+ plugins on Classic) and aa/ui/panels/rotations
-- .lua's matchesFlavour both read AA.Flavour:Get() and compare it against a
-- declared set. This is the same read with the same answer shape.
--
-- UNKNOWN COUNTS AS RETAIL, deliberately, and for the reason both of those
-- files give: on a build we cannot classify, the full page is the only layout
-- that has ever worked, and guessing "classic" there would leave an
-- unrecognised client with half a settings page and no way to get the rest of
-- it back.
--
-- AA.Flavour rather than AA.IsClassicFlavour(): that helper lives on the HOST
-- table and is defined part-way down aa/systems/fishing.lua, so it is absent
-- until that file has loaded -- the exact trap
-- aa/ported/dep/dependencies.lua:1728 records. AA.Flavour is in LOADER_SET and
-- is up long before any panel is built.
--
-- THE FLAVOUR TABLE IS NOT COPIED HERE ANY MORE (review, 2026-09-26). This file
-- carried a verbatim copy of aa/ui/panels/settings.lua's CLASSIC_FLAVOURS, and
-- the two had already diverged in meaning by the time the flying gates needed a
-- narrower predicate. aa/core/flavour.lua owns the memberships; every panel is a
-- thin reader of it.
--
-- `== true`: flavour.lua answers NIL for a client it cannot classify, so unknown
-- lands on the retail layout -- the full page is the only one that has ever
-- worked, and guessing "Classic" would leave an unrecognised client with rows
-- missing and no way to get them back. pcall because a panel must never fail to
-- build over a predicate.
local function isClassicFlavour()
    local ok, v = pcall(function()
        local F = AA.Flavour
        return F and F.IsClassic and F:IsClassic()
    end)
    return ok and v == true
end

-- === EVENTS NOTHING EMITS YET ============================================
--
-- REVIEW FINDING, 2026-09-26. Every key below has a DEFAULTS entry and a Discord
-- FORMATTER in aa/systems/notifications.lua, and a live checkbox here -- and no
-- emitter anywhere. Verified by grepping the whole repo (aa/, aa/ported/,
-- tools/, the flavour data folders) for each key: outside those two notification
-- files there are ZERO hits, and the system's own `self:Send("...")` calls cover
-- only pvp_death, pve_death, stuck, whisper, plugin_error, notable_loot,
-- periodic_report, bot_start_stop, disconnect, auth_expiring and
-- player_targeting. gold_threshold has no evaluator at all -- GetMoney appears in
-- that file only inside a comment.
--
-- death_recovery is the sharpest of them: aa/systems/notifications.lua:12-14
-- states in writing that recovery.lua sends it "at three points". It does not.
--
-- DISABLED, NOT MERELY LABELLED -- the same decision, for the same reason, as
-- aa/scripts/questing.lua's unbuilt Exploration controls. A live checkbox on an
-- unbuilt feature does not just mislead today: the value it saves goes live
-- RETROACTIVELY on the first run after the emitter lands, months later, without
-- anyone choosing it then. A disabled control writes nothing.
--
-- The fix for any row here is one of two edits, and both are cheap: write the
-- emitter (a GetMoney edge check and a bag-space check inside
-- Notifications:update, beside the disconnect check, would cover the two Economy
-- rows), or delete the row and its DEFAULTS/FORMATTER pair. Until then this is
-- what the page can honestly say.
local NO_EMITTER = {
    -- The two WQ rows are ALREADY hidden on Classic (owner, 2026-09-23 -- there
    -- are no world quests in 1.60). They are listed here as well because on
    -- RETAIL, where world quests do exist, nothing emits them either.
    wq_complete     = true,
    wq_queue_done   = true,
    script_complete = true,
    inventory_full  = true,
    gold_threshold  = true,
    threat_detected = true,
    watchdog        = true,
    death_recovery  = true,
}

local NotificationsPanel = {
    frame = nil,
}

function NotificationsPanel:Create(parent)
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints()

    -- Scrollable wrapper (shared helper -- gives this panel the same visible
    -- track+thumb scrollbar as the rest of the app instead of wheel-only).
    local scroller, scrollChild, setScrollHeight = Theme:CreateScrollFrame(f)

    local sf = scrollChild
    local yOff = -8

    -- Header
    local header = sf:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(header, 12, "gold")
    header:SetPoint("TOPLEFT", sf, "TOPLEFT", 12, yOff)
    header:SetText("Notifications")
    yOff = yOff - 18

    local div1 = Theme:CreateDivider(sf)
    div1:SetPoint("TOPLEFT", sf, "TOPLEFT", 12, yOff)
    div1:SetPoint("TOPRIGHT", sf, "TOPRIGHT", -12, yOff)
    yOff = yOff - 12

    -- Enabled toggle (moved above the Webhook/Bot Name fields -- the master
    -- switch reads more naturally before the settings it gates)
    local enabledCheck = Theme:CreateCheckbox(sf, "Enabled")
    enabledCheck:SetPoint("TOPLEFT", sf, "TOPLEFT", 16, yOff)
    enabledCheck:SetChecked(AA.Config:Get("notifications.enabled", false))
    enabledCheck:OnChanged(function(checked)
        AA.Config:Set("notifications.enabled", checked)
    end)
    yOff = yOff - 26

    -- Divider
    local divEnabled = Theme:CreateDivider(sf)
    divEnabled:SetPoint("TOPLEFT", sf, "TOPLEFT", 12, yOff)
    divEnabled:SetPoint("TOPRIGHT", sf, "TOPRIGHT", -12, yOff)
    yOff = yOff - 12

    -- Discord Webhook label
    local whLabel = sf:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(whLabel, 11, "text_secondary")
    whLabel:SetPoint("TOPLEFT", sf, "TOPLEFT", 16, yOff)
    whLabel:SetText("Discord Webhook")
    yOff = yOff - 18

    -- Webhook URL input
    local whInput = Theme:CreateInput(sf, 280, 26)
    whInput:SetPoint("TOPLEFT", sf, "TOPLEFT", 16, yOff)
    whInput:SetMaxLetters(200)
    whInput:SetText(AA.Config:Get("notifications.discord_webhook_url", "") or "")
    whInput:SetScript("OnEnterPressed", function(self)
        AA.Config:Set("notifications.discord_webhook_url", self:GetText())
        self:ClearFocus()
    end)
    whInput:SetScript("OnEditFocusLost", function(self)
        AA.Config:Set("notifications.discord_webhook_url", self:GetText())
    end)

    -- Test button (right of input)
    local testBtn = Theme:CreateButton(sf, "Test", 50, 26)
    testBtn:SetPoint("LEFT", whInput, "RIGHT", 6, 0)
    testBtn:SetScript("OnClick", function()
        if AA.Notifications then
            local ok = AA.Notifications:TestWebhook()
            if ok then
                testBtn:SetColor("green")
            else
                testBtn:SetColor("red")
            end
            C_Timer.After(1.5, function()
                testBtn:SetColor(nil)  -- back to the default ghost look
            end)
        end
    end)
    yOff = yOff - 34

    -- Bot Name
    local bnLabel = sf:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(bnLabel, 11, "text_secondary")
    bnLabel:SetPoint("TOPLEFT", sf, "TOPLEFT", 16, yOff)
    bnLabel:SetText("Bot Name")

    local bnInput = Theme:CreateInput(sf, 160, 26)
    bnInput:SetPoint("LEFT", bnLabel, "RIGHT", 8, 0)
    bnInput:SetText(AA.Config:Get("notifications.bot_name", "") or "")
    bnInput:SetScript("OnEnterPressed", function(self)
        AA.Config:Set("notifications.bot_name", self:GetText())
        self:ClearFocus()
    end)
    bnInput:SetScript("OnEditFocusLost", function(self)
        AA.Config:Set("notifications.bot_name", self:GetText())
    end)
    yOff = yOff - 32

    -- Divider
    local div2 = Theme:CreateDivider(sf)
    div2:SetPoint("TOPLEFT", sf, "TOPLEFT", 12, yOff)
    div2:SetPoint("TOPRIGHT", sf, "TOPRIGHT", -12, yOff)
    yOff = yOff - 12

    -- Report Interval (free text)
    local riLabel = sf:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(riLabel, 11, "text_secondary")
    riLabel:SetPoint("TOPLEFT", sf, "TOPLEFT", 16, yOff)
    riLabel:SetText("Report Interval (min)")

    local riInput = Theme:CreateInput(sf, 50, 22)
    riInput:SetPoint("LEFT", riLabel, "RIGHT", 8, 0)
    riInput:SetNumeric(true)
    riInput:SetMaxLetters(4)
    riInput:SetText(tostring(AA.Config:Get("notifications.report_interval", 60) or 60))
    riInput:SetScript("OnEnterPressed", function(self)
        local val = tonumber(self:GetText())
        if val and val >= 1 then
            AA.Config:Set("notifications.report_interval", val)
        else
            self:SetText(tostring(AA.Config:Get("notifications.report_interval", 60) or 60))
        end
        self:ClearFocus()
    end)
    riInput:SetScript("OnEditFocusLost", function(self)
        local val = tonumber(self:GetText())
        if val and val >= 1 then
            AA.Config:Set("notifications.report_interval", val)
        else
            self:SetText(tostring(AA.Config:Get("notifications.report_interval", 60) or 60))
        end
    end)
    yOff = yOff - 30

    -- Events section divider
    local div3 = Theme:CreateDivider(sf)
    div3:SetPoint("TOPLEFT", sf, "TOPLEFT", 12, yOff)
    div3:SetPoint("TOPRIGHT", sf, "TOPRIGHT", -12, yOff)
    yOff = yOff - 8

    local evHeader = sf:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(evHeader, 12, "text_primary")
    evHeader:SetPoint("TOPLEFT", sf, "TOPLEFT", 12, yOff)
    evHeader:SetText("Events")
    yOff = yOff - 18

    -- One line, because the alternative is a user concluding their webhook is
    -- broken. Same purpose as the "NOT BUILT YET" paragraph on the questing
    -- Exploration tab.
    local evNote = sf:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(evNote, 10, "text_dim")
    evNote:SetPoint("TOPLEFT", sf, "TOPLEFT", 16, yOff)
    evNote:SetPoint("TOPRIGHT", sf, "TOPRIGHT", -12, yOff)
    evNote:SetJustifyH("LEFT")
    evNote:SetWordWrap(true)
    evNote:SetText("Rows marked |cffffd100(not built yet)|r are DISABLED and save "
        .. "nothing: the Discord message exists but nothing in the bot raises the "
        .. "event yet. Everything else here is live.")
    yOff = yOff - 30

    -- Helper to create a checkbox bound to a config key.
    --
    -- A key in NO_EMITTER gets a control that is INERT: unticked, disabled, no
    -- OnChanged at all, so it cannot write. See that table's header for why a
    -- saved value on an unbuilt event is worse than no control. The "(not built
    -- yet)" suffix is on the label because a greyed checkbox alone reads as "your
    -- master switch is off", which is a different and wrong explanation.
    local function eventCheck(label, key, xOff, yPos)
        local dead = NO_EMITTER[key] == true
        local cb = Theme:CreateCheckbox(sf, dead and (label .. " (not built yet)") or label)
        cb:SetPoint("TOPLEFT", sf, "TOPLEFT", xOff, yPos)
        if dead then
            cb:SetChecked(false)
            cb:Disable()
            -- pcall, matching aa/ui/mono_kit.lua:77 and aa/ui/script_widgets.lua:130,
            -- which wrap the identical call. The presence check above covers
            -- ABSENCE, not FAILURE -- and this file's own isClassicFlavour() header
            -- argues that a panel must never fail to build over a predicate. An
            -- AttachTooltip that threw took the whole Notifications page's Create
            -- with it until the final review on 2026-09-26.
            if AA.Widgets and AA.Widgets.AttachTooltip then
                pcall(AA.Widgets.AttachTooltip, cb, "NOT BUILT YET -- this control is "
                    .. "disabled and saves nothing.\n\nThe Discord message for "
                    .. "this event is written and ready, but nothing in the bot "
                    .. "ever raises the event, on any flavour -- so ticking it "
                    .. "would have been silent forever.\n\nIt shows unticked "
                    .. "whatever was saved here before, because unticked is what "
                    .. "actually happens. It stays disabled until the emitter "
                    .. "exists, so a value set today cannot come to life on its "
                    .. "own months from now.")
            end
            return cb
        end
        -- quest_failed defaults ON (aa/systems/notifications.lua DEFAULTS);
        -- the box shows what Send will actually do.
        local v = AA.Config:Get("notifications.on_" .. key)
        if v == nil and key == "quest_failed" then v = true end
        cb:SetChecked(v)
        if key == "quest_failed" and AA.Widgets and AA.Widgets.AttachTooltip then
            pcall(AA.Widgets.AttachTooltip, cb, "HARD QUEST STUCK -- the bot is holding still and "
                .. "needs you.\n\nA timed quest that fails is dropped and taken again by itself "
                .. "(no message). This fires when it fails a SECOND time, when that retry cannot "
                .. "go on (the giver no longer offers it), or when an untimed quest fails (an "
                .. "escort). The bot stands out of the aggro rings, defending, until you press "
                .. "Start or the quest leaves the log.\n\nOn by default; needs the master switch "
                .. "and a webhook.")
        end
        cb:OnChanged(function(checked)
            AA.Config:Set("notifications.on_" .. key, checked)
        end)
        return cb
    end

    local LEFT_COL = 16
    local RIGHT_COL = 200

    -- Left column: Progress & Completion
    local catLabel1 = sf:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(catLabel1, 10, "text_secondary")
    catLabel1:SetPoint("TOPLEFT", sf, "TOPLEFT", LEFT_COL, yOff)
    catLabel1:SetText("Progress & Completion")

    -- Right column: Danger & Alerts
    local catLabel2 = sf:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(catLabel2, 10, "text_secondary")
    catLabel2:SetPoint("TOPLEFT", sf, "TOPLEFT", RIGHT_COL, yOff)
    catLabel2:SetText("Danger & Alerts")
    yOff = yOff - 20

    -- THE TWO COLUMNS ARE LISTS, not hand-placed pairs. Same rows, same order,
    -- same offsets and the same total height as the pairs they replace -- but a
    -- row that is not drawn now RE-FLOWS its column instead of leaving a hole in
    -- the middle of it, which is what the World Quest gate needs.
    --
    -- HIDDEN ON CLASSIC (owner, 2026-09-23: "notifs... we can remove wq complete,
    -- wq queue done"). There are no world quests in 1.60.
    --
    -- THE FIRING SIDE IS DELIBERATELY UNTOUCHED, because there is nothing to
    -- touch: grepping aa/ for "wq_complete" and "wq_queue_done" finds only the
    -- defaults in aa/systems/notifications.lua:54-55, the two Discord formatters
    -- there (:144 and :151), and these two rows. Nothing in the bot emits either
    -- event on ANY flavour today, so this hides a settings row and no behaviour.
    local LEFT_ROWS = {}
    if not isClassicFlavour() then
        LEFT_ROWS[#LEFT_ROWS + 1] = { "WQ Complete",   "wq_complete" }
        LEFT_ROWS[#LEFT_ROWS + 1] = { "WQ Queue Done", "wq_queue_done" }
    end
    LEFT_ROWS[#LEFT_ROWS + 1] = { "Script Complete", "script_complete" }
    LEFT_ROWS[#LEFT_ROWS + 1] = { "Periodic Report", "periodic_report" }

    local RIGHT_ROWS = {
        { "PvP Death",        "pvp_death" },
        { "PvE Death",        "pve_death" },
        { "Stuck",            "stuck" },
        { "Disconnect",       "disconnect" },
        { "Whisper",          "whisper" },
        { "Player Targeting", "player_targeting" },
        { "Hard Quest Stuck", "quest_failed" },
    }

    local evRows = #LEFT_ROWS
    if #RIGHT_ROWS > evRows then evRows = #RIGHT_ROWS end
    for i = 1, evRows do
        local lrow, rrow = LEFT_ROWS[i], RIGHT_ROWS[i]
        if lrow then eventCheck(lrow[1], lrow[2], LEFT_COL, yOff) end
        if rrow then eventCheck(rrow[1], rrow[2], RIGHT_COL, yOff) end
        yOff = yOff - 20
    end
    -- The hand-placed grid closed on -24 rather than -20, so the extra 4 goes back
    -- here and the divider below sits exactly where it always did.
    yOff = yOff - 4

    -- Divider before the Safety / Awareness group
    local divSafety = Theme:CreateDivider(sf)
    divSafety:SetPoint("TOPLEFT", sf, "TOPLEFT", 12, yOff)
    divSafety:SetPoint("TOPRIGHT", sf, "TOPRIGHT", -12, yOff)
    yOff = yOff - 12

    -- Safety / Awareness: unattended-run alerts (bot-detected hazards) --
    -- distinct from the Danger & Alerts combat/death events above.
    local catLabelSafety = sf:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(catLabelSafety, 10, "text_secondary")
    catLabelSafety:SetPoint("TOPLEFT", sf, "TOPLEFT", LEFT_COL, yOff)
    catLabelSafety:SetText("Safety / Awareness")
    yOff = yOff - 20

    eventCheck("Threat Detected", "threat_detected", LEFT_COL,  yOff)
    eventCheck("Watchdog Alert",  "watchdog",        RIGHT_COL, yOff)
    yOff = yOff - 20
    eventCheck("Death Recovery",  "death_recovery",  LEFT_COL,  yOff)
    yOff = yOff - 24

    -- Divider before Economy / System
    local divEcon = Theme:CreateDivider(sf)
    divEcon:SetPoint("TOPLEFT", sf, "TOPLEFT", 12, yOff)
    divEcon:SetPoint("TOPRIGHT", sf, "TOPRIGHT", -12, yOff)
    yOff = yOff - 12

    -- Left column: Economy
    local catLabel3 = sf:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(catLabel3, 10, "text_secondary")
    catLabel3:SetPoint("TOPLEFT", sf, "TOPLEFT", LEFT_COL, yOff)
    catLabel3:SetText("Economy")

    -- Right column: System
    local catLabel4 = sf:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(catLabel4, 10, "text_secondary")
    catLabel4:SetPoint("TOPLEFT", sf, "TOPLEFT", RIGHT_COL, yOff)
    catLabel4:SetText("System")
    yOff = yOff - 20

    eventCheck("Notable Loot",   "notable_loot",   LEFT_COL, yOff)
    eventCheck("Bot Start/Stop", "bot_start_stop", RIGHT_COL, yOff)
    yOff = yOff - 20
    eventCheck("Inventory Full", "inventory_full", LEFT_COL, yOff)
    eventCheck("Plugin Error",   "plugin_error",   RIGHT_COL, yOff)
    yOff = yOff - 20
    eventCheck("Gold Threshold", "gold_threshold", LEFT_COL, yOff)
    eventCheck("Auth Expiring",  "auth_expiring",  RIGHT_COL, yOff)
    yOff = yOff - 24

    -- NOTABLE LOOT ITEMS (owner, 2026-10-18: "the notable loot should have its
    -- own list... so we need to make that an option for users"). Any item on
    -- it sends a Notable Loot message when it enters the bags, whatever its
    -- quality -- on top of the epic+ alert, and only while "Notable Loot" above
    -- and the master switch are on. The same list editor as Never Sell, Destroy
    -- and Mail Items (Settings > Inventory); AA.Notifications:_scanNotable does
    -- the detecting. Retail starts with Strange Goop (187662); Classic empty.
    local listBlock = AA.SettingsItemListBlock
    if listBlock then
        local syncs = {}
        local okL, newY = pcall(listBlock, { _aaSync = syncs }, sf, yOff, "notable",
            "Notable Loot Items")
        if okL and type(newY) == "number" then
            yOff = newY
            local nlNote = sf:CreateFontString(nil, "OVERLAY")
            Theme:SetFont(nlNote, 10, "text_dim")
            nlNote:SetPoint("TOPLEFT", sf, "TOPLEFT", 16, yOff)
            nlNote:SetPoint("TOPRIGHT", sf, "TOPRIGHT", -12, yOff)
            nlNote:SetJustifyH("LEFT")
            nlNote:SetWordWrap(true)
            nlNote:SetText("Sends a Notable Loot message each time an item on this "
                .. "list enters your bags (needs Notable Loot ticked above). Type an "
                .. "item id, or shift-click / drop an item into the box.")
            yOff = yOff - 30
            -- Names arrive from the server asynchronously; re-read on show so a
            -- row does not say "(loading...)" for good.
            f:HookScript("OnShow", function()
                for i = 1, #syncs do pcall(syncs[i]) end
            end)
        end
    end

    -- Scripts & Plugins: custom notifications fired via AA.NotifAdd(title, msg, level)
    local catLabel5 = sf:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(catLabel5, 10, "text_secondary")
    catLabel5:SetPoint("TOPLEFT", sf, "TOPLEFT", LEFT_COL, yOff)
    catLabel5:SetText("Scripts & Plugins")
    yOff = yOff - 20
    eventCheck("Custom (AA.NotifAdd)", "custom", LEFT_COL, yOff)

    -- Fit scroll child height to content
    setScrollHeight(math.abs(yOff) + 16)

    self.frame = f
end

AA.NotificationsPanel = NotificationsPanel
if AA.MainWindow then AA.MainWindow:RegisterPanel("Notifs", NotificationsPanel) end
return NotificationsPanel
