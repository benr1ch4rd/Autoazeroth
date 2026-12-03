-- PORTED TO AA -- aa/ported/interface/drawings/cast-circles.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/interface/drawings/cast-circles.lua.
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

local type = type

AA.Draw(function(draw)
    if not AA.enabled then
        return
    end

    if not AA.Setting("draw_enabled", false) then
        return
    end

    local castID = AA.player.castID or AA.player.channelID
    if not castID then
        return
    end

    local drawCast = AA.drawCast[castID]
    if (type(drawCast) == "function" and not drawCast()) or not drawCast then
        return
    end

    local target = AA.player.castTarget
    if not target or not target.exists then
        return
    end

    local castTime = AA.player.castTimeComplete + AA.player.castRemains
    local castTimeComplete = AA.player.castTimeComplete

    local x, y, z = target.position()
    local color = AA.player.classColor or {255, 255, 255}
    local r, g, b = color[1], color[2], color[3]

    draw:SetColor(r, g, b, 200)
    draw:FillingCircle(x, y, z, 5, castTimeComplete, castTime)
end)
