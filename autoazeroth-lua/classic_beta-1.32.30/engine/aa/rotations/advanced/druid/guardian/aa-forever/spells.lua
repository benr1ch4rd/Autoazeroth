-- Feral Druid Tank (AA Forever) -- spells.lua
--
-- EVERY SPELL IS NAMED, NOT NUMBERED. On Classic an id is one RANK; AA.Classic resolves a name to the
-- best rank the SPELLBOOK confirms, re-resolved on every read, so a spell trained later simply starts
-- working (Spell:Known() gates each branch -- an untrained spell is a branch that does not fire).
--
-- Every name is an EXACT key of AA.ClassSpells.DRUID (aa/data/classic_beta/class_spells.lua); the rank
-- chain is quoted beside it as id@level. Nothing here comes from retail or from memory.
--
-- Not bound on purpose: the Season-of-Discovery rune spells that sit in the same table at BaseLevel 0
-- (Starsurge, Sunfire, Starfall, Berserk, Skull Bash, Nourish, Lifebloom, Survival Instincts ...) -- this
-- build does not hand them out and Method's Forever guides never mention them.
local unlocker, AA, ns = ...

local C = AA.Classic or (AA.Engine and AA.Engine.Classic)
if not C then
    if AA.Log then
        AA.Log:Error("Rotation", "Feral Druid Tank (AA Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end

-- A rotation that cannot run is not offered a spell table (and so never loads its actor).
local okClass, class = pcall(function() return C.player and C.player.class end)
if okClass and type(class) == "string" and class ~= "DRUID" then return end

ns.spells = C.Spells({
    -- Maul  6807@10 6808@18 6809@26 8972@34 9745@42 9880@50 9881@58
    maul             = "Maul",
    -- Primal Bite  407995@25 1238069@36 1238070@48 1238073@60
    primalBite       = "Primal Bite",
    -- Lacerate  414647@1 414644@42 1235826@50 1235827@58
    lacerate         = "Lacerate",
    -- Swipe  411128@0 779@16 780@24 769@34 9754@44 9908@54
    swipe            = "Swipe",
    -- Faerie Fire  770@18 778@30 9749@42 9907@54
    faerieFire       = "Faerie Fire",
    -- Growl  6795@10
    growl            = "Growl",
    -- Bash  5211@14 6798@30 8983@46
    bash             = "Bash",
    -- Feral Charge  1238122@20
    feralCharge      = "Feral Charge",
    -- Demoralizing Roar  99@10 1735@20 9490@32 9747@42 9898@52
    demoralizingRoar = { "Demoralizing Roar", { face = false } },
    -- Challenging Roar  5209@28
    challengingRoar  = { "Challenging Roar", { face = false } },
    -- Enrage  5229@12
    enrage           = { "Enrage", { face = false } },
    -- Barkskin  22812@44
    barkskin         = { "Barkskin", { face = false } },
    -- Frenzied Regeneration  22845@0 22842@36
    frenziedRegen    = { "Frenzied Regeneration", { face = false } },
    -- Mark of the Wild  1126@1 5232@10 6756@20 5234@30 8907@40 9884@50 9885@60
    markOfTheWild    = { "Mark of the Wild", { face = false } },
    -- Gift of the Wild  21849@50 21850@60
    giftOfTheWild    = { "Gift of the Wild", { face = false } },
    -- Thorns  467@6 782@14 1075@24 8914@34 9756@44 9910@54
    thorns           = { "Thorns", { face = false } },

    -- Forms are cast on the player; casting the form you are in CANCELS it.
    -- Bear Form  5487@10
    bearForm         = { "Bear Form", { face = false } },
    -- Dire Bear Form  9634@40
    direBearForm     = { "Dire Bear Form", { face = false } },
    -- Cat Form  768@20
    catForm          = { "Cat Form", { face = false } },
    -- Moonkin Form  24858@40
    moonkinForm      = { "Moonkin Form", { face = false } },
    -- Travel Form  783@30
    travelForm       = { "Travel Form", { face = false } },
})

-- Aura ids read by actor.lua (procs). Never cast.
ns.ids = {
}

-- Say once at load which names have no rank chain on this build, so a patch that renames a spell is a
-- visible log line and not a silently dead branch.
local CS = AA.ClassicSpells or (AA.Engine and AA.Engine.ClassicSpells)
if CS and CS.Ranks and AA.Log then
    local missing = {}
    for _, spell in pairs(ns.spells) do
        if not spell._fixedId then
            local ok, ch = pcall(CS.Ranks, CS, spell.name)
            if not ok or type(ch) ~= "table" or #ch == 0 then
                missing[#missing + 1] = tostring(spell.name)
            end
        end
    end
    if #missing > 0 then
        table.sort(missing)
        AA.Log:Warn("Rotation", "Feral Druid Tank (AA Forever): no rank chain on this build for %s, so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
