-- @name Gear Advisor
-- @flavours retail   -- its data is retail specs, talents, M+ dungeons and raids
-- @version 1.0.0
-- @author AutoAzeroth
-- @description What top-rated players run -- gear, talents, dungeons and raids, per class and spec
-- @icon 134400
-- @plugin true
-- @status Done
--
-- aa/scripts/gear-codex/script.lua -- entry point.
--
-- A PLUGIN, so it loads additively and NEVER becomes the active script:
-- OnStart and OnStop are never called for a plugin, and all work happens in
-- OnLoad. Do not add OnStart/OnStop handlers here expecting them to fire.
--
-- Data comes from autoazeroth.com, which crawls murlok.io. The client never
-- scrapes murlok directly: a spec page is ~330 KB of HTML, their markup would
-- become our contract with no hotfix path, and Host.HTTP cannot set the Range
-- header the cheap freshness probe depends on.
local Host, AA = ...

local BASE = AA.ROOT .. "aa/scripts/gear-codex/"

-- Nothing tells a script chunk its own directory, so this literal is
-- hand-maintained. Get the slug wrong and every sibling load throws.
AA.GearCodex = AA.GearCodex or {}
local GC = AA.GearCodex
GC.BASE = BASE

local LOG = "Gear Advisor"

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
loadSibling("tree_data.lua")
loadSibling("render.lua")
loadSibling("dock.lua")
loadSibling("tree_view.lua")
loadSibling("details.lua")
loadSibling("pve.lua")
loadSibling("tree_panel.lua")
loadSibling("panel.lua")

-- The name is the registration key and collisions are SILENT and destructive:
-- a second RegisterScript under the same name overwrites the first's hook
-- table in place. "Gear Advisor" is distinctive on purpose.
-- RENAMED from "Gear Codex" 2026-09-20 (owner). The registration name is what
-- the manager keys hooks on, so this string and the @name header must match.
-- The FOLDER stays gear-codex: its slug is the manager's key for auto-load,
-- favourites and hidden state, and renaming it would orphan those.
local script = AA.API:RegisterScript({
    name        = "Gear Advisor",
    version     = "1.0.0",
    author      = "AutoAzeroth",
    description = "What top-rated players run, per class and spec",
})
if not script then
    AA.Log:Error(LOG, "RegisterScript returned nil, so the plugin is inert.")
    return
end

GC.script = script

-- THE DOCK IS THE PANEL'S HOME, AND ITS ONLY ONE.
--
-- Panel is a singleton -- one self.frame, one self._content -- and a WoW frame
-- has exactly one parent, so the panel can live in exactly one place. The owner
-- asked for the character window, so it is created INTO GC.Dock.frame here.
--
-- There is deliberately NO AA.MainWindow:RegisterPanel call. Registering one
-- would hand the main window's content frame to the same singleton, and the
-- result is either a tab that draws an empty box or a tab that steals the
-- dock's body -- both worse than no tab. Making Panel multi-instance is a
-- refactor, not a fix; do not re-add the registration without doing it.
script:OnLoad(function()
    if GC.Data and GC.Data.Init then pcall(function() GC.Data:Init() end) end
    if GC.Dock and GC.Dock.Init then pcall(function() GC.Dock:Init() end) end
    -- ONE WINDOW (owner, 2026-09-20). The dock used to host a 340px summary
    -- panel with the Details view opening beside it; the owner retired the
    -- summary. The dock now hosts DETAILS, and panel.lua -- which still owns
    -- the spec detection, fetching and selection state -- builds its controls
    -- into that window's header instead of a panel of its own.
    if GC.Dock and GC.Dock.frame and GC.TreePanel and GC.TreePanel.Create then
        pcall(function() GC.TreePanel:Create(GC.Dock.frame) end)
    end
    if GC.TreePanel and GC.TreePanel._header and GC.Panel and GC.Panel.Create then
        pcall(function() GC.Panel:Create(GC.TreePanel._header) end)
    end
    AA.Log:Info(LOG, "Loaded.")
end)

script:OnUnload(function()
    if GC.TreePanel and GC.TreePanel.Shutdown then pcall(function() GC.TreePanel:Shutdown() end) end
    if GC.Dock and GC.Dock.Shutdown then pcall(function() GC.Dock:Shutdown() end) end
    if GC.Data and GC.Data.Shutdown then pcall(function() GC.Data:Shutdown() end) end
end)
