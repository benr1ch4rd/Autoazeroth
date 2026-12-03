-- aa/systems/flavour_backfill.lua -- a NEW engine on an OLD loader.
--
-- DELIVERED IN THE BUNDLE, and it must stay that way: its whole job is to reach
-- clients whose loader is older than the engine they were just handed.
--
-- A tester's log, 2026-10-02, on the engine that was supposed to fix his
-- navigation:
--
--     [Boot]  engine 1.10.5 running on loader 1.3.0
--     [AANav] GetMapID()=1436 but GetInstanceInfo()=0 -- asking for 1436.
--     [AANav] no path (map 1436): no_tile                       (for ever)
--
-- aa/core/flavour.lua is in the LOADER SET (tools/pack_engine.py LOADER_SET):
-- it is baked into the shipped loader and a delivered engine does NOT replace
-- it. His loader is from 2026-09-25. Flavour:IsClassic was added on 2026-09-27
-- and Flavour:HasNoFlying after it. Every caller guards with
-- `F.IsClassic and F:IsClassic()` -- correct, and on his client every one of
-- them quietly answered "not classic":
--
--   * aa/systems/nav.lua sent the zone's UiMapID instead of the continent, so
--     no route was ever served;
--   * aa/systems/navigation.lua's flight gate read "this client can fly";
--   * the classic pages in Settings and Notifications were hidden.
--
-- The owner's dev install runs today's file for everything, which is the whole
-- of "why does his nav not work like mine".
--
-- THE RULE THIS TEACHES: a method added to a LOADER-SET module does not exist
-- on a tester's client until a new LOADER is shipped, however many engines go
-- out. Either ship the loader, or backfill here. This file is the backfill.
--
-- The two definitions below are aa/core/flavour.lua's, word for word, and
-- tools/test_flavour_backfill.lua loads both files and fails if they ever
-- disagree for any flavour. A method the loader already has is left alone.
local Host, AA = ...

local F = AA and AA.Flavour
if type(F) ~= "table" or type(F.Get) ~= "function" then return end

local added = {}

-- Every non-retail flavour. nil -- not false -- for an unrecognised client, so
-- a caller can tell "this is retail" from "I could not tell".
if type(F.IsClassic) ~= "function" then
    local CLASSIC = { classic_era = true, classic_beta = true,
                      anniversary = true, classic = true }
    function F:IsClassic()
        local f = self:Get()
        if f == nil then return nil end
        return CLASSIC[f] == true
    end
    added[#added + 1] = "IsClassic"
end

-- Only the 1.x clients have no flying at all; TBC and MoP both have it.
if type(F.HasNoFlying) ~= "function" then
    local NO_FLYING = { classic_era = true, classic_beta = true }
    function F:HasNoFlying()
        local f = self:Get()
        if f == nil then return nil end
        return NO_FLYING[f] == true
    end
    added[#added + 1] = "HasNoFlying"
end

if #added > 0 and AA.Log then
    AA.Log:Debug("Boot", "this loader's flavour module is older than the engine, so added %s. "
        .. "(Shipping a new loader makes this unnecessary.)", table.concat(added, ", "))
end
