-- aa/ui/row_controls.lua
-- Shared list-row controls: the star (auto-load) and heart (favourite) toggles,
-- the eye Hide/Unhide icon, the two-click-confirm red-X delete button, and the
-- version/author text bits.
--
-- VERBATIM PORT of V1's gui/row_controls.lua (owner instruction, 2026-07-29:
-- "ensure the GUI is EXACTLY the same from V1 to V2"). Same textures, same
-- atlases, same sizes, same colours, same fallback logic -- including the
-- hard-won notes below about which Blizzard asset is a FILE and which is an
-- ATLAS, which is the detail that made V1's heart render at all.
--
-- ONE DELIBERATE EXCEPTION: CreateEyeButton's icon (owner instruction,
-- 2026-08-20) now uses the built-in GM difficulty-ring "minimize" atlases
-- rather than V1's plain eye glyph -- see that function for the atlas names
-- and the fallback it still carries for a build without them.
--
-- Current callers, so this list stays honest as panels land:
--   TruncateName      -- rotations.lua, scripts.lua
--   CreateStarButton  -- rotations.lua, scripts.lua
--   CreateHeartButton -- rotations.lua, scripts.lua
--   CreateVersionText -- rotations.lua, scripts.lua
--   CreateAuthorLine  -- scripts.lua (rotations.lua inlines the same styling)
--   CreateEyeButton   -- scripts.lua (row Hide + the "Show hidden" sub-list)
--   SetActiveGlow     -- rotations.lua, scripts.lua (the loaded row)
--   CreateTierBadge   -- rotations.lua
--   CreateSeasonBadge -- rotations.lua (advanced bundles only -- a Single
--                      Button helper reads Blizzard's own recommendation and
--                      has no season of its own)
--   CreateDeleteButton -- NO CALLER YET. V2 has no delete-a-local-file flow;
--                      kept so the Plugins panel lands identical to V1.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local RowControls = {}

local WHITE8x8 = "Interface\\Buttons\\WHITE8x8"

-- === TOOLTIPS ============================================================
--
-- Two owner requests, one implementation (2026-09-05):
--   1. tooltips for the main GUI dock to the RIGHT-HAND SIDE of the window,
--      anchored the same way the Object Manager's filter pane is;
--   2. they wear the AA theme -- gold header, white body -- not the vendored
--      look these row hints used to draw in.
--
-- Widgets.ShowTooltip does BOTH, so these go through it rather than through
-- GameTooltip. That also removes the split where one window
-- showed two different tooltip styles depending on which control you hovered:
-- Blizzard's for a row badge, AA's for a settings checkbox.
--
-- Docking is decided inside ShowTooltip by walking the frame's parents, so
-- these controls keep working unchanged in the pop-outs, which are their own
-- windows and get owner-relative placement.
--
-- GameTooltip remains ONLY as the fallback for a build where widgets somehow
-- did not load: an unstyled tooltip beats no tooltip. Resolved through
-- AA.Widgets at HOVER time rather than captured at load, because this file has
-- no guaranteed load-order relationship with widgets.lua and a nil captured
-- once would disable tooltips for the whole session.
local function showTip(owner, text)
    if type(text) ~= "string" or text == "" then return false end
    local W = AA.Widgets
    if W and W.ShowTooltip then W.ShowTooltip(owner, text); return true end
    if GameTooltip then
        GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
        GameTooltip:SetText(text, 1, 1, 1)
        GameTooltip:Show()
    end
    return false
end

local function hideTip()
    local W = AA.Widgets
    if W and W.HideTooltip then W.HideTooltip() end
    if GameTooltip then GameTooltip:Hide() end
end

-- === ACTIVE-ROW GOLD GLOW ================================================
--
-- Owner request 2026-08-01: the loaded rotation / loaded script should stand
-- out more than a red Unload button does. Gold because the whole UI accent is
-- already #FFD100 (theme.lua:52) -- this is the existing accent applied to a
-- row, not a new colour.
--
-- Built as a SEPARATE child frame rather than by recolouring the row's own
-- hover texture. Both panels' rows own an `hl` BACKGROUND texture whose
-- OnEnter/OnLeave handlers hard-code its alpha (0.03 <-> 0.08), so tinting
-- that texture gold would be wiped the moment the cursor crossed the row. A
-- separate frame composes with hover instead of fighting it.
--
-- Frame level is pinned one BELOW the row's children so the edge cannot draw
-- over the star, heart, icon or Load button; the fill sits at BACKGROUND
-- sublevel 1, above the hover texture at sublevel 0.
--
-- Created lazily and cached on the row, because _populate() rebuilds every row
-- on any of four events and creating frames per rebuild would leak them.
function RowControls.SetActiveGlow(row, on)
    if type(row) ~= "table" then return end

    local glow = row._aaActiveGlow
    if not glow then
        if not on then return end   -- never build it just to hide it

        glow = CreateFrame("Frame", nil, row, "BackdropTemplate")
        glow:SetPoint("TOPLEFT", row, "TOPLEFT", 1, -1)
        glow:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -1, 1)
        glow:SetBackdrop({ edgeFile = WHITE8x8, edgeSize = 1 })
        glow:SetBackdropBorderColor(c("gold"))
        local ok, lvl = pcall(function() return row:GetFrameLevel() end)
        if ok and type(lvl) == "number" and lvl > 0 then
            pcall(function() glow:SetFrameLevel(lvl) end)
        end
        glow:EnableMouse(false)     -- must never eat the row's clicks

        local fill = glow:CreateTexture(nil, "BACKGROUND", nil, 1)
        fill:SetAllPoints()
        fill:SetColorTexture(c("gold_glow"))

        row._aaActiveGlow = glow
    end

    if on then glow:Show() else glow:Hide() end
end

-- Truncate a FontString's text with a trailing "..." so it fits `maxWidth` px
-- (binary search on GetStringWidth); if it already fits, the full text stays.
-- Used so a long name can never push the star+heart cluster off the right edge.
function RowControls.TruncateName(fs, fullText, maxWidth)
    fullText = fullText or ""
    fs:SetText(fullText)
    if not (maxWidth and maxWidth > 0) then return end
    if fs:GetStringWidth() <= maxWidth then return end
    local lo, hi, best = 1, #fullText, ""
    while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local cand = fullText:sub(1, mid) .. "..."
        fs:SetText(cand)
        if fs:GetStringWidth() <= maxWidth then best = cand; lo = mid + 1 else hi = mid - 1 end
    end
    fs:SetText(best ~= "" and best or (fullText:sub(1, 1) .. "..."))
end

-- Eye icon (Hide / Unhide). NOT a verbatim V1 port any more -- owner
-- instruction, 2026-08-20: use the built-in GM difficulty-ring "minimize"
-- atlases instead of the plain eye glyph + hand-drawn red diagonal slash.
-- The two atlases already encode hide vs show visually, so there is no
-- separate crossed/desaturated state to draw any more.
local EYE_ATLAS_HIDE = "talents-heroclass-ring-minimize-hide"   -- click = Hide
local EYE_ATLAS_SHOW = "talents-heroclass-ring-minimize-show"   -- click = Unhide
-- Fallback ONLY, feature-detected exactly like CreateStarButton below: a
-- build without these atlases gets the old plain eye glyph, desaturated +
-- slashed for the crossed (Unhide) state so the two are still distinct.
local EYE_FALLBACK = "Interface\\Icons\\INV_Misc_Eye_01"

-- Build one eye-icon button. `crossed` picks the atlas and behaviour:
--   false = HIDE atlas -> shown on every normal row, click = Hide
--   true  = SHOW atlas -> shown only in the "Show hidden" sub-list, click =
--           Unhide
function RowControls.CreateEyeButton(row, crossed, onClick, tooltipText)
    -- Doubled from 16 (owner, 2026-08-20: "the hide / unhide texture, can we
    -- double the size please") -- the "size - 3" inset below is still a
    -- fixed 3px border, not a proportional one, which reads a little
    -- thinner relative to the icon now; that is the same tradeoff every
    -- doubled icon in this session's changes makes.
    local size = 32
    local btn = CreateFrame("Button", nil, row)
    btn:SetSize(size, size)

    local icon = btn:CreateTexture(nil, "OVERLAY")
    icon:SetSize(size - 3, size - 3)
    icon:SetPoint("CENTER", 0, 0)

    local atlas = crossed and EYE_ATLAS_SHOW or EYE_ATLAS_HIDE
    local usedAtlas = false
    if icon.SetAtlas then
        usedAtlas = pcall(icon.SetAtlas, icon, atlas, false)
    end

    if not usedAtlas then
        icon:SetTexture(EYE_FALLBACK)
        icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        icon:SetVertexColor(c("text_dim"))
        icon:SetDesaturated(crossed and true or false)
        if crossed then
            local slash = btn:CreateTexture(nil, "OVERLAY", nil, 1)
            slash:SetTexture("Interface\\Buttons\\WHITE8x8")
            slash:SetVertexColor(1.0, 0.15, 0.15, 0.95)
            slash:SetSize(size * 1.2, 1.5)
            slash:SetPoint("CENTER", 0, 0)
            slash:SetRotation(math.rad(45))
        end
    end

    btn:SetScript("OnEnter", function()
        showTip(btn, tooltipText)
    end)
    btn:SetScript("OnLeave", function()
        hideTip()
    end)
    btn:SetScript("OnClick", onClick)
    return btn
end

-- Tiny red-X delete button with an inline two-click confirm (instead of a
-- modal dialog): 1st click arms (brighter red "X?" for ~2s), 2nd click within
-- that window calls `deleteFn` (must return true on success / falsy on
-- refusal-or-failure); anything else (timeout, a refused/failed delete)
-- disarms back to the dim idle "x".
function RowControls.CreateDeleteButton(row, deleteFn)
    local btn = CreateFrame("Button", nil, row)
    btn:SetSize(14, 18)
    local lbl = btn:CreateFontString(nil, "OVERLAY")
    lbl:SetFont(Theme.FONT, 10, "OUTLINE")
    lbl:SetPoint("CENTER", 0, 0)
    lbl:SetText("x")
    local IDLE_R, IDLE_G, IDLE_B, IDLE_A = 0.75, 0.20, 0.20, 0.9
    lbl:SetTextColor(IDLE_R, IDLE_G, IDLE_B, IDLE_A)
    btn._label = lbl

    local armed = false
    local function disarm()
        armed = false
        lbl:SetText("x")
        lbl:SetTextColor(IDLE_R, IDLE_G, IDLE_B, IDLE_A)
    end
    btn:SetScript("OnClick", function()
        if armed then
            local ok = deleteFn()
            if not ok then disarm() end
        else
            armed = true
            lbl:SetText("X?")
            lbl:SetTextColor(c("red"))
            C_Timer.After(2, function() if armed then disarm() end end)
        end
    end)
    btn:SetScript("OnEnter", function() if not armed then lbl:SetTextColor(c("red")) end end)
    btn:SetScript("OnLeave", function() if not armed then lbl:SetTextColor(IDLE_R, IDLE_G, IDLE_B, IDLE_A) end end)
    return btn
end

-- Star (auto-load) toggle. Filled/gold = auto-load on login; outline = not.
-- Uses the AH favorite atlases (feature-detected via SetAtlas -- older clients
-- without that atlas fall back to a fixed texture, desaturated+dimmed for the
-- outline state). Small (~14px), clickable, with a tooltip.
local STAR_ATLAS_ON  = "auctionhouse-icon-favorite"
local STAR_ATLAS_OFF = "auctionhouse-icon-favorite-off"
local STAR_FALLBACK  = "Interface\\Common\\FavoritesIcon"

-- Build one star-icon button. `filled` = current auto-load state (true = gold
-- filled star, false = grey outline). `onClick` toggles the backend flag and
-- should re-render (the caller re-populates the panel so single-select
-- clearing on other rows shows up immediately). `tooltipText` is the caller's
-- pre-computed text for the CURRENT state (e.g. "Auto-load on login" when
-- outlined, "Remove auto-load" when filled).
function RowControls.CreateStarButton(row, filled, onClick, tooltipText)
    local size = 14
    local btn = CreateFrame("Button", nil, row)
    btn:SetSize(size, size)

    local icon = btn:CreateTexture(nil, "OVERLAY")
    icon:SetAllPoints()
    btn._icon = icon

    local function applyState(isFilled)
        local atlas = isFilled and STAR_ATLAS_ON or STAR_ATLAS_OFF
        local usedAtlas = false
        if icon.SetAtlas then
            usedAtlas = pcall(icon.SetAtlas, icon, atlas, false)
        end
        if not usedAtlas then
            -- Fallback: fixed filled-star texture, dimmed + desaturated for the
            -- "off" (outline) state so the two are still visually distinct.
            icon:SetTexture(STAR_FALLBACK)
            icon:SetTexCoord(0, 1, 0, 1)
            if icon.SetDesaturated then pcall(icon.SetDesaturated, icon, not isFilled) end
            icon:SetVertexColor(1, 1, 1, isFilled and 1 or 0.4)
        else
            icon:SetVertexColor(1, 1, 1, 1)
        end
    end
    btn._applyState = applyState
    applyState(filled and true or false)

    btn:SetScript("OnEnter", function()
        showTip(btn, tooltipText)
    end)
    btn:SetScript("OnLeave", function()
        hideTip()
    end)
    btn:SetScript("OnClick", onClick)
    return btn
end

-- Heart (favourite) toggle. Filled/red = favourited; outline/dim = not --
-- mirrors CreateStarButton's on/off convention. UNLIKE the star (single-select
-- auto-load), MULTIPLE items may be favourited at once, so this never clears
-- any other row -- it's a plain per-item flip, wired by the caller.
--
-- SOURCED FROM BLIZZARD'S OWN UI (Gethe/wow-ui-source, 2026-07-21):
--
--     Blizzard_UIPanels_Game/Mainline/FriendshipStatusBar.xml
--     <Texture file="Interface\Common\friendship-heart" parentKey="icon">
--         <Size x="32" y="32"/>
--
-- That is the ONLY heart Blizzard ships. A search of the whole UI source for
-- atlas="heart*" returns nothing heart-SHAPED -- every hit is either
-- heartofazeroth-* (Azerite ring/glass/rune art) or hearthsteel-* (the shop
-- currency coin). So there is no heart atlas to find.
--
-- It also explains the bug that cost V1 a session: "friendship-heart" WAS in an
-- earlier candidate list, but it was being fed to C_Texture.GetAtlasInfo -- the
-- ATLAS API. It is not an atlas, it is a FILE, so the lookup returned nil every
-- time and every row fell through to the drawn-primitives fallback. Right name,
-- wrong API.
--
-- Blizzard uses it at 32x32 with no texCoords, i.e. a plain square texture, so
-- it scales cleanly to our 14px row size with full 0-1 coords.
local HEART_TEXTURE = "Interface\\Common\\friendship-heart"

-- Kept ONLY as insurance for a build where that file is absent. Two soft circles
-- plus a rotated WHITE8x8 point, all of which ship everywhere, so a heart always
-- renders rather than leaving a blank square.
local HEART_CIRCLE = "Interface\\CHARACTERFRAME\\TempPortraitAlphaMask"
local HEART_SQUARE = "Interface\\Buttons\\WHITE8x8"

-- Build one heart toggle button. `filled` = current favourite state (true = solid
-- red, false = dim grey). `onClick` toggles the backend flag + re-renders.
-- `tooltipText` = the caller's text for the CURRENT state. 14px, aligns with the
-- star when the two sit side by side.
function RowControls.CreateHeartButton(row, filled, onClick, tooltipText)
    local btn = CreateFrame("Button", nil, row)
    btn:SetSize(14, 14)

    local parts = {}

    -- Blizzard's own heart file first. GetTexture() coming back non-nil is the
    -- confirmation it actually loaded -- a missing file leaves it nil, which is
    -- what sends us to the drawn fallback below.
    local icon = btn:CreateTexture(nil, "OVERLAY")
    -- friendship-heart has transparent padding baked around the glyph, so at
    -- SetAllPoints (14px) the visible heart reads noticeably SMALLER than the
    -- star's atlas (which fills its whole box). Oversize the texture and center
    -- it so the heart's visual weight matches the star sitting next to it. The
    -- button FRAME stays 14x14 (see SetSize above) so row spacing/anchoring is
    -- unchanged -- only the drawn glyph grows.
    icon:SetPoint("CENTER", btn, "CENTER", 0, 0)
    icon:SetSize(22.5, 22.5)
    local loaded = false
    pcall(function()
        icon:SetTexture(HEART_TEXTURE)
        loaded = icon:GetTexture() ~= nil
    end)

    if loaded then
        parts[1] = icon
    else
        icon:Hide()
        if AA.Log then
            AA.Log:Debug("RowControls", "Favourite heart: %s did not load, drawing one.", HEART_TEXTURE)
        end
        -- Drawn fallback: bottom point (diamond) + two overlapping lobes.
        local function part(tex, w, h, ox, oy, rot)
            local t = btn:CreateTexture(nil, "OVERLAY")
            t:SetTexture(tex)
            t:SetSize(w, h)
            t:SetPoint("CENTER", btn, "CENTER", ox, oy)
            if rot then t:SetRotation(rot) end
            parts[#parts + 1] = t
        end
        part(HEART_SQUARE, 8, 8, 0, -1.5, math.rad(45))
        part(HEART_CIRCLE, 8, 8, -2.3, 2.3)
        part(HEART_CIRCLE, 8, 8, 2.3, 2.3)
    end
    btn._parts = parts

    local function applyState(isFilled)
        for _, t in ipairs(parts) do
            -- Desaturate BEFORE tinting for the off state. friendship-heart is
            -- already a red heart and vertex colour MULTIPLIES, so tinting it
            -- grey without desaturating gives a muddy dark red, not grey. The
            -- drawn fallback's parts are white, where this is a harmless no-op.
            if t.SetDesaturated then pcall(t.SetDesaturated, t, not isFilled) end
            if isFilled then
                t:SetVertexColor(c("red"))               -- favourited: solid red
            else
                t:SetVertexColor(0.55, 0.55, 0.55, 0.9)  -- not: visible dim grey
            end
        end
    end
    btn._applyState = applyState
    applyState(filled and true or false)

    btn:SetScript("OnEnter", function()
        showTip(btn, tooltipText)
    end)
    btn:SetScript("OnLeave", function()
        hideTip()
    end)
    btn:SetScript("OnClick", onClick)
    return btn
end

-- === TIER BADGE ==========================================================
--
-- NOT a V1 component -- V1 had no tiers. Owner brief (2026-07-29): make the
-- ADVANCED label "a diamond shiny blue... look like rare as fuck".
--
-- So it is built as a WoW item-quality marker, because that is the visual
-- language the game already uses for "this one is better" and the one a player
-- reads instantly. EPIC purple, Blizzard's 0.64/0.21/0.93 (|cffa335ee) --
-- started as rare blue, moved up a tier on owner instruction (2026-07-30).
--
-- The gem is four textures, no art assets: a rotated WHITE8x8 square makes the
-- diamond, a darker one behind it makes the bevel edge, a small bright facet
-- sits top-left, and a white glint pulses over the top. All four ship with
-- every client, so there is nothing to fail to load.
--
-- The glint lives in its OWN frame so the alpha animation can run on the frame
-- rather than on a texture. Animating a frame's alpha is the form that works
-- everywhere; per-texture animation targets need SetTarget, which is not
-- reliable across builds.
-- Keyed by rotation KIND, not by tier. A Single Button Rotation Helper lives in
-- the basic TIER but is its own kind of thing, so the caller passes
-- "single_button" and the gem says so (owner, 2026-08-06).
--
-- Colours are the client's own item-quality ramp, which is the whole point of
-- the gem: advanced = epic purple, basic = rare blue, single button = common
-- grey/white. Basic moved OFF grey when single button took it.
local QUALITY = {
    -- key         = { r, g, b, label }
    advanced      = { 0.64, 0.21, 0.93, "ADVANCED" },      -- epic
    basic         = { 0.00, 0.44, 0.87, "BASIC" },         -- rare
    single_button = { 0.78, 0.78, 0.78, "SINGLE BUTTON" }, -- common
    -- AA-authored bundles, generated from the 12.1 priority data.
    --
    -- Distinct from advanced, but the label says WHO WROTE IT, never a season.
    -- Two earlier attempts were both wrong and in opposite directions: an orange
    -- "AA SEASON 2" gem duplicated the yellow Season 2 pill the row already
    -- carries, and rendering it identically to advanced made a generated row
    -- indistinguishable from the VENDORED bundle for the same spec -- so the
    -- list showed two matching rows per spec and looked like the vendored one
    -- had been replaced. It had not; they are different folders.
    generated     = { 0.00, 0.80, 0.60, "AA" },            -- teal, unused elsewhere
}

local WHITE = "Interface\\Buttons\\WHITE8x8"

function RowControls.CreateTierBadge(parent, tier)
    local q = QUALITY[tostring(tier):lower()] or QUALITY.basic
    local r, g, b, label = q[1], q[2], q[3], q[4]
    local shiny = (tostring(tier):lower() == "advanced")

    local badge = CreateFrame("Frame", nil, parent)
    badge:SetHeight(14)

    local GEM = 9

    -- Bevel: a slightly larger diamond behind, darkened. Gives the gem an edge
    -- instead of leaving it a flat lozenge.
    local edge = badge:CreateTexture(nil, "ARTWORK")
    edge:SetTexture(WHITE)
    edge:SetSize(GEM + 2.5, GEM + 2.5)
    edge:SetPoint("LEFT", badge, "LEFT", GEM / 2 + 1, 0)
    edge:SetRotation(math.rad(45))
    edge:SetVertexColor(r * 0.35, g * 0.35, b * 0.35, 1)

    -- The gem itself.
    local gem = badge:CreateTexture(nil, "ARTWORK", nil, 1)
    gem:SetTexture(WHITE)
    gem:SetSize(GEM, GEM)
    gem:SetPoint("CENTER", edge, "CENTER", 0, 0)
    gem:SetRotation(math.rad(45))
    gem:SetVertexColor(r, g, b, 1)

    -- Facet: a small brighter diamond offset up-left, so the gem reads as lit
    -- from above rather than as a solid blue square on its corner.
    local facet = badge:CreateTexture(nil, "ARTWORK", nil, 2)
    facet:SetTexture(WHITE)
    facet:SetSize(GEM * 0.42, GEM * 0.42)
    facet:SetPoint("CENTER", gem, "CENTER", -1.4, 1.4)
    facet:SetRotation(math.rad(45))
    facet:SetVertexColor(
        math.min(1, r + 0.55), math.min(1, g + 0.45), math.min(1, b + 0.30), 0.95)

    if shiny then
        -- Pulsing glint. Own frame so the animation is a frame alpha.
        local glintFrame = CreateFrame("Frame", nil, badge)
        glintFrame:SetAllPoints(badge)
        local glint = glintFrame:CreateTexture(nil, "OVERLAY")
        glint:SetTexture(WHITE)
        glint:SetSize(GEM * 0.30, GEM * 0.30)
        glint:SetPoint("CENTER", gem, "CENTER", -1.4, 1.4)
        glint:SetRotation(math.rad(45))
        glint:SetVertexColor(1, 1, 1, 1)

        local ok = pcall(function()
            local ag = glintFrame:CreateAnimationGroup()
            local a = ag:CreateAnimation("Alpha")
            a:SetFromAlpha(0.15)
            a:SetToAlpha(1.0)
            a:SetDuration(1.1)
            a:SetSmoothing("IN_OUT")
            ag:SetLooping("BOUNCE")
            ag:Play()
            badge._glintAnim = ag
        end)
        if not ok then
            -- No animation API: leave the glint at a fixed mid alpha rather
            -- than a hard white dot.
            glintFrame:SetAlpha(0.55)
        end
        badge._glint = glintFrame
    end

    local text = badge:CreateFontString(nil, "OVERLAY")
    text:SetFont(Theme.FONT, 9, "OUTLINE")
    text:SetPoint("LEFT", edge, "RIGHT", 5, 0)
    text:SetText(label)
    if shiny then
        -- Brighten the text off the fill colour: 0070dd at 9pt on a dark panel
        -- is legible but flat, and this is meant to catch the eye.
        text:SetTextColor(math.min(1, r + 0.22), math.min(1, g + 0.22), math.min(1, b + 0.10))
        text:SetShadowColor(r, g, b, 0.85)
        text:SetShadowOffset(0, 0)
    else
        text:SetTextColor(r, g, b)
    end
    badge._text = text

    badge:SetWidth(GEM + 7 + text:GetStringWidth())
    return badge
end

-- PvP badge -- the arena icon, shown right of the heart.
--
-- Place the PvP badge after the heart and show its rotation type on hover.
--
-- 236326 is Interface\Icons\achievement-arena-2v2-4. Passed as a NUMERIC file
-- id rather than a path string: the path form is the one that silently renders
-- nothing when the case or separator is wrong, and the id cannot be misspelled.
--
-- No fallback art. Unlike the heart (whose Blizzard file genuinely went missing
-- between builds -- see CreateHeartButton), this is a plain icon in the game's
-- own atlas; if it ever fails to load, a missing badge is cosmetic and silent
-- is the right failure. GetTexture() is still checked so a nil load leaves the
-- frame sized but empty rather than throwing.
-- Generic 14px icon badge with a hover tooltip. CreatePvPBadge and
-- CreateSBRBadge are both thin wrappers -- there are now two of these on a row
-- and a third would have been the point where three near-identical copies
-- started drifting apart.
--
-- `fileID` is a NUMERIC texture file id, never a path string: the path form is
-- the one that silently renders nothing when the case or a separator is wrong,
-- and an id cannot be misspelled.
function RowControls.CreateIconBadge(parent, fileID, tooltipText)
    local badge = CreateFrame("Frame", nil, parent)
    badge:SetSize(14, 14)
    badge:EnableMouse(true)

    local icon = badge:CreateTexture(nil, "ARTWORK")
    icon:SetAllPoints()
    pcall(function() icon:SetTexture(fileID) end)
    -- Trim the stock icon border so it reads as a crisp 14px glyph next to the
    -- heart rather than a shrunken framed portrait.
    pcall(function() icon:SetTexCoord(0.08, 0.92, 0.08, 0.92) end)
    badge._icon = icon

    badge:SetScript("OnEnter", function(self)
        showTip(self, tooltipText or "")
    end)
    badge:SetScript("OnLeave", function()
        hideTip()
    end)

    return badge
end

-- 6718291 = Interface\Spellbook\ui-spellbook-onebutton. Marks a Single
-- Button Rotation Helper (owner, 2026-08-06).
function RowControls.CreateSBRBadge(parent, tooltipText)
    return RowControls.CreateIconBadge(parent, 6718291,
        tooltipText or "Single Button Rotation Helper")
end

-- CONTENT-TYPE BADGES (owner, 2026-08-21: "we also need to correctly tag each
-- rotation as PvP, M+, PvE, Raid.... we have PvP already tagged via icon and
-- tooltip! just need the others doing, ill look for some icons").
--
-- === PUT ICON FILE IDS HERE ===============================================
--
-- One table, one place. `icon` is a NUMERIC texture file id -- never a path
-- string, because a path that is wrong by one character renders NOTHING and
-- fails silently, which is the failure mode this whole codebase keeps getting
-- bitten by. Drop an id in and the badge switches from text to art on the next
-- reload; nothing else needs touching.
--
-- pvp is seeded with the id the existing PvP badge already uses, so the four
-- read consistently from day one.
-- THREE TYPES, NOT FOUR (owner, 2026-08-21: "M+ and Raid are PVE, so just have
-- PvP, Raid, M+"). A separate "PvE" tag was redundant -- both PvE tags already
-- say PvE -- and it was duplicated data besides: the generated PvE and Raid
-- priorities came from the SAME single-target source list and were identical
-- line for line.
--
-- `trim` IS THE ONE THAT BITES. A standard Interface\Icons\ file is 64x64 with a
-- baked-in border, so it needs the 0.08-0.92 crop to read as a clean glyph --
-- that is what the PvP badge does. UI art from elsewhere (the 32x32 dungeon and
-- raid textures) has NO border, so cropping 8% off it eats the artwork instead.
-- Per-type trim, defaulting to the bordered-icon crop.
--
-- `icon` should be a NUMERIC file id. A PATH that is wrong by one character
-- renders nothing AND still reports itself back from GetTexture(), so the
-- text-pill fallback below cannot detect it -- a bad path fails silently and
-- invisibly, which is the exact failure mode this codebase keeps getting caught
-- by. A bad numeric id resolves to nil and DOES fall back cleanly.
-- `atlas` beats `icon` when present. An ATLAS is a named region of a packed
-- sheet and carries its own coordinates, so it needs NO trim -- SetTexCoord on
-- an atlas texture actively fights the atlas's own coords and mangles it.
--
-- A table value on `atlas` is FACTION-KEYED (owner, 2026-08-21: Alliance and
-- Horde assault banners for the PvP tag). Resolved at draw time from
-- UnitFactionGroup, defaulting to Alliance for Neutral/unknown -- a Pandaren who
-- has not picked yet still gets a badge rather than a hole.
RowControls.CONTENT_TYPES = {
    pvp = {
        label = "PvP", tooltip = "PvP rotation - arenas and battlegrounds",
        atlas = { Alliance = "AllianceAssaultsMapBanner",
                  Horde    = "HordeAssaultsMapBanner" },
        icon = 236326,                        -- fallback: Interface\Icons\achievement-arena-2v2-4
        trim = { 0.08, 0.92, 0.08, 0.92 },    -- applies to the ICON fallback only
        size = 32,
    },
    mplus = {
        label = "M+", tooltip = "Mythic+ rotation - dungeons",
        atlas = "Dungeon",                    -- 32x32, verified in client
        size = 32,
    },
    raid = {
        label = "Raid", tooltip = "Raid rotation - single-target priority",
        atlas = "Raid",                       -- 32x32, verified in client
        size = 32,
    },
    solar = {
        label = "Solar", tooltip = "Engine rotation",
        -- Atlas name supplied by the owner. If this build has no such atlas the
        -- badge degrades to the "Solar" text pill rather than a blank gap --
        -- CreateContentBadge feature-detects with pcall and then re-checks
        -- GetAtlas(), so an unresolved name falls through instead of drawing
        -- nothing. That is why it is safe to set without a client probe.
        atlas = "ui_adv_health",
        size = 32,
    },
    basic = {
        label = "Basic", tooltip = "One button rotation",
        -- NO atlas and NO icon, deliberately. Every atlas above carries a
        -- "verified in client" note because an unverified atlas name draws
        -- nothing; rather than guess one, this uses the TEXT PILL fallback that
        -- CreateContentBadge already provides for exactly this case. The pill is
        -- self-sizing (height 13, width from the string), so it needs no `size`.
    },
    forever = {
        label = "Forever", tooltip = "Forever rotation - Classic levelling",
        -- TEXT PILL, for the same reason as `basic` above: no atlas name has
        -- been verified in a Classic client for this, and an unverified atlas
        -- draws nothing at all. The pill is self-sizing, so no `size`.
    },
}

-- Deliberate order, so a row carrying several always lays them out the same way
-- regardless of the order the manifest happened to list them in.
-- pvp/mplus/raid are what the rotation is FOR; basic and solar say what it IS
-- (a one-button helper, a vendored engine bundle), so they sort after.
RowControls.CONTENT_ORDER = { "pvp", "mplus", "raid", "basic", "forever", "solar" }

-- Icon when one is configured, TEXT PILL when it is not.
--
-- The fallback is the point: with no icon id this still renders a readable
-- "M+" / "Raid" / "PvE" chip today rather than a 14px hole, and a mistyped id
-- degrades to text instead of vanishing. Same shape as CreateSeasonBadge, which
-- is already the house style for a small labelled chip.
function RowControls.CreateContentBadge(parent, kind, tooltipText)
    local def = RowControls.CONTENT_TYPES[kind]
    if not def then return nil end

    if def.atlas or def.icon then
        local badge = CreateFrame("Frame", nil, parent)
        local size = def.size or 14
        badge:SetSize(size, size)
        badge:EnableMouse(true)

        local icon = badge:CreateTexture(nil, "ARTWORK")
        icon:SetAllPoints()

        -- ATLAS FIRST. Feature-detected exactly like CreateEyeButton: a build
        -- without SetAtlas, or without this atlas name, must fall through to the
        -- icon rather than draw nothing.
        local drew = false
        local atlas = def.atlas
        if type(atlas) == "table" then
            local faction
            pcall(function() faction = UnitFactionGroup("player") end)
            atlas = atlas[faction] or atlas.Alliance
        end
        if atlas and icon.SetAtlas then
            drew = pcall(icon.SetAtlas, icon, atlas, false)
            -- pcall succeeding only means it did not error; confirm it resolved.
            if drew then
                local got
                pcall(function() got = icon:GetAtlas() end)
                drew = (got ~= nil)
            end
        end

        if not drew then
            pcall(function() icon:SetTexture(def.icon) end)
            -- Per-type crop, and ONLY for the icon path -- an atlas carries its
            -- own coordinates and SetTexCoord would fight them.
            local t = def.trim or { 0.08, 0.92, 0.08, 0.92 }
            pcall(function() icon:SetTexCoord(t[1], t[2], t[3], t[4]) end)
        end
        badge._icon = icon

        badge:SetScript("OnEnter", function(self)
            showTip(self, tooltipText or def.tooltip or def.label)
        end)
        badge:SetScript("OnLeave", function()
            hideTip()
        end)

        -- Anything actually resolved? An atlas that drew counts; otherwise a
        -- NUMERIC id that resolved counts. Neither -> fall through to the text
        -- pill rather than leaving a blank gap. This cannot catch a bad PATH --
        -- see the note on CONTENT_TYPES.
        local ok = drew
        if not ok then
            pcall(function() ok = icon:GetTexture() and true or false end)
        end
        if ok then return badge end
        badge:Hide()
    end

    local badge = CreateFrame("Frame", nil, parent)
    badge:SetHeight(13)
    badge:EnableMouse(true)

    local bg = badge:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture(WHITE)
    bg:SetAllPoints()
    bg:SetVertexColor(1, 1, 1, 0.05)

    local text = badge:CreateFontString(nil, "OVERLAY")
    text:SetFont(Theme.FONT, 9, "")
    text:SetPoint("CENTER", badge, "CENTER", 0, 0)
    text:SetText(def.label)
    text:SetTextColor(c("text_secondary"))
    badge._text = text
    badge:SetWidth(text:GetStringWidth() + 10)

    badge:SetScript("OnEnter", function(self)
        showTip(self, tooltipText or def.tooltip or def.label)
    end)
    badge:SetScript("OnLeave", function()
        hideTip()
    end)

    return badge
end

-- Kept for its existing callers (the tier-inferred PvP mark on advanced rows).
-- DELEGATES to CreateContentBadge so the faction assault banners, the size and
-- the fallback behaviour are defined in exactly one place -- two copies of this
-- would drift the moment one of them got a new atlas.
function RowControls.CreatePvPBadge(parent, tooltipText)
    return RowControls.CreateContentBadge(parent, "pvp", tooltipText or "PvP Rotation")
end

-- Season pill ("Season 2"), shown immediately right of the version text.
--
-- WHY IT EXISTS (owner, 2026-08-18). A vendored rotation is a snapshot of what
-- the engine shipped on the day it was captured, and nothing on the row said which
-- day that was. When the Season 2 dump landed, five bundles were refreshed and
-- thirty were not -- a difference that was only visible by diffing two dumps
-- against each other. The pill puts it on the row.
--
-- CURRENT is highlighted, not merely labelled: the newest season paints in the
-- UI accent gold (#FFD100, theme.lua:78) and every older one in text_dim, so
-- "which of these is stale" is answered by scanning for the grey ones rather
-- than by reading each label. CURRENT_SEASON below is the only thing to bump
-- when Season 3 arrives -- the manifests then re-tint themselves.
--
-- The label is drawn VERBATIM from the bundle's rotation.json. This function
-- deliberately does not parse it into a number or validate it against a list:
-- the manifest is the record of what a bundle is, and a season it doesn't
-- recognise should render as written rather than be silently dropped.
--
-- Returns nil (creates nothing) when `season` is missing/empty -- same rule as
-- CreateVersionText, so a bundle with no season recorded shows no pill instead
-- of an empty one. The caller owns positioning.
RowControls.CURRENT_SEASON = "Season 2"

-- === SCRIPT STATUS PILL ==================================================
--
-- Owner, 2026-08-21: "for scripts... can we add a little tag too.. 'Done' 'WIP'
-- 'Planned'? ... i want it to look similar to the 'Season 2' tag we have".
--
-- Same shape as CreateSeasonBadge below -- flat tinted fill, 9pt label, height
-- 13, width from the string -- so the two read as one family rather than two
-- people's ideas of a chip.
--
-- Colour carries the meaning, because that is what makes a LIST scannable:
-- green reads finished, amber reads in-flight, grey reads not-started. Same
-- reasoning as the season pill painting the current season gold and older ones
-- dim -- you answer "what is left to do" by scanning for colour, not by reading
-- every row.
--
-- Aliases are accepted because the value is hand-typed in a script header and
-- "in progress" is the obvious thing to write.
RowControls.SCRIPT_STATUS = {
    done      = { label = "Done",    r = 0.20, g = 0.85, b = 0.35 },
    complete  = { label = "Done",    r = 0.20, g = 0.85, b = 0.35 },
    finished  = { label = "Done",    r = 0.20, g = 0.85, b = 0.35 },
    wip       = { label = "WIP",     r = 1.00, g = 0.65, b = 0.10 },
    ["in progress"] = { label = "WIP", r = 1.00, g = 0.65, b = 0.10 },
    progress  = { label = "WIP",     r = 1.00, g = 0.65, b = 0.10 },
    planned   = { label = "Planned", r = 0.45, g = 0.45, b = 0.50 },
    todo      = { label = "Planned", r = 0.45, g = 0.45, b = 0.50 },
    ["not started"] = { label = "Planned", r = 0.45, g = 0.45, b = 0.50 },
}

-- Returns nil (creates nothing) when `status` is missing or empty -- same rule
-- as CreateSeasonBadge, so a script that declares nothing shows no pill rather
-- than an empty one. The caller owns positioning.
function RowControls.CreateStatusBadge(parent, status, tooltipText)
    if type(status) ~= "string" or status == "" then return nil end

    local key = status:lower():gsub("^%s+", ""):gsub("%s+$", "")
    local def = RowControls.SCRIPT_STATUS[key]
    -- An unrecognised value is DISPLAYED VERBATIM rather than dropped: the
    -- script header is the record of what a script is, and silently hiding a
    -- status someone deliberately typed would be worse than showing it plainly.
    local label = def and def.label or status
    local r = def and def.r or 0.45
    local g = def and def.g or 0.45
    local b = def and def.b or 0.50

    local badge = CreateFrame("Frame", nil, parent)
    badge:SetHeight(13)
    badge:EnableMouse(true)

    local bg = badge:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture(WHITE8x8)
    bg:SetAllPoints()
    bg:SetVertexColor(r, g, b, 0.15)

    local text = badge:CreateFontString(nil, "OVERLAY")
    text:SetFont(Theme.FONT, 9, "")
    text:SetPoint("CENTER", badge, "CENTER", 0, 0)
    text:SetText(label)
    text:SetTextColor(r, g, b)
    badge._text = text
    badge:SetWidth(text:GetStringWidth() + 10)

    badge:SetScript("OnEnter", function(self)
        showTip(self, tooltipText or ("Status: " .. label))
    end)
    badge:SetScript("OnLeave", function()
        hideTip()
    end)

    return badge
end

function RowControls.CreateSeasonBadge(parent, season, tooltipText)
    if not season or season == "" then return nil end

    local current = (season == RowControls.CURRENT_SEASON)
    local badge = CreateFrame("Frame", nil, parent)
    badge:SetHeight(13)
    badge:EnableMouse(true)

    -- Flat tinted fill, no art asset -- WHITE8x8 ships with every client, same
    -- reasoning as the tier gem above.
    local bg = badge:CreateTexture(nil, "BACKGROUND")
    bg:SetTexture(WHITE)
    bg:SetAllPoints()
    if current then
        bg:SetVertexColor(1.0, 0.82, 0.0, 0.15)   -- cyan_bg / gold at 15%
    else
        bg:SetVertexColor(1, 1, 1, 0.05)          -- divider
    end

    local text = badge:CreateFontString(nil, "OVERLAY")
    text:SetFont(Theme.FONT, 9, "")
    text:SetPoint("CENTER", badge, "CENTER", 0, 0)
    text:SetText(season)
    if current then
        text:SetTextColor(1.0, 0.82, 0.0)         -- gold
    else
        text:SetTextColor(0.33, 0.33, 0.33)       -- text_dim
    end
    badge._text = text

    badge:SetWidth(text:GetStringWidth() + 10)

    -- The one row tooltip with two parts, so it uses the title/body form: the
    -- season is the HEADER (gold) and the staleness warning is body text
    -- (white). Widgets.ShowTooltip hides the body when there is none, which is
    -- the `current` case.
    badge:SetScript("OnEnter", function(self)
        local W = AA.Widgets
        local header = tooltipText or (season .. " rotation")
        local note = (not current)
            and ("Captured before " .. RowControls.CURRENT_SEASON
                 .. " -- not yet refreshed.")
            or nil
        if W and W.ShowTooltip then
            W.ShowTooltip(self, note, { title = header })
        elseif GameTooltip then
            GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
            GameTooltip:SetText(header, 1, 1, 1)
            if note then GameTooltip:AddLine(note, 0.7, 0.7, 0.7, true) end
            GameTooltip:Show()
        end
    end)
    badge:SetScript("OnLeave", function()
        hideTip()
    end)

    return badge
end

-- Version badge ("v<version>"), shown immediately right of some anchor (the
-- star/heart cluster). The caller still owns positioning (SetPoint) since every
-- panel anchors it to a different neighbour; this only builds the text object so
-- panels can't drift on font/size/colour. Returns nil (creates nothing) when
-- `version` is missing/empty, so a row without one never renders a bare "v".
function RowControls.CreateVersionText(parent, version)
    if not version or version == "" then return nil end
    local ver = parent:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(ver, 10, "text_dim")
    ver:SetText("v" .. version)
    return ver
end

-- "by <author>" subtitle line, shown underneath a row's title (10pt,
-- text_secondary, no shadow). `suffix`, if given, is appended verbatim after the
-- author -- still only when an author is present, so a row with no author never
-- shows a dangling suffix. As with CreateVersionText, the caller positions the
-- result; returns nil when `author` is missing/empty so callers never render
-- "by nil" and can skip anchoring entirely.
function RowControls.CreateAuthorLine(parent, author, suffix)
    if not author or author == "" then return nil end
    local el = parent:CreateFontString(nil, "OVERLAY")
    el:SetFont(Theme.FONT, 10, "")
    el:SetJustifyH("LEFT")
    el:SetTextColor(c("text_secondary"))
    el:SetText("by " .. author .. (suffix or ""))
    return el
end

AA.RowControls = RowControls
return RowControls
