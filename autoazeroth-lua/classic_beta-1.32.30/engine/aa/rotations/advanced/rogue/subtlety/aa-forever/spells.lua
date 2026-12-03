-- Subtlety Rogue (Forever) -- spells.lua
--
-- Named, not numbered: on Classic an id is one RANK. AA.Classic resolves a name to the
-- best rank the SPELLBOOK confirms. Spells with no rank chain (talent spells and the
-- Forever-only ones) are bound by id and every one is gated on Known() in actor.lua,
-- so a wrong id is inert rather than wedging the rotation.
--
-- ID PROVENANCE (never invented). Name-bound rows were checked against
-- aa/data/classic_beta/class_spells.lua. Id-bound rows are annotated inline.
--
-- NOT BOUND, because the vendored data does not have them: Method names Blood Splatter,
-- Flash of Steel, Boot Knife, Composure etc. as TALENT effects (passives); none is cast.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Subtlety Rogue (Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end

ns.spells = C.Spells({
    -- class_spells.lua ROGUE 5171@10 6774@42
    slice = "Slice and Dice",
    -- class_spells.lua ROGUE 8647..11198
    exposeArmor = "Expose Armor",
    -- class_spells.lua ROGUE 2098..31016
    eviscerate = "Eviscerate",
    -- class_spells.lua ROGUE 1752..11294
    sinisterStrike = "Sinister Strike",
    -- class_spells.lua ROGUE 703@14..11290@54
    garrote = "Garrote",
    -- class_spells.lua ROGUE 8676@18..11269
    ambush = "Ambush",
    -- class_spells.lua ROGUE 1833@26, one rank
    cheapShot = "Cheap Shot",
    -- class_spells.lua ROGUE 1856@22 1857@42
    vanish = "Vanish",
    -- class_spells.lua ROGUE 1784@1..1787@60
    stealth = "Stealth",
    -- class_spells.lua ROGUE 1766@12..1769@58
    kick = "Kick",
    -- class_spells.lua ROGUE 1776@6..11286
    gouge = "Gouge",
    -- class_spells.lua ROGUE 408@30 8643@50
    kidneyShot = "Kidney Shot",
    -- class_spells.lua ROGUE 5277@8
    evasion = "Evasion",
    -- class_spells.lua ROGUE 2983@10..11305@58
    sprint = "Sprint",
    -- SINGLE-SOURCED: sibling bundle rogue/leveling/aa-classic/spells.lua (owner 2026-11-06); rank 2 is 1329549; actor pins the best KNOWN rank
    shank = 1329283,
    -- class_spells.lua ROGUE 53@4..25300@60
    backstab = "Backstab",
    -- class_spells.lua ROGUE 16511@30
    hemorrhage = "Hemorrhage",
    -- class_spells.lua ROGUE 1943@20..11275@60
    rupture = "Rupture",
    -- class_spells.lua ROGUE 14278@0
    ghostlyStrike = "Ghostly Strike",
    -- client scrape spells.json + spell_data.lua; Method talent node spell 14177
    coldBlood = 14177,
    -- client scrape spells.json + spell_data.lua (d=20); Method talent node spell 14183
    premeditation = 14183,
    -- client scrape spells.json (Preparation, id 14185); Method talent node spell 14185
    preparation = 14185,
    -- SINGLE-SOURCED: Method ForeverTalentsData node 110866 + aa/data/classic_beta/spell_data.lua (d=6). Not in class_spells.lua, no scrape row. Known()-gated
    deathMark = 1316709,
})

-- Report any NAME-bound spell with no rank chain at all (a permanently dead branch).
local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
if CS and CS.Ranks and AA.Log then
    local missing = {}
    for _, spell in pairs(ns.spells) do
        if not spell._fixedId then
            local ok, chain = pcall(CS.Ranks, CS, spell.name)
            if not ok or type(chain) ~= "table" or #chain == 0 then
                missing[#missing + 1] = tostring(spell.name)
            end
        end
    end
    if #missing > 0 then
        table.sort(missing)
        AA.Log:Warn("Rotation", "Subtlety Rogue (Forever): no rank chain on this build for %s, so those branches never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
