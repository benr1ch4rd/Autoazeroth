-- @name Questing
-- @version 1.0.0
-- @author AutoAzeroth
-- @description Works the quests already in your log: travel, objectives, turn-in
-- @icon retail=Quest-Campaign-TurnIn,classic_beta=Interface\Icons\INV_Misc_Note_01
-- @status WIP
-- aa/scripts/questing.lua
-- Questing, as a SCRIPT.
--
-- === WHAT THIS IS =======================================================
--
-- It DRIVES aa/systems/quest_engine.lua, which works the quests already in
-- your log: pick an unfinished objective, travel to it, do it, and turn the
-- quest in when every objective is done. No quest database and no levelling
-- guide -- the engine reads the live log through AA.QuestState, so there is
-- nothing to author per zone.
--
-- ~~A SCAFFOLD ONLY, registered so the slot, name and icon exist in the
-- Scripts list. There is no story/campaign quest engine anywhere in this
-- codebase to hand off to yet ... inventing a normal-quest turn-in FSM here
-- on the strength of a script name and an icon would be exactly the kind of
-- unverified, improvised feature this project's rules warn against building
-- without a spec.~~
--
-- SUPERSEDED 2026-09-24, and kept rather than deleted because the reasoning
-- was right and only the fact changed: the engine it says does not exist was
-- written eight days later, on 2026-08-28. The caution was correct; what was
-- missing afterwards was anybody going back to remove it. See the wiring note
-- below the registration for what was measured before believing it.
--
-- aa/systems/world_quests.lua remains a DIFFERENT system (WORLD quests
-- specifically, via C_TaskQuest/C_QuestLog's world-quest tag, see
-- quest_read.lua) -- that half of the note above still stands.
--
-- requiresRotation is NOT set. It arguably should be: the engine kills things
-- for `monster` objectives and turns combat assist on in Start(). Left alone
-- deliberately rather than changed in the same pass as the wiring, so if it
-- does need gating that is a decision made on its own evidence.
local Host, AA = ...

local script = AA.API:RegisterScript({
    name = "Questing",
    version = "1.0.0",
    author = "AutoAzeroth",
    slug = "questing",
    description = "Works the quests already in your log: travel, objectives, turn-in",
    icon = "retail=Quest-Campaign-TurnIn,classic_beta=Interface\\Icons\\INV_Misc_Note_01",
})

if not script then return end

-- === THE SCAFFOLD NOTE ABOVE IS STALE, AND THAT IS THE WHOLE FIX ========
--
-- It says "there is no story/campaign quest engine anywhere in this codebase to
-- hand off to yet". That was true when it was written on 2026-08-20. It stopped
-- being true on 2026-08-28, when aa/systems/quest_engine.lua was proven live
-- running Murloc Mania (55122) and Emergency First Aid (54951) end to end --
-- and nobody came back and wired the script to it. So the engine has existed,
-- complete with Start/Stop, while the script that is supposed to drive it
-- logged "this is a scaffold" and did nothing.
--
-- MEASURED ON CLASSIC BETA 2026-09-24, through the agent bridge, before this
-- was wired -- because "it exists" is not "it works here":
--
--   AA.QuestState / QuestEngine / QuestInteraction / QuestMover
--   / QuestRead / QuestDataClassic ......... all present
--   AA.QuestState:Log() ..................... 3 real quests, with
--                                             readyForTurnIn and objectives
--   QuestEngine._decide(snapshot) ........... state=TURNIN questID=91743
--
-- The read layer and the decision layer both work on this client, unchanged.
-- That is why this is a wiring job and not a build.
--
-- === WHAT IS STILL NOT PROVEN ON CLASSIC ================================
--
-- The ACT layer. quest_interaction.lua's central finding -- that this
-- unlocker's ObjectInteract is a SOFT interact which auto-accepts an available
-- quest and auto-completes a turnable one, so AcceptQuest is never called at
-- all -- was measured on RETAIL. Answers do not carry across flavours; that is
-- this project's own rule and it is in MD/INDEX.md.
--
-- It is the cheapest possible thing to settle (walk to a giver and watch), and
-- it is the reason OnStart below says so out loud instead of implying the
-- whole loop is proven. Two specific things to watch on the first run:
--
--   * a quest with a CHOICE of rewards. _doTurnIn never calls GetQuestReward
--     -- the soft interact completes the quest and the unlocker picks -- so
--     there is no reward policy here at all. A turn-in cannot be undone.
--   * whether the soft interact completes a choice quest or just opens a frame
--     and stalls, in which case the engine's anti-wedge skips the quest.
local function engine() return AA.QuestEngine end

-- === THE SETTINGS PANEL =================================================
--
-- Every control writes an AA.Config key the engine ALREADY reads, at CALL
-- time, through quest_engine.lua's own cfg() helper (`quest.engine.*`).
-- Nothing here invents a setting: a box wired to a key nothing reads is worse
-- than no box, because the user moves it and the bot does not change.
--
-- That rule was BROKEN by this very file and caught by review on 2026-09-24 --
-- a whole Movement section wrote `quest.move.*`, which only quest_mover.lua
-- reads, and the engine never calls quest_mover. See the note where that
-- section used to be.
--
-- Read at call time also means every control applies on the NEXT TICK, with
-- one exception called out in its own tooltip: `tick` is handed to
-- C_Timer.NewTicker inside Start(), so changing the cadence needs a restart.

local Panel = { frame = nil, _activeTab = 1 }

local ENGINE_CFG = "quest.engine."

-- Tabs, in the order they appear. Mirrors Settings' own sub-tab bar
-- (aa/ui/panels/settings.lua) rather than inventing a second look: same
-- height, same gold underline on the active one, same build-once-then-show
-- model so switching pages costs nothing and the page you left is the page you
-- come back to.
local TABS = { "Settings", "Quest List", "Exploration" }
local TAB_H, TAB_PAD = 22, 18

local function getNum(key, default)
    if not AA.Config then return default end
    return tonumber(AA.Config:Get(ENGINE_CFG .. key, default)) or default
end

local function setNum(key)
    return function(v)
        if AA.Config then AA.Config:Set(ENGINE_CFG .. key, tonumber(v) or 0) end
    end
end

local function getBool(key, default)
    if not AA.Config then return default end
    local v = AA.Config:Get(ENGINE_CFG .. key, default)
    return v and true or false
end

local function setBool(key)
    return function(on)
        if AA.Config then AA.Config:Set(ENGINE_CFG .. key, on and true or false) end
    end
end

-- One slider helper so the three pages cannot drift in spacing or in the
-- value-first/handler-second ordering that Theme's slider requires (it fires
-- OnValueChanged from SetValue, so wiring the handler first writes config on
-- page build).
-- `disabled` greys the control and blocks input. It exists because this file's
-- own rule ("a box wired to a key nothing reads is worse than no box") was
-- broken by the Exploration tab: three keys nothing in the codebase reads. A
-- disabled control writes nothing, which also stops a value ticked today from
-- taking effect retroactively on the first start after the engine work lands.
-- (2026-10-09: two of the three are still disabled; explore_radius is live and
-- read by aa/systems/exploration.lua, with the five errand switches.)
-- (2026-10-21: the Exploration page itself moved to exploration.lua's
-- E.BuildPage, shared with the Grinding panel, with a twin of these two
-- helpers on the same quest.engine.* store. This page no longer passes
-- `disabled`; it is kept so the two cannot drift.)
local function slider(parent, y, key, label, min, max, step, def, fmt, tip, disabled)
    local UI = AA.UI
    local sl = UI.Slider(parent, {
        label = label, min = min, max = max, step = step,
        value = getNum(key, def), width = 300,
        onChange = (not disabled) and setNum(key) or nil, tooltip = tip,
    })
    -- UI.Slider does not forward `disabled` (UI.RangeSlider does), so the
    -- Theme widget's own SetEnabled is called directly rather than changing a
    -- shared widget for one page.
    if disabled and sl.SetEnabled then pcall(function() sl:SetEnabled(false) end) end
    sl:SetPoint("TOPLEFT", parent, "TOPLEFT", 18, y)
    return sl, y - 44
end

local function checkbox(parent, y, key, label, def, tip, disabled)
    local UI = AA.UI
    local cb = UI.Checkbox(parent, {
        label = label, value = getBool(key, def),
        onChange = (not disabled) and setBool(key) or nil, tooltip = tip,
        disabled = disabled or nil,
    })
    cb:SetPoint("TOPLEFT", parent, "TOPLEFT", 18, y)
    return cb, y - 26
end

-- ============================================================ SETTINGS page

function Panel:_buildSettings(f)
    local UI = AA.UI
    local y = -8
    local _

    -- === FIXED, NO CONTROLS (owner, 2026-10-15) ==========================
    -- "these are fine defaults values now": Follow the RestedXP route, Die and
    -- respawn when the guide says to, Work objectives, Auto hand in, Stand down
    -- for looting (35 s belt) and the interact distance (walk to 1.5 yd, interact
    -- from up to 3 once the walk is over) are fixed in quest_engine.lua
    -- (QuestEngine._FIXED / _IX). A value an older build saved is ignored.

    -- === VENDORING LIVES IN SETTINGS > INVENTORY ========================
    --
    -- Owner, 2026-10-15: "Settings -> Inventory & Questing -> Settings do not
    -- match, nor does it make sense." This page used to carry its own copies of
    -- the sell trip, the bags-full count, repair and the food / drink / ammo
    -- amounts, while Inventory carried a different threshold and a different
    -- repair switch. They are ONE set now, on Inventory > Vendoring, read by the
    -- quest engine through AA.VendorCfg. A mirror here would be a second place
    -- to look and a second place to be out of date, so this page says where they
    -- went and shows nothing else. (A read-only mirror was considered and
    -- rejected for that reason.)
    y = y - 8
    UI.Label(f, { label = "Vendoring", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 22
    UI.Label(f, { label = "Selling, repairing and restocking food, drink and ammo are set in "
        .. "Settings > Inventory > Vendoring. Questing uses those settings.", size = 10,
        width = 380 }):SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    y = y - 40
    -- Owner, 2026-10-21: QUESTING-only, so it lives here rather than with the
    -- shared Vendoring settings. Read by aa/systems/vendor_defer.lua.
    _, y = checkbox(f, y, "vendorDeferStackable", "Full bags: finish a stacking quest item first", true,
        "When the bags are full and a sell trip is due, stay and finish the quest "
        .. "in hand if every item it still needs is already in the bags in a stack "
        .. "that is not full -- those go onto the stack without a free slot.\n\n"
        .. "The trip is taken as soon as the quest's objectives are done, the stack "
        .. "fills, or it needs an item that does not stack or is not in the bags "
        .. "yet. Other loot that does not fit is left on the corpse meanwhile. "
        .. "Repair and restock trips are never held by this.")

    -- Owner, 2026-11-07. Read by aa/systems/destroying.lua (Destroying.REPLACE_KEY).
    _, y = checkbox(f, y, "replaceLowestValue", "Replace items with quest items (lowest value)", false,
        "When the bags are full and a quest item will not fit, destroy the lowest "
        .. "value item (vendor price x stack) to make room, after any junk, instead "
        .. "of leaving the quest item behind.\n\n"
        .. "Never touched: quest items, the Never Sell, Mail Items and Notable Loot "
        .. "lists, the Hearthstone and profession tools, food, drink and potions, "
        .. "bags, ammo, reagents, recipes, anything epic, and all gear. An item "
        .. "whose value cannot be read is never chosen. Off by default because "
        .. "destroyed items cannot be recovered.")

    -- Owner, 2026-11-07: which installed leveling guide the quester follows.
    -- Stored in quest.guide_source (read by AA.GuideSource). Classic only: on
    -- retail nothing is shown. Zygor is listed for the road map and cannot be
    -- picked yet. An unset key, a legacy "auto" or anything unknown reads as
    -- RestedXP. Nothing here blocks choosing Polestar when it is not installed;
    -- the hint under the box just says so.
    do
        local classic = false
        pcall(function() classic = AA.Flavour and AA.Flavour.IsClassic and AA.Flavour:IsClassic() == true end)
        if classic and AA.Theme and AA.Theme.CreateDropdown then
            local Theme = AA.Theme
            local KEY = "quest.guide_source"
            y = y - 8
            UI.Label(f, { label = "Guide Provider", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
            y = y - 22
            local dd = Theme:CreateDropdown(f, 250, 20)
            dd:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
            dd:SetOptions({
                { key = "rxp",   text = "RestedXP" },
                { key = "alt_a", text = "Polestar" },
                { key = "zygor", text = "Zygor  (Future)", disabled = true, color = { 0.9, 0.25, 0.25 } },
            })
            local function cur()
                local v = AA.Config and AA.Config:Get(KEY, "rxp")
                if v == "alt_a" then return "alt_a" end
                return "rxp"
            end
            dd:SetValue(cur())
            dd:SetOnChange(function(key)
                if key ~= "rxp" and key ~= "alt_a" then return end
                if AA.Config then AA.Config:Set(KEY, key) end
            end)
            dd:HookScript("OnEnter", function(s)
                local W = AA.Widgets
                if W and W.ShowTooltip then W.ShowTooltip(s, "Which installed levelling guide the "
                    .. "quester reads its route from. RestedXP is the default. Zygor is not "
                    .. "available yet.") end
            end)
            dd:HookScript("OnLeave", function()
                local W = AA.Widgets
                if W and W.HideTooltip then W.HideTooltip() end
            end)
            y = y - 28
            local note = UI.Label(f, { size = 10, color = "text_dim", label = "" })
            note:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
            local function paintNote()
                local missing = false
                pcall(function()
                    local GS = AA.GuideSource
                    if not (GS and GS.List) then return end
                    for _, e in ipairs(GS:List()) do
                        if e.id == "alt_a" and e.installed == false then missing = true end
                    end
                end)
                note:SetText((cur() == "alt_a" and missing) and "Polestar is not installed." or "")
                dd:SetValue(cur())
            end
            paintNote()
            y = y - 18
            self._guideNote = paintNote
        end
    end


    -- === SAY WHAT STARTING BORROWS ==================================
    --
    -- QuestEngine:Start() writes combat.assist_enabled = true and turns
    -- Auto-loot on, and Stop() puts both back. They are PERSISTED user settings
    -- owned by other panels, so a user who deliberately turned combat assist off
    -- sees it come back on -- and if the client is closed or the addon reloaded
    -- before Stop() runs, the restore never happens and the borrowed values stay
    -- flipped in the profile.
    --
    -- The page that owns questing's settings never mentioned either. Same
    -- discipline the OnStart warning already applies to the unproven accept path.
    y = y - 10
    local borrowed = UI.Label(f, { size = 10, color = "text_secondary", label =
        "While questing runs it turns Combat assist and Auto-loot ON, and puts "
        .. "them back when it stops. Both are your own saved settings -- if the "
        .. "game closes before the script stops, they stay on." })
    borrowed:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    borrowed:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 44

    return math.abs(y) + 30
end

-- ============================================================ QUEST LIST page
--
-- Everything shown here was PROBED on the live client before it was built --
-- enumeration is not callability on this build, and several obvious names
-- (GetItemInfo, GetSpellInfo, GetCoinTextureString) are nil here. Measured
-- 2026-09-25 against a real 14-quest log:
--
--   C_QuestLog.GetInfo(idx).level     -> 7
--   GetQuestLogRewardXP(qid)          -> 625 / 800 / 480
--   GetQuestLogRewardMoney(qid)       -> 0 / 350 / 125
--   GetNumQuestLogRewards(qid)        -> 1 / 0 / 0
--   GetQuestLogRewardInfo(i, qid)     -> "Shiny Silver Coin", tex, 1, quality
--   GetQuestLogItemLink("reward",i,q) -> a real |Hitem:...|h link
--
-- The LINK is what makes tooltips possible -- GameTooltip:SetHyperlink takes
-- it directly, so no item database and no cached GetItemInfo is needed.

-- === THE CLASSIC LOG HOLDS 20, SO SHOW 20 ===========================
--
-- This was 12, and the paint loop runs `for i = 1, ROWS` over log[i] with no
-- else-branch for #log > ROWS -- and listEmpty is blanked whenever #log > 0, so
-- NOTHING on screen said anything was hidden. The header above records this page
-- was "Measured 2026-09-25 against a real 14-quest log": rows 13 and 14 were
-- unreachable in the very log it was validated on.
--
-- Overflow was never the reason for the cap -- the page is already inside
-- UI.ScrollFrame and its height is derived from ROWS -- so raising it is the
-- whole fix, with a "+N not shown" belt in case a build allows more.
local ROWS, ROW_H = 20, 34

-- === NEVER tonumber(secret) =========================================
--
-- This was `tonumber(copper) or 0`, which is the documented F1 bug: a Secret
-- Value returns nil from tonumber, `or 0` makes it 0, and the money column
-- silently blanks on every row with no error anywhere. aa/systems/quest_read.lua
-- states the rule for this very subsystem: "Numbers use AA.UnwrapNum. NEVER
-- tonumber(secret)."
local function moneyText(copper)
    copper = (AA.UnwrapNum and AA.UnwrapNum(copper)) or tonumber(copper) or 0
    if copper <= 0 then return nil end
    -- GetCoinTextureString is nil on this build ([CBAPI-21]), so format it.
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    if g > 0 then return ("%dg %ds"):format(g, s) end
    if s > 0 then return ("%ds %dc"):format(s, c) end
    return ("%dc"):format(c)
end

function Panel:_buildQuestList(f)
    local UI = AA.UI

    -- The old sentence here read "The bot works these top to bottom by
    -- proximity", and it was false in a way that actively misled: rows are
    -- painted in raw quest-log order (QuestState:Log enumerates
    -- GetNumQuestLogEntries by index -- the order you ACCEPTED things), while
    -- the engine's real ranking (inBlob first, then POI distance, then log
    -- order) happens inside _decide and never reached this panel. So the bot was
    -- routinely working row 7 while the sentence told the operator row 1 was
    -- current. Marking the active quest is the smaller change and worth more
    -- than sorting, so the claim is dropped and the mark added (see _paintList).
    local hint = UI.Label(f, { size = 10, color = "text_secondary", label =
        "Every quest in your log, in the order you accepted them, with what it "
        .. "pays. Hover a reward for its tooltip. The quest the bot is working "
        .. "right now is marked >; the engine picks by proximity, not by this "
        .. "order." })
    hint:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -8)
    hint:SetPoint("RIGHT", f, "RIGHT", -12, 0)

    self.listRows = {}
    local y = -46
    for i = 1, ROWS do
        local row = CreateFrame("Frame", nil, f)
        row:SetSize(560, ROW_H)
        row:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - (i - 1) * ROW_H)

        -- The active-quest marker. A column of its own rather than a prefix on
        -- the title, so the title still starts at the same x on every row.
        row.mark = UI.Label(row, { size = 12, label = "" })
        row.mark:SetPoint("TOPLEFT", row, "TOPLEFT", 0, -2)
        row.mark:SetWidth(10)

        row.level = UI.Label(row, { size = 11, color = "text_secondary", label = "" })
        row.level:SetPoint("TOPLEFT", row, "TOPLEFT", 12, -2)
        row.level:SetWidth(22)

        row.title = UI.Label(row, { size = 12, label = "" })
        row.title:SetPoint("TOPLEFT", row, "TOPLEFT", 34, -2)
        row.title:SetWidth(250)
        row.title:SetJustifyH("LEFT")

        -- === QUEST TOOLTIP ON THE NAME ===================================
        --
        -- An invisible hit area over the title, because UI.Label returns a
        -- FontString and those take no mouse scripts.
        --
        -- GetQuestLink(qid) is the source, PROBED on this client 2026-09-25:
        --   |cffffff00|Hquest:99129:0|h[A Man About a Murloc]|h|r
        -- SetHyperlink renders it, exactly as the reward icons do, so the
        -- client owns the formatting and there is nothing to keep in sync.
        --
        -- NOT USING GetQuestLogQuestText, and this is the interesting part: it
        -- EXISTS here and looks like the obvious answer, but it returns the
        -- text of whatever the quest log has SELECTED -- and
        -- SelectQuestLogEntry is NIL on this build, so the selection cannot be
        -- set. Measured: asking about quest 99129 returned the description of
        -- a completely different quest. It would have shown the wrong text
        -- convincingly, which is worse than showing none.
        --
        -- FALLBACK is our own objective data, which is already on screen in
        -- this row -- so a client that renders nothing for a quest hyperlink
        -- still gets a useful tooltip rather than an empty box.
        local hit = CreateFrame("Button", nil, row)
        hit:SetPoint("TOPLEFT", row, "TOPLEFT", 34, 0)
        hit:SetSize(250, 28)
        hit:SetScript("OnEnter", function(b)
            if not b._qid then return end
            GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
            local shown = false
            if b._link then
                shown = pcall(function() GameTooltip:SetHyperlink(b._link) end)
            end
            if not shown or not GameTooltip:NumLines() or GameTooltip:NumLines() == 0 then
                GameTooltip:ClearLines()
                GameTooltip:AddLine(tostring(b._title or "quest"), 1, 0.82, 0)
                if b._level then
                    GameTooltip:AddLine("Level " .. tostring(b._level), 0.7, 0.7, 0.7)
                end
                local QS2 = AA.QuestState
                if QS2 and QS2.Objectives then
                    local okO, objs = pcall(function() return QS2:Objectives(b._qid) end)
                    if okO and type(objs) == "table" then
                        for j = 1, #objs do
                            local o = objs[j]
                            if o and o.text then
                                GameTooltip:AddLine(tostring(o.text),
                                    o.finished and 0.4 or 1, o.finished and 1 or 1, 0.4)
                            end
                        end
                    end
                end
            end
            GameTooltip:Show()
        end)
        hit:SetScript("OnLeave", function() GameTooltip:Hide() end)
        row.hit = hit

        row.objective = UI.Label(row, { size = 10, color = "text_secondary", label = "" })
        row.objective:SetPoint("TOPLEFT", row, "TOPLEFT", 34, -16)
        row.objective:SetWidth(250)
        row.objective:SetJustifyH("LEFT")

        row.xp = UI.Label(row, { size = 11, label = "" })
        row.xp:SetPoint("TOPLEFT", row, "TOPLEFT", 292, -2)
        row.xp:SetWidth(90)
        row.xp:SetJustifyH("LEFT")

        -- Reward icons. Three is enough for a classic quest and keeps the row
        -- a fixed height; a quest with more says "+N" rather than growing.
        row.rewards = {}
        for r = 1, 3 do
            local btn = CreateFrame("Button", nil, row)
            btn:SetSize(22, 22)
            btn:SetPoint("TOPLEFT", row, "TOPLEFT", 386 + (r - 1) * 26, -4)
            local tex = btn:CreateTexture(nil, "ARTWORK")
            tex:SetAllPoints(btn)
            btn.tex = tex
            -- The tooltip is the whole point of showing rewards at all, and it
            -- costs nothing: the link comes straight from GetQuestLogItemLink
            -- and SetHyperlink renders the real item tooltip, so there is no
            -- item database to keep and nothing to go stale on a patch.
            btn:SetScript("OnEnter", function(b)
                if not b._link then return end
                GameTooltip:SetOwner(b, "ANCHOR_RIGHT")
                pcall(function() GameTooltip:SetHyperlink(b._link) end)
                GameTooltip:Show()
            end)
            btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
            btn:Hide()
            row.rewards[r] = btn
        end

        row.more = UI.Label(row, { size = 10, color = "text_secondary", label = "" })
        row.more:SetPoint("TOPLEFT", row, "TOPLEFT", 386 + 3 * 26, -8)

        row:Hide()
        self.listRows[i] = row
    end

    -- BELOW the rows, not on top of them. This was anchored at `y` -- the same
    -- point row 1 starts at -- which was invisible only while it could ONLY ever
    -- hold the "no quests" text, shown when every row is hidden. It now also
    -- carries the "+N not shown" overflow line, which appears with all rows
    -- VISIBLE, so it has to live somewhere of its own.
    local belowRows = y - ROWS * ROW_H - 8
    self.listEmpty = UI.Label(f, { size = 11, color = "text_secondary", label = "" })
    self.listEmpty:SetPoint("TOPLEFT", f, "TOPLEFT", 12, belowRows)
    self.listEmpty:SetPoint("RIGHT", f, "RIGHT", -12, 0)

    -- === MAKE THE RECOVERY REACHABLE ================================
    --
    -- Three engine paths can decide "stop working this quest" and every one of
    -- them can be wrong about a quest that is fine (an NPC simply further away
    -- than the object manager's scan distance). The only way to undo it was a
    -- Stop/Start -- which is what clears the set -- and nothing on this page said
    -- so. Shown only when there is something to clear.
    self.clearSkipped = UI.Button(f, {
        label = "Clear skipped", width = 110, height = 20,
        onClick = function()
            local QE2 = engine()
            if QE2 and QE2.ClearSkipped then pcall(function() QE2:ClearSkipped() end) end
            if Panel._paintList then pcall(function() Panel:_paintList() end) end
        end,
    })
    self.clearSkipped:SetPoint("TOPLEFT", f, "TOPLEFT", 12, belowRows - 22)
    self.clearSkipped:Hide()

    return math.abs(belowRows) + 60
end

-- ============================================================ EXPLORATION page

-- The page is AA.Exploration's (aa/systems/exploration.lua, E.BuildPage), so
-- the Grinding panel's Exploration tab is the same controls on the same keys
-- (owner, 2026-10-21). Nothing here binds a setting of its own.
function Panel:_buildExploration(f)
    local EX = AA.Exploration
    if not (EX and EX.BuildPage) then
        AA.UI.Label(f, { size = 10, color = "text_secondary",
            label = "The Exploration settings are not loaded." }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, -8)
        return 40
    end
    return AA.Exploration.BuildPage(f, { activity = "questing" })
end

-- ============================================================ tabs + paint

function Panel:SelectTab(i)
    if not self._tabs then return end
    self._activeTab = i
    for n = 1, #self._tabs do
        local t = self._tabs[n]
        if t then
            if n == i then
                t.indicator:Show()
                t.label:SetTextColor(AA.Theme.c("text_primary"))
            else
                t.indicator:Hide()
                t.label:SetTextColor(AA.Theme.c("text_secondary"))
            end
        end
        local page = self._pages[n]
        if page then if n == i then page:Show() else page:Hide() end end
    end
    self:Refresh()
end

function Panel:Create(parent)
    local UI = AA.UI
    local Theme = AA.Theme

    local root = CreateFrame("Frame", nil, parent)
    root:SetAllPoints(parent)

    UI.Heading(root, { label = "Questing" }):SetPoint("TOPLEFT", root, "TOPLEFT", 12, -8)

    -- === THE SEQUENCE WINDOW BUTTON =================================
    --
    -- Top right, above the tab bar, so it is reachable from every page rather
    -- than buried on one of them -- the window it opens is for WATCHING the bot,
    -- which you want to do while looking at any of these tabs.
    --
    -- Guarded on AA.QuestSequence existing: the pop-out is loaded by
    -- aa/core/load_engine.lua and this script is loaded separately, so a partial
    -- deploy must leave the panel working rather than error on Create.
    self.seqBtn = UI.Button(root, {
        label = "Quest Sequence", width = 118, height = 20,
        onClick = function()
            local Seq = AA.QuestSequence
            if Seq and Seq.Toggle then pcall(function() Seq:Toggle() end)
            else AA.Log:Warn("Questing", "The Quest Sequence window is not loaded.") end
        end,
    })
    self.seqBtn:SetPoint("TOPRIGHT", root, "TOPRIGHT", -12, -6)

    self.state = UI.Label(root, { size = 11, label = "" })
    self.state:SetPoint("TOPLEFT", root, "TOPLEFT", 12, -30)
    -- Stops short of the button above rather than running under it.
    self.state:SetPoint("RIGHT", root, "RIGHT", -136, 0)
    self.state:SetJustifyH("LEFT")

    local bar = CreateFrame("Frame", nil, root)
    bar:SetHeight(TAB_H)
    bar:SetPoint("TOPLEFT", root, "TOPLEFT", 6, -50)
    bar:SetPoint("TOPRIGHT", root, "TOPRIGHT", -6, -50)

    local body = CreateFrame("Frame", nil, root)
    body:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -4)
    body:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", -6, 6)

    local builders = {
        self._buildSettings, self._buildQuestList, self._buildExploration,
    }

    self._tabs, self._pages = {}, {}
    local x = 6
    for i = 1, #TABS do
        local scroll, content, setHeight = UI.ScrollFrame(body)
        setHeight(builders[i](self, content))
        scroll:Hide()
        self._pages[i] = scroll

        local btn = CreateFrame("Button", nil, bar)
        btn:SetHeight(TAB_H)
        btn:SetPoint("TOPLEFT", bar, "TOPLEFT", x, 0)

        local label = btn:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(label, 11, "text_secondary")
        label:SetPoint("CENTER", btn, "CENTER", 0, 0)
        label:SetText(TABS[i])
        local w = math.max(60, (label:GetStringWidth() or 48) + TAB_PAD)
        btn:SetWidth(w)

        local indicator = btn:CreateTexture(nil, "ARTWORK")
        indicator:SetHeight(2)
        indicator:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 2, 0)
        indicator:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -2, 0)
        indicator:SetColorTexture(Theme.c("gold"))
        indicator:Hide()

        btn:SetScript("OnClick", function() Panel:SelectTab(i) end)
        self._tabs[i] = { btn = btn, label = label, indicator = indicator }
        x = x + w + 4
    end

    self.frame = root
    self:SelectTab(self._activeTab or 1)
    return root
end

-- Paint the live half. Everything here is a READ -- the panel never drives the
-- engine, so having it open cannot change what the bot is doing.
function Panel:Refresh()
    if not self.state then return end
    local QE = AA.QuestEngine
    if not QE then
        self.state:SetText("AA.QuestEngine is not loaded -- questing cannot run.")
        return
    end
    local running = QE.Running and QE:Running()
    self.state:SetText(("%s  --  %s"):format(
        running and "RUNNING" or "stopped", tostring(QE.State and QE:State() or "idle")))

    if self._guideNote then pcall(self._guideNote) end
    if self._activeTab ~= 2 or not self.listRows then return end
    self:_paintList()
end

function Panel:_paintList()
    local QS = AA.QuestState
    local log
    if QS and QS.Log then
        local ok, l = pcall(function() return QS:Log() end)
        log = ok and l or nil
    end
    if type(log) ~= "table" then log = {} end

    -- Which quests the engine has given up on THIS RUN, and why. The panel had
    -- no occurrence of the skip set anywhere, so a row kept showing
    -- "objectives 0/3" forever while the bot would never touch that quest
    -- again -- and the only remedy (a Stop/Start, which is what cleared it) was
    -- not discoverable from this page. Read through the accessor rather than the
    -- engine's private table.
    local skipped = {}
    -- THE SECOND VERDICT, WHICH IS NOT THE SAME VERDICT.
    --
    -- noWork means "do not pick objectives from this quest"; noTurnIn means "this
    -- quest's TURN-IN keeps failing". quest_engine.lua keeps them as separate
    -- sets deliberately (a quest in noTurnIn may still be workable, and a quest
    -- in noWork is the one most likely to have been completed FOR us), and its
    -- own comment says a panel showing one as the other "would be telling the
    -- operator the wrong thing".
    --
    -- SkippedTurnIns() existed with no reader at all until 2026-09-26 -- review
    -- flagged it twice. Meanwhile ClearSkipped() counts BOTH sets into the number
    -- it logs, so the button reported more cleared quests than this page had ever
    -- shown as skipped.
    local noTurnIn = {}
    do
        local QE2 = engine()
        if QE2 and QE2.SkippedQuests then
            local okS, sk = pcall(function() return QE2:SkippedQuests() end)
            if okS and type(sk) == "table" then skipped = sk end
        end
        if QE2 and QE2.SkippedTurnIns then
            local okT, tk = pcall(function() return QE2:SkippedTurnIns() end)
            if okT and type(tk) == "table" then noTurnIn = tk end
        end
    end

    -- Which quest the engine is working right now, so row 1 stops reading as
    -- "current" (rows are in log order, the engine picks by proximity).
    local activeQid
    do
        local QE2 = engine()
        if QE2 and QE2.ActiveQuest then
            local okA, aq = pcall(function() return QE2:ActiveQuest() end)
            if okA then activeQid = aq end
        end
    end

    if self.clearSkipped then
        -- EITHER set. ClearSkipped() clears both and counts both, so a page that
        -- only showed the button for noWork hid the recovery for a quest the
        -- engine had given up handing in.
        local any = false
        for _ in pairs(skipped) do any = true; break end
        if not any then for _ in pairs(noTurnIn) do any = true; break end end
        if any then self.clearSkipped:Show() else self.clearSkipped:Hide() end
    end

    if #log == 0 then
        self.listEmpty:SetText("No quests in your log. The bot works what you "
            .. "have accepted -- it does not go and find new quests yet.")
    elseif #log > ROWS then
        -- Belt and braces for [8]: the cap is now the classic log size, but if a
        -- build ever allows more, SAY so rather than silently dropping rows.
        self.listEmpty:SetText(("+%d more quest(s) not shown."):format(#log - ROWS))
    else
        self.listEmpty:SetText("")
    end

    for i = 1, ROWS do
        local row = self.listRows[i]
        local q = log[i]
        if not q then row:Hide()
        else
            local qid = q.questID
            -- === USE THE TITLE WE WERE HANDED ==========================
            --
            -- This used to take a second trip through GetLogIndexForQuestID +
            -- GetInfo to re-derive info.title, although QuestState:Log already
            -- launders that exact field (AA.Unwrap, with a GetTitleForQuestID
            -- fallback) and returns it as q.title on the very table this loop is
            -- iterating. Two extra C-API calls per row per repaint to obtain a
            -- WORSE copy -- and it was the unlaundered copy that fed the tooltip
            -- concat below, which is finding #12's throw.
            local title = q.title
            if title == nil or title == "" then title = "quest " .. tostring(qid) end
            -- Only the LEVEL still needs the log-index trip, and it is laundered
            -- at the source: MD/classic_beta/client-api.md [CBAPI-3] --
            -- "tostring(secret) is also still secret, so a `..` concat of one
            -- throws". The tooltip handler below concatenates this value, and an
            -- OnEnter that throws leaves an EMPTY tooltip box (ClearLines has
            -- already run and Show() is never reached).
            local level
            pcall(function()
                local idx = C_QuestLog.GetLogIndexForQuestID(qid)
                local info = idx and C_QuestLog.GetInfo(idx)
                if info then level = AA.UnwrapNum(info.level) end
            end)
            -- TWO VERDICTS, TOLD APART. A turn-in that keeps failing is a
            -- different problem from objectives the engine gave up on, and it
            -- needs a different response from the operator -- so it gets its own
            -- wording and its own colour rather than being dimmed identically.
            local why = skipped[qid]
            local whyTurnIn = noTurnIn[qid]
            row.mark:SetText(activeQid == qid and ">" or "")
            row.level:SetText(level and tostring(level) or "-")
            row.title:SetText(tostring(title))
            if why then
                row.title:SetTextColor(AA.Theme.c("text_dim"))
            elseif whyTurnIn then
                -- NOT dimmed: this quest is finished and worth your attention --
                -- the bot cannot hand it in and is walking past the giver.
                row.title:SetTextColor(AA.Theme.c("yellow"))
            else
                row.title:SetTextColor(AA.Theme.c("text_primary"))
            end
            if row.hit then
                row.hit._qid, row.hit._title, row.hit._level = qid, title, level
                local qlink
                pcall(function() qlink = GetQuestLink(qid) end)
                row.hit._link = qlink
            end

            -- === SHOW PROGRESS *WITHIN* THE OBJECTIVE ==================
            --
            -- This counted only objs[j].finished and rendered "objectives d/t",
            -- throwing away numFulfilled/numRequired -- which
            -- QuestState:Objectives already returns, laundered via AA.UnwrapNum,
            -- on the same table this loop walks, and which the engine's own
            -- _decide reads. So a quest whose single objective is "3/10 Mottled
            -- Boar" rendered as "objectives 0/1" from the first kill to the
            -- ninth: a bot grinding along and a bot making zero progress looked
            -- identical, which defeats the one question this panel exists to
            -- answer. The capture doc records these as machine-readable on this
            -- client ("no text parsing needed").
            local done, total = 0, 0
            local firstOpen, objText
            if QS and QS.Objectives then
                local okO, objs = pcall(function() return QS:Objectives(qid) end)
                if okO and type(objs) == "table" then
                    total = #objs
                    for j = 1, total do
                        local o = objs[j]
                        if o then
                            if o.finished then
                                done = done + 1
                            elseif not firstOpen then
                                firstOpen, objText = o, o.text
                            end
                        end
                    end
                end
            end
            local line
            if why then
                -- A quest the engine gave up on, and WHICH of the reasons.
                line = "skipped this run -- " .. tostring(why)
            elseif whyTurnIn then
                -- WORDED AS THE DIFFERENT PROBLEM IT IS. This row is a finished
                -- quest the bot cannot hand in -- it walks past the giver every
                -- pass. "skipped this run" would read as "the objectives were
                -- abandoned", which is the wrong thing to tell the operator and
                -- points them at the wrong fix.
                line = "TURN-IN FAILING -- " .. tostring(whyTurnIn)
            elseif q.readyForTurnIn then
                line = "ready to hand in"
            elseif total == 0 then
                -- The capture doc's quest 35 returns an empty objective table;
                -- "objectives 0/0" said nothing about which case that was.
                line = "no objectives to track"
            elseif firstOpen and (firstOpen.required or 0) > 0 then
                -- The objective the engine is actually working, with its real
                -- counts. Truncated to the 250px label rather than wrapped.
                local txt = tostring(objText or "")
                if #txt > 34 then txt = txt:sub(1, 33) .. "\226\128\166" end
                line = ("%d/%d  %s"):format(firstOpen.fulfilled or 0,
                    firstOpen.required or 0, txt)
                if total > 1 then
                    line = line .. ("  (obj %d/%d)"):format(done, total)
                end
            else
                line = ("objectives %d/%d"):format(done, total)
            end
            row.objective:SetText(line)

            -- NEVER tonumber(secret): it returns nil, `or 0`/a falsy test then
            -- blanks the column, and nothing errors. AA.UnwrapNum is the
            -- laundered read (aa/core/taint.lua) and the rule quest_read.lua
            -- states for this subsystem.
            local xp, money
            pcall(function() xp = AA.UnwrapNum(GetQuestLogRewardXP(qid)) end)
            pcall(function() money = AA.UnwrapNum(GetQuestLogRewardMoney(qid)) end)
            local bits = {}
            if xp and xp > 0 then bits[#bits + 1] = tostring(math.floor(xp)) .. " xp" end
            local m = moneyText(money)
            if m then bits[#bits + 1] = m end
            row.xp:SetText(table.concat(bits, "  "))

            -- The worst of the three: a Secret here made n 0, so `if r <= n`
            -- hid EVERY reward icon on EVERY row -- the Quest List said every
            -- quest paid nothing, silently.
            local n = 0
            pcall(function() n = AA.UnwrapNum(GetNumQuestLogRewards(qid)) or 0 end)
            for r = 1, 3 do
                local btn = row.rewards[r]
                if r <= n then
                    local _, tex
                    pcall(function() _, tex = GetQuestLogRewardInfo(r, qid) end)
                    local link
                    pcall(function() link = GetQuestLogItemLink("reward", r, qid) end)
                    btn._link = link
                    -- SetTexture(tex or nil) rather than a guarded write: the
                    -- write was guarded and the Show() was not, so a slot with a
                    -- readable LINK but an unreadable TEXTURE displayed whatever
                    -- texture this reused row held for a DIFFERENT quest, with
                    -- _link pointing at the new item -- icon and tooltip
                    -- disagreeing. On a first paint with no texture ever set it
                    -- was an invisible 22x22 hover target.
                    btn.tex:SetTexture(tex or nil)
                    btn:Show()
                else
                    btn._link = nil
                    btn:Hide()
                end
            end
            row.more:SetText(n > 3 and ("+" .. (n - 3)) or "")
            row:Show()
        end
    end
end

script:OnLoad(function()
    if AA.MainWindow then
        pcall(function() AA.MainWindow:RegisterPanel("Questing", Panel, true) end)
    end
    if not engine() then
        AA.Log:Warn("Questing", "AA.QuestEngine is not loaded, so questing cannot run.")
        return
    end
    AA.Log:Debug("Questing", "Loaded.")
end)

script:OnStart(function()
    local QE = engine()
    if not QE then
        AA.Log:Error("Questing", "AA.QuestEngine is missing, so there is nothing to start.")
        return
    end
    -- Named up front rather than discovered in game. The act layer is the one
    -- unproven link on this flavour and the user is about to hand it their
    -- character; saying so is cheaper than a surprise.
    -- SUPERSEDED AGAIN 2026-09-28, and DELETED rather than reworded.
    --
    -- The warning said "still UNPROVEN here are AcceptQuest and multi-quest
    -- gossip selection, so picking up a follow-up may stall at the giver". Both
    -- halves were proven on the live client today, on a step that does exactly
    -- what it said could not be done -- step 4 of 01-06 Shadowglen accepts two
    -- quests from two NPCs, and quest 458 went from never-picked-up to
    -- flaggedCompleted=true once the decider stopped reading only the first
    -- accept directive.
    --
    -- A warning that is no longer true is worse than no warning: it is four
    -- lines of alarming text at the top of every single session, it trains the
    -- reader to skip the log, and the owner read this one back as "logs in chat
    -- dont seem right lol?". Nothing replaces it -- there is no longer a caveat
    -- to make.
    local ok = pcall(function() return QE:Start() end)
    if not ok then
        AA.Log:Error("Questing", "QuestEngine:Start() raised an error, so questing is not running.")
        return
    end
    -- SAY WHICH MODE, because they behave completely differently and the old
    -- line named the wrong one. With a guide loaded the engine follows the
    -- route step by step; only without one does it work the log.
    local guide
    pcall(function()
        local R = AA.RXP
        if R and R.Available and R:Available() then
            local info = R.GuideInfo and R:GuideInfo()
            guide = info and info.name
        end
    end)
    if guide then
        AA.Log:Info("Questing", "Started, following your RestedXP guide '%s'.", guide)
    else
        AA.Log:Info("Questing", "Started. No RestedXP guide is loaded, so working the "
            .. "quests already in your log.")
    end
end)

script:OnStop(function()
    local QE = engine()
    if QE then pcall(function() QE:Stop() end) end
    AA.Log:Info("Questing", "Stopped.")
end)

script:OnUnload(function()
    -- Stop on unload too. The engine owns a C_Timer ticker and the movement
    -- actuators; a script unloaded mid-quest without this would leave both
    -- running with nothing driving them.
    local QE = engine()
    if QE then pcall(function() QE:Stop() end) end
    -- === AND TAKE THE TAB WITH US ===================================
    --
    -- OnUnload never unregistered the MainWindow panel, leaving a ghost
    -- "Questing" tab a reload cannot reclaim: SelectTab calls panel:Create once
    -- and frame:Show() thereafter, so the stale tab renders a full settings page
    -- with a live state line for a script that is not loaded -- and there is no
    -- control on it to start anything. Re-loading hits RegisterPanel's duplicate
    -- guard, which returns early, so the tab that remains belongs to the
    -- UNLOADED instance. Sixteen other script files already do this
    -- (esp/script.lua:135, fishing, gatherer, grinding, world-quests, ...).
    pcall(function() AA.MainWindow:UnregisterPanel("Questing") end)
    AA.Log:Debug("Questing", "Unloaded.")
end)

return script
