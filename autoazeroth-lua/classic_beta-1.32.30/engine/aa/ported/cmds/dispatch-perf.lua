-- PORTED TO AA -- aa/ported/cmds/dispatch-perf.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/cmds/dispatch-perf.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

local function ticksToMs(ticks, numer, denom)
    return (ticks * numer / denom) / 1e6
end

local function printReport()
    local dispatchReport = Perf.DispatchReport()
    local numer = dispatchReport.timebase_numer
    local denom = dispatchReport.timebase_denom

    AA.print(AA.colors.orange .. "Dispatch perf:")
    AA.print(string.format(
            "%scalls_total=%s%d %scalls_handled=%s%d %scalls_forwarded=%s%d",
            AA.colors.cyan, AA.colors.white, dispatchReport.calls_total,
            AA.colors.cyan, AA.colors.white, dispatchReport.calls_handled,
            AA.colors.cyan, AA.colors.white, dispatchReport.calls_forwarded
    ))
    AA.print(string.format(
            "%slua_state_cache_hits=%s%d %slua_state_cache_misses=%s%d",
            AA.colors.cyan, AA.colors.white, dispatchReport.lua_state_cache_hits,
            AA.colors.cyan, AA.colors.white, dispatchReport.lua_state_cache_misses
    ))

    for i, row in ipairs(dispatchReport.top_by_ticks) do
        local totalMs = ticksToMs(row.ticks, numer, denom)
        local avgMs = totalMs / row.calls
        AA.print(string.format(
                "%s%2d%s %s%-32s%s calls=%d total=%.3fms avg=%.4fms",
                AA.colors.cyan, i, AA.colors.white,
                AA.colors.yellow, row.name, AA.colors.white,
                row.calls, totalMs, avgMs
        ))
    end
end

AA.DispatchPerf = false

AA.AddSlashCallback(function(arg)
    if not AA.__dev then
        return
    end

    local lower = (arg or ""):lower()
    if not lower:match("^dispatchperf") then
        return
    end

    if not Perf then
        error("Perf.Dispatch* APIs require a LOG=1 build")
    end

    local action = lower:match("^dispatchperf%s+(%S+)$") or ""

    if action == "" then
        AA.DispatchPerf = not AA.DispatchPerf
        Perf.DispatchEnable(AA.DispatchPerf)
        AA.print(AA.colors.orange .. "Dispatch perf: " .. (AA.DispatchPerf and "enabled" or "disabled"))
        return true
    end

    if action == "on" then
        AA.DispatchPerf = true
        Perf.DispatchEnable(true)
        AA.print(AA.colors.orange .. "Dispatch perf: enabled")
        return true
    end

    if action == "off" then
        AA.DispatchPerf = false
        Perf.DispatchEnable(false)
        AA.print(AA.colors.orange .. "Dispatch perf: disabled")
        return true
    end

    if action == "reset" then
        AA.DispatchPerf = true
        Perf.DispatchEnable(true)
        AA.print(AA.colors.orange .. "Dispatch perf: reset")
        return true
    end

    if action == "report" then
        printReport()
        return true
    end

    AA.print(AA.colors.white .. "Usage: dispatchperf [on|off|reset|report]")
    return true
end)

