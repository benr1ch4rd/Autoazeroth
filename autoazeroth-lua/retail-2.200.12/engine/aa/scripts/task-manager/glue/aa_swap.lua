-------------------------------------------
-- AA_SWAP_GLUE -- AutoAzeroth "swap to character" for the character select screen.
-- Installed into /load_glue/ by the Task Manager plugin ("Install swap glue").
--
-- The Task Manager writes /load_glue/aa_swap_request.json
--   { "name": "Cure", "realm": "Kilrogg", "client": "12", "requestedAt": <epoch>, "done": false }
-- and logs out. This changes realm when the character lives on another one (WoW
-- Forever; retail shows the whole warband from any realm, so a realm in its
-- request is ignored), finds the character BY NAME (so a re-ordered or grown roster never enters the
-- wrong slot), selects it and enters the world. The character is NEVER entered
-- from the wrong realm. It never reads or writes credentials and does nothing
-- while no fresh, undone request exists.
--
-- Pressing Enter World is not success. The press is recorded in the request
-- (`presses`, `pressedAt`); AA.TaskHandoff marks it done from inside the world.
-- Still on this screen ENTER_WAIT later means it failed and it is tried again,
-- up to MAX_PRESSES. A press older than PRESS_TTL is never repeated: that was
-- a swap that worked, and a later logout must not send the player back in.
--
-- Same glue environment and the same select/enter calls as reloggerV9.lua.
-- NOTE: if reloggerV9's account_data.json "enabled" is true it ALSO enters the
-- world (its own playerSlot, after waitBeforeEntering + 1-5 s); this file enters
-- after 3-7 s, so it normally wins, but do not run both for swaps.
-------------------------------------------
if not QuitGame then return end

local NoName = ...
local J = Utils and Utils.JSON
if not (J and type(ReadFile) == "function" and type(WriteFile) == "function") then return end

local REQ = "/load_glue/aa_swap_request.json"
local LOGF = "/load_glue/aa_swap.log"
local MAX_AGE = 15 * 60     -- s: an older request is a swap that never got here
local MAX_TRIES = 20        -- CharacterSelect passes without finding the name
local EMPTY_STEP = 0.25     -- the same count, per pass while the roster is still empty
local MAX_REALM_TRIES = 3   -- realm changes before giving up
local REALM_GAP = 15        -- s between two realm changes
local MAX_PRESSES = 3       -- Enter World presses before giving up
local ENTER_WAIT = 30       -- s after a press before it counts as failed
local PRESS_TTL = 120       -- s after a press when the request stops being live

-- The re-run guard (a second run of this file must not start a second ticker) lives
-- as a neutral field on a Blizzard-owned table, NOT as a global of ours: nothing
-- is written to _G. No such table (a test): a private record.
local function glueSlot(key)
    local P = GlueParent or UIParent
    if type(P) ~= "table" then return {} end
    local t = P.layoutState
    if type(t) ~= "table" then t = {}; P.layoutState = t end
    if type(t[key]) ~= "table" then t[key] = {} end
    return t[key]
end
local G = glueSlot("swap")

local function log(msg)
    pcall(function()
        local line = tostring(date()) .. " " .. tostring(msg) .. "\n"
        local exists = (type(FileExists) == "function") and FileExists(LOGF)
        WriteFile(LOGF, line, exists and true or false)
    end)
end
G.log = log

local function clientId()
    local v = type(GetBuildInfo) == "function" and GetBuildInfo()
    return type(v) == "string" and v:match("^(%d+)") or nil
end

local function readRequest()
    local ok, raw = pcall(ReadFile, REQ)
    if not ok or type(raw) ~= "string" or raw == "" then return nil end
    local ok2, t = pcall(J.decode, raw)
    if not (ok2 and type(t) == "table") then return nil end
    if t.done or type(t.name) ~= "string" or t.name == "" then return nil end
    -- AA_SWAP_NOTBEFORE: a relog (Settings > Safety, "log back in after") waits
    -- out its break here, and its age limits run from the end of the break.
    -- AA.TaskHandoff.GlueSupportsDelay looks for that marker before asking.
    local nb = tonumber(t.notBefore)
    if nb and time() < nb then return nil end
    local from = math.max(tonumber(t.requestedAt) or 0, nb or 0)
    if (time() - from) > MAX_AGE then return nil end
    if t.pressedAt and (time() - t.pressedAt) > PRESS_TTL then return nil end
    -- The other game client's request: this folder is shared.
    if t.client and clientId() and t.client ~= clientId() then return nil end
    if (tonumber(clientId()) or 0) >= 11 then t.realm = nil end
    return t
end
G.readRequest = readRequest

local function reset()
    G.enterAt, G.tries, G.realmTries, G.realmAt, G.pickAt = nil, 0, 0, nil, nil
end

local function finish(req, result, ok)
    req.done = true
    req.ok = ok and true or false
    req.result = result
    req.finishedAt = time()
    pcall(function() WriteFile(REQ, J.encode(req), false) end)
    log("swap " .. tostring(req.name) .. ": " .. tostring(result))
    reset()
end

local function charName(i)
    local name
    pcall(function()
        if C_CharacterList and type(C_CharacterList.GetCharacterInfo) == "function" then
            local info = C_CharacterList.GetCharacterInfo(i)
            if type(info) == "table" then name = info.name elseif type(info) == "string" then name = info end
        end
        if (not name or name == "") and type(GetCharacterInfo) == "function" then
            local n = GetCharacterInfo(i)
            if type(n) == "string" then name = n end
        end
    end)
    return (type(name) == "string" and name ~= "") and name or nil
end

local function rosterSize()
    local n = type(GetNumCharacters) == "function" and GetNumCharacters()
    return type(n) == "number" and n or 0
end

-- -> index of `name` on this character select screen, or nil
local function findIndex(name)
    local want = name:lower()
    for i = 1, rosterSize() do
        local nm = charName(i)
        -- "Name-Realm" in a list -> compare the name part only
        if nm and (nm:lower() == want or nm:lower():match("^([^%-]+)") == want) then return i end
    end
    return nil
end
G.findIndex = findIndex

local function realmListVisible()
    if RealmListUI and RealmListUI.IsVisible and RealmListUI:IsVisible() then return true end
    return (RealmList and RealmList.IsVisible and RealmList:IsVisible()) and true or false
end

-- -> the realm list's address for `name`, or nil. Same walk as reloggerV9.lua.
local function realmAddress(name)
    local cats = C_RealmList.GetAvailableCategories()
    for i = 1, #cats do
        local realms = C_RealmList.GetRealmsInCategory(cats[i])
        for j = 1, #realms do
            local nm = C_RealmList.GetRealmInfo(realms[j])
            if type(nm) == "table" then nm = nm.name end
            if nm == name then return realms[j] end
        end
    end
    return nil
end

local function pickRealm(req)
    if G.pickAt and GetTime() < G.pickAt then return end
    local addr = C_RealmList and realmAddress(req.realm)
    if not addr or type(RealmList_OnOk) ~= "function" then
        G.tries = (G.tries or 0) + 1
        if G.tries >= MAX_TRIES then
            return finish(req, "realm " .. req.realm .. " is not on the realm list")
        end
        return
    end
    G.tries = 0
    G.pickAt = GetTime() + REALM_GAP
    log("swap " .. req.name .. ": choosing realm " .. req.realm)
    RealmList.selectedRealm = addr
    if type(RealmList_Update) == "function" then RealmList_Update() end
    RealmList_OnOk()
end

local function changeRealm(req)
    if G.realmAt and GetTime() < G.realmAt then return end
    G.realmTries = (G.realmTries or 0) + 1
    if G.realmTries > MAX_REALM_TRIES then
        return finish(req, "could not reach realm " .. req.realm .. " (still on "
            .. tostring(GetServerName()) .. ")")
    end
    local fn = CharacterSelect_ChangeRealm
        or (CharacterSelectUtil and CharacterSelectUtil.ChangeRealm)
    if type(fn) ~= "function" then
        return finish(req, "this client has no realm change call")
    end
    G.realmAt = GetTime() + REALM_GAP
    log("swap " .. req.name .. ": changing realm to " .. req.realm)
    fn()
end

-- One pass. Public so tools/test_swap_glue.lua can drive it without timers.
function G.tick()
    local req = readRequest()
    if not req then reset(); return end
    if GlueDialog and GlueDialog.IsShown and GlueDialog:IsShown() then return end
    if req.realm and realmListVisible() then return pickRealm(req) end
    if not (CharacterSelect and CharacterSelect.IsVisible and CharacterSelect:IsVisible()) then return end
    if req.realm and req.realm ~= "" and type(GetServerName) == "function"
        and GetServerName() ~= req.realm then
        return changeRealm(req)
    end

    local idx = findIndex(req.name)
    if not idx then
        G.enterAt = nil
        G.tries = (G.tries or 0) + (rosterSize() > 0 and 1 or EMPTY_STEP)
        if G.tries >= MAX_TRIES then
            return finish(req, "not found on this realm's character list (" .. tostring(GetServerName and GetServerName()) .. ")")
        end
        return
    end
    G.tries = 0

    local presses = tonumber(req.presses) or 0
    if req.pressedAt and (time() - req.pressedAt) < ENTER_WAIT then return end
    if presses >= MAX_PRESSES then
        return finish(req, "still on character select after " .. presses .. " tries to enter the world")
    end
    if not G.enterAt then
        G.enterAt = GetTime() + 3 + math.random(0, 4)
        log("swap " .. req.name .. ": found at index " .. idx .. ", entering shortly")
        return
    end
    if GetTime() < G.enterAt then return end
    if type(CharacterSelect_AllowedToEnterWorld) == "function" and not CharacterSelect_AllowedToEnterWorld() then return end
    G.enterAt = nil
    CharacterSelect_SelectCharacter(idx)
    if type(UpdateLastHardwareAction) == "function" then UpdateLastHardwareAction() end
    CharacterSelect_EnterWorld()
    req.presses, req.pressedAt = presses + 1, time()
    pcall(function() WriteFile(REQ, J.encode(req), false) end)
    log("swap " .. req.name .. ": pressed enter world on index " .. idx .. " (try " .. req.presses .. ")")
end

-- A swallowed error here would leave a swap hanging with no reason given.
function G.safeTick()
    local ok, err = pcall(G.tick)
    if not ok and err ~= G.lastError then
        G.lastError = err
        log("error: " .. tostring(err))
    end
end

if type(C_Timer) == "table" and type(C_Timer.After) == "function" and not G.ticker then
    C_Timer.After(3, function()
        G.ticker = C_Timer.NewTicker(1, G.safeTick)
    end)
end

-- The module record, for tests (the file is also run by the glue loader, which ignores this).
return G
