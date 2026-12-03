-- aa/systems/dispel_rules.lua
-- AA.DispelRules -- per-debuff dispel conditions, set on a list row.
--
-- The engine already checks a per-spell condition before it dispels: the
-- spellID -> predicate(friend) registry at the top of aa/ported/aura/dispel.lua,
-- read by both dispel paths. Those are vendored and in code. This lets a list row
-- add to them. A profile is JSON, so a row stores two numbers, not a function:
--
--   belowHp    dispel only while the friend is under this health %
--   minStacks  dispel only at this many stacks or more
--
-- A row with neither installs nothing. A condition never replaces a built-in
-- check: both must pass, and taking the condition off the row restores the
-- built-in itself.
--
-- A value that cannot be read does not refuse. Nil is "do not know", and a dispel
-- held back on a guess leaves a friend in the debuff.
--
-- Rows are read once per edit, not per unit, because this runs in the dispel scan.
local Host, AA = ...

local Rules = {}

Rules.VARS = { "pve_dispels", "pvp_dispels" }

Rules._byVar = {}       -- [var][spellId] = row
Rules._wrapped = {}     -- [spellId] = the wrapper we installed
Rules._builtin = {}     -- [spellId] = what the registry held before it

-- False only when the read worked and the answer is no.
local function holds(fn)
    local ok, res = pcall(fn)
    return not (ok and res == false)
end

function Rules.HasCondition(row)
    return type(row) == "table"
        and (type(row.belowHp) == "number" or type(row.minStacks) == "number")
end

function Rules.Allows(row, friend, spellId)
    if type(row) ~= "table" then return true end
    local belowHp, minStacks = row.belowHp, row.minStacks
    if type(belowHp) == "number" then
        local pass = holds(function()
            local hp = friend.hpa
            if type(hp) ~= "number" then return nil end
            return hp < belowHp
        end)
        if not pass then return false end
    end
    if type(minStacks) == "number" then
        local pass = holds(function()
            local n = friend.debuffStacks(spellId)
            if type(n) ~= "number" then return nil end
            return n >= minStacks
        end)
        if not pass then return false end
    end
    return true
end

local function activeVar()
    local E = AA.Engine
    return (E and E.pvp) and "pvp_dispels" or "pve_dispels"
end

local function wrapperFor(id)
    return function(friend)
        local builtin = Rules._builtin[id]
        if builtin and not builtin(friend) then return false end
        local rows = Rules._byVar[activeVar()]
        return Rules.Allows(rows and rows[id], friend, id)
    end
end

local function readRows()
    local need = {}
    for _, var in ipairs(Rules.VARS) do
        local rows = {}
        for id, row in pairs(AA.Lists:Entries(var)) do
            local n = tonumber(id)
            if n and Rules.HasCondition(row) then
                rows[n] = row
                need[n] = true
            end
        end
        Rules._byVar[var] = rows
    end
    return need
end

-- Bring the engine's registry in line with the lists. False while the engine
-- has not published it yet; AA_ENGINE_LOADED comes back for it.
function Rules:Rebuild()
    if not AA.Lists then return false end
    local need = readRows()
    local E = AA.Engine
    local registry = E and E.dispelConditions
    if type(registry) ~= "table" then return false end

    for id, wrapper in pairs(self._wrapped) do
        if not need[id] then
            if registry[id] == wrapper then registry[id] = self._builtin[id] end
            self._wrapped[id], self._builtin[id] = nil, nil
        end
    end
    for id in pairs(need) do
        if not self._wrapped[id] then
            self._builtin[id] = registry[id]
            self._wrapped[id] = wrapperFor(id)
            registry[id] = self._wrapped[id]
        end
    end
    return true
end

AA.DispelRules = Rules

if AA.Events and AA.Events.On then
    AA.Events:On("AA_ENGINE_LOADED", function() Rules:Rebuild() end)
    AA.Events:On("LIST_CHANGED", function(var)
        -- Lists:GetList caches per profile and nothing else clears it, so a row
        -- saved in the panel did not reach the engine until a reload.
        if AA.Lists and var then AA.Lists:InvalidateIndex(var) end
        for _, v in ipairs(Rules.VARS) do
            if v == var then Rules:Rebuild(); break end
        end
    end)
end

return Rules
