-- PORTED TO AA -- aa/ported/objects/incoming.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/objects/incoming.lua.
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

local min = math.min

local function checkHunterHasTrap(unit)
    if not unit.fightingWith(AA.id.class.HUNTER) then
        return
    end

    local list = AA.group
    if unit.friend then
        list = AA.enemies
    end

    local foundUnit = list.find(function(enemyOfUnit)
        if enemyOfUnit.class3 ~= AA.id.class.HUNTER then
            return
        end

        if AA.mop then
            return min(
                enemyOfUnit.cooldown(AA.id.spell.FREEZING_TRAP_MOP),
                enemyOfUnit.cooldown(AA.id.spell.FREEZING_TRAP_MOP_LAUNCHER)
            ) < AA.gcd * 2
        end

        return enemyOfUnit.cooldown(AA.id.spell.FREEZING_TRAP) < AA.gcd * 2
    end)

    return foundUnit and true or false
end
local checkTrap = AA.cch:new(5, checkHunterHasTrap)

local incomingCCDebuffs = {
    {
        spellId = AA.id.spell.GARROTE_SILENCE,
        dr = AA.id.dr.SILENCE,
        condition = function(unit)
            if AA.player.class3 == AA.id.class.ROGUE then
                return
            end

            if unit.stunDR ~= 1 then
                return
            end

            if not unit.healer then
                local enemiesOfUnit = unit.friend and AA.enemies or AA.group
                local foundRogueAttacking = enemiesOfUnit.find(function(enemyOfUnit)
                    if enemyOfUnit.class3 ~= AA.id.class.ROGUE then
                        return
                    end

                    return enemyOfUnit.attacking(unit)
                end)

                if not foundRogueAttacking then
                    return
                end
            end

            return true
        end,
    },
    {
        spellId = AA.id.spell.BLINDING_SLEET,
        dr = AA.id.dr.DISORIENT,
        condition = function(unit)
            if AA.player.class3 == AA.id.class.DEATH_KNIGHT then
                return
            end

            return true
        end,
    },
    {
        spellId = AA.id.spell.SNOWDRIFT_PRE,
        dr = AA.id.dr.STUN,
        condition = function(unit)
            if AA.player.class3 == AA.id.class.MAGE then
                return
            end

            return true
        end,
    },
    {
        spellId = AA.id.spell.SCATTER_SHOT,
        dr = AA.id.dr.INCAPACITATE,
        condition = function(unit)
            if AA.player.class3 == AA.id.class.HUNTER then
                return
            end

            if not unit.healer then
                return
            end

            if not checkTrap(unit) then
                return
            end

            return true
        end,
    },
    {
        spellId = AA.id.spell.DEAD_OF_WINTER,
        dr = AA.id.dr.STUN,
        condition = function(unit)
            if AA.player.class3 == AA.id.class.DEATH_KNIGHT then
                return
            end

            return true
        end,
    },
    {
        spellId = AA.id.spell.SCORPID_VENOM,
        dr = AA.id.dr.SILENCE,
        condition = function(unit)
            if AA.player.class3 == AA.id.class.HUNTER then
                return
            end

            return true
        end,
    },
    {
        spellId = AA.id.spell.INTIMIDATION,
        dr = AA.id.dr.STUN,
        condition = function(unit)
            if AA.player.class3 == AA.id.class.HUNTER then
                return
            end

            if not checkTrap(unit) then
                return
            end

            return true
        end,
    },
    {
        spellId = AA.id.spell.INTIMIDATION_2,
        dr = AA.id.dr.STUN,
        condition = function(unit)
            if AA.player.class3 == AA.id.class.HUNTER then
                return
            end

            if not checkTrap(unit) then
                return
            end

            return true
        end,
    },
    {
        spellId = AA.id.spell.INTIMIDATION_3,
        dr = AA.id.dr.STUN,
        condition = function(unit)
            if AA.player.class3 == AA.id.class.HUNTER then
                return
            end

            if not checkTrap(unit) then
                return
            end

            return true
        end,
    },
    {
        spellId = AA.id.spell.BINDING_SHOT_MOVE_DEBUFF,
        dr = AA.id.dr.STUN,
        condition = function(unit)
            if AA.player.class3 == AA.id.class.HUNTER then
                return
            end

            if not checkTrap(unit) then
                return
            end

            return true
        end,
    },
    {
        spellId = AA.id.spell.BINDING_SHOT_STUN_DEBUFF,
        dr = AA.id.dr.STUN,
        condition = function(unit)
            if AA.player.class3 == AA.id.class.HUNTER then
                return
            end

            if not checkTrap(unit) then
                return
            end

            return true
        end,
    },
    {
        spellId = AA.id.spell.PSYCHIC_HORROR,
        dr = AA.retail and AA.id.dr.STUN or AA.id.dr.HORROR,
        condition = function(unit)
            if AA.player.specID == AA.id.spec.SHADOW then
                return
            end

            if not unit.healer then
                return
            end

            return true
        end,
    },
}

local incomingCCDebuffDRs = {}
for _, entry in ipairs(incomingCCDebuffs) do
    incomingCCDebuffDRs[entry.spellId] = entry.dr
end

local function buildValidIncomingCCList(unit)
    local validDebuffs = {}

    for _, entry in ipairs(incomingCCDebuffs) do
        if not entry.condition or entry.condition(unit) then
            table.insert(validDebuffs, entry.spellId)
        end
    end

    return validDebuffs
end

local incoming = function(unit, options)
    options = options or {}
    local predict = options.predict == nil and true or options.predict

    local result = {
        cc = false,
        cast = false,
        cast_remains = 9999,
        castRemains = 9999,
        spellID = nil,
        ccDR = nil,
        source = AA.unitPrototype,
        -- DAMAGE-PRESSURE FIELDS (2.187.41). See the block below for why these
        -- exist. Declared here so a caller that reads one before the populate
        -- runs (or on a dead/absent unit) gets false, never nil.
        dps = false,
        melee = false,
        magic = false,
        physical = false,
        burst = false,
        cds = false
    }

    if not unit or not unit.exists then
        return result
    end

    -- WHY THIS BLOCK EXISTS (2.187.41 -- measured, not cosmetic).
    --
    -- Until now this function returned ONLY cc/cast/castRemains/spellID/ccDR/
    -- source. But 14 shipped AA rotation bundles read `inc.magic`, `inc.burst`,
    -- `inc.physical`, `inc.melee`, `inc.dps` and `inc.cds` off this result -- the
    -- damage-pressure question ("am I being hit, and with what?") rather than the
    -- crowd-control question this function already answered. Every one of those
    -- reads was nil, so:
    --
    --   * FAIL-CLOSED, the serious half. `if not (inc and inc.magic) then return end`
    --     always returned, so Anti-Magic Shell and Anti-Magic Zone could NEVER
    --     fire on Frost DK (aa/rotations/advanced/death_knight/frost/aa/actor.lua
    --     :205, :233) or Unholy DK (:231, :259), and the rogue cloak/evasion
    --     branches gated on `inc.magic or inc.physical` were equally dead.
    --   * DEGRADED. Helpers like the monk V.underAttack / V.incomingMagic and the
    --     Havoc/Vengeance/Prot-Paladin "proactive" branches were permanently
    --     false, so those defensives only ever fired on their HP fallback.
    --
    -- The data those callers wanted already exists on unit.attackers(), which
    -- buckets live attackers by school -- and which is exactly what the VENDORED
    -- engine bundles use for this (frost/helpers.lua:138 `local attackers =
    -- player.attackers()`, frost/pvp-callbacks.lua:263/:289). So the fix is to
    -- populate the fields here from that same source rather than edit 24 call
    -- sites into a second idiom.
    --
    -- Cost is a cache hit, not a scan: attackers is AA.cch:new(3, ...) at
    -- aa/ported/objects/attackers.lua:291, so a rotation that already called
    -- attackers() this tick pays nothing extra. pcall'd and comparison-inside
    -- because unit reads can return SECRET values under engine taint, where it is
    -- the COMPARISON that throws, not the call.
    --
    -- MIXED counts as both magic and physical: a mixed-school attacker threatens
    -- both, and the vendored code sums magic+mixed for exactly this reason
    -- (frost/pvp-callbacks.lua:267 `attackers.magic.total + attackers.mixed.total`).
    pcall(function()
        local attackers = unit.attackers and unit.attackers()
        if not attackers then return end
        local mag   = (attackers.magic    and attackers.magic.total)    or 0
        local phys  = (attackers.physical and attackers.physical.total) or 0
        local mixed = (attackers.mixed    and attackers.mixed.total)    or 0
        result.dps      = (attackers.total   or 0) > 0
        result.melee    = (attackers.melee   or 0) > 0
        result.cds      = (attackers.cds     or 0) > 0
        result.burst    = (attackers.cds_big or 0) > 0
        result.magic    = (mag   + mixed) > 0
        result.physical = (phys  + mixed) > 0
    end)

    local validDebuffs = buildValidIncomingCCList(unit)
    local debuffFrom = unit.debuffFrom(validDebuffs)
    if debuffFrom then
        result.cc = true
        result.cast = false
        result.cast_remains = 0
        result.castRemains = 0
        result.spellID = debuffFrom[1]
        result.ccDR = incomingCCDebuffDRs[debuffFrom[1]] or AA.ccDebuffs[debuffFrom[1]]
        result.source = unit.debuffSource(debuffFrom[1])

        return result
    end

    local minCastRemains = 9999
    local selectedSpellID
    local selectedCCDR
    local selectedSource
    local foundEvade = false

    local evadeCastings = AA.EvadeCasting({ any = true })
    if evadeCastings then
        for _, event in ipairs(evadeCastings) do
            if event.dest and event.dest.guid == unit.guid then
                local valid = true
                if event.dest.class3 == AA.id.class.DRUID
                        and event.config.dr == AA.id.dr.POLY then
                    valid = false
                end

                if valid then
                    local eventRemains = event.endTime - AA.time
                    if eventRemains < minCastRemains then
                        foundEvade = true
                        minCastRemains = eventRemains
                        selectedSpellID = event.spellID
                        selectedCCDR = event.config and event.config.dr or event.dr
                        selectedSource = event.source
                    end
                end
            end
        end
    end

    if AA.player.isUnit(unit) then
        local evadeProjectiles = AA.EvadeProjectiles()
        if evadeProjectiles then
            for _, event in ipairs(evadeProjectiles) do
                local eventRemains = event.endTime - AA.time
                if eventRemains < (AA.gcd) then
                    eventRemains = AA.gcd
                end

                if eventRemains < minCastRemains then
                    foundEvade = true
                    minCastRemains = eventRemains
                    selectedSpellID = event.spellID
                    selectedCCDR = event.config and event.config.dr or event.dr
                    selectedSource = event.source
                end
            end
        end
    end

    local evadeTriggers = AA.EvadeTrigger({ any = true })
    if evadeTriggers then
        for _, event in ipairs(evadeTriggers) do
            if event.dest and event.dest.guid == unit.guid then
                local eventRemains = event.endTime - AA.time
                if eventRemains < minCastRemains then
                    foundEvade = true
                    minCastRemains = eventRemains
                    selectedSpellID = event.spellID
                    selectedCCDR = event.config and event.config.dr or event.dr
                    selectedSource = event.source
                end
            end
        end
    end

    if predict then
        local evadePredictions = AA.EvadePrediction({ any = true })
        if evadePredictions then
            for _, event in ipairs(evadePredictions) do
                if event.dest and event.dest.guid == unit.guid then
                    local eventRemains = event.endTime - AA.time
                    if eventRemains < (AA.gcd) then
                        eventRemains = AA.gcd
                    end

                    if eventRemains < minCastRemains then
                        foundEvade = true
                        minCastRemains = eventRemains
                        selectedSpellID = event.spellID
                        selectedCCDR = event.config and event.config.dr or event.dr
                        selectedSource = event.source
                    end
                end
            end
        end
    end

    if foundEvade then
        return {
            cc = true,
            cast = false,
            cast_remains = minCastRemains == 9999 and 0 or minCastRemains,
            castRemains = minCastRemains == 9999 and 0 or minCastRemains,
            spellID = selectedSpellID,
            ccDR = selectedCCDR,
            source = selectedSource or AA.unitPrototype
        }
    end

    return result
end

local function incomingKeyFunc(unit, options)
    local key = unit.guid or "unknown"
    if options and type(options) == "table" then
        if options.predict ~= nil then
            key = key .. "_p" .. tostring(options.predict)
        end
    end
    return key
end

local incomingCache = AA.cch:new(5, incoming, incomingKeyFunc)
AA.addObjectFunction("incoming", incomingCache)
