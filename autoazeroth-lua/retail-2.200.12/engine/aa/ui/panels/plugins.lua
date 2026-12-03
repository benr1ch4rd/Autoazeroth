-- aa/ui/panels/plugins.lua
-- Script picker. Deliberately a TWIN of aa/ui/panels/rotations.lua -- same
-- Theme, same RowControls (star = auto-load single-select, heart = favourite
-- multi-select), same sort, same search box and Refresh button. If this panel
-- does not look like the Rotations panel, that is a bug.
--
--   [ Plugins ]                        [Show hidden (1)]  [Refresh]
--   ----------------------------------------------------------------
--   [ Filter plugins... ]
--   +------------------------------------------------------------+
--   | @ #  Hello       by AutoAzeroth  v1.0.0     [Load]   (eye)  |
--   +------------------------------------------------------------+
--   1 script available
--
-- A row whose script failed to load shows the error INSTEAD of the version/
-- author line, so a missing AA.* surface is visible rather than silent.
--
-- The bottom status line is built and anchored exactly like Rotations' own
-- (rotations.lua:236-241): same FontString, same 11pt text_dim font, same
-- BOTTOMLEFT/BOTTOMRIGHT inset. It normally holds the permanent count; a
-- Refresh CLICK additionally reports that fetch's outcome there (in red when
-- anything was skipped or the fetch failed), because the status line is this
-- panel's only feedback channel and a marketplace item we skipped -- an
-- encrypted one, or one that would have overwritten a file the user wrote --
-- was otherwise a chat warning nobody reads followed by a script that simply
-- never appeared. Load/Unload stay unreported: they are synchronous here and a
-- failed load already shows its error on the row itself.
--
-- Plugins have no class/spec/tier concept (rotations do), so the filter row
-- and the row body are simpler than Rotations' -- no dropdowns, no icon, no
-- tier gem. Everything else -- header, Refresh, divider, search box with hint
-- text, scroll frame, row highlight, star/heart placement, author/version
-- styling, sort order -- is the same construction as rotations.lua.
--
-- HIDING is a real, reversible control here, matching V1's Plugins panel: an
-- eye on every row hides it, a "Show hidden (N)" toggle in the header reveals a
-- dimmed sub-list underneath with a crossed-eye Unhide on each. A hidden-state
-- filter with no way back would be worse than no filter at all.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local ROW_H = 26

-- Named rather than inlined as "ROW_H - 4" at both call sites (the icon
-- itself, and the name-truncation width below that has to know how much
-- room the icon takes) -- two separate literals drifting apart is exactly
-- how the icon and its own reserved space went out of sync before. ROW_H-4,
-- not ROW_H-8 (owner, 2026-08-20, after seeing every row icon side by side:
-- "they all need making a little bigger, but not so theyre not all the
-- same size") -- kept identical to Rotations' own icon box
-- (aa/ui/panels/rotations.lua) so the two tabs still line up.
local ICON_BOX = ROW_H - 4

local Plugins = { name = "Plugins", _rows = {}, _filterText = "", _showHidden = false }

-- Discover() hits the filesystem: one ListFiles plus a ReadFile per script for
-- the header block. _populate runs on every keystroke in the search box and on
-- every star/heart/eye click, and a single row click used to trigger three
-- separate scans. Cached exactly like rotations.lua's manifestCache, and
-- invalidated only when the set of FILES can actually have changed: a Refresh
-- click, and SCRIPT_LIST_CHANGED (fired by a completed marketplace Fetch).
-- Nothing else in this panel changes what is on disk -- load/unload/prefs all
-- read state held elsewhere.
local discoverCache

local function discoverAll()
    if not discoverCache then discoverCache = AA.ScriptManager:Discover() end
    return discoverCache
end

function Plugins:_invalidate()
    discoverCache = nil
end

-- Returns two lists: everything visible (search-filtered, hidden excluded,
-- tier-sorted auto-load (0) -> favourite (1) -> rest (2) with slug as the
-- tiebreak), and everything hidden. The hidden list is deliberately NOT
-- search-filtered -- someone who hides a script while a filter is typed should
-- not lose track of it -- and is already slug-sorted by Discover().
function Plugins:_discover()
    local all = discoverAll()
    local text = (self._filterText or ""):lower()
    local out, hidden = {}, {}
    for i = 1, #all do
        local e = all[i]
        -- This is the PLUGINS tab: show ONLY entries a script marked
        -- `-- @plugin true`. Everything else is a normal script and lives on the
        -- Scripts tab (aa/ui/panels/scripts.lua), so the two lists never overlap.
        if not AA.ScriptManager:IsPlugin(e) then
            -- skip: belongs to the Scripts tab
        elseif AA.ScriptManager.IsData and AA.ScriptManager:IsData(e) then
            -- skip: a data file (@purpose fishing_rare), read by AA.FishingRare
        elseif AA.ScriptPrefs:IsHidden(e.slug) then
            hidden[#hidden + 1] = e
        else
            local hay = (tostring(e.name) .. " " .. tostring(e.author) .. " "
                .. tostring(e.slug)):lower()
            if text == "" or hay:find(text, 1, true) then
                out[#out + 1] = e
            end
        end
    end
    table.sort(out, function(a, b)
        local ta = AA.ScriptPrefs:IsPluginAutoload(a.slug) and 0
            or (AA.ScriptPrefs:IsFavourite(a.slug) and 1 or 2)
        local tb = AA.ScriptPrefs:IsPluginAutoload(b.slug) and 0
            or (AA.ScriptPrefs:IsFavourite(b.slug) and 1 or 2)
        if ta ~= tb then return ta < tb end
        return a.slug < b.slug
    end)
    return out, hidden
end

function Plugins:Create(parent)
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints(parent)
    self.frame = f

    -- ===== Header row =====
    local header = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(header, 12, "gold")
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -8)
    header:SetText("Plugins")

    -- Theme buttons are a raw CreateFrame("Button") with a hand-made
    -- FontString at _label and no SetFontString call, so the NATIVE
    -- Button:SetText has nothing to write to and silently does nothing.
    -- :SetLabel is the API. This is why the busy indicator below was dead.
    local refreshBtn = Theme:CreateButton(f, "Refresh", 60, 18)
    refreshBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -9)
    refreshBtn._label:SetFont(Theme.FONT, 9, "")
    -- SERIALISED HERE, not just in the manager. Fetch() rejects a concurrent
    -- call with "already fetching", but it does so by calling back
    -- SYNCHRONOUSLY -- so a second click ran the completion handler
    -- immediately, resetting the label to "Refresh" and printing a red
    -- "Refresh failed: already fetching" while the FIRST fetch was still
    -- running. That undid the busy indicator in exactly the case it exists
    -- for. The flag is cleared by the callback, and the manager's stall
    -- watchdog guarantees that callback always arrives, so this cannot wedge.
    local fetching = false
    refreshBtn:SetScript("OnClick", function()
        if fetching then return end
        fetching = true
        refreshBtn:SetLabel("...")
        Plugins:_invalidate()
        AA.ScriptManager:Fetch(function(ok, info, skipped, upToDate, notes)
            fetching = false
            refreshBtn:SetLabel("Refresh")
            Plugins:_invalidate()
            -- _populate() rewrites the status line with the count, so the
            -- fetch report is set AFTER it, deliberately overwriting it. It is
            -- transient: the next repopulate (any prefs/load change) restores
            -- the count.
            Plugins:_populate()
            if not ok then
                AA.Log:Warn("Plugins", "Refresh failed: %s", tostring(info))
                Plugins:_setStatus("Refresh failed: " .. tostring(info), "red")
                return
            end
            -- "0 downloaded" is now the HEALTHY steady state -- an item already
            -- installed at the server's version issues no request at all -- so
            -- the report has to say what else happened or a normal Refresh
            -- reads like a failure.
            local parts = { ("%d downloaded"):format(tonumber(info) or 0) }
            if (tonumber(upToDate) or 0) > 0 then
                parts[#parts + 1] = ("%d up to date"):format(upToDate)
            end
            if skipped and #skipped > 0 then
                parts[#parts + 1] = ("%d skipped -- %s"):format(
                    #skipped, table.concat(skipped, "; "))
            end
            if notes and #notes > 0 then
                parts[#parts + 1] = table.concat(notes, "; ")
            end
            Plugins:_setStatus("Refresh: " .. table.concat(parts, ", "),
                (skipped and #skipped > 0) and "red" or "text_dim")
        end)
    end)

    -- "Show hidden (N)" toggle, left of Refresh. Built once and shown/hidden by
    -- _populate rather than created and destroyed per render (V1 destroyed it),
    -- so there is nothing to leak and nothing to re-anchor.
    local hiddenBtn = Theme:CreateButton(f, "Show hidden", 96, 18)
    hiddenBtn:SetPoint("RIGHT", refreshBtn, "LEFT", -6, 0)
    hiddenBtn._label:SetFont(Theme.FONT, 9, "")
    hiddenBtn:Hide()
    hiddenBtn:SetScript("OnClick", function()
        Plugins._showHidden = not Plugins._showHidden
        Plugins:_populate()
    end)
    self._hiddenBtn = hiddenBtn

    local div = Theme:CreateDivider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -28)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -28)

    -- ===== Filter row: [fuzzy search only -- no class/spec, scripts have none] =====
    local filterY = -36
    local search = Theme:CreateInput(f, 180, 20)
    search:SetPoint("TOPLEFT", f, "TOPLEFT", 12, filterY)
    search:SetMaxLetters(40)
    local searchHint = search:CreateFontString(nil, "OVERLAY")
    searchHint:SetFont(Theme.FONT, 10, "")
    searchHint:SetPoint("LEFT", 8, 0)
    searchHint:SetText("Filter plugins...")
    searchHint:SetTextColor(c("text_dim"))
    search:SetScript("OnTextChanged", function(box)
        local t = box:GetText() or ""
        if t ~= "" then searchHint:Hide() else searchHint:Show() end
        Plugins._filterText = t
        Plugins:_populate()
    end)
    search:SetScript("OnEscapePressed", function(box) box:SetText(""); box:ClearFocus() end)
    self._search = search

    -- ===== Scroll area =====
    -- Bottom inset of 30 (not 8) leaves room for the status line below,
    -- same reservation rotations.lua makes for its own.
    local scroller, scrollChild, setListHeight = Theme:CreateScrollFrame(f)
    scroller:ClearAllPoints()
    scroller:SetPoint("TOPLEFT", f, "TOPLEFT", 8, filterY - 26)
    scroller:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT",
        -(8 + (Theme.SCROLLBAR_INSET or 10)), 30)
    self._scroller, self._scrollChild, self._setListHeight =
        scroller, scrollChild, setListHeight

    -- ===== Status line (bottom) =====
    self._status = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(self._status, 11, "text_dim")
    self._status:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
    self._status:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)
    self._status:SetJustifyH("LEFT")

    -- Loading, unloading and star/heart/hidden changes all re-render through
    -- here, same as ROTATION_PREFS_CHANGED does for Rotations -- a single-select
    -- star clearing on another row, an eye hiding a row, or a Load/Unload
    -- flipping a row's button, shows up immediately. None of these change what
    -- is on DISK, so none of them invalidate the discovery cache.
    AA.Events:On("SCRIPT_LOADED", function() Plugins:_populate() end)
    AA.Events:On("SCRIPT_UNLOADED", function() Plugins:_populate() end)
    AA.Events:On("SCRIPT_PREFS_CHANGED", function() Plugins:_populate() end)

    -- A Fetch can complete while this panel is hidden (another tab active).
    -- Rebuilding hidden rows would be wasted work, so just mark the list
    -- stale and repopulate on the next OnShow -- same "did the visible list
    -- fall behind" tracking a Refresh-button-only rebuild would otherwise
    -- miss entirely between one tab visit and the next. This one DOES
    -- invalidate the cache: a completed fetch is the one thing that writes
    -- new files into aa/scripts/.
    AA.Events:On("SCRIPT_LIST_CHANGED", function()
        Plugins:_invalidate()
        Plugins._needsRefresh = true
        if Plugins.frame and Plugins.frame:IsVisible() then Plugins:_populate() end
    end)
    f:SetScript("OnShow", function()
        if Plugins._needsRefresh then
            Plugins._needsRefresh = false
            Plugins:_populate()
        end
    end)

    self:_populate()
    return f
end

-- One-line message pseudo-row ("No plugins match this filter.", the "Hidden"
-- section header). A FRAME, not a bare FontString on the scroll child, so
-- _populate's existing teardown loop reclaims it -- a FontString parented
-- straight to the scroll child would accumulate one per render forever.
function Plugins:_makeLabelRow(text, yOff, height, withDivider)
    local row = CreateFrame("Frame", nil, self._scrollChild)
    row:SetHeight(height)
    row:SetPoint("TOPLEFT", self._scrollChild, "TOPLEFT", 0, yOff)
    row:SetPoint("TOPRIGHT", self._scrollChild, "TOPRIGHT", 0, yOff)
    if withDivider then
        local d = Theme:CreateDivider(row)
        d:SetPoint("TOPLEFT", row, "TOPLEFT", 12, 0)
        d:SetPoint("TOPRIGHT", row, "TOPRIGHT", -12, 0)
    end
    local fs = row:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(fs, withDivider and 10 or 11, "text_dim")
    fs:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 8, 2)
    fs:SetText(text)
    return row
end

-- SetAtlas on `tex`, sized to CONTAIN within a `box`x`box` square instead of
-- stretching a non-square atlas -- shared by the single-icon path and each
-- layer of a "+"-composite below, so the fit logic exists in one place.
-- Guarded: a bad atlas name here must not throw the row down.
local function applyAtlasFitted(tex, atlasName, box)
    tex:SetAtlas(atlasName)
    local ok, info = pcall(function()
        return C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(atlasName)
    end)
    if ok and type(info) == "table" and info.width and info.height
        and info.width > 0 and info.height > 0 then
        if info.width >= info.height then
            tex:SetSize(box, box * (info.height / info.width))
        else
            tex:SetSize(box * (info.width / info.height), box)
        end
    end
end

function Plugins:_makeRow(entry, yOff)
    local RC = AA.RowControls
    local row = CreateFrame("Frame", nil, self._scrollChild)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", self._scrollChild, "TOPLEFT", 0, yOff)
    row:SetPoint("TOPRIGHT", self._scrollChild, "TOPRIGHT", 0, yOff)

    local hl = row:CreateTexture(nil, "BACKGROUND")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.03)
    row:SetScript("OnEnter", function() hl:SetColorTexture(1, 1, 1, 0.08) end)
    row:SetScript("OnLeave", function() hl:SetColorTexture(1, 1, 1, 0.03) end)

    -- Icon, same slot and sizing as the Rotations row (rotations.lua:304-307)
    -- so the two tabs line up. The manager decides WHICH texture -- @icon, then
    -- our own for scripts we ship, then the question mark -- so the panel never
    -- has to know about authorship.
    local icon = row:CreateTexture(nil, "ARTWORK")
    icon:SetPoint("LEFT", 6, 0)
    -- IconFor returns a NUMBER (fileID), a STRING that is EITHER a verified
    -- atlas name OR a texture path, OR an ARRAY TABLE of those (a "+"-
    -- composite, bottom-to-top -- see script_manager.lua), PLUS a scale
    -- multiplier as its second value (from an optional trailing "*N" on
    -- @icon). The two string forms never collide: a texture path always has
    -- "\" or "/" in it and an atlas name never does, so that is what tells
    -- them apart here. SetAtlas and SetTexture+SetTexCoord are mutually
    -- exclusive ways of filling the same texture -- a SetTexCoord after
    -- SetAtlas corrupts the atlas's own coords, so the two must not both
    -- run on one texture.
    local scriptIcon, iconScale = AA.ScriptManager:IconFor(entry)
    -- No shipped script currently sets a scale (Professions and Arena PvP
    -- briefly did, at *2, then were reverted -- owner, 2026-08-20: "some
    -- textures are larger than others ... we need them all the same size
    -- ... the pet battles icon is the perfect size", i.e. every row should
    -- use ONE uniform box). The mechanism stays available for a genuine
    -- future exception; a scale > 1 would grow past the row's own height,
    -- since the anchor above is a single LEFT point rather than two
    -- opposite ones -- the `name` label (below) stays anchored to `icon`'s
    -- RIGHT edge so it would still follow.
    local box = ICON_BOX * (tonumber(iconScale) or 1)
    icon:SetSize(box, box)
    if type(scriptIcon) == "table" then
        -- COMPOSITE: `icon` (already created/sized/anchored above, so the
        -- `name` label's anchor to it below is unaffected) becomes the
        -- BOTTOM-most layer; one extra texture per remaining layer is
        -- stacked on top of it via SetAllPoints, each on its own ARTWORK
        -- sublevel so z-order follows the "+" order regardless of creation
        -- order. A layer is an atlas name, a plain fileID/path, OR a
        -- {color={r,g,b,a}} translucent wash (script_manager.lua's
        -- parseColorLayer -- not currently used by any shipped script's
        -- icon, see that function's header for why) -- IconFor already
        -- resolved each one, this just draws them. An empty table (should
        -- not happen -- IconFor never returns one) falls through to an
        -- untextured icon rather than erroring.
        for i = 1, #scriptIcon do
            local layer = scriptIcon[i]
            local tex = (i == 1) and icon
                or row:CreateTexture(nil, "ARTWORK", nil, i - 1)
            if i > 1 then tex:SetAllPoints(icon) end
            if type(layer) == "table" and layer.color then
                local r, g, b, a = layer.color[1], layer.color[2], layer.color[3], layer.color[4]
                tex:SetColorTexture(r, g, b, a)
            elseif type(layer) == "string" and not (layer:find("\\") or layer:find("/")) then
                applyAtlasFitted(tex, layer, box)
            else
                tex:SetTexture(layer)
                tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
            end
        end
    elseif type(scriptIcon) == "string" and not (scriptIcon:find("\\") or scriptIcon:find("/")) then
        -- KEEP THE SOURCE ASPECT, generically -- the slot above is square
        -- but an author can now name ANY atlas, including a non-square one
        -- (pvpqueue-chest-*-complete is 374x304). applyAtlasFitted shrinks
        -- whichever axis is longer so the art contains within the square
        -- instead of stretching. Nothing here names that atlas specifically.
        applyAtlasFitted(icon, scriptIcon, box)
    else
        icon:SetTexture(scriptIcon)
        -- Trim the stock 4px icon border, exactly as the Rotations rows do
        -- (rotation_filter.lua:100). Numeric fileIDs and texture paths only
        -- -- an atlas above sets its own coords via SetAtlas.
        icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    end

    -- Name -- keyed and looked up on slug everywhere below; the label is a
    -- display value only (see script_manager.lua: it changes after a load).
    local name = row:CreateFontString(nil, "OVERLAY")
    name:SetFont(Theme.FONT, 11, "")
    name:SetPoint("LEFT", icon, "RIGHT", 6, 0)
    name:SetJustifyH("LEFT")
    name:SetTextColor(c("text_primary"))
    do
        local rowW
        local okW, w = pcall(function() return row:GetWidth() end)
        if okW and type(w) == "number" and w > 60 then rowW = w end
        rowW = rowW or 380
        -- Reserve: icon (ICON_BOX, +6 gap) + star + heart (36) + version/author
        -- or error text (~150) + Load/Unload (66) + eye (32, doubled
        -- 2026-08-20 -- was 22 when this comment was first written), plus the
        -- gaps between them. A flagged row reserves more: the badge sits
        -- after the version, and a pending update adds a second button.
        local reserve = 274
        local fl = entry.flags
        if fl and (fl.edited or fl.orphan) then reserve = reserve + 80 end
        if fl and fl.update then reserve = reserve + 62 end
        local maxWidth = rowW - 6 - reserve - ICON_BOX - 6
        if maxWidth < 30 then maxWidth = 30 end
        RC.TruncateName(name, tostring(entry.name), maxWidth)
    end

    -- Star (auto-load) -- immediately right of the name. Plugins load additively,
    -- so this is MULTI-select (TogglePluginAutoload), unlike the single-select
    -- SCRIPT star on the Scripts tab: any number of plugins can be starred to
    -- auto-load on login. Fires SCRIPT_PREFS_CHANGED, which re-populates.
    local starred = AA.ScriptPrefs:IsPluginAutoload(entry.slug)
    local star = RC.CreateStarButton(row, starred, function()
        AA.ScriptPrefs:TogglePluginAutoload(entry.slug)
    end, starred and "Remove auto-load" or "Auto-load on login")
    star:SetPoint("LEFT", name, "RIGHT", 4, 0)

    -- Heart (favourite) -- immediately right of the star. Multiple scripts
    -- may be favourited at once, so this never clears any other row.
    local favourited = AA.ScriptPrefs:IsFavourite(entry.slug)
    local heart = RC.CreateHeartButton(row, favourited, function()
        AA.ScriptPrefs:ToggleFavourite(entry.slug)
    end, favourited and "Remove favourite" or "Add to favourites")
    heart:SetPoint("LEFT", star, "RIGHT", 4, 0)

    -- A failed script shows WHY, in place of its version/author line. Read
    -- from ScriptManager:LoadError(slug) -- never AA.API's script objects,
    -- which do not carry an error at all (a per-object copy would never be
    -- cleared after a later successful run).
    local err = AA.ScriptManager:LoadError(entry.slug)
    if err then
        local sub = row:CreateFontString(nil, "OVERLAY")
        sub:SetFont(Theme.FONT, 10, "")
        sub:SetJustifyH("LEFT")
        sub:SetPoint("LEFT", heart, "RIGHT", 8, 0)
        sub:SetText(err)
        sub:SetTextColor(c("red"))
    else
        -- Author then version, built from the SAME RowControls helpers the
        -- Rotations row uses (rotations.lua:366-374). Hand-rolling them here
        -- is what let the version text drift to text_secondary-with-no-shadow
        -- against Rotations' text_dim-with-a-shadow, which is visible with the
        -- two tabs side by side.
        local anchor = heart
        local by = RC.CreateAuthorLine(row, entry.author)
        if by then
            by:SetPoint("LEFT", anchor, "RIGHT", 8, 0)
            anchor = by
        end
        local ver = RC.CreateVersionText(row, entry.version)
        if ver then
            ver:SetPoint("LEFT", anchor, "RIGHT", 6, 0)
            anchor = ver
        end

        -- STATUS PILL ("Done" / "WIP" / "Planned"), owner 2026-08-21.
        -- Deliberately placed immediately right of the version, which is where
        -- the Season pill sits on a Rotations row -- the two panels should put
        -- the same kind of information in the same place.
        --
        -- Declared by the script itself as `-- @status WIP` (or `status: WIP`
        -- in the legacy @script block); a script that declares nothing gets no
        -- pill rather than an empty one.
        local status = RC.CreateStatusBadge(row, entry.status)
        if status then
            status:SetPoint("LEFT", anchor, "RIGHT", 6, 0)
            anchor = status
        end

        -- MARKETPLACE PROVENANCE BADGE. Set by the last Refresh (see
        -- script_manager.lua's _flags) and shown in gold, not red: none of
        -- these is an error, and red is reserved for a load failure. Without
        -- this the two states that MATTER most are invisible -- "your edit was
        -- kept, so this row is not what the marketplace has" and "there is a
        -- newer version waiting" both used to be nothing at all on screen.
        local flags = entry.flags
        local badge
        if flags then
            if flags.orphan then
                badge = "no longer entitled"
            elseif flags.edited and flags.update then
                badge = "edited, update available (" .. tostring(flags.update) .. ")"
            elseif flags.edited then
                badge = "edited"
            elseif flags.update then
                badge = "update available (" .. tostring(flags.update) .. ")"
            end
        end
        if badge then
            local b = row:CreateFontString(nil, "OVERLAY")
            b:SetFont(Theme.FONT, 10, "")
            b:SetJustifyH("LEFT")
            b:SetPoint("LEFT", anchor, "RIGHT", 6, 0)
            b:SetText(badge)
            b:SetTextColor(c("gold"))
        end
    end

    -- Eye (Hide), rightmost -- same position it holds on V1's script row,
    -- where the button cluster runs right-to-left from the eye.
    local eye = RC.CreateEyeButton(row, false, function()
        AA.ScriptPrefs:SetHidden(entry.slug, true)
    end, "Hide")
    eye:SetPoint("RIGHT", row, "RIGHT", -6, 0)

    -- Plugins load ADDITIVELY, so "is this row loaded" is per-slug (IsLoaded),
    -- NOT "is this the single active script" (GetActive) -- several plugin rows
    -- can read Unload at once.
    local isActive = AA.ScriptManager:IsLoaded(entry.slug)

    -- Gold glow on the loaded row (owner, 2026-08-01) -- the red Unload button
    -- alone was not distinct enough at a glance.
    RC.SetActiveGlow(row, isActive)

    local btn = Theme:CreateButton(row, isActive and "Unload" or "Load", 58, 18)
    btn:SetPoint("RIGHT", eye, "LEFT", -6, 0)
    btn._label:SetFont(Theme.FONT, 9, "")
    if isActive then btn:SetColor("red") end
    btn:SetScript("OnClick", function()
        if isActive then
            AA.ScriptManager:UnloadPlugin(entry.slug, "manual")
        else
            AA.ScriptManager:Load(entry.slug)
        end
        -- KEPT DELIBERATELY, despite SCRIPT_LOADED/SCRIPT_UNLOADED already
        -- repopulating on the success paths. A FAILED Load fires NEITHER event
        -- (script_manager.lua returns false, err from every failure path
        -- without firing), and a failed Load is exactly when the row must
        -- re-render -- it is what puts the error message on it. Cheap now: the
        -- discovery cache means a redundant call costs no filesystem work.
        Plugins:_populate()
    end)

    -- UPDATE, left of Load, and ONLY on a row the last Refresh flagged with a
    -- pending update -- which only happens when the local copy has been edited
    -- AND the server has a newer version. An unedited copy is refreshed by the
    -- Refresh button itself and never needs this. This is the single path in
    -- the whole system that can replace a file the user has edited, and it
    -- writes script.lua.bak first, so even a mis-click destroys nothing.
    if entry.flags and entry.flags.update then
        local upd = Theme:CreateButton(row, "Update", 58, 18)
        upd:SetPoint("RIGHT", btn, "LEFT", -4, 0)
        upd._label:SetFont(Theme.FONT, 9, "")
        upd:SetScript("OnClick", function()
            upd:SetLabel("...")
            AA.ScriptManager:UpdateOne(entry.slug, function(ok, note)
                Plugins:_invalidate()
                -- _populate rebuilds every row (this one included, so `upd` is
                -- gone by the line after) and rewrites the status line, which
                -- is why the outcome is reported AFTER it.
                Plugins:_populate()
                Plugins:_setStatus(tostring(note or (ok and "updated" or "update failed")),
                    ok and "text_dim" or "red")
            end)
        end)
    end

    return row
end

-- A hidden row is a lightweight view, not an action row: dimmed, name only,
-- and a single crossed-eye Unhide. Same shape as V1's isHidden row shortcut --
-- no star, no heart, no Load. Mirrors rotations.lua's hidden-group intent.
function Plugins:_makeHiddenRow(entry, yOff)
    local RC = AA.RowControls
    local row = CreateFrame("Frame", nil, self._scrollChild)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", self._scrollChild, "TOPLEFT", 0, yOff)
    row:SetPoint("TOPRIGHT", self._scrollChild, "TOPRIGHT", 0, yOff)
    row:SetAlpha(0.45)

    local name = row:CreateFontString(nil, "OVERLAY")
    name:SetFont(Theme.FONT, 11, "")
    name:SetPoint("LEFT", row, "LEFT", 6, 0)
    name:SetJustifyH("LEFT")
    name:SetTextColor(c("text_primary"))
    name:SetText(tostring(entry.name))

    local eye = RC.CreateEyeButton(row, true, function()
        AA.ScriptPrefs:SetHidden(entry.slug, false)
    end, "Unhide")
    eye:SetPoint("RIGHT", row, "RIGHT", -6, 0)

    return row
end

function Plugins:_populate()
    if not self._scrollChild then return end

    for _, r in ipairs(self._rows) do r:Hide(); r:SetParent(nil) end
    self._rows = {}

    local found, hidden = self:_discover()
    local yOff = -2
    if #found == 0 then
        self._rows[#self._rows + 1] =
            self:_makeLabelRow("No plugins match this filter.", yOff, ROW_H, false)
        yOff = yOff - ROW_H
    else
        for i = 1, #found do
            self._rows[#self._rows + 1] = self:_makeRow(found[i], yOff)
            yOff = yOff - ROW_H
        end
    end

    -- "Show hidden (N)" only exists while something is hidden; with nothing
    -- hidden the toggle resets so it can never come back already-on with an
    -- empty sub-list.
    if self._hiddenBtn then
        if #hidden > 0 then
            self._hiddenBtn:SetLabel(("%s hidden (%d)"):format(
                self._showHidden and "Hide" or "Show", #hidden))
            self._hiddenBtn:SetSelected(self._showHidden)
            self._hiddenBtn:Show()
        else
            self._showHidden = false
            self._hiddenBtn:SetSelected(false)
            self._hiddenBtn:Hide()
        end
    end

    if self._showHidden and #hidden > 0 then
        yOff = yOff - 6
        self._rows[#self._rows + 1] = self:_makeLabelRow("Hidden", yOff, 20, true)
        yOff = yOff - 20
        for i = 1, #hidden do
            self._rows[#self._rows + 1] = self:_makeHiddenRow(hidden[i], yOff)
            yOff = yOff - ROW_H
        end
    end

    self._setListHeight(-yOff + 2)

    -- Permanent count, same phrasing convention as rotations.lua's
    -- "%d rotation%s available". `found` is already filtered by the current
    -- search text and hidden-script exclusion (see _discover), so this is
    -- the count of what the list is ACTUALLY showing right now, not the
    -- total on disk -- matching what rotations.lua's own #found-based count
    -- means (its `found` is likewise already class/spec/text-filtered).
    self:_setStatus(("%d plugin%s available"):format(
        #found, #found == 1 and "" or "s"), "text_dim")
end

function Plugins:_setStatus(text, colorKey)
    if not self._status then return end
    self._status:SetText(text or "")
    self._status:SetTextColor(c(colorKey or "text_dim"))
end

function Plugins:Refresh()
    -- Deliberately does nothing per tick. Rebuilding rows every second would
    -- fight the search box for focus. Same reasoning as the Rotations panel.
end

AA.Panels = AA.Panels or {}
AA.Panels.Plugins = Plugins
if AA.MainWindow then AA.MainWindow:RegisterPanel("Plugins", Plugins) end
return Plugins
