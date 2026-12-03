-- aa/ui/rotation_filter.lua
-- Shared class/spec helpers: class colours, class/spec icons, and an icon
-- dropdown widget. Ported from V1 gui/rotation_filter.lua.
--
-- Two things make this the right basis for the Rotations panel rather than the
-- button grid it replaces:
--
--   1. It reads the CLIENT'S OWN class/spec tables (GetNumClasses,
--      GetSpecializationInfoForClassID), so it is always current. It picks up
--      Devourer -- Midnight's third Demon Hunter spec -- with no change here,
--      whereas a hand-written list had already gone stale on exactly that.
--
--   2. The dropdown is hand-rolled rather than WoW's UIDropDownMenu, which is
--      tainted and clunky under ForceTaint_Strong.
--
-- Class icons come from the shared circle sheet via CLASS_ICON_TCOORDS; spec
-- icons are real spell-icon fileIDs.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local CLASS_ICON_TEX = "Interface\\TargetingFrame\\UI-Classes-Circles"

local RF = { _classes = nil, _bySlug = nil }

local function slugify(s)
    return (s:lower():gsub("[^%w]+", "-"):gsub("^-+", ""):gsub("-+$", ""))
end

local function build()
    if RF._classes then return end
    local classes, bySlug = {}, {}
    -- CLASS IDS ARE SPARSE on Classic. Measured live 2026-10-20, classic_beta:
    -- GetNumClasses() = 9, but the ids run 1-5, 7-9, 11 (no Death Knight 6, no
    -- Monk 10). Looping 1..GetNumClasses() stopped at 9 and dropped DRUID (11)
    -- from the panel. Walk every id up to the highest possible and keep those
    -- the client answers, stopping only once all the counted classes are found.
    local numClasses = (GetNumClasses and GetNumClasses()) or 0
    local MAX_CLASS_ID = math.max(numClasses, 15)
    local seen = 0
    for ci = 1, MAX_CLASS_ID do
        if seen >= numClasses and numClasses > 0 then break end
        local className, classFile, classID = GetClassInfo(ci)
        if className and classFile then seen = seen + 1 end
        if className and classFile then
            classID = classID or ci
            local color = { 0.8, 0.8, 0.8 }
            if C_ClassColor and C_ClassColor.GetClassColor then
                local ok, cc = pcall(C_ClassColor.GetClassColor, classFile)
                if ok and cc then color = { cc.r, cc.g, cc.b } end
            elseif RAID_CLASS_COLORS and RAID_CLASS_COLORS[classFile] then
                local cc = RAID_CLASS_COLORS[classFile]
                color = { cc.r, cc.g, cc.b }
            end
            local coords = CLASS_ICON_TCOORDS and CLASS_ICON_TCOORDS[classFile]
            local specs = {}
            local nspec = (GetNumSpecializationsForClassID and GetNumSpecializationsForClassID(classID)) or 0
            for si = 1, nspec do
                local specID, specName, _, specIcon = GetSpecializationInfoForClassID(classID, si)
                if specID and specName then
                    local entry = {
                        classFile = classFile, className = className, color = color,
                        classCoords = coords, specID = specID, specName = specName, specIcon = specIcon,
                    }
                    specs[#specs + 1] = entry
                    bySlug[slugify(specName .. " " .. className)] = entry
                end
            end
            classes[#classes + 1] = {
                classFile = classFile, className = className, color = color,
                classCoords = coords, specs = specs,
            }
        end
    end
    RF._classes, RF._bySlug = classes, bySlug
end

function RF:Data() build(); return self._classes, self._bySlug end
function RF:MetaForSlug(slug) build(); return slug and self._bySlug[slug] or nil end

function RF:PlayerClassFile()
    local classFile
    pcall(function() local _, cf = UnitClass("player"); classFile = cf end)
    return classFile
end

-- Does a rotation slug pass the (classFile, specName) filter? Rotations with no
-- class meta (special/local slugs) only show under ALL/ALL.
function RF:Matches(slug, classFilter, specFilter)
    if (classFilter == nil or classFilter == "ALL") and (specFilter == nil or specFilter == "ALL") then
        return true
    end
    local meta = self:MetaForSlug(slug)
    if not meta then return false end
    if classFilter and classFilter ~= "ALL" and meta.classFile ~= classFilter then return false end
    if specFilter and specFilter ~= "ALL" and meta.specName ~= specFilter then return false end
    return true
end

-- Icon descriptor -> texture. {coords=...} = class circle sheet; {fileID=...} = spec icon.
function RF:ApplyIcon(tex, desc)
    if not desc then tex:Hide(); return end
    if desc.coords then
        tex:SetTexture(CLASS_ICON_TEX)
        tex:SetTexCoord(unpack(desc.coords))
    elseif desc.fileID then
        tex:SetTexture(desc.fileID)
        tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    else
        tex:Hide(); return
    end
    tex:Show()
end

-- Option lists for the filter dropdowns.
function RF:ClassOptions()
    build()
    local opts = { { key = "ALL", text = "All Classes" } }
    for _, cls in ipairs(self._classes) do
        opts[#opts + 1] = {
            key = cls.classFile, text = cls.className, color = cls.color,
            class = cls.classCoords,
        }
    end
    return opts
end

function RF:SpecOptions(classFile)
    build()
    local opts = { { key = "ALL", text = "All Specs" } }
    if not classFile or classFile == "ALL" then return opts end
    for _, cls in ipairs(self._classes) do
        if cls.classFile == classFile then
            for _, sp in ipairs(cls.specs) do
                opts[#opts + 1] = {
                    key = sp.specName, text = sp.specName, color = sp.color,
                    spec = sp.specIcon,
                }
            end
        end
    end
    return opts
end

-- Icon dropdown. THE WIDGET ITSELF NOW LIVES IN Theme:CreateDropdown -- this is
-- the class/spec skin over it, and nothing more.
--
-- It was the project's only Theme-styled dropdown and got promoted (2026-08-02)
-- so the Travel tab could use the same control without a second copy of 90 lines
-- of popup plumbing. The look, the API (SetOptions / SetValue / GetValue /
-- SetOnChange) and the option shape below are unchanged; the icon painting is
-- handed to the Theme as a callback, which is the only part that was ever
-- specific to this file.
--
-- ONE BEHAVIOURAL CHANGE, and it is a fix: the popup is parented to UIParent
-- instead of to the control, so it is no longer clipped when the dropdown sits
-- inside a scroll frame. See the note on Theme:CreateDropdown.
--
-- option = { key, text, color={r,g,b}, class={coords}, spec=fileID }
function RF:CreateIconDropdown(parent, width, height)
    return Theme:CreateDropdown(parent, width, height, {
        rowHeight = 18,
        fontSize = 10,
        placeholder = "",
        icon = function(tex, opt)
            local desc
            if opt.class then desc = { coords = opt.class }
            elseif opt.spec then desc = { fileID = opt.spec } end
            RF:ApplyIcon(tex, desc)
        end,
    })
end

-- A two-level TREE dropdown. SetOptions takes a node list where each node is
-- either a flat leaf { key=<value>, text=<label>[, color={r,g,b}] } or an
-- expandable group { group=<label>, children={ leaves } }. Clicking a group
-- toggles its children; clicking a leaf selects it, closes, and fires OnChange.
-- Groups start collapsed; the group holding the current value auto-opens.
-- Used for the Herb & Miner "Route" picker (expansion -> zone routes).
function RF:CreateTreeDropdown(parent, width, height)
    local dd = CreateFrame("Button", nil, parent, "BackdropTemplate")
    dd:SetSize(width, height)
    dd:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8", edgeSize = 1 })
    dd:SetBackdropColor(c("bg_deep"))
    dd:SetBackdropBorderColor(c("border"))

    dd._label = dd:CreateFontString(nil, "OVERLAY")
    dd._label:SetFont(Theme.FONT, 10, "")
    dd._label:SetPoint("LEFT", 6, 0)
    dd._label:SetPoint("RIGHT", -14, 0)
    dd._label:SetJustifyH("LEFT")

    local arrow = dd:CreateFontString(nil, "OVERLAY")
    arrow:SetFont(Theme.FONT, 7, "")
    arrow:SetPoint("RIGHT", -4, 0)
    arrow:SetText("v")
    arrow:SetTextColor(c("text_dim"))

    local popup = CreateFrame("Frame", nil, dd, "BackdropTemplate")
    popup:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8", edgeSize = 1 })
    popup:SetBackdropColor(0.04, 0.055, 0.09, 1)
    popup:SetBackdropBorderColor(c("border"))
    popup:SetFrameStrata("FULLSCREEN_DIALOG")
    popup:SetToplevel(true)
    popup:SetPoint("TOPLEFT", dd, "BOTTOMLEFT", 0, -2)
    popup:SetPoint("TOPRIGHT", dd, "BOTTOMRIGHT", 0, -2)
    popup:Hide()
    dd._popup, dd._rows, dd._nodes, dd._expanded = popup, {}, {}, {}

    dd:SetScript("OnClick", function() if popup:IsShown() then popup:Hide() else popup:Show() end end)
    dd:SetScript("OnHide", function() popup:Hide() end)

    local rowH = 18
    local function makeRow(y, indent, text, color, isGroup, expanded)
        local r = CreateFrame("Button", nil, popup)
        r:SetHeight(rowH)
        r:SetPoint("TOPLEFT", popup, "TOPLEFT", 2, y)
        r:SetPoint("TOPRIGHT", popup, "TOPRIGHT", -2, y)
        local hl = r:CreateTexture(nil, "BACKGROUND")
        hl:SetAllPoints(); hl:SetColorTexture(c("cyan_bg")); hl:Hide()
        r:SetScript("OnEnter", function() hl:Show() end)
        r:SetScript("OnLeave", function() hl:Hide() end)
        local lbl = r:CreateFontString(nil, "OVERLAY")
        lbl:SetFont(Theme.FONT, 10, "")
        lbl:SetPoint("LEFT", indent, 0)
        lbl:SetPoint("RIGHT", -4, 0)
        lbl:SetJustifyH("LEFT")
        -- Yellow ASCII disclosure marker ("v" open / ">" closed). The default
        -- game font has no unicode triangle glyph (it renders as tofu "[]"),
        -- so use an inline colour-coded ASCII arrow instead.
        local prefix = isGroup and (expanded and "|cffffd100v|r  " or "|cffffd100>|r  ") or ""
        lbl:SetText(prefix .. text)
        if color then lbl:SetTextColor(color[1], color[2], color[3]) else lbl:SetTextColor(c("text_secondary")) end
        dd._rows[#dd._rows + 1] = r
        return r
    end

    function dd:_rebuild()
        for _, r in ipairs(self._rows) do r:Hide(); r:SetParent(nil) end
        self._rows = {}
        local y = -2
        for _, n in ipairs(self._nodes) do
            if n.children then
                local expanded = self._expanded[n.group]
                local r = makeRow(y, 8, n.group, { c("text_primary") }, true, expanded)
                r:SetScript("OnClick", function()
                    self._expanded[n.group] = not self._expanded[n.group]
                    self:_rebuild(); self._popup:Show()
                end)
                y = y - rowH
                if expanded then
                    for _, ch in ipairs(n.children) do
                        local key = ch.key
                        local cr = makeRow(y, 22, (ch.text ~= "" and ch.text) or " ", ch.color, false, false)
                        if key then     -- keyless child = non-selectable placeholder ("(no routes yet)")
                            cr:SetScript("OnClick", function()
                                self:SetValue(key); self._popup:Hide()
                                if self._onChange then self._onChange(key) end
                            end)
                        end
                        y = y - rowH
                    end
                end
            else
                local key = n.key
                local r = makeRow(y, 8, (n.text ~= "" and n.text) or " ", n.color, false, false)
                r:SetScript("OnClick", function()
                    self:SetValue(key); self._popup:Hide()
                    if self._onChange then self._onChange(key) end
                end)
                y = y - rowH
            end
        end
        self._popup:SetHeight(math.max(6, -y + 2))
    end

    function dd:SetOptions(nodes)
        self._nodes = nodes or {}
        self:_rebuild()
    end

    function dd:SetValue(key)
        self._value = key
        local label, grp
        for _, n in ipairs(self._nodes) do
            if n.children then
                for _, ch in ipairs(n.children) do
                    if ch.key == key then label = ch.text; grp = n.group; break end
                end
            elseif n.key == key then label = n.text end
            if label ~= nil then break end
        end
        self._label:SetText((label and label ~= "" and label) or " ")
        self._label:SetTextColor(c("text_primary"))
        if grp and not self._expanded[grp] then     -- open the group holding the selection
            self._expanded[grp] = true; self:_rebuild()
        end
    end

    function dd:GetValue() return self._value end
    function dd:SetOnChange(fn) self._onChange = fn end
    return dd
end

AA.RotationFilter = RF
