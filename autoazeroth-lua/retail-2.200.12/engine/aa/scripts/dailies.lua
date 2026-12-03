-- @name Dailies
-- @flavours retail   -- daily quests as modelled here are a retail system
-- @version 1.0.0
-- @author AutoAzeroth
-- @description Repeatable/daily quest turn-in picker -- scaffold, no automation yet
-- @icon QuestRepeatableTurnin
-- @status Planned
-- aa/scripts/dailies.lua
-- Dailies, as a SCRIPT.
--
-- === WHAT THIS IS, AND WHAT IT IS NOT (owner request, 2026-08-20) ========
--
-- A SCAFFOLD ONLY, registered so the slot, name and icon exist in the
-- Scripts list. There is no repeatable/daily quest engine anywhere in this
-- codebase to hand off to yet -- aa/systems/world_quests.lua is a different
-- system (WORLD quests specifically, via C_TaskQuest/C_QuestLog's world-
-- quest tag, see quest_read.lua, not the repeatable-quest tag this script's
-- name implies), and inventing a daily-quest turn-in FSM here on the
-- strength of a script name and an icon would be exactly the kind of
-- unverified, improvised feature this project's rules warn against building
-- without a spec. OnStart says so out loud rather than silently doing
-- nothing, so this never LOOKS like a working feature that quietly isn't
-- one.
--
-- requiresRotation is NOT set: there is no structural dependency to gate
-- while this script does nothing but log.
local Host, AA = ...

local script = AA.API:RegisterScript({
    name = "Dailies",
    version = "1.0.0",
    author = "AutoAzeroth",
    slug = "dailies",
    description = "Repeatable/daily quest turn-in picker: scaffold, no automation yet.",
    icon = "QuestRepeatableTurnin",
})

if not script then return end

script:OnLoad(function()
    AA.Log:Debug("Dailies", "Loaded (scaffold only, no automation yet).")
end)

script:OnStart(function()
    AA.Log:Info("Dailies", "Started. This is a scaffold that only logs; "
        .. "no repeatable/daily quest automation has been built yet.")
end)

script:OnStop(function()
    -- Nothing to tear down -- see the header on why this is a scaffold.
end)

script:OnUnload(function()
    AA.Log:Debug("Dailies", "Unloaded.")
end)

return script
