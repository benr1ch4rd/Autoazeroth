-- PORTED TO AA -- aa/ported/utils/score.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utils/score.lua.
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

local unlocker, AA = ...;

local format = string.format
local min = math.min
local max = math.max
local insert = table.insert
local sort = table.sort
local ipairs = ipairs

local WEIGHTS = {
    NEGATIVE_HP = 1000,
    RECENT_DAMAGE_MULTIPLIER = 5,
    ATTACKER_CDS_PVP = 70,
    TOTAL_ATTACKERS_PVP = 60,
    MELEE_ATTACKERS_PVP = 50,
    TOTAL_ATTACKERS_PVE = 30,
    BEST_DEFENSIVE_REMAINS_MULTIPLIER = -40,
    BEST_DEFENSIVE_READY = -80,
    DEFENSIVE_REMAINS_MULTIPLIER = -20,
    ANY_DEFENSIVE_READY = -50,
    ROLE_MULTIPLIER = 40,
    CLASS_MULTIPLIER = 30,
    ARMOR_CLOTH = 20,
    ARMOR_LEATHER = 15,
    ARMOR_MAIL = 10,
    ARMOR_PLATE = 5,
    HP_DEFICIT_PVE = 10,
    HP_DEFICIT_PVP = 8,
    LOW_HP_PENALTY = 20,
    LOS_BONUS = 20
}

local DEFENSIVE_REMAINS_CAP = 5

local healingScoringFunctionRaw = function(friend)
    local score = 0
    local breakdown = {}

    local function addScore(amount, reason)
        score = score + amount
        local formattedAmount = format("%.2f", amount)
        insert(breakdown, reason .. ": " .. (amount >= 0 and "+" or "") .. formattedAmount .. "\n")
    end

    if friend.hp < 0 then
        addScore(WEIGHTS.NEGATIVE_HP, "Negative HP")
    end

    local recentDamage = friend.damageReceived(2)
    addScore(recentDamage * WEIGHTS.RECENT_DAMAGE_MULTIPLIER, "Recent damage amount")

    -- Add predictive damage scoring for PvE based on HP remaining after damage
    if AA.pve then
        local survivalResult = friend.willSurviveEvents({
            timeWindow = 3, -- Check next 3 seconds
            skipActiveBuffs = false
        })

        if survivalResult and survivalResult.eventCount > 0 then
            -- Use inverse of HP remaining as score (lower HP remaining = higher score)
            -- Negative values (overkill) give even higher scores
            local hpAfter = survivalResult.hpRemaining or 100

            -- Score = how much HP they're losing (can exceed 100 for overkill)
            -- -50% HP = 150 score multiplier, -100% HP = 200 score multiplier, etc.
            local vulnerabilityScore = (100 - hpAfter) * 10

            addScore(vulnerabilityScore, "Vulnerability from incoming damage (HP after: " .. format("%.0f%%", hpAfter) .. ")")
        end
    end

    local attackers = friend.attackers()

    if AA.pvp then
        addScore(attackers.cds * WEIGHTS.ATTACKER_CDS_PVP, "Attacker CDs")
        addScore(attackers.total * WEIGHTS.TOTAL_ATTACKERS_PVP, "Total attackers")
        addScore(attackers.melee * WEIGHTS.MELEE_ATTACKERS_PVP, "Melee attackers")
    else
        addScore(attackers.total * WEIGHTS.TOTAL_ATTACKERS_PVE, "Total attackers")
    end

    if AA.player.combat then
        local defensives = friend.defensives()
        local defensivesReady = friend.defensivesReady()

        if defensives.best > 0 then
            local bestRemains = defensives.bestRemains or 0
            if bestRemains > 0 then
                local cappedRemains = min(bestRemains, DEFENSIVE_REMAINS_CAP)
                addScore(cappedRemains * WEIGHTS.BEST_DEFENSIVE_REMAINS_MULTIPLIER,
                        format("Best defensive remains (%.1fs)", bestRemains))
            end
        end

        if defensivesReady.best > 0 then
            addScore(WEIGHTS.BEST_DEFENSIVE_READY, "Best defensive ready")
        end

        if defensives.total > 0 then
            local otherRemains = defensives.remains or 0
            if otherRemains > 0 then
                local cappedRemains = min(otherRemains, DEFENSIVE_REMAINS_CAP)
                addScore(cappedRemains * WEIGHTS.DEFENSIVE_REMAINS_MULTIPLIER,
                        format("Defensive remains (%.1fs)", otherRemains))
            end
        end

        if defensivesReady.total > 0 then
            addScore(WEIGHTS.ANY_DEFENSIVE_READY, "Any defensive ready")
        end
    end

    local roleScore = 0
    local roleReason = ""
    if AA.pve and friend.tank then
        roleScore = 3
        roleReason = "Tank"
    elseif not AA.arena then
        if friend.guid == AA.player.guid then
            roleScore = 2
            roleReason = "Self"
        elseif friend.healer then
            roleScore = 1
            roleReason = "Healer"
        end
    end
    if roleScore > 0 then
        addScore(roleScore * WEIGHTS.ROLE_MULTIPLIER, roleReason .. " role")
    end

    local classScore = 0
    local classReason = ""
    if AA.pve then
        if friend.melee then
            classScore = 2
            classReason = "Melee"
        elseif friend.ranged then
            classScore = 1
            classReason = "Ranged"
        end
    else
        if friend.ranged then
            classScore = 2
            classReason = "Ranged"
        elseif friend.melee then
            classScore = 1
            classReason = "Melee"
        end
    end
    if classScore > 0 then
        addScore(classScore * WEIGHTS.CLASS_MULTIPLIER, classReason .. " class")
    end

    local armorType = friend.armorType or "unknown"
    if armorType == "cloth" then
        addScore(WEIGHTS.ARMOR_CLOTH, "Cloth armor")
    elseif armorType == "leather" then
        addScore(WEIGHTS.ARMOR_LEATHER, "Leather armor")
    elseif armorType == "mail" then
        addScore(WEIGHTS.ARMOR_MAIL, "Mail armor")
    elseif armorType == "plate" then
        addScore(WEIGHTS.ARMOR_PLATE, "Plate armor")
    end

    if friend.damageType == "magic" then
        addScore(10, "Magic damage type")
    end

    if AA.pve then
        addScore((100 - friend.hpa) * WEIGHTS.HP_DEFICIT_PVE, "HP% deficit PvE")
    else
        local hpaForScoring = AA.player.combat and friend.hpa or min(friend.hpa, 100)
        addScore((100 - hpaForScoring) * WEIGHTS.HP_DEFICIT_PVP, "HP% deficit PvP")
    end

    local healthPenalty = 0
    if friend.hpa < 30 then
        healthPenalty = (30 - friend.hp) * WEIGHTS.LOW_HP_PENALTY
        addScore(healthPenalty, "Very low HP penalty")
    end

    if friend.hpa < 90 and friend.los then
        addScore(WEIGHTS.LOS_BONUS, "Line of sight")
    end

    if AA.player.combat then
        local hotSpells = {
            { id = AA.id.spell.CENARION_WARD_HOT, name = "Cenarion Ward", weight = 2 },
            { id = AA.id.spell.CENARION_WARD, name = "Cenarion Ward", weight = 2 },
            { id = AA.id.spell.WILD_GROWTH, name = "Wild Growth", weight = 1 },
            { id = AA.id.spell.GERMINATION, name = "Germination", weight = 1 },
            { id = AA.id.spell.LIFEBLOOM, name = "Lifebloom", weight = 1 },
            { id = AA.id.spell.REGROWTH, name = "Regrowth", weight = 1 },
            { id = AA.id.spell.REJUVENATION, name = "Rejuvenation", weight = 1 }
        }

        for _, hot in ipairs(hotSpells) do
            local buffRemains = friend.buffRemains(hot.id)
            if buffRemains > 0 then
                addScore(-buffRemains * (hot.weight or 1), hot.name .. " remaining")
            end
        end
    end

    local maxHealthScore = (19000000 - friend.maxHealth) / 100000
    addScore(maxHealthScore, "Max health delimiter")

    insert(breakdown, "TOTAL SCORE: " .. format("%.2f", score) .. "\n")
    return score, breakdown
end
local healingScoringFunction = AA.cch:new(1, function(friend)
    local score, _ = healingScoringFunctionRaw(friend)
    return score
end)

local getViableHealingTargetsRaw = function()
    if not AA.fgroup or #AA.fgroup <= 1 then
        return {}
    end

    return AA.fgroup.filter(function(friend)
        if friend.dead then
            return
        end

        if not AA.arena and friend.dist > AA.player.range() then
            return
        end

        if AA.pve and AA.bestEnemyTarget and friend.tank then
            local tankBuster = AA.TankBuster()
            local tankBusterIncoming = tankBuster and AA.time < tankBuster.prepareTime and friend.isUnit(tankBuster.target)

            if not AA.Setting("dog_tank", false) and not tankBusterIncoming then
                if friend.defensives().total == 0 then
                    if friend.hpa > 60 then
                        return
                    end
                else
                    if friend.hpa > 30 then
                        return
                    end
                end
            elseif friend.hpa > 80 then
                return
            end
        end

        if friend.immuneHealing then
            -- Exception: Always include if they won't survive incoming damage
            if AA.pve and friend.willSurviveEvents then
                local survivalResult = friend.willSurviveEvents({
                    timeWindow = 2,
                    skipActiveBuffs = false
                })

                if survivalResult and not survivalResult.survives then
                    return true  -- Include even if immune, they need healing
                end
            end
            return
        end

        return true
    end)
end
local getViableHealingTargets = AA.cch:new(1, getViableHealingTargetsRaw)

AA.getBestHealingTarget = function()
    if AA.target.friend and AA.target.dummy then
        return AA.target
    end
    local viableTargets = getViableHealingTargets()
    if #viableTargets == 0 then
        return AA.player
    end
    return viableTargets.priority(healingScoringFunction) or AA.player
end

AA.BHT = function(n)
    n = n or 0

    if n == 0 then
        return AA.bestHealingTarget
    end

    local viableTargets = getViableHealingTargets()

    if #viableTargets <= n then
        return nil
    end

    local sorted = {}
    for i = 1, #viableTargets do
        local friend = viableTargets[i]
        insert(sorted, {
            friend = friend,
            score = healingScoringFunction(friend)
        })
    end

    sort(sorted, function(a, b)
        return a.score > b.score
    end)

    return sorted[n + 1] and sorted[n + 1].friend or nil
end

local ENEMY_WEIGHTS = {
    USER_KILL_TARGET = 200,

    EXECUTE_RANGE = 100,

    ATTACKER_COUNT_PVP = 100,
    MELEE_ATTACKER_PVP = 80,
    ATTACKER_CDS_PVP = 150,
    ATTACKER_COUNT_PVE = 30,

    DEFENSIVE_READY = -50,
    BEST_DEFENSIVE_REMAINS_MULTIPLIER = -40,
    DEFENSIVE_REMAINS_MULTIPLIER = -20,

    ROLE_MULTIPLIER = 40,
    HEALER_PENALTY_ARENA = -150,
    HEALER_BONUS_MELEE_2V2 = 450,
    RANGED_BONUS_MELEE_2V2 = 450,

    HP_DEFICIT_PVP = 5,
    TTD_WEIGHT = 5,

    IN_RANGE = 150,
    IN_LOS = 150,
    FACING_PLAYER = 100,
    DISTANCE_PENALTY = -10,

    IMMUNE_ALL_REMAINS_MULTIPLIER = -100,
    IMMUNE_TYPE_REMAINS_MULTIPLIER = -50,

    BCC_REMAINS_MULTIPLIER = -50,

    STUNNED_REMAINS_MULTIPLIER = 30,
    STUNNED_ROGUE_PRESSURE = 100,

    IMMUNE_ALL_DEFAULT = -200,
    IMMUNE_TYPE_DEFAULT = -150,

    BCC_ACTIVE = -100,
    INCOMING_CC = -30
}

local IMMUNITY_REMAINS_CAP = 5
local BCC_REMAINS_THRESHOLD = 3
local BCC_REMAINS_CAP = 3

local enemyScoringFunctionRaw = function(enemy, options)
    options = options or {}
    local score = 0
    local breakdown = {}

    local function addScore(amount, reason)
        score = score + amount
        local formattedAmount = format("%.2f", amount)
        insert(breakdown, reason .. ": " .. (amount >= 0 and "+" or "") .. formattedAmount .. "\n")
    end

    if AA.pve then
        local cappedTtd = min(enemy.ttd, 100)
        addScore(cappedTtd * ENEMY_WEIGHTS.TTD_WEIGHT, "TTD factor")

        local attackers = enemy.attackers({ dontCountSelf = true, shallow = true })
        addScore(attackers.total * ENEMY_WEIGHTS.ATTACKER_COUNT_PVE, "Attacker count")
    else
        if enemy.hp <= 25 and enemy.hpa <= 40 then
            local damageType = AA.player.damageType
            local immuneToExecute = false

            if damageType == "physical" then
                immuneToExecute = enemy.immunePhysicalDamage
            elseif damageType == "magic" then
                immuneToExecute = enemy.immuneMagicDamage
            else
                immuneToExecute = enemy.immunePhysicalDamage and enemy.immuneMagicDamage
            end

            if not immuneToExecute then
                addScore(ENEMY_WEIGHTS.EXECUTE_RANGE, "Execute range")
            end
        end

        local trustTeammates = AA.bot or AA.Setting("trust_teammate_targeting", false)
        local attackers = enemy.attackers({ dontCountSelf = trustTeammates, shallow = true })
        addScore(attackers.total * ENEMY_WEIGHTS.ATTACKER_COUNT_PVP, "Attacker count")
        if attackers.cds > 0 then
            addScore(attackers.cds * ENEMY_WEIGHTS.ATTACKER_CDS_PVP, "Attacker cooldowns")
        end
        if attackers.melee > 0 then
            addScore(attackers.melee * ENEMY_WEIGHTS.MELEE_ATTACKER_PVP, "Melee attacker bonus")
        end

        local defensives = enemy.defensives()
        if defensives.best > 0 then
            local bestRemains = defensives.bestRemains
            if bestRemains > 0 then
                local cappedRemains = min(bestRemains, DEFENSIVE_REMAINS_CAP)
                addScore(cappedRemains * ENEMY_WEIGHTS.BEST_DEFENSIVE_REMAINS_MULTIPLIER,
                        format("Best defensive remains (%.1fs)", bestRemains))
            end
        end
        if defensives.total > 0 then
            local otherRemains = defensives.remains
            if otherRemains > 0 then
                local cappedRemains = min(otherRemains, DEFENSIVE_REMAINS_CAP)
                addScore(cappedRemains * ENEMY_WEIGHTS.DEFENSIVE_REMAINS_MULTIPLIER,
                        format("Defensive remains (%.1fs)", otherRemains))
            end
        end

        local defensivesReady = enemy.defensivesReady and enemy.defensivesReady() or { total = 0 }
        if defensivesReady.total > 0 then
            addScore(ENEMY_WEIGHTS.DEFENSIVE_READY, "Defensive ready")
        end

        local enemyHpa = enemy.hpa or 0
        local hpDeficitScore = 0
        if enemyHpa < 100 then
            local hpDeficit = 100 - enemyHpa
            if enemyHpa > 80 then
                local reduction = hpDeficit / 20
                hpDeficit = hpDeficit * reduction
            end
            hpDeficitScore = hpDeficit * ENEMY_WEIGHTS.HP_DEFICIT_PVP
        end
        addScore(hpDeficitScore, "HP% deficit")

        if #AA.fgroup == 2 and AA.player.melee and not AA.player.class3 == AA.id.class.HUNTER then
            if enemy.healer then
                addScore(ENEMY_WEIGHTS.HEALER_BONUS_MELEE_2V2, "Healer bonus melee 2v2 (arena)")
            end

            if enemy.ranged then
                local rangedBonus = ENEMY_WEIGHTS.RANGED_BONUS_MELEE_2V2
                if enemy.class3 == AA.id.class.HUNTER then
                    local otherRangedCount = (options.otherRangedCount or 0)
                    if otherRangedCount > 0 then
                        rangedBonus = rangedBonus - 150
                    end
                end
                addScore(rangedBonus, "Ranged bonus melee 2v2 (arena)")
            end
        end

        if AA.arena and enemy.isUnit(AA.focus) then
            local focusPenalty = ENEMY_WEIGHTS.HEALER_PENALTY_ARENA
            addScore(focusPenalty, "Focus penalty (arena)")
        end

        if AA.arena and enemy.healer then
            local healerPenalty = ENEMY_WEIGHTS.HEALER_PENALTY_ARENA
            if AA.player.ranged then
                healerPenalty = healerPenalty * 3
            end
            if AA.player.class3 == AA.id.class.HUNTER then
                healerPenalty = healerPenalty * 2
            end
            addScore(healerPenalty, "Healer penalty (arena)")
        elseif not AA.arena and enemy.healer then
            addScore(3 * ENEMY_WEIGHTS.ROLE_MULTIPLIER, "Healer role")
        end

        if AA.arena then
            local arenaPriority = AA.Setting("arena_target_priority", "none")
            if arenaPriority ~= "none" and enemy.isUnit(AA[arenaPriority]) then
                addScore(ENEMY_WEIGHTS.USER_KILL_TARGET, "Arena target priority")
            end
        end

        local ccMultiplier = AA.player.healer and 2 or 1
        local healerFocusMultiplier = (enemy.healer or enemy.isUnit(AA.focus)) and 2 or 1

        if enemy.bcc then
            local rootBeamed = enemy.rootbeamed
            local bccFactor = rootBeamed and 2 or 1

            addScore(ENEMY_WEIGHTS.BCC_ACTIVE * ccMultiplier * bccFactor * healerFocusMultiplier, "Has breakable CC")

            local bccRemains = enemy.bccRemains
            if bccRemains > BCC_REMAINS_THRESHOLD then
                local extraRemains = min(bccRemains - BCC_REMAINS_THRESHOLD, BCC_REMAINS_CAP)
                addScore(extraRemains * ENEMY_WEIGHTS.BCC_REMAINS_MULTIPLIER * ccMultiplier * bccFactor * healerFocusMultiplier,
                        format("Breakable CC remains (%.1fs)", bccRemains))
            end
        end

        if enemy.isUnit(AA.ccTarget) then
            local incoming = enemy.incoming()
            if incoming.cc then
                addScore(ENEMY_WEIGHTS.INCOMING_CC * ccMultiplier, "Incoming CC")
            end
        end
    end

    local healerMultiplier = (AA.pvp and AA.player.healer) and 2 or 1
    local losFaceRangeMultiplier = (AA.player.healer or enemy.hpa <= 30) and 2 or 1

    local playerRange = AA.player.range()
    local enemyDist = enemy.dist or 999

    if enemyDist <= playerRange then
        addScore(ENEMY_WEIGHTS.IN_RANGE * losFaceRangeMultiplier, "In range")
    else
        local distanceOver = enemyDist - playerRange
        addScore(distanceOver * ENEMY_WEIGHTS.DISTANCE_PENALTY, format("Out of range by %.1f yards", distanceOver))
    end

    if enemy.los or AA.bgbot or AA.arenabot then
        addScore(ENEMY_WEIGHTS.IN_LOS * losFaceRangeMultiplier, "Line of sight")
    end

    if (enemy.distLiteral > 10 and enemy.playerFacing) or AA.bgbot or AA.arenabot then
        addScore(ENEMY_WEIGHTS.FACING_PLAYER * losFaceRangeMultiplier, "Facing player")
    end

    local damageType_2 = AA.player.damageType
    local physicalImmunityRemains = enemy.physicalDamageImmunityRemains or 0
    local magicImmunityRemains = enemy.magicDamageImmunityRemains or 0

    if enemy.immunePhysicalDamage and enemy.immuneMagicDamage then
        addScore(ENEMY_WEIGHTS.IMMUNE_ALL_DEFAULT * healerMultiplier, "Immune to all damage")
        local combinedRemains = max(physicalImmunityRemains, magicImmunityRemains)
        local cappedRemains = min(max(combinedRemains, 0), IMMUNITY_REMAINS_CAP)
        if cappedRemains > 0 then
            addScore(cappedRemains * ENEMY_WEIGHTS.IMMUNE_ALL_REMAINS_MULTIPLIER * healerMultiplier,
                    format("Immune to all damage (%.1fs)", combinedRemains))
        end
    elseif damageType_2 == "physical" then
        if enemy.immunePhysicalDamage then
            addScore(ENEMY_WEIGHTS.IMMUNE_TYPE_DEFAULT * healerMultiplier, "Immune to our physical damage")
            local cappedRemains = min(max(physicalImmunityRemains, 0), IMMUNITY_REMAINS_CAP)
            if cappedRemains > 0 then
                addScore(cappedRemains * ENEMY_WEIGHTS.IMMUNE_TYPE_REMAINS_MULTIPLIER * healerMultiplier,
                        format("Immune to our physical damage (%.1fs)", physicalImmunityRemains))
            end
        end
    elseif damageType_2 == "magic" then
        if enemy.immuneMagicDamage then
            addScore(ENEMY_WEIGHTS.IMMUNE_TYPE_DEFAULT * healerMultiplier, "Immune to our magic damage")
            local cappedRemains = min(max(magicImmunityRemains, 0), IMMUNITY_REMAINS_CAP)
            if cappedRemains > 0 then
                addScore(cappedRemains * ENEMY_WEIGHTS.IMMUNE_TYPE_REMAINS_MULTIPLIER * healerMultiplier,
                        format("Immune to our magic damage (%.1fs)", magicImmunityRemains))
            end
        end
    end

    local touchOfKarmaRemains = enemy.buffRemains(AA.id.spell.TOUCH_OF_KARMA_BUFF)
    if touchOfKarmaRemains > 0 and AA.fgroup.danger() then
        local cappedRemains = min(max(touchOfKarmaRemains, 0), IMMUNITY_REMAINS_CAP)
        addScore(ENEMY_WEIGHTS.IMMUNE_TYPE_DEFAULT * healerMultiplier, "Touch of Karma active")
        addScore(cappedRemains * ENEMY_WEIGHTS.IMMUNE_TYPE_REMAINS_MULTIPLIER * healerMultiplier,
                format("Touch of Karma active (%.1fs)", touchOfKarmaRemains))
    end

    local ultimatePenitenceRemains = enemy.buffRemains(AA.id.spell.ULTIMATE_PENITENCE)
    if ultimatePenitenceRemains > 0 then
        local cappedRemains = min(max(ultimatePenitenceRemains, 0), IMMUNITY_REMAINS_CAP)
        addScore(ENEMY_WEIGHTS.IMMUNE_TYPE_DEFAULT * healerMultiplier, "Ultimate Penitence active")
        addScore(cappedRemains * ENEMY_WEIGHTS.IMMUNE_TYPE_REMAINS_MULTIPLIER * healerMultiplier,
                format("Ultimate Penitence active (%.1fs)", ultimatePenitenceRemains))
    end

    if (AA.bgbot or AA.arenabot) and AA.player.melee then
        local ascensionRemains = enemy.buffRemains(161862)
        if ascensionRemains > 0 then
            local cappedRemains = min(max(ascensionRemains, 0), IMMUNITY_REMAINS_CAP)
            addScore(ENEMY_WEIGHTS.IMMUNE_TYPE_DEFAULT * healerMultiplier, "Ascension active")
            addScore(cappedRemains * ENEMY_WEIGHTS.IMMUNE_TYPE_REMAINS_MULTIPLIER * healerMultiplier,
                    format("Ascension active (%.1fs)", ascensionRemains))
        end
    end

    local maxHealthScore = (19000000 - enemy.maxHealth) / 100000
    addScore(maxHealthScore, "Max health delimiter")

    insert(breakdown, "TOTAL SCORE: " .. format("%.2f", score) .. "\n")
    return score, breakdown
end

local function enemyScoringCacheKey(enemy, options)
    local key = enemy.guid or "unknown"
    if options then
        if options.requireMelee then
            key = key .. "_melee"
        end
        if options.otherRangedCount then
            key = key .. "_rc" .. options.otherRangedCount
        end
        if options.rogueAttackers and options.rogueAttackers[enemy.guid] then
            key = key .. "_ra" .. options.rogueAttackers[enemy.guid]
        end
    end
    return key
end

local enemyScoringFunction = AA.cch:new(1, function(enemy, options)
    local score, _ = enemyScoringFunctionRaw(enemy, options)
    return score
end, enemyScoringCacheKey)

AA.enemyScoringFunction = enemyScoringFunction
AA.enemyScoringFunctionRaw = enemyScoringFunctionRaw

-- Owner, 2026-11-07: "we should never target a horde pet ... the prio is the
-- player during pvp, not the pet". An ENEMY PLAYER'S PET is recognised only on a
-- definite read (a nil is a question, so unreadable = not a pet = as before):
-- a "Pet-" guid, or the engine's own other-player's-pet trait on a non-player.
-- (The host-side twin is AA.IsEnemyPet in aa/core/compat.lua.)
local function isEnemyPet(enemy)
    local ok, yes = pcall(function()
        -- WoW: Forever (classic) ONLY: this engine copy is shared with retail, and
        -- retail's picks must not change. Same major-version rule as
        -- aa/core/flavour.lua (classic lines are below 9); unknown counts as retail.
        local version, _, _, interfaceNum = GetBuildInfo()
        local maj
        if type(version) == "string" then maj = tonumber(version:match("^(%d+)%.")) end
        if not maj and type(interfaceNum) == "number" and interfaceNum > 0 then
            maj = math.floor(interfaceNum / 10000)
        end
        if not (maj ~= nil and maj < 9) then return false end
        if enemy.player == true then return false end
        local g = enemy.guid
        local pet = (type(g) == "string" and g:sub(1, 4) == "Pet-") or enemy.ispet == true
        -- Enemy TOTEM (creature type id 11, language independent): a target while
        -- Settings > Combat > Attack PvP Totems is ON (default). An unreadable
        -- type fails CLOSED -- a pet stays a pet.
        local tok, tid = pcall(function() return (select(1, CreatureType(enemy.truePointer))) end)
        local allowed = true
        if AA.HostConfig then allowed = AA.HostConfig("combat.attack_pvp_totems", true) ~= false end
        local isTotem = tok and type(tid) == "number" and tid == 11
        if pet then return not (isTotem and allowed) end
        return isTotem and not allowed
    end)
    return ok and yes == true
end

-- An enemy player's pet is NEVER a viable target (owner, 2026-11-07: "never
-- target"), player present or not, no fallback. This is the single place the
-- rule lives.
local function dropEnemyPets(list)
    if #list == 0 then return list end
    local hasPet = false
    for i = 1, #list do
        if isEnemyPet(list[i]) then hasPet = true; break end
    end
    if not hasPet then return list end
    return list.filter(function(enemy) return not isEnemyPet(enemy) end)
end

local getViableEnemyTargetsRaw = function(options)
    options = options or {}

    if not AA.enemies or #AA.enemies == 0 then
        return {}
    end

    local function applyFilters(enemy, skipLosDistFacing)
        if enemy.dead then
            return
        end

        if not AA.arenabot
                and not AA.bgbot
                and enemy.dist > 60 then
            return
        end

        if options.requireMelee and not enemy.meleeRange then
            return
        end

        if not skipLosDistFacing then
            if not AA.arena and enemy.dist > AA.player.range() then
                return
            end

            if not AA.arena or (AA.player.specID == AA.id.spec.DISCIPLINE) then
                local losThreshold = (AA.bgbot or AA.arenabot) and 4 or 2
                if enemy.timeOutOfLoS > losThreshold then
                    return
                end

                if not enemy.los and not AA.bgbot and not AA.arenabot then
                    return
                end

                if not AA.bgbot and not AA.arenabot and not enemy.playerFacing then
                    return
                end

                if enemy.dist > AA.player.range() then
                    return
                end
            end
        end

        if AA.pvp and AA.player.healer then
            if enemy.bcc then
                return
            end

            if enemy.isUnit(AA.ccTarget) then
                local incoming = enemy.incoming()
                if incoming.cc then
                    return
                end
            end
        end

        if AA.pvp then
            local damageType = AA.player.damageType
            if damageType == "magic" then
                local magicImmunityRemains = enemy.magicDamageImmunityRemains
                if magicImmunityRemains > 5 then
                    return
                end
            elseif damageType == "physical" then
                local physicalImmunityRemains = enemy.physicalDamageImmunityRemains
                if physicalImmunityRemains > 5 then
                    return
                end
            elseif damageType == "mixed" then
                local magicImmunityRemains = enemy.magicDamageImmunityRemains
                if magicImmunityRemains > 5 then
                    local physicalImmunityRemains = enemy.physicalDamageImmunityRemains
                    if physicalImmunityRemains > 5 then
                        return
                    end
                end
            end
        end

        return true
    end

    local strictTargets = AA.enemies.filter(function(enemy)
        return applyFilters(enemy, false)
    end)

    if #strictTargets > 0 then
        return dropEnemyPets(strictTargets)
    end

    if AA.bgbot or AA.arenabot then
        return dropEnemyPets(AA.enemies.filter(function(enemy)
            return applyFilters(enemy, true)
        end))
    end

    return strictTargets
end

local getViableEnemyTargets = AA.cch:new(1, getViableEnemyTargetsRaw)

AA.getBestEnemyTarget = function(options)
    if AA.target.enemy
            and AA.player.used(AA.id.spell.HARPOON, 3) then
        return AA.target
    end

    options = options or {}
    local viableTargets = getViableEnemyTargets(options)

    if #viableTargets == 0 then
        return nil
    end

    if #AA.fgroup == 2 and AA.player.melee and not options.otherRangedCount then
        local count = 0
        AA.enemies.loop(function(enemy)
            if enemy.ranged or enemy.specID == AA.id.spec.DISCIPLINE then
                count = count + 1
            end
        end)
        options.otherRangedCount = count
    end

    if not options.rogueAttackersComputed then
        options.rogueAttackers = {}
        AA.group.loop(function(friend)
            if friend.class3 == AA.id.class.ROGUE then
                AA.enemies.loop(function(enemy)
                    if friend.attacking(enemy) then
                        options.rogueAttackers[enemy.guid] = (options.rogueAttackers[enemy.guid] or 0) + 1
                    end
                end)
            end
        end)
        options.rogueAttackersComputed = true
    end

    local bestTarget = viableTargets.priority(function(enemy)
        return enemyScoringFunction(enemy, options)
    end)

    if bestTarget and AA.__dev then
        local _, breakdown = enemyScoringFunctionRaw(bestTarget, options)
        AA.bestEnemyTargetBreakdown = table.concat(breakdown)
    end

    return bestTarget
end

AA.BET = function(n, options)
    n = n or 0
    options = options or {}

    if n == 0 then
        return AA.bestEnemyTarget
    end

    local viableTargets = getViableEnemyTargets(options)

    if #viableTargets <= n then
        return nil
    end

    if #AA.fgroup == 2 and AA.player.melee and not options.otherRangedCount then
        local count = 0
        AA.enemies.loop(function(enemy)
            if enemy.ranged or enemy.specID == AA.id.spec.DISCIPLINE then
                count = count + 1
            end
        end)
        options.otherRangedCount = count
    end

    if not options.rogueAttackersComputed then
        options.rogueAttackers = {}
        AA.group.loop(function(friend)
            if friend.class3 == AA.id.class.ROGUE then
                AA.enemies.loop(function(enemy)
                    if friend.attacking(enemy) then
                        options.rogueAttackers[enemy.guid] = (options.rogueAttackers[enemy.guid] or 0) + 1
                    end
                end)
            end
        end)
        options.rogueAttackersComputed = true
    end

    local sorted = {}
    for i = 1, #viableTargets do
        local enemy = viableTargets[i]
        insert(sorted, {
            enemy = enemy,
            score = enemyScoringFunction(enemy, options)
        })
    end

    sort(sorted, function(a, b)
        return a.score > b.score
    end)

    return sorted[n + 1] and sorted[n + 1].enemy or nil
end

AA.onTick(function()
    if AA.saved.misc_auto_target or AA.bgbot or AA.arenabot then
        AA.AutoTarget()
    end

    if AA.saved.misc_auto_focus then
        AA.AutoFocus()
    end
end, true)
