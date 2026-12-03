-- aa/data/classic_beta/guide_object_aliases.lua
-- AA.GuideObjectAliases: a world object's name as the RestedXP guide spells it
-- -> the name(s) the client gives it, for guide steps whose object the bot
-- cannot find by the guide's words (the Druid Cat Form relic "small orb",
-- RXP-46).
-- Loaded on classic_beta only (aa/core/load_engine.lua); there is no retail
-- file.
--
-- === THE RULE: NO INVENTED NAMES ===========================================
--
-- ALIASES holds ONLY names read from the client (a live capture of the
-- object, or the client's own data). Every key in ALIASES MUST also have an
-- entry in SOURCES saying where the names came from (tools/test_guide_object_
-- aliases.lua fails a key with no source, or a source that says guess).
-- A name nobody has read yet goes in UNVERIFIED, which Expand never applies --
-- it is the to-do list for the next live session, with what to capture.
--
-- AUDIT RESULT (2026-10-22, all nine class audits in scratchpad/rxp-audit plus
-- the 60-route census): the only guide objective whose object the bot cannot
-- name is the Druid Cat Form relic orbs. Everything else the audits call an
-- object (Brazier of Everfount, Moon Over the Vale, The Emperor's Tomb, Fall
-- of Gurubashi, Bath'rah's Cauldron, Practice Lockboxes, Pirate's Footlocker)
-- is spelled in the guide with the object's own client name, so the exact-name
-- scan already matches it -- those need a live check, not an alias. The Great
-- Bear Spirit / Great Cat Spirit are creatures whose names the guide spells
-- as the client does (mob_claims.lua ids 11956 / 11957, read from client
-- data), so Bear Form's talk-first needs no alias either.
--
-- === THE INTERFACE =======================================================
--
--   GuideObjectAliases.ALIASES = { ["guide name"] = { "client name", ... } }
--   GuideObjectAliases.Expand(names) -> names
--       Called by AA.QuestArms:Prepare on a route action's `objects` and
--       `useAtObject` lists: the guide's names followed by their aliases,
--       each once. The list handed in is never modified; with nothing to add
--       the same table comes back.
--   GuideObjectAliases.Unverified(name) -> the pending record for a guide
--       name, or nil (for the log / a panel hint).
local Host, AA = ...

local M = { ALIASES = {}, SOURCES = {}, UNVERIFIED = {} }

-- Names still to be read off the client. NOT applied by Expand.
--   keys   what the bot searches for today (the guide's wording, and the LOOT
--          item name the adapter turns into an object name, A:3033)
--   quests the quest ids the objective belongs to
--   where  the guide's coordinates (map 1450 = Moonglade, Stormrage Barrow Dens)
--   items  the relic item ids, from aa/data/classic_beta/item_names.lua
--   how    what a live session must capture to fill ALIASES
M.UNVERIFIED["small orb"] = {
    keys = { "small orb", "Relic of the Claw", "Relic of the Silent Shadow", "Relic of the Fang" },
    guide = "Alliance-11-20.lua:5454-5467 (Druid, Cat Form quest)",
    quests = { 98396, 98404 },
    where = {
        { item = "Relic of the Claw", x = -3117.4, y = 7455.3 },
        { item = "Relic of the Silent Shadow", x = -3099.2, y = 7485.7 },
        { item = "Relic of the Fang", x = -3054.1, y = 7476.8 },
    },
    items = { ["Relic of the Claw"] = 280679, ["Relic of the Silent Shadow"] = 280680,
              ["Relic of the Fang"] = 280502 },
    how = "Stand at each coordinate on a Druid with the quest, read the interactable "
        .. "game object's name (ObjectManager / mouseover) and its entry id, then add "
        .. "ALIASES[\"small orb\"] = { <names> } with a SOURCES entry. Until then the "
        .. "engine's flagged-object fallback (_doFlaggedObject, sparkle 0x20, "
        .. "[CBAPI-30.8]) is the only way to click the orb.",
}

function M.Unverified(name)
    if type(name) ~= "string" then return nil end
    return M.UNVERIFIED[name]
end

function M.Expand(names)
    if type(names) ~= "table" then return names end
    local add
    for i = 1, #names do
        local al = M.ALIASES[names[i]]
        if type(al) == "table" and al[1] ~= nil then add = true break end
    end
    if not add then return names end
    local out, seen = {}, {}
    local function put(n)
        if type(n) == "string" and not seen[n] then seen[n] = true; out[#out + 1] = n end
    end
    for i = 1, #names do put(names[i]) end
    for i = 1, #names do
        local al = M.ALIASES[names[i]]
        if type(al) == "table" then for j = 1, #al do put(al[j]) end end
    end
    return out
end

AA.GuideObjectAliases = M
return M
