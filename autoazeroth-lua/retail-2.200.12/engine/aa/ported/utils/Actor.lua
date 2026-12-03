-- PORTED TO AA -- aa/ported/utils/Actor.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utils/Actor.lua.
--
-- The body is the vendored one with ONE mechanical change: the second vararg is
-- named `AA`, not the vendor's name (2.145.0, owner: "can we flip all to local
-- unlocker, AA"). That is a LOCAL PARAMETER rename and nothing else -- proven
-- rather than asserted, because renaming a local cannot change stripped bytecode
-- and `luac -s` output is byte-identical before and after.
--
-- Nothing else is rewritten, deliberately. A perfect port is behaviour-identical
-- by definition, so every further deviation would be a regression and never an
-- improvement. What changed is ownership -- this file is AA's now, maintained
-- here, and no longer replaced by the next vendor drop.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.
--
-- Re-prove with: python tools/port_module.py --bytecode <ref-before-your-change>

local unlocker, AA = ...

local validClasses = {
    "WARRIOR", "PALADIN", "HUNTER", "ROGUE", "PRIEST",
    "DEATHKNIGHT", "SHAMAN", "MAGE", "WARLOCK", "MONK",
    "DRUID", "DEMONHUNTER", "EVOKER"
}

local function resolveClass(input)
    if type(input) ~= "string" then
        AA.debug.actor("need class passed as a string", "debug")
        return false
    end

    local lowerInput = input:lower()
    for _, className in ipairs(validClasses) do
        local lowerClassName = className:lower()
        if (lowerInput:match("dk") and className == "DEATHKNIGHT")
                or (lowerInput:match("dh") and className == "DEMONHUNTER")
                or lowerClassName:match(input) then
            return className
        end
    end
end

local Actor = {}
Actor.__index = Actor

Actor.Init = function(self, actorFunction, tickRate)
    if self.init then
        AA.debug.actor("already initialized")
        return false
    end

    local env = getfenv(actorFunction)
    local gate = rawget(self, "__gate")

    local obj = setmetatable(self, {
        __index = function(tbl, key)
            return env[key] or AA[key]
        end,
        __call = function(t, ...)
            if gate and not gate(t) then
                return
            end
            actorFunction(t, ...)
        end
    })

    setfenv(actorFunction, obj)
    self.ACTOR_TICKRATE = tickRate or 0.05

    C_Timer.NewTicker(2, function()
        self.ACTOR_TICKRATE = self.MANUAL_TICKRATE or tickRate or 0.05
    end)

    self.init = true

    local resolvedClass = resolveClass(self.class)
    if not resolvedClass then
        AA.debug.actor("wasn't able to init routine because of invalid class name")
        return false
    end

    AA.addActor(self, resolvedClass)
    return true
end

-- true, false, or nil when the map cannot be read yet. nil is "cannot tell":
-- test it with `if`, never `== false`. Takes ids or one list of ids.
AA.inInstance = function(...)
    local map = AA.mapID
    if map == nil then
        return nil
    end
    local first = ...
    local ids = type(first) == "table" and first or { ... }
    for i = 1, #ids do
        if ids[i] == map then
            return true
        end
    end
    return false
end

-- AA.Actor:New({ spec = 1, class = "mage", instances = { 2827 }, condition = fn })
-- scopes an actor: it idles unless the instance matches AND condition(actor) is
-- truthy. A condition that throws idles it. Unknown map also idles.
--
-- findRoutine (tick.lua) still returns the FIRST actor for a spec and takes no
-- notice of this, so a scoped actor does not fall through to a general one. For
-- both behaviours in one bundle, branch on AA.inInstance inside the actor.
--
-- An actor with neither field gets no gate and runs exactly as it always did.
local function buildGate(instances, condition)
    if instances == nil and condition == nil then
        return nil
    end
    return function(actor)
        if instances ~= nil and not AA.inInstance(instances) then
            return false
        end
        if condition == nil then
            return true
        end
        local good, res = pcall(condition, actor)
        return good and res
    end
end

Actor.New = function(playerInfo, info)
    local instance = {
        ready = (AA.player.class2 == resolveClass(info.class)),
        name = info.name,
        class = info.class,
        spec = info.spec,
        __gate = buildGate(info.instances, info.condition),
    }
    return setmetatable(instance, Actor)
end

AA.Actor = Actor
