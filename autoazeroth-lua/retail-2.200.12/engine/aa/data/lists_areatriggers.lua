-- aa/data/lists_areatriggers.lua
-- AA-owned default data for the two "Area Triggers" lists (PvP + PvE): damaging
-- enemy ground AoE the movement system should step OUT of.
--
-- Keyed by SPELL ID -- the SpellID that owns the CREATE_AREATRIGGER effect
-- (SpellEffect.Effect = 179). For a persistent-area-aura / dynamic object it is
-- the cast SpellID. So e.g. Champion's Spear keys on 376081 (the areatrigger
-- spell), NOT the cast 376079.
--
-- HOW A LIVE TRIGGER IS MATCHED TO THIS KEY (corrected 2026-09-05): from the
-- trigger's GUID, not from trigger.id. getIdHelper (aa/ported/utils/objects.lua
-- :1334-1347) would return AreaTriggerSpell(ptr).spellID2, but AreaTriggerSpell
-- DOES NOT EXIST on this build (probed live 2026-09-05: type == nil), so it
-- falls through to ObjectID(ptr), which returns a VISUAL id -- 135842816 came
-- back for three different triggers. GUID field 6 is the
-- AreaTriggerCreateProperties id and aa/data/areatrigger_names.lua joins it to
-- the creating spell; OM:TriggerSpell(guid) does that lookup.
--
-- `radius` is in YARDS. Mined from build 68887 DB2 via tools/gen_ground_aoe.py:
-- some radii are the real DB2 SpellRadius, others tooltip/known values where the
-- client carries no radius (the damage itself is server-scripted, so the SET is
-- curated -- DB2 can't say which triggers hurt). A few (Volley, Meteor) carry no
-- client id and need an in-game AreaTriggerSpell().spellID2 capture to add.
--
-- PvP and PvE are SEPARATE lists seeded from the same set, so editing one profile
-- never touches the other -- exactly like Purge/Dispels/Interrupts.
local Host, AA = ...

AA.ListDefaults = AA.ListDefaults or {}

local areaTriggersDefault = {
    -- Areatrigger effects (key = areatrigger spellID2)
    [43265]  = { radius = 8  }, -- Death and Decay (Death Knight)
    [152280] = { radius = 8  }, -- Defile (Death Knight)
    [61882]  = { radius = 8  }, -- Earthquake (Shaman)
    [190356] = { radius = 12 }, -- Blizzard (Mage)
    [204596] = { radius = 8  }, -- Sigil of Flame (Demon Hunter)
    [204513] = { radius = 8  }, -- Sigil of Flame trigger (Demon Hunter)
    [452490] = { radius = 8  }, -- Sigil of Doom (Demon Hunter)
    [306830] = { radius = 8  }, -- Elysian Decree (Demon Hunter)
    [447445] = { radius = 15 }, -- Entropic Rift / Collapsing Void (Priest)
    [26573]  = { radius = 8  }, -- Consecration (Paladin)
    [382484] = { radius = 8  }, -- Consecration variant (Paladin)
    [84714]  = { radius = 15 }, -- Frozen Orb (Mage)
    [376081] = { radius = 5  }, -- Champion's Spear (Evoker)
    [369372] = { radius = 12 }, -- Firestorm (Evoker)
    [205470] = { radius = 8  }, -- Flame Patch (Mage)
    [255545] = { radius = 6  }, -- Poison Bomb (Rogue)
    [242208] = { radius = 6  }, -- Comet Storm (Mage)
    -- Persistent-area-aura / dynamic-object effects (key = cast SpellID)
    [5740]   = { radius = 8  }, -- Rain of Fire (Warlock)
}

-- Independent copies: the two Master profiles must be separate tables so PvP and
-- PvE never share edited state.
local function copyDefaults(src)
    local out = {}
    for id, e in pairs(src) do out[id] = { radius = e.radius } end
    return out
end

AA.ListDefaults.pvpAreaTriggers = copyDefaults(areaTriggersDefault)
AA.ListDefaults.pveAreaTriggers = copyDefaults(areaTriggersDefault)
