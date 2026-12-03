-- PORTED TO AA -- aa/ported/utils/config.lua
-- Engine port, 2026-08-04 (owner directive: port the whole engine into AA).
--
-- Was aa/utils/config.lua.
--
-- The second vararg is the engine table. Keep its public fields compatible
-- with existing rotations.
--
-- Still loaded by aa/core/engine_host.lua at the SAME position in the load order,
-- with the same environment (LNENV) and the same varargs (Host, LN). Moving when
-- a module runs is how the id_* port broke 42 modules; only the path moved here.

local unlocker, AA = ...

local FileExists = AA.FileExists
local ReadFile = AA.ReadFile
local WriteFile = AA.WriteFile
local DirectoryExists = AA.DirectoryExists
local CreateDirectory = AA.CreateDirectory

local ENCRYPT = true

local CONFIG_DIR = AA.__unlocker == "noname" and "/configs" or "configs"
-- configs/ sits above the flavour trees, so one file would be shared by retail
-- and classic. Give each flavour its own configuration file.
-- Same rule as aa/core/flavour.lua: retail is 9+.
local function engineConfigName()
    local major = tonumber(tostring(GetBuildInfo and (GetBuildInfo()) or ""):match("^(%d+)"))
    if major and major < 9 then
        return "autoazeroth-engine-classic.json"
    end
    return "autoazeroth-engine.json"
end

local CONFIG_FILENAME = engineConfigName()
local SAVE_INTERVAL = 30

local configData = {}
local configPath = string.format("%s/%s", CONFIG_DIR, CONFIG_FILENAME)
local lastSaveTime = 0
local activeVars = {}
local registryBuilt = false

local function sanitizeForJson(value)
    if type(value) == "table" then
        for k, v in pairs(value) do
            value[k] = sanitizeForJson(v)
        end
    elseif type(value) == "number" then
        if value ~= value or value == math.huge or value == -math.huge then
            return 0
        end
    end
    return value
end

local function saveConfig()
    sanitizeForJson(configData)
    local plainJson = AA.encode(configData)
    if type(plainJson) ~= "string" then
        AA.printDev("Error: JSON encode returned a non-string.")
        return
    end

    local toWrite = plainJson
    if ENCRYPT then
        local success, encrypted = pcall(AA.encrypt2, plainJson)
        if not success then
            AA.debug.config("Config encryption failed, skipping save")
            return
        end
        toWrite = encrypted
    end

    WriteFile(configPath, toWrite, false)
    AA.debug.config("Auto-saved config at time: " .. AA.time)
end
AA.SaveConfig = saveConfig

local function loadConfig()
    if not DirectoryExists(CONFIG_DIR) then
        CreateDirectory(CONFIG_DIR)
    end

    if FileExists(configPath) then
        local raw = ReadFile(configPath)
        if raw and #raw > 0 then
            if ENCRYPT then
                local dec, err = AA.decrypt2(raw)
                local migrated = false

                if not dec then
                    AA.printDev("New format failed, trying old encryption format...")
                    dec, err = AA.decrypt(raw)
                    if dec then
                        AA.printDev("Successfully loaded old config format, migrating now...")
                        migrated = true
                    end
                end

                if not dec then
                    AA.printDev("Config decryption failed: " .. tostring(err))
                    configData = {}
                    return
                end

                local decoded = AA.decode(dec)
                if decoded and type(decoded) == "table" then
                    configData = decoded
                    sanitizeForJson(configData)

                    if migrated then
                        saveConfig()
                        AA.printDev("Config migrated to new format!")
                    end
                    return
                end
            else
                local decoded = AA.decode(raw)
                if decoded and type(decoded) == "table" then
                    configData = decoded
                    sanitizeForJson(configData)
                    return
                end
            end
        end
    end

    configData = {}
end

function AA.getConfig(subKey)
    if not subKey then
        return configData
    end

    if not configData[subKey] then
        configData[subKey] = {}
    end

    return configData[subKey]
end

local function buildVarRegistry()
    activeVars = {}
    
    if not AA.gui or not AA.gui.workspaces then
        return
    end
    
    local count = 0
    for _, workspace in ipairs(AA.gui.workspaces) do
        if workspace.tabs then
            for __2, tab in ipairs(workspace.tabs) do
                if tab.elements then
                    for __3, element in ipairs(tab.elements) do
                        if element.var then
                            activeVars[element.var] = true
                            count = count + 1
                        end
                    end
                end
            end
        end
    end
    
    registryBuilt = true
end
AA.BuildVarRegistry = buildVarRegistry

local function getSettingRaw(settingName, defaultValue)
    if not AA.settings then
        return defaultValue
    end
    
    if not registryBuilt then
        buildVarRegistry()
    end
    
    if not activeVars[settingName] then
        return defaultValue
    end
    
    if AA.gui and AA.gui.workspaces then
        for _, workspace in ipairs(AA.gui.workspaces) do
            if workspace.saved and type(workspace.saved) == "table" then
                local value = workspace.saved[settingName]
                if value ~= nil then
                    return value
                end
            end
        end
    end
    
    return defaultValue
end
AA.Setting = AA.cch:new(10, getSettingRaw)

AA.AddSlashCallback(function(arg)
    if arg:lower() ~= "clearconfig" then
        return
    end

    for k in pairs(configData) do
        if k ~= "hwid" and k ~= "global_lists" then
            configData[k] = nil
        end
    end

    saveConfig()
    AA.print("Configuration has been reset. Reloading...")

    C_Timer.After(1, function()
        AA.protected.ReloadUI()
    end)
end)

loadConfig()

AA.onTick(function()
    if AA.player.combat then
        return
    end

    if AA.instanceType ~= "none" then
        return
    end

    if (AA.time - lastSaveTime) >= SAVE_INTERVAL then
        lastSaveTime = AA.time
        saveConfig()
    end
end)


local onHideInitTicker
onHideInitTicker = AA.onTick(function()
    if not AA.workspace then
        return
    end

    if not AA.gui or not AA.gui.frame then
        return
    end

    AA.gui.frame:HookScript("OnHide", function()
        saveConfig()
    end)
    
    C_Timer.After(0.5, function()
        buildVarRegistry()
    end)
    
    if onHideInitTicker and onHideInitTicker.cancel then
        onHideInitTicker.cancel()
    end
end)

