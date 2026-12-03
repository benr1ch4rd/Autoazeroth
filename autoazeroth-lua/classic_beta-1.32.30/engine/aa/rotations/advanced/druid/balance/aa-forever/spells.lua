-- Balance Druid (AA Forever) -- spells.lua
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
        AA.Log:Error("Rotation", "Balance Druid (AA Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end

-- A rotation that cannot run is not offered a spell table (and so never loads its actor).
local okClass, class = pcall(function() return C.player and C.player.class end)
if okClass and type(class) == "string" and class ~= "DRUID" then return end

ns.spells = C.Spells({
    -- Wrath  5176@1 5177@6 5178@14 5179@22 5180@30 6780@38 8905@46 9912@54
    wrath            = "Wrath",
    -- Starfire  2912@20 8949@26 8950@34 8951@42 9875@50 9876@58 25298@60
    starfire         = "Starfire",
    -- Moonfire  8921@4 8924@10 8925@16 8926@22 8927@28 8928@34 8929@40 9833@46 9834@52 9835@58
    moonfire         = "Moonfire",
    -- Insect Swarm  5570@20 24974@30 24975@40 24976@50 24977@60
    insectSwarm      = "Insect Swarm",
    -- Hurricane  16914@40 17401@50 17402@60
    hurricane        = "Hurricane",
    -- Faerie Fire  770@18 778@30 9749@42 9907@54
    faerieFire       = "Faerie Fire",
    -- Entangling Roots  339@8 1062@18 5195@28 5196@38 9852@48 9853@58
    entanglingRoots  = "Entangling Roots",
    -- Innervate  29166@0
    innervate        = { "Innervate", { face = false } },
    -- Barkskin  22812@44
    barkskin         = { "Barkskin", { face = false } },
    -- Regrowth  8936@12 8938@18 8939@24 8940@30 8941@36 9750@42 9856@48 9857@54 9858@60
    regrowth         = { "Regrowth", { face = false } },
    -- Rejuvenation  774@4 1058@10 1430@16 2090@22 2091@28 3627@34 8910@40 9839@46 9840@52 9841@58 25299@60
    rejuvenation     = { "Rejuvenation", { face = false } },
    -- Nature's Grasp  16689@10 16810@18 16811@28 16812@38 16813@48 17329@58
    naturesGrasp     = { "Nature's Grasp", { face = false } },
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

-- Elune's Light 1259799: client spell data (aa/data/classic_beta/spell_data.lua, d=15). SINGLE-SOURCED. It may be
-- the aura rather than the castable spell; if so Known() is false and the branch is simply inert.
ns.spells.eluneLight = C.Spell(1259799, { face = false })

-- Aura ids read by actor.lua (procs). Never cast.
ns.ids = {
    clearcasting = 16870,   -- Clearcasting (the Omen of Clarity proc), aa/data/classic_beta/spell_data.lua d=15, client DB2
    eclipse = 408255,   -- Eclipse proc aura, spell_data.lua d=15 druid family. SINGLE-SOURCED: the talent is 408248, the aura is inferred to be 408255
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
        AA.Log:Warn("Rotation", "Balance Druid (AA Forever): no rank chain on this build for %s, so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
