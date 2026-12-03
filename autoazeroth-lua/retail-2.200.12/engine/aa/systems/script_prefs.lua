-- aa/systems/script_prefs.lua
-- Per-character auto-load (star), favourite (heart) and hidden state for
-- SCRIPTS. Twin of aa/systems/rotation_prefs.lua -- same semantics, different
-- config keys, so both tabs behave identically:
--
--   STAR  = auto-load, SINGLE-SELECT. One script or none. Setting a new one
--           replaces the old; clicking the filled star clears it.
--   HEART = favourite, MULTI-SELECT. Any number, independent of the star.
--   HIDDEN = per-slug, hides a script from the default list (V1 parity).
--
-- The star, the plugin stars and the hearts live in this character's own
-- record (AA.CharPrefs, keyed by GUID) -- see "WHOSE STAR IS IT" below.
-- HIDDEN is still a plain profile key: it only filters a list.
local Host, AA = ...

local Prefs = {}

-- === WHOSE STAR IS IT ====================================================
--
-- Same leak as the rotation star (owner, 2026-10-13; aa/systems/char_prefs.lua
-- has the three routes): "autoload.script", "autoload.plugins" and
-- "favourites.scripts" were plain keys of the character profile, and a
-- character with no profile file yet is SEEDED with the previous character's
-- whole profile. A bank alt then logged in and auto-loaded the main's
-- questing script -- which, unlike a rotation, WALKS THE CHARACTER OFF.
-- Reproduced offline: tools/test_script_prefs_per_character.lua section 1.
--
--   script_prefs = { chars = { [guid] = {
--       class      = "ROGUE",              -- whose record this is
--       autoload   = "questing",           -- the one starred script, or ""
--       plugins    = { [slug] = true },    -- starred plugins (multi-select)
--       favourites = { [slug] = true },
--       migrated   = true,                 -- legacy keys already considered
--   } } }
--
-- THE OLD KEYS ARE READ ONCE AND NEVER WRITTEN AGAIN. See migrate().
local CP = AA.CharPrefs
local SECTION = "script_prefs"
local LEGACY_STAR, LEGACY_PLUGINS, LEGACY_HEARTS =
    "autoload.script", "autoload.plugins", "favourites.scripts"

local function emptyRecord()
    return { autoload = "", plugins = {}, favourites = {} }
end

local function storedRecord(id)
    local rec = CP:Stored(SECTION, id)
    if not rec then return nil end
    if type(rec.autoload) ~= "string" then rec.autoload = "" end
    if type(rec.plugins) ~= "table" then rec.plugins = {} end
    if type(rec.favourites) ~= "table" then rec.favourites = {} end
    return rec
end

-- === MIGRATION OFF THE PROFILE-WIDE KEYS ================================
--
-- A rotation names its class, so the rotation migration can ask "is this star
-- for a character like me?". A script cannot be asked that: manifests declare
-- only @flavours (script_manager.lua's flavourAllows) -- no class, no role --
-- and the profile tree is already per flavour, so every legacy script value
-- "fits" every character that can read it. The question that CAN be asked is
-- whether this PROFILE is this character's own or a copy of someone else's:
--
--   * The profile holds a record for ANOTHER character (any section -- see
--     CP:ForeignRecord). A profile only gains a record while its own
--     character is logged in, so that is the fingerprint of a seed, a
--     "copy settings from", or a re-created character reusing a name. The
--     legacy values cannot be told from the source's  ->  ADOPT NOTHING.
--     That is the owner's case: every character seeded from now on carries
--     its source's record, because the source's auto-resume wrote one.
--
--   * No foreign record  ->  ADOPT ALL THREE as this character's. This is
--     every existing user's first login on the new build: their star keeps
--     working without re-starring.
--
-- THE HONEST GAP: a profile seeded BEFORE this build has no records at all
-- and is byte-for-byte what an owned one looks like, so its values are
-- adopted too. Nothing on disk tells the two apart, the values are
-- class-neutral, and refusing them would un-star every existing user to
-- spare the few who were seeded -- who can un-star once, and it now sticks.
--
-- The legacy keys are LEFT IN PLACE and never written again: an older build
-- reading this profile keeps working, and a later copy of it is still judged
-- by the rule above. `migrated` on the record is what stops a star the user
-- later REMOVED from being re-adopted on the next login.
local function migrate(id)
    local rec = emptyRecord()
    rec.migrated = true
    if not CP:ForeignRecord(id) then
        local star = AA.Config:Get(LEGACY_STAR, "")
        if type(star) == "string" then rec.autoload = star end
        local plugins = AA.Config:Get(LEGACY_PLUGINS)
        if type(plugins) == "table" then
            for slug, on in pairs(plugins) do
                if on == true and type(slug) == "string" then rec.plugins[slug] = true end
            end
        end
        local hearts = AA.Config:Get(LEGACY_HEARTS)
        if type(hearts) == "table" then
            for slug, on in pairs(hearts) do
                if on == true and type(slug) == "string" then rec.favourites[slug] = true end
            end
        end
    end
    CP:Store(SECTION, id, rec)
    return rec
end

-- The record to READ, plus the identity it was read for. Never nil: an
-- unreadable identity reads as an empty record (nothing starred) with a nil
-- identity -- "not known yet" must never be answered with someone's star.
local function record(id)
    id = id or CP:Identity()
    if not id then return emptyRecord(), nil end
    local rec = storedRecord(id)
    if rec and rec.migrated then return rec, id end
    -- Only once the profile is BOUND to a character: before that AA.Config is
    -- the shared "default" profile and a migration written there would be the
    -- leak again.
    if CP:Bound() then
        if not rec then return migrate(id), id end
        rec.migrated = true     -- a record written before the bind: keep it
        CP:Store(SECTION, id, rec)
        return rec, id
    end
    return rec or emptyRecord(), id
end

-- The record to WRITE, or nil (with a Warn) when we do not know whose it is.
local function writable(what)
    local id = CP:Identity()
    if not id then
        AA.Log:Warn("ScriptPrefs", "%s not saved: this character's identity is not readable yet.", what)
        return nil
    end
    local rec = record(id)
    return rec, id
end

-- === STAR: auto-load (single-select) =====================================

function Prefs:GetAutoload()
    return record().autoload
end

function Prefs:IsAutoload(slug)
    if not slug or slug == "" then return false end
    return self:GetAutoload() == slug
end

function Prefs:SetAutoload(slug)
    slug = slug or ""
    local rec, id = writable("auto-load choice")
    if not rec then return end
    if rec.autoload == slug and slug ~= "" then
        slug = ""   -- clicking the filled star again un-stars it
    end
    rec.autoload = slug
    CP:Store(SECTION, id, rec)
    AA.Events:Fire("SCRIPT_PREFS_CHANGED")
end

-- === STAR (plugins): auto-load, MULTI-select =============================
-- Plugins load ADDITIVELY (ScriptManager keeps them in a separate _plugins set),
-- so unlike the single-select SCRIPT auto-load above, ANY number of plugins can
-- be starred to auto-load on login. Stored as a set, exactly like favourites.
--
-- DEFAULT-ON PLUGINS (owner, 2026-11-09: "a new plugin that is automatically
-- loaded for all users"). A slug in DEFAULT_PLUGINS is starred for every
-- character until that character clicks its star off, which is stored as an
-- explicit `false` -- so the opt-out sticks and a later click turns it back on.
-- No other plugin changes: an absent entry is still "not starred".
-- The record is only read once the character is known (AutoResume waits for
-- the identity), so a default never acts on "nobody yet".
Prefs.DEFAULT_PLUGINS = {
    ["object-recorder/"] = true,   -- AANav object review: aa/scripts/object-recorder/
}

local function pluginOn(plugins, slug)
    local v = plugins[slug]
    if v == nil then return Prefs.DEFAULT_PLUGINS[slug] == true end
    return v == true
end

function Prefs:IsPluginAutoload(slug)
    if not slug or slug == "" then return false end
    return pluginOn(record().plugins, slug)
end

function Prefs:TogglePluginAutoload(slug)
    if not slug or slug == "" then return end
    local rec, id = writable("plugin auto-load choice")
    if not rec then return end
    if pluginOn(rec.plugins, slug) then
        -- A default plugin remembers the opt-out; any other just loses its star.
        -- (not `x and false or nil`: that is always nil)
        if Prefs.DEFAULT_PLUGINS[slug] then rec.plugins[slug] = false else rec.plugins[slug] = nil end
    else
        rec.plugins[slug] = true
    end
    CP:Store(SECTION, id, rec)
    AA.Events:Fire("SCRIPT_PREFS_CHANGED")
end

function Prefs:GetPluginAutoloads()
    local rec, id = record()
    local out, plugins = {}, rec.plugins
    for slug, on in pairs(plugins) do
        if on == true then out[#out + 1] = slug end
    end
    -- Defaults only for a KNOWN character: "not known yet" stars nothing.
    if id then
        for slug, on in pairs(Prefs.DEFAULT_PLUGINS) do
            if on and plugins[slug] == nil then out[#out + 1] = slug end
        end
    end
    return out
end

-- === HEART: favourites (multi-select) ====================================

function Prefs:IsFavourite(slug)
    if not slug or slug == "" then return false end
    return record().favourites[slug] == true
end

function Prefs:ToggleFavourite(slug)
    if not slug or slug == "" then return end
    local rec, id = writable("favourite")
    if not rec then return end
    if rec.favourites[slug] then rec.favourites[slug] = nil else rec.favourites[slug] = true end
    CP:Store(SECTION, id, rec)
    AA.Events:Fire("SCRIPT_PREFS_CHANGED")
end

-- === HIDDEN ==============================================================
--
-- Wired to the eye button on every Scripts row, and to the "Show hidden (N)"
-- toggle that reveals the crossed-eye sub-list underneath. Hiding is always
-- reversible from the panel -- a filter with no way back would be worse than
-- no filter at all.
--
-- There is deliberately no HiddenCount() here. It existed, had no caller, and
-- the number it produced was the wrong one to show: it counts CONFIG KEYS, so
-- a slug hidden and then deleted off disk would still be counted, and the
-- "Show hidden (2)" button would open an empty list. The panel derives the
-- count from the same Discover() pass that renders the sub-list, so the label
-- and the list can never disagree.

function Prefs:IsHidden(slug)
    if not slug or slug == "" then return false end
    local set = AA.Config:Get("hidden.scripts")
    return type(set) == "table" and set[slug] == true
end

function Prefs:SetHidden(slug, hidden)
    if not slug or slug == "" then return end
    local set = AA.Config:Get("hidden.scripts")
    if type(set) ~= "table" then set = {} end
    set[slug] = hidden and true or nil
    AA.Config:Set("hidden.scripts", set)
    AA.Events:Fire("SCRIPT_PREFS_CHANGED")
end

AA.ScriptPrefs = Prefs
return Prefs
