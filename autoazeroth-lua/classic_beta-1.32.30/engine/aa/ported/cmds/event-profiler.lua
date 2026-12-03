-- PORTED TO AA -- aa/ported/cmds/event-profiler.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/event-profiler.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

AA.EventProfiler = false

local eventProfilerStartTime
local eventProfilerDurations = {}
local eventProfilerTotalTime = 0

-- Storage for event callback sources
AA.eventCallbackStacks = AA.eventCallbackStacks or {}
AA.eventCallbackNames = AA.eventCallbackNames or {}

-- Toggle function
local function ToggleEventProfiler()
    if not AA.EventProfiler then
        -- Start profiling
        eventProfilerStartTime = GetTime()
        eventProfilerDurations = {}
        eventProfilerTotalTime = 0
        AA.EventProfiler = true
        AA.print("|cFF5cffd9Event Profiler:|r enabled")
    else
        -- Stop profiling
        AA.EventProfiler = false
        AA.print("|cFF5cffd9Event Profiler:|r disabled")
    end
end

AA.AddSlashCallback(function(arg)
    if not AA.__dev then
        return
    end

    if arg:lower():match("^eventprofiler") then
        ToggleEventProfiler()
        return true
    end
end)

-- Profile event execution
function AA.ProfileEvent(eventKey, elapsed)
    if not AA.EventProfiler then
        return
    end
    
    if not eventProfilerDurations[eventKey] then
        eventProfilerDurations[eventKey] = {
            count = 0,
            total = 0,
            max = 0
        }
    end
    
    local data = eventProfilerDurations[eventKey]
    data.count = data.count + 1
    data.total = data.total + elapsed
    
    if elapsed > data.max then
        data.max = elapsed
    end
    
    eventProfilerTotalTime = eventProfilerTotalTime + elapsed
end

-- Print performance report
AA.onTick(function()
    if AA.EventProfiler and next(eventProfilerDurations) then
        print(AA.colors.orange .. "Event Profiler by Callback:")
        
        local statsList = {}
        for eventKey, data in pairs(eventProfilerDurations) do
            -- Try to get the source information
            local stack = AA.eventCallbackStacks[eventKey] or ""
            local eventName = AA.eventCallbackNames[eventKey] or "CombatLog"
            
            -- Extract meaningful source from stack
            local source = "Unknown"
            if stack ~= "" then
                -- Look for the most relevant file reference
                local lines = {}
                for line in stack:gmatch("[^\n]+") do
                    table.insert(lines, line)
                end
                
                for _, line in ipairs(lines) do
                    -- Try to extract from [brackets]
                    local extracted = line:match("%[([^%]]+)%]:%d+")
                    if extracted then
                        source = extracted .. ":" .. line:match("%]:(%d+)")
                        break
                    end
                    
                    -- Otherwise look for path:line patterns
                    extracted = line:match("(src/[^:]+:%d+)") or
                               line:match("(scripts/[^:]+:%d+)") or
                               line:match("[%w_.%-]+%-routines[%w_.%-]*/([^:]+:%d+)") or
                               line:match("([^/]+/[^/]+:%d+)")
                    if extracted then
                        source = extracted
                        break
                    end
                end
            end
            
            -- Create display key with event name and source
            local displayKey = string.format("%s [%s]", eventName, source)
            
            table.insert(statsList, {
                key = displayKey,
                count = data.count,
                calls = data.count,
                total = data.total,
                avg = data.total / data.count,
                max = data.max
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
                return a.max < b.max
            end)
        end
        
        local runTime = GetTime() - eventProfilerStartTime
        local totalOverhead = eventProfilerTotalTime
        local overheadPercent = (totalOverhead / 1000) / runTime * 100
        
        -- Show all items
        for i = 1, #statsList do
            local stat = statsList[i]
            local percentOfTotal = (stat.total / totalOverhead) * 100
            
            print(string.format("%s%s: %s%.3fms/call, max: %.3fms %s(%.2fms total, %d calls, %.2f%% of overhead)",
                AA.colors.yellow,
                stat.key,
                AA.colors.red,
                stat.avg,
                stat.max,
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