-- aa/data/petbattle.lua
-- Pet battle encounter registry. AA.PetBattleData.Encounters is a LIST of
-- Xu-Fu-strategy-shaped entries (see docs/superpowers/specs/2026-08-18-
-- petbattle-bakhushek-powerlevel-design.md section [13]), not one hard-coded
-- target. It SHIPS EMPTY: the battle masters are content, sold as packs that
-- the free Pet Battles script discovers (aa/packs/petbattle/<slug>/
-- encounters.lua, loaded by LoadPacks below). A free user simply has no
-- masters to pick -- the panel says "No battle masters configured." and the
-- FSM idles; nothing errors.
--
-- team = speciesIDs in slot order (aa/systems/pb_api.lua's ResolvePetRef also
-- accepts a creatureID or a pet name; the registry itself always stores
-- speciesIDs -- see [13.7]-[13.9] for why).
--
-- Shipped strategies live in packs. User-added strategies (future work, [13.4])
-- live in AA.Config so a deploy never eats a user's own additions; Lookup is
-- meant to check the user's config first and the pack-loaded table second.
local Host, AA = ...

AA.PetBattleData = {
    Encounters = {},
    -- DEPRECATED, kept as an alias so an out-of-tree caller does not break: the
    -- healer is a property of each encounter. LoadPacks points it at the first
    -- loaded master's healer (Bakhushek's Tirren when the Dragon Isles pack is
    -- installed), so the two can never disagree. Read only as a last-resort
    -- fallback by PetBattle:Healer when no encounter is selected.
    Healer = nil,
}

-- LoadPacks() -> number of encounters added.
--
-- Reads encounters.lua of every petbattle pack this client may use
-- (AA.ContentPacks:List applies flavour and entitlement) through AA.ReadSource,
-- which works on a delivered install where a raw ReadFile does not. The file is
-- run under an EMPTY environment: it is data, and setfenv(f, {}) keeps a pack
-- from reaching AA or any global. An entry whose key is already present is
-- skipped, so calling this twice -- or two packs naming the same master -- adds
-- nothing the second time. A pack whose encounters.lua fails to read, compile
-- or run is skipped with a Warn naming it; it never takes the registry down.
function AA.PetBattleData:LoadPacks()
    local CP = AA.ContentPacks
    if not (CP and CP.List and AA.ReadSource) then return 0 end
    local have = {}
    for _, enc in ipairs(self.Encounters) do
        if enc.key ~= nil then have[enc.key] = true end
    end
    local added = 0
    for _, pack in ipairs(CP:List("petbattle")) do
        local path = pack.dir .. "/encounters.lua"
        -- Each failure names WHY and WHICH pack. A pack is on this client only
        -- because its owner bought it, so a silent skip is paid content
        -- vanishing without a trace.
        local okR, src = pcall(AA.ReadSource, path)
        local f, err
        if not okR or type(src) ~= "string" or src == "" then
            err = "unreadable"
        else
            f, err = loadstring(src, "=" .. path)
            if not f then err = "does not compile: " .. tostring(err) end
        end
        local ok, list = false, err
        if f then
            setfenv(f, {})
            ok, list = pcall(f)
            if not ok then list = "error running it: " .. tostring(list)
            elseif type(list) ~= "table" then
                ok, list = false, "returned " .. type(list) .. ", not a table"
            end
        end
        if ok then
            for _, enc in ipairs(list) do
                if type(enc) == "table" and type(enc.key) == "string" and not have[enc.key] then
                    have[enc.key] = true
                    self.Encounters[#self.Encounters + 1] = enc
                    added = added + 1
                end
            end
        elseif AA.Log and AA.Log.Warn then
            pcall(AA.Log.Warn, AA.Log, "PetBattle", "pack %s (%s): encounters.lua skipped -- %s",
                tostring(pack.slug), tostring(pack.dir), tostring(list))
        end
    end
    if self.Healer == nil and self.Encounters[1] then
        self.Healer = self.Encounters[1].healer
    end
    return added
end

-- A pack bought this session (AA.Entitlements:Refresh fires ENTITLEMENTS_CHANGED
-- when the owned set changes) adds its masters without a /reload. ADDITIVE
-- ONLY, like the boot run: a master already loaded is never removed here --
-- revocation takes effect at the next reload, never mid-session.
if AA.Events and AA.Events.On then
    AA.Events:On("ENTITLEMENTS_CHANGED", function()
        pcall(function() AA.PetBattleData:LoadPacks() end)
    end)
end

-- Lookup(npcId) -> the encounter entry whose npc field matches, or nil.
function AA.PetBattleData.Lookup(npcId)
    if npcId == nil then return nil end
    for _, enc in ipairs(AA.PetBattleData.Encounters) do
        if enc.npc == npcId then return enc end
    end
    return nil
end

return AA.PetBattleData
