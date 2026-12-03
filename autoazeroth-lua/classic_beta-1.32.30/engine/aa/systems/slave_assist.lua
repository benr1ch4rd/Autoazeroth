-- aa/systems/slave_assist.lua
-- AA.SlaveAssist -- what a slave fights (spec section 3): the master's target
-- once the master is fighting it; otherwise whatever is fighting the master or
-- a slave near the master, nearest the master first. Never a pull of its own.
-- The rotation does the fighting; this only chooses.
local Host, AA = ...

local A = { name = "SlaveAssist" }
A.cfg = { DEFEND_YD = 10 }

local function ok(m) return type(m) == "table" and m.dead ~= true and m.attackable == true end

function A.Choose(master, mobs, party)
    if type(master) ~= "table" then return nil end
    if master.combat == true and ok(master.target) then return master.target end
    local best, bd
    for _, m in ipairs(mobs or {}) do
        if ok(m) and m.combat == true and type(m.x) == "number" and type(master.x) == "number" then
            local d = math.sqrt((m.x - master.x) ^ 2 + (m.y - master.y) ^ 2)
            local onUs = m.targetName ~= nil and party and party[m.targetName] == true
            if (onUs or d <= A.cfg.DEFEND_YD) and (not bd or d < bd) then best, bd = m, d end
        end
    end
    return best
end

function A:Init() end
AA.SlaveAssist = A
return A
