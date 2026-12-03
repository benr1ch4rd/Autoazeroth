-- aa/data/lists_gather.lua
-- AA.ListDefaults.fishingPools / .herbNodes / .miningVeins -- the three
-- Gathering lists in aa/data/lists_catalog.lua.
--
-- WHY THIS FILE EXISTS. The catalog declared those three lists on 12 Sep with a
-- full field schema (`gatheringFields`) and an `object` listType, and then
-- NOTHING ever set the three `defaults` keys it names. A catalog entry whose
-- defaults key is nil is not an error -- `Lists:Defaults` returns `{}` -- so the
-- lists shipped looking finished and were empty in the panel. This closes that.
--
-- IT IS A PROJECTION, NOT A COPY. The rows are built at load time from the
-- harvest tables that are already in memory (AA.FishingPools.info,
-- AA.HerbNodes.info, AA.MiningNodes.info). Re-emitting those 800-odd records as
-- a second literal table would double the payload and, worse, create a second
-- copy to drift: re-running the Wowhead harvest would update one and not the
-- other, and nothing would report the divergence. So this file holds no node
-- data of its own -- if it produces an empty list, the harvest above it did not
-- load, which is the correct thing to notice.
--
-- LOAD ORDER IS LOAD-BEARING: it must come AFTER the three harvest files and
-- BEFORE aa/data/lists_catalog.lua reads nothing (the catalog only names the
-- key; Lists:Defaults resolves it live, so strictly this only has to beat the
-- first panel open -- but ordering it with the data is what makes that obvious).
--
-- FIELDS ARE THE CATALOG'S, EXACTLY. `gatheringFields` declares enabled,
-- priority, name, expansion, skill, skillLevel, zones, zonesMore, levels,
-- (2026-09-13) icon, loot, lootTotal, lootVia and (2026-09-14) zonesVia.
-- Anything not in that list would be invisible in the panel and silently
-- dropped on the first edit-and-save, so nothing else is emitted -- notably
-- `patch`, and `contents`: the FULL loot table is NOT copied into rows. The
-- entry view (aa/ui/lists_editor.lua) reads it live from the harvest table
-- (`info[id].contents`), which is exactly the no-second-copy rule above.
--
-- TWO FIELDS ARE DELIBERATELY LEFT UNSET on every row:
--   enabled   absent means enabled (the field's own description says the
--             consumer test is `enabled ~= false`), so setting it to true on
--             1,000 rows would add a megabyte of payload to say nothing.
--   priority  the slider is `optional = true` and its description is explicit
--             that unticked means NO PREFERENCE, which is not the same as
--             priority 0. Shipping a number here would be us inventing a
--             farming preference on the owner's behalf -- exactly what the
--             list exists to let them express.
local Host, AA = ...

AA.ListDefaults = AA.ListDefaults or {}

-- `zones` is a LIST in the harvest and an `input` (string) in the schema, so it
-- is joined here rather than in the panel. Done once at load, not per repaint.
local function zonesText(z)
    if type(z) ~= "table" or #z == 0 then return nil end
    return table.concat(z, ", ")
end

-- Project one harvest table into one ListDefaults key.
--
-- Returns the row count so the caller can log it. A count of zero is reported
-- rather than swallowed: it means the harvest file did not load, and the
-- symptom in the panel ("Herb Nodes is empty") is indistinguishable from "the
-- harvest found nothing", which is the confusion this whole file exists to end.
local function project(src, key)
    local out = {}
    local info = src and src.info
    if type(info) ~= "table" then
        AA.ListDefaults[key] = out
        return 0
    end
    local n = 0
    for id, rec in pairs(info) do
        if type(rec) == "table" then
            local row = {}
            if rec.name then row.name = rec.name end
            if rec.expansion then row.expansion = rec.expansion end
            if rec.skill then row.skill = rec.skill end
            if rec.skillLevel then row.skillLevel = rec.skillLevel end
            local z = zonesText(rec.zones)
            if z then row.zones = z end
            -- zonesMore is "and N more zones" -- KEPT, because a short `zones`
            -- must never be mistaken for the complete set. Same contract the
            -- harvest header states.
            if rec.zonesMore then row.zonesMore = rec.zonesMore end
            -- "GatherMate2" when `zones` is recorded positions rather than
            -- Wowhead's list -- a provenance, shown so it is never mistaken
            -- for the page's own.
            if rec.zonesVia then row.zonesVia = rec.zonesVia end
            if rec.levels then row.levels = rec.levels end
            -- Row icon + loot strip, all three lists (herb + mining 2026-09-13,
            -- fishing pools 2026-09-14). A pool or node with no known loot
            -- carries none and keeps the list's profession icon.
            -- `icon` is a baked texture file id; `loot` is the generator's own
            -- capped strip table, shared by reference rather than copied, so
            -- 900-odd rows cost no second copy. Declared readOnly+hide in
            -- gatheringFields so Save carries them through an edit.
            if type(rec.icon) == "number" then row.icon = rec.icon end
            if type(rec.loot) == "table" then row.loot = rec.loot end
            if rec.lootTotal then row.lootTotal = rec.lootTotal end
            if rec.lootVia then row.lootVia = rec.lootVia end
            out[id] = row
            n = n + 1
        end
    end
    AA.ListDefaults[key] = out
    return n
end

-- Ids the source knows a NAME for but has no full record on. The TDB mine
-- (aa/data/fishing_pools_tdb.lua) adds 19 pools to `byId` and nothing to
-- `info`, because TDB supplies a name and nothing else. Projecting `info`
-- alone would leave those 19 out of the panel while `byId` says they exist --
-- the list would be quietly short, which is the failure mode this whole file
-- was written to fix. A name-only row is a real row: the object id is what the
-- consumer matches on, and every other field is optional in the schema.
--
-- `skill` is the one other field such a row gets, and it is not invented: it
-- is the LIST's profession (a TDB type-25 template in the Fishing Pools list is
-- a fishing pool). Same rule, and the same honesty, as the generator's
-- `skillVia = "category"` rows.
local function projectNameOnly(src, key, skill)
    local out = AA.ListDefaults[key]
    if type(out) ~= "table" or type(src) ~= "table" or type(src.byId) ~= "table" then
        return 0
    end
    local n = 0
    for id, nm in pairs(src.byId) do
        if out[id] == nil and type(nm) == "string" then
            out[id] = { name = nm, skill = skill }
            n = n + 1
        end
    end
    return n
end

local nFish = project(AA.FishingPools, "fishingPools")
local nHerb = project(AA.HerbNodes, "herbNodes")
local nOre  = project(AA.MiningNodes, "miningVeins")

nFish = nFish + projectNameOnly(AA.FishingPools, "fishingPools", "Fishing")
nHerb = nHerb + projectNameOnly(AA.HerbNodes, "herbNodes", "Herbalism")
nOre  = nOre + projectNameOnly(AA.MiningNodes, "miningVeins", "Mining")

if AA.Log then
    AA.Log:Debug("Lists", "gathering defaults: fishingPools=%d herbNodes=%d miningVeins=%d",
        nFish, nHerb, nOre)
end

return AA.ListDefaults
