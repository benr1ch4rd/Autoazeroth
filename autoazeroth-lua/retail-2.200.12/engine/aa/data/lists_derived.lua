-- aa/data/lists_derived.lua
-- Lists whose defaults are DERIVED from other lists, at load time.
--
-- Loaded LAST of the lists_* files -- after lists_generated.lua -- because a
-- derived list has to see the final merged state of the list it derives from.
-- Loaded earlier it would copy the curated rows and silently miss every
-- machine-derived one (pve_dispels alone would lose 35 of its 98).
--
-- Nothing here invents data. Each entry below is a projection of a list that
-- already shipped, and the projection rule is stated with the reason it is that
-- rule and not another.
local Host, AA = ...

AA.ListDefaults = AA.ListDefaults or {}

-- === devour_magic_dispel_list =============================================
--
-- Warlock Demonology reads Friendly Dispel List only in Custom List mode.
-- The other choices use automatic dispels or allow all.
--
-- The empty default is intentional. In the
-- original Demonology rotation:
-- the purge list has `defaultList = {}`, while its sibling felravager_purge_spell_list
-- ten lines later ships 24 entries. One author, one file, two choices.
--
-- Seed the custom list with the automatic mode's candidates. Otherwise
-- selecting Custom List silently disables the Felhunter's dispel.
--
-- Devour Magic can only remove magic effects. The automatic dispel selects
-- pvp_dispels or pve_dispels and looks up bySchool in aura_dispel.lua.
-- Seed the custom list with the magic entries from both lists.
--
-- BOTH lists, unioned. The engine picks pvp_dispels or pve_dispels per context, but
-- this rotation has ONE list for both, so the union is what it could ever need.
--
-- Values are `{}` -- the consumer tests membership and one optional field
-- (`V_2.combatOnly`), and reads nothing else. `rank` is deliberately not carried
-- across: it orders the engine's own dispel picker and means nothing here.
--
-- MASTER PROFILE ONLY. AA.ListDefaults feeds the read-only Master profile; a
-- user profile got its COPY when it was created, so nobody's edited list is
-- touched by this.
local function addMagicRows(src, out)
    if type(src) ~= "table" then return 0 end
    local n = 0
    for id, entry in pairs(src) do
        if type(entry) == "table" and entry.school == "magic" and out[id] == nil then
            out[id] = {}
            n = n + 1
        end
    end
    return n
end

if AA.ListDefaults.devour_magic_dispel_list == nil then
    local out = {}
    local fromPve = addMagicRows(AA.ListDefaults.pveDispels, out)
    local fromPvp = addMagicRows(AA.ListDefaults.pvpDispels, out)
    AA.ListDefaults.devour_magic_dispel_list = out
    if AA.Log then
        AA.Log:Debug("Lists", "devour_magic_dispel_list derived: %d magic rows (%d pve + %d pvp)",
            fromPve + fromPvp, fromPve, fromPvp)
    end
end

return AA.ListDefaults
