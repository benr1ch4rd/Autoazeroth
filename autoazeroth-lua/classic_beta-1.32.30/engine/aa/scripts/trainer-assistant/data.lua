-- aa/scripts/trainer-assistant/data.lua
--
-- Turns two generated tables into the three lists the panel draws.
--
--   aa/data/<flavour>/class_spells.lua   name -> { {level, spellId}, ... }
--   aa/data/<flavour>/trainer_costs.lua  spellId -> { lvl, cost }
--
-- === THE THREE LISTS ===================================================
--
--   READY      trained levels you have reached and do NOT know -- the
--              actionable list, and the reason the plugin exists. A levelling
--              character is routinely several ranks behind without noticing.
--   SOON       the next few levels, so a trip can be planned rather than
--              repeated.
--   KNOWN      counted, not listed. Useful as a total; useless as a wall.
--
-- === KNOWING IS ASKED OF THE CLIENT, NOT INFERRED ======================
--
-- IsPlayerSpell(id) is the authority on whether a rank is trained. Measured on
-- this build against a level 1 mage: Fireball rank 1 (133) true, Frost Armor
-- (168) true, Fireball rank 2 (143) false. That false is the control -- without
-- a known-negative the check proves nothing.
local Host, AA = ...

local TA = AA.TrainerAssistant
if not TA then return end

local Data = {}
TA.Data = Data

function Data:Init()
    self._inited = true
end

-- The player's class token, or nil when it cannot be read.
local function myClass()
    local c
    pcall(function() c = select(2, UnitClass("player")) end)
    if AA.Unwrap then c = AA.Unwrap(c) end
    if type(c) ~= "string" or c == "" then return nil end
    return (c:upper())
end

local function myLevel()
    local l
    pcall(function() l = UnitLevel("player") end)
    if AA.Unwrap then l = AA.Unwrap(l) end
    l = tonumber(l)
    if type(l) ~= "number" or l < 1 then return nil end
    return l
end

-- true / false / nil. nil means we could not ask -- and the caller must not
-- turn that into "not known", or every rank in the game shows as trainable.
local function known(spellId)
    if type(IsPlayerSpell) ~= "function" then return nil end
    local ok, v = pcall(IsPlayerSpell, spellId)
    if not ok then return nil end
    return v and true or false
end

function Data:Class() return myClass() end
function Data:Level() return myLevel() end

-- Is there any trainer data at all for this flavour?
function Data:Available()
    local cls = myClass()
    if not cls then return false end
    return (AA.ClassSpells and AA.ClassSpells[cls]) and true or false
end

-- Cost in copper for a spell id, or nil when we do not have one.
--
-- NEVER 0 AS A STAND-IN. The generator omits unpriced ranks rather than writing
-- a zero, and this keeps that promise: a zero here would render as "free".
function Data:Cost(spellId)
    local cls = myClass()
    local t = cls and AA.TrainerCosts and AA.TrainerCosts[cls]
    local row = t and t[spellId]
    if not row then return nil end
    local c = tonumber(row.cost)
    if not c or c <= 0 then return nil end
    return c
end

-- Build the lists. `soonWindow` is how many levels ahead SOON reaches.
--
-- Returns ready, soon, knownCount, unreadable
--   ready / soon  arrays of { name, rank, level, id, cost }
--   unreadable    true when IsPlayerSpell could not answer, so the panel can
--                 say "cannot tell" instead of drawing a confidently wrong list
function Data:Build(soonWindow)
    soonWindow = tonumber(soonWindow) or 10
    local cls, lvl = myClass(), myLevel()
    local ready, soon, knownCount, unreadable = {}, {}, 0, false
    if not (cls and lvl) then return ready, soon, knownCount, true end

    local spells = AA.ClassSpells and AA.ClassSpells[cls]
    if type(spells) ~= "table" then return ready, soon, knownCount, false end

    for name, ranks in pairs(spells) do
        if type(ranks) == "table" then
            for i = 1, #ranks do
                local pair = ranks[i]
                local at, id = pair[1], pair[2]
                -- Level 0 means "no level row in the DB2" (the generator emits 0
                -- rather than guessing), and a trainer entry at level 0 is not a
                -- thing a user can act on. Skip rather than show it at level 1.
                if type(at) == "number" and at >= 1 and type(id) == "number" then
                    local k = known(id)
                    if k == nil then
                        unreadable = true
                    elseif k then
                        knownCount = knownCount + 1
                    else
                        local row = {
                            name = name, rank = i, level = at,
                            id = id, cost = self:Cost(id),
                        }
                        if at <= lvl then
                            ready[#ready + 1] = row
                        elseif at <= lvl + soonWindow then
                            soon[#soon + 1] = row
                        end
                    end
                end
            end
        end
    end

    -- READY sorts by level DESCENDING: the highest rank you can train is the one
    -- worth the trip, and burying it under six low ranks of the same spell is
    -- how a list like this becomes noise.
    table.sort(ready, function(a, b)
        if a.level ~= b.level then return a.level > b.level end
        if a.name ~= b.name then return a.name < b.name end
        return a.rank > b.rank
    end)
    -- SOON sorts ASCENDING -- it is a schedule, so the next thing comes first.
    table.sort(soon, function(a, b)
        if a.level ~= b.level then return a.level < b.level end
        if a.name ~= b.name then return a.name < b.name end
        return a.rank < b.rank
    end)

    return ready, soon, knownCount, unreadable
end

-- Total copper for a list, plus how many rows had no price. Both matter: a
-- total that silently ignored unpriced rows would understate the trip.
function Data:Total(rows)
    local sum, missing = 0, 0
    for i = 1, #rows do
        local c = rows[i].cost
        if c then sum = sum + c else missing = missing + 1 end
    end
    return sum, missing
end

-- Copper -> "12|Tgold|t 34|Tsilver|t 56|Tcopper|t" using the real coin art.
--
-- Owner, 2026-09-23: "for pricing use the silver and bronze icons to show
-- value". GetCoinTextureString, which does exactly this on retail, IS NOT ON
-- THIS CLIENT -- measured, it is nil -- so the escape sequences are built here.
--
-- BY PATH, NOT BY FILE ID. The paths resolve on this build (verified:
-- UI-GoldIcon -> 237618, UI-SilverIcon -> 237620, UI-CopperIcon -> 237617) and
-- a path is what a |T...|t escape is specified to take, so it cannot be
-- mis-rendered as a literal number on a client that disagrees.
--
-- EMPTY UNITS ARE DROPPED, so 8 silver reads "8s" rather than "0g 8s 0c" --
-- three coins for a price that needs one is noise, not information.
local GOLD   = "|TInterface\\MoneyFrame\\UI-GoldIcon:12:12:2:0|t"
local SILVER = "|TInterface\\MoneyFrame\\UI-SilverIcon:12:12:2:0|t"
local COPPER = "|TInterface\\MoneyFrame\\UI-CopperIcon:12:12:2:0|t"

function Data:MoneyIcons(copper)
    copper = tonumber(copper)
    if not copper then return nil end
    local g = math.floor(copper / 10000)
    local sv = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local out = {}
    if g > 0 then out[#out + 1] = g .. GOLD end
    if sv > 0 then out[#out + 1] = sv .. SILVER end
    if c > 0 or #out == 0 then out[#out + 1] = c .. COPPER end
    return table.concat(out, " ")
end

-- Copper -> "12g 34s 56c", dropping empty leading units.
function Data:Money(copper)
    copper = tonumber(copper)
    if not copper then return nil end
    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100
    local out = {}
    if g > 0 then out[#out + 1] = g .. "g" end
    if s > 0 then out[#out + 1] = s .. "s" end
    if c > 0 or #out == 0 then out[#out + 1] = c .. "c" end
    return table.concat(out, " ")
end

-- What the player can actually afford right now, or nil when unreadable.
function Data:Money_Have()
    local m
    pcall(function() m = GetMoney and GetMoney() end)
    if AA.Unwrap then m = AA.Unwrap(m) end
    m = tonumber(m)
    return m
end

return Data
