--[[
    StatusOverlay.lua - Real-time Sync Status GUI Overlay
    
    Provides a visual indicator in Roblox Studio showing:
    - Connection status to middleware
    - Sync operations in progress
    - Last sync timestamp
    - Error notifications
    - Sync history
]]

local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local StatusOverlay = {}

-- Constants
local STATUS = {
    DISCONNECTED = "Disconnected",
    CONNECTED = "Connected",
    SYNCING_TO_DISK = "Syncing to Disk",
    SYNCING_FROM_DISK = "Syncing from Disk",
    ERROR = "Error",
    IDLE = "Idle"
}

local COLORS = {
    DISCONNECTED = Color3.fromRGB(220, 53, 69),     -- Red
    CONNECTED = Color3.fromRGB(40, 167, 69),        -- Green
    SYNCING = Color3.fromRGB(255, 193, 7),          -- Yellow/Amber
    ERROR = Color3.fromRGB(220, 53, 69),            -- Red
    IDLE = Color3.fromRGB(108, 117, 125),           -- Gray
    BACKGROUND = Color3.fromRGB(30, 30, 30),        -- Dark background
    BACKGROUND_HOVER = Color3.fromRGB(45, 45, 45),  -- Hover background
    TEXT = Color3.fromRGB(255, 255, 255),           -- White text
    TEXT_DIM = Color3.fromRGB(170, 170, 170),       -- Dimmed text
}

-- State
StatusOverlay.widget = nil
StatusOverlay.mainFrame = nil
StatusOverlay.statusDot = nil
StatusOverlay.statusLabel = nil
StatusOverlay.detailsFrame = nil
StatusOverlay.historyFrame = nil
StatusOverlay.isExpanded = false
StatusOverlay.pulseConnection = nil

-- Current status tracking
StatusOverlay.currentStatus = STATUS.DISCONNECTED
StatusOverlay.lastSyncTime = nil
StatusOverlay.lastError = nil
StatusOverlay.syncHistory = {} -- { {type, timestamp, success, message}, ... }
StatusOverlay.MAX_HISTORY = 10

-- Counters for robust sync verification
StatusOverlay.syncStats = {
    totalPushes = 0,
    successfulPushes = 0,
    failedPushes = 0,
    totalPolls = 0,
    successfulPolls = 0,
    failedPolls = 0,
    changesReceived = 0,
    changesPushed = 0,
    lastPollTime = nil,
    lastPushTime = nil,
    consecutiveFailures = 0,
    maxConsecutiveFailures = 0
}

-- Helper function to format time ago
local function formatTimeAgo(timestamp)
    if not timestamp then return "Never" end
    local diff = os.time() - timestamp
    if diff < 5 then return "Just now"
    elseif diff < 60 then return diff .. "s ago"
    elseif diff < 3600 then return math.floor(diff / 60) .. "m ago"
    else return math.floor(diff / 3600) .. "h ago"
    end
end

-- Helper function to format timestamp
local function formatTimestamp(timestamp)
    if not timestamp then return "N/A" end
    return os.date("%H:%M:%S", timestamp)
end

-- Create the UI into a parent frame (for embedding in MainWidget)
function StatusOverlay.createFrame(parentFrame)
    if StatusOverlay.mainFrame then
        return StatusOverlay.mainFrame
    end
    
    -- Main container frame
    local mainFrame = Instance.new("Frame")
    mainFrame.Name = "StatusFrame"
    mainFrame.Size = UDim2.new(1, 0, 1, 0)
    mainFrame.BackgroundColor3 = COLORS.BACKGROUND
    mainFrame.BorderSizePixel = 0
    mainFrame.Parent = parentFrame
    StatusOverlay.mainFrame = mainFrame
    
    local mainCorner = Instance.new("UICorner")
    mainCorner.CornerRadius = UDim.new(0, 6)
    mainCorner.Parent = mainFrame
    
    -- Main content layout
    local mainLayout = Instance.new("UIListLayout")
    mainLayout.SortOrder = Enum.SortOrder.LayoutOrder
    mainLayout.Padding = UDim.new(0, 0)
    mainLayout.Parent = mainFrame
    
    -- Build the rest of the UI
    StatusOverlay._buildUI(mainFrame)
    
    return mainFrame
end

-- Legacy: Create as standalone dock widget (for backwards compatibility)
function StatusOverlay.create(pluginInstance)
    if StatusOverlay.widget then
        return StatusOverlay.widget
    end
    
    -- Create dock widget
    local widgetInfo = DockWidgetPluginGuiInfo.new(
        Enum.InitialDockState.Float,
        true,  -- Initially enabled (visible)
        false, -- Don't override previous enabled state
        220,   -- Default width
        48,    -- Default height (compact)
        180,   -- Minimum width
        40     -- Minimum height
    )
    
    StatusOverlay.widget = pluginInstance:CreateDockWidgetPluginGui("CustomSyncStatus", widgetInfo)
    StatusOverlay.widget.Title = "Sync Status"
    StatusOverlay.widget.Name = "CustomSyncStatus"
    StatusOverlay.widget.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    
    -- Use createFrame to build UI into the widget
    StatusOverlay.createFrame(StatusOverlay.widget)
    
    return StatusOverlay.widget
end

-- Internal: Build the UI components into mainFrame
function StatusOverlay._buildUI(mainFrame)
    
    -- Header bar (always visible, compact)
    local headerBar = Instance.new("Frame")
    headerBar.Name = "HeaderBar"
    headerBar.Size = UDim2.new(1, 0, 0, 44)
    headerBar.BackgroundTransparency = 1
    headerBar.LayoutOrder = 1
    headerBar.Parent = mainFrame
    
    local headerPadding = Instance.new("UIPadding")
    headerPadding.PaddingTop = UDim.new(0, 8)
    headerPadding.PaddingBottom = UDim.new(0, 8)
    headerPadding.PaddingLeft = UDim.new(0, 12)
    headerPadding.PaddingRight = UDim.new(0, 12)
    headerPadding.Parent = headerBar
    
    -- Status indicator dot
    local statusDot = Instance.new("Frame")
    statusDot.Name = "StatusDot"
    statusDot.Size = UDim2.new(0, 12, 0, 12)
    statusDot.Position = UDim2.new(0, 0, 0.5, -6)
    statusDot.BackgroundColor3 = COLORS.DISCONNECTED
    statusDot.BorderSizePixel = 0
    statusDot.Parent = headerBar
    StatusOverlay.statusDot = statusDot
    
    local dotCorner = Instance.new("UICorner")
    dotCorner.CornerRadius = UDim.new(1, 0) -- Circle
    dotCorner.Parent = statusDot
    
    -- Glow effect for the dot
    local dotGlow = Instance.new("ImageLabel")
    dotGlow.Name = "Glow"
    dotGlow.Size = UDim2.new(3, 0, 3, 0)
    dotGlow.Position = UDim2.new(0.5, 0, 0.5, 0)
    dotGlow.AnchorPoint = Vector2.new(0.5, 0.5)
    dotGlow.BackgroundTransparency = 1
    dotGlow.Image = "rbxassetid://5028857084" -- Radial gradient
    dotGlow.ImageColor3 = COLORS.DISCONNECTED
    dotGlow.ImageTransparency = 0.7
    dotGlow.Parent = statusDot
    
    -- Status text label
    local statusLabel = Instance.new("TextLabel")
    statusLabel.Name = "StatusLabel"
    statusLabel.Size = UDim2.new(1, -60, 1, 0)
    statusLabel.Position = UDim2.new(0, 24, 0, 0)
    statusLabel.BackgroundTransparency = 1
    statusLabel.Text = STATUS.DISCONNECTED
    statusLabel.TextColor3 = COLORS.TEXT
    statusLabel.TextSize = 14
    statusLabel.Font = Enum.Font.GothamMedium
    statusLabel.TextXAlignment = Enum.TextXAlignment.Left
    statusLabel.TextTruncate = Enum.TextTruncate.AtEnd
    statusLabel.Parent = headerBar
    StatusOverlay.statusLabel = statusLabel
    
    -- Last sync time label
    local timeLabel = Instance.new("TextLabel")
    timeLabel.Name = "TimeLabel"
    timeLabel.Size = UDim2.new(0, 50, 1, 0)
    timeLabel.Position = UDim2.new(1, -50, 0, 0)
    timeLabel.BackgroundTransparency = 1
    timeLabel.Text = "Never"
    timeLabel.TextColor3 = COLORS.TEXT_DIM
    timeLabel.TextSize = 11
    timeLabel.Font = Enum.Font.Gotham
    timeLabel.TextXAlignment = Enum.TextXAlignment.Right
    timeLabel.Parent = headerBar
    StatusOverlay.timeLabel = timeLabel
    
    -- Details panel (shows on hover/click)
    local detailsFrame = Instance.new("Frame")
    detailsFrame.Name = "DetailsFrame"
    detailsFrame.Size = UDim2.new(1, 0, 0, 0)
    detailsFrame.BackgroundColor3 = COLORS.BACKGROUND_HOVER
    detailsFrame.BorderSizePixel = 0
    detailsFrame.ClipsDescendants = true
    detailsFrame.LayoutOrder = 2
    detailsFrame.Visible = false
    detailsFrame.Parent = mainFrame
    StatusOverlay.detailsFrame = detailsFrame
    
    local detailsPadding = Instance.new("UIPadding")
    detailsPadding.PaddingTop = UDim.new(0, 8)
    detailsPadding.PaddingBottom = UDim.new(0, 8)
    detailsPadding.PaddingLeft = UDim.new(0, 12)
    detailsPadding.PaddingRight = UDim.new(0, 12)
    detailsPadding.Parent = detailsFrame
    
    local detailsLayout = Instance.new("UIListLayout")
    detailsLayout.SortOrder = Enum.SortOrder.LayoutOrder
    detailsLayout.Padding = UDim.new(0, 4)
    detailsLayout.Parent = detailsFrame
    
    -- Connection info
    StatusOverlay.connectionLabel = StatusOverlay.createDetailRow(detailsFrame, "ConnectionInfo", "Connection:", "N/A", 1)
    StatusOverlay.pollLabel = StatusOverlay.createDetailRow(detailsFrame, "PollInfo", "Last Poll:", "Never", 2)
    StatusOverlay.pushLabel = StatusOverlay.createDetailRow(detailsFrame, "PushInfo", "Last Push:", "Never", 3)
    StatusOverlay.statsLabel = StatusOverlay.createDetailRow(detailsFrame, "StatsInfo", "Stats:", "0/0 polls, 0/0 pushes", 4)
    
    -- Divider
    local divider = Instance.new("Frame")
    divider.Name = "Divider"
    divider.Size = UDim2.new(1, 0, 0, 1)
    divider.BackgroundColor3 = Color3.fromRGB(60, 60, 60)
    divider.BorderSizePixel = 0
    divider.LayoutOrder = 5
    divider.Parent = detailsFrame
    
    -- History section title
    local historyTitle = Instance.new("TextLabel")
    historyTitle.Name = "HistoryTitle"
    historyTitle.Size = UDim2.new(1, 0, 0, 18)
    historyTitle.BackgroundTransparency = 1
    historyTitle.Text = "Recent Activity"
    historyTitle.TextColor3 = COLORS.TEXT
    historyTitle.TextSize = 12
    historyTitle.Font = Enum.Font.GothamBold
    historyTitle.TextXAlignment = Enum.TextXAlignment.Left
    historyTitle.LayoutOrder = 6
    historyTitle.Parent = detailsFrame
    
    -- History container
    local historyFrame = Instance.new("Frame")
    historyFrame.Name = "HistoryFrame"
    historyFrame.Size = UDim2.new(1, 0, 0, 80)
    historyFrame.BackgroundTransparency = 1
    historyFrame.LayoutOrder = 7
    historyFrame.Parent = detailsFrame
    StatusOverlay.historyFrame = historyFrame
    
    local historyLayout = Instance.new("UIListLayout")
    historyLayout.SortOrder = Enum.SortOrder.LayoutOrder
    historyLayout.Padding = UDim.new(0, 2)
    historyLayout.Parent = historyFrame
    
    -- Setup expand/collapse on click
    headerBar.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 then
            StatusOverlay.toggleExpanded()
        end
    end)
    
    -- Hover effects
    headerBar.MouseEnter:Connect(function()
        mainFrame.BackgroundColor3 = COLORS.BACKGROUND_HOVER
    end)
    
    headerBar.MouseLeave:Connect(function()
        if not StatusOverlay.isExpanded then
            mainFrame.BackgroundColor3 = COLORS.BACKGROUND
        end
    end)
    
    -- Start update loop for time labels
    StatusOverlay.startUpdateLoop()
end

-- Helper to create a detail row
function StatusOverlay.createDetailRow(parent, name, labelText, valueText, layoutOrder)
    local row = Instance.new("Frame")
    row.Name = name
    row.Size = UDim2.new(1, 0, 0, 16)
    row.BackgroundTransparency = 1
    row.LayoutOrder = layoutOrder
    row.Parent = parent
    
    local label = Instance.new("TextLabel")
    label.Name = "Label"
    label.Size = UDim2.new(0.4, 0, 1, 0)
    label.BackgroundTransparency = 1
    label.Text = labelText
    label.TextColor3 = COLORS.TEXT_DIM
    label.TextSize = 11
    label.Font = Enum.Font.Gotham
    label.TextXAlignment = Enum.TextXAlignment.Left
    label.Parent = row
    
    local value = Instance.new("TextLabel")
    value.Name = "Value"
    value.Size = UDim2.new(0.6, 0, 1, 0)
    value.Position = UDim2.new(0.4, 0, 0, 0)
    value.BackgroundTransparency = 1
    value.Text = valueText
    value.TextColor3 = COLORS.TEXT
    value.TextSize = 11
    value.Font = Enum.Font.GothamMedium
    value.TextXAlignment = Enum.TextXAlignment.Left
    value.TextTruncate = Enum.TextTruncate.AtEnd
    value.Parent = row
    
    return value
end

-- Toggle expanded state
function StatusOverlay.toggleExpanded()
    StatusOverlay.isExpanded = not StatusOverlay.isExpanded
    
    if StatusOverlay.isExpanded then
        StatusOverlay.detailsFrame.Visible = true
        local tweenInfo = TweenInfo.new(0.2, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
        local tween = TweenService:Create(StatusOverlay.detailsFrame, tweenInfo, {Size = UDim2.new(1, 0, 0, 160)})
        tween:Play()
        StatusOverlay.mainFrame.BackgroundColor3 = COLORS.BACKGROUND_HOVER
    else
        local tweenInfo = TweenInfo.new(0.2, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
        local tween = TweenService:Create(StatusOverlay.detailsFrame, tweenInfo, {Size = UDim2.new(1, 0, 0, 0)})
        tween:Play()
        tween.Completed:Connect(function()
            if not StatusOverlay.isExpanded then
                StatusOverlay.detailsFrame.Visible = false
            end
        end)
        StatusOverlay.mainFrame.BackgroundColor3 = COLORS.BACKGROUND
    end
end

-- Update the status display
function StatusOverlay.setStatus(status, message)
    StatusOverlay.currentStatus = status
    
    local color = COLORS.IDLE
    local displayText = status
    
    if status == STATUS.DISCONNECTED then
        color = COLORS.DISCONNECTED
        displayText = "⚠ " .. status
    elseif status == STATUS.CONNECTED or status == STATUS.IDLE then
        color = COLORS.CONNECTED
        displayText = "✓ " .. (message or status)
    elseif status == STATUS.SYNCING_TO_DISK or status == STATUS.SYNCING_FROM_DISK then
        color = COLORS.SYNCING
        displayText = "↻ " .. status
        StatusOverlay.startPulse()
    elseif status == STATUS.ERROR then
        color = COLORS.ERROR
        displayText = "✕ " .. (message or status)
    end
    
    if StatusOverlay.statusDot then
        StatusOverlay.statusDot.BackgroundColor3 = color
        local glow = StatusOverlay.statusDot:FindFirstChild("Glow")
        if glow then
            glow.ImageColor3 = color
        end
    end
    
    if StatusOverlay.statusLabel then
        StatusOverlay.statusLabel.Text = displayText
    end
    
    -- Stop pulse if not syncing
    if status ~= STATUS.SYNCING_TO_DISK and status ~= STATUS.SYNCING_FROM_DISK then
        StatusOverlay.stopPulse()
    end
end

-- Pulse animation for syncing state
function StatusOverlay.startPulse()
    if StatusOverlay.pulseConnection then return end
    
    local t = 0
    StatusOverlay.pulseConnection = RunService.Heartbeat:Connect(function(dt)
        t += dt * 4
        local alpha = (math.sin(t) + 1) / 2
        if StatusOverlay.statusDot then
            local glow = StatusOverlay.statusDot:FindFirstChild("Glow")
            if glow then
                glow.ImageTransparency = 0.5 + alpha * 0.4
            end
        end
    end)
end

function StatusOverlay.stopPulse()
    if StatusOverlay.pulseConnection then
        StatusOverlay.pulseConnection:Disconnect()
        StatusOverlay.pulseConnection = nil
    end
    -- Reset glow
    if StatusOverlay.statusDot then
        local glow = StatusOverlay.statusDot:FindFirstChild("Glow")
        if glow then
            glow.ImageTransparency = 0.7
        end
    end
end

-- Record a sync event
function StatusOverlay.recordEvent(eventType, success, message)
    local event = {
        type = eventType,
        timestamp = os.time(),
        success = success,
        message = message or ""
    }
    
    table.insert(StatusOverlay.syncHistory, 1, event)
    
    -- Trim history
    while #StatusOverlay.syncHistory > StatusOverlay.MAX_HISTORY do
        table.remove(StatusOverlay.syncHistory)
    end
    
    StatusOverlay.lastSyncTime = os.time()
    
    -- Update stats
    if eventType == "poll" then
        StatusOverlay.syncStats.totalPolls += 1
        StatusOverlay.syncStats.lastPollTime = os.time()
        if success then
            StatusOverlay.syncStats.successfulPolls += 1
            StatusOverlay.syncStats.consecutiveFailures = 0
        else
            StatusOverlay.syncStats.failedPolls += 1
            StatusOverlay.syncStats.consecutiveFailures += 1
            StatusOverlay.syncStats.maxConsecutiveFailures = math.max(
                StatusOverlay.syncStats.maxConsecutiveFailures,
                StatusOverlay.syncStats.consecutiveFailures
            )
        end
    elseif eventType == "push" then
        StatusOverlay.syncStats.totalPushes += 1
        StatusOverlay.syncStats.lastPushTime = os.time()
        if success then
            StatusOverlay.syncStats.successfulPushes += 1
            StatusOverlay.syncStats.consecutiveFailures = 0
        else
            StatusOverlay.syncStats.failedPushes += 1
            StatusOverlay.syncStats.consecutiveFailures += 1
            StatusOverlay.syncStats.maxConsecutiveFailures = math.max(
                StatusOverlay.syncStats.maxConsecutiveFailures,
                StatusOverlay.syncStats.consecutiveFailures
            )
        end
    elseif eventType == "changes_received" then
        local count = tonumber(message) or 0
        StatusOverlay.syncStats.changesReceived += count
    elseif eventType == "changes_pushed" then
        local count = tonumber(message) or 0
        StatusOverlay.syncStats.changesPushed += count
    end
    
    StatusOverlay.updateHistoryDisplay()
    StatusOverlay.updateDetailsDisplay()
end

-- Update the history display
function StatusOverlay.updateHistoryDisplay()
    if not StatusOverlay.historyFrame then return end
    
    -- Clear existing entries
    for _, child in ipairs(StatusOverlay.historyFrame:GetChildren()) do
        if child:IsA("Frame") then
            child:Destroy()
        end
    end
    
    -- Add history entries (max 5 visible)
    for i, event in ipairs(StatusOverlay.syncHistory) do
        if i > 5 then break end
        
        local entry = Instance.new("Frame")
        entry.Name = "Entry" .. i
        entry.Size = UDim2.new(1, 0, 0, 14)
        entry.BackgroundTransparency = 1
        entry.LayoutOrder = i
        entry.Parent = StatusOverlay.historyFrame
        
        local icon = event.success and "✓" or "✕"
        local iconColor = event.success and COLORS.CONNECTED or COLORS.ERROR
        
        local iconLabel = Instance.new("TextLabel")
        iconLabel.Name = "Icon"
        iconLabel.Size = UDim2.new(0, 14, 1, 0)
        iconLabel.BackgroundTransparency = 1
        iconLabel.Text = icon
        iconLabel.TextColor3 = iconColor
        iconLabel.TextSize = 10
        iconLabel.Font = Enum.Font.GothamBold
        iconLabel.Parent = entry
        
        local typeLabel = Instance.new("TextLabel")
        typeLabel.Name = "Type"
        typeLabel.Size = UDim2.new(0, 50, 1, 0)
        typeLabel.Position = UDim2.new(0, 16, 0, 0)
        typeLabel.BackgroundTransparency = 1
        typeLabel.Text = event.type:sub(1, 1):upper() .. event.type:sub(2)
        typeLabel.TextColor3 = COLORS.TEXT_DIM
        typeLabel.TextSize = 10
        typeLabel.Font = Enum.Font.Gotham
        typeLabel.TextXAlignment = Enum.TextXAlignment.Left
        typeLabel.Parent = entry
        
        local msgLabel = Instance.new("TextLabel")
        msgLabel.Name = "Message"
        msgLabel.Size = UDim2.new(1, -110, 1, 0)
        msgLabel.Position = UDim2.new(0, 68, 0, 0)
        msgLabel.BackgroundTransparency = 1
        msgLabel.Text = event.message
        msgLabel.TextColor3 = COLORS.TEXT
        msgLabel.TextSize = 10
        msgLabel.Font = Enum.Font.Gotham
        msgLabel.TextXAlignment = Enum.TextXAlignment.Left
        msgLabel.TextTruncate = Enum.TextTruncate.AtEnd
        msgLabel.Parent = entry
        
        local timeLabel = Instance.new("TextLabel")
        timeLabel.Name = "Time"
        timeLabel.Size = UDim2.new(0, 40, 1, 0)
        timeLabel.Position = UDim2.new(1, -40, 0, 0)
        timeLabel.BackgroundTransparency = 1
        timeLabel.Text = formatTimeAgo(event.timestamp)
        timeLabel.TextColor3 = COLORS.TEXT_DIM
        timeLabel.TextSize = 9
        timeLabel.Font = Enum.Font.Gotham
        timeLabel.TextXAlignment = Enum.TextXAlignment.Right
        timeLabel.Parent = entry
    end
end

-- Update the details display
function StatusOverlay.updateDetailsDisplay()
    local stats = StatusOverlay.syncStats
    
    if StatusOverlay.connectionLabel then
        local connected = stats.consecutiveFailures < 3
        StatusOverlay.connectionLabel.Text = connected and "✓ Online" or "✕ Offline (" .. stats.consecutiveFailures .. " failures)"
        StatusOverlay.connectionLabel.TextColor3 = connected and COLORS.CONNECTED or COLORS.ERROR
    end
    
    if StatusOverlay.pollLabel then
        StatusOverlay.pollLabel.Text = formatTimeAgo(stats.lastPollTime)
    end
    
    if StatusOverlay.pushLabel then
        StatusOverlay.pushLabel.Text = formatTimeAgo(stats.lastPushTime)
    end
    
    if StatusOverlay.statsLabel then
        StatusOverlay.statsLabel.Text = string.format(
            "%d/%d polls, %d/%d pushes",
            stats.successfulPolls, stats.totalPolls,
            stats.successfulPushes, stats.totalPushes
        )
    end
end

-- Update loop for time-based displays
function StatusOverlay.startUpdateLoop()
    task.spawn(function()
        -- Keep running while mainFrame exists (works for both embedded and standalone modes)
        while StatusOverlay.mainFrame or StatusOverlay.widget do
            task.wait(1)
            
            -- Update time label
            if StatusOverlay.timeLabel then
                StatusOverlay.timeLabel.Text = formatTimeAgo(StatusOverlay.lastSyncTime)
            end
            
            -- Update details if expanded
            if StatusOverlay.isExpanded then
                StatusOverlay.updateDetailsDisplay()
                StatusOverlay.updateHistoryDisplay()
            end
        end
    end)
end

-- Convenience methods for status updates

-- Call when poll starts
function StatusOverlay.onPollStart()
    StatusOverlay.setStatus(STATUS.SYNCING_FROM_DISK, "Polling...")
end

-- Call when poll succeeds with changes
function StatusOverlay.onPollSuccess(changeCount)
    if changeCount and changeCount > 0 then
        StatusOverlay.recordEvent("poll", true, changeCount .. " changes")
        StatusOverlay.recordEvent("changes_received", true, tostring(changeCount))
        StatusOverlay.setStatus(STATUS.CONNECTED, "Synced " .. changeCount .. " changes")
    else
        StatusOverlay.recordEvent("poll", true, "No changes")
        StatusOverlay.setStatus(STATUS.CONNECTED, "In Sync")
    end
end

-- Call when poll fails
function StatusOverlay.onPollError(errorMsg)
    StatusOverlay.recordEvent("poll", false, errorMsg or "Connection failed")
    StatusOverlay.lastError = errorMsg
    
    -- Only show disconnected after multiple failures
    if StatusOverlay.syncStats.consecutiveFailures >= 3 then
        StatusOverlay.setStatus(STATUS.DISCONNECTED, "Lost connection")
    else
        StatusOverlay.setStatus(STATUS.ERROR, errorMsg)
    end
end

-- Call when push starts
function StatusOverlay.onPushStart(scriptCount)
    StatusOverlay.setStatus(STATUS.SYNCING_TO_DISK, "Pushing " .. (scriptCount or "?") .. " files...")
end

-- Call when push succeeds
function StatusOverlay.onPushSuccess(scriptCount, mode)
    mode = mode or "Sync"
    scriptCount = scriptCount or 0
    StatusOverlay.recordEvent("push", true, mode .. ": " .. scriptCount .. " files")
    StatusOverlay.recordEvent("changes_pushed", true, tostring(scriptCount))
    StatusOverlay.setStatus(STATUS.CONNECTED, mode .. " complete")
    
    -- Reset consecutive failures on success
    StatusOverlay.syncStats.consecutiveFailures = 0
end

-- Call when push fails
function StatusOverlay.onPushError(errorMsg, attempt, maxAttempts)
    local msg = errorMsg or "Push failed"
    if attempt and maxAttempts then
        msg = msg .. " (attempt " .. attempt .. "/" .. maxAttempts .. ")"
    end
    StatusOverlay.recordEvent("push", false, msg)
    StatusOverlay.lastError = msg
    StatusOverlay.setStatus(STATUS.ERROR, msg)
end

-- Get connection status (for external use)
function StatusOverlay.isConnected()
    return StatusOverlay.syncStats.consecutiveFailures < 3
end

-- Get sync statistics (for debugging/verification)
function StatusOverlay.getStats()
    return StatusOverlay.syncStats
end

-- Reset stats (for testing)
function StatusOverlay.resetStats()
    StatusOverlay.syncStats = {
        totalPushes = 0,
        successfulPushes = 0,
        failedPushes = 0,
        totalPolls = 0,
        successfulPolls = 0,
        failedPolls = 0,
        changesReceived = 0,
        changesPushed = 0,
        lastPollTime = nil,
        lastPushTime = nil,
        consecutiveFailures = 0,
        maxConsecutiveFailures = 0
    }
    StatusOverlay.syncHistory = {}
    StatusOverlay.updateDetailsDisplay()
    StatusOverlay.updateHistoryDisplay()
end

-- Expose status constants
StatusOverlay.STATUS = STATUS

-- Set visibility (for tab switching in MainWidget)
function StatusOverlay.setVisible(visible)
    if StatusOverlay.mainFrame then
        StatusOverlay.mainFrame.Visible = visible
    end
end

return StatusOverlay
