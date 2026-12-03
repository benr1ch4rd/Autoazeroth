-- aa/systems/script_manager.lua
-- Discovers, loads and drives SCRIPTS. A script runs ALONGSIDE a rotation --
-- the script drives movement/interaction, the rotation handles combat. They
-- occupy separate slots by existing design: engine_bridge.lua's interlock is
-- documented as "rotation slot only ... does NOT touch scripts".
--
-- NO BUILTIN TABLE. V1 kept a hardcoded BUILTIN_SCRIPTS list, so adding a
-- script meant editing engine source. Here a script is just a file in
-- aa/scripts/ -- drop it in, Refresh, it appears. Built-ins are ordinary files
-- that happen to ship with us, which is the same path a user's own script
-- takes.
--
-- Load failures are RECORDED per slug and surfaced by the panel, never
-- swallowed. A pulled script calling an AA.* surface V2 does not have yet is
-- the expected failure, and the error string is the backlog for what to build
-- next.
--
-- TWO SHAPES OF SCRIPT, ONE LIST (2026-08-01):
--
--   aa/scripts/thing.lua          a FILE script.   id "thing"
--   aa/scripts/thing/script.lua   a FOLDER script. id "thing/"
--
-- Dropping a bare .lua file in and hitting Refresh is unchanged and stays the
-- reason this feature exists -- no folder, no manifest, no ceremony. The folder
-- form exists because the MARKETPLACE only ever writes inside
-- aa/scripts/<slug>/, which is what makes a hand-authored aa/scripts/fishing.lua
-- and an entitlement for "fishing" two different filesystem names that cannot
-- collide at all. A hand-made folder with no market.json is simply a user
-- script that happens to have more than one file, and we never write to it.
--
-- A folder script's id carries a TRAILING SLASH. A top-level file's id never
-- can (a filename cannot contain one), so the two namespaces are provably
-- disjoint and nothing anywhere needs collision logic. The id is an OPAQUE KEY:
-- script_prefs.lua stores it and never parses it, and nothing concatenates an
-- id into a path -- entries carry their own `path`, built during discovery.
local Host, AA = ...

local Install = AA.ScriptInstall

local SCRIPT_ROOT = Install.ROOT

-- LEGACY, read-only. Slugs a PREVIOUS build recorded as its own cached copies
-- of marketplace items, back when ownership was a per-character config list
-- instead of a fact on disk. Still read, by the migration in Fetch below, so a
-- flat aa/scripts/<slug>.lua we wrote can be recognised and moved into its
-- folder. NEVER written to again -- see migrateFlat().
local OWNED_KEY = "marketplace.scripts"

-- _flags[id] carries the per-row state a Refresh discovered and Discover()
-- cannot re-derive from disk on its own: an edited copy, a pending update, an
-- item that vanished from my-scripts. Rebuilt by every Fetch.
local Manager = {
    _active = nil, _errors = {}, _nameBySlug = {}, _fetchGen = 0,
    -- Loaded PLUGINS, keyed by slug. Plugins (entry.plugin) load ADDITIVELY and
    -- coexist -- both with each other and with the single active script -- so
    -- they live here rather than in the single _active slot. _active stays the
    -- ONE active bot/script; GetActive() still answers only that, so Start/Stop,
    -- the status bar and the micro-dock are unaffected by loaded plugins.
    _plugins = {},
    -- The script whose load is executing right now -- distinct from _active,
    -- which is the script that finished loading. Set/cleared only by Load();
    -- read by registries that attribute a registration to its owner
    -- (AA.Stats:AddStat). See the long note at the assignment in Load().
    _loadingScript = nil,
    _flags = {},    -- id -> { edited, update, orphan, slug, item }
    _noted = {},    -- folder name -> already warned about (once per session)
}

-- Nothing else creates this directory. It exists on a dev machine only because
-- the shipped flat-file scripts (arena-pvp.lua, battlegrounds-pvp.lua, ...)
-- deploy into it; a user who deletes the folder would otherwise get WriteFile
-- failures that look like a broken marketplace. Same pcall shape as
-- config.lua:100-101.
local function ensureRoot()
    if AA.Flavour and AA.Flavour.IsRetail and AA.Flavour:IsRetail() and AA.EnsureDir then
        pcall(AA.EnsureDir, SCRIPT_ROOT)
        return
    end
    pcall(CreateDirectory, SCRIPT_ROOT)
end
ensureRoot()

local fileExists = Install.FileExists
local dirExists  = Install.DirExists

-- ListFiles needs a GLOB and returns basenames; the bare directory returns
-- nothing. That exact mistake cost V1 a debugging session.
--
-- The glob returns DIRECTORIES too, including "." and "..", which is why they
-- are skipped explicitly here. That is verified rather than assumed: V1's
-- AA/tools/engine-packager/packager.lua:33-50 walks an arbitrary tree in-client
-- with exactly this call plus DirectoryExists() to recurse, and skips the two
-- dot entries for the same reason. Both natives are required globals in
-- adapters/HOST-CONTRACT.md and both are mapped in the NilName adapter.
--
-- ONE KNOWN GAP, recorded rather than assumed: on Daemonic, ListFiles is
-- shimmed onto dmc.GetDirectoryFiles, and whether that returns directories is
-- not established anywhere. Daemonic is not the target host for this round; if
-- it ever is, folder discovery needs one in-client probe there first. File
-- scripts are unaffected either way.
local function listEntries()
    local out = {}
    -- AA.ListSource unions delivered + disk. The core scripts (arena-pvp,
    -- battlegrounds-pvp, fishing, gatherer) ship INSIDE the engine bundle, so on
    -- a delivered install they exist only in memory and a raw ListFiles found
    -- none of them -- the Scripts panel was empty on a client that had every one
    -- of them loaded. Marketplace scripts still install to disk, and the union
    -- is what lets both be true at once.
    local res = AA.ListSource(SCRIPT_ROOT)
    if type(res) == "table" then
        for i = 1, #res do
            local f = tostring(res[i])
            if f ~= "" and f ~= "." and f ~= ".." then out[#out + 1] = f end
        end
    end
    return out
end

-- Read the header comment block for display metadata without executing the
-- file. Executing on discovery would run every script just to list them.
-- A tag counts ONLY when it is the first thing on a comment line:
--
--     -- @icon 134400        <- a tag
--     -- there is no @icon here, see below   <- prose, ignored
--
-- The first version matched `@icon` anywhere in the first 2000 characters, so a
-- header that merely TALKED about a tag set it. Caught the same hour it was
-- written: this file's own demo script explains its icon choice in prose, and
-- the parser read "@icon here:" out of that sentence and warned. Any author
-- documenting their own header would have hit it.
--
-- First occurrence wins, so a real tag at the top still beats later prose even
-- if the prose somehow starts a line with a comment marker and a tag.
local function headerMeta(path)
    local meta = {}
    -- Delivered-aware: the core scripts live in the bundle, so a disk read
    -- returned nothing and every one of them listed with no icon or title.
    local src = AA.ReadSource(path)
    if type(src) ~= "string" then return meta end
    local head = src:sub(1, 2000)
    -- STATUS (owner, 2026-08-21): a "Done" / "WIP" / "Planned" pill on the
    -- script row, styled like the rotation Season pill. Declared by the script
    -- itself as `-- @status WIP`, or `status: WIP` inside the legacy @script
    -- block -- both forms share this whitelist, so one entry covers both.
    --
    -- Free text on purpose. The renderer maps the ones it knows to a colour and
    -- shows anything else verbatim, exactly as CreateSeasonBadge treats an
    -- unrecognised season: the file is the record of what a script is, and a
    -- value we do not recognise should still display rather than vanish.
    local want = {
        name = true, version = true, author = true, description = true,
        icon = true, status = true, plugin = true, requires = true,
        -- @flavours -- which GAME this script applies to, comma separated.
        -- ABSENT MEANS EVERY FLAVOUR, which is the opposite of the rotation
        -- rule and deliberately so: most scripts are flavour-agnostic (fishing,
        -- gathering, the task manager, the scheduler), so defaulting to
        -- "retail only" would empty the panel on a Classic client that can in
        -- fact run nearly all of them. Only a genuinely retail-shaped script
        -- declares the tag.
        flavours = true,
        -- @unlockers -- which INJECTOR this script applies to ("nilname",
        -- "daemonic"), comma separated. ABSENT MEANS EVERY UNLOCKER, the same
        -- rule as @flavours, for the same reason: most scripts do not care.
        unlockers = true,
        -- @purpose -- a DATA file another system consumes, not a runnable
        -- script (Manager:IsData). Today only `fishing_rare`: the rare-drop
        -- fishing scripts AA.FishingRare reads, delivered by the marketplace.
        purpose = true,
        -- @admin -- an ADMIN-ONLY tool (owner, 2026-10-23: the Transport
        -- Recorder). Truthy tokens exactly like @plugin. A script carrying it
        -- is left out of Discover() -- so out of every list AND out of Load,
        -- which resolves through Discover -- unless AA.Admins:IsAdmin() says
        -- yes. See adminAllows below.
        admin = true,
    }
    for line in head:gmatch("[^\r\n]+") do
        local tag, value = line:match("^%s*%-%-%s*@(%a+)%s+(.-)%s*$")
        if tag then
            tag = tag:lower()
            if want[tag] and meta[tag] == nil and value ~= "" then
                meta[tag] = value
            end
        end
    end
    -- LEGACY BLOCK FORM, second and lower priority:
    --
    --     --[[
    --         @script
    --         name: Herb & Miner
    --         version: 1.0.0
    --     ]]
    --
    -- This is the form every script the marketplace has ever published uses
    -- (autoazeroth-mpauth scripts/midnight-herb-miner/script.lua). The line
    -- parser above cannot see it, so such a script rendered as its bare slug
    -- with no name, version or author -- forever, since Discover() re-reads the
    -- header off disk on every call. Ruling 2026-08-01: teach the parser the
    -- block form rather than require every already-published script be edited.
    --
    -- Lower priority is deliberate: the `-- @name` line form is what the docs
    -- teach and what an author writing today uses, so a file carrying both is
    -- read as its author most likely intends. Only the FIRST block comment in
    -- the header is considered, and only when it declares @script, so an
    -- ordinary long comment full of prose can never be mistaken for a header.
    local block = head:match("%-%-%[%[(.-)%]%]")
    if block and block:find("@script", 1, true) then
        for line in block:gmatch("[^\r\n]+") do
            local tag, value = line:match("^%s*(%a+)%s*:%s*(.-)%s*$")
            if tag then
                tag = tag:lower()
                if want[tag] and meta[tag] == nil and value ~= "" then
                    meta[tag] = value
                end
            end
        end
    end

    -- @icon is a single token; trim anything trailing so a stray comment after
    -- the ID does not become part of it.
    if meta.icon then meta.icon = meta.icon:match("^(%S+)") end
    -- @requires names ONE addon this script depends on; single token, same trim.
    if meta.requires then meta.requires = meta.requires:match("^(%S+)") end
    -- @flavours is a comma-separated LIST, so it cannot take the single-token
    -- trim above -- but it has the same problem, and worse consequences.
    --
    -- Every declaring script writes its reason inline, which is the house style
    -- and worth keeping:
    --     -- @flavours retail   -- rated arena does not exist in 1.60
    -- The value captured is the whole rest of the line, and flavourAllows then
    -- splits it on commas and whitespace -- so every WORD of that reason becomes
    -- a candidate flavour name. Harmless today only because no reason happens to
    -- contain one. A reason mentioning "classic" would silently un-hide the
    -- script on the MoP client, and the tag would look correct while doing the
    -- opposite of what it says.
    --
    -- Cut at the first inline "--" and keep the declaration only.
    if meta.flavours then
        meta.flavours = meta.flavours:match("^(.-)%s*%-%-") or meta.flavours
        meta.flavours = meta.flavours:match("^%s*(.-)%s*$")
    end
    -- @unlockers is a list with an inline reason too: cut it the same way.
    if meta.unlockers then
        meta.unlockers = meta.unlockers:match("^(.-)%s*%-%-") or meta.unlockers
        meta.unlockers = meta.unlockers:match("^%s*(.-)%s*$")
    end
    -- @icon lives in the HEADER rather than in RegisterScript's metadata for
    -- the same reason the other four do: Discover() never executes a script, so
    -- anything the list must draw before a first load has to be readable from
    -- the text. It is also why the metadata table stays frozen -- script_api.lua.
    return meta
end

-- Resolve a row's icon. Order, per owner 2026-08-01:
--   1. the script's own @icon        -- author's choice always wins
--   2. our seed icon                 -- for scripts we ship
--   3. the question mark             -- anything else, so a row is never blank
--
-- @icon ACCEPTS THREE FORMS, tried in this order:
--   1. a numeric file ID       (return a number  -- consumer uses SetTexture)
--   2. a verified atlas name   (return the string -- consumer uses SetAtlas)
--   3. a texture path, "\" or "/" in it (return the string -- SetTexture)
-- A caller cannot tell atlas from path just by type() -- both come back as
-- strings -- but the two never collide: an atlas name never contains a path
-- separator, so `raw:find("\\") or raw:find("/")` is what every consumer
-- must use to pick SetAtlas vs SetTexture. See aa/ui/panels/scripts.lua.
--
-- The path branch was removed once and is restored here (owner request,
-- 2026-08-18). NOTE FOR NEXT TIME: the removal was because a CUSTOM
-- Textures\AutoAzeroth.blp did not render in the row -- that is evidence
-- against that one custom .blp, not against texture paths in general. A
-- stock Interface\Icons\... path works the same way rotations.lua's icons
-- do; do not re-try the custom .blp believing this is new information.
--
-- {faction} in @icon is substituted BEFORE the three forms above are tried,
-- from UnitFactionGroup("player") lowercased, so
-- "pvpqueue-chest-{faction}-complete" resolves to
-- "pvpqueue-chest-horde-complete" or "...-alliance-complete" and is then
-- classified as an atlas name like any other. @icon is read by Discover(),
-- which never executes a script, so this substitution cannot happen until a
-- row is actually drawn (there IS a logged-in player by then).
--
-- {faction} only works when the two names differ SOLELY by that one word --
-- it substitutes one word into one template. When they differ in more than
-- that (owner example, 2026-08-18: "eots_capPts-leftIcon5-state2" for
-- Alliance vs "eots_capPts-rightIcon2-state2" for Horde -- "leftIcon5" vs
-- "rightIcon2", not just a faction word), use the EXPLICIT MAP form instead:
--   @icon alliance=NAME,horde=NAME
-- comma-separated key=value pairs, picked by the same
-- UnitFactionGroup("player") read. NO SPACES ANYWHERE in the value: the
-- header parser (headerMeta, above) does raw:match("^(%S+)") on @icon, so
-- anything after the first whitespace is silently discarded -- a "tidied"
-- "alliance=X, horde=Y" loses the Horde half before this function ever sees
-- it. The map form is detected by an "=" in the raw value (checked before
-- {faction}, since the two forms are mutually exclusive), and whichever
-- entry is picked is then run through the same three-form resolution as
-- everything else -- a map value can be an id or a path too, not just an
-- atlas. {faction} is not replaced by this: it is the right tool for
-- symmetric names, the map is the right tool for asymmetric ones.
--
-- @icon may also be a "+"-JOINED COMPOSITE (owner request, 2026-08-20):
-- several atlases stacked into one row icon, e.g.
--   @icon worldquest-questmarker-dragon+worldquest-questmarker-epic+worldquest-questmarker-dragon-glow
-- bottom-to-top z-order, each segment resolved through the same three-form
-- rule as a plain @icon -- OR a "color:RRGGBB[:AA]" translucent colour wash
-- layer (composite-only; see parseColorLayer), added for a blue tint over
-- Scheduler's orange clock: "questlog-questtypeicon-clockorange+color:
-- 0078FF:40" -- since reverted there on owner verdict ("looks dumb as
-- fuck", 2026-08-20), so Scheduler is no longer a live example, but the
-- mechanism stays for whichever @icon next needs a colour it does not
-- already have baked in. See the "+" branch in IconFor below for the exact
-- rule and aa/ui/panels/scripts.lua for how a caller draws the stack.
--
-- @icon may ALSO carry a trailing "*N" SCALE SUFFIX (owner request,
-- 2026-08-20), on top of any of the forms above: "@icon NAME*2" renders at
-- 2x the row's normal icon box. Stripped before every other form is tried,
-- so it composes with all of them. IconFor returns it as a SECOND value.
-- Tried on Professions and Arena PvP (*2, both looked small at the row's
-- normal size), then reverted the SAME DAY once every icon was compared
-- side by side: "some textures are larger than others ... we need them all
-- the same size ... the pet battles icon is the perfect size" -- i.e. every
-- row should share ONE box, which is what unscaled (no suffix) already
-- gives every icon via the aspect-fit logic in aa/ui/panels/scripts.lua. No
-- shipped script uses a scale suffix as of that revert; the mechanism stays
-- for a genuine future exception, not as a per-icon "make it bigger" knob.
--
-- Returns a number (fileID), a string (atlas name or texture path), OR an
-- ARRAY TABLE of those (a "+"-composite, bottom-to-top), PLUS a scale
-- multiplier (number, default 1) as the second return value -- callers must
-- check type() and branch three ways, never assume a number.
local DEFAULT_ICON = 134400     -- inv-misc-questionmark
local CLASSIC_OUR_ICON = "Interface\\Icons\\Trade_Herbalism"
local OUR_ICON     = 7549021   -- inv-12-profession-herbalism-seed-primalazerothianmagic
local OUR_AUTHORS  = { ["autoazeroth"] = true, ["aa"] = true }

-- Guarded: measured on this build UnitFactionGroup("player") returns a
-- PLAIN string ("Horde"), not a Secret Value, but pcall anyway since a
-- future build could change that. Neutral (a pandaren before choosing a
-- faction) returns "Neutral" -- there is no icon for that, so the caller
-- falls back to the default rather than substituting a broken name.
-- The client flavour as it is written in an @icon map ("retail", "classic_beta"), nil when unknown.
-- Retail atlases (Fishing-Hole, Quest-Campaign-TurnIn...) do not exist on a classic client, so a
-- script names its classic icon as a texture PATH: "retail=Fishing-Hole,classic_beta=Interface\Icons\Trade_Fishing".
local function flavourKey()
    local key
    pcall(function() key = AA.Flavour and AA.Flavour:Get() end)
    if type(key) == "string" and key ~= "" then return key:lower() end
    return nil
end

local function playerFactionLower()
    local faction
    local ok = pcall(function()
        faction = UnitFactionGroup and UnitFactionGroup("player")
    end)
    if not ok then return nil end
    if faction == "Horde" or faction == "Alliance" then
        return faction:lower()
    end
    return nil
end

-- The numeric-id / atlas-name / texture-path three-form rule, factored out
-- so the composite branch below can apply it to each layer individually
-- instead of duplicating it. Returns the resolved value (number or string)
-- or nil if `raw` is none of the three -- nil is NOT logged here, callers
-- decide what nil means for them (a single icon warns and falls back to the
-- default; one composite layer is silently dropped and logged by its own
-- caller instead, naming which layer, not just "the icon").
local function resolveSingleIcon(raw)
    if type(raw) ~= "string" then return nil end
    -- tonumber, not the raw string: SetTexture treats "134400" the STRING
    -- as a file path and silently draws nothing.
    local id = tonumber(raw)
    if id then return id end
    local ok, info = pcall(function()
        return C_Texture and C_Texture.GetAtlasInfo and C_Texture.GetAtlasInfo(raw)
    end)
    if ok and type(info) == "table" then return raw end
    if raw:find("\\") or raw:find("/") then return raw end
    return nil
end

-- Splits "alliance=NAME,horde=NAME" into { alliance = "NAME", horde = "NAME" }.
-- Trivial on purpose: no whitespace tolerance, because none can ever reach
-- here -- headerMeta already cut the string at the first whitespace before
-- this function is called (see the block comment above IconFor).
local function parseIconMap(raw)
    local map = {}
    for pair in raw:gmatch("[^,]+") do
        local key, value = pair:match("^([^=]+)=(.+)$")
        if key and value then map[key:lower()] = value end
    end
    return map
end

-- One composite-only layer form: a translucent solid-colour wash, written
-- "color:RRGGBB" or "color:RRGGBB:AA" (AA = 0-100 alpha, default 40).
-- Owner request, 2026-08-20, originally for Scheduler: "questlog-
-- questtypeicon-clockorange ... could we add a blue overlay to this rather
-- than orange". WoW's texture vertex colour MULTIPLIES the base art, so
-- tinting an already-orange icon blue would only ever darken it (near-zero
-- blue channel in, near-zero blue channel out) -- it can never ADD a colour
-- the art does not already have. A real overlay needs its own translucent
-- layer drawn on top, the same technique aa/ui/row_controls.lua's crossed-
-- eye slash already uses (a plain colour texture + alpha). Composite-only
-- (see the "+" branch below) because a lone colour swatch with no art under
-- it is not a meaningful @icon by itself. Scheduler itself reverted back to
-- a plain icon after an in-game look ("looks dumb as fuck") -- the
-- mechanism is kept for the next @icon that actually needs it. Returns
-- { color = {r,g,b,a} } (0-1 floats) or nil if `seg` is not this form.
local function parseColorLayer(seg)
    local hex, alphaPct = seg:match("^color:(%x%x%x%x%x%x):?(%d*)$")
    if not hex then return nil end
    local r = tonumber(hex:sub(1, 2), 16) / 255
    local g = tonumber(hex:sub(3, 4), 16) / 255
    local b = tonumber(hex:sub(5, 6), 16) / 255
    local a = (alphaPct ~= "" and tonumber(alphaPct) or 40) / 100
    return { color = { r, g, b, a } }
end

-- For the Debug line when a faction map has no usable entry -- "keys: " is
-- meant for a human, not compared against, so pairs() order is fine.
local function joinKeys(map)
    local out = {}
    for k in pairs(map) do out[#out + 1] = k end
    if #out == 0 then return "(none)" end
    return table.concat(out, ", ")
end

function Manager:IconFor(entry)
    if not entry then return DEFAULT_ICON, 1 end

    local raw = entry.icon
    -- Optional trailing "*N" SCALE SUFFIX (owner request, 2026-08-20:
    -- "professions texture and arena pvp texture, double the sizes"),
    -- stripped FIRST so it never confuses the map/composite/{faction}/plain
    -- forms below -- it works no matter which of those the rest of the
    -- value takes. Second return value; the one real consumer
    -- (aa/ui/panels/scripts.lua) multiplies the row's normal icon box by
    -- it. "@icon NAME*2" doubles the icon; no suffix is scale 1.
    local scale = 1
    if type(raw) == "string" then
        local base, scaleStr = raw:match("^(.-)%*(%d+%.?%d*)$")
        if base and base ~= "" then
            local n = tonumber(scaleStr)
            if n and n > 0 then
                raw = base
                scale = n
            end
        end
    end
    if raw and raw ~= "" and type(raw) == "string" then
        if raw:find("=", 1, true) then
            -- EXPLICIT PER-FACTION MAP -- see the block comment above.
            local map = parseIconMap(raw)
            local faction = playerFactionLower()
            local flavour = flavourKey()
            local picked = (flavour and map[flavour]) or (faction and map[faction])
            if picked then
                raw = picked
            else
                AA.Log:Debug("ScriptManager",
                    "%s: @icon faction map has no usable entry (faction read: %s, keys present: %s), using the default.",
                    tostring(entry.slug), tostring(faction), joinKeys(map))
                raw = nil
            end
        elseif raw:find("+", 1, true) then
            -- COMPOSITE ICON (owner request, 2026-08-20, for "Mount Farms"):
            -- several atlases layered on top of each other in ONE row icon
            -- -- Blizzard's own world-quest map markers are built the same
            -- way, out of separate background/frame/glow pieces that only
            -- read as "one icon" stacked and centered together. "+"-joined,
            -- BOTTOM-TO-TOP z-order, e.g. the dragon racing WQ marker:
            --   @icon worldquest-questmarker-dragon+worldquest-questmarker-epic+worldquest-questmarker-dragon-glow
            -- Each segment is independently resolved through the SAME
            -- three-form rule as a plain @icon (numeric id / atlas / path),
            -- OR is a composite-only translucent colour wash written
            -- "color:RRGGBB" / "color:RRGGBB:AA" (see parseColorLayer above
            -- for what this was originally added for and why it is no
            -- longer live anywhere). A segment that resolves to nothing is
            -- DROPPED rather than failing the whole composite, and named in
            -- the log, so one bad
            -- layer does not blank the icon everyone else in the "+" still
            -- resolved. Returns an ARRAY of resolved layers (a Lua table),
            -- distinct from the plain number/string a single icon returns --
            -- see aa/ui/panels/scripts.lua for the consumer that stacks them.
            local layers = {}
            for seg in raw:gmatch("[^+]+") do
                local trimmed = seg:match("^%s*(.-)%s*$")
                local colorLayer = parseColorLayer(trimmed)
                local resolved = colorLayer or resolveSingleIcon(trimmed)
                if resolved ~= nil then
                    layers[#layers + 1] = resolved
                else
                    AA.Log:Warn("ScriptManager",
                        "%s: @icon composite layer %q did not resolve (not a numeric id, atlas, or path), dropped.",
                        tostring(entry.slug), tostring(trimmed))
                end
            end
            if #layers > 0 then return layers, scale end
            raw = nil -- every layer failed -- fall through to the default
        elseif raw:find("{faction}", 1, true) then
            local faction = playerFactionLower()
            if faction then
                raw = raw:gsub("{faction}", faction)
            else
                raw = nil
            end
        end
    end

    if raw and raw ~= "" then
        local resolved = resolveSingleIcon(raw)
        if resolved ~= nil then return resolved, scale end
        AA.Log:Warn("ScriptManager",
            "%s: @icon must be a numeric file ID, a valid atlas name, a texture path, or a '+'-joined composite of those, got %q, using the default.",
            tostring(entry.slug), tostring(raw))
    end

    if OUR_AUTHORS[tostring(entry.author or ""):lower()] then
        -- OUR_ICON is a retail file id: on a classic client it is not a texture at all and draws as a
        -- solid green square, so classic gets a path that exists there.
        if flavourKey() == "classic_beta" then return CLASSIC_OUR_ICON, scale end
        return OUR_ICON, scale
    end
    return DEFAULT_ICON, scale
end

-- FOLDER NAMES ARE NOT RUN THROUGH isSafeSlug, deliberately. They came off the
-- local disk, not off the network, and they are only ever re-joined to the same
-- root they were listed from. Top-level .lua files have never been slug-
-- validated either, so validating folders harder would mean "My Script.lua"
-- works and "My Script/" does not -- a trap right in the middle of the casual
-- authoring path. isSafeSlug stays exactly where it is and only where it is:
-- guarding a slug that arrived in an HTTP RESPONSE before it becomes a
-- directory name.
-- Does this script apply to the game we are actually on?
--
-- Owner, on a Classic client: "we can also drop arena pvp, battlegrounds pvp,
-- dailies, delves, mount farms, pet battles from scripts for classic". None of
-- those systems exist in 1.60, so listing them offers features the client
-- cannot deliver and every one of them would fail at run.
--
-- TWO DELIBERATE ASYMMETRIES, both erring towards showing a script:
--
--   * An ABSENT tag shows everywhere. See the note on the `want` table.
--   * An UNRECOGNISED client shows everything. AA.Flavour answers nil on a
--     build it does not know, and hiding half the panel there would make an
--     unsupported client look broken instead of merely unsupported.
--
-- Hiding a working script is worse than listing one that fails loudly.
-- Exposed on the Manager (rather than left file-local) so tools/test_scripts_flavour.lua
-- can pin the two asymmetries below without booting the whole panel.
local function flavourAllows(meta)
    local declared = meta and meta.flavours
    if type(declared) ~= "string" or declared == "" then return true end
    local F = AA.Flavour
    local okF, current = pcall(function() return F and F.Get and F:Get() end)
    if not okF or type(current) ~= "string" or current == "" then return true end
    current = current:lower()
    for one in declared:gmatch("[^,%s]+") do
        if one:lower() == current then return true end
    end
    return false
end

Manager.FlavourAllows = function(_, meta) return flavourAllows(meta) end

-- The unlocker twin of flavourAllows: absent tag or unknown unlocker shows the
-- script (AA.Unlocker answers nil rather than guessing).
local function unlockerAllows(meta)
    local U = AA.Unlocker
    if not (U and U.Allows) then return true end
    local ok, yes = pcall(function() return U:Allows(meta and meta.unlockers) end)
    if not ok then return true end
    return yes and true or false
end

Manager.UnlockerAllows = function(_, meta) return unlockerAllows(meta) end

-- === BUNDLED SCRIPTS' FLAVOURS, DECIDED BY SLUG (owner, 2026-11-08) =========
--
-- "ensure script manager does not try to load retail files in forever too."
-- The @flavours header only helps AFTER the file has been read (headerMeta
-- reads the source to find it), and eleven bundled scripts carry no header at
-- all. This table is consulted BEFORE any file is touched: a slug listed here
-- is allowed only on the flavours named, and is refused on any other
-- RECOGNISED flavour without a read, a parse or a Require. It is the same
-- rule as the header (flavourAllows) with one extra step in front:
--
--   * a slug NOT in the table falls through to the header rule unchanged, so a
--     user's own script, a marketplace script and any future header-only
--     script behave exactly as before;
--   * an unrecognised client (AA.Flavour answers nil / errors) allows
--     everything, as it always did;
--   * on RETAIL every entry is either "retail" or a flavour-neutral "*", so the
--     table never removes a script retail used to show. A classic-only script
--     (grinding, slave, map-reveal, trainer-assistant) is not "*", and retail
--     already hid those through their headers.
--
-- Entries that also carry a header repeat it here only so the read is skipped;
-- tools/test_script_flavours.lua fails if a header and this table disagree, and
-- if a bundled script is in neither (a new retail script must not slip in).
-- "*" = flavour-neutral or already has classic code: kept on every flavour.
local SCRIPT_FLAVOURS = {
    -- retail-only, header present (the read is skipped as well)
    ["arena-pvp"]          = { "retail" },
    ["battlegrounds-pvp"]  = { "retail" },
    ["bloodlust-caller"]   = { "retail" },
    ["dailies"]            = { "retail" },
    ["mount-farms"]        = { "retail" },
    ["delves"]             = { "retail" },
    ["gear-codex"]         = { "retail" },
    ["island-expeditions"] = { "retail" },
    ["mplus-danger"]       = { "retail" },
    ["mplus-route"]        = { "retail" },
    ["petbattle"]          = { "retail" },
    ["world-quests"]       = { "retail" },
    -- retail-only, NO header: inert scaffolds named for retail systems
    ["professions"]        = { "retail" },   -- icon is the retail Crafting Orders one; no engine
    ["auto-auctionhouse"]  = { "retail" },   -- "Planned", logs and does nothing
    -- classic-only (header present)
    ["grinding"]           = { "classic_beta" },
    ["grind-current-area"] = { "classic_beta" },
    ["slave"]              = { "classic_beta" },
    ["map-reveal"]         = { "classic_beta" },
    ["trainer-assistant"]  = { "classic_beta", "classic_era", "anniversary", "classic" },
    -- every flavour (esp lists them all in its header)
    ["esp"]                = { "retail", "classic_beta", "classic_era", "anniversary", "classic" },
    ["questing"]           = { "*" },   -- has IsClassic branches
    ["fishing"]            = { "*" },   -- panel has classic/retail split
    ["gatherer"]           = { "*" },   -- AA._HerbMinerClassic, classic node tables
    ["route-recorder"]     = { "*" },   -- classic recorder paths
    ["transport-recorder"] = { "*" },   -- knows classic_beta buckets
    ["questing-v2"]        = { "classic_beta" },   -- hand guides, classic_beta only
    ["task-manager"]       = { "*" },   -- queue/scheduler, flavour-neutral
    ["rotation-bench"]     = { "*" },   -- spec-agnostic parse harness
    ["mcp-addon"]          = { "*" },   -- MCP bridge switchboard
    -- both flavours, header present: AANav object review, auto-loaded (script_prefs DEFAULT_PLUGINS)
    ["object-recorder"]    = { "classic_beta", "retail" },
}
Manager.SCRIPT_FLAVOURS = SCRIPT_FLAVOURS

-- Does the by-slug table refuse this script on the current flavour? Returns the
-- reason or nil. `slug` is the bare name ("delves", not "delves/" or a .lua).
local function tableRefuses(slug)
    local allowed = SCRIPT_FLAVOURS[slug]
    if not allowed then return nil end
    local F = AA.Flavour
    local okF, current = pcall(function() return F and F.Get and F:Get() end)
    if not okF or type(current) ~= "string" or current == "" then return nil end
    current = current:lower()
    for i = 1, #allowed do
        if allowed[i] == "*" or allowed[i]:lower() == current then return nil end
    end
    return ("not available on %s (script is for %s)"):format(current, table.concat(allowed, ", "))
end
Manager.TableRefuses = function(_, slug) return tableRefuses(slug) end

-- Retired bundled scripts: hidden on EVERY flavour, before any read, and Load
-- refuses them with this reason. The file stays on disk (quest_engine.lua and
-- the settings pages still cite it); only the Scripts-list entry goes.
-- V1 Questing was retired here on 2026-11-12 (Questing V2 was to replace it) and un-retired on 2026-11-19 (owner:
-- "un retire v1"): Questing V2 is still catalogued `dev` (admins only), so with V1 hidden normal users had NO
-- questing at all. Add a slug here only when its replacement is something users can actually see.
local RETIRED = {
}
Manager.RETIRED = RETIRED

-- `-- @admin true`: is this an admin-only script? Same truthy-token rule as
-- Manager:IsPlugin -- `true`, `yes`, `1` count; absent, "", false/no/0 do not.
local function tagTruthy(v)
    if v == nil or v == false or v == "" then return false end
    local s = tostring(v):lower()
    return s ~= "false" and s ~= "no" and s ~= "0"
end

-- May an admin-only script be SEEN and LOADED by this session?
--
-- THE OPPOSITE ASYMMETRY TO flavourAllows, deliberately: that filter errs
-- towards showing a script because hiding a working one is the worse
-- mistake. This one is a permission, so it FAILS CLOSED -- no AA.Admins, an
-- error, a nil, anything but a literal `true` from IsAdmin() hides the
-- script. AA.Admins already applies the server-first rule (an explicit server
-- answer wins either way, the local list only when the server is silent);
-- nothing here second-guesses it.
--
-- AUTH RESOLVES LATE (aa/core/admins.lua header): at boot IsAdmin() is false
-- for everybody, the owner included. The re-check is event-driven -- see
-- Manager:_adminRecheck, wired in Init -- the same shape aa/ui/panels/lists.lua
-- uses for the dev Lists tab.
local function adminAllows(meta)
    if not tagTruthy(meta and meta.admin) then return true end
    local ok, yes = pcall(function()
        local A = AA.Admins
        return A and A.IsAdmin and A:IsAdmin()
    end)
    return ok and yes == true
end

Manager.AdminAllows = function(_, meta) return adminAllows(meta) end
Manager.IsAdminTagged = function(_, entry) return tagTruthy(entry and entry.admin) end

-- May this script be LISTED and LOADED under the user's entitlements? A free
-- item (no catalogue prefix) is always yes; a sold one needs ownership; a
-- dev/unlisted one needs an admin. AA.Entitlements:AllowsPath already answers
-- "unknown" as yes for sold code -- the server decided what was delivered, this
-- is a second lock. No AA.Entitlements at all, or a throw, is likewise a
-- question, not a no: hiding delivered code on a missing module is the worse
-- mistake (the flavourAllows rule, not the adminAllows one -- the dev/unlisted
-- permission is enforced inside Allows itself, which fails closed).
--
-- LIST AND LOAD ONLY. A script already running is never unloaded by this:
-- revocation takes effect at the next check (login / reload).
local function entitlementAllows(path)
    local Ent = AA.Entitlements
    if not (Ent and Ent.AllowsPath) then return true end
    local ok, yes = pcall(function() return Ent:AllowsPath(path) end)
    if not ok then return true end
    return yes == true
end

Manager.EntitlementAllows = function(_, path) return entitlementAllows(path) end

-- Why a refused path was refused -- the message Load returns. The spelling
-- lives in AA.Entitlements (ReasonFor: ADMIN_ONLY for dev/unlisted, NOT_OWNED
-- otherwise) so scripts and rotations say the same thing.
local NOT_OWNED = "not owned -- buy it on the marketplace"
local function lockReason(path)
    local ok, why = pcall(function() return AA.Entitlements:ReasonFor(path) end)
    if ok and type(why) == "string" and why ~= "" then return why end
    return NOT_OWNED
end

-- Is the folder's entry DELIVERED inside the engine bundle? Then the engine
-- copy is the item, whatever a market.json on disk says (see Discover).
local function deliveredEntry(dir)
    local D = AA.Delivery
    if not (D and D.Source) then return false end
    local ok, src = pcall(function() return D:Source(dir .. "/" .. Install.DEFAULT_ENTRY) end)
    return ok and type(src) == "string" and src ~= ""
end

function Manager:Discover()
    local found = {}
    -- Slugs an @admin gate kept out of THIS scan, so Load can say why instead
    -- of "file not found". Rebuilt every scan: the admin answer can change.
    self._adminHidden = {}
    -- Same, for the entitlement gate (entitlementAllows): sold and not owned.
    self._lockedHidden = {}
    -- Slugs the by-slug flavour table refused (SCRIPT_FLAVOURS), so Load can say why.
    self._flavourHidden = {}
    local names = listEntries()
    for i = 1, #names do
        local nm = names[i]
        local bare = (nm:sub(-4) == ".lua") and nm:sub(1, -5) or nm
        -- A retired script stays listed for an ADMIN session (owner, 2026-11-14:
        -- V1 Questing, to test the guide-source line follower); nobody else sees it.
        local retiredWhy = RETIRED[bare]
        if retiredWhy and adminAllows({ admin = true }) then retiredWhy = nil end
        local tableWhy = retiredWhy or tableRefuses(bare)
        if tableWhy then
            -- Refused BEFORE anything is read: no header parse, no ReadSource,
            -- no manifest read, and (Load goes through Discover) no Require.
            self._flavourHidden[(nm:sub(-4) == ".lua") and bare or (bare .. "/")] = tableWhy
        elseif nm:sub(-4) == ".lua" then
            local id = nm:sub(1, -5)              -- strip ".lua"
            local path = SCRIPT_ROOT .. "/" .. nm
            local meta = headerMeta(path)
            -- Cheap filters first; the entitlement gate only for survivors.
            local shown = flavourAllows(meta) and unlockerAllows(meta)
            if shown and not adminAllows(meta) then
                self._adminHidden[id] = true
                shown = false
            end
            if shown and not entitlementAllows(path) then
                self._lockedHidden[id] = lockReason(path)
                shown = false
            end
            if shown then
            found[#found + 1] = {
                slug        = id,
                filename    = nm,
                path        = path,
                dir         = nil,
                kind        = "file",
                owner       = "local",
                name        = meta.name or id,
                version     = meta.version or "",
                author      = meta.author or "",
                description = meta.description or "",
                status      = meta.status or "",
                icon        = meta.icon,
                plugin      = meta.plugin,
                requires    = meta.requires,
                purpose     = meta.purpose,
                admin       = tagTruthy(meta.admin) or nil,
                flags       = self._flags[id],
            }
            end
        -- AA.SourceIsDir, not dirExists: DirectoryExists knows only disk, so on a
        -- delivered install fishing/ and gatherer/ were ENUMERATED (they are in
        -- the bundle) and then classified as not-directories and dropped -- the
        -- flat arena-pvp.lua and battlegrounds-pvp.lua showed while the two
        -- folder-shaped scripts silently did not. Same disk-only assumption the
        -- rotation sub-bundle scan had.
        elseif AA.SourceIsDir(SCRIPT_ROOT .. "/" .. nm) then
            local dir = SCRIPT_ROOT .. "/" .. nm
            local man, bad = Install.ReadManifest(dir)
            if bad and not self._noted["!" .. nm] then
                self._noted["!" .. nm] = true
                AA.Log:Warn("ScriptManager",
                    "%s/: market.json is malformed, treating the folder as yours", nm)
            end
            local claim = Install.Claim(man, nm)
            -- A STALE CLAIM ON AN ENGINE-DELIVERED ITEM. Someone who bought
            -- e.g. task-manager before it moved into the engine bundle still
            -- has the old marketplace copy (market.json) on disk, and Fetch
            -- now skips engine listings, so that copy is never refreshed.
            -- Require and ReadSource already resolve DELIVERED-FIRST, so the
            -- code that runs is the engine's -- but the manifest won the row
            -- (stale name/version) and a manifest `entry` other than the
            -- default would point Load at the frozen disk file. The delivered
            -- copy wins: the claim is ignored and the folder reads like the
            -- engine item it is. Nothing on disk is touched.
            local engineItem = false
            if claim and deliveredEntry(dir) then
                claim, man, engineItem = nil, nil, true
            end
            local entryName = Install.EntryName(man)
            local path = dir .. "/" .. entryName
            -- AA.ReadSource, NOT fileExists: Install.FileExists is disk-only, and
            -- the folder-shaped scripts (fishing/, gatherer/) ship in the BUNDLE.
            -- Converting the DirectoryExists call above without this one got the
            -- folder past classification and then dropped it here instead --
            -- same two rows missing, now with a "not a script" warning attached.
            if not AA.ReadSource(path) then
                -- Not a script. Said once per folder per session rather than on
                -- every Discover() -- the panel calls this on every keystroke.
                if not self._noted[nm] then
                    self._noted[nm] = true
                    AA.Log:Warn("ScriptManager", "%s/: no %s, not a script", nm, entryName)
                end
            else
                local id = nm .. "/"
                local meta, owner, purpose, adminTag, pluginTag
                if claim then
                    -- MANIFEST WINS, and the header is never consulted. This is
                    -- what makes a downloaded item display correctly whatever
                    -- header form its author used.
                    meta = man
                    owner = "marketplace"
                    -- The one header tag still read for a marketplace item:
                    -- @purpose says the file is DATA (Manager:IsData), and a
                    -- manifest written by the site carries no such field.
                    --
                    -- And @admin: a manifest the site writes cannot carry it,
                    -- and a permission tag must not be dropped just because the
                    -- manifest won. Read from the same header pass.
                    local hdr = headerMeta(path)
                    if meta.purpose == nil then
                        purpose = hdr.purpose
                    end
                    adminTag = meta.admin or hdr.admin
                    -- And @plugin: the manifest records `category`, never a
                    -- plugin flag, so an approved marketplace plugin listed
                    -- on the Scripts tab. Header or category says plugin.
                    if meta.plugin == nil then
                        pluginTag = hdr.plugin
                            or (tostring(meta.category or ""):lower() == "plugin" and "true")
                            or nil
                    end
                else
                    -- Absent, malformed, foreign or partial claim: the folder is
                    -- the user's, read like any hand-authored script.
                    meta = headerMeta(path)
                    owner = engineItem and "engine" or "local"
                    adminTag = meta.admin
                end
                -- WHO MADE IT (owner, 2026-11-30: community items read "by
                -- AutoAzeroth" and testers took them for ours). The site's seller
                -- credit wins, but only for a folder that IS that listing (a user's
                -- own folder sharing the name keeps its header). Else the manifest
                -- or header; a manifest written before the site sent authors falls
                -- back to the header.
                local author = (claim or engineItem) and self._listingAuthors and self._listingAuthors[nm] or nil
                if not author and meta.author and meta.author ~= "" then author = meta.author end
                if not author and claim then
                    local h = headerMeta(path)
                    if h.author and h.author ~= "" then author = h.author end
                end
                local adminMeta = { admin = adminTag }
                -- Cheap filters first; the entitlement gate only for survivors.
                -- The folder path keeps its trailing slash, so a folder prefix
                -- ("aa/scripts/task-manager/") in the catalogue matches it.
                local shown = flavourAllows(meta) and unlockerAllows(meta)
                if shown and not adminAllows(adminMeta) then
                    self._adminHidden[id] = true
                    shown = false
                end
                if shown and not entitlementAllows(dir .. "/") then
                    self._lockedHidden[id] = lockReason(dir .. "/")
                    shown = false
                end
                if shown then
                found[#found + 1] = {
                    slug        = id,
                    filename    = entryName,
                    path        = path,
                    dir         = dir,
                    mpSlug      = (claim and nm) or nil,
                    kind        = "folder",
                    owner       = owner,
                    name        = meta.name or nm,
                    version     = meta.version or "",
                    author      = author or "",
                    description = meta.description or "",
                status      = meta.status or "",
                    icon        = meta.icon,
                    plugin      = meta.plugin or pluginTag,
                    requires    = meta.requires,
                    purpose     = meta.purpose or purpose,
                    admin       = tagTruthy(adminTag) or nil,
                    flags       = self._flags[id],
                }
                end
            end
        end
        -- Anything else (a stray .json, .txt, .bak) is skipped in silence.
    end
    table.sort(found, function(a, b) return a.slug < b.slug end)
    return found
end

-- A script declares itself a PLUGIN with `-- @plugin true` in its header. The
-- Scripts panel EXCLUDES plugins and the Plugins panel shows ONLY them, so the
-- two tabs partition the same Discover() list with no overlap. Value is the raw
-- header string ("true"); anything truthy that is not an explicit "false"/"no"
-- counts, so `@plugin true`, `@plugin yes` and `@plugin 1` all work.
-- @requires <AddOn>: a script that names an addon dependency CANNOT be loaded
-- unless that addon is installed. GetAddOnInfo sees installed-but-disabled
-- addons too (first return is the folder name; nil only when truly absent), so
-- "installed" is the right bar -- an unmet requirement means there is nothing
-- for the script to read. Returns a human reason when unmet, nil when satisfied
-- or none declared. The M+ Route plugin declares `-- @requires MythicDungeonTools`.
function Manager:RequiresUnmet(entry)
    local req = entry and entry.requires
    if not req or req == "" then return nil end
    local info = (C_AddOns and C_AddOns.GetAddOnInfo) or GetAddOnInfo
    if type(info) ~= "function" then return nil end   -- cannot tell -> do not block
    -- GetAddOnInfo ECHOES the passed name back as the 1st return even for a
    -- MISSING addon (measured live: title=nil, loadable=false, reason="MISSING").
    -- So "installed" is decided by the TITLE (2nd return), never the name.
    local ok, _name, title = pcall(info, req)
    if ok and title ~= nil and title ~= "" then return nil end   -- installed
    return ("requires the %s addon (not installed)"):format(req)
end

function Manager:IsPlugin(entry)
    local p = entry and entry.plugin
    if p == nil or p == false or p == "" then return false end
    local s = tostring(p):lower()
    return s ~= "false" and s ~= "no" and s ~= "0"
end

-- A DATA entry (`-- @purpose fishing_rare`): a file another system reads by
-- pattern scan and NEVER executes -- the rare-drop fishing scripts, delivered
-- through the marketplace and consumed by AA.FishingRare:Scripts(). It stays in
-- Discover() so Fetch/install bookkeeping (orphan flags, updates) still sees
-- it, but it is not a loadable script: the Scripts and Plugins tabs and the
-- task manager skip it, and Load refuses it.
local DATA_PURPOSES = { fishing_rare = true }

function Manager:IsData(entry)
    local p = entry and entry.purpose
    return type(p) == "string" and DATA_PURPOSES[p:lower()] == true
end

function Manager:LoadError(slug)
    return self._errors[slug]
end

function Manager:GetActive()
    return self._active
end

-- Load by slug. Returns ok, err. Any previously active script is unloaded
-- first -- this is a selection SWITCH, not the script finishing.
--
-- entry.name (from Discover()'s @name header guess) is NEVER used to look the
-- script up in AA.API. It is purely a pre-load display label. Ruling
-- 2026-08-01: the manager instead diffs AA.API:GetAllScripts() before/after
-- Require and adopts whatever name the script actually registered under. A
-- mismatched or missing @name header can make the row label wrong before load
-- but can never break the load itself.
--
-- INVARIANT: a failed Load leaves AA.API's registry and self._nameBySlug
-- exactly as it found them. Host:Require re-executes the file's chunk from
-- scratch on every call -- there is no require-cache short-circuit -- so a
-- script whose top-level chunk calls RegisterScript successfully and THEN
-- throws on a later line (the "expected failure" this file's header talks
-- about) still leaves a live entry in AA.API._scripts even though the pcall
-- around Host:Require reports the load as failed. Ruling 2026-08-01 (round 2):
-- the before/after diff below runs unconditionally, whether or not Require
-- threw, and every failure path undoes whatever it found -- so a fixed retry
-- of the same slug always gets a clean diff instead of a permanently
-- poisoned one.
function Manager:Load(slug)
    if not slug or slug == "" then return false, "no slug" end
    -- The switch-out of the active script happens AFTER we resolve the entry and
    -- know whether this is a plugin -- a plugin loads additively and must never
    -- unload the active script or another plugin. See below.

    local entry
    local all = self:Discover()
    for i = 1, #all do
        if all[i].slug == slug then entry = all[i] break end
    end
    if not entry and self._adminHidden and self._adminHidden[slug] then
        -- Present on disk, kept out by its @admin tag (adminAllows). Refused
        -- with the real reason; the Warn is the audit trail of the attempt.
        local msg = "admin only -- this session is not an admin"
        self._errors[slug] = msg
        AA.Log:Warn("ScriptManager", "%s refused: %s", tostring(slug), msg)
        return false, msg
    end
    if not entry and self._flavourHidden and self._flavourHidden[slug] then
        local msg = self._flavourHidden[slug]
        self._errors[slug] = msg
        AA.Log:Warn("ScriptManager", "%s refused: %s", tostring(slug), msg)
        return false, msg
    end
    if not entry and self._lockedHidden and self._lockedHidden[slug] then
        -- Present, kept out by the entitlement gate (entitlementAllows): a sold
        -- item this account does not own, or a dev/unlisted one for a
        -- non-admin. Same shape as the @admin refusal.
        local msg = self._lockedHidden[slug]
        self._errors[slug] = msg
        AA.Log:Warn("ScriptManager", "%s refused: %s", tostring(slug), msg)
        return false, msg
    end
    if not entry then
        -- RECORD IT. This is the one failure path that used to return before
        -- self._errors was touched, so a row whose file was deleted off disk
        -- was a silent dead click: the panel repopulates after every Load
        -- (scripts.lua:412-418) precisely to render the error, LoadError()
        -- returned nil, and the stale row just sat there until a Refresh
        -- rebuilt the list. Every other failure path below sets _errors; this
        -- one now matches them.
        local msg = "file not found -- deleted? press Refresh"
        self._errors[slug] = msg
        AA.Log:Warn("ScriptManager", "Script not found: %s", tostring(slug))
        return false, msg
    end

    -- DATA, not a script: never executed (Manager:IsData).
    if self:IsData(entry) then
        local msg = "a data file (@purpose " .. tostring(entry.purpose) .. "), not a script"
        self._errors[slug] = msg
        return false, msg
    end

    -- HARD DEPENDENCY GATE: an @requires addon that is not installed blocks the
    -- load outright (the panel renders this reason on the row via LoadError).
    local unmet = self:RequiresUnmet(entry)
    if unmet then
        self._errors[slug] = unmet
        AA.Log:Warn("ScriptManager", "%s blocked: %s", tostring(slug), unmet)
        if AA.Toast then AA.Toast(unmet, "warning", "script") end
        return false, unmet
    end

    -- Plugins load ADDITIVELY: loading one must not disturb the active script or
    -- any other loaded plugin. Only a non-plugin (a bot) is single-active and
    -- switches out whatever script was loaded.
    local isPlug = self:IsPlugin(entry)
    if not isPlug and self._active then self:Unload("switch") end

    self._errors[slug] = nil

    -- Clear any registration left over from a previous load of this same slug
    -- BEFORE re-requiring. Belt-and-braces: every failure path below already
    -- undoes what it found, so self._nameBySlug should already be accurate
    -- going into this call, but this guards against any state left behind by
    -- a caller bypassing Load/Unload, or a future bug in either.
    local prevName = self._nameBySlug[slug]
    if prevName then
        AA.API:Clear(prevName)
        self._nameBySlug[slug] = nil
    end

    local before = {}
    for name in pairs(AA.API:GetAllScripts()) do before[name] = true end

    -- LOADING CONTEXT. Anything a script registers WHILE IT IS LOADING is
    -- attributed to it through this field -- currently AA.Stats:AddStat
    -- (stats.lua), and any future registry that wants to say "who is this
    -- from". It is a separate field from _active ON PURPOSE, taken from V1's
    -- AA.PluginManager._loadingPlugin (V1 plugin_manager.lua:330-332), which
    -- wraps exactly this call the same way.
    --
    -- WHY NOT REUSE _active, which was the first thing I tried: _active means
    -- "the script that is loaded and running", and it is deliberately not set
    -- until the load has fully succeeded. Assigning it early to make
    -- attribution work overloads one field with two different questions, and
    -- during a switch it answers the second one WRONG -- registrations from a
    -- new script's load get filed under the OUTGOING script, silently.
    --
    -- The window covers the chunk AND the OnLoad hook, because a script may
    -- register from either. Cleared on every exit path below, including the
    -- failure ones -- a stale loading context would misattribute the next
    -- script's registrations to a script that is not even loaded.
    self._loadingScript = entry

    local okReq, errReq = pcall(function() Host:Require(entry.path, AA) end)

    -- Diff the key set to find names that appeared during this Require,
    -- REGARDLESS of whether it threw -- a script can register successfully
    -- and still fail later in the same chunk. pairs() order is unspecified,
    -- so if a file registers more than one script the "first new key" picked
    -- is arbitrary -- logged so the ambiguity is visible. One script per file
    -- is the model; this is not multi-script support.
    local newNames, newCount = {}, 0
    for name in pairs(AA.API:GetAllScripts()) do
        if not before[name] then
            newCount = newCount + 1
            newNames[#newNames + 1] = name
        end
    end

    if not okReq then
        -- Require threw. Undo any registration it made before throwing --
        -- the registry must end up exactly as it was before this attempt, so
        -- a retry (after the author fixes their bug) gets a clean diff rather
        -- than finding its own name already "old".
        for i = 1, #newNames do AA.API:Clear(newNames[i]) end
        self._loadingScript = nil
        local msg = tostring(errReq)
        self._errors[slug] = msg
        AA.Log:Error("ScriptManager", "Require failed for %s: %s", slug, msg)
        return false, msg
    end

    if newCount > 1 then
        AA.Log:Debug("ScriptManager", "%s registered %d scripts; using the first (%s)",
            slug, newCount, tostring(newNames[1]))
    end
    local registeredName = newNames[1]

    -- The manager fires OnLoad, NOT RegisterScript. At the point RegisterScript
    -- returns, the author has not yet been able to call script:OnLoad(fn) on the
    -- object it hands back, so firing there can never work. (V1 tried anyway --
    -- engine/core/api.lua:64-70 -- which is why OnLoad has never fired on V1.)
    -- Ruling 2026-08-01: V2 makes the hook real; the manager drives all four.
    --
    -- This is now genuinely accurate in every case that reaches it: Require
    -- succeeded AND nothing new showed up in AA.API, so the script really did
    -- not call RegisterScript.
    if not registeredName then
        self._loadingScript = nil
        local msg = "script did not register (no AA.API:RegisterScript call?)"
        self._errors[slug] = msg
        AA.Log:Error("ScriptManager", "%s: %s", slug, msg)
        return false, msg
    end

    entry.name = registeredName
    self._nameBySlug[slug] = registeredName

    local okLoad, errLoad = AA.API:FireHook(entry.name, "OnLoad")
    self._loadingScript = nil
    if not okLoad then
        -- Undo the adoption too -- self._nameBySlug must only ever hold a
        -- name for a script that fully loaded, and a failed OnLoad must not
        -- leave its registration dangling in AA.API either.
        AA.API:Clear(entry.name)
        self._nameBySlug[slug] = nil
        local msg = tostring(errLoad)
        self._errors[slug] = msg
        AA.Log:Error("ScriptManager", "%s OnLoad failed: %s", slug, msg)
        return false, msg
    end

    if isPlug then
        -- Additive: parked in _plugins, never _active, and NEVER started -- a
        -- plugin does its work in OnLoad (armed above) and has no OnStart role,
        -- so it must not be treated as the active script the START button drives.
        self._plugins[slug] = entry
        AA.Log:Info("ScriptManager", "Plugin loaded: %s", entry.name)
    else
        self._active = entry
        AA.Log:Info("ScriptManager", "Script loaded: %s", entry.name)

        -- LOADING WHILE THE BOT IS ALREADY RUNNING STARTS THE SCRIPT IMMEDIATELY.
        --
        -- OnStart is where a real script does all of its work. Without this, a
        -- user who presses START and then loads a script gets a clean load, no
        -- error on the row, and a script that does nothing at all until they
        -- Stop and Start again -- the exact "silently dead script" failure this
        -- whole error-surfacing design exists to prevent.
        --
        -- This cannot double-fire OnStart. Every other OnStart comes from
        -- Manager:Start(), which is only called by the START button and only
        -- ever acts on self._active: pressing START with no script loaded is a
        -- no-op (Start() returns early), so a later Load fires exactly one
        -- OnStart. And AutoResume runs its Load ~2s after LOGIN_SUCCESS, before
        -- AA.running can be true unless the user hit START inside that window --
        -- in which case START found no active script and this is the only one.
        --
        -- Placed BEFORE SCRIPT_LOADED so an OnStart that throws has already
        -- recorded its error by the time the panel re-renders off that event.
        if AA.running then self:Start() end
    end

    AA.Events:Fire("SCRIPT_LOADED", entry)
    return true
end

-- Loaded state that spans BOTH the single active script and the plugin set.
-- The panels use this rather than GetActive() so a plugin row reads "Unload"
-- while another plugin (or the active script) is also loaded.
function Manager:IsLoaded(slug)
    if self._active and self._active.slug == slug then return true end
    return self._plugins[slug] ~= nil
end

-- Unload ONE plugin by slug. Plugins take no part in Start/Stop, so this never
-- touches AA.running -- unloading a draw overlay must not stop the bot.
function Manager:UnloadPlugin(slug, reason)
    local entry = self._plugins[slug]
    if not entry then return end
    local ok, err = AA.API:FireHook(entry.name, "OnUnload")
    if not ok then self._errors[slug] = tostring(err) end
    AA.API:Clear(entry.name)
    self._nameBySlug[slug] = nil
    self._plugins[slug] = nil
    self:_noteUnloaded(slug, false)
    AA.Log:Info("ScriptManager", "Plugin unloaded: %s (%s)", entry.name, tostring(reason or "manual"))
    AA.Events:Fire("SCRIPT_UNLOADED", entry)
end

function Manager:Unload(reason)
    local entry = self._active
    if not entry then return end
    -- Symmetric with Load above: unloading a RUNNING script gives it OnStop
    -- first. A script that parks its "halt movement" logic in OnStop -- the
    -- symmetric place to put it, and where main_window.lua's STOP handler
    -- already has to explicitly halt movement for the same reason -- would
    -- otherwise leave the character walking after an Unload.
    --
    -- No double OnStop: Manager:Stop() returns early when self._active is nil,
    -- and this clears self._active below, so a STOP press after an Unload
    -- fires nothing.
    if AA.running then self:Stop() end
    local ok, err = AA.API:FireHook(entry.name, "OnUnload")
    if not ok then self._errors[entry.slug] = tostring(err) end
    AA.API:Clear(entry.name)
    self._nameBySlug[entry.slug] = nil
    self._active = nil
    self:_noteUnloaded(entry.slug, true)
    AA.Log:Info("ScriptManager", "Script unloaded: %s (%s)", entry.name, tostring(reason or "manual"))
    AA.Events:Fire("SCRIPT_UNLOADED", entry)
end

-- === START REQUIREMENTS ==================================================
--
-- A script declares `requiresRotation = true` in its RegisterScript metadata
-- when it CANNOT do its job without a rotation loaded. Owner ruling 2026-08-08:
-- "to use the arena script you must have a rotation, same as RBG, any PVP must
-- have a rotation loaded, the scripts themselves should have a force rotation
-- yes or no, which tells the engine WOW HOLD UP, NO ROTATION? IM NOT RUNNING
-- THIS SCRIPT!"
--
-- WHY THIS EXISTS AT ALL. The Arena PvP script issues its queue join through
-- the engine, and the engine only loads when an advanced rotation loads. With
-- no rotation, AA.Engine.Queue / IsInQueue / AcceptQueue are all nil and the
-- script logged three lines blaming "the engine gate" -- measured in game
-- 2026-08-08, MD [V2SYS-13]. That is a true statement about the mechanism and
-- a useless one about the cause. The requirement was real all along; it was
-- just undeclared, so it failed late, confusingly, and only in the log.
--
-- Returns a human-readable reason, or nil when the script may start.
function Manager:StartBlockedReason(entry)
    if not entry then return nil end
    local meta = AA.API:GetScript(entry.name)
    meta = meta and meta.metadata
    if not (meta and meta.requiresRotation) then return nil end

    -- Ask the bridge what is loaded, not the engine whether it is up. A future
    -- rotation tier that needs no engine would still satisfy the requirement,
    -- and "is a rotation loaded" is the thing the author actually declared.
    local loaded = AA.EngineBridge and AA.EngineBridge._rotation
    if loaded then return nil end
    return ("%s needs a rotation loaded before it can start."):format(entry.name)
end

-- Driven by AA start/stop, alongside the rotation. Errors are logged and
-- recorded, never allowed to propagate into whatever called Start/Stop.
function Manager:Start()
    local entry = self._active
    if not entry then return end

    local blocked = self:StartBlockedReason(entry)
    if blocked then
        -- REFUSE, and say so ON SCREEN. A refusal that exists only in the log
        -- is the same silent failure this whole mechanism replaces, and chat
        -- print is the vendor habit AA.Toasts replaced in 2.81.0.
        --
        -- category "script" is deliberate and already correct: it is in
        -- toasts.lua's ALLOWED_CATEGORIES allowlist (:304-307) so it reaches the
        -- screen, and it ships ENABLED (:398). A new category would be refused
        -- by that allowlist, and AA.ToastCategory's own guidance would have it
        -- ship default-off -- hiding the one message the user needs.
        if AA.Toast then AA.Toast(blocked, "warning", "script") end
        AA.Log:Warn("ScriptManager", "%s", blocked)
        self._errors[entry.slug] = blocked
        return false, blocked
    end

    local ok, err = AA.API:FireHook(entry.name, "OnStart")
    if not ok then self._errors[entry.slug] = tostring(err) end
    return ok
end

function Manager:Stop()
    local entry = self._active
    if not entry then return end
    local ok, err = AA.API:FireHook(entry.name, "OnStop")
    if not ok then self._errors[entry.slug] = tostring(err) end
end

-- Is this slug still a file on disk? Mirrors rotation_prefs.lua:99-108's
-- _exists, and for the same reason: a starred script the user has since deleted
-- would otherwise fail Load with "not found" and log a Warn on EVERY login,
-- forever, with a message that describes the mechanism rather than the cause.
-- Discover() already produces the list, so this is a lookup, not a second scan.
function Manager:_exists(slug)
    if not slug or slug == "" then return false end
    local all = self:Discover()
    for i = 1, #all do
        if all[i].slug == slug then return true end
    end
    return false
end

-- Was `slug` kept out of the last Discover by a gate (entitlement or @admin)?
-- Returns the refusal message, or nil. Call after _exists (which discovers).
function Manager:_gateWhy(slug)
    local locked = self._lockedHidden and self._lockedHidden[slug]
    if locked then return locked end
    if self._adminHidden and self._adminHidden[slug] then
        return "admin only -- this session is not an admin"
    end
    return nil
end

-- Something left this session (by hand, a switch, or an error path). A later
-- auto-resume retry must never bring it back: the user chose it gone. A script
-- unload also means the user has taken the single script slot into their own
-- hands, so a refused script star is not retried after one either.
function Manager:_noteUnloaded(slug, isScript)
    self._unloaded = self._unloaded or {}
    if slug then self._unloaded[slug] = true end
    if isScript then self._scriptUnloaded = true end
end

-- An auto-resume target the gate refused: say so ONCE per slug per session,
-- and record WHICH item and WHY so a retry (Init: LOGIN_SUCCESS /
-- ENTITLEMENTS_CHANGED) re-asks for that item alone. At boot
-- AA.Admins:IsAdmin() is false (not nil) until auth resolves and the owned list
-- may be the cached one, so an admin's starred dev script or a just-bought one
-- would otherwise never load this session.
function Manager:_resumeRefused(what, slug, why)
    self._refused = self._refused or {}
    self._refused[slug] = { what = what, why = why }
    self._resumeWarned = self._resumeWarned or {}
    if self._resumeWarned[slug] then return end
    self._resumeWarned[slug] = true
    AA.Log:Warn("ScriptManager", "starred %s %s refused: %s, not loaded", what, slug, why)
end

local function listHas(list, v)
    if type(list) ~= "table" then return false end
    for i = 1, #list do if list[i] == v then return true end end
    return false
end

-- Is this refused item still something auto-resume would load right now?
-- False once the user unloaded it, chose a script by hand, moved the star,
-- or the handoff is no longer pending.
function Manager:_stillWanted(slug, what)
    if self._unloaded and self._unloaded[slug] then return false end
    if self:IsLoaded(slug) then return false end
    local P = AA.ScriptPrefs
    if what == "script" then
        if self._active or self._scriptUnloaded then return false end
        return P ~= nil and P:GetAutoload() == slug
    elseif what == "plugin" then
        return P ~= nil and listHas(P:GetPluginAutoloads(), slug)
    else -- the Task Manager handoff
        local H = AA.TaskHandoff
        return H ~= nil and H.PendingForMe ~= nil and H.PendingForMe() ~= nil
    end
end

-- Retry ONLY the items a gate refused -- never the whole AutoResume. LOGIN_SUCCESS
-- fires on every session resume, and re-running AutoResume would restart a
-- starred script the user stopped by hand (the character starts walking).
--
-- Each refused item gets re-asked; if it is now allowed it loads, if a
-- different reason refuses it, it stays for one more go, and if the SAME reason
-- still refuses it, it is dropped for the rest of the session.
--
-- `only` (optional) limits the retry to the slugs refused when the triggering
-- event fired (_refusedNow): the boot LOGIN_SUCCESS fires before AutoResume has
-- refused anything, and must not spend an item's one retry 0 s after its refusal.
function Manager:_retryRefused(only)
    local refused = self._refused
    if not refused or next(refused) == nil then return end
    self._refused = {}
    for slug, rec in pairs(refused) do
        if only and not only[slug] then
            self._refused[slug] = rec
        else
            pcall(function() self:_retryOne(slug, rec) end)
        end
    end
end

-- The set of slugs refused right now, or nil when there are none.
function Manager:_refusedNow()
    if not self._refused or next(self._refused) == nil then return nil end
    local snap = {}
    for slug in pairs(self._refused) do snap[slug] = true end
    return snap
end

function Manager:_retryOne(slug, rec)
    if not self:_stillWanted(slug, rec.what) then return end
    if not self:_exists(slug) then
        local why = self:_gateWhy(slug)
        if why and why ~= rec.why then
            self._refused[slug] = { what = rec.what, why = why }
            AA.Log:Info("ScriptManager", "starred %s %s still refused, now: %s", rec.what, slug, why)
        end
        return
    end
    local ok, err = self:Load(slug)
    if not ok then
        AA.Log:Warn("ScriptManager", "Retry of %s %s failed: %s", rec.what, slug, tostring(err))
        return
    end
    AA.Log:Info("ScriptManager", "Auto-loaded %s on retry: %s", rec.what, slug)
    if rec.what == "script" then self:_autoLoadToast(slug) end
end

-- Load the starred script once per session, at login. Mirrors
-- rotation_prefs.lua's auto-resume. Guarded so a /reload does not re-fire
-- OnLoad for an already-active script.
function Manager:AutoResume()
    if self._autoResumed then return end

    -- WHOSE STARS? They are per character (script_prefs.lua), so until the
    -- character can be identified there are none to act on. Wait -- bounded --
    -- and never guess: a script walks the character off, and acting on "the"
    -- star without knowing whose it is loaded the main's questing script on a
    -- bank alt. Gives up with one Warn and loads nothing.
    local CP = AA.CharPrefs
    if CP then
        self._idWait = self._idWait or {}
        local id, gaveUp = CP:IdentityOrWait(self._idWait,
            function() Manager:AutoResume() end, "ScriptManager", "script or plugin", false)
        if not id then
            if gaveUp then self._autoResumed = true end
            return
        end
    end
    self._autoResumed = true

    -- TASK MANAGER CHARACTER SWAP (2026-09-15). A queue that swapped to THIS
    -- character left a handoff file addressed to it; load the Task Manager
    -- plugin so it can resume the queue, whether or not it is starred here.
    pcall(function()
        local H = AA.TaskHandoff
        local slug = "task-manager/"
        if H and H.PendingForMe and H.PendingForMe() and not self:IsLoaded(slug) then
            if self:_exists(slug) then
                local ok, err = self:Load(slug)
                AA.Log:Info("ScriptManager", "Task Manager handoff for this character: %s",
                    ok and "plugin loaded" or ("load failed: " .. tostring(err)))
            else
                local why = self:_gateWhy(slug)
                if why then self:_resumeRefused("Task Manager handoff", slug, why) end
            end
        end
    end)

    -- PLUGIN auto-loads FIRST and unconditionally: they are additive and
    -- multi-select, independent of the single active script, so load every
    -- starred plugin regardless of whether a script is starred. IsLoaded guards
    -- against double-loading one already loaded manually in the login window.
    for _, pslug in ipairs(AA.ScriptPrefs:GetPluginAutoloads()) do
        if not self:IsLoaded(pslug) and self:_exists(pslug) then
            local ok, err = self:Load(pslug)
            if ok then
                AA.Log:Info("ScriptManager", "Auto-loaded plugin: %s", pslug)
            else
                AA.Log:Warn("ScriptManager", "Auto-load of plugin %s failed: %s", pslug, tostring(err))
            end
        elseif not self:IsLoaded(pslug) then
            local why = self:_gateWhy(pslug)
            if why then self:_resumeRefused("plugin", pslug, why) end
        end
    end

    local slug = AA.ScriptPrefs:GetAutoload()
    if slug == "" then return end
    -- ANY active script wins, not just the starred one. This used to read
    -- `self._active.slug == slug`, which only skipped the case where the
    -- starred script was ALREADY active -- so if the user manually loaded a
    -- DIFFERENT script inside the ~2s window between LOGIN_SUCCESS and this
    -- firing, Load() below reached its `if self._active then
    -- self:Unload("switch") end` and silently swapped their deliberate choice
    -- for the star. _active is nil at the start of every session (a /reload
    -- rebuilds Lua state), so a non-nil value here can only mean something in
    -- THIS session already chose, and auto-resume must defer to it.
    if self._active then
        if self._active.slug ~= slug then
            AA.Log:Info("ScriptManager",
                "Auto-load skipped: %s was already loaded manually.", self._active.slug)
        end
        return
    end
    if not self:_exists(slug) then
        local why = self:_gateWhy(slug)
        if why then
            self:_resumeRefused("script", slug, why)
        else
            AA.Log:Warn("ScriptManager",
                "starred script %s is no longer on disk, skipping.", slug)
        end
        return
    end
    local ok, err = self:Load(slug)
    if not ok then
        AA.Log:Warn("ScriptManager", "Auto-load of %s failed: %s", slug, tostring(err))
        return
    end

    self:_autoLoadToast(slug)
end

-- The "Auto loaded script" toast, shared by AutoResume and its retry.
function Manager:_autoLoadToast(slug)
    -- THE TOAST DID NOT EXIST (owner, 2026-08-05: "i also dont see an auto
    -- loaded x script toast"). Auto-load only ever wrote to the log. 2.109.0
    -- allowlisted the "script" category for exactly this message on the strength
    -- of the category name -- allowlisting a channel nothing posts on.
    --
    -- Category "script", which is one of the two the allowlist passes.
    --
    -- ICON: was auctionhouse-icon-checkmark; owner, 2026-08-21, wants ONE
    -- shared auto-load icon for both this toast and the rotation auto-load
    -- toast (aa/systems/rotation_prefs.lua) rather than the two looking
    -- different -- "which should now only show this texture ... as i think
    -- one is overlapping". Live-verified 36x32 via tools/agent.ps1 -Run
    -- 'C_Texture.GetAtlasInfo(...)' before applying.
    if AA.Toasts then
        AA.Toasts:Post({
            category = "script",
            message  = "Auto loaded script: " .. tostring(slug),
            level    = "info",
            icon     = "Capacitance-General-WorkOrderCheckmark",
        })
    end
end

-- Gates AutoResume on AA's own authentication, same shape as
-- rotation_prefs.lua:141-154's Init. A starred script can drive movement and
-- interaction, so it must not activate on a fixed post-boot schedule that is
-- decoupled from whether the session (and MainWindow) actually came up --
-- LOGIN_SUCCESS is fired asynchronously by auth.lua and can easily land after
-- a naive fixed delay, or never fire at all while the user sits on the login
-- screen.
function Manager:Init()
    -- Deferred, not immediate, and only after the session is authenticated.
    local function schedule()
        C_Timer.After(2.0, function()
            pcall(function() Manager:AutoResume() end)
        end)
    end
    AA.Events:On("LOGIN_SUCCESS", schedule)
    -- Auto-login restores a session without ever firing LOGIN_SUCCESS, so cover
    -- that path too. AutoResume's own once-guard makes the overlap harmless.
    if AA.Auth and AA.Auth:IsAuthenticated() then schedule() end

    -- @admin scripts: re-ask on every auth transition (adminAllows). The same
    -- three events aa/ui/panels/lists.lua re-evaluates its dev tab on.
    local function recheck() pcall(function() Manager:_adminRecheck() end) end
    AA.Events:On("LOGIN_SUCCESS", recheck)
    AA.Events:On("SESSION_EXPIRED", recheck)
    AA.Events:On("SESSION_DISCONNECTED", recheck)
    -- The auto-login path again: no LOGIN_SUCCESS, so ask once it has settled.
    if C_Timer and C_Timer.After then C_Timer.After(2.0, recheck) end

    -- The owned set changed (AA.Entitlements:Refresh, which fires
    -- SCRIPT_LIST_CHANGED alongside this): re-LIST only -- the panels drop
    -- their Discover() cache and the next Discover re-runs the gate. Here,
    -- forget the stale "not owned" row errors so an item bought this session
    -- does not keep showing one. Nothing already running is unloaded --
    -- revocation waits for the next check.
    AA.Events:On("ENTITLEMENTS_CHANGED", function()
        pcall(function() Manager:_entitlementRecheck() end)
    end)
    -- The one gate that unloads: the site's module kill switch.
    AA.Events:On("MODULES_DISABLED_CHANGED", function()
        pcall(function() Manager:EnforceDisabled() end)
    end)

    -- A starred script/plugin a gate refused at boot gets another go once the
    -- answer can have changed (Manager:_retryRefused) -- that item alone, and
    -- only the items refused when the event fired. Deferred like the first
    -- run, so the admin answer has settled.
    local function retry()
        local snap = Manager:_refusedNow()
        if not snap then return end
        if C_Timer and C_Timer.After then
            C_Timer.After(2.0, function() pcall(function() Manager:_retryRefused(snap) end) end)
        else
            pcall(function() Manager:_retryRefused(snap) end)
        end
    end
    AA.Events:On("LOGIN_SUCCESS", retry)
    AA.Events:On("ENTITLEMENTS_CHANGED", retry)

    -- ONE marketplace fetch per session, shortly after login, so a rotation
    -- (or script or plugin) uploaded on the website is on disk without anyone
    -- pressing Refresh. An installed item at the server's version makes no
    -- request, so a steady-state fetch is the my-scripts list and nothing else.
    -- AutoFetchListing (not a bare Fetch) so a failed listing is retried a few
    -- times: it is now the ONLY way a marketplace rotation reaches this session.
    local autoFetched = false
    local function autoFetch()
        if autoFetched then return end
        autoFetched = true
        local function run()
            -- Before the listing, so the folders exist even when the fetch fails.
            pcall(Install.EnsureUserFolders)
            pcall(function() Manager:AutoFetchListing() end)
        end
        if C_Timer and C_Timer.After then C_Timer.After(20, run) else run() end
    end
    AA.Events:On("LOGIN_SUCCESS", autoFetch)
    if C_Timer and C_Timer.After then C_Timer.After(30, autoFetch) end
end

-- The admin answer changed (or may have): the Scripts and Plugins panels cache
-- Discover(), and SCRIPT_LIST_CHANGED is the one signal both drop that cache
-- on -- so an admin script APPEARS once auth resolves. Fired only on a change,
-- so a routine LOGIN_SUCCESS does not churn the lists.
--
-- A "no" HIDES, it never unloads (owner, 2026-10-23). A session that drops
-- for a moment mid-ride answers "no" too, and unloading then stopped the
-- Transport Recorder's Track half way across the sea. The gate is Load: a
-- non-admin can never start an @admin script, and one already running was
-- started by an admin.
function Manager:_adminRecheck()
    local ok, yes = pcall(function() return AA.Admins and AA.Admins:IsAdmin() end)
    local now = (ok and yes == true) and true or false
    if self._adminWas == now then return end
    self._adminWas = now
    if AA.Events then AA.Events:Fire("SCRIPT_LIST_CHANGED") end
end

function Manager:_entitlementRecheck()
    -- Only errors the entitlement gate wrote (it recorded the slug in
    -- _lockedHidden with that exact message); an @admin refusal or a load
    -- error is not ours to clear.
    local locked = self._lockedHidden or {}
    for slug, msg in pairs(self._errors) do
        if locked[slug] and locked[slug] == msg then self._errors[slug] = nil end
    end
    self._lockedHidden = {}
end

-- KILL SWITCH enforcement (AA.Entitlements:DisabledReason, the site's global
-- module kill list). Unlike every other gate here this DOES unload: the active
-- script (Unload stops it first) and every loaded plugin whose path an admin
-- disabled. DisabledReason is nil for an admin and for an unknown list, so
-- this never acts on a guess. One Info line per module stopped. Returns the
-- number stopped.
function Manager:EnforceDisabled()
    local Ent = AA.Entitlements
    if not (Ent and Ent.DisabledReason) then return 0 end
    local function why(entry)
        local ok, r = pcall(function() return Ent:DisabledReason(entry.path) end)
        if ok then return r end
        return nil
    end
    local n = 0
    local act = self._active
    if act then
        local r = why(act)
        if r ~= nil then
            AA.Log:Info("ScriptManager", "kill switch: stopping script %s (%s)",
                tostring(act.slug), r ~= "" and r or "disabled")
            pcall(function() self:Unload("disabled by the administrators") end)
            n = n + 1
        end
    end
    local doomed = {}
    for slug, entry in pairs(self._plugins) do
        if why(entry) ~= nil then doomed[#doomed + 1] = slug end
    end
    for _, slug in ipairs(doomed) do
        AA.Log:Info("ScriptManager", "kill switch: unloading plugin %s", tostring(slug))
        pcall(function() self:UnloadPlugin(slug, "disabled by the administrators") end)
        n = n + 1
    end
    return n
end

-- USAGE REPORT (AA.Entitlements:LoadedPaths, the site's per-module counts): the
-- path of the active script and of every loaded plugin, spelled EXACTLY as
-- Discover handed it to AllowsPath -- a file script its file path, a folder
-- script/plugin its folder with a trailing "/" (AA.ROOT still on; Entitlements
-- strips it). Never throws on its own entries; a malformed entry is skipped.
function Manager:LoadedPaths()
    local out = {}
    local function one(entry)
        if type(entry) ~= "table" then return end
        if type(entry.dir) == "string" and entry.dir ~= "" then
            out[#out + 1] = entry.dir .. "/"
        elseif type(entry.path) == "string" and entry.path ~= "" then
            out[#out + 1] = entry.path
        end
    end
    one(self._active)
    for _, entry in pairs(self._plugins or {}) do one(entry) end
    return out
end

local http = Host and Host.HTTP
local json = Host and Host.Utils and Host.Utils.JSON

-- Only a bare filename component may pass from a response's slug into a
-- path: alnum, underscore, dash. The slug is data from an external service --
-- reject anything with a path separator or ".." before it is ever used to
-- build a path, so a malicious or malformed response can never write outside
-- SCRIPT_ROOT.
local function isSafeSlug(slug)
    return type(slug) == "string" and slug ~= "" and slug:match("^[%w_%-]+$") ~= nil
end

-- Marketplace rotations use the "rotations" category (plural); local builder
-- rotations use "rotation" (singular). Same test as V1's isRotationCategory
-- (engine/systems/script_manager.lua:316-318). A my-scripts entry tagged
-- either belongs to the separate rotation system, never to aa/scripts -- this
-- manager (and Discover()) only ever deals in SCRIPTS.
local function isRotationCategory(category)
    return category == "rotation" or category == "rotations"
end

-- Where a delivered community rotation lives: the same tree the Rotations tab
-- reads, aa/rotations/advanced/<class>/<spec>/<slug>/. nil when the listing is
-- for another game or does not say where it goes. Every segment is checked
-- against [a-z0-9_] / [a-z0-9-] because the values come from the server.
--
-- It is a MEMORY PREFIX now, not a disk folder (2026-11-12, see
-- docs/superpowers/specs/2026-11-12-marketplace-memory-delivery-design.md): the
-- bundle is merged into AA.Delivery.files under this key and never written to
-- disk. RELATIVE, with a trailing slash, because Delivery.files keys are
-- relative -- AA.ReadSource / AA.ListSource strip AA.ROOT from the path the
-- Rotations tab and the engine bridge ask for (both build
-- AA.ROOT .. "aa/rotations/..."), so "aa/rotations/advanced/..." is exactly
-- what they look up. The trailing slash is also the AA.MemorySource:Unload owner key,
-- so "mage/frost/x/" can never claim the keys of a sibling "mage/frost/x2/".
-- Forever has no specs: its listings name spec slot "leveling", the same
-- folder its bundles always lived in.
local function rotationPrefix(s)
    local F = AA.Flavour
    local current = (F and F.Get and F:Get()) or "retail"
    local ok = false
    if type(s.flavours) == "table" then
        for _, f in ipairs(s.flavours) do
            if f == current then ok = true end
        end
    end
    if not ok then return nil end
    local cls, spec = s.wowClass, s.wowSpec
    if type(cls) ~= "string" or not cls:match("^[a-z0-9_]+$") then return nil end
    if type(spec) ~= "string" or not spec:match("^[a-z0-9_]+$") then return nil end
    return "aa/rotations/advanced/" .. cls .. "/" .. spec .. "/" .. tostring(s.slug):lower() .. "/"
end

-- === WHO OWNS WHAT, AFTER 2026-08-01 =====================================
--
-- Ownership is no longer a slug in AA.Config. It is market.json, sitting in the
-- folder beside the file it describes -- see aa/systems/script_install.lua for
-- the whole rationale. THE RULE: the marketplace only ever writes inside
-- aa/scripts/<slug>/, and only ever into a directory whose market.json claims
-- it (source = "marketplace" AND the recorded slug still matches the directory
-- name). It never writes a top-level .lua at all, so a hand-authored
-- aa/scripts/fishing.lua and an entitlement for "fishing" are two different
-- filesystem names -- two rows, both present, neither destroyed. The collision
-- is not adjudicated any more; it cannot happen.
--
-- ownedSet() below survives ONLY as the legacy migration input. It is read once
-- per entitled slug, by migrateFlat(), to answer "did an older build write this
-- flat aa/scripts/<slug>.lua?" -- and it is never written again. Left in place
-- rather than deleted: it costs a few bytes, and a rollback to the previous
-- build still finds its ownership set, where clearing it would make that
-- rollback overwrite things.
local function ownedSet()
    local set = AA.Config:Get(OWNED_KEY)
    if type(set) ~= "table" then return {} end
    return set
end

local function legacyOwned(slug)
    return ownedSet()[slug] == true
end

-- Point the per-character prefs at a script's NEW id after a migration moved it
-- from aa/scripts/<slug>.lua to aa/scripts/<slug>/. Without this the user's
-- star silently stops pointing at anything and their script stops auto-loading
-- on login, with nothing on screen to explain why. Goes through ScriptPrefs
-- rather than AA.Config so the ids stay opaque to everything but that file.
local function repointPrefs(oldId, newId)
    local P = AA.ScriptPrefs
    if not P then return end
    if P:GetAutoload() == oldId then P:SetAutoload(newId) end
    if P:IsFavourite(oldId) then
        P:ToggleFavourite(oldId)
        P:ToggleFavourite(newId)
    end
    if P:IsHidden(oldId) then
        P:SetHidden(oldId, false)
        P:SetHidden(newId, true)
    end
end

-- === MIGRATION of the flat files a previous build already wrote ==========
--
-- aa/scripts/<slug>.lua files written by the shipped build exist on real
-- installs, and there is no hash of them, so we CANNOT tell an untouched cached
-- copy from an edited one by inspection. We can tell by COMPARISON, at the one
-- moment we hold the server's bytes in memory.
--
-- Called immediately after a successful folder install, with the exact content
-- we just wrote. Returns a short user-facing note, or nil for nothing to say.
--
-- NOTHING IS DELETED unless it was proven byte-identical to something we just
-- downloaded. A user who never had a marketplace script sees no migration at
-- all, and a hand-authored file at that name (not in the legacy owned set) is
-- never touched and never even mentioned -- it is simply a second, unrelated
-- script now, which is the entire point of the folder split.
local function migrateFlat(slug, content)
    -- Only the single-file shape can have a flat predecessor: the legacy layout
    -- was one aa/scripts/<slug>.lua, and a multi-file bundle never had one.
    -- Without this the table would fail the `body ~= content` compare below
    -- (string vs table is always unequal) and report "kept your file" about a
    -- file that was never a version of this bundle.
    if type(content) ~= "string" then return nil end

    local flat = SCRIPT_ROOT .. "/" .. slug .. ".lua"
    if not fileExists(flat) then return nil end
    if not legacyOwned(slug) then return nil end

    local body = Install.ReadFile(flat)
    if body ~= content then
        -- Either an older version or an edited file, and we cannot tell which.
        -- Leave it exactly where it is; the user now has two rows and can
        -- delete whichever they do not want.
        return slug .. ": kept your aa/scripts/" .. slug .. ".lua -- marketplace copy installed as " .. slug .. "/"
    end

    -- Provably an unmodified cache of ours.
    pcall(DeleteFile, flat)
    if fileExists(flat) then
        return slug .. ": installed as " .. slug .. "/ (old flat file could not be removed)"
    end
    repointPrefs(slug, slug .. "/")
    return slug .. ": moved into its own folder"
end

-- Fetch one script body (POST /api/marketplace/script, V1's _downloadAndLoad:
-- engine/systems/script_manager.lua:1091-1133). Calls done(ok, contentOrNil,
-- reason) exactly once, on every path -- never throws out to the caller.
-- `reason` is a SHORT, user-facing phrase (not a log line) that the panel puts
-- on its status line, so a skipped item is visible in the UI instead of being a
-- chat warning the user never sees followed by a script that just silently does
-- not appear.
--
-- IT DOES NOT WRITE ANYTHING. Deciding whether we are allowed to write, and
-- then writing, are the caller's job (processSlug / Install.Install below) --
-- which is what lets Refresh decide FIRST and only download when it is
-- actually going to install. An entitled item whose local copy the user has
-- edited never issues a request at all.
--
-- acceptEncrypted is deliberately NOT sent. V1 signals it to opt in to
-- receiving an encrypted AAENC1 frame, decrypted at load time via
-- Host._cryptoKey (engine key) and aacrypto.lua. V2 has neither: the loader
-- pins Host._cryptoKey = nil for exactly this reason (adapters/nilname/
-- _autoazerothV2.lua:566-569) and adapters/HOST-CONTRACT.md documents
-- Host.Utils.AES itself as "Phase 3" -- not present yet. Omitting the field
-- is V1's own documented behaviour for a client without decrypt capability:
-- "old clients omit it -> keep getting plaintext" (V1 script_manager.lua:
-- 1109-1111). Verified live: a request built exactly this way against the
-- real /api/marketplace/script endpoint came back encrypted=false with
-- plaintext content. If the server ever sends encrypted=true anyway (a
-- rollout policy change, not something this client can influence), that is
-- handled below as a normal per-slug failure -- never a fabricated decrypt.
local function fetchBody(token, slug, done)
    local body = json.encode({ sessionToken = token, slug = slug, engineVersion = AA.VERSION })
    http:POST("https://autoazeroth.com/api/marketplace/script", body, function(status, data)
        if status ~= 200 then
            AA.Log:Warn("ScriptManager", "Download failed for %s: status=%s", slug, tostring(status))
            return done(false, nil, slug .. ": download failed (" .. tostring(status) .. ")")
        end

        local okDec, resp = pcall(json.decode, data)
        if not okDec or type(resp) ~= "table" then
            AA.Log:Warn("ScriptManager", "Download for %s returned malformed JSON", slug)
            return done(false, nil, slug .. ": malformed response")
        end
        if resp.ok == false then
            AA.Log:Warn("ScriptManager", "Download rejected for %s: %s", slug, tostring(resp.reason or "unknown"))
            return done(false, nil, slug .. ": rejected (" .. tostring(resp.reason or "unknown") .. ")")
        end
        if resp.encrypted then
            -- V2 ships plaintext only -- see the function comment above. Never
            -- write a framed blob this build cannot decrypt. With folders this
            -- gets slightly better than it was: nothing has been created on
            -- disk at this point, so a failed encrypted install leaves no
            -- directory behind either.
            AA.Log:Warn("ScriptManager", "%s is encrypted and V2 has no decrypt pipeline yet, skipped", slug)
            return done(false, nil, slug .. ": encrypted (not supported yet)")
        end
        -- MULTI-FILE FIRST, single-file as the fallback.
        --
        -- The endpoint now returns `files` (an array of {name, content}) for
        -- every listing, and keeps `content` pointed at the primary file purely
        -- so clients predating this build still work. A V2 rotation is a
        -- engine-compatible bundle -- Frost Mage is 53 files -- so taking `content`
        -- alone would install one file out of fifty-three and produce a
        -- rotation that half-loads.
        --
        -- resp.filename is still IGNORED for path building. Names inside
        -- `files` are validated by Install.Install before anything is created,
        -- because a name with a separator or ".." would escape the item folder.
        if type(resp.files) == "table" and #resp.files > 0 then
            return done(true, resp.files)
        end

        if type(resp.content) ~= "string" or resp.content == "" then
            AA.Log:Warn("ScriptManager", "Download for %s had no content", slug)
            return done(false, nil, slug .. ": empty response")
        end

        done(true, resp.content)
    end)
end

-- Download and install one entitled item, then migrate any flat file it
-- replaces. `backup` is passed only by the Update button: it copies the current
-- entry to <entry>.bak first, so even the one path allowed to replace an edited
-- file destroys nothing.
--
-- done(wasWritten, note) -- `note` is a short user-facing phrase on both the
-- success and the failure path.
local function installOne(token, slug, item, backup, done)
    fetchBody(token, slug, function(ok, content, reason)
        if not ok then return done(false, reason) end
        if backup then
            -- Scripts and plugins only: no item reaching here carries a .dir
            -- (Fetch builds `items` without one and rotations never enter it
            -- since 2026-11-12), so the folder is always aa/scripts/<slug>.
            local dir = SCRIPT_ROOT .. "/" .. slug
            local man = Install.ReadManifest(dir)
            -- BACK UP EVERY FILE ABOUT TO BE OVERWRITTEN, not just the entry.
            --
            -- The panel promises "it writes script.lua.bak first, so even a
            -- mis-click destroys nothing". That held when a listing was one
            -- file. A 53-file rotation backed up ONE and overwrote the other 52
            -- with nothing kept -- the exact opposite of the stated guarantee.
            local backedUp = false
            if type(man) == "table" and type(man.files) == "table" then
                for name in pairs(man.files) do
                    Install.Backup(dir .. "/" .. name)
                    backedUp = true
                end
            end
            -- Fall back to the entry for a manifest written before man.files
            -- recorded the whole set, so an old install is still protected.
            if not backedUp then
                Install.Backup(dir .. "/" .. Install.EntryName(man))
            end
        end
        local okI, why = Install.Install(slug, content, item)
        if not okI then
            AA.Log:Warn("ScriptManager", "Install failed for %s: %s", slug, tostring(why))
            return done(false, why)
        end
        return done(true, migrateFlat(slug, content))
    end)
end

-- Pull the caller's entitled scripts from the marketplace and cache each to
-- disk under SCRIPT_ROOT, so Discover() picks them up like any local file --
-- a downloaded script and a hand-authored one are the same thing afterwards.
--
-- Two-phase, matching V1: my-scripts returns metadata only (slug, title,
-- version, category, mode -- no body), so each entitled script's actual
-- source is pulled with a second, per-slug call to /api/marketplace/script
-- (V1's _downloadAndLoad). This was verified against the live service after
-- round 1 wrongly assumed my-scripts itself carried the source.
--
-- The N per-slug downloads run SEQUENTIALLY, one in flight at a time (same
-- shape as aa/dep/resource.lua's downloadNext() chain), not N-at-once: a
-- Refresh click already means N HTTP calls, and bursting all of them
-- simultaneously has no benefit here (nothing in the UI is waiting on any one
-- slug before another) while adding avoidable load on the marketplace. There
-- is no separate cap on N -- sequencing already bounds concurrency to 1, so a
-- large entitlement list just takes longer, it does not pile up outstanding
-- requests.
--
-- callback(ok, countOrErr, skipped, upToDate, notes) keeps the meaning of the
-- first three unchanged: `ok` answers "did the fetch operation itself run"
-- (false for auth/network/shape failures on the LISTING call -- the fetch never
-- even reached the point of knowing which scripts to try -- and for a fetch
-- that STALLED and never completed at all, see the watchdog below);
-- `countOrErr` is the number of scripts INSTALLED once ok is true, INCLUDING
-- when some slugs failed and others succeeded -- a partial result is not the
-- same failure class as "the fetch could not run", so it does not flip `ok` to
-- false; `skipped` is an array of short user-facing "<slug>: <reason>" strings
-- for every entitled item that did NOT end up on disk, because a chat Warn was
-- previously the ONLY trace of a skip and from the panel a skipped item was
-- indistinguishable from one that never existed.
--
-- Two values are new, both because "downloaded 0" is now the HEALTHY steady
-- state and would otherwise read as a failure:
--   `upToDate` -- items already installed at the server's version, for which NO
--                 REQUEST WAS ISSUED AT ALL. We already have the file.
--   `notes`    -- short user-facing phrases for things that happened and were
--                 not skips (a flat file migrated into its folder).
--
-- A failed fetch (whole-fetch OR any individual slug) leaves previously
-- installed scripts usable and SAYS SO. WHAT IS GUARANTEED, precisely: nothing
-- here ever DELETES a file except a flat aa/scripts/<slug>.lua proven byte-
-- identical to bytes we just downloaded (migrateFlat), and nothing here ever
-- OVERWRITES a file outside a folder whose own market.json claims it -- so
-- neither a fetch that returns fewer scripts than are installed, nor one that
-- fails partway through, nor an entitlement sharing a name with a hand-authored
-- script, can make an existing script disappear. Our own unedited copies ARE
-- overwritten when the server has a newer version; that is what keeps them up
-- to date, and an EDITED copy is never overwritten by a Refresh at all.
function Manager:Fetch(callback)
    callback = callback or function() end
    if not (http and json) then return callback(false, "no http") end

    local token = AA.Auth and AA.Auth.GetSessionToken and AA.Auth:GetSessionToken()
    if not token or token == "" then return callback(false, "not authenticated") end

    if self._fetching then return callback(false, "already fetching") end
    self._fetching = true
    -- A Fetch that is NOT the auto-fetch's own (a panel Refresh) takes over:
    -- any pending listing retry is dropped, so the user's click and a timer
    -- never both hit the site, and the click's outcome is the one that counts.
    -- After the "already fetching" refusal on purpose: a click that started
    -- nothing must not cancel the retry chain that is still the only one running.
    if not self._autoListing then self:_cancelListingRetry() end

    -- === STALL WATCHDOG =================================================
    --
    -- self._fetching was previously cleared ONLY inside the HTTP response
    -- callbacks, and the sequential download chain only advances from
    -- downloadOne's done(). A host that drops a single callback therefore
    -- wedged the flag true for the rest of the session: every later Refresh
    -- returned "already fetching" and the button stayed on "...".
    --
    -- This is a STALL detector, not a total-time cap: a large entitlement list
    -- is downloaded one at a time and can legitimately run for minutes, so a
    -- flat 30s deadline would abort healthy fetches. Progress (the listing
    -- response, and each per-slug done()) pushes the deadline out; 30s with no
    -- progress at all means a callback was dropped.
    --
    -- GENERATION-COUNTED so a late watchdog can never clear a LATER fetch's
    -- flag: `finished` makes this attempt's completion single-shot, and the gen
    -- check means even a resurrected closure only ever touches its own fetch.
    -- COUNTED IN TICKS, NOT WALL CLOCK. This used to compare GetTime()
    -- readings through a helper that returned 0 when GetTime threw -- so a
    -- broken clock made the elapsed comparison permanently 0, which DISABLED
    -- the watchdog rather than tripping it. A detector that fails open is worse than
    -- none, because the flag it exists to release is the one that wedges every
    -- later Refresh. C_Timer.After is already the thing driving the check, so
    -- counting its own ticks needs no clock at all and cannot fail that way.
    local STALL_TICKS = 6            -- 6 x 5s = 30s with no progress at all
    self._fetchGen = (self._fetchGen or 0) + 1
    local gen = self._fetchGen
    local finished = false
    local idleTicks = 0

    local function finish(ok, countOrErr, skipped, upToDate, notes)
        if finished then return end
        finished = true
        if self._fetchGen == gen then self._fetching = false end
        return callback(ok, countOrErr, skipped, upToDate, notes)
    end

    local function watch()
        C_Timer.After(5, function()
            if finished then return end
            idleTicks = idleTicks + 1
            if idleTicks >= STALL_TICKS then
                AA.Log:Warn("ScriptManager",
                    "Fetch stalled (no response for ~%ds), giving up (cached scripts kept)",
                    STALL_TICKS * 5)
                finish(false, "timed out")
            else
                watch()
            end
        end)
    end
    watch()

    local listBody = json.encode({ sessionToken = token })
    http:POST("https://autoazeroth.com/api/marketplace/my-scripts", listBody, function(status, data)
        idleTicks = 0
        if status ~= 200 then
            AA.Log:Warn("ScriptManager", "Fetch failed: status=%s (cached scripts kept)",
                tostring(status))
            return finish(false, "status " .. tostring(status))
        end

        local okDec, resp = pcall(json.decode, data)
        if not okDec or type(resp) ~= "table" or type(resp.scripts) ~= "table" then
            AA.Log:Warn("ScriptManager", "Fetch returned malformed JSON (cached scripts kept)")
            return finish(false, "bad json")
        end

        -- ipairs, not #: resp.scripts is JSON-decoded, and # on a table with
        -- a hole (e.g. from a JSON null) is undefined in Lua 5.1 -- it could
        -- silently truncate the batch. V1 uses ipairs here too.
        --
        -- SLUGS ARE LOWERCASED before they become a directory name. Windows
        -- filesystems are case-insensitive and the API is not, so "MyScript"
        -- and "myscript" would otherwise be one folder claimed by two different
        -- entitlements -- and market.json's slug check would then declare that
        -- folder foreign to both. isSafeSlug runs on the ORIGINAL, and
        -- ^[%w_%-]+$ is closed under lowercasing, so the guard still holds.
        local items, seen = {}, {}
        -- Rebuilt from THIS listing every time, so a rotation that lapsed or was
        -- pulled stops being offered. A copy already LOADED into memory is left
        -- running until it is released (UnloadRotation) or the next /reload --
        -- yanking the rotation out from under a fight on a listing refresh is
        -- not this function's call to make.
        local available = {}
        -- slug -> seller name, for every row the site credits. The site sends
        -- a name only for a COMMUNITY seller (null for our own listings), so a
        -- present value always beats whatever the file says about itself --
        -- a community upload made from our template still says "AA" inside.
        local authors = {}
        for _, s in ipairs(resp.scripts) do
            if type(s) == "table" and type(s.slug) == "string"
                    and type(s.author) == "string" and s.author ~= "" then
                authors[s.slug:lower()] = s.author
            end
            if type(s) == "table" then
                if not isSafeSlug(s.slug) then
                    AA.Log:Warn("ScriptManager", "Fetch: rejected unsafe slug %s", tostring(s.slug))
                elseif s.engine == true then
                    -- Delivered INSIDE the engine bundle (site marks the row).
                    -- Never downloaded here; still SEEN, so a stale marketplace
                    -- copy of it is not flagged as lapsed.
                    seen[tostring(s.slug):lower()] = true
                elseif isRotationCategory(s.category) and s.type ~= "plugin" then
                    -- A community rotation (builder or hand-written) is RECORDED
                    -- AS AVAILABLE ONLY. No download and no WriteFile here: a
                    -- rotation's source must never sit on disk readable (any
                    -- buyer could copy a paid rotation out of the folder), so
                    -- its code is fetched when it is used, by LoadRotation, and
                    -- lands in memory. Only for this game, and only when the
                    -- listing names a class and spec.
                    local prefix = rotationPrefix(s)
                    if prefix then
                        local slug = tostring(s.slug):lower()
                        if not seen[slug] then
                            seen[slug] = true
                            available[slug] = {
                                slug = slug, name = s.title or s.name, version = s.version,
                                author = s.author, description = s.description, icon = s.icon,
                                category = s.category, wowClass = s.wowClass, wowSpec = s.wowSpec,
                                prefix = prefix,
                            }
                        end
                    end
                else
                    local slug = tostring(s.slug):lower()
                    if seen[slug] then
                        AA.Log:Warn("ScriptManager",
                            "Fetch: two entitlements share the folder name %s, using the first", slug)
                    else
                        seen[slug] = true
                        items[#items + 1] = {
                            slug = slug, name = s.title or s.name, version = s.version,
                            author = s.author, description = s.description, icon = s.icon,
                            -- The site's listing TYPE says plugin; its category is
                            -- only a topic. Discover() reads "plugin" from here.
                            category = (s.type == "plugin") and "plugin" or s.category,
                        }
                    end
                end
            end
        end
        self._rotAvailable = available
        self._listingAuthors = authors
        -- The LISTING succeeded (whatever the downloads after it do). Counted,
        -- so AutoFetchListing can tell "the listing failed" from "a later
        -- download stalled" -- both reach its callback as a failure.
        self._listingOk = true
        self._listingOkCount = (self._listingOkCount or 0) + 1
        -- One-time: remove plaintext copies an older build wrote to disk for
        -- exactly these entitled slugs (guarded by a config flag inside).
        -- Here, not at load, because "entitled" is only known once a listing
        -- has succeeded. pcall: cleanup must never fail a Refresh.
        pcall(function()
            local entitled = {}
            for slug in pairs(available) do entitled[slug] = true end
            Install.MigrateRotationDisk(entitled)
        end)
        -- The Rotations tab lists these and RotationPrefs may be waiting on one
        -- (a starred marketplace rotation after /reload). Inline rather than the
        -- rotationsChanged() helper, which is declared further down.
        pcall(function() AA.Events:Fire("MARKET_ROTATIONS_CHANGED") end)

        -- An installed marketplace item that is no longer in the listing
        -- (lapsed, pulled, refunded) is FLAGGED ON ITS ROW AND OTHERWISE LEFT
        -- COMPLETELY ALONE. Default taken 2026-08-01: deleting a user's disk
        -- contents on a server response is the one action here that is not
        -- recoverable, and nothing else in this system does it. Only computed
        -- when the listing actually succeeded, so an offline Refresh can never
        -- flag anything.
        self._flags = {}
        self._noted = {}
        local installed = self:Discover()
        for i = 1, #installed do
            local e = installed[i]
            if e.owner == "marketplace" and e.mpSlug and not seen[e.mpSlug] then
                self._flags[e.slug] = { orphan = true }
            end
        end

        if #items == 0 then
            AA.Log:Info("ScriptManager", "Fetched 0 script(s).")
            AA.Events:Fire("SCRIPT_LIST_CHANGED")
            return finish(true, 0, {}, 0, {})
        end

        local idx, written, skipped, upToDate, notes = 1, 0, {}, 0, {}

        -- DECIDE FIRST, DOWNLOAD ONLY IF WE ARE GOING TO WRITE. Calls
        -- done(wasWritten, note, wasUpToDate) exactly once on every path.
        --
        --   | on disk           | server version | what happens                |
        --   | no folder         | any            | install                     |
        --   | not ours          | any            | never touched, reported     |
        --   | state=installing  | any            | ours + incomplete: finish it|
        --   | matches manifest  | same           | nothing, no request at all  |
        --   | matches manifest  | newer          | install (refresh our cache) |
        --   | DIFFERS           | same           | kept, row flagged `edited`  |
        --   | DIFFERS           | newer          | kept, row offers **Update** |
        --
        -- The last two are the whole point: a local edit is never discarded by
        -- a Refresh, and the fact that an update exists is visible on the row
        -- rather than invisible. The Update button is the only path that can
        -- replace an edited file, and it writes a .bak first.
        local function processSlug(item, done)
            local slug = item.slug
            local id = slug .. "/"
            local dir = SCRIPT_ROOT .. "/" .. slug   -- never a rotation; see installOne
            self._flags[id] = nil

            if not dirExists(dir) then
                return installOne(token, slug, item, false, done)
            end

            local man = Install.ReadManifest(dir)
            local claim = Install.Claim(man, slug)
            if not claim then
                return done(false, slug .. ": your own aa/scripts/" .. slug .. "/ -- not overwritten")
            end
            if claim == "installing" then
                -- We wrote the manifest and then did not finish. Ours and
                -- incomplete: safe to complete with no user decision.
                return installOne(token, slug, item, false, done)
            end

            local sv = tostring(item.version or "")
            local lv = tostring(man.version or "")
            local newer = (sv ~= "" and sv ~= lv)

            if Install.Compare(dir, man) == "match" then
                if not newer then return done(false, nil, true) end
                return installOne(token, slug, item, false, done)
            end

            -- Differs from what we wrote. NEVER overwritten by a Refresh, and
            -- no request is issued for it at all.
            if newer then
                self._flags[id] = { edited = true, update = sv, slug = slug, item = item }
                return done(false, slug .. ": edited, update available (" .. sv .. ")")
            end
            self._flags[id] = { edited = true, slug = slug, item = item }
            return done(false, slug .. ": your local edits kept")
        end

        local function step()
            if finished then return end   -- watchdog already gave up
            if idx > #items then
                AA.Log:Info("ScriptManager", "Fetched %d script(s), %d up to date, %d skipped.",
                    written, upToDate, #skipped)
                AA.Events:Fire("SCRIPT_LIST_CHANGED")
                return finish(true, written, skipped, upToDate, notes)
            end
            local item = items[idx]
            idx = idx + 1
            processSlug(item, function(wasWritten, note, wasUpToDate)
                idleTicks = 0
                if wasWritten then
                    written = written + 1
                    if note then notes[#notes + 1] = note end
                elseif wasUpToDate then
                    upToDate = upToDate + 1
                elseif note then
                    skipped[#skipped + 1] = note
                end
                -- The watchdog can give up while this download is still in
                -- flight, and the bytes still land afterwards. step() would
                -- return at its `finished` guard without announcing them, so
                -- the new script sat on disk invisible until the next Refresh.
                -- Announce it and stop -- do NOT resume the chain, because
                -- giving up is meant to be final.
                if finished then
                    if wasWritten then AA.Events:Fire("SCRIPT_LIST_CHANGED") end
                    return
                end
                step()
            end)
        end
        step()
    end)
end

-- === THE UPDATE BUTTON ===================================================
--
-- The ONLY path that may replace a marketplace file the user has edited, and
-- it still destroys nothing: the current entry is copied to <entry>.bak before
-- the new body is written, overwriting any previous backup. The worst case for
-- someone who clicks it by accident is one file to rename back by hand.
--
-- Only ever reachable from a row the last Refresh flagged with a pending
-- update, so the slug and the listing metadata both come from that Refresh
-- rather than from anything typed or guessed here.
function Manager:UpdateOne(id, done)
    done = done or function() end
    if not (http and json) then return done(false, "no http") end
    local flags = self._flags[id]
    if not (flags and flags.update and flags.slug) then
        return done(false, "no pending update")
    end
    if self._updating then return done(false, "already updating") end

    local token = AA.Auth and AA.Auth.GetSessionToken and AA.Auth:GetSessionToken()
    if not token or token == "" then return done(false, "not authenticated") end

    self._updating = true
    installOne(token, flags.slug, flags.item, true, function(ok, note)
        self._updating = false
        if ok then
            self._flags[id] = nil
            AA.Events:Fire("SCRIPT_LIST_CHANGED")
            return done(true, flags.slug .. ": updated to " .. tostring(flags.update)
                .. " (previous copy kept as script.lua.bak)")
        end
        return done(false, note or (flags.slug .. ": update failed"))
    end)
end

-- === LISTING RETRY (the once-per-session auto-fetch) =====================
--
-- WHY: a marketplace rotation is no longer on disk, so the my-scripts listing
-- is the only way one reaches this session -- and after /reload _rotAvailable
-- starts empty. The auto-fetch runs ONCE, ~20s after login; a 429/5xx, a
-- malformed answer or a stall at that moment used to leave a starred community
-- rotation held forever (RotationPrefs waits on MARKET_ROTATIONS_CHANGED), no
-- rows in the Rotations tab, and nothing telling the user. Before memory
-- delivery the disk copy loaded regardless, so this is a regression to close.
--
-- So a FAILED LISTING is retried, at most three more times (5s, 15s, 45s),
-- and only while it still matters: a starred marketplace rotation is held, or
-- no listing has succeeded at all this session. Four requests in ~65s is far
-- under the site's 30/minute per-token limit on the marketplace routes. The
-- chain stops on the first listing that succeeds, and a panel Refresh cancels
-- it (Fetch calls _cancelListingRetry) -- the user's click supersedes a timer.
--
-- While a star is held and the listing is unavailable the user is told ONCE
-- per session (one Warn, one toast). Fetch's own per-attempt Warn lines stay;
-- this is the one line that says what it MEANS for them. No success toast:
-- the auto-load toast for the starred rotation already says it worked.
Manager.LISTING_RETRY_DELAYS = { 5, 15, 45 }
Manager._listingRetryGen = 0

-- Only a listing that failed to ARRIVE is worth asking again. "not
-- authenticated", "no http" and "already fetching" are not: a retry cannot
-- fix the first two, and the third means another fetch is running already.
local function listingRetryable(why)
    why = tostring(why)
    return why == "bad json" or why == "timed out" or why:find("^status ") ~= nil
end

-- Is RotationPrefs holding a starred marketplace rotation for the listing?
-- Unreadable is not "no" in spirit, but here the cost of guessing "no" is
-- only a missing toast (the retry still runs while no listing has succeeded).
function Manager:_marketStarHeld()
    local P = AA.RotationPrefs
    local ok, held = pcall(function() return P and P.HoldsMarketStar and P:HoldsMarketStar() end)
    return ok and held == true
end

-- Drop any pending retry. Generation-counted, like Fetch: a timer that was
-- already queued sees a newer generation and does nothing when it fires.
function Manager:_cancelListingRetry()
    self._listingRetryGen = (self._listingRetryGen or 0) + 1
    self._listingRetryPending = nil
end

-- The auto-fetch, with the bounded retry above. `attempt` is 0 for the first
-- call (Init), 1..#LISTING_RETRY_DELAYS for the retries.
function Manager:AutoFetchListing(attempt)
    attempt = attempt or 0
    local gen = self._listingRetryGen or 0
    local before = self._listingOkCount or 0
    -- Marks this Fetch as ours, so it does not cancel its own chain. Fetch
    -- reads it synchronously at its start, before this call returns.
    self._autoListing = true
    local okCall, err = pcall(function()
        self:Fetch(function(ok, why) self:_afterAutoListing(gen, attempt, before, ok, why) end)
    end)
    self._autoListing = false
    if not okCall then
        AA.Log:Warn("ScriptManager", "listing auto-fetch raised: %s", tostring(err))
    end
end

function Manager:_afterAutoListing(gen, attempt, before, ok, why)
    if gen ~= (self._listingRetryGen or 0) then return end   -- a Refresh took over
    self._listingRetryPending = nil
    -- A timeout AFTER the listing landed (a download stalled) reports as a
    -- failure too, but the listing -- the part rotations need -- is in.
    if ok or (self._listingOkCount or 0) > before then return end
    if not listingRetryable(why) then return end

    local held = self:_marketStarHeld()
    if held and not self._listingWarned then
        self._listingWarned = true
        local msg = "Marketplace rotations unavailable (retrying); your starred rotation will load when it comes back"
        AA.Log:Warn("ScriptManager", "%s (listing: %s)", msg, tostring(why))
        if AA.Toast then AA.Toast(msg, "warning", "script") end
    end
    if not (held or not self._listingOk) then return end   -- no longer relevant

    local delays = self.LISTING_RETRY_DELAYS
    if attempt >= #delays then
        AA.Log:Info("ScriptManager", "marketplace listing still unavailable after %d retries; "
            .. "Refresh in the Rotations tab tries again", #delays)
        return
    end
    if not (C_Timer and C_Timer.After) then return end
    local nextAttempt = attempt + 1
    self._listingRetryPending = nextAttempt
    C_Timer.After(delays[nextAttempt], function()
        if gen ~= (Manager._listingRetryGen or 0) then return end
        if Manager._listingRetryPending ~= nextAttempt then return end
        Manager._listingRetryPending = nil
        -- A late listing (one that answered after its own watchdog gave up)
        -- may have landed meanwhile: then there is nothing left to retry.
        if (Manager._listingOkCount or 0) > before then return end
        pcall(function() Manager:AutoFetchListing(nextAttempt) end)
    end)
end

-- === MARKETPLACE ROTATIONS, IN MEMORY ====================================
--
-- A marketplace rotation is never installed to disk (see rotationPrefix). Fetch
-- records what the account may use; LoadRotation pulls one listing's bundle and
-- merges it into AA.Delivery.files; UnloadRotation takes exactly those keys back
-- out so memory is bounded by what is in use, not by what was ever bought.
--
-- Nothing else has to change to SEE it: the Rotations tab (rotations.lua
-- bundleFiles/subBundles/bundleManifest) and the engine bridge's LoadRotation
-- already enumerate and read through AA.ListSource / AA.ReadSource /
-- AA.SourceIsDir, which serve Delivery.files when Delivery.state is "ready".
--
-- TRANSPORT IS RETAIL'S, deliberately (owner, 2026-11-12: "match what retail
-- does"): fetchBody sends no acceptEncrypted, the site answers plaintext over
-- TLS, and an encrypted=true answer is refused by fetchBody exactly as it
-- always was -- nothing merged, a clear reason back.

Manager._rotAvailable = {}   -- slug -> listing entry (with .prefix), from the last Fetch
Manager._rotLoaded = {}      -- slug -> prefix currently merged into Delivery.files
Manager._rotPending = {}     -- slug -> the generation of the download in flight
Manager._rotGen = {}         -- slug -> generation; bumped by every load start and unload

-- How long one rotation download may stay unanswered before it is given up on.
-- Same reason as Fetch's stall watchdog: _rotPending was cleared ONLY inside the
-- HTTP callback, so a host that dropped one callback left that slug answering
-- "already loading" for the rest of the session, and the selection flow above
-- it (rotation_prefs.lua) ignoring every later switch. One request, so one
-- deadline rather than Fetch's progress-reset ticks; C_Timer.After is the
-- clock, so a broken GetTime cannot disable it either.
Manager.ROTATION_LOAD_TIMEOUT = 30

-- Fired whenever what a marketplace rotation looks like from outside changed:
-- the listing (Fetch), a bundle merged in, or one taken out. The Rotations tab
-- drops its rotation.json cache on it and RotationPrefs retries a starred
-- marketplace rotation on it. Never fires from inside a pcall'd caller's error.
local function rotationsChanged()
    if AA.Events and AA.Events.Fire then
        pcall(function() AA.Events:Fire("MARKET_ROTATIONS_CHANGED") end)
    end
end

-- What the last successful Fetch said this account may load, for this game.
-- slug -> { slug, name, version, author, description, icon, category,
-- wowClass, wowSpec, prefix }. Metadata only; no code has been fetched.
-- A COPY, entries included: callers (the panel, RotationPrefs) read it to build
-- rows, and a caller that edited the table it was handed would otherwise be
-- editing what LoadRotation trusts for the merge prefix.
function Manager:GetAvailableRotations()
    local out = {}
    for slug, item in pairs(self._rotAvailable or {}) do
        local copy = {}
        for k, v in pairs(item) do copy[k] = v end
        out[slug] = copy
    end
    return out
end

-- Which marketplace listing owns this memory prefix
-- ("aa/rotations/advanced/<class>/<spec>/<slug>/"), or nil for a rotation that
-- is not a marketplace one (vendored, engine-delivered, hand-authored). Asks the
-- LOADED set as well as the listing, because a Fetch rebuilds the listing and a
-- rotation that lapsed from it can still be loaded -- and still has keys in
-- memory that its release must give back.
function Manager:MarketSlugFor(prefix)
    if type(prefix) ~= "string" then return nil end
    prefix = prefix:lower()
    local slug = prefix:match("([^/]+)/$")
    if not slug then return nil end
    local item = self._rotAvailable[slug]
    if item and item.prefix == prefix then return slug end
    if self._rotLoaded[slug] == prefix then return slug end
    return nil
end

-- The seller the site credits for the marketplace rotation at this memory
-- prefix, or nil (not a marketplace rotation, or one of our own listings).
function Manager:MarketAuthorFor(prefix)
    local slug = self:MarketSlugFor(prefix)
    return slug and self._listingAuthors and self._listingAuthors[slug] or nil
end

-- The MemorySource is asked too, not just our own table: if the loader replaced
-- Delivery.files wholesale (an engine re-fetch), the keys we merged are gone and
-- "loaded" must stop saying otherwise.
function Manager:IsRotationLoaded(slug)
    local prefix = self._rotLoaded[tostring(slug or ""):lower()]
    if not prefix then return false end
    local S = AA.MemorySource
    return (S and S:Owns(prefix)) and true or false
end

-- The store is AA.MemorySource (aa/systems/memory_source.lua), which is
-- BUNDLE-side on purpose: anything in aa/core/engine_delivery.lua is in
-- pack_engine.LOADER_SET and frozen into whatever loader the customer installed.
-- Asked for at call time, and only handed out when Delivery is READY (the one
-- state in which AA.ReadSource / AA.ListSource serve Delivery.files) -- a merge
-- at any other moment would report success for a rotation nothing can read.
-- Otherwise nil plus the user-facing reason, and NEVER a fall back to disk,
-- which is the one outcome this path exists to rule out.
local function memoryStore(slug)
    local S = AA.MemorySource
    if type(S) ~= "table" then
        return nil, slug .. ": no in-memory store on this install"
    end
    local status = S:Status()
    if status == "loading" then
        return nil, slug .. ": engine still loading, try again"
    end
    if status ~= "ready" or not S:Available() then
        -- A dev install (rotations read from disk) or a failed delivery.
        -- Marketplace rotations are verified on a delivered install instead.
        return nil, slug .. ": no in-memory store on this install"
    end
    return S
end

-- The same filename rules Install.Install enforces before it creates anything,
-- for the same reason: a server-supplied name with a separator or ".." would
-- become a key OUTSIDE this listing's prefix -- in memory that means shadowing
-- another bundle's file (or an engine module) instead of escaping a folder, but
-- it is the same boundary. Checked up front so a bad bundle merges nothing.
-- (Reserved device names and market.json do not apply: nothing touches disk.)
local function memoryFiles(slug, prefix, content)
    local list
    if type(content) == "table" then
        list = content
        if #list == 0 then return nil, slug .. ": empty bundle" end
    elseif type(content) == "string" and content ~= "" then
        list = { { name = Install.DEFAULT_ENTRY, content = content } }
    else
        return nil, slug .. ": empty response"
    end
    local out, seenNames = {}, {}
    for i = 1, #list do
        local f = list[i]
        if type(f) ~= "table" or type(f.name) ~= "string" or f.name == ""
            or type(f.content) ~= "string" then
            return nil, slug .. ": malformed file entry"
        end
        if f.name:find("[/\\]") or f.name:find("%.%.") then
            return nil, slug .. ": unsafe filename in bundle"
        end
        local bare = f.name:lower()
        if seenNames[bare] then return nil, slug .. ": duplicate filename in bundle" end
        seenNames[bare] = true
        out[prefix .. f.name] = f.content
    end
    return out
end

-- Fetch one available rotation's bundle and merge it into memory.
-- done(ok, why) exactly once; `why` is a short user-facing phrase on failure.
--
-- A RE-load of something already loaded (repo push + /reload, or a deliberate
-- refresh) REPLACES it: the old keys go immediately before the new ones merge,
-- in the same tick, so a file dropped from the bundle does not linger. A FAILED
-- re-load touches nothing -- the previous copy keeps running (spec: never run
-- with none).
--
-- One download per slug at a time: a second call while one is in flight is
-- refused rather than queued, so two responses can never race to merge.
--
-- GENERATION-COUNTED, like Fetch. Each load takes a new generation for its
-- slug and UnloadRotation takes another, so a response that lands after the
-- rotation was released (or after the watchdog gave up on it) sees a stale
-- generation and merges nothing. Without it a release during the download was
-- undone by the download: the bundle merged anyway and sat in memory, loaded,
-- after the user had let it go.
function Manager:LoadRotation(slug, done)
    local userDone = done or function() end
    local finished = false
    -- Exactly once, whichever of the response, the watchdog or a refusal
    -- gets there first.
    done = function(ok, why)
        if finished then return end
        finished = true
        return userDone(ok, why)
    end
    slug = tostring(slug or ""):lower()
    local item = self._rotAvailable[slug]
    if not item then return done(false, slug .. ": not available to this account") end
    if not (http and json) then return done(false, "no http") end
    local okStore, whyStore = memoryStore(slug)
    if not okStore then
        AA.Log:Warn("ScriptManager", "Rotation not loaded: %s", whyStore)
        return done(false, whyStore)
    end
    local token = AA.Auth and AA.Auth.GetSessionToken and AA.Auth:GetSessionToken()
    if not token or token == "" then return done(false, "not authenticated") end
    if self._rotPending[slug] then return done(false, slug .. ": already loading") end

    local gen = (self._rotGen[slug] or 0) + 1
    self._rotGen[slug] = gen
    self._rotPending[slug] = gen
    if C_Timer and C_Timer.After then
        C_Timer.After(self.ROTATION_LOAD_TIMEOUT, function()
            if finished or self._rotGen[slug] ~= gen then return end
            -- Giving up is final: the generation moves on, so the late
            -- response (if one ever comes) is discarded rather than merged
            -- behind the caller's back after it was told "failed".
            self._rotGen[slug] = gen + 1
            if self._rotPending[slug] == gen then self._rotPending[slug] = nil end
            AA.Log:Warn("ScriptManager", "Rotation %s: no response for %ds, giving up",
                slug, self.ROTATION_LOAD_TIMEOUT)
            done(false, slug .. ": timed out")
        end)
    end
    fetchBody(token, slug, function(ok, content, reason)
        if self._rotPending[slug] == gen then self._rotPending[slug] = nil end
        if self._rotGen[slug] ~= gen then
            -- Released (UnloadRotation) or timed out while in flight.
            AA.Log:Debug("ScriptManager", "Rotation %s: late response discarded", slug)
            return done(false, slug .. ": released while loading")
        end
        if not ok then return done(false, reason) end
        local files, why = memoryFiles(slug, item.prefix, content)
        if not files then
            AA.Log:Warn("ScriptManager", "Rotation %s refused: %s", slug, tostring(why))
            return done(false, why)
        end
        -- Re-checked: the store was ready when the request went out, but this
        -- callback runs later (an engine re-fetch may have started since) and
        -- must not assume it still is.
        local S, whyNow = memoryStore(slug)
        if not S then return done(false, whyNow) end
        if self._rotLoaded[slug] then S:Unload(self._rotLoaded[slug]) end
        S:MergeFiles(item.prefix, files)
        self._rotLoaded[slug] = item.prefix
        AA.Log:Debug("ScriptManager", "Rotation %s loaded into memory", slug)
        rotationsChanged()
        return done(true)
    end)
end

-- Release a loaded rotation's source from memory. Returns how many keys were
-- removed (0 when it was not loaded). Only the SOURCE: whatever the running
-- rotation registered is the engine bridge's to tear down (Bridge:UnloadRotation),
-- and the caller does that first.
--
-- A download still IN FLIGHT for this slug is cancelled too, whether or not an
-- older copy is loaded: the generation moves on, so its response is discarded,
-- and the slug is free to be loaded again straight away.
function Manager:UnloadRotation(slug)
    slug = tostring(slug or ""):lower()
    self._rotGen[slug] = (self._rotGen[slug] or 0) + 1
    self._rotPending[slug] = nil
    local prefix = self._rotLoaded[slug]
    if not prefix then return 0 end
    self._rotLoaded[slug] = nil
    -- NOT gated on ready, unlike a load: removing is always safe, and if the
    -- loader replaced Delivery.files meanwhile the store's refcount has already
    -- reset, so this deletes nothing that is not ours and returns 0.
    local S = AA.MemorySource
    if type(S) ~= "table" then return 0 end
    local n = S:Unload(prefix)
    rotationsChanged()
    return n
end

AA.ScriptManager = Manager
return Manager
