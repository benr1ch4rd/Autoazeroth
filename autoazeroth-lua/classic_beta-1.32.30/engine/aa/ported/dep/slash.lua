-- Engine command dispatch. The host owns the /aa chat command.
local _, AA = ...
local callbacks = {}

function AA.AddSlashCallback(callback)
    table.insert(callbacks, callback)
end

function AA.DispatchCommand(input)
    for _, callback in ipairs(callbacks) do
        callback(input)
    end
end

function AA.Command()
    return {
        New = function(_, callback)
            table.insert(callbacks, callback)
        end,
    }
end

function AA.GetSlashAlias()
    return "aa"
end

-- GUI setup calls these hooks. This module owns no native bindings to register
-- and has no chat aliases to search for in saved macros.
function AA.UpdateSlashAliases() end
function AA.ScanMacros() end
