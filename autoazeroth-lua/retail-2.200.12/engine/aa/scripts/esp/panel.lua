-- aa/scripts/esp/panel.lua -- the ESP tab in the AA main window.
--
-- A TAB, NOT A FLOATING WINDOW. The first cut of trainer-assistant floated its
-- own window and the owner could not find it, because nothing ever opened it
-- (see that file's header). AA.MainWindow:RegisterPanel puts this where every
-- other script's settings already are.
--
-- === A LIST, NOT A SEARCH BOX ===========================================
--
-- Owner, 2026-09-25: "can we make it a add to list instead of search for, then
-- users can expand their own list". See list.lua for what a list carries that
-- a comma-separated string cannot.
--
-- === ONE SCROLL, AROUND THE WHOLE PAGE ==================================
--
-- Owner, same day: "ESP settings are not all in the content panel, make it
-- scrollable and ensure it fits on the content panel lol."
--
-- The first cut scrolled only the LIST and anchored everything else to the tab,
-- so the appearance sliders, the nine category ticks and the import box all ran
-- off the bottom with no way to reach them.
--
-- The whole page scrolls now and the list does NOT scroll independently.
-- Nesting a scroll inside a scroll is worse than either: the wheel becomes
-- ambiguous the moment the cursor is over the inner one, and the inner view
-- hides its own overflow while the outer one reports the page as complete. So
-- the list simply grows and the page carries it.
--
-- === THE ROW POOL =======================================================
--
-- Rows are built once and REUSED. Refresh runs at 1Hz while this tab is
-- visible, and a Refresh that destroys and recreates frames leaks them -- WoW
-- has no widget destructor, so a discarded frame lives until /reload and keeps
-- its scripts.
local Host, AA = ...

local ESP = AA.ESP
if not ESP then return end

local Panel = {}
ESP.Panel = Panel

local CFG = "esp."
local ROW_H = 22
local PAD = 14

local function get(key, default)
    if not AA.Config then return default end
    local v = AA.Config:Get(CFG .. key, default)
    if v == nil then return default end
    return v
end

local function set(key, value)
    if AA.Config then AA.Config:Set(CFG .. key, value) end
end

-- Transient, so a message about the last action does not outlive the session or
-- land in the profile. Set by the buttons, read by Refresh.
local function say(self, msg, bad)
    self._msg = msg and ((bad and "|cffd04040" or "|cff7fd97f") .. msg .. "|r") or nil
    self._msgAt = GetTime()
end

function Panel:Create(parent)
    local UI = AA.UI
    local List = ESP.List
    local Cats = ESP.Categories
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints()

    -- THE PAGE. CreateScrollFrame anchors itself TOPLEFT..BOTTOMRIGHT of its
    -- parent, which is exactly right here -- the viewport IS the tab.
    local page, body, setPageHeight = UI.ScrollFrame(f)
    self._page, self._body, self._setPageHeight = page, body, setPageHeight

    local head = UI.Heading(body, { label = "ESP" })
    head:SetPoint("TOPLEFT", body, "TOPLEFT", PAD, -PAD)

    local master = UI.Checkbox(body, {
        label    = "Draw the overlay",
        value    = get("enabled", false) == true,
        tooltip  = "Master switch. This is a utility overlay, so it works with "
                .. "the bot stopped -- it does not care whether AA is running.",
        onChange = function(v) set("enabled", v and true or false) end,
    })
    master:SetPoint("TOPLEFT", head, "BOTTOMLEFT", 0, -8)
    self._master = master

    local blurb = UI.Label(body, {
        label = "Only what is on your list is drawn. The ticks below are a quick "
             .. "way to mute whole slices of it -- untick Players and your player "
             .. "entries stop showing without being deleted.",
        width = 400,
    })
    blurb:SetPoint("TOPLEFT", master, "BOTTOMLEFT", 0, -10)

    -- === ADD ============================================================

    local addLabel = UI.Label(body, { label = "Add to the list", color = "text_dim", wrap = false })
    addLabel:SetPoint("TOPLEFT", blurb, "BOTTOMLEFT", 0, -12)

    local box = UI.Input(body, {
        width     = 230,
        value     = "",
        maxLength = 100,
        tooltip   = "A name, or part of one -- \"boar\" matches \"Young Boar\". "
                 .. "Type a NUMBER to watch an exact object id instead.\n\n"
                 .. "Matching is case-insensitive and plain text, so a bracket "
                 .. "or a dash in a name is searched for, not read as a pattern.",
    })
    box:SetPoint("TOPLEFT", addLabel, "BOTTOMLEFT", 0, -4)
    self._box = box

    local function addFromBox()
        local txt = tostring(box:GetText() or ""):match("^%s*(.-)%s*$")
        if txt == "" then return end
        -- A bare number is an ID, anything else a name substring. Guessing
        -- rather than asking is safe because the two cannot collide: no object
        -- is named "1860".
        local asId = tonumber(txt)
        local ok, why = List:Add(asId and { id = asId, label = "id " .. txt }
                                       or { match = txt })
        if ok then box:SetText(""); say(self, "added " .. txt)
        else say(self, tostring(why), true) end
        self:Refresh()
    end

    -- HookScript, NOT SetScript. UI.Input already owns OnEnterPressed -- it
    -- commits the value and calls ClearFocus -- and replacing that handler
    -- leaves the box focused with the keyboard captured after every add.
    box:HookScript("OnEnterPressed", addFromBox)

    local addBtn = UI.Button(body, { label = "Add", width = 56, onClick = addFromBox })
    addBtn:SetPoint("LEFT", box, "RIGHT", 8, 0)

    local clearBtn = UI.Button(body, {
        label = "Clear all", width = 74,
        onClick = function() List:Clear(); say(self, "list cleared"); self:Refresh() end,
    })
    clearBtn:SetPoint("LEFT", addBtn, "RIGHT", 6, 0)

    -- === THE LIST =======================================================
    --
    -- A plain frame, not a scroll. Its height is recomputed each Refresh and
    -- everything below is anchored to it, so the page grows with the list.
    local listHolder = CreateFrame("Frame", nil, body)
    listHolder:SetPoint("TOPLEFT", box, "BOTTOMLEFT", 0, -10)
    listHolder:SetPoint("RIGHT", body, "RIGHT", -PAD, 0)
    listHolder:SetHeight(ROW_H)
    self._listHolder = listHolder
    self._rows = {}

    -- Shown in place of the rows when there is nothing listed, so an empty area
    -- is never mistaken for a broken one.
    local empty = UI.Label(body, {
        label = "Nothing on the list yet.", color = "text_dim", wrap = false,
    })
    empty:SetPoint("TOPLEFT", listHolder, "TOPLEFT", 2, -3)
    self._empty = empty

    -- === APPEARANCE =====================================================
    --
    -- Both were hardcoded (0.9 radius, 2px). The owner's screenshot of a
    -- 73-yard marker showed why that cannot be one number: four pixels across,
    -- which reads as "rough" when the real problem is that there are not enough
    -- pixels for the texture's own soft edge to do anything with.
    local look = UI.Heading(body, { label = "Appearance", size = 11 })
    look:SetPoint("TOPLEFT", listHolder, "BOTTOMLEFT", 0, -14)

    local sizeS = UI.Slider(body, {
        label   = "Circle size (yards)",
        min     = 0.5, max = 8, step = 0.5,
        value   = tonumber(get("marker_size", 2.0)) or 2.0,
        tooltip = "The ground circle's world radius. 2 is about a character's "
               .. "footprint. Raise it for things you are tracking a long way "
               .. "off -- a circle only looks smooth if there are enough pixels "
               .. "of it to smooth.",
        onChange = function(v) set("marker_size", v) end,
    })
    sizeS:SetPoint("TOPLEFT", look, "BOTTOMLEFT", 0, -8)
    sizeS:SetPoint("RIGHT", body, "RIGHT", -PAD, 0)
    self._size = sizeS

    local widthS = UI.Slider(body, {
        label   = "Line width",
        min     = 1, max = 8, step = 1,
        value   = tonumber(get("line_width", 2)) or 2,
        tooltip = "Thickness of the line from you to each match.",
        onChange = function(v) set("line_width", v) end,
    })
    widthS:SetPoint("TOPLEFT", sizeS, "BOTTOMLEFT", 0, -16)
    widthS:SetPoint("RIGHT", body, "RIGHT", -PAD, 0)

    local rangeS = UI.Slider(body, {
        label   = "Max range (yards)",
        min     = 10, max = 250, step = 10,
        value   = tonumber(get("range", 100)) or 100,
        tooltip = "Matches further away than this are ignored. The object "
               .. "manager only holds what the client has streamed in, so a "
               .. "larger number cannot promise range the client does not have.",
        onChange = function(v) set("range", v) end,
    })
    rangeS:SetPoint("TOPLEFT", widthS, "BOTTOMLEFT", 0, -16)
    rangeS:SetPoint("RIGHT", body, "RIGHT", -PAD, 0)

    local capS = UI.Slider(body, {
        label   = "Max drawn",
        min     = 5, max = 100, step = 5,
        value   = tonumber(get("max_draw", 40)) or 40,
        tooltip = "Nearest matches are kept, the rest dropped -- 200 lines from "
               .. "one character is neither readable nor cheap.",
        onChange = function(v) set("max_draw", v) end,
    })
    capS:SetPoint("TOPLEFT", rangeS, "BOTTOMLEFT", 0, -16)
    capS:SetPoint("RIGHT", body, "RIGHT", -PAD, 0)

    -- === CATEGORIES =====================================================

    local who = UI.Heading(body, { label = "Show from my list", size = 11 })
    who:SetPoint("TOPLEFT", capS, "BOTTOMLEFT", 0, -18)

    -- TWO COLUMNS. Every checkbox anchors to `who` with a computed offset
    -- rather than to the previous one -- a chain of relative anchors across two
    -- columns is how layouts end up depending on iteration order.
    self._cats = {}
    local COL_W, ROW_GAP = 185, 22
    for i = 1, #Cats.ALL do
        local cat = Cats.ALL[i]
        local key = Cats:SettingKey(cat.key)
        local cb = UI.Checkbox(body, {
            label    = cat.label,
            value    = get(key, Cats:Default(cat.key)) == true,
            tooltip  = cat.tooltip,
            onChange = function(v) set(key, v and true or false) end,
        })
        local col = (i - 1) % 2
        local row = math.floor((i - 1) / 2)
        cb:SetPoint("TOPLEFT", who, "BOTTOMLEFT", col * COL_W, -8 - (row * ROW_GAP))
        self._cats[#self._cats + 1] = { key = key, cb = cb, def = Cats:Default(cat.key) }
    end
    -- An invisible spacer marking the bottom of the grid, so what follows does
    -- not have to know which checkbox happened to be last.
    local catsEnd = CreateFrame("Frame", nil, body)
    catsEnd:SetSize(1, 1)
    catsEnd:SetPoint("TOPLEFT", who, "BOTTOMLEFT", 0,
        -8 - (math.ceil(#Cats.ALL / 2) * ROW_GAP))

    -- === IMPORT / EXPORT ================================================

    local ioHead = UI.Heading(body, { label = "Import / export (JSON)", size = 11 })
    ioHead:SetPoint("TOPLEFT", catsEnd, "BOTTOMLEFT", 0, -14)

    local jsonBox = UI.Input(body, {
        width     = 290,
        value     = "",
        maxLength = 4000,
        tooltip   = "Paste a JSON list and press Import.\n\n"
                 .. "[{\"id\":1860,\"label\":\"Thograth\"},{\"match\":\"boar\"}]\n\n"
                 .. "A bare array of strings works too: [\"boar\",\"chest\"].\n"
                 .. "Export writes your current list here to copy out.",
    })
    jsonBox:SetPoint("TOPLEFT", ioHead, "BOTTOMLEFT", 0, -6)
    self._json = jsonBox

    local impBtn = UI.Button(body, {
        label = "Import", width = 66,
        onClick = function()
            local ok, msg = List:Import(jsonBox:GetText(), false)
            say(self, msg, not ok)
            self:Refresh()
        end,
    })
    impBtn:SetPoint("LEFT", jsonBox, "RIGHT", 8, 0)

    local expBtn = UI.Button(body, {
        label = "Export", width = 66,
        onClick = function()
            local s = List:Export()
            if s then
                jsonBox:SetText(s)
                say(self, "exported " .. List:Count() .. " entr(ies)")
            else
                say(self, "could not encode the list", true)
            end
            self:Refresh()
        end,
    })
    expBtn:SetPoint("LEFT", impBtn, "RIGHT", 6, 0)

    -- The status line tells "nothing matches" apart from "the overlay is not
    -- drawing". Those look identical on screen and have different fixes.
    self._status = UI.Label(body, { label = "", color = "text_dim", width = 400 })
    self._status:SetPoint("TOPLEFT", jsonBox, "BOTTOMLEFT", 0, -14)
    self._bottom = self._status

    -- SELF-DRIVEN, 1Hz. MainWindow:SelectTab calls Create once and Show after
    -- that; it never calls Refresh. OnUpdate on a hidden frame does not fire,
    -- so this costs nothing while another tab is selected.
    f._acc = 0
    f:SetScript("OnUpdate", function(self2, elapsed)
        self2._acc = (self2._acc or 0) + (elapsed or 0)
        if self2._acc < 1.0 then return end
        self2._acc = 0
        pcall(function() Panel:Refresh() end)
    end)

    self.frame = f
    self:Refresh()
    return f
end

-- === ROWS ===============================================================
--
-- One row per watch entry: a mute tick, the label, what it matches on, and a
-- remove button. Built once into the pool and re-pointed on every Refresh.
function Panel:_row(i)
    local r = self._rows[i]
    if r then return r end
    local UI = AA.UI
    local List = ESP.List
    local f = CreateFrame("Frame", nil, self._listHolder)
    f:SetHeight(ROW_H)
    f:SetPoint("LEFT", self._listHolder, "LEFT", 0, 0)
    f:SetPoint("RIGHT", self._listHolder, "RIGHT", 0, 0)

    local tick = UI.Checkbox(f, {
        label   = "",
        value   = true,
        tooltip = "Untick to mute this entry without deleting it.",
        onChange = function()
            -- The INDEX is read at click time, not captured: rows are reused,
            -- and a captured index would mute whatever entry later landed in
            -- this row.
            if f._index then List:ToggleAt(f._index) end
            Panel:Refresh()
        end,
    })
    tick:SetPoint("LEFT", f, "LEFT", 2, 0)

    local label = UI.Label(f, { label = "", wrap = false })
    label:SetPoint("LEFT", tick, "RIGHT", 4, 0)
    label:SetWidth(180)

    local kind = UI.Label(f, { label = "", color = "text_dim", wrap = false })
    kind:SetPoint("LEFT", label, "RIGHT", 6, 0)

    local del = UI.Button(f, {
        label = "X", width = 24,
        onClick = function()
            if f._index then List:RemoveAt(f._index) end
            Panel:Refresh()
        end,
    })
    del:SetPoint("RIGHT", f, "RIGHT", -4, 0)

    r = { frame = f, tick = tick, label = label, kind = kind, del = del }
    self._rows[i] = r
    return r
end

-- Once a second while this tab is the visible one.
function Panel:Refresh()
    if not self.frame then return end
    local List, Cats = ESP.List, ESP.Categories
    if not (List and Cats) then return end

    -- The scroll child starts 1px wide; without a real width every RIGHT anchor
    -- inside it collapses and the sliders render as slivers.
    if self._body and self._page then
        local w = self._page:GetWidth()
        if w and w > 1 then self._body:SetWidth(w) end
    end

    if self._master then self._master:SetChecked(get("enabled", false) == true) end
    for i = 1, #self._cats do
        local cc = self._cats[i]
        -- The DECLARED default, not `true`: reading a never-set category with a
        -- blanket true painted every box ticked on first open while the scan
        -- correctly treated most of them as off.
        cc.cb:SetChecked(get(cc.key, cc.def) == true)
    end

    -- Rows.
    local all = List:All()
    local y = 0
    for i = 1, #all do
        local e = all[i]
        local r = self:_row(i)
        r.frame._index = i
        r.frame:ClearAllPoints()
        r.frame:SetPoint("TOPLEFT", self._listHolder, "TOPLEFT", 0, -y)
        r.frame:SetPoint("RIGHT", self._listHolder, "RIGHT", 0, 0)
        r.tick:SetChecked(e.enabled ~= false)
        r.label:SetText(tostring(e.label or e.match or e.id or "?"))
        r.kind:SetText(e.id and ("id " .. tostring(e.id)) or "name contains")
        r.frame:Show()
        y = y + ROW_H
    end
    for i = #all + 1, #self._rows do self._rows[i].frame:Hide() end
    if self._empty then
        if #all == 0 then self._empty:Show() else self._empty:Hide() end
    end
    -- The holder keeps a row's worth of height when empty so the "Nothing on
    -- the list yet" line has somewhere to sit and the layout does not jump.
    if self._listHolder then self._listHolder:SetHeight(math.max(y, ROW_H)) end

    -- THE PAGE HEIGHT, MEASURED rather than summed. Adding up every gap by hand
    -- is a number that goes stale the first time a control moves; asking the
    -- bottom widget where it actually ended up cannot.
    if self._setPageHeight and self._bottom and self._body then
        local top = self._body:GetTop()
        local bottom = self._bottom:GetBottom()
        if top and bottom and top > bottom then
            self._setPageHeight((top - bottom) + PAD * 2)
        end
    end

    if not self._status then return end

    -- A message from the last button press wins for four seconds, because it is
    -- the answer to the thing the user just did.
    if self._msg and (GetTime() - (self._msgAt or 0)) < 4 then
        self._status:SetText(self._msg)
        return
    end

    local Core = ESP.Core
    if not Core then
        self._status:SetText("|cffd04040core.lua did not load -- nothing is drawing.|r")
        return
    end

    local Draw = AA.Navigation and AA.Navigation.Draw
    if not (Draw and Draw.backend) then
        self._status:SetText("|cffd04040No draw backend -- nothing can be drawn.|r")
        return
    end

    if get("enabled", false) ~= true then
        self._status:SetText("Overlay is off.")
        return
    end

    local matched, drawn, watch = Core:Status()
    local txt
    if watch == 0 then
        txt = "Watch list is empty -- nothing will be drawn. Add something above, "
            .. "or use the Objects window's + button. (Area Triggers and Missiles "
            .. "have no names, so their ticks show them all.)"
    else
        txt = string.format("%d match(es), %d drawn, %d watch entr(ies).",
            matched, drawn, watch)
    end
    if matched > drawn then
        txt = txt .. "  |cffd9a441Raise \"Max drawn\" to see the rest.|r"
    end
    self._status:SetText(txt)
end

return Panel
