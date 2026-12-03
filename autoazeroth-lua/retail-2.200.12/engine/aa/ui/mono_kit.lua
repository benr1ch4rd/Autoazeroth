-- aa/ui/mono_kit.lua
-- AA.MonoUI -- the widget vocabulary the two FAITHFUL PORTS declare against.
--
-- === WHY THIS FILE EXISTS ================================================
--
-- Owner, 2026-09-06: "are we using my two plugins with the exact same gui
-- toggles, names and data from the original addon? i dont want ANY of our
-- stuff in there yet, we will port as is then update".
--
-- aa/scripts/mplus-danger and aa/scripts/mplus-route are verbatim ports of a
-- third-party addon's two modules. Their GUI source is ~250 lines of calls
-- against THEIR widget API:
--
--     local ui, L, P = AA.UI:New(title, { layout = {...} })
--     local tab = ui:Tab("Home")
--     tab:Text{ text=, header=, size=, paddingTop=, paddingBottom= }
--     tab:Separator()
--     tab:Checkbox{ text=, var=, default=, tooltip=, parent=, row={width=} }
--     tab:Slider{ text=, var=, min=, max=, step=, default=, valueType=, ... }
--     tab:Dropdown{ var=, header=, options={{label=,value=}}, placeholder=, ... }
--     tab:Row([opts,] function(ui) ... end)
--     ui:StatusFrame{...}:Button{...}
--     P:New(function(input) ... end)
--
-- Reproducing THEIR controls, THEIR labels, THEIR tooltips and THEIR ORDER is
-- the whole assignment, so the port keeps those call sites unchanged and this
-- file is the plumbing underneath. Everything it draws is AA.Theme; nothing
-- here paints a texture or picks a colour of its own.
--
-- === WHY NOT AA.UI:New (aa/core/ui_declarative.lua) ======================
--
-- It has the same method NAMES, and it was the obvious answer. It cannot be
-- used here, for one measured reason: `Tab:Row(opts, fn)` records a "row"
-- element and NEVER CALLS fn. Their layout puts most controls inside Row
-- closures -- 9 of 12 Visuals controls, all 3 Alert Sources checkboxes, both
-- Circle Appearance sliders -- so routing this through the declarative UI would
-- silently drop them. It is also aimed at ROTATION workspaces (it registers
-- into AA.Engine.gui.workspaces for aa/ui/rotation_settings.lua); a plugin renders
-- on its own nav panel instead.
--
-- === DECLARE, THEN RENDER ================================================
--
-- Declaration builds a tree and touches no frames, so it can run at file scope
-- the way theirs does. Rendering happens when the panel is created:
--
--     local gui, settings, cmd = AA.MonoUI:New("Title", { store = storeFn })
--     ... their declarations, verbatim ...
--     gui:Render(parentFrame)          -- from Panel:Create
--
-- `settings` is the live table their runtime reads every frame (their `L`).
-- Values are seeded from each control's declared DEFAULT, then overlaid from
-- the caller's store, and every user change is written straight back to both.
--
-- `store` is a FUNCTION returning an AA.Config store handle, not the handle
-- itself: script:Settings() must be re-resolved (a handle cached before the
-- unit name resolves has char="default" frozen into its path -- see
-- aa/core/script_api.lua).
local Host, AA = ...

local Theme = AA.Theme

local MonoUI = {}

-- Row heights. These are the AA.Theme control heights plus the gap this file
-- uses between rows -- kept in one place because the row layout has to know a
-- control's height BEFORE it is created in order to place the next one.
local H_CHECKBOX = 22
local H_SLIDER   = 40
local H_DROPDOWN = 28
local PAD_LEFT   = 12
local PAD_RIGHT  = 12
local GAP_DEFAULT = 8

local function tooltip(frame, text)
    if not text or text == "" then return end
    if AA.Widgets and AA.Widgets.AttachTooltip then
        pcall(AA.Widgets.AttachTooltip, frame, text)
    end
end

-- Sliders show `math.floor(value)` by default, which is right for a count and
-- wrong for every fractional control the ports declare (alert interval 0.1s
-- steps, circle radius 0.5yd steps). Decimal places come from the STEP, and the
-- unit suffix is their `valueType` string verbatim ("s", "yd", "px", "").
local function valueText(v, step, suffix)
    local s
    if step and step < 1 then
        s = string.format("%.1f", v)
    else
        s = tostring(math.floor(v + 0.5))
    end
    if suffix and suffix ~= "" then
        -- Their suffixes arrive with and without a leading space (" yd" vs
        -- "sec"); respect whichever they wrote rather than normalising it.
        if suffix:sub(1, 1) == " " then return s .. suffix end
        return s .. " " .. suffix
    end
    return s
end

-- === DECLARATION =========================================================

local Builder = {}
Builder.__index = Builder

local function newBuilder(gui, sink)
    return setmetatable({ _gui = gui, _sink = sink }, Builder)
end

local function push(self, node)
    self._sink[#self._sink + 1] = node
    return node
end

-- Seed the live settings table. STORED VALUE WINS over the declared default --
-- that is what makes a choice survive a plugin reload, since the whole chunk
-- re-runs on every Load.
local function seed(gui, cfg)
    if cfg.var == nil then return end
    if cfg.default ~= nil and gui.settings[cfg.var] == nil then
        gui.settings[cfg.var] = cfg.default
    end
    local store = gui:_store()
    if store then
        local stored = store:Get(cfg.var)
        if stored ~= nil then gui.settings[cfg.var] = stored end
    end
end

function Builder:Text(cfg)
    return push(self, { kind = "text", cfg = cfg or {} })
end

function Builder:Separator() return push(self, { kind = "sep" }) end
Builder.Sep = Builder.Separator
Builder.Spacer = Builder.Separator

function Builder:Checkbox(cfg)
    cfg = cfg or {}
    seed(self._gui, cfg)
    return push(self, { kind = "checkbox", cfg = cfg })
end

function Builder:Slider(cfg)
    cfg = cfg or {}
    seed(self._gui, cfg)
    return push(self, { kind = "slider", cfg = cfg })
end

function Builder:Dropdown(cfg)
    cfg = cfg or {}
    seed(self._gui, cfg)
    return push(self, { kind = "dropdown", cfg = cfg })
end

function Builder:Button(cfg)
    return push(self, { kind = "button", cfg = cfg or {} })
end

-- tab:Row(fn) and tab:Row({gap=N}, fn) -- both spellings appear in the source.
-- The closure is CALLED NOW, with a builder whose sink is the row's own child
-- list, which is what makes the nested declarations real controls rather than
-- a dropped element.
function Builder:Row(a, b)
    local opts, fn = a, b
    if type(a) == "function" then opts, fn = {}, a end
    opts = opts or {}
    local node = { kind = "row", cfg = opts, children = {} }
    if type(fn) == "function" then
        local ok, err = pcall(fn, newBuilder(self._gui, node.children))
        if not ok then
            AA.Log:Error("MonoUI", "Row builder error: %s", tostring(err))
        end
    end
    return push(self, node)
end

-- Anything their source calls that this kit does not implement lands here
-- rather than throwing. Logged ONCE per name: a control silently vanishing is
-- the failure mode this whole file exists to avoid, and a throw at declare time
-- would take the entire plugin down.
Builder.__index = function(self, key)
    local v = rawget(Builder, key)
    if v ~= nil then return v end
    if type(key) == "string" and key:sub(1, 1) == "_" then return nil end
    return function(_, ...)
        local gui = rawget(self, "_gui")
        gui._warned = gui._warned or {}
        if not gui._warned[key] then
            gui._warned[key] = true
            AA.Log:Warn("MonoUI", "%s: unimplemented widget '%s', ignored.",
                tostring(gui.title), tostring(key))
        end
        return nil
    end
end

-- === STATUS FRAME ========================================================
--
-- Their debug shortcut bar. Declared exactly like theirs and rendered as a
-- movable strip of AA.Theme buttons. Only the methods the source actually calls
-- are implemented (Button/Show/Hide); anything else falls through to the
-- builder's warn-once stub.
local StatusFrame = {}
StatusFrame.__index = StatusFrame

function StatusFrame:Button(cfg)
    self._buttons[#self._buttons + 1] = cfg or {}
    return self
end

function StatusFrame:Show()
    self._shown = true
    if self._frame then self._frame:Show() end
    return self
end

function StatusFrame:Hide()
    self._shown = false
    if self._frame then self._frame:Hide() end
    return self
end

function StatusFrame:IsShown() return self._shown and true or false end

-- Built lazily on the first Show so a plugin that never opens the debug bar
-- never creates its frames.
function StatusFrame:_build()
    if self._frame then return self._frame end
    local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    f:SetPoint("CENTER", UIParent, "CENTER", 0, -220)
    f:SetHeight(28)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(s) s:StartMoving() end)
    f:SetScript("OnDragStop", function(s) s:StopMovingOrSizing() end)
    f:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8" })
    f:SetBackdropColor(0.06, 0.06, 0.06, 0.6)

    local x = 4
    for i = 1, #self._buttons do
        local cfg = self._buttons[i]
        local label = cfg.text
        if type(label) == "function" then
            local ok, t = pcall(label)
            label = ok and t or ""
        end
        local w = math.max(38, (#tostring(label or "") * 7) + 12)
        local btn = Theme:CreateButton(f, tostring(label or ""), w, 20)
        btn:SetPoint("LEFT", f, "LEFT", x, 0)
        btn._label:SetFont(Theme.FONT, cfg.textSize or 9, "")
        if cfg.onClick then
            btn:SetScript("OnClick", function()
                local ok, err = pcall(cfg.onClick)
                if not ok then
                    AA.Log:Error("MonoUI", "Status button error: %s", tostring(err))
                end
                if cfg.var ~= nil then
                    btn:SetSelected(self._settings[cfg.var] and true or false)
                end
            end)
        end
        if cfg.var ~= nil then
            btn:SetSelected(self._settings[cfg.var] and true or false)
            self._sync[#self._sync + 1] = { btn = btn, var = cfg.var }
        end
        x = x + w + 4
    end
    f:SetWidth(x + 2)
    self._frame = f
    return f
end

-- Repaint the toggle state from the settings table. The source drives this off
-- its own tick, which is the only thing that knows a keybind flipped a var.
function StatusFrame:Refresh()
    if not self._frame then return end
    for i = 1, #self._sync do
        local s = self._sync[i]
        s.btn:SetSelected(self._settings[s.var] and true or false)
    end
end

-- === THE GUI OBJECT ======================================================

local Gui = {}
Gui.__index = Gui

function Gui:_store()
    if type(self._storeFn) ~= "function" then return nil end
    local ok, store = pcall(self._storeFn)
    if not ok then return nil end
    return store
end

function Gui:Set(var, value)
    self.settings[var] = value
    local store = self:_store()
    if store then store:Set(var, value) end
end

function Gui:Tab(name)
    name = tostring(name or "Main")
    if self._tabIndex[name] then return self._tabIndex[name] end
    local nodes = {}
    local builder = newBuilder(self, nodes)
    self.tabs[#self.tabs + 1] = { name = name, nodes = nodes, builder = builder }
    self._tabIndex[name] = builder
    return builder
end

function Gui:StatusFrame(cfg)
    local sf = setmetatable({
        _cfg = cfg or {}, _buttons = {}, _sync = {},
        _settings = self.settings, _shown = false,
    }, StatusFrame)
    -- Show/Hide are called from the source's tick before the frame exists, so
    -- build on the first Show rather than here.
    local realShow, realHide = sf.Show, sf.Hide
    sf.Show = function(s) s:_build(); return realShow(s) end
    sf.Hide = function(s) return realHide(s) end
    self._statusFrames[#self._statusFrames + 1] = sf
    return sf
end

-- === RENDER ==============================================================

-- One node -> one control, anchored at (x, y) inside `content`, `w` wide.
-- Returns the height consumed.
function Gui:_renderNode(content, node, x, y, w)
    local kind, cfg = node.kind, node.cfg

    if kind == "text" then
        local fs = content:CreateFontString(nil, "OVERLAY")
        local size = cfg.size or (cfg.header and 12 or 11)
        fs:SetFont(Theme.FONT, size, "")
        fs:SetJustifyH("LEFT")
        fs:SetWordWrap(true)
        fs:SetWidth(w)
        -- Their strings carry their own |cAARRGGBB..|r escapes, which is how
        -- THEIR colours survive into our panel. Do not SetTextColor over them.
        fs:SetText(cfg.text or "")
        local top = cfg.paddingTop or 0
        local bot = cfg.paddingBottom or 0
        fs:SetPoint("TOPLEFT", content, "TOPLEFT", x, y - top)
        local h = fs:GetStringHeight()
        if not h or h < 1 then h = size + 4 end
        return top + h + bot

    elseif kind == "sep" then
        local d = Theme:CreateDivider(content)
        d:SetPoint("TOPLEFT", content, "TOPLEFT", x, y - 5)
        d:SetPoint("TOPRIGHT", content, "TOPLEFT", x + w, y - 5)
        return 12

    elseif kind == "checkbox" then
        -- `parent` is their dependent-option marker (e.g. "Missile Target" is
        -- a child of "Missile IDs"). Indented and disabled while the parent is
        -- off, rather than hidden: a control that vanishes is one a user cannot
        -- find, and the source keeps it on screen too.
        local indent = cfg.parent and 16 or 0
        local cb = Theme:CreateCheckbox(content, cfg.text or "")
        cb:SetPoint("TOPLEFT", content, "TOPLEFT", x + indent, y)
        cb:SetChecked(self.settings[cfg.var] and true or false)
        local gui = self
        cb:OnChanged(function(checked) gui:Set(cfg.var, checked) end)
        if cfg.parent and not self.settings[cfg.parent] then cb:Disable() end
        tooltip(cb, cfg.tooltip)
        if cfg.parent then
            self._dependents[#self._dependents + 1] = { frame = cb, parent = cfg.parent }
        end
        return H_CHECKBOX

    elseif kind == "slider" then
        local sl = Theme:CreateSlider(content, cfg.text or "",
            cfg.min or 0, cfg.max or 100, cfg.step or 1)
        sl:SetPoint("TOPLEFT", content, "TOPLEFT", x, y)
        sl:SetPoint("TOPRIGHT", content, "TOPLEFT", x + w, y)
        local gui = self
        local cur = self.settings[cfg.var]
        if type(cur) ~= "number" then cur = cfg.default or cfg.min or 0 end
        -- SEED FIRST, WIRE SECOND. Theme's slider fires OnValueChanged from
        -- SetValue, so registering OnChanged before seeding would write the
        -- default straight into the store the moment the page is opened --
        -- freezing a default that should still be free to change later.
        sl:SetValue(cur)
        -- ...and SetValue only fires when the value actually MOVES, so the
        -- readout is seeded explicitly too, or a slider sitting on its default
        -- shows the raw floor with no unit.
        sl:SetValueText(valueText(cur, cfg.step, cfg.valueType))
        sl:OnChanged(function(v)
            gui:Set(cfg.var, v)
            sl:SetValueText(valueText(v, cfg.step, cfg.valueType))
        end)
        tooltip(sl, cfg.tooltip)
        return H_SLIDER

    elseif kind == "dropdown" then
        local hdr
        local top = 0
        if cfg.header and cfg.header ~= "" then
            hdr = content:CreateFontString(nil, "OVERLAY")
            hdr:SetFont(Theme.FONT, 11, "")
            hdr:SetJustifyH("LEFT")
            hdr:SetPoint("TOPLEFT", content, "TOPLEFT", x, y)
            hdr:SetText(cfg.header)
            top = 14
        end
        local dd = Theme:CreateDropdown(content, w, 20,
            { placeholder = cfg.placeholder or "", fontSize = 10 })
        dd:SetPoint("TOPLEFT", content, "TOPLEFT", x, y - top)
        local opts = {}
        for i = 1, #(cfg.options or {}) do
            local o = cfg.options[i]
            opts[#opts + 1] = { key = o.value, text = o.label }
        end
        dd:SetOptions(opts)
        dd:SetValue(self.settings[cfg.var])
        local gui = self
        dd:SetOnChange(function(v) gui:Set(cfg.var, v) end)
        tooltip(dd, cfg.tooltip)
        return top + H_DROPDOWN

    elseif kind == "button" then
        local btn = Theme:CreateButton(content, cfg.text or "", w, 20)
        btn:SetPoint("TOPLEFT", content, "TOPLEFT", x, y)
        if cfg.onClick then
            btn:SetScript("OnClick", function()
                local ok, err = pcall(cfg.onClick)
                if not ok then AA.Log:Error("MonoUI", "Button error: %s", tostring(err)) end
            end)
        end
        tooltip(btn, cfg.tooltip)
        return 26

    elseif kind == "row" then
        -- Children are laid out left to right at their declared row.width
        -- FRACTIONS of the usable width (their .5 / .34 / .33). A child with no
        -- width shares what is left equally, so a Row of two untagged controls
        -- still splits in half.
        local gap = cfg.gap or GAP_DEFAULT
        local kids = node.children
        local n = #kids
        if n == 0 then return 0 end
        local usable = w - (gap * (n - 1))
        local known, unknownN = 0, 0
        for i = 1, n do
            local rw = kids[i].cfg and kids[i].cfg.row and kids[i].cfg.row.width
            if type(rw) == "number" then known = known + rw else unknownN = unknownN + 1 end
        end
        local share = unknownN > 0 and math.max(0, (1 - known) / unknownN) or 0
        local cx, tallest = x, 0
        for i = 1, n do
            local kid = kids[i]
            local rw = kid.cfg and kid.cfg.row and kid.cfg.row.width
            if type(rw) ~= "number" then rw = share end
            local kw = math.max(40, usable * rw)
            local h = self:_renderNode(content, kid, cx, y, kw)
            if h > tallest then tallest = h end
            cx = cx + kw + gap
        end
        return tallest
    end

    return 0
end

-- Paint the whole declaration into `parent`. Safe to call again (a panel is
-- created once per nav registration, but Create can run twice if the plugin is
-- reloaded) -- the previous frames are dropped with their parent.
function Gui:Render(parent)
    self._dependents = {}
    local pages = {}

    local strip = CreateFrame("Frame", nil, parent)
    strip:SetPoint("TOPLEFT", parent, "TOPLEFT", PAD_LEFT, -8)
    strip:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -PAD_RIGHT, -8)
    strip:SetHeight(22)

    local body = CreateFrame("Frame", nil, parent)
    body:SetPoint("TOPLEFT", strip, "BOTTOMLEFT", -8, -6)
    body:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", -4, 8)

    local function select(idx)
        for i = 1, #pages do
            if i == idx then pages[i].box:Show() else pages[i].box:Hide() end
            pages[i].btn:SetSelected(i == idx)
        end
        self._activeTab = idx
    end

    local bx = 0
    for i = 1, #self.tabs do
        local tab = self.tabs[i]
        -- Strip the colour escapes for the TAB BUTTON only: a Theme button
        -- paints its own label colour, so an embedded |cFF..|r would show as
        -- literal text. The words are theirs, unchanged.
        local plain = tostring(tab.name):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
        local w = math.max(60, (#plain * 7) + 18)
        local btn = Theme:CreateButton(strip, plain, w, 20)
        btn:SetPoint("TOPLEFT", strip, "TOPLEFT", bx, 0)
        btn._label:SetFont(Theme.FONT, 10, "")
        local myIndex = i
        btn:SetScript("OnClick", function() select(myIndex) end)
        bx = bx + w + 4

        local box = CreateFrame("Frame", nil, body)
        box:SetAllPoints()
        local _, content, setHeight = Theme:CreateScrollFrame(box)

        local contentW = 360
        local okW, cw = pcall(function() return content:GetWidth() end)
        if okW and type(cw) == "number" and cw > 40 then contentW = cw end
        local usable = contentW - PAD_LEFT - PAD_RIGHT

        local y = -4
        for n = 1, #tab.nodes do
            local h = self:_renderNode(content, tab.nodes[n], PAD_LEFT, y, usable)
            y = y - (h or 0)
        end
        setHeight(-y + 8)

        pages[i] = { btn = btn, box = box }
    end

    if #pages > 0 then select(self._activeTab or 1) end
    self._rendered = true

    -- Dependent checkboxes follow their parent live, so ticking "Missile IDs"
    -- enables its two children without closing the panel.
    if #self._dependents > 0 and not self._depTicker then
        local ok, fr = pcall(CreateFrame, "Frame")
        if ok and fr then
            local gui = self
            fr:SetScript("OnUpdate", function()
                if not parent:IsVisible() then return end
                for i = 1, #gui._dependents do
                    local d = gui._dependents[i]
                    if gui.settings[d.parent] then d.frame:Enable() else d.frame:Disable() end
                end
            end)
            self._depTicker = fr
        end
    end
end

-- === CONSTRUCTOR =========================================================
--
-- Returns their three values in their order: the gui, the live settings table,
-- and a command handle whose :New(fn) registers a slash handler.
function MonoUI:New(title, opts)
    opts = opts or {}
    local gui = setmetatable({
        title = tostring(title or "Settings"),
        settings = {},
        tabs = {},
        _tabIndex = {},
        _statusFrames = {},
        _dependents = {},
        _storeFn = opts.store,
    }, Gui)

    local cmd = (AA.Commands and AA.Commands.NewHandle and AA.Commands:NewHandle())
        or { New = function() end }

    return gui, gui.settings, cmd
end

AA.MonoUI = MonoUI
return MonoUI
