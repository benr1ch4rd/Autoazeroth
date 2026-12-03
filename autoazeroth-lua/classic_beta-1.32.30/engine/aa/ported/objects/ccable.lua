-- PORTED TO AA -- aa/ported/objects/ccable.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/ccable.lua.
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

local floor = math.floor
local concat = table.concat

local DO_NOT_CC_DEBUFFS = {
    AA.id.spell.DEATHMARK,
    AA.id.spell.CHAMPIONS_SPEAR_DEBUFF
}

local CC_CAST_SPELLS = {
    [AA.id.spell.SCARE_BEAST] = true,
    [AA.id.spell.POLYMORPH_1] = true,
    [AA.id.spell.POLYMORPH_2] = true,
    [AA.id.spell.POLYMORPH_3] = true,
    [AA.id.spell.POLYMORPH_4] = true,
    [AA.id.spell.POLYMORPH_5] = true,
    [AA.id.spell.POLYMORPH_6] = true,
    [AA.id.spell.POLYMORPH_7] = true,
    [AA.id.spell.POLYMORPH_8] = true,
    [AA.id.spell.POLYMORPH_9] = true,
    [AA.id.spell.POLYMORPH_10] = true,
    [AA.id.spell.POLYMORPH_11] = true,
    [AA.id.spell.POLYMORPH_12] = true,
    [AA.id.spell.POLYMORPH_13] = true,
    [AA.id.spell.POLYMORPH_14] = true,
    [AA.id.spell.POLYMORPH_15] = true,
    [AA.id.spell.POLYMORPH_16] = true,
    [AA.id.spell.POLYMORPH_17] = true,
    [AA.id.spell.CYCLONE] = true,
    [AA.id.spell.MIND_CONTROL] = true,
    [AA.id.spell.HEX_1] = true,
    [AA.id.spell.HEX_2] = true,
    [AA.id.spell.HEX_3] = true,
    [AA.id.spell.HEX_4] = true,
    [AA.id.spell.HEX_5] = true,
    [AA.id.spell.HEX_6] = true,
    [AA.id.spell.HEX_7] = true,
    [AA.id.spell.HEX_8] = true,
    [AA.id.spell.HEX_9] = true,
    [AA.id.spell.REPENTANCE] = true,
    [AA.id.spell.SLEEP_WALK] = true,
    [AA.id.spell.FEAR] = true,
    [AA.id.spell.HIBERNATE] = true,
    [AA.id.spell.TURN_EVIL] = true,
}

-- Mapping of class to their escape abilities for close range checks
local CLASS_BLINK_ABILITIES = {
    [AA.id.class.MAGE] = {
        { spell = AA.id.spell.BLINK, message = "Target used Blink" },
        { spell = AA.id.spell.SHIMMER, message = "Target used Shimmer" }
    },
    [AA.id.class.ROGUE] = {
        { spell = AA.id.spell.SHADOWSTEP, message = "Target used Shadowstep" }
    }
}

local function ccable(unit, options)
    options = options or {}
    local timeAhead = options.timeAhead or 0
    local castBuffer = options.castBuffer or 0
    local isCloseRange = options.closeRange or options.close or options.aoe or false
    local effect = options.effect
    local ignoreCC = options.ignoreCC or false
    local dr = options.dr
    local maxDR = options.maxDR
    local allowQuarterDR = options.allowQuarterDR or options.ignoreDR or false
    local drAfter = options.drAfter or options.ccableAfter
    local bcc = options.bcc or false
    local checkRooted = options.checkRooted or false
    local ignoreDR = options.ignoreDR or false
    local checkAttackers = options.checkAttackers or options.bcc or false
    local attackersDontCountSelf = options.attackersDontCountSelf or false
    local drWindow = options.drWindow or 12
    local drWindowDanger = options.drWindowDanger or 6
    local ignoreLock = options.ignoreLock or false

    local notCastingCC = not AA.player.castID or not CC_CAST_SPELLS[AA.player.castID]
    -- allow quarter DR while casting
    if CC_CAST_SPELLS[AA.player.castID] then
        allowQuarterDR = true
    end

    -- Add current cast remains to castBuffer if casting
    if AA.player.castID then
        castBuffer = castBuffer + AA.player.castRemains
    end

    -- Add castBuffer to timeAhead
    timeAhead = timeAhead + castBuffer

    if AA.pvp and not unit.player and not unit.dummy then
        return false, "Target is not a player in PvP"
    end

    -- Only check CC/lock timing if not ignoring CC
    if not ignoreCC then
        -- Hard CC threshold
        local ccRemains = unit.ccRemains
        if ccRemains >= 3 then
            return false, "Target CC-ed"
        end

        local currentlyInterruptable = castBuffer > 0 and AA.player.interruptable(castBuffer) or false

        -- Check CC with interruptability consideration
        if ccRemains > 0 then
            local willBeInterruptable = castBuffer > 0 and not currentlyInterruptable and AA.player.interruptable(ccRemains + castBuffer)
            if not willBeInterruptable and (ccRemains - timeAhead) > AA.gcd then
                return false, "Target is already CC'd"
            end
        end

        -- All lock checks
        if not ignoreLock then
            -- Healer lock check
            local healerLockRemains = unit.healerLockRemains
            if healerLockRemains >= 3 then
                return false, "Target healer locked"
            end

            -- Check healer lock with interruptability consideration
            if healerLockRemains > 0 then
                local willBeInterruptable = castBuffer > 0 and not currentlyInterruptable and AA.player.interruptable(healerLockRemains + castBuffer)
                if not willBeInterruptable and (healerLockRemains - timeAhead) > AA.gcd then
                    return false, "Healer is locked out"
                end
            end

            ---- Check regular lock (only for non-healers)
            --if not unit.healer and not unit.casting and not unit.channeling then
            --    local lockRemains = unit.lockRemains
            --    if lockRemains > 0 then
            --        local willBeInterruptable = castBuffer > 0 and not currentlyInterruptable and AA.player.interruptable(lockRemains + castBuffer)
            --        if not willBeInterruptable and (lockRemains - timeAhead) > 0.5 + AA.gcd then
            --            return false, "Target is locked out"
            --        end
            --    end
            --end
        end
    end

    -- Close range checks
    if isCloseRange then
        if timeAhead < AA.gcd then
            if unit.speed > 20 then
                return false, "Target is too fast"
            end

            if not unit.losLiteral then
                return false, "Target not in LoS"
            end
        end

        if unit.used(336126, AA.delays.human.now) then
            return false, "Target used trinket"
        end

        local escapeAbilities = CLASS_BLINK_ABILITIES[unit.class3]
        if escapeAbilities then
            for _, ability in ipairs(escapeAbilities) do
                if unit.used(ability.spell, AA.delays.human.now) then
                    return false, ability.message
                end
            end
        end
    end

    -- DR-based checks
    if dr then
        if dr == AA.id.dr.ROOT then
            if unit.class3 == AA.id.class.DRUID then
                return false, "Target is a druid"
            end

            if unit.debuffRemains(AA.id.spell.URSOL_VORTEX_DEBUFF) - timeAhead > 1 then
                return false, "Target in Ursol's Vortex"
            end
        end

        -- DR immunity check
        if unit.drImmune({ timeAhead = timeAhead, dr = dr, allowQuarterDR = allowQuarterDR }) then
            if not allowQuarterDR then
                return false, "Target is DR immune (quarter DR not allowed)"
            else
                return false, "Target is DR immune"
            end
        end

        -- Check for Death Mark/Spear debuffs for specific DR types
        if (dr == AA.id.dr.POLY or dr == AA.id.dr.DISORIENT or dr == AA.id.dr.INCAPACITATE or dr == AA.id.dr.FEAR) then
            if unit.debuffFrom(DO_NOT_CC_DEBUFFS) then
                return false, "Target has Death Mark or Spear"
            end
        end

        -- Helper function to get DR info based on DR type
        local function getDRInfo(unit_2, drType, timeOffset)
            timeOffset = timeOffset or 0
            
            if drType == AA.id.dr.DISORIENT then
                return unit_2.disorientDR, unit_2.disorientDRRemains - timeOffset
            elseif drType == AA.id.dr.FEAR then
                return unit_2.fearDR, unit_2.fearDRRemains - timeOffset
            elseif drType == AA.id.dr.INCAPACITATE then
                return unit_2.incapacitateDR, unit_2.incapacitateDRRemains - timeOffset
            elseif drType == AA.id.dr.POLY then
                return unit_2.polyDR, unit_2.polyDRRemains - timeOffset
            elseif drType == AA.id.dr.STUN then
                return unit_2.stunDR, unit_2.stunDRRemains - timeOffset
            elseif drType == AA.id.dr.ROOT then
                return unit_2.rootDR, unit_2.rootDRRemains - timeOffset
            elseif drType == AA.id.dr.SILENCE then
                return unit_2.silenceDR, unit_2.silenceDRRemains - timeOffset
            elseif drType == AA.id.dr.HORROR then
                return unit_2.horrorDR, unit_2.horrorDRRemains - timeOffset
            elseif drType == AA.id.dr.MC then
                return unit_2.mcDR, unit_2.mcDRRemains - timeOffset
            elseif drType == AA.id.dr.CYCLONE then
                return unit_2.cycloneDR, unit_2.cycloneDRRemains - timeOffset
            elseif drType == AA.id.dr.DISARM then
                return unit_2.disarmDR, unit_2.disarmDRRemains - timeOffset
            elseif drType == AA.id.dr.KNOCKBACK then
                return unit_2.knockbackDR, unit_2.knockbackDRRemains - timeOffset
            elseif drType == AA.id.dr.CHARGE then
                return unit_2.chargeDR, unit_2.chargeDRRemains - timeOffset
            elseif drType == AA.id.dr.RNDSTUN or drType == AA.id.dr.RND_STUN then
                return unit_2.rndstunDR, unit_2.rndstunDRRemains - timeOffset
            elseif drType == AA.id.dr.RNDROOT or drType == AA.id.dr.RND_ROOT then
                return unit_2.rndrootDR, unit_2.rndrootDRRemains - timeOffset
            end
            
            return 1, 0
        end

        local currentDR, drRemains = getDRInfo(unit, dr, timeAhead)

        -- If DR has expired (negative remains), reset to full DR
        if drRemains <= 0 then
            currentDR = 1
            drRemains = 0
        end

        -- Always prevent CC when DR is at 0.25 and less than 15 seconds remain
        if currentDR == 0.25 and drRemains < 15 then
            return false, "0.25 DR too late"
        end

        -- Max DR check
        if maxDR then
            local requiredDR = type(maxDR) == "number" and maxDR or 1
            if currentDR < requiredDR then
                return false, "Target DR below required threshold"
            end
        end

        -- DR window timing checks
        if not ignoreDR and notCastingCC and currentDR < 1 then
            local danger = AA.enemies.danger()
            if drRemains < drWindow
                    and not danger
                    and (unit.ccRemains - timeAhead) <= 0
            then
                return false, "Saving for better DR window"
            end

            if drRemains < drWindowDanger then
                return false, "DR window too short"
            end
        end

        if drAfter then
            drAfter.drAfter = nil
            drAfter.timeAhead = drAfter.timeAhead + timeAhead

            local drAfterDR = drAfter.dr
            local drAfterTimeAhead = drAfter.timeAhead or 0

            if not drAfterDR then
                return false, "drAfter.dr is required"
            end
            local skipCheck = false

            if currentDR == 1 then
                local danger = AA.enemies.danger()
                local afterDR, afterDRRemains = getDRInfo(unit, drAfterDR, drAfterTimeAhead)

                skipCheck = (afterDR < 1 and afterDRRemains > drWindow)
                        or danger
                        or (unit.ccRemains - timeAhead) > 0
            end

            if not skipCheck then
                local ccableAfter, reason = unit.ccable(drAfter)
                if not ccableAfter then
                    return false, "Target not " .. tostring(drAfterDR) .. "-able after - reason: " .. (reason or "unknown")
                end
            end
        end
    end

    -- Effect-based immunity checks
    if effect == "magic" then
        if (unit.magicEffectImmunityRemains - timeAhead) > 0 then
            return false, "Target immune to magic"
        end
    elseif effect == "physical" then
        if (unit.physicalEffectImmunityRemains - timeAhead) > 0 then
            return false, "Target immune to physical effects"
        end
    end

    -- Rooted melee check
    if checkRooted then
        if unit.melee and unit.target.exists
                and unit.target.enemy
                and not unit.meleeRangeOf(unit.target)
                and (unit.rootRemains - timeAhead) > 1 + AA.gcd then
            return false, "Melee target is rooted"
        end
    end

    if timeAhead <= (AA.gcd * 2) and notCastingCC then
        if checkAttackers then
            if unit.hasAttackers({ bcc = bcc, dontCountSelf = attackersDontCountSelf }) then
                return false, "Target has attackers"
            end
        end

        if unit.incoming().cc then
            return false, "Incoming CC on target"
        end
    end

    return true
end

local function ccableCacheKey(unit, options)
    local parts = {}

    parts[#parts + 1] = tostring(unit.guid)

    if options then
        if options.timeAhead then
            local rounded = floor(options.timeAhead + 0.5)
            parts[#parts + 1] = "ta" .. rounded
        end
        if options.castBuffer then
            local rounded = floor(options.castBuffer + 0.5)
            parts[#parts + 1] = "cb" .. rounded
        end
        if options.closeRange or options.close or options.aoe then
            parts[#parts + 1] = "cr1"
        end
        if options.effect then
            parts[#parts + 1] = "ef" .. options.effect:sub(1, 1)
        end
        if options.ignoreCC then
            parts[#parts + 1] = "ic1"
        end
        if options.dr then
            parts[#parts + 1] = "dr" .. options.dr:sub(1, 1)
        end
        if options.maxDR ~= nil then
            parts[#parts + 1] = "mdr" .. tostring(options.maxDR)
        end
        if options.allowQuarterDR then
            parts[#parts + 1] = "qdr1"
        end
        if options.drAfter or options.ccableAfter then
            local drAfter = options.drAfter or options.ccableAfter
            if drAfter.dr then
                parts[#parts + 1] = "dra" .. tostring(drAfter.dr)
            end
            if drAfter.timeAhead then
                local rounded = floor(drAfter.timeAhead + 0.5)
                parts[#parts + 1] = "data" .. rounded
            end
        end
        if options.bcc then
            parts[#parts + 1] = "bcc1"
        end
        if options.checkRooted then
            parts[#parts + 1] = "chr1"
        end
        if options.ignoreDR then
            parts[#parts + 1] = "idr1"
        end
        if options.checkAttackers then
            parts[#parts + 1] = "ca1"
        end
        if options.attackersDontCountSelf then
            parts[#parts + 1] = "adcs1"
        end
        if options.drWindow and options.drWindow ~= 12 then
            parts[#parts + 1] = "dw" .. options.drWindow
        end
        if options.drWindowDanger and options.drWindowDanger ~= 6 then
            parts[#parts + 1] = "dwd" .. options.drWindowDanger
        end
        if options.ignoreLock then
            parts[#parts + 1] = "il1"
        end
    end

    return concat(parts, "_")
end

local ccableCache = AA.cch:new(3, ccable, ccableCacheKey)
AA.addObjectFunction("ccable", ccableCache)
