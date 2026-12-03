-- aa/ui/panels/rotations.lua
-- Rotation picker, laid out like V1's gui/panels/rotations.lua:
--
--   [ Rotations ]                                          [Refresh]
--   ----------------------------------------------------------------
--   [ Filter rotations... ]        [ class dd ]  [ spec dd ]
--   +------------------------------------------------------------+
--   | (icon) advanced  rogue / outlaw          6 files   [Load]  |
--   | (icon) advanced  shaman / restoration   11 files   [Load]  |
--   +------------------------------------------------------------+
--
-- Class/spec dropdowns come from AA.RotationFilter, which reads the CLIENT'S own
-- class/spec tables rather than a list we maintain -- it picks up Devourer,
-- Midnight's third Demon Hunter spec, with no change here.
--
-- TIER IS NOT A VISIBLE CONTROL (owner, 2026-07-29). Both tiers are searched and
-- listed together, with the tier shown per row. The filter stays in the code --
-- self._tiers -- so it can be exposed again without restructuring anything.
--
-- Each row carries V1's star (auto-load, single-select) and heart (favourite,
-- multi-select) immediately right of the name, same 14px controls from
-- aa/ui/row_controls.lua and same tier sort: auto-load first, then favourites,
-- then everything else. State lives in AA.RotationPrefs, i.e. per character.
local Host, AA = ...

local Theme = AA.Theme
local c = Theme.c

-- Both tiers on by default. Set HERE rather than in Create so _discover() is
-- callable before the panel has ever been shown -- Create only runs the first
-- time the tab is opened, and auto-resume/agent probes can both arrive earlier.
local Rotations = { name = "Rotations", _rows = {}, _tiers = { "advanced", "basic", "generated" } }

-- === CONTENT FILTER (owner, 2026-08-22: "we can replace the type filter with
-- PvP, PvE, Raid") ========================================================
--
-- Replaces the old tier filter. Tier said where a bundle came from; content
-- says what it is FOR, which is what someone browsing actually wants.
--
-- MEASURED BEFORE WRITING: only 1 of 38 advanced bundles and 0 of 40 basic ones
-- declare `content` in their manifest. All 102 generated ones do. A filter
-- keyed purely on the declared field would therefore hide every vendored engine
-- rotation, which is most of the list. So undeclared bundles are INFERRED, and
-- the inference only claims what the data can support:
--
--   PvP   declared pvp, else the existing entry.pvp rule (an advanced bundle is
--         PvP unless its manifest opts out with `"pvp": false`)
--   PvE   declared pve/mplus/raid, else true -- every rotation functions in PvE,
--         so hiding one here would be the wrong kind of confident
--   Raid   declared raid ONLY. Nothing infers raid: a rotation that happens to
--         work in a dungeon is not evidence it was tuned for a raid, and
--         guessing would put bundles under a heading their author never claimed
--
-- The consequence is visible and intended: Raid looks sparse until manifests
-- declare it. That is the honest state, and it is what makes the gap fixable
-- rather than invisible.
-- The PvP flag that drives the PvP badge. DECLARED CONTENT WINS: a bundle that
-- lists its content types is PvP iff "pvp" is among them -- so an M+/Raid split
-- bundle (content = {"mplus"} / {"raid"}) no longer inherits a spurious PvP badge
-- from the advanced-tier default. Only an UNDECLARED advanced bundle falls back
-- to the old rule ("PvP unless the manifest opts out with pvp:false").
local function inferPvP(tier, meta)
    if tier ~= "advanced" then return false end
    local c = meta.content
    if type(c) == "table" and #c > 0 then
        for _, k in ipairs(c) do
            if type(k) == "string" and k:lower() == "pvp" then return true end
        end
        return false
    end
    return meta.pvp ~= false
end

-- === A ROTATION IS FOR ONE GAME ========================================
--
-- Owner, on a Classic client listing 167 retail rotations: "i dont want to be
-- showing retail rotations on classic, bit pointlress".
--
-- It is worse than pointless. Every one of those bundles is built on retail
-- spell ids and a retail spec model, so loading one on 1.60 fails in ways that
-- look like the BOT being broken rather than the rotation being wrong for the
-- client.
--
-- THE RULE, and it is symmetric:
--
--   a bundle DECLARING a flavour   shows ONLY on that flavour
--   a bundle declaring NOTHING     shows ONLY on retail
--
-- The second half matters as much as the first. Every existing bundle predates
-- this field, so "undeclared" has to keep meaning retail -- which is what all
-- 270 of them are -- and that also keeps Classic bundles out of the retail list
-- without touching a single retail manifest.
--
-- UNKNOWN FLAVOUR COUNTS AS RETAIL, deliberately. AA.Flavour returns nil on a
-- client it does not recognise, and there the retail list is the only one that
-- has ever worked. Hiding everything instead would turn an unrecognised build
-- into a bot with no rotations at all.
local function matchesFlavour(meta)
    local declared = meta and meta.flavour
    local F = AA.Flavour
    local current = (F and F.Get and F:Get()) or "retail"
    if type(declared) ~= "string" or declared == "" then
        return current == "retail"
    end
    return declared == current
end

-- ENTITLEMENT: list a bundle only when it is free, owned, or (dev/unlisted)
-- this session is an admin. AA.Entitlements answers "unknown" as yes for sold
-- code, and no module at all is likewise a question, not a no. LIST only:
-- a rotation already loaded is never unloaded by this (revocation waits for
-- the next check). Entitlements fires ROTATION_LIST_CHANGED when the owned set
-- changes, which re-runs this list.
--
-- The path and reason live in AA.Entitlements:AllowsRotation (one spelling for
-- every gate).
local function rotationEntitled(tier, class, spec, bundle)
    local Ent = AA.Entitlements
    if not (Ent and Ent.AllowsRotation) then return true end
    return (Ent:AllowsRotation(tier, class, spec, bundle))
end

-- Does this client's spec list describe REAL specs, i.e. can a spec name be
-- trusted as the folder vocabulary?
--
-- Only on retail. Classic has no specialisations at all, and the client answers
-- the question anyway with one pseudo-spec per class carrying the CLASS name
-- (measured 2026-09-21, classic_beta 1.60.1.69913: all 8 classes, specs=1,
-- specName == className). Deriving a folder from that yields
-- advanced/warlock/warlock/, which does not exist and never will -- the Classic
-- bundles sit in content folders such as `leveling`.
--
-- UNKNOWN COUNTS AS RETAIL, deliberately and for the same reason as
-- matchesFlavour: on an unrecognised client the retail path is the only one that
-- has ever worked, and a wrong guess here empties the panel completely.
local function clientSpecsAreReal()
    local F = AA.Flavour
    local current = (F and F.Get and F:Get()) or "retail"
    return current == "retail"
end

local function matchesContent(entry, want)
    if not want then return true end

    local c = entry.content
    if type(c) == "table" and #c > 0 then
        local has = {}
        for _, k in ipairs(c) do
            if type(k) == "string" then has[k:lower()] = true end
        end
        -- The vocabulary is pvp / mplus / raid / basic / forever / solar  (RowControls.CONTENT_ORDER).
        -- Each is an exact match: a filter names one kind of content and only a
        -- bundle that DECLARES it qualifies.
        if want == "pvp"   then return has.pvp   == true end
        if want == "mplus" then return has.mplus == true end
        if want == "raid"  then return has.raid  == true end
        if want == "basic" then return has.basic == true end
        if want == "solar" then return has.solar == true end
        if want == "forever" then return has.forever == true end
        -- LEGACY UMBRELLA. "pve" was the filter key before the vocabulary split
        -- into mplus/raid/basic, and it is not a chip kind. Kept so a saved
        -- filter value, or a manifest still declaring "pve", resolves to
        -- something sensible instead of silently matching everything.
        if want == "pve" then
            return (has.pve or has.mplus or has.raid) == true
        end
        return true
    end

    -- Undeclared -- infer, never hide on a guess.
    if want == "pvp"   then return entry.pvp == true end
    if want == "raid"  then return false end
    if want == "mplus" then return false end
    if want == "basic" then return false end
    if want == "solar" then return false end
    if want == "forever" then return false end
    return true   -- pve umbrella / no filter
end

local ROTATION_ROOT = AA.ROOT .. "aa/rotations"
-- 26 -> 34 (owner, 2026-08-21). The content-type badges render at 32px --
-- the faction assault banners are 64x64 atlases reduced to 32, and the
-- dungeon/raid textures are natively 32x32 -- which does not fit a 26px row.
-- Raising the row is the honest fix; shrinking the art to 14 to avoid it
-- would quietly ignore the size that was asked for.
-- 40, not 34: the row carries a second line now (the build name under the
-- spec). Owner 2026-08-22.
local ROW_H = 40

-- The client's classFile ("DEATHKNIGHT") to the folder name on disk
-- ("death_knight"). Only the two compound names differ; every other class is a
-- straight lowercase, so this holds two entries rather than thirteen.
local CLASS_FOLDER = { DEATHKNIGHT = "death_knight", DEMONHUNTER = "demon_hunter" }

local function classFolder(classFile)
    if not classFile or classFile == "ALL" then return nil end
    return CLASS_FOLDER[classFile] or classFile:lower()
end

-- "Beast Mastery" -> "beast_mastery", matching tools/make_rotation_skeleton.py.
local function specFolder(specName)
    if not specName or specName == "ALL" then return nil end
    return (specName:lower():gsub("[^%w]+", "_"):gsub("^_+", ""):gsub("_+$", ""))
end

-- (prettify() lived here and turned "advanced" into "Advanced" for the row's
-- meta text. The tier gem replaced it, and on 2026-08-22 the gem was removed
-- too -- the tier is an implementation detail of where a bundle came from, not
-- something anyone picks a rotation by. The build NAME on the row's second line
-- is what separates a vendored engine rotation from one of ours. entry.tier is
-- still carried and still drives the search filter; nothing renders it.)

-- A rotation is a FOLDER of .lua files -- engine bundles ship as several loaded
-- together (Outlaw is 6).
--
-- `bundle` is OPTIONAL, for a spec folder holding SEVERAL bundles as
-- sub-directories (each one its own 4-segment slug). Absent/nil reads the
-- spec folder's own .lua files directly, exactly as before.
local function bundleFiles(tier, class, spec, bundle)
    local dir = bundle
        and ("%s/%s/%s/%s/%s"):format(ROTATION_ROOT, tier, class, spec, bundle)
        or ("%s/%s/%s/%s"):format(ROTATION_ROOT, tier, class, spec)
    local files = {}
    -- AA.ListSource, NOT ListFiles: on a delivered install the rotations are in
    -- memory and there is no folder on disk to scan, so the raw native returns
    -- nothing and the panel comes up empty. See aa/core/engine_delivery.lua.
    -- Same basename shape as ListFiles, so the filter below is unchanged.
    local res = AA.ListSource(dir)
    if type(res) == "table" then
        for i = 1, #res do
            local f = tostring(res[i])
            if f:sub(-4) == ".lua" then files[#files + 1] = f end
        end
    end
    return files
end

-- The sub-bundle DIRECTORIES immediately inside a spec folder, if any.
--
-- Confirmed live (do not re-probe): ListFiles("<dir>/*") returns basenames
-- INCLUDING sub-directory names, plus "." and "..". ListDirectories exists but
-- returned 0 entries for a real directory, so it is not trustworthy here --
-- classification instead asks DirectoryExists about each non-.lua entry.
local function subBundles(tier, class, spec)
    local dir = ("%s/%s/%s/%s"):format(ROTATION_ROOT, tier, class, spec)
    local out = {}
    -- Delivered-aware on both halves: enumerate through AA.ListSource, and
    -- classify through AA.SourceIsDir -- DirectoryExists alone knows only disk,
    -- so on a delivered install every sub-bundle folder looked like a non-dir
    -- and was dropped.
    local res = AA.ListSource(dir)
    if type(res) == "table" then
        for i = 1, #res do
            local name = tostring(res[i])
            if name ~= "." and name ~= ".." and name:sub(-4) ~= ".lua" then
                if AA.SourceIsDir(dir .. "/" .. name) then out[#out + 1] = name end
            end
        end
    end
    return out
end

-- Every bundle a spec folder holds. A spec folder may contain loose .lua
-- files (one bundle, 3-segment slug), sub-directories (one bundle each,
-- 4-segment slug), or both at once -- in which case the loose files are ONE
-- bundle AND each sub-directory is another, not an error.
-- The spec folders that EXIST ON DISK for a class.
--
-- WHY THIS IS NEEDED. _discover walks the CLIENT'S spec list
-- (`for _, sp in ipairs(cls.specs)`), which is correct on retail and produces
-- NOTHING on Classic:
--
--     MEASURED on Classic Beta 1.60.1.69913 --
--       ROGUE   specs=0
--       WARLOCK specs=0
--
-- 1.60 has no specialisations at all, so every class reports an empty list and
-- the loop body never runs. No rotation could be discovered for any class, no
-- matter what the folder was called -- which is exactly what the owner saw:
-- "nope, none loading".
--
-- So when the client offers no specs, fall back to what is on disk. Same
-- listing idiom as subBundles (AA.ListSource + AA.SourceIsDir), which is
-- delivered-aware -- DirectoryExists alone knows only disk and would drop every
-- folder on a delivered install.
-- A folder name as a label: "leveling" -> "Leveling", "beast_mastery" ->
-- "Beast Mastery". Only used on the disk fallback, where there is no client
-- spec object to take a display name from.
local function prettySpecFolder(folder)
    if type(folder) ~= "string" or folder == "" then return "?" end
    local out = folder:gsub("_", " ")
    out = out:gsub("(%a)([%w]*)", function(a, b) return a:upper() .. b end)
    return out
end

local function specFolders(tier, class)
    local dir = ("%s/%s/%s"):format(ROTATION_ROOT, tier, class)
    local out = {}
    local res = AA.ListSource(dir)
    if type(res) == "table" then
        for i = 1, #res do
            local name = tostring(res[i])
            if name ~= "." and name ~= ".." and name:sub(-4) ~= ".lua" then
                if AA.SourceIsDir(dir .. "/" .. name) then out[#out + 1] = name end
            end
        end
    end
    return out
end

local function specBundles(tier, class, spec)
    local out = {}
    local direct = bundleFiles(tier, class, spec)
    if #direct > 0 then
        out[#out + 1] = { bundle = nil, files = direct }
    end
    local subs = subBundles(tier, class, spec)
    for i = 1, #subs do
        local files = bundleFiles(tier, class, spec, subs[i])
        if #files > 0 then
            out[#out + 1] = { bundle = subs[i], files = files }
        end
    end
    return out
end

-- Optional per-bundle manifest: rotation.json alongside the .lua files.
--
--     { "name": "Example Restoration", "author": "Example", "version": "1.3.3" }
--
-- An engine bundle carries no metadata of its own -- the only trace is a print
-- inside the actor ("Example Restoration Loaded!", "Version: 1.3.3"). Scraping
-- that would be guessing at string literals inside a rotation, so the facts get
-- recorded once, as data, in a file the panel reads. Absent or unparseable
-- means the row simply shows no author/version, never a fabricated one.
local manifestCache = {}

-- Drop every memoised manifest so the next read comes from disk.
--
-- WHY (2.187.43, measured): the cache above is keyed per bundle and, until now,
-- nothing ever cleared it -- so a manifest was read ONCE per session and never
-- again. _discover() re-scans the DIRECTORY listing every time, so a newly
-- deployed bundle FOLDER did appear on Refresh; but everything the row shows
-- that comes from rotation.json -- display name, content chips, author, version,
-- load_order -- was frozen at whatever was on disk when the panel first looked.
-- Deploying an edited rotation.json and pressing Refresh therefore changed
-- nothing, with no error, and the only way to see the new value was a /reload.
-- Measured live: manifest on disk had "mplus", RowControls.CONTENT_ORDER already
-- contained "mplus", and the M+ chip still did not render.
--
-- Called ONLY from the Refresh button, deliberately. _populate() also runs on
-- every filter keystroke, every ROTATION_PREFS_CHANGED and every panel show;
-- clearing there would re-decode ~80 JSON files for a filter change. Refresh is
-- the one gesture that means "go look at the disk again", so it is the one that
-- pays the cost.
local function invalidateManifests()
    manifestCache = {}
end

-- The seller the site credits when this bundle is a marketplace rotation,
-- else nil (vendored, engine-shipped and our own listings keep rotation.json).
local function marketAuthor(tier, class, spec, bundle)
    if tier ~= "advanced" or not bundle then return nil end
    local SM = AA.ScriptManager
    if not (SM and SM.MarketAuthorFor) then return nil end
    local ok, who = pcall(SM.MarketAuthorFor, SM,
        ("aa/rotations/%s/%s/%s/%s/"):format(tier, class, spec, bundle))   -- no AA.ROOT: rotationPrefix() has none
    return ok and type(who) == "string" and who ~= "" and who or nil
end

local function bundleManifest(tier, class, spec, bundle)
    local key = bundle
        and ("%s/%s/%s/%s"):format(tier, class, spec, bundle)
        or ("%s/%s/%s"):format(tier, class, spec)
    local hit = manifestCache[key]
    if hit ~= nil then return hit end

    local out = {}
    local json = Host and Host.Utils and Host.Utils.JSON
    local path = ("%s/%s/rotation.json"):format(ROTATION_ROOT, key)
    -- No FileExists gate: it only knows disk, so on a delivered install it said
    -- "no rotation.json" for every bundle and the panel fell back to defaults --
    -- losing the display name and the load_order. AA.ReadSource returning nil IS
    -- the not-present answer, across both sources.
    if json then
        local raw = AA.ReadSource(path)
        if type(raw) == "string" and raw ~= "" then
            local okDec, decoded = pcall(json.decode, raw)
            if okDec and type(decoded) == "table" then out = decoded end
        end
        if next(out) == nil and AA.SecureFile and AA.SecureFile.Read then
            -- Encrypted rotation.aa sibling when there is no plain file.
            local okS, t = pcall(AA.SecureFile.Read, path)
            if okS and type(t) == "table" then out = t end
        end
    end
    manifestCache[key] = out
    return out
end

-- MARKETPLACE ROTATIONS NOT LOADED YET. Since 2026-11-12 a marketplace rotation
-- is not on disk and not in memory until it is selected
-- (docs/superpowers/specs/2026-11-12-marketplace-memory-delivery-design.md), so
-- the scan above cannot see it -- and a rotation that cannot be listed cannot be
-- selected. These rows come from the listing ScriptManager's Fetch recorded
-- (metadata only). Once loaded, the scan above finds the bundle in memory under
-- the same slug and that row wins (the slug check below), with its real
-- rotation.json. Content is UNKNOWN until then, so no badges are claimed and a
-- content filter hides these rows rather than guess.
function Rotations:_addMarketRows(found, classes, wantClass, wantSpec, text, wantContent)
    local SM = AA.ScriptManager
    if not (SM and SM.GetAvailableRotations) then return end
    local wantsAdvanced = false
    for ti = 1, #self._tiers do
        if self._tiers[ti] == "advanced" then wantsAdvanced = true end
    end
    if not wantsAdvanced or wantContent then return end
    local have = {}
    for i = 1, #found do have[found[i].slug] = true end
    local okA, avail = pcall(function() return SM:GetAvailableRotations() end)
    if not okA or type(avail) ~= "table" then return end
    for ms, item in pairs(avail) do
        local cf, sf = item.wowClass, item.wowSpec
        local slug = AA.RotationPrefs:Slug("advanced", cf, sf, ms)
        if not have[slug] and (not wantClass or wantClass == cf)
                and (not wantSpec or wantSpec == sf)
                and rotationEntitled("advanced", cf, sf, ms) then
            for _, cls in ipairs(classes) do
                if classFolder(cls.classFile) == cf then
                    local sp
                    if clientSpecsAreReal() then
                        for _, s in ipairs(cls.specs or {}) do
                            if specFolder(s.specName) == sf then sp = s end
                        end
                    end
                    -- Retail lists only real specs of the class, like the scan.
                    if sp or not clientSpecsAreReal() then
                        local spLabel = sp and sp.specName or prettySpecFolder(sf)
                        local label = ("%s %s"):format(cls.className, spLabel)
                        local hay = (label .. " advanced " .. tostring(item.author or "") .. " "
                            .. ms .. " " .. tostring(item.name or "")):lower()
                        if text == "" or hay:find(text, 1, true) then
                            found[#found + 1] = {
                                tier = "advanced", class = cf, spec = sf, bundle = ms,
                                slug = slug, className = cls.className, specName = spLabel,
                                bundleName = (item.name and item.name ~= "") and item.name or ms,
                                color = (sp and sp.color) or cls.color,
                                specIcon = sp and sp.specIcon,
                                classCoords = cls.classCoords,
                                files = 0, author = item.author, version = item.version,
                                pvp = false, sbr = false, kind = "advanced",
                                market = true,
                            }
                            have[slug] = true
                        end
                    end
                end
            end
        end
    end
end

-- Every bundle on disk that passes the current class/spec/text filter, across
-- both tiers.
function Rotations:_discover()
    local RF = AA.RotationFilter
    local classes = RF:Data()
    local wantClass = classFolder(self._classFilter)
    local wantSpec = specFolder(self._specFilter)
    local text = (self._filterText or ""):lower()
    -- Content, not tier. See matchesContent above.
    local wantContent = self._typeFilter
    if wantContent == "ALL" then wantContent = nil end

    local found = {}
    for ti = 1, #self._tiers do
        local tier = self._tiers[ti]
        for _, cls in ipairs(classes) do
            local cf = classFolder(cls.classFile)
            if not wantClass or wantClass == cf then
                -- SPEC LIST, OR THE DISK WHEN THE CLIENT HAS NO REAL SPECS.
                --
                -- Retail: the client's own specs, exactly as before -- the
                -- folder name is derived from the spec name so a typo'd folder
                -- stays invisible, which is the point.
                --
                -- Classic: fall back to the folders on disk. The trade is
                -- deliberate and only applies where there is no spec list to
                -- check against: on Classic a stray folder WILL be listed,
                -- whereas on retail it still cannot be.
                --
                -- THE FOREVER CLASS ROSTER IS NINE (owner, 2026-09-24):
                --     warrior, paladin, hunter, rogue, priest,
                --     shaman, mage, warlock, druid
                -- Death Knight, Demon Hunter, Monk and Evoker do not exist in
                -- WoW Forever (classic_beta) at all. Worth stating once, because
                -- "this class has no rotation" means two different things: for
                -- paladin, druid and shaman it is a GAP to fill; for the other
                -- four there is nothing to fill and never will be.
                --
                -- NOTHING DERIVES A CLASS LIST FROM THIS COMMENT. The panel
                -- reads the client's own roster through RF:Data() and the
                -- prefetch reads UnitClass, both of which stay right on their
                -- own as the roster changes. This is a note for the reader, not
                -- a source of truth to hardcode against.
                --
                -- !! CORRECTED 2026-09-21. This used to key the fallback on
                -- `#cls.specs == 0`, on the measured claim that Classic reports
                -- "specs=0 for every class". THAT IS NO LONGER TRUE. Measured
                -- live on classic_beta 1.60.1.69913 (MARKER=WLSPEC13): every
                -- class in that capture reported exactly ONE spec, whose
                -- specName is the CLASS NAME --
                --     Warlock specs=1 [Warlock]   Mage specs=1 [Mage]  ...
                -- so `#cls.specs > 0` held, the disk branch became dead code,
                -- and the panel looked for advanced/warlock/WARLOCK/ while the
                -- bundles actually live in advanced/warlock/leveling/. The list
                -- came up EMPTY on Classic -- 0 rows for every class, with the
                -- files present and correct on disk.
                --
                -- A pseudo-spec named after its own class is not a spec list, so
                -- the flavour decides this now rather than the count. UNKNOWN
                -- COUNTS AS RETAIL, matching matchesFlavour above: on a client we
                -- do not recognise, the retail path is the only one that has ever
                -- worked.
                --
                -- Each entry carries the FOLDER and, where there is one, the
                -- client's spec object -- the body below needs specName, color
                -- and specIcon off it for the row. On the disk fallback there
                -- is no spec object, so those are derived or left nil and the
                -- row renders without a spec icon rather than not at all.
                local specList = {}
                if clientSpecsAreReal() and cls.specs and #cls.specs > 0 then
                    for _, sp in ipairs(cls.specs) do
                        specList[#specList + 1] = { folder = specFolder(sp.specName), spec = sp }
                    end
                else
                    for _, folder in ipairs(specFolders(tier, cf)) do
                        specList[#specList + 1] = { folder = folder, spec = nil }
                    end
                end
                for _, item in ipairs(specList) do
                    local sf, sp = item.folder, item.spec
                    local spLabel = sp and sp.specName or prettySpecFolder(sf)
                    if not wantSpec or wantSpec == sf then
                        -- One entry per bundle the spec folder holds: the
                        -- loose .lua files (if any) as one, plus one per
                        -- sub-directory. Both at once is not an error -- see
                        -- specBundles.
                        local bundles = specBundles(tier, cf, sf)
                        for bi = 1, #bundles do
                            local b = bundles[bi]
                            local files = b.files
                            local meta = bundleManifest(tier, cf, sf, b.bundle)
                            local label = ("%s %s"):format(cls.className, spLabel)
                            -- Searching for an author should find
                            -- all rotations by that author.
                            local hay = (label .. " " .. tier .. " "
                                .. tostring(meta.author or "") .. " "
                                .. tostring(b.bundle or "")):lower()
                            -- `kind` is still computed: the row's own
                            -- identity uses it, and the search haystack should
                            -- still match on it even though no badge renders it.
                            local kind = (meta.sbr == true) and "single_button" or tier
                            local contentOK = matchesContent({
                                content = meta.content,
                                pvp = inferPvP(tier, meta),
                            }, wantContent)
                            -- WRONG GAME: not listed at all. Folded into
                            -- this guard because Lua 5.1 has no `goto` to
                            -- jump out of the loop body with.
                            if contentOK and matchesFlavour(meta)
                                and (text == "" or hay:find(text, 1, true))
                                and rotationEntitled(tier, cf, sf, b.bundle) then
                                -- Disambiguation for a spec holding several
                                -- bundles (owner, 2026-08-06): the manifest
                                -- `name` when present -- every bundle has one
                                -- -- else the bundle folder segment. No new
                                -- manifest field invented for this.
                                -- A TOP-LEVEL bundle (b.bundle nil) shows its
                                -- manifest name too. It used to get nil, so
                                -- Storm Restoration (advanced/shaman/restoration,
                                -- no subfolder) was a bare "Restoration Shaman"
                                -- row the owner could not find (2026-10-30).
                                local bundleName = (meta.name and meta.name ~= "" and meta.name)
                                    or b.bundle
                                    or nil
                                found[#found + 1] = {
                                    tier = tier, class = cf, spec = sf, bundle = b.bundle,
                                    slug = AA.RotationPrefs:Slug(tier, cf, sf, b.bundle),
                                    className = cls.className, specName = spLabel,
                                    bundleName = bundleName,
                                    -- FALL BACK TO THE CLASS, not to nothing.
                                    --
                                    -- `sp` is nil on every Classic row: there are
                                    -- no real specs, so the disk-fallback branch
                                    -- above builds specList with spec = nil. That
                                    -- left colour AND icon nil, and the row drew
                                    -- with no class icon at all (owner, 2026-09-22:
                                    -- "warlock rotation isn't showing the warlock
                                    -- icon next to it").
                                    --
                                    -- The class always knows both. Measured live on
                                    -- classic_beta: CLASS_ICON_TCOORDS.WARLOCK is
                                    -- present and RotationFilter already carries
                                    -- classCoords + color on the class entry -- the
                                    -- row simply never received them. A spec icon
                                    -- still wins where one exists, so retail is
                                    -- unchanged.
                                    color = (sp and sp.color) or cls.color,
                                    specIcon = sp and sp.specIcon,
                                    classCoords = cls.classCoords,
                                    files = #files,
                                    -- A marketplace rotation credits its SELLER
                                    -- (site listing) over its rotation.json, which
                                    -- still says "AA" when built from our template.
                                    author = marketAuthor(tier, cf, sf, b.bundle) or meta.author,
                                    version = meta.version,
                                    -- Which release this bundle was
                                    -- vendored from. ADVANCED ONLY: a Single
                                    -- Button helper casts what
                                    -- C_AssistedCombat recommends, so it has
                                    -- no season of its own and labelling it
                                    -- would be a claim the file cannot back.
                                    season = (tier == "advanced" or tier == "generated") and meta.season or nil,
                                    -- advanced => PvP unless the bundle says
                                    -- otherwise. `meta.pvp == false` is the
                                    -- opt-out; absent means "not stated", which
                                    -- for an advanced bundle means PvP.
                                    pvp = inferPvP(tier, meta),
                                    -- Single Button Rotation Helper. The
                                    -- manifest marker, not a name match -- the
                                    -- display name is user-facing text and will
                                    -- eventually be translated or edited.
                                    sbr = (meta.sbr == true),
                                    -- CONTENT TYPES the bundle declares, as a
                                    -- list: { "pvp", "mplus", "raid", "pve" }.
                                    -- Passed straight through from the manifest
                                    -- and NOT inferred -- the existing `pvp`
                                    -- flag above is inferred from tier, which
                                    -- works for the vendored corpus but would
                                    -- be a guess for anything else. A bundle
                                    -- that does not say gets no content badges
                                    -- rather than a wrong one.
                                    content = meta.content,
                                    -- KIND, not tier: what the row calls
                                    -- itself and what the Type filter matches.
                                    -- An SBR sits in the basic TIER but is its
                                    -- own kind.
                                    kind = (meta.sbr == true) and "single_button" or tier,
                                }
                            end
                        end
                    end
                end
            end
        end
    end
    self:_addMarketRows(found, classes, wantClass, wantSpec, text, wantContent)
    -- Tier-sort: auto-load (0) -> favourite (1) -> normal (2), preserving the
    -- existing class/spec order as the tiebreak. V1 sorted within its PvE/PvP
    -- groups; V2 has no such grouping yet, so it sorts the one list.
    AA.RotationPrefs.SortByTier(found, function(item)
        return AA.RotationPrefs:Tier(item.slug)
    end)
    return found
end

function Rotations:Create(parent)
    local RF = AA.RotationFilter

    -- A plain frame, not a scroll frame: the header and filter row stay fixed
    -- and only the list scrolls. Matches V1's layout.
    local f = CreateFrame("Frame", nil, parent)
    f:SetAllPoints(parent)
    self.frame = f

    -- ===== Header row =====
    local header = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(header, 12, "gold")
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -8)
    header:SetText("Rotations")
    self._header = header

    local refreshBtn = Theme:CreateButton(f, "Refresh", 60, 18)
    refreshBtn:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -9)
    refreshBtn._label:SetFont(Theme.FONT, 9, "")
    -- Refresh means "re-read the disk", so drop the manifest memo first --
    -- otherwise this only ever re-scanned folder names and every rotation.json
    -- value stayed frozen at session start. See invalidateManifests().
    -- It also asks the marketplace for rotations the account is entitled to
    -- (a community rotation lands on disk under aa/rotations), then re-reads.
    local fetching = false
    refreshBtn:SetScript("OnClick", function()
        invalidateManifests()
        Rotations:_populate()
        if fetching or not (AA.ScriptManager and AA.ScriptManager.Fetch) then return end
        fetching = true
        refreshBtn:SetLabel("...")
        AA.ScriptManager:Fetch(function()
            fetching = false
            refreshBtn:SetLabel("Refresh")
            invalidateManifests()
            Rotations:_populate()
        end)
    end)

    local div = Theme:CreateDivider(f)
    div:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -28)
    div:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, -28)

    -- ===== Filter row: [fuzzy] [type dd] [class dd] [spec dd] =====
    --
    -- The third dropdown filters on CONTENT (PvP / PvE / Raid), not tier --
    -- owner 2026-08-22, alongside removing the tier gems from the rows. What a
    -- rotation is FOR is what someone browsing wants; where it came from is an
    -- implementation detail. See matchesContent at the top of this file for how
    -- undeclared bundles are handled, which is most of the vendored ones.
    local filterY = -36
    local specDD = RF:CreateIconDropdown(f, 112, 20)
    specDD:SetPoint("TOPRIGHT", f, "TOPRIGHT", -12, filterY)
    local classDD = RF:CreateIconDropdown(f, 112, 20)
    classDD:SetPoint("TOPRIGHT", specDD, "TOPLEFT", -6, 0)
    local typeDD = RF:CreateIconDropdown(f, 112, 20)
    typeDD:SetPoint("TOPRIGHT", classDD, "TOPLEFT", -6, 0)

    local search = Theme:CreateInput(f, 100, 20)
    search:SetPoint("TOPLEFT", f, "TOPLEFT", 12, filterY)
    search:SetPoint("RIGHT", typeDD, "LEFT", -6, 0)
    search:SetMaxLetters(40)
    local searchHint = search:CreateFontString(nil, "OVERLAY")
    searchHint:SetFont(Theme.FONT, 10, "")
    searchHint:SetPoint("LEFT", 8, 0)
    searchHint:SetText("Filter rotations...")
    searchHint:SetTextColor(c("text_dim"))
    search:SetScript("OnTextChanged", function(box)
        local t = box:GetText() or ""
        if t ~= "" then searchHint:Hide() else searchHint:Show() end
        Rotations._filterText = t
        Rotations:_populate()
    end)
    search:SetScript("OnEscapePressed", function(box) box:SetText(""); box:ClearFocus() end)
    self._search, self._classDD, self._specDD = search, classDD, specDD
    self._typeDD = typeDD

    classDD:SetOnChange(function(key)
        Rotations._classFilter = key
        Rotations._specFilter = "ALL"
        Rotations._specDD:SetOptions(RF:SpecOptions(key))
        Rotations._specDD:SetValue("ALL")
        Rotations:_populate()
    end)
    specDD:SetOnChange(function(key)
        Rotations._specFilter = key
        Rotations:_populate()
    end)

    -- Colours match the tier gem so the dropdown and the row agree at a glance.
    typeDD:SetOnChange(function(key)
        Rotations._typeFilter = key
        Rotations:_populate()
    end)
    -- CONTENT, not tier. Colours match the content badges on the rows so the
    -- filter and the chips read as the same vocabulary.
    typeDD:SetOptions({
        { key = "ALL",   text = "All Content" },
        { key = "pvp",   text = "PvP",   color = { 0.90, 0.30, 0.30 } },
        { key = "mplus", text = "M+",    color = { 0.40, 0.75, 0.45 } },
        { key = "raid",  text = "Raid",  color = { 0.85, 0.65, 0.25 } },
        { key = "basic", text = "Basic", color = { 0.60, 0.60, 0.65 } },
        { key = "solar", text = "Solar", color = { 0.95, 0.80, 0.35 } },
    })
    self._typeFilter = "ALL"
    typeDD:SetValue("ALL")

    -- Default to the player's own class, which is nearly always what is wanted.
    self._classFilter = RF:PlayerClassFile() or "ALL"
    self._specFilter = "ALL"
    classDD:SetOptions(RF:ClassOptions())
    specDD:SetOptions(RF:SpecOptions(self._classFilter))
    classDD:SetValue(self._classFilter)
    specDD:SetValue(self._specFilter)

    -- ===== Scroll area =====
    local scroller, scrollChild, setListHeight = Theme:CreateScrollFrame(f)
    scroller:ClearAllPoints()
    scroller:SetPoint("TOPLEFT", f, "TOPLEFT", 8, filterY - 26)
    scroller:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT",
        -(8 + (Theme.SCROLLBAR_INSET or 10)), 30)
    self._scroller, self._scrollChild, self._setListHeight =
        scroller, scrollChild, setListHeight

    -- ===== Status line (bottom) =====
    self._status = f:CreateFontString(nil, "OVERLAY")
    Theme:SetFont(self._status, 11, "text_dim")
    self._status:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
    self._status:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12, 10)
    self._status:SetJustifyH("LEFT")

    -- Star/heart changes and auto-resume both re-render through here, so a
    -- single-select star clearing on another row shows up immediately.
    AA.Events:On("ROTATION_PREFS_CHANGED", function() Rotations:_populate() end)
    -- A marketplace rotation's bundle came into memory or went out of it, or
    -- the listing changed (aa/systems/script_manager.lua). Its rotation.json
    -- was not readable before the load and is gone after the release, so the
    -- manifest memo is dropped here -- the same thing the Refresh button does,
    -- and on an event that fires only on such a change, never per keystroke.
    AA.Events:On("MARKET_ROTATIONS_CHANGED", function()
        invalidateManifests()
        Rotations:_populate()
    end)

    -- Everything above is the LIST page. The detail page is a sibling frame
    -- that covers the same area; only one is ever shown.
    -- typeDD MUST be here too: _setListShown hides this list when the rotation's
    -- settings (detail) page opens. It was omitted, so the Type filter dropdown
    -- stayed floating over the settings page after you clicked a rotation to load
    -- it (owner, 2026-08-10).
    self._listChildren = { header, refreshBtn, div, search, classDD, specDD,
        typeDD, scroller, self._status }
    if AA.RotationSettings then AA.RotationSettings:Create(f) end

    self:_populate()
    return f
end

-- === LIST <-> DETAIL ====================================================
-- Two pages inside the one panel rather than a second tab: the rotation's
-- settings belong to the rotation you clicked, so they read as a drill-down,
-- and the tab bar stays as it is.
function Rotations:_setListShown(shown)
    for _, el in ipairs(self._listChildren or {}) do
        if shown then el:Show() else el:Hide() end
    end
    for _, r in ipairs(self._rows) do
        if shown then r:Show() else r:Hide() end
    end
end

function Rotations:ShowDetail(entry)
    if not AA.RotationSettings then return end
    self._detailEntry = entry
    self:_setListShown(false)
    AA.RotationSettings:Show(entry)
end

function Rotations:ShowList()
    if AA.RotationSettings then AA.RotationSettings:Hide() end
    self._detailEntry = nil
    self:_setListShown(true)
    self:_populate()
end

-- Open the settings drill-down for the ROTATION CURRENTLY LOADED (used by the
-- micro-dock's "Open rotation settings" button). Discovers with the filters
-- cleared so the active rotation can never be filtered out of the match; falls
-- back to the list when nothing is loaded or no entry matches.
function Rotations:ShowActiveDetail()
    local active = AA.EngineBridge and AA.EngineBridge:GetRotation()
    if not active then self:ShowList(); return end
    local sc, ss, st, sf =
        self._classFilter, self._specFilter, self._typeFilter, self._filterText
    self._classFilter, self._specFilter, self._typeFilter, self._filterText = nil, nil, "ALL", ""
    local found = self:_discover()
    self._classFilter, self._specFilter, self._typeFilter, self._filterText = sc, ss, st, sf
    for _, e in ipairs(found or {}) do
        if e.tier == active.tier and e.class == active.class and e.spec == active.spec then
            self:ShowDetail(e); return
        end
    end
    self:ShowList()
end

function Rotations:_makeRow(entry, yOff)
    local RF = AA.RotationFilter
    local row = CreateFrame("Frame", nil, self._scrollChild)
    row:SetHeight(ROW_H)
    row:SetPoint("TOPLEFT", self._scrollChild, "TOPLEFT", 0, yOff)
    row:SetPoint("TOPRIGHT", self._scrollChild, "TOPRIGHT", 0, yOff)

    local hl = row:CreateTexture(nil, "BACKGROUND")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.03)

    -- The ROW itself opens this rotation's own settings page. The star, heart
    -- and Load button are child frames and take their clicks first, so they are
    -- not swallowed by this.
    row:EnableMouse(true)
    row:SetScript("OnMouseUp", function()
        AA.Panels.Rotations:ShowDetail(entry)
    end)
    row:SetScript("OnEnter", function() hl:SetColorTexture(1, 1, 1, 0.08) end)
    row:SetScript("OnLeave", function() hl:SetColorTexture(1, 1, 1, 0.03) end)

    local icon = row:CreateTexture(nil, "ARTWORK")
    -- ROW_H - 4, not - 8 (owner, 2026-08-20, after seeing every row icon
    -- side by side: "they all need making a little bigger, but not so
    -- theyre not all the same size"). Kept identical to Scripts' own icon
    -- box (aa/ui/panels/scripts.lua) so the two tabs still line up -- see
    -- that file's icon block for the fuller note.
    icon:SetSize(ROW_H - 4, ROW_H - 4)
    icon:SetPoint("LEFT", 6, 0)
    -- Spec icon first, then the CLASS icon, then nothing. ApplyIcon already
    -- understands both shapes: `fileID` is a real spell-icon texture, `coords`
    -- indexes the shared class circle sheet (rotation_filter.lua:93-105). The
    -- class arm is what gives a Classic row an icon at all, since no Classic
    -- row has a spec.
    RF:ApplyIcon(icon,
        (entry.specIcon and { fileID = entry.specIcon })
        or (entry.classCoords and { coords = entry.classCoords })
        or nil)

    local RC = AA.RowControls

    local name = row:CreateFontString(nil, "OVERLAY")
    name:SetFont(Theme.FONT, 11, "")
    -- Lifted off centre so the name + build sub-line sit centred as a PAIR.
    name:SetPoint("LEFT", icon, "RIGHT", 6, 6)
    name:SetJustifyH("LEFT")
    if entry.color then
        name:SetTextColor(entry.color[1], entry.color[2], entry.color[3])
    else
        name:SetTextColor(c("text_primary"))
    end
    -- Truncate rather than let a long name push the star+heart cluster off the
    -- right edge. Reserve covers star + heart + the tier/files meta + Load.
    do
        local rowW
        local okW, w = pcall(function() return row:GetWidth() end)
        if okW and type(w) == "number" and w > 60 then rowW = w end
        rowW = rowW or 380
        -- Reserve: star + heart (36) + "by <author>" (~55) + version (~38) +
        -- Load (66), plus the gaps. The tier gem's ~68 came out when the badge
        -- was removed, which is why names truncate later than they used to.
        -- The season pill (~58 with its gap) is added only for rows that
        -- actually carry one -- reserving it unconditionally would truncate
        -- every Single Button row's name for a badge it never renders.
        local reserve = 207
        if entry.season and entry.season ~= "" then reserve = reserve + 58 end
        local maxWidth = rowW - (ROW_H + 12) - reserve
        if maxWidth < 30 then maxWidth = 30 end
        -- TWO LINES, and never the same text twice.
        --
        -- This used to render `"<Spec> <Class>" .. " - " .. bundleName`, which
        -- produced "Enhancement Shaman - Enhancement Shaman" whenever the
        -- manifest name happened to equal the spec label -- which it does for
        -- most vendored bundles, because that is what they are called.
        --
        -- Now the spec label is line one and the BUILD name is line two, which
        -- is what actually distinguishes one bundle from another: "Totemic",
        -- "example outlaw", "(AA)". That is also how a vendored engine rotation and
        -- one of ours end up visibly separated -- by the name each declares,
        -- not by a tier gem.
        local rowText = ("%s %s"):format(entry.specName, entry.className)
        RC.TruncateName(name, rowText, maxWidth)

        -- The sub-line is dropped entirely when it would only repeat line one,
        -- and reduced to its DIFFERENCE when it merely wraps it -- so
        -- "Arcane Mage (AA)" under "Arcane Mage" reads as "(AA)" rather than
        -- saying the same thing twice in two sizes.
        local sub = entry.bundleName
        if sub and sub ~= "" then
            local function squash(t)
                return (tostring(t):lower():gsub("[^%w]", ""))
            end
            local a, b = squash(rowText), squash(sub)
            if b == a then
                sub = nil
            elseif #b > #a and b:sub(1, #a) == a then
                -- strip the leading spec label plus any joining punctuation
                sub = sub:sub(#rowText + 1):gsub("^[%s%-%(%)_:]+", "")
                                           :gsub("[%s%-%(%)_:]+$", "")
                if sub == "" then sub = nil end
            end
        end
        if sub then
            local subFS = row:CreateFontString(nil, "OVERLAY")
            subFS:SetFont(Theme.FONT, 9, "")
            subFS:SetJustifyH("LEFT")
            subFS:SetTextColor(c("text_secondary"))
            subFS:SetPoint("TOPLEFT", name, "BOTTOMLEFT", 0, -2)
            RC.TruncateName(subFS, sub, maxWidth)
        end
    end

    -- Star (auto-load) -- immediately right of the name. Only ONE rotation may
    -- be auto-load; SetAutoload owns the single-select (replace-or-clear) logic
    -- and fires ROTATION_PREFS_CHANGED, which re-populates so every other row's
    -- star clears at the same time.
    local starred = AA.RotationPrefs:IsAutoload(entry.slug)
    local star = RC.CreateStarButton(row, starred, function()
        AA.RotationPrefs:SetAutoload(entry.slug)
    end, starred and "Remove auto-load" or "Auto-load on login")
    star:SetPoint("LEFT", name, "RIGHT", 4, 0)

    -- Heart (favourite) -- immediately right of the star. Unlike auto-load,
    -- MULTIPLE rotations may be favourited at once, so this clears nothing.
    local favourited = AA.RotationPrefs:IsFavourite(entry.slug)
    local heart = RC.CreateHeartButton(row, favourited, function()
        AA.RotationPrefs:ToggleFavourite(entry.slug)
    end, favourited and "Remove favourite" or "Add to favourites")
    heart:SetPoint("LEFT", star, "RIGHT", 4, 0)

    -- PvP badge -- right of the heart, exactly where the owner asked for it.
    --
    -- The advanced tier implies PvP, and a bundle opts OUT by putting "pvp": false
    -- in its rotation.json. Content-sniffing was considered and rejected:
    -- measured across the eight bundles ported so far, every one of them skews
    -- PvP-heavy (balance 354/117, frost 84/2, outlaw 101/12 pvp/pve mentions),
    -- so a threshold would be fitting a line to points that are all on one
    -- side -- it would look principled and decide nothing. The explicit flag is
    -- honest about being a declaration rather than a measurement.
    local anchorForBadge = heart

    -- Single Button Rotation Helper badge, right of the heart (owner,
    -- 2026-08-06). Mutually exclusive with the PvP badge in practice -- SBR is
    -- a basic-tier rotation and the PvP rule only applies to advanced -- but
    -- both are anchored off the running `anchorForBadge` so a row carrying
    -- both would lay out correctly rather than stacking them on top of
    -- each other.
    if entry.sbr then
        local sbr = RC.CreateSBRBadge(row, "Single Button Rotation Helper")
        sbr:SetPoint("LEFT", anchorForBadge, "RIGHT", 5, 0)
        anchorForBadge = sbr
    end

    if entry.pvp then
        local pvp = RC.CreatePvPBadge(row, "PvP Rotation")
        pvp:SetPoint("LEFT", anchorForBadge, "RIGHT", 5, 0)
        anchorForBadge = pvp
    end

    -- CONTENT-TYPE BADGES (owner, 2026-08-21). A bundle that declares
    -- `"content": ["pvp","mplus","raid","pve"]` in its manifest gets one chip
    -- per type, in RowControls.CONTENT_ORDER so the row always reads the same
    -- way regardless of the order the manifest listed them.
    --
    -- `pvp` is skipped when entry.pvp already drew the older badge, so a
    -- vendored advanced bundle does not end up with two PvP marks.
    if type(entry.content) == "table" then
        local declared = {}
        for _, k in ipairs(entry.content) do
            if type(k) == "string" then declared[k:lower()] = true end
        end
        for _, kind in ipairs(RC.CONTENT_ORDER or {}) do
            if declared[kind] and not (kind == "pvp" and entry.pvp) then
                local b = RC.CreateContentBadge(row, kind)
                if b then
                    b:SetPoint("LEFT", anchorForBadge, "RIGHT", 5, 0)
                    anchorForBadge = b
                end
            end
        end
    end

    -- TIER GEM REMOVED (owner, 2026-08-22): "lets remove the Types.. Advanced,
    -- Single button, AA Basic". The tier is an implementation detail of where
    -- the bundle came from, not something a player picks a rotation by -- the
    -- NAME is. Vendored and AA-authored rotations are now told apart by the
    -- build name on the row's second line instead.
    --
    -- entry.tier / entry.kind are still carried and still drive the search
    -- filter; only the badge is gone.

    -- Author + version REPLACE the old "N files" count (owner, 2026-07-29):
    -- how many files a bundle happens to ship in tells you nothing, who wrote
    -- it and which build you are on tells you everything. Both come from the
    -- bundle's rotation.json and are omitted individually when absent -- same
    -- rule as V1's RowControls.CreateVersionText, which returns nil rather than
    -- rendering a bare "v".
    local anchor = anchorForBadge
    if entry.author and entry.author ~= "" then
        local by = row:CreateFontString(nil, "OVERLAY")
        by:SetFont(Theme.FONT, 10, "")
        by:SetJustifyH("LEFT")
        by:SetTextColor(c("text_secondary"))
        by:SetText("by " .. entry.author)
        by:SetPoint("LEFT", anchor, "RIGHT", 10, 0)
        anchor = by
    end
    local ver = RC.CreateVersionText(row, entry.version)
    if ver then
        ver:SetPoint("LEFT", anchor, "RIGHT", 6, 0)
        anchor = ver
    end

    -- Season pill, right of the version (owner, 2026-08-18). Anchored to
    -- whatever survived above rather than to `ver`, since an advanced bundle
    -- usually carries a season and no version at all -- anchoring to a nil
    -- version would drop the pill on exactly the rows that need it.
    local season = RC.CreateSeasonBadge(row, entry.season)
    if season then season:SetPoint("LEFT", anchor, "RIGHT", 6, 0) end

    local active = AA.EngineBridge and AA.EngineBridge:GetRotation()
    -- Bundle too, else two bundles sharing a spec would both read as "active"
    -- off each other. Both nil (the common, single-bundle case) still match.
    local isActive = active and active.tier == entry.tier
        and active.class == entry.class and active.spec == entry.spec
        and active.bundle == entry.bundle

    -- Gold glow on the loaded row (owner, 2026-08-01) -- the red Unload button
    -- alone was not distinct enough at a glance.
    RC.SetActiveGlow(row, isActive)

    local btn = Theme:CreateButton(row, isActive and "Unload" or "Load", 58, 18)
    btn:SetPoint("RIGHT", row, "RIGHT", -8, 0)
    btn._label:SetFont(Theme.FONT, 9, "")
    if isActive then btn:SetColor("red") end
    btn:SetScript("OnClick", function()
        local bridge = AA.EngineBridge
        if not bridge then
            Rotations:_setStatus("Bridge unavailable", "red")
            return
        end
        -- Load and Unload both go through AA.RotationPrefs (Select / Release),
        -- which owns the marketplace lifecycle: fetch into memory, keep the old
        -- rotation on a failed fetch, defer in combat, give the memory back on
        -- release. For every other rotation it is the plain bridge call.
        if isActive then
            AA.RotationPrefs:Release()
            Rotations:_populate()
            return
        end
        btn:Disable()
        -- An advanced rotation brings the engine up with it the first
        -- time (EngineBridge:_ensureEngine). That is 195 modules and a visible
        -- pause, so say so rather than looking hung.
        -- The generated tier uses AA.Spell / AA.Actor / AA.Populate exactly as the
        -- vendored bundles do, so it needs the engine just the same. Missing this
        -- would let a row be selected that then cannot load.
        local needsEngine = entry.tier == "advanced" or entry.tier == "generated"
            and not (AA.EngineHost and AA.EngineHost:IsLoaded())
        Rotations:_setStatus(
            needsEngine
                and ("Loading engine + " .. entry.specName .. " " .. entry.className .. "...")
                or ("Loading " .. entry.specName .. " " .. entry.className .. "..."),
            "yellow")
        -- Next frame, so the status paints before a multi-file load blocks the UI.
        C_Timer.After(0.05, function()
            AA.RotationPrefs:Select(entry.tier, entry.class, entry.spec, entry.bundle, function(ok, why)
                btn:Enable()
                Rotations:_populate()
                if ok == nil then
                    Rotations:_setStatus("In combat - loads when combat ends", "yellow")
                elseif ok == false and why == "busy" then
                    Rotations:_setStatus("Another rotation is still loading", "yellow")
                elseif ok == false and why ~= "released" then
                    Rotations:_setStatus("Load failed - see log", "red")
                end
            end)
        end)
    end)

    return row
end

function Rotations:_setStatus(text, colorKey)
    if not self._status then return end
    self._status:SetText(text or "")
    self._status:SetTextColor(c(colorKey or "text_dim"))
end

function Rotations:_populate()
    if not self._scrollChild then return end
    -- The prefs event fires this while the detail page may be open (auto-resume
    -- loading a rotation is one way). Rebuild the rows, but leave them hidden
    -- so they cannot draw over the settings.
    local hidden = self._detailEntry ~= nil

    for _, r in ipairs(self._rows) do r:Hide(); r:SetParent(nil) end
    self._rows = {}

    local found = self:_discover()
    local yOff = -2
    if #found == 0 then
        local empty = self._scrollChild:CreateFontString(nil, "OVERLAY")
        Theme:SetFont(empty, 11, "text_dim")
        empty:SetPoint("TOPLEFT", self._scrollChild, "TOPLEFT", 8, yOff - 4)
        empty:SetText("No rotations match this filter.")
        yOff = yOff - ROW_H
    else
        for i = 1, #found do
            self._rows[#self._rows + 1] = self:_makeRow(found[i], yOff)
            yOff = yOff - ROW_H
        end
    end
    self._setListHeight(-yOff + 2)
    if hidden then
        for _, r in ipairs(self._rows) do r:Hide() end
    end

    -- NO "Loaded: <slug>" line (owner, 2026-07-29): the row's red Unload button
    -- already says which rotation is active, and saying it twice in two
    -- different vocabularies -- a folder path at the bottom, a spec name in the
    -- row -- was the worse of the two. The line stays for TRANSIENT messages
    -- (loading, failed), which have nowhere else to appear.
    self:_setStatus(("%d rotation%s available"):format(
        #found, #found == 1 and "" or "s"), "text_dim")
end

function Rotations:Refresh()
    -- Deliberately does nothing per tick. Rebuilding rows every second would
    -- fight the dropdowns and the search box for focus, and there is no longer
    -- a live status line to keep current.
end

AA.Panels = AA.Panels or {}
AA.Panels.Rotations = Rotations
if AA.MainWindow then AA.MainWindow:RegisterPanel("Rotations", Rotations) end
return Rotations
