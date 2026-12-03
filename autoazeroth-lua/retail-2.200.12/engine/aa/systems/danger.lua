-- aa/systems/danger.lua -- AA.Danger: ONE answer to "what is this ground
-- effect", with the PROVENANCE of every number attached.
--
-- === WHY THIS EXISTS =====================================================
--
-- Owner, 2026-09-05: "we need the name, the location, the size radius, the
-- damage value per tick, the length of time it lasts, GUID for friend or foe
-- creator, and if it's a frontal cone or a circle ... We need to get all this
-- info then add it into our Lists".
--
-- Four separate sources already held pieces of that answer and nothing joined
-- them:
--   * aa/data/areatrigger_names.lua    CreateProperties id -> { name, spellId }
--   * aa/data/areatrigger_shapes.lua   spellId -> geometry (14,667 rows, of
--                                      which only 2,246 carry a radius)
--   * aa/data/areatrigger_effects.lua  spellId -> damage/timing (14,823 rows)
--   * aa/data/danger_geometry.lua      CURATED geometry WE measured (empty)
--   * aa/data/danger_geometry_evade.lua THIRD-PARTY geometry, 68 areatrigger
--                                      rows, 21 of them flagged measured by
--                                      THEM. Ranked, never merged: see the
--                                      GEOMETRY PRECEDENCE CHAIN below.
--   * aa/data/danger_abilities_3p.lua  THIRD-PARTY ability NAMES with no
--                                      geometry at all -- their "pending" list,
--                                      49 CAST ids. It exists because
--                                      aa/data/areatriggers_pve_catalog.lua is
--                                      generated from the Dungeon Journal and
--                                      the journal has no TRASH in it. Read via
--                                      Danger.AbilityInfo; it can never reach
--                                      GeometryRadius or GeometryShape.
--   * aa/data/lists_areatriggers.lua   the CURATED, user-editable avoid set
-- plus the LIVE object, which is the only thing that can ever know WHERE a
-- trigger is and WHO made it.
--
-- === THE DESIGN THIS IMPLEMENTS (settled before this file was written) ====
--
--   * THE LIST STAYS CURATED AND EDITABLE, ~20 rows. It answers "do we avoid
--     this, and with what override". It does NOT grow to 13,282 rows: DB2
--     cannot say which triggers HURT (see the header of
--     aa/data/areatrigger_effects.lua), so the SET is a human decision.
--   * THE GENERATED TABLES ANSWER "WHAT IS IT" and auto-populate each row, so
--     nobody hand-maintains facts DB2 already knows.
--   * A USER-TYPED VALUE ALWAYS WINS. A blank falls back to the data.
--   * POSITION AND CREATOR ARE PER-INSTANCE. They come from the live object and
--     from nothing else. There is no table that can hold them.
--
-- === WHY EVERY VALUE CARRIES ITS SOURCE ==================================
--
-- `Profile().source` is a map field -> "user" | "data" | "live" | "assumed",
-- and it is NOT optional. This session was repeatedly burned by values whose
-- provenance was invisible -- a radius that looked authoritative and was a
-- hard-coded 8, a name that looked deterministic and was a 2.5s correlation
-- guess (aa/systems/object_manager.lua:1190, LEARNED_MARK). A caller and a
-- human must both be able to see whether a number was typed by the user,
-- derived from DB2, or read off the live object this instant.
--
--   "user"    -- it came from the curated list row. `listProfile` names which
--                profile, and `listMaster` says whether that row is an
--                AA-shipped default or something the user actually typed.
--   "data"    -- a generated DB2 table.
--   "curated" -- aa/data/danger_geometry.lua: WE measured it, in game.
--   "3p-name" -- the NAME came from the third-party set, and only ever from
--                the one table of theirs keyed the way a live areatrigger
--                reports itself. Separate from "3p" because "unmeasured" is a
--                claim about a number and says nothing about a name.
--   "3p-measured" / "3p"
--             -- a THIRD-PARTY set (aa/data/danger_geometry_evade.lua). The
--                suffix is THEIR claim about THEIR number; we have not
--                re-measured one of them. Never printed as plain "game data"
--                -- a borrowed radius must always look borrowed, and where
--                they wrote a caveat it rides along as `radiusNote`.
--   "live"    -- read off the live object, valid only for this instance.
--   "live-measured"
--             -- read off live objects at an offset that had to REPRODUCE
--                radii we already trusted before it was believed, then stored
--                with its sample count and its spread. Not per-instance: it is
--                a fact about the spell, learned from instances of it. See
--                LIVE RADIUS AUTO-MEASUREMENT.
--   "assumed" -- WE FILLED IT IN. Currently only `shape`, which defaults to
--                "circle" when no geometry table names one.
--
-- === NEVER SUBSTITUTE ZERO ===============================================
--
-- EVERY FIELD IS OPTIONAL AND ABSENT MEANS UNKNOWN. A 0 radius or a 0 duration
-- reads as "harmless" and someone stands in it. A prior agent shipped exactly
-- that this session: 4,461 never-expiring zones emitted as dur=0, caught on
-- review. Nothing in this file writes a placeholder number.
--
-- `dur == -1` MEANS NEVER EXPIRES. It is the client's own sentinel and it is
-- carried verbatim (4,845 of 14,823 effect rows, counted 2026-09-06 from
-- aa/data/areatrigger_effects.lua). It must never be read as "expired", as
-- "unknown", or compared numerically -- `dur < 5` is TRUE for -1 and that
-- would rank an eternal zone as the most fleeting thing on the field. Use
-- Danger.IsPermanent(dur) and Danger.DurationText(dur).
--
-- === HONESTY ABOUT THE DAMAGE NUMBERS ====================================
--
-- Repeated here because this file is what hands them to the UI:
--   * `dmg`/`hit` are PRE-SCALING BASE POINTS out of DB2, not HP. They rank
--     severity; they do NOT predict whether a hit kills. No health-threshold
--     logic may be built on them.
--   * They are NOT COMPARABLE ACROSS EXPANSIONS. Measured median base value:
--     134 for Legion-era spells, 16 for Midnight-era. A naive descending sort
--     puts old trash content on top -- 231628 Horn of the Frostwyrm shows
--     2,030,000 and is real DB2 data.
--   * Only 1,834 of 14,823 rows (12.4%) carry ANY damage amount, because the
--     "on enter, cast spell X" action rows are server-side and in no client
--     table. Most profiles will carry duration and school and nothing else.
--   * `harmful = false` is NEVER emitted by the data. Absent means UNKNOWN,
--     which means POSSIBLY DANGEROUS. The only false this file can produce is
--     a user's own explicit "Damages us: no".
--
-- === THIS IS NOT A HOT PATH ==============================================
--
-- Profile() allocates a table (several, on the live path -- the pcall'd reads
-- use closures). It is for the UI, for diagnostics and for occasional queries.
-- aa/systems/bot_move.lua keeps its own cached ~7Hz sweep and is deliberately
-- NOT rewritten onto this: that loop is O(objects) per scan and was profiled
-- for closure churn on 2026-09-03. Do not call Profile() per object per frame.
local Host, AA = ...

local Danger = {}
AA.Danger = Danger

-- The client's own "no fixed duration" sentinel. See the block above.
local NEVER = -1
Danger.NEVER_EXPIRES = NEVER

-- Explicit and commented, because `dur == -1` read as a number is a trap.
function Danger.IsPermanent(dur)
    return dur == NEVER
end

-- === list vars ===========================================================
--
-- PvP and PvE are SEPARATE profiles on purpose -- editing one must never touch
-- the other (aa/data/lists_areatriggers.lua header) -- so the CONTEXT picks
-- which one is authoritative. Same rule and same var names as
-- aa/systems/bot_move.lua:1734 (aoeTriggerList); if these two ever disagree the
-- panel would show a radius the bot is not using.
Danger.LIST_PVP = "pvp_area_triggers"
Danger.LIST_PVE = "pve_area_triggers"

function Danger:ListVar()
    local kind
    pcall(function() local _, k = IsInInstance(); kind = k end)
    if kind == "arena" or kind == "pvp" then return self.LIST_PVP end
    return self.LIST_PVE
end

-- The curated row for a spell id, or nil.
--
-- BOTH KEY TYPES ARE TRIED, and that is not defensive noise: the shipped
-- defaults use NUMERIC keys ([84714] = {...}) while a saved user profile uses
-- STRINGS ("84714"), because only strings survive a JSON round-trip as a map.
-- aa/ui/lists_widget.lua:88 carries the same warning.
function Danger:Entry(spellId, var)
    spellId = tonumber(spellId)
    if not spellId then return nil end
    local L = AA.Lists
    if not (L and L.Entries) then return nil end
    var = var or self:ListVar()
    local t
    pcall(function() t = L:Entries(var) end)
    if type(t) ~= "table" then return nil end
    local e = t[spellId]
    if type(e) ~= "table" then e = t[tostring(spellId)] end
    if type(e) ~= "table" then return nil end
    return e
end

-- === generated data ======================================================

local function effectsRow(spellId)
    local t = AA.AreaTriggerEffects
    if type(t) ~= "table" or not spellId then return nil end
    local r = t[spellId]
    return (type(r) == "table") and r or nil
end

-- ---------------------------------------------------------------------------
-- DESCRIPTION-DERIVED AMOUNTS
--
-- WHY THIS EXISTS. Owner, 2026-09-05: "Can we not read the description to get
-- damage values? That makes more sense lol". He is right, and the vendored
-- engine already does it -- parseSpellDescriptionNumbers, aa/ported/utils/
-- Spell.lua:399-424, which pulls GetSpellDescription, strips commas, collects
-- every number and returns the largest. This is the same technique, and it is
-- STRICTLY BETTER than the DB2 base points for our purpose:
--
--   * The client RESOLVES the $-variables. areatrigger_effects.lua carries a
--     raw EffectBasePointsF and only 1,834 of 14,823 entries (12.4%) have one at
--     all, because the "on enter, cast spell X" rows are server-side. A
--     description is text the client has already assembled.
--   * It closes the holes DB2 could not. Consecration 26573 writes its damage
--     as the description variable ${$<dmg>*1.05}, which names no spell, so the
--     generator could derive nothing -- not even `harmful`. The client prints a
--     number.
--   * The numbers are SCALED, not pre-scaling base points.
--
-- FOUR LIMITS, none of which are hidden from the caller:
--   1. Scaled to the PLAYER reading it. An enemy mage's Frozen Orb renders with
--      our context, not theirs. Fine for ranking, wrong for prediction.
--   2. LOCALE-DEPENDENT. The school/`damage` keyword match below is enUS. On
--      another locale it falls through to the vendored largest-number rule,
--      which is language-free but blunter.
--   3. The largest number in a tooltip is often NOT damage -- it can be a
--      duration, a cooldown, a percentage or a radius. That is why a keyword
--      hit is reported as confidence "kw" and the bare maximum as "max", and
--      why Profile() tags the source differently for each.
--   4. RUNTIME ONLY. GetSpellDescription needs the client, so this can never be
--      baked into a generated table; it is resolved live and cached.
--
-- Never call this per object per frame -- see the header note about bot_move's
-- own sweep. Profile() is a UI/inspection path.
-- ---------------------------------------------------------------------------
local descCache = {}
local descCacheN = 0
local DESC_CACHE_MAX = 400

-- enUS damage-school words. A number is taken as an amount when "damage" or a
-- school word follows it within DESC_LOOKAHEAD tokens ("inflicting 1,234 Fire
-- damage every 1 sec" -> 1234, not the 1 from "1 sec").
local DESC_KEYWORDS = {
    damage = true, fire = true, frost = true, shadow = true, nature = true,
    arcane = true, holy = true, physical = true, chaos = true,
}
local DESC_LOOKAHEAD = 3

local function descriptionAmount(spellId)
    if not spellId then return nil end
    local hit = descCache[spellId]
    if hit ~= nil then
        if hit == false then return nil end
        return hit.amt, hit.conf
    end

    local get = AA.Engine and AA.Engine.dep and AA.Engine.dep.GetSpellDescription
    if not get then
        get = C_Spell and C_Spell.GetSpellDescription
    end
    if type(get) ~= "function" then return nil end

    -- The read AND every comparison on it stay inside one pcall: a tainted
    -- value is safe to read and throws when touched (MEMORY:
    -- midnight-secret-value-taint).
    local ok, amt, conf = pcall(function()
        local desc = get(spellId)
        if type(desc) ~= "string" or desc == "" then return nil end

        local tokens = {}
        for tok in desc:gmatch("%S+") do tokens[#tokens + 1] = tok end

        local best, bestKw = nil, nil
        for i = 1, #tokens do
            local n = tonumber((tokens[i]:gsub(",", ""):gsub("[^%d%.%-]", "")))
            if n and n > 0 then
                if not best or n > best then best = n end
                for j = i + 1, math.min(i + DESC_LOOKAHEAD, #tokens) do
                    local w = tokens[j]:lower():gsub("[^%a]", "")
                    if DESC_KEYWORDS[w] then
                        if not bestKw or n > bestKw then bestKw = n end
                        break
                    end
                end
            end
        end
        if bestKw then return bestKw, "kw" end
        if best then return best, "max" end
        return nil
    end)

    if not ok or not amt then
        if descCacheN < DESC_CACHE_MAX then
            descCache[spellId], descCacheN = false, descCacheN + 1
        end
        return nil
    end

    if descCacheN >= DESC_CACHE_MAX then
        descCache, descCacheN = {}, 0
    end
    descCache[spellId] = { amt = amt, conf = conf }
    descCacheN = descCacheN + 1
    return amt, conf
end

-- Exposed so the Lists UI can show the number and its confidence, and so a
-- probe can dump it without going through a full Profile().
function Danger.DescriptionAmount(spellId)
    return descriptionAmount(spellId)
end

-- ---------------------------------------------------------------------------
-- DESCRIPTION-DERIVED CLASS -- the three things DB2 cannot say
-- ---------------------------------------------------------------------------
--
-- WHY THIS EXISTS. tools/gen_areatrigger_effects.py searched every client
-- table for an "arms and waits" marker -- areatriggercreateproperties,
-- areatriggeractionset, spellcategories, spelllabel, every SPELL_ATTR bit --
-- and correctly found nothing, because the trap's action rows are server-side.
-- Then the owner read the LIVE client, 2026-09-06, and the signal was sitting
-- in plain English all along:
--
--   207684 Sigil of Misery "Place a Sigil of Misery at the target location
--                           THAT ACTIVATES AFTER 2 SEC."          -> trap
--   1223412 Soul Fragment  "WALKING INTO the soul or casting Reap
--                           will COLLECT it"                      -> pickup
--   212182 Smoke Bomb      "Enemies are UNABLE TO TARGET into or
--                           out of the smoke cloud."              -> notarget
--   1543 Flare             "EXPOSES ALL HIDDEN AND INVISIBLE
--                           enemies within the targeted area"     -> vision
--
-- Columns were the wrong source; the sentence is the right one.
--
-- WHAT THIS PATH IS AND IS NOT ALLOWED TO SAY
--   IT MAY SAY: trap, pickup, notarget, vision -- behaviour, no numbers.
--   IT MAY NOT SAY: damage, or anything with an amount. That mistake is
--     already on the record: 452544 Fatebound Coin's description resolves to
--     the whole Hand of Fate talent, which quotes the Tails DAMAGE spell, and
--     letting text claim damage would have tagged a friendly coin as a hazard.
--     Damage keeps its own measured pipeline (descriptionAmount above, and
--     dmg/hit/ref in the generated table).
--   IT MAY NOT SAY cc / root / snare / silence: DB2 gives those STRUCTURALLY
--     from the aura and mechanic ids, which is stronger than prose and immune
--     to negation ("cannot be stunned", "immune to fear") that a phrase match
--     would read backwards.
--
-- PRECEDENCE IS A UNION, NOT A WINNER -- AND THAT IS DELIBERATELY UNLIKE
-- descriptionAmount. An amount is ONE value, so one source has to win. A class
-- is a SET of independent facts, and the two sources answer DIFFERENT
-- questions: DB2 says which auras land, the text says how the zone behaves.
-- Sigil of Misery is `cc root` from DB2 and `trap` from the text and it is
-- genuinely all three. A replace-precedence would throw away one half whichever
-- way it ran. `source.class` records who contributed: "data", "desc", "mixed".
--
-- enUS ONLY, AND IT FAILS TO NOTHING. Every phrase below is English. On a
-- deDE/frFR/ruRU client nothing matches and NO tag is produced -- which is the
-- correct failure, because a missing tag is honest and a wrong one is acted on.
-- Do NOT add fuzzy or partial-word matching to paper over that.
--
-- `face` IS HOW AN INTERNAL SPELL GETS TEXT AT ALL. Measured on the live
-- client: GetSpellDescription(132950) -- the id a real arena reported for
-- Flare -- returns an EMPTY STRING, and so does 452544 Fatebound Coin, whose
-- DB2 description is nothing but a `$@spelldesc` alias. The generated table
-- publishes `face` = the id that actually owns the sentence (132950 -> 1543,
-- 452544 -> 452536, 187651 -> 187650), and this reads that id's description
-- when the spell's own comes back empty.
--
-- Runtime only and cached, exactly like descriptionAmount, and for the same
-- reason: GetSpellDescription needs the client. Never call it per object per
-- frame.
local classCache = {}
local classCacheN = 0
local CLASS_CACHE_MAX = 400

-- ARMS AND WAITS. Every phrase here describes a zone that exists before it
-- does anything, which is the whole distinction the owner asked for.
local TRAP_PHRASES = {
    "activates after", "activates in", "arms itself", "when triggered",
    "first enemy that approaches", "first enemy to approach",
    "first enemy approaches", "first enemy that enters",
    "first enemy to enter", "trap will exist", "lies in wait",
}
-- Blocks TARGETING across its boundary. NOT called `los`: this codebase
-- already uses `los` for terrain line of sight to a unit (friend.los,
-- healer.los, aa/ported/objects/los.lua), and a smoke cloud is not that -- it
-- is a targeting constraint, which is what the client's own sentence says.
local NOTARGET_PHRASES = {
    "unable to target", "cannot target", "cannot be targeted",
    "unable to be targeted", "prevents targeting", "blocks targeting",
}
-- Stealth / invisibility reveal. Same tag DB2 already emits from the detect
-- auras, so the vocabulary does not grow -- this only reaches the spells whose
-- reveal is server-scripted and therefore carries no aura row.
local VISION_PHRASES = {
    "hidden and invisible", "reveals all", "detect stealth",
    "detects stealth", "reveals stealth",
}
-- COLLECT BY WALKING OVER IT. `pickup` INVERTS THE ACTION, so this is the one
-- list that must not over-match. A movement word is NOT enough on its own --
-- "enemies walking into the flames" is a hazard sentence with the same verb --
-- so a COLLECT verb is required, and Profile() additionally refuses the tag on
-- anything with harm evidence. "consume" is deliberately absent: it is the
-- client's word for spending a resource ("each time a finishing move consumes
-- 5 or more combo points" -- Fatebound Coin, which is not a pickup).
local COLLECT_PHRASES = {
    "will collect", "collect it", "collect them", "to collect",
    "pick it up", "pick them up", "picking it up", "picked up",
}
-- Tags this path may produce without any further gate. `pickup` is not here;
-- it is gated on harm evidence in descriptionClass below.
local DESC_ONLY_TAGS = { "trap", "notarget", "vision" }

local function descText(spellId)
    if not spellId then return nil end
    local get = AA.Engine and AA.Engine.dep and AA.Engine.dep.GetSpellDescription
    if not get then
        get = C_Spell and C_Spell.GetSpellDescription
    end
    if type(get) ~= "function" then return nil end
    -- The read AND the type test AND the lower() stay inside one pcall: a
    -- tainted value is safe to read and throws when touched (MEMORY:
    -- midnight-secret-value-taint).
    local ok, s = pcall(function()
        local d = get(spellId)
        if type(d) ~= "string" or d == "" then return nil end
        return string.lower(d)
    end)
    if ok then return s end
    return nil
end

local function hasAny(text, phrases)
    for i = 1, #phrases do
        if string.find(text, phrases[i], 1, true) then return true end
    end
    return false
end

-- Raw phrase hits for one spell, cached. `collect` is kept separate from
-- `pickup` because the harm gate that turns one into the other is NOT a
-- property of the text and must not be baked into the cache.
local function descriptionClassRaw(spellId, faceId)
    if not spellId then return nil end
    local hit = classCache[spellId]
    if hit ~= nil then
        if hit == false then return nil end
        return hit
    end

    local text = descText(spellId)
    if not text then text = descText(faceId) end

    local r
    if text then
        r = {}
        if hasAny(text, TRAP_PHRASES) then r.trap = true end
        if hasAny(text, NOTARGET_PHRASES) then r.notarget = true end
        if hasAny(text, VISION_PHRASES) then r.vision = true end
        if hasAny(text, COLLECT_PHRASES) then r.collect = true end
        if next(r) == nil then r = nil end
    end

    if not r then
        if classCacheN < CLASS_CACHE_MAX then
            classCache[spellId], classCacheN = false, classCacheN + 1
        end
        return nil
    end
    if classCacheN >= CLASS_CACHE_MAX then
        classCache, classCacheN = {}, 0
    end
    classCache[spellId] = r
    classCacheN = classCacheN + 1
    return r
end

-- tag -> true, or nil. `harmful` is Profile()'s FINAL value for the spell.
local function descriptionClass(spellId, faceId, harmful)
    local raw = descriptionClassRaw(spellId, faceId)
    if not raw then return nil end
    local out
    for i = 1, #DESC_ONLY_TAGS do
        local t = DESC_ONLY_TAGS[i]
        if raw[t] then
            out = out or {}
            out[t] = true
        end
    end
    -- THE INVERTING TAG, AND THE ONLY GATED ONE. A sentence saying "collect it"
    -- on a zone that ANY link said is harmful is a sentence about something
    -- else, and acting on it would walk the bot into the thing.
    if raw.collect and harmful ~= true then
        out = out or {}
        out.pickup = true
    end
    return out
end

-- Exposed for probes and for the Lists UI, same as DescriptionAmount.
function Danger.DescriptionClass(spellId, faceId, harmful)
    return descriptionClass(spellId, faceId, harmful)
end

function Danger.ForgetDescriptions()
    descCache, descCacheN = {}, 0
    classCache, classCacheN = {}, 0
end

local function geomRow(spellId)
    local t = AA.AreaTriggerShapes
    if type(t) ~= "table" or not spellId then return nil end
    local r = t[spellId]
    return (type(r) == "table") and r or nil
end

-- === THE GEOMETRY PRECEDENCE CHAIN =======================================
--
-- Four tables can answer "how big is this ground effect", and before this block
-- the ranking between them was implicit -- which is the same invisible-origin
-- problem `source` exists to solve, one level up. Ranked, best first:
--
--   1. AA.DangerGeometryCurated  aa/data/danger_geometry.lua -- WE measured it,
--      by hand, in game. Ships empty; an empty table is the honest state.
--   2. LIVE-MEASURED             read off the object itself at a calibrated
--      offset. See LIVE RADIUS AUTO-MEASUREMENT below for why it sits here:
--      above a third party's hand measurement because it is the server's own
--      number for this build, below rank 1 because a human who watched the
--      effect knows things a field read does not.
--   3. AA.DangerGeometryEvade    third-party, and ONLY where THEY flagged the
--      radius measured (21 of 68 areatrigger rows).
--   4. AA.AreaTriggerShapes      DB2 -- but only where DB2 ACTUALLY HAS one.
--   5. AA.DangerGeometryEvade    third-party, unmeasured.
--   6. nothing. ABSENT IS AN ANSWER and it is the right one when nobody knows.
--
-- WHY DB2 IS RANK 3 AND NOT RANK 1. Because for most spells it is not an answer
-- at all: areatrigger_shapes.lua has 14,667 rows and only 2,246 of them (15.3%,
-- counted 2026-09-06) carry a radius. When the createProperties -> shape-table
-- join misses, the generator emits a PLACEHOLDER row shape="circle" with NO
-- radius (tools/gen_areatrigger_shapes.py:291-294). So precedence is decided
-- PER FIELD, not per row: a DB2 row that has no radius does not get to outrank
-- a measured third-party radius by merely existing.
--
-- WHY SHAPE RANKS DIFFERENTLY FROM RADIUS, stated because it is a deliberate
-- departure from the radius order. That same placeholder means a bare
-- shape="circle" with no radius is NOT a DB2 assertion of circularity -- it is
-- the generator's fallback. Measured 2026-09-06: 15 of the 66 overlapping ids
-- are cone or rect in the third-party set and circle-with-no-radius in ours,
-- and every single one of those 15 is a placeholder row. So DB2's shape wins
-- only when the DB2 row also carries a radius (i.e. the shape join resolved);
-- otherwise an observed cone/rect outranks an unresolved circle.
--
-- WHY THIS DOES NOT ALLOCATE. Profile() is not a hot path but the M+ danger
-- plugin's per-frame trigger loop is, and that loop was profiled on 2026-09-03
-- as the closure churn that cost 150MB a cycle. These return plain values off
-- table lookups: no table constructor, no closure, safe to call per trigger per
-- frame.
local function evadeRow(spellId)
    local t = AA.DangerGeometryEvade
    t = type(t) == "table" and t.areatrigger or nil
    if type(t) ~= "table" or not spellId then return nil end
    local r = t[spellId]
    return (type(r) == "table") and r or nil
end

local function curatedRow(spellId)
    local t = AA.DangerGeometryCurated
    if type(t) ~= "table" or not spellId then return nil end
    local r = t[spellId]
    return (type(r) == "table") and r or nil
end

Danger.EvadeRow = evadeRow
Danger.CuratedRow = curatedRow

-- Their own provenance note for a spell id, and WHICH of their four tables it
-- came from. Returns (note, tableName) or nil.
--
-- WHY IT LOOKS PAST THE areatrigger TABLE. Their notes -- the honest ones, the
-- ones that say a number is an estimate -- live ONLY on their aura and casting
-- rows; their areatrigger rows carry no note field at all. Those two tables are
-- keyed differently and NO NUMBER is ever taken from them (see GeometryRadius,
-- which only ever reads `areatrigger`). But a WARNING is not a number: if they
-- wrote "width 4 yd is estimated from the in-game beam thickness ... needs
-- on-site calibration" about a spell, that is worth a human seeing whichever
-- table they filed it under, and the second return value says which one so it
-- can never be mistaken for a statement about the live areatrigger.
local NOTE_TABLES = { "areatrigger", "aura", "casting", "missile" }
function Danger.GeometryNote(spellId)
    local t = AA.DangerGeometryEvade
    if type(t) ~= "table" or not spellId then return nil end
    for i = 1, #NOTE_TABLES do
        local sub = t[NOTE_TABLES[i]]
        local r = (type(sub) == "table") and sub[spellId] or nil
        if type(r) == "table" and type(r.note) == "string" and r.note ~= "" then
            return r.note, NOTE_TABLES[i]
        end
    end
    return nil
end

-- === LIVE RADIUS AUTO-MEASUREMENT ========================================
--
-- WHY THIS EXISTS. Radius is the weakest link in this whole stack and it is
-- weak twice over: aa/data/areatrigger_shapes.lua has 14,667 rows and only
-- 2,246 of them (15.3%) carry a radius, and in a REAL ARENA on 2026-09-05, 10
-- of 13 live triggers had no radius from any table -- while the objects
-- themselves were sitting in the object manager being looked straight at.
--
-- A competitor closed the same hole by having PEOPLE hand-measure 21 radii.
-- The value is on the object: TrinityCore's areatrigger carries BoundsRadius2D,
-- a float the server sets from the shape's own GetMaxSearchRadius().
--
-- THE PRECEDENT THAT PROVES THE TECHNIQUE. The THE LIVE READ block in
-- aa/systems/object_manager.lua reads the SpellID off these same objects and
-- scored 6/6 in game where the DB2 join scored 0 right / 1 WRONG / 4 absent.
-- This is that technique again, with that block's accept-test discipline.
--
-- *** THE OFFSET IS NEVER HARDCODED AND NEVER DERIVED BY ARITHMETIC. ***
-- Update-field INDEX is not a byte offset. Caster is a 16-byte GUID, which is
-- exactly why Duration lands at 0x258 and SpellID at 0x270 -- so computing
-- index 17 from index 14 yields a confident wrong number, which is the failure
-- mode this file exists to prevent.
--
-- HOW IT LOCKS INSTEAD -- SELF-CALIBRATION AGAINST RADII WE ALREADY TRUST:
--
--   1. CALIBRATE. When a live trigger's spell has a radius from a source that
--      is NOT this system (curated / third-party measured / DB2), sweep a
--      bounded float window on the object and note every offset whose value
--      MATCHES that known radius. A float that merely looks plausible is not
--      evidence. One that reproduces a number we already trust is.
--   2. CONFIRM. Lock only on >= 2 DISTINCT SPELLS -- one match can be luck --
--      and, because two spells that are both r=8 would also be "matched" by a
--      field that simply holds 8.0, only when those spells brought >= 2
--      DISTINCT KNOWN RADIUS VALUES between them, or when 4 different spells
--      agree. Logged at Debug when it locks.
--   3. MEASURE. Once locked, read that offset on triggers whose radius nothing
--      else knows, and record what it says.
--   4. RE-DERIVE. Field offsets move between builds ([DB2-10.1]: 8 tables
--      changed layoutHash in one bump). When the locked offset stops
--      reproducing known radii across 3 DISTINCT spells, the lock is dropped,
--      everything measured through it is DISCARDED, and calibration restarts.
--
-- CIRCULARITY IS THE OBVIOUS TRAP AND IT IS CLOSED BY CONSTRUCTION. Calibration
-- and the drift check both compare against radKnown(), which walks curated /
-- third-party / DB2 and CANNOT SEE the live store. A measurement can never
-- confirm the offset that produced it, and the store can never vouch for
-- itself.
--
-- WHY THE STORE NEVER AVERAGES. BoundsRadius2D is set from max(value, target),
-- so a GROWING trigger legitimately reports different radii over its life. A
-- spread across samples is therefore a FINDING, not noise -- collapsing it to a
-- mean would erase the only signal that says "this mechanic grows". min and max
-- are both kept, the spread is flagged, and the MAX is what is published:
-- for avoidance, an over-large circle costs a couple of steps and an under-size
-- one walks the bot into the damage.
--
-- WHAT IT WILL NOT DO. It NEVER INVENTS A RADIUS. Every path out of here is
-- either a number a live object produced at an offset that reproduced known
-- radii, or nothing at all. An unmeasured trigger keeps no radius, because
-- absent is honest and wrong is dangerous.

-- NilName's ObjectField cast types are 1-5 and 4 IS FLOAT. Daemonic's 4 is
-- Short (MD/03-api/unlocker-apis.md [UNL-1.3]) -- never share this constant
-- across adapters, a wrong cast type returns silent garbage rather than an
-- error, and silent garbage is what would get stored.
local RAD_FLOAT       = 4

local RAD_CFG_KEY     = "danger.live_radius"          -- the measurement blob
local RAD_CFG_ON      = "danger.live_radius_enabled"  -- user knob
local RAD_CFG_MAX     = "danger.live_radius_max"      -- user cap

-- SANITY GATES. A value outside these is REJECTED AND COUNTED, never stored.
local RAD_MIN         = 0.5     -- a sub-half-yard ground effect does not exist
local RAD_MAX         = 100.0   -- absurd; the biggest curated radius is 40
local RAD_TOL_ABS     = 0.35    -- yards
local RAD_TOL_REL     = 0.05    -- 5%, so a 15yd zone gets 0.75yd of slack

-- The sweep window. RAD_WIN_FROM/TO are the ABSOLUTE bound, used when nothing
-- anchors the search. When the object manager has already calibrated the SPELL
-- offset we anchor on it instead -- BoundsRadius2D sits just past SpellID /
-- SpellForVisuals / SpellVisual in the update-field block, so a window around
-- the one field we have measured is both smaller and build-relative.
local RAD_WIN_FROM    = 0x230
local RAD_WIN_TO      = 0x300
local RAD_WIN_BACK    = 0x20
local RAD_WIN_FWD     = 0x40

local RAD_LOCK_SPELLS = 2       -- distinct spells needed to lock
local RAD_LOCK_VALUES = 2       -- ... carrying this many distinct known radii
local RAD_LOCK_MANY   = 4       -- ... or this many spells, whatever their radii
local RAD_DRIFT       = 3       -- distinct spells disagreeing -> drop the lock

local RAD_MIN_SAMPLES = 2       -- before a measurement outranks anyone
local RAD_ROWS_DEF    = 200     -- cap; prunable, see radPrune
local RAD_SAMPLE_DEF  = 1.0     -- seconds between sampling passes
local RAD_CAL_EVERY   = 2.0     -- seconds between calibration sweeps
local RAD_FLUSH_EVERY = 60      -- seconds between config writes
local RAD_REPORT_ROWS = 40      -- rows printed by RadiusReport

-- Reject reasons, as integers so the read path can report WHY without building
-- a string. See radReject.
local RJ_THROW, RJ_TYPE, RJ_NAN, RJ_RANGE = 1, 2, 3, 4

local radOffset                 -- the LOCKED offset, or nil
local radLockedBy               -- how it locked, for the audit report
local radCand, radCandN = {}, 0 -- offset -> evidence, while unlocked
local radStore, radStoreN = {}, 0
local radDisagree, radDisagreeN = {}, 0
local radReject = { 0, 0, 0, 0 }
local radMatched, radMissed = 0, 0
local radMissSpells, radMissN = {}, 0   -- distinct spells missing since a match
local radTie                    -- a tie that BLOCKED a lock, for the report
local radBuild
local radLoaded, radDirty = false, false
local radLastSample, radLastCal = 0, 0
local radSweeps = 0

-- Knobs are cached at load. Config:Get splits a dot path into a TABLE on every
-- call, so reading one per sample would be exactly the allocation churn the
-- 2026-09-03 profile blamed for 150MB a cycle.
local radEnabled   = true
local radMaxRows   = RAD_ROWS_DEF
local radSampleGap = RAD_SAMPLE_DEF

-- The spell's name, for the report only. NOT clientName(): that local is
-- declared further down this file, so a function defined up here would resolve
-- it as a nil GLOBAL rather than as an upvalue.
local function radSpellName(spellId)
    local n
    pcall(function()
        local v
        if C_Spell and C_Spell.GetSpellName then v = C_Spell.GetSpellName(spellId) end
        if AA.Unwrap then v = AA.Unwrap(v) end
        if type(v) == "string" and v ~= "" then n = v end
    end)
    return n
end

local function radNow()
    -- pcall(GetTime) and NOT pcall(function() ... end): the closure form
    -- allocates on every call and this is on the sampling path.
    local ok, t = pcall(GetTime)
    if ok and type(t) == "number" then return t end
    return 0
end

local function radBuildId()
    if radBuild then return radBuild end
    local ok, _, b = pcall(GetBuildInfo)
    radBuild = (ok and type(b) == "string" and b ~= "") and b or "unknown"
    return radBuild
end

-- ONE typed float read, with EVERY test inside the pcall. A value under engine
-- taint on this build can be a SECRET that throws when it is TOUCHED, not when
-- it is read (MEMORY: midnight-secret-value-taint), so `local v = read()`
-- outside and `if v > 0` inside is the wrong split.
--
-- Top-level and argument-taking on purpose: pcall(radReadFloat, handle, off)
-- builds no closure, so the sampling path allocates nothing at all.
local function radReadFloat(handle, off)
    local v = Host.ObjectField(handle, off, RAD_FLOAT)
    if type(v) ~= "number" then return nil, RJ_TYPE end
    if v ~= v then return nil, RJ_NAN end            -- NaN, the only portable test
    if v < RAD_MIN or v > RAD_MAX then return nil, RJ_RANGE end
    return v
end

local function radFloat(handle, off)
    local ok, v, why = pcall(radReadFloat, handle, off)
    if not ok then return nil, RJ_THROW end
    return v, why
end

local function radCount(why)
    if why then radReject[why] = radReject[why] + 1 end
end

local function radTol(known)
    local t = known * RAD_TOL_REL
    if t < RAD_TOL_ABS then t = RAD_TOL_ABS end
    return t
end

local function radAgrees(v, known)
    local d = v - known
    if d < 0 then d = -d end
    return d <= radTol(known)
end

-- THE RADIUS WE ALREADY TRUST, FROM ANYWHERE BUT HERE.
--
-- This is the anti-circularity boundary and it is the reason it is a separate
-- function rather than a flag on GeometryRadius: calibration, the drift check
-- and the "disagrees with DB2" gate all measure themselves against this, and if
-- the live store could leak into it then one lucky read would confirm itself
-- forever. It walks exactly the pre-existing chain -- curated, third-party
-- measured, DB2, third-party unmeasured -- and stops at the first real number.
local function radKnown(spellId)
    local c = curatedRow(spellId)
    local r = c and tonumber(c.radius)
    if r and r > 0 then return r, "curated" end

    local e = evadeRow(spellId)
    r = e and tonumber(e.radius)
    if r and r > 0 and e.measured == true then return r, "3p-measured" end

    local g = geomRow(spellId)
    local gr = g and tonumber(g.radius)
    if gr and gr > 0 then return gr, "data" end

    if r and r > 0 then return r, "3p" end
    return nil
end
Danger.KnownRadius = radKnown

-- === the store ===========================================================

-- Evict ONE row so a new spell can be admitted. Oldest touched first, and on a
-- tie the one with the fewest samples -- a radius seen twenty times is worth
-- more than one seen twice, and the cap is about memory rather than about
-- forgetting the best evidence.
local function radPrune()
    local worstId, worstT, worstN
    for sid, row in pairs(radStore) do
        if not worstId or row.t < worstT or (row.t == worstT and row.n < worstN) then
            worstId, worstT, worstN = sid, row.t, row.n
        end
    end
    if worstId then
        radStore[worstId] = nil
        radStoreN = radStoreN - 1
    end
end

-- Record one accepted sample. ALLOCATION: one table the first time a spell id
-- is ever seen, then mutation in place forever after -- so a busy arena that
-- shows the same six spells for ten minutes allocates six tables in total.
--
-- `g` is the trigger's GUID and it buys the distinction between "read the same
-- object twenty times" and "saw twenty different castings agree". Only the
-- second is independent evidence, so `i` (instances) is counted separately from
-- `n` (samples) and both are reported.
local function radRecord(spellId, v, g, crossChecked)
    local row = radStore[spellId]
    if not row then
        if radStoreN >= radMaxRows then radPrune() end
        row = { r = v, mn = v, n = 0, i = 0, off = radOffset, t = 0 }
        radStore[spellId] = row
        radStoreN = radStoreN + 1
    end
    row.n = row.n + 1
    if v > row.r then row.r = v end
    if v < row.mn then row.mn = v end
    if g ~= nil and g ~= row.g then
        row.g = g
        row.i = row.i + 1
    end
    -- `k` = this spell's live value has reproduced a radius published by
    -- somebody who is not us. It is provenance, not a score, and it is what
    -- makes a live row worth more than the number it agrees with.
    if crossChecked then row.k = true end
    row.t = radNow()
    -- A SPREAD IS A FINDING, NOT NOISE. Flagged and kept alongside both ends;
    -- never averaged away. See the header.
    if (row.r - row.mn) > radTol(row.mn) then row.spread = true end
    radDirty = true
end

-- The measured radius, or nil. Nil is returned for every honest reason there
-- is: no lock, no row, not enough evidence yet.
--
-- Returns: radius(max), samples, instances, min, spread.
function Danger.MeasuredRadius(spellId)
    if not radOffset then return nil end
    local row = radStore[spellId]
    if not row then return nil end
    if row.n < RAD_MIN_SAMPLES or row.i < 1 then return nil end
    return row.r, row.n, row.i, row.mn, row.spread == true
end

-- A recorded contradiction between the live object and a radius we trust, or
-- nil. Returns: live, known, knownSource, howManyTimes.
--
-- SURFACED RATHER THAN RESOLVED. It has two innocent explanations and one
-- alarming one -- the mechanic GROWS, our tolerance is too tight, or the field
-- offset has drifted -- and nothing in this file can tell them apart from the
-- numbers alone. So it is published for a human and for the panel instead of
-- being averaged, suppressed, or allowed to silently overwrite the value the
-- bot moves on.
function Danger.RadiusDisagreement(spellId)
    local d = radDisagree[spellId]
    if not d then return nil end
    return d.live, d.known, d.src, d.n
end

-- Should GeometryRadius publish the live number for this spell?
--
-- NO, IF SOMETHING ELSE SAYS THE SHAPE IS A CONE OR A RECT. BoundsRadius2D is a
-- SEARCH radius -- the bounding circle of whatever shape the trigger really is
-- -- so for a 9x100 yard beam it is a ~50 yard disk. GeometryRadius' contract
-- is "a circle radius and nothing else" (see its header, and the Caustic Waves
-- case it names), and a bounding circle published as a circle radius would
-- break that contract in the same way, just in the safe direction. The number
-- is still MEASURED AND STORED -- it is real data about the object -- it is
-- simply not offered as a circle.
local function radPublishable(spellId)
    local shape = Danger.GeometryShape(spellId)
    if shape == "cone" or shape == "rect" then return false end
    return true
end

-- === calibration =========================================================

local function radCandidate(off)
    local c = radCand[off]
    if not c then
        c = { n = 0, err = 0, sp = {}, spn = 0, rv = {}, rvn = 0 }
        radCand[off] = c
        radCandN = radCandN + 1
    end
    return c
end

local function radHit(off, spellId, known, err)
    local c = radCandidate(off)
    c.n = c.n + 1
    c.err = c.err + err
    if not c.sp[spellId] then
        c.sp[spellId] = true
        c.spn = c.spn + 1
    end
    -- Distinct known VALUES, quantised to a quarter yard. Two r=8 spells are
    -- one value, not two -- see RAD_LOCK_VALUES.
    local key = math.floor(known * 4 + 0.5)
    if not c.rv[key] then
        c.rv[key] = true
        c.rvn = c.rvn + 1
    end
end

local function radQualifies(c)
    if c.spn < RAD_LOCK_SPELLS then return false end
    return c.rvn >= RAD_LOCK_VALUES or c.spn >= RAD_LOCK_MANY
end

-- Adopt an offset. Anything measured through a DIFFERENT offset is dropped:
-- a measurement's provenance includes WHICH FIELD produced it, and a row read
-- somewhere else is not evidence about this one.
local function radAdoptOffset(off, why)
    local dropped = 0
    for sid, row in pairs(radStore) do
        if row.off ~= off then
            radStore[sid] = nil
            radStoreN = radStoreN - 1
            dropped = dropped + 1
        end
    end
    radOffset, radLockedBy = off, why
    radMissSpells, radMissN = {}, 0
    radCand, radCandN = {}, 0
    radTie = nil
    radDirty = true
    AA.Log:Debug("Danger", "areatrigger radius offset locked at 0x%X (%s)%s",
        off, tostring(why),
        (dropped > 0) and (", dropped " .. dropped .. " row(s) from an older offset") or "")
end

-- Lock if exactly one candidate is best. A TIE is not resolved by preference:
-- two offsets that reproduce every known radius equally well are, so far,
-- indistinguishable, and the tie-break below only fires when one of them is
-- also closer in absolute error. If they are identical on both counts the
-- lower offset is taken AND THE TIE IS RECORDED, because two adjacent fields
-- carrying the same float is a real layout (SpellID / SpellForVisuals do
-- exactly that) and refusing to ever lock would stall the system forever.
local function radTryLock()
    local best, bestC
    for off, c in pairs(radCand) do
        if radQualifies(c) then
            if not bestC
                or c.spn > bestC.spn
                or (c.spn == bestC.spn and c.err < bestC.err)
                or (c.spn == bestC.spn and c.err == bestC.err and off < best) then
                best, bestC = off, c
            end
        end
    end
    if not best then return end

    local tied
    for off, c in pairs(radCand) do
        if off ~= best and radQualifies(c)
            and c.spn == bestC.spn and c.err == bestC.err then
            tied = (tied and (tied .. " ") or "") .. string.format("0x%X", off)
        end
    end
    if tied then
        radTie = string.format("0x%X also matched identically (%s)", best, tied)
    end
    radAdoptOffset(best, string.format("%d spells / %d distinct radii%s",
        bestC.spn, bestC.rvn, tied and ", TIED with " .. tied or ""))
end

-- One bounded sweep against ONE known radius.
local function radSweep(handle, spellId, known)
    radSweeps = radSweeps + 1
    local from, to = RAD_WIN_FROM, RAD_WIN_TO
    local OM = AA.ObjectManager
    local anchor
    if OM and OM.TriggerSpellOffset then
        local ok, so = pcall(OM.TriggerSpellOffset, OM)
        if ok and type(so) == "number" then anchor = so end
    end
    if anchor then
        from = anchor - RAD_WIN_BACK
        to = anchor + RAD_WIN_FWD
        if from < RAD_WIN_FROM then from = RAD_WIN_FROM end
        if to > RAD_WIN_TO then to = RAD_WIN_TO end
    end
    for off = from, to, 4 do
        local v, why = radFloat(handle, off)
        if v then
            local d = v - known
            if d < 0 then d = -d end
            if d <= radTol(known) then radHit(off, spellId, known, d) end
        else
            radCount(why)
        end
    end
    radTryLock()
end

-- === drift ===============================================================

-- The locked offset produced a value that contradicts a radius we already
-- trust. That is EITHER the field having moved under a patch OR the mechanic
-- legitimately growing, and the two are not separable from one sighting -- so
-- the disagreement is RECORDED rather than resolved, and only 3 distinct spells
-- disagreeing with no agreement in between is taken as drift.
--
-- LOGGED AT DEBUG, DELIBERATELY, even though it is the loudest thing this
-- system can find. INFO+ reaches the customer's chat frame, and a growing
-- mechanic would put it there every pull. It is loud where loud is useful: in
-- the ring, in RadiusReport(), and in the persisted disagreement list.
local function radNoteDisagree(spellId, v, known, ksrc)
    radMissed = radMissed + 1
    local d = radDisagree[spellId]
    if not d then
        d = { n = 0 }
        radDisagree[spellId] = d
        radDisagreeN = radDisagreeN + 1
    end
    d.n = d.n + 1
    d.live, d.known, d.src = v, known, ksrc

    if not radMissSpells[spellId] then
        radMissSpells[spellId] = true
        radMissN = radMissN + 1
    end
    AA.Log:Debug("Danger", "radius disagrees at 0x%X: spell %d live %.2f vs %s %.2f (%d/%d spells)",
        radOffset or 0, spellId, v, tostring(ksrc), known, radMissN, RAD_DRIFT)

    if radMissN < RAD_DRIFT then return end

    -- DROP EVERYTHING. The offset can no longer reproduce numbers we trust, so
    -- it can no longer vouch for the ones we do not -- every row it produced
    -- goes with it. Re-derivation restarts from nothing on the next trigger
    -- that has a known radius to calibrate against.
    local lost = radStoreN
    local was = radOffset
    radStore, radStoreN = {}, 0
    radCand, radCandN = {}, 0
    radMissSpells, radMissN = {}, 0
    radOffset, radLockedBy, radTie = nil, nil, nil
    radDirty = true
    AA.Log:Debug("Danger",
        "areatrigger radius offset 0x%X dropped: stopped matching %d known radii; discarded %d measurement(s), recalibrating",
        was or 0, RAD_DRIFT, lost)
end

-- === persistence =========================================================
--
-- STORED PER CHARACTER, in the config profile, under a key of its own so a user
-- knob and the data blob can never overwrite each other.
--
-- IT DOES NOT PERSIST UNTIL THE PROFILE IS BOUND. Before Config:BindCharacter
-- runs, Get() answers out of the "default" profile and Set() would WRITE there
-- -- the exact cross-character bleed aa/core/config.lua:53 documents. So this
-- system measures into memory from the first tick and only starts loading and
-- saving once the character is real. Nothing is lost by that: measurements
-- taken before binding are still in the store when the first flush happens.
local function radLoadRows(blob)
    local rows = blob.r
    if type(rows) ~= "table" then return 0 end
    local n = 0
    for i = 1, #rows do
        local e = rows[i]
        local sid = type(e) == "table" and tonumber(e.s) or nil
        local r, mn = sid and tonumber(e.r), sid and tonumber(e.m)
        -- The same sanity gates the live read applies. A config file is a text
        -- file a user can edit, so what comes back out of it is untrusted
        -- input, not a value we once approved.
        if sid and r and mn and r == r and mn == mn
            and r >= RAD_MIN and r <= RAD_MAX and mn >= RAD_MIN and mn <= r
            and radStore[sid] == nil and radStoreN < radMaxRows then
            radStore[sid] = {
                r = r, mn = mn,
                n = tonumber(e.n) or 1, i = tonumber(e.i) or 1,
                off = radOffset, t = 0, spread = (e.x == true) or nil,
                k = (e.k == true) or nil,
            }
            radStoreN = radStoreN + 1
            n = n + 1
        end
    end
    return n
end

local function radLoad()
    if radLoaded then return true end
    local C = AA.Config
    if not (C and C.BoundCharacter and C.Get) then return false end
    -- pcall(C.BoundCharacter, C), not a closure: this runs on the sampling
    -- path until the profile binds.
    local okB, bound = pcall(C.BoundCharacter, C)
    if not okB or not bound then return false end
    radLoaded = true

    pcall(function()
        local on = C:Get(RAD_CFG_ON, true)
        radEnabled = (on ~= false)
        local mx = tonumber(C:Get(RAD_CFG_MAX, RAD_ROWS_DEF))
        if mx and mx > 0 and mx <= 5000 then radMaxRows = math.floor(mx) end
    end)

    local blob
    pcall(function()
        local b = C:Get(RAD_CFG_KEY, nil)
        if type(b) == "table" then blob = b end
    end)
    if not blob then return true end

    -- A BUILD CHANGE INVALIDATES EVERYTHING, offset and rows alike. Field
    -- layout is the thing that moves between builds; keeping rows read at an
    -- offset that may no longer mean the same field would be storing junk with
    -- a provenance stamp on it.
    local b = tostring(blob.b or "")
    if b ~= radBuildId() then
        AA.Log:Debug("Danger", "live radius store was built on %s, this client is %s, discarded",
            b == "" and "?" or b, radBuildId())
        radDirty = true
        return true
    end

    local off = tonumber(blob.o)
    if off and off >= RAD_WIN_FROM and off <= RAD_WIN_TO then
        radOffset = math.floor(off)
        radLockedBy = (type(blob.by) == "string" and blob.by ~= "")
            and (blob.by .. " (restored)") or "restored"
    end
    -- Rows only come back when the offset does. A measurement without the field
    -- that produced it cannot be re-verified and cannot be extended.
    local n = 0
    if radOffset then n = radLoadRows(blob) end
    AA.Log:Debug("Danger", "live radius store restored: offset %s, %d row(s), build %s",
        radOffset and string.format("0x%X", radOffset) or "none", n, radBuildId())
    return true
end

local function radSave()
    if not radLoaded or not radDirty then return end
    local C = AA.Config
    if not (C and C.Set) then return end
    local rows = {}
    for sid, row in pairs(radStore) do
        rows[#rows + 1] = {
            s = sid, r = row.r, m = row.mn, n = row.n, i = row.i,
            x = (row.spread == true) or nil, k = (row.k == true) or nil,
        }
    end
    local ok = pcall(function()
        C:Set(RAD_CFG_KEY, { b = radBuildId(), o = radOffset, by = radLockedBy, r = rows })
    end)
    if ok then radDirty = false end
end

-- === the sampling entry points ===========================================

-- Cheap enough to call from a sweep that already runs: two numbers and a
-- compare, no allocation, no config read. The caller bounds how many TRIGGERS
-- it then samples -- see aa/systems/object_manager.lua.
function Danger.RadiusSampleDue()
    -- LOAD BEFORE THE ENABLE TEST, not after. radEnabled defaults to true and
    -- the user's knob only lands when the profile is read, so testing first
    -- would let exactly one sample through on a client where the feature is
    -- switched off. radLoad() early-outs on a single boolean once it has run.
    if not radLoaded then radLoad() end
    if not radEnabled then return false end
    local now = radNow()
    if (now - radLastSample) < radSampleGap then return false end
    radLastSample = now
    return true
end

-- ONE sample off ONE live trigger.
--
-- `handle` is a RAW POINTER (a plain number on this unlocker), `spellId` the
-- live-read creating spell, `guid` the trigger's own GUID -- optional, and used
-- only to tell repeat reads of one object apart from independent castings.
--
-- ALLOCATION-FREE ON THE LOCKED PATH: no closures (every pcall takes a
-- top-level function plus arguments), no table constructors except the one made
-- the first time a spell id is ever recorded, and no string formatting outside
-- the transition logs.
function Danger.SampleTriggerRadius(handle, spellId, guid)
    if not radEnabled then return end
    if type(Host.ObjectField) ~= "function" then return end
    if type(handle) ~= "number" then return end
    spellId = tonumber(spellId)
    if not spellId or spellId <= 0 then return end
    radLoad()

    local known, ksrc = radKnown(spellId)

    if radOffset then
        local v, why = radFloat(handle, radOffset)
        if not v then
            radCount(why)
            return
        end
        if known then
            if not radAgrees(v, known) then
                radNoteDisagree(spellId, v, known, ksrc)
                return
            end
            -- AGREEMENT IS THE HEALTH CHECK, and it clears the drift streak.
            radMatched = radMatched + 1
            if radMissN > 0 then radMissSpells, radMissN = {}, 0 end
            -- Rank 1 already wins for this spell, so spending a capped row on
            -- it would buy nothing.
            if ksrc == "curated" then return end
            -- IT IS RECORDED ANYWAY, AND MARKED CROSS-VALIDATED. A reading that
            -- reproduced a number a THIRD PARTY or DB2 published independently
            -- is the strongest row this store can hold -- two unrelated sources
            -- agreeing -- and skipping it would make the "live-measured beats
            -- 3p-measured beats DB2" ranking purely theoretical, since the only
            -- rows that ever existed would be for spells nobody else knew.
            radRecord(spellId, v, guid, true)
            return
        end
        radRecord(spellId, v, guid)
        return
    end

    -- UNLOCKED. Only a trigger whose radius is ALREADY KNOWN can teach us
    -- anything, and the sweep is rate-limited on top of the sampling gate --
    -- it is ~25 reads rather than one.
    if not known then return end
    local now = radNow()
    if (now - radLastCal) < RAD_CAL_EVERY then return end
    radLastCal = now
    radSweep(handle, spellId, known)
end

-- Wipe everything and start over. For a human who has reason to distrust the
-- lock -- there is no automatic path to this beyond drift detection.
function Danger.ForgetLiveRadius()
    radOffset, radLockedBy, radTie = nil, nil, nil
    radStore, radStoreN = {}, 0
    radCand, radCandN = {}, 0
    radDisagree, radDisagreeN = {}, 0
    radMissSpells, radMissN = {}, 0
    radMatched, radMissed, radSweeps = 0, 0, 0
    radReject = { 0, 0, 0, 0 }
    radDirty = true
    radSave()
end

-- === the audit surface ===================================================
--
-- WHAT THE RUNTIME CURRENTLY BELIEVES, in one call, so a human can check this
-- system without hunting for the offset themselves.
-- tools/probes/areatrigger_radius_probe.lua prints this first and only then
-- falls back to sweeping.
function Danger.RadiusReport()
    local t = {}
    t[#t + 1] = "=== LIVE RADIUS CALIBRATION ==="
    t[#t + 1] = string.format("enabled=%s  loaded=%s  dirty=%s  build=%s  cap=%d",
        tostring(radEnabled), tostring(radLoaded), tostring(radDirty),
        radBuildId(), radMaxRows)

    if radOffset then
        t[#t + 1] = string.format("LOCKED offset 0x%X  (%s)", radOffset,
            tostring(radLockedBy or "?"))
    else
        t[#t + 1] = string.format("NOT LOCKED -- %d candidate offset(s) after %d sweep(s)",
            radCandN, radSweeps)
        for off, c in pairs(radCand) do
            t[#t + 1] = string.format("   0x%X  %d spell(s), %d distinct radii, %d hit(s), err %.3f%s",
                off, c.spn, c.rvn, c.n, c.err, radQualifies(c) and "  QUALIFIES" or "")
        end
    end
    if radTie then t[#t + 1] = "TIE AT LOCK: " .. radTie end
    t[#t + 1] = string.format("agreements=%d  disagreements=%d  drift streak=%d/%d",
        radMatched, radMissed, radMissN, RAD_DRIFT)
    t[#t + 1] = string.format("rejects: throw=%d wrong-type=%d NaN=%d out-of-range=%d",
        radReject[RJ_THROW], radReject[RJ_TYPE], radReject[RJ_NAN], radReject[RJ_RANGE])

    t[#t + 1] = string.format("measured spells: %d (published needs n>=%d and >=1 instance)",
        radStoreN, RAD_MIN_SAMPLES)
    local shown = 0
    for sid, row in pairs(radStore) do
        if shown >= RAD_REPORT_ROWS then
            t[#t + 1] = string.format("   ... %d more", radStoreN - shown)
            break
        end
        shown = shown + 1
        local nm = radSpellName(sid)
        t[#t + 1] = string.format("   %-8d %-28s r=%.2f  min=%.2f  n=%d  inst=%d%s%s%s",
            sid, tostring(nm or "?"), row.r, row.mn, row.n, row.i,
            row.k and "  cross-checked" or "",
            row.spread and "  SPREAD -- may be a growing mechanic" or "",
            Danger.MeasuredRadius(sid) and "" or "  (not yet published)")
    end

    if radDisagreeN > 0 then
        t[#t + 1] = string.format("DISAGREEMENTS with a trusted radius: %d", radDisagreeN)
        for sid, d in pairs(radDisagree) do
            t[#t + 1] = string.format("   %-8d live %.2f vs %s %.2f  x%d",
                sid, d.live or 0, tostring(d.src), d.known or 0, d.n)
        end
    end
    return table.concat(t, "\n")
end

-- Flush on a timer rather than on every measurement: Config:Set writes the
-- whole profile JSON to disk, and a raid would make that a write per second.
-- The cost of the cadence is stated rather than hidden -- a client killed
-- inside the window loses up to RAD_FLUSH_EVERY seconds of measurements, which
-- is the right trade against a disk write per ground effect.
if type(C_Timer) == "table" and C_Timer.NewTicker then
    C_Timer.NewTicker(RAD_FLUSH_EVERY, function()
        radLoad()
        radSave()
    end)
end

-- A PROFILE SWITCH IS A DIFFERENT CHARACTER'S FILE. The measurements are
-- dropped rather than flushed: by the time this fires the new profile is
-- already in force, so a save would write this character's readings into
-- someone else's file. The LOCKED OFFSET is kept -- it is a property of the
-- BUILD, not of the character, and it was earned against known radii either
-- way.
if AA.Events and AA.Events.On then
    AA.Events:On("CONFIG_PROFILE_CHANGED", function()
        radStore, radStoreN = {}, 0
        radLoaded, radDirty = false, false
        radLoad()
    end)
end

-- === WHAT IS THIS ABILITY CALLED -- INCLUDING TRASH ======================
--
-- THE GAP THIS FILLS. aa/data/areatriggers_pve_catalog.lua is generated from
-- the Dungeon Journal, and the journal documents BOSS abilities only. Trash is
-- not in it, and trash is a large share of what kills a group in a key. Of the
-- 216 distinct spell ids in the third-party capture, 34 are in our journal
-- catalog and 119 could not be NAMED from any table of ours before this. Their
-- five tables can name every one of them.
--
-- Returns (name, origin, grade, duration, npcLabel) or nil.
--
--   origin    WHICH of their five tables answered: "areatrigger" | "casting" |
--             "aura" | "missile" | "pending". IT IS NOT OPTIONAL AND IT IS NOT
--             DECORATION. Those five are FIVE DIFFERENT KEY SPACES (measured
--             overlap with our live-areatrigger table: 66/68, 3/20, 2/10,
--             1/70, 4/49). Only origin == "areatrigger" is a statement about
--             the areatrigger a caller is looking at; anything else is a name
--             for the same spell id in a DIFFERENT space and must be shown as
--             such, never folded into a trigger's profile as fact.
--   grade     THEIR EDITORIAL severity M/A/B/C -- their opinion, not a
--             measurement. It is passed through for display and MUST NOT enter
--             any lethality or colour decision: our red/orange comes from
--             whether a hit would kill us, which is computed (see willSurvive).
--   duration  seconds, their figure. aa/data/areatrigger_effects.lua is the DB2
--             duration and outranks it.
--   npcLabel  pending rows only: THEIR label for the casting creature, a
--             literal zhCN translation and NOT a Blizzard string. For a human
--             reading a log. NEVER compare it to a UnitName -- creatures match
--             by npcId, and this data has no npcId in it.
--
-- WHY NO SHAPE COMES BACK FROM HERE. A shape IS geometry, and a shape read out
-- of the missile or aura space for a live areatrigger is exactly the cross-key-
-- space substitution the import was built to prevent. Ask Danger.GeometryShape,
-- which only ever reads the one table keyed the way a live trigger reports.
--
-- Order is deliberate: the areatrigger space first, so an id that exists in two
-- of their tables is named from the one a live trigger could actually be.
local ABILITY_TABLES = { "areatrigger", "casting", "aura", "missile" }
function Danger.AbilityInfo(spellId)
    if not spellId then return nil end
    local t = AA.DangerGeometryEvade
    if type(t) == "table" then
        for i = 1, #ABILITY_TABLES do
            local sub = t[ABILITY_TABLES[i]]
            local r = (type(sub) == "table") and sub[spellId] or nil
            if type(r) == "table" and type(r.name) == "string" and r.name ~= "" then
                return r.name, ABILITY_TABLES[i], r.grade, tonumber(r.duration), nil
            end
        end
    end
    local p = AA.DangerAbilities3P
    p = (type(p) == "table") and p.pending or nil
    local r = (type(p) == "table") and p[spellId] or nil
    if type(r) == "table" and type(r.name) == "string" and r.name ~= "" then
        return r.name, "pending", nil, nil, r.theyLabelNpc
    end
    return nil
end

-- Returns (radius, source) or nil. Source is one of the Profile() source words
-- plus the two new third-party ones, so a caller never has to ask twice.
--
-- A CIRCLE RADIUS AND NOTHING ELSE. The third-party set stores a rect's
-- half-width and a cone's reach in the same `radius` field it uses for circles;
-- the import renames both (aa/data/danger_geometry_evade.lua header), so this
-- function CANNOT pick one up by accident. That matters: their Caustic Waves is
-- a 9x100 yard beam whose `radius` is 4.5, and a 4.5yd disk over a 100yd beam
-- is the precise failure mode of drawing a number without its shape.
function Danger.GeometryRadius(spellId)
    -- RANK 1. A human watched the effect and wrote the number down. That human
    -- knew things a field read cannot: whether the damage radius matches the
    -- visual, whether the zone grows, whether the number below is the search
    -- radius of a shape that is not round.
    local c = curatedRow(spellId)
    local r = c and tonumber(c.radius)
    if r and r > 0 then return r, "curated" end

    -- RANK 2. OUR OWN LIVE READ, off the object, on THIS build, at an offset
    -- that had to reproduce radii we already trusted on two different spells
    -- before it was allowed to say anything. It outranks both the third party
    -- and DB2 for the same reason the live SPELL read does: it is what the
    -- server says about the thing on the ground right now, and when the two
    -- were put head to head the live read scored 6/6 against DB2's 0-right /
    -- 1-wrong / 4-absent (object_manager.lua, THE LIVE READ).
    --
    -- ABOVE "3p-measured" DELIBERATELY. Their flag is THEIR claim about THEIR
    -- number, measured by eye, on a patch that is not this one, and we have
    -- never re-measured one of them. Ours is a direct read of the server's own
    -- float, gated on reproducing known radii, with the sample count and the
    -- spread attached so it can be argued with. A borrowed hand-measurement is
    -- still someone else's claim.
    --
    -- BELOW "curated" DELIBERATELY: see rank 1, and see radPublishable for the
    -- one case where a perfectly good live read is deliberately withheld.
    local lr = Danger.MeasuredRadius(spellId)
    if lr and radPublishable(spellId) then return lr, "live-measured" end

    -- RANKS 3-5 are unchanged and live in radKnown, which is also what
    -- calibration measures itself against -- one chain, so the thing that
    -- confirms the offset and the thing that answers the caller can never
    -- drift apart.
    return radKnown(spellId)
end

-- Returns (shape, source, width, length). Shape is "circle" | "cone" | "rect",
-- or nil when NOTHING knows -- callers that need a default must apply their own
-- and label it assumed, exactly as _shape() does.
--
-- width/length are yards and are only ever non-nil for cone/rect. A cone here
-- carries a LENGTH (its reach) AND NO ANGLE: the third-party set has no angle
-- in it, their renderer hard-codes 60 degrees, and importing that 60 would have
-- been us inventing a cone width. Cone half-angles come from AA.SpellShapes,
-- which derives them from ConeDegrees, or from nowhere.
function Danger.GeometryShape(spellId)
    local c = curatedRow(spellId)
    if c and type(c.shape) == "string" and c.shape ~= "" then
        return c.shape, "curated", tonumber(c.width), tonumber(c.length)
    end

    local g = geomRow(spellId)
    local gr = g and tonumber(g.radius)
    if g and type(g.shape) == "string" and gr and gr > 0 then
        -- Resolved DB2 row. cylinder/disk are circles in plan view, which is
        -- the only view a ground-avoidance decision has.
        return "circle", "data"
    end

    local e = evadeRow(spellId)
    if e and type(e.shape) == "string" and e.shape ~= "" then
        return e.shape, (e.measured == true) and "3p-measured" or "3p",
            tonumber(e.width), tonumber(e.length)
    end

    if g and type(g.shape) == "string" then return "circle", "data" end
    return nil
end

-- === INTEGRATION SEAM: AA.SpellShapes ====================================
--
-- aa/data/spell_shapes.lua (a concurrent piece of work) publishes AA.SpellShapes
-- keyed by CAST spell id: { shape = "cone", half = <RADIANS, ALREADY HALVED>,
-- len = <yards>, back = <bool> } or { shape = "rect", halfw = <yards>,
-- len = <yards> }. It is consulted here and its ABSENCE cannot error -- this
-- file must load and work whether or not that table ever lands.
--
-- KNOWN LIMIT OF THE JOIN, stated rather than hidden: our key is the
-- AREATRIGGER spell id (the one that owns the CREATE_AREATRIGGER effect), and
-- that is not always the cast id. The two coincide for a persistent-area-aura
-- spell (Rain of Fire 5740) and diverge for a create-areatrigger one
-- (Champion's Spear casts 376079 and creates 376081). spell_shapes.lua's own
-- header measures the overlap at 22 spells out of 4,747 cones, so for the
-- overwhelming majority of cones there is no areatrigger to join to at all --
-- a cone spawns no object. This lookup therefore hits rarely and correctly
-- rather than often and wrongly; the cone case proper is bot_move's live
-- hostile-caster pass, not this table join.
local function castShapeRow(spellId)
    local t = AA.SpellShapes
    if type(t) ~= "table" or not spellId then return nil end
    local r = t[spellId]
    return (type(r) == "table") and r or nil
end

-- === names ===============================================================

-- Reverse index spellId -> name, built from AA.AreaTriggerNames ONCE and only
-- when the client could not answer. The generated table is keyed by
-- CreateProperties id (13,282 rows) so it cannot be indexed by spell id
-- directly, and building the inverse eagerly would cost a second table on every
-- login for a lookup that almost never runs -- C_Spell answers first for any id
-- the client knows.
local revNames, revBuilt

local function reverseName(spellId)
    if not revBuilt then
        revBuilt = true
        revNames = {}
        local g = AA.AreaTriggerNames
        if type(g) == "table" then
            for _, row in pairs(g) do
                if type(row) == "table" then
                    local sid, nm = tonumber(row[2]), row[1]
                    if sid and type(nm) == "string" and nm ~= "" and revNames[sid] == nil then
                        revNames[sid] = nm
                    end
                end
            end
        end
    end
    return revNames[spellId]
end

-- Spell name from the CLIENT. Reuses AA.ListWindow.SpellName when the UI is
-- loaded (it caches, and it asks on VALUE not on existence -- on this build
-- _G.GetSpellTexture exists and returns nil while C_Spell works, so an
-- `if fn then` chain picks the branch that cannot work; see lists_widget.lua:36).
-- The inline fallback below is for callers that run before the UI file loads.
local function clientName(spellId)
    local W = AA.ListWindow
    if W and type(W.SpellName) == "function" then
        local ok, n = pcall(W.SpellName, spellId)
        if ok and type(n) == "string" and n ~= "" then return n end
        return nil
    end
    local out
    pcall(function()
        local v
        if C_Spell and C_Spell.GetSpellName then v = C_Spell.GetSpellName(spellId) end
        if AA.Unwrap then v = AA.Unwrap(v) end
        if type(v) == "string" and v ~= "" then out = v end
    end)
    return out
end

-- === live object reads ===================================================
--
-- EVERY read is pcall'd WITH THE COMPARISON INSIDE THE SAME pcall. A unit
-- property under engine taint on this build can be a SECRET that throws when
-- it is TOUCHED, not when it is read (MEMORY: midnight-secret-value-taint), so
-- `local v = obj.x` outside a pcall and `if v > 0` inside is the wrong split.

local function livePosition(obj)
    local x, y, z
    pcall(function()
        if type(obj.position) == "function" then
            local a, b, cc = obj.position()
            if type(a) == "number" and type(b) == "number" then x, y, z = a, b, cc end
        end
    end)
    if x then return x, y, z end
    -- A caller may hand us a plain record that already carries the coordinates.
    pcall(function()
        if type(obj.x) == "number" and type(obj.y) == "number" then x, y, z = obj.x, obj.y, obj.z end
    end)
    return x, y, z
end

-- The CREATOR's guid and name. `.creator` hands back a UNIT TABLE on this build
-- (measured live 2026-09-05 against a real trigger: ObjectCreator=function,
-- creator=table -- aa/systems/bot_move.lua:1852), so the guid is read off that
-- table rather than expected as a string. A string is accepted too, because a
-- caller may have resolved ObjectCreator itself.
-- CREATOR -- ObjectCreator DOES NOT WORK for areatriggers on this build.
--
-- MEASURED IN A REAL ARENA, 2026-09-05: 1,967 ticks, 13 distinct triggers,
-- 5,418 sightings of Soul Fragment alone -- and `ObjectCreator` yielded a usable
-- creator for EXACTLY ZERO of them. An earlier single success was an ambient
-- world object, not a spell-spawned trigger. So this is not "flaky", it is
-- absent for this object type, and reading its nil as "no creator" would be
-- the same mistake this project keeps making (MEMORY: never-declare-apis-removed
-- -- a nil is a question, not an answer).
--
-- THE COST IS REAL, not theoretical: Soul Fragment is a Demon Hunter PICKUP.
-- Without friend-or-foe the avoidance layer cannot tell a thing we want to walk
-- onto from a thing we must leave.
--
-- So: try the named accessor, then fall back to the CASTER FIELD on the object.
-- The probe resolved a dword at 0x248 through ObjectExists to a live player
-- (tools/probes/areatrigger_identity_probe.lua, 2026-09-05), which is the
-- `Caster` update-field TrinityCore documents at index 7.
--
-- OFFSET IS A SEED, NOT A CONSTANT -- same discipline as the spell offset in
-- aa/systems/object_manager.lua. It is accepted only when the value resolves to
-- an object that EXISTS, and rescanned otherwise. A dword that merely looks
-- like a handle is not evidence.
local CASTER_OFF_SEED = 0x248
local CASTER_OFF_FROM = 0x230
local CASTER_OFF_TO   = 0x268
local casterOffset    = nil

local function casterAt(handle, off)
    local ok, guid, name = pcall(function()
        local h = Host.ObjectField(handle, off, 5)
        if not h then return nil end
        -- Existence check INSIDE the pcall: a bad handle can throw on touch.
        if not (Host.ObjectExists and Host.ObjectExists(h)) then return nil end
        local g = Host.ObjectGUID and Host.ObjectGUID(h)
        if type(g) ~= "string" or g == "" then return nil end
        local n
        if Host.ObjectName then n = Host.ObjectName(h) end
        return g, (type(n) == "string" and n ~= "") and n or nil
    end)
    if not ok then return nil end
    return guid, name
end

local function liveCreator(obj)
    local guid, name
    pcall(function()
        local cr = obj.creator
        if type(cr) == "table" then
            local g, n = cr.guid, cr.name
            if type(g) == "string" and g ~= "" then guid = g end
            if type(n) == "string" and n ~= "" then name = n end
        elseif type(cr) == "string" and cr ~= "" then
            guid = cr
        end
    end)
    if guid then return guid, name end

    -- Fall back to the raw caster field.
    if type(Host.ObjectField) ~= "function" then return nil end
    local handle = obj
    if type(obj) == "table" then
        handle = rawget(obj, "truePointer") or rawget(obj, "pointer")
    end
    if not handle then return nil end

    guid, name = casterAt(handle, casterOffset or CASTER_OFF_SEED)
    if guid then
        casterOffset = casterOffset or CASTER_OFF_SEED
        return guid, name
    end
    for off = CASTER_OFF_FROM, CASTER_OFF_TO, 4 do
        guid, name = casterAt(handle, off)
        if guid then
            if off ~= casterOffset then
                AA.Log:Debug("Danger", "areatrigger caster offset calibrated to 0x%X (%s)",
                    off, tostring(name or guid))
            end
            casterOffset = off
            return guid, name
        end
    end
    return nil
end

-- true = hostile, false = friendly, NIL = UNKNOWN. Three answers, not two.
--
-- Ownership is only ever POSITIVE evidence, copied from bot_move's aoeFriendly
-- (bot_move.lua:1872) so the panel and the movement code can never disagree
-- about whose circle it is. That function's header records why: `.creator` can
-- hand back the unitPrototype EMPTY SHELL, whose `.friend` is nil, and code
-- that collapses that to "not friendly" turns our own Consecration into a
-- hostile circle we refuse to stand in. Nothing here infers hostility from an
-- absence.
-- Units whose GUID we can name, cheapest first. Party/raid before arena so a
-- teammate is matched without walking the enemy list.
local SIDE_TOKENS = {
    { "player",   true  }, { "pet",      true  },
    { "party1",   true  }, { "party2",   true  },
    { "partypet1", true }, { "partypet2", true },
    { "arena1",   false }, { "arena2",   false }, { "arena3",   false },
    { "arenapet1", false }, { "arenapet2", false }, { "arenapet3", false },
    { "target",   nil   }, { "focus",    nil   },
}

-- Friend or foe, from the CREATOR'S GUID rather than from obj.creator.
--
-- REWRITTEN 2026-09-05 on measurement. The old version tested `cr.friend` /
-- `cr.enemy` on the wrapped creator, and a real arena proved the creator is
-- never there: 13 distinct triggers, ~1,970 ticks, side resolved for NONE of
-- them. Testing richer fields on an object that does not exist cannot work.
--
-- A GUID comparison needs no name table and cannot be tainted into a wrong
-- answer -- it is either equal or it is not. `target`/`focus` are consulted
-- last and only through UnitIsEnemy, since they can be either side.
--
-- Returns nil for UNKNOWN, and nil must NOT be read as "safe": an unowned
-- trigger is still dangerous. aa/systems/bot_move.lua fails OPEN on unknown
-- ownership for exactly this reason (measured 2026-09-05: treating unknown as
-- hostile made us flee our own Consecration, so unknown means "do not claim").
local function liveHostile(obj)
    local guid = liveCreator(obj)
    if type(guid) ~= "string" or guid == "" then return nil end

    for i = 1, #SIDE_TOKENS do
        local token, friendly = SIDE_TOKENS[i][1], SIDE_TOKENS[i][2]
        local match, enemy
        -- Read AND compare inside one pcall: a unit read can be a SECRET that
        -- throws when touched (MEMORY: midnight-secret-value-taint).
        pcall(function()
            local g = UnitGUID(token)
            if g == guid then
                match = true
                if friendly == nil then enemy = UnitIsEnemy("player", token) end
            end
        end)
        if match then
            -- The DECIDING TOKEN is returned as a third value. A side that
            -- cannot say WHY it decided is unfalsifiable: a real arena run
            -- reported 10 of 13 triggers as `friendly`, including enemy Binding
            -- Shot and a HARMFUL Fury of Elune, and there was no way to tell a
            -- correct city result (everyone genuinely friendly) from a wrong
            -- arena one without this.
            if friendly ~= nil then return not friendly, token end
            if enemy ~= nil then return (enemy and true or false), token end
            return nil, token
        end
    end
    return nil, nil
end

-- The object's own bounding radius, when the engine will give one.
--
-- UNVERIFIED FOR AREATRIGGERS ON THIS BUILD. `boundingRadius` is a real object
-- attribute (aa/ported/utils/objects.lua:4164, handler `boundingradius` ->
-- ObjectBoundingRadius(ptr)); whether it returns the trigger's ground radius or
-- 0 for an AreaTrigger object was NOT probed -- the owner was playing and this
-- session took no live probes. That is exactly why it is the LAST radius
-- source and why it is tagged "live" in the source map: if it turns out to be
-- junk it is visible as junk rather than mistaken for DB2. A 0 or negative
-- answer is dropped, never emitted.
local function liveRadius(obj)
    local r
    pcall(function()
        local v = obj.boundingRadius
        if type(v) == "number" and v > 0 then r = v end
    end)
    return r
end

-- === spell id resolution =================================================
--
-- `trigger.id` IS NOT USABLE on this build: getIdHelper returns ObjectID(ptr),
-- a VISUAL id (135842816 came back for three DIFFERENT triggers), and
-- AreaTriggerSpell does not exist (probed live 2026-09-05: type == nil).
-- GUID field 6 is the AreaTriggerCreateProperties id and OM:TriggerSpell joins
-- it to the creating spell offline. See aa/systems/object_manager.lua:1208.
local function spellFromObject(obj)
    local OM = AA.ObjectManager
    if not (OM and OM.TriggerSpell) then return nil end
    local guid
    pcall(function()
        local g = obj.guid
        if type(g) == "string" and g ~= "" then guid = g end
    end)
    if not guid then return nil end
    -- The object goes through too: TriggerSpell reads the spell id off it
    -- directly and only falls back to the DB2 join. See the THE LIVE READ
    -- block in aa/systems/object_manager.lua for the 4/4 vs 0/4 measurement.
    local ok, sid, nm = pcall(OM.TriggerSpell, OM, guid, obj)
    if ok and type(sid) == "number" and sid > 0 then return sid, nm, guid end
    return nil, nil, guid
end

-- === school mask =========================================================
--
-- spellmisc.SchoolMask, a BITFIELD (aa/data/areatrigger_effects.lua:55).
-- Lua 5.1 has no bitwise operators, hence the arithmetic.
local SCHOOLS = {
    { 1, "Physical" }, { 2, "Holy" }, { 4, "Fire" }, { 8, "Nature" },
    { 16, "Frost" }, { 32, "Shadow" }, { 64, "Arcane" },
}

-- Friend-or-foe for a live trigger, without going through Profile().
--
-- EXISTS BECAUSE Profile() TAKES A SPELL ID OR A WRAPPED OBJECT, AND A RAW
-- HANDLE IS NEITHER. Handles on this unlocker are plain numbers (measured:
-- 20456166890648), so `Profile(handle)` would silently treat the handle AS A
-- SPELL ID and answer about a spell that does not exist. Callers holding a raw
-- handle -- the object-manager sweep, tools/probes/arena_areatrigger_watch.lua
-- -- want this instead.
--
-- Returns: hostile (true/false/nil), creatorGuid, creatorName.
-- nil hostile means UNKNOWN and must not be read as safe.
function Danger.LiveSide(objOrHandle)
    if objOrHandle == nil then return nil end
    local guid, name = liveCreator(objOrHandle)
    local hostile, via = liveHostile(objOrHandle)
    return hostile, guid, name, via
end

-- === dungeon mechanic: avoid / soak / drop ===============================
--
-- WHAT TO DO ABOUT A THING, as opposed to what the thing IS. `class` (cc, trap,
-- snare...) describes the effect; this describes the RESPONSE, and the three are
-- not interchangeable movements:
--
--   avoid  -- do not stand in it; move OUT
--   soak   -- everyone stands in it; move IN, toward the group
--   drop   -- a debuff WE carry that lands where we stand; move to `dropTo`
--
-- `detect` says where the mechanic is even observable: "trigger" means there is
-- an object in the world to find, "aura" means there is NOT -- a drop is a
-- debuff, and asking the object-manager sweep to find it would fail forever.
--
-- `dropTo` is the destination, and it is NOT derivable from any tooltip: the
-- text says where an ability lands, never where you should stand. Axe Toss
-- (Murder Row) derives as `avoid` from an accurate sentence while the correct
-- play is to carry it ONTO the boss. That is why the curated table exists and
-- why it wins.
--
-- PRECEDENCE: curated (owner knowledge) > generated catalog > nothing.
-- Returns: mechanic, detect, dropTo, source, note. All nil when undetermined,
-- and nil means UNDETERMINED, never "safe" and never "avoid" -- a defaulted
-- "avoid" is exactly the bug that made 386 of 387 catalog rows meaningless.
function Danger:Mechanic(spellId)
    spellId = tonumber(spellId)
    if not spellId then return nil end

    local cur = AA.DungeonMechanics
    if type(cur) == "table" then
        local r = cur[spellId]
        if type(r) == "table" and r.mechanic then
            -- "owner" RATHER THAN "curated" WHEN THE ROW SAYS SO. Both are ours
            -- and neither is derived, but they are not the same claim: "curated"
            -- in this file means A NUMBER WE MEASURED IN GAME, and a mechanic is
            -- not a measurement -- it is fight knowledge, and the row's own `by`
            -- field is what says whose. A UI that printed a drop destination as
            -- "measured by us" would be describing the wrong kind of evidence.
            -- Falls back to "curated" so a row without `by` keeps the old word.
            return r.mechanic, r.detect, r.dropTo,
                (r.by == "owner") and "owner" or "curated", r.note
        end
    end

    local cat = AA.AreaTriggerCatalog
    if type(cat) == "table" then
        local r = cat[spellId]
        if type(r) == "table" and r.mechanic then
            -- A generated drop has no destination -- the catalog derives the
            -- mechanic from "lands at their location" and that sentence cannot
            -- say where to take it. Default to "away", which is the safe
            -- reading of a drop, and let the curated table say otherwise.
            local dropTo = (r.mechanic == "drop") and "away" or nil
            return r.mechanic, r.detect, dropTo, r.mechanicSource or "data", r.why
        end
    end
    return nil
end

-- Human-readable, for the UI and for a probe report.
function Danger.MechanicText(mechanic, dropTo)
    if mechanic == "avoid" then return "AVOID -- move out of it" end
    if mechanic == "soak"  then return "SOAK -- stand in it with the group" end
    if mechanic == "drop"  then
        if dropTo == "boss" then return "DROP -- carry it onto the boss" end
        if dropTo == "edge" then return "DROP -- carry it to the map edge" end
        return "DROP -- carry it away from the group"
    end
    return nil
end

function Danger.SchoolText(mask)
    mask = tonumber(mask)
    if not mask or mask <= 0 then return nil end
    local parts
    for i = 1, #SCHOOLS do
        local bit, label = SCHOOLS[i][1], SCHOOLS[i][2]
        if math.floor(mask / bit) % 2 == 1 then
            parts = parts or {}
            parts[#parts + 1] = label
        end
    end
    if not parts then return nil end
    return table.concat(parts, "+")
end

-- === THE ACCESSOR ========================================================
--
-- Profile(triggerOrSpellId [, opts]) -> table, or nil when nothing at all can
-- be resolved (no spell id AND no live object).
--
-- `what`  a NUMBER  -- a spell id; the answer is data-only, no position/creator.
--         a TABLE   -- a live areatrigger object; the spell id is resolved from
--                      its GUID and the per-instance fields are filled in.
-- `opts`  .entry    -- use THIS curated row instead of looking one up. The
--                      panel passes the row it is rendering, so what the user
--                      sees is the row in front of them and not whatever the
--                      current instance type happens to select.
--         .var      -- which list to look the row up in.
--         .spellId  -- force the spell id (a caller that already resolved it).
--
-- EVERY FIELD IS OPTIONAL. Read `source` to find out where a value came from,
-- and read the ABSENCE of a field as "unknown", never as zero and never as safe.
function Danger:Profile(what, opts)
    opts = opts or {}
    local obj, spellId, db2Name, guid

    if type(what) == "number" then
        -- A RAW HANDLE IS ALSO A NUMBER on this unlocker (measured:
        -- 20456166890648), and reading one as a spell id would answer
        -- confidently about a spell that does not exist. Real spell ids are
        -- well under this ceiling; anything above it is a handle, and the
        -- caller wants Danger.LiveSide or a wrapped object instead.
        if what > 90000000 then return nil end
        spellId = what
    elseif type(what) == "table" then
        obj = what
        spellId, db2Name, guid = spellFromObject(obj)
    else
        return nil
    end
    if opts.spellId then spellId = tonumber(opts.spellId) or spellId end
    if not spellId and not obj then return nil end

    local p = { source = {} }
    local src = p.source

    if spellId then
        p.spellId = spellId
        src.spellId = obj and "live" or "data"
    end
    if guid then p.guid = guid end

    -- --- the curated row -------------------------------------------------
    local entry = opts.entry
    if entry == nil and spellId then entry = self:Entry(spellId, opts.var) end
    if type(entry) ~= "table" then entry = nil end
    p.listed = (entry ~= nil)
    if entry then
        p.listVar = opts.var or self:ListVar()
        local L = AA.Lists
        if L and L.ActiveProfile then
            pcall(function()
                p.listProfile = L:ActiveProfile(p.listVar)
                p.listMaster = L:IsMaster(p.listVar)
            end)
        end
        if type(entry.instance) == "string" and entry.instance ~= "" then
            p.instance = entry.instance
            src.instance = "user"
        end
    end

    local eff = effectsRow(spellId)
    local geom = geomRow(spellId)

    -- --- name ------------------------------------------------------------
    -- The DB2 join wins when we have it (it is what the trigger's own GUID
    -- says), then the client, then the reverse index. A LEARNED name is never
    -- consulted: it attributes a trigger to whatever the player cast in a 2.5s
    -- window and is provably wrong in the owner's own profiles
    -- (object_manager.lua:1190).
    if db2Name and db2Name ~= "" then
        p.name, src.name = db2Name, "data"
    elseif spellId then
        local n = clientName(spellId)
        if n then
            p.name, src.name = n, "live"
        else
            n = reverseName(spellId)
            if n then
                p.name, src.name = n, "data"
            else
                -- LAST RESORT, and only from the ONE third-party table keyed
                -- the way a live areatrigger reports itself. Their other four
                -- tables can name this same id in a different key space, and a
                -- name borrowed across key spaces would label this trigger with
                -- a different ability -- so origin is tested, not trusted.
                -- Labelled "3p" so it never reads as game data.
                local tn, origin = Danger.AbilityInfo(spellId)
                if tn and origin == "areatrigger" then
                    p.name, src.name = tn, "3p-name"
                end
            end
        end
    end

    -- --- radius ----------------------------------------------------------
    -- user > DB2 geometry > the live object. NO DEFAULT: an unknown radius is
    -- absent. bot_move applies a movement fallback of 8 yards
    -- (bot_move.lua:1755 AOE_LIST_DEFAULT_R) because it has to pick a distance
    -- to walk; that is a MOVEMENT POLICY, not a fact about the spell, and it
    -- does not belong in a table that claims to describe one.
    local r = entry and tonumber(entry.radius)
    if r and r > 0 then
        p.radius, src.radius = r, "user"
    else
        -- Everything below "user" now goes through the one ranked chain, so the
        -- panel and the plugin cannot disagree about which radius is in force.
        local gr, gsrc = Danger.GeometryRadius(spellId)
        if gr then
            p.radius, src.radius = gr, gsrc
            if gsrc == "3p" or gsrc == "3p-measured" then
                -- THEIR OWN words, verbatim. Several of these say outright that
                -- the number is an estimate needing on-site calibration, and a
                -- UI that showed the number without the caveat would be
                -- laundering an estimate into a fact.
                p.radiusNote, p.radiusNoteFrom = Danger.GeometryNote(spellId)
            end
            -- The live read HAS seen this spell and it did NOT agree with the
            -- number above. Attached to the profile rather than left in a probe
            -- report, because the number above is what the bot will move on and
            -- whoever looks at it deserves to know it is contested.
            p.radiusLive, p.radiusLiveVs, p.radiusLiveVsFrom, p.radiusLiveN =
                Danger.RadiusDisagreement(spellId)
        elseif obj then
            r = liveRadius(obj)
            if r then p.radius, src.radius = r, "live" end
        end
    end

    -- --- shape -----------------------------------------------------------
    self:_shape(p, src, entry, spellId, geom)

    -- --- damage / timing -------------------------------------------------
    self:_effects(p, src, entry, eff, spellId)

    -- --- per-instance ----------------------------------------------------
    if obj then
        local x, y, z = livePosition(obj)
        if x then
            p.x, p.y, p.z = x, y, z
            src.x, src.y, src.z = "live", "live", "live"
        end
        local cguid, cname = liveCreator(obj)
        if cguid then
            p.creator, src.creator = cguid, "live"
            if cname then p.creatorName = cname end
        end
        local hostile = liveHostile(obj)
        if hostile ~= nil then
            p.hostile, src.hostile = hostile, "live"
        end
    end

    return p
end

-- Shape resolution, split out to keep Profile under the PUC-Lua per-function
-- local/upvalue ceilings (60 upvalues / 200 locals).
function Danger:_shape(p, src, entry, spellId, geom)
    local s = entry and entry.shape
    if type(s) == "string" and s ~= "" then
        p.shape, src.shape = s, "user"
        return
    end

    -- Curated-first, then the ranked chain, BEFORE the cast-shape join: a
    -- measured or DB2-resolved areatrigger shape is about THIS trigger, while
    -- castShapeRow is a cross-key-space join that spell_shapes.lua's own header
    -- measures as hitting 22 times in 4,747 cones.
    local cs = curatedRow(spellId)
    if cs and type(cs.shape) == "string" and cs.shape ~= "" then
        p.shape, src.shape = cs.shape, "curated"
        if tonumber(cs.width) then p.width = tonumber(cs.width) end
        if tonumber(cs.length) then p.length = tonumber(cs.length) end
        return
    end

    local cast = castShapeRow(spellId)
    if cast and type(cast.shape) == "string" then
        p.shape, src.shape = cast.shape, "data"
        -- Carried verbatim. `half` IS RADIANS AND IS ALREADY HALVED
        -- (aa/data/spell_shapes.lua:11) -- halving it again here would be the
        -- second halve that file exists to prevent.
        if tonumber(cast.half) then p.coneHalf = tonumber(cast.half) end
        if tonumber(cast.len) then p.length = tonumber(cast.len) end
        if tonumber(cast.halfw) then p.halfWidth = tonumber(cast.halfw) end
        if cast.back == true then p.rearCone = true end
        return
    end

    -- AA.AreaTriggerShapes declares circle (14,634), cylinder (32) and disk (1)
    -- -- counted 2026-09-06 after the effect-gate widening. All three are
    -- CIRCLES in plan view, which is the only view a ground-avoidance decision
    -- has, so they collapse to one answer and the raw declaration is kept
    -- beside it.
    --
    -- BUT ONLY 2,246 OF THOSE 14,667 ROWS CARRY A RADIUS, and a row with no
    -- radius is the generator's PLACEHOLDER, not a DB2 statement that the
    -- effect is round (gen_areatrigger_shapes.py:291-294). GeometryShape ranks
    -- accordingly: a resolved DB2 row beats an observed third-party shape, an
    -- unresolved one loses to it. 15 ids measured 2026-09-06 sit in exactly
    -- that gap -- cone/rect to them, placeholder-circle to us -- and calling
    -- those circles would draw a disk over a 100-yard beam.
    local gs, gsrc, gw, gl = Danger.GeometryShape(spellId)
    if gs then
        p.shape, src.shape = gs, gsrc
        if geom and type(geom.shape) == "string" and geom.shape ~= "circle" then
            p.shapeRaw = geom.shape
        end
        if gw then p.width = gw end
        if gl then p.length = gl end
        if gsrc == "3p" or gsrc == "3p-measured" then
            p.shapeNote, p.shapeNoteFrom = Danger.GeometryNote(spellId)
        end
        return
    end

    -- ASSUMED, and it says so. Circle is the right guess -- every areatrigger
    -- geometry row we can resolve is circular in plan view -- but it is still a
    -- guess, and "assumed" is a distinct source value so no caller can mistake
    -- it for something DB2 said.
    p.shape, src.shape = "circle", "assumed"
end

-- Damage and timing. Same precedence rule throughout: a user value wins, a
-- blank falls back to the generated table, and neither one produces a zero.
function Danger:_effects(p, src, entry, eff, spellId)
    local v

    -- Per-tick amount. The list's own "Tick Damage" field is the user's
    -- override (aa/data/lists_catalog.lua areaTriggersFields).
    -- PRECEDENCE: user > description > DB2 base points.
    --
    -- The description outranks `data` deliberately. A DB2 EffectBasePointsF is
    -- a PRE-SCALING base that only 12.4% of entries carry at all and that is not
    -- comparable across expansions (median 134 for Legion-era rows, 16 for
    -- Midnight-era). The client's own description text is already assembled and
    -- already scaled, so where both exist the description is the better number
    -- -- and where only the description exists, it is the ONLY number.
    -- See descriptionAmount() above for its four limits.
    v = entry and tonumber(entry.damageTick)
    if v and v > 0 then
        p.dmg, src.dmg = v, "user"
    else
        local damt, dconf = descriptionAmount(spellId)
        if damt then
            -- "desc" = a number sitting next to a school/"damage" keyword.
            -- "desc?" = the largest number in the tooltip with no keyword to
            -- anchor it, so it may be a duration or a percentage. Tagged
            -- separately so the UI can dim it and a caller can distrust it.
            p.dmg, src.dmg = damt, (dconf == "kw") and "desc" or "desc?"
            p.dmgConf = dconf
        elseif eff and tonumber(eff.dmg) then
            p.dmg, src.dmg = tonumber(eff.dmg), "data"
        end
    end
    if eff and tonumber(eff.dmgHi) then p.dmgHi, src.dmgHi = tonumber(eff.dmgHi), "data" end

    -- On-contact amount.
    v = entry and tonumber(entry.damageInitial)
    if v and v > 0 then
        p.hit, src.hit = v, "user"
    elseif eff and tonumber(eff.hit) then
        p.hit, src.hit = tonumber(eff.hit), "data"
    end
    if eff and tonumber(eff.hitHi) then p.hitHi, src.hitHi = tonumber(eff.hitHi), "data" end

    -- WHERE THE AMOUNT CAME FROM WITHIN DB2. `via` is one EffectTriggerSpell
    -- hop; `ref` is a spell quoted in this spell's own TOOLTIP TEXT and is the
    -- WEAKEST of the three links -- a tooltip can quote a related spell rather
    -- than the zone's own damage (areatrigger_effects.lua:60-68). Surfaced so a
    -- reviewer can weigh the number, not buried.
    if eff then
        if tonumber(eff.via) then p.amountFrom, p.amountFromId = "via", tonumber(eff.via) end
        if tonumber(eff.ref) then p.amountFrom, p.amountFromId = "ref", tonumber(eff.ref) end
    end

    if eff and type(eff.kind) == "string" then
        p.kind, src.kind = eff.kind, "data"
    elseif p.dmg and p.hit then
        p.kind, src.kind = "both", "user"
    elseif p.dmg then
        p.kind, src.kind = "periodic", "user"
    elseif p.hit then
        p.kind, src.kind = "onhit", "user"
    end

    -- Tick cadence. `period` WITHOUT `dmg` means "pulses this often, amount
    -- unknown" -- it does NOT mean harmless. That is how Death and Decay and
    -- Consecration carry their 1s tick while the damage itself is
    -- server-scripted (areatrigger_effects.lua:47).
    v = entry and tonumber(entry.tickPeriod)
    if v and v > 0 then
        p.period, src.period = v, "user"
    elseif eff and tonumber(eff.period) then
        p.period, src.period = tonumber(eff.period), "data"
    end

    -- Duration. -1 IS PRESERVED AS -1 in both directions: a user who types -1
    -- is saying "this never expires" and that is a legitimate override, so the
    -- test is `~= 0` rather than `> 0`. A typed 0 is rejected -- zero seconds
    -- is not a duration, it is the bug this file's header describes.
    v = entry and tonumber(entry.duration)
    if v and v ~= 0 then
        p.dur, src.dur = v, "user"
    elseif eff and tonumber(eff.dur) then
        p.dur, src.dur = tonumber(eff.dur), "data"
    end

    if eff and tonumber(eff.school) then
        p.school, src.school = tonumber(eff.school), "data"
        p.schoolText = Danger.SchoolText(p.school)
    end

    -- The list's own free-text damage type ("physical" / "magic" / ...). A
    -- DIFFERENT thing from the DB2 school mask and kept in a different field
    -- rather than merged, because merging them would let a coarse user string
    -- overwrite a precise bitfield.
    if entry and type(entry.damage) == "string" and entry.damage ~= "" then
        p.damageType, src.damageType = entry.damage, "user"
    else
        local g = geomRow(p.spellId)
        if g and type(g.damageType) == "string" then
            p.damageType, src.damageType = g.damageType, "data"
        end
    end

    if eff and eff.pctDmg == true then
        -- PERIODIC_DAMAGE_PERCENT: the base points are a PERCENT OF MAX HEALTH
        -- and no `dmg` is emitted for it, because mixing a percent into a flat
        -- field would make the ranking lie. Treat as dangerous regardless of
        -- size (areatrigger_effects.lua:57).
        p.pctDmg, src.pctDmg = true, "data"
    end

    -- HARMFUL. The ONLY route to `false` in this whole file is the user's own
    -- "Damages us: no" -- nothing in the client extract can prove a ground
    -- effect is safe, so `harmful = false` is never emitted by the data.
    -- ABSENT MEANS UNKNOWN MEANS POSSIBLY DANGEROUS.
    --
    -- KNOWN LIMITATION, and it is the editor's semantics rather than ours: a
    -- checkbox is SAVED ONLY WHEN TRUE (aa/ui/lists_editor.lua:12 and :503), so
    -- an UNTICKED "Damages us" is stored as ABSENT and is indistinguishable
    -- from "never set". Only a row that literally holds `damagesUs = false`
    -- reads as harmless here -- which is exactly the test bot_move already
    -- makes (bot_move.lua:1749), so the panel and the bot agree. Reported, not
    -- worked around: guessing the user's intent from an absent key would make
    -- every default row read as "user says harmless".
    if entry and entry.damagesUs == false then
        p.harmful, src.harmful = false, "user"
    elseif entry and entry.damagesUs == true then
        p.harmful, src.harmful = true, "user"
    elseif eff and eff.harmful == true then
        p.harmful, src.harmful = true, "data"
    end

    -- WHY. A sorted, space-separated tag list off the DB2 extract:
    -- "cc", "snare", "damage dot root", "friendly heal"
    -- (aa/data/areatrigger_effects.lua documents every tag and how it was
    -- derived). It is DATA-ONLY -- there is no user field for it -- and it is
    -- ABSENT for 10,453 of the 12,341 spell ids, which is honest rather than
    -- broken: most ground effects are server-scripted and the client says
    -- nothing about them.
    --
    -- `friendly` and `pickup` INVERT THE ACTION -- the bot should walk ONTO
    -- those. But `friendly` means "beneficial to WHOEVER CAST IT", so a caller
    -- that acts on it must still ask whose zone it is: p.hostile /
    -- Danger.LiveSide.
    --
    -- TWO SOURCES, UNIONED. DB2 says which auras land (cc / root / snare /
    -- damage / friendly); the client's own description says how the zone
    -- BEHAVES (trap / pickup / notarget / vision), which no client table
    -- carries. See DESCRIPTION-DERIVED CLASS above for why this is a union and
    -- not a precedence, and why the text is never allowed to claim damage.
    --
    -- THERE IS NO USER LAYER HERE, and that is a statement of fact rather than
    -- a decision: aa/data/lists_catalog.lua areaTriggersFields has no class
    -- field, so a curated row has nothing to override with. Every other value
    -- in this function honours "user beats data"; if a typed class is ever
    -- added, it belongs AHEAD of both branches below and should replace rather
    -- than union, because a human saying what a zone is outranks both
    -- derivations.
    local tags, fromData, fromDesc = nil, false, false
    if eff and type(eff.class) == "string" and eff.class ~= "" then
        tags = {}
        for t in string.gmatch(eff.class, "%S+") do
            tags[t] = true
            fromData = true
        end
    end

    -- `face` is the id that owns the sentence when this spell has none of its
    -- own -- 132950 Flare -> 1543. Published by the generator, resolved here.
    if eff and tonumber(eff.face) then p.faceSpellId = tonumber(eff.face) end
    local dtags = descriptionClass(spellId, p.faceSpellId, p.harmful)
    if dtags then
        for t in pairs(dtags) do
            tags = tags or {}
            if not tags[t] then
                tags[t] = true
                fromDesc = true
            end
        end
    end

    if tags then
        local list = {}
        for t in pairs(tags) do list[#list + 1] = t end
        table.sort(list)          -- stable output, whatever order pairs() gave
        p.class = table.concat(list, " ")
        if fromData and fromDesc then
            src.class = "mixed"
        else
            src.class = fromData and "data" or "desc"
        end
    end
end

-- === presentation ========================================================
--
-- The formatters live HERE, next to the caveats, rather than in the panel. Any
-- surface that renders these numbers gets the same wording and the same
-- honesty, and a second caller cannot quietly invent a friendlier one.

local function num(v)
    if type(v) ~= "number" then return nil end
    if v == math.floor(v) then return tostring(math.floor(v)) end
    return (string.format("%.1f", v):gsub("%.0$", ""))
end

function Danger.DurationText(dur)
    if dur == nil then return "unknown" end
    if Danger.IsPermanent(dur) then return "never expires" end
    local n = num(dur)
    return n and (n .. "s") or "unknown"
end

-- "typed" / "game data" / "live" / "assumed", for a human.
-- "desc" / "desc?" are the two description-derived confidences. They are named
-- differently on purpose: "desc" is a number ANCHORED by a school or "damage"
-- keyword, while "desc?" is merely the largest number in the tooltip and may
-- turn out to be a duration, a cooldown or a percentage. A UI that showed both
-- as "tooltip" would hide exactly the distinction that matters.
local SOURCE_WORD = {
    user = "typed", data = "game data", live = "live", assumed = "assumed",
    desc = "tooltip", ["desc?"] = "tooltip (unconfirmed)",
    -- Ours, measured by us, from aa/data/danger_geometry.lua.
    curated = "measured by us",
    -- Ours too, but measured by the BOT rather than by a person: read off the
    -- live object at a self-calibrated offset. Worded so a reader can tell it
    -- from both the hand-measured rank above it and the per-instance "live"
    -- fields (position, creator) that share the word.
    ["live-measured"] = "measured off the live object",
    -- The two THIRD-PARTY words. They are separate entries and both say
    -- "3rd party" out loud, because the whole point of importing someone
    -- else's numbers is that a reader can tell they are someone else's. The
    -- suffix is THEIR claim about THEIR value, not ours about theirs -- we
    -- have not re-measured a single one of them.
    ["3p-measured"] = "3rd party (they measured)",
    ["3p"] = "3rd party (unmeasured)",
    -- A NAME borrowed from them. It gets its own word because "unmeasured" is
    -- a statement about a NUMBER and would be nonsense next to a spell name --
    -- but the "3rd party" half still has to be said, for the same reason.
    ["3p-name"] = "3rd party name",
    -- `class` is the only field with more than one source at once: DB2 says
    -- which auras land, the tooltip says how the zone behaves, and both can be
    -- true of the same zone. See _effects().
    mixed = "game data + tooltip",

    -- === MECHANIC SOURCES ================================================
    --
    -- The words Danger:Mechanic can return. They live in THIS table rather than
    -- in a second one next to the plugins that render them, because the whole
    -- point of a single vocabulary is that "curated" cannot come to mean one
    -- thing on a radius panel and another on a route HUD. Added 2026-09-06 when
    -- the two M+ plugins started rendering mechanics: before that, `journal` and
    -- `desc+journal` were produced by Mechanic() and had NO word at all, so they
    -- rendered as "unknown" -- a derived call looking exactly like an absent one.
    --
    -- "owner" is knowledge, not measurement, and is worded so: the destination
    -- of a drop was never measured off anything, it is what someone who has done
    -- the fight says. See Danger:Mechanic.
    owner = "owner knowledge",
    journal = "dungeon journal",
    ["desc+journal"] = "tooltip + dungeon journal",
    -- A THIRD-PARTY BOSS MOD (LittleWigs, via aa/data/bossmods.lua). Separate
    -- from the two "3p" words above because those describe an imported evade
    -- addon's geometry set and this is a different third party making a
    -- different kind of claim -- but it still says "3rd party" out loud.
    ["3p-bossmod"] = "3rd party boss mod",
    -- A NAME borrowed from the third party out of a table keyed in a DIFFERENT
    -- ID SPACE from the thing being labelled (their casting/aura/missile tables
    -- against a live areatrigger). It is worth showing -- 23 of their 49 pending
    -- names exist in no table of ours, and trash is most of what kills you in a
    -- key -- but it may name a DIFFERENT ability than the one on the ground, and
    -- the word has to say that. See Danger.AbilityInfo's header.
    ["3p-name-x"] = "3rd party name, different id space",
}

function Danger.SourceWord(s)
    return SOURCE_WORD[s]
end

-- === classification ======================================================
--
-- The `class` tags out of aa/data/areatrigger_effects.lua, in words. The tag
-- vocabulary is CLOSED: an unrecognised tag is printed verbatim rather than
-- dropped, because a tag we do not recognise is still the generator telling us
-- something and silently swallowing it would hide the next vocabulary change.
local CLASS_WORD = {
    defensive = "absorb/avoidance",
    root = "root",
    vision = "reveals stealth",
    knockback = "knockback",
    friendly = "friendly to its caster",
    silence = "silence",
    interrupt = "interrupt",
    damage = "damage",
    heal = "heals",
    snare = "slow",
    summon = "summons",
    slowfall = "slow fall",
    disarm = "disarm",
    dot = "damage over time",
    buff = "buffs allies",
    cc = "crowd control",
    -- Description-derived (see DESCRIPTION-DERIVED CLASS above).
    trap = "arms and waits",
    pickup = "PICKUP -- walk onto it",
    -- Deliberately not worded as line of sight: it blocks TARGETING across its
    -- boundary and it is RELATIONAL -- inside-out is blocked as well as
    -- outside-in. It is a constraint for the targeting layer, not a hazard.
    notarget = "blocks targeting across its edge",
}

-- ClassText("damage dot root") -> "damage, damage over time, root"
-- nil in, nil out. An empty string is nil too -- a blank "why" is worse than
-- no "why", because it reads as "we checked and there is no reason".
function Danger.ClassText(class)
    if type(class) ~= "string" or class == "" then return nil end
    local out
    for tagName in string.gmatch(class, "%S+") do
        out = out or {}
        out[#out + 1] = CLASS_WORD[tagName] or tagName
    end
    if not out then return nil end
    return table.concat(out, ", ")
end

local function tag(src)
    if src == "user" then return " [yours]" end
    if src == "live" then return " [live]" end
    if src == "assumed" then return " [assumed]" end
    -- A third-party number is tagged even in the ONE-LINE summary. This is the
    -- shortest surface a value ever appears on, so if the marker is going to be
    -- dropped anywhere it would be here -- and here is exactly where a borrowed
    -- radius would otherwise read as our own.
    if src == "3p-measured" then return " [3rd party, measured]" end
    if src == "3p" then return " [3rd party, UNMEASURED]" end
    if src == "3p-name" then return " [3rd party]" end
    if src == "3p-name-x" then return " [3rd party, OTHER ID SPACE]" end
    if src == "3p-bossmod" then return " [3rd party boss mod]" end
    if src == "curated" then return " [measured by us]" end
    if src == "live-measured" then return " [live-measured]" end
    if src == "owner" then return " [owner]" end
    if src == "journal" or src == "desc+journal" then return " [journal]" end
    if src == "desc" then return " [tooltip]" end
    if src == "desc?" then return " [tooltip?]" end
    return ""
end

-- THE ONE PROVENANCE MARKER, EXPORTED. The M+ plugins paint provenance onto a
-- world label and a HUD line, and they must use THIS function rather than a
-- shortened copy of it: a marker that says "[3rd party, UNMEASURED]" on the
-- Lists panel and "[3p]" on a zone label is two vocabularies, and the second one
-- is always the one that quietly stops being maintained.
--
-- Returns "" for a source with no marker (game data, and unknown), which is the
-- deliberate asymmetry: an ordinary DB2 value is unmarked, and everything
-- borrowed, guessed or hand-entered is marked. Callers that want the long form
-- for a tooltip want Danger.SourceWord instead.
Danger.SourceTag = tag

-- ONE LINE of derived context for a list row. Deliberately short: the row it
-- sits under already shows the stored fields, and this line exists to answer
-- "and what does the game say about it".
--
-- UNKNOWN IS PRINTED AS "unknown". Never blank, never 0 -- a blank next to a
-- radius reads as safe and this file exists partly to stop that.
function Danger.RowText(p)
    if type(p) ~= "table" then return "" end
    local out = {}
    if p.name then out[#out + 1] = p.name .. tag(p.source.name) end
    out[#out + 1] = "r " .. (num(p.radius) and (num(p.radius) .. "yd") or "unknown")
        .. tag(p.source.radius)
    out[#out + 1] = (p.shape or "circle") .. tag(p.source.shape)
    out[#out + 1] = Danger.DurationText(p.dur) .. tag(p.source.dur)
    if p.period then
        out[#out + 1] = "tick " .. (num(p.period) or "?") .. "s" .. tag(p.source.period)
    end
    if p.dmg then
        out[#out + 1] = "dmg/tick " .. (num(p.dmg) or "?") .. tag(p.source.dmg)
    elseif p.pctDmg then
        out[#out + 1] = "dmg/tick % of max HP"
    else
        out[#out + 1] = "dmg/tick unknown"
    end
    if p.schoolText then out[#out + 1] = p.schoolText end
    -- WHY we would avoid it -- or, for `friendly`, why we would not.
    local why = Danger.ClassText(p.class)
    if why then out[#out + 1] = why end
    return table.concat(out, "  |  ")
end

local function line(t, label, value)
    t[#t + 1] = label .. ": " .. value
end

-- The full profile, for a tooltip. Says where every value came from and what
-- the damage numbers are NOT.
function Danger.DetailText(p)
    if type(p) ~= "table" then return "" end
    local s, t = p.source, {}

    line(t, "Spell", tostring(p.spellId or "unknown"))
    line(t, "Radius", (num(p.radius) and (num(p.radius) .. " yd") or "unknown")
        .. " (" .. (SOURCE_WORD[s.radius] or "unknown") .. ")")
    local shape = (p.shape or "circle") .. " (" .. (SOURCE_WORD[s.shape] or "unknown") .. ")"
    if p.shapeRaw then shape = shape .. " -- declared " .. p.shapeRaw end
    line(t, "Shape", shape)
    -- THEIR note, verbatim and unedited. Several of these say in plain words
    -- that the number is an estimate that still needs on-site calibration; a
    -- panel that printed the number and swallowed the caveat would be doing the
    -- laundering this whole file exists to prevent.
    -- The FROM label is not decoration. Their note may be filed under their
    -- aura or casting table, which is a different key space from the live
    -- areatrigger this profile describes, and a reader has to be able to see
    -- that before acting on it.
    if p.radiusNote then
        line(t, "Radius note (3rd party, their " .. tostring(p.radiusNoteFrom or "?")
            .. " table)", p.radiusNote)
    end
    -- A CONTRADICTION IS NOT A FOOTNOTE. Either the zone grows, or the field we
    -- read has moved -- both are things a person looking at this panel needs to
    -- know, and neither is something this file may decide on their behalf.
    if p.radiusLive then
        line(t, "Live object DISAGREES",
            string.format("reads %s yd against the %s value of %s yd, %d time(s)"
                .. " -- either the effect grows or the read has drifted",
                num(p.radiusLive) or "?", tostring(SOURCE_WORD[p.radiusLiveVsFrom]
                    or p.radiusLiveVsFrom or "?"),
                num(p.radiusLiveVs) or "?", p.radiusLiveN or 0))
    end
    if p.shapeNote and p.shapeNote ~= p.radiusNote then
        line(t, "Shape note (3rd party, their " .. tostring(p.shapeNoteFrom or "?")
            .. " table)", p.shapeNote)
    end
    if p.width and p.length and not p.halfWidth then
        line(t, "Footprint", (num(p.width) or "?") .. " yd wide x "
            .. (num(p.length) or "?") .. " yd long")
    elseif p.length and not (p.coneHalf or p.halfWidth) then
        -- A cone with a reach and NO angle. Say the angle is missing rather
        -- than printing a length that reads like a full description.
        line(t, "Cone", (num(p.length) or "?") .. " yd reach, ANGLE UNKNOWN")
    end
    if p.coneHalf then
        line(t, "Cone", string.format("half-angle %.2f rad, length %s yd%s",
            p.coneHalf, num(p.length) or "?", p.rearCone and ", REAR arc" or ""))
    elseif p.halfWidth then
        line(t, "Rect", (num(p.halfWidth) or "?") .. " yd half-width, "
            .. (num(p.length) or "?") .. " yd long")
    end
    line(t, "Duration", Danger.DurationText(p.dur)
        .. " (" .. (SOURCE_WORD[s.dur] or "unknown") .. ")")
    line(t, "Ticks", p.period and ((num(p.period) or "?") .. "s apart") or "unknown")

    if p.dmg then
        line(t, "Damage per tick", (num(p.dmg) or "?") .. " base points"
            .. (p.dmgHi and (" (up to " .. (num(p.dmgHi) or "?") .. " on a harder difficulty)") or "")
            .. " (" .. (SOURCE_WORD[s.dmg] or "unknown") .. ")")
    elseif p.pctDmg then
        line(t, "Damage per tick", "a PERCENT of max health -- dangerous regardless of size")
    else
        line(t, "Damage per tick", "unknown -- the client has no damage row for this spell")
    end
    if p.hit then
        line(t, "Damage on contact", (num(p.hit) or "?") .. " base points"
            .. (p.hitHi and (" (up to " .. (num(p.hitHi) or "?") .. ")") or ""))
    end
    if p.kind then line(t, "Type", p.kind) end
    if p.amountFrom == "ref" then
        line(t, "Amount source", "quoted from spell " .. tostring(p.amountFromId)
            .. "'s tooltip -- the weakest of the client-side links")
    elseif p.amountFrom == "via" then
        line(t, "Amount source", "triggered spell " .. tostring(p.amountFromId))
    end
    if p.schoolText then line(t, "School", p.schoolText) end
    local why = Danger.ClassText(p.class)
    if why then
        line(t, "Why", why .. " (" .. (SOURCE_WORD[s.class] or "unknown") .. ")")
    else
        line(t, "Why", "unknown -- the client data does not say what this does")
    end
    if p.harmful == true then
        line(t, "Harmful", "yes (" .. (SOURCE_WORD[s.harmful] or "unknown") .. ")")
    elseif p.harmful == false then
        line(t, "Harmful", "no -- YOU marked this as not damaging")
    else
        line(t, "Harmful", "UNKNOWN -- treat as possibly dangerous")
    end

    if p.x then
        line(t, "Position", string.format("%.1f, %.1f, %.1f (live)", p.x, p.y, p.z or 0))
    end
    if p.creator then
        line(t, "Creator", (p.creatorName and (p.creatorName .. "  ") or "") .. p.creator)
    end
    if p.hostile == true then line(t, "Owner", "ENEMY (live)")
    elseif p.hostile == false then line(t, "Owner", "friendly (live)")
    elseif p.x then line(t, "Owner", "unknown -- not treated as hostile") end

    t[#t + 1] = ""
    t[#t + 1] = "Damage figures are PRE-SCALING base points from the game files,"
    t[#t + 1] = "not health. They rank severity; they cannot say whether a hit"
    t[#t + 1] = "kills, and they are not comparable between expansions."
    t[#t + 1] = "Only 12.4% of ground effects carry any damage number at all --"
    t[#t + 1] = "the rest are server-side. Unknown is not safe."
    t[#t + 1] = "Position and creator exist only for a trigger on the ground now."
    return table.concat(t, "\n")
end

return Danger
