-- PORTED TO AA -- aa/ported/cmds/profiler.lua
-- Engine port, 2026-08-05 (owner directive: port the whole engine into AA).
--
-- Was the vendor's cmds_profiler.lua.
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
local globalEnv    = getfenv(1)

local hotThreshold = 1

------------------------------------------
-- Helper: getSimplifiedDebugInfo
-- Increase both skip and count to see more lines in the trace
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
-- Profiler Table
------------------------------------------
local Profiler = {
    current = {},
    hooked  = {},
    overhead = {
        objectAttributes = { prefix = (AA.colors.cyan   .. "obj.") },
        objectFunctions  = { prefix = (AA.colors.yellow .. "obj.") },
        spellAttributes  = { prefix = (AA.colors.green  .. "spell.") },
        spellFunctions   = { prefix = (AA.colors.purple .. "spell.") },
        itemAttributes   = { prefix = (AA.colors.blue   .. "item.") },
        itemFunctions    = { prefix = (AA.colors.red    .. "item.") },
        engineFunctions   = { prefix = (AA.colors.orange .. "engine.") },
        engineMetatable   = { prefix = (AA.colors.orange .. "engine(mt).") },
        engineTables      = { prefix = (AA.colors.pink   .. "") }  -- No prefix, already includes AA.x.y
    },
    debugStacks = {
        objectAttributes = {},
        objectFunctions  = {},
        spellAttributes  = {},
        spellFunctions   = {},
        itemAttributes   = {},
        itemFunctions    = {},
        engineFunctions   = {},
        engineMetatable   = {},
        engineTables      = {}
    },
    callSources = {
        objectAttributes = {},
        objectFunctions  = {},
        spellAttributes  = {},
        spellFunctions   = {},
        itemAttributes   = {},
        itemFunctions    = {},
        engineFunctions   = {},
        engineMetatable   = {},
        engineTables      = {}
    },
    originalFunctions = {}, -- Store original functions to avoid re-wrapping
    originalMetatables = {}, -- Store original metatables
    started = false,
    stacksEnabled = false,
    ticker = nil,  -- Store ticker reference
}

------------------------------------------
-- Utility: scaleTime
------------------------------------------
local function scaleTime(value, scale)
    local multiplier = 2 ^ (scale or 0)
    return math.floor((value * multiplier) + 0.5) / multiplier
end

------------------------------------------
-- Profiler: ColorByOverhead
------------------------------------------
function Profiler:ColorByOverhead(overheadValue)
    -- overheadValue is in ms; tweak thresholds as you see fit:
    local threshold = hotThreshold * 1000  -- e.g. 1000 ms if hotThreshold = 1
    if overheadValue > threshold then
        return AA.colors.red .. string.format("%s", overheadValue)
    elseif overheadValue > (threshold / 2) then
        return AA.colors.yellow .. string.format("%s", overheadValue)
    else
        return AA.colors.cyan .. string.format("%s", overheadValue)
    end
end

------------------------------------------
-- Start/Stop Profiling (if you instrument directly)
------------------------------------------
function Profiler:StartProfiling(category, key)
    profileStart()
    self.current[1] = category
    self.current[2] = key
end

function Profiler:StopProfiling(category, key)
    local storedCat, storedKey = self.current[1], self.current[2]
    if (storedCat ~= category) or (storedKey ~= key) then
        AA.print("Profiler:StopProfiling mismatch: "
                .. tostring(category) .. "/" .. tostring(key)
                .. " vs " .. tostring(storedCat) .. "/" .. tostring(storedKey),
                true
        )
        return
    end

    local elapsed = profileStop()
    if not self.overhead[category][key] then
        self.overhead[category][key] = newStat()
    end
    local stat = self.overhead[category][key]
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
-- Internal function to record stats
------------------------------------------
local function recordStat(profiler, category, key, elapsed, stackSkip)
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
    
    -- Track WHERE calls are coming from
    if profiler.stacksEnabled then
        if not profiler.callSources[category] then
            profiler.callSources[category] = {}
        end
        if not profiler.callSources[category][key] then
            profiler.callSources[category][key] = {}
        end
        
        -- Sample every N calls to avoid too much overhead
        if stat.calls % 25 == 0 then  -- Sample more frequently for better accuracy
            -- Get more of the stack to find the real caller
            -- We need to skip more levels to get past the profiler wrapper
            local skipLevel = stackSkip or 2
            local stack = debugstack(skipLevel, 50, 50)  -- Get 50 lines for better coverage
            local lines = {}
            for line in stack:gmatch("[^\n]+") do
                table.insert(lines, line)
            end
            
            -- Find the first line that's NOT from profiler.lua or internal calls
            local location = "unknown"
            local foundProfiler = false
            local fallbackLocation = nil
            
            for i, line in ipairs(lines) do
                -- Skip all profiler-related lines first
                if line:match("profiler%.lua") or line:match("cmds/profiler") then
                    foundProfiler = true
                -- Once we've passed profiler lines, look for the real caller
                elseif foundProfiler or (not line:match("profiler%.lua")) then
                    -- Skip empty lines
                    if line:match("^%s*$") then
                        -- Do nothing
                    -- Skip C functions (can't get source from them)
                    elseif line:match("%[C%]") then
                        -- Can't extract source from C calls, continue looking
                    else
                        -- Extract file:line pattern with improved matching
                        local extracted = line:match("(src/[^:]+:%d+)") or 
                                        line:match("(scripts/[^:]+:%d+)") or
                                        line:match("[%w_.%-]+%-routines[%w_.%-]*/([^:]+:%d+)") or
                                        line:match("%.%.%./([^:]+:%d+)") or  -- Handle relative paths
                                        line:match("%.%./([^:]+:%d+)") or
                                        line:match("%[string \"([^\"]+)\"%]:%d+") or  -- Handle string chunks
                                        line:match("%[([^%]]+)%]:%d+") or
                                        line:match("([^/\\]+/[^/\\]+:%d+)") or
                                        line:match("([^/\\]+%.lua:%d+)")  -- Handle simple filenames
                        
                        if extracted then
                            -- Clean up the location string
                            -- Strip only a package-matched routines directory; keep other script roots distinct.
                            location = extracted:gsub("^scripts/([%w_.%-]+)/%1%-routines[%w_.%-]*/", "")
                            location = location:gsub("^src/", "")
                            location = location:gsub(":%d+$", "")  -- Remove line numbers for cleaner display
                            
                            -- Don't accept profiler.lua as the source
                            if not location:match("profiler") and not location:match("cmds/profiler") then
                                break
                            end
                        end
                    end
                end
            end
            
            -- If still unknown but we have a fallback, use it
            if location == "unknown" and fallbackLocation then
                location = fallbackLocation
            end
            
            -- If still unknown, try to extract any useful info from the entire stack
            if location == "unknown" and #lines > 0 then
                -- Look a bit deeper into the stack for any useful hint
                for i = 1, math.min(25, #lines) do
                    local line = lines[i]
                    if not line:match("profiler") and not line:match("^%s*$") then
                        local simple = line:match("([^/\\:]+%.lua)") or 
                                      line:match("function: ([%w_]+)") or
                                      line:match("in function '([^']+)'")
                        if simple then
                            location = "~" .. simple  -- Prefix with ~ to indicate uncertain source
                            break
                        end
                    end
                end
            end
            
            profiler.callSources[category][key][location] = 
                (profiler.callSources[category][key][location] or 0) + 25  -- Add 25 since we sample every 25
        end
    end
end

------------------------------------------
-- Profiler:HookAll - Hook all objects, spells, items, and AA functions
------------------------------------------
function Profiler:HookAll()
    -- Hook objects
    for guid, obj in pairs(AA.objectsByGUID) do
        if not obj.hooked_by_profiler then
            obj.hooked_by_profiler = true
            -- Store original functions for this object
            local objKey = "obj_" .. tostring(guid)
            if not self.originalFunctions[objKey] then
                self.originalFunctions[objKey] = {}
            end
            
            for fnName, fnRef in pairs(obj) do
                if (fnName ~= "cacheReturn") and (fnName ~= "hooked_by_profiler") and (type(fnRef) == "function") then
                    -- Store the original function only once
                    if not self.originalFunctions[objKey][fnName] then
                        self.originalFunctions[objKey][fnName] = fnRef
                    end
                    local originalFn = self.originalFunctions[objKey][fnName]
                    
                    obj[fnName] = function(...)
                        profileStart()
                        local results = { originalFn(...) }  -- Use stored original
                        local elapsed = profileStop()
                        -- Use a smaller stack skip so we can reliably see real call sites
                        recordStat(self, "objectFunctions", fnName, elapsed, 6)

                        if self.stacksEnabled and elapsed > hotThreshold then
                            self.debugStacks.objectFunctions[fnName] = getSimplifiedDebugInfo()
                        end

                        return unpackFn(results)
                    end
                end
            end

            -- Hook metatable
            local mt = getmetatable(obj)
            if mt and not mt.__engine_index_hooked then
                -- Store original metatable
                local mtKey = "obj_mt_" .. tostring(guid)
                if not self.originalMetatables[mtKey] then
                    self.originalMetatables[mtKey] = { __index = mt.__index }
                end
                local origIndex = self.originalMetatables[mtKey].__index
                
                mt.__index = function(tbl, key)
                    profileStart()
                    local val = origIndex(tbl, key)
                    local elapsed = profileStop()
                    -- Use a smaller stack skip so we can reliably see real call sites
                    recordStat(self, "objectAttributes", key, elapsed, 6)

                    if self.stacksEnabled and elapsed > hotThreshold then
                        self.debugStacks.objectAttributes[key] = getSimplifiedDebugInfo()
                    end
                    return val
                end
                mt.__engine_index_hooked = true
            end
        end
    end

    -- Hook spells if not already
    if AA.SpellObjects then
        for spellIdx, spell in ipairs(AA.SpellObjects) do
            if not spell.hooked_by_profiler then
                spell.hooked_by_profiler = true
                
                -- Store original functions for this spell
                local spellKey = "spell_" .. tostring(spellIdx)
                if not self.originalFunctions[spellKey] then
                    self.originalFunctions[spellKey] = {}
                end
                
                -- Hook spell functions
                for fnName, fnRef in pairs(spell) do
                    if (fnName ~= "cacheReturn") and (fnName ~= "hooked_by_profiler") and (type(fnRef) == "function") then
                        -- Store the original function only once
                        if not self.originalFunctions[spellKey][fnName] then
                            self.originalFunctions[spellKey][fnName] = fnRef
                        end
                        local originalFn = self.originalFunctions[spellKey][fnName]
                        
                        spell[fnName] = function(...)
                            profileStart()
                            local results = { originalFn(...) }  -- Use stored original
                            local elapsed = profileStop()
                            recordStat(self, "spellFunctions", fnName, elapsed, 12)
                            
                            if self.stacksEnabled and elapsed > hotThreshold then
                                self.debugStacks.spellFunctions[fnName] = getSimplifiedDebugInfo()
                            end
                            
                            return unpackFn(results)
                        end
                    end
                end
                
                -- Hook spell metatable for attribute access
                local mt = getmetatable(spell)
                if mt and not mt.__engine_spell_index_hooked then
                    -- Store original metatable
                    local mtKey = "spell_mt_" .. tostring(spellIdx)
                    if not self.originalMetatables[mtKey] then
                        self.originalMetatables[mtKey] = { __index = mt.__index, __call = mt.__call }
                    end
                    local origIndex = self.originalMetatables[mtKey].__index
                    
                    if type(origIndex) == "function" then
                        mt.__index = function(tbl, key)
                            profileStart()
                            local val = origIndex(tbl, key)
                            local elapsed = profileStop()
                            recordStat(self, "spellAttributes", key, elapsed, 8)
                            
                            if self.stacksEnabled and elapsed > hotThreshold then
                                self.debugStacks.spellAttributes[key] = getSimplifiedDebugInfo()
                            end
                            return val
                        end
                        mt.__engine_spell_index_hooked = true
                    end
                end
            end
        end
    end
    
    -- Hook items if not already  
    if AA.ItemObjects then
        for itemIdx, item in ipairs(AA.ItemObjects) do
            if not item.hooked_by_profiler then
                item.hooked_by_profiler = true
                
                -- Store original functions for this item
                local itemKey = "item_" .. tostring(itemIdx)
                if not self.originalFunctions[itemKey] then
                    self.originalFunctions[itemKey] = {}
                end
                
                -- Hook item functions
                for fnName, fnRef in pairs(item) do
                    if (fnName ~= "cacheReturn") and (fnName ~= "hooked_by_profiler") and (type(fnRef) == "function") then
                        -- Store the original function only once
                        if not self.originalFunctions[itemKey][fnName] then
                            self.originalFunctions[itemKey][fnName] = fnRef
                        end
                        local originalFn = self.originalFunctions[itemKey][fnName]
                        
                        item[fnName] = function(...)
                            profileStart()
                            local results = { originalFn(...) }  -- Use stored original
                            local elapsed = profileStop()
                            recordStat(self, "itemFunctions", fnName, elapsed, 8)
                            
                            if self.stacksEnabled and elapsed > hotThreshold then
                                self.debugStacks.itemFunctions[fnName] = getSimplifiedDebugInfo()
                            end
                            
                            return unpackFn(results)
                        end
                    end
                end
                
                -- Hook item metatable for attribute access
                local mt = getmetatable(item)
                if mt and not mt.__engine_item_index_hooked then
                    -- Store original metatable
                    local mtKey = "item_mt_" .. tostring(itemIdx)
                    if not self.originalMetatables[mtKey] then
                        self.originalMetatables[mtKey] = { __index = mt.__index, __call = mt.__call }
                    end
                    local origIndex = self.originalMetatables[mtKey].__index
                    
                    if type(origIndex) == "function" then
                        mt.__index = function(tbl, key)
                            profileStart()
                            local val = origIndex(tbl, key)
                            local elapsed = profileStop()
                            recordStat(self, "itemAttributes", key, elapsed, 8)
                            
                            if self.stacksEnabled and elapsed > hotThreshold then
                                self.debugStacks.itemAttributes[key] = getSimplifiedDebugInfo()
                            end
                            return val
                        end
                        mt.__engine_item_index_hooked = true
                    end
                end
            end
        end
    end

    -- Hook AA table (functions AND tables with metatables)
    for fnName, fnRef in pairs(AA) do
        if not self.hooked["engine_field:" .. fnName] then
            self.hooked["engine_field:" .. fnName] = true
            
            if type(fnRef) == "function" then
                -- Store original function
                local engineKey = "engine_fn"
                if not self.originalFunctions[engineKey] then
                    self.originalFunctions[engineKey] = {}
                end
                if not self.originalFunctions[engineKey][fnName] then
                    self.originalFunctions[engineKey][fnName] = fnRef
                end
                local originalFn = self.originalFunctions[engineKey][fnName]
                
                -- Hook functions as before
                AA[fnName] = function(...)
                    profileStart()
                    local results = { originalFn(...) }  -- Use stored original
                    local elapsed = profileStop()
                    recordStat(self, "engineFunctions", fnName, elapsed, 12)  -- Increased skip to get past wrapper

                    if self.stacksEnabled and elapsed > hotThreshold then
                        self.debugStacks.engineFunctions[fnName] = getSimplifiedDebugInfo()
                    end
                    return unpackFn(results)
                end
                
            elseif type(fnRef) == "table" and fnName ~= "__index" then  -- Skip __index to avoid double-hooking
                -- Hook tables with metatables (like AA.internal, AA.saved, etc)
                local mt = getmetatable(fnRef)
                if mt and mt.__index and not mt.__engine_profiler_hooked then
                    -- Store original metatable
                    local mtKey = "engine_table_mt_" .. fnName
                    if not self.originalMetatables[mtKey] then
                        self.originalMetatables[mtKey] = { __index = mt.__index }
                    end
                    local origIndex = self.originalMetatables[mtKey].__index
                    local prefix = "engine." .. fnName .. "."
                    
                    -- Only hook if __index is a function (not a table)
                    if type(origIndex) == "function" then
                        mt.__index = function(tbl, key)
                            profileStart()
                            local val = origIndex(tbl, key)
                            local elapsed = profileStop()
                            recordStat(self, "engineTables", prefix .. tostring(key), elapsed, 8)
                            return val
                        end
                        mt.__engine_profiler_hooked = true
                    end
                end
                
                -- Recursively hook nested tables (like AA.internal.enemies)
                if fnName == "internal" then
                    for subName, subTable in pairs(fnRef) do
                        if type(subTable) == "table" then
                            local subMt = getmetatable(subTable)
                            if subMt and subMt.__index and not subMt.__engine_profiler_hooked then
                                -- Store original metatable
                                local mtKey = "engine_internal_mt_" .. subName
                                if not self.originalMetatables[mtKey] then
                                    self.originalMetatables[mtKey] = { __index = subMt.__index }
                                end
                                local origSubIndex = self.originalMetatables[mtKey].__index
                                local subPrefix = "engine.internal." .. subName .. "."
                                
                                -- Only hook if __index is a function (not a table)
                                if type(origSubIndex) == "function" then
                                    subMt.__index = function(tbl, key)
                                        profileStart()
                                        local val = origSubIndex(tbl, key)
                                        local elapsed = profileStop()
                                        recordStat(self, "engineTables", subPrefix .. tostring(key), elapsed, 8)
                                        return val
                                    end
                                    subMt.__engine_profiler_hooked = true
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    -- Hook AA's metatable
    if not self.hooked.engine_mt then
        self.hooked.engine_mt = true
        local mt = getmetatable(AA)
        if mt then
            -- Store original metatable
            if not self.originalMetatables.engine_main_mt then
                self.originalMetatables.engine_main_mt = { __index = mt.__index }
            end
            
            -- Mark it as hooked so our table iteration doesn't re-hook it
            mt.__engine_profiler_hooked = true
            mt.__engine_index_hooked = true
            
            local originalIndex = self.originalMetatables.engine_main_mt.__index
            mt.__index = function(t, key)
                profileStart()
                local val = originalIndex(t, key)
                local elapsed = profileStop()
                recordStat(self, "engineMetatable", key, elapsed, 8)  -- Increased skip to get past wrapper

                if self.stacksEnabled and elapsed > hotThreshold then
                    self.debugStacks.engineMetatable[key] = getSimplifiedDebugInfo()
                end
                return val
            end
        end
    end
    

    -- (Optional) call PrintStats() every tick or only on command
    self:PrintStats()
end

------------------------------------------
-- Profiler:PrintStats
-- Show a table of overhead
------------------------------------------
function Profiler:PrintStats()
    if not self.started then
        AA.print("Profiler is not running.")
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

    -- Sort based on user preference
    local sortMode = AA.saved.profiler_sort_mode or "total_time"
    if sortMode == "total_time" then
        -- Sort by total time (lowest first, so highest total shows at bottom)
        table.sort(overheadList, function(a, b)
            return a[3].total < b[3].total
        end)
    elseif sortMode == "avg_per_call" then
        -- Sort by average time per call
        table.sort(overheadList, function(a, b)
            local avgA = a[3].calls > 0 and (a[3].total / a[3].calls) or 0
            local avgB = b[3].calls > 0 and (b[3].total / b[3].calls) or 0
            return avgA < avgB
        end)
    elseif sortMode == "call_count" then
        -- Sort by number of calls
        table.sort(overheadList, function(a, b)
            return a[3].calls < b[3].calls
        end)
    elseif sortMode == "max_call" then
        -- Sort by maximum single call time
        table.sort(overheadList, function(a, b)
            return a[3].max < b[3].max
        end)
    end

    local runTime = GetTime() - self.started
    
    print(AA.colors.orange .. "Profiler by Function:")

    -- Track how many to show stacks for
    local stacksShown = 0
    local maxStacksToShow = 10  -- Show stacks for top 10 offenders
    
    for i = 1, #overheadList do
        local categoryName, keyName, stat = unpack(overheadList[i])
        local prefix = self.overhead[categoryName].prefix or ""
        local avgMs = stat.total / stat.calls
        local percentOfTotal = totalElapsed > 0 and (stat.total / totalElapsed) * 100 or 0

        print(string.format("%s%s: %s%.3fms/call %s(%.2fms total, %d calls, max: %.3fms, %.2f%%)",
                prefix,
                keyName,
                AA.colors.red,
                avgMs,
                AA.colors.cyan,
                stat.total,
                stat.calls,
                stat.max,
                percentOfTotal))

        -- Show call sources for high-impact functions
        if (self.stacksEnabled and percentOfTotal > 0.5) or (percentOfTotal > 2.0 and stacksShown < maxStacksToShow) then
            local sources = self.callSources[categoryName] and self.callSources[categoryName][keyName]
            if sources then
                -- Sort sources by call count
                local sorted = {}
                for location, count in pairs(sources) do
                    table.insert(sorted, {location = location, count = count})
                end
                table.sort(sorted, function(a, b) return a.count > b.count end)
                
                -- Show top 3 callers
                local shown = 0
                for j = 1, math.min(3, #sorted) do
                    local src = sorted[j]
                    local pct = (src.count / stat.calls) * 100
                    if pct > 5 then  -- Only show if >5% of calls
                        print(string.format("%s    ↳ %s%s %s(~%.0f%% of calls)",
                            AA.colors.gray,
                            AA.colors.yellow,
                            src.location,
                            AA.colors.gray,
                            pct))
                        shown = shown + 1
                    end
                end
                if shown > 0 then
                    stacksShown = stacksShown + 1
                end
            end
        end
    end

    print(AA.colors.cyan .. "-------------------------")

    local overheadPercent = runTime > 0 and (totalElapsed / 1000) / runTime * 100 or 0
    print(string.format("%sTotal Overhead: %s%.2fms (%.2f%% of %.1fs runtime)",
            AA.colors.red,
            AA.colors.green,
            totalElapsed,
            overheadPercent,
            runTime))
end


------------------------------------------
-- Profiler:Toggle
------------------------------------------
function Profiler:Toggle(withStacks)
    if not self.started then
        self:ClearStats()
        self.started = GetTime()
        self.stacksEnabled = withStacks or false
        -- Hook everything once when starting
        self:HookAll()
        local stackMsg = self.stacksEnabled and " (with stacks)" or ""
        AA.print("|cFF5cffd9profiler:|r enabled" .. stackMsg)
    else
        self.started = false
        self.stacksEnabled = false
        -- Restore all original functions when disabling
        self:RestoreOriginalFunctions()
        AA.print("|cFF5cffd9profiler:|r disabled", true)
    end
end

------------------------------------------
-- Profiler:RestoreOriginalFunctions
------------------------------------------
function Profiler:RestoreOriginalFunctions()
    -- Restore object functions
    for objKey, funcs in pairs(self.originalFunctions) do
        if objKey:match("^obj_") then
            local guid = objKey:sub(5)
            local obj = AA.objectsByGUID[guid]
            if obj then
                for fnName, originalFn in pairs(funcs) do
                    obj[fnName] = originalFn
                end
            end
        elseif objKey:match("^spell_") then
            local spellIdx = tonumber(objKey:sub(7))
            local spell = AA.SpellObjects and AA.SpellObjects[spellIdx]
            if spell then
                for fnName, originalFn in pairs(funcs) do
                    spell[fnName] = originalFn
                end
            end
        elseif objKey:match("^item_") then
            local itemIdx = tonumber(objKey:sub(6))
            local item = AA.ItemObjects and AA.ItemObjects[itemIdx]
            if item then
                for fnName, originalFn in pairs(funcs) do
                    item[fnName] = originalFn
                end
            end
        elseif objKey == "engine_fn" then
            -- Restore all AA functions
            for fnName, originalFn in pairs(funcs) do
                AA[fnName] = originalFn
            end
        end
    end
    
    -- Restore metatables
    for mtKey, originalMt in pairs(self.originalMetatables) do
        if mtKey:match("^obj_mt_") then
            local guid = mtKey:sub(8)
            local obj = AA.objectsByGUID[guid]
            if obj then
                local mt = getmetatable(obj)
                if mt and originalMt.__index then
                    mt.__index = originalMt.__index
                    mt.__engine_index_hooked = nil
                end
            end
        elseif mtKey:match("^spell_mt_") then
            local spellIdx = tonumber(mtKey:sub(10))
            local spell = AA.SpellObjects and AA.SpellObjects[spellIdx]
            if spell then
                local mt = getmetatable(spell)
                if mt and originalMt.__index then
                    mt.__index = originalMt.__index
                    mt.__engine_spell_index_hooked = nil
                end
                if mt and originalMt.__call then
                    mt.__call = originalMt.__call
                    mt.__engine_spell_call_hooked = nil
                end
            end
        elseif mtKey:match("^item_mt_") then
            local itemIdx = tonumber(mtKey:sub(9))
            local item = AA.ItemObjects and AA.ItemObjects[itemIdx]
            if item then
                local mt = getmetatable(item)
                if mt and originalMt.__index then
                    mt.__index = originalMt.__index
                    mt.__engine_item_index_hooked = nil
                end
                if mt and originalMt.__call then
                    mt.__call = originalMt.__call
                    mt.__engine_item_call_hooked = nil
                end
            end
        elseif mtKey:match("^engine_table_mt_") then
            local tableName = mtKey:sub(#"engine_table_mt_" + 1)
            local tbl = AA[tableName]
            if tbl then
                local mt = getmetatable(tbl)
                if mt and originalMt.__index then
                    mt.__index = originalMt.__index
                    mt.__engine_profiler_hooked = nil
                end
            end
        elseif mtKey:match("^engine_internal_mt_") then
            local subName = mtKey:sub(#"engine_internal_mt_" + 1)
            local tbl = AA.internal and AA.internal[subName]
            if tbl then
                local mt = getmetatable(tbl)
                if mt and originalMt.__index then
                    mt.__index = originalMt.__index
                    mt.__engine_profiler_hooked = nil
                end
            end
        elseif mtKey == "engine_main_mt" then
            local mt = getmetatable(AA)
            if mt and originalMt.__index then
                mt.__index = originalMt.__index
                mt.__engine_profiler_hooked = nil
                mt.__engine_index_hooked = nil
            end
        end
    end
end

------------------------------------------
-- Profiler:ClearStats
------------------------------------------
function Profiler:ClearStats()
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
    for catName, _ in pairs(self.callSources) do
        self.callSources[catName] = {}
    end
    
    -- Restore original functions before clearing
    self:RestoreOriginalFunctions()
    
    -- Clear stored original functions after restoring
    self.originalFunctions = {}
    self.originalMetatables = {}
    
    -- Clear hooked flags from objects, spells, and items
    for guid, obj in pairs(AA.objectsByGUID or {}) do
        if obj.hooked_by_profiler then
            obj.hooked_by_profiler = nil
        end
    end
    for _, spell in ipairs(AA.SpellObjects or {}) do
        if spell.hooked_by_profiler then
            spell.hooked_by_profiler = nil
        end
    end
    for _, item in ipairs(AA.ItemObjects or {}) do
        if item.hooked_by_profiler then
            item.hooked_by_profiler = nil
        end
    end
    -- Clear hooked table flags
    self.hooked = {}
end

------------------------------------------
-- Slash Command Hook
------------------------------------------
AA.AddSlashCallback(function(arg)
    if not AA.__dev then
        return
    end

    if arg:lower():match("^profiler") then
        local subCmd = arg:match("^profiler%s+(%S+)")
        if not subCmd then
            Profiler:Toggle(false)
            return true
        end

        if subCmd == "stacks" then
            Profiler:Toggle(true)
            return true
        else
            Profiler:Toggle(false)
            return true
        end
    end
end)

------------------------------------------
-- Periodic Ticker
------------------------------------------
Profiler.ticker = C_Timer.NewTicker(1, function()
    if Profiler.started then
        Profiler:HookAll()  -- Hook any new objects
        Profiler:PrintStats()  -- Print stats every second
    end
end)

AA.Profiler = Profiler
