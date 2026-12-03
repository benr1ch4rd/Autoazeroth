-- aa/scripts/gear-codex/tree_data.lua -- the talent tree MODEL.
--
-- Turns two things into one renderable structure:
--   1. the LIVE tree layout      -- where every node sits, what links it, what it is
--   2. a SCRAPED build's talents -- which nodes are taken, and at what rank
--
-- tree_view.lua draws the result. Nothing here creates a frame.
--
-- === WHY THE LAYOUT COMES FROM THE CLIENT, NOT FROM THE SCRAPE ===========
--
-- The scraped talent lists carry `name`, `slug`, `icon` and sometimes `rank`
-- and NOTHING ELSE -- no node ids, no coordinates, no spell ids (verified on
-- the wire, 2026-09-18, against the three cached builds in
-- data/gear-codex/*.json). A murlok `icon` is an https://render.worldofwarcraft
-- CDN url, which the client cannot load as a texture. So a tree cannot be
-- positioned from the scrape at all.
--
-- C_Traits has all of it, and MEASURED 2026-09-18 on build 69587 it is not
-- secret: posX/posY/visibleEdges/maxRanks/ranksPurchased read plain, and
-- arithmetic and comparison on them inside pcall both succeed. Trait data is
-- CONFIG-scoped rather than unit-scoped, which is why it sits outside the taint
-- surface that makes unit reads painful everywhere else in this codebase.
--
-- === HOW A SCRAPED BUILD IS MAPPED ONTO IT ===============================
--
-- By talent NAME, resolved through the node's own spell:
--     node -> entryIDs -> entry.definitionID -> definition.spellID -> spell name
--
-- MEASURED against the real cached M+ build, 2026-09-18: 41/41 class, 37/37
-- spec and 26/26 hero names resolved for a player, and 41/41, 32/32, 26/26 for
-- the aggregate lists. A 100% hit rate on every category.
--
-- The obvious-looking alternative was decoding `talentsCode`, the Blizzard
-- loadout string the payload carries for enriched players. It was ABANDONED,
-- and the reason is worth keeping: its Midnight (serialization version 2) bit
-- layout is not the TWW one. Blizzard's own reader decodes the header cleanly
-- (version=2, specID=262, 16-byte tree hash, 642 bits total) and then the node
-- section does not fit ANY header width from 24 to 220 bits against the 214
-- nodes of tree 786 -- a sweep scored every offset and none decoded to the end,
-- let alone matched the live ranks. Name matching needs no format archaeology,
-- works for the aggregate lists too (which have no code at all), and was proven
-- exactly right on real data.
--
-- LIMIT, stated plainly: reading the live tree means we can only draw the tree
-- for the class and spec the player is CURRENTLY on. That is exactly what Gear
-- Codex shows (data.lua keys every build on cls:spec:content:heroTree), so it
-- costs nothing today. Browsing another class would need the DB2 trait tables
-- (`build_69273/character/traitnode.csv` + `traitedge.csv`), which were checked
-- and DO carry the same ids and positions -- tree 786 has the same 214 rows and
-- node 80978 matches the live probe byte for byte. That is the upgrade path; it
-- is not built.
local Host, AA = ...

AA.GearCodex = AA.GearCodex or {}
local GC = AA.GearCodex
local TreeData = {}
GC.TreeData = TreeData

local LOG = "Gear Advisor"

-- Every C_Traits read goes through one of these. Trait data measured PLAIN (see
-- the header) but a pcall still guards each call, because a nil table from an
-- unexpected config id must not throw inside an HTTP or timer callback -- the
-- failure mode render.lua's header is emphatic about.
local function num(v)
    if type(v) == "number" then return v end
    local n = tonumber(v)
    return n
end

local function call(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, res = pcall(fn, ...)
    if ok then return res end
    return nil
end

-- === WHICH TREE ==========================================================

-- The active config and its tree. Returns configID, treeID -- or nil, nil when
-- the player has no talent config yet (fresh character, or mid-load).
function TreeData:ActiveTree()
    local cid = call(C_ClassTalents and C_ClassTalents.GetActiveConfigID)
    if not cid then return nil, nil end
    local info = call(C_Traits and C_Traits.GetConfigInfo, cid)
    local trees = info and info.treeIDs
    local treeID = trees and trees[1]
    if not treeID then return nil, nil end
    return cid, treeID
end

-- === ONE NODE ============================================================

-- Resolve a node's entries to {spellID, name, icon}. A choice node has two;
-- index order is the client's own and is what `choice` in a decoded build
-- would refer to.
local function readEntries(cid, ni)
    local out = {}
    for idx, eid in ipairs(ni.entryIDs or {}) do
        local ei = call(C_Traits.GetEntryInfo, cid, eid)
        local di = ei and ei.definitionID and call(C_Traits.GetDefinitionInfo, ei.definitionID)
        local sid = di and num(di.spellID)
        if sid then
            local si = call(C_Spell.GetSpellInfo, sid)
            local nm = si and si.name
            -- definition.overrideIcon measured NIL on every sampled node, so the
            -- spell's own texture is the real source.
            local tex = call(C_Spell.GetSpellTexture, sid) or (di and num(di.overrideIcon))
            out[#out + 1] = {
                index   = idx,
                entryID = eid,
                spellID = sid,
                name    = type(nm) == "string" and nm or nil,
                icon    = num(tex),
                maxRanks = num(ei and ei.maxRanks) or num(ni.maxRanks) or 1,
            }
        end
    end
    return out
end

-- === THE MODEL ===========================================================

-- Build the whole tree once. Shape:
--   model.nodes[nodeID] = { id, x, y, type, maxRanks, subTree, visible, entries }
--   model.order[]       = node ids in the client's order (already ascending)
--   model.edges[]       = { from = nodeID, to = nodeID }
--   model.byName[lower] = { node = nodeID, entry = index }
--   model.bounds        = { minX, maxX, minY, maxY }
--   model.subTrees[id]  = { id, name, x, y, active }
function TreeData:Build()
    local cid, treeID = self:ActiveTree()
    if not cid then return nil end

    local ids = call(C_Traits.GetTreeNodes, treeID)
    if type(ids) ~= "table" or #ids == 0 then return nil end

    local m = {
        configID = cid, treeID = treeID,
        nodes = {}, order = {}, edges = {}, byName = {}, subTrees = {},
        bounds = { minX = math.huge, maxX = -math.huge, minY = math.huge, maxY = -math.huge },
    }

    for _, nid in ipairs(ids) do
        local ni = call(C_Traits.GetNodeInfo, cid, nid)
        local x, y = ni and num(ni.posX), ni and num(ni.posY)
        if ni and x and y then
            local node = {
                id       = nid,
                x        = x,
                y        = y,
                type     = num(ni.type) or 0,
                maxRanks = num(ni.maxRanks) or 1,
                subTree  = num(ni.subTreeID),
                -- isVisible is the client's own "does this belong to the spec
                -- the player is on" answer. 117 of 214 on the measured tree.
                visible  = ni.isVisible ~= false,
                entries  = readEntries(cid, ni),
            }
            m.nodes[nid] = node
            m.order[#m.order + 1] = nid

            local b = m.bounds
            if x < b.minX then b.minX = x end
            if x > b.maxX then b.maxX = x end
            if y < b.minY then b.minY = y end
            if y > b.maxY then b.maxY = y end

            for _, e in ipairs(node.entries) do
                if e.name then
                    -- First writer wins: a duplicate spell name across two nodes
                    -- would otherwise silently repoint an already-correct entry.
                    local k = e.name:lower()
                    if not m.byName[k] then
                        m.byName[k] = { node = nid, entry = e.index }
                    end
                end
            end

            for _, edge in ipairs((ni.visibleEdges or {})) do
                local target = num(edge.targetNode)
                if target then m.edges[#m.edges + 1] = { from = nid, to = target } end
            end
        end
    end

    self:_readSubTrees(m)
    self:_classify(m)
    self:_measureGrid(m)
    return m
end

-- Split the tree into its three real trees: CLASS, SPEC and HERO. They all live
-- in one coordinate space (Blizzard draws class on the left, hero in the middle,
-- spec on the right), which is why drawing all of them at once needs a window
-- far wider than anyone wants. Showing one at a time is what makes the icons
-- big enough to read.
--
-- HERO is exact -- those nodes carry a subTreeID. CLASS vs SPEC is found from
-- the LAYOUT rather than hardcoded x values: sort the distinct x positions of
-- the non-hero nodes and split at the widest gap between neighbours, which is
-- the empty corridor Blizzard leaves between the two trees. That survives a
-- class whose trees are not the same width, and a future patch moving them.
function TreeData:_classify(m)
    local xs = {}
    for _, nid in ipairs(m.order) do
        local n = m.nodes[nid]
        if n.visible and not n.subTree then xs[n.x] = true end
    end
    local vals = {}
    for v in pairs(xs) do vals[#vals + 1] = v end
    table.sort(vals)

    local splitAt, widest = nil, -1
    for i = 2, #vals do
        local gap = vals[i] - vals[i - 1]
        if gap > widest then widest = gap; splitAt = (vals[i] + vals[i - 1]) / 2 end
    end

    for _, nid in ipairs(m.order) do
        local n = m.nodes[nid]
        if n.subTree then n.group = "hero"
        elseif splitAt and n.x >= splitAt then n.group = "spec"
        else n.group = "class" end
    end
    m.splitX = splitAt
end

-- The tightest spacing anywhere in the tree, in model units. The view divides
-- by this to pick an icon size that CANNOT overlap -- the first render used a
-- fixed 26px and put the closest two node centres 23.7px apart, so the icons
-- sat on top of each other.
function TreeData:_measureGrid(m)
    local xs, ys = {}, {}
    for _, nid in ipairs(m.order) do
        local n = m.nodes[nid]
        if n.visible then xs[n.x] = true; ys[n.y] = true end
    end
    -- MEDIAN, not minimum. The tree's real grid is ~600 units, but a handful of
    -- pairs sit half a cell apart, and sizing every icon off that tightest pair
    -- drove the whole tree down to 13px in a 628px canvas. The median is the
    -- actual grid; the rare tight pair is allowed to crowd slightly, which is
    -- what Blizzard's own tree does with its wider choice nodes anyway.
    local function typical(set)
        local vals = {}
        for v in pairs(set) do vals[#vals + 1] = v end
        table.sort(vals)
        local gaps = {}
        for i = 2, #vals do
            local d = vals[i] - vals[i - 1]
            if d > 0 then gaps[#gaps + 1] = d end
        end
        if #gaps == 0 then return nil end
        table.sort(gaps)
        return gaps[math.ceil(#gaps / 2)]
    end
    m.gapX = typical(xs) or 600
    m.gapY = typical(ys) or 600
end

function TreeData:_readSubTrees(m)
    local specs = call(C_ClassTalents and C_ClassTalents.GetHeroTalentSpecsForClassSpec, m.configID)
    for _, sid in ipairs(type(specs) == "table" and specs or {}) do
        local si = call(C_Traits.GetSubTreeInfo, m.configID, sid)
        if si then
            m.subTrees[sid] = {
                id     = sid,
                name   = type(si.name) == "string" and si.name or ("Hero " .. tostring(sid)),
                x      = num(si.posX),
                y      = num(si.posY),
                icon   = si.iconElementID,
                active = si.isActive and true or false,
            }
        end
    end
end

-- Cached per tree. Talent changes and spec swaps invalidate it; the caller
-- (tree_view) hooks the events.
function TreeData:Model()
    local _, treeID = self:ActiveTree()
    if not treeID then return nil end
    if self._model and self._modelTree == treeID then return self._model end
    local m = self:Build()
    if m then
        self._model, self._modelTree = m, treeID
        AA.Log:Debug(LOG, "Talent model built: tree %d, %d nodes, %d edges.",
            treeID, #m.order, #m.edges)
    end
    return m
end

function TreeData:Invalidate()
    self._model, self._modelTree = nil, nil
end

-- === MAPPING A SCRAPED BUILD ONTO THE MODEL ==============================

-- talents is the scraped { class = {...}, spec = {...}, hero = {...} }, each a
-- list of { name, slug, rank?, players? }. Returns:
--   sel[nodeID] = { rank, entry, players }
--   stats       = { matched, missed, missedNames }
--
-- `players` is only present on the AGGREGATE lists and is what the heatmap
-- mode renders; a per-player list has `rank` instead. Both shapes go through
-- here so the view has one thing to draw.
function TreeData:Select(model, talents)
    local sel = { }
    local st  = { matched = 0, missed = 0, missedNames = {} }
    if not model or type(talents) ~= "table" then return sel, st end

    for _, group in ipairs({ "class", "spec", "hero" }) do
        for _, t in ipairs(type(talents[group]) == "table" and talents[group] or {}) do
            local nm = type(t) == "table" and t.name
            local hit = type(nm) == "string" and model.byName[nm:lower()] or nil
            if hit then
                st.matched = st.matched + 1
                local rank = num(t.rank)
                local players = num(t.players)

                -- BEING LISTED IS NOT BEING TAKEN, and reading it that way is
                -- what made the first render a solid wall of gold. The scrape
                -- lists every talent in the tree and marks the taken ones:
                -- a per-player entry carries `rank` ONLY when taken (measured
                -- 2026-09-18 on the cached M+ build: 28 of 41 class, 27 of 37
                -- spec, 13 of 26 hero -- 68 of 104 listed), and an aggregate
                -- entry carries `players`, which is 0 for a talent nobody ran.
                local taken = (rank ~= nil) or (players ~= nil and players > 0)
                if taken then
                    local cur = sel[hit.node]
                    if cur then
                        -- Both halves of one choice node listed: keep the
                        -- higher rank, and the entry that was actually taken.
                        if (rank or 1) > (cur.rank or 0) then
                            cur.rank, cur.entry = rank or 1, hit.entry
                        end
                        if players and players > (cur.players or 0) then cur.players = players end
                    else
                        sel[hit.node] = { rank = rank or 1, entry = hit.entry, players = players }
                    end
                end
            else
                st.missed = st.missed + 1
                if #st.missedNames < 8 then st.missedNames[#st.missedNames + 1] = tostring(nm) end
            end
        end
    end
    return sel, st
end

-- Which hero sub-tree a build actually took, by counting matched nodes per
-- sub-tree. The scrape names a heroTree but not always in a form that maps to a
-- sub-tree id, and the nodes themselves are unambiguous.
function TreeData:ActiveSubTree(model, sel)
    if not model then return nil end
    local best, bestN
    local tally = {}
    for nid in pairs(sel or {}) do
        local n = model.nodes[nid]
        if n and n.subTree then
            tally[n.subTree] = (tally[n.subTree] or 0) + 1
        end
    end
    for sid, n in pairs(tally) do
        if not bestN or n > bestN then best, bestN = sid, n end
    end
    return best
end

return TreeData
