-- aa/systems/content_packs.lua -- AA.ContentPacks, the one content-pack format.
--
-- === WHAT A PACK IS ===
--
-- Data a FREE script consumes, sold separately from it (owner: Gatherer and Pet
-- Battles are free engines; only their content is sold). A pack is a folder:
--
--     aa/packs/<feeds>/<slug>/pack.json   { "slug", "feeds", "name", "flavours": [..],
--                                           "factions": [..] (optional) }
--     aa/packs/<feeds>/<slug>/...         whatever the consuming script reads
--
-- `feeds` names the script that reads it (gatherer, petbattle). The script asks
-- List(feeds) and gets back only packs this client may use; it never names a
-- pack's path itself. That is the rule tools/check_free_core.py enforces -- a
-- free file naming a sold folder would load a file a non-buyer does not have --
-- and it is also what makes a free user's experience simply "no pack content"
-- rather than an error.
--
-- === WHY AA.ListSource / AA.ReadSource ===
--
-- A pack can arrive two ways: installed to DISK by the marketplace on a
-- customer install, or sitting on disk in a dev checkout. Both enumerators are
-- the union of disk and delivered (aa/systems/source_index.lua), so the same
-- call finds a pack either way. A raw ListFiles/ReadFile would work in dev and
-- find nothing the moment anything arrived delivered -- the engine_host.lua
-- "179 modules unreadable" bug again.
local Host, AA = ...

local ContentPacks = {}
AA.ContentPacks = ContentPacks

local PACKS_DIR = "aa/packs/"

-- Same rule as script_manager.lua's flavourAllows, deliberately erring towards
-- SHOWING: no declared flavours = everywhere; an unrecognised client (Flavour
-- answers nil) = everywhere. A pack's flavours is a JSON array, not the comma
-- string a script header carries, so the shape differs but the decision does not.
local function flavourAllows(meta)
    local declared = meta and meta.flavours
    if type(declared) ~= "table" or #declared == 0 then return true end
    local F = AA.Flavour
    local okF, current = pcall(function() return F and F.Get and F:Get() end)
    if not okF or type(current) ~= "string" or current == "" then return true end
    current = current:lower()
    for i = 1, #declared do
        if tostring(declared[i]):lower() == current then return true end
    end
    return false
end

-- Optional "factions": ["Horde"] in pack.json: the pack is for that faction's
-- characters only (owner 2026-11-27: the Horde grinding routes must not load on
-- Alliance). Unlike flavours this errs towards HIDING: a faction-locked pack is
-- a promise that the other side never sees it, so an unreadable faction (nil,
-- "Neutral", a throw) is not a match. Not a final answer either -- List is asked
-- again every time a consumer lists, so a Horde character whose faction was not
-- readable yet gets the pack on the next ask. No declared factions = everyone.
local function factionAllows(meta)
    local declared = meta and meta.factions
    if type(declared) ~= "table" or #declared == 0 then return true end
    local okU, current = pcall(function()
        return UnitFactionGroup and (UnitFactionGroup("player"))
    end)
    if not okU or type(current) ~= "string" or current == "" then return false end
    current = current:lower()
    for i = 1, #declared do
        if tostring(declared[i]):lower() == current then return true end
    end
    return false
end

-- AA.Entitlements is the licence gate. An ABSENT module allows: the gate is a
-- later addition, and a build without it must keep listing what it always did.
-- A module that is present but throws denies -- an error there is not consent.
local function entitled(slug)
    local E = AA.Entitlements
    if type(E) ~= "table" or type(E.Allows) ~= "function" then return true end
    local ok, allowed = pcall(E.Allows, E, slug)
    return (ok and allowed) and true or false
end

-- LOUD, not silent. A pack reaches this client's disk only because its owner
-- bought it, so a pack dropped here is a paying customer's content vanishing
-- with no trace. Every reason a pack folder is skipped logs, naming the folder
-- -- except a `feeds` mismatch, which is a misfiled pack and not ours to report.
local function warn(fmt, ...)
    local L = AA.Log
    if L and L.Warn then pcall(L.Warn, L, "ContentPacks", fmt, ...) end
end

local warnedNoJson = false

-- The decoder every other system uses is Host.Utils.JSON (config.lua,
-- lists.lua, gear-codex/data.lua). A bare `json` global does not exist on the
-- live client, so this read "no json decoder" at boot and no pack.json was ever
-- read. Host.Utils.JSON first; the bare global stays as the fallback for a host
-- that has it. Resolved per call, not hoisted, so a late Host still counts.
--
-- ANY CONTAINER, NOT ONLY A TABLE. NilName's Host.Utils helpers live on the
-- unlocker handle and are userdata (engine_delivery.lua:12, measured for AES),
-- so a type(J) == "table" test rejected the very decoder config, lists and
-- entitlements use, and on NilName no pack was ever read (#107: empty Grinding
-- route list). Usable = its decode can be read and is not nil; readMeta calls
-- it under pcall, so a decode that is not callable is a logged skip, not a throw.
local function usable(J)
    if J == nil then return false end
    local ok, d = pcall(function() return J.decode end)
    return ok and d ~= nil
end
local function decoder()
    local J
    pcall(function() J = Host and Host.Utils and Host.Utils.JSON end)
    if usable(J) then return J end
    if usable(json) then return json end
    return nil
end

local function readMeta(dir)
    local json = decoder()
    if not json then
        -- Once per session: every pack folder hits this, and one line says it.
        if not warnedNoJson then
            warnedNoJson = true
            warn("no json decoder -- cannot read any pack.json (first: %s)", tostring(dir))
        end
        return nil
    end
    local path = dir .. "/pack.json"
    local okR, src = pcall(function() return AA.ReadSource and AA.ReadSource(path) end)
    if (not okR or type(src) ~= "string" or src == "") and AA.SecureFile and AA.SecureFile.Read then
        -- No plain pack.json: an encrypted pack.aa sibling (SecureFile) counts.
        local okS, t = pcall(AA.SecureFile.Read, path)
        if okS and type(t) == "table" then return t end
    end
    if not okR or type(src) ~= "string" or src == "" then
        warn("pack %s skipped: pack.json unreadable", tostring(dir))
        return nil
    end
    local ok, meta = pcall(json.decode, src)
    if not ok or type(meta) ~= "table" then
        warn("pack %s skipped: pack.json does not decode (%s)", tostring(dir),
            tostring(ok and type(meta) or meta))
        return nil
    end
    return meta
end

-- List(feeds) -> { { slug, dir, meta }, ... } sorted by slug.
--
-- dir is ABSOLUTE (AA.ROOT-prefixed, no trailing slash) so a consumer joins it
-- straight onto a filename for AA.ReadSource. A folder whose pack.json is
-- missing, unreadable, or claims a different `feeds` is skipped silently: a
-- misfiled pack is not this script's content.
function ContentPacks:List(feeds)
    local out = {}
    if type(feeds) ~= "string" or feeds == "" or not AA.ListSource then return out end
    local base = (AA.ROOT or "") .. PACKS_DIR .. feeds
    local ok, names = pcall(AA.ListSource, base)
    if not ok or type(names) ~= "table" then return out end
    for i = 1, #names do
        local name = tostring(names[i])
        if name ~= "." and name ~= ".." then
            local dir = base .. "/" .. name
            local meta = readMeta(dir)
            if meta and meta.feeds == feeds then
                if type(meta.slug) ~= "string" or meta.slug == "" then
                    warn("pack %s skipped: pack.json has no string slug", tostring(dir))
                elseif flavourAllows(meta) and factionAllows(meta) and entitled(meta.slug) then
                    out[#out + 1] = { slug = meta.slug, dir = dir, meta = meta }
                end
            end
        end
    end
    table.sort(out, function(a, b) return a.slug < b.slug end)
    return out
end

return ContentPacks
