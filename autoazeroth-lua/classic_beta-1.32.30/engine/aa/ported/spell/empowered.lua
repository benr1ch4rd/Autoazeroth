-- PORTED TO AA -- aa/ported/spell/empowered.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/spell/empowered.lua.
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

if not AA.retail then
    return
end

local GetUnitEmpowerStageDuration = GetUnitEmpowerStageDuration
local playerChannelInfo = AA.player.channelInfo
local CastSpellByName = AA.protected.CastSpellByName
local GetSpellInfo = AA.dep.GetSpellInfo

local function getStageInfo()
    local spellName, _, __2, startTimeMS, __3, __4, __5, spellID, isEmpowered, numEmpowerStages = playerChannelInfo()

    if isEmpowered then
        local currentTime = AA.time * 1000
        local elapsed = currentTime - startTimeMS
        local accumulatedDuration = 0
        local currentStage = 0

        for i = 1, numEmpowerStages do
            local stageDuration = GetUnitEmpowerStageDuration(AA.player.pointer, i - 1)
            accumulatedDuration = accumulatedDuration + stageDuration

            if elapsed >= accumulatedDuration - AA.buffer * 1000 + 100 then
                currentStage = i
            else
                break
            end
        end

        return currentStage, spellName, spellID
    end

    return 0, nil, nil
end

local detectedEmpowerStart = false
local function reset()
    AA.StageSpell = nil
    AA.StageNo = nil
    detectedEmpowerStart = false
end

AA.onTick(function()
    if not detectedEmpowerStart then
        return
    end

    if not AA.StageSpell or not AA.StageNo then
        reset()
        return
    end

    if not AA.player.channelEmpowered then
        reset()
        return
    end

    local currentStage, spellName, spellID = getStageInfo()
    if not spellName then
        reset()
        return
    end

    local expectedSpellName = GetSpellInfo(AA.StageSpell)
    if spellName ~= expectedSpellName then
        reset()
        return
    end

    if currentStage >= AA.StageNo then
        CastSpellByName(spellName)
    end
end)

AA.onEvent(function(a, b, source, dest, spellID)
    if source ~= "player" then
        return
    end

    local expectedSpellName = GetSpellInfo(AA.StageSpell)
    local eventSpellName = GetSpellInfo(spellID)
    if eventSpellName ~= expectedSpellName then
        return
    end

    detectedEmpowerStart = true
end, "UNIT_SPELLCAST_EMPOWER_START")

AA.onEvent(function(a, b, source, dest, spellID)
    if source ~= "player" then
        return
    end

    local expectedSpellName = GetSpellInfo(AA.StageSpell)
    local eventSpellName = GetSpellInfo(spellID)
    if eventSpellName ~= expectedSpellName then
        return
    end

    detectedEmpowerStart = false
    reset()
end, "UNIT_SPELLCAST_EMPOWER_STOP")
