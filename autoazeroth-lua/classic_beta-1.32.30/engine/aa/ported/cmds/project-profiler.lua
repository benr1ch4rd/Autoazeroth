-- PORTED TO AA -- aa/ported/cmds/project-profiler.lua
-- Engine port, 2026-08-05 (owner directive: port the whole engine into AA).
--
-- Was the vendor's cmds_project-profiler.lua.
--
-- The second vararg is the engine table.
--
-- NOT part of the original engine port (2026-08-04) -- these three were the only
-- DEV modules left behind. Loaded at the position the vendor's own manifest puts them
-- in: inspector after cmds/help, profiler and project-profiler before
-- cmds/skill-capped. Order is load bearing; the id_* port broke 42 modules by
-- moving files within the sequence.
--
-- DEV-GATED AT RUNTIME by `AA.__dev`, exactly as in the engine. With that false
-- the slash commands refuse and nothing here has any effect.


local unlocker, AA = ...;

local profileStart = debugprofilestart
local profileStop  = debugprofilestop
local unpackFn     = unpack

local hotThreshold = 1

------------------------------------------
-- Helper: getSimplifiedDebugInfo
------------------------------------------
local function getSimplifiedDebugInfo(skip, count)
    skip  = skip  or 2
    count = count or 10
    local stack = debugstack()
    local info  = {}
    local i     = 0
    for line in string.gmatch(stack, "[^\n]+") do
        i = i + 1
        if i >= skip and i < skip + count then
            table.insert(info, line)
        end
    end
    return table.concat(info, "\n")
end

------------------------------------------
-- A small utility structure to hold stats
------------------------------------------
local function newStat()
    return {
        total = 0,       -- total elapsed (ms)
        calls = 0,       -- number of calls
        min   = 999999,  -- min overhead
        max   = 0,       -- max overhead
    }
end

------------------------------------------
-- Project Profiler Table
------------------------------------------
local ProjectProfiler = {
    overhead = {
        projectFunctions = { prefix = AA.colors.purple },
        projectTables    = { prefix = AA.colors.pink },
    },
    debugStacks = {
        projectFunctions = {},
        projectTables    = {},
    },
    hooked = {},
    started = false,
    stacksEnabled = false,
}

------------------------------------------
-- Internal function to record stats
------------------------------------------
local function recordStat(profiler, category, key, elapsed)
    -- Filter out workspace-related calls
    if key:find("workspace") then
        return
    end
    
    if not profiler.overhead[category][key] then
        profiler.overhead[category][key] = newStat()
    end
    local stat = profiler.overhead[category][key]
    stat.total = stat.total + elapsed
    stat.calls = stat.calls + 1
    if elapsed < stat.min then
        stat.min = elapsed
    end
    if elapsed > stat.max then
        stat.max = elapsed
    end
end

------------------------------------------
-- Hook a table's functions recursively
------------------------------------------
local function hookTable(profiler, tbl, path, visited, isRoot)
    visited = visited or {}
    if visited[tbl] then return end
    visited[tbl] = true
    
    for key, value in pairs(tbl) do
        -- For root level, don't include the username in the path
        local fullPath = isRoot and key or (path .. "." .. key)
        
        if type(value) == "function" then
            local hookKey = "project_" .. fullPath
            if not profiler.hooked[hookKey] then
                profiler.hooked[hookKey] = true
                tbl[key] = function(...)
                    profileStart()
                    local results = { value(...) }
                    local elapsed = profileStop()
                    recordStat(profiler, "projectFunctions", fullPath, elapsed)
                    
                    if profiler.stacksEnabled and elapsed > hotThreshold then
                        profiler.debugStacks.projectFunctions[fullPath] = getSimplifiedDebugInfo()
                    end
                    
                    return unpackFn(results)
                end
            end
        elseif type(value) == "table" and key ~= "__index" and key ~= "__newindex" then
            -- Track table access for nested tables
            local tableHookKey = "project_table_" .. fullPath
            if not profiler.hooked[tableHookKey] then
                profiler.hooked[tableHookKey] = true
                
                -- Create a proxy table to track access
                local mt = getmetatable(value)
                if not mt or not mt.__project_profiler_hooked then
                    local originalTable = value
                    local newMt = mt or {}
                    local originalIndex = newMt.__index
                    
                    newMt.__index = function(t, k)
                        profileStart()
                        local val
                        if originalIndex then
                            if type(originalIndex) == "function" then
                                val = originalIndex(t, k)
                            else
                                val = originalIndex[k]
                            end
                        else
                            val = rawget(originalTable, k)
                        end
                        local elapsed = profileStop()
                        
                        local accessPath = fullPath .. "." .. tostring(k)
                        recordStat(profiler, "projectTables", accessPath, elapsed)
                        
                        if profiler.stacksEnabled and elapsed > hotThreshold then
                            profiler.debugStacks.projectTables[accessPath] = getSimplifiedDebugInfo()
                        end
                        
                        return val
                    end
                    
                    newMt.__project_profiler_hooked = true
                    setmetatable(value, newMt)
                end
            end
            
            -- Recursively hook nested tables (isRoot is now false for nested tables)
            hookTable(profiler, value, fullPath, visited, false)
        end
    end
end

------------------------------------------
-- ProjectProfiler:Hook
------------------------------------------
function ProjectProfiler:Hook()
    if not AA.project or not AA.__username then
        AA.print("Project namespace not available yet")
        return
    end
    
    local projectNamespace = AA.project[AA.__username]
    if not projectNamespace then
        AA.print("Project namespace for user '" .. tostring(AA.__username) .. "' not found")
        return
    end
    
    -- Hook the project namespace (pass true for isRoot to skip the username in paths)
    hookTable(self, projectNamespace, "", {}, true)
end

------------------------------------------
-- ProjectProfiler:PrintStats
------------------------------------------
function ProjectProfiler:PrintStats()
    if not self.started then
        AA.print("Project Profiler is not running.")
        return
    end

    local overheadList = {}
    local totalElapsed = 0

    for categoryName, catTable in pairs(self.overhead) do
        for keyName, stat in pairs(catTable) do
            if keyName ~= "prefix" and type(stat) == "table" and stat.calls > 0 then
                totalElapsed = totalElapsed + stat.total
                table.insert(overheadList, { categoryName, keyName, stat })
            end
        end
    end

    -- Sort by total time (lowest first, so highest total shows at bottom)
    table.sort(overheadList, function(a, b)
        return a[3].total < b[3].total
    end)

    local runTime = GetTime() - self.started
    
    print(AA.colors.orange .. "Project Profiler by Function/Table:")

    for i = 1, #overheadList do
        local categoryName, keyName, stat = unpack(overheadList[i])
        local prefix = self.overhead[categoryName].prefix or ""
        local avgMs = stat.total / stat.calls
        local percentOfTotal = (stat.total / totalElapsed) * 100

        print(string.format("%s%s: %s%.3fms/call %s(%.2fms total, %d calls, %.2f%% of overhead)",
                prefix,
                keyName,
                AA.colors.red,
                avgMs,
                AA.colors.cyan,
                stat.total,
                stat.calls,
                percentOfTotal))

        if self.stacksEnabled then
            local ds = self.debugStacks[categoryName] and self.debugStacks[categoryName][keyName]
            if ds then
                print(AA.colors.red .. "  [STACK] " .. AA.colors.yellow .. ds)
            end
        end
    end

    print(AA.colors.cyan .. "-------------------------")

    local overheadPercent = (totalElapsed / 1000) / runTime * 100
    print(string.format("%sTotal Project Overhead: %s%.2fms (%.2f%% of runtime)",
            AA.colors.red,
            AA.colors.green,
            totalElapsed,
            overheadPercent))
end

------------------------------------------
-- ProjectProfiler:Toggle
------------------------------------------
function ProjectProfiler:Toggle(withStacks)
    if not self.started then
        self:ClearStats()
        self:Hook()  -- Hook the project namespace
        self.started = GetTime()
        self.stacksEnabled = withStacks or false
        local stackMsg = self.stacksEnabled and " (with stacks)" or ""
        AA.print("|cFF5cffd9Project Profiler:|r enabled" .. stackMsg)
    else
        self.started = false
        self.stacksEnabled = false
        AA.print("|cFF5cffd9Project Profiler:|r disabled")
    end
end

------------------------------------------
-- ProjectProfiler:ClearStats
------------------------------------------
function ProjectProfiler:ClearStats()
    for catName, catTable in pairs(self.overhead) do
        for keyName, _ in pairs(catTable) do
            if keyName ~= "prefix" then
                catTable[keyName] = newStat()
            end
        end
    end
    for catName, _ in pairs(self.debugStacks) do
        self.debugStacks[catName] = {}
    end
end

------------------------------------------
-- Slash Command Hook
------------------------------------------
AA.AddSlashCallback(function(arg)
    if not AA.__dev then
        return
    end

    if arg:lower():match("^projectprofiler") then
        local subCmd = arg:match("^projectprofiler%s+(%S+)")
        if not subCmd then
            ProjectProfiler:Toggle(false)
            return true
        end

        if subCmd == "stacks" then
            ProjectProfiler:Toggle(true)
            return true
        else
            ProjectProfiler:Toggle(false)
            return true
        end
    end
end)

------------------------------------------
-- Periodic Ticker for stats display
------------------------------------------
C_Timer.NewTicker(1, function()
    if ProjectProfiler.started then
        ProjectProfiler:PrintStats()
    end
end)

AA.ProjectProfiler = ProjectProfiler