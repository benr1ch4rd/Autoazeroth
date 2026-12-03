-- aa/data/classic_beta/fishing_pools_tdb.lua
--
-- The Classic Beta override for aa/data/fishing_pools_tdb.lua. It adds NO
-- pools, deliberately.
--
-- === WHY A DELIBERATE NO-OP RATHER THAN NO FILE =========================
--
-- reqFlavour falls back to the retail table when a flavour has none, so with
-- this file absent a 1.60 client loads the retail TDB merge, which does two
-- things we do not want:
--
--   1. It merges 19 extra pool ids into AA.FishingPools.byId, spanning Wrath,
--      Cataclysm and Pandaria (192047 Bonescale Snapper, 208310 Lavascale
--      Catfish, 212170 Golden Carp and so on). None of those exist in this
--      client, and putting them back undoes the whole point of
--      aa/data/classic_beta/fishing_pools.lua.
--   2. It RECOMPUTES P.count and rebuilds P.byName from the merged set, so it
--      would overwrite the vanilla-subset figures even if the ids themselves
--      were harmless.
--
-- === WHY NOT FILTER THE 19 INSTEAD =======================================
--
-- Because they cannot be classified from the data we have. P.tdbById is a flat
-- id -> name map with no expansion field, and these ids are NEW -- they are in
-- the TDB dump precisely because Wowhead's category listing did not return
-- them, so they appear in no byExpansion bucket to filter against.
--
-- Id ranges do not separate the eras either: Classic mining nodes run up to
-- 181109 while Burning Crusade herbs start at 181166, so any numeric cutoff
-- would be a guess dressed as a rule. Deciding by NAME would mean leaning on
-- outside knowledge of which pool belongs to which expansion, which is exactly
-- the kind of unsourced assertion that makes a data file look authoritative
-- while being wrong.
--
-- An empty, honest table beats a plausible, unverifiable one. If the vanilla
-- members of that set are ever wanted, classify them from a real source first
-- and generate them here rather than hand-listing them.
--
-- The byName/count rebuild below is kept because the base file's consumers
-- expect those to be consistent with byId after this file loads.
local Host, AA = ...

AA.FishingPools = AA.FishingPools or {}
local P = AA.FishingPools

P.tdbById = {}
P.tdbRejected = {}

P.byId = P.byId or {}

-- Rebuild byName from whatever byId holds, exactly as the base file does, so
-- the two never disagree.
P.byName = {}
local count = 0
for id, nm in pairs(P.byId) do
    if type(nm) == "string" then P.byName[nm] = id end
    count = count + 1
end
P.count = count

P.tdb = {
    added = 0,
    source = "classic_beta override -- retail TDB merge deliberately skipped",
    note = "19 retail-era pools withheld; see this file's header",
}

return P
