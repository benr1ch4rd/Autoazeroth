-- PORTED TO AA -- aa/ported/aura/dispel.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/aura/dispel.lua.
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

local pairs, ipairs = pairs, ipairs
local tostring = tostring
local auraRemains = AA.auraRemains
local auraUptime = AA.auraUptime

local function noAlliesWithin(friend, range)
    local count = AA.fgroup.around(friend, range, function(f)
        if f.dead then
            return
        end
        return true
    end)
    return count == 0
end

-- Dispel conditions registry (spellID -> predicate(friend) -> bool)
-- Mirrors pvp/interrupt.lua's spellConditions pattern.
local dispelConditions = {
    -- PvP -- stealth/utility
    [770] = function(friend)
        -- Faerie Fire
        return not friend.combat
    end,
    [1130] = function(friend)
        -- Hunter's Mark
        return friend.stealth or (friend.isUnit(AA.player) and not friend.combat)
    end,
    [130736] = function(friend)
        -- Soul Reaper window (numeric, not in id table)
        return friend.hp < 60 and friend.buffRemains(130736) < (AA.gcd + 0.5)
    end,

    [AA.id.spell.SHADOW_WORD_PAIN] = function(friend)
        if true then return end -- disable until VW gonna be played
        local caster = friend.debuffSource(AA.id.spell.SHADOW_WORD_PAIN)
        return caster.exists
                and caster.specID == AA.id.spec.DISCIPLINE
                and caster.castID == AA.id.spell.MIND_BLAST
                and caster.castTarget.isUnit(friend)
    end,

    -- PvP -- venoms with druid self-exemption
    [AA.id.spell.SPIDER_VENOM] = function(friend)
        if friend.isUnit(AA.player) and AA.player.class3 == AA.id.class.DRUID then
            return
        end
        return true
    end,

    -- PvE -- targeted mechanics that benefit from spread/spacing checks
    [AA.id.spell.STICKY_WEB] = function(friend)
        return noAlliesWithin(friend, 8)
    end,
    [AA.id.spell.STINGING_SWARM] = function(friend)
        local count = AA.enemies.around(friend, 4, function(unit)
            if unit.dead then
                return
            end
            if unit.name ~= AA.id.npc.TAKAZJ then
                return
            end
            return true
        end)
        return count > 0
    end,
    [AA.id.spell.SHADOWS_OF_DOUBT_TRASH_BUFF] = function(friend)
        return noAlliesWithin(friend, 5)
    end,
    [AA.id.spell.SHADOWS_OF_DOUBT_BOSS_BUFF] = function(friend)
        return noAlliesWithin(friend, 5)
    end,
    [AA.id.spell.SEISMIC_REVERBERATION] = function()
        if not AA.target.enemy or not AA.player.combat then
            return true
        end

        local foundEnemyCastingSeismic = AA.enemies.find(function(enemy)
            return enemy.castID == AA.id.spell.SEISMIC_SMASH
        end)
        return foundEnemyCastingSeismic
    end,
    [AA.id.spell.PUTRID_WATERS] = function(friend)
        return noAlliesWithin(friend, 5)
    end,
    [AA.id.spell.STYGIAN_SEED] = function(friend)
        return noAlliesWithin(friend, 8)
    end,
    [AA.id.spell.FROZEN_BINDS_1] = function(friend)
        return noAlliesWithin(friend, 16)
    end,
    [AA.id.spell.UNSTABLE_CORRUPTION] = function(friend)
        return noAlliesWithin(friend, 12)
    end,
    [AA.id.spell.CREEPING_SHADOW] = function(friend)
        if not friend.combat then
            return true
        end
        if friend.debuffStacks(AA.id.spell.CREEPING_SHADOW) >= 3 then
            return true
        end
        if friend.hpa < 60 then
            return true
        end
        return false
    end,
    [AA.id.spell.BLACK_BLOOD_WOUND] = function(friend)
        if not friend.combat then
            return true
        end
        if friend.debuffStacks(AA.id.spell.BLACK_BLOOD_WOUND) >= 5 then
            return true
        end
        if friend.debuff(AA.id.spell.BLACK_BLOOD_WOUND)
                and friend.debuffRemains(AA.id.spell.BLACK_BLOOD_WOUND) <= 12 then
            return true
        end
        if friend.hpa < 60 then
            return true
        end
        return false
    end,
    [AA.id.spell.KINETIC_EXPLOSIVE_GEL] = function(friend)
        if friend.hpa < 30 then
            return true
        end
        local overallBombs = AA.units.around(friend, 50, function(unit)
            if unit.id ~= 234528 then
                return
            end
            return true
        end)
        if overallBombs == 0 then
            return true
        end
        local nearBombs = AA.units.around(friend, 5, function(unit)
            if unit.id ~= 234528 then
                return
            end
            return true
        end)
        if nearBombs == 0 then
            return
        end
        if nearBombs == 1 and friend.hpa > 70 and friend.moving
                and friend.debuffRemains(AA.id.spell.KINETIC_EXPLOSIVE_GEL) > 6 then
            return
        end
        return true
    end,

    -- PvE -- Taza Gambit
    [1240097] = function(friend)
        if friend.hpa < 30 then
            return true
        end

        local lowestOtherHP = 100
        AA.fgroup.loop(function(unit)
            if not unit.dead and not unit.debuff(1240097) and unit.hpa < lowestOtherHP then
                lowestOtherHP = unit.hpa
            end
        end)

        if lowestOtherHP < 50 then
            return
        end

        return true
    end,

    -- PvE -- Halls of Atonement
    [1235060] = function(friend)
        -- Anima Tainted Armor (stacking 2% damage increase per stack)
        -- Dispel at higher stacks or when friend is low health
        local stacks = friend.debuffStacks(1235060)
        if stacks >= 5 then
            return true
        end
        if friend.hpa < 60 and stacks >= 3 then
            return true
        end
        return false
    end,
    [325876] = function(friend)
        -- Mark of Obliteration (8yd AoE after 12s)
        -- Only dispel when no players are within 8 yards
        return noAlliesWithin(friend, 8)
    end,
}

-- AA addition, the one change to this body: aa/systems/dispel_rules.lua adds a
-- list row's conditions to this registry.
AA.dispelConditions = dispelConditions

local ccCastSpells = {
    [AA.id.spell.POLYMORPH_1] = "poly",
    [AA.id.spell.POLYMORPH_2] = "poly",
    [AA.id.spell.POLYMORPH_3] = "poly",
    [AA.id.spell.POLYMORPH_4] = "poly",
    [AA.id.spell.POLYMORPH_5] = "poly",
    [AA.id.spell.POLYMORPH_6] = "poly",
    [AA.id.spell.POLYMORPH_7] = "poly",
    [AA.id.spell.POLYMORPH_8] = "poly",
    [AA.id.spell.POLYMORPH_9] = "poly",
    [AA.id.spell.POLYMORPH_10] = "poly",
    [AA.id.spell.POLYMORPH_11] = "poly",
    [AA.id.spell.POLYMORPH_12] = "poly",
    [AA.id.spell.POLYMORPH_13] = "poly",
    [AA.id.spell.POLYMORPH_14] = "poly",
    [AA.id.spell.POLYMORPH_15] = "poly",
    [AA.id.spell.POLYMORPH_16] = "poly",
    [AA.id.spell.POLYMORPH_17] = "poly",
    [AA.id.spell.HEX_1] = "poly",
    [AA.id.spell.HEX_2] = "poly",
    [AA.id.spell.HEX_3] = "poly",
    [AA.id.spell.HEX_4] = "poly",
    [AA.id.spell.HEX_5] = "poly",
    [AA.id.spell.HEX_6] = "poly",
    [AA.id.spell.HEX_7] = "poly",
    [AA.id.spell.HEX_8] = "poly",
    [AA.id.spell.HEX_9] = "poly",
    [AA.id.spell.REPENTANCE] = "poly",

    [AA.id.spell.SCARE_BEAST] = "fear",
    [AA.id.spell.SLEEP_WALK] = "fear",
    [AA.id.spell.FEAR] = "fear",
    [AA.id.spell.SEDUCTION] = "fear",

    [AA.id.spell.HIBERNATE] = "disorient",
}

local uaIDs = {
    [AA.id.spell.UNSTABLE_AFFLICTION] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_2] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_3] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_4] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_5] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_6] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_7] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_8] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_9] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_10] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_11] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_12] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_13] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_14] = true,
    [AA.id.spell.UNSTABLE_AFFLICTION_15] = true
}

local function processDispel(auraData, dispelCache, unit, isDebuff)
    if not isDebuff then
        return
    end

    local spellId = auraData[10]
    local schools = { "magic", "poison", "curse", "disease" }

    local list = AA.pvp and (AA.GetList("pvp_dispels") or {}) or (AA.GetList("pve_dispels") or {})

    for _, school in ipairs(schools) do
        local idx = list.bySchool and list.bySchool[school]
        local entry = idx and idx[spellId]
        if entry then
            if not dispelCache[school] then
                dispelCache[school] = {}
            end
            dispelCache[school][spellId] = {
                auraData = auraData,
                rank = entry.rank or 2,
                type = entry.type or "other"
            }
        end
    end

    if AA.pvp then
        if spellId == AA.id.spell.VAMPIRIC_TOUCH then
            dispelCache.punished = dispelCache.punished or {}
            dispelCache.punished.vt = auraData
        elseif uaIDs[spellId] then
            dispelCache.punished = dispelCache.punished or {}
            dispelCache.punished.ua = auraData
        end
    end
end

AA.processDispel = processDispel

local function dispellableCCBeingCastedOn(unit)
    local list = AA.enemies
    if unit.enemy then
        list = AA.group
    end

    return list.find(function(loopedUnit)
        if not loopedUnit.player then
            return
        end

        if not loopedUnit.castID and not loopedUnit.channelID then
            return
        end

        local castTarget = loopedUnit.castTarget
        if not loopedUnit.castTarget then
            return
        end

        if castTarget.exists and not loopedUnit.castTarget.isUnit(unit) then
            return
        end

        local spellDR = ccCastSpells[loopedUnit.castID]
        if not spellDR then
            return
        end

        if loopedUnit.castRemains >= loopedUnit.castTimeComplete then
            return
        end

        if unit.drImmune({ dr = spellDR, timeAhead = loopedUnit.castRemains }) then
            return
        end

        return true
    end) and true or false
end

local dispel = AA.cch:new(5, function(school)
    local target
    local spellID
    local spellName
    local dispelType
    local rank = 101
    local punished = false
    local remains = 0

    -- Calculate constants once, outside loops
    local baseDelay = AA.Setting("misc_dispel_uptime_delay", 0.6)
    local delay = AA.delay(baseDelay - 0.1, baseDelay + 0.1).now

    AA.fgroup.loop(function(friend)
        if friend.dead or friend.dist > AA.player.range() then
            return
        end

        if not AA.arena and not friend.los then
            return
        end

        local cache = AA.getAuraCache(friend)
        if not cache or not cache.dispel or not cache.dispel[school] then
            return
        end

        if friend.immuneHealing then
            return
        end

        if (school == "magic" and dispellableCCBeingCastedOn(friend)) then
            AA.debug.dispel("[DISPEL " .. tostring(school:upper()) .. "] Skipping " .. friend.name .. " - dispellable CC incoming", AA.id.spell.PURIFY)
            return
        end

        local foundPunished = false

        if AA.pvp and (school == "magic" or AA.player.healer) and cache.dispel.punished then
            -- Skip punished targets outside of arena when in combat
            if not AA.arena and AA.player.combat then
                return
            end

            if AA.player.buffFromRemains({ AA.id.spell.SPIRIT_OF_REDEMPTION, AA.id.spell.ANCIENT_OF_LORE }) > AA.spellCastBuffer * 2 then
                if cache.dispel.punished.ua and AA.player.hpa < 70 then
                    foundPunished = "ua"
                end
            else
                if cache.dispel.punished.ua and cache.dispel.punished.vt then
                    foundPunished = "both"
                elseif cache.dispel.punished.ua then
                    foundPunished = "ua"
                elseif cache.dispel.punished.vt then
                    foundPunished = "vt"
                end
            end
        end

        local debuffsToCheck = cache.dispel[school]

        local function processDebuff(debuffId, debuffInfo)
            local foundRank = foundPunished and 6 or debuffInfo.rank

            if foundRank > rank then
                return
            end

            if foundRank == rank then
                if foundPunished and not punished then
                    return
                end

                local friendDefs = friend.defensives()
                local targetDefs = target.defensives()

                if friendDefs.best > targetDefs.best then
                    return
                end

                if friendDefs.best == targetDefs.best and friend.hpa > 50 and target.hpa > 50 and friendDefs.total > targetDefs.total then
                    return
                end

                if not foundPunished and not punished and friendDefs.best == targetDefs.best and friend.hpa > target.hpa then
                    return
                end

                if foundPunished and punished and friendDefs.best == targetDefs.best and friend.hpa > target.hpa then
                    return
                end
            end

            local shouldFn = dispelConditions[debuffId]
            if shouldFn and not shouldFn(friend) then
                return
            end

            local auraData = debuffInfo.auraData
            local uptime = auraUptime(auraData)

            if uptime < delay then
                return
            end

            local foundSpellName = auraData[1]

            local att = friend.attackers()
            if foundRank == 4 and friend.class3 == AA.id.class.DRUID then
                return
            end

            if debuffId == AA.id.spell.SEARING_GLARE_DEBUFF and not friend.healer then
                foundRank = 1
            end

            if debuffInfo.rank == 2 and att.total > 0 then
                foundRank = 3
            end

            if foundRank == 4 and friend.melee and friend.los then
                foundRank = 3
            end

            if foundRank == 3 and friend.healer then
                foundRank = 2
            end

            local remainsThreshold = 1.5
            if foundRank > 3 then
                remainsThreshold = remainsThreshold + 1
            end

            if AA.player.castID == AA.id.spell.MASS_DISPEL then
                remainsThreshold = AA.player.castRemains + AA.buffer
            end

            local debuffRemains = auraRemains(auraData)
            if debuffRemains < remainsThreshold then
                return
            end

            target = friend
            spellID = debuffId
            spellName = foundSpellName
            rank = foundRank
            dispelType = debuffInfo.type
            punished = foundPunished
            remains = debuffRemains
        end

        for debuffId, debuffInfo in pairs(debuffsToCheck) do
            processDebuff(debuffId, debuffInfo)
        end
    end)

    if not target or not target.exists or not target.name then
        return false
    end

    local info = "Debuff: " .. spellName .. " | Friend: " .. target.name .. " | Rank: " .. rank .. " | Punished: " .. tostring(punished)
    AA.debug.dispel("[DISPEL " .. tostring(school:upper()) .. "] " .. info, AA.id.spell.PURIFY)
    return {
        target = target,
        spellID = spellID,
        spellName = spellName,
        rank = rank,
        priority = rank,
        type = dispelType or "other",
        category = dispelType or "other",
        punished = punished,
        remains = remains
    }
end)

AA.DispelMagic = function()
    return dispel("magic")
end

AA.DispelPoison = function()
    return dispel("poison")
end

AA.DispelCurse = function()
    return dispel("curse")
end

AA.DispelDisease = function()
    return dispel("disease")
end

AA.Dispel = function(options)
    options = options or {}

    local bestDispel
    local bestRank = 999
    local bestHPA = 999

    local function updateBestDispel(dispel_2)
        if not dispel_2 then
            return
        end

        local targetHPA = dispel_2.target.hpa or 100

        if dispel_2.rank < bestRank then
            bestDispel = dispel_2
            bestRank = dispel_2.rank
            bestHPA = targetHPA
        elseif dispel_2.rank == bestRank and targetHPA < bestHPA then
            bestDispel = dispel_2
            bestHPA = targetHPA
        end
    end

    if options.magic then
        updateBestDispel(AA.DispelMagic())
    end

    if options.poison then
        updateBestDispel(AA.DispelPoison())
    end

    if options.disease then
        updateBestDispel(AA.DispelDisease())
    end

    if options.curse then
        updateBestDispel(AA.DispelCurse())
    end

    return bestDispel
end

-- Get all dispellable debuffs (for tracer and other systems that need all debuffs)
local dispelAll = AA.cch:new(5, function(school)
    local allDispels = {}

    -- Calculate constants once, outside loops
    local baseDelay = AA.Setting("misc_dispel_uptime_delay", 0.6)
    local delay = AA.delay(baseDelay - 0.1, baseDelay + 0.1).now

    AA.fgroup.loop(function(friend)
        if friend.dead or friend.dist > AA.player.range() then
            return
        end

        if not AA.arena and not friend.los then
            return
        end

        local cache = AA.getAuraCache(friend)
        if not cache or not cache.dispel or not cache.dispel[school] then
            return
        end

        if friend.immuneHealing then
            return
        end

        if (school == "magic" and dispellableCCBeingCastedOn(friend)) then
            return
        end

        local foundPunished = false
        if AA.pvp and (school == "magic" or AA.player.healer) and cache.dispel.punished then
            if not AA.arena and AA.player.combat then
                return
            end

            if AA.player.buffFromRemains({ AA.id.spell.SPIRIT_OF_REDEMPTION, AA.id.spell.ANCIENT_OF_LORE }) > AA.spellCastBuffer * 2 then
                if cache.dispel.punished.ua and AA.player.hpa < 70 then
                    foundPunished = "ua"
                end
            else
                if cache.dispel.punished.ua and cache.dispel.punished.vt then
                    foundPunished = "both"
                elseif cache.dispel.punished.ua then
                    foundPunished = "ua"
                elseif cache.dispel.punished.vt then
                    foundPunished = "vt"
                end
            end
        end

        local debuffsToCheck = cache.dispel[school]

        for debuffId, debuffInfo in pairs(debuffsToCheck) do
            local foundRank = foundPunished and 6 or debuffInfo.rank

            local shouldFn = dispelConditions[debuffId]
            if not shouldFn or shouldFn(friend) then
                local auraData = debuffInfo.auraData
                local uptime = auraUptime(auraData)

                if uptime >= delay then
                    local att = friend.attackers()

                    if not (foundRank == 4 and friend.class3 == AA.id.class.DRUID) then
                        if debuffId == AA.id.spell.SEARING_GLARE_DEBUFF and not friend.healer then
                            foundRank = 1
                        end

                        if debuffInfo.rank == 2 and att.total > 0 then
                            foundRank = 3
                        end

                        if foundRank == 4 and friend.melee and friend.los then
                            foundRank = 3
                        end

                        if foundRank == 3 and friend.healer then
                            foundRank = 2
                        end

                        local remainsThreshold = 1.5
                        if foundRank > 3 then
                            remainsThreshold = remainsThreshold + 1
                        end

                        if AA.player.castID == AA.id.spell.MASS_DISPEL then
                            remainsThreshold = AA.player.castRemains + AA.buffer
                        end

                        local debuffRemains = auraRemains(auraData)
                        if debuffRemains >= remainsThreshold then
                            table.insert(allDispels, {
                                target = friend,
                                spellID = debuffId,
                                spellName = auraData[1],
                                rank = foundRank,
                                priority = foundRank,
                                type = debuffInfo.type or "other",
                                category = debuffInfo.type or "other",
                                punished = foundPunished,
                                remains = debuffRemains,
                                school = school
                            })
                        end
                    end
                end
            end
        end
    end)

    -- Sort by rank (lower is better), then by target HP
    table.sort(allDispels, function(a, b)
        if a.rank == b.rank then
            return a.target.hpa < b.target.hpa
        end
        return a.rank < b.rank
    end)

    return allDispels
end)

AA.DispelMagicAll = function()
    return dispelAll("magic")
end

AA.DispelPoisonAll = function()
    return dispelAll("poison")
end

AA.DispelDiseaseAll = function()
    return dispelAll("disease")
end

AA.DispelCurseAll = function()
    return dispelAll("curse")
end

AA.DispelAll = function(options)
    options = options or {}
    local allDispels = {}

    if options.magic ~= false then
        local magicDispels = AA.DispelMagicAll()
        for _, dispel_2 in ipairs(magicDispels) do
            table.insert(allDispels, dispel_2)
        end
    end

    if options.poison ~= false then
        local poisonDispels = AA.DispelPoisonAll()
        for _, dispel_2 in ipairs(poisonDispels) do
            table.insert(allDispels, dispel_2)
        end
    end

    if options.disease ~= false then
        local diseaseDispels = AA.DispelDiseaseAll()
        for _, dispel_2 in ipairs(diseaseDispels) do
            table.insert(allDispels, dispel_2)
        end
    end

    if options.curse ~= false then
        local curseDispels = AA.DispelCurseAll()
        for _, dispel_2 in ipairs(curseDispels) do
            table.insert(allDispels, dispel_2)
        end
    end

    -- Sort combined results
    table.sort(allDispels, function(a, b)
        if a.rank == b.rank then
            return a.target.hpa < b.target.hpa
        end
        return a.rank < b.rank
    end)

    return allDispels
end
