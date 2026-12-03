-- aa/systems/hand_guide_folder.lua
-- AA.HandGuideFolder: hand-authored guides on disk (QuestingV2, Task 2).
-- A guide is a folder, <AA.ROOT>guides/<guide>/, of quest files named
-- "[N] <title or questID>.json". N is the order; the rest of the name is
-- cosmetic. Gaps are fine, [0] is valid, 10 sorts after 9, a file with no
-- [N] is ignored with a warning, and two files with the same N block the guide.
-- Tests: tools/test_hand_guide_folder.lua.
--
-- The directory is listed only when the user asks (F.List, F.Load, F.Save's
-- look for an existing number, F.Renumber) -- never from a timer.
--
--   F.ParseName(file)          -> n | nil
--   F.Order(files)             -> ordered {n, file}[], warnings[], blocked|nil
--   F.Dir(guide)               -> directory path (guide name is sanitised)
--   F.List()                   -> guide names
--   F.Load(guide)              -> { quests = {n, file, quest}[], warnings[], blocked }
--   F.Save(guide, n, q)        -> path | nil, err   (written, read back, compared)
--   F.Renumber(guide, from, to)-> path | nil, err
local Host, AA = ...
local F = {}
if type(AA) == "table" then AA.HandGuideFolder = F end

local floor = math.floor

local function HG() return AA and AA.HandGuideFile end

local function root() return tostring(AA and AA.ROOT or "/scripts/autoazerothV2/") end

-- A name that is safe as one path component: no separators, no characters
-- Windows rejects, never "." or "..", so it cannot leave guides/.
local function clean(s, max)
    s = tostring(s or ""):gsub('[<>:"/\\|?*%c]', "_"):gsub("%.%.+", "_")
    s = s:gsub("^%s+", ""):gsub("[%s%.]+$", ""):gsub("^%.", "_")
    return s:sub(1, max or 60)
end

local MAXN = 99999
local function isInt(n) return type(n) == "number" and n >= 0 and n <= MAXN and n == floor(n) end

function F.ParseName(file)
    if type(file) ~= "string" then return nil end
    local n = file:match("^%[(%d+)%]")
    n = n and tonumber(n)
    if n and n > MAXN then return nil end -- a float past %d range is not a sane order
    return n
end

function F.Order(files)
    local ordered, warnings, seen, blocked = {}, {}, {}, nil
    for _, file in ipairs(files or {}) do
        local n = F.ParseName(file)
        if not n then
            warnings[#warnings + 1] = "ignored '" .. tostring(file) .. "': no usable [N] number (0-" .. MAXN .. ") in its name"
        elseif not tostring(file):lower():find("%.json$") then
            warnings[#warnings + 1] = "ignored '" .. tostring(file) .. "': not a .json file"
        else
            if seen[n] and not blocked then
                blocked = ("two files are numbered [%d]: '%s' and '%s'"):format(n, seen[n], file)
            end
            seen[n] = seen[n] or file
            ordered[#ordered + 1] = { n = n, file = file }
        end
    end
    table.sort(ordered, function(a, b)
        if a.n ~= b.n then return a.n < b.n end
        return a.file < b.file
    end)
    return ordered, warnings, blocked
end

function F.Dir(guide)
    local g = clean(guide)
    if g == "" then g = "_" end
    return root() .. "guides/" .. g
end

-- Basenames in a directory; ListFiles also returns sub-directory names.
-- -> names, or nil, err when the listing failed (not the same as empty).
local function listDir(dir)
    if type(ListFiles) ~= "function" then return nil, "ListFiles is not available" end
    local ok, names = pcall(ListFiles, dir .. "/*")
    if not ok or type(names) ~= "table" then return nil, "could not list " .. dir end
    local out = {}
    for i = 1, #names do
        local nm = tostring(names[i])
        if nm ~= "." and nm ~= ".." and nm ~= "" then out[#out + 1] = nm end
    end
    return out
end

local function ensure(dir)
    local base = root()
    if AA and AA.EnsureDir then
        pcall(AA.EnsureDir, base .. "guides")
        pcall(AA.EnsureDir, dir)
    elseif type(CreateDirectory) == "function" then
        pcall(CreateDirectory, base .. "guides")
        pcall(CreateDirectory, dir)
    end
end

-- Guides that arrive as marketplace content packs: aa/packs/questing-v2/<slug>/
-- <guide>/[N] ... .json (one pack per start zone). AA.ContentPacks returns only
-- the packs this client may use, so a guide the user is not entitled to is never
-- listed. Read through AA.ListSource / AA.ReadSource: a delivered pack is not on
-- disk. -> { [guide] = dir }
local function packGuides()
    local out = {}
    local CP = AA and AA.ContentPacks
    if not (CP and CP.List and AA.ListSource) then return out end
    local okP, packs = pcall(CP.List, CP, "questing-v2")
    if not okP or type(packs) ~= "table" then return out end
    for _, pk in ipairs(packs) do
        local okL, names = pcall(AA.ListSource, pk.dir)
        for _, nm in ipairs(okL and type(names) == "table" and names or {}) do
            nm = tostring(nm)
            if nm ~= "." and nm ~= ".." and nm ~= "pack.json" and not out[nm] then
                local okC, kids = pcall(AA.ListSource, pk.dir .. "/" .. nm)
                if okC and type(kids) == "table" and #kids > 0 then out[nm] = pk.dir .. "/" .. nm end
            end
        end
    end
    return out
end

function F.List()
    local base = root() .. "guides"
    local seen, out = {}, {}
    local names, err = listDir(base)
    for _, nm in ipairs(names or {}) do
        -- DirectoryExists is true for files too, so ask for the children: only
        -- a directory lists as a table.
        if listDir(base .. "/" .. nm) then seen[nm] = true; out[#out + 1] = nm end
    end
    for nm in pairs(packGuides()) do
        if not seen[nm] then seen[nm] = true; out[#out + 1] = nm end
    end
    table.sort(out)
    if #out == 0 and not names then return out, err end
    return out
end

function F.Load(guide)
    local dir = F.Dir(guide)
    local names, lerr = listDir(dir)
    local read = ReadFile
    if not names or #names == 0 then
        -- No folder of that name on disk: a pack's guide of that name, if any.
        local pdir = packGuides()[tostring(guide)]
        if pdir then
            local okP, pnames = pcall(AA.ListSource, pdir)
            if okP and type(pnames) == "table" then
                dir, names, lerr, read = pdir, pnames, nil, AA.ReadSource
            end
        end
    end
    local ordered, warnings, blocked = F.Order(names or {})
    local res = { quests = {}, warnings = warnings, blocked = blocked }
    if not names then warnings[#warnings + 1] = lerr end
    if blocked then return res end
    local hg = HG()
    if #ordered > 0 and not hg then
        warnings[#warnings + 1] = "HandGuideFile is not loaded; no quest files were read"
        return res
    end
    for _, e in ipairs(ordered) do
        local path = dir .. "/" .. e.file
        local okR, text = pcall(read, path)
        if not okR or type(text) ~= "string" then
            warnings[#warnings + 1] = "'" .. e.file .. "' could not be read"
        else
            local q, err = hg.DECODE(text)
            if not q then
                warnings[#warnings + 1] = "'" .. e.file .. "' is not valid JSON: " .. tostring(err)
            else
                local good, errs, norm = hg.Validate(q)
                if good then
                    res.quests[#res.quests + 1] = { n = e.n, file = e.file, quest = norm }
                else
                    warnings[#warnings + 1] = "'" .. e.file .. "' is not a valid quest file: "
                        .. table.concat(errs, "; ")
                end
            end
        end
    end
    return res
end

-- Write text to path and read it back; a silent write failure must not look
-- like a save (the routes.lua / TR:Export rule).
local function writeVerified(path, text)
    if type(WriteFile) ~= "function" then return nil, "WriteFile is not available" end
    local okW, err = pcall(WriteFile, path, text, false)
    if not okW then return nil, "write failed: " .. tostring(err) end
    local okR, back = pcall(ReadFile, path)
    if not okR or back ~= text then return nil, "write did not verify: " .. path end
    return path
end

-- The existing file for number n in dir, if any (so a re-save replaces it
-- instead of making a second [n]).
-- -> name | nil (none), or false, err when the listing failed.
local function fileFor(dir, n)
    local names, err = listDir(dir)
    if not names then return false, err end
    for _, nm in ipairs(names) do
        if F.ParseName(nm) == n and nm:lower():find("%.json$") then return nm end
    end
end

function F.Save(guide, n, q)
    if not isInt(n) then return nil, "quest number must be a whole number, 0 or more" end
    local hg = HG()
    if not hg then return nil, "HandGuideFile is not loaded" end
    local good, errs = hg.Validate(q)
    if not good then return nil, "quest is not valid: " .. table.concat(errs, "; ") end
    if type(WriteFile) ~= "function" then return nil, "WriteFile is not available" end
    local text, err = hg.ENCODE(q)
    if type(text) ~= "string" then return nil, "encoding failed: " .. tostring(err) end
    local dir = F.Dir(guide)
    ensure(dir)
    local name, lerr = fileFor(dir, n)
    if name == false then return nil, lerr end
    if not name then
        local title = clean(q.title, 48)
        if title == "" then title = tostring(q.questID) end
        name = ("[%d] %s.json"):format(n, title)
    end
    return writeVerified(dir .. "/" .. name, text)
end

-- Is dir/name still on disk? FileExists is the documented check; what ReadFile
-- gives for a missing file is not (it may be ""), so it is only the fallback
-- when FileExists is absent, and then only a non-empty string counts. When
-- FileExists answers nil (unknown) a fresh listing decides, and a listing that
-- fails counts as "still there": a nil is a question, not a negative.
local function stillThere(dir, name)
    local path = dir .. "/" .. name
    if type(FileExists) == "function" then
        local ok, r = pcall(FileExists, path)
        if ok and type(r) == "boolean" then return r end
        local names = listDir(dir)
        if not names then return true end
        for _, nm in ipairs(names) do if nm == name then return true end end
        return false
    end
    local ok, r = pcall(ReadFile, path)
    return ok and type(r) == "string" and r ~= ""
end

function F.Renumber(guide, from, to)
    if not (isInt(from) and isInt(to)) then return nil, "numbers must be whole numbers, 0 or more" end
    local dir = F.Dir(guide)
    local old, lerr = fileFor(dir, from)
    if old == false then return nil, lerr end
    if not old then return nil, "no file numbered [" .. from .. "]" end
    if from == to then return dir .. "/" .. old end
    local clash, cerr = fileFor(dir, to)
    if clash == false then return nil, cerr end
    if clash then return nil, "a file numbered [" .. to .. "] already exists" end
    local okR, text = pcall(ReadFile, dir .. "/" .. old)
    if not okR or type(text) ~= "string" then return nil, "could not read '" .. old .. "'" end
    local newPath = dir .. "/" .. old:gsub("^%[%d+%]", "[" .. to .. "]")
    local path, err = writeVerified(newPath, text)
    local oldPath = dir .. "/" .. old
    if not path then
        -- drop a bad half-written copy (best effort)
        if type(DeleteFile) == "function" then pcall(DeleteFile, newPath) end
        return nil, err
    end
    if type(DeleteFile) ~= "function" then
        return nil, "copied to '" .. path .. "' but DeleteFile is not available; '" .. oldPath .. "' still exists"
    end
    pcall(DeleteFile, oldPath)
    if stillThere(dir, old) then
        return nil, "copied to '" .. path .. "' but could not remove '" .. oldPath .. "'; the quest is under both numbers"
    end
    return path
end

return F
