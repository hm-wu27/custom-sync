local ScriptEditorService = game:GetService("ScriptEditorService")

local Reconciler = {}

Reconciler.IsReconciling = false

-- ObjectSyncOverlay reference (set by Main.server.lua after creation)
Reconciler.ObjectSyncOverlay = nil

-- Track instances being reconciled for ObjectSyncOverlay
local reconciledInstances = {}

function Reconciler.reconcile(changes)
    -- Validate input
    if type(changes) ~= "table" then
        warn("Reconciler: Invalid changes format - expected table, got " .. type(changes))
        return
    end

    -- CRITICAL FIX: Use xpcall with proper finally-like cleanup
    Reconciler.IsReconciling = true
    
    -- Clear reconciled instances for fresh tracking
    table.clear(reconciledInstances)
    
    local success, err = xpcall(function()
        for _, change in ipairs(changes) do
            -- Validate each change object
            if type(change) ~= "table" or type(change.type) ~= "string" then
                warn("Reconciler: Skipping invalid change entry")
                continue
            end
            
            if change.type == "script" then
                -- LOW FIX #7: Pass metadata to updateScript
                local scriptInstance = Reconciler.updateScript(change.path, change.content, change.metadata)
                if scriptInstance and scriptInstance:IsA("LuaSourceContainer") then
                    table.insert(reconciledInstances, scriptInstance)
                end
            elseif change.type == "class" then
                Reconciler.updateClass(change.path, change.className)
            elseif change.type == "directory" then
                Reconciler.createPath(change.path)
            elseif change.type == "delete" then
                 Reconciler.deletePath(change.path)
            end
        end
    end, function(errMsg)
        -- Format error with traceback
        return debug.traceback(errMsg, 2)
    end)
    
    -- CRITICAL FIX: Always reset flag regardless of success/failure
    Reconciler.IsReconciling = false
    
    -- Notify ObjectSyncOverlay of completed reconciliation
    if Reconciler.ObjectSyncOverlay and #reconciledInstances > 0 then
        if success then
            Reconciler.ObjectSyncOverlay.onBatchSyncComplete(
                reconciledInstances, 
                Reconciler.ObjectSyncOverlay.SYNC_DIRECTION.FROM_DISK
            )
        else
            -- Notify error for reconciled instances
            for _, inst in ipairs(reconciledInstances) do
                Reconciler.ObjectSyncOverlay.onSyncError(
                    inst, 
                    Reconciler.ObjectSyncOverlay.SYNC_DIRECTION.FROM_DISK,
                    "Reconcile error"
                )
            end
        end
    end
    
    if not success then
        warn("Reconcile error:\n" .. tostring(err))
    end
end

local function unsanitizeName(name)
    local function hex_to_char(x)
        return string.char(tonumber(x, 16))
    end
    return (name:gsub("%%(%x%x)", hex_to_char))
end

-- HIGH FIX: Accept optional className parameter for the final segment
-- This prevents creating a Folder only to immediately destroy and recreate as another type
function Reconciler.createPath(pathStr, finalClassName)
    local parts = string.split(pathStr, "/")
    local current = game
    local totalParts = #parts
    
    for i, part in ipairs(parts) do
        local decodedPart = unsanitizeName(part)
        local child = current:FindFirstChild(decodedPart)
        
        if not child then
            -- For the final segment, use the provided className if given
            local classToCreate = "Folder"
            if i == totalParts and finalClassName then
                classToCreate = finalClassName
            end
            
            child = Instance.new(classToCreate)
            child.Name = decodedPart
            child.Parent = current
        end
        current = child
    end
    return current
end

-- LOW FIX #7: Added metadata parameter for script properties
-- NESTED SCRIPTS: Handles init file convention (init.server.luau, init.client.luau, init.luau)
function Reconciler.updateScript(pathStr, content, metadata)
    -- LOW FIX #6: Standardize on .luau only - removed .lua support
    local cleanPath = pathStr:gsub("%.server%.luau$", ""):gsub("%.client%.luau$", ""):gsub("%.luau$", "")
    
    local class = "ModuleScript"
    if pathStr:match("%.server%.luau") then
        class = "Script"
    elseif pathStr:match("%.client%.luau") then
        class = "LocalScript"
    end
    
    local parentPath = string.match(cleanPath, "(.*)/") or ""
    local scriptNameRaw = string.match(cleanPath, "([^/]+)$") or cleanPath
    local scriptName = unsanitizeName(scriptNameRaw)
    
    -- NESTED SCRIPTS: Handle init file convention
    -- If script name is "init", the parent folder becomes the script
    local isInitFile = scriptName == "init"
    
    if isInitFile then
        -- The script should be named after the parent folder
        -- Example: "ServerScriptService/MyModule/init.server.luau" -> Script named "MyModule"
        if parentPath == "" then
            warn("Reconciler: init file found at root level, skipping: " .. pathStr)
            return nil
        end
        
        -- Get the actual script name from the parent folder
        scriptName = unsanitizeName(string.match(parentPath, "([^/]+)$") or parentPath)
        -- Get the grandparent path
        parentPath = string.match(parentPath, "(.*)/") or ""
    end
    
    local parent = game
    if parentPath ~= "" then
        parent = Reconciler.createPath(parentPath)
    end
    
    local scriptInstance = parent:FindFirstChild(scriptName)
    if not scriptInstance then
        scriptInstance = Instance.new(class)
        scriptInstance.Name = scriptName
        scriptInstance.Parent = parent
    elseif scriptInstance.ClassName ~= class then
        -- Need to change class - preserve children for init files
        local oldChildren = {}
        if isInitFile or scriptInstance:IsA("LuaSourceContainer") then
            for _, child in ipairs(scriptInstance:GetChildren()) do
                table.insert(oldChildren, child)
            end
        end
        
        scriptInstance:Destroy()
        scriptInstance = Instance.new(class)
        scriptInstance.Name = scriptName
        scriptInstance.Parent = parent
        
        -- Restore children
        for _, child in ipairs(oldChildren) do
            child.Parent = scriptInstance
        end
    end
    
    if scriptInstance:IsA("LuaSourceContainer") then
        -- Use UpdateSourceAsync to refresh open script editor tabs immediately
        local success, err = pcall(function()
            ScriptEditorService:UpdateSourceAsync(scriptInstance, function(oldContent)
                return content
            end)
        end)
        
        -- Fallback to direct assignment if UpdateSourceAsync fails
        if not success then
            warn("Reconciler: UpdateSourceAsync failed, falling back to direct assignment: " .. tostring(err))
            scriptInstance.Source = content
        end
        
        -- LOW FIX #7: Apply metadata if provided
        if metadata then
            -- Apply Enabled property (for Script and LocalScript)
            if metadata.Enabled ~= nil and (scriptInstance:IsA("Script") or scriptInstance:IsA("LocalScript")) then
                scriptInstance.Enabled = metadata.Enabled
            end
            
            -- Apply RunContext (for Script class only)
            if metadata.RunContext and scriptInstance.ClassName == "Script" then
                local runContext = Enum.RunContext[metadata.RunContext]
                if runContext then
                    scriptInstance.RunContext = runContext
                else
                    warn(string.format("Reconciler: Unknown RunContext '%s' for %s", metadata.RunContext, scriptName))
                end
            end
            
            -- Apply Attributes
            if metadata.Attributes and type(metadata.Attributes) == "table" then
                for attrName, attrValue in pairs(metadata.Attributes) do
                    local ok, attrErr = pcall(function()
                        scriptInstance:SetAttribute(attrName, attrValue)
                    end)
                    if not ok then
                        warn(string.format("Reconciler: Failed to set attribute '%s' on %s: %s", attrName, scriptName, tostring(attrErr)))
                    end
                end
            end
        end
    end
    
    return scriptInstance
end

function Reconciler.updateClass(pathStr, className)
    -- HIGH FIX: Pass className to createPath so new containers are created with the correct type
    local container = Reconciler.createPath(pathStr, className)
    
    -- Only need to convert if it exists and has wrong type
    if container.ClassName ~= className then
        local newContainer = Instance.new(className)
        newContainer.Name = container.Name
        newContainer.Parent = container.Parent
        
        -- Move all children to the new container
        for _, child in ipairs(container:GetChildren()) do
            child.Parent = newContainer
        end
        container:Destroy()
    end
end

function Reconciler.deletePath(pathStr)
    -- LOW FIX #6: Standardize on .luau only
    local cleanPath = pathStr:gsub("%.server%.luau$", ""):gsub("%.client%.luau$", ""):gsub("%.luau$", "")
    local parts = string.split(cleanPath, "/")
    
    -- NESTED SCRIPTS: Handle init file deletion
    -- If the last part is "init", we should delete the parent script (the folder represents the script)
    if #parts > 0 and parts[#parts] == "init" then
        -- Remove "init" from parts - we want to delete the parent
        table.remove(parts)
        
        if #parts == 0 then
            -- Can't delete root level
            return
        end
    end
    
    local current = game
    for i, part in ipairs(parts) do
        local decodedPart = unsanitizeName(part)
        current = current:FindFirstChild(decodedPart)
        if not current then return end
    end
    pcall(function() current:Destroy() end)
end

return Reconciler
