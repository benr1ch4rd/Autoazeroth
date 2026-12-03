-- aa/systems/target_priority.lua -- AA.TargetPriority
--
-- WHO TO HIT FIRST WHEN SEVERAL THINGS ARE ON US (classic_beta). Live 2026-11-09, Idont (L13
-- troll hunter, Boar L6), fourth death to the same Burning Blade pair: a Burning Blade
-- Apprentice L11 (the caster doing the damage) and its Voidwalker Minion L11, 4-5 yd apart.
-- Health 100 -> 0 over ~21 s while the MINION went 100 -> 20% and the APPRENTICE stayed at
-- 100%: every pick (Defend:Choose = lowest HP, the quest engine's nearest attacker, the
-- actor's "keep whatever is targeted") landed on the summoned body, never on the master.
--
-- THE ORDER (pure, no game reads):
--   tier 1  a non-summoned CASTER / ranged mob (name words, or casting / channelling now)
--           within REACH_YD (40) -- the damage dealer
--   tier 2  everything else, melee mobs and unknowns (unchanged order among themselves)
--   tier 3  a SUMMONED MINION (Voidwalker / Imp / Felhunter / Succubus Minion, Water
--           Elemental, Spirit Wolf, totems) -- LAST, but only ever demoted while a tier 1 or 2
--           alternative exists: alone it is picked like anything else.
-- Within a tier the caller's own key (lowest hp, nearest...) decides; a missing key keeps the
-- caller's list order. A name that does not read is tier 2 = the old behaviour (a nil is a
-- question, never a verdict).
--
-- The pet engages the minion (the body), we shoot the caster: nothing here sends the pet.

local Host, AA = ...
local TP = {}
if AA then AA.TargetPriority = TP end

TP.REACH_YD = 40

local CASTER_WORDS = { "apprentice", "warlock", "shaman", "acolyte", "sorcerer", "sorceress",
    "conjurer", "invoker", "summoner", "mage", "priest", "priestess", "necromancer", "witch",
    "enchantress", "shadowmage", "seer", "oracle", "cultist", "channeler", "chanter" }
local MINION_WORDS = { "minion", "totem", "spirit wolf", "water elemental", "felhunter",
    "succubus", "voidwalker" }

local function words(l, list)
    for i = 1, #list do
        if l:find("%f[%a]" .. list[i] .. "%f[%A]") then return true end
    end
    return false
end

-- "minion" | "caster" | "melee" | nil (cannot tell). `casting` true = casting / channelling
-- right now (a definite true only; nil / false adds nothing).
function TP.Classify(name, casting)
    if type(name) ~= "string" or name == "" then
        if casting == true then return "caster" end
        return nil
    end
    local l = " " .. name:lower():gsub("[%-']", " ") .. " "
    if words(l, MINION_WORDS) then return "minion" end
    if casting == true or words(l, CASTER_WORDS) then return "caster" end
    return "melee"
end

local function tierOf(kind, dist)
    if kind == "minion" then return 3 end
    if kind == "caster" and (type(dist) ~= "number" or dist <= TP.REACH_YD) then return 1 end
    return 2
end

-- entries: { { name=, casting=, dist=, key=number|nil, ... } .. } (any other fields ride along).
-- -> a NEW array, best first. Stable.
function TP.Rank(entries)
    local out = {}
    if type(entries) ~= "table" then return out end
    for i = 1, #entries do
        local e = entries[i]
        if type(e) == "table" then
            e._kind = TP.Classify(e.name, e.casting)
            e._tier = tierOf(e._kind, e.dist)
            e._ord = i
            out[#out + 1] = e
        end
    end
    table.sort(out, function(a, b)
        if a._tier ~= b._tier then return a._tier < b._tier end
        local ka, kb = a.key, b.key
        if type(ka) == "number" and type(kb) == "number" and ka ~= kb then return ka < kb end
        return a._ord < b._ord
    end)
    return out
end

-- The pick. -> best entry, note (a sentence when a summoned minion was passed over for its
-- master, else nil). One entry or none = that entry / nil, no note.
function TP.Pick(entries)
    local r = TP.Rank(entries)
    local best = r[1]
    if not best then return nil end
    local note
    if best._tier == 1 or best._tier == 2 then
        local ign = {}
        for i = 2, #r do if r[i]._tier == 3 then ign[#ign + 1] = tostring(r[i].name or "?") end end
        if #ign > 0 then
            note = ("target: %s %s first (minion %s ignored)"):format(
                best._tier == 1 and "caster" or "mob", tostring(best.name or "?"), table.concat(ign, ", "))
        elseif best._tier == 1 and #r > 1 then
            note = ("target: caster %s first"):format(tostring(best.name or "?"))
        end
    end
    return best, note
end

-- Should the unit we HOLD (entry with held = true in `entries`) be dropped for another?
-- Only for a strictly better tier: a held minion with a master alive, or a held melee mob with
-- a caster on us. -> the better entry, note; or nil (keep what we hold / cannot tell).
function TP.Switch(entries)
    if type(entries) ~= "table" then return nil end
    local held
    for i = 1, #entries do if type(entries[i]) == "table" and entries[i].held then held = entries[i] end end
    if not held then return nil end
    local best, note = TP.Pick(entries)
    if not best or best == held or best._tier >= held._tier then return nil end
    if held._tier == 3 then
        note = ("target: caster %s first (minion %s ignored)"):format(tostring(best.name or "?"), tostring(held.name or "?"))
    else
        note = ("target: caster %s first (%s left)"):format(tostring(best.name or "?"), tostring(held.name or "?"))
    end
    return best, note
end

-- === ONE OWNER, WITH HYSTERESIS (live 2026-11-09, Gazz'uz + Voidwalker Minion + Felweaver) ===
-- A stateless pick every tick FLIP-FLOPPED between the caster, a Fanatic and the next caster as
-- the engaged list changed from tick to tick: five Hunter's Marks, shots spread over three
-- targets, none died. Decide() keeps the current target until
--   (a) it is gone / dead,
--   (b) it is invalid: out of shooting reach (> REACH_YD) for OUT_S, or line of sight blocked > LOS_S,
--   (c) a STRICTLY higher tier unit is within SWITCH_YD AND MIN_HOLD_S passed since the last switch
--       AND ours is not below KEEP_HP percent health (a summoned minion is always replaceable).
-- Within a tier nothing switches (focus fire: the key is lowest health when the first pick is made).
-- A target missing from one list reading is held for GONE_S (lists flicker) before it counts as gone.
-- Shared by the quest engine pick and Defend, so the two cannot fight.
TP.MIN_HOLD_S, TP.SWITCH_YD, TP.KEEP_HP, TP.GONE_S, TP.OUT_S, TP.LOS_S = 4, 15, 50, 1.5, 12, 3
TP.state = {}
function TP.Reset() TP.state = {}; TP.ownerAt = nil end

-- Adopt a target chosen elsewhere (Defend after its own write; a target the player holds).
function TP.Adopt(guid, obj, name, now)
    if type(guid) ~= "string" then return end
    local st = TP.state
    if st.cur and st.cur.guid == guid then st.cur.obj = obj or st.cur.obj; return end
    st.cur = { guid = guid, since = now or 0, obj = obj, name = name }
end

-- entries: { guid=, obj=, name=, casting=, dist=, hp=percent|nil, los=false|nil }. -> entry, note
-- (the entry to hold; note only on a switch / first pick). nil = nothing to hold. A grace entry
-- (grace = true, carrying only guid/obj/name) means "our target dropped off the list a moment ago".
function TP.Decide(entries, now, heldGuid)
    local st = TP.state
    if type(entries) ~= "table" then return nil end
    for _, e in ipairs(entries) do
        if type(e) == "table" then e.key = (type(e.hp) == "number") and e.hp or e.dist end
    end
    local ranked = TP.Rank(entries)
    local best = ranked[1]
    if not best then st.cur = nil; return nil end
    if type(heldGuid) == "string" and (not st.cur or st.cur.guid ~= heldGuid) then
        st.cur = { guid = heldGuid, since = now - TP.MIN_HOLD_S }
    end
    local function take(e, note)
        st.cur = { guid = e.guid, since = now, obj = e.obj or e.u, name = e.name, hp = e.hp }
        return e, note
    end
    if not st.cur then
        local _, n = TP.Pick(entries)
        return take(best, n)
    end
    local cur
    for _, e in ipairs(ranked) do if e.guid == st.cur.guid then cur = e; break end end
    if not cur then
        st.cur.goneAt = st.cur.goneAt or now
        if (now - st.cur.goneAt) < TP.GONE_S and st.cur.obj then
            return { guid = st.cur.guid, obj = st.cur.obj, u = st.cur.obj, name = st.cur.name, grace = true }
        end
        local why = (type(st.cur.hp) == "number" and st.cur.hp <= 25) and "died" or "gone"
        return take(best, ("switch: %s %s -> %s"):format(tostring(st.cur.name or "target"), why, tostring(best.name or "?")))
    end
    st.cur.goneAt = nil
    st.cur.obj, st.cur.name, st.cur.hp = cur.obj or cur.u or st.cur.obj, cur.name or st.cur.name, cur.hp
    -- (b) invalid
    if type(cur.dist) == "number" and cur.dist > TP.REACH_YD then
        st.cur.outAt = st.cur.outAt or now
    else
        st.cur.outAt = nil
    end
    if cur.los == false then st.cur.losAt = st.cur.losAt or now else st.cur.losAt = nil end
    local alt = best
    if alt == cur then
        alt = nil
        for _, e in ipairs(ranked) do
            if e ~= cur and not (type(e.dist) == "number" and e.dist > TP.REACH_YD) then alt = e; break end
        end
    end
    if alt then
        if st.cur.outAt and (now - st.cur.outAt) >= TP.OUT_S then
            return take(alt, ("switch: %s out of reach -> %s"):format(tostring(cur.name or "target"), tostring(alt.name or "?")))
        end
        if st.cur.losAt and (now - st.cur.losAt) >= TP.LOS_S then
            return take(alt, ("switch: %s out of sight -> %s"):format(tostring(cur.name or "target"), tostring(alt.name or "?")))
        end
    end
    if best ~= cur then
        -- (c) a strictly higher tier, close, after the hold; never leave a nearly dead non-minion
        if best._tier < cur._tier and (now - st.cur.since) >= TP.MIN_HOLD_S
                and type(best.dist) == "number" and best.dist < TP.SWITCH_YD
                and (cur._tier == 3 or not (type(cur.hp) == "number" and cur.hp <= TP.KEEP_HP)) then
            return take(best, ("switch: higher tier %s %.0f yd (%s left)"):format(
                tostring(best.name or "?"), best.dist, tostring(cur.name or "?")))
        end
    end
    return cur
end

-- === DO NOT CHASE A FEARED ENEMY WHILE ANOTHER ONE STANDS NEARBY (tester, 2026-11-09) ======
--
-- "Stop trying to chase after feared enemies when there is another enemy nearby that you can
-- attack instead." A feared mob runs blind for the length of the Fear; walking after it drags
-- the warlock away from the fight and into new packs. Pure:
--   cur    = { guid, feared = true|false|nil }        the held target
--   others = list of { guid, d, hostile, attackable, dead, feared }
--   opts   = { radius = 30 }
-- Returns the entry to switch to (nearest hostile, attackable, living, NOT feared, within the
-- radius), or nil = keep the target as it is. A nil is a question: only `cur.feared == true`
-- ever switches; a candidate whose hostile / attackable / feared / distance reads are missing
-- is never chosen. The feared read is the framework's combat-log trait (true / false / nil): a
-- candidate that is definitely feared is skipped; one whose read is nil may be chosen (the log is
-- then not attached, and the held target could not have read true either).
TP.FEAR_SWITCH_YD = 30
function TP.FearSwitch(cur, others, opts)
    if type(cur) ~= "table" or cur.feared ~= true then return nil end
    if type(others) ~= "table" then return nil end
    local radius = tonumber(type(opts) == "table" and opts.radius) or TP.FEAR_SWITCH_YD
    local best, bestD
    for i = 1, #others do
        local o = others[i]
        if type(o) == "table" and o.guid ~= nil and o.guid ~= cur.guid
            and o.hostile == true and o.attackable == true and o.dead == false
            and o.feared ~= true and type(o.d) == "number" and o.d <= radius
            and (not bestD or o.d < bestD) then
            best, bestD = o, o.d
        end
    end
    return best
end

return TP
