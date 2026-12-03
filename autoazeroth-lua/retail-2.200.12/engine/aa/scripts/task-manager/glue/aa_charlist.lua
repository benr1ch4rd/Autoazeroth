-------------------------------------------
-- AA_CHARLIST_GLUE -- AutoAzeroth character list for the character select screen.
-- Installed into /load_glue/ by the Task Manager plugin ("Install swap glue").
--
-- On CharacterSelect this writes the characters on screen into
-- /load_glue/character_list.json, MERGED with what the other game client wrote,
-- so the Task Manager can offer every character by name:
--   { realm, client, characters = { { slot, name, realm, client }, ... } }
-- `client` is the major game version: retail and WoW Forever share this folder.
-- Retail shows the whole warband from any realm, so its one list has no realm.
-- Forever shows one realm at a time, so its realms are merged, and each realm's
-- own entries are replaced whole. Either way a deleted character drops out.
--
-- It runs on the glue screen only and never reads or writes credentials.
-------------------------------------------
if not QuitGame then return end

local J = Utils and Utils.JSON
if not (J and type(ReadFile) == "function" and type(WriteFile) == "function") then return end

local LIST = "/load_glue/character_list.json"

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
local G = glueSlot("charlist")

local function clientId()
    local v = type(GetBuildInfo) == "function" and GetBuildInfo()
    return type(v) == "string" and v:match("^(%d+)") or nil
end

local function accountWide(client)
    local n = tonumber(client)
    return n ~= nil and n >= 11
end

-- Resolve a character's display name for slot `i`, trying the modern table API
-- first, then the classic multi-return global. Returns name string or nil.
local function charName(i)
    local name
    pcall(function()
        if C_CharacterList and type(C_CharacterList.GetCharacterInfo) == "function" then
            local info = C_CharacterList.GetCharacterInfo(i)
            if type(info) == "table" then
                name = info.name
            elseif type(info) == "string" then
                name = info
            end
        end
        if (not name or name == "") and type(GetCharacterInfo) == "function" then
            local n = GetCharacterInfo(i)   -- classic: name is the 1st return
            if type(n) == "string" then name = n end
        end
    end)
    if type(name) == "string" and name ~= "" then return name end
    return nil
end

-- The list on disk minus what this write replaces: this client's whole list on
-- retail, this realm of it on Forever. An entry with no client is the old
-- one-realm format, and goes too.
local function otherRealms(realm, client)
    local out = {}
    local ok, raw = pcall(ReadFile, LIST)
    if not ok or type(raw) ~= "string" or raw == "" then return out end
    local ok2, t = pcall(J.decode, raw)
    if not (ok2 and type(t) == "table" and type(t.characters) == "table") then return out end
    for _, c in ipairs(t.characters) do
        if type(c) == "table" and c.client then
            local mine = c.client == client
            if not mine or (not accountWide(client) and c.realm and c.realm ~= realm) then
                out[#out + 1] = c
            end
        end
    end
    return out
end

function G.writeList()
    if not (CharacterSelect and CharacterSelect.IsVisible and CharacterSelect:IsVisible()) then return end
    local realm = (type(GetServerName) == "function" and GetServerName()) or ""
    local n = (type(GetNumCharacters) == "function" and GetNumCharacters()) or 0
    if type(n) ~= "number" or n <= 0 or realm == "" then return end
    local client = clientId()
    local wide = accountWide(client)

    local chars, names = {}, {}
    for i = 1, n do
        local nm = charName(i)
        if not nm then return end   -- the roster is still loading
        chars[i] = { slot = i, name = nm, realm = not wide and realm or nil, client = client }
        names[i] = nm
    end
    -- Names, not the count: a rename, a re-order or another realm of the same
    -- size all change this.
    local sig = tostring(client) .. "|" .. (wide and "" or realm) .. "|" .. table.concat(names, ",")
    if sig == G.lastSig then return end

    local all = otherRealms(realm, client)
    for i = 1, #chars do all[#all + 1] = chars[i] end
    WriteFile(LIST, J.encode({ realm = realm, client = client, characters = all }), false)
    G.lastSig = sig
end

-- Runs for as long as the glue does: a login queue can hold the character list
-- back for far longer than any fixed polling window.
if type(C_Timer) == "table" and type(C_Timer.After) == "function" and not G.ticker then
    C_Timer.After(2, function()
        G.ticker = C_Timer.NewTicker(3, function() pcall(G.writeList) end)
    end)
end

-- The module record, for tests (the file is also run by the glue loader, which ignores this).
return G
