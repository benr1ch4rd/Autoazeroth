-- PORTED TO AA -- aa/ported/objects/dr-immune.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/dr-immune.lua.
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

local drImmune = function(unit, options)
    if not unit or not unit.exists then
        return false
    end

    options = options or {}
    local timeAhead = options.timeAhead or 0
    local dr = options.dr
    local allowQuarterDR = options.allowQuarterDR or false
    local maxDR = options.maxDR
    local maxDRValue = maxDR and (maxDR == true and 1 or maxDR) or nil
    local short = options.short
    local repentance = options.repentance

    if short and AA.player.isUnit(unit) then
        if dr then
            local drValue = unit[dr .. "DR"] or 1
            if drValue ~= 1 then
                if AA.player.healer then
                    if AA.bht.hpa >= 30 then
                        return true
                    end
                else
                    if not (AA.target.enemy and AA.target.hpa < 30) then
                        return true
                    end
                end
            end
        end
    end

    if unit.ccImmunityRemains > timeAhead then
        return true
    end

    if not dr then
        return false
    end

    if dr == AA.id.dr.FEAR then
        if maxDRValue and unit.fearDR < maxDRValue then
            return true
        end
        if unit.fearImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.disorientDR < 0.25 or not allowQuarterDR and unit.disorientDR <= 0.25) and unit.ddrRemains > timeAhead then
            return true
        end
        if unit.buffRemains(AA.id.spell.BLESSING_OF_SANCTUARY) > timeAhead then
            return true
        end
        if unit.buffRemains(AA.id.spell.NIMBLE_BREW) > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.DISORIENT then
        if maxDRValue and unit.disorientDR < maxDRValue then
            return true
        end
        if unit.disorientImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.disorientDR < 0.25 or not allowQuarterDR and unit.disorientDR <= 0.25) and unit.ddrRemains > timeAhead then
            return true
        end
        if unit.buffRemains(AA.id.spell.NIMBLE_BREW) > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.INCAPACITATE then
        if maxDRValue and unit.incapacitateDR < maxDRValue then
            return true
        end
        if unit.incapacitateImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.incapacitateDR < 0.25 or not allowQuarterDR and unit.incapacitateDR <= 0.25) and unit.idrRemains > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.POLY then
        if maxDRValue and unit.polyDR < maxDRValue then
            return true
        end

        if (allowQuarterDR and unit.polyDR < 0.25 or not allowQuarterDR and unit.polyDR <= 0.25) and unit.polyDRRemains > timeAhead then
            return true
        end

        if unit.polyImmunityRemains > timeAhead then
            -- special case for repentance, cant evade with moonkin
            if unit.specID == AA.id.spec.BALANCE
                    and unit.druidForm == "moonkin"
                    and repentance then
                return false
            end

            return true
        end
    elseif dr == AA.id.dr.STUN then
        if maxDRValue and unit.stunDR < maxDRValue then
            return true
        end
        if unit.stunImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.stunDR < 0.25 or not allowQuarterDR and unit.stunDR <= 0.25) and unit.stunDRRemains > timeAhead then
            return true
        end
        if unit.buffRemains(AA.id.spell.BLESSING_OF_SANCTUARY) > timeAhead then
            return true
        end
        if unit.buffRemains(AA.id.spell.NIMBLE_BREW) > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.ROOT then
        if maxDRValue and unit.rootDR < maxDRValue then
            return true
        end
        if unit.rootImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.rootDR < 0.25 or not allowQuarterDR and unit.rootDR <= 0.25) and unit.rootDRRemains > timeAhead then
            return true
        end
        if unit.buffRemains(AA.id.spell.NIMBLE_BREW) > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.SILENCE then
        if maxDRValue and unit.silenceDR < maxDRValue then
            return true
        end
        if unit.silenceImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.silenceDR < 0.25 or not allowQuarterDR and unit.silenceDR <= 0.25) and unit.silenceDRRemains > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.CYCLONE then
        if maxDRValue and unit.cycloneDR < maxDRValue then
            return true
        end
        if unit.cycloneImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.cycloneDR < 0.25 or not allowQuarterDR and unit.cycloneDR <= 0.25) and unit.cycloneDRRemains > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.DISARM then
        if maxDRValue and unit.disarmDR < maxDRValue then
            return true
        end
        if unit.disarmImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.disarmDR < 0.25 or not allowQuarterDR and unit.disarmDR <= 0.25) and unit.disarmDRRemains > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.HORROR then
        if maxDRValue and unit.horrorDR < maxDRValue then
            return true
        end
        if unit.horrorImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.horrorDR < 0.25 or not allowQuarterDR and unit.horrorDR <= 0.25) and unit.horrorDRRemains > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.RNDSTUN or dr == AA.id.dr.RND_STUN then
        if maxDRValue and unit.rndstunDR < maxDRValue then
            return true
        end
        if unit.stunImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.rndstunDR < 0.25 or not allowQuarterDR and unit.rndstunDR <= 0.25) and unit.rndstunDRRemains > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.RNDROOT or dr == AA.id.dr.RND_ROOT then
        if maxDRValue and unit.rndrootDR < maxDRValue then
            return true
        end
        if unit.rootImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.rndrootDR < 0.25 or not allowQuarterDR and unit.rndrootDR <= 0.25) and unit.rndrootDRRemains > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.MC then
        if maxDRValue and unit.mcDR < maxDRValue then
            return true
        end
        if unit.mcImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.mcDR < 0.25 or not allowQuarterDR and unit.mcDR <= 0.25) and unit.mcDRRemains > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.CHARGE then
        if maxDRValue and unit.chargeDR < maxDRValue then
            return true
        end
        if unit.stunImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.chargeDR < 0.25 or not allowQuarterDR and unit.chargeDR <= 0.25) and unit.chargeDRRemains > timeAhead then
            return true
        end
    elseif dr == AA.id.dr.KNOCKBACK then
        if maxDRValue and unit.knockbackDR < maxDRValue then
            return true
        end
        if unit.knockbackImmunityRemains > timeAhead then
            return true
        end
        if (allowQuarterDR and unit.knockbackDR < 0.25 or not allowQuarterDR and unit.knockbackDR <= 0.25) and unit.knockbackDRRemains > timeAhead then
            return true
        end
    end

    return false
end

local drImmuneCache = AA.cch:new(1, drImmune, function(unit, options)
    local parts = { tostring(unit.guid) }

    if options then
        if options.timeAhead then
            local rounded = math.floor(options.timeAhead + 0.5)  -- Round to nearest second
            parts[#parts + 1] = "ta" .. tostring(rounded)
        end
        if options.dr then
            parts[#parts + 1] = "dr" .. tostring(options.dr)
        end
        if options.allowQuarterDR then
            parts[#parts + 1] = "aqdr1"
        end
        if options.maxDR then
            local maxDRValue = options.maxDR == true and "1" or tostring(options.maxDR)
            parts[#parts + 1] = "mdr" .. maxDRValue
        end
        if options.short then
            parts[#parts + 1] = "short1"
        end
    end

    return table.concat(parts, "_")
end)
AA.addObjectFunction("drImmune", drImmuneCache)
