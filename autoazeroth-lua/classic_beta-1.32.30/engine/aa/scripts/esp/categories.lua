-- aa/scripts/esp/categories.lua -- what ESP can look at, and what it is called.
--
-- Owner, 2026-09-25: "then filters will be Enemies, Players, Friendlies, NPC's/
-- Units, Game Objects, Area Triggers, Missiles, Totems, Lootable".
--
-- === THIS IS THE OBJECTS PANEL'S MODEL, NOT A SECOND ONE ================
--
-- aa/ui/panels/objects.lua already maps exactly these buckets to exactly these
-- row types (its SOURCES table), and already special-cases Lootable as a
-- derived bucket rather than an engine one. Reproducing that mapping here with
-- different names would give the bot two answers to "what kind of thing is
-- this", and the Objects panel's "Add to ESP" button hands rows straight from
-- one to the other -- so they have to agree by construction.
--
-- Changed in one place if the engine's bucket names ever move: there, then here.
--
-- === WHY allEnemies AND NOT enemies =====================================
--
-- MEASURED on classic_beta 2026-09-25, standing in Redridge: `enemies` = 0,
-- `allEnemies` = 1, `units` = 90. The engine's `enemies` is COMBAT-scoped -- what is
-- fighting you -- while `allEnemies` includes hostiles you have not engaged.
--
-- For a rotation the combat-scoped list is the right one. For an OVERLAY it is
-- the wrong one by definition: the whole purpose is to see what is out there
-- BEFORE it is hitting you. So Enemies means allEnemies here, and the tooltip
-- says so rather than leaving the user to wonder why nothing lights up until
-- they pull.
local Host, AA = ...

local ESP = AA.ESP
if not ESP then return end

local Categories = {}
ESP.Categories = Categories

-- ORDER IS THE PANEL'S ORDER, and it is the owner's order from the request.
-- `key` is the settings suffix (esp.show_<key>), `bucket` the AA.ObjectManager
-- accessor, `label` what the user reads.
--
-- `bucket = false` marks a DERIVED category -- one the engine has no list for, which
-- the scan builds itself. Lootable is the only one today.
Categories.ALL = {
    { key = "enemies",   bucket = "AllEnemies",   label = "Enemies",
      tooltip = "Hostile units and players, whether or not they are in combat "
             .. "with you -- an overlay you can only see once something is "
             .. "already hitting you is not much of a warning." },
    { key = "players",   bucket = "Players",      label = "Players" },
    { key = "friendly",  bucket = "Friendlies",   label = "Friendlies" },
    { key = "npc",       bucket = "Units",        label = "NPCs / Units",
      tooltip = "Every unit the client has streamed in, friendly or not. This "
             .. "is the bucket ordinary quest and vendor NPCs live in." },
    { key = "object",    bucket = "Gameobjects",  label = "Game Objects",
      tooltip = "Chests, doors, mailboxes, herb and ore nodes, fishing bobbers "
             .. "-- anything with a world position and a name." },
    { key = "trigger",   bucket = "AreaTriggers", label = "Area Triggers",
      tooltip = "Ground effects. These carry NO NAME on this client, so a "
             .. "watch-list entry cannot match one -- tick this to see them "
             .. "all, or leave it off." },
    { key = "missile",   bucket = "Missiles",     label = "Missiles",
      tooltip = "In-flight projectiles. Nameless, like area triggers -- this "
             .. "tick shows them all or none." },
    { key = "totem",     bucket = "Totems",       label = "Totems" },
    { key = "loot",      bucket = false,          label = "Lootable",
      tooltip = "Corpses with loot on them, from the same check the Objects "
             .. "panel uses." },
}

-- Defaults. NPCs and objects on, because those are what somebody opening this
-- for the first time is looking for; the rest off, because ticking everything
-- by default draws two hundred lines and reads as broken.
local DEFAULT_ON = { npc = true, object = true }

local COLOURS = {
    enemies  = { r = 1.00, g = 0.30, b = 0.25, a = 1 },
    players  = { r = 0.35, g = 0.80, b = 1.00, a = 1 },
    friendly = { r = 0.35, g = 0.95, b = 0.45, a = 1 },
    npc      = { r = 1.00, g = 0.42, b = 0.20, a = 1 },
    object   = { r = 1.00, g = 0.85, b = 0.30, a = 1 },
    trigger  = { r = 0.85, g = 0.40, b = 1.00, a = 1 },
    missile  = { r = 1.00, g = 1.00, b = 1.00, a = 1 },
    totem    = { r = 0.55, g = 0.75, b = 1.00, a = 1 },
    loot     = { r = 1.00, g = 0.65, b = 0.10, a = 1 },
}

-- SHARED, NEVER REBUILT. A colour table allocated per hit per frame is exactly
-- the cost core.lua's header is about.
function Categories:Colour(key)
    return COLOURS[key] or COLOURS.object
end

function Categories:Default(key)
    return DEFAULT_ON[key] == true
end

function Categories:SettingKey(key)
    return "show_" .. tostring(key)
end

-- Nameless categories cannot be addressed by a watch-list entry, so the scan
-- shows ALL of them when their tick is on rather than silently nothing. Keeping
-- that fact here, next to the tooltips that state it, means the scan does not
-- carry a second copy of the same list.
local NAMELESS = { trigger = true, missile = true }

function Categories:IsNameless(key)
    return NAMELESS[key] == true
end

return Categories
