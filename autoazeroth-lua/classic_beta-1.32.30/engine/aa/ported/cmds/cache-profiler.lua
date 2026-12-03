-- PORTED TO AA -- aa/ported/cmds/cache-profiler.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/cache-profiler.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

-- Cache profiling system
local cacheProfiler = {
    enabled = false,
    startTime = 0,
    stats = {},  -- key -> { totalTime, calls, misses, hits, callers = {} }
    cacheNames = {},  -- Store meaningful names for cache functions
    originalCall = nil  -- Store the original __call function
}

-- Hook into cache system
local function hookCache()
    if not AA.cch then
        AA.print("Cache system not found")
        return false
    end
    
    -- If we already have the original stored, don't re-hook
    if cacheProfiler.originalCall then
        return true
    end
    
    local origCall = AA.cch.__call
    if not origCall then
        AA.print("Cache __call not found")
        return false
    end
    
    -- Store the original function
    cacheProfiler.originalCall = origCall
    
    -- Replace Cache __call with profiling version
    AA.cch.__call = function(self, ...)
        if not cacheProfiler.enabled then
            return cacheProfiler.originalCall(self, ...)
        end
        
        local key = self.keyFunc(...)
        local fnPointer = tostring(self.fn)
        
        -- Get or create a meaningful name for this cache
        if not cacheProfiler.cacheNames[fnPointer] then
            -- Try to get the source location where this cache was created
            local stack = debugstack(2, 15, 15)  -- Get more stack to find the real source
            local lines = {}
            for line in stack:gmatch("[^\n]+") do
                table.insert(lines, line)
            end
            
            -- Find a meaningful source location
            local sourceName = nil
            for _, line in ipairs(lines) do
                -- Skip cache system internals
                if not line:match("cache%.lua") and 
                   not line:match("cache%-profiler%.lua") and
                   not line:match("%[C%]") then
                    -- Extract file:line pattern
                    local location = line:match("(src/[^:]+:%d+)") or 
                                   line:match("(scripts/[^:]+:%d+)") or
                                   line:match("([^/]+/[^/]+:%d+)")
                    if location then
                        sourceName = location
                        break
                    end
                end
            end
            
            cacheProfiler.cacheNames[fnPointer] = sourceName or fnPointer
        end
        
        local fnName = cacheProfiler.cacheNames[fnPointer]
        
        -- Initialize stats for this function
        if not cacheProfiler.stats[fnName] then
            cacheProfiler.stats[fnName] = {
                totalTime = 0,
                calls = 0,
                misses = 0,
                hits = 0,
                callers = {},
                keyExamples = {}
            }
        end
        
        local stats = cacheProfiler.stats[fnName]
        stats.calls = stats.calls + 1
        
        -- Track caller
        local stack_2 = debugstack(3, 1, 0)
        local caller = stack_2:match("([^\n]+)") or "unknown"
        -- Extract meaningful location
        local location_2 = caller:match("(src/[^:]+:%d+)") or 
                        caller:match("(scripts/[^:]+:%d+)") or
                        caller:match("([^/]+/[^/]+:%d+)") or
                        caller
        
        stats.callers[location_2] = (stats.callers[location_2] or 0) + 1
        
        -- Store a few key examples
        if #stats.keyExamples < 5 then
            table.insert(stats.keyExamples, key)
        end
        
        -- Check if cached
        local cachedEntry = self:get(key)
        if cachedEntry then
            stats.hits = stats.hits + 1
            return unpack(cachedEntry)
        else
            stats.misses = stats.misses + 1
        end
        
        -- Time the actual function call
        local __2 = debugprofilestart()
        local results = { self.fn(...) }
        local elapsed = debugprofilestop()
        
        stats.totalTime = stats.totalTime + elapsed
        
        self:set(key, results)
        return unpack(results)
    end
    
    return true
end

-- Unhook cache system
local function unhookCache()
    if cacheProfiler.originalCall and AA.cch then
        AA.cch.__call = cacheProfiler.originalCall
        cacheProfiler.originalCall = nil
    end
end

-- Print cache profiler stats
local function printCacheStats()
    if not next(cacheProfiler.stats) then
        print(AA.colors.yellow .. "No cache statistics collected yet")
        return
    end
    
    local sortMode = AA.saved.profiler_sort_mode or "total_time"
    local sortModeText = sortMode == "total_time" and "Total Time" or
                        sortMode == "avg_per_call" and "Avg Time/Miss" or
                        sortMode == "call_count" and "Call Count" or
                        sortMode == "max_call" and "Avg Time/Miss" or "Unknown"
    
    print(AA.colors.orange .. "=== Cache Profiler Stats === " .. AA.colors.gray .. "(Sorted by: " .. sortModeText .. ")")
    
    -- Convert to sorted list
    local statsList = {}
    for fnName, stats in pairs(cacheProfiler.stats) do
        table.insert(statsList, {
            name = fnName,
            totalTime = stats.totalTime,
            calls = stats.calls,
            hits = stats.hits,
            misses = stats.misses,
            hitRate = stats.calls > 0 and (stats.hits / stats.calls * 100) or 0,
            avgTime = stats.misses > 0 and (stats.totalTime / stats.misses) or 0,
            callers = stats.callers,
            keyExamples = stats.keyExamples
        })
    end
    
    -- Sort based on user preference (ascending - least expensive first, most expensive last)
    local sortMode_2 = AA.saved.profiler_sort_mode or "total_time"
    if sortMode_2 == "total_time" then
        -- Sort by total time (ascending - matches other profilers)
        table.sort(statsList, function(a, b)
            return a.totalTime < b.totalTime
        end)
    elseif sortMode_2 == "avg_per_call" then
        -- Sort by average time per miss (ascending)
        table.sort(statsList, function(a, b)
            return a.avgTime < b.avgTime
        end)
    elseif sortMode_2 == "call_count" then
        -- Sort by number of calls (ascending)
        table.sort(statsList, function(a, b)
            return a.calls < b.calls
        end)
    elseif sortMode_2 == "max_call" then
        -- For cache, we don't track max, so use avg as proxy (ascending)
        table.sort(statsList, function(a, b)
            return a.avgTime < b.avgTime
        end)
    end
    
    local runTime = GetTime() - cacheProfiler.startTime
    local totalTime = 0
    for _, stat in ipairs(statsList) do
        totalTime = totalTime + stat.totalTime
    end
    
    -- Print top functions
    for i = 1, math.min(20, #statsList) do
        local stat = statsList[i]
        local percentOfTotal = stat.totalTime > 0 and (stat.totalTime / totalTime * 100) or 0
        
        -- Clean up the name for display
        local displayName = stat.name
        if displayName:len() > 50 then
            displayName = "..." .. displayName:sub(-47)  -- Show last 47 chars with ellipsis
        end
        
        print(string.format("%s%s:",
            AA.colors.yellow,
            displayName))
            
        -- Handle negative times (shouldn't happen but guard against it)
        local displayTime = math.max(0, stat.totalTime)
        local displayAvg = math.max(0, stat.avgTime)
        
        print(string.format("  %sTime: %s%.2fms total, %.3fms/miss %s(%.1f%%)",
            AA.colors.cyan,
            AA.colors.white,
            displayTime,
            displayAvg,
            AA.colors.gray,
            percentOfTotal))
            
        print(string.format("  %sCalls: %s%d %s(hits: %d, misses: %d, hit rate: %.1f%%)",
            AA.colors.cyan,
            AA.colors.white,
            stat.calls,
            AA.colors.gray,
            stat.hits,
            stat.misses,
            stat.hitRate))
        
        -- Show top callers
        if next(stat.callers) then
            local callerList = {}
            for caller, count in pairs(stat.callers) do
                table.insert(callerList, {caller = caller, count = count})
            end
            table.sort(callerList, function(a, b) return a.count > b.count end)
            
            print(string.format("  %sTop callers:",
                AA.colors.cyan))
            for j = 1, math.min(3, #callerList) do
                local pct = (callerList[j].count / stat.calls) * 100
                print(string.format("    %s%s %s(%.0f%%)",
                    AA.colors.gray,
                    callerList[j].caller,
                    AA.colors.gray,
                    pct))
            end
        end
        
        -- Show key examples
        if #stat.keyExamples > 0 then
            print(string.format("  %sKey examples: %s%s",
                AA.colors.cyan,
                AA.colors.gray,
                table.concat(stat.keyExamples, ", "):sub(1, 60)))
        end
    end
    
    print(AA.colors.cyan .. "-------------------------")
    print(string.format("%sTotal cache overhead: %s%.2fms (%.2f%% of runtime)",
        AA.colors.red,
        AA.colors.green,
        totalTime,
        (totalTime / 1000) / runTime * 100))
end

-- Slash commands
AA.AddSlashCallback(function(arg)
    if not AA.__dev then
        return
    end
    
    if arg:lower() == "cacheprofiler" then
        if not cacheProfiler.enabled then
            -- Enable profiling
            if hookCache() then
                cacheProfiler.enabled = true
                cacheProfiler.startTime = GetTime()
                cacheProfiler.stats = {}
                AA.print("|cFF5cffd9Cache Profiler:|r enabled")
            else
                AA.print("|cFFFF0000Cache Profiler:|r failed to hook cache system")
            end
        else
            -- Disable and print stats
            cacheProfiler.enabled = false
            printCacheStats()
            unhookCache()  -- Restore original function
            AA.print("|cFF5cffd9Cache Profiler:|r disabled")
        end
        return true
    end

end)

-- Periodic ticker like regular profiler (every second)
C_Timer.NewTicker(1, function()
    if cacheProfiler.enabled then
        printCacheStats()
    end
end)
