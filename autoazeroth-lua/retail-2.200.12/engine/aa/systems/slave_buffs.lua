-- aa/systems/slave_buffs.lua
-- AA.SlaveBuffs -- group buffs a slave can give, and who is missing one (spec
-- section 4). Out of combat, over a mana floor, one cast per tick, master first.
-- `level` on a rank is the lowest TARGET level that rank can be cast on (the
-- classic rule: a rank's level minus 10); a lower target gets a lower rank.
-- Spell ids are classic's (verified against the client before shipping: Task 8).
local Host, AA = ...

local B = { name = "SlaveBuffs" }
B.cfg = { MANA_FLOOR = 40 }

B.BUFFS = {
    PRIEST = { { name = "Power Word: Fortitude", ranks = {
        { id = 1243, level = 1 }, { id = 1244, level = 2 }, { id = 1245, level = 14 }, { id = 2791, level = 26 } } } },
    MAGE = { { name = "Arcane Intellect", ranks = {
        { id = 1459, level = 1 }, { id = 1460, level = 4 }, { id = 1461, level = 18 } } } },
    DRUID = { { name = "Mark of the Wild", ranks = {
        { id = 1126, level = 1 }, { id = 5232, level = 1 }, { id = 6756, level = 10 } } } },
    PALADIN = { { name = "Blessing of Might", ranks = {
        { id = 19740, level = 1 }, { id = 19834, level = 2 }, { id = 19835, level = 12 } } } },
}

function B.Pick(class, knows, people, inCombat, manaPct)
    if inCombat ~= false then return nil end
    if type(manaPct) ~= "number" or manaPct < B.cfg.MANA_FLOOR then return nil end
    local list = B.BUFFS[class]
    if not list or type(knows) ~= "function" then return nil end
    for _, who in ipairs(people or {}) do
        if type(who.auras) == "table" and type(who.level) == "number" then
            for _, buff in ipairs(list) do
                if not who.auras[buff.name] then
                    local pick
                    for _, r in ipairs(buff.ranks) do
                        if knows(r.id) and who.level >= r.level then pick = r end
                    end
                    if pick then return { unit = who.unit, spellId = pick.id, name = buff.name } end
                end
            end
        end
    end
    return nil
end

function B:Init() end
AA.SlaveBuffs = B
return B
