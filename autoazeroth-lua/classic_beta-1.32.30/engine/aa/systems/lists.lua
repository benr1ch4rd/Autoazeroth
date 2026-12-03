-- aa/systems/lists.lua
-- AA.Lists -- the STORE behind the Lists panel. No UI in this file.
--
-- Ported from the persistence semantics of the engine's aa/interface/gui/list.lua.
-- The backend differs (AA.Config's per-character JSON profile instead of
-- AA.Engine.settings.global_lists), the RULES do not:
--
--   * "Master" is a real, always-present, READ-ONLY profile. It is not stored:
--     it is a live view of AA.ListDefaults[def.defaults]. You cannot add to it
--     (list_cannot_add_master), delete entries in it
--     (list_cannot_delete_entries_master) or delete the profile itself
--     (list_cannot_delete_master). Every mutator below returns false + the
--     reason instead, so the caller can SAY why rather than no-op.
--   * A user profile is a flat map of ENTRY ID (as a STRING) -> config table,
--     or `true` for "present, no fields set". String keys are deliberate: a map
--     with only numeric keys round-trips through JSON as an ARRAY and the ids
--     are lost. The engine hit this first (list.lua:2749) and solved it the same way.
--   * Deleting the last user profile falls back to Master, never to nothing.
--
-- STORAGE SHAPE, one blob per list:
--   config path  "lists.<var>"     <var> is a catalog identifier (no dots), so
--                                  it is always a safe Config dot-path segment.
--   value        { activeProfile = "<name>", profiles = { ["<name>"] = {...} } }
--
-- PROFILE NAMES ARE NEVER PART OF THE CONFIG PATH. They are user input and may
-- contain dots, which would silently split into nested Config nodes and lose
-- the profile. They live as table KEYS inside the value instead.
local Host, AA = ...

local json = Host and Host.Utils and Host.Utils.JSON

local Lists = { name = "Lists" }

Lists.MASTER = "Master"

-- Reasons, kept as named constants so the UI and the store cannot drift apart.
Lists.ERR_MASTER_ADD = "Cannot add entries to Master profile!"
Lists.ERR_MASTER_DELETE_ENTRY = "Cannot delete entries in Master profile!"
Lists.ERR_MASTER_DELETE = "Cannot delete Master profile!"
Lists.ERR_MASTER_RESET = "Cannot reset the Master profile -- it is the defaults."
Lists.ERR_NO_PROFILE = "No profile selected!"
Lists.ERR_EXISTS = "Profile already exists! Please choose a different name."
Lists.ERR_NAME = "Please enter a profile name!"
Lists.ERR_NO_DATA = "No data to export!"

local function def(var)
    return AA.ListCatalogByVar and AA.ListCatalogByVar[var]
end

-- The defaults table for a list, or an empty table. Read-only by contract:
-- callers COPY out of it, they never write into it, because it is the same
-- table the Master profile serves and a stray write would corrupt "defaults"
-- for the whole session.
-- === LISTS DECLARED BY A ROTATION, NOT BY OUR CATALOG ====================
--
-- Owner 2026-08-23: "totems to stomp list seems to be empty too? this shouldnt
-- be the case?"
--
-- MEASURED live on a loaded Resto Shaman: the GLOBAL list is fine --
-- AA.ListDefaults.pvpTotems and LN.GetList("pvp_totems") both answer 28 -- but
-- the rotation reads its OWN list (damage-callbacks.lua:12,
-- O.GetList("resto_stomp_totems")) and that answered 0, so Resto never stomped
-- anything.
--
-- Why it is empty: a rotation declares its list through the vendored GUI
-- (Y:List{ var = ..., defaultList = {...} }), which writes BOTH
-- AA.settings.global_lists[var] and AA.listDefaults[var] (gui.lua:1660,1683).
-- Live, `global_lists` holds 16 entries INCLUDING resto_stomp_totems, while
-- `listDefaults` holds only the 15 built-ins -- and not one rotation-declared
-- list appears in it. So the saved container is created and the defaults are
-- not, for every rotation list, not just this one.
--
-- Our Lists then answers from AA.ListDefaults keyed by the CATALOG entry, and a
-- rotation list has no catalog entry at all, so it resolves to {}. Two separate
-- reasons for the same empty answer.
--
-- This closes the second one: when the catalog does not know a var, fall back
-- to whatever the engine registered for it. That fixes every rotation list that
-- registers correctly, now and later, without our catalog having to know their
-- names. aa/data/lists_rotations.lua covers the ones that do not register.
local function engineDefaults(var)
    local LN = AA.Engine
    local t = LN and LN.listDefaults and LN.listDefaults[var]
    return (type(t) == "table") and t or nil
end

function Lists:Defaults(var)
    local d = def(var)
    if not d or not d.defaults then
        return engineDefaults(var)
            or (AA.ListDefaults and AA.ListDefaults[var])
            or {}
    end
    return (AA.ListDefaults and AA.ListDefaults[d.defaults])
        or engineDefaults(var)
        or {}
end

-- The persisted blob for a list. Always returns a table; creates the default
-- shape in memory WITHOUT writing, so merely opening a list does not dirty the
-- config file.
function Lists:Data(var)
    local blob = AA.Config and AA.Config:Get("lists." .. var)
    if type(blob) ~= "table" then blob = {} end
    if type(blob.profiles) ~= "table" then blob.profiles = {} end
    if type(blob.activeProfile) ~= "string" or blob.activeProfile == "" then
        blob.activeProfile = self.MASTER
    end
    -- An activeProfile pointing at a profile that no longer exists (hand-edited
    -- config, or a profile deleted on another character) must not leave the
    -- panel showing an empty list with no explanation.
    if blob.activeProfile ~= self.MASTER and type(blob.profiles[blob.activeProfile]) ~= "table" then
        blob.activeProfile = self.MASTER
    end
    return blob
end

function Lists:_write(var, blob)
    if not AA.Config then return false end
    AA.Config:Set("lists." .. var, blob)
    if AA.Events then AA.Events:Fire("LIST_CHANGED", var) end
    return true
end

function Lists:ActiveProfile(var)
    return self:Data(var).activeProfile
end

function Lists:IsMaster(var)
    return self:ActiveProfile(var) == self.MASTER
end

function Lists:SetActiveProfile(var, name)
    local blob = self:Data(var)
    if name ~= self.MASTER and type(blob.profiles[name]) ~= "table" then
        return false, "No such profile: " .. tostring(name)
    end
    blob.activeProfile = name
    self:_write(var, blob)
    return true
end

-- User profile names, sorted. Master is NOT in here -- it is not stored, and
-- the UI adds it to the top of the picker itself.
function Lists:ProfileNames(var)
    local blob = self:Data(var)
    local out = {}
    for name in pairs(blob.profiles) do out[#out + 1] = name end
    table.sort(out)
    return out
end

-- The entry map the panel renders and (later) rotations would read. For Master
-- this is the DEFAULTS table itself, so callers must treat it as read-only.
function Lists:Entries(var)
    local blob = self:Data(var)
    if blob.activeProfile == self.MASTER then return self:Defaults(var) end
    return blob.profiles[blob.activeProfile] or {}
end

function Lists:EntryCount(var)
    local n = 0
    for _ in pairs(self:Entries(var)) do n = n + 1 end
    return n
end

-- Copy the defaults into a fresh, WRITABLE map with string keys.
function Lists:_defaultsCopy(var)
    local out = {}
    for id, data in pairs(self:Defaults(var)) do
        out[tostring(id)] = data
    end
    return out
end

function Lists:CreateProfile(var, name, startEmpty)
    name = tostring(name or ""):match("^%s*(.-)%s*$")
    if name == "" then return false, self.ERR_NAME end
    if name == self.MASTER then return false, self.ERR_EXISTS end
    local blob = self:Data(var)
    if blob.profiles[name] then return false, self.ERR_EXISTS end
    blob.profiles[name] = startEmpty and {} or self:_defaultsCopy(var)
    blob.activeProfile = name
    self:_write(var, blob)
    return true
end

function Lists:DeleteProfile(var, name)
    name = name or self:ActiveProfile(var)
    if not name then return false, self.ERR_NO_PROFILE end
    if name == self.MASTER then return false, self.ERR_MASTER_DELETE end
    local blob = self:Data(var)
    if not blob.profiles[name] then return false, self.ERR_NO_PROFILE end
    blob.profiles[name] = nil
    -- Fall back to the first remaining user profile, else Master. Master always
    -- exists, so a list can never end up with nothing selected.
    local nextName
    for other in pairs(blob.profiles) do nextName = other; break end
    blob.activeProfile = nextName or self.MASTER
    self:_write(var, blob)
    return true, blob.activeProfile
end

-- Reset the ACTIVE profile back to the shipped defaults. Refuses on Master:
-- Master IS the defaults, so "reset" there is a no-op pretending to be an
-- action.
function Lists:ResetProfile(var)
    local blob = self:Data(var)
    local name = blob.activeProfile
    if not name then return false, self.ERR_NO_PROFILE end
    if name == self.MASTER then return false, self.ERR_MASTER_RESET end
    blob.profiles[name] = self:_defaultsCopy(var)
    self:_write(var, blob)
    return true, name
end

-- id may be a number or a numeric string; it is always STORED as a string.
-- config == nil or an empty table is stored as `true` ("entry present, no
-- fields"), which is the shape the defaults use and the shape rotations expect.
function Lists:SetEntry(var, id, config)
    local blob = self:Data(var)
    if blob.activeProfile == self.MASTER then return false, self.ERR_MASTER_ADD end
    local profile = blob.profiles[blob.activeProfile]
    if type(profile) ~= "table" then
        profile = {}
        blob.profiles[blob.activeProfile] = profile
    end
    if type(config) ~= "table" or next(config) == nil then
        profile[tostring(id)] = true
    else
        profile[tostring(id)] = config
    end
    self:_write(var, blob)
    return true
end

function Lists:HasEntry(var, id)
    local entries = self:Entries(var)
    return entries[tostring(id)] ~= nil or entries[tonumber(id) or -1] ~= nil
end

function Lists:DeleteEntry(var, id)
    local blob = self:Data(var)
    if blob.activeProfile == self.MASTER then return false, self.ERR_MASTER_DELETE_ENTRY end
    local profile = blob.profiles[blob.activeProfile]
    if type(profile) ~= "table" then return false, self.ERR_NO_PROFILE end
    -- Belt and braces: a profile imported from an older blob may carry numeric
    -- keys, so clear both spellings rather than leaving a ghost row behind.
    profile[tostring(id)] = nil
    local n = tonumber(id)
    if n then profile[n] = nil end
    self:_write(var, blob)
    return true
end

-- ===================== Import / export =====================
--
-- AA OWNS ITS FORMAT. Engine exports encode a profile before encrypting it,
-- which needs their crypto and their clipboard native; neither is available
-- here and copying them would re-couple us to the engine we are porting off.
-- The AA format is deliberately boring and inspectable:
--
--     AAL1:<base64 of the JSON object>
--
-- Import also accepts bare JSON, so a hand-written list pasted straight in
-- works. It does NOT accept an engine export string -- there is no key for it --
-- and says so rather than failing with a parse error.

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function b64encode(data)
    local out = {}
    local n = #data
    local i = 1
    while i <= n do
        local a = data:byte(i) or 0
        local b = data:byte(i + 1)
        local cc = data:byte(i + 2)
        local num = a * 65536 + (b or 0) * 256 + (cc or 0)
        local c1 = math.floor(num / 262144) % 64
        local c2 = math.floor(num / 4096) % 64
        local c3 = math.floor(num / 64) % 64
        local c4 = num % 64
        out[#out + 1] = B64:sub(c1 + 1, c1 + 1)
        out[#out + 1] = B64:sub(c2 + 1, c2 + 1)
        out[#out + 1] = b and B64:sub(c3 + 1, c3 + 1) or "="
        out[#out + 1] = cc and B64:sub(c4 + 1, c4 + 1) or "="
        i = i + 3
    end
    return table.concat(out)
end

local B64REV = {}
for i = 1, #B64 do B64REV[B64:sub(i, i)] = i - 1 end

local function b64decode(str)
    str = tostring(str):gsub("[^A-Za-z0-9+/=]", "")
    local out = {}
    local i = 1
    while i <= #str do
        local c1 = B64REV[str:sub(i, i)]
        local c2 = B64REV[str:sub(i + 1, i + 1)]
        local ch3, ch4 = str:sub(i + 2, i + 2), str:sub(i + 3, i + 3)
        local c3, c4 = B64REV[ch3], B64REV[ch4]
        if not c1 or not c2 then return nil end
        local num = c1 * 262144 + c2 * 4096 + (c3 or 0) * 64 + (c4 or 0)
        out[#out + 1] = string.char(math.floor(num / 65536) % 256)
        if ch3 ~= "=" and c3 then out[#out + 1] = string.char(math.floor(num / 256) % 256) end
        if ch4 ~= "=" and c4 then out[#out + 1] = string.char(num % 256) end
        i = i + 4
    end
    return table.concat(out)
end

Lists.PREFIX = "AAL1:"

-- Export the ACTIVE profile (Master exports the defaults, matching the engine).
-- Returns the string, or nil + reason.
function Lists:Export(var)
    if not json then return nil, "No JSON encoder available" end
    local src = self:Entries(var)
    local flat = {}
    local any = false
    for id, data in pairs(src) do
        -- An empty table serialises as an ambiguous {}/[]; `true` is what the
        -- rest of the pipeline already means by "no fields set".
        if type(data) == "table" and next(data) == nil then
            flat[tostring(id)] = true
        else
            flat[tostring(id)] = data
        end
        any = true
    end
    if not any then return nil, self.ERR_NO_DATA end
    local ok, encoded = pcall(json.encode, flat)
    if not ok or type(encoded) ~= "string" then return nil, "Encode failed" end
    return self.PREFIX .. b64encode(encoded)
end

-- Import a blob into a NEW profile. Refuses to overwrite an existing name --
-- silently replacing someone's list is not a thing an Import button should do.
-- Returns entryCount, or nil + reason.
function Lists:Import(var, name, blob)
    if not json then return nil, "No JSON decoder available" end
    name = tostring(name or ""):match("^%s*(.-)%s*$")
    if name == "" then return nil, self.ERR_NAME end
    if name == self.MASTER then return nil, self.ERR_EXISTS end
    local data = self:Data(var)
    if data.profiles[name] then return nil, self.ERR_EXISTS end

    blob = tostring(blob or ""):match("^%s*(.-)%s*$")
    if blob == "" then return nil, "Please paste the import data!" end

    local body
    if blob:sub(1, #self.PREFIX) == self.PREFIX then
        body = b64decode(blob:sub(#self.PREFIX + 1))
        if not body then return nil, "Import string is corrupt (bad base64)." end
    elseif blob:sub(1, 1) == "{" or blob:sub(1, 1) == "[" then
        body = blob
    else
        return nil, "Unrecognised import data. Expected an " .. self.PREFIX
            .. " string or raw JSON. Foreign engine export strings are not supported."
    end

    local ok, decoded = pcall(json.decode, body)
    if not ok or type(decoded) ~= "table" then
        return nil, "Failed to parse import data! Make sure it is valid JSON."
    end

    -- Fill in missing fields from the schema's defaults, exactly as the engine's
    -- ImportList does -- an export from an older schema must not land as a pile
    -- of entries with half their columns absent.
    local d = def(var)
    local defaults = {}
    for _, field in ipairs((d and d.fields) or {}) do
        if field.default ~= nil then defaults[field.key] = field.default end
    end

    local validated, count = {}, 0
    for id, cfg in pairs(decoded) do
        count = count + 1
        local valid = {}
        if type(cfg) == "table" then
            for k, v in pairs(cfg) do valid[k] = v end
        end
        for k, v in pairs(defaults) do
            if valid[k] == nil then valid[k] = v end
        end
        if next(valid) == nil then valid = true end
        validated[tostring(id)] = valid
    end

    data.profiles[name] = validated
    data.activeProfile = name
    self:_write(var, data)
    return count
end

-- === ENGINE-FACING INDEX (de-merge) ======================================
--
-- The engine reads its lists through GetList(var), and until now the ONLY
-- implementation lived in aa/ported/interface/gui/list.lua:3338 -- a GUI file.
-- That is why the strategy document lists interface/gui/tabs/lists.lua as a hard
-- blocker on deleting the GUI: two engine files would crash outright without it,
--   aa/ported/objects/cooldowns.lua:76   GetList("cooldowns").byClass[...]
--   aa/ported/aura/purge.lua:24          GetList(listVar).bySchool
-- A rotation's cooldown and purge logic depending on a settings window is
-- backwards; this moves the data path into AA and leaves the window as nothing
-- but an editor.
--
-- AA ALREADY OWNED EVERY PIECE. AA.ListCatalog carries the field definitions
-- (with `index = true` markers), aa/data/lists_*.lua carry the defaults, and
-- Lists:Entries(var) already resolves the active profile. Only the indexing
-- step lived on the other side.

-- Fields the catalog marks for indexing, e.g. { "class", "school" }.
function Lists:IndexFields(var)
    local def = AA.ListCatalogByVar and AA.ListCatalogByVar[var]
    local out = {}
    if not (def and def.fields) then return out end
    for _, f in ipairs(def.fields) do
        if f.index and f.key then out[#out + 1] = f.key end
    end
    return out
end

-- Build the indexed view. Faithful to buildCachedList (list.lua:131):
--   * every entry keyed by BOTH its numeric and string id, because callers use
--     whichever they happen to hold;
--   * one "by<Field>" index per indexed field;
--   * nested indexes for each subsequent field, so byClass[c].bySchool[s] works.
local function buildIndexed(entries, indexFields)
    local out = {}
    for id, data in pairs(entries) do
        local numeric = tonumber(id) or id
        out[numeric] = data
        if tostring(numeric) ~= tostring(id) then out[id] = data end
    end

    for i = 1, #indexFields do
        local key = indexFields[i]
        local indexName = "by" .. key:sub(1, 1):upper() .. key:sub(2)
        local index = {}
        for id, data in pairs(entries) do
            local value = (type(data) == "table") and data[key] or nil
            if value ~= nil then
                index[value] = index[value] or {}
                index[value][tonumber(id) or id] = data
                for j = i + 1, #indexFields do
                    local nk = indexFields[j]
                    local nv = (type(data) == "table") and data[nk] or nil
                    if nv ~= nil then
                        local nName = "by" .. nk:sub(1, 1):upper() .. nk:sub(2)
                        index[value][nName] = index[value][nName] or {}
                        index[value][nName][nv] = index[value][nName][nv] or {}
                        index[value][nName][nv][tonumber(id) or id] = data
                    end
                end
            end
        end
        out[indexName] = index
    end
    return out
end

-- Cached per var+profile. The engine calls this from combat code -- purge and
-- cooldown checks -- so rebuilding the index on every call would put a full
-- table walk on the rotation's hot path.
Lists._indexCache = Lists._indexCache or {}

function Lists:GetList(var)
    local profile = self:ActiveProfile(var) or self.MASTER
    local byVar = self._indexCache[var]
    if byVar and byVar[profile] then return byVar[profile] end

    local built = buildIndexed(self:Entries(var) or {}, self:IndexFields(var))
    self._indexCache[var] = self._indexCache[var] or {}
    self._indexCache[var][profile] = built
    return built
end

-- Called whenever a list is edited. Drops the cache so the next GetList rebuilds.
function Lists:InvalidateIndex(var)
    if var then self._indexCache[var] = nil else self._indexCache = {} end
end

-- A PROFILE LOAD OR SWITCH CHANGES THE STORED LISTS UNDER THE INDEX. The cache
-- is keyed by var + active profile NAME, and is otherwise dropped only by an
-- edit; a list first read before the character's profile loaded (or kept across
-- a switch to a character whose same-named profile differs) kept answering from
-- the old contents. Dropped on CONFIG_PROFILE_CHANGED; the next GetList rebuilds.
if AA.Events and AA.Events.On then
    AA.Events:On("CONFIG_PROFILE_CHANGED", function()
        pcall(function() Lists:InvalidateIndex() end)
    end)
end

-- === CONTRACT SEAM =======================================================
--
-- Same technique as aa/core/crypto.lua and aa/core/actors.lua: AA owns the
-- implementation, the engine-facing name is repointed at it. Every existing
-- caller inside the ported tree keeps working untouched, and the GUI stops being
-- load-bearing for anything but editing.
function Lists:InstallEngineSeam(LN)
    LN = LN or AA.Engine
    if type(LN) ~= "table" then return false end
    LN.GetList = function(var) return Lists:GetList(var) end
    LN.updateListCache = function(var) Lists:InvalidateIndex(var) end
    return true
end

-- === RE-INSTALL AFTER THE WALK, OR THE SEAM LOSES ========================
--
-- engine_host.lua:619 installs this seam BEFORE the multi-pass module load,
-- deliberately, so combat code (aa/ported/objects/cooldowns.lua,
-- aa/ported/aura/purge.lua) has GetList the moment it is needed. Its comment
-- says that makes AA "the source of truth" -- but it does not, because
-- aa/ported/interface/gui/list.lua:3346 does `function AA.GetList(varName)`
-- DURING the walk and simply overwrites it.
--
-- MEASURED live, 2.187.4, immediately after this file started resolving
-- rotation lists correctly:
--     AA.ListDefaults.resto_stomp_totems   = 17
--     Lists:Entries("resto_stomp_totems")  = 17   <- ours is right
--     LN.GetList("resto_stomp_totems")     =  0   <- the vendored one answered
--     LN.GetList("pvp_totems")             = 28   <- and it works for lists IT knows
--
-- The vendored implementation reads AA.listDefaults, which never receives
-- rotation-declared lists, so every one of them answers empty no matter what
-- our side resolves. The owner's Resto Shaman therefore never stomped a totem.
--
-- Re-installing on AA_ENGINE_LOADED puts ours back after the overwrite. That
-- event is fired by aa/systems/engine_settings.lua:322 and is the established
-- hook for exactly this ordering problem -- aa/systems/copy_box.lua:195 uses it
-- for the same reason. It is used INSTEAD of moving the original install
-- because engine_host.lua is in pack_engine's LOADER_SET, and changing a loader
-- file forces a re-ship to every user for what is a load-order bug.
if AA.Events and AA.Events.On then
    AA.Events:On("AA_ENGINE_LOADED", function()
        local ok = pcall(function() Lists:InstallEngineSeam(AA.Engine) end)
        if ok and AA.Log then
            AA.Log:Debug("Lists", "GetList seam re-installed after the engine walk.")
        end
    end)
end

-- === THE LIST IS NOT THE TOTEM-STOMP BUG. STOP FIXING IT. ================
--
-- Owner, 2026-09-05: "totem stomp is still a big issue, the list of totems is
-- never put into the list so it never destroys them" -- the third report against
-- the two fixes above. MEASURED live the same day, build 2.187.114, on the
-- loaded rotation (advanced/priest/discipline, which reads the GLOBAL
-- "pvp_totems" list, not a rotation-declared one):
--
--     AA.Engine.GetList("pvp_totems")       28 keys; [5913] and [60561] present
--     AA.Lists:EntryCount("pvp_totems")     28, active profile Master
--     AA.ListDefaults.pvpTotems             28
--     AA.Engine.listDefaults.pvp_totems     28
--     the character's config file has no `lists` node at all, so nothing
--     overrides Master
--     boot log carries "GetList seam re-installed after the engine walk"
--
-- So both fixes above are live and correct, and the list the rotation reads is
-- FULL. The engine's totems bucket is filtered through GetList("pvp_totems")
-- (aa/ported/utils/unit.lua:881) and it was full too -- aa/systems/bot_move.lua
-- logged "totems=3 best=Earthgrab Totem hp=23099 d=3.5" for twenty unbroken
-- seconds in that session's arena, while nothing was ever stomped.
--
-- The remaining cause is the HP BAND the rotation asks with, and it is vendored
-- (read-only). The reasoning, the numbers and the diagnostic that will name the
-- refusing band next time live above bindEngineContract in aa/systems/
-- bot_move.lua. A third list fallback here would be a third fix to a working
-- system.
AA.Lists = Lists
return Lists
