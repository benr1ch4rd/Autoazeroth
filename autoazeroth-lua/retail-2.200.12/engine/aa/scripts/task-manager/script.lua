-- @name Task Manager
-- @version 1.0.0
-- @author AutoAzeroth
-- @description Queue scripts to run one after another, each until a condition, with town actions in between; schedules them on a clock
-- @icon 134376
-- @plugin true
-- @status WIP
--
-- aa/scripts/task-manager/script.lua -- entry point (owner request 2026-09-15).
--
-- A PLUGIN: loads additively and never becomes the active script -- it DRIVES the
-- active script slot, loading and starting each queued script in turn through
-- AA.ScriptManager / AA.StartBot / AA.StopBot.
--
--   model.lua   the queue, conditions, and the runner state machine (pure,
--               tested offline by tools/test_task_manager.lua)
--   env.lua     every game read and action (clock, bags, deaths, gold,
--               durability, script control, hearthstone / repair / vendor /
--               bank / warband bank / auction house / logout)
--   window.lua  the queue editor
--
-- Uses the REAL clock (time()/date()): "time elapsed" is wall-clock minutes and
-- "clock time" is the user's local HH:MM, so a queue keeps its schedule across a
-- loading screen or a slow frame rate.
local Host, AA = ...

local BASE = AA.ROOT .. "aa/scripts/task-manager/"
local LOG = "Task Manager"
local PANEL = "Task Manager"

local function loadSibling(file)
    local ok, err = pcall(function() Host:Require(BASE .. file, AA) end)
    if not ok then AA.Log:Error(LOG, "%s failed to load: %s", file, tostring(err)) end
    return ok
end

loadSibling("model.lua")
loadSibling("env.lua")
loadSibling("window.lua")

local script = AA.API:RegisterScript({
    name        = "Task Manager",
    version     = "1.0.0",
    author      = "AutoAzeroth",
    slug        = "task-manager/",
    description = "Queue scripts with stop conditions and town actions between them",
})
if not script then
    AA.Log:Error(LOG, "RegisterScript returned nil, so the plugin is inert.")
    return
end

local TM = AA.TaskManager

local Panel = { frame = nil }
function Panel:Create(parent)
    local UI = AA.UI
    local scroll, f, setHeight = UI.ScrollFrame(parent)
    UI.Heading(f, { label = "Task Manager" }):SetPoint("TOPLEFT", f, "TOPLEFT", 12, -8)
    local hint = UI.Label(f, { size = 10, color = "text_secondary", label =
        "Queue scripts to run one after another. Each script step runs until its stop conditions (time elapsed, real clock time, items looted, deaths, bags full, gold gained, durability, level, or the script stopping itself). Put actions between them: hearthstone, repair, sell junk, bank / warband bank deposit, auction house, wait, stop, log out. Also /aa tasks." })
    hint:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -32)
    hint:SetPoint("RIGHT", f, "RIGHT", -12, 0)
    UI.Button(f, { label = "Open Task Manager", width = 170, height = 24, color = "green",
        onClick = function() if TM and TM.Window then TM.Window:Show() end end })
        :SetPoint("TOPLEFT", f, "TOPLEFT", 12, -96)
    setHeight(136)
    self.frame = scroll
    return scroll
end

if AA.Commands and not TM._slashRegistered then
    TM._slashRegistered = true
    AA.Commands:Register(function(input)
        local cmd = tostring(input or ""):lower():gsub("^%s+", ""):gsub("%s+$", "")
        if cmd ~= "tasks" and cmd ~= "taskmanager" and cmd ~= "task" then return end
        local T = AA.TaskManager
        if not (T and T._loaded and T.Window) then
            AA.Log:Warn(LOG, "Load the Task Manager plugin first (Plugins tab).")
            return
        end
        T.Window:Toggle()
    end)
end

script:OnLoad(function()
    TM._loaded = true
    if TM.env and TM.env.UpdateGlue then pcall(TM.env.UpdateGlue) end
    -- A queue handed over by a character swap wins over this character's saved one.
    local resumed = false
    if TM.env and TM.env.ResumeHandoff then
        local ok, r = pcall(TM.env.ResumeHandoff)
        resumed = ok and r
    end
    if not resumed and TM.env and TM.env.LoadQueue then
        local q = TM.env.LoadQueue()
        if q and not TM:IsRunning() then TM.queue = q end
    end
    -- The runner's clock: once a second, independent of any script's ticker.
    if not TM._ticker and C_Timer and C_Timer.NewTicker then
        TM._ticker = C_Timer.NewTicker(1, function() pcall(function() TM:Tick() end) end)
    end
    if AA.MainWindow then
        pcall(function() AA.MainWindow:RegisterPanel(PANEL, Panel, true) end)
    end
    if TM.Window then pcall(function() TM.Window:Show() end) end
    AA.Log:Info(LOG, "Loaded. /aa tasks toggles the window.")
end)

script:OnUnload(function()
    TM._loaded = false
    pcall(function() TM:Stop("plugin unloaded") end)
    if TM._ticker then pcall(function() TM._ticker:Cancel() end); TM._ticker = nil end
    if TM.Window then pcall(function() TM.Window:Hide() end) end
    pcall(function() TM:ClearListeners() end)
    if AA.MainWindow then
        pcall(function() AA.MainWindow:UnregisterPanel(PANEL) end)
    end
    Panel.frame = nil
end)

return script
