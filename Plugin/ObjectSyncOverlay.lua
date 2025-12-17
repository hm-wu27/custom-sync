--[[
    ObjectSyncOverlay.lua - Per-Object Sync Status Indicator
    
    Shows sync status for individual objects (scripts) that are synced bi-directionally.
    Displays visual indicators:
    - Syncing to disk (uploading)
    - Syncing from disk (downloading)
    - Recently synced (with fade out)
    - Error states
    
    Uses Selection service to show status in a floating panel for selected items,
    and can track recent sync activity across all objects.
]]

local RunService = game:GetService("RunService")

local Selection = game:GetService("Selection")

local ObjectSyncOverlay = {}

-- Constants
local SYNC_STATE = {
    IDLE = "Idle",
    SYNCING_TO_DISK = "Syncing to Disk",
    SYNCING_FROM_DISK = "Syncing from Disk",
    SYNCED = "Synced",
    ERROR = "Error"
}

local SYNC_DIRECTION = {
    TO_DISK = "ToDisk",     -- Studio -> File System
    FROM_DISK = "FromDisk"  -- File System -> Studio
}

local COLORS = {
    IDLE = Color3.fromRGB(108, 117, 125),           -- Gray
    SYNCING_TO_DISK = Color3.fromRGB(255, 193, 7),  -- Yellow/Amber (uploading)
    SYNCING_FROM_DISK = Color3.fromRGB(0, 162, 255), -- Blue (downloading)
    SYNCED = Color3.fromRGB(40, 167, 69),            -- Green
    ERROR = Color3.fromRGB(220, 53, 69),             -- Red
    BACKGROUND = Color3.fromRGB(30, 30, 30),
    BACKGROUND_HOVER = Color3.fromRGB(45, 45, 45),
    TEXT = Color3.fromRGB(255, 255, 255),
    TEXT_DIM = Color3.fromRGB(170, 170, 170),
    DIVIDER = Color3.fromRGB(60, 60, 60),
}

local ICONS = {
    SYNCING_TO_DISK = "↑",      -- Upload arrow
    SYNCING_FROM_DISK = "↓",    -- Download arrow
    SYNCED = "✓",               -- Check mark
    ERROR = "✕",                -- X mark
    IDLE = "•",                 -- Dot
    SCRIPT = "📄",              -- Script icon
    LOCAL_SCRIPT = "💻",        -- Local script
    MODULE_SCRIPT = "📦",       -- Module
}

-- Configuration
ObjectSyncOverlay.CONFIG = {
    SYNC_INDICATOR_TIMEOUT = 5,      -- Seconds to show "synced" status before fading
    MAX_RECENT_SYNCS = 15,            -- Maximum items to track in recent syncs list
    ENABLE_PULSE_ANIMATION = true,
    PANEL_WIDTH = 280,
    PANEL_HEIGHT = 350,
}

-- State
ObjectSyncOverlay.widget = nil
ObjectSyncOverlay.mainFrame = nil
ObjectSyncOverlay.recentSyncsFrame = nil
ObjectSyncOverlay.selectionPanel = nil
ObjectSyncOverlay.isEnabled = true

-- Sync tracking
ObjectSyncOverlay.objectStates = {} -- [Instance] = { state, timestamp, message, direction }
ObjectSyncOverlay.recentSyncs = {}  -- { {instance, state, timestamp, message, direction}, ... }
ObjectSyncOverlay.syncingObjects = {} -- Currently syncing objects for pulse animation

-- Update connection
ObjectSyncOverlay.updateConnection = nil
ObjectSyncOverlay.selectionConnection = nil


-- Helper: Get script type icon
local function getScriptIcon(instance)
    if not instance then return ICONS.SCRIPT end
    
    if instance:IsA("LocalScript") then
        return ICONS.LOCAL_SCRIPT
    elseif instance.ClassName == "Script" then
        return ICONS.SCRIPT
    elseif instance:IsA("ModuleScript") then
        return ICONS.MODULE_SCRIPT
    end
    
    return ICONS.SCRIPT
end

-- Helper: Get the display path for an instance
local function getDisplayPath(instance)
    if not instance then return "Unknown" end
    
    local parts = {}
    local current = instance
    local maxDepth = 5
    local depth = 0
    
    while current and current ~= game and depth < maxDepth do
        table.insert(parts, 1, current.Name)
        current = current.Parent
        depth += 1
    end
    
    if depth >= maxDepth and current and current ~= game then
        table.insert(parts, 1, "...")
    end
    
    return table.concat(parts, "/")
end

-- Helper: Format time ago
local function formatTimeAgo(timestamp)
    if not timestamp then return "Never" end
    local diff = os.time() - timestamp
    if diff < 5 then return "Just now"
    elseif diff < 60 then return diff .. "s ago"
    elseif diff < 3600 then return math.floor(diff / 60) .. "m ago"
    else return math.floor(diff / 3600) .. "h ago"
    end
end

-- Helper: Get state color
local function getStateColor(state)
    if state == SYNC_STATE.SYNCING_TO_DISK then
        return COLORS.SYNCING_TO_DISK
    elseif state == SYNC_STATE.SYNCING_FROM_DISK then
        return COLORS.SYNCING_FROM_DISK
    elseif state == SYNC_STATE.SYNCED then
        return COLORS.SYNCED
    elseif state == SYNC_STATE.ERROR then
        return COLORS.ERROR
    else
        return COLORS.IDLE
    end
end

-- Helper: Get state icon
local function getStateIcon(state)
    if state == SYNC_STATE.SYNCING_TO_DISK then
        return ICONS.SYNCING_TO_DISK
    elseif state == SYNC_STATE.SYNCING_FROM_DISK then
        return ICONS.SYNCING_FROM_DISK
    elseif state == SYNC_STATE.SYNCED then
        return ICONS.SYNCED
    elseif state == SYNC_STATE.ERROR then
        return ICONS.ERROR
    else
        return ICONS.IDLE
    end
end

-- Create the UI into a parent frame (for embedding in MainWidget)
function ObjectSyncOverlay.createFrame(parentFrame)
    if ObjectSyncOverlay.mainFrame then
        return ObjectSyncOverlay.mainFrame
    end
    
    -- Main container frame
    local mainFrame = Instance.new("Frame")
    mainFrame.Name = "ObjectSyncFrame"
    mainFrame.Size = UDim2.new(1, 0, 1, 0)
    mainFrame.BackgroundColor3 = COLORS.BACKGROUND
    mainFrame.BorderSizePixel = 0
    mainFrame.Parent = parentFrame
    ObjectSyncOverlay.mainFrame = mainFrame
    
    local mainCorner = Instance.new("UICorner")
    mainCorner.CornerRadius = UDim.new(0, 6)
    mainCorner.Parent = mainFrame
    
    -- Main layout
    local mainLayout = Instance.new("UIListLayout")
    mainLayout.SortOrder = Enum.SortOrder.LayoutOrder
    mainLayout.Padding = UDim.new(0, 0)
    mainLayout.Parent = mainFrame
    
    -- Header Section
    local header = ObjectSyncOverlay.createHeader(mainFrame)
    header.LayoutOrder = 1
    
    -- Selection Panel (shows currently selected object's sync status)
    local selectionPanel = ObjectSyncOverlay.createSelectionPanel(mainFrame)
    selectionPanel.LayoutOrder = 2
    ObjectSyncOverlay.selectionPanel = selectionPanel
    
    -- Divider
    local divider = Instance.new("Frame")
    divider.Name = "Divider"
    divider.Size = UDim2.new(1, -24, 0, 1)
    divider.Position = UDim2.new(0, 12, 0, 0)
    divider.BackgroundColor3 = COLORS.DIVIDER
    divider.BorderSizePixel = 0
    divider.LayoutOrder = 3
    divider.Parent = mainFrame
    
    -- Recent Syncs Section
    local recentSyncsSection = ObjectSyncOverlay.createRecentSyncsSection(mainFrame)
    recentSyncsSection.LayoutOrder = 4
    ObjectSyncOverlay.recentSyncsFrame = recentSyncsSection:FindFirstChild("SyncsList")
    
    -- Setup selection listener
    ObjectSyncOverlay.setupSelectionListener()
    
    -- Start update loop
    ObjectSyncOverlay.startUpdateLoop()
    
    return mainFrame
end

-- Legacy: Create as standalone dock widget (for backwards compatibility)
function ObjectSyncOverlay.create(pluginInstance)
    if ObjectSyncOverlay.widget then
        return ObjectSyncOverlay.widget
    end
    
    -- Create dock widget
    local widgetInfo = DockWidgetPluginGuiInfo.new(
        Enum.InitialDockState.Float,
        false, -- Initially hidden
        false, -- Don't override previous enabled state
        ObjectSyncOverlay.CONFIG.PANEL_WIDTH,
        ObjectSyncOverlay.CONFIG.PANEL_HEIGHT,
        240,   -- Minimum width
        200    -- Minimum height
    )
    
    ObjectSyncOverlay.widget = pluginInstance:CreateDockWidgetPluginGui("ObjectSyncStatus", widgetInfo)
    ObjectSyncOverlay.widget.Title = "Object Sync Status"
    ObjectSyncOverlay.widget.Name = "ObjectSyncStatus"
    ObjectSyncOverlay.widget.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    
    -- Use createFrame to build UI into the widget
    ObjectSyncOverlay.createFrame(ObjectSyncOverlay.widget)
    
    return ObjectSyncOverlay.widget
end

-- Create header section
function ObjectSyncOverlay.createHeader(parent)
    local header = Instance.new("Frame")
    header.Name = "Header"
    header.Size = UDim2.new(1, 0, 0, 40)
    header.BackgroundTransparency = 1
    header.Parent = parent
    
    local padding = Instance.new("UIPadding")
    padding.PaddingTop = UDim.new(0, 10)
    padding.PaddingBottom = UDim.new(0, 6)
    padding.PaddingLeft = UDim.new(0, 12)
    padding.PaddingRight = UDim.new(0, 12)
    padding.Parent = header
    
    local title = Instance.new("TextLabel")
    title.Name = "Title"
    title.Size = UDim2.new(1, -60, 1, 0)
    title.BackgroundTransparency = 1
    title.Text = "📁 Object Sync Status"
    title.TextColor3 = COLORS.TEXT
    title.TextSize = 15
    title.Font = Enum.Font.GothamBold
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Parent = header
    
    -- Active syncs counter
    local counter = Instance.new("TextLabel")
    counter.Name = "Counter"
    counter.Size = UDim2.new(0, 50, 1, 0)
    counter.Position = UDim2.new(1, -50, 0, 0)
    counter.BackgroundTransparency = 1
    counter.Text = "0 active"
    counter.TextColor3 = COLORS.TEXT_DIM
    counter.TextSize = 11
    counter.Font = Enum.Font.Gotham
    counter.TextXAlignment = Enum.TextXAlignment.Right
    counter.Parent = header
    ObjectSyncOverlay.counterLabel = counter
    
    return header
end

-- Create selection panel (shows status of selected object)
function ObjectSyncOverlay.createSelectionPanel(parent)
    local panel = Instance.new("Frame")
    panel.Name = "SelectionPanel"
    panel.Size = UDim2.new(1, 0, 0, 70)
    panel.BackgroundColor3 = COLORS.BACKGROUND_HOVER
    panel.BorderSizePixel = 0
    panel.Parent = parent
    
    local padding = Instance.new("UIPadding")
    padding.PaddingTop = UDim.new(0, 10)
    padding.PaddingBottom = UDim.new(0, 10)
    padding.PaddingLeft = UDim.new(0, 12)
    padding.PaddingRight = UDim.new(0, 12)
    padding.Parent = panel
    
    -- "Selected Object" label
    local sectionLabel = Instance.new("TextLabel")
    sectionLabel.Name = "SectionLabel"
    sectionLabel.Size = UDim2.new(1, 0, 0, 14)
    sectionLabel.BackgroundTransparency = 1
    sectionLabel.Text = "SELECTED OBJECT"
    sectionLabel.TextColor3 = COLORS.TEXT_DIM
    sectionLabel.TextSize = 10
    sectionLabel.Font = Enum.Font.GothamBold
    sectionLabel.TextXAlignment = Enum.TextXAlignment.Left
    sectionLabel.Parent = panel
    
    -- Object name row
    local nameRow = Instance.new("Frame")
    nameRow.Name = "NameRow"
    nameRow.Size = UDim2.new(1, 0, 0, 20)
    nameRow.Position = UDim2.new(0, 0, 0, 16)
    nameRow.BackgroundTransparency = 1
    nameRow.Parent = panel
    
    -- Status indicator dot
    local statusDot = Instance.new("Frame")
    statusDot.Name = "StatusDot"
    statusDot.Size = UDim2.new(0, 10, 0, 10)
    statusDot.Position = UDim2.new(0, 0, 0.5, -5)
    statusDot.BackgroundColor3 = COLORS.IDLE
    statusDot.BorderSizePixel = 0
    statusDot.Parent = nameRow
    ObjectSyncOverlay.selectionDot = statusDot
    
    local dotCorner = Instance.new("UICorner")
    dotCorner.CornerRadius = UDim.new(1, 0)
    dotCorner.Parent = statusDot
    
    -- Object name
    local nameLabel = Instance.new("TextLabel")
    nameLabel.Name = "NameLabel"
    nameLabel.Size = UDim2.new(1, -20, 1, 0)
    nameLabel.Position = UDim2.new(0, 18, 0, 0)
    nameLabel.BackgroundTransparency = 1
    nameLabel.Text = "No selection"
    nameLabel.TextColor3 = COLORS.TEXT
    nameLabel.TextSize = 13
    nameLabel.Font = Enum.Font.GothamMedium
    nameLabel.TextXAlignment = Enum.TextXAlignment.Left
    nameLabel.TextTruncate = Enum.TextTruncate.AtEnd
    nameLabel.Parent = nameRow
    ObjectSyncOverlay.selectionName = nameLabel
    
    -- Path and status row
    local infoRow = Instance.new("Frame")
    infoRow.Name = "InfoRow"
    infoRow.Size = UDim2.new(1, 0, 0, 16)
    infoRow.Position = UDim2.new(0, 0, 0, 38)
    infoRow.BackgroundTransparency = 1
    infoRow.Parent = panel
    
    local pathLabel = Instance.new("TextLabel")
    pathLabel.Name = "PathLabel"
    pathLabel.Size = UDim2.new(0.65, 0, 1, 0)
    pathLabel.BackgroundTransparency = 1
    pathLabel.Text = ""
    pathLabel.TextColor3 = COLORS.TEXT_DIM
    pathLabel.TextSize = 10
    pathLabel.Font = Enum.Font.Gotham
    pathLabel.TextXAlignment = Enum.TextXAlignment.Left
    pathLabel.TextTruncate = Enum.TextTruncate.AtEnd
    pathLabel.Parent = infoRow
    ObjectSyncOverlay.selectionPath = pathLabel
    
    local statusLabel = Instance.new("TextLabel")
    statusLabel.Name = "StatusLabel"
    statusLabel.Size = UDim2.new(0.35, 0, 1, 0)
    statusLabel.Position = UDim2.new(0.65, 0, 0, 0)
    statusLabel.BackgroundTransparency = 1
    statusLabel.Text = ""
    statusLabel.TextColor3 = COLORS.IDLE
    statusLabel.TextSize = 10
    statusLabel.Font = Enum.Font.GothamMedium
    statusLabel.TextXAlignment = Enum.TextXAlignment.Right
    statusLabel.Parent = infoRow
    ObjectSyncOverlay.selectionStatus = statusLabel
    
    return panel
end

-- Create recent syncs section
function ObjectSyncOverlay.createRecentSyncsSection(parent)
    local section = Instance.new("Frame")
    section.Name = "RecentSyncsSection"
    section.Size = UDim2.new(1, 0, 1, -120) -- Take remaining space
    section.BackgroundTransparency = 1
    section.ClipsDescendants = true
    section.Parent = parent
    
    local padding = Instance.new("UIPadding")
    padding.PaddingTop = UDim.new(0, 8)
    padding.PaddingBottom = UDim.new(0, 8)
    padding.PaddingLeft = UDim.new(0, 12)
    padding.PaddingRight = UDim.new(0, 12)
    padding.Parent = section
    
    -- Section title
    local title = Instance.new("TextLabel")
    title.Name = "Title"
    title.Size = UDim2.new(1, 0, 0, 16)
    title.BackgroundTransparency = 1
    title.Text = "RECENT SYNCS"
    title.TextColor3 = COLORS.TEXT_DIM
    title.TextSize = 10
    title.Font = Enum.Font.GothamBold
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Parent = section
    
    -- Scrolling frame for sync entries
    local scrollFrame = Instance.new("ScrollingFrame")
    scrollFrame.Name = "SyncsList"
    scrollFrame.Size = UDim2.new(1, 0, 1, -20)
    scrollFrame.Position = UDim2.new(0, 0, 0, 20)
    scrollFrame.BackgroundTransparency = 1
    scrollFrame.BorderSizePixel = 0
    scrollFrame.ScrollBarThickness = 4
    scrollFrame.ScrollBarImageColor3 = Color3.fromRGB(80, 80, 80)
    scrollFrame.CanvasSize = UDim2.new(0, 0, 0, 0)
    scrollFrame.AutomaticCanvasSize = Enum.AutomaticSize.Y
    scrollFrame.Parent = section
    
    local listLayout = Instance.new("UIListLayout")
    listLayout.SortOrder = Enum.SortOrder.LayoutOrder
    listLayout.Padding = UDim.new(0, 4)
    listLayout.Parent = scrollFrame
    
    return section
end

-- Create a single sync entry row
function ObjectSyncOverlay.createSyncEntry(parent, index, instance, state, timestamp, direction)
    local entry = Instance.new("Frame")
    entry.Name = "Entry" .. index
    entry.Size = UDim2.new(1, 0, 0, 32)
    entry.BackgroundColor3 = COLORS.BACKGROUND
    entry.BorderSizePixel = 0
    entry.LayoutOrder = index
    entry.Parent = parent
    
    local entryCorner = Instance.new("UICorner")
    entryCorner.CornerRadius = UDim.new(0, 4)
    entryCorner.Parent = entry
    
    local entryPadding = Instance.new("UIPadding")
    entryPadding.PaddingLeft = UDim.new(0, 8)
    entryPadding.PaddingRight = UDim.new(0, 8)
    entryPadding.Parent = entry
    
    -- Direction arrow / state icon
    local stateIcon = Instance.new("TextLabel")
    stateIcon.Name = "StateIcon"
    stateIcon.Size = UDim2.new(0, 16, 1, 0)
    stateIcon.BackgroundTransparency = 1
    stateIcon.Text = getStateIcon(state)
    stateIcon.TextColor3 = getStateColor(state)
    stateIcon.TextSize = 12
    stateIcon.Font = Enum.Font.GothamBold
    stateIcon.Parent = entry
    
    -- Script icon
    local scriptIcon = Instance.new("TextLabel")
    scriptIcon.Name = "ScriptIcon"
    scriptIcon.Size = UDim2.new(0, 16, 1, 0)
    scriptIcon.Position = UDim2.new(0, 18, 0, 0)
    scriptIcon.BackgroundTransparency = 1
    scriptIcon.Text = getScriptIcon(instance)
    scriptIcon.TextSize = 12
    scriptIcon.Font = Enum.Font.Gotham
    scriptIcon.Parent = entry
    
    -- Object name
    local nameLabel = Instance.new("TextLabel")
    nameLabel.Name = "NameLabel"
    nameLabel.Size = UDim2.new(1, -100, 0, 14)
    nameLabel.Position = UDim2.new(0, 36, 0, 4)
    nameLabel.BackgroundTransparency = 1
    nameLabel.Text = instance and instance.Name or "Unknown"
    nameLabel.TextColor3 = COLORS.TEXT
    nameLabel.TextSize = 11
    nameLabel.Font = Enum.Font.GothamMedium
    nameLabel.TextXAlignment = Enum.TextXAlignment.Left
    nameLabel.TextTruncate = Enum.TextTruncate.AtEnd
    nameLabel.Parent = entry
    
    -- Path (smaller, below name)
    local pathLabel = Instance.new("TextLabel")
    pathLabel.Name = "PathLabel"
    pathLabel.Size = UDim2.new(1, -100, 0, 12)
    pathLabel.Position = UDim2.new(0, 36, 0, 17)
    pathLabel.BackgroundTransparency = 1
    pathLabel.Text = instance and getDisplayPath(instance) or ""
    pathLabel.TextColor3 = COLORS.TEXT_DIM
    pathLabel.TextSize = 9
    pathLabel.Font = Enum.Font.Gotham
    pathLabel.TextXAlignment = Enum.TextXAlignment.Left
    pathLabel.TextTruncate = Enum.TextTruncate.AtEnd
    pathLabel.Parent = entry
    
    -- Time label
    local timeLabel = Instance.new("TextLabel")
    timeLabel.Name = "TimeLabel"
    timeLabel.Size = UDim2.new(0, 50, 1, 0)
    timeLabel.Position = UDim2.new(1, -50, 0, 0)
    timeLabel.BackgroundTransparency = 1
    timeLabel.Text = formatTimeAgo(timestamp)
    timeLabel.TextColor3 = COLORS.TEXT_DIM
    timeLabel.TextSize = 9
    timeLabel.Font = Enum.Font.Gotham
    timeLabel.TextXAlignment = Enum.TextXAlignment.Right
    timeLabel.Parent = entry
    
    -- Hover effects
    entry.MouseEnter:Connect(function()
        entry.BackgroundColor3 = COLORS.BACKGROUND_HOVER
    end)
    
    entry.MouseLeave:Connect(function()
        entry.BackgroundColor3 = COLORS.BACKGROUND
    end)
    
    -- Click to select object
    local button = Instance.new("TextButton")
    button.Name = "ClickArea"
    button.Size = UDim2.new(1, 0, 1, 0)
    button.BackgroundTransparency = 1
    button.Text = ""
    button.Parent = entry
    
    button.MouseButton1Click:Connect(function()
        if instance and instance.Parent then
            Selection:Set({instance})
        end
    end)
    
    return entry
end

-- Update the recent syncs display
function ObjectSyncOverlay.updateRecentSyncsDisplay()
    if not ObjectSyncOverlay.recentSyncsFrame then return end
    
    -- Clear existing entries
    for _, child in ipairs(ObjectSyncOverlay.recentSyncsFrame:GetChildren()) do
        if child:IsA("Frame") then
            child:Destroy()
        end
    end
    
    -- Add entries (most recent first)
    for i, syncData in ipairs(ObjectSyncOverlay.recentSyncs) do
        if i > ObjectSyncOverlay.CONFIG.MAX_RECENT_SYNCS then break end
        
        ObjectSyncOverlay.createSyncEntry(
            ObjectSyncOverlay.recentSyncsFrame,
            i,
            syncData.instance,
            syncData.state,
            syncData.timestamp,
            syncData.direction
        )
    end
    
    -- Update counter
    local activeSyncs = 0
    for _, data in pairs(ObjectSyncOverlay.objectStates) do
        if data.state == SYNC_STATE.SYNCING_TO_DISK or data.state == SYNC_STATE.SYNCING_FROM_DISK then
            activeSyncs += 1
        end
    end
    
    if ObjectSyncOverlay.counterLabel then
        ObjectSyncOverlay.counterLabel.Text = activeSyncs .. " active"
        ObjectSyncOverlay.counterLabel.TextColor3 = activeSyncs > 0 and COLORS.SYNCING_TO_DISK or COLORS.TEXT_DIM
    end
end

-- Update selection panel based on current Selection
function ObjectSyncOverlay.updateSelectionPanel()
    local selected = Selection:Get()
    
    if #selected == 0 or not selected[1]:IsA("LuaSourceContainer") then
        -- No script selected
        ObjectSyncOverlay.selectionName.Text = "Select a script"
        ObjectSyncOverlay.selectionPath.Text = ""
        ObjectSyncOverlay.selectionStatus.Text = ""
        ObjectSyncOverlay.selectionDot.BackgroundColor3 = COLORS.IDLE
        return
    end
    
    local instance = selected[1]
    local stateData = ObjectSyncOverlay.objectStates[instance]
    
    ObjectSyncOverlay.selectionName.Text = getScriptIcon(instance) .. " " .. instance.Name
    ObjectSyncOverlay.selectionPath.Text = getDisplayPath(instance)
    
    if stateData then
        ObjectSyncOverlay.selectionStatus.Text = getStateIcon(stateData.state) .. " " .. stateData.state
        ObjectSyncOverlay.selectionStatus.TextColor3 = getStateColor(stateData.state)
        ObjectSyncOverlay.selectionDot.BackgroundColor3 = getStateColor(stateData.state)
    else
        ObjectSyncOverlay.selectionStatus.Text = "Not synced yet"
        ObjectSyncOverlay.selectionStatus.TextColor3 = COLORS.IDLE
        ObjectSyncOverlay.selectionDot.BackgroundColor3 = COLORS.IDLE
    end
end

-- Setup selection listener
function ObjectSyncOverlay.setupSelectionListener()
    if ObjectSyncOverlay.selectionConnection then
        ObjectSyncOverlay.selectionConnection:Disconnect()
    end
    
    ObjectSyncOverlay.selectionConnection = Selection.SelectionChanged:Connect(function()
        ObjectSyncOverlay.updateSelectionPanel()
    end)
end

-- Start the update loop
-- Start the update loop
function ObjectSyncOverlay.startUpdateLoop()
    if ObjectSyncOverlay.updateConnection then
        ObjectSyncOverlay.updateConnection:Disconnect()
    end
    
    local lastUpdate = 0
    
    ObjectSyncOverlay.updateConnection = RunService.Heartbeat:Connect(function(dt)
        local now = os.time()
        
        -- Update UI and process timeouts every 1 second
        if now - lastUpdate >= 1 then
            lastUpdate = now
            
            -- Check visibility: support both embedded (mainFrame) and standalone (widget) modes
            local isVisible = false
            if ObjectSyncOverlay.widget then
                isVisible = ObjectSyncOverlay.widget.Enabled
            elseif ObjectSyncOverlay.mainFrame then
                isVisible = ObjectSyncOverlay.mainFrame.Visible
            end
            
            if not isVisible then
                return
            end
            
            local stateChanged = false
            
            -- Clean up old "synced" states that have timed out
            for instance, data in pairs(ObjectSyncOverlay.objectStates) do
                if data.state == SYNC_STATE.SYNCED then
                    local elapsed = now - data.timestamp
                    if elapsed > ObjectSyncOverlay.CONFIG.SYNC_INDICATOR_TIMEOUT then
                        data.state = SYNC_STATE.IDLE
                        stateChanged = true
                    end
                end
            end
            
            -- Always update displays to keep "time ago" labels fresh
            ObjectSyncOverlay.updateSelectionPanel()
            ObjectSyncOverlay.updateRecentSyncsDisplay()
        end
    end)
end

-- ==================== PUBLIC API ====================

-- Mark an object as starting to sync (to disk)
function ObjectSyncOverlay.onSyncToDiskStart(instance, message)
    if not instance or not instance:IsA("LuaSourceContainer") then return end
    
    ObjectSyncOverlay.objectStates[instance] = {
        state = SYNC_STATE.SYNCING_TO_DISK,
        timestamp = os.time(),
        message = message or "Pushing to disk...",
        direction = SYNC_DIRECTION.TO_DISK
    }
    
    ObjectSyncOverlay.syncingObjects[instance] = true
    ObjectSyncOverlay.updateSelectionPanel()
end

-- Mark an object as starting to sync (from disk)
function ObjectSyncOverlay.onSyncFromDiskStart(instance, message)
    if not instance or not instance:IsA("LuaSourceContainer") then return end
    
    ObjectSyncOverlay.objectStates[instance] = {
        state = SYNC_STATE.SYNCING_FROM_DISK,
        timestamp = os.time(),
        message = message or "Pulling from disk...",
        direction = SYNC_DIRECTION.FROM_DISK
    }
    
    ObjectSyncOverlay.syncingObjects[instance] = true
    ObjectSyncOverlay.updateSelectionPanel()
end

-- Mark an object as successfully synced
function ObjectSyncOverlay.onSyncComplete(instance, direction, message)
    if not instance then return end
    
    local syncData = {
        state = SYNC_STATE.SYNCED,
        timestamp = os.time(),
        message = message or "Synced",
        direction = direction or SYNC_DIRECTION.TO_DISK
    }
    
    ObjectSyncOverlay.objectStates[instance] = syncData
    ObjectSyncOverlay.syncingObjects[instance] = nil
    
    -- Add to recent syncs (insert at beginning for most recent first)
    table.insert(ObjectSyncOverlay.recentSyncs, 1, {
        instance = instance,
        state = SYNC_STATE.SYNCED,
        timestamp = os.time(),
        direction = direction or SYNC_DIRECTION.TO_DISK
    })
    
    -- Trim recent syncs list
    while #ObjectSyncOverlay.recentSyncs > ObjectSyncOverlay.CONFIG.MAX_RECENT_SYNCS do
        table.remove(ObjectSyncOverlay.recentSyncs)
    end
    
    ObjectSyncOverlay.updateRecentSyncsDisplay()
    ObjectSyncOverlay.updateSelectionPanel()
end

-- Mark an object sync as failed
function ObjectSyncOverlay.onSyncError(instance, direction, errorMessage)
    if not instance then return end
    
    local syncData = {
        state = SYNC_STATE.ERROR,
        timestamp = os.time(),
        message = errorMessage or "Sync failed",
        direction = direction or SYNC_DIRECTION.TO_DISK
    }
    
    ObjectSyncOverlay.objectStates[instance] = syncData
    ObjectSyncOverlay.syncingObjects[instance] = nil
    
    -- Add to recent syncs
    table.insert(ObjectSyncOverlay.recentSyncs, 1, {
        instance = instance,
        state = SYNC_STATE.ERROR,
        timestamp = os.time(),
        direction = direction or SYNC_DIRECTION.TO_DISK
    })
    
    -- Trim recent syncs list
    while #ObjectSyncOverlay.recentSyncs > ObjectSyncOverlay.CONFIG.MAX_RECENT_SYNCS do
        table.remove(ObjectSyncOverlay.recentSyncs)
    end
    
    ObjectSyncOverlay.updateRecentSyncsDisplay()
    ObjectSyncOverlay.updateSelectionPanel()
end

-- Batch sync start (for multiple objects)
function ObjectSyncOverlay.onBatchSyncStart(instances, direction)
    direction = direction or SYNC_DIRECTION.TO_DISK
    
    for _, instance in ipairs(instances) do
        if instance:IsA("LuaSourceContainer") then
            if direction == SYNC_DIRECTION.TO_DISK then
                ObjectSyncOverlay.onSyncToDiskStart(instance)
            else
                ObjectSyncOverlay.onSyncFromDiskStart(instance)
            end
        end
    end
end

-- Batch sync complete
function ObjectSyncOverlay.onBatchSyncComplete(instances, direction)
    direction = direction or SYNC_DIRECTION.TO_DISK
    
    for _, instance in ipairs(instances) do
        ObjectSyncOverlay.onSyncComplete(instance, direction)
    end
end

-- Clear object state (when object is removed)
function ObjectSyncOverlay.clearObjectState(instance)
    if not instance then return end
    ObjectSyncOverlay.objectStates[instance] = nil
    ObjectSyncOverlay.syncingObjects[instance] = nil
end

-- Get the sync state of an object
function ObjectSyncOverlay.getObjectState(instance)
    return ObjectSyncOverlay.objectStates[instance]
end

-- Get all currently syncing objects
function ObjectSyncOverlay.getSyncingObjects()
    local syncing = {}
    for instance, _ in pairs(ObjectSyncOverlay.syncingObjects) do
        if instance and instance.Parent then -- Only include existing objects
            table.insert(syncing, instance)
        end
    end
    return syncing
end

-- Clear all sync history
function ObjectSyncOverlay.clearHistory()
    ObjectSyncOverlay.recentSyncs = {}
    ObjectSyncOverlay.updateRecentSyncsDisplay()
end

-- Expose constants
ObjectSyncOverlay.SYNC_STATE = SYNC_STATE
ObjectSyncOverlay.SYNC_DIRECTION = SYNC_DIRECTION

-- Set visibility (for tab switching in MainWidget)
function ObjectSyncOverlay.setVisible(visible)
    if ObjectSyncOverlay.mainFrame then
        ObjectSyncOverlay.mainFrame.Visible = visible
    end
end

return ObjectSyncOverlay
