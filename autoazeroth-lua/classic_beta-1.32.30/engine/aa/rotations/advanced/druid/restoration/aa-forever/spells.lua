-- Restoration Druid (AA Forever) -- spells.lua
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
        AA.Log:Error("Rotation", "Restoration Druid (AA Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end

-- A rotation that cannot run is not offered a spell table (and so never loads its actor).
local okClass, class = pcall(function() return C.player and C.player.class end)
if okClass and type(class) == "string" and class ~= "DRUID" then return end

ns.spells = C.Spells({
    -- Healing Touch  5185@1 5186@8 5187@14 5188@20 5189@26 6778@32 8903@38 9758@44 9888@50 9889@56 25297@60
    healingTouch     = { "Healing Touch", { face = false } },
    -- Rejuvenation  774@4 1058@10 1430@16 2090@22 2091@28 3627@34 8910@40 9839@46 9840@52 9841@58 25299@60
    rejuvenation     = { "Rejuvenation", { face = false } },
    -- Regrowth  8936@12 8938@18 8939@24 8940@30 8941@36 9750@42 9856@48 9857@54 9858@60
    regrowth         = { "Regrowth", { face = false } },
    -- Tranquility  740@30 8918@40 9862@50 9863@60
    tranquility      = { "Tranquility", { face = false } },
    -- Wild Growth  408120@40 1238214@50 1238215@60
    wildGrowth       = { "Wild Growth", { face = false } },
    -- Innervate  29166@0
    innervate        = { "Innervate", { face = false } },
    -- Rebirth  20484@20 20739@30 20742@40 20747@50 20748@60
    rebirth          = { "Rebirth", { face = false } },
    -- Wrath  5176@1 5177@6 5178@14 5179@22 5180@30 6780@38 8905@46 9912@54
    wrath            = "Wrath",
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

-- Swiftmend 18562: the talent node's spell in aa/data/classic_beta/talent_builds.lua (checked against the
-- client's TraitDefinition) and aa/core/data/classic_beta/id_spell.lua SWIFTMEND. Not in class_spells.lua, so
-- it is bound by id. SINGLE-SOURCED for 'castable id'; Known()-gated.
ns.spells.swiftmend = C.Spell(18562, { face = false })

-- Nature's Swiftness 17116: the talent node's spell in talent_builds.lua and spell_data.lua (d=-1). Not in
-- class_spells.lua. NOTE id_spell.lua lists NATURES_SWIFTNESS = 16188 (a by-name mapping that looks like the
-- shaman spell); 17116 is the druid one. SINGLE-SOURCED; Known()-gated.
ns.spells.naturesSwiftness = C.Spell(17116, { face = false })

-- Aura ids read by actor.lua (procs). Never cast.
ns.ids = {
    clearcasting = 16870,   -- Clearcasting (Omen of Clarity proc), spell_data.lua d=15, client DB2
    naturesSwiftness = 17116,   -- Nature's Swiftness (aura = spell id, d=-1), spell_data.lua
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
        AA.Log:Warn("Rotation", "Restoration Druid (AA Forever): no rank chain on this build for %s, so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
