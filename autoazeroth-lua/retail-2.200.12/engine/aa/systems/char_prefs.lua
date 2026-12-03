-- aa/systems/char_prefs.lua
-- WHOSE CHOICE IS IT? The identity and the per-character record that
-- aa/systems/rotation_prefs.lua and aa/systems/script_prefs.lua both keep
-- their star / heart state in.
--
-- Owner, 2026-10-13: "if I auto-load a favourite warrior rotation, then switch
-- to a rogue and favourite + auto-load a rogue rotation, the rotations are not
-- being saved per character -- a loaded warrior rotation will auto load on any
-- other class."
--
-- Stars and hearts used to be plain keys of the character profile
-- ("autoload.rotation", "autoload.script", ...). The profile FILE is per
-- Name-Realm, but what is IN it is not reliably that character's own:
--   * Config:UseCharacterProfile SEEDS a character that has no file yet with
--     whatever is in memory -- on a character switch that is the previous
--     character's entire profile, stars included;
--   * Config:CopyProfileFrom copies another character's profile wholesale;
--   * a deleted and re-created character reuses its old Name-Realm.
--
-- So a choice that must belong to ONE character is kept in a record keyed by
-- that character's GUID -- the one identity that survives all three, where
-- Name-Realm (what the profile itself is keyed by) survives none of them:
--
--   <section> = { chars = { [guid] = { class = "ROGUE", ...the owner's fields } } }
--
-- A copied or seeded profile carries OTHER characters' records along, and they
-- are inert: nothing reads a record whose key is not this character's GUID.
--
-- Loaded by load_engine.lua immediately before rotation_prefs.lua. A bundle
-- file, not a loader file: it ships with the engine.
local Host, AA = ...

local CP = {}

-- Every section that keeps per-character records. ForeignRecord looks in all
-- of them: another character's record in ANY of them is evidence about the
-- whole profile.
CP.SECTIONS = { "rotation_prefs", "script_prefs" }

-- Same two-entry map as aa/ui/panels/rotations.lua and
-- aa/core/engine_delivery.lua: the client's class token has no underscore.
local CLASS_FOLDER = { DEATHKNIGHT = "death_knight", DEMONHUNTER = "demon_hunter" }

-- "Beast Mastery" -> "beast_mastery", the rotations panel's rule for a folder.
local function specFolder(specName)
    return (tostring(specName):lower():gsub("[^%w]+", "_"):gsub("^_+", ""):gsub("_+$", ""))
end

-- Do the client's specs mean anything? Only on retail: Classic reports one
-- pseudo-spec named after the class (see the panel's clientSpecsAreReal), and
-- its bundles live in folders that are not specs at all ("leveling"). Unknown
-- counts as retail, as it does there.
local function specsAreReal()
    local F = AA.Flavour
    local current = (F and F.Get and F:Get()) or "retail"
    return current == "retail"
end

local function unwrap(v) if AA.Unwrap then return AA.Unwrap(v) end return v end
local function unwrapNum(v) if AA.UnwrapNum then return AA.UnwrapNum(v) end return v end

-- Who is logged in. Returns nil when the GUID or the class cannot be read.
-- That is "not known YET", never "no character": callers wait or decline,
-- they do not fall back to a guess. There is deliberately NO Name-Realm
-- fallback for the key -- a record written under a name and read back under a
-- GUID would be a second, silent way to lose (or leak) a choice.
--
--   key        the GUID
--   class      the class token ("ROGUE");  folder = its rotation folder
--   specByFolder   { elemental = 262, ... }  (retail; empty elsewhere)
--   specId / specFolder   the CURRENT spec, nil when the character has none
--   specReady  false while the current spec is simply not readable yet
local function readIdentity()
    local guid, class
    pcall(function() guid = unwrap(UnitGUID("player")) end)
    pcall(function() local _, token = UnitClass("player"); class = unwrap(token) end)
    if type(guid) ~= "string" or guid == "" then return nil end
    if type(class) ~= "string" or class == "" then return nil end
    class = class:upper()
    local id = {
        key = guid, class = class,
        folder = CLASS_FOLDER[class] or class:lower(),
        specByFolder = {}, specReady = true,
    }
    if not specsAreReal() then return id end

    local idx
    local byIndex = {}
    pcall(function()
        local n = unwrapNum(GetNumSpecializations and GetNumSpecializations())
        if type(n) ~= "number" then return end
        for i = 1, n do
            local sid, sname = GetSpecializationInfo(i)
            sid, sname = unwrapNum(sid), unwrap(sname)
            if type(sid) == "number" and sid > 0 and type(sname) == "string" and sname ~= "" then
                local folder = specFolder(sname)
                id.specByFolder[folder] = sid
                byIndex[i] = { id = sid, folder = folder }
            end
        end
        idx = unwrapNum(GetSpecialization and GetSpecialization())
    end)
    if type(idx) ~= "number" then
        id.specReady = false            -- a question, not "no spec"
    elseif byIndex[idx] then
        id.specId, id.specFolder = byIndex[idx].id, byIndex[idx].folder
    end
    -- A numeric index with no spec behind it (the low-level "no spec yet"
    -- sentinel) is a definite answer: this character has no spec.
    return id
end

-- Read FRESH -- the character can change under a live session, and a cached
-- identity is exactly how one character's choice ends up applied to another.
--
-- The one exception: the panels ask about every row, twice, inside a sort
-- comparator -- thousands of calls in one frame. The answer is reused WITHIN a
-- frame (same GetTime()) and no longer.
function CP:Identity()
    local now
    pcall(function() now = GetTime and GetTime() end)
    if type(now) == "number" and self._idAt == now and self._id then return self._id end
    local id = readIdentity()
    self._id, self._idAt = id, (id and type(now) == "number") and now or nil
    return id
end

-- === THE BOUNDED WAIT ====================================================
--
-- An auto-load cannot act until it knows whose choice it is acting on. Returns
-- the identity when it is readable. Otherwise returns nil and EITHER queues
-- one more call of `retry` a second from now, OR -- after WAIT_TRIES of those
-- -- gives up with ONE Warn and returns nil, true. Giving up leaves the bot
-- exactly where it is when nothing is starred.
--
-- `state` is the caller's own table: it carries the attempt count, so a fresh
-- table is a fresh budget (a new login, a character switch).
local WAIT_TRIES, WAIT_STEP = 10, 1.0

function CP:IdentityOrWait(state, retry, system, what, needSpec)
    local id = self:Identity()
    if id and (id.specReady or not needSpec) then return id end
    if state.waiting then return nil, false end
    state.tries = (state.tries or 0) + 1
    if state.tries > WAIT_TRIES then
        if not state.warned then
            state.warned = true
            AA.Log:Warn(system, "auto-load: this character's identity was not readable "
                .. "after %d attempts, so no %s auto-loaded.", WAIT_TRIES, what)
        end
        return nil, true
    end
    state.waiting = true
    C_Timer.After(WAIT_STEP, function()
        state.waiting = false
        pcall(retry)
    end)
    return nil, false
end

-- === RECORDS =============================================================

-- This character's record in `section`, or nil when there is none -- or when
-- the one stored under this GUID is for another class, which is not ours.
function CP:Stored(section, id)
    local root = AA.Config:Get(section)
    local chars = type(root) == "table" and root.chars
    local rec = type(chars) == "table" and chars[id.key]
    if type(rec) ~= "table" or rec.class ~= id.class then return nil end
    return rec
end

function CP:Store(section, id, rec)
    local root = AA.Config:Get(section)
    if type(root) ~= "table" then root = {} end
    if type(root.chars) ~= "table" then root.chars = {} end
    rec.class = id.class
    root.chars[id.key] = rec
    AA.Config:Set(section, root)
end

-- Is AA.Config pointed at a character's own profile file yet? Before that it
-- is the shared "default" profile, and a migration written there would be the
-- leak all over again.
function CP:Bound()
    local C = AA.Config
    local bound = C and C.BoundCharacter and C:BoundCharacter()
    return bound ~= nil and bound ~= ""
end

-- Does this profile hold a record for a character that is NOT `id`, in any
-- section? That is the fingerprint of a profile that was seeded or copied
-- from someone else: a profile only ever gains a record when its own
-- character is logged in, so a foreign one means the CONTENT came from
-- another character -- and so, quite possibly, did its legacy keys.
function CP:ForeignRecord(id)
    for i = 1, #self.SECTIONS do
        local root = AA.Config:Get(self.SECTIONS[i])
        local chars = type(root) == "table" and root.chars
        if type(chars) == "table" then
            for key in pairs(chars) do
                if key ~= id.key then return true end
            end
        end
    end
    return false
end

AA.CharPrefs = CP
return CP
