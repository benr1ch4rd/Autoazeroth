-- aa/systems/face_move.lua
-- AA.FaceMove -- keep looking at the mob while walking away from it.
--
-- Owner, 2026-10-15: "when we are moving away from a mob, pulling them out a
-- pack, kiting, whatever.. can we walk backwards / strafe with Q / E whilst
-- keeping the enemy in LOS, so within our view cone.. if melee and we do
-- that, we could still attack, like a hunter :)! atm the char literally turns
-- to face the path and does it, so what im asking for is.. do it in reverse".
-- Brief: .superpowers/sdd/w3-facemove-brief.md.
--
-- === WHAT IT IS ==========================================================
--
-- Pure decisions plus a lease. It moves nothing: Steering (_tick for a
-- Follow, _chaseTick for a Chase) asks Active(), and while a lease is up it
-- turns the body toward the MOB (its own rate-limited turner, FaceOwner's
-- gate, never a snap) and drives the keys KeysFor() picks for where the
-- route goes relative to that facing: forward, a strafe, backpedal, or a
-- diagonal of two.
--
-- WHO RAISES A LEASE, only while their own move runs (each re-raises it every
-- tick; it expires by itself like PullControl:HoldFire):
--   * the drag (quest engine, pulling a mob out of a pack)        "drag"
--   * a kiting step (aa/systems/kiting.lua)                        "kite"
--   * a rotation's melee spot with a face point (rogue Gouge-behind,
--     PullControl:DriveMeleeSpot)                                  "spot"
-- NOT the low-health retreat: Active() answers nil while AA.Fleeing says it
-- is fleeing, whoever raised the lease. A retreat is a full-speed run.
--
-- WHY NOT ALWAYS. Backpedal is 4.5 yd/s against a 7 yd/s run (strafe and the
-- forward diagonals are full speed). Worth() keeps a long walk straight away
-- from a mob a run: face-move only when the walk left is short (setting
-- combat.facemove_max_yd) or the mob is slowed/rooted. A move racing the mob
-- (kiting) never backpedals unless the mob cannot keep up with a backpedal --
-- the step's own timing assumed a run.
--
-- CLASSIC FLAVOURS ONLY (review M1): on retail Active() is nil, so its drag is
-- unchanged. A melee character backing out of a drag swings as it goes
-- (DragSwing / QuestEngine:_dragSwing, owner ruling on review M2).
--
-- Settings > Combat: combat.facemove (default ON), combat.facemove_max_yd.
-- Off = exactly the old behaviour: Active() is nil, Steering never asks.
--
-- Tests: tools/test_face_move.lua.
local Host, AA = ...
AA = AA or {}

local FM = { _leases = {} }

FM.CFG_ON  = "combat.facemove"
FM.CFG_MAX = "combat.facemove_max_yd"
FM.DEFAULT_MAX_YD = 12
FM.MAX_YD_MIN, FM.MAX_YD_MAX = 4, 30

FM.RUN_YDS       = 7.0    -- run speed (and strafe / forward diagonal)
FM.BACKPEDAL_YDS = 4.5    -- backpedal speed (and the back diagonals)
FM.RACE_RATIO    = 0.85   -- a racing move backpedals only from a mob under this share of BACKPEDAL_YDS
FM.LEASE_MAX     = 5      -- a lease lives at most this long per raise
FM.DROP_SECS     = 3      -- a chase that got stuck face-moving runs plainly this long
FM.NEAR_YD       = 1.0    -- closer than this to the mob, its bearing is noise: keep the facing
FM.NO_BACK_DEG   = 120    -- |rel| up to here needs no back key (KeysFor)
FM.HYST_DEG      = 15     -- an episode already on keeps going this much further round
FM.HYST_YD       = 2      -- ...and this much further out
FM.NIL_HOLD_SECS = 0.5    -- an unreadable mob keeps the episode's plan this long (review L1)
FM.LOCK_DEG      = 120    -- a turn this far round keeps the side it started on (review L6)
FM.AWAY_MIN_DEG  = 80     -- a backpedal-always walk must head within 100 deg of straight away (|mobRel| >= 80)

-- KeysFor's table (degrees, |rel|): forward, forward+side, side, back+side, back.
FM.FWD_DEG, FM.FWD_SIDE_DEG, FM.SIDE_DEG, FM.BACK_SIDE_DEG = 30, 60, 120, 150

local pi, abs, atan2 = math.pi, math.abs, math.atan2
local TWO_PI = pi * 2

-- NaN and inf are not numbers here. `v ~= v` is not trusted: on the bundled
-- PUC 5.1 build a NaN compares like any number (measured: 0/0 > -1e9 is
-- true), so the printed form decides -- "nan", "-nan(ind)", "inf" all carry
-- an n; no finite number's %.14g does.
local function finite(v)
    return type(v) == "number" and v == v and not tostring(v):find("[nN]")
end

local function num(v)
    if type(v) == "number" then return finite(v) and v or nil end
    if AA.UnwrapNum then
        local ok, n = pcall(AA.UnwrapNum, v)
        if ok and finite(n) then return n end
    end
    return nil
end

local function clock(t)
    if type(t) == "number" then return t end
    return (GetTime and GetTime()) or 0
end

-- Signed difference to - from, in (-pi, pi]. Positive = `to` is
-- counter-clockwise (to the LEFT) of `from` -- Steering's angleDelta.
local function angleDelta(from, to)
    local d = (to - from) % TWO_PI
    if d > pi then d = d - TWO_PI end
    return d
end
FM.AngleDelta = angleDelta

-- Normalise degrees into (-180, 180].
local function wrapDeg(d)
    d = d % 360
    if d > 180 then d = d - 360 end
    return d
end

-- === WHICH KEYS (pure) ===================================================
--
-- relDeg = the route's bearing minus our facing, in degrees. THE SIGN IS
-- STEERING'S: facing and bearings are radians counter-clockwise (atan2(dy,
-- dx) in world x/y), so a POSITIVE rel is a route to our LEFT, and a left
-- strafe moves toward facing + 90 deg (Lidar:Shoulders / DetourSide use the
-- same convention). -> a key set for Steering:_reconcile.
--   |rel| <= 30   forward          60 < |rel| <= 120   side
--   30 < |rel| <= 60  forward+side  120 < |rel| <= 150  back+side
--   |rel| > 150   back
-- An unreadable rel holds nothing.
function FM.KeysFor(relDeg)
    local r = tonumber(relDeg)
    if not finite(r) then return {} end
    r = wrapDeg(r)
    local a = abs(r)
    local side = (r > 0) and "left" or "right"
    if a <= FM.FWD_DEG then return { forward = true } end
    if a <= FM.FWD_SIDE_DEG then return { forward = true, [side] = true } end
    if a <= FM.SIDE_DEG then return { [side] = true } end
    if a <= FM.BACK_SIDE_DEG then return { back = true, [side] = true } end
    return { back = true }
end

-- "back+left" etc., for the log line.
function FM.KeyText(keys)
    if type(keys) ~= "table" then return "none" end
    local out = {}
    for _, k in ipairs({ "forward", "back", "left", "right" }) do
        if keys[k] then out[#out + 1] = k end
    end
    return (#out > 0) and table.concat(out, "+") or "none"
end

function FM.MaxYd(v)
    v = tonumber(v) or FM.DEFAULT_MAX_YD
    if v < FM.MAX_YD_MIN then v = FM.MAX_YD_MIN elseif v > FM.MAX_YD_MAX then v = FM.MAX_YD_MAX end
    return v
end

-- === IS IT WORTH IT (pure) ===============================================
--
-- distYd: the walk left (yd). mob: the lease's info --
--   rooted / held  (only a plain true counts)   slowed (plain true)
--   racing         the move races the mob (kiting)
--   speed          the mob's moving speed, yd/s (racing only)
-- relDeg: where the walk goes relative to the MOB's bearing (a steady-state
-- question: our facing lags behind while the turn is under way). maxYd: the
-- setting. engaged: an episode is already on (HYST_DEG / HYST_YD of extra room
-- so it does not flap at an edge).
--
-- THE OWNER'S DESIGN (review round 1, L2): a SHORT walk, or a slowed/rooted
-- mob. A long walk is a run even when it would only need a strafe -- a mid-route
-- corner must not turn the body to the mob and back again 30 yd from the end.
-- A racing move (a kite step, always short) also needs no back key unless
-- the mob cannot keep up with a backpedal: its timing assumed a run.
-- A NIL IS A QUESTION, never a yes: an unreadable distance is not "short", a
-- slow read that does not say true is "not slowed".
function FM.Worth(distYd, mob, relDeg, maxYd, engaged)
    mob = (type(mob) == "table") and mob or {}
    if mob.rooted == true or mob.held == true then return true end
    -- A HUNTER'S RETREAT (the pull-drag, owner 2026-11-08: "never turn around,
    -- walk forward, then turn again"): backpedals however long the walk, as long
    -- as it heads away from the mob (within 100 deg of straight away). A walk
    -- that goes toward / across the mob is the plain run. A nil is a question:
    -- no angle, no backpedal.
    if mob.backpedal == true and mob.always == true then
        local r = tonumber(relDeg)
        if not finite(r) then return false end
        return abs(wrapDeg(r)) >= FM.AWAY_MIN_DEG - (engaged and FM.HYST_DEG or 0)
    end
    local d = num(distYd)
    local short = d ~= nil and d <= FM.MaxYd(maxYd) + (engaged and FM.HYST_YD or 0)
    if mob.racing == true then
        local s = num(mob.speed)
        if s ~= nil and s < FM.BACKPEDAL_YDS * FM.RACE_RATIO then return true end
        local r = tonumber(relDeg)
        if not (short and r) then return false end
        return abs(wrapDeg(r)) <= FM.NO_BACK_DEG + (engaged and FM.HYST_DEG or 0)
    end
    if mob.slowed == true then return true end
    return short
end

-- === MELEE SWINGS WHILE BACKING OUT OF A DRAG (pure) ======================
--
-- Owner, 2026-10-15 (ruling on review M2): "if melee and we do that, we could
-- still attack". Only while face-move is BACKING or STRAFING the drag (not the
-- forward run before it), the character is melee, and the dragged mob is in
-- melee reach (object-manager surface distance) and inside our facing cone.
-- o = { moving (FaceMove:Moving), melee, d (yd), offDeg (|facing - bearing|) }.
-- Every read must say yes; a nil is a no.
-- engaged: a swing is already on -- it is LEFT only past the exit margin
-- (SWING_EXIT_YD / SWING_EXIT_DEG, review R3), so a mob hovering on the edge
-- is not targeted, cleared and targeted again.
FM.SWING_REACH_YD = 5
FM.SWING_CONE_DEG = 60
FM.SWING_EXIT_YD  = 6.5
FM.SWING_EXIT_DEG = 75
FM.SWING_GRACE_SECS = 0.5  -- a swing on survives an unreadable read this long (review R2)
function FM.DragSwing(o)
    if type(o) ~= "table" then return false end
    if o.moving ~= true or o.melee ~= true then return false end
    local d, off = num(o.d), num(o.offDeg)
    if not (d and off) then return false end
    if o.engaged == true then
        return d <= FM.SWING_EXIT_YD and abs(off) <= FM.SWING_EXIT_DEG
    end
    return d <= FM.SWING_REACH_YD and abs(off) <= FM.SWING_CONE_DEG
end

-- Steering notes the keys of every face-move tick here; Moving(who) answers
-- whether `who`'s episode is backing or strafing right now (noted within
-- NOTE_SECS). A forward-only plan is not "moving" for the swing: that is the
-- run, which keeps the drag's old drop-target rule.
FM.NOTE_SECS = 0.3
function FM:Note(who, keys, t)
    self._note = { who = who, keys = keys, at = clock(t) }
end
function FM:Moving(who, t)
    local n = self._note
    if not (n and n.who == who and type(n.keys) == "table") then return false end
    if (clock(t) - (n.at or -math.huge)) > FM.NOTE_SECS then return false end
    local k = n.keys
    return (k.back or k.left or k.right) and true or false
end

-- === THE PLAN FOR ONE TICK (pure) ========================================
--
-- o = { px, py (us), facing (rad), mx, my (the mob), aim (rad: where the walk
--       goes this tick), distLeft (yd), mob (lease info), maxYd, engaged }
-- -> { face = rad to turn toward, keys = KeysFor(...), rel = deg (aim vs
--      facing), mobRel = deg (aim vs the mob's bearing), mobD = yd } or nil, why.
function FM.Plan(o)
    if type(o) ~= "table" then return nil, "no reads" end
    local px, py, mx, my = num(o.px), num(o.py), num(o.mx), num(o.my)
    local facing, aim = num(o.facing), num(o.aim)
    if not (px and py and facing and aim) then return nil, "our position or facing will not read" end
    if not (mx and my) then return nil, "the mob's position will not read" end
    local dx, dy = mx - px, my - py
    local face
    if (dx * dx + dy * dy) < FM.NEAR_YD * FM.NEAR_YD then
        face = facing % TWO_PI            -- on top of it: keep the facing
    else
        face = atan2(dy, dx) % TWO_PI
    end
    local mobRel = math.deg(angleDelta(face, aim))
    if not FM.Worth(o.distLeft, o.mob, mobRel, o.maxYd, o.engaged) then
        return nil, "not worth it"
    end
    local rel = math.deg(angleDelta(facing, aim))
    local plan = { face = face, keys = FM.KeysFor(rel), rel = rel, mobRel = mobRel,
                   mobD = math.sqrt(dx * dx + dy * dy) }
    -- A kite burst (info.backpedal): keys come from where the walk goes
    -- relative to the MOB, and only once we face it -- see AlignedKeys.
    if type(o.mob) == "table" and o.mob.backpedal == true then
        plan.align = true
        plan.keys = FM.AlignedKeys(facing, face, aim)
    end
    return plan
end

-- A true backpedal: the turn toward the mob is still under way, so the body is
-- not yet where the keys assume (a back key pressed while facing away walks
-- TOWARD the mob; a forward key walks the character away with its back turned
-- -- the owner's "turns around, walks forward, turns again", 2026-11-08, seen
-- as "facemove: walking 3 yd ... keys forward (kite)"). Until the facing is
-- within ALIGN_DEG of the mob NO key is held (the turner sweeps, never snaps);
-- then the keys are KeysFor the walk's bearing relative to the MOB, which for
-- a step straight away is back. An unreadable angle holds nothing.
FM.ALIGN_DEG = 50
function FM.AlignedKeys(facing, face, aim)
    local f, m, a = num(facing), num(face), num(aim)
    if not (f and m and a) then return {} end
    if abs(math.deg(angleDelta(f, m))) > FM.ALIGN_DEG then return {} end
    return FM.KeysFor(math.deg(angleDelta(m, a)))
end

-- === SETTINGS ============================================================

function FM:Enabled()
    local C = AA.Config
    if not (C and C.Get) then return true end
    local ok, on = pcall(C.Get, C, FM.CFG_ON, true)
    if not ok then return true end
    return on ~= false
end

function FM:MaxYdSetting()
    local C = AA.Config
    local v
    if C and C.Get then pcall(function() v = C:Get(FM.CFG_MAX, FM.DEFAULT_MAX_YD) end) end
    return FM.MaxYd(v)
end

-- === THE LEASE ===========================================================
--
-- Watch(src, who, secs, info): face-move toward `src` for `secs` (re-raise per
-- tick). src is a function returning x, y[, z]; a table {x=, y=}; or a unit
-- token / object for ObjectPosition. info: { name, rooted, held, slowed,
-- racing, speed } (see Worth). One lease per `who`; the newest live one wins.
function FM:Watch(src, who, secs, info)
    if src == nil then return false end
    who = tostring(who or "?")
    local s = tonumber(secs) or 1
    if s <= 0 then return false end
    if s > FM.LEASE_MAX then s = FM.LEASE_MAX end
    local t = clock()
    self._seq = (self._seq or 0) + 1
    self._leases[who] = { who = who, src = src, untilAt = t + s, info = info, seq = self._seq }
    return true
end

function FM:Release(who)
    if who == nil then self._leases = {} return end
    self._leases[tostring(who)] = nil
end

local function fleeing()
    local F = AA.Fleeing
    if not (F and F.IsFleeing) then return false end
    local ok, v = pcall(F.IsFleeing, F)
    -- A retreat that cannot say: not face-moved (a nil is a question, and the
    -- safe answer for a retreat is the plain run).
    if not ok then return true end
    return v and true or false
end

-- CLASSIC ONLY (review round 1, M1): retail's drag is unchanged. Either
-- flavour read saying classic is classic; none readable is retail.
function FM.IsClassic()
    local f = AA.IsClassicFlavour
    if type(f) == "function" then
        local ok, v = pcall(f)
        if ok and v == true then return true end
    end
    local Fl = AA.Flavour
    if type(Fl) == "table" and type(Fl.IsClassic) == "function" then
        local ok, v = pcall(Fl.IsClassic, Fl)
        if ok and v then return true end
    end
    return false
end

-- === SPIN GUARD (pure, 2026-11-09) =========================================
--
-- Tester: "...spinning in circles" near water. A character that keeps turning
-- toward a mob while the route goes elsewhere can turn for ever without
-- translating. SpinStep(st, facing, px, py, t): feed it the facing (radians)
-- and position each tick; it keeps SPIN_WINDOW_S of samples and returns true
-- when the heading has swept more than SPIN_DEG in total while the position
-- moved under SPIN_MOVE_YD. The caller then stops facing the mob for
-- SPIN_HOLD_S and follows the route heading only. Unreadable input = false.
FM.SPIN_WINDOW_S = 6
FM.SPIN_DEG      = 540
FM.SPIN_MOVE_YD  = 4
FM.SPIN_HOLD_S   = 3

function FM.SpinStep(st, facing, px, py, t)
    if type(st) ~= "table" then return false end
    facing, px, py = num(facing), num(px), num(py)
    if not (facing and px and py and finite(t)) then return false end
    local s = st.samples
    if not s then s = {}; st.samples = s end
    s[#s + 1] = { f = facing, x = px, y = py, t = t }
    while #s > 1 and (t - s[1].t) > FM.SPIN_WINDOW_S do table.remove(s, 1) end
    if #s < 3 or (t - s[1].t) < FM.SPIN_WINDOW_S * 0.5 then return false end
    local sweep = 0
    for i = 2, #s do sweep = sweep + abs(angleDelta(s[i - 1].f, s[i].f)) end
    local dx, dy = px - s[1].x, py - s[1].y
    return math.deg(sweep) > FM.SPIN_DEG and math.sqrt(dx * dx + dy * dy) < FM.SPIN_MOVE_YD
end

-- The live lease, or nil: not a classic flavour, switched off, nothing
-- raised, all expired, or a retreat running.
function FM:Active(t)
    if not FM.IsClassic() then return nil end
    t = clock(t)
    local best
    for who, l in pairs(self._leases) do
        if t >= (l.untilAt or 0) then
            self._leases[who] = nil
        elseif not best or l.seq > best.seq then
            best = l
        end
    end
    if not best then return nil end
    if not self:Enabled() then return nil end
    if fleeing() then return nil end
    return best
end

-- Where the lease's mob is: x, y, z or nil.
function FM.SourcePos(src)
    local x, y, z
    if type(src) == "function" then
        pcall(function() x, y, z = src() end)
    elseif type(src) == "table" then
        x, y, z = src.x, src.y, src.z
    elseif src ~= nil then
        local op = Host.ObjectPosition
        if type(op) == "function" then pcall(function() x, y, z = op(src) end) end
    end
    x, y, z = num(x), num(y), num(z)
    if not (x and y) then return nil end
    return x, y, z
end

AA.FaceMove = FM
return FM
