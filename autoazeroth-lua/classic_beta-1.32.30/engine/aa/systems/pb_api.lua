-- aa/systems/pb_api.lua
-- Pet Battle taint boundary.
--
-- The ONLY engine file that calls C_PetBattles / C_PetJournal. Everything else
-- (pb_script, pb_team, the future FSM) goes through here. Per the engine
-- charter: WoW APIs are guilty until proven safe, so every read is pcall/
-- SafeBool/UnwrapNum-guarded with a conservative default, and every protected
-- ACTION goes through Unlock(fn, ...).
--
-- Ported from E:\Projects\AzerothAuto\AA\engine\petbattle\api.lua, PROVEN in
-- production across roughly ten accounts. Kept verbatim: the read primitives,
-- Aura, Ability, BuildCtx, JournalDeadSlots, SlotHealthPct, AnyPetDead, the
-- Revive-cooldown tracking, and the event-driven turn latch (the hardest-won
-- part -- it is what stops the bot firing only one attack per battle; see the
-- design spec section 5.1).
--
-- Changed for V2, all measured/owner-directed 2026-08-18 (see
-- docs/superpowers/specs/2026-08-18-petbattle-bakhushek-powerlevel-design.md):
--   * ReviveAll() casts via AA.Engine.CastByID(125439), never _G.CastSpellByID.
--   * UseBandage() goes through AA.Actions:UseItem (already true in V1).
--   * Trap/capture support dropped entirely (out of scope for this feature).
--   * Event frame via Host.CreateEventFrame, never _G.CreateFrame.
--   * New: SpeciesToPetID, ResolvePetRef, GetLoadOutPetID, AbilityIndexOf,
--     AbilityList, SetAbility -- the team/loadout resolution pb_team.lua needs.
--     GetPetLoadOutInfo's ability ids sit at return positions 2/3/4 (NOT
--     8/9/10 as an earlier draft guessed) and FindPetIDByName returns
--     (speciesID, petID) -- species FIRST. Both are Phase 0 corrections;
--     see the spec's "Phase 0 findings" section for the measurements.
local Host, AA = ...

local API = { name = "PetBattleAPI" }

-- Forward-declared: PUC-Lua 5.1 has no hoisting for `local function` -- a
-- reference before the definition line resolves to a (nonexistent) global,
-- not this local. Several functions below call unlockCall before its
-- definition site further down the file; without this forward declaration
-- that silently no-op's every protected write on the client (fine offline
-- under lupa/LuaJIT, which do not reproduce the bug). This exact bug is on
-- record as having silently no-op'd all V1 team loading once already.
local unlockCall

-- Owner constants: classic globals survive; Enum fallback + hard default.
local ALLY  = (LE_BATTLE_PET_ALLY)  or 1
local ENEMY = (LE_BATTLE_PET_ENEMY) or 2
API.ALLY, API.ENEMY = ALLY, ENEMY

-- C_PetBattles / C_PetJournal namespaces (may be nil outside a battle-capable
-- client build, or in an offline test harness that never sets them).
local CPB = C_PetBattles
local CPJ = C_PetJournal

-- Family numbering: the script engine's PET_TYPE map is 1-based (Humanoid=1
-- .. Mechanical=10). C_PetBattles.GetPetType's base is unconfirmed on 12.x;
-- only affects literal `type = beast` comparisons, which the Bakhushek script
-- does not use. Left as 0 pending a confirmed offset.
local TYPE_OFFSET = 0

local BANDAGE_ITEM_NAME = "Battle Pet Bandage"
local REVIVE_SPELL_ID = 125439
local REVIVE_CD = 8 * 60

-- ---------------------------------------------------------------------------
-- Guarded read helpers.
-- ---------------------------------------------------------------------------

-- Call fn(...), launder the first return through AA.UnwrapNum, return default
-- on any error / non-number / secret-that-fails-to-unwrap.
local function numRead(fn, default, ...)
    if type(fn) ~= "function" then return default end
    local ok, r = pcall(fn, ...)   -- pcall forwards varargs directly (Lua 5.1)
    if not ok then return default end
    local n = AA.UnwrapNum(r)
    if n ~= nil then return n end
    return default
end

local function ownerToken(owner) return owner == "enemy" and ENEMY or ALLY end

local function log(fmt, ...)
    if AA.Log then AA.Log:Debug("PBApi", fmt, ...) end
end

-- ---------------------------------------------------------------------------
-- Round / played tracking. There is no GetRound API, so we count round
-- results ourselves, and mark a pet "played" once it has been the active pet.
-- Reset on battle open. Driven by the event frame installed at the bottom.
-- ---------------------------------------------------------------------------
local _round  = 0
local _played = { self = {}, enemy = {} }  -- [index]=true
local _inBattle = false

-- Turn-arming latch, mirroring the reference addon (tdBattlePetScript UI):
--   * PET_BATTLE_ACTION_SELECTED            -> we just submitted -> LOCK
--   * PET_BATTLE_PET_ROUND_PLAYBACK_COMPLETE / OPENING_START / ROUND_RESULTS /
--     PET_CHANGED                           -> a new input window -> RE-ARM
-- Deliberately event-driven, NOT polled off IsSkipAvailable() toggling, which
-- sits stuck-true on this client -- a toggle-based latch never re-arms, and
-- the symptom is "only the first attack ever fires". The actual submit is
-- still gated on IsSkipAvailable()/ShouldShowPetSelect() via API.CanAct(), so
-- we never act mid-animation; SetActed() locks the turn immediately after a
-- real submit rather than trusting the event to arrive in the same frame.
local _canAct = false
-- Per-event counters -- diagnostic: confirms which pet-battle events actually
-- reach our Host.CreateEventFrame frame.
local _evt = { sel = 0, pb = 0, res = 0, chg = 0, open = 0, close = 0 }

function API.ResetBattle()
    _round = 0
    _played = { self = {}, enemy = {} }
    _canAct = false
end

-- True when the client is accepting input AND we have not already acted this
-- turn. Re-armed by the round/playback events, cleared by ACTION_SELECTED and
-- by API.SetActed() after we submit; gated by the live skip/pet-select signal.
function API.CanAct()
    if not (CPB and API.IsInBattle()) then return false end
    if not _canAct then return false end
    return API.SkipAvailable() or API.PetSelectPending()
end

-- Lock out the current turn right after we submit (belt-and-suspenders; the
-- PET_BATTLE_ACTION_SELECTED event also clears it but may arrive a frame late).
function API.SetActed()
    _canAct = false
end

-- Arm the turn latch for a battle we did not see start. The event latch is
-- normally armed by PET_BATTLE_OPENING_START, but a battle adopted after a
-- /reload (or when the bot is started mid-fight) has already fired that event
-- into a frame that did not exist yet -- counters read zero, _canAct is false,
-- and no further event can arrive because the battle is waiting on US. Arming
-- from the live "is it our turn" signal is the documented poll-based fallback.
-- MEASURED live 2026-08-18: SkipAvailable=true, IsWaitingForInput=true,
-- CanAct=false, every event counter zero -- permanent deadlock, HP unchanged
-- across 78s/6 samples, until this fixed it.
--
-- Does not weaken CanAct() into a poll: this only sets the SAME _canAct flag
-- CanAct() already gates on, and only when IsWaitingForInput() has
-- independently confirmed it is genuinely our turn. SetActed() still clears
-- it immediately after every submit, and PET_BATTLE_ACTION_SELECTED still
-- clears it too -- so this cannot cause a double-act.
function API.ArmIfWaiting()
    if not API.IsInBattle() then return false end
    if not API.IsWaitingForInput() then return false end
    _canAct = true
    return true
end

-- Diagnostic snapshot: current arm state + per-event counters.
function API.TurnDebug()
    return _canAct, _evt.sel, _evt.pb, _evt.res, _evt.chg
end

-- Mark the current active pets as played (called each turn before evaluation).
function API.MarkActivePlayed()
    local a = API.ActiveIndex("self");  if a then _played.self[a] = true end
    local e = API.ActiveIndex("enemy"); if e then _played.enemy[e] = true end
end

-- ---------------------------------------------------------------------------
-- Read primitives (guarded)
-- ---------------------------------------------------------------------------
function API.IsInBattle()
    if not CPB then return false end
    return AA.SafeBool(false, CPB.IsInBattle)
end

function API.ActiveIndex(owner)
    if not CPB then return 1 end
    return numRead(CPB.GetActivePet, 1, ownerToken(owner))
end

function API.NumPets(owner)
    if not CPB then return 0 end
    return numRead(CPB.GetNumPets, 0, ownerToken(owner))
end

function API.Exists(owner, i)
    -- A pet "exists" in the battle if it has a non-zero species id.
    return API.SpeciesID(owner, i) ~= 0
end

function API.Health(owner, i)    return numRead(CPB and CPB.GetHealth, 0, ownerToken(owner), i) end
function API.MaxHealth(owner, i) return numRead(CPB and CPB.GetMaxHealth, 0, ownerToken(owner), i) end
function API.Speed(owner, i)     return numRead(CPB and CPB.GetSpeed, 0, ownerToken(owner), i) end
function API.Power(owner, i)     return numRead(CPB and CPB.GetPower, 0, ownerToken(owner), i) end
function API.Level(owner, i)     return numRead(CPB and CPB.GetLevel, 0, ownerToken(owner), i) end
function API.Quality(owner, i)   return numRead(CPB and CPB.GetBreedQuality, 0, ownerToken(owner), i) end
function API.SpeciesID(owner, i) return numRead(CPB and CPB.GetPetSpeciesID, 0, ownerToken(owner), i) end

function API.PetType(owner, i)
    local t = numRead(CPB and CPB.GetPetType, 0, ownerToken(owner), i)
    return t + TYPE_OFFSET
end

function API.Dead(owner, i)
    -- Dead = 0 hp (a downed pet reports 0). Cheaper + safer than IsPetDeadByIndex.
    return API.Health(owner, i) <= 0 and API.Exists(owner, i)
end

function API.Played(owner, i)
    local set = owner == "enemy" and _played.enemy or _played.self
    return set[i] == true
end

function API.Round() return _round end

-- Trap/capture support is dropped entirely for this feature; always false,
-- never touches C_PetBattles.IsTrapAvailable. Kept as a function (not removed
-- outright) because pb_script.lua's "trap" predicate calls ctx.trapAvailable()
-- unconditionally with no nil-guard -- a script that happens to reference it
-- must not throw, it must just never see a trap as available.
function API.TrapAvailable() return false end

-- Aura lookup: scan the pet's auras for a matching id or name.
-- spec = { id=, name= }. Returns exists(bool), turnsRemaining(number).
function API.Aura(owner, i, spec)
    if not CPB then return false, 0 end
    local ot = ownerToken(owner)
    local n = numRead(CPB.GetNumAuras, 0, ot, i)
    for ai = 1, n do
        local aid, _, turns, isBuff = nil, nil, 0, nil
        local ok = pcall(function()
            aid, _, turns, isBuff = CPB.GetAuraInfo(ot, i, ai)
        end)
        if ok and aid then
            local match = false
            if spec.id and aid == spec.id then match = true end
            if not match and spec.name then
                local nm = API.AbilityName(aid) -- aura id shares the ability/spell name space
                if nm and nm:lower() == spec.name:lower() then match = true end
            end
            if match then return true, (type(turns) == "number" and turns or 0) end
        end
    end
    return false, 0
end

-- Weather: best-effort. Scripts that gate on weather simply skip those lines
-- (fail-closed) until this is wired.
function API.Weather() return 0, 0 end

-- Static ability/spell name lookup, guarded.
function API.AbilityName(spellOrAbilityID)
    local nm
    pcall(function()
        if C_PetJournal and C_PetJournal.GetPetAbilityInfo then
            nm = C_PetJournal.GetPetAbilityInfo(spellOrAbilityID)
        end
    end)
    if not nm then
        pcall(function()
            if C_Spell and C_Spell.GetSpellName then nm = C_Spell.GetSpellName(spellOrAbilityID) end
        end)
    end
    return nm
end

-- Ability lookup for the ACTIVE pet of `owner`. Returns a table
-- { slot, id, name, usable, cooldown, atkType, exists } or nil.
-- spec = { index=, id=, num=, name= }; nil spec -> ability slot 1.
function API.Ability(owner, i, spec)
    if not CPB then return nil end
    local ot = ownerToken(owner)
    for slot = 1, 3 do
        local id, name, icon, maxCd, desc, numTurns, petType
        local ok = pcall(function()
            id, name, icon, maxCd, desc, numTurns, petType = CPB.GetAbilityInfo(ot, i, slot)
        end)
        if ok and id then
            local usable, cooldown = true, 0
            pcall(function()
                local u, cd = CPB.GetAbilityState(ot, i, slot)
                if u ~= nil then usable = (u == true) or (u == 1) end
                if type(cd) == "number" then cooldown = cd end
            end)
            local a = { slot = slot, id = id, name = name, usable = usable,
                        cooldown = cooldown, atkType = (petType or 0) + TYPE_OFFSET,
                        exists = true }
            if not spec or not (spec.index or spec.id or spec.num or spec.name) then
                if slot == 1 then return a end
            else
                local m = false
                if spec.index and slot == spec.index then m = true end
                if spec.id and id == spec.id then m = true end
                if spec.num and (id == spec.num or slot == spec.num) then m = true end
                if spec.name and name and name:lower() == spec.name:lower() then m = true end
                if m then return a end
            end
        end
    end
    return nil
end

function API.AttackModifier(atk, def)
    if not (CPB and CPB.GetAttackModifier) then return 1 end
    return numRead(CPB.GetAttackModifier, 1, atk, def)
end

-- ---------------------------------------------------------------------------
-- Journal team/ability resolution -- the surface pb_team.lua is built on.
-- Measured 2026-08-18: GetPetLoadOutInfo(slot) -> petID(GUID), ability@1,
-- ability@2, ability@3, bool -- the ability ids sit at return positions 2/3/4.
-- FindPetIDByName(name) -> speciesID, petID -- speciesID FIRST.
-- ---------------------------------------------------------------------------

-- Owned petID (GUID) for the loaded pet in `slot`, or nil.
function API.GetLoadOutPetID(slot)
    if not (CPJ and CPJ.GetPetLoadOutInfo) then return nil end
    local ok, petID = pcall(CPJ.GetPetLoadOutInfo, slot)
    if ok and type(petID) == "string" then return petID end
    return nil
end

-- Ability id equipped at spell index 1-3 for the pet in `slot`, or nil. The
-- three equipped ids sit at GetPetLoadOutInfo's return positions 2, 3, 4 --
-- NOT 8/9/10, an earlier, unmeasured guess. See the design spec's Phase 0
-- findings, Q3a.
function API.AbilityIndexOf(slot, index)
    if type(index) ~= "number" or index < 1 or index > 3 then return nil end
    if not (CPJ and CPJ.GetPetLoadOutInfo) then return nil end
    local ok, r1, r2, r3, r4 = pcall(CPJ.GetPetLoadOutInfo, slot)
    if not ok then return nil end
    local byIndex = { r2, r3, r4 }
    return AA.UnwrapNum(byIndex[index])
end

-- The six ability ids for a species (list positions 1-6; spell index 1 chooses
-- between positions 1 and 4, index 2 between 2 and 5, index 3 between 3 and
-- 6). Returns an empty table if unreadable -- callers must not assume #6.
function API.AbilityList(speciesID)
    if not (CPJ and CPJ.GetPetAbilityList) then return {} end
    local ok, ids = pcall(CPJ.GetPetAbilityList, speciesID)
    if ok and type(ids) == "table" then return ids end
    return {}
end

-- === DISPLAY LOOKUPS (panel-facing, 2026-08-19) ==========================
--
-- Added for the Pet Battles panel's team preview. They live HERE and not in the
-- panel because this file is the only C_PetJournal caller by design (see the
-- header) -- a panel reaching into the journal itself would be a second, unlaundered
-- path to the same data.
--
-- Species-level, NOT pet-level: these describe the pet the strategy ASKS for,
-- which is answerable even when the player owns no copy. That is the whole point
-- for the "missing" case -- a name and icon for something you do not have.
function API.SpeciesInfo(speciesID)
    if not (CPJ and CPJ.GetPetInfoBySpeciesID and type(speciesID) == "number") then return nil end
    local t
    pcall(function()
        local name, icon, petType, creatureID, sourceText, description,
              isWild, canBattle = CPJ.GetPetInfoBySpeciesID(speciesID)
        t = {
            speciesID = speciesID,
            name = AA.Unwrap and AA.Unwrap(name) or name,
            icon = AA.UnwrapNum and AA.UnwrapNum(icon) or icon,
            petType = AA.UnwrapNum and AA.UnwrapNum(petType) or petType,
            canBattle = canBattle and true or false,
        }
    end)
    if type(t) == "table" and type(t.name) ~= "string" then t.name = nil end
    return t
end

-- Name + icon for one ability id. Name reuses API.AbilityName (which already
-- falls back to the spell API when the journal does not know the id); only the
-- icon needs the extra call.
function API.AbilityInfo(abilityID)
    if type(abilityID) ~= "number" then return nil end
    local out = { id = abilityID, name = API.AbilityName(abilityID) }
    pcall(function()
        if CPJ and CPJ.GetPetAbilityInfo then
            local _, icon = CPJ.GetPetAbilityInfo(abilityID)
            out.icon = AA.UnwrapNum and AA.UnwrapNum(icon) or icon
        end
    end)
    if not out.icon then
        pcall(function()
            if C_Spell and C_Spell.GetSpellTexture then
                out.icon = C_Spell.GetSpellTexture(abilityID)
            end
        end)
    end
    return out
end

-- Full journal info for a petID (GUID). Returns a plain table or nil.
function API.JournalPetInfo(petID)
    if not (CPJ and CPJ.GetPetInfoByPetID and petID) then return nil end
    local t
    local ok = pcall(function()
        local speciesID, customName, level, xp, maxXp, displayID, isFavorite,
              name, icon, petType, creatureID, sourceText, description, isWild,
              canBattle, tradable, unique, obtainable = CPJ.GetPetInfoByPetID(petID)
        t = { petID = petID, speciesID = speciesID, level = AA.UnwrapNum(level) or 0,
              name = customName or name, petType = petType,
              canBattle = canBattle and true or false, isWild = isWild and true or false,
              quality = nil }
    end)
    if not ok or not t then return nil end
    pcall(function()
        if CPJ.GetPetStats then
            local _, _, _, _, rarity = CPJ.GetPetStats(petID)
            local r = AA.UnwrapNum(rarity)
            if r ~= nil then t.quality = r end
        end
    end)
    return t
end

-- Best owned copy of `speciesID`, per the resolution rule (owner-binding,
-- design spec section [13.7]): owned, then highest level, then highest
-- rarity, then highest maxHealth then power; first-encountered on a full tie
-- (logged). Not hypothetical -- this account owns a level-1 twin of every one
-- of the three Bakhushek farm pets, so "first owned copy" fields a level-1
-- pet about half the time.
-- Returns petID, or nil, reason -- reason is "not owned" (species exists and
-- is recognised but no copy is owned) or "not found (check pet journal
-- filters)" (the species scan never saw this id at all, which can also mean
-- the journal's active search/type filter is hiding it).
function API.SpeciesToPetID(speciesID)
    if type(speciesID) ~= "number" then return nil, "not found (check pet journal filters)" end
    if not (CPJ and CPJ.GetNumPets and CPJ.GetPetInfoByIndex and CPJ.GetPetStats) then
        return nil, "not found (check pet journal filters)"
    end
    local total = numRead(CPJ.GetNumPets, 0)
    local sawSpecies = false
    local bestPetID, bestLevel, bestRarity, bestMaxHealth, bestPower

    for i = 1, total do
        pcall(function()
            local petID, sid, owned, customName, level = CPJ.GetPetInfoByIndex(i)
            if sid == speciesID then
                sawSpecies = true
                if owned and petID then
                    local health, maxHealth, power, speed, rarity = CPJ.GetPetStats(petID)
                    local lvl = AA.UnwrapNum(level) or 0
                    local rar = AA.UnwrapNum(rarity) or 0
                    local mhp = AA.UnwrapNum(maxHealth) or 0
                    local pwr = AA.UnwrapNum(power) or 0

                    local better = false
                    local tied = false
                    if not bestPetID then
                        better = true
                    elseif lvl > bestLevel then
                        better = true
                    elseif lvl == bestLevel then
                        if rar > bestRarity then better = true
                        elseif rar == bestRarity then
                            if mhp > bestMaxHealth then better = true
                            elseif mhp == bestMaxHealth then
                                if pwr > bestPower then better = true
                                elseif pwr == bestPower then tied = true end
                            end
                        end
                    end

                    if better then
                        bestPetID, bestLevel, bestRarity, bestMaxHealth, bestPower =
                            petID, lvl, rar, mhp, pwr
                    elseif tied then
                        log("SpeciesToPetID(%d): tie between %s and %s, keeping the first",
                            speciesID, bestPetID, petID)
                    end
                end
            end
        end)
    end

    if bestPetID then return bestPetID end
    if sawSpecies then return nil, "not owned" end
    return nil, "not found (check pet journal filters)"
end

-- creatureID -> speciesID map, built once per session by scanning the journal
-- for distinct species and comparing GetPetInfoBySpeciesID's return [4]
-- against the wanted creature id. Xu-Fu pet URLs carry the creature id, not
-- the species id -- see design spec [13.8].
local _creatureToSpecies

local function buildCreatureMap()
    _creatureToSpecies = {}
    if not (CPJ and CPJ.GetNumPets and CPJ.GetPetInfoByIndex and CPJ.GetPetInfoBySpeciesID) then
        return
    end
    local total = numRead(CPJ.GetNumPets, 0)
    local seen = {}
    for i = 1, total do
        pcall(function()
            local _, sid = CPJ.GetPetInfoByIndex(i)
            if type(sid) == "number" and not seen[sid] then
                seen[sid] = true
                local name, _, _, creatureID = CPJ.GetPetInfoBySpeciesID(sid)
                if type(name) == "string" and type(creatureID) == "number" then
                    _creatureToSpecies[creatureID] = sid
                end
            end
        end)
    end
end

-- Resolve a team-entry reference (speciesID number, creatureID number, or pet
-- name string) to a speciesID. Returns speciesID, or nil, err.
--
-- Numbers are discriminated by TYPE, never by magnitude: call
-- GetPetInfoBySpeciesID(n); if return [1] is a string, n IS a speciesID.
-- Otherwise n is treated as a creatureID and mapped via the journal scan
-- above. "Creature ids are big, species ids are small" is exactly the kind
-- of heuristic that rots silently -- GetPetInfoBySpeciesID(creatureID)
-- returns a FUNCTION in the name slot with no throw, so a type check is both
-- necessary and sufficient.
function API.ResolvePetRef(ref)
    if type(ref) == "number" then
        if CPJ and CPJ.GetPetInfoBySpeciesID then
            local ok, name = pcall(CPJ.GetPetInfoBySpeciesID, ref)
            if ok and type(name) == "string" then
                return ref
            end
        end
        if not _creatureToSpecies then buildCreatureMap() end
        local sid = _creatureToSpecies and _creatureToSpecies[ref]
        if sid then return sid end
        return nil, "unknown pet id " .. tostring(ref) ..
            " (tried as a speciesID and as a creatureID)"
    elseif type(ref) == "string" then
        if not (CPJ and CPJ.FindPetIDByName) then
            return nil, "unknown pet name \"" .. ref .. "\""
        end
        local ok, sid, petID = pcall(CPJ.FindPetIDByName, ref)
        if not ok or sid == nil then
            return nil, "unknown pet name \"" .. ref ..
                "\" -- check spelling; the full name is required and partial names do not match"
        end
        if petID == nil then
            return nil, "you do not own \"" .. ref .. "\" (species " .. tostring(sid) ..
                ") -- collect it or choose another pet"
        end
        return sid
    end
    return nil, "invalid pet reference " .. tostring(ref)
end

-- ---------------------------------------------------------------------------
-- Dead-slot / health reads via the journal -- authoritative and always
-- available (unlike the in-battle death observer, which is empty after a
-- reload or a battle we never observed).
-- ---------------------------------------------------------------------------
function API.JournalDeadSlots()
    local deadSlots, alive, anyDead = {}, 0, false
    if not (CPJ and CPJ.GetPetLoadOutInfo and CPJ.GetPetStats) then return deadSlots, 3, false end
    for slot = 1, 3 do
        local slotDead, slotHasPet = false, false
        pcall(function()
            local petID = select(1, CPJ.GetPetLoadOutInfo(slot))
            if petID then
                slotHasPet = true
                local health = select(1, CPJ.GetPetStats(petID))
                if type(health) == "number" and health <= 0 then slotDead = true end
            end
        end)
        if slotHasPet and slotDead then
            deadSlots[slot] = true
            anyDead = true
        else
            alive = alive + 1 -- alive, empty, or unreadable -> never a false "all dead"
        end
    end
    return deadSlots, alive, anyDead
end

function API.AnyPetDead()
    local _, _, anyDead = API.JournalDeadSlots()
    return anyDead
end

-- Health % (0-100) of the loaded pet in `slot`, or nil if unreadable/empty.
function API.SlotHealthPct(slot)
    local pct
    pcall(function()
        if CPJ and CPJ.GetPetLoadOutInfo and CPJ.GetPetStats then
            local petID = select(1, CPJ.GetPetLoadOutInfo(slot))
            if petID then
                local health, maxHealth = CPJ.GetPetStats(petID)
                if type(health) == "number" and type(maxHealth) == "number"
                   and maxHealth > 0 then
                    pct = (health / maxHealth) * 100
                end
            end
        end
    end)
    return pct
end

-- ---------------------------------------------------------------------------
-- ctx builder: hand this to AA.PBScript's Program:Run(ctx).
-- ---------------------------------------------------------------------------
function API.BuildCtx()
    return {
        activeIndex   = function(o) return API.ActiveIndex(o) end,
        numPets       = function(o) return API.NumPets(o) end,
        exists        = function(o, i) return API.Exists(o, i) end,
        dead          = function(o, i) return API.Dead(o, i) end,
        health        = function(o, i) return API.Health(o, i) end,
        maxHealth     = function(o, i) return API.MaxHealth(o, i) end,
        speed         = function(o, i) return API.Speed(o, i) end,
        power         = function(o, i) return API.Power(o, i) end,
        level         = function(o, i) return API.Level(o, i) end,
        petType       = function(o, i) return API.PetType(o, i) end,
        quality       = function(o, i) return API.Quality(o, i) end,
        speciesID     = function(o, i) return API.SpeciesID(o, i) end,
        played        = function(o, i) return API.Played(o, i) end,
        round         = function() return API.Round() end,
        trapAvailable = function() return API.TrapAvailable() end,
        weather       = function() return API.Weather() end,
        aura          = function(o, i, s) return API.Aura(o, i, s) end,
        ability       = function(o, i, s) return API.Ability(o, i, s) end,
        attackModifier= function(a, d) return API.AttackModifier(a, d) end,
    }
end

-- ---------------------------------------------------------------------------
-- Actions (all protected -> Unlock). Each returns true if the call was
-- issued (NOT proof it landed -- see the design spec section 7 on why Q2's
-- effect-level HP delta, not a return value, was what proved this works).
-- ---------------------------------------------------------------------------
function unlockCall(fn, ...)
    local H = AA.Host
    if type(fn) ~= "function" or not (H and type(H.Unlock) == "function") then return false end
    local ok = pcall(H.Unlock, fn, ...)
    return ok
end

function API.UseAbility(slot)  return CPB and unlockCall(CPB.UseAbility, slot) end
function API.ChangePet(index)  return CPB and unlockCall(CPB.ChangePet, index) end
function API.SkipTurn()        return CPB and unlockCall(CPB.SkipTurn) end
function API.ForfeitGame()     return CPB and unlockCall(CPB.ForfeitGame) end

function API.SetLoadOut(slot, petID)
    if not (CPJ and CPJ.SetPetLoadOutInfo and petID) then return false end
    return unlockCall(CPJ.SetPetLoadOutInfo, slot, petID)
end

function API.SetAbility(slot, index, abilityID)
    if not (CPJ and CPJ.SetAbility and abilityID) then return false end
    return unlockCall(CPJ.SetAbility, slot, index, abilityID)
end

-- Execute an action descriptor from the script engine. Returns true if handled.
-- "catch" (trap capture) is intentionally not dispatched -- capture mode is
-- out of scope for this feature (design spec section 10).
function API.Execute(desc)
    if not desc then return false end
    local c = desc.cmd
    if c == "use" then
        if desc.usable == false then return false end
        return API.UseAbility(desc.slot)
    elseif c == "change" then return API.ChangePet(desc.index)
    elseif c == "standby" or c == "pass" then return API.SkipTurn()
    elseif c == "quit" then return API.ForfeitGame()
    elseif c == "test" then
        pcall(function() AA.Log:Debug("PBApi", "[test] %s", tostring(desc.text)) end)
        return true
    end
    return false
end

-- Turn-ready primitives. "It is our turn" is IsSkipAvailable() (the ability
-- bar / skip button is live) OR ShouldShowPetSelect() (a forced pet-swap
-- because the active pet died) -- matches the reference addon.
function API.SkipAvailable()
    if not CPB then return false end
    return AA.SafeBool(false, CPB.IsSkipAvailable)
end

function API.PetSelectPending()
    if not CPB then return false end
    return AA.SafeBool(false, CPB.ShouldShowPetSelect)
end

function API.IsWaitingForInput()
    if not (CPB and API.IsInBattle()) then return false end
    return API.SkipAvailable() or API.PetSelectPending()
end

-- ---------------------------------------------------------------------------
-- Revive Battle Pets (125439, ~8min cooldown). Cast via AA.Engine.CastByID --
-- never _G.CastSpellByID, which is a PROTECTED function that throws
-- ADDON_ACTION_FORBIDDEN when called bare from tainted engine code.
-- ---------------------------------------------------------------------------
local _reviveCastAt = nil

function API.ReviveAll()
    local LN = AA.Engine
    if not (LN and type(LN.CastByID) == "function") then return false end
    local ok = pcall(function() LN.CastByID(REVIVE_SPELL_ID) end)
    if ok then _reviveCastAt = (GetTime and GetTime()) or 0 end
    return ok and true or false
end

-- The game's live cooldown read for Revive Battle Pets (seconds remaining, 0
-- if ready). Guarded; may read flaky/secret under forced taint (hence we
-- prefer our own tracked timer and only capture this at start / as a
-- longer-of check).
local function gameReviveRemaining(now)
    local rem = 0
    pcall(function()
        local start, dur
        if C_Spell and C_Spell.GetSpellCooldown then
            local info = C_Spell.GetSpellCooldown(REVIVE_SPELL_ID)
            if type(info) == "table" then start, dur = (info.startTime or 0), (info.duration or 0) end
        elseif GetSpellCooldown then
            start, dur = GetSpellCooldown(REVIVE_SPELL_ID)
        end
        if type(start) == "number" and type(dur) == "number" and start > 0 and dur > 1.5 then
            local r = start + dur - now
            if r > 0 then rem = r end
        end
    end)
    return rem
end

-- Capture the LIVE cooldown once (call at bot/script start) and back-date our
-- own timer so a cooldown already running before we started is tracked
-- correctly. Returns the seconds remaining (0 if ready).
function API.CaptureReviveCooldown()
    local now = (GetTime and GetTime()) or 0
    local rem = gameReviveRemaining(now)
    if rem > 0 then
        _reviveCastAt = now + rem - REVIVE_CD
    else
        _reviveCastAt = nil
    end
    return rem
end

function API.ReviveRemaining()
    local now = (GetTime and GetTime()) or 0
    local tracked = 0
    if _reviveCastAt and now >= _reviveCastAt then
        tracked = _reviveCastAt + REVIVE_CD - now
        if tracked < 0 then tracked = 0 end
    end
    local game = gameReviveRemaining(now)
    return (tracked > game) and tracked or game
end

function API.ReviveReady()
    return API.ReviveRemaining() <= 0
end

-- ---------------------------------------------------------------------------
-- Battle Pet Bandage: heals + revives the whole team, no cooldown. Routed
-- through the engine action layer (bag-find + usability + Unlock'd use).
-- ---------------------------------------------------------------------------
function API.BandageCount()
    local n = 0
    pcall(function()
        if GetItemCount then n = GetItemCount(BANDAGE_ITEM_NAME) or 0 end
    end)
    return n
end

function API.UseBandage()
    if not (AA.Actions and AA.Actions.UseItem) then return false end
    local done = false
    pcall(function() done = AA.Actions:UseItem(BANDAGE_ITEM_NAME) and true or false end)
    return done
end

-- ---------------------------------------------------------------------------
-- Event tracking frame (round counter + played set + battle open/close + the
-- turn latch). Host.CreateEventFrame -- NEVER _G.CreateFrame, which is the
-- taint-flood root cause documented elsewhere in this engine.
-- ---------------------------------------------------------------------------
if Host and Host.CreateEventFrame then
    local ef = Host.CreateEventFrame("Frame")
    for _, ev in ipairs({
        "PET_BATTLE_OPENING_START", "PET_BATTLE_OPENING_DONE",
        "PET_BATTLE_PET_ROUND_RESULTS", "PET_BATTLE_PET_CHANGED",
        "PET_BATTLE_CLOSE", "PET_BATTLE_FINAL_ROUND",
        "PET_BATTLE_PET_ROUND_PLAYBACK_COMPLETE",
        "PET_BATTLE_ACTION_SELECTED",
    }) do
        pcall(function() ef:RegisterEvent(ev) end)
    end
    ef:SetScript("OnEvent", function(_, event)
        if event == "PET_BATTLE_OPENING_START" then
            _inBattle = true
            API.ResetBattle()
            _evt.open = _evt.open + 1
            _canAct = true
        elseif event == "PET_BATTLE_PET_ROUND_RESULTS" then
            _round = _round + 1
            _evt.res = _evt.res + 1
            _canAct = true  -- next input window opening (still gated by SkipAvailable)
        elseif event == "PET_BATTLE_PET_CHANGED" then
            API.MarkActivePlayed()
            _evt.chg = _evt.chg + 1
            _canAct = true  -- own/forced swap window
        elseif event == "PET_BATTLE_PET_ROUND_PLAYBACK_COMPLETE" then
            -- Primary re-arm (matches the addon): animations finished, input open.
            _evt.pb = _evt.pb + 1
            _canAct = true
        elseif event == "PET_BATTLE_ACTION_SELECTED" then
            -- We (or the client) submitted an action -> lock out this turn.
            _evt.sel = _evt.sel + 1
            _canAct = false
        elseif event == "PET_BATTLE_CLOSE" then
            _inBattle = false
            API.ResetBattle()
            _evt.close = _evt.close + 1
        end
    end)
end

AA.PBApi = API
return API
