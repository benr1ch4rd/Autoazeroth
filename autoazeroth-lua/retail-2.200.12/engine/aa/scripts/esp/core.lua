-- aa/scripts/esp/core.lua -- the scan and the draw pass.
--
-- === THE ONE PERFORMANCE RULE THAT MATTERS =============================
--
-- Tick() is registered with AA.Navigation:AddDrawHook, and draw hooks run at
-- FRAME RATE -- 60-144 times a second, not 15Hz (the throttle was removed on
-- owner request, "can we upadte this to 60hz, the bugging lines drives me
-- nuts").
--
-- The gatherer learned what that costs the hard way. Its own note, at
-- aa/scripts/gatherer/script.lua:2065, about a settings table it rebuilt and
-- threw away every frame: "It was the dominant cost of the whole ESP pass."
--
-- So this file splits the work in two:
--
--   SCAN  (0.2s, 5Hz)   walk the object-manager buckets, match the watch list,
--                       sort, cap, build the label strings and the {x=,y=,z=}
--                       tables.
--   DRAW  (every frame) walk the already-built list and hand those same tables
--                       to Draw.*. It allocates NOTHING.
--
-- The ONE thing that must move every frame is the player end of each line.
-- navigation.lua's header spells out why: "Replaying a retained line does not
-- move its endpoint -- only rebuilding it does." So PLAYER_POS is a single
-- module-level table mutated in place, and the lines are re-issued from it.
--
-- === WHAT CHANGED 2026-09-25, AND WHY ===================================
--
-- This used to enumerate ObjectManager(0..12) directly, discovering which type
-- ids held nameable things. That was the right call when nothing else in the
-- bot had a classified view of the world. It is the wrong call now:
--
--   * RAW POINTERS CARRY NO TRAITS. Measured: an entry straight out of
--     ObjectManager(5) answers nil for .lootable, .dead, .creatureType and
--     every other field -- those live on the engine's WRAPPED objects. So Enemies,
--     Friendlies, Totems and Lootable could not be told apart at all.
--   * AA.ObjectManager ALREADY HAS THE ANSWER, in buckets that map 1:1 onto
--     the categories the owner asked for, and which aa/ui/panels/objects.lua
--     has been using for months.
--
-- So the scan reads buckets now. See categories.lua for the mapping.
local Host, AA = ...

local ESP = AA.ESP
if not ESP then return end

local Core = {}
ESP.Core = Core

local LOG = "ESP"
local CFG = "esp."

-- === TUNING =============================================================

local SCAN_INTERVAL = 0.2

-- Per-bucket loop guard. The busiest bucket measured was 109 (players); 500 is
-- headroom, and exists only so a pathological build cannot hand us an
-- unbounded array inside a draw hook.
local SCAN_LOOP_CAP = 500

-- A hit closer than this is the character themselves, and a line drawn from the
-- player to the player is a degenerate shape. Filtered by DISTANCE rather than
-- by identity because distance needs no guid read to be right.
local SELF_RADIUS = 1.0

local DEBUG_INTERVAL = 5.0

-- === STATE ==============================================================

Core._pool       = {}      -- reusable hit tables, grows to the high-water mark
Core._hits       = {}      -- this scan's hits, sorted nearest-first
Core._hitsLen    = 0       -- how far _hits was filled last scan (clear mark)
Core._hitCount   = 0       -- how many of _hits are live
Core._candidates = 0       -- how many matched BEFORE the draw cap
Core._nextScan   = 0
Core._nextDebug  = 0
Core._watch      = nil     -- compiled watch list; nil means "recompile"
Core._watchCount = 0

local PLAYER_POS = { x = 0, y = 0, z = 0 }

-- === SETTINGS ===========================================================

local function cfg(key, default)
    if not AA.Config then return default end
    local v = AA.Config:Get(CFG .. key, default)
    if v == nil then return default end
    return v
end

function Core:Enabled()  return cfg("enabled", false) == true end
function Core:Range()    return tonumber(cfg("range", 100)) or 100 end
function Core:MaxDraw()  return tonumber(cfg("max_draw", 40)) or 40 end

-- === SIZE IS A SETTING BECAUSE DISTANCE DECIDES WHAT READS =============
--
-- The marker was a hardcoded 0.9 world radius. That is fine on something ten
-- yards away and invisible on something seventy yards away -- the owner's
-- screenshot of a 73y footlocker showed a marker about four pixels across,
-- which is why it looked rough rather than smooth: there was not enough of it
-- on screen for the texture's own edge to do any work.
--
-- 2.0 is roughly a character's footprint, which is the size the in-game ground
-- circles use and the size that still reads at distance.
function Core:MarkerSize() return tonumber(cfg("marker_size", 2.0)) or 2.0 end
function Core:LineWidth()  return tonumber(cfg("line_width", 2)) or 2 end

-- === THE WATCH LIST, COMPILED ===========================================
--
-- Lowercasing every entry's match string on every object of every bucket is
-- ~90 * 9 * n string allocations per scan. Compiled once instead, and thrown
-- away by List's save() through InvalidateList.
function Core:InvalidateList()
    self._watch = nil
end

function Core:Watch()
    if self._watch then return self._watch, self._watchCount end
    local out, n = {}, 0
    local all = (ESP.List and ESP.List:All()) or {}
    for i = 1, #all do
        local e = all[i]
        if type(e) == "table" and e.enabled ~= false then
            n = n + 1
            out[n] = {
                id    = tonumber(e.id),
                match = (type(e.match) == "string" and e.match ~= "")
                        and e.match:lower() or nil,
                cat   = e.cat,
            }
        end
    end
    self._watch, self._watchCount = out, n
    return out, n
end

-- === TAINT-SAFE READS ===================================================
--
-- Every read sits inside a pcall WITH ITS COMPARISON, not just the read.
-- type(secret_number) returns "number", so a type guard passes and the very
-- next comparison throws (.claude/skills/midnight-secret-taint/SKILL.md). A
-- failed read skips that object; it never invents a value.

local function num(v)
    if AA.UnwrapNum then return AA.UnwrapNum(v) end
    if type(v) == "number" then return v end
    return nil
end

local function field(obj, name)
    if type(obj) ~= "table" then return nil end
    local v
    local ok = pcall(function() v = obj[name] end)
    if not ok then return nil end
    if AA.Unwrap then return AA.Unwrap(v) end
    return v
end

-- Scratch for readOne. Module-level because the read path runs several hundred
-- times per scan and must not allocate a result table each time.
local _rName, _rLower, _rX, _rY, _rZ, _rDist, _rId

local function readOne(obj, px, py, pz, maxDistSq, needName)
    _rName, _rLower, _rX, _rY, _rZ, _rDist, _rId = nil, nil, nil, nil, nil, nil, nil

    local x, y, z
    pcall(function()
        x, y, z = num(obj.x), num(obj.y), num(obj.z)
    end)
    if not (x and y and z) then
        -- A wrapped object normally carries x/y/z. When it does not, the
        -- pointer is still good for a native read -- which is how a bucket
        -- whose wrapper shape differs still draws instead of vanishing.
        pcall(function()
            local p = obj.pointer or obj.truePointer
            if p ~= nil then
                local a, b, c = ObjectPosition(p)
                x, y, z = num(a), num(b), num(c)
            end
        end)
    end
    if not (x and y and z) then return false end

    local okDist = pcall(function()
        local dx, dy, dz = x - px, y - py, z - pz
        local dsq = dx * dx + dy * dy + dz * dz
        if dsq <= maxDistSq then _rDist = dsq ^ 0.5 end
    end)
    if not okDist or not _rDist then return false end

    _rX, _rY, _rZ = x, y, z
    _rId = num(field(obj, "id"))

    local nm = field(obj, "name")
    if type(nm) ~= "string" or nm == "" then
        -- Area triggers and missiles have no name on this client (measured:
        -- 105 entries, 0 named). needName is false for those categories, so an
        -- unnamed object is a hit rather than a miss.
        if needName then return false end
        _rName, _rLower = "", ""
        return true
    end
    _rName = nm
    _rLower = nm:lower()
    return true
end

-- === MATCHING ===========================================================
--
-- THE LIST DECIDES WHAT DRAWS. THE TICKS DECIDE WHICH OF YOUR LIST DRAWS.
--
-- Owner, 2026-09-25: "the filters i asked for is so users can make their list
-- and have toggles so they can select from their list quickly with the filter
-- ..... the filter right now auto shows everything lol!"
--
-- The first cut had this backwards. It treated an empty list as "show
-- everything in the ticked categories", which turned nine filters into nine
-- floodgates: tick Players and 109 lines appear whether or not you asked for
-- any of them. A watch list you have curated is the whole point, and an
-- overlay that ignores it until you fill it is not a watch list.
--
-- So: NOTHING DRAWS UNLESS IT IS IN THE LIST. The category ticks are a fast
-- way to mute whole slices of your own list -- untick Players and your player
-- entries stop drawing without being deleted.
--
-- === THE ONE EXCEPTION, AND WHY IT HAS TO EXIST =========================
--
-- Area triggers and missiles carry NO NAME on this client (measured: 105
-- entries, 0 named) and no usable id. A list entry cannot address one, so
-- requiring a list match for them would mean they could NEVER be shown -- the
-- tick would be dead UI. For those two the tick alone shows them, which is the
-- only behaviour that makes the control mean anything. categories.lua owns
-- that fact (IsNameless) so it is stated once.
local function matches(watch, n, lower, id)
    if n == 0 then return false end
    for i = 1, n do
        local w = watch[i]
        if w.id and id and w.id == id then return true end
        if w.match and lower ~= "" and lower:find(w.match, 1, true) then return true end
    end
    return false
end

-- === SCAN ===============================================================

local function poolEntry(self, i)
    local e = self._pool[i]
    if not e then
        -- Built once and reused for the life of the session. These two tables
        -- are what Draw.marker/.text receive every frame; allocating them per
        -- frame is the mistake this whole file is arranged to avoid.
        e = { pos = { x = 0, y = 0, z = 0 }, lbl = { x = 0, y = 0, z = 0 } }
        self._pool[i] = e
    end
    return e
end

local function byDistance(a, b) return a.dist < b.dist end

-- Lootable is DERIVED -- the engine has no such bucket. AA.ObjectManager:Lootable()
-- builds it off `dead`, which is the same call aa/ui/panels/objects.lua makes
-- for its Loot rows.
local function bucketList(OM, cat)
    if cat.key == "loot" then
        local l
        pcall(function() l = OM:Lootable() end)
        return l
    end
    if not cat.bucket then return nil end
    local l
    pcall(function()
        local fn = OM[cat.bucket]
        if type(fn) == "function" then l = fn(OM) end
    end)
    return l
end

function Core:Scan(px, py, pz)
    self._hitCount, self._candidates = 0, 0

    local OM = AA.ObjectManager
    local Cats = ESP.Categories
    if not (OM and Cats) then return end

    local watch, wn = self:Watch()
    local range = self:Range()
    local maxDistSq = range * range
    local cap = self:MaxDraw()
    local n = 0

    -- DEDUPE ACROSS BUCKETS. The same unit legitimately appears in several --
    -- a hostile player is in Enemies AND Players -- and without this it gets
    -- one line per bucket stacked on the same spot, which reads as a rendering
    -- bug. Keyed on the pointer, because that is the one field every bucket's
    -- wrapper carries. Same reasoning as objects.lua's own dedupe.
    local seen = self._seen
    if not seen then seen = {}; self._seen = seen end
    for k in pairs(seen) do seen[k] = nil end

    for ci = 1, #Cats.ALL do
        local cat = Cats.ALL[ci]
        if cfg(Cats:SettingKey(cat.key), Cats:Default(cat.key)) == true then
            local list = bucketList(OM, cat)
            if type(list) == "table" then
                local nameless = Cats:IsNameless(cat.key)
                local needName = not nameless
                local count = #list
                if count > SCAN_LOOP_CAP then count = SCAN_LOOP_CAP end
                for i = 1, count do
                    local obj = list[i]
                    local ptr
                    pcall(function() ptr = obj.pointer or obj.truePointer end)
                    local key = ptr or obj
                    if not seen[key] then
                        -- `nameless` bypasses the list entirely -- see the
                        -- matching header. Everything else must be listed.
                        if readOne(obj, px, py, pz, maxDistSq, needName)
                            and _rDist >= SELF_RADIUS
                            and (nameless or matches(watch, wn, _rLower, _rId)) then
                            seen[key] = true
                            n = n + 1
                            local e = poolEntry(self, n)
                            e.name, e.id, e.dist = _rName, _rId, _rDist
                            e.cat = cat.key
                            e.color = Cats:Colour(cat.key)
                            e.pos.x, e.pos.y, e.pos.z = _rX, _rY, _rZ + 0.3
                            e.lbl.x, e.lbl.y, e.lbl.z = _rX, _rY, _rZ + 1.8
                            -- Built here, at 5Hz, not in the draw loop --
                            -- string.format allocates.
                            if _rName == "" then
                                e.label = string.format("%s  %.0fy", cat.label, _rDist)
                            else
                                e.label = string.format("%s  %.0fy", _rName, _rDist)
                            end
                            self._hits[n] = e
                        end
                    end
                end
            end
        end
    end

    self._candidates = n
    -- Clear to the PREVIOUS fill mark, not to #self._hits: # is being changed
    -- by the very loop that reads it. The pool tables survive in self._pool,
    -- so this drops references, not the reusable tables.
    for i = n + 1, self._hitsLen do self._hits[i] = nil end
    self._hitsLen = n
    table.sort(self._hits, byDistance)

    -- NEAREST FIRST, THEN CAPPED, so the cap means "the 40 closest" rather
    -- than "the 40 the object manager happened to list first".
    if n > cap then n = cap end
    self._hitCount = n
end

-- === DRAW ===============================================================
--
-- NOT GATED ON AA.running, DELIBERATELY. The gatherer's espTick opens with
-- `if not AA.running then return end` because it is a BOT FEATURE. This is a
-- UTILITY OVERLAY: the whole point is to find something in the world, which is
-- exactly what you do with the bot off. The `esp.enabled` tick is this
-- plugin's own switch and the only thing that should silence it.
--
-- Do not "fix" this by copying the gatherer's first line.
function Core:Tick()
    if not self:Enabled() then return end

    local Nav = AA.Navigation
    local Draw = Nav and Nav.Draw
    -- Every Draw.* call is a no-op with no backend, so without this the whole
    -- pass would burn a scan per frame to draw nothing.
    if not (Draw and Draw.backend) then return end

    local px, py, pz
    pcall(function() px, py, pz = AA.ObjectManager:GetPlayerPosition() end)
    px, py, pz = num(px), num(py), num(pz)
    if not (px and py and pz) then return end

    local now = GetTime()
    if now >= self._nextScan then
        self._nextScan = now + SCAN_INTERVAL
        self:Scan(px, py, pz)
    end

    -- Slightly above the feet so the line leaves the character rather than the
    -- floor -- the same +0.3 the gatherer uses for its own player end.
    PLAYER_POS.x, PLAYER_POS.y, PLAYER_POS.z = px, py, pz + 0.3

    local showLines  = cfg("draw_lines", true) ~= false
    local showLabels = cfg("draw_labels", true) ~= false
    -- Read ONCE per frame, not per hit. cfg() is an AA.Config lookup and this
    -- loop runs at frame rate over up to `max_draw` entries.
    local size  = self:MarkerSize()
    local width = self:LineWidth()
    local hits = self._hits
    for i = 1, self._hitCount do
        local e = hits[i]
        if e then
            if showLines then Draw.line(PLAYER_POS, e.pos, e.color, width) end
            Draw.marker(e.pos, size, e.color, width)
            if showLabels then Draw.text(e.lbl, e.label, e.color) end
        end
    end

    if now >= self._nextDebug then
        self._nextDebug = now + DEBUG_INTERVAL
        local _, wn = self:Watch()
        AA.Log:Debug(LOG, "%d match(es), %d drawn, %d watch entr(ies).",
            self._candidates, self._hitCount, wn)
    end
end

-- Read by panel.lua for its status line. Returns matched, drawn, watch size.
function Core:Status()
    local _, wn = self:Watch()
    return self._candidates, self._hitCount, wn
end

return Core
