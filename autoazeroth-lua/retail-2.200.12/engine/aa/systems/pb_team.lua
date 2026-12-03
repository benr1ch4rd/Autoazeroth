-- aa/systems/pb_team.lua
-- Pet team + ability loadout loader for an AA.PetBattleData encounter.
--
-- Team.Load(encounter) does three things, in order:
--   1. Resolve every team ref (speciesID / creatureID / name) to a speciesID,
--      then to the BEST owned copy's petID (AA.PBApi.ResolvePetRef then
--      SpeciesToPetID). If ANY pet fails to resolve, the WHOLE load fails --
--      a part-loaded team fights short-handed and loses, so nothing is
--      written until every slot is known good. See design spec [13.7].
--   2. Derive the per-pet ability loadout from the encounter's script text --
--      never from a declared/typed loadout. For each pet, for each spell
--      index 1-3, the two candidates are the pet's ability-list positions i
--      and i+3: exactly one referenced by the script -> equip it; neither
--      referenced -> leave the slot alone; BOTH referenced -> refuse and
--      record a conflict warning. See design spec [13.3].
--   3. Apply idempotently: SetLoadOut only when the client disagrees, SetAbility
--      only when the client disagrees. Every write is a protected call --
--      firing it every fight for no reason is waste, and on a live client
--      each one is also a taint-boundary hop worth avoiding when unneeded.
--
-- Also implements design spec [13.10]: a 2-pet team whose script contains
-- change(next) (or a bare change() with no explicit index) gets a warning
-- naming slot 3's current occupant, because change(next) does not know which
-- pets belong to the strategy and will swap into whatever is sitting there.
local Host, AA = ...

local Team = {}

-- Spell index 1 chooses between ability-list positions 1 and 4, index 2
-- between 2 and 5, index 3 between 3 and 6. Measured, design spec section
-- [13.3]/Phase 0 Q5.
local INDEX_POSITIONS = { { 1, 4 }, { 2, 5 }, { 3, 6 } }

local function log(fmt, ...)
    if AA.Log then AA.Log:Info("PBTeam", fmt, ...) end
end

-- Collect every ability id an encounter's script references inside a use(...)
-- call, e.g. "use(Illuminate:460)" -> { [460]=true }. Pure text scan; does
-- not need the script to compile, so a derivation can still report something
-- useful even if the script has other problems.
local function scriptAbilityIds(scriptText)
    local ids = {}
    if type(scriptText) ~= "string" then return ids end
    for useBody in scriptText:gmatch("use%(([^%)]*)%)") do
        for numStr in useBody:gmatch(":(%d+)") do
            local n = tonumber(numStr)
            if n then ids[n] = true end
        end
    end
    return ids
end

-- Resolve every team entry to { speciesID, petID, ref }. Returns the resolved
-- list and a list of "slot N (ref): reason" failure strings (empty on full
-- success). Never partial: caller decides whether to proceed only when
-- #failures == 0.
local function resolveTeam(api, teamRefs)
    local resolved, failures = {}, {}
    for slot = 1, #teamRefs do
        local ref = teamRefs[slot]
        local speciesID, err = api.ResolvePetRef(ref)
        if not speciesID then
            failures[#failures + 1] = string.format("slot %d (%s): %s", slot, tostring(ref), tostring(err))
        else
            local petID, perr = api.SpeciesToPetID(speciesID)
            if not petID then
                failures[#failures + 1] = string.format(
                    "slot %d (%s, species %d): %s", slot, tostring(ref), speciesID, tostring(perr))
            else
                resolved[slot] = { speciesID = speciesID, petID = petID, ref = ref }
            end
        end
    end
    return resolved, failures
end

-- Derive the wanted ability at each spell index for one pet, per the
-- conflict/leave-alone/equip rule above. Returns { [index] = abilityID } and
-- appends any conflict message to `warnings`.
local function deriveWanted(api, slot, speciesID, scriptIds, warnings)
    local abilityList = api.AbilityList(speciesID)
    local wanted = {}
    for index = 1, 3 do
        local pair = INDEX_POSITIONS[index]
        local idA, idB = abilityList[pair[1]], abilityList[pair[2]]
        local inA = idA ~= nil and scriptIds[idA] == true
        local inB = idB ~= nil and scriptIds[idB] == true
        if inA and inB then
            warnings[#warnings + 1] = string.format(
                "slot %d species %d: ability conflict at spell index %d -- both %s and %s appear in the script; leaving as-is",
                slot, speciesID, index, tostring(idA), tostring(idB))
        elseif inA then
            wanted[index] = idA
        elseif inB then
            wanted[index] = idB
        end
        -- neither referenced -> leave whatever is equipped, no entry
    end
    return wanted
end

-- Apply one slot's pet + ability writes idempotently. Returns nothing; all
-- effects are through api.SetLoadOut / api.SetAbility.
local function applySlot(api, slot, petID, wanted)
    local currentPetID = api.GetLoadOutPetID(slot)
    if currentPetID ~= petID then
        api.SetLoadOut(slot, petID)
    end
    for index = 1, 3 do
        local wantID = wanted[index]
        if wantID then
            local currentID = api.AbilityIndexOf(slot, index)
            if currentID ~= wantID then
                api.SetAbility(slot, index, wantID)
            end
        end
    end
end

-- If the team has only 2 pets and the script can reach change(...), slot 3's
-- current occupant is a live swap target the strategy never chose. Warn and
-- name it -- see design spec [13.10].
local function warnAboutUnmanagedSlot3(api, teamSize, scriptText, warnings)
    if teamSize ~= 2 then return end
    if type(scriptText) ~= "string" or not scriptText:find("change%(") then return end
    local occupant = api.GetLoadOutPetID(3)
    if not occupant then return end
    local name, level = "an unknown pet", 0
    if api.JournalPetInfo then
        local info = api.JournalPetInfo(occupant)
        if info then
            name = info.name or name
            level = info.level or level
        end
    end
    warnings[#warnings + 1] = string.format(
        "slot 3 holds %s (level %d), which is not part of this strategy -- change(next) can swap into it",
        tostring(name), level)
end

-- Load `encounter` (an AA.PetBattleData encounter entry: .team, .script).
-- === READ-ONLY TEAM PREVIEW (owner 2026-08-19) ===========================
--
-- "show icons of the team pets, as well as what spells each pet has, and the
-- pets that are missing from that team."
--
-- Team.Load already computes all of this, but it also WRITES the loadout, so a
-- panel repainting once a second could not call it -- it would rewrite the
-- player's pet slots every refresh. Inspect answers the same questions and
-- touches nothing.
--
-- Returns an ARRAY, one entry per team slot, always #encounter.team long so the
-- panel can render a row per slot whether or not the pet is owned:
--
--   { slot, ref, speciesID, name, icon, petType,
--     owned   = bool,          -- a usable copy exists in the journal
--     level, quality,          -- owned only
--     reason  = string|nil,    -- why it is unavailable (owned == false)
--     abilities = { { id, name, icon, wanted = bool }, ... } }
--
-- `wanted` marks the abilities THIS ENCOUNTER'S SCRIPT actually uses, derived
-- from the same scriptAbilityIds() the loader uses -- so the panel shows the
-- pet's full kit and highlights the ones that matter, rather than showing a
-- different set from the one that will be equipped.
--
-- Species-level lookups throughout, so a MISSING pet still renders with its real
-- name and icon. That is the case the owner asked for, and it is the one a
-- petID-based lookup cannot answer at all.
function Team.Inspect(encounter)
    local out = {}
    local api = AA.PBApi
    if type(encounter) ~= "table" or type(encounter.team) ~= "table" then return out end
    local scriptIds = scriptAbilityIds(encounter.script)

    for slot = 1, #encounter.team do
        local ref = encounter.team[slot]
        local row = { slot = slot, ref = ref, owned = false, abilities = {} }

        local speciesID, err
        if api and api.ResolvePetRef then speciesID, err = api.ResolvePetRef(ref) end
        row.speciesID = speciesID
        if not speciesID then
            row.reason = tostring(err or "unknown pet reference")
        else
            local info = api.SpeciesInfo and api.SpeciesInfo(speciesID)
            if info then
                row.name, row.icon, row.petType = info.name, info.icon, info.petType
            end

            -- Guard, then call: an `and` expression truncates to one value,
            -- so perr was always nil and every unowned pet reported the same
            -- generic reason instead of "not owned" vs "check journal filters".
            local petID, perr
            if api.SpeciesToPetID then
                petID, perr = api.SpeciesToPetID(speciesID)
            end
            if petID then
                row.owned, row.petID = true, petID
                local j = api.JournalPetInfo and api.JournalPetInfo(petID)
                if j then
                    row.level, row.quality = j.level, j.quality
                    -- A custom name beats the species name: it is what the owner
                    -- sees in their own journal.
                    if type(j.name) == "string" and j.name ~= "" then row.name = j.name end
                end
            else
                row.reason = tostring(perr or "not in your journal")
            end

            -- The kit is a property of the SPECIES, so it lists for an unowned
            -- pet too -- which is what makes the missing row useful rather than
            -- just a red line.
            local ids = (api.AbilityList and api.AbilityList(speciesID)) or {}
            for i = 1, #ids do
                local aid = ids[i]
                local ainfo = api.AbilityInfo and api.AbilityInfo(aid)
                row.abilities[#row.abilities + 1] = {
                    id = aid,
                    name = (ainfo and ainfo.name) or ("#" .. tostring(aid)),
                    icon = ainfo and ainfo.icon,
                    wanted = scriptIds[aid] == true,
                }
            end
        end

        row.name = row.name or ("#" .. tostring(ref))
        out[slot] = row
    end
    return out
end

-- Returns { ok, loaded, missing, reason, warnings }.
--   ok       bool
--   loaded   [slot] = { speciesID=, petID= }        (only set when ok)
--   missing  list of "slot N (ref): reason" strings  (only set when !ok)
--   reason   string summary, or nil when ok
--   warnings list of strings (conflicts, unmanaged slot 3), always present
function Team.Load(encounter)
    local result = { ok = false, loaded = {}, missing = {}, reason = nil, warnings = {} }

    local api = AA.PBApi
    if not api then
        result.reason = "AA.PBApi is not loaded"
        return result
    end
    if not encounter or type(encounter.team) ~= "table" then
        result.reason = "encounter has no team"
        return result
    end

    local teamSize = #encounter.team
    if teamSize < 2 or teamSize > 3 then
        result.reason = string.format("a strategy must have 2 or 3 pets, got %d", teamSize)
        return result
    end

    -- 1. Resolve every ref. Any failure fails the whole load before a single
    -- write happens.
    local resolved, failures = resolveTeam(api, encounter.team)
    if #failures > 0 then
        result.missing = failures
        result.reason = "team resolution failed: " .. table.concat(failures, "; ")
        return result
    end

    -- 2. Derive the ability loadout from the script -- never from a typed one.
    local scriptIds = scriptAbilityIds(encounter.script)
    local wantedBySlot = {}
    for slot = 1, teamSize do
        wantedBySlot[slot] = deriveWanted(
            api, slot, resolved[slot].speciesID, scriptIds, result.warnings)
    end

    -- 3. Apply idempotently.
    for slot = 1, teamSize do
        applySlot(api, slot, resolved[slot].petID, wantedBySlot[slot])
        result.loaded[slot] = { speciesID = resolved[slot].speciesID, petID = resolved[slot].petID }
    end

    -- 4. Unmanaged-slot-3 hazard, only relevant to a 2-pet team.
    warnAboutUnmanagedSlot3(api, teamSize, encounter.script, result.warnings)

    result.ok = true
    return result
end

AA.PBTeam = Team
return Team
