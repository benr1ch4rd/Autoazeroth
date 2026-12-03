-- PORTED TO AA -- aa/ported/cmds/track-mana.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/track-mana.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

local GetSpellInfo = AA.dep.GetSpellInfo

AA.TrackMana = false
AA.ManaTrackData = {}
AA.LastSpellCast = nil
AA.LastManaValue = UnitPower("player", Enum.PowerType.Mana)

function AA.ToggleManaTracking()
    AA.TrackMana = not AA.TrackMana

    if AA.TrackMana then
        AA.print("Mana tracking has been enabled")
        AA.ManaTrackData = {}
        AA.LastManaValue = UnitPower("player", Enum.PowerType.Mana)
    else
        AA.PrintManaReport()
    end
end

function AA.PrintManaReport()
    AA.print("")
    AA.print(AA.colors.white .. "===== MANA TRACKING REPORT =====" .. AA.colors.white)

    local sortedSpells = {}
    for spellName, data in pairs(AA.ManaTrackData) do
        table.insert(sortedSpells, { name = spellName, data = data })
    end

    table.sort(sortedSpells, function(a, b)
        return a.data.totalCostPercent > b.data.totalCostPercent
    end)

    for _, spellData in ipairs(sortedSpells) do
        local spell = spellData.data
        local avgCostPercent = spell.totalCostPercent / spell.casts

        local spellText = AA.colors.yellow .. spellData.name .. AA.colors.white
        local castsText = AA.colors.blue .. tostring(spell.casts) .. " casts" .. AA.colors.white
        local avgText = AA.colors.green .. string.format("%.2f%% avg cost", avgCostPercent) .. AA.colors.white
        local totalText = AA.colors.red .. string.format("%.2f%% total cost", spell.totalCostPercent) .. AA.colors.white

        AA.print(spellText .. ": " .. castsText .. ", " .. avgText .. ", " .. totalText)
    end

    AA.print(AA.colors.white .. "======================================" .. AA.colors.white)
    AA.print("")
end

local function trackManaEvent(self, event, ...)
    if not AA.TrackMana then
        return
    end

    local params = {...}
    local unit = params[1]

    if unit ~= "player" then
        return
    end

    local currentMana = UnitPower("player", Enum.PowerType.Mana)
    local maxMana = UnitPowerMax("player", Enum.PowerType.Mana)

    if event == "UNIT_SPELLCAST_SENT" then
        local spellID = params[4]
        local spellName, _, __2, castTime = GetSpellInfo(spellID)

        local timeoutWindow = (castTime / 1000) + 0.5

        if timeoutWindow < 0.5 then
            timeoutWindow = 0.5
        end

        AA.LastSpellCast = {
            name = spellName,
            manaSnapshot = currentMana,
            timestamp = GetTime(),
            timeout = timeoutWindow
        }
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local spellID = params[3]
        local spellName = GetSpellInfo(spellID)


        if AA.LastSpellCast and
                AA.LastSpellCast.name == spellName and
                GetTime() - AA.LastSpellCast.timestamp < AA.LastSpellCast.timeout and
                AA.LastSpellCast.manaSnapshot > currentMana then

            local manaCost = AA.LastSpellCast.manaSnapshot - currentMana
            local costPercent = (manaCost / maxMana) * 100

            if not AA.ManaTrackData[spellName] then
                AA.ManaTrackData[spellName] = {
                    casts = 0,
                    totalCostPercent = 0,
                    totalManaCost = 0
                }
            end

            AA.ManaTrackData[spellName].casts = AA.ManaTrackData[spellName].casts + 1
            AA.ManaTrackData[spellName].totalCostPercent = AA.ManaTrackData[spellName].totalCostPercent + costPercent
            AA.ManaTrackData[spellName].totalManaCost = AA.ManaTrackData[spellName].totalManaCost + manaCost

            --AA.print(string.format("%s cost: %d mana (%.2f%% of max)",
            --        spellName, manaCost, costPercent))

            AA.LastSpellCast = nil
        end
    elseif event == "UNIT_POWER_UPDATE" then
        if AA.LastManaValue ~= currentMana then
            AA.LastManaValue = currentMana
        end
    end
end

AA.onEvent(trackManaEvent, "UNIT_SPELLCAST_SENT")
AA.onEvent(trackManaEvent, "UNIT_SPELLCAST_SUCCEEDED")
AA.onEvent(trackManaEvent, "UNIT_POWER_UPDATE")

AA.AddSlashCallback(function(arg)
    if not AA.__dev then
        return
    end
    
    if arg:lower() ~= "track mana" then
        return
    end

    AA.ToggleManaTracking()
end)

local wasInArena = false
AA.onTick(function()
    if not AA.saved.arena_auto_mana_track then
        return
    end

    local inArena = AA.ArenaTime > 0

    if inArena and not wasInArena then
        if not AA.TrackMana then
            AA.print("Arena started - enabling mana tracking")
            AA.TrackMana = true
            AA.ManaTrackData = {}
            AA.LastManaValue = UnitPower("player", Enum.PowerType.Mana)
        end
    end

    if wasInArena and not inArena then
        if AA.TrackMana then
            AA.print("Arena ended - generating mana report")
            AA.PrintManaReport()
            AA.TrackMana = false
        end
    end

    wasInArena = inArena
end)
