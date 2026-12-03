-- PORTED TO AA -- aa/ported/objects/defensives-remaining.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/defensives-remaining.lua.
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

local pairs = pairs
local tinsert = tinsert

local classDefCDS = {
    [AA.id.class.DEATH_KNIGHT] = {
        [AA.id.spell.ANTI_MAGIC_ZONE_SPELL] = { name = "Anti-Magic Zone", best = "magic", talent = AA.id.spell.ANTI_MAGIC_ZONE_SPELL },

        [AA.id.spell.ANTI_MAGIC_SHELL] = { name = "Anti-Magic Shell", best = "magic", whenDangerNotBest = true },
        [AA.id.spell.ICEBOUND_FORTITUDE] = { name = "Icebound Fortitude", best = false },

        [AA.id.spell.VAMPIRIC_BLOOD] = { name = "Vampiric Blood", best = false, spec = AA.id.spec.BLOOD },
        [AA.id.spell.TOMBSTONE] = { name = "Tombstone", best = false, spec = AA.id.spec.BLOOD },
    },

    [AA.id.class.DEMON_HUNTER] = {
        [AA.id.spell.DARKNESS_BUFF] = { name = "Darkness", best = true },
        [AA.id.spell.NETHERWALK] = { name = "Netherwalk", best = true },
        [AA.id.spell.BLUR] = { name = "Blur", best = "physical" },
    },

    [AA.id.class.DRUID] = {
        [AA.id.spell.SURVIVAL_INSTINCTS] = { name = "Survival Instincts", best = true, whenDangerNotBest = true, spec = { AA.id.spec.FERAL, AA.id.spec.GUARDIAN } },
        [AA.id.spell.BARKSKIN] = { name = "Barkskin", best = false },
        [AA.id.spell.RENEWAL] = { name = "Renewal", best = false, talent = AA.id.spell.RENEWAL },

        [AA.id.spell.RAGE_OF_THE_SLEEPER] = { name = "Rage of the Sleeper", best = false, spec = AA.id.spec.GUARDIAN },

        [AA.id.spell.IRONBARK] = { name = "Ironbark", best = false, spec = AA.id.spec.RESTORATION_DRUID },
        [AA.id.spell.ANCIENT_OF_LORE] = { name = "Ancient of Lore", best = false, spec = AA.id.spec.RESTORATION_DRUID, talent = AA.id.spell.ANCIENT_OF_LORE },
    },

    [AA.id.class.EVOKER] = {
        [AA.id.spell.RENEWING_BLAZE] = { name = "Renewing Blaze", best = true },
        [AA.id.spell.REWIND] = { name = "Rewind", best = true, spec = AA.id.spec.PRESERVATION, talent = AA.id.spell.REWIND },
        [AA.id.spell.OBSIDIAN_SCALES] = { name = "Obsidian Scales", best = false },
    },

    [AA.id.class.HUNTER] = {
        [AA.id.spell.ROAR_OF_SACRIFICE] = { name = "Roar of Sacrifice", best = false },
        [AA.id.spell.ASPECT_OF_THE_TURTLE] = { name = "Aspect of the Turtle", best = true },
        [AA.id.spell.SURVIVAL_OF_THE_FITTEST] = { name = "Survival of the Fittest", best = false },
        [AA.id.spell.EXHILARATION] = { name = "Survival of the Fittest", best = false },
    },

    [AA.id.class.MAGE] = {
        [AA.id.spell.ICE_BLOCK] = { name = "Ice Block", best = true },
        [AA.id.spell.ALTER_TIME] = { name = "Alter Time", best = false, condition = function()
            return AA.retail
        end },
        [AA.id.spell.ALTER_TIME_2] = { name = "Alter Time", best = false, condition = function()
            return AA.mop
        end },
        [AA.id.spell.TEMPORAL_SHIELD] = { name = "Temporal Shield", best = true, whenDangerNotBest = true, spec = AA.id.spec.ARCANE, talent = AA.id.spell.TEMPORAL_SHIELD },
    },

    [AA.id.class.MONK] = {
        [AA.id.spell.DAMPEN_HARM] = { name = "Dampen Harm", best = false, talent = AA.id.spell.DAMPEN_HARM },
        [AA.id.spell.FORTIFYING_BREW] = { name = "Fortifying Brew", best = false },

        [AA.id.spell.DIFFUSE_MAGIC] = { name = "Diffuse Magic", best = "magic", whenDangerNotBest = true },

        [AA.id.spell.LIFE_COCOON] = { name = "Life Cocoon", best = true, spec = AA.id.spec.MISTWEAVER },
        [AA.id.spell.PEACEWEAVER] = { name = "Peaceweaver", best = true, spec = AA.id.spec.MISTWEAVER },

        [AA.id.spell.TOUCH_OF_KARMA] = { name = "Touch of Karma", best = true, whenDangerNotBest = true, spec = AA.id.spec.WINDWALKER },

        [AA.id.spell.ZEN_MEDITATION] = { name = "Zen Meditation", best = true, spec = AA.id.spec.BREWMASTER },
        [AA.id.spell.INVOKE_NIUZAO_THE_BLACK_OX] = { name = "Invoke Niuzao, the Black Ox", best = false, spec = AA.id.spec.BREWMASTER },
    },

    [AA.id.class.PALADIN] = {
        [AA.id.spell.BLESSING_OF_SPELLWARDING] = {
            name = "Blessing of Spellwarding",
            best = "magic",
            talent = AA.id.spell.BLESSING_OF_SPELLWARDING,
            condition = function(unit)
                return not unit.debuff(25771)
            end
        },

        [AA.id.spell.BLESSING_OF_PROTECTION] = {
            name = "Blessing of Protection",
            best = "physical",
            condition = function(unit)
                if unit.debuff(25771) then
                    return
                end

                return not unit.hasTalent(AA.id.spell.BLESSING_OF_SPELLWARDING)
            end
        },

        [AA.id.spell.LAY_ON_HANDS] = { name = "Lay on Hands", best = true, condition = function(unit)
            return not unit.debuff(25771)
        end },

        [AA.id.spell.DIVINE_SHIELD] = { name = "Divine Shield", best = true, condition = function(unit)
            return not unit.debuff(25771)
        end },

        [AA.id.spell.DIVINE_PROTECTION] = { name = "Divine Protection", best = false },

        [AA.id.spell.SHIELD_OF_VENGEANCE] = { name = "Shield of Vengeance", best = false, spec = AA.id.spec.RETRIBUTION },

        [AA.id.spell.ARDENT_DEFENDER] = { name = "Ardent Defender", best = true, spec = AA.id.spec.PROTECTION_PALADIN },
        [AA.id.spell.GUARDIAN_OF_ANCIENT_KINGS] = { name = "Guardian of Ancient Kings", best = true, spec = AA.id.spec.PROTECTION_PALADIN },
    },

    [AA.id.class.PRIEST] = {
        [AA.id.spell.VOID_SHIFT] = { name = "Void Shift", best = true },

        [AA.id.spell.GUARDIAN_SPIRIT] = { name = "Guardian Spirit", best = true, whenDangerNotBest = true, spec = AA.id.spec.HOLY_PRIEST },

        [AA.id.spell.PAIN_SUPPRESSION] = { name = "Pain Suppression", best = true, whenDangerNotBest = true, spec = AA.id.spec.DISCIPLINE },
        [AA.id.spell.POWER_WORD_BARRIER] = { name = "Power Word: Barrier", best = false, spec = AA.id.spec.DISCIPLINE },

        [AA.id.spell.DISPERSION] = { name = "Dispersion", best = true, spec = AA.id.spec.SHADOW },
    },

    [AA.id.class.ROGUE] = {
        [AA.id.spell.CLOAK_OF_SHADOWS] = { name = "Cloak of Shadows", best = "magic" },
        [AA.id.spell.EVASION] = { name = "Evasion", best = "physical" },
    },

    [AA.id.class.SHAMAN] = {
        [AA.id.spell.ASTRAL_SHIFT] = { name = "Astral Shift", best = true, whenDangerNotBest = true },

        [AA.id.spell.EARTHEN_WALL_TOTEM] = { name = "Earthen Wall Totem", best = false, spec = AA.id.spec.RESTORATION_SHAMAN, talent = AA.id.spell.EARTHEN_WALL_TOTEM },
        [AA.id.spell.BURROW] = { name = "Burrow", best = true, spec = AA.id.spec.ELEMENTAL, talent = AA.id.spell.BURROW },
    },

    [AA.id.class.WARLOCK] = {
        [AA.id.spell.UNENDING_RESOLVE] = { name = "Unending Resolve", best = true, whenDangerNotBest = true },
        [AA.id.spell.DARK_PACT] = { name = "Dark Pact", best = false },
    },

    [AA.id.class.WARRIOR] = {
        [AA.id.spell.DIE_BY_THE_SWORD] = { name = "Die by the Sword", best = "physical", spec = AA.id.spec.ARMS },
        [AA.id.spell.ENRAGED_REGENERATION] = { name = "Enraged Regeneration", best = false, spec = AA.id.spec.FURY },

        [AA.id.spell.SHIELD_WALL] = { name = "Shield Wall", best = false, spec = AA.id.spec.PROTECTION_WARRIOR },
        [AA.id.spell.SPELL_BLOCK] = { name = "Spell Block", best = false, spec = AA.id.spec.PROTECTION_WARRIOR },
    },
}

local externalDefCDS = {
    -- Monk
    [AA.id.spell.LIFE_COCOON] = { name = "Life Cocoon", best = true, class = AA.id.class.MONK, spec = AA.id.spec.MISTWEAVER },

    -- Priest
    [AA.id.spell.PAIN_SUPPRESSION] = { name = "Pain Suppression", best = true, whenDangerNotBest = true, class = AA.id.class.PRIEST, spec = AA.id.spec.DISCIPLINE },
    [AA.id.spell.POWER_WORD_BARRIER] = { name = "Power Word: Barrier", best = false, class = AA.id.class.PRIEST, spec = AA.id.spec.DISCIPLINE },
    [AA.id.spell.GUARDIAN_SPIRIT] = { name = "Guardian Spirit", best = true, whenDangerNotBest = true, class = AA.id.class.PRIEST, spec = AA.id.spec.HOLY_PRIEST },

    -- Paladin
    [AA.id.spell.BLESSING_OF_SPELLWARDING] = { name = "Blessing of Spellwarding", best = "magic", class = AA.id.class.PALADIN, talent = AA.id.spell.BLESSING_OF_SPELLWARDING },
    [AA.id.spell.BLESSING_OF_PROTECTION] = {
        name = "Blessing of Protection",
        best = "physical",
        class = AA.id.class.PALADIN,
        condition = function(unit)
            return not unit.hasTalent(AA.id.spell.BLESSING_OF_SPELLWARDING)
        end
    },
    [AA.id.spell.BLESSING_OF_SACRIFICE] = { name = "Blessing of Sacrifice", best = false, class = AA.id.class.PALADIN },

    -- Death Knight
    [AA.id.spell.ANTI_MAGIC_ZONE] = { name = "Anti-Magic Zone", best = "magic", class = AA.id.class.DEATH_KNIGHT, talent = AA.id.spell.ANTI_MAGIC_ZONE_SPELL },

    -- Druid
    [AA.id.spell.IRONBARK] = { name = "Ironbark", best = false, class = AA.id.class.DRUID, spec = AA.id.spec.RESTORATION_DRUID },
    [AA.id.spell.CENARION_WARD] = { name = "Cenarion Ward", best = false, class = AA.id.class.DRUID, spec = AA.id.spec.RESTORATION_DRUID, talent = AA.id.spell.CENARION_WARD },

    -- Hunter
    [AA.id.spell.ROAR_OF_SACRIFICE] = { name = "Roar of Sacrifice", best = false, class = AA.id.class.HUNTER },

    -- Shaman
    [AA.id.spell.EARTHEN_WALL_TOTEM] = { name = "Earthen Wall Totem", best = false, class = AA.id.class.SHAMAN, spec = AA.id.spec.RESTORATION_SHAMAN, talent = AA.id.spell.EARTHEN_WALL_TOTEM },

    -- Warrior
    [AA.id.spell.INTERVENE] = { name = "Intervene", best = false, class = AA.id.class.WARRIOR, talent = AA.id.spell.INTERVENE },

    -- Demon Hunter
    [AA.id.spell.DARKNESS] = { name = "Darkness", best = true, class = AA.id.class.DEMON_HUNTER, talent = AA.id.spell.DARKNESS },
}

local function isEffectiveBest(unit, best)
    if best == true then
        return true
    elseif best == false then
        return false
    end

    if AA.pve then
        return true
    end

    local damageType = best
    if not damageType then
        return true
    end

    if unit.enemy and not AA.player.healer then
        return damageType == AA.player.damageType
    end

    local attackers = unit.attackers()

    local hasPhysicalAttackers = attackers.physical.total > 0
    if damageType == "magic" and hasPhysicalAttackers then
        return false
    end

    local hasMagicAttackers = attackers.magic.total > 0
    if damageType == "physical" and hasMagicAttackers then
        return false
    end

    return true
end

local defensivesReady = function(unit, timeWindow)
    local result = {
        total = 0,
        best = 0,
        bestSpellIds = {},
        spellIds = {}
    }

    if not unit or not unit.player or unit.ccHard then
        return result
    end

    timeWindow = timeWindow or AA.gcd

    if classDefCDS[unit.class3] then
        for spellID, buffInfo in pairs(classDefCDS[unit.class3]) do
            local specMatches = false
            if not buffInfo.spec then
                specMatches = true
            elseif type(buffInfo.spec) == "table" then
                for _, spec in ipairs(buffInfo.spec) do
                    if spec == unit.specID then
                        specMatches = true
                        break
                    end
                end
            else
                specMatches = buffInfo.spec == unit.specID
            end
            if specMatches then
                if not buffInfo.talent or unit.hasTalent(buffInfo.talent) then
                    if not buffInfo.condition or buffInfo.condition(unit) then
                        local cdRemaining = unit.cooldown(spellID)
                        if cdRemaining <= timeWindow then
                            result.total = result.total + 1
                            if isEffectiveBest(unit, buffInfo.best) then
                                if unit.hpa < 30 and buffInfo.whenDangerNotBest then
                                    tinsert(result.spellIds, spellID)
                                else
                                    result.best = result.best + 1
                                    tinsert(result.bestSpellIds, spellID)
                                end
                            else
                                tinsert(result.spellIds, spellID)
                            end
                        end
                    end
                end
            end
        end
    end

    return result
end

local externalDefensivesReady = function(unit, timeWindow)
    local result = {
        total = 0,
        best = 0,
        bestSpellIds = {},
        spellIds = {}
    }

    if not unit or not unit.player then
        return result
    end

    if not AA.arena then
        return result
    end

    timeWindow = timeWindow or AA.gcd

    local list = unit.enemy and AA.enemies or AA.group
    list.loop(function(ally)
        if not ally.player then
            return
        end

        if unit.isUnit(ally) then
            return
        end

        if ally.ccHard then
            return
        end

        for spellID, buffInfo in pairs(externalDefCDS) do
            if buffInfo.class == ally.class3 then
                local specMatches = false
                if not buffInfo.spec then
                    specMatches = true
                elseif type(buffInfo.spec) == "table" then
                    for _, spec in ipairs(buffInfo.spec) do
                        if spec == ally.specID then
                            specMatches = true
                            break
                        end
                    end
                else
                    specMatches = buffInfo.spec == ally.specID
                end
                if specMatches then
                    if not buffInfo.talent or ally.hasTalent(buffInfo.talent) then
                        if not buffInfo.condition or buffInfo.condition(ally) then
                            local cdRemaining = ally.cooldown(spellID)
                            if cdRemaining <= timeWindow then
                                result.total = result.total + 1
                                if isEffectiveBest(unit, buffInfo.best) then
                                    if unit.hpa < 30 and buffInfo.whenDangerNotBest then
                                        tinsert(result.spellIds, spellID)
                                    else
                                        result.best = result.best + 1
                                        tinsert(result.bestSpellIds, spellID)
                                    end
                                else
                                    tinsert(result.spellIds, spellID)
                                end
                            end
                        end
                    end
                end
            end
        end
    end)

    return result
end

local defensivesUsed = function(unit, timeWindow)
    local result = {
        total = 0,
        best = 0,
        bestSpellIds = {},
        spellIds = {}
    }

    if not unit or not unit.player then
        return result
    end

    timeWindow = timeWindow or AA.ArenaTime
    if timeWindow == 0 then
        timeWindow = 60
    end

    if classDefCDS[unit.class3] then
        for spellID, buffInfo in pairs(classDefCDS[unit.class3]) do
            local specMatches = false
            if not buffInfo.spec then
                specMatches = true
            elseif type(buffInfo.spec) == "table" then
                for _, spec in ipairs(buffInfo.spec) do
                    if spec == unit.specID then
                        specMatches = true
                        break
                    end
                end
            else
                specMatches = buffInfo.spec == unit.specID
            end
            if specMatches then
                if not buffInfo.condition or buffInfo.condition(unit) then
                    if unit.used(spellID, timeWindow) then
                        result.total = result.total + 1
                        if isEffectiveBest(unit, buffInfo.best) then
                            if unit.hpa < 30 and buffInfo.whenDangerNotBest then
                                tinsert(result.spellIds, spellID)
                            else
                                result.best = result.best + 1
                                tinsert(result.bestSpellIds, spellID)
                            end
                        else
                            tinsert(result.spellIds, spellID)
                        end
                    end
                end
            end
        end
    end

    return result
end

local defensivesReadyCache = AA.cch:new(10, defensivesReady)
AA.addObjectFunction("defensivesReady", defensivesReadyCache)

local externalDefensivesReadyCache = AA.cch:new(function()
    return AA.arena and 1 or 5
end, externalDefensivesReady)
AA.addObjectFunction("externalDefensivesReady", externalDefensivesReadyCache)

local defensivesUsedCache = AA.cch:new(function()
    return AA.arena and 1 or 5
end, defensivesUsed)
AA.addObjectFunction("defensivesUsed", defensivesUsedCache)
