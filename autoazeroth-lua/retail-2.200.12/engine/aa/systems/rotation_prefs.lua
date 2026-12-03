-- aa/systems/rotation_prefs.lua
-- Per-character auto-load (star) and favourite (heart) state for rotations,
-- plus the once-per-session auto-resume that acts on the star.
--
-- Ported from V1's systems/script_manager.lua:114-197 and :1381-1422 (owner
-- instruction, 2026-07-29: "I want to use the same favourite / auto load system
-- for rotations"). The semantics are V1's exactly:
--
--   STAR  = auto-load, SINGLE-SELECT. Exactly one rotation, or none. Setting a
--           new one replaces the old; clicking the filled star clears it.
--   HEART = favourite, MULTI-SELECT. Any number at once, independent of the
--           star -- an item can be both. The star just wins the row sort, since
--           it is already tier 0.
--
-- Both live in AA.Config, under ONE key, "rotation_prefs", in a record keyed by
-- the character's GUID -- see "WHOSE STAR IS IT" below for why the profile
-- file being per character was not enough.
--
-- A rotation's SLUG is "tier/class/spec" ("advanced/rogue/outlaw"), which is
-- already what EngineBridge uses for its label. V2 rotations are folders on disk,
-- not marketplace entries, so there is no separate id to invent.
local Host, AA = ...

local Prefs = { _autoResumed = false }

local ROTATION_ROOT = AA.ROOT .. "aa/rotations"

-- The 4th segment is OPTIONAL: a spec folder holding a single bundle stays a
-- 3-segment slug (today's layout, byte-identical), and only a spec folder
-- holding several bundles (sub-directories under it) grows a 4th segment
-- naming which one.
function Prefs:Slug(tier, class, spec, bundle)
    if bundle and bundle ~= "" then
        return ("%s/%s/%s/%s"):format(tier, class, spec, bundle)
    end
    return ("%s/%s/%s"):format(tier, class, spec)
end

-- Parse a slug of either shape. Returns tier, class, spec, bundle (bundle is
-- nil for a 3-segment slug) or nil if slug does not match either shape.
local function parseSlug(slug)
    local tier, class, spec, bundle =
        slug:match("^([^/]+)/([^/]+)/([^/]+)/([^/]+)$")
    if tier then return tier, class, spec, bundle end
    tier, class, spec = slug:match("^([^/]+)/([^/]+)/([^/]+)$")
    if tier then return tier, class, spec, nil end
    return nil
end

-- May this rotation be loaded under the user's entitlements? -> ok, reason.
-- The path and the reason live in AA.Entitlements:AllowsRotation (one
-- spelling for every gate). No module at all is a question, not a no.
local function rotationEntitled(tier, class, spec, bundle)
    local Ent = AA.Entitlements
    if not (Ent and Ent.AllowsRotation) then return true end
    return Ent:AllowsRotation(tier, class, spec, bundle)
end

-- === WHOSE STAR IS IT ====================================================
--
-- The star used to be the plain profile key "autoload.rotation" (hearts:
-- "favourites.rotations"), and a profile's content is not reliably one
-- character's -- aa/systems/char_prefs.lua has the three ways it leaks, and
-- tools/test_rotation_prefs_per_character.lua section 1 reproduces the one the
-- owner hit. And nothing at load time compared the rotation's class with the
-- character's, so a warrior star that leaked onto a rogue was simply loaded.
--
-- So the star and the hearts now live in this character's own record
-- (AA.CharPrefs, keyed by GUID):
--
--   rotation_prefs = { chars = { [guid] = {
--       class      = "ROGUE",                -- whose record this is
--       autoload   = { class = slug,         -- the class-wide star
--                      s259  = slug, ... },  -- one star per spec id (retail)
--       favourites = { [slug] = true },
--       migrated   = true,                   -- legacy keys already considered
--   } } }
--
-- THE OLD KEYS ARE READ ONCE AND NEVER WRITTEN AGAIN. See migrate().
local CP = AA.CharPrefs
local SECTION = "rotation_prefs"
local LEGACY_STAR, LEGACY_HEARTS = "autoload.rotation", "favourites.rotations"

-- Who is logged in: GUID, class, and on retail the spec. nil = not readable
-- YET. See CP:Identity for why it is never cached across frames.
function Prefs:_identity()
    return CP:Identity()
end

-- Which star slot a rotation belongs in for this character: its own spec's,
-- when its folder IS one of this class's specs, else the class-wide one.
local function starSlot(id, slug)
    local _, _, spec = parseSlug(slug)
    local sid = spec and id.specByFolder[spec]
    if sid then return "s" .. sid end
    return "class"
end

-- Is `slug` a rotation this character, in this spec, should be auto-running?
-- Returns true, or false plus the one-line reason. INDEPENDENT OF STORAGE: this
-- is asked about whatever the record says, at load time, every time.
function Prefs:_fits(slug, id)
    local _, class, spec = parseSlug(slug)
    if not class then
        return false, ("auto-load: %s is not a rotation -- not loaded"):format(tostring(slug))
    end
    if class ~= id.folder then
        return false, ("auto-load: %s is a %s rotation, this character is a %s -- not loaded")
            :format(slug, class, id.folder)
    end
    -- The spec only counts when the rotation DECLARES one of this class's
    -- specs (a "leveling" folder declares none) and the character has one.
    local want = id.specByFolder[spec]
    if want and id.specId and want ~= id.specId then
        return false, ("auto-load: %s is a %s %s rotation, this character is a %s %s -- not loaded")
            :format(slug, spec, class, tostring(id.specFolder), id.folder)
    end
    return true
end

local function emptyRecord(class)
    return { class = class, autoload = {}, favourites = {} }
end

-- This character's record out of the profile, or nil when there is none.
local function storedRecord(id)
    local rec = CP:Stored(SECTION, id)
    if not rec then return nil end
    if type(rec.autoload) ~= "table" then rec.autoload = {} end
    if type(rec.favourites) ~= "table" then rec.favourites = {} end
    return rec
end

local function storeRecord(id, rec)
    CP:Store(SECTION, id, rec)
end

-- === MIGRATION OFF THE PROFILE-WIDE KEYS ================================
--
-- Every existing user has ONE star at "autoload.rotation" and one heart set at
-- "favourites.rotations", and -- because of the leaks above -- it may or may
-- not be this character's. The rotation's CLASS is the only evidence either
-- way, so that is the test, once per character:
--
--   * the legacy star is for this class  -> it becomes this character's star,
--     in the slot of the spec the rotation is for (so a retail Elemental star
--     found while logged in as Restoration is kept, for Elemental, rather
--     than thrown away or loaded into the wrong spec);
--   * it is for another class            -> this character starts un-starred;
--   * legacy hearts: the same-class ones come across, the rest are dropped.
--
-- THE LEGACY KEYS ARE LEFT IN PLACE AND NEVER WRITTEN AGAIN. Not deleted,
-- because a profile is still seeded and copied between characters and each
-- one must get to apply its own class test to it; and because an older build
-- reading this profile keeps working. `migrated` on the record is what stops a
-- star the user later REMOVED from being re-adopted on the next login.
--
-- Only once the profile is BOUND: before that, AA.Config is the shared
-- "default" profile and a migration written there would be the leak again.
local function migrate(id)
    local rec = emptyRecord(id.class)
    rec.migrated = true
    local star = AA.Config:Get(LEGACY_STAR, "")
    if type(star) == "string" and star ~= "" then
        local _, class = parseSlug(star)
        if class == id.folder then rec.autoload[starSlot(id, star)] = star end
    end
    local hearts = AA.Config:Get(LEGACY_HEARTS)
    if type(hearts) == "table" then
        for slug, on in pairs(hearts) do
            if on == true and type(slug) == "string" then
                local _, class = parseSlug(slug)
                if class == id.folder then rec.favourites[slug] = true end
            end
        end
    end
    storeRecord(id, rec)
    return rec
end

-- The record to READ, plus the identity it was read for. The record is never
-- nil: an unknown identity reads as an empty one (nothing starred, nothing
-- hearted) with a nil identity -- which for a READ is the safe answer.
function Prefs:_record(id)
    id = id or self:_identity()
    if not id then return emptyRecord(nil), nil end
    local rec = storedRecord(id)
    if rec and rec.migrated then return rec, id end
    if CP:Bound() then
        if not rec then return migrate(id), id end
        rec.migrated = true     -- a record written before the bind: keep it
        storeRecord(id, rec)
        return rec, id
    end
    return rec or emptyRecord(id.class), id
end

-- The record to WRITE, or nil (with a Warn) when we do not know whose it is.
function Prefs:_writable(what)
    local id = self:_identity()
    if not id then
        AA.Log:Warn("RotationPrefs", "%s not saved: this character's identity is not readable yet.", what)
        return nil
    end
    local rec = self:_record(id)
    return rec, id
end

-- === STAR: auto-load on login (single-select PER SPEC) ===================
--
-- One star per spec where the game has specs (retail), one per character where
-- it does not (classic). A rotation that is not tied to one of this class's
-- specs takes the class-wide slot, which is also what a spec with no star of
-- its own falls back to.

-- The star that applies to this character RIGHT NOW, or "".
function Prefs:GetAutoload()
    local rec, id = self:_record()
    if not id then return "" end
    local slug = id.specId and rec.autoload["s" .. id.specId]
    if type(slug) ~= "string" or slug == "" then slug = rec.autoload.class end
    if type(slug) ~= "string" then return "" end
    return slug
end

-- Is `slug` starred -- in ANY of this character's slots? The panel draws one
-- filled star per spec, not only the current spec's.
function Prefs:IsAutoload(slug)
    if not slug or slug == "" then return false end
    local rec = self:_record()
    for _, starred in pairs(rec.autoload) do
        if starred == slug then return true end
    end
    return false
end

-- Star `slug`, replacing whatever held its slot. Passing the CURRENTLY-starred
-- slug again un-stars it. "" clears the star that applies right now.
function Prefs:SetAutoload(slug)
    slug = slug or ""
    local rec, id = self:_writable("auto-load choice")
    if not rec then return end
    if slug == "" then
        local own = id.specId and ("s" .. id.specId)
        rec.autoload[(own and rec.autoload[own]) and own or "class"] = nil
    else
        -- A star is a promise to load this on login, and the load-time guard
        -- will never load another class's rotation -- so do not take a star
        -- that can only ever produce a warning. LOADING it by hand is
        -- untouched; so is hearting it.
        local _, class = parseSlug(slug)
        if class ~= id.folder then
            AA.Log:Warn("RotationPrefs", "auto-load: %s is a %s rotation, this character is a %s, so it was not starred",
                slug, tostring(class), id.folder)
            return
        end
        local slot = starSlot(id, slug)
        if rec.autoload[slot] == slug then
            rec.autoload[slot] = nil   -- clicking the filled star again un-stars it
        else
            rec.autoload[slot] = slug
        end
    end
    storeRecord(id, rec)
    AA.Events:Fire("ROTATION_PREFS_CHANGED")
end

-- === HEART: favourites (multi-select) ====================================

function Prefs:IsFavourite(slug)
    if not slug or slug == "" then return false end
    local rec = self:_record()
    return rec.favourites[slug] == true
end

-- Flip the favourite flag for `slug`. Never clears any other slug -- multiple
-- favourites are allowed, unlike SetAutoload's single-select. ANY class's
-- rotation can be hearted: a heart only sorts the list, it loads nothing.
function Prefs:ToggleFavourite(slug)
    if not slug or slug == "" then return end
    local rec, id = self:_writable("favourite")
    if not rec then return end
    if rec.favourites[slug] then rec.favourites[slug] = nil else rec.favourites[slug] = true end
    storeRecord(id, rec)
    AA.Events:Fire("ROTATION_PREFS_CHANGED")
end

-- Sort tier for a rotation row: 0 = auto-load, 1 = favourite, 2 = normal.
function Prefs:Tier(slug)
    if self:IsAutoload(slug) then return 0 end
    if self:IsFavourite(slug) then return 1 end
    return 2
end

-- Stable-sort `list` in place by ascending tierFn(item). table.sort is NOT
-- guaranteed stable, so equal tiers are tiebroken on the item's ORIGINAL index
-- and the caller's existing order is preserved within a tier. (V1
-- gui/panels/rotations.lua:156.)
function Prefs.SortByTier(list, tierFn)
    local order = {}
    for i = 1, #list do order[list[i]] = i end
    table.sort(list, function(a, b)
        local ta, tb = tierFn(a), tierFn(b)
        if ta ~= tb then return ta < tb end
        return order[a] < order[b]
    end)
end

-- === SELECT / RELEASE: THE LOAD LIFECYCLE ===============================
--
-- A MARKETPLACE rotation is not on disk and not in memory until it is used
-- (docs/superpowers/specs/2026-11-12-marketplace-memory-delivery-design.md):
-- selecting it fetches its bundle into memory (ScriptManager:LoadRotation),
-- releasing it gives the memory back (ScriptManager:UnloadRotation). Every
-- other rotation -- vendored, engine-delivered, hand-authored -- is already
-- readable and loads exactly as it always did, synchronously.
--
-- The rules, owner-decided 2026-11-12:
--   * the fetch is async; a FAILED fetch keeps the previous rotation running
--     and logs. The user is never left with no rotation because a fetch failed.
--   * a switch asked for while a fetch is pending is IGNORED until it resolves
--     (ScriptManager's own watchdog bounds how long that can be).
--   * a marketplace switch asked for IN COMBAT is deferred to
--     PLAYER_REGEN_ENABLED, then applied.
--   * retail: the old rotation is unloaded IMMEDIATELY on a switch or release
--     (logout forces a reload anyway). Forever has no specs; its unit is the
--     class rotation (spec slot "leveling") and the same code covers it.
--
-- Only on a SUCCESSFUL fetch does anything come down: the bridge replaces the
-- old rotation with the new one (Bridge:LoadRotation runs UnloadRotation on the
-- outgoing bundle itself, the one place that teardown lives), and only then
-- does the old one's source leave memory.
--
-- A DEV install (plaintext stub, rotations from the repo on disk) has no
-- in-memory store and ScriptManager says so. That is an accepted limit, not an
-- error: the select falls through to the plain bridge load from disk, which
-- touches the running rotation only if it finds files to replace it with.

local NOOP = function() end

-- The marketplace listing behind a slug, or nil when it is not one. Only a
-- 4-segment advanced slug can be: ScriptManager's prefix is always
-- advanced/<class>/<spec>/<listing>/.
function Prefs:_marketSlug(tier, class, spec, bundle)
    local SM = AA.ScriptManager
    if not (SM and SM.MarketSlugFor) then return nil end
    if tier ~= "advanced" or type(bundle) ~= "string" or bundle == "" then return nil end
    return SM:MarketSlugFor(("aa/rotations/%s/%s/%s/%s/"):format(tier, class, spec, bundle))
end

-- The marketplace listing of whatever the bridge is running now, or nil.
function Prefs:_runningMarketSlug()
    local B = AA.EngineBridge
    local rot
    pcall(function() rot = B and B.GetRotation and B:GetRotation() end)
    if type(rot) ~= "table" then return nil end
    return self:_marketSlug(rot.tier, rot.class, rot.spec, rot.bundle)
end

-- In combat? Only a definite yes counts. An unreadable answer is a question,
-- but the cost of guessing "yes" is a switch that never happens (no
-- leave-combat event is coming), so it reads as no and the switch goes ahead.
local function inCombat()
    local ok, yes = pcall(function()
        if InCombatLockdown and InCombatLockdown() then return true end
        return UnitAffectingCombat and UnitAffectingCombat("player") and true or false
    end)
    return ok and yes == true
end

-- One hidden frame, made on first use, that applies the deferred switch.
function Prefs:_armLeaveCombat()
    if self._regenFrame or not CreateFrame then return end
    local f = CreateFrame("Frame")
    f:RegisterEvent("PLAYER_REGEN_ENABLED")
    f:SetScript("OnEvent", function()
        pcall(function() Prefs:_applyDeferred() end)
    end)
    self._regenFrame = f
end

function Prefs:_applyDeferred()
    -- A kill-switch release that waited for combat to end goes first, so a
    -- deferred switch to a disabled rotation is dropped rather than applied.
    if self._killPending then
        self._killPending = nil
        pcall(function() self:EnforceDisabled() end)
    end
    local d = self._deferred
    if not d then return end
    self._deferred = nil
    AA.Log:Info("RotationPrefs", "combat over: loading %s", d.slug)
    self:Select(d.tier, d.class, d.spec, d.bundle, function(ok, why)
        pcall(d.done, ok, why)
        AA.Events:Fire("ROTATION_PREFS_CHANGED")
    end)
end

-- After a successful bridge load: the PREVIOUS rotation's memory goes, unless
-- it is the very listing just loaded (a re-select replaces it in place).
local function releaseSource(oldMs, newMs)
    local SM = AA.ScriptManager
    if oldMs and oldMs ~= newMs and SM and SM.UnloadRotation then
        SM:UnloadRotation(oldMs)
    end
end

local function runningRotation()
    local B = AA.EngineBridge
    local rot
    pcall(function() rot = B and B.GetRotation and B:GetRotation() end)
    return rot
end

-- A bridge load that FAILED. Returns the `why` for done().
--
-- DO NOT ASSUME THE OLD ROTATION SURVIVED. Bridge:LoadRotation unloads the
-- outgoing rotation at its replace point (engine_bridge.lua, "REPLACE MEANS
-- UNLOAD FIRST") and only after that can still fail -- _ensureActor, or a
-- bundle that loaded nothing. Only a failure BEFORE that point (no files, no
-- engine) leaves the old one running. So ask the bridge, by identity: the same
-- rotation table still there = it survived.
--   * survived      -> its memory stays (it is running); the new listing's goes
--   * gone          -> nothing runs now: BOTH listings' memory goes (nothing
--                      would ever free the old one later, since no running
--                      rotation points at it), and the answer says so
local function afterBridgeFailure(oldRot, oldMs, newMs, slug)
    local SM = AA.ScriptManager
    local oldStillRuns = oldRot ~= nil and runningRotation() == oldRot
    if newMs and SM and not (newMs == oldMs and oldStillRuns) then
        SM:UnloadRotation(newMs)
    end
    if oldStillRuns then
        AA.Log:Warn("RotationPrefs", "%s did not load; the previous rotation keeps running", slug)
        return "load failed"
    end
    if oldMs and oldMs ~= newMs and SM then SM:UnloadRotation(oldMs) end
    if oldRot then
        AA.Log:Warn("RotationPrefs", "%s did not load, and the previous rotation was already "
            .. "unloaded by the bridge: no rotation is running now", slug)
        return "load failed; no rotation is running now"
    end
    AA.Log:Warn("RotationPrefs", "%s did not load", slug)
    return "load failed"
end

-- bridge:LoadRotation for Select's ASYNC path, never throwing. A throw there
-- used to escape the fetch callback: done() was never called (the panel's
-- button stayed disabled for good) and the listing just merged into memory was
-- never released. A throw is treated as a failed load -- the bridge may have
-- been past its replace point when it threw, which afterBridgeFailure finds
-- out by asking it -- and logged with the error.
local function bridgeLoad(bridge, slug, tier, class, spec, bundle)
    local okCall, res = pcall(bridge.LoadRotation, bridge, tier, class, spec, bundle)
    if okCall then return res end
    AA.Log:Warn("RotationPrefs", "%s: the bridge load raised an error: %s", slug, tostring(res))
    return false
end

-- Select (load) a rotation. done(ok, why):
--   ok == true   loaded and running
--   ok == false  not loaded; `why` says why. The previous rotation (if any)
--                still runs, EXCEPT when why is
--                "load failed; no rotation is running now" -- the bridge had
--                already unloaded it before failing (see afterBridgeFailure)
--   ok == nil    accepted but DEFERRED to leave-combat (why = "deferred");
--                done is not called again -- the deferred apply fires
--                ROTATION_PREFS_CHANGED instead
-- Returns nothing; done may run synchronously.
function Prefs:Select(tier, class, spec, bundle, done)
    done = done or NOOP
    if bundle == "" then bundle = nil end
    local slug = self:Slug(tier, class, spec, bundle)
    local bridge = AA.EngineBridge
    if not bridge then return done(false, "bridge unavailable") end
    if self._selecting then
        AA.Log:Warn("RotationPrefs", "switch to %s ignored: %s is still loading",
            slug, self._selecting.slug)
        return done(false, "busy")
    end

    local ms = self:_marketSlug(tier, class, spec, bundle)

    if not ms then
        -- Not a marketplace rotation: the bridge load it always was.
        local oldRot, oldMs = runningRotation(), self:_runningMarketSlug()
        local ok = bridge:LoadRotation(tier, class, spec, bundle)
        if ok then
            releaseSource(oldMs, nil)
            return done(true)
        end
        return done(false, afterBridgeFailure(oldRot, oldMs, nil, slug))
    end

    if inCombat() then
        self._deferred = { tier = tier, class = class, spec = spec, bundle = bundle,
            slug = slug, done = NOOP }
        self:_armLeaveCombat()
        AA.Log:Info("RotationPrefs", "in combat: %s loads when combat ends", slug)
        return done(nil, "deferred")
    end

    local SM = AA.ScriptManager
    local token = { slug = slug }
    self._selecting = token
    SM:LoadRotation(ms, function(ok, why)
        -- Released (Release) while this was in flight: not ours any more.
        if self._selecting ~= token then return done(false, "released") end
        self._selecting = nil
        -- Read NOW, not when the select started: the fetch took a while.
        local oldRot, oldMs = runningRotation(), self:_runningMarketSlug()
        if not ok then
            if type(why) == "string" and why:find("no in-memory store", 1, true) then
                -- Dev install: fall through to the disk, unchanged behaviour.
                local okD = bridgeLoad(bridge, slug, tier, class, spec, bundle)
                if okD then
                    releaseSource(oldMs, nil)
                    return done(true)
                end
                return done(false, afterBridgeFailure(oldRot, oldMs, nil, slug))
            end
            AA.Log:Warn("RotationPrefs", "%s not loaded (%s); the previous rotation keeps running",
                slug, tostring(why))
            return done(false, why)
        end
        local okB = bridgeLoad(bridge, slug, tier, class, spec, bundle)
        if not okB then
            return done(false, afterBridgeFailure(oldRot, oldMs, ms, slug))
        end
        releaseSource(oldMs, ms)
        return done(true)
    end)
end

-- Release (unload) the running rotation, and with it a marketplace rotation's
-- memory. A pending fetch or a deferred switch is dropped too: releasing is the
-- user saying "nothing", and a fetch landing afterwards must not undo it
-- (ScriptManager's generation token discards the late response).
function Prefs:Release()
    local SM = AA.ScriptManager
    local pending = self._selecting
    self._selecting = nil
    self._deferred = nil
    if pending and SM and SM.UnloadRotation then
        local t, c, s, b = parseSlug(pending.slug)
        local pms = t and self:_marketSlug(t, c, s, b)
        if pms then SM:UnloadRotation(pms) end
    end
    local oldMs = self:_runningMarketSlug()
    local bridge = AA.EngineBridge
    if bridge then bridge:UnloadRotation() end
    releaseSource(oldMs, nil)
end

-- KILL SWITCH enforcement (AA.Entitlements:DisabledReason: nil for an admin and
-- for an unknown list, so this never acts on a guess). Three things can name a
-- disabled rotation, each handled on its own so an ENABLED running rotation is
-- never released because of a disabled pending one:
--   * a deferred (in-combat) switch -> dropped
--   * a fetch in flight             -> cancelled (its listing memory freed)
--   * the running rotation          -> Release()d, but NOT in combat: it waits
--     for PLAYER_REGEN_ENABLED like a deferred switch (_armLeaveCombat).
-- Returns the number stopped now.
function Prefs:EnforceDisabled()
    local Ent = AA.Entitlements
    if not (Ent and Ent.DisabledReason and Ent.RotationPath) then return 0 end
    local function off(tier, class, spec, bundle)
        local ok, r = pcall(function()
            return Ent:DisabledReason(Ent:RotationPath(tier, class, spec, bundle))
        end)
        return ok and r ~= nil
    end
    local n = 0
    local d = self._deferred
    if d and off(d.tier, d.class, d.spec, d.bundle) then
        self._deferred = nil
        AA.Log:Info("RotationPrefs", "kill switch: dropped the queued switch to %s", tostring(d.slug))
        n = n + 1
    end
    local sel = self._selecting
    if sel then
        local t, c, s, b = parseSlug(sel.slug)
        if t and off(t, c, s, b) then
            self._selecting = nil
            local SM = AA.ScriptManager
            local pms = self:_marketSlug(t, c, s, b)
            if pms and SM and SM.UnloadRotation then SM:UnloadRotation(pms) end
            AA.Log:Info("RotationPrefs", "kill switch: cancelled the load of %s", tostring(sel.slug))
            n = n + 1
        end
    end
    local rot = runningRotation()
    if type(rot) == "table" and off(rot.tier, rot.class, rot.spec, rot.bundle) then
        if inCombat() then
            self._killPending = true
            self:_armLeaveCombat()
            AA.Log:Info("RotationPrefs", "kill switch: %s is disabled; released when combat ends",
                self:Slug(rot.tier, rot.class, rot.spec, rot.bundle))
        else
            AA.Log:Info("RotationPrefs", "kill switch: releasing the running rotation %s",
                self:Slug(rot.tier, rot.class, rot.spec, rot.bundle))
            pcall(function() Prefs:Release() end)
            n = n + 1
            AA.Events:Fire("ROTATION_PREFS_CHANGED")
        end
    end
    return n
end

-- USAGE REPORT (AA.Entitlements:LoadedPaths): the running rotation's path, the
-- SAME one the kill switch tests (Entitlements:RotationPath, minus the "x.lua"
-- probe file): ".../<spec>/<bundle>/", or ".../<spec>/" for a spec-level bundle.
-- nil = nothing is running. A throw from the bridge propagates on purpose, so
-- the caller reports "unknown" rather than "nothing loaded".
function Prefs:RunningPath()
    local B = AA.EngineBridge
    local rot = B and B.GetRotation and B:GetRotation()
    if type(rot) ~= "table" or not rot.tier then return nil end
    local Ent = AA.Entitlements
    if not (Ent and Ent.RotationPath) then return nil end
    local p = Ent:RotationPath(rot.tier, rot.class, rot.spec, rot.bundle)
    return (p:gsub("x%.lua$", ""))
end

-- === AUTO-RESUME =========================================================

-- Does this slug still exist on disk? A starred rotation that has since been
-- deleted must be skipped silently rather than logged as a failure every login.
function Prefs:_exists(slug)
    local tier, class, spec, bundle = parseSlug(slug)
    if not tier then return false end
    local dir = bundle
        and ("%s/%s/%s/%s/%s"):format(ROTATION_ROOT, tier, class, spec, bundle)
        or ("%s/%s/%s/%s"):format(ROTATION_ROOT, tier, class, spec)
    -- Delivered-aware: this is the "does the starred rotation still exist?"
    -- check, and on a delivered install a disk-only scan said no for every
    -- rotation -- silently dropping the user's starred pick on each login.
    local res = AA.ListSource(dir)
    if type(res) ~= "table" then return false end
    for i = 1, #res do
        if tostring(res[i]):sub(-4) == ".lua" then return true end
    end
    return false
end

-- The "auto loaded" toast, shared by the disk and the marketplace resume.
--
-- Owner, 2026-08-05: "auto loaded rotation X". Category "script" rather
-- than a new "rotation" one -- "rotation" is already taken by the
-- engine's per-tick author debug channel (toasts.lua:355), which is
-- default-off AND blocked by the allowlist, so posting there would put
-- this message somewhere it can never be seen.
--
-- ICON: previously unset, so this toast fell back to LEVEL_ART's
-- generic "info" Warboard art (aa/ui/toast_widget.lua) -- a
-- different icon than the script auto-load toast right above this
-- one used. Owner, 2026-08-21, wants ONE shared auto-load icon for
-- both: "which should now only show this texture ... as i think one
-- is overlapping". Same Capacitance-General-WorkOrderCheckmark as
-- aa/systems/script_manager.lua's AutoResume(), live-verified
-- 36x32 via tools/agent.ps1 -Run 'C_Texture.GetAtlasInfo(...)'.
local function announceAutoLoad(class, spec, slug)
    if not AA.Toasts then return end
    AA.Toasts:Post({
        category = "script",
        message  = ("Auto loaded rotation: %s %s"):format(
            tostring(class or "?"), tostring(spec or slug)),
        level    = "info",
        icon     = "Capacitance-General-WorkOrderCheckmark",
    })
end

-- Load the starred rotation, once per session.
--
-- IMPORTANT, carried over from V1 (script_manager.lua:1367): this does NOT press
-- the global bot START. It only SELECTS the rotation, exactly as a manual Load
-- click does. Coming back from a disconnect straight into a bot that starts
-- casting on its own is not a behaviour anyone asked for.
--
-- For an ADVANCED rotation this does bring the engine up, because
-- EngineBridge:LoadRotation loads it on demand. That is the intended cost of
-- starring one.
function Prefs:TryAutoResume()
    if self._autoResumed then return end

    -- WHO ARE WE? The star is per character, so until the GUID, the class and
    -- (retail) the spec can be read there is no star to act on. Wait for them
    -- -- bounded -- and never guess: loading "the" star without knowing whose
    -- it is was the bug.
    self._wait = self._wait or {}
    local id, gaveUp = CP:IdentityOrWait(self._wait, function() Prefs:TryAutoResume() end,
        "RotationPrefs", "rotation", true)
    if not id then
        if gaveUp then self._autoResumed = true end
        return
    end
    self._autoResumed = true
    self._resumedFor = id.key

    local slug = self:GetAutoload()
    if slug == "" then return end

    -- THE HARD GUARD, independent of how the star got into storage: never
    -- auto-load a rotation for another class or another spec. One Warn per
    -- character+rotation per session -- this function is re-run after the
    -- delivery prefetch and must not say it twice.
    local fits, why = self:_fits(slug, id)
    if not fits then
        self._refused = self._refused or {}
        local seen = id.key .. "|" .. slug .. "|" .. tostring(id.specId)
        if not self._refused[seen] then
            self._refused[seen] = true
            AA.Log:Warn("RotationPrefs", "%s", why)
        end
        return
    end

    local tier, class, spec, bundle = parseSlug(slug)
    -- ENTITLEMENT: a sold bundle this account does not own (or a dev/unlisted
    -- one for a non-admin) is not auto-loaded. Logged once per character +
    -- rotation, the _refused pattern above. A free rotation always passes;
    -- an unknown answer or no AA.Entitlements is a question, not a no.
    --
    -- EARLY BOOT: AA.Admins:IsAdmin() is false (not nil) until auth resolves,
    -- and the owned list may still be the cached one. So a refusal here sets
    -- _entRefused and Init retries on LOGIN_SUCCESS / ENTITLEMENTS_CHANGED
    -- (Prefs:_retryRefused). The Warn stays once per character + rotation.
    --
    -- Asked BEFORE the existence check now (it used to come after), because a
    -- marketplace star below has nothing to check existence against yet. The
    -- gate is a pure function of the slug, so the order changes no answer.
    local function entitledOrWarn()
        local entitled, whyE = rotationEntitled(tier, class, spec, bundle)
        if entitled then return true end
        self._entRefused = true
        self._refused = self._refused or {}
        local seen = id.key .. "|" .. slug .. "|entitlement"
        if not self._refused[seen] then
            self._refused[seen] = true
            AA.Log:Warn("RotationPrefs", "auto-load: %s (%s), not loaded", slug, tostring(whyE))
        end
        return false
    end

    -- A MARKETPLACE star is never on disk, and after /reload not in memory
    -- either: it is fetched again (spec item 4: a repo push + /reload shows
    -- up). ScriptManager only knows it once its Fetch has listed it (~20s after
    -- login), so a 4-segment advanced star that is not here YET is held and
    -- resumed on MARKET_ROTATIONS_CHANGED; "no longer exists" is said only once
    -- that listing has come back without it.
    local marketShape = tier == "advanced" and bundle ~= nil and AA.ScriptManager ~= nil
    if marketShape and (self:_marketSlug(tier, class, spec, bundle)
            or (not self._marketListed and not self:_exists(slug))) then
        if not entitledOrWarn() then return end
        self._entRefused = nil
        self._marketStar = slug
        self._marketTries = 0
        return self:_resumeMarket()
    end

    if not self:_exists(slug) then
        AA.Log:Warn("RotationPrefs", "starred rotation %s is no longer on disk, skipping.", slug)
        return
    end
    if not entitledOrWarn() then return end
    self._entRefused = nil
    AA.Log:Debug("RotationPrefs", "Auto Resume: loading starred rotation %s", slug)
    local ok, err = pcall(function()
        return AA.EngineBridge and AA.EngineBridge:LoadRotation(tier, class, spec, bundle)
    end)
    if not ok then
        AA.Log:Warn("RotationPrefs", "auto-resume failed: %s", tostring(err))
    else
        announceAutoLoad(class, spec, slug)
    end
    AA.Events:Fire("ROTATION_PREFS_CHANGED")
end

-- Is a starred marketplace rotation waiting on the listing? ScriptManager asks,
-- to decide whether a failed listing is worth retrying and telling the user
-- about (ScriptManager:AutoFetchListing).
function Prefs:HoldsMarketStar()
    return self._marketStar ~= nil
end

-- Bring a held marketplace star in (see TryAutoResume). Re-run on every
-- MARKET_ROTATIONS_CHANGED and on a short bounded retry while the engine
-- delivery is still landing; a no-op once the star is resolved either way.
local MARKET_RETRY_SECONDS, MARKET_RETRY_MAX = 10, 12   -- ~2 minutes
function Prefs:_resumeMarket()
    local slug = self._marketStar
    if not slug then return end
    local tier, class, spec, bundle = parseSlug(slug)
    if not tier then self._marketStar = nil; return end
    -- The user loaded something in the meantime: their pick wins, and the
    -- star waits for the next login.
    local B = AA.EngineBridge
    local cur
    pcall(function() cur = B and B:GetRotation() end)
    if cur then self._marketStar = nil; return end
    if self._selecting then return end      -- that select's outcome re-fires us

    if not self:_marketSlug(tier, class, spec, bundle) then
        if self._marketListed then
            self._marketStar = nil
            AA.Log:Warn("RotationPrefs", "starred rotation %s is no longer on disk or in your "
                .. "marketplace rotations, skipping.", slug)
        end
        return              -- not listed YET: MARKET_ROTATIONS_CHANGED brings us back
    end

    self:Select(tier, class, spec, bundle, function(ok, why)
        if ok == true then
            self._marketStar = nil
            AA.Log:Debug("RotationPrefs", "Auto Resume: loaded marketplace rotation %s", slug)
            announceAutoLoad(class, spec, slug)
            AA.Events:Fire("ROTATION_PREFS_CHANGED")
        elseif ok == nil then
            self._marketStar = nil   -- deferred to leave-combat; that applies it
        elseif type(why) == "string" and why:find("still loading", 1, true)
                and (self._marketTries or 0) < MARKET_RETRY_MAX then
            -- The engine delivery has not landed yet. Try again shortly.
            self._marketTries = (self._marketTries or 0) + 1
            C_Timer.After(MARKET_RETRY_SECONDS, function()
                pcall(function() Prefs:_resumeMarket() end)
            end)
        else
            self._marketStar = nil   -- Select already logged why
        end
    end)
end

-- The profile was re-bound. If that is a DIFFERENT character from the one the
-- auto-resume last ran for -- a character switch inside one live session --
-- then (a) a rotation still loaded from the previous character, for another
-- class, comes off, and (b) the auto-resume runs again for the new character.
-- The first bind of a session (nothing resumed yet) and a same-character
-- profile copy both fall straight through.
function Prefs:_onProfileChanged()
    local was = self._resumedFor
    if not was then return end
    local id = self:_identity()
    -- Unreadable is not "changed": do nothing rather than act on a guess.
    if not id or id.key == was then return end

    local bridge = AA.EngineBridge
    local rot
    pcall(function() rot = bridge and bridge.GetRotation and bridge:GetRotation() end)
    if type(rot) == "table" and type(rot.class) == "string" and rot.class ~= id.folder then
        AA.Log:Warn("RotationPrefs", "character changed: unloading the %s rotation left loaded "
            .. "by the previous character.", rot.class)
        -- Release, not just the bridge: a marketplace rotation's source goes
        -- out of memory with it, and a pending/deferred switch is dropped.
        pcall(function() Prefs:Release() end)
    end

    self._marketStar = nil          -- the previous character's held star
    self._resumedFor = nil
    self._autoResumed = false
    self._wait = {}                 -- a new character, a new budget
    C_Timer.After(2.0, function()
        pcall(function() Prefs:TryAutoResume() end)
    end)
end

function Prefs:Init()
    -- Deferred, not immediate. An advanced rotation pulls the 195-module engine
    -- in behind it, and doing that in the same frame as the login handshake
    -- makes the client visibly hitch at the worst possible moment.
    local function schedule()
        C_Timer.After(2.0, function()
            pcall(function() Prefs:TryAutoResume() end)
        end)
    end
    AA.Events:On("LOGIN_SUCCESS", schedule)
    AA.Events:On("CONFIG_PROFILE_CHANGED", function()
        pcall(function() Prefs:_onProfileChanged() end)
    end)
    -- Auto-login restores a session without ever firing LOGIN_SUCCESS, so cover
    -- that path too. TryAutoResume's once-guard makes the overlap harmless.
    if AA.Auth and AA.Auth:IsAuthenticated() then schedule() end

    -- A star the entitlement gate refused at boot gets another go once the
    -- answer can have changed (admin resolved, owned list refreshed).
    local function retry()
        C_Timer.After(2.0, function()
            pcall(function() Prefs:_retryRefused() end)
        end)
    end
    AA.Events:On("LOGIN_SUCCESS", retry)
    AA.Events:On("ENTITLEMENTS_CHANGED", retry)
    AA.Events:On("MODULES_DISABLED_CHANGED", function()
        pcall(function() Prefs:EnforceDisabled() end)
    end)

    -- The marketplace listing landed (or a bundle came or went): a starred
    -- marketplace rotation held by TryAutoResume can be fetched now. This is
    -- what makes "/reload" re-fetch the selected rotation, so a repo push shows.
    AA.Events:On("MARKET_ROTATIONS_CHANGED", function()
        Prefs._marketListed = true
        pcall(function() Prefs:_resumeMarket() end)
    end)
end

-- Re-run auto-resume only when the LAST attempt was refused by the entitlement
-- gate, and never over a rotation the user has loaded in the meantime.
function Prefs:_retryRefused()
    if not self._entRefused then return end
    local B = AA.EngineBridge
    local okR, cur = pcall(function() return B and B:GetRotation() end)
    if okR and cur then self._entRefused = nil; return end
    self._entRefused = nil
    self._autoResumed = false
    self._wait = nil
    self:TryAutoResume()
end

AA.RotationPrefs = Prefs
return Prefs
