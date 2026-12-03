-- aa/systems/healer_profiles.lua -- per-spec healer facts for the arena band search.
--
-- WHY A TABLE: where a healer may stand depends on the spec. Heal ranges differ
-- by spell, only Discipline needs an enemy in range to heal (Atonement), and
-- every spec has its own way out of a CC chain. The band search
-- (arena healer positioning, spec 2026-10-26) asks this module instead of
-- hard-coding any of it.
--
-- RANGES: healRange / enemyRange are in yards. nil means UNMEASURED and callers
-- fall back to PROFILE_DEFAULT_RANGE (30), the shortest healer range, so an
-- ally is never put out of range by a guess. Nothing here is invented: a range
-- is either read from C_Spell.GetSpellInfo(id).maxRange on a character that
-- knows the spell, or it is nil.
--
-- SPELL IDS: every id is copied from the spec's own
-- aa/rotations/advanced/<class>/<spec>/aa-pvp/spells.lua (the test searches the
-- file for each ccEscapes id). A spec whose escapes cannot be sourced gets
-- ccEscapes = {} meaning "unknown -> none": the caller then has no dodge
-- button and simply does not dodge.
--
-- ccEscapes kinds: "phase" (leaves the fight), "immune" (immune or redirected),
-- "freedom" (breaks root/snare/stun), "ground" (movement that ignores a root;
-- unused today -- nothing confirmed), "form" (a shapeshift that breaks roots).
-- A kind is kept only where MD/retail/04-pvp/classes/<class>.md confirms it.
--
-- screamCapable: the spec owns Psychic Scream (8 yd fear), which makes a
-- melee-range ally a reason to hold position rather than to run.
local unlocker, AA = ...

local PROFILE_DEFAULT_RANGE = 30

local P = {}
P.PROFILE_DEFAULT_RANGE = PROFILE_DEFAULT_RANGE

local SPECS = {
    -- Discipline heals only through Atonement, which needs damage dealt: an
    -- enemy must be in Smite/Penance range (enemyRange), not just allies.
    [256] = {
        class = "PRIEST", name = "Discipline",
        healSpellId = 2061, -- Flash Heal (priest/discipline/aa-pvp/spells.lua)
        healRange = nil,    -- UNMEASURED (client not running 2026-10-27); measure at Task 7
        needsEnemyInRange = true,
        enemyRange = nil,   -- UNMEASURED (client not running 2026-10-27); measure at Task 7
        ccEscapes = {},     -- Fade is no CC escape; none sourced -> none
        screamCapable = true,
    },
    [257] = {
        class = "PRIEST", name = "Holy",
        healSpellId = 2061, -- Flash Heal (priest/holy/aa-pvp/spells.lua)
        healRange = nil,    -- UNMEASURED (client not running 2026-10-27); measure at Task 7
        needsEnemyInRange = false,
        ccEscapes = {},
        screamCapable = true,
    },
    [105] = {
        class = "DRUID", name = "Restoration",
        healSpellId = 8936, -- Regrowth: S.Regrowth = spell(sid.REGROWTH), id_spell.lua:343, druid.md:222
        healRange = nil,    -- UNMEASURED (client not running 2026-10-27); measure at Task 7
        needsEnemyInRange = false,
        -- Cat Form: druid.md:132 (id), druid.md:2115 (shifting breaks roots and snares)
        ccEscapes = { { id = 768, kind = "form" } },
        screamCapable = false,
    },
    [264] = {
        class = "SHAMAN", name = "Restoration",
        healSpellId = 61295, -- Riptide (shaman/restoration/aa-pvp/spells.lua)
        healRange = nil,     -- UNMEASURED (client not running 2026-10-27); measure at Task 7
        needsEnemyInRange = false,
        ccEscapes = {
            { id = 58875,  kind = "freedom" }, -- Spirit Walk: shaman.md:298 "break roots"
            { id = 204336, kind = "immune" },  -- Grounding Totem: shaman.md:313,1145 redirects single-target CC/spells
        },
        screamCapable = false,
    },
    [65] = {
        class = "PALADIN", name = "Holy",
        healSpellId = 19750, -- Flash of Light (paladin/holy/aa-pvp/spells.lua)
        healRange = nil,     -- UNMEASURED (client not running 2026-10-27); measure at Task 7
        needsEnemyInRange = false,
        ccEscapes = {
            { id = 642,  kind = "immune" },  -- Divine Shield: paladin.md:159 immunity / stun break
            { id = 1044, kind = "freedom" }, -- Blessing of Freedom: paladin.md:164 movement-impairment removal
        },
        screamCapable = false,
    },
    [270] = {
        class = "MONK", name = "Mistweaver",
        healSpellId = 116670, -- Vivify (monk/mistweaver/aa-pvp/spells.lua)
        healRange = nil,      -- UNMEASURED (client not running 2026-10-27); measure at Task 7
        needsEnemyInRange = false,
        ccEscapes = {
            { id = 116841, kind = "freedom" }, -- Tiger's Lust: root/snare break (monk.md:543)
            -- Roll is plain mobility in monk.md:172, not a confirmed root break -> dropped
        },
        screamCapable = false,
    },
    [1468] = {
        class = "EVOKER", name = "Preservation",
        healSpellId = 364343, -- Echo: S.Echo = spell(364343), evoker.md:439
        healRange = nil,      -- UNMEASURED (client not running 2026-10-27); measure at Task 7
        needsEnemyInRange = false,
        -- Hover is NOT a root break in 12.1 (only a floor at base speed, evoker.md:330);
        -- no other sourced escape -> none.
        ccEscapes = {},
        screamCapable = false,
    },
}
for specId, p in pairs(SPECS) do p.specId = specId end

function P:ForSpec(specId)
    return SPECS[specId]
end

-- The player's current healer profile, or nil (not a healer / spec unreadable).
-- Spec reads are launder-wrapped: under taint the id can arrive as a secret.
-- nil here means "unknown", never "not a healer" to a caller that cares.
function P:Current()
    if not (GetSpecialization and GetSpecializationInfo) then return nil end
    local okIdx, idx = pcall(GetSpecialization)
    if not okIdx then return nil end
    if issecretvalue and issecretvalue(idx) and secretunwrap then idx = secretunwrap(idx) end
    if type(idx) ~= "number" then return nil end
    local okInfo, id = pcall(GetSpecializationInfo, idx)
    if not okInfo then return nil end
    if issecretvalue and issecretvalue(id) and secretunwrap then id = secretunwrap(id) end
    if type(id) ~= "number" then return nil end
    return SPECS[id]
end

AA.HealerProfiles = P
return P
