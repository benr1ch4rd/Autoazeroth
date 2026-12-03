-- aa/core/load_engine.lua
-- THE POST-AUTH ENGINE LOAD SEQUENCE. Delivered in the bundle, NOT baked into
-- the shipped loader.
--
-- WHY THIS FILE EXISTS AT ALL -- it is what makes "ship the loader once" true.
-- V1's core/load_manifest.lua carries the same note: "adding / removing /
-- reordering a system only changes THIS file, which auto-updates with the
-- bundle. The encrypted loader stays valid and does NOT need re-shipping for a
-- routine system change."
--
-- While this sequence lived inside bootstrap.lua it was INSIDE the shipped
-- single file, so every new system meant re-shipping the loader to every
-- customer -- which defeats the whole point of a one-file install.
--
-- V1 made its version declarative (a table of {p=path} entries looped by a
-- generic driver). V2's sequence is NOT a clean list -- it interleaves requires
-- with conditionals, event registrations and tickers -- so it moves wholesale
-- instead. Same property (the sequence ships in the bundle, the loader does
-- not), no risky decomposition of 418 working lines.
--
-- ONLY a change to the PRE-AUTH set (logging/events/config/crypto/auth/theme/
-- login_screen/delivery) or to bootstrap's driver needs a new loader. Everything
-- here updates by publishing a bundle.
--
-- `req` and `reqmod` are handed in by bootstrap so the failure reporting stays
-- identical -- a module that throws is still named.
local Host, AA, req, reqmod, ROOT = ...

-- === LOADER SELF-UPDATE, SCHEDULED FIRST ===
--
-- It used to be required LAST. On 2026-11-30 a loader bug (a stale Daemonic
-- boot set) made this load die from the watchdog part-way, every login -- so
-- the one thing that could fetch the fixed loader was never reached. Scheduled
-- here it survives any failure below: the require is one small file, and the
-- check itself still runs 5 s later from a timer (Config, Auth, Flavour and
-- Log all load in bootstrap, before this file), so a good login is unchanged.
-- The check is one small POST and usually ends in "you are current"; only a
-- genuine mismatch fetches ~650 KB.
pcall(req, "aa/systems/loader_update.lua")
if AA.LoaderUpdate then
    C_Timer.After(5.0, function()
        pcall(function() AA.LoaderUpdate:Check() end)
    end)
end

-- AA.Native / AA.Loader are built in boot.lua (they are needed before this file
-- loads); nothing to do here.

-- === FRAMES ARE ANONYMOUS ====================================================
--
-- A frame created with a name becomes a global of that name, and anything of ours on _G is
-- detectable. So aa/ code creates every frame with a nil name and holds it by reference;
-- there is no name generator and nothing tracked on Host. A template whose children need
-- the parent's name (a named $parentX) is not used; the children are read through the
-- frame's regions or parentKeys.
--
-- ANONYMOUS IS NOT ENOUGH FOR A TEMPLATE. A template's $parent children are named from the
-- nearest NAMED ancestor of the parent argument, so a button made with an anonymous parent
-- still writes UIParentText into _G, a scroll frame UIParentScrollBar..., and every one of them
-- overwrites the last (MEASURED on classic_beta 2026-11-15: UIPanelButtonTemplate,
-- UICheckButtonTemplate and UIPanelScrollFrameTemplate each leak 1-4 globals; made with a nil
-- parent they leak none). So a templated frame is created with NO parent and parented
-- afterwards. OptionsSliderTemplate and GameTooltipTemplate leak even then (TopLow/TopHigh, 36
-- TopTextureN), so aa/ code does not use those two at all.
-- Two tables resolve CreateFrame: the one every aa/ host module shares (this chunk's own
-- environment) and EngineHost.ENV, which the bundles and the ported engine modules use.
do
    AA._anonCF = AA._anonCF or {}                       -- survives a hot reload: never wrap the wrapper
    local function wrap(key, env)
        if type(env) ~= "table" then return end
        local base = AA._anonCF[key]
        if base == nil then
            base = env.CreateFrame                      -- resolved through the chain, like the callers
            AA._anonCF[key] = base
        end
        if type(base) ~= "function" then return end
        rawset(env, "CreateFrame", function(ftype, name, parent, template, ...)
            if name == nil and parent ~= nil and type(template) == "string" and template ~= "BackdropTemplate" then
                local f = base(ftype, nil, nil, template, ...)
                if f then f:SetParent(parent) end
                return f
            end
            return base(ftype, name, parent, template, ...)
        end)
    end
    wrap("host", getfenv(1))
    wrap("engine", AA.EngineHost and AA.EngineHost.ENV)
    -- EngineHost.ENV does not exist yet when this block first runs (engine_host.lua builds it);
    -- the require of engine_host below calls this again once it does.
    AA._wrapCreateFrame = wrap
end

-- The way to get a frame: one anonymous frame per tag, held on AA.frames (a table of ours, never
-- _G). Created with no name AND no parent, then parented, so a template's $parent children stay
-- unnamed too. Use this for new frames instead of a bare CreateFrame.
AA.frames = AA.frames or {}
function AA.GetOrCreateFrame(tag, frameType, parent, template)
    tag = tostring(tag)
    local f = AA.frames[tag]
    if not f then
        f = CreateFrame(frameType or "Frame", nil, nil, template)
        f:SetParent(parent or UIParent)
        AA.frames[tag] = f
    end
    return f
end

-- FIRST, before anything asks what game this is. aa/core/flavour.lua lives in
-- the LOADER, so a tester whose loader predates Flavour:IsClassic (added
-- 2026-09-27) ran every delivered engine with nav, the flight gate and the
-- classic settings pages all reading "not classic" -- see the file's header for
-- the log that found it. This gives an old loader's Flavour the methods today's
-- engine calls.
req("aa/systems/flavour_backfill.lua")

-- Items, spells, mounts, dismount. Loaded EARLY and with no dependencies of
-- its own beyond core/compat, because two very different things consume it:
-- aa/systems/navigation.lua's mount summon (at call time, so order is free)
-- and the Settings panel's mount picker (at CREATE time, so Actions must
-- exist before section 3).
-- FIRST, before anything that enumerates a folder.
--
-- Defines AA.ListSource / AA.SourceIsDir from the BUNDLE side. They used to live
-- in aa/core/engine_delivery.lua, which is in LOADER_SET and therefore frozen
-- into whatever .nn the customer installed -- so engine 2.149.3 shipped callers
-- to clients whose loader had no such function, and every discovery site raised
-- "attempt to call a nil value". Anything the bundle calls, the bundle defines.
req("aa/systems/source_index.lua")
-- AA.MemorySource: MergeFiles/Unload into Delivery.files for marketplace items
-- held in memory (never on disk). Bundle-side for the same reason as above.
req("aa/systems/memory_source.lua")

req("aa/systems/actions.lua")

-- Who is attacking the player. Reads AA.ObjectManager at TICK time, not load
-- time, so it may load before it -- and it must load before combat.lua, which
-- reads AA.Threat:GetEngagedCount as one of its three no-pull signals.
req("aa/systems/threat.lua")
if AA.Threat then pcall(function() AA.Threat:Init() end) end

-- The PvE engage-policy layer (4 modes; questing drives it via Objective).
-- After threat.lua because it reads AA.Threat:GetEngagedUnits for the Defence set.
req("aa/systems/pve_targeting.lua")
if AA.PvETargeting then pcall(function() AA.PvETargeting:Init() end) end

-- Descriptor dump/diff. Diagnostics only, no dependencies, off by default.
req("aa/systems/inspector.lua")
req("aa/systems/anti_afk.lua")
if AA.AntiAFK then pcall(function() AA.AntiAFK:Init() end) end

-- Auto-stop conditions (Settings -> Safety). Loaded next to anti_afk because it
-- is the same class of thing -- a path that stops the bot on its own -- and it
-- follows anti_afk's stop discipline exactly. Every condition defaults to 0 /
-- off, so this is inert until the owner sets a threshold.
req("aa/systems/safety.lua")
if AA.Safety then pcall(function() AA.Safety:Init() end) end

-- PvP trinket on CC while someone is dying (Settings -> Safety). Next to
-- safety.lua because it is the same family.
--
-- NOTE it loads BEFORE engine_host below, so AA.SafeTrinket (defined by the
-- vendored aa/ported/cmds/trinket.lua) does NOT exist yet at Init time. That is
-- fine and deliberate: the call happens at TICK time, by which point the engine
-- is up -- and if the engine gate is off it never fires, which is correct, since
-- there is no rotation running to protect.
req("aa/systems/trinket_assist.lua")
if AA.TrinketAssist then pcall(function() AA.TrinketAssist:Init() end) end

-- Settings > Combat owns the Burst, Bloom, Flee and Drink toggles. Read
-- AA.Engine at tick time so the file can load before the engine host.
req("aa/systems/combat_modes.lua")
if AA.CombatModes then pcall(function() AA.CombatModes:Init() end) end

-- Arena target callouts (Settings -> Combat). Reads teammate party chat during
-- arena PREP and drives the existing arena_target_priority setting.
--
-- Sits with trinket_assist and combat_modes because it is the same family: an
-- AA-owned PvP convenience that writes an engine setting and nothing else.
--
-- NO ENGINE DEPENDENCY AT ALL. It resolves slots from GetArenaOpponentSpec and
-- writes through AA.EngineSettings, so it works during prep whether or not a
-- rotation was ever loaded -- which matters, because prep is exactly when the
-- engine may not be up yet.
req("aa/systems/arena_callout.lua")
if AA.ArenaCallout then pcall(function() AA.ArenaCallout:Init() end) end

-- Talent import string overrides for the rotation settings "[Click to copy]"
-- lines. Pure data plus a lookup -- no Init, no ticker. Loaded here so
-- AA.TalentBuilds exists before any rotation settings page is rendered.
req("aa/systems/talent_builds.lua")

-- The standard "Build" tab every rotation gets (owner 2026-08-22). Renders the
-- talent import strings AND their honor talents from talent_builds.lua, so a
-- build added there appears in every rotation with no per-bundle edit. Loaded
-- AFTER talent_builds because it reads AA.TalentBuilds.BUILDS.
req("aa/ui/theme_sections.lua") -- Theme collapsible helpers (theme.lua is frozen in the loader)
req("aa/ui/rotation_build_tab.lua")
-- Read-only "Talent Tree" window for the classic rotations' Build tabs. Pure
-- display of AA.ClassicTalentBuilds + a builds list; loads its own data lazily.
req("aa/ui/classic_talent_view.lua")

-- Dev command bridge. Armed by the agent/ENABLED sentinel file alone, which
-- deploy.ps1 never creates -- so it cannot come up on a customer install.
-- agent.enabled in a profile is an opt-OUT for a single character.
-- See aa/core/agent.lua for why the second gate was dropped.
-- DEV-ONLY. NEVER IN THE LOADER; IN THE BUNDLE FOR BOT ADMINS ONLY.
-- agent.lua is not in any customer loader (pack_engine.loader_set(False)). Since
-- 2026-11-06 (owner: "all admins") it travels in the delivered bundle as a
-- catalogue "dev" item, which the site hands to bot admins and to nobody else,
-- so on every other install this file genuinely does not exist. That is the
-- normal state, not a failure -- hence the existence check rather than req(),
-- which would log "FAILED to load" on every customer boot and train everyone to
-- ignore that line. Delivery:Source answers for a delivered file, so the check
-- below finds it with no disk copy. Init() is called exactly once, here, and it
-- still needs the agent/ENABLED sentinel file on disk.
-- PRELOAD COUNTS AS PRESENT. AA.ReadSource checks delivery then disk, but while
-- SHIP_AGENT_FOR_TESTING is on agent.lua is baked into the loader as a preload
-- chunk -- present in neither. Checking ReadSource alone silently skipped the
-- bridge on the very build that was meant to ship it (2026-08-09).
local agentPath = ROOT .. "aa/core/agent.lua"
local PRELOAD = AA.Loader and AA.Loader.preload
local agentAvailable = (PRELOAD and PRELOAD[agentPath] ~= nil)
    or (AA.ReadSource and AA.ReadSource(agentPath) ~= nil)
if agentAvailable then
    req("aa/core/agent.lua")
end
if AA.Agent then pcall(function() AA.Agent:Init() end) end

-- The engine host is REQUIRED (so AA.EngineHost exists) but NOT loaded here.
-- Loading pulls in 196 vendored modules; the first run of that is triggered
-- deliberately from the Settings panel so a failure is observed rather than
-- turning into a boot loop. It moves to boot once proven.
-- WHICH GAME. Also required by aa/core/bootstrap.lua, which is the copy that
-- MATTERS for delivery -- the loader has to know the flavour before it asks the
-- server for a bundle.
--
-- It is required HERE AS WELL because bootstrap.lua is in LOADER_SET, i.e.
-- baked into the .nn the customer installs. MEASURED 2026-09-20: after
-- deploying flavour.lua and reloading, AA.Destroying / AA.EngineSettings
-- .HoldCombatFace / AA.Fishing._ourFlight were all present (they load from
-- here) while AA.Flavour was nil -- because the bootstrap.lua that actually ran
-- was the one baked into the loader on 2026-08-28, which has no such line. A
-- deploy cannot change a LOADER_SET file; only a loader ship can.
--
-- So this line is what makes the flavour readable in-game TODAY, on the loader
-- people already have. The module is idempotent (it just sets AA.Flavour), so
-- loading it twice once the new loader ships costs nothing.
req("aa/core/flavour.lua")

-- === CLASSIC SPELL RANKS =================================================
--
-- aa/data/<flavour>/class_spells.lua has no BASE counterpart -- retail has no
-- ranks, so there is nothing for it to stand in for. That makes reqFlavour the
-- wrong loader (it would fall back to a file that does not exist and log a
-- failure), so it goes through optional(), which treats absence as normal.
--
-- Loaded EARLY, before the data block, because AA.ClassicSpells reads it and a
-- rotation may ask on its first tick. The pcall is INLINE rather than calling
-- optional(): that helper is a local declared ~600 lines below, so naming it
-- here would resolve to a nil GLOBAL and throw at load -- valid Lua, caught
-- only at runtime.
do
    local flavour = (AA.Flavour and AA.Flavour:Get()) or "retail"
    local rel = "aa/data/" .. flavour .. "/class_spells.lua"
    local ok = pcall(function() return Host:Require(ROOT .. rel, AA) end)
    if AA.Log then
        AA.Log:Debug("Boot", "class spell ranks (%s): %s", flavour,
            ok and "loaded" or "absent")
    end

    -- === WHAT A SPELL IS, FROM THE CLIENT'S OWN DB2 =====================
    --
    -- Same shape and the same reason as the ranks above: per-flavour, no base
    -- counterpart, so absence is normal and optional() is the right loader.
    --
    -- MUST LOAD BEFORE combat_auras.lua, which reads it as its FIRST duration
    -- source. Before this existed that module learned durations from the combat
    -- log, and the maximum observed lifetime is bounded by how long the mob
    -- lives -- Corruption learned 1.2s against a real 12s, so every dot read as
    -- expiring a second after it landed and the rotation re-applied it on almost
    -- every tick.
    local sd = "aa/data/" .. flavour .. "/spell_data.lua"
    local okSD = pcall(function() return Host:Require(ROOT .. sd, AA) end)
    if AA.Log then
        AA.Log:Debug("Boot", "spell data (%s): %s, %d spell(s)", flavour,
            okSD and "loaded" or "absent",
            (AA.SpellData and AA.SpellData.count) or 0)
    end

    -- === PER-FLAVOUR INSTANCE TABLE ====================================
    --
    -- Same shape and the same reason as the two above: per-flavour, with NO
    -- retail base file, so reqFlavour is the wrong loader -- it would look for
    -- a base that does not exist and log a failure for the normal case.
    --
    -- AA.Instances is built from each client's OWN Map / MapDifficulty /
    -- DungeonEncounter / LFGDungeons tables (57 instances on classic_beta, 48
    -- classic_era, 63 anniversary, 172 classic). It replaces nothing on retail,
    -- which has no such table and is unaffected.
    --
    -- Wired here rather than beside instance_icons because that one DOES have a
    -- retail base and so legitimately goes through reqFlavour; this one cannot.
    local inst = "aa/data/" .. flavour .. "/instances.lua"
    local okIN = pcall(function() return Host:Require(ROOT .. inst, AA) end)
    if AA.Log then
        AA.Log:Debug("Boot", "instances (%s): %s, %d instance(s)", flavour,
            okIN and "loaded" or "absent",
            (AA.Instances and AA.Instances.count) or 0)
    end

    -- === PER-FLAVOUR SPELL EFFECTS ====================================
    --
    -- Immunity-granting spells and snares, from the client's own SpellEffect
    -- table. Per-flavour with NO retail base, like the three above, so a
    -- flavour without the file simply leaves AA.SpellEffects nil.
    local se = "aa/data/" .. flavour .. "/spell_effects.lua"
    local okSE = pcall(function() return Host:Require(ROOT .. se, AA) end)
    if AA.Log then
        local E = AA.SpellEffects
        local function cnt(t)
            local n = 0
            for _ in pairs(t or {}) do n = n + 1 end
            return n
        end
        AA.Log:Debug("Boot", "spell effects (%s): %s (%d school, %d damage, %d mechanic, %d snare)",
            flavour, okSE and "loaded" or "absent",
            cnt(E and E.schoolImmunity), cnt(E and E.damageImmunity),
            cnt(E and E.mechanicImmunity), cnt(E and E.snare))
    end
end
req("aa/systems/classic_spells.lua")
-- THE CLASSIC-NATIVE COMBAT LOG. Owns its own registered frame rather than
-- borrowing the vendored engine's dispatcher. BEFORE combat_auras and
-- kill_credit, which subscribe to it. Inert on retail.
req("aa/classic/combatlog.lua")
-- "This target refuses that spell", learned from the log. AFTER combatlog
-- (it subscribes to it) and BEFORE the framework (Spell:Castable reads it).
req("aa/classic/immunity.lua")
-- Crowd control and diminishing returns, learned from the same log. AFTER
-- combatlog (it subscribes to it) and, like immunity, BEFORE the framework.
--
-- IT LOADS BEFORE ITS OWN DATA AND THAT IS FINE: spell_classification.lua
-- (line ~581) and the lists (~396/399) come later in this file, so the module
-- resolves both LAZILY on first use rather than capturing nil at file scope --
-- the trap combatlog.lua documents for CombatLogGetCurrentEventInfo. Moving
-- this req() down to "fix" the order would instead break it, because the
-- framework and the rotations above need AA.ClassicCC to exist by then.
req("aa/classic/cc.lua")
-- Casts in progress, recent casts, cooldowns and interrupt lockouts by GUID,
-- from the same log. Resolves its spell data lazily, like cc.lua above.
req("aa/classic/casts.lua")
-- Auras from ANY source by GUID, from the same log (CombatAuras keeps only
-- ours). Positive evidence only; resolves its spell data lazily.
req("aa/classic/auras.lua")
-- Aura tracking from the combat log. Needed because every C_UnitAuras read is
-- refused for the whole of combat on this client (see the file header), which
-- is exactly when a rotation needs its dots.
req("aa/systems/combat_auras.lua")
-- Who killed what, for loot ownership. Same combat log subscription pattern.
req("aa/systems/kill_credit.lua")
-- Read-only quest data for Classic. No actions -- see the file header for the
-- unverified accept/turn-in question that gates any engine built on it. Depends
-- on nothing but C_QuestLog/C_Map, so its position here is not load-bearing.
req("aa/systems/quest_data_classic.lua")
-- Click the world map to travel there. Turns a map click into a destination and
-- hands it to AA.Travel; does no pathing of its own (AANav does all pathing).
-- Armed + modifier-gated by design: the consequence of a click is the character
-- walking off on its own.
req("aa/systems/map_travel.lua")
-- The Awful binding layer. AFTER classic_spells (it extends AA.ClassicSpells)
-- and harmless on retail, where Bind is simply never called.
req("aa/systems/classic_spellbind.lua")
-- The Classic-native rotation framework (Awful-shaped). AFTER the spell layer,
-- which it resolves ranks through, and after combat_auras, which it reads auras
-- from. Inert on retail: its ticker gates on AA.IsClassicFlavour().
-- The cast-by-cast combat trace (why / cost / refusals). BEFORE the framework,
-- which binds its reads to it as it loads.
req("aa/classic/combat_trace.lua")
req("aa/classic/framework.lua")

-- === ITEM APIS THAT WENT NAMESPACED ON CLASSIC ==========================
--
-- IsEquippedItem and GetItemCount are nil on Classic Beta (only C_Item.* exist),
-- and the vendored engine calls the flat names. They used to be shimmed onto the
-- real _G here; they are now seeded into the engine environment instead
-- (aa/core/engine_host.lua, "ITEM GLOBALS"), which is where every caller runs --
-- no Blizzard-looking global is left on the client. (A shim in compat.lua was
-- inert: it is in LOADER_SET and not replaced by a deploy; this file is.)

-- === FLAVOUR-AWARE DATA LOADING ==========================================
--
-- Owner, on Classic Beta with detection working: "lists is showing all the
-- retail data?" -- correct, and this is why. Every data file was required by
-- FIXED path, so knowing the flavour changed nothing about what got loaded.
--
-- reqFlavour(rel) prefers aa/data/<flavour>/<name>.lua and falls back to the
-- base (retail) file when that flavour has none.
--
-- FALLING BACK IS DELIBERATE, and it is the opposite of the delivery rule.
-- Serving a Classic client the retail BUNDLE is catastrophic -- a different
-- engine against a different API. A single retail DATA TABLE on a Classic
-- client is merely wrong, and the alternative is a nil table that takes the
-- feature out entirely. Generating a flavour's tables is incremental work, so
-- the fallback is what lets it be done one file at a time instead of all at
-- once. Each file says which it used at Debug so nothing is silently retail.
--
-- SAME PATHS IN DEV AND IN A BUNDLE. The flavour tree keeps its own path
-- (aa/data/classic_beta/x.lua) rather than being mapped onto the base path at
-- pack time, so this resolution behaves identically whether the tree came from
-- deploy.ps1 or from a downloaded bundle. pack_engine excludes the OTHER
-- flavours' trees, so a bundle still carries only one game's data.
-- Every decision is recorded on AA._flavourLoads so it can be inspected after
-- boot. Kept permanently rather than as throwaway debug: "which tables is this
-- client actually using?" is the first question to ask about any flavour bug,
-- and a Debug line is invisible unless the level happens to be right.
local function reqFlavour(rel)
    AA._flavourLoads = AA._flavourLoads or {}
    local F = AA.Flavour
    local flavour = F and F.Get and F:Get() or nil
    AA._flavourLoads[#AA._flavourLoads + 1] =
        tostring(rel) .. " flavour=" .. tostring(flavour)
    if flavour and flavour ~= "retail" then
        local name = rel:match("([^/]+)$")
        local dir = rel:match("^(.*)/[^/]+$")
        if name and dir then
            local alt = dir .. "/" .. flavour .. "/" .. name
            -- Host:Require throws for a missing file, and req() already
            -- pcall-guards and reports by name -- but a MISSING flavour file is
            -- the normal case, not a failure, so it must not be logged as one.
            local ok = pcall(function()
                return Host:Require(ROOT .. alt, AA)
            end)
            AA._flavourLoads[#AA._flavourLoads] =
                AA._flavourLoads[#AA._flavourLoads] .. " alt=" .. alt .. " ok=" .. tostring(ok)
            if ok then
                AA.Log:Debug("Boot", "%s -> %s (%s)", rel, alt, flavour)
                return true
            end
        end
    end
    return req(rel)
end


req("aa/core/engine_host.lua")
-- The engine environment exists now: the same no-parent-then-SetParent CreateFrame wrapper goes on it,
-- so a templated frame made by ported engine code or a bundle does not write $parent names into _G.
if AA._wrapCreateFrame and AA.EngineHost then AA._wrapCreateFrame("engine", AA.EngineHost.ENV) end
-- AA owns the rotation actor registry. Required before the bridge because the
-- bridge calls AA.ActorRegistry:Adopt() on the first rotation load; the table
-- itself is inert until then, so requiring it costs nothing if the engine never comes
-- up.
req("aa/core/actors.lua")

-- AA.EngineSettings -- the bridge that makes Settings > Combat and > Inventory
-- actually reach the engine. It writes AA.Engine.saved.<var>, which is what
-- aa/utils/score.lua, aa/utils/Spell.lua, aa/helpers/auto-target.lua and
-- aa/cmds/auto-repair.lua read at runtime.
--
-- PLACED BEFORE THE BRIDGE ON PURPOSE, one slot earlier than the author of the
-- file suggested. It works by WRAPPING AA.EngineHost.Load (there is no
-- engine-loaded event in the tree), and Load's only caller is
-- engine_bridge.lua's _ensureEngine. So the wrapper has to be installed before
-- any bridge code can run, or a load that happens during Bridge:Init() below
-- would slip past it and the stored settings would never be pushed.
-- engine_host.lua above is what defines Load, so this is the first safe slot.
req("aa/systems/engine_settings.lua")
if AA.EngineSettings then pcall(function() AA.EngineSettings:Init() end) end

-- Clipboard fallback for the rotations' "Talent Build: [Click]" controls.
--
-- IMMEDIATELY AFTER engine_settings, because that file is what fires
-- AA_ENGINE_LOADED, and this one only listens. Registering the listener before
-- the engine can possibly load is what makes the ordering safe rather than
-- lucky -- the walk is triggered later, from the Settings panel or the bridge.
--
-- The 27 bundles that carry a copy button capture `AA.protected.CopyToClipboard`
-- at their own load time, so the shim has to be in place before any rotation
-- loads. It is, by a wide margin: Bridge:LoadRotation calls _ensureEngine (and
-- so fires AA_ENGINE_LOADED) before it reads a single bundle file.
--
-- MIND WHICH `AA` THAT IS. In a bundle, `AA` is the second vararg = the ENGINE
-- table (AA.Engine / LN), which is where `protected` actually lives. In a HOST
-- module like copy_box.lua, `AA` is the host table, which has no `protected`
-- field at all. Conflating the two is what left the shim uninstalled for every
-- bundle until 2026-08-18 -- see the note in copy_box.lua's install().
req("aa/systems/copy_box.lua")
-- Text for the Settings > Travel "Nav server" block (pure, no AA reads).
req("aa/systems/nav_conn.lua")

-- Lists: the store, its catalog + defaults, and the dev-only editor.
--
-- ORDER: the data files populate AA.ListCatalog / AA.ListCatalogByVar /
-- AA.ListDefaults, which aa/systems/lists.lua reads, so they load first. The
-- PANEL lives in section 3 with the other UI and gates itself on AA.Admins.
--
-- Same slot as engine_settings above and for the same reason: lists are an engine
-- SETTING (AA.Engine.settings.global_lists, read via AA.Engine.GetList), so the store
-- has to exist before anything can load an engine that reads them.
req("aa/core/admins.lua")
-- The profession INDEX (a ~2 KB table, no recipes) must precede the catalog:
-- lists_catalog.lua builds its Professions section from AA.ProfessionIndex at
-- load time. The recipe files themselves stay lazy -- AA.ProfessionPack is
-- req()'d further down with the other packs.
reqFlavour("aa/data/professions/index.lua")
-- Class trainer prices for the Trainer Assistant plugin. Optional by
-- nature: only classic flavours have one generated, and the plugin says
-- "cost unknown" rather than failing when the table is absent.
-- NOT ON RETAIL (owner, 2026-10-19): there is no base file, so on retail
-- reqFlavour fell through to req() and logged "FAILED to load
-- aa/data/trainer_costs.lua" on every boot. Retail has no trainer costs to
-- load. An unreadable flavour still tries (a nil is not "retail").
do
    local F = AA.Flavour
    local fl = F and F.Get and F:Get() or nil
    if fl ~= "retail" then reqFlavour("aa/data/trainer_costs.lua") end
end
reqFlavour("aa/data/lists_catalog.lua")
reqFlavour("aa/data/lists_general.lua")
reqFlavour("aa/data/lists_internal.lua")
reqFlavour("aa/data/lists_pve.lua")
reqFlavour("aa/data/lists_pvp.lua")
-- Defaults for lists a ROTATION declares but whose own registration does not
-- reach AA.listDefaults -- see the file header. Must follow lists_pvp.lua so
-- AA.ListDefaults already exists.
reqFlavour("aa/data/lists_rotations.lua")
-- The same recovery, done mechanically for the other 29 rotation-declared
-- lists: their own `defaultList` scraped out of the declaration by
-- tools/gen_rotation_lists.py. Fill-only, and it skips any var the catalog or
-- lists_rotations.lua above already owns, so it must follow both.
reqFlavour("aa/data/lists_rotations_generated.lua")
reqFlavour("aa/data/lists_areatriggers.lua")
-- MACHINE-DERIVED list entries (AA.ListDefaults overlay), generated offline by
-- tools/gen_lists.py from the Encounter Journal harvest + DB2. MUST load LAST of
-- the lists_* files: its merge is "fill the gap only", so it has to see the
-- final curated state to know what a gap IS. Loaded earlier it would fill an id
-- a later curated file also defines, and the curated row -- the one with the
-- rank / importance the machine cannot produce -- would be the one dropped.
reqFlavour("aa/data/lists_generated.lua")
-- Lists PROJECTED from the lists above (devour_magic_dispel_list from the magic
-- rows of pve/pvp_dispels). Must follow lists_generated.lua: derived from the
-- curated state alone it would miss every machine-derived row.
reqFlavour("aa/data/lists_derived.lua")
reqFlavour("aa/data/areatriggers_pve_catalog.lua")

-- FULL dungeon + raid area-trigger coverage, SPLIT PER INSTANCE MAP.
-- 8,386 rows across 119 maps, ~2.4 MB, generated by
--   tools/gen_areatrigger_list.py --tiers 516 514 505 503 499 396 395 124 74 \
--       73 72 70 68 --include-raids --split-dir aa/data/areatriggers
--
-- ONLY THE INDEX IS PAID AT BOOT (~14 KB): which maps have a catalog, how many
-- rows each holds, which tier. The per-map files are read on demand by
-- AA.AreaTriggers:LoadForMap(mapId) and cached.
--
-- THIS IS THE THING [NAV-16.4] REGRETS NOT DOING. The arena pre-bake grids
-- were req()'d at boot and "every customer login now parses ~2.9 MB of Lua it
-- did not before". Same shape of data, same size, opposite decision: a player
-- is inside exactly one instance at a time, so one instance is what gets
-- parsed. Do NOT add req() lines for the individual aa/data/areatriggers/
-- <mapId>.lua files -- that would reintroduce the cost this split removes.
reqFlavour("aa/data/areatriggers/index.lua")
req("aa/systems/areatrigger_pack.lua")

-- AA.ProfessionPack -- lazy per-profession recipe access, same shape as
-- AA.AreaTriggers above (one boot-time index, per-slug files read on demand
-- and cached; see aa/systems/professions_pack.lua for the full rationale).
-- aa/data/professions/index.lua is generated by tools/gen_professions.py from
-- Wowhead + DB2, offline -- 14 professions / 11830 recipes as of build 69587.
-- The index itself is req()'d above, before lists_catalog.lua (which reads it).
req("aa/systems/professions_pack.lua")

-- CURATED dungeon mechanic overrides (AA.DungeonMechanics). Hand-edited, and
-- the ONLY hand-edited file in this stack. It exists because a tooltip says
-- where an ability LANDS and never where you should STAND -- Axe Toss derives
-- as "avoid" from perfectly accurate text while the correct play is to carry it
-- onto the boss. Loaded AFTER the generated catalog because it overrides it.
reqFlavour("aa/data/dungeon_mechanics.lua")
-- MDT route enemy data (dungeonIdx -> enemyIdx -> {npc,count}); the M+ route
-- plugin (Phase 2) reads it + the live MDT saved-var route. Generated offline.
reqFlavour("aa/data/mdt_enemies.lua")
-- MDT CLONE IDENTITY (AA.MDTCoords): world spawn position -> (enemyIdx,cloneId).
-- The route plans per CLONE and a live mob only exposes an npcId, so without
-- this the plugin cannot tell two clones of one id apart -- and 75-100% of a
-- dungeon's forces-relevant clones share their id with a clone in another pack.
-- MDT's own per-clone coordinates are in its PRIVATE addon namespace (it
-- publishes no global even when loaded), so this cannot be read at runtime and
-- has to be a generated file. Keyed by INSTANCE map id; carries the MDT
-- snapshot + client build it was captured against, which the plugin checks.
reqFlavour("aa/data/mdt_coords.lua")
reqFlavour("aa/data/areatrigger_shapes.lua")
-- CAST spellId -> frontal cone / rect geometry (AA.SpellShapes). A cone is not
-- an areatrigger and spawns no object, so bot_move's object sweep cannot see
-- one; the hostile-caster pass in aoeCircles() reads this instead. Generated
-- offline (tools/gen_spell_shapes.py). Pure geometry -- the damaging SET stays
-- curated in lists_areatriggers.lua above.
reqFlavour("aa/data/spell_shapes.lua")
-- spellId -> damage / tick period / duration / school (AA.AreaTriggerEffects).
-- Generated offline (tools/gen_areatrigger_effects.py). READ ITS HEADER BEFORE
-- USING THE NUMBERS: `dmg` is a PRE-SCALING base point, not HP, and only 1,834
-- of 14,823 rows carry any amount at all -- the "on enter, cast spell X" rows
-- are server-side and in no client table. `dur == -1` means NEVER EXPIRES and
-- must not be compared numerically. `harmful` is never emitted as false;
-- absent means UNKNOWN, which means possibly dangerous.
reqFlavour("aa/data/areatrigger_effects.lua")
-- === GEOMETRY THE DB2 EXTRACT CANNOT ANSWER ===============================
-- areatrigger_shapes.lua carries 14,667 rows but only 2,246 of them (15%) have
-- a radius: the createProperties -> shape-table join simply has no row for most
-- spells, and the generator emits a PLACEHOLDER shape="circle" with no radius
-- when it fails (gen_areatrigger_shapes.py:291-294). These two files fill that
-- hole from OUTSIDE DB2 and are ranked around it by AA.Danger.GeometryRadius.
--   danger_geometry.lua        CURATED, ours, hand-authored, currently empty.
--                              Outranks everything. Hand-edit it; there is no
--                              generator and adding one would be wrong.
--   danger_geometry_evade.lua  GENERATED from a captured third-party set
--                              (tools/gen_danger_geometry_evade.py). Ranked
--                              ABOVE DB2 only where THEY flagged the radius
--                              measured, BELOW DB2 otherwise. PvE dungeon
--                              content only -- it contains none of the arena
--                              ids the owner observed live.
-- A THIRD, UNSHIPPED SOURCE now sits between them: LIVE-MEASURED radii, read
-- off the areatrigger objects themselves at a self-calibrated offset and kept
-- in the character's config profile rather than in any file here (see LIVE
-- RADIUS AUTO-MEASUREMENT in aa/systems/danger.lua). It outranks both tables
-- below and is outranked only by danger_geometry.lua. It is mentioned here
-- because reading this list and concluding "these two files are the whole
-- non-DB2 answer" would now be wrong.
-- Both must load AFTER areatrigger_shapes.lua so the precedence chain in
-- danger.lua can see all three tables however it is entered.
reqFlavour("aa/data/danger_geometry.lua")
reqFlavour("aa/data/danger_geometry_evade.lua")
-- === TRASH ABILITY NAMES THE DUNGEON JOURNAL CANNOT GIVE US ===============
-- areatriggers_pve_catalog.lua comes out of the Dungeon Journal, and the
-- journal documents BOSS abilities only -- trash is not in it at all. This is
-- the same third-party capture's `pending` list: 49 spell ids with a NAME and
-- deliberately nothing else (no radius, no shape, no duration, no grade,
-- because their rows carry none). CAST id space, established by overlap and
-- NOT the space a live AreaTrigger reports -- 46/49 are MDT enemy cast ids and
-- only 4/49 are in areatrigger_shapes.lua. Read it through
-- AA.Danger.AbilityInfo, which returns WHICH table answered.
reqFlavour("aa/data/danger_abilities_3p.lua")
-- Boss-mod ability data: cast spellId -> {dungeon, boss, name, color, intent,
-- cd, npc, enc, map, src}. Joins to the MDT catalog by spell id.
--
-- WIDENED 2026-09-13 from LittleWigs-Midnight-only (147 spells) to BigWigs +
-- ALL LittleWigs expansions + DBM: **5,001 spells from 1,781 modules**.
--
-- TWO SIGNALS, AND THEY ARE NOT THE SAME THING:
--   color   BigWigs/LittleWigs message colour (red=avoid, yellow=on-you) --
--           a classification we have to interpret.
--   intent  DBM's own constructor name, which IS the instruction:
--           interrupt(541) dodge(571) dispel(174) gtfo(146) run(150)
--           moveaway(122) defensive(118) switch(97) ...
-- A spell can carry both; the merge is field-by-field so neither dialect's
-- signal is lost when the other also describes it.
--
-- Generated offline (tools/gen_bossmods.py --all); DEV-INTERNAL addon data.
reqFlavour("aa/data/bossmods.lua")
-- WHOLE-GAME Encounter Journal harvest (AA.JournalAbilities): every tier,
-- instance, boss encounter and boss ability the CLIENT documents -- 213
-- instances, 1,118 encounters, 8,556 distinct ability spell ids on build
-- 69587. Read live off C_EncounterJournal rather than DB2, so it is
-- patch-current by construction and carries the per-ability icon flags DB2
-- does not expose. Generated offline (tools/dump_encounter_journal.sh then
-- tools/build_spell_lists.py).
-- READ ITS HEADER BEFORE ACTING ON IT. `flagged` is the client's own
-- classification (Interruptible, Magic/Curse/Poison/Disease, Tank Alert,
-- Deadly, Enrage, Bleed) and is authoritative. `inferred` -- avoid, soak,
-- spread, cc -- is a READING OF JOURNAL PROSE with no flag behind it: each row
-- carries the phrase that decided it and `amb = true` when its bullet named
-- more than one spell. The two are separate tables on purpose and an id must
-- never be promoted from the second to the first.
-- This is a REFERENCE table, wider and shallower than the M+ catalog above --
-- it has no radius, no geometry and no mechanic ruling, and does not replace
-- areatriggers_pve_catalog.lua for anything the danger plugin asks.
reqFlavour("aa/data/journal_abilities.lua")
-- === WHERE AN ITEM COMES FROM ===========================================
-- itemID -> boss + instance, GENERATED from the client's own Encounter
-- Journal by tools/dump_ej_loot.ps1 + tools/gen_item_sources.py. The Gear
-- Codex uses it because murlok publishes no source field on any gear item.
-- RAID AND DUNGEON DROPS ONLY -- see the file header for what it cannot cover.
reqFlavour("aa/data/item_sources.lua")
-- enchantmentID -> name/icon. Most enchants are not items, so the Gear Codex
-- has no name or icon for them without this (tools/gen_enchant_data.py).
reqFlavour("aa/data/enchant_data.lua")
-- item name -> id, current expansion. The only handle we have on an
-- embellishment: murlok gives it the id of the GEAR it sits on
-- (tools/gen_item_names.py).
reqFlavour("aa/data/item_names.lua")
-- Dungeon/raid name -> the Encounter Journal badge, for the Gear Codex PvE
-- views (tools/gen_instance_icons.py).
reqFlavour("aa/data/instance_icons.lua")

-- Food and drink item ids, split by what they RESTORE, so `buy.foodKeep` and
-- `buy.drinkKeep` can be counted apart. CORRECTED 2026-11-09: this file is the
-- consumables catalogue (AA.ConsumablesData, tools/gen_consumables.py); nothing
-- ever built AA.Consumables.food / .drink from it, so the split never ran live.
-- aa/systems/buying.lua now builds both lists from the catalogue
-- AA.Consumables:Load accepted (Buying._splitFromCatalogue), and ranks food and
-- drink by it (Buying._bestFood).
--
-- FLAVOUR-ONLY AND OPTIONAL, deliberately not reqFlavour: there is no base
-- (retail) file, so reqFlavour's fallback would report a missing-file failure on
-- every retail boot. And there must NEVER be an empty base stub -- buying.lua
-- treats a PRESENT table as authoritative, so empty tables would read as
-- "0 food, 0 drink" and send the bot shopping for something it cannot count.
-- Absent is the correct signal for "this flavour cannot tell them apart", and
-- Wants() falls back to the combined ClassID 0 / SubclassID 5 check.
do
    local F = AA.Flavour
    local flavour = F and F.Get and F:Get() or nil
    if flavour then
        local rel = "aa/data/" .. flavour .. "/consumables.lua"
        local ok = pcall(function() return Host:Require(ROOT .. rel, AA) end)
        AA._flavourLoads = AA._flavourLoads or {}
        AA._flavourLoads[#AA._flavourLoads + 1] = rel .. " optional ok=" .. tostring(ok)
        if not ok and AA.Log then
            AA.Log:Debug("Boot", "no consumables table for %s, so food and drink "
                .. "will be counted together", tostring(flavour))
        end
    end
end
-- === WHAT A SPELL DOES, from the client's own enums ======================
-- The journal above answers WHICH BOSS uses a spell and carries authoritative
-- flags for interrupt and dispel -- but it has NO FLAG for crowd control, so CC
-- there is inferred from prose (44 rows, 26 ambiguous). spellcategories.Mechanic
-- answers it outright for 9,732 spells, plus dispel type (14,474) and DR
-- category (1,601), read straight off the DB2 extract.
--
-- KEY ON THE MECHANIC ID, NEVER THE NAME: 22/33/34/35 all read "infected" and
-- 25/29 both read "invulnerable". M.mechanicName is for display only.
--
-- M.interruptFlags is what interrupts THAT SPELL'S OWN CAST (movement, damage)
-- and is NOT "can I kick this" -- see the file header before using it.
reqFlavour("aa/data/spell_classification.lua")
-- === THE TWO IMPORTED MODULES =====================================
-- aa/scripts/mplus-danger and aa/scripts/mplus-route are FAITHFUL ports of a
-- third-party addon's two modules (owner, 2026-09-06: "the exact same gui
-- toggles, names and data ... port as is then update"). Their code reads THEIR
-- field names, so these two tables are the source literals byte for byte and
-- must not be reshaped, merged or renamed.
--   AA.MonoEvadeData  four SEPARATELY-KEYED id spaces -- areatrigger 68,
--                     missile 70, cast 20, aura 10 -- plus their deny-lists.
--                     Merging them would silently corrupt the data; see the
--                     file header.
--   AA.MonoMDTCoords  1,257 world spawn fingerprints over 8 dungeons, keyed by
--                     INSTANCE map id, carrying the MDT/client version pins the
--                     route port refuses to draw without.
-- NOT duplicates of danger_geometry_evade.lua / mdt_coords.lua: those are the
-- same captures RESHAPED for our own code and keep their own consumers.
reqFlavour("aa/data/mono_evade_data.lua")
reqFlavour("aa/data/mono_mdt_coords.lua")
-- OURS, not part of the port: 89 Midnight S2 cast-shape rows for ids the
-- imported catalogue does not cover. Merged into the CASTINGS space only, and
-- every row is unverified, so evade_draw.lua:378 hides them until a developer
-- turns on showUnverified. See aa/scripts/mplus-danger/evade_extra.lua.
reqFlavour("aa/data/spell_index_castings.lua")
-- Gather-node catalogues harvested from Wowhead, because node templates are
-- SERVER-SIDE and absent from the client extract (build_69273's
-- objects/gameobjects.csv has 31,736 rows and ZERO of TypeID 25). Each file
-- carries byId/expansion/byExpansion/byName plus an `info` record per id with
-- zones, required profession + skill level, zone level band and the item table
-- the node yields. Generated by tools/gen_gather_nodes.py; see each file's
-- header for its coverage argument.
--
-- Consumed as an ADDITIONAL match source, NEVER as a whitelist: fishing.lua's
-- objMatches checks the live GameObjectType first, then these tables, then
-- name substrings. An id absent here means NOT KNOWN YET, never NOT A NODE.
reqFlavour("aa/data/fishing_pools.lua")   -- AA.FishingPools, 233 entries
reqFlavour("aa/data/herb_nodes.lua")      -- AA.HerbNodes
-- uiMap id -> expansion (tools/gen_uimap_expansion.py); read by AA.Routes to tag
-- a recorded route with the expansion of the zone it was recorded in.
reqFlavour("aa/data/uimap_expansion.lua")
-- uiMapArtID -> every world-map overlay for that map art, reproducing what
-- C_MapExplorationInfo.GetExploredMapTextures(uiMapID) returns for an EXPLORED
-- overlay (tools/gen_map_overlays.py). Base-only (no per-flavour fork exists
-- yet), so this loads the same table on every flavour; the classic_beta-only
-- Map Reveal plugin (aa/scripts/map-reveal.lua) is what actually reads it.
reqFlavour("aa/data/map_overlays.lua")
reqFlavour("aa/data/mining_nodes.lua")    -- AA.MiningNodes
-- 19 further pool ids+names mined from TrinityCore's TDB world dump, an
-- INDEPENDENT reconstruction of the same server-side template table. Merges
-- non-destructively into AA.FishingPools.byId (Wowhead's richer record always
-- wins) and rebuilds byName, so it MUST load after fishing_pools.lua above.
-- TEMPLATES ONLY -- TDB's pool SPAWNS stop at Cataclysm, so this can name a
-- pool and never locate one. See MD/10-tools/game-data-pipelines.md [GDP-16].
reqFlavour("aa/data/fishing_pools_tdb.lua")

-- Projects the three harvest tables above into the three Gathering lists the
-- catalog declares (fishingPools / herbNodes / miningVeins). Those lists were
-- declared on 12 Sep with a full field schema and NOTHING ever set their
-- `defaults` keys, so they shipped looking finished and rendered empty -- a
-- missing defaults key is not an error, Lists:Defaults just returns {}.
--
-- MUST load after fishing_pools/herb_nodes/mining_nodes (it reads their
-- `.info`) and after fishing_pools_tdb (so the merged pool set is the one
-- projected). Holds no node data of its own -- an empty list here means the
-- harvest above did not load, which is exactly what you want to notice.
reqFlavour("aa/data/lists_gather.lua")

-- GATHER NODE POSITIONS (AA.GatherCoords) -- 241,051 nodes from the GatherMate2
-- data pack, the FIRST source we have that answers "WHERE is a node", not just
-- "what is one". Covers Midnight: 13,334 nodes across Harandar, Eversong,
-- Zul'Aman, Voidstorm and Atal'Aman, incl. 409 fishing nodes.
--
-- COORDS ARE uiMap FRACTIONS (0..1), NOT WORLD. The consumer converts in game
-- with C_Map.GetWorldPosFromMapPos(uiMapID, ...). Converting offline would emit
-- numbers that look like world coordinates and are wrong on any map with a
-- non-trivial assignment -- so it is deliberately not done.
--
-- CROWDSOURCED: absence means nobody recorded it yet, NEVER "no node here".
-- A prior that seeds a search, never a whitelist that can reject a real node.
--
-- Load cost measured on real PUC-Lua 5.1: 3ms for fish, 90ms for herb+mine
-- (198,006 nodes). Cheap enough to load unconditionally; the split into one
-- file per category is so a future build can drop one it does not use.
reqFlavour("aa/data/gather_fish.lua")
reqFlavour("aa/data/gather_herb.lua")
reqFlavour("aa/data/gather_mine.lua")
reqFlavour("aa/data/gather_timber.lua")
reqFlavour("aa/data/gather_treasure.lua")
reqFlavour("aa/data/gather_gas.lua")
reqFlavour("aa/data/gather_arch.lua")
-- No Init() call here: aa/systems/lists.lua has no Init -- it publishes AA.Lists
-- at file scope and reads/writes AA.Config on demand. An `if AA.Lists then
-- pcall(AA.Lists.Init) end` would have been a swallowed no-op, which is the
-- exact class of bug that hid ObjectManager:GetPlayerPosition from the Gatherer
-- for a whole session.
req("aa/systems/lists.lua")
-- A list row's dispel conditions, added to the engine's own registry.
req("aa/systems/dispel_rules.lua")


req("aa/core/engine_bridge.lua")
if AA.EngineBridge then pcall(function() AA.EngineBridge:Init() end) end

-- AA.Combat -- GetRotation and the no-pull supervisor. AFTER the bridge, which
-- it reads for "is a rotation loaded", and after threat.lua above. Both are
-- resolved at CALL time so the order is documentation rather than a hard
-- requirement, but reading this file top to bottom should say which way the
-- dependencies point.
req("aa/systems/combat.lua")
-- The rotation-control seam. After combat.lua, which it wraps; before anything
-- that decides whether the rotation may act.
req("aa/systems/rotation_control.lua")
if AA.Combat then pcall(function() AA.Combat:Init() end) end

-- AA.Defend -- fight back when attacked with nothing selected. AFTER combat.lua
-- (it reuses Combat:_fightIsReal) and after threat.lua (it consumes
-- Threat:GetEngagedUnits, which is computed at 10Hz and until now discarded).
-- Both are resolved at TICK time, so the order is documentation rather than a
-- hard requirement. It writes ONLY the client target -- never AA.Engine.enabled,
-- which AA.Combat:_supervise alone owns.
req("aa/systems/target_players.lua")    -- AA.TargetPlayers: "Target enemy players" policy (Settings > Combat, default OFF)
req("aa/systems/target_priority.lua")   -- AA.TargetPriority: caster before melee before minion (pure)
req("aa/systems/defend.lua")
if AA.Defend then pcall(function() AA.Defend:Init() end) end

-- Star/heart state for rotations. Loaded after the bridge because auto-resume
-- calls EngineBridge:LoadRotation; Init only SCHEDULES that, so nothing loads
-- until the session is authenticated.
req("aa/systems/char_prefs.lua")   -- AA.CharPrefs: rotation_prefs and script_prefs both need it
req("aa/systems/rotation_prefs.lua")
if AA.RotationPrefs then pcall(function() AA.RotationPrefs:Init() end) end

-- Scripts. NOT interface code -- these three are the author-facing API, the
-- per-character star/heart/hidden state, and the discovery/lifecycle/marketplace
-- manager, so they belong beside their twin rotation_prefs above rather than in
-- section 3 with the panels. aa/ui/panels/scripts.lua is the only UI piece and
-- stays in section 3.
--
-- ORDER IS REQUIRED: script_api -> script_prefs -> script_install ->
-- script_manager -> panel. The manager reads AA.API and AA.ScriptPrefs, and
-- takes SCRIPT_ROOT plus every market.json operation off AA.ScriptInstall at
-- FILE SCOPE (`local Install = AA.ScriptInstall`), so script_install must be
-- loaded before it or that upvalue is nil and discovery dies on the first
-- folder. Its Init() reads AA.Auth (loaded at the top of this section) to gate
-- auto-load on LOGIN_SUCCESS. Nothing here touches Steering/Travel/etc at load
-- time -- a starred script that does is only executed by AutoResume, two
-- seconds after login, long after this whole file has finished.
req("aa/core/script_api.lua")
req("aa/systems/script_prefs.lua")
req("aa/systems/script_install.lua")
req("aa/data/catalogue.lua")
req("aa/systems/entitlements.lua")
req("aa/systems/script_manager.lua")
-- AA.TaskHandoff: resumes a Task Manager queue on the character a "swap to
-- character" step logged into (read by ScriptManager:AutoResume at login).
req("aa/systems/task_handoff.lua")
if AA.Entitlements then pcall(function() AA.Entitlements:Init() end) end
if AA.ScriptManager then pcall(function() AA.ScriptManager:Init() end) end

-- AA.McpBridge: the CUSTOMER MCP bridge (plan 2026-11-03 C2) -- a fixed,
-- argument-checked command table over <root>/mcp/ files, no arbitrary Lua.
-- After Entitlements because arming asks AA.Entitlements:Owns("mcp-addon")
-- (a KNOWN answer, unknown = disarmed). Everything else it drives (Navigation,
-- EngineBridge, the Rotations panel) is resolved at CALL time. In the bundle,
-- NOT in tools/pack_engine.py LOADER_SET, so an engine ship delivers it.
req("aa/systems/mcp_bridge.lua")
if AA.McpBridge then pcall(function() AA.McpBridge:Init() end) end

-- Ships the /aa start|stop|pause control macros, once, guarded (see the file).
req("aa/systems/macros.lua")
if AA.Macros then pcall(function() AA.Macros:Init() end) end

-- AANav. Loaded here, but the shim can only be INSTALLED once the engine env
-- exists, so EngineHost:Load() calls Install() at the end of a successful load.
req("aa/systems/nav.lua")
if AA.Nav then pcall(function() AA.Nav:Init() end) end

-- Object manager. A READER over the engine's 17 object lists rather than a second
-- scanner -- see the file header for why V1's own bucketing is not ported.
-- Loaded before steering because MoveTo targets come out of it.
-- Generated areatrigger id -> name table (7675 entries) from the build 68453
-- DB2 join. Pure data, no dependencies, so it loads before the object manager
-- that reads it.
reqFlavour("aa/data/areatrigger_names.lua")

-- Service NPC world positions (AA.ServiceNPCData), imported from V1 and
-- auto-generated from TDB -- bankers, mailboxes, vendors, repairers, flight
-- masters and more, each with x/y/z and a map id. Pure data, no dependencies.
--
-- It loads HERE, with the other data tables, because aa/systems/travel.lua
-- (line 255) reads it to resolve a destination that is beyond anything the
-- object manager can see. The object manager only holds what the client has
-- streamed in, which is what capped "go to nearest" at 1000 yd; this table is
-- what removes that cap, so it must be present before travel.lua loads.
reqFlavour("aa/data/service_npcs.lua")

-- Pet battle encounter registry (AA.PetBattleData) -- a list of battle
-- masters, not a single hard-coded target; see design spec section [13].
-- Pure data, no dependencies, so it loads with its siblings above. Consumed
-- by aa/systems/pb_team.lua (below, loaded beside pb_script.lua) at call time.
--
-- The registry SHIPS EMPTY: battle masters are content packs
-- (aa/packs/petbattle/<slug>/encounters.lua), filled in by LoadPacks right
-- after it. AA.ContentPacks loads first because LoadPacks lists them with it;
-- it is loaded once, here, for both consumers -- the pet battle FSM below and
-- Gatherer's route registry (asked at Discover time, long after boot). It needs
-- only AA.ListSource / AA.ReadSource (source_index.lua, section 1) and
-- AA.Flavour, both already present; AA.Entitlements is read at CALL time and an
-- absent one allows.
req("aa/systems/content_packs.lua")
reqFlavour("aa/data/petbattle.lua")
if AA.PetBattleData and AA.PetBattleData.LoadPacks then
    pcall(function() AA.PetBattleData:LoadPacks() end)
end

-- AA.QuestRead -- the only place World Quest state is read from the client.
-- Depends only on aa/core/taint.lua (AA.Unwrap/AA.UnwrapNum/AA.SafeBool, both
-- already installed in section 1), so it may load this early. wq_pack.lua
-- right below it does not consume it, but the later WQ engine modules
-- (world_quests.lua, wq_work.lua) require both, so this sits just ahead of
-- its sibling.
req("aa/systems/quest_read.lua")

-- AA.QuestState -- the taint-safe read facade over the quest log (log, objectives,
-- status predicates, auto-quest detection, objective area). Pure reader, no ticker.
req("aa/systems/quest_state.lua")

-- World Quest data packs (AA.WQPack). Generated offline by tools/wq_pack.py,
-- one file per uiMapId under aa/data/world_quests/, LAZY-loaded on first use --
-- so this require costs nothing at boot; it only registers the accessor.
--
-- It loads here, with the data tables, because it has no dependency beyond
-- AA.Log, and the WQ engine that consumes it (a later plan) must be able to
-- assume it is already present.
req("aa/systems/wq_pack.lua")

-- AA.WQLive -- the live-synthesis fallback, UNCONDITIONAL since 2026-09-07.
-- Builds a pack-SHAPED record from C_QuestLog.GetQuestObjectives (through
-- AA.QuestRead above) for a quest the offline pack has never heard of --
-- measured 2026-09-07, that is every world quest in current content.
--
-- PLACED HERE, between wq_pack.lua and wq_work.lua: it is the SIBLING of the
-- pack loader (an alternative source of the same record shape, never a
-- replacement -- wq_pack.lua's nil-means-skip rule is untouched), it consumes
-- AA.QuestRead which loads above, and both its consumers are below --
-- world_quests.lua's admission check and wq_work.lua's name-matched candidate
-- search, each resolving AA.WQLive at CALL time and guarded for its absence.
req("aa/systems/wq_live.lua")

-- AA.WQWork -- the per-objective-type World Quest handlers (Task 4: types 0
-- Monster and 1 Item; Task 5 adds 2/3/19). PLACED HERE, between wq_pack.lua
-- and world_quests.lua, exactly as the plan specifies: it consumes wq_pack's
-- record shape directly (record.o[i].id, record.o[i].c) and is consumed BY
-- world_quests.lua's WORKING state (guarded there with `if AA.WQWork then`,
-- so load order is documentation, not a hard dependency -- every call it
-- makes into AA.ObjectManager/AA.Navigation/AA.Threat/AA.Looting/AA.QuestRead
-- is resolved at CALL time, and all of those load elsewhere in this file).
req("aa/systems/wq_work.lua")

-- AA.WQZones -- the MAP side of World Quest scanning: expansion -> continent
-- (the one hardcoded table), continent -> zones DERIVED live from
-- C_Map.GetMapChildrenInfo, zone -> game instance, and therefore which zones
-- the bot can actually reach right now.
--
-- PLACED HERE, immediately above world_quests.lua: it is what that file's
-- _buildQueue asks for its scan set, and what the World Quests panel's
-- expansion/zone dropdowns are built from -- one module so the engine and the
-- UI cannot disagree about what "Midnight" means. Its only dependencies are
-- AA.Config, AA.Travel (resolved at CALL time, for the player's instance) and
-- the taint helpers from section 1, so it may load anywhere after those.
req("aa/systems/wq_zones.lua")

-- AA.WorldQuests -- the World Quest engine's state machine, queue and the
-- two unattended-operation safety valves (time budget, stall detection).
--
-- PLACED HERE: after wq_pack.lua and wq_work.lua directly above (its packs
-- are what queue admission enforces the eligibility rule [WQ-6.2] against,
-- and wq_work.lua is what its WORKING state dispatches to) and after
-- threat.lua near the top of this file (AA.Threat:IsInCombat() drives the
-- combat handoff to AA.RotationControl -- see rotation_control.lua,
-- registered after combat.lua below). All three dependencies are resolved
-- at CALL time, not load time, so this ordering documents intent rather
-- than being load-bearing -- but it belongs beside its siblings rather than
-- scattered elsewhere in the file.
req("aa/systems/world_quests.lua")

req("aa/systems/object_manager.lua")
if AA.ObjectManager then pcall(function() AA.ObjectManager:Init() end) end

-- AA.PBScript -- the pet battle script engine. Pure Lua, no dependencies at
-- all, so it may load anywhere; it sits beside its siblings.
req("aa/systems/pb_script.lua")

-- AA.PBApi -- the only C_PetBattles / C_PetJournal caller. Depends on
-- AA.Log/AA.SafeBool/AA.UnwrapNum (core, already installed) and AA.Actions /
-- AA.Engine (both resolved at CALL time, so load order relative to them is
-- free). Must load before pb_team.lua, which calls AA.PBApi directly.
req("aa/systems/pb_api.lua")

-- AA.PBTeam -- pet + ability loadout loader, built on AA.PBApi and
-- AA.PetBattleData (both above).
req("aa/systems/pb_team.lua")

-- AA.PetBattle -- the pet battle FSM (IDLE -> PREPARE -> HEALING ->
-- TRAVELING -> ENGAGING -> BATTLING -> POSTBATTLE -> PREPARE ...). Built on
-- AA.PBApi / AA.PBScript / AA.PBTeam / AA.PetBattleData (all above), and on
-- AA.ObjectManager / AA.Navigation (both resolved at CALL time, so this only
-- needs to load after its own siblings). Always loaded, inert until :Start().
req("aa/systems/petbattle.lua")

-- Pet Battle feasibility probe -- diagnostic only, registers /aapbprobe and
-- nothing else. Consumes AA.ObjectManager (above) at CALL time. Delete once
-- the pet battle port passes its in-game acceptance.
-- DEV-ONLY: gated on AA.Agent (agent.lua is absent from customer builds), so
-- /aapbprobe is not registered on a customer install. Nothing else references it.
if AA.Agent then req("aa/systems/pb_probe.lua") end

-- Arena navmesh: baked per-arena walkable grids (offline bake tool,
-- tools/arena_nav/, see docs/superpowers/plans/2026-08-11-arena-navmesh.md)
-- plus AA.ArenaNav's runtime load/query/PathTo. Data first -- six pure
-- string-table assigns, no dependencies of their own -- then the runtime
-- module. Both steering.lua and bot_move.lua below resolve AA.ArenaNav at
-- CALL time (guarded with `if AA.ArenaNav then`), so this ordering is
-- documentation rather than a hard requirement -- but it belongs ahead of
-- both, since bot_move._tick loads a map's grid on arena entry and
-- steering.MoveTo reads IsAvailable/PathTo on every arena move.
--
-- THESE FILES ARE ABSENT FROM EVERY CUSTOMER INSTALL, BY DESIGN.
-- The arena grids now live in `arenamaps/` (repo root -> runtime
-- scripts/autoazerothV2/<flavour>/arenamaps/), NOT in the engine bundle:
-- tools/pack_engine.py's EXCLUDE_PREFIXES drops "arenamaps/", so the grids never
-- enter bundle.json. They are ~9 MB of AAENC1-doubling hex that repeatedly blew
-- the delivery download (the -28 timeout, 2026-08-28) -- and unlike rotations
-- they are plain navmesh DATA, not licensed, so they ship out-of-band: the
-- customer downloads the arena-maps zip once and drops it into
-- scripts/autoazerothV2/<flavour>/arenamaps/, and these optional() requires read it off
-- disk. The degrade is designed for -- arena_nav.lua's queries are
-- IsAvailable()-gated, so a customer who never downloaded them just loses the
-- pre-bake fallback and nothing else.
--
-- So `req` is the WRONG loader here. It logs at ERROR and names the file, which
-- is right for a module that should exist and does not; these SHOULD NOT exist
-- on a customer install, and every one of them logged an ERROR at every login
-- (19 lines, reported live 2026-08-28). That is not cosmetic: an error log full
-- of expected failures is one a customer stops reading and we stop trusting.
--
-- `optional` is the same require with the failure demoted to one Debug line.
-- It is deliberately NOT a general-purpose helper -- an absent file is only
-- acceptable where the consumer is gated, which for arena_nav it is.
local function optional(rel)
    local ok = pcall(function() return Host:Require(ROOT .. rel, AA) end)
    if not ok and AA.Log then AA.Log:Debug("Boot", "optional data absent: %s", rel) end
    return ok
end

optional("arenamaps/index.lua")
optional("arenamaps/559.lua")
optional("arenamaps/562.lua")
optional("arenamaps/572.lua")
optional("arenamaps/617.lua")
optional("arenamaps/980.lua")
optional("arenamaps/1134.lua")
optional("arenamaps/1504.lua")
optional("arenamaps/1505.lua")
optional("arenamaps/1552.lua")
optional("arenamaps/1672.lua")
optional("arenamaps/1825.lua")
optional("arenamaps/1911.lua")
optional("arenamaps/2167.lua")
optional("arenamaps/2373.lua")
optional("arenamaps/2509.lua")
optional("arenamaps/2547.lua")
optional("arenamaps/2563.lua")
optional("arenamaps/2759.lua")
req("aa/systems/arena_nav.lua")

-- AA.Arena -- the positioning vocabulary (InRange / InLoS / EnemiesAround /
-- InCover). A THIN wrapper over the engine's own object model, which already
-- computes reach-aware distance and line of sight; see the file header for the
-- measurement showing our arena code used exactly one of those calls.
--
-- Loaded here, before steering and bot_move, because they are its consumers.
-- It has no load-time dependency on the engine itself -- every function
-- resolves AA.Engine at CALL time and answers a documented default when the
-- engine is down -- so its position relative to the engine walk does not
-- matter, only its position relative to the code that asks it questions.
req("aa/systems/arena_helpers.lua")

-- Key-steering. Loaded after Nav because MoveTo() paths through AA.Engine.path,
-- which is AANav's shim. Owns no movement until movement.mode is "steer" --
-- the engine's click-to-move stays in charge by default, so this is inert on a
-- customer install until someone turns it on.
-- Ray-ring sensing. Steering asks it which way is open when stuck, so it must
-- exist first.
req("aa/systems/lidar.lua")
-- Decides what a stall means and remembers blocked spots. After lidar (it reads
-- the ray ladder's table), before steering (which asks it). Presses no keys.
req("aa/systems/blocked.lua")
-- Buffers stuck-on-object reports and sends them to the site once a minute.
req("aa/systems/nav_object_report.lua")
-- Sends every stuck to the site with enough to replay it. Told by steering, water
-- and island expeditions, all after it. Presses no keys.
req("aa/systems/stuck_upload.lua")
-- Strips secrets from text before a bug report leaves the machine. Pure, no state.
req("aa/systems/bug_redact.lua")
-- Builds a bug report (bundle + last ten minutes of log), uploads the draft and
-- reads the tester's history. After bug_redact, which scrubs it. Presses no keys.
req("aa/systems/bug_capture.lua")
-- The Settings > Bugs page (AA.BugsTab). Defines functions only; Theme is
-- handed to Build by settings.lua, which loads later.
req("aa/ui/panels/bugs_tab.lua")
-- Spawned game objects the navmesh does not have (carts, gear piles, fires):
-- their footprints go on every route request and Steering walks round them.
-- After blocked (it reads the learned ones), before nav and steering.
req("aa/systems/obstacles.lua")
-- Told how every move ended (Steering:_finish) and decides when being stuck is
-- terminal: the Warn, the notification, the owner's last resort. Before
-- steering, which tells it. Presses no keys.
req("aa/systems/stuck_report.lua")
-- Says why a rotation is idle in a fight. Told by AA.debug.spell and the engine
-- tick. Presses no keys.
req("aa/systems/rotation_trace.lua")
-- Declared answers to enemy spells on our timers. Off by default
-- (combat.reactions). Registers on the engine tick from OnReady.
req("aa/systems/reactions.lua")
-- The one list of what could not be walked to. Steering writes it (how a move
-- ended) and every picker reads it, so it is here, before the first of them.
-- Presses no keys.
req("aa/systems/unreachable.lua")
-- Who may turn the character this tick (route, rotation cast face, AA.Facing,
-- the player's right-mouse). Before steering, which asks it. Presses no keys.
req("aa/systems/face_owner.lua")
req("aa/systems/humanise.lua")
req("aa/systems/steering.lua")
-- Dev-only walked-trail recorder (/aa moverec start <label> | stop). Samples
-- position/facing/speed to logs/moverec-<label>.csv; presses no keys.
req("aa/systems/move_recorder.lua")
-- In the water: breath, rising, and climbing out (2026-10-15). Steering calls
-- it at call time; it presses only the ascend/jump keys, and only in water.
req("aa/systems/water.lua")
-- Doors and gates as obstacles. Loaded AFTER steering because the
-- behavioural fix (DO NOT WALK AT A WALL) lives there and needs nothing
-- from this file -- doors.lua currently only CAPTURES the open transition
-- so the closed bit can be named from evidence rather than guessed at.
req("aa/systems/doors.lua")
if AA.Doors then pcall(function() AA.Doors:Init() end) end
if AA.Steering then pcall(function() AA.Steering:Init() end) end

-- Click-to-move as a script-facing API (owner request 2026-08-01). The
-- navigation stack moves to key-steering, but the primitive stays exposed and
-- supported. After steering because To() stops steering before handing over,
-- so AA.Steering must already exist.
req("aa/systems/click_to_move.lua")

-- The draw tap: read what every rotation DRAWS in the world and classify each
-- mark as intent (GO_HERE on an enemy / GO_AWAY from a void zone / SELF_RADIUS /
-- ALLY), so movement can act on decisions the rotations have already made.
--
-- WHY HERE, between click_to_move and bot_move -- two constraints, both real:
--   AFTER aa/core/engine_host.lua (line 132), because everything the tap
--   shadows is ENGINE state: it reads AA.Engine.DrawCallbacks and takes the
--   live DrawLib draw context off the first callback that fires. Nothing is
--   touched at LOAD time -- the tap is default-OFF and installs lazily on
--   Enable() -- but AA.Engine must be a real table by the time anything calls
--   in, and engine_host is what makes it one.
--   BEFORE aa/systems/bot_move.lua, which is the intended consumer of
--   AA.DrawTap:Marks(). A consumer that loads first would capture nil.
-- Costs nothing until enabled: no callback is wrapped, no drawing primitive is
-- shadowed and no table is allocated until AA.DrawTap:Enable() runs.
req("aa/systems/draw_tap.lua")

-- Per-spec healer facts (heal range, CC escapes) for the arena healer band search.
req("aa/systems/healer_profiles.lua")

-- PvP movement director. Services the rotations' AA.BotForceMove calls (arena +
-- rated BG) by steering through AA.Steering. After steering because it drives
-- it, and inert until a script sets AA.BotMove:SetActive(true) -- so loading it
-- costs nothing when nobody is in an arena.
req("aa/systems/bot_move.lua")

-- The questing movement brain (travel via AA.Navigation + position via Steering,
-- gated by BotMove:Archetype). After bot_move so BotMove:Archetype exists; its
-- Stop is wired into aa/core/halt.lua's mover list.
req("aa/systems/quest_mover.lua")
if AA.QuestMover then pcall(function() AA.QuestMover:Init() end) end

-- QuestInteraction: accept / turn-in / use-item-on-NPC. The NPC-dialog side of
-- questing; reads success from the quest log, never a frame (this unlocker's
-- ObjectInteract is a soft interact). Needs the engine's protected layer
-- (UseItemByName) and the object manager, both up by here.
req("aa/systems/quest_interaction.lua")
if AA.QuestInteraction then pcall(function() AA.QuestInteraction:Init() end) end

-- RXPAdapter: reads the RestedXP guide the USER has loaded and normalises it
-- into a route -- quest order, pickups, turn-ins, which creature to kill, the
-- class trainer stops, and the zone chain in `next`.
--
-- BEFORE QuestEngine, because the engine is its consumer. It is a pure reader
-- with no ticker of its own, so loading it costs nothing when no guide is
-- present: Available() answers false with a reason and the engine carries on
-- working the quest log exactly as it does today.
-- Resting: eat, drink and stand back up between fights. Pure reader plus one
-- UseItem; it has no ticker of its own and is driven by whoever owns the
-- character, which today is the quest engine. Before it, for that reason.
-- Buying: food, drink and ammo from a merchant that is ALREADY open. It never
-- travels; the vendor gate gets us there. Separate from selling.lua because
-- selling must never spend.
-- Every vendoring setting (sell trip, bags-full slots, repair, restock) has ONE
-- key, read through this. Before buying/merchant_visit/quest_engine/state.
req("aa/systems/vendor_cfg.lua")
if AA.VendorCfg then pcall(function() AA.VendorCfg:Init() end) end
-- AA.VendorDefer: Questing's "stay for a stack" -- the vendor gate asks it
-- before a full-bags sell trip. Pure reader, no ticker.
req("aa/systems/vendor_defer.lua")
-- AA.VendorHearth: Vendoring's "use the Hearthstone for a long vendor walk"
-- (classic only, off by default) -- the vendor gate asks it before a trip.
req("aa/systems/vendor_hearth.lua")
-- AA.TravelHearth: Questing's "hearth when it is clearly faster" (classic only,
-- on by default) -- the step walk asks it before a long leg (QuestEngine:_travelHearth).
req("aa/systems/travel_hearth.lua")
req("aa/systems/buying.lua")
if AA.Buying then pcall(function() AA.Buying:Init() end) end

req("aa/systems/resting.lua")
if AA.Resting then pcall(function() AA.Resting:Init() end) end

req("aa/systems/equipping.lua") -- AA.Equipping: the RXP .equip / .itemStat directives. Pure reader plus one protected equip; no ticker. Before rxp_adapter/quest_engine, its consumers.
req("aa/systems/rxp_adapter.lua")
req("aa/systems/guide_source.lua") -- AA.GuideSource: registry of guide addons (RXP built in). Not yet read by any consumer.
req("aa/systems/polestar_adapter.lua") -- AA.Polestar: read-only second guide source, classic_beta only; registers itself below.
req("aa/systems/guide_sync.lua") -- AA.GuideSync: does the quester's step match the guide addon's own cursor (advice only)
if AA.Polestar then pcall(function() AA.Polestar.Register() end) end
-- QuestingV2: hand-authored guides (one quest file = one step), classic_beta.
-- Dependency order: file format, folder, compiler, title lookup, then the
-- provider, which registers itself with AA.GuideSource (autoEligible = false:
-- "auto" never picks it). No ticker; the folder is read only on Select.
req("aa/systems/hand_guide_file.lua")    -- AA.HandGuideFile: validate / JSON
req("aa/systems/hand_guide_folder.lua")  -- AA.HandGuideFolder: guides/<guide>/[N] *.json
req("aa/systems/hand_guide_compile.lua") -- AA.HandGuideCompile: quest -> one engine step
req("aa/systems/hand_guide_lookup.lua")  -- AA.HandGuideLookup: quest title / objectives
req("aa/systems/hand_guide.lua")         -- AA.HandGuide: the "questingv2" guide provider
req("aa/systems/quest_book.lua") -- AA.QuestBook: one record per quest (guide + Forever index + log), saved per character. After rxp_adapter (its pairing helpers), before quest_engine (its consumer); ticked by the engine, read by /aa quest <id>.
if AA.RXP then pcall(function() AA.RXP:Init() end) end

-- AA.Trainer: what to learn at an open trainer window, one proved purchase at
-- a time. Reads the list, decides, buys, closes -- walks nowhere and opens
-- nothing; the quest engine's train arm hands it the guide step's goal. Before
-- the engine only for tidiness: it is looked up at call time.
req("aa/systems/trainer.lua")
-- QuestEngine: the hands-off questing FSM. Ticks decide->travel->handler->
-- interact, driving QuestState/QuestMover/PvETargeting/Looting/QuestInteraction.
-- Last of the quest systems so all of them exist when its Tick runs; its Stop is
-- wired into aa/core/halt.lua's mover list.
req("aa/systems/quest_engine.lua")
if AA.QuestEngine then pcall(function() AA.QuestEngine:Init() end) end

-- === THE GUIDE ACTIONS' ARMS (RXP fix backlog Wave 3, 2026-10-22) ========
-- AA.QuestArms is the registry behind QuestEngine:_routeArm: which module
-- carries out each RestedXP action the engine has no arm of its own for
-- (cast, stable, petlearn, skillup, craft, abandon, destroy, farm, manual and
-- the useOnSlot / castOn / pickpocket fields), the owner switches in front of
-- them, and the built-in abandon / destroy / farm / manual arms. The modules
-- after it are one per Wave 4 package and start as STUBS that decline --
-- the engine then passes the step with a note, never parks the route. All
-- are looked up at CALL time, so the order here is tidiness only; none has a
-- ticker or an Init.
req("aa/systems/quest_arms.lua")
req("aa/systems/quest_cast.lua")          -- AA.QuestCast        P4-A  cast, castOn
req("aa/systems/quest_objectives.lua")    -- AA.QuestObjectives  QuestingV2 layer 2: talk, emote, escort, duel, follow, wait, usespell, fly (after quest_cast, whose helpers usespell reuses)
req("aa/systems/hunter_pet.lua")          -- AA.HunterPet        P4-B  stable, petlearn
-- Feeding, Beast Training and the pet's stance / attack for the classic hunter
-- levelling rotation (+ the food-trip and class-trainer hooks). Looked up at
-- call time by AA.Buying, AA.ClassTrainerStop and the rotation.
req("aa/systems/hunter_pet_care.lua")     -- AA.HunterPetCare
req("aa/systems/rogue_quest.lua")         -- AA.RogueQuest       P4-C  pickpocket, lockpicking skillup
req("aa/systems/guide_craft.lua")         -- AA.GuideCraft       P4-D  craft, skillup, useslot
req("aa/systems/warlock_quest.lua")       -- AA.WarlockQuest     P4-F  observer: shards, grimoires
req("aa/systems/event_quest.lua")         -- AA.EventQuest       P4-G  event fights
req("aa/systems/guide_route_advisor.lua") -- AA.GuideRouteAdvisor P4-I advice at a guide's end
req("aa/systems/guide_interact.lua")      -- AA.GuideInteract    service / emote / .gossip pages on interact steps (classic_beta)
-- P4-H: guide object-name aliases. classic_beta only and optional, like the
-- transports table below; there is no retail file.
do
    local F = AA.Flavour
    local flavour = F and F.Get and F:Get() or nil
    if flavour == "classic_beta" then
        local rel = "aa/data/classic_beta/guide_object_aliases.lua"
        local ok = pcall(function() return Host:Require(ROOT .. rel, AA) end)
        AA._flavourLoads = AA._flavourLoads or {}
        AA._flavourLoads[#AA._flavourLoads + 1] = rel .. " optional ok=" .. tostring(ok)
        -- The owner's per-quest routes (AA.QuestRouteOverrides), read by
        -- QuestEngine:_routeOverrideTick at call time. Same shape: optional.
        local rel2 = "aa/data/classic_beta/quest_route_overrides.lua"
        local ok2 = pcall(function() return Host:Require(ROOT .. rel2, AA) end)
        AA._flavourLoads[#AA._flavourLoads + 1] = rel2 .. " optional ok=" .. tostring(ok2)
    end
end

-- EZNav: standalone live Detour mmtile navmesh reader (tile parsing + async
-- A* + funnel smoothing + corridor replanning + navmesh raycast), vendored
-- from a working desktop build and adapted to V2's Host.platform.File.Read
-- and AA.EZNav namespace -- see aa/systems/eznav.lua for the full adaptation
-- notes. SELF-CONTAINED: nothing else in the tree calls into it yet
-- (bot_move.lua/steering.lua/arena_nav.lua integration is a separate task),
-- so it costs nothing beyond its own OnUpdate ticker until AA.EZNav:TestPath/
-- TestSnap or GeneratePath is called directly. Loaded here, after
-- bot_move.lua, purely because that is where the arena-movement stack ends;
-- there is no load-order dependency in either direction.
req("aa/systems/eznav.lua")

-- Dragonriding / dynamic flight. Ported from V1 essentially unchanged: it is
-- already key-driven (SetPitch / JumpOrAscendStart / AscendStop /
-- MoveForwardStart-Stop, ZERO click-to-move calls), which is the same idiom
-- aa/systems/steering.lua uses. The one edit made on porting is documented in
-- the file: V1 published its ray-scan helpers as AA.Lidar, which in V2 is a
-- DIFFERENT module that Steering depends on, so flight's is AA.FlightLidar.
--
-- Flight expects to be ticked with an elapsed delta and to run ALWAYS, not only
-- while the bot is running -- it has a leg in the air to finish. V1 drove it
-- from a central OnUpdate over AA.systems (their bootstrap.lua:139-168, with
-- Flight in the ALWAYS_TICK set). V2 has no such central loop -- every system
-- owns its own ticker -- so it gets an OnUpdate frame here, which is the same
-- cadence V1 gave it.
req("aa/systems/flight.lua")
if AA.Flight then
    local flightTicker = CreateFrame("Frame")
    flightTicker:SetScript("OnUpdate", function(_, elapsed)
        if not AA.Flight then return end
        local ok, err = pcall(AA.Flight.update, AA.Flight, elapsed)
        if not ok then
            AA.Log:Error("Flight", "Tick error: %s", tostring(err))
        end
    end)
end

-- Go-there-and-prove-it. Composes ObjectManager (find) + Steering (arrive) +
-- ObjectInteract (act) + a caller predicate (confirm). Loaded last of the
-- three because it drives both.
req("aa/systems/interact.lua")
if AA.Interact then pcall(function() AA.Interact:Init() end) end

-- What happens at a merchant window Interact opened: sell, repair, buy, close
-- (tester, 2026-10-09). Interact starts a visit at the confirm; Selling and
-- Buying are resolved at call time, so their later load order does not matter.
req("aa/systems/merchant_visit.lua")
if AA.MerchantVisit then pcall(function() AA.MerchantVisit:Init() end) end

-- Zeppelins and boats: board, ride, get off (owner, 2026-10-14). Before the
-- guide reader asks AA.Transport.IsTransportText; everything else it reaches
-- (object manager, steering, Nav) is resolved at call time.
req("aa/systems/transport.lua")
if AA.Transport then pcall(function() AA.Transport:Init() end) end

-- Undercity's lifts and their doors (owner, 2026-10-14). Asked from
-- QuestEngine._walk; the object manager, Steering and Navigation at call time.
req("aa/systems/lift.lua")
if AA.Lift then pcall(function() AA.Lift:Init() end) end

-- The Slave script's parts (2026-10-15; docs/superpowers/specs/2026-10-15-slave-design.md).
for _, f in ipairs({ "slave_link", "slave_follow", "slave_assist", "slave_buffs", "slave_trade", "slave_inventory", "slave_errand", "slave_status", "slave_gate", "slave_guide" }) do
    req("aa/systems/" .. f .. ".lua")
end

-- Travel: "go to nearest X". Needs the object manager (to find the target),
-- steering (to walk it) and Nav (to route it), so it loads after all three.
req("aa/systems/travel.lua")
if AA.Travel then pcall(function() AA.Travel:Init() end) end

-- AA.Delves -- read-only Delve catalogue for the Delves script's dropdown
-- (aa/scripts/delves/panel.lua). No dependency on anything else here (it
-- calls C_Map/C_AreaPoiInfo directly, resolved at CALL time, same as
-- travel.lua above), so it may load anywhere; placed beside travel.lua
-- because both are "read the current map" systems. No Init() -- it has no
-- ticker or event registration, only an on-demand :List().
req("aa/systems/delves.lua")

-- The movement ROUTER: fly-or-walk to a world point, one call.
--
-- LOADS AFTER FLIGHT AND TRAVEL, AND THAT ORDER MATTERS IN ONE DIRECTION
-- ONLY. Navigation resolves AA.Flight / AA.Travel / AA.Steering at CALL time,
-- never at load, so a wrong order here could not nil-capture them (that is the
-- defect class that cost this project Spell.lua:935). It sits here because it
-- is the layer above those three and reading the file list top-to-bottom
-- should say so.
--
-- What genuinely does depend on this file existing is aa/systems/flight.lua,
-- loaded above: flight reports every arrival and every failure by reading
-- AA.Navigation._callback (38 guarded references). Without this module flight
-- flies correctly and never tells its caller it got there. Navigation is
-- therefore not an optional extra on top of the flight port -- it is the other
-- half of it. See the header of aa/systems/navigation.lua.
req("aa/systems/navigation.lua")
-- Aggro rings (spec 2026-10-05-aggro-rings-design.md). Reads the object
-- manager; draws through navigation's draw hooks; moves nothing.
req("aa/systems/aggro.lua")
-- Pull control (spec 2026-10-07-pull-control-design.md): the pure rules -- how
-- many mobs a pull brings, which target, where to fight it. After aggro (the
-- rings and Aggro.ClearSpot) and threat (AttackerSet), both above. Its caller,
-- the quest engine, is required earlier and reads AA.PullControl at CALL time,
-- so the order between those two does not matter. Moves nothing by itself.
req("aa/systems/pull_control.lua")
-- Kiting (2026-10-15): a ranged class steps back from a slowed melee mob
-- between casts, asking PullControl's melee-spot road. Moves nothing itself;
-- the quest engine's meleeSpotOwns calls its Tick.
req("aa/systems/kiting.lua")
-- Face the mob while moving (2026-10-15): pure keys/worth rules and a lease
-- the drag, a kite step and a melee spot raise; Steering reads AA.FaceMove
-- at call time. Moves nothing itself.
req("aa/systems/face_move.lua")
-- The questing retreat (Fleeing:QuestTick, 2026-10-06). The file existed for
-- weeks and was never required -- measured live 2026-10-07: AA.Fleeing was nil
-- on a running client, so the quest engine's `local F = AA.Fleeing` found
-- nothing and never fled. After aggro (Aggro.ClearSpot) and navigation.
req("aa/systems/fleeing.lua")
-- Hurt (<= 45%), nobody on us: retreat from the camp and rest, no new pull (2026-11-09).
-- Looked up at call time by the quest engine's Tick.
req("aa/systems/low_recovery.lua")        -- AA.LowRecovery
-- Stop a fleeing ENEMY (owner, 2026-10-15): "is the target running away" plus a
-- per-class stun / root / snare / ranged finisher that the classic levelling
-- bundles call at the top of their priority list (C.FleeStop.Act). After the
-- framework (it hangs itself on AA.Classic), threat and pull control (read at
-- call time). Casts only when a bundle asks; moves nothing.
req("aa/systems/flee_stop.lua")
if AA.FleeStop then pcall(function() AA.FleeStop:Init() end) end
-- Nav helper globals (AA_DryLandNear -- the shore-solve fishing swarm mode needs).
-- Was referenced but never defined; without it swarm fishing blacklists every
-- pool ("No walkable shore"). Must load before aa/systems/fishing.lua below.
req("aa/systems/nav_api.lua")

-- AA.Routes: the shared recorded-route store (user_routes/). Written by the Route
-- Recorder plugin, read by Fishing, the Gatherer and Mount Farms -- so it lives
-- here, not in the plugin, and loads before every one of those.
req("aa/systems/routes.lua")

-- AA.NpcCapture: user-captured service NPCs (user_npcs/), merged into
-- AA.ServiceNPCData so Travel can reach them. Same shape and same reason as
-- AA.Routes above -- the store is an ENGINE system so Travel does not need the
-- Route Recorder plugin loaded to see a capture.
--
-- AFTER the service NPC data itself (loaded at the aa/data step above), because
-- Init() merges into that table and a merge into a table that does not exist
-- yet is a silent no-op.
req("aa/systems/npc_capture.lua")
if AA.NpcCapture then pcall(function() AA.NpcCapture:Init() end) end

-- AA.GuideServices: vendors, repairers, trainers, flight masters and
-- innkeepers read out of the RestedXP guides the user has installed, merged
-- into AA.ServiceNPCData beside the captures (owner, 2026-10-07: "we really
-- need to find a better method of finding vendors and repair NPC's too").
-- classic_beta only -- on any other flavour its Refresh declines.
--
-- AFTER rxp_adapter (it converts coordinates through AA.RXP.NormaliseStep),
-- travel and navigation, and AFTER npc_capture: a captured row wins a tie with
-- a guide row, so the captures have to be in the table first. RestedXP parses
-- its guides after login, so this Init may find none; Travel re-asks on every
-- table lookup (Travel:_refreshGuideRows).
req("aa/systems/guide_services.lua")
if AA.GuideServices then pcall(function() AA.GuideServices:Init() end) end

-- AA.ServiceLearn: every merchant, trainer, taxi and bind window that opens
-- records the NPC it belongs to through AA.NpcCapture, and CanMerchantRepair()
-- decides who repairs (owner, 2026-10-07: repairers are still the gap). It also
-- gives the object manager its title-candidate policy and the names it has
-- proved. classic_beta only -- on any other flavour Init does nothing.
--
-- AFTER npc_capture (it writes through it) and guide_services (a capture makes
-- a guide row stand down, and a "cannot repair" answer demotes a guide claim).
req("aa/systems/service_learn.lua")
if AA.ServiceLearn then pcall(function() AA.ServiceLearn:Init() end) end

-- AA.ServiceClaims: the imported service lists -- QuestieDB's Forever flavour
-- cross-checked against HandyNotes NPCs -- as CLAIMS (owner, 2026-10-13: "tie
-- in the new vendor locations for repair and selling and the travel -> go to
-- nearest X ... all tied in with the data we now have"). Travel asks it as the
-- last tier of its lookup; it confirms or drops each row as the character
-- plays. classic_beta only.
--
-- AFTER npc_capture and service_learn: a claim stands down for a capture of the
-- same NPC, and it keeps its own state in the capture store.
--
-- ITS DATA IS FLAVOUR-ONLY AND OPTIONAL, deliberately not reqFlavour, for the
-- reason the consumables table gives above: there is no base (retail) file and
-- there must never be one -- these are claims about ONE game's world. The
-- module says whether it wants the file at all (SC:Wanted, a flavour test), so
-- no other flavour so much as looks for it.
req("aa/systems/service_claims.lua")
if AA.ServiceClaims and AA.ServiceClaims.Wanted and AA.ServiceClaims:Wanted() then
    local F = AA.Flavour
    local flavour = F and F.Get and F:Get() or nil
    -- The QuestieDB 1.0.11 refresh (same shape, adds the f flag) is preferred;
    -- the original list is the fallback if it is missing or fails to load.
    local rel = "aa/data/" .. tostring(flavour) .. "/service_claims_1011.lua"
    local ok = pcall(function() return Host:Require(ROOT .. rel, AA) end)
    if not (ok and AA.ServiceClaimsData) then
        AA.ServiceClaimsData = nil
        rel = "aa/data/" .. tostring(flavour) .. "/service_claims.lua"
        ok = pcall(function() return Host:Require(ROOT .. rel, AA) end)
    end
    AA._flavourLoads = AA._flavourLoads or {}
    AA._flavourLoads[#AA._flavourLoads + 1] = rel .. " optional ok=" .. tostring(ok)
    if not ok and AA.Log then
        AA.Log:Warn("Boot", "No imported service list for %s (%s), so vendors, repairers "
            .. "and trainers are found from captures and guides only.", tostring(flavour), rel)
    end
    pcall(function() AA.ServiceClaims:Init() end)
end

-- AA.ItemVendorClaims / QuestClaims / NpcSpawnClaims / ObjectSpawnClaims:
-- QuestieDB 1.0.11 claims (CBAPI-23), classic_beta only, ~3 MB in all. The
-- module loads each data file on FIRST USE, never at engine start. No consumer yet.
req("aa/systems/questie_claims.lua")
req("aa/systems/dive.lua") -- AA.Dive: breath budget + underwater task classification (classic_beta)
req("aa/systems/spawn_hunt.lua") -- AA.SpawnHunt: spawn-first hunt points from the Polestar task target list + spawn claims

-- AA.VendorItems: item -> sellers CLAIMS by category (ForeverVendors ids, owner approved
-- 2026-11-08, CBAPI-23). classic_beta only; lazy data. aa/systems/vendor_items.lua.
req("aa/systems/vendor_items.lua")

-- Town stop: entering a town, top up food / ammo, repair and sell at a merchant
-- within reach (the claims above, the captures). Asked once per quest engine
-- tick (QuestEngine:Tick, above the vendor gate). aa/systems/town_stop.lua.
req("aa/systems/town_stop.lua")
if AA.TownStop then pcall(function() AA.TownStop:Init() end) end

-- Class trainer stop: a levelling character walks to its class trainer when it has
-- spells it can afford and has not learned (classic_beta only; QuestEngine:Tick,
-- under the town stop). aa/systems/class_trainer_stop.lua.
req("aa/systems/class_trainer_stop.lua")
if AA.ClassTrainerStop then pcall(function() AA.ClassTrainerStop:Init() end) end

-- Classic boats and zeppelins (GENERATED by AA/tools/world-graph/build_classic_graph.py):
-- AA.ClassicTransports, keyed by TaxiPath id. Flavour-only and optional, like the claims above;
-- there is no retail file and there must never be one.
do
    local F = AA.Flavour
    local flavour = F and F.Get and F:Get() or nil
    if flavour == "classic_beta" then
        local rel = "aa/data/classic_beta/transports.lua"
        local ok = pcall(function() return Host:Require(ROOT .. rel, AA) end)
        AA._flavourLoads = AA._flavourLoads or {}
        AA._flavourLoads[#AA._flavourLoads + 1] = rel .. " optional ok=" .. tostring(ok)
    end
end

-- Travel > Towns & Cities on classic_beta (GENERATED by tools/gen_classic_towns.py):
-- AA.ClassicTownsData, turned into the dropdown list by AA.ClassicTowns. Flavour-only
-- and optional, like the claims above; there is no retail file and there must never be one.
req("aa/systems/classic_towns.lua")
if AA.ClassicTowns and AA.ClassicTowns.Wanted and AA.ClassicTowns:Wanted() then
    local rel = "aa/data/classic_beta/towns.lua"
    local ok = pcall(function() return Host:Require(ROOT .. rel, AA) end)
    AA._flavourLoads = AA._flavourLoads or {}
    AA._flavourLoads[#AA._flavourLoads + 1] = rel .. " optional ok=" .. tostring(ok)
end

-- The selected flight route, drawn in the world and always visible. AFTER
-- navigation and flight (it reads Flight:TerrainBelow and GetCruiseAltitude),
-- and it resolves the gatherer at CALL time -- the script loads later, and the
-- overlay simply draws nothing until it exists.
req("aa/systems/route_overlay.lua")

-- Death recovery. Loads AFTER navigation and flight because a corpse run drives
-- both -- it resolves them at call time, so the order is not strictly required,
-- but keeping it here documents the dependency rather than hiding it.
-- Discord webhook alerts. Loads BEFORE recovery, which calls
-- AA.Notifications:Send at three points -- those calls have been guarded
-- no-ops since recovery landed because this module did not exist yet.
req("aa/systems/notifications.lua")

-- Shadow-mode reporting of runtime introspection (/dump, /script, DevTools_Dump)
-- against the AA namespace. Loads AFTER notifications because it posts through
-- the same Host.HTTP path, and after auth is available so a report can name the
-- account -- but it has no hard dependency on either: with no auth the account
-- reads "?" and the report still goes.
--
-- It never blocks, prints or errors, so a failure here is invisible by design.
-- That is exactly why it is Init'd inside a pcall like every other system: a
-- guard that throws on load would take the rest of this file with it.
req("aa/systems/code_guard.lua")
if AA.CodeGuard then pcall(function() AA.CodeGuard:Init() end) end

req("aa/systems/recovery.lua")

-- Resting (health/mana regen). After recovery.lua, whose RECOVERY_COMPLETE event
-- it listens for. Reads AA.Consumables and AA.Threat at TICK time only, so the
-- consumables load further down this file is fine.
req("aa/systems/rest_heal.lua")   -- spell heals + troll racial inside a rest (2026-11-10); read at tick time
req("aa/systems/rest.lua")
if AA.Rest then pcall(function() AA.Rest:Init() end) end
-- Potions IN a fight (heal/mana/rage potions, Healthstones, Thistle Tea);
-- AA.Rest owns them out of combat. Own ticker; reads AA.Consumables at tick time.
req("aa/systems/combat_potions.lua")
if AA.CombatPotions then pcall(function() AA.CombatPotions:Init() end) end
-- Weapon stones, scrolls, elixirs, buff potions (WoW: Forever only; Init checks).
-- Own ticker; reads AA.Consumables / AA.GuideCraft at tick time.
req("aa/systems/consumable_upkeep.lua")
if AA.ConsumableUpkeep then pcall(function() AA.ConsumableUpkeep:Init() end) end

-- Post-combat corpse work: loot, then skin/herb/mine. Loads after recovery
-- because it yields the feet to a corpse run (AA.Recovery:IsRecovering), and
-- after navigation because it walks to each corpse.
req("aa/systems/looting.lua")

-- What the bot is doing, in one word, for the status bar. READ-ONLY: it asks
-- the systems above what state they are in and picks the highest priority, so
-- it must load AFTER all of them. It adds no behaviour of its own -- a wrong
-- state here means the owning system is wrong, not this file.
req("aa/systems/state.lua")

-- The session report (owner, 2026-10-07): a 1 Hz OBSERVER that writes a DEATH
-- REPORT on each death, a health line while in combat, and a summary on stop
-- (`return AA.SessionReport:Summary()` from the bridge). Reads the systems
-- above through their public accessors at tick time; moves and changes nothing.
req("aa/systems/session_report.lua")


-- The arena positioning scorecard: an OBSERVER that samples healer positioning
-- every 0.5 s in arena to <ROOT>logs/arena_positioning.log, scored offline by
-- tools/score_arena_positioning.py. Reads AA.moveReason, AA.Engine.player,
-- AA.Lidar, AA.ArenaCallout and AA.HealerProfiles at TICK time (all loaded
-- above); changes nothing. Bundle-side like everything here: no loader ship.
req("aa/systems/arena_scorecard.lua")

-- Auto Sell. AFTER state.lua because it registers its own SELL provider at
-- load -- state.lua's own provider reports the intent ("bags are full enough
-- that selling is due"), this one reports the act.
-- Consumables catalogue + bag chooser. BEFORE selling.lua, which protects regen
-- items through it (inventory.never_sell_*_regen), and before rest.lua reads it.
-- The data file registers AA.ConsumablesData itself (reqFlavour returns true,
-- not the chunk's value); Load refuses a table for another flavour.
req("aa/systems/consumables.lua")
pcall(function() reqFlavour("aa/data/consumables.lua") end)
if AA.Consumables then pcall(function() AA.Consumables:Load(AA.ConsumablesData) end) end

-- AA.Exploration: the Questing script's Exploration-tab errands (bandages,
-- cooking, herb / ore nodes, campfire buffs). Spec
-- docs/superpowers/specs/2026-10-09-exploration-tab-design.md. It has no ticker
-- of its own -- quest_engine.lua's one gate ticks it -- and it resolves every
-- collaborator (Consumables, ProfessionPack, PullControl, Looting,
-- QuestInteraction, ObjectManager) at CALL time, so the only ordering that
-- matters is that it exists before questing can be started. Post-auth engine
-- code: NOT in tools/pack_engine.py's LOADER_SET.
-- AA.GatherNodes: which game object is a herb or an ore node on a classic
-- flavour -- the pure helper shared by the Gatherer script and the Exploration
-- errands. Reads AA.Lists / AA.HerbNodes / AA.MiningNodes at call time.
req("aa/systems/gather_nodes.lua")
req("aa/systems/exploration.lua")
if AA.Exploration then pcall(function() AA.Exploration:Init() end) end

req("aa/systems/selling.lua")
-- Auto Destroy. AFTER selling.lua, which owns the destroy LIST (its LIST_KEYS)
-- that this file acts on -- destroying.lua reads it through AA.Selling:ListHas.
req("aa/systems/destroying.lua")
-- Bag housekeeping: equip bigger/new bags, open clams and crates. AFTER
-- destroying.lua and selling.lua (it asks both whether they are mid-work) and
-- after equipping.lua / looting.lua, whose equip path and free-slot count it uses.
req("aa/systems/bag_keeper.lua")
-- Auto gear: equip stat upgrades from the bags, score quest rewards. AFTER
-- bag_keeper.lua (it reuses that gate) and equipping.lua (its equip path).
req("aa/systems/auto_gear.lua")

-- Caravan mounts: summon a vendor mount instead of walking to an NPC. AFTER
-- state.lua (it registers a provider) and after travel/interact/actions, all of
-- which it drives. Travel:GoTo asks it first and falls back to a journey.
req("aa/systems/caravan.lua")

-- Single Button Assistant: reads C_AssistedCombat.GetNextCastSpell() and casts
-- it through Actions' own Unlock path, avoiding the ~25% extra GCD the
-- client's own assisted-combat button costs. AFTER state.lua (it registers its
-- own ASSIST provider) and AFTER actions.lua (it reuses Actions:_validate
-- rather than reimplementing the dead/casting/gcd gate) -- both already
-- satisfied by this point in the file, same slot as selling.lua just above for
-- the same reason. Default OFF; see the file header for the full guard list.
req("aa/systems/assist.lua")

-- Pool-hunting fishing. After navigation and looting, both of which it drives
-- (travel to a pool, loot the catch).
req("aa/systems/fishing.lua")
-- Classic stand-still fishing. AFTER the retail module: it defines
-- AA.IsClassicFlavour and this one reads it to decide whether to take over.
req("aa/systems/fishing_lure.lua")           -- AA.FishingLure (classic: lure on the pole)
req("aa/systems/fishing_classic.lua")
-- Rare-drop fishing (2026-10-18, retail only): the pure logic, the mail send,
-- then the mode itself. AFTER fishing.lua (the mode is driven from
-- Fishing:update and uses its helpers), selling/destroying (the mail veto and
-- the destroy hold) and interact/merchant_visit (mailbox and vendor). Inert
-- until fishing.rare.enabled is on.
req("aa/systems/fishing_rare_logic.lua")
req("aa/systems/mailer.lua")
req("aa/systems/fishing_rare.lua")
-- Grinding v1 (2026-10-21, classic_beta; docs/superpowers/specs/
-- 2026-10-21-grinding-v1-design.md): the pure decisions, the player-dwell
-- tracker, the town trip's mailbox / bank stops, then the runtime the quest
-- engine is started with. AFTER mailer, destroying, selling, interact, travel
-- and quest_engine, which they all use. Inert until the Grinding script starts.
req("aa/systems/grind_logic.lua")
req("aa/systems/player_dwell.lua")
req("aa/systems/flagged_response.lua") -- AA.FlaggedResponse: Grinding's answer to a PvP-flagged enemy player (Settings > Combat, safety.flagged.*, default OFF; WoW: Forever only). Uses player_dwell + target_players at call time.
req("aa/systems/grind_stats.lua")
req("aa/systems/grind_errands.lua")
req("aa/systems/sick_chores.lua") -- AA.SickChores: the quest-mode mail run of the Resurrection Sickness hold. After grind_errands (reuses its mail settings and bag reads), mailer, travel.
req("aa/systems/grind_mode.lua")
req("aa/systems/grind_centre.lua") -- AA.Grind / grindfromcentre(x,y,z,radius,opts): a grind source for the quest engine round a fixed centre. After grind_mode (shares its Facts).
req("aa/systems/grind_overrides.lua") -- AA.GrindOverrides: the Grinding profile's Safety overrides of combat.max_pull / avoidance, Forever only, active only while the grinder runs. Read lazily by pull_control, fleeing, quest_engine.
-- Island Expeditions (2026-10-25, retail; docs/superpowers/specs/
-- 2026-10-25-island-expeditions-design.md): the pure decisions, then the
-- runtime. AFTER navigation, nav, interact and actions, which the runtime
-- uses. Inert until the Island Expeditions script starts.
req("aa/systems/island_logic.lua")
-- Nuke mode (2026-11-02-island-nuke-mode-design.md): the per-spec default
-- spells, then the pure fight module the runtime calls.
req("aa/data/island_nuke_spells.lua")
req("aa/systems/island_nuke.lua")
req("aa/systems/island_expeditions.lua")

-- Turn to face attackers (PvE). Loads after steering, whose turn keys it drives
-- through Steering:HoldTurn -- key state has exactly one owner.
req("aa/systems/facing.lua")

-- AA.Danger -- ONE answer to "what is this ground effect", joining the curated
-- list, the three generated tables and the live object, with the PROVENANCE of
-- every number attached (Profile().source: "user" | "data" | "desc" | "live" |
-- "assumed"). Loads after the data tables above and after aa/systems/lists.lua;
-- every lookup is guarded, so a table that failed to load degrades to a missing
-- field rather than an error.
--
-- NOT A HOT PATH. bot_move.lua keeps its own cached ~7Hz sweep and is
-- deliberately not rewritten onto this -- do not call Profile() per object per
-- frame.
req("aa/systems/danger.lua")

-- Centre-screen toasts, and AA's replacement for the engine's alert system.
--
-- POLICY ONLY -- it creates no frames, so it has no UI dependency and can load
-- here in section 2. Its renderer arrives with aa/ui/toast_widget.lua in
-- section 3; anything posted in between is queued and drawn when that lands.
--
-- Must load BEFORE the engine ever does, because aa/core/engine_host.lua
-- installs AA.Engine.alert from this module ahead of the module walk.
-- MOVED PRE-AUTH: the login screen must exist before delivery.

-- 3. Interface. Theme first (both screens are built from it), then the windows,
--    then the panels -- panels self-register onto MainWindow, so it must exist
--    before they load.
-- MOVED PRE-AUTH: the login screen must exist before delivery.
-- Toast rendering. Straight after Theme (it is built entirely from Theme
-- widgets) and before the panels, so anything a panel posts while building has
-- somewhere to go. Installs itself as AA.Toasts._renderer and immediately drains
-- whatever was queued while the UI did not exist yet.
-- MOVED PRE-AUTH: the login screen must exist before delivery.
-- Vector world-drawing (aavec), vendored from V1's engine/aavec/aalib/. drawlib
-- is a clean-room port of the engine's interface_drawings.lua with NATIVE-FIRST
-- dispatch: it drives Host.Utils.Draw when that exists and falls back to its own
-- pure-Lua projection when it does not. This is what navigation draws with --
-- true 3D line/circle/arc primitives rather than screen-space textures. Loads
-- before world_draw.lua, which now delegates its circles here.
--
-- ONLY THE TWO WITH READERS ARE LOADED. vec2, vec3, delaunay and shapes were
-- reqmod'd here as AA.Vec2 / AA.Vec3 / AA.Delaunay / AA.Shapes and NOTHING in
-- the tree ever read them -- whole-repo grep 2026-09-26, every hit outside
-- aa/vec/ is a comment (bootstrap.lua:28, gatherer/script.lua:7923, :7930,
-- flight.lua:5981, navigation.lua:336). They are not load-order dependencies of
-- the two that stay either: each returns a plain table, and
-- DrawLib:EnableDelaunay (drawlib.lua:851) takes a hostRequire argument and
-- asks for a V1 path rather than reading AA.Delaunay. So dropping them loads
-- 1894 fewer lines per session and cannot change behaviour.
--
-- The two that remain each have exactly one reader: DrawLib for
-- aa/ui/vector_draw.lua:95, DrawColors for aa/systems/flight.lua:6005.
-- The files themselves are left in the tree -- deleting them belongs with the
-- VectorDraw retirement the owner is sequencing separately.
reqmod("aa/vec/colors.lua", "DrawColors")
reqmod("aa/vec/drawlib.lua", "DrawLib")
-- World-space drawing. Two backends, deliberately: WorldDraw is the TEXTURE
-- one (billboarded discs/rings for object and NPC markers), VectorDraw is the
-- VECTOR one (real world-space line geometry, for navigation overlays). Both
-- load before the panels and systems that draw into them.
--
-- THE TEXTURE BACKEND'S ASSETS, FIRST. WorldDraw's discs, rings and soft lines
-- are loose files in the WoW install's Textures folder, which until 2026-10-08
-- only deploy.ps1 (dev-only) put there -- so every tester drew fallbacks. The
-- index is ~1 KB (name, length, checksum); Install() checks the seven FIXED
-- filenames once and Host:Require's the 210 KB aa/data/draw_textures.lua
-- itself ONLY if one is missing. Plain req, not reqFlavour: the pack is the
-- same for every flavour, and each client writes into its own WoW folder.
-- Before world_draw.lua so its "not loaded" warnings can say why.
req("aa/data/draw_textures_index.lua")
req("aa/systems/draw_textures.lua")
if AA.DrawTextures then pcall(function() AA.DrawTextures:Install() end) end
req("aa/ui/world_draw.lua")
-- "Is this drawn point behind the character?" (AA.DrawOcclusion). World draws
-- are UI regions and paint over every model; this is what WorldDraw asks so
-- that the part a character would cover is not drawn. Pure Lua, creates no
-- frames, read at call time -- so its place in the order does not matter.
req("aa/ui/draw_occlusion.lua")
req("aa/ui/vector_draw.lua")
-- 3D shapes in the world (AA.MeshDraw): filled, shaded meshes built from UI
-- textures, on a per-frame time budget. After world_draw.lua, whose soft line
-- texture it borrows.
--
-- The skull's model data (aa/data/mesh_skull.lua) loads before the shapes
-- file, which compiles it and drops the raw table. It was switched off for an
-- afternoon (owner, 2026-10-10: "remove the skull, just for now") and came back
-- the same day, once each shape had its own switch on Settings > Draws:
-- mesh_shapes.lua defines a skull only when the data is there, so commenting
-- the middle line out is the whole of switching it off again.
req("aa/ui/mesh_draw.lua")
req("aa/data/mesh_skull.lua")
req("aa/data/mesh_shapes.lua")
-- MOVED PRE-AUTH: the login screen must exist before delivery.
-- MOVED PRE-AUTH: the login screen must exist before delivery.
-- MOVED PRE-AUTH: the login screen must exist before delivery.
-- In-game log viewer. A host-agnostic widget, not a tab: it registers nothing
-- and owns no window -- a panel calls AA.LogView:Attach(frame) to put it
-- somewhere. Needs only the Theme (above) and AA.Log's record ring (section 1),
-- and must load before any panel that hosts it.
req("aa/ui/log_view.lua")
req("aa/ui/row_controls.lua")
req("aa/ui/rotation_filter.lua")
req("aa/ui/rotation_settings.lua")
-- Generic spec -> controls renderer, and the sanctioned author widget
-- vocabulary built on top of the Theme. AFTER rotation_filter (the renderer's
-- "tree" spec type calls AA.RotationFilter:CreateTreeDropdown) and after
-- widgets.lua (AA.UI wraps AA.Widgets' dropdown), and BEFORE any panel: a
-- script's own nav panel calls both at Create time.
req("aa/ui/settings_renderer.lua")
req("aa/ui/script_widgets.lua")
-- The Slave panel's member cards (AA.SlaveCards). Frames are built when the
-- panel is, so it only needs the Theme and AA.UI above.
req("aa/ui/slave_cards.lua")
-- AA.MonoUI -- the widget vocabulary the two VERBATIM third-party ports
-- (aa/scripts/mplus-danger, aa/scripts/mplus-route) declare against, so their
-- GUI source ports call-for-call instead of being re-authored in our spec
-- format. Theme controls underneath; it paints nothing of its own. AFTER
-- script_widgets.lua only for tidiness -- it depends on AA.Theme and
-- AA.Widgets, both already loaded above -- and BEFORE any panel, since a
-- plugin's Panel:Create calls gui:Render.
--
-- NOT a replacement for AA.UI:New below: that one records declarations for
-- ROTATION workspaces and never calls a Row's closure, which would silently
-- drop most of the ported controls. See mono_kit.lua's header.
req("aa/ui/mono_kit.lua")
-- Declarative settings collector -- AA.UI:New for bundles. AFTER
-- script_widgets.lua, which defines AA.UI itself: loading first meant that file
-- overwrote this one and :New vanished.
req("aa/core/ui_declarative.lua")
-- NAV TAB ORDER (owner, 2026-08-21): "License, stats, rotations, scripts,
-- travel, objects, settings is the order i want". The nav tab order is
-- exactly the REQUIRE order below -- each panel file self-registers via
-- MainWindow:RegisterPanel at its own bottom, which just appends to
-- MainWindow's tab list, so reordering these req() calls is the whole fix.
-- "Notifs" is not in the owner's list; kept immediately after Settings,
-- preserving the original intent ("sits alongside it in the nav") rather
-- than picking a new position for it unasked.
req("aa/ui/panels/license.lua")

-- Session stats. The SYSTEM first: the panel reads AA.Stats while building, so
-- the reverse order gives a tab that renders empty until something happens to
-- refresh it. Init() starts its own ticker -- V2 has no central system loop.
-- (Moved up from after Objects/Travel to be the 2nd nav tab -- this ordering
-- constraint is between the stats SYSTEM and its own PANEL, not tied to
-- position among the other tabs, so it travels as one unit.)
req("aa/systems/stats.lua")
if AA.Stats then pcall(function() AA.Stats:Init() end) end
req("aa/ui/panels/stats.lua")

req("aa/ui/panels/rotations.lua")
req("aa/ui/panels/scripts.lua")
req("aa/ui/panels/plugins.lua")
req("aa/ui/panels/travel.lua")
-- Objects panel + its detached pop-out. The panel self-registers onto
-- MainWindow; the pop-out is opened from the panel's Pop Out button, so it must
-- load after the panel it shares GatherAll with.
req("aa/ui/panels/objects.lua")
req("aa/ui/panels/objects_popout.lua")
req("aa/ui/panels/objects_filter.lua")
req("aa/ui/panels/object_inspector.lua")
-- "Quest Sequence" pop-out. Opened from the Questing panel, which the Questing
-- SCRIPT registers later, so load order here only has to put it before the
-- scripts -- it reads AA.QuestEngine:Status() at paint time, never at load.
req("aa/ui/panels/quest_sequence_popout.lua")
-- Settings > Logging page (AA.LoggingPage). Before settings.lua, which
-- hands its Logging sub-tab to it; after log_view.lua, which it hosts.
req("aa/ui/panels/settings_logging.lua")
req("aa/ui/panels/settings.lua")
-- The "Notifs" tab. After settings so it sits alongside it in the nav, and it
-- only reads AA.Config, so it has no dependency on aa/systems/notifications.lua
-- having loaded.
req("aa/ui/panels/notifications.lua")

-- Lists editor. DEV-ONLY: aa/ui/panels/lists.lua registers its own nav tab, but
-- only for a Discord name in aa/core/admins.lua, and it re-evaluates on
-- LOGIN_SUCCESS because auth resolves AFTER this point -- so at load time the
-- gate answers "no" for everyone, including an admin. That is by design; the
-- tab appears a moment after login rather than never.
-- The widget and editor are its two windows, so they load first.
req("aa/ui/lists_widget.lua")
req("aa/ui/lists_editor.lua")
req("aa/ui/panels/lists.lua")

-- Developer tab. Same DEV-ONLY gate and the same event-driven reasoning as
-- lists.lua above. The console module must load first: the panel reads its
-- command catalogue while building, and it is what removes the vendored slash
-- binding that these tools used to hang off.
req("aa/systems/dev_console.lua")
req("aa/ui/panels/developer.lua")

-- Dev-only nav poly corrections (excluded from customer builds by
-- tools/pack_engine.py dev_only() unless --with-agent). Loaded ONLY when
-- present, same existence check and the same ROOT-prefixed spelling as the
-- agent above: on a customer install these files genuinely do not exist, and
-- req() would log "FAILED to load" on every boot. Preload counts as present.
-- aa/ui/grid_tiles_view.lua (/aa tiles, the grid tile overlay) is the same kind
-- of dev tool and rides the same rule; it is inert without the agent sentinel.
for _, rel in ipairs({ "aa/systems/nav_fix.lua", "aa/ui/nav_fix_view.lua", "aa/ui/grid_tiles_view.lua" }) do
    local abs = ROOT .. rel
    local present = (PRELOAD and PRELOAD[abs] ~= nil)
        or (AA.ReadSource and AA.ReadSource(abs) ~= nil)
    if present then req(rel) end
end

-- Micro-dock: a small floating vertical strip of quick-action icon buttons
-- (Start/Stop, Pause, the combat-mode toggles, Open rotation settings). Loads
-- after the panels because its "open rotation settings" button drives
-- AA.MainWindow + the Rotations panel -- but only at click time, so the order
-- is a convenience, not a hard dependency. Created here so it is on screen at
-- login; its shown state and position are remembered in config.
req("aa/ui/micro_dock.lua")
if AA.MicroDock then pcall(function() AA.MicroDock:Create() end) end
-- AA.DebugPanel:AddRow(title, fn). Builds nothing until something calls it.
req("aa/ui/debug_panel.lua")

-- MOVED PRE-AUTH: see the auth gate above AA._loadEngine.

-- Refresh the visible panel on a slow tick so Status stays live. Only the
-- ACTIVE panel refreshes -- hidden panels cost nothing.
C_Timer.NewTicker(1.0, function()
    if not (AA.MainWindow and AA.MainWindow._frame) then return end
    if not AA.MainWindow._frame:IsVisible() then return end
    local active = AA.MainWindow._panels and AA.MainWindow._panels[AA.MainWindow._activeTab]
    if active and active.panel and active.panel.Refresh then
        pcall(function() active.panel:Refresh() end)
    end
end)

-- (The loader self-update is scheduled at the TOP of this file; see there.)
