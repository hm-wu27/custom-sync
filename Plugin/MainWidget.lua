--[[
    MainWidget.lua - Central Plugin UI Window
    
    Provides a single unified window with tabs for all Custom Sync functionality:
    - Home: Sync toggle, Push to Disk, connection summary
    - Status: Detailed sync logs and status (StatusOverlay)
    - Objects: Per-object sync status (ObjectSyncOverlay)
    - Settings: Host/Port configuration (SettingsUI)
]]

local Config = require(script.Parent.Config)
local StatusOverlay = require(script.Parent.StatusOverlay)
local ObjectSyncOverlay = require(script.Parent.ObjectSyncOverlay)
local SettingsUI = require(script.Parent.SettingsUI)

local MainWidget = {}

-- Colors
local COLORS = {
    BACKGROUND = Color3.fromRGB(35, 35, 35),
    HEADER_BG = Color3.fromRGB(25, 25, 25),
    TAB_BG = Color3.fromRGB(45, 45, 45),
    TAB_ACTIVE = Color3.fromRGB(0, 162, 255),
    TAB_HOVER = Color3.fromRGB(55, 55, 55),
    TEXT = Color3.fromRGB(255, 255, 255),
    TEXT_DIM = Color3.fromRGB(180, 180, 180),
    TEXT_MUTED = Color3.fromRGB(120, 120, 120),
    SUCCESS = Color3.fromRGB(40, 167, 69),
    WARNING = Color3.fromRGB(255, 193, 7),
    DANGER = Color3.fromRGB(220, 53, 69),
    PRIMARY = Color3.fromRGB(0, 162, 255),
    PRIMARY_HOVER = Color3.fromRGB(0, 140, 220),
    TOGGLE_ON = Color3.fromRGB(40, 167, 69),
    TOGGLE_OFF = Color3.fromRGB(108, 117, 125),
}

-- Tab definitions
local TABS = {
    { id = "home", label = "🏠 Home", icon = "🏠" },
    { id = "status", label = "📊 Status", icon = "📊" },
    { id = "objects", label = "📁 Objects", icon = "📁" },
    { id = "settings", label = "⚙️ Settings", icon = "⚙️" },
}

-- State
MainWidget.widget = nil
MainWidget.mainFrame = nil
MainWidget.contentFrame = nil
MainWidget.tabButtons = {}
MainWidget.tabContents = {}
MainWidget.currentTab = "home"

-- Callbacks (set by Main.server.lua)
MainWidget.onToggleSync = nil
MainWidget.onPushToDisk = nil
MainWidget.onSettingsSaved = nil

-- Sync state (updated by Main.server.lua)
MainWidget.isSyncEnabled = false

-- UI References for Home tab
MainWidget.toggleButton = nil
MainWidget.toggleStatusLabel = nil
MainWidget.connectionLabel = nil

-- Create the main widget
function MainWidget.create(pluginInstance)
    if MainWidget.widget then
        return MainWidget.widget
    end
    
    -- Create dock widget
    local widgetInfo = DockWidgetPluginGuiInfo.new(
        Enum.InitialDockState.Float,
        false, -- Initially hidden
        false, -- Don't override previous enabled state
        380,   -- Default width
        450,   -- Default height
        300,   -- Minimum width
        350    -- Minimum height
    )
    
    MainWidget.widget = pluginInstance:CreateDockWidgetPluginGui("CustomSyncMain", widgetInfo)
    MainWidget.widget.Title = "Custom Sync"
    MainWidget.widget.Name = "CustomSyncMain"
    MainWidget.widget.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    
    -- Build the UI
    MainWidget._buildUI()
    
    return MainWidget.widget
end

-- Build the main UI structure
function MainWidget._buildUI()
    -- Main container
    local mainFrame = Instance.new("Frame")
    mainFrame.Name = "MainFrame"
    mainFrame.Size = UDim2.new(1, 0, 1, 0)
    mainFrame.BackgroundColor3 = COLORS.BACKGROUND
    mainFrame.BorderSizePixel = 0
    mainFrame.Parent = MainWidget.widget
    MainWidget.mainFrame = mainFrame
    
    -- Header with title
    local header = Instance.new("Frame")
    header.Name = "Header"
    header.Size = UDim2.new(1, 0, 0, 45)
    header.BackgroundColor3 = COLORS.HEADER_BG
    header.BorderSizePixel = 0
    header.Parent = mainFrame
    
    local headerTitle = Instance.new("TextLabel")
    headerTitle.Name = "Title"
    headerTitle.Size = UDim2.new(1, -24, 1, 0)
    headerTitle.Position = UDim2.new(0, 12, 0, 0)
    headerTitle.BackgroundTransparency = 1
    headerTitle.Text = "🔄 Custom Sync"
    headerTitle.TextColor3 = COLORS.TEXT
    headerTitle.TextSize = 18
    headerTitle.Font = Enum.Font.GothamBold
    headerTitle.TextXAlignment = Enum.TextXAlignment.Left
    headerTitle.Parent = header
    
    -- Tab bar
    local tabBar = Instance.new("Frame")
    tabBar.Name = "TabBar"
    tabBar.Size = UDim2.new(1, 0, 0, 36)
    tabBar.Position = UDim2.new(0, 0, 0, 45)
    tabBar.BackgroundColor3 = COLORS.TAB_BG
    tabBar.BorderSizePixel = 0
    tabBar.Parent = mainFrame
    
    local tabLayout = Instance.new("UIListLayout")
    tabLayout.FillDirection = Enum.FillDirection.Horizontal
    tabLayout.SortOrder = Enum.SortOrder.LayoutOrder
    tabLayout.Padding = UDim.new(0, 0)
    tabLayout.Parent = tabBar
    
    -- Create tab buttons
    for i, tabDef in ipairs(TABS) do
        local tabButton = MainWidget._createTabButton(tabBar, tabDef, i)
        MainWidget.tabButtons[tabDef.id] = tabButton
    end
    
    -- Content area
    local contentFrame = Instance.new("Frame")
    contentFrame.Name = "ContentFrame"
    contentFrame.Size = UDim2.new(1, 0, 1, -81) -- Below header and tab bar
    contentFrame.Position = UDim2.new(0, 0, 0, 81)
    contentFrame.BackgroundColor3 = COLORS.BACKGROUND
    contentFrame.BorderSizePixel = 0
    contentFrame.ClipsDescendants = true
    contentFrame.Parent = mainFrame
    MainWidget.contentFrame = contentFrame
    
    -- Create tab content containers
    for _, tabDef in ipairs(TABS) do
        local container = Instance.new("Frame")
        container.Name = tabDef.id .. "Content"
        container.Size = UDim2.new(1, 0, 1, 0)
        container.BackgroundTransparency = 1
        container.Visible = (tabDef.id == "home")
        container.Parent = contentFrame
        MainWidget.tabContents[tabDef.id] = container
    end
    
    -- Build individual tab contents
    MainWidget._buildHomeTab(MainWidget.tabContents["home"])
    StatusOverlay.createFrame(MainWidget.tabContents["status"])
    ObjectSyncOverlay.createFrame(MainWidget.tabContents["objects"])
    SettingsUI.createFrame(MainWidget.tabContents["settings"])
    
    -- Wire up settings saved callback
    SettingsUI.onSettingsSaved = function(host, port)
        if MainWidget.onSettingsSaved then
            MainWidget.onSettingsSaved(host, port)
        end
        -- Update connection label on home tab
        MainWidget._updateConnectionLabel()
    end
    
    -- Set initial tab
    MainWidget.switchTab("home")
end

-- Create a tab button
function MainWidget._createTabButton(parent, tabDef, layoutOrder)
    local button = Instance.new("TextButton")
    button.Name = tabDef.id .. "Tab"
    button.Size = UDim2.new(0.25, 0, 1, 0) -- 4 tabs, each 25%
    button.BackgroundColor3 = COLORS.TAB_BG
    button.BorderSizePixel = 0
    button.Text = tabDef.label
    button.TextColor3 = COLORS.TEXT_DIM
    button.TextSize = 12
    button.Font = Enum.Font.GothamMedium
    button.LayoutOrder = layoutOrder
    button.Parent = parent
    
    -- Active indicator (bottom line)
    local indicator = Instance.new("Frame")
    indicator.Name = "Indicator"
    indicator.Size = UDim2.new(1, 0, 0, 3)
    indicator.Position = UDim2.new(0, 0, 1, -3)
    indicator.BackgroundColor3 = COLORS.TAB_ACTIVE
    indicator.BorderSizePixel = 0
    indicator.Visible = (tabDef.id == "home") -- First tab active by default
    indicator.Parent = button
    
    -- Hover effects
    button.MouseEnter:Connect(function()
        if MainWidget.currentTab ~= tabDef.id then
            button.BackgroundColor3 = COLORS.TAB_HOVER
        end
    end)
    
    button.MouseLeave:Connect(function()
        if MainWidget.currentTab ~= tabDef.id then
            button.BackgroundColor3 = COLORS.TAB_BG
        end
    end)
    
    -- Click handler
    button.MouseButton1Click:Connect(function()
        MainWidget.switchTab(tabDef.id)
    end)
    
    return button
end

-- Switch to a different tab
function MainWidget.switchTab(tabId)
    MainWidget.currentTab = tabId
    
    -- Update tab buttons
    for id, button in pairs(MainWidget.tabButtons) do
        local indicator = button:FindFirstChild("Indicator")
        if id == tabId then
            button.BackgroundColor3 = COLORS.TAB_BG
            button.TextColor3 = COLORS.TEXT
            if indicator then indicator.Visible = true end
        else
            button.BackgroundColor3 = COLORS.TAB_BG
            button.TextColor3 = COLORS.TEXT_DIM
            if indicator then indicator.Visible = false end
        end
    end
    
    -- Update content visibility
    for id, container in pairs(MainWidget.tabContents) do
        container.Visible = (id == tabId)
    end
    
    -- Call setVisible on overlays for proper state updates
    StatusOverlay.setVisible(tabId == "status")
    ObjectSyncOverlay.setVisible(tabId == "objects")
    SettingsUI.setVisible(tabId == "settings")
end

-- Build the Home tab content
function MainWidget._buildHomeTab(parent)
    local padding = Instance.new("UIPadding")
    padding.PaddingTop = UDim.new(0, 20)
    padding.PaddingBottom = UDim.new(0, 20)
    padding.PaddingLeft = UDim.new(0, 20)
    padding.PaddingRight = UDim.new(0, 20)
    padding.Parent = parent
    
    local layout = Instance.new("UIListLayout")
    layout.SortOrder = Enum.SortOrder.LayoutOrder
    layout.Padding = UDim.new(0, 16)
    layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
    layout.Parent = parent
    
    -- Sync Toggle Section
    local toggleSection = Instance.new("Frame")
    toggleSection.Name = "ToggleSection"
    toggleSection.Size = UDim2.new(1, 0, 0, 80)
    toggleSection.BackgroundColor3 = Color3.fromRGB(40, 40, 40)
    toggleSection.BorderSizePixel = 0
    toggleSection.LayoutOrder = 1
    toggleSection.Parent = parent
    
    local toggleCorner = Instance.new("UICorner")
    toggleCorner.CornerRadius = UDim.new(0, 8)
    toggleCorner.Parent = toggleSection
    
    local togglePadding = Instance.new("UIPadding")
    togglePadding.PaddingTop = UDim.new(0, 12)
    togglePadding.PaddingLeft = UDim.new(0, 16)
    togglePadding.PaddingRight = UDim.new(0, 16)
    togglePadding.Parent = toggleSection
    
    local toggleLabel = Instance.new("TextLabel")
    toggleLabel.Name = "Label"
    toggleLabel.Size = UDim2.new(1, 0, 0, 20)
    toggleLabel.BackgroundTransparency = 1
    toggleLabel.Text = "Background Sync"
    toggleLabel.TextColor3 = COLORS.TEXT
    toggleLabel.TextSize = 16
    toggleLabel.Font = Enum.Font.GothamBold
    toggleLabel.TextXAlignment = Enum.TextXAlignment.Left
    toggleLabel.Parent = toggleSection
    
    local toggleButton = Instance.new("TextButton")
    toggleButton.Name = "ToggleButton"
    toggleButton.Size = UDim2.new(1, 0, 0, 40)
    toggleButton.Position = UDim2.new(0, 0, 0, 28)
    toggleButton.BackgroundColor3 = COLORS.TOGGLE_OFF
    toggleButton.BorderSizePixel = 0
    toggleButton.Text = "⏸ Sync Disabled"
    toggleButton.TextColor3 = COLORS.TEXT
    toggleButton.TextSize = 14
    toggleButton.Font = Enum.Font.GothamBold
    toggleButton.Parent = toggleSection
    MainWidget.toggleButton = toggleButton
    
    local toggleBtnCorner = Instance.new("UICorner")
    toggleBtnCorner.CornerRadius = UDim.new(0, 6)
    toggleBtnCorner.Parent = toggleButton
    
    toggleButton.MouseButton1Click:Connect(function()
        if MainWidget.onToggleSync then
            MainWidget.onToggleSync()
        end
    end)
    
    -- Push to Disk Section
    local pushSection = Instance.new("Frame")
    pushSection.Name = "PushSection"
    pushSection.Size = UDim2.new(1, 0, 0, 80)
    pushSection.BackgroundColor3 = Color3.fromRGB(40, 40, 40)
    pushSection.BorderSizePixel = 0
    pushSection.LayoutOrder = 2
    pushSection.Parent = parent
    
    local pushCorner = Instance.new("UICorner")
    pushCorner.CornerRadius = UDim.new(0, 8)
    pushCorner.Parent = pushSection
    
    local pushPadding = Instance.new("UIPadding")
    pushPadding.PaddingTop = UDim.new(0, 12)
    pushPadding.PaddingLeft = UDim.new(0, 16)
    pushPadding.PaddingRight = UDim.new(0, 16)
    pushPadding.Parent = pushSection
    
    local pushLabel = Instance.new("TextLabel")
    pushLabel.Name = "Label"
    pushLabel.Size = UDim2.new(1, 0, 0, 20)
    pushLabel.BackgroundTransparency = 1
    pushLabel.Text = "Manual Sync"
    pushLabel.TextColor3 = COLORS.TEXT
    pushLabel.TextSize = 16
    pushLabel.Font = Enum.Font.GothamBold
    pushLabel.TextXAlignment = Enum.TextXAlignment.Left
    pushLabel.Parent = pushSection
    
    local pushButton = Instance.new("TextButton")
    pushButton.Name = "PushButton"
    pushButton.Size = UDim2.new(1, 0, 0, 40)
    pushButton.Position = UDim2.new(0, 0, 0, 28)
    pushButton.BackgroundColor3 = COLORS.PRIMARY
    pushButton.BorderSizePixel = 0
    pushButton.Text = "📤 Push to Disk"
    pushButton.TextColor3 = COLORS.TEXT
    pushButton.TextSize = 14
    pushButton.Font = Enum.Font.GothamBold
    pushButton.Parent = pushSection
    
    local pushBtnCorner = Instance.new("UICorner")
    pushBtnCorner.CornerRadius = UDim.new(0, 6)
    pushBtnCorner.Parent = pushButton
    
    pushButton.MouseEnter:Connect(function()
        pushButton.BackgroundColor3 = COLORS.PRIMARY_HOVER
    end)
    
    pushButton.MouseLeave:Connect(function()
        pushButton.BackgroundColor3 = COLORS.PRIMARY
    end)
    
    pushButton.MouseButton1Click:Connect(function()
        if MainWidget.onPushToDisk then
            MainWidget.onPushToDisk()
        end
    end)
    
    -- Connection Status Section
    local connectionSection = Instance.new("Frame")
    connectionSection.Name = "ConnectionSection"
    connectionSection.Size = UDim2.new(1, 0, 0, 60)
    connectionSection.BackgroundColor3 = Color3.fromRGB(40, 40, 40)
    connectionSection.BorderSizePixel = 0
    connectionSection.LayoutOrder = 3
    connectionSection.Parent = parent
    
    local connCorner = Instance.new("UICorner")
    connCorner.CornerRadius = UDim.new(0, 8)
    connCorner.Parent = connectionSection
    
    local connPadding = Instance.new("UIPadding")
    connPadding.PaddingTop = UDim.new(0, 12)
    connPadding.PaddingBottom = UDim.new(0, 12)
    connPadding.PaddingLeft = UDim.new(0, 16)
    connPadding.PaddingRight = UDim.new(0, 16)
    connPadding.Parent = connectionSection
    
    local connLabel = Instance.new("TextLabel")
    connLabel.Name = "Label"
    connLabel.Size = UDim2.new(1, 0, 0, 16)
    connLabel.BackgroundTransparency = 1
    connLabel.Text = "CONNECTION"
    connLabel.TextColor3 = COLORS.TEXT_MUTED
    connLabel.TextSize = 10
    connLabel.Font = Enum.Font.GothamBold
    connLabel.TextXAlignment = Enum.TextXAlignment.Left
    connLabel.Parent = connectionSection
    
    local connectionLabel = Instance.new("TextLabel")
    connectionLabel.Name = "ConnectionLabel"
    connectionLabel.Size = UDim2.new(1, 0, 0, 20)
    connectionLabel.Position = UDim2.new(0, 0, 0, 18)
    connectionLabel.BackgroundTransparency = 1
    connectionLabel.Text = string.format("🔗 %s:%d", Config.Host, Config.Port)
    connectionLabel.TextColor3 = COLORS.TEXT
    connectionLabel.TextSize = 14
    connectionLabel.Font = Enum.Font.GothamMedium
    connectionLabel.TextXAlignment = Enum.TextXAlignment.Left
    connectionLabel.Parent = connectionSection
    MainWidget.connectionLabel = connectionLabel
end

-- Update the connection label on home tab
function MainWidget._updateConnectionLabel()
    if MainWidget.connectionLabel then
        MainWidget.connectionLabel.Text = string.format("🔗 %s:%d", Config.Host, Config.Port)
    end
end

-- Update sync toggle UI state
function MainWidget.setSyncEnabled(enabled)
    MainWidget.isSyncEnabled = enabled
    
    if MainWidget.toggleButton then
        if enabled then
            MainWidget.toggleButton.Text = "▶ Sync Enabled"
            MainWidget.toggleButton.BackgroundColor3 = COLORS.TOGGLE_ON
        else
            MainWidget.toggleButton.Text = "⏸ Sync Disabled"
            MainWidget.toggleButton.BackgroundColor3 = COLORS.TOGGLE_OFF
        end
    end
end

-- Toggle widget visibility
function MainWidget.toggle()
    if MainWidget.widget then
        MainWidget.widget.Enabled = not MainWidget.widget.Enabled
        return MainWidget.widget.Enabled
    end
    return false
end

-- Get widget visibility
function MainWidget.isVisible()
    return MainWidget.widget and MainWidget.widget.Enabled
end

-- Set widget visibility
function MainWidget.setVisible(visible)
    if MainWidget.widget then
        MainWidget.widget.Enabled = visible
    end
end

return MainWidget
