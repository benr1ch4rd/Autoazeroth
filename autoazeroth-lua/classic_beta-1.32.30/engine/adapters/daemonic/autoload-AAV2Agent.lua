-- adapters/daemonic/autoload-AAV2Agent.lua
-- The dev command bridge for DAEMONIC, standalone. *** DEVELOPMENT ONLY. ***
--
-- Deploy: copy this file to the Daemonic base directory (the folder holding
-- Daemonic's exe and the AutoAzeroth/ install), e.g.
--     C:\Users\BenRi\Desktop\Daemonic\autoload-AAV2Agent.lua
-- Daemonic runs autoload-*.lua files from there on injection.
--
-- Lets a developer (or an agent) READ the running client from outside the game:
--     WRITE   AAV2Agent/agent/cmd.lua      Lua to execute
--     READ    AAV2Agent/agent/out.txt      result / error
--     READ    AAV2Agent/agent/status.txt   heartbeat
--
-- Drive it with the existing host-side tool, pointed at the bridge's own folder
-- (NOT at the V1 AutoAzeroth install -- see the PATHS note below):
--     .\tools\agent.ps1 -Bot "C:\Users\BenRi\Desktop\Daemonic\AAV2Agent" -Status
--     .\tools\agent.ps1 -Bot "..." -Run 'return GetRealmName()'
--
-- === SCOPE: A DIAGNOSTIC, NOT A PORT =====================================
--
-- Owner, 2026-09-04: "build agent.lua and setup that pipeline for you to read
-- the game for daemonic only, nothing else needed on daemonic for now."
--
-- So this loads NO engine. AzerothAutoV2 does not boot on Daemonic -- see
-- adapters/daemonic/autoload-AutoAzerothV2.lua, which deliberately refuses and
-- still does. This file is entirely independent of it: no Host, no boot.lua,
-- no AA. It must never grow into the port. When Daemonic becomes a real target,
-- the engine's own aa/core/agent.lua takes over and this file is deleted.
--
-- === WHY IT IS ONE FILE ==================================================
--
-- An earlier revision split this into an autoload plus a required bridge file.
-- That added a load path that could be wrong (where does the bridge live under
-- Daemonic's base dir?) to solve nothing. Self-contained has no such failure.
--
-- === WHAT WAS MEASURED, AND WHAT WAS WRONG BEFORE ========================
--
-- Read from the WORKING V1 autoload on disk (Daemonic/autoload-AutoAzeroth.lua)
-- rather than assumed. Three assumptions in the first draft were wrong:
--
--   1. The API arrives on the `dmc` handle -- dmc.FileExists, dmc.ReadFile,
--      dmc.RequireFile, dmc.GetExeDirectory. NOT bare globals as on NilName.
--   2. Paths are RELATIVE TO THE EXE DIRECTORY. V1 calls
--      dmc.RequireFile("AutoAzeroth/daemonic_shim.lua", dmc). There is no
--      leading-slash "unlocker base dir" form here.
--   3. Injection can happen BEFORE the world exists, so C_Timer and the unit
--      APIs are not ready at load. V1 polls dmc.IsInWorld() first. Starting a
--      ticker immediately -- which the first draft did -- would have failed.
local dmc = ...

-- Bail if we were not injected by Daemonic. Same guard V1 uses: a plain nil
-- check is not enough, because the file can also be run by other tooling.
if (not dmc) or (not dmc.IsInWorld) then
    return
end

-- === PATHS ===============================================================
--
-- Exe-directory-relative, matching V1.
--
-- OWNS ITS OWN FOLDER, deliberately. The first version wrote under the V1
-- install's AutoAzeroth/agent -- and on 2026-09-04 that entire directory was
-- deleted out from under it (a Daemonic Setup run at 12:25 removed AutoAzeroth/,
-- autoload-AutoAzeroth.lua and aa_autologin.glue.lua). The bridge silently had
-- nowhere to write and no sentinel to read. A diagnostic tool must not depend on
-- an install it does not control.
--
-- The parent is created before the child: CreateDirectory is not assumed to be
-- mkdir -p, and after that deletion the parent genuinely did not exist.
local ROOT     = "AAV2Agent"
local DIR      = ROOT .. "/agent"
local CMD      = DIR .. "/cmd.lua"
local OUT      = DIR .. "/out.txt"
local STATUS   = DIR .. "/status.txt"
local SENTINEL = DIR .. "/ENABLED"
local KEEPALIVE = DIR .. "/KEEPALIVE"

local POLL_SECONDS = 1.0

local Bridge = { _enabled = false, _seq = 0 }

local function write(path, text)
    pcall(dmc.WriteFile, path, tostring(text), false)
end

-- === RENDERING RESULTS ===================================================
--
-- Byte-compatible with aa/core/agent.lua on purpose: tools/agent.ps1 parses
-- "RESULT n:", "RUNTIME ERROR:" and "COMPILE ERROR:", so drifting these strings
-- would break the tooling on this unlocker only -- the worst kind of break,
-- because it looks like the client is at fault.
--
-- No laundering pass here (the engine's AA.Unwrap does not exist without the
-- engine). tostring() on a SECRET value is safe; COMPARING one is what throws,
-- and nothing here compares. Every call is pcall'd regardless.
local function dump(v, depth)
    depth = depth or 0
    local t = type(v)
    if t == "table" and depth < 3 then
        local parts = {}
        local n = 0
        for k, val in pairs(v) do
            n = n + 1
            if n > 40 then parts[#parts + 1] = "  ..."; break end
            parts[#parts + 1] = string.format("  [%s] = %s",
                tostring(k), dump(val, depth + 1))
        end
        if #parts == 0 then return "{}" end
        return "{\n" .. table.concat(parts, "\n") .. "\n" .. string.rep(" ", depth * 2) .. "}"
    end
    local ok, s = pcall(tostring, v)
    return (ok and s) or "<unprintable>"
end

function Bridge:_execute(src)
    -- Capture print() so a command's output comes back with its result. The
    -- capturing print lives in the probe chunk's own env, never on the client's
    -- _G, so nothing of ours replaces a Blizzard function.
    local captured = {}
    local realPrint = print
    local function capturingPrint(...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
        captured[#captured + 1] = table.concat(parts, " ")
        pcall(realPrint, ...)
    end

    local chunk, compileErr = loadstring(src, "@agent")
    if chunk then
        -- dmc first, then _G, the same lookup Daemonic's own autoload example
        -- uses; `dmc` itself is exposed because it is a file-local here.
        local env = setmetatable({ print = capturingPrint, dmc = dmc }, {
            __index = function(_, k)
                local v = dmc[k]
                if v ~= nil then return v end
                return _G[k]
            end,
        })
        pcall(setfenv, chunk, env)
    end
    local lines = {}
    if not chunk then
        lines[#lines + 1] = "COMPILE ERROR: " .. tostring(compileErr)
    else
        local results = { pcall(chunk) }
        if not results[1] then
            lines[#lines + 1] = "RUNTIME ERROR: " .. tostring(results[2])
        else
            for i = 2, #results do
                lines[#lines + 1] = "RESULT " .. (i - 1) .. ": " .. dump(results[i])
            end
            if #results < 2 then lines[#lines + 1] = "OK (no return value)" end
        end
    end

    if #captured > 0 then
        lines[#lines + 1] = ""
        lines[#lines + 1] = "--- print output ---"
        for i = 1, #captured do lines[#lines + 1] = captured[i] end
    end
    return table.concat(lines, "\n")
end

-- Heartbeat. There is no engine here, so this reports what a standalone bridge
-- can actually know -- and says the engine is absent BY DESIGN, rather than
-- printing engine keys as nil and reading like something is broken.
function Bridge:_status()
    local lines = {}
    local function add(k, v) lines[#lines + 1] = string.format("%-18s %s", k, tostring(v)) end

    add("bridge", "daemonic-standalone")
    add("time", (pcall(date, "%H:%M:%S") and date("%H:%M:%S")) or "?")
    add("unlocker", "daemonic")
    add("seq", self._seq)
    add("keepalive", self._keepalive and "ON (ResetAfk every ~25s)" or "off")

    local inWorld = "?"
    pcall(function() inWorld = tostring(dmc.IsInWorld()) end)
    add("inWorld", inWorld)

    -- Useful identity without touching anything that can be SECRET.
    local realm, player = "?", "?"
    pcall(function() realm = tostring(GetRealmName()) end)
    pcall(function() player = tostring(UnitName("player")) end)
    add("realm", realm)
    add("player", player)

    -- If AzerothAutoV2 ever does boot here, say so rather than lying by omission.
    local ls = type(UIParent) == "table" and UIParent.layoutState or nil
    local aa = type(ls) == "table" and ls.engine or nil
    add("AA_present", type(aa) == "table")

    return table.concat(lines, "\n")
end

function Bridge:Poll()
    if not self._enabled then return end

    local exists = false
    pcall(function() exists = dmc.FileExists(CMD) and true or false end)
    if exists then
        local ok, src = pcall(dmc.ReadFile, CMD)
        -- Delete FIRST. A command that crashes the client must not re-run on
        -- every poll afterwards -- that turns one bad probe into a boot loop.
        pcall(dmc.DeleteFile, CMD)
        if ok and type(src) == "string" and src ~= "" then
            self._seq = self._seq + 1
            write(OUT, self:_execute(src))
        end
    end

    -- KEEPALIVE (dev only, opt-in): while AAV2Agent/agent/KEEPALIVE exists, reset the
    -- client's idle timer every ~25 s so an unattended dev client is neither flagged
    -- AFK nor kicked for inactivity. It lives HERE, not in the product adapter,
    -- because AA's own AFK kill switch exists to stop the bot when the account is
    -- flagged AFK and a product-wide reset would quietly defeat it. Delete the file
    -- to switch it off.
    local t = (pcall(GetTime) and GetTime()) or 0
    if t - (self._lastKeep or 0) >= 25 then
        self._lastKeep = t
        local keep = false
        pcall(function() keep = dmc.FileExists(KEEPALIVE) and true or false end)
        self._keepalive = keep
        if keep then pcall(dmc.ResetAfk) end
    end

    write(STATUS, self:_status())
end

function Bridge:Start()
    -- THE SENTINEL IS THE GATE. This executes arbitrary Lua at unlocker
    -- privilege, so it must never be reachable on a customer install: no
    -- AutoAzeroth/agent/ENABLED, no bridge, ever.
    local sentinel = false
    pcall(function() sentinel = dmc.FileExists(SENTINEL) and true or false end)
    if not sentinel then
        self._enabled = false
        return false
    end

    self._enabled = true
    -- Parent first. CreateDirectory is not assumed to behave like mkdir -p.
    pcall(dmc.CreateDirectory, ROOT)
    pcall(dmc.CreateDirectory, DIR)

    pcall(print, "|cffff4444[AA agent]|r Daemonic command bridge ACTIVE -- "
        .. "arbitrary Lua from " .. CMD .. " will be executed. Dev only.")

    if type(C_Timer) ~= "table" or type(C_Timer.NewTicker) ~= "function" then
        pcall(print, "|cffff4444[AA agent]|r no C_Timer.NewTicker -- cannot poll.")
        self._enabled = false
        return false
    end

    C_Timer.NewTicker(POLL_SECONDS, function()
        pcall(function() Bridge:Poll() end)
    end)

    -- Write one status immediately so `-Status` answers before the first tick
    -- instead of looking dead for a second.
    write(STATUS, self:_status())
    return true
end

-- Injection can occur before the world is ready, so C_Timer / CreateFrame /
-- unit APIs may not exist yet. Wait exactly as V1's autoload does.
local function waitInWorld()
    local ready = false
    pcall(function() ready = dmc.IsInWorld() and true or false end)
    if ready then
        Bridge:Start()
        return
    end
    -- GUARD C_Timer HERE TOO. This file's own header says injection can land
    -- before the world exists, and Bridge:Start() duly checks C_Timer before
    -- using NewTicker -- but this retry loop did not, so in exactly the scenario
    -- the header describes it would throw "attempt to index a nil value
    -- (global 'C_Timer')" instead of retrying. Caught in review 2026-09-05.
    --
    -- If C_Timer is genuinely absent there is nothing to retry WITH, so stop
    -- quietly rather than erroring: the bridge simply does not start, which is
    -- the same outcome as a missing sentinel and is safe.
    if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
        C_Timer.After(0.1, waitInWorld)
    end
end

waitInWorld()
return Bridge
