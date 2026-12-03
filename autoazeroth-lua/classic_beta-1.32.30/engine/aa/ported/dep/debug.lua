-- PORTED TO AA -- aa/ported/dep/debug.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/dep/debug.lua.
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

local debug_config = {
    -- should be spell categories traits
    default = { color = AA.colors.white, settingKey = "default" },
    attack = { color = AA.colors.red, settingKey = "attack" },
    heal = { color = AA.colors.green, settingKey = "heal" },
    beneficial = { color = AA.colors.yellow, settingKey = "beneficial" },
    defensive = { color = AA.colors.evoker, settingKey = "defensive" },
    offensive = { color = AA.colors.druid, settingKey = "offensive" },
    evade = { color = AA.colors.dh, settingKey = "evade" },
    dispel = { color = AA.colors.blue, settingKey = "dispel" },
    cc = { color = AA.colors.pink, settingKey = "cc" },
    item = { color = AA.colors.rogue, settingKey = "item" },

    pve = { color = AA.colors.blue, settingKey = "pve" },
    cooldown = { color = AA.colors.monk, settingKey = "cooldown" },
    fake = { color = AA.colors.rogue, settingKey = "fake" },
    interrupt = { color = AA.colors.orange, settingKey = "interrupt" },
    analytics = { color = AA.colors.white, settingKey = "analytics" },
    config = { color = AA.colors.white, settingKey = "config" },
    spell = { color = AA.colors.white, settingKey = "spell" },
    unit = { color = AA.colors.white, settingKey = "unit" },
    object = { color = AA.colors.white, settingKey = "object" },
    combatlog = { color = AA.colors.white, settingKey = "combatlog" },
    dep = { color = AA.colors.white, settingKey = "dep" },
    actor = { color = AA.colors.white, settingKey = "actor" },
    immunity = { color = AA.colors.white, settingKey = "immunity" },
    inspect = { color = AA.colors.white, settingKey = "inspect" },
    control = { color = AA.colors.white, settingKey = "control" },
    aura = { color = AA.colors.white, settingKey = "aura" },
    bgbot = { color = AA.colors.shaman, settingKey = "bgbot" },
}

local lastMsg = {}
C_Timer.NewTicker(2, function()
    lastMsg = {}
end)

local function debug_print(msg, dbgKey, hideStack)
    if not msg or type(msg) == "boolean" then
        return
    end

    AA.printDev(
            AA.colors.red .. "[DEBUG]" ..
                    AA.colors.yellow .. " [" .. dbgKey .. "] " ..
                    AA.colors.white .. msg
    )

    if not hideStack and AA.saved.debug_stack and not AA.saved.debug_category_spell[dbgKey] then
        AA.printDev(AA.colors.red .. "[DEBUG STACK] " .. AA.colors.yellow .. debugstack(3))
    end
end

local function debug(category, msg, txt)
    if not AA.__dev then
        return true
    end

    if not msg then
        return true
    end
    msg = tostring(msg)

    local catConfig = debug_config[category]

    if not catConfig then
        AA.printDev("Not found config for category: ", category)
        return true
    end

    if not AA.saved.debug_category_spell
            or not AA.saved.debug_category_framework then
        return true
    end

    if not AA.saved.debug_category_spell[catConfig.settingKey]
            and not AA.saved.debug_category_framework[catConfig.settingKey] then
        return true
    end

    if AA.saved.debug_alerts then
        local sepStart, sepEnd = msg:find("%s*||%s*")
        local alertMsg = msg
        if sepStart then
            alertMsg = msg:sub(sepEnd + 1)
        end

        AA.alert(catConfig.color .. alertMsg, txt)
    end

    if AA.saved.debug_prints then
        if lastMsg[msg] ~= msg then
            debug_print(catConfig.color .. msg, category, AA.saved.debug_category_spell[catConfig.settingKey] and true or false)
            lastMsg[msg] = msg
        end
    end

    return true
end

AA.debug = AA.debug or {}

AA.debug.default = function(msg, txt)
    return debug("default", msg, txt)
end

AA.debug.item = function(msg, txt)
    return debug("item", msg, txt)
end

AA.debug.attack = function(msg, txt)
    return debug("attack", msg, txt)
end

AA.debug.heal = function(msg, txt)
    return debug("heal", msg, txt)
end

AA.debug.beneficial = function(msg, txt)
    return debug("beneficial", msg, txt)
end

AA.debug.defensive = function(msg, txt)
    return debug("defensive", msg, txt)
end

AA.debug.offensive = function(msg, txt)
    return debug("offensive", msg, txt)
end

AA.debug.interrupt = function(msg, txt)
    return debug("interrupt", msg, txt)
end

AA.debug.evade = function(msg, txt)
    return debug("evade", msg, txt)
end

AA.debug.dispel = function(msg, txt)
    return debug("dispel", msg, txt)
end

AA.debug.cc = function(msg, txt)
    return debug("cc", msg, txt)
end


-- framework
AA.debug.pve = function(msg, txt)
    return debug("pve", msg, txt)
end

AA.debug.cd = function(msg, txt)
    return debug("cooldown", msg, txt)
end

AA.debug.cooldown = function(msg, txt)
    return debug("cooldown", msg, txt)
end

AA.debug.fake = function(msg, txt)
    return debug("fake", msg, txt)
end

AA.debug.analytics = function(msg)
    return debug("analytics", msg, nil)
end

AA.debug.config = function(msg)
    return debug("config", msg, nil)
end

AA.debug.spell = function(msg)
    if AA.RotationTrace then
        AA.RotationTrace:Note(msg)
    end
    return debug("spell", msg, nil)
end

AA.debug.unit = function(msg)
    return debug("unit", msg, nil)
end

AA.debug.object = function(msg)
    return debug("object", msg, nil)
end

AA.debug.combatlog = function(msg)
    return debug("combatlog", msg, nil)
end

AA.debug.dep = function(msg)
    return debug("dep", msg, nil)
end

AA.debug.actor = function(msg)
    return debug("actor", msg, nil)
end

AA.debug.immunity = function(msg)
    return debug("immunity", msg, nil)
end

AA.debug.inspect = function(msg)
    return debug("inspect", msg, nil)
end

AA.debug.control = function(msg)
    return debug("control", msg, nil)
end

AA.debug.aura = function(msg)
    return debug("aura", msg, nil)
end

AA.debug.bgbot = function(msg)
    return debug("bgbot", msg, nil)
end