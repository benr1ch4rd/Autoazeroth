-- aa/systems/memory_source.lua -- marketplace items held in memory, from the BUNDLE side.
--
-- === WHY THIS IS NOT IN aa/core/engine_delivery.lua ===
--
-- Same reason aa/systems/source_index.lua is not: engine_delivery.lua is in
-- pack_engine.LOADER_SET, baked into the .nn and changed only by building AND
-- publishing a new loader -- which no engine ship can deliver or roll back. A
-- MergeFiles/Unload added there (it briefly was, 2026-11-12) would exist only on
-- loaders built after that day, and every caller in the bundle would hit "attempt
-- to call a nil value" on every older install. ANYTHING THE BUNDLE CALLS MUST BE
-- DEFINED BY THE BUNDLE.
--
-- === WHAT IT DOES ===
--
-- Marketplace rotations are merged into AA.Delivery.files instead of installed to
-- disk (docs/superpowers/specs/2026-11-12-marketplace-memory-delivery-design.md),
-- so the existing readers -- AA.ReadSource, AA.ListSource, AA.SourceIsDir -- see
-- them with no change. Delivery.files stays MERGE-only everywhere else; these two
-- are the only writers outside the loader's decrypt, and they record which prefix
-- owns which key so an unload removes exactly what that prefix added. A key two
-- prefixes both delivered (a vendored module shared by two bundles) is
-- refcounted: it goes only with its last owner.
--
-- Touches only the Delivery TABLE and its .files / ._fetched FIELDS -- never a
-- Delivery METHOD -- because those fields are present on every loader that
-- delivers at all (source_index.lua depends on exactly the same surface).
local Host, AA = ...

local M = {}

-- rel path -> { [prefix] = true }, valid ONLY for the table in M._files.
--
-- Delivery:Start and Delivery:StartDelta (engine_delivery.lua) both assign a
-- FRESH `self.files = {}` when they (re)fetch the engine. Every key we merged into the old table is gone with it, so a refcount
-- kept across that swap would describe keys that no longer exist -- and a later
-- Unload would then delete a same-named key someone else put in the NEW table.
-- Ownership is therefore tied to the identity of the table it was counted
-- against, and starts over the moment that identity changes.
M._owners = {}
M._files = nil

-- The live Delivery.files table, with the refcount reset if it was replaced.
-- nil when there is no delivery store at all (no AA.Delivery, or no .files).
local function store()
    local D = AA.Delivery
    if type(D) ~= "table" or type(D.files) ~= "table" then return nil end
    if M._files ~= D.files then
        M._files = D.files
        M._owners = {}
    end
    return D
end

-- Can a merge be READ right now? "ready", "loading" or "none".
--
-- A table alone is not enough. Delivery.files exists from the moment the loader
-- file runs (files = {}, state = "idle"), and Delivery:Start / :StartDelta assign
-- a fresh one as soon as they begin fetching -- but every reader (AA.ReadSource
-- via Delivery:Source, and source_index.lua's ListSource / SourceIsDir) serves
-- Delivery.files ONLY when state == "ready". A merge in any other state would
-- report success for a rotation nothing can see, so it is refused instead:
--   "loading" -- delivery is in flight (fetching / decrypting); try again once
--                the engine is up.
--   "none"    -- no delivery on this install at all: a dev install reading
--                rotations from disk ("idle", never started), a failed delivery,
--                or no AA.Delivery. Marketplace rotations are not loadable here
--                by design (owner ruling 2026-11-12): verify them on a delivered
--                install.
function M:Status()
    local D = AA.Delivery
    if type(D) ~= "table" or type(D.files) ~= "table" then return "none" end
    if D.state == "ready" then return "ready" end
    if D.state == "fetching" or D.state == "decrypting" then return "loading" end
    return "none"
end

function M:Available()
    return self:Status() == "ready" and store() ~= nil
end

-- Merge `files` (rel path -> source) into Delivery.files, owned by `prefix`.
-- Returns true, or false when the store is not READY (see Status) -- nothing is
-- merged then.
function M:MergeFiles(prefix, files)
    if not self:Available() then return false end
    local D = store()
    for rel, src in pairs(files or {}) do
        D.files[rel] = src
        local o = self._owners[rel]
        if not o then o = {}; self._owners[rel] = o end
        o[prefix] = true
    end
    return true
end

-- Remove what `prefix` merged. Returns how many keys this call actually deleted
-- (shared keys still owned by another prefix are kept and not counted).
function M:Unload(prefix)
    local D = store()
    if not D then return 0 end
    local n = 0
    for rel, o in pairs(self._owners) do
        if o[prefix] then
            o[prefix] = nil
            if next(o) == nil then
                self._owners[rel] = nil
                D.files[rel] = nil
                n = n + 1
            end
        end
    end
    -- The loader's lazy-chunk cache, if this loader has one: a prefix we just
    -- emptied must not still read as fetched.
    if type(D._fetched) == "table" then D._fetched[prefix] = nil end
    return n
end

-- Does `prefix` own anything in the CURRENT Delivery.files? False after the
-- table was replaced, so a caller's "loaded" bookkeeping cannot outlive it.
-- Also false while the store is not ready: those keys are unreadable then.
function M:Owns(prefix)
    if not self:Available() then return false end
    for _, o in pairs(self._owners) do
        if o[prefix] then return true end
    end
    return false
end

AA.MemorySource = M
return M
