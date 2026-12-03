-- aa/systems/classic_spellbind.lua
-- AA.ClassicSpells:Bind -- Awful Spell objects that FOLLOW YOUR LEVEL.
--
-- === THE PROBLEM ========================================================
--
-- Awful builds a Spell object ONCE, at load:
--
--     shadowBolt = Spell(686)
--
-- On Classic that id is rank 1 forever. A rotation written at level 3 is still
-- casting rank 1 Shadow Bolt at 20, silently, for a fraction of the damage.
-- Owner is levelling 20 -> 30 over the next fortnight, so "regenerate and
-- redeploy every few levels" is not a design.
--
-- === WHY MUTATING IN PLACE IS THE RIGHT FIX =============================
--
-- The obvious approach -- rebuild the Spell objects on level-up -- does not
-- work: a rotation captures them as locals at file scope, so replacing the
-- table entries leaves every reference pointing at the old object.
--
-- But `id` is a TRAIT, not a stored field (aa/ported/utils/Spell.lua:521):
--
--     id = function(spell) return spell.pointer end
--
-- So writing `spell.pointer` changes what `spell.id` reports, and EVERY
-- existing reference sees it -- locals, upvalues, the spellsByID index, all of
-- it. One assignment per spell, no rebuild, nothing stale.
--
-- === USAGE ==============================================================
--
--     local S = AA.ClassicSpells:Bind({
--         shadowBolt = "Shadow Bolt",
--         immolate   = { "Immolate", { damage = "magic" } },
--     })
--     S.shadowBolt:Cast(target)
--
-- Returns a table of Spell objects. They are re-pointed on PLAYER_LEVEL_UP, so
-- the rotation never asks about ranks at all.
--
-- A SPELL THE CHARACTER CANNOT CAST YET still gets an object, pointed at rank
-- 1's id with `learned` false. It has to exist -- the rotation holds a
-- reference from load -- and rank 1 is the only honest placeholder, since that
-- is what it will become. Check `S.corruption.learned` before casting, or let
-- the cast fail; both are safe.
local Host, AA = ...

local CS = AA.ClassicSpells
if not CS then return end

local bound = {}        -- { spellObj, name } for everything Bind has produced
local frame

-- Point one Spell object at the right rank for the current level.
local function repoint(entry)
    local obj, name = entry[1], entry[2]
    local id = CS:Id(name)
    if id then
        obj.pointer = id
        obj.learned = true
        return true
    end
    -- Not learned yet. Leave the object pointing where it was (rank 1) and say
    -- so, rather than nil the pointer -- a nil id turns every downstream
    -- `spell.id == x` into a silent false instead of an obvious "cannot cast".
    obj.learned = false
    return false
end

function CS:Repoint()
    local n = 0
    for i = 1, #bound do
        if repoint(bound[i]) then n = n + 1 end
    end
    if AA.Log then
        AA.Log:Debug("ClassicSpells", "re-pointed %d/%d spell(s) for level %s",
            n, #bound, tostring(select(2, self:_sync())))
    end
    return n
end

-- defs: { localName = "Spell Name" } or { localName = { "Spell Name", opts } }
function CS:Bind(defs)
    local out = {}
    if type(defs) ~= "table" then return out end

    local Spell = AA.Engine and AA.Engine.Spell
    if not Spell then
        -- The engine is what provides Spell(); without it there is nothing to
        -- bind to. Say so once rather than returning a table of nils that fails
        -- confusingly on first cast.
        if AA.Log then
            AA.Log:Error("ClassicSpells", "Bind called before the engine loaded: "
                .. "AA.Engine.Spell is nil, no spells were created.")
        end
        return out
    end

    for key, def in pairs(defs) do
        local name, opts
        if type(def) == "table" then name, opts = def[1], def[2] else name = def end
        -- FIRST RANK AS THE SEED. Every chain has one, it is a real castable id,
        -- and repoint() moves it immediately -- so the object is never wrong for
        -- longer than the constructor takes.
        local ranks = CS:Ranks(name)
        local seed = (ranks and ranks[1] and ranks[1][2]) or CS:Id(name)
        if seed then
            local obj = Spell(seed, opts)
            obj.classicName = name
            bound[#bound + 1] = { obj, name }
            repoint(bound[#bound])
            out[key] = obj
        elseif AA.Log then
            -- A name with no chain at all. Measured on the owner's client:
            -- "Curse of Agony" is a real level 8 Warlock spell that
            -- SkillLineAbility does not carry under its class mask. So this is
            -- a real case, not a typo guard.
            AA.Log:Warn("ClassicSpells", "no rank chain for '%s', not bound. "
                .. "The rotation must handle it being absent.", tostring(name))
        end
    end
    return out
end

-- === WHEN TO RE-POINT ===================================================
--
-- PLAYER_LEVEL_UP is the event that matters. PLAYER_ENTERING_WORLD covers the
-- reload/zone case where a level was gained while the engine was not loaded.
--
-- LEVEL_UP FIRES BEFORE THE SPELL IS IN THE BOOK, so a repoint on that event
-- alone can read the old rank. The delayed pass is not belt-and-braces: it is
-- the one that actually lands. Both run, cheaply -- re-pointing is one table
-- write per spell.
if not frame then
    frame = CreateFrame("Frame")
    frame:RegisterEvent("PLAYER_LEVEL_UP")
    frame:RegisterEvent("PLAYER_ENTERING_WORLD")
    -- LEVELLING IS NOT THE ONLY WAY TO GAIN A SPELL. Now that Id() resolves
    -- against the spellbook rather than the level table, visiting a trainer
    -- changes the answer without the level changing -- so the cache has to drop
    -- on the learn events too, or a freshly trained rank stays invisible until
    -- the next ding. pcall'd individually: an event name this client does not
    -- know throws on RegisterEvent and would take the whole handler with it.
    for _, ev in ipairs({ "SPELLS_CHANGED", "LEARNED_SPELL_IN_SKILL_LINE",
                          "LEARNED_SPELL_IN_TAB" }) do
        pcall(frame.RegisterEvent, frame, ev)
    end
    frame:SetScript("OnEvent", function(_, event)
        CS._cache = {}          -- the level changed; every cached answer is stale
        CS:Repoint()
        if event == "PLAYER_LEVEL_UP" and C_Timer and C_Timer.After then
            C_Timer.After(2, function()
                CS._cache = {}
                CS:Repoint()
            end)
        end
    end)
end

return CS
