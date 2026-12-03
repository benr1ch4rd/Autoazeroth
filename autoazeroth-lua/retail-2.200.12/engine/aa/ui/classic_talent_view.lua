-- aa/ui/classic_talent_view.lua
-- AA.ClassicTalentView -- a read-only "Talent Tree" window for the classic
-- (WoW: Forever) rotations. Three trees side by side, the recommended nodes
-- bright with a gold border and an "n/max" badge, every other node dimmed. It
-- only SHOWS what to pick; it never applies a talent.
--
-- DATA, never invented: AA.ClassicTalentBuilds[CLASS] from
-- aa/data/classic_beta/talent_builds.lua (nodes with spec/row/col/spell), and a
-- builds list the caller passes in, already normalised to
--   { name=, split="a/b/c", picks = { {nodeID, rankAfter}, ... }, note= }
-- Pick i is taken at level 9+i (first point at level 10, 51 points to 60).
--
-- Layout() holds ALL the decisions and touches no client API, so it is unit
-- testable (tools/test_classic_talent_view.lua). Open()/AddTab() are the thin
-- frame layer on top of it, and every client read there is pcall-wrapped: a
-- missing icon or datum must never error a settings page.
--
-- `AA` here is the HOST table (see rotation_build_tab.lua); the engine table is
-- AA.Engine. Colour escapes are read at call time from it.
local Host, AA = ...

local View = {}
AA.ClassicTalentView = View
-- Bundles see the ENGINE table. engine_host.lua is frozen into the loader, so it
-- cannot be relied on to carry this across; seed it from here, which is delivered.
if type(AA.Engine) == "table" then AA.Engine.ClassicTalentView = View end

local FIRST_LEVEL = 10
local MAX_LEVEL = 60
local TOTAL_POINTS = 51

-- Frame geometry.
local CELL = 48
local COLS = 4
local TREE_W = COLS * CELL + 8
local HEADER_H = 30
local TREEHEAD_H = 34
local PAD = 12

local WHITE = "Interface\\Buttons\\WHITE8x8"
local QUESTION = "Interface\\Icons\\INV_Misc_QuestionMark"

-- === data access ==========================================================

local function ensureData()
    if type(AA.ClassicTalentBuilds) == "table" then return AA.ClassicTalentBuilds end
    -- Not loaded by anything else yet: pull the data file in once. A failure
    -- leaves the table nil and the caller shows an honest message.
    pcall(function()
        local root = AA.ROOT
        if Host and Host.Require and type(root) == "string" then
            Host:Require(root .. "aa/data/classic_beta/talent_builds.lua", AA)
        end
    end)
    if type(AA.ClassicTalentBuilds) == "table" then return AA.ClassicTalentBuilds end
    return nil
end

local function classData(classToken)
    if type(classToken) ~= "string" then return nil end
    local all = ensureData()
    local d = all and all[string.upper(classToken)]
    if type(d) ~= "table" or type(d.nodes) ~= "table" then return nil end
    return d
end

-- === pure layout ==========================================================

-- Layout(classToken, build) ->
--   { class=, specs={..}, nodes={ {nodeID,tree,row,col,finalRank,maxRanks,
--       level,levels={..},picked,name,spell}, ... }, totals={a,b,c},
--     maxRow=, picks=N, lastLevel= }
-- or nil, "reason" when the class is unknown. A nil / empty build is legal: it
-- yields the full tree with nothing picked.
function View.Layout(classToken, build)
    local d = classData(classToken)
    if not d then return nil, "unknown class" end

    local final, firstLevel, levelsOf = {}, {}, {}
    local picks = (type(build) == "table" and type(build.picks) == "table") and build.picks or {}
    local count = 0
    for i = 1, #picks do
        local p = picks[i]
        local id = type(p) == "table" and p[1] or nil
        local rank = type(p) == "table" and tonumber(p[2]) or nil
        if id ~= nil and rank then
            count = count + 1
            local lvl = FIRST_LEVEL - 1 + i
            if (final[id] or 0) < rank then final[id] = rank end
            if not firstLevel[id] then firstLevel[id] = lvl end
            levelsOf[id] = levelsOf[id] or {}
            levelsOf[id][rank] = lvl
        end
    end

    -- Some bundles list ONE entry per node (final rank, grouped by tree and row) instead of one
    -- entry per point. Then the entry index is not a spending order, so claiming a level for a
    -- node would be a made-up number: leave levels unset and the window omits them.
    local sumFinal = 0
    for _, r in pairs(final) do sumFinal = sumFinal + r end
    local ordered = (count == sumFinal)
    if not ordered then firstLevel, levelsOf = {}, {} end

    local nodes, totals, maxRow = {}, { 0, 0, 0 }, 0
    for id, n in pairs(d.nodes) do
        local tree = tonumber(n.spec) or 1
        local row = tonumber(n.row) or 1
        local col = tonumber(n.col) or 1
        if row > maxRow then maxRow = row end
        local fr = final[id] or 0
        local rec = {
            nodeID = id, tree = tree, row = row, col = col,
            finalRank = fr, maxRanks = tonumber(n.maxRanks) or 1,
            level = firstLevel[id], levels = levelsOf[id] or {},
            picked = fr > 0, name = n.name, spell = n.spell,
        }
        nodes[#nodes + 1] = rec
        if rec.picked and totals[tree] then totals[tree] = totals[tree] + fr end
    end
    table.sort(nodes, function(a, b)
        if a.tree ~= b.tree then return a.tree < b.tree end
        if a.row ~= b.row then return a.row < b.row end
        if a.col ~= b.col then return a.col < b.col end
        return tostring(a.nodeID) < tostring(b.nodeID)
    end)

    return {
        class = string.upper(classToken), specs = d.specs or {}, nodes = nodes,
        totals = totals, maxRow = maxRow, picks = count,
        lastLevel = (ordered and count > 0) and (FIRST_LEVEL - 1 + count) or nil,
        ordered = ordered,
    }
end

-- === small client helpers (all pcall'd) ===================================

local function spellTexture(spell)
    local t
    pcall(function()
        if C_Spell and C_Spell.GetSpellTexture then t = C_Spell.GetSpellTexture(spell) end
    end)
    if t == nil or t == false or t == 0 then return QUESTION end
    return t
end

local function specIcon(classToken, specIdx, d)
    -- Prefer the icon of the tree's first node: the data carries no spec icon.
    local best
    pcall(function()
        if not d then return end
        for _, n in pairs(d.nodes) do
            if n.spec == specIdx and n.row == 1 and n.spell then
                if not best or n.col < best.col then best = n end
            end
        end
    end)
    if best then return spellTexture(best.spell) end
    return QUESTION
end

local function themeRGB(key, dr, dg, db)
    local r, g, b
    pcall(function()
        local T = AA.Theme
        if T and T.c then r, g, b = T.c(key) end
    end)
    if type(r) == "number" and type(g) == "number" and type(b) == "number" then return r, g, b end
    return dr, dg, db
end

local function setColorTex(tex, r, g, b, a)
    pcall(function() tex:SetColorTexture(r, g, b, a or 1) end)
end

local function buildLine(b)
    local s = tostring(b.name or "Build")
    if b.split then s = s .. "  (" .. tostring(b.split) .. ")" end
    return s
end

-- === the window ===========================================================

local state = { frames = {}, pos = {} }

local function showTooltip(nf, rec, buildName)
    pcall(function()
        if not GameTooltip then return end
        GameTooltip:SetOwner(nf, "ANCHOR_RIGHT")
        GameTooltip:SetText(tostring(rec.name or rec.nodeID), 1, 0.82, 0)
        if rec.picked then
            GameTooltip:AddLine("Rank " .. rec.finalRank .. "/" .. rec.maxRanks, 0.3, 1, 0.3)
            if rec.level then
                GameTooltip:AddLine("Take at level " .. rec.level, 1, 1, 1)
            end
            for rk = 2, rec.maxRanks do
                if rec.levels[rk] then
                    GameTooltip:AddLine("  rank " .. rk .. " at level " .. rec.levels[rk], 0.8, 0.8, 0.8)
                end
            end
        else
            GameTooltip:AddLine("Not taken in this build (max " .. rec.maxRanks .. ")", 0.6, 0.6, 0.6)
        end
        local desc
        pcall(function()
            if C_Spell and C_Spell.GetSpellDescription and rec.spell then
                desc = C_Spell.GetSpellDescription(rec.spell)
            end
        end)
        if type(desc) == "string" and desc ~= "" then
            GameTooltip:AddLine(desc, 0.9, 0.9, 0.9, true)
        end
        GameTooltip:Show()
    end)
end

local function makeNode(parent, size)
    local nf = CreateFrame("Button", nil, parent)
    nf:SetSize(size or 36, size or 36)
    nf.border = nf:CreateTexture(nil, "BACKGROUND")
    nf.border:SetPoint("TOPLEFT", -2, 2)
    nf.border:SetPoint("BOTTOMRIGHT", 2, -2)
    nf.icon = nf:CreateTexture(nil, "ARTWORK")
    nf.icon:SetAllPoints()
    pcall(function() nf.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93) end)
    nf.badge = nf:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    nf.badge:SetPoint("BOTTOMRIGHT", 3, -3)
    nf:SetScript("OnEnter", function(me) if me._rec then showTooltip(me, me._rec) end end)
    nf:SetScript("OnLeave", function() pcall(function() GameTooltip:Hide() end) end)
    return nf
end

local function paintNode(nf, rec)
    nf._rec = rec
    local tex = spellTexture(rec.spell)
    nf.icon:SetTexture(tex)
    if rec.picked then
        pcall(function() nf.icon:SetDesaturated(false) end)
        pcall(function() nf.icon:SetVertexColor(1, 1, 1, 1) end)
        setColorTex(nf.border, 1, 0.82, 0.1, 1)
        nf.badge:SetText("|cFFFFFF66" .. rec.finalRank .. "/" .. rec.maxRanks .. "|r")
        pcall(function() nf:SetAlpha(1) end)
    else
        pcall(function() nf.icon:SetDesaturated(true) end)
        pcall(function() nf.icon:SetVertexColor(0.45, 0.45, 0.45, 1) end)
        setColorTex(nf.border, 0.18, 0.18, 0.18, 1)
        nf.badge:SetText("")
        pcall(function() nf:SetAlpha(0.75) end)
    end
end

local function refresh(w)
    local build = w.builds[w.sel]
    local lay = View.Layout(w.class, build)
    if not lay then return end
    for i, bb in ipairs(w.buildBtns) do
        local on = (i == w.sel)
        pcall(function()
            bb.text:SetText((on and "|cFFFFD100" or "|cFFBBBBBB") .. buildLine(w.builds[i]) .. "|r")
            if on then setColorTex(bb.bg, 0.30, 0.25, 0.05, 0.95) else setColorTex(bb.bg, 0.12, 0.12, 0.14, 0.9) end
        end)
    end
    for t = 1, 3 do
        local th = w.treeHeads[t]
        if th then
            pcall(function()
                th.name:SetText(tostring(lay.specs[t] or ("Tree " .. t)))
                th.points:SetText(tostring(lay.totals[t] or 0) .. " points")
            end)
        end
    end
    for _, rec in ipairs(lay.nodes) do
        local nf = w.nodeFrames[rec.nodeID]
        if nf then paintNode(nf, rec) end
    end
    -- No build note under the trees (owner: just the trees, no prose).
    w.lastLayout = lay
end

-- buildBody(parent, x0, y0, width, classToken, builds, d, defaultBuild)
-- Draws the build selector, legend, three trees and the build note into `parent`,
-- positioned from parent's TOPLEFT at (x0, y0 down). Node size follows the width
-- (clamped 24..40). Returns the record w; w.height is the total height used.
local MIN_NODE, MAX_NODE = 24, 40
local BTN_H = 22
local BTN_MIN_W = 150

local function buildBody(parent, x0, y0, width, classToken, builds, d, defaultBuild)
    local w = { class = classToken, builds = builds, sel = 1, nodeFrames = {},
                buildBtns = {}, treeHeads = {} }
    if defaultBuild then
        for i, b in ipairs(builds) do
            if b == defaultBuild or b.name == defaultBuild or b.key == defaultBuild
               or i == defaultBuild then w.sel = i end
        end
    end
    local lay0 = View.Layout(classToken, builds[w.sel])
    local rows = (lay0 and lay0.maxRow) or 7

    -- Geometry from the width: three trees, four columns each.
    local treeW = math.floor(width / 3)
    local cell = math.floor((treeW - 8) / COLS)
    local node = cell - 10
    if node > MAX_NODE then node = MAX_NODE elseif node < MIN_NODE then node = MIN_NODE end
    if cell < node + 6 then cell = node + 6 end
    treeW = COLS * cell + 8
    w.node, w.cell = node, cell

    local y = y0

    -- Build selector: as many per line as fit, wrapping onto more lines.
    local per = math.floor((width + 4) / (BTN_MIN_W + 4))
    if per < 1 then per = 1 elseif per > 3 then per = 3 end
    if per > #builds then per = #builds end
    local bw = math.floor((width - 4 * (per - 1)) / per)
    for i, b in ipairs(builds) do
        local bb = CreateFrame("Button", nil, parent)
        bb:SetSize(bw, BTN_H)
        local line = math.floor((i - 1) / per)
        local colI = (i - 1) % per
        bb:SetPoint("TOPLEFT", parent, "TOPLEFT", x0 + colI * (bw + 4), -(y + line * (BTN_H + 4)))
        bb.bg = bb:CreateTexture(nil, "BACKGROUND")
        bb.bg:SetAllPoints()
        bb.text = bb:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        bb.text:SetPoint("CENTER")
        bb:SetScript("OnClick", function() w.sel = i; refresh(w) end)
        w.buildBtns[i] = bb
    end
    y = y + math.ceil(#builds / per) * (BTN_H + 4) + 4

    local top = y
    for t = 1, 3 do
        local tx = x0 + (t - 1) * treeW
        local th = {}
        th.icon = parent:CreateTexture(nil, "ARTWORK")
        th.icon:SetSize(26, 26)
        th.icon:SetPoint("TOPLEFT", parent, "TOPLEFT", tx + 4, -top)
        th.icon:SetTexture(specIcon(classToken, t, d))
        pcall(function() th.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93) end)
        th.name = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        th.name:SetPoint("TOPLEFT", parent, "TOPLEFT", tx + 36, -top)
        th.points = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        th.points:SetPoint("TOPLEFT", parent, "TOPLEFT", tx + 36, -(top + 14))
        w.treeHeads[t] = th
    end

    for id, n in pairs(d.nodes) do
        local nf = makeNode(parent, node)
        local t = tonumber(n.spec) or 1
        local nx = x0 + (t - 1) * treeW + 4 + ((tonumber(n.col) or 1) - 1) * cell + (cell - node) / 2
        local ny = top + TREEHEAD_H + ((tonumber(n.row) or 1) - 1) * cell + (cell - node) / 2
        nf:SetPoint("TOPLEFT", parent, "TOPLEFT", nx, -ny)
        w.nodeFrames[id] = nf
        w.nodeCount = (w.nodeCount or 0) + 1
    end
    y = top + TREEHEAD_H + rows * cell + 4

    refresh(w)
    w.height = (y - y0) + 6
    return w
end

local function newWindow(classToken, builds, opts, d)
    local width = PAD * 2 + 3 * TREE_W
    local f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
    pcall(function()
        f:SetBackdrop({
            bgFile = WHITE,
            edgeFile = "Interface\Tooltips\UI-Tooltip-Border",
            edgeSize = 12,
            insets = { left = 3, right = 3, top = 3, bottom = 3 },
        })
        local r, g, b = themeRGB("bg_deep", 0.06, 0.06, 0.08)
        f:SetBackdropColor(r, g, b, 0.96)
        f:SetBackdropBorderColor(0.35, 0.36, 0.40, 0.9)
    end)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", f.StartMoving)
    f:SetScript("OnDragStop", function(me)
        me:StopMovingOrSizing()
        pcall(function()
            local p, _, rp, x, y = me:GetPoint(1)
            state.pos[classToken] = { p, rp, x, y }
        end)
    end)
    pcall(function() f:SetFrameStrata("DIALOG") end)
    local saved = state.pos[classToken]
    if saved then
        pcall(function()
            f:ClearAllPoints()
            f:SetPoint(saved[1], UIParent, saved[2], saved[3], saved[4])
        end)
    end

    local title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    title:SetPoint("TOPLEFT", PAD, -9)
    title:SetText(tostring((opts and opts.title) or (classToken .. " Talent Tree")))

    local close = CreateFrame("Button", nil, f)
    close:SetSize(20, 20)
    close:SetPoint("TOPRIGHT", -6, -6)
    close.text = close:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    close.text:SetPoint("CENTER")
    close.text:SetText("X")
    close:SetScript("OnClick", function() f:Hide() end)
    close:SetScript("OnEnter", function(me) pcall(function() me.text:SetText("|cFFFF5555X|r") end) end)
    close:SetScript("OnLeave", function(me) pcall(function() me.text:SetText("X") end) end)

    local w = buildBody(f, PAD, HEADER_H, width - 2 * PAD, classToken, builds, d, opts and opts.defaultBuild)
    w.frame = f
    f:SetSize(width, HEADER_H + w.height + PAD)
    return w
end

local function messageWindow(text)
    local f = state.msg
    if not f then
        f = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
        f:SetSize(360, 60)
        f:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
        pcall(function()
            f:SetBackdrop({ bgFile = WHITE, edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
                edgeSize = 12, insets = { left = 3, right = 3, top = 3, bottom = 3 } })
            f:SetBackdropColor(0.06, 0.06, 0.08, 0.96)
        end)
        f:SetMovable(true); f:EnableMouse(true)
        f:RegisterForDrag("LeftButton")
        f:SetScript("OnDragStart", f.StartMoving)
        f:SetScript("OnDragStop", f.StopMovingOrSizing)
        f.text = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        f.text:SetPoint("CENTER")
        f.text:SetWidth(330)
        local x = CreateFrame("Button", nil, f)
        x:SetSize(20, 20); x:SetPoint("TOPRIGHT", -4, -4)
        x.text = x:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        x.text:SetPoint("CENTER"); x.text:SetText("X")
        x:SetScript("OnClick", function() f:Hide() end)
        state.msg = f
    end
    f.text:SetText(text)
    f:Show()
    return f
end

local function isClassic()
    local ok, r = pcall(function()
        local F = AA.Flavour
        return F and F.IsClassic and F:IsClassic()
    end)
    -- A nil is a question, not a no: only an answer of exactly false refuses.
    if ok and r == false then return false end
    return true
end

-- Open(classToken, builds, opts): toggles the window for that class.
-- Returns the window record (frames, selected index, last layout) or nil.
function View.Open(classToken, builds, opts)
    opts = opts or {}
    if not isClassic() then return nil end
    local key = type(classToken) == "string" and string.upper(classToken) or nil
    local d = key and classData(key)
    if not d then
        messageWindow("No talent tree data for class '" .. tostring(classToken) .. "'.")
        return nil
    end
    if type(builds) ~= "table" or #builds == 0 then
        messageWindow("No talent builds are published for this spec yet.")
        return nil
    end

    -- The cached window is rebuilt when the builds list changed (a different spec).
    local cached = state.frames[key]
    if cached and cached.builds ~= builds then
        pcall(function() cached.frame:Hide() end)
        cached = nil
        state.frames[key] = nil
    end
    if cached then
        if cached.frame:IsShown() then cached.frame:Hide() else cached.frame:Show() end
        return cached
    end
    local ok, w = pcall(newWindow, key, builds, opts, d)
    if not ok then
        pcall(function() AA.Log:Debug("TalentView", "build failed: %s", tostring(w)) end)
        messageWindow("The talent tree could not be drawn.")
        return nil
    end
    state.frames[key] = w
    return w
end

-- Embed(parent, x, y, width, classToken, builds) -> height, holder
-- Draws the tree INLINE (no window chrome) into `parent`, with its top-left at
-- (x, y) from parent's TOPLEFT (y is negative going down, as rotation_settings
-- uses). All frames hang off ONE holder frame, which is returned so the caller
-- can track and release it like any other row. Returns nil, reason on failure.
function View.Embed(parent, x, y, width, classToken, builds)
    if not parent then return nil, "no parent" end
    if not isClassic() then return nil, "not classic" end
    local key = type(classToken) == "string" and string.upper(classToken) or nil
    local d = key and classData(key)
    if not d then return nil, "no tree data for class" end
    if type(builds) ~= "table" or #builds == 0 then return nil, "no builds" end
    local holder = CreateFrame("Frame", nil, parent)
    holder:SetPoint("TOPLEFT", parent, "TOPLEFT", x or 0, y or 0)
    local ok, w = pcall(buildBody, holder, 0, 0, width or 560, key, builds, d, nil)
    if not ok then
        pcall(function() holder:Hide(); holder:SetParent(nil) end)
        return nil, tostring(w)
    end
    holder:SetSize(width or 560, w.height)
    w.frame = holder
    return w.height, holder, w
end

-- AddTab(ui, classToken, builds): on a settings tab `ui` (a tab object with
-- :Text / :Sep, as rotation_build_tab.lua uses), list the builds and add a
-- clickable "Open talent tree" row.
function View.AddTab(ui, classToken, builds)
    if not ui or type(ui.Text) ~= "function" then return nil end
    local gray = ""
    pcall(function()
        local LN = AA.Engine
        gray = (LN and LN.colors and LN.colors.gray) or ""
    end)
    if type(ui.Sep) == "function" then ui:Sep() end
    ui:Text({ text = "Talent Tree", header = true, size = 12 })
    if type(builds) ~= "table" or #builds == 0 then
        ui:Text({ text = gray .. "No talent builds are published for this spec yet.", size = 10 })
        return ui
    end
    ui:Text({
        text = gray .. "Shows which talents each build takes and at which level. "
            .. "It does not apply anything.",
        size = 10,
    })
    for _, b in ipairs(builds) do
        local line = "   " .. buildLine(b)
        ui:Text({ text = line, size = 11, paddingLeft = 5, paddingTop = 3 })
        if type(b.note) == "string" and b.note ~= "" then
            ui:Text({ text = "      " .. gray .. b.note, size = 10 })
        end
    end
    ui:Text({
        text = "   |cFF69CCF0[Open talent tree]|r",
        size = 11, paddingLeft = 5, paddingTop = 3,
        OnClick = function() View.Open(classToken, builds) end,
    })
    return ui
end

-- AddTabFromNs(ui, classToken, ns): the bundle-facing entry point. Bundles publish their
-- builds in a few shapes (ns.talents = { builds = {...} } or a bare list, ns.talentBuilds =
-- {...}; a list or a keyed map; label / name / title; note / notes / summary). This reads
-- whichever is there, normalises to { name, split, note, picks }, and calls AddTab.
local function flat(v)
    if type(v) == "string" then return v end
    if type(v) == "table" then
        local out = {}
        for _, x in ipairs(v) do if type(x) == "string" then out[#out + 1] = x end end
        if #out > 0 then return table.concat(out, "  ") end
    end
    return nil
end

function View.Normalise(ns)
    local out = {}
    if type(ns) ~= "table" then return out end
    local t = ns.talents or ns.talentBuilds
    if type(t) ~= "table" then return out end
    local src = type(t.builds) == "table" and t.builds or t
    local list = {}
    if #src > 0 then
        for i = 1, #src do list[#list + 1] = { key = tostring(i), b = src[i] } end
    else
        for k, v in pairs(src) do if type(v) == "table" then list[#list + 1] = { key = tostring(k), b = v } end end
        table.sort(list, function(x, y)
            local dx, dy = x.b.default == true, y.b.default == true
            if dx ~= dy then return dx end
            return x.key < y.key
        end)
    end
    for _, e in ipairs(list) do
        local b = e.b
        if type(b) == "table" and type(b.picks) == "table" then
            out[#out + 1] = {
                name = b.label or b.name or b.title or b.key or e.key,
                split = b.split,
                note = flat(b.note) or flat(b.notes) or flat(b.summary) or (type(b.when) == "string" and b.when or nil),
                picks = b.picks,
            }
        end
    end
    return out
end

function View.AddTabFromNs(ui, classToken, ns)
    local ok, res = pcall(function()
        if not ui or type(ui.Text) ~= "function" then return nil end
        local builds = View.Normalise(ns)
        if #builds == 0 then
            ui:Text({ text = "No talent builds are published for this spec yet.", size = 10 })
            return ui
        end
        -- The renderer (rotation_settings.lua) draws type "talenttree" inline and, on a tab
        -- that has one, draws NOTHING else. The declarative tab (aa/core/ui_declarative.lua)
        -- copies only the fields it knows into a fresh element, so the element has to be
        -- declared through its own kind, not patched afterwards.
        if type(ui.TalentTree) == "function" then
            ui:TalentTree({ classToken = classToken, builds = builds })
        else
            ui:Text({ text = "The talent tree needs a newer engine." , size = 10 })
        end
        return ui
    end)
    if ok then return res end
    return nil
end

return View
