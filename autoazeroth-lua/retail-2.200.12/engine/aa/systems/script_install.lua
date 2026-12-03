-- aa/systems/script_install.lua
-- On-disk provenance for MARKETPLACE scripts. Everything that knows what
-- market.json is, how it is written, and how we tell our own untouched copy
-- from one the user has edited, lives here and nowhere else.
--
-- WHY THIS FILE EXISTS AT ALL. Ownership used to be a list of slugs in
-- AA.Config ("marketplace.scripts"), and it was never revalidated against the
-- file it claimed. Delete a downloaded aa/scripts/fishing.lua, hand-write your
-- own at the same name, and the next Refresh overwrote yours -- the slug was
-- still in the owned set. AA.Config is also PER CHARACTER, so character B did
-- not know character A had downloaded anything. Provenance now sits on disk
-- NEXT TO the artefact, is shared by every character, and carries a content
-- check, so "we wrote this" is a fact about the file rather than a claim in a
-- table somewhere else.
--
-- THE ONE THING THAT MUST NEVER HAPPEN: the marketplace repo's per-item
-- auth.json is a SERVER-SIDE entitlement allowlist -- it holds other paying
-- customers' account names. It is never downloaded, never written here, never
-- logged. market.json is a DIFFERENT file with a different job, deliberately
-- given a different name so nobody ever copies one down as the other. Nothing
-- in this file writes a token, a username or an entitlement list.
--
-- `sum` below is an ACCIDENT DETECTOR, NOT A SECURITY CONTROL. V2 has no
-- crypto (Host._cryptoKey is pinned nil; Host.Utils.AES is Phase 3), so it is
-- trivially forgeable by the machine's owner -- who already owns the files.
-- Written down here so nobody later mistakes it for tamper protection.
local Host, AA = ...

local json = Host and Host.Utils and Host.Utils.JSON

local Install = {}

-- The one definition of where scripts live. script_manager.lua reads it from
-- here rather than keeping a second copy that can drift.
Install.ROOT = AA.ROOT .. "aa/scripts"

-- The client-side manifest. NOT auth.json -- see the header.
Install.MANIFEST = "market.json"

-- What Host:Require runs inside a folder when the manifest does not say
-- otherwise. Matches the name the marketplace repo already published under
-- (scripts/<slug>/script.lua), so an existing published item needs no change.
Install.DEFAULT_ENTRY = "script.lua"

-- === filesystem helpers ==================================================
-- Every native is pcall'ed: a host that throws on a missing path must not take
-- a Refresh down with it.

local function fileExists(path)
    local exists = false
    pcall(function() exists = FileExists(path) and true or false end)
    return exists
end
Install.FileExists = fileExists

local function dirExists(path)
    local exists = false
    pcall(function() exists = DirectoryExists(path) and true or false end)
    return exists
end
Install.DirExists = dirExists

local function readFile(path)
    local ok, src = pcall(ReadFile, path)
    if ok and type(src) == "string" then return src end
    return nil
end
Install.ReadFile = readFile

-- WriteFile can fail by RETURNING false, not only by throwing -- pcall's ok
-- alone does not catch that. aa/dep/resource.lua:85-87 is the established
-- pattern in this codebase: check the actual return value.
local function writeFile(path, content)
    local okCall, wrote = pcall(WriteFile, path, content)
    return (okCall and wrote) and true or false
end
Install.WriteFile = writeFile

-- === FNV-1a 32-bit =======================================================
--
-- Pure Lua 5.1: no bitwise operators, and no 64-bit ints. Two consequences
-- shape the implementation:
--
--   1. XOR is done through a 16x16 NIBBLE table (256 entries, built once).
--      The alternative -- an 8-iteration bit loop per byte -- is eight times
--      the work on a 120 KB script for no benefit.
--   2. hash * 16777619 overflows a double's exact-integer range (2^53) if done
--      directly, so the multiply is split into 16-bit halves. Each partial
--      product is at most 65535 * 16777619 ~= 1.1e12, comfortably exact.
--
-- Runs once per file at install and once per file at the Refresh conflict
-- check. NEVER per frame.
local NIBXOR = {}
do
    for a = 0, 15 do
        for b = 0, 15 do
            local x, av, bv = 0, a, b
            for bit = 0, 3 do
                local ab, bb = av % 2, bv % 2
                if ab ~= bb then x = x + 2 ^ bit end
                av = (av - ab) / 2
                bv = (bv - bb) / 2
            end
            NIBXOR[a * 16 + b + 1] = x
        end
    end
end

local floor = math.floor
local PRIME = 16777619
local MOD32 = 4294967296

function Install.Sum(s)
    if type(s) ~= "string" then return "" end
    local hash = 2166136261
    local n = #s
    local i = 1
    while i <= n do
        local j = i + 63
        if j > n then j = n end
        local bytes = { string.byte(s, i, j) }
        for k = 1, #bytes do
            local b = bytes[k]
            -- hash = hash XOR b -- only the low byte can change.
            local lo = hash % 256
            local xh = NIBXOR[floor(lo / 16) * 16 + floor(b / 16) + 1]
            local xl = NIBXOR[(lo % 16) * 16 + (b % 16) + 1]
            hash = (hash - lo) + xh * 16 + xl
            -- hash = (hash * PRIME) mod 2^32, split so nothing exceeds 2^53.
            local l16 = hash % 65536
            local h16 = (hash - l16) / 65536
            hash = (l16 * PRIME + (h16 * PRIME % 65536) * 65536) % MOD32
        end
        i = j + 1
    end
    return string.format("%08x", hash)
end

-- === manifest read / write ===============================================

function Install.ManifestPath(dir)
    return dir .. "/" .. Install.MANIFEST
end

-- Returns the decoded table, or nil for absent / unreadable / malformed.
-- A manifest we cannot parse is NEVER "repaired" -- it just means the folder
-- is not ours, which is the safe direction.
--
-- Second return value is "malformed" ONLY for a file that exists and does not
-- parse. It is not logged here: Discover() runs on every keystroke in the
-- panel's search box, so a warning at this level repeats forever. The caller
-- owns the once-per-session dedup.
function Install.ReadManifest(dir)
    if not json then return nil end
    local path = Install.ManifestPath(dir)
    -- Encrypted market.aa first, plain market.json as the legacy fallback
    -- (a plain one is rewritten as .aa on first read). No AA.SecureFile (offline
    -- harness) keeps the plain behaviour below.
    local SF = AA.SecureFile
    if SF and SF.Read then
        local t, src = SF.Read(path)
        if type(t) == "table" then
            if src == "legacy" and SF.Write then pcall(SF.Write, path, t) end
            return t
        end
        if src == "missing" then return nil end
        return nil, "malformed"
    end
    if not fileExists(path) then return nil end
    local raw = readFile(path)
    if not raw or raw == "" then return nil, "malformed" end
    local ok, decoded = pcall(json.decode, raw)
    if ok and type(decoded) == "table" then return decoded end
    return nil, "malformed"
end

-- OUR OWNERSHIP CLAIM, and the only one there is.
--
-- Returns the manifest state ("ok" or "installing") when this folder is ours,
-- and nil when it is not. `source` must say marketplace AND the recorded slug
-- must still agree with the directory name -- someone who moved or renamed the
-- folder gets a foreign folder we never write to, rather than a surprise
-- overwrite somewhere they did not expect one.
function Install.Claim(man, dirName)
    if type(man) ~= "table" then return nil end
    if man.source ~= "marketplace" then return nil end
    if tostring(man.slug or "") ~= dirName then return nil end
    local state = man.state
    if state == "ok" or state == "installing" then return state end
    return nil
end

function Install.EntryName(man)
    if type(man) == "table" then
        local e = man.entry
        -- The entry is joined to a path, so it must stay a bare filename even
        -- though the manifest is a local file: a hand-edited manifest is the
        -- likeliest source of a "../.." here, and rejecting it costs nothing.
        if type(e) == "string" and e:match("^[%w_%-%.]+$") and e:find("%.%.") == nil then
            return e
        end
    end
    return Install.DEFAULT_ENTRY
end

-- Does what is on disk still match what we wrote? Returns "match" or
-- "differs". Anything we cannot establish -- unreadable file, missing sums --
-- is "differs", because "differs" is the answer that never overwrites.
function Install.Compare(dir, man)
    local files = type(man) == "table" and man.files or nil
    if type(files) ~= "table" or next(files) == nil then return "differs" end

    -- EVERY recorded file must still match. Checking only the entry was correct
    -- when a listing was one file; a 53-file rotation would have reported
    -- "match" while 52 of the user's edited files were about to be overwritten
    -- with no backup.
    for name, rec in pairs(files) do
        if type(rec) ~= "table" or type(rec.sum) ~= "string" then return "differs" end
        local body = readFile(dir .. "/" .. name)
        if not body then return "differs" end
        if rec.bytes and #body ~= rec.bytes then return "differs" end
        if Install.Sum(body) ~= rec.sum then return "differs" end
    end
    return "match"
end

local function epochSeconds()
    local ok, t = pcall(time)
    if ok and type(t) == "number" then return t end
    return nil
end

local function writeManifest(dir, man)
    if not json then return false end
    local ok, encoded = pcall(json.encode, man)
    if not ok or type(encoded) ~= "string" then return false end
    local SF = AA.SecureFile
    if SF and SF.Write then return SF.Write(Install.ManifestPath(dir), man) and true or false end
    return writeFile(Install.ManifestPath(dir), encoded)
end

-- Copy <path> to <path>.bak, overwriting any previous backup. Used only by the
-- Update button, which is the one path allowed to replace a file the user has
-- edited -- and even then it never destroys the old bytes. Returns true if a
-- backup now exists.
function Install.Backup(path)
    local body = readFile(path)
    if not body then return false end
    return writeFile(path .. ".bak", body)
end

-- === install, two-phase ==================================================
--
-- Order matters. A manifest that failed to write AFTER the script succeeded
-- would leave a folder we wrote but cannot prove we wrote -- and under the
-- ownership rule above we would then never update it again, permanently, from
-- one transient WriteFile failure.
--
--   1. CreateDirectory (idempotent, pcall'ed -- same shape as config.lua:100)
--   2. market.json with state = "installing"
--   3. the entry file
--   4. market.json rewritten with state = "ok" and the sums of what we wrote
--
-- A folder found in state "installing" is OURS AND INCOMPLETE: the next
-- Refresh finishes it with no user decision. A folder with no manifest at all
-- is NOT ours and is never written to. The only way to get an unclaimed folder
-- out of this function is for step 2 to fail -- in which case step 3 never
-- runs and nothing was written inside it.
--
-- Returns ok, reason. `reason` is a short user-facing phrase for the panel's
-- status line, never a log line.
-- `content` is EITHER a string (one file, the historical shape) or an array of
-- { name = , content = } (a multi-file bundle).
--
-- V1 listings were one rotation.lua. V2 rotations are engine-compatible bundles --
-- Frost Mage is 53 .lua files plus a rotation.json whose load_order IS the
-- dependency shape -- so the marketplace serves a folder. The string form is
-- kept rather than migrated because the server still sends it for single-file
-- listings, and a client that only understood arrays would break every one of
-- those the moment it shipped.
-- Win32 resolves these in ANY directory, whatever the extension: writing to
-- "NUL" silently succeeds and discards, "CON" writes to the console.
local RESERVED_NAMES = {
    con = true, prn = true, aux = true, nul = true,
    com1 = true, com2 = true, com3 = true, com4 = true, com5 = true,
    com6 = true, com7 = true, com8 = true, com9 = true,
    lpt1 = true, lpt2 = true, lpt3 = true, lpt4 = true, lpt5 = true,
    lpt6 = true, lpt7 = true, lpt8 = true, lpt9 = true,
}

function Install.Install(slug, content, item)
    if not json then return false, slug .. ": no JSON encoder" end

    local seenNames = {}
    local files
    if type(content) == "table" then
        files = content
        if #files == 0 then return false, slug .. ": empty bundle" end
    elseif type(content) == "string" and content ~= "" then
        files = { { name = Install.DEFAULT_ENTRY, content = content } }
    else
        return false, slug .. ": empty response"
    end

    -- Every name is validated BEFORE anything is created. A server-supplied
    -- name containing a separator or ".." would escape the item's folder and
    -- write anywhere the client can reach, so this is a security boundary, not
    -- tidiness -- and checking up front means a bad bundle leaves no partial
    -- folder behind.
    for i = 1, #files do
        local f = files[i]
        if type(f) ~= "table" or type(f.name) ~= "string" or f.name == ""
            or type(f.content) ~= "string" then
            return false, slug .. ": malformed file entry"
        end
        if f.name:find("[/\\]") or f.name:find("%.%.") then
            return false, slug .. ": unsafe filename in bundle"
        end
        -- RESERVE OUR OWN CONTROL FILES.
        --
        -- market.json is how we tell our copy from one the user edited. A bundle
        -- file of that name overwrites it mid-install, and if any later write
        -- fails the folder is left holding the SERVER's manifest -- Claim then
        -- rejects it forever and the panel refuses to touch the folder, with no
        -- delete button to recover. .bak is reserved for the same reason: it
        -- would clobber the Update backup.
        --
        -- Trailing dots and spaces are stripped before comparing because Win32
        -- strips them at CreateFile, so "market.json " lands on market.json.
        local bare = f.name:lower():gsub("[%s%.]+$", "")
        if bare == "market.json" or bare == "market.aa" or bare == "market.aa.tmp"
            or bare:sub(-4) == ".bak" then
            return false, slug .. ": reserved filename in bundle"
        end
        -- Windows resolves device names in ANY directory: NUL silently discards
        -- the write while reporting success, CON writes to the console.
        local stem = bare:gsub("%..*$", "")
        if RESERVED_NAMES[stem] then
            return false, slug .. ": reserved device name in bundle"
        end
        if seenNames[bare] then
            return false, slug .. ": duplicate filename in bundle"
        end
        seenNames[bare] = true
    end

    item = item or {}

    -- A community rotation installs under aa/rotations/..., where the Rotations
    -- tab looks, not under aa/scripts. The caller names the folder; it is built
    -- from validated class/spec/slug segments, never from the response body.
    local dir = item.dir or (Install.ROOT .. "/" .. slug)
    -- CreateDirectory is one level, and a one-file install has no aa/ yet.
    -- CreateDirectory is ONE level, so on a fresh install (no aa/ yet) the old
    -- two calls could never reach aa/scripts/<slug>. AA.EnsureDir walks every
    -- level and skips ones that exist. It was retail-only; on classic_beta a
    -- plugin approval showed "could not create folder" for a user with no aa/.
    if AA.EnsureDir then
        pcall(AA.EnsureDir, dir)
    else
        pcall(CreateDirectory, Install.ROOT)
        pcall(CreateDirectory, dir)
    end
    if not dirExists(dir) then
        return false, slug .. ": could not create folder"
    end

    -- THE ENTRY POINT IS WHAT THE BUNDLE SAYS, not a fixed filename.
    --
    -- A single-file listing keeps DEFAULT_ENTRY exactly as before. A bundle
    -- carrying rotation.json is entered through that, because its load_order is
    -- what the rotation loader reads; picking a .lua at random would execute
    -- files out of dependency order.
    local entry = Install.DEFAULT_ENTRY
    local hasManifest, firstLua = false, nil
    for i = 1, #files do
        local n = files[i].name
        if n == "rotation.json" then hasManifest = true end
        if not firstLua and n:sub(-4) == ".lua" then firstLua = n end
    end
    if #files > 1 then
        entry = hasManifest and "rotation.json" or (firstLua or Install.DEFAULT_ENTRY)
    end

    local man = {
        state         = "installing",
        source        = "marketplace",
        slug          = slug,
        entry         = entry,
        -- Display metadata comes from the my-scripts LISTING, not from the
        -- script's header. That is what makes a marketplace item render
        -- correctly even when its header is the legacy block form the parser
        -- historically could not read -- the row never consults the header.
        name          = item.name or item.title or slug,
        version       = item.version or "",
        author        = item.author or "",
        description   = item.description or "",
        icon          = item.icon or "",
        category      = item.category or "script",
        engineVersion = AA.VERSION,
        installedAt   = epochSeconds(),
    }

    if not writeManifest(dir, man) then
        return false, slug .. ": could not write market.json"
    end
    local wroteAll = true
    for i = 1, #files do
        if not writeFile(dir .. "/" .. files[i].name, files[i].content) then
            wroteAll = false
            break
        end
    end
    if not wroteAll then
        -- Left in "installing" deliberately: the next Refresh retries cleanly
        -- instead of finding a folder it is not allowed to touch. That matters
        -- more for a bundle than it ever did for one file -- a half-written
        -- rotation would otherwise load and misbehave.
        return false, slug .. ": could not write file"
    end

    man.state = "ok"
    -- RECORD EVERY FILE, from `files` -- NOT from `content`.
    --
    -- `content` is now a TABLE on every download: the endpoint returns a `files`
    -- array for single-file listings too, so fetchBody always takes that branch.
    -- Recording `#content` therefore stored the FILE COUNT as a byte count, and
    -- Install.Sum returned "" because it rejects a non-string. Compare then read
    -- bytes=53 against the real file and answered "differs" forever, which meant
    -- every marketplace item was permanently flagged as user-edited: Refresh
    -- could never update anything, and the status line claimed "your local edits
    -- kept" about files nobody had touched.
    man.files = {}
    for i = 1, #files do
        man.files[files[i].name] = {
            bytes = #files[i].content,
            sum   = Install.Sum(files[i].content),
        }
    end
    if not writeManifest(dir, man) then
        return false, slug .. ": could not finalise market.json"
    end
    return true
end

-- === one-time cleanup of the OLD plaintext rotation copies ================
--
-- Earlier builds installed a marketplace rotation to
-- aa/rotations/advanced/<class>/<spec>/<slug>/ as readable .lua. Rotations are
-- now held in memory only (aa/systems/memory_source.lua), so every copy still
-- sitting on a tester's disk is a leak: anyone who can read the folder can copy
-- a paid rotation out of it. This removes them.
--
-- WHAT IS DELETED IS DECIDED BY PROVENANCE, never by location alone. A folder
-- goes only when (1) its slug is in the current my-scripts list (exact,
-- lowercase) AND (2) its market.json says source = "marketplace" AND records a
-- slug equal to the directory name. A folder with no market.json is the user's
-- own work; one whose manifest names another slug was moved or renamed by hand;
-- one whose slug has lapsed is deliberately left (the orphan rule in Fetch: a
-- server response never destroys disk contents we cannot account for).
--
-- And inside an eligible folder only what the CLIENT WROTE is removed: the files
-- the manifest lists, market.json, and their .bak copies. DeleteDirectory needs
-- an EMPTY directory, so a file the user dropped in beside ours keeps the
-- folder (and the file) alive -- nothing here recurses.
local MIGRATE_FLAG = "marketplace.rotationDiskMigrated"

local function deleteFile(path)
    if not fileExists(path) then return true end
    pcall(DeleteFile, path)
    return not fileExists(path)
end

-- A manifest is a local file a user can hand-edit, and its names get joined to a
-- path: only a bare filename is acted on.
local function bareName(n)
    return type(n) == "string" and n ~= "" and not n:find("[/\\]") and not n:find("%.%.")
end

-- True only when the DISK says the directory holds nothing but "." / "..".
-- RAW ListFiles on purpose: AA.ListSource merges in-memory entries under the
-- same prefix, which says nothing about what is on disk. DeleteDirectory is
-- documented empty-only on Daemonic but is not known to be on every host (it
-- may recurse), so it is never called unless this has just shown the folder
-- empty. A listing that fails counts as NOT empty.
local function diskEmpty(dir)
    local ok, list = pcall(ListFiles, dir .. "/*")
    if not ok or type(list) ~= "table" then return false end
    for i = 1, #list do
        local n = tostring(list[i])
        if n ~= "." and n ~= ".." then return false end
    end
    return true
end

-- Returns "foreign" (not ours, untouched), "removed", "kept" (ours files gone,
-- a user file keeps the folder) or "failed" (a listed file would not delete).
-- Second return: true when what was on disk differed from what we wrote.
local function sweepFolder(dir, slug)
    local man = Install.ReadManifest(dir)
    if type(man) ~= "table" then return "foreign" end
    if man.source ~= "marketplace" or tostring(man.slug or "") ~= slug then return "foreign" end

    -- Read-only; says whether a person edited the copy before we remove it.
    -- pcall: a throw here must never abort the cleanup; unknown reads as "not edited".
    local okC, cmp = pcall(Install.Compare, dir, man)
    local edited = okC and cmp == "differs"

    local listed = {}
    if type(man.files) == "table" then
        for name in pairs(man.files) do
            if bareName(name) then listed[#listed + 1] = name end
        end
    end

    -- Backups are Install.Backup's `<name>.bak`; they hold the same source.
    -- The manifest goes LAST and only if every listed file went: a folder left
    -- without market.json looks foreign next session and its plaintext would
    -- never be retried.
    local clean = true
    for i = 1, #listed do
        if not deleteFile(dir .. "/" .. listed[i]) then clean = false end
        if not deleteFile(dir .. "/" .. listed[i] .. ".bak") then clean = false end
    end
    if not clean then return "failed", edited end
    local mf = { Install.MANIFEST, "market.aa", "market.aa.tmp" }
    for i = 1, #mf do
        if not deleteFile(dir .. "/" .. mf[i]) or not deleteFile(dir .. "/" .. mf[i] .. ".bak") then
            return "failed", edited
        end
    end
    if diskEmpty(dir) then
        pcall(DeleteDirectory, dir)
        if not dirExists(dir) then return "removed", edited end
    end
    return "kept", edited
end

-- Returns the number of folders removed. Runs ONCE per profile, and the flag is
-- set only after a run that had a real entitled list AND listed the tree: an
-- empty list (a listing that lapsed or hasn't loaded) or a failed listing proves
-- nothing, so it must not retire the cleanup. A delete that failed also leaves
-- it unset. The enumeration is a one-time ListSource (never on a timer -- a
-- periodic listing once crashed the client).
--
-- LOCALLY EDITED COPIES ARE DELETED TOO (owner ruling): no readable paid source
-- on disk matters more than an edit derived from it. It is logged, not silent.
function Install.MigrateRotationDisk(entitledSlugs)
    if type(entitledSlugs) ~= "table" or next(entitledSlugs) == nil then return 0 end
    local Cfg = AA.Config
    if Cfg and Cfg.Get and Cfg:Get(MIGRATE_FLAG) == true then return 0 end

    local base = AA.ROOT .. "aa/rotations/advanced"
    local removed, failed = 0, false
    if not AA.ListSource then return 0 end
    local okL, classes = pcall(AA.ListSource, base)
    if not okL or type(classes) ~= "table" then return 0 end
    local listedOk = true
    for _, class in ipairs(classes) do
        local classDir = base .. "/" .. tostring(class)
        if bareName(class) and dirExists(classDir) then
            local okC, specs = pcall(AA.ListSource, classDir)
            if not okC or type(specs) ~= "table" then listedOk = false; specs = {} end
            for _, spec in ipairs(specs) do
                local specDir = classDir .. "/" .. tostring(spec)
                if bareName(spec) and dirExists(specDir) then
                    -- Look up each entitled slug rather than list every folder:
                    -- a folder we are not told about is never even opened.
                    for slug in pairs(entitledSlugs) do
                        local dir = specDir .. "/" .. slug
                        if bareName(slug) and dirExists(dir) then
                            local r, edited = sweepFolder(dir, slug)
                            if r == "removed" then
                                removed = removed + 1
                                AA.Log:Info("ScriptInstall", "Plaintext rotation cleanup: %s removed%s",
                                    dir, edited and " (locally edited copy removed)" or "")
                            elseif r == "failed" then
                                failed = true
                                AA.Log:Warn("ScriptInstall", "Plaintext rotation cleanup: %s FAILED (a file would not delete; retried next session)", dir)
                            elseif r == "kept" then
                                AA.Log:Info("ScriptInstall", "Plaintext rotation cleanup: %s kept (client files removed%s, folder holds other files)",
                                    dir, edited and ", locally edited copy" or "")
                            else
                                AA.Log:Info("ScriptInstall", "Plaintext rotation cleanup: %s kept (not ours: no matching market.json)", dir)
                            end
                        end
                    end
                end
            end
        end
    end
    AA.Log:Info("ScriptInstall", "Plaintext rotation cleanup: %d folder(s) removed", removed)

    if listedOk and not failed and Cfg and Cfg.Set then
        pcall(function() Cfg:Set(MIGRATE_FLAG, true) end)
    end
    return removed
end

-- The folders a user drops their OWN offline content into. These are the folders
-- the client already scans, so nothing else reads them differently; creating them
-- up front just means the user can see where to put a file. Marketplace content
-- never lands here (it is held in memory), so anything in them is the user's.
local USER_FOLDERS_FLAG = "userFolders.readmeWritten"
local USER_FOLDERS = {
    { dir = "aa/scripts", text =
        "Your own scripts and plugins go here.\r\n\r\n" ..
        "  A single file:  aa/scripts/my_thing.lua\r\n" ..
        "  A folder:       aa/scripts/my_thing/script.lua\r\n\r\n" ..
        "Press Refresh in the Scripts or Plugins tab and it appears.\r\n" ..
        "Marketplace scripts are not saved here; they are loaded into memory.\r\n" },
    { dir = "aa/rotations/advanced", text =
        "Your own rotations go here, one folder per rotation:\r\n\r\n" ..
        "  aa/rotations/advanced/<class>/<spec>/<name>/\r\n" ..
        "  e.g. aa/rotations/advanced/mage/frost/my_frost/\r\n\r\n" ..
        "Use lowercase class names with underscores (death_knight, demon_hunter).\r\n" ..
        "Press Refresh in the Rotations tab and it appears.\r\n" ..
        "Marketplace rotations are not saved here; they are loaded into memory.\r\n" },
    { dir = "user_routes", text =
        "Your own routes go here as .lua files, e.g. user_routes/my_route.lua.\r\n" ..
        "Routes you record in game are saved here too.\r\n" },
}

-- Creates the folders (idempotent) and, once per character, a README.txt in each
-- that has none. Never overwrites a file, never deletes one. Returns the number of
-- folders that exist afterwards. Failures are silent: this is a convenience.
function Install.EnsureUserFolders()
    local made = 0
    local Cfg = AA.Config
    local wrote = Cfg and Cfg.Get and Cfg:Get(USER_FOLDERS_FLAG) == true
    local allWritten = true
    for _, f in ipairs(USER_FOLDERS) do
        local dir = AA.ROOT .. f.dir
        if AA.EnsureDir then pcall(AA.EnsureDir, dir) end
        if dirExists(dir) then
            made = made + 1
            if not wrote then
                local path = dir .. "/README.txt"
                if readFile(path) == nil and not writeFile(path, f.text) then
                    allWritten = false
                end
            end
        else
            allWritten = false
        end
    end
    if not wrote and allWritten and Cfg and Cfg.Set then
        pcall(function() Cfg:Set(USER_FOLDERS_FLAG, true) end)
    end
    return made
end

AA.ScriptInstall = Install
return Install
