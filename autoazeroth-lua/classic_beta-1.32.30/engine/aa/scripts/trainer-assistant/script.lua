-- @name Trainer Assistant
-- @flavours classic_beta classic_era anniversary classic
-- @version 1.0.0
-- @author AutoAzeroth
-- @description When to visit a class trainer -- what you can train now, what it costs, what you have out-levelled
-- @icon 136053
-- @plugin true
-- @status WIP
--
-- aa/scripts/trainer-assistant/script.lua -- entry point.
--
-- A PLUGIN, so it loads additively and NEVER becomes the active script: OnStart
-- and OnStop are never called for a plugin, and all work happens in OnLoad. Do
-- not add OnStart/OnStop handlers here expecting them to fire.
--
-- === WHY CLASSIC ONLY ==================================================
--
-- @flavours lists the four Classic tokens and omits retail deliberately. The
-- whole premise -- "go to a trainer every few levels and pay for the next rank"
-- -- stopped being true on retail years ago: ranks were removed, and spells are
-- granted on level-up. A retail user would open this to an empty window.
--
-- === WHERE THE NUMBERS COME FROM, AND WHAT THEY ARE WORTH ==============
--
-- LEVELS are ours and exact: aa/data/<flavour>/class_spells.lua is generated
-- from THIS build's own DB2, so "Shadow Bolt rank 3 at level 12" is what the
-- client itself believes.
--
-- COSTS are 1.12.1 vanilla, and are NOT from this build. Training price is
-- server-side and simply absent from the client, so there is nothing to
-- extract. aa/data/<flavour>/trainer_costs.lua carries prices lifted from the
-- cmangos ClassicDB dump; see tools/gen_trainer_costs.py for the join. They are
-- INDICATIVE. This session alone measured WoW Forever diverging from vanilla in
-- three separate ways (Curse of Agony renamed to Bane of Agony, Eureka!
-- invented outright, pet spell ids that do not match), so a price disagreeing
-- with the trainer window is a plausible outcome rather than a defect -- and
-- the panel says so on its face rather than hiding it in a tooltip.
--
-- A rank with no price is shown WITHOUT one. It is never shown as free.
local Host, AA = ...

local BASE = AA.ROOT .. "aa/scripts/trainer-assistant/"

-- Nothing tells a script chunk its own directory, so this literal is
-- hand-maintained. Get the slug wrong and every sibling load throws.
AA.TrainerAssistant = AA.TrainerAssistant or {}
local TA = AA.TrainerAssistant
TA.BASE = BASE

local LOG = "Trainer Assistant"

local function loadSibling(file)
    local ok, err = pcall(function() Host:Require(BASE .. file, AA) end)
    if not ok then
        AA.Log:Error(LOG, "%s failed to load: %s", file, tostring(err))
    end
    return ok
end

-- Each sibling is its own Lua chunk, which is what keeps every file under the
-- PUC-Lua 5.1 200-local / 60-upvalue per-function cap.
loadSibling("data.lua")
loadSibling("panel.lua")

-- The name is the registration key and collisions are SILENT and destructive: a
-- second RegisterScript under the same name overwrites the first's hook table in
-- place. This string and the @name header must match.
local script = AA.API:RegisterScript({
    name        = "Trainer Assistant",
    version     = "1.0.0",
    author      = "AutoAzeroth",
    description = "When to visit a class trainer, and what it will cost",
})
if not script then
    AA.Log:Error(LOG, "RegisterScript returned nil, so the plugin is inert.")
    return
end

TA.script = script

script:OnLoad(function()
    if TA.Data and TA.Data.Init then pcall(function() TA.Data:Init() end) end
    if TA.Panel and TA.Panel.Init then pcall(function() TA.Panel:Init() end) end
    -- DEBUG, NOT INFO. Info reaches game chat at the owner's log level,
    -- and "dont print random mad shit in gaame chat" is a standing
    -- instruction (2026-09-21, repeated). A plugin announcing itself is
    -- not worth a line in the chat frame; the Scripts list already shows
    -- it loaded.
    AA.Log:Debug(LOG, "Loaded.")
end)

script:OnUnload(function()
    if TA.Panel and TA.Panel.Shutdown then pcall(function() TA.Panel:Shutdown() end) end
end)
