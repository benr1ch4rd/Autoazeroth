-- PORTED TO AA -- aa/ported/cmds/tick-profiler.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/tick-profiler.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

AA.TickProfiler = false

local tickProfilerStartTime
local tickProfilerDurations = {}
local tickProfilerTotalTime = 0

-- Storage for callback stacks
AA.callbackStacks = AA.callbackStacks or {}

-- Toggle function
local function ToggleTickProfiler()
    if not AA.TickProfiler then
        -- Start profiling
        tickProfilerStartTime = GetTime()
        tickProfilerDurations = {}
        tickProfilerTotalTime = 0
        AA.TickProfiler = true
        AA.print("|cFF5cffd9Tick Profiler:|r enabled")
    else
        -- Stop profiling
        AA.TickProfiler = false
        AA.print("|cFF5cffd9Tick Profiler:|r disabled")
    end
end

AA.AddSlashCallback(function(arg)
    if not AA.__dev then
        return
    end

    if arg:lower():match("^tickprofiler") then
        ToggleTickProfiler()
        return true
    end
end)

-- ProfileTick function similar to ProfileSpell
function AA.ProfileTick(callback, elapsed)
    if not AA.TickProfiler then
        return
    end
    
    if not tickProfilerDurations[callback] then
        tickProfilerDurations[callback] = {
            count = 0,
            total = 0
        }
    end
    
    local data = tickProfilerDurations[callback]
    data.count = data.count + 1
    data.total = data.total + elapsed
    
    tickProfilerTotalTime = tickProfilerTotalTime + elapsed
end


-- Print performance report using spell-profiler style
AA.onTick(function()
    if AA.TickProfiler and next(tickProfilerDurations) then
        print(AA.colors.orange .. "Tick Profiler by Callback:")
        
        local statsList = {}
        for callback, data in pairs(tickProfilerDurations) do
            local stack = AA.callbackStacks[callback] or "Unknown source"
            -- Get first line of stack
            local source = stack:match("([^\n]+)") or "Unknown"
            
            -- Try to extract a more meaningful path from the stack
            -- Look for the most relevant file reference with line number
            local meaningful = source
            
            -- Try to find a better line in the stack that shows the actual spell/module
            local lines = {}
            for line in stack:gmatch("[^\n]+") do
                table.insert(lines, line)
            end
            
            -- Look for the first meaningful line (containing our source files)
            for _, line in ipairs(lines) do
                -- First try to extract from [brackets]
                local extracted = line:match("%[([^%]]+)%]:%d+")
                if extracted then
                    meaningful = extracted .. ":" .. line:match("%]:(%d+)")
                    break
                end
                
                -- Otherwise look for path:line patterns
                extracted = line:match("(src/[^:]+:%d+)") or
                           line:match("(scripts/[^:]+:%d+)") or
                           line:match("[%w_.%-]+%-routines[%w_.%-]*/([^:]+:%d+)") or
                           line:match("([^/]+/[^/]+:%d+)")
                if extracted then
                    meaningful = extracted
                    break
                end
            end
            
            table.insert(statsList, {
                key = meaningful,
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
            -- Sort by total time (ascending - least consuming first, most consuming last)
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
        
        local runTime = GetTime() - tickProfilerStartTime
        local totalOverhead = tickProfilerTotalTime
        local overheadPercent = (totalOverhead / 1000) / runTime * 100
        
        -- Show all items (no limit)
        for i = 1, #statsList do
            local stat = statsList[i]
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
end, { interval = 1 })  -- Print every second
