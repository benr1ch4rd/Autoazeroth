-- aa/systems/draw_tap.lua -- observe what every rotation DRAWS, classify it as intent.
--
-- === THE INSIGHT THIS IMPLEMENTS ===
--
-- Every engine rotation already ships a drawing layer whose entire purpose is to
-- tell a HUMAN how to play: a fear icon painted on an enemy means "that is the
-- one, go get in range of it"; a red filled circle on the ground means "do not
-- stand there"; a 40yd ring around your own feet means "this is your range", not
-- "walk to the edge". Those draws are a decision the rotation has ALREADY MADE,
-- expressed in world coordinates, for free, in every class and every spec.
--
-- Nothing consumes them. This file taps them so movement can, with ZERO
-- per-bundle work: no bundle edit, no per-spec table, no rotation cooperation.
-- 170 AA.Draw blocks across 74 files in 28 bundles all funnel through one
-- drawing object, and that object is the seam.
--
-- === WHY THE SEAM IS REACHABLE ===
--
-- VERIFIED, 2026-08-26, against the vendored engine:
--
--   aa/ported/dep/dependencies.lua:1254   AA['DrawCallbacks'] = {}
--   aa/ported/dep/dependencies.lua:1255   AA['drawCallbackStacks'] = {}
--   aa/ported/dep/dependencies.lua:1256   AA.Draw = function(v256)
--         wraps the bundle's function in a table  { callback = fn, enabled = true }
--         whose __call does `v535.callback(...)` -- i.e. the field is read AT
--         CALL TIME, every frame -- then tinserts that TABLE into DrawCallbacks
--         (:1276) and records debugstack(2,1,0) of the REGISTRATION SITE into
--         drawCallbackStacks[entry] (:1277).
--   aa/ported/interface/drawings.lua:60    local DrawLib = { colors = ... }
--   aa/ported/interface/drawings.lua:1773  DrawLib.New = function(parent, frame)
--         ... returns setmetatable(drawer, { __index = parent })
--   aa/ported/interface/drawings.lua:1852  local drawContext = DrawLib:New()
--         the ONLY DrawLib:New call in the whole corpus (grep: 1 hit).
--   aa/ported/interface/drawings.lua:1666  DrawLib.Update = function(self)
--         ClearCanvas() then run the sync callbacks -- the per-FRAME entry point,
--         driven by canvas:SetScript("OnUpdate", ...) at :1736.
--   aa/ported/interface/drawings.lua:1928  for _, callback in ipairs(AA.DrawCallbacks)
--         the dispatch loop, inside the sync callback registered at :1875.
--
-- Every drawing primitive a bundle can call is a field on DrawLib and every
-- bundle reaches it as `draw:Text(...)` / `draw:FilledCircle(...)` on the single
-- drawContext -- WORLD coordinates in all cases.
--
-- === WHAT WE SHADOW, AND WHY IT IS THE INSTANCE AND NOT DrawLib ===
--
-- We rawset the shims onto the drawContext INSTANCE, not onto DrawLib. Three
-- reasons, in order of how badly the alternative fails:
--
--  1. DrawLib IS NOT REACHABLE. It is a file-local at drawings.lua:60 and is
--     never published on the engine table (grep for `AA.DrawLib` / `= DrawLib`:
--     zero hits outside that file). The instance, by contrast, is handed to
--     every draw callback as its first argument -- which is how we get it: the
--     first wrapped callback to fire donates it. No new registration anywhere.
--  2. drawings.lua:1853-1866 rawsets `drawContext.Rectangle = offsetRectangle`,
--     shadowing DrawLib.Rectangle on this instance. A DrawLib-level wrap of
--     Rectangle would therefore NEVER FIRE for the live context, and would fire
--     for nothing else, because there is no other context.
--  3. Instance-level shadowing is exactly reversible: rawset the raw slot back.
--
-- === THE RECURSION TRAP (engine_bridge.lua:882-896, verbatim here) ===
--
-- aa/core/engine_bridge.lua shadows CreateFrame for the same reason and
-- documents the trap this file must not fall into. Two captures, NOT the same
-- value:
--   real      a NORMAL INDEXED READ taken BEFORE the rawset. It resolves through
--             __index to DrawLib (or hits the instance's own Rectangle). This is
--             what the shim CALLS. Reading ctx.FilledCircle from INSIDE the shim
--             would rawget the shim itself and recurse until the C stack blew --
--             and because the draw path is entered from an OnUpdate, that
--             presents as "the tap silently does nothing", the worst shape.
--   prior     the RAW slot value (rawget), nil for everything except Rectangle.
--             This is what we RESTORE. Assigning DrawLib's function back instead
--             would permanently shadow the __index chain and would replace
--             offsetRectangle with the un-offset original.
--
-- === HOST vs ENGINE TABLE ===
--
-- This is aa/systems/, so `AA` here is the HOST table and everything engine-side
-- is under AA.Engine (tools/check_aa_table.py enforces it). DrawLib is engine
-- state: AA.Engine.DrawCallbacks / AA.Engine.drawCallbackStacks are the two
-- engine fields this file touches by name, and the draw CONTEXT is obtained from
-- the engine at runtime rather than by name at all.
--
-- === WHAT WAS REJECTED ===
--
--  * Registering our own AA.Draw callback to obtain the context. It works, but it
--    inserts an entry into AA.Engine.DrawCallbacks, and engine_bridge.lua
--    snapshots that array before a bundle loads and splices the diff out on
--    unload -- so an entry we added at an unlucky moment could be removed under
--    us. Taking the context from the callback wrapper instead adds NOTHING to any
--    engine registry, which also means the bridge's snapshot/diff arithmetic is
--    completely unaffected by this file (we only mutate `.callback` INSIDE an
--    entry the bridge already owns; entry identity, which is what it diffs on, is
--    untouched).
--  * debugstack() per draw call for attribution. Precise, and far too expensive:
--    hundreds of calls per frame, each building a string. The registration-site
--    stack the engine ALREADY captured (dependencies.lua:1277) gives file:line
--    attribution for free, once, at wrap time.
--  * Recording the nested primitives. Outline -> Circle -> Line emits ~120 Line
--    calls for ONE ring (drawings.lua:603-615, :1289-1323), FilledCircle falls
--    back to FilledArc (:1270), FillingCircle calls both (:1276-1287). A depth
--    guard keeps one mark per top-level call instead of hundreds of noise marks.
--  * Growing a mark list. Marks are pooled and the count is reset each frame, so
--    steady-state allocation is zero.
--
-- === THE MEASURED LIMITS, stated so they are not rediscovered as bugs ===
--
--  1. NO ROTATION LOADED MEANS NO MARKS, AND THAT IS THE ENGINE'S CHOICE, NOT
--     OURS. The dispatch loop is inside `if not AA._session_valid or not
--     AA._routine_loaded then return end` and `if not AA.saved.disableDrawings`
--     (drawings.lua:1919-1937). With no routine loaded NOTHING in DrawCallbacks
--     fires -- which also means the context is never donated and the tap never
--     finishes installing. Enable() on a bare character is a no-op that arms
--     itself; it completes the moment a rotation starts drawing.
--  2. ATTRIBUTION LAGS A NEW CALLBACK BY ONE FRAME. A callback registered
--     between two rescans still DRAWS -- it is simply attributed to "engine"
--     (curSource nil) until the next frame boundary wraps it. Verified: the
--     following frame carries the correct file:line.
--  3. ONLY TOP-LEVEL PRIMITIVES ARE MARKS. See the depth guard. A bundle that
--     builds a shape out of raw Line calls gets one mark per Line, which is
--     correct; a bundle that calls Outline gets one mark, not 120.
--  4. THE CLASSIFIER IS A HEURISTIC PLUS AN OVERRIDE TABLE, and the override
--     table is only as good as what the census has actually seen. Run
--     `/aa drawtap census` on a spec before trusting its verdicts.
local Host, AA = ...

local LOG = "DrawTap"

local rawset, rawget, pcall, type, tostring = rawset, rawget, pcall, type, tostring
local sqrt, sort = math.sqrt, table.sort
local Now = GetTime

local DrawTap = {}
AA.DrawTap = DrawTap

-- === VERDICTS ============================================================
-- Plain strings on purpose: they cross into a consumer, into the census dump and
-- into chat output, and a string survives all three without a lookup table.
local GO_HERE     = "GO_HERE"      -- drawn ON an enemy: the rotation wants that unit
local GO_AWAY     = "GO_AWAY"      -- a ground hazard: do not stand here
local SELF_RADIUS = "SELF_RADIUS"  -- centred on us: a range indicator, not a destination
local ALLY        = "ALLY"         -- drawn on a friend: a heal target, already handled
local UNKNOWN     = "UNKNOWN"

DrawTap.VERDICT = {
    GO_HERE = GO_HERE,
    GO_AWAY = GO_AWAY,
    SELF_RADIUS = SELF_RADIUS,
    ALLY = ALLY,
    UNKNOWN = UNKNOWN,
}

-- Anchor kinds, kept separate from the verdict so an override can flip the
-- verdict without destroying the evidence the census dump needs.
local A_SELF, A_ALLY, A_ENEMY = "self", "ally", "enemy"

-- === TUNING ==============================================================
-- Horizontal tolerance for "this mark sits on that unit". 1.5yd is wider than a
-- unit's own position jitter between the rotation tick that produced the draw
-- and the classify pass, and narrower than the gap between two stacked players.
DrawTap.tolXY = 1.5
-- Vertical tolerance is deliberately much looser: text is routinely drawn at
-- z + 1 or z + 2 so it floats above the character. drawings_status.lua:28 and
-- priest__spells_cc_psychic-scream.lua both do exactly that.
DrawTap.tolZ = 6.0
-- Hard cap on marks per frame. Bounds memory even if the frame boundary ever
-- stops firing, and bounds the O(marks x anchors) classify pass.
local MAX_MARKS = 256
-- Marks older than this are not returned at all. Without it, unloading a
-- rotation (or ticking Settings -> disable drawings) would freeze the last
-- frame's marks and a movement consumer would chase a ghost forever.
local STALE_SECONDS = 0.5
-- How often to re-scan AA.Engine.DrawCallbacks for entries we have not wrapped,
-- when the array LENGTH has not changed. A rotation swap removes N and adds M,
-- which can leave the length identical, so length alone is not a sufficient
-- trigger. 30 frames is ~0.5s -- a wrap arriving half a second late costs
-- nothing, because an unwrapped callback still draws, it is just attributed to
-- the previous source until the rescan catches it.
local RESCAN_FRAMES = 30

-- === SOURCE OVERRIDES ====================================================
--
-- The anchor heuristic cannot see intent that has no unit behind it. A void zone
-- is an areaTrigger, a dynamic object or a plain world object -- none of which
-- are in AA.Engine.enemies or AA.Engine.friends -- so the honest heuristic
-- verdict is UNKNOWN, which is useless to a consumer that wants to walk out of
-- it. Worse, an AoE centred on an enemy caster WOULD anchor to that enemy and
-- read as GO_HERE, which is the exact opposite of the truth.
--
-- So the override is keyed by SOURCE (the file:line the AA.Draw was registered
-- at, from the engine's own drawCallbackStacks) and `force` means it beats the
-- anchor, which is what "regardless of anchor" requires.
--
-- KEYS ARE LUA PATTERNS matched against a LOWERCASED source string. Verified
-- against the whole corpus (grep -rl "AA.Draw(" aa/rotations/advanced/ -> 44
-- distinct file names): the only draw-registering files these patterns can hit
-- today are drawings_aoe.lua and drawings_collapsing-void.lua. The two other
-- corpus files whose names contain "aoe"/"void" -- druid_balance_rotation_aoe.lua
-- and priest_discipline_rotation_*voidweaver.lua -- register NO draw callback, so
-- they can never appear as a source at all.
--
-- KNOWN AND ACCEPTED IMPRECISION: drawings_aoe.lua also draws FRIENDLY ground
-- effects (green, SetColor(50,225,50,...) at its :95) -- a healing rain you may
-- want to stand IN. Those become GO_AWAY here. The colour is recorded on every
-- mark (m.cr/m.cg/m.cb) precisely so a refined override can separate them; the
-- census dump is how we find out whether that matters in practice before adding
-- more machinery. Do not guess -- run the dump.
local OVERRIDES = {
    { pattern = "drawings_aoe",     verdict = GO_AWAY, force = true },
    { pattern = "collapsing%-void", verdict = GO_AWAY, force = true },
    -- *** MEASURED LIVE, rated solo shuffle, Tol'viron, 2026-08-27. ***
    --
    -- The anchor heuristic classified `drawings_targets.lua:57` FilledCircle as
    -- GO_HERE on an enemy 20.8 yards away, and a round later the same source
    -- classified as ALLY because solo shuffle had swapped that player onto our
    -- team. The heuristic was not wrong about the anchor -- it was wrong about
    -- the CONCLUSION.
    --
    -- drawings_targets.lua draws circles and paths on WHOEVER YOUR CURRENT TARGET
    -- IS. That is a targeting indicator, not an instruction to walk anywhere. Had
    -- a movement consumer been wired at the time, the priest would have run 20
    -- yards to its own current target, mid-arena. It cost nothing only because
    -- the consumer deliberately did not exist yet.
    --
    -- UNKNOWN rather than GO_AWAY, and not forced: it is not dangerous, it simply
    -- is not a destination. Leaving it unforced lets a future override say
    -- something more specific about one of its rungs without fighting this one.
    { pattern = "drawings_targets", verdict = UNKNOWN },
    { pattern = "void%-zone",       verdict = GO_AWAY, force = true },
    { pattern = "voidzone",         verdict = GO_AWAY, force = true },
    { pattern = "swirl",            verdict = GO_AWAY, force = true },
}

-- === STATE ===============================================================
local enabled      = false   -- what Enable/Disable set
local recording    = false   -- enabled AND installed AND inside a live frame
local installed    = false   -- callback wrappers are in place
local shimmed      = false   -- primitive shims are in place on the context
local ctx                    -- the live draw context (drawings.lua:1852)
local depth        = 0       -- primitive re-entrancy guard
local curSource              -- source key of the draw callback currently running
local frameId      = 0
local frameTime    = 0
local classifiedAt = -1
-- nMarks as of the last classify pass. The frame id ALONE is not a sufficient
-- cache key, and the hole is not theoretical -- it was measured. Disable()
-- removes the Update shim, so a Disable/Enable pair leaves ONE frame with no
-- frame boundary at all: frameId does not advance, marks refill from zero, and a
-- frameId-only cache says "already classified" and hands the consumer a set of
-- recycled mark tables whose verdicts are still nil. Marks can only GROW within
-- a frame, so comparing the count as well is exact rather than heuristic.
local classifiedN = -1
local rescanAt     = -1
local lastArrayLen = -1
local tapFaults    = 0       -- how many times a recorder threw (should stay 0)

local marks, nMarks = {}, 0          -- pooled mark tables, count reset per frame
local anchors, nAnchors = {}, 0      -- pooled anchor tables, rebuilt per classify
local result = {}                    -- reused return array for Marks()
local px, py, pz                     -- laundered player position, per classify

-- Restore records for every field we rawset, in the shape engine_bridge.lua's
-- diffKeys/restoreKeys uses: an ARRAY OF RECORDS, because Lua cannot tell "key
-- absent" from "key present holding nil" and prior IS nil for all but Rectangle.
local shimRecords = {}

-- entry -> { key, orig, shim }. WEAK KEYS: when engine_bridge splices a bundle's
-- callback entries out of DrawCallbacks on unload, the entry table becomes
-- garbage and this must not be what keeps it alive.
local wrappedCb = setmetatable({}, { __mode = "k" })

-- Cumulative census, only maintained while census mode is on.
local census, censusOn, censusFrames = {}, false, 0

-- === MARK RECORDING (THE HOT PATH) =======================================
--
-- Called once per top-level primitive per frame, so hundreds of times a frame.
-- Everything here is a table write, a type() test or an integer add -- no unit
-- reads, no string building, no allocation once the pool is warm.
--
-- The shim still calls these through pcall. The body cannot throw today, but
-- "cannot throw" is exactly the claim that stops being true after an edit, and
-- the cost of being wrong is that RENDERING BREAKS -- the engine's dispatch loop
-- at drawings.lua:1928 is NOT protected, so one error there kills every
-- remaining draw for the frame and takes the rotation's own draw callback down
-- with it. A pcall on a leaf function with no allocation is the cheapest
-- possible insurance against that.
local function newMark()
    if nMarks >= MAX_MARKS then return nil end
    nMarks = nMarks + 1
    local m = marks[nMarks]
    if not m then
        m = {}
        marks[nMarks] = m
    end
    return m
end

-- Every recorder resets EVERY field it does not set. The tables are recycled, so
-- a stale .r or .unit from three frames ago would otherwise be read as this
-- frame's truth.
local function fill(m, prim, x, y, z, r)
    m.prim = prim
    m.x, m.y, m.z = x, y, z
    m.r = r
    m.ox, m.oy, m.oz = nil, nil, nil
    m.text = nil
    m.src = curSource or "engine"
    m.verdict, m.anchor, m.unit, m.dist = nil, nil, nil, nil
    m.frame = frameId
    -- Colour is 0..1 floats: DrawLib.SetColor divides by 255 (drawings.lua:72-75).
    -- Recorded because it is the only signal that separates a rotation's "this is
    -- yours/friendly" green from its "this is theirs/hostile" red, and several
    -- bundles encode exactly that distinction in the colour and nowhere else.
    local c = ctx and rawget(ctx, "color")
    if c then
        m.cr, m.cg, m.cb, m.ca = c[1], c[2], c[3], c[4]
    else
        m.cr, m.cg, m.cb, m.ca = nil, nil, nil, nil
    end
    return m
end

local function recordShape(prim, x, y, z, radius)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return end
    local m = newMark()
    if not m then return end
    fill(m, prim, x, y, z, (type(radius) == "number") and radius or nil)
end

local function recordText(prim, text, x, y, z)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return end
    local m = newMark()
    if not m then return end
    fill(m, prim, x, y, z, nil)
    if type(text) == "string" then m.text = text end
end

-- A Line's MARK is its ENDPOINT, with the start kept as .ox/.oy/.oz. Rationale:
-- the corpus draws lines as pointers -- from the player (or from a caster) TO the
-- thing that matters -- so the far end is the interesting coordinate and the near
-- end is usually just us. Keeping both means a consumer can tell a
-- player-anchored pointer from a caster-to-victim line.
local function recordLine(prim, x1, y1, z1, x2, y2, z2)
    if type(x2) ~= "number" or type(y2) ~= "number" or type(z2) ~= "number" then return end
    local m = newMark()
    if not m then return end
    fill(m, prim, x2, y2, z2, nil)
    if type(x1) == "number" and type(y1) == "number" and type(z1) == "number" then
        m.ox, m.oy, m.oz = x1, y1, z1
    end
end

-- === THE SHIMS ===========================================================
--
-- Shape layout covers eight primitives that all take (self, x, y, z, radius, ...)
-- -- FilledCircle/Circle/Outline/FillingCircle/Arc/FilledArc verbatim, plus
-- Rectangle/FilledRectangle where the 5th argument is halfWidth rather than a
-- radius (drawings.lua:745, :779). Recording halfWidth as .r is a deliberate
-- approximation: it is the right order of magnitude for "how big is this mark",
-- which is all a movement consumer needs, and .prim says which it was.
--
-- ARGUMENTS ARE NAMED, NOT VARARG. a5/a6/a7 cover every trailing parameter any
-- of the eight takes (FilledRectangle has the most: rotation + unused). Named
-- parameters avoid a vararg frame on a path that runs hundreds of times a frame.
--
-- RETURN VALUES ARE CAPTURED, NOT TAIL-CALLED, because depth must come back down
-- afterwards. Four slots is more than enough: every wrapped primitive either
-- falls off the end or does a bare `return` (verified by reading all eleven
-- bodies), so the true arity is zero -- four is headroom against a future edit.
local function shapeShim(prim, real)
    return function(self, x, y, z, radius, a5, a6, a7)
        if recording and depth == 0 and not pcall(recordShape, prim, x, y, z, radius) then
            tapFaults = tapFaults + 1
        end
        depth = depth + 1
        local r1, r2, r3, r4 = real(self, x, y, z, radius, a5, a6, a7)
        depth = depth - 1
        return r1, r2, r3, r4
    end
end

-- DrawLib.Text(context, text, font, worldX, worldY, worldZ) -- drawings.lua:974.
-- This is the single most valuable primitive in the whole tap: 143 call sites,
-- and "an icon at a unit's feet" is how every bundle says GO HERE.
local function textShim(real)
    return function(self, text, font, x, y, z)
        if recording and depth == 0 and not pcall(recordText, "Text", text, x, y, z) then
            tapFaults = tapFaults + 1
        end
        depth = depth + 1
        local r1, r2, r3, r4 = real(self, text, font, x, y, z)
        depth = depth - 1
        return r1, r2, r3, r4
    end
end

-- DrawLib.Texture(self, textureData, worldX, worldY, worldZ, alphaOverride)
-- -- drawings.lua:1561. Same intent as Text, drawn as an actual texture.
local function textureShim(real)
    return function(self, data, x, y, z, alpha)
        if recording and depth == 0 and not pcall(recordText, "Texture", nil, x, y, z) then
            tapFaults = tapFaults + 1
        end
        depth = depth + 1
        local r1, r2, r3, r4 = real(self, data, x, y, z, alpha)
        depth = depth - 1
        return r1, r2, r3, r4
    end
end

-- DrawLib.Line(self, x1,y1,z1, x2,y2,z2, maxDistance, isRecursiveCall)
-- -- drawings.lua:487. It RECURSES INTO ITSELF at :507-510 when a segment is
-- longer than maxDistance; the depth guard is what stops one long line becoming
-- a fan of marks.
local function lineShim(real)
    return function(self, x1, y1, z1, x2, y2, z2, maxDistance, isRecursive)
        if recording and depth == 0 and not pcall(recordLine, "Line", x1, y1, z1, x2, y2, z2) then
            tapFaults = tapFaults + 1
        end
        depth = depth + 1
        local r1, r2, r3, r4 = real(self, x1, y1, z1, x2, y2, z2, maxDistance, isRecursive)
        depth = depth - 1
        return r1, r2, r3, r4
    end
end

local SHAPE_PRIMS = {
    "FilledCircle", "Circle", "Outline", "FillingCircle",
    "Arc", "FilledArc", "Rectangle", "FilledRectangle",
}

-- === FRAME BOUNDARY ======================================================
--
-- DrawLib.Update (drawings.lua:1666) is called once per frame from the canvas
-- OnUpdate (:1736) and its FIRST act is ClearCanvas, i.e. it is the moment the
-- previous frame's picture is thrown away. That makes it the exactly-correct
-- place to throw away the previous frame's marks.
--
-- ORDER MATTERS AND IS DELIBERATE:
--   1. fold the census (it needs the frame that just FINISHED, still intact)
--   2. reset the mark count, depth, and curSource
--   3. rescan for unwrapped callbacks
--   4. call the real Update, during which the marks refill
--
-- Step 2 also REPAIRS the two counters. depth is decremented on the normal path
-- only; if a primitive throws (or a bundle's draw callback throws mid-primitive)
-- the decrement is skipped and the tap would go permanently deaf. Resetting here
-- bounds that damage to the remainder of one frame. Same for curSource.
--
-- A CONSUMER ALWAYS SEES A COMPLETE FRAME. Between two Updates the mark array
-- holds the whole of the last frame; it is only partial while Update is on the
-- stack, and nothing outside the draw path runs then.
local classifyFrame, foldCensus, rescanCallbacks  -- forward declarations

local function beginFrame()
    if censusOn and nMarks > 0 then foldCensus() end
    nMarks = 0
    depth = 0
    curSource = nil
    frameId = frameId + 1
    frameTime = Now and Now() or 0
    classifiedAt, classifiedN = -1, -1
    recording = enabled and shimmed
    if frameId - rescanAt >= RESCAN_FRAMES then
        rescanCallbacks()
    else
        local LN = AA.Engine
        local arr = LN and LN.DrawCallbacks
        if type(arr) == "table" and #arr ~= lastArrayLen then rescanCallbacks() end
    end
end

-- === PRIMITIVE INSTALL / REMOVE ==========================================
local function installOne(c, name, make)
    -- NORMAL INDEXED READ FIRST. See the recursion-trap note in the header:
    -- this resolves through __index to DrawLib (or hits the instance's own
    -- Rectangle), and it is what the shim will call.
    local real = c[name]
    if type(real) ~= "function" then return false end
    local prior = rawget(c, name)          -- the RAW slot, which is what we restore
    local shim = make(real)
    rawset(c, name, shim)
    shimRecords[#shimRecords + 1] = { key = name, prior = prior, shim = shim }
    return true
end

local function installShims(c)
    if shimmed or type(c) ~= "table" then return false end
    -- Sanity: this must be a draw context, not some other table a callback was
    -- handed. rawget on the instance's own fields, both created by
    -- DrawLib.New (drawings.lua:1774-1785).
    if type(rawget(c, "color")) ~= "table" or rawget(c, "canvas") == nil then
        return false
    end
    ctx = c
    for i = 1, #SHAPE_PRIMS do
        local name = SHAPE_PRIMS[i]
        installOne(c, name, function(real) return shapeShim(name, real) end)
    end
    installOne(c, "Text", textShim)
    installOne(c, "Texture", textureShim)
    installOne(c, "Line", lineShim)
    installOne(c, "Update", function(real)
        return function(self)
            -- pcall around OUR work only. The real Update is called
            -- unprotected so error behaviour is byte-identical to no tap.
            pcall(beginFrame)
            return real(self)
        end
    end)
    shimmed = true
    recording = enabled
    AA.Log:Debug(LOG, "primitive shims installed (%d fields).", #shimRecords)
    return true
end

local function removeShims()
    local c = ctx
    for i = #shimRecords, 1, -1 do
        local rec = shimRecords[i]
        -- IDENTITY GUARD, same rule as engine_bridge.lua's restoreKeys: only
        -- ever undo a write that is STILL OURS. If something else has since
        -- replaced the field, leaving it alone is the correct outcome.
        if c and rawget(c, rec.key) == rec.shim then
            rawset(c, rec.key, rec.prior)
        end
        shimRecords[i] = nil
    end
    shimmed = false
    recording = false
    ctx = nil
end

-- === CALLBACK ATTRIBUTION ================================================
--
-- Every mark is attributed to the AA.Draw block that produced it, by file:line
-- of the REGISTRATION SITE. We do not compute that -- the engine already did, at
-- dependencies.lua:1277, `AA.drawCallbackStacks[entry] = debugstack(2, 1, 0)`,
-- where level 2 is the caller of AA.Draw, i.e. the bundle file's main chunk.
-- Bundle chunks are named for their file, so one string match yields exactly the
-- granularity the override table wants.
--
-- TWO CHUNKNAME FORMS, and the parse handles both because the difference is
-- invisible until the census keys come out wrong:
--   priest__spells_cc_psychic-scream.lua:432: in main chunk
--       what the corpus actually produces. engine_bridge.lua:1127 and
--       engine_host.lua:510/:1227 all load with loadstring(src, "@" .. name),
--       and the leading "@" is what makes Lua print the name bare. It is why
--       engine_bridge.lua can quote live errors as
--       "druid__spells_cc_incapacitating-roar.lua:505".
--   [string "somefile.lua"]:432: in main chunk
--       what a chunk loaded WITHOUT the "@" prefix produces. Nothing in the
--       current load path does that; a script or a future loader might.
--
-- A chunkname may carry a path -- engine_host passes the module's RELATIVE path,
-- so the engine's own draw block at drawings.lua:1946 arrives as
-- "aa/ported/interface/drawings.lua:1946". The pattern excludes "/" so the key
-- collapses to BASENAME:LINE, which is both what the corpus quotes in its own
-- errors and what the override patterns are written against.
local function sourceStack(entry)
    local LN = AA.Engine
    local stacks = LN and LN.drawCallbackStacks
    local s = stacks and stacks[entry]
    if type(s) ~= "string" then return nil end
    return s
end

local function parseStack(s)
    local file, line = s:match('%[string "[^"]-([%w_%.%-]+%.lua)"%]:(%d+)')
    if not file then
        file, line = s:match("([%w_%.%-]+%.lua):(%d+)")
    end
    if file then return file .. ":" .. line end
    local first = s:match("^[^\r\n]+")
    if first and first ~= "" then return first end
    return nil
end

local function sourceKeyFor(entry, index)
    local key
    local ok, s = pcall(sourceStack, entry)
    if ok and type(s) == "string" then
        local ok2, parsed = pcall(parseStack, s)
        if ok2 and type(parsed) == "string" then key = parsed end
    end
    return key or ("draw#" .. tostring(index))
end

-- The wrapper swaps the entry's `.callback` field, NOT the entry itself. That is
-- what makes this invisible to engine_bridge.lua: the bridge snapshots and
-- splices DrawCallbacks BY ENTRY IDENTITY, and the entry is untouched. It is also
-- what makes it work at all -- the engine's __call metamethod
-- (dependencies.lua:1260-1264) reads `.callback` at CALL time, every frame.
--
-- No pcall around orig(...): error propagation must stay byte-identical to no
-- tap. A throw leaves curSource stale for the rest of the frame, which
-- beginFrame repairs.
--
-- The return value is discarded. Verified safe: the ONLY caller is the dispatch
-- loop at drawings.lua:1928-1937, which calls `callback(context)` as a statement
-- on both the profiled and unprofiled branch.
local function makeCallbackShim(key, orig)
    return function(...)
        local prev = curSource
        curSource = key
        -- The context donation. This is how we get the drawContext without
        -- registering anything: it is argument one of every draw callback.
        if not shimmed then
            local c = ...
            if c then pcall(installShims, c) end
        end
        orig(...)
        curSource = prev
    end
end

function rescanCallbacks()
    local n = 0
    pcall(function()
        local LN = AA.Engine
        local arr = LN and LN.DrawCallbacks
        if type(arr) ~= "table" then return end
        lastArrayLen = #arr
        rescanAt = frameId
        for i = 1, lastArrayLen do
            local entry = arr[i]
            if type(entry) == "table" then
                local rec = wrappedCb[entry]
                local cb = entry.callback
                if type(cb) == "function" and (not rec or rec.shim ~= cb) then
                    -- Either brand new, or someone replaced .callback since we
                    -- wrapped it -- in both cases wrap what is there NOW.
                    local key = (rec and rec.key) or sourceKeyFor(entry, i)
                    local shim = makeCallbackShim(key, cb)
                    entry.callback = shim
                    wrappedCb[entry] = { key = key, orig = cb, shim = shim }
                    n = n + 1
                end
            end
        end
    end)
    if n > 0 then AA.Log:Debug(LOG, "wrapped %d draw callback(s).", n) end
    return n
end

local function unwrapCallbacks()
    local n = 0
    pcall(function()
        for entry, rec in pairs(wrappedCb) do
            if type(entry) == "table" and entry.callback == rec.shim then
                entry.callback = rec.orig
                n = n + 1
            end
            wrappedCb[entry] = nil
        end
    end)
    return n
end

-- === ANCHORS =============================================================
--
-- SECRET VALUES: a unit read can come back SECRET under engine taint and it is
-- the COMPARISON that throws, not the call. So the read AND the laundering AND
-- the truth test all happen inside one pcall, and only plain Lua numbers ever
-- escape into the anchor array. AA.UnwrapNum (aa/core/taint.lua:90-94) returns
-- nil for anything that does not launder to a number, so `if x and y and z` is
-- the only test performed and it is performed on already-laundered values.
local function addAnchor(x, y, z, kind, unit)
    nAnchors = nAnchors + 1
    local a = anchors[nAnchors]
    if not a then
        a = {}
        anchors[nAnchors] = a
    end
    a.x, a.y, a.z, a.kind, a.unit = x, y, z, kind, unit
    return a
end

--
-- NOT ONE CLOSURE IS ALLOCATED IN THIS SECTION, and that is deliberate rather
-- than fussy: with census mode on, or with a movement consumer polling every
-- frame, this whole block runs at frame rate over up to 129 units. The obvious
-- `pcall(function() ... end)` spelling would allocate one closure PER UNIT PER
-- FRAME. Every pcall here therefore takes a plain named function plus arguments.
local function readUnitAnchor(unit, kind)
    local x, y, z = unit.position()
    local ux = AA.UnwrapNum and AA.UnwrapNum(x) or (type(x) == "number" and x or nil)
    local uy = AA.UnwrapNum and AA.UnwrapNum(y) or (type(y) == "number" and y or nil)
    local uz = AA.UnwrapNum and AA.UnwrapNum(z) or (type(z) == "number" and z or nil)
    if ux and uy and uz then addAnchor(ux, uy, uz, kind, unit) end
end

local function lengthOf(t)
    return #t
end

-- AA.Engine.enemies / .friends are immersed object lists: AA.immerseOL
-- (aa/ported/utils/objects.lua:6330) sets a metatable ON THE ARRAY ITSELF, so
-- `#list` and `list[i]` work directly. That is why this iterates by index rather
-- than through the list's own .loop(), which would build two closures per call.
local function addList(list, kind)
    if type(list) ~= "table" then return end
    local ok, n = pcall(lengthOf, list)
    if not ok or type(n) ~= "number" then return end
    if n > 64 then n = 64 end
    for i = 1, n do
        local u = list[i]
        if u then pcall(readUnitAnchor, u, kind) end
    end
end

local function readPlayerAnchor(LN)
    local p = LN.player
    if not p then return end
    local x, y, z = p.position()
    local ux = AA.UnwrapNum and AA.UnwrapNum(x) or (type(x) == "number" and x or nil)
    local uy = AA.UnwrapNum and AA.UnwrapNum(y) or (type(y) == "number" and y or nil)
    local uz = AA.UnwrapNum and AA.UnwrapNum(z) or (type(z) == "number" and z or nil)
    if ux and uy and uz then px, py, pz = ux, uy, uz end
end

-- Two separate pcalls, not one covering both: reading LN.friends runs an engine
-- metatable handler (dependencies.lua keyHandlers) which can itself throw, and a
-- throw on the friends list must not cost us the enemies list.
local function collectFriends(LN) addList(LN.friends, A_ALLY) end
local function collectEnemies(LN) addList(LN.enemies, A_ENEMY) end

local function buildAnchors()
    nAnchors = 0
    px, py, pz = nil, nil, nil
    local LN = AA.Engine
    if not LN then return end

    pcall(readPlayerAnchor, LN)
    -- SELF IS ANCHOR #1, and nearestAnchor breaks ties with a strict `<`, so on
    -- an exact coordinate match self beats an ally standing on top of us. A ring
    -- centred on the player is a range indicator even if a healer is inside the
    -- tolerance.
    if px then addAnchor(px, py, pz, A_SELF, nil) end

    pcall(collectFriends, LN)
    pcall(collectEnemies, LN)
end

-- === CLASSIFY ============================================================
local function overrideFor(src)
    if type(src) ~= "string" then return nil end
    local low = src:lower()
    for i = 1, #OVERRIDES do
        local o = OVERRIDES[i]
        if low:find(o.pattern) then return o end
    end
    return nil
end

local function nearestAnchor(x, y, z)
    local tolXY = DrawTap.tolXY
    local tolZ = DrawTap.tolZ
    local limit = tolXY * tolXY
    local best, bestD
    for i = 1, nAnchors do
        local a = anchors[i]
        local dz = z - a.z
        if dz < 0 then dz = -dz end
        if dz <= tolZ then
            local dx, dy = x - a.x, y - a.y
            local d = (dx * dx) + (dy * dy)
            if d <= limit and (not bestD or d < bestD) then
                best, bestD = a, d
            end
        end
    end
    return best
end

local function sortByDist(a, b)
    return (a.dist or 0) < (b.dist or 0)
end

function classifyFrame()
    if classifiedAt == frameId and classifiedN == nMarks then return end
    classifiedAt = frameId
    classifiedN = nMarks
    buildAnchors()

    for i = 1, nMarks do
        local m = marks[i]
        -- Launder the DRAWN coordinates too. They come from the bundle's own
        -- unit.position() reads, so they are plain numbers in practice -- DrawLib
        -- would already have thrown on them otherwise -- but this pass is the
        -- only place they are ever COMPARED, so it is the only place a secret
        -- could bite, and one laundering per mark per frame is free.
        local x, y, z = m.x, m.y, m.z
        if AA.UnwrapNum then
            x, y, z = AA.UnwrapNum(x), AA.UnwrapNum(y), AA.UnwrapNum(z)
        end
        local verdict, anchor, unit, dist = UNKNOWN, nil, nil, nil

        if type(x) == "number" and type(y) == "number" and type(z) == "number" then
            m.x, m.y, m.z = x, y, z
            if px then
                local dx, dy, dz = x - px, y - py, z - pz
                dist = sqrt((dx * dx) + (dy * dy) + (dz * dz))
            end
            local a = nearestAnchor(x, y, z)
            if a then
                anchor = a.kind
                unit = a.unit
                if a.kind == A_SELF then verdict = SELF_RADIUS
                elseif a.kind == A_ALLY then verdict = ALLY
                else verdict = GO_HERE end
            end
        end

        -- Override precedence, stated once so it is not re-derived:
        --   force = true   beats the anchor outright (a void zone centred on an
        --                  enemy caster is still a void zone).
        --   force = false  only fills in an UNKNOWN, so a genuine anchor wins.
        local o = overrideFor(m.src)
        if o and (o.force or verdict == UNKNOWN) then
            verdict = o.verdict
            if o.force then unit = nil end
        end

        m.verdict, m.anchor, m.unit, m.dist = verdict, anchor, unit, dist
    end
end

-- === CENSUS ==============================================================
--
-- The point of day one. Before anything ACTS on a mark we need to know what the
-- rotations actually draw, per source, and whether the classifier agrees with a
-- human looking at the screen. Only maintained while census mode is on, because
-- it forces a classify pass every frame.
local function censusRow(src)
    local row = census[src]
    if not row then
        row = { marks = 0, frames = 0, lastFrame = -1, prims = {}, verdicts = {} }
        census[src] = row
    end
    return row
end

-- Split body/wrapper so the per-frame pcall takes a NAMED function instead of
-- allocating a fresh closure every frame -- same reason as the anchor section.
local function foldCensusBody()
    classifyFrame()
    censusFrames = censusFrames + 1
    for i = 1, nMarks do
        local m = marks[i]
        local row = censusRow(tostring(m.src))
        row.marks = row.marks + 1
        if row.lastFrame ~= frameId then
            row.lastFrame = frameId
            row.frames = row.frames + 1
        end
        local p = tostring(m.prim)
        row.prims[p] = (row.prims[p] or 0) + 1
        local v = tostring(m.verdict or UNKNOWN)
        row.verdicts[v] = (row.verdicts[v] or 0) + 1
    end
end

function foldCensus()
    pcall(foldCensusBody)
end

-- === PUBLIC API ==========================================================

function DrawTap:Enable()
    enabled = true
    if not installed then
        local LN = AA.Engine
        if type(LN) ~= "table" or type(LN.DrawCallbacks) ~= "table" then
            -- NOT an error: the engine is loaded lazily by
            -- engine_bridge:_ensureEngine, so "not yet" is the normal state
            -- until an advanced rotation loads. Every entry point retries.
            AA.Log:Debug(LOG, "engine draw registry not up yet; armed, will install on use.")
            return false
        end
        rescanCallbacks()
        installed = true
    end
    recording = enabled and shimmed
    return true
end

function DrawTap:Disable()
    enabled = false
    recording = false
    local cb = unwrapCallbacks()
    removeShims()
    installed = false
    nMarks = 0
    depth = 0
    curSource = nil
    classifiedAt, classifiedN = -1, -1
    AA.Log:Debug(LOG, "disabled (unwrapped %d callback(s)).", cb)
    return true
end

function DrawTap:IsEnabled()
    return enabled
end

-- Installed AND actually receiving frames. A movement consumer wants this, not
-- IsEnabled: enabled-but-never-fired means the engine is up but nothing draws.
function DrawTap:IsLive()
    if not (enabled and shimmed) then return false end
    local t = Now and Now() or 0
    return (t - frameTime) <= STALE_SECONDS
end

-- This frame's classified marks, nearest-first, optionally filtered to one
-- verdict. Pass AA.DrawTap.VERDICT.GO_HERE etc.
--
-- THE RETURNED ARRAY IS REUSED and the mark tables inside it are POOLED --
-- the next frame overwrites them in place. A consumer must read what it needs
-- immediately; if it wants to hold a mark it must copy the fields, and .frame
-- is there so it can tell that what it held has gone stale.
--
-- Mark fields: x, y, z, r, prim, src, verdict, anchor, unit, dist, frame,
--              text, ox/oy/oz (Line only), cr/cg/cb/ca.
function DrawTap:Marks(verdict)
    for i = #result, 1, -1 do result[i] = nil end
    if not enabled then return result end
    if not installed then self:Enable() end
    -- Freshness gate. Without it a rotation unload (or Settings -> disable
    -- drawings, drawings.lua:1921) freezes the last frame's marks and a consumer
    -- walks to a mark that no longer exists.
    local t = Now and Now() or 0
    if nMarks == 0 or (t - frameTime) > STALE_SECONDS then return result end

    classifyFrame()
    local n = 0
    for i = 1, nMarks do
        local m = marks[i]
        if (not verdict) or m.verdict == verdict then
            n = n + 1
            result[n] = m
        end
    end
    if n > 1 then sort(result, sortByDist) end
    return result
end

-- The single nearest mark of a verdict, or nil.
function DrawTap:Best(verdict)
    local list = self:Marks(verdict)
    return list[1]
end

function DrawTap:Count(verdict)
    return #self:Marks(verdict)
end

-- Add or replace a source override at runtime. `pattern` is a Lua pattern
-- matched against a lowercased "file.lua:line" source key.
function DrawTap:SetOverride(pattern, verdict, force)
    if type(pattern) ~= "string" or pattern == "" then return false end
    for i = 1, #OVERRIDES do
        if OVERRIDES[i].pattern == pattern then
            if verdict == nil then
                table.remove(OVERRIDES, i)
            else
                OVERRIDES[i].verdict = verdict
                OVERRIDES[i].force = force and true or false
            end
            return true
        end
    end
    if verdict == nil then return false end
    OVERRIDES[#OVERRIDES + 1] = { pattern = pattern, verdict = verdict, force = force and true or false }
    return true
end

function DrawTap:Overrides()
    return OVERRIDES
end

function DrawTap:Census(on)
    if on == false then
        censusOn = false
        return false
    end
    census, censusFrames = {}, 0
    censusOn = true
    self:Enable()
    return true
end

-- Raw census table, for the agent bridge. Shape:
--   { [source] = { marks, frames, prims = {[prim]=n}, verdicts = {[verdict]=n} } }
function DrawTap:Report()
    return census, censusFrames
end

function DrawTap:Status()
    AA.Log:Info(LOG, "enabled=%s installed=%s shimmed=%s live=%s",
        tostring(enabled), tostring(installed), tostring(shimmed), tostring(self:IsLive()))
    local wrapped = 0
    pcall(function()
        for _ in pairs(wrappedCb) do wrapped = wrapped + 1 end
    end)
    AA.Log:Info(LOG, "wrapped callbacks=%d  shimmed fields=%d  marks this frame=%d  faults=%d",
        wrapped, #shimRecords, nMarks, tapFaults)
    AA.Log:Info(LOG, "census=%s frames=%d  tolXY=%.2f tolZ=%.2f",
        tostring(censusOn), censusFrames, DrawTap.tolXY, DrawTap.tolZ)
end

local function joinCounts(t)
    local parts, n = {}, 0
    for k, v in pairs(t) do
        n = n + 1
        parts[n] = k .. "=" .. tostring(v)
    end
    sort(parts)
    return table.concat(parts, " ")
end

-- The proof-of-the-classifier dump. Per source: how many marks, over how many
-- frames, which primitives, which verdicts.
function DrawTap:Dump()
    local rows, n = {}, 0
    for src, row in pairs(census) do
        n = n + 1
        rows[n] = { src = src, row = row }
    end
    if n == 0 then
        AA.Log:Info(LOG, "census empty. Run '/aa drawtap census', play for a few seconds, then dump.")
        return 0
    end
    sort(rows, function(a, b) return a.row.marks > b.row.marks end)
    AA.Log:Info(LOG, "Draw census: %d source(s) over %d frame(s)", n, censusFrames)
    for i = 1, n do
        local r = rows[i]
        AA.Log:Info(LOG, "%s  marks=%d frames=%d", r.src, r.row.marks, r.row.frames)
        AA.Log:Info(LOG, "    prims:    %s", joinCounts(r.row.prims))
        AA.Log:Info(LOG, "    verdicts: %s", joinCounts(r.row.verdicts))
    end
    return n
end

-- This frame only, classified, for eyeballing against what is on screen.
function DrawTap:DumpMarks(verdict)
    local list = self:Marks(verdict)
    AA.Log:Info(LOG, "%d mark(s) this frame%s:", #list,
        verdict and (" verdict=" .. tostring(verdict)) or "")
    for i = 1, #list do
        local m = list[i]
        AA.Log:Info(LOG, "%2d %-11s %-9s d=%s r=%s %s",
            i, tostring(m.prim), tostring(m.verdict),
            m.dist and ("%.1f"):format(m.dist) or "?",
            m.r and ("%.1f"):format(m.r) or "-",
            tostring(m.src))
    end
    return #list
end

-- === SLASH SURFACE =======================================================
-- Registered at load, i.e. BEFORE any rotation loads, so engine_bridge.lua's
-- AA.Commands:Registry() snapshot already contains it and its
-- unload-time splice can never remove it (see aa/core/commands.lua:74-95).
local function handle(input)
    input = tostring(input or "")
    local verb, rest = input:match("^%s*(%S+)%s*(.*)$")
    if not verb or verb:lower() ~= "drawtap" then return end
    local sub = (rest or ""):match("^(%S*)")
    sub = (sub or ""):lower()

    if sub == "on" then
        DrawTap:Enable()
        AA.Log:Info(LOG, "tap on (installed=%s).", tostring(installed))
    elseif sub == "off" then
        DrawTap:Census(false)
        DrawTap:Disable()
        AA.Log:Info(LOG, "tap off.")
    elseif sub == "census" then
        DrawTap:Census(true)
        AA.Log:Info(LOG, "census started. Play for a few seconds, then '/aa drawtap dump'.")
    elseif sub == "dump" then
        DrawTap:Dump()
    elseif sub == "marks" then
        DrawTap:DumpMarks(nil)
    elseif sub == "here" then
        DrawTap:DumpMarks(GO_HERE)
    elseif sub == "away" then
        DrawTap:DumpMarks(GO_AWAY)
    else
        DrawTap:Status()
        AA.Log:Info(LOG, "usage: /aa drawtap on|off|census|dump|marks|here|away|status")
    end
end

if AA.Commands and AA.Commands.Register then
    AA.Commands:Register(handle)
end

-- DEFAULT OFF. Nothing is wrapped, nothing is shimmed and nothing is allocated
-- until something calls AA.DrawTap:Enable() -- the GUI toggle and the movement
-- consumer are wired up by the host, not here.
AA.Log:Debug(LOG, "loaded (off by default). Use /aa drawtap census to see what rotations draw.")

return DrawTap
