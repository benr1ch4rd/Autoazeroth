-- aa/data/classic_beta/quest_route_overrides.lua
-- AA.QuestRouteOverrides: the OWNER'S OWN route for a quest the engine cannot
-- work out where to go for. Loaded on classic_beta only (aa/core/load_engine.lua);
-- there is no retail file.
--
-- Owner, 2026-11-22 19:37 (quest 62 "The Fargodeep Mine"): "the location the
-- bot died is where it needs to go to first, then i can tel you the second, we
-- must overtie this quest engine for this indavidual quest".
--
-- === HOW THE ENGINE USES IT (QuestEngine:_routeOverrideTick) ===============
--
-- While the engine works quest Q (a guide route "work" step, or the quest log's
-- own work) and Q has an entry here and is NOT complete, the points are walked
-- IN ORDER instead of the normal search. A point counts once the character has
-- stood within 3 yd of it (x, y AND z). After the last point, if the quest is
-- still not complete, it waits there a little, then starts again from point 1 --
-- at most twice -- and then hands back to the normal behaviour with one Warn
-- line. Fights, defending, resting and looting still come first. Nothing is
-- ever skipped or marked passed.
--
--   [questId] = {
--       note   = "what this is for (shown nowhere, for us)",
--       points = { { x = <world x>, y = <world y>, z = <world z> }, ... },
--   }
--
-- Coordinates are WORLD coordinates (the numbers ObjectPosition("player") gives,
-- WoW x = north), NOT the guide's map percentages. To read one, stand on the
-- spot and ask the bridge:   return AA.Host.ObjectPosition("player")
-- (a death report's position is the same kind of number).
local Host, AA = ...

local M = {
    -- The Fargodeep Mine (Elwynn): an explore quest whose one objective is blank
    -- (type "", text ""). The guide's single point (40.6, 82.3) left War outside
    -- the mine on "nothing in sight -- searching the area (point N of 10)".
    [62] = {
        note = "Walk through the mine -- the owner's route",
        points = {
            -- Point 1: War's death spot at 19:26:59 (2026-11-22, its death report).
            { x = -9759.1, y = 167.7, z = 52.3 },
            -- POINT 2 GOES HERE, when the owner gives it:
            -- { x = <x>, y = <y>, z = <z> },
        },
    },
}

if AA then AA.QuestRouteOverrides = M end
return M
