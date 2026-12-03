-- @name Grind Current Area
-- @version 1.0.0
-- @author AutoAzeroth
-- @description Grind every mob within a radius of where you stand -- no route needed
-- @icon Interface\Icons\Ability_Warrior_Rampage
-- @flavours classic_beta
-- @status WIP
--
-- aa/scripts/grind-current-area.lua -- Grind Current Area, a default Grinding
-- script (owner, 2026-11-09: "can we also have a new default script in grinding
-- called 'Grind Current Area' and then the user can set the Radius in that?").
--
-- WHAT IT DOES. Press Start and the bot grinds a circle round the spot the
-- character is standing on: everything the Grinding settings accept inside the
-- radius is pulled, and with nothing left it walks back to the centre and waits
-- for respawns. "Set centre here" pins the centre to where you stand now (and
-- moves a running grind there); "Use my start spot" goes back to taking the
-- centre from where you stand when you press Start. The radius is the slider
-- (10-200 yd, default 40), saved with the profile, and changes a running grind
-- in place.
--
-- NOT A SECOND GRINDER. This is the Radius Farm engine with one zone and no
-- route file: AA.GrindMode:BeginArea (aa/systems/grind_mode.lua) with the
-- one-centre rules of aa/systems/grind_centre.lua (IdleAct / NoteArrived).
-- Who in the area is killed is AA.GrindMode:Eligible (2026-11-09): the FLAT
-- radius, with no route question to the nav server (owner, 2026-11-10: just
-- path there). What to pull is AA.GrindLogic.ReadSettings -- the SAME
-- grinding.* keys as the Grinding script's Targets tab -- so both scripts pull
-- the same mobs. Town trips (the vendor gate, nearest NPC), resting, looting,
-- fleeing, death recovery and Settings > Safety's stops are the quest engine's,
-- as for any grind.
--
-- @flavours classic_beta, like Grinding: the grinder's unit reads and filters
-- are the classic ones (an ABSENT @flavours would show it on every flavour,
-- [V2SYS-27.4]). script_manager's SCRIPT_FLAVOURS lists it too.
local Host, AA = ...

local LOG = "Grind Current Area"
local KEY_RADIUS = "grinding.area.radius"
local STATS_KEY = "area:grind-current-area"
local HOOK = "grind_current_area"

local script = AA.API:RegisterScript({
    name        = "Grind Current Area",
    version     = "1.0.0",
    author      = "AutoAzeroth",
    slug        = "grind-current-area",
    description = "Grind every mob within a radius of where you stand",
})
if not script then
    AA.Log:Error(LOG, "RegisterScript returned nil, so the script is inert.")
    return
end

local GCA = { script = script }
AA.GrindCurrentArea = GCA
GCA.RADIUS_MIN, GCA.RADIUS_MAX, GCA.RADIUS_DEFAULT, GCA.RADIUS_STEP = 10, 200, 40, 5
GCA.BLOCK_ROWS = 6

-- ---------------------------------------------------------------- reads

local function cfgGet(key, def)
    local v
    pcall(function() v = AA.Config:Get(key, def) end)
    if v == nil then return def end
    return v
end

local function cfgSet(key, v)
    pcall(function() AA.Config:Set(key, v) end)
end

local function playerPos()
    local x, y, z
    pcall(function() x, y, z = AA.ObjectManager:GetPlayerPosition() end)
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not (x and y) then return nil end
    return x, y, z or 0
end

-- ---------------------------------------------------------------- pure

-- A radius -> a whole number of yards in 10..200; junk is the default.
function GCA.ClampRadius(v)
    v = tonumber(v)
    if not v or v ~= v or v == math.huge or v == -math.huge then return GCA.RADIUS_DEFAULT end
    return math.max(GCA.RADIUS_MIN, math.min(GCA.RADIUS_MAX, math.floor(v + 0.5)))
end

-- The centre to start on: the pinned one, else where the player stands.
-- -> { x, y, z } | nil, why. An unreadable position is a question: no start.
function GCA.PickCentre(pinned, px, py, pz)
    if type(pinned) == "table" and tonumber(pinned.x) and tonumber(pinned.y) then
        return { x = tonumber(pinned.x), y = tonumber(pinned.y), z = tonumber(pinned.z) or 0 }
    end
    px, py = tonumber(px), tonumber(py)
    if not (px and py) then return nil, "your position cannot be read right now" end
    return { x = px, y = py, z = tonumber(pz) or 0 }
end

-- "Centre: 123.4, -56.7 (pinned here)" / "Centre: where you stand when you press Start".
function GCA.CentreText(centre, pinned)
    if type(centre) ~= "table" then return "Centre: where you stand when you press Start" end
    return ("Centre: %.1f, %.1f, %.1f%s"):format(centre.x, centre.y, centre.z or 0,
        pinned and "  (set here)" or "  (where you started)")
end

-- ---------------------------------------------------------------- state

function GCA.Radius() return GCA.ClampRadius(cfgGet(KEY_RADIUS, GCA.RADIUS_DEFAULT)) end

-- The level range this area pulls (owner, 2026-11-20: "allow levels X-Y"). Absolute levels, 0 = open
-- end. Both open = the Grinding window around your own level, as before. A set range replaces that
-- window and the grey rule (GrindLogic.Accept), so a level 13 can farm level 5-8 mobs on purpose.
local KEY_MIN, KEY_MAX = "grinding.area.min_level", "grinding.area.max_level"
GCA.LEVEL_MAX = 60
local function clampLevel(v)
    v = tonumber(v)
    if not v or v ~= v then return 0 end
    return math.max(0, math.min(GCA.LEVEL_MAX, math.floor(v + 0.5)))
end
GCA.ClampLevel = clampLevel
function GCA.LevelRange() return clampLevel(cfgGet(KEY_MIN, 0)), clampLevel(cfgGet(KEY_MAX, 0)) end

-- "any level (the Grinding window)" / "level 5 - 8" / "level 5 and up" / "level 8 and below".
function GCA.RangeText(lo, hi)
    lo, hi = clampLevel(lo), clampLevel(hi)
    if lo == 0 and hi == 0 then return "any (Grinding window)" end
    if lo > 0 and hi > 0 then return ("level %d - %d"):format(lo, hi) end
    if lo > 0 then return ("level %d and up"):format(lo) end
    return ("level %d and below"):format(hi)
end

-- What to pull: the Grinding settings (the same reader the Grinding script uses), plus this area's
-- own level range.
function GCA.Cfg()
    local G = AA.GrindLogic
    local c = (G and G.ReadSettings) and G.ReadSettings(cfgGet) or (G and G.Defaults()) or {}
    c.minLevel, c.maxLevel = GCA.LevelRange()
    -- THE FOCUS LIST HOLDS HERE IN ALL MODES (tester request, 2026-11-23: "focus on specific mobs").
    -- ReadSettings empties the allow list under Targets > All mobs, which is right for the Grinding
    -- script; here the list is edited on this panel, so a non-empty one always narrows the area to
    -- those mobs. All mobs still ticks every creature type, so a listed mob is not lost to a type box.
    if c.allMobs then c.allow = GCA.AllowList() end
    return c
end

-- The do-not-engage list IS the Grinding block list (grinding.block): one list, both scripts. The
-- Grinding script owns the add / remove / "my target" code; asked of it lazily, it may load later.
local function G_()
    local g = AA.Grinding
    return (g and g.ListAdd and g.ListRemove and g.TargetEntry) and g or nil
end
function GCA.BlockList()
    local out = {}
    local raw = cfgGet("grinding.block", {})
    for _, e in ipairs(type(raw) == "table" and raw or {}) do
        if type(e) == "table" and (tonumber(e.id) or e.name) then out[#out + 1] = e end
    end
    return out
end
function GCA.BlockText(e)
    if e.name then return e.id and ("%s (%d)"):format(e.name, e.id) or e.name end
    return ("creature id %d"):format(e.id)
end
function GCA.BlockAdd(entry)
    local g = G_()
    if not g then return false, "the Grinding script is not loaded" end
    return g.ListAdd("grinding.block", entry)
end
function GCA.BlockAddTarget()
    local g = G_()
    if not g then return false, "the Grinding script is not loaded" end
    local e, why = g.TargetEntry()
    if not e then return false, why end
    return g.ListAdd("grinding.block", e)
end
function GCA.BlockRemove(i)
    local g = G_()
    return g ~= nil and g.ListRemove("grinding.block", i) == true
end

-- The focus list IS the Grinding allow list (grinding.allow): not empty = ONLY these mobs are pulled
-- (GrindLogic.Accept); anything that attacks you is still fought. Same owner of the list code as above.
GCA.ALLOW_ROWS = 6
function GCA.AllowList()
    local out = {}
    local raw = cfgGet("grinding.allow", {})
    for _, e in ipairs(type(raw) == "table" and raw or {}) do
        if type(e) == "table" then
            local id = tonumber(e.id)
            local name = type(e.name) == "string" and e.name ~= "" and e.name or nil
            if id or name then out[#out + 1] = { id = id, name = name } end
        end
    end
    return out
end
function GCA.AllowAdd(entry)
    local g = G_()
    if not g then return false, "the Grinding script is not loaded" end
    return g.ListAdd("grinding.allow", entry)
end
function GCA.AllowAddTarget()
    local g = G_()
    if not g then return false, "the Grinding script is not loaded" end
    local e, why = g.TargetEntry()
    if not e then return false, why end
    return g.ListAdd("grinding.allow", e)
end
function GCA.AllowRemove(i)
    local g = G_()
    return g ~= nil and g.ListRemove("grinding.allow", i) == true
end

local function running()
    local GM = AA.GrindMode
    return GM and GM._st ~= nil and GM._st.key == STATS_KEY
end
GCA.IsRunning = running

local function zoneAt(c) return { x = c.x, y = c.y, z = c.z, radius = GCA.Radius() } end

-- Pin the centre to where the player stands; a running grind moves there.
-- -> ok, why.
function GCA.SetCentreHere()
    local x, y, z = playerPos()
    if not x then return false, "your position cannot be read right now" end
    GCA.pinned = { x = x, y = y, z = z }
    GCA.centre = GCA.pinned
    if running() then
        local ok, why = AA.GrindMode:UpdateArea(zoneAt(GCA.centre))
        if not ok then return false, why end
    end
    return true
end

-- Back to "where you stand at Start". A running grind keeps its centre.
function GCA.ClearPin()
    GCA.pinned = nil
    if not running() then GCA.centre = nil end
    return true
end

function GCA.SetRadius(v)
    local r = GCA.ClampRadius(v)
    cfgSet(KEY_RADIUS, r)
    if running() and GCA.centre then pcall(AA.GrindMode.UpdateArea, AA.GrindMode, zoneAt(GCA.centre)) end
    return r
end

-- The start proper (OnStart). -> ok, why.
function GCA.Begin()
    local GM = AA.GrindMode
    if not (GM and GM.BeginArea) then return false, "the grinding runtime is not loaded" end
    if GM.Active and GM:Active() then return false, "another grind is running (stop it first)" end
    local noRot = GM.RotationMissing and GM.RotationMissing()
    if noRot then
        pcall(function() if AA.Toast then AA.Toast("Grind Current Area: " .. noRot .. ".", "warning", "script") end end)
        return false, noRot
    end
    if AA.Grind and AA.Grind.IsRunning and AA.Grind:IsRunning() then
        return false, "grindfromcentre is running (AA.Grind:Stop() first)"
    end
    local px, py, pz = playerPos()
    local c, why = GCA.PickCentre(GCA.pinned, px, py, pz)
    if not c then return false, why end
    GCA.centre = c
    local ok, err = GM:BeginArea(zoneAt(c), GCA.Cfg, { key = STATS_KEY, name = "Current area" })
    if not ok then GCA.centre = GCA.pinned; return false, err end
    AA.Log:Info(LOG, "grinding within %d yd of (%.0f, %.0f, %.0f)%s.", GCA.Radius(), c.x, c.y, c.z,
        GCA.pinned and " (the centre you set)" or "")
    return true
end

-- ---------------------------------------------------------------- the ring
--
-- ON THE GROUND, NOT AT OUR HEIGHT (owner, 2026-11-09: "the ring uses the
-- player's Z; it should use the MESH Z for the whole radius"). The SEG rim
-- points are asked of the nav server ONCE per centre / radius (Nav:SnapGround:
-- /heightmap, then /snap) and each segment is drawn at its own vertices'
-- heights, RIM_LIFT above the ground. The centre itself is snapped with our
-- height as the hint (Nav:SnapNear), so it stays on our floor. While the answer
-- is out, or when there is none, the ring is drawn flat at the centre's height:
-- a nil is a question, and the ring is never hidden for want of one.
--
-- THE DIAMONDS: a wire diamond above every mob in the area the bot CAN and WILL
-- kill -- GM:Eligible, the same rule its target picker uses -- nearest first,
-- at most MARK_CAP, while the area grind runs and grinding.area.markers is on.
-- The list is rebuilt MARK_EVERY s; each frame reads the mob's live position.
-- Nothing in the per-frame path allocates.

local SEG = 48
local COL_RING = { 1.0, 0.82, 0.0, 0.9 }
local COL_TEXT = { 1.0, 1.0, 1.0, 1.0 }
local COL_MARK = { 0.25, 0.9, 1.0, 0.95 }
local KEY_MARKERS = "grinding.area.markers"
GCA.MARK_CAP, GCA.MARK_EVERY = 15, 0.2
GCA.RIM_LIFT, GCA.RIM_RETRY_S, GCA.RIM_WAIT_S, GCA.RIM_SHIFT_YD = 0.3, 10, 30, 5
GCA.MARK_HEIGHT, GCA.MARK_GAP, GCA.MARK_W, GCA.MARK_H = 2.5, 0.8, 0.45, 0.7
local P_, A_, B_ = { x = 0, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
local COS, SIN = {}, {}
for k = 1, SEG do
    local t = 2 * math.pi * (k - 1) / SEG
    COS[k], SIN[k] = math.cos(t), math.sin(t)
end

local function now()
    local ok, t = pcall(GetTime)
    return (ok and tonumber(t)) or 0
end

-- PURE. The SEG rim points round c at radius r: { { x, y }, ... }.
function GCA.RimPoints(c, r)
    local pts = {}
    for k = 1, SEG do pts[k] = { x = c.x + r * COS[k], y = c.y + r * SIN[k] } end
    return pts
end

-- PURE. The server's answers onto our rim: our x, y, its z. A point it could not
-- place, or placed more than RIM_SHIFT_YD away, has no z (drawn at the centre's).
function GCA.RimApply(pts, results)
    local out = {}
    for k = 1, #pts do
        local p, res = pts[k], type(results) == "table" and results[k] or nil
        local z
        if type(res) == "table" and tonumber(res.z) and tonumber(res.x) and tonumber(res.y) then
            local s = GCA.RIM_SHIFT_YD
            if (res.x - p.x) ^ 2 + (res.y - p.y) ^ 2 <= s * s then z = tonumber(res.z) end
        end
        out[k] = { x = p.x, y = p.y, z = z }
    end
    return out
end

local function mapId()
    local m
    pcall(function() m = tonumber(AA.Nav and AA.Nav:ResolveMapId()) end)
    return m
end

-- The rim for this centre / radius: asked once, kept. -> rim { cx, cy, r, state, pts }.
function GCA.Rim(c, r)
    local rim = GCA._rim
    if rim and rim.c == c and rim.cx == c.x and rim.cy == c.y and rim.r == r then
        -- Kept: an answer; a failure for RIM_RETRY_S; an ask for RIM_WAIT_S.
        if rim.state == "done" then return rim end
        local wait = rim.state == "failed" and GCA.RIM_RETRY_S or GCA.RIM_WAIT_S
        if now() - rim.at < wait then return rim end
    end
    rim = { c = c, cx = c.x, cy = c.y, r = r, state = "pending", at = now() }
    GCA._rim = rim
    local Nav, map = AA.Nav, mapId()
    if not (Nav and Nav.SnapGround and map) then rim.state = "failed"; return rim end
    -- The centre on our floor (its height as the hint), once per centre.
    if Nav.SnapNear and not c.zMesh then
        pcall(Nav.SnapNear, Nav, map, c.x, c.y, c.z or 0, function(p)
            if type(p) ~= "table" or not tonumber(p.z) or GCA.centre ~= c then return end
            c.z, c.zMesh = tonumber(p.z), true
            local GM = AA.GrindMode
            local sc = running() and GM._st.centre
            if sc and sc.x == c.x and sc.y == c.y then sc.z = c.z end
        end)
    end
    local pts = GCA.RimPoints(c, r)
    local okS = pcall(Nav.SnapGround, Nav, map, pts, function(res)
        if GCA._rim ~= rim then return end
        if type(res) ~= "table" then rim.state, rim.at = "failed", now(); return end
        rim.pts, rim.state = GCA.RimApply(pts, res), "done"
    end)
    if not okS then rim.state, rim.at = "failed", now() end
    return rim
end

-- The shared rule (GM:Eligible): what the target picker would attack.
function GCA.Eligible(u)
    local GM = AA.GrindMode
    if not (GM and GM.Eligible) then return false end
    local ok, yes = pcall(GM.Eligible, GM, u)
    return ok and yes == true
end

local function heightOf(u)
    local h
    pcall(function()
        local p = u.truePointer or u.pointer
        if p ~= nil and type(AA.Host.ObjectHeight) == "function" then h = tonumber(AA.Host.ObjectHeight(p)) end
    end)
    if not (h and h > 0.3 and h < 30) then h = GCA.MARK_HEIGHT end
    return h
end

-- The marks: every eligible unit, nearest first. -> marks (at most cap), count.
function GCA.BuildMarks(units, cap)
    local found = {}
    if type(units) == "table" then
        for i = 1, #units do
            local u = units[i]
            if GCA.Eligible(u) then
                local d
                pcall(function() d = tonumber(u.distance) end)
                found[#found + 1] = { unit = u, d = d or math.huge }
            end
        end
    end
    table.sort(found, function(a, b) return a.d < b.d end)
    local marks = {}
    for i = 1, math.min(tonumber(cap) or GCA.MARK_CAP, #found) do
        local m = found[i]
        m.h = heightOf(m.unit)
        marks[i] = m
    end
    return marks, #found
end

function GCA.MarkersOn()
    local v = cfgGet(KEY_MARKERS, true)
    return v ~= false
end

-- Neutral (yellow) mobs: the SAME grinding.neutral the Grinding window's "Pull neutral (yellow) mobs"
-- writes (grind_logic reads it, default on). Owner, 2026-11-22: "We need a toggle on the grind area UI
-- for none hostile mobs too" -- only what is in the circle and marked to be killed is attacked.
function GCA.NeutralOn()
    return cfgGet("grinding.neutral", true) ~= false
end
function GCA.SetNeutral(on)
    cfgSet("grinding.neutral", on and true or false)
    GCA._marksAt = nil
end

-- Rebuilt every MARK_EVERY s while the area grind runs; cleared when it stops.
function GCA.RefreshMarks(t)
    if not running() then GCA._marks, GCA._count, GCA._marksAt = nil, nil, nil; return end
    if GCA._marksAt and t - GCA._marksAt < GCA.MARK_EVERY then return end
    GCA._marksAt = t
    local units
    pcall(function() units = AA.ObjectManager:List("units") end)
    if type(units) ~= "table" then GCA._marks, GCA._count = nil, nil; return end
    local marks, n = GCA.BuildMarks(units, GCA.MARK_CAP)
    GCA._count = n
    GCA._marks = GCA.MarkersOn() and marks or nil
end

local V_T, V_B = { x = 0, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
local V_E, V_N = { x = 0, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
local V_W, V_S = { x = 0, y = 0, z = 0 }, { x = 0, y = 0, z = 0 }
local function livePos(u) return u.position() end

-- One wire diamond (an octahedron, 12 lines) centred at (x, y, z).
local function diamond(line, x, y, z)
    local w, h = GCA.MARK_W, GCA.MARK_H
    V_T.x, V_T.y, V_T.z = x, y, z + h
    V_B.x, V_B.y, V_B.z = x, y, z - h
    V_E.x, V_E.y, V_E.z = x + w, y, z
    V_W.x, V_W.y, V_W.z = x - w, y, z
    V_N.x, V_N.y, V_N.z = x, y + w, z
    V_S.x, V_S.y, V_S.z = x, y - w, z
    line(V_T, V_E, COL_MARK, 2); line(V_T, V_N, COL_MARK, 2)
    line(V_T, V_W, COL_MARK, 2); line(V_T, V_S, COL_MARK, 2)
    line(V_B, V_E, COL_MARK, 2); line(V_B, V_N, COL_MARK, 2)
    line(V_B, V_W, COL_MARK, 2); line(V_B, V_S, COL_MARK, 2)
    line(V_E, V_N, COL_MARK, 2); line(V_N, V_W, COL_MARK, 2)
    line(V_W, V_S, COL_MARK, 2); line(V_S, V_E, COL_MARK, 2)
end

-- "Grind area 40 yd - 3 mobs to grind" (the count while it runs).
function GCA.Label(r, n)
    if type(n) ~= "number" then return ("Grind area  %d yd"):format(r) end
    return ("Grind area  %d yd - %d %s to grind"):format(r, n, n == 1 and "mob" or "mobs")
end

-- Drawn while the panel is open or the grind runs, and a centre exists.
function GCA.Draw()
    local c = GCA.centre
    if not c then return end
    local shown = false
    pcall(function() shown = GCA.Panel.frame and GCA.Panel.frame:IsVisible() end)
    if not (shown or running()) then return end
    local D = AA.Navigation and AA.Navigation.Draw
    if not D then return end
    local r = GCA.Radius()
    local cz = c.z or 0
    local rim = GCA.Rim(c, r)
    local pts = rim.state == "done" and rim.pts or nil
    if pts and D.line then
        local lift = GCA.RIM_LIFT
        for k = 1, SEG do
            local p, q = pts[k], pts[k < SEG and k + 1 or 1]
            A_.x, A_.y, A_.z = p.x, p.y, (p.z or cz) + lift
            B_.x, B_.y, B_.z = q.x, q.y, (q.z or cz) + lift
            D.line(A_, B_, COL_RING, 2)
        end
    else
        P_.x, P_.y, P_.z = c.x, c.y, cz
        local drew, why
        if D.ring then drew, why = D.ring(P_, r, COL_RING, true) end
        if drew ~= true and why ~= "hidden" and D.line then
            A_.z, B_.z = cz, cz
            for k = 1, SEG do
                local k2 = k < SEG and k + 1 or 1
                A_.x, A_.y = c.x + r * COS[k], c.y + r * SIN[k]
                B_.x, B_.y = c.x + r * COS[k2], c.y + r * SIN[k2]
                D.line(A_, B_, COL_RING, 2)
            end
        end
    end
    GCA.RefreshMarks(now())
    local marks = GCA._marks
    if marks and D.line then
        for i = 1, #marks do
            local m = marks[i]
            local okP, x, y, z = pcall(livePos, m.unit)
            if okP and type(x) == "number" and type(y) == "number" and type(z) == "number" then
                diamond(D.line, x, y, z + m.h + GCA.MARK_GAP + GCA.MARK_H)
            end
        end
    end
    if D.text then
        local lbl = GCA._label
        if not lbl or GCA._labelR ~= r or GCA._labelN ~= GCA._count then
            lbl = GCA.Label(r, GCA._count)
            GCA._label, GCA._labelR, GCA._labelN = lbl, r, GCA._count
        end
        P_.x, P_.y, P_.z = c.x, c.y, cz + 2
        D.text(P_, lbl, COL_TEXT)
    end
end

-- ================================================================ the panel

local Panel = { frame = nil }
GCA.Panel = Panel

local function say(text, color)
    local lbl = Panel.msg
    if not lbl then return end
    lbl:SetText(text or "")
    local r, g, b = 0.75, 0.75, 0.75
    if color == "red" then r, g, b = 1, 0.35, 0.35
    elseif color == "green" then r, g, b = 0.35, 1, 0.45 end
    lbl:SetTextColor(r, g, b)
end

function Panel:Create(parent)
    local UI = AA.UI
    local scroll, f, setHeight = UI.ScrollFrame(parent)
    UI.Heading(f, { label = "Grind Current Area" }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, -8)
    self.state = UI.Label(f, { size = 11, label = "" })
    self.state:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -30)
    self.state:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    local hint = UI.Label(f, { size = 10, color = "text_secondary", label =
        "Press Start and the bot grinds every mob within the radius of where you stand, then waits at the "
        .. "centre for respawns. What it pulls is the Grinding script's Targets settings (elites, creature "
        .. "types), plus the level range, do-not-engage and only-these-mobs lists below. No route needed." })
    hint:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -52)
    hint:SetPoint("RIGHT", f, "RIGHT", -12, 0)

    self.radius = UI.Slider(f, { label = "Radius (yd)", min = GCA.RADIUS_MIN, max = GCA.RADIUS_MAX,
        step = GCA.RADIUS_STEP, value = GCA.Radius(), width = 320,
        tooltip = "How far from the centre the bot will pull, measured flat on the map. Height is judged "
            .. "by whether the bot can walk there: a mob above or below you is pulled when there is a "
            .. "route to it, up to 45 yd up or down and no more than 2.5 times the straight distance. "
            .. "A running grind changes at once.",
        onChange = function(v) GCA.SetRadius(v); Panel:Refresh() end })
    self.radius:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -100)

    UI.Button(f, { label = "Set centre here", width = 130, height = 24, color = "green",
        tooltip = "Make the spot you are standing on the centre. A running grind moves here.",
        onClick = function()
            local ok, why = GCA.SetCentreHere()
            say(ok and "Centre set here." or why, ok and "green" or "red")
            Panel:Refresh()
        end }):SetPoint("TOPLEFT", f, "TOPLEFT", 18, -150)
    UI.Button(f, { label = "Use my start spot", width = 130, height = 24,
        tooltip = "Forget the centre you set: the next Start uses where you stand then.",
        onClick = function()
            GCA.ClearPin()
            say("The next Start uses where you stand.")
            Panel:Refresh()
        end }):SetPoint("TOPLEFT", f, "TOPLEFT", 156, -150)
    self.markers = UI.Checkbox(f, { label = "Mark the mobs it will kill", value = GCA.MarkersOn(),
        tooltip = "Draws a diamond above every mob in the area the bot can reach and will attack "
            .. "(the nearest 15), while the grind runs.",
        onChange = function(on) cfgSet(KEY_MARKERS, on and true or false); GCA._marksAt = nil end })
    self.markers:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -184)
    self.neutral = UI.Checkbox(f, { label = "Pull neutral (yellow) mobs", value = GCA.NeutralOn(),
        tooltip = "Also attack neutral (yellow) mobs inside the circle. The same switch as the Grinding "
            .. "window's. Off: only hostile (red) mobs are pulled; anything that attacks you is still fought.",
        onChange = function(on) GCA.SetNeutral(on) end })
    self.neutral:SetPoint("TOPLEFT", f, "TOPLEFT", 240, -184)
    self.centre = UI.Label(f, { size = 10, label = "" })
    self.centre:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -214)
    self.centre:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    self.msg = UI.Label(f, { size = 10, label = "" })
    self.msg:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -234)
    self.msg:SetPoint("RIGHT", f, "RIGHT", -12, 0)

    -- ---- the filters (owner, 2026-11-20): a level range and a do-not-engage list
    UI.Divider(f):SetPoint("TOPLEFT", f, "TOPLEFT", 12, -258)
    UI.Label(f, { label = "Filters", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, -272)
    local lo, hi = GCA.LevelRange()
    self.range = UI.RangeSlider(f, { label = "Levels to pull", min = 0, max = GCA.LEVEL_MAX, step = 1,
        width = 320, low = lo, high = hi,
        format = function(a, b) return GCA.RangeText(a, b) end,
        tooltip = "Pull only mobs of these levels (0 = open). Both ends at 0 = the Grinding settings' window around "
            .. "YOUR level. Set, the range replaces that window and the grey rule, so you can farm lower "
            .. "mobs on purpose. Elites, neutral, creature types and the block list still apply.",
        onChange = function(a, b)
            cfgSet(KEY_MIN, clampLevel(a)); cfgSet(KEY_MAX, clampLevel(b))
            GCA._marksAt = nil
        end })
    self.range:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -296)

    UI.Label(f, { label = "Do not engage", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, -346)
    local h2 = UI.Label(f, { size = 10, color = "text_dim", label =
        "Never pulled (the Grinding block list). Anything that attacks you is still fought." })
    h2:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -362)
    h2:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    self.blockIn = UI.Input(f, { width = 180, maxLength = 60, tooltip = "A mob name, or its creature id." })
    self.blockIn:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -384)
    local function added(ok, why)
        say(why, ok and "green" or "red")
        GCA._marksAt = nil
        Panel:PaintBlock()
    end
    UI.Button(f, { label = "Add", width = 50, height = 20, onClick = function()
        local txt = tostring(self.blockIn:GetText() or "")
        local n = tonumber(txt)
        added(GCA.BlockAdd(n and { id = n } or { name = txt }))
        self.blockIn:SetText("")
    end }):SetPoint("TOPLEFT", f, "TOPLEFT", 204, -385)
    UI.Button(f, { label = "Add my target", width = 100, height = 20,
        tooltip = "Adds the mob you are targeting now.",
        onClick = function() added(GCA.BlockAddTarget()) end }):SetPoint("TOPLEFT", f, "TOPLEFT", 258, -385)
    self.blockRows = {}
    for i = 1, GCA.BLOCK_ROWS do
        local row = CreateFrame("Frame", nil, f)
        row:SetSize(360, 20)
        row:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -410 - (i - 1) * 20)
        row.text = UI.Label(row, { size = 10, label = "" })
        row.text:SetPoint("LEFT", row, "LEFT", 0, 0)
        row.del = UI.Button(row, { label = "X", width = 22, height = 18, fontSize = 10, color = "red",
            onClick = function()
                if row._i then GCA.BlockRemove(row._i) end
                GCA._marksAt = nil
                Panel:PaintBlock()
            end })
        row.del:SetPoint("RIGHT", row, "RIGHT", 0, 0)
        row:Hide()
        self.blockRows[i] = row
    end
    self.blockMore = UI.Label(f, { size = 10, color = "text_dim", label = "" })
    self.blockMore:SetPoint("TOPLEFT", f, "TOPLEFT", 18, -410 - GCA.BLOCK_ROWS * 20)

    -- ---- focus on specific mobs (tester request, 2026-11-23): the Grinding allow list
    local y = -410 - GCA.BLOCK_ROWS * 20 - 24
    UI.Divider(f):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    UI.Label(f, { label = "Only these mobs", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 14)
    local h3 = UI.Label(f, { size = 10, color = "text_dim", label =
        "Empty: every mob the filters allow. Not empty: ONLY these are pulled here, even when the Grinding "
        .. "Targets is set to All mobs (the Grinding allow list). Anything that attacks you is still fought." })
    h3:SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 30)
    h3:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    y = y - 64
    self.allowIn = UI.Input(f, { width = 180, maxLength = 60, tooltip = "A mob name, or its creature id." })
    self.allowIn:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    local function allowed(ok, why)
        say(why, ok and "green" or "red")
        GCA._marksAt = nil
        Panel:PaintAllow()
    end
    UI.Button(f, { label = "Add", width = 50, height = 20, onClick = function()
        local txt = tostring(self.allowIn:GetText() or "")
        local n = tonumber(txt)
        allowed(GCA.AllowAdd(n and { id = n } or { name = txt }))
        self.allowIn:SetText("")
    end }):SetPoint("TOPLEFT", f, "TOPLEFT", 204, y - 1)
    UI.Button(f, { label = "Add my target", width = 100, height = 20,
        tooltip = "Adds the mob you are targeting now.",
        onClick = function() allowed(GCA.AllowAddTarget()) end }):SetPoint("TOPLEFT", f, "TOPLEFT", 258, y - 1)
    y = y - 26
    self.allowRows = {}
    for i = 1, GCA.ALLOW_ROWS do
        local row = CreateFrame("Frame", nil, f)
        row:SetSize(360, 20)
        row:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y - (i - 1) * 20)
        row.text = UI.Label(row, { size = 10, label = "" })
        row.text:SetPoint("LEFT", row, "LEFT", 0, 0)
        row.del = UI.Button(row, { label = "X", width = 22, height = 18, fontSize = 10, color = "red",
            onClick = function()
                if row._i then GCA.AllowRemove(row._i) end
                GCA._marksAt = nil
                Panel:PaintAllow()
            end })
        row.del:SetPoint("RIGHT", row, "RIGHT", 0, 0)
        row:Hide()
        self.allowRows[i] = row
    end
    y = y - GCA.ALLOW_ROWS * 20
    self.allowMore = UI.Label(f, { size = 10, color = "text_dim", label = "" })
    self.allowMore:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
    y = y - 24

    -- ---- gathering (tester request, 2026-11-23): THE Exploration page, not a copy -- the same
    -- AA.Exploration.BuildPage the Grinding script's Exploration tab builds, on the same
    -- quest.engine.explore_* keys. This area runs the Grinding engine, so the errands already apply.
    UI.Divider(f):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y)
    UI.Label(f, { label = "Gathering", size = 11 }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, y - 14)
    y = y - 30
    local EX = AA.Exploration
    local exClassic = false
    pcall(function() exClassic = EX ~= nil and EX._classic ~= nil and EX._classic() == true end)
    if not exClassic then
        -- The page draws its own "Skin corpses" box on classic only; otherwise it is drawn here, on
        -- Looting's own switch (looting.skinning, default ON).
        local skinOn = cfgGet("looting.skinning", true) ~= false
        self.skin = UI.Checkbox(f, { label = "Skin corpses", value = skinOn,
            tooltip = "Needs Skinning and a Skinning Knife. Skins a beast you killed after looting it. The "
                .. "same switch as Looting's skinning.",
            onChange = function(on) cfgSet("looting.skinning", on and true or false) end })
        self.skin:SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
        y = y - 26
    end
    if EX and EX.BuildPage then
        local ex = CreateFrame("Frame", nil, f)
        ex:SetPoint("TOPLEFT", f, "TOPLEFT", 0, y)
        ex:SetPoint("RIGHT", f, "RIGHT", 0, 0)
        local okB, h = pcall(EX.BuildPage, ex, { activity = "grinding" })
        h = (okB and tonumber(h)) or 40
        ex:SetHeight(h)
        y = y - h
    else
        UI.Label(f, { size = 10, color = "text_secondary",
            label = "The Exploration settings are not loaded." }):SetPoint("TOPLEFT", f, "TOPLEFT", 18, y)
        y = y - 30
    end
    setHeight(math.abs(y) + 20)
    self:PaintBlock()
    self:PaintAllow()
    self.frame = scroll
    self:Refresh()
    return scroll
end

-- The do-not-engage rows. READS the list.
function Panel:PaintBlock()
    if not self.blockRows then return end
    local list = GCA.BlockList()
    for i, row in ipairs(self.blockRows) do
        local e = list[i]
        if e then
            row._i = i
            row.text:SetText(GCA.BlockText(e))
            row:Show()
        else
            row._i = nil
            row:Hide()
        end
    end
    if self.blockMore then
        self.blockMore:SetText(#list > #self.blockRows and ("+%d more"):format(#list - #self.blockRows) or "")
    end
end

-- The focus-list rows. READS the list.
function Panel:PaintAllow()
    if not self.allowRows then return end
    local list = GCA.AllowList()
    for i, row in ipairs(self.allowRows) do
        local e = list[i]
        if e then
            row._i = i
            row.text:SetText(GCA.BlockText(e))
            row:Show()
        else
            row._i = nil
            row:Hide()
        end
    end
    if self.allowMore then
        self.allowMore:SetText(#list > #self.allowRows and ("+%d more"):format(#list - #self.allowRows) or "")
    end
end

-- Paint the live half. READS only.
function Panel:Refresh()
    if not self.state then return end
    local txt = "stopped"
    if running() then
        local okS, s = pcall(AA.GrindMode.StateLabel, AA.GrindMode)
        if okS and type(s) == "string" then txt = s end
    end
    self.state:SetText(txt)
    if self.centre then self.centre:SetText(GCA.CentreText(GCA.centre, GCA.pinned ~= nil)) end
end

-- ---------------------------------------------------------------- lifecycle

local function stopSoon(why)
    local okT = pcall(function() C_Timer.After(0, function() pcall(AA.StopBot, why) end) end)
    if not okT then pcall(AA.StopBot, why) end
end

script:OnLoad(function()
    if AA.MainWindow then
        pcall(function() AA.MainWindow:RegisterPanel("Grind Current Area", Panel, true) end)
    end
    pcall(function()
        if AA.Navigation and AA.Navigation.AddDrawHook then AA.Navigation:AddDrawHook(HOOK, GCA.Draw) end
    end)
    AA.Log:Info(LOG, "Loaded. Set the radius on the panel and press Start.")
end)

-- A refusal stops the bot DEFERRED: OnStart runs inside AA.StartBot (the same
-- reason as the Grinding script's stopSoon).
script:OnStart(function()
    local ok, why = GCA.Begin()
    if not ok then
        AA.Log:Warn(LOG, "Cannot start: %s.", tostring(why))
        stopSoon("Grind Current Area: " .. tostring(why))
    end
    Panel:Refresh()
end)

script:OnStop(function()
    if running() then pcall(AA.GrindMode.End, AA.GrindMode, "the bot was stopped") end
    -- A centre taken at Start is that run's; one set with the button is kept.
    GCA.centre = GCA.pinned
    Panel:Refresh()
    AA.Log:Info(LOG, "Stopped.")
end)

script:OnUnload(function()
    if running() then pcall(AA.GrindMode.End, AA.GrindMode, "the script was unloaded") end
    pcall(function()
        if AA.Navigation and AA.Navigation.RemoveDrawHook then AA.Navigation:RemoveDrawHook(HOOK) end
    end)
    if AA.MainWindow then
        pcall(function() AA.MainWindow:UnregisterPanel("Grind Current Area") end)
    end
    GCA.centre = GCA.pinned
    Panel.frame, Panel.state, Panel.centre, Panel.msg, Panel.radius = nil, nil, nil, nil, nil
    Panel.markers, GCA._marks, GCA._count, GCA._rim = nil, nil, nil, nil
    Panel.range, Panel.blockIn, Panel.blockRows, Panel.blockMore = nil, nil, nil, nil
end)

return script
