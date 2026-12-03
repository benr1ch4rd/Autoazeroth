-- Feral Druid DPS (AA Forever) -- spells.lua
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
        AA.Log:Error("Rotation", "Feral Druid DPS (AA Forever) cannot load: AA.Classic is unavailable.")
    end
    return
end

-- A rotation that cannot run is not offered a spell table (and so never loads its actor).
local okClass, class = pcall(function() return C.player and C.player.class end)
if okClass and type(class) == "string" and class ~= "DRUID" then return end

ns.spells = C.Spells({
    -- Shred  5221@20 6800@30 8992@38 9829@46 9830@54
    shred            = "Shred",
    -- Claw  1082@20 3029@28 5201@38 9849@48 9850@58
    claw             = "Claw",
    -- Rake  1822@24 1823@34 1824@44 9904@54
    rake             = "Rake",
    -- Rip  1079@20 9492@28 9493@36 9752@44 9894@52 9896@60
    rip              = "Rip",
    -- Ferocious Bite  22568@32 22827@40 22828@48 22829@56 31018@60
    ferociousBite    = "Ferocious Bite",
    -- Faerie Fire  770@18 778@30 9749@42 9907@54
    faerieFire       = "Faerie Fire",
    -- Pounce  9005@36 9823@46 9827@56
    pounce           = "Pounce",
    -- Feral Charge  1238122@20
    feralCharge      = "Feral Charge",
    -- Cower  8998@28 9000@40 9892@52
    cower            = "Cower",
    -- Shifting Power  1322605@1
    shiftingPower    = { "Shifting Power", { face = false } },
    -- Tiger's Fury  417045@1 5217@24
    tigersFury       = { "Tiger's Fury", { face = false } },
    -- Prowl  5215@20 6783@40 9913@60
    prowl            = { "Prowl", { face = false } },
    -- Barkskin  22812@44
    barkskin         = { "Barkskin", { face = false } },
    -- Regrowth  8936@12 8938@18 8939@24 8940@30 8941@36 9750@42 9856@48 9857@54 9858@60
    regrowth         = { "Regrowth", { face = false } },
    -- Rejuvenation  774@4 1058@10 1430@16 2090@22 2091@28 3627@34 8910@40 9839@46 9840@52 9841@58 25299@60
    rejuvenation     = { "Rejuvenation", { face = false } },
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
    clearcasting = 16870,   -- Clearcasting (Omen of Clarity proc), spell_data.lua d=15, client DB2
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
        AA.Log:Warn("Rotation", "Feral Druid DPS (AA Forever): no rank chain on this build for %s, so those branches can never fire.", table.concat(missing, ", "))
    end
end

return ns.spells
