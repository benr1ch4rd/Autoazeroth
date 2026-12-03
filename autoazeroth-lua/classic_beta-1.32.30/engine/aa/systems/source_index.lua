-- aa/systems/source_index.lua -- enumerate delivered files, from the BUNDLE side.
--
-- === WHY THIS IS NOT IN aa/core/engine_delivery.lua ===
--
-- It was, and that was the bug. engine_delivery.lua is in pack_engine.LOADER_SET,
-- so it is baked into the shipped .nn and only changes when a NEW LOADER is
-- built and redistributed. The files that CALL these helpers -- rotations.lua,
-- script_manager.lua, rotation_prefs.lua -- are ordinary bundle files that
-- update on the next login.
--
-- Shipping engine 2.149.3 therefore put new callers on every client while the
-- provider stayed at whatever the installed loader had, and produced:
--
--     rotations.lua:72: attempt to call a nil value      (AA.ListSource)
--     script_manager.lua:98: attempt to call a nil value (AA.ListSource)
--
-- with AA.VERSION reading 2.149.2 -- the LOADER's version -- while the engine
-- around it was 2.149.3. That version split is normal and by design; the mistake
-- was putting a new API on the frozen side of it.
--
-- So the rule this file exists to enforce: ANYTHING THE BUNDLE CALLS MUST BE
-- DEFINED BY THE BUNDLE. The loader may define it too (a newer loader does), but
-- the bundle must never depend on that being true.
--
-- Loaded early by load_engine.lua, before any discovery runs. Defining these
-- unconditionally -- rather than only when absent -- means a client on ANY
-- loader ends up with the same implementation, instead of silently running two
-- different ones depending on install age.
local Host, AA = ...

-- Every delivered rel. A Daemonic loader since 2026-11-28 serves a LAZY store
-- (engine_delivery.lua lazyStore): Delivery.files is then a proxy whose own keys
-- are only marketplace merges, with the engine in D.plain (decrypted) and
-- D.pending (not yet). Walking D.files alone would list nothing until the
-- background pass finished. Older loaders have no D.lazy: D.files, as before.
-- A rel can come up twice; every caller dedupes or stops at the first hit.
local function eachDelivered(D, fn)
    for p in pairs(D.files) do if fn(p) then return true end end
    if D.lazy then
        for _, t in ipairs({ D.plain, D.pending }) do
            if type(t) == "table" then
                for p in pairs(t) do if fn(p) then return true end end
            end
        end
    end
    return false
end

-- Reads AA.Delivery.files DIRECTLY rather than calling Delivery:List, because
-- Delivery:List lives in the loader and an older loader does not have it. The
-- delivery TABLE and its .files are present on every loader that supports
-- delivery at all, so this is the widest thing that can be depended on.
local function deliveredChildren(dir)
    local D = AA.Delivery
    if not D or D.state ~= "ready" or type(D.files) ~= "table" then return nil end

    local rel = tostring(dir):gsub(("^" .. AA.ROOT), ""):gsub("/+$", "")
    local prefix = (rel == "") and "" or (rel .. "/")
    local seen, out = {}, {}
    eachDelivered(D, function(path)
        if path:sub(1, #prefix) == prefix then
            local rest = path:sub(#prefix + 1)
            local slash = rest:find("/", 1, true)
            local name = slash and rest:sub(1, slash - 1) or rest
            if name ~= "" and not seen[name] then
                seen[name] = true
                out[#out + 1] = name
            end
        end
    end)
    return out
end

-- UNION of disk and delivered, never either/or.
--
-- Both are real at once: the engine arrives over the wire and lives in memory,
-- while MARKETPLACE items are installed to disk. A dev deploy is all disk; a
-- customer install is nearly all delivered; a customer who has bought a rotation
-- is both. Preferring one source would hide the other in the case that matters.
--
-- Same basename shape as ListFiles("<dir>/*") -- callers already skip "." and
-- ".." -- so every existing call site keeps working unchanged.
function AA.ListSource(dir)
    local seen, out = {}, {}

    local ok, disk = pcall(ListFiles, tostring(dir) .. "/*")
    if ok and type(disk) == "table" then
        for i = 1, #disk do
            local name = tostring(disk[i])
            if name ~= "." and name ~= ".." and not seen[name] then
                seen[name] = true
                out[#out + 1] = name
            end
        end
    end

    local delivered = deliveredChildren(dir)
    if delivered then
        for i = 1, #delivered do
            local name = delivered[i]
            if not seen[name] then
                seen[name] = true
                out[#out + 1] = name
            end
        end
    end

    return out
end

-- Directory test across the same union. DirectoryExists knows only disk, so a
-- delivered sub-bundle folder would otherwise classify as "not a directory" and
-- be dropped from discovery.
function AA.SourceIsDir(path)
    local ok, isDir = pcall(function() return DirectoryExists(path) end)
    if ok and isDir then return true end

    local D = AA.Delivery
    if not D or D.state ~= "ready" or type(D.files) ~= "table" then return false end
    local rel = tostring(path):gsub(("^" .. AA.ROOT), ""):gsub("/+$", "")
    if rel == "" then return true end
    local prefix = rel .. "/"
    return eachDelivered(D, function(p) return p:sub(1, #prefix) == prefix end)
end

-- AA.ReadSource is defined HERE UNCONDITIONALLY, replacing the loader's copy,
-- by the same rule as ListSource above: the bundle defines what the bundle calls.
--
-- It used to be "only if absent", trusting the loader's copy in
-- engine_delivery.lua. MEASURED 2026-11-27 on the shipped Daemonic delta loader
-- (hash d323f9d3dac8cbb7): bundle_loader.py's delta wrapper is the one preload
-- chunk whose real body never receives the payload's native env, so
-- engine_delivery.lua ran in the client's real globals, where ReadFile is nil.
-- Its AA.ReadSource returned nil for every path and the engine loaded 0/181
-- modules, all "unreadable", while dmc.ReadFile read the same files fine. This
-- copy runs in the bundle's own chunk env, so it resolves ReadFile on any loader.
function AA.ReadSource(path)
    local D = AA.Delivery
    if D and D.state == "ready" and type(D.files) == "table" then
        local rel = tostring(path):gsub(("^" .. AA.ROOT), "")
        local src = D.files[rel]
        if src then return src end
    end
    local ok, disk = pcall(ReadFile, path)
    if ok and type(disk) == "string" and disk ~= "" then return disk end
    return nil
end

-- === SHOW THE VERSION THAT IS ACTUALLY RUNNING ===
--
-- AA.VERSION comes from boot.lua, which is baked into the .nn -- so it names the
-- LOADER, not the engine. A customer on an older loader sees "v2.149.2" in the
-- window and the log while running engine 2.149.4, reloads, and nothing changes,
-- because that number cannot change until they install a new loader. Reported as
-- "it downloads the new data but the version still shows .2".
--
-- The engine is what actually behaves, so that is what the UI should name. Safe
-- here: the main window is deferred until ENGINE_READY (bootstrap's
-- openWhenReady), so this runs before the label is ever drawn.
--
-- The loader version is KEPT, not discarded -- it is the first thing worth
-- knowing in a bug report, and it is what the coming loader self-update check
-- reasons about.
if AA.Delivery and AA.Delivery.state == "ready" and AA.Delivery.version then
    local delivered = tostring(AA.Delivery.version)
    if delivered ~= tostring(AA.VERSION) then
        AA.LOADER_VERSION = AA.VERSION
        AA.VERSION = delivered
        AA.Log:Info("Boot", "engine %s running on loader %s",
            delivered, tostring(AA.LOADER_VERSION))
    end
end

return true
