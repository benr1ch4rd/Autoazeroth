-- PORTED TO AA -- aa/ported/utils/survivability.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utils/survivability.lua.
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

local function extractLargestNumber(text)
    if not text then
        return nil
    end

    local maxValue
    for match in string.gmatch(text, "%d[%d%.,%s]*") do
        local normalized = string.gsub(match, "[%s%.,]", "")
        if #normalized > 0 then
            local value = tonumber(normalized)
            if value and (not maxValue or value > maxValue) then
                maxValue = value
            end
        end
    end

    return maxValue
end

local function armorToPhysicalDR(armor)
    local K = 8950
    local denominator = armor + K
    if denominator <= 0 then
        return 0
    end
    return armor / denominator
end

local function calculateDamageReduction(params)
    --[[
    params = {
        versatility = 0.1,           -- Versatility as decimal (10% = 0.1)
        avoidance = 0.05,            -- Avoidance as decimal (5% = 0.05)
        armor = 15000,               -- Armor value
        isPhysical = true,           -- Is damage physical?
        isAoE = false,               -- Is damage AoE?
        ignoresArmor = false,        -- Does damage ignore armor?
        stagger = 0.0,               -- Stagger percentage for Brewmaster Monks (0-1)
        defensives = {               -- Active defensive abilities
            { damageReduction = 30, damageType = nil },     -- 30% all damage
            { damageReduction = 20, damageType = "magic" }, -- 20% magic only
            { aoeDamageReduction = 40 },                    -- 40% AoE only
        },
        customDRs = { 10, 5 },       -- Additional custom DRs as percentages
    }
    ]]

    local damageMultiplier = 1.0
    if params.versatility then
        damageMultiplier = damageMultiplier * (1 - params.versatility / 2)
    end

    if params.isAoE and params.avoidance then
        damageMultiplier = damageMultiplier * (1 - params.avoidance)
    end

    if params.isPhysical and not params.ignoresArmor and params.armor then
        damageMultiplier = damageMultiplier * (1 - armorToPhysicalDR(params.armor))
    end

    local incomingDamage = params.incomingDamage or 0

    if params.defensives and incomingDamage > 0 then
        local damageAfterBasic = incomingDamage * damageMultiplier

        for _, defensive in ipairs(params.defensives) do
            local effectiveReduction = 0

            if defensive.damageReduction then
                local applies = not defensive.damageType or
                        (defensive.damageType == "magic" and not params.isPhysical) or
                        (defensive.damageType == "physical" and params.isPhysical)

                if applies then
                    effectiveReduction = defensive.damageReduction / 100
                end
            end

            if defensive.aoeDamageReduction and params.isAoE then
                local aoeReduction = defensive.aoeDamageReduction / 100
                if effectiveReduction > 0 then
                    local combinedMultiplier = (1 - effectiveReduction) * (1 - aoeReduction)
                    effectiveReduction = 1 - combinedMultiplier
                else
                    effectiveReduction = aoeReduction
                end
            end

            if effectiveReduction > 0 then
                if defensive.damageReductionCap and defensive.damageReductionCapType then
                    local capValue = 0
                    if defensive.damageReductionCapType == "health_percentage" then
                        local maxHealth = params.maxHealth or params.currentHealth or 0
                        capValue = maxHealth * (defensive.damageReductionCap or 0)
                    elseif defensive.damageReductionCapType == "raw_amount" then
                        capValue = defensive.damageReductionCap or 0
                    end

                    local wouldPrevent = damageAfterBasic * effectiveReduction

                    if wouldPrevent > capValue then
                        if damageAfterBasic > 0 then
                            effectiveReduction = capValue / damageAfterBasic
                        else
                            effectiveReduction = 0
                        end
                    end
                end

                local reductionMultiplier = 1 - effectiveReduction
                damageMultiplier = damageMultiplier * reductionMultiplier
                damageAfterBasic = damageAfterBasic * reductionMultiplier
            end
        end
    end

    if params.customDRs then
        for _, dr in ipairs(params.customDRs) do
            damageMultiplier = damageMultiplier * (1 - dr / 100)
        end
    end

    return 1 - damageMultiplier
end

local function calculateAbsorbs(params)
    --[[
    params = {
        health = 500000,             -- Current max health
        versatility = 0.1,           -- Versatility as decimal
        mainStat = 15000,            -- Intellect/Strength/Agility
        absorbs = {                  -- Active absorb effects
            { healthMultiplier = 0.3, versAffected = true },  -- 30% HP absorb affected by vers
            { spMultiplier = 2.5, versAffected = true },      -- SP-based absorb
            { raw = 50000 },                                  -- Raw absorb value
        },
        customAbsorbs = { 25000, 10000 },  -- Additional raw absorb values
    }
    ]]

    local totalAbsorbs = 0

    if params.absorbs then
        for _, absorb in ipairs(params.absorbs) do
            local absorbValue = 0

            if absorb.raw then
                absorbValue = absorb.raw
                if absorb.versAffected and params.versatility then
                    absorbValue = absorbValue * (1 + params.versatility)
                end
            elseif absorb.healthMultiplier and params.health then
                absorbValue = params.health * absorb.healthMultiplier
                if absorb.versAffected and params.versatility then
                    absorbValue = absorbValue * (1 + params.versatility)
                end
            elseif absorb.spMultiplier and params.mainStat then
                absorbValue = params.mainStat * absorb.spMultiplier
                if absorb.versAffected and params.versatility then
                    absorbValue = absorbValue * (1 + params.versatility)
                end
            elseif absorb.apMultiplier and params.mainStat then
                local apMultiplier = params.isIntellect and 1.04 or 1.02
                local ap = params.mainStat * apMultiplier
                absorbValue = ap * absorb.apMultiplier
                if absorb.versAffected and params.versatility then
                    absorbValue = absorbValue * (1 + params.versatility)
                end
            end

            totalAbsorbs = totalAbsorbs + math.floor(absorbValue)
        end
    end

    if params.customAbsorbs then
        for _, absorb in ipairs(params.customAbsorbs) do
            totalAbsorbs = totalAbsorbs + absorb
        end
    end

    return totalAbsorbs
end

local function calculateStagger(params)
    --[[
    params = {
        damage = number,                 -- Incoming damage amount
        staggerPercent = number,         -- Base stagger percentage (0.35 to 0.9 typically)
        isPhysical = boolean,           -- Is damage physical? (Stagger works better on physical)
        isMagic = boolean,              -- Is damage magic? (Stagger reduced for magic)
        currentStagger = number,        -- Current staggered damage pool
        maxHealth = number,             -- Max health for stagger cap calculation
    }

    Returns:
        {
            instantDamage = number,      -- Damage taken immediately
            staggeredDamage = number,    -- Damage added to stagger pool
            totalStaggerPool = number,   -- Total stagger pool after this hit
            staggerPercent = number,     -- Percentage of max health as stagger
        }
    ]]

    if not params.staggerPercent or params.staggerPercent <= 0 then
        return {
            instantDamage = params.damage or 0,
            staggeredDamage = 0,
            totalStaggerPool = params.currentStagger or 0,
            staggerPercent = 0
        }
    end

    local damage = params.damage or 0
    local staggerRatio = params.staggerPercent or 0

    if params.isMagic then
        staggerRatio = staggerRatio * 0.65
    end

    local staggeredDamage = damage * staggerRatio
    local instantDamage = damage - staggeredDamage

    local totalStaggerPool = (params.currentStagger or 0) + staggeredDamage

    local maxStaggerPool = params.maxHealth or 1000000
    if totalStaggerPool > maxStaggerPool then
        local excess = totalStaggerPool - maxStaggerPool
        instantDamage = instantDamage + excess
        totalStaggerPool = maxStaggerPool
    end

    return {
        instantDamage = instantDamage,
        staggeredDamage = staggeredDamage,
        totalStaggerPool = totalStaggerPool,
        staggerPercent = (totalStaggerPool / (params.maxHealth or 1)) * 100
    }
end

local function calculateHealth(params)
    --[[
    params = {
        baseHealth = 500000,         -- Base health
        healthIncreases = { 30, 20 } -- Health increase percentages
    }
    ]]

    local health = params.baseHealth or 0

    if params.healthIncreases then
        for _, increase in ipairs(params.healthIncreases) do
            health = health * (1 + increase / 100)
        end
    end

    return math.floor(health)
end

local function willSurvive(params)
    --[[
    Parameters: Single table with fields:
        -- Damage info
        incomingDamage = number          -- Total incoming damage
        isPhysical = boolean             -- True if physical damage
        isAoE = boolean                  -- True if AoE damage
        ignoresArmor = boolean           -- True if damage ignores armor
        
        -- Character stats
        currentHealth = number           -- Current health (including absorbs)
        maxHealth = number               -- Maximum health
        versatility = number             -- Versatility as decimal (0.1 = 10%)
        avoidance = number               -- Avoidance as decimal
        armor = number                   -- Armor value
        mainStat = number                -- Main stat value
        isIntellect = boolean            -- True if intellect is main stat
        
        -- Defensives
        defensives = table               -- List of defensive objects
        healthIncreases = table          -- List of health increase percentages
        absorbs = table                  -- List of absorb objects

        -- Custom additions
        customDRs = table                -- Additional damage reduction percentages
        customAbsorbs = table            -- Additional absorb amounts
        startingAbsorbs = number         -- Active absorbs already reflected in currentHealth
        baseCurrentHealth = number       -- Optional explicit health value before absorbs
    
    Returns:
        {
            survives = boolean           -- Whether unit survives
            healthRemaining = number     -- Absolute health remaining
            hpRemaining = number         -- Health % remaining
            effectiveDamage = number     -- Damage after all reductions
            reducedDamage = number       -- Damage after reductions
            damageReduction = number     -- Total damage reduction applied
            absorbsUsed = number         -- Amount of absorbs consumed
            effectiveHealth = number     -- Effective health with absorbs
            startingAbsorbs = number     -- Active absorbs considered at start
            remainingAbsorbs = number    -- Active absorbs remaining after damage
        }
    ]]

    local totalDR = calculateDamageReduction({
        versatility = params.versatility,
        avoidance = params.avoidance,
        armor = params.armor,
        isPhysical = params.isPhysical,
        isAoE = params.isAoE,
        ignoresArmor = params.ignoresArmor,
        defensives = params.defensives,
        customDRs = params.customDRs,
        incomingDamage = params.incomingDamage,
        currentHealth = params.currentHealth,
        maxHealth = params.maxHealth,
    })

    local reducedDamage = params.incomingDamage * (1 - totalDR)

    local startingAbsorbs = math.max(0, params.startingAbsorbs or 0)

    local healthBase = params.currentHealth or 0
    if params.baseCurrentHealth ~= nil then
        healthBase = params.baseCurrentHealth
    else
        healthBase = healthBase - startingAbsorbs
    end
    if healthBase < 0 then
        healthBase = 0
    end

    local effectiveCurrentHealth = calculateHealth({
        baseHealth = healthBase,
        healthIncreases = params.healthIncreases
    })

    local maxHealthBase = params.maxHealth
    if not maxHealthBase then
        maxHealthBase = (params.currentHealth or 0) - startingAbsorbs
        if maxHealthBase < 0 then
            maxHealthBase = 0
        end
    end

    local effectiveMaxHealth = calculateHealth({
        baseHealth = maxHealthBase,
        healthIncreases = params.healthIncreases
    })

    local additionalAbsorbs = calculateAbsorbs({
        health = effectiveMaxHealth,
        versatility = params.versatility,
        mainStat = params.mainStat,
        isIntellect = params.isIntellect,
        absorbs = params.absorbs,
        customAbsorbs = params.customAbsorbs,
    })

    local totalAbsorbs = startingAbsorbs + additionalAbsorbs

    local effectiveHealth = effectiveCurrentHealth + totalAbsorbs

    local damageTaken = math.max(0, reducedDamage - totalAbsorbs)
    local absorbsUsed = math.min(totalAbsorbs, reducedDamage)
    local healthRemaining = effectiveHealth - reducedDamage
    local survives = healthRemaining > 0

    local hpRemaining = effectiveMaxHealth > 0 and (healthRemaining / effectiveMaxHealth * 100) or 0
    local damageTakenPercent = effectiveMaxHealth > 0 and (damageTaken / effectiveMaxHealth * 100) or 0
    local reducedDamagePercent = effectiveMaxHealth > 0 and (reducedDamage / effectiveMaxHealth * 100) or 0
    local absorbsPercent = effectiveMaxHealth > 0 and (totalAbsorbs / effectiveMaxHealth * 100) or 0
    local currentHealthPercent = effectiveMaxHealth > 0 and (effectiveCurrentHealth / effectiveMaxHealth * 100) or 0

    return {
        survives = survives,
        healthRemaining = healthRemaining,
        damageTaken = damageTaken,
        reducedDamage = reducedDamage,
        totalDR = totalDR,
        currentHealth = effectiveCurrentHealth,
        maxHealth = effectiveMaxHealth,
        totalAbsorbs = totalAbsorbs,
        effectiveHealth = effectiveHealth,
        startingAbsorbs = startingAbsorbs,
        absorbsUsed = absorbsUsed,
        remainingAbsorbs = totalAbsorbs - absorbsUsed,
        overkill = survives and 0 or math.abs(healthRemaining),
        hpRemaining = hpRemaining,
        damageTakenPercent = damageTakenPercent,
        reducedDamagePercent = reducedDamagePercent,
        absorbsPercent = absorbsPercent,
        currentHealthPercent = currentHealthPercent,
        totalDRPercent = totalDR * 100,
    }
end

local function getDefensiveInfo(spellId)
    local defensivesList = AA.GetList("defensives") or {}
    if not defensivesList then
        return nil
    end

    local info = defensivesList[spellId]
    if not info then
        return nil
    end

    return {
        damageReduction = info.damageReduction,
        aoeDamageReduction = info.aoeDamageReduction,
        healthIncrease = info.healthIncrease,
        damageType = info.damageType,
        best = info.best,
        damageReductionCap = info.damageReductionCap,
        damageReductionCapType = info.damageReductionCapType,
    }
end

local function aggregateEventsByType(events)
    if not events or #events == 0 then
        return nil
    end

    local grouped = {
        physical = { damage = 0, totalTickDamage = 0, tickInstances = 0, isBleed = false, isAoE = nil, ignoresArmor = nil },
        magic = { damage = 0, totalTickDamage = 0, tickInstances = 0, isBleed = false, isAoE = nil, ignoresArmor = nil },
        physical_magic = { damage = 0, totalTickDamage = 0, tickInstances = 0, isBleed = false, isAoE = nil, ignoresArmor = nil },
        magic_physical = { damage = 0, totalTickDamage = 0, tickInstances = 0, isBleed = false, isAoE = nil, ignoresArmor = nil }
    }

    for _, event in ipairs(events) do
        if event.damageInfo then
            local damageType = event.damageInfo.damageType or "magic"
            local group = grouped[damageType]

            if group then
                group.damage = group.damage + (event.damageInfo.damage or 0)

                local ticks = event.damageInfo.damageTicks or 0
                local tickDamage = (event.damageInfo.damageTick or 0) * ticks
                if tickDamage > 0 then
                    group.totalTickDamage = group.totalTickDamage + tickDamage
                    group.tickInstances = group.tickInstances + ticks
                end

                if event.damageInfo.isBleed then
                    group.isBleed = true
                end

                -- If ANY event is not AoE, the group is not AoE (conservative approach)
                if event.damageInfo.isAoE ~= true then
                    group.isAoE = false
                elseif group.isAoE == nil then
                    group.isAoE = true
                end

                -- If ANY event doesn't ignore armor, the group doesn't ignore armor
                if event.damageInfo.ignoresArmor ~= true then
                    group.ignoresArmor = false
                elseif group.ignoresArmor == nil then
                    group.ignoresArmor = true
                end
            end
        end
    end

    local result = {}
    for damageType, group in pairs(grouped) do
        if group.damage > 0 or group.totalTickDamage > 0 then
            local entry = {
                damage = group.damage,
                damageTick = group.tickInstances > 0 and (group.totalTickDamage / group.tickInstances) or nil,
                damageTicks = group.tickInstances > 0 and group.tickInstances or 0,
                damageType = damageType,
                isBleed = group.isBleed
            }

            if group.isAoE then
                entry.isAoE = true
            end

            if group.ignoresArmor then
                entry.ignoresArmor = true
            end

            result[damageType] = entry
        end
    end

    return result
end

local function calculateAdjustedDamageInfo(info, now, timeWindow)
    local evTime = info.damageTime or now
    local dt = evTime - now

    if dt >= 0 and dt <= timeWindow then
        -- For instant/initial damage without DoT, return as-is
        if not info.damageTicks or info.damageTicks == 0 or not info.duration or info.duration == 0 then
            return info
        end

        -- For future DoTs, calculate ticks that occur within the window
        local timeInWindowAfterLanding = (now + timeWindow) - evTime

        if timeInWindowAfterLanding <= 0 then
            -- DoT lands exactly at window end, only initial damage counts
            return {
                damage = info.damage or 0,
                damageTick = 0,
                damageTicks = 0,
                damageType = info.damageType,
                isBleed = info.isBleed,
                isAoE = info.isAoE,
                damageTime = evTime,
                duration = 0,
                isTrash = info.isTrash
            }
        end

        local tickInterval = info.duration / info.damageTicks
        if tickInterval <= 0 then
            return nil
        end

        -- Calculate ticks that occur within the remaining window
        local ticksInWindow = math.ceil(math.min(timeInWindowAfterLanding, info.duration) / tickInterval)
        ticksInWindow = math.min(ticksInWindow, info.damageTicks)

        if ticksInWindow > 0 then
            return {
                damage = info.damage or 0,
                damageTick = info.damageTick,
                damageTicks = ticksInWindow,
                damageType = info.damageType,
                isBleed = info.isBleed,
                isAoE = info.isAoE,
                damageTime = evTime,
                duration = math.min(timeInWindowAfterLanding, info.duration),
                isTrash = info.isTrash
            }
        else
            -- No ticks in window, only initial damage
            return {
                damage = info.damage or 0,
                damageTick = 0,
                damageTicks = 0,
                damageType = info.damageType,
                isBleed = info.isBleed,
                isAoE = info.isAoE,
                damageTime = evTime,
                duration = 0,
                isTrash = info.isTrash
            }
        end
    end

    if dt < 0 and info.damageTicks and info.damageTicks > 0 and info.duration and info.duration > 0 then
        local dotEndTime = evTime + info.duration
        local timeToEnd = dotEndTime - now

        if timeToEnd > 0 then
            local tickInterval = info.duration / info.damageTicks
            if tickInterval <= 0 then
                return nil
            end
            local timeSinceStart = now - evTime
            local ticksPassed = math.floor(timeSinceStart / tickInterval)
            local ticksRemaining = math.max(0, info.damageTicks - ticksPassed)

            if ticksRemaining > 0 then
                local timeInCurrentInterval = timeSinceStart % tickInterval
                local timeToNextTick = timeInCurrentInterval == 0 and 0 or (tickInterval - timeInCurrentInterval)

                local ticksInWindow
                if timeToNextTick <= math.min(timeWindow, timeToEnd) then
                    local timeAfterNextTick = math.min(timeWindow, timeToEnd) - timeToNextTick
                    ticksInWindow = 1 + math.floor(timeAfterNextTick / tickInterval)
                else
                    ticksInWindow = 0
                end
                ticksInWindow = math.min(ticksInWindow, ticksRemaining)

                if ticksInWindow > 0 then
                    return {
                        damage = 0,
                        damageTick = info.damageTick,
                        damageTicks = ticksInWindow,
                        damageType = info.damageType,
                        isBleed = info.isBleed,
                        isAoE = info.isAoE,
                        damageTime = now,
                        duration = math.min(timeWindow, timeToEnd),
                        isTrash = info.isTrash
                    }
                end
            end
        end
    end

    return nil
end

local function willSurviveRaw(unit, spell, options)
    --[[
    Parameters:
        unit: Target unit to check survivability

        spell: Damage info object with fields:
            damage = number              -- Initial damage amount
            damageTick = number          -- Damage per tick
            damageTicks = number         -- Number of ticks
            damageType = string          -- "physical", "magic", "physical_magic", "magic_physical"
            isBleed = boolean            -- True if physical DoT ignores armor
            isAoE = boolean              -- True if AoE damage
            ignoresArmor = boolean       -- True if damage ignores armor
            damageTime = number          -- When damage will occur
            isTrash = boolean            -- True if from trash mob (for M+ scaling)

        options: Optional settings:
            timeAhead = number           -- Project defensives forward in time (default: 0)
            defensives = table           -- List of defensive spell IDs to simulate
            skipActiveBuffs = boolean    -- Skip current defensive buffs (default: false)
            customDRs = table            -- Additional damage reduction percentages
            customAbsorbs = table        -- Additional absorb amounts

    Returns:
        {
            survives = boolean           -- Whether unit survives
            remainingHealth = number     -- Absolute health remaining
            remainingHealthPercent = number -- Health % remaining
            effectiveDamage = number     -- Damage after all reductions
            damageReduction = number     -- Total damage reduction applied (0-1)
            absorbsUsed = number         -- Amount of absorbs consumed
            effectiveHealth = number     -- Effective health with absorbs
            damageType = string          -- Damage type
            baseDamage = number          -- Base damage before scaling
            scaledDamage = number        -- Damage after M+ scaling
            keyLevel = number            -- M+ key level (if applicable)
            isFortified = boolean        -- Fortified week
            isTyrannical = boolean       -- Tyrannical week
            isTrash = boolean            -- From trash mob
            timeAhead = number           -- Time projection used
            damageTime = number          -- When damage occurs
            totalTickDamage = number     -- Total tick damage (if DoT)
            totalDamageWithTicks = number -- Total damage including ticks
            tickCount = number           -- Number of ticks (if DoT)
            damagePerTick = number       -- Damage per tick (if DoT)
            isBleed = boolean            -- Is bleed effect
        }
    ]]

    options = options or {}
    spell = spell or {}

    local timeAhead = options.timeAhead or 0
    if spell.damageTime and spell.damageTime > 0 then
        timeAhead = math.max(0, spell.damageTime - AA.time)
    end

    local damageType = spell.damageType or "physical"
    local isPhysical = (damageType == "physical")
    local isSplitType = (damageType == "physical_magic" or damageType == "magic_physical")
    local isMagic = (damageType == "magic") or isSplitType

    local magicImmunityRemains = unit.magicDamageImmunityRemains or 0
    local physicalImmunityRemains = unit.physicalDamageImmunityRemains or 0

    local currentHPPercent = (unit.health / unit.maxHealth) * 100

    local immunityDuration = 0
    if isPhysical and not isMagic then
        immunityDuration = physicalImmunityRemains
    elseif isMagic and not isPhysical then
        immunityDuration = magicImmunityRemains
    elseif isSplitType then
        immunityDuration = math.min(physicalImmunityRemains, magicImmunityRemains)
    end

    if immunityDuration > timeAhead then
        return {
            survives = true,
            healthRemaining = unit.health,
            hpRemaining = currentHPPercent,
            effectiveDamage = 0,
            reducedDamage = 0,
            totalDR = 1.0,
            currentHealth = unit.health,
            maxHealth = unit.maxHealth,
            totalAbsorbs = 0,
            effectiveHealth = unit.health,
            overkill = 0,
            damageTaken = 0,
            damageTakenPercent = 0,
            reducedDamagePercent = 0,
            absorbsPercent = 0,
            currentHealthPercent = currentHPPercent,
            totalDRPercent = 100,
            immunityProtected = true,
            immunityType = isPhysical and "physical" or "magic",
            immunityRemaining = immunityDuration
        }
    end

    local currentHealth = unit.health
    local maxHealth = unit.maxHealth
    local versatility = (unit.versatility or 0) / 100
    local avoidance = (unit.avoidance or 0) / 100
    local armor = unit.armor or 0

    local staggerPercent = 0
    local currentStaggerPool = 0
    local isBrewmaster = unit.specID == AA.id.spec.BREWMASTER

    if isBrewmaster then
        currentStaggerPool = unit.stagger or 0
        staggerPercent = 0.35

        if unit.buff(196737) then
            staggerPercent = staggerPercent + 0.05
        end

        if unit.buff(120954) or unit.buff(243435) then
            staggerPercent = staggerPercent + 0.15
        end

        staggerPercent = math.min(staggerPercent, 0.9)

        if unit.buff(215479) then
            staggerPercent = staggerPercent * 2.0
        end
    end

    local currentAbsorbs = 0
    if timeAhead <= AA.gcd * 2 then
        currentAbsorbs = unit.absorbs or 0
    end

    if options.customAbsorbs then
        for _, absorb in ipairs(options.customAbsorbs) do
            currentAbsorbs = currentAbsorbs + absorb
        end
    end

    local startingAbsorbs = currentAbsorbs
    currentHealth = currentHealth + startingAbsorbs

    local defensives = {}
    local simulatedHealthIncreases = {}
    local absorbs = {}

    if options.defensives then
        for _, spellId in ipairs(options.defensives) do
            local info = getDefensiveInfo(spellId)
            if info then
                if info.damageReduction or info.aoeDamageReduction then
                    table.insert(defensives, {
                        damageReduction = info.damageReduction,
                        aoeDamageReduction = info.aoeDamageReduction,
                        damageType = info.damageType,
                        damageReductionCap = info.damageReductionCap,
                        damageReductionCapType = info.damageReductionCapType,
                        spellId = spellId,
                    })
                end
                if info.healthIncrease then
                    table.insert(simulatedHealthIncreases, info.healthIncrease)
                end
            end
        end
    end

    if not options.skipActiveBuffs then
        local activeDefensives = unit.defensives()

        if activeDefensives.details then
            for spellId, info in pairs(activeDefensives.details) do
                if info.remains > timeAhead then
                    if info.damageReduction or info.aoeDamageReduction then
                        local defensive = {
                            damageReduction = info.damageReduction,
                            aoeDamageReduction = info.aoeDamageReduction,
                            damageType = info.damageType,
                            damageReductionCap = info.damageReductionCap,
                            damageReductionCapType = info.damageReductionCapType,
                        }

                        if info.damageReductionCap and info.damageReductionCapType then
                            local description = unit.buffDescription(spellId)
                            if description then
                                local parsedCapacity = extractLargestNumber(description)
                                if parsedCapacity then
                                    defensive.damageReductionCap = parsedCapacity
                                    defensive.damageReductionCapType = "raw_amount"
                                    defensive.remainingDamageReductionCap = parsedCapacity
                                end
                            end
                        end

                        table.insert(defensives, defensive)
                    end
                end
            end
        end
    end

    local keyLevel, activeAffixIDs = 0, {}
    if C_ChallengeMode then
        local info = { C_ChallengeMode.GetActiveKeystoneInfo() }
        keyLevel = info[1] or 0
        activeAffixIDs = info[2] or {}
    end

    local isFortified = false
    local isTyrannical = false

    for _, affixID in ipairs(activeAffixIDs) do
        if affixID == 10 then
            isFortified = true
        elseif affixID == 9 then
            isTyrannical = true
        end
    end

    local isTrash = spell.isTrash or false

    local scalingFactor = 1

    local __2, instanceType, difficulty = GetInstanceInfo()
    if instanceType == "raid" then
        if difficulty == 14 then
            scalingFactor = 0.36
        elseif difficulty == 15 then
            scalingFactor = 0.49
        elseif difficulty == 16 then
            scalingFactor = 1.0
        elseif difficulty == 17 then
            scalingFactor = 0.27
        end
    end

    if keyLevel > 0 then
        for level = 3, keyLevel do
            scalingFactor = scalingFactor * (level >= 11 and 1.1 or 1.07)
        end

        if isFortified and isTrash then
            scalingFactor = scalingFactor * 1.2
        elseif isTyrannical and not isTrash then
            scalingFactor = scalingFactor * 1.15
        end
    end

    local scaledDamage = math.floor((spell.damage or 0) * scalingFactor)

    local totalDamage = scaledDamage
    local scaledTickDamage = 0

    if spell.damageTick and spell.damageTicks and spell.damageTicks > 0 then
        scaledTickDamage = math.floor(spell.damageTick * spell.damageTicks * scalingFactor)
        totalDamage = scaledDamage + scaledTickDamage
    end

    local staggerResult = nil
    local actualDamageToMitigate = totalDamage
    local additionalStaggerTick = 0

    if isBrewmaster and staggerPercent > 0 and isPhysical and not spell.isBleed then
        staggerResult = calculateStagger({
            damage = totalDamage,
            staggerPercent = staggerPercent,
            isPhysical = true,
            isMagic = false,
            currentStagger = currentStaggerPool,
            maxHealth = maxHealth
        })

        actualDamageToMitigate = staggerResult.instantDamage
        additionalStaggerTick = staggerResult.staggeredDamage / 10
    end

    local result

    local needsSplitCalculation = (isSplitType and scaledTickDamage > 0) or
            (damageType == "physical" and spell.isBleed and scaledDamage > 0 and scaledTickDamage > 0)

    if needsSplitCalculation then
        local initialIsPhysical, tickIsPhysical, tickIgnoresArmor

        if isSplitType then
            initialIsPhysical = (damageType == "physical_magic")
            tickIsPhysical = (damageType == "magic_physical")
            tickIgnoresArmor = spell.isBleed and tickIsPhysical
        else
            initialIsPhysical = true
            tickIsPhysical = true
            tickIgnoresArmor = true
        end

        local initialResult = willSurvive({
            incomingDamage = scaledDamage,
            isPhysical = initialIsPhysical,
            isAoE = spell.isAoE or false,
            ignoresArmor = spell.ignoresArmor or false,
            currentHealth = currentHealth,
            startingAbsorbs = startingAbsorbs,
            baseCurrentHealth = unit.health,
            maxHealth = maxHealth,
            versatility = versatility,
            avoidance = avoidance,
            armor = armor,
            defensives = defensives,
            healthIncreases = simulatedHealthIncreases,
            absorbs = absorbs,
            customDRs = options.customDRs,
            customAbsorbs = {},
        })

        local remainingAbsorbs = math.max(0, initialResult.remainingAbsorbs or (initialResult.totalAbsorbs - initialResult.reducedDamage))
        local healthPortionAfterInitial = math.max(0, (initialResult.currentHealth or 0) - (initialResult.damageTaken or 0))
        local healthAfterInitial = healthPortionAfterInitial + remainingAbsorbs

        local tickResult = willSurvive({
            incomingDamage = scaledTickDamage,
            isPhysical = tickIsPhysical,
            isAoE = spell.isAoE or false,
            ignoresArmor = tickIgnoresArmor,
            currentHealth = healthAfterInitial,
            startingAbsorbs = remainingAbsorbs,
            baseCurrentHealth = healthPortionAfterInitial,
            maxHealth = maxHealth,
            versatility = versatility,
            avoidance = avoidance,
            armor = armor,
            defensives = defensives,
            healthIncreases = simulatedHealthIncreases,
            absorbs = {},
            customDRs = options.customDRs,
            customAbsorbs = {},
        })

        result = tickResult
        result.initialDamageReduced = initialResult.reducedDamage
        result.tickDamageReduced = tickResult.reducedDamage
        result.totalDamage = scaledDamage + scaledTickDamage

    else
        local damageIgnoresArmor = spell.ignoresArmor

        if damageType == "physical" and spell.isBleed and scaledDamage == 0 and scaledTickDamage > 0 then
            damageIgnoresArmor = true
        end

        local damageToCalculate = actualDamageToMitigate

        result = willSurvive({
            incomingDamage = damageToCalculate,
            isPhysical = isPhysical,
            isAoE = spell.isAoE or false,
            ignoresArmor = damageIgnoresArmor,

            currentHealth = currentHealth, -- Already includes absorbs
            startingAbsorbs = startingAbsorbs,
            baseCurrentHealth = unit.health,
            maxHealth = maxHealth,
            versatility = versatility,
            avoidance = avoidance,
            armor = armor,

            defensives = defensives,
            healthIncreases = simulatedHealthIncreases,
            absorbs = absorbs,

            customDRs = options.customDRs,
            customAbsorbs = {},
        })

        if staggerResult then
            local staggerTickDamageTotal = additionalStaggerTick * 10

            local reductionMultiplier = 1 - (result.totalDR or 0)
            if reductionMultiplier < 0 then
                reductionMultiplier = 0
            elseif reductionMultiplier > 1 then
                reductionMultiplier = 1
            end

            local mitigatedStaggerDamage = staggerTickDamageTotal * reductionMultiplier

            result.healthRemaining = result.healthRemaining - mitigatedStaggerDamage
            local resultMaxHealth = result.maxHealth or maxHealth
            result.hpRemaining = resultMaxHealth > 0 and (result.healthRemaining / resultMaxHealth * 100) or 0

            result.staggerApplied = true
            result.staggeredDamage = staggerResult.staggeredDamage
            result.staggerPoolTotal = staggerResult.totalStaggerPool
            result.staggerPercent = staggerResult.staggerPercent
            result.staggerTickDamageRaw = staggerTickDamageTotal
            result.staggerTickDamageMitigated = mitigatedStaggerDamage

            if result.healthRemaining <= 0 then
                result.survives = false
            end
        end
    end

    if scaledTickDamage > 0 then
        result.totalTickDamage = scaledTickDamage
        result.totalDamageWithTicks = totalDamage
        result.tickCount = spell.damageTicks
        result.damagePerTick = math.floor(scaledTickDamage / spell.damageTicks)
        result.isBleed = spell.isBleed or false
    end

    result.damageType = damageType
    result.baseDamage = spell.damage or 0
    result.scaledDamage = scaledDamage
    result.keyLevel = keyLevel
    result.isFortified = isFortified
    result.isTyrannical = isTyrannical
    result.isTrash = isTrash
    result.timeAhead = timeAhead
    result.damageTime = spell.damageTime

    return result
end

local function willSurviveCacheKey(unit, spell, options)
    local parts = {}

    parts[#parts + 1] = tostring(unit.guid)

    if spell then
        if spell.damage then
            parts[#parts + 1] = "d" .. (spell.damage or 0)
            parts[#parts + 1] = "dt" .. (spell.damageTick or 0)
            parts[#parts + 1] = "dts" .. (spell.damageTicks or 0)
            parts[#parts + 1] = spell.damageType or "magic"
            if spell.isAoE then
                parts[#parts + 1] = "aoe"
            end
            if spell.isTrash then
                parts[#parts + 1] = "tr"
            end
        elseif spell.id then
            parts[#parts + 1] = "sid" .. spell.id
        end
    end

    if options then
        if options.defensives then
            local defIds = {}
            for _, def in ipairs(options.defensives) do
                table.insert(defIds, def or 0)
            end
            table.sort(defIds)
            parts[#parts + 1] = "def" .. table.concat(defIds, ",")
        end
        if options.skipActiveBuffs then
            parts[#parts + 1] = "sab"
        end
    end

    return table.concat(parts, "_")
end

local willSurviveCached = AA.cch:new(1, willSurviveRaw, willSurviveCacheKey)
AA.addObjectFunction("willSurvive", willSurviveCached)

local function willSurviveEventsRaw(unit, options)
    --[[
    Parameters:
        unit: Target unit to check survivability

        options: Optional settings:
            timeWindow = number          -- Time window for events (default: 1.5)
            defensives = table           -- List of defensive spell IDs to simulate
            skipActiveBuffs = boolean    -- Skip current defensive buffs (default: false)
            includePredicted = boolean   -- Include DBM/BigWigs predicted events for proactive planning (default: false)
                                         -- Use for low CD abilities you can waste or to ramp up before damage hits

    Returns:
        nil if no events targeting unit, or:
        {
            survives = boolean           -- Whether unit survives all events
            hpRemaining = number         -- Health % remaining after all damage
            aggregatedDamage = table     -- Damage aggregated by type
            eventCount = number          -- Number of damage events
            eventSummary = string        -- Summary of event names
            eventNames = table           -- List of event names
            eventIDs = table             -- List of event spell IDs
            closestDamageTime = number   -- Time to closest damage event
            closestPrepareTime = number  -- Time to start preparing defenses
        }
    ]]
    options = options or {}
    local timeWindow = options.timeWindow or 1.5
    local defensives = options.defensives
    local skipActiveBuffs = options.skipActiveBuffs or false
    local includePredicted = options.includePredicted or false

    local myEvents = {}
    local now = AA.time

    local tankBusters = AA.TankBusterAll()
    for _, event in ipairs(tankBusters) do
        if event.damageInfo and event.target and event.target.guid == unit.guid then
            local adjustedInfo = calculateAdjustedDamageInfo(event.damageInfo, now, timeWindow)

            if adjustedInfo then
                local modifiedEvent = {}
                for k, v in pairs(event) do
                    modifiedEvent[k] = v
                end
                modifiedEvent.damageInfo = adjustedInfo

                local allowEvent = true
                if event.dbm then
                    allowEvent = includePredicted or modifiedEvent.instant
                end

                if allowEvent then
                    table.insert(myEvents, modifiedEvent)
                end
            end
        end
    end

    local partyDamage = AA.PartyDamageAll()
    for _, event in ipairs(partyDamage) do
        if event.damageInfo then
            local adjustedInfo = calculateAdjustedDamageInfo(event.damageInfo, now, timeWindow)

            if adjustedInfo then
                local modifiedEvent = {}
                for k, v in pairs(event) do
                    modifiedEvent[k] = v
                end
                modifiedEvent.damageInfo = adjustedInfo

                local allowEvent = true
                if event.dbm then
                    allowEvent = includePredicted or modifiedEvent.instant
                end

                if allowEvent then
                    table.insert(myEvents, modifiedEvent)
                end
            end
        end
    end

    local pveDebuffs = AA.PveDebuffsAll()
    for _, debuff in ipairs(pveDebuffs) do
        if debuff.target and debuff.target.guid == unit.guid and debuff.damageInfo then
            local adjustedInfo = calculateAdjustedDamageInfo(debuff.damageInfo, now, timeWindow)

            if adjustedInfo then
                -- Override isAoE since each unit has their own debuff instance
                adjustedInfo.isAoE = false

                local modifiedEvent = {}
                for k, v in pairs(debuff) do
                    modifiedEvent[k] = v
                end
                modifiedEvent.damageInfo = adjustedInfo
                table.insert(myEvents, modifiedEvent)
            end
        end
    end

    if #myEvents == 0 then
        return nil
    end

    local aggregated = aggregateEventsByType(myEvents)

    if not aggregated then
        return nil
    end

    local eventNames = {}
    local eventIDs = {}
    local closestDamageTime = math.huge
    local closestPrepareTime = math.huge

    for _, event in ipairs(myEvents) do
        local name = event.spellName or "Unknown"
        local id = event.spellID

        local eventDamageTime = event.damageTime or (event.damageInfo and event.damageInfo.damageTime) or AA.time
        if eventDamageTime < closestDamageTime then
            closestDamageTime = eventDamageTime
        end

        local eventPrepareTime = event.prepareTime or (event.damageInfo and event.damageInfo.prepareTime) or eventDamageTime
        if eventPrepareTime and eventPrepareTime < math.huge and eventPrepareTime < closestPrepareTime then
            closestPrepareTime = eventPrepareTime
        end

        local found = false
        for i, existing in ipairs(eventNames) do
            if existing == name then
                found = true
                break
            end
        end
        if not found then
            table.insert(eventNames, name)
            table.insert(eventIDs, id)
        end
    end
    local eventSummary = table.concat(eventNames, " + ")

    local currentHealth = unit.health
    local maxHealth = unit.maxHealth
    local survives = true
    local lowestHealthPercent = 100

    for _, damageInfo in pairs(aggregated) do
        local result = unit.willSurvive(damageInfo, {
            defensives = defensives,
            skipActiveBuffs = skipActiveBuffs
        })

        if result.hpRemaining < lowestHealthPercent then
            lowestHealthPercent = result.hpRemaining
        end

        if not result.survives then
            survives = false
        end

        -- Allow negative health to propagate for accurate total overkill
        currentHealth = maxHealth * (result.hpRemaining / 100)
    end

    return {
        survives = survives,
        hpRemaining = lowestHealthPercent,
        aggregatedDamage = aggregated,
        eventCount = #myEvents,
        eventSummary = eventSummary,
        eventNames = eventNames,
        eventIDs = eventIDs,
        closestDamageTime = closestDamageTime, -- Keep as-is, math.huge means no damage events
        closestPrepareTime = closestPrepareTime  -- Keep as-is, math.huge means activate immediately
    }
end

local function willSurviveEventsCacheKey(unit, options)
    local parts = {}
    local floor = math.floor

    parts[#parts + 1] = tostring(unit.guid)

    if options then
        if options.timeWindow then
            parts[#parts + 1] = "tw" .. floor(options.timeWindow + 0.5)
        end
        if options.defensives then
            local defIds = {}
            for _, def in ipairs(options.defensives) do
                table.insert(defIds, def or 0)
            end
            table.sort(defIds)
            parts[#parts + 1] = "def" .. table.concat(defIds, ",")
        end
        if options.skipActiveBuffs then
            parts[#parts + 1] = "sab"
        end
        if options.includePredicted then
            parts[#parts + 1] = "ip"
        end
    end

    return table.concat(parts, "_")
end

local willSurviveEventsCached = AA.cch:new(1, willSurviveEventsRaw, willSurviveEventsCacheKey)

AA.addObjectFunction("willSurviveEvents", function(unit, options)
    return willSurviveEventsCached(unit, options)
end)

local function findMostVulnerableFromEventsRaw(options)
    --[[
    Parameters:
        options: Optional settings:
            spell = spellObject          -- Defensive spell being considered
            skipPlayer = boolean         -- Skip player in check (default: false)
            timeWindow = number          -- Time window for events (default: 1.5)
            includePredicted = boolean   -- Include DBM/BigWigs predicted events for proactive planning (default: false)

    Returns:
        nil if no vulnerable targets, or:
        {
            target = unit                -- Most vulnerable target
            hpRemaining = number         -- Health % remaining without defensive
            hpRemainingWithDefensive = number -- Health % with defensive (if spell provided)
            aggregatedDamage = table     -- Aggregated damage by type
            eventCount = number          -- Number of damage events
            eventSummary = string        -- Summary of event names
            eventNames = table           -- List of event names
            eventIDs = table             -- List of event spell IDs
            closestDamageTime = number   -- Time to closest damage event
            closestPrepareTime = number  -- Time to start preparing defenses
        }
    ]]
    options = options or {}
    local spell = options.spell
    local skipPlayer = options.skipPlayer or false
    local timeWindow = options.timeWindow or 1.5
    local includePredicted = options.includePredicted or false

    local mostVulnerable
    local lowestHealthPercent = 100

    AA.fgroup.loop(function(friend)
        if skipPlayer and friend.isUnit(AA.player) then
            return
        end

        local defensives = friend.defensives()
        if defensives.best > 0 and defensives.details then
            for spellId, info in pairs(defensives.details) do
                if info.best and not info.damageReduction then
                    if not info.damageType then
                        return
                    end
                end
            end
        end

        local survivalResult = friend.willSurviveEvents({
            timeWindow = timeWindow,
            skipActiveBuffs = false,
            includePredicted = includePredicted
        })

        if not survivalResult then
            return
        end

        local hpRemainingWithDefensive = survivalResult.hpRemaining
        if spell then
            local withDefensive = friend.willSurviveEvents({
                timeWindow = timeWindow,
                defensives = { spell.id },
                skipActiveBuffs = false,
                includePredicted = includePredicted
            })
            -- Should not be nil now that PveDebuffsAll is cached, but handle defensively
            if withDefensive then
                hpRemainingWithDefensive = withDefensive.hpRemaining
            end
        end

        local priority = survivalResult.survives and survivalResult.hpRemaining or -1

        if priority < lowestHealthPercent then
            lowestHealthPercent = priority

            mostVulnerable = {
                target = friend,
                hpRemaining = survivalResult.hpRemaining,
                hpRemainingWithDefensive = hpRemainingWithDefensive,
                aggregatedDamage = survivalResult.aggregatedDamage,
                eventCount = survivalResult.eventCount,
                eventSummary = survivalResult.eventSummary,
                eventNames = survivalResult.eventNames,
                eventIDs = survivalResult.eventIDs,
                closestDamageTime = survivalResult.closestDamageTime,
                closestPrepareTime = survivalResult.closestPrepareTime
            }
        end
    end)

    return mostVulnerable
end

local function findMostVulnerableFromEventsCacheKey(options)
    local parts = {}
    local floor = math.floor

    if options then
        if options.spell then
            parts[#parts + 1] = "s" .. (options.spell.id or 0)
        end
        if options.skipPlayer then
            parts[#parts + 1] = "sp"
        end
        if options.timeWindow then
            parts[#parts + 1] = "tw" .. floor(options.timeWindow + 0.5)
        end
        if options.includePredicted then
            parts[#parts + 1] = "ip"
        end
    end

    return table.concat(parts, "_")
end

AA.FindMostVulnerableFromEvents = AA.cch:new(1, findMostVulnerableFromEventsRaw, findMostVulnerableFromEventsCacheKey)

local function findPartyHealthFromEventsRaw(options)
    --[[
    Parameters:
        options: Optional settings:
            spell = spellObject          -- Defensive spell being considered
            skipPlayer = boolean         -- Skip player in calculations (default: false)
            timeWindow = number          -- Time window for events (default: 1.5)
            filter = function(friend)    -- Filter function to select which friends to include
            includePredicted = boolean   -- Include DBM/BigWigs predicted events for proactive planning (default: false)

    Returns:
        nil if no events, or:
        {
            average = number             -- Average HP% of party
            min = number                -- Lowest HP% in party
            max = number                -- Highest HP% in party
            count = number               -- Number of party members
            averageWithDefensive = number -- Average HP% with defensive
            minWithDefensive = number    -- Min HP% with defensive
            maxWithDefensive = number    -- Max HP% with defensive
            totalDamageEvents = number   -- Total damage events across party
            membersAffected = number     -- Number of members with events
            memberResults = table        -- Individual member results
            closestDamageTime = number   -- Time to closest damage event
            closestPrepareTime = number  -- Time to start preparing defenses
        }
    ]]
    options = options or {}
    local spell = options.spell
    local skipPlayer = options.skipPlayer or false
    local timeWindow = options.timeWindow or 1.5
    local filter = options.filter
    local includePredicted = options.includePredicted or false

    local memberResults = {}
    local totalHP = 0
    local totalHPWithDefensive = 0
    local minHP = 100
    local maxHP = 0
    local minHPWithDefensive = 100
    local maxHPWithDefensive = 0
    local count = 0
    local membersAffected = 0
    local totalDamageEvents = 0
    local closestDamageTime = math.huge
    local closestPrepareTime = math.huge

    AA.fgroup.loop(function(friend)
        if skipPlayer and friend.isUnit(AA.player) then
            return
        end

        if filter and not filter(friend) then
            return
        end

        count = count + 1

        local survivalResult = friend.willSurviveEvents({
            timeWindow = timeWindow,
            skipActiveBuffs = false,
            includePredicted = includePredicted
        })

        local hpRemaining = survivalResult and survivalResult.hpRemaining or friend.hpa
        local hpRemainingWithDefensive = hpRemaining

        if spell and survivalResult then
            local withDefensive = friend.willSurviveEvents({
                timeWindow = timeWindow,
                defensives = { spell.id },
                skipActiveBuffs = false,
                includePredicted = includePredicted
            })
            if withDefensive then
                hpRemainingWithDefensive = withDefensive.hpRemaining
            end
        end

        totalHP = totalHP + hpRemaining
        totalHPWithDefensive = totalHPWithDefensive + hpRemainingWithDefensive

        minHP = math.min(minHP, hpRemaining)
        maxHP = math.max(maxHP, hpRemaining)

        minHPWithDefensive = math.min(minHPWithDefensive, hpRemainingWithDefensive)
        maxHPWithDefensive = math.max(maxHPWithDefensive, hpRemainingWithDefensive)

        if survivalResult and survivalResult.eventCount > 0 then
            membersAffected = membersAffected + 1
            totalDamageEvents = totalDamageEvents + survivalResult.eventCount

            if survivalResult.closestDamageTime < closestDamageTime then
                closestDamageTime = survivalResult.closestDamageTime
            end
            if survivalResult.closestPrepareTime < closestPrepareTime then
                closestPrepareTime = survivalResult.closestPrepareTime
            end
        end

        table.insert(memberResults, {
            unit = friend,
            hpRemaining = hpRemaining,
            hpRemainingWithDefensive = hpRemainingWithDefensive,
            survivalResult = survivalResult
        })
    end)

    if count == 0 then
        return nil
    end

    local average = totalHP / count
    local averageWithDefensive = totalHPWithDefensive / count

    return {
        average = average,
        min = minHP,
        max = maxHP,
        count = count,
        averageWithDefensive = averageWithDefensive,
        minWithDefensive = minHPWithDefensive,
        maxWithDefensive = maxHPWithDefensive,
        totalDamageEvents = totalDamageEvents,
        membersAffected = membersAffected,
        memberResults = memberResults,
        closestDamageTime = closestDamageTime,
        closestPrepareTime = closestPrepareTime
    }
end

local function findPartyHealthFromEventsCacheKey(options)
    local parts = {}
    local floor = math.floor

    if options then
        if options.spell then
            parts[#parts + 1] = "s" .. (options.spell.id or 0)
        end
        if options.skipPlayer then
            parts[#parts + 1] = "sp"
        end
        if options.timeWindow then
            parts[#parts + 1] = "tw" .. floor(options.timeWindow + 0.5)
        end
        if options.filter then
            parts[#parts + 1] = "f" .. tostring(options.filter)
        end
        if options.includePredicted then
            parts[#parts + 1] = "ip"
        end
    end

    return table.concat(parts, "_")
end

AA.FindPartyHealthFromEvents = AA.cch:new(1, findPartyHealthFromEventsRaw, findPartyHealthFromEventsCacheKey)

local function findMostVulnerableRaw(damageInfo, options)
    --[[
    Parameters:
        damageInfo: Damage info object with fields:
            damage = number              -- Initial damage amount
            damageTick = number          -- Damage per tick
            damageTicks = number         -- Number of ticks
            damageType = string          -- "physical", "magic", "physical_magic", "magic_physical"
            isBleed = boolean            -- True if physical DoT ignores armor
            isAoE = boolean              -- True if AoE damage
        
        options: Optional settings:
            spell = spellObject          -- Defensive spell being considered
            skipPlayer = boolean         -- Skip player in check (default: false)
    
    Returns:
        nil if no valid target found, or:
        {
            target = unit                -- Most vulnerable target
            survivalResult = result      -- Survival result without defensive
            survivalWithDefensive = result -- Survival result with defensive (if spell provided)
        }
    ]]

    options = options or {}
    local skipPlayer = options.skipPlayer or false
    local spell = options.spell
    local defensiveSpellId = spell and spell.id

    local resultsCache = {}

    local mostVulnerableTarget, bestScore = AA.fgroup
                                                 .filter(function(friend)
        if skipPlayer and friend.isUnit(AA.player) then
            return
        end

        local defensives = friend.defensives()
        if defensives.best > 0 and defensives.details then
            for spellId, info in pairs(defensives.details) do
                if info.best and not info.damageReduction then
                    if not info.damageType then
                        return false
                    elseif info.damageType == damageInfo.damageType then
                        return false
                    end
                end
            end
        end

        return true
    end)
                                                 .score(function(friend)
        local baseResult = friend.willSurvive(damageInfo)
        local withDefensive
        if defensiveSpellId then
            withDefensive = friend.willSurvive(damageInfo, {
                defensives = { defensiveSpellId }
            })
        end

        resultsCache[friend.guid] = {
            baseResult = baseResult,
            withDefensive = withDefensive
        }

        local score = 0

        if not baseResult.survives then
            score = score + 1000

            if withDefensive and withDefensive.survives then
                score = score + 500
            end

            score = score + (baseResult.overkill / friend.maxHealth * 100)
        else
            score = score + (100 - baseResult.hpRemaining) * 5

            if baseResult.hpRemaining < 25 then
                score = score + 200
            elseif baseResult.hpRemaining < 40 then
                score = score + 100
            elseif baseResult.hpRemaining < 60 then
                score = score + 50
            end
        end

        if friend.healer then
            score = score + 40
        end

        return score
    end)

    if not mostVulnerableTarget then
        return nil
    end

    local cached = resultsCache[mostVulnerableTarget.guid]
    if not cached then
        return nil
    end

    return {
        target = mostVulnerableTarget,
        survivalResult = cached.baseResult,
        survivalWithDefensive = cached.withDefensive
    }
end

local function findMostVulnerableCacheKey(damageInfo, options)
    local parts = {}
    local floor = math.floor

    if damageInfo then
        parts[#parts + 1] = "d" .. (damageInfo.damage or 0)
        parts[#parts + 1] = "dt" .. (damageInfo.damageTick or 0)
        parts[#parts + 1] = "dts" .. (damageInfo.damageTicks or 0)
        parts[#parts + 1] = damageInfo.damageType or "magic"
        if damageInfo.isAoE then
            parts[#parts + 1] = "aoe"
        end
        if damageInfo.isTrash then
            parts[#parts + 1] = "tr"
        end
    end

    if options then
        if options.skipPlayer then
            parts[#parts + 1] = "sp"
        end
        if options.range then
            parts[#parts + 1] = "r" .. floor(options.range + 0.5)
        end
        if options.defensives then
            local defIds = {}
            for _, def in ipairs(options.defensives) do
                table.insert(defIds, def or 0)
            end
            table.sort(defIds)
            parts[#parts + 1] = "def" .. table.concat(defIds, ",")
        end
        if options.skipActiveBuffs then
            parts[#parts + 1] = "sab"
        end
    end

    return table.concat(parts, "_")
end

AA.FindMostVulnerable = AA.cch:new(1, findMostVulnerableRaw, findMostVulnerableCacheKey)

AA.CalculateAdjustedDamageInfo = calculateAdjustedDamageInfo
