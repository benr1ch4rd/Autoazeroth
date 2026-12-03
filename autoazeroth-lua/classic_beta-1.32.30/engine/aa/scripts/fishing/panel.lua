-- aa/ui/panels/fishing.lua
-- The "Fishing" tab -- status, settings and swarm/pool configuration.
--
-- Ported from V1 (engine/gui/panels/fishing.lua) to match the fishing system
-- ported alongside it. Layout is V1's unchanged: status + stats readout,
-- Settings (recast delay range, max casts, toggles), then Swarm Fishing with the
-- Swarm Names expansion > zone > swarm filter (2026-09-13; was CSV inputs).
--
-- TWO THINGS CHANGED FOR V2 (self.frame was already set at line ~231 -- V2's
-- MainWindow needs it, and V1 assigns it):
--
--   * Registered by the SCRIPT, not by this file -- see the note at the bottom.
--   * Every AA.Config:Get carries an explicit default -- V2 has no
--     RegisterDefaults, so a bare Get returns nil and the inputs render empty.
--
-- A THIRD THING CHANGED 2026-08-21: this file is now AA.UI ONLY. It used to
-- open with `local Theme = AA.Theme; local c = Theme.c` and build the whole
-- page out of Theme constructors, which docs/script-authoring.md section 11
-- forbids for a SCRIPT panel ("AA.Theme and AA.Widgets are engine internals").
-- The port is one-for-one -- AA.UI's constructors delegate to the very same
-- Theme calls -- so the page looks the same; what changed is that this file no
-- longer depends on an internal whose shape is free to move. Two behaviours
-- come along for free from UI.Input: text inputs commit on focus loss
-- as well as Enter, and Escape restores the last committed text instead of
-- leaving an edit on screen that was never saved.
local Host, AA = ...

local UI = AA.UI

-- 2026-09-13 (owner): the comma-separated "Swarm name patterns" / "Swarm object
-- ids" boxes are GONE, replaced by the Swarm Names tree filter below, which reads
-- the Fishing Pools list data. The tree builder is a pure sibling file so it can
-- be tested offline (tools/test_fishing_swarm_tree.lua).
pcall(function()
    Host:Require(AA.ROOT .. "aa/scripts/fishing/swarm_tree.lua", AA)
end)

-- GatherMate2 records pool positions per uiMap; its map ids are the zone
-- coverage Wowhead lacks (124 of 252 pools have a zone only in the union).
-- Named live via C_Map, pcall'd, once per build.
local function gatherMateZones()
    local out = {}
    local fish = AA.GatherCoords and AA.GatherCoords.fish
    if not (fish and type(fish.nodes) == "table") then return out end
    local mapName = {}
    for ui, list in pairs(fish.nodes) do
        local nm = mapName[ui]
        if nm == nil then
            nm = false
            pcall(function()
                local info = C_Map.GetMapInfo(ui)
                if info and type(info.name) == "string" and info.name ~= "" then nm = info.name end
            end)
            mapName[ui] = nm
        end
        if nm then
            for _, e in ipairs(list) do
                local id = e[3]
                if id then
                    local zs = out[id]
                    if not zs then zs = {}; out[id] = zs end
                    local have = false
                    for _, z in ipairs(zs) do if z == nm then have = true break end end
                    if not have then zs[#zs + 1] = nm end
                end
            end
        end
    end
    return out
end

local function poolEntries()
    local rows
    if AA.Lists and AA.Lists.Entries then
        pcall(function() rows = AA.Lists:Entries("fishing_pools") end)
    end
    if type(rows) ~= "table" then
        rows = (AA.ListDefaults and AA.ListDefaults.fishingPools) or {}
    end
    return rows
end

local FishingPanel = {
    frame = nil,
}

function FishingPanel:Create(parent)
    -- Scrollable: the Swarm Fishing section adds enough controls to overflow a
    -- shrunk window. Build everything on the scroll content frame `f`, then size
    -- it via setHeight() at the end (same pattern as status.lua/stats.lua).
    local scroll, f, setHeight = UI.ScrollFrame(parent)

    local yOff = -8

    -- Header
    local header = UI.Heading(f, { label = "Fishing" })
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    yOff = yOff - 20

    local div = UI.Divider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, yOff)
    yOff = yOff - 12

    -- Hint
    local hint = UI.Label(f, { size = 10, color = "text_secondary", label =
        "Stand at the water's edge facing the water, then press the main START button. Casts Fishing, clicks the bobber on a bite, repeats until STOP or bags full." })
    hint:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    hint:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    yOff = yOff - 34

    -- Status + stats. Fixed 300px rather than anchored to the right edge, as
    -- V1 had them -- the ticker rewrites these every frame and a wrapping line
    -- would make the block below them jump.
    local statusText = UI.Label(f, { size = 11, color = "text_dim", width = 300,
        label = "Idle" })
    statusText:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    yOff = yOff - 16

    local statsText = UI.Label(f, { size = 11, color = "text_dim", width = 300,
        label = "Casts: 0  |  Catches: 0" })
    statsText:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    yOff = yOff - 24

    -- Flavour gate, read once: classic has no rare-drop mode and no swarms.
    local classicFlavour = AA.IsClassicFlavour and AA.IsClassicFlavour()

    -- Set by the retail-only Fishing Rare Drops section; nil on classic.
    local rareStateText

    if not classicFlavour then
    -- === FISHING RARE DROPS (2026-10-18, retail only) =====================
    --
    -- AT THE TOP of the panel (owner, 2026-10-18: "scripts at the top pls"):
    -- the script picker is the first thing to set, above the plain fishing
    -- options it overrides.
    --
    -- docs/superpowers/specs/2026-10-18-fishing-rare-drops-design.md. Writes
    -- the fishing.rare.* keys aa/systems/fishing_rare.lua reads. Inside the
    -- retail-only block, so classic never builds it (non-goal).
    do
        local R = AA.FishingRare
        local Lg = AA.FishingRareLogic

        local rareDiv = UI.Divider(f)
        rareDiv:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
        rareDiv:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, yOff)
        yOff = yOff - 12

        local rareHeader = UI.Heading(f, { label = "Fishing Rare Drops" })
        rareHeader:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
        yOff = yOff - 20

        local rareHint = UI.Label(f, { size = 10, color = "text_secondary", label =
            "Picking a script turns this on. Goes to each of the script's spots, turns to face the water and fishes. When the bags fill it vendors, lets Auto Destroy run, mails the script's item (plus your Mail Items list) to the recipient, then moves to the next spot. Pool/swarm fishing is ignored while this is on." })
        rareHint:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
        rareHint:SetPoint("RIGHT", f, "RIGHT", -12, 0)
        yOff = yOff - 46

        if not (R and Lg) then
            local miss = UI.Label(f, { size = 10, color = "text_dim", label =
                "Rare-drop fishing is not loaded in this engine build." })
            miss:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
            yOff = yOff - 20
        else
            local function rget(key, default) return AA.Config:Get("fishing.rare." .. key, default) end
            local function rset(key, v) AA.Config:Set("fishing.rare." .. key, v) end

            local enable = UI.Checkbox(f, {
                label = "Enable rare-drop fishing", value = R:Enabled(),
                onChange = function(val) rset("enabled", val and true or false) end,
            })
            enable:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
            yOff = yOff - 26

            local scriptLabel = UI.Label(f, { size = 11, color = "text_secondary", label = "Script" })
            scriptLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
            yOff = yOff - 16

            local function scriptOptions(refresh)
                local opts = { { key = "", label = "None" } }
                for _, s in ipairs(R:Scripts(refresh)) do
                    local tag = (s.source == "user") and "  (yours)" or ""
                    if not s.parsed then tag = tag .. "  [unreadable]" end
                    opts[#opts + 1] = { key = s.key, label = tostring(s.name) .. tag }
                end
                return opts
            end

            local infoText, recipientBox, recipientNote, mailboxDD, vendorDD, mailAfterBox
            local function modeOptions(has, what)
                local o = { { key = "nearest", label = "Nearest " .. what } }
                if has then o[#o + 1] = { key = "script", label = "Script's " .. what } end
                return o
            end
            local function syncScript()
                local key = R:SelectedKey()
                local s = R:Script(key)
                local m = s and s.parsed and s.parsed.meta
                if infoText then
                    if m then
                        local items = (#m.items > 0) and table.concat(m.items, ", ") or "?"
                        local ids = (#m.itemIds > 0) and table.concat(m.itemIds, ", ") or "NONE -- add @itemid"
                        infoText:SetText(("Targets: %s (item %s)  |  %d position(s)  |  %s"):format(
                            items, ids, #s.parsed.positions, (m.zone ~= "" and m.zone or ("map " .. m.map))))
                    elseif s then
                        infoText:SetText("This script could not be read: " .. tostring(s.err))
                    else
                        infoText:SetText("No script selected.")
                    end
                end
                if recipientBox then recipientBox:SetText(R:Recipient(key)) end
                if mailAfterBox then mailAfterBox:SetText(tostring(R:MailAfter(key))) end
                if mailboxDD then
                    mailboxDD:SetOptions(modeOptions(m and m.mailbox, "mailbox"))
                    mailboxDD:SetValue(Lg.ResolveMode(rget("mailbox_mode", nil), m and m.mailbox ~= nil))
                end
                if vendorDD then
                    vendorDD:SetOptions(modeOptions(m and m.vendor, "vendor"))
                    vendorDD:SetValue(Lg.ResolveMode(rget("vendor_mode", nil), m and m.vendor ~= nil))
                end
            end

            local scriptDD = UI.Dropdown(f, {
                width = 250, options = scriptOptions(false), value = R:SelectedKey(),
                placeholder = "None",
                -- Picking a script switches the mode on (None switches it off):
                -- 2026-10-18 the owner picked Strange Goop, never ticked the box,
                -- and plain stand-still fishing ran in whatever direction he
                -- faced (measured live: fishing.rare.enabled nil, script set).
                onChange = function(key)
                    rset("script", key or "")
                    rset("enabled", (key or "") ~= "")
                    pcall(function() enable:SetChecked(R:Enabled()) end)
                    syncScript()
                end,
            })
            scriptDD:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
            UI.Button(f, { label = "Refresh", width = 70, height = 20, onClick = function()
                scriptDD:SetOptions(scriptOptions(true))
                scriptDD:SetValue(R:SelectedKey())
                syncScript()
            end }):SetPoint("LEFT", scriptDD, "RIGHT", 6, 0)
            yOff = yOff - 28

            infoText = UI.Label(f, { size = 10, color = "text_dim", label = "" })
            infoText:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
            infoText:SetPoint("RIGHT", f, "RIGHT", -12, 0)
            yOff = yOff - 28

            -- Recipient, PER SCRIPT: the box follows the picker.
            recipientBox = UI.Input(f, {
                label = "Recipient", width = 180, height = 20, maxLength = 64,
                value = R:Recipient(R:SelectedKey()),
                tooltip = "Name-Realm of the character the items are mailed to. Saved per script. Not this character.",
                onChange = function(v)
                    local key = R:SelectedKey()
                    if key ~= "" then R:SetRecipient(key, v) end
                end,
            })
            local rLabel = UI.Label(f, { size = 11, color = "text_secondary", label = "Recipient (Name-Realm)" })
            rLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
            recipientBox:ClearAllPoints()
            recipientBox:SetPoint("TOPLEFT", f, "TOPLEFT", 170, yOff + 3)
            yOff = yOff - 22
            recipientNote = UI.Label(f, { size = 10, color = "text_dim", width = 300, label = "" })
            recipientNote:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
            yOff = yOff - 18

            -- Mail after N (owner, 2026-10-18): per script, typed, default 1.
            mailAfterBox = UI.Input(f, {
                label = "Mail after", numeric = true, min = 1, max = 9999, maxLength = 4,
                width = 60, height = 20, value = R:MailAfter(R:SelectedKey()),
                tooltip = "Go and mail once the bags hold this many of the script's item. Saved per script.",
                onChange = function(v)
                    local key = R:SelectedKey()
                    if key ~= "" then R:SetMailAfter(key, v) end
                end,
            })
            local maLabel = UI.Label(f, { size = 11, color = "text_secondary", label = "Mail after this many caught" })
            maLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
            mailAfterBox:ClearAllPoints()
            mailAfterBox:SetPoint("TOPLEFT", f, "TOPLEFT", 220, yOff + 3)
            yOff = yOff - 26

            local rot = UI.Checkbox(f, {
                label = "Move to the next spot after each mail trip",
                value = rget("rotate_after_trip", true) == true,
                onChange = function(val) rset("rotate_after_trip", val and true or false) end,
            })
            rot:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
            yOff = yOff - 26

            local function rareSlider(label, key, lo, hi, step, default, tip)
                local s = UI.Slider(f, {
                    label = label, min = lo, max = hi, step = step, tooltip = tip,
                    value = tonumber(rget(key, default)) or default,
                    onChange = function(val) rset(key, math.floor(val + 0.5)) end,
                })
                s:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
                s:SetPoint("RIGHT", f, "RIGHT", -14, 0)
                yOff = yOff - 36
            end
            rareSlider("Move spots every N minutes (0 = off)", "rotate_minutes", 0, 120, 5, 0)
            rareSlider("Move when a player stays within (yd, 0 = off)", "player_yd", 0, 200, 5, 40,
                "Another player standing this close to the spot for 8 seconds moves us to the next spot.")

            local mbLabel = UI.Label(f, { size = 11, color = "text_secondary", label = "Mailbox" })
            mbLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
            mailboxDD = UI.Dropdown(f, {
                width = 160, options = modeOptions(true, "mailbox"),
                onChange = function(key) rset("mailbox_mode", key) end,
            })
            mailboxDD:SetPoint("TOPLEFT", f, "TOPLEFT", 80, yOff + 2)
            yOff = yOff - 26
            local vLabel = UI.Label(f, { size = 11, color = "text_secondary", label = "Vendor" })
            vLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
            vendorDD = UI.Dropdown(f, {
                width = 160, options = modeOptions(true, "vendor"),
                onChange = function(key) rset("vendor_mode", key) end,
            })
            vendorDD:SetPoint("TOPLEFT", f, "TOPLEFT", 80, yOff + 2)
            yOff = yOff - 28

            local mailHint = UI.Label(f, { size = 10, color = "text_dim", label =
                "Selling needs Auto Sell on (Settings > Inventory). Items to mail are never sold or destroyed. Mail Items adds your own list (Settings > Inventory)." })
            mailHint:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
            mailHint:SetPoint("RIGHT", f, "RIGHT", -12, 0)
            yOff = yOff - 30

            rareStateText = UI.Label(f, { size = 11, color = "text_dim", width = 300, label = "" })
            rareStateText:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
            yOff = yOff - 20

            syncScript()

            -- The recipient check, refreshed with the state line.
            rareStateText._recipientNote = recipientNote
        end
    end
    -- Close the section off from the plain fishing settings below it.
    local rareEndDiv = UI.Divider(f)
    rareEndDiv:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    rareEndDiv:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, yOff)
    yOff = yOff - 12
    end   -- not classicFlavour: end of the rare-drop section

    -- === SETTINGS ===
    -- Heading at 11/text_secondary, not the default 12/gold: this is a
    -- sub-heading under the gold "Fishing" title, and V1 drew it that way.
    local optHeader = UI.Heading(f, { label = "Settings", size = 11,
        color = "text_secondary" })
    optHeader:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    yOff = yOff - 20

    local function addToggle(label, key)
        local cb = UI.Checkbox(f, {
            label = label,
            value = AA.Config:Get("fishing." .. key) and true or false,
            onChange = function(val) AA.Config:Set("fishing." .. key, val) end,
        })
        cb:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
        yOff = yOff - 24
        return cb
    end

    -- Integer-valued slider bound to fishing.<key>. UI.Slider seeds the value
    -- BEFORE wiring onChange, so loading the saved setting cannot write itself
    -- back -- same silent-seed rule the whole widget set follows.
    local function addSlider(label, key, lo, hi, step)
        local s = UI.Slider(f, {
            label = label, min = lo, max = hi, step = step,
            value = tonumber(AA.Config:Get("fishing." .. key)) or 0,
            onChange = function(val) AA.Config:Set("fishing." .. key, math.floor(val + 0.5)) end,
        })
        s:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
        s:SetPoint("RIGHT", f, "RIGHT", -14, 0)
        yOff = yOff - 36
        return s
    end

    addToggle("Pause in combat", "stop_on_combat")
    addToggle("Stop when bags full", "stop_bags_full")

    -- Stop when free slots <= N (0 = only when completely full)
    addSlider("Stop at free slots \226\137\164", "bags_full_threshold", 0, 8, 1)

    -- Max casts: an "Unlimited casts" toggle, with the cap box on the SAME row,
    -- shown only when unlimited is off (owner, 2026-09-13). Same row, so hiding
    -- the box leaves no gap in a layout built top-down on yOff.
    -- fishing.max_casts_unlimited unset = derive from the old max_casts (0 =
    -- unlimited), matching Fishing:update's read, so a cap set on the old slider
    -- is not silently thrown away.
    do
        local savedCap = tonumber(AA.Config:Get("fishing.max_casts", 0)) or 0
        local unlimited = AA.Config:Get("fishing.max_casts_unlimited", nil)
        if unlimited == nil then unlimited = savedCap <= 0 end

        local capBox = UI.Input(f, {
            label = "Max casts", numeric = true, min = 1, max = 99999, maxLength = 5,
            width = 70, height = 20,
            value = (savedCap > 0) and savedCap or 200,
            tooltip = "Stop fishing (and the bot) after this many casts.",
            onChange = function(v) AA.Config:Set("fishing.max_casts", v) end,
        })

        local cb = UI.Checkbox(f, {
            label = "Unlimited casts", value = unlimited,
            onChange = function(val)
                AA.Config:Set("fishing.max_casts_unlimited", val and true or false)
                if val then
                    capBox:Hide()
                else
                    -- The box shows a number, so the setting must hold it too --
                    -- otherwise unticking shows "200" while the engine reads 0.
                    local n = tonumber(capBox:GetText())
                    if n and n > 0 then AA.Config:Set("fishing.max_casts", n) end
                    capBox:Show()
                end
            end,
        })
        cb:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
        capBox:ClearAllPoints()
        capBox:SetPoint("TOPLEFT", f, "TOPLEFT", 190, yOff + 2)
        capBox:SetShown(not unlimited)
        yOff = yOff - 28
    end
    -- Recast delay: a low-high RANGE in ms. Fishing:_getRecastDelay rolls a
    -- fresh uniform value inside it before every cast (owner, 2026-09-13: "use
    -- RNG and use a value in between"). Stored as SECONDS in the same two keys
    -- the old single slider wrote, so existing settings carry straight over.
    -- The old slider hid max as min + 0.6; the range exposes both ends.
    do
        local function ms(key, default)
            local v = tonumber(AA.Config:Get("fishing." .. key, default)) or default
            return math.floor(v * 1000 + 0.5)
        end
        local s = UI.RangeSlider(f, {
            label = "Recast delay", min = 0, max = 2000, step = 10,
            low = ms("recast_delay_min", 0.4), high = ms("recast_delay_max", 1.0),
            format = function(lo, hi) return string.format("%d - %d ms", lo, hi) end,
            tooltip = "A random delay between the two values is picked before every recast.",
            onChange = function(lo, hi)
                AA.Config:Set("fishing.recast_delay_min", lo / 1000)
                AA.Config:Set("fishing.recast_delay_max", hi / 1000)
            end,
        })
        s:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
        s:SetPoint("RIGHT", f, "RIGHT", -14, 0)
        yOff = yOff - ((s:GetHeight() or 32) + 4)
    end

    -- Deliberate miss: a low-high BAND, in percent (owner 2026-09-26: "not a
    -- gaurnteed % we miss, but it will be gaurenteed between esay 15% - 17%").
    --
    -- Fishing:_rollDeliberateMiss picks ONE chance from this band and HOLDS it
    -- for a randomised run of 15-40 casts before picking again. That is
    -- deliberate and it is the whole value of the band: re-drawing the chance
    -- before every cast would be statistically identical to a fixed chance at the
    -- band's midpoint, so it would defeat nothing. Held, one stretch of fishing
    -- runs at 15.2% and the next at 16.8%.
    --
    -- BOTH ENDS ON THE SAME VALUE IS A FIXED CHANCE, which is the shipped
    -- default (0.7 / 0.7) -- so this control appearing changes nobody's
    -- behaviour until they move it.
    --
    -- This setting had NO CONTROL AT ALL until now: quest.engine's page has a
    -- gate for exactly this (a behaviour nothing can reach is as bad as a box
    -- nothing reads), and deliberate_miss_pct was reachable only by editing the
    -- config file by hand.
    do
        local function pct(key, default)
            return tonumber(AA.Config:Get("fishing." .. key, default)) or default
        end
        -- Migration: a profile saved before the band existed has only the single
        -- deliberate_miss_pct. Show it on BOTH thumbs so the control opens on the
        -- user's real current behaviour rather than on the default.
        local old = tonumber(AA.Config:Get("fishing.deliberate_miss_pct", nil))
        local lo0 = pct("deliberate_miss_min_pct", old or 0.7)
        local hi0 = pct("deliberate_miss_max_pct", old or 0.7)
        local s = UI.RangeSlider(f, {
            label = "Deliberate miss chance", min = 0, max = 25, step = 0.1,
            low = lo0, high = hi0,
            format = function(lo, hi)
                if lo == hi then return string.format("%.1f%% (fixed)", lo) end
                return string.format("%.1f%% - %.1f%%", lo, hi)
            end,
            tooltip = "How often a successful cast is deliberately thrown away, "
                .. "so the catch rate is not a flat 100%.\n\nONE chance is picked "
                .. "from this band and HELD for 15-40 casts, then re-picked. That "
                .. "is the point of a band: re-rolling it every cast would average "
                .. "out to the midpoint and be no different from a fixed number, "
                .. "whereas holding it means one stretch runs at 15.2% and the "
                .. "next at 16.8%.\n\nSet both ends the same for a fixed chance. "
                .. "Zero never misses.\n\nThis costs yield -- 16% means one catch "
                .. "in six is dropped on purpose.",
            onChange = function(lo, hi)
                AA.Config:Set("fishing.deliberate_miss_min_pct", lo)
                AA.Config:Set("fishing.deliberate_miss_max_pct", hi)
            end,
        })
        s:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
        s:SetPoint("RIGHT", f, "RIGHT", -14, 0)
        yOff = yOff - ((s:GetHeight() or 32) + 4)
    end

    -- Lure (classic only, tester suggestion 2026-11-09): re-apply the pole's lure
    -- when it expires. fishing.lure_enabled defaults ON, so the checkbox seeds from
    -- the default rather than through addToggle (which reads an unset key as off).
    if classicFlavour and AA.FishingLure then
        local lureCb = UI.Checkbox(f, {
            label = "Apply a lure to the pole when it expires",
            value = AA.Config:Get("fishing.lure_enabled", true) and true or false,
            onChange = function(val) AA.Config:Set("fishing.lure_enabled", val and true or false) end,
        })
        lureCb:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
        yOff = yOff - 24
        local lureLabel = UI.Label(f, { size = 11, color = "text_secondary", label = "Preferred lure" })
        lureLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
        yOff = yOff - 16
        local lureDD = UI.Dropdown(f, {
            width = 250, options = AA.FishingLure.Choices(),
            value = AA.Config:Get("fishing.lure_choice", "best") or "best",
            placeholder = "Best available",
            onChange = function(key) AA.Config:Set("fishing.lure_choice", key or "best") end,
        })
        lureDD:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
        yOff = yOff - 28
    end

    -- === SWARM FISHING ===
    -- === RETAIL-ONLY FROM HERE ==========================================
    --
    -- Owner: "show differnt logic depending on the flavour we are on".
    --
    -- Swarms, pools, patrol routes and flight do not exist in 1.60, and the
    -- classic implementation (aa/systems/fishing_classic.lua) stands still by
    -- design. Showing these would offer settings that cannot do anything --
    -- worse than hiding them, because a user would reasonably set one and then
    -- wonder why nothing changed.
    --
    -- The whole block is SKIPPED rather than built-and-hidden: every widget
    -- here advances yOff, so building them would leave a tall empty gap above
    -- the status readout.
    if classicFlavour then
        -- Default ON, so seeded from the default (addToggle reads unset as off).
        local poolCb = UI.Checkbox(f, {
            label = "Prefer schools of fish in range",
            value = AA.Config:Get("fishing.prefer_pools", true) and true or false,
            onChange = function(val) AA.Config:Set("fishing.prefer_pools", val and true or false) end,
        })
        poolCb:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
        yOff = yOff - 24
        local note = UI.Label(f, { size = 10, color = "text_dim", label =
            "Classic: stand-still fishing. Stand where you want to fish, face "
            .. "the water and press START -- it casts, watches the bobber, "
            .. "clicks the bite, empties the loot window, and recasts. A school "
            .. "of fish already within casting distance is turned to and cast "
            .. "into; it never walks to one. Patrol routes and flight are retail-only." })
        note:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
        note:SetPoint("RIGHT", f, "RIGHT", -12, 0)
        yOff = yOff - 58
    end

    if not classicFlavour then

    local swarmDiv = UI.Divider(f)
    swarmDiv:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    swarmDiv:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, yOff)
    yOff = yOff - 12

    local swarmHeader = UI.Heading(f, { label = "Swarm Fishing" })
    swarmHeader:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    yOff = yOff - 20

    local swarmHint = UI.Label(f, { size = 10, color = "text_secondary", label =
        "Hunts Fishing Swarm/pool objects instead of a fixed spot: finds a walkable shore near the pool, travels there (flying for far ones), faces it, and recasts anything that lands outside the pool." })
    swarmHint:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
    swarmHint:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    yOff = yOff - 34

    addToggle("Enable swarm fishing", "swarm_enabled")
    addSlider("Search radius (yd)", "swarm_radius", 50, 300, 10)
    -- "Swarm claim TTL" and "Cast tolerance" sliders REMOVED 2026-09-13 (owner).
    -- TTL stays internal at 150s; the bobber must now land inside the pool's own
    -- radius (fishing.lua _castTolerance), 4.5yd only when the radius is unreadable.
    addSlider("Ninja range (yd)", "swarm_ninja_range", 10, 50, 5)
    addSlider("Fly distance (yd)", "swarm_fly_dist", 20, 150, 10)
    addToggle("Fly to far swarms", "swarm_use_flight")
    addToggle("Take periodic breaks", "swarm_break")
    addToggle("Patrol when no swarm found", "swarm_patrol")

    -- PATROL ROUTE (2026-09-15): a route recorded with the Route Recorder plugin
    -- (AA.Routes, purpose "fishing" or "general"). Stored as the route KEY in
    -- fishing.swarm_patrol_route; aa/systems/fishing.lua _patrolPoints reads it.
    local routeLabel = UI.Label(f, { size = 11, color = "text_secondary", label = "Patrol route" })
    routeLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
    yOff = yOff - 16
    local function routeOptions()
        local opts = { { key = "", label = "None" } }
        if AA.Routes then
            for _, r in ipairs(AA.Routes:List("fishing")) do
                opts[#opts + 1] = { key = r.key, label = string.format("%s  (%s, %d pts)",
                    tostring(r.name), (r.zone ~= "" and r.zone or "?"), r.points or 0) }
            end
        end
        return opts
    end
    local routeDD = UI.Dropdown(f, {
        width = 250, options = routeOptions(),
        value = AA.Config:Get("fishing.swarm_patrol_route") or "",
        placeholder = "None",
        onChange = function(key) AA.Config:Set("fishing.swarm_patrol_route", key or "") end,
    })
    routeDD:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
    UI.Button(f, { label = "Refresh", width = 70, height = 20, onClick = function()
        routeDD:SetOptions(routeOptions())
        routeDD:SetValue(AA.Config:Get("fishing.swarm_patrol_route") or "")
    end }):SetPoint("LEFT", routeDD, "RIGHT", 6, 0)
    yOff = yOff - 28

    addToggle("Enable pool draws", "pool_draws")

    -- === SWARM NAMES: Expansion > Zone > Swarm, tick to fish, untick to skip ===
    -- Stored as fishing.swarm_disabled (object id -> true); everything on by
    -- default. A pool nobody has catalogued is still fished (sub-type 25), so
    -- this can only switch KNOWN pools off, never make an unknown one invisible.
    local namesLabel = UI.Label(f, { size = 11, color = "text_secondary",
        label = "Swarm Names" })
    namesLabel:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
    yOff = yOff - 16

    local T = AA.FishingSwarmTree
    if T and UI.TreeCheckDropdown then
        local tree, leafByKey = {}, {}

        local function disabledSet()
            local s = AA.Config:Get("fishing.swarm_disabled", nil)
            return (type(s) == "table") and s or {}
        end

        local function currentValues()
            local vals, dis = {}, disabledSet()
            for key, leaf in pairs(leafByKey) do vals[key] = T.LeafEnabled(leaf, dis) end
            return vals
        end

        local function build()
            tree = T.Build(poolEntries(), gatherMateZones())
            leafByKey = {}
            for _, leaf in ipairs(T.Leaves(tree)) do leafByKey[leaf.key] = leaf end
        end
        build()

        local picker
        picker = UI.TreeCheckDropdown(f, {
            label = "Swarms", width = 260, height = 22, visibleRows = 16,
            options = tree, values = currentValues(),
            tooltip = "Expansion > Zone > Swarm. Untick a swarm (or a whole zone or expansion) to stop fishing it. Pools with no known zone are under 'Unknown zone'.",
            onChange = function(changes)
                -- Copy before writing: the table Config hands back is the live
                -- saved one, and mutating it in place would skip Set's save.
                local dis = {}
                for k, v in pairs(disabledSet()) do dis[k] = v end
                for key, on in pairs(changes) do
                    local leaf = leafByKey[key]
                    if leaf then
                        for _, id in ipairs(leaf.ids) do
                            if on then dis[id] = nil; dis[tostring(id)] = nil else dis[id] = true end
                        end
                    end
                end
                AA.Config:Set("fishing.swarm_disabled", dis)
                -- One pool can sit under several zones: re-derive EVERY leaf from
                -- the id set so its other appearances follow the click.
                picker:SetValues(currentValues())
            end,
        })
        if picker then
            picker:ClearAllPoints()
            picker:SetPoint("TOPLEFT", f, "TOPLEFT", 14, yOff)
            picker:SetPoint("RIGHT", f, "RIGHT", -14, 0)
            yOff = yOff - 28
        end

        local zoned, total = 0, 0
        local gm = gatherMateZones()
        for id, row in pairs(poolEntries()) do
            total = total + 1
            local nid = tonumber(id)
            if (type(row) == "table" and type(row.zones) == "string" and row.zones ~= "")
                or (nid and gm[nid]) then
                zoned = zoned + 1
            end
        end
        local cov = UI.Label(f, { size = 10, color = "text_dim", label =
            ("%d pools known, %d with a zone. Pools no source places in a zone are listed under 'Unknown zone'; pools that are not in the list at all are still fished."):format(total, zoned) })
        cov:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
        cov:SetPoint("RIGHT", f, "RIGHT", -12, 0)
        yOff = yOff - 34
    else
        local miss = UI.Label(f, { size = 10, color = "text_dim", label =
            "Swarm filter unavailable (pool data or widget not loaded) -- every recognised pool is fished." })
        miss:SetPoint("TOPLEFT", f, "TOPLEFT", 12, yOff)
        miss:SetPoint("RIGHT", f, "RIGHT", -12, 0)
        yOff = yOff - 20
    end

    end   -- not classicFlavour: end of the retail-only swarm/pool block

    setHeight(-yOff + 12)
    self.frame = scroll

    -- Live status updater
    local ticker = CreateFrame("Frame", nil, f)
    ticker:SetScript("OnUpdate", function(_, elapsed)
        if not f:IsVisible() then return end
        if not AA.Fishing then return end

        if AA.Fishing:IsActive() then
            statusText:SetText(("Fishing \226\128\148 %s"):format(AA.Fishing:GetState()))
            statusText:SetTextColor(0.3, 1, 0.3)
        else
            statusText:SetText("Idle \226\128\148 press the main START button to fish")
            statusText:SetTextColor(UI.Color("text_dim"))
        end

        -- Rare-drop section (retail only; rareStateText is nil on classic).
        if rareStateText and AA.FishingRare then
            local R = AA.FishingRare
            if R:Enabled() then
                rareStateText:SetText("Rare drops: " .. tostring(R:StateLabel()))
            elseif R._refusal then
                rareStateText:SetText("Rare drops: off  (last refusal: " .. tostring(R._refusal) .. ")")
            else
                rareStateText:SetText("Rare drops: off")
            end
            rareStateText._at = (rareStateText._at or 0) - (elapsed or 0)
            local note = rareStateText._recipientNote
            if note and rareStateText._at <= 0 and AA.FishingRareLogic then
                rareStateText._at = 1
                local n, r
                pcall(function()
                    n = AA.Unwrap(UnitName("player"))
                    r = AA.Unwrap((GetNormalizedRealmName or GetRealmName)())
                end)
                local ok, why = AA.FishingRareLogic.ValidRecipient(R:Recipient(), n, r)
                note:SetText(ok and "Recipient looks valid." or ("Recipient: " .. tostring(why)))
            end
        end

        local stats = AA.Fishing:GetStats()
        if AA.Fishing:IsActive() then
            local t = GetTime() - (stats.session_start or GetTime())
            statsText:SetText(("Casts: %d  |  Catches: %d  |  Time: %.0fs"):format(
                stats.casts or 0, stats.catches or 0, t))
        else
            statsText:SetText(("Casts: %d  |  Catches: %d"):format(stats.casts or 0, stats.catches or 0))
        end
    end)

    return scroll
end

-- DELIBERATELY DOES NOT REGISTER ITSELF. Fishing is a SCRIPT, so its tab appears
-- when the script is loaded and disappears when it is unloaded -- the same
-- contract the Gatherer uses (script.lua:5936-5946). script.lua owns the
-- Register/Unregister pair; a panel that registered itself here would leave a
-- dead tab behind after an unload.
AA.FishingPanel = FishingPanel
AA._FishingPanel = FishingPanel   -- V1's name, kept so anything expecting it still resolves
return FishingPanel
