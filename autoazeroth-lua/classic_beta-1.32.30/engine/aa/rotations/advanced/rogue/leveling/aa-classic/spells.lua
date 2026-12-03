-- Rogue Levelling (Classic) -- spells.lua
--
-- Named, not numbered: on Classic an id is one RANK. AA.Classic resolves a name
-- to the best rank the SPELLBOOK confirms, re-resolved on every read, so
-- nothing here mentions a rank and nothing goes stale while levelling.
--
-- ALL SIXTEEN NAMES WERE VERIFIED under the ROGUE class mask in
-- aa/data/classic_beta/class_spells.lua before they were bound, with these
-- chains (id@level, the table's own {level, spellId} rows read back the other
-- way round). Re-verified in full 2026-09-27 when the stealth openers, Rupture,
-- Vanish and Pick Pocket were added:
--
--   Sinister Strike  1752@1 1757@6 1758@14 1759@22 1760@30 ...
--   Eviscerate       2098@1 6760@8 6761@16 6762@24 8623@32 ...
--   Slice and Dice   5171@10 6774@42
--   Gouge            1776@6 1777@18 8629@32 ...
--   Kick             1766@12 1767@26 1768@42 1769@58
--   Sprint           2983@10 8696@34 11305@58
--   Evasion          5277@8
--   Stealth          1784@1 1785@20 1786@40 1787@60
--   Ambush           8676@18 8724@26 8725@34 ...
--   Backstab         53@4 2589@12 2590@20 2591@28 ...
--   Expose Armor     8647@14 8649@26 8650@36 11197@46 11198@56
--   Garrote          703@14 8631@22 8632@30 8633@38 11289@46 11290@54
--   Rupture          1943@20 8639@28 8640@36 11273@44 11274@52 11275@60
--   Cheap Shot       1833@26                 -- ONE rank, no chain at all
--   Vanish           1856@22 1857@42
--   Pick Pocket      921@4
--
-- BLADE FLURRY (13877) AND RIPOSTE (14251) are bound BY ID below, not by name:
-- they have NO rank chain in class_spells.lua on this build, which is why they
-- were absent until the owner supplied the ids from the in-game tooltips.
--
-- NEITHER ARE THE POISONS, because they are ITEMS, not spells. Instant/Deadly/
-- Crippling/Mind-numbing/Wound Poison appear in class_spells.lua at BaseLevel 0
-- (an item teaches them) and are applied by using the item on a weapon slot.
-- actor.lua (POISONS) does that through the framework's item path (C.FindItem,
-- C.Item) with item ids from aa/data/classic_beta/item_names.lua, so nothing
-- needs binding here.
--
-- NOTE THE LEVEL GATES. Slice and Dice is 10, Kick is 12, Garrote 14, Ambush
-- 18, Rupture 20, Vanish 22 and Cheap Shot 26, so on a character below those
-- the rotation's branches for them are correctly dead -- Spell:Known() answers
-- false and Cast() refuses. That is not a bug to work around.
local unlocker, AA, ns = ...

-- A rotation is handed the ENGINE table as AA, so AA.Classic arrives via
-- LN.Classic (published in aa/core/engine_host.lua).
local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Rogue levelling cannot load: AA.Classic is unavailable, and this bundle "
            .. "needs the Classic rotation framework (aa/classic/framework.lua).")
    end
    return
end

ns.spells = C.Spells({
    sinisterStrike = "Sinister Strike",
    eviscerate     = "Eviscerate",
    slice          = "Slice and Dice",
    exposeArmor    = "Expose Armor",
    gouge          = "Gouge",
    kick           = "Kick",
    sprint         = "Sprint",
    evasion        = "Evasion",
    stealth        = "Stealth",
    ambush         = "Ambush",
    backstab       = "Backstab",
    -- Added with the opener and the second finisher, 2026-09-27.
    garrote        = "Garrote",
    rupture        = "Rupture",
    cheapShot      = "Cheap Shot",
    vanish         = "Vanish",
    pickPocket     = "Pick Pocket",
    -- Shank: restores 15 energy. A WoW Forever spell with no rank chain, so it is
    -- bound by its id (owner, 2026-11-06: spellID 1329283).
    shank          = 1329283,
    -- Riposte and Blade Flurry: also bound by id (owner, 2026-11-07), because
    -- neither has a rank chain on this build. Spells a rogue may not know yet --
    -- actor.lua gates both on Known().
    riposte        = 14251,
    bladeFlurry    = 13877,
})

-- Report any name with NO RANK CHAIN AT ALL -- a permanently dead branch, as
-- opposed to one merely gated behind a level the character has not reached.
-- All sixteen resolved when this file was last touched; this exists so a future
-- build that drops one says so instead of failing quietly.
--
-- CHEAP SHOT IS THE ONE TO WATCH HERE: a single rank at level 26 and no chain,
-- so if a build ever renames it this warning is the only thing that will say
-- so before the opener quietly stops firing.
local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
if CS and CS.Ranks and AA.Log then
    local missing = {}
    for key, spell in pairs(ns.spells) do
        -- A spell bound by id (Shank) has no chain to check.
        if not spell._fixedId then
            local ok, chain = pcall(CS.Ranks, CS, spell.name)
            if not ok or type(chain) ~= "table" or #chain == 0 then
                missing[#missing + 1] = tostring(spell.name)
            end
        end
    end
    if #missing > 0 then
        table.sort(missing)
        AA.Log:Warn("Rotation", "Rogue levelling: no rank chain on this build for %s, "
            .. "so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
