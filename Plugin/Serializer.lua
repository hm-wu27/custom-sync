local HttpService = game:GetService("HttpService")
local Config = require(script.Parent.Config)

local Serializer = {}

-- StatusOverlay reference (set by Main.server.lua after creation)
Serializer.StatusOverlay = nil

-- ObjectSyncOverlay reference (set by Main.server.lua after creation)
Serializer.ObjectSyncOverlay = nil

-- Use centralized Config module for host/port
-- Exposed for backward compatibility with Main.server.lua settings loading
Serializer.Host = Config.Host
Serializer.Port = Config.Port

-- Sync Host/Port changes with Config module
function Serializer.setHost(host)
    Serializer.Host = host
    Config.Host = host
end

function Serializer.setPort(port)
    Serializer.Port = port
    Config.Port = port
end

function Serializer.getBaseUrl()
    return Config.getBaseUrl()
end

function Serializer.getPushUrl()
    return Config.getPushUrl()
end

-- Hash tracking for incremental sync
local lastHashes = {} -- [fullPath] = hash of source

-- Track script instance -> last known path for detecting renames
local instancePaths = {} -- [Instance] = last known fullPath
local pendingDeletes = {} -- Paths that need to be deleted (old paths from renames)

-- Track instances being synced (for ObjectSyncOverlay per-object status)
local syncedInstances = {} -- Populated during scan, cleared after sync

-- FIX: Helper function to get the real place name, waiting if needed
-- When Studio first opens a place, game.Name is temporarily "Place1", "Place2", etc.
-- We need to wait for the actual place name to load from Roblox servers.
local cachedPlaceName = nil

local function getPlaceName()
    -- If we already cached the real name, return it
    if cachedPlaceName then 
        return cachedPlaceName 
    end
    
    local name = game.Name
    
    -- Check if it's a default placeholder name (Place1, Place2, etc.)
    -- These are the default names Roblox uses before metadata loads
    local isDefaultName = name:match("^Place%d+$")
    
    if not isDefaultName then
        -- Real name is already loaded, cache and return it
        cachedPlaceName = name
        return name
    end
    
    -- Name hasn't loaded yet, wait for it (with timeout)
    local MAX_WAIT = 5 -- seconds
    local startTime = os.clock()
    
    while os.clock() - startTime < MAX_WAIT do
        task.wait(0.1)
        name = game.Name
        
        -- Check again if it's still a placeholder
        if not name:match("^Place%d+$") then
            cachedPlaceName = name
            print(string.format("Serializer: Place name loaded: %s", name))
            return name
        end
    end
    
    -- Timeout reached, name didn't load
    -- This might happen for unsaved places or in offline mode
    -- Use the PlaceId to make the name unique instead
    warn(string.format("Serializer: Place name did not load within %ds, using default: %s", MAX_WAIT, name))
    cachedPlaceName = name
    return name
end

-- Listen for name changes to update cache (handles edge cases)
game:GetPropertyChangedSignal("Name"):Connect(function()
    local newName = game.Name
    if not newName:match("^Place%d+$") then
        cachedPlaceName = newName
    end
end)

-- Improved hash function with better collision resistance
-- Samples from beginning, middle, and end to catch more variations
local function computeHash(source)
    if not source or source == "" then return "empty" end
    
    local len = #source
    local hash1, hash2, hash3 = 0, 0, 0
    local sampleSize = math.min(Config.HASH_MAX_CHARS, len)
    
    -- Sample from beginning
    local beginEnd = math.min(sampleSize, len)
    for i = 1, beginEnd do
        hash1 = (hash1 * 31 + string.byte(source, i)) % 2147483647
    end
    
    -- Sample from middle (if source is long enough)
    if len > sampleSize * 2 then
        local midStart = math.floor(len / 2) - math.floor(sampleSize / 2)
        local midEnd = midStart + math.min(sampleSize, len - midStart)
        for i = midStart, midEnd do
            hash2 = (hash2 * 31 + string.byte(source, i)) % 2147483647
        end
    end
    
    -- Sample from end (if source is long enough)
    if len > sampleSize then
        local endStart = math.max(1, len - sampleSize + 1)
        for i = endStart, len do
            hash3 = (hash3 * 31 + string.byte(source, i)) % 2147483647
        end
    end
    
    -- Combine hashes with length for final hash
    local combinedHash = (hash1 * 7 + hash2 * 13 + hash3 * 19) % 2147483647
    return tostring(combinedHash) .. "_" .. tostring(len)
end

-- Use SERVICE_WHITELIST from Config
Serializer.SERVICE_WHITELIST = Config.SERVICE_WHITELIST

-- Checks if an object is notable enough to be synced even if it has no scripts
-- (e.g. for context/structure).
local function isNotable(obj)
    return obj:IsA("Model") or
           obj:IsA("BasePart") or -- Parts, MeshParts, etc.
           obj:IsA("GuiObject") or -- Frames, Labels, Buttons
           obj:IsA("LayerCollector") or -- ScreenGui, SurfaceGui
           obj:IsA("RemoteEvent") or
           obj:IsA("RemoteFunction") or
           obj:IsA("BindableEvent") or
           obj:IsA("BindableFunction") or
           obj:IsA("ValueBase") or
           obj:IsA("Configuration") or
           obj:IsA("Tool") or
           obj:IsA("Accessory")
end

-- Checks if an object is relevant for recursion.
-- We skip branches that are definitely just geometry/assets without code to optimize performance.
local function isRelevant(obj)
    -- Always scan Scripts
    if obj:IsA("LuaSourceContainer") then return true end
    
    -- Always scan Folders and structural containers (Keep structure even if empty or for future scripts)
    -- Check specific structural instances you want to verify
    if obj:IsA("Folder") or 
       obj:IsA("Service") or 
       obj:IsA("StarterPlayerScripts") or 
       obj:IsA("StarterCharacterScripts") then
        return true
    end

    -- Always scan notable structural/context objects
    if isNotable(obj) then return true end
    
    -- For other objects, only scan if they contain scripts deep down.
    -- This uses the C++ recursive search which is faster than Lua recursion for massive trees.
    if obj:FindFirstChildWhichIsA("LuaSourceContainer", true) then
        return true
    end
    
    return false
end

-- Sanitize name to be valid for Windows file system
-- Only encode dots when they create extension ambiguity (e.g., ending with .client, .server, .luau)
local function sanitizeName(name)
    local invalid = {
        ["<"] = "%3C",
        [">"] = "%3E",
        [":"] = "%3A",
        ['"'] = "%22",
        ["/"] = "%2F",
        ["\\"] = "%5C",
        ["|"] = "%7C",
        ["?"] = "%3F",
        ["*"] = "%2A",
        ["%"] = "%25" -- Must escape % first to avoid ambiguity
    }
    
    -- First escape Windows invalid characters
    local sanitized = name:gsub("[<>:\"/\\|?*%%]", invalid)
    
    -- Only encode dots if they would create extension ambiguity
    -- Check for patterns that conflict with our file extensions (.server, .client, .luau, .meta)
    local conflictPatterns = { "%.server$", "%.client$", "%.luau$", "%.meta$" }
    for _, pattern in ipairs(conflictPatterns) do
        if sanitized:match(pattern) then
            -- Encode all dots to avoid ambiguity
            sanitized = sanitized:gsub("%.", "%%2E")
            break
        end
    end
    
    return sanitized
end

-- Recursively scans the object and returns a Node or nil
-- MEDIUM FIX #3: Added incrementalMode and pathPrefix for hash tracking
-- NESTED SCRIPTS: Uses init file convention (like Rojo) for scripts with children
local function scan(obj, incrementalMode, pathPrefix)
    if not isRelevant(obj) then return nil end

    local safeName = sanitizeName(obj.Name)
    local fullPath = pathPrefix and (pathPrefix .. "/" .. safeName) or safeName

    if obj:IsA("LuaSourceContainer") then
        local source = obj.Source
        local currentHash = computeHash(source)
        
        -- RENAME FIX: Check if this instance was previously at a different path
        local previousPath = instancePaths[obj]
        if previousPath and previousPath ~= fullPath then
            -- Script was renamed or moved - queue old path for deletion
            table.insert(pendingDeletes, previousPath)
            -- Clean up old hash entry
            lastHashes[previousPath] = nil
        end
        
        -- Update instance path tracking
        instancePaths[obj] = fullPath
        
        -- Check if this script has children (nested scripts)
        local children = obj:GetChildren()
        local hasRelevantChildren = false
        local childNodes = {}
        
        for _, child in ipairs(children) do
            local childNode = scan(child, incrementalMode, fullPath)
            if childNode then
                hasRelevantChildren = true
                table.insert(childNodes, childNode)
            end
        end
        
        -- FIX: In incremental mode, skip unchanged scripts (unless renamed or has children that changed)
        if incrementalMode and not hasRelevantChildren then
            local lastHash = lastHashes[fullPath]
            -- Skip if hash unchanged AND either:
            -- 1) This is a new script we haven't seen before (previousPath == nil), OR
            -- 2) The script is still at the same path (previousPath == fullPath)
            -- If previousPath exists but != fullPath, script was renamed - always sync
            if lastHash == currentHash and (previousPath == nil or previousPath == fullPath) then
                return nil -- Skip unchanged script at same path
            end
        end
        
        -- Update hash cache
        lastHashes[fullPath] = currentHash
        
        -- Track this instance for ObjectSyncOverlay
        table.insert(syncedInstances, obj)
        
        -- NESTED SCRIPTS: If script has children, use init file convention
        -- The script becomes a folder with init.*.luau file and children as siblings
        if hasRelevantChildren then
            -- Determine the init file name based on script type
            local initFileName
            if obj.ClassName == "LocalScript" then
                initFileName = "init.client.luau"
            elseif obj.ClassName == "ModuleScript" then
                initFileName = "init.luau"
            else -- Script (server script)
                initFileName = "init.server.luau"
            end
            
            -- Build metadata for the init script
            local initMetadata = nil
            local hasMetadata = false
            
            -- Add Enabled property for Script and LocalScript (not ModuleScript)
            if obj:IsA("Script") or obj:IsA("LocalScript") then
                if not obj.Enabled then
                    initMetadata = initMetadata or {}
                    initMetadata.Enabled = false
                    hasMetadata = true
                end
            end
            
            -- Add RunContext for Script class
            if obj:IsA("Script") and obj.ClassName == "Script" then
                if obj.RunContext ~= Enum.RunContext.Legacy then
                    initMetadata = initMetadata or {}
                    initMetadata.RunContext = obj.RunContext.Name
                    hasMetadata = true
                end
            end
            
            -- Add custom Attributes
            local attributes = obj:GetAttributes()
            if next(attributes) then
                initMetadata = initMetadata or {}
                initMetadata.Attributes = attributes
                hasMetadata = true
            end
            
            -- Return as a Container with InitScript info
            return {
                Name = safeName,
                Class = obj.ClassName,
                Type = "ScriptContainer", -- Special type indicating script-as-folder
                InitFileName = initFileName,
                InitSource = source,
                InitMetadata = initMetadata,
                Children = childNodes
            }
        end
        
        -- Regular script without children (original behavior)
        local node = {
            Name = safeName,
            Class = obj.ClassName,
            Type = "Script",
            Source = source,
            Children = nil
        }
        
        -- Add Enabled property for Script and LocalScript (not ModuleScript)
        if obj:IsA("Script") or obj:IsA("LocalScript") then
            if not obj.Enabled then -- Only include if disabled (false)
                node.Enabled = false
            end
        end
        
        -- Add RunContext for Script class (Enum.RunContext)
        if obj:IsA("Script") and obj.ClassName == "Script" then
            -- Only include if not default (Legacy)
            if obj.RunContext ~= Enum.RunContext.Legacy then
                node.RunContext = obj.RunContext.Name
            end
        end
        
        -- Add custom Attributes
        local attributes = obj:GetAttributes()
        if next(attributes) then -- Only include if there are attributes
            node.Attributes = attributes
        end
        
        return node
    end
    
    -- Helper to get valid children nodes
    local childrenNodes = {}
    for _, child in ipairs(obj:GetChildren()) do
        local node = scan(child, incrementalMode, fullPath)
        if node then
            table.insert(childrenNodes, node)
        end
    end

    -- Pruning Logic
    local isStructural = obj:IsA("Folder") or 
                         obj:IsA("Service") or 
                         obj:IsA("StarterPlayerScripts") or 
                         obj:IsA("StarterCharacterScripts")
                         
    -- Keep node if it's a structural container (even if empty) OR if it has relevant content (scripts) OR it is notable context
    if isStructural or isNotable(obj) or #childrenNodes > 0 then
        return {
            Name = safeName,
            Class = obj.ClassName,
            Type = "Container",
            Children = childrenNodes
        }
    end
    
    return nil
end

-- MEDIUM FIX #3: Option for incremental scan
function Serializer.scanGame(incrementalMode)
    local roots = {}
    
    for _, serviceName in ipairs(Config.SERVICE_WHITELIST) do
        local service = game:GetService(serviceName)
        if service then
            -- Note: We scan the SERVICE as the root node.
            -- But we must ensure scan() treats Service as structural. It does.
            local node = scan(service, incrementalMode, nil)
            if node then
                table.insert(roots, node)
            end
        end
    end
    
    return roots
end

-- Full sync (clears hash cache and sends everything)
function Serializer.sync()
    print("Serializer: Starting full game scan...")
    local startTime = os.clock()
    
    -- Clear hash cache for full sync
    table.clear(lastHashes)
    
    -- Clear syncedInstances for fresh tracking
    table.clear(syncedInstances)
    
    local data = Serializer.scanGame(false) -- Non-incremental
    
    -- Capture synced instances for ObjectSyncOverlay
    local instancesForSync = {}
    for _, inst in ipairs(syncedInstances) do
        table.insert(instancesForSync, inst)
    end
    table.clear(syncedInstances)
    
    -- Count scripts for status overlay
    local function countScriptsRecursive(nodes)
        local count = 0
        for _, node in ipairs(nodes) do
            if node.Type == "Script" then
                count += 1
            elseif node.Type == "ScriptContainer" then
                count += 1 -- Count the container script itself
                if node.Children then
                    count += countScriptsRecursive(node.Children)
                end
            elseif node.Children then
                count += countScriptsRecursive(node.Children)
            end
        end
        return count
    end
    local scriptCount = countScriptsRecursive(data)
    
    print(string.format("Serializer: Scan complete in %.2fs. Sending %d roots (%d scripts) to middleware...", os.clock() - startTime, #data, scriptCount))
    
    -- Notify status overlay
    if Serializer.StatusOverlay then
        Serializer.StatusOverlay.onPushStart(scriptCount)
    end
    
    -- Notify ObjectSyncOverlay of sync start for all instances
    if Serializer.ObjectSyncOverlay and #instancesForSync > 0 then
        Serializer.ObjectSyncOverlay.onBatchSyncStart(instancesForSync, Serializer.ObjectSyncOverlay.SYNC_DIRECTION.TO_DISK)
    end

    local payload = {
        Roots = data,
        ProjectName = getPlaceName(), -- FIX: Use helper to get real place name
        PlaceId = game.PlaceId,
        SyncMode = "Full"
    }
    
    -- Retry logic with exponential backoff
    local MAX_RETRIES = 3
    local BASE_DELAY = 1 -- seconds
    local success, response
    
    for attempt = 1, MAX_RETRIES do
        success, response = pcall(function()
            local jsonData = HttpService:JSONEncode(payload)
            return HttpService:RequestAsync({
                Url = Serializer.getPushUrl(),
                Method = "POST",
                Headers = {
                    ["Content-Type"] = "application/json",
                    ["X-API-Key"] = Config.API_KEY
                },
                Body = jsonData
            })
        end)
        
        if success then
            print("Serializer: Initial Sync pushed to Disk successfully!")
            -- Notify status overlay of success
            if Serializer.StatusOverlay then
                Serializer.StatusOverlay.onPushSuccess(scriptCount, "Full Sync")
            end
            -- Notify ObjectSyncOverlay of sync complete for all instances
            if Serializer.ObjectSyncOverlay and #instancesForSync > 0 then
                Serializer.ObjectSyncOverlay.onBatchSyncComplete(instancesForSync, Serializer.ObjectSyncOverlay.SYNC_DIRECTION.TO_DISK)
            end
            break
        else
            -- Notify status overlay of retry
            if Serializer.StatusOverlay then
                local errorMsg = tostring(response):sub(1, 50)
                Serializer.StatusOverlay.onPushError(errorMsg, attempt, MAX_RETRIES)
            end
            
            if attempt < MAX_RETRIES then
                local delay = BASE_DELAY * (2 ^ (attempt - 1)) -- Exponential backoff: 1s, 2s, 4s
                warn(string.format("Serializer: Push attempt %d failed, retrying in %ds... Error: %s", attempt, delay, tostring(response)))
                task.wait(delay)
            else
                warn("Serializer: Failed to push sync to middleware after " .. MAX_RETRIES .. " attempts. Error: " .. tostring(response))
            end
        end
    end
end

-- MEDIUM FIX #3: Incremental sync (only sends changed scripts)
function Serializer.incrementalSync()
    local startTime = os.clock()
    
    -- Capture pending deletes before scan (they get populated during scanGame)
    local deletesToSend = {}
    
    -- Clear syncedInstances for fresh tracking
    table.clear(syncedInstances)
    
    local data = Serializer.scanGame(true) -- Incremental mode
    
    -- Capture synced instances for ObjectSyncOverlay
    local instancesForSync = {}
    for _, inst in ipairs(syncedInstances) do
        table.insert(instancesForSync, inst)
    end
    table.clear(syncedInstances)
    
    -- Grab any pending deletes accumulated during scan
    for _, deletePath in ipairs(pendingDeletes) do
        -- Only delete if the path is not currently active (in lastHashes)
        -- This prevents deleting a file if it was immediately replaced by a new instance at the same path
        if not lastHashes[deletePath] then
            table.insert(deletesToSend, deletePath)
        end
    end
    table.clear(pendingDeletes) -- Clear after grabbing
    
    -- Count actual scripts that will be synced
    local function countScripts(nodes)
        local count = 0
        for _, node in ipairs(nodes) do
            if node.Type == "Script" then
                count += 1
            elseif node.Type == "ScriptContainer" then
                count += 1 -- Count the container script itself
                if node.Children then
                    count += countScripts(node.Children)
                end
            elseif node.Children then
                count += countScripts(node.Children)
            end
        end
        return count
    end
    
    local scriptCount = countScripts(data)
    local deleteCount = #deletesToSend
    
    -- Skip if no changes AND no deletes
    if scriptCount == 0 and deleteCount == 0 then
        return false -- No changes
    end
    
    print(string.format("Serializer: Incremental sync - %d changed scripts, %d deletes in %.2fs", scriptCount, deleteCount, os.clock() - startTime))
    
    -- Notify status overlay
    if Serializer.StatusOverlay then
        Serializer.StatusOverlay.onPushStart(scriptCount)
    end
    
    -- Notify ObjectSyncOverlay of sync start for all instances
    if Serializer.ObjectSyncOverlay and #instancesForSync > 0 then
        Serializer.ObjectSyncOverlay.onBatchSyncStart(instancesForSync, Serializer.ObjectSyncOverlay.SYNC_DIRECTION.TO_DISK)
    end

    local payload = {
        Roots = data,
        ProjectName = getPlaceName(), -- FIX: Use helper to get real place name
        PlaceId = game.PlaceId,
        SyncMode = "Incremental",
        Deletes = deletesToSend -- RENAME FIX: Include paths to delete
    }
    
    -- Retry logic with exponential backoff
    local MAX_RETRIES = 3
    local BASE_DELAY = 1 -- seconds
    local success, response
    
    for attempt = 1, MAX_RETRIES do
        success, response = pcall(function()
            local jsonData = HttpService:JSONEncode(payload)
            return HttpService:RequestAsync({
                Url = Serializer.getPushUrl(),
                Method = "POST",
                Headers = {
                    ["Content-Type"] = "application/json",
                    ["X-API-Key"] = Config.API_KEY
                },
                Body = jsonData
            })
        end)
        
        if success then
            print("Serializer: Incremental Sync pushed to Disk successfully!")
            -- Notify status overlay of success
            if Serializer.StatusOverlay then
                Serializer.StatusOverlay.onPushSuccess(scriptCount, "Incremental")
            end
            -- Notify ObjectSyncOverlay of sync complete for all instances
            if Serializer.ObjectSyncOverlay and #instancesForSync > 0 then
                Serializer.ObjectSyncOverlay.onBatchSyncComplete(instancesForSync, Serializer.ObjectSyncOverlay.SYNC_DIRECTION.TO_DISK)
            end
            break
        else
            -- Notify status overlay of retry
            if Serializer.StatusOverlay then
                local errorMsg = tostring(response):sub(1, 50)
                Serializer.StatusOverlay.onPushError(errorMsg, attempt, MAX_RETRIES)
            end
            
            if attempt < MAX_RETRIES then
                local delay = BASE_DELAY * (2 ^ (attempt - 1)) -- Exponential backoff: 1s, 2s, 4s
                warn(string.format("Serializer: Incremental push attempt %d failed, retrying in %ds... Error: %s", attempt, delay, tostring(response)))
                task.wait(delay)
            else
                warn("Serializer: Failed to push incremental sync to middleware after " .. MAX_RETRIES .. " attempts. Error: " .. tostring(response))
            end
        end
    end
    
    return true
end

-- Utility to clear hash cache (useful when switching projects)
function Serializer.clearHashCache()
    table.clear(lastHashes)
    table.clear(instancePaths)
    table.clear(pendingDeletes)
end

-- FIX: Cleanup function called when a script instance is removed
-- Prevents memory leak in instancePaths and clears stale hash entries
function Serializer.cleanupInstance(instance)
    local trackedPath = instancePaths[instance]
    if trackedPath then
        -- Add to pendingDeletes so incremental sync knows to remove it from disk
        table.insert(pendingDeletes, trackedPath)

        -- Clear the hash for this path since the script no longer exists
        lastHashes[trackedPath] = nil
        -- Remove from instance tracking
        instancePaths[instance] = nil
    end
end

-- FIX: Cleanup function to remove a specific path from hash cache
-- Useful when we know a script at a path was deleted
function Serializer.cleanupPath(pathStr)
    if pathStr and lastHashes[pathStr] then
        lastHashes[pathStr] = nil
    end
end

return Serializer
