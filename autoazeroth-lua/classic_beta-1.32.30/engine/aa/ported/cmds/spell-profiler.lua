-- PORTED TO AA -- aa/ported/cmds/spell-profiler.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/spell-profiler.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...;

AA.SpellProfiler = false

local spellProfilerDurations = {}
local spellProfilerStartTime
local spellProfilerTotalTime = 0

AA.AddSlashCallback(function(arg)
    if not AA.__dev then
        return
    end

    if arg:lower() == "spellprofiler" then
        AA.SpellProfiler = not AA.SpellProfiler

        if AA.SpellProfiler then
            spellProfilerStartTime = GetTime()
            spellProfilerDurations = {}
            spellProfilerTotalTime = 0
            AA.print("|cFF5cffd9Spell Profiler:|r enabled")
        else
            AA.print("|cFF5cffd9Spell Profiler:|r disabled")
        end

        return true
    end
end)

function AA.ProfileSpell(key, elapsed)
    if not AA.SpellProfiler then
        return
    end

    local keyName = key or "unknown"

    if not spellProfilerDurations[keyName] then
        spellProfilerDurations[keyName] = {
            count = 0,
            total = 0
        }
    end

    local data = spellProfilerDurations[keyName]
    data.count = data.count + 1
    data.total = data.total + elapsed

    spellProfilerTotalTime = spellProfilerTotalTime + elapsed
end

AA.onTick(function()
    if AA.SpellProfiler and next(spellProfilerDurations) then
        print(AA.colors.orange .. "Spell Profiler by Key:")

        local statsList = {}
        for keyName, data in pairs(spellProfilerDurations) do
            table.insert(statsList, {
                key = keyName,
                count = data.count,
                calls = data.count,  -- alias for compatibility
                total = data.total,
                avg = data.total / data.count,
                max = data.max or (data.total / data.count)  -- approximate if no max tracked
            })
        end

        -- Sort based on user preference
        local sortMode = AA.saved.profiler_sort_mode or "total_time"
        if sortMode == "total_time" then
            table.sort(statsList, function(a, b)
                return a.total < b.total
            end)
        elseif sortMode == "avg_per_call" then
            table.sort(statsList, function(a, b)
                return a.avg < b.avg
            end)
        elseif sortMode == "call_count" then
            table.sort(statsList, function(a, b)
                return a.count < b.count
            end)
        elseif sortMode == "max_call" then
            table.sort(statsList, function(a, b)
                return (a.max or a.avg) < (b.max or b.avg)
            end)
        end

        local runTime = GetTime() - spellProfilerStartTime

        local totalOverhead = spellProfilerTotalTime
        local overheadPercent = (totalOverhead / 1000) / runTime * 100

        for i, stat in ipairs(statsList) do
            local percentOfTotal = (stat.total / totalOverhead) * 100

            print(string.format("%s%s: %s%.3fms/call %s(%.2fms total, %d calls, %.2f%% of overhead)",
                    AA.colors.yellow,
                    stat.key,
                    AA.colors.red,
                    stat.avg,
                    AA.colors.cyan,
                    stat.total,
                    stat.count,
                    percentOfTotal))
        end

        print(AA.colors.cyan .. "-------------------------")


        print(string.format("%sTotal Overhead: %s%.2fms (%.2f%% of runtime)",
                AA.colors.red,
                AA.colors.green,
                totalOverhead,
                overheadPercent))
    end
end)
