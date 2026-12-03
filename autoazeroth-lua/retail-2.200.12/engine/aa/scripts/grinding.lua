-- @name Grinding
-- @version 0.4.0
-- @author AutoAzeroth
-- @description Kill-and-loot grinding on a recorded route, with town trips, a level ladder of routes and exploration errands
-- @icon Interface\Icons\Ability_Warrior_Rampage
-- @flavours classic_beta
-- @status WIP
--
-- aa/scripts/grinding.lua -- Grinding, as a SCRIPT.
--
-- Spec: docs/superpowers/specs/2026-10-21-grinding-v1-design.md. Plan:
-- docs/superpowers/plans/2026-10-21-grinding-v1.md.
--
-- THIS FILE IS THE PANEL AND THE LIFECYCLE. The decisions are elsewhere:
--   aa/systems/grind_logic.lua    pure: filter, cursor, trips, stops, ladder
--   aa/systems/grind_mode.lua     the runtime the quest engine is started with
--   aa/systems/grind_errands.lua  mailbox and bank stops on a town trip
--   aa/systems/grind_stats.lua    per-route stats
--
-- === WHAT THE PANEL DOES NOT HAVE (owner rulings, 2026-10-21) ===========
--
-- No bag or durability thresholds and no mail rules. A town trip is the
-- quest engine's existing vendor gate with Settings > Inventory > Vendoring;
-- what is mailed, to whom and how much gold are Settings > Inventory > Mail
-- Items. Grinding only says WHERE: the route's Vendor / Repair / Mailbox /
-- Bank slots (Route Recorder > Services).
-- "Skip mobs tagged by other players" is Settings > Combat's
-- combat.never_target_tapped and is shown, never duplicated.
--
-- No stop at level / after minutes / after deaths either (owner, 2026-10-21:
-- "we already have all this in settings"). They are Settings > Safety's --
-- stop_level, max_runtime_min, max_deaths, run by aa/systems/safety.lua on
-- AA.running whatever script is loaded, so they stop a grind with no glue
-- here. Grinding's own stop is the ladder finishing. The Exploration tab is
-- the Questing script's page (AA.Exploration.BuildPage) on the same keys.
--
-- === @flavours classic_beta =============================================
--
-- DELIBERATELY TAGGED, and the tag's default is the opposite of the rotation
-- rule: an ABSENT @flavours shows a script on EVERY flavour ([V2SYS-27.4]).
local Host, AA = ...

local LOG = "Grinding"

local script = AA.API:RegisterScript({
    name        = "Grinding",
    version     = "0.4.0",
    author      = "AutoAzeroth",
    slug        = "grinding",
    description = "Kill-and-loot grinding on a recorded route",
})
if not script then
    AA.Log:Error(LOG, "RegisterScript returned nil, so the script is inert.")
    return
end

local Grind = { script = script }
AA.Grinding = Grind

-- ---------------------------------------------------------------- config
--
-- Every grinding setting is an AA.Config key under grinding.* (spec D4), read
-- with the GrindLogic defaults. Grind.Cfg() is the one place they become the
-- GrindLogic cfg shape.

local function cfgGet(key, def)
    local v
    pcall(function() v = AA.Config:Get(key, def) end)
    if v == nil then return def end
    return v
end

local function cfgSet(key, v)
    pcall(function() AA.Config:Set(key, v) end)
end

local function defaults()
    local G = AA.GrindLogic
    return (G and G.Defaults()) or {}
end

local function bool(v, def)
    if v == true or v == false then return v end
    return def
end

local function clampNum(v, def, lo, hi)
    v = tonumber(v) or def
    if lo and v < lo then v = lo end
    if hi and v > hi then v = hi end
    return v
end

local function copyList(list)
    local out = {}
    for _, e in ipairs(type(list) == "table" and list or {}) do
        if type(e) == "table" then
            local id = tonumber(e.id)
            local name = type(e.name) == "string" and e.name ~= "" and e.name or nil
            if id or name then out[#out + 1] = { id = id, name = name } end
        end
    end
    return out
end

-- The settings reader is AA.GrindLogic.ReadSettings (aa/systems/grind_logic.lua),
-- shared with Grind Current Area so both scripts pull the same mobs; the level
-- ladder is Grinding's own and is added here.
function Grind.Cfg()
    local G = AA.GrindLogic
    local c = (G and G.ReadSettings) and G.ReadSettings(cfgGet) or defaults()
    c.ladder = Grind.LadderSteps()
    return c
end

-- ---------------------------------------------------------------- lists

local LIST_KEYS = { ["grinding.allow"] = true, ["grinding.block"] = true }

-- Add {id=, name=} to the allow or block list. Dedupes by id, else by
-- lower-case name. -> ok, why.
function Grind.ListAdd(listKey, entry)
    if not LIST_KEYS[listKey] then return false, "unknown list" end
    if type(entry) ~= "table" then return false, "nothing to add" end
    local id = tonumber(entry.id)
    if id and (id <= 0 or id ~= math.floor(id)) then id = nil end
    local name = type(entry.name) == "string" and entry.name:gsub("^%s+", ""):gsub("%s+$", "") or nil
    if name == "" then name = nil end
    if not (id or name) then return false, "needs a mob name or id" end
    local list = copyList(cfgGet(listKey))
    for _, e in ipairs(list) do
        if (id and e.id == id) or (not id and name and e.name and e.name:lower() == name:lower()) then
            return false, ("%s is already on the list"):format(name or tostring(id))
        end
    end
    list[#list + 1] = { id = id, name = name }
    cfgSet(listKey, list)
    return true, ("added %s"):format(name or tostring(id))
end

function Grind.ListRemove(listKey, i)
    if not LIST_KEYS[listKey] then return false end
    local list = copyList(cfgGet(listKey))
    if not list[i] then return false end
    table.remove(list, i)
    cfgSet(listKey, list)
    return true
end

-- ---------------------------------------------------------------- ladder

-- An ORDERED list of grinding routes, "grind <route> UNTIL level L" (owner,
-- 2026-10-21), stored at grinding.ladder_steps as GrindLogic.LadderSteps rows
-- { target=, untilLevel= } -- 0 is forever. As many steps as the user adds;
-- none is preset, and every until-level is theirs.
--
-- ROUTES ONLY (same day: "only show grinding scripts in this dropdown, not
-- ALL scripts"). The ladder could once switch to a script; a saved script
-- step is dropped on read (GrindLogic.LadderSteps), saved route steps kept.
--
-- The old ladder (grinding.ladder, "at level X switch to target") is
-- migrated once, best effort, by GrindLogic.LadderMigrate: the route selected
-- then is step 1. The old key is left as it was.
function Grind.LadderSteps()
    local G = AA.GrindLogic
    if not G then return {} end
    local raw = cfgGet("grinding.ladder_steps")
    if type(raw) ~= "table" then
        local old = cfgGet("grinding.ladder")
        local okM, migrated = pcall(G.LadderMigrate, old, cfgGet("grinding.route", "none"))
        if okM and type(migrated) == "table" and #migrated > 0 then
            cfgSet("grinding.ladder_steps", migrated)
            AA.Log:Info(LOG, "The level ladder is now %d ordered steps (migrated from the old rules).", #migrated)
            return G.LadderSteps(migrated)
        end
        return {}
    end
    return G.LadderSteps(raw)
end

function Grind.LadderSetSteps(steps)
    local G = AA.GrindLogic
    local clean = G and G.LadderSteps(steps) or {}
    cfgSet("grinding.ladder_steps", clean)
    return clean
end

-- A new step goes on the end, blank: the user picks its target and level.
function Grind.LadderAdd()
    local steps = Grind.LadderSteps()
    steps[#steps + 1] = { target = "", untilLevel = 0 }
    Grind.LadderSetSteps(steps)
    return #steps
end

function Grind.LadderRemove(i)
    local steps = Grind.LadderSteps()
    if not steps[i] then return false end
    table.remove(steps, i)
    Grind.LadderSetSteps(steps)
    return true
end

function Grind.LadderMove(i, dir)
    local steps = Grind.LadderSteps()
    local j = i + dir
    if not (steps[i] and steps[j]) then return false end
    steps[i], steps[j] = steps[j], steps[i]
    Grind.LadderSetSteps(steps)
    return true
end

-- field = "target" | "untilLevel".
function Grind.LadderEdit(i, field, v)
    local steps = Grind.LadderSteps()
    if not steps[i] then return false end
    if field ~= "target" and field ~= "untilLevel" then return false end
    steps[i][field] = v
    Grind.LadderSetSteps(steps)
    return true
end

-- ---------------------------------------------------------------- slot lines

-- One line of the Route tab's slot table. `fallback` = { n=, d= } (the nearest
-- known NPC), nil (none known), or a string (what an unset slot means, for
-- the Mailbox and Bank, which never fall back to a nearest one).
function Grind.SlotLine(label, slot, fallback)
    if type(slot) == "table" and tonumber(slot.x) and tonumber(slot.y) and tonumber(slot.z) then
        local who = tostring(slot.name or "?")
        if tonumber(slot.id) then who = ("%s (%d)"):format(who, slot.id) end
        return ("%s: %s  %.1f, %.1f, %.1f"):format(label, who, slot.x, slot.y, slot.z)
    end
    if type(fallback) == "string" then return ("%s: not set -- %s"):format(label, fallback) end
    if type(fallback) == "table" and fallback.n then
        return ("%s: not set -> nearest: %s (%d yd)"):format(label, tostring(fallback.n),
            math.floor((tonumber(fallback.d) or 0) + 0.5))
    end
    return ("%s: not set -> none known"):format(label)
end

-- The nearest known NPC of a travel category, as { n=, d= }, or nil.
local function nearestKnown(category)
    local T = AA.Travel
    if not (T and T._tableTarget) then return nil end
    local okT, t = pcall(T._tableTarget, T, category)
    if okT and type(t) == "table" and t.name then return { n = t.name, d = t.distance } end
    return nil
end

-- ---------------------------------------------------------------- routes

-- Route options come from AA.Routes, filtered to routes whose purpose serves
-- grinding (`general` routes serve every purpose). READ ON OPEN AND ON THE
-- REFRESH BUTTON ONLY: AA.Routes:List is a directory listing, and listing on
-- a timer has crashed the client (memory: no directory listing on a timer).
-- "Name (12)" for a plain route; on a Grinding route (Forever) the style says what
-- it is: "Name (Radius Farm - 60 yd)" (one centre, whose one stored point is not a
-- count worth showing), "Name (Radius Farm - 3 zones)" or
-- "Name (Looped Route - 12 points)". Only Forever ever
-- parses the grind headers (aa/systems/routes.lua sets meta.grindstyle), so
-- retail always gets "(N)".
local function routeLabel(r)
    local m = type(r.meta) == "table" and r.meta or {}
    local nm = r.name or r.key
    if m.grindstyle == "radius" then
        -- A Radius Farm with several zones (Route Recorder, 2026-11-09).
        local nz = type(m.grindzones) == "table" and #m.grindzones or 0
        if nz > 1 then return ("%s (Radius Farm - %d zones)"):format(nm, nz) end
        local rad = type(m.grind) == "table" and tonumber(m.grind.radius) or nil
        if rad and rad == rad and rad > 0 then
            return ("%s (Radius Farm - %d yd)"):format(nm, math.floor(rad + 0.5))
        end
    elseif m.grindstyle == "loop" then
        local n = tonumber(r.points) or 0
        return ("%s (Looped Route - %d %s)"):format(nm, n, n == 1 and "point" or "points")
    end
    return ("%s (%d)"):format(nm, r.points or 0)
end
Grind.RouteLabel = routeLabel

local function routeOptions()
    local out = { { key = "none", label = "None" } }
    if not AA.Routes then return out end
    local ok, list = pcall(function() return AA.Routes:List("grinding") end)
    if not ok or type(list) ~= "table" then return out end
    for i = 1, #list do
        local r = list[i]
        out[#out + 1] = { key = r.key, label = routeLabel(r) }
    end
    return out
end

-- The ladder's route list: GRINDING routes only (owner, 2026-10-21). A route's
-- kind is its @purpose (AA.Routes.PURPOSES, set in the Route Recorder); the
-- Route tab above also takes `general` routes, the ladder does not. Same rule
-- as routeOptions: on open / Refresh only, never on a timer.
function Grind.LadderRouteOptions()
    local out = {}
    if not AA.Routes then return out end
    local ok, list = pcall(function() return AA.Routes:List("grinding") end)
    if not ok or type(list) ~= "table" then return out end
    for i = 1, #list do
        local r = list[i]
        if type(r) == "table" and r.purpose == "grinding" and type(r.key) == "string" then
            out[#out + 1] = { key = r.key, label = routeLabel(r) }
        end
    end
    return out
end

-- ---------------------------------------------------------------- the target

-- Name and creature id of the current target, or nil + why. Both reads in
-- pcall and laundered; an unreadable one is said, never guessed.
function Grind.TargetEntry()
    local name, id
    pcall(function()
        if not AA.SafeBool(false, UnitExists, "target") then return end
        local n = UnitName("target")
        if AA.Unwrap then n = AA.Unwrap(n) end
        if type(n) == "string" and n ~= "" then name = n end
        local g = UnitGUID("target")
        if AA.Unwrap then g = AA.Unwrap(g) end
        if type(g) == "string" then
            -- Creature-0-<server>-<instance>-<zone>-<npcId>-<spawn>
            id = tonumber(g:match("^Creature%-%d+%-%d+%-%d+%-%d+%-(%d+)%-"))
                or tonumber(g:match("^Vehicle%-%d+%-%d+%-%d+%-%d+%-(%d+)%-"))
        end
    end)
    if not name then return nil, "could not read your target" end
    return { id = id, name = name }
end

-- ================================================================ the panel

-- Town and Stats were tabs here until 2026-10-21 (owner: removed). Town trips
-- still go to the route's NPCs and AA.GrindStats still records; only the
-- pages went. Later the same day "Stops & Ladder" became Progression (its
-- stops went to Settings > Safety) and Exploration was added.
local TABS = { "Route", "Targets", "Progression", "Safety", "Exploration" }
local TAB_H, TAB_PAD = 22, 18
local LIST_ROWS = 6
local LADDER_ROW_H = 26

local Panel = { frame = nil, TABS = TABS }
Grind.Panel = Panel

local function say(lbl, text, color)
    if not lbl then return end
    lbl:SetText(text or "")
    local r, g, b = 0.75, 0.75, 0.75
    if color == "red" then r, g, b = 1, 0.35, 0.35
    elseif color == "green" then r, g, b = 0.35, 1, 0.45 end
    lbl:SetTextColor(r, g, b)
end

local function checkbox(f, y, key, label, def, tip)
    local cb = AA.UI.Checkbox(f, { label = label, value = bool(cfgGet(key), def), tooltip = tip,
        onChange = function(on) cfgSet(key, on and true or false) end })
    cb:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    return cb, y - 26
end

local function slider(f, y, key, label, min, max, step, def, tip)
    local sl = AA.UI.Slider(f, { label = label, min = min, max = max, step = step, width = 300,
        value = clampNum(cfgGet(key), def, min, max), tooltip = tip,
        onChange = function(v) cfgSet(key, v) end })
    sl:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    return sl, y - 44
end

local function numInput(f, x, y, key, label, def, min, max, tip)
    AA.UI.Label(f, { label = label, size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", x, y)
    local box = AA.UI.Input(f, { numeric = true, width = 60, maxLength = 5, min = min, max = max,
        value = clampNum(cfgGet(key), def, min, max), tooltip = tip,
        onChange = function(v) cfgSet(key, v) end })
    box:SetPoint("TOPLEFT", f, "TOPLEFT", x, y - 16)
    return box
end

-- ============================================================ ROUTE page

function Panel:_buildRoute(f)
    local UI = AA.UI
    local y = -8
    UI.Label(f, { label = "Grind route", size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    self.routeDD = UI.Dropdown(f, {
        width = 260, options = routeOptions(), value = cfgGet("grinding.route", "none"),
        onChange = function(key) cfgSet("grinding.route", key); Panel:PaintSlots() end,
    })
    self.routeDD:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 16)
    UI.Button(f, { label = "Refresh", width = 70, height = 20, onClick = function()
        Panel.routeDD:SetOptions(routeOptions())
        Panel.routeDD:SetValue(cfgGet("grinding.route", "none"))
        Panel:PaintSlots()
    end }):SetPoint("TOPLEFT", f, "TOPLEFT", 280, y - 16)
    y = y - 46
    local help = UI.Label(f, { size = 10, color = "text_secondary", label =
        "Recorded with the Route Recorder plugin (purpose Grinding or General). The route's "
        .. "service NPCs are set in Route Recorder > Services." })
    help:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    help:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 34
    local _drawCb
    _drawCb, y = checkbox(f, y, Grind.KEY_DRAW, "Draw grind zones", true,
        "Rings on the ground round each zone of the selected route, with its number and radius. "
        .. "Shown while this panel is open or a grind runs; the zone being grinded is green.")

    UI.Divider(f):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 12
    UI.Label(f, { label = "Service NPCs on this route", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 20
    self.slotLines = {}
    for i = 1, 6 do
        local l = UI.Label(f, { size = 10, label = "" })
        l:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
        l:SetPoint("RIGHT", f, "RIGHT", -12, 0)
        self.slotLines[i] = l
        y = y - 18
    end
    self:PaintSlots()
    return math.abs(y) + 24
end

-- The route's meta, loaded by key (never a listing).
local function routeMeta()
    local key = cfgGet("grinding.route", "none")
    if not (AA.Routes and type(key) == "string" and key ~= "none") then return nil end
    local ok, r = pcall(function() return AA.Routes:Load(key) end)
    if ok and type(r) == "table" then return r.meta, r.points end
    return nil
end

function Panel:PaintSlots()
    if not self.slotLines then return end
    local meta = routeMeta()
    local slots = (meta and meta.slots) or {}
    local rows = {
        { "Vendor", slots.vendor, function() return nearestKnown("vendor") end },
        { "Repair", slots.repair, function() return nearestKnown("repair") end },
        { "Mailbox", slots.mailbox, function() return "no mail on town trips" end },
        { "Bank", slots.bank, function() return "no bank deposits on town trips" end },
        { "Ammo Vendor", slots.ammo, function() return nearestKnown("ammo_vendor") end },
        { "Innkeeper", slots.innkeeper, function() return "food from the Vendor slot if it sells any" end },
    }
    for i, r in ipairs(rows) do
        local fb = nil
        if not r[2] then fb = r[3]() end
        self.slotLines[i]:SetText(meta and Grind.SlotLine(r[1], r[2], fb) or (r[1] .. ": pick a route"))
        -- A set slot reads bright, an unset one dim. text_primary, NOT "text":
        -- the palette has no "text" key, and asking for it took this whole
        -- tab's Create down once (2026-09-27, tools/test_theme_colour_guard.lua).
        -- The and/or picks a NAME, so c()'s four returns are never truncated.
        pcall(function()
            self.slotLines[i]:SetTextColor(AA.Theme.c(r[2] and "text_primary" or "text_secondary"))
        end)
    end
end

-- ============================================================ TARGETS page

function Panel:_buildTargets(f)
    local UI = AA.UI
    local d = defaults()
    local y = -8
    local _
    UI.Label(f, { label = "What to pull", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 22
    if AA.GrindOverrides and AA.GrindOverrides.IsForever() then
        local modeDD = UI.Dropdown(f, { width = 300,
            options = { { key = "filters", label = "Mobs that pass the filters (and the allow list)" },
                        { key = "all", label = "All mobs (any attackable hostile)" } },
            value = (cfgGet("grinding.targets_mode") == "all") and "all" or "filters",
            tooltip = "All mobs: pull any attackable hostile mob, not only the allow list and the ticked "
                .. "creature types. The block list, the level window, grey / neutral, skip elites and "
                .. "Critter still apply, and anything that attacks you is always fought.",
            onChange = function(v) cfgSet("grinding.targets_mode", v == "all" and "all" or "filters") end })
        modeDD:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
        y = y - 30
    end
    _, y = checkbox(f, y, "grinding.neutral", "Pull neutral (yellow) mobs", d.neutral)
    _, y = checkbox(f, y, "grinding.grey", "Pull grey mobs (no experience)", d.grey)
    local c = Grind.Cfg()
    -- One track from -10 to +10 around your level: the low thumb is how far
    -- BELOW, the high thumb how far ABOVE. A thumb dragged across 0 counts as 0.
    local rs = UI.RangeSlider(f, {
        label = "Level window around yours", min = -10, max = 10, step = 1, width = 300,
        low = -c.below, high = c.above,
        format = function(lo, hi) return ("-%d / +%d"):format(math.max(0, -lo), math.max(0, hi)) end,
        onChange = function(lo, hi)
            cfgSet("grinding.lvl_below", math.max(0, -lo))
            cfgSet("grinding.lvl_above", math.max(0, hi))
        end,
        tooltip = "The level window around your own level. A mob outside it is not pulled.",
    })
    rs:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    y = y - math.max(44, (rs.GetHeight and rs:GetHeight() or 32) + 12)
    _, y = checkbox(f, y, "grinding.skip_elites", "Skip elites (rares are kept)", d.skipElites)
    _, y = checkbox(f, y, "grinding.prio_rares", "Go for a rare first when one is in reach", d.prioRares)

    local typeOpts = {}
    for _, t in ipairs((AA.GrindLogic and AA.GrindLogic.CREATURE_TYPES) or {}) do
        typeOpts[#typeOpts + 1] = { key = t, label = t }
    end
    local vals = {}
    for _, t in ipairs((AA.GrindLogic and AA.GrindLogic.CREATURE_TYPES) or {}) do vals[t] = c.types[t] == true end
    UI.Label(f, { label = "Creature types", size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    local types = UI.CheckDropdown(f, { width = 220, options = typeOpts, values = vals, label = "Types",
        onChange = function(_, _, values)
            local out = {}
            for k, v in pairs(values or {}) do out[k] = v and true or false end
            cfgSet("grinding.types", out)
        end })
    if types then types:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y - 16) end
    y = y - 46
    _, y = slider(f, y, "grinding.leash", "Pull leash from the current waypoint (yd)", 20, 150, 5, d.leash or 60,
        "A mob further than this from the waypoint the bot is working is left alone.")
    _, y = slider(f, y, "grinding.ranged_bonus", "Extra pull leash for ranged classes (yd)", 0, 60, 5, d.rangedBonus or 15,
        "Hunters, mages, warlocks and priests open from range, so they select targets this much further "
        .. "from the waypoint than the leash above. 0 = the same leash as a melee class.")

    self.tappedLine = UI.Label(f, { size = 10, color = "text_secondary", label = "" })
    self.tappedLine:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    self.tappedLine:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 26

    UI.Divider(f):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 12
    y = self:_buildList(f, y, "grinding.allow", "Allow list",
        "Empty: anything that passes the filters above. Not empty: ONLY these mobs are pulled. "
        .. "Anything that attacks you is always fought.")
    y = self:_buildList(f, y, "grinding.block", "Block list", "Never pulled.")
    return math.abs(y) + 24
end

function Panel:_buildList(f, y, key, title, hint)
    local UI = AA.UI
    UI.Label(f, { label = title, size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    local h = UI.Label(f, { size = 10, color = "text_dim", label = hint })
    h:SetPoint("TOPLEFT", f, "TOPLEFT", 100, y)
    h:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 28
    local ui = { key = key, rows = {} }
    ui.input = UI.Input(f, { width = 180, maxLength = 60, tooltip = "A mob name, or its creature id." })
    ui.input:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    local function add(entry)
        local okA, why = Grind.ListAdd(key, entry)
        say(ui.msg, why, okA and "green" or "red")
        Panel:PaintList(ui)
    end
    UI.Button(f, { label = "Add", width = 50, height = 20, onClick = function()
        local txt = tostring(ui.input:GetText() or "")
        local n = tonumber(txt)
        add(n and { id = n } or { name = txt })
        ui.input:SetText("")
    end }):SetPoint("TOPLEFT", f, "TOPLEFT", 204, y - 1)
    UI.Button(f, { label = "Add my target", width = 100, height = 20, onClick = function()
        local e, why = Grind.TargetEntry()
        if not e then return say(ui.msg, why, "red") end
        add(e)
    end }):SetPoint("TOPLEFT", f, "TOPLEFT", 258, y - 1)
    ui.msg = UI.Label(f, { size = 10, label = "" })
    ui.msg:SetPoint("TOPLEFT", f, "TOPLEFT", 366, y - 4)
    ui.msg:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 28
    for i = 1, LIST_ROWS do
        local row = CreateFrame("Frame", nil, f)
        row:SetSize(360, 20)
        row:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
        row.text = UI.Label(row, { size = 10, label = "" })
        row.text:SetPoint("LEFT", row, "LEFT", 0, 0)
        row.del = UI.Button(row, { label = "X", width = 22, height = 18, fontSize = 10, color = "red",
            onClick = function()
                if row._i then Grind.ListRemove(key, row._i) end
                Panel:PaintList(ui)
            end })
        row.del:SetPoint("RIGHT", row, "RIGHT", 0, 0)
        row:Hide()
        ui.rows[i] = row
        y = y - 20
    end
    ui.more = UI.Label(f, { size = 10, color = "text_dim", label = "" })
    ui.more:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    y = y - 18
    self._lists = self._lists or {}
    self._lists[key] = ui
    self:PaintList(ui)
    return y - 8
end

function Panel:PaintList(ui)
    local list = copyList(cfgGet(ui.key))
    for i, row in ipairs(ui.rows) do
        local e = list[i]
        if e then
            row._i = i
            row.text:SetText(e.name and (e.id and ("%s (%d)"):format(e.name, e.id) or e.name)
                or ("creature id %d"):format(e.id))
            row:Show()
        else
            row._i = nil
            row:Hide()
        end
    end
    ui.more:SetText(#list > #ui.rows and ("+%d more"):format(#list - #ui.rows) or "")
end

-- ============================================================ SAFETY page

-- Per-profile OVERRIDES of two global combat settings, applied only while the
-- grinder runs (aa/systems/grind_overrides.lua is the one resolver; nothing is
-- ever written to the global keys). WoW: Forever only. Stored with the
-- grinding profile: grinding.safety.max_pull and grinding.safety.avoid.
function Panel:_buildSafety(f)
    local UI = AA.UI
    local GO = AA.GrindOverrides
    local y = -8
    if not (GO and GO.IsForever()) then
        UI.Label(f, { size = 10, color = "text_secondary",
            label = "These overrides are WoW: Forever only." }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
        return 40
    end
    UI.Label(f, { label = "Overrides while Grinding runs", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 18
    local h = UI.Label(f, { size = 10, color = "text_dim", label =
        "These replace the global combat settings ONLY while the grinder is running; the global values are "
        .. "never changed, and stopping the grinder puts them straight back. Saved with this profile." })
    h:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    h:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 40

    UI.Label(f, { label = "Max pull before flee", size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    local opts = { { key = 0, label = "Use global (Settings > Combat > Max mobs to pull)" } }
    for n = 1, GO.MAX_PULL_CAP do opts[#opts + 1] = { key = n, label = tostring(n) } end
    local cur = GO.MaxPullSetting() or 0
    local dd = UI.Dropdown(f, { width = 320, options = opts, value = cur,
        tooltip = "The SAME setting as Settings > Combat > Max mobs to pull, set for grinding only. It is "
            .. "how many mobs one pull may bring, and the flee rules count from it (they run when "
            .. "more than this plus two are on you, or adds arrive beyond it). Use global leaves it "
            .. "alone.",
        onChange = function(v) cfgSet(GO.KEY_MAX_PULL, tonumber(v) or 0) end })
    dd:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y - 16)
    y = y - 52

    UI.Label(f, { label = "Avoidance", size = 10 }):SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    local av = UI.Dropdown(f, { width = 320,
        options = { { key = "global", label = "Use global (Settings > Combat > Avoidance)" },
                    { key = "fight_all", label = "Fight everything on the route / in the radius" } },
        value = GO.AvoidSetting(),
        tooltip = "Fight everything: the grinder stops walking round aggro rings, stops refusing a pack "
            .. "bigger than the pull limit and stops giving up on a camp as too dangerous. With the "
            .. "Targets tab on All mobs it kills everything on its route (or inside the radius of a "
            .. "route's grind centre) unless the allow list names specific mobs.\n\n"
            .. "These stay on, whatever this says: the level window, grey / neutral / Critter rules and "
            .. "creature types, never pulling elites, the Resurrection Sickness hold, fleeing below "
            .. "the health floor and when overpulled, resting before a pull, and every cannot-reach "
            .. "rule. A retreat still goes round every ring.",
        onChange = function(v) cfgSet(GO.KEY_AVOID, v == "fight_all" and "fight_all" or "global") end })
    av:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y - 16)
    y = y - 52
    local note = UI.Label(f, { size = 10, color = "text_dim", label =
        "Targets > All mobs decides WHAT is pulled; this decides how careful to be about packs and "
        .. "rings while pulling it." })
    note:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    note:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 30
    return math.abs(y) + 24
end

-- ============================================================ PROGRESSION page

function Panel:_buildProgression(f)
    local UI = AA.UI
    local y = -8
    -- "Another player nearby" is a general setting now: Settings > Safety.
    UI.Label(f, { size = 10, color = "text_secondary", label =
        "Another player nearby: set in Settings > Safety (it applies to every script that has it)." })
        :SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 30

    UI.Divider(f):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    y = y - 12
    UI.Label(f, { label = "Level ladder", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    self.ladderCurrent = UI.Label(f, { size = 10, label = "" })
    self.ladderCurrent:SetPoint("TOPLEFT", f, "TOPLEFT", 110, y)
    y = y - 18
    local lh = UI.Label(f, { size = 10, color = "text_dim", label =
        "Grind each route until its level, then move to the next. A blank or 0 until-level keeps "
        .. "going; reaching the last route's level stops the bot. Stop at level, a time limit and a "
        .. "death limit are in Settings > Safety." })
    lh:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    lh:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 34
    self._routeOpts = Grind.LadderRouteOptions()
    self._ladderPage, self._ladderTop = f, y
    self.ladderRows = {}
    self.ladderAdd = UI.Button(f, { label = "Add step", width = 80, height = 20, onClick = function()
        Grind.LadderAdd()
        Panel:PaintLadder()
    end })
    return self:PaintLadder()
end

-- Row i of the ladder, built the first time a step i exists (no step limit).
function Panel:_ladderRow(i)
    local row = self.ladderRows[i]
    if row then return row end
    local UI, f = AA.UI, self._ladderPage
    row = CreateFrame("Frame", nil, f)
    row:SetSize(560, 24)
    row:SetPoint("TOPLEFT", f, "TOPLEFT", 12, self._ladderTop - (i - 1) * LADDER_ROW_H)
    -- The current step's row is lit (the runtime's GrindMode:LadderStatus).
    row.hl = row:CreateTexture(nil, "BACKGROUND")
    row.hl:SetAllPoints(row)
    pcall(function()
        local r, g, b = AA.Theme.c("gold")
        row.hl:SetColorTexture(r, g, b, 0.15)
    end)
    row.hl:Hide()
    row.num = UI.Label(row, { size = 10, label = ("%d."):format(i) })
    row.num:SetPoint("LEFT", row, "LEFT", 4, 0)
    row.target = UI.Dropdown(row, { width = 284, options = {},
        onChange = function(v) Grind.LadderEdit(i, "target", v) end })
    row.target:SetPoint("LEFT", row, "LEFT", 28, 0)
    UI.Label(row, { size = 10, label = "until level" }):SetPoint("LEFT", row, "LEFT", 318, 0)
    row.untilLv = UI.Input(row, { numeric = true, width = 40, maxLength = 2, min = 0,
        max = (AA.GrindLogic and AA.GrindLogic.MAX_LEVEL) or 60,
        tooltip = "The level this step runs until. 0 = keep going.",
        onChange = function(v) Grind.LadderEdit(i, "untilLevel", v) end })
    row.untilLv:SetPoint("LEFT", row, "LEFT", 378, 0)
    row.up = UI.Button(row, { label = "Up", width = 34, height = 18, fontSize = 10,
        onClick = function() if Grind.LadderMove(i, -1) then Panel:PaintLadder() end end })
    row.up:SetPoint("LEFT", row, "LEFT", 424, 0)
    row.down = UI.Button(row, { label = "Dn", width = 34, height = 18, fontSize = 10,
        onClick = function() if Grind.LadderMove(i, 1) then Panel:PaintLadder() end end })
    row.down:SetPoint("LEFT", row, "LEFT", 460, 0)
    row.del = UI.Button(row, { label = "X", width = 22, height = 18, fontSize = 10, color = "red",
        onClick = function() if Grind.LadderRemove(i) then Panel:PaintLadder() end end })
    row.del:SetPoint("LEFT", row, "LEFT", 496, 0)
    self.ladderRows[i] = row
    return row
end

-- Repaint the steps, the Add button under the last one, and the page height.
-- -> the page's content height.
function Panel:PaintLadder()
    if not self.ladderRows then return 0 end
    local steps = Grind.LadderSteps()
    for i = 1, math.max(#steps, #self.ladderRows) do
        local s = steps[i]
        if s then
            local row = self:_ladderRow(i)
            row.untilLv:SetText(s.untilLevel > 0 and tostring(s.untilLevel) or "0")
            local opts, have = {}, false
            for _, o in ipairs(self._routeOpts or {}) do
                opts[#opts + 1] = o
                if o.key == s.target then have = true end
            end
            -- A saved step on a route that is not (or no longer) a grinding
            -- route is kept and shown as such, never blanked.
            if s.target ~= "" and not have then
                opts[#opts + 1] = { key = s.target, label = s.target .. " (not a grinding route)" }
            end
            row.target:SetOptions(opts)
            row.target:SetValue(s.target ~= "" and s.target or nil)
            if i == 1 then row.up:Disable() else row.up:Enable() end
            if i == #steps then row.down:Disable() else row.down:Enable() end
            row:Show()
        elseif self.ladderRows[i] then
            self.ladderRows[i]:Hide()
        end
    end
    local y = self._ladderTop - #steps * LADDER_ROW_H
    if self.ladderAdd then
        self.ladderAdd:ClearAllPoints()
        self.ladderAdd:SetPoint("TOPLEFT", self._ladderPage, "TOPLEFT", 18, y - 4)
    end
    self:PaintLadderCurrent()
    local h = math.abs(y) + 58
    if self._setLadderHeight then pcall(self._setLadderHeight, h) end
    return h
end

-- "Current: step N" and the lit row. READS the runtime only.
function Panel:PaintLadderCurrent()
    if not (self.ladderCurrent and self.ladderRows) then return end
    local cur
    pcall(function() cur = AA.GrindMode and AA.GrindMode:LadderStatus() end)
    cur = tonumber(cur)
    local n = #Grind.LadderSteps()
    if n == 0 then
        self.ladderCurrent:SetText("no steps -- grinds the Route tab's route")
    elseif cur then
        self.ladderCurrent:SetText(("current: step %d of %d"):format(cur, n))
    else
        self.ladderCurrent:SetText(("%d step%s -- not running"):format(n, n == 1 and "" or "s"))
    end
    for i, row in ipairs(self.ladderRows) do
        if i == cur then row.hl:Show() else row.hl:Hide() end
    end
end

-- ============================================================ EXPLORATION page

-- THE QUESTING SCRIPT'S EXPLORATION PAGE, not a copy (owner, 2026-10-21: "the
-- exact same settings as questing exploration"). AA.Exploration.BuildPage
-- (aa/systems/exploration.lua) builds it for both panels on the same
-- quest.engine.explore_* keys, so changing either changes both. The errands
-- run while grinding: the quest engine's errand gate sits above the grind's
-- route rung (tools/test_quest_engine.lua pins it).
function Panel:_buildExploration(f)
    local EX = AA.Exploration
    if not (EX and EX.BuildPage) then
        AA.UI.Label(f, { size = 10, color = "text_secondary",
            label = "The Exploration settings are not loaded." }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, -8)
        return 40
    end
    return AA.Exploration.BuildPage(f, { activity = "grinding" })
end

-- ============================================================ tabs + paint

Panel.builders = { "_buildRoute", "_buildTargets", "_buildProgression", "_buildSafety", "_buildExploration" }

function Panel:SelectTab(i)
    if not self._tabs then return end
    self._activeTab = i
    for n = 1, #self._tabs do
        local t = self._tabs[n]
        if n == i then
            t.indicator:Show()
            t.label:SetTextColor(AA.Theme.c("text_primary"))
        else
            t.indicator:Hide()
            t.label:SetTextColor(AA.Theme.c("text_secondary"))
        end
        local page = self._pages[n]
        if page then if n == i then page:Show() else page:Hide() end end
    end
    self:Refresh()
end

function Panel:Create(parent)
    local UI = AA.UI
    local Theme = AA.Theme
    local root = CreateFrame("Frame", nil, parent)
    root:SetAllPoints(parent)
    UI.Heading(root, { label = "Grinding" }):SetPoint("TOPLEFT", root, "TOPLEFT", 12, -8)
    self.state = UI.Label(root, { size = 11, label = "" })
    self.state:SetPoint("TOPLEFT", root, "TOPLEFT", 12, -30)
    self.state:SetPoint("RIGHT", root, "RIGHT", -12, 0)
    self.state:SetJustifyH("LEFT")

    local bar = CreateFrame("Frame", nil, root)
    bar:SetHeight(TAB_H)
    bar:SetPoint("TOPLEFT", root, "TOPLEFT", 6, -50)
    bar:SetPoint("TOPRIGHT", root, "TOPRIGHT", -6, -50)
    local body = CreateFrame("Frame", nil, root)
    body:SetPoint("TOPLEFT", bar, "BOTTOMLEFT", 0, -4)
    body:SetPoint("BOTTOMRIGHT", root, "BOTTOMRIGHT", -6, 6)

    self._tabs, self._pages = {}, {}
    local x = 6
    for i = 1, #TABS do
        local scroll, content, setHeight = UI.ScrollFrame(body)
        -- The ladder page grows with its steps: PaintLadder re-sizes it.
        if self.builders[i] == "_buildProgression" then self._setLadderHeight = setHeight end
        local okB, h = pcall(self[self.builders[i]], self, content)
        if not okB then
            AA.Log:Error(LOG, "The %s tab failed to build: %s", TABS[i], tostring(h))
            h = 40
        end
        setHeight(h)
        scroll:Hide()
        self._pages[i] = scroll

        local btn = CreateFrame("Button", nil, bar)
        btn:SetHeight(TAB_H)
        btn:SetPoint("TOPLEFT", bar, "TOPLEFT", x, 0)
        local label = btn:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(label, 11, "text_secondary")
        label:SetPoint("CENTER", btn, "CENTER", 0, 0)
        label:SetText(TABS[i])
        local w = math.max(60, (label:GetStringWidth() or 48) + TAB_PAD)
        btn:SetWidth(w)
        local indicator = btn:CreateTexture(nil, "ARTWORK")
        indicator:SetHeight(2)
        indicator:SetPoint("BOTTOMLEFT", btn, "BOTTOMLEFT", 2, 0)
        indicator:SetPoint("BOTTOMRIGHT", btn, "BOTTOMRIGHT", -2, 0)
        indicator:SetColorTexture(Theme.c("gold"))
        indicator:Hide()
        btn:SetScript("OnClick", function() Panel:SelectTab(i) end)
        self._tabs[i] = { btn = btn, label = label, indicator = indicator }
        x = x + w + 4
    end
    self.frame = root
    self:SelectTab(self._activeTab or 1)
    return root
end

-- Paint the live half. READS only -- the panel never drives the engine.
function Panel:Refresh()
    if not self.state then return end
    local GM = AA.GrindMode
    local txt = "stopped"
    if GM and GM.StateLabel then
        local okS, s = pcall(GM.StateLabel, GM)
        if okS and type(s) == "string" then txt = s end
    end
    self.state:SetText(txt)
    if self.tappedLine then
        local on = cfgGet("combat.never_target_tapped", true)
        self.tappedLine:SetText(("Skip mobs tagged by other players: %s  (Settings > Combat)")
            :format(on == false and "OFF" or "ON"))
    end
    if self._activeTab == 3 then self:PaintLadderCurrent() end
end

-- ---------------------------------------------------------------- the draw
--
-- Owner, 2026-11-27: "would be nice to see circles on the locations for these
-- ... a draw setting in grinding itself so we can toggle on / off", then "only
-- show the current zone we are going in, not all of them". ONE ring, with
-- "Zone N - R yd" above its centre: while a grind runs it is GrindMode's
-- current zone (_st.zone, green); otherwise, while this panel is open, the
-- selected route's zone nearest the character (yellow). The route is loaded by
-- key and cached per key (a Load is a file read: never one per frame). A Looped
-- Route with no zones draws its path instead. Area grinds ("area:" keys) are
-- Grind Current Area's and it draws its own ring.
--
-- ON THE TERRAIN ("i need it on the terrain"), WITHOUT THE LAG ("the drawings
-- are causing HUGE lag"). The rim is RIM_CHORD-yd segments (at most
-- RIM_MAX_SEG), each vertex at the ground under it. The heights come from the
-- nav server in ONE request per zone (Nav:SnapGround, as Grind Current Area's
-- ring does), so nothing probes the world per frame; terrain does not move, so
-- the answer is kept. An answer the server moved more than RIM_SHIFT_YD off
-- the rim point (no mesh there: water, a cliff) has no height, and that vertex
-- takes its neighbour's. Until the answer is in, or when there is none, the
-- ring is the flat texture at the zone's height.
Grind.KEY_DRAW = "grinding.draw"
local DRAW_HOOK = "grinding-zones"
Grind.RIM_CHORD, Grind.RIM_MIN_SEG, Grind.RIM_MAX_SEG = 4, 24, 96
Grind.RIM_LIFT, Grind.RIM_SHIFT_YD, Grind.RIM_RETRY_S, Grind.RIM_WAIT_S = 0.3, 5, 15, 30
Grind.RIM_CAP, Grind.RIM_SPIKE_YD = 64, 5
local COL_ZONE = { 1.0, 0.82, 0.0, 0.85 }
local COL_LIVE = { 0.3, 1.0, 0.4, 0.95 }
local COL_PATH = { 0.3, 0.75, 1.0, 0.8 }
local COL_TXT  = { 1.0, 1.0, 1.0, 1.0 }
local DP, DA, DB = { x = 0, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
local drawCache = { key = nil, zones = nil, points = nil, labels = {} }
local liveCache = { src = nil, zones = nil }
local circles = {}            -- segment count -> { cos = {}, sin = {} }
local rims, rimCount = {}, 0  -- "x,y,r" -> { n, z = {}, state, at }

-- PURE. Segments for a ring of radius r: about RIM_CHORD yd each, clamped.
function Grind.RimSegments(r)
    local n = math.ceil(2 * math.pi * (tonumber(r) or 0) / Grind.RIM_CHORD)
    if n < Grind.RIM_MIN_SEG then n = Grind.RIM_MIN_SEG end
    if n > Grind.RIM_MAX_SEG then n = Grind.RIM_MAX_SEG end
    return n
end

local function circle(n)
    local c = circles[n]
    if c then return c end
    c = { cos = {}, sin = {} }
    for k = 1, n do
        local t = 2 * math.pi * (k - 1) / n
        c.cos[k], c.sin[k] = math.cos(t), math.sin(t)
    end
    circles[n] = c
    return c
end

-- PURE. The zones to draw for a route: meta.grindzones, else meta.grind as one,
-- else nil. Each is { x, y, z, radius }; a zone missing a number is dropped.
function Grind.DrawZones(meta)
    if type(meta) ~= "table" then return nil end
    local src = meta.grindzones
    if type(src) ~= "table" or #src == 0 then src = meta.grind and { meta.grind } or nil end
    if not src then return nil end
    local out = {}
    for i = 1, #src do
        local z = src[i]
        local x, y, r = type(z) == "table" and tonumber(z.x), type(z) == "table" and tonumber(z.y),
            type(z) == "table" and tonumber(z.radius)
        if x and y and r and r > 0 then
            out[#out + 1] = { x = x, y = y, z = tonumber(z.z) or 0, radius = r }
        end
    end
    return #out > 0 and out or nil
end

-- PURE. The index of the zone whose centre is nearest (px, py); nil for none.
function Grind.NearestZone(zones, px, py)
    if type(zones) ~= "table" or not (px and py) then return nil end
    local best, bd
    for i = 1, #zones do
        local z = zones[i]
        local d = (z.x - px) ^ 2 + (z.y - py) ^ 2
        if not bd or d < bd then best, bd = i, d end
    end
    return best
end

-- PURE. The server's answers onto the rim: results[k] = {x, y, z} | {err}.
-- Returns the n heights (nil where the server had none or moved the point more
-- than RIM_SHIFT_YD).
function Grind.RimHeights(zone, n, results)
    local c, out = circle(n), {}
    local s2 = Grind.RIM_SHIFT_YD * Grind.RIM_SHIFT_YD
    for k = 1, n do
        local res = type(results) == "table" and results[k] or nil
        if type(res) == "table" then
            local rx, ry, rz = tonumber(res.x), tonumber(res.y), tonumber(res.z)
            local px, py = zone.x + zone.radius * c.cos[k], zone.y + zone.radius * c.sin[k]
            if rx and ry and rz and (rx - px) ^ 2 + (ry - py) ^ 2 <= s2 then out[k] = rz end
        end
    end
    -- A spike: a vertex far above or below BOTH neighbours (a rock, a roof, a
    -- ledge the mesh found) is not the ground the ring runs along. Measured
    -- live 2026-11-27: one rim point 16 yd over the two either side of it.
    local spikes = {}
    for k = 1, n do
        local a, b, v = out[k > 1 and k - 1 or n], out[k < n and k + 1 or 1], out[k]
        if v and a and b and math.abs(v - (a + b) / 2) > Grind.RIM_SPIKE_YD
            and math.abs(a - b) < Grind.RIM_SPIKE_YD then
            spikes[#spikes + 1] = k
        end
    end
    for i = 1, #spikes do out[spikes[i]] = nil end
    return out
end

-- One zone's rim: { n, z = heights, state = "pending" | "done" | "failed", at }.
-- Asks `snap(points, cb)` once; a failure is asked again after RIM_RETRY_S, an
-- unanswered ask after RIM_WAIT_S. Exposed for the tests.
function Grind._rim(zone, snap, t)
    local n = Grind.RimSegments(zone.radius)
    local key = math.floor(zone.x + 0.5) .. "," .. math.floor(zone.y + 0.5) .. "," .. math.floor(zone.radius + 0.5)
    local e = rims[key]
    t = t or 0
    if e then
        if e.state == "done" then return e end
        local wait = e.state == "failed" and Grind.RIM_RETRY_S or Grind.RIM_WAIT_S
        if t - e.at < wait then return e end
    else
        if rimCount >= Grind.RIM_CAP then rims, rimCount = {}, 0 end
        e = { n = n, z = {} }
        rims[key], rimCount = e, rimCount + 1
    end
    e.state, e.at = "pending", t
    if type(snap) ~= "function" then e.state = "failed"; return e end
    local c, pts = circle(n), {}
    for k = 1, n do pts[k] = { x = zone.x + zone.radius * c.cos[k], y = zone.y + zone.radius * c.sin[k] } end
    local asked = e
    local ok = pcall(snap, pts, function(res)
        if rims[key] ~= asked then return end
        if type(res) ~= "table" then asked.state = "failed"; return end
        asked.z, asked.state = Grind.RimHeights(zone, n, res), "done"
    end)
    if not ok and e.state == "pending" then e.state = "failed" end
    return e
end

function Grind._rimReset() rims, rimCount = {}, 0 end

local function nowS()
    local ok, t = pcall(GetTime)
    return (ok and tonumber(t)) or 0
end

-- The nav server's ground snap for this map, or nil (no Nav, no map).
local snapMap, snapFn = nil, nil
local function groundSnap()
    local Nav = AA.Nav
    if not (Nav and Nav.SnapGround and Nav.ResolveMapId) then return nil end
    local okM, m = pcall(Nav.ResolveMapId, Nav)
    m = okM and tonumber(m) or nil
    if not m then return nil end
    if snapMap ~= m then
        snapMap = m
        snapFn = function(pts, cb) return Nav:SnapGround(m, pts, cb) end
    end
    return snapFn
end

local function selectedDrawData()
    local key = cfgGet("grinding.route", "none")
    if type(key) ~= "string" or key == "none" or key:find("^area:") then return nil end
    if drawCache.key ~= key then
        drawCache.key, drawCache.zones, drawCache.points, drawCache.labels = key, nil, nil, {}
        local ok, r = pcall(function() return AA.Routes and AA.Routes:Load(key) end)
        if ok and type(r) == "table" then
            drawCache.zones = Grind.DrawZones(r.meta)
            if not drawCache.zones then drawCache.points = r.points end
        end
    end
    return drawCache.zones, drawCache.points
end

local function zoneLabel(i, r)
    local labels = drawCache.labels
    local k = i * 10000 + math.floor(r + 0.5)
    local s = labels[k]
    if not s then s = ("Zone %d - %d yd"):format(i, math.floor(r + 0.5)); labels[k] = s end
    return s
end

-- The zone's ring: on the ground once the heights are in, the flat texture
-- (then flat segments) until then. Returns the height to hang the label from.
local function drawRing(D, zone, col, t)
    local e = Grind._rim(zone, groundSnap(), t)
    local r = zone.radius
    if e.state == "done" and D.line then
        local n, c, z = e.n, circle(e.n), e.z
        local lift = Grind.RIM_LIFT
        -- A vertex with no height takes the one before it; vertex 1 the last.
        local zLast = z[1]
        if not zLast then
            for k = n, 1, -1 do if z[k] then zLast = z[k]; break end end
        end
        zLast = zLast or zone.z
        local sum, cnt = 0, 0
        DA.x, DA.y, DA.z = zone.x + r * c.cos[1], zone.y + r * c.sin[1], zLast + lift
        for k = 2, n + 1 do
            local kk = k <= n and k or 1
            local zk = z[kk] or zLast
            if z[kk] then sum, cnt = sum + z[kk], cnt + 1 end
            DB.x, DB.y, DB.z = zone.x + r * c.cos[kk], zone.y + r * c.sin[kk], zk + lift
            D.line(DA, DB, col, 2)
            DA.x, DA.y, DA.z = DB.x, DB.y, DB.z
            zLast = zk
        end
        return cnt > 0 and sum / cnt or zone.z
    end
    DP.x, DP.y, DP.z = zone.x, zone.y, zone.z
    local drew, why
    if D.ring then drew, why = D.ring(DP, r, col, true) end
    if drew == true or why == "hidden" or not D.line then return zone.z end
    local n = Grind.RIM_MIN_SEG
    local c = circle(n)
    DA.z, DB.z = zone.z, zone.z
    for k = 1, n do
        local k2 = k < n and k + 1 or 1
        DA.x, DA.y = zone.x + r * c.cos[k], zone.y + r * c.sin[k]
        DB.x, DB.y = zone.x + r * c.cos[k2], zone.y + r * c.sin[k2]
        D.line(DA, DB, col, 2)
    end
    return zone.z
end

function Grind.Draw()
    if cfgGet(Grind.KEY_DRAW, true) == false then return end
    local D = AA.Navigation and AA.Navigation.Draw
    if not D then return end
    local GM = AA.GrindMode
    local st = GM and GM._st
    local zones, points, idx, col
    if st then
        if st.area then return end
        -- Built once per zone list, not per frame.
        if liveCache.src ~= st.zones then
            liveCache.src, liveCache.zones = st.zones, Grind.DrawZones({ grindzones = st.zones })
        end
        zones, idx, col = liveCache.zones, tonumber(st.zone), COL_LIVE
        if not zones then points = st.points end
        if zones and not zones[idx or 0] then idx = 1 end
    else
        local shown = false
        pcall(function() shown = Panel.frame and Panel.frame:IsVisible() end)
        if not shown then return end
        zones, points = selectedDrawData()
        col = COL_ZONE
        if zones then
            local okP, px, py = pcall(AA.Host.ObjectPosition, "player")
            if okP and type(px) == "number" and type(py) == "number" then
                idx = Grind.NearestZone(zones, px, py)
            end
            idx = idx or 1
        end
    end
    if zones then
        local z = zones[idx]
        if not z then return end
        local hz = drawRing(D, z, col, nowS())
        if D.text then
            DP.x, DP.y, DP.z = z.x, z.y, (hz or z.z) + 2
            D.text(DP, zoneLabel(idx, z.radius), COL_TXT)
        end
    elseif type(points) == "table" and D.line then
        local n = #points
        for i = 1, n - 1 do
            local a, b = points[i], points[i + 1]
            local ax, ay, az = tonumber(a.x or a[1]), tonumber(a.y or a[2]), tonumber(a.z or a[3])
            local bx, by, bz = tonumber(b.x or b[1]), tonumber(b.y or b[2]), tonumber(b.z or b[3])
            if ax and ay and bx and by then
                DA.x, DA.y, DA.z = ax, ay, (az or 0) + 0.3
                DB.x, DB.y, DB.z = bx, by, (bz or 0) + 0.3
                D.line(DA, DB, COL_PATH, 2)
            end
        end
    end
end

-- ---------------------------------------------------------------- lifecycle

script:OnLoad(function()
    if AA.MainWindow then
        pcall(function() AA.MainWindow:RegisterPanel("Grinding", Panel, true) end)
    end
    pcall(function()
        if AA.Navigation and AA.Navigation.AddDrawHook then AA.Navigation:AddDrawHook(DRAW_HOOK, Grind.Draw) end
    end)
    AA.Log:Info(LOG, "Loaded. Pick a route on the Grinding panel.")
end)

-- The loop is AA.GrindMode's (aa/systems/grind_mode.lua). Grind.Cfg is handed
-- as a FUNCTION so a change on this panel reaches a running grind.
--
-- A refusal stops the bot DEFERRED: OnStart runs inside AA.StartBot, which
-- sets AA.paused / _startTime after ScriptManager:Start returns -- an inline
-- StopBot would be overwritten by the start it is inside.
local function stopSoon(why)
    local okT = pcall(function() C_Timer.After(0, function() pcall(AA.StopBot, why) end) end)
    if not okT then pcall(AA.StopBot, why) end
end

script:OnStart(function()
    local GM = AA.GrindMode
    if not GM then
        AA.Log:Warn(LOG, "AA.GrindMode is not loaded, so grinding cannot start.")
        stopSoon("Grinding: the grinding runtime is not loaded")
        return
    end
    local noRot = GM.RotationMissing and GM.RotationMissing()
    if noRot then
        AA.Log:Warn(LOG, "Cannot start: %s.", noRot)
        pcall(function() if AA.Toast then AA.Toast("Grinding: " .. noRot .. ".", "warning", "script") end end)
        stopSoon("Grinding: " .. noRot)
        return
    end
    -- The level ladder picks the step first (GrindMode:StartLadder): its route
    -- is the one to begin on, or every step is done.
    local route, step, other = cfgGet("grinding.route", "none"), nil, nil
    if GM.StartLadder then
        local okL, r, s, o = pcall(GM.StartLadder, GM, route, Grind.Cfg())
        if okL then route, step, other = r, s, o end
    end
    if other == "ladder finished" then
        AA.Log:Info(LOG, "Every ladder step is done at this level, stopping.")
        stopSoon("Grinding: ladder finished")
        return
    end
    local okB, why = GM:Begin(route, Grind.Cfg, step)
    if not okB then
        AA.Log:Warn(LOG, "Cannot start: %s.", tostring(why))
        stopSoon("Grinding: " .. tostring(why))
    end
end)

script:OnStop(function()
    if AA.GrindMode then pcall(AA.GrindMode.End, AA.GrindMode, "the bot was stopped") end
    AA.Log:Info(LOG, "Stopped.")
end)

script:OnUnload(function()
    if AA.GrindMode then pcall(AA.GrindMode.End, AA.GrindMode, "the script was unloaded") end
    pcall(function()
        if AA.Navigation and AA.Navigation.RemoveDrawHook then AA.Navigation:RemoveDrawHook(DRAW_HOOK) end
    end)
    if AA.MainWindow then
        pcall(function() AA.MainWindow:UnregisterPanel("Grinding") end)
    end
    Panel.frame = nil
    Panel.state, Panel.slotLines, Panel.ladderRows, Panel.tappedLine = nil, nil, nil, nil
    Panel.ladderCurrent, Panel.ladderAdd, Panel._ladderPage, Panel._setLadderHeight = nil, nil, nil, nil
    Panel._lists = nil
end)

return Grind
