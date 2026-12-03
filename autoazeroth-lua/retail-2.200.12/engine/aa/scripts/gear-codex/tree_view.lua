-- aa/scripts/gear-codex/tree_view.lua -- draws the model from tree_data.lua.
--
-- Shows ONE player's build. There is deliberately no "most popular" heatmap
-- mode: it was built, the owner saw it and called it pointless (2026-09-18),
-- and a mode nobody wants is a mode that still has to be maintained.
--
-- === IT LOOKS LIKE BLIZZARD'S TREE BECAUSE IT USES BLIZZARD'S ART ========
--
-- The first attempt drew its own gold rectangle per node and came out a solid
-- wall of yellow squares -- the "border" was a filled texture painted OVER the
-- icon, and every node read as taken. Both are fixed, and the frames are now
-- the client's own node art, PROBED rather than guessed (2026-09-18):
--
--   talents-node-square-yellow / -gray / -locked   40x40   active talents
--   talents-node-circle-yellow / -gray / -locked   40x40   passive talents
--   talents-node-choice-yellow / -gray / -locked   58x52   choice nodes
--   talents-heroclass-<class>-<spec>              200x200  hero tree badge
--
-- Names that do NOT exist on this build and must not be reintroduced from
-- memory: -selected, -disabled, -maxed, -partial, talents-arrow-line,
-- ui-frame-talents-line-2x. All 14 were tested and came back nil.
--
-- === EVERYTHING IS POOLED ================================================
--
-- A WoW frame cannot be destroyed, only hidden (render.lua's header says this
-- about the `bag`). A 102-node tree redrawn on every dropdown change would leak
-- ~102 buttons and ~150 lines each time, so nodes and lines are reused and the
-- surplus hidden.
local Host, AA = ...

AA.GearCodex = AA.GearCodex or {}
local GC = AA.GearCodex
local TreeView = {}
GC.TreeView = TreeView

local Theme = AA.Theme
local LOG = "Gear Advisor"

local PAD      = 16     -- margin inside the canvas
local MIN_NODE = 13     -- below this the icons are unreadable anyway
local MAX_NODE = 44

local function num(v) return type(v) == "number" and v or tonumber(v) end

-- Node shape follows Blizzard's own convention: choice nodes are the octagon,
-- passive talents are circles, everything castable is a square.
local SHAPE = { square = "talents-node-square-", circle = "talents-node-circle-",
                choice = "talents-node-choice-" }

local function shapeFor(node, entry)
    if (node.type or 0) == 2 or #node.entries > 1 then return SHAPE.choice end
    local passive = false
    if entry and entry.spellID then
        pcall(function()
            if C_Spell and C_Spell.IsSpellPassive then
                passive = C_Spell.IsSpellPassive(entry.spellID) and true or false
            end
        end)
    end
    return passive and SHAPE.circle or SHAPE.square
end

-- === POOLS ===============================================================

local function takeLine(view)
    local p = view._linePool
    p.n = p.n + 1
    local l = p[p.n]
    if not l then
        l = view.canvas:CreateLine(nil, "BACKGROUND")
        p[p.n] = l
    end
    l:Show()
    return l
end

local function takeNode(view)
    local p = view._nodePool
    p.n = p.n + 1
    local b = p[p.n]
    if not b then
        b = CreateFrame("Button", nil, view.canvas)

        -- The spell icon sits UNDER the frame art, inset so the ring shows.
        local tex = b:CreateTexture(nil, "ARTWORK")
        tex:SetTexCoord(0.08, 0.92, 0.08, 0.92)
        b.tex = tex

        -- Blizzard's node frame, drawn OVER the icon. It is a ring with a
        -- transparent middle, which is exactly why the icon stays visible --
        -- the thing the hand-rolled gold rectangle got wrong.
        local ring = b:CreateTexture(nil, "OVERLAY")
        ring:SetAllPoints()
        b.ring = ring

        local rank = b:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(rank, 10, "gold")
        rank:SetPoint("BOTTOMRIGHT", b, "BOTTOMRIGHT", 2, -2)
        b.rank = rank

        p[p.n] = b
    end
    b:Show()
    return b
end

local function resetPools(view)
    view._linePool.n, view._nodePool.n = 0, 0
end

local function hideSurplus(view)
    local lp, np = view._linePool, view._nodePool
    for i = lp.n + 1, #lp do if lp[i] then lp[i]:Hide() end end
    for i = np.n + 1, #np do if np[i] then np[i]:Hide() end end
end

-- === DRAW ================================================================

function TreeView:Draw(model, sel, opts)
    if not self.canvas or not model then return 0 end
    opts = opts or {}
    sel = sel or {}
    resetPools(self)

    local w = self.canvas:GetWidth() or 0
    local h = self.canvas:GetHeight() or 0
    if w < 60 or h < 60 then hideSurplus(self); return 0 end

    local sub = opts.subTree
    local group = opts.group
    local function shown(node)
        if not node.visible then return false end
        -- Only the hero sub-tree this build actually took; both sit in the same
        -- coordinate space and drawing both overlaps them into mush.
        if node.subTree and sub and node.subTree ~= sub then return false end
        -- ONE TREE AT A TIME. All three share one coordinate space, so drawing
        -- them together needs a window three times wider than it needs to be.
        if group and node.group ~= group then return false end
        return true
    end

    -- Bounds of what is ACTUALLY being drawn, not of the whole tree -- showing
    -- one group must zoom to that group, or it sits in a third of the canvas
    -- with the rest empty.
    local b = { minX = math.huge, maxX = -math.huge, minY = math.huge, maxY = -math.huge }
    local any = false
    for _, nid in ipairs(model.order) do
        local n = model.nodes[nid]
        if n and shown(n) then
            any = true
            if n.x < b.minX then b.minX = n.x end
            if n.x > b.maxX then b.maxX = n.x end
            if n.y < b.minY then b.minY = n.y end
            if n.y > b.maxY then b.maxY = n.y end
        end
    end
    if not any then hideSurplus(self); self._drawn = 0; return 0 end

    local spanX = math.max(1, b.maxX - b.minX)
    local spanY = math.max(1, b.maxY - b.minY)

    -- Size the icon from the TIGHTEST spacing in the tree, so nodes can never
    -- overlap however the panel is shaped.
    local sx = math.max(1, w - PAD * 2) / spanX
    local sy = math.max(1, h - PAD * 2) / spanY
    local node = math.floor(math.min((model.gapX or 600) * sx, (model.gapY or 600) * sy)) - 3
    if node < MIN_NODE then node = MIN_NODE end
    if node > MAX_NODE then node = MAX_NODE end

    -- Re-fit with the icon size known, so edge nodes are not clipped.
    sx = math.max(1, w - PAD * 2 - node) / spanX
    sy = math.max(1, h - PAD * 2 - node) / spanY
    local function project(x, y)
        return PAD + node / 2 + (x - b.minX) * sx,
               -(PAD + node / 2 + (y - b.minY) * sy)
    end

    for _, e in ipairs(model.edges) do
        local a, z = model.nodes[e.from], model.nodes[e.to]
        if a and z and shown(a) and shown(z) then
            local ax, ay = project(a.x, a.y)
            local zx, zy = project(z.x, z.y)
            local line = takeLine(self)
            line:SetThickness(2)
            if sel[e.from] and sel[e.to] then line:SetColorTexture(0.95, 0.80, 0.25, 0.85)
            else line:SetColorTexture(0.30, 0.30, 0.32, 0.55) end
            line:SetStartPoint("TOPLEFT", self.canvas, ax, ay)
            line:SetEndPoint("TOPLEFT", self.canvas, zx, zy)
        end
    end

    local drawn = 0
    for _, nid in ipairs(model.order) do
        local n = model.nodes[nid]
        if n and shown(n) then
            local pick = sel[nid]
            local entry = n.entries[(pick and pick.entry) or 1] or n.entries[1]
            if entry then
                drawn = drawn + 1
                self:_paintNode(n, entry, pick, project, node)
            end
        end
    end

    hideSurplus(self)
    self._drawn = drawn
    return drawn
end

function TreeView:_paintNode(n, entry, pick, project, size)
    local x, y = project(n.x, n.y)
    local bt = takeNode(self)
    local shape = shapeFor(n, entry)

    -- The choice atlas is 58x52, not square; scaling it to a square box
    -- squashes the octagon, so it keeps its aspect.
    local w, h = size, size
    if shape == SHAPE.choice then w = math.floor(size * 58 / 52 + 0.5) end
    bt:SetSize(w, h)
    bt:ClearAllPoints()
    bt:SetPoint("CENTER", self.canvas, "TOPLEFT", x, y)

    bt.tex:ClearAllPoints()
    bt.tex:SetPoint("CENTER")
    local inset = math.floor(size * 0.70 + 0.5)
    bt.tex:SetSize(inset, inset)
    bt.tex:SetTexture(entry.icon or 134400)

    pcall(function() bt.ring:SetAtlas(shape .. (pick and "yellow" or "gray")) end)

    if pick then
        bt.tex:SetVertexColor(1, 1, 1)
        bt.tex:SetAlpha(1)
        pcall(function() bt.tex:SetDesaturated(false) end)
    else
        bt.tex:SetVertexColor(0.55, 0.55, 0.55)
        bt.tex:SetAlpha(0.55)
        pcall(function() bt.tex:SetDesaturated(true) end)
    end

    -- Only multi-rank talents carry a badge; "1/1" on everything is noise.
    if pick and (n.maxRanks or 1) > 1 then
        bt.rank:SetText(string.format("%d/%d", pick.rank or 1, n.maxRanks))
        bt.rank:Show()
    else
        bt.rank:SetText("")
    end

    self:_tooltip(bt, entry, n, pick)
end

function TreeView:_tooltip(button, entry, node, pick)
    button:SetScript("OnEnter", function(bt)
        if not entry.spellID then return end
        local ok = pcall(function()
            GameTooltip:SetOwner(bt, "ANCHOR_RIGHT")
            GameTooltip:SetSpellByID(entry.spellID)
            if pick then
                GameTooltip:AddLine(string.format("Talented %d/%d",
                    pick.rank or 1, node.maxRanks or 1), 0.95, 0.8, 0.25)
            else
                GameTooltip:AddLine("Not taken", 0.6, 0.6, 0.6)
            end
            GameTooltip:Show()
        end)
        if not ok then pcall(function() GameTooltip:Hide() end) end
    end)
    button:SetScript("OnLeave", function() pcall(function() GameTooltip:Hide() end) end)
end

-- === FRAME ===============================================================

function TreeView:Create(parent)
    if self.frame then return self.frame end

    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints()
    self.frame = f

    local canvas = CreateFrame("Frame", nil, f)
    canvas:SetPoint("TOPLEFT", f, "TOPLEFT", 0, -24)
    canvas:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", 0, 0)
    self.canvas = canvas

    self._linePool, self._nodePool = { n = 0 }, { n = 0 }

    self.title = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(self.title, 11, "gold")
    self.title:SetPoint("TOPLEFT", f, "TOPLEFT", 4, -6)

    self.note = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(self.note, 10, "text_dim")
    self.note:SetPoint("TOPRIGHT", f, "TOPRIGHT", -4, -6)

    return f
end

-- Repaint for one player. `player` nil means there is no per-player data --
-- which is the real state of the 3v3 and Solo payloads -- and that is SAID,
-- not papered over with an aggregate the owner did not ask for.
function TreeView:Show(build, player)
    if not self.frame then return end
    local model = GC.TreeData and GC.TreeData:Model()
    if not model then
        self.title:SetText("Talents")
        self.note:SetText("no talent tree for this spec")
        self:Draw(nil, nil)
        return
    end
    if not player or type(player.talents) ~= "table" then
        self.title:SetText("Talents")
        self.note:SetText("no talent data for this build")
        resetPools(self); hideSurplus(self)
        return
    end

    local sel, st = GC.TreeData:Select(model, player.talents)
    local sub = GC.TreeData:ActiveSubTree(model, sel)
    local group = self.group or "class"

    self.title:SetText("Talents -- " .. tostring(player.name or "?"))
    local drawn = self:Draw(model, sel, { subTree = sub, group = group }) or 0

    -- Count taken WITHIN the shown group, so the caption describes what is on
    -- screen rather than the whole tree.
    local taken = 0
    for nid in pairs(sel) do
        local n = model.nodes[nid]
        if n and n.group == group then taken = taken + 1 end
    end

    local subName = sub and model.subTrees[sub] and model.subTrees[sub].name
    self.note:SetText(string.format("%s%d of %d taken%s",
        (group == "hero" and subName) and (subName .. " | ") or "", taken, drawn,
        st.missed > 0 and (" | " .. st.missed .. " unmatched") or ""))

    if st.missed > 0 then
        AA.Log:Debug(LOG, "Talent names not on the tree: %s",
            table.concat(st.missedNames, ", "))
    end
end

function TreeView:Shutdown()
    if self.frame then pcall(function() self.frame:Hide() end) end
end

return TreeView
