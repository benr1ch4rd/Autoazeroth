-- aa/scripts/trainer-assistant/panel.lua -- the character-window pane.
--
-- Owner, 2026-09-23: "instead of our own window, look what statistics does when
-- its clicked.. it changes the char window entirely, we should just re-use that"
-- -- and, on the button art, "can we use the class icon that is being played".
--
-- === WHY THIS IS A PANE AND NOT A WINDOW ================================
--
-- The first cut floated its own window and the owner could not find it, because
-- nothing ever opened it. The fix is not a better window: the character frame
-- already has the exact idiom we want, and it is far simpler than it looks.
--
-- MEASURED, which is what made it simple. Every mode of the character window is
-- a FULL-SIZE sibling frame, all identically placed:
--
--   PaperDollFrame    630x484  TOPLEFT->CharacterFrame 0,0  BOTTOMRIGHT 0,0
--   StatisticsFrame   630x484  (same)  <- shown when Statistics is picked
--   ReputationFrame / SkillsFrame / TokenFrame / PVPRankFrame   (same)
--
-- So "Statistics changes the char window entirely" is one frame hidden and
-- another shown at identical anchors. Ours is another of those. No re-layout,
-- no contention over CharacterFrameRightPaneHost, no reparenting.
--
-- === THE TAB ============================================================
--
--   CharacterFrameModeTabs    64x384, TOPLEFT->CharacterFrame TOPRIGHT 0,-30
--   CharacterFrameModeTab1..6 55x55, each TOPLEFT->previous BOTTOMLEFT 0,-2
--
-- Ours is a plain Button on that same 57px pitch below tab 6. It deliberately
-- does NOT clone Blizzard's tab template: those six are Frames driven by a mixin
-- (Background, Icon, CalculateTabSizeBasedOnTabArt, InitializeIconAnchoring)
-- with no OnClick at all, and depending on internals we cannot test is how a
-- button silently stops working after a patch.
--
-- ICON IS THE PLAYED CLASS, from CLASS_ICON_TCOORDS against the shared class
-- circles sheet -- measured live: WARLOCK is 0.7421875, 0.98828125, 0.25, 0.5.
-- Resolved at attach time rather than at load, because a plugin can load before
-- the unit is readable and a wrong crop is worse than a plain icon.
--
-- === ONLY THE CLASS LOGGED IN ==========================================
--
-- Owner, 2026-09-23: "we only show data for the class that is logged in ofc".
-- That is data.lua's job and it already holds: Build() reads UnitClass("player")
-- and walks only that class's table. Nothing here filters, because nothing here
-- ever sees another class's spells.
local Host, AA = ...

local TA = AA.TrainerAssistant
if not TA then return end

local Theme = AA.Theme
local Panel = {}
TA.Panel = Panel

local ROW_H = 26
local ICON = 22
local PAD = 12

-- COLUMN LAYOUT, one place. The pane is 630 wide and the scroll content 576, so
-- these are absolute x offsets from the content's left edge. Keeping them in a
-- table rather than sprinkled through _Row is what lets the header and the rows
-- agree -- a header that drifts from its column is worse than no header.
local COL = {
    icon  = 2,
    name  = 30,
    rank  = 250,
    level = 310,
    price = 380,   -- left edge; the text is LEFT aligned from here
    where = 470,
}

-- Every Blizzard mode of the character window. Ours hides when any of them
-- shows, so clicking a real tab behaves exactly as it always did.
local BLIZZ_PANES = {
    "PaperDollFrame", "StatisticsFrame", "ReputationFrame",
    "SkillsFrame", "TokenFrame", "PVPRankFrame",
}

local function fs(parent, size, colour, flags)
    local f = parent:CreateFontString(nil, "OVERLAY")
    if Theme and Theme.SetFont then Theme:SetFont(f, size, colour, flags) end
    return f
end

-- The column header, drawn once above the rows so the table reads as a table.
function Panel:_ColumnHeader(parent, y)
    local cols = {
        { COL.name,  "Spell" },
        { COL.rank,  "Rank" },
        { COL.level, "Level" },
        { COL.price, "Cost" },
        { COL.where, "Trainer" },
    }
    local made = {}
    for i = 1, #cols do
        local f = fs(parent, 10, "text_dim")
        f:SetPoint("TOPLEFT", parent, "TOPLEFT", cols[i][1], y)
        f:SetText(cols[i][2])
        made[#made + 1] = f
    end
    return made, y - 16
end

-- One row of the table: icon | spell | rank | level | cost | trainer.
function Panel:_Row(parent, y, row, dim)
    local D = TA.Data
    local r = CreateFrame("Frame", nil, parent)
    r:SetHeight(ROW_H)
    r:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, y)
    r:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, y)

    local tex = r:CreateTexture(nil, "ARTWORK")
    tex:SetSize(ICON, ICON)
    tex:SetPoint("LEFT", r, "LEFT", COL.icon, 0)
    -- Trim the stock border art so icons sit flush rather than each carrying a
    -- grey frame of its own.
    tex:SetTexCoord(0.07, 0.93, 0.07, 0.93)
    local okTex, art = pcall(function()
        return C_Spell and C_Spell.GetSpellTexture and C_Spell.GetSpellTexture(row.id)
    end)
    if okTex and art then
        tex:SetTexture(art)
    else
        -- No art: keep the space so the columns still line up.
        tex:SetColorTexture(0.12, 0.12, 0.12, 0.8)
    end

    local name = fs(r, 12, dim and "text_dim" or "text_secondary")
    name:SetPoint("LEFT", r, "LEFT", COL.name, 0)
    name:SetWidth(COL.rank - COL.name - 8)
    name:SetJustifyH("LEFT")
    name:SetText(tostring(row.name))

    local rank = fs(r, 11, "text_dim")
    rank:SetPoint("LEFT", r, "LEFT", COL.rank, 0)
    rank:SetText(tostring(row.rank or 1))

    local lvl = fs(r, 11, "gold")
    lvl:SetPoint("LEFT", r, "LEFT", COL.level, 0)
    lvl:SetText(tostring(row.level))

    local cost = fs(r, 11, row.cost and "text_secondary" or "text_dim")
    cost:SetPoint("LEFT", r, "LEFT", COL.price, 0)
    cost:SetJustifyH("LEFT")
    -- COIN ART, not letters. NO PRICE IS STILL SAID OUT LOUD and never rendered
    -- as 0 -- a zero reads as "free", which is worse than admitting we do not
    -- know.
    cost:SetText(row.cost and D:MoneyIcons(row.cost) or "|cff5a5a5a--|r")

    -- TRAINER COLUMN, HONEST AND EMPTY FOR NOW. The owner asked for trainer
    -- locations; we do not have them. The level and price come from data we
    -- hold, and inventing a location would be the one thing in this panel that
    -- could send someone across a continent for nothing. It says "--" until the
    -- extraction exists rather than guessing.
    local where = fs(r, 10, "text_dim")
    where:SetPoint("LEFT", r, "LEFT", COL.where, 0)
    where:SetWidth(100)
    where:SetJustifyH("LEFT")
    where:SetText(row.trainer or "|cff5a5a5a--|r")

    -- Alternating row tint, so a long list stays readable.
    if row._alt then
        local zebra = r:CreateTexture(nil, "BACKGROUND")
        zebra:SetAllPoints(r)
        zebra:SetColorTexture(1, 1, 1, 0.025)
    end

    -- THE SPELL'S OWN TOOLTIP. SetSpellByID is present on this client
    -- (measured), so the game supplies rank, cost, cast time and description --
    -- all correct for THIS build, which is more than our 1.12 price table can
    -- promise. Where the two disagree, the tooltip is right.
    r:EnableMouse(true)
    r:SetScript("OnEnter", function(self)
        if not (GameTooltip and GameTooltip.SetSpellByID) then return end
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        local okTip = pcall(function() GameTooltip:SetSpellByID(row.id) end)
        if not okTip then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:AddLine(tostring(row.name))
        end
        GameTooltip:Show()
    end)
    r:SetScript("OnLeave", function()
        if GameTooltip then GameTooltip:Hide() end
    end)

    -- The frame comes back so Refresh can tear it down. An earlier cut returned
    -- only the y and appended the scroll child instead, which would have
    -- unparented the container itself on the second refresh.
    return r, y - ROW_H
end

function Panel:_Header(parent, y, text)
    local h = Theme and Theme.SectionHeader and Theme:SectionHeader(parent, text, "gold")
    if h then
        h:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, y)
        return y - 24
    end
    local f = fs(parent, 13, "gold")
    f:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, y)
    f:SetText(text)
    return y - 22
end

function Panel:Refresh()
    local content = self._content
    if not content then return end

    -- Frames cannot be destroyed in WoW, so the last build is hidden and
    -- abandoned. EACH STEP IS GUARDED because _kids holds two different kinds
    -- of thing -- Frames and FontStrings -- which do not support the same
    -- methods; a throw here would abort Refresh half-drawn.
    for i = 1, #(self._kids or {}) do
        local kid = self._kids[i]
        if kid then
            pcall(function() kid:Hide() end)
            pcall(function() kid:ClearAllPoints() end)
        end
    end
    self._kids = {}

    local D = TA.Data
    local y = 0

    if not D:Available() then
        local f = fs(content, 12, "text_dim")
        f:SetPoint("TOPLEFT", content, "TOPLEFT", 0, y)
        f:SetWidth(560); f:SetJustifyH("LEFT"); f:SetWordWrap(true)
        f:SetText("No class spell data for this flavour, so there is nothing to "
            .. "advise on. That is a missing data file, not an empty trainer.")
        self._kids[#self._kids + 1] = f
        content:SetHeight(60)
        return
    end

    local ready, soon, knownCount, unreadable = D:Build(10)

    local note = fs(content, 10, "text_dim")
    note:SetPoint("TOPLEFT", content, "TOPLEFT", 0, y)
    note:SetWidth(560); note:SetJustifyH("LEFT"); note:SetWordWrap(true)
    note:SetText("Levels come from this client. |cffd9a441Prices are 1.12 vanilla|r "
        .. "and may differ here -- treat them as a guide.")
    self._kids[#self._kids + 1] = note
    y = y - 26

    if unreadable then
        local w = fs(content, 11, "red")
        w:SetPoint("TOPLEFT", content, "TOPLEFT", 0, y)
        w:SetText("Could not read your spellbook -- this list may be wrong.")
        self._kids[#self._kids + 1] = w
        y = y - 20
    end

    y = self:_Header(content, y,
        ("Train now  (%s, level %s)"):format(tostring(D:Class() or "?"),
                                             tostring(D:Level() or "?")))

    if #ready > 0 and AA.Trainer and AA.Trainer.NearestClassTrainer then
        -- Where to go: the nearest trainer of this class (classic_beta's list or
        -- the guide's own). Silent when there is no answer.
        local at
        pcall(function() at = AA.Trainer.NearestClassTrainer() end)
        if type(at) == "table" and at.name then
            local w = fs(content, 11, "text_dim")
            w:SetPoint("TOPLEFT", content, "TOPLEFT", 2, y)
            w:SetText(("Nearest trainer: %s, about %d yd%s"):format(tostring(at.name),
                tonumber(at.d) or 0, at.source == "claim" and " (listed, not confirmed)" or ""))
            self._kids[#self._kids + 1] = w
            y = y - 18
        end
    end

    if #ready == 0 then
        local f = fs(content, 11, "green")
        f:SetPoint("TOPLEFT", content, "TOPLEFT", 2, y)
        f:SetText("Nothing waiting -- you are up to date.")
        self._kids[#self._kids + 1] = f
        y = y - 24
    else
        local sum, missing = D:Total(ready)
        local t = fs(content, 11, "text_secondary")
        t:SetPoint("TOPLEFT", content, "TOPLEFT", 2, y)
        local have = D:Money_Have()
        local txt = ("%d to train, about %s"):format(#ready, D:Money(sum) or "?")
        if missing > 0 then txt = txt .. (" (+%d with no price)"):format(missing) end
        if have and have < sum then
            txt = txt .. "  |cffd04040-- more than you are carrying|r"
        end
        t:SetText(txt)
        self._kids[#self._kids + 1] = t
        y = y - 22
        local hdr
        hdr, y = self:_ColumnHeader(content, y)
        for i = 1, #hdr do self._kids[#self._kids + 1] = hdr[i] end
        for i = 1, #ready do
            ready[i]._alt = (i % 2 == 0)
            local frame
            frame, y = self:_Row(content, y, ready[i], false)
            self._kids[#self._kids + 1] = frame
        end
    end

    y = y - 8
    y = self:_Header(content, y, "Coming up  (next 10 levels)")
    if #soon == 0 then
        local f = fs(content, 11, "text_dim")
        f:SetPoint("TOPLEFT", content, "TOPLEFT", 2, y)
        f:SetText("Nothing in the next ten levels.")
        self._kids[#self._kids + 1] = f
        y = y - 24
    else
        local hdr2
        hdr2, y = self:_ColumnHeader(content, y)
        for i = 1, #hdr2 do self._kids[#self._kids + 1] = hdr2[i] end
        for i = 1, #soon do
            soon[i]._alt = (i % 2 == 0)
            local frame
            frame, y = self:_Row(content, y, soon[i], true)
            self._kids[#self._kids + 1] = frame
        end
    end

    y = y - 8
    local k = fs(content, 10, "text_dim")
    k:SetPoint("TOPLEFT", content, "TOPLEFT", 2, y)
    k:SetText(("%d rank(s) already trained."):format(knownCount))
    self._kids[#self._kids + 1] = k
    y = y - 24

    content:SetHeight(math.max(60, -y))
end

-- Hide every Blizzard mode. This is exactly what picking one of theirs does to
-- the others; ours is just another mode.
local function hideBlizzPanes()
    for i = 1, #BLIZZ_PANES do
        local f = AA.Host[BLIZZ_PANES[i]]
        if f and f:IsShown() then pcall(function() f:Hide() end) end
    end
end

-- The character window's own title FontString, or nil.
local function titleFS()
    local cf = CharacterFrame
    if cf and cf.GetTitleText then
        local ok, fsw = pcall(function() return cf:GetTitleText() end)
        if ok and fsw then return fsw end
    end
    return CharacterFrameTitleText
end

function Panel:Show()
    if not self.pane then return end
    hideBlizzPanes()

    -- TAKE OVER THE WINDOW TITLE, remembering what was there. The stock text is
    -- the character's name ("Bigger Bolts" when this was written), and putting
    -- it back on hide matters more than setting it does -- a character window
    -- permanently titled after a plugin is a bug report.
    local fsw = titleFS()
    if fsw and fsw.SetText then
        if self._prevTitle == nil then
            self._prevTitle = (fsw.GetText and fsw:GetText()) or false
        end
        pcall(function() fsw:SetText("Trainer Assistant") end)
    end

    -- The right-pane collapse arrow belongs to the paper-doll layout and does
    -- nothing for us; leaving it floating over our list is the "collapsable tab
    -- on the window" the owner asked to lose.
    local tog = CharacterFrameRightPaneToggleButton
    if tog and tog:IsShown() then
        self._togHidden = true
        pcall(function() tog:Hide() end)
    end

    -- ONE PANE, NOT TWO. The split look is not ours: CharacterFrameLeftPaneHost
    -- (398x464) and CharacterFrameRightPaneHost (232x464) are both still drawn
    -- behind us, and their frame art is the divide down the middle. Hiding both
    -- while we are up merges the window into a single surface -- owner,
    -- 2026-09-23: "make it all one size (merge the larger into the smaller)".
    --
    -- Tracked so _Restore puts back exactly what it took, and no more: hiding a
    -- host that was already hidden and then showing it would be us deciding the
    -- paper doll's layout on its behalf.
    self._hostsHidden = {}
    for _, hn in ipairs({ "CharacterFrameLeftPaneHost", "CharacterFrameRightPaneHost" }) do
        local h = AA.Host[hn]
        if h and h:IsShown() then
            self._hostsHidden[#self._hostsHidden + 1] = h
            pcall(function() h:Hide() end)
        end
    end

    self.pane:Show()
    self:Refresh()
end

function Panel:Hide()
    if self.pane then self.pane:Hide() end
    self:_Restore()
end

-- Put back everything Show borrowed. Called from Hide AND from the pane's own
-- OnHide, so a Blizzard tab click restores the title too -- that path never
-- goes through Hide().
function Panel:_Restore()
    local fsw = titleFS()
    if fsw and fsw.SetText and self._prevTitle ~= nil then
        if self._prevTitle then pcall(function() fsw:SetText(self._prevTitle) end) end
        self._prevTitle = nil
    end
    if self._togHidden then
        local tog = CharacterFrameRightPaneToggleButton
        if tog then pcall(function() tog:Show() end) end
        self._togHidden = nil
    end
    if self._hostsHidden then
        for i = 1, #self._hostsHidden do
            local h = self._hostsHidden[i]
            if h then pcall(function() h:Show() end) end
        end
        self._hostsHidden = nil
    end
end

function Panel:Toggle()
    if not self.pane then return end
    if self.pane:IsShown() then
        -- Back to the character sheet is the only sensible "off": leaving the
        -- window with no mode showing at all would look broken.
        self.pane:Hide()
        local pd = PaperDollFrame
        if pd then pcall(function() pd:Show() end) end
    else
        self:Show()
    end
end

-- Build the pane and the tab. Returns true once attached.
local function attach(self)
    local cf = CharacterFrame
    local last = CharacterFrameModeTab6 or CharacterFrameModeTab5
    local strip = CharacterFrameModeTabs
    if not (cf and last and strip) then return false end
    if self.pane then return true end

    -- === THE PANE, placed exactly like Blizzard's own ===================
    -- BackdropTemplate because this pane now has to paint its OWN background.
    --
    -- Hiding the two pane hosts to merge the split ALSO removed the window's
    -- backdrop -- they were drawing it. The result was a transparent panel with
    -- the world showing through and text that could barely be read (owner,
    -- 2026-09-23: "the texture background has gone lol! i can barely see!").
    -- One merged surface still needs a surface.
    local pane = CreateFrame("Frame", nil, cf, "BackdropTemplate")
    pane:SetPoint("TOPLEFT", cf, "TOPLEFT", 0, 0)
    pane:SetPoint("BOTTOMRIGHT", cf, "BOTTOMRIGHT", 0, 0)
    pcall(function()
        pane:SetBackdrop({
            bgFile = "Interface\\Buttons\\WHITE8x8",
            edgeFile = "Interface\\Buttons\\WHITE8x8",
            edgeSize = 1,
            insets = { left = 0, right = 0, top = 0, bottom = 0 },
        })
        -- bg_deep is the palette's only opaque surface, which is exactly what a
        -- full-window pane needs; the inset keeps it clear of the frame's own
        -- title bar and border art.
        if Theme and Theme.c then
            pane:SetBackdropColor(Theme.c("bg_deep"))
            pane:SetBackdropBorderColor(Theme.c("gold_dim"))
        else
            pane:SetBackdropColor(0.05, 0.05, 0.06, 0.97)
            pane:SetBackdropBorderColor(0.55, 0.45, 0.20, 0.7)
        end
    end)
    pane:Hide()
    -- Restore on ANY hide, not just ours: clicking a Blizzard tab hides us
    -- through their OnShow hook below, which never calls Panel:Hide().
    pane:SetScript("OnHide", function() Panel:_Restore() end)
    self.pane = pane

    -- NO TITLE OF OUR OWN. The character window already has one, and it is
    -- what Statistics retitles -- so we take it over the same way rather than
    -- printing a second heading two lines below the first (owner, 2026-09-23:
    -- "move the title Trainer Assistant and give the parent window that title,
    -- replace statistics").
    local body = CreateFrame("Frame", nil, pane)
    body:SetPoint("TOPLEFT", pane, "TOPLEFT", PAD + 4, -(PAD + 18))
    body:SetPoint("BOTTOMRIGHT", pane, "BOTTOMRIGHT", -(PAD + 4), PAD + 8)

    if Theme and Theme.CreateScrollFrame then
        local scroll, content = Theme:CreateScrollFrame(body)
        self._scroll, self._content = scroll, content
        content:SetWidth(576)
    else
        self._content = body
    end

    -- ANY BLIZZARD MODE SHOWING MEANS OURS MUST GO. Hooked rather than polled,
    -- so clicking a real tab restores stock behaviour with no timer involved.
    for i = 1, #BLIZZ_PANES do
        local f = AA.Host[BLIZZ_PANES[i]]
        if f and f.HookScript then
            f:HookScript("OnShow", function()
                if Panel.pane and Panel.pane:IsShown() then Panel.pane:Hide() end
            end)
        end
    end

    -- === THE TAB ========================================================
    local b = CreateFrame("Button", nil, strip)
    b:SetSize(55, 55)
    b:SetPoint("TOPLEFT", last, "BOTTOMLEFT", 0, -2)

    -- THE REAL TAB, ATLAS BY ATLAS.
    --
    -- Two earlier attempts looked like "a yellow square with a warlock icon"
    -- because GetTexture() on those regions returns the SHEET (8124217), not the
    -- piece -- they are set with SetAtlas, and painting the sheet draws the whole
    -- atlas. GetAtlas() gives the actual names, read live off tab 6:
    --
    --   common-sidetab            BACKGROUND
    --   common-sidetab-mask       MaskTexture   <- the round crop on the icon
    --   common-sidetab-selected   OVERLAY x2    (the second sits at alpha 0)
    --   common-sidetab-hover      HIGHLIGHT
    --
    -- The MASK is the piece that actually made it look wrong: without it the
    -- class icon is a hard square sitting on a round frame. Blizzard's own icon
    -- is 49x49 at CENTER -4,0, so ours matches that too.
    local function atlasOf(region, fallback)
        local a
        pcall(function() a = region and region.GetAtlas and region:GetAtlas() end)
        return (type(a) == "string" and a ~= "" and a) or fallback
    end
    local srcRegions = { (last and last.GetRegions) and last:GetRegions() }
    local A_BG   = atlasOf(srcRegions[1], "common-sidetab")
    local A_MASK = atlasOf(srcRegions[3], "common-sidetab-mask")
    local A_HOVER = atlasOf(srcRegions[6], "common-sidetab-hover")

    local bg = b:CreateTexture(nil, "BACKGROUND")
    bg:SetSize(55, 59)
    bg:SetPoint("CENTER", b, "CENTER", 0, 0)
    pcall(function() bg:SetAtlas(A_BG) end)

    local icon = b:CreateTexture(nil, "ARTWORK")
    icon:SetSize(49, 49)
    icon:SetPoint("CENTER", b, "CENTER", -4, 0)

    -- THE PLAYED CLASS. Resolved here, not at file load: a plugin can load
    -- before the unit is readable, and a wrong crop is worse than a plain icon.
    --
    -- THIS BLOCK WENT MISSING ONCE. The atlas rewrite replaced a range that
    -- happened to contain it, the file still compiled, and the tab rendered as
    -- an empty frame -- GetTexture() on the icon read nil, which is what found
    -- it. Deleting code by accident is invisible to a compiler; only the live
    -- read caught it.
    local cls
    pcall(function() cls = select(2, UnitClass("player")) end)
    if AA.Unwrap then cls = AA.Unwrap(cls) end
    local coords = type(cls) == "string" and CLASS_ICON_TCOORDS
        and CLASS_ICON_TCOORDS[cls]
    if coords then
        icon:SetTexture("Interface\\TargetingFrame\\UI-Classes-Circles")
        icon:SetTexCoord(coords[1], coords[2], coords[3], coords[4])
    else
        icon:SetTexture(136053)
        icon:SetTexCoord(0.031, 0.969, 0.031, 0.969)
    end

    -- The mask is created AFTER the icon and applied to it, which is the only
    -- order that works: AddMaskTexture needs both to exist.
    local mask = b:CreateMaskTexture()
    mask:SetSize(55, 59)
    mask:SetPoint("CENTER", b, "CENTER", 0, 0)
    pcall(function() mask:SetAtlas(A_MASK) end)
    pcall(function() icon:AddMaskTexture(mask) end)

    local hl = b:CreateTexture(nil, "HIGHLIGHT")
    hl:SetSize(55, 59)
    hl:SetPoint("CENTER", b, "CENTER", 0, 0)
    pcall(function() hl:SetAtlas(A_HOVER) end)

    b:SetScript("OnEnter", function(btn)
        if not GameTooltip then return end
        GameTooltip:SetOwner(btn, "ANCHOR_RIGHT")
        GameTooltip:AddLine("Trainer Assistant")
        GameTooltip:AddLine("What you can train now, and what it costs.",
            0.8, 0.8, 0.8, true)
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
    b:SetScript("OnClick", function() Panel:Toggle() end)
    self._tab = b

    return true
end

function Panel:Init()
    if self._inited then return end
    self._inited = true
    self._kids = {}

    -- ADDON_LOADED is here for the TAB, not the data: CharacterFrame may not
    -- exist yet when a plugin loads, and a tab attached to nothing is exactly
    -- the silent failure this panel was reported for in the first place.
    -- EVERY NAME HERE WAS TESTED AGAINST THIS CLIENT, one at a time.
    --
    -- LEARNED_SPELL_IN_TAB DOES NOT EXIST ON 1.60 and RegisterEvent does not
    -- return false for an unknown event -- it THROWS:
    --
    --     Frame:RegisterEvent(): Attempt to register unknown event
    --     "LEARNED_SPELL_IN_TAB"
    --
    -- which aborted Init before attach() ever ran, so the tab never appeared
    -- and the pcall around Init swallowed the reason. A retail event name taken
    -- on trust cost the entire feature and looked like a layout bug.
    --
    -- Registered ONE AT A TIME through pcall so a future rename can only cost
    -- its own refresh trigger, never the whole panel.
    local ev = CreateFrame("Frame")
    for _, e in ipairs({
        "PLAYER_LEVEL_UP",            -- new ranks become available
        "LEARNED_SPELL_IN_SKILL_LINE", -- the 1.60 spelling of "you learned one"
        "SPELLS_CHANGED",             -- belt and braces for the same thing
        "PLAYER_ENTERING_WORLD",
        "ADDON_LOADED",               -- for the TAB, not the data: see below
        "TRAINER_SHOW",               -- standing at a trainer is the moment it matters
    }) do
        pcall(function() ev:RegisterEvent(e) end)
    end
    ev:SetScript("OnEvent", function()
        pcall(function() attach(Panel) end)
        if Panel.pane and Panel.pane:IsShown() then
            pcall(function() Panel:Refresh() end)
        end
    end)
    self._ev = ev

    -- Try immediately too: after a reload the character frame usually already
    -- exists, and waiting for an event would leave the tab missing until one
    -- happened to fire.
    pcall(function() attach(self) end)
end

function Panel:Shutdown()
    if self.pane then self.pane:Hide() end
    if self._tab then self._tab:Hide() end
end

return Panel
