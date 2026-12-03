-- aa/ui/panels/travel.lua
-- "Travel" tab, three sections:
--
--   1. Go To Nearest  -- a service picker (Bank, Mailbox, Vendor, Repair,
--                        Flight Master), Go, Stop, and the route status line.
--   2. Cities         -- a picker of hubs whose coordinates come out of
--                        aa/data/service_npcs.lua, coloured by faction.
--   3. Saved Locations-- name + x/y/z + map id, captured from where the
--                        character is standing, persisted per character.
--
-- The path-overlay toggle used to live here; it is Settings > Travel now.
-- (This line named a "Navigation" sub-tab until 2026-09-26. No such sub-tab
-- exists: Settings.SUB_TABS carries a Travel entry wired to _buildNavigation --
-- the builder kept its name, the tab was relabelled -- so the directions here
-- pointed at a page a user cannot find. The sub-tab's own section HEADER now
-- reads "Travel" as well (settings.lua:1025, decided in the same pass) and the
-- page carries its own line saying which of the two Travels it is, so nothing
-- disagrees any more. (This paragraph recorded that disagreement as open and
-- deferred it to the owner until the final review on 2026-09-26; it had already
-- been settled by a concurrent lane, which is the same
-- comment-describes-a-dead-state defect this batch exists to fix.)
-- tools/test_main_window_tabs.lua
-- now checks every sub-tab named in a breadcrumb in these files against the
-- real SUB_TABS list, so this cannot rot again unnoticed.)
--
-- Everything routes through AANav (see aa/systems/travel.lua) even for a target
-- a few yards away -- the reason to route a short hop is not distance, it is
-- that the corridor is collision-checked.
--
-- === WHY THIS FILE IS BUILT OUT OF _build* FUNCTIONS =====================
--
-- PUC-Lua 5.1 allows 200 locals per function (tools/check_lua51.py), and three
-- sections of controls in one Create() is exactly where that ceiling gets hit.
-- aa/ui/panels/settings.lua is split for the same reason and is the pattern
-- copied here: each builder takes the scroll content frame plus the current y,
-- lays out downward, and returns the new y.
--
-- === TWO TRAPS THIS FILE DELIBERATELY AVOIDS ============================
--
--   1. Theme:CreateButton draws its own FontString and never calls
--      SetFontString, so Button:SetText() on one is a SILENT NO-OP -- the text
--      goes into a widget nothing renders. Every relabel here uses
--      :SetLabel(), which is the method that exists.
--   2. Refresh() runs once a SECOND for the visible panel (bootstrap.lua:343).
--      Anything that CREATES frames must therefore never run from Refresh:
--      WoW frames cannot be destroyed, only hidden, so a list rebuilt on every
--      tick leaks frames forever. The saved-locations list is rebuilt only on
--      an actual change, and the Cities dropdown only when the player's map id
--      changes.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

local TravelPanel = { name = "Travel" }

local BTN_W, BTN_H = 118, 22
local DD_H = 22

-- Faction colours, confirmed by the owner 2026-08-01:
--   Alliance #0078FF, Horde #C41E3A, Neutral pure yellow.
-- Pure yellow is NOT Theme's "yellow" (0.98, 0.75, 0.14, which is amber), so it
-- is stated here rather than pulled from the palette.
local COL_ALLIANCE = { 0.00, 0.47, 1.00 }
local COL_HORDE    = { 0.77, 0.12, 0.23 }
local COL_NEUTRAL  = { 1.00, 1.00, 0.00 }

local function factionColor(f)
    if f == "alliance" then return COL_ALLIANCE end
    if f == "horde" then return COL_HORDE end
    return COL_NEUTRAL
end

-- A COORDINATE THAT DID NOT READ IS "?", NOT 0.
--
-- The saved-location rows used to format with `tonumber(rec.x) or 0`, which is
-- the pattern the house rule names: it turns "unreadable" into a confident zero.
-- Travel:SaveLocation refuses to write a record whose x/y/z/m are not all
-- numbers (aa/systems/travel.lua:687-691), so a non-number here means the record
-- was hand-edited in config or written by an older build -- and (0, 0, 0) reads
-- as a real position at the map origin. A user looking at that has no way to
-- tell a corrupt record from one legitimately saved near 0,0, and the row's
-- delete button is right there.
--
-- Display only. Nothing downstream consumes this string, and the Go button
-- routes from rec.x/y/z directly, so this does not paper over a bad record --
-- it makes it visible.
local function fmtCoord(v)
    local n = tonumber(v)
    if not n then return "?" end
    return ("%.0f"):format(n)
end
TravelPanel._fmtCoord = fmtCoord

-- ===== SECTION 1: GO TO NEAREST =========================================

-- The service picker's rows. Empty when AA.Travel is not there yet, which is
-- the whole reason it is a function -- see the latch in Refresh().
function TravelPanel:_destOptions()
    local dests = (AA.Travel and AA.Travel.Destinations and AA.Travel:Destinations()) or {}
    local opts = {}
    for i = 1, #dests do
        opts[#opts + 1] = { key = dests[i].key, text = dests[i].label }
    end
    return opts
end

-- === WHAT GO WOULD FIND, AND HOW IT IS KNOWN (2026-10-13) ================
--
-- One line under the picker: the nearest one's name, its zone, how far, and
-- how the bot knows about it --
--
--   seen                 the object manager holds it right now
--   confirmed            a capture, or a row from the game's own files
--   listed               a guide or the imported service list names it
--   listed, unverified   ... with low confidence, or a guide's repair claim
--
-- classic_beta only, where the imported list (aa/systems/service_claims.lua)
-- makes "nearest" reach places the character has never been -- and makes it
-- matter that a row nobody has checked is not shown as if somebody had.
--
-- Pure: `target` is what AA.Travel:Preview answers, `why` its reason for nil.
function TravelPanel.PreviewText(target, why)
    if type(target) ~= "table" then
        return ("Nearest: none known (%s)."):format(tostring(why or "no data"))
    end
    local name = tostring(target.name or "?")
    -- A taxi node whose flight master is named: the NPC, then the node.
    if target.npcName then name = ("%s (%s)"):format(tostring(target.npcName), name) end
    local where = type(target.zone) == "string" and (target.zone .. ", ") or ""
    local d = tonumber(target.distance)
    local dist = d and ("%.0f yd"):format(d) or "distance unknown"
    local tag = target.tag and ("  [" .. tostring(target.tag) .. "]") or ""
    return ("Nearest: %s -- %s%s%s"):format(name, where, dist, tag)
end

-- How often the preview line is re-asked while the panel is open. Refresh runs
-- every second; the lookup walks a few thousand rows, so not that often.
local PREVIEW_SECS = 3

function TravelPanel:_syncPreview(force)
    if not self._preview then return end
    local key = self._destDD and self._destDD:GetValue()
    local t = (GetTime and GetTime()) or 0
    if not force and key == self._previewKey and (t - (self._previewAt or 0)) < PREVIEW_SECS then
        return
    end
    self._previewKey, self._previewAt = key, t
    local T = AA.Travel
    if not (key and T and T.Preview) then
        self._preview:SetText("")
        return
    end
    local okP, target, why = pcall(function() return T:Preview(key) end)
    if not okP then target, why = nil, target end
    self._preview:SetText(TravelPanel.PreviewText(target, why))
end

function TravelPanel:_buildNearest(f, y)
    local hdr = Theme:SectionHeader(f, "Go To Nearest")
    hdr:SetPoint("TOPLEFT", 16, y)
    y = y - 20

    -- NO EXPLANATORY NOTE HERE (owner, 2026-08-05: "remove the note for go to
    -- nearest 'object manager first' get rid of all that pls"). It described the
    -- lookup ORDER -- object manager within range, then the service NPC table,
    -- then a live re-check on arrival. That is how the feature works, not
    -- something the user has to know to press the button, and the status line
    -- already names the source of whatever it actually found.
    --
    -- The header goes straight into the picker now, so nothing advances y here.

    local opts = self:_destOptions()
    -- Latch here when the build already succeeded, so the Refresh rebuild below
    -- is reached ONLY in the failure case it exists for.
    if #opts > 0 then self._destOptionsSeen = true end

    local dd = Theme:CreateDropdown(f, 150, DD_H, { placeholder = "Pick a service" })
    dd:SetPoint("TOPLEFT", 16, y)
    dd:SetOptions(opts)
    local want = AA.Config and AA.Config:Get("travel.ui.dest", nil)
    dd:SetValue((want ~= nil and want) or (opts[1] and opts[1].key) or nil)
    dd:SetOnChange(function(key)
        if AA.Config then AA.Config:Set("travel.ui.dest", key) end
        TravelPanel:_syncPreview(true)
    end)
    self._destDD = dd

    local go = Theme:CreateButton(f, "Go", 60, BTN_H)
    go:SetColor("green")
    go:SetPoint("LEFT", dd, "RIGHT", 8, 0)
    go:SetScript("OnClick", function()
        -- Clear the previous complaint first: a stale "no vendor within 1000 yd"
        -- sitting under a route that has since started is a lie on screen.
        TravelPanel:_say(nil)
        local key = dd:GetValue()
        if not key then
            TravelPanel:_say("Pick a service first.")
            return
        end
        if not AA.Travel then
            TravelPanel:_say("Travel system unavailable.")
            return
        end
        -- manual: the user asked for this trip, so the 1200 yd limit on an
        -- automatic errand does not apply (Travel.AUTO_MAX_YD). The route is
        -- still checked before a table row is walked to.
        local ok, why = AA.Travel:GoTo(key, { manual = true })
        if not ok then TravelPanel:_say(tostring(why)) end
        TravelPanel:Refresh()
    end)

    local stop = Theme:CreateButton(f, "Stop", 60, BTN_H)
    stop:SetColor("red")
    stop:SetPoint("LEFT", go, "RIGHT", 8, 0)
    stop:SetScript("OnClick", function()
        if AA.Travel then AA.Travel:Stop() end
        TravelPanel:_say(nil)
        TravelPanel:Refresh()
    end)
    y = y - (BTN_H + 10)

    -- The preview line -- see PreviewText. Built only where the imported
    -- service list is loaded; every other flavour's panel is laid out exactly
    -- as it was.
    local SC = AA.ServiceClaims
    if SC and SC.Enabled and SC:Enabled() then
        self._preview = f:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(self._preview, 10, "text_dim")
        self._preview:SetPoint("TOPLEFT", 16, y + 4)
        self._preview:SetPoint("TOPRIGHT", -16, y + 4)
        self._preview:SetJustifyH("LEFT")
        self._preview:SetWordWrap(false)
        y = y - 14
    end

    self._status = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(self._status, 10, "text_secondary")
    self._status:SetPoint("TOPLEFT", 16, y)
    self._status:SetPoint("TOPRIGHT", -16, y)
    self._status:SetJustifyH("LEFT")
    self._status:SetWordWrap(true)
    y = y - 30

    return y
end

-- ===== SECTION 2: CITIES ================================================

-- Build the option list fresh from AA.Travel:Cities() and the CURRENT map id.
-- Anything on another map is `disabled`, which Theme:CreateDropdown greys and
-- refuses to select -- see the note on GoToPoint's map gate in the system.
function TravelPanel:_cityOptions()
    local list = (AA.Travel and AA.Travel:Cities()) or {}
    -- Towns & Cities (classic_beta): one continent at a time. The popup has no
    -- scrolling, and ~55 rows in one list would run off the screen.
    if self._townMap ~= nil then
        local keep = {}
        for i = 1, #list do
            if list[i].m == self._townMap then keep[#keep + 1] = list[i] end
        end
        list = keep
    end
    -- (No PlayerMapID read here any more -- it existed only to build the
    -- "(map N, world route)" suffix that this list no longer shows.)
    local opts = {}
    for i = 1, #list do
        local ct = list[i]
        local text = ct.label
        local disabled = false
        if not ct.available then
            text = ct.label .. "  (no data)"
            disabled = true
        end
        -- NO "(map N, world route)" SUFFIX (owner, 2026-08-05: "in the dropdown
        -- can we remove the (map X, World Route) notes? just have the city names
        -- pls").
        --
        -- Nothing is lost by dropping it. The information is still shown, in the
        -- place it is actually useful: selecting a city on another map paints
        -- "<city> is on map N; you are on map M. Go will route across via portals
        -- and flight paths." on the status line below (see _syncCityStatus), and
        -- the Go handler says the same again when it starts. A per-row suffix
        -- repeated that on EVERY row of a 16-city list to answer a question the
        -- user only asks about the one they are choosing.
        --
        -- The rows are NOT disabled for being on another map, and that is
        -- load-bearing: they used to be, on the mistaken belief that
        -- cross-continent routing was never ported. It was -- Nav:WorldMoveTo
        -- plus the world-leg walkers and Nav:RequestWorldRoute are all present,
        -- proven live 2026-08-04 with an 11-leg route and 6 teleport hints from
        -- map 0 to map 1. Do not reintroduce a disable here.
        opts[#opts + 1] = {
            key = ct.key, text = text, disabled = disabled,
            color = factionColor(ct.faction),
            city = ct,
        }
    end
    return opts
end

function TravelPanel:_buildCities(f, y)
    local div = Theme:CreateDivider(f)
    div:SetPoint("TOPLEFT", 12, y)
    div:SetPoint("TOPRIGHT", -12, y)
    y = y - 14

    local CT = AA.ClassicTowns
    local towns = CT and CT.Enabled and CT:Enabled()
    local hdr = Theme:SectionHeader(f, towns and "Towns & Cities" or "Cities")
    hdr:SetPoint("TOPLEFT", 16, y)
    y = y - 20

    local sub = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(sub, 10, "text_dim")
    sub:SetPoint("TOPLEFT", 16, y)
    sub:SetPoint("TOPRIGHT", -16, y)
    sub:SetJustifyH("LEFT")
    sub:SetWordWrap(true)
    -- COLOUR KEY ONLY (owner, 2026-08-05: "in the note above cities, can we just
    -- explain the colour code and thats it? dont need the extra bit of note at
    -- the end").
    --
    -- The two dropped sentences were both answering questions nobody was asking
    -- at this point in the panel: where the coordinates come from (an
    -- implementation detail, and no longer even wholly true now that Silvermoon
    -- is hand-placed), and what happens for a city on another continent -- which
    -- the status line already says, about the specific city, the moment one is
    -- selected.
    sub:SetText("|cff0078ffAlliance|r, |cffc41e3aHorde|r, |cffffff00Neutral|r.")
    -- One line now instead of three, so the dropdown moves up with it.
    y = y - 22

    self._cityMapId = AA.Travel and AA.Travel:PlayerMapID()
    local dd
    if towns then
        -- Continent first (default: the one the character is on), then the towns
        -- of it. Eastern Kingdoms = map 0, Kalimdor = map 1.
        local want = AA.Config and AA.Config:Get("travel.ui.townmap", nil)
        local here = self._cityMapId
        self._townMap = (here == 0 or here == 1) and here
            or ((want == 0 or want == 1) and want or 0)
        local cont = Theme:CreateDropdown(f, 112, DD_H, { placeholder = "Continent" })
        cont:SetPoint("TOPLEFT", 16, y)
        cont:SetOptions({ { key = 0, text = "Eastern Kingdoms" }, { key = 1, text = "Kalimdor" } })
        cont:SetValue(self._townMap)
        self._townDD = cont
        dd = Theme:CreateDropdown(f, 170, DD_H, { placeholder = "Pick a town" })
        dd:SetPoint("LEFT", cont, "RIGHT", 8, 0)
        cont:SetOnChange(function(key)
            self._townMap = key
            if AA.Config then AA.Config:Set("travel.ui.townmap", key) end
            if self._cityDD then
                self._cityDD:SetOptions(self:_cityOptions())
                self._cityDD:SetValue(nil)
            end
            TravelPanel:_sayCity(nil)
            TravelPanel:Refresh()
        end)
    else
        dd = Theme:CreateDropdown(f, 220, DD_H, { placeholder = "Pick a city" })
        dd:SetPoint("TOPLEFT", 16, y)
    end
    dd:SetOptions(self:_cityOptions())
    local want = AA.Config and AA.Config:Get("travel.ui.city", nil)
    if want ~= nil then dd:SetValue(want) end
    dd:SetOnChange(function(key)
        if AA.Config then AA.Config:Set("travel.ui.city", key) end
        TravelPanel:_sayCity(nil)
        TravelPanel:Refresh()
    end)
    self._cityDD = dd

    local go = Theme:CreateButton(f, "Go", 60, BTN_H)
    go:SetColor("green")
    go:SetPoint("LEFT", dd, "RIGHT", 8, 0)
    go:SetScript("OnClick", function()
        TravelPanel:_sayCity(nil)
        local opt = dd:SelectedOption()
        if not (opt and opt.city) then
            TravelPanel:_sayCity(towns and "Pick a town first." or "Pick a city first.")
            return
        end
        local ct = opt.city
        -- A town without a table height (most of them) has its ground resolved
        -- now; the others carry a flight master's own height.
        if ct.z == nil and AA.ClassicTowns and AA.Travel then
            local px, py, pz, pm = AA.Travel:CurrentPosition()
            local gz = AA.MapTravel and AA.MapTravel.GroundZNear
            local z = AA.ClassicTowns.ResolveZ(ct, pz, pm, gz)
            if not z then
                TravelPanel:_sayCity("Your position is unreadable right now -- try again.")
                return
            end
            local copy = {}
            for k, v in pairs(ct) do copy[k] = v end
            copy.z = z
            ct = copy
        end
        if not ct.available then
            TravelPanel:_sayCity(ct.label .. ": " .. tostring(ct.why))
            return
        end
        -- Same map -> the ordinary router. Another map -> the world router.
        -- WorldMoveTo makes this test itself too, but choosing here is what
        -- lets the panel report the right thing while a multi-leg journey runs.
        local here = AA.Travel and AA.Travel:PlayerMapID()
        if here and ct.m and ct.m ~= here then
            if not (AA.Navigation and AA.Navigation.WorldMoveTo) then
                TravelPanel:_sayCity("World routing unavailable.")
                return
            end
            TravelPanel:_sayCity(("Routing to %s on map %d -- portals and flight paths, this takes a while.")
                :format(ct.label, ct.m))
            local okW, errW = pcall(function()
                AA.Navigation:WorldMoveTo(ct.x, ct.y, ct.z, ct.m, function(success, why2)
                    if success then
                        TravelPanel:_sayCity("Arrived at " .. ct.label .. ".")
                    else
                        TravelPanel:_sayCity(("Could not reach %s: %s")
                            :format(ct.label, tostring(why2 or "route failed")))
                    end
                    TravelPanel:Refresh()
                end)
            end)
            if not okW then TravelPanel:_sayCity("World route error: " .. tostring(errW)) end
            TravelPanel:Refresh()
            return
        end

        -- CLASSIC, same map, far: a ride may beat the walk (Stormwind ->
        -- Ironforge is the Deeprun Tram, free and shorter than the road). Only
        -- WorldMoveTo asks the world graph; the ordinary router below never does.
        -- It walks (Nav:MoveTo) when the plan has no ride, and SameMapAskable
        -- is nil on retail and under 800 yd, which keep the GoToPoint walk.
        local Nv = AA.Navigation
        if here and Nv and Nv.SameMapAskable and Nv.WorldMoveTo
            and Nv:SameMapAskable(ct.x, ct.y) then
            TravelPanel:_sayCity(("Routing to %s -- checking for a tram or boat first.")
                :format(ct.label))
            local okW = pcall(function()
                Nv:WorldMoveTo(ct.x, ct.y, ct.z, here, function(success, why2)
                    if success then
                        TravelPanel:_sayCity("Arrived at " .. ct.label .. ".")
                    else
                        TravelPanel:_sayCity(("Could not reach %s: %s")
                            :format(ct.label, tostring(why2 or "route failed")))
                    end
                    TravelPanel:Refresh()
                end)
            end)
            if okW then
                TravelPanel:Refresh()
                return
            end
        end

        local ok, why = AA.Travel:GoToPoint(ct.x, ct.y, ct.z,
            { label = ct.label, name = ct.anchor, mapId = ct.m, source = "city" })
        if not ok then TravelPanel:_sayCity(tostring(why)) end
        TravelPanel:Refresh()
    end)
    y = y - (BTN_H + 8)

    self._cityStatus = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(self._cityStatus, 10, "text_secondary")
    self._cityStatus:SetPoint("TOPLEFT", 16, y)
    self._cityStatus:SetPoint("TOPRIGHT", -16, y)
    self._cityStatus:SetJustifyH("LEFT")
    self._cityStatus:SetWordWrap(true)
    y = y - 30

    return y
end

-- ===== SECTION 3: SAVED LOCATIONS =======================================

local FIELD_H = 20

-- A small labelled input. Returns the EditBox.
local function field(parent, x, y, w, labelText)
    local lbl = parent:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(lbl, 10, "text_dim")
    lbl:SetPoint("TOPLEFT", x, y)
    lbl:SetText(labelText)
    local box = Theme:CreateInput(parent, w, FIELD_H)
    box:SetPoint("TOPLEFT", x, y - 14)
    -- Without these the box keeps keyboard focus after typing and swallows
    -- movement keys, which on a panel that walks the character is not a
    -- cosmetic problem.
    box:SetScript("OnEnterPressed", function(b) b:ClearFocus() end)
    box:SetScript("OnEscapePressed", function(b) b:ClearFocus() end)
    return box
end

function TravelPanel:_buildSaved(f, y)
    local div = Theme:CreateDivider(f)
    div:SetPoint("TOPLEFT", 12, y)
    div:SetPoint("TOPRIGHT", -12, y)
    y = y - 14

    local hdr = Theme:SectionHeader(f, "Saved Locations")
    hdr:SetPoint("TOPLEFT", 16, y)
    y = y - 20

    local sub = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(sub, 10, "text_dim")
    sub:SetPoint("TOPLEFT", 16, y)
    sub:SetPoint("TOPRIGHT", -16, y)
    sub:SetJustifyH("LEFT")
    sub:SetWordWrap(true)
    sub:SetText("Saved to this character's own profile. The map id is stored with "
        .. "the point because coordinates only mean anything on the map they were "
        .. "recorded on -- Go refuses on any other map.")
    y = y - 34

    local nameBox = field(f, 16, y, 190, "Name")
    local mapBox = field(f, 216, y, 60, "Map id")
    y = y - (FIELD_H + 18)

    local xBox = field(f, 16, y, 80, "X")
    local yBox = field(f, 104, y, 80, "Y")
    local zBox = field(f, 192, y, 80, "Z")
    y = y - (FIELD_H + 18)

    self._sName, self._sMap = nameBox, mapBox
    self._sX, self._sY, self._sZ = xBox, yBox, zBox

    local grab = Theme:CreateButton(f, "Use Current Position", 150, BTN_H)
    grab:SetPoint("TOPLEFT", 16, y)
    grab:SetScript("OnClick", function()
        if not AA.Travel then TravelPanel:_saySaved("Travel system unavailable.") return end
        local px, py, pz, m = AA.Travel:CurrentPosition()
        if not px then
            TravelPanel:_saySaved("Player position unreadable right now -- nothing captured.")
            return
        end
        xBox:SetText(("%.2f"):format(px))
        yBox:SetText(("%.2f"):format(py))
        zBox:SetText(("%.2f"):format(pz))
        mapBox:SetText(tostring(m or ""))
        TravelPanel:_saySaved(("Captured %.1f, %.1f, %.1f on map %s."):format(
            px, py, pz, tostring(m)))
    end)

    local save = Theme:CreateButton(f, "Save", 80, BTN_H)
    save:SetColor("green")
    save:SetPoint("LEFT", grab, "RIGHT", 8, 0)
    save:SetScript("OnClick", function() TravelPanel:_commitSaved() end)
    self._saveBtn = save

    local cancel = Theme:CreateButton(f, "New", 60, BTN_H)
    cancel:SetPoint("LEFT", save, "RIGHT", 8, 0)
    cancel:SetScript("OnClick", function() TravelPanel:_editSaved(nil) end)
    y = y - (BTN_H + 10)

    self._savedStatus = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(self._savedStatus, 10, "text_secondary")
    self._savedStatus:SetPoint("TOPLEFT", 16, y)
    self._savedStatus:SetPoint("TOPRIGHT", -16, y)
    self._savedStatus:SetJustifyH("LEFT")
    y = y - 20

    -- Fixed-height scroll list, same construction as the profile list in
    -- aa/ui/panels/settings.lua so the two behave identically.
    local LIST_H = 130
    local listFrame = CreateFrame("ScrollFrame", nil, f)
    listFrame:SetPoint("TOPLEFT", f, "TOPLEFT", 16, y)
    listFrame:SetPoint("RIGHT", f, "RIGHT", -16, 0)
    listFrame:SetHeight(LIST_H)
    local listBg = listFrame:CreateTexture(nil, "BACKGROUND")
    listBg:SetAllPoints()
    listBg:SetColorTexture(0, 0, 0, 0.2)
    listFrame:EnableMouseWheel(true)
    local listChild = CreateFrame("Frame", nil, listFrame)
    listChild:SetSize(360, 10)
    listFrame:SetScrollChild(listChild)
    listFrame:SetScript("OnSizeChanged", function(_, w) listChild:SetWidth(w) end)
    local scrollOff = 0
    listFrame:SetScript("OnMouseWheel", function(_, d)
        local maxS = math.max(0, listChild:GetHeight() - listFrame:GetHeight())
        scrollOff = math.max(0, math.min(maxS, scrollOff - d * 30))
        listFrame:SetVerticalScroll(scrollOff)
    end)
    self._listChild = listChild
    y = y - (LIST_H + 12)

    self:_rebuildSavedList()
    return y
end

-- Rows are rebuilt ONLY from here, and this is called on an actual change --
-- never from Refresh(). See the header: a per-second rebuild leaks frames.
function TravelPanel:_rebuildSavedList()
    local parent = self._listChild
    if not parent then return end
    for _, r in ipairs(self._rows or {}) do r:Hide() end
    self._rows = {}

    local list = (AA.Travel and AA.Travel:SavedLocations()) or {}
    local here = AA.Travel and AA.Travel:PlayerMapID()
    local y = -2
    for i = 1, #list do
        local rec = list[i]
        local row = CreateFrame("Frame", nil, parent)
        row:SetHeight(24)
        row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, y)
        row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, y)

        local elsewhere = (here and rec.m and rec.m ~= here)
        local txt = row:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(txt, 10, elsewhere and "text_dim" or "text_primary")
        txt:SetPoint("LEFT", row, "LEFT", 4, 0)
        txt:SetWidth(210); txt:SetJustifyH("LEFT")
        -- THE MAP ID GOES THROUGH fmtCoord TOO (final review, 2026-09-26). It was
        -- a bare tostring(rec.m), so on exactly the corrupt record this formatting
        -- exists to make visible the row read "(?, ?, ?  map nil)" -- three fields
        -- speaking the new language and a raw Lua nil leaking into user-facing
        -- text. rec.m is also what the `elsewhere` greying above branches on and
        -- what decides whether Go is enabled, so it deserves the same treatment,
        -- not less. Map ids are integers, so the %.0f rounding is a no-op on a
        -- real one.
        txt:SetText(("%s  |cff666666(%s, %s, %s  map %s)|r"):format(
            tostring(rec.name), fmtCoord(rec.x), fmtCoord(rec.y),
            fmtCoord(rec.z), fmtCoord(rec.m)))

        -- TWO-CLICK CONFIRM, not a bare delete. This was a plain "Del" button
        -- that removed the saved location on the FIRST click, with no
        -- confirmation and no undo -- the only destructive one-click action in
        -- the UI. lists_widget.lua:710 already confirms the equivalent
        -- operation, so this row was the outlier.
        --
        -- RowControls.CreateDeleteButton arms on the first click ("X?" for ~2s)
        -- and only deletes on the second. Its contract is that deleteFn returns
        -- TRUE on success and falsy on refusal, which is exactly what
        -- Travel:DeleteSavedLocation already returns (travel.lua:599,604) -- a
        -- refusal therefore disarms the button instead of looking like it
        -- worked.
        local RC = AA.RowControls
        local del = RC.CreateDeleteButton(row, function()
            if not AA.Travel then return false end
            local ok = AA.Travel:DeleteSavedLocation(i)
            if not ok then return false end
            TravelPanel:_editSaved(nil)
            TravelPanel:_rebuildSavedList()
            return true
        end)
        del:SetPoint("RIGHT", row, "RIGHT", -6, 0)

        local edit = Theme:CreateButton(row, "Edit", 46, 18)
        edit:SetPoint("RIGHT", del, "LEFT", -4, 0)
        edit:SetScript("OnClick", function() TravelPanel:_editSaved(i) end)

        -- Greyed rather than hidden when it is on another map: the entry still
        -- exists and is still editable, it just cannot be walked to from here.
        local go = Theme:CreateButton(row, "Go", 40, 18)
        go:SetPoint("RIGHT", edit, "LEFT", -4, 0)
        if elsewhere then
            go:Disable()
        else
            go:SetScript("OnClick", function()
                if not AA.Travel then return end
                local ok, why = AA.Travel:GoToSaved(i)
                if not ok then TravelPanel:_saySaved(tostring(why)) end
                TravelPanel:Refresh()
            end)
        end

        self._rows[#self._rows + 1] = row
        y = y - 26
    end

    if #list == 0 then
        local empty = parent:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(empty, 10, "text_dim")
        empty:SetPoint("TOPLEFT", parent, "TOPLEFT", 6, -4)
        empty:SetText("Nothing saved yet -- fill in a name, click Use Current Position, then Save.")
        self._rows[#self._rows + 1] = empty
        y = y - 22
    end
    parent:SetHeight(math.max(10, -y + 4))
    self._savedMapId = here
end

-- Load a saved entry into the edit fields (index = nil clears them and returns
-- the form to "add a new one").
function TravelPanel:_editSaved(index)
    self._editIndex = index
    if self._saveBtn then self._saveBtn:SetLabel(index and "Update" or "Save") end
    local list = (AA.Travel and AA.Travel:SavedLocations()) or {}
    local rec = index and list[index]
    if not rec then
        if self._sName then self._sName:SetText("") end
        if self._sX then self._sX:SetText("") end
        if self._sY then self._sY:SetText("") end
        if self._sZ then self._sZ:SetText("") end
        if self._sMap then self._sMap:SetText("") end
        self:_saySaved(nil)
        return
    end
    self._sName:SetText(tostring(rec.name or ""))
    self._sX:SetText(tostring(rec.x or ""))
    self._sY:SetText(tostring(rec.y or ""))
    self._sZ:SetText(tostring(rec.z or ""))
    self._sMap:SetText(tostring(rec.m or ""))
    self:_saySaved(("Editing '%s'. Save writes over it; New starts a fresh entry.")
        :format(tostring(rec.name)))
end

function TravelPanel:_commitSaved()
    if not (AA.Travel and self._sName) then
        self:_saySaved("Travel system unavailable.")
        return
    end
    local entry = {
        name = self._sName:GetText(),
        x = tonumber(self._sX:GetText()),
        y = tonumber(self._sY:GetText()),
        z = tonumber(self._sZ:GetText()),
        m = tonumber(self._sMap:GetText()),
    }
    local idx, why = AA.Travel:SaveLocation(entry, self._editIndex)
    if not idx then
        self:_saySaved("Not saved: " .. tostring(why))
        return
    end
    self:_editSaved(nil)
    self:_rebuildSavedList()
    self:_saySaved("Saved.")
end

-- ===== STATUS LINES =====================================================

function TravelPanel:_say(msg)
    self._sticky = msg
    if self._status and msg then self._status:SetText("|cffffd100" .. msg .. "|r") end
end

function TravelPanel:_sayCity(msg)
    self._cityMsg = msg
    if self._cityStatus and msg then
        self._cityStatus:SetText("|cffffd100" .. msg .. "|r")
    end
end

function TravelPanel:_saySaved(msg)
    if self._savedStatus then self._savedStatus:SetText(msg or "") end
end

-- ===== PANEL ============================================================

-- ===== SECTION 4: MAP CLICK =============================================
--
-- Owner: "setup an agent for map click to world travel, this will be super
-- helpful in classic".
--
-- The work is in aa/systems/map_travel.lua; this is the switch and the
-- readout. Two deliberate choices, both because the consequence of a click is
-- the character walking off on its own:
--
--   * It is ARMED, not always-on. A bare left-click on the world map already
--     means something, and quietly repurposing it would make the map feel
--     broken.
--   * It is MODIFIER-GATED on top of that, so arming it does not turn every
--     later map click into a journey.
--
-- The readout names where the last click actually resolved to, because "it
-- went somewhere odd" is unanswerable without it.
function TravelPanel:_buildMapClick(f, y)
    local hdr = Theme:SectionHeader(f, "Travel To Map Click")
    hdr:SetPoint("TOPLEFT", 16, y)
    y = y - 20

    local MT = AA.MapTravel

    local note = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(note, 10, "text_secondary")
    note:SetPoint("TOPLEFT", 16, y)
    note:SetPoint("TOPRIGHT", -16, y)
    note:SetJustifyH("LEFT")
    note:SetWordWrap(true)
    note:SetText("Open the world map and Ctrl+Left-click a spot to walk there. "
        .. "Routing is AANav's, the same as every other travel here, so a point "
        .. "it cannot reach is refused rather than walked at.")
    y = y - 32

    local box = Theme:CreateCheckbox(f, "Enable map-click travel")
    box:SetPoint("TOPLEFT", 16, y)
    box:SetChecked(MT and MT:Enabled() or false)
    box:OnChanged(function(on)
        if AA.MapTravel then AA.MapTravel:SetEnabled(on) end
        TravelPanel:Refresh()
    end)
    self._mapBox = box
    y = y - 26

    local stop = Theme:CreateButton(f, "Stop", 60, BTN_H)
    stop:SetColor("red")
    stop:SetPoint("TOPLEFT", 16, y)
    stop:SetScript("OnClick", function()
        if AA.MapTravel then AA.MapTravel:Stop() end
        TravelPanel:_sayMap(nil)
        TravelPanel:Refresh()
    end)
    y = y - (BTN_H + 10)

    self._mapStatus = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(self._mapStatus, 10, "text_secondary")
    self._mapStatus:SetPoint("TOPLEFT", 16, y)
    self._mapStatus:SetPoint("TOPRIGHT", -16, y)
    self._mapStatus:SetJustifyH("LEFT")
    self._mapStatus:SetWordWrap(true)
    y = y - 30

    return y
end

function TravelPanel:_sayMap(msg)
    if self._mapStatus then self._mapStatus:SetText(msg or "") end
end

function TravelPanel:Create(parent)
    local scroll, f, setHeight = Theme:CreateScrollFrame(parent)
    self.frame = scroll
    self.content = f
    self._setHeight = setHeight

    local y = -14
    y = self:_buildNearest(f, y)
    y = self:_buildCities(f, y)
    y = self:_buildSaved(f, y)
    y = self:_buildMapClick(f, y)

    -- Declare the content height or the scroll frame has nothing to scroll.
    if setHeight then setHeight(math.abs(y) + 20) end

    self:_editSaved(nil)
    self:Refresh()
    return scroll
end

function TravelPanel:Refresh()
    if not self.frame then return end
    local T = AA.Travel

    -- Section 1 status.
    if self._status then
        local pts = T and T:Path()
        local d = T and T._dest
        if pts and d then
            self._status:SetText(("|cff4ade80Routing|r to %s (%s) -- %d waypoints, from the %s.")
                :format(tostring(d.label), tostring(d.name), #pts,
                    (d.source == "table" and "service NPC table")
                        or (d.source == "live" and "object manager")
                        or "given position"))
        elseif self._sticky then
            self._status:SetText("|cffffd100" .. self._sticky .. "|r")
        else
            self._status:SetText("No active route.")
        end
    end

    self:_syncPreview(false)

    -- Section 1's picker, LATCHED -- the same shape as the city list's
    -- _cityDataSeen below, and added for the same failure.
    --
    -- _buildNearest reads AA.Travel:Destinations() once at Create time. If
    -- AA.Travel is not loaded yet -- or was silently dropped by the client for
    -- exceeding the Lua 5.1 local/upvalue ceiling, which is the failure this
    -- project's gates exist to catch -- the dropdown is empty for the session
    -- and Go answers "Pick a service first.", which reads as a user mistake
    -- rather than a load failure.
    --
    -- Latched on the flag, not on emptiness: one rebuild, ever, and never on a
    -- 1 Hz tick. The emptiness test is only the trigger.
    if self._destDD and not self._destOptionsSeen and T and T.Destinations then
        local opts = self:_destOptions()
        if #opts > 0 then
            self._destOptionsSeen = true
            local keep = self._destDD:GetValue()
            self._destDD:SetOptions(opts)
            local want = keep
            if want == nil and AA.Config then want = AA.Config:Get("travel.ui.dest", nil) end
            self._destDD:SetValue((want ~= nil and want) or opts[1].key)
        end
    end

    -- Section 4 (map click). The toggle is re-read live rather than trusted
    -- from the last SetChecked: the config is shared state and the panel is not
    -- the only thing that can change it.
    if self._mapBox and AA.MapTravel then
        self._mapBox:SetChecked(AA.MapTravel:Enabled())
    end
    if self._mapStatus then
        local MT = AA.MapTravel
        if not MT then
            self._mapStatus:SetText("|cffff6b6bMap travel system not loaded.|r")
        elseif not MT:IsHooked() then
            -- Worth its own line: the toggle can read ON while the hook never
            -- installed, and then clicking the map does nothing at all with no
            -- other clue as to why.
            self._mapStatus:SetText("|cffff6b6bThe world map hook is not installed -- "
                .. "map clicks will not be seen.|r")
        elseif not MT:Enabled() then
            self._mapStatus:SetText("Off. Tick the box, then Ctrl+Left-click the world map.")
        else
            local last = MT:Last()
            if last then
                self._mapStatus:SetText(("Armed. Last click: %s")
                    :format(AA.MapTravel.Describe(last)))
            else
                self._mapStatus:SetText("Armed -- Ctrl+Left-click the world map.")
            end
        end
    end

    -- Section 2. Rebuilding the option rows CREATES frames, so it happens only
    -- when the map id has actually changed (i.e. the greying is now wrong) --
    -- not on every one-second tick. Same reason the saved list is not rebuilt
    -- here; see the file header.
    local here = T and T:PlayerMapID()
    -- A panel built BEFORE aa/data/service_npcs.lua loaded has a list of "(no
    -- data)" rows, and nothing would ever replace them. One rebuild the first
    -- time the table is actually present fixes that without polling: the flag
    -- latches, so this is at most one extra rebuild per session.
    local dataNow = (AA.ServiceNPCData ~= nil)
    if self._cityDD and dataNow and not self._cityDataSeen then
        self._cityDataSeen = true
        self._cityMapId = here
        self._cityDD:SetOptions(self:_cityOptions())
    elseif self._cityDD and here ~= self._cityMapId then
        self._cityMapId = here
        self._cityDD:SetOptions(self:_cityOptions())
    end
    if self._cityStatus then
        local opt = self._cityDD and self._cityDD:SelectedOption()
        local ct = opt and opt.city
        if self._cityMsg then
            self._cityStatus:SetText("|cffffd100" .. self._cityMsg .. "|r")
        elseif ct and ct.available and here and ct.m ~= here then
            self._cityStatus:SetText(("%s is on map %d; you are on map %s. Go will route across via portals and flight paths.")
                :format(ct.label, ct.m, tostring(here)))
        elseif ct and ct.available then
            self._cityStatus:SetText(("%s -- anchored on %s at %.0f, %.0f, %s (map %d).")
                :format(ct.label, tostring(ct.anchor), ct.x, ct.y,
                    ct.z and ("%.0f"):format(ct.z) or "ground found on Go", ct.m))
        elseif ct then
            self._cityStatus:SetText(ct.label .. ": " .. tostring(ct.why))
        else
            self._cityStatus:SetText(("You are on map %s."):format(tostring(here)))
        end
    end

    -- Section 3: the greyed/ungreyed Go buttons go stale on a map change too,
    -- and that IS a rebuild -- so it is gated the same way.
    if self._listChild and here ~= self._savedMapId then
        self:_rebuildSavedList()
    end
end

AA.TravelPanel = TravelPanel
if AA.MainWindow then AA.MainWindow:RegisterPanel("Travel", TravelPanel) end
return TravelPanel
