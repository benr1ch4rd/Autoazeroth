-- aa/systems/player_dwell.lua -- AA.PlayerDwell: has another player stood
-- near us for N seconds?
--
-- Lifted from aa/systems/fishing_rare.lua (playersNear + _dwell, 2026-10-18)
-- for Grinding v1 (spec D5, "Dwell"). fishing_rare keeps its own copy: it is
-- retail-only and shipped, and the spec forbids touching it.
--
-- Seen() is PURE (memory, near, now, secs) so the test drives it with a fake
-- clock; Near() is the one client read.
local Host, AA = ...

local D = {}
if type(AA) == "table" then AA.PlayerDwell = D end

-- `memory` is { [key] = first seen }, owned by the caller. `near` is
-- { [key] = yd } or nil. A player who leaves is forgotten, so coming back
-- restarts their clock. nil `near` (could not read the players) answers false
-- and leaves the memory alone: a nil is a question, not "everyone left".
function D.Seen(memory, near, now, secs)
    if type(memory) ~= "table" or type(near) ~= "table" then return false end
    now, secs = tonumber(now), tonumber(secs) or 60
    if not now then return false end
    for key in pairs(memory) do if near[key] == nil then memory[key] = nil end end
    local dwell = false
    for key in pairs(near) do
        if not memory[key] then memory[key] = now
        elseif now - memory[key] >= secs then dwell = true end
    end
    return dwell
end

-- Other players (the OM bucket excludes us) within `range` yd of p =
-- {x,y,z}, keyed by GUID STRING (laundered: a WoW return is never a table
-- key), or nil when the player list is unreadable.
--
-- `classify` (optional, fn(entry) -> "threat" | "clear" | nil; AA.TargetPlayers.PvpThreat
-- for the flagged-player response): only "threat" players are listed; a nil answer is
-- COUNTED as unknown (2nd return) -- a question, never "nobody". The 3rd return maps each
-- listed key to its OM entry.
function D.Near(p, range, classify)
    local list = AA.ObjectManager and AA.ObjectManager.players
    if type(list) ~= "table" or type(p) ~= "table" then return nil end
    range = tonumber(range) or 40
    local out, unknown, entries = {}, 0, {}
    for _, e in ipairs(list) do
        local ptr = (type(e) == "table") and (e.pointer or e.object) or e
        local ok, x, y, z = pcall(Host.ObjectPosition, ptr)
        if ok and AA.UnwrapNum then x, y, z = AA.UnwrapNum(x), AA.UnwrapNum(y), AA.UnwrapNum(z) end
        if ok and type(x) == "number" and type(y) == "number" and tonumber(p.x) and tonumber(p.y) then
            local dz = (type(z) == "number" and tonumber(p.z)) and (z - p.z) or 0
            local d = ((x - p.x) ^ 2 + (y - p.y) ^ 2 + dz * dz) ^ 0.5
            if d <= range then
                local kind = "threat"
                if type(classify) == "function" then
                    local okC, k = pcall(classify, e)
                    kind = okC and k or nil
                end
                if kind == "threat" then
                    local key
                    pcall(function()
                        local g = Host.ObjectGUID(ptr)
                        if AA.Unwrap then g = AA.Unwrap(g) end
                        if type(g) == "string" and g ~= "" then key = g end
                    end)
                    key = key or tostring(ptr)
                    out[key] = d
                    entries[key] = e
                elseif kind == nil then
                    unknown = unknown + 1
                end
            end
        end
    end
    return out, unknown, entries
end

return D
