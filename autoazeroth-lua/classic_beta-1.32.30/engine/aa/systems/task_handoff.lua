-- aa/systems/task_handoff.lua -- AA.TaskHandoff: carry a Task Manager queue
-- ACROSS a character swap (owner request 2026-09-15: "swap to character" in the
-- Task Manager).
--
-- A swap is: write a handoff file (the queue + which step to resume) and a glue
-- request (which character to enter), log out; the glue file on the character
-- select screen enters the named character; on that character's login
-- AA.ScriptManager:AutoResume sees a handoff addressed to it, loads the Task
-- Manager plugin, and the plugin resumes the queue at the next step.
--
-- ENGINE-SIDE because the plugin is not loaded on the new character until
-- something loads it -- this is that something. The config profile is
-- per-character, so the handoff is a plain file in the shared config folder,
-- not a profile key.
--
-- Files (NNL root, the same root the load_glue scripts write to):
--   /scripts/autoazerothV2/<flavour>/config/taskmanager_handoff.aa (encrypted; legacy .json read once)   queue + resume step
--   /load_glue/aa_swap_request.json                { name, realm, client, requestedAt }
local Host, AA = ...

local H = {}
AA.TaskHandoff = H

H.HANDOFF = AA.ROOT .. "config/taskmanager_handoff.json"
H.REQUEST = "/load_glue/aa_swap_request.json"
H.CHAR_LIST = "/load_glue/character_list.json"
H.GLUE_DIR = "/load_glue/"
H.GLUE_FILES = {
    { name = "aa_swap.lua", marker = "AA_SWAP_GLUE" },
    { name = "aa_charlist.lua", marker = "AA_CHARLIST_GLUE" },
}
H.MAX_AGE = 30 * 60      -- s: a handoff older than this is stale (a swap that never happened)
local LOG = "TaskHandoff"

local function json()
    return Host and Host.Utils and Host.Utils.JSON
end

local function readJson(path)
    local J = json()
    if not J then return nil end
    local ok, raw = pcall(ReadFile, path)
    if not ok or type(raw) ~= "string" or raw == "" then return nil end
    local ok2, t = pcall(J.decode, raw)
    return (ok2 and type(t) == "table") and t or nil
end

local function writeJson(path, t)
    local J = json()
    if not (J and type(WriteFile) == "function") then return false, "no JSON / WriteFile" end
    local ok, text = pcall(J.encode, t)
    if not ok then return false, tostring(text) end
    local okW, err = pcall(WriteFile, path, text, false)
    if not okW then return false, tostring(err) end
    local back
    pcall(function() back = ReadFile(path) end)
    if back ~= text then return false, "write did not verify: " .. path end
    return true
end

-- The handoff carries the queue, so it is the one file here that is encrypted
-- (AA.SecureFile -> taskmanager_handoff.aa). The request and character list stay
-- plain: the glue scripts read and write them on the character-select screen,
-- where AA does not exist. No SecureFile (offline harness) = plain, as before.
local function readHandoff()
    local SF = AA.SecureFile
    if SF and SF.Read then
        local t = SF.Read(H.HANDOFF)
        return type(t) == "table" and t or nil
    end
    return readJson(H.HANDOFF)
end

local function writeHandoff(t)
    local SF = AA.SecureFile
    if SF and SF.Write then
        if SF.Write(H.HANDOFF, t) then return true end
        return false, "secure write failed: " .. H.HANDOFF
    end
    return writeJson(H.HANDOFF, t)
end

local function lower(s) return tostring(s or ""):lower() end

function H.MyName()
    local nm
    pcall(function()
        nm = UnitName("player")
        if AA.Unwrap then nm = AA.Unwrap(nm) end
    end)
    return type(nm) == "string" and nm or nil
end

-- The game client's major version. load_glue is shared by retail and WoW
-- Forever, so the roster and the swap request both carry it.
function H.Client()
    local v
    pcall(function() v = GetBuildInfo() end)
    return type(v) == "string" and v:match("^(%d+)") or nil
end

-- Retail's character select shows the whole warband from any realm, so a realm
-- means nothing there. WoW Forever's list is still one realm at a time.
function H.AccountWide()
    local n = tonumber(H.Client())
    return n ~= nil and n >= 11
end

-- The roster the glue enumerator (load_glue/aa_charlist.lua) wrote from the
-- character select screen: { realm, client, characters = { {slot, name, realm,
-- client}, ... } }. This client's only, sorted by realm then name. Forever has
-- every realm visited so far; retail has one list, no realms, and each name once
-- (a list the old glue wrote holds it per realm). A character with no client is
-- from the old one-realm list.
function H.Characters()
    local t = readJson(H.CHAR_LIST)
    local out, client, wide, seen = {}, H.Client(), H.AccountWide(), {}
    for _, c in ipairs(t and t.characters or {}) do
        if type(c.name) == "string" and c.name ~= ""
            and (c.client == nil or client == nil or c.client == client)
            and not (wide and seen[lower(c.name)]) then
            seen[lower(c.name)] = true
            out[#out + 1] = { name = c.name, realm = not wide and (c.realm or t.realm) or nil, slot = c.slot }
        end
    end
    table.sort(out, function(a, b)
        local ar, br = tostring(a.realm), tostring(b.realm)
        if ar ~= br then return ar < br end
        return a.name < b.name
    end)
    return out, t and t.realm
end

-- What the Task Manager's dropdown stores: names can repeat across realms.
function H.CharKey(c)
    return c.realm and (c.name .. "-" .. c.realm) or c.name
end

local function installedText(file)
    local ok, raw = pcall(ReadFile, H.GLUE_DIR .. file.name)
    return (ok and type(raw) == "string") and raw or nil
end

-- Both files, carrying their markers: the old enumerator has no marker, and it
-- cannot do what the list now has to.
function H.GlueInstalled()
    for _, f in ipairs(H.GLUE_FILES) do
        local raw = installedText(f)
        if not (raw and raw:find(f.marker, 1, true)) then return false end
    end
    return true
end

-- AA.ReadSource, not ReadFile: a delivered bundle is not on disk.
local function sourceText(dir, name)
    local path = dir .. name
    local text
    if AA.ReadSource then
        pcall(function() text = AA.ReadSource(path) end)
    else
        pcall(function() text = ReadFile(path) end)
    end
    return (type(text) == "string" and text ~= "") and text or nil
end

-- Copy the glue sources shipped with the plugin into /load_glue/. -> ok, err
function H.InstallGlue(sourceDir)
    local texts = {}
    for _, f in ipairs(H.GLUE_FILES) do
        texts[f] = sourceText(sourceDir, f.name)
        if not texts[f] then return false, "cannot read " .. tostring(sourceDir) .. f.name end
    end
    for _, f in ipairs(H.GLUE_FILES) do
        local okW, err = pcall(WriteFile, H.GLUE_DIR .. f.name, texts[f], false)
        if not okW then return false, tostring(err) end
    end
    if not H.GlueInstalled() then return false, "write did not verify" end
    return true
end

-- A swap glue already installed follows the shipped one, so an update reaches
-- the login screen with no second press of the button. Never installs for
-- someone who has not asked. -> true when anything was rewritten.
function H.UpdateGlue(sourceDir)
    if not installedText(H.GLUE_FILES[1]) then return false end
    local changed = false
    for _, f in ipairs(H.GLUE_FILES) do
        local text = sourceText(sourceDir, f.name)
        if text and installedText(f) ~= text then
            pcall(WriteFile, H.GLUE_DIR .. f.name, text, false)
            changed = true
        end
    end
    if changed then AA.Log:Info(LOG, "swap glue updated in load_glue/") end
    return changed
end

-- "Name" or "Name-Realm" -> the roster entry, or nil + why it cannot be chosen,
-- or nil alone for a name the roster does not know.
local function resolve(target)
    local roster = (H.Characters())
    local want, byName = lower(target), {}
    for _, c in ipairs(roster) do
        if lower(H.CharKey(c)) == want then return c end
        if lower(c.name) == want then byName[#byName + 1] = c end
    end
    if #byName > 1 then return nil, target .. " is on more than one realm -- pick it from the Character list" end
    return byName[1]
end

-- Begin a swap: write the glue request and, with `state`, the handoff that
-- carries a queue. No state (Swap now) clears any old handoff instead. Does NOT
-- log out -- the caller does that once both are written. -> ok, err
function H.Begin(targetName, state)
    targetName = tostring(targetName or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if targetName == "" then return false, "no character name" end
    local c, why = resolve(targetName)
    if why then return false, why end
    local realm
    if c then
        targetName, realm = c.name, c.realm
    else
        -- Typed by hand, or a queue saved before retail lost its realms. Realm
        -- names can hold a hyphen, character names cannot.
        local n, r = targetName:match("^([^%-]+)%-(.+)$")
        if n then targetName, realm = n, not H.AccountWide() and r or nil end
    end
    if lower(targetName) == lower(H.MyName()) and not (c and realm and H.SameNameElsewhere(c)) then
        return false, "already on " .. targetName
    end
    local now = time()
    local ok, err
    if state then
        ok, err = writeHandoff({
            character = targetName, from = H.MyName(), writtenAt = now,
            queue = state.queue, resumeStep = state.resumeStep, lap = state.lap,
        })
    else
        ok, err = writeHandoff({ consumed = true, consumedAt = now })
    end
    if not ok then return false, "handoff: " .. tostring(err) end
    ok, err = writeJson(H.REQUEST, { name = targetName, realm = realm, client = H.Client(),
                                     requestedAt = now, done = false })
    if not ok then return false, "glue request: " .. tostring(err) end
    AA.Log:Info(LOG, "swap to %s requested (resume step %s)", targetName, tostring(state and state.resumeStep))
    return true
end

-- Does another realm hold a character with this one's name? Then choosing that
-- name is a real swap, not a swap to yourself.
function H.SameNameElsewhere(c)
    local n = 0
    for _, o in ipairs((H.Characters())) do
        if lower(o.name) == lower(c.name) then n = n + 1 end
    end
    return n > 1
end

-- The logout did not happen: take the request back, or the next logout within
-- the glue's 15 minutes would swap by surprise.
function H.Cancel(why)
    local t = readJson(H.REQUEST)
    if not t or t.done then return end
    t.done, t.ok, t.result, t.reported = true, false, tostring(why), true
    t.finishedAt = time()
    writeJson(H.REQUEST, t)
end

-- In the world as the character a swap asked for: this is the swap's success.
-- Only the character named in the request closes it -- a second client of the
-- same game shares the file.
function H.ConfirmArrival()
    local t = readJson(H.REQUEST)
    local me = H.MyName()
    if not (t and me and not t.done and lower(t.name) == lower(me)) then return false end
    if t.client and H.Client() and t.client ~= H.Client() then return false end
    t.done, t.ok, t.result = true, true, "in world as " .. me
    t.finishedAt, t.reported = time(), true
    writeJson(H.REQUEST, t)
    AA.Log:Info(LOG, "swap to %s arrived", me)
    return true
end

-- A failed swap's reason, once, for the Task Manager to show. nil when the last
-- swap worked, was already shown, or belongs to the other game.
function H.TakeFailure()
    local t = readJson(H.REQUEST)
    if not (t and t.done and t.ok == false and not t.reported) then return nil end
    if t.client and H.Client() and t.client ~= H.Client() then return nil end
    t.reported = true
    writeJson(H.REQUEST, t)
    return string.format("Swap to %s failed: %s", tostring(t.name), tostring(t.result))
end

-- The handoff addressed to THIS character, or nil. Stale ones are ignored.
function H.PendingForMe()
    local t = readHandoff()
    if not (t and t.character) then return nil end
    if (time() - (tonumber(t.writtenAt) or 0)) > H.MAX_AGE then return nil end
    if lower(t.character) ~= lower(H.MyName()) then return nil end
    return t
end

-- Take it (so a later /reload does not resume the queue a second time).
function H.Consume()
    local t = H.PendingForMe()
    if not t then return nil end
    writeHandoff({ consumed = true, character = t.character, consumedAt = time() })
    return t
end

-- === RELOG TO YOURSELF (Settings > Safety, "log back in after", 2026-11-23) ===
-- AA.Safety logs out for a break and comes back as the same character: the glue
-- request names THIS character with a notBefore (the glue does nothing until
-- then, and measures its age limits from it), and a resume record says what to
-- start on arrival. Begin's "already on" refusal stays -- this is a different
-- call. Realm is left out: the select screen opens on the realm just left.
H.RELOG = AA.ROOT .. "config/safety_relog.json"
H.DELAY_MARKER = "AA_SWAP_NOTBEFORE"
H.RELOG_LATE_S = 30 * 60   -- a resume record this long past its notBefore is stale

-- The installed swap glue honours notBefore (an older one would enter at once).
function H.GlueSupportsDelay()
    local raw = installedText(H.GLUE_FILES[1])
    return (raw and raw:find(H.DELAY_MARKER, 1, true)) and true or false
end

-- -> ok, err. Does NOT log out.
function H.BeginRelog(notBefore, resume)
    local me = H.MyName()
    if not me then return false, "the character's name is unreadable" end
    notBefore = tonumber(notBefore)
    if not notBefore then return false, "no notBefore" end
    local now = time()
    local ok, err = writeJson(H.RELOG, { character = me, client = H.Client(), writtenAt = now,
        notBefore = notBefore, script = resume and resume.script, rotation = resume and resume.rotation and true or false,
        reason = resume and resume.reason and tostring(resume.reason) or nil })
    if not ok then return false, "resume record: " .. tostring(err) end
    ok, err = writeJson(H.REQUEST, { name = me, client = H.Client(), requestedAt = now,
                                     notBefore = notBefore, relog = true, done = false })
    if not ok then
        writeJson(H.RELOG, { consumed = true, consumedAt = now })
        return false, "glue request: " .. tostring(err)
    end
    AA.Log:Info(LOG, "relog as %s requested, not before %d s from now", me, notBefore - now)
    return true
end

-- The logout did not happen: take back both files.
function H.CancelRelog(why)
    H.Cancel(why)
    writeJson(H.RELOG, { consumed = true, consumedAt = time(), result = tostring(why) })
end

-- The resume record for THIS character on THIS client, once its break is over.
-- Logging in by hand before notBefore is not the relog: nothing resumes.
function H.PendingRelogForMe()
    local t = readJson(H.RELOG)
    if not (t and t.character and not t.consumed) then return nil end
    if lower(t.character) ~= lower(H.MyName()) then return nil end
    if t.client and H.Client() and t.client ~= H.Client() then return nil end
    local nb, now = tonumber(t.notBefore) or 0, time()
    if now < nb - 5 or (now - nb) > H.RELOG_LATE_S then return nil end
    -- Only a login the GLUE made: its request for this relog carries a press.
    -- A login by hand (no press) or a later swap's request resumes nothing.
    local req = readJson(H.REQUEST)
    if not (req and req.relog and tonumber(req.notBefore) == tonumber(t.notBefore)
            and lower(req.name) == lower(t.character) and (tonumber(req.presses) or 0) > 0) then
        return nil
    end
    return t
end

function H.ConsumeRelog()
    local t = H.PendingRelogForMe()
    if not t then return nil end
    writeJson(H.RELOG, { consumed = true, character = t.character, consumedAt = time() })
    return t
end

-- At load, not from the plugin: Swap now arrives with no plugin loaded, and an
-- unconfirmed request is what the glue would retry. Delayed and repeated
-- because the character's name can read nil this early.
if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
    local tries = 0
    local function confirm()
        tries = tries + 1
        pcall(H.ConfirmArrival)
        if not H.MyName() and tries < 12 then C_Timer.After(5, confirm) end
    end
    C_Timer.After(5, confirm)
end

return H
